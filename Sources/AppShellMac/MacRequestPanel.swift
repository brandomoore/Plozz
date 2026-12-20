#if os(macOS)
import CoreModels
import SeerService
import SharedRendering
import SwiftUI

@MainActor @Observable
final class MacRequestState {
    private(set) var status = SeasonRequestState()
    private(set) var refreshing = false
    private(set) var submitting = false
    private(set) var refreshFailed = false
    private(set) var message: LocalizedStringResource?
    private(set) var failure: LocalizedStringResource?
    private var refreshID = UUID()

    func dismissFeedback() {
        failure = nil
        message = nil
    }

    func refresh(_ item: MediaItem, discovery: MacDiscovery, scope: MacDiscovery.Audience) async {
        guard !Task.isCancelled, discovery.audience == scope else { return }
        let token = UUID()
        refreshID = token
        refreshing = true
        defer { if refreshID == token { refreshing = false } }
        let result = await discovery.seer.requestAvailability(for: item)
        guard !Task.isCancelled, discovery.audience == scope, token == refreshID else { return }
        refreshFailed = result == nil
        if let result { status.apply(result) }
    }

    func submit(_ item: MediaItem, seasons: [Int]?, children: [MediaItem] = [],
                discovery: MacDiscovery, scope: MacDiscovery.Audience) async {
        let seer = discovery.seer
        guard !refreshing, !submitting, !refreshFailed, let availability = status.availability,
              discovery.audience == scope, !Task.isCancelled, seer.requestPickerID == nil else { return }
        if item.kind == .series {
            let eligible = SeriesDownloadSeasons(librarySeasons: children, looseEpisodes: children,
                                                 requestAvailability: availability)
            guard let seasons, !seasons.isEmpty,
                  Set(seasons).isSubset(of: eligible.requestableSeasonNumbers) else { return }
        } else {
            guard item.kind == .movie, seasons == nil, !item.hasPlayableLibraryTarget(), availability.status.isRequestable else { return }
        }
        submitting = true
        dismissFeedback()
        defer { submitting = false }
        let generation = seer.requestAuthorizationGeneration
        let outcome = await seer.request(item, seasons: seasons, identity: seer.requestIdentity) {
            discovery.audience == scope && (item.sourceAccountID != nil || discovery.permits(scope))
        }
        guard !Task.isCancelled, discovery.authorized, generation == seer.requestAuthorizationGeneration else { return }
        if case .successElsewhere(let confirmation) = outcome {
            message = confirmation
            return
        }
        guard discovery.audience == scope else { return }
        switch outcome {
        case .success(let value):
            if let seasons { status.accept(seasons) }
            else { status.apply(.init(status: value)) }
        case .failure(.alreadyRequested):
            failure = SeerRequestFailure.alreadyRequested.userMessage
            await refresh(item, discovery: discovery, scope: scope)
        case .failure(.cancelled), .successElsewhere: break
        case .failure(let reason): failure = reason.userMessage
        }
    }
}

struct MacRequestAction: View {
    let discovery: MacDiscovery
    let item: MediaItem
    // Only discovery has no library catalog. An empty, loaded catalog is still a library detail.
    let children: [MediaItem]?
    @State private var state = MacRequestState()
    @State private var attempt = UUID()
    @State private var pending: Submission?
    @State private var submission: Submission?

    private struct Submission: Identifiable {
        let id = UUID()
        let seasons: [Int]?
        let scope: MacDiscovery.Audience
    }

    var body: some View {
        let seer = discovery.seer
        if let scope = discovery.audience, seer.isConfigured {
            let account = seer.profileConnections.offersChoice ? nil : seer.requestAccountName
            HStack {
                if state.refreshFailed {
                    let retry = Button(action: refresh) {
                        Label {
                            if item.kind == .series { Text("Retry Seasons") } else { Text("Refresh status") }
                        } icon: { Image(systemName: "arrow.clockwise") }
                    }
                    .help("Couldn’t load request status. Refresh to try again.")
                    if children != nil {
                        retry.buttonStyle(MacSeasonActionStyle())
                            .accessibilityIdentifier("detail-season-requests")
                    } else {
                        retry
                    }
                } else if let availability = state.status.availability {
                    if item.kind == .series {
                        MacSeasonRequestMenu(
                            availability: availability, children: children, account: account,
                            submitting: state.submitting, refresh: refresh, request: { begin($0, scope: scope) }
                        )
                    } else {
                        if availability.status.isRequestable {
                            Button("Request Movie", systemImage: "plus.circle") { begin(nil, scope: scope) }
                            if let account { Text("Requests as \(account).").foregroundStyle(.secondary) }
                        } else {
                            Text(movieStatus(availability))
                        }
                        Button("Refresh Status", systemImage: "arrow.clockwise", action: refresh)
                            .labelStyle(.iconOnly).help("Refresh Status")
                        if let progress = availability.downloadProgress {
                            ProgressView(value: progress).accessibilityLabel("Downloading")
                        }
                    }
                }
                if children == nil, state.refreshing || state.submitting {
                    ProgressView().controlSize(.small)
                }
            }
            .disabled(state.submitting || state.refreshing || submission != nil || seer.requestPickerID != nil)
            .task(id: attempt) { await state.refresh(item, discovery: discovery, scope: scope) }
            .alert("Request as Administrator?", isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }
            ), presenting: pending) { choice in
                Button("Request as Administrator") { submission = choice }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This profile isn’t linked to a Seerr user. The request will use the unrestricted administrator account.")
            }
            .alert(state.failure == nil ? Text("Seerr") : Text("Request Failed"), isPresented: Binding(
                get: { state.message != nil || state.failure != nil }, set: { if !$0 { state.dismissFeedback() } }
            )) {
                Button("OK", role: .cancel) { state.dismissFeedback() }
            } message: {
                if let feedback = state.failure ?? state.message { Text(feedback) }
            }
            .task(id: submission?.id) {
                guard let submission, submission.scope == scope else { return }
                await state.submit(item, seasons: submission.seasons, children: children ?? [], discovery: discovery, scope: scope)
                if self.submission?.id == submission.id { self.submission = nil }
            }
            .modifier(MacRequestDestination(seer: seer, submitting: state.submitting) { discovery.audience == scope })
            .onDisappear {
                pending = nil
                submission = nil
            }
        }
    }

    private func refresh() { attempt = UUID() }

    private func begin(_ seasons: [Int]?, scope: MacDiscovery.Audience) {
        guard discovery.audience == scope, submission == nil else { return }
        let choice = Submission(seasons: seasons, scope: scope)
        if discovery.needsAdminConfirmation { pending = choice }
        else { submission = choice }
    }

    private func movieStatus(_ status: MediaRequestAvailability) -> LocalizedStringResource {
        var updated = item
        updated.availability = status.status
        updated.downloadProgress = status.downloadProgress
        updated.hasRequestDownloadActivity = status.hasDownloadActivity
        return updated.macDiscoveryStatus ?? "In Library"
    }
}

struct MacRequestDestination: ViewModifier {
    let seer: SeerService?
    let submitting: Bool
    let isCurrent: () -> Bool
    @Environment(\.locale) private var locale

    func body(content: Content) -> some View {
        let picker = submitting ? seer?.requestPickerID : nil
        content.sheet(isPresented: Binding(get: { picker != nil }, set: { visible in
            if !visible, let picker, seer?.requestPickerID == picker { seer?.chooseDestination(nil) }
        })) {
            if let seer, let picker {
                VStack(alignment: .leading, spacing: 14) {
                    if let id = seer.pendingDestination {
                        let step = SeerChoiceStep(seer: seer, locale: locale, id: id)
                        Text(step.heading).font(.headline)
                        if let detail = step.detail { Text(verbatim: detail).foregroundStyle(.secondary) }
                        ScrollView {
                            VStack(alignment: .leading) {
                                ForEach(step.options, id: \.id) { choice in
                                    Button {
                                        guard isCurrent(), seer.requestPickerID == picker, seer.pendingDestination == id else { return }
                                        seer.chooseDestination(choice.id)
                                    } label: { Text(verbatim: choice.label).frame(maxWidth: .infinity) }
                                }
                            }
                        }.frame(maxHeight: 280)
                    } else { ProgressView() }
                    Button("Cancel", role: .cancel) {
                        if seer.requestPickerID == picker { seer.chooseDestination(nil) }
                    }.keyboardShortcut(.cancelAction)
                }.padding(24).frame(width: 420)
            }
        }
    }
}

private struct MacSeasonRequestMenu: View {
    let availability: MediaRequestAvailability
    let children: [MediaItem]?
    let account: String?
    let submitting: Bool
    let refresh: () -> Void
    let request: ([Int]) -> Void

    var body: some View {
        let seasons = SeriesDownloadSeasons(librarySeasons: children ?? [], looseEpisodes: children ?? [],
                                            requestAvailability: availability)
        let coverage = seasons.requestAvailability ?? availability
        let presentation = SeasonRequestPresentation(availability: coverage, isSubmitting: submitting)
        let missing = seasons.requestableSeasonNumbers
        if coverage.hasSeasonRequestContent || coverage.hasDownloadActivity || coverage.downloadProgress != nil {
            let canRequest = !submitting && !missing.isEmpty
            let title: Text = if children != nil && canRequest {
                Text("Request Seasons")
            } else if !coverage.hasSeasonRequestContent {
                Text("Downloading")
            } else {
                Text(presentation.title)
            }
            let menu = Menu {
                if let account { Text("Requests as \(account).") }
                if let detail = presentation.detail { Text(detail) }
                if let progress = coverage.downloadProgress {
                    Text("Server download: \(progress, format: .percent.precision(.fractionLength(0)))")
                }
                SeasonRequestMenuContent(availability: coverage, isSubmitting: submitting,
                                         onRefresh: refresh, onRequest: request)
            } label: {
                Label { title } icon: {
                    if let progress = coverage.downloadProgress {
                        ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small)
                    } else {
                        Image(systemName: canRequest ? "plus.circle" : presentation.systemImage)
                    }
                }
            }
            .menuOrder(.fixed)
            .accessibilityHint("View season statuses or request missing seasons")
            .accessibilityIdentifier("detail-season-requests")
            if children != nil {
                menu.menuStyle(.button).menuIndicator(.hidden)
                    .buttonStyle(MacSeasonActionStyle())
                    .accessibilityLabel("Season Requests")
                    .accessibilityValue(coverage.downloadProgress.map { Text("Server download: \($0, format: .percent.precision(.fractionLength(0)))") } ?? title)
                    .help(title)
            } else {
                menu.menuStyle(.button)
            }
        } else if children == nil {
            if presentation.allSeasonsAvailable || coverage.status == .available {
                Text("Available on Server")
            } else if coverage.status == .partiallyAvailable {
                Text("Partially Available on Server")
            } else if coverage.status == .pending || coverage.status == .processing {
                Text("Requested")
            } else {
                Text("Season information is unavailable.")
            }
            Button("Refresh Status", systemImage: "arrow.clockwise", action: refresh)
                .labelStyle(.iconOnly).help("Refresh Status")
        }
    }
}
#endif

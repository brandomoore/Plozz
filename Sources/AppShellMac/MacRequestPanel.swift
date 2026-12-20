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
        failure = nil
        message = nil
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
            message = "Request sent."
        case .failure(.alreadyRequested):
            failure = SeerRequestFailure.alreadyRequested.userMessage
            await refresh(item, discovery: discovery, scope: scope)
        case .failure(.cancelled), .successElsewhere: break
        case .failure(let reason): failure = reason.userMessage
        }
    }
}

struct MacRequestPanel: View {
    let discovery: MacDiscovery
    let item: MediaItem
    let children: [MediaItem]
    @State private var state = MacRequestState()
    @State private var attempt = UUID()
    @State private var pending: Submission?
    @State private var submission: Submission?
    @State private var expanded = false
    @Environment(\.openURL) private var openURL
    @State private var linkFailed = false

    private struct Submission: Identifiable {
        let id = UUID()
        let seasons: [Int]?
        let scope: MacDiscovery.Audience
    }

    var body: some View {
        let seer = discovery.seer
        if let scope = discovery.audience, seer.isConfigured {
            VStack(alignment: .leading, spacing: DesktopMediaRailLayout.headingSpacing) {
                HStack {
                    Text("Requests").macRailHeading()
                    if !seer.profileConnections.offersChoice, let name = seer.requestAccountName {
                        Text(verbatim: name).foregroundStyle(.secondary)
                    }
                    if state.refreshing || state.submitting { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Refresh status", systemImage: "arrow.clockwise") { attempt = UUID() }
                        .disabled(state.refreshing || state.submitting)
                    if let url = seer.mediaManagementURL(for: item) {
                        Button("Manage in Seerr", systemImage: "arrow.up.right.square") {
                            guard discovery.audience == scope else { return }
                            openURL(url) { accepted in linkFailed = !accepted }
                        }
                    }
                }
                if linkFailed { Text("Couldn’t open Seerr.") }
                if state.refreshFailed { Text("Couldn’t load request status. Refresh to try again.") }
                if let failure = state.failure { Text(failure).foregroundStyle(.red) }
                if let message = state.message { Text(message) }
                if let availability = state.status.availability {
                    Group {
                        if item.kind == .series {
                            MacSeasonRequests(availability: availability, children: children,
                                              expanded: $expanded) { begin($0, scope: scope) }
                        } else if availability.status.isRequestable {
                            Button("Request", systemImage: "plus.circle") { begin(nil, scope: scope) }
                        } else {
                            Text(movieStatus(availability))
                        }
                        if let progress = availability.downloadProgress {
                            ProgressView("Downloading", value: progress)
                        }
                    }
                    .disabled(state.submitting || state.refreshing || state.refreshFailed || submission != nil)
                }
            }
            .task(id: attempt) { await state.refresh(item, discovery: discovery, scope: scope) }
            .confirmationDialog("Request as administrator?", isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }
            ), presenting: pending) { choice in
                Button("Request") { submission = choice }
                Button("Cancel", role: .cancel) {}
            }
            .task(id: submission?.id) {
                guard let submission, submission.scope == scope else { return }
                await state.submit(item, seasons: submission.seasons, children: children, discovery: discovery, scope: scope)
                if self.submission?.id == submission.id { self.submission = nil }
            }
            .modifier(MacRequestDestination(seer: seer, submitting: state.submitting) { discovery.audience == scope })
            .onDisappear {
                pending = nil
                submission = nil
            }
        }
    }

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

private struct MacSeasonRequests: View {
    let availability: MediaRequestAvailability
    let children: [MediaItem]
    @Binding var expanded: Bool
    let request: ([Int]) -> Void

    var body: some View {
        let seasons = SeriesDownloadSeasons(librarySeasons: children, looseEpisodes: children,
                                            requestAvailability: availability)
        let presentation = SeasonRequestPresentation(availability: seasons.requestAvailability ?? availability)
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                if !seasons.requestableSeasonNumbers.isEmpty {
                    Button { request(seasons.requestableSeasonNumbers) } label: { Text(presentation.requestAllTitle) }
                }
                ForEach(seasons.rows) { row in
                    HStack {
                        switch row.title {
                        case .content(let title): Text(verbatim: title)
                        case .localized(let title): Text(title)
                        }
                        Spacer()
                        Text(row.statusTitle).foregroundStyle(.secondary)
                        if row.canRequest, let number = row.number {
                            Button("Request") { request([number]) }
                                .accessibilityLabel("Request Season \(number, format: .number.grouping(.never))")
                        }
                    }
                }
            }.padding(.top, 8)
        } label: {
            Text(presentation.title)
            if let detail = presentation.detail { Text(detail).foregroundStyle(.secondary) }
        }
    }
}
#endif

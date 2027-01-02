#if os(macOS)
import CoreModels
import SeerService
import SharedRendering
import SwiftUI

private extension MacDiscovery {
    func allowsRequest(for item: MediaItem, scope: Audience) -> Bool {
        guard !Task.isCancelled, audience == scope, !item.isPersonalVideo, seer.hasRequestDestination else { return false }
        guard let account = item.sourceAccountID else { return permits(scope) }
        guard scope.accounts.contains(account), let owner = root?.source(account), owner.authorized else { return false }
        return owner.discoveryScope.allows(accountID: account, libraryID: item.libraryID)
    }
}

@MainActor @Observable
final class MacRequestState {
    private(set) var status = SeasonRequestState()
    fileprivate var attempt = UUID()
    private(set) var refreshing = false
    private(set) var submitting = false
    private(set) var refreshFailed = false
    private(set) var hasProvisionalMovieRequest = false
    private(set) var message: LocalizedStringResource?
    private(set) var failure: LocalizedStringResource?
    private var refreshID = UUID()
    private var requestScope: MacDiscovery.Audience?
    private var itemKey: String?
    private(set) var episodeList: SeasonEpisodeList?
    private(set) var episodeFailure: LocalizedStringResource?
    private var episodeSeasonID: String?
    private var episodeRevision: UUID?

    func dismissFeedback() {
        failure = nil
        message = nil
    }

    func coverage(for item: MediaItem, scope: MacDiscovery.Audience, children: [MediaItem]) -> MediaRequestAvailability? {
        guard requestScope == scope, itemKey == SeasonRequestState.itemKey(for: item) else { return nil }
        return status.availability?.markingPresentInLibrary(children.compactMap(\.seasonNumber))
    }

    func refresh(_ item: MediaItem, discovery: MacDiscovery, scope: MacDiscovery.Audience) async {
        guard discovery.allowsRequest(for: item, scope: scope) else { return }
        let key = SeasonRequestState.itemKey(for: item)
        if requestScope != scope || itemKey != key {
            requestScope = scope
            itemKey = key
            status = SeasonRequestState(availability: discovery.seasonCoverage[.init(scope: scope, itemKey: key)])
            refreshFailed = false
            hasProvisionalMovieRequest = false
            clearEpisodes()
            dismissFeedback()
        }
        let token = UUID()
        refreshID = token
        refreshing = true
        defer { if refreshID == token { refreshing = false } }
        let result = await discovery.seer.requestAvailability(for: item)
        guard discovery.allowsRequest(for: item, scope: scope), token == refreshID else { return }
        if submitting && hasProvisionalMovieRequest && result?.status.isRequestable != false { return }
        refreshFailed = result == nil
        if let result {
            status.apply(result)
            hasProvisionalMovieRequest = false
        }
    }

    func clearEpisodes() {
        episodeSeasonID = nil
        episodeRevision = nil
        episodeList = nil
        episodeFailure = nil
    }

    func loadEpisodes(for row: SeriesDownloadSeason, series: MediaItem, reusing model: MacSeriesEpisodes?,
                      discovery: MacDiscovery, scope: MacDiscovery.Audience) async {
        clearEpisodes()
        guard let account = series.sourceAccountID, let owner = discovery.root?.source(account),
              let revision = discovery.root?.revision, row.hasLibraryContent else { return }
        func current() -> Bool {
            requestScope == scope && itemKey == SeasonRequestState.itemKey(for: series)
                && discovery.allowsRequest(for: series, scope: scope) && discovery.root?.revision == revision
                && discovery.root?.source(account) === owner
        }
        guard current() else { return }
        let library: [MediaItem]
        do {
            library = try await MacSeriesEpisodes.libraryEpisodes(in: row, of: series, owner: owner,
                                                                 reusing: model, revision: revision, isCurrent: current)
            guard current() else { return }
        } catch {
            if current() { episodeFailure = (error as? AppError)?.userMessage ?? "Couldn’t Load Episodes" }
            return
        }
        var roster: SeasonEpisodeRoster?
        if let number = row.number {
            let result = await discovery.seer.seasonEpisodeRoster(for: series, seasonNumber: number)
            guard current() else { return }
            switch result {
            case .loaded(let value): roster = value
            case .failed(let reason, _): episodeFailure = reason.message
            case .unavailable: break
            }
        }
        episodeList = SeasonEpisodeList(series: series, seasonNumber: row.number, libraryEpisodes: library, roster: roster)
        episodeSeasonID = row.id
        episodeRevision = revision
    }

    func canRequestGaps(in row: SeriesDownloadSeason, discovery: MacDiscovery) -> Bool {
        row.hasLibraryContent && row.requestState?.isRequestable == true && row.id == episodeSeasonID
            && discovery.root?.revision == episodeRevision
            && (row.requestState?.hasConfirmedGaps == true || episodeList?.coverage?.hasGapsOtherThanUnaired == true)
    }

    func submit(_ item: MediaItem, seasons: [Int]?, children: [MediaItem] = [],
                discovery: MacDiscovery, scope: MacDiscovery.Audience) async {
        let seer = discovery.seer
        guard !refreshing, !submitting, !refreshFailed, let availability = status.availability,
              requestScope == scope, itemKey == SeasonRequestState.itemKey(for: item),
              discovery.allowsRequest(for: item, scope: scope), seer.requestPickerID == nil else { return }
        if item.kind == .series {
            let eligible = SeriesDownloadSeasons(librarySeasons: children, looseEpisodes: children,
                                                 requestAvailability: availability)
            guard let seasons, !seasons.isEmpty else { return }
            if !Set(seasons).isSubset(of: eligible.requestableSeasonNumbers) {
                guard seasons.count == 1, let row = eligible.rows.first(where: { $0.number == seasons.first }),
                      row.canRequest || canRequestGaps(in: row, discovery: discovery) else { return }
            }
        } else {
            guard item.kind == .movie, seasons == nil, !item.hasPlayableLibraryTarget(), availability.status.isRequestable else { return }
        }
        submitting = true
        dismissFeedback()
        defer { submitting = false }
        let generation = seer.requestAuthorizationGeneration
        let revision = discovery.root?.revision
        let outcome = await seer.request(item, seasons: seasons, identity: seer.requestIdentity) {
            discovery.allowsRequest(for: item, scope: scope) && discovery.root?.revision == revision
        }
        guard !Task.isCancelled, discovery.authorized, generation == seer.requestAuthorizationGeneration else { return }
        if case .successElsewhere(let confirmation) = outcome {
            message = confirmation
            return
        }
        guard discovery.allowsRequest(for: item, scope: scope), requestScope == scope,
              itemKey == SeasonRequestState.itemKey(for: item) else { return }
        switch outcome {
        case .success(let value):
            if let seasons { status.accept(seasons) }
            else {
                hasProvisionalMovieRequest = value == .pending
                status.apply(.init(status: value))
                if hasProvisionalMovieRequest {
                    await refresh(item, discovery: discovery, scope: scope)
                }
            }
        case .failure(.alreadyRequested):
            failure = SeerRequestFailure.alreadyRequested.userMessage
            await refresh(item, discovery: discovery, scope: scope)
        case .failure(.cancelled), .successElsewhere: break
        case .failure(let reason): failure = reason.userMessage
        }
    }
}

struct MacRequestStatusCheck: ViewModifier {
    let state: MacRequestState
    let discovery: MacDiscovery?
    let item: MediaItem?

    private struct Refresh: Equatable {
        let scope: MacDiscovery.Audience
        let itemKey: String
        let attempt: UUID
    }

    func body(content: Content) -> some View {
        let key = item.flatMap { item in
            discovery?.audience.map { Refresh(scope: $0, itemKey: SeasonRequestState.itemKey(for: item), attempt: state.attempt) }
        }
        content.task(id: key) {
            guard let key, let discovery, let item, discovery.seer.hasRequestIdentity(for: item) else { return }
            await state.refresh(item, discovery: discovery, scope: key.scope)
        }
    }
}

struct MacRequestAction: View {
    let discovery: MacDiscovery
    let item: MediaItem
    let children: [MediaItem]?
    var episodes: MacSeriesEpisodes?
    var pageState: MacRequestState?
    var onLibraryMatch: ((MediaItem) -> Void)?
    @State private var ownState = MacRequestState()
    @State private var showRequests = false

    private var state: MacRequestState { pageState ?? ownState }

    private var libraryLookup: MacHeroLibraryRequest? {
        guard onLibraryMatch != nil, !state.refreshing, !showRequests, let coverage = state.status.availability,
              coverage.status.reportsLibraryCopy || (item.kind == .series && coverage.hasNothingLeftToRequest(verifiedSeasons: []))
        else { return nil }
        return MacHeroLibraryRequest(item, in: discovery.root)
    }

    var body: some View {
        let seer = discovery.seer
        if let scope = discovery.audience, !item.isPersonalVideo, seer.hasRequestDestination {
            let account = seer.profileConnections.offersChoice ? nil : seer.requestAccountName
            let key = SeasonRequestState.itemKey(for: item)
            let coverageKey = MacDiscovery.SeasonCoverageKey(scope: scope, itemKey: key)
            let seasonCoverage = episodes == nil ? nil : children.flatMap {
                state.coverage(for: item, scope: scope, children: $0)
            }
            HStack {
                if item.kind == .series {
                    MacSeasonRequestButton(
                        state: state, inLibrary: episodes != nil,
                        coverage: episodes == nil ? state.status.availability
                            : seasonCoverage ?? discovery.seasonCoverage[coverageKey],
                        refresh: refresh
                    ) {
                        if discovery.allowsRequest(for: item, scope: scope) { showRequests = true }
                    }
                    .disabled(state.submitting || seer.requestPickerID != nil
                              || (episodes == nil ? state.refreshing : children == nil))
                } else {
                    MacRequestForm(state: state, discovery: discovery, scope: scope, item: item, children: []) { request in
                        if state.refreshFailed {
                            Button("Refresh status", systemImage: "arrow.clockwise", action: refresh)
                                .help("Couldn’t load request status. Refresh to try again.")
                        } else if let availability = state.status.availability {
                            if availability.status.isRequestable {
                                Button("Request Movie", systemImage: "plus.circle") { request(nil) }
                                if let account { Text("Requests as \(account).").foregroundStyle(.secondary) }
                            } else if availability.status.reportsLibraryCopy {
                                Text("No matching title in your libraries.")
                            } else {
                                Text(movieStatus(availability))
                            }
                            Button("Refresh Status", systemImage: "arrow.clockwise", action: refresh)
                                .labelStyle(.iconOnly).help("Refresh Status")
                            if let progress = availability.downloadProgress {
                                ProgressView(value: progress).accessibilityLabel("Downloading")
                            }
                        }
                    }.disabled(state.refreshing)
                }
                if episodes == nil, state.refreshing || state.submitting {
                    ProgressView().controlSize(.small)
                }
            }
            .modifier(MacRequestStatusCheck(state: state, discovery: discovery, item: pageState == nil ? item : nil))
            .task(id: libraryLookup) {
                guard let onLibraryMatch, let lookup = libraryLookup, let root = discovery.root,
                      let copy = await lookup.resolve(in: root), discovery.permits(scope), libraryLookup == lookup else { return }
                onLibraryMatch(copy)
            }
            .onChange(of: key) { showRequests = false }
            .onChange(of: seasonCoverage, initial: true) { _, coverage in
                if let coverage { discovery.seasonCoverage[coverageKey] = coverage }
            }
            .sheet(isPresented: $showRequests) {
                MacRequestForm(state: state, discovery: discovery, scope: scope, item: item, children: children ?? []) { request in
                    MacSeasonRequestSheet(
                        state: state, discovery: discovery, scope: scope, item: item, children: children ?? [],
                        episodes: episodes, account: account, refresh: refresh, request: { request($0) }
                    )
                }
            }
        }
    }

    private func refresh() { state.attempt = UUID() }

    private func movieStatus(_ status: MediaRequestAvailability) -> LocalizedStringResource {
        if state.hasProvisionalMovieRequest { return HeroCTA.requested.requestStatusTitle }
        var updated = item
        updated.availability = status.status
        updated.downloadProgress = status.downloadProgress
        updated.hasRequestDownloadActivity = status.hasDownloadActivity
        return updated.macDiscoveryStatus ?? "In Library"
    }
}

private struct MacRequestForm<Content: View>: View {
    let state: MacRequestState
    let discovery: MacDiscovery
    let scope: MacDiscovery.Audience
    let item: MediaItem
    let children: [MediaItem]
    @ViewBuilder let content: (@escaping ([Int]?) -> Void) -> Content
    @State private var pending: Submission?
    @State private var submission: Submission?

    private struct Submission: Identifiable {
        let id = UUID()
        let seasons: [Int]?
        let scope: MacDiscovery.Audience
        let itemKey: String
    }

    var body: some View {
        let seer = discovery.seer
        HStack { content(begin) }
            .disabled(state.submitting || submission != nil || seer.requestPickerID != nil)
            .interactiveDismissDisabled(submission != nil)
            .alert("Request as Administrator?", isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }
            ), presenting: pending) { choice in
                Button("Request as Administrator") { submission = choice }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This profile isn’t linked to a Seerr user. The request will use the unrestricted administrator account.")
            }
            .alert(state.failure == nil ? Text(verbatim: "Seerr") : Text("Request Failed"), isPresented: Binding(
                get: { state.message != nil || state.failure != nil }, set: { if !$0 { state.dismissFeedback() } }
            )) {
                Button("OK", role: .cancel) { state.dismissFeedback() }
            } message: {
                if let feedback = state.failure ?? state.message { Text(feedback) }
            }
            .task(id: submission?.id) {
                guard let submission, submission.scope == scope,
                      submission.itemKey == SeasonRequestState.itemKey(for: item) else { return }
                await state.submit(item, seasons: submission.seasons, children: children, discovery: discovery, scope: scope)
                if self.submission?.id == submission.id { self.submission = nil }
            }
            .modifier(MacRequestDestination(seer: seer, submitting: state.submitting) {
                discovery.allowsRequest(for: item, scope: scope)
            })
            .onDisappear {
                pending = nil
                submission = nil
                state.dismissFeedback()
                state.clearEpisodes()
            }
    }

    private func begin(_ seasons: [Int]?) {
        guard discovery.allowsRequest(for: item, scope: scope), submission == nil, pending == nil,
              !state.refreshing, !state.refreshFailed else { return }
        let choice = Submission(seasons: seasons, scope: scope, itemKey: SeasonRequestState.itemKey(for: item))
        if discovery.needsAdminConfirmation { pending = choice }
        else { submission = choice }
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

private struct MacSeasonRequestButton: View {
    let state: MacRequestState
    let inLibrary: Bool
    let coverage: MediaRequestAvailability?
    let refresh: () -> Void
    let open: () -> Void

    var body: some View {
        if state.refreshFailed {
            button(title: Text("Retry Seasons"), symbol: "arrow.clockwise", progress: nil)
        } else if let coverage {
            let presentation = SeasonRequestPresentation(availability: coverage, isSubmitting: state.submitting)
            if inLibrary, coverage.hasNothingLeftToRequest(verifiedSeasons: []) {
                EmptyView()
            } else if inLibrary {
                if !presentation.hasFailures, !coverage.requestableSeasonNumbers.isEmpty {
                    button(title: Text("Request Seasons"), symbol: "plus.circle", progress: coverage.downloadProgress)
                } else if !presentation.hasFailures, !presentation.allActiveRequestsAwaitRelease,
                          !presentation.allActiveRequestsAwaitApproval,
                          presentation.hasActiveRequests || coverage.hasDownloadActivity ||
                            coverage.status == .pending || coverage.status == .processing {
                    button(title: Text("Requested"), symbol: "clock", progress: coverage.downloadProgress)
                } else {
                    button(title: Text(presentation.title), symbol: presentation.systemImage, progress: coverage.downloadProgress)
                }
            } else if coverage.hasSeasonRequestContent || coverage.hasDownloadActivity || coverage.downloadProgress != nil {
                let title = coverage.hasSeasonRequestContent ? Text(presentation.title) : Text("Downloading")
                let symbol = coverage.requestableMissingSeasonNumbers.isEmpty ? presentation.systemImage : "plus.circle"
                button(title: title, symbol: symbol, progress: coverage.downloadProgress)
            } else {
                if coverage.status.reportsLibraryCopy || presentation.allSeasonsAvailable {
                    Text("No matching title in your libraries.")
                } else {
                    MacSeriesRequestStatus(availability: coverage)
                }
                Button("Refresh Status", systemImage: "arrow.clockwise", action: refresh)
                    .labelStyle(.iconOnly).help("Refresh Status")
            }
        }
    }

    @ViewBuilder
    private func button(title: Text, symbol: String, progress: Double?) -> some View {
        let button = Button(action: open) {
            Label { title } icon: {
                if let progress {
                    ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small)
                } else {
                    Image(systemName: symbol)
                }
            }
        }
        .accessibilityHint("View season statuses or request missing seasons")
        .accessibilityIdentifier("detail-season-requests")
        if inLibrary {
            button.labelStyle(.iconOnly)
                .modifier(MacHeroButton(.icon))
                .accessibilityLabel("Season Requests")
                .accessibilityValue(progress.map { Text("Server download: \($0, format: .percent.precision(.fractionLength(0)))") } ?? title)
                .help(title)
                .padding(.trailing, MacHeroButton.spacing)
                .transition(.opacity)
        } else {
            button
        }
    }
}

private struct MacSeriesRequestStatus: View {
    let availability: MediaRequestAvailability

    var body: some View {
        if availability.status == .available || SeasonRequestPresentation(availability: availability).allSeasonsAvailable {
            Text("Available on Server")
        } else if availability.status == .partiallyAvailable {
            Text("Partially Available on Server")
        } else if availability.status == .pending {
            Text(HeroCTA.awaitingApproval.requestStatusTitle)
        } else if availability.status == .processing {
            Text("Requested")
        } else {
            Text("Season information is unavailable.")
        }
    }
}

private struct MacSeasonRequestSheet: View {
    let state: MacRequestState
    let discovery: MacDiscovery
    let scope: MacDiscovery.Audience
    let item: MediaItem
    let children: [MediaItem]
    let episodes: MacSeriesEpisodes?
    let account: String?
    let refresh: () -> Void
    let request: ([Int]) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette
    @State private var selection: String?
    @State private var retry: UUID?

    var body: some View {
        let seasons = SeriesDownloadSeasons(librarySeasons: children, looseEpisodes: children,
                                            requestAvailability: state.status.availability)
        let selected = seasons.rows.first { $0.id == selection }
        VStack(alignment: .leading, spacing: 16) {
            MacSheetHeader(title: selected?.macTitle ?? Text("Requests"), back: selected == nil ? nil : back) {
                if state.refreshing || state.submitting {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(state.submitting ? Text("Requesting…") : Text("Refreshing…"))
                }
                Button {
                    if selected != nil { retry = UUID() }
                    refresh()
                } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 16, height: 16)
                }
                .buttonBorderShape(.circle)
                .accessibilityLabel("Refresh Status").help("Refresh Status")
                .disabled(state.refreshing)
                .accessibilityIdentifier("requests-refresh")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if state.refreshFailed {
                        HStack {
                            Text(state.status.availability == nil
                                 ? LocalizedStringResource("Couldn’t load season statuses.")
                                 : LocalizedStringResource("Couldn’t refresh. Showing last known season statuses."))
                            Spacer()
                            Button("Retry", action: refresh).disabled(state.refreshing)
                        }
                    }
                    if let selected {
                        episodePage(selected)
                    } else {
                        seasonPage(seasons)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task(id: retry) {
                guard let selected else { return }
                await state.loadEpisodes(for: selected, series: item, reusing: retry == nil ? episodes : nil,
                                         discovery: discovery, scope: scope)
            }
            .id(selection)
        }
        .padding(20)
        .frame(width: 540, height: 500)
        .tint(palette.accent)
        .onChange(of: discovery.root?.revision) { dismiss() }
        .onChange(of: discovery.audience) { if discovery.audience != scope { dismiss() } }
    }

    private func back() {
        selection = nil
        retry = nil
        state.clearEpisodes()
    }

    @ViewBuilder
    private func seasonPage(_ seasons: SeriesDownloadSeasons) -> some View {
        if let availability = seasons.requestAvailability {
            if let progress = availability.downloadProgress {
                ProgressView(value: progress) {
                    Text("Server download: \(progress, format: .percent.precision(.fractionLength(0)))")
                }
            } else if availability.hasDownloadActivity {
                Label("Downloading", systemImage: "arrow.down.circle")
            }
            if !seasons.requestableSeasonNumbers.isEmpty {
                requestAction(SeasonRequestPresentation(availability: availability).requestAllTitle,
                              numbers: seasons.requestableSeasonNumbers)
            } else if availability.canonicalNumberedSeasons.isEmpty, !state.refreshFailed {
                MacSeriesRequestStatus(availability: availability)
            }
        }
        MacSeriesSeasonRows(rows: seasons.rows, series: item, open: { selection = $0.id }) { row in
            if row.canRequest, let number = row.number {
                Button("Request") { request([number]) }
                    .controlSize(.large).buttonBorderShape(.capsule)
                    .accessibilityLabel(Text("Request \(row.macTitle)"))
                    .accessibilityIdentifier("request-season-\(number)")
                    .disabled(state.refreshing || state.refreshFailed)
            }
        }
        if !seasons.unassignedEpisodes.isEmpty {
            let list = SeasonEpisodeList(series: item, seasonNumber: nil, libraryEpisodes: seasons.unassignedEpisodes, roster: nil)
            Text("Episodes").font(.headline).accessibilityAddTraits(.isHeader)
            episodeRows(list.rows)
        }
    }

    private func requestAction(_ label: LocalizedStringResource, numbers: [Int]) -> some View {
        Button { request(numbers) } label: {
            HStack(spacing: 12) {
                Image(systemName: "plus.circle").font(.title2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(label).font(.headline)
                    if let account { Text("Requests as \(account).").foregroundStyle(.secondary) }
                }
                Spacer()
            }
            .padding(12)
            .background(palette.fillSubtle, in: CardGeometry.card)
            .contentShape(CardGeometry.card)
        }
        .buttonStyle(.plain)
        .disabled(state.refreshing || state.refreshFailed)
    }

    @ViewBuilder
    private func episodePage(_ row: SeriesDownloadSeason) -> some View {
        if let failure = state.episodeFailure {
            HStack {
                Text(failure)
                Spacer()
                Button("Retry") { retry = UUID() }
            }
        }
        if let list = state.episodeList {
            if let number = row.number, state.canRequestGaps(in: row, discovery: discovery) {
                requestAction("Request Season", numbers: [number])
            } else if row.requestState != nil {
                Label { Text(row.statusTitle) } icon: { Image(systemName: row.statusSystemImage) }
            }
            if let coverage = list.coverage {
                Text(coverage.title).font(.headline)
            } else if list.hasNumberingConflict {
                Text("Episode numbering differs. Showing library episodes without a coverage count.")
            } else {
                Text("Library episodes").font(.headline)
            }
            if list.rows.isEmpty {
                Text("No episode information is available for this season.").foregroundStyle(.secondary)
            } else {
                episodeRows(list.rows)
            }
        } else if state.episodeFailure == nil {
            ProgressView("Loading Episodes").frame(maxWidth: .infinity)
        }
    }

    private func episodeRows(_ rows: [SeasonEpisodeRow]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(rows) { episode in
                if episode.id != rows.first?.id { Divider().padding(.leading, 112) }
                MacRequestEpisodeRow(row: episode)
            }
        }
        .background(palette.fillSubtle, in: CardGeometry.card)
    }
}

private struct MacRequestEpisodeRow: View {
    let row: SeasonEpisodeRow
    @Environment(MacSession.self) private var session

    var body: some View {
        let spoilers = session.spoilers
        let episode = row.libraryEpisodes.first
        let name = episode.flatMap { spoilers.shouldHideText(for: $0) ? nil : $0.title }
            ?? (spoilers.isEnabled ? nil : row.metadata?.title)
        HStack(spacing: 12) {
            Group {
                if let episode {
                    MacDownloadSheetArtwork(item: episode)
                } else {
                    let still = row.metadata?.stillURL.map { [ArtworkReference.remote($0)] } ?? []
                    MacPosterArtwork(candidates: spoilers.isEnabled && spoilers.mode == .placeholder ? [] : still,
                                     maxPixels: 220, blurred: spoilers.isEnabled, cornerRadius: 6, glyphSize: 16,
                                     missingFromLibrary: true)
                }
            }
            .frame(width: 88, height: 50)
            .clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 4) {
                if let number = row.episodeNumber, let name {
                    Text("Episode \(number.formatted()) · \(name)").font(.headline).lineLimit(2)
                } else if let number = row.episodeNumber {
                    Text("Episode \(number)").font(.headline)
                } else if let name {
                    Text(verbatim: name).font(.headline).lineLimit(2)
                } else { Text("Episode").font(.headline) }
                Label { Text(row.availability.title) } icon: { Image(systemName: row.availability.systemImage) }
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
    }
}
#endif

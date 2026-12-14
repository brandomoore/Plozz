import Foundation
import Observation
import CoreModels
import CoreNetworking
import CoreUI

public enum LibraryBrowseScope: String, Hashable, Sendable {
    case library
    case collectionMembers
    case playlistMembers

    public func cardCaptionView(for mode: LibraryContentMode) -> CardCaptionView {
        self == .library ? mode.cardCaptionView : .browse
    }
}

/// Drives a *sparse* library grid: it loads the first page to learn the
/// library's total size, then lazily fetches each further page only when a cell
/// that belongs to it scrolls into view. The grid is sized to the full
/// `totalCount` up front (so the scroll bar reflects the whole library and tiles
/// render as placeholders until their page arrives), which keeps libraries with
/// hundreds or thousands of items fast and memory-light — only on-screen pages
/// are ever requested or held.
@MainActor
@Observable
public final class LibraryBrowseViewModel {
    /// State of the *first* page load, whose value is the library's total item
    /// count. Once loaded, individual pages fill in behind the scenes via
    /// their slots without disturbing this state, so a late page failure never
    /// wipes the grid.
    public private(set) var state: LoadState<Int> = .idle

    /// Materialize only fetched or displayed indices. Cells observe their stable
    /// slot, not this dictionary, so filling a page doesn't invalidate other cells.
    @ObservationIgnored private var slots: [Int: LibrarySlot] = [:]
    package var allocatedSlotCount: Int { slots.count }
    /// Total items reported by the server (0 until the first page loads).
    public private(set) var totalCount: Int = 0
    /// A non-fatal error from loading a follow-up page, if any. Surfaced for
    /// diagnostics; the failed page is retried when its cells reappear.
    public private(set) var pageError: AppError?
    private let queryPresentation = LibraryQueryPresentation()
    public private(set) var filters: LibraryFilters {
        get { queryPresentation.filters }
        set { queryPresentation.filters = newValue }
    }
    public private(set) var queryFacets: LibraryQueryFacets {
        get { queryPresentation.facets }
        set { queryPresentation.facets = newValue }
    }
    public private(set) var facetsLoading: Bool {
        get { queryPresentation.facetsLoading }
        set { queryPresentation.facetsLoading = newValue }
    }
    public private(set) var facetsError: AppError? {
        get { queryPresentation.facetsError }
        set { queryPresentation.facetsError = newValue }
    }
    public private(set) var queryProgress: Double? {
        get { queryPresentation.progress }
        set { queryPresentation.progress = newValue }
    }
    public private(set) var queryMessage: LocalizedStringResource? {
        get { queryPresentation.message }
        set { queryPresentation.message = newValue }
    }
    @ObservationIgnored private var firstPageTask: Task<HTTPResponseDiagnostics.CapturedResult<MediaPage>, Never>?
    private let querySession: LibraryQuerySession
    private let preferencesStore: LibraryBrowsePreferencesStore
    private let preferenceAccountID: String
    private let settingsNamespace: String?
    public let presentation: LibraryPresentationSettingsModel

    public var recommendedRowsAddress: String {
        LibraryPresentationSettings.rowAddress(accountID: preferenceAccountID, libraryID: containerID)
    }

    public func visibleRecommendedRows(_ rows: [LibrarySection]) -> [LibrarySection] {
        presentation.settings.visibleRows(rows, at: recommendedRowsAddress).map {
            $0.resolvingCollectionCovers(presentation.settings.collectionCoverLayout(
                at: collectionCoverAddress(rowID: $0.id)
            ))
        }
    }

    public func collectionCoverAddress(rowID: String = "") -> String {
        LibraryPresentationSettings.collectionCoverAddress(
            accountID: preferenceAccountID, libraryID: containerID, rowID: rowID
        )
    }

    public var showsCollectionCoverLayout: Bool { browseScope == .library && browseKind == .collection }

    public var collectionCoverLayout: CollectionCoverLayout {
        get { presentation.settings.collectionCoverLayout(at: collectionCoverAddress()) }
        set { presentation.settings.collectionCoverLayouts[collectionCoverAddress()] = newValue }
    }

    // Replaced only before the first-page state is published, never during paging.
    @ObservationIgnored private var initialCollectionCovers: [MediaItem]?
    private var firstPageCardStyle: LibrarySection.Style = .poster

    public var gridStyle: LibrarySection.Style {
        showsCollectionCoverLayout ? collectionCoverLayout.style(for: initialCollectionCovers ?? []) : firstPageCardStyle
    }
    private var capabilitiesRevision: Int {
        get { queryPresentation.capabilitiesRevision }
        set { queryPresentation.capabilitiesRevision = newValue }
    }
    @ObservationIgnored private var browseVisible = false
    @ObservationIgnored private var watchQueryDirty = false
    @ObservationIgnored private var needsRefreshRetry = false
    @ObservationIgnored private var watchRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var recommendationsDirty = false
    @ObservationIgnored private var recommendationWatchRevision = 0
    @ObservationIgnored private var recommendationTask: (id: UUID, task: Task<Void, Never>)?

    public var queryCapabilities: LibraryQueryCapabilities {
        guard browseScope == .library, contentMode == .titles else { return LibraryQueryCapabilities() }
        return (provider as? any MediaLibraryQueryProviding)?
            .libraryQueryCapabilities(in: containerID, kind: containerKind) ?? LibraryQueryCapabilities()
    }

    public var showsFilterMenu: Bool {
        queryCapabilities.filters.count > 1 || queryCapabilities.supportsGenres || queryCapabilities.supportsYears
    }
    public private(set) var contentMode: LibraryContentMode = .titles
    public private(set) var recommendationState: LoadState<[LibrarySection]> = .idle
    public private(set) var recommendationDiagnostic: LibraryLoadDiagnostic?
    public var recommendationError: AppError? { recommendationDiagnostic?.failures.first?.error }
    public var recommendationsServerUnreachable: Bool {
        guard let failures = recommendationDiagnostic?.failures else { return false }
        return Set(failures.map(\.section)) == [.continueWatching, .recommendations, .recentlyAdded]
            && failures.allSatisfy { $0.error == .serverUnreachable }
    }
    public var browseDiagnostic: LibraryLoadDiagnostic? { queryPresentation.failureDiagnostic }
    public var collectionProgress: LibraryCollectionProgress? { queryPresentation.collectionProgress }
    public var collectionScanIncomplete: Bool { queryPresentation.collectionScanIncomplete }

    public var supportsRecommendations: Bool {
        browseScope == .library && provider.kind != .mediaShare
            && [.movie, .series, .video, .mixedLibrary].contains(containerKind)
    }

    public var supportsCollections: Bool {
        browseScope == .library && (containerKind == .movie || containerKind == .series)
            && (provider as? any CapabilityReporting)?.capabilities.contains(.libraryCollections) == true
    }

    public var supportsPlaylists: Bool {
        browseScope == .library && (containerKind == .movie || containerKind == .series)
            && (provider as? any CapabilityReporting)?.capabilities.contains(.videoPlaylists) == true
    }

    public var supportedContentModes: [LibraryContentMode] {
        if browseScope == .library && containerKind == .mixedLibrary { return [.titles, .folders, .recommended] }
        return (supportsRecommendations ? [.recommended] : []) + [.titles]
            + (supportsCollections ? [.collections] : [])
            + (supportsPlaylists ? [.playlists] : [])
    }

    public var availableContentModes: [LibraryContentMode] {
        presentation.settings.visibleModes(supported: supportedContentModes)
    }

    /// Invalidates cells only when replacing the browsing destination/order.
    /// Background catalog refreshes retain this generation and existing slots.
    public private(set) var contentGeneration = 0

    public var emptyMessage: LocalizedStringResource {
        if browseScope == .collectionMembers { return "This collection is empty." }
        if browseScope == .playlistMembers { return "This playlist is empty." }
        switch contentMode {
        case .recommended: return "No recommendations in this library."
        case .titles, .folders: return filters.isEmpty ? "This library is empty." : "No titles match these filters."
        case .collections: return "No collections in this library."
        case .playlists: return "No playlists in this library."
        }
    }

    private let provider: any MediaProvider
    private let pendingWatchMutations: @Sendable () async -> [WatchMutation]
    private let containerID: String
    private let containerKind: MediaItemKind
    public let browseScope: LibraryBrowseScope
    /// Only playlist-member grids expose a playback origin. The sort is ignored
    /// by their provider, so the index is the server's authored position.
    public func playlistOrigin(at index: Int) -> VideoPlaylistPlaybackOrigin? {
        guard browseScope == .playlistMembers, let item = item(at: index),
              let accountID = sourceAccountID ?? item.sourceAccountID else { return nil }
        return VideoPlaylistPlaybackOrigin(
            playlistID: containerID, accountID: accountID,
            index: index, totalCount: totalCount, item: item.taggingSource(accountID)
        )
    }
    private let firstPageSize: Int
    private let subsequentPageSize: Int
    private let defaults: UserDefaults
    /// The account this library belongs to, stamped onto every emitted item so a
    /// tapped grid cell routes to the right provider. `nil` outside aggregated flows.
    private let sourceAccountID: String?

    /// The order the grid is currently sorted by. Changing it via `setSort`
    /// restarts paging and remembers the choice for this library/account/profile.
    public private(set) var sort: CoreModels.SortDescriptor

    /// The A–Z fast-scroll rail's jump targets: for each present letter, the
    /// grid index of its first item in the current sort. Populated (once, off the
    /// first page) only when sorting by **name** and the library is big enough to
    /// be worth an index; empty for every other sort, so the rail simply hides.
    public let alphabet = LibraryAlphabetState()
    public var letterEntries: [LibraryLetterIndexEntry] { alphabet.entries }

    /// Whether the trailing alphabet rail should be shown — true only when a
    /// name-sort letter index resolved with at least a couple of letters.
    public var showsLetterRail: Bool { letterEntries.count > 1 }
    /// Scan-completion refresh is relevant only to the device-local SMB catalog.
    public var isMediaShare: Bool { provider.kind == .mediaShare }
    /// Stable share id used to select this grid's status from ShareScanStatusModel.
    public var sourceServerID: String { provider.session.server.id }
    /// An aggregate's session represents its first source, not necessarily the one that failed.
    public var singleSourceServer: MediaServer? {
        if let aggregate = provider as? AggregatedLibraryProvider,
           let first = aggregate.sources.first,
           aggregate.sources.contains(where: { $0.accountID != first.accountID }) { return nil }
        return provider.session.server
    }
    public private(set) var errorServers: [MediaServer] = []

    private func failureServers(for error: Error) -> [MediaServer] {
        if let failure = error as? LibrarySourceFailure { return failure.servers }
        if provider is any LibraryQueryFailureRecovering { return [] }
        return [provider.session.server]
    }

    public var availableSortFields: [SortField] {
        _ = capabilitiesRevision
        if browseScope != .library || contentMode == .recommended { return [] }
        if browseKind == .collection { return [.name, .dateAdded] }
        if browseKind == .playlist || contentMode == .folders { return [.name] }
        return (provider as? any MediaSortFieldProviding)?
            .supportedSortFields(in: containerID, kind: containerKind)
            ?? SortField.legacyFields
    }

    private var browseKind: MediaItemKind {
        switch contentMode {
        case .recommended: containerKind
        case .titles: containerKind
        case .collections: .collection
        case .playlists: .playlist
        case .folders: .folder
        }
    }

    public func childFolderLibrary(for item: MediaItem) -> MediaLibrary? {
        MediaFolderNavigation.library(for: item, providerKind: provider.kind, browsingKind: browseKind)
    }

    private var currentSortKeySuffix: String? {
        contentMode == .titles ? sortKeySuffix : nil
    }

    public var fileBrowserLibrary: MediaLibrary? {
        guard browseScope == .library else { return nil }
        guard let browser = provider as? any MediaFileBrowsing else { return nil }
        var library = browser.fileBrowserLibrary
        guard library.id != containerID else { return nil }
        if let accountID = sourceAccountID ?? library.sourceAccountID {
            library.sourceAccountID = accountID
            library.sourceContainerIDByAccount[accountID] = library.id
        }
        return library
    }

    /// Below this library size the alphabet rail isn't worth showing (a short
    /// list scrolls fine on its own) or the round-trips to build it.
    private static let minItemsForLetterRail = 2

    /// In-flight letter-index build, cancelled when the sort changes or the grid
    /// reloads so a stale index never lands over a new sort.
    private var letterIndexTask: Task<Void, Never>?

    /// Page indices whose load is in flight — guards against duplicate requests
    /// for the same page when several of its cells appear at once.
    private var pagesInFlight: Set<Int> = []
    /// Page indices that have been fully loaded.
    private var pagesLoaded: Set<Int> = []
    private var failedPages: Set<Int> = []
    /// Page load tasks keyed by page index. Coalesces concurrent requests for a
    /// page and lets stale/off-screen prefetches be cancelled.
    private var pageTasks: [Int: Task<Void, Never>] = [:]
    private var pageRequestIDs: [Int: UUID] = [:]
    /// Visible-cell reference count per page. Used to keep visible-page loads alive
    /// while allowing off-screen page loads to be cancelled.
    private var visibleCellCountsByPage: [Int: Int] = [:]
    /// Tracks the currently visible indices so repeated `.task(id:)` restarts for
    /// the same cell don't inflate `visibleCellCountsByPage`. Kept out of
    /// observation: it mutates on every cell appear/disappear (dozens of times a
    /// second while scrolling), and the only thing the UI cares about — the
    /// top-most visible index — is published separately via `topVisibleIndex`, so
    /// observing this raw set would needlessly churn the alphabet rail.
    @ObservationIgnored private var visibleIndices: Set<Int> = []
    /// Last index whose cell appeared. Large jumps imply a fast scroll and trigger
    /// deeper look-ahead prefetching.
    private var lastAppearedIndex: Int?
    /// Request token for first-page loads and background refreshes, separate from
    /// the still-visible grid's generation. A rapid sort toggle (or a
    /// container change) can leave two first-page loads in flight on a slow/large
    /// library; each runs as its own unstructured `Task`, so neither cancels the
    /// other. Capturing the generation at request time and re-checking it after the
    /// network round-trip guarantees only the newest load applies its results —
    /// otherwise an older response could paint stale-sorted items over the grid.
    @ObservationIgnored private var loadGeneration = 0

    /// Distinguishes this grid's remembered sort from other grids of the same kind.
    ///
    /// Used only to migrate the default profile's legacy per-kind sort.
    private let sortKeySuffix: String?

    public init(
        provider: any MediaProvider,
        containerID: String,
        containerKind: MediaItemKind,
        pageSize: Int = PageRequest.defaultLimit,
        defaults: UserDefaults = .standard,
        sortKeySuffix: String? = nil,
        sourceAccountID: String? = nil,
        browseScope: LibraryBrowseScope = .library,
        initialContentMode: LibraryContentMode? = nil,
        settingsNamespace: String? = nil,
        presentation: LibraryPresentationSettingsModel? = nil,
        pendingWatchMutations: @escaping @Sendable () async -> [WatchMutation] = { [] }
    ) {
        self.provider = provider
        self.pendingWatchMutations = pendingWatchMutations
        self.containerID = containerID
        self.containerKind = containerKind
        self.browseScope = browseScope
        let tuned = Self.tunedPageSizes(for: pageSize)
        self.firstPageSize = tuned.first
        self.subsequentPageSize = tuned.subsequent
        self.defaults = defaults
        self.sortKeySuffix = sortKeySuffix
        self.sourceAccountID = sourceAccountID
        self.settingsNamespace = settingsNamespace
        self.presentation = presentation ?? LibraryPresentationSettingsModel(
            store: LibraryPresentationSettingsStore(defaults: defaults, namespace: settingsNamespace)
        )
        self.preferencesStore = LibraryBrowsePreferencesStore(namespace: settingsNamespace, defaults: defaults)
        self.preferenceAccountID = sourceAccountID ?? "\(provider.session.server.id):\(provider.session.userID)"
        self.querySession = LibraryQuerySession(provider: provider, containerID: containerID, kind: containerKind)
        self.sort = browseScope != .library
            ? .default
            : Self.loadSort(for: containerKind, suffix: sortKeySuffix, from: defaults)
        if !availableSortFields.contains(sort.field) {
            let field = availableSortFields.first ?? .name
            self.sort = CoreModels.SortDescriptor(field: field, direction: field.defaultDirection)
        }
        let defaultMode = availableContentModes.first ?? .titles
        self.contentMode = initialContentMode.flatMap {
            availableContentModes.contains($0) ? $0 : nil
        } ?? defaultMode
        if contentMode == .titles { restorePreferences() }
        observeWatchHistory()
    }

    private func observeWatchHistory() {
        guard let history = provider.trackerWatchHistory else { return }
        withObservationTracking {
            _ = history.revision
        } onChange: { [weak self, weak history] in
            Task { @MainActor in
                guard let self, let history else { return }
                self.observeWatchHistory()
                let visible = self.browseVisible
                self.cancelPendingQuery()
                self.browseVisible = visible
                self.recommendationGeneration += 1
                self.recommendationWatchRevision += 1
                self.recommendationsDirty = true
                self.recommendationState = .idle
                self.watchQueryDirty = true
                for slot in self.slots.values {
                    if let item = slot.item { slot.item = history.enabled ? history.project(item) : nil }
                }
                guard visible else { return }
                await self.loadFirstPageIfNeeded()
            }
        }
    }

    /// The item at `index`, or `nil` if it hasn't been loaded yet (placeholder).
    public func item(at index: Int) -> MediaItem? {
        slots[index]?.item
    }

    /// The observable slot backing `index`, or `nil` when out of range. The grid
    /// passes this into a per-cell view that observes only `slot.item`, so filling
    /// one slot re-renders just that cell.
    public func slot(at index: Int) -> LibrarySlot? {
        guard index >= 0, index < totalCount else { return nil }
        if let slot = slots[index] { return slot }
        let slot = LibrarySlot()
        slots[index] = slot
        return slot
    }

    /// Number of items actually loaded so far (non-placeholder). Test/diagnostic.
    public var loadedCount: Int { slots.values.reduce(0) { $0 + ($1.item == nil ? 0 : 1) } }

    /// Called when a cell leaves the visible viewport. Used to cancel stale,
    /// off-screen page loads so bandwidth/CPU goes to visible content.
    public func itemDisappeared(at index: Int, generation: Int? = nil) {
        guard index >= 0, generation == nil || generation == contentGeneration else { return }
        let page = pageForIndex(index)
        guard visibleIndices.remove(index) != nil else { return }
        updateTopVisibleIndex()
        let remaining = max(0, (visibleCellCountsByPage[page] ?? 0) - 1)
        if remaining == 0 {
            visibleCellCountsByPage[page] = nil
            if !pagesLoaded.contains(page) {
                cancelPageLoad(page)
            }
        } else {
            visibleCellCountsByPage[page] = remaining
        }
        let centerPage = lastAppearedIndex.map(pageForIndex) ?? page
        pruneInFlightPages(around: centerPage, lookAhead: 1)
    }

    /// Loads the first page unless this model already holds one.
    ///
    /// SwiftUI cancels a `.task` when its view is covered by a push and runs it
    /// again when the view reappears, so a grid's `.task` fires every time the
    /// user comes back from a detail page. Calling ``loadFirstPage()`` there
    /// re-entered `.loading` and cleared the slots, which swapped the whole grid
    /// for a spinner — destroying the `ScrollView` and returning the user to the
    /// top of a library they had scrolled deep into. Reappearing is not a reason
    /// to refetch; a genuine refresh has its own entry points
    /// (``loadFirstPage()`` for pull-to-refresh or a sort change, and
    /// ``refreshAfterCatalogChange()`` after a scan).
    public func loadFirstPageIfNeeded() async {
        browseVisible = true
        if contentMode == .recommended {
            await loadRecommendationsIfNeeded()
            return
        }
        guard !queryPresentation.firstPageLoading else { return }
        if collectionScanIncomplete {
            await loadFirstPage()
            return
        }
        switch state {
        case .loaded:
            // Already showing this library. Keep the presentation, and with it the
            // scroll position, exactly as the user left it.
            if watchQueryDirty { await refreshAfterCatalogChange(preservingFileFacts: true) }
            return
        case .idle, .loading, .empty, .failed:
            // An empty or failed library keeps retrying on reappear: there is no
            // scroll position or content to lose, and a bounce out and back is a
            // reasonable way for the user to ask again. This matches what the tvOS
            // grid already did inline.
            await loadFirstPage()
        }
    }

    /// Loads (or reloads) the first page and sizes the grid to the full library.
    public func loadFirstPage() async {
        let retriesFailedQuery: Bool
        if case .failed = state { retriesFailedQuery = true }
        else { retriesFailedQuery = false }
        firstPageTask?.cancel()
        loadGeneration += 1
        contentGeneration += 1
        let generation = loadGeneration
        let mode = contentMode
        queryPresentation.firstPageLoading = true
        defer {
            if generation == loadGeneration {
                firstPageTask = nil
                queryPresentation.firstPageLoading = false
                queryPresentation.collectionProgress = nil
                if state == .loading { state = .idle }
            }
        }
        state = .loading
        errorServers = []
        slots = [:]
        initialCollectionCovers = nil
        firstPageCardStyle = .poster
        totalCount = 0
        pageError = nil
        queryPresentation.failureDiagnostic = nil
        queryPresentation.collectionProgress = nil
        queryPresentation.collectionScanIncomplete = false
        needsRefreshRetry = false
        queryMessage = nil
        queryProgress = nil
        cancelAllPageLoads()
        pagesInFlight = []
        pagesLoaded = []
        failedPages = []
        visibleCellCountsByPage = [:]
        visibleIndices = []
        topVisibleIndex = nil
        reportedViewportIndex = nil
        lastAppearedIndex = nil
        letterIndexTask?.cancel()
        alphabet.reset()
        await noteInteractiveBrowseActivity()
        guard !Task.isCancelled, generation == loadGeneration else { return }
        PlozzLog.app.info(
            "LibraryBrowse: loading first page for \(containerID) (\(containerKind.rawValue)) firstPage=\(firstPageSize) steadyPage=\(subsequentPageSize)"
        )
        var captured: HTTPResponseDiagnostics.CapturedResult<MediaPage>?
        do {
            if retriesFailedQuery {
                await querySession.invalidate()
                guard !Task.isCancelled, generation == loadGeneration else { return }
            }
            if let source = provider as? any MediaLibraryQueryProviding, mode == .titles {
                let before = availableSortFields
                try await source.prepareLibraryQueryCapabilities()
                guard !Task.isCancelled, generation == loadGeneration else { return }
                capabilitiesRevision += 1
                if before != availableSortFields { restorePreferences() }
            }
            if watchQueryDirty {
                await querySession.invalidate(preservingFileFacts: true)
                guard !Task.isCancelled, generation == loadGeneration else { return }
                watchQueryDirty = false
            }
            let request = pageRequest(forPage: 0)
            let task = Task {
                await HTTPResponseDiagnostics.capture {
                    try await Self.fetchPage(
                        provider: provider,
                        querySession: querySession,
                        containerID: containerID,
                        containerKind: containerKind,
                        browseScope: browseScope,
                        contentMode: mode,
                        request: request,
                        priority: .userInitiated,
                        progress: { [weak self] completed, total in
                            await self?.reportQueryProgress(completed, total: total, generation: generation)
                        },
                        collectionProgress: { [weak self] progress in
                            await self?.reportCollectionProgress(progress, generation: generation)
                        }
                    )
                }
            }
            firstPageTask = task
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled, generation == loadGeneration else { return }
            if result.isCancelled { return }
            captured = result
            let response = try result.result.get()
            let items = try await preparingCollectionCovers(response.items, generation: generation)
            guard !Task.isCancelled, generation == loadGeneration else { return }
            let page = MediaPage(items: items, startIndex: response.startIndex, totalCount: response.totalCount)
            resize(to: page.totalCount)
            fill(page)
            pagesLoaded.insert(0)
            queryPresentation.collectionScanIncomplete = false
            state = page.totalCount == 0 ? .empty : .loaded(page.totalCount)
            queryProgress = nil
            loadLetterIndexIfNeeded()
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation == loadGeneration else { return }
            let underlying = LibrarySourceFailure.underlying(error)
            guard (underlying as? AppError) != .cancelled else { return }
            errorServers = failureServers(for: error)
            queryProgress = nil
            queryMessage = (underlying as? LibraryQueryFailure)?.message
            let failure = recordBrowseFailure(error, mode: mode, captured: captured)
            if collectionScanIncomplete, totalCount > 0 {
                pageError = failure
            } else {
                state = .failed(failure)
            }
        }
    }

    /// Silently replace stale sparse pages after an SMB catalog scan completes.
    /// Unlike `loadFirstPage`, this keeps the current loaded/empty presentation
    /// until the fresh first page arrives, avoiding a full-screen loading flash.
    /// Resetting `pagesLoaded` ensures any currently-visible deeper page refetches
    /// against the new catalog instead of retaining pre-scan cards.
    public func refreshAfterCatalogChange(preservingFileFacts: Bool = false) async {
        if !preservingFileFacts {
            queryPresentation.facetsRevision += 1
            queryPresentation.facetsTask?.cancel()
            queryPresentation.facetsTask = nil
            queryPresentation.hasLoadedFacets = false
            facetsLoading = false
            facetsError = nil
        }
        let facetsRevision = queryPresentation.facetsRevision
        await refreshCatalogPages(preservingFileFacts: preservingFileFacts)
        if !preservingFileFacts, facetsRevision == queryPresentation.facetsRevision {
            await loadQueryFacetsIfNeeded()
        }
    }

    private func refreshCatalogPages(preservingFileFacts: Bool) async {
        switch state {
        case .idle, .loading: return
        case .loaded, .empty, .failed: break
        }
        loadGeneration += 1
        let generation = loadGeneration
        let mode = contentMode
        let sortAtRequest = sort
        await querySession.invalidate(preservingFileFacts: preservingFileFacts)
        guard !Task.isCancelled, generation == loadGeneration else { return }
        watchQueryDirty = false
        do {
            let firstPage = try await Self.fetchPage(
                provider: provider,
                querySession: querySession,
                containerID: containerID,
                containerKind: containerKind,
                browseScope: browseScope,
                contentMode: mode,
                request: pageRequest(forPage: 0),
                priority: .userInitiated
            )
            guard !Task.isCancelled, generation == loadGeneration else { return }
            var refreshed: [Int: MediaPage] = [0: firstPage]
            // The viewport can move while the refresh awaits a page. Include the
            // latest visible pages before committing so focused slots stay loaded.
            while let pageIndex = Set(visibleIndices.map(pageForIndex))
                .subtracting(refreshed.keys)
                .filter({ startIndex(forPage: $0) < firstPage.totalCount })
                .min() {
                let page = try await Self.fetchPage(
                    provider: provider,
                    querySession: querySession,
                    containerID: containerID,
                    containerKind: containerKind,
                    browseScope: browseScope,
                    contentMode: mode,
                    request: PageRequest(
                        startIndex: startIndex(forPage: pageIndex),
                        limit: pageSpan(forPage: pageIndex),
                        sort: sortAtRequest, filters: filters,
                        collectionPresentation: browseScope == .library && mode == .titles
                            ? .serverDefault : .individualItems
                    ),
                    priority: .userInitiated
                )
                guard !Task.isCancelled, generation == loadGeneration else { return }
                refreshed[pageIndex] = page
            }
            guard !Task.isCancelled, generation == loadGeneration else { return }
            cancelAllPageLoads()
            pagesInFlight = []
            pagesLoaded = []
            failedPages = []
            pageError = nil
            queryPresentation.failureDiagnostic = nil
            queryMessage = nil
            needsRefreshRetry = false
            resize(to: firstPage.totalCount)
            // Native cells observe these objects directly; refresh them in place.
            let refreshedIndices = Set(refreshed.values.flatMap { page in
                page.startIndex..<(page.startIndex + page.items.count)
            })
            for (index, slot) in slots where !refreshedIndices.contains(index) {
                slot.item = nil
            }
            for (index, page) in refreshed.sorted(by: { $0.key < $1.key }) {
                fill(page)
                pagesLoaded.insert(index)
            }
            state = firstPage.totalCount == 0 ? .empty : .loaded(firstPage.totalCount)
            letterIndexTask?.cancel()
            alphabet.reset()
            loadLetterIndexIfNeeded()
        } catch is CancellationError {
            return
        } catch {
            // Keep the still-usable old page on a transient refresh failure; normal
            // page/retry behavior remains available.
            if !Task.isCancelled, generation == loadGeneration {
                let underlying = LibrarySourceFailure.underlying(error)
                guard (underlying as? AppError) != .cancelled else { return }
                watchQueryDirty = true
                needsRefreshRetry = true
                pageError = recordBrowseFailure(error, mode: mode)
                queryMessage = (underlying as? LibraryQueryFailure)?.message
            }
        }
    }

    /// Applies the app's provider-neutral watch-state mutation directly to loaded
    /// slots. Plex, Jellyfin, SMB, and future share transports all use this path, so
    /// badges and progress bars update immediately without a provider refetch.
    public func applyWatchedState(_ mutation: MediaItemMutation) {
        guard let mutation = mutation.allowed(by: provider.trackerWatchHistory) else { return }
        var refreshEpisodeCounts = false
        for slot in slots.values {
            guard let item = slot.item else { continue }
            refreshEpisodeCounts = refreshEpisodeCounts
                || (mutation.refreshEpisodeCounts && mutation.affectsEpisodeCount(in: item))
            let updated = mutation.applied(to: item)
            if updated != item {
                slot.item = updated
            }
        }
        if case .loaded(var sections) = recommendationState {
            for index in sections.indices {
                if mutation.dismissesWatchHistory, sections[index].isWatchHistory {
                    sections[index].items.removeAll(where: mutation.targets)
                }
                sections[index].items = sections[index].items.map { mutation.applied(to: $0) }
            }
            if mutation.dismissesWatchHistory {
                sections.removeAll { $0.isWatchHistory && $0.items.isEmpty }
            }
            recommendationState = sections.isEmpty ? .empty : .loaded(sections)
        }
        guard browseScope == .library else { return }
        watchQueryDirty = true
        recommendationsDirty = true
        recommendationWatchRevision += 1
        if browseVisible, contentMode == .recommended, recommendationTask == nil {
            Task { [weak self] in
                guard let self, self.browseVisible, self.contentMode == .recommended else { return }
                await self.loadRecommendationsIfNeeded()
            }
        }
        if refreshEpisodeCounts || queryDependsOnWatchState { scheduleWatchRefresh() }
    }

    public func watchWriteDidCommit(_ commit: LibraryTitleWatchCommit) {
        guard browseScope == .library else { return }
        func includes(_ kind: MediaItemKind) -> Bool {
            kind == commit.kind || kind == .mixedLibrary || kind == .unknown
        }
        if let aggregate = provider as? AggregatedLibraryProvider {
            guard aggregate.sources.contains(where: {
                commit.accountIDs.contains($0.accountID) && includes($0.kind ?? containerKind)
            }) else { return }
        } else {
            guard includes(containerKind), sourceAccountID.map(commit.accountIDs.contains) != false else { return }
        }
        watchQueryDirty = true
        if queryDependsOnWatchState { scheduleWatchRefresh() }
    }

    private var queryDependsOnWatchState: Bool {
        [.unwatched, .inProgress].contains(filters.filter) || [.progress, .plays, .lastPlayed].contains(sort.field)
    }

    private func scheduleWatchRefresh() {
        guard browseVisible, contentMode == .titles else { return }
        watchRefreshTask?.cancel()
        let generation = loadGeneration
        watchRefreshTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { watchRefreshTask = nil } }
            guard generation == loadGeneration, browseVisible, contentMode == .titles else { return }
            if state == .loading {
                // A first page already in flight may have read the pre-write inventory.
                await loadFirstPage()
            } else {
                await refreshAfterCatalogChange(preservingFileFacts: true)
            }
        }
    }

    /// Builds the alphabet fast-scroll index in the background when the grid is
    /// sorted by name and large enough to warrant it. The provider returns an
    /// empty index for any other sort (or when it can't compute one), so the
    /// rail stays hidden. Runs once per browse session — cheap for Plex (one
    /// facet request), a bounded concurrent count fan-out for Jellyfin — and is
    /// cancelled if the sort changes before it lands.
    private func loadLetterIndexIfNeeded() {
        letterIndexTask?.cancel()
        // A library's title-letter offsets do not describe its scoped collections.
        guard browseScope == .library, contentMode == .titles,
              sort.field == .name, totalCount >= Self.minItemsForLetterRail else {
            alphabet.reset()
            return
        }
        alphabet.isLoading = true
        alphabet.message = nil
        let sortAtRequest = sort
        let queryAtRequest = pageRequest(forPage: 0)
        let generation = contentGeneration
        letterIndexTask = Task { [weak self] in
            guard let self else { return }
            do {
                let entries = try await self.querySession.letterIndex(page: queryAtRequest)
                guard !Task.isCancelled, generation == self.contentGeneration,
                      sortAtRequest == self.sort else { return }
                guard Set(entries.map(\.letter)).count == entries.count,
                      entries.allSatisfy({ $0.startIndex.map { $0 >= 0 && $0 < self.totalCount } ?? true }) else {
                    throw AppError.invalidResponse
                }
                self.alphabet.entries = entries
                self.alphabet.isLoading = false
                self.updateAlphabetPosition()
            } catch {
                guard !Task.isCancelled, generation == self.contentGeneration, sortAtRequest == self.sort else { return }
                PlozzLog.app.error("Library alphabet index failed: \(String(describing: error))")
                self.alphabet.isLoading = false
                self.alphabet.message = "Couldn't load the alphabet index. Try again."
            }
        }
    }

    public func retryLetterIndex() { loadLetterIndexIfNeeded() }

    public func cancelLetterJump() {
        if let page = alphabet.landingPage, (visibleCellCountsByPage[page] ?? 0) == 0 {
            cancelPageLoad(page)
        }
        alphabet.cancelJump()
    }

    public func jumpToLetter(_ letter: String, focusesItem: Bool = true) async -> Int? {
        await beginLetterJump(letter, focusesItem: focusesItem)?.value
    }

    /// Begin feedback and media I/O immediately; only the eventual focus handoff
    /// waits for a native menu to finish dismissing.
    @discardableResult
    public func beginLetterJump(
        _ letter: String, focusesItem: Bool = true, menuPresentationID: UUID? = nil
    ) -> Task<Int?, Never>? {
        guard let entry = letterEntries.first(where: { $0.letter == letter }) else { return nil }
        alphabet.focusesItem = focusesItem
        if alphabet.jumpingTo == letter, let task = alphabet.jumpTask {
            alphabet.menuPresentationID = menuPresentationID
            return task
        }
        cancelLetterJump()
        alphabet.menuPresentationID = menuPresentationID
        let id = alphabet.jumpID
        let generation = contentGeneration
        let requestedSort = sort
        let queryAtRequest = pageRequest(forPage: 0)
        alphabet.jumpingTo = letter
        alphabet.message = nil
        let task = Task<Int?, Never> { [weak self] in
            guard let self else { return nil }
            defer {
                if self.alphabet.jumpID == id {
                    self.alphabet.jumpingTo = nil
                    self.alphabet.jumpTask = nil
                    self.alphabet.landingPage = nil
                }
            }
            do {
                let index: Int?
                if let known = entry.startIndex { index = known }
                else {
                    index = try await self.querySession.letterPosition(letter, page: queryAtRequest)
                }
                guard !Task.isCancelled, self.alphabet.jumpID == id,
                      self.contentGeneration == generation, self.sort == requestedSort else { return nil }
                guard let index else {
                    self.alphabet.message = "No titles under \(letter) in this library."
                    return nil
                }
                guard index >= 0, index < self.totalCount else { throw AppError.conflict }
                let page = self.pageForIndex(index)
                self.alphabet.landingPage = page
                // Deferred resolution may have reconciled a merged cache since
                // this slot was last viewed. Fetch its current landing window.
                if entry.startIndex == nil { self.pagesLoaded.remove(page) }
                if let load = self.startPageLoadIfNeeded(page, priority: .userInitiated) {
                    await load.value
                }
                guard !Task.isCancelled, self.alphabet.jumpID == id,
                      self.contentGeneration == generation, self.sort == requestedSort else { return nil }
                guard self.pagesLoaded.contains(page), self.item(at: index) != nil else {
                    throw AppError.serverUnreachable
                }
                self.prepareJump(toIndex: index)
                self.alphabet.publishDestination(LibraryAlphabetDestination(
                    index: index, focusesItem: self.alphabet.focusesItem))
                return index
            } catch {
                guard !Task.isCancelled, self.alphabet.jumpID == id else { return nil }
                PlozzLog.app.error("Library alphabet jump failed: \(String(describing: error))")
                self.alphabet.message = "Couldn't jump to \(letter). Try again."
                return nil
            }
        }
        alphabet.jumpTask = task
        return task
    }

    /// The rail letter whose range currently contains `index` — the last entry
    /// whose `startIndex` is `<= index`. Drives the "you are here" highlight as
    /// the grid scrolls. `nil` when there is no index or `index` precedes the
    /// first entry.
    public func letter(forIndex index: Int) -> String? {
        var match: String?
        if letterEntries.contains(where: { $0.startIndex == nil }) {
            return item(at: index).map { MediaItemSortOrder.alphabetBucket(for: $0) }
        }
        for entry in letterEntries {
            guard let start = entry.startIndex else { continue }
            if start <= index { match = entry.letter } else { break }
        }
        return match
    }

    private func updateAlphabetPosition() {
        guard !letterEntries.isEmpty else { return }
        alphabet.updatePosition(letter(forIndex: topVisibleIndex ?? 0))
    }

    /// The top-most currently-visible grid index (smallest visible index), used
    /// to keep the rail's current-letter highlight in sync with a manual scroll.
    /// Stored — not computed off `visibleIndices` — so the alphabet rail (its only
    /// observer) re-renders solely when the top row crosses into a new index, not
    /// on every one of the dozens of cell appear/disappear ticks a scroll fires.
    /// Retains its last non-nil value while the grid momentarily recycles every
    /// visible cell, so the highlight doesn't flash back to the first letter
    /// mid-library.
    public private(set) var topVisibleIndex: Int?
    @ObservationIgnored private var reportedViewportIndex: Int?

    /// UIKit may retain an off-screen focused cell among its visible items.
    /// Native grids report their intersecting layout frames instead of that cache.
    public func reportViewport(firstIndex: Int, generation: Int) {
        guard generation == contentGeneration, firstIndex >= 0, firstIndex < totalCount else { return }
        reportedViewportIndex = firstIndex
        updateTopVisibleIndex()
    }

    public func clearReportedViewport() {
        reportedViewportIndex = nil
        updateTopVisibleIndex()
    }

    /// Recompute `topVisibleIndex` from the live visible set, publishing only a
    /// genuine change and never nil-ing out during a transient empty frame, so the
    /// rail highlight stays put and observers aren't churned needlessly.
    private func updateTopVisibleIndex() {
        guard let newTop = reportedViewportIndex ?? visibleIndices.min() else { return }
        if topVisibleIndex != newTop {
            topVisibleIndex = newTop
            updateAlphabetPosition()
        }
    }

    /// Called when the cell at `index` appears. Loads the page that owns `index`
    /// (and prefetches the next page when `index` is in the back half of its
    /// page) so content arrives just ahead of the user's scroll.
    public func itemAppeared(at index: Int, generation: Int? = nil) async {
        guard !Task.isCancelled, state.value != nil, index >= 0, index < totalCount,
              generation == nil || generation == contentGeneration else { return }
        let generation = contentGeneration
        let page = pageForIndex(index)
        if visibleIndices.insert(index).inserted {
            visibleCellCountsByPage[page, default: 0] += 1
            updateTopVisibleIndex()
        }
        await noteInteractiveBrowseActivity()
        guard !Task.isCancelled, generation == contentGeneration,
              visibleIndices.contains(index) else { return }
        await ensurePageLoaded(page)
        guard !Task.isCancelled, generation == contentGeneration else { return }
        let lookAhead = prefetchLookAheadPages(for: index, inPage: page)
        if lookAhead > 0 {
            for offset in 1...lookAhead {
                schedulePageLoad(page + offset)
            }
        }
        pruneInFlightPages(around: page, lookAhead: lookAhead)
        if visibleIndices.contains(index) { lastAppearedIndex = index }
    }

    private func ensurePageLoaded(_ page: Int) async {
        guard let task = startPageLoadIfNeeded(page) else { return }
        await task.value
    }

    private func schedulePageLoad(_ page: Int) {
        _ = startPageLoadIfNeeded(page)
    }

    /// Kicks off loading for the page a rail jump is about to land on — plus the
    /// following page, which covers the rest of the on-screen viewport after a
    /// `.top`-anchored jump — at interactive priority, *before* the scroll
    /// completes. Without this, a deep jump into a large library lands on
    /// non-focusable placeholder cells (pages only load once their cells appear),
    /// so moving focus into the grid can feel stuck until the round-trip finishes.
    /// The target's cells will re-await this same in-flight task when they appear,
    /// so there is no duplicate request; small libraries jump within the first
    /// (already-loaded) page, so this is effectively a no-op for them.
    public func prepareJump(toIndex index: Int) {
        guard index >= 0, index < totalCount else { return }
        let page = pageForIndex(index)
        _ = startPageLoadIfNeeded(page, priority: .userInitiated)
        _ = startPageLoadIfNeeded(page + 1, priority: .userInitiated)
    }

    /// Applies a new sort order: persists the choice and, if it actually changed,
    /// resets paging and reloads the first page so the grid re-sorts from the
    /// top rather than fetching the whole library at once.
    public func setSort(_ newSort: CoreModels.SortDescriptor) async {
        guard availableSortFields.contains(newSort.field), newSort != sort else { return }
        sort = newSort
        savePreferences()
        await loadFirstPage()
    }

    /// Returning from detail keeps this destination's selection. Newly opened
    /// libraries start with the first supported tab in the shared arrangement.
    public func setContentMode(_ newMode: LibraryContentMode) async {
        guard newMode != contentMode, availableContentModes.contains(newMode) else { return }
        contentMode = newMode
        loadGeneration += 1
        firstPageTask?.cancel()
        firstPageTask = nil
        queryPresentation.firstPageLoading = false
        queryPresentation.collectionProgress = nil
        queryPresentation.collectionScanIncomplete = false
        if state == .loading { state = .idle }
        cancelAllPageLoads()
        letterIndexTask?.cancel()
        cancelLetterJump()
        if newMode != .recommended { recommendationTask?.task.cancel() }
        if newMode == .recommended {
            await loadRecommendationsIfNeeded()
            return
        }
        restorePreferences()
        await loadFirstPage()
    }

    public func reconcileContentMode() async {
        guard !availableContentModes.contains(contentMode),
              let first = availableContentModes.first else { return }
        await setContentMode(first)
    }

    private var preferenceAddress: String {
        LibraryBrowsePreferencesStore.address(accountID: preferenceAccountID, libraryID: containerID, mode: contentMode.rawValue)
    }

    private func restorePreferences() {
        let saved = preferencesStore.preferences(at: preferenceAddress)
        let legacy = settingsNamespace == nil
            ? Self.loadSort(for: browseKind, suffix: currentSortKeySuffix, from: defaults) : .default
        let desired = saved?.sort ?? legacy
        let field = availableSortFields.first ?? .name
        sort = availableSortFields.contains(desired.field)
            ? desired : SortDescriptor(field: field, direction: field.defaultDirection)
        filters = contentMode == .titles ? saved?.filters ?? .all : .all
        let capabilities = queryCapabilities
        if !capabilities.filters.contains(filters.filter) { filters.filter = .all }
        if !capabilities.supportsGenres { filters.genre = nil }
        if !capabilities.supportsYears { filters.year = nil }
    }

    private func savePreferences() {
        preferencesStore.save(LibraryBrowsePreferences(sort: sort, filters: filters), at: preferenceAddress)
    }

    public func setFilters(_ value: LibraryFilters) async {
        guard showsFilterMenu, value != filters,
              queryCapabilities.filters.contains(value.filter),
              value.genre == nil || queryCapabilities.supportsGenres,
              value.year == nil || queryCapabilities.supportsYears else { return }
        filters = value
        savePreferences()
        await loadFirstPage()
    }

    public func loadQueryFacetsIfNeeded(retry: Bool = false) async {
        guard !Task.isCancelled, !queryPresentation.hasLoadedFacets || retry,
              queryCapabilities.supportsGenres || queryCapabilities.supportsYears,
              showsFilterMenu, let source = provider as? any MediaLibraryQueryProviding else { return }
        if let pending = queryPresentation.facetsTask {
            await pending.value
            return
        }
        let revision = queryPresentation.facetsRevision
        facetsLoading = true
        facetsError = nil
        let task = Task {
            defer {
                if revision == queryPresentation.facetsRevision {
                    facetsLoading = false
                    queryPresentation.facetsTask = nil
                }
            }
            do {
                let facets = try await source.libraryQueryFacets(in: containerID, kind: containerKind)
                try Task.checkCancellation()
                guard revision == queryPresentation.facetsRevision else { return }
                queryFacets = facets
                queryPresentation.hasLoadedFacets = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, revision == queryPresentation.facetsRevision,
                      (error as? AppError) != .cancelled else { return }
                PlozzLog.app.error("Library facets failed: \(String(describing: error))")
                facetsError = (LibrarySourceFailure.underlying(error) as? AppError) ?? .unknown("")
            }
        }
        queryPresentation.facetsTask = task
        await task.value
    }

    public func cancelPendingQuery() {
        browseVisible = false
        loadGeneration += 1
        if let watchRefreshTask {
            watchQueryDirty = true
            watchRefreshTask.cancel()
            self.watchRefreshTask = nil
        }
        firstPageTask?.cancel()
        firstPageTask = nil
        queryPresentation.firstPageLoading = false
        queryPresentation.collectionProgress = nil
        if state == .loading { state = .idle }
        recommendationTask?.task.cancel()
        cancelAllPageLoads()
        letterIndexTask?.cancel()
        cancelLetterJump()
    }

    public func cancelIndex() async {
        watchRefreshTask?.cancel()
        watchRefreshTask = nil
        firstPageTask?.cancel()
        await querySession.invalidate(preservingFileFacts: true)
        filters = .all
        if !queryCapabilities.nativeSortFields.contains(sort.field) { sort = .default }
        savePreferences()
        await loadFirstPage()
    }

    private func reportQueryProgress(_ completed: Int, total: Int, generation: Int) {
        guard generation == loadGeneration else { return }
        queryProgress = total > 0 ? min(1, Double(completed) / Double(total)) : 0
    }

    private func preparingCollectionCovers(_ items: [MediaItem], generation: Int) async throws -> [MediaItem] {
        guard CollectionCoverLayout.isCollectionGroup(items) else { return items }
        if initialCollectionCovers == nil {
            let prepared = try await CollectionCoverArtwork.preparing(items)
            guard !Task.isCancelled, generation == loadGeneration else { throw CancellationError() }
            if initialCollectionCovers == nil {
                initialCollectionCovers = Array(prepared.prefix(CollectionCoverLayout.sampleLimit))
            }
        }
        var result = items
        for (index, sample) in (initialCollectionCovers ?? []).enumerated()
        where index < result.count && result[index].id == sample.id {
            result[index].primaryImageAspectRatio = sample.primaryImageAspectRatio
        }
        return result
    }

    private func reportCollectionProgress(_ progress: LibraryCollectionProgress, generation: Int) async {
        guard !Task.isCancelled, generation == loadGeneration, contentMode == .collections else { return }
        queryPresentation.collectionScanIncomplete = true
        queryPresentation.collectionProgress = progress
        guard progress.items.count > totalCount else { return }
        let items: [MediaItem]
        do {
            items = try await preparingCollectionCovers(progress.items, generation: generation)
        } catch is CancellationError { return }
        catch {
            PlozzLog.app.error("Unable to prepare progressive collection covers")
            return
        }
        guard !Task.isCancelled, generation == loadGeneration, contentMode == .collections,
              items.count > totalCount else { return }
        let previousCount = totalCount
        resize(to: items.count)
        // The grid count here is confirmed-so-far, never an estimated MediaPage total.
        fill(MediaPage(
            items: Array(items.dropFirst(previousCount)),
            startIndex: previousCount, totalCount: items.count
        ))
        state = .loaded(items.count)
    }

    private var recommendationGeneration = 0

    public func loadRecommendationsIfNeeded() async {
        switch recommendationState {
        case .loaded where !recommendationsDirty: return
        default: await loadRecommendations()
        }
    }

    public func loadRecommendations() async {
        guard supportsRecommendations else { return }
        while !Task.isCancelled {
            let pending: (id: UUID, task: Task<Void, Never>)
            if let existing = recommendationTask {
                if existing.task.isCancelled {
                    await existing.task.value
                    if recommendationTask?.id == existing.id { recommendationTask = nil }
                    if !browseVisible || contentMode != .recommended { return }
                    continue
                }
                pending = existing
            } else {
                let task = Task {
                    while !Task.isCancelled {
                        let revision = recommendationWatchRevision
                        await loadRecommendationSnapshot(watchRevision: revision)
                        guard revision != recommendationWatchRevision,
                              browseVisible, contentMode == .recommended else { return }
                    }
                }
                pending = (UUID(), task)
                recommendationTask = pending
            }
            let task = pending.task
            await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            if recommendationTask?.id == pending.id { recommendationTask = nil }
            if !task.isCancelled { return }
            if !browseVisible || contentMode != .recommended { return }
        }
    }

    private func loadRecommendationSnapshot(watchRevision: Int) async {
        recommendationGeneration += 1
        let generation = recommendationGeneration
        recommendationsDirty = true
        let previousState = recommendationState
        if recommendationState.value == nil { recommendationState = .loading }
        defer {
            if generation == recommendationGeneration, case .loading = recommendationState {
                recommendationState = previousState
            }
        }
        let provider = provider
        let libraryID = containerID
        let kind = containerKind
        let accountID = sourceAccountID
        let limit = 20
        async let recent = HTTPResponseDiagnostics.capture {
            try await provider.libraryRecentlyAddedPage(in: libraryID, kind: kind, startIndex: 0, limit: limit)
        }
        async let continueWatching = HTTPResponseDiagnostics.capture {
            // The aggregate has no catalogue of its own. Its history reader proves
            // membership separately in each underlying account and library.
            if let aggregate = provider as? AggregatedLibraryProvider {
                return try await aggregate.continueWatching(limit: limit, inLibraries: [libraryID])
            }
            return try await provider.viewerContinueWatching(accountID: accountID, limit: limit, inLibraries: [libraryID], separateNextUp: false)
        }
        async let hubs = HTTPResponseDiagnostics.capture {
            try await provider.libraryHubs(libraryID: libraryID, kind: kind, limit: limit)
        }
        let (latestResult, watchingResult, hubResult) = await (recent, continueWatching, hubs)
        guard !Task.isCancelled, generation == recommendationGeneration,
              watchRevision == recommendationWatchRevision,
              !latestResult.isCancelled, !watchingResult.isCancelled, !hubResult.isCancelled else { return }
        let previousSections = recommendationState.value ?? []
        var sections: [LibrarySection] = []
        var failures: [LibraryLoadDiagnostic.Failure] = []
        var failedServers: [MediaServer] = []
        func record(
            _ error: Error, section: LibraryLoadDiagnostic.Section,
            responses: [ResponseDecodingDiagnostic], paging: [LibraryPagingDiagnostic],
            transport: [ResponseTransportDiagnostic], http: [ResponseStatusDiagnostic]
        ) {
            let underlying = LibrarySourceFailure.underlying(error)
            let mapped = (underlying as? AppError) ?? .unknown(underlying.localizedDescription)
            for server in failureServers(for: error) where !failedServers.contains(server) {
                failedServers.append(server)
            }
            failures.append(.init(
                section: section, error: mapped, responses: responses, paging: paging, transport: transport, http: http
            ))
        }
        switch watchingResult.result {
        case .success(let items):
            let scoped = items.filter {
                provider.contains($0, inLibrary: libraryID) && ContinueWatchingPolicy.admits($0)
            }
            if !scoped.isEmpty {
                sections.append(LibrarySection(
                    id: "continueWatching", title: "Continue Watching", localizedTitle: "Continue Watching",
                    style: .landscape, items: scoped.map { item in
                        accountID.map { item.taggingSource($0) } ?? item
                    }
                ))
            }
        case .failure(let error):
            record(error, section: .continueWatching, responses: watchingResult.responses, paging: watchingResult.paging,
                   transport: watchingResult.transport, http: watchingResult.http)
            if provider.trackerWatchHistory?.enabled != true,
               (provider as? AggregatedLibraryProvider)?.sources.contains(where: { $0.provider.trackerWatchHistory?.enabled == true }) != true {
                sections += previousSections.filter { $0.id == "continueWatching" }
            }
        }
        switch hubResult.result {
        case .success(let hubs):
            var occurrences: [String: Int] = [:]
            sections += hubs.compactMap { section -> LibrarySection? in
                guard !section.items.isEmpty else { return nil }
                let key = "\(section.id.utf8.count):\(section.id)\(section.title)"
                let occurrence = occurrences[key, default: 0]
                occurrences[key] = occurrence + 1
                return LibrarySection(
                    id: "hub:\(key):\(occurrence)", title: section.title,
                    localizedTitle: section.localizedTitle, localizedTitleSuffix: section.localizedTitleSuffix,
                    style: section.style,
                    items: section.items.map {
                        let item = $0.libraryID == nil ? $0.taggingLibrary(libraryID) : $0
                        return accountID.map { item.taggingSource($0) } ?? item
                    }
                )
            }
        case .failure(let error):
            record(error, section: .recommendations, responses: hubResult.responses, paging: hubResult.paging,
                   transport: hubResult.transport, http: hubResult.http)
            sections += previousSections.filter { $0.id.hasPrefix("hub:") }
        }
        switch latestResult.result {
        case .success(let page):
            if !page.items.isEmpty {
                sections.append(LibrarySection(
                    id: "recentlyAdded", title: "Recently Added", localizedTitle: "Recently Added",
                    items: page.items.map { item in
                        accountID.map { item.taggingSource($0) } ?? item
                    }
                ))
            }
        case .failure(let error):
            record(error, section: .recentlyAdded, responses: latestResult.responses, paging: latestResult.paging,
                   transport: latestResult.transport, http: latestResult.http)
            sections += previousSections.filter { $0.id == "recentlyAdded" }
        }
        do {
            for index in sections.indices {
                sections[index].items = try await CollectionCoverArtwork.preparing(sections[index].items)
            }
        } catch is CancellationError { return }
        catch {
            PlozzLog.app.error("Unable to prepare collection cover layout")
            return
        }
        guard !Task.isCancelled, generation == recommendationGeneration,
              watchRevision == recommendationWatchRevision else { return }
        if provider.trackerWatchHistory?.enabled != true, sections.contains(where: \.isWatchHistory) {
            let pending = await pendingWatchMutations()
            guard !Task.isCancelled, generation == recommendationGeneration,
                  watchRevision == recommendationWatchRevision else { return }
            if !pending.isEmpty {
                let history = HomeViewModel.PendingHistory(pending)
                for i in sections.indices where sections[i].isWatchHistory {
                    sections[i].items.removeAll(where: history.dismisses)
                }
                sections.removeAll { $0.isWatchHistory && $0.items.isEmpty }
            }
        }
        let firstError = failures.first?.error
        errorServers = failedServers
        recommendationDiagnostic = failures.isEmpty ? nil : .init(provider: provider.kind, failures: failures)
        if let recommendationDiagnostic {
            LibraryDiagnosticJournal.shared.record(recommendationDiagnostic)
            PlozzLog.app.error("Library recommendations failed: \(recommendationDiagnostic.supportText)")
        }
        recommendationsDirty = firstError != nil
        if !sections.isEmpty {
            recommendationState = .loaded(sections)
        } else if let firstError {
            if recommendationState.value == nil {
                guard !Task.isCancelled, generation == recommendationGeneration,
                      watchRevision == recommendationWatchRevision else { return }
                recommendationState = .failed(firstError)
            }
        } else {
            recommendationState = .empty
        }
    }

    public func retryFailedPages() async {
        if collectionScanIncomplete {
            await loadFirstPage()
            return
        }
        if needsRefreshRetry {
            await refreshAfterCatalogChange(preservingFileFacts: true)
            return
        }
        let generation = contentGeneration
        for page in failedPages.sorted() {
            guard !Task.isCancelled, generation == contentGeneration else { return }
            await ensurePageLoaded(page)
        }
    }

    @discardableResult
    private func recordBrowseFailure(
        _ error: Error, mode: LibraryContentMode,
        captured: HTTPResponseDiagnostics.CapturedResult<MediaPage>? = nil
    ) -> AppError {
        let mapped = (LibrarySourceFailure.underlying(error) as? AppError) ?? .unknown("")
        queryMessage = (LibrarySourceFailure.underlying(error) as? LibraryQueryFailure)?.message
        if mapped == .serverUnreachable {
            queryMessage = "Couldn't connect to the server. Check your connection and try again."
        }
        let section: LibraryLoadDiagnostic.Section
        switch browseScope {
        case .collectionMembers: section = .collectionMembers
        case .playlistMembers: section = .playlistMembers
        case .library:
            switch mode {
            case .collections: section = .collections
            case .playlists: section = .playlists
            case .recommended: section = .recommendations
            case .titles, .folders: section = .browse
            }
        }
        let diagnostic = LibraryLoadDiagnostic(provider: provider.kind, operation: .libraryBrowse, failures: [
            .init(
                section: section, error: mapped, responses: captured?.responses ?? [],
                paging: captured?.paging ?? [], transport: captured?.transport ?? [], http: captured?.http ?? []
            )
        ])
        queryPresentation.failureDiagnostic = diagnostic
        LibraryDiagnosticJournal.shared.record(diagnostic)
        PlozzLog.app.error("Library browse failed: \(diagnostic.supportText)")
        return mapped
    }

    private static func defaultsKey(for kind: MediaItemKind, suffix: String?) -> String {
        guard let suffix else { return "LibraryBrowse.sort.\(kind.rawValue)" }
        return "LibraryBrowse.sort.\(suffix)"
    }

    private static func loadSort(
        for kind: MediaItemKind,
        suffix: String?,
        from defaults: UserDefaults
    ) -> CoreModels.SortDescriptor {
        guard
            let data = defaults.data(forKey: defaultsKey(for: kind, suffix: suffix)),
            let descriptor = try? JSONDecoder().decode(CoreModels.SortDescriptor.self, from: data)
        else { return .default }
        return descriptor
    }

    /// Tuned paging plan for library browse. The default provider limit (60) is
    /// split into a small first page for near-instant first paint and a larger
    /// steady-state page size for efficient long-scroll throughput.
    static func tunedPageSizes(for requestedPageSize: Int) -> (first: Int, subsequent: Int) {
        let clamped = max(requestedPageSize, 1)
        guard clamped == PageRequest.defaultLimit else { return (clamped, clamped) }
        let first = min(clamped, 7 * 4)        // 4 visible rows in a 7-column grid.
        let subsequent = min(clamped, 7 * 6)   // 6-row steady-state balance.
        return (max(first, 1), max(subsequent, 1))
    }

    private func pageRequest(forPage page: Int) -> PageRequest {
        PageRequest(
            startIndex: startIndex(forPage: page),
            limit: pageSpan(forPage: page),
            sort: sort,
            filters: browseScope == .library && contentMode == .titles ? filters : .all,
            collectionPresentation: browseScope == .library && contentMode == .titles
                ? .serverDefault : .individualItems
        )
    }

    private func startIndex(forPage page: Int) -> Int {
        if page <= 0 { return 0 }
        return firstPageSize + (page - 1) * subsequentPageSize
    }

    private func pageSpan(forPage page: Int) -> Int {
        page <= 0 ? firstPageSize : subsequentPageSize
    }

    private func pageForIndex(_ index: Int) -> Int {
        guard index >= firstPageSize else { return 0 }
        return 1 + ((index - firstPageSize) / max(subsequentPageSize, 1))
    }

    private func maxLookAheadPages(fromPage page: Int) -> Int {
        guard totalCount > 0 else { return 0 }
        let lastPage = pageForIndex(totalCount - 1)
        return max(0, lastPage - page)
    }

    private func prefetchLookAheadPages(for index: Int, inPage page: Int) -> Int {
        let pageStart = startIndex(forPage: page)
        let pageLength = max(pageSpan(forPage: page), 1)
        let indexInPage = index - pageStart
        var lookAhead = indexInPage >= pageLength / 2 ? 1 : 0
        if let previous = lastAppearedIndex {
            let jump = abs(index - previous)
            if jump >= pageLength * 2 {
                lookAhead = max(lookAhead, 3)
            } else if jump >= pageLength {
                lookAhead = max(lookAhead, 2)
            }
        }
        return min(lookAhead, maxLookAheadPages(fromPage: page))
    }

    private func startPageLoadIfNeeded(_ page: Int, priority forcedPriority: TaskPriority? = nil) -> Task<Void, Never>? {
        guard page >= 0, !collectionScanIncomplete else { return nil }
        let start = startIndex(forPage: page)
        guard start < totalCount else { return nil }
        guard !pagesLoaded.contains(page) else { return nil }
        if let existing = pageTasks[page] { return existing }

        pagesInFlight.insert(page)
        let request = pageRequest(forPage: page)
        let generation = contentGeneration
        let mode = contentMode
        let requestID = UUID()
        pageRequestIDs[page] = requestID
        let priority: TaskPriority = forcedPriority ?? ((visibleCellCountsByPage[page] ?? 0) > 0 ? .userInitiated : .utility)
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performPageLoad(
                page: page, request: request, priority: priority,
                mode: mode, generation: generation, requestID: requestID
            )
        }
        pageTasks[page] = task
        return task
    }

    private func performPageLoad(
        page: Int, request: PageRequest, priority: TaskPriority,
        mode: LibraryContentMode, generation: Int, requestID: UUID
    ) async {
        defer {
            if pageRequestIDs[page] == requestID { finishPageLoad(page) }
        }
        guard !Task.isCancelled, generation == contentGeneration else { return }
        let captured = await HTTPResponseDiagnostics.capture {
            try await Self.fetchPage(
                provider: provider,
                querySession: querySession,
                containerID: containerID,
                containerKind: containerKind,
                browseScope: browseScope,
                contentMode: mode,
                request: request,
                priority: priority
            )
        }
        guard !Task.isCancelled, generation == contentGeneration, !captured.isCancelled else { return }
        do {
            let response = try captured.result.get()
            if response.totalCount != totalCount {
                resize(to: response.totalCount)
                pagesLoaded = Set(pagesLoaded.filter { startIndex(forPage: $0) < response.totalCount })
                failedPages = Set(failedPages.filter { startIndex(forPage: $0) < response.totalCount })
                // Keep `state` (which drives the grid's rendered `0..<total` range)
                // in step with the corrected count — otherwise the grid keeps
                // rendering the old total, leaving new items unreachable or stale
                // placeholder slots behind.
                state = response.totalCount == 0 ? .empty : .loaded(response.totalCount)
            }
            fill(response)
            pagesLoaded.insert(page)
            failedPages.remove(page)
            if failedPages.isEmpty {
                pageError = nil
                queryPresentation.failureDiagnostic = nil
                queryMessage = nil
            }
            cancelOutOfRangeInFlightPages()
        } catch is CancellationError {
            return
        } catch LibraryQueryFailure.restartRequired {
            guard !Task.isCancelled, generation == contentGeneration else { return }
            PlozzLog.app.info("LibraryBrowse: restarting after refined source identities")
            finishPageLoad(page)
            await loadFirstPage()
        } catch {
            guard !Task.isCancelled, generation == contentGeneration else { return }
            failedPages.insert(page)
            pageError = recordBrowseFailure(error, mode: mode, captured: captured)
        }
    }

    private func finishPageLoad(_ page: Int) {
        pageTasks[page] = nil
        pageRequestIDs[page] = nil
        pagesInFlight.remove(page)
    }

    private func cancelPageLoad(_ page: Int) {
        guard !pagesLoaded.contains(page) else { return }
        if let task = pageTasks[page] {
            task.cancel()
            pageTasks[page] = nil
        }
        pageRequestIDs[page] = nil
        pagesInFlight.remove(page)
    }

    private func cancelAllPageLoads() {
        for task in pageTasks.values {
            task.cancel()
        }
        pageTasks = [:]
        pageRequestIDs = [:]
    }

    private func pruneInFlightPages(around page: Int, lookAhead: Int) {
        let minKeep = max(0, page - 1)
        let maxKeep = page + max(lookAhead, 1) + 1
        for candidate in Array(pageTasks.keys) {
            if candidate == alphabet.landingPage { continue }
            if (visibleCellCountsByPage[candidate] ?? 0) > 0 { continue }
            if candidate < minKeep || candidate > maxKeep {
                cancelPageLoad(candidate)
            }
        }
    }

    private func cancelOutOfRangeInFlightPages() {
        for page in Array(pageTasks.keys) where startIndex(forPage: page) >= totalCount {
            cancelPageLoad(page)
        }
    }

    private nonisolated static func fetchPage(
        provider: any MediaProvider,
        querySession: LibraryQuerySession,
        containerID: String,
        containerKind: MediaItemKind,
        browseScope: LibraryBrowseScope,
        contentMode: LibraryContentMode,
        request: PageRequest,
        priority: TaskPriority,
        progress: @escaping @Sendable (Int, Int) async -> Void = { _, _ in },
        collectionProgress: @escaping @Sendable (LibraryCollectionProgress) async -> Void = { _ in }
    ) async throws -> MediaPage {
        // Preserve task-local failure evidence without inheriting the UI actor.
        let task = Task(priority: priority) {
            if browseScope == .collectionMembers {
                return try await fetchCollectionMembers(
                    provider: provider, collectionID: containerID, request: request
                )
            }
            if browseScope == .playlistMembers {
                return try await fetchPlaylistMembers(
                    provider: provider, playlistID: containerID, request: request
                )
            }
            if contentMode == .collections {
                return try await provider.collections(in: containerID, page: request, progress: collectionProgress)
            }
            if contentMode == .playlists {
                return try await provider.videoPlaylists(in: containerID, page: request)
            }
            if contentMode == .folders {
                return try await provider.items(in: containerID, kind: .folder, page: request)
            }
            return try await querySession.page(request, progress: progress)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Some servers cap membership pages below the requested sparse-grid span.
    /// Fill that span in server order rather than leaving its tail as permanent
    /// placeholders after marking the page loaded.
    private nonisolated static func fetchCollectionMembers(
        provider: any MediaProvider, collectionID: String, request: PageRequest
    ) async throws -> MediaPage {
        var items: [MediaItem] = []
        var totalCount: Int?
        while items.count < request.limit {
            try Task.checkCancellation()
            let start = request.startIndex + items.count
            if let totalCount, start >= totalCount { break }
            let page = try await provider.collectionMembers(
                of: collectionID,
                page: PageRequest(startIndex: start, limit: request.limit - items.count)
            )
            guard page.startIndex == start, page.totalCount >= 0,
                  page.items.count <= request.limit - items.count,
                  !page.items.isEmpty || start >= page.totalCount else {
                throw AppError.invalidResponse
            }

            totalCount = page.totalCount
            items.append(contentsOf: page.items)
            if page.items.isEmpty { break }
        }
        return MediaPage(items: items, startIndex: request.startIndex, totalCount: totalCount ?? 0)
    }

    private nonisolated static func fetchPlaylistMembers(
        provider: any MediaProvider, playlistID: String, request: PageRequest
    ) async throws -> MediaPage {
        var items: [MediaItem] = []
        var totalCount: Int?
        while items.count < request.limit {
            try Task.checkCancellation()
            let start = request.startIndex + items.count
            if let totalCount, start >= totalCount { break }
            let page = try await provider.videoPlaylistMembers(
                of: playlistID,
                page: PageRequest(startIndex: start, limit: request.limit - items.count)
            )
            guard page.startIndex == start, page.totalCount >= 0,
                  page.items.count <= request.limit - items.count,
                  !page.items.isEmpty || start >= page.totalCount else {
                throw AppError.invalidResponse
            }
            totalCount = page.totalCount
            items.append(contentsOf: page.items)
            if page.items.isEmpty { break }
        }
        return MediaPage(items: items, startIndex: request.startIndex, totalCount: totalCount ?? 0)
    }

    /// Writes a fetched page's items into their absolute slots. Mutates each
    /// slot's `.item` (per-slot observation) rather than the grid size, so a
    /// fill re-renders only the affected cells — not the whole visible grid.
    private func fill(_ page: MediaPage) {
        if page.startIndex == 0 {
            // A partial page of videos doesn't establish the shape of a combined library.
            firstPageCardStyle = queryCapabilities.isPersonalVideoLibrary ? .landscape
                : page.items.count == page.totalCount ? .poster.forMediaGroup(page.items) : .poster
        }
        guard !page.items.isEmpty else { return }
        for (offset, item) in page.items.enumerated() {
            slot(at: page.startIndex + offset)?.item = tagged(item)
        }
        updateAlphabetPosition()
    }

    /// Stamps an item with this library's owning account (if any).
    private func tagged(_ item: MediaItem) -> MediaItem {
        provider.projectingWatchHistory(sourceAccountID.map(item.taggingSource) ?? item)
    }

    private func noteInteractiveBrowseActivity() async {
        guard let interactive = provider as? any InteractiveBrowseActivityReporting else { return }
        await interactive.noteInteractiveBrowseActivity()
    }

    private func resize(to count: Int) {
        let previousCount = totalCount
        totalCount = count
        if count < previousCount {
            slots = slots.filter { $0.key < count }
            for index in visibleIndices.filter({ $0 >= count }) {
                itemDisappeared(at: index, generation: contentGeneration)
            }
        }
    }
}

/// One grid slot's contents: an `@Observable` box holding the loaded `MediaItem`
/// (or `nil` while it's still a placeholder). Boxing each slot separately means a
/// page fill mutates only the touched slots' `.item`, re-rendering just those
/// cells instead of every cell in the grid.
@MainActor
@Observable
public final class LibrarySlot {
    public var item: MediaItem?
    public init(_ item: MediaItem? = nil) { self.item = item }
}

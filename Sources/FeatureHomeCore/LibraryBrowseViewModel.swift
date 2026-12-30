import Foundation
import Observation
import CoreModels
import CoreNetworking
import CoreUI
import HomeBrowseKit

public enum LibraryBrowseScope: String, Hashable, Sendable {
    case library
    case collectionMembers
    case playlistMembers

    public func cardCaptionView(for mode: LibraryContentMode) -> CardCaptionView {
        self == .library ? mode.cardCaptionView : .browse
    }
}

@MainActor
@Observable
public final class LibraryBrowseViewModel {
    public private(set) var state: LoadState<Int> = .idle

    @ObservationIgnored private var slots: [Int: LibrarySlot] = [:]
    package var allocatedSlotCount: Int { slots.count }
    public private(set) var totalCount: Int = 0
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
        browseScope == .library ? LibraryContentMode.supported(for: containerKind, provider: provider) : [.titles]
    }

    public var availableContentModes: [LibraryContentMode] {
        presentation.settings.visibleModes(supported: supportedContentModes)
    }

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
    /// Providers ignore the grid sort for playlist members, so the index is the position in the
    /// server's playlist.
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
    private let sourceAccountID: String?

    public private(set) var sort: CoreModels.SortDescriptor

    public let alphabet = LibraryAlphabetState()
    public var letterEntries: [LibraryLetterIndexEntry] { alphabet.entries }

    public var showsLetterRail: Bool { letterEntries.count > 1 }
    public var isMediaShare: Bool { provider.kind == .mediaShare }
    public var sourceServerID: String { provider.session.server.id }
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

    private static let minItemsForLetterRail = 2

    private var letterIndexTask: Task<Void, Never>?

    private var pagesInFlight: Set<Int> = []
    private var pagesLoaded: Set<Int> = []
    private var failedPages: Set<Int> = []
    private var pageTasks: [Int: Task<Void, Never>] = [:]
    private var pageRequestIDs: [Int: UUID] = [:]
    private var visibleCellCountsByPage: [Int: Int] = [:]
    @ObservationIgnored private var visibleIndices: Set<Int> = []
    private var lastAppearedIndex: Int?
    @ObservationIgnored private var loadGeneration = 0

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

    public func item(at index: Int) -> MediaItem? {
        slots[index]?.item
    }

    public func slot(at index: Int) -> LibrarySlot? {
        guard index >= 0, index < totalCount else { return nil }
        if let slot = slots[index] { return slot }
        let slot = LibrarySlot()
        slots[index] = slot
        return slot
    }

    public var loadedCount: Int { slots.values.reduce(0) { $0 + ($1.item == nil ? 0 : 1) } }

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

    /// SwiftUI reruns the grid task on return from detail. Showing the loading view again
    /// destroys the scroll view and loses the viewer's position.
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
            if watchQueryDirty { await refreshAfterCatalogChange(preservingFileFacts: true) }
            return
        case .idle, .loading, .empty, .failed:
            await loadFirstPage()
        }
    }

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
                await loadFirstPage()
            } else {
                await refreshAfterCatalogChange(preservingFileFacts: true)
            }
        }
    }

    private func loadLetterIndexIfNeeded() {
        letterIndexTask?.cancel()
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
                // Resolving a deferred letter can change the merged catalog, making
                // an already loaded page stale at the jump target.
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

    public private(set) var topVisibleIndex: Int?
    @ObservationIgnored private var reportedViewportIndex: Int?

    /// UIKit can count an offscreen focused cell as visible, so use frames that intersect the
    /// viewport.
    public func reportViewport(firstIndex: Int, generation: Int) {
        guard generation == contentGeneration, firstIndex >= 0, firstIndex < totalCount else { return }
        reportedViewportIndex = firstIndex
        updateTopVisibleIndex()
    }

    public func clearReportedViewport() {
        reportedViewportIndex = nil
        updateTopVisibleIndex()
    }

    private func updateTopVisibleIndex() {
        guard let newTop = reportedViewportIndex ?? visibleIndices.min() else { return }
        if topVisibleIndex != newTop {
            topVisibleIndex = newTop
            updateAlphabetPosition()
        }
    }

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

    public func prepareJump(toIndex index: Int) {
        guard index >= 0, index < totalCount else { return }
        let page = pageForIndex(index)
        _ = startPageLoadIfNeeded(page, priority: .userInitiated)
        _ = startPageLoadIfNeeded(page + 1, priority: .userInitiated)
    }

    public func setSort(_ newSort: CoreModels.SortDescriptor) async {
        guard availableSortFields.contains(newSort.field), newSort != sort else { return }
        sort = newSort
        savePreferences()
        await loadFirstPage()
    }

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
        let aggregate = provider as? AggregatedLibraryProvider
        let snapshot = await LibraryRecommendationSnapshot.load(
            provider: provider, libraryID: libraryID, kind: kind, accountID: accountID,
            aggregateHistory: aggregate.map { source in
                { @Sendable limit in try await source.continueWatching(limit: limit, inLibraries: [libraryID]) }
            }
        )
        guard !Task.isCancelled, generation == recommendationGeneration,
              watchRevision == recommendationWatchRevision, !snapshot.cancelled else { return }
        var sections = snapshot.sections(
            provider: provider, libraryID: libraryID, accountID: accountID, retaining: recommendationState.value ?? [],
            retainHistory: provider.trackerWatchHistory?.enabled != true &&
                aggregate?.sources.contains(where: { $0.provider.trackerWatchHistory?.enabled == true }) != true
        )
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
        let (watchingResult, hubResult, latestResult) = (snapshot.watching, snapshot.hubs, snapshot.recent)
        if case .failure(let error) = watchingResult.result {
            record(error, section: .continueWatching, responses: watchingResult.responses, paging: watchingResult.paging,
                   transport: watchingResult.transport, http: watchingResult.http)
        }
        if case .failure(let error) = hubResult.result {
            record(error, section: .recommendations, responses: hubResult.responses, paging: hubResult.paging,
                   transport: hubResult.transport, http: hubResult.http)
        }
        if case .failure(let error) = latestResult.result {
            record(error, section: .recentlyAdded, responses: latestResult.responses, paging: latestResult.paging,
                   transport: latestResult.transport, http: latestResult.http)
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

    private func fill(_ page: MediaPage) {
        if page.startIndex == 0 {
            firstPageCardStyle = queryCapabilities.isPersonalVideoLibrary ? .landscape
                : page.items.count == page.totalCount ? .poster.forMediaGroup(page.items) : .poster
        }
        guard !page.items.isEmpty else { return }
        for (offset, item) in page.items.enumerated() {
            slot(at: page.startIndex + offset)?.item = tagged(item)
        }
        updateAlphabetPosition()
    }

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

@MainActor
@Observable
public final class LibrarySlot {
    public var item: MediaItem?
    public init(_ item: MediaItem? = nil) { self.item = item }
}

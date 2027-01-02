import Foundation
import Observation
import CoreModels
import CoreNetworking

public typealias HomeContentPublishing =
    @Sendable (_ continueWatching: [MediaItem], _ latest: [MediaItem]) async -> Void

private actor TrackerPreview {
    private var sources: [Int: (items: [MediaItem], bound: Date?)] = [:]
    private(set) var failed = false
    private var published = false

    func update(_ index: Int, items: [MediaItem]?, bound: Date?, count: Int) -> [[MediaItem]]? {
        guard let items else {
            failed = true
            return nil
        }
        guard !failed, !published else { return nil }
        sources[index] = (items, bound)
        guard sources.count == count, let newestPending = sources.values.compactMap(\.bound).max() else { return nil }
        let groups = (0..<count).map { index in
            sources[index]?.items.filter { ($0.lastPlayedAt ?? .distantPast) > newestPending } ?? []
        }
        guard groups.contains(where: { !$0.isEmpty }) else { return nil }
        published = true
        return groups
    }
}

@MainActor
private final class HeroExposureState {
    private static var states: [String: HeroExposureState] = [:]
    private static var scopeOrder: [String] = []
    private let scopeOwner: (any HomeContentStoring)?
    var history: HeroExposureHistory

    private(set) var hasLoaded: Bool

    func restoreIfNeeded(_ stored: HeroExposureHistory?) {
        guard !hasLoaded, var stored else { return }
        stored.merge(history)
        history = stored
        hasLoaded = true
    }

    private init(history: HeroExposureHistory?, store: any HomeContentStoring) {
        self.history = history ?? HeroExposureHistory()
        self.hasLoaded = history != nil
        // Retain instance-backed stores to prevent address reuse. A file path stays stable
        // after its reader is released.
        self.scopeOwner = (store as? HomeContentStore)?.isFileBacked == true ? nil : store
    }

    static func state(for store: any HomeContentStoring) -> HeroExposureState {
        let scope = store.persistenceScope
        if let existing = states[scope] { return existing }
        let history: HeroExposureHistory?
        if let durable = store as? HomeContentStore { history = durable.cachedExposure }
        else { history = store.loadHeroExposureHistory() }
        let state = HeroExposureState(history: history, store: store)
        states[scope] = state
        scopeOrder.append(scope)
        while scopeOrder.count > 32 {
            states.removeValue(forKey: scopeOrder.removeFirst())
        }
        return state
    }
}

@MainActor
@Observable
public final class HomeViewModel: HomeContentSnapshotProviding {
    public typealias Content = HomeContent

    package func presentationFallbacks(upcomingAvailable: Bool, preparingLiveTV: Bool) -> HomePresentationRow.Fallbacks {
        guard !isInvalidated, isSnapshotAccessAllowed() else { return .init() }
        let preparingSections = switch state {
        case .idle, .loading: true
        case .loaded: isRefreshing || isShowingCachedSnapshot
        case .empty, .failed: false
        }
        return .init(
            upcoming: upcomingAvailable ? upcoming.homeRowFallback : .hidden,
            loadingLiveTV: preparingLiveTV,
            loadingSections: !hasCompletedHomeLoad && preparingSections
        )
    }

    public func presentationRows(
        rows: [HomeRow], content: Content, visibility: HomeLibraryVisibility,
        liveTV: HomeLiveTVSnapshot = .empty, presentation: LibraryPresentationSettings = .default,
        showsEmptySectionMessages: Bool = true, now: Date = Date(),
        loadingLibraries: [AggregatedLibrary] = [], fallbacks: HomePresentationRow.Fallbacks = .init()
    ) -> [HomePresentationRow] {
        var content = presentedContent(content)
        var rows = rows
        if let droppedShows, droppedShows.hasDroppedShows {
            rows = rows.excludingDroppedShows(droppedShows.isDropped)
        }
        if !loadingLibraries.isEmpty, visibility.usesIndividualHomeRows, content.libraries.isEmpty,
           !hasCompletedHomeLoad, state.value == nil || loadingRows.contains(.libraries),
           !isInvalidated, isSnapshotAccessAllowed() {
            let known = loadingLibraries.filter { library in
                accounts.contains { $0.account.id == library.accountID && $0.account.server.provider == library.providerKind }
            }
            let planned = Self.plannedLibrarySections(libraries: known, visibility: visibility)
            let arrived = Dictionary(content.librarySections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let reserved = Set(planned.map(\.id))
            content.librarySections = planned.map { arrived[$0.id] ?? $0 }
                + content.librarySections.filter { !reserved.contains($0.id) }
        }
        // A retained screen can outlive its catalog grant. Never replay cards authorized
        // only by the previous owner.
        if content.collectionRows.contains(where: { $0.definition.sources.contains(where: \.isMDBList) }) {
            let context = mdbListHome
            content.collectionRows.removeAll { row in
                (!row.items.isEmpty || !row.sourceItems.isEmpty) && !row.canReuseListContent(in: context)
            }
        }
        let releases = homeReleases(for: content, visibility: visibility, now: now)
        let resolved = HomePresentationRow.resolve(
            rows: rows, content: content, visibility: visibility, liveTV: liveTV,
            upcoming: releases,
            fallbacks: fallbacks, presentation: presentation,
            showsEmptySectionMessages: showsEmptySectionMessages, accounts: accounts,
            serverInfo: accounts.sourceServerInfo(), identitySources: identitySources
        )
        upcoming.recordPresentation(resolved, releases: releases)
        return resolved
    }

    public func presentedContent(_ content: Content) -> Content {
        guard let droppedShows, droppedShows.hasDroppedShows else { return content }
        return content.excludingDroppedShows(droppedShows.isDropped)
    }

    public let upcoming = UpcomingFeedModel(cache: .shared)

    @ObservationIgnored public let droppedShows: DroppedShowsModel?
    private var episodeReleaseCheckedThrough = Date()
    private(set) var nextMDBListRefresh: Date?

    func refreshMDBListsIfDue(at deadline: Date, now: Date = Date()) {
        guard nextMDBListRefresh == deadline, deadline <= now, canLoadContent,
              mdbListHome?.isCurrent() == true else { return }
        nextMDBListRefresh = nil
        guard hasMDBListRows else { return }
        scheduleHistoryReload()
    }

    public func homeReleases(
        for content: Content?, visibility: HomeLibraryVisibility, now: Date = Date()
    ) -> UpcomingHomeReleases {
        let history = visibility.isGlobalRowEnabled(.continueWatching) ? content?.continueWatching : nil
        return upcoming.homeReleases(continuingEpisodes: history ?? [], now: now)
    }

    func nextEpisodeBoundary(for visibility: HomeLibraryVisibility) -> Date? {
        let choices = (HomeRowChoice.shared.filter(\.id.isUpcoming) + visibility.upcomingCopies).filter(visibility.isHomeRowVisible)
        guard !choices.isEmpty else { return nil }
        let releases = homeReleases(for: state.value, visibility: visibility, now: episodeReleaseCheckedThrough)
        return choices.compactMap {
            releases.nextEpisodeBoundary(after: episodeReleaseCheckedThrough, including: visibility.upcomingCategories(for: $0.id))
        }.min()
    }

    func recheckEpisodeRelease(at boundary: Date, for visibility: HomeLibraryVisibility) {
        let now = Date()
        guard canLoadContent, currentVisibility() == visibility, boundary <= now,
              boundary > episodeReleaseCheckedThrough else { return }
        scheduleHistoryReload()
        episodeReleaseCheckedThrough = now
        upcoming.refreshIfStale(now: now)
    }

    private var loadedState: LoadState<Content> = .idle
    public private(set) var state: LoadState<Content> {
        get {
            guard historyVersion.authority == trackerWatchHistory?.authorityRevision else { return .idle }
            if case .empty = loadedState, awaitingTrackerRows { return .loaded(Content()) }
            if !isHistoryCurrent, let content = loadedState.value {
                return .loaded(filteringTrackerDismissals(content))
            }
            return loadedState
        }
        set { loadedState = newValue; stateRevision &+= 1 }
    }
    @ObservationIgnored private var stateRevision: UInt64 = 0
    @ObservationIgnored private var reenrichGeneration: UInt64 = 0

    public private(set) var isShowingCachedSnapshot = false
    private var needsInitialLayout: Bool

    package var isAwaitingServerLayout: Bool {
        guard needsInitialLayout, let layout = currentVisibility().rowCustomization else { return false }
        return layout.defaults == .matchServer && layout.resolvedDefaults == nil
    }

    @Observable
    fileprivate final class LiveFeeds {
        var received: Set<HomeRowKind> = []
        var published: Set<HomeRowKind> = []
        var completed = false
        var matchedTrackerAuthority: UInt64?
        var showingTrackerPreview = false
    }

    private let liveFeeds = LiveFeeds()
    @ObservationIgnored private var hasReceivedLiveContent = false
    private var hasCompletedHomeLoad: Bool { liveFeeds.completed }
    @ObservationIgnored private var deferNavigationRefreshGeneration: UInt64 = 0
    @ObservationIgnored private var rowsAwaitingRetry: Set<HomeRowKind> = []
    @ObservationIgnored private var detailResumeByAccount: [String: [MediaItem]] = [:]
    @ObservationIgnored private var lastSourceHistory: [String: [MediaItem]] = [:]
    @ObservationIgnored private var liveHistoryPreviews: [String: [MediaItem]] = [:]
    @ObservationIgnored private nonisolated(unsafe) var historyRemovalTask: Task<Void, Never>?
    private let historyRemovalSync = ContinueWatchingRemovalSync()
    @ObservationIgnored private var historyVisibility: HomeLibraryVisibility?
    public var continueWatchingForDetail: [MediaItem] {
        guard isHistoryCurrent else { return [] }
        let content = state.value
        let visible = hasReceivedLiveContent ? content?.continueWatching ?? [] : []
        let native = accounts.flatMap { detailResumeByAccount[$0.account.id] ?? [] }
        let visibility = currentVisibility()
        let libraryNextUp = (content?.librarySections ?? []).filter {
            visibility.isVisibleOnHome($0.library.key)
        }.flatMap { group in
            group.sections.filter { $0.id == "nextUp" }.flatMap(\.items)
        }.filter {
            $0.isVisibleOnHome { visibility.isVisibleOnHome($0) }
        }
        let serverNextUp = (content?.serverRows ?? []).filter {
            $0.definition.section.kind == .nextUp
        }.flatMap { row in
            row.items.filter {
                row.definition.section.isAccountWideHistory
                    || $0.isVisibleOnHome { visibility.isVisibleOnHome($0) }
            }
        }
        var seen = Set<String>()
        return (visible + native + libraryNextUp + serverNextUp).filter { item in
            seen.insert("\(item.sourceAccountID ?? ""):\(item.id)").inserted
        }
    }
    public private(set) var isRefreshing = false
    public private(set) var isRefreshingContinueWatching = false
    package var isShowingTrackerPreview: Bool { liveFeeds.showingTrackerPreview }
    private var pendingLoadRows: Set<HomeRowKind> = []
    private var awaitingTrackerRows: Bool {
        guard let history = trackerWatchHistory, history.enabled, !accounts.isEmpty,
              liveFeeds.matchedTrackerAuthority != history.authorityRevision,
              loadedState.value?.continueWatching.isEmpty != false else { return false }
        return history.preparingSnapshot || !history.observations.isEmpty
    }

    public var loadingRows: Set<HomeRowKind> {
        awaitingTrackerRows ? pendingLoadRows.union([.continueWatching]) : pendingLoadRows
    }
    public var pendingHeroFeeds: Set<HomeRowKind> {
        var pending = hasCompletedHomeLoad ? [] : Set(HomeRowKind.allCases).subtracting(liveFeeds.received)
        if awaitingTrackerRows { pending.insert(.continueWatching) }
        if isShowingTrackerPreview { pending.remove(.continueWatching) }
        return pending
    }
    public private(set) var rowFailures: [HomeRowKind: AppError] = [:]
    public private(set) var continueWatchingDiagnostic: LibraryLoadDiagnostic?
    public var hasLiveContinueWatching: Bool { isShowingTrackerPreview || (hasReceivedLiveContent && !awaitingTrackerRows) }
    public var hasPersistedSnapshot: Bool { cachedRows != nil }
    /// Empty before the first live load means unknown. Do not use it to clear durable hero
    /// content.
    public var hasCompletedLiveLoad: Bool { hasCompletedHomeLoad }
    @ObservationIgnored private var loadGeneration: UInt64 = 0
    package var isRefreshingRecentlyAdded: Bool {
        isRefreshing && !liveFeeds.published.contains(.recentlyAdded)
    }
    @ObservationIgnored private var receivedLiveRowsVisibility: HomeLibraryVisibility?
    @ObservationIgnored private var mutationsDuringLoad: [MediaItemMutation] = []
    @ObservationIgnored private var loadFailures: [HomeRowKind: AppError] = [:]
    @ObservationIgnored private var receivedLoadProgress = false
    @ObservationIgnored private var hasConfirmedRecentCards = false
    @ObservationIgnored private var deniedAccounts = Set<String>()
    @ObservationIgnored private var sourceFailures: [HomeRowKind: [String: AppError]] = [:]
    @ObservationIgnored private var loadContinueWatchingDiagnostic: LibraryLoadDiagnostic?
    @ObservationIgnored private var needsContentRefresh = false
    public private(set) var watchlistLoadingPlaceholderCount = 0
    @ObservationIgnored private var cachedSnapshotRefreshStarted = false

    public private(set) var skeletonLayout: [HomeRowLayout]

    private let accounts: [ResolvedAccount]
    package var shareAccountIDs: Set<String> {
        Set(accounts.lazy.filter { $0.provider.kind == .mediaShare }.map(\.account.id))
    }
    private let trackerWatchHistory: TrackerWatchHistory?
    private var historyVersion: (authority: UInt64?, revision: UInt64?)
    private var isHistoryCurrent: Bool { historyVersion.revision == trackerWatchHistory?.revision }
    private var trackerOnly: Bool { trackerWatchHistory?.enabled == true }
    private let aggregator: HomeAggregator
    private let layoutStore: HomeLayoutStoring
    private let contentStore: HomeContentStoring
    private let accountsAreResolved: Bool
    private var durableStore: HomeContentStore? { contentStore as? HomeContentStore }
    public private(set) var needsLaunchPreparation = false
    private var cachedRows: Content? {
        guard !isInvalidated, !trackerOnly, isHistoryCurrent, isSnapshotAccessAllowed() else { return nil }
        if let durableStore {
            return durableStore.launchRows(accounts: accountsAreResolved ? accounts : [], visibility: currentVisibility())
        }
        return contentStore.load()
    }

    public func libraryArtworkSource(for library: AggregatedLibrary) -> LibraryArtworkSource? {
        guard let account = accounts.first(where: { $0.account.id == library.accountID }) else {
            return nil
        }
        return LibraryArtworkSource(
            library: library, account: account, scope: contentStore.libraryArtworkScope
        )
    }

    private let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    private let currentVisibility: () -> HomeLibraryVisibility
    private let prepareVisibility: @MainActor (HomeLoadLibraryInventory) async -> Void
    private let sectionDiagnostics: HomeSectionDiagnosticsModel?

    private let pendingWatchMutations: @Sendable () async -> [WatchMutation]

    private let recentlyAppliedRecency: @Sendable () async -> [String: AppliedResumeRecord]
    private let contentPublisher: HomeContentPublishing
    private let onInitialLiveLoadSettled: @MainActor () -> Void
    @ObservationIgnored private var didNotifyInitialLiveLoadSettled = false
    private let policy: ContinueWatchingPolicy
    private let mediaItemActionHandler: (any MediaItemActionHandling)?

    // `nonisolated(unsafe)` so the nonisolated `deinit` can cancel these. Mutated
    // only on the main actor; `deinit` runs after the last reference is gone.
    private nonisolated(unsafe) var aggregationTask: Task<HomeAggregator.Content, Never>?
    private nonisolated(unsafe) var unmergedTask: Task<HomeAggregator.UnmergedContent, Never>?
    private nonisolated(unsafe) var topShelfPublishTask: Task<Void, Never>?
    // Accepted writes may outlive their model. The generation fence must cover replacements
    // even within the same profile.
    @ObservationIgnored private var heroPersistenceTask: Task<Void, Never>?
    @ObservationIgnored private var heroPersistenceGeneration: UInt64 = 0
    @ObservationIgnored private var cachedHeroIsInvalidated = false
    @ObservationIgnored private let heroExposureState: HeroExposureState
    @ObservationIgnored private var heroSessionSeed = UInt64.random(in: .min ... .max)
    private struct HeroLaunchSelectionKey: Hashable {
        var configuration: HeroConfigurationKey
        var disabledLibraryKeys: Set<String>
    }
    @ObservationIgnored private var cachedHeroSelections:
        [HeroLaunchSelectionKey: (items: [MediaItem], retention: HomeContentStore.HeroRetention?)] = [:]
    @ObservationIgnored private var heroExposurePersistenceTask: Task<Void, Never>?
    @ObservationIgnored private var heroExposurePersistenceGeneration: UInt64 = 0
    /// Views stop receiving events while covered by detail or playback. The retained model
    /// still needs completion and server confirmation.
    @ObservationIgnored private nonisolated(unsafe) var watchMutationObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var watchlistProviderObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var mdbListObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var droppedShowsObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var collectionRefreshTask: Task<Void, Never>?
    @ObservationIgnored var collectionRefreshQueue = HomeCollectionRefreshQueue()
    @ObservationIgnored private var collectionRefreshWorkerGeneration: UInt64 = 0
    @ObservationIgnored private var collectionRefreshWaitingForDeadline = false
    @ObservationIgnored private var collectionRefreshNeedsSave = false
    private let profileNamespace: String?
    public let watchlistBrowse: WatchlistBrowseModel

    private nonisolated(unsafe) var reenrichTask: Task<Void, Never>?

    private static let reenrichDebounce: Duration = .milliseconds(200)
    private static let watchlistInteractionSettleInterval: Duration = .milliseconds(350)

    private var lastLoadedVisibility: HomeLibraryVisibility?
    private var lastLoadedAt: Date?
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var loadingVisibility: HomeLibraryVisibility?
    @ObservationIgnored private var retryCancelledPreparation = false
    @ObservationIgnored private var wantsReloadAfterCurrent = false
    @ObservationIgnored private var loadPendingHistoryChange = false
    @ObservationIgnored private var isInvalidated = false
    @ObservationIgnored private var needsReenrichmentAfterPause = false
    private let isLoadingAllowed: @MainActor () -> Bool
    private let isSnapshotAccessAllowed: @MainActor () -> Bool
    private var canLoadContent: Bool { !isInvalidated && isHistoryCurrent && isLoadingAllowed() }

    public init(
        accounts: [ResolvedAccount],
        profileNamespace: String? = nil,
        trackerWatchHistory: TrackerWatchHistory? = nil,
        mdbListHome: MDBListHomeContext? = nil,
        aggregator: HomeAggregator = HomeAggregator(),
        layoutStore: HomeLayoutStoring = HomeLayoutStore(),
        contentStore: HomeContentStoring = NoOpHomeContentStore(),
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        currentVisibility: @escaping () -> HomeLibraryVisibility = { .default },
        prepareVisibility: @escaping @MainActor () async -> Void = {},
        prepareHomeVisibility: (@MainActor (HomeLoadLibraryInventory) async -> Void)? = nil,
        isLoadingAllowed: @escaping @MainActor () -> Bool = { true },
        isSnapshotAccessAllowed: (@MainActor () -> Bool)? = nil,
        sectionDiagnostics: HomeSectionDiagnosticsModel? = nil,
        pendingWatchMutations: @escaping @Sendable () async -> [WatchMutation] = { [] },
        recentlyAppliedRecency: @escaping @Sendable () async -> [String: AppliedResumeRecord] = { [:] },
        mediaItemActionHandler: (any MediaItemActionHandling)? = nil,
        policy: ContinueWatchingPolicy = .default,
        // An unresolved account list can be empty at launch. Only a confirmed empty set
        // permits pruning server rows; the viewer's universal watchlist survives.
        accountsAreResolved: Bool = true,
        contentPublisher: @escaping HomeContentPublishing = { _, _ in },
        onInitialLiveLoadSettled: @escaping @MainActor () -> Void = {},
        droppedShows: DroppedShowsModel? = nil
    ) {
        self.accounts = accounts
        self.droppedShows = droppedShows
        upcoming.droppedShows = droppedShows
        let owner = HomeRecommendationScope()
        recommendationOwner = owner
        recommendationContext = mdbListHome.map { HomeRecommendationScope(sharingLifetimeOf: owner, mdbListHome: $0) } ?? owner
        let history = trackerWatchHistory ?? accounts.lazy.compactMap { $0.provider.trackerWatchHistory }.first
        self.trackerWatchHistory = history
        upcoming.trackerHistory = history
        self.historyVersion = (history?.authorityRevision, history?.revision)
        self.profileNamespace = profileNamespace
        watchlistBrowse = WatchlistBrowseModel(
            store: WatchlistBrowsePreferencesStore(namespace: profileNamespace)
        )
        self.aggregator = aggregator
        self.layoutStore = layoutStore
        self.contentStore = contentStore
        self.accountsAreResolved = accountsAreResolved
        self.heroExposureState = HeroExposureState.state(for: contentStore)
        self.identitySources = identitySources
        self.currentVisibility = currentVisibility
        self.prepareVisibility = prepareHomeVisibility ?? { _ in await prepareVisibility() }
        needsInitialLayout = prepareHomeVisibility != nil && !accounts.isEmpty
        self.isLoadingAllowed = isLoadingAllowed
        self.isSnapshotAccessAllowed = isSnapshotAccessAllowed ?? isLoadingAllowed
        self.sectionDiagnostics = sectionDiagnostics
        self.pendingWatchMutations = { history?.enabled == true ? [] : await pendingWatchMutations() }
        self.recentlyAppliedRecency = { history?.enabled == true ? [:] : await recentlyAppliedRecency() }
        self.policy = policy
        self.contentPublisher = contentPublisher
        self.onInitialLiveLoadSettled = onInitialLiveLoadSettled
        self.mediaItemActionHandler = mediaItemActionHandler
        let persisted = layoutStore.load()
        self.skeletonLayout = persisted.isEmpty ? HomeRowKind.defaultSkeletonLayout : persisted
        needsLaunchPreparation = durableStore?.needsLaunchPreparation == true
        hydrateCachedRows()
        watchMutationObserver = NotificationCenter.default.addObserver(
            forName: .mediaItemDidMutate, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.upcoming.refreshRevision += 1
                if let mutation = MediaItemMutation.from(note) {
                    self.applyWatchedState(mutation)
                } else {
                    self.recommendationContext.refresh()
                    self.scheduleHistoryReload()
                }
            }
        }
        watchlistProviderObserver = NotificationCenter.default.addObserver(
            forName: WatchlistProviderChange.notification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let change = note.object as? WatchlistProviderChange else { return }
                self?.recommendationContext.refresh()
                self?.scheduleCollectionRefresh(after: change)
            }
        }
        mdbListObserver = NotificationCenter.default.addObserver(
            forName: .mdbListCatalogDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isInvalidated, self.recommendationContext.mdbListHome?.isCurrent() == true,
                      self.hasMDBListRows else { return }
                self.setNeedsRefresh()
                if self.canLoadContent { self.scheduleHistoryReload() }
            }
        }
        if droppedShows != nil {
            droppedShowsObserver = NotificationCenter.default.addObserver(
                forName: .droppedShowsDidChange, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isInvalidated else { return }
                    self.publishCurrentContent()
                }
            }
        }
        observeHistoryAuthority()
    }

    private func filteringTrackerDismissals(_ content: Content) -> Content {
        guard let history = trackerWatchHistory, history.enabled else { return content }
        var content = content
        content.continueWatching = history.visibleEntries(content.continueWatching)
        for i in content.serverRows.indices where content.serverRows[i].definition.section.kind.isWatchHistory {
            content.serverRows[i].items = history.visibleEntries(content.serverRows[i].items)
        }
        for i in content.librarySections.indices {
            for j in content.librarySections[i].sections.indices where content.librarySections[i].sections[j].isWatchHistory {
                let items = content.librarySections[i].sections[j].items
                content.librarySections[i].sections[j].items = history.visibleEntries(items)
            }
        }
        for i in content.collectionRows.indices where content.collectionRows[i].definition.sources.allSatisfy(\.isHistoryFeed)
            && !content.collectionRows[i].definition.sources.isEmpty {
            content.collectionRows[i].items = history.visibleEntries(content.collectionRows[i].items)
        }
        return content
    }

    private func observeHistoryAuthority() {
        guard let trackerWatchHistory, !isInvalidated else { return }
        let previousScope = trackerWatchHistory.upcomingReadScope
        withObservationTracking {
            _ = trackerWatchHistory.revision
            _ = trackerWatchHistory.upcomingReadScope
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isInvalidated else { return }
                let sameViewer = self.historyVersion.authority == trackerWatchHistory.authorityRevision
                if !sameViewer || previousScope != trackerWatchHistory.upcomingReadScope {
                    self.upcoming.historyDidChange(sameViewer: sameViewer)
                }
                guard !self.isHistoryCurrent else {
                    self.observeHistoryAuthority()
                    return
                }
                var retained = self.state.value
                if sameViewer, self.hasReceivedLiveContent, !self.isShowingTrackerPreview,
                   let cards = retained?.continueWatching, !cards.isEmpty {
                    let updated = trackerWatchHistory.updatingResumes(in: cards, policy: self.policy)
                    retained?.continueWatching = HomeAggregator.sortedByRecency(updated)
                }
                let needsReload = self.loadPendingHistoryChange || self.isLoading || self.hasCompletedHomeLoad
                    || self.isShowingCachedSnapshot || retained != nil
                self.cancelPendingLoad()
                self.topShelfPublishTask?.cancel()
                self.durableWatchlistSaveTask?.cancel()
                self.heroPersistenceTask?.cancel()
                self.cachedHeroSelections.removeAll()
                self.mutationsDuringLoad = []
                self.historyVersion = (trackerWatchHistory.authorityRevision, trackerWatchHistory.revision)
                self.state = retained.map { .loaded($0) } ?? .idle
                self.detailResumeByAccount = [:]
                self.lastSourceHistory = [:]
                self.liveHistoryPreviews = [:]
                self.serverConfirmedTargets = []
                self.unconfirmedContinueWatchingIDs = []
                if retained == nil {
                    self.liveFeeds.received = []
                    self.liveFeeds.published = []
                    self.hasReceivedLiveContent = false
                    self.liveFeeds.completed = false
                }
                self.isShowingCachedSnapshot = false
                self.lastLoadedVisibility = nil
                self.observeHistoryAuthority()
                if needsReload { await self.load(showLoadingState: retained == nil) }
            }
        }
    }

    private func hydrateCachedRows() {
        if var cached = IOTimingDiagnostics.measure(.homeModelLoad, { cachedRows }) {
            cached.libraries = Self.rehydratedLibraries(
                cached.libraries,
                accounts: accounts
            )
            cached.continueWatching = policy.curated(cached.continueWatching)
            if let mediaItemActionHandler {
                cached.restorePreviewArtwork(using: mediaItemActionHandler)
            }
            let cachedWatchlist = cached.watchlist
            cached.watchlist = Self.resolvedWatchlist(
                candidates: cached.watchlist + cached.latest,
                fetched: cached.watchlist,
                lastKnown: cached.watchlist,
                handler: mediaItemActionHandler
            )
            watchlistLoadingPlaceholderCount = Self.watchlistPlaceholderCount(
                fetched: cachedWatchlist,
                lastKnown: cachedWatchlist,
                visible: cached.watchlist,
                handler: mediaItemActionHandler
            )
            if accounts.isEmpty, accountsAreResolved {
                cached.continueWatching = []
                cached.latest = []
                cached.recentlyAddedCandidates = nil
                cached.libraries = []
                cached.librarySections = []
                scheduleSnapshotClear()
            }
            if !cached.isEmpty {
                receivedLiveRowsVisibility = currentVisibility()
                self.state = .loaded(planningRows(in: cached))
                self.isShowingCachedSnapshot = true
                if !accounts.isEmpty {
                    pendingLoadRows = pendingRows(in: cached)
                }
            }
        }
    }

    deinit {
        recommendationOwner.invalidate()
        historyRemovalTask?.cancel()
        if let watchMutationObserver { NotificationCenter.default.removeObserver(watchMutationObserver) }
        if let watchlistProviderObserver { NotificationCenter.default.removeObserver(watchlistProviderObserver) }
        if let mdbListObserver { NotificationCenter.default.removeObserver(mdbListObserver) }
        if let droppedShowsObserver { NotificationCenter.default.removeObserver(droppedShowsObserver) }
        collectionRefreshTask?.cancel()
        aggregationTask?.cancel()
        unmergedTask?.cancel()
        topShelfPublishTask?.cancel()
        reenrichTask?.cancel()
        durableWatchlistSaveTask?.cancel()
        durableWatchlistRefreshTask?.cancel()
    }

    public var userName: String { accounts.first?.account.userName ?? "" }

    public func rememberLayout(_ layout: [HomeRowLayout]) {
        guard !isRefreshing, layout != skeletonLayout else { return }
        skeletonLayout = layout
        layoutStore.save(layout)
    }

    public func cancelPendingLoad() {
        loadPendingHistoryChange = false
        discardTrackerPreview()
        historyRemovalTask?.cancel()
        loadGeneration &+= 1
        cancelPendingWatchlistLoad()
        loadingVisibility = nil
        wantsReloadAfterCurrent = false
        retryCancelledPreparation = false
        aggregationTask?.cancel()
        unmergedTask?.cancel()
        pendingCatalogRead?.finish()
        collectionRefreshTask?.cancel()
        collectionRefreshTask = nil
        collectionRefreshWorkerGeneration &+= 1
        collectionRefreshWaitingForDeadline = false
        reenrichTask?.cancel()
        reenrichGeneration &+= 1
        needsReenrichmentAfterPause = !isInvalidated
        if !isInvalidated, isLoading { lastLoadedVisibility = nil }
    }

    /// Retire work on scope replacement. A pending load can keep the old model alive past the
    /// account or profile change.
    public func invalidate() {
        upcoming.retire()
        isInvalidated = true
        recommendationOwner.invalidate()
        cancelPendingLoad()
        topShelfPublishTask?.cancel()
        durableWatchlistRefreshTask?.cancel()
        deferNavigationRefreshGeneration &+= 1
    }

    func refreshServerLayoutIfNeeded(for visibility: HomeLibraryVisibility) async {
        guard !Task.isCancelled, !isRefreshing, let lastLoadedVisibility,
              let layout = visibility.rowCustomization?.resolvedDefaults,
              layout != lastLoadedVisibility.rowCustomization?.resolvedDefaults,
              lastLoadedVisibility.intent == visibility.intent,
              currentVisibility() == visibility else { return }
        await loadIfNeeded(for: visibility)
    }

    /// tvOS restarts view tasks on return from detail. Reloading solely on reappearance can
    /// reset focus and replace settled rows with placeholders.
    public func loadIfNeeded(
        for visibility: HomeLibraryVisibility,
        trigger: String = "appear",
        forceRefresh: Bool = false
    ) async {
        guard acceptLoadRequest() else { return }
        if isLoading {
            if !Task.isCancelled { retryCancelledPreparation = true }
            if forceRefresh, receivedLoadProgress {
                wantsReloadAfterCurrent = true
            }
            if loadingVisibility?.intent != visibility.intent {
                wantsReloadAfterCurrent = true
                aggregationTask?.cancel()
                unmergedTask?.cancel()
            }
            return
        }
        if isShowingCachedSnapshot {
            guard !cachedSnapshotRefreshStarted else { return }
            cachedSnapshotRefreshStarted = true
            await load(showLoadingState: false)
            cachedSnapshotRefreshStarted = false
            return
        }
        switch state {
        case .loaded, .empty:
            if lastLoadedVisibility == visibility {
                let age = lastLoadedAt.map { Date().timeIntervalSince($0) }
                let refreshRequested = forceRefresh || needsContentRefresh || visibility.needsRowDayRefresh
                let isStale = refreshRequested || (age ?? .infinity) >= policy.refreshAfter
                ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.refreshLine(
                    trigger: trigger,
                    willReload: isStale,
                    reason: refreshRequested ? "requested" : isStale
                        ? "stale age=\(age.map { String(format: "%.0fs", $0) } ?? "never") > \(Int(policy.refreshAfter))s"
                        : "fresh age=\(age.map { String(format: "%.0fs", $0) } ?? "never")"
                ))
                guard isStale else {
                    armCollectionRefresh()
                    if needsReenrichmentAfterPause {
                        needsReenrichmentAfterPause = false
                        await reenrich()
                    }
                    return
                }
                if trigger == "appear" {
                    deferNavigationRefreshGeneration &+= 1
                    let token = deferNavigationRefreshGeneration
                    try? await Task.sleep(for: .milliseconds(900))
                    guard !Task.isCancelled,
                          deferNavigationRefreshGeneration == token,
                          canLoadContent, lastLoadedVisibility == visibility else { return }
                    await load(showLoadingState: false)
                    return
                }
                await load(showLoadingState: false)
                return
            }
        default:
            break
        }
        ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.refreshLine(
            trigger: trigger,
            willReload: true,
            reason: "visibility-changed-or-not-loaded"
        ))
        let appearedOnce = hasReceivedLiveContent || hasCompletedHomeLoad
        await load(showLoadingState: !appearedOnce)
    }

    public func load() async {
        await load(showLoadingState: true)
    }

    public func setNeedsRefresh() {
        needsContentRefresh = true
    }

    private func acceptLoadRequest() -> Bool {
        guard !isInvalidated, isLoadingAllowed() else { return false }
        if isHistoryCurrent { return true }
        if !Task.isCancelled { loadPendingHistoryChange = true }
        return false
    }

    public func load(showLoadingState requestedLoadingState: Bool) async {
        guard acceptLoadRequest() else { return }
        deferNavigationRefreshGeneration &+= 1
        guard !isLoading else {
            wantsReloadAfterCurrent = true
            return
        }
        recommendationContext.refresh()
        let historyStart = ContinuousClock.now
        let refresh = trackerOnly ? trackerWatchHistory?.diagnosticRefresh : nil
        let startingRevision = historyVersion.revision
        var reportedHistory = false
        let diagnostic = PerformanceDiagnostics.shared.begin(
            .homeLoad, metrics: .init(accounts: accounts.count)
        )
        var diagnosticOutcome = PerformanceDiagnostics.Outcome.cancelled
        var diagnosticMetrics = PerformanceDiagnostics.Metrics()
        defer { diagnostic?.finish(diagnosticOutcome, metrics: diagnosticMetrics) }
        isLoading = true
        needsContentRefresh = false
        needsReenrichmentAfterPause = false
        retryCancelledPreparation = false
        collectionRefreshTask?.cancel()
        collectionRefreshTask = nil
        collectionRefreshWorkerGeneration &+= 1
        collectionRefreshWaitingForDeadline = false
        isRefreshing = true
        isRefreshingContinueWatching = true
        loadGeneration &+= 1
        let generation = loadGeneration
        liveFeeds.published = []
        receivedLoadProgress = false
        mutationsDuringLoad = []
        loadFailures = [:]
        deniedAccounts = []
        sourceFailures = [:]
        loadContinueWatchingDiagnostic = nil
        detailResumeByAccount = [:]
        historyRemovalTask?.cancel()
        liveHistoryPreviews = [:]
        defer {
            if let refresh, !reportedHistory {
                LibraryDiagnosticJournal.shared.recordContinuing(
                    startingRevision != trackerWatchHistory?.revision || wantsReloadAfterCurrent ? .superseded : .cancelled,
                    refresh: refresh, since: historyStart
                )
            }
            discardTrackerPreview()
            if generation == loadGeneration, !isHistoryCurrent {
                loadPendingHistoryChange = true
            }
            // A covered Home view may not see a settings change. The discarded load
            // must schedule its own replacement.
            if canLoadContent, let loadingVisibility, loadingVisibility != currentVisibility() {
                wantsReloadAfterCurrent = true
            }
            isLoading = false
            isRefreshingContinueWatching = false
            loadingVisibility = nil
            retryCancelledPreparation = false
            if wantsReloadAfterCurrent, canLoadContent {
                wantsReloadAfterCurrent = false
                Task { await load(showLoadingState: false) }
            } else {
                wantsReloadAfterCurrent = false
                isRefreshing = false
                armCollectionRefresh()
            }
        }
        var showLoadingState = requestedLoadingState
        loadingVisibility = currentVisibility()
        if needsLaunchPreparation, let durableStore {
            guard isSnapshotAccessAllowed() else { return }
            let intent = currentVisibility().intent
            await HomeContentPrewarmer.shared.prepare { durableStore }
            guard canLoadContent, generation == loadGeneration, isSnapshotAccessAllowed(),
                  currentVisibility().intent == intent else { return }
            if Task.isCancelled {
                if retryCancelledPreparation { wantsReloadAfterCurrent = true }
                return
            }
            heroExposureState.restoreIfNeeded(durableStore.cachedExposure)
            if !isShowingCachedSnapshot, !hasReceivedLiveContent {
                hydrateCachedRows()
                if isShowingCachedSnapshot { showLoadingState = false }
            }
            needsLaunchPreparation = false
        }
        PlozzLog.boot("HomeVM.load START vm=\(UInt(bitPattern: ObjectIdentifier(self).hashValue)) accounts=\(accounts.count) state=\(state.diagnosticName) silent=\(!showLoadingState)")
        let homeLoad = HomeLoadLibraryInventory()
        await prepareVisibility(homeLoad)
        guard canLoadContent, generation == loadGeneration else { return }
        guard !Task.isCancelled else {
            // A replacement task can join before aggregation starts. Retrying cancelled
            // preparation preserves that coalesced request.
            if retryCancelledPreparation { wantsReloadAfterCurrent = true }
            PlozzLog.boot("HomeVM.load CANCELLED-PREPARATION replacement=\(wantsReloadAfterCurrent)")
            return
        }
        needsInitialLayout = false
        let visibility = currentVisibility()
        if let previous = receivedLiveRowsVisibility, previous.disabledKeys != visibility.disabledKeys,
           var content = state.value {
            content.latest = []
            content.recentlyAddedCandidates = nil
            content.collectionRows = []
            content.serverRows = []
            state = .loaded(planningRows(in: content))
        }
        let previousContent = state.value
        let hadLiveContent = hasReceivedLiveContent
        let onScreenWatchlist = previousContent?.watchlist ?? []
        let onScreenContinueWatching = previousContent?.continueWatching ?? []
        loadingVisibility = visibility
        if receivedLiveRowsVisibility?.intent != visibility.intent {
            liveFeeds.received = []
            receivedLiveRowsVisibility = visibility
        }
        let sectionDiagnosticGeneration = sectionDiagnostics?.begin(accounts: accounts, visibility: visibility)
        defer {
            if let sectionDiagnosticGeneration { sectionDiagnostics?.cancel(sectionDiagnosticGeneration) }
        }
        if (showLoadingState || !hasCompletedHomeLoad), !accounts.isEmpty {
            rowFailures = [:]
            continueWatchingDiagnostic = nil
            pendingLoadRows = pendingRows(in: previousContent ?? Content())
            state = .loaded(loadingPresentationContent)
        } else if showLoadingState, !isShowingCachedSnapshot {
            state = .loading
        }

        let accounts = self.accounts
        let namespace = profileNamespace
        var configuredAggregator = self.aggregator
        if !trackerOnly, accounts.count > 1 {
            configuredAggregator.historyOrigin = await Task.detached(priority: .userInitiated) {
                ContinueWatchingOrigin(namespace: namespace, accounts: accounts)
            }.value
            guard canLoadContent, generation == loadGeneration, currentVisibility() == visibility else { return }
        }
        configuredAggregator.previousHistory = !trackerOnly && historyVisibility == visibility ? lastSourceHistory : [:]
        if trackerOnly, onScreenContinueWatching.isEmpty,
           accounts.allSatisfy({ $0.provider.trackerWatchHistory === trackerWatchHistory }) {
            let preview = TrackerPreview()
            let info = accounts.sourceServerInfo()
            let policy = self.policy
            configuredAggregator.onLeadingTrackerItems = { [weak self] index, items, bound in
                let id = accounts[index].account.id
                let tagged = items.map { policy.curated($0).map { $0.taggingSource(id) } }
                guard let groups = await preview.update(index, items: tagged, bound: bound, count: accounts.count) else {
                    if items == nil { await self?.discardTrackerPreview(generation: generation) }
                    return
                }
                let cards = HomeAggregator.mergedHistory(
                    HomeAggregator.interleave(groups), origin: ContinueWatchingOrigin(),
                    serverInfo: { info[$0] }, identitySources: { _ in [] }
                )
                let leading = Array(HomeAggregator.sortedByRecency(cards).prefix(policy.rowLimit))
                await self?.receiveTrackerPreview(leading, preview: preview, generation: generation, visibility: visibility)
            }
        }
        let aggregator = configuredAggregator
        let identitySources = self.identitySources
        let policy = self.policy
        let receiveResume: @Sendable (String, [MediaItem]) async -> Void = { [weak self] accountID, items in
            guard !Task.isCancelled else { return }
            await self?.receiveDetailResume(
                items, accountID: accountID, generation: generation, visibility: visibility
            )
        }
        let receiveProgress: @Sendable (HomeAggregator.Progress) async -> Void = { [weak self] progress in
            guard !Task.isCancelled else { return }
            await self?.receiveProgress(progress, generation: generation, visibility: visibility)
        }
        var content: Content
        var pendingForSections: [WatchMutation] = []
        let recommendationContext = aggregationScope(generation: generation)
        defer { pendingCatalogRead = nil }
        let releaseRows = visibility.collectionSections.isEmpty
            ? UpcomingHomeReleases([]) : homeReleases(for: state.value, visibility: visibility)
        if !visibility.usesIndividualHomeRows {
            let aggregationTask = Task.detached(priority: .userInitiated) {
                await HomeRecommendationScope.$current.withValue(recommendationContext) {
                    await aggregator.content(
                        from: accounts, policy: policy, visibility: visibility, homeLoad: homeLoad,
                        releaseRows: releaseRows,
                        identitySources: identitySources, onContinueWatching: receiveResume,
                        onProgress: receiveProgress
                    )
                }
            }
            self.aggregationTask = aggregationTask
            let merged = await aggregationTask.value
            // SwiftUI may cancel the calling view task during rehosting. Only
            // cancellation of the model-owned aggregation invalidates the work itself.
            guard !aggregationTask.isCancelled, canLoadContent,
                  generation == loadGeneration, currentVisibility() == visibility else { return }
            let pending = await pendingWatchMutations()
            let appliedRecency = await recentlyAppliedRecency()
            guard !aggregationTask.isCancelled, canLoadContent,
                  generation == loadGeneration, currentVisibility() == visibility else { return }
            noteServerConfirmed(merged.continueWatching)
            let reconciledCW = liveFeeds.published.contains(.continueWatching)
                ? state.value?.continueWatching ?? []
                : Self.reconcileContinueWatching(
                merged.continueWatching,
                pending: pending,
                appliedRecency: appliedRecency,
                carryForward: trackerOnly ? [] : (state.value?.continueWatching ?? onScreenContinueWatching),
                serverConfirmed: serverConfirmedTargets
            )
            noteUnconfirmed(reconciled: reconciledCW, fetched: merged.continueWatching)
            Self.logOverlay(fetched: merged.continueWatching, reconciled: reconciledCW, pending: pending)
            let durableWatchlist = watchlistForPublication(
                continueWatching: reconciledCW, latest: merged.latest, fetched: merged.watchlist,
                current: onScreenWatchlist, visibility: visibility
            )
            content = Content(
                continueWatching: reconciledCW,
                latest: merged.latest,
                watchlist: durableWatchlist,
                libraries: merged.libraries,
                recentlyAddedCandidates: merged.recentlyAddedCandidates
            )
        } else {
            let unmergedTask = Task.detached(priority: .userInitiated) {
                await HomeRecommendationScope.$current.withValue(recommendationContext) {
                    await aggregator.unmergedContent(
                        from: accounts, policy: policy, visibility: visibility, homeLoad: homeLoad,
                        releaseRows: releaseRows,
                        identitySources: identitySources, onContinueWatching: receiveResume,
                        onProgress: receiveProgress
                    )
                }
            }
            self.unmergedTask = unmergedTask
            let unmerged = await unmergedTask.value
            guard !unmergedTask.isCancelled, canLoadContent,
                  generation == loadGeneration, currentVisibility() == visibility else { return }
            let pending = await pendingWatchMutations()
            let appliedRecency = await recentlyAppliedRecency()
            guard !unmergedTask.isCancelled, canLoadContent,
                  generation == loadGeneration, currentVisibility() == visibility else { return }
            noteServerConfirmed(unmerged.continueWatching)
            pendingForSections = pending
            let reconciledCW = liveFeeds.published.contains(.continueWatching)
                ? state.value?.continueWatching ?? []
                : Self.reconcileContinueWatching(
                unmerged.continueWatching,
                pending: pending,
                appliedRecency: appliedRecency,
                carryForward: trackerOnly ? [] : (state.value?.continueWatching ?? onScreenContinueWatching),
                serverConfirmed: serverConfirmedTargets
            )
            noteUnconfirmed(reconciled: reconciledCW, fetched: unmerged.continueWatching)
            Self.logOverlay(fetched: unmerged.continueWatching, reconciled: reconciledCW, pending: pending)
            let durableWatchlist = watchlistForPublication(
                continueWatching: reconciledCW, latest: unmerged.latest, fetched: unmerged.watchlist,
                current: onScreenWatchlist, visibility: visibility
            )
            content = Content(
                continueWatching: reconciledCW,
                latest: unmerged.latest,
                watchlist: durableWatchlist,
                libraries: unmerged.libraries,
                mergeLibraries: false,
                librarySections: unmerged.librarySections,
                serverRows: unmerged.serverRows,
                collectionRows: unmerged.collectionRows,
                recentlyAddedCandidates: unmerged.recentlyAddedCandidates
            )
        }
        if diagnostic != nil {
            let failures = Array(loadFailures.values)
                + content.librarySections.flatMap { $0.failures.values }
                + content.serverRows.compactMap(\.failure)
                + content.collectionRows.compactMap(\.failure)
            diagnosticOutcome = failures.isEmpty ? .succeeded
                : failures.allSatisfy { $0 == .cancelled } ? .cancelled : .failed
        }
        if let previousContent, let inventory = retainingInventory(content.libraries, previous: previousContent.libraries) {
            content.libraries = inventory
            if visibility.usesIndividualHomeRows {
                let arrived = Dictionary(content.librarySections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                content.librarySections = Self.plannedLibrarySections(libraries: inventory, visibility: visibility)
                    .compactMap { arrived[$0.id] ?? failedInventoryGroup($0) }
            }
        }
        let hasNoMediaContent = content.isEmpty
        retainUnavailableRecentCards(in: &content, from: previousContent)
        content.sectionIssues = HomeSectionIssueResolver.resolve(
            content: content, failures: loadFailures, visibility: visibility, accounts: accounts
        )
        if let sectionDiagnosticGeneration {
            sectionDiagnostics?.finish(sectionDiagnosticGeneration, issues: content.sectionIssues) { [weak self] in
                await self?.load(showLoadingState: false)
            }
        }
        content.serverRows = retainingServerRowContent(
            content.serverRows, previous: previousContent?.serverRows ?? []
        )
        content.librarySections = retainingLibraryRowContent(
            content.librarySections, previous: previousContent?.librarySections ?? []
        )
        content.collectionRows = retainingCollectionRowContent(
            content.collectionRows, previous: previousContent?.collectionRows ?? []
        )
        content = applyingLoadMutations(to: content, pending: pendingForSections)
        // Reusing cached pages on Home reappearance must not extend their refresh deadline.
        if mdbListHome != nil, content.collectionRows.contains(where: { $0.definition.sources.contains(where: \.isMDBList) }) {
            let now = Date()
            if nextMDBListRefresh.map({ $0 <= now }) ?? true {
                nextMDBListRefresh = now.addingTimeInterval(MDBListHomeContext.refreshInterval)
            }
        } else {
            nextMDBListRefresh = nil
        }
        pendingLoadRows = []
        liveFeeds.showingTrackerPreview = false
        settleTrackerRows()
        rowFailures = loadFailures
        continueWatchingDiagnostic = loadContinueWatchingDiagnostic
        if trackerOnly {
            reportedHistory = true
            LibraryDiagnosticJournal.shared.recordContinuing(.home(
                revision: historyVersion.revision, accounts: accounts.count,
                continuing: content.continueWatching.count, failed: loadFailures[.continueWatching] != nil
            ), refresh: refresh, since: historyStart)
        }
        if content.isEmpty, accounts.isEmpty {
            await scheduleSnapshotClear().value
            guard canLoadContent, generation == loadGeneration, currentVisibility() == visibility else { return }
        } else if hasNoMediaContent, !showLoadingState, !loadFailures.isEmpty,
                  deniedAccounts.isEmpty, var previousContent {
            PlozzLog.boot("HomeVM.load KEEP-CACHED silent-empty vm=\(UInt(bitPattern: ObjectIdentifier(self).hashValue))")
            lastLoadedVisibility = visibility
            lastLoadedAt = Date()
            // Stable rows can survive an outage, but cached Continue Watching is not
            // fresh resume evidence.
            let publication = PerformanceDiagnostics.shared.begin(.homePublish)
            previousContent.continueWatching = content.continueWatching
            previousContent.serverRows = []
            previousContent.collectionRows = []
            previousContent.libraries = content.libraries
            previousContent.librarySections = content.librarySections
            previousContent.latest = content.latest
            previousContent.recentlyAddedCandidates = content.recentlyAddedCandidates
            previousContent = applyingLoadMutations(to: previousContent, pending: pendingForSections)
            previousContent.sectionIssues = content.sectionIssues
            state = .loaded(previousContent)
            publication?.finish(.succeeded)
            if durableStore != nil {
                saveSnapshot(previousContent)
            }
            if diagnosticOutcome == .succeeded { diagnosticOutcome = .failed }
            hasReceivedLiveContent = hadLiveContent
            isShowingCachedSnapshot = false
            notifyInitialLiveLoadSettledIfNeeded()
            return
        }
        hasReceivedLiveContent = loadFailures[.continueWatching] == nil || !content.continueWatching.isEmpty
        liveFeeds.completed = true
        liveFeeds.received = Self.retainedReadyRows(
            Set(HomeRowKind.allCases), content: content, failures: loadFailures, visibility: visibility
        )
        isShowingCachedSnapshot = false
        let publication = PerformanceDiagnostics.shared.begin(.homePublish)
        state = content.isEmpty && watchlistLoadingPlaceholderCount == 0 && rowFailures.isEmpty
            ? .empty
            : .loaded(content)
        publication?.finish(.succeeded)
        if diagnostic != nil { diagnosticMetrics = Self.performanceMetrics(content) }
        lastLoadedVisibility = visibility
        lastLoadedAt = Date()
        if !content.isEmpty || (durableStore != nil && !accounts.isEmpty && (loadFailures.isEmpty || !deniedAccounts.isEmpty)) {
            saveSnapshot(content)
        }
        notifyInitialLiveLoadSettledIfNeeded()
        PlozzLog.boot("HomeVM.load DONE vm=\(UInt(bitPattern: ObjectIdentifier(self).hashValue)) empty=\(content.isEmpty) merged=\(content.mergeLibraries) cw=\(content.continueWatching.count) latest=\(content.latest.count) wl=\(content.watchlist.count) libs=\(content.libraries.count) sections=\(content.librarySections.count)")
        publishCurrentContent()
        if !trackerOnly, accounts.count > 1, !aggregator.historyOrigin.isEmpty, !liveHistoryPreviews.isEmpty,
           let handler = mediaItemActionHandler as? any HistoryRemovalSyncHandling {
            let previews = liveHistoryPreviews
            historyRemovalTask = Task { [weak self, historyRemovalSync] in
                await historyRemovalSync.reconcile(previews: previews, accounts: accounts, namespace: namespace,
                                                   identitySources: identitySources, handler: handler) { [weak self] in
                    guard let self else { return false }
                    return !Task.isCancelled && canLoadContent && isSnapshotAccessAllowed()
                        && loadGeneration == generation && currentVisibility() == visibility
                }
            }
        }
    }

    private func notifyInitialLiveLoadSettledIfNeeded() {
        guard !didNotifyInitialLiveLoadSettled else { return }
        didNotifyInitialLiveLoadSettled = true
        onInitialLiveLoadSettled()
    }

    private static func performanceMetrics(_ content: Content) -> PerformanceDiagnostics.Metrics {
        var itemCount = 0
        var rowCount = 0
        var creditCount: Int? = 0
        var remainingCreditItems = 2_048
        func count(_ items: [MediaItem]) {
            guard !items.isEmpty else { return }
            rowCount += 1
            itemCount += items.count
            if let current = creditCount, items.count <= remainingCreditItems {
                remainingCreditItems -= items.count
                creditCount = items.reduce(current) { $0 + $1.people.count }
            } else {
                creditCount = nil
            }
        }
        count(content.continueWatching)
        count(content.latest)
        count(content.watchlist)
        for group in content.librarySections {
            for section in group.sections { count(section.items) }
        }
        for row in content.serverRows { count(row.items) }
        return .init(items: itemCount, rows: rowCount, credits: creditCount)
    }

    public var confirmedContinueWatchingForExport: [MediaItem]? {
        guard hasCompletedHomeLoad, !isInvalidated, isSnapshotAccessAllowed(), isHistoryCurrent,
              trackerWatchHistory?.isRecentPreview != true else { return nil }
        switch state {
        case .loaded(let content):
            let dropped = droppedShows?.hasDroppedShows == true ? droppedShows : nil
            return content.continueWatching.filter {
                !serverConfirmedTargets.isDisjoint(with: Self.scopeKeys(of: $0)) && dropped?.isDropped($0) != true
            }
        case .empty: return []
        default: return nil
        }
    }

    public func confirmedUpcomingForExport(visibility: HomeLibraryVisibility) -> [UpcomingRelease]? {
        guard !isInvalidated, isSnapshotAccessAllowed(), isHistoryCurrent else { return nil }
        return upcoming.confirmedHomeReleases(visibility: visibility, continuing: state.value?.continueWatching ?? [])
    }

    public func publishCurrentContent() {
        // Launch snapshots are profile-scoped, not server-viewer-scoped. Never use them as
        // authorization for a system Home Screen export.
        guard hasCompletedHomeLoad, canLoadContent, trackerWatchHistory?.isRecentPreview != true else { return }
        let content: Content
        switch state {
        case .loaded(let loaded): content = loaded
        case .empty: content = Content()
        default: return
        }
        if let droppedShows, droppedShows.hasDroppedShows, isSnapshotAccessAllowed() {
            droppedShows.noteServerWatches(content.continueWatching.filter {
                !serverConfirmedTargets.isDisjoint(with: Self.scopeKeys(of: $0))
            })
        }
        let visibility = currentVisibility()
        let isLibraryVisible: (String) -> Bool = { visibility.isVisible($0) }
        guard let continueWatching = confirmedContinueWatchingForExport else { return }
        let latest = hasConfirmedRecentCards
            ? content.latest.filter { $0.isVisibleOnHome(isLibraryVisible: isLibraryVisible) } : []
        // Overlapping Top Shelf publishes can each prune the other's newly written posters.
        // Supersede the previous publish before writing artwork.
        topShelfPublishTask?.cancel()
        let contentPublisher = contentPublisher
        topShelfPublishTask = Task.detached(priority: .utility) {
            await contentPublisher(continueWatching, latest)
        }
    }

    public var loadingPresentationContent: Content {
        planningRows(in: state.value ?? Content())
    }

    private func settleTrackerRows() {
        if let history = trackerWatchHistory, !history.isRecentPreview, !history.observations.isEmpty {
            liveFeeds.matchedTrackerAuthority = history.authorityRevision
        }
    }

    private func pendingRows(in content: Content) -> Set<HomeRowKind> {
        var pending = Set(HomeRowKind.allCases).subtracting(liveFeeds.received)
        let visibility = currentVisibility()
        if Self.hasVisibleLatest(in: content, visibility: visibility) { pending.remove(.recentlyAdded) }
        if !content.watchlist.isEmpty { pending.remove(.watchlist) }
        if content.libraries.contains(where: visibility.isVisibleOnHome) { pending.remove(.libraries) }
        return pending
    }

    private static func hasVisibleLatest(in content: Content, visibility: HomeLibraryVisibility) -> Bool {
        (content.recentlyAddedCandidates ?? content.latest).contains {
            $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled)
                && (!visibility.hideWatchedRecentlyAdded || !HomeRecentlyAddedPolicy.isWatched($0))
        }
    }

    private func planningRows(in content: Content) -> Content {
        let visibility = currentVisibility()
        var initial = content
        initial.sectionIssues = []
        initial.mergeLibraries = !visibility.usesIndividualHomeRows
        initial.librarySections = !visibility.usesIndividualHomeRows ? [] : retainingLibraryRowContent(
            Self.plannedLibrarySections(libraries: initial.libraries, visibility: visibility),
            previous: initial.librarySections
        )
        initial.serverRows = retainingServerRowContent(
            HomeServerRow.plannedDefinitions(accounts: accounts, visibility: visibility)
                .map { HomeServerRow(definition: $0, isLoading: true) },
            previous: initial.serverRows
        )
        initial.collectionRows = HomeCollectionRow.plannedDefinitions(accounts: accounts, visibility: visibility)
            .map { definition in
                var row = initial.collectionRows.first { $0.definition == definition }
                    ?? HomeCollectionRow(definition: definition)
                row.isLoading = true
                row.failure = nil
                return row
            }
        return initial
    }

    private static func plannedLibrarySections(
        libraries: [AggregatedLibrary], visibility: HomeLibraryVisibility
    ) -> [HomeLibrarySectionGroup] {
        libraries.compactMap { library in
            guard !library.library.isMusic, visibility.isVisibleOnHome(library.key) else { return nil }
            let rows = Set(visibility.requestedRowKinds(for: library))
            guard !rows.isEmpty else { return nil }
            return HomeLibrarySectionGroup(library: library, sections: [], loadingRows: rows)
        }
    }

    private func receiveTrackerPreview(
        _ items: [MediaItem], preview: TrackerPreview, generation: UInt64, visibility: HomeLibraryVisibility
    ) async {
        guard !items.isEmpty else { return }
        let pending = await pendingWatchMutations()
        let recency = await recentlyAppliedRecency()
        guard await !preview.failed, !Task.isCancelled, canLoadContent, trackerOnly, isHistoryCurrent, generation == loadGeneration,
              currentVisibility() == visibility, !liveFeeds.published.contains(.continueWatching),
              state.value?.continueWatching.isEmpty != false else { return }
        var content = state.value ?? Content()
        content.continueWatching = Self.reconcileContinueWatching(items, pending: pending, appliedRecency: recency)
        content.continueWatching = mutationsDuringLoad.reduce(content.continueWatching) {
            applying($1, toContinueWatching: $0)
        }
        guard !content.continueWatching.isEmpty else { return }
        liveFeeds.showingTrackerPreview = true
        pendingLoadRows.remove(.continueWatching)
        state = .loaded(content)
        HandoffDiagnostics.emit("HOME_TRACKER preview=\(content.continueWatching.count)")
    }

    private func discardTrackerPreview(generation: UInt64? = nil) {
        guard isShowingTrackerPreview, generation == nil || generation == loadGeneration else { return }
        liveFeeds.showingTrackerPreview = false
        if var content = state.value {
            content.continueWatching = []
            state = .loaded(content)
        }
    }

    private func receiveProgress(
        _ progress: HomeAggregator.Progress,
        generation: UInt64,
        visibility: HomeLibraryVisibility
    ) async {
        guard !Task.isCancelled, canLoadContent,
              generation == loadGeneration, currentVisibility() == visibility else { return }
        receivedLoadProgress = true
        loadFailures = progress.failures
        let previousDenials = deniedAccounts
        // A separately authenticated cloud watchlist cannot revoke local library access.
        deniedAccounts = Set(progress.sourceFailures.filter { $0.key != .watchlist }.values.flatMap { failures in
            failures.compactMap { $0.value.deniesLibraryAccess ? $0.key : nil }
        })
        sourceFailures = progress.sourceFailures
        loadContinueWatchingDiagnostic = progress.continueWatchingDiagnostic
        if let sourceHistory = progress.sourceHistory {
            lastSourceHistory = sourceHistory.mapValues { items in
                mutationsDuringLoad.reduce(items) { applying($1, toContinueWatching: $0) }
            }
            historyVisibility = visibility
        }
        let ready = Set(HomeRowKind.allCases).subtracting(progress.loadingRows)
        let newlyReady = ready.subtracting(liveFeeds.published)
        var resume: [MediaItem]?
        let needsPending = newlyReady.contains(.continueWatching)
            || progress.content.serverRows.contains { $0.definition.section.kind.isWatchHistory && !$0.items.isEmpty }
            || progress.content.librarySections.contains { $0.sections.contains(where: \.isWatchHistory) }
        let pending = needsPending ? await pendingWatchMutations() : []
        guard !Task.isCancelled, canLoadContent, generation == loadGeneration, currentVisibility() == visibility else { return }
        if newlyReady.contains(.continueWatching) {
            let recency = await recentlyAppliedRecency()
            guard !Task.isCancelled, canLoadContent,
                  generation == loadGeneration, currentVisibility() == visibility else { return }
            noteServerConfirmed(progress.content.continueWatching)
            resume = Self.reconcileContinueWatching(
                progress.content.continueWatching, pending: pending, appliedRecency: recency,
                carryForward: trackerOnly ? [] : (state.value?.continueWatching ?? []),
                serverConfirmed: serverConfirmedTargets
            )
            if let resume {
                noteUnconfirmed(reconciled: resume, fetched: progress.content.continueWatching)
            }
            hasReceivedLiveContent = progress.failures[.continueWatching] == nil
                || !progress.content.continueWatching.isEmpty
            liveFeeds.showingTrackerPreview = false
            settleTrackerRows()
            isRefreshingContinueWatching = false
        }
        var content = state.value ?? Content()
        let previousLibraryRowCount = content.librarySections.reduce(0) { $0 + $1.sections.count }
        content.mergeLibraries = !visibility.usesIndividualHomeRows
        content.serverRows = retainingServerRowContent(
            progress.content.serverRows, previous: content.serverRows
        )
        content.collectionRows = retainingCollectionRowContent(
            progress.content.collectionRows, previous: content.collectionRows
        )
        if let resume { content.continueWatching = resume }
        if newlyReady.contains(.recentlyAdded) || (ready.contains(.recentlyAdded) && previousDenials != deniedAccounts) {
            let previous = content
            content.latest = progress.content.latest
            content.recentlyAddedCandidates = progress.content.recentlyAddedCandidates
            retainUnavailableRecentCards(in: &content, from: previous)
        } else if !deniedAccounts.isEmpty {
            removeDeniedRecentCards(from: &content)
        }
        if !deniedAccounts.isEmpty {
            content.libraries.removeAll { deniedAccounts.contains($0.accountID) }
        }
        if newlyReady.contains(.libraries) {
            content.libraries = retainingInventory(progress.content.libraries, previous: content.libraries)
                ?? progress.content.libraries
        }
        if newlyReady.contains(.watchlist) {
            content.watchlist = watchlistForPublication(
                continueWatching: content.continueWatching, latest: content.latest,
                fetched: progress.content.watchlist, current: content.watchlist, visibility: visibility
            )
        }
        if visibility.usesIndividualHomeRows {
            let arrived = Dictionary(
                progress.content.librarySections.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let inventory = ready.contains(.libraries)
                ? content.libraries
                : content.libraries + progress.content.libraries.filter { library in
                    !content.libraries.contains { $0.key == library.key }
                }
            let planned = Self.plannedLibrarySections(
                libraries: inventory, visibility: visibility
            ).compactMap { planned in
                if let fresh = arrived[planned.id] { return fresh }
                if let failed = failedInventoryGroup(planned) { return failed }
                if ready.contains(.libraries) || progress.inventories[planned.library.accountID] != nil { return nil }
                return planned
            }
            content.librarySections = retainingLibraryRowContent(planned, previous: content.librarySections)
        }
        content = applyingLoadMutations(to: content, pending: pending)
        if !newlyReady.isEmpty { liveFeeds.published.formUnion(newlyReady) }
        liveFeeds.received = Self.retainedReadyRows(
            liveFeeds.received.union(ready), content: content, failures: progress.failures, visibility: visibility
        )
        // Publish failures with reconciled cards. Suspending between them can replace a
        // focused row before usable cards arrive.
        rowFailures = progress.failures
        rowsAwaitingRetry.formUnion(progress.failures.keys)
        continueWatchingDiagnostic = progress.continueWatchingDiagnostic
        var pendingRows = progress.loadingRows.subtracting(liveFeeds.received)
        // Per-account loading does not make a visible row empty. Reserve placeholders by
        // visible cards after filtering, not raw counts.
        for kind in HomeRowKind.allCases {
            let rawHasContent: Bool
            let hasVisibleCards: Bool
            switch kind {
            case .continueWatching:
                rawHasContent = !content.continueWatching.isEmpty
                hasVisibleCards = rawHasContent && (hasReceivedLiveContent || isShowingTrackerPreview)
            case .recentlyAdded:
                rawHasContent = !content.latest.isEmpty
                    || content.recentlyAddedCandidates?.isEmpty == false
                hasVisibleCards = Self.hasVisibleLatest(in: content, visibility: visibility)
            case .watchlist:
                rawHasContent = !content.watchlist.isEmpty
                hasVisibleCards = rawHasContent
            case .libraries:
                rawHasContent = !content.libraries.isEmpty
                hasVisibleCards = content.libraries.contains(where: visibility.isVisibleOnHome)
            }
            if hasVisibleCards {
                pendingRows.remove(kind)
            } else if (isLoading || isRefreshing), progress.failures[kind] == nil,
                      rawHasContent || rowsAwaitingRetry.contains(kind) {
                pendingRows.insert(kind)
            } else if !progress.loadingRows.contains(kind),
                      progress.failures[kind] == nil, !rawHasContent {
                pendingRows.remove(kind)
            }
            if progress.failures[kind] == nil, !progress.loadingRows.contains(kind) {
                rowsAwaitingRetry.remove(kind)
            }
        }
        if pendingLoadRows != pendingRows { pendingLoadRows = pendingRows }
        let publication = PerformanceDiagnostics.shared.begin(.homePublish)
        let previous = state.value
        if previous != content { state = .loaded(content) }
        publication?.finish(.succeeded)
        let libraryRowCount = content.librarySections.reduce(0) { $0 + $1.sections.count }
        if libraryRowCount > previousLibraryRowCount {
            PlozzLog.boot("HomeVM.libraryRowReady rows=\(libraryRowCount)")
        }
        for row in newlyReady {
            PlozzLog.boot("HomeVM.rowReady row=\(row.rawValue)")
        }
        // A profile switch can cancel the rest of this pass before the final snapshot save.
        if let durableStore, let previous, !trackerOnly, accountsAreResolved, isSnapshotAccessAllowed() {
            var removed = previous.populatedPreviewRows.subtracting(content.populatedPreviewRows)
            if previousDenials != deniedAccounts {
                removed.insert(.global(.recentlyAdded))
            } else if newlyReady.contains(.recentlyAdded) {
                let prior = previous.recentlyAddedCandidates ?? previous.latest
                let current = content.recentlyAddedCandidates ?? content.latest
                if !prior.isEmpty {
                    let ids = Set(current.map(\.stablePresentationID))
                    if prior.contains(where: { !ids.contains($0.stablePresentationID) }) {
                        removed.insert(.global(.recentlyAdded))
                    }
                }
            }
            let libraries = Set(previous.libraries.map(\.key)).subtracting(content.libraries.map(\.key))
            if !removed.isEmpty || !libraries.isEmpty {
                await HomeSnapshotPersistence.shared.retirePreviews(
                    removed, libraries: libraries, generation: Self.nextSnapshotPersistenceGeneration(),
                    in: durableStore, scope: .init(accounts: accounts, visibility: visibility)
                )
            }
        }
    }

    private func applying(
        _ mutation: MediaItemMutation, toContinueWatching items: [MediaItem]
    ) -> [MediaItem] {
        items.compactMap { item in
            guard mutation.canUpdateHistory(of: item) else { return item }
            if mutation.targets(item),
               mutation.played == true || mutation.resumePosition == 0 {
                return nil
            }
            if mutation.preservesNextUp(item) { return item }
            return apply(mutation, to: item)
        }
    }

    private static func retainedReadyRows(
        _ ready: Set<HomeRowKind>, content: Content, failures: [HomeRowKind: AppError],
        visibility: HomeLibraryVisibility
    ) -> Set<HomeRowKind> {
        ready.filter { row in
            guard failures[row] != nil else { return true }
            switch row {
            case .continueWatching: return !content.continueWatching.isEmpty
            case .recentlyAdded: return hasVisibleLatest(in: content, visibility: visibility)
            case .watchlist: return !content.watchlist.isEmpty
            case .libraries: return content.libraries.contains(where: visibility.isVisibleOnHome)
            }
        }
    }

    private func applyingLoadMutations(to content: Content, pending: [WatchMutation]) -> Content {
        var content = content
        if pending.contains(where: { $0.clearResume && $0.played == nil }) {
            let history = PendingHistory(pending)
            for i in content.serverRows.indices where content.serverRows[i].definition.section.kind.isWatchHistory {
                content.serverRows[i].items.removeAll(where: history.dismisses)
            }
            for i in content.librarySections.indices {
                for j in content.librarySections[i].sections.indices where content.librarySections[i].sections[j].isWatchHistory {
                    content.librarySections[i].sections[j].items.removeAll(where: history.dismisses)
                }
            }
        }
        for mutation in mutationsDuringLoad {
            content.continueWatching = applying(mutation, toContinueWatching: content.continueWatching)
            content.latest = content.latest.map { apply(mutation, to: $0) }
            content.recentlyAddedCandidates = content.recentlyAddedCandidates?.map { apply(mutation, to: $0) }
            content.serverRows = applying(mutation, to: content.serverRows)
            content.collectionRows = applying(mutation, to: content.collectionRows)
            content.watchlist = updatedWatchlist(content.watchlist, mutation: mutation, in: content)
            content.librarySections = content.librarySections.map { group in
                var group = group
                group.sections = group.sections.map { section in
                    var section = section
                    section.items = applying(mutation, to: section)
                    return section
                }
                return group
            }
        }
        return content
    }

    private func receiveDetailResume(
        _ items: [MediaItem], accountID: String, generation: UInt64, visibility: HomeLibraryVisibility
    ) async {
        let pending = await pendingWatchMutations()
        let recency = await recentlyAppliedRecency()
        guard !Task.isCancelled, canLoadContent,
              generation == loadGeneration, currentVisibility() == visibility,
              accounts.contains(where: { $0.account.id == accountID }) else { return }
        liveHistoryPreviews[accountID] = items
        let reconciled = Self.reconcileContinueWatching(
            items, pending: pending, appliedRecency: recency
        ).filter { $0.sourceAccountID == accountID }
        detailResumeByAccount[accountID] = mutationsDuringLoad.reduce(reconciled) { items, mutation in
            applying(mutation, toContinueWatching: items)
        }
    }

    public func applyWatchedState(_ mutation: MediaItemMutation) {
        recommendationContext.refresh()
        var mutation = mutation
        if let history = trackerWatchHistory, history.enabled, mutation.refreshedMetadata == nil {
            guard let favorite = mutation.favorite else { return }
            mutation = MediaItemMutation(itemIDs: mutation.itemIDs, scopedItemIDs: mutation.scopedItemIDs,
                                         favorite: favorite, item: mutation.item.map(history.project), kind: mutation.kind)
        }
        if mutation.refreshContinueWatching || mutation.refreshEpisodeCounts {
            if accounts.contains(where: { account in
                mutation.itemIDs.contains {
                    mutation.matches(accountID: account.account.id, itemID: $0)
                }
            }) {
                scheduleHistoryReload()
            }
            return
        }
        if isLoading { mutationsDuringLoad.append(mutation) }
        let completedEpisode = mutation.played == true && (
            state.value?.continueWatching.contains {
                $0.kind == .episode && mutation.targets($0)
            } == true || state.value?.librarySections.contains { group in
                group.sections.contains { section in
                    section.id == "nextUp" && section.items.contains { mutation.targets($0) }
                }
            } == true || state.value?.serverRows.contains { row in
                row.definition.section.kind == .nextUp
                    && row.items.contains { mutation.targets($0) }
            } == true || mutation.item.map { item in
                item.kind == .episode && mutation.targets(item) && accounts.contains { account in
                    mutation.matches(accountID: account.account.id, itemID: item.id)
                        || item.sources.contains {
                            $0.accountID == account.account.id
                                && mutation.matches(accountID: $0.accountID, itemID: $0.itemID)
                        }
                }
            } == true
        )
        defer {
            if completedEpisode { scheduleHistoryReload() }
        }
        for (accountID, items) in detailResumeByAccount {
            detailResumeByAccount[accountID] = applying(mutation, toContinueWatching: items)
        }
        for (accountID, items) in lastSourceHistory {
            lastSourceHistory[accountID] = applying(mutation, toContinueWatching: items)
        }
        guard case var .loaded(content) = state else {
            ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.homeMutationLine(
                played: mutation.played,
                resumePosition: mutation.resumePosition,
                onRow: false,
                reloadScheduled: completedEpisode,
                state: state.diagnosticName
            ))
            return
        }
        // Finished playback reports zero resume and fraction one. A manual watched toggle
        // carries no progress and must not reorder the row.
        let reflectsPlayback = (mutation.resumePosition ?? 0) > 0
            || (mutation.playedPercentage.map { $0 > 0 } ?? false)
        let isInProgressResume = (mutation.resumePosition ?? 0) > 0 && !(mutation.played ?? false)
        let alreadyOnHome = content.continueWatching.contains { mutation.targets($0) }
        let changedPlaybackSource = isInProgressResume && content.continueWatching.contains { card in
            guard card.usesPlaybackOriginForHistory, let source = mutation.item?.sourceAccountID else { return false }
            return source != card.sourceAccountID && mutation.targets(card)
        }
        // A server read can beat the write. Use the played card immediately when a newly
        // started title is missing from the feed.
        var placedCard = false
        if isInProgressResume, !alreadyOnHome, let played = mutation.item {
            var card = played
            card.isServerWatchHistoryMember = false
            card.resumePosition = mutation.resumePosition
            card.playedPercentage = mutation.playedPercentage
            card.lastPlayedAt = Date()
            if ContinueWatchingPolicy.admits(card) {
                content.continueWatching.insert(card, at: 0)
                unconfirmedContinueWatchingIDs.insert(card.id)
                placedCard = true
            }
        }
        if isInProgressResume {
            for target in Self.mutationScopeKeys(mutation, card: mutation.item) {
                serverConfirmedTargets.remove(target)
            }
        }
        if isInProgressResume && (!alreadyOnHome || changedPlaybackSource) {
            scheduleHistoryReload()
        }
        ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.homeMutationLine(
            played: mutation.played,
            resumePosition: mutation.resumePosition,
            onRow: alreadyOnHome || placedCard,
            reloadScheduled: completedEpisode || changedPlaybackSource || (isInProgressResume && !alreadyOnHome),
            state: placedCard ? "loaded placed-card" : "loaded"
        ))

        // Nil leaves the resume position unchanged. Explicit zero clears it, whether
        // playback finished or the viewer dismissed the card.
        let clearedResume = mutation.resumePosition == 0
        if mutation.played == true || clearedResume {
            content.continueWatching.removeAll { mutation.canUpdateHistory(of: $0) && mutation.targets($0) }
            unconfirmedContinueWatchingIDs.subtract(
                content.continueWatching.map(\.id)
            )
        } else if reflectsPlayback {
            let now = Date()
            let stamped = content.continueWatching.map { item -> MediaItem in
                guard mutation.canUpdateHistory(of: item) else { return item }
                if mutation.preservesNextUp(item) { return item }
                var updated = apply(mutation, to: item)
                if mutation.targets(item) {
                    updated.lastPlayedAt = now
                    // Update the source references too or the next cross-server
                    // merge can restore pre-play recency.
                    if !updated.sources.isEmpty {
                        updated.sources = updated.sources.map { ref in
                            guard mutation.matches(accountID: ref.accountID, itemID: ref.itemID) else { return ref }
                            var r = ref
                            r.lastPlayedAt = now
                            return r
                        }
                    }
                }
                return updated
            }
            // Loaded cards lack the original per-server feeds. Move just-played cards
            // forward without re-sorting the rest under the viewer's focus.
            func justPlayed(_ item: MediaItem) -> Bool {
                mutation.canUpdateHistory(of: item) && mutation.targets(item) && !mutation.preservesNextUp(item)
            }
            let played = stamped.filter { justPlayed($0) }
            let rest = stamped.filter { !justPlayed($0) }
            content.continueWatching = played + rest
        } else {
            content.continueWatching = content.continueWatching.map { apply(mutation, to: $0) }
        }
        content.continueWatching = policy.curated(content.continueWatching)
        content.latest = content.latest.map { apply(mutation, to: $0) }
        content.recentlyAddedCandidates = content.recentlyAddedCandidates?.map { apply(mutation, to: $0) }
        content.serverRows = applying(mutation, to: content.serverRows)
        content.collectionRows = applying(mutation, to: content.collectionRows)
        content.watchlist = updatedWatchlist(content.watchlist, mutation: mutation, in: content)
        if !content.librarySections.isEmpty {
            content.librarySections = content.librarySections.map { group in
                var group = group
                group.sections = group.sections.map { section in
                    var section = section
                    section.items = applying(mutation, to: section)
                    return section
                }
                return group
            }
        }
        state = .loaded(content)
        saveSnapshot(content)
    }

    private func retainUnavailableRecentCards(in content: inout Content, from previous: Content?) {
        if !deniedAccounts.isEmpty { removeDeniedRecentCards(from: &content) }
        hasConfirmedRecentCards = !content.latest.isEmpty
        guard content.latest.isEmpty, content.recentlyAddedCandidates?.isEmpty != false,
              let previous, let failures = sourceFailures[.recentlyAdded] else { return }
        let unavailable = Set(failures.compactMap { id, error in
            error == .notFound || error.deniesLibraryAccess || deniedAccounts.contains(id) ? nil : id
        })
        guard !unavailable.isEmpty else { return }
        func keep(_ item: MediaItem) -> Bool {
            let owners = item.allSourceAccountIDs
            return owners.isEmpty ? accounts.count == 1 : owners.allSatisfy(unavailable.contains)
        }
        content.latest = previous.latest.filter(keep)
        content.recentlyAddedCandidates = previous.recentlyAddedCandidates?.filter(keep)
    }

    private func removeDeniedRecentCards(from content: inout Content) {
        func denied(_ item: MediaItem) -> Bool {
            let owners = item.allSourceAccountIDs
            return owners.isEmpty || !deniedAccounts.isDisjoint(with: owners)
        }
        content.latest.removeAll(where: denied)
        content.recentlyAddedCandidates?.removeAll(where: denied)
    }

    private func unavailableInventory(for accountID: String) -> AppError? {
        guard let error = sourceFailures[.libraries]?[accountID],
              error != .notFound, !deniedAccounts.contains(accountID) else { return nil }
        return error
    }

    private func failedInventoryGroup(_ group: HomeLibrarySectionGroup) -> HomeLibrarySectionGroup? {
        guard let error = unavailableInventory(for: group.library.accountID) else { return nil }
        let failures = Dictionary(uniqueKeysWithValues: group.loadingRows.map { ($0, error) })
        return .init(library: group.library, sections: [], failures: failures)
    }

    private func retainingInventory(_ current: [AggregatedLibrary], previous: [AggregatedLibrary]) -> [AggregatedLibrary]? {
        guard sourceFailures[.libraries]?.isEmpty == false else { return nil }
        let retained = previous.filter { unavailableInventory(for: $0.accountID) != nil }
        guard !retained.isEmpty else { return nil }
        let byAccount = Dictionary(grouping: current + retained, by: \.accountID)
        return accounts.flatMap { byAccount[$0.account.id] ?? [] }
    }

    private func preserveRecentAge(in content: Content) -> Bool {
        if isRefreshingRecentlyAdded || isShowingCachedSnapshot { return true }
        guard let failures = sourceFailures[.recentlyAdded], !failures.isEmpty else { return false }
        return (content.recentlyAddedCandidates ?? content.latest).allSatisfy { item in
            item.allSourceAccountIDs.allSatisfy { failures[$0] != nil }
        }
    }

    private func retainingServerRowContent(
        _ rows: [HomeServerRow], previous: [HomeServerRow]
    ) -> [HomeServerRow] {
        let cached = Dictionary(previous.map { ($0.definition, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.map { row in
            let previous = deniedAccounts.contains(row.definition.accountID) ? nil : cached[row.definition]
            return row.retainingContent(from: previous, trackerOnly: trackerOnly)
        }
    }

    private func retainingLibraryRowContent(
        _ groups: [HomeLibrarySectionGroup], previous: [HomeLibrarySectionGroup]
    ) -> [HomeLibrarySectionGroup] {
        let cached = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return groups.map { group in
            guard !deniedAccounts.contains(group.library.accountID), let previous = cached[group.id] else { return group }
            var group = group
            let pending = group.loadingRows.union(group.failures.keys)
            let freshIDs = Set(group.sections.map(\.id))
            group.sections += previous.sections.filter {
                let kind = LibraryHomeRowKind(rawValue: $0.id) ?? .hubs
                return !(trackerOnly && $0.isWatchHistory) && group.failures[kind]?.deniesLibraryAccess != true
                    && group.failures[kind] != .notFound
                    && pending.contains(kind) && !freshIDs.contains($0.id)
            }
            return group
        }
    }

    private func retainingCollectionRowContent(
        _ rows: [HomeCollectionRow], previous: [HomeCollectionRow]
    ) -> [HomeCollectionRow] {
        rows.map { row in
            guard !(trackerOnly && row.definition.sources.contains(where: \.isHistoryFeed)),
                  row.items.isEmpty, row.isLoading || row.failure != nil,
                  row.failure?.deniesLibraryAccess != true, row.failure != .notFound,
                  !row.sourceFailures.values.contains(where: { $0.deniesLibraryAccess || $0 == .notFound }),
                  !row.definition.sources.contains(where: { $0.accountID.map(deniedAccounts.contains) == true }),
                  let cached = previous.first(where: { $0.definition == row.definition }) else { return row }
            if row.definition.sources.contains(where: \.isMDBList) {
                guard cached.canReuseListContent(in: mdbListHome) else { return row }
            }
            var row = row
            if !row.sourceFailures.isEmpty, row.sourceFailures.count < row.definition.sources.count {
                guard row.definition.query.isDefault, !cached.sourceItems.isEmpty else { return row }
                for source in row.definition.sources where row.sourceFailures[source.id] != nil {
                    row.sourceItems[source] = cached.sourceItems[source]
                    if cached.continuingSources.contains(source.id) { row.continuingSources.insert(source.id) }
                }
                return row.resolving(
                    home: [:], visibility: currentVisibility(), force: true,
                    serverInfo: accounts.sourceServerInfo(), identitySources: identitySources
                )
            }
            row.items = cached.items
            row.hasMore = cached.hasMore
            row.sourceItems = cached.sourceItems
            row.continuingSources = cached.continuingSources
            return row
        }
    }

    private func applying(_ mutation: MediaItemMutation, to rows: [HomeServerRow]) -> [HomeServerRow] {
        rows.map { row in
            var row = row
            row.items = applying(mutation, to: row.items, kind: row.definition.section.kind)
            return row
        }
    }

    private func applying(_ mutation: MediaItemMutation, to rows: [HomeCollectionRow]) -> [HomeCollectionRow] {
        rows.map { row in
            var row = row
            row.items = row.items.map { apply(mutation, to: $0) }
            row.sourceItems = row.sourceItems.mapValues { $0.map { apply(mutation, to: $0) } }
            if !row.definition.query.isDefault {
                row.items = row.definition.query.applying(to: row.items, watchlistDates: row.definition.usesWatchlistDates)
                row = row.resolving(
                    home: [:], visibility: currentVisibility(), force: true,
                    serverInfo: accounts.sourceServerInfo(), identitySources: identitySources
                )
            }
            return row
        }
    }

    private func applying(_ mutation: MediaItemMutation, to section: LibrarySection) -> [MediaItem] {
        applying(mutation, to: section.items, kind: ServerHomeSection.Kind(rawValue: section.id))
    }

    private func applying(_ mutation: MediaItemMutation, to items: [MediaItem], kind: ServerHomeSection.Kind?) -> [MediaItem] {
        if kind == .continueWatching {
            return policy.curated(applying(mutation, toContinueWatching: items))
        }
        return items.compactMap { item in
            if kind == .nextUp, mutation.targets(item) {
                if mutation.dismissesWatchHistory || mutation.played == true { return nil }
                if mutation.preservesNextUp(item) { return item }
                if let position = mutation.resumePosition, position > 0,
                   !item.isServerWatchHistoryMember || !ContinueWatchingPolicy.isBriefResume(position, duration: item.runtime) {
                    return nil
                }
            }
            return apply(mutation, to: item)
        }
    }

    @ObservationIgnored private var durableWatchlistSaveTask: Task<Void, Never>?
    @ObservationIgnored private var durableWatchlistSaveGeneration: UInt64 = 0
    private static var globalSnapshotSaveGeneration: UInt64 = 0
    @ObservationIgnored private var durableWatchlistRefreshTask: Task<Void, Never>?
    @ObservationIgnored package let navigationActivity = HomeNavigationActivity()
    @ObservationIgnored private var pendingWatchlistLoad: WatchlistLoad?

    private struct WatchlistLoad {
        let generation: UInt64
        let visibility: HomeLibraryVisibility
        let continueWatching: [MediaItem]
        let latest: [MediaItem]
        let fetched: [MediaItem]

        @MainActor
        func resolve(current: [MediaItem], handler: (any MediaItemActionHandling)?) -> [MediaItem] {
            HomeViewModel.resolvedWatchlist(
                candidates: continueWatching + latest + fetched,
                fetched: fetched, lastKnown: current, handler: handler
            ).filter { $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled) }
        }
    }

    /// Home stays mounted under detail. Defer identity resolution itself, not just publication,
    /// so a watchlist press can draw before the graph walk.
    public func scheduleDurableWatchlistRefresh() {
        pendingWatchlistLoad = nil
        armDurableWatchlistRefresh()
    }

    public func noteHomeNavigationInteraction() {
        navigationActivity.recordInteraction()
        deferNavigationRefreshGeneration &+= 1
    }

    private func armDurableWatchlistRefresh() {
        durableWatchlistRefreshTask?.cancel()
        durableWatchlistRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.watchlistInteractionSettleInterval)
                let refreshingLaunchCache = self?.isShowingCachedSnapshot == true && HardwarePerformanceTier.resolve().isLegacy
                try await self?.waitForHomeNavigationToSettle(includeInitialDelay: refreshingLaunchCache)
            } catch is CancellationError { return }
            catch { assertionFailure("Unexpected Home navigation error: \(error)"); return }
            guard !Task.isCancelled, let self, !self.isInvalidated else { return }
            if let load = self.pendingWatchlistLoad {
                self.pendingWatchlistLoad = nil
                self.applyPendingWatchlistLoad(load)
            } else {
                self.refreshDurableWatchlist()
            }
        }
    }

    private func cancelPendingWatchlistLoad() {
        guard pendingWatchlistLoad != nil else { return }
        durableWatchlistRefreshTask?.cancel()
        pendingWatchlistLoad = nil
    }

    public func refreshDurableWatchlist() {
        guard !isInvalidated, case let .loaded(content) = state,
              let mediaItemActionHandler else { return }
        guard !navigationActivity.isNavigating else {
            scheduleDurableWatchlistRefresh()
            return
        }
        var candidates = content.watchlist
            + content.continueWatching
            + content.latest
        candidates += content.librarySections.flatMap {
            $0.sections.flatMap(\.items)
        }
        candidates += content.serverRows.flatMap(\.items)
        candidates += content.collectionRows.flatMap(\.items)

        let authoritative = Self.resolvedWatchlist(
            candidates: candidates,
            fetched: content.watchlist,
            lastKnown: content.watchlist,
            handler: mediaItemActionHandler
        )
        cancelPendingWatchlistLoad()
        publishWatchlist(authoritative, in: content)
    }

    private func publishWatchlist(_ authoritative: [MediaItem], in content: Content) {
        var content = content
        let changed = content.watchlist != authoritative
        content.watchlist = authoritative
        watchlistLoadingPlaceholderCount = Self.watchlistPlaceholderCount(
            fetched: authoritative, lastKnown: authoritative, visible: authoritative, handler: mediaItemActionHandler
        )
        if content.isEmpty && watchlistLoadingPlaceholderCount == 0 {
            state = .empty
        } else if changed {
            state = .loaded(content)
        }
        if !content.isEmpty { scheduleDurableWatchlistSave(content) }
    }

    private func watchlistForPublication(
        continueWatching: [MediaItem], latest: [MediaItem], fetched: [MediaItem],
        current: [MediaItem], visibility: HomeLibraryVisibility
    ) -> [MediaItem] {
        let load = WatchlistLoad(
            generation: loadGeneration, visibility: visibility,
            continueWatching: continueWatching, latest: latest, fetched: fetched
        )
        let visible: [MediaItem]
        if navigationActivity.isNavigating || (isShowingCachedSnapshot && HardwarePerformanceTier.resolve().isLegacy),
           current.contains(where: { $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled) }) {
            pendingWatchlistLoad = load
            armDurableWatchlistRefresh()
            visible = visibility.disabledKeys.isEmpty ? current
                : current.filter { $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled) }
        } else {
            cancelPendingWatchlistLoad()
            visible = load.resolve(current: current, handler: mediaItemActionHandler)
        }
        watchlistLoadingPlaceholderCount = Self.watchlistPlaceholderCount(
            fetched: fetched, lastKnown: current, visible: visible, handler: mediaItemActionHandler
        )
        return visible
    }

    private func applyPendingWatchlistLoad(_ load: WatchlistLoad) {
        guard canLoadContent, loadGeneration == load.generation, currentVisibility() == load.visibility,
              case let .loaded(content) = state else { return }
        publishWatchlist(load.resolve(current: content.watchlist, handler: mediaItemActionHandler), in: content)
    }

    public func refreshWatchlistLoadingProgress() {
        guard case let .loaded(content) = state else { return }
        watchlistLoadingPlaceholderCount = Self.watchlistPlaceholderCount(
            fetched: content.watchlist,
            lastKnown: content.watchlist,
            visible: content.watchlist,
            handler: mediaItemActionHandler
        )
    }

    /// Before native reconciliation, local intents are not a complete list. Keep the saved row
    /// and never guess library ownership for unresolved provider entries.
    static func resolvedWatchlist(
        candidates: [MediaItem],
        fetched: [MediaItem],
        lastKnown: [MediaItem],
        handler: (any MediaItemActionHandling)?
    ) -> [MediaItem] {
        guard let handler else { return fetched }
        guard handler.isDurableWatchlistPresentationReady() else {
            return handler.rehydratePersistedArtwork(
                lastKnown.filter {
                    !TitleClassifier.isNotOwnedForBadge($0)
                }
            )
        }
        let authoritative = handler.rehydratePersistedArtwork(
            handler.durableWatchlistItems(from: candidates)
        )
        return stabilizedWatchlist(
            current: lastKnown,
            authoritative: authoritative
        )
    }

    static func stabilizedWatchlist(
        current _: [MediaItem],
        authoritative: [MediaItem]
    ) -> [MediaItem] {
        var authoritativeIDs = Set<String>()
        return authoritative.filter {
            authoritativeIDs.insert($0.stablePresentationID).inserted
        }
    }

    private static func watchlistPlaceholderCount(
        fetched: [MediaItem],
        lastKnown: [MediaItem],
        visible: [MediaItem],
        handler: (any MediaItemActionHandling)?
    ) -> Int {
        guard let handler else { return 0 }
        if let target = handler.durableWatchlistLoadingTargetCount() {
            return max(
                target - Set(visible.map(\.stablePresentationID)).count,
                0
            )
        }
        guard !handler.isDurableWatchlistPresentationReady() else { return 0 }
        let unresolvedTotal = MediaItemMerger.merge(fetched + lastKnown).count
        return max(unresolvedTotal - visible.count, 0)
    }

    private static func rehydratedLibraries(
        _ libraries: [AggregatedLibrary],
        accounts: [ResolvedAccount]
    ) -> [AggregatedLibrary] {
        let providers = Dictionary(
            uniqueKeysWithValues: accounts.map {
                ($0.account.id, $0.provider)
            }
        )
        return libraries.map { library in
            guard let provider = providers[library.accountID],
                  let current = library.library.imageURL,
                  let signed = provider.reauthenticatedImageURL(
                      current,
                      maxWidth: 400
                  )
            else { return library }
            var library = library
            library.library.imageURL = signed
            return library
        }
    }

    private func scheduleDurableWatchlistSave(_ content: Content) {
        guard !trackerOnly, isHistoryCurrent else { return }
        durableWatchlistSaveGeneration &+= 1
        let localGeneration = durableWatchlistSaveGeneration
        let storeGeneration = Self.nextSnapshotPersistenceGeneration()
        durableWatchlistSaveTask?.cancel()
        durableWatchlistSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled,
                  let self,
                  self.durableWatchlistSaveGeneration == localGeneration else {
                return
            }
            self.durableWatchlistSaveTask = nil
            let preservePreviousWatchlist =
                self.mediaItemActionHandler != nil
                && self.mediaItemActionHandler?
                    .isDurableWatchlistPresentationReady() == false
            await HomeSnapshotPersistence.shared.save(
                content,
                generation: storeGeneration,
                to: self.contentStore,
                previewScope: self.previewScope,
                preserveRecentAge: self.preserveRecentAge(in: content),
                preservePreviousWatchlist: preservePreviousWatchlist,
                preservePreviousContinueWatching:
                    !self.hasCompletedHomeLoad
                    || self.rowFailures[.continueWatching] != nil,
                excludingUnconfirmedContinueWatchingIDs:
                    self.unconfirmedContinueWatchingIDs
            )
        }
    }

    /// Sanitize on read as well as write. Older snapshots and enriched source references can
    /// carry stale resume positions.
    public func cachedHeroItems(for settings: HeroSettings, language: String = "en") -> [MediaItem]? {
        guard !trackerOnly, !isInvalidated, isHistoryCurrent, isSnapshotAccessAllowed(), settings.isActive, !cachedHeroIsInvalidated else { return nil }
        let isPreparing = needsLaunchPreparation
        let key = HeroConfigurationKey(settings: settings, language: language)
        let visibility = currentVisibility()
        let selectionKey = HeroLaunchSelectionKey(
            configuration: key, disabledLibraryKeys: visibility.disabledKeys
        )
        if let selected = cachedHeroSelections[selectionKey],
           selected.retention.map({ durableStore?.permits($0) == true }) ?? true {
            return selected.items.isEmpty ? nil : selected.items
        }
        let retention = durableStore?.retention(for: key)
        if durableStore != nil, retention == nil { return nil }
        let stored: [MediaItem]
        let pool: HeroFreshnessCandidatePool?
        if let durableStore { pool = durableStore.heroPool(for: key, cacheOnly: true) }
        else { pool = contentStore.loadHeroCandidatePool(for: key) }
        if let pool {
            if isPreparing, !heroExposureState.hasLoaded { return nil }
            let activeAccounts = Set(accounts.map(\.account.id))
            let rehydratedPool = HeroFreshnessCandidatePool(buckets: pool.durable().buckets.map { bucket in
                let items = mediaItemActionHandler?.rehydratePersistedArtwork(bucket.items) ?? bucket.items
                return .init(source: bucket.source, items: items.map {
                    Self.scopedCachedDiscovery($0, activeAccounts: activeAccounts, visibility: visibility)
                })
            })
            stored = rehydratedPool.select(
                settings: settings,
                freshness: heroFreshnessSnapshot(),
                isEligible: { source, item in
                    guard source != .featured else { return true }
                    if source == .collection {
                        guard !settings.collections.isEmpty,
                              settings.collections.allSatisfy({ selection in
                                  accounts.contains(where: selection.matches)
                                      && selection.libraryKey.map(visibility.isEnabled) != false
                              }),
                              settings.collections.contains(where: {
                                  item.sourceAccountID == $0.accountID
                              }) else { return false }
                    }
                    return item.isVisibleOnHome { key in
                        guard visibility.isEnabled(key) else { return false }
                        if source == .watchlist { return true }
                        if source == .randomFromLibrary, !settings.randomLibraryKeys.isEmpty {
                            return settings.randomLibraryKeys.contains(key)
                        }
                        return visibility.isVisible(key)
                    }
                }
            )
        } else {
            // Legacy snapshots lack provenance. Reordering them could present resume or
            // recency picks as discovery.
            let items: [MediaItem]?
            if let durableStore { items = durableStore.heroItems(for: key, cacheOnly: true) }
            else { items = contentStore.loadHero(for: key) }
            guard let legacy = items else { return nil }
            stored = settings.sources == [.featured] ? legacy : legacy.filter {
                $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled)
            }
        }
        let permitted = settings.allowsDiscovery ? stored : stored.filter { $0.discoverySources.isEmpty }
        let durable = HeroDurableSnapshot.filter(permitted)
        let rehydrated = mediaItemActionHandler?
            .rehydratePersistedArtwork(durable) ?? durable
        if cachedHeroSelections.count >= 8 { cachedHeroSelections.removeAll() }
        if let retention, durableStore?.permits(retention) != true { return nil }
        cachedHeroSelections[selectionKey] = (rehydrated, retention)
        return rehydrated.isEmpty ? nil : rehydrated
    }

    private static func scopedCachedDiscovery(
        _ item: MediaItem, activeAccounts: Set<String>, visibility: HomeLibraryVisibility
    ) -> MediaItem {
        guard !item.discoverySources.isEmpty, item.locallyValidatedPlayableSource else { return item }
        let references: [MediaSourceRef]
        if item.sources.isEmpty, let accountID = item.sourceAccountID {
            references = [.init(
                accountID: accountID, itemID: item.id, libraryID: item.libraryID, kind: item.kind
            )]
        } else {
            references = item.sources
        }
        let eligible = references.filter { source in
            guard activeAccounts.contains(source.accountID),
                  source.kind == nil || source.kind == item.kind else { return false }
            let libraryID = source.libraryID
                ?? (source.accountID == item.sourceAccountID && source.itemID == item.id ? item.libraryID : nil)
            if let libraryID { return visibility.isEnabled("\(source.accountID):\(libraryID)") }
            return !visibility.disabledKeys.contains { $0.hasPrefix("\(source.accountID):") }
        }
        guard let first = eligible.first else { return item.removingDiscoveryOwnership() }
        var scoped = item
        scoped.sources = eligible
        if !eligible.contains(where: { $0.accountID == item.sourceAccountID && $0.itemID == item.id }) {
            scoped = scoped.selectingSource(first)
        }
        return scoped
    }

    private let recommendationOwner: HomeRecommendationScope
    private var recommendationContext: HomeRecommendationScope
    @ObservationIgnored private var preparingCatalog = false
    @ObservationIgnored private var pendingCatalogRead: AsyncStream<Void>.Continuation?

    private var hasMDBListRows: Bool {
        HomeCollectionRow.plannedDefinitions(accounts: accounts, visibility: currentVisibility())
            .contains { $0.sources.contains(where: \.isMDBList) }
    }

    private func aggregationScope(generation: UInt64) -> HomeRecommendationScope {
        guard preparingCatalog, hasMDBListRows else { return recommendationContext }
        let (ready, signal) = AsyncStream<Void>.makeStream()
        pendingCatalogRead = signal
        return HomeRecommendationScope(sharingLifetimeOf: recommendationOwner) { [weak self] in
            for await _ in ready {}
            try Task.checkCancellation()
            guard let self, self.loadGeneration == generation, self.canLoadContent else { throw CancellationError() }
            return self.mdbListHome
        }
    }

    package func updateMDBListHome(_ context: MDBListHomeContext?, isPreparing: Bool = false) {
        guard !isInvalidated, recommendationContext.mdbListHome?.isCurrent() != true else { return }
        let wasPreparing = preparingCatalog
        preparingCatalog = isPreparing
        if wasPreparing && !isPreparing {
            pendingCatalogRead?.finish()
            pendingCatalogRead = nil
        }
        guard recommendationContext.mdbListHome != nil || context != nil else { return }
        recommendationContext = HomeRecommendationScope(sharingLifetimeOf: recommendationOwner, mdbListHome: context)
        nextMDBListRefresh = nil
        if wasPreparing && isLoading { return }
        if var content = state.value {
            for index in content.collectionRows.indices {
                let definition = content.collectionRows[index].definition
                if definition.sources.contains(where: \.isMDBList) {
                    content.collectionRows[index] = HomeCollectionRow(definition: definition, isLoading: true)
                }
            }
            content.sectionIssues.removeAll { $0.choice.collectionSection?.sources.contains(where: \.isMDBList) == true }
            if content != state.value { state = .loaded(content) }
        }
        guard hasMDBListRows, isLoading || hasCompletedHomeLoad else { return }
        if isLoading { cancelPendingLoad() }
        setNeedsRefresh()
        if canLoadContent { scheduleHistoryReload() }
    }

    public var recommendationScope: HomeRecommendationScope? {
        guard !isInvalidated, isSnapshotAccessAllowed() else { return nil }
        return recommendationContext
    }

    public func browseRow(_ row: HomePresentationRow) -> HomeRowBrowseModel {
        let visibility = currentVisibility()
        let openingPreview = isShowingCachedSnapshot ? row.id : nil
        let snapshot: (@MainActor () -> [MediaItem]?)?
        if case let .home(home) = row.source, [.watchlist, .continueWatching].contains(home.kind) {
            snapshot = { [weak self] in
                guard case let .loaded(content) = self?.state else { return nil }
                return home.kind == .watchlist ? content.watchlist : content.continueWatching
            }
        } else {
            snapshot = nil
        }
        let libraries: [AggregatedLibrary]
        if case let .loaded(content) = state { libraries = content.libraries } else { libraries = [] }
        let browser = HomeRowBrowseFactory.make(
            row, accounts: accounts, visibility: visibility, libraries: libraries,
            identitySources: identitySources, snapshotProvider: snapshot, pendingWatchMutations: pendingWatchMutations,
            recommendationScope: recommendationScope,
            homeSnapshot: { [weak self] kind in
                guard let self else { throw AppError.notFound }
                return try await self.contentSnapshot(for: kind, visibility: visibility)
            }
        ) { [weak self] in
            guard let self, !self.isInvalidated, self.isSnapshotAccessAllowed(),
                  self.currentVisibility() == visibility else { return false }
            switch openingPreview {
            case let .library(key, section):
                return self.state.value?.librarySections.first { $0.id == key }?.sections
                    .contains { $0.id == section && !$0.items.isEmpty } == true
            case .server:
                return self.state.value?.serverRows.contains { $0.definition.id == openingPreview && !$0.items.isEmpty } == true
            case let .section(id):
                return self.state.value?.collectionRows.contains { $0.definition.id == id && !$0.items.isEmpty } == true
            default: return true
            }
        }
        if openingPreview == .global(.recentlyAdded) {
            browser.currentPreviewItems = { [weak self] in
                guard let content = self?.state.value else { return [] }
                return content.recentlyAddedCandidates ?? content.latest
            }
        }
        return browser
    }

    /// Editor samples are provisional. Never cache them as Home content or treat them as live
    /// results.
    package func pendingEditorRow(_ sample: HomeCollectionRow, scope: UUID) -> HomePresentationRow? {
        guard recommendationScope?.id == scope, isHistoryCurrent,
              sample.canReuseListContent(in: mdbListHome),
              !(trackerOnly && sample.definition.sources.contains(where: \.isHistoryFeed)) else { return nil }
        let visibility = currentVisibility()
        guard let saved = visibility.collectionSections.first(where: { $0.id == sample.definition.id }),
              saved.presented(accounts: accounts, visibility: visibility) == sample.definition,
              sample.definition.sources.allSatisfy({ $0.isAvailable(accounts: accounts, visibility: visibility) }),
              sample.items.allSatisfy({ $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled) }),
              visibility.isHomeRowVisible(HomeRowChoice(collectionSection: saved)) else { return nil }
        if let published = state.value?.collectionRows.first(where: { $0.definition == sample.definition }) {
            guard published.isLoading, published.failure == nil, published.sourceFailures.isEmpty else { return nil }
        } else if lastLoadedVisibility == visibility {
            return nil
        }
        return HomePresentationRow(choice: HomeRowChoice(collectionSection: sample.definition), source: .library(sample.row))
    }

    public func layoutSample(for id: HomeRowID, visibility: HomeLibraryVisibility) -> HomeRowLayoutSample? {
        guard !isInvalidated, isSnapshotAccessAllowed(), currentVisibility() == visibility else { return nil }
        if id.isUpcoming {
            return .init(upcoming: homeReleases(for: state.value, visibility: visibility), including: visibility.upcomingCategories(for: id))
        }
        guard var content = state.value else { return nil }
        switch id {
        case .global, .library, .server: break
        default: return nil
        }
        content.collectionRows = []
        var native = visibility
        native.setHomeRowAppearance(.init(), for: id)
        let rows = HomeRow.rows(for: content, isLibraryVisible: native.isEnabled)
        guard let row = presentationRows(rows: rows, content: content, visibility: native).first(where: { $0.id == id })
        else { return nil }
        switch row.source {
        case let .home(home):
            return .init(items: Array(home.items.prefix(8)), nativeStyle: home.kind == .libraries || home.style == .landscape ? .landscape : .poster)
        case let .library(library):
            return .init(items: Array(library.section.items.prefix(8)), nativeStyle: library.cardStyle == .landscape ? .landscape : .poster)
        case let .releases(releases):
            return .init(releases: Array(releases.prefix(8)))
        case .liveTV:
            return nil
        }
    }

    public func contentSnapshot(
        for kind: HomeGlobalRow, visibility: HomeLibraryVisibility
    ) throws -> [MediaItem] {
        guard !isInvalidated, isSnapshotAccessAllowed(), currentVisibility() == visibility,
              let content = state.value else { throw AppError.notFound }
        switch kind {
        case .continueWatching: return content.continueWatching
        case .comingSoon, .upcoming:
            return homeReleases(for: content, visibility: visibility).sourceItems(for: kind, visibility: visibility)
        case .watchlist: return content.watchlist
        case .recentlyAdded:
            return HomeRecentlyAddedPolicy.items(
                content.recentlyAddedCandidates ?? content.latest, hideWatched: visibility.hideWatchedRecentlyAdded, limit: .max
            )
        }
    }

    public func heroCollectionContent(
        _ selection: HeroCollectionSelection, limit: Int, hideWatched: Bool
    ) async throws -> MediaPage {
        guard let account = accounts.first(where: selection.matches) else {
            return MediaPage(items: [], startIndex: 0, totalCount: 0)
        }
        let visibility = currentVisibility()
        var result = try await HeroCollectionLoader.load(
            selection: selection, limit: limit, provider: account.provider, visibility: visibility,
            seed: heroFreshnessSnapshot().sessionSeed
        )
        let providers = Dictionary(accounts.map { ($0.account.id, $0.provider) }, uniquingKeysWith: { first, _ in first })
        let identitySources = identitySources
        result.items = await HeroCandidateWatchStateEnricher.enrich(
            result.items, enabled: hideWatched,
            sourceRefs: { item in
                identitySources(item).filter { source in
                    providers[source.accountID] != nil
                        && (source.accountID != item.sourceAccountID || source.itemID != item.id)
                        && source.libraryID.map { visibility.isEnabled("\(source.accountID):\($0)") } != false
                }
            },
            fetch: { source in
                guard let provider = providers[source.accountID] else { return nil }
                do {
                    return try await provider.item(id: source.itemID).taggingSource(source.accountID)
                } catch is CancellationError {
                    return nil
                } catch {
                    if !Task.isCancelled, (error as? AppError) != .cancelled {
                        PlozzLog.app.debug("Hero collection alternate watch state could not be loaded")
                    }
                    return nil
                }
            }
        )
        try Task.checkCancellation()
        guard currentVisibility() == visibility else { throw CancellationError() }
        return result
    }

    public func heroFreshnessSnapshot() -> HeroFreshnessSnapshot {
        HeroFreshnessSnapshot(history: heroExposureState.history, sessionSeed: heroSessionSeed)
    }

    public func beginHeroBrowsingSession() {
        heroSessionSeed = UInt64.random(in: .min ... .max)
        cachedHeroSelections.removeAll()
    }

    public func recordHeroExposure(_ item: MediaItem) {
        recordHeroExposure(item, at: Date())
    }

    func recordHeroExposure(_ item: MediaItem, at date: Date) {
        guard !isInvalidated, isSnapshotAccessAllowed() else { return }
        let state = heroExposureState
        state.history.record(item, at: date)
        let generation = Self.nextSnapshotPersistenceGeneration()
        heroExposurePersistenceGeneration = generation
        let store = contentStore
        heroExposurePersistenceTask = Task {
            if !state.hasLoaded, let disk = store as? HomeContentStore {
                let prior = await HomeContentPrewarmer.shared.exposureHistory(for: disk)
                state.restoreIfNeeded(prior)
            }
            await HomeSnapshotPersistence.shared.saveHeroExposureHistory(
                state.history, generation: generation, to: store
            )
        }
    }

    public func waitForHeroExposurePersistence() async {
        while let task = heroExposurePersistenceTask {
            let generation = heroExposurePersistenceGeneration
            await task.value
            if generation == heroExposurePersistenceGeneration { return }
        }
    }

    public func cacheHeroCandidatePool(
        _ pool: HeroFreshnessCandidatePool,
        for settings: HeroSettings,
        preservingUnseen: Bool = false,
        language: String = "en"
    ) {
        guard !trackerOnly, isHistoryCurrent, settings.isActive else { return }
        let durable = pool.durable()
        guard !durable.isEmpty else { return }
        let generation = Self.nextSnapshotPersistenceGeneration()
        heroPersistenceGeneration = generation
        let store = contentStore
        let key = HeroConfigurationKey(settings: settings, language: language)
        let history = preservingUnseen ? heroExposureState.history : nil
        heroPersistenceTask = Task { [weak self] in
            await HomeSnapshotPersistence.shared.saveHeroCandidatePool(
                durable, for: key, generation: generation, to: store,
                preservingUnseenWith: history
            )
            if self?.heroPersistenceGeneration == generation {
                self?.cachedHeroIsInvalidated = false
            }
        }
    }

    public func cacheHeroItems(_ items: [MediaItem], for settings: HeroSettings, language: String = "en") {
        guard !trackerOnly, isHistoryCurrent, settings.isActive, !items.isEmpty else { return }
        let generation = Self.nextSnapshotPersistenceGeneration()
        heroPersistenceGeneration = generation
        let store = contentStore
        let key = HeroConfigurationKey(settings: settings, language: language)
        heroPersistenceTask = Task { [weak self] in
            await HomeSnapshotPersistence.shared.saveHero(
                items, for: key, generation: generation, to: store
            )
            if self?.heroPersistenceGeneration == generation {
                self?.cachedHeroIsInvalidated = false
            }
        }
    }

    /// Only an authoritative empty curation may clear the snapshot. An empty refresh can also
    /// mean failure.
    public func clearCachedHeroItems() {
        guard !trackerOnly, isHistoryCurrent else { return }
        let generation = Self.nextSnapshotPersistenceGeneration()
        heroPersistenceGeneration = generation
        cachedHeroIsInvalidated = true
        cachedHeroSelections.removeAll()
        let store = contentStore
        heroPersistenceTask = Task { [weak self] in
            await HomeSnapshotPersistence.shared.clearHero(generation: generation, store: store)
            if self?.heroPersistenceGeneration == generation {
                self?.cachedHeroIsInvalidated = false
            }
        }
    }

    public func waitForHeroPersistence() async {
        while let task = heroPersistenceTask {
            let generation = heroPersistenceGeneration
            await task.value
            if generation == heroPersistenceGeneration { return }
        }
    }

    @discardableResult
    private func scheduleSnapshotClear() -> Task<Void, Never> {
        let generation = Self.nextSnapshotPersistenceGeneration()
        heroPersistenceGeneration = generation
        cachedHeroIsInvalidated = true
        cachedHeroSelections.removeAll()
        let store = contentStore
        let task = Task { [weak self] in
            await HomeSnapshotPersistence.shared.clear(generation: generation, store: store)
            if self?.heroPersistenceGeneration == generation {
                self?.cachedHeroIsInvalidated = false
            }
        }
        heroPersistenceTask = task
        return task
    }

    /// Until a server first confirms a play, absence can mean lag. After confirmation, absence
    /// means removal. Each new play needs fresh confirmation.
    private var serverConfirmedTargets: Set<String> = []

    /// Never persist unconfirmed resume predictions. Restoring one can make it carry itself
    /// forward across launches indefinitely.
    private var unconfirmedContinueWatchingIDs: Set<String> = []

    private var historyReloadInFlight = false

    nonisolated static func mutationScopeKeys(_ mutation: MediaItemMutation, card: MediaItem?) -> Set<String> {
        // Item IDs can contain colons. Split only at the first separator after the account
        // ID.
        var keys = Set(mutation.scopedItemIDs.compactMap { scoped -> String? in
            guard let separator = scoped.firstIndex(of: ":") else { return nil }
            return String(scoped[scoped.startIndex..<separator])
                + "\u{1}"
                + String(scoped[scoped.index(after: separator)...])
        })
        if let card { keys.formUnion(scopeKeys(of: card)) }
        return keys
    }

    nonisolated static func scopeKeys(of item: MediaItem) -> Set<String> {
        var keys = Set(item.sources.map { $0.accountID + "\u{1}" + $0.itemID })
        if let account = item.sourceAccountID { keys.insert(account + "\u{1}" + item.id) }
        return keys
    }

    private var previewScope: HomeSectionPreviews.Scope? {
        guard durableStore != nil, hasCompletedHomeLoad || isShowingCachedSnapshot, accountsAreResolved, isSnapshotAccessAllowed(),
              let visibility = lastLoadedVisibility, currentVisibility() == visibility else { return nil }
        return .init(accounts: accounts, visibility: visibility)
    }

    private func saveSnapshot(_ content: Content) {
        guard !trackerOnly, isHistoryCurrent, !isLoading || loadingRows.isEmpty else { return }
        durableWatchlistSaveGeneration &+= 1
        let storeGeneration = Self.nextSnapshotPersistenceGeneration()
        durableWatchlistSaveTask?.cancel()
        let preservePreviousWatchlist =
            mediaItemActionHandler != nil
            && mediaItemActionHandler?
                .isDurableWatchlistPresentationReady() == false
        let unconfirmedIDs = unconfirmedContinueWatchingIDs
        let contentStore = contentStore
        let scope = previewScope
        let preserveRecentAge = preserveRecentAge(in: content)
        let preservePreviousContinueWatching = !hasCompletedHomeLoad || rowFailures[.continueWatching] != nil
        durableWatchlistSaveTask = Task {
            await HomeSnapshotPersistence.shared.save(
                content,
                generation: storeGeneration,
                to: contentStore,
                previewScope: scope,
                preserveRecentAge: preserveRecentAge,
                preservePreviousWatchlist: preservePreviousWatchlist,
                preservePreviousContinueWatching: preservePreviousContinueWatching,
                excludingUnconfirmedContinueWatchingIDs: unconfirmedIDs
            )
        }
    }

    private static func nextSnapshotPersistenceGeneration() -> UInt64 {
        globalSnapshotSaveGeneration &+= 1
        return globalSnapshotSaveGeneration
    }

    private func noteUnconfirmed(reconciled: [MediaItem], fetched: [MediaItem]) {
        let confirmed = Set(fetched.map(\.id))
        unconfirmedContinueWatchingIDs = Set(
            reconciled.lazy.map(\.id).filter { !confirmed.contains($0) }
        )
    }

    private func noteServerConfirmed(_ fetched: [MediaItem]) {
        for item in fetched { serverConfirmedTargets.formUnion(Self.scopeKeys(of: item)) }
    }

    private func scheduleHistoryReload() {
        guard !historyReloadInFlight else {
            if isLoading { wantsReloadAfterCurrent = true }
            return
        }
        historyReloadInFlight = true
        Task { [weak self] in
            guard let self else { return }
            await self.load(showLoadingState: false)
            self.historyReloadInFlight = false
        }
    }

    func scheduleCollectionRefresh(after change: WatchlistProviderChange) {
        guard change.profileNamespace == profileNamespace else { return }
        let visibility = currentVisibility()
        let sections = HomeCollectionRow.plannedDefinitions(accounts: accounts, visibility: visibility).filter {
            $0.collectionSources.contains {
                $0.accountID == change.accountID && $0.serverUserID == change.serverUserID
                    && $0.libraryKey.map(visibility.isEnabled) != false
                    && accounts.contains(where: $0.matches)
            }
        }
        guard !sections.isEmpty else { return }
        collectionRefreshQueue.enqueue(sections, now: .now)
        if collectionRefreshWaitingForDeadline {
            // Wake only the deadline wait. Cancelling an active preview or its pacing
            // delay would interrupt the refresh.
            collectionRefreshTask?.cancel()
            collectionRefreshTask = nil
            collectionRefreshWorkerGeneration &+= 1
            collectionRefreshWaitingForDeadline = false
        }
        armCollectionRefresh()
    }

    private struct CollectionRefreshWork {
        let account: ResolvedAccount
        var provider: any MediaProvider { account.provider }
        let visibility: HomeLibraryVisibility
        let loadGeneration: UInt64
        let completeMembership: Bool
    }

    private func collectionRefreshWork(for request: HomeCollectionRefreshQueue.Request) -> CollectionRefreshWork? {
        guard collectionRefreshQueue.contains(request) else { return nil }
        let visibility = currentVisibility()
        let sections = HomeCollectionRow.plannedDefinitions(accounts: accounts, visibility: visibility)
        guard !isLoading, state.value != nil,
              sections.contains(where: {
                  $0.collectionSources.contains(where: { $0.id == request.source.id })
              }),
              request.source.libraryKey.map(visibility.isEnabled) != false,
              let account = accounts.first(where: request.source.matches) else {
            collectionRefreshQueue.discard(request)
            return nil
        }
        return CollectionRefreshWork(
            account: account, visibility: visibility, loadGeneration: loadGeneration,
            completeMembership: sections.contains {
                !$0.query.isDefault && $0.collectionSources.contains { $0.id == request.source.id }
            }
        )
    }

    public func waitForHomeNavigationToSettle(includeInitialDelay: Bool = true) async throws {
        guard !isInvalidated else { throw CancellationError() }
        try await navigationActivity.waitUntilSettled(includeInitialDelay: includeInitialDelay)
        guard !isInvalidated else { throw CancellationError() }
    }

    private var navigationInteractionDelay: Duration {
        guard let lastNavigationInteraction = navigationActivity.lastInteraction else { return .zero }
        return max(.zero, Self.watchlistInteractionSettleInterval - lastNavigationInteraction.duration(to: .now))
    }

    private func armCollectionRefresh() {
        guard canLoadContent, !isLoading, state.value != nil,
              collectionRefreshTask == nil, !collectionRefreshQueue.isEmpty else { return }
        collectionRefreshWorkerGeneration &+= 1
        let workerGeneration = collectionRefreshWorkerGeneration
        collectionRefreshTask = Task(priority: .utility) { [weak self] in
            defer {
                if let self, self.collectionRefreshWorkerGeneration == workerGeneration {
                    self.collectionRefreshTask = nil
                    self.collectionRefreshWaitingForDeadline = false
                    if self.collectionRefreshNeedsSave, let content = self.state.value {
                        self.collectionRefreshNeedsSave = false
                        self.scheduleDurableWatchlistSave(content)
                    }
                }
            }
            do {
                while !Task.isCancelled, let request = self?.collectionRefreshQueue.next(now: .now) {
                    let delay = ContinuousClock.now.duration(to: request.due)
                    if delay > .zero {
                        self?.collectionRefreshWaitingForDeadline = true
                        try await Task.sleep(for: delay)
                        try Task.checkCancellation()
                        self?.collectionRefreshWaitingForDeadline = false
                        continue
                    }
                    if let delay = self?.navigationInteractionDelay, delay > .zero {
                        try await Task.sleep(for: delay)
                        continue
                    }
                    guard let work = self?.collectionRefreshWork(for: request) else { continue }
                    let result: Result<HomeRowPreview, AppError>
                    do {
                        if work.completeMembership {
                            let pager = HomeContentPager(sources: [.init(collection: request.source)]) { source, start, limit in
                                try await HomeContentPageLoader.load(
                                    source, start: start, limit: limit,
                                    accounts: [work.account], visibility: work.visibility,
                                    homeSnapshot: { _ in throw AppError.notFound }
                                )
                            }
                            let snapshot = try await pager.loadAll()
                            result = .success(HomeRowPreview(
                                snapshot.items, limit: HomeCollectionRefreshQueue.previewLimit, retainsCandidates: true
                            ))
                        } else {
                            let page = try await CollectionPreviewLoader.load(
                                selection: request.source, limit: HomeCollectionRefreshQueue.previewLimit + 1,
                                provider: work.provider, visibility: work.visibility
                            )
                            result = .success(HomeRowPreview(
                                page.items.filter { $0.kind == .movie || $0.kind == .series },
                                limit: HomeCollectionRefreshQueue.previewLimit
                            ))
                        }
                    } catch {
                        if Task.isCancelled || error is CancellationError || error as? AppError == .cancelled { return }
                        PlozzLog.app.error("Watchlist-triggered collection refresh failed")
                        result = .failure((error as? AppError) ?? .invalidResponse)
                    }
                    while let delay = self?.navigationInteractionDelay, delay > .zero {
                        try await Task.sleep(for: delay)
                    }
                    try Task.checkCancellation()
                    self?.finishCollectionRefresh(request, work: work, result: result)
                    try await Task.sleep(for: HomeCollectionRefreshQueue.spacing)
                }
            } catch is CancellationError {
            } catch {
                PlozzLog.app.error("Collection refresh scheduling failed")
            }
        }
    }

    private func finishCollectionRefresh(
        _ request: HomeCollectionRefreshQueue.Request, work: CollectionRefreshWork,
        result: Result<HomeRowPreview, AppError>
    ) {
        guard collectionRefreshQueue.contains(request) else { return }
        guard !isLoading, work.loadGeneration == loadGeneration, work.visibility == currentVisibility(),
              var content = state.value else {
            collectionRefreshQueue.discard(request)
            return
        }
        collectionRefreshQueue.finish(request, now: .now)
        var changed = false
        for index in content.collectionRows.indices where content.collectionRows[index].definition.collectionSources.contains(where: {
            $0.id == request.source.id
        }) {
            let previous = content.collectionRows[index]
            guard let source = previous.definition.sources.first(where: { $0.collection?.id == request.source.id }) else {
                continue
            }
            switch result {
            case let .success(preview):
                content.collectionRows[index].sourceItems[source] = preview.items
                if preview.hasMore && !work.completeMembership { content.collectionRows[index].continuingSources.insert(source.id) }
                else { content.collectionRows[index].continuingSources.remove(source.id) }
                content.collectionRows[index].sourceFailures[source.id] = nil
                content.collectionRows[index] = content.collectionRows[index].resolving(
                    home: [.continueWatching: content.continueWatching, .watchlist: content.watchlist,
                           .recentlyAdded: HomeRecentlyAddedPolicy.items(
                            content.recentlyAddedCandidates ?? content.latest,
                            hideWatched: work.visibility.hideWatchedRecentlyAdded, limit: .max
                           )], visibility: work.visibility, force: true,
                    serverInfo: accounts.sourceServerInfo(), identitySources: identitySources
                )
                content.collectionRows[index].failure = content.collectionRows[index].definition.sources
                    .compactMap { content.collectionRows[index].sourceFailures[$0.id] }.first
            case let .failure(error):
                content.collectionRows[index].sourceFailures[source.id] = error
                content.collectionRows[index].failure = error
            }
            content.collectionRows[index].isLoading = false
            changed = changed || previous != content.collectionRows[index]
        }
        guard changed else { return }
        content.sectionIssues = HomeSectionIssueResolver.resolve(
            content: content, failures: loadFailures, visibility: work.visibility, accounts: accounts
        )
        sectionDiagnostics?.update(issues: content.sectionIssues, accounts: accounts, visibility: work.visibility)
        state = .loaded(content)
        collectionRefreshNeedsSave = true
    }

    private nonisolated static func logOverlay(
        fetched: [MediaItem],
        reconciled: [MediaItem],
        pending: [WatchMutation]
    ) {
        guard ContinueWatchingDiagnostics.isEnabled else { return }
        ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.overlayLine(
            fetched: fetched.count,
            reconciled: reconciled.count,
            pending: pending.count,
            unmatched: unmatchedPendingTargets(in: fetched, pending: pending)
        ))
    }

    private func updatedWatchlist(
        _ watchlist: [MediaItem],
        mutation: MediaItemMutation,
        in content: Content
    ) -> [MediaItem] {
        var updated = watchlist.map { apply(mutation, to: $0) }
        guard let favorite = mutation.favorite else { return updated }
        if favorite {
            // Plex rating keys can collide across servers. Deduplicate favorites by
            // account and item together.
            func scopedKey(_ item: MediaItem) -> String { "\(item.sourceAccountID ?? ""):\(item.id)" }
            var seen = Set(updated.map(scopedKey))
            let candidates = content.continueWatching + content.latest + content.collectionRows.flatMap(\.items)
            for candidate in candidates
            where mutation.targets(candidate) && seen.insert(scopedKey(candidate)).inserted {
                var copy = candidate
                copy.isFavorite = true
                updated.insert(copy, at: 0)
            }
        } else {
            updated.removeAll { mutation.targets($0) }
        }
        return updated
    }

    /// Warming the index can add a local copy without changing recency. Preserve the loaded
    /// Continue Watching order and focus.
    public func reenrich() async {
        guard canLoadContent else { return }
        reenrichGeneration &+= 1
        let generation = reenrichGeneration
        let accounts = self.accounts
        let serverInfoMap = accounts.sourceServerInfo()
        let sources = identitySources
        let namespace = profileNamespace
        let trackerOnly = self.trackerOnly
        let usesOrigin = !trackerOnly && accounts.count > 1

        while !Task.isCancelled, canLoadContent, generation == reenrichGeneration {
            guard case let .loaded(current) = state else { return }
            let revision = stateRevision
            let history = historyVisibility == currentVisibility() ? lastSourceHistory : [:]
            let merge = Task.detached(priority: .utility) { () -> Content? in
                let resolve: (String) -> SourceServerInfo? = { serverInfoMap[$0] }
                var updated = current
                guard !Task.isCancelled else { return nil }
                let origin = usesOrigin
                    ? ContinueWatchingOrigin(namespace: namespace, accounts: accounts) : ContinueWatchingOrigin()
                updated.continueWatching = HomeAggregator.mergedHistory(
                    current.continueWatching, origin: origin, serverInfo: resolve,
                    identitySources: { trackerOnly ? [] : sources($0) },
                    previousContributors: !origin.isEmpty && !history.isEmpty
                        ? accounts.flatMap { history[$0.account.id] ?? [] } : nil
                )
                guard !Task.isCancelled else { return nil }
                updated.latest = MediaItemMerger.merge(
                    current.latest, serverInfo: resolve, identitySources: sources
                )
                updated.recentlyAddedCandidates = current.recentlyAddedCandidates.map {
                    MediaItemMerger.merge($0, serverInfo: resolve, identitySources: sources)
                }
                guard !Task.isCancelled else { return nil }
                updated.watchlist = MediaItemMerger.merge(
                    current.watchlist, serverInfo: resolve, identitySources: sources
                )
                return updated == current ? nil : updated
            }
            let updated = await withTaskCancellationHandler {
                await merge.value
            } onCancel: {
                merge.cancel()
            }

            guard !Task.isCancelled, canLoadContent, generation == reenrichGeneration else { return }
            // A reload or watch mutation can land during the off-main merge. Retry from
            // the newer snapshot rather than overwriting its progress.
            guard stateRevision == revision else { continue }
            if let updated { state = .loaded(updated) }
            return
        }
    }

    public func scheduleReenrich(
        onSettled: @escaping @MainActor () -> Void = {}
    ) {
        guard canLoadContent else { return }
        reenrichTask?.cancel()
        reenrichTask = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.reenrichDebounce)
                try await self?.waitForHomeNavigationToSettle(includeInitialDelay: false)
            } catch is CancellationError { return }
            catch { assertionFailure("Unexpected Home navigation error: \(error)"); return }
            guard !Task.isCancelled, let self else { return }
            await self.reenrich()
            guard !Task.isCancelled else { return }
            if self.trackerOnly, self.trackerWatchHistory?.observations.isEmpty == false {
                self.scheduleHistoryReload()
            }
            onSettled()
        }
    }

    public func pendingHeroWatchMutations() async -> [MediaItemMutation] {
        let pending = await pendingWatchMutations()
        return pending
            .sorted { $0.capturedAt < $1.capturedAt }
            .compactMap(MediaItemMutation.init(watchMutation:))
    }

    private func apply(_ mutation: MediaItemMutation, to item: MediaItem) -> MediaItem {
        mutation.applied(to: item)
    }
}

import Foundation
import Observation
import CoreModels
import CoreNetworking

public typealias HomeContentPublishing =
    @Sendable (_ continueWatching: [MediaItem], _ latest: [MediaItem]) async -> Void

actor HomeSnapshotPersistence {
    static let shared = HomeSnapshotPersistence()

    private var newestGenerationByScope: [String: UInt64] = [:]
    private var newestHeroGenerationByScope: [String: UInt64] = [:]
    private var newestHeroExposureGenerationByScope: [String: UInt64] = [:]

    func save(
        _ content: HomeViewModel.Content,
        generation: UInt64,
        to store: any HomeContentStoring,
        preservePreviousWatchlist: Bool,
        preservePreviousContinueWatching: Bool = false,
        excludingUnconfirmedContinueWatchingIDs unconfirmedIDs: Set<String>
    ) {
        let scope = store.persistenceScope
        guard generation > newestGenerationByScope[scope, default: 0] else {
            return
        }
        newestGenerationByScope[scope] = generation
        var durable = content
        if preservePreviousWatchlist {
            durable.watchlist = overlay(
                content.watchlist,
                on: store.load()?.watchlist ?? []
            )
        }
        if preservePreviousContinueWatching, durable.continueWatching.isEmpty {
            // A load whose Continue Watching row came back empty while its other rows
            // succeeded is not an empty aggregate, so the write went ahead and
            // replaced a good resume row with nothing — the snapshot then had no cards
            // to paint on the next launch, which is the reported "starts blank even
            // though the row was retained". Keep last session's row unless a load has
            // positively confirmed the viewer has nothing in progress.
            durable.continueWatching = store.load()?.continueWatching ?? []
        }
        if !unconfirmedIDs.isEmpty {
            durable.continueWatching.removeAll {
                unconfirmedIDs.contains($0.id)
            }
        }
        store.save(durable)
    }

    func clear(
        generation: UInt64,
        store: any HomeContentStoring
    ) {
        let scope = store.persistenceScope
        let clearRows = generation > newestGenerationByScope[scope, default: 0]
        let clearHero = generation > newestHeroGenerationByScope[scope, default: 0]
        if clearRows { newestGenerationByScope[scope] = generation }
        if clearHero { newestHeroGenerationByScope[scope] = generation }
        if clearRows && clearHero {
            store.clear()
        } else if clearRows {
            store.clearRows()
        } else if clearHero {
            store.clearHero()
        }
    }

    func saveHero(
        _ items: [MediaItem],
        for key: HeroConfigurationKey,
        generation: UInt64,
        to store: any HomeContentStoring
    ) {
        let scope = store.persistenceScope
        guard generation > newestHeroGenerationByScope[scope, default: 0] else { return }
        newestHeroGenerationByScope[scope] = generation
        IOTimingDiagnostics.measure(
            .homeModelSaveHero, metrics: { _ in .init(items: items.count) }
        ) {
            store.saveHero(items, for: key)
        }
    }

    func clearHero(generation: UInt64, store: any HomeContentStoring) {
        let scope = store.persistenceScope
        guard generation > newestHeroGenerationByScope[scope, default: 0] else { return }
        newestHeroGenerationByScope[scope] = generation
        store.clearHero()
    }

    func saveHeroCandidatePool(
        _ pool: HeroFreshnessCandidatePool,
        for key: HeroConfigurationKey,
        generation: UInt64,
        to store: any HomeContentStoring,
        preservingUnseenWith history: HeroExposureHistory? = nil
    ) {
        let scope = store.persistenceScope
        guard generation > newestHeroGenerationByScope[scope, default: 0] else { return }
        newestHeroGenerationByScope[scope] = generation
        let prepared: HeroFreshnessCandidatePool
        if let history, let previous = store.loadHeroCandidatePool(for: key) {
            prepared = pool.preservingUnseen(from: previous, history: history)
        } else {
            prepared = pool
        }
        store.saveHeroCandidatePool(prepared, for: key)
    }

    func saveHeroExposureHistory(
        _ history: HeroExposureHistory,
        generation: UInt64,
        to store: any HomeContentStoring
    ) {
        let scope = store.persistenceScope
        guard generation > newestHeroExposureGenerationByScope[scope, default: 0] else { return }
        newestHeroExposureGenerationByScope[scope] = generation
        store.saveHeroExposureHistory(history)
    }

    private func overlay(
        _ updates: [MediaItem],
        on previous: [MediaItem]
    ) -> [MediaItem] {
        var updatesByID = Dictionary(
            updates.map { ($0.stablePresentationID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var result = previous.map { item in
            updatesByID.removeValue(forKey: item.stablePresentationID) ?? item
        }
        result.append(contentsOf: updates.filter {
            updatesByID.removeValue(forKey: $0.stablePresentationID) != nil
        })
        return result
    }
}

/// Replacement Home models share accepted exposures even while their disk write
/// is queued. This deliberately has no Observation publisher.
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
        // A file path survives reader disposal. Only instance-based identities
        // need an owner to prevent reuse of their object address.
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

/// Loads and holds the unified Home screen's content rows, merged across every
/// active account/provider. Home-visibility filtering of the Libraries row is
/// applied reactively in the view (against the shared visibility model) so the
/// network result is held unfiltered and toggles take effect without a reload.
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
        // Navigation can already know the profile's libraries before Home's disk
        // read. Reserve their sections without treating a paint hint as inventory.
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
        // A retained screen can still hold the last snapshot while its Home
        // owner is being replaced. Never replay a retired catalog grant.
        if content.collectionRows.contains(where: { $0.definition.sources.contains(where: \.isMDBList) }) {
            let context = mdbListHome
            content.collectionRows.removeAll { row in
                (!row.items.isEmpty || !row.sourceItems.isEmpty) && !row.canReuseListContent(in: context)
            }
        }
        return HomePresentationRow.resolve(
            rows: rows, content: content, visibility: visibility, liveTV: liveTV,
            upcoming: homeReleases(for: content, visibility: visibility, now: now),
            fallbacks: fallbacks, presentation: presentation,
            showsEmptySectionMessages: showsEmptySectionMessages, accounts: accounts,
            serverInfo: accounts.sourceServerInfo(), identitySources: identitySources
        )
    }

    /// `content` as Home shows it: watch-history rows leave out dropped shows.
    public func presentedContent(_ content: Content) -> Content {
        guard let droppedShows, droppedShows.hasDroppedShows else { return content }
        return content.excludingDroppedShows(droppedShows.isDropped)
    }

    public let upcoming = UpcomingFeedModel(cache: .shared)

    /// Shows the viewer dropped leave Continue Watching, Next Up and Upcoming.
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
        // One post-boundary history read covers every release missed while Home was away.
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

    /// `true` while `state` holds a snapshot hydrated from `contentStore` on launch
    /// that has NOT yet been refreshed from the network this session. The first
    /// appearance then refreshes **silently** (no full-screen skeleton). Stable
    /// cached rows remain visible; Continue Watching uses a row placeholder until
    /// fresh content publishes once.
    public private(set) var isShowingCachedSnapshot = false
    private var needsInitialLayout: Bool

    package var isAwaitingServerLayout: Bool {
        guard needsInitialLayout, let layout = currentVisibility().rowCustomization else { return false }
        return layout.defaults == .matchServer && layout.resolvedDefaults == nil
    }

    @Observable
    fileprivate final class LiveFeeds {
        var received: Set<HomeRowKind> = []
        var completed = false
        var matchedTrackerAuthority: UInt64?
        var showingTrackerPreview = false
    }

    private let liveFeeds = LiveFeeds()
    @ObservationIgnored private var hasReceivedLiveContent = false
    private var hasCompletedHomeLoad: Bool { liveFeeds.completed }
    @ObservationIgnored private var deferNavigationRefreshGeneration: UInt64 = 0
    /// Rows whose last publication reported a failure. They keep a retry footprint
    /// (a loading row with no cards) until a request actually settles.
    @ObservationIgnored private var rowsAwaitingRetry: Set<HomeRowKind> = []
    @ObservationIgnored private var detailResumeByAccount: [String: [MediaItem]] = [:]
    @ObservationIgnored private var lastSourceHistory: [String: [MediaItem]] = [:]
    @ObservationIgnored private var liveHistoryPreviews: [String: [MediaItem]] = [:]
    @ObservationIgnored private nonisolated(unsafe) var historyRemovalTask: Task<Void, Never>?
    private let historyRemovalSync = ContinueWatchingRemovalSync()
    @ObservationIgnored private var historyVisibility: HomeLibraryVisibility?
    /// Detail opens can use a server's native episode ids before the other servers
    /// finish, and after the visible row merges those copies into a single card.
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
    /// A network aggregation is replacing the visible snapshot. Unlike `state`,
    /// this remains true during stale-while-revalidate so cached rows can explain
    /// that their complete live contents are still arriving.
    public private(set) var isRefreshing = false
    public private(set) var isRefreshingContinueWatching = false
    package var isShowingTrackerPreview: Bool { liveFeeds.showingTrackerPreview }
    private var pendingLoadRows: Set<HomeRowKind> = []
    // An empty server pass can settle before the first tracker snapshot. Keep
    // its slot through the subsequent library match, not just the network read.
    private var awaitingTrackerRows: Bool {
        guard let history = trackerWatchHistory, history.enabled, !accounts.isEmpty,
              liveFeeds.matchedTrackerAuthority != history.authorityRevision,
              loadedState.value?.continueWatching.isEmpty != false else { return false }
        return history.preparingSnapshot || !history.observations.isEmpty
    }

    public var loadingRows: Set<HomeRowKind> {
        awaitingTrackerRows ? pendingLoadRows.union([.continueWatching]) : pendingLoadRows
    }
    /// Cached cards can remove a row placeholder before its live answer arrives.
    /// A provisional opener needs the real feed, including a confirmed empty history.
    public var pendingHeroFeeds: Set<HomeRowKind> {
        var pending = hasCompletedHomeLoad ? [] : Set(HomeRowKind.allCases).subtracting(liveFeeds.received)
        if awaitingTrackerRows { pending.insert(.continueWatching) }
        if isShowingTrackerPreview { pending.remove(.continueWatching) }
        return pending
    }
    public private(set) var rowFailures: [HomeRowKind: AppError] = [:]
    public private(set) var continueWatchingDiagnostic: LibraryLoadDiagnostic?
    public var hasLiveContinueWatching: Bool { isShowingTrackerPreview || (hasReceivedLiveContent && !awaitingTrackerRows) }
    /// Diagnostic-only; a cold durable store is unknown until preparation finishes.
    public var hasPersistedSnapshot: Bool { cachedRows != nil }
    /// Whether a live aggregation has completed at least once in this session.
    ///
    /// Consumers that would otherwise destroy durable state on an *empty* result
    /// (the hero's cached candidate pool is the first) must wait for this: an empty
    /// read before the first live load finishes means "nothing arrived yet", not
    /// "the library is empty". Clearing on that read is how a phone lost the hero
    /// artwork it would otherwise paint instantly, so every launch started with a
    /// skeleton until the network caught up.
    public var hasCompletedLiveLoad: Bool { hasCompletedHomeLoad }
    @ObservationIgnored private var loadGeneration: UInt64 = 0
    @ObservationIgnored private var publishedLoadRows: Set<HomeRowKind> = []
    @ObservationIgnored private var receivedLiveRowsVisibility: HomeLibraryVisibility?
    @ObservationIgnored private var mutationsDuringLoad: [MediaItemMutation] = []
    @ObservationIgnored private var loadFailures: [HomeRowKind: AppError] = [:]
    @ObservationIgnored private var loadContinueWatchingDiagnostic: LibraryLoadDiagnostic?
    @ObservationIgnored private var needsContentRefresh = false
    /// Exact unresolved Watchlist slots. Resolved cards remain fixed while these
    /// placeholders are replaced, matching ordinary paged library browsing.
    public private(set) var watchlistLoadingPlaceholderCount = 0
    /// Prevents a restarted SwiftUI task from starting the launch refresh twice
    /// while the cached rows remain visible.
    @ObservationIgnored private var cachedSnapshotRefreshStarted = false

    /// The row structure to render as a skeleton while loading: the layout
    /// persisted from the previous successful load (row kinds, order **and** the
    /// card count each row rendered, so the placeholder matches the user's real
    /// Home), falling back to a default on a first-ever launch.
    public private(set) var skeletonLayout: [HomeRowLayout]

    private let accounts: [ResolvedAccount]
    private let trackerWatchHistory: TrackerWatchHistory?
    private var historyVersion: (authority: UInt64?, revision: UInt64?)
    private var isHistoryCurrent: Bool { historyVersion.revision == trackerWatchHistory?.revision }
    private var trackerOnly: Bool { trackerWatchHistory?.enabled == true }
    private let aggregator: HomeAggregator
    private let layoutStore: HomeLayoutStoring
    /// Persists a bounded snapshot of the last successful `Content` so the next
    /// launch can paint stable rows immediately from disk (artwork bytes already
    /// persist in `ArtworkImageCache`/`URLCache`) and then silently refresh. See
    /// `HomeContentStore`.
    private let contentStore: HomeContentStoring
    private let accountsAreResolved: Bool
    private var durableStore: HomeContentStore? { contentStore as? HomeContentStore }
    public private(set) var needsLaunchPreparation = false
    private var cachedRows: Content? {
        guard !isInvalidated, !trackerOnly, isHistoryCurrent, isSnapshotAccessAllowed() else { return nil }
        if let durableStore { return durableStore.cachedRows }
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

    /// The shared identity-index lookup folded into every merged row so a card
    /// surfaced by one server still carries its full cross-server source set.
    private let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    /// Reads the user's *current* per-library Home-visibility at load time, so a
    /// reload (e.g. after a library is hidden) re-aggregates against the latest
    /// choices. Drives the provider's library-scoped fetch for hidden-aware
    /// accounts; the per-item row filter still lives in the view so toggles that
    /// need no re-fetch (Plex, already-tagged items) apply instantly.
    private let currentVisibility: () -> HomeLibraryVisibility
    private let prepareVisibility: @MainActor (HomeLoadLibraryInventory) async -> Void
    private let sectionDiagnostics: HomeSectionDiagnosticsModel?

    /// A snapshot of the durable watch-outbox's not-yet-confirmed mutations, read
    /// at load time so the freshly-fetched Continue Watching row reflects plays the
    /// user just performed in-app that the servers haven't recorded yet (the outbox
    /// write is still queued / in-flight, or the server's Resume/OnDeck query is
    /// eventually-consistent). Without this, a reload momentarily reverts the row to
    /// stale pre-play order — the reported "Continue Watching keeps shifting / isn't
    /// what I watched last" symptom. Defaults to none so existing callers/tests are
    /// unaffected. (r8-cw-outbox-patch)
    private let pendingWatchMutations: @Sendable () async -> [WatchMutation]

    /// A snapshot of recently-applied in-progress resume writes (keyed by
    /// `"accountID:itemID"`), read at load time so the Continue Watching overlay can
    /// clamp a server's drain-time timestamp inflation back down to the play's real
    /// time. Plex's `/:/progress` stamps its own server-side view timestamp and can't
    /// backdate it, so an *offline-queued* resume write that drains late otherwise
    /// re-floats a stale title to the top of the row on the next reload. Records are
    /// short-lived, so this never overrides a genuine later play (e.g. on another
    /// client). Defaults to none so existing callers/tests are unaffected. (h2-cw-clamp)
    private let recentlyAppliedRecency: @Sendable () async -> [String: AppliedResumeRecord]
    private let contentPublisher: HomeContentPublishing
    private let onInitialLiveLoadSettled: @MainActor () -> Void
    @ObservationIgnored private var didNotifyInitialLiveLoadSettled = false
    /// What belongs on the Continue Watching row and how long a loaded row may be
    /// trusted. Shared with the aggregator so the limit, the staleness cutoff and
    /// the refresh window are one set of rules rather than three.
    private let policy: ContinueWatchingPolicy
    private let mediaItemActionHandler: (any MediaItemActionHandling)?

    /// In-flight content aggregation (run off the main actor) and the fire-and-
    /// forget Top Shelf publish. Tracked so ``deinit`` can cancel them — otherwise
    /// a Home model torn down mid-load (or one that just falls out of scope in a
    /// unit test) leaks detached work that outlives it, occupying the cooperative
    /// pool and, in tests, surviving the case to trip the simulator watchdog.
    // `nonisolated(unsafe)` so the nonisolated `deinit` can cancel these. Mutated
    // only on the main actor; `deinit` runs after the last reference is gone.
    private nonisolated(unsafe) var aggregationTask: Task<HomeAggregator.Content, Never>?
    /// The unmerged counterpart of `aggregationTask` (populated when the profile
    /// has turned off "Merge libraries on Home"). Tracked so `deinit` can cancel it.
    private nonisolated(unsafe) var unmergedTask: Task<HomeAggregator.UnmergedContent, Never>?
    private nonisolated(unsafe) var topShelfPublishTask: Task<Void, Never>?
    // Accepted durable writes outlive the view model, but never retain it. The
    // scope/generation fence also covers replacement models for the same profile.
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
    /// View subscriptions disappear while detail/playback covers Home, but the
    /// retained model must still receive completion and server-confirmation events.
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

    /// Coalesces the burst of `identityIndexDidUpdate` notifications posted while
    /// the index warms: each active account publishes independently, so a fresh
    /// boot with N servers fires N notifications back-to-back. Re-folding every
    /// Home row (Continue Watching + Latest + Watchlist) on the main actor once
    /// per notification is O(N × rows) of avoidable churn during the most
    /// contended moment of launch. Debouncing collapses the burst into a single
    /// re-enrich after the warm settles; the last snapshot is authoritative, so
    /// nothing is lost. Cancelled on teardown alongside the other tasks.
    private nonisolated(unsafe) var reenrichTask: Task<Void, Never>?

    /// How long to wait for the warm burst to settle before re-folding. Short
    /// enough to feel immediate, long enough to swallow a multi-server burst.
    private static let reenrichDebounce: Duration = .milliseconds(200)
    private static let watchlistInteractionSettleInterval: Duration = .milliseconds(350)

    /// The full visibility snapshot the currently-loaded content was aggregated
    /// for — Home-hidden **and** app-wide-disabled sets **and** the merge switch.
    /// `nil` until the first successful load. Used by ``loadIfNeeded(for:)`` to tell
    /// a genuine input change (hide/show/disable a library, or flip merge) apart
    /// from a mere view reappearance — tvOS restarts a `.task(id:)` every time Home
    /// returns from a pushed detail, so an unguarded reload would re-fetch (flashing
    /// the skeleton) and rebuild the rows (yanking focus to the top) on every
    /// back-navigation. Comparing the whole value (not just `disabledKeys`) means a
    /// disable/enable or a merged↔unmerged flip correctly forces a re-aggregation,
    /// since both change what Home fetches and renders.
    private var lastLoadedVisibility: HomeLibraryVisibility?
    /// When the currently-loaded content was aggregated.
    ///
    /// Home has no way to hear that a title was watched, finished or dismissed on
    /// another device: there is no push, and every in-app signal it does have
    /// describes something the viewer did *here*. Left alone it will therefore
    /// keep showing the row it built at launch for as long as the app stays open,
    /// which is the reported "Continue Watching isn't in sync" — the row was right
    /// when it was built and nothing ever asked again. Recording the time lets a
    /// reappearance tell ordinary navigation apart from a genuine absence.
    private var lastLoadedAt: Date?
    /// A load is running right now. See ``load(showLoadingState:)``.
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var loadingVisibility: HomeLibraryVisibility?
    @ObservationIgnored private var retryCancelledPreparation = false
    /// A load was requested while one was already running; run once more after.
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
        // `false` while the account store has not been read yet. Only an empty list
        // that is KNOWN empty may prune the cached snapshot; during launch the list
        // is empty merely because nothing has loaded, and pruning there discarded a
        // valid snapshot (and `scheduleSnapshotClear()` destroyed it for the next
        // launch), leaving the page to re-fetch from scratch.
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
        withObservationTracking {
            _ = trackerWatchHistory.revision
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isInvalidated else { return }
                let retained = self.state.value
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
                self.upcoming.invalidate()
                self.upcoming.refreshRevision += 1
                self.detailResumeByAccount = [:]
                self.lastSourceHistory = [:]
                self.liveHistoryPreviews = [:]
                self.serverConfirmedTargets = []
                self.unconfirmedContinueWatchingIDs = []
                if retained == nil {
                    self.liveFeeds.received = []
                    self.publishedLoadRows = []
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
                // Every managed-server URL was stripped before persistence. Put
                // current credentials back before any cached row is visible —
                // not just Watchlist. The operation is synchronous URL building;
                // no server is contacted.
                cached.continueWatching =
                    mediaItemActionHandler.rehydratePersistedArtwork(
                        cached.continueWatching
                    )
                cached.latest =
                    mediaItemActionHandler.rehydratePersistedArtwork(
                        cached.latest
                    )
                cached.recentlyAddedCandidates = cached.recentlyAddedCandidates.map {
                    mediaItemActionHandler.rehydratePersistedArtwork($0)
                }
                cached.librarySections = cached.librarySections.map { group in
                    var group = group
                    group.sections = group.sections.map { section in
                        var section = section
                        section.items =
                            mediaItemActionHandler.rehydratePersistedArtwork(
                                section.items
                            )
                        return section
                    }
                    return group
                }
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
            // With NO servers to watch, every SERVER-derived row in the snapshot
            // belongs to a library this profile no longer sees. Repainting them
            // is what made turning every server off appear to do nothing —
            // Settings showed them all off while Home kept the old library, and
            // `save` refuses to overwrite good content with an empty aggregate,
            // so it came back on every launch. The universal watchlist is the
            // user's own and survives: it isn't a server's to take away.
            // With NO servers to watch, every SERVER-derived row in the snapshot
            // belongs to a library this profile no longer sees, and `save` refuses to
            // overwrite good content with an empty aggregate, so the stale library
            // came back on every launch.
            //
            // That pruning must NOT happen here. `init` runs before the profile's
            // active account selection has been published, so `accounts` is briefly
            // empty on a perfectly normal launch; pruning (and especially
            // `scheduleSnapshotClear()`) on that empty list is what intermittently
            // wiped a valid snapshot and made the next launch show a skeleton before
            // its cached page. Both the row prune and the snapshot clear now wait for
            // a load that actually completed (see `load(showLoadingState:)`).
            if accounts.isEmpty, accountsAreResolved {
                cached.continueWatching = []
                cached.latest = []
                cached.recentlyAddedCandidates = nil
                cached.libraries = []
                cached.librarySections = []
                scheduleSnapshotClear()
            }
            if !cached.isEmpty {
                // Disk snapshots omit server, collection and per-library rows.
                // Hydration must not remove the slots already on screen.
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

    /// User-facing name for the greeting header — the primary (first) account.
    public var userName: String { accounts.first?.account.userName ?? "" }

    /// Records the row structure the view actually rendered — each row's kind and
    /// the number of cards it showed — so the next launch's skeleton matches it.
    /// Driven by the view (not derived here) because true visibility — e.g.
    /// whether the Libraries row survives the user's per-library Home-visibility
    /// choices, and how many items/tiles each row ends up with — is only known at
    /// render time. Saves only on change to avoid redundant `UserDefaults` writes.
    public func rememberLayout(_ layout: [HomeRowLayout]) {
        guard !isRefreshing, layout != skeletonLayout else { return }
        skeletonLayout = layout
        layoutStore.save(layout)
    }

    /// Settings/setup can pause the retained model without cancelling a valid
    /// load merely because SwiftUI re-hosted Home or pushed a detail page.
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

    /// A replaced account/profile scope must retire its model-owned work now,
    /// not wait for deinit while an outstanding load still retains the model.
    public func invalidate() {
        upcoming.retire()
        isInvalidated = true
        recommendationOwner.invalidate()
        cancelPendingLoad()
        topShelfPublishTask?.cancel()
        durableWatchlistRefreshTask?.cancel()
        deferNavigationRefreshGeneration &+= 1
    }

    /// The editor can discover a new layout after Home has settled, without
    /// changing the viewer's intent. An active load already reconciles changes.
    func refreshServerLayoutIfNeeded(for visibility: HomeLibraryVisibility) async {
        guard !Task.isCancelled, !isRefreshing, let lastLoadedVisibility,
              let layout = visibility.rowCustomization?.resolvedDefaults,
              layout != lastLoadedVisibility.rowCustomization?.resolvedDefaults,
              lastLoadedVisibility.intent == visibility.intent,
              currentVisibility() == visibility else { return }
        await loadIfNeeded(for: visibility)
    }

    /// Loads on first appearance and re-aggregates only when the visibility
    /// snapshot actually changed since the last successful load. tvOS cancels and
    /// restarts a `.task(id:)` every time Home reappears (returning from a pushed
    /// detail), so binding `load()` directly to the task would reload on every
    /// back-navigation — flashing the skeleton and resetting focus to the top.
    /// This guard makes the reappearance a no-op while still reacting to a genuine
    /// change: hiding/showing/disabling a library, or flipping the merge switch.
    public func loadIfNeeded(
        for visibility: HomeLibraryVisibility,
        trigger: String = "appear",
        forceRefresh: Bool = false
    ) async {
        guard acceptLoadRequest() else { return }
        if isLoading {
            if !Task.isCancelled { retryCancelledPreparation = true }
            if forceRefresh, publishedLoadRows.contains(.continueWatching) {
                wantsReloadAfterCurrent = true
            }
            if loadingVisibility?.intent != visibility.intent {
                wantsReloadAfterCurrent = true
                aggregationTask?.cancel()
                unmergedTask?.cancel()
            }
            return
        }
        // Showing a cached snapshot from launch: refresh SILENTLY so the instant
        // hero + stable rows never flash to a full-screen skeleton. The volatile
        // Continue Watching row renders a row-sized placeholder until this finishes,
        // so old cards never swap underneath the viewer.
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
                // Nothing the viewer chose has changed — but the world may have.
                // A row older than the policy's window is refreshed **silently**:
                // the current rows stay on screen until fresh content swaps in, so
                // there is no skeleton flash and no focus reset, exactly as for the
                // launch-snapshot and post-playback refreshes. Inside the window a
                // reappearance stays the no-op it has always been, because stepping
                // into a title and back out is navigation, not new information, and
                // reloading there would reshuffle the row under the viewer for
                // nothing.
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
                    // Coming back from a detail page is navigation, not new
                    // information. Starting the multi-account fan-out in the same
                    // turn as the pop is what makes the first moments back on Home
                    // unresponsive (and lets a silent swap move the card under the
                    // viewer's finger). Let the pop settle first; a tap/scroll bumps
                    // the generation and skips the refresh outright.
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
        // Retention rule: a refresh fold arriving at `.idle`/`.loading`/`.failed`
        // must NOT tear a page that has already shown content back to the full-screen
        // skeleton rail. The loud load replaced the settled hero + rows with
        // placeholders and let every card re-render as its artwork decoded — the
        // "images leave, elements resize as they render" flicker, most visible
        // after a background return where the reload rule fires while a load is
        // still in flight or ended in a failure. Refresh SILENTLY instead: the
        // previous snapshot stays on screen until replacements are ready
        // (`load(showLoadingState: false)` keeps `state` loaded and publishes
        // rows as they arrive). The skeleton only paints for a page that has
        // never shown content at all; an explicit retry (the "Try Again" button)
        // still asks for the loud path by calling `load()` directly.
        let appearedOnce = hasReceivedLiveContent || hasCompletedHomeLoad
        await load(showLoadingState: !appearedOnce)
    }

    public func load() async {
        await load(showLoadingState: true)
    }

    /// Background catalogue changes invalidate the next visit, not the visible lineup.
    public func setNeedsRefresh() {
        needsContentRefresh = true
    }

    private func acceptLoadRequest() -> Bool {
        guard !isInvalidated, isLoadingAllowed() else { return false }
        // The tracker revision changes before its main-actor observer runs.
        if isHistoryCurrent { return true }
        if !Task.isCancelled { loadPendingHistoryChange = true }
        return false
    }

    /// Re-aggregates Home content. `showLoadingState` is `false` for a *silent*
    /// refresh (e.g. surfacing a brand-new resume after playback) — the currently
    /// loaded rows stay on screen until the fresh content swaps in, so there's no
    /// skeleton flash or focus reset for a background update.
    public func load(showLoadingState requestedLoadingState: Bool) async {
        guard acceptLoadRequest() else { return }
        deferNavigationRefreshGeneration &+= 1
        // Coalesce concurrent loads. A load is a fan-out across every signed-in
        // account — measured at ~2.5s per account on a cold launch — so two
        // overlapping ones cost double the network and CPU for one result. They
        // really do overlap: Home's first appearance calls `loadIfNeeded`, and a
        // `.mediaItemDidMutate` notification arriving during launch asks for a
        // full reload on top of it. Rather than drop the request (the caller may
        // know about a change this load started too early to see), remember it
        // and run exactly once more when the current pass finishes.
        guard !isLoading else {
            wantsReloadAfterCurrent = true
            return
        }
        recommendationContext.refresh()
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
        publishedLoadRows = []
        mutationsDuringLoad = []
        loadFailures = [:]
        loadContinueWatchingDiagnostic = nil
        detailResumeByAccount = [:]
        historyRemovalTask?.cancel()
        liveHistoryPreviews = [:]
        defer {
            discardTrackerPreview()
            if generation == loadGeneration, !isHistoryCurrent {
                loadPendingHistoryChange = true
            }
            // The view may be covered when settings change, so a discarded load
            // must arrange its own replacement instead of leaving loading rows.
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
            // A replacement view task may already have coalesced into this load.
            // No aggregation started, so do not lose its request when we exit.
            if retryCancelledPreparation { wantsReloadAfterCurrent = true }
            PlozzLog.boot("HomeVM.load CANCELLED-PREPARATION replacement=\(wantsReloadAfterCurrent)")
            return
        }
        // A failed first lookup also settles the layout: use the provider fallback.
        needsInitialLayout = false
        let previousContent = state.value
        let hadLiveContent = hasReceivedLiveContent
        let onScreenWatchlist = previousContent?.watchlist ?? []
        let onScreenContinueWatching = previousContent?.continueWatching ?? []
        let visibility = currentVisibility()
        loadingVisibility = visibility
        if receivedLiveRowsVisibility?.intent != visibility.intent {
            liveFeeds.received = []
            receivedLiveRowsVisibility = visibility
        }
        let sectionDiagnosticGeneration = sectionDiagnostics?.begin(accounts: accounts, visibility: visibility)
        defer {
            if let sectionDiagnosticGeneration { sectionDiagnostics?.cancel(sectionDiagnosticGeneration) }
        }
        let publishesProgress = showLoadingState || !hasCompletedHomeLoad
        if publishesProgress, !accounts.isEmpty {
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
        if trackerOnly, accounts.count == 1, let account = accounts.first, onScreenContinueWatching.isEmpty {
            let id = account.account.id
            let info = accounts.sourceServerInfo()
            let policy = self.policy
            configuredAggregator.onLeadingTrackerItems = { [weak self] items in
                let cards = HomeAggregator.mergedHistory(
                    policy.curated(items).map { $0.taggingSource(id) }, origin: ContinueWatchingOrigin(),
                    serverInfo: { info[$0] }, identitySources: { _ in [] }
                )
                await self?.receiveTrackerPreview(HomeAggregator.sortedByRecency(cards), generation: generation,
                                                  visibility: visibility)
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
            await self?.receiveProgress(
                progress, generation: generation, visibility: visibility,
                publishesProgress: publishesProgress
            )
        }
        // Overlay the durable outbox's not-yet-confirmed plays onto the freshly
        // fetched Continue Watching row so a reload doesn't revert it to stale
        // pre-play order while the server catches up (r8-cw-outbox-patch).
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
            // SwiftUI can cancel/restart the view-owned `.task` while this detached,
            // model-owned aggregation is still valid. Publish its completed result
            // unless the model explicitly cancelled the aggregation task itself;
            // checking the caller here discarded an 8-second five-server result and
            // forced a second full fan-out before Continue Watching appeared.
            guard !aggregationTask.isCancelled, canLoadContent,
                  generation == loadGeneration, currentVisibility() == visibility else { return }
            let pending = await pendingWatchMutations()
            let appliedRecency = await recentlyAppliedRecency()
            guard !aggregationTask.isCancelled, canLoadContent,
                  generation == loadGeneration, currentVisibility() == visibility else { return }
            noteServerConfirmed(merged.continueWatching)
            let reconciledCW = publishedLoadRows.contains(.continueWatching)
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
            // Unmerged: global Continue Watching + Watchlist stay at the top, the
            // full library inventory feeds the Libraries tiles, and each library the
            // user opted rows into contributes a block below.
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
            let reconciledCW = publishedLoadRows.contains(.continueWatching)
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
        // A SILENT background refresh that came back empty must not blank out good
        // content already on screen — e.g. the cached snapshot painted at launch,
        // or the rows after playback, when the server is momentarily unreachable.
        // Keep what's showing and bail (also skipping the Top Shelf republish that
        // would otherwise clear it). Record `lastLoadedVisibility` for THIS snapshot
        // so a reappearance with the same visibility stays a no-op (see
        // `loadIfNeeded`) instead of running a *loud* load that flashes the skeleton
        // and then drops the kept content to `.empty` if the server is still down —
        // the exact flash the cached snapshot exists to prevent. A genuine
        // visibility change still reloads; other triggers (post-play resume reload)
        // still refresh.
        // "Empty" means two different things and this rule can't tell them apart
        // on its own: a fetch that FAILED, versus a profile that watches nothing.
        // Only the first is worth papering over — treating the second as a blip
        // is what kept a switched-off server's library on screen. With no sources
        // the emptiness IS the answer, so fall through and let it stand (which
        // also republishes the Top Shelf, rather than leaving it on the old rows).
        if diagnostic != nil {
            let failures = Array(loadFailures.values)
                + content.librarySections.flatMap { $0.failures.values }
                + content.serverRows.compactMap(\.failure)
                + content.collectionRows.compactMap(\.failure)
            diagnosticOutcome = failures.isEmpty ? .succeeded
                : failures.allSatisfy { $0 == .cancelled } ? .cancelled : .failed
        }
        let hasNoMediaContent = content.isEmpty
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
        // Ordinary Home revalidation can reuse cached pages. Don't slide their
        // deadline forward every time the viewer returns to Home.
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
        if content.isEmpty, accounts.isEmpty {
            await scheduleSnapshotClear().value
            guard canLoadContent, generation == loadGeneration, currentVisibility() == visibility else { return }
        } else if hasNoMediaContent, !showLoadingState, !loadFailures.isEmpty, var previousContent {
            PlozzLog.boot("HomeVM.load KEEP-CACHED silent-empty vm=\(UInt(bitPattern: ObjectIdentifier(self).hashValue))")
            lastLoadedVisibility = visibility
            lastLoadedAt = Date()
            // Stable discovery rows may survive an outage, but old Continue Watching
            // cannot be promoted to a current answer by this fallback.
            let publication = PerformanceDiagnostics.shared.begin(.homePublish)
            previousContent.continueWatching = content.continueWatching
            previousContent.serverRows.removeAll { $0.isLoading && $0.items.isEmpty }
            previousContent.collectionRows.removeAll { $0.isLoading && $0.items.isEmpty }
            previousContent = applyingLoadMutations(to: previousContent, pending: pendingForSections)
            previousContent.sectionIssues = content.sectionIssues
            state = .loaded(previousContent)
            publication?.finish(.succeeded)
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
        // Record what this content was aggregated for so a later reappearance with
        // an unchanged visibility snapshot is recognised as a no-op (see
        // `loadIfNeeded(for:)`).
        lastLoadedVisibility = visibility
        lastLoadedAt = Date()
        // Persist a bounded snapshot of the fresh content so the next launch paints
        // Home instantly (see `HomeContentStore`). Only meaningful, non-empty
        // content is cached — a transient empty aggregate (e.g. server briefly
        // unreachable) must not overwrite a good snapshot with nothing.
        if !content.isEmpty { saveSnapshot(content) }
        notifyInitialLiveLoadSettledIfNeeded()
        PlozzLog.boot("HomeVM.load DONE vm=\(UInt(bitPattern: ObjectIdentifier(self).hashValue)) empty=\(content.isEmpty) merged=\(content.mergeLibraries) cw=\(content.continueWatching.count) latest=\(content.latest.count) wl=\(content.watchlist.count) libs=\(content.libraries.count) sections=\(content.librarySections.count)")
        // The model accepted this load. Re-hosting Home can cancel the calling
        // view task, but must not leave the shelf on the previous accepted row.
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
        // Large feeds keep exact row/item counts without an unbounded metadata walk.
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

    /// A launch cache or a local prediction is not authorization to show a title outside the app.
    public var confirmedContinueWatchingForExport: [MediaItem]? {
        guard hasCompletedHomeLoad, !isInvalidated, isSnapshotAccessAllowed() else { return nil }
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

    public func publishCurrentContent() {
        // The launch cache is per Plozz profile, not per effective server viewer.
        // It can seed Home, but it is never evidence for a system Home Screen export.
        guard hasCompletedHomeLoad, canLoadContent else { return }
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
        let latest = content.latest.filter { $0.isVisibleOnHome(isLibraryVisible: isLibraryVisible) }
        // Supersede any in-flight publish: the async per-item poster compositing
        // makes a publish take seconds, so two overlapping `load()`s would run two
        // detached publishes whose `pruneArtwork(keeping:)` calls could each delete
        // the other's freshly-written poster, leaving a snapshot pointing at a
        // now-missing file (a blank card until the next publish). Cancelling the
        // prior task first guarantees the newest publish wins.
        topShelfPublishTask?.cancel()
        let contentPublisher = contentPublisher
        topShelfPublishTask = Task.detached(priority: .utility) {
            await contentPublisher(continueWatching, latest)
        }
    }

    /// The same configured row plan used by the first progressive publication,
    /// available before asynchronous preparation starts. Unknown inventory is not
    /// replaced with guessed library or server rows.
    public var loadingPresentationContent: Content {
        planningRows(in: state.value ?? Content())
    }

    private func settleTrackerRows() {
        if let history = trackerWatchHistory, !history.observations.isEmpty {
            liveFeeds.matchedTrackerAuthority = history.authorityRevision
        }
    }

    private func pendingRows(in content: Content) -> Set<HomeRowKind> {
        // Cached discovery can paint immediately; resume targets need live history.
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
        _ items: [MediaItem], generation: UInt64, visibility: HomeLibraryVisibility
    ) async {
        guard !items.isEmpty else { return }
        let pending = await pendingWatchMutations()
        let recency = await recentlyAppliedRecency()
        guard !Task.isCancelled, canLoadContent, trackerOnly, generation == loadGeneration,
              currentVisibility() == visibility, !publishedLoadRows.contains(.continueWatching),
              state.value?.continueWatching.isEmpty != false else { return }
        var content = state.value ?? Content()
        content.continueWatching = Self.reconcileContinueWatching(items, pending: pending, appliedRecency: recency)
        content.continueWatching = mutationsDuringLoad.reduce(content.continueWatching) {
            applying($1, toContinueWatching: $0)
        }
        guard !content.continueWatching.isEmpty else { return }
        // Keep the request in flight. Its final answer still owns failures, persistence and the full row.
        liveFeeds.showingTrackerPreview = true
        pendingLoadRows.remove(.continueWatching)
        state = .loaded(content)
        HandoffDiagnostics.emit("HOME_TRACKER preview=\(content.continueWatching.count)")
    }

    private func discardTrackerPreview() {
        guard isShowingTrackerPreview else { return }
        liveFeeds.showingTrackerPreview = false
        if var content = state.value {
            content.continueWatching = []
            state = .loaded(content)
        }
    }

    private func receiveProgress(
        _ progress: HomeAggregator.Progress,
        generation: UInt64,
        visibility: HomeLibraryVisibility,
        publishesProgress: Bool
    ) async {
        guard !Task.isCancelled, canLoadContent,
              generation == loadGeneration, currentVisibility() == visibility else { return }
        loadFailures = progress.failures
        loadContinueWatchingDiagnostic = progress.continueWatchingDiagnostic
        if let sourceHistory = progress.sourceHistory {
            lastSourceHistory = sourceHistory.mapValues { items in
                mutationsDuringLoad.reduce(items) { applying($1, toContinueWatching: $0) }
            }
            historyVisibility = visibility
        }
        let ready = Set(HomeRowKind.allCases).subtracting(progress.loadingRows)
        let newlyReady = ready.subtracting(publishedLoadRows)
        guard publishesProgress || newlyReady.contains(.continueWatching) else { return }
        var resume: [MediaItem]?
        let needsPending = newlyReady.contains(.continueWatching) || (publishesProgress && visibility.usesIndividualHomeRows)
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
        if !publishesProgress {
            if let resume { content.continueWatching = resume }
            content = applyingLoadMutations(to: content, pending: pending)
            publishedLoadRows.insert(.continueWatching)
            rowFailures[.continueWatching] = progress.failures[.continueWatching]
            continueWatchingDiagnostic = progress.continueWatchingDiagnostic
            if state.value != content { state = .loaded(content) }
            return
        }
        let previousLibraryRowCount = content.librarySections.reduce(0) { $0 + $1.sections.count }
        content.mergeLibraries = !visibility.usesIndividualHomeRows
        content.serverRows = retainingServerRowContent(
            progress.content.serverRows, previous: content.serverRows
        )
        content.collectionRows = retainingCollectionRowContent(
            progress.content.collectionRows, previous: content.collectionRows
        )
        if let resume { content.continueWatching = resume }
        if newlyReady.contains(.recentlyAdded) {
            content.latest = progress.content.latest
            content.recentlyAddedCandidates = progress.content.recentlyAddedCandidates
        }
        if newlyReady.contains(.libraries) { content.libraries = progress.content.libraries }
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
                ? progress.content.libraries
                : content.libraries + progress.content.libraries.filter { library in
                    !content.libraries.contains { $0.key == library.key }
                }
            let planned = Self.plannedLibrarySections(
                libraries: inventory, visibility: visibility
            ).compactMap { planned in
                if let fresh = arrived[planned.id] { return fresh }
                // A known library omitted after its requests settled is genuinely empty.
                if ready.contains(.libraries) { return nil }
                return planned
            }
            content.librarySections = retainingLibraryRowContent(planned, previous: content.librarySections)
        }
        content = applyingLoadMutations(to: content, pending: pending)
        publishedLoadRows.formUnion(ready)
        liveFeeds.received = Self.retainedReadyRows(
            liveFeeds.received.union(ready), content: content, failures: progress.failures, visibility: visibility
        )
        // Publish failures with reconciled content, never across an await that
        // could replace a focused loading row before its usable cards arrive.
        rowFailures = progress.failures
        rowsAwaitingRetry.formUnion(progress.failures.keys)
        continueWatchingDiagnostic = progress.continueWatchingDiagnostic
        var pendingRows = progress.loadingRows.subtracting(liveFeeds.received)
        // A row holding published cards is never a placeholder. Progress is reported
        // per account, so a partly-loaded aggregate kept marking Continue Watching as
        // loading and replaced 48 rendered cards with placeholders for ~2.4s
        // (measured on device). Placeholder-ness follows the VISIBLE data, not the raw
        // aggregate: a row whose only cards are filtered out (hidden library, watched
        // Recently Added) is still empty on screen and must reserve its retry
        // footprint instead of collapsing.
        for kind in HomeRowKind.allCases {
            let rawHasContent: Bool
            let hasVisibleCards: Bool
            switch kind {
            case .continueWatching:
                rawHasContent = !content.continueWatching.isEmpty
                // Progress from another shelf must not expose cached resume
                // targets that the first live answer can immediately replace.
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
                // A row whose only cards are filtered out, or that is retrying a
                // failure, is empty on screen and must reserve its footprint.
                pendingRows.insert(kind)
            } else if !progress.loadingRows.contains(kind),
                      progress.failures[kind] == nil, !rawHasContent {
                // A settled, empty answer is not a loading row; only a query that is
                // still in flight (or a previous failure) reserves one.
                pendingRows.remove(kind)
            }
            if progress.failures[kind] == nil, !progress.loadingRows.contains(kind) {
                rowsAwaitingRetry.remove(kind)
            }
        }
        if pendingLoadRows != pendingRows { pendingLoadRows = pendingRows }
        let publication = PerformanceDiagnostics.shared.begin(.homePublish)
        if state.value != content { state = .loaded(content) }
        publication?.finish(.succeeded)
        let libraryRowCount = content.librarySections.reduce(0) { $0 + $1.sections.count }
        if libraryRowCount > previousLibraryRowCount {
            PlozzLog.boot("HomeVM.libraryRowReady rows=\(libraryRowCount)")
        }
        for row in newlyReady {
            PlozzLog.boot("HomeVM.rowReady row=\(row.rawValue)")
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

    /// Applies a watched-state or watchlist mutation to the loaded rows **in
    /// place** so affected cards immediately reflect their new state. A title marked
    /// watched leaves Continue Watching immediately; other rows retain the card and
    /// flip its badge without a refetch. A watchlist add/remove also inserts/removes
    /// the title from the Watchlist row.
    public func applyWatchedState(_ mutation: MediaItemMutation) {
        recommendationContext.refresh()
        var mutation = mutation
        if let history = trackerWatchHistory, history.enabled {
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
        // Removing the finished card isn't enough for a series: ask for its
        // successor now, even when playback started outside an empty Home.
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
            // There may be no card to update yet, but a completed episode still
            // refreshes Home through the deferred playback reload above.
            ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.homeMutationLine(
                played: mutation.played,
                resumePosition: mutation.resumePosition,
                onRow: false,
                reloadScheduled: completedEpisode,
                state: state.diagnosticName
            ))
            return
        }
        // A resume/progress change — or a *completed* play — means the user
        // actually played the title just now, so bump its recency and re-sort
        // Continue Watching to float it to the front without a full reload. A bare
        // mark-watched / favourite toggle from the context menu carries no playback
        // progress (it sets `played` but no `playedPercentage`) and must NOT
        // reorder the row — the user's focus stays put while the badge flips in
        // place. A finished PLAY reports resume 0 but playedPercentage 1, so the
        // range check must be `> 0` (not the old `> 0 && < 1`, which dropped the
        // just-finished title so its row order didn't reflect the play until the
        // next full reload removed it).
        let reflectsPlayback = (mutation.resumePosition ?? 0) > 0
            || (mutation.playedPercentage.map { $0 > 0 } ?? false)
        // A brand-new *in-progress* resume for a title that isn't on any Home row
        // yet can't be updated in place — the mutation carries only ids + state, not
        // a full card to synthesise. In-place mapping (below) would leave Continue
        // Watching unchanged, so the just-started title never appears until the next
        // full reload (relaunch). Detect that case here and trigger a *silent*
        // re-aggregation so the new card is fetched from its provider (a media
        // share reads its freshly-persisted local resume off disk) and slots in —
        // no skeleton flash, no focus reset. In-progress resumes already on the
        // row only need an in-place update; episode finishes also fetch Next Up.
        let isInProgressResume = (mutation.resumePosition ?? 0) > 0 && !(mutation.played ?? false)
        let alreadyOnHome = content.continueWatching.contains { mutation.targets($0) }
        let changedPlaybackSource = isInProgressResume && content.continueWatching.contains { card in
            guard card.usesPlaybackOriginForHistory, let source = mutation.item?.sourceAccountID else { return false }
            return source != card.sourceAccountID && mutation.targets(card)
        }
        // A title played for the first time has never been on this row, so there is
        // nothing to update in place. The card is right here on the mutation — the
        // player was holding it the whole time — so put it on the row now rather
        // than asking a server which may not have recorded the play yet. Measured on
        // device, that question is asked before our own write arrives and comes back
        // "no", which is why a title started from Search stayed missing until the
        // app was relaunched.
        var placedCard = false
        if isInProgressResume, !alreadyOnHome, let played = mutation.item {
            var card = played
            // A card retained by the player is not a current history-feed observation.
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
            // A new play is a new prediction, so it needs a new acknowledgement:
            // whatever the servers told us about this title before this moment no
            // longer settles anything. Without this a title played, removed, and
            // then played again would be treated as already-confirmed and dropped
            // on the next refresh, even though the fresh play genuinely belongs.
            for target in Self.mutationScopeKeys(mutation, card: mutation.item) {
                serverConfirmedTargets.remove(target)
            }
        }
        if isInProgressResume && (!alreadyOnHome || changedPlaybackSource) {
            // Still refresh, so the placed card is reconciled with the server's own
            // view — cross-server sources, episode linkage, artwork it may know
            // better — once that view catches up.
            scheduleHistoryReload()
        }
        ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.homeMutationLine(
            played: mutation.played,
            resumePosition: mutation.resumePosition,
            onRow: alreadyOnHome || placedCard,
            reloadScheduled: completedEpisode || changedPlaybackSource || (isInProgressResume && !alreadyOnHome),
            state: placedCard ? "loaded placed-card" : "loaded"
        ))

        // A cleared resume point means the title has nowhere left to continue from,
        // so it leaves the row — whether that came from finishing it or from the
        // viewer taking it off deliberately. Distinguished from "unchanged" by the
        // value being explicitly 0 rather than absent: `nil` means this mutation
        // says nothing about position, while 0 says there is no longer one.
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
                    // Also stamp the played source ref(s) so a subsequent
                    // cross-server re-merge folds `now` back onto the card via
                    // `unifiedWatchState` (most-recent-wins) instead of reverting
                    // the card's recency to the source's pre-play timestamp.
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
            // Float the just-played card(s) to the front while preserving the
            // relative order of every other card. We deliberately do NOT re-run the
            // recency sort here: the loaded row no longer carries the per-server
            // feeds, and re-sorting a row whose just-played cards we've optimistically
            // stamped to `now` would reshuffle it out from under the user. A stable
            // partition ("just watched" → top, everyone else in place) is the correct,
            // focus-preserving reorder.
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
        // Unmerged mode renders the per-library rows straight from
        // `librarySections`, so the same title's card there must reflect an
        // in-place mark-watched / favourite / finish too — otherwise the global
        // "Recently Added" flips but the per-library copy on the same screen stays
        // stale until relaunch. These are single-source rows, so a plain per-item
        // apply (no recency re-sort) mirrors the `latest` treatment above.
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
        // Keep the next launch snapshot in lockstep with in-session watch actions.
        // Without this, quitting after playback resurrects the pre-play Continue
        // Watching order until the next live refresh completes.
        saveSnapshot(content)
    }

    private func retainingServerRowContent(
        _ rows: [HomeServerRow], previous: [HomeServerRow]
    ) -> [HomeServerRow] {
        let cached = Dictionary(previous.map { ($0.definition, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.map { $0.retainingContent(from: cached[$0.definition], trackerOnly: trackerOnly) }
    }

    private func retainingLibraryRowContent(
        _ groups: [HomeLibrarySectionGroup], previous: [HomeLibrarySectionGroup]
    ) -> [HomeLibrarySectionGroup] {
        let cached = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return groups.map { group in
            guard let previous = cached[group.id] else { return group }
            var group = group
            let pending = group.loadingRows.union(group.failures.keys)
            let freshIDs = Set(group.sections.map(\.id))
            group.sections += previous.sections.filter {
                !(trackerOnly && $0.isWatchHistory)
                    && pending.contains(LibraryHomeRowKind(rawValue: $0.id) ?? .hubs) && !freshIDs.contains($0.id)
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
                  let cached = previous.first(where: { $0.definition == row.definition }) else { return row }
            if row.definition.sources.contains(where: \.isMDBList) {
                guard row.failure?.deniesLibraryAccess != true, row.failure != .notFound,
                      cached.canReuseListContent(in: mdbListHome)
                else { return row }
            }
            var row = row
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

    /// Re-resolves the durable alias-ordered Watchlist against already-loaded
    /// presentation candidates. No provider creation, disk read, or network work.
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
            // An explicit save survives hiding a Home row, but not disabling
            // every library that owns it. Apply the same rule to hero seeds.
            HomeViewModel.resolvedWatchlist(
                candidates: continueWatching + latest + fetched,
                fetched: fetched, lastKnown: current, handler: handler
            ).filter { $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled) }
        }
    }

    /// Re-folds Home's watchlist row shortly after a change, rather than during it.
    ///
    /// `refreshDurableWatchlist` re-resolves universal identity for every loaded
    /// card, which is the expensive graph walk the membership memo exists to avoid
    /// — and it ran synchronously the moment a watchlist notification arrived.
    /// Home stays mounted behind a pushed detail page, so pressing the watchlist
    /// button on a show ran all of that on the main thread before the frame that
    /// would show the button's new state could be drawn.
    ///
    /// Nothing here is urgent: it refreshes a row the viewer is not looking at,
    /// and the control they ARE looking at already answers from intent. Deferring
    /// lets the press paint first, and coalescing means a burst re-folds once.
    /// The notification debounce is shorter than a row animation. Check for
    /// ongoing navigation before resolving identities, not just before publishing.
    public func scheduleDurableWatchlistRefresh() {
        pendingWatchlistLoad = nil
        armDurableWatchlistRefresh()
    }

    /// Keeps a pending durable fold off the scrolling hot path.
    public func noteHomeNavigationInteraction() {
        navigationActivity.recordInteraction()
        // The viewer is already using the page; do not start a background refresh
        // underneath their tap.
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
        // Keep the inputs, not a precomputed result: identity resolution and
        // artwork rehydration are the expensive part. Never delay first content.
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

    /// The one policy for folding the durable watchlist into Home.
    ///
    /// Before the native view has loaded, the runtime contains only explicit
    /// Plozz intents. It is not an authoritative partial result: resolving
    /// against it downgraded 181 last-known titles to 78 unknown ones in both the
    /// constructor AND the first background aggregation, which is why gating the
    /// constructor alone still painted "+" on every launch.
    ///
    /// A saved Home row remains the visible truth during that startup window.
    /// Provider entries not yet reconciled against library ownership are represented
    /// by skeleton slots instead of cards with guessed ownership.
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

    /// Restores credentials on cached library-tile art before first paint.
    ///
    /// Libraries carry the account that supplied them and the provider is already
    /// alive in `accounts`; this is URL reconstruction only, never a metadata
    /// request. A provider that does not recognise the saved URL leaves it alone.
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

    /// Persists Home's snapshot after a watchlist change, off the press.
    ///
    /// `contentStore.save` JSON-encodes every row and writes the file, on the
    /// main thread. Doing that inline meant one watchlist toggle paid for a full
    /// encode of Home before the next frame could be drawn, and a burst of
    /// presses paid for one per press — the interaction visibly stalled.
    ///
    /// The snapshot is only a warm start for next launch, so it does not have to
    /// be written during the gesture. Coalescing to the last change also means a
    /// burst writes once instead of once per press.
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
                preservePreviousWatchlist: preservePreviousWatchlist,
                preservePreviousContinueWatching:
                    !self.hasCompletedHomeLoad
                    || self.rowFailures[.continueWatching] != nil,
                excludingUnconfirmedContinueWatchingIDs:
                    self.unconfirmedContinueWatchingIDs
            )
        }
    }

    /// Last session's curated hero, ready to paint in the first frame.
    ///
    /// Deliberately unconditional on which sources are enabled: a hero that starts
    /// as a skeleton on every launch is the thing this exists to prevent. What
    /// makes it safe is ``HeroDurableSnapshot`` — re-applied here on the way out,
    /// not just on the way in, so a file written by a build that predates the rule
    /// (or by one whose enrichment added a resumable source ref afterwards) cannot
    /// repaint a stale playback position either.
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
            // Eligibility depends on restored artwork. Resolve providers once per
            // bucket, before selection, rather than once per candidate.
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
                        // The cached bucket has no per-collection membership. If
                        // any selection loses access, require a fresh sample.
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
            // Legacy blobs have no source provenance. Reordering them would
            // silently turn recency/Continue Watching into discovery.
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

    /// Only the list request waits for initial authorization. Other rows can
    /// publish immediately, and the editor never receives a provisional reader.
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
        // Never let a previous grant's cards become reusable under its replacement.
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
        return HomeRowBrowseFactory.make(
            row, accounts: accounts, visibility: visibility, libraries: libraries,
            identitySources: identitySources, snapshotProvider: snapshot, pendingWatchMutations: pendingWatchMutations,
            recommendationScope: recommendationScope,
            homeSnapshot: { [weak self] kind in
                guard let self else { throw AppError.notFound }
                return try await self.contentSnapshot(for: kind, visibility: visibility)
            }
        ) { [weak self] in
            guard let self else { return false }
            return !self.isInvalidated && self.isSnapshotAccessAllowed() && self.currentVisibility() == visibility
        }
    }

    /// The editor can show its saved sample until this Home owner publishes that
    /// row. Never put an editor sample into Home's cache or treat it as a live result.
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
        // Only native media rows use this preview; don't evaluate unrelated custom feeds.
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

    /// Call at an explicit new browsing-session boundary, never from `body`.
    /// Already displayed items remain the shell's responsibility.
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

    /// Discards the launch snapshot, for a curation that authoritatively found
    /// nothing. ``cacheHeroItems(_:for:)`` deliberately refuses to write an empty
    /// set — otherwise a failed refresh would erase a good snapshot — so running
    /// out of content needs to say so explicitly rather than by omission.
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

    /// Waits for this model's latest accepted hero save/clear attempt, including a
    /// replacement requested while waiting. Completion is not proof of durability:
    /// the store retains its existing best-effort write semantics.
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

    /// Targets a server has shown us since we last wrote to them, keyed like
    /// ``MediaSourceRef/id``.
    ///
    /// Turns "absent from the feed" — which on its own is ambiguous — into two
    /// distinguishable things. Before a server has acknowledged our write, absence
    /// means it has not caught up and the just-played card deserves to be carried.
    /// Once it has returned that card even once, the prediction is fulfilled, and a
    /// later absence is the server saying the title is gone: watched elsewhere, or
    /// dismissed in its own app. Without this distinction a title removed moments
    /// after being played stayed on the row until the carry window expired, which is
    /// the mirror of the bug the window exists to prevent.
    ///
    /// A fresh play removes its targets again, because that is a new prediction
    /// awaiting a new acknowledgement.
    private var serverConfirmedTargets: Set<String> = []

    /// Cards on the row that no server has returned yet — placed from a play we
    /// just made, or carried while a server catches up.
    ///
    /// They are shown, but never **persisted**. The launch snapshot exists to
    /// repaint what the servers last said, and writing a prediction into it makes
    /// the prediction self-sustaining: the next launch paints it, that painted row
    /// is what carry-forward inspects, and the durable write record it cites is
    /// still on disk — so the card re-carries itself indefinitely and survives even
    /// a force restart. Bounded prediction, unbounded persistence, and the
    /// persistence wins. Keeping them out of the snapshot is what bounds it.
    private var unconfirmedContinueWatchingIDs: Set<String> = []

    /// Coalesces requests without losing history changes that arrive during a fetch.
    private var historyReloadInFlight = false

    /// The scope keys a mutation addresses. `scopedItemIDs` already carries the
    /// exact `(account, item)` pairs the fan-out targeted; the played card
    /// contributes its own servers so a merged title is fully covered.
    nonisolated static func mutationScopeKeys(_ mutation: MediaItemMutation, card: MediaItem?) -> Set<String> {
        // `scopedItemIDs` joins with ":", and an item id may itself contain one, so
        // split on the FIRST separator only — the account id never does.
        var keys = Set(mutation.scopedItemIDs.compactMap { scoped -> String? in
            guard let separator = scoped.firstIndex(of: ":") else { return nil }
            return String(scoped[scoped.startIndex..<separator])
                + "\u{1}"
                + String(scoped[scoped.index(after: separator)...])
        })
        if let card { keys.formUnion(scopeKeys(of: card)) }
        return keys
    }

    /// The scope keys a card answers to: every server that holds it, plus its own
    /// account-and-id pair for an unmerged single-source card.
    nonisolated static func scopeKeys(of item: MediaItem) -> Set<String> {
        var keys = Set(item.sources.map { $0.accountID + "\u{1}" + $0.itemID })
        if let account = item.sourceAccountID { keys.insert(account + "\u{1}" + item.id) }
        return keys
    }

    /// Persists the launch snapshot with predictions stripped out.
    ///
    /// What is on screen and what is worth repainting next launch are different
    /// questions. A card no server has confirmed is shown because we have good
    /// reason to expect it; it is not something to repaint from disk days later,
    /// when the reason has long since expired and no server ever agreed.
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
        durableWatchlistSaveTask = Task {
            await HomeSnapshotPersistence.shared.save(
                content,
                generation: storeGeneration,
                to: contentStore,
                preservePreviousWatchlist: preservePreviousWatchlist,
                preservePreviousContinueWatching:
                    !hasCompletedHomeLoad || rowFailures[.continueWatching] != nil,
                excludingUnconfirmedContinueWatchingIDs: unconfirmedIDs
            )
        }
    }

    private static func nextSnapshotPersistenceGeneration() -> UInt64 {
        globalSnapshotSaveGeneration &+= 1
        return globalSnapshotSaveGeneration
    }

    /// Recomputes which cards are on the row without any server having returned
    /// them, so the launch snapshot can leave them out. Replaces the set outright:
    /// a card the feed now carries has stopped being a prediction.
    private func noteUnconfirmed(reconciled: [MediaItem], fetched: [MediaItem]) {
        let confirmed = Set(fetched.map(\.id))
        unconfirmedContinueWatchingIDs = Set(
            reconciled.lazy.map(\.id).filter { !confirmed.contains($0) }
        )
    }

    /// Records that the servers have acknowledged these cards, so a later absence
    /// reads as a removal rather than as lag. See ``serverConfirmedTargets``.
    private func noteServerConfirmed(_ fetched: [MediaItem]) {
        for item in fetched { serverConfirmedTargets.formUnion(Self.scopeKeys(of: item)) }
    }

    /// Fetches Next Up and confirmed episode counts, or reconciles a newly placed
    /// resume card. Existing rows remain visible throughout.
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
            // Wake only a deadline wait, never an in-flight preview or its pacing delay.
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

    /// Give the first focus handoff and the settled hero time to commit before
    /// background feeds compete with them. Each repeat extends the same wait.
    /// Refreshes of already loaded content only wait for actual input.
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
                // New confirmations wake deadline waits; loads and teardown supersede the worker.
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

    /// Overlays the durable watch-outbox's **not-yet-confirmed** mutations onto a
    /// freshly-fetched Continue Watching row, so a reload reflects what the user
    /// just played in-app even before every server's Resume/OnDeck query catches up.
    ///
    /// Matching is by **exact server target** — a pending mutation's
    /// `(accountID, itemID)` targets against each card's source refs (and the card's
    /// own `sourceAccountID:id` for un-merged single-source cards). No canonical-id
    /// recomputation: the outbox already addresses the precise server rows, so this
    /// can't accidentally re-merge unrelated titles.
    ///
    /// For each matched card, only when the pending action is at least as recent as
    /// the card's server-reported recency (older/superseded writes are ignored):
    ///  - a **finished** play (`played == true`) drops the card — a watched title
    ///    leaves Continue Watching, anticipating the server's own removal;
    ///  - an **in-progress** play (`resumePosition > 0`) stamps the card (and its
    ///    matching source refs) with the play's `capturedAt` recency + resume, so it
    ///    floats to the correct spot;
    ///  - anything else (e.g. a bare mark-*unwatched*) is left untouched — we never
    ///    fabricate recency for a non-play, nor invent a card out of nothing.
    ///
    /// **Carrying a just-played card (`carryForward`).** The server owns watch
    /// state and wins every disagreement — but only once it has actually heard us.
    /// A play produces two independent pieces of work, telling the server where the
    /// viewer stopped and asking it what is in progress, and nothing orders them;
    /// measured on device, the ask routinely wins and the server answers about a
    /// moment before the play. Dropping the card on that answer is how a title
    /// started from Search vanished until the app was relaunched.
    ///
    /// So a card already on screen is kept when the feed omits it, and **only**
    /// while there is concrete evidence the server has not caught up yet: a write
    /// still queued for it, or one applied within `carryForwardWindow`. Outside
    /// that the card goes, without exception — which is what stops this becoming
    /// the mirror bug, a title removed on another client that Plozz keeps showing
    /// forever. It is a short-lived prediction of what the server is about to say,
    /// never a second opinion about what is true.
    ///
    /// `carryForwardWindow` is deliberately **seconds**. It covers exactly one
    /// thing: the gap between a server accepting our write and reflecting it in
    /// its own resume feed, which takes a moment, not minutes. Being offline is a
    /// different condition and is already covered by the write still being queued.
    /// Anything longer is not patience, it is a licence to keep showing a title
    /// the viewer has removed — and someone will always reach for the server's own
    /// app, so that removal has to land whatever Plozz happens to be doing.
    ///
    /// The row is then re-sorted with the aggregator's exact recency comparator so
    /// the overlaid stamps take effect. Pure and side-effect-free for testability.
    ///
    /// **Drain-time inflation clamp (`appliedRecency`).** Some servers (Plex) stamp
    /// their own view timestamp on an out-of-band resume write and can't backdate it,
    /// so an *offline-queued* resume that drains late converges at the drain clock —
    /// re-floating a stale title to the top on the next reload even though nothing was
    /// re-watched. For each source we recently applied an in-progress resume to, this
    /// clamps that source's `lastPlayedAt` back **down** to the play's real
    /// `capturedAt` (recomputing the card's folded recency), but only while the record
    /// is fresh, so it can never override a genuine later play (e.g. on another
    /// client). Clamp-only-downward: worst case a card sits slightly lower, never
    /// wrongly at the top. (h2-cw-clamp)
    public nonisolated static func reconcileContinueWatching(
        _ items: [MediaItem],
        pending: [WatchMutation],
        appliedRecency: [String: AppliedResumeRecord] = [:],
        carryForward: [MediaItem] = [],
        serverConfirmed: Set<String> = [],
        now: Date = Date(),
        clampFreshness: TimeInterval = 30 * 60,
        carryForwardWindow: TimeInterval = 20
    ) -> [MediaItem] {
        guard !pending.isEmpty || !appliedRecency.isEmpty else {
            return items.filter(ContinueWatchingPolicy.admits)
        }

        let history = PendingHistory(pending)

        let candidates = items + carriedForward(
            carryForward,
            fetched: items,
            pending: pending,
            appliedRecency: appliedRecency,
            serverConfirmed: serverConfirmed,
            now: now,
            window: carryForwardWindow
        )
        var overlaid: [MediaItem] = []
        overlaid.reserveCapacity(candidates.count)
        for rawItem in candidates {
            // Undo any server drain-time timestamp inflation before the pending
            // overlay reads the card's recency, so an offline-drained Plex resume
            // can't leave a stale play floating at the top.
            let item = appliedRecency.isEmpty
                ? rawItem
                : clampInflatedRecency(rawItem, appliedRecency: appliedRecency, now: now, clampFreshness: clampFreshness)
            if let updated = history.resume(item) { overlaid.append(updated) }
        }
        return HomeAggregator.sortedByRecency(overlaid.filter(ContinueWatchingPolicy.admits))
    }

    typealias PendingHistory = HomePendingHistory

    /// Cards on screen that the fresh feed left out, kept only while a write for
    /// them is still queued or landed within `window`.
    ///
    /// The window is what keeps the server authoritative. Our write is accepted in
    /// well under a second, so a feed that still omits the title minutes later is
    /// not lagging — it is telling us something (watched elsewhere, dismissed on
    /// another client) and it gets to be right.
    private nonisolated static func carriedForward(
        _ candidates: [MediaItem],
        fetched: [MediaItem],
        pending: [WatchMutation],
        appliedRecency: [String: AppliedResumeRecord],
        serverConfirmed: Set<String>,
        now: Date,
        window: TimeInterval
    ) -> [MediaItem] {
        guard !candidates.isEmpty else { return [] }
        func scopeKey(_ accountID: String, _ itemID: String) -> String { accountID + "\u{1}" + itemID }

        var present = Set<String>()
        for item in fetched {
            for source in item.sources { present.insert(scopeKey(source.accountID, source.itemID)) }
            if let account = item.sourceAccountID { present.insert(scopeKey(account, item.id)) }
        }
        // Writes still queued for a title — the server demonstrably has not seen it.
        var queued = Set<String>()
        for mutation in pending where (mutation.resumePosition ?? 0) > 0 && mutation.played != true {
            for target in mutation.targets { queued.insert(scopeKey(target.accountID, target.itemID)) }
        }
        // Writes that landed recently enough that the feed may not show them yet.
        var recentlyWritten = Set<String>()
        for (key, record) in appliedRecency where now.timeIntervalSince(record.appliedAt) <= window {
            // `appliedRecency` keys on "accountID:itemID"; re-key to the scoped form.
            guard let separator = key.firstIndex(of: ":") else { continue }
            recentlyWritten.insert(
                scopeKey(String(key[key.startIndex..<separator]), String(key[key.index(after: separator)...]))
            )
        }

        var carried: [MediaItem] = []
        for candidate in candidates {
            // Only ever carry something genuinely in progress. A finish is supposed
            // to leave the row, so its absence is the intended outcome.
            guard (candidate.resumePosition ?? 0) > 0 else { continue }
            let keys = PendingHistory.keys(of: candidate)
            guard !keys.isDisjoint(with: queued) || !keys.isDisjoint(with: recentlyWritten) else { continue }
            guard keys.isDisjoint(with: present) else { continue }
            // The server already acknowledged this write once. Its absence now is an
            // answer, not a lag, and it outranks anything we predicted.
            guard keys.isDisjoint(with: serverConfirmed) else { continue }
            var prediction = candidate
            prediction.isServerWatchHistoryMember = false
            carried.append(prediction)
        }
        if !carried.isEmpty {
            ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.carryForwardLine(
                titles: carried.map(\.title)
            ))
        }
        return carried
    }

    /// Pending in-progress plays that matched **no card** in the freshly fetched
    /// feed.
    ///
    /// ``reconcileContinueWatching`` may drop a card or restamp one, but it
    /// deliberately never invents one — it will not fabricate a row the feed did
    /// not return. That is the right call for correctness and it leaves a real
    /// gap: a title the viewer just started, which the server has not yet listed,
    /// has nowhere to be put. The row then stays silently wrong until some later
    /// refresh happens to catch the server up, which in practice is the next
    /// launch. Starting something from Search is the everyday way to hit this,
    /// because a title reached from Search is precisely one that was not already
    /// on the row.
    ///
    /// Naming those plays turns "nothing appeared" into an observation. Pure, so
    /// it is testable and costs nothing when diagnostics are off.
    public nonisolated static func unmatchedPendingTargets(
        in items: [MediaItem],
        pending: [WatchMutation]
    ) -> [String] {
        guard !pending.isEmpty else { return [] }
        func key(_ accountID: String, _ itemID: String) -> String { accountID + "\u{1}" + itemID }
        var present = Set<String>()
        for item in items {
            for source in item.sources { present.insert(key(source.accountID, source.itemID)) }
            if let account = item.sourceAccountID { present.insert(key(account, item.id)) }
        }
        var unmatched: [String] = []
        var seen = Set<String>()
        // Only in-progress plays: a finished one is *supposed* to be absent from
        // the row, so its absence is the correct outcome rather than a gap.
        for mutation in pending where (mutation.resumePosition ?? 0) > 0 && mutation.played != true {
            for target in mutation.targets {
                let target_key = key(target.accountID, target.itemID)
                guard !present.contains(target_key), seen.insert(target_key).inserted else { continue }
                unmatched.append("\(target.accountID):\(target.itemID)")
            }
        }
        return unmatched
    }

    /// Emits what the overlay did to one fetched feed. Gated; free when off.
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

    /// Clamps a card's server-reported recency **down** to the real play time for any
    /// source we recently applied an in-progress resume to, undoing a server's
    /// drain-time timestamp inflation (see ``reconcileContinueWatching``). Only fires
    /// while the record is fresh (`now − appliedAt ≤ clampFreshness`, device clock)
    /// and only when the server shows something newer than the true play — so it can
    /// never lower a genuine later play made elsewhere. Downward-only.
    nonisolated private static func clampInflatedRecency(
        _ item: MediaItem,
        appliedRecency: [String: AppliedResumeRecord],
        now: Date,
        clampFreshness: TimeInterval
    ) -> MediaItem {
        func recordKey(_ accountID: String, _ itemID: String) -> String { accountID + ":" + itemID }
        func freshCapture(_ accountID: String, _ itemID: String) -> Date? {
            guard let record = appliedRecency[recordKey(accountID, itemID)],
                  now.timeIntervalSince(record.appliedAt) <= clampFreshness else { return nil }
            return record.capturedAt
        }

        var updated = item
        if !updated.sources.isEmpty, !item.usesPlaybackOriginForHistory {
            var didClamp = false
            updated.sources = updated.sources.map { ref in
                guard let capturedAt = freshCapture(ref.accountID, ref.itemID),
                      let reported = ref.lastPlayedAt, reported > capturedAt else { return ref }
                didClamp = true
                var r = ref
                r.lastPlayedAt = capturedAt
                return r
            }
            guard didClamp else { return item }
            // Re-fold the card's recency from the clamped sources (most-recent-wins);
            // only ever lower it, never raise.
            if let folded = MediaItemMerger.unifiedWatchState(from: updated.sources).lastPlayedAt,
               folded < (updated.lastPlayedAt ?? .distantFuture) {
                updated.lastPlayedAt = folded
            }
            return updated
        }
        // Un-merged single-source card: no source refs, recency is on the item.
        if let account = item.sourceAccountID,
           let capturedAt = freshCapture(account, item.id),
           let reported = item.lastPlayedAt, reported > capturedAt {
            updated.lastPlayedAt = capturedAt
        }
        return updated
    }

    /// Reconciles the Watchlist row with a favorite mutation: removes titles that
    /// were un-favorited, and surfaces newly-favorited titles already present in
    /// another loaded row (so the row updates without a full reload). Non-favorite
    /// mutations only refresh the favorite flag on existing cards.
    private func updatedWatchlist(
        _ watchlist: [MediaItem],
        mutation: MediaItemMutation,
        in content: Content
    ) -> [MediaItem] {
        var updated = watchlist.map { apply(mutation, to: $0) }
        guard let favorite = mutation.favorite else { return updated }
        if favorite {
            // De-dup by (account, id), not bare id: a raw item id collides across
            // servers (two Plex servers can share a ratingKey), which would wrongly
            // suppress a genuine favorite that lives on a different server.
            // (r6-watchlist-bareid)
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

    /// Re-folds the *current* cross-server identity sources into the already-loaded
    /// rows **in place**, without a refetch. Invoked when the identity index warms
    /// further (a new account finishes indexing) so a card that cold-loaded before
    /// its local twin was known picks that twin up — which is what lets play-time
    /// selection route to the local (same-LAN) copy instead of a remote one.
    ///
    /// This mirrors ``HomeAggregator``'s row merge exactly: re-run the same
    /// identity/merge core over the loaded cards with the live `identitySources`
    /// closure (which reads the freshest snapshot) plus the accounts' server info.
    /// `MediaItemMerger.merge` is idempotent and order-stable over already-merged
    /// cards, so Continue Watching order — and therefore the user's focus — is
    /// preserved; only each card's `sources` set grows. Crucially it does **not**
    /// re-sort Continue Watching: the recency order is authoritative from load time
    /// and re-sorting the feed-less loaded row is what used to shuffle the row on
    /// every index warm. State is only republished when something actually changed,
    /// so a re-enrich that surfaces no new source is a true no-op (no view churn).
    /// The merge and equality check run off MainActor. A content revision protects
    /// newer reloads and watch mutations while that immutable snapshot is processed.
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
            // Identity graph traversal and title normalization can take seconds
            // for a large library. Only the final publication belongs on MainActor.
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
                // Keep the existing order and avoid publishing an unchanged snapshot.
                return updated == current ? nil : updated
            }
            let updated = await withTaskCancellationHandler {
                await merge.value
            } onCancel: {
                merge.cancel()
            }

            guard !Task.isCancelled, canLoadContent, generation == reenrichGeneration else { return }
            // A reload or watch mutation can land while the merge is running.
            // Re-fold that newer content instead of restoring stale cards or progress.
            guard stateRevision == revision else { continue }
            if let updated { state = .loaded(updated) }
            return
        }
    }

    /// Coalesced entry point for the `identityIndexDidUpdate` notification. The
    /// index publishes once per warmed account, so on a multi-server boot this
    /// fires in a tight burst; debouncing collapses it to a single ``reenrich()``
    /// once the burst settles, avoiding O(accounts × rows) redundant
    /// merges. A prior pending pass is cancelled so only the latest snapshot is
    /// folded. Callers that need to await the fold (tests, explicit refresh) call
    /// ``reenrich()`` directly.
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

    /// Current durable watched/unwatched intents, projected into the same
    /// optimistic mutation shape visible surfaces already consume.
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

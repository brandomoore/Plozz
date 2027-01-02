import CoreModels
import Observation
import XCTest
@testable import FeatureHomeCore

@MainActor
final class UniversalWatchlistHomeTests: XCTestCase {
    func testUnchangedDurableWatchlistDoesNotRebuildHome() {
        let item = MediaItem(id: "saved", title: "Saved", kind: .movie, watchlistAliasID: MediaAliasID())
        let handler = UniversalWatchlistHomeHandler(items: [item])
        let model = HomeViewModel(
            accounts: [], contentStore: UniversalWatchlistHomeStore(content: .init(watchlist: [item])),
            mediaItemActionHandler: handler
        )
        XCTAssertEqual(model.state.value?.watchlist.map(\.id), ["saved"])
        withObservationTracking {
            _ = model.state
        } onChange: {
            XCTFail("An unchanged watchlist invalidated Home")
        }
        model.refreshDurableWatchlist()
    }

    func testCachedProviderWatchlistIsReplacedByDurableAliasOrder() {
        let oldProviderFavorite = MediaItem(
            id: "old",
            title: "Old",
            kind: .movie,
            isFavorite: true
        )
        let second = MediaItem(
            id: "second",
            title: "Second",
            kind: .series,
            watchlistAliasID: MediaAliasID()
        )
        let first = MediaItem(
            id: "first",
            title: "First",
            kind: .movie,
            watchlistAliasID: MediaAliasID()
        )
        let store = UniversalWatchlistHomeStore(
            content: .init(watchlist: [oldProviderFavorite])
        )
        let handler = UniversalWatchlistHomeHandler(items: [first, second])

        let model = HomeViewModel(
            accounts: [],
            contentStore: store,
            mediaItemActionHandler: handler
        )

        guard case .loaded(let content) = model.state else {
            return XCTFail("Expected cached content")
        }
        XCTAssertEqual(content.watchlist.map(\.title), ["First", "Second"])
        XCTAssertEqual(
            content.watchlist.map(\.stablePresentationID),
            [first.stablePresentationID, second.stablePresentationID]
        )
    }

    func testDurableAdditionUsesAuthoritativeOrder() {
        let older = MediaItem(
            id: "older",
            title: "Older",
            kind: .movie,
            watchlistAliasID: MediaAliasID()
        )
        let newlyAdded = MediaItem(
            id: "new",
            title: "New",
            kind: .series,
            watchlistAliasID: MediaAliasID()
        )
        let store = UniversalWatchlistHomeStore(
            content: .init(watchlist: [older])
        )
        let handler = UniversalWatchlistHomeHandler(items: [older])
        let model = HomeViewModel(
            accounts: [],
            contentStore: store,
            mediaItemActionHandler: handler
        )

        handler.items = [newlyAdded, older]
        model.refreshDurableWatchlist()

        guard case .loaded(let content) = model.state else {
            return XCTFail("Expected loaded content")
        }
        XCTAssertEqual(content.watchlist.map(\.title), ["New", "Older"])
        XCTAssertEqual(
            content.watchlist.map(\.stablePresentationID),
            [newlyAdded.stablePresentationID, older.stablePresentationID]
        )
    }

    func testCachedRowIsNotDowngradedBeforeWatchlistCacheLoads() {
        let cachedOwned = MediaItem(
            id: "owned",
            title: "Cached owned copy",
            kind: .movie,
            watchlistAliasID: MediaAliasID(),
            locallyValidatedPlayableSource: true
        )
        let explicitOnly = MediaItem(
            id: "explicit",
            title: "Explicit only",
            kind: .movie,
            watchlistAliasID: MediaAliasID(),
            availability: .unknown,
            locallyValidatedPlayableSource: false
        )
        let store = UniversalWatchlistHomeStore(
            content: .init(watchlist: [cachedOwned])
        )
        let handler = UniversalWatchlistHomeHandler(
            items: [explicitOnly],
            ready: false
        )

        let model = HomeViewModel(
            accounts: [],
            contentStore: store,
            mediaItemActionHandler: handler
        )

        guard case .loaded(let initial) = model.state else {
            return XCTFail("Expected cached content")
        }
        XCTAssertEqual(initial.watchlist.map(\.id), ["owned"])
        XCTAssertTrue(
            initial.watchlist[0].locallyValidatedPlayableSource,
            "The first frame must keep last-known ownership"
        )

        handler.ready = true
        model.refreshDurableWatchlist()
        guard case .loaded(let refreshed) = model.state else {
            return XCTFail("Expected refreshed content")
        }
        XCTAssertEqual(refreshed.watchlist.map(\.id), ["explicit"])
    }

    func testBackgroundAggregationKeepsResolvedRowBeforeCacheIsReady() {
        let freshlyFetched = (0..<177).map {
            MediaItem(id: "item-\($0)", title: "Item \($0)", kind: .movie)
        }
        let cached = Array(freshlyFetched.prefix(30)) + [
            MediaItem(
                id: "tracker-only",
                title: "Tracker only",
                kind: .series,
                locallyValidatedPlayableSource: true
            )
        ]
        let handler = UniversalWatchlistHomeHandler(
            items: freshlyFetched,
            ready: false
        )

        let beforeCache = HomeViewModel.resolvedWatchlist(
            candidates: freshlyFetched,
            fetched: freshlyFetched,
            lastKnown: cached,
            handler: handler
        )
        XCTAssertEqual(beforeCache.map(\.id), cached.map(\.id))
        XCTAssertTrue(
            beforeCache.last?.locallyValidatedPlayableSource == true,
            "Resolved cached entries remain visible until durable reconciliation"
        )

        handler.ready = true
        let afterCache = HomeViewModel.resolvedWatchlist(
            candidates: cached + freshlyFetched,
            fetched: freshlyFetched,
            lastKnown: cached,
            handler: handler
        )
        XCTAssertEqual(afterCache.map(\.id), freshlyFetched.map(\.id))
    }

    func testAuthoritativeRefreshAppliesServerOrderAfterInteractionSettles() {
        let first = MediaItem(
            id: "first",
            title: "First",
            kind: .movie,
            watchlistAliasID: MediaAliasID()
        )
        let second = MediaItem(
            id: "second",
            title: "Second",
            kind: .movie,
            watchlistAliasID: MediaAliasID()
        )
        let new = MediaItem(
            id: "new",
            title: "New",
            kind: .movie,
            watchlistAliasID: MediaAliasID()
        )

        let stable = HomeViewModel.stabilizedWatchlist(
            current: [first, second],
            authoritative: [new, second, first]
        )

        XCTAssertEqual(stable.map(\.id), ["new", "second", "first"])
    }

    func testAuthoritativeRefreshDeduplicatesStablePresentationIDs() {
        let aliasID = MediaAliasID()
        let stale = MediaItem(
            id: "stale",
            title: "Stale",
            kind: .movie,
            watchlistAliasID: aliasID
        )
        let refreshed = MediaItem(
            id: "refreshed",
            title: "Refreshed",
            kind: .movie,
            watchlistAliasID: aliasID
        )

        let stable = HomeViewModel.stabilizedWatchlist(
            current: [stale, stale],
            authoritative: [refreshed, refreshed]
        )

        XCTAssertEqual(stable.map(\.id), ["refreshed"])
    }

    func testAuthoritativeRefreshWaitsForNavigationToSettle() async throws {
        let first = MediaItem(
            id: "first",
            title: "First",
            kind: .movie,
            watchlistAliasID: MediaAliasID()
        )
        let second = MediaItem(
            id: "second",
            title: "Second",
            kind: .movie,
            watchlistAliasID: MediaAliasID()
        )
        let handler = UniversalWatchlistHomeHandler(items: [first, second])
        let model = HomeViewModel(
            accounts: [],
            contentStore: UniversalWatchlistHomeStore(
                content: .init(watchlist: [first, second])
            ),
            mediaItemActionHandler: handler
        )

        handler.items = [second, first]
        let initialCalls = handler.resolveCallCount
        model.noteHomeNavigationInteraction()
        model.refreshDurableWatchlist()
        XCTAssertEqual(handler.resolveCallCount, initialCalls)

        guard case .loaded(let browsing) = model.state else {
            return XCTFail("Expected loaded content")
        }
        XCTAssertEqual(browsing.watchlist.map(\.id), ["first", "second"])

        try await waitForFold(handler, after: initialCalls)

        guard case .loaded(let settled) = model.state else {
            return XCTFail("Expected loaded content")
        }
        XCTAssertEqual(settled.watchlist.map(\.id), ["second", "first"])
    }

    func testHomeLoadDefersWatchlistResolutionAndArtworkUntilNavigationSettles() async throws {
        let old = MediaItem(id: "old", title: "Old", kind: .movie, watchlistAliasID: MediaAliasID())
        let new = MediaItem(id: "new", title: "New", kind: .movie, watchlistAliasID: MediaAliasID())
        let disabled = MediaItem(id: "disabled", title: "Disabled", kind: .movie,
                                 sourceAccountID: "account", libraryID: "hidden")
        for merged in [true, false] {
            let handler = UniversalWatchlistHomeHandler(items: [old])
            let model = HomeViewModel(
                accounts: [], layoutStore: InMemoryHomeLayoutStore(),
                contentStore: UniversalWatchlistHomeStore(content: .init(watchlist: [old])),
                currentVisibility: { .init(mergeLibrariesOnHome: merged, disabledKeys: ["account:hidden"]) },
                mediaItemActionHandler: handler
            )
            var batches: [[String]] = []
            handler.rehydrate = { items in
                batches.append(items.map(\.id))
                return items
            }
            let before = handler.resolveCallCount
            model.noteHomeNavigationInteraction()
            await model.load(showLoadingState: false)
            XCTAssertEqual(handler.resolveCallCount, before)
            XCTAssertTrue(batches.isEmpty)
            XCTAssertEqual(model.state.value?.watchlist.map(\.id), ["old"])

            handler.items = [new, disabled]
            try await waitForFold(handler, after: before)
            XCTAssertEqual(batches, [["new", "disabled"]])
            XCTAssertEqual(model.state.value?.watchlist.map(\.id), ["new"])
        }
    }

    func testFirstWatchlistContentDoesNotWaitForNavigation() async {
        let first = MediaItem(id: "first", title: "First", kind: .movie, watchlistAliasID: MediaAliasID())
        let handler = UniversalWatchlistHomeHandler(items: [first])
        let model = HomeViewModel(
            accounts: [], layoutStore: InMemoryHomeLayoutStore(), mediaItemActionHandler: handler
        )
        model.noteHomeNavigationInteraction()
        await model.load(showLoadingState: false)
        XCTAssertEqual(model.state.value?.watchlist.map(\.id), ["first"])
    }

    func testNewDurableChangeInvalidatesDeferredAuthoritativeSnapshot() async throws {
        let first = MediaItem(
            id: "first",
            title: "First",
            kind: .movie,
            watchlistAliasID: MediaAliasID()
        )
        let second = MediaItem(
            id: "second",
            title: "Second",
            kind: .movie,
            watchlistAliasID: MediaAliasID()
        )
        let handler = UniversalWatchlistHomeHandler(items: [second, first])
        let model = HomeViewModel(
            accounts: [],
            contentStore: UniversalWatchlistHomeStore(
                content: .init(watchlist: [first, second])
            ),
            mediaItemActionHandler: handler
        )

        let initialCalls = handler.resolveCallCount
        model.noteHomeNavigationInteraction()
        await model.load(showLoadingState: false)
        XCTAssertEqual(handler.resolveCallCount, initialCalls)
        handler.items = [first]
        model.scheduleDurableWatchlistRefresh()
        try await waitForFold(handler, after: initialCalls)

        guard case .loaded(let settled) = model.state else {
            return XCTFail("Expected loaded content")
        }
        XCTAssertEqual(settled.watchlist.map(\.id), ["first"])
    }

    func testResolvedMembershipShowsSkeletonsWhileOwnershipCatchesUp() {
        let visible = MediaItem(
            id: "visible",
            title: "Visible",
            kind: .movie,
            watchlistAliasID: MediaAliasID()
        )
        let handler = UniversalWatchlistHomeHandler(items: [visible])
        handler.loadingTarget = 3
        let model = HomeViewModel(
            accounts: [],
            contentStore: UniversalWatchlistHomeStore(
                content: .init(watchlist: [visible])
            ),
            mediaItemActionHandler: handler
        )

        XCTAssertEqual(model.watchlistLoadingPlaceholderCount, 2)
    }

    func testReadyDurableWatchlistCanAuthoritativelyClearLastKnownRow() {
        let cached = MediaItem(
            id: "removed",
            title: "Removed title",
            kind: .movie
        )
        let handler = UniversalWatchlistHomeHandler(items: [], ready: true)

        let resolved = HomeViewModel.resolvedWatchlist(
            candidates: [cached],
            fetched: [cached],
            lastKnown: [cached],
            handler: handler
        )

        XCTAssertTrue(resolved.isEmpty)
    }

    func testProvisionalSavePreservesUnresolvedCardsAndUpdatesVisibleCards() async {
        let unresolved = MediaItem(
            id: "unresolved",
            title: "Unresolved",
            kind: .movie,
            availability: .unknown,
            locallyValidatedPlayableSource: false
        )
        let owned = MediaItem(
            id: "owned",
            title: "Owned",
            kind: .movie,
            locallyValidatedPlayableSource: true
        )
        let store = UniversalWatchlistHomeStore(
            content: .init(watchlist: [unresolved, owned]),
            clearsOnRequest: false
        )
        let handler = UniversalWatchlistHomeHandler(
            items: [unresolved, owned],
            ready: false
        )
        let model = HomeViewModel(
            accounts: [],
            contentStore: store,
            mediaItemActionHandler: handler
        )

        model.applyWatchedState(
            MediaItemMutation(itemIDs: [owned.id], played: true)
        )
        for _ in 0..<100 where store.load()?.watchlist.last?.isPlayed != true {
            await Task.yield()
        }

        let saved = store.load()?.watchlist
        XCTAssertEqual(saved?.map(\.id), [unresolved.id, owned.id])
        XCTAssertEqual(saved?.last?.isPlayed, true)
    }

    func testSnapshotPersistenceRunsOffTheMainThread() async {
        let item = MediaItem(
            id: "owned",
            title: "Owned",
            kind: .movie,
            locallyValidatedPlayableSource: true
        )
        let store = ThreadRecordingHomeStore(
            content: .init(watchlist: [item])
        )
        let model = HomeViewModel(
            accounts: [],
            contentStore: store,
            mediaItemActionHandler:
                UniversalWatchlistHomeHandler(items: [item])
        )

        model.applyWatchedState(
            MediaItemMutation(itemIDs: [item.id], played: true)
        )
        for _ in 0..<100 where store.saveThreadWasMain == nil {
            await Task.yield()
        }

        XCTAssertEqual(store.saveThreadWasMain, false)
    }

    func testFirstPaintRehydratesOwnedArtworkBeforePublishing() {
        let saved = MediaItem(
            id: "4407",
            title: "Arcane",
            kind: .series,
            posterURL: URL(
                string: "https://plex.example/photo/:/transcode"
            ),
            locallyValidatedPlayableSource: true,
            sourceAccountID: "plex"
        )
        let signed = URL(
            string:
                "https://plex.example/photo/:/transcode"
                + "?X-Plex-Token=current"
        )!
        let handler = UniversalWatchlistHomeHandler(
            items: [saved],
            ready: false,
            rehydrate: { items in
                items.map { item in
                    var item = item
                    item.posterURL = signed
                    return item
                }
            }
        )
        let model = HomeViewModel(
            accounts: [],
            contentStore: UniversalWatchlistHomeStore(
                content: .init(watchlist: [saved])
            ),
            mediaItemActionHandler: handler
        )

        guard case .loaded(let content) = model.state else {
            return XCTFail("Expected cached content")
        }
        XCTAssertEqual(content.watchlist.first?.posterURL, signed)
    }

    func testProfilePreviewArtworkBatchesRowsWithoutMovingFilteredCards() {
        let first = MediaItem(id: "one", title: "First", kind: .movie)
        let second = MediaItem(id: "two", title: "Second", kind: .movie)
        var alternate = first
        alternate.title = "Alternate"
        let row = HomeCollectionRow(definition: CollectionSection(sources: []), items: [second, first, alternate])
        let saved = HomeContent(latest: [first], collectionRows: [row], recentlyAddedCandidates: [first, second])
        var batches = 0
        let handler = UniversalWatchlistHomeHandler(items: []) { items in
            batches += 1
            XCTAssertEqual(items, [first, second, alternate])
            return items.map { item in
                var signed = item
                signed.posterURL = URL(string: "https://example.com/\(item.id)")
                return signed
            }
        }
        var restored = saved
        restored.restorePreviewArtwork(using: handler)
        XCTAssertEqual(batches, 1)
        XCTAssertEqual(restored.latest.first?.posterURL?.lastPathComponent, first.id)
        XCTAssertEqual(restored.recentlyAddedCandidates?.compactMap { $0.posterURL?.lastPathComponent }, [first.id, second.id])
        XCTAssertEqual(restored.collectionRows.first?.items.compactMap { $0.posterURL?.lastPathComponent }, [second.id, first.id, first.id])
        XCTAssertEqual(restored.collectionRows.first?.items.last?.title, alternate.title)

        handler.rehydrate = { $0.filter { $0.id != first.id } }
        restored.restorePreviewArtwork(using: handler)
        XCTAssertTrue(restored.latest.isEmpty)
        XCTAssertEqual(restored.recentlyAddedCandidates?.map(\.id), [second.id])
        XCTAssertEqual(restored.collectionRows.first?.items.map(\.id), [second.id])
    }

    func testLaunchHeroRestoresCandidateArtworkTogetherBeforeSelection() throws {
        var settings = HeroSettings.default
        settings.sources = [.featured]
        settings.maxItems = 1
        let store = InMemoryHomeContentStore()
        let candidates = ["missing", "available", "other"].map { MediaItem(id: $0, title: $0, kind: .movie) }
        store.saveHeroCandidatePool(.init(buckets: [.init(source: .featured, items: candidates)]),
                                    for: .init(settings: settings))
        var batches: [[String]] = []
        let handler = UniversalWatchlistHomeHandler(items: []) { items in
            batches.append(items.map(\.id))
            return items.map { item in
                var restored = item
                if item.id == "available" { restored.backdropURL = URL(string: "https://example.com/art.jpg") }
                return restored
            }
        }
        let home = HomeViewModel(accounts: [], layoutStore: InMemoryHomeLayoutStore(),
                                 contentStore: store, mediaItemActionHandler: handler)
        batches.removeAll()
        let selected = try XCTUnwrap(home.cachedHeroItems(for: settings))
        XCTAssertEqual(selected.map(\.id), ["available"])
        XCTAssertEqual(batches.first, candidates.map(\.id))
        let calls = batches.count
        XCTAssertEqual(home.cachedHeroItems(for: settings), selected)
        XCTAssertEqual(batches.count, calls)
    }

    func testCacheRefreshBurstsPublishNewestSnapshotOnlyAfterNavigationSettles() async throws {
        let old = MediaItem(id: "old", title: "Old", kind: .movie, watchlistAliasID: MediaAliasID())
        let newest = MediaItem(id: "new", title: "New", kind: .movie, watchlistAliasID: MediaAliasID())
        let handler = UniversalWatchlistHomeHandler(items: [old])
        let model = HomeViewModel(
            accounts: [],
            contentStore: UniversalWatchlistHomeStore(content: .init(watchlist: [old])),
            mediaItemActionHandler: handler
        )
        let initialCalls = handler.resolveCallCount
        for _ in 0..<5 {
            handler.items = [newest, old]
            model.scheduleDurableWatchlistRefresh()
            model.noteHomeNavigationInteraction()
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(handler.resolveCallCount, initialCalls)
            XCTAssertEqual(model.state.value?.watchlist.map(\.id), ["old"])
        }
        try await waitForFold(handler, after: initialCalls)
        XCTAssertEqual(model.state.value?.watchlist.map(\.id), ["new", "old"])
    }

    func testNavigationDefersPendingWatchlistFoldUntilInputSettles() async throws {
        let item = MediaItem(
            id: "one",
            title: "One",
            kind: .movie,
            watchlistAliasID: MediaAliasID()
        )
        let handler = UniversalWatchlistHomeHandler(items: [item])
        let model = HomeViewModel(
            accounts: [],
            contentStore: UniversalWatchlistHomeStore(
                content: .init(watchlist: [item])
            ),
            mediaItemActionHandler: handler
        )
        let initialCalls = handler.resolveCallCount

        model.scheduleDurableWatchlistRefresh()
        try await Task.sleep(for: .milliseconds(150))
        model.noteHomeNavigationInteraction()
        try await Task.sleep(for: .milliseconds(450))

        XCTAssertEqual(handler.resolveCallCount, initialCalls)
        model.noteHomeNavigationInteraction()
        let lastPress = ContinuousClock.now
        try await waitForFold(handler, after: initialCalls)
        XCTAssertGreaterThanOrEqual(lastPress.duration(to: .now), .milliseconds(800))
    }

    private func waitForFold(_ handler: UniversalWatchlistHomeHandler, after initialCalls: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while handler.resolveCallCount == initialCalls, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(handler.resolveCallCount, initialCalls + 1)
    }
}

@MainActor
private final class UniversalWatchlistHomeHandler: MediaItemActionHandling {
    var items: [MediaItem]
    var ready: Bool
    var loadingTarget: Int?
    var rehydrate: ([MediaItem]) -> [MediaItem]
    private(set) var resolveCallCount = 0
    init(
        items: [MediaItem],
        ready: Bool = true,
        rehydrate: @escaping ([MediaItem]) -> [MediaItem] = { $0 }
    ) {
        self.items = items
        self.ready = ready
        self.rehydrate = rehydrate
    }
    func actions(
        for item: MediaItem,
        context: MediaItemActionContext
    ) -> [MediaItemAction] { [] }
    func perform(
        _ action: MediaItemAction,
        on item: MediaItem,
        context: MediaItemActionContext
    ) {}
    func durableWatchlistItems(from candidates: [MediaItem]) -> [MediaItem] {
        resolveCallCount += 1
        return items
    }
    func isDurableWatchlistPresentationReady() -> Bool { ready }
    func durableWatchlistLoadingTargetCount() -> Int? { loadingTarget }
    func rehydratePersistedArtwork(_ items: [MediaItem]) -> [MediaItem] {
        rehydrate(items)
    }
}

private final class UniversalWatchlistHomeStore:
    HomeContentStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var content: HomeViewModel.Content?
    private let clearsOnRequest: Bool
    init(
        content: HomeViewModel.Content?,
        clearsOnRequest: Bool = true
    ) {
        self.content = content
        self.clearsOnRequest = clearsOnRequest
    }
    func load() -> HomeViewModel.Content? {
        lock.lock()
        defer { lock.unlock() }
        return content
    }
    func save(_ content: HomeViewModel.Content) {
        lock.lock()
        self.content = content
        lock.unlock()
    }
    func clear() {
        lock.lock()
        if clearsOnRequest { content = nil }
        lock.unlock()
    }
    func loadHero(for key: HeroConfigurationKey) -> [MediaItem]? { nil }
    func saveHero(_ items: [MediaItem], for key: HeroConfigurationKey) {}
    func clearHero() {}
    func clearRows() { clear() }
}

private final class ThreadRecordingHomeStore:
    HomeContentStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var content: HomeViewModel.Content?
    private var recordedSaveThreadWasMain: Bool?

    init(content: HomeViewModel.Content?) {
        self.content = content
    }

    var saveThreadWasMain: Bool? {
        lock.withLock { recordedSaveThreadWasMain }
    }

    func load() -> HomeViewModel.Content? {
        lock.withLock { content }
    }

    func save(_ content: HomeViewModel.Content) {
        lock.withLock {
            self.content = content
            recordedSaveThreadWasMain = Thread.isMainThread
        }
    }

    func clear() {
        lock.withLock { content = nil }
    }

    func loadHero(for key: HeroConfigurationKey) -> [MediaItem]? { nil }
    func saveHero(_ items: [MediaItem], for key: HeroConfigurationKey) {}
    func clearHero() {}
    func clearRows() { clear() }
}

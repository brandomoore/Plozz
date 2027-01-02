import CoreModels
import CoreNetworking
@testable import FeatureHomeCore
import Observation
import ProviderJellyfin
import XCTest

@MainActor
final class HomeRowBrowseTests: XCTestCase {
    func testOpeningPreviewSurvivesOnlyRecoverableBrowseFailures() async {
        for failure in [AppError.serverUnreachable, .accessRestricted, .notFound] {
            let preview = items(2)
            let browser = HomeRowBrowseModel(title: "Shelf", snapshot: preview, loaders: [{ _, _ in throw failure }])
            XCTAssertEqual(browser.items, preview)
            await browser.load()
            XCTAssertEqual(browser.error, failure)
            XCTAssertEqual(browser.items, failure == .serverUnreachable ? preview : [])
            let pager = HomeContentPager(sources: [.init(home: .watchlist)]) { _, _, _ in throw failure }
            let custom = HomeRowBrowseModel(title: "Custom", snapshot: preview, contentPager: pager)
            await custom.load()
            XCTAssertEqual(custom.error, failure)
            XCTAssertEqual(custom.items, failure == .serverUnreachable ? preview : [])
        }
    }

    func testTagBrowserCollectsSparseMatchesAcrossServersWithoutLeakingHiddenOrDuplicateTitles() async throws {
        let tag = "First contact"
        var seed = MediaItem(id: "seed", title: "Origin", kind: .movie, tags: [tag], providerIDs: ["Tmdb": "1"])
        seed.sourceAccountID = "a"
        var otherCopy = seed
        otherCopy.id = "copy"
        otherCopy.sourceAccountID = nil
        let shared = MediaItem(id: "shared", title: "Shared", kind: .movie, tags: [tag], providerIDs: ["Tmdb": "2"])
        let sparse = items(2_500).map { original in
            var item = original
            item.tags = Int(item.id)!.isMultiple(of: 19) ? [" FIRST CONTACT "] : ["First contact sequel"]
            return item
        }
        let last = MediaItem(id: "last", title: "Last", kind: .movie, tags: [tag])
        let hidden = MediaItem(id: "hidden", title: "Hidden", kind: .movie, tags: [tag])
        let accounts = [("a", [seed, shared] + sparse), ("b", [otherCopy, shared, last]), ("c", [hidden])].map { id, items in
            let provider = BrowseFactoryProvider(items)
            return ResolvedAccount(account: Account(id: id, from: provider.session), provider: provider)
        }
        @MainActor final class Viewer { var current = true }
        let viewer = Viewer()
        let browser = HomeRowBrowseModel.tagged(tag, excluding: seed, accounts: accounts,
                                                disabledKeys: ["c:movies"], isCurrent: { viewer.current })
        await browser.load()
        XCTAssertNil(browser.error)
        XCTAssertEqual(browser.items.count, 13)
        XCTAssertTrue(browser.hasMore)
        XCTAssertTrue(browser.items.contains { $0.id == "last" && $0.sourceAccountID == "b" })
        browser.query.sort = .init(field: .name, direction: .ascending)
        await browser.load()
        XCTAssertNil(browser.error)
        XCTAssertFalse(browser.hasMore)
        let expected = Set(stride(from: 0, to: 2_500, by: 19).map(String.init) + ["shared", "last"])
        XCTAssertEqual(Set(browser.items.map(\.id)), expected)
        XCTAssertEqual(browser.items.count, expected.count)
        XCTAssertTrue(browser.items.allSatisfy { $0.libraryID == "movies" })
        viewer.current = false
        XCTAssertTrue(browser.items.isEmpty)
    }

    func testTagBrowserExcludesIndexedCopiesButKeepsConflictsAndShows() async {
        var origin = MediaItem(id: "original", title: "Origin", kind: .movie, tags: ["Night"],
                               providerIDs: ["Tmdb": "101"]).taggingSource("one")
        origin.sources = [.init(accountID: "two", itemID: "alternate")]
        let provider = BrowseFactoryProvider([
            MediaItem(id: "alternate", title: "Origin", kind: .movie, tags: ["Night"]),
            MediaItem(id: "indexed", title: "Origin", kind: .movie, tags: ["Night"]),
            MediaItem(id: "remake", title: "Origin", kind: .movie, tags: ["Night"], providerIDs: ["Tmdb": "202"]),
            MediaItem(id: "show", title: "Origin", kind: .series, tags: ["Night"], providerIDs: ["Tmdb": "101"])
        ])
        let account = ResolvedAccount(account: Account(id: "two", from: provider.session), provider: provider)
        let browser = HomeRowBrowseModel.tagged("Night", excluding: origin, accounts: [account], disabledKeys: [],
            identitySources: { item in
                guard item.id == "original" else { return [] }
                return ["indexed", "remake"].map { MediaSourceRef(accountID: "two", itemID: $0, kind: .movie) }
            }, isCurrent: { true })
        await browser.load()
        XCTAssertEqual(browser.items.map(\.id), ["remake", "show"])
        browser.query.media = .shows
        await browser.load()
        XCTAssertEqual(browser.items.map(\.id), ["show"])
    }

    func testTagBrowserContinuesPastEmptyInventoryWindows() async {
        let origin = MediaItem(id: "original", title: "Origin", kind: .movie, tags: ["Night"])
        var inventory = items(1_100)
        inventory[850].tags = ["Night"]
        inventory[1_050].tags = ["Night"]
        let provider = BrowseFactoryProvider(inventory)
        let account = ResolvedAccount(account: Account(id: "one", from: provider.session), provider: provider)
        let browser = HomeRowBrowseModel.tagged("Night", excluding: origin, accounts: [account], disabledKeys: [], isCurrent: { true })
        await browser.load()
        XCTAssertTrue(browser.hasMore)
        XCTAssertEqual(browser.items.map(\.id), ["850"])
        let offsets = await provider.inventoryOffsets
        XCTAssertEqual(offsets, [0, 200, 400, 600, 800])
        await browser.load()
        XCTAssertEqual(browser.items.map(\.id), ["850", "1050"])
        XCTAssertFalse(browser.hasMore)
    }

    func testTagBrowserRejectsAnInFlightPageAfterViewerChangeOrCancellation() async {
        @MainActor final class Viewer { var current = true }
        for cancel in [true, false] {
            let gate = PageGate()
            let viewer = Viewer()
            let provider = BrowseFactoryProvider([], inventoryGate: gate)
            let account = ResolvedAccount(account: Account(id: "one", from: provider.session), provider: provider)
            let browser = HomeRowBrowseModel.tagged("Night", excluding: MediaItem(id: "o", title: "Origin", kind: .movie),
                                                    accounts: [account], disabledKeys: [], isCurrent: { viewer.current })
            let work = Task { await browser.load() }
            await gate.waitUntilStarted()
            if cancel { work.cancel() } else { viewer.current = false }
            await gate.finish(.init(items: [MediaItem(id: "late", title: "Late", kind: .movie, tags: ["Night"])], nextOffset: nil))
            await work.value
            XCTAssertTrue(browser.items.isEmpty)
            XCTAssertFalse(browser.isLoading)
            if !cancel { XCTAssertEqual(browser.error, .notFound) }
        }
    }

    func testOnlyTheCurrentTitleTaggedIsAnEmptyResult() async {
        let seed = MediaItem(id: "only", title: "Only", kind: .movie, tags: ["Rare"]).taggingSource("a")
        let provider = BrowseFactoryProvider([seed])
        let account = ResolvedAccount(account: Account(id: "a", from: provider.session), provider: provider)
        let browser = HomeRowBrowseModel.tagged("Rare", excluding: seed, accounts: [account],
                                                disabledKeys: [], isCurrent: { true })
        await browser.load()
        XCTAssertNil(browser.error)
        XCTAssertFalse(browser.hasMore)
        XCTAssertTrue(browser.items.isEmpty)
    }

    func testTagDiscoveryFailureDoesNotStrandLaterPagesOnReachableServers() async {
        let media = items(235).map { MediaItem(id: $0.id, title: $0.title, kind: .movie, tags: ["Night"]) }
        let first = BrowseFactoryProvider(media)
        let second = BrowseFactoryProvider([])
        await second.setDiscoveryFailure(true)
        let browser = HomeRowBrowseModel.tagged("Night", excluding: media[0].taggingSource("one"), accounts: [
            .init(account: Account(id: "one", from: first.session), provider: first),
            .init(account: Account(id: "two", from: second.session), provider: second)
        ], disabledKeys: [], isCurrent: { true })
        for _ in 0..<10 where browser.hasMore && browser.error == nil { await browser.load() }
        XCTAssertEqual(browser.items.count, 234)
        XCTAssertEqual(browser.error, .serverUnreachable)
        await browser.load()
        XCTAssertEqual(browser.items.count, 234)
        XCTAssertEqual(browser.error, .serverUnreachable)
        let offsets = await first.inventoryOffsets
        XCTAssertEqual(offsets, [0, 200])
    }

    func testTagDiscoveryRetriesFailedServerAndKeepsUnrelatedSameIDAcrossServers() async {
        let origin = MediaItem(id: "7", title: "Origin", kind: .movie, tags: ["Night"]).taggingSource("one")
        let first = BrowseFactoryProvider([origin, MediaItem(id: "8", title: "Other", kind: .movie, tags: ["Night"])])
        let second = BrowseFactoryProvider([
            MediaItem(id: "7", title: "Unrelated", kind: .movie, tags: ["Night"]),
            MediaItem(id: "9", title: "Wrong library", kind: .movie, tags: ["Night"]).taggingLibrary("hidden")
        ])
        await second.setDiscoveryFailure(true)
        var otherAccount = Account(id: "two", from: second.session)
        otherAccount.server.id = "other-server"
        let browser = HomeRowBrowseModel.tagged("Night", excluding: origin, accounts: [
            .init(account: Account(id: "one", from: first.session), provider: first),
            .init(account: otherAccount, provider: second)
        ], disabledKeys: [], isCurrent: { true })
        await browser.load()
        XCTAssertEqual(browser.items.map(\.id), ["8"])
        XCTAssertEqual(browser.error, .serverUnreachable)
        await browser.load()
        XCTAssertEqual(browser.items.map(\.id), ["8"])
        await second.setDiscoveryFailure(false)
        await browser.load()
        XCTAssertNil(browser.error)
        XCTAssertEqual(browser.items.map(\.stablePresentationID), ["account:one:8", "account:two:7"])
    }

    func testDenseTagResultsAdvanceThroughBufferedInventoryWithoutOverlappingReads() async {
        let media = items(411).map { value in
            var item = value
            item.tags = ["Night"]
            return item
        }
        let provider = BrowseFactoryProvider(media)
        let account = ResolvedAccount(account: Account(id: "one", from: provider.session), provider: provider)
        let browser = HomeRowBrowseModel.tagged("Night", excluding: media[0].taggingSource("one"), accounts: [account],
                                                disabledKeys: [], isCurrent: { true })
        for _ in 0..<10 where browser.hasMore { await browser.load() }
        XCTAssertFalse(browser.hasMore)
        XCTAssertEqual(browser.items.map(\.id), media.dropFirst().map(\.id))
        let offsets = await provider.inventoryOffsets
        XCTAssertEqual(offsets, [0, 200, 400])
    }

    func testTaggedBrowserKeepsTrackerFiltersCurrentWithoutDismissingTheRoute() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let movie = MediaItem(id: "tracked", title: "Movie", kind: .movie, tags: ["Night"])
        let provider = BrowseFactoryProvider([movie], trackerWatchHistory: history)
        let account = ResolvedAccount(account: Account(id: "one", from: provider.session), provider: provider)
        let browser = HomeRowBrowseModel.tagged("Night", excluding: .init(id: "other", title: "Other", kind: .movie),
                                                accounts: [account], disabledKeys: [], isCurrent: { true })
        browser.query.filters.filter = .unwatched
        await browser.load()
        await browser.applyMutation(.init(itemIDs: ["tracked"], played: true, favorite: true))
        XCTAssertEqual(browser.items.map(\.id), ["tracked"])
        XCTAssertEqual(browser.items.first?.isFavorite, true)
        history.replace(snapshots: [try TrackerHistorySnapshot(trackerID: "trakt", connectionID: "viewer",
            observations: [.init(recordID: "resume", kind: .movie, identities: [.external(source: "tmdb", value: "12")],
                                 fact: .pausedPercentage(percent: 50, updatedAt: nil))], expectedCount: 1)])
        XCTAssertTrue(browser.items.isEmpty)
        XCTAssertTrue(browser.routeIsCurrent)
        let refreshed = try XCTUnwrap(browser.refreshedForHistoryChange())
        XCTAssertEqual(refreshed.query, browser.query)
        await refreshed.load()
        XCTAssertEqual(refreshed.items.map(\.id), ["tracked"])
        history.setEnabled(false)
        XCTAssertFalse(browser.routeIsCurrent)
        XCTAssertNil(refreshed.refreshedForHistoryChange())
    }

    func testContinueWatchingReservesItsSlotAcrossLateSnapshotAndLibraryMatch() async throws {
        for matches in [true, false] {
            let history = TrackerWatchHistory(enabled: true)
            history.preparingSnapshot = true
            let gate = PageGate()
            let movie = MediaItem(id: "film", title: "Film", kind: .movie, runtime: 1000,
                                  providerIDs: ["Tmdb": matches ? "12" : "13"])
            let provider = BrowseFactoryProvider([movie], trackerWatchHistory: history)
            let account = ResolvedAccount(account: Account(id: "one", from: provider.session), provider: provider)
            let home = HomeViewModel(accounts: [account], layoutStore: InMemoryHomeLayoutStore(), prepareVisibility: {
                if !history.observations.isEmpty { _ = await gate.wait() }
            })
            defer { home.invalidate() }
            await home.load()
            XCTAssertTrue(home.hasCompletedLiveLoad)
            XCTAssertTrue(home.loadingRows.contains(.continueWatching))
            XCTAssertFalse(home.hasLiveContinueWatching)
            let snapshot = try TrackerHistorySnapshot(trackerID: "trakt", connectionID: "viewer",
                observations: [.init(recordID: "resume/1", kind: .movie, identities: [.external(source: "tmdb", value: "12")],
                                     fact: .pausedProgress(30, at: Date()))], expectedCount: 1)
            history.install(.init([snapshot]))
            history.preparingSnapshot = false
            XCTAssertTrue(home.loadingRows.contains(.continueWatching))
            await gate.waitUntilStarted()
            let rows = HomeRow.rows(for: try XCTUnwrap(home.state.value), isLibraryVisible: { _ in true },
                                    loadingRows: home.loadingRows)
            XCTAssertGreaterThan(rows.first { $0.kind == .continueWatching }?.loadingPlaceholderCount ?? 0, 0)
            await gate.finish(.init(items: [], nextOffset: nil))
            let deadline = ContinuousClock.now + .seconds(3)
            while home.isRefreshing && ContinuousClock.now < deadline { await Task.yield() }
            XCTAssertFalse(home.loadingRows.contains(.continueWatching))
            XCTAssertEqual(home.state.value?.continueWatching.map(\.id), matches ? ["film"] : [])
        }
    }

    func testLeadingTrackerCardsOpenHeroBeforeSlowTailAndRetireOnDenialOrCancellation() async throws {
        for outcome in ["complete", "denied", "cancelled", "peer", "throttledPeer"] {
            let history = TrackerWatchHistory(enabled: true)
            let watches = try (1...18).map { id in
                try TrackerHistoryObservation(recordID: "watch\(id)", kind: .episode,
                    identities: [.external(source: "series-tvdb:s1e1", value: "\(id)")],
                    season: 1, episode: 1, fact: .watched(at: Date(timeIntervalSince1970: Double(id == 3 ? 2 : id))))
            }
            history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer",
                                                  observations: watches, expectedCount: watches.count)])
            let session = UserSession(
                server: .init(id: "server", name: "Server", baseURL: URL(string: "https://media.test")!, provider: .jellyfin),
                userID: "viewer", userName: "Viewer", deviceID: "device", accessToken: "test-token"
            )
            let (gate, release) = AsyncStream<Void>.makeStream()
            let tail = Task { for await _ in gate {} }
            let http = TrackerPreviewHTTP(tail: tail, deniesAccess: outcome == "denied")
            let provider = JellyfinProvider(session: session, accountID: "account", trackerWatchHistory: history, http: http)
            let account = ResolvedAccount(account: .init(id: "account", from: session), provider: provider)
            var accounts = [account]
            if outcome == "peer" || outcome == "throttledPeer" {
                let peer = JellyfinProvider(session: session, accountID: "peer", trackerWatchHistory: history,
                                            http: TrackerPreviewHTTP(tail: tail, deniesAccess: false, range: 2...18,
                                                                     throttled: outcome == "throttledPeer"))
                accounts.append(.init(account: .init(id: "peer", from: session), provider: peer))
            }
            let home = HomeViewModel(accounts: accounts, layoutStore: InMemoryHomeLayoutStore())
            defer { home.invalidate() }
            let preview = expectation(description: "Leading items available while oldest episode is blocked")
            withObservationTracking { _ = home.isShowingTrackerPreview } onChange: { preview.fulfill() }
            let load = Task { await home.load() }
            await fulfillment(of: [preview], timeout: 3)
            let leading = home.state.value?.continueWatching.map(\.id) ?? []
            // Tied shows straddling the window boundary must arrive together.
            XCTAssertEqual(leading, (4...18).reversed().map { "next\($0)" })
            if outcome == "peer" {
                XCTAssertEqual(Set(home.state.value?.continueWatching.first?.allSourceAccountIDs ?? []), ["account", "peer"])
            }
            XCTAssertTrue(home.hasLiveContinueWatching)
            XCTAssertFalse(home.pendingHeroFeeds.contains(.continueWatching))
            XCTAssertFalse(home.loadingRows.contains(.continueWatching))
            XCTAssertTrue(home.isRefreshingContinueWatching)
            if outcome == "cancelled" { home.cancelPendingLoad() }
            release.finish()
            await load.value
            XCTAssertFalse(home.isShowingTrackerPreview)
            XCTAssertEqual(home.state.value?.continueWatching.map(\.id) ?? [],
                           outcome == "denied" || outcome == "cancelled" ? [] : leading + ["next2", "next3", "next1"])
            if outcome == "denied" { XCTAssertEqual(home.rowFailures[.continueWatching], .unauthorized) }
            if outcome == "throttledPeer" {
                XCTAssertEqual(home.rowFailures[.continueWatching], .rateLimited(retryAfter: 60))
                XCTAssertEqual(home.state.value?.continueWatching.first?.allSourceAccountIDs, ["account"])
            }
        }
    }

    func testTrackerPauseMovesWithoutWaitingForReloadOrClearingUpcoming() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let movies = ["12", "13"].map {
            MediaItem(id: $0, title: $0, kind: .movie, runtime: 1000, providerIDs: ["Tmdb": $0])
        }
        func install(_ updated: Bool) throws {
            let records = try movies.map { item in
                let moved = updated && item.id == "12"
                return try TrackerHistoryObservation(recordID: "resume/\(item.id)", kind: .movie,
                    identities: [.external(source: "tmdb", value: item.id)],
                    fact: .pausedProgress(moved ? 70 : 30, at: Date(timeIntervalSince1970: moved ? 14 : item.id == "12" ? 12 : 13)))
            }
            history.install(.init(reads: [.partialTrakt(connectionID: "viewer", observations: records)]))
        }
        try install(false)
        let provider = BrowseFactoryProvider(movies, trackerWatchHistory: history)
        let account = ResolvedAccount(account: Account(id: "one", from: provider.session), provider: provider)
        var allowed = true
        let home = HomeViewModel(accounts: [account], layoutStore: InMemoryHomeLayoutStore(), isLoadingAllowed: { allowed })
        defer { home.invalidate() }
        await home.load()
        XCTAssertEqual(home.state.value?.continueWatching.map(\.id), ["13", "12"])
        let release = UpcomingRelease(id: "release", titleKey: "12", item: movies[0], date: .distantFuture,
                                      datePrecision: .dateOnly, kind: .digital, interests: [.watching])
        await home.upcoming.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) {
            .init(releases: [release])
        }
        allowed = false
        let revision = home.upcoming.refreshRevision
        let viewer = try XCTUnwrap(history.viewerScope)
        try install(true)
        let deadline = ContinuousClock.now + .seconds(2)
        while home.upcoming.refreshRevision == revision && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(home.state.value?.continueWatching.map(\.id), ["12", "13"])
        XCTAssertEqual(home.state.value?.continueWatching.map(\.resumePosition), [700, 300])
        XCTAssertEqual(home.upcoming.releases.map(\.id), ["release"])
        XCTAssertEqual(history.viewerScope, viewer)
        XCTAssertNil(home.upcoming.confirmedReleases)
        await home.upcoming.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { .init() }
        XCTAssertEqual(home.upcoming.confirmedReleases, [])
        history.install(.init([]), replacingAuthority: true)
        XCTAssertNotEqual(history.viewerScope, viewer)
        XCTAssertNil(home.state.value)
    }

    func testColdUpcomingWithdrawsPreviewWhenHistoryFailsWithoutAnIndexChange() async {
        let history = TrackerWatchHistory(enabled: true)
        history.preparingSnapshot = true
        history.upcomingPreview = .init()
        let home = HomeViewModel(accounts: [], trackerWatchHistory: history, layoutStore: InMemoryHomeLayoutStore())
        defer { home.invalidate() }
        let model = home.upcoming
        let card = UpcomingRelease(id: "preview", titleKey: "preview",
                                   item: MediaItem(id: "preview", title: "Preview", kind: .movie),
                                   date: .distantFuture, datePrecision: .dateOnly, kind: .digital, interests: [.watching])
        await model.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { progress in
            await progress([card])
            return .init()
        }
        XCTAssertEqual(model.visibleReleases, [card])
        let revision = model.refreshRevision
        history.refreshFailed = true
        history.upcomingPreview = nil
        history.preparingSnapshot = false
        let deadline = ContinuousClock.now + .seconds(2)
        while model.refreshRevision == revision && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertTrue(model.visibleReleases.isEmpty)
        await model.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { .init(failedSourceCount: 1) }
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.homeRowFallback, .failed)
    }

    func testRecentTraktCardCannotConfirmHomeOrSeedUpcomingUntilHistorySettles() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let pause = try TrackerHistoryObservation(recordID: "resume/1", kind: .movie,
            identities: [.external(source: "tmdb", value: "12")], fact: .pausedProgress(30, at: .now))
        let index = TrackerWatchHistory.Index(reads: [.partialTrakt(connectionID: "viewer", observations: [pause])])
        history.preparingSnapshot = true
        history.install(index, recentPreviewAfter: .distantPast)
        let movie = MediaItem(id: "film", title: "Film", kind: .movie, runtime: 1000, providerIDs: ["Tmdb": "12"])
        let provider = BrowseFactoryProvider([movie], trackerWatchHistory: history)
        let account = ResolvedAccount(account: Account(id: "one", from: provider.session), provider: provider)
        let home = HomeViewModel(accounts: [account], layoutStore: InMemoryHomeLayoutStore())
        defer { home.invalidate() }
        await home.load()
        XCTAssertEqual(home.state.value?.continueWatching.first?.resumePosition, 300)
        XCTAssertNil(home.confirmedContinueWatchingForExport)
        let release = UpcomingRelease(id: "release", titleKey: "12", item: movie, date: .distantFuture,
                                      datePrecision: .dateOnly, kind: .digital, interests: [.watching])
        await home.upcoming.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { progress in
            await progress([release])
            return .init(releases: [release])
        }
        XCTAssertTrue(home.upcoming.releases.isEmpty)
        XCTAssertEqual(home.upcoming.homeRowFallback, .loading)
        XCTAssertNil(home.upcoming.confirmedReleases)
        let revision = home.upcoming.refreshRevision
        history.install(index)
        history.preparingSnapshot = false
        let deadline = ContinuousClock.now + .seconds(3)
        while (home.upcoming.refreshRevision == revision || home.isRefreshing) && ContinuousClock.now < deadline {
            await Task.yield()
        }
        XCTAssertEqual(home.confirmedContinueWatchingForExport?.first?.id, "film")
        await home.upcoming.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) { .init() }
        XCTAssertEqual(home.confirmedUpcomingForExport(visibility: .default), [])
    }

    func testProvisionalMatchAtUnresolvedBoundaryKeepsLoadingUntilFullHistory() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let boundary = Date(timeIntervalSince1970: 100)
        let pause = try TrackerHistoryObservation(recordID: "resume/1", kind: .movie,
            identities: [.external(source: "tmdb", value: "12")], fact: .pausedProgress(30, at: boundary))
        history.preparingSnapshot = true
        history.install(.init(reads: [.partialTrakt(connectionID: "viewer", observations: [pause])]),
                        recentPreviewAfter: boundary)
        let movie = MediaItem(id: "film", title: "Film", kind: .movie, runtime: 1000, providerIDs: ["Tmdb": "12"])
        let provider = BrowseFactoryProvider([movie], trackerWatchHistory: history)
        let account = ResolvedAccount(account: Account(id: "one", from: provider.session), provider: provider)
        let home = HomeViewModel(accounts: [account], layoutStore: InMemoryHomeLayoutStore())
        defer { home.invalidate() }
        await home.load()
        XCTAssertTrue(home.state.value?.continueWatching.isEmpty == true)
        XCTAssertTrue(home.loadingRows.contains(.continueWatching))
        XCTAssertFalse(home.hasLiveContinueWatching)
    }

    func testRetainedUpcomingIsVisibleButNotExportedAfterFailedTrackerRefresh() async throws {
        let home = HomeViewModel(accounts: [], layoutStore: InMemoryHomeLayoutStore())
        defer { home.invalidate() }
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, sourceAccountID: "source")
        let release = UpcomingRelease(id: "release", titleKey: "movie", item: item, date: Date().addingTimeInterval(86_400),
                                      datePrecision: .dateOnly, kind: .digital, interests: [.watching])
        await home.upcoming.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) {
            .init(releases: [release])
        }
        XCTAssertEqual(home.confirmedUpcomingForExport(visibility: .default)?.map(\.id), ["release"])
        home.upcoming.historyDidChange(sameViewer: true)
        await home.upcoming.refresh(scope: "viewer", namespace: nil, isCurrent: { true }) {
            .init(failedSourceCount: 1, failedAccountIDs: ["source"])
        }
        XCTAssertEqual(home.upcoming.releases.map(\.id), ["release"])
        XCTAssertEqual(home.confirmedUpcomingForExport(visibility: .default), [])
    }

    func testTrackerDismissalRetainsOtherHomeCardsUntilReloadAndClearsOnDisconnect() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let key = UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey: key) }
        history.configureDismissal(key: key) { _ in }
        let movies = ["12", "13"].map {
            MediaItem(id: $0, title: $0, kind: .movie, runtime: 1000, providerIDs: ["Tmdb": $0])
        }
        let records = try movies.map {
            try TrackerHistoryObservation(recordID: "resume/\($0.id)", kind: .movie,
                identities: [.external(source: "tmdb", value: $0.id)], fact: .pausedProgress(30, at: Date()))
        }
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer",
                                              observations: records, expectedCount: 2)])
        let provider = BrowseFactoryProvider(movies, trackerWatchHistory: history)
        let account = ResolvedAccount(account: Account(id: "one", from: provider.session), provider: provider)
        var allowed = true
        let home = HomeViewModel(accounts: [account], layoutStore: InMemoryHomeLayoutStore(), isLoadingAllowed: { allowed })
        defer { home.invalidate() }
        await home.load()
        let initial = try XCTUnwrap(home.state.value)
        XCTAssertEqual(initial.continueWatching.count, 2)
        allowed = false
        try await history.dismiss(try XCTUnwrap(initial.continueWatching.first { $0.id == "12" }))
        XCTAssertEqual(home.state.value?.continueWatching.map(\.id), ["13"])
        await Task.yield()
        XCTAssertEqual(home.state.value?.latest, initial.latest)
        allowed = true
        await home.load(showLoadingState: false)
        XCTAssertEqual(home.state.value?.continueWatching.map(\.id), ["13"])
        history.configureDismissal(key: nil) { _ in XCTFail() }
        XCTAssertNil(home.state.value)
    }

    func testTrackerHistoryBrowserRejectsServerPreviewAndServerWatchMutations() async throws {
        let history = TrackerWatchHistory(enabled: true)
        history.replace(snapshots: [try TrackerHistorySnapshot(trackerID: "trakt", connectionID: "viewer",
            observations: [.init(recordID: "resume", kind: .movie, identities: [.external(source: "tmdb", value: "12")],
                                 fact: .pausedPercentage(percent: 25, updatedAt: nil))], expectedCount: 1)])
        let movie = MediaItem(id: "tracked", title: "Movie", kind: .movie, runtime: 1_000, providerIDs: ["Tmdb": "12"])
        let old = MediaItem(id: "server-only", title: "Old preview", kind: .movie, resumePosition: 300)
        let provider = BrowseFactoryProvider([movie, old], trackerWatchHistory: history)
        let account = ResolvedAccount(account: Account(id: "account", from: provider.session), provider: provider)
        let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.continueWatching) })
        let browser = HomeRowBrowseFactory.make(
            .init(choice: choice, source: .home(.init(kind: .continueWatching, items: [old]))),
            accounts: [account], visibility: .default, snapshotProvider: { [old] }, isCurrent: { true }
        )
        XCTAssertTrue(browser.items.isEmpty)
        await browser.load()
        await browser.applyMutation(.init(itemIDs: ["tracked"], played: true, favorite: true, resumePosition: 0))
        XCTAssertEqual(browser.items.map(\.id), ["tracked"])
        XCTAssertEqual(browser.items.first?.resumePosition, 250)
        XCTAssertEqual(browser.items.first?.isFavorite, true)
        let home = HomeViewModel(accounts: [account], layoutStore: InMemoryHomeLayoutStore())
        defer { home.invalidate() }
        await home.load()
        var updatedMovie = movie.taggingSource("account")
        updatedMovie.title = "Updated"
        let mutation = MediaItemMutation(itemIDs: ["tracked"], scopedItemIDs: ["account:tracked"], refreshedMetadata: updatedMovie)
        home.applyWatchedState(mutation)
        await browser.applyMutation(mutation)
        XCTAssertEqual(home.state.value?.continueWatching.first?.title, "Updated")
        XCTAssertEqual(browser.items.first?.title, "Updated")
        XCTAssertEqual(browser.items.first?.resumePosition, 250)
        history.replace(snapshots: [try TrackerHistorySnapshot(trackerID: "trakt", connectionID: "viewer",
            observations: [.init(recordID: "resume", kind: .movie, identities: [.external(source: "tmdb", value: "12")],
                                 fact: .pausedPercentage(percent: 50, updatedAt: nil))], expectedCount: 1)])
        XCTAssertTrue(browser.items.isEmpty)
        let refreshed = try XCTUnwrap(browser.refreshedForHistoryChange())
        await refreshed.load()
        XCTAssertEqual(refreshed.items.map(\.id), ["tracked"])
        XCTAssertEqual(refreshed.items.first?.resumePosition, 500)
        history.setEnabled(false)
        XCTAssertTrue(refreshed.items.isEmpty)
        XCTAssertNil(refreshed.refreshedForHistoryChange())
    }

    func testPendingDismissalFiltersOnlyObservedHistoryForItsSource() {
        let next = MediaItem(id: "episode", title: "Next episode", kind: .episode)
        let now = Date()
        let target = WatchMutationTarget(accountID: "a", itemID: "episode")
        let removal = WatchMutation(capturedAt: now, canonicalMediaID: "episode", clearResume: true, targets: [target])
        let pending = HomeViewModel.PendingHistory([removal])
        XCTAssertTrue(pending.dismisses(next.taggingSource("a")))
        XCTAssertFalse(pending.dismisses(next.taggingSource("b")))
        var replay = next.taggingSource("a")
        replay.lastPlayedAt = now.addingTimeInterval(10)
        XCTAssertFalse(pending.dismisses(replay))
        let resumed = WatchMutation(capturedAt: now.addingTimeInterval(20), canonicalMediaID: "episode",
                                    resumePosition: 90, targets: [target])
        XCTAssertFalse(HomeViewModel.PendingHistory([resumed, removal]).dismisses(next.taggingSource("a")))
    }

    func testHistoryDismissalSurvivesReloadUntilMeaningfulPlayback() async {
        let next = MediaItem(id: "episode", title: "Next episode", kind: .episode)
        let model = HomeRowBrowseModel(title: "History", snapshot: [next.taggingSource("a"), next.taggingSource("b")],
                                       preservesNextUpSuggestions: true)
        let targets: Set<String> = ["a:episode"]
        let dismissal = WatchMutation(capturedAt: .now, canonicalMediaID: "episode", clearResume: true,
                                      targets: [.init(accountID: "a", itemID: "episode")])
        await model.applyMutation(.init(itemIDs: ["episode"], scopedItemIDs: targets,
                                        historyDismissal: dismissal.playbackObservation, resumePosition: 0))
        await model.load()
        await model.applyMutation(.init(itemIDs: ["episode"], scopedItemIDs: targets, favorite: true))
        XCTAssertEqual(model.items.map(\.sourceAccountID), ["b"])
        await model.applyMutation(.init(itemIDs: ["episode"], scopedItemIDs: targets, resumePosition: 120))
        XCTAssertEqual(model.items.map(\.sourceAccountID), ["a", "b"])
    }

    func testFreshHistorySnapshotRestoresPlaybackNewerThanDismissedServerPosition() async {
        let actionDate = Date(timeIntervalSince1970: 1_000)
        let observed = actionDate.addingTimeInterval(30)
        var snapshot = MediaItem(id: "movie", title: "Movie", kind: .movie, resumePosition: 120).taggingSource("a")
        snapshot.lastPlayedAt = observed
        let model = HomeRowBrowseModel(title: "History", snapshot: [snapshot], snapshotProvider: { [snapshot] },
                                       preservesNextUpSuggestions: true)
        let removal = WatchMutation(capturedAt: actionDate, canonicalMediaID: "movie", clearResume: true,
                                    targets: [.init(accountID: "a", itemID: "movie")],
                                    observedLastPlayedAt: ["a:movie": observed])
        let mutation = MediaItemMutation(itemIDs: ["movie"], scopedItemIDs: ["a:movie"],
                                         historyDismissal: removal.playbackObservation, resumePosition: 0)
        await model.applyMutation(.init(itemIDs: ["movie"], scopedItemIDs: ["a:movie"], resumePosition: 150))
        await model.applyMutation(.init(itemIDs: ["movie"], scopedItemIDs: ["a:movie"], favorite: true))
        await model.applyMutation(mutation)
        await model.load()
        XCTAssertTrue(model.items.isEmpty)
        snapshot.lastPlayedAt = observed.addingTimeInterval(1)
        snapshot.resumePosition = 240
        await model.load()
        XCTAssertEqual(model.items.map(\.resumePosition), [240])
        XCTAssertEqual(model.items.first?.isFavorite, true)
    }

    func testCombinedHistoryBrowserPreservesBriefServerProgressAndLocalSuccessor() async throws {
        let next = MediaItem(id: "next", title: "Next episode", kind: .episode)
        let server = ContinueWatchingPolicy.serverMember(MediaItem(id: "server", title: "Server episode", kind: .episode))
        let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.continueWatching) })
        let browser = HomeRowBrowseFactory.make(
            .init(choice: choice, source: .home(.init(kind: .continueWatching, items: [next, server]))),
            accounts: [], visibility: .default, isCurrent: { true }
        )
        await browser.applyMutation(.init(itemIDs: ["next", "server"], resumePosition: 2))
        XCTAssertEqual(browser.items.map(\.resumePosition), [nil, 2])
        await browser.applyMutation(.init(itemIDs: ["next"], resumePosition: 60))
        XCTAssertEqual(browser.items.map(\.resumePosition), [60, 2])
    }

    func testContinueWatchingBrowserCuratesWithoutChangingProviderOffsets() async throws {
        var all = (0..<125).map {
            MediaItem(id: "\($0)", title: "Video", kind: .movie, runtime: 600, resumePosition: 2)
        }

        all[60].resumePosition = 30
        all[61].resumePosition = 120
        all[61].isTrailer = true
        all[124].resumePosition = 45
        let provider = BrowseFactoryProvider(all)
        let account = ResolvedAccount(account: Account(id: "account", from: provider.session), provider: provider)
        let server = HomeServerRowDefinition(
            accountID: "account", serverName: "Server", providerKind: .plex,
            section: .init(id: "resume", kind: .continueWatching)
        )
        let row = HomePresentationRow(
            choice: .init(serverRow: server), source: .library(HomeServerRow(definition: server).row)
        )
        let visibility = HomeLibraryVisibility(rowCustomization: .init(
            defaults: .custom, order: [row.id], shown: [row.id], serverRows: [server]
        ))
        let browser = HomeRowBrowseFactory.make(row, accounts: [account], visibility: visibility, isCurrent: { true })
        await browser.load()
        XCTAssertTrue(browser.items.isEmpty)
        XCTAssertTrue(browser.hasMore)
        await browser.load()
        XCTAssertEqual(browser.items.map(\.id), ["60"])
        await browser.load()
        XCTAssertEqual(browser.items.map(\.id), ["60", "124"])
        XCTAssertFalse(browser.hasMore)
        XCTAssertNil(browser.error)
        let offsets = await provider.offsets
        XCTAssertEqual(offsets, [0, 60, 120])
        await browser.applyMutation(.init(itemIDs: ["60"], resumePosition: 2))
        XCTAssertEqual(browser.items.map(\.id), ["124"])
        await browser.applyMutation(.init(itemIDs: ["60"], resumePosition: 30))
        XCTAssertEqual(browser.items.map(\.id), ["60", "124"])
    }

    func testBrowserRetainsResolvedCollectionCoverShapeForBothProviders() async throws {
        for providerKind in [ProviderKind.plex, .jellyfin] {
            let definition = HomeServerRowDefinition(
                accountID: "account", serverName: "Server", providerKind: providerKind,
                section: .init(id: "collections", kind: .recommendations, title: "Collections")
            )
            let covers = (0..<3).map {
                MediaItem(
                    id: "collection-\($0)", title: "Collection \($0)", kind: .collection,
                    primaryImageAspectRatio: 16.0 / 9
                )
            }
            let content = HomeViewModel.Content(serverRows: [.init(definition: definition, items: covers)])
            let visibility = HomeLibraryVisibility(rowCustomization: .init(
                defaults: .custom, order: [definition.id], shown: [definition.id], serverRows: [definition]
            ))
            for layout in CollectionCoverLayout.allCases {
                var presentation = LibraryPresentationSettings.default
                presentation.collectionCoverLayouts[
                    LibraryPresentationSettings.collectionCoverAddress(for: definition.id)
                ] = layout
                let row = try XCTUnwrap(HomePresentationRow.resolve(
                    rows: [], content: content, visibility: visibility, presentation: presentation
                ).first)
                let browser = HomeRowBrowseFactory.make(
                    row, accounts: [], visibility: visibility, isCurrent: { true }
                )
                let expected: LibrarySection.Style = layout == .poster ? .poster : .landscape
                XCTAssertEqual(browser.style, expected)
                browser.query.sort = .init(field: .name, direction: .descending)
                browser.query.media = .movies
                await browser.load()
                XCTAssertEqual(browser.style, expected, "Query changes and failed loads must retain the row shape.")
            }
        }
    }

    func testCollectionMembersUsePostersRegardlessOfHomeRowLayout() throws {
        for style in CollectionSection.CardStyle.allCases {
            let definition = CollectionSection(
                source: .init(accountID: "account", collectionID: "collection", title: "Collection"),
                cardStyle: style
            )
            let visibility = HomeLibraryVisibility(rowCustomization: .init(
                defaults: .custom, order: [definition.rowID], shown: [definition.rowID]
            ), collectionSections: [definition])
            let row = try XCTUnwrap(HomePresentationRow.resolve(
                rows: [], content: .init(collectionRows: [.init(definition: definition, items: items(2))]),
                visibility: visibility
            ).first)
            let browser = HomeRowBrowseFactory.make(
                row, accounts: [], visibility: visibility, isCurrent: { true }
            )
            XCTAssertEqual(browser.style, .poster, "The custom row layout does not change its members' grid.")
        }
    }

    func testGlobalBrowsersUsePostersRegardlessOfHistoryLayout() throws {
        for kind in [HomeRowKind.recentlyAdded, .continueWatching] {
            let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(
                kind == .recentlyAdded ? .recentlyAdded : .continueWatching
            ) })
            for layout in ContinueWatchingCardLayout.allCases {
                var visibility = HomeLibraryVisibility.default
                visibility.continueWatchingLayout = layout
                let browser = HomeRowBrowseFactory.make(
                    .init(choice: choice, source: .home(.init(kind: kind, items: items(2)))),
                    accounts: [], visibility: visibility, isCurrent: { true }
                )
                XCTAssertEqual(browser.style, .poster, "Continue Watching's special layout stays on its row.")
            }
        }
        XCTAssertEqual(HomeRowBrowseModel(title: "Related").style, .poster)
    }

    func testLandscapeMediaAndMixedRowsDoNotChooseLandscapeBrowserCards() async {
        let kinds: [[MediaItemKind]] = [
            [.movie], [.series], [.episode], [.collection, .movie]
        ]
        for group in kinds {
            let members = group.enumerated().map {
                MediaItem(
                    id: "\($0.offset)", title: "Title \($0.offset)", kind: $0.element,
                    primaryImageAspectRatio: 16.0 / 9
                )
            }

            let section = LibrarySection(id: "shelf", title: "Shelf", style: .landscape, items: members)
            let choice = HomeRowChoice(section: section, library: movieLibrary)
            let visibility = HomeLibraryVisibility(rowCustomization: .init(
                defaults: .custom, order: [choice.id], shown: [choice.id]
            ))
            let browser = HomeRowBrowseFactory.make(
                .init(choice: choice, source: .library(.init(section: section, isLoading: false, failure: nil))),
                accounts: [], visibility: visibility, isCurrent: { true }
            )
            await browser.load()
            XCTAssertNil(browser.error)
            XCTAssertEqual(browser.items, members)
            XCTAssertEqual(browser.style, .poster)
        }
    }

    func testPersonalVideoShelfUsesLandscapeWithoutOverridingMixedOrCustomRowLayout() {
        let video = MediaItem(id: "video", title: "DJ set", kind: .movie, isPersonalVideo: true)
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie)
        let cases: [([MediaItem], LibrarySection.Style)] = [([video], .landscape), ([movie, video], .poster), ([movie], .poster)]
        for (members, expected) in cases {
            let section = LibrarySection(id: "recentlyAdded", title: "Recently Added", items: members)
            let row = HomeLibrarySectionGroup.Row(section: section, isLoading: false, failure: nil)
            XCTAssertEqual(row.cardStyle, expected)
            let choice = HomeRowChoice(section: section, library: movieLibrary)
            let browser = HomeRowBrowseFactory.make(
                .init(choice: choice, source: .library(row)), accounts: [], visibility: .default, isCurrent: { true }
            )
            XCTAssertEqual(browser.style, expected)
            let recent = HomeRow(kind: .recentlyAdded, items: members)
            XCTAssertEqual(recent.style, expected == .landscape ? .landscape : .poster)
            XCTAssertFalse(recent.playsOnSelect(continueWatchingAction: .play))
        }
        let custom = HomeLibrarySectionGroup.Row(
            section: .init(id: "custom", title: "Custom", items: [video]),
            isLoading: false, failure: nil, collectionCardStyle: .poster
        )
        XCTAssertEqual(custom.cardStyle, .poster)
        XCTAssertFalse(custom.usesPersonalVideoLayout)
    }

    func testCollectionCoverAutoAndOverridesDoNotDependOnRailOrientation() throws {
        let samples: [([Double?], LibrarySection.Style)] = [
            ([16.0 / 9, 16.0 / 9, nil], .landscape),
            ([2.0 / 3, 2.0 / 3], .poster),
            ([nil, nil], .poster),
            ([16.0 / 9, 2.0 / 3], .poster)
        ]
        for (ratios, automaticStyle) in samples {
            let covers = ratios.enumerated().map {
                MediaItem(
                    id: "collection-\($0.offset)", title: "Collection", kind: .collection,
                    primaryImageAspectRatio: $0.element
                )
            }
            for layout in CollectionCoverLayout.allCases {
                let section = LibrarySection(
                    id: "collections", title: "Collections", style: .landscape, items: covers
                ).resolvingCollectionCovers(layout)
                let choice = HomeRowChoice(section: section, library: movieLibrary)
                let browser = HomeRowBrowseFactory.make(
                    .init(choice: choice, source: .library(.init(section: section, isLoading: false, failure: nil))),
                    accounts: [], visibility: .default, isCurrent: { true }
                )
                let expected: LibrarySection.Style = switch layout {
                case .auto: automaticStyle
                case .poster: .poster
                case .landscape: .landscape
                }
                XCTAssertEqual(browser.style, expected)
            }
        }
    }

    func testServerPreviewCarriesItsContinuationThroughAggregationAndPresentation() async throws {
        let browseID = "/hubs/items?identifier=curated&curatedHubSeed=preview"
        let provider = BrowseFactoryProvider(items(65), browseID: browseID)
        let account = ResolvedAccount(account: Account(id: "account", from: provider.session), provider: provider)
        let definition = HomeServerRowDefinition(
            accountID: "account", serverName: "Server", providerKind: .plex,
            section: .init(id: "curated", kind: .recommendations, libraryID: "movies", contentKey: "/old-seed")
        )
        let visibility = HomeLibraryVisibility(rowCustomization: .init(
            defaults: .custom, order: [definition.id], shown: [definition.id], serverRows: [definition]
        ))
        let content = await HomeAggregator().unmergedContent(from: [account], visibility: visibility)
        let shelf = try XCTUnwrap(content.serverRows.first)
        XCTAssertEqual(shelf.items.count, 20)
        XCTAssertTrue(shelf.hasMore)
        XCTAssertEqual(shelf.browseID, browseID)
        XCTAssertEqual(shelf.definition.section.contentKey, "/old-seed", "Discovery preferences must not change")
        let row = try XCTUnwrap(HomePresentationRow.resolve(
            rows: [], content: .init(serverRows: content.serverRows), visibility: visibility
        ).first)
        let browser = HomeRowBrowseFactory.make(row, accounts: [account], visibility: visibility, isCurrent: { true })
        XCTAssertEqual(browser.items, shelf.items, "The preview should be available before the first page is requested.")
        await browser.load()
        await browser.load()
        XCTAssertNil(browser.error)
        XCTAssertEqual(browser.items.count, 65)
        XCTAssertFalse(browser.hasMore)
        let requests = await provider.serverBrowseIDs
        XCTAssertEqual(requests, [browseID, browseID])
    }

    func testCombinedRecentlyAddedExcludesMusicWithoutChangingRawPageOffsets() async throws {
        let all = (0..<125).map {
            MediaItem(id: "\($0)", title: "Title \($0)", kind: .movie)
                .taggingLibrary($0 < 60 ? "music" : "movies")
        }
        for hasKnownLibraries in [true, false] {
            let provider = BrowseFactoryProvider(all)
            let account = ResolvedAccount(account: Account(id: "account", from: provider.session), provider: provider)
            let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.recentlyAdded) })
            let visibility = HomeLibraryVisibility(
                rowCustomization: .init(defaults: .custom, order: [choice.id], shown: [choice.id])
            )
            let model = HomeRowBrowseFactory.make(
                .init(choice: choice, source: .home(.init(kind: .recentlyAdded))),
                accounts: [account], visibility: visibility,
                libraries: hasKnownLibraries ? [movieLibrary] : [], isCurrent: { true }
            )
            await model.load()
            XCTAssertNil(model.error)
            XCTAssertTrue(model.items.isEmpty)
            XCTAssertTrue(model.hasMore)
            await model.load()
            XCTAssertEqual(model.items.map(\.id), (60..<120).map(String.init))
            await model.load()
            XCTAssertNil(model.error)
            XCTAssertEqual(model.items.map(\.id), (60..<125).map(String.init))
            XCTAssertFalse(model.hasMore)
            let offsets = await provider.offsets
            XCTAssertEqual(offsets, [0, 60, 120])
        }
    }

    func testRecentlyAddedWatchMutationsReprojectAllRowScopesAndRestoreHiddenCandidates() async throws {
        let all = [
            MediaItem(id: "unwatched", title: "Unwatched", kind: .movie),
            MediaItem(id: "watched", title: "Watched", kind: .movie, isPlayed: true)
        ].map { $0.taggingLibrary("movies") }
        for scope in ["combined", "library", "server", "nextUp"] {
            let provider = BrowseFactoryProvider(all)
            let account = ResolvedAccount(account: Account(id: "account", from: provider.session), provider: provider)
            let row: HomePresentationRow
            switch scope {
            case "combined":
                let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.recentlyAdded) })
                row = .init(choice: choice, source: .home(.init(kind: .recentlyAdded)))
            case "server":
                let server = HomeServerRowDefinition(
                    accountID: "account", serverName: "Server", providerKind: .plex,
                    section: .init(id: "latest", kind: .recentlyAdded, libraryID: "movies")
                )
                row = .init(choice: .init(serverRow: server), source: .library(HomeServerRow(definition: server).row))
            default:
                let section = LibrarySection(id: scope == "nextUp" ? "nextUp" : "recentlyAdded", title: "Shelf", items: [])
                row = .init(choice: .init(section: section, library: movieLibrary),
                            source: .library(.init(section: section, isLoading: false, failure: nil)))
            }
            var visibility = HomeLibraryVisibility(
                rowCustomization: .init(defaults: .custom, order: [row.id], shown: [row.id])
            )
            visibility.hideWatchedRecentlyAdded = true
            let model = HomeRowBrowseFactory.make(
                row, accounts: [account], visibility: visibility, libraries: [movieLibrary], isCurrent: { true }
            )
            await model.load()
            XCTAssertNil(model.error, scope)
            XCTAssertEqual(model.items.map(\.id), scope == "nextUp" ? ["unwatched", "watched"] : ["unwatched"], scope)
            await model.applyMutation(.init(itemIDs: ["unwatched"], scopedItemIDs: ["account:unwatched"], played: true))
            XCTAssertEqual(model.items.count, scope == "nextUp" ? 2 : 0, scope)
            await model.load()
            XCTAssertEqual(model.items.count, scope == "nextUp" ? 2 : 0, scope)
            await model.applyMutation(.init(itemIDs: ["watched"], scopedItemIDs: ["other:watched"], played: false))
            XCTAssertEqual(model.items.count, scope == "nextUp" ? 2 : 0, scope)
            await model.applyMutation(.init(itemIDs: ["watched"], scopedItemIDs: ["account:watched"], played: false))
            XCTAssertEqual(model.items.map(\.id), scope == "nextUp" ? ["unwatched", "watched"] : ["watched"], scope)
        }
    }

    func testMissingLibraryDiscoveryDoesNotBypassDisabledLibraryScope() async throws {
        let provider = BrowseFactoryProvider(
            [MediaItem(id: "unknown", title: "Unknown library", kind: .movie)], hasLibraries: false
        )
        let account = ResolvedAccount(account: Account(id: "account", from: provider.session), provider: provider)
        let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.recentlyAdded) })
        var visibility = HomeLibraryVisibility(
            rowCustomization: .init(defaults: .custom, order: [choice.id], shown: [choice.id])
        )
        visibility.setEnabled(false, for: "account:hidden")
        let model = HomeRowBrowseFactory.make(
            .init(choice: choice, source: .home(.init(kind: .recentlyAdded))),
            accounts: [account], visibility: visibility, isCurrent: { true }
        )
        await model.load()
        XCTAssertNil(model.error)
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertFalse(model.hasMore)
        let offsets = await provider.offsets
        XCTAssertTrue(offsets.isEmpty)
    }

    private var movieLibrary: AggregatedLibrary {
        .init(accountID: "account", accountName: "Viewer", serverName: "Server", providerKind: .plex,
              library: .init(id: "movies", title: "Movies", kind: .movie))
    }

    func testBrowseActionRequiresConfirmedEligibleOverflow() throws {
        let id = HomeRowID.global(.recentlyAdded)
        var visibility = HomeLibraryVisibility(
            rowCustomization: .init(defaults: .custom, order: [id], shown: [id])
        )
        func presentation(_ candidates: [MediaItem]) -> HomePresentationRow? {
            HomePresentationRow.resolve(
                rows: [.init(kind: .recentlyAdded, items: Array(candidates.prefix(20)))],
                content: .init(latest: Array(candidates.prefix(20)), recentlyAddedCandidates: candidates),
                visibility: visibility
            ).first
        }
        XCTAssertNil(presentation([]))
        for count in [1, 2, 19, 20, 21, 100] {
            let row = try XCTUnwrap(presentation(items(count)))
            XCTAssertEqual(row.canBrowse, count > 20, "Count \(count)")
            if case let .home(home) = row.source { XCTAssertEqual(home.items.count, min(20, count)) }
        }
        XCTAssertFalse(try XCTUnwrap(presentation(items(20) + [items(1)[0]])).canBrowse)
        visibility.hideWatchedRecentlyAdded = true
        XCTAssertFalse(try XCTUnwrap(presentation(items(40))).canBrowse, "Watched overflow is not additional content")
        XCTAssertTrue(try XCTUnwrap(presentation(items(42))).canBrowse)
        visibility.setEnabled(false, for: "account:hidden")
        let eligible = items(40) + items(2).map { $0.taggingSource("account").taggingLibrary("hidden") }
        XCTAssertFalse(try XCTUnwrap(presentation(eligible)).canBrowse, "Hidden-library overflow must not add an action")
    }

    func testCompleteHistoryAndEmptyRowsDoNotOfferBrowseButCachedRowsRemainInteractive() throws {
        let shared = HomeRowChoice.shared
        let history = try XCTUnwrap(shared.first { $0.id == .global(.continueWatching) })
        let row = HomePresentationRow(choice: history, source: .home(.init(kind: .continueWatching, items: items(100))))
        XCTAssertFalse(row.canBrowse)
        let choice = try XCTUnwrap(shared.first { $0.id == .global(.recentlyAdded) })
        let section = LibrarySection(id: "shelf", title: "Shelf", items: items(20), hasMore: true)
        for (loading, failure): (Bool, AppError?) in [(true, nil), (false, .serverUnreachable)] {
            let retained = HomePresentationRow(
                choice: choice, source: .library(.init(section: section, isLoading: loading, failure: failure))
            )
            XCTAssertTrue(retained.canBrowse, "Cached cards remain usable while their source refreshes or fails.")
            let empty = LibrarySection(id: "shelf", title: "Shelf", items: [], hasMore: true)
            XCTAssertFalse(HomePresentationRow(
                choice: choice, source: .library(.init(section: empty, isLoading: loading, failure: failure))
            ).canBrowse)
        }
        XCTAssertTrue(HomePresentationRow(
            choice: choice, source: .library(.init(section: section, isLoading: false, failure: nil))
        ).canBrowse)
    }

    func testDefaultOrderLoadsBeyondHomePreviewAndStopsAtExhaustion() async {
        var all = items(145).map { $0.taggingSource("first") }
        all[2] = all[4].taggingSource("second")
        let source = Pages(all)
        var stale = all[4]
        stale.title = "Old title"
        let preview = [stale, all[1], MediaItem(id: "removed", title: "Removed since Home loaded", kind: .movie)]
        let expected = [all[4], all[1]] + all.enumerated().compactMap { [1, 4].contains($0.offset) ? nil : $0.element }
        let model = HomeRowBrowseModel(title: "Shelf", style: .landscape, snapshot: preview, loaders: [{ start, limit in
            await source.page(start, limit)
        }])
        XCTAssertEqual(model.items, preview)
        await model.load()
        XCTAssertEqual(model.items, Array(expected.prefix(60)))
        XCTAssertTrue(model.hasMore)
        await model.load()
        XCTAssertEqual(model.items.count, 120)
        await model.load()
        XCTAssertEqual(model.items, expected)
        XCTAssertEqual(model.style, .landscape)
        XCTAssertFalse(model.hasMore)
        model.query.sort = .init(field: .name, direction: .descending)
        await model.load()
        XCTAssertEqual(model.items.first, all.last)
        model.query = .init()
        await model.load()
        XCTAssertEqual(model.items, expected)
        let requests = await source.requests
        XCTAssertEqual(requests, [0, 60, 120])
    }

    func testSortAndFilterIncludeUnloadedPagesBeforePublishing() async {
        let source = Pages(items(143))
        let model = HomeRowBrowseModel(title: "Shelf", loaders: [{ start, limit in
            await source.page(start, limit)
        }])
        await model.load()
        model.query.sort = .init(field: .name, direction: .descending)
        model.query.filters = .init(filter: .unwatched)
        await model.load()
        XCTAssertEqual(model.items.count, 71)
        XCTAssertEqual(model.items.first?.id, "141")
        XCTAssertFalse(model.hasMore)
        XCTAssertEqual(model.query, model.appliedQuery)
        let requests = await source.requests
        XCTAssertEqual(requests, [0, 60, 120])
    }

    func testRecentSortReadsTheNativeShelfOnceAcrossRowScopes() async throws {
        for scope in ["library", "server", "customWeb", "combined"] {
            let http = GroupedShelfHTTP(combined: scope == "combined")
            let session = UserSession(
                server: .init(id: "server", name: "Server", baseURL: URL(string: "https://media.test")!, provider: .jellyfin),
                userID: "viewer", userName: "Viewer", deviceID: "device", accessToken: "test-token"
            )
            let provider = JellyfinProvider(session: session, http: http)
            let account = ResolvedAccount(account: .init(id: "account", from: session), provider: provider)
            let library = AggregatedLibrary(accountID: "account", accountName: "Viewer", serverName: "Server",
                providerKind: .jellyfin, library: .init(id: "tv", title: "TV", kind: .series))
            let section = LibrarySection(id: "recentlyAdded", title: "Latest", items: [])
            let server = HomeServerRowDefinition(accountID: "account", serverName: "Server", providerKind: .jellyfin,
                section: .init(id: "web:latest:tv", kind: .recentlyAdded, libraryID: "tv"))
            let custom = CollectionSection(sources: [.init(feed: .server(server.section), accountID: "account",
                serverUserID: "viewer", libraryID: "tv", title: "Latest")])
            let row: HomePresentationRow
            switch scope {
            case "combined":
                let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.recentlyAdded) })
                row = .init(choice: choice, source: .home(.init(kind: .recentlyAdded)))
            case "customWeb":
                row = .init(choice: .init(collectionSection: custom), source: .library(HomeCollectionRow(definition: custom).row))
            default:
                row = .init(choice: scope == "server" ? .init(serverRow: server) : .init(section: section, library: library),
                            source: .library(.init(section: section, isLoading: false, failure: nil)))
            }
            var visibility = HomeLibraryVisibility(rowCustomization: .init(
                defaults: .custom, order: [row.id], shown: [row.id], serverRows: scope == "server" ? [server] : []
            ), collectionSections: scope == "customWeb" ? [custom] : [])
            visibility.hideWatchedRecentlyAdded = false
            let browser = HomeRowBrowseFactory.make(
                row, accounts: [account], visibility: visibility, libraries: [library], isCurrent: { true }
            )
            await browser.load()
            XCTAssertNil(browser.error)
            XCTAssertEqual(browser.items.count, 60)
            XCTAssertEqual(browser.items.first?.id, "episode")
            XCTAssertTrue(browser.hasMore)
            let openingRequests = await http.returnedRecords
            let expectedOpening = scope == "customWeb" ? [21, 41, 61] : [61]
            XCTAssertEqual(openingRequests, expectedOpening)

            let names = (0..<308).map { String(format: "%03d", $0) }
            for direction in [SortDirection.ascending, .descending] {
                browser.query.sort = .init(field: .name, direction: direction)
                await browser.load()
                XCTAssertNil(browser.error)
                XCTAssertEqual(browser.items.map(\.id), direction == .ascending ? names : Array(names.reversed()))
                XCTAssertFalse(browser.hasMore)
                XCTAssertTrue(browser.items.allSatisfy { $0.libraryID == "tv" && $0.sourceAccountID == "account" })
            }
            browser.query = scope == "customWeb" ? .init(media: .shows) : .init()
            await browser.load()
            XCTAssertEqual(browser.items.map(\.id), Array(names.reversed()))
            let allRequests = await http.returnedRecords
            XCTAssertEqual(allRequests, expectedOpening + [1, 308], "Count hint, one terminal shelf, no warm reads")
        }
    }

    func testRicherMergedCopyKeepsHomePositionWithoutMatchingAnUnrelatedSource() async {
        let film = MediaItem(id: "film", title: "Home film", kind: .movie).taggingSource("first")
        let next = MediaItem(id: "next", title: "Next", kind: .movie).taggingSource("first")
        var rich = MediaItem(id: "copy", title: "Fresh film", kind: .movie).taggingSource("second")
        rich.sources = [.init(accountID: "first", itemID: "film", kind: .movie)]
        var unrelated = MediaItem(id: "film", title: "Other", kind: .episode).taggingSource("third")
        unrelated.sources = [.init(accountID: "first", itemID: "film", kind: .movie)]
        let page = HomeRowPage(items: [unrelated, next, rich], nextOffset: nil)
        let browser = HomeRowBrowseModel(title: "Combined", snapshot: [film, next], loaders: [{ _, _ in page }])
        await browser.load()
        XCTAssertEqual(browser.items, [rich, next, unrelated])
    }

    func testFailedCompleteQueryDoesNotPublishPartialSortedResultsAndCanRetry() async {
        let source = Pages(items(143), failureAt: 60)
        let model = HomeRowBrowseModel(title: "Shelf", loaders: [{ start, limit in
            try await source.falliblePage(start, limit)
        }])
        await model.load()
        let original = model.items
        model.query.sort = .init(field: .name, direction: .descending)
        await model.load()
        XCTAssertEqual(model.error, .serverUnreachable)
        XCTAssertEqual(model.items, original)
        XCTAssertNotEqual(model.query, model.appliedQuery)
        await source.recover()
        await model.load()
        XCTAssertNil(model.error)
        XCTAssertEqual(model.items.count, 143)
        XCTAssertEqual(model.items.first?.id, "142")
    }

    func testCustomRowFailedCompleteQueryKeepsPreviousProjectionUntilRetry() async throws {
        let source = Pages(items(143), failureAt: 60)
        let pager = HomeContentPager(sources: [.init(home: .watchlist), .init(home: .continueWatching)]) {
            feed, start, limit in
            if feed.home == .continueWatching { return .init(items: [], nextOffset: nil) }
            return try await source.falliblePage(start, limit)
        }
        let model = HomeRowBrowseModel(title: "Custom row", contentPager: pager)
        await model.load()
        XCTAssertEqual(model.items.count, 60)
        let original = model.items
        model.query.sort = .init(field: .name, direction: .descending)
        model.query.filters = .init(filter: .unwatched)
        await model.load()
        XCTAssertEqual(model.error, .serverUnreachable)
        XCTAssertEqual(model.items.map(\.id), original.map(\.id))
        XCTAssertNotEqual(model.query, model.appliedQuery)
        await source.recover()
        await model.load()
        XCTAssertNil(model.error)
        XCTAssertFalse(model.hasMore)
        XCTAssertEqual(model.items.count, 71)
        XCTAssertEqual(model.items.first?.id, "141")
        XCTAssertEqual(model.query, model.appliedQuery)
    }

    func testCustomRowDefaultOrderStillPublishesHealthySourcesWithFailure() async {
        let healthy = items(3)
        let pager = HomeContentPager(sources: [.init(home: .watchlist), .init(home: .continueWatching)]) {
            feed, start, limit in
            if feed.home == .watchlist { throw AppError.serverUnreachable }
            return .prefix(healthy, startIndex: start, limit: limit)
        }
        let model = HomeRowBrowseModel(title: "Custom row", contentPager: pager)
        await model.load()
        XCTAssertEqual(model.items.map(\.id), healthy.map(\.id))
        XCTAssertEqual(model.error, .serverUnreachable)
        XCTAssertTrue(model.hasMore)
        XCTAssertTrue(model.appliedQuery.isDefault)
    }

    func testScopeChangeClearsItemsAndRejectsLatePage() async {
        var current = true
        let gate = PageGate()
        let model = HomeRowBrowseModel(
            title: "Shelf", snapshot: items(2), loaders: [{ _, _ in await gate.wait() }],
            isCurrent: { current }
        )
        let work = Task { await model.load() }
        await gate.waitUntilStarted()
        await model.applyMutation(.init(itemIDs: ["1"], played: true))
        XCTAssertEqual(model.items.map(\.isPlayed), [true, true])
        current = false
        await gate.finish(.init(items: items(1), nextOffset: nil))
        await work.value
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertFalse(model.hasMore)
        XCTAssertEqual(model.error, .notFound)
    }

    func testCancellationNeverPublishesLateResults() async {
        let gate = PageGate()
        let model = HomeRowBrowseModel(title: "Shelf", loaders: [{ _, _ in await gate.wait() }])
        let work = Task { await model.load() }
        await gate.waitUntilStarted()
        work.cancel()
        await gate.finish(.init(items: items(1), nextOffset: nil))
        await work.value
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertNil(model.error)
    }

    func testFixedShelfHasNoFetchAndRestoresOriginalOrder() async {
        let original = items(35)
        let model = HomeRowBrowseModel(title: "Fixed", snapshot: original)
        model.query.sort = .init(field: .name, direction: .descending)
        await model.load()
        XCTAssertEqual(model.items.first?.id, "34")
        model.query = .init()
        await model.load()
        XCTAssertEqual(model.items, original)
        XCTAssertFalse(model.hasMore)
    }

    func testSupersededQueryCannotOverwriteNewerResults() async {
        let gate = PageGate()
        let source = SupersededPageSource(gate: gate, current: items(3))
        let model = HomeRowBrowseModel(title: "Shelf", loaders: [{ _, _ in
            await source.page()
        }])
        let original = Task { await model.load() }
        await gate.waitUntilStarted()
        model.query.sort = .init(field: .name, direction: .descending)
        await model.load()
        XCTAssertEqual(model.items.map(\.id), ["2", "1", "0"])
        await gate.finish(.init(items: items(1), nextOffset: nil))
        await original.value
        XCTAssertEqual(model.items.map(\.id), ["2", "1", "0"])
        XCTAssertEqual(model.query, model.appliedQuery)
        XCTAssertFalse(model.isLoading)
    }

    func testTVFilterIncludesEpisodesAndSeasons() {
        let kinds: [MediaItemKind] = [.movie, .series, .season, .episode, .video]
        let all = kinds.enumerated().map {
            MediaItem(id: "\($0.offset)", title: "Title", kind: $0.element)
        }
        var query = HomeRowBrowseQuery()
        query.media = .shows
        XCTAssertEqual(query.applying(to: all).map(\.kind), [.series, .season, .episode])
    }

    func testMalformedContinuationFailsRatherThanLooping() async {
        let model = HomeRowBrowseModel(title: "Shelf", loaders: [{ _, _ in
            .init(items: [], nextOffset: 0)
        }])
        await model.load()
        XCTAssertEqual(model.error, .invalidResponse)
    }

    func testLiveWatchlistUsesSavedDatesAndRefreshesMembership() async {
        var first = MediaItem(id: "first", title: "First", kind: .movie)
        first.watchlistAddedAt = Date(timeIntervalSince1970: 20)
        var second = MediaItem(id: "second", title: "Second", kind: .movie)
        second.watchlistAddedAt = Date(timeIntervalSince1970: 10)
        var snapshot = [second, first]
        let model = HomeRowBrowseModel(
            title: "Watchlist", snapshot: snapshot, snapshotProvider: { snapshot }, watchlistDates: true
        )
        model.query.sort = .init(field: .dateAdded, direction: .descending)
        await model.load()
        XCTAssertEqual(model.items.map(\.id), ["first", "second"])
        snapshot = [second]
        await model.load()
        XCTAssertEqual(model.items.map(\.id), ["second"])
    }

    func testMutationProjectionCannotOverwriteANewerQueryOrProfile() async {
        let items = (0..<5_000).map {
            MediaItem(id: "\($0)", title: "Title \(5_000 - $0)", kind: $0.isMultiple(of: 2) ? .movie : .series)
        }
        var current = true
        let model = HomeRowBrowseModel(title: "Mutation race", snapshot: items, isCurrent: { current })
        for id in ["2", "4", "6"] {
            let mutation = Task { await model.applyMutation(.init(itemIDs: [id], played: true)) }
            await Task.yield()
            model.query = .init(sort: .init(field: .name, direction: .descending), media: .shows)
            await model.load()
            await mutation.value
            XCTAssertEqual(model.appliedQuery, model.query)
            XCTAssertEqual(model.items.count, 2_500)
            XCTAssertTrue(model.items.allSatisfy { $0.kind == .series })
        }
        model.query = .init(media: .movies, filters: .init(filter: .unwatched))
        await model.load()
        XCTAssertEqual(model.items.count, 2_497)
        let mutation = Task { await model.applyMutation(.init(itemIDs: ["8"], played: true)) }
        await Task.yield()
        current = false
        model.invalidate()
        await mutation.value
        XCTAssertTrue(model.items.isEmpty)
    }

    func testScopedWatchMutationReevaluatesTheWholeLoadedFilter() async {
        let all = [
            MediaItem(id: "same", title: "A", kind: .movie, isPlayed: true,
                      librarySortValues: .init(watched: true)).taggingSource("a"),
            MediaItem(id: "same", title: "B", kind: .movie, isPlayed: true).taggingSource("b")
        ]
        let model = HomeRowBrowseModel(title: "Shelf", snapshot: all)
        model.query.filters = .init(filter: .unwatched)
        await model.load()
        XCTAssertTrue(model.items.isEmpty)
        await model.applyMutation(.init(itemIDs: ["same"], scopedItemIDs: ["a:same"], played: false))
        XCTAssertEqual(model.items.map(\.sourceAccountID), ["a"])
        await model.applyMutation(.init(itemIDs: ["same"], scopedItemIDs: ["a:same"], played: true))
        XCTAssertTrue(model.items.isEmpty)
    }

    private func items(_ count: Int) -> [MediaItem] {
        (0..<count).map {
            MediaItem(id: "\($0)", title: String(format: "Title %03d", $0), kind: .movie, isPlayed: $0 % 2 == 0)
        }
    }

}

private actor Pages {
    let items: [MediaItem]
    var requests: [Int] = []
    var failureAt: Int?
    init(_ items: [MediaItem], failureAt: Int? = nil) { self.items = items; self.failureAt = failureAt }
    func page(_ start: Int, _ limit: Int) -> HomeRowPage {
        requests.append(start)
        return .prefix(items, startIndex: start, limit: limit)
    }
    func falliblePage(_ start: Int, _ limit: Int) throws -> HomeRowPage {
        if failureAt == start { throw AppError.serverUnreachable }
        return page(start, limit)
    }
    func recover() { failureAt = nil }
}

private struct TrackerPreviewHTTP: HTTPClient {
    let tail: Task<Void, Never>
    let deniesAccess: Bool
    var range = 1...18
    var throttled = false

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let body: String
        if endpoint.path.hasSuffix("/Views") {
            if throttled { throw AppError.rateLimited(retryAfter: 60) }
            body = #"{"Items":[{"Id":"tv","CollectionType":"tvshows"},{"Id":"other","CollectionType":"tvshows"}]}"#
        } else if endpoint.path.hasSuffix("/Items") {
            if endpoint.queryItems.contains(where: { $0.name == "ParentId" && $0.value == "other" }) {
                return (Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8),
                        HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let titles = range.map { id in
                #"{"Id":"\#(id)","Type":"Series","ProviderIds":{"Tvdb":"\#(id)"}}"#
            }
            body = #"{"Items":[\#(titles.joined(separator: ","))],"TotalRecordCount":\#(titles.count)}"#
        } else if endpoint.path.hasSuffix("/Episodes"), let id = endpoint.path.split(separator: "/").dropLast().last {
            if id == "1" {
                await tail.value
                if deniesAccess { throw AppError.unauthorized }
            }
            body = """
            {"Items":[{"Id":"seen\(id)","Type":"Episode","SeriesId":"\(id)","ParentIndexNumber":1,"IndexNumber":1},
                      {"Id":"next\(id)","Type":"Episode","SeriesId":"\(id)","ParentIndexNumber":1,"IndexNumber":2}],
             "TotalRecordCount":2}
            """
        } else { body = "[]" }
        return (Data(body.utf8), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private actor GroupedShelfHTTP: HTTPClient {
    let combined: Bool
    private(set) var returnedRecords: [Int] = []

    init(combined: Bool) { self.combined = combined }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let query = Dictionary(uniqueKeysWithValues: endpoint.queryItems.map { ($0.name, $0.value ?? "") })
        guard query["ParentId"] == "tv", query["IncludeItemTypes"] == (combined ? nil : "Movie,Series,Season,Episode,Video"),
              let limit = endpoint.queryItems.first(where: { $0.name == "Limit" })?.value.flatMap(Int.init)
        else { throw AppError.invalidResponse }
        let body: String
        switch endpoint.path {
        case "/Users/viewer/Items" where limit == 1 && query["EnableTotalRecordCount"] == "true":
            returnedRecords.append(1)
            body = #"{"Items":[{"Id":"sample"}],"TotalRecordCount":602}"#
        case "/Users/viewer/Items/Latest":
            let records = (0..<308).reversed().prefix(limit).map { index in
                let id = String(format: "%03d", index)
                if index == 307 && limit < 308 {
                    return #"{"Id":"episode","Type":"Episode","Name":"Pilot","SeriesName":"307"}"#
                }
                return #"{"Id":"\#(id)","Type":"Series","Name":"\#(id)"}"#
            }
            returnedRecords.append(records.count)
            body = "[" + records.joined(separator: ",") + "]"
        default: throw AppError.invalidResponse
        }
        return (Data(body.utf8), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private actor BrowseFactoryProvider: MediaTagProviding {
    nonisolated let kind = ProviderKind.plex
    nonisolated let trackerWatchHistory: TrackerWatchHistory?
    nonisolated let session = UserSession(
        server: .init(id: "server", name: "Server", baseURL: URL(string: "https://media.test")!, provider: .plex),
        userID: "viewer", userName: "Viewer", deviceID: "device", accessToken: "test-token"
    )
    let media: [MediaItem]
    let hasLibraries: Bool
    private var failsDiscovery = false
    private(set) var inventoryOffsets: [Int] = []
    let inventoryGate: PageGate?
    func setDiscoveryFailure(_ value: Bool) { failsDiscovery = value }
    let browseID: String?
    private(set) var offsets: [Int] = []
    private(set) var serverBrowseIDs: [String?] = []
    init(_ media: [MediaItem], hasLibraries: Bool = true, browseID: String? = nil,
         trackerWatchHistory: TrackerWatchHistory? = nil, inventoryGate: PageGate? = nil) {
        self.inventoryGate = inventoryGate
        self.trackerWatchHistory = trackerWatchHistory
        self.media = media
        self.hasLibraries = hasLibraries
        self.browseID = browseID
    }
    func homeRowPage(_ feed: HomeRowFeed, startIndex: Int, limit: Int) async throws -> HomeRowPage {
        offsets.append(startIndex)
        if case let .server(_, _, _, browseID) = feed { serverBrowseIDs.append(browseID) }
        return .prefix(media, startIndex: startIndex, limit: limit)
    }
    func serverHomeContent(
        sections: [ServerHomeSection], limit: Int, excludingLibraryIDs: Set<String>
    ) async -> [String: Result<ServerHomeRowContent, AppError>] {
        Dictionary(uniqueKeysWithValues: sections.map {
            ($0.id, .success(.init(items: Array(media.prefix(limit)), browseID: browseID)))
        })
    }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        inventoryOffsets.append(page.startIndex)
        if let inventoryGate {
            let items = await inventoryGate.wait().items
            return .init(items: items, startIndex: page.startIndex, totalCount: items.count)
        }
        return .init(items: Array(media.dropFirst(page.startIndex).prefix(page.limit)),
              startIndex: page.startIndex, totalCount: media.count)
    }
    func libraries() async throws -> [MediaLibrary] {
        if failsDiscovery { throw AppError.serverUnreachable }
        return hasLibraries ? [.init(id: "movies", title: "Movies", kind: .movie),
         .init(id: "music", title: "Music", kind: .video, isMusic: true)]
            : []
    }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { Array(media.prefix(limit)) }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    nonisolated func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

private actor PageGate {
    private var completion: CheckedContinuation<HomeRowPage, Never>?
    private var started: CheckedContinuation<Void, Never>?
    func wait() async -> HomeRowPage {
        await withCheckedContinuation {
            completion = $0
            started?.resume()
            started = nil
        }
    }
    func waitUntilStarted() async {
        if completion != nil { return }
        await withCheckedContinuation { started = $0 }
    }
    func finish(_ page: HomeRowPage) { completion?.resume(returning: page); completion = nil }
}

private actor SupersededPageSource {
    let gate: PageGate
    let current: [MediaItem]
    private var requested = false
    init(gate: PageGate, current: [MediaItem]) { self.gate = gate; self.current = current }
    func page() async -> HomeRowPage {
        if requested { return .init(items: current, nextOffset: nil) }
        requested = true
        return await gate.wait()
    }
}

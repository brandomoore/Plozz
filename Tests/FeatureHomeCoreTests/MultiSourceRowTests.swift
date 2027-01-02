import CoreModels
import XCTest
@testable import FeatureHomeCore

@MainActor
final class MultiSourceRowTests: XCTestCase {
    func testHomePresentationShufflesOnlyVisibleRowsAndKeepsTheEditorOrder() {
        let manual: [HomeRowID] = [.global(.watchlist), .global(.continueWatching), .libraries, .global(.recentlyAdded)]
        var visibility = HomeLibraryVisibility(rowCustomization: .init(
            defaults: .custom, order: manual, hidden: [.global(.upcoming)], shown: Set(manual)
        ))
        let rows = HomeRowKind.allCases.map { HomeRow(kind: $0, loadingPlaceholderCount: 2) }
        func order() -> [HomeRowID] {
            HomePresentationRow.resolve(rows: rows, content: .init(), visibility: visibility).map(\.id)
        }
        XCTAssertEqual(order(), manual)
        visibility.shufflesRowsDaily = true
        let day = HomeRowDay(Date(timeIntervalSince1970: 1_800_000_000))
        visibility.prepareRowDay(day)
        let today = order()
        XCTAssertEqual(order(), today)
        XCTAssertEqual(Set(today), Set(manual))
        XCTAssertEqual(today.prefix(2), manual.prefix(2))
        visibility.prepareRowDay(day.tomorrow)
        XCTAssertNotEqual(order(), today)
        XCTAssertEqual(order().prefix(2), manual.prefix(2))
        XCTAssertEqual(HomeSectionCatalog(libraries: []).sections(in: visibility).enabled, manual)
        visibility.shufflesRowsDaily = false
        XCTAssertEqual(order(), manual)
    }

    func testDailySourceIsSharedByPreviewHomeAndBrowseWithoutLoadingOtherFeeds() async throws {
        let provider = MultiSourceProvider(memberCount: 36)
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let sources: [HomeContentSource] = [
            .init(feed: .collection("collection"), accountID: "account", serverUserID: "viewer", title: "Collection"),
            .init(feed: .playlist("playlist"), accountID: "account", serverUserID: "viewer", title: "Playlist"),
            .init(feed: .playlist("other"), accountID: "account", serverUserID: "other", title: "Another viewer"),
            .init(feed: .collection("disabled"), accountID: "account", serverUserID: "viewer",
                  libraryID: "disabled", title: "Disabled")
        ]
        let definition = CollectionSection(sources: sources, rotatesDaily: true)
        var visibility = settings(definition)
        visibility.setEnabled(false, for: "account:disabled")
        let day = HomeRowDay(Date(timeIntervalSince1970: 1_800_000_000))
        var selected: [String] = []
        for date in [day, day.tomorrow] {
            visibility.prepareRowDay(date)
            let preview = definition.presented(accounts: [account], visibility: visibility)
            XCTAssertEqual(preview.sources.count, 1)
            let source = try XCTUnwrap(preview.sources.first)
            selected.append(source.title)
            let before = await provider.calls.count
            let content = await HomeAggregator().unmergedContent(from: [account], visibility: visibility)
            let row = try XCTUnwrap(content.collectionRows.first)
            XCTAssertEqual(row.definition, preview)
            XCTAssertTrue(row.hasMore)
            let rendered = try XCTUnwrap(HomePresentationRow.resolve(
                rows: [], content: .init(collectionRows: [row]), visibility: visibility, accounts: [account]
            ).first)
            XCTAssertEqual(rendered.choice.title, source.title)
            let browser = HomeRowBrowseFactory.make(
                rendered, accounts: [account], visibility: visibility, isCurrent: { true }
            )
            XCTAssertEqual(browser.title, source.title)
            XCTAssertEqual(browser.items, row.items)
            await browser.load()
            XCTAssertNil(browser.error)
            XCTAssertEqual(browser.items.count, 36)
            let prefix = source == sources[0] ? "collection" : "playlist"
            XCTAssertEqual(browser.items.map(\.id), (0..<36).map { "\(prefix)-\($0)" })
            let calls = await provider.calls.dropFirst(before)
            XCTAssertEqual(Set(calls.filter { $0.hasPrefix("collection:") || $0.hasPrefix("playlist:") }), ["\(prefix):\(prefix)"])
            var renamed = visibility
            renamed.collectionSections[0].name = "Movie night"
            XCTAssertEqual(HomePresentationRow.resolve(
                rows: [], content: .init(collectionRows: [row]), visibility: renamed, accounts: [account]
            ).first?.choice.title, "Movie night")
            let next = visibility.forHomePresentation(accounts: [account], day: date.tomorrow)
            XCTAssertTrue(HomePresentationRow.resolve(
                rows: [], content: .init(collectionRows: [row]), visibility: next, accounts: [account]
            ).isEmpty)
        }
        XCTAssertEqual(Set(selected), ["Collection", "Playlist"])
        XCTAssertEqual(visibility.collectionSections, [definition])
    }

    func testVisibilityFilteringPreservesRawContinuationAndInventoryHint() async throws {
        let provider = MultiSourceProvider(memberCount: 250)
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let source = HomeContentSource(
            feed: .collection("collection"), accountID: "account", serverUserID: "viewer", title: "Collection"
        )
        let visibility = HomeLibraryVisibility(disabledKeys: ["account:movies"])
        let session = HomeContentPageLoader.Session(accounts: [account], visibility: visibility) { _ in [] }
        let first = try await session.load(source, start: 0, limit: 200)
        XCTAssertTrue(first.items.isEmpty)
        XCTAssertEqual(first.nextOffset, 200)
        XCTAssertEqual(first.totalCountHint, 250)
        let pager = HomeContentPager(sources: [source]) { try await session.load($0, start: $1, limit: $2) }
        let result = try await pager.loadAll()
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertFalse(result.hasMore)
    }

    func testInventoryLoaderLimitsAndTotalHintsMatchAcrossStaticAndSessionPaths() async throws {
        let provider = MultiSourceProvider(memberCount: 250)
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let feeds: [HomeContentSource.Feed] = [.collection("collection"), .playlist("playlist"), .library(.movie)]
        let sources = feeds.map {
            HomeContentSource(feed: $0, accountID: "account", serverUserID: "viewer",
                              libraryID: "movies", title: "Inventory")
        }
        let homeSources: [HomeContentSource] = [
            .init(home: .watchlist),
            .init(feed: .recommendation(sectionID: "shelf", kind: .movie), accountID: "account",
                  serverUserID: "viewer", libraryID: "movies", title: "Recommended"),
            .init(feed: .server(.init(id: "recent", kind: .recentlyAdded, libraryID: "movies")), accountID: "account",
                  serverUserID: "viewer", libraryID: "movies", title: "Recent")
        ]
        let session = HomeContentPageLoader.Session(accounts: [account], visibility: .default) { _ in [] }
        for useSession in [false, true] {
            func load(_ source: HomeContentSource, start: Int = 0, limit: Int) async throws -> HomeRowPage {
                if useSession { return try await session.load(source, start: start, limit: limit) }
                return try await HomeContentPageLoader.load(
                    source, start: start, limit: limit, accounts: [account], visibility: .default
                ) { _ in [] }
            }
            for source in sources {
                let page = try await load(source, limit: 200)
                XCTAssertEqual(page.items.count, 200)
                XCTAssertEqual(page.nextOffset, 200)
                XCTAssertEqual(page.totalCountHint, 250)
                for (start, limit) in [(0, 201), (-1, 200), (0, 0), (Int.max, 200)] {
                    do { _ = try await load(source, start: start, limit: limit); XCTFail("Invalid request must fail") }
                    catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
                }
            }
            for source in homeSources {
                _ = try await load(source, limit: 60)
                do { _ = try await load(source, limit: 61); XCTFail("Home endpoint limits must remain unchanged") }
                catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
            }
        }
    }

    func testSavedQueriesAgreeAcrossPreviewHomeAndBrowseForNativeFeeds() async throws {
        for kind in [ProviderKind.plex, .jellyfin, .emby] {
            let provider = MultiSourceProvider(kind: kind, memberCount: 137)
            let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
            let sources: [HomeContentSource] = [
                .init(feed: .collection("collection"), accountID: "account", serverUserID: "viewer",
                      libraryID: "movies", title: "Collection"),
                .init(feed: .playlist("playlist"), accountID: "account", serverUserID: "viewer",
                      libraryID: "movies", title: "Playlist"),
                .init(feed: .library(.movie), accountID: "account", serverUserID: "viewer",
                      libraryID: "movies", title: "Movies"),
                .init(feed: .recommendation(sectionID: "shelf", kind: .movie), accountID: "account",
                      serverUserID: "viewer", libraryID: "movies", title: "Recommended")
            ]
            let definition = CollectionSection(
                sources: sources, query: .init(sort: .init(field: .name, direction: .descending), media: .movies)
            )
            let visibility = settings(definition)
            let session = HomeContentPageLoader.Session(accounts: [account], visibility: visibility) { _ in [] }
            let pager = HomeContentPager(sources: sources) { try await session.load($0, start: $1, limit: $2) }
            let preview = try await pager.load(limit: 20, query: definition.query)
            let content = await HomeAggregator().unmergedContent(from: [account], visibility: visibility)
            let row = try XCTUnwrap(content.collectionRows.first)
            XCTAssertNil(row.failure)
            XCTAssertEqual(row.items, Array(preview.items.prefix(20)))
            XCTAssertEqual(row.items.first?.id, "recommendation-136")
            let browser = HomeRowBrowseFactory.make(
                .init(choice: .init(collectionSection: definition), source: .library(row.row)),
                accounts: [account], visibility: visibility, isCurrent: { true }
            )
            XCTAssertEqual(browser.query, definition.query)
            XCTAssertEqual(browser.appliedQuery, definition.query)
            XCTAssertEqual(browser.items, row.items)
            await browser.load()
            XCTAssertNil(browser.error)
            XCTAssertEqual(browser.items, preview.items)
            XCTAssertFalse(browser.hasMore)
            XCTAssertTrue(row.hasMore)
        }
    }

    func testSavedRecentlyAddedQueryUsesFullMembershipInsteadOfHomeSnapshot() async throws {
        let provider = MultiSourceProvider()
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let definition = CollectionSection(
            sources: [.init(home: .recentlyAdded)], query: .init(sort: .init(field: .name, direction: .descending))
        )
        let visibility = settings(definition)
        let session = HomeContentPageLoader.Session(
            accounts: [account], visibility: visibility, expandsRecentlyAdded: true
        ) { _ in XCTFail("A sorted Recent row must not use a bounded Home snapshot"); return [] }
        let pager = HomeContentPager(sources: definition.sources) { try await session.load($0, start: $1, limit: $2) }
        let preview = try await pager.load(limit: 20, query: definition.query)
        let content = await HomeAggregator().unmergedContent(from: [account], visibility: visibility)
        let row = try XCTUnwrap(content.collectionRows.first)
        XCTAssertNil(row.failure)
        XCTAssertEqual(row.items.first?.id, "latest-179")
        XCTAssertEqual(row.items, Array(preview.items.prefix(20)))
        let browser = HomeRowBrowseFactory.make(
            .init(choice: .init(collectionSection: definition), source: .library(row.row)),
            accounts: [account], visibility: visibility, isCurrent: { true }
        )
        await browser.load()
        XCTAssertNil(browser.error)
        XCTAssertEqual(browser.items, preview.items)
        let projected = row.resolving(home: [.recentlyAdded: []], visibility: visibility)
        XCTAssertEqual(projected.items, row.items, "A shorter native Home snapshot cannot overwrite full query membership")
    }

    func testSortingDefaultRecentGridRestartsWithNativeInventoryEvenAfterPreviewEnds() async {
        let provider = MultiSourceProvider()
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let source = HomeContentSource(feed: .recommendation(sectionID: "recentlyAdded", kind: .movie),
                                      accountID: "account", serverUserID: "viewer", libraryID: "movies", title: "Recent")
        let definition = CollectionSection(sources: [source])
        let browser = HomeRowBrowseFactory.make(
            .init(choice: .init(collectionSection: definition), source: .library(HomeCollectionRow(definition: definition).row)),
            accounts: [account], visibility: settings(definition), isCurrent: { true }
        )
        await browser.load()
        XCTAssertFalse(browser.hasMore)
        let bounded = await provider.calls
        XCTAssertFalse(bounded.contains("inventory"))
        browser.query.sort = .init(field: .name, direction: .descending)
        await browser.load()
        XCTAssertNil(browser.error)
        XCTAssertEqual(browser.items.first?.id, "native-7")
        browser.query = .init(media: .movies)
        await browser.load()
        XCTAssertEqual(browser.items.first?.id, "native-0")
        browser.query = .init()
        await browser.load()
        XCTAssertEqual(browser.items.first?.id, "library-0")
        browser.query = .init(media: .movies)
        await browser.load()
        XCTAssertEqual(browser.items.first?.id, "native-0")
        let calls = await provider.calls
        XCTAssertEqual(calls.filter { $0 == "inventory" }.count, 1)
    }

    func testSavedWatchlistQueryUsesAddedDatesAndRefreshesItsFilteredSnapshot() {
        let old = MediaItem(id: "old", title: "Zulu", kind: .movie, watchlistAddedAt: Date(timeIntervalSince1970: 1))
        let new = MediaItem(id: "new", title: "Alpha", kind: .movie, watchlistAddedAt: Date(timeIntervalSince1970: 2))
        let source = HomeContentSource(home: .watchlist)
        let definition = CollectionSection(
            sources: [source], query: .init(sort: .init(field: .dateAdded, direction: .ascending), media: .movies)
        )
        var row = HomeCollectionRow(definition: definition)
        row.sourceItems = [source: [new, old]]
        let resolved = row.resolving(home: [.watchlist: [new, old]], visibility: settings(definition))
        XCTAssertEqual(resolved.items.map(\.id), ["old", "new"])
        let refreshed = resolved.resolving(home: [.watchlist: [new]], visibility: settings(definition))
        XCTAssertEqual(refreshed.items.map(\.id), ["new"])
    }

    func testWatchMutationRefillsSavedUnwatchedRowBeyondTheVisiblePrefix() async throws {
        let provider = MultiSourceProvider(memberCount: 45)
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let definition = CollectionSection(
            sources: [.init(feed: .playlist("playlist"), accountID: "account", serverUserID: "viewer",
                            libraryID: "movies", title: "Playlist")],
            query: .init(filters: .init(filter: .unwatched))
        )
        let visibility = settings(definition)
        let model = HomeViewModel(accounts: [account], currentVisibility: { visibility })
        await model.load()
        XCTAssertEqual(model.state.value?.collectionRows.first?.items.first?.id, "playlist-0")
        model.applyWatchedState(.init(itemIDs: ["playlist-0"], played: true))
        let row = try XCTUnwrap(model.state.value?.collectionRows.first)
        XCTAssertEqual(row.items.count, 20)
        XCTAssertEqual(row.items.first?.id, "playlist-1")
        XCTAssertEqual(row.items.last?.id, "playlist-20")
        model.invalidate()
    }

    func testCachedQueriedWatchlistReconstructsFromCurrentRuntimeMembership() {
        let old = MediaItem(id: "old", title: "Zulu", kind: .movie)
        let new = MediaItem(id: "new", title: "Alpha", kind: .movie)
        let definition = CollectionSection(
            sources: [.init(home: .watchlist)],
            query: .init(sort: .init(field: .name, direction: .ascending))
        )
        let cached = HomeCollectionRow(definition: definition, items: [old], hasMore: true)
        let refreshed = cached.resolving(home: [.watchlist: [old, new]], visibility: settings(definition))
        XCTAssertEqual(refreshed.items.map(\.id), ["new", "old"])
        XCTAssertFalse(refreshed.hasMore)
        let empty = refreshed.resolving(home: [.watchlist: []], visibility: settings(definition))
        XCTAssertTrue(empty.items.isEmpty)
    }

    func testCachedQueriedRowsDoNotReconstructMissingProviderOrRecentMembership() {
        let old = MediaItem(id: "old", title: "Zulu", kind: .movie)
        let new = MediaItem(id: "new", title: "Alpha", kind: .movie)
        let sources: [HomeContentSource] = [
            .init(home: .recentlyAdded),
            .init(feed: .playlist("playlist"), accountID: "account", serverUserID: "viewer",
                  libraryID: "movies", title: "Playlist")
        ]
        for source in sources {
            let definition = CollectionSection(
                sources: [.init(home: .watchlist), source],
                query: .init(sort: .init(field: .name, direction: .ascending))
            )
            let cached = HomeCollectionRow(definition: definition, items: [old], hasMore: true)
            let refreshed = cached.resolving(
                home: [.watchlist: [new], .recentlyAdded: [new]], visibility: settings(definition)
            )
            XCTAssertEqual(refreshed, cached)
        }
    }

    func testRecommendationScopeSurvivesSettingsPauseButRefreshesAndRetiresWithHome() async throws {
        let provider = MultiSourceProvider()
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        var loadingAllowed = true
        let definition = CollectionSection(sources: [
            .init(feed: .recommendation(sectionID: "shelf", kind: .movie), accountID: "account",
                  serverUserID: "viewer", libraryID: "movies", title: "Recommended")
        ])
        let visibility = settings(definition)
        let model = HomeViewModel(
            accounts: [account], currentVisibility: { visibility },
            isLoadingAllowed: { loadingAllowed }, isSnapshotAccessAllowed: { true }
        )
        let scope = try XCTUnwrap(model.recommendationScope)
        let initial = scope.revision
        await model.load()
        XCTAssertNotEqual(scope.revision, initial)
        let loaded = scope.revision
        let discoveredScopes = await provider.discoveredScopes
        XCTAssertFalse(discoveredScopes.isEmpty)
        XCTAssertTrue(discoveredScopes.allSatisfy { $0 == scope.id })
        loadingAllowed = false
        model.cancelPendingLoad()
        XCTAssertTrue(model.recommendationScope === scope)
        XCTAssertEqual(scope.revision, loaded)
        model.applyWatchedState(.init(itemIDs: ["recommendation-0"], played: true))
        XCTAssertNotEqual(scope.revision, loaded, "History changes must expire reuse even while Settings pauses Home")
        let afterHistory = scope.revision
        loadingAllowed = true
        await model.load()
        XCTAssertNotEqual(scope.revision, afterHistory)
        model.invalidate()
        XCTAssertFalse(scope.isActive)
        XCTAssertNil(model.recommendationScope)
    }

    func testPageLoaderRestoresCapturedRecommendationScopeAndRejectsRetirement() async throws {
        let provider = MultiSourceProvider()
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let scope = HomeRecommendationScope()
        let source = HomeContentSource(
            feed: .recommendation(sectionID: "shelf", kind: .movie),
            accountID: "account", serverUserID: "viewer", libraryID: "movies", title: "Recommended"
        )
        let loader = HomeContentPageLoader.Session(
            accounts: [account], visibility: .default, recommendationScope: scope
        ) { _ in [] }
        _ = try await loader.load(source, start: 0, limit: 3)
        let discoveredScopes = await provider.discoveredScopes
        XCTAssertEqual(discoveredScopes, [scope.id])
        scope.invalidate()
        do { _ = try await loader.load(source, start: 0, limit: 3); XCTFail("Retired traversal must stop") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testPageLoaderRejectsScopeRetiredDuringItsFinalResponse() async throws {
        let provider = MultiSourceProvider(catalogDelay: .milliseconds(50))
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let scope = HomeRecommendationScope()
        let source = HomeContentSource(
            feed: .recommendation(sectionID: "shelf", kind: .movie),
            accountID: "account", serverUserID: "viewer", libraryID: "movies", title: "Recommended"
        )
        let loader = HomeContentPageLoader.Session(accounts: [account], visibility: .default, recommendationScope: scope) { _ in [] }
        let request = Task { try await loader.load(source, start: 0, limit: 3) }
        await provider.waitForCatalog()
        scope.invalidate()
        do { _ = try await request.value; XCTFail("An in-flight response cannot outlive its profile scope") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testConcurrentRecommendationsShareOneLibraryDiscoverySnapshot() async throws {
        let provider = MultiSourceProvider()
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let sources = ["shelf", "second-shelf"].map {
            HomeContentSource(
                feed: .recommendation(sectionID: $0, kind: .movie),
                accountID: "account", serverUserID: "viewer", libraryID: "movies", title: "Recommended"
            )
        }
        let loader = HomeContentPageLoader.Session(accounts: [account], visibility: .default) { _ in [] }
        async let first = loader.load(sources[0], start: 0, limit: 3)
        async let second = loader.load(sources[1], start: 0, limit: 3)
        let pages = try await [first, second]
        XCTAssertEqual(pages.map { $0.items.count }, [3, 3])
        XCTAssertEqual(pages[0].items.first?.id, "recommendation-0")
        XCTAssertEqual(pages[1].items.first?.id, "second-0")
        let calls = await provider.calls
        XCTAssertEqual(calls.filter { $0 == "catalog:movies" }.count, 1)
    }

    func testCancelledRecommendationDiscoveryDoesNotPoisonRetry() async throws {
        let provider = MultiSourceProvider(catalogDelay: .milliseconds(50))
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let source = HomeContentSource(
            feed: .recommendation(sectionID: "shelf", kind: .movie),
            accountID: "account", serverUserID: "viewer", libraryID: "movies", title: "Recommended"
        )
        let loader = HomeContentPageLoader.Session(accounts: [account], visibility: .default) { _ in [] }
        let cancelled = Task { try await loader.load(source, start: 0, limit: 3) }
        await provider.waitForCatalog()
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail("Cancelled discovery must not publish") }
        catch { XCTAssertTrue(error is CancellationError) }
        let retry = try await loader.load(source, start: 0, limit: 3)
        XCTAssertEqual(retry.items.count, 3)
        let calls = await provider.calls
        XCTAssertEqual(calls.filter { $0 == "catalog:movies" }.count, 2)
    }

    func testRecommendationDiscoveryDoesNotShareAcrossAccountsOrLibraries() async throws {
        let first = MultiSourceProvider()
        let second = MultiSourceProvider()
        let accounts = [
            ResolvedAccount(account: .init(id: "first", from: first.session), provider: first),
            ResolvedAccount(account: .init(id: "second", from: second.session), provider: second)
        ]
        let loader = HomeContentPageLoader.Session(accounts: accounts, visibility: .default) { _ in [] }
        for account in accounts {
            for library in ["movies", "other-movies"] {
                let source = HomeContentSource(
                    feed: .recommendation(sectionID: "shelf", kind: .movie),
                    accountID: account.account.id, serverUserID: "viewer", libraryID: library, title: "Recommended"
                )
                let page = try await loader.load(source, start: 0, limit: 3)
                XCTAssertEqual(page.items.count, 3)
                XCTAssertTrue(page.items.allSatisfy { $0.sourceAccountID == account.account.id })
            }
        }
        for provider in [first, second] {
            let calls = await provider.calls
            XCTAssertEqual(calls, ["catalog:movies", "catalog:other-movies"])
        }
    }

    func testPausedHomeSnapshotsRequireSeparateAuthorizationAndMatchingVisibility() throws {
        let saved = MediaItem(id: "saved", title: "Saved", kind: .movie)
        let store = InMemoryHomeContentStore(.init(watchlist: [saved]))
        var authorized = true
        var visibility = HomeLibraryVisibility.default
        let model = HomeViewModel(
            accounts: [], contentStore: store, currentVisibility: { visibility },
            isLoadingAllowed: { false }, isSnapshotAccessAllowed: { authorized }
        )
        XCTAssertEqual(try model.contentSnapshot(for: .watchlist, visibility: .default), [saved])
        authorized = false
        XCTAssertThrowsError(try model.contentSnapshot(for: .watchlist, visibility: .default))
        let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.recentlyAdded) })
        let oldRow = HomePresentationRow(choice: choice, source: .home(.init(kind: .recentlyAdded, items: [saved])))
        XCTAssertTrue(model.browseRow(oldRow).items.isEmpty)
        authorized = true
        visibility.setEnabled(false, for: "account:movies")
        XCTAssertThrowsError(try model.contentSnapshot(for: .watchlist, visibility: .default))
        visibility = .default
        model.invalidate()
        XCTAssertThrowsError(try model.contentSnapshot(for: .watchlist, visibility: .default))

        let defaultGuard = HomeViewModel(accounts: [], contentStore: store, isLoadingAllowed: { false })
        XCTAssertThrowsError(try defaultGuard.contentSnapshot(for: .watchlist, visibility: .default))
    }

    func testEveryProviderFeedUsesNativeIDsAndInterleavesInHomeAndBrowse() async throws {
        for kind in [ProviderKind.plex, .jellyfin, .emby] {
            let provider = MultiSourceProvider(kind: kind)
            let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
            let feeds: [HomeContentSource.Feed] = [
                .collection("collection"), .playlist("playlist"), .library(.movie),
                .recommendation(sectionID: "shelf", kind: .movie),
                .server(.init(id: "server-shelf", kind: .recommendations, libraryID: "movies"))
            ]
            let sources = feeds.map {
                HomeContentSource(feed: $0, accountID: "account", serverUserID: "viewer", libraryID: "movies", title: "Source")
            }
            let definition = CollectionSection(id: "combined", sources: sources)
            let visibility = settings(definition)
            let content = await HomeAggregator().unmergedContent(
                from: [account], perLibraryLimit: 20, visibility: visibility
            )
            let row = try XCTUnwrap(content.collectionRows.first)
            XCTAssertNil(row.failure)
            XCTAssertEqual(Array(row.items.prefix(5)).map(\.id),
                           ["collection-0", "playlist-0", "library-0", "recommendation-0", "server-0"])
            XCTAssertEqual(row.items.count, 20)
            XCTAssertTrue(row.hasMore)
            let browser = HomeRowBrowseFactory.make(
                .init(choice: .init(collectionSection: definition), source: .library(row.row)),
                accounts: [account], visibility: visibility, isCurrent: { true }
            )
            await browser.load()
            XCTAssertNil(browser.error)
            XCTAssertFalse(browser.hasMore)
            XCTAssertEqual(browser.items.count, 40)
            XCTAssertEqual(Array(browser.items.prefix(20)), row.items)
            let calls = await provider.calls
            XCTAssertTrue(calls.contains("recommendation:native-shelf"))
            XCTAssertTrue(calls.contains("collection:collection"))
            XCTAssertTrue(calls.contains("playlist:playlist"))
        }
    }

    func testSnapshotFeedsStayStableForPagingAndRefreshFromCurrentHomeContent() async throws {
        let provider = MultiSourceProvider()
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let counter = SnapshotCounter()
        let session = HomeContentPageLoader.Session(accounts: [account], visibility: .default) { _ in
            await counter.snapshot()
        }
        let first = try await session.load(.init(home: .watchlist), start: 0, limit: 2)
        let next = try await session.load(.init(home: .watchlist), start: 2, limit: 2)
        XCTAssertEqual(first.items.map(\.id), ["saved-0", "saved-1"])
        XCTAssertEqual(next.items.map(\.id), ["saved-2", "saved-3"])
        let count = await counter.count
        XCTAssertEqual(count, 1)

        let definition = CollectionSection(sources: [.init(home: .watchlist)])
        var row = HomeCollectionRow(definition: definition, items: first.items)
        row.sourceItems = [definition.sources[0]: first.items]
        let updated = MediaItem(id: "new-save", title: "New saved title", kind: .movie)
        let presentation = HomePresentationRow.resolve(
            rows: [], content: .init(watchlist: [updated], collectionRows: [row]), visibility: settings(definition)
        )
        guard case let .library(current) = presentation.first?.source else { return XCTFail("Missing custom row") }
        XCTAssertEqual(current.section.items, [updated])
    }

    func testCustomRowsSettleOnlyTheirOwnFeedsAndRefreshWithNewMedia() async throws {
        let held = AsyncStream<Void>.makeStream()
        let heldCollection = AsyncStream<Void>.makeStream()
        let provider = MultiSourceProvider(latestGate: held.stream, collectionGate: heldCollection.stream)
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let single = CollectionSection(id: "single", sources: [.init(home: .watchlist)])
        let mixed = CollectionSection(id: "mixed", sources: [.init(home: .watchlist), .init(home: .recentlyAdded)])
        let server = CollectionSection(id: "server", sources: [
            .init(feed: .collection("blocked"), accountID: "account", serverUserID: "viewer", title: "Collection")
        ])
        let rows = [server, mixed, single]
        let visibility = HomeLibraryVisibility(
            rowCustomization: .init(defaults: .custom, order: rows.map(\.rowID), shown: Set(rows.map(\.rowID))),
            collectionSections: rows
        )
        let model = HomeViewModel(accounts: [account], contentStore: InMemoryHomeContentStore(), currentVisibility: { visibility })
        let load = Task { await model.load() }
        defer { held.continuation.finish(); heldCollection.continuation.finish(); load.cancel() }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            model.state.value?.collectionRows.first { $0.definition.id == single.id }?.isLoading == false
        }, object: nil)
        await fulfillment(of: [ready], timeout: 4)
        func presented() throws -> [HomeLibrarySectionGroup.Row] {
            HomePresentationRow.resolve(rows: [], content: try XCTUnwrap(model.state.value), visibility: visibility)
                .compactMap { if case let .library(row) = $0.source { row } else { nil } }
        }
        let early = try presented()
        XCTAssertEqual(early.map(\.id), rows.map(\.rowID.presentationID))
        XCTAssertTrue(early.prefix(2).allSatisfy { $0.isLoading && $0.section.items.isEmpty })
        XCTAssertEqual(early.last?.section.items.map(\.id), ["saved-0"])
        held.continuation.finish()
        heldCollection.continuation.finish()
        await load.value
        func mixedPreview() throws -> [String] {
            try XCTUnwrap(presented().first { $0.id == mixed.rowID.presentationID }).section.items.prefix(2).map(\.id)
        }
        XCTAssertEqual(try mixedPreview(), ["saved-0", "latest-0"])
        await provider.addNewMovie()
        await model.load(showLoadingState: false)
        XCTAssertEqual(try mixedPreview(), ["saved-0", "new-movie"])
    }

    func testRecentlyAddedSourceBrowsesBeyondHomePreviewEvenWhenNativeRowIsHidden() async throws {
        let provider = MultiSourceProvider()
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let definition = CollectionSection(sources: [.init(home: .recentlyAdded)])
        let visibility = settings(definition)
        let content = await HomeAggregator().unmergedContent(from: [account], visibility: visibility)
        let row = try XCTUnwrap(content.collectionRows.first)
        XCTAssertNil(row.failure)
        XCTAssertEqual(row.items.count, 20)
        XCTAssertTrue(row.hasMore)
        let browser = HomeRowBrowseFactory.make(
            .init(choice: .init(collectionSection: definition), source: .library(row.row)),
            accounts: [account], visibility: visibility, homeSnapshot: { _ in [] }, isCurrent: { true }
        )
        for _ in 0..<10 where browser.hasMore { await browser.load() }
        XCTAssertNil(browser.error)
        XCTAssertFalse(browser.hasMore)
        XCTAssertEqual(browser.items.count, 180)
    }

    func testUnavailableViewerAndDisabledLibrariesNeverDispatchRequests() async throws {
        let provider = MultiSourceProvider()
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        for viewer in ["viewer", "another"] {
            var visibility = HomeLibraryVisibility.default
            if viewer == "viewer" { visibility.setEnabled(false, for: "account:movies") }
            let source = HomeContentSource(
                feed: .playlist("playlist"), accountID: "account", serverUserID: viewer, libraryID: "movies", title: "Playlist"
            )
            do {
                _ = try await HomeContentPageLoader.load(
                    source, start: 0, limit: 5, accounts: [account], visibility: visibility,
                    homeSnapshot: { _ in XCTFail("Must not use another feed"); return [] }
                )
                XCTFail("Unavailable source must fail")
            } catch { XCTAssertEqual(error as? AppError, .notFound) }
        }
        let calls = await provider.calls
        XCTAssertTrue(calls.isEmpty)
    }

    func testPreviewDoesNotWaitForAnEarlierFullInventorySort() async throws {
        let held = AsyncStream<Void>.makeStream()
        let provider = MultiSourceProvider(memberCount: 237, collectionGate: held.stream)
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let sorted = CollectionSection(id: "sorted", sources: [
            .init(feed: .collection("slow"), accountID: "account", serverUserID: "viewer", title: "Collection")
        ], query: .init(sort: .init(field: .name, direction: .descending)))
        let preview = CollectionSection(id: "preview", sources: [
            .init(feed: .playlist("ready"), accountID: "account", serverUserID: "viewer", title: "Playlist")
        ])
        let order = [sorted.rowID, preview.rowID]
        let visibility = HomeLibraryVisibility(
            rowCustomization: .init(defaults: .custom, order: order, shown: Set(order)),
            collectionSections: [sorted, preview]
        )
        let model = HomeViewModel(accounts: [account], contentStore: InMemoryHomeContentStore(), currentVisibility: { visibility })
        let load = Task { await model.load() }
        defer { held.continuation.finish(); load.cancel() }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            model.state.value?.collectionRows.last?.items.first?.id == "playlist-0"
        }, object: nil)
        await fulfillment(of: [ready], timeout: 4)
        let early = try XCTUnwrap(model.state.value?.collectionRows)
        XCTAssertEqual(early.map(\.definition.rowID), order)
        XCTAssertTrue(early[0].isLoading)
        XCTAssertTrue(early[0].items.isEmpty)
        held.continuation.finish()
        await load.value
        XCTAssertEqual(model.state.value?.collectionRows.first?.items.first?.id, "collection-236")
        XCTAssertEqual(model.state.value?.collectionRows.last?.items, early.last?.items)
    }

    func testSortedPlaylistCanFinishBeforeEarlierLibrarySortWithoutReorderingRows() async throws {
        let provider = MultiSourceProvider(memberCount: 35)
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let sections = [HomeContentSource.Feed.library(.movie), .playlist("list")].map { feed in
            CollectionSection(sources: [
                .init(feed: feed, accountID: "account", serverUserID: "viewer", libraryID: "movies", title: "Source")
            ], query: .init(sort: .default))
        }
        let order = sections.map(\.rowID)
        let visibility = HomeLibraryVisibility(
            rowCustomization: .init(defaults: .custom, order: order, shown: Set(order)), collectionSections: sections
        )
        let result = await HomeAggregator().unmergedContent(from: [account], visibility: visibility)
        XCTAssertEqual(result.collectionRows.map(\.definition.rowID), order)
        XCTAssertEqual(result.collectionRows.map { $0.items.first?.id }, ["library-0", "playlist-0"])
        let calls = await provider.calls
        XCTAssertLessThan(try XCTUnwrap(calls.firstIndex(of: "playlist:list")), try XCTUnwrap(calls.firstIndex(of: "library:movies")))
    }

    func testColdSectionPreviewsRespectCurrentViewerAndRowPlan() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = MultiSourceProvider()
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let library = AggregatedLibrary(library: .init(id: "movies", title: "Movies", kind: .movie), account: account.account)
        let server = HomeServerRowDefinition(accountID: "account", serverName: "Fixture", providerKind: provider.kind,
            section: .init(id: "shelf", kind: .recommendations, libraryID: "movies"))
        let row = CollectionSection(sources: [
            .init(feed: .playlist("list"), accountID: "account", serverUserID: "viewer", libraryID: "movies", title: "Playlist")
        ])
        let order: [HomeRowID] = [.library(library.key, kind: .recentlyAdded), server.id, row.rowID]
        let visibility = HomeLibraryVisibility(
            rowCustomization: .init(defaults: .custom, order: order, shown: Set(order), serverRows: [server]),
            collectionSections: [row]
        )
        let items = ["first", "second"].map { MediaItem(id: $0, title: $0, kind: .movie).taggingSource("account") }
        let saved = root.appendingPathComponent("saved")
        let cold = root.appendingPathComponent("cold")
        HomeContentStore(directory: saved, maxItemsPerRow: 1).save(.init(
            libraries: [library],
            librarySections: [.init(library: library, sections: [.recentlyAdded(in: library.library, items: items)])],
            serverRows: [.init(definition: server, items: items, browseID: "native")],
            collectionRows: [.init(definition: row, items: items)]
        ), previewScope: .init(accounts: [account], visibility: visibility))
        try FileManager.default.copyItem(at: saved, to: cold)
        let store = HomeContentStore(directory: cold)
        await HomeContentPrewarmer.shared.prepare { store }
        func restored(_ settings: HomeLibraryVisibility, as viewer: ResolvedAccount) throws -> HomeViewModel.Content {
            let model = HomeViewModel(accounts: [viewer], layoutStore: InMemoryHomeLayoutStore(),
                                      contentStore: store, currentVisibility: { settings })
            defer { model.invalidate() }
            return try XCTUnwrap(model.state.value)
        }
        let content = try restored(visibility, as: account)
        XCTAssertEqual(content.librarySections.first?.sections.first?.items.map(\.id), ["first"])
        XCTAssertEqual(content.serverRows.first?.browseID, "native")
        XCTAssertEqual(content.collectionRows.first?.items.map(\.id), ["first"])
        XCTAssertTrue(content.collectionRows.first?.hasMore == true)
        XCTAssertTrue(content.serverRows.first?.hasMore == true)
        let changed = ResolvedAccount(account: account.account, provider: provider, credentialRevision: .init())
        XCTAssertNil(store.launchRows(accounts: [changed], visibility: visibility))
        var edited = visibility
        edited.collectionSections[0].query = .init(sort: .default)
        edited.rowCustomization?.setVisible(false, for: server.id)
        let replanned = try restored(edited, as: account)
        XCTAssertTrue(replanned.serverRows.isEmpty)
        XCTAssertTrue(replanned.collectionRows.flatMap(\.items).isEmpty)
        edited = visibility
        edited.setEnabled(false, for: library.key)
        let disabled = try restored(edited, as: account)
        XCTAssertTrue(disabled.librarySections.isEmpty && disabled.serverRows.isEmpty && disabled.collectionRows.isEmpty)
    }

    func testHiddenWatchedPrefixDoesNotCrowdOutRecentPreviews() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = MultiSourceProvider()
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let library = AggregatedLibrary(library: .init(id: "movies", title: "Movies", kind: .movie), account: account.account)
        let server = HomeServerRowDefinition(accountID: "account", serverName: "Fixture", providerKind: provider.kind,
            section: .init(id: "recent", kind: .recentlyAdded, libraryID: "movies"))
        let order: [HomeRowID] = [.library(library.key, kind: .recentlyAdded), server.id]
        var visibility = HomeLibraryVisibility(
            rowCustomization: .init(defaults: .custom, order: order, shown: Set(order), serverRows: [server])
        )
        visibility.hideWatchedRecentlyAdded = true
        let items = (0..<51).map { index in
            var item = MediaItem(id: "\(index)", title: "Movie", kind: .movie)
            item.isPlayed = index < 30
            return item.taggingSource("account")
        }
        let store = HomeContentStore(directory: directory)
        store.save(.init(
            libraries: [library],
            librarySections: [.init(library: library, sections: [.recentlyAdded(in: library.library, items: items)])],
            serverRows: [.init(definition: server, items: items)]
        ), previewScope: .init(accounts: [account], visibility: visibility))
        let model = HomeViewModel(accounts: [account], layoutStore: InMemoryHomeLayoutStore(),
                                  contentStore: store, currentVisibility: { visibility })
        defer { model.invalidate() }
        let content = try XCTUnwrap(model.state.value)
        let rows = model.presentationRows(rows: [], content: content, visibility: visibility)
        XCTAssertEqual(rows.filter { order.contains($0.id) }.map(\.id), order)
        for row in rows where order.contains(row.id) {
            guard case let .library(preview) = row.source else { return XCTFail("Missing recent preview") }
            XCTAssertEqual(preview.section.items.map(\.id), (30..<50).map(String.init))
            XCTAssertTrue(preview.section.hasMore)
        }
    }

    func testPartialOutageNeverRestoresConfirmedEmptySource() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = MultiSourceProvider(memberCount: 0, collectionFailure: .serverUnreachable)
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let failed = HomeContentSource(feed: .collection("list"), accountID: "account", serverUserID: "viewer", title: "Collection")
        let empty = HomeContentSource(feed: .playlist("list"), accountID: "account", serverUserID: "viewer", title: "Playlist")
        let row = CollectionSection(sources: [failed, empty])
        let visibility = settings(row)
        let items = ["unavailable", "removed"].map { MediaItem(id: $0, title: $0, kind: .movie).taggingSource("account") }
        var prior = HomeCollectionRow(definition: row, items: items)
        prior.sourceItems = [failed: [items[0]], empty: [items[1]]]
        let snapshot = HomeViewModel.Content(collectionRows: [prior])
        let disk = HomeContentStore(directory: directory)
        disk.save(snapshot, previewScope: .init(accounts: [account], visibility: visibility))
        for store in [disk, InMemoryHomeContentStore(snapshot)] as [any HomeContentStoring] {
            let model = HomeViewModel(accounts: [account], layoutStore: InMemoryHomeLayoutStore(),
                                      contentStore: store, currentVisibility: { visibility })
            defer { model.invalidate() }
            XCTAssertEqual(model.state.value?.collectionRows.first?.items.count, 2)
            await model.load()
            let refreshed = try XCTUnwrap(model.state.value?.collectionRows.first)
            XCTAssertEqual(refreshed.failure, .serverUnreachable)
            XCTAssertEqual(refreshed.items.map(\.id), store is HomeContentStore ? [] : ["unavailable"])
        }
    }

    func testCustomOnlyPreviewClearsOnLiveEmptyOrLostAccessButNotAnOutage() async throws {
        for failure in [nil, .serverUnreachable, .notFound, .accessRestricted] as [AppError?] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = HomeContentStore(directory: directory)
            let provider = MultiSourceProvider(memberCount: 0, collectionFailure: failure)
            let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
            let row = CollectionSection(sources: [
                .init(feed: .collection("list"), accountID: "account", serverUserID: "viewer", title: "Collection")
            ])
            let visibility = settings(row)
            let item = MediaItem(id: "old", title: "Old", kind: .movie).taggingSource("account")
            store.save(.init(collectionRows: [.init(definition: row, items: [item])]),
                       previewScope: .init(accounts: [account], visibility: visibility))
            let model = HomeViewModel(accounts: [account], layoutStore: InMemoryHomeLayoutStore(), contentStore: store,
                                      currentVisibility: { visibility })
            defer { model.invalidate() }
            XCTAssertEqual(model.state.value?.collectionRows.first?.items.first?.id, "old")
            let browser = model.browseRow(.init(
                choice: HomeRowChoice(collectionSection: row),
                source: .library(try XCTUnwrap(model.state.value?.collectionRows.first).row)
            ))
            XCTAssertEqual(browser.items.map(\.id), ["old"])
            await model.load()
            let refreshed = try XCTUnwrap(model.state.value?.collectionRows.first)
            XCTAssertEqual(refreshed.failure, failure)
            XCTAssertEqual(refreshed.items.map(\.id), failure == .serverUnreachable ? ["old"] : [])
            XCTAssertEqual(browser.items.map(\.id), refreshed.items.map(\.id))
            store.save(.init(collectionRows: [refreshed]), previewScope: .init(accounts: [account], visibility: visibility))
            let reopened = store.launchRows(accounts: [account], visibility: visibility)
            XCTAssertEqual(reopened?.collectionRows.first?.items.map(\.id) ?? [], refreshed.items.map(\.id))
        }
    }

    func testSameCollectionSelectedByTwoRowsReusesPreviewPages() async throws {
        let provider = MultiSourceProvider()
        let account = ResolvedAccount(account: .init(id: "account", from: provider.session), provider: provider)
        let source = HomeContentSource(
            feed: .collection("collection"), accountID: "account", serverUserID: "viewer", libraryID: "movies", title: "Collection"
        )
        let first = CollectionSection(id: "first", sources: [source])
        let second = CollectionSection(id: "second", sources: [source])
        var visibility = settings(first)
        visibility.collectionSections.append(second)
        visibility.rowCustomization?.setVisible(true, for: second.rowID)
        let content = await HomeAggregator().unmergedContent(from: [account], visibility: visibility)
        XCTAssertEqual(content.collectionRows.count, 2)
        XCTAssertEqual(content.collectionRows[0].items, content.collectionRows[1].items)
        let calls = await provider.calls
        XCTAssertEqual(calls.filter { $0 == "collection:collection" }.count, 1)
    }

    func testCustomHistoryRetainsDisabledLibraryItemsAndRecentlyAddedKeepsBrowseAffordance() throws {
        let history = HomeContentSource(home: .continueWatching)
        let definition = CollectionSection(sources: [history])
        var visibility = settings(definition)
        visibility.setEnabled(false, for: "account:movies")
        let item = MediaItem(id: "history", title: "History", kind: .movie, sourceAccountID: "account", libraryID: "movies")
        var row = HomeCollectionRow(definition: definition, items: [item])
        row.sourceItems = [history: [item]]
        let resolved = HomePresentationRow.resolve(
            rows: [], content: .init(continueWatching: [item], collectionRows: [row]), visibility: visibility
        )
        guard case let .library(current) = resolved.first?.source else { return XCTFail("Missing history row") }
        XCTAssertEqual(current.section.items, [item])

        let recent = HomeContentSource(home: .recentlyAdded)
        let recentDefinition = CollectionSection(sources: [recent])
        let candidates = (0..<21).map { MediaItem(id: "\($0)", title: "Title \($0)", kind: .movie) }
        var recentRow = HomeCollectionRow(definition: recentDefinition, items: Array(candidates.prefix(20)))
        recentRow.sourceItems = [recent: candidates]
        let recentResolved = HomePresentationRow.resolve(
            rows: [], content: .init(latest: Array(candidates.prefix(20)), collectionRows: [recentRow],
                                    recentlyAddedCandidates: candidates), visibility: settings(recentDefinition)
        )
        guard case let .library(currentRecent) = recentResolved.first?.source else { return XCTFail("Missing recent row") }
        XCTAssertEqual(currentRecent.section.items.count, 20)
        XCTAssertTrue(currentRecent.section.hasMore)
    }

    private func settings(_ row: CollectionSection) -> HomeLibraryVisibility {
        .init(rowCustomization: .init(defaults: .custom, order: [row.rowID], shown: [row.rowID]), collectionSections: [row])
    }
}

private actor SnapshotCounter {
    var count = 0
    func snapshot() -> [MediaItem] {
        count += 1
        return (0..<5).map { .init(id: "saved-\($0)", title: "Saved \($0)", kind: .movie) }
    }
}

private actor MultiSourceProvider: HomeLibraryRecentInventoryProviding, WatchlistProviding {
    nonisolated let kind: ProviderKind
    nonisolated let session: UserSession
    var calls: [String] = []
    var discoveredScopes: [UUID?] = []
    let catalogDelay: Duration
    let memberCount: Int
    let latestGate: AsyncStream<Void>?
    let collectionGate: AsyncStream<Void>?
    let collectionFailure: AppError?
    private var newMovie: [MediaItem] = []
    var catalogWaiters: [CheckedContinuation<Void, Never>] = []

    init(kind: ProviderKind = .jellyfin, catalogDelay: Duration = .zero, memberCount: Int = 8,
         latestGate: AsyncStream<Void>? = nil, collectionGate: AsyncStream<Void>? = nil, collectionFailure: AppError? = nil) {
        self.kind = kind
        self.catalogDelay = catalogDelay
        self.memberCount = memberCount
        self.latestGate = latestGate
        self.collectionGate = collectionGate
        self.collectionFailure = collectionFailure
        session = .init(
            server: .init(id: "server", name: "Fixture", baseURL: URL(string: "https://fixture.invalid")!, provider: kind),
            userID: "viewer", userName: "Viewer", deviceID: "device", accessToken: "fixture"
        )
    }
    private func items(_ prefix: String, count: Int? = nil) -> [MediaItem] {
        (0..<(count ?? memberCount)).map { MediaItem(id: "\(prefix)-\($0)", title: "\(prefix) \($0)", kind: .movie, libraryID: "movies") }
    }
    private func page(_ prefix: String, request: PageRequest) -> MediaPage {
        let all = items(prefix)
        return .init(items: Array(all.dropFirst(request.startIndex).prefix(request.limit)),
                     startIndex: request.startIndex, totalCount: all.count)
    }
    func libraryRecentInventory(in libraryID: String, kind: MediaItemKind) async throws -> HomeRowInventory {
        calls.append("inventory")
        return HomeRowInventory(items("native"))
    }
    func collectionMembers(of collectionID: String, page request: PageRequest) async throws -> MediaPage {
        calls.append("collection:\(collectionID)")
        if let collectionFailure { throw collectionFailure }
        if let collectionGate { for await _ in collectionGate {} }
        return page("collection", request: request)
    }
    func videoPlaylistMembers(of playlistID: String, page request: PageRequest) async throws -> MediaPage {
        calls.append("playlist:\(playlistID)")
        return page("playlist", request: request)
    }
    func items(in containerID: String, kind: MediaItemKind, page request: PageRequest) async throws -> MediaPage {
        calls.append("library:\(containerID)")
        return page("library", request: request)
    }
    func homeHubs(libraryID: String, kind: MediaItemKind, limit: Int, includeUnpromoted: Bool) async throws -> [LibrarySection] {
        calls.append("catalog:\(libraryID)")
        discoveredScopes.append(HomeRecommendationScope.current?.id)
        catalogWaiters.forEach { $0.resume() }
        catalogWaiters = []
        if catalogDelay > .zero { try await Task.sleep(for: catalogDelay) }
        return [
            .init(id: "shelf", title: "Recommended", items: Array(items("recommendation").prefix(limit)), browseID: "native-shelf"),
            .init(id: "second-shelf", title: "Other", items: Array(items("second").prefix(limit)), browseID: "native-second")
        ]
    }
    func waitForCatalog() async {
        if calls.contains(where: { $0.hasPrefix("catalog:") }) { return }
        await withCheckedContinuation { catalogWaiters.append($0) }
    }
    func homeRowPage(_ feed: HomeRowFeed, startIndex: Int, limit: Int) async throws -> HomeRowPage {
        switch feed {
        case let .recommendation(_, _, id, _):
            calls.append("recommendation:\(id)")
            return .prefix(items("recommendation"), startIndex: startIndex, limit: limit)
        case .server:
            calls.append("server")
            return .prefix(items("server"), startIndex: startIndex, limit: limit)
        default: return try await homeRowPrefixPage(feed, startIndex: startIndex, limit: limit)
        }
    }
    func libraries() async throws -> [MediaLibrary] { [.init(id: "movies", title: "Movies", kind: .movie)] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func addNewMovie() { newMovie = [.init(id: "new-movie", title: "New movie", kind: .movie)] }
    func latest(limit: Int) async throws -> [MediaItem] {
        if let latestGate { for await _ in latestGate {} }
        return Array((newMovie + items("latest", count: 180)).prefix(limit))
    }
    func watchlist() async throws -> [MediaItem] { latestGate == nil ? [] : items("saved", count: 1) }
    func setWatchlisted(_ on: Bool, item: MediaItem) async throws { throw AppError.notFound }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    nonisolated func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

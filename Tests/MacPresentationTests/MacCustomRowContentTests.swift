import AppKit
import CoreModels
import FeatureAuthCore
import HomeBrowseKit
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacCustomRowContentTests: XCTestCase {
    private func fixture(_ kind: ProviderKind = .jellyfin) throws -> (MacLibrary, StubHTTPClient, AccountStore) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "guest", defaults: defaults)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "fixture", name: "Films", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")),
                                 provider: kind)
        let login = UserSession(server: server, userID: "viewer", userName: "Guest", deviceID: "test", accessToken: "fixture")
        let http = StubHTTPClient()
        let library = try MacLibrary(account: store.registerAuthenticatedSession(login).account, store: store, http: http,
                                     profileID: viewer.profileID, viewer: viewer)
        library.libraries = [.init(id: "films", title: "Films", kind: .movie)]
        return (library, http, store)
    }

    private func source(_ feed: HomeContentSource.Feed, in library: MacLibrary, user: String = "viewer") -> HomeContentSource {
        .init(feed: feed, accountID: library.account.id, serverUserID: user, libraryID: "films", title: "Films")
    }

    func testUpcomingCopiesAndSavedComingSoonRowsKeepDistinctMembershipAndLayouts() async throws {
        let (library, http, _) = try fixture()
        defer { library.deactivate() }
        let account = library.account.id
        let date = Date().addingTimeInterval(3600)
        let movie = UpcomingRelease(id: "digital", titleKey: "film",
                                    item: MediaItem(id: "film", title: "Film", kind: .movie).taggingSource(account),
                                    date: date, datePrecision: .dateOnly, kind: .digital, interests: [.watchlist])
        let show = UpcomingRelease(id: "weekly", titleKey: "show",
                                   item: MediaItem(id: "show", title: "Show", kind: .series).taggingSource(account),
                                   date: date, datePrecision: .dateOnly, kind: .episode, interests: [.watching])
        await library.upcoming.refresh(scope: library.releaseScope, namespace: library.viewer.namespace, isCurrent: { true }) {
            UpcomingFeedSnapshot(releases: [movie, show])
        }
        let home = library.home
        home.setUpcomingCategories([.otherEpisodes], for: .global(.upcoming))
        var draft = MacCustomRowDraft(library: library, section: nil)
        draft.section.sources = [.init(home: .upcoming)]
        draft.section.name = "  Films  "
        draft.categories = [.movies]
        draft.upcomingStyle = .landscape
        draft.section.titleLogo = .on
        try draft.save()
        let copy = try XCTUnwrap(home.visibility.upcomingCopies.first)
        XCTAssertTrue(home.visibility.collectionSections.isEmpty)
        XCTAssertTrue(MacHome.choices(for: library).contains { $0.id == copy.id })
        let rows = library.homePresentations(saved: [])
        XCTAssertEqual(rows.first { $0.id == .global(.upcoming) }?.source, .releases([show]))
        XCTAssertEqual(rows.first { $0.id == copy.id }?.source, .releases([movie]))
        let restored = MacViewer(profileID: library.profileID, defaults: library.viewer.defaults).home.visibility
        XCTAssertEqual(restored.homeRowName(for: copy.id), "Films")
        XCTAssertEqual(restored.upcomingCategories(for: copy.id), [.movies])
        XCTAssertEqual(restored.homeRowAppearance(for: copy.id), .init(style: .landscape, titleLogo: .on))
        home.setGlobalRowEnabled(false, for: .upcoming)
        XCTAssertEqual(library.homePresentations(saved: []).filter(\.id.isUpcoming).map(\.id), [copy.id])
        for (kind, expected) in [(HomeGlobalRow.comingSoon, "film"), (.upcoming, "show")] {
            let saved = CollectionSection(sources: [.init(home: kind)], cardStyle: .featured)
            try home.saveCollectionSection(saved, catalog: library.homeCatalog)
            var edit = MacCustomRowDraft(library: library, section: saved)
            edit.section.name = expected
            try edit.save()
            let result = try await library.customRowPage(for: edit.section, limit: 6)
            XCTAssertEqual(result.items.map(\.id), [expected])
            XCTAssertEqual(home.visibility.collectionSections.last?.cardStyle, .featured)
        }
        library.upcoming.hide(movie)
        XCTAssertTrue(library.homeReleases.comingSoon.isEmpty)
        library.upcoming.undoHide()
        XCTAssertEqual(library.homeReleases.comingSoon, [movie])
        XCTAssertTrue(http.sentPaths.isEmpty)
        library.deactivate()
        XCTAssertTrue(library.homeReleases.upcoming.isEmpty)
        XCTAssertFalse(draft.canSave)
    }

    func testSelectedEmptyAndMissingRowsStayEditableAndDismissalDoesNotHideFailures() async throws {
        let (library, http, _) = try fixture()
        defer { library.deactivate() }
        library.loaded = true
        let home = library.home
        let entry = try XCTUnwrap(library.homeLibraries.first)
        let id = HomeRowID.library(entry.key, kind: .recentlyAdded)
        home.useRowDefaults(.combined)
        try home.setHomeSectionVisible(true, id: id, catalog: library.homeCatalog)
        http.stub(pathSuffix: "/Users/viewer/Items/Latest", json: "[]")
        await library.shelves.load(library.shelfRequests(discovering: false), for: library)
        XCTAssertEqual(library.homeIssues.first { $0.id == id }?.reason, .empty)
        home.setEmptyHomeRowDismissed(true, id: id)
        XCTAssertFalse(library.homePresentations(saved: []).contains { $0.id == id })
        XCTAssertTrue(MacHome.choices(for: library).contains { $0.id == id })
        library.libraries = []
        XCTAssertEqual(library.homeIssues.first { $0.id == id }?.reason, .sourceUnavailable)
        XCTAssertTrue(library.homePresentations(saved: []).contains { $0.id == id })
        XCTAssertTrue(MacHome.choices(for: library).contains { $0.id == id })
        home.setEnabled(false, for: entry.key)
        XCTAssertFalse(library.homeIssues.contains { $0.id == id })
    }

    func testHeroCollectionsRespectViewerAndDisabledLibraryAndKidsCannotEnableDiscovery() async throws {
        let (library, http, _) = try fixture(.emby)
        defer { library.deactivate() }
        let selection = try XCTUnwrap(source(.collection("box"), in: library).collection)
        library.hero.settings.collections = [selection]
        library.hero.settings.sources = [.collection]
        library.hero.settings.setEnabled(.featured, enabled: true)
        library.hero.setDiscoveryPolicy { false }
        XCTAssertFalse(library.macFeaturedSources.contains(.featured))
        XCTAssertFalse(library.hero.effectiveSettings.isEnabled(.featured))
        XCTAssertFalse(library.awaitingHeroFeeds)
        http.stub(pathSuffix: "/Users/viewer/Items", requiring: [.init(name: "ParentId", value: "box")],
                  json: #"{"Items":[{"Id":"film","Name":"Film","Type":"Movie","BackdropImageTags":["wide"]}],"TotalRecordCount":1}"#)
        let request = try XCTUnwrap(MacHeroSourceRequest(library))
        let result = await library.heroSourceContent(request) { _, _ in XCTFail("Kids discovery"); return [] }
        XCTAssertEqual(result?.items.map(\.id), ["film"])
        XCTAssertEqual(result?.items.first?.sourceAccountID, library.account.id)
        library.home.setEnabled(false, for: try XCTUnwrap(selection.libraryKey))
        let stale = await library.heroSourceContent(request)
        XCTAssertNil(stale)
        let hidden = await library.heroSourceContent(try XCTUnwrap(MacHeroSourceRequest(library)))
        XCTAssertTrue(hidden?.items.isEmpty == true)
        XCTAssertEqual(http.sentPaths.count, 1)
    }

    func testDiscoveryNeverTreatsAnExternalIDAsAProviderItemAndRechecksKidsAfterLoading() async throws {
        let (library, http, _) = try fixture()
        defer { library.deactivate() }
        library.hero.settings.sources = []
        library.hero.settings.setEnabled(.featured, enabled: true)
        let request = try XCTUnwrap(MacHeroSourceRequest(library))
        var title = MediaItem(id: "1", title: "Catalog", kind: .movie, backdropURL: library.account.server.baseURL)
        title.discoverySources = [.tmdb]
        let result = await library.heroSourceContent(request) { [title] _, _ in [title] }
        let item = try XCTUnwrap(result?.items.first)
        XCTAssertNil(item.sourceAccountID)
        XCTAssertFalse(item.locallyValidatedPlayableSource)
        let detail = try await library.detail(for: item)
        XCTAssertEqual(detail, item)
        XCTAssertFalse(library.canToggleFavorite(item))
        let retired = await library.heroSourceContent(request) { [title] _, _ in
            await MainActor.run { library.hero.setDiscoveryPolicy { false } }
            return [title]
        }
        XCTAssertNil(retired)
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    func testExposurePreparationKeepsThisSessionStableAndRotatesNextSessionOnlyInSameProfile() async throws {
        let (library, _, _) = try fixture()
        defer { library.deactivate() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        library.feeds.cacheDirectory = directory
        await library.feeds.prepareExposureHistory(in: library)
        let item = MediaItem(id: "saved", title: "Saved", kind: .movie).taggingSource(library.account.id)
        await library.feeds.recordExposure(item)
        XCTAssertNil(library.feeds.heroFreshness?.history.lastSeenAt(for: item))
        let seed = library.feeds.heroFreshness?.sessionSeed
        XCTAssertTrue(library.feeds.heroRefresh.requestIfDue(at: .now.addingTimeInterval(601)))
        await library.feeds.prepareExposureHistory(in: library)
        XCTAssertEqual(library.feeds.heroFreshness?.sessionSeed, seed)
        XCTAssertNotNil(library.feeds.heroFreshness?.history.lastSeenAt(for: item))
        let next = MacHomeFeeds()
        next.cacheDirectory = directory
        await next.prepareExposureHistory(in: library)
        XCTAssertNotNil(next.heroFreshness?.history.lastSeenAt(for: item))
        let other = HomeContentStore(namespace: "other", directory: directory)
        XCTAssertNil(other.loadHeroExposureHistory().lastSeenAt(for: item))
    }

    func testHiddenGlobalFeedsLoadForDraftThenShareSavedHomeSnapshots() async throws {
        let (library, http, _) = try fixture()
        defer { library.deactivate() }
        library.hero.settings.isEnabled = false
        let home = library.home
        for kind in [HomeGlobalRow.continueWatching, .recentlyAdded, .watchlist] {
            home.setGlobalRowEnabled(false, for: kind)
        }
        http.stub(pathSuffix: "/Users/viewer/Views", json: #"{"Items":[{"Id":"films","Name":"Films","CollectionType":"movies"}]}"#)
        http.stub(pathSuffix: "/Users/viewer/Items/Resume", json: """
        {"Items":[{"Id":"resume","Name":"Continue","Type":"Movie","RunTimeTicks":36000000000,
                   "UserData":{"PlaybackPositionTicks":18000000000,"PlayedPercentage":50,"Played":false}}],"TotalRecordCount":1}
        """)
        http.stub(pathSuffix: "/Shows/NextUp", json: #"{"Items":[]}"#)
        http.stub(pathSuffix: "/Users/viewer/Items/Latest", json: #"[{"Id":"new","Name":"New","Type":"Movie"}]"#)
        http.stub(pathSuffix: "/Users/viewer/Items", requiring: [.init(name: "Filters", value: "IsFavorite")],
                  json: #"{"Items":[{"Id":"saved","Name":"Saved","Type":"Movie"}],"TotalRecordCount":1}"#)
        http.stub(pathSuffix: "/Users/viewer/Items", json: #"{"Items":[],"TotalRecordCount":0}"#)
        let section = CollectionSection(sources: [.init(home: .continueWatching), .init(home: .recentlyAdded), .init(home: .watchlist)])
        let draft = try await library.customRowPage(for: section, limit: 3)
        XCTAssertEqual(draft.items.map(\.id), ["resume", "new", "saved"])
        XCTAssertFalse(draft.partial)
        XCTAssertTrue(library.continuing.isEmpty && library.recent.isEmpty)

        let catalog = HomeSectionCatalog(libraries: library.homeLibraries)
        try home.saveCollectionSection(section, catalog: catalog)
        XCTAssertTrue(library.homeRequest.history && library.homeRequest.recent)
        await library.refresh()
        XCTAssertNil(library.failure)
        XCTAssertEqual(library.continuing.map(\.id), ["resume"])
        XCTAssertEqual(library.recent.map(\.id), ["new"])
        let count = http.sentPaths.count
        let page = try await library.customRowPage(for: section, limit: 3)
        XCTAssertEqual(page.items.map(\.id), draft.items.map(\.id))
        XCTAssertEqual(http.sentPaths.count, count)

        try home.setHomeSectionVisible(false, id: section.rowID, catalog: catalog)
        XCTAssertFalse(library.homeRequest.history || library.homeRequest.recent)
    }

    func testLibraryCollectionPlaylistAndRecommendationInterleaveWithinViewer() async throws {
        let (library, http, _) = try fixture(.emby)
        defer { library.deactivate() }
        for id in ["films", "box"] {
            http.stub(pathSuffix: "/Users/viewer/Items", requiring: [.init(name: "ParentId", value: id)],
                      json: #"{"Items":[{"Id":"\#(id)","Name":"\#(id)","Type":"Movie"}],"TotalRecordCount":1}"#)
        }
        http.stub(pathSuffix: "/Playlists/list/Items", json: #"{"Items":[{"Id":"video","Name":"Video","Type":"Movie"}],"TotalRecordCount":1}"#)
        http.stub(pathSuffix: "/Movies/Recommendations", json: """
        [{"RecommendationType":"SimilarToLikedItem","BaselineItemName":"North","Items":[{"Id":"pick","Name":"Pick","Type":"Movie"}]}]
        """)
        let feeds: [HomeContentSource.Feed] = [
            .library(.movie), .collection("box"), .playlist("list"),
            .recommendation(sectionID: "recommendation:SimilarToLikedItem:0", kind: .movie)
        ]
        let section = CollectionSection(sources: feeds.map { source($0, in: library) })
        let pager = try library.customRowPager(for: section)
        let first = try await pager.loadNext(limit: 2)
        XCTAssertEqual(first.items.map(\.id), ["films", "box"])
        XCTAssertTrue(first.hasMore)
        let next = try await pager.loadNext(limit: 2)
        XCTAssertEqual(next.items.map(\.id), ["films", "box", "video", "pick"])
        XCTAssertTrue(next.items.allSatisfy { $0.sourceAccountID == library.account.id && $0.libraryID == "films" })
        XCTAssertFalse(next.hasMore || next.partial)
        XCTAssertEqual(http.sentPaths.count, 4)
    }

    func testSavedQueryFiltersAndSortsBeforePagingAndRechecksCredentials() async throws {
        let (library, http, store) = try fixture(.plex)
        defer { library.deactivate() }
        http.stub(pathSuffix: "/playlists/42/items", json: """
        {"MediaContainer":{"size":3,"totalSize":3,"Metadata":[
            {"ratingKey":"1","type":"movie","title":"Zulu"},
            {"ratingKey":"2","type":"episode","title":"Bravo"},
            {"ratingKey":"3","type":"movie","title":"Alpha"}]}}
        """)
        let section = CollectionSection(sources: [source(.playlist("42"), in: library)],
                                        query: .init(sort: .init(field: .name, direction: .ascending), media: .movies))
        let pager = try library.customRowPager(for: section)
        let first = try await pager.loadNext(limit: 1)
        XCTAssertEqual(first.items.map(\.title), ["Alpha"])
        XCTAssertTrue(first.hasMore)
        let next = try await pager.loadNext(limit: 1)
        XCTAssertEqual(next.items.map(\.title), ["Alpha", "Zulu"])
        XCTAssertFalse(next.hasMore)
        XCTAssertEqual(http.sentPaths.count, 1)
        try store.remove(id: library.account.id)
        do {
            _ = try await pager.loadNext(limit: 1)
            XCTFail("A cached sort outlived its credentials")
        } catch AppError.unauthorized {}
    }

    func testUnavailableAndFailedSourcesAreNotSuccessfulEmptyRows() async throws {
        let (library, http, _) = try fixture()
        defer { library.deactivate() }
        let other = source(.library(.movie), in: library, user: "other")
        let unsupported = CollectionSection(sources: [other])
        var unavailable = MacCustomRowDraft(library: library, section: nil)
        unavailable.section = unsupported
        XCTAssertFalse(unavailable.canSave)
        XCTAssertThrowsError(try library.customRowPager(for: unsupported))
        XCTAssertTrue(http.sentPaths.isEmpty)
        let missing = source(.playlist("missing"), in: library)
        do {
            _ = try await library.customRowPage(for: .init(sources: [missing]), limit: 5)
            XCTFail("A missing playlist is not an empty playlist")
        } catch AppError.notFound {}
        let current = source(.library(.movie), in: library)
        http.stub(pathSuffix: "/Users/viewer/Items", json: #"{"Items":[{"Id":"film","Name":"Film","Type":"Movie"}],"TotalRecordCount":1}"#)
        let section = CollectionSection(sources: [other, current, missing])
        let page = try await library.customRowPage(for: section, limit: 6)
        XCTAssertEqual(page.items.map(\.id), ["film"])
        XCTAssertTrue(page.partial)
        XCTAssertEqual(http.sentPaths.filter { $0 == "/Users/viewer/Items" }.count, 1)
        library.home.setEnabled(false, for: "\(library.account.id):films")
        XCTAssertThrowsError(try library.customRowPager(for: section))
    }

    func testRefreshAndCancellationInvalidateBufferedResults() async throws {
        let (library, _, _) = try fixture()
        defer { library.deactivate() }
        library.continuing = ["one", "two"].map {
            MediaItem(id: $0, title: $0, kind: .movie).taggingSource(library.account.id)
        }
        let section = CollectionSection(sources: [.init(home: .continueWatching)])
        let pager = try library.customRowPager(for: section)
        let first = try await pager.loadNext(limit: 1)
        XCTAssertTrue(first.hasMore)
        let cancelled = Task { try await pager.loadNext(limit: 1) }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Cancellation published a page")
        } catch is CancellationError {}
        library.revision = UUID()
        do {
            _ = try await pager.loadNext(limit: 1)
            XCTFail("A refreshed Home reused the previous snapshot")
        } catch is CancellationError {}
    }

    func testRetryKeepsCommittedCardsAndRefusesAChangedViewer() async throws {
        let (library, http, store) = try fixture()
        defer { library.deactivate() }
        let items = #"{"Items":[{"Id":"one","Name":"First","Type":"Movie"}],"TotalRecordCount":1}"#
        http.stub(pathSuffix: "/Users/viewer/Items", json: items)
        let section = CollectionSection(sources: [source(.library(.movie), in: library), source(.playlist("missing"), in: library)])
        let pager = try library.customRowPager(for: section, expanded: true)
        let first = try await pager.loadNext(limit: 5)
        XCTAssertEqual(first.items.map(\.id), ["one"])
        XCTAssertTrue(first.partial)
        XCTAssertFalse(first.hasMore)
        let retry = try await pager.loadNext(limit: 5, retry: true)
        XCTAssertEqual(retry.items, first.items)
        XCTAssertTrue(retry.partial)
        XCTAssertEqual(http.sentPaths.filter { $0 == "/Users/viewer/Items" }.count, 1)
        XCTAssertEqual(http.sentPaths.filter { $0 == "/Playlists/missing/Items" }.count, 2)
        let before = http.sentPaths.count
        try store.remove(id: library.account.id)
        do {
            _ = try await pager.loadNext(limit: 5, retry: true)
            XCTFail("A retired account could recover the old grid")
        } catch AppError.unauthorized {}
        XCTAssertEqual(http.sentPaths.count, before)
    }

    func testSortedRetryNeverPublishesAPrefixOrRereadsSuccessfulPages() async throws {
        let (library, http, _) = try fixture()
        defer { library.deactivate() }
        let path = "/Users/viewer/Items"
        http.stub(pathSuffix: path, requiring: [.init(name: "StartIndex", value: "0")],
                  json: #"{"Items":[{"Id":"z","Name":"Zulu","Type":"Movie"}],"TotalRecordCount":2}"#)
        let section = CollectionSection(sources: [source(.library(.movie), in: library)],
                                        query: .init(sort: .init(field: .name, direction: .ascending)))
        let pager = try library.customRowPager(for: section, expanded: true)
        do {
            _ = try await pager.loadNext(limit: 1)
            XCTFail("A sorted row must wait for the last page")
        } catch AppError.notFound {}
        http.stub(pathSuffix: path, requiring: [.init(name: "StartIndex", value: "1")],
                  json: #"{"Items":[{"Id":"a","Name":"Alpha","Type":"Movie"}],"TotalRecordCount":2}"#)
        let first = try await pager.loadNext(limit: 1, retry: true)
        XCTAssertEqual(first.items.map(\.id), ["a"])
        let last = try await pager.loadNext(limit: 1)
        XCTAssertEqual(last.items.map(\.id), ["a", "z"])
        XCTAssertFalse(last.hasMore || last.partial)
        XCTAssertEqual(http.sentQueryItems.compactMap { $0.first { $0.name == "StartIndex" }?.value }, ["0", "1", "1"])
    }

    private actor Films {
        var offline = true
        var east: [Int] = []
        var west: [Int] = []

        func recover() { offline = false }

        func page(_ request: LoopbackHTTPServer.Request) -> LoopbackHTTPServer.Response {
            guard let url = URLComponents(string: request.target), url.path.hasSuffix("/Items"),
                  let parameters = url.queryItems else { return .init(status: 404) }
            func number(_ name: String) -> Int? {
                parameters.first { $0.name == name }?.value.flatMap(Int.init)
            }
            guard let start = number("StartIndex"), let limit = number("Limit") else { return .init(status: 400) }
            let isWest = url.path.contains("/west/")
            if isWest {
                west.append(start)
                if offline { return .init(status: 404) }
            } else {
                east.append(start)
            }
            let count = isWest ? 3 : 62
            let items = (start..<max(start, min(start + limit, count))).map { index in
                let id = isWest && index > 0 ? 100 + index : index
                return #"{"Id":"\#(id)","Name":"Film \#(id)","Type":"Movie","ImageTags":{"Primary":"art"},"ProviderIds":{"Tmdb":"\#(id + 1)"}}"#
            }.joined(separator: ",")
            return .json(#"{"Items":[\#(items)],"TotalRecordCount":\#(count),"StartIndex":\#(start)}"#)
        }
    }

    private func mixedSession(_ films: Films, order: [String] = ["east", "west"]) async throws -> MacSession {
        let posters = try [("sun.max.fill", Color.orange), ("sailboat.fill", .blue),
                           ("mountain.2.fill", .green), ("moon.stars.fill", .purple)].map { symbol, color in
            try XCTUnwrap(ImageRenderer(content:
                LinearGradient(colors: [color, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .frame(width: 180, height: 270).overlay {
                        Image(systemName: symbol).font(.system(size: 58)).foregroundStyle(.white)
                    }).nsImage?.tiffRepresentation)
        }
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("/Images/Primary"),
               let id = request.target.split(separator: "/").compactMap({ Int($0) }).first, id >= 0 {
                let poster = id > 100 ? id - 99 : id % 4
                guard posters.indices.contains(poster) else { return .init(status: 404) }
                return .init(headers: ["Content-Type": "image/tiff"], body: posters[poster])
            }
            return await films.page(request)
        }
        addTeardownBlock { await server.stop() }
        let address = try await server.start()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        for id in order {
            let media = MediaServer(id: id, name: id.capitalized, baseURL: address, provider: .jellyfin)
            session.choosingServer = true
            try session.connect(UserSession(server: media, userID: id, userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        }
        return session
    }

    func testAllLibrariesMergesCopiesButKeepsSourceControlsIndependent() async throws {
        let films = Films()
        await films.recover()
        let session = try await mixedSession(films)
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        let peer = try XCTUnwrap(root.additional.first)
        for owner in [root, peer] {
            owner.libraries = [.init(id: "films", title: "Movies", kind: .movie)]
        }
        let entries = MacNavigationPlan(library: root).libraries
        XCTAssertEqual(entries.count, 2)
        let grid = root.allLibrariesGrid(locale: Locale(identifier: "en_US"), entries: entries, session: session)
        XCTAssertEqual(grid.title, "All Libraries")
        await grid.load()
        if grid.hasMore { await grid.load() }
        XCTAssertNil(grid.error)
        XCTAssertEqual(grid.items.count, 64)
        let shared = try XCTUnwrap(grid.items.first { $0.id == "0" })
        XCTAssertEqual(shared.homeVisibilityLibraryKeys, Set(entries.map(\.key)))
        let choice = try XCTUnwrap(peer.sourceChoices.first)
        XCTAssertFalse(root.home.setIncluded(false, library: choice, choices: root.sourceChoices))
        XCTAssertTrue(root.home.setIncluded(false, library: choice, choices: peer.sourceChoices))
        XCTAssertFalse(grid.scopeIsCurrent)
        XCTAssertTrue(grid.items.isEmpty)
        XCTAssertEqual(root.navigationLibraries.map(\.accountID), [root.account.id])
    }

    func testPartialWatchlistRetryKeepsAllPriorPagesAndReadsOnlyTheFailedOwner() async throws {
        for order in [["east", "west"], ["west", "east"]] {
            try await recoverWatchlist(order: order)
        }
    }

    private func recoverWatchlist(order: [String]) async throws {
        let films = Films()
        let session = try await mixedSession(films, order: order)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let pager = try library.customRowPager(for: .init(sources: [.init(home: .watchlist)]), expanded: true)
        let first = try await pager.loadNext(limit: 60)
        XCTAssertEqual(first.items.count, 60)
        XCTAssertTrue(first.partial && first.hasMore)
        let second = try await pager.loadNext(limit: 60)
        XCTAssertEqual(second.items.count, 62)
        XCTAssertTrue(second.partial && !second.hasMore)
        await films.recover()
        let recovered = try await pager.loadNext(limit: 60, retry: true)
        XCTAssertFalse(recovered.hasMore || recovered.partial)
        XCTAssertEqual(recovered.items.count, 64)
        XCTAssertEqual(Set(recovered.items.map(\.id)).count, 64)
        XCTAssertEqual(recovered.items.first { $0.id == "0" }?.sources.count, 2)
        XCTAssertEqual(recovered.items.prefix(62).map(\.id), second.items.map(\.id))
        let healthy = await films.east
        let retried = await films.west
        XCTAssertEqual(healthy, [0])
        XCTAssertEqual(retried, [0, 0])
    }

    func testMountedMixedRowPagesHealthyServerThenRecoversWithoutRestarting() async throws {
        let films = Films()
        let session = try await mixedSession(films)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let sources = ([library] + library.additional).map { owner in
            owner.libraries = [.init(id: "films", title: "Films", kind: .movie)]
            return source(.library(.movie), in: owner, user: owner.account.userID)
        }
        let section = CollectionSection(name: "Weekend", sources: sources)
        try library.home.saveCollectionSection(section, catalog: HomeSectionCatalog(libraries: library.homeLibraries))
        let host = NSHostingView(rootView: NavigationStack {
            MacCustomRowDestination(library: library, id: section.id)
        }.frame(width: 760, height: 520).background { MacPageBackground() }
            .environment(session).macAppearance(session.appearance))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 760, height: 520))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, (scroll.documentView?.bounds.height ?? 0) > 2_000 { return scroll }
            for child in view.subviews {
                if let match = findScroll(child) { return match }
            }
            return nil
        }
        func wait(_ message: String, until ready: () async -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(6)
            while !(await ready()) {
                guard ContinuousClock.now < deadline else { XCTFail(message); throw AppError.invalidResponse }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await wait("Healthy server did not fill the grid") { findScroll(host) != nil }
        let scroll = try XCTUnwrap(findScroll(host))
        let document = try XCTUnwrap(scroll.documentView)
        func bottom(_ name: String, columns: Int) async throws {
            try await wait("Could not reach the row footer") {
                scroll.contentView.scroll(to: .init(x: 0, y: document.bounds.height - scroll.contentView.bounds.height))
                scroll.reflectScrolledClipView(scroll.contentView)
                await Task.yield()
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                guard abs(document.visibleRect.maxY - document.bounds.maxY) < 1 else { return false }
                return (0..<4).allSatisfy { column in
                    let rect = CGRect(x: 60 + CGFloat(column) * 180, y: host.isFlipped ? 265 : 251, width: 4, height: 4)
                    guard let image = host.bitmapImageRepForCachingDisplay(in: rect) else { return false }
                    host.cacheDisplay(in: rect, to: image)
                    guard let color = image.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB) else { return false }
                    if column >= columns { return color.brightnessComponent < 0.12 }
                    return color.saturationComponent > 0.4 && color.brightnessComponent > 0.45
                }
            }
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let shot = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                     uniformTypeIdentifier: "public.png")
            shot.name = "Custom-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
        }
        try await bottom("Partial", columns: 4)
        XCTAssertEqual(host.bounds.width, 760)
        let firstHeight = document.bounds.height
        try click(window, at: .init(x: 311, y: 29))
        try await wait("Load more was blocked by the unavailable owner") { document.bounds.height > firstHeight + 100 }
        try await bottom("More", columns: 2)
        let failedStarts = await films.west
        XCTAssertEqual(failedStarts, [0])
        await films.recover()
        let secondHeight = document.bounds.height
        try click(window, at: .init(x: 241, y: 29))
        try await wait("Retry didn't finish the failed source") {
            let starts = await films.west
            return starts.count == 2 && document.bounds.height < secondHeight - 10
        }
        try await bottom("Recovered", columns: 4)
        let healthyStarts = await films.east
        let retriedStarts = await films.west
        XCTAssertEqual(healthyStarts, [0, 20, 40, 60])
        XCTAssertEqual(retriedStarts, [0, 0])
        XCTAssertGreaterThan(document.bounds.height, firstHeight + 100)
    }
}

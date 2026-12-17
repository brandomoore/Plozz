import CoreModels
import FeatureAuthCore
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
        let unsupported = CollectionSection(sources: [other, .init(home: .upcoming), .init(home: .comingSoon)])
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
}

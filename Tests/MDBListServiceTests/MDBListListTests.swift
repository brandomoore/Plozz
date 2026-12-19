import CoreModels
import CoreNetworking
import CoreTrackerAuth
import Foundation
@testable import MDBListService
@testable import TestSupportNetworking
import XCTest

final class MDBListListTests: XCTestCase {
    func testPublicAndConnectedListsPickUpNewSourceOrderAfterTwelveHours() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let feeds = MDBListPublicFeeds(http: http)
        let path = try XCTUnwrap(MDBListPublicPath(rawValue: "viewer/films"))
        let first = #"{"id":1,"title":"First","mediatype":"movie"}"#
        let second = #"{"id":2,"title":"Second","mediatype":"movie"}"#
        for endpoint in ["/lists/12/items", "/lists/viewer/films/json"] {
            http.stub(pathSuffix: endpoint, json: "[\(first),\(second)]")
            http.stub(pathSuffix: endpoint, json: "[\(second),\(first)]")
        }
        let start = Date(timeIntervalSince1970: 0)
        for elapsed in [0, 43_199, 43_200] {
            let now = start.addingTimeInterval(TimeInterval(elapsed))
            let connected = try await client.listCache.read(id: 12, offset: 0, limit: 20, client: client, now: now)
            let anonymous = try await feeds.page(path, offset: 0, limit: 20, now: now)
            XCTAssertEqual(connected.items.map(\.title), elapsed < 43_200 ? ["First", "Second"] : ["Second", "First"])
            XCTAssertEqual(anonymous, connected)
        }
        XCTAssertEqual(http.sent.count, 4)
    }

    @MainActor
    func testAnonymousLinkSurvivesHomeSyncAndPagesWithoutAnAccount() async throws {
        let http = RecordingHTTPClient()
        let service = MDBListService(config: .init(deviceClientID: "fixture"), http: http,
                                     tokenStore: InMemoryTrackerTokenStore(), coordinator: .init())
        let path = "/lists/viewer/latest-tv-shows/json"
        http.stub(pathSuffix: path, json: """
        [{"id":7,"title":"First","mediatype":"show","tvdbid":31,"imdb_id":"tt123","release_year":2025},
         {"id":8,"title":"Hidden","mediatype":"movie","adult":1},
         {"id":9,"title":"Last","mediatype":"movie"}]
        """)
        let selection = try await service.resolveListLink(" https://www.mdblist.com\(path)/ ")
        guard case let .single(reference) = selection else { return XCTFail("Expected a public feed") }
        XCTAssertEqual(reference.title, "Latest TV Shows")
        let source = HomeContentSource(mdbList: reference)
        let data = try JSONEncoder().encode(source)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("mdblist.com"))
        let saved = try JSONDecoder().decode(HomeContentSource.self, from: data)
        XCTAssertTrue(saved.isValid)
        XCTAssertEqual(saved.mdbList, reference)
        let id = try XCTUnwrap(saved.mdbList?.id)
        let first = try await service.homeReader.listItems(id: id, offset: 0, limit: 2)
        XCTAssertEqual(first.items, [.init(title: "First", year: 2025, tmdbID: 7, imdbID: "tt123", tvdbID: 31, isMovie: false)])
        XCTAssertEqual(first.nextOffset, 2)
        let last = try await service.homeReader.listItems(id: id, offset: 2, limit: 2)
        XCTAssertEqual(last.items, [.init(title: "Last", tmdbID: 9, isMovie: true)])
        XCTAssertNil(last.nextOffset)
        XCTAssertEqual(http.sentPaths, [path])
        await service.expirePublicLists()
        http.error = .notFound
        do {
            _ = try await service.homeReader.listItems(id: id, offset: 0, limit: 2)
            XCTFail("Removed feeds must not replay an expired snapshot")
        } catch AppError.notFound {}
        XCTAssertEqual(http.sentPaths, [path, path])
        XCTAssertTrue(http.sent.allSatisfy {
            $0.baseURL.host == "mdblist.com" && $0.queryItems.isEmpty && $0.headers["Authorization"] == nil
        })
        XCTAssertNil(service.connectionID)
        XCTAssertFalse(service.isTrackingEnabled)
        XCTAssertFalse(service.isWatchlistEnabled)
    }

    @MainActor
    func testAnonymousReaderRejectsAccountSourcesUnsafeLinksAndMalformedFeeds() async throws {
        let http = RecordingHTTPClient()
        let service = MDBListService(config: .init(deviceClientID: "fixture"), http: http,
                                     tokenStore: InMemoryTrackerTokenStore(), coordinator: .init())
        do {
            _ = try await service.homeReader.listItems(id: .list(14), offset: 0, limit: 20)
            XCTFail("Account-only IDs must not be treated as public links")
        } catch AppError.unauthorized {}
        let link = "https://mdblist.com/lists/viewer/films"
        do {
            _ = try await service.resolveListLink(link + "/json?apikey=private")
            XCTFail("Credentials must never reach the public feed")
        } catch MDBListCatalogError.invalidLink {}
        XCTAssertTrue(http.sent.isEmpty)
        http.stub(pathSuffix: "/films/json", json: #"[{"error":"not public"}]"#)
        do {
            _ = try await service.resolveListLink(link)
            XCTFail("Invalid feed must not be saved as a list")
        } catch AppError.invalidResponse {}
        XCTAssertThrowsError(try JSONDecoder().decode(MDBListPublicPath.self, from: Data(#""share/token""#.utf8)))
    }

    func testSearchRequiresDiscoveryAndExplicitQueryAndPagesByRawResults() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        do {
            _ = try await client.searchPublicLists(query: "films", allowsDiscovery: false)
            XCTFail("Restricted profiles cannot discover public lists")
        } catch AppError.accessRestricted {}
        do {
            _ = try await client.searchPublicLists(query: " \n ", allowsDiscovery: true)
            XCTFail("Empty searches must not show suggestions")
        } catch MDBListCatalogError.invalidPage {}
        XCTAssertTrue(http.sent.isEmpty)
        let path = "/lists/search"
        http.stub(pathSuffix: path, json: """
        [{"id":4,"name":"Films","private":false,"user_name":"Viewer"},{"id":8,"name":"Private","private":true}]
        """, headers: ["X-Has-More": "true"])
        http.stub(pathSuffix: path, json: #"[{"id":7,"name":"More films","private":false}]"#,
                  headers: ["X-Total-Items": "3"])
        let first = try await client.searchPublicLists(query: " films ", limit: 25, allowsDiscovery: true)
        XCTAssertEqual(first.lists.map(\.id), [4])
        XCTAssertEqual(first.lists.first?.owner, "Viewer")
        XCTAssertEqual(first.nextOffset, 2)
        let next = try await client.searchPublicLists(query: "films", offset: 2, limit: 25, allowsDiscovery: true)
        XCTAssertNil(next.nextOffset)
        XCTAssertEqual(http.sentPaths, [path, path])
        XCTAssertEqual(http.sent.last?.queryItems, [
            URLQueryItem(name: "query", value: "films"),
            URLQueryItem(name: "limit", value: "25"),
            URLQueryItem(name: "offset", value: "2")
        ])
    }

    func testPublicMovieListLinkResolvesWrappedMetadataWithoutSearching() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let path = "/lists/linaspurinis/top-watched-movies-of-the-week"
        http.stub(pathSuffix: path, json: """
        [{"id":14,"name":"Top Watched Movies of The Week / >60","private":false,
          "user_name":"linaspurinis","slug":"top-watched-movies-of-the-week","mediatype":"movie"}]
        """)
        let reference = try await client.publicList(link: "https://mdblist.com\(path)")
        XCTAssertEqual(reference, MDBListReference(id: 14, title: "Top Watched Movies of The Week / >60"))
        XCTAssertEqual(http.sentPaths, [path])
    }

    func testPairedPublicLinkKeepsBothChoicesAndExcludesNonpublicMetadata() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let path = "/lists/viewer/both"
        http.stub(pathSuffix: path, json: """
        [{"id":2,"name":"Both","mediatype":"movie","private":false},
         {"id":3,"name":"Both","mediatype":"show","private":false},
         {"id":4,"name":"Private","private":true},{"id":5,"name":"Unknown"}]
        """)
        let entries = try await client.publicLists(link: "https://mdblist.com\(path)")
        XCTAssertEqual(entries.map(\.id), [2, 3])
        XCTAssertEqual(entries.compactMap(\.mediaType), ["movie", "show"])
    }

    func testEmptyOrPrivateLinkResultsNeverBecomeAHomeSource() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let path = "/lists/viewer/hidden"
        http.stub(pathSuffix: path, json: "[]")
        http.stub(pathSuffix: path, json: #"[{"id":1,"name":"Private","private":true}]"#)
        let link = "https://mdblist.com\(path)"
        do {
            _ = try await client.publicLists(link: link)
            XCTFail("An empty response is not a list")
        } catch AppError.notFound {}
        do {
            _ = try await client.publicLists(link: link)
            XCTFail("Private lists must be selected from the account")
        } catch MDBListCatalogError.privateList {}
    }

    func testOnlyPublicWebsiteListLinksResolveAndNeverForwardSecrets() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        for link in [
            "http://mdblist.com/lists/user-name/list", "https://example.org/lists/user-name/list",
            "https://mdblist.com@other.example/lists/user-name/list", "https://mdblist.com/lists/share/token",
            "https://mdblist.com/lists/user-name/list?apikey=private", "https://mdblist.com/lists/user-name/%2Fitem",
            "https://mdblist.com/lists/user-name/..", "https://mdblist.com/lists/user/membership",
            "https://mdblist.com/lists/recommended/movies", "https://mdblist.com/lists/official/movies"
        ] {
            XCTAssertThrowsError(try MDBListCatalogLink(link))
        }
        let path = "/lists/viewer/my-films"
        http.stub(pathSuffix: path, json: #"{"id":24,"name":"Films","private":false}"#)
        http.stub(pathSuffix: path, json: #"{"id":24,"name":"Films","private":true}"#)
        let link = "https://mdblist.com/lists/viewer/my-films/"
        let reference = try await client.publicList(link: link)
        XCTAssertEqual(reference, MDBListReference(id: 24, title: "Films"))
        do {
            _ = try await client.publicList(link: link)
            XCTFail("A private URL must not become a public Home source")
        } catch MDBListCatalogError.privateList {}
        XCTAssertEqual(http.sentPaths, [path, path])
        XCTAssertTrue(http.sent.allSatisfy { $0.baseURL.host == "api.mdblist.com" && $0.queryItems.isEmpty })
    }

    func testMixedListPagesPreserveOrderAndAdvanceByUnfilteredCursorPosition() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let path = "/lists/24/items"
        http.stub(pathSuffix: path, json: """
        {"items":[
          {"mediatype":"show","title":"A","id":7,"ids":{"tmdb":17,"tvdb":18},"release_year":2024},
          {"mediatype":"movie","title":"Excluded","id":99,"adult":1},
          {"mediatype":"episode","title":"Not a title","id":86},
          {"mediatype":"movie","title":"B","id":11,"imdb_id":"tt0000011"}
        ],"pagination":{"next_cursor":"opaque+token"}}
        """)
        http.stub(pathSuffix: path, json: """
        {"movies":[{"rank":2,"mediatype":"movie","title":"D","id":20}],
         "shows":[{"rank":1,"mediatype":"show","title":"C","id":13}],"pagination":{"next_cursor":null}}
        """)
        let first = try await client.listItems(id: 24, offset: 0, limit: 4)
        XCTAssertEqual(first.items, [
            MDBListTitle(title: "A", year: 2024, tmdbID: 17, tvdbID: 18, isMovie: false),
            MDBListTitle(title: "B", tmdbID: 11, imdbID: "tt0000011", isMovie: true)
        ])
        XCTAssertEqual(first.nextOffset, 4)
        let next = try await client.listItems(id: 24, offset: 4, limit: 4)
        XCTAssertEqual(next.items.map(\.title), ["C", "D"])
        XCTAssertNil(next.nextOffset)
        XCTAssertTrue(http.sent[1].queryItems.contains(URLQueryItem(name: "cursor", value: "opaque+token")))
        XCTAssertFalse(http.sent[1].queryItems.contains { $0.name == "offset" })
        _ = try await client.listItems(id: 24, offset: 0, limit: 4)
        XCTAssertEqual(http.sent.count, 2)
        try await client.refreshLists()
        _ = try await client.listItems(id: 24, offset: 0, limit: 4)
        XCTAssertEqual(http.sent.count, 3)
    }

    func testCachedTitlesNeverBypassScopeValidationOrSurviveRevocationAsFallback() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let path = "/lists/3/items"
        http.stub(pathSuffix: path, json: #"[{"mediatype":"movie","title":"Film","id":42}]"#)
        http.stub(pathSuffix: path, json: "{}", status: 403)
        let first = try await client.listItems(id: 3, offset: 0, limit: 10)
        do {
            _ = try await MDBListClient.$validateScope.withValue({ throw CancellationError() }) {
                try await client.listItems(id: 3, offset: 0, limit: 10)
            }
            XCTFail("A detached account must not read the cache")
        } catch is CancellationError {}
        try await client.refreshLists()
        http.error = .serverUnreachable
        let offline = try await client.listItems(id: 3, offset: 0, limit: 10)
        XCTAssertEqual(offline, first)
        http.error = nil
        do {
            _ = try await client.listItems(id: 3, offset: 0, limit: 10)
            XCTFail("Access denial is not an offline fallback")
        } catch AppError.accessRestricted {}
    }

    func testOwnedListsOnlyShowsEmptyForAValidEmptyResponse() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let path = "/lists/user"
        http.stub(pathSuffix: path, json: "[]")
        http.stub(pathSuffix: path, json: #"{"error":"unavailable"}"#)
        http.stub(pathSuffix: path, json: "[]")
        let empty = try await client.ownedLists()
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(http.sentPaths, [path])
        let recovered = try await client.ownedLists()
        XCTAssertTrue(recovered.isEmpty)
        XCTAssertEqual(http.sentPaths, [path, path, path])
        XCTAssertTrue(http.sent[1].queryItems.contains(URLQueryItem(name: "unified", value: "true")))
        XCTAssertTrue(http.sent[2].queryItems.isEmpty)
    }

    func testOwnedListsKeepsUnreadableResultsAndAccessFailuresDistinctFromEmpty() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let path = "/lists/user"
        http.stub(pathSuffix: path, json: "null")
        http.stub(pathSuffix: path, json: #"[{"name":"Confidential fixture"}]"#)
        http.stub(pathSuffix: path, json: "[]", status: 403)
        do {
            _ = try await client.ownedLists()
            XCTFail("Malformed lists must offer Retry")
        } catch AppError.decoding {}
        do {
            _ = try await client.ownedLists()
            XCTFail("Access denial must reach the picker")
        } catch AppError.accessRestricted {}
        XCTAssertEqual(http.sentPaths, [path, path, path])
        let report = ServerConnectionDiagnostics.shared.export(scope: DiagnosticExportScope())
        let json = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
        XCTAssertTrue(json.contains("mdbListOwnedLists"))
        XCTAssertTrue(json.contains("missingKey"))
        XCTAssertFalse(json.contains("Confidential fixture"))
    }

    func testOwnedAndLikedListsPreserveAllKindsAndOrderForHomeWithoutMembershipRequests() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        http.stub(pathSuffix: "/lists/user", json: """
        [{"id":2,"name":"Queue","type":"static","private":true},
         {"id":3,"name":"Rules","dynamic":true},{"id":4,"name":"Feed","type":"feed","dynamic":false}]
        """)
        http.stub(pathSuffix: "/lists/liked", json: """
        {"lists":[{"id":5,"name":"Liked"}],"pagination":{"offset":0,"has_more":true}}
        """)
        let lists = try await client.ownedLists()
        let liked = try await client.likedLists()
        XCTAssertEqual(liked.nextOffset, 1)
        XCTAssertEqual(lists.map(\.reference), [
            MDBListReference(id: 2, title: "Queue"),
            MDBListReference(id: 3, title: "Rules"),
            MDBListReference(id: 4, title: "Feed")
        ])
        XCTAssertEqual(lists.first?.isPrivate, true)
        XCTAssertEqual(liked.lists.map(\.reference), [MDBListReference(id: 5, title: "Liked")])
        XCTAssertEqual(http.sentPaths, ["/lists/user", "/lists/liked"])
        XCTAssertTrue(http.sent.allSatisfy { $0.body == nil })
    }
}

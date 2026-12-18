import CoreModels
import Foundation
@testable import MDBListService
@testable import TestSupportNetworking
import XCTest

final class MDBListListTests: XCTestCase {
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

    func testStaticListEditsUseDirectIDsAndRejectOtherListKinds() async throws {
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
        XCTAssertEqual(lists.filter(\.isStatic).map(\.id), [2])
        for list in lists.dropFirst() {
            do {
                try await client.deleteList(list)
                XCTFail("A non-static list cannot be deleted")
            } catch MDBListCatalogError.invalidList {}
        }
        http.stub(pathSuffix: "/lists/user/membership", json: #"{"contains":[2]}"#)
        http.stub(pathSuffix: "/lists/2/items/remove", json: #"{"removed":{"shows":1}}"#)
        http.stub(pathSuffix: "/lists/2/items/add", json: #"{"added":{"shows":0},"not_found":{"shows":[{}]}}"#)
        let title = try XCTUnwrap(MDBListTitleIdentity(MediaItem(
            id: "server", title: "Series", kind: .series, providerIDs: ["TMDb": "123"]
        )))
        let membership = try await client.membership(for: title)
        XCTAssertEqual(membership, [2])
        let list = try XCTUnwrap(lists.first)
        try await client.setMembership(false, for: title, in: list)
        XCTAssertEqual(http.sent.last?.json?["shows"] as? [[String: Int]], [["tmdb": 123]])
        do {
            try await client.setMembership(true, for: title, in: list)
            XCTFail("A 2xx response alone does not acknowledge the add")
        } catch MDBListCatalogError.unconfirmedWrite {}
        XCTAssertFalse(http.sentPaths.contains("/lists/3"))
    }

    func testListCreationAndOrderKeepVisibilityAndPositionExplicit() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        http.stub(pathSuffix: "/lists/user/add", json: #"{"id":7,"name":"Films","slug":"films"}"#)
        http.stub(pathSuffix: "/lists/user", json: #"[{"id":7,"name":"Films","dynamic":false}]"#)
        http.stub(pathSuffix: "/lists/7", json: #"{"success":true,"id":7,"name":"Queue"}"#)
        http.stub(pathSuffix: "/lists/user/reorder", json: #"{"updated":1}"#)
        try await client.createList(name: " Films ", isPrivate: true)
        let owned = try await client.ownedLists()
        let list = try XCTUnwrap(owned.first)
        try await client.renameList(list, name: "Queue")
        try await client.moveListToTop(list)
        try await client.deleteList(list)
        XCTAssertEqual(http.sent.first?.json?["private"] as? Bool, true)
        XCTAssertEqual(http.sent[2].json as? [String: String], ["name": "Queue"])
        XCTAssertEqual(http.sent[3].json?["order"] as? [Int], [7])
        XCTAssertEqual(http.sent[3].json?["group"] as? String, "static")
    }

    func testMovingDownFindsTheTypedPredecessorAcrossPagesWithoutRewritingTheList() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        http.stub(pathSuffix: "/lists/user", json: #"[{"id":2,"name":"Mixed","dynamic":false}]"#)
        http.stub(pathSuffix: "/lists/2/items", json: """
        {"items":[{"mediatype":"movie","id":7},{"mediatype":"show","id":7}],"next_cursor":"more"}
        """)
        http.stub(pathSuffix: "/lists/2/items", json: """
        {"items":[{"mediatype":"show","id":33},{"mediatype":"movie","id":12}],"next_cursor":null}
        """)
        http.stub(pathSuffix: "/lists/2/items", json: """
        {"movies":[{"mediatype":"movie","id":12,"rank":1}],"shows":[{"mediatype":"show","id":33,"rank":1}]}
        """)
        http.stub(pathSuffix: "/lists/2/items/reorder", json: #"{"updated":1,"not_found":[]}"#)
        let owned = try await client.ownedLists()
        let list = try XCTUnwrap(owned.first)
        let title = try XCTUnwrap(MDBListTitleIdentity(MediaItem(
            id: "movie", title: "Film", kind: .movie, providerIDs: ["TMDb": "7"]
        )))
        try await client.move(title, in: list, to: .position(3))
        XCTAssertTrue(http.sent[2].queryItems.contains(URLQueryItem(name: "cursor", value: "more")))
        let body = try XCTUnwrap(http.sent.last?.json)
        let items = try XCTUnwrap(body["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?["mediatype"] as? String, "movie")
        XCTAssertEqual(items.first?["ids"] as? [String: Int], ["tmdb": 7])
        let after = try XCTUnwrap(body["after"] as? [String: Any])
        XCTAssertEqual(after["mediatype"] as? String, "show")
        XCTAssertEqual(after["ids"] as? [String: Int], ["tmdb": 33])
        XCTAssertNil(body["position"])
        do {
            try await client.move(title, in: list, to: .position(2))
            XCTFail("Ambiguous mixed-list ranks must not be guessed")
        } catch MDBListCatalogError.invalidPosition {}
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/reorder") }.count, 1)
        try await client.move(title, in: list, to: .bottom)
        XCTAssertEqual(http.sent.last?.json?["position"] as? String, "bottom")
        XCTAssertNil(http.sent.last?.json?["after"])
    }
}

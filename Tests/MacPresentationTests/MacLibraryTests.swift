import CoreModels
import FeatureAuthCore
import MediaTransportCore
import XCTest
@testable import AppShellMac

@MainActor
final class MacLibraryTests: XCTestCase {
    func testPlexHomeRestoresViewerAndKeepsMusicLibrary() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections", json: """
        {"MediaContainer":{"size":2,"Directory":[
         {"key":"1","title":"Movies","type":"movie"},
         {"key":"2","title":"Albums","type":"artist"}]}}
        """)
        let page = """
        {"MediaContainer":{"size":1,"Metadata":[
         {"ratingKey":"101","type":"movie","title":"Movie","duration":7200000,"viewOffset":1800000}]}}
        """
        http.stub(pathSuffix: "/library/onDeck", json: page)
        http.stub(pathSuffix: "/library/recentlyAdded", json: page)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        let session = UserSession(server: server, userID: "u1", userName: "Test", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(session).account
        let library = try MacLibrary(account: account, store: store, http: http)
        await library.refresh()
        XCTAssertNil(library.failure)
        XCTAssertEqual(library.libraries.first(where: \.isMusic)?.id, "2")
        XCTAssertEqual(library.continuing.first?.resumePosition, 1800)
        XCTAssertEqual(library.recent.first?.id, "101")
        try store.remove(id: account.id)
        XCTAssertThrowsError(try MacLibrary(account: account, store: store, http: http))
    }

    func testManagedHomeSearchResumeAndPlaybackGrant() async throws {
        let http = StubHTTPClient()
        let movie = """
        {"Id":"i1","Name":"Movie","Type":"Movie","RunTimeTicks":36000000000,
         "UserData":{"PlaybackPositionTicks":18000000000,"PlayedPercentage":50.0,"Played":false}}
        """
        let page = #"{"Items":[\#(movie)],"TotalRecordCount":1}"#
        http.stub(pathSuffix: "/Users/u1/Views", json: #"{"Items":[{"Id":"lib","Name":"Movies","CollectionType":"movies"}]}"#)
        http.stub(pathSuffix: "/Users/u1/Items/Resume", json: page)
        http.stub(pathSuffix: "/Shows/NextUp", json: #"{"Items":[]}"#)
        http.stub(pathSuffix: "/Users/u1/Items/Latest", json: "[\(movie)]")
        http.stub(pathSuffix: "/Users/u1/Items", json: page)
        http.stub(pathSuffix: "/Users/u1/Items/i1", json: movie)
        http.stub(pathSuffix: "/Items/i1/PlaybackInfo", json: """
        {"MediaSources":[{"Id":"source","Container":"mp4","SupportsDirectPlay":true,
          "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264"}]}],"PlaySessionId":"play"}
        """)
        for kind in [ProviderKind.jellyfin, .emby] {
            let store = AccountStore(secureStore: InMemorySecureStore())
            let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: kind)
            let session = UserSession(server: server, userID: "u1", userName: "Test", deviceID: "test", accessToken: "fixture")
            let account = try store.registerAuthenticatedSession(session).account
            let library = try MacLibrary(account: account, store: store, http: http)
            await library.refresh()
            XCTAssertNil(library.failure)
            XCTAssertEqual(library.libraries.first?.id, "lib")
            XCTAssertEqual(library.continuing.first?.resumePosition, 1800)
            XCTAssertEqual(library.recent.first?.id, "i1")
            let matches = try await library.provider.search(query: "Movie", limit: 10)
            XCTAssertEqual(matches.first?.id, "i1")
            let request = try await library.provider.playbackInfo(for: "i1")
            XCTAssertEqual(request.startPosition, 1800)
            guard case .authenticatedHTTP(let locator) = request.playbackSource else {
                return XCTFail("Expected a managed playback grant")
            }
            let url = try await library.resolver.resolve(locator)
            XCTAssertEqual(url.path, "/Videos/i1/stream.mp4")
            library.deactivate()
            do {
                _ = try await library.resolver.resolve(locator)
                XCTFail("An inactive account resolved a playback grant")
            } catch AppError.unauthorized {}
        }
    }
}

import CoreModels
import CoreNetworking
import EngineTransport
import ProviderJellyfin
import XCTest
import SharedRendering

@MainActor
final class FastHeroTrailerResolverTests: XCTestCase {
    func testRemuxSTRMTrailerUsesNegotiatedMP4DespiteZeroCatalogCount() async throws {
        let provider = JellyfinProvider(session: UserSession(
            server: MediaServer(id: "server", name: "Server", baseURL: try XCTUnwrap(URL(string: "http://media.test")), provider: .jellyfin),
            userID: "viewer", userName: "Viewer", deviceID: "device", accessToken: "fixture"
        ), accountID: "account", http: TrailerHTTP())
        let result = await FastHeroTrailerResolver.resolve(
            item: MediaItem(id: "movie", title: "Movie", kind: .movie).taggingSource("account"),
            identitySources: [], providerForAccountID: { _ in provider },
            authenticatedHTTPResolver: TrailerURLResolver { locator in
                XCTAssertEqual(locator.resource.path, "Videos/clip/stream.mp4")
                XCTAssertTrue(locator.resource.queryItems.contains { $0.name == "static" && $0.value == "true" })
                return provider.session.server.baseURL.appendingPathComponent(locator.resource.path)
            }
        )
        XCTAssertEqual(result?.trailerItemID, "clip")
        XCTAssertEqual(result?.duration, 180)
    }

    func testFailedOrCancelledResolveReleasesExactNegotiationBeforeReturning() async {
        for failure in [Failure.afterNegotiation, .url, .afterAuthentication] {
            let provider = TrailerProvider(cancelNegotiation: failure == .afterNegotiation)
            let result = await Task {
                await resolve(provider, failure: failure)
            }.value
            XCTAssertNil(result)
            let releases = await provider.releases
            XCTAssertEqual(releases, ["clip:grant"], "\(failure)")
        }
    }

    func testDroppingUnusedSourceReleasesGrantButReportingIDAloneIsCacheable() async {
        let released = expectation(description: "unused source released")
        let provider = TrailerProvider(onRelease: { released.fulfill() })
        var source = await resolve(provider)
        XCTAssertEqual(source?.isCacheable, false)
        XCTAssertEqual(source?.duration, 0, "An unknown duration must not prevent the engine from opening a trailer")
        source = nil
        await fulfillment(of: [released], timeout: 2)

        let direct = TrailerProvider(kind: .plex, hasGrant: false, onRelease: { XCTFail("No grant to release") })
        let reusable = await resolve(direct)
        XCTAssertEqual(reusable?.isCacheable, true)
    }

    func testRevocationWhileAuthenticatingReleasesTheGrantInsteadOfPublishing() async {
        let provider = TrailerProvider()
        var active = true
        let result = await FastHeroTrailerResolver.resolve(
            item: MediaItem(id: "movie", title: "Movie", kind: .movie).taggingSource("account"),
            identitySources: [], providerForAccountID: { _ in active ? provider : nil },
            authenticatedHTTPResolver: TrailerURLResolver { _ in
                active = false
                return URL(fileURLWithPath: "/unused-trailer.mkv")
            }
        )
        XCTAssertNil(result)
        let releases = await provider.releases
        XCTAssertEqual(releases, ["clip:grant"])
    }

    func testFailedOpenReleasesFirstGrantBeforeTryingTheNextAccount() async throws {
        let released = expectation(description: "first grant released")
        let attempted = expectation(description: "second account consulted")
        let finished = expectation(description: "second grant released")
        let first = TrailerProvider(onRelease: { released.fulfill() })
        let second = TrailerProvider(onRelease: { finished.fulfill() })
        var consulted = false
        let result = await FastHeroTrailerResolver.resolve(
            item: MediaItem(id: "movie", title: "Movie", kind: .movie).taggingSource("first"),
            identitySources: [MediaSourceRef(accountID: "second", itemID: "other", kind: .movie)],
            providerForAccountID: { account in
                if account == "first" { return first }
                if !consulted { attempted.fulfill(); consulted = true }
                return second
            },
            authenticatedHTTPResolver: TrailerURLResolver { _ in
                URL(fileURLWithPath: "/missing-\(UUID()).mkv")
            }
        )
        let controller = HeroTrailerController()
        defer { controller.stop() }
        let source = try XCTUnwrap(result)
        XCTAssertFalse(source.isCacheable)
        XCTAssertTrue(controller.prepare(itemID: "movie", source: source, muted: true))
        let ready = try await controller.waitUntilReady(itemID: "movie")
        XCTAssertFalse(ready)
        await fulfillment(of: [released, attempted, finished], timeout: 2, enforceOrder: true)
    }

    private enum Failure: Equatable { case afterNegotiation, url, afterAuthentication }

    private func resolve(_ provider: TrailerProvider, failure: Failure? = nil) async -> HeroTrailerSource? {
        await FastHeroTrailerResolver.resolve(
            item: MediaItem(id: "movie", title: "Movie", kind: .movie).taggingSource("account"),
            identitySources: [], providerForAccountID: { _ in provider },
            authenticatedHTTPResolver: TrailerURLResolver { _ in
                XCTAssertNotEqual(failure, .afterNegotiation, "Do not resolve credentials after cancellation")
                if failure == .url { throw AppError.unauthorized }
                if failure == .afterAuthentication { withUnsafeCurrentTask { $0?.cancel() } }
                return URL(fileURLWithPath: "/unused-trailer.mkv")
            }
        )
    }
}

private struct TrailerHTTP: HTTPClient {
    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let clip = #"{"Id":"clip","Type":"Trailer","MediaType":"Video","Path":"/remux/video.strm","RunTimeTicks":1800000000}"#
        let json: String
        switch endpoint.path {
        case "/Users/viewer/Items":
            json = #"{"Items":[{"Id":"movie","Type":"Movie","Remux":{},"LocalTrailerCount":0}]}"#
        case "/Users/viewer/Items/movie/LocalTrailers": json = "[\(clip)]"
        case "/Users/viewer/Items/clip": json = clip
        case "/Items/clip/PlaybackInfo":
            json = """
            {"MediaSources":[{"Id":"clip","Protocol":"File","Container":"mp4","SupportsDirectPlay":true,
            "IsRemote":false,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","CodecTag":"avc1",
            "Width":1280,"Height":720},{"Index":1,"Type":"Audio","Codec":"aac","Channels":2,"SampleRate":44100}]}]}
            """
        default: throw AppError.notFound
        }
        return (Data(json.utf8), try XCTUnwrap(HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }
}

private struct TrailerURLResolver: AuthenticatedHTTPResourceResolving {
    let url: @MainActor @Sendable (AuthenticatedHTTPPlaybackLocator) throws -> URL
    func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL { try url(locator) }
}

private actor TrailerProvider: StreamingQualityProviding {
    nonisolated let kind: ProviderKind
    nonisolated let session: UserSession
    let hasGrant: Bool
    let cancelNegotiation: Bool
    let onRelease: @Sendable () -> Void
    private(set) var releases: [String] = []

    init(kind: ProviderKind = .silo, hasGrant: Bool = true, cancelNegotiation: Bool = false,
         onRelease: @escaping @Sendable () -> Void = {}) {
        self.kind = kind
        session = UserSession(
            server: MediaServer(id: "server", name: "Server", baseURL: URL(string: "https://example.test")!, provider: kind),
            userID: "user", userName: "User", deviceID: "device", accessToken: ""
        )
        self.hasGrant = hasGrant
        self.cancelNegotiation = cancelNegotiation
        self.onRelease = onRelease
    }

    func trailers(for itemID: String) async throws -> [MediaItem] {
        [MediaItem(id: "clip", title: "Trailer", kind: .video)]
    }

    func playbackInfo(for itemID: String, mediaSourceID: String?, forceTranscode: Bool,
                      streaming: StreamingPlaybackOptions) async throws -> PlaybackRequest {
        try makeRequest(itemID)
    }

    private func makeRequest(_ itemID: String) throws -> PlaybackRequest {
        let locator = try AuthenticatedHTTPPlaybackLocator(
            provider: kind, accountID: "account", credentialRevision: .init(), itemID: itemID,
            deliveryMode: .directFile, resource: AuthenticatedHTTPResource(pathBase: .serverRoot, path: "/clip"),
            playSessionID: hasGrant ? "grant" : nil
        )
        var request = PlaybackRequest(item: .init(id: itemID, title: "Trailer", kind: .video),
                                      playbackSource: .authenticatedHTTP(locator), playSessionID: "grant")
        request.streamingSessionID = hasGrant ? request.playSessionID : nil
        if cancelNegotiation { withUnsafeCurrentTask { $0?.cancel() } }
        return request
    }

    func releaseStreamingSession(_ request: PlaybackRequest) async {
        XCTAssertFalse(Task.isCancelled)
        XCTAssertEqual(request.streamingSessionID, request.playSessionID)
        releases.append("\(request.item.id):\(request.streamingSessionID ?? "missing")")
        onRelease()
    }

    func playbackInfo(for itemID: String) async throws -> PlaybackRequest {
        XCTAssertEqual(kind, .plex, "Silo ordinary playbackInfo does not opt into watch-neutral release")
        return try makeRequest(itemID)
    }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {
        XCTFail("Ambient trailers must not report watch activity")
    }
    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    nonisolated func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

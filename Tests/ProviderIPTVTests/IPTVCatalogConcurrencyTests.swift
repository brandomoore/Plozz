import CoreModels
import Foundation
import os
import XCTest
@testable import ProviderIPTV

final class IPTVCatalogConcurrencyTests: XCTestCase {
    override func tearDown() {
        IPTVFixture.state.reset()
        super.tearDown()
    }

    private final class HeldRequest: URLProtocol, @unchecked Sendable {
        private struct State {
            var action: String?
            var onStart: (@Sendable () -> Void)?
            var pending: HeldRequest?
        }
        private static let state = OSAllocatedUnfairLock(uncheckedState: State())

        static func hold(_ action: String, onStart: @escaping @Sendable () -> Void) {
            state.withLockUnchecked { $0 = State(action: action, onStart: onStart) }
        }

        static func release() {
            let pending = state.withLockUnchecked { state in
                defer { state = State() }
                return state.pending
            }
            guard let pending, let url = pending.request.url else { return }
            do {
                let (status, headers, data) = try IPTVFixture.state.respond(pending.request)
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
                pending.client?.urlProtocol(pending, didReceive: response, cacheStoragePolicy: .notAllowed)
                pending.client?.urlProtocol(pending, didLoad: data)
                pending.client?.urlProtocolDidFinishLoading(pending)
            } catch { pending.client?.urlProtocol(pending, didFailWithError: error) }
        }

        override class func canInit(with request: URLRequest) -> Bool {
            guard let action = state.withLockUnchecked({ $0.action }), let url = request.url else { return false }
            return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .contains(URLQueryItem(name: "action", value: action)) == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.state.withLockUnchecked { state in
                state.pending = self
                return state.onStart
            }?()
        }
        override func stopLoading() {}
    }

    private func libraryClient() async throws -> IPTVClient {
        IPTVFixture.state.handler = { request in
            let action = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first { $0.name == "action" }?.value
            let body = switch action {
            case nil: #"{"user_info":{"auth":1,"status":"Active"}}"#
            case "get_vod_streams": #"[{"stream_id":20,"name":"Film"}]"#
            case "get_series": #"[{"series_id":30,"name":"Show"}]"#
            case "get_vod_info": #"{"info":{"plot":"Film plot"},"movie_data":{"container_extension":"mkv"}}"#
            case "get_series_info": #"{"info":{"plot":"Show plot"},"episodes":{"1":[{"id":31,"episode_num":1,"title":"Pilot"}]}}"#
            default: "[]"
            }
            return (200, [:], Data(body.utf8))
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let configuration = IPTVFixture.configuration()
        configuration.protocolClasses = [HeldRequest.self, IPTVFixture.self]
        let client = try IPTVClient(
            credential: IPTVCredential(
                mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test")), username: "fixture", password: "fixture"
            ),
            directory: root, configuration: configuration
        )
        addTeardownBlock { await client.cancel() }
        try await client.ensureCatalog("movies")
        try await client.ensureCatalog("series")
        return client
    }

    private func holdRefresh(of library: String, action: String, client: IPTVClient) async -> Task<Void, any Error> {
        let started = expectation(description: "\(library) download is held")
        HeldRequest.hold(action) { started.fulfill() }
        let refresh = Task { try await client.ensureCatalog(library, force: true) }
        await fulfillment(of: [started], timeout: 10)
        return refresh
    }

    func testTitleDetailsDoNotWaitForAnotherLibrary() async throws {
        let client = try await libraryClient()
        defer { HeldRequest.release() }

        let series = await holdRefresh(of: "series", action: "get_series", client: client)
        let movieReady = expectation(description: "Movie details during a series refresh")
        let movie = Task {
            let record = try await client.record("movie:20", details: true)
            movieReady.fulfill()
            return record
        }
        await fulfillment(of: [movieReady], timeout: 5)
        HeldRequest.release()
        try await series.value
        let movieRecord = try await movie.value
        XCTAssertEqual(movieRecord.item.overview, "Film plot")
        XCTAssertEqual(movieRecord.container, "mkv")

        let movies = await holdRefresh(of: "movies", action: "get_vod_streams", client: client)
        let episodesReady = expectation(description: "Seasons during a movies refresh")
        let seasons = Task {
            let items = try await client.children("series:30")
            episodesReady.fulfill()
            return items
        }
        await fulfillment(of: [episodesReady], timeout: 5)
        HeldRequest.release()
        try await movies.value
        let seasonIDs = try await seasons.value.map(\.id)
        XCTAssertEqual(seasonIDs, ["season:30:1"])
    }

    func testMovieDetailsOutliveAMoviesRefreshAlreadyUnderWay() async throws {
        let client = try await libraryClient()
        defer { HeldRequest.release() }
        let refresh = await holdRefresh(of: "movies", action: "get_vod_streams", client: client)
        let answered = expectation(description: "Movie details were requested")
        let respond = try XCTUnwrap(IPTVFixture.state.handler)
        IPTVFixture.state.handler = { request in
            if request.url?.query?.contains("action=get_vod_info") == true { answered.fulfill() }
            return try respond(request)
        }
        let details = Task { try await client.record("movie:20", details: true) }
        await fulfillment(of: [answered], timeout: 5)
        HeldRequest.release()
        try await refresh.value
        _ = try await details.value
        let saved = try await client.record("movie:20")
        XCTAssertEqual(saved.item.overview, "Film plot")
    }
}

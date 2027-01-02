import CoreModels
import CoreNetworking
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

    private final class CommitGate: @unchecked Sendable {
        private let lock = NSLock()
        private var onEnter: (() -> Void)?
        private var released = false
        private let semaphore = DispatchSemaphore(value: 0)

        func hold(_ entered: @escaping () -> Void) { lock.withLock { onEnter = entered } }

        func release() {
            lock.withLock { released = true }
            semaphore.signal()
        }

        var isReleased: Bool { lock.withLock { released } }

        func pass(_ progress: IPTVImportProgress) {
            guard progress.stage == .catalogCommit, progress.entries > 0,
                  let entered = lock.withLock({ () -> (() -> Void)? in defer { onEnter = nil }; return onEnter })
            else { return }
            entered()
            _ = semaphore.wait(timeout: .now() + 30)
        }
    }

    private struct SavedGuide: IPTVGuideIndexLoading {
        func programmes(
            url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date, trustsGuideIDs: Bool,
            catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
            download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
        ) async throws -> [ServerLiveTVProgramme] { throw AppError.notFound }

        func cachedProgrammes(
            url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
            trustsGuideIDs: Bool, catalogRevision: String?,
            catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel]
        ) async throws -> [ServerLiveTVProgramme]? {
            channels.map {
                ServerLiveTVProgramme(id: $0.id, channelID: $0.id, title: $0.name, overview: nil, startDate: from, endDate: to)
            }
        }

        func invalidate() async {}
        func cancel() async {}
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

    func testSavingARefreshDoesNotHoldTuningGuideChannelsOrClose() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        @Sendable func serve(_ name: String) {
            IPTVFixture.state.handler = { request in
                let query = request.url?.query ?? ""
                let body = query.contains("action=get_live_streams")
                    ? "[" + (0..<1_000).map { #"{"stream_id":\#($0),"name":"\#(name) \#($0)","epg_channel_id":"c\#($0)"}"# }
                        .joined(separator: ",") + "]"
                    : query.contains("action=") ? "[]" : #"{"user_info":{"auth":1,"status":"Active"}}"#
                return (200, [:], Data(body.utf8))
            }
        }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test")), username: "fixture", password: "fixture"
        )
        let session = try UserSession(
            server: .init(id: "fixture", name: "Fixture", baseURL: credential.address, provider: .iptv),
            userID: "fixture", userName: "Fixture", deviceID: "fixture", accessToken: credential.encoded()
        )
        let gate = CommitGate()
        defer { gate.release() }
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "fixture", credentialRevision: .init(),
                localMediaContext: .init(accountID: "fixture", profileID: "fixture", profileNamespace: nil)
            ),
            cacheDirectory: root, configuration: IPTVFixture.configuration(), guideIndex: SavedGuide(),
            importProgress: { gate.pass($0) }
        )
        serve("Saved")
        let saved = try await provider.liveTVChannels()
        XCTAssertEqual(saved.count, 1_000)

        let committing = expectation(description: "Replacement is part-way through its commit")
        gate.hold { committing.fulfill() }
        serve("Updated")
        let refresh = Task { try await provider.refreshLiveTVAvailability() }
        await fulfillment(of: [committing], timeout: 10)

        let tuned = expectation(description: "Tune"), guide = expectation(description: "Guide")
        let listed = expectation(description: "Channels"), closed = expectation(description: "Close")
        let now = Date()
        let reads = [
            Task {
                let lease = try await provider.openLiveTVChannel(id: "live:7")
                await lease.close()
                tuned.fulfill()
            },
            Task {
                let rows = try await provider.liveTVGuide(channelIDs: ["live:7"], from: now, to: now.addingTimeInterval(3_600))
                XCTAssertEqual(rows.map(\.title), ["Saved 7"])
                guide.fulfill()
            },
            Task {
                let channels = try await provider.cachedLiveTVCatalog()?.channels
                XCTAssertEqual(channels, saved)
                listed.fulfill()
            }
        ]
        await fulfillment(of: [tuned, guide, listed], timeout: 5)
        let close = Task { await provider.teardown(); closed.fulfill() }
        await fulfillment(of: [closed], timeout: 5)
        XCTAssertFalse(gate.isReleased)
        gate.release()

        for read in reads { _ = try? await read.value }
        await close.value
        do {
            _ = try await refresh.value
            XCTFail("Closing must cancel the unfinished replacement.")
        } catch { XCTAssertTrue(error is CancellationError) }
        let reopened = try IPTVCatalog(
            url: root.appendingPathComponent(credential.identity.uuidString + ".sqlite"), key: credential.catalogKey
        )
        XCTAssertEqual(try reopened.record("live:7").item.title, "Saved 7")
    }
}

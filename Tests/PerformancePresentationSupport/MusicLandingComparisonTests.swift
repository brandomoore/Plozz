#if os(macOS) || os(iOS)
import CoreModels
import CoreNetworking
import FeatureMusicCore
import ProviderJellyfin
import XCTest
#if os(macOS)
import FeatureAuthCore
@testable import AppShellMac
#endif

@MainActor
final class MusicLandingComparisonTests: XCTestCase {
    private func makeSession() throws -> UserSession {
        let server = MediaServer(id: "music", name: "Music", baseURL: try XCTUnwrap(URL(string: "https://music.invalid")),
                                 provider: .jellyfin)
        return UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture")
    }

    private func cancelPendingRefresh(_ model: MusicLandingViewModel, http: LandingHTTP) async {
        let pending = expectation(description: "Refreshing history")
        let gate = AsyncStream.makeStream(of: Void.self)
        await http.holdHistory {
            pending.fulfill()
            var iterator = gate.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        let refresh = Task { await model.load(retryDelays: []) }
        await fulfillment(of: [pending], timeout: 3)
        refresh.cancel()
        gate.continuation.finish()
        await refresh.value
        XCTAssertTrue(model.hasPlaylists)
    }

    func testOnlySuccessfulEmptyRefreshClearsMusicAndItsSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = MusicLandingCache(directory: directory)
        let session = try makeSession()
        let http = LandingHTTP(visit: 0)
        let context = MusicContext(accounts: [.init(account: Account(id: "account", from: session),
                                                    provider: JellyfinProvider(session: session, http: http))])
        let key = context.landingCacheKey
        let initial = MusicLandingViewModel(context: context, cache: disk)
        await initial.load(retryDelays: [])
        let saved = await disk.snapshot(for: key)
        XCTAssertEqual(saved?.albums.count, 18)
        await http.respond(.failedHistory)
        let reopened = MusicLandingViewModel(context: context, cache: disk)
        await reopened.load(retryDelays: [])
        XCTAssertTrue(reopened.hasPlaylists)
        let afterFailure = await disk.snapshot(for: key)
        XCTAssertEqual(afterFailure, saved)
        await http.respond(.empty)
        await cancelPendingRefresh(reopened, http: http)
        let afterCancel = await disk.snapshot(for: key)
        XCTAssertEqual(afterCancel, saved)
        await reopened.load(retryDelays: [])
        XCTAssertEqual(reopened.state, .empty)
        let afterEmpty = await disk.snapshot(for: key)
        XCTAssertNil(afterEmpty)
        await http.respond(.failedHistory)
        let fresh = MusicLandingViewModel(context: context, cache: disk)
        await fresh.load(retryDelays: [])
        XCTAssertEqual(fresh.state, .failed(.serverUnreachable))

        let snapshot = try XCTUnwrap(saved)
        await disk.store(snapshot, for: key)
        await fresh.prefetch()
        let afterFailedPrefetch = await disk.snapshot(for: key)
        XCTAssertEqual(afterFailedPrefetch, saved)
        await http.respond(.empty)
        await fresh.prefetch()
        let afterEmptyPrefetch = await disk.snapshot(for: key)
        XCTAssertNil(afterEmptyPrefetch)
    }

    #if os(macOS)
    func testRetainedMacLandingSurvivesCancellationButNotConfirmedEmptyRefresh() async throws {
        let session = try makeSession()
        let http = LandingHTTP(visit: 0)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let owner = try MacLibrary(account: store.registerAuthenticatedSession(session).account, store: store, http: http)
        defer { owner.deactivate() }
        let section = MediaLibrary(id: "shelf", title: "Shelf", kind: .folder, isMusic: true)
        owner.libraries = [section]
        let model = owner.musicLanding(for: section)
        await model.load(retryDelays: [])
        XCTAssertTrue(model.hasPlaylists)
        await http.respond(.failedHistory)
        await model.load(retryDelays: [])
        XCTAssertTrue(owner.musicLanding(for: section).hasPlaylists)
        await http.respond(.empty)
        await cancelPendingRefresh(model, http: http)
        await model.load(retryDelays: [])
        XCTAssertEqual(owner.musicLanding(for: section).state, .empty)
    }
    #endif

    func testReopeningMusicPublishesOnlyTheMatchingSnapshotWhileRefreshingAllRails() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = MusicLandingCache(directory: directory)
        let session = try makeSession()
        let account = Account(id: "account", from: session)
        for iteration in 0...5 {
            let profile = "profile-\(iteration)"
            for cached in [false, true] {
                let cache: MusicLandingCache = cached ? disk : .ephemeral
                for visit in 0...1 {
                    let http = LandingHTTP(visit: visit)
                    let provider = JellyfinProvider(session: session, http: http)
                    let context = MusicContext(accounts: [.init(account: account, provider: provider)],
                                               visibleLibraryIDs: [account.id: ["shelf"]], profileID: profile)
                    try await check(MusicLandingViewModel(context: context, cache: cache), http: http,
                                    policy: cached ? "disk" : "ephemeral", iteration: iteration, visit: visit)
                }
            }
            #if os(macOS)
            let http = LandingHTTP(visit: 0)
            let store = AccountStore(secureStore: InMemorySecureStore())
            let owner = try MacLibrary(account: store.registerAuthenticatedSession(session).account, store: store,
                                       http: http, profileID: profile)
            defer { owner.deactivate() }
            let section = MediaLibrary(id: "shelf", title: "Shelf", kind: .folder, isMusic: true)
            owner.libraries = [section]
            for visit in 0...1 {
                await http.start(visit: visit)
                try await check(owner.musicLanding(for: section), http: http, policy: "mac", iteration: iteration, visit: visit)
            }
            let other = MediaLibrary(id: "other", title: "Other", kind: .folder, isMusic: true)
            XCTAssertNil(owner.musicLanding(for: other).state.value)
            #endif
        }
    }

    private func check(_ model: MusicLandingViewModel, http: LandingHTTP,
                       policy: String, iteration: Int, visit: Int) async throws {
        let start = ContinuousClock.now
        let load = Task { await model.load(retryDelays: []) }
        defer { load.cancel() }
        while model.state.value == nil, ContinuousClock.now - start < .seconds(3) {
            try await Task.sleep(for: .milliseconds(1))
        }
        let first = ContinuousClock.now - start
        let initial = try XCTUnwrap(model.state.value)
        await load.value
        let complete = ContinuousClock.now - start
        let final = try XCTUnwrap(model.state.value)
        let reads = await http.reads
        XCTAssertEqual(reads, 6)
        XCTAssertEqual(initial.albums.first?.title, "Album \(policy == "ephemeral" ? visit : 0)-0")
        XCTAssertEqual(final.albums.first?.title, "Album \(visit)-0")
        for content in [initial, final] {
            XCTAssertEqual([content.albums.count, content.artists.count, content.playlists.count,
                            content.recentlyPlayed.count], [18, 18, 18, 18])
        }
        print("MUSIC_LANDING iteration=\(iteration) policy=\(policy) visit=\(visit) first=\(first) complete=\(complete) reads=\(reads)")
    }

    private actor LandingHTTP: HTTPClient {
        enum Response { case populated, empty, failedHistory }
        private var responseMode = Response.populated
        private var historyGate: (@Sendable () async -> Void)?
        private var visit: Int
        private(set) var reads = 0

        init(visit: Int) { self.visit = visit }

        func holdHistory(_ gate: @escaping @Sendable () async -> Void) { historyGate = gate }

        func respond(_ mode: Response) {
            responseMode = mode
            reads = 0
        }

        func start(visit: Int) {
            self.visit = visit
            reads = 0
        }

        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            let type = endpoint.path.hasSuffix("/Artists") ? "MusicArtist"
                : endpoint.queryItems.first { $0.name == "IncludeItemTypes" }?.value
            guard let type, ["Audio", "MusicArtist", "MusicAlbum", "Playlist"].contains(type),
                  let response = HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)
            else { throw AppError.invalidResponse }
            reads += 1
            if type == "Audio", let gate = historyGate {
                historyGate = nil
                await gate()
            }
            if responseMode == .failedHistory, type == "Audio" { throw AppError.serverUnreachable }
            if responseMode != .populated {
                return (Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8), response)
            }
            try await Task.sleep(for: .milliseconds(60))
            let name = type == "MusicAlbum" ? "Album" : type
            let items = (0..<18).map { index in
                """
                {"Id":"\(type)-\(index)","Type":"\(type)","Name":"\(name) \(visit)-\(index)",
                 "UserData":{"LastPlayedDate":"2026-06-01T00:00:00Z"}}
                """
            }
            return (Data(#"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":18}"#.utf8), response)
        }
    }
}
#endif

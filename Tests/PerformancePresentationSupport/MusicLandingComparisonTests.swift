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
    func testReopeningMusicPublishesOnlyTheMatchingSnapshotWhileRefreshingAllRails() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = MusicLandingCache(directory: directory)
        let server = MediaServer(id: "music", name: "Music", baseURL: try XCTUnwrap(URL(string: "https://music.invalid")),
                                 provider: .jellyfin)
        let session = UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture")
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
        private var visit: Int
        private(set) var reads = 0

        init(visit: Int) { self.visit = visit }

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

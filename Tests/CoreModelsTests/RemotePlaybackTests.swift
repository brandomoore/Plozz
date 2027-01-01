import XCTest
@testable import CoreModels

@MainActor
final class RemotePlaybackTests: XCTestCase {
    private actor Source: RemotePlaybackControlling {
        nonisolated let kind: ProviderKind = .jellyfin
        nonisolated let trackerWatchHistory: TrackerWatchHistory?
        nonisolated let session = UserSession(
            server: .init(id: "s", name: "S", baseURL: URL(string: "https://example.test")!, provider: .jellyfin),
            userID: "u", userName: "U", deviceID: "d", accessToken: "t"
        )
        private let failure: AppError
        private(set) var connections = 0

        init(failure: AppError, history: TrackerWatchHistory? = nil) {
            self.failure = failure
            trackerWatchHistory = history
        }

        func receiveRemoteCommands(for playback: RemotePlayback) async throws {
            connections += 1
            if connections == 3 { _ = await playback.perform(.pause) }
            throw connections < 4 ? failure : .notFound
        }

        func libraries() async throws -> [MediaLibrary] { [] }
        func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
        func latest(limit: Int) async throws -> [MediaItem] { [] }
        func item(id: String) async throws -> MediaItem { MediaItem(id: id, title: "", kind: .movie) }
        func children(of itemID: String) async throws -> [MediaItem] { [] }
        func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
            MediaPage(items: [], startIndex: 0, totalCount: 0)
        }
        func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
        func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
        func playbackInfo(for itemID: String, mediaSourceID: String?, forceTranscode: Bool) async throws -> PlaybackRequest {
            throw AppError.notFound
        }
        func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
        nonisolated func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
    }

    func testReconnectsAfterDropsAndStopsWhenTheServerHasNoRemoteControl() async throws {
        let source = Source(failure: .serverUnreachable)
        var commands: [RemotePlaybackCommand] = []
        let listener = RemotePlaybackListener()
        listener.start(RemotePlayback(sessionID: nil) { commands.append($0); return true },
                       provider: source, retryDelay: { _ in .milliseconds(1) })
        let deadline = ContinuousClock.now + .seconds(3)
        while await source.connections < 4, .now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(30))
        let connections = await source.connections
        XCTAssertEqual(connections, 4)
        XCTAssertEqual(commands, [.pause])
        listener.stop()
    }

    func testTrackerOnlyHistoryNeverConnects() async throws {
        let history = TrackerWatchHistory()
        history.setEnabled(true)
        let source = Source(failure: .serverUnreachable, history: history)
        let listener = RemotePlaybackListener()
        listener.start(RemotePlayback(sessionID: nil) { _ in true }, provider: source,
                       retryDelay: { _ in .milliseconds(1) })
        try await Task.sleep(for: .milliseconds(30))
        let connections = await source.connections
        XCTAssertEqual(connections, 0)
    }
}

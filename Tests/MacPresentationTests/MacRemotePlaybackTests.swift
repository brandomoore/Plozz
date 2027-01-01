import CoreModels
import FeatureAuthCore
import SwiftUI
import XCTest
@testable import AppShellMac
@testable import EnginePlozzigenMac

@MainActor
final class MacRemotePlaybackTests: XCTestCase {
    func testServerCommandsControlTheVideoAndCloseIt() async throws {
        let movie = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let media = try Data(contentsOf: movie)
        let listener = try LoopbackHTTPServer { request in
            guard request.target.hasPrefix("/Videos/") else {
                return await MacPlaybackTests.OriginalFixture().response(request, media: media)
            }
            return MacPlaybackTests.mediaResponse(request, media: media, type: "video/mp4", etag: "\"fixture\"")
        }
        addTeardownBlock { await listener.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: suite, name: "Local", baseURL: try await listener.start(), provider: .jellyfin)
        try session.connect(.init(server: server, userID: "fixture", userName: "Fixture", deviceID: suite, accessToken: "fixture"))
        let viewer = try XCTUnwrap(session.viewer)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        window.contentView = NSHostingView(rootView: MacRootView(session: session))
        window.orderBack(nil)
        defer { session.closePlayer(); session.library?.deactivate(); window.close() }

        var item = MediaItem(id: "fixture", title: "Fixture", kind: .movie)
        item = item.taggingSource(try XCTUnwrap(session.library?.account.id))
        session.play(item, version: MediaVersion(id: "source", container: "mp4"))
        try await eventually("playback", failure: { [session.player?.state as Any, session.failure as Any, session.busy, session.needsSetup, session.player?.failed as Any] }) { session.player?.state == .playing || session.failure != nil }
        XCTAssertNil(session.failure)
        let player = try XCTUnwrap(session.player)
        let perform = try XCTUnwrap(player.onRemoteCommand)
        XCTAssertTrue(perform(.pause))
        try await eventually("pause") { player.state == .paused }
        XCTAssertTrue(perform(.pause))
        XCTAssertEqual(player.state, .paused)
        XCTAssertTrue(perform(.togglePlayPause))
        try await eventually("resume") { player.state == .playing }
        try await eventually("duration") { player.engine.duration > 0 }
        let target = player.engine.duration / 2
        XCTAssertTrue(perform(.seek(target)))
        try await eventually("seek") { player.state == .playing && player.engine.currentTime >= target - 1 }
        XCTAssertFalse(perform(.next))
        XCTAssertTrue(perform(.stop))
        XCTAssertNil(session.player)
        XCTAssertFalse(perform(.play), "A closed player must not answer")
        await player.stop()?.value
        let reported = await listener.requests.map(\.target).filter { $0.hasPrefix("/Sessions/Playing") }
        XCTAssertEqual(reported.last, "/Sessions/Playing/Stopped")
    }

    private func eventually(_ what: String, failure: () -> Any? = { nil }, until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !done() {
            guard ContinuousClock.now < deadline else { XCTFail("No \(what): \(String(describing: failure()))"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

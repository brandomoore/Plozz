import CoreModels
import XCTest
#if os(macOS)
import AppKit
import SwiftUI
@testable import EnginePlozzigenMac
#else
import UIKit
@testable import EnginePlozzigen
@testable import FeaturePlayback
#endif

@MainActor
final class PlaybackComparisonTests: XCTestCase {
    func testMutedHDPlaybackAndBidirectionalSeeks() async throws {
        let bundle = Bundle(for: Self.self)
        #if os(macOS)
        let url = try XCTUnwrap(bundle.url(forResource: "glow-hd", withExtension: "mp4"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        #else
        let url = try XCTUnwrap(bundle.url(forResource: "Fixtures", withExtension: nil)).appendingPathComponent("glow-hd.mp4")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        #endif
        let cpu = clock()
        let wall = ContinuousClock.now
        for cycle in 1...5 {
            let start = ContinuousClock.now
            #if os(macOS)
            let player = try MacPlayer(url: url, title: "Synthetic video")
            player.volume = 0
            let host = NSHostingController(rootView: MacPlayerView(player: player, close: {}))
            window.contentViewController = host
            window.setContentSize(.init(width: 960, height: 540))
            defer { player.stop(); window.contentViewController = nil }
            let ready = { player.engine.hasFirstFrameReadyForDisplay && player.state == .playing && !player.engine.isSeeking }
            let position = { player.engine.currentTime }
            #else
            let player = try PlozzigenVideoEngine()
            player.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true))
            let controller = PlayerInputViewController(engine: player, model: PlayerControlsModel(), actions: PlayerActions())
            controller.loadViewIfNeeded()
            controller.attachVideoSurface()
            window.rootViewController = controller
            window.makeKeyAndVisible()
            defer { player.stop(); window.rootViewController = nil }
            await player.load(request: PlaybackRequest(item: MediaItem(id: "comparison", title: "Synthetic video", kind: .movie),
                                                       streamURL: url), startPosition: 0)
            let ready = { player.isPlaybackPositionReady && !player.isPaused }
            let position = { player.currentTime }
            #endif
            try await waitFor(ready)
            let frame = start.duration(to: .now)
            try await waitFor { position() >= 1 }
            print("PLAYBACK_COMPARE cycle=\(cycle) frame=\(frame)")
            for target in [11.0, 3, 24, 7] {
                let seek = ContinuousClock.now
                #if os(macOS)
                let operation = try XCTUnwrap(player.seek(target))
                await operation.value
                #else
                await player.seek(to: target)
                #endif
                try await waitFor { ready() && abs(position() - target) < 0.5 }
                let elapsed = seek.duration(to: .now)
                let landed = position()
                try await waitFor { ready() && position() > landed + 0.25 }
                print("PLAYBACK_COMPARE cycle=\(cycle) target=\(target) seek=\(elapsed) advancing=\(seek.duration(to: .now))")
            }
        }
        var usage = rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF, &usage), 0)
        print("PLAYBACK_COMPARE wall=\(wall.duration(to: .now)) cpu=\(Double(clock() - cpu) / Double(CLOCKS_PER_SEC)) peakRSS=\(usage.ru_maxrss)")
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw XCTWaiterError.timeout }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private enum XCTWaiterError: Error { case timeout }
}

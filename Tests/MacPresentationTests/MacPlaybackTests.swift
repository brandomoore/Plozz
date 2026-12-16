import AppKit
import SwiftUI
import XCTest
@testable import AppShellMac
@testable import EnginePlozzigenMac

@MainActor
final class MacPlaybackTests: XCTestCase {
    private func eventually(_ description: String, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail(description)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func key(_ characters: String, code: UInt16, in window: NSWindow, repeatKey: Bool = false) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil,
                                                   characters: characters, charactersIgnoringModifiers: characters,
                                                   isARepeat: repeatKey, keyCode: code))
        NSApp.sendEvent(event)
    }

    func testPlayerWindowKeyboardAndMutedPlayback() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let session = MacSession()
        let start = ContinuousClock.now
        session.open(url)
        let player = try XCTUnwrap(session.player)
        player.volume = 0
        let host = NSHostingController(rootView: MacRootView(session: session))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setContentSize(.init(width: 960, height: 540))
        window.collectionBehavior = .fullScreenPrimary
        window.makeKeyAndOrderFront(nil)
        defer {
            session.closePlayer()
            window.close()
        }
        try await eventually("No displayed frame") {
            player.window === window && player.engine.hasFirstFrameReadyForDisplay && player.state == .playing
        }
        print("MAC_METRIC first-frame \(start.duration(to: .now))")
        XCTAssertEqual(player.engine.volume, 0)
        try await eventually("Playback clock did not advance") { player.engine.currentTime > 0.3 }
        try await eventually("Controls stayed visible while playing") { !player.controls }
        let editor = NSTextView(frame: .init(x: 0, y: 0, width: 200, height: 40))
        host.view.addSubview(editor)
        XCTAssertTrue(window.makeFirstResponder(editor))
        try key("f", code: 3, in: window)
        XCTAssertFalse(window.styleMask.contains(.fullScreen))
        XCTAssertEqual(editor.string, "f")
        editor.removeFromSuperview()
        window.makeFirstResponder(nil)
        try key(" ", code: 49, in: window)
        try await eventually("Space did not pause") { player.state == .paused }
        XCTAssertTrue(player.controls)
        let pausedAt = player.engine.currentTime
        let seekStart = ContinuousClock.now
        try key("\u{f703}", code: 124, in: window)
        try await eventually("Right arrow did not seek") {
            abs(player.engine.currentTime - pausedAt - 10) < 1 && !player.engine.isSeeking && player.state == .paused
        }
        print("MAC_METRIC paused-seek \(seekStart.duration(to: .now))")
        try key("\u{f702}", code: 123, in: window)
        try await eventually("Left arrow did not seek") {
            abs(player.engine.currentTime - pausedAt) < 1 && !player.engine.isSeeking && player.state == .paused
        }
        try key("f", code: 3, in: window, repeatKey: true)
        XCTAssertFalse(window.styleMask.contains(.fullScreen))
        let entered = expectation(forNotification: NSWindow.didEnterFullScreenNotification, object: window)
        try key("f", code: 3, in: window)
        await fulfillment(of: [entered], timeout: 6)
        XCTAssertTrue(window.styleMask.contains(.fullScreen))
        let exited = expectation(forNotification: NSWindow.didExitFullScreenNotification, object: window)
        try key("f", code: 3, in: window)
        await fulfillment(of: [exited], timeout: 6)
        XCTAssertFalse(window.styleMask.contains(.fullScreen))
        try key(" ", code: 49, in: window)
        try await eventually("Space did not resume") { player.state == .playing }
        try key("\u{1b}", code: 53, in: window)
        XCTAssertNil(session.player)
        XCTAssertEqual(player.engine.state, .idle)
    }

    func testRepeatedMutedHDPlaybackAndTeardown() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let session = MacSession()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 960, height: 540),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { session.closePlayer(); window.close() }
        let runStart = ContinuousClock.now
        let cpuStart = clock()
        for cycle in 1...5 {
            weak var released: MacPlayer?
            let start = ContinuousClock.now
            do {
                session.open(url)
                let player = try XCTUnwrap(session.player)
                released = player
                player.volume = 0
                window.contentView = NSHostingView(rootView: MacPlayerView(player: player, close: session.closePlayer))
                try await eventually("No first frame") { player.engine.hasFirstFrameReadyForDisplay && player.state == .playing }
                let frame = start.duration(to: .now)
                try await eventually("No sustained playback") { player.engine.currentTime >= 1 }
                XCTAssertEqual(player.engine.volume, 0)
                let seekStart = ContinuousClock.now
                player.skip(10)
                try await eventually("Seek failed") {
                    player.engine.currentTime >= 10 && player.engine.currentTime < 14 &&
                        !player.engine.isSeeking && player.state == .playing
                }
                print("MAC_RUN cycle=\(cycle) frame=\(frame) seek=\(seekStart.duration(to: .now))")
                session.closePlayer()
                window.contentView = nil
                XCTAssertEqual(player.engine.state, .idle)
            }
            try await eventually("The player survived teardown") { released == nil }
        }
        var usage = rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF, &usage), 0)
        let cpu = Double(clock() - cpuStart) / Double(CLOCKS_PER_SEC)
        print("MAC_USAGE wall=\(runStart.duration(to: .now)) cpu=\(cpu) peakRSS=\(usage.ru_maxrss)")
    }
}

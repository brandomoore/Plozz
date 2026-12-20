import AppKit
import Combine
import SwiftUI
import XCTest

@MainActor
extension XCTestCase {
    /// Only the disposable runner may take focus. Local offscreen probes never do.
    func prepareInteractiveFixture() {
        if ProcessInfo.processInfo.environment["PLOZZ_INTEL_UI_RUNNER"] == "1", !NSApp.isActive {
            NSApp.activate()
        }
    }

    var fixtureSpaceStalls: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["PLOZZ_INTEL_UI_RUNNER"] == "1" && environment["PLOZZ_STALLED_SPACE"] == "1"
    }

    func toggleFixtureFullscreen(_ window: NSWindow, entering: Bool) async throws {
        let entry = fixtureSpaceStalls ? NSWindow.willEnterFullScreenNotification : NSWindow.didEnterFullScreenNotification
        let name = entering ? entry : NSWindow.didExitFullScreenNotification
        var finished = false
        let observer = NotificationCenter.default.publisher(for: name, object: window)
            .sink { _ in finished = true }
        defer { observer.cancel() }
        // Start the Space transition in AppKit's event loop, outside the test's key dispatch.
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let key = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
            NSApp.postEvent(key, atStart: false)
        }
        let deadline = ContinuousClock.now + .seconds(6)
        while !finished || (entering && window.frame != window.screen?.frame) {
            guard ContinuousClock.now < deadline else {
                XCTFail("No \(name.rawValue): window \(window.frame), screen \(String(describing: window.screen?.frame))")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(window.styleMask.contains(.fullScreen), entering)
    }

    /// Draw into an AppKit bitmap rather than asking ImageRenderer for a Metal-backed texture.
    func fixtureBitmap(_ content: some View) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: content)
        let panel = offscreenWindow(size: host.fittingSize)
        panel.contentView = host
        defer { panel.close() }
        return try renderedShelf(host)
    }

    func fixtureTIFF(_ content: some View) throws -> Data {
        try XCTUnwrap(fixtureBitmap(content).tiffRepresentation)
    }

    /// Keep the window ordered so SwiftUI runs its normal appearance and layout
    /// lifecycle, but don't take focus or show the fixture on any display.
    func offscreenWindow(size: CGSize) -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.alphaValue = 0
        let edge = NSScreen.screens.map(\.frame.maxX).max() ?? 0
        panel.setFrameOrigin(.init(x: edge + 100, y: 0))
        return panel
    }
}

@MainActor
func renderedShelf(_ view: NSView) throws -> NSBitmapImageRep {
    view.layoutSubtreeIfNeeded()
    view.window?.displayIfNeeded()
    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    return bitmap
}

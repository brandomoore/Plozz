import AppKit
import XCTest

@MainActor
extension XCTestCase {
    /// Only the disposable runner may take focus. Local offscreen probes never do.
    func prepareInteractiveFixture() {
        if ProcessInfo.processInfo.environment["PLOZZ_INTEL_UI_RUNNER"] == "1", !NSApp.isActive {
            NSApp.activate()
        }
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

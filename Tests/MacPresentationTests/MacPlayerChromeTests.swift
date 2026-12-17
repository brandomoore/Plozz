import AppKit
import CoreModels
import ScreenCaptureKit
import SwiftUI
import XCTest
@testable import EnginePlozzigenMac

@MainActor
final class MacPlayerChromeTests: XCTestCase {
    func testMutedPlayerChromeOnBrightFrames() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        var settings = PlaybackSettings.default
        settings.skipBackwardInterval = .fifteen
        settings.skipForwardInterval = .thirty
        let player = try MacPlayer(url: url, title: "Beyond the Horizon", settings: settings)
        player.volume = 0
        XCTAssertEqual(player.engine.volume, 0)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 480),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MacPlayerView(player: player, close: {}))
        window.makeKeyAndOrderFront(nil)
        defer { player.stop(); window.close() }
        try await waitFor("No first frame") {
            player.state == .playing && player.engine.hasFirstFrameReadyForDisplay && player.engine.currentTime > 0
        }
        player.toggle()
        try await waitFor("Could not pause fixture") { player.state == .paused }
        let seek = try XCTUnwrap(player.seek(17))
        await seek.value
        try await waitFor("Could not seek fixture") {
            player.state == .paused && abs(player.engine.currentTime - 17) < 0.5
        }
        let surface = try XCTUnwrap(window.contentView)
        let timeline = try XCTUnwrap(timeline(in: surface))
        let play = CGPoint(x: surface.bounds.midX - 264, y: timeline.convert(timeline.bounds, to: nil).midY)
        try click(window, at: play)
        try await waitFor("Bottom Play did not resume playback") { player.state == .playing }
        try click(window, at: play)
        try await waitFor("Bottom Pause did not pause playback") { player.state == .paused }
        let beforeSkip = player.engine.currentTime
        try click(window, at: .init(x: play.x - 32, y: play.y))
        try await waitFor("Skip Back lost the configured interval") {
            abs(player.engine.currentTime - (beforeSkip - 15)) < 0.5 && player.pendingPosition == nil
        }
        try click(window, at: .init(x: play.x + 32, y: play.y))
        try await waitFor("Skip Forward lost the configured interval") {
            abs(player.engine.currentTime - (beforeSkip + 15)) < 0.5 && player.pendingPosition == nil
        }
        await player.seek(17)?.value
        try await waitFor("Could not restore the paused fixture") {
            player.state == .paused && abs(player.engine.currentTime - 17) < 0.5
        }

        // cacheDisplay omits the hardware-decoded layer. Keep the paused engine's
        // real timeline, but put known, bright pixels behind the production overlay.
        let sizes = [CGSize(width: 760, height: 480), CGSize(width: 1240, height: 800)]
        for scheme in [ColorScheme.light, .dark] {
            let mode = scheme == .light ? "light" : "dark"
            window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
            for size in sizes {
                let name = "PlayerChrome-\(mode)-\(Int(size.width))"
                let host = NSHostingView(rootView: Frame(player: player, visible: true, scheme: scheme))
                host.sizingOptions = []
                window.contentView = host
                window.setContentSize(size)
                try await waitFor("Timeline missing at \(name)") {
                    host.layoutSubtreeIfNeeded()
                    return self.timeline(in: host)?.isEnabled == true
                }
                let slider = try XCTUnwrap(self.timeline(in: host))
                XCTAssertGreaterThan(slider.bounds.width, 280)
                XCTAssertLessThan(slider.bounds.width, 480)
                XCTAssertEqual(slider.doubleValue, 17, accuracy: 0.5)
                XCTAssertEqual(slider.trackFillColor, .labelColor)
                let fields = try XCTUnwrap((slider.superview as? NSStackView)?.arrangedSubviews.compactMap { $0 as? NSTextField })
                XCTAssertEqual(fields.count, 2)
                XCTAssertTrue(fields.last?.stringValue.hasPrefix("−") == true)
                XCTAssertEqual(fields.first?.stringValue, slider.accessibilityValueDescription())
                let track = slider.convert(slider.bounds, to: nil)
                XCTAssertLessThan(track.maxY, 60)
                XCTAssertGreaterThan(track.minY, 10)
                let shown = try capture(host, name: name)
                if ProcessInfo.processInfo.environment["PLOZZ_CAPTURE_PLAYER_GLASS"] == "1" {
                    try await captureCompositedPlayer(window, name: name)
                }
                let cell = try XCTUnwrap(slider.cell as? NSSliderCell)
                let native = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
                native.controlSize = .regular
                native.frame.size = track.size
                let regular = try XCTUnwrap(native.cell as? NSSliderCell)
                XCTAssertLessThanOrEqual(cell.barRect(flipped: slider.isFlipped).height, regular.barRect(flipped: native.isFlipped).height)
                XCTAssertLessThan(cell.knobRect(flipped: slider.isFlipped).height, regular.knobRect(flipped: native.isFlipped).height)
                for offset: CGFloat in [-13, 13] {
                    let point = CGPoint(x: track.midX, y: track.midY + offset)
                    XCTAssertTrue(host.hitTest(try XCTUnwrap(host.superview).convert(point, from: nil)) === slider,
                                  "A thin timeline must keep its pointer target at \(name)")
                }
                if scheme == .dark && size == sizes.first {
                    XCTAssertTrue(window.makeFirstResponder(slider))
                    _ = try capture(host, name: "\(name)-keyboard")
                    window.makeFirstResponder(nil)
                    player.scrubbing = true
                    host.layoutSubtreeIfNeeded()
                    _ = try capture(host, name: "\(name)-scrubbing")
                    XCTAssertTrue(self.timeline(in: host) === slider, "Scrubbing must not replace the tracking slider")
                    player.scrubbing = false
                }
                host.rootView = Frame(player: player, visible: false, scheme: scheme)
                try await waitFor("Hidden controls still expose a timeline") {
                    host.layoutSubtreeIfNeeded()
                    return self.timeline(in: host) == nil
                }
                let clean = try capture(host, name: "\(name)-hidden")
                try assertPictureUnobstructed(shown, clean: clean, size: size, name: name)
            }
        }
        XCTAssertEqual(player.engine.volume, 0)
    }

    private struct Frame: View {
        let player: MacPlayer
        let visible: Bool
        let scheme: ColorScheme

        var body: some View {
            LinearGradient(colors: [Color(red: 0.21, green: 0.52, blue: 0.93), .white,
                                    Color(red: 1, green: 0.68, blue: 0.31)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay { MacVideoChrome(player: player, visible: visible, close: {}) }
                .ignoresSafeArea()
                .environment(\.colorScheme, scheme)
                .transaction { $0.disablesAnimations = true }
        }
    }

    private func timeline(in view: NSView) -> NSSlider? {
        if let slider = view as? NSSlider, slider.accessibilityIdentifier() == "playback-position" { return slider }
        for child in view.subviews {
            if let slider = timeline(in: child) { return slider }
        }
        return nil
    }

    private func assertPictureUnobstructed(_ shown: NSBitmapImageRep, clean: NSBitmapImageRep,
                                           size: CGSize, name: String) throws {
        let scale = CGFloat(shown.pixelsWide) / size.width
        var maximumChange: CGFloat = 0
        for row in stride(from: 80, to: Int(size.height) - 80, by: 8) {
            for column in stride(from: 8, to: Int(size.width) - 8, by: 8) {
                let x = Int(CGFloat(column) * scale)
                let y = Int(CGFloat(row) * scale)
                let before = try XCTUnwrap(clean.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let after = try XCTUnwrap(shown.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                maximumChange = max(maximumChange, abs(after.redComponent - before.redComponent),
                                    abs(after.greenComponent - before.greenComponent), abs(after.blueComponent - before.blueComponent))
            }
        }
        XCTAssertLessThan(maximumChange, 0.02, "Showing controls covered or dimmed the picture at \(name)")
    }

    private func captureCompositedPlayer(_ window: NSWindow, name: String) async throws {
        // Only the app's synthetic fixture window. cacheDisplay omits the system glass itself.
        let content = try await SCShareableContent.currentProcess
        let target = try XCTUnwrap(content.windows.first {
            $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
        })
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width * window.backingScaleFactor)
        configuration.height = Int(window.frame.height * window.backingScaleFactor)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        try attach(NSBitmapImageRep(cgImage: image), name: "Glass\(name)")
    }

    private func capture(_ view: NSView, name: String) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        view.window?.displayIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try attach(bitmap, name: name)
        return bitmap
    }

    private func attach(_ bitmap: NSBitmapImageRep, name: String) throws {
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitFor(_ description: String, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail(description)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

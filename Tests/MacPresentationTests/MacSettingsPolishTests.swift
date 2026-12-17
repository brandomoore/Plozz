import AppKit
import CoreModels
import FeatureAuthCore
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacSettingsPolishTests: XCTestCase {
    func testSettingsPagesFadeOnlyWhenMotionIsEnabled() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "fixture", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .plex)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        defer { session.library?.deactivate() }
        session.viewer?.appearance.theme = .dark
        session.viewer?.appearance.gradientEnabled = false
        for reduced in [false, true] {
            let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .playback)
                .defaultAppStorage(defaults).environment(\._accessibilityReduceMotion, reduced))
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 560, height: 580),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.contentView = host
            window.orderFront(nil)
            defer { window.close() }
            func previewChroma() throws -> CGFloat {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                // The orange sky in Home's thumbnail preview is rendered synchronously.
                let rect = CGRect(x: 230, y: host.isFlipped ? 138 : 438, width: 4, height: 4)
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
                host.cacheDisplay(in: rect, to: bitmap)
                let color = try XCTUnwrap(bitmap.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))
                return color.redComponent - color.blueComponent
            }
            XCTAssertLessThan(try previewChroma(), 0.05)
            try click(window, at: .init(x: 180, y: 558))
            let deadline = ContinuousClock.now + .seconds(3)
            var blended = false
            while true {
                let chroma = try previewChroma()
                if chroma > 0.42 { break }
                if chroma > 0.08 { blended = true }
                guard ContinuousClock.now < deadline else { return XCTFail("Home settings did not appear: \(chroma)") }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(blended, !reduced)
        }
    }

    func testAutoplaySwitchUsesSystemAccentInActiveSettings() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "fixture", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .plex)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let viewer = try XCTUnwrap(session.viewer)
        let accent = try XCTUnwrap(NSColor.controlAccentColor.usingColorSpace(.sRGB))
        for theme in [AppTheme.light, .dark] {
            viewer.appearance.theme = theme
            for active in [false, true] {
                let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .playback)
                    .defaultAppStorage(defaults)
                    .environment(\.appearsActive, active)
                    .transaction { $0.disablesAnimations = true })
                host.sizingOptions = []
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 580),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.animationBehavior = .none
                window.appearance = NSAppearance(named: theme == .dark ? .darkAqua : .aqua)
                window.contentView = host
                if active { window.makeKeyAndOrderFront(nil) } else { window.orderFront(nil) }
                defer { window.close() }

                viewer.playback.settings.autoPlayNextEpisode = false
                for enabled in [false, true] {
                    if enabled {
                        try click(window, at: host.convert(.init(x: 512, y: host.isFlipped ? 112 : 468), to: nil))
                        XCTAssertTrue(viewer.playback.settings.autoPlayNextEpisode)
                    }
                    let name = "Autoplay\(enabled ? "On" : "Off")-\(active ? "active" : "inactive")-\(theme.rawValue)-560"
                    let track = try await captureAutoplaySwitch(in: host, enabled: enabled, name: name)
                    // Graphite is itself neutral.
                    if !enabled || accent.saturationComponent < 0.15 {
                        XCTAssertLessThan(track.saturationComponent, 0.18, name)
                    } else {
                        XCTAssertGreaterThan(track.saturationComponent, accent.saturationComponent * 0.4, name)
                        let difference = abs(track.hueComponent - accent.hueComponent)
                        XCTAssertLessThan(min(difference, 1 - difference), 0.08, name)
                    }
                }
                try click(window, at: host.convert(.init(x: 66, y: host.isFlipped ? 112 : 468), to: nil))
                XCTAssertFalse(viewer.playback.settings.autoPlayNextEpisode, "The visible label must also toggle Autoplay")
            }
        }
    }

    private func captureAutoplaySwitch(in host: NSView, enabled: Bool, name: String) async throws -> NSColor {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            host.window?.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
            // Wait for the thumb to reach the requested side before sampling the exposed track.
            var samples: [NSColor] = []
            for y in 90...145 {
                func pixel(_ x: CGFloat) throws -> NSColor {
                    try XCTUnwrap(bitmap.colorAt(x: Int(x * scale), y: Int(CGFloat(y) * scale))?.usingColorSpace(.sRGB))
                }
                let thumb = try pixel(enabled ? 522 : 502)
                let track = try pixel(enabled ? 502 : 522)
                if min(thumb.redComponent, thumb.greenComponent, thumb.blueComponent) > 0.94,
                   min(track.redComponent, track.greenComponent, track.blueComponent) < 0.9 {
                    samples.append(track)
                }
            }
            if samples.count >= 7 {
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                attachment.name = name
                attachment.lifetime = .keepAlways
                add(attachment)
                return samples[samples.count / 2]
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Autoplay switch did not render \(name)")
        throw AppError.invalidResponse
    }

    func testNeverHidesDelayWithoutLosingTheDeviceSetting() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(3.75, forKey: PlaybackControlsDelay.storageKey)
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let viewer = try XCTUnwrap(session.viewer)
        viewer.appearance.theme = .dark
        viewer.appearance.gradientEnabled = false
        let size = CGSize(width: 560, height: 580)
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .playback)
            .defaultAppStorage(defaults)
            .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }

        func rendersDelayThumb() throws -> Bool {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / size.width
            // SwiftUI need not host an NSSlider. At 3.75 seconds the bright thumb
            // sits in the clear band between the Player labels and menu values.
            for y in stride(from: 95, through: 205, by: 3) {
                var run = 0
                for x in stride(from: 230, through: 330, by: 2) {
                    let pixel = try XCTUnwrap(bitmap.colorAt(x: Int(CGFloat(x) * scale),
                                                             y: Int(CGFloat(y) * scale))?.usingColorSpace(.sRGB))
                    run = pixel.brightnessComponent > 0.8 ? run + 2 : 0
                    if run >= 10 { return true }
                }
            }
            return false
        }
        for mode in [PlaybackControlsAutoHide.whilePlaying, .never, .whilePlayingOrPaused] {
            viewer.playback.settings.controlsAutoHide = mode
            await Task.yield()
            let deadline = ContinuousClock.now + .seconds(3)
            while try rendersDelayThumb() != (mode != .never) {
                guard ContinuousClock.now < deadline else {
                    return XCTFail("Incorrect auto-hide delay visibility for \(mode)")
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(PlaybackControlsDelay.seconds(after: .playPause, in: defaults), 3.75)
            XCTAssertEqual(PlaybackControlsDelay.seconds(after: .interaction, in: defaults), 4)
        }
    }
}

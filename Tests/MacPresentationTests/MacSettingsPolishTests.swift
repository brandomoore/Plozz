import AppKit
import CoreModels
import FeatureAuthCore
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacSettingsPolishTests: XCTestCase {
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
            XCTAssertEqual(PlaybackControlsDelay.seconds(in: defaults), 3.75)
        }
    }
}

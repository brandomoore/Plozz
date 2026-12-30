import AppKit
import AVFoundation
@testable import AppShellMac
import Combine
import CoreModels
import FeatureAuthCore
import ProviderJellyfin
import ProviderPlex
import ScreenCaptureKit
import SharedRendering
import SwiftUI
import XCTest
@testable import EnginePlozzigenMac
@testable import PlozzMac

@MainActor
func renderedShelf(_ view: NSView) throws -> NSBitmapImageRep {
    view.layoutSubtreeIfNeeded()
    view.window?.displayIfNeeded()
    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    return bitmap
}

@MainActor
func compositedFixture(_ window: NSWindow) async throws -> NSBitmapImageRep {
    // Only the app's synthetic fixture window. cacheDisplay omits system glass and hardware layers.
    let content: SCShareableContent
    do { content = try await SCShareableContent.currentProcess }
    catch {
        XCTFail("Cannot enumerate fixture windows: \((error as NSError).domain) \((error as NSError).code)")
        throw error
    }
    let target = try XCTUnwrap(content.windows.first {
        $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
    })
    let filter = SCContentFilter(desktopIndependentWindow: target)
    let configuration = SCStreamConfiguration()
    configuration.width = Int(window.frame.width * window.backingScaleFactor)
    configuration.height = Int(window.frame.height * window.backingScaleFactor)
    configuration.showsCursor = false
    configuration.ignoreShadowsSingleWindow = true
    configuration.includeChildWindows = false
    let image: CGImage
    do { image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) }
    catch {
        XCTFail("Cannot capture the fixture window: \((error as NSError).domain) \((error as NSError).code)")
        throw error
    }
    return NSBitmapImageRep(cgImage: image)
}

@MainActor
private func playerTabFrame(_ id: String, in host: NSView) async throws -> CGRect {
    func frame(in view: NSView) -> CGRect? {
        guard !view.isHidden else { return nil }
        if view.identifier?.rawValue == "player-tab-\(id)" {
            return view.convert(view.bounds, to: nil)
        }
        for child in view.subviews {
            if let match = frame(in: child) { return match }
        }
        return nil
    }
    let deadline = ContinuousClock.now + .seconds(5)
    while true {
        host.layoutSubtreeIfNeeded()
        if let rect = frame(in: host), !rect.isEmpty { return rect }
        guard ContinuousClock.now < deadline else {
            XCTFail("Missing player tab: \(id)")
            throw AppError.invalidResponse
        }
        try await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor
func selectPlayerTab(_ id: String, in host: NSView) async throws {
    let rect = try await playerTabFrame(id, in: host)
    try click(XCTUnwrap(host.window), at: .init(x: rect.midX, y: rect.midY))
}

@MainActor
final class MacPlayerChromeTests: XCTestCase {
    private func areas(_ view: NSView) -> [MacPlayerTrackingArea.Surface] {
        if let surface = view as? MacPlayerTrackingArea.Surface { return [surface] }
        return view.subviews.flatMap(areas)
    }

    func testMusicTransportShowsRoundFeedbackOnlyOnPress() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore())
        let server = try LoopbackHTTPServer { request in
            if request.target.hasPrefix("/Users/u/Items/1") {
                return .json(#"{"Id":"1","Name":"Orbit","Type":"Audio","Container":"wav"}"#)
            }
            return .init(status: 204)
        }
        addTeardownBlock { await server.stop() }
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let source = MediaServer(id: "music", name: "Music", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: source, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        defer { session.cancelPreparation(); session.closePlayer(); session.library?.deactivate() }
        session.playTracks([.init(id: "1", title: "Orbit"), .init(id: "2", title: "Coast")], startingAt: 0)
        try await waitFor("Music player didn't load") { session.player?.isMusic == true }
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)

        let layouts: [(width: CGFloat, pitch: CGFloat, diameters: [CGFloat])] = [
            (488, 87, [48, 48, 48, 48, 48]),
            (180, 38, [36, 36, 36, 36, 36]),
            (146, 32.5, [24, 31, 40, 31, 24])
        ]
        for (width, pitch, diameters) in layouts {
            session.repeatMode = .all
            let dock = width == 146
            if dock { player.update(.playing) }
            let host = NSHostingView(rootView: MacMusicTransport(player: player, inlineModes: true, expandedWidth: dock ? nil : width)
                .frame(width: width, height: 64).padding(.horizontal, 16)
                .background(dock ? Color(red: 0.40, green: 0.25, blue: 0.23) : .black)
                .environment(session).environment(\.colorScheme, .dark)
                .environment(\.appearsActive, true).environment(\._accessibilityReduceMotion, true))
            let window = offscreenWindow(size: .init(width: width + 32, height: 64))
            window.contentView = host
            window.orderFront(nil)
            defer { window.close() }
            let rest = try capture(host, name: "NowPlaying-Rest-\(Int(width))")
            XCTAssertTrue(areas(host).isEmpty, "Transport buttons should not install hover tracking")
            let inset: CGFloat = dock ? 13 : 15
            let centers = [inset, width / 2 - pitch, width / 2, width / 2 + pitch, width - inset]
            let scale = CGFloat(rest.pixelsWide) / host.bounds.width
            for (index, center) in centers.enumerated() {
                let point = CGPoint(x: center + 16, y: 32)
                let radius = diameters[index] / 2
                func mouse(_ type: NSEvent.EventType, at location: CGPoint) throws -> NSEvent {
                    try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: type == .mouseMoved ? 0 : 1,
                        pressure: type == .leftMouseDown ? 1 : 0))
                }
                func highlighted(_ image: NSBitmapImageRep, _ dx: CGFloat, _ dy: CGFloat) -> Bool {
                    let color = image.colorAt(x: Int((point.x + dx) * scale), y: Int((point.y + dy) * scale))
                    guard let red = color?.usingColorSpace(.sRGB)?.redComponent else { return false }
                    return dock ? red < 0.37 : red > 0.08
                }
                window.sendEvent(try mouse(.mouseMoved, at: point))
                let edge = radius - 2
                let hover = try renderedShelf(host)
                XCTAssertFalse(highlighted(hover, 0, edge))
                // Cancel other presses so that Next doesn't replace the fixture's player.
                let drag = try mouse(.leftMouseDragged, at: .zero)
                let up = try mouse(.leftMouseUp, at: index == 4 ? point : .zero)
                window.sendEvent(try mouse(.leftMouseDown, at: point))
                defer {
                    if index != 4 { window.sendEvent(drag) }
                    window.sendEvent(up)
                }
                let image = try capture(host, name: "NowPlaying-Pressed-\(Int(width))-\(index)")
                XCTAssertTrue(highlighted(image, edge, 0) && highlighted(image, -edge, 0) && highlighted(image, 0, edge))
                XCTAssertFalse(highlighted(image, edge, edge) || highlighted(image, 0, radius + 1) || highlighted(image, radius + 1, 0))
                guard dock, (1...3).contains(index) else { continue }
                func glyphBounds(_ bitmap: NSBitmapImageRep) -> CGSize {
                    var bounds = CGRect.null
                    for x in Int((point.x - radius) * scale)..<Int((point.x + radius) * scale) {
                        for y in Int((point.y - radius) * scale)..<Int((point.y + radius) * scale) {
                            if let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), pixel.greenComponent > 0.56 {
                                bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                            }
                        }
                    }
                    return CGSize(width: bounds.width / scale, height: bounds.height / scale)
                }
                XCTAssertEqual(glyphBounds(rest), glyphBounds(hover))
                let glyph = glyphBounds(image)
                XCTAssertEqual(glyph.width, index == 2 ? 11 : 18.5, accuracy: 0.5)
                XCTAssertEqual(glyph.height, index == 2 ? 15.5 : 11, accuracy: 0.5)
            }
            try await waitFor("Repeat didn't activate on release") { session.repeatMode == .one }
        }
    }

    func testQuickMusicClickReleasesUnderStationaryPointer() async throws {
        var actions = 0
        let host = NSHostingView(rootView: Button { actions += 1 } label: {
            Image(systemName: "pause.fill").frame(width: 48, height: 48)
        }
        .buttonStyle(MacVideoButtonStyle(.circle(48)))
        .frame(width: 64, height: 64).background(.black)
        .environment(\.colorScheme, .dark).environment(\.appearsActive, true)
        .environment(\._accessibilityReduceMotion, false))
        let window = offscreenWindow(size: .init(width: 64, height: 64))
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        func brightness() -> CGFloat {
            guard let image = try? renderedShelf(host) else { return -1 }
            return image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 4)?
                .usingColorSpace(.sRGB)?.brightnessComponent ?? -1
        }
        XCTAssertEqual(brightness(), 0, accuracy: 0.02)
        try click(window, at: CGPoint(x: 32, y: 32))
        XCTAssertEqual(actions, 1)
        try await waitFor("Quick click never showed feedback") { brightness() > 0.1 }
        try await waitFor("Click feedback got stuck") { (0...0.02).contains(brightness()) }
        XCTAssertEqual(actions, 1)
    }

    func testPlayerButtonsHighlightOnHoverWithoutActivation() async throws {
        var pressed = false
        let host = NSHostingView(rootView: HStack(spacing: 0) {
            Button { pressed = true } label: {
                Text("Info").frame(width: 100, height: 28)
            }.buttonStyle(MacVideoButtonStyle(.pill))
            Button { pressed = true } label: {
                Color.black.frame(width: 80, height: 45)
            }.buttonStyle(MacVideoButtonStyle(.artwork))
        }.frame(width: 220, height: 60).background(.black)
            .environment(\.colorScheme, .dark).environment(\.appearsActive, true))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 220, height: 60),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func brightness(at x: CGFloat) -> CGFloat {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let area = CGRect(x: x, y: 29, width: 3, height: 3)
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: area) else { return -1 }
            host.cacheDisplay(in: area, to: bitmap)
            return bitmap.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB)?.brightnessComponent ?? -1
        }
        func hover(_ surface: MacPlayerTrackingArea.Surface, entered: Bool) throws {
            let rect = surface.convert(surface.bounds, to: nil)
            XCTAssertTrue(surface.trackingAreas.contains { $0.options.contains([.inVisibleRect, .mouseEnteredAndExited]) })
            let event = try XCTUnwrap(NSEvent.enterExitEvent(
                with: entered ? .mouseEntered : .mouseExited, location: .init(x: rect.midX, y: rect.midY),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, trackingNumber: 1, userData: nil))
            if entered { surface.mouseEntered(with: event) }
            else { surface.mouseExited(with: event) }
        }
        XCTAssertEqual(brightness(at: 36), 0, accuracy: 0.02)
        let tab = try XCTUnwrap(areas(host).first { $0.bounds.width == 100 })
        let card = try XCTUnwrap(areas(host).first { $0.bounds.width == 80 })
        try hover(tab, entered: true)
        try await waitFor("Tab did not highlight") { brightness(at: 36) > 0.08 }
        try hover(tab, entered: false)
        try hover(card, entered: true)
        try await waitFor("Hover did not transfer to the card") {
            brightness(at: 36) < 0.02 && brightness(at: 150) > 0.08
        }
        try hover(card, entered: false)
        try await waitFor("Hover stuck on the card") { brightness(at: 150) < 0.02 }
        XCTAssertFalse(pressed)
    }

    func testShortDelayDoesNotCutOffManualRevealOrSeek() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(0.05, forKey: PlaybackControlsDelay.storageKey)
        var settings = PlaybackSettings.default
        settings.controlsAutoHide = .whilePlayingOrPaused
        let player = try MacPlayer(url: URL(fileURLWithPath: "/fixture"), title: "Orbit", settings: settings)
        player.volume = 0
        player.deviceDefaults = defaults
        defer { player.stop() }
        player.update(.loading)
        player.update(.seeking)
        player.update(.playing)
        XCTAssertFalse(player.controls, "Restoring the starting position must not reveal the transport")

        player.reveal()
        XCTAssertTrue(player.controls)
        player.update(.seeking)
        player.update(.playing)
        let seek = ContinuousClock.now
        try await waitFor("Manual controls never hid") { !player.controls }
        XCTAssertGreaterThanOrEqual(seek.duration(to: .now), .milliseconds(3950))

        player.panel = .title
        player.update(.paused)
        XCTAssertTrue(player.controls)
        player.dismissPanel()
        player.update(.playing)
        let resumed = ContinuousClock.now
        try await waitFor("Resume reused the longer interaction countdown") { !player.controls }
        XCTAssertLessThan(resumed.duration(to: .now), .seconds(1))
    }

    func testIdleCursorFollowsTheControlsAndReleasesOnMovementWindowChangeAndExit() throws {
        let player = try MacPlayer(url: URL(fileURLWithPath: "/fixture"), title: "Orbit")
        player.volume = 0
        defer { player.stop() }
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 660, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var hidden: [Bool] = []
        let monitor = PlayerWindow.KeyMonitor(player: player, close: {}, setCursorHidden: { hidden.append($0) })
        window.contentView = monitor
        let entry = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .init(x: 110, y: 100),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, trackingNumber: 1, userData: nil))
        monitor.mouseEntered(with: entry)
        XCTAssertFalse(player.showsVideoControls, "A stationary pointer must not reveal the controls")
        XCTAssertTrue(monitor.trackingAreas.contains { $0.options.contains([.mouseMoved, .activeInKeyWindow, .inVisibleRect]) })
        XCTAssertNil(monitor.hitTest(.zero))
        monitor.updateCursor(controlsVisible: false, overVideo: false)
        XCTAssertTrue(hidden.isEmpty)
        monitor.updateCursor(controlsVisible: true, overVideo: true)
        monitor.updateCursor(controlsVisible: false, overVideo: true)
        XCTAssertEqual(hidden, [true])
        let move = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: .init(x: 110, y: 100),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
        monitor.mouseMoved(with: move)
        XCTAssertTrue(player.showsVideoControls)
        monitor.updateCursor(controlsVisible: false, overVideo: true)
        XCTAssertEqual(hidden, [true, false], "A stale redraw hid the moving pointer")
        func fade() {
            monitor.updateCursor(controlsVisible: true, overVideo: true)
            monitor.updateCursor(controlsVisible: false, overVideo: true)
            XCTAssertEqual(hidden.last, true)
        }
        fade()
        monitor.updateCursor(controlsVisible: true, overVideo: true)
        XCTAssertEqual(hidden.last, false)
        fade()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertEqual(hidden.last, false)
        fade()
        window.contentView = nil
        XCTAssertEqual(hidden.last, false)
    }

    func testDefaultDelaySkipsStartupTransportButRevealsItOnTheFirstSeek() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let player = try MacPlayer(url: url, title: "Orbit")
        player.volume = 0
        player.deviceDefaults = defaults
        let host = NSHostingView(rootView: MacPlayerView(player: player, close: {}))
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        window.contentView = host
        window.orderBack(nil)
        defer { player.stop(); window.close() }
        try await waitFor("Video never advanced") {
            host.layoutSubtreeIfNeeded()
            XCTAssertNil(self.timeline(in: host), "Fresh video must not flash the transport while loading")
            return player.state == .playing && player.engine.currentTime > 0
        }
        let operation = try XCTUnwrap(player.seek(11))
        host.layoutSubtreeIfNeeded()
        XCTAssertNil(timeline(in: host), "Layout must not compete with preparation of the native seek")
        await operation.value
        try await waitFor("The first seek did not reveal the timeline") {
            host.layoutSubtreeIfNeeded()
            guard let slider = self.timeline(in: host) else { return false }
            return player.showsVideoControls && abs(slider.doubleValue - 11) < 0.5
                && abs(player.engine.currentTime - 11) < 0.5 && !player.engine.isSeeking
        }
        XCTAssertEqual(player.engine.volume, 0)
    }

    private struct StartupFrame: View {
        let image: CGImage
        let player: MacPlayer

        var body: some View {
            Image(decorative: image, scale: 1)
                .resizable()
                .overlay { MacVideoChrome(player: player, visible: player.showsVideoControls, close: {}) }
                .environment(\.colorScheme, .dark)
                .transaction { $0.disablesAnimations = true }
                .onReceive(player.engine.$state) { player.update($0) }
        }
    }

    func testStartupChromeRevealsOnPointerMovement() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let player = try MacPlayer(url: url, title: "Beyond the Horizon")
        player.volume = 0
        defer { player.stop() }
        // AppKit bitmap capture omits hardware video layers. Use a decoded fixture frame behind the real chrome.
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        let (image, _) = try await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600))
        let host = NSHostingView(rootView: StartupFrame(image: image, player: player))
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        player.startPlayback()
        try await waitFor("Video never advanced") {
            player.state == .playing && player.engine.currentTime > 0
        }
        _ = try capture(host, name: "Player-Startup")
        XCTAssertNil(timeline(in: host))
        let monitor = PlayerWindow.KeyMonitor(player: player, close: {})
        let movement = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: .init(x: 480, y: 270),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
        monitor.mouseMoved(with: movement)
        try await waitFor("Pointer movement didn't mount the transport") {
            host.layoutSubtreeIfNeeded()
            return self.timeline(in: host) != nil
        }
        _ = try capture(host, name: "Player-PointerMovement")
    }

    func testStartupFailureExposesCloseControl() async throws {
        let player = try MacPlayer(url: URL(fileURLWithPath: "/missing-\(UUID()).mp4"), title: "Missing")
        player.volume = 0
        defer { player.stop() }
        XCTAssertFalse(player.showsVideoControls)
        player.startPlayback()
        try await waitFor("Missing video didn't fail") { player.failed }
        XCTAssertTrue(player.showsVideoControls)
    }

    func testZeroDelayRespectsAlwaysVisibleControlsAndPausedPlayback() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(0.0, forKey: PlaybackControlsDelay.storageKey)
        for mode in [PlaybackControlsAutoHide.whilePlaying, .never] {
            var settings = PlaybackSettings.default
            settings.controlsAutoHide = mode
            let player = try MacPlayer(url: URL(fileURLWithPath: "/fixture"), title: "Orbit", settings: settings)
            player.volume = 0
            player.deviceDefaults = defaults
            defer { player.stop() }
            player.update(.loading)
            XCTAssertEqual(player.showsVideoControls, mode == .never)
            player.update(.paused)
            XCTAssertTrue(player.showsVideoControls)
        }
    }

    func testAutoHiddenSeekStartsBeforeLayoutAndRestoresTheTimelineAtTheLatestTarget() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(0.05, forKey: PlaybackControlsDelay.storageKey)
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let player = try MacPlayer(url: url, title: "Orbit")
        player.volume = 0
        player.deviceDefaults = defaults
        let host = NSHostingView(rootView: MacPlayerView(player: player, close: {}))
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        window.contentView = host
        window.orderBack(nil)
        defer { player.stop(); window.close() }
        try await waitFor("Video did not reach auto-hide") {
            host.layoutSubtreeIfNeeded()
            return player.state == .playing && player.engine.currentTime > 0 && !player.controls && self.timeline(in: host) == nil
        }
        let operation = try XCTUnwrap(player.seek(11))
        if #available(macOS 26, *) {
            XCTAssertTrue(player.engine.isSeeking, "The decoder should already have the first target before the next layout pass")
        }
        XCTAssertTrue(player.controls)
        _ = player.seek(7)
        await operation.value
        try await waitFor("The restored timeline did not follow the coalesced seek") {
            host.layoutSubtreeIfNeeded()
            guard let slider = self.timeline(in: host) else { return false }
            return player.pendingPosition == nil && !player.engine.isSeeking && player.state == .playing &&
                abs(slider.doubleValue - 7) < 0.5 && abs(player.engine.currentTime - 7) < 0.5
        }
        XCTAssertEqual(player.engine.volume, 0)
    }

    func testDrawerKeepsEqualArtworkInsetsAndStableBoundsAcrossTabs() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let viewer = try XCTUnwrap(session.viewer)
        viewer.home.continueWatchingArtworkStyle = .logoAndArtwork
        let player = try MacPlayer(url: URL(fileURLWithPath: "/fixture"), title: "Orbit")
        player.volume = 0
        defer { player.stop() }
        let shelves = ColorShelves()
        shelves.resume = AnyView(GeometryReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top) {
                    MacPlayerResumeCard(item: MediaItem(id: "night", title: "Night", kind: .episode,
                                                       seasonNumber: 1, episodeNumber: 2),
                                        viewer: viewer, viewport: proxy.size.width) {}
                }
            }
            .scrollIndicators(.hidden)
        }.environment(session))
        player.panelContent = shelves
        for width in [706, 570] {
            let info = MacPlayerInfo(title: width == 706 ? "Orbit" : "Orbit: The Last Voyage to the Far Side of the Moon",
                                     facts: "2026 · 2h 10m · Adventure",
                                     overview: String(repeating: "The crew follows a ribbon of light across the horizon. ", count: 6),
                                     artwork: AnyView(Color(.sRGB, red: 0, green: 0.75, blue: 0.5)))
            let size = CGSize(width: width, height: 270)
            let host = NSHostingView(rootView: MacTitleDrawer(player: player, info: info)
                .frame(width: size.width, height: size.height, alignment: .top).background(.black)
                .environment(\._accessibilityReduceTransparency, true).environment(\._accessibilityReduceMotion, true)
                .environment(\.colorScheme, .dark).transaction { $0.disablesAnimations = true })
            host.sizingOptions = []
            let window = offscreenWindow(size: size)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.orderBack(nil)
            defer { window.close() }
            let initial = try await playerTabFrame("info", in: host)
            func bounds() throws -> (bottom: Int, content: CGRect) {
                let image = try renderedShelf(host)
                let scale = image.pixelsWide / width
                func pixel(_ x: Int, _ y: Int) throws -> NSColor {
                    try XCTUnwrap(image.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB))
                }
                let bottom = try XCTUnwrap((0..<Int(size.height)).last { try pixel(width / 2, $0).brightnessComponent > 0.04 })
                let rows = try (0...bottom).filter { try pixel(70, $0).saturationComponent > 0.35 }
                let top = try XCTUnwrap(rows.first)
                let end = try XCTUnwrap(rows.last)
                let columns = try (0..<width).filter { try pixel($0, (top + end) / 2).saturationComponent > 0.35 }
                return (bottom, CGRect(x: try XCTUnwrap(columns.first), y: top, width: columns.count, height: end - top + 1))
            }
            let first = try bounds()
            XCTAssertEqual(first.content.minX, CGFloat(first.bottom + 1) - first.content.maxY, accuracy: 1)
            XCTAssertEqual(first.content.minX, 16, accuracy: 1)
            XCTAssertEqual(first.content.width / first.content.height, 16.0 / 9, accuracy: 0.02)
            _ = try capture(host, name: "Drawer-\(width)-Info")
            for tab in ["cast", "episodes", "info"] {
                try await selectPlayerTab(tab, in: host)
                await Task.yield()
                let result = try bounds()
                XCTAssertEqual(result.bottom, first.bottom, "\(tab) resized the drawer")
                XCTAssertEqual(result.content.minY, first.content.minY, accuracy: 1)
                let frame = try await playerTabFrame("info", in: host)
                XCTAssertEqual(frame, initial)
            }
            for captions in [false, true] {
                viewer.cards.captions.setOverride(captions ? .show : .hide, for: .continueWatching)
                try await selectPlayerTab("continueWatching", in: host)
                try await waitFor("Continue Watching did not mount its card") {
                    host.layoutSubtreeIfNeeded()
                    return self.areas(host).contains { $0.bounds.height > 60 }
                }
                let card = try XCTUnwrap(areas(host).first { $0.bounds.height > 60 })
                let rect = card.convert(card.bounds, to: host)
                let top = host.isFlipped ? rect.minY : size.height - rect.maxY
                XCTAssertEqual(top, first.content.minY, accuracy: 1)
                XCTAssertEqual(rect.minX, first.content.minX, accuracy: 1)
                XCTAssertEqual(top + rect.height, first.content.maxY, accuracy: 1)

                // Check visible artwork or subtitle ink, not just the button's hit target.
                card.changed?(true)
                await Task.yield()
                let image = try capture(host, name: "Drawer-\(width)-ContinueWatching-\(captions ? "Labels" : "Artwork")")
                let scale = image.pixelsWide / width
                func brightness(_ x: Int, _ y: Int) throws -> CGFloat {
                    try XCTUnwrap(image.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB)).brightnessComponent
                }
                let bottom = try XCTUnwrap((0..<Int(size.height)).last { try brightness(width / 2, $0) > 0.04 })
                XCTAssertEqual(bottom, first.bottom)
                let lastInk = try XCTUnwrap((Int(top)...bottom).last { y in
                    try (24..<110).contains { try brightness($0, y) > 0.35 }
                })
                XCTAssertEqual(bottom - lastInk, 16, accuracy: captions ? 6 : 1)
                if captions {
                    XCTAssertLessThan(try brightness(70, Int(first.content.maxY) - 1), 0.35,
                                      "The artwork highlight should stop before the captions")
                }
                try await selectPlayerTab("info", in: host)
                await Task.yield()
            }
        }
    }

    func testDrawerCrossfadesBetweenShelvesWithoutMovingTheTabs() async throws {
        let player = try MacPlayer(url: URL(fileURLWithPath: "/fixture"), title: "Orbit")
        player.volume = 0
        defer { player.stop() }
        let content = ColorShelves()
        player.panelContent = content
        let host = NSHostingView(rootView: MacTitleDrawer(player: player, info: content.info)
            .frame(width: 660, height: 255, alignment: .top).background(.black)
            .environment(\.colorScheme, .dark).environment(\.appearsActive, true))
        host.sizingOptions = []
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 660, height: 255), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        func color() -> NSColor? {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let sample = CGRect(x: 275, y: host.isFlipped ? 95 : 160, width: 4, height: 4)
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: sample) else { return nil }
            host.cacheDisplay(in: sample, to: bitmap)
            return bitmap.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB)
        }
        _ = color()
        await Task.yield()
        let frame = try await playerTabFrame("cast", in: host)
        func mouse(_ type: NSEvent.EventType, at point: CGPoint) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            window.sendEvent(event)
        }
        let cast = try XCTUnwrap(areas(host).first { $0.identifier?.rawValue == "player-tab-cast" })
        func fill() throws -> CGFloat {
            let image = try renderedShelf(host)
            let scale = CGFloat(image.pixelsWide) / host.bounds.width
            let pixel = image.colorAt(x: Int((frame.minX + 6) * scale), y: Int((host.bounds.height - frame.midY) * scale))
            return try XCTUnwrap(pixel?.usingColorSpace(.sRGB)).brightnessComponent
        }
        let rest = try fill()
        cast.changed?(true)
        try await waitFor("Hover didn't highlight Cast") { (try? fill()) ?? 0 > rest + 0.09 }
        try mouse(.leftMouseDown, at: .init(x: frame.midX, y: frame.midY))
        try await waitFor("Press didn't deepen the local fill") { (try? fill()) ?? 0 > rest + 0.17 }
        let held = try await playerTabFrame("cast", in: host)
        XCTAssertEqual(held, frame)
        cast.changed?(false)
        try mouse(.leftMouseDragged, at: .zero)
        try mouse(.leftMouseUp, at: .zero)
        try await waitFor("Cancelled press left the highlight behind") { (try? fill()) ?? 1 < rest + 0.02 }
        XCTAssertLessThan(try XCTUnwrap(color()).redComponent, 0.3)
        try await selectPlayerTab("cast", in: host)
        try await waitFor("Cast tab did not open") {
            guard let pixel = color() else { return false }
            return pixel.redComponent - pixel.blueComponent > 0.7
        }
        if ProcessInfo.processInfo.environment["PLOZZ_CAPTURE_PLAYER_GLASS"] == "1" {
            try await captureCompositedPlayer(window, name: "Tabs-Cast")
        }
        try await selectPlayerTab("episodes", in: host)
        var intermediate = false
        try await waitFor("Episodes did not replace Cast") {
            guard let pixel = color() else { return false }
            if pixel.redComponent > 0.25 && pixel.blueComponent > 0.25 { intermediate = true }
            return pixel.blueComponent - pixel.redComponent > 0.7
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertTrue(intermediate, "Switching shelves jumped to the destination")
        }
        let after = try await playerTabFrame("cast", in: host)
        XCTAssertEqual(after, frame)
        if ProcessInfo.processInfo.environment["PLOZZ_CAPTURE_PLAYER_GLASS"] == "1" {
            try await captureCompositedPlayer(window, name: "Tabs-Episodes")
        }
    }

    private final class ColorShelves: MacPlayerPanelContent {
        var resume: AnyView?
        let info = MacPlayerInfo(title: "Orbit")
        let hideSpoilers = false
        let chapterArt: ((MediaChapter) -> AnyView?)? = nil
        let previous: (() -> Void)? = nil
        let next: (() -> Void)? = nil
        func load() async {}
        func shelf(_ tab: PlayerOptionalTab) -> AnyView? {
            if tab == .continueWatching { return resume }
            guard tab == .cast || tab == .episodes else { return nil }
            return AnyView(Color(.sRGB, red: tab == .cast ? 1 : 0, green: 0, blue: tab == .episodes ? 1 : 0)
                .frame(height: tab == .cast ? 144 : 155))
        }
    }

    func testServerDisplayGeometryBeforePlayback() async throws {
        let http = StubHTTPClient()
        let address = try XCTUnwrap(URL(string: "https://fixture.invalid"))
        func login(_ kind: ProviderKind) -> UserSession {
            let server = MediaServer(id: "fixture", name: "Cinema", baseURL: address, provider: kind)
            return UserSession(server: server, userID: "u1", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        }
        for kind in [ProviderKind.jellyfin, .emby] {
            let provider = JellyfinProvider(session: login(kind), http: http)
            http.stubPresentation("1", kind: kind, json: """
            {"Id":"1","Name":"Bay","Type":"Movie","MediaStreams":[
              {"Index":0,"Type":"Video","Width":720,"Height":576,"AspectRatio":"16:9"}]}
            """)
            let item = try await provider.item(id: "1")
            XCTAssertEqual(item.mediaInfo?.video?.displayAspectRatio, 16.0 / 9)
        }
        let plex = PlexProvider(session: login(.plex), http: http)
        http.stub(pathSuffix: "/library/metadata/1", json: """
        {"MediaContainer":{"Metadata":[{"ratingKey":"1","type":"movie","title":"Bay","Media":[
          {"id":1,"aspectRatio":1.78,"Part":[{"id":1,"key":"/p","Stream":[
            {"streamType":1,"width":720,"height":576,"pixelAspectRatio":"64:45"}]}]},
          {"id":2,"width":1920,"height":800,"videoResolution":"1080","aspectRatio":"0:0"},
          {"id":3,"width":720,"height":576,"aspectRatio":"1.78"}]}]}}
        """)
        let movie = try await plex.item(id: "1")
        let versions = movie.versions
        XCTAssertEqual(versions.first?.sourceMetadata?.video?.displayAspectRatio, 16.0 / 9)
        XCTAssertEqual(MacPlayer.videoSize(for: versions.first { $0.id == "2" }), CGSize(width: 1920, height: 800))
        XCTAssertEqual(versions.last?.sourceMetadata?.video?.displayAspectRatio, 1.78)
    }

    func testInitialVideoSizePrefersDisplayRatioAndFallsBackToCompleteDimensions() throws {
        let version = MediaVersion(id: "wide", width: 720, height: 576,
                                   sourceMetadata: .init(video: .init(displayAspectRatio: 16.0 / 9)))
        let size = try XCTUnwrap(MacPlayer.videoSize(for: version, metadata: .init(video: .init(width: 720, height: 576))))
        XCTAssertEqual(size.width / size.height, 16.0 / 9, accuracy: 0.0001)
        XCTAssertEqual(MacPlayer.videoSize(for: nil, metadata: .init(video: .init(width: 1920, height: 800,
                                                                                  displayAspectRatio: .infinity))),
                       CGSize(width: 1920, height: 800))
        XCTAssertNil(MacPlayer.videoSize(for: MediaVersion(id: "unknown", height: 1080)))
    }

    func testTitleDrawersUseMatchingArtworkAndSwitchEpisodes() async throws {
        let movie = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")))
        let alternate = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "multilingual-boost", withExtension: "mp4")))
        func artwork(_ colors: [Color], size: CGSize) throws -> Data {
            let art = LinearGradient(colors: colors, startPoint: .bottomLeading, endPoint: .topTrailing)
                .frame(width: size.width, height: size.height)
            let bitmap = try XCTUnwrap(ImageRenderer(content: art).cgImage)
            return try XCTUnwrap(NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:]))
        }
        let still = try artwork([.cyan, .blue, .indigo], size: .init(width: 480, height: 270))
        let cover = try artwork([.purple, .pink, .orange], size: .init(width: 180, height: 180))
        let videoGate = AsyncStream.makeStream(of: Void.self)
        defer { videoGate.continuation.finish() }
        let episodes = ["Night Crossing", "Daybreak", "First Light", "Blue Horizon"].enumerated().map { index, name in
            """
            {"Id":"e\(index)","Type":"Episode","Name":"\(name)","SeriesName":"Orbit","SeriesId":"show",
             "SeasonId":"one","ParentIndexNumber":1,"IndexNumber":\(index + 1),"RunTimeTicks":350000000,
             "Overview":"The crew follows a ribbon of light across the southern horizon.","ImageTags":{"Primary":"blue"},
             "People":[{"Id":"actor","Type":"Actor","Name":"June Vale","Role":"Pilot"}],
             "Chapters":[{"Name":"Departure","StartPositionTicks":0,"ImageTag":"a"},
                         {"Name":"Dawn","StartPositionTicks":150000000,"ImageTag":"b"}]}
            """
        }
        let server = try LoopbackHTTPServer { request in
            let path = String(request.target.prefix { $0 != "?" })
            if path.contains("/Images/") || path == "/cover.png" {
                return .init(headers: ["Content-Type": "image/png"], body: path == "/cover.png" ? cover : still)
            }
            switch path {
            case "/Users/u/Items/Latest": return .json("[]")
            case "/Users/u/Items/Resume":
                return .json("""
                {"Items":[{"Id":"coast","Type":"Movie","Name":"The Coast","RunTimeTicks":36000000000,
                 "BackdropImageTags":["blue"],"UserData":{"PlaybackPositionTicks":13000000000}}],"TotalRecordCount":1}
                """)
            case "/Shows/show/Episodes": return .json(#"{"Items":[\#(episodes.joined(separator: ","))]}"#)
            case "/Users/u/Items/e0": return .json(episodes[0])
            case "/Users/u/Items/e1": return .json(episodes[1])
            case "/Users/u/Items" where request.target.contains("Ids=e0"):
                return .json(#"{"Items":[\#(episodes[0])]}"#)
            case "/Users/u/Items" where request.target.contains("Ids=e1"):
                return .json(#"{"Items":[\#(episodes[1])]}"#)
            case "/Items/e0/PlaybackInfo", "/Items/e1/PlaybackInfo":
                return .json("""
                {"MediaSources":[{"Id":"hd","Container":"mp4","SupportsDirectPlay":true,
                 "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":960,"Height":720,"AspectRatio":"16:9"}]}]}
                """)
            case "/Videos/e0/stream.mp4", "/Videos/e1/stream.mp4":
                for await _ in videoGate.stream { break }
                return MacPlaybackTests.mediaResponse(request, media: path.contains("/e1/") ? alternate : movie,
                                                      type: "video/mp4", etag: path)
            case "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped":
                return .init(status: 204)
            default: return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        addTeardownBlock { await server.stop() }
        let address = try await server.start()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let mediaServer = MediaServer(id: "orbit", name: "Cinema", baseURL: address, provider: .jellyfin)
        try session.connect(UserSession(server: mediaServer, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        let viewer = try XCTUnwrap(session.viewer)
        viewer.spoilers.settings.isEnabled = false
        viewer.playback.settings.versionSelectionMode = .serverOrder
        let season = try await library.provider.episodes(inSeason: "one", ofSeries: "show")
        let item = try XCTUnwrap(season.first).taggingSource(library.account.id)
        session.choosingServer = false
        viewer.step = nil
        PlozzMacApp.hostedWindow.session = session
        defer { session.cancelPreparation(); session.closePlayer(); PlozzMacApp.hostedWindow.session = nil; library.deactivate() }
        try await waitFor("Missing SwiftUI main scene") { session.playbackWindow != nil }
        let window = try XCTUnwrap(session.playbackWindow)
        let host = try XCTUnwrap(window.contentView)
        let originalFrame = window.frame
        defer {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.setFrame(originalFrame, display: false)
        }
        window.setContentSize(.init(width: 760, height: 480))
        window.ignoresMouseEvents = false
        window.alphaValue = 1
        window.makeKeyAndOrderFront(nil)
        func browsingControlsVisible() -> Bool {
            window.standardWindowButton(.closeButton)?.isHidden == true
        }
        try await waitFor("Missing browsing toolbar", until: browsingControlsVisible)
        window.setContentSize(.init(width: 960, height: 660))
        let browserFrame = window.frame
        let version = MediaVersion(id: "hd", width: 960, height: 720, container: "mp4")
        session.play(item, version: version)
        XCTAssertNil(session.player)
        XCTAssertEqual(window.frame.width / window.frame.height, 4.0 / 3, accuracy: 0.005)
        session.cancelPreparation()
        try await waitFor("Cancelling preparation did not restore the browser") {
            window.aspectRatio == .zero && window.frame.size == browserFrame.size
        }
        var wide = version
        wide.sourceMetadata = .init(video: .init(width: 960, height: 720, displayAspectRatio: 16.0 / 9))
        session.play(item, version: wide)
        XCTAssertNil(session.player)
        XCTAssertEqual(window.frame.width / window.frame.height, 16.0 / 9, accuracy: 0.005)
        session.cancelPreparation()
        try await waitFor("Cancelling widescreen preparation did not restore the browser") {
            window.aspectRatio == .zero && window.frame.size == browserFrame.size
        }
        // No local width: the playback response must size the window before presenting the player.
        session.play(item, version: MediaVersion(id: "hd", height: 720, container: "mp4"))
        try await waitFor("Missing buffering player") { session.player != nil }
        let loadingFrame = window.frame
        XCTAssertEqual(loadingFrame.width / loadingFrame.height, 16.0 / 9, accuracy: 0.005)
        XCTAssertFalse(try XCTUnwrap(session.player).engine.hasFirstFrameReadyForDisplay)
        try await captureCompositedPlayer(window, name: "InitialVideoSize")
        videoGate.continuation.finish()
        try await waitFor("Episode did not start") {
            session.player?.engine.hasFirstFrameReadyForDisplay == true && session.player?.state == .playing
        }
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)
        XCTAssertTrue(player.window === window)
        try await waitFor("Movie did not advance in the actual scene") { player.engine.currentTime > 0.5 }
        XCTAssertFalse(player.awaitingWindowFit)
        XCTAssertEqual(window.frame, loadingFrame)
        try await waitFor("The window did not fit the 16:9 video") {
            window.aspectRatio.height > 0 && abs(window.frame.width / window.frame.height - 16.0 / 9) < 0.005
        }
        XCTAssertEqual(window.aspectRatio.width / window.aspectRatio.height, 16.0 / 9, accuracy: 0.005)
        player.reveal()
        try await waitFor("Missing controls in the locked window") { self.timeline(in: host) != nil }
        try await captureCompositedPlayer(window, name: "LockedWindow")
        let menu = try XCTUnwrap(NSApp.mainMenu?.item(withTitle: "View")?.submenu)
        try await choose("Lock Window to Video Aspect Ratio") {
            menu.popUp(positioning: nil, at: .zero, in: host)
        }
        try await waitFor("The View preference did not release the video window") { window.aspectRatio == .zero }
        XCTAssertFalse(MacViewer(profileID: viewer.profileID, defaults: defaults).locksVideoWindow)
        XCTAssertTrue(MacViewer(profileID: "another", defaults: defaults).locksVideoWindow)
        window.setFrame(browserFrame, display: true)
        XCTAssertEqual(window.frame.size, browserFrame.size)
        func checkWindowControls(_ name: String) async throws {
            XCTAssertFalse(browsingControlsVisible())
            let frame = try XCTUnwrap(host.superview)
            frame.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let image = try await compositedFixture(window)
            try attach(image, name: name)
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                let button = try XCTUnwrap(window.standardWindowButton(kind))
                let rect = button.convert(button.bounds, to: nil)
                XCTAssertTrue(button.isEnabled && !button.isHiddenOrHasHiddenAncestor, "Missing window button at \(rect)")
                var view: NSView? = button
                while let current = view {
                    XCTAssertGreaterThan(current.alphaValue, 0.95, "Invisible ancestor of window button at \(rect)")
                    view = current.superview
                }
                XCTAssertLessThan(rect.maxX, 80)
                let target = frame.hitTest(frame.convert(.init(x: rect.midX, y: rect.midY), from: nil))
                XCTAssertTrue(target === button || target?.isDescendant(of: button) == true,
                              "Window button \(kind.rawValue) is covered by \(String(describing: target))")
            }
        }
        try await checkWindowControls("Scene-Playing")
        player.toggle()
        try await waitFor("Episode did not pause") { player.state == .paused && player.engine.duration > 30 }
        for size in [CGSize(width: 1240, height: 800), CGSize(width: 760, height: 480)] {
            window.setContentSize(size)
            try await checkWindowControls("Windowed-\(Int(size.width))")
        }
        let panel = try XCTUnwrap(player.panelContent)
        XCTAssertEqual(panel.info.title, "Orbit")
        XCTAssertEqual(panel.info.subtitle, "S1 E1 · Night Crossing")
        XCTAssertEqual(player.drawerChapters.count, 2)
        func tap(_ x: CGFloat, _ y: CGFloat) throws {
            host.layoutSubtreeIfNeeded()
            try click(window, at: CGPoint(x: x, y: host.bounds.height - y))
        }
        func snapshot(_ name: String) async throws {
            guard ProcessInfo.processInfo.environment["PLOZZ_CAPTURE_PLAYER_GLASS"] == "1" else { return }
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            try await captureCompositedPlayer(window, name: "Drawer-\(name)")
        }
        try tap(380, 30)
        try await waitFor("Title did not open") { player.panel == .title }
        try await waitFor("Title did not load the season") { panel.next != nil }
        XCTAssertNotNil(panel.shelf(.cast))
        XCTAssertNotNil(panel.shelf(.episodes))
        try await waitFor("Missing Continue Watching") { panel.shelf(.continueWatching) != nil }
        let stillURL = try XCTUnwrap(item.posterURL)
        try await waitFor("Title and Info artwork never loaded") { library.artwork.cached(stillURL, maxPixels: 448) != nil }
        try await checkWindowControls("Scene-Info")
        let song = SongMatch(title: "Afterglow", artist: "June Vale", artworkURL: address.appending(path: "cover.png"),
                             appleMusicURL: address.appending(path: "matched-track"))
        player.songs.model.state = .found(song)
        try await snapshot("Info")
        try await selectPlayerTab("continueWatching", in: host)
        try await snapshot("ContinueWatching")
        for _ in 0..<12 where !player.drawerTabsFocused {
            window.selectNextKeyView(nil)
            await Task.yield()
        }
        try await waitFor("Player tabs didn't receive focus") { player.drawerTabsFocused }
        let position = player.engine.currentTime
        for (key, code) in [("\u{f702}", UInt16(123)), ("\u{f703}", UInt16(124)), (" ", UInt16(49))] {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            NSApp.sendEvent(event)
        }
        XCTAssertEqual(player.state, .paused)
        XCTAssertNil(player.pendingPosition)
        XCTAssertEqual(player.engine.currentTime, position, accuracy: 0.1)
        try tap(500, 29)
        try await waitFor("Music did not replace the title drawer") { player.panel == .song }
        try await snapshot("Music")
        try await inspectSongMenu { try tap(594, 150) }
        XCTAssertEqual(player.panel, .song)
        XCTAssertEqual(player.state, .paused, "Using the song menu must not resume playback")
        try tap(594, 84)
        try await waitFor("Music drawer close button didn't dismiss") { player.panel == nil }
        try tap(500, 29)
        try await waitFor("Music did not reopen after close") { player.panel == .song }
        XCTAssertEqual(player.state, .paused, "Reopening the drawer must not resume playback")
        try tap(380, 385)
        try await waitFor("Click outside should dismiss, not resume") { player.panel == nil }
        XCTAssertEqual(player.state, .paused)
        try tap(500, 29)
        try await waitFor("Music did not reopen") { player.panel == .song }
        player.songs.model.state = .idle
        try await waitFor("Expired song left an orphaned drawer") { player.panel == nil }
        try tap(380, 29)
        try await waitFor("Title did not reopen") { player.panel == .title }
        try await selectPlayerTab("chapters", in: host)
        try await snapshot("Chapters")
        try tap(330, 150)
        try await waitFor("Second chapter did not seek while paused") {
            player.panel == nil && abs(player.engine.currentTime - 15) < 0.5 && player.state == .paused
        }
        viewer.spoilers.settings.isEnabled = true
        XCTAssertFalse(panel.info.name.contains("Night Crossing"))
        XCTAssertNil(panel.info.overview)
        XCTAssertNil(panel.shelf(.cast))
        viewer.spoilers.settings.isEnabled = false
        try tap(380, 29)
        try await waitFor("Title did not reopen after seeking") { player.panel == .title }
        try await selectPlayerTab("cast", in: host)
        try await snapshot("Cast")
        try await selectPlayerTab("episodes", in: host)
        try await snapshot("Episodes")
        try tap(330, 150)
        try await waitFor("Episode card did not hand off to the selected video") {
            session.player !== player && session.player?.title == "Daybreak" && session.player?.state == .playing
        }
        XCTAssertEqual(session.player?.engine.volume, 0)
        XCTAssertEqual(player.engine.state, .idle)
        XCTAssertNil(player.panelContent)
        try await waitFor("The second episode did not present both soundtracks") {
            session.player?.engine.audioTracks.count == 2 && (session.player?.engine.currentTime ?? 0) > 0.5
        }
        try await checkWindowControls("Scene-BothTracks")
        viewer.locksVideoWindow = true
        try await waitFor("Re-locking did not follow the current episode") { window.aspectRatio.height > 0 }
        session.closePlayer()
        try await waitFor("Browser toolbar did not return", until: browsingControlsVisible)
        try await waitFor("The browser kept the video geometry") {
            window.aspectRatio == .zero && window.frame.size == browserFrame.size
        }
    }

    func testPlaylistKeepsDuplicateSlotsAndAdvancesIndependentlyOfTabVisibility() async throws {
        try await exercisePlaylist(cancelVersion: false)
    }

    func testPlaylistCancelVersionKeepsPausedPositionSlotDrawerAndFocusThenRetries() async throws {
        try await exercisePlaylist(cancelVersion: true)
    }

    private func exercisePlaylist(cancelVersion: Bool) async throws {
        let movie = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")))
        let artwork = try XCTUnwrap(ImageRenderer(content:
            LinearGradient(colors: [.indigo, .purple, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(width: 480, height: 270)).nsImage?.tiffRepresentation)
        let first = #"{"Id":"a","Type":"Episode","Name":"Daybreak","SeriesId":"show","SeasonId":"one","ParentIndexNumber":1,"IndexNumber":1,"RunTimeTicks":350000000,"ImageTags":{"Primary":"blue"}}"#
        let last = #"{"Id":"b","Type":"Movie","Name":"Aurora","RunTimeTicks":350000000,"BackdropImageTags":["wide"]}"#
        let pendingPage = cancelVersion ? nil : expectation(description: "Next slot requested")
        let gate = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish() }
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.contains("/Images/") { return .init(headers: ["Content-Type": "image/tiff"], body: artwork) }
            switch path {
            case "/Playlists/slow/Items":
                pendingPage?.fulfill()
                for await _ in gate.stream { break }
                return .json(#"{"Items":[\#(first),\#(last)],"TotalRecordCount":2}"#)
            case "/Playlists/list/Items":
                if cancelVersion { return .json(#"{"Items":[\#(first),\#(last),\#(first)],"TotalRecordCount":3}"#) }
                return .json(#"{"Items":[\#(first),\#(first),\#(last)],"TotalRecordCount":3}"#)
            case "/Users/u/Items/a": return .json(first)
            case "/Users/u/Items/b": return .json(last)
            case "/Users/u/Items" where request.target.contains("Ids=a"): return .json(#"{"Items":[\#(first)]}"#)
            case "/Users/u/Items" where request.target.contains("Ids=b"): return .json(#"{"Items":[\#(last)]}"#)
            case "/Items/a/PlaybackInfo", "/Items/b/PlaybackInfo":
                if cancelVersion && path == "/Items/b/PlaybackInfo" {
                    return .json("""
                    {"MediaSources":[
                      {"Id":"hd","Name":"HD","Container":"mp4","SupportsDirectPlay":true,
                       "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1280,"Height":720}]},
                      {"Id":"full","Name":"Full HD","Container":"mp4","SupportsDirectPlay":true,
                       "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1920,"Height":1080}]}
                    ]}
                    """)
                }
                return .json(#"{"MediaSources":[{"Id":"hd","Container":"mp4","SupportsDirectPlay":true,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1280,"Height":720}]}]}"#)
            case "/Videos/a/stream.mp4", "/Videos/b/stream.mp4":
                return MacPlaybackTests.mediaResponse(request, media: movie, type: "video/mp4", etag: "playlist")
            case "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped": return .init(status: 204)
            default: return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let address = try await server.start()
        let source = MediaServer(id: "fixture", name: "Cinema", baseURL: address, provider: .jellyfin)
        try session.connect(UserSession(server: source, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let owner = try XCTUnwrap(session.library)
        let viewer = try XCTUnwrap(session.viewer)
        viewer.playback.settings.versionSelectionMode = .serverOrder
        viewer.playback.settings.autoPlayNextEpisode = false
        viewer.playback.settings.autoPlayNextPlaylistItem = true
        viewer.spoilers.settings.isEnabled = false
        let list = MediaItem(id: "list", title: "Evening", kind: .playlist).taggingSource(owner.account.id)
        var selected: MacTitleRoute?
        let grid = NSHostingView(rootView: NavigationStack {
            MacVideoPlaylistMembers(owner: owner, playlist: list)
                .navigationDestination(for: MacTitleRoute.self) { route in
                    Color.clear.onAppear { selected = route }
                }
        }.environment(session).environment(\.colorScheme, .dark).background(.black))
        let browser = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 480), styleMask: [.borderless],
                               backing: .buffered, defer: false)
        browser.isReleasedWhenClosed = false
        browser.contentView = grid
        browser.orderFront(nil)
        defer { browser.close() }
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await server.requests.contains { $0.target.hasPrefix("/Playlists/list/Items") }) {
            guard ContinuousClock.now < deadline else { return XCTFail("Playlist did not fetch members") }
            try await Task.sleep(for: .milliseconds(20))
        }
        while !(await server.requests.contains { $0.target.hasPrefix("/Items/a/Images/Primary") }) {
            guard ContinuousClock.now < deadline else { return XCTFail("No playlist artwork") }
            try await Task.sleep(for: .milliseconds(20))
        }
        try click(browser, at: .init(x: 90, y: 340))
        try await waitFor("Playlist card didn't open") { selected != nil }
        let origin = try XCTUnwrap(selected?.playlistOrigin)
        let item = origin.item
        XCTAssertEqual(origin.index, 0)
        XCTAssertEqual(origin.totalCount, 3)
        XCTAssertNotEqual(selected, MacTitleRoute(item: item, playlistOrigin: .init(
            playlistID: "list", accountID: owner.account.id, index: 1, totalCount: 3, item: origin.item
        )))
        browser.orderOut(nil)
        let window = NSWindow(contentViewController: NSHostingController(rootView: MacRootView(session: session)))
        window.isReleasedWhenClosed = false
        window.setContentSize(.init(width: 760, height: 480))
        window.orderFront(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close(); owner.deactivate() }
        session.play(item, playlistOrigin: origin)
        try await waitFor("First playlist slot didn't start") { session.player?.state == .playing }
        let original = try XCTUnwrap(session.player)
        let playlist = try XCTUnwrap(session.videoPlaylist)
        let panel = try XCTUnwrap(original.panelContent)
        XCTAssertNil(panel.previous)
        XCTAssertNotNil(panel.next)
        XCTAssertEqual(original.engine.volume, 0)
        original.toggle()
        if cancelVersion {
            try await checkCancelledPlaylistChoice(session: session, player: original, playlist: playlist,
                                                   window: window, server: server)
            return
        }
        let shelf = try XCTUnwrap(panel.shelf(.playlist))
        let host = NSHostingView(rootView: shelf.frame(width: 650, height: 155).padding(16).background(.black)
            .environment(\.colorScheme, .dark))
        let drawer = NSWindow(contentRect: .init(x: 0, y: 0, width: 682, height: 187), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        drawer.isReleasedWhenClosed = false
        drawer.contentView = host
        drawer.orderFront(nil)
        defer { drawer.close() }
        try await waitFor("Playlist didn't resolve duplicate slots") {
            playlist.items.count == 3 && original.state == .paused
                && item.posterURL.flatMap { owner.artwork.cached($0, maxPixels: 480) } != nil
        }
        XCTAssertEqual(playlist.items[0]?.id, playlist.items[1]?.id)
        let renderDeadline = ContinuousClock.now + .seconds(5)
        while true {
            // This standalone shelf has no video or glass layer to composite.
            let frame = try renderedShelf(host)
            let scale = frame.pixelsWide / 682
            if [55, 250, 450].allSatisfy({ x in
                guard let color = frame.colorAt(x: x * scale, y: 42 * scale)?.usingColorSpace(.sRGB) else { return false }
                return color.blueComponent > 0.9 && color.blueComponent - color.greenComponent > 0.25
            }) {
                try attach(frame, name: "Playlist-Duplicates")
                break
            }
            guard ContinuousClock.now < renderDeadline else { return XCTFail("Playlist stills did not resolve") }
            await Task.yield()
        }
        try click(drawer, at: .init(x: 310, y: 100))
        try await waitFor("Repeated item did not play as a new slot") {
            session.player !== original && session.player?.state == .playing && playlist.currentIndex == 1
        }
        let repeated = try XCTUnwrap(session.player)
        XCTAssertTrue(session.videoPlaylist === playlist)
        XCTAssertEqual(repeated.engine.volume, 0)
        viewer.playback.settings.playlistInPlayer = false
        XCTAssertNil(repeated.panelContent?.shelf(.playlist))
        XCTAssertNotNil(repeated.panelContent?.info)
        try await waitFor("Duplicate never became seekable") { repeated.engine.duration > 30 }
        let seek = try XCTUnwrap(repeated.seek(repeated.engine.duration - 1))
        await seek.value
        try await waitFor("Hidden playlist didn't advance at EOF") {
            session.player?.title == "Aurora" && session.player?.state == .playing && playlist.currentIndex == 2
        }
        let final = try XCTUnwrap(session.player)
        XCTAssertNil(final.panelContent?.next)
        XCTAssertEqual(final.engine.volume, 0)
        session.finished(final)
        XCTAssertNil(session.player)
        XCTAssertNil(session.videoPlaylist)
        viewer.playback.settings.autoPlayNextEpisode = true
        viewer.playback.settings.autoPlayNextPlaylistItem = false
        let slow = VideoPlaylistPlaybackOrigin(playlistID: "slow", accountID: owner.account.id, index: 0,
                                              totalCount: 2, item: item)
        session.play(item, playlistOrigin: slow)
        try await waitFor("Playlist restart failed") { session.player?.state == .playing }
        let restarted = try XCTUnwrap(session.player)
        let next = try XCTUnwrap(restarted.panelContent?.next)
        next()
        await fulfillment(of: [try XCTUnwrap(pendingPage)], timeout: 5)
        XCTAssertTrue(session.busy)
        session.cancelPreparation()
        gate.continuation.finish()
        XCTAssertTrue(session.player === restarted)
        XCTAssertEqual(session.videoPlaylist?.currentIndex, 0)
        session.finished(restarted)
        XCTAssertFalse(session.busy, "Disabled playlist autoplay fell through to the next episode")
        XCTAssertNil(session.player)
    }

    private func checkCancelledPlaylistChoice(session: MacSession, player: MacPlayer,
                                              playlist: VideoPlaylistPlaybackContext,
                                              window: NSWindow, server: LoopbackHTTPServer) async throws {
        let viewer = try XCTUnwrap(session.viewer)
        viewer.playback.settings.versionSelectionMode = .askEveryTime
        viewer.playback.settings.episodesInPlayer = false
        viewer.playback.settings.continueWatchingInPlayer = false
        let content = try XCTUnwrap(window.contentView)
        window.makeKeyAndOrderFront(nil)
        try await waitFor("Player never paused") { player.state == .paused && player.engine.duration > 30 }
        let seek = try XCTUnwrap(player.seek(12))
        await seek.value
        try await waitFor("Seek did not settle") { player.pendingPosition == nil && abs(player.engine.currentTime - 12) < 0.5 }
        let position = player.engine.currentTime
        player.panel = .title
        try await waitFor("Player controls didn't appear") { self.timeline(in: content) != nil }
        content.layoutSubtreeIfNeeded()
        try await selectPlayerTab("playlist", in: content)
        try await waitFor("Playlist cards didn't load") { playlist.items[1]?.id == "b" }
        let slider = try XCTUnwrap(timeline(in: content))
        XCTAssertTrue(window.makeFirstResponder(slider))
        func chooseNext() async throws -> NSWindow {
            try click(window, at: .init(x: 340, y: content.bounds.height - 154))
            try await waitFor("Missing movie version choice") {
                session.versionChoice.prompt?.item.id == "b" && window.attachedSheet?.contentView != nil
            }
            return try XCTUnwrap(window.attachedSheet)
        }
        let sheet = try await chooseNext()
        XCTAssertTrue(session.player === player)
        XCTAssertEqual(playlist.currentIndex, 0)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        sheet.sendEvent(escape)
        try await waitFor("Cancel didn't dismiss the version sheet") {
            session.versionChoice.prompt == nil && !session.busy && window.attachedSheet == nil
        }
        XCTAssertNil(session.failure)
        XCTAssertTrue(session.player === player && session.videoPlaylist === playlist)
        XCTAssertEqual(playlist.currentIndex, 0)
        XCTAssertEqual(player.panel, .title)
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.engine.currentTime, position, accuracy: 0.15)
        XCTAssertTrue(window.firstResponder === slider)
        let premature = await server.requests.contains {
            ($0.method == "POST" && $0.target.hasPrefix("/Items/b/PlaybackInfo")) || $0.target.hasPrefix("/Videos/b/")
        }
        XCTAssertFalse(premature)
        _ = try await chooseNext()
        let prompt = try XCTUnwrap(session.versionChoice.prompt)
        let full = try XCTUnwrap(prompt.versions.first { $0.playbackMediaSourceID == "full" })
        session.versionChoice.chooseVersion(full.id, promptID: prompt.id)
        try await waitFor("Retry didn't start the chosen playlist movie") {
            session.player?.title == "Aurora" && session.player?.state == .playing && session.player !== player
        }
        XCTAssertTrue(session.videoPlaylist === playlist)
        XCTAssertEqual(playlist.currentIndex, 1)
        let menu = try XCTUnwrap(session.player?.streamMenu)
        XCTAssertEqual(menu.versions.first { $0.id == menu.selectedID }?.playbackMediaSourceID, "full")
        XCTAssertEqual(session.player?.engine.volume, 0)
    }

    private func inspectSongMenu(open: () throws -> Void) async throws {
        let inspected = expectation(description: "Inspected music destinations without opening external apps")
        let observer = NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)
            .first().sink { notice in
                guard let menu = notice.object as? NSMenu else { return }
                RunLoop.main.perform(inModes: [.eventTracking, .default]) {
                    MainActor.assumeIsolated {
                        defer { menu.cancelTrackingWithoutAnimation(); inspected.fulfill() }
                        let actions = menu.items.filter { $0.isEnabled && !$0.title.isEmpty }.map(\.title)
                        XCTAssertEqual(actions, ["Search Spotify", "Open in Apple Music", "Search YouTube Music",
                                                 "Search Amazon Music", "Search Deezer", "Search TIDAL"])
                    }
                }
            }
        defer { observer.cancel() }
        try open()
        await fulfillment(of: [inspected], timeout: 3)
    }

    func testPlayerArtworkUsesTheSameLandscapeCropInBothSizes() throws {
        let image = AnyView(LinearGradient(colors: [.blue, .orange], startPoint: .leading, endPoint: .trailing))
        for height in [CGFloat(30), MacPlayerDrawerLayout.shelfHeight] {
            let view = PlayerArtwork(image: image, height: height, radius: 8)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 3
            let bitmap = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(Double(bitmap.width) / Double(bitmap.height), 16.0 / 9, accuracy: 0.01)
        }
        let album = PlayerArtwork(image: image, square: true, height: 30, radius: 8)
        let bitmap = try XCTUnwrap(ImageRenderer(content: album).cgImage)
        XCTAssertEqual(bitmap.width, bitmap.height)
    }

    private final class DragWindow: NSWindow {
        var drags = 0
        var fullscreenToggles = 0
        override func performDrag(with event: NSEvent) { drags += 1 }
        override func toggleFullScreen(_ sender: Any?) { fullscreenToggles += 1 }
    }

    func testVideoDragMovesWindowWithoutTogglingPlayback() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let player = try MacPlayer(url: url, title: "Orbit")
        player.volume = 0
        let window = DragWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 480),
                                styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let host = NSHostingView(rootView: MacPlayerView(player: player, close: {}).ignoresSafeArea())
        window.contentView = host
        window.orderBack(nil)
        defer { player.stop(); window.close() }
        try await waitFor("Video did not start") { player.state == .playing && player.engine.currentTime > 0 }
        let center = CGPoint(x: 380, y: 240)
        func drag(_ distance: CGFloat, count: Int = 1) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                let point = CGPoint(x: center.x + (type == .leftMouseDown ? 0 : distance), y: center.y)
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: count, pressure: type == .leftMouseUp ? 0 : 1))
                window.sendEvent(event)
            }
        }
        try drag(50)
        XCTAssertEqual(window.drags, 1)
        let afterClickInterval = player.engine.currentTime + NSEvent.doubleClickInterval
        try await waitFor("Dragging interrupted playback") { player.engine.currentTime > afterClickInterval }
        XCTAssertEqual(player.state, .playing)
        try drag(1)
        try await waitFor("A slight pointer movement swallowed the click") { player.state == .paused }
        try drag(0)
        try drag(0, count: 2)
        XCTAssertEqual(window.fullscreenToggles, 1)
        try drag(50)
        XCTAssertEqual(window.drags, 2)
        window.isMovable = false
        try drag(50)
        XCTAssertEqual(window.drags, 2)
        window.isMovable = true
        try drag(0)
        try await waitFor("Click did not resume playback") { player.state == .playing }
    }

    func testVolumeDragsAcrossTheWholeHeaderControlWithoutMovingTheWindow() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        var settings = PlaybackSettings.default
        settings.controlsAutoHide = .never
        let player = try MacPlayer(url: url, title: "Orbit", settings: settings)
        player.volume = 0
        let window = keyboardFixtureWindow(size: .init(width: 760, height: 480))
        window.styleMask.insert([.resizable, .fullSizeContentView])
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        let host = NSHostingView(rootView: MacPlayerView(player: player, close: {}).ignoresSafeArea())
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        window.makeKey()
        defer { player.stop(); window.close() }
        try await waitFor("The silent video did not start with controls visible") {
            host.layoutSubtreeIfNeeded()
            return player.state == .playing && player.engine.currentTime > 0 && self.timeline(in: host) != nil
        }
        guard player.engine.audioTracks.isEmpty else { return XCTFail("Volume drags require a video-only fixture") }
        let frame = window.frame
        let root = try XCTUnwrap(host.superview)
        func target(_ point: CGPoint) -> NSView? { root.hitTest(root.convert(point, from: nil)) }
        let volume = try XCTUnwrap(target(.init(x: frame.width - 80, y: frame.height - 28)) as? NSSlider)
        XCTAssertEqual(volume.accessibilityIdentifier(), "playback-volume")
        XCTAssertFalse(volume.mouseDownCanMoveWindow)
        let track = volume.convert(volume.bounds, to: nil)
        XCTAssertGreaterThan(track.maxY, window.contentLayoutRect.maxY)
        func region(in view: NSView) -> SoundWindowGuard.Region? {
            if let match = view as? SoundWindowGuard.Region { return match }
            return view.subviews.lazy.compactMap { region(in: $0) }.first
        }
        let sound = try XCTUnwrap(region(in: host))
        let capsule = sound.convert(sound.bounds, to: nil)
        XCTAssertEqual(capsule.maxY, frame.height - 11, accuracy: 1)
        XCTAssertTrue(capsule.contains(CGPoint(x: capsule.minX + 18, y: frame.height - 14)))
        XCTAssertTrue(capsule.contains(CGPoint(x: track.midX, y: frame.height - 14)))
        let entry = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered,
            location: .init(x: track.midX, y: frame.height - 14), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, trackingNumber: 0, userData: nil))
        sound.mouseEntered(with: entry)
        XCTAssertFalse(window.isMovable)
        let gap = CGPoint(x: track.minX - 80, y: track.maxY - 2)
        XCTAssertTrue(try XCTUnwrap(target(gap)).mouseDownCanMoveWindow)
        let center = CGPoint(x: track.midX, y: track.midY)
        player.volume = 0.5
        try await waitFor("The volume slider did not follow an external change") { volume.doubleValue == 0.5 }
        try dragSlider(volume, from: center, to: CGPoint(x: track.maxX + 40, y: track.midY))
        XCTAssertEqual(player.volume, 1)
        XCTAssertEqual(window.frame, frame)
        func checkDrags() throws {
            let state = player.state
            let beyond = CGPoint(x: frame.width + 50, y: track.midY)
            try dragSlider(volume, from: CGPoint(x: track.maxX - 9, y: track.midY),
                           through: [center, CGPoint(x: track.maxX, y: track.midY),
                                     CGPoint(x: track.maxX + 20, y: track.midY)], to: beyond)
            XCTAssertEqual(player.volume, 1)
            XCTAssertEqual(player.engine.volume, 1)
            try dragSlider(volume, from: center, through: [beyond], to: center)
            XCTAssertEqual(player.volume, 0.5, accuracy: 0.01)
            try dragSlider(volume, from: center, through: [beyond], to: CGPoint(x: -40, y: track.midY))
            XCTAssertEqual(player.volume, 0)
            XCTAssertEqual(player.engine.volume, 0)
            for start in [
                CGPoint(x: track.minX + 20, y: track.maxY - 1),
                CGPoint(x: track.maxX - 20, y: track.minY + 1),
                CGPoint(x: track.minX - 15, y: track.midY),
                CGPoint(x: track.maxX + 8, y: track.midY)
            ] {
                let raising = start.x < track.midX
                let end = CGPoint(x: track.midX + (raising ? 35 : -35), y: start.y)
                try dragSlider(volume, from: start, to: end)
                XCTAssertEqual(player.volume, raising ? 0.85 : 0.15, accuracy: 0.05, "Drag from \(start)")
                XCTAssertEqual(player.engine.volume, Float(player.volume))
                XCTAssertEqual(window.frame, frame)
                XCTAssertEqual(player.state, state)
            }
        }
        try checkDrags()
        sound.mouseExited(with: entry)
        XCTAssertTrue(window.isMovable)
        player.toggle()
        try await waitFor("The video did not pause") { player.state == .paused }
        sound.mouseEntered(with: entry)
        try checkDrags()
        let beforeAccessibility = player.volume
        XCTAssertTrue(volume.accessibilityPerformDecrement())
        XCTAssertLessThan(player.volume, beforeAccessibility)
        XCTAssertTrue(window.makeFirstResponder(volume))
        let beforeKey = player.volume
        try sendSliderArrow(window, right: false)
        XCTAssertLessThan(player.volume, beforeKey)
        window.makeFirstResponder(nil)
        player.volume = 0
        player.scrubbing = true
        try await waitFor("The hidden volume control intercepted a title-bar drag") {
            host.layoutSubtreeIfNeeded()
            return target(center) !== volume && window.isMovable
        }
        player.scrubbing = false
        window.setContentSize(.init(width: 340, height: 300))
        try await waitFor("The compact volume button didn't replace the slider") {
            host.layoutSubtreeIfNeeded()
            return self.timeline(in: host) != nil && volume.window == nil
        }
        try click(window, at: .init(x: host.bounds.maxX - 29, y: host.bounds.maxY - 29))
        try await waitFor("The compact volume button did not open the popover") { player.panel == .volume }
        player.dismissPanel()
    }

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
        let play = CGPoint(x: surface.bounds.midX - 250, y: timeline.convert(timeline.bounds, to: nil).midY)
        try click(window, at: play)
        try await waitFor("Bottom Play did not resume playback") { player.state == .playing }
        try click(window, at: play)
        try await waitFor("Bottom Pause did not pause playback") { player.state == .paused }
        let beforeSkip = player.engine.currentTime
        try click(window, at: .init(x: play.x - 36, y: play.y))
        try await waitFor("Skip Back lost the configured interval") {
            abs(player.engine.currentTime - (beforeSkip - 15)) < 0.5 && player.pendingPosition == nil
        }
        try click(window, at: .init(x: play.x + 36, y: play.y))
        try await waitFor("Skip Forward lost the configured interval") {
            abs(player.engine.currentTime - (beforeSkip + 15)) < 0.5 && player.pendingPosition == nil
        }
        await player.seek(17)?.value
        try await waitFor("Could not restore the paused fixture") {
            player.state == .paused && abs(player.engine.currentTime - 17) < 0.5
        }

        try await checkInfoThumbnail(player)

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
                XCTAssertEqual(slider.bounds.width, 302, accuracy: 8)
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
                var pictureClicks = 0
                host.rootView = Frame(player: player, visible: false, scheme: scheme) { pictureClicks += 1 }
                try await waitFor("Hidden controls still expose a timeline") {
                    host.layoutSubtreeIfNeeded()
                    return self.timeline(in: host) == nil
                }
                let clean = try capture(host, name: "\(name)-hidden")
                try assertPictureUnobstructed(shown, clean: clean, size: size, name: name)
                try click(window, at: CGPoint(x: host.bounds.midX - 250, y: track.midY))
                try await waitFor("Hidden transport intercepted a picture click at \(name)") { pictureClicks == 1 }
                XCTAssertEqual(player.engine.state, .paused)
            }
        }
        XCTAssertEqual(player.engine.volume, 0)
    }

    private struct Frame: View {
        let player: MacPlayer
        let visible: Bool
        let scheme: ColorScheme
        var pictureClick: () -> Void = {}

        var body: some View {
            Button(action: pictureClick) {
                LinearGradient(colors: [Color(red: 0.21, green: 0.52, blue: 0.93), .white,
                                        Color(red: 1, green: 0.68, blue: 0.31)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .overlay { MacVideoChrome(player: player, visible: visible, close: {}) }
            .ignoresSafeArea()
            .environment(\.colorScheme, scheme)
            .transaction { $0.disablesAnimations = true }
        }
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

    private func checkInfoThumbnail(_ player: MacPlayer) async throws {
        let art = LinearGradient(colors: [.indigo, .teal], startPoint: .leading, endPoint: .trailing)
            .overlay { Image(systemName: "sailboat.fill").font(.system(size: 44)).foregroundStyle(.white) }
        let info = MacPlayerInfo(title: "Orbit", name: "Night Crossing", facts: "S1 E1",
                                 overview: "The crew follows a ribbon of light across the horizon.", artwork: AnyView(art))
        player.panelContent = ColorShelves()
        defer { player.panelContent = nil }
        let host = NSHostingView(rootView: MacTitleDrawer(player: player, info: info)
            .frame(width: 660, height: 255, alignment: .top).background(.black)
            .environment(\._accessibilityReduceTransparency, true).environment(\.colorScheme, .dark))
        host.sizingOptions = []
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 660, height: 255), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        try await selectPlayerTab("info", in: host)
        await Task.yield()
        let frame = try capture(host, name: "Drawer-CleanInfo")
        if ProcessInfo.processInfo.environment["PLOZZ_CAPTURE_PLAYER_GLASS"] == "1" {
            try await captureCompositedPlayer(window, name: "Drawer-ReducedTransparency")
        }
        let scale = frame.pixelsWide / 660
        func pixel(_ x: Int, _ y: Int) throws -> NSColor {
            try XCTUnwrap(frame.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB))
        }
        // The horizontal gradient should stay uninterrupted through the bottom of the art.
        for x in [48, 190] {
            let reference = try pixel(x, 190)
            XCTAssertGreaterThan(reference.saturationComponent, 0.35)
            for y in 198...210 {
                XCTAssertEqual(try pixel(x, y).redComponent, reference.redComponent, accuracy: 0.03)
            }
        }
        for x in 14...66 {
            let color = try pixel(x, 17)
            XCTAssertLessThan(abs(color.blueComponent - color.redComponent), 0.08)
        }
        if ProcessInfo.processInfo.environment["PLOZZ_CAPTURE_PLAYER_GLASS"] == "1" {
            host.rootView = MacTitleDrawer(player: player, info: info)
                .frame(width: 660, height: 255, alignment: .top).background(.black)
                .environment(\._accessibilityReduceTransparency, false).environment(\.colorScheme, .dark)
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await captureCompositedPlayer(window, name: "Drawer-ActiveInfo")
        }
    }

    private func captureCompositedPlayer(_ window: NSWindow, name: String) async throws {
        try await attach(compositedFixture(window), name: "Glass\(name)")
    }

    private func capture(_ view: NSView, name: String) throws -> NSBitmapImageRep {
        let bitmap = try renderedShelf(view)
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

import AppKit
@testable import AppShellMac
import Combine
import CoreModels
import FeatureAuthCore
import ScreenCaptureKit
import SwiftUI
import XCTest
@testable import EnginePlozzigenMac

@MainActor
func compositedFixture(_ window: NSWindow) async throws -> NSBitmapImageRep {
    // Only the app's synthetic fixture window. cacheDisplay omits system glass and hardware layers.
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
    configuration.includeChildWindows = false
    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    return NSBitmapImageRep(cgImage: image)
}

@MainActor
final class MacPlayerChromeTests: XCTestCase {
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
        func areas(_ view: NSView) -> [MacPlayerTrackingArea.Surface] {
            if let surface = view as? MacPlayerTrackingArea.Surface { return [surface] }
            return view.subviews.flatMap(areas)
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
        let start = ContinuousClock.now
        player.update(.playing)
        try await waitFor("Startup ignored the device delay") { !player.controls }
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))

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

    func testDrawerCrossfadesBetweenShelvesWithoutMovingTheTabs() async throws {
        let player = try MacPlayer(url: URL(fileURLWithPath: "/fixture"), title: "Orbit")
        player.volume = 0
        defer { player.stop() }
        let content = ColorShelves()
        player.panelContent = content
        let host = NSHostingView(rootView: MacTitleDrawer(player: player, info: content.info)
            .frame(width: 660, height: 255, alignment: .top).background(.black).environment(\.colorScheme, .dark))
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
        try click(window, at: .init(x: 95, y: 225))
        try await waitFor("Cast tab did not open") {
            guard let pixel = color() else { return false }
            return pixel.redComponent - pixel.blueComponent > 0.7
        }
        try click(window, at: .init(x: 162, y: 225))
        var intermediate = false
        try await waitFor("Episodes did not replace Cast") {
            guard let pixel = color() else { return false }
            if pixel.redComponent > 0.25 && pixel.blueComponent > 0.25 { intermediate = true }
            return pixel.blueComponent - pixel.redComponent > 0.7
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertTrue(intermediate, "Switching shelves jumped to the destination")
        }
    }

    private final class ColorShelves: MacPlayerPanelContent {
        let info = MacPlayerInfo(title: "Orbit")
        let hideSpoilers = false
        let chapterArt: ((MediaChapter) -> AnyView?)? = nil
        let previous: (() -> Void)? = nil
        let next: (() -> Void)? = nil
        func load() async {}
        func shelf(_ tab: PlayerOptionalTab) -> AnyView? {
            guard tab == .cast || tab == .episodes else { return nil }
            return AnyView(Color(.sRGB, red: tab == .cast ? 1 : 0, green: 0, blue: tab == .episodes ? 1 : 0).frame(height: 120))
        }
    }

    func testTitleDrawersUseMatchingArtworkAndSwitchEpisodes() async throws {
        let movie = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")))
        func artwork(_ colors: [Color], size: CGSize) throws -> Data {
            let art = LinearGradient(colors: colors, startPoint: .bottomLeading, endPoint: .topTrailing)
                .frame(width: size.width, height: size.height)
            let bitmap = try XCTUnwrap(ImageRenderer(content: art).cgImage)
            return try XCTUnwrap(NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:]))
        }
        let still = try artwork([.cyan, .blue, .indigo], size: .init(width: 480, height: 270))
        let cover = try artwork([.purple, .pink, .orange], size: .init(width: 180, height: 180))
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
                 "BackdropImageTags":["blue"],"UserData":{"PlaybackPositionTicks":13000000000}}]}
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
                 "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1280,"Height":720}]}]}
                """)
            case "/Videos/e0/stream.mp4", "/Videos/e1/stream.mp4":
                return MacPlaybackTests.mediaResponse(request, media: movie, type: "video/mp4", etag: "episode")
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
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 480),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: MacRootView(session: session))
        host.sizingOptions = []
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close(); library.deactivate() }
        session.play(item, version: MediaVersion(id: "hd", height: 720, container: "mp4"))
        try await waitFor("Episode did not start") {
            session.player?.engine.hasFirstFrameReadyForDisplay == true && session.player?.state == .playing
        }
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)
        player.toggle()
        try await waitFor("Episode did not pause") { player.state == .paused && player.engine.duration > 30 }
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
        let song = SongMatch(title: "Afterglow", artist: "June Vale", artworkURL: address.appending(path: "cover.png"),
                             appleMusicURL: address.appending(path: "matched-track"))
        player.songs.model.state = .found(song)
        try await snapshot("Info")
        try tap(395, 88)
        try await snapshot("ContinueWatching")
        try tap(500, 29)
        try await waitFor("Music did not replace the title drawer") { player.panel == .song }
        try await snapshot("Music")
        try await inspectSongMenu { try tap(620, 150) }
        XCTAssertEqual(player.panel, .song)
        try tap(620, 84)
        try await waitFor("Music drawer close button didn't dismiss") { player.panel == nil }
        try tap(500, 29)
        try await waitFor("Music did not reopen after close") { player.panel == .song }
        try tap(380, 385)
        try await waitFor("Click outside should dismiss, not resume") { player.panel == nil }
        XCTAssertEqual(player.state, .paused)
        try tap(500, 29)
        try await waitFor("Music did not reopen") { player.panel == .song }
        player.songs.model.state = .idle
        try await waitFor("Expired song left an orphaned drawer") { player.panel == nil }
        try tap(380, 29)
        try await waitFor("Title did not reopen") { player.panel == .title }
        try tap(130, 88)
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
        try tap(185, 88)
        try await snapshot("Cast")
        try tap(265, 88)
        try await snapshot("Episodes")
        try tap(330, 150)
        try await waitFor("Episode card did not hand off to the selected video") {
            session.player !== player && session.player?.title == "Daybreak" && session.player?.state == .playing
        }
        XCTAssertEqual(session.player?.engine.volume, 0)
        XCTAssertEqual(player.engine.state, .idle)
        XCTAssertNil(player.panelContent)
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
        for height in [CGFloat(30), 117] {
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
        try await attach(compositedFixture(window), name: "Glass\(name)")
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

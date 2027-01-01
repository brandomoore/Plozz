import AppKit
import AVFoundation
import AVKit
import Combine
import CoreImage
import CoreModels
import struct CoreModels.MusicTrack
@testable import EnginePlozzigenMac
import FeatureAuthCore
@testable import FeatureDiscoveryCore
import FeatureLiveTVCore
import MediaDownloads
import MediaPlayer
import ProviderIPTV
import ProviderJellyfin
import ProviderPlex
import ProviderSilo
import ProviderSubsonic
import SharedRendering
import SwiftUI
import Vision
import XCTest
@testable import AppShellMac
@testable import PlozzMac

@MainActor
private func firstView<T: NSView>(_ type: T.Type, in view: NSView, matching: (T) -> Bool = { _ in true }) -> T? {
    if let match = view as? T, matching(match) { return match }
    for child in view.subviews {
        if let match = firstView(type, in: child, matching: matching) { return match }
    }
    return nil
}

@MainActor
func useOpaqueFixtureSurface(_ window: NSWindow) async -> Bool {
    // AppKit does not composite glass in a fully occluded window, so a bitmap capture can show
    // a blank layer.
    window.orderFront(nil)
    await Task.yield()
    return !window.occlusionState.contains(.visible) || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
}

@MainActor
func click(_ window: NSWindow, at point: CGPoint) throws {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        window.sendEvent(event)
    }
}

@MainActor
extension XCTestCase {
    func timeline(in view: NSView) -> NSSlider? {
        firstView(NSSlider.self, in: view) { $0.accessibilityIdentifier() == "playback-position" }
    }

    func dragSlider(_ slider: NSSlider, from start: CGPoint, through points: [CGPoint] = [], to end: CGPoint) throws {
        let window = try XCTUnwrap(slider.window)
        let root = try XCTUnwrap(window.contentView?.superview)
        let hit = root.hitTest(root.convert(start, from: nil))
        guard hit === slider else { return XCTFail("Drag at \(start) hit \(String(describing: hit)) instead of the slider") }
        let time = ProcessInfo.processInfo.systemUptime - 0.25
        let sequence: [(NSEvent.EventType, CGPoint)] = [(.leftMouseDown, start)]
            + (points + [end]).map { (.leftMouseDragged, $0) } + [(.leftMouseUp, end)]
        let interval = 0.2 / Double(sequence.count - 1)
        for (index, (type, point)) in sequence.enumerated() {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point,
                modifierFlags: [], timestamp: time + Double(index) * interval, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            NSApp.postEvent(event, atStart: false)
        }
        for _ in sequence {
            guard let event = window.nextEvent(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
                                               until: .distantPast, inMode: .default, dequeue: true) else { break }
            NSApp.sendEvent(event)
        }
    }

    func sendSliderArrow(_ window: NSWindow, right: Bool) throws {
        let characters = right ? "\u{F703}" : "\u{F702}"
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let arrow = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.function, .numericPad],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: right ? 124 : 123))
            NSApp.sendEvent(arrow)
        }
    }

    func profileChooserWindow(_ session: MacSession, reduceMotion: Bool = false) -> (NSWindow, NSView) {
        let host = NSHostingView(rootView: MacRootView(session: session).defaultAppStorage(session.cloud.defaults)
            .environment(\.locale, Locale(identifier: "en_US")).environment(\._accessibilityReduceMotion, reduceMotion))
        host.sizingOptions = []
        let window = keyboardFixtureWindow(size: .init(width: 760, height: 480))
        window.contentView = host
        window.orderBack(nil)
        window.makeKey()
        return (window, host)
    }

    func sendPINKey(_ characters: String, code: UInt16, to window: NSWindow) throws {
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        window.sendEvent(key)
    }

    func waitForSheet(_ window: NSWindow, open: Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while (window.attachedSheet?.contentView != nil) != open {
            guard ContinuousClock.now < deadline else {
                XCTFail(open ? "Sheet did not open" : "Sheet did not close", file: file, line: line)
                throw AppError.invalidResponse
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func renderedPoint(_ label: String, in host: NSView, capture name: String? = nil, wordOnly: Bool = false,
                       ready: @escaping (CGPoint) -> Bool = { _ in true }) async throws -> CGPoint {
        var labels: [String] = []
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            await Task.yield()
            let bitmap = try renderedShelf(host)
            let rows = try recognizedText(in: bitmap)
            labels = rows.compactMap { $0.topCandidates(1).first?.string }
            let exact = rows.last { $0.topCandidates(1).first?.string == label }
            if let row = exact ?? rows.last(where: { $0.topCandidates(1).first?.string.localizedCaseInsensitiveContains(label) == true }) {
                var box = row.boundingBox
                if wordOnly, let text = row.topCandidates(1).first, let range = text.string.range(of: label) {
                    box = try XCTUnwrap(text.boundingBox(for: range)).boundingBox
                }
                let point = CGPoint(x: box.midX * host.bounds.width,
                                    y: (host.isFlipped ? 1 - box.midY : box.midY) * host.bounds.height)
                let location = host.convert(point, to: nil)
                if ready(location) {
                    if let name { try captureControl(bitmap, name: name) }
                    return location
                }
            }
            try await Task.sleep(for: .milliseconds(30))
        } while ContinuousClock.now < deadline
        XCTFail("Missing rendered control \(label): \(labels)")
        throw AppError.notFound
    }

    fileprivate func recognizedText(in bitmap: NSBitmapImageRep) throws -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
        return request.results ?? []
    }

    fileprivate func recognizedLabels(in bitmap: NSBitmapImageRep) throws -> [String] {
        try recognizedText(in: bitmap).compactMap { $0.topCandidates(1).first?.string }
    }

    func captureControl(_ bitmap: NSBitmapImageRep, name: String) throws {
        let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                      uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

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

    func keyboardFixtureWindow(size: CGSize) -> NSWindow {
        let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.alphaValue = 0
        window.setFrameOrigin(.init(x: (NSScreen.screens.map(\.frame.maxX).max() ?? 0) + 100, y: 0))
        return window
    }

    func queueClick(_ window: NSWindow, at point: CGPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            NSApp.postEvent(event, atStart: false)
        }
    }

    func choose(_ item: String, in submenu: String? = nil, inspect: @escaping @MainActor (NSMenu) -> Void = { _ in },
                open: () throws -> Void) async throws {
        try await inspectMenu(in: submenu, open: open) { target in
            inspect(target)
            guard let entry = target.item(withTitle: item), entry.isEnabled else {
                return XCTFail("Missing \(item) in \(target.items.map(\.title))")
            }
            target.performActionForItem(at: target.index(of: entry))
        }
    }

    func inspectMenu(in submenu: String? = nil, open: () throws -> Void,
                     inspect: @escaping @MainActor (NSMenu) -> Void) async throws {
        let chosen = expectation(description: "Inspected menu")
        let ended = expectation(description: "Closed the menu")
        var dismissed: AnyCancellable?
        let observer = NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)
            .first().sink { notice in
                guard let menu = notice.object as? NSMenu else { return }
                dismissed = NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification, object: menu)
                    .first().sink { _ in ended.fulfill() }
                let select: @MainActor @Sendable () -> Void = {
                    defer { chosen.fulfill(); menu.cancelTrackingWithoutAnimation() }
                    let target: NSMenu
                    if let submenu {
                        guard let child = menu.item(withTitle: submenu)?.submenu else {
                            return XCTFail("Missing \(submenu) in \(menu.items.map(\.title))")
                        }
                        target = child
                    } else { target = menu }
                    inspect(target)
                }
                // AppKit can enter its nested menu tracking loop before the next
                // main-queue turn.
                RunLoop.main.perform(inModes: [.eventTracking, .default]) {
                    MainActor.assumeIsolated { select() }
                }
            }
        defer { observer.cancel(); dismissed?.cancel() }
        try open()
        await fulfillment(of: [chosen, ended], timeout: 3)
    }

    func selectMenuItem(_ title: String, replacing previous: String?, in window: NSWindow, at point: CGPoint,
                        choices: [String]? = nil, submenu: String? = nil) async throws {
        try await choose(title, in: submenu, inspect: { menu in
            if let choices {
                let enabled = menu.items.filter { $0.isEnabled && !$0.isHidden && !$0.title.isEmpty }
                XCTAssertEqual(enabled.map(\.title).sorted(), choices.sorted())
                if let previous, !choices.contains(previous) {
                    XCTAssertEqual(menu.item(withTitle: previous)?.isEnabled, false)
                    XCTAssertEqual(menu.item(withTitle: previous)?.isHidden, false)
                }
            }
            XCTAssertEqual(menu.items.filter { $0.state == .on }.map(\.title), previous.map { [$0] } ?? [])
        }) { try click(window, at: point) }
        await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.default]) { continuation.resume() }
        }
    }
}

@MainActor
final class MacSetupPresentationTests: XCTestCase {
    private final class RoutePresentation: NSObject, AVRoutePickerViewDelegate {
        var opened = false

        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            opened = true
        }
    }

    private lazy var bitmapWindow: NSPanel = {
        let panel = offscreenWindow(size: .zero)
        addTeardownBlock { @MainActor in panel.close() }
        return panel
    }()

    private lazy var previewWindow: NSWindow = {
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        addTeardownBlock { @MainActor in window.close() }
        return window
    }()

    private struct ThemeProbe: View {
        @Environment(\.themePalette) private var palette
        @Environment(\.colorScheme) private var scheme
        @Environment(\.gradientBackgroundsEnabled) private var gradient
        let report: (ThemePalette, ColorScheme, Bool) -> Void

        var body: some View {
            MacPageBackground()
                .onAppear { report(palette, scheme, gradient) }
                .onChange(of: palette) { report(palette, scheme, gradient) }
                .onChange(of: scheme) { report(palette, scheme, gradient) }
                .onChange(of: gradient) { report(palette, scheme, gradient) }
        }
    }

    func testMacThemeFollowsSystemAfterExplicitOverrideAndKeepsGradientIndependent() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ThemeSettingsModel(store: ThemeSettingsStore(defaults: defaults))
        var observed: (ThemePalette, ColorScheme, Bool)?
        let host = NSHostingView(rootView: ThemeProbe { observed = ($0, $1, $2) }.macAppearance(model))
        let window = offscreenWindow(size: .init(width: 300, height: 180))
        let systemScheme: ColorScheme = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua ? .light : .dark
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        for theme in [AppTheme.light, .pureBlack, .dark, .system, .light, .system] {
            model.theme = theme
            for gradient in [true, false] {
                model.gradientEnabled = gradient
                let expected = ThemePalette.palette(for: theme, systemColorScheme: systemScheme)
                try await waitFor("Incorrect Mac palette for \(theme), gradient: \(gradient)") {
                    observed?.0 == expected && observed?.1 == (expected.isLight ? .light : .dark) && observed?.2 == gradient
                        && window.appearance?.name == theme.preferredColorScheme.map { $0 == .light ? .aqua : .darkAqua }
                }
            }
        }
    }

    func testBlackAndLightStayInSyncAcrossProfileAndSettingsChanges() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let original = try XCTUnwrap(session.viewer)
        original.appearance.theme = .pureBlack
        session.addProfile(named: "Guest")
        let guest = try XCTUnwrap(session.viewer)
        XCTAssertNotEqual(guest.profileID, original.profileID)
        guest.appearance.theme = .light

        let main = offscreenWindow(size: .init(width: 900, height: 620))
        let settings = offscreenWindow(size: .init(width: 800, height: 650))
        defer { settings.close(); main.close() }
        let root = NSHostingView(rootView: MacRootView(session: session)
            .defaultAppStorage(defaults).environment(\.colorScheme, .light))
        let controls = NSHostingView(rootView: MacPlaybackSettings(session: session)
            .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.colorScheme, .dark).environment(\._accessibilityReduceMotion, true))
        root.sizingOptions = []
        controls.sizingOptions = []
        main.contentView = root
        settings.contentView = controls
        main.orderBack(nil)
        settings.orderBack(nil)

        func check(_ theme: AppTheme, route: String) async throws {
            let appearance: NSAppearance.Name = theme == .light ? .aqua : .darkAqua
            try await waitFor("Window appearance did not follow \(route) to \(theme)") {
                session.appearance?.theme == theme && main.appearance?.name == appearance
                    && settings.appearance?.name == appearance
            }
            _ = try await renderedPoint("Gradient Backgrounds", in: controls, capture: "\(route)-\(theme.rawValue)")
            try captureControl(renderedShelf(root), name: "Main-\(route)-\(theme.rawValue)")
        }

        try await waitFor("Initial Light appearance did not reach both windows") {
            main.appearance?.name == .aqua && settings.appearance?.name == .aqua
        }
        session.select(profile: original.profileID)
        try await check(.pureBlack, route: "Profile")
        session.select(profile: guest.profileID)
        try await check(.light, route: "Profile")
        try click(settings, at: await renderedPoint("Black", in: controls))
        try await check(.pureBlack, route: "Settings")
        try click(settings, at: await renderedPoint("Light", in: controls))
        try await check(.light, route: "Settings")
    }

    func testCompactBackgroundUsesTheSameMeshScaleAsHome() throws {
        func renderBackground(_ size: CGSize) throws -> NSBitmapImageRep {
            let host = NSHostingView(rootView: MacPageBackground()
                .environment(\.themePalette, .dark).environment(\.gradientBackgroundsEnabled, true))
            host.sizingOptions = []
            let window = offscreenWindow(size: size)
            window.contentView = host
            window.orderBack(nil)
            defer { window.close() }
            return try renderedShelf(host)
        }
        let home = try renderBackground(MacRootView.defaultWindowSize)
        let sheet = try renderBackground(.init(width: 360, height: 276))
        let dx = (home.pixelsWide - sheet.pixelsWide) / 2
        let dy = (home.pixelsHigh - sheet.pixelsHigh) / 2
        for x in [12, sheet.pixelsWide - 12] {
            for y in [12, sheet.pixelsHigh - 12] {
                let actual = try XCTUnwrap(sheet.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let expected = try XCTUnwrap(home.colorAt(x: x + dx, y: y + dy)?.usingColorSpace(.sRGB))
                XCTAssertEqual(actual.redComponent, expected.redComponent, accuracy: 0.01)
                XCTAssertEqual(actual.greenComponent, expected.greenComponent, accuracy: 0.01)
                XCTAssertEqual(actual.blueComponent, expected.blueComponent, accuracy: 0.01)
            }
        }
    }

    private func renderedButtonBezel(_ button: some View) throws -> CGSize {
        let host = NSHostingView(rootView: button.frame(width: 100, height: 100).background(Color.black)
            .environment(\.themePalette, .dark).environment(\.colorScheme, .dark))
        let window = offscreenWindow(size: .init(width: 100, height: 100))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let image = try renderedShelf(host)
        let scale = CGFloat(image.pixelsWide) / host.bounds.width
        func painted(_ x: Int, _ y: Int) throws -> Bool {
            let pixel = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            return pixel.brightnessComponent > 0.04
        }
        let width = try (0..<image.pixelsWide).filter { try painted($0, image.pixelsHigh / 2) }.count
        let height = try (0..<image.pixelsHigh).filter { try painted(image.pixelsWide / 2, $0) }.count
        return CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
    }

    func testProfileNavigationCirclesMatchHeroHeight() throws {
        for back in [true, false] {
            let bezel = try renderedButtonBezel(MacSheetNavigationButton(back: back) {})
            XCTAssertEqual(bezel.width, MacPageLayout.headerHeight, accuracy: 1)
        }
    }

    func testSettingsIconsKeepTheSameSizeAndMatchRegularButtonHeight() throws {
        let regular = try renderedButtonBezel(Button("Edit") {}.buttonStyle(.bordered))
        let pin = try renderedButtonBezel(MacSettingsIconButton(title: "Pin", systemImage: "pin") {})
        XCTAssertGreaterThan(pin.width, 0)
        XCTAssertEqual(pin.height, regular.height, accuracy: 1)
        for symbol in ["pin.fill", "pencil", "minus", "xmark"] {
            let size = try renderedButtonBezel(MacSettingsIconButton(title: "Edit", systemImage: symbol) {})
            XCTAssertEqual(size, pin, symbol)
        }
    }

    func testProfileChooserKeepsRoundAvatarsAndPINWithoutOnboardingBranding() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfileStore(defaults: defaults)
        var locked = Profile(name: "Morgan", avatarSymbol: "moon.stars.fill", colorIndex: 23,
                             lock: try XCTUnwrap(ProfileLock.make(pin: "1234", iterations: 10)))
        let portrait = LinearGradient(colors: [.indigo, .pink], startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(width: 240, height: 240)
            .overlay { Text(verbatim: "🧑🏽‍🚀").font(.system(size: 166)) }
        let bytes = try XCTUnwrap(ImageRenderer(content: portrait).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            guard request.target.hasPrefix("/Users/viewer/Images/Primary") else { return .init(status: 404) }
            return .init(headers: ["Content-Type": "image/tiff"], body: bytes)
        }
        addTeardownBlock { await server.stop() }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let source = MediaServer(id: suite, name: "Cinema", baseURL: try await server.start(), provider: .emby)
        let account = try store.registerAuthenticatedSession(.init(server: source, userID: "viewer", userName: "Morgan",
                                                                   deviceID: "test", accessToken: "fixture")).account
        let identity = ProfilePhotoSource(accountID: account.id)
        let missing = try await ProfilePhotoCache.shared.prepare(.bytes(bytes), source: identity)
        locked.setAvatarPhoto(missing.url.absoluteString, source: identity)
        XCTAssertNil(MacProfileAvatar.cachedImage(locked))
        let household = [Profile(id: ProfileStore.defaultProfileID, name: "Alex", avatarSymbol: "film.fill", colorIndex: 5),
                         locked, Profile(name: "Sam", avatarEmoji: "🍿", avatarEmojiColorIndex: 13)]
        profiles.saveProfiles(household)
        profiles.setFirstRunProfileSetupComplete(true)
        for profile in household { profiles.setActiveAccountIDs([], forProfile: profile.id) }
        profiles.setActiveAccountIDs([account.id], forProfile: locked.id)
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { store }
        await session.portraits.load(session)
        XCTAssertNotNil(session.portraits[locked])
        XCTAssertNil(session.library)
        XCTAssertNil(session.viewer)
        let model = ThemeSettingsModel(store: ThemeSettingsStore(defaults: defaults))
        model.gradientEnabled = true
        let host = NSHostingView(rootView: MacWelcome().environment(session).defaultAppStorage(defaults)
            .environment(\.locale, Locale(identifier: "en_US")).macAppearance(model))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        for theme in [AppTheme.light, .dark, .pureBlack] {
            model.theme = theme
            try await waitFor("Chooser appearance did not change") {
                window.appearance?.name == (theme == .light ? .aqua : .darkAqua)
            }
            let heading = try await renderedPoint("watching", in: host, capture: "Chooser-\(theme.rawValue)")
            let name = try await renderedPoint(locked.name, in: host)
            XCTAssertEqual(heading.x, host.bounds.midX, accuracy: 20)
            XCTAssertEqual(heading.y - name.y, 168, accuracy: 15)
            XCTAssertEqual((heading.y + name.y) / 2, host.bounds.midY, accuracy: 15)
            if theme == .pureBlack {
                try click(window, at: .init(x: name.x, y: name.y + 68))
                try await waitFor("Locked avatar bypassed the PIN prompt") { session.unlockRequest?.profile.id == locked.id }
                XCTAssertNil(session.viewer)
                _ = try await renderedPoint("4-digit PIN", in: host, capture: "Chooser-PIN")
            }
        }
    }

    func testProfileChooserMovesTheSelectedIdentityToImmediatePINEntryAndBack() async throws {
        for reduced in [false, true] {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let profiles = ProfileStore(defaults: defaults)
            let owner = Profile(id: ProfileStore.defaultProfileID, name: "Alex")
            let others = reduced ? [] : (1...10).map { Profile(name: "Viewer \($0)") }
            let locked = Profile(name: "Morgan", avatarSymbol: "moon.stars.fill", colorIndex: 23,
                                 lock: try XCTUnwrap(ProfileLock.make(pin: "0123", iterations: 10)))
            let roster = [owner] + others + [locked]
            profiles.saveProfiles(roster)
            profiles.setFirstRunProfileSetupComplete(true)
            for profile in roster { profiles.setActiveAccountIDs([], forProfile: profile.id) }
            let session = MacSession(defaults: defaults, initialVolume: 0)
            session.restore { AccountStore(secureStore: InMemorySecureStore()) }
            let (window, host) = profileChooserWindow(session, reduceMotion: reduced)
            defer { window.close() }

            if !others.isEmpty {
                _ = try await renderedPoint(owner.name, in: host)
                let grid = try XCTUnwrap(firstView(NSScrollView.self, in: host))
                let document = try XCTUnwrap(grid.documentView)
                let end = document.isFlipped ? document.bounds.maxY - grid.contentSize.height : document.bounds.minY
                XCTAssertGreaterThan(abs(end - grid.documentVisibleRect.minY), 50)
                document.scroll(.init(x: 0, y: end))
            }
            let start = try await renderedPoint(locked.name, in: host)
            XCTAssertGreaterThan(start.x, host.bounds.midX + 50)
            try click(window, at: start)
            try await waitForPINFocus(in: window, host: host)
            XCTAssertNil(window.attachedSheet)
            try sendPINKey("0", code: 29, to: window)
            try await waitFor("The chooser dropped the first digit") {
                firstView(NSSecureTextField.self, in: host)?.currentEditor()?.string.count == 1
            }
            _ = try await renderedPoint("4-digit PIN", in: host)
            let centered = try await renderedPoint(locked.name, in: host, capture: "Inline-PIN-reduced-\(reduced)")
            XCTAssertEqual(centered.x, host.bounds.midX, accuracy: 16)
            XCTAssertNil(session.viewer)
            try sendPINKey("\u{1b}", code: 53, to: window)
            try await waitFor("Escape should cancel the request and remove the secure editor") {
                !session.switchingProfile && firstView(NSSecureTextField.self, in: host) == nil
            }
            XCTAssertNil(session.viewer)
            let restored = try await renderedPoint(locked.name, in: host) {
                reduced || (abs($0.x - start.x) <= 3 && abs($0.y - start.y) <= 3)
            }
            XCTAssertEqual(restored.x, start.x, accuracy: 3)
            XCTAssertEqual(restored.y, start.y, accuracy: 3)
            try click(window, at: restored)
            try await waitForPINFocus(in: window, host: host)
            let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
            XCTAssertTrue(editor.string.isEmpty)
            editor.insertText("0124", replacementRange: editor.selectedRange())
            _ = try await renderedPoint("unlock this profile", in: host)
            XCTAssertNil(session.viewer)
            try await waitForPINFocus(in: window, host: host)
            let retry = try XCTUnwrap(window.firstResponder as? NSTextView)
            XCTAssertTrue(retry.string.isEmpty)
            retry.insertText("012", replacementRange: retry.selectedRange())
            try sendPINKey("3", code: 20, to: window)
            try await waitFor("The fourth digit should open the selected profile") { session.viewer?.profileID == locked.id }

            session.select(profile: owner.id)
            session.select(profile: locked.id)
            try await waitForSheet(window, open: true)
            let sheet = try XCTUnwrap(window.attachedSheet)
            try await waitForPINFocus(in: sheet, host: XCTUnwrap(sheet.contentView))
            try sendPINKey("\u{1b}", code: 53, to: sheet)
            try await waitForSheet(window, open: false)
            XCTAssertEqual(session.viewer?.profileID, owner.id)
            XCTAssertFalse(session.switchingProfile)
        }
    }

    func testChooserKeepsParentalAndProfilePINsInlineWithSeparateEditors() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfileStore(defaults: defaults)
        var adult = Profile(id: ProfileStore.defaultProfileID, name: "Morgan",
                            lock: try XCTUnwrap(ProfileLock.make(pin: "6789", iterations: 10)))
        adult.replaceParentalPIN(with: try XCTUnwrap(ParentalPIN.make(pin: "2345", iterations: 10)))
        let child = Profile(name: "Sam", isKidsProfile: true)
        profiles.saveProfiles([adult, child])
        for profile in [adult, child] { profiles.setActiveAccountIDs([], forProfile: profile.id) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let (window, host) = profileChooserWindow(session)
        defer { window.close() }
        try click(window, at: await renderedPoint(adult.name, in: host))
        try await waitForPINFocus(in: window, host: host)
        XCTAssertTrue(try XCTUnwrap(session.unlockRequest).parental)
        let first = try XCTUnwrap(window.firstResponder as? NSTextView)
        first.insertText("2345", replacementRange: first.selectedRange())
        try await waitFor("Expected the destination profile lock") { session.unlockRequest?.parental == false }
        try await waitForPINFocus(in: window, host: host)
        XCTAssertNil(window.attachedSheet)
        XCTAssertTrue(try XCTUnwrap(window.firstResponder as? NSTextView).string.isEmpty)
        try sendPINKey("\u{1b}", code: 53, to: window)
        try await waitFor("Escape should discard both approvals") {
            !session.switchingProfile && firstView(NSSecureTextField.self, in: host) == nil
        }
        XCTAssertNil(session.viewer)
        try click(window, at: await renderedPoint(adult.name, in: host))
        try await waitForPINFocus(in: window, host: host)
        XCTAssertTrue(try XCTUnwrap(session.unlockRequest).parental)
    }

    @Observable fileprivate final class PINEntryFixture { var value = "" }

    private func waitForPINFocus(in window: NSWindow, host: NSView) async throws {
        try await waitFor("The secure PIN field should receive keyboard input without a click") {
            guard let editor = firstView(NSSecureTextField.self, in: host)?.currentEditor() else { return false }
            return window.firstResponder === editor
        }
    }

    func testChangePINStartsInCurrentPINAndAllowsTabToNewPIN() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        let parent = keyboardFixtureWindow(size: .init(width: 760, height: 540))
        parent.contentView = NSHostingView(rootView: Color.clear.sheet(isPresented: .constant(true)) {
            MacProfilePIN(request: nil, editing: true).environment(session)
        })
        parent.orderBack(nil)
        parent.makeKey()
        defer {
            if let sheet = parent.attachedSheet {
                sheet.makeFirstResponder(nil)
                parent.endSheet(sheet)
            }
            parent.close()
        }
        try await waitForSheet(parent, open: true)
        let window = try XCTUnwrap(parent.attachedSheet)
        let host = try XCTUnwrap(window.contentView)
        try await waitForPINFocus(in: window, host: host)
        func fields(in view: NSView) -> [NSSecureTextField] {
            if let field = view as? NSSecureTextField { return [field] }
            return view.subviews.flatMap { fields(in: $0) }
        }
        let inputs = fields(in: host).sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        guard inputs.count == 3 else { return XCTFail("Expected Current, New and Confirm PIN") }
        let editor = try XCTUnwrap(inputs[0].currentEditor())
        editor.insertText("0123")
        try await waitFor("Current PIN should accept input") { editor.string.count == 4 }
        try sendPINKey("\t", code: 48, to: window)
        try await waitFor("Tab should focus New PIN") {
            guard let editor = inputs[1].currentEditor() else { return false }
            return window.firstResponder === editor
        }
    }

    func testPINSlotsKeepOneSecureEditorThroughPasteAndDeletion() async throws {
        @Bindable var entry = PINEntryFixture()
        let host = NSHostingView(rootView: MacPINField("PIN", pin: $entry.value, variableLength: true)
            .padding(24).macSheetSurface().frame(width: 460, height: 200)
            .environment(\.themePalette, .dark).environment(\.colorScheme, .dark)
            .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = heroActionPanel(size: .init(width: 460, height: 200))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.makeFirstResponder(nil); window.close() }
        try await waitFor("The PIN window did not become key") { window.isKeyWindow }
        host.layoutSubtreeIfNeeded()
        try click(window, at: .init(x: 161, y: 90))
        try await waitForPINFocus(in: window, host: host)
        let field = try XCTUnwrap(firstView(NSSecureTextField.self, in: host))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        func slotCaret(in view: NSView) -> NSTextInsertionIndicator? {
            guard view !== field, view !== editor, !view.isHiddenOrHasHiddenAncestor else { return nil }
            if let caret = view as? NSTextInsertionIndicator, caret.automaticModeOptions.isEmpty { return caret }
            for child in view.subviews {
                if let caret = slotCaret(in: child) { return caret }
            }
            return nil
        }
        func captureCaret(_ name: String, expectedX: CGFloat) async throws {
            try await waitFor("PIN caret did not follow the focused slot: \(name)") {
                host.layoutSubtreeIfNeeded()
                guard let caret = slotCaret(in: host) else { return false }
                return abs(caret.convert(caret.bounds, to: host).midX - expectedX) < 1
            }
            let caret = try XCTUnwrap(slotCaret(in: host))
            caret.displayMode = .visible
            defer { caret.displayMode = .automatic }
            try attach(renderedShelf(host), name: name)
        }
        try await captureCaret("PIN-empty", expectedX: 161)
        let initialWidth = editor.bounds.width
        editor.insertText("012345", replacementRange: editor.selectedRange())
        try await waitFor("A longer Silo PIN should expand the row") {
            entry.value == "012345" && editor.bounds.width > initialWidth
        }
        try await captureCaret("PIN-six", expectedX: 355)
        let sixDigitWidth = editor.bounds.width
        editor.deleteBackward(nil)
        try await waitFor("Delete should remove one digit") {
            host.layoutSubtreeIfNeeded()
            return entry.value == "01234" && editor.bounds.width < sixDigitWidth
        }
        editor.insertText("6789", replacementRange: editor.selectedRange())
        try await waitFor("Long server PIN was truncated") { entry.value == "012346789" }
        XCTAssertTrue(window.firstResponder === editor)
        try await waitFor("Standard secure entry should use only its own caret") {
            host.layoutSubtreeIfNeeded()
            return field.currentEditor() === editor && window.firstResponder === editor && slotCaret(in: host) == nil
        }
        editor.selectAll(nil)
        editor.insertText("02", replacementRange: editor.selectedRange())
        try await waitFor("Replacement must return to four slots") { entry.value == "02" && editor.bounds.width == initialWidth }
        try await captureCaret("PIN-partial", expectedX: 253)
        editor.deleteBackward(nil)
        try await waitFor("Delete did not move the PIN back one slot") { entry.value == "0" }
        try await captureCaret("PIN-after-delete", expectedX: 207)
    }

    func testFixedPINRejectsInvalidPasteWithoutTruncatingToAnAcceptedCode() async throws {
        @Bindable var entry = PINEntryFixture()
        let host = NSHostingView(rootView: MacPINField("4-digit PIN", pin: $entry.value)
            .frame(width: 360, height: 160))
        host.sizingOptions = []
        let window = keyboardFixtureWindow(size: .init(width: 360, height: 160))
        window.contentView = host
        window.orderBack(nil)
        window.makeKey()
        defer { window.close() }
        try await waitForPINFocus(in: window, host: host)
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        for value in ["12345", "12a4"] {
            editor.insertText(value, replacementRange: editor.selectedRange())
            try await waitFor("Invalid paste must be rejected as a whole") { editor.string.isEmpty && entry.value.isEmpty }
        }
        editor.insertText("0123", replacementRange: editor.selectedRange())
        try await waitFor("Valid PIN with a leading zero was rejected") { entry.value == "0123" }
    }

    func testPlexUnlockShowsTheViewerAboveOneSecureField() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "cinema", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .plex)
        try session.connect(.init(server: server, userID: "owner", userName: "Owner", deviceID: "test", accessToken: "fixture"))
        defer { session.cancelPlexSwitch(); session.library?.deactivate() }
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/api/v2/home/users", json: #"{"users":[{"uuid":"family","title":"Morgan","protected":true}]}"#)
        session.plexHome.client = { PlexAuthClient(deviceProfile: .init(clientIdentifier: $0), http: http) }
        try session.addPlexProfile(.init(id: "family", name: "Morgan", requiresPIN: true), from: XCTUnwrap(session.accounts.first))
        let request = try XCTUnwrap(session.plexHome.pending)
        let host = NSHostingView(rootView: MacPlexUnlock(session: session, request: request)
            .environment(\.themePalette, .dark).environment(\.colorScheme, .dark))
        let window = keyboardFixtureWindow(size: .init(width: 416, height: 340))
        window.contentView = host
        window.orderBack(nil)
        window.makeKey()
        defer { window.close() }
        try await waitForPINFocus(in: window, host: host)
        _ = try await renderedPoint("Morgan", in: host, capture: "Plex-Unlock")
        let labels = try recognizedLabels(in: renderedShelf(host))
        XCTAssertFalse(labels.contains { $0.contains("Cinema") || $0.contains("Plex PIN") }, "\(labels)")
        try sendPINKey("0", code: 29, to: window)
        try await waitFor("The first keystroke did not reach the secure editor") {
            firstView(NSSecureTextField.self, in: host)?.currentEditor()?.string.count == 1
        }
        try attach(renderedShelf(host), name: "Plex-Unlock-Typing")
        XCTAssertFalse(http.sentPaths.contains { $0.hasSuffix("/switch") })
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("123", replacementRange: editor.selectedRange())
        try await waitFor("Plex should check the completed PIN") { http.sentPaths.contains { $0.hasSuffix("/switch") } }
    }

    func testPlexChooserShowsTheHomeUsersOwnPhotoAndSelectsTheRightIdentity() async throws {
        let suite = UUID().uuidString
        let account = Account(server: .init(id: suite, name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                            provider: .plex), userID: "owner", userName: "Owner", deviceID: "test")
        let portrait = Color.cyan.frame(width: 128, height: 128).overlay { Text(verbatim: "🐳").font(.system(size: 84)) }
        let bytes = try XCTUnwrap(ImageRenderer(content: portrait).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { _ in .init(headers: ["Content-Type": "image/tiff"], body: bytes) }
        addTeardownBlock { await server.stop() }
        let photo = try await server.start()
        let choices = [PlexHomeUser(id: "owner", name: "Alex", requiresPIN: true, isAdmin: true),
                       PlexHomeUser(id: "family", name: "Morgan", requiresPIN: true, avatarURL: photo),
                       PlexHomeUser(id: "child", name: "Sam", requiresPIN: false, isRestricted: true)]
        var selected: String?
        let host = NSHostingView(rootView: MacPlexUserChoices(account: account, users: choices) { selected = $0.id }
            .padding(16).frame(width: 416, height: 272).macSheetSurface()
            .environment(\.themePalette, .dark).environment(\.colorScheme, .dark))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 416, height: 272))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try await waitFor("Member photo did not replace the initial") {
            let image = try renderedShelf(host)
            let pixel = try XCTUnwrap(image.colorAt(x: image.pixelsWide * 56 / 416, y: image.pixelsHigh * 136 / 272)?.usingColorSpace(.sRGB))
            return pixel.blueComponent > pixel.redComponent + 0.25
        }
        let name = try await renderedPoint("Morgan", in: host, capture: "Plex-chooser")
        try click(window, at: name)
        XCTAssertEqual(selected, "family")
    }

    private struct Discovery: ServerDiscovering {
        var server: MediaServer?
        var staysOpen = false
        func discover(timeout: TimeInterval) -> AsyncStream<MediaServer> {
            AsyncStream { continuation in
                if let server { continuation.yield(server) }
                if !staysOpen { continuation.finish() }
            }
        }
    }

    private func waitFor(_ description: String, until ready: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while try !ready() {
            guard ContinuousClock.now < deadline else {
                XCTFail(description)
                throw AppError.invalidResponse
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testEmbyApprovalServerSelectionAndRestore() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults)
        session.restore { store }
        session.choosingServer = true
        let model = EmbyConnectModel(service: .init(deviceID: "test", http: MobileOnboardingHTTP()),
                                     onAuthenticated: session.connect)
        defer { model.cancel() }
        model.start()
        try await waitFor("Missing Emby approval") { if case .waiting = model.phase { true } else { false } }
        try await render("EmbyCode-dark-760", size: CGSize(width: 760, height: 480), scheme: .dark,
                         qr: EmbyConnectService.approvalURL, hasHeaderBack: true) {
            MacEmbyConnect(model: model).environment(\.macSignInBack, model.cancel)
        }
        try await waitFor("Missing approved servers") { if case .servers = model.phase { true } else { false } }
        guard case .servers(let servers) = model.phase else { return XCTFail("Expected server choices") }
        XCTAssertEqual(servers.map(\.id), ["other", "living-room"])
        XCTAssertTrue(store.loadAccounts().isEmpty)
        model.select("other")
        try await waitFor("Expected server identity mismatch") { if case .failed = model.phase { true } else { false } }
        XCTAssertTrue(store.loadAccounts().isEmpty)
        model.retry()
        guard case .servers = model.phase else { return XCTFail("Retry lost approved choices") }
        for scheme in [ColorScheme.dark, .light] {
            try await render("EmbyServers-\(scheme == .dark ? "dark" : "light")-760",
                             size: CGSize(width: 760, height: 480), scheme: scheme) {
                MacEmbyConnect(model: model).environment(\.macSignInBack, model.cancel)
            }
        }
        model.select("living-room")
        try await waitFor("Selected server did not connect") { !session.choosingServer }
        let restored = MacSession(defaults: defaults)
        restored.restore { store }
        XCTAssertEqual(restored.accounts.map(\.server.id), ["living-room"])
        XCTAssertEqual(restored.library?.account.userID, "alex")
        XCTAssertEqual(restored.viewer?.step, .libraries)
    }

    func testSiloDiscoveryStartsOnSelectionAndOpensPairingOnlyAfterClick() async throws {
        let listener = try LoopbackHTTPServer { request in
            switch request.target.prefix(while: { $0 != "?" }) {
            case "/api/v2/system/info":
                return .json(#"{"api_major":2,"server_version":"2.0","contract_digest":"fixture"}"#)
            case "/api/v2/auth/device/capability":
                return .json(#"{"state":"available","protocol_versions":[2],"allowed":true}"#)
            case "/api/v2/auth/device/start":
                return .json("""
                {"device_code":"fixture","user_code":"ABCD-EFGH","match_code":"calm river",
                 "verification_uri":"/activate","verification_uri_complete":"/activate?code=ABCD-EFGH",
                 "expires_in":600,"interval":1}
                """)
            case "/api/v2/auth/device/poll":
                return .json(#"{"status":"pending","poll_after":30,"temporary":false}"#)
            default: return .init(status: 404)
            }
        }
        addTeardownBlock { await listener.stop() }
        let address = try await listener.start()
        let discovery = SiloServerDiscovery(candidates: { [address] }, validator: ServerValidator(provider: .silo))
        let model = ServerPickerViewModel(provider: .silo, discovery: discovery, store: DiscoveryOnlyServerStore())
        let view = MacSignIn(deviceID: "test", connect: { _ in XCTFail("Unexpected login") },
                             connectMany: { _ in XCTFail("Unexpected connections") }, initialProvider: nil,
                             discoveryModel: { kind in
                                 XCTAssertEqual(kind, .silo)
                                 return model
                             }) { _ in XCTFail("Unexpected share") }
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let silo = try await renderedPoint("Silo", in: host)
        XCTAssertEqual(model.phase, .idle)
        try click(window, at: silo)
        let row = try await renderedPoint("127.0.0.1", in: host, capture: "Automatic Silo discovery")
        XCTAssertEqual(model.discoveredServers.map(\.baseURL), [address])
        XCTAssertTrue(model.manualURLText.isEmpty)
        let before = await listener.requests
        XCTAssertEqual(before.map(\.target), ["/api/v2/system/info", "/api/v2/auth/device/capability"])
        try click(window, at: row)
        let heading = try await renderedPoint("Link your Silo account", in: host)
        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(model.manualURLText, address.absoluteString)
        let deadline = ContinuousClock.now + .seconds(5)
        while await !listener.requests.contains(where: { $0.target == "/api/v2/auth/device/poll" }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let pairing = await listener.requests
        let starts = pairing.filter { $0.target == "/api/v2/auth/device/start" }
        XCTAssertEqual(starts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(starts.first?.body)) as? [String: Any])
        XCTAssertEqual(body["device_name"] as? String, "Plozz for Mac")
        XCTAssertEqual(body["device_platform"] as? String, "macOS")
        let poll = try XCTUnwrap(pairing.first { $0.target == "/api/v2/auth/device/poll" })
        XCTAssertEqual(poll.headers["x-silo-device-name"], "Plozz for Mac")
        XCTAssertEqual(poll.headers["x-silo-device-platform"], "macOS")
        XCTAssertEqual(poll.headers["x-silo-device-id"], "test")
        try click(window, at: .init(x: host.bounds.midX - 552 / 2 + 34, y: heading.y))
        _ = try await renderedPoint("Scan Again", in: host)
        let returned = await listener.requests
        XCTAssertEqual(returned.dropFirst(pairing.count).map(\.target), before.map(\.target))
        XCTAssertEqual(model.manualURLText, address.absoluteString)
    }

    func testEmbyAutoDiscoveryPreservesSuggestedAddressAndCanBeStoppedAndRetried() async throws {
        let address = try XCTUnwrap(URL(string: "https://emby.example.test/media"))
        let model = ServerPickerViewModel(provider: .emby, discovery: Discovery(staysOpen: true),
                                          store: DiscoveryOnlyServerStore())
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        let host = NSHostingView(rootView: MacManagedSignIn(kind: .emby, deviceID: "test",
            connect: { _ in XCTFail("Unexpected login") }, picker: model, suggestedURL: address))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let stop = try await renderedPoint("Stop", in: host)
        XCTAssertEqual(model.manualURLText, address.absoluteString)
        try click(window, at: stop)
        let retry = try await renderedPoint("Find Nearby Servers", in: host)
        XCTAssertEqual(model.phase, .idle)
        model.manualURLText = "custom.example.test:8443"
        try click(window, at: retry)
        try await waitFor("Retry did not start discovery") { model.phase == .scanning }
        XCTAssertEqual(model.manualURLText, "custom.example.test:8443")
        window.contentView = nil
        try await waitFor("Closing the picker left discovery running") { model.phase == .idle }
    }

    func testNearbyServerValidationAndPasswordRetry() async throws {
        let http = MobileOnboardingHTTP(rejectsFirstPassword: true, rejectsFirstQuickConnect: true)
        let address = try XCTUnwrap(URL(string: "https://living-room.example.test"))
        let server = MediaServer(id: "living-room", name: "Living Room", baseURL: address, provider: .jellyfin)
        let model = ServerPickerViewModel(provider: .jellyfin, discovery: Discovery(server: server),
                                          validator: ServerValidator(provider: .jellyfin, http: http),
                                          store: DiscoveryOnlyServerStore())
        var validated: MediaServer?
        try await render("Nearby-dark-760", size: CGSize(width: 760, height: 480), scheme: .dark, beforeCapture: {
            try await self.waitFor("Missing nearby server") { model.phase == .idle && !model.discoveredServers.isEmpty }
        }, beforeClose: {
            let found = try XCTUnwrap(model.discoveredServers.first)
            model.manualURLText = found.baseURL.absoluteString
            validated = await model.submitManualURL()
            XCTAssertEqual(model.phase, .idle)
        }) {
            MacManagedSignIn(kind: .jellyfin, deviceID: "test", connect: { _ in XCTFail("Unexpected connection") }, picker: model)
        }
        let approved = try XCTUnwrap(validated)
        XCTAssertEqual(approved.id, server.id)
        XCTAssertTrue(model.recentServers.isEmpty)
        var completed: [String] = []
        let quick = QuickConnectViewModel(service: .init(server: approved, deviceID: "test", http: http)) {
            completed.append($0.server.id)
        }
        defer { quick.cancel() }
        quick.start()
        try await waitFor("Expected Quick Connect failure") { if case .error = quick.phase { true } else { false } }
        quick.retry()
        try await waitFor("Expected approval code") { if case .awaitingApproval = quick.phase { true } else { false } }
        for scheme in [ColorScheme.light, .dark] {
            try await render("Quick-\(scheme == .dark ? "dark" : "light")-760",
                             size: CGSize(width: 760, height: 480), scheme: scheme) {
                MacQuickConnect(model: quick, showPassword: quick.cancel).environment(\.macSignInBack, quick.cancel)
            }
        }
        quick.cancel()
        let password = PasswordSignInViewModel(service: .init(server: approved, deviceID: "test", http: http)) {
            completed.append($0.server.id)
        }
        defer { password.cancel() }
        password.username = "Alex"
        password.submit()
        try await waitFor("Missing sign-in error") { if case .error = password.phase { true } else { false } }
        XCTAssertTrue(completed.isEmpty)
        try await render("Password-light-760", size: CGSize(width: 760, height: 480), scheme: .light) {
            MacPasswordForm(server: approved, model: password, showQuickConnect: {})
                .environment(\.macSignInBack, password.cancel)
        }
        password.submit()
        try await waitFor("Retry did not finish") { password.phase == .success }
        XCTAssertEqual(completed, [server.id])
    }

    func testSiloApprovalAndLockedProfileRecovery() async throws {
        let http = OnboardingPreviewHTTP(approved: true)
        let server = try await ServerValidator(provider: .silo, http: http)
            .resolveManualAddress("https://silo.example.test")
        var completed: [UserSession] = []
        let model = SiloAuthViewModel(server: server, deviceID: "test", service: .init(baseURL: server.baseURL, http: http)) {
            completed.append($0)
        }
        defer { model.cancel() }
        model.start()
        try await waitFor("Missing Silo profiles") { if case .profiles = model.phase { true } else { false } }
        guard case .profiles(let choices) = model.phase else { return XCTFail("Missing profiles") }
        let profile = try XCTUnwrap(choices.first { $0.id == "sam" })
        try await render("SiloUsers-dark-760", size: CGSize(width: 760, height: 480), scheme: .dark) {
            MacSiloForm(model: model).environment(\.macSignInBack, model.cancel)
        }
        model.select(profile)
        model.submitPIN("0000", for: profile)
        try await waitFor("Missing PIN error") { model.pinError != nil }
        XCTAssertTrue(completed.isEmpty)
        try await render("SiloPIN-light-760", size: CGSize(width: 760, height: 480), scheme: .light) {
            MacSiloForm(model: model).environment(\.macSignInBack, model.cancel)
        }
        var returnedToServer = false
        let host = NSHostingView(rootView: MacSiloForm(model: model)
            .environment(\.macSignInBack, { returnedToServer = true })
            .environment(\.locale, Locale(identifier: "en_US")))
        let window = keyboardFixtureWindow(size: host.fittingSize)
        window.contentView = host
        window.orderBack(nil)
        window.makeKey()
        defer { window.close() }
        try await waitForPINFocus(in: window, host: host)
        let unlock = try await renderedPoint("Unlock", in: host)
        XCTAssertEqual(unlock.x, host.bounds.midX, accuracy: 12)
        try click(window, at: .init(x: 32, y: host.bounds.height - 32))
        try await waitFor("Back should return to the Silo chooser") {
            if case .profiles = model.phase { true } else { false }
        }
        XCTAssertNil(model.pinError)
        XCTAssertFalse(returnedToServer)
        let chooser = try await renderedPoint("Choose a profile", in: host)
        try click(window, at: .init(x: 34, y: chooser.y))
        XCTAssertTrue(returnedToServer)
        model.select(profile)
        try await waitForPINFocus(in: window, host: host)
        model.submitPIN("0246", for: profile)
        try await waitFor("Correct PIN failed") { !completed.isEmpty }
        XCTAssertEqual(completed.map(\.server.provider), [.silo])
    }

    func testPlayerShowsBothSubtitleFilesAndReordersThemWhilePaused() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let model = try XCTUnwrap(session.viewer?.subtitles)
        let primary = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".srt")
        let second = FileManager.default.temporaryDirectory.appendingPathComponent(suite + "-2.srt")
        defer {
            session.closePlayer()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: primary)
            try? FileManager.default.removeItem(at: second)
        }
        try Data("1\n00:00:00,000 --> 00:00:30,000\nWe made it.\n\n".utf8).write(to: primary)
        try Data("1\n00:00:00,000 --> 00:00:30,000\nSecond language\n\n".utf8).write(to: second)
        model.style = .init(textColor: .yellow, background: .init(color: .black),
                            secondary: .init(placement: .above, differentiate: true, textColor: .cyan))
        model.usesSeparateLiveTVStyle = true
        model.resolvedLiveTVStyle.textColor = .white
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        session.open(video, title: "Beyond the Horizon")
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)
        let host = NSHostingView(rootView: MacPlayerView(player: player, close: session.closePlayer)
            .environment(\.macSubtitleEditor, MacPlayerSubtitleProvider(appearance: session.appearance)))
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 480),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await waitFor("No video frame") {
            player.state == .playing && player.engine.hasFirstFrameReadyForDisplay && player.engine.currentTime > 0.1
        }
        player.importSubtitle(primary)
        let info = player.engine.addExternalSubtitleTrack(.init(url: second, name: "Secondary"))
        player.chooseSubtitle(info.id, secondary: true)
        try await waitFor("The two external tracks didn't decode") {
            !player.engine.subtitleCues.isEmpty && !player.engine.secondarySubtitleCues.isEmpty
        }
        player.toggle()
        try await waitFor("The paused timeline never received the movie duration") {
            host.layoutSubtreeIfNeeded()
            guard player.state == .paused, let slider = self.timeline(in: host) else { return false }
            return slider.isEnabled && slider.maxValue > 12 && slider.maxValue == player.engine.duration
        }
        let slider = try XCTUnwrap(timeline(in: host))
        slider.doubleValue = 8
        XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
        XCTAssertEqual(player.pendingPosition, 8)
        try await waitFor("Native timeline did not seek while paused") {
            player.pendingPosition == nil && player.state == .paused && abs(player.engine.currentTime - 8) < 0.5
        }
        player.skip(4)
        XCTAssertEqual(slider.doubleValue, 12, accuracy: 0.5)
        try await waitFor("Timeline did not settle after a skip") {
            player.pendingPosition == nil && abs(slider.doubleValue - player.engine.currentTime) < 0.1
        }
        let cell = try XCTUnwrap(slider.cell as? NSSliderCell)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let knob = cell.knobRect(flipped: slider.isFlipped)
        let start = slider.convert(CGPoint(x: knob.midX, y: knob.midY), to: nil)
        let end = slider.convert(CGPoint(x: slider.bounds.midX, y: knob.midY), to: nil)
        try dragSlider(slider, from: start, to: end)
        XCTAssertFalse(player.scrubbing)
        let dragged = try XCTUnwrap(player.pendingPosition, "Slider \(slider.bounds), knob \(knob), \(start) to \(end), value \(slider.doubleValue)")
        XCTAssertEqual(dragged, slider.maxValue / 2, accuracy: 0.5)
        try await waitFor("Paused drag did not seek to the midpoint") {
            player.pendingPosition == nil && abs(player.engine.currentTime - slider.maxValue / 2) < 0.5 && player.state == .paused
        }
        XCTAssertTrue(window.makeFirstResponder(slider))
        let previous = slider.doubleValue
        XCTAssertTrue(window.firstResponder === slider)
        try sendSliderArrow(window, right: true)
        let adjusted = try XCTUnwrap(player.pendingPosition, "After right arrow: \(previous) -> \(slider.doubleValue)")
        XCTAssertEqual(adjusted, previous + 1, accuracy: 0.01)
        try await waitFor("Focused slider key did not seek") {
            player.pendingPosition == nil && abs(player.engine.currentTime - adjusted) < 0.5
        }
        XCTAssertTrue(slider.accessibilityPerformDecrement())
        let decremented = try XCTUnwrap(player.pendingPosition)
        XCTAssertEqual(decremented, previous, accuracy: 0.1)
        try await waitFor("Accessibility decrement did not seek") {
            player.pendingPosition == nil && abs(player.engine.currentTime - decremented) < 0.5
        }
        window.makeFirstResponder(nil)
        for width in [760, 1240] {
            let above = width == 760
            window.setContentSize(CGSize(width: width, height: above ? 480 : 800))
            model.style.secondary?.placement = above ? .above : .below
            player.reveal()
            var snapshot: NSBitmapImageRep?
            try await waitFor("Caption colors or order did not update at \(width)") {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                snapshot = bitmap
                let scale = bitmap.pixelsWide / width
                let middle = bitmap.pixelsWide / 2
                var yellow: Int?
                var cyan: Int?
                for y in stride(from: bitmap.pixelsHigh - 230 * scale, to: bitmap.pixelsHigh - 64 * scale, by: 2) {
                    for x in stride(from: middle - 80 * scale, to: middle + 80 * scale, by: 3) {
                        guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        guard c.brightnessComponent > 0.8, c.saturationComponent > 0.4 else { continue }
                        if (0.11...0.17).contains(c.hueComponent) { yellow = y }
                        if (0.51...0.57).contains(c.hueComponent) { cyan = y }
                    }
                }
                guard let yellow, let cyan, (above ? yellow - cyan : cyan - yellow) > 12 * scale else { return false }
                return true
            }
            try attach(XCTUnwrap(snapshot), name: "Player-dark-\(width)")
            XCTAssertGreaterThan(slider.bounds.width, 280)
        }
        let timeline = slider.convert(slider.bounds, to: nil)
        let captionsButton = CGPoint(x: host.bounds.midX + 250, y: timeline.midY)
        func primaryWidth(center: CGFloat) throws -> Int {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let region = CGRect(x: center - 180, y: host.isFlipped ? host.bounds.height - 230 : 0,
                                width: 360, height: 230)
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: region))
            host.cacheDisplay(in: region, to: image)
            var left = image.pixelsWide, right = 0
            for y in stride(from: 0, to: image.pixelsHigh, by: 3) {
                for x in stride(from: 0, to: image.pixelsWide, by: 3) {
                    guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          c.brightnessComponent > 0.8, c.saturationComponent > 0.4,
                          (0.11...0.17).contains(c.hueComponent) else { continue }
                    left = min(left, x)
                    right = max(right, x)
                }
            }
            return max(0, right - left)
        }
        let originalWidth = try primaryWidth(center: host.bounds.midX)
        XCTAssertGreaterThan(originalWidth, 0)
        try await choose("Customize subtitle style") { try queueClick(window, at: captionsButton) }
        try await waitFor("The subtitle inspector did not open inside the player") {
            player.editingSubtitleStyle && firstView(NSScrollView.self, in: host)?.documentView != nil
        }
        try attach(await compositedFixture(window), name: "SubtitleEditor-wide")
        let scroll = try XCTUnwrap(firstView(NSScrollView.self, in: host))
        let viewport = scroll.convert(scroll.bounds, to: nil)
        XCTAssertGreaterThan(viewport.minX, host.bounds.midX)
        XCTAssertGreaterThan(viewport.height, 420)
        XCTAssertLessThanOrEqual(viewport.maxX, host.bounds.maxX)
        let previewCenter = viewport.minX / 2
        XCTAssertEqual(try primaryWidth(center: previewCenter), originalWidth, accuracy: 6)
        let tabs = try XCTUnwrap(firstView(NSSegmentedControl.self, in: host))
        XCTAssertEqual(tabs.segmentCount, 5)
        let tabFrame = tabs.convert(tabs.bounds, to: nil)
        try queueClick(window, at: CGPoint(x: tabFrame.midX + 16, y: tabFrame.midY - 122))
        try await waitFor("The text size slider did not update the paused player") {
            player.captionStyle.fontScale > 1 && player.captionStyle.fontScale == model.style.fontScale
        }
        XCTAssertEqual(model.resolvedLiveTVStyle.fontScale, 1)
        XCTAssertEqual(MacViewer(profileID: session.profileID, defaults: defaults).subtitles.style.fontScale,
                       model.style.fontScale)
        for index in 0..<tabs.segmentCount {
            tabs.selectedSegment = index
            XCTAssertTrue(tabs.sendAction(tabs.action, to: tabs.target))
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try attach(bitmap, name: "SubtitleEditor-\(index)")
        }
        XCTAssertGreaterThan(try primaryWidth(center: previewCenter), originalWidth * 12 / 10)
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(model.resolvedLiveTVStyle.textColor, .white)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        NSApp.sendEvent(escape)
        try await waitFor("Escape did not restore the transport") {
            player.subtitlePresentation == nil && firstView(NSSegmentedControl.self, in: host) == nil
                && self.timeline(in: host) != nil
        }
        XCTAssertTrue(session.player === player && player.controls)
        try await choose("Customize subtitle style") { try queueClick(window, at: captionsButton) }
        window.setContentSize(.init(width: 760, height: 480))
        try await waitFor("The compact inspector did not expose scrollable controls") {
            guard let form = firstView(NSScrollView.self, in: host), let document = form.documentView else { return false }
            return host.bounds.width == 760 && document.bounds.height > form.contentSize.height
        }
        let form = try XCTUnwrap(firstView(NSScrollView.self, in: host))
        let document = try XCTUnwrap(form.documentView)
        XCTAssertGreaterThan(form.bounds.height, 280)
        XCTAssertGreaterThan(form.convert(form.bounds, to: nil).minX, host.bounds.midX)
        XCTAssertTrue(form.hasVerticalScroller)
        try attach(await compositedFixture(window), name: "SubtitleEditor-compact")
        let endY = document.isFlipped ? document.bounds.maxY - form.contentSize.height : document.bounds.minY
        form.contentView.scroll(to: CGPoint(x: 0, y: endY))
        form.reflectScrolledClipView(form.contentView)
        try await waitFor("The last subtitle controls are unreachable") {
            abs(form.documentVisibleRect.minY - endY) < 2
        }
        try attach(await compositedFixture(window), name: "SubtitleEditor-scrolled")
        try queueClick(window, at: .init(x: host.bounds.maxX - 64, y: host.bounds.maxY - 44))
        try await waitFor("Done did not close the editor") { player.subtitlePresentation == nil && form.window == nil }
        window.setContentSize(.init(width: 1240, height: 800))
        try await waitFor("The timeline did not return") {
            host.bounds.width == 1240 && self.timeline(in: host) != nil
        }
        try await choose("Later", in: "Subtitle Timing") { try queueClick(window, at: captionsButton) }
        try await waitFor("Direct subtitle timing action failed") { player.subtitleDelay == 0.25 }
        try await choose("Off", in: "Secondary Subtitles") { try queueClick(window, at: captionsButton) }
        try await waitFor("Secondary Off did not preserve the primary") {
            player.engine.activeSubtitleTrackIndex != nil && player.engine.activeSecondarySubtitleTrackIndex == nil
        }
        try await choose("Off") { try queueClick(window, at: captionsButton) }
        try await waitFor("Primary Off did not clear the selection") { player.engine.activeSubtitleTrackIndex == nil }
        try await waitFor("The old caption was not cleared") { player.engine.subtitleCues.isEmpty }
        try await choose("Customize subtitle style") { try queueClick(window, at: captionsButton) }
        try await waitFor("The sample was not rendered on the paused picture with subtitles off") {
            player.editingSubtitleStyle && ((try? primaryWidth(center: previewCenter)) ?? 0) > originalWidth
        }
        XCTAssertNil(player.engine.activeSubtitleTrackIndex)
        try queueClick(window, at: .init(x: previewCenter, y: host.bounds.midY))
        try await waitFor("Clicking the picture did not dismiss the inspector") { !player.editingSubtitleStyle }
        try await waitFor("The preview caption stayed on the picture after dismissal") {
            (try? primaryWidth(center: previewCenter)) == 0
        }
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.engine.volume, 0)
        XCTAssertEqual(MacViewer(profileID: session.profileID, defaults: defaults).subtitles.style.secondary?.placement, .below)
        XCTAssertNil(MacViewer(profileID: "another", defaults: defaults).subtitles.style.secondary)
    }

    func testBottomAudioMenuChangesThePlayingMix() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "multilingual-boost", withExtension: "mp4"))
        let player = try MacPlayer(url: file, title: "Two soundtracks")
        player.volume = 0
        let host = NSHostingView(rootView: MacPlayerView(player: player, close: {}).environment(\.locale, Locale(identifier: "en")))
        host.sizingOptions = []
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { player.stop(); window.close() }
        try await waitFor("Missing embedded audio choices") {
            player.engine.hasFirstFrameReadyForDisplay && player.state == .playing &&
                player.engine.audioTracks.count == 2 && player.engine.currentTime > 0
        }
        XCTAssertEqual(player.engine.volume, 0)
        let alternate = try XCTUnwrap(player.engine.audioTracks.first { $0.id != player.engine.activeAudioTrackIndex })
        let label = LanguageMatch.matches(alternate.language, "de") ? "German (Dolby Digital+ 5.1)" : "English (Dolby Digital+ Atmos)"
        player.reveal()
        host.layoutSubtreeIfNeeded()
        let timeline = try XCTUnwrap(self.timeline(in: host))
        let point = CGPoint(x: host.bounds.midX + 250, y: timeline.convert(timeline.bounds, to: nil).midY)
        try await choose("Later", in: "Subtitle Timing") {
            try queueClick(window, at: CGPoint(x: point.x - 36, y: point.y))
        }
        try await waitFor("First track control was not Subtitles") { player.subtitleDelay == 0.25 }
        try await choose(label, inspect: { menu in
            XCTAssertEqual(menu.items.filter { $0.state == .on }.count, 1)
            XCTAssertEqual(menu.item(withTitle: label)?.state, .off)
        }) { try queueClick(window, at: point) }
        try await waitFor("Audio choice did not reach the decoder") { player.engine.activeAudioTrackIndex == alternate.id }
        let position = player.engine.currentTime
        try await waitFor("Selected mix did not advance") { player.engine.currentTime > position + 0.25 }
        XCTAssertEqual(player.engine.volume, 0)
    }

    func testEpisodeStartsInOriginalLanguageAndManualDubFollowsSeriesNotFileIndex() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "multilingual-boost", withExtension: "mp4"))
        let movie = try Data(contentsOf: fixture)
        func episode(_ first: UInt16, _ second: UInt16) throws -> Data {
            var result = movie
            var offset = 0
            for (expected, tag) in [(0x55c4, UInt16(0x55c4)), (0x15c7, first), (0x10b5, second)] {
                let header = try XCTUnwrap(movie.range(of: Data("mdhd".utf8), in: offset..<movie.count))
                let language = header.upperBound + 20
                let range = language..<(language + 2)
                XCTAssertEqual(Array(movie[range]), [UInt8(expected >> 8), UInt8(expected & 255)])
                result.replaceSubrange(range, with: [UInt8(tag >> 8), UInt8(tag & 255)])
                offset = range.upperBound
            }
            return result
        }
        let english: UInt16 = 0x15c7, portuguese: UInt16 = 0x41f2
        let one = try episode(portuguese, english)
        let two = try episode(english, portuguese)
        let listener = try LoopbackHTTPServer { request in
            let path = String(request.target.prefix { $0 != "?" })
            let first = path.contains("/one")
            let id = first ? "one" : "two"
            switch path {
            case "/Users/u/Items/one", "/Users/u/Items/two":
                return .json("""
                {"Id":"\(id)","Name":"Pilot","Type":"Episode","SeriesId":"show","SeriesName":"Orbit"}
                """)
            case "/Items/one/PlaybackInfo", "/Items/two/PlaybackInfo":
                return .json("""
                {"MediaSources":[{"Id":"cut","Container":"mp4","SupportsDirectPlay":true,"MediaStreams":[
                {"Index":0,"Type":"Video","Codec":"h264","Width":1280,"Height":720},
                {"Index":1,"Type":"Audio","Codec":"eac3","Language":"\(first ? "por" : "eng")","Channels":6,"IsDefault":true},
                {"Index":2,"Type":"Audio","Codec":"eac3","Language":"\(first ? "eng" : "por")","Channels":6}]}]}
                """)
            case "/Videos/one/stream.mp4", "/Videos/two/stream.mp4":
                return MacPlaybackTests.mediaResponse(request, media: first ? one : two, type: "video/mp4", etag: id)
            case "/Users/u/Items/Latest": return .json("[]")
            case "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped": return .init(status: 204)
            default: return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        addTeardownBlock { await listener.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        let viewer = try XCTUnwrap(session.viewer)
        let host = NSHostingView(rootView: MacRootView(session: session).environment(\.locale, Locale(identifier: "en")))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 480), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close(); library.deactivate() }
        var item = MediaItem(id: "one", title: "Pilot", originalLanguage: "en", kind: .episode, seriesID: "show")
        func start(_ language: String) async throws -> MacPlayer {
            session.play(item, version: MediaVersion(id: "cut"))
            try await waitFor("Negotiation did not settle") { !session.busy }
            let player = try XCTUnwrap(session.player)
            try await waitFor("No first frame with two audio tracks") {
                player.engine.hasFirstFrameReadyForDisplay && player.state == .playing && player.engine.audioTracks.count == 2
            }
            XCTAssertEqual(player.engine.volume, 0)
            let active = try XCTUnwrap(player.engine.audioTracks.first { $0.id == player.engine.activeAudioTrackIndex })
            XCTAssertTrue(LanguageMatch.matches(active.language, language), "Selected \(active.language ?? "-") instead of \(language)")
            guard case .video(let video) = player.request else { throw AppError.invalidResponse }
            XCTAssertEqual(video.streamingOptions?.audioTrack?.id, active.id)
            return player
        }
        let first = try await start("en")
        let memory = viewer.trackMemory(accountID: library.account.id)
        XCTAssertNil(memory.rememberedSeriesAudio(for: item))
        let alternate = try XCTUnwrap(first.engine.audioTracks.first { LanguageMatch.matches($0.language, "pt") })
        first.reveal()
        host.layoutSubtreeIfNeeded()
        let timeline = try XCTUnwrap(self.timeline(in: host))
        let point = CGPoint(x: host.bounds.midX + 250, y: timeline.convert(timeline.bounds, to: nil).midY)
        try await choose("Portuguese (Dolby Digital+ Atmos)") { try queueClick(window, at: point) }
        try await waitFor("Manual dub did not become active") { first.engine.activeAudioTrackIndex == alternate.id }
        XCTAssertEqual(memory.rememberedAudioLanguage(for: item), "pt")
        XCTAssertNil(viewer.trackMemory(accountID: "other").rememberedSeriesAudio(for: item))
        XCTAssertNil(MacViewer(profileID: "other", defaults: defaults).trackMemory(accountID: library.account.id)
            .rememberedSeriesAudio(for: item))
        session.closePlayer()
        item.id = "two"
        let next = try await start("pt")
        XCTAssertNotEqual(next.engine.activeAudioTrackIndex, alternate.id)
        session.closePlayer()
        viewer.playback.settings.rememberAudioTrackPerSeries = false
        _ = try await start("en")
    }

    func testSeriesSubtitlesFollowPrimaryRoleNotStreamNumber() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "embedded", withExtension: "mp4"))
        let movie = try Data(contentsOf: file)
        let listener = try LoopbackHTTPServer { request in
            let path = String(request.target.prefix { $0 != "?" })
            let id = path.split(separator: "/").last(where: { ["one", "two", "three"].contains($0) }) ?? "one"
            if path.hasPrefix("/Users/u/Items/"), path != "/Users/u/Items/Latest" {
                return .json("""
                {"Id":"\(id)","Name":"Episode","Type":"Episode","SeriesId":"show","SeriesName":"Orbit"}
                """)
            }
            if path.hasSuffix("/PlaybackInfo") {
                return .json("""
                {"MediaSources":[{"Id":"cut","Container":"mp4","SupportsDirectPlay":true,"MediaStreams":[
                {"Index":0,"Type":"Video","Codec":"h264","Width":1280,"Height":720},
                {"Index":1,"Type":"Audio","Codec":"aac","Language":"eng","Channels":2},
                {"Index":2,"Type":"Subtitle","Codec":"mov_text","Language":"eng","IsDefault":true},
                {"Index":\(id == "one" ? 4 : 7),"Type":"Subtitle","Codec":"subrip","IsExternal":true,
                 "Language":"\(id == "three" ? "fra" : "eng")","IsForced":true},
                {"Index":9,"Type":"Subtitle","Codec":"subrip","IsExternal":true,"Language":"deu"}]}]}
                """)
            }
            if path.hasSuffix("/stream.mp4") {
                return MacPlaybackTests.mediaResponse(request, media: movie, type: "video/mp4", etag: String(id))
            }
            if path.contains("/Subtitles/") {
                if path.contains("/9/") { return .init(status: 404) }
                let caption = Data("1\n00:00:00,000 --> 00:00:11,000\nForced dialogue\n\n".utf8)
                return MacPlaybackTests.mediaResponse(request, media: caption, type: "application/x-subrip", etag: "srt")
            }
            if path.hasPrefix("/Sessions/Playing") { return .init(status: 204) }
            return .json(path.hasSuffix("/Latest") ? "[]" : #"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await listener.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        let viewer = try XCTUnwrap(session.viewer)
        let memory = viewer.trackMemory(accountID: library.account.id)
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        window.contentView = NSHostingView(rootView: MacRootView(session: session))
        window.orderBack(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close(); library.deactivate() }
        var item = MediaItem(id: "one", title: "Episode", originalLanguage: "en", kind: .episode, seriesID: "show")
        func start(_ id: String, negotiated: Int?) async throws -> MacPlayer {
            session.closePlayer()
            item.id = id
            session.play(item, version: MediaVersion(id: "cut"))
            try await waitFor("No initialized episode") { !session.busy && session.player?.state == .playing }
            let player = try XCTUnwrap(session.player)
            try await waitFor("Missing full English decoder track") {
                player.engine.subtitleTracks.contains { !$0.isExternal } && player.engine.currentTime > 0.1
            }
            XCTAssertEqual(player.engine.volume, 0)
            guard case .video(let request) = player.request else { throw AppError.invalidResponse }
            let options = try XCTUnwrap(request.streamingOptions)
            XCTAssertEqual(options.subtitleTrack?.id, negotiated)
            XCTAssertEqual(options.subtitlesOff, negotiated == nil)
            return player
        }
        func select(_ player: MacPlayer, id: Int, secondary: Bool = false) throws {
            let track = try XCTUnwrap(player.sidecars.first { $0.id == id })
            player.selectMenuTrack(.init(track: track, title: track.displayTitle), secondary: secondary)
        }

        let first = try await start("one", negotiated: 2)
        try select(first, id: 4)
        let forced = RememberedSubtitleSelection.language("en", forced: true)
        try await waitFor("Manual forced selection was not decoded and saved") {
            !first.engine.subtitleCues.isEmpty && memory.rememberedSubtitle(for: item) == forced
        }
        XCTAssertNil(viewer.trackMemory(accountID: "other").rememberedSubtitle(for: item))
        XCTAssertNil(MacViewer(profileID: "other", defaults: defaults).trackMemory(accountID: library.account.id)
            .rememberedSubtitle(for: item))

        let second = try await start("two", negotiated: 7)
        try await waitFor("Renumbered forced track did not render") {
            second.engine.subtitleTracks.contains { $0.id == second.engine.activeSubtitleTrackIndex && $0.isForced }
                && !second.engine.subtitleCues.isEmpty
        }
        let third = try await start("three", negotiated: nil)
        XCTAssertNil(third.engine.activeSubtitleTrackIndex, "Neither full English nor forced French is a match")
        try select(third, id: 7, secondary: true)
        try await waitFor("Secondary subtitle not selected") { third.engine.activeSecondarySubtitleTrackIndex != nil }
        third.selectSubtitleOff(secondary: true)
        try select(third, id: 9)
        try await waitFor("Broken sidecar was not reported") { third.subtitleFailed }
        XCTAssertEqual(memory.rememberedSubtitle(for: item), forced)
        third.selectSubtitleOff(secondary: false)
        XCTAssertEqual(MacViewer(profileID: viewer.profileID, defaults: defaults).trackMemory(accountID: library.account.id)
            .rememberedSubtitle(for: item), .off)
        let off = try await start("two", negotiated: nil)
        XCTAssertNil(off.engine.activeSubtitleTrackIndex)
        viewer.playback.settings.rememberSubtitleTrackPerSeries = false
        let disabled = try await start("one", negotiated: 2)
        try select(disabled, id: 4)
        try await waitFor("Disabled memory should not prevent manual selection") { !disabled.engine.subtitleCues.isEmpty }
        XCTAssertEqual(memory.rememberedSubtitle(for: item), .off)
    }

    private func silentWave() throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320000))
        buffer.frameLength = buffer.frameCapacity
        try XCTUnwrap(buffer.floatChannelData)[0].update(repeating: 0, count: Int(buffer.frameLength))
        try AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)
        return try Data(contentsOf: file)
    }

    private func checkMusicScrubber(_ slider: NSSlider, player: MacPlayer, host: NSView, glass: Bool) async throws {
        let window = try XCTUnwrap(host.window)
        let frame = slider.convert(slider.bounds, to: nil)
        let stack = try XCTUnwrap(slider.superview as? NSStackView)
        let times = try XCTUnwrap(stack.arrangedSubviews.first as? NSStackView)
        let elapsed = try XCTUnwrap(times.arrangedSubviews.first as? NSTextField)
        let remaining = try XCTUnwrap(times.arrangedSubviews.last as? NSTextField)
        func capture(_ state: String) async throws {
            if glass {
                try attach(await compositedFixture(window), name: "Music-glass-\(state)")
            } else {
                try attach(renderedShelf(host), name: "Music-\(state)")
            }
        }
        func filledHeight() -> CGFloat {
            guard let image = try? renderedShelf(host) else { return -1 }
            let scale = CGFloat(image.pixelsHigh) / host.bounds.height
            let x = Int((frame.minX + frame.width * 0.2) * scale)
            let bottom = Int((host.bounds.height - frame.minY) * scale)
            var pixels = 0
            for offset in (Int(4 * scale) + 1)...Int(24 * scale) {
                guard let color = image.colorAt(x: x, y: bottom - offset)?.usingColorSpace(.sRGB) else { return -1 }
                if color.brightnessComponent < 0.4 { pixels += 1 }
                else if pixels > 0 { break }
            }
            return CGFloat(pixels) / scale
        }
        func hover(_ entered: Bool) throws {
            let event = try XCTUnwrap(NSEvent.enterExitEvent(
                with: entered ? .mouseEntered : .mouseExited, location: CGPoint(x: frame.midX, y: frame.minY + 19),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, trackingNumber: 1, userData: nil))
            if entered { slider.mouseEntered(with: event) } else { slider.mouseExited(with: event) }
        }
        func send(_ type: NSEvent.EventType, _ fraction: CGFloat) throws {
            let point = CGPoint(x: frame.minX + frame.width * fraction, y: frame.midY)
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)))
        }
        XCTAssertEqual(elapsed.alphaValue, 0)
        if !glass { XCTAssertEqual(filledHeight(), 2, accuracy: 0.5) }
        let start = ContinuousClock.now
        try hover(true)
        XCTAssertFalse(player.musicTimelineExpanded)
        try await waitFor("Hover didn't expand the scrubber") { player.musicTimelineExpanded }
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .milliseconds(190))
        try await waitFor("Hover didn't reveal the music times") { elapsed.alphaValue == 1 }
        XCTAssertTrue(remaining.stringValue.hasPrefix("−"))
        if !glass { XCTAssertEqual(filledHeight(), 8, accuracy: 0.5) }
        try await capture("hover")
        try hover(false)
        try await waitFor("Leaving the scrubber didn't restore the track") { remaining.alphaValue == 0 }
        try hover(true)
        try send(.leftMouseDown, 0.25)
        XCTAssertTrue(player.scrubbing && player.musicTimelineExpanded)
        XCTAssertEqual(slider.doubleValue, 5, accuracy: 0.1)
        try send(.leftMouseDragged, 0.61)
        try await waitFor("Press didn't reveal the music times") { elapsed.alphaValue == 1 }
        XCTAssertNil(player.pendingPosition)
        XCTAssertEqual(elapsed.stringValue, "0:12")
        XCTAssertEqual(remaining.stringValue, "−0:08")
        if !glass { XCTAssertEqual(filledHeight(), 10, accuracy: 0.5) }
        try await capture("drag")
        try send(.leftMouseUp, 0.61)
        XCTAssertFalse(player.scrubbing)
        XCTAssertTrue(player.musicTimelineExpanded)
        try hover(false)
        try await waitFor("Releasing the music scrubber didn't seek") {
            player.pendingPosition == nil && abs(player.engine.currentTime - 12.2) < 0.5
        }
        guard !glass else { return }
        XCTAssertTrue(window.makeFirstResponder(slider))
        try await waitFor("Focus didn't reveal the music times") { elapsed.alphaValue == 1 }
        window.makeFirstResponder(nil)
        try await waitFor("Timeline didn't collapse after losing focus") {
            elapsed.alphaValue == 0 && abs(filledHeight() - 2) < 0.5
        }
    }

    func testSpokenMusicProviderQueriesStayInTheSelectedLibrary() async throws {
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            switch path {
            case "/library/sections/8/all" where request.target.contains("type=9") && request.target.contains("title=Coast"):
                return .json(#"{"MediaContainer":{"librarySectionID":8,"Metadata":[{"ratingKey":"5","title":"Coast","type":"album"}]}}"#)
            case "/rest/search3.view" where request.target.contains("query=Coast") && request.target.contains("artistCount=100"):
                return .json(#"{"subsonic-response":{"status":"ok","searchResult3":{"artist":[{"id":"5","name":"Coast"}]}}}"#)
            case "/Users/u/Items" where request.target.contains("ArtistIds=5") && request.target.contains("ParentId=8"):
                return .json(#"{"Items":[{"Id":"one","Type":"Audio","Name":"Daybreak"}],"TotalRecordCount":1}"#)
            default: return .init(status: 404)
            }
        }
        addTeardownBlock { await server.stop() }
        let url = try await server.start()
        func login(_ kind: ProviderKind) -> UserSession {
            UserSession(server: .init(id: "catalog", name: "Music", baseURL: url, provider: kind),
                        userID: "u", userName: "Viewer", deviceID: "test",
                        accessToken: kind == .subsonic ? #"{"username":"u","apiKey":"fixture"}"# : "fixture")
        }
        let plex = PlexProvider(session: login(.plex))
        let albums = try await plex.searchMusic("Coast", in: "8", kind: .album, page: .init(limit: 100))
        XCTAssertEqual(albums.albums.map(\.title), ["Coast"])
        let subsonic = try SubsonicProvider(context: .init(session: login(.subsonic), accountID: "music", credentialRevision: .init()))
        let artists = try await subsonic.searchMusic("Coast", in: "music", kind: .artist, page: .init(limit: 100))
        XCTAssertEqual(artists.artists.map(\.name), ["Coast"])
        for kind in [ProviderKind.jellyfin, .emby] {
            let songs = try await JellyfinProvider(session: login(kind)).tracks(by: "5", in: "8")
            XCTAssertEqual(songs.map(\.title), ["Daybreak"])
        }
    }

    func testMusicIntentsResolveExactVisibleSongsAndDriveMutedQueue() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let media = try silentWave()
        let song = #"{"Id":"one","Name":"Daybreak","Artists":["June Vale"],"Type":"Audio","Container":"wav"}"#
        let other = #"{"Id":"two","Name":"Daybreak","Artists":["West"],"Type":"Audio","Container":"wav"}"#
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.hasSuffix("/Views") {
                return .json(#"{"Items":[{"Id":"records","Name":"Records","CollectionType":"music"}]}"#)
            }
            if path == "/Users/u/Items", request.target.contains("ParentId=records"),
               request.target.contains("IncludeItemTypes=Audio"), request.target.contains("SearchTerm=") {
                let hit = request.target.contains("StartIndex=1") ? other : song
                return .json(#"{"Items":[\#(hit)],"TotalRecordCount":2}"#)
            }
            if path == "/Users/u/Items/one" { return .json(song) }
            if path.hasPrefix("/Audio/") {
                return MacPlaybackTests.mediaResponse(request, media: media, type: "audio/wav", etag: "\"audio\"")
            }
            if path.hasPrefix("/Sessions/") { return .init(status: 204) }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore())
        defer {
            MediaVoice.current = nil
            session.cancelPreparation()
            session.closePlayer()
            session.library?.deactivate()
            defaults.removePersistentDomain(forName: suite)
        }
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let source = MediaServer(id: "music", name: "Concerts", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: source, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let viewer = try XCTUnwrap(session.viewer)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        MediaVoice.current = session
        let library = try XCTUnwrap(session.library)
        let partial = try await session.spokenMusic().musicSelections(matching: "Day", kind: .track)
        XCTAssertTrue(partial.isEmpty)
        let intent = PlayPlozzMusic()
        intent.kind = .song
        intent.placement = .play
        intent.name = "Daybreak"
        do {
            try await session.spokenMusic().playSpokenMusic("Daybreak", kind: .track)
            XCTFail("Must not guess which artist to play")
        } catch AppError.conflict {}
        do {
            try await session.spokenMusic().playSpokenMusic("Daybreak", kind: .track) { choices in
                let choice = try XCTUnwrap(choices.first { $0.contains("West") })
                library.home.setEnabled(false, for: "\(library.account.id):records")
                return choice
            }
            XCTFail("A visibility change during disambiguation must invalidate the result")
        } catch AppError.cancelled {}
        library.home.setEnabled(true, for: "\(library.account.id):records")
        XCTAssertTrue(session.queue.isEmpty)
        intent.artist = "June Vale"
        _ = try await intent.perform()
        try await waitFor("No music player") { session.player != nil }
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 110),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: MacMiniPlayer(player: player).environment(session))
        window.orderBack(nil)
        defer { window.close() }
        try await waitFor("No muted playback") { player.state == .playing }
        XCTAssertEqual(session.playingTrack?.id, "one")
        let control = ControlPlozzPlayback()
        control.command = .pause
        _ = try await control.perform()
        try await waitFor("Siri didn't pause") { player.musicPaused }
        _ = try await control.perform()
        XCTAssertTrue(player.musicPaused)
        XCTAssertThrowsError(try session.setVoiceVolume(101))
        XCTAssertThrowsError(try session.seekFromVoice(.nan))
        let selections = try await session.spokenMusic().musicSelections(matching: "Daybreak", kind: .track)
        let id = try XCTUnwrap(selections.first { $0.performer == "West" }?.id)
        #if canImport(MediaIntents) && compiler(>=6.4)
        if #available(macOS 27.0, *) {
            let songs = try await PlozzSong.defaultQuery.entities(for: [id])
            let action = PlayPlozzAudio()
            action.audioEntity = .song(try XCTUnwrap(songs.first))
            action.queueLocation = .next
            action.playbackAttributes = []
            _ = try await action.perform()
        } else {
            try await session.spokenMusic().playMusicSelection(id, kind: .track, action: .next, shuffle: false, repeating: false)
        }
        #else
        try await session.spokenMusic().playMusicSelection(id, kind: .track, action: .next, shuffle: false, repeating: false)
        #endif
        XCTAssertEqual(session.queue.map(\.id), ["one", "two"])
        XCTAssertTrue(session.player === player && player.musicPaused)
        try session.controlPlayback(.repeatAll)
        XCTAssertEqual(session.repeatMode, .all)
        try session.controlPlayback(.shuffle)
        XCTAssertTrue(session.queueShuffled)
        try session.controlPlayback(.unshuffle)
        XCTAssertEqual(session.queue.map(\.id), ["one", "two"])
        try session.controlPlayback(.queue)
        XCTAssertEqual(session.musicPanel, .queue)
        try session.controlPlayback(.minimize)
        XCTAssertNil(session.musicPanel)
        try session.controlPlayback(.resume)
        try await waitFor("Siri didn't resume") { player.state == .playing }
        library.home.setEnabled(false, for: "\(library.account.id):records")
        let hidden = try await session.spokenMusic().musicSelections(for: [id], kind: .track)
        XCTAssertTrue(hidden.isEmpty)
        XCTAssertThrowsError(try session.controlPlayback(.resume))
        XCTAssertEqual(player.engine.volume, 0)
    }

    func testMutedMiniPlayerKeepsTimelineAcrossQueueChanges() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let media = try silentWave()
        let cover = try XCTUnwrap(ImageRenderer(content: LinearGradient(colors: [.indigo, .orange],
            startPoint: .topLeading, endPoint: .bottomTrailing).frame(width: 120, height: 120)
            .overlay { Image(systemName: "sun.horizon.fill").font(.largeTitle).foregroundStyle(.white) })
            .nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path == "/cover" { return .init(headers: ["Content-Type": "image/tiff"], body: cover) }
            if path.hasPrefix("/Audio/") {
                return MacPlaybackTests.mediaResponse(request, media: media, type: "audio/wav", etag: "\"audio\"")
            }
            if path.hasPrefix("/Users/u/Items/") {
                return .json(#"{"Id":"\#(path.split(separator: "/").last ?? "")","Name":"Song","Type":"Audio","Container":"wav"}"#)
            }
            return .init(status: 204)
        }
        addTeardownBlock { await server.stop() }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let source = MediaServer(id: "music", name: "Concerts", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: source, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        defer { session.cancelPreparation(); session.closePlayer(); session.library?.deactivate() }
        func waitForQueueFocus(_ panel: NSWindow, near y: Int, capture: String? = nil) async throws {
            let content = try XCTUnwrap(panel.contentView)
            try await waitFor("No focused queue row at \(y)") {
                content.layoutSubtreeIfNeeded()
                panel.displayIfNeeded()
                guard let image = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return false }
                content.cacheDisplay(in: content.bounds, to: image)
                let scale = CGFloat(image.pixelsWide) / content.bounds.width
                let row = Int(CGFloat(y) * scale)
                guard let background = image.colorAt(x: Int(20 * scale), y: row)?.usingColorSpace(.sRGB) else { return false }
                return (Int(22 * scale)...Int(26 * scale)).contains { x in
                    guard let color = image.colorAt(x: x, y: row)?.usingColorSpace(.sRGB) else { return false }
                    return abs(color.brightnessComponent - background.brightnessComponent) > 0.35
                }
            }
            if let capture {
                let image = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
                content.cacheDisplay(in: content.bounds, to: image)
                try attach(image, name: capture)
            }
        }
        func control(in window: NSWindow, offset: CGFloat) -> CGPoint {
            let size = window.contentLayoutRect.size
            let inset = max(16, (size.width - 700) / 2)
            return CGPoint(x: offset > 0 ? inset + offset : size.width - inset + offset, y: size.height / 2 + 8)
        }
        func openQueue(in window: NSWindow, name: String, currentY: Int = 198) async throws -> NSWindow {
            let existing = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
            try click(window, at: control(in: window, offset: -100))
            func popover() -> NSWindow? {
                NSApp.windows.first {
                    $0.isVisible && !existing.contains(ObjectIdentifier($0)) &&
                    ($0.contentView?.bounds.width ?? 0) >= 390 && ($0.contentView?.bounds.height ?? 0) >= 220
                }
            }
            try await waitFor("Queue button did not open its popover") { popover() != nil }
            let panel = try XCTUnwrap(popover())
            let content = try XCTUnwrap(panel.contentView)
            try await waitFor("Queue has no interactive content") {
                panel.alphaValue == 1 && firstView(NSScrollView.self, in: content)?.documentView != nil
            }
            try await waitForQueueFocus(panel, near: currentY, capture: name)
            return panel
        }
        let art = source.baseURL.appending(path: "cover")
        session.playTracks([
            .init(id: "1", title: "Midnight Sky (Live at the Observatory, Extended Edition)",
                  albumTitle: "The Long Way Home", artistName: "June Vale & The Night Orchestra", artworkURL: art),
            .init(id: "2", title: "Northern Lights", albumTitle: "Western Coast", artistName: "Echo Grove", artworkURL: art)
        ], startingAt: 0)
        for (step, index) in [0, 1, 0, 1, 0, 1, 0, 0, 1, 1].enumerated() {
            try await waitFor("No music player at step \(step), expected index \(index)") {
                session.player?.isMusic == true && session.queueIndex == index
            }
            let player = try XCTUnwrap(session.player)
            XCTAssertEqual(player.engine.volume, 0)
            let scheme: ColorScheme = index == 0 ? .light : .dark
            let window = step == 3 ? previewWindow : bitmapWindow
            let width = index == 0 ? 760 : 1240
            window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
            window.setContentSize(.init(width: CGFloat(width), height: 114))
            let host = NSHostingView(rootView: MacMiniPlayer(player: player).environment(session)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LinearGradient(colors: [.indigo, .black, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                .environment(\.locale, Locale(identifier: "en"))
                .environment(\.colorScheme, scheme).environment(\._accessibilityReduceTransparency, step != 3))
            host.sizingOptions = []
            window.contentView = host
            window.orderFront(nil)
            defer { window.orderOut(nil); window.contentView = nil }
            try await waitFor("Audio did not start") { player.state == .playing && player.engine.currentTime > 0.1 }
            XCTAssertEqual(session.queueIndex, index)
            let native = try XCTUnwrap(player.engine.nativeAudioOnlyPlayer)
            try await waitFor("AirPlay was not bound to the playing song") {
                firstView(AVRoutePickerView.self, in: host)?.player === native
            }
            let picker = try XCTUnwrap(firstView(AVRoutePickerView.self, in: host))
            XCTAssertEqual(picker.convert(picker.bounds, to: nil).midX, control(in: window, offset: -63).x, accuracy: 1)
            XCTAssertTrue(native.allowsExternalPlayback)
            XCTAssertFalse(picker.isRoutePickerButtonBordered)
            if step == 1 {
                let presentation = RoutePresentation()
                picker.delegate = presentation
                defer { picker.delegate = nil }
                try click(window, at: control(in: window, offset: -63))
                try await waitFor("Clicking AirPlay didn't open the native picker") { presentation.opened }
                window.orderOut(nil)
                window.orderFront(nil)
            }
            let slider = try XCTUnwrap(timeline(in: host))
            XCTAssertEqual(slider.maxValue, 20, accuracy: 0.5)
            if step < 2 {
                player.seek(9)
                try await waitFor("Mini-player didn't seek") { player.pendingPosition == nil && abs(slider.doubleValue - 9) < 0.5 }
                try await waitFor("Missing player artwork") {
                    session.library?.artwork.cachedBitmap(art, maxPixels: 112, blurred: false) != nil
                }
                XCTAssertEqual(slider.bounds.height, 32, accuracy: 1)
                XCTAssertEqual(slider.accessibilityIdentifier(), "playback-position")
                XCTAssertGreaterThan(slider.bounds.width, 360)
                XCTAssertLessThan(slider.bounds.width, 400)
                let track = slider.convert(slider.bounds, to: nil)
                for offset: CGFloat in [-15, 15] {
                    let target = try XCTUnwrap(host.superview).convert(CGPoint(x: track.midX, y: track.midY + offset), from: nil)
                    XCTAssertTrue(host.hitTest(target) === slider)
                }
            }
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if step < 2 {
                try attach(renderedShelf(host), name: "Mini-\(scheme == .light ? "light" : "dark")-\(width)")
            }
            switch step {
            case 0:
                try await checkMusicScrubber(slider, player: player, host: host, glass: false)
                await player.seek(8)?.value
                try click(window, at: control(in: window, offset: 58))
                try await waitFor("Previous did not restart the first song in place") {
                    player.pendingPosition == nil && player.engine.currentTime < 1
                }
                XCTAssertTrue(session.player === player)
                let before = slider.doubleValue
                XCTAssertTrue(slider.accessibilityPerformIncrement())
                try await waitFor("Accessible scrub didn't land") {
                    player.pendingPosition == nil && player.state == .playing && abs(player.engine.currentTime - before - 1) < 0.5
                }
                try click(window, at: control(in: window, offset: 90))
                try await waitFor("Mini-player didn't pause") { player.state == .paused }
                window.setContentSize(.init(width: 459, height: 114))
                try await waitFor("Timeline lost its target beside the widest sidebar") {
                    host.layoutSubtreeIfNeeded()
                    return slider.bounds.width >= 180 && slider.bounds.width < 230
                }
                try attach(renderedShelf(host), name: "Mini-narrow-459")
                XCTAssertTrue(firstView(AVRoutePickerView.self, in: host)?.player === native)
                XCTAssertEqual(player.state, .paused)
                try await choose("Repeat all", in: "Repeat", inspect: { choices in
                    XCTAssertNotNil(choices.item(withTitle: "Repeat one"))
                    XCTAssertNotNil(choices.item(withTitle: "Repeat off"))
                    guard let menu = choices.supermenu else { return XCTFail("Missing options menu") }
                    XCTAssertNotNil(menu.item(withTitle: "Shuffle"))
                    XCTAssertNotNil(menu.item(withTitle: "Close player"))
                    XCTAssertTrue(menu.item(withTitle: "Clear Up Next")?.isEnabled == true)
                    XCTAssertFalse(menu.items.contains { $0.title.hasPrefix("Jump back") || $0.title.hasPrefix("Jump forward") })
                }) {
                    try queueClick(window, at: control(in: window, offset: -126))
                }
                try await waitFor("Compact player didn't enable repeat") { session.repeatMode == .all }
                try click(window, at: control(in: window, offset: 58))
                try await waitFor("Compact player didn't resume") { player.state == .playing }
                window.setContentSize(.init(width: 760, height: 114))
                try await waitFor("Timeline did not expand") {
                    host.layoutSubtreeIfNeeded()
                    return slider.bounds.width > 250
                }
                XCTAssertEqual(session.repeatMode, .all)
                try click(window, at: control(in: window, offset: 122))
            case 1:
                let occurrence = session.queueOccurrences[index]
                try click(window, at: control(in: window, offset: 26))
                try await waitFor("Shuffle didn't keep the playing occurrence") {
                    session.queueShuffled && session.queueOccurrences[session.queueIndex] == occurrence
                }
                try click(window, at: control(in: window, offset: 26))
                try await waitFor("Shuffle didn't restore the queue") { !session.queueShuffled && session.queueIndex == index }
                XCTAssertTrue(session.player === player)
                try click(window, at: control(in: window, offset: 122))
            case 2:
                try click(window, at: control(in: window, offset: 58))
                XCTAssertTrue(session.player === player, "Previous on the first song must not wrap to the last song")
                XCTAssertEqual(session.queueIndex, 0)
                try click(window, at: control(in: window, offset: 122))
            case 3:
                if window.occlusionState.contains(.visible) {
                    await player.seek(6)?.value
                    try attach(await compositedFixture(window), name: "Mini-glass")
                    try await checkMusicScrubber(slider, player: player, host: host, glass: true)
                }
                try click(window, at: control(in: window, offset: -26))
                try await waitFor("Volume didn't open") { player.panel == .volume }
                XCTAssertEqual(player.engine.volume, 0)
                player.dismissPanel()
                try await waitFor("Volume didn't close") { player.panel == nil }
                let panel = try await openQueue(in: window, name: "Queue-History-1240")
                try click(panel, at: .init(x: 135, y: panel.contentLayoutRect.height - 122))
                try await waitFor("History didn't select the prior track") { session.player !== player }
            case 4, 5:
                let generation = session.musicSkip.generation
                player.seek(19)
                try await waitFor("The track did not advance at EOF") { session.player !== player }
                XCTAssertEqual(player.state, .ended)
                XCTAssertEqual(session.queueIndex, index == 0 ? 1 : 0)
                XCTAssertEqual(session.musicSkip.generation, generation + 1)
            case 6:
                try click(window, at: control(in: window, offset: 154))
                try await waitFor("Repeat button did not select one") { session.repeatMode == .one }
                let occurrence = session.queueOccurrences[index]
                let generation = session.musicSkip.generation
                player.seek(19)
                try await waitFor("Repeat One did not replay the current occurrence") { session.player !== player }
                XCTAssertEqual(player.state, .ended)
                XCTAssertEqual(session.queueOccurrences[session.queueIndex], occurrence)
                XCTAssertEqual(session.musicSkip.generation, generation + 1)
            case 7:
                XCTAssertEqual(session.repeatMode, .one)
                try click(window, at: control(in: window, offset: 122))
            case 8:
                try click(window, at: control(in: window, offset: 154))
                try await waitFor("Repeat button did not disable") { session.repeatMode == .off }
                let tracks = session.queue
                try await choose("Close player") {
                    try queueClick(window, at: control(in: window, offset: -179))
                }
                try await waitFor("Close left the music queue active") { session.player == nil && session.queue.isEmpty }
                session.playTracks(tracks, startingAt: 1)
            default:
                let generation = session.musicSkip.generation
                try click(window, at: control(in: window, offset: 122))
                XCTAssertTrue(session.player === player)
                player.seek(19)
                try await waitFor("The final track repeated with Repeat off") { session.musicFinished }
                XCTAssertEqual(player.state, .ended)
                XCTAssertTrue(session.player === player)
                XCTAssertEqual(session.queueIndex, 1)
                XCTAssertEqual(session.queue.count, 2)
                XCTAssertEqual(session.musicSkip.generation, generation)
                session.closePlayer()
                XCTAssertNil(session.player)
                XCTAssertTrue(session.queue.isEmpty)
            }
        }
        let paths = await server.requests.map { String($0.target.prefix { $0 != "?" }) }
        XCTAssertTrue(paths.contains("/Audio/1/universal") && paths.contains("/Audio/2/universal"))

        let owner = try XCTUnwrap(session.library)
        let section = MediaLibrary(id: "records", title: "Records", kind: .folder, isMusic: true)
        owner.libraries = [section]
        let scope = MacMusicScope(owner: owner, provider: try XCTUnwrap(owner.provider as? any MusicProvider), section: section)
        let current = MusicTrack(id: "1", title: "Midnight sky", sourceAccountID: owner.account.id)
        let later = MusicTrack(id: "2", title: "Northern lights", sourceAccountID: owner.account.id)
        scope.play([current, later], startingAt: 0, in: session)
        try await waitFor("No active queue") { session.player?.isMusic == true && !session.busy }
        let playing = try XCTUnwrap(session.player)
        XCTAssertEqual(playing.engine.volume, 0)
        let mini = NSHostingView(rootView: MacMiniPlayer(player: playing).environment(session))
        mini.sizingOptions = []
        previewWindow.contentView = mini
        previewWindow.orderFront(nil)
        defer { previewWindow.orderOut(nil); previewWindow.contentView = nil }
        try await waitFor("Queue seed did not start") {
            playing.state == .playing && playing.engine.currentTime > 0.1 && playing.engine.duration > 7
        }
        let seek = try XCTUnwrap(playing.seek(7))
        await seek.value
        try await waitFor("Seek didn't settle") { playing.state == .playing && abs(playing.engine.currentTime - 7) < 0.5 }
        playing.toggle()
        try await waitFor("Queue seed did not pause") { playing.state == .paused }
        let pausedTime = playing.engine.currentTime
        var repeated = later
        repeated.playlistEntryID = "second-occurrence"
        session.enqueue([current, repeated], at: .last, from: scope, for: playing)
        session.enqueue([repeated], at: .next, from: scope, for: playing)
        XCTAssertEqual(session.queue, [current, repeated, later, current, repeated])
        XCTAssertEqual(session.queueIndex, 0)
        XCTAssertTrue(session.player === playing)
        XCTAssertEqual(playing.state, .paused)
        XCTAssertEqual(playing.engine.currentTime, pausedTime, accuracy: 0.05)
        session.enqueue([later.taggingSource("other")], at: .next, from: scope, for: playing)
        XCTAssertEqual(session.queue.count, 5)
        XCTAssertNotNil(session.failure)
        session.failure = nil
        session.advance(.next)
        try await waitFor("Play Next didn't select the inserted occurrence") {
            session.player?.isMusic == true && session.queueIndex == 1 && !session.busy
        }
        XCTAssertEqual(session.queue[session.queueIndex], repeated)
        XCTAssertEqual(session.player?.engine.volume, 0)
        session.enqueue([current], at: .last, from: scope, for: playing)
        XCTAssertEqual(session.queue.count, 5, "A menu from a retired player changed the new queue")
        let active = try XCTUnwrap(session.player)
        previewWindow.appearance = NSAppearance(named: .aqua)
        previewWindow.setContentSize(.init(width: 760, height: 114))
        let compact = NSHostingView(rootView: MacMiniPlayer(player: active).environment(session).environment(\.colorScheme, .light))
        compact.sizingOptions = []
        previewWindow.contentView = compact
        try await waitFor("Second occurrence did not start") { active.state == .playing && active.engine.currentTime > 0.1 }
        active.toggle()
        try await waitFor("Second occurrence did not pause") { active.state == .paused }
        let time = active.engine.currentTime
        var panel = try await openQueue(in: previewWindow, name: "Queue-Editable-760")
        func press(_ key: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            NSApp.sendEvent(event)
        }
        let bounds = try XCTUnwrap(panel.contentView).bounds
        let content = try XCTUnwrap(panel.contentView)
        let image = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: bounds))
        content.cacheDisplay(in: bounds, to: image)
        let scale = CGFloat(image.pixelsWide) / bounds.width
        for y in [88, 240] {
            let pixels = (Int(310 * scale)..<Int(380 * scale)).compactMap {
                image.colorAt(x: $0, y: Int(CGFloat(y) * scale))?.usingColorSpace(.sRGB)?.brightnessComponent
            }
            XCTAssertGreaterThan(try XCTUnwrap(pixels.max()) - XCTUnwrap(pixels.min()), 0.35, "Invisible clear action")
        }
        try click(panel, at: .init(x: bounds.width - 42, y: bounds.height - 274))
        try await waitFor("Move Down didn't move the first upcoming song") {
            session.queue == [current, repeated, current, later, repeated]
        }
        try await waitForQueueFocus(panel, near: 322)
        try press("\u{f700}", code: 126, modifiers: [.function, .numericPad, .option])
        try await waitFor("Option-Up did not follow the moved song") {
            session.queue == [current, repeated, later, current, repeated]
        }
        let originalIDs = session.queueOccurrences
        let currentID = originalIDs[1]
        try click(panel, at: .init(x: bounds.width - 110, y: bounds.height - 36))
        try await waitFor("Shuffle did not activate") { session.queueShuffled }
        XCTAssertEqual(session.queueOccurrences.first, currentID)
        try await waitForQueueFocus(panel, near: 115)
        session.enqueue([later], at: .next, from: scope, for: active)
        let insertedID = session.queueOccurrences[1]
        session.editQueue(.move(insertedID, by: 1), for: active)
        XCTAssertEqual(session.queueOccurrences[2], insertedID)
        try click(panel, at: .init(x: bounds.width - 110, y: bounds.height - 36))
        try await waitFor("Shuffle did not restore the queue") { !session.queueShuffled }
        var restored = originalIDs
        restored.insert(insertedID, at: 2)
        XCTAssertEqual(session.queueOccurrences, restored)
        XCTAssertTrue(session.player === active)
        XCTAssertEqual(session.queueIndex, 1)
        XCTAssertEqual(active.state, .paused)
        XCTAssertEqual(active.engine.currentTime, time, accuracy: 0.05)
        try await waitForQueueFocus(panel, near: 198, capture: "Queue-Restored-760")
        try click(panel, at: .init(x: bounds.width - 75, y: bounds.height - 88))
        try await waitFor("Clear History did not keep Up Next") { session.queueOccurrences == Array(restored.dropFirst()) }
        XCTAssertEqual(session.queueIndex, 0)
        try await waitForQueueFocus(panel, near: 115, capture: "Queue-UpNext-760")
        try click(panel, at: .init(x: bounds.width - 75, y: panel.contentLayoutRect.height - 160))
        try await waitFor("Clear Up Next did not keep the current occurrence") { session.queueOccurrences == [currentID] }
        XCTAssertEqual(active.engine.volume, 0)
        XCTAssertEqual(active.state, .paused)
        XCTAssertEqual(active.engine.currentTime, time, accuracy: 0.05)
        try press("\u{1b}", code: 53)
        try await waitFor("Escape left Queue open") { !panel.isVisible }
        session.enqueue([repeated, current, later], at: .last, from: scope, for: active)
        session.editQueue(.shuffle, for: active)
        let selectedID = session.queueOccurrences[1]
        panel = try await openQueue(in: previewWindow, name: "Queue-Shuffled-760", currentY: 115)
        try press("\u{f701}", code: 125, modifiers: [.function, .numericPad])
        try await waitForQueueFocus(panel, near: 196)
        try press("\r", code: 36)
        try await waitFor("Return did not play the highlighted occurrence") {
            session.player != nil && session.player !== active && session.queueIndex == 1 && !session.busy
        }
        let selectedPlayer = try XCTUnwrap(session.player)
        XCTAssertEqual(selectedPlayer.engine.volume, 0)
        XCTAssertTrue(session.queueShuffled)
        XCTAssertEqual(session.queueOccurrences[session.queueIndex], selectedID)
        session.editQueue(.clearUpNext, for: active)
        XCTAssertEqual(session.queue.count, 4)
        session.editQueue(.clearHistory, for: selectedPlayer)
        session.editQueue(.shuffle, for: selectedPlayer)
        XCTAssertEqual(session.queueOccurrences[session.queueIndex], selectedID)
        XCTAssertFalse(session.queueOccurrences.contains(currentID))
        XCTAssertEqual(session.queue.count, 3)
        let beforeHiding = session.queueOccurrences
        owner.home.setEnabled(false, for: "\(owner.account.id):records")
        session.editQueue(.clearUpNext, for: selectedPlayer)
        session.editQueue(.shuffle, for: selectedPlayer)
        XCTAssertEqual(session.queueOccurrences, beforeHiding)
        XCTAssertFalse(session.queueShuffled)
        session.retireUnavailableMusic()
        XCTAssertNil(session.player)
        XCTAssertTrue(session.queue.isEmpty)

        owner.home.setEnabled(true, for: "\(owner.account.id):records")
        let album = [current, repeated, later, current, repeated]
        scope.play(album, startingAt: 0, shuffled: true, in: session)
        try await waitFor("Shuffled album did not open") { session.player?.isMusic == true && !session.busy }
        XCTAssertTrue(session.queueShuffled)
        let shuffledPlayer = try XCTUnwrap(session.player)
        let finalID = try XCTUnwrap(session.queueOccurrences.last)
        let finalSong = try XCTUnwrap(session.queue.last)
        session.editQueue(.play(finalID), for: shuffledPlayer)
        try await waitFor("Shuffled selection did not open") { session.player != nil && session.queueIndex == 4 && !session.busy }
        let last = try XCTUnwrap(session.player)
        XCTAssertEqual(last.engine.volume, 0)
        session.repeatMode = .all
        let wide = NSHostingView(rootView: MacMiniPlayer(player: last).environment(session).environment(\.colorScheme, .dark))
        wide.sizingOptions = []
        previewWindow.appearance = NSAppearance(named: .darkAqua)
        previewWindow.setContentSize(.init(width: 1240, height: 114))
        previewWindow.contentView = wide
        try await waitFor("Shuffled song didn't start") { last.state == .playing && last.engine.currentTime > 0.1 }
        last.seek(19)
        try await waitFor("Repeat didn't wrap the shuffled queue") {
            session.player != nil && session.player !== last && !session.busy && session.queueIndex == 0
        }
        XCTAssertTrue(session.queueShuffled)
        XCTAssertNotEqual(session.queueOccurrences.first, finalID)
        XCTAssertNotEqual(session.queue.first?.id, finalSong.id)
        let wrapped = try XCTUnwrap(session.player)
        XCTAssertEqual(wrapped.engine.volume, 0)
        let wrappedID = try XCTUnwrap(session.queueOccurrences.first)
        session.editQueue(.shuffle, for: wrapped)
        XCTAssertEqual(session.queue, album)
        XCTAssertEqual(session.queueIndex, wrappedID)
        XCTAssertTrue(session.player === wrapped)
    }

    func testMusicDockAppearanceMenuUpdatesTheExpandedPlayer() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let wave = try silentWave()
        let cover = try XCTUnwrap(ImageRenderer(content: Color(red: 1, green: 0, blue: 0).frame(width: 128, height: 128))
            .nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            switch request.target.prefix(while: { $0 != "?" }) {
            case "/art": return .init(headers: ["Content-Type": "image/tiff"], body: cover)
            case "/Users/u/Items/1": return .json(#"{"Id":"1","Name":"Sunset","Type":"Audio","Container":"wav"}"#)
            case let path where path.hasPrefix("/Audio/"):
                return MacPlaybackTests.mediaResponse(request, media: wave, type: "audio/wav", etag: "\"silent\"")
            default: return .init(status: 204)
            }
        }
        addTeardownBlock { await server.stop() }
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore())
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let source = MediaServer(id: "music", name: "Music", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(.init(server: source, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        defer { session.cancelPreparation(); session.closePlayer(); session.library?.deactivate() }
        let model = try XCTUnwrap(session.musicPlayer)
        let dock = MacMusicDockGeometry()
        let host = NSHostingView(rootView: ZStack(alignment: .bottom) {
            MacMusicDock().frame(width: 459)
            MacMusicPresentation(dock: dock)
        }.frame(width: 940, height: 640)
            .environment(session).environment(\.musicDockGeometry, dock)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\._accessibilityReduceMotion, true)
            .environment(\._accessibilityReduceTransparency, true))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 940, height: 640))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let artworkURL = source.baseURL.appending(path: "art")
        session.playTracks([.init(id: "1", title: "Sunset", artworkURL: artworkURL)], startingAt: 0)
        try await waitFor("Music dock did not appear") {
            session.player?.state == .playing && !dock.cover.isEmpty && !dock.bar.isEmpty
        }
        let player = try XCTUnwrap(session.player)
        player.toggle()
        try await waitFor("Pause did not settle") { player.state == .paused }
        let options = host.convert(CGPoint(x: dock.bar.maxX - 126, y: dock.bar.midY), to: nil)
        try await selectMenuItem("Light", replacing: "Match App Theme", in: window, at: options,
                                 choices: ["Match App Theme", "Artwork", "Black", "Dark", "Light"], submenu: "Appearance")
        XCTAssertEqual(model.appearance, .light)
        try click(window, at: host.convert(CGPoint(x: dock.cover.midX, y: dock.cover.midY - 4), to: nil))
        try await waitFor("Player did not expand") { dock.presented == .artwork && dock.progress == 1 }
        func background() throws -> NSColor {
            let bitmap = try renderedShelf(host)
            return try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 16, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        }
        XCTAssertGreaterThan(try background().brightnessComponent, 0.85)
        let volume = try XCTUnwrap(firstView(NSSlider.self, in: host) { $0.accessibilityIdentifier() == "playback-volume" })
        let track = volume.convert(volume.bounds, to: nil)
        let speaker = CGPoint(x: track.maxX + 15, y: track.midY)
        try click(window, at: speaker)
        XCTAssertEqual(player.volume, 0)
        try dragSlider(volume, from: speaker, to: .init(x: track.midX, y: track.midY))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(volume.convert(volume.bounds, to: nil), track)
        XCTAssertEqual(player.volume, 0.5, accuracy: 0.02)
        player.volume = 0
        model.appearance = .pureBlack
        try await waitFor("Black did not apply to the open player") { try background().brightnessComponent < 0.01 }
        model.appearance = .artwork
        try await waitFor("The expanded cover was not decoded") {
            session.library?.artwork.cachedBitmap(artworkURL, maxPixels: 560, blurred: false) != nil
        }
        try await waitFor("The backdrop did not pick up the red cover") {
            let color = try background()
            return color.redComponent > 0.3 && color.redComponent > 2 * max(color.greenComponent, color.blueComponent)
        }
        XCTAssertTrue(session.player === player)
        XCTAssertEqual(player.engine.volume, 0)
    }

    func testMutedNowPlayingSharesQueueAndSeeksFromLyrics() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: MusicLyricsPreference.storageKey)
        let wave = try silentWave()
        let art = try XCTUnwrap(ImageRenderer(content:
            LinearGradient(colors: [.indigo, .purple, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(width: 600, height: 600)
                .overlay { Image(systemName: "sun.horizon.fill").resizable().scaledToFit().frame(width: 280).foregroundStyle(.white) }
        ).nsImage?.tiffRepresentation)
        let secondArt = try XCTUnwrap(ImageRenderer(content:
            LinearGradient(colors: [.indigo, .purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(width: 600, height: 600)
                .overlay { Image(systemName: "moon.stars.fill").resizable().scaledToFit().frame(width: 260).foregroundStyle(.white) }
        ).nsImage?.tiffRepresentation)
        let metadata = AsyncStream<Void>.makeStream()
        let artwork = AsyncStream<Void>.makeStream()
        defer { metadata.continuation.finish(); artwork.continuation.finish() }
        let replacement = try XCTUnwrap(ImageRenderer(content: Color.green.frame(width: 128, height: 128))
            .nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path == "/art" { return .init(headers: ["Content-Type": "image/tiff"], body: art) }
            if path == "/Items/2/Images/Primary" { return .init(headers: ["Content-Type": "image/tiff"], body: secondArt) }
            if path == "/replacement" {
                for await _ in artwork.stream { break }
                return .init(headers: ["Content-Type": "image/tiff"], body: replacement)
            }
            if path == "/Users/u/Items/3" {
                for await _ in metadata.stream { break }
                return .json(#"{"Id":"3","Type":"Audio","Name":"Blue Harbor","Container":"wav"}"#)
            }
            if path == "/Audio/1/Lyrics" {
                return .json("""
                {"Lyrics":[
                    {"Text":"One more turn around the sun","Start":0},
                    {"Text":"Over the hill","Start":80000000},
                    {"Text":"Through the orchard","Start":120000000},
                    {"Text":"Toward the bay","Start":140000000},
                    {"Text":"Past the last little house on the shore","Start":160000000},
                    {"Text":"We follow the light","Start":180000000},
                    {"Text":"All the way home","Start":190000000}
                ]}
                """)
            }
            if path == "/Audio/2/Lyrics" {
                return .json(#"{"Lyrics":[{"Text":"On a quiet street"},{"Text":"The morning waits"}]}"#)
            }
            if path.hasPrefix("/Audio/") {
                return MacPlaybackTests.mediaResponse(request, media: wave, type: "audio/wav", etag: "\"silent\"")
            }
            if path.hasPrefix("/Users/u/Items/") {
                return .json(#"{"Id":"\#(path.split(separator: "/").last ?? "")","Name":"Song","Type":"Audio","Container":"wav"}"#)
            }
            if path.hasSuffix("/Views") {
                return .json(#"{"Items":[{"Id":"records","Name":"Records","CollectionType":"music"}]}"#)
            }
            if path.hasPrefix("/Sessions/") { return .init(status: 204) }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore(),
                                 publishesSystemPlayback: true)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let source = MediaServer(id: "music", name: "Records", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: source, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let root = try XCTUnwrap(session.library)
        let viewer = try XCTUnwrap(session.viewer)
        viewer.musicPlayer.appearance = .artwork
        viewer.hero.settings.isEnabled = false
        try session.moveSetup(viewer, to: .theme)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        session.choosingServer = false
        root.home.setGlobalRowEnabled(false, for: .continueWatching)
        PlozzMacApp.hostedWindow.session = session
        defer { session.cancelPreparation(); session.closePlayer(); PlozzMacApp.hostedWindow.session = nil; root.deactivate() }
        func browsingControlsVisible() -> Bool {
            session.playbackWindow?.standardWindowButton(.closeButton)?.isHidden == true
        }
        try await waitFor("Missing browser window", until: browsingControlsVisible)
        let window = try XCTUnwrap(session.playbackWindow)
        let host = try XCTUnwrap(window.contentView)
        let originalFrame = window.frame
        defer {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.setFrame(originalFrame, display: false)
        }
        window.setContentSize(.init(width: 1100, height: 740))
        window.alphaValue = 1
        window.ignoresMouseEvents = false
        window.makeKeyAndOrderFront(nil)
        func key(_ characters: String, code: UInt16) throws {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
            }
        }
        let url = source.baseURL.appending(path: "art")
        let covers: [URL?] = [url, nil, source.baseURL.appending(path: "replacement"), url]
        let tracks = ["Northern Lights", "Moonrise Drive", "Blue Harbor", "Coastline"].enumerated().map { index, title in
            MusicTrack(id: String(index + 1), title: title, albumTitle: "Western Coast", artistName: "Echo Grove",
                       duration: 20, artworkURL: covers[index], sourceAccountID: root.account.id)
        }
        session.playTracks(tracks, startingAt: 0)
        try await waitFor("Music didn't start") { (session.player?.engine.currentTime ?? 0) > 0.2 }
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)
        let center = MPNowPlayingInfoCenter.default()
        let commands = MPRemoteCommandCenter.shared()
        try await waitFor("Missing macOS music card or artwork") {
            center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == tracks[0].title &&
                center.nowPlayingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork && center.playbackState == .playing
        }
        XCTAssertEqual(center.nowPlayingInfo?[MPMediaItemPropertyArtist] as? String, "Echo Grove")
        XCTAssertEqual(center.nowPlayingInfo?[MPMediaItemPropertyAlbumTitle] as? String, "Western Coast")
        XCTAssertTrue(commands.nextTrackCommand.isEnabled)
        XCTAssertFalse(commands.previousTrackCommand.isEnabled)
        XCTAssertTrue(commands.changePlaybackPositionCommand.isEnabled)
        XCTAssertEqual(center.nowPlayingInfo?[MPNowPlayingInfoPropertyMediaType] as? UInt, MPNowPlayingInfoMediaType.audio.rawValue)
        let systemCommand = try XCTUnwrap(player.engine.nowPlayingCommandInterceptor)
        session.repeatMode = .all
        XCTAssertTrue(commands.previousTrackCommand.isEnabled)
        session.repeatMode = .off
        XCTAssertFalse(commands.previousTrackCommand.isEnabled)
        let generation = session.musicSkip.generation
        session.advance(.previous)
        XCTAssertEqual(session.musicSkip.generation, generation)
        await player.seek(6)?.value
        try await waitFor("System Previous didn't enable for restart") { commands.previousTrackCommand.isEnabled }
        session.advance(.previous)
        let restartDirection = session.musicSkip.direction
        XCTAssertEqual(session.musicSkip.generation, generation + 1)
        try await waitFor("System Previous didn't reset after restarting") {
            !commands.previousTrackCommand.isEnabled && player.pendingPosition == nil && player.engine.currentTime < 1
        }
        XCTAssertTrue(session.player === player)
        let mini = try XCTUnwrap(timeline(in: host))
        let firstPicker = try XCTUnwrap(firstView(AVRoutePickerView.self, in: host))
        let firstNative = try XCTUnwrap(player.engine.nativeAudioOnlyPlayer)
        XCTAssertTrue(firstPicker.player === firstNative)
        let bar = mini.convert(mini.bounds, to: nil)
        let surface = try XCTUnwrap(host.layer)
        func coverFrame(in layer: CALayer) -> CGRect? {
            guard !layer.isHidden, layer.opacity > 0 else { return nil }
            if layer.contents != nil, layer.bounds.width == layer.bounds.height, layer.bounds.width >= 180 {
                return layer.convert(layer.bounds, to: surface)
            }
            for child in layer.sublayers ?? [] {
                if let frame = coverFrame(in: child) { return frame }
            }
            return nil
        }
        func checkTravel(_ name: String) async throws {
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            try await waitFor("Missing moving cover between the dock and the full player: \(name)") {
                guard let frame = coverFrame(in: surface) else { return false }
                return frame.minY > host.bounds.height * 0.28 && frame.maxY > host.bounds.height * 0.68
                    && frame.height > 45 && frame.maxX > host.bounds.width * 0.35 && frame.minX < host.bounds.midX
            }
        }
        try click(window, at: CGPoint(x: bar.minX + 16, y: bar.minY + 20))
        try await checkTravel("NowPlaying-Opening")
        try await waitFor("Artwork didn't open Now Playing") { session.musicPanel == .artwork }
        try await waitFor("Expanded artwork didn't resolve") { root.artwork.cachedBitmap(url, maxPixels: 560, blurred: false) != nil }
        XCTAssertTrue(session.player === player)
        let requests = await server.requests
        XCTAssertFalse(requests.contains { $0.target.contains("/Lyrics") })
        func artworkBounds(_ bitmap: NSBitmapImageRep, centered: Bool) -> CGRect {
            let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
            let row = Int(350 * scale)
            let edges = (0..<(centered ? bitmap.pixelsWide : bitmap.pixelsWide / 2)).filter { x in
                guard let color = bitmap.colorAt(x: x, y: row)?.usingColorSpace(.sRGB) else { return false }
                return color.brightnessComponent > 0.75 && color.saturationComponent > 0.3
            }
            guard let first = edges.first, let last = edges.last else { return .zero }
            return CGRect(x: CGFloat(first) / scale, y: 350, width: CGFloat(last - first + 1) / scale, height: 1)
        }
        func captureArtwork(_ name: String, centered: Bool = false, scale: CGFloat = 1) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            let center: CGFloat = centered ? 550 : 269.5
            while true {
                let image = try await compositedFixture(window)
                let bounds = artworkBounds(image, centered: centered)
                let settled = abs(bounds.midX - center) < 2 && abs(bounds.width - 407 * scale) < 2
                if settled || ContinuousClock.now >= deadline {
                    try attach(image, name: name)
                    XCTAssertEqual(bounds.midX, center, accuracy: 2, name)
                    XCTAssertEqual(bounds.width, 407 * scale, accuracy: 2, name)
                    return
                }
            }
        }
        try await captureArtwork("NowPlaying-Centered", centered: true)
        try click(window, at: CGPoint(x: host.bounds.width - 30, y: 28))
        try await waitFor("Queue didn't open") { session.musicPanel == .queue }
        try await captureArtwork("NowPlaying-Queue")
        try key(" ", code: 49)
        try await waitFor("Space didn't pause") { player.state == .paused }
        try await waitFor("macOS didn't report paused") { center.playbackState == .paused }
        try await captureArtwork("NowPlaying-Paused", scale: 0.73)
        try key(" ", code: 49)
        try await waitFor("Space didn't resume") { player.state == .playing }
        try await captureArtwork("NowPlaying-Resumed")
        try click(window, at: CGPoint(x: host.bounds.width - 30, y: 28))
        try await waitFor("Clicking Queue again didn't center the artwork") { session.musicPanel == .artwork }
        try click(window, at: CGPoint(x: host.bounds.width - 68, y: 28))
        try await waitFor("Lyrics didn't open") { session.musicPanel == .lyrics }
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await server.requests.contains { $0.target.hasPrefix("/Audio/1/Lyrics") }) {
            guard ContinuousClock.now < deadline else { return XCTFail("Lyrics not requested for the playing song") }
            await Task.yield()
        }
        let time = player.engine.currentTime
        try await waitFor("Music didn't continue during the transition") { player.engine.currentTime > time + 0.2 }
        func captureLyrics(_ name: String, activeY: CGFloat) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while true {
                let image = try await compositedFixture(window)
                let scale = window.backingScaleFactor
                func brightness(_ y: CGFloat) -> CGFloat {
                    var peak: CGFloat = 0
                    for row in Int((y - 12) * scale)..<Int((y + 12) * scale) {
                        for x in stride(from: Int(550 * scale), to: Int(700 * scale), by: 4) {
                            guard let color = image.colorAt(x: x, y: row)?.usingColorSpace(.sRGB) else { continue }
                            peak = max(peak, color.greenComponent)
                        }
                    }
                    return peak
                }
                let current = brightness(activeY)
                let next = brightness(activeY + 62)
                if (current > 0.91 && next > 0.52 && next < 0.84) || ContinuousClock.now >= deadline {
                    try attach(image, name: name)
                    XCTAssertGreaterThan(current, 0.91)
                    XCTAssertGreaterThan(next, 0.52)
                    XCTAssertLessThan(next, 0.84)
                    return
                }
            }
        }
        try await captureLyrics("NowPlaying-Lyrics", activeY: 306)
        func textOpacity(at point: CGPoint, in layer: CALayer) -> Float? {
            guard !layer.isHidden, layer.opacity > 0 else { return nil }
            for child in (layer.sublayers ?? []).reversed() {
                if let alpha = textOpacity(at: point, in: child) { return layer.opacity * alpha }
            }
            let size = layer.bounds.size
            guard size.height > 12, size.height < 48, size.width > 2 * size.height,
                  layer.convert(layer.bounds, to: surface).contains(point) else { return nil }
            return layer.opacity
        }
        func swapPanel(to panel: MacSession.MusicPanel) async throws {
            try click(window, at: CGPoint(x: host.bounds.width - (panel == .queue ? 30 : 68), y: 28))
            try await waitFor("Panel did not switch") { session.musicPanel == panel }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                try await waitFor("Switched to \(panel) without a dissolve") {
                    guard let queue = textOpacity(at: .init(x: 580, y: 80), in: surface),
                          let lyrics = textOpacity(at: .init(x: 840, y: 306), in: surface) else { return false }
                    return queue > 0 && queue < 1 && lyrics > 0 && lyrics < 1
                }
                let cover = try XCTUnwrap(coverFrame(in: surface))
                XCTAssertEqual(cover.midX, 269.5, accuracy: 2)
                XCTAssertEqual(cover.width, 407, accuracy: 2)
            }
            let deadline = ContinuousClock.now + .seconds(2)
            var last = (queue: CGFloat.zero, lyrics: CGFloat.zero)
            while ContinuousClock.now < deadline {
                let frame = try await compositedFixture(window)
                let scale = window.backingScaleFactor
                func peak(_ columns: Range<Int>, _ rows: Range<Int>) -> CGFloat {
                    var result: CGFloat = 0
                    for x in stride(from: columns.lowerBound, to: columns.upperBound, by: 2) {
                        for y in rows {
                            let color = frame.colorAt(x: Int(CGFloat(x) * scale), y: Int(CGFloat(y) * scale))
                            result = max(result, color?.usingColorSpace(.sRGB)?.greenComponent ?? 0)
                        }
                    }
                    return result
                }
                let queue = peak(550..<610, 65..<93)
                let lyrics = peak(770..<910, 285..<320)
                last = (queue, lyrics)
                if panel == .queue ? (queue > 0.82 && lyrics < 0.28) : (lyrics > 0.92 && queue < 0.24) {
                    try attach(frame, name: panel == .queue ? "NowPlaying-ToQueue" : "NowPlaying-ToLyrics")
                    let cover = artworkBounds(frame, centered: false)
                    XCTAssertEqual(cover.midX, 269.5, accuracy: 2)
                    XCTAssertEqual(cover.width, 407, accuracy: 2)
                    return
                }
            }
            try attach(await compositedFixture(window), name: "NowPlaying-Unsettled")
            XCTFail("Panel did not finish changing: \(last)")
        }
        try await swapPanel(to: .queue)
        try await swapPanel(to: .lyrics)
        try click(window, at: CGPoint(x: 118, y: host.bounds.height - 28))
        try await waitFor("Minimizing lyrics didn't restore the dock") {
            session.musicPanel == nil && browsingControlsVisible()
        }
        try click(window, at: CGPoint(x: bar.minX + 16, y: bar.minY + 20))
        try await waitFor("Expanding the dock didn't restore lyrics") { session.musicPanel == .lyrics }
        try await captureLyrics("NowPlaying-RestoredLyrics", activeY: 306)
        XCTAssertFalse(session.allowsLyricsFallback)
        XCTAssertEqual(window.standardWindowButton(.closeButton)?.isHidden, false)
        XCTAssertTrue(session.player === player)
        XCTAssertEqual(session.queue, tracks)
        try click(window, at: CGPoint(x: host.bounds.midX + 60, y: host.bounds.height - 365))
        try await waitFor("Clicking a synced line didn't seek to its timestamp") {
            player.pendingPosition == nil && abs(player.engine.currentTime - 8) < 0.5
        }
        let entered = expectation(forNotification: NSWindow.didEnterFullScreenNotification, object: window)
        try key("f", code: 3)
        await fulfillment(of: [entered], timeout: 6)
        XCTAssertTrue(window.styleMask.contains(.fullScreen))
        try attach(await compositedFixture(window), name: "NowPlaying-Fullscreen")
        let exited = expectation(forNotification: NSWindow.didExitFullScreenNotification, object: window)
        try key("f", code: 3)
        await fulfillment(of: [exited], timeout: 6)
        XCTAssertFalse(window.styleMask.contains(.fullScreen))
        XCTAssertTrue(session.player === player)
        XCTAssertTrue(timeline(in: host) === mini)
        func blueBias(_ image: NSBitmapImageRep) throws -> CGFloat {
            let samples = try (3...10).map { row in
                let color = try XCTUnwrap(image.colorAt(x: image.pixelsWide * 97 / 100, y: image.pixelsHigh * row / 20)?
                    .usingColorSpace(.sRGB))
                return color.blueComponent - color.redComponent
            }
            return samples.reduce(0, +) / CGFloat(samples.count)
        }
        let previousBias = try blueBias(await compositedFixture(window))
        session.advance(.next)
        XCTAssertNotEqual(session.musicSkip.direction, restartDirection)
        XCTAssertEqual(session.musicSkip.generation, generation + 2)
        let skipDeadline = ContinuousClock.now + .seconds(1)
        while !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let frame = try await compositedFixture(window)
            let scale = window.backingScaleFactor
            func ink(_ columns: Range<Int>) -> Int {
                var count = 0
                for x in columns {
                    for y in 616..<640 {
                        let color = frame.colorAt(x: Int(CGFloat(x) * scale), y: Int(CGFloat(y) * scale))
                        if (color?.usingColorSpace(.sRGB)?.greenComponent ?? 0) > 0.32 { count += 1 }
                    }
                }
                return count
            }
            let moving = ink(330..<345)
            let stop = ink(346..<361)
            if moving * 2 < stop || ContinuousClock.now >= skipDeadline {
                try attach(frame, name: "NowPlaying-Skipping")
                XCTAssertLessThan(moving * 2, stop)
                break
            }
        }
        try await waitFor("Next song didn't retain the expanded panel") {
            session.player !== player && session.musicPanel == .lyrics && (session.player?.engine.currentTime ?? 0) > 0.3
        }
        let next = try XCTUnwrap(session.player)
        XCTAssertEqual(next.engine.volume, 0)
        let nextNative = try XCTUnwrap(next.engine.nativeAudioOnlyPlayer)
        try await waitFor("AirPlay still targets the previous song") {
            firstView(AVRoutePickerView.self, in: host)?.player === nextNative && firstPicker.player !== firstNative
        }
        try await waitFor("Missing playlist artwork from playback details") {
            guard let image = session.playingTrack?.artworkURL else { return false }
            return root.artwork.cachedBitmap(image, maxPixels: 560, blurred: false) != nil
        }
        let backdrop = try await compositedFixture(window)
        try attach(backdrop, name: "NowPlaying-AfterSkip")
        let nextBias = try blueBias(backdrop)
        XCTAssertGreaterThan(nextBias, 0.08)
        XCTAssertGreaterThan(nextBias - previousBias, 0.08)
        XCTAssertTrue(systemCommand(.changePosition(to: 16)))
        XCTAssertNil(next.pendingPosition)
        XCTAssertLessThan(next.engine.currentTime, 5)
        try await waitFor("System card didn't advance with the queue") {
            center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == tracks[1].title &&
                commands.previousTrackCommand.isEnabled
        }
        let updated = await server.requests
        XCTAssertTrue(updated.contains { $0.target.hasPrefix("/Audio/2/Lyrics") })
        window.setContentSize(CGSize(width: 760, height: 480))
        host.layoutSubtreeIfNeeded()
        try attach(await compositedFixture(window), name: "NowPlaying-Plain")
        try click(window, at: CGPoint(x: 118, y: host.bounds.height - 28))
        try await checkTravel("NowPlaying-Closing")
        try await waitFor("Minimize didn't dismiss Now Playing") { session.musicPanel == nil }
        try await waitFor("Minimize didn't restore the dock") { self.timeline(in: host) != nil }
        try await waitFor("Minimize didn't restore the browser controls", until: browsingControlsVisible)
        XCTAssertTrue(session.player === next)
        XCTAssertEqual(session.queueIndex, 1)
        let dockSlider = try XCTUnwrap(timeline(in: host))
        let dock = dockSlider.convert(dockSlider.bounds, to: nil)
        func sampleCover(_ name: String) async throws -> NSColor {
            let frame = try await compositedFixture(window)
            try attach(frame, name: name)
            let scale = window.backingScaleFactor
            return try XCTUnwrap(frame.colorAt(x: Int((dock.minX + 7) * scale),
                                              y: frame.pixelsHigh - Int((dock.minY + 40) * scale))?.usingColorSpace(.sRGB))
        }
        let original = try await sampleCover("Dock-Before")
        XCTAssertGreaterThan(original.blueComponent - original.greenComponent, 0.35)
        session.advance(.next)
        try await waitFor("New song didn't start loading") { session.preparingMusic && session.player == nil }
        let loading = try await sampleCover("Dock-Preparing")
        XCTAssertGreaterThan(loading.blueComponent - loading.greenComponent, 0.35)
        metadata.continuation.finish()
        try await waitFor("Next song didn't start while artwork was delayed") {
            session.queueIndex == 2 && (session.player?.engine.currentTime ?? 0) > 0.3
        }
        let waiting = try await sampleCover("Dock-WaitingForArt")
        XCTAssertGreaterThan(waiting.blueComponent - waiting.greenComponent, 0.35)
        XCTAssertEqual(center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, tracks[2].title)
        XCTAssertNil(center.nowPlayingInfo?[MPMediaItemPropertyArtwork])
        artwork.continuation.finish()
        try await waitFor("New cover didn't load") {
            guard let url = tracks[2].artworkURL else { return false }
            return root.artwork.cachedBitmap(url, maxPixels: 112, blurred: false) != nil
        }
        let newTime = session.player?.engine.currentTime ?? 0
        try await waitFor("Playback didn't continue through the artwork change") {
            (session.player?.engine.currentTime ?? 0) > newTime + 0.35
        }
        let loaded = try await sampleCover("Dock-After")
        XCTAssertGreaterThan(loaded.greenComponent - loaded.blueComponent, 0.2)
        XCTAssertEqual(session.player?.engine.volume, 0)
        try await waitFor("Delayed artwork didn't reach macOS") {
            center.nowPlayingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork
        }
        let current = try XCTUnwrap(session.player)
        let seek = try XCTUnwrap(current.engine.nowPlayingCommandInterceptor)
        XCTAssertTrue(seek(.changePosition(to: 9)))
        try await waitFor("System seek didn't update elapsed time") {
            guard let time = center.nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double else { return false }
            return current.pendingPosition == nil && abs(current.engine.currentTime - 9) < 1 && abs(time - 9) < 1
        }
        session.closePlayer()
        XCTAssertNil(session.musicPanel)
        try await waitFor("System card survived closing music") { center.nowPlayingInfo == nil }
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        session.open(file)
        XCTAssertEqual(session.player?.engine.volume, 0)
        try await waitFor("Local playback didn't publish the filename without its path") {
            center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == "glow-hd" && center.playbackState == .playing
        }
        XCTAssertNil(center.nowPlayingInfo?[MPMediaItemPropertyArtwork])
        XCTAssertNil(center.nowPlayingInfo?[MPMediaItemPropertyArtist])
        session.closePlayer()
        try await waitFor("System card survived closing the file") { center.nowPlayingInfo == nil }
    }

    func testMountedSongsAcceptRapidSelectionsWhileFirstLookupIsHeld() async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        let stop = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish(); stop.continuation.finish() }
        let audio = try silentWave()
        let art = try XCTUnwrap(ImageRenderer(content: Rectangle().fill(Color.orange.gradient)
            .frame(width: 120, height: 120).overlay { Image(systemName: "sun.max.fill").font(.largeTitle) })
            .nsImage?.tiffRepresentation)
        let songs = ["North Shore", "Southern Sky", "Daybreak", "Night Swim", "First Light", "Golden Hour"]
            .enumerated().map { index, title in
                #"{"Id":"song\#(index)","Type":"Audio","Name":"\#(title)","Artists":["June Vale"],"ArtistItems":[{"Name":"June Vale","Id":"june"}],"Album":"Coast","AlbumId":"coast","RunTimeTicks":200000000,"ImageTags":{"Primary":"art"},"Container":"wav"}"#
            }
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.hasSuffix("/Views") {
                return .json(#"{"Items":[{"Id":"records","Name":"Records","CollectionType":"music"}]}"#)
            }
            if path.contains("/Images/") { return .init(headers: ["Content-Type": "image/tiff"], body: art) }
            if path.hasPrefix("/Audio/") {
                return MacPlaybackTests.mediaResponse(request, media: audio, type: "audio/wav", etag: "\"wave\"")
            }
            if path.hasPrefix("/Users/u/Items/song"), let digit = path.last?.wholeNumberValue, songs.indices.contains(digit) {
                if digit == 3 || digit == 0 { for await _ in gate.stream { break } }
                return .json(songs[digit])
            }
            if path == "/Users/u/Items/coast" {
                return .json(#"{"Id":"coast","Type":"MusicAlbum","Name":"Coast"}"#)
            }
            if request.target.contains("ArtistIds=june") {
                return .json(#"{"Items":[{"Id":"coast","Type":"MusicAlbum","Name":"Coast"}],"TotalRecordCount":1}"#)
            }
            if request.target.contains("IncludeItemTypes=Audio") {
                return .json(#"{"Items":[\#(songs.joined(separator: ","))],"TotalRecordCount":6}"#)
            }
            if path.hasSuffix("/Latest") { return .json("[]") }
            if path == "/Sessions/Playing/Stopped" {
                for await _ in stop.stream { break }
                return .init(status: 204)
            }
            if path.hasPrefix("/Sessions/") { return .init(status: 204) }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await listener.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore())
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let source = MediaServer(id: "music", name: "Concerts", baseURL: try await listener.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: source, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let root = try XCTUnwrap(session.library)
        let viewer = try XCTUnwrap(session.viewer)
        viewer.hero.settings.isEnabled = false
        try session.moveSetup(viewer, to: .theme)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        viewer.transparency.preference = .off
        let host = NSHostingView(rootView: MacRootView(session: session).macAppearance(session.appearance)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.appearsActive, true)
            .environment(\._accessibilityReduceMotion, true))
        host.sizingOptions = []
        let window = backgroundFixturePanel(size: .init(width: 980, height: 680))
        window.contentView = host
        window.setContentSize(.init(width: 980, height: 680))
        window.makeKeyAndOrderFront(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close(); root.deactivate() }
        try await waitFor("No music library in sidebar") {
            root.loaded && firstView(NSTableView.self, in: host)?.numberOfRows == 4
        }
        let sidebar = try XCTUnwrap(firstView(NSTableView.self, in: host))
        sidebar.selectRowIndexes(IndexSet(integer: sidebar.numberOfRows - 1), byExtendingSelection: false)
        try await waitFor("No music picker") { firstView(NSSegmentedControl.self, in: host)?.segmentCount == 5 }
        let picker = try XCTUnwrap(firstView(NSSegmentedControl.self, in: host))
        picker.selectedSegment = 3
        XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
        let x = sidebar.convert(sidebar.bounds, to: host).maxX + MacPageLayout.inset + MusicLayout.rowInset
            + MusicLayout.trackNumberWidth + MusicLayout.rowSpacing + MusicLayout.thumbnail / 2
        var rows: [CGFloat] = []
        try await waitFor("Six songs did not render") {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let strip = CGRect(x: x, y: 0, width: 4, height: host.bounds.height)
            guard let image = host.bitmapImageRepForCachingDisplay(in: strip) else { return false }
            host.cacheDisplay(in: strip, to: image)
            let scale = CGFloat(image.pixelsHigh) / strip.height
            var previous = -100
            rows = []
            for y in 0..<Int(strip.height) {
                guard let color = image.colorAt(x: 1, y: Int(CGFloat(y) * scale))?.usingColorSpace(.sRGB),
                      color.redComponent - color.blueComponent > 0.5 else { continue }
                if y - previous > 10 { rows.append(CGFloat(y + 15)) }
                previous = y
            }
            return rows.count == 6
        }
        func select(_ index: Int) throws {
            let y = host.isFlipped ? rows[index] : host.bounds.height - rows[index]
            try click(window, at: host.convert(.init(x: x + 65, y: y), to: nil))
        }
        try select(2)
        try await waitFor("Initial selection did not play") {
            session.queueIndex == 2 && (session.player?.engine.currentTime ?? 0) > 0.3
        }
        try await MacPlaybackTests.checkRapidSelection(session: session, label: "mounted", expectedID: "song5",
                                                       select: select, release: { gate.continuation.finish() })
        let requests = await listener.requests.map { String($0.target.prefix { $0 != "?" }) }
        XCTAssertEqual(requests.filter { $0 == "/Sessions/Playing" || $0 == "/Sessions/Playing/Stopped" },
                       ["/Sessions/Playing", "/Sessions/Playing/Stopped"])
        XCTAssertTrue(requests.contains("/Users/u/Items/song3"))
        XCTAssertTrue(requests.contains("/Users/u/Items/song0"))
        XCTAssertFalse(requests.contains("/Audio/song3/universal") || requests.contains("/Audio/song0/universal"))
        XCTAssertTrue(requests.contains("/Audio/song5/universal"))
        if window.occlusionState.contains(.visible) {
            try attach(await compositedFixture(window), name: "Music-Rapid")
        } else {
            try attach(renderedShelf(host), name: "Music-Rapid")
        }
        stop.continuation.finish()
        let winner = try XCTUnwrap(session.player)
        let timeline = try XCTUnwrap(self.timeline(in: host))
        let frame = timeline.convert(timeline.bounds, to: host)
        XCTAssertEqual(frame.midX, (host.bounds.maxX + sidebar.convert(sidebar.bounds, to: host).maxX) / 2, accuracy: 4)
        let time = winner.engine.currentTime
        sidebar.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        try await waitFor("Leaving Songs disrupted playback") {
            firstView(NSSegmentedControl.self, in: host) == nil && winner.engine.currentTime > time
        }
        XCTAssertTrue(session.player === winner)
        XCTAssertTrue(self.timeline(in: host) === timeline)
        func navigate(_ action: String, query: String) async throws {
            let bar = timeline.convert(timeline.bounds, to: nil)
            try await choose(action, inspect: { menu in
                XCTAssertEqual(menu.items.map(\.title), ["Go to Album", "Go to Artist"])
            }) {
                try queueClick(window, at: .init(x: bar.minX + 70, y: bar.minY + 36))
            }
            let deadline = ContinuousClock.now + .seconds(5)
            while !(await listener.requests.contains { $0.target.contains(query) }) {
                guard ContinuousClock.now < deadline else { return XCTFail("\(action) didn't load the linked page") }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(sidebar.selectedRow, sidebar.numberOfRows - 1)
            XCTAssertTrue(session.player === winner)
            XCTAssertNil(session.musicPanel)
            XCTAssertEqual(session.queueIndex, 5)
            XCTAssertEqual(winner.engine.volume, 0)
        }
        try await navigate("Go to Album", query: "ParentId=coast")
        func checkAlbum(in view: NSView, compact: Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while true {
                let album = compact ? try await compositedFixture(XCTUnwrap(view.window)) : try renderedShelf(view)
                let labels = try recognizedLabels(in: album)
                let ready = labels.contains { $0.contains("North Shore") } && labels.contains { $0.contains("Play") }
                if ready || ContinuousClock.now >= deadline {
                    try attach(album, name: "Music-Album-\(Int(view.bounds.width))")
                    XCTAssertTrue(ready, "\(labels)")
                    XCTAssertEqual(labels.contains { $0.contains("Shuffle") }, !compact, "\(labels)")
                    return
                }
                await Task.yield()
            }
        }
        try await checkAlbum(in: host, compact: false)
        do {
            let route = MacMusicRoute(accountID: root.account.id, sectionID: try XCTUnwrap(session.playingMusicSectionID),
                                      target: .album(try XCTUnwrap(session.playingTrack?.linkedAlbum)))
            let compact = NSHostingView(rootView: MacLinkedMusicPage(route: route)
                .background { MacPageBackground() }
                .environment(session).macAppearance(session.appearance)
                .environment(\.locale, Locale(identifier: "en_US")).environment(\.appearsActive, true))
            compact.sizingOptions = []
            let panel = heroActionPanel(size: .init(width: 760 - 300, height: 680))
            panel.contentView = compact
            panel.makeKeyAndOrderFront(nil)
            defer { panel.close(); window.makeKeyAndOrderFront(nil) }
            try await checkAlbum(in: compact, compact: true)
        }
        try await navigate("Go to Artist", query: "ArtistIds=june")
        session.closePlayer()
        await winner.stop()?.value
        let reports = await listener.requests.filter {
            ["/Sessions/Playing", "/Sessions/Playing/Stopped"].contains(String($0.target.prefix { $0 != "?" }))
        }
        let reportedIDs = try reports.map { request in
            try XCTUnwrap((JSONSerialization.jsonObject(with: request.body) as? [String: Any])?["ItemId"] as? String)
        }
        XCTAssertEqual(reportedIDs, ["song2", "song2", "song5", "song5"])
    }

    func testMutedVideoAndLiveReturnToTheEditedQueueOnlyOnExplicitResume() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let audio = try silentWave()
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let movie = try Data(contentsOf: file)
        let live = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "iptv", withExtension: "ts")))
        let title = #"{"Id":"film","Name":"Beyond the Horizon","Type":"Movie","RunTimeTicks":350000000}"#
        let gate = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish() }
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            switch path {
            case "/Users/u/Views":
                return .json(#"{"Items":[{"Id":"records","Name":"Records","CollectionType":"music"}]}"#)
            case "/Users/u/Items/Latest": return .json("[]")
            case "/Users/u/Items/1":
                return .json(#"{"Id":"1","Name":"Midnight Sky","Type":"Audio","Container":"wav"}"#)
            case "/Audio/1/universal":
                return MacPlaybackTests.mediaResponse(request, media: audio, type: "audio/wav", etag: "\"audio\"")
            case "/Users/u/Items/film": return .json(title)
            case "/Users/u/Items" where request.target.contains("Ids=film"): return .json(#"{"Items":[\#(title)]}"#)
            case "/Items/film/PlaybackInfo":
                return .json(#"{"MediaSources":[{"Id":"hd","Container":"mp4","SupportsDirectPlay":true,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1280,"Height":720}]}]}"#)
            case "/Videos/film/stream.mp4":
                return MacPlaybackTests.mediaResponse(request, media: movie, type: "video/mp4", etag: "\"movie\"")
            case "/LiveTv/Info": return .json(#"{"IsEnabled":true}"#)
            case "/LiveTv/Channels": return .json(#"{"Items":[{"Id":"123","Name":"Nature"}]}"#)
            case "/Items/123/PlaybackInfo":
                return .json(#"{"PlaySessionId":"watch","MediaSources":[{"Id":"station","LiveStreamId":"channel","Container":"ts","SupportsDirectStream":true}]}"#)
            case "/Videos/123/stream.ts":
                return .init(headers: ["Content-Type": "video/mp2t"], body: live, liveDuration: .seconds(12))
            case "/Items/held/PlaybackInfo":
                for await _ in gate.stream { break }
                return .init(status: 404)
            case "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped",
                 "/LiveStreams/Close", "/Videos/ActiveEncodings": return .init(status: 204)
            default: return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        addTeardownBlock { await listener.stop() }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore(),
                                 publishesSystemPlayback: true)
        session.restore { store }
        let source = MediaServer(id: "music", name: "Concerts", baseURL: try await listener.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: source, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let root = try XCTUnwrap(session.library)
        let viewer = try XCTUnwrap(session.viewer)
        viewer.hero.settings.isEnabled = false
        try session.moveSetup(viewer, to: .theme)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        try root.showLiveTV(true, on: root)
        await root.discoverLiveTV()
        await root.liveCatalog.loadHome()
        let route = try XCTUnwrap(root.liveCatalog.snapshot.channels.first?.route)
        let host = NSHostingView(rootView: MacRootView(session: session).macAppearance(session.appearance))
        host.sizingOptions = []
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 500),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(.init(width: 760, height: 500))
        window.makeKeyAndOrderFront(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close(); root.deactivate() }
        try await waitFor("Missing music library") { root.loaded && root.libraries.contains(where: \.isMusic) }
        let section = try XCTUnwrap(root.libraries.first(where: \.isMusic))
        let scope = MacMusicScope(owner: root, provider: try XCTUnwrap(root.provider as? any MusicProvider), section: section)
        let song = MusicTrack(id: "1", title: "Midnight Sky", artistName: "June Vale", duration: 20,
                              sourceAccountID: root.account.id)
        let other = MusicTrack(id: "2", title: "Northern Lights", sourceAccountID: root.account.id)
        scope.play([song, other, song], startingAt: 2, in: session)
        try await waitFor("Music did not start") { session.player?.isMusic == true && (session.player?.engine.currentTime ?? 0) > 0.1 }
        let music = try XCTUnwrap(session.player)
        XCTAssertEqual(music.engine.volume, 0)
        let occurrence = session.queueOccurrences[2]
        session.editQueue(.shuffle, for: music)
        session.enqueue([other, song], at: .next, from: scope, for: music)
        session.editQueue(.move(session.queueOccurrences[1], by: 1), for: music)
        session.repeatMode = .all
        let edited = session.queueOccurrences
        let seek = try XCTUnwrap(music.seek(7))
        await seek.value
        try await waitFor("Music seek didn't settle") { music.state == .playing && abs(music.engine.currentTime - 7) < 0.5 }
        let video = MediaItem(id: "film", title: "Beyond the Horizon", kind: .movie, sourceAccountID: root.account.id)
        let version = MediaVersion(id: "hd", height: 720, container: "mp4")
        session.play(video, version: version)
        try await waitFor("Video didn't take over") {
            session.player?.isMusic == false && session.player?.engine.hasFirstFrameReadyForDisplay == true
        }
        let playingVideo = try XCTUnwrap(session.player)
        XCTAssertEqual(playingVideo.engine.volume, 0)
        let center = MPNowPlayingInfoCenter.default()
        try await waitFor("Movie didn't take over system playback") {
            center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == video.title &&
                center.nowPlayingInfo?[MPMediaItemPropertyPlaybackDuration] != nil
        }
        XCTAssertEqual(center.nowPlayingInfo?[MPNowPlayingInfoPropertyMediaType] as? UInt, MPNowPlayingInfoMediaType.video.rawValue)
        XCTAssertNil(center.nowPlayingInfo?[MPMediaItemPropertyAlbumTitle])
        XCTAssertEqual(music.engine.state, .idle)
        XCTAssertNil(session.musicReturn)
        XCTAssertEqual(session.queueOccurrences, edited)
        session.finished(music)
        session.advance(.next)
        XCTAssertTrue(session.player === playingVideo)
        session.closePlayer()
        let saved = try XCTUnwrap(session.musicReturn)
        XCTAssertEqual(saved.position, 7, accuracy: 0.6)
        XCTAssertNil(session.player)
        await playingVideo.stop()?.value
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let rect = CGRect(x: 0, y: host.isFlipped ? host.bounds.height - 80 : 0, width: host.bounds.width, height: 80)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
        host.cacheDisplay(in: rect, to: bitmap)
        try attach(bitmap, name: "Music-Return")
        let prior = await listener.requests.filter { $0.target.hasPrefix("/Users/u/Items/1?") }
        XCTAssertEqual(prior.count, 1)
        let start = ContinuousClock.now
        try click(window, at: CGPoint(x: host.bounds.width - 142, y: 46))
        try await waitFor("Resume Music didn't return to the saved position") {
            session.player?.isMusic == true && session.player?.state == .playing &&
                (session.player?.engine.currentTime ?? 0) > saved.position + 0.1
        }
        let resumed = try XCTUnwrap(session.player)
        print("MAC_MUSIC_RETURN advancing=\(start.duration(to: .now)) position=\(resumed.engine.currentTime)")
        XCTAssertEqual(resumed.engine.currentTime, saved.position, accuracy: 0.7)
        XCTAssertEqual(resumed.engine.volume, 0)
        XCTAssertTrue(session.queueShuffled)
        XCTAssertEqual(session.repeatMode, .all)
        XCTAssertEqual(session.queueOccurrences, edited)
        XCTAssertEqual(session.queueOccurrences[session.queueIndex], occurrence)
        session.discardMusic(saved.id)
        XCTAssertTrue(session.player === resumed)
        resumed.toggle()
        try await waitFor("Music didn't pause") { resumed.state == .paused }
        let paused = resumed.engine.currentTime
        session.tune(route)
        try await waitFor("Live TV didn't take over") {
            session.player?.isLive == true && session.player?.engine.hasFirstFrameReadyForDisplay == true
        }
        let channel = try XCTUnwrap(session.player)
        XCTAssertEqual(channel.engine.volume, 0)
        try await waitFor("Live TV didn't replace the song on the system card") {
            center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == "Nature" &&
                center.nowPlayingInfo?[MPNowPlayingInfoPropertyIsLiveStream] as? Bool == true
        }
        XCTAssertNil(center.nowPlayingInfo?[MPMediaItemPropertyPlaybackDuration])
        XCTAssertFalse(MPRemoteCommandCenter.shared().changePlaybackPositionCommand.isEnabled)
        XCTAssertEqual(resumed.engine.state, .idle)
        session.closePlayer()
        let afterLive = try XCTUnwrap(session.musicReturn)
        XCTAssertEqual(afterLive.position, paused, accuracy: 0.1)
        XCTAssertNil(session.player)
        session.resumeMusic(saved.id)
        XCTAssertFalse(session.busy)
        session.resumeMusic(afterLive.id)
        try await waitFor("Music didn't resume after Live TV") {
            session.player?.isMusic == true && (session.player?.engine.currentTime ?? 0) > paused + 0.1
        }
        let returned = try XCTUnwrap(session.player)
        XCTAssertEqual(returned.engine.volume, 0)
        XCTAssertEqual(session.queueOccurrences, edited)
        session.editQueue(.shuffle, for: returned)
        XCTAssertEqual(session.queueIndex, 2)
        XCTAssertEqual(session.queueOccurrences[session.queueIndex], occurrence)
        session.play(MediaItem(id: "held", title: "Held", kind: .movie, sourceAccountID: root.account.id), version: version)
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await listener.requests.contains { $0.target.contains("/Items/held/PlaybackInfo") }) {
            guard ContinuousClock.now < deadline else { return XCTFail("No pending takeover") }
            try await Task.sleep(for: .milliseconds(15))
        }
        session.cancelPreparation()
        gate.continuation.finish()
        XCTAssertNil(session.player)
        let cancelled = try XCTUnwrap(session.musicReturn)
        session.resumeMusic(cancelled.id)
        try await waitFor("Unable to resume after cancelling video") { session.player?.isMusic == true && session.player?.state == .playing }
        session.open(file)
        try await waitFor("Local video didn't take over") { session.player?.engine.hasFirstFrameReadyForDisplay == true }
        let local = try XCTUnwrap(session.player)
        XCTAssertEqual(local.engine.volume, 0)
        root.home.setEnabled(false, for: "\(root.account.id):records")
        try await waitFor("Hidden library left a suspended queue") { session.queue.isEmpty }
        XCTAssertTrue(session.player === local)
        session.closePlayer()
        XCTAssertNil(session.musicReturn)
        session.resumeMusic(cancelled.id)
        XCTAssertFalse(session.busy)
        XCTAssertNil(session.player)
    }

    func testPendingMusicCannotReclaimVideoOrResumeAcrossAuthorizationChanges() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = AsyncStream.makeStream(of: Void.self)
        let revoked = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish(); revoked.continuation.finish() }
        let first = expectation(description: "Music metadata requested")
        let late = expectation(description: "Resume metadata requested")
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path == "/Users/u/Items/pending" {
                first.fulfill()
                for await _ in gate.stream { break }
            } else if path == "/Users/u/Items/revoked" {
                late.fulfill()
                for await _ in revoked.stream { break }
            }
            return .json(#"{"Id":"\#(path.split(separator: "/").last ?? "")","Name":"Song","Type":"Audio","Container":"wav"}"#)
        }
        addTeardownBlock { await server.stop() }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { store }
        let source = MediaServer(id: "test", name: "Music", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: source, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        defer { session.cancelPreparation(); session.closePlayer(); session.library?.deactivate() }
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        session.playTracks([.init(id: "pending", title: "Pending")], startingAt: 0)
        await fulfillment(of: [first], timeout: 5)
        session.playTracks([.init(id: "foreign", title: "Unavailable", sourceAccountID: "unavailable")], startingAt: 0)
        XCTAssertNotNil(session.failure)
        XCTAssertTrue(session.preparingMusic)
        XCTAssertEqual(session.queue.map(\.id), ["pending"])
        session.failure = nil
        session.open(file)
        let video = try XCTUnwrap(session.player)
        XCTAssertFalse(video.isMusic)
        XCTAssertEqual(video.engine.volume, 0)
        gate.continuation.finish()
        video.startPlayback()
        try await waitFor("Pending music displaced video") { video.engine.hasFirstFrameReadyForDisplay }
        XCTAssertTrue(session.player === video)
        session.closePlayer()
        let suspended = try XCTUnwrap(session.musicReturn)
        XCTAssertEqual(suspended.position, 0)
        let before = session.profileID
        session.addProfile(named: "Other")
        XCTAssertNotEqual(session.profileID, before)
        XCTAssertTrue(session.queue.isEmpty)
        session.resumeMusic(suspended.id)
        XCTAssertNil(session.player)
        XCTAssertFalse(session.busy)
        session.select(profile: before)
        let owner = try XCTUnwrap(session.library)
        session.playTracks([.init(id: "close", title: "Close")], startingAt: 0)
        try await waitFor("No music player") { session.player?.isMusic == true && !session.busy }
        session.open(file)
        session.closePlayer()
        let closed = try XCTUnwrap(session.musicReturn)
        let host = NSHostingView(rootView: MacMusicReturnBar(suspended: closed).environment(session)
            .frame(width: 760, height: 60))
        let window = previewWindow
        window.contentView = host
        window.setContentSize(.init(width: 760, height: 60))
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await choose("Close player") {
            try queueClick(window, at: CGPoint(x: 704, y: 38))
        }
        try await waitFor("Close kept the parked queue") { session.musicReturn == nil && session.queue.isEmpty }
        session.resumeMusic(closed.id)
        XCTAssertFalse(session.busy)

        session.playTracks([.init(id: "revoked", title: "Revoked")], startingAt: 0)
        session.open(file)
        session.closePlayer()
        let pending = try XCTUnwrap(session.musicReturn)
        session.resumeMusic(pending.id)
        await fulfillment(of: [late], timeout: 5)
        try store.remove(id: owner.account.id)
        revoked.continuation.finish()
        try await waitFor("Retired resume was not released") { !session.busy }
        XCTAssertNil(session.player)
        XCTAssertNil(session.musicReturn)
        XCTAssertTrue(session.queue.isEmpty)
        XCTAssertNotNil(session.failure)
        let requests = await server.requests
        XCTAssertFalse(requests.contains { $0.target.hasPrefix("/Audio/") })
    }

    private func sidebarPanel(_ size: CGSize) -> NSPanel {
        let window = backgroundFixturePanel(size: size)
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.setContentSize(size)
        return window
    }

    func testSidebarArtworkAndSettingsBackground() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "home", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        try session.connect(.init(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.choosingServer = false
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let viewer = library.viewer
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let art = LinearGradient(colors: [.orange, .yellow, .pink], startPoint: .leading, endPoint: .trailing)
            .overlay(alignment: .trailing) {
                Image(systemName: "mountain.2.fill").resizable().scaledToFit()
                    .foregroundStyle(.white.opacity(0.4)).padding(60)
            }.frame(width: 1280, height: 720)
        try XCTUnwrap(ImageRenderer(content: art).nsImage?.tiffRepresentation).write(to: url)
        let second = url.deletingPathExtension().appendingPathExtension("second.tiff")
        defer { try? FileManager.default.removeItem(at: second) }
        let blue = LinearGradient(colors: [.blue, .indigo], startPoint: .leading, endPoint: .trailing)
            .frame(width: 1280, height: 720)
        try XCTUnwrap(ImageRenderer(content: blue).nsImage?.tiffRepresentation).write(to: second)
        viewer.hero.settings.sources = [.continueWatching]
        viewer.hero.settings.autoAdvance = false
        viewer.heroBackground.settings.homeTrailerEnabled = false
        library.loaded = true
        library.home.setGlobalRowEnabled(false, for: .watchlist)
        library.continuing = (1...10).map { index in
            MediaItem(id: "\(index)", title: "Daybreak \(index)", kind: .movie,
                      overview: "A journey through the mountains to the ocean.", productionYear: 2026,
                      genres: ["Adventure"], runtime: 5400, resumePosition: 1200,
                      backdropURL: index == 2 ? second : url).taggingSource(library.account.id)
        }
        viewer.appearance.theme = .dark
        let home = sidebarPanel(.init(width: 1560, height: 1000))
        defer { home.close() }
        home.toolbarStyle = .unified
        func content() -> some View {
            MacBrowser(library: library)
                .environment(session).defaultAppStorage(defaults).macAppearance(viewer.appearance)
                .macAppearancePreferences(viewer).environment(\._accessibilityReduceMotion, false)
                .environment(\.appearsActive, true)
        }
        let browser = NSHostingView(rootView: content())
        browser.sizingOptions = []
        home.contentView = browser
        home.orderBack(nil)
        _ = try await renderedPoint("Continue Watching", in: browser)
        let scale = Int(home.backingScaleFactor)
        func warmth(_ image: NSBitmapImageRep, x: Int, y: Int) throws -> CGFloat {
            let pixel = try XCTUnwrap(image.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB))
            return pixel.redComponent - pixel.blueComponent
        }
        func settled(_ warm: Bool, name: String) async throws -> NSBitmapImageRep {
            let deadline = ContinuousClock.now + .seconds(5)
            repeat {
                let image = try await compositedFixture(home)
                let sample = try warmth(image, x: 310, y: 200)
                if warm ? sample > 0.4 : sample < -0.4 {
                    try attach(image, name: name)
                    return image
                }
                try await Task.sleep(for: .milliseconds(40))
            } while ContinuousClock.now < deadline
            XCTFail("Expected artwork did not appear for \(name)")
            throw AppError.invalidResponse
        }
        let hero = try await settled(true, name: "Sidebar-Hero")
        if #available(macOS 26, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            for x in [30, 100, 170] {
                XCTAssertGreaterThan(try warmth(hero, x: x, y: 200), 0.12)
            }
            try click(home, at: .init(x: 1530, y: 590))
            let slide = try await settled(false, name: "Sidebar-Slide")
            XCTAssertLessThan(try warmth(slide, x: 100, y: 200), -0.12)
            try click(home, at: .init(x: 236, y: 590))
            _ = try await settled(true, name: "Sidebar-SlideBack")
        }
        viewer.transparency.preference = .off
        browser.rootView = content()
        _ = try await renderedPoint("Continue Watching", in: browser)
        let opaque = try await settled(true, name: "Sidebar-Reduced")
        XCTAssertLessThan(try warmth(opaque, x: 100, y: 200), 0.08)
        viewer.transparency.preference = .system
        home.orderOut(nil)
        try await checkPosterPaging(session: session, library: library, url: url)
        try await checkSettingsBackground(session: session, viewer: viewer, defaults: defaults)
    }

    private func checkPosterPaging(session: MacSession, library: MacLibrary, url: URL) async throws {
        let posters = (0..<20).map { index in
            let item = library.continuing[index % library.continuing.count]
            var poster = item
            poster.id = "poster-\(index)"
            poster.title = "Daybreak \(index + 1)"
            poster.posterURL = url
            return poster
        }
        let row = NSHostingView(rootView: MacCardRail(title: Text("Watchlist"), customTitle: nil, hovered: true) { width in
            ForEach(posters, id: \.stablePresentationID) { item in
                MacPoster(item: item, captionView: .watchlist, open: { _ in XCTFail("Arrow opened a poster") })
                    .frame(width: width)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { MacPageBackground() }
        .environment(session).macAppearance(library.viewer.appearance).environment(\._accessibilityReduceMotion, true))
        row.sizingOptions = []
        let railWindow = backgroundFixturePanel(size: .init(width: 1357, height: 305))
        defer { railWindow.close() }
        railWindow.contentView = row
        railWindow.orderBack(nil)
        _ = try await renderedPoint("Daybreak 1", in: row)
        let rail = try XCTUnwrap(firstView(NSScrollView.self, in: row))
        let firstX = rail.contentView.bounds.minX
        let midpoint = rail.convert(rail.bounds, to: nil).maxY - 105
        try click(railWindow, at: .init(x: 1357 - 18, y: midpoint + 18))
        try await waitFor("Poster arrow did not advance a page") { rail.contentView.bounds.minX - firstX > 1270 }
        _ = try await renderedPoint("Daybreak 10", in: row)
        try attach(await compositedFixture(railWindow), name: "Sidebar-Posters")
        try click(railWindow, at: .init(x: 18, y: midpoint + 18))
        try await waitFor("Poster arrow did not restore the first card") { abs(rail.contentView.bounds.minX - firstX) < 1 }
        try attach(await compositedFixture(railWindow), name: "Sidebar-Watchlist")
        for width in [555, 1035, 1523] {
            railWindow.setContentSize(.init(width: width, height: 305))
            let layout = MacRailLayout(width: CGFloat(width) - MacRailLayout.inset, scale: 1)
            try await waitFor("Poster layout did not settle after resize") {
                guard let document = rail.documentView else { return false }
                return abs(document.bounds.width - (CGFloat(posters.count) * layout.pitch - layout.spacing + layout.trailingInset)) < 1
            }
            _ = try await renderedPoint("Daybreak 1", in: row)
            try attach(await compositedFixture(railWindow), name: "Sidebar-Watchlist-\(width)")
        }
    }

    private func checkSettingsBackground(session: MacSession, viewer: MacViewer, defaults: UserDefaults) async throws {
        for theme in [AppTheme.dark, .light, .pureBlack] {
            viewer.appearance.theme = theme
            viewer.appearance.gradientEnabled = theme != .pureBlack
            let settings = sidebarPanel(.init(width: 800, height: 650))
            defer { settings.close() }
            let host = NSHostingView(rootView: MacPlaybackSettings(session: session).defaultAppStorage(defaults)
                .environment(\.locale, Locale(identifier: "en_US")).environment(\._accessibilityReduceMotion, true))
            host.sizingOptions = []
            settings.contentView = host
            settings.orderBack(nil)
            _ = try await renderedPoint("Gradient Backgrounds", in: host)
            let image = try await compositedFixture(settings)
            try attach(image, name: "Settings-\(theme.rawValue)")
            let factor = image.pixelsWide / 800
            for y in [30, 620] {
                let left = try XCTUnwrap(image.colorAt(x: 193 * factor, y: y * factor)?.usingColorSpace(.sRGB))
                let right = try XCTUnwrap(image.colorAt(x: 208 * factor, y: y * factor)?.usingColorSpace(.sRGB))
                XCTAssertEqual(left.blueComponent, right.blueComponent, accuracy: 0.015, "Settings sidebar obscures the background")
            }
        }
    }

    func testConnectedLibraryAppearanceAndProfileSteps() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let address = try XCTUnwrap(URL(string: "https://example.invalid"))
        let users = ["Cinema", "Family"].map { name in
            let server = MediaServer(id: UUID().uuidString, name: name, baseURL: address, provider: .plex)
            return UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        }
        var first = users[0]
        first.avatarURL = address.appendingPathComponent("avatar")
        try session.connectServers([first, users[1]])
        let library = try XCTUnwrap(session.library)
        library.libraries = [.init(id: "1", title: "Movies", kind: .movie), .init(id: "2", title: "Shows", kind: .series)]
        let family = try XCTUnwrap(library.additional.first)
        family.libraries = [.init(id: "1", title: "Home Videos", kind: .video)]
        library.loaded = true
        let viewer = try XCTUnwrap(session.viewer)
        let account = library.account
        viewer.hero.settings.sources = [.continueWatching, .recentlyAdded]
        library.home.setGlobalRowEnabled(false, for: .watchlist)
        library.liveTV = .init(status: .available, channelCount: 3)
        let artwork = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".tiff")
        defer { try? FileManager.default.removeItem(at: artwork) }
        let landscape = LinearGradient(colors: [.indigo, .purple, .orange], startPoint: .bottomLeading, endPoint: .topTrailing)
            .overlay(alignment: .trailing) {
                Image(systemName: "mountain.2.fill").resizable().scaledToFit()
                    .foregroundStyle(.white.opacity(0.4)).padding(60)
            }.frame(width: 1280, height: 620)
        try XCTUnwrap(ImageRenderer(content: landscape).nsImage?.tiffRepresentation).write(to: artwork)
        for pixels in [560, 2560] {
            _ = try await library.artwork.image(url: artwork, maxPixels: pixels, library: library)
        }
        library.continuing = (1...10).map { index in
            var item = MediaItem(id: "\(index)", title: "Beyond the Horizon \(index)", kind: .movie)
            item.productionYear = 2026
            item.officialRating = "PG"
            item.genres = ["Adventure", "Documentary"]
            item.overview = "Two filmmakers follow the last light of summer from the coast to the mountains."
            item.runtime = 5_400
            item.resumePosition = Double(index * 470)
            item.backdropURL = artwork
            return item.taggingSource(account.id)
        }
        library.recent = library.continuing.reversed()
        viewer.subtitles.style.textColor = .yellow
        viewer.subtitles.style.secondary = .init(placement: .below, differentiate: true, textColor: .cyan)
        viewer.subtitles.usesSeparateLiveTVStyle = true
        viewer.subtitles.resolvedLiveTVStyle.textColor = .white
        viewer.subtitles.resolvedLiveTVStyle.background.isEnabled = true
        let avatar = Image(systemName: "film.fill").font(.largeTitle).foregroundStyle(.white)
            .frame(width: 96, height: 96).background(.indigo)
        let data = try XCTUnwrap(ImageRenderer(content: avatar).nsImage?.tiffRepresentation)
        let cache = ProfilePhotoCache.shared
        let image = try await cache.prepare(.bytes(data), source: .init(accountID: account.id))
        let file = try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
            .appendingPathComponent("ServerProfilePhotos").appendingPathComponent(try XCTUnwrap(image.url.host))
        defer { try? FileManager.default.removeItem(at: file) }
        try cache.save(image)
        try session.saveProfile(try XCTUnwrap(session.roster.first), name: "Viewer", avatar: .photo(.init(account: account, url: image.url)))
        let profile = try XCTUnwrap(session.roster.first)
        let loadedPhoto = try await MacAvatarPhoto.load(from: library, session: session, profile: profile)
        XCTAssertEqual(loadedPhoto?.url, image.url)
        for scheme in [ColorScheme.light, .dark] {
            viewer.appearance.theme = scheme == .dark ? .dark : .light
            for size in [CGSize(width: 760, height: 480), CGSize(width: 1240, height: 800)] {
                let label = "\(scheme == .dark ? "dark" : "light")-\(Int(size.width))"
                try await render("Home-\(label)", size: size, scheme: scheme) {
                    NavigationStack {
                        MacHome(library: library, openDetails: { _ in XCTFail("Unexpected detail") }) { _ in
                            XCTFail("Unexpected selection")
                        }
                    }.environment(session)
                }
                try await render("Browser-\(label)", size: size, scheme: scheme, inspect: { bitmap in
                    try self.assertHeroBlendsIntoPage(bitmap, size: size)
                }) {
                    MacBrowser(library: library).environment(session).defaultAppStorage(defaults).macAppearance(viewer.appearance)
                }
                for step in [ProfileSetupCheckpoint.libraries, .theme, .lockOffer] {
                    try session.moveSetup(viewer, to: step)
                    try await render("\(step.rawValue)-\(label)", size: size, scheme: scheme) {
                        MacFirstRun(viewer: viewer, profile: profile).environment(session).defaultAppStorage(defaults)
                    }
                }
                try await render("PIN-\(label)", size: size, scheme: scheme) {
                    MacProfilePIN(request: nil).environment(session)
                }
                try await render("Symbols-\(label)", size: size, scheme: scheme) {
                    MacProfileEditor(profile: Profile(name: "Viewer", avatarSymbol: "film.fill"), onboarding: true) {}
                        .environment(session)
                }
                try await render("Photos-\(label)", size: size, scheme: scheme) {
                    MacProfileEditor(profile: profile) {}.environment(session)
                }
            }
            viewer.appearance.theme = .pureBlack
            viewer.appearance.gradientEnabled = scheme == .dark
            try await render("Black\(scheme == .dark ? "Mesh" : "Flat")-dark-760",
                             size: CGSize(width: 760, height: 480), scheme: scheme, inspect: { bitmap in
                try self.assertHeroBlendsIntoPage(bitmap, size: CGSize(width: 760, height: 480))
                let scale = bitmap.pixelsWide / 760
                let sidebar = try XCTUnwrap(bitmap.colorAt(x: 120 * scale, y: 422 * scale)?.usingColorSpace(.sRGB))
                let footer = try XCTUnwrap(bitmap.colorAt(x: 120 * scale, y: 460 * scale)?.usingColorSpace(.sRGB))
                XCTAssertEqual(footer.brightnessComponent, sidebar.brightnessComponent, accuracy: 0.04)
            }) {
                MacBrowser(library: library).environment(session).defaultAppStorage(defaults).macAppearance(viewer.appearance)
            }
            viewer.appearance.theme = scheme == .dark ? .dark : .light
            viewer.appearance.gradientEnabled = true
            try await render("AddProfile-\(scheme == .dark ? "dark" : "light")",
                             size: CGSize(width: 480, height: 400), scheme: scheme) {
                MacNewProfile(session: session).macAppearance(viewer.appearance)
            }
            try await render("ManageProfiles-\(scheme == .dark ? "dark" : "light")",
                             size: CGSize(width: 510, height: 560), scheme: scheme) {
                MacProfileManagement(session: session) { _, _ in XCTFail("Unexpected Plex selection") }
                    .macAppearance(viewer.appearance)
            }
            viewer.hero.settings.setEnabled(.randomFromLibrary, enabled: true)
            viewer.hero.settings.randomLibraryKeys = ["\(account.id):1"]
            for page in [MacPlaybackSettings.Page.appearance, .editHome, .libraries, .playback, .subtitles] {
                try await render("Settings\(page)-\(scheme == .dark ? "dark" : "light")-760",
                                 size: CGSize(width: 760, height: 580), scheme: scheme) {
                    MacPlaybackSettings(session: session, page: page).defaultAppStorage(defaults)
                }
            }
            try await render("PlayerTabs-\(scheme == .dark ? "dark" : "light")-760",
                             size: CGSize(width: 760, height: 580), scheme: scheme, scrollToEnd: true) {
                MacPlaybackSettings(session: session, page: .playback).defaultAppStorage(defaults)
            }
            viewer.hero.settings.setEnabled(.randomFromLibrary, enabled: false)
            library.home.setGlobalRowEnabled(true, for: .recentlyAdded)
            library.editHomeRequested = true
            try await render("Rows-\(scheme == .dark ? "dark" : "light")-760",
                             size: CGSize(width: 760, height: 480), scheme: scheme, beforeCapture: {
                let host = try XCTUnwrap(self.bitmapWindow.contentView)
                _ = try await self.renderedPoint("Add row", in: host)
            }) {
                MacHome(library: library, openDetails: { _ in }, openLibrary: { _ in })
                    .background { MacPageBackground() }.environment(session).macAppearance(viewer.appearance)
                    .environment(\._accessibilityReduceMotion, true)
            }
            for section in [SettingsSearchSubtitlePage.background, .dual, .outline, .formatting] {
                try await render("Caption\(section)-\(scheme == .dark ? "dark" : "light")-560",
                                 size: CGSize(width: 560, height: 540), scheme: scheme) {
                    MacSubtitleSettings(model: viewer.subtitles, supportsLiveTV: true, live: section == .background, section: section)
                        .formStyle(.grouped)
                }
            }
        }
    }

    func testSiloManualLinkKeepsTheActivationPortAndPath() throws {
        let url = try XCTUnwrap(URL(string: "https://example.invalid:9443/base/activate"))
        XCTAssertEqual(MacAccountPairing.Method.silo(address: url, match: "").address, "example.invalid:9443/base/activate")
    }

    func testFirstLaunchAtMinimumAndDefaultWindowSizes() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let viewer = try XCTUnwrap(session.viewer)
        let profile = try XCTUnwrap(session.roster.first)
        let link = try XCTUnwrap(URL(string: "https://example.invalid/link?fixture=desktop-pairing"))
        for scheme in [ColorScheme.light, .dark] {
            defaults.set(PlozzLogoChoice.classic.rawValue, forKey: "com.plozz.logo")
            try await render("Classic-\(scheme == .dark ? "dark" : "light")-760",
                             size: CGSize(width: 760, height: 480), scheme: scheme) {
                MacFirstRun(viewer: viewer, profile: profile).environment(session).defaultAppStorage(defaults)
            }
            defaults.removeObject(forKey: "com.plozz.logo")
            for size in [CGSize(width: 760, height: 480), CGSize(width: 1240, height: 800)] {
                let label = "\(scheme == .dark ? "dark" : "light")-\(Int(size.width))"
                try await render("Welcome-\(label)", size: size, scheme: scheme, composited: true) {
                    MacFirstRun(viewer: viewer, profile: profile)
                        .environment(session).defaultAppStorage(defaults)
                }
                XCTAssertEqual(viewer.step, .source)
                XCTAssertFalse(session.choosingServer)
                try await render("Profile-\(label)", size: size, scheme: scheme) {
                    MacProfileEditor(profile: Profile(name: "Cinema", avatarEmoji: "🍿")) {}
                        .environment(session).padding(24)
                }
                try await render("Plex-\(label)", size: size, scheme: scheme, qr: link) {
                    MacAccountPairing(code: "ABCD", url: link, countdown: (Date().addingTimeInterval(180), 300), method: .plex)
                }
                try await render("EmbyPairing-\(label)", size: size, scheme: scheme, qr: EmbyConnectService.approvalURL,
                                 hasHeaderBack: true) {
                    MacAccountPairing(code: "EXAMPLE", url: EmbyConnectService.approvalURL, countdown: nil, method: .emby)
                        .environment(\.macSignInBack, {})
                }
                try await render("SiloPairing-\(label)", size: size, scheme: scheme, qr: link, hasHeaderBack: true) {
                    MacAccountPairing(code: "EXAMPLE", url: link, countdown: (Date().addingTimeInterval(300), 600),
                                      method: .silo(address: URL(string: "https://example.invalid/activate"), match: "Cinema"))
                        .environment(\.macSignInBack, {})
                }
                try await render("Servers-\(label)", size: size, scheme: scheme) {
                    MacPlexServers(servers: [
                        .init(id: "1", name: "Cinema", baseURL: link, accessToken: "fixture", isOwned: true),
                        .init(id: "2", name: "Family", baseURL: link, accessToken: "fixture", isOwned: false)
                    ]) { _ in XCTFail("Unexpected connection") }
                }
                for kind in [nil] + MacProviderChoices.providers.filter({ $0 != .plex }).map(Optional.some) {
                    try await render("\(kind?.rawValue ?? "Connect")-\(label)", size: size, scheme: scheme, composited: kind == nil) {
                        MacSignIn(deviceID: "fixture", connect: { _ in XCTFail("Unexpected connection") },
                                  connectMany: { _ in XCTFail("Unexpected connections") }, initialProvider: kind,
                                  discoveryModel: { ServerPickerViewModel(provider: $0, discovery: Discovery(),
                                                                           store: DiscoveryOnlyServerStore()) }) { _ in
                            XCTFail("Unexpected share")
                        }
                    }
                }
            }
        }
    }

    func testLibraryCardsOpenGridAndDetailAlongsideLoadedWatchlist() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func art(_ colors: [Color], _ symbol: String) throws -> Data {
            let image = LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay { Image(systemName: symbol).font(.system(size: 56)).foregroundStyle(.white.opacity(0.75)) }
                .frame(width: 480, height: 360)
            return try XCTUnwrap(ImageRenderer(content: image).nsImage?.tiffRepresentation)
        }
        let libraryArt = try art([.mint, .teal], "film")
        let poster = try art([.orange, .red], "sun.max.fill")
        let savedArt = try art([.purple, .pink], "moon.stars.fill")
        let backdrop = try art([.blue, .indigo], "water.waves")
        let credits = (0..<14).map { index in
            let kind = index < 9 ? "Producer" : "Writer"
            return #"{"Id":"credit\#(index)","Name":"Coast \#(index)","Type":"Movie","ImageTags":{"Primary":"art"},"People":[{"Id":"p","Name":"Avery Hill","Type":"\#(kind)"}]}"#
        }.joined(separator: ",")
        let portrait = try XCTUnwrap(ImageRenderer(content:
            LinearGradient(colors: [.teal, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(width: 480, height: 480).overlay {
                    Image(systemName: "person.fill").font(.system(size: 240)).foregroundStyle(.white)
                }).nsImage?.tiffRepresentation)
        let covers = [libraryArt, poster, savedArt, backdrop]
        let movie = """
        {"Id":"sun","Name":"The Midnight Sun","Type":"Movie","ImageTags":{"Primary":"one"},
         "OfficialRating":"PG","CommunityRating":8.3,"CriticRating":95,
         "MediaSources":[{"Id":"hd","Container":"mp4","MediaStreams":[
         {"Type":"Video","Index":0,"Width":3840,"Height":2160,"VideoRangeType":"HDR10","Codec":"hevc"},
         {"Type":"Audio","Index":1,"Channels":6,"Codec":"eac3"}]}],
         "BackdropImageTags":["wide"],"ProductionYear":2026,"Genres":["Documentary"],"RunTimeTicks":54000000000,
         "Overview":"A summer voyage along the Arctic coast.","LocalTrailerCount":0,"SpecialFeatureCount":1,
         "People":[{"Id":"p","Name":"Avery Hill","Role":"Narrator","Type":"Actor","PrimaryImageTag":"portrait"}],"UserData":{"IsFavorite":true}}
        """
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.split(separator: "?").first
            if path == "/cover" { return .init(headers: ["Content-Type": "image/tiff"], body: libraryArt) }
            if path?.contains("/Items/p/Images/") == true {
                return .init(headers: ["Content-Type": "image/tiff"], body: portrait)
            }
            if let path, path.contains("/Items/credit"), let id = Int(path.split(separator: "/")[1].dropFirst(6)) {
                return .init(headers: ["Content-Type": "image/tiff"], body: covers[id % covers.count])
            }
            if path?.contains("/Items/violet/Images/") == true {
                return .init(headers: ["Content-Type": "image/tiff"], body: savedArt)
            }
            if path?.contains("/Images/") == true {
                return .init(headers: ["Content-Type": "image/tiff"], body: request.target.contains("Backdrop") ? backdrop : poster)
            }
            switch path {
            case "/Users/u1/Items", "/Users/u2/Items", "/Items":
                if request.target.contains("?Ids=p") || request.target.contains("&Ids=p") {
                    return .json(#"{"Items":[{"Id":"p","Name":"Avery Hill","Type":"Person","Overview":"Avery Hill is a writer and producer based on the Pacific coast. After a decade filming wildlife at sea, Hill turned to stories about the people who live and work along the shoreline. The first of these projects, The Midnight Sun, follows a small crew on a summer voyage through the Arctic. The production spent two years on the water."}],"TotalRecordCount":1}"#)
                }
                if request.target.contains("PersonIds=p") {
                    return .json(#"{"Items":[\#(credits)],"TotalRecordCount":14}"#)
                }
                if request.target.contains("IsFavorite") {
                    if path == "/Users/u2/Items" { return .json(#"{"Items":[],"TotalRecordCount":0}"#) }
                    return .json(#"{"Items":[{"Id":"violet","Name":"The Violet Hour","Type":"Series","ImageTags":{"Primary":"violet"}}],"TotalRecordCount":1}"#)
                }
                if !request.target.contains("Ids=sun") {
                    return .json(#"{"Items":[{"Id":"sun","Name":"The Midnight Sun","Type":"Movie","ImageTags":{"Primary":"one"}}],"TotalRecordCount":1}"#)
                }
                return .json(#"{"Items":[\#(movie)],"TotalRecordCount":1}"#)
            case "/Users/u1/Items/sun/SpecialFeatures", "/Users/u2/Items/sun/SpecialFeatures":
                return .json(#"[{"Id":"extra","Name":"Behind the scenes","Type":"Video","ExtraType":"BehindTheScenes"}]"#)
            default: return .init(status: 404)
            }
        }
        addTeardownBlock { await listener.stop() }
        let address = try await listener.start()
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let family = MediaServer(id: "family", name: "Family", baseURL: address, provider: .jellyfin)
        try session.connect(UserSession(server: family, userID: "u2", userName: "Guest", deviceID: "test", accessToken: "fixture"))
        session.choosingServer = true
        let server = MediaServer(id: "cinema", name: "Cinema", baseURL: address, provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u1", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.choosingServer = false
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let viewer = try XCTUnwrap(session.viewer)
        viewer.hero.settings.isEnabled = false
        library.liveTV = .init(status: .available, channelCount: 3)
        library.loaded = true
        library.libraries = [.init(id: "0", title: "Films", kind: .movie, imageURL: address.appendingPathComponent("cover"))]
        let secondary = try XCTUnwrap(library.additional.first)
        XCTAssertTrue(library.authorized && secondary.authorized)
        let names = ["Films", "Animation", "Shorts", "Classics", "Nature", "Travel", "Comedy"]
        secondary.libraries = names.enumerated().map { index, name in
            MediaLibrary(id: "\(index)", title: name, kind: .movie, imageURL: address.appendingPathComponent("cover"))
        }
        let choices = MacHome.choices(for: library)
        library.home.applyRows(.init(enabled: [.libraries, .global(.watchlist)],
                                     disabled: [.global(.continueWatching), .global(.recentlyAdded)]), choices: choices)
        library.home.setHomeRowName("Weekend Picks", for: .global(.watchlist))
        for scheme in [ColorScheme.light, .dark] {
            viewer.appearance.theme = scheme == .dark ? .dark : .light
            for size in [CGSize(width: 760, height: 480), CGSize(width: 1240, height: 800)] {
                let label = "\(scheme == .dark ? "dark" : "light")-\(Int(size.width))"
                let window = backgroundFixturePanel(size: size)
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let opaque = await useOpaqueFixtureSurface(window)
                let host = NSHostingView(rootView: MacBrowser(library: library).environment(session)
                    .defaultAppStorage(defaults).macAppearance(viewer.appearance).environment(\.appearsActive, true)
                    .environment(\._accessibilityReduceTransparency, opaque))
                host.sizingOptions = []
                window.contentView = host
                window.orderBack(nil)
                defer { window.close() }
                func capture(_ area: CGRect? = nil) -> NSBitmapImageRep? {
                    host.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    let rect = area ?? host.bounds
                    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
                    host.cacheDisplay(in: rect, to: bitmap)
                    return bitmap
                }
                func rendered(_ topic: String, x: Int, y: Int, matches: (NSColor) -> Bool) async throws -> NSBitmapImageRep {
                    let deadline = ContinuousClock.now + .seconds(5)
                    if topic == "Detail", !opaque, #available(macOS 26, *) {
                        var image: NSBitmapImageRep
                        repeat {
                            host.layoutSubtreeIfNeeded()
                            window.displayIfNeeded()
                            image = try await compositedFixture(window)
                            let scale = image.pixelsWide / Int(size.width)
                            let pixel = try XCTUnwrap(image.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB))
                            if matches(pixel) {
                                try attach(image, name: "\(topic)-\(label)")
                                return image
                            }
                        } while ContinuousClock.now < deadline
                        try attach(image, name: "\(topic)-\(label)")
                        throw AppError.invalidResponse
                    }
                    let rect = CGRect(x: CGFloat(x) - 2, y: (host.isFlipped ? CGFloat(y) : size.height - CGFloat(y)) - 2,
                                      width: 4, height: 4)
                    while ContinuousClock.now < deadline {
                        let sample = try XCTUnwrap(capture(rect))
                        if let color = sample.colorAt(x: sample.pixelsWide / 2, y: sample.pixelsHigh / 2)?.usingColorSpace(.sRGB),
                           matches(color) { break }
                        try await Task.sleep(for: .milliseconds(40))
                    }
                    let image = try XCTUnwrap(capture())
                    try attach(image, name: "\(topic)-\(label)")
                    let scale = image.pixelsWide / Int(size.width)
                    let color = try XCTUnwrap(image.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB))
                    let requests = await listener.requests.map { $0.target.prefix { $0 != "?" } }
                    return try XCTUnwrap(matches(color) ? image : nil, "\(topic) missing artwork; fixture paths: \(requests)")
                }
                let orange: (NSColor) -> Bool = { $0.redComponent > $0.blueComponent + 0.45 }
                let violet: (NSColor) -> Bool = {
                    $0.redComponent > $0.greenComponent + 0.36 && $0.blueComponent > $0.greenComponent + 0.23
                }
                try await waitFor("Library cover had not reached the last card") {
                    guard let image = capture(), let edge = image.colorAt(x: image.pixelsWide - Int(25 * window.backingScaleFactor),
                        y: Int(77 * window.backingScaleFactor))?.usingColorSpace(.sRGB) else { return false }
                    return edge.greenComponent > edge.redComponent + 0.3
                }
                let home = try await rendered("Shelves", x: 278, y: 380, matches: violet)
                let scale = home.pixelsWide / Int(size.width)
                let cardWidth = try assertWholeCards(home, scale: scale) { $0.greenComponent > $0.redComponent + 0.3 }
                let posterPixels = try (210 * scale ..< home.pixelsWide).filter { x in
                    violet(try XCTUnwrap(home.colorAt(x: x, y: 380 * scale)?.usingColorSpace(.sRGB)))
                }
                let posterWidth = CGFloat(try XCTUnwrap(posterPixels.last) - XCTUnwrap(posterPixels.first) + 1) / CGFloat(scale)
                XCTAssertGreaterThan(cardWidth, posterWidth * 1.5, "Libraries should use landscape slots, not poster slots.")
                let user = scheme == .dark ? "u2" : "u1"
                let beforeGrid = await listener.requests.count
                let secondOffset = cardWidth + 20
                try click(window, at: .init(x: 265 + (user == "u2" ? secondOffset : 0), y: size.height - 90))
                _ = try await rendered("Grid", x: 256, y: 120, matches: orange)
                let gridRequests = await listener.requests.dropFirst(beforeGrid)
                XCTAssertTrue(gridRequests.contains {
                    $0.target.hasPrefix("/Users/\(user)/Items?") && $0.target.contains("ParentId=0")
                })
                let requestCount = await listener.requests.count
                try click(window, at: .init(x: 265, y: size.height - 124))
                let deadline = ContinuousClock.now + .seconds(5)
                while !(await listener.requests.dropFirst(requestCount).contains {
                    $0.target.hasPrefix("/Users/\(user)/Items/sun/SpecialFeatures")
                }) {
                    guard ContinuousClock.now < deadline else { return XCTFail("Detail never requested extras") }
                    try await Task.sleep(for: .milliseconds(20))
                }
                let detail = try await rendered("Detail", x: Int(size.width) - 3, y: 70) { color in
                    color.blueComponent > color.redComponent + 0.25 && color.alphaComponent > 0.99
                }
                try assertHeroBlendsIntoPage(detail, size: size, detail: true)
                let background = try XCTUnwrap(detail.colorAt(x: detail.pixelsWide - 20, y: detail.pixelsHigh - 20))
                XCTAssertGreaterThan(background.alphaComponent, 0.99)
                if size.width == 1240 {
                    let credit = try await renderedPoint("Avery Hill", in: host, capture: "Library-Cast-\(label)")
                    viewer.cards.captions.setOverride(scheme == .dark ? .hide : .show, for: .filmography)
                    window.toolbarStyle = .unified
                    window.titleVisibility = .hidden
                    let beforePerson = await listener.requests.count
                    try click(window, at: credit)
                    window.styleMask.insert(.fullSizeContentView)
                    window.titlebarAppearsTransparent = true
                    window.setContentSize(.init(width: 1728, height: 1092))
                    _ = try await renderedPoint("Producer", in: host)
                    let heading = try await renderedPoint("Known for", in: host)
                    let more = try await renderedPoint("More", in: host, wordOnly: true)
                    try await waitFor("First and last credits did not paint") {
                        guard let image = capture() else { return false }
                        let y = Int((host.bounds.height - heading.y + 64) * window.backingScaleFactor)
                        return [278, 1710].allSatisfy { point in
                            guard let color = image.colorAt(x: Int(CGFloat(point) * window.backingScaleFactor), y: y)?
                                .usingColorSpace(.sRGB) else { return false }
                            return point == 278 ? color.greenComponent > color.redComponent + 0.3
                                : color.redComponent > color.blueComponent + 0.3
                        }
                    }
                    let actor = try await compositedFixture(window)
                    try captureControl(actor, name: "Library-Person-\(scheme)-1728")
                    try assertContinuousBrowseBackground(actor, scale: scale)
                    try click(window, at: more)
                    let less = try await renderedPoint("Less", in: host, capture: "Biography-\(scheme)-1728", wordOnly: true)
                    try click(window, at: less)
                    if scheme == .dark {
                        window.setContentSize(.init(width: 760, height: 564))
                        _ = try await renderedPoint("Known for", in: host)
                        let compact = try await compositedFixture(window)
                        try captureControl(compact, name: "Library-Person-dark-760")
                        try assertContinuousBrowseBackground(compact, scale: scale)
                        viewer.appearance.gradientEnabled = false
                        try await waitFor("Solid background did not reach the actor page") {
                            guard let image = capture(),
                                  let top = image.colorAt(x: 240 * scale, y: 100 * scale)?.usingColorSpace(.sRGB),
                                  let bottom = image.colorAt(x: 240 * scale, y: 515 * scale)?.usingColorSpace(.sRGB)
                            else { return false }
                            return abs(top.blueComponent - bottom.blueComponent) < 0.01
                        }
                        try captureControl(await compositedFixture(window), name: "Library-Person-solid-760")
                        viewer.appearance.gradientEnabled = true
                        window.setContentSize(.init(width: 1728, height: 1092))
                    }
                    try click(window, at: await renderedPoint("Known for", in: host))
                    _ = try await renderedPoint("Known for 14", in: host, capture: "Library-Credits-\(scheme)-1728")
                    window.styleMask.remove(.fullSizeContentView)
                    window.setContentSize(size)
                    let lookups = await listener.requests.dropFirst(beforePerson).filter { $0.target.contains("PersonIds=p") }
                    XCTAssertFalse(lookups.isEmpty)
                    XCTAssertTrue(lookups.allSatisfy { $0.target.hasPrefix("/Users/\(user)/Items?") })
                }
                let sidebar = try XCTUnwrap(firstView(NSTableView.self, in: host))
                XCTAssertEqual(sidebar.selectedRowIndexes.count, 1)
                sidebar.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
                let saved = try await rendered("Saved", x: 256, y: 120, matches: violet)
                XCTAssertEqual(sidebar.selectedRow, 2)
                XCTAssertTrue(hasWeekendName(saved, in: host, sidebar: sidebar, scheme: scheme, custom: true))
                sidebar.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
                let frame = try XCTUnwrap(host.superview)
                try await waitFor("Search did not expose a keyboard input") { firstView(NSSearchField.self, in: frame) != nil }
                let field = try XCTUnwrap(firstView(NSSearchField.self, in: frame))
                XCTAssertTrue(window.makeFirstResponder(field))
                let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
                let beforeSearch = await listener.requests.count
                editor.insertText("Midnight", replacementRange: editor.selectedRange())
                let searchDeadline = ContinuousClock.now + .seconds(5)
                while await listener.requests.dropFirst(beforeSearch).filter({ $0.target.contains("searchTerm=Midnight") }).count < 2 {
                    guard ContinuousClock.now < searchDeadline else { return XCTFail("Search did not query both accounts") }
                    try await Task.sleep(for: .milliseconds(20))
                }
                _ = try await rendered("Search", x: 256, y: 100, matches: orange)
                let queries = await listener.requests.dropFirst(beforeSearch).filter { $0.target.contains("searchTerm=Midnight") }
                XCTAssertEqual(Set(queries.map { String($0.target.prefix { $0 != "?" }) }), ["/Users/u1/Items", "/Users/u2/Items"])
            }
        }
        let requests = await listener.requests
        XCTAssertEqual(requests.filter { $0.target.contains("IsFavorite") }.count, 2)
        XCTAssertFalse(requests.contains { $0.target.contains("Limit=18") && $0.target.contains("ParentId=") })
    }

    private func hasWeekendName(_ image: NSBitmapImageRep, in host: NSView, sidebar: NSTableView,
                                scheme: ColorScheme, custom: Bool) -> Bool {
        guard sidebar.selectedRow == 2 else { return false }
        let row = host.convert(sidebar.rect(ofRow: sidebar.selectedRow), from: sidebar)
        let center = Int(host.isFlipped ? row.midY : host.bounds.height - row.midY)
        let label = (center - 8)..<(center + 9)
        let scale = CGFloat(image.pixelsWide) / host.bounds.width
        func ink(_ xs: Range<Int>, _ ys: Range<Int>) -> Bool {
            var count = 0
            for x in xs {
                for y in ys {
                    guard let color = image.colorAt(x: Int(CGFloat(x) * scale), y: Int(CGFloat(y) * scale))?
                        .usingColorSpace(.sRGB) else { return false }
                    if scheme == .light ? color.brightnessComponent < 0.53 : color.brightnessComponent > 0.65 {
                        count += 1
                    }
                }
            }
            return count > 12
        }
        return ink(40..<92, label) && ink(235..<323, 22..<46)
            && ink(108..<133, label) == custom && ink(392..<415, 22..<46) == custom
    }

    func testWatchlistMenuAndHomeNameSurviveRelaunchOnlyForTheirViewer() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        func cover(_ color: Color, symbol: String) throws -> Data {
            try XCTUnwrap(ImageRenderer(content: Rectangle().fill(color.gradient)
                .frame(width: 240, height: 360)
                .overlay { Image(systemName: symbol).font(.system(size: 74)).foregroundStyle(.white) }
            ).nsImage?.tiffRepresentation)
        }
        let covers = try ["coast": cover(.blue, symbol: "water.waves"),
                          "pine": cover(.green, symbol: "tree.fill"), "sun": cover(.orange, symbol: "sun.max.fill")]
        let listener = try LoopbackHTTPServer { request in
            if request.target.contains("IsFavorite") {
                return .json("""
                {"Items":[{"Id":"sun","Type":"Movie","Name":"Summer Light","ImageTags":{"Primary":"sun"}},
                          {"Id":"pine","Type":"Series","Name":"Pine Ridge","ImageTags":{"Primary":"pine"}},
                          {"Id":"coast","Type":"Movie","Name":"Blue Coast","ImageTags":{"Primary":"coast"}}],"TotalRecordCount":3}
                """)
            }
            if request.target.contains("/Images/Primary"),
               let image = covers.first(where: { request.target.contains("/\($0.key)/") }) {
                return .init(headers: ["Content-Type": "image/tiff"], body: image.value)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await listener.stop() }
        let server = MediaServer(id: "saved", name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        func launch() -> MacSession {
            let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore())
            session.restore { store }
            return session
        }
        let original = launch()
        original.choosingServer = true
        try original.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let choice = WatchlistBrowsePreferences(filter: .movies, sort: .init(field: .name, direction: .ascending))
        func exercise(_ session: MacSession, restored: Bool) async throws {
            let library = try XCTUnwrap(session.library)
            let viewer = try XCTUnwrap(session.viewer)
            viewer.appearance.theme = .dark
            viewer.hero.settings.isEnabled = false
            viewer.home.setGlobalRowEnabled(false, for: .watchlist)
            library.loaded = true
            let host = NSHostingView(rootView: MacBrowser(library: library)
                .environment(session).macAppearance(viewer.appearance).environment(\.appearsActive, true)
                .environment(\._accessibilityReduceTransparency, true).environment(\._accessibilityReduceMotion, true))
            host.sizingOptions = []
            let window = backgroundFixturePanel(size: .init(width: 980, height: 570))
            window.styleMask.insert(.resizable)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.setContentSize(.init(width: 980, height: 570))
            window.orderBack(nil)
            defer { window.close() }
            try await waitFor("Missing Watchlist destination") {
                (firstView(NSTableView.self, in: host)?.numberOfRows ?? 0) >= 3
            }
            let sidebar = try XCTUnwrap(firstView(NSTableView.self, in: host))
            sidebar.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
            func rendered(_ name: String, filtered: Bool, custom: Bool) async throws {
                try await waitFor("Watchlist did not settle: \(name)") {
                    guard let frame = try? renderedShelf(host) else { return false }
                    let scale = CGFloat(frame.pixelsWide) / host.bounds.width
                    func pixel(_ x: Int) -> NSColor? {
                        frame.colorAt(x: Int(CGFloat(x) * scale), y: Int(120 * scale))?.usingColorSpace(.sRGB)
                    }
                    guard let first = pixel(256), let second = pixel(430), let third = pixel(610) else { return false }
                    let expected = filtered
                        ? first.blueComponent > first.redComponent + 0.45 &&
                            second.redComponent > second.blueComponent + 0.45 && third.saturationComponent < 0.3
                        : first.redComponent > first.blueComponent + 0.45 &&
                            second.greenComponent > second.redComponent + 0.25 && third.blueComponent > third.redComponent + 0.45
                    return expected && hasWeekendName(frame, in: host, sidebar: sidebar, scheme: .dark, custom: custom)
                }
                try attach(renderedShelf(host), name: "Watchlist-\(name)")
            }
            if restored {
                XCTAssertEqual(viewer.watchlistBrowse.preferences, choice)
                try await rendered("Relaunched", filtered: true, custom: true)
                viewer.home.setHomeRowName("  ", for: .global(.watchlist))
                try await rendered("Reset", filtered: true, custom: false)
                return
            }
            try await rendered("Default", filtered: false, custom: false)
            viewer.home.setHomeRowName("  Weekend Picks  ", for: .global(.watchlist))
            try await rendered("Renamed", filtered: false, custom: true)
            func openMenu() throws {
                let items = try XCTUnwrap(window.toolbar?.visibleItems)
                let item = try XCTUnwrap(items.first { $0.label == "Sort and Filter" },
                                         "Visible toolbar: \(items.map(\.label))")
                let view = try XCTUnwrap(item.view)
                let rect = view.convert(view.bounds, to: nil)
                try queueClick(window, at: .init(x: rect.midX, y: rect.midY))
            }
            try await choose("Name", in: "Sort By", open: openMenu)
            try await waitFor("Watchlist sort didn't change") { library.watchlistBrowse.preferences.sort == choice.sort }
            try await choose("Movies", in: "Filter", open: openMenu)
            try await rendered("Movies", filtered: true, custom: true)
            XCTAssertEqual(WatchlistBrowsePreferencesStore(defaults: defaults).load(), choice)
        }
        try await exercise(original, restored: false)
        let firstID = original.profileID
        original.addProfile(named: "Guest")
        XCTAssertNotEqual(original.profileID, firstID)
        let guest = try XCTUnwrap(original.viewer)
        XCTAssertNil(guest.home.visibility.homeRowName(for: .global(.watchlist)))
        XCTAssertEqual(guest.watchlistBrowse.preferences, .default)
        guest.home.setHomeRowName("Series", for: .global(.watchlist))
        guest.watchlistBrowse.preferences.filter = .shows
        original.select(profile: firstID)
        original.library?.deactivate()
        let restored = launch()
        defer { restored.library?.deactivate() }
        try await exercise(restored, restored: true)
        restored.select(profile: guest.profileID)
        XCTAssertEqual(restored.viewer?.watchlistBrowse.preferences.filter, .shows)
        XCTAssertEqual(restored.viewer?.home.visibility.homeRowName(for: .global(.watchlist)), "Series")
        restored.select(profile: firstID)
        XCTAssertNil(restored.viewer?.home.visibility.homeRowName(for: .global(.watchlist)))
        XCTAssertEqual(restored.viewer?.watchlistBrowse.preferences, choice)
        let requests = await listener.requests
        XCTAssertEqual(requests.filter { $0.target.contains("IsFavorite") }.count, 2)
    }

    func testLiveGuideTunesSecondaryServerAndImportedPlaylistWithoutChangingAccounts() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            let urls = try IPTVCatalogStorage.catalogs(in: directory)
            let ids = Set(urls.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) })
            let deadline = ContinuousClock.now + .seconds(5)
            while !urls.isEmpty {
                try IPTVCatalogStorage.removeUnreferenced(urls, retaining: [], removed: ids, retryAfterClose: {})
                if try IPTVCatalogStorage.catalogs(in: directory).isEmpty { break }
                guard ContinuousClock.now < deadline else { return XCTFail("Playlist database is still in use") }
                try await Task.sleep(for: .milliseconds(20))
            }
            try FileManager.default.removeItem(at: directory)
        }
        func fixture(_ name: String, _ ext: String) throws -> Data {
            try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext)))
        }
        let media = try fixture("iptv", "ts")
        let initialization = try fixture("iptv-init", "mp4")
        let segment = try fixture("iptv-segment-0", "m4s")
        let logo = try XCTUnwrap(ImageRenderer(content: Rectangle().fill(.green.gradient).overlay {
            Image(systemName: "mountain.2.fill").font(.largeTitle).foregroundStyle(.white)
        }.frame(width: 160, height: 80)).nsImage?.tiffRepresentation)
        let now = Date()
        let guide = """
        {"Items":[{"Id":"a","ChannelId":"123","Name":"At the shoreline",
        "StartDate":"\(now.addingTimeInterval(-600).ISO8601Format())","EndDate":"\(now.addingTimeInterval(1200).ISO8601Format())"},
        {"Id":"b","ChannelId":"123","Name":"Life under the ice",
        "StartDate":"\(now.addingTimeInterval(1200).ISO8601Format())","EndDate":"\(now.addingTimeInterval(3000).ISO8601Format())"}]}
        """
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            let family = request.target.contains("UserId=family")
            switch path {
            case "/LiveTv/Info": return .json(#"{"IsEnabled":true}"#)
            case "/LiveTv/Channels":
                let channel = family ? "Nature" : "Cinema"
                return .json(#"{"Items":[{"Id":"123","Name":"\#(channel)","ChannelNumber":"7","ImageTags":{"Primary":"\#(channel)"}},{"Id":"456","Name":"Radio","ChannelType":"Radio","ChannelNumber":"12"}]}"#)
            case "/Items/123/Images/Primary" where request.target.contains("tag=Nature"):
                return .init(headers: ["Content-Type": "image/tiff"], body: logo)
            case "/LiveTv/Programs": return .json(family ? guide : #"{"Items":[]}"#)
            case "/Items/123/PlaybackInfo" where family:
                return .json(#"{"PlaySessionId":"watch","MediaSources":[{"Id":"station","LiveStreamId":"family-live","Container":"ts","SupportsDirectStream":true}]}"#)
            case "/Videos/123/stream.ts" where request.target.contains("LiveStreamId=family-live"), "/playlist.ts":
                return .init(headers: ["Content-Type": "video/mp2t"], body: media, liveDuration: .seconds(12))
            case "/coast.m3u8", "/opaque":
                let playlist = """
                #EXTM3U
                #EXT-X-VERSION:7
                #EXT-X-TARGETDURATION:12
                #EXT-X-MEDIA-SEQUENCE:0
                #EXT-X-MAP:URI="init.mp4"
                #EXTINF:12,
                coast.m4s
                #EXT-X-ENDLIST

                """
                return .init(headers: ["Content-Type": "application/vnd.apple.mpegurl"], body: Data(playlist.utf8))
            case "/init.mp4", "/coast.m4s":
                return MacPlaybackTests.mediaResponse(request, media: path == "/init.mp4" ? initialization : segment,
                                                      type: "video/mp4", etag: "\"\(path)\"")
            case "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped",
                 "/LiveStreams/Close", "/Videos/ActiveEncodings": return .init(status: 204)
            default: return .init(status: 404)
            }
        }
        addTeardownBlock { await listener.stop() }
        let address = try await listener.start()
        let file = directory.appendingPathComponent("local.m3u")
        let lineup = """
        #EXTM3U
        #EXTINF:-1,Coastline
        \(address.appendingPathComponent("playlist.ts").absoluteString)
        #EXTINF:-1,Harbour
        \(address.appendingPathComponent("coast.m3u8").absoluteString)
        #EXTINF:-1,Island
        \(address.appendingPathComponent("opaque").absoluteString)

        """
        try Data(lineup.utf8).write(to: file)
        let credential = try IPTVCredential(mode: .file, address: XCTUnwrap(URL(string: "https://imported-playlist.invalid")))
        let login = try await IPTVProvider.importFile(file, credential: credential, name: "Local channels",
                                                      deviceID: "test", cacheDirectory: directory)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let storage = InMemorySecureStore()
        let session = MacSession(defaults: defaults, initialVolume: 0, playlistDirectory: directory,
                                 liveTVStorage: storage)
        session.restore { store }
        session.choosingServer = true
        try session.connect(login)
        for id in ["family", "cinema"] {
            let server = MediaServer(id: id, name: id.capitalized, baseURL: address, provider: .jellyfin)
            session.choosingServer = true
            try session.connect(UserSession(server: server, userID: id, userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        }
        let root = try XCTUnwrap(session.library)
        defer { session.closePlayer(); root.deactivate() }
        let viewer = try XCTUnwrap(session.viewer)
        viewer.hero.settings.isEnabled = false
        root.home.setGlobalRowEnabled(false, for: .watchlist)
        root.loaded = true
        let family = try XCTUnwrap(root.additional.first { $0.account.userID == "family" })
        let playlist = try XCTUnwrap(root.additional.first { $0.provider.kind == .iptv })
        try viewer.liveTVSuppression.setSuppressed(true, accountID: family.account.id)
        await root.discoverLiveTV()
        XCTAssertEqual(root.liveTVAccounts.map(\.account.id), [root.account.id, playlist.account.id])
        XCTAssertFalse(try viewer.liveTVSources.load().servers.contains { $0.accountID == family.account.id })
        try root.showLiveTV(true, on: family)
        await root.discoverLiveTV()
        let choices = MacHome.choices(for: root)
        let sections = root.home.visibility.rowSections(choices: choices)
        XCTAssertTrue(sections.disabled.contains(.liveTV))
        let change = try XCTUnwrap(OrderedVisibilityList.applying(.show, to: .liveTV, in: sections))
        root.home.applyRows(change.sections, choices: choices)
        let catalog = root.liveCatalog
        let model = catalog.model
        let update = try XCTUnwrap(MacLiveGuideLifecycle.request(for: root, session: session, phase: .active))
        XCTAssertEqual(update.authorizations, [playlist.account.id: playlist.liveAuthorizationID])
        XCTAssertNil(MacLiveGuideLifecycle.request(for: root, session: session, phase: .inactive))
        await catalog.loadHome()
        let retained = catalog.snapshot
        let started = expectation(description: "Guide updater entered its initial wait")
        let updating = Task { @MainActor in
            started.fulfill()
            await catalog.updateSavedGuides(update)
        }
        await fulfillment(of: [started], timeout: 5)
        catalog.setViewSetting(\.guideUpdateInterval, to: .off)
        XCTAssertNil(MacLiveGuideLifecycle.request(for: root, session: session, phase: .active))
        updating.cancel()
        await updating.value
        XCTAssertEqual(catalog.snapshot, retained)
        catalog.setViewSetting(\.guideUpdateInterval, to: .hourly)
        XCTAssertNotEqual(MacLiveGuideLifecycle.request(for: root, session: session, phase: .active), update)
        let nature = try XCTUnwrap(catalog.snapshot.channels.first { $0.name == "Nature" })
        let logoURL = try XCTUnwrap(nature.logoURL)
        let cinema = try XCTUnwrap(catalog.snapshot.channels.first { $0.name == "Cinema" })
        XCTAssertNotEqual(nature.route.channelID, cinema.route.channelID)
        XCTAssertTrue(try catalog.resolve(nature.route).0 === family)
        XCTAssertTrue(try catalog.resolve(cinema.route).0 === root)
        XCTAssertEqual(catalog.snapshot.channels.count, 7)
        model.toggleFavorite(nature.route.channelID)
        XCTAssertEqual(catalog.snapshot.channels.first, nature)
        let station = try XCTUnwrap(model.channel(id: nature.route.channelID))
        XCTAssertTrue(model.hideChannel(station))
        XCTAssertThrowsError(try catalog.resolve(nature.route))
        XCTAssertFalse(catalog.snapshot.channels.contains(nature))
        XCTAssertTrue(catalog.snapshot.channels.contains(cinema))
        XCTAssertTrue(model.showChannel(station.id))
        XCTAssertEqual(try viewer.liveTVPreferences.load().favoriteIDs, [station.id])
        XCTAssertTrue(try MacViewer(profileID: "other", defaults: defaults).liveTVPreferences.load().favoriteIDs.isEmpty)
        XCTAssertTrue(model.recentChannelIDs.isEmpty)
        let homeRevision = root.revision
        for (owner, name, scheme, size) in [
            (family, "Nature", ColorScheme.light, CGSize(width: 760, height: 480)),
            (playlist, "Coastline", ColorScheme.dark, CGSize(width: 1240, height: 800)),
            (playlist, "Harbour", ColorScheme.dark, CGSize(width: 760, height: 480)),
            (playlist, "Island", ColorScheme.light, CGSize(width: 1240, height: 800))
        ] {
            session.liveBuffer = owner === family ? .tenSeconds : .automatic
            let label = "\(scheme == .light ? "light" : "dark")-\(Int(size.width))"
            viewer.appearance.theme = scheme == .light ? .light : .dark
            let host = NSHostingView(rootView: MacBrowser(library: root)
                .modifier(MacLiveGuideLifecycle(library: root))
                .environment(session).macAppearance(viewer.appearance))
            host.sizingOptions = []
            let window = keyboardFixtureWindow(size: size)
            window.contentView = host
            window.orderBack(nil)
            window.makeKey()
            defer {
                window.contentView = nil
                window.close()
            }
            try await waitFor("Live TV discovery did not publish all three sources") { root.liveTVAccounts.count == 3 }
            try await waitFor("Home did not populate live channels") { catalog.snapshot.channels.first?.id.channelID == station.id }
            try await waitFor("Home did not load the channel logo") {
                root.artwork.cached(logoURL, maxPixels: 320) != nil
            }
            host.layoutSubtreeIfNeeded()
            let home = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: home)
            try attach(home, name: "LiveHome-\(label)")
            let sidebar = try XCTUnwrap(firstView(NSTableView.self, in: host))
            try await waitFor("Missing Live TV accounts in the sidebar") { sidebar.numberOfRows >= 6 }
            let index = try XCTUnwrap(root.liveTVAccounts.firstIndex { $0 === owner })
            let row = sidebar.numberOfRows - root.liveTVAccounts.count + index
            let before = await listener.requests.count
            func channelTable(in view: NSView) -> NSTableView? {
                if let table = view as? NSTableView, table !== sidebar { return table }
                for child in view.subviews {
                    if let table = channelTable(in: child) { return table }
                }
                return nil
            }
            func clickChannelControl(_ table: NSTableView, inset: CGFloat) throws {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let row = try XCTUnwrap(table.rowView(atRow: 1, makeIfNecessary: false))
                let point = CGPoint(x: row.bounds.maxX - inset, y: row.bounds.midY)
                let location = row.convert(point, to: table)
                XCTAssertEqual(table.row(at: location), 1)
                XCTAssertTrue(table.visibleRect.contains(location))
                try queueClick(window, at: row.convert(point, to: nil))
            }
            func search(_ value: String, in table: NSTableView, empty: Bool = false, rows: Int = 2) async throws {
                let frame = try XCTUnwrap(host.superview)
                try await waitFor("Missing channel search") { firstView(NSSearchField.self, in: frame) != nil }
                let field = try XCTUnwrap(firstView(NSSearchField.self, in: frame))
                XCTAssertTrue(window.makeFirstResponder(field))
                let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
                editor.selectAll(nil)
                if value.isEmpty { editor.deleteBackward(nil) }
                else { editor.insertText(value, replacementRange: editor.selectedRange()) }
                try await waitFor("Channel search did not update the filtered list") {
                    table.numberOfRows == rows && (table.rect(ofRow: 1).height <= 32) == empty
                }
            }
            func selectFilter(_ title: String, rows: Int) async throws {
                let table = try XCTUnwrap(channelTable(in: host))
                let header = try XCTUnwrap(table.rowView(atRow: 0, makeIfNecessary: false))
                let menu = try XCTUnwrap(firstView(NSPopUpButton.self, in: header))
                try await choose(title) { menu.performClick(nil) }
                try await waitFor("The guide did not update its filter to \(title)") {
                    host.layoutSubtreeIfNeeded()
                    return table.numberOfRows == rows
                }
            }
            if owner === family {
                sidebar.selectRowIndexes(IndexSet(integer: row - 1), byExtendingSelection: false)
                try await waitFor("Primary channels did not load") { channelTable(in: host)?.numberOfRows == 3 }
            }
            sidebar.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            try await waitFor("The selected lineup did not load") {
                host.layoutSubtreeIfNeeded()
                return channelTable(in: host)?.numberOfRows == (owner === family ? 3 : 4)
            }
            if owner === family {
                let deadline = ContinuousClock.now + .seconds(5)
                while await !listener.requests.contains(where: { $0.target.hasPrefix("/LiveTv/Programs?") && $0.target.contains("UserId=family") }) {
                    guard ContinuousClock.now < deadline else { return XCTFail("Missing guide request") }
                    try await Task.sleep(for: .milliseconds(20))
                }
                try await waitFor("The guide did not render both programmes") {
                    host.layoutSubtreeIfNeeded()
                    guard let table = channelTable(in: host), table.numberOfRows == 3 else { return false }
                    return table.rect(ofRow: 1).height > table.rect(ofRow: 2).height
                }
                let initial = await listener.requests.count
                let discovered = await listener.requests.filter { $0.target.hasPrefix("/LiveTv/Channels?") }
                XCTAssertEqual(discovered.count, 2, "Each account's discovery already returned its lineup")
                let refresh = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15))
                XCTAssertTrue(window.performKeyEquivalent(with: refresh))
                let refreshed = ContinuousClock.now + .seconds(5)
                while await !listener.requests.dropFirst(initial).contains(where: {
                    $0.target.hasPrefix("/LiveTv/Programs?") && $0.target.contains("UserId=family")
                }) {
                    guard ContinuousClock.now < refreshed else { return XCTFail("Same-ID refresh missed guide update") }
                    try await Task.sleep(for: .milliseconds(20))
                }
                let refreshedRequests = await listener.requests.dropFirst(initial)
                XCTAssertTrue(refreshedRequests.contains { $0.target == "/LiveTv/Info" })
                XCTAssertEqual(refreshedRequests.filter { $0.target.hasPrefix("/LiveTv/Channels?") }.count, 1,
                               "A forced guide refresh should fetch exactly one fresh lineup")
                try await waitFor("Refresh lost listings") {
                    host.layoutSubtreeIfNeeded()
                    guard let table = channelTable(in: host), table.numberOfRows == 3 else { return false }
                    return table.rect(ofRow: 1).height > table.rect(ofRow: 2).height
                }
                let table = try XCTUnwrap(channelTable(in: host))
                try await search("cinema", in: table, empty: true)
                try await search("nature", in: table)
                XCTAssertTrue(model.query.isEmpty)
                XCTAssertNil(model.configuredSourceID)
                try await search("", in: table, rows: 3)
            } else if name != "Coastline" {
                try await search(name.lowercased(), in: XCTUnwrap(channelTable(in: host)))
            }
            let browsing = await listener.requests.dropFirst(before)
            XCTAssertFalse(browsing.contains {
                $0.target.contains("PlaybackInfo") || $0.target.contains(".ts") || $0.target.contains(".m3u8") || $0.target.hasPrefix("/opaque")
            })
            _ = try await renderedPoint(name, in: host)
            window.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try attach(bitmap, name: "LiveGuide-\(label)")
            let table = try XCTUnwrap(channelTable(in: host))
            let channel = table.rect(ofRow: 1)
            if owner === family {
                XCTAssertTrue(model.recentChannelIDs.isEmpty)
                let star = CGPoint(x: host.bounds.width - MacPageLayout.inset - 38, y: table.convert(channel, to: nil).midY)
                try click(window, at: star)
                try await waitFor("Star did not remove the favorite") { !model.favoriteIDs.contains(station.id) }
                XCTAssertNil(session.player)
                XCTAssertFalse(session.busy)
                try click(window, at: star)
                try await waitFor("Star did not restore the favorite") { model.favoriteIDs.contains(station.id) }
                try await selectFilter("Favorites", rows: 2)
                try await waitFor("Favorites lost the selected station's guide") {
                    table.rect(ofRow: 1).height >= channel.height
                }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try attach(bitmap, name: "LiveFavorites-\(label)")
                let favoriteRow = try XCTUnwrap(table.rowView(atRow: 1, makeIfNecessary: false))
                let actions = try XCTUnwrap(firstView(NSPopUpButton.self, in: favoriteRow))
                try await choose("Hide channel", inspect: { menu in
                    XCTAssertEqual(menu.item(withTitle: "Watch this channel")?.isEnabled, true)
                    XCTAssertEqual(menu.item(withTitle: "Remove from Favorites")?.isEnabled, true)
                }) { actions.performClick(nil) }
                try await waitFor("Hide Channel did not remove the station") {
                    model.hiddenChannelIDs.contains(station.id) && table.rect(ofRow: 1).height < channel.height
                }
                let hiddenStart = await listener.requests.count
                try await selectFilter("Recent", rows: 2)
                try await waitFor("Unwatched channels appeared in Recent") { table.rect(ofRow: 1).height < channel.height }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try attach(bitmap, name: "LiveRecent-\(label)")
                try await selectFilter("Hidden", rows: 2)
                try await waitFor("The hidden station did not expose Show Channel") {
                    host.layoutSubtreeIfNeeded()
                    return table.rect(ofRow: 1).height > 32
                }
                try await search("radio", in: table, empty: true)
                try await search("", in: table)
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try attach(bitmap, name: "LiveHidden-\(label)")
                let hiddenRequests = await listener.requests.dropFirst(hiddenStart)
                XCTAssertFalse(hiddenRequests.contains { $0.target.hasPrefix("/LiveTv/Programs?") })
                try clickChannelControl(table, inset: MacPageLayout.inset + 42)
                try await waitFor("Show Channel did not restore the station") { !model.hiddenChannelIDs.contains(station.id) }
                try await selectFilter("All channels", rows: 3)
                let edited = await listener.requests.dropFirst(before)
                XCTAssertFalse(edited.contains { $0.target.contains("PlaybackInfo") })
                sidebar.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                try await waitFor("Returning to Home did not dismiss the guide") { channelTable(in: host) == nil }
                host.layoutSubtreeIfNeeded()
                try click(window, at: host.convert(.init(x: 320, y: host.isFlipped ? 115 : host.bounds.height - 115), to: nil))
            } else if name == "Coastline" {
                XCTAssertTrue(window.makeFirstResponder(table))
                table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
                await Task.yield()
                XCTAssertEqual(table.selectedRow, 1)
                XCTAssertFalse(session.busy)
                XCTAssertNil(session.player)
                let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
                window.sendEvent(enter)
            } else {
                try click(window, at: table.convert(CGPoint(x: channel.midX, y: channel.midY), to: nil))
            }
            try await waitFor("Activating a live channel did not open the player") { session.player != nil || session.failure != nil }
            let player = try XCTUnwrap(session.player)
            XCTAssertTrue(player.isLive)
            XCTAssertEqual(player.liveBuffer, owner === family ? .tenSeconds : .automatic)
            XCTAssertEqual(player.title, name)
            XCTAssertEqual(player.engine.volume, 0)
            XCTAssertTrue(session.library === root)
            guard case .authenticatedHTTP(let locator) = player.request?.playbackSource else { return XCTFail("Missing live locator") }
            XCTAssertEqual(locator.accountID, owner.account.id)
            XCTAssertEqual(locator.credentialRevision, owner.account.credentialRevision)
            try await render("LivePlayer-\(label)", size: size, scheme: scheme, beforeCapture: {
                try await self.waitFor("Live stream did not present a frame") {
                    player.engine.hasFirstFrameReadyForDisplay && player.state == .playing
                }
                let first = player.engine.currentTime
                try await self.waitFor("Live stream did not advance beyond its initial timestamp") {
                    player.engine.playbackPhase == .playing && player.engine.currentTime >= first + 1
                }
                XCTAssertNil(player.seek(3))
                XCTAssertEqual(catalog.snapshot.recentChannels.first?.name, name)
                XCTAssertEqual(catalog.snapshot.recentChannels.first?.route.accountID, owner.account.id)
                let view = try XCTUnwrap(self.bitmapWindow.contentView)
                @MainActor func hasTimeline(_ view: NSView) -> Bool {
                    view.accessibilityIdentifier() == "playback-position" || view.subviews.contains(where: hasTimeline)
                }
                XCTAssertFalse(hasTimeline(view))
            }) { MacPlayerView(player: player, close: session.closePlayer) }
            session.closePlayer()
            await player.stop()?.value
            let requests = await listener.requests.dropFirst(before).map(\.target)
            if owner === family {
                XCTAssertTrue(requests.contains { $0.hasPrefix("/Videos/123/stream.ts") })
                XCTAssertEqual(requests.filter { $0.hasPrefix("/LiveStreams/Close?") && $0.contains("family-live") }.count, 1)
                XCTAssertEqual(requests.filter { $0.hasPrefix("/Sessions/Playing/Stopped") }.count, 1)
                sidebar.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                try await waitFor("Guide did not return after Home playback") { channelTable(in: host)?.numberOfRows == 3 }
                let recent = try XCTUnwrap(channelTable(in: host))
                try await search("radio", in: recent)
                try await selectFilter("Recent", rows: 2)
                try await waitFor("Unwatched radio station appeared in Recent") { recent.rect(ofRow: 1).height <= 32 }
                try await search("", in: recent)
                try await waitFor("Missing recently viewed station") { recent.rect(ofRow: 1).height >= channel.height }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try attach(bitmap, name: "LiveWatched-\(label)")
                let start = await listener.requests.count
                try clickChannelControl(recent, inset: MacPageLayout.inset + 68)
                try await waitFor("Recent did not reopen the managed channel") { session.player != nil || session.failure != nil }
                let reopened = try XCTUnwrap(session.player)
                XCTAssertEqual(reopened.engine.volume, 0)
                XCTAssertEqual(reopened.title, name)
                let external = MacViewer(profileID: viewer.profileID, defaults: defaults, liveTVStorage: storage)
                var config = try external.liveTVSources.load()
                let familyIndex = try XCTUnwrap(config.servers.firstIndex { $0.accountID == family.account.id })
                config.servers.append(.init(name: "Cinema", accountID: root.account.id, isEnabled: false))
                try await render("LiveReopened-\(label)", size: size, scheme: scheme, beforeCapture: {
                    try await self.waitFor("Recent did not present video") {
                        reopened.engine.hasFirstFrameReadyForDisplay && reopened.state == .playing
                    }
                    try external.liveTVSources.save(config)
                    try await self.waitFor("The other account was not disabled") { root.liveTVHidden }
                    XCTAssertTrue(session.player === reopened)
                    XCTAssertTrue(try catalog.resolve(nature.route).0 === family)
                    XCTAssertThrowsError(try catalog.resolve(cinema.route))
                    let time = reopened.engine.currentTime
                    try await self.waitFor("Unrelated account change interrupted playback") { reopened.engine.currentTime > time + 0.25 }
                }) { MacPlayerView(player: reopened, close: session.closePlayer) }
                config.servers[familyIndex].isEnabled = false
                try external.liveTVSources.save(config)
                try await waitFor("Revoking the active source left playback open") { session.player == nil }
                XCTAssertNotNil(session.failure)
                XCTAssertThrowsError(try catalog.resolve(nature.route))
                XCTAssertFalse(catalog.snapshot.channels.contains { $0.route.accountID == family.account.id })
                await reopened.stop()?.value
                let closed = await listener.requests.dropFirst(start).map(\.target)
                for path in ["/Sessions/Playing/Stopped", "/LiveStreams/Close?", "/Videos/ActiveEncodings"] {
                    XCTAssertEqual(closed.filter { $0.hasPrefix(path) }.count, 1, path)
                }
                session.failure = nil
                config.servers[config.servers.count - 1].isEnabled = true
                config.servers[familyIndex].isEnabled = true
                try external.liveTVSources.save(config)
                try await waitFor("Re-enabled source did not return") { root.liveTVAccounts.count == 3 }
                XCTAssertThrowsError(try catalog.resolve(nature.route))
            } else {
                if name == "Coastline" {
                    XCTAssertTrue(requests.contains { $0.hasPrefix("/playlist.ts") })
                } else {
                    for path in [name == "Island" ? "/opaque" : "/coast.m3u8", "/init.mp4", "/coast.m4s"] {
                        XCTAssertTrue(requests.contains { $0.hasPrefix(path) }, "Missing \(path)")
                    }
                }
                XCTAssertFalse(requests.contains { $0.contains("PlaybackInfo") })
            }
            sidebar.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            try await waitFor("Closing the channel page did not retire its guide") { channelTable(in: host) == nil }
        }
        XCTAssertEqual(root.revision, homeRevision, "Live sessions do not change ordinary watch history")
        XCTAssertEqual(catalog.snapshot.recentChannels.map(\.name), ["Island", "Harbour", "Coastline"])
        XCTAssertEqual(try viewer.liveTVPreferences.load().recentChannelIDs, model.recentChannelIDs)
        let radio = try XCTUnwrap(catalog.snapshot.channels.first { $0.name == "Radio" && $0.route.accountID == family.account.id })
        XCTAssertTrue(model.hideChannel(try XCTUnwrap(model.channel(id: radio.route.channelID))))
        let restored = MacSession(defaults: defaults, initialVolume: 0, playlistDirectory: directory, liveTVStorage: storage)
        restored.restore { store }
        let restoredRoot = try XCTUnwrap(restored.library)
        defer { restoredRoot.deactivate() }
        await restoredRoot.discoverLiveTV()
        await restoredRoot.liveCatalog.loadHome()
        XCTAssertTrue(restoredRoot.home.visibility.rowSections(choices: MacHome.choices(for: restoredRoot)).enabled.contains(.liveTV))
        XCTAssertEqual(restoredRoot.liveCatalog.snapshot.channels.first?.route.channelID, station.id)
        XCTAssertEqual(restoredRoot.liveCatalog.snapshot.recentChannels.map(\.name), ["Island", "Harbour", "Coastline"])
        XCTAssertFalse(restoredRoot.liveCatalog.snapshot.channels.contains { $0.route.channelID == radio.route.channelID })
        XCTAssertTrue(restoredRoot.liveCatalog.model.hiddenChannelIDs.contains(radio.route.channelID))
        XCTAssertThrowsError(try restoredRoot.liveCatalog.resolve(nature.route), "An old activation cannot tune after restoration")
        let restoredPlaylist = try XCTUnwrap(restoredRoot.additional.first { $0.provider.kind == .iptv })
        await (restoredPlaylist.provider as? any ProviderTeardown)?.teardown()
        try root.showLiveTV(false, on: family)
        XCTAssertFalse(root.liveTVAccounts.contains { $0 === family })
        XCTAssertFalse(catalog.snapshot.channels.contains(nature))
        XCTAssertThrowsError(try catalog.resolve(nature.route))
        XCTAssertTrue(try viewer.hiddenLiveTVAccounts().contains(family.account.id))
        viewer.appearance.theme = .light
        try await render("LiveSources-light-760", size: CGSize(width: 760, height: 580), scheme: .light) {
            MacPlaybackSettings(session: session, page: .liveTV)
        }
        try root.showLiveTV(true, on: family)
        await root.discoverLiveTV()
        XCTAssertTrue(root.liveTVAccounts.contains { $0 === family })
        await catalog.loadHome()
        let replacement = try XCTUnwrap(catalog.snapshot.channels.first { $0.name == "Nature" })
        XCTAssertThrowsError(try catalog.resolve(nature.route))
        XCTAssertTrue(try catalog.resolve(replacement.route).0 === family)
        let beforeMultiview = await listener.requests.count
        let revisionBeforeMultiview = root.revision
        try await checkSimultaneousLiveSources(session: session, root: root, server: family, playlist: playlist)
        let multiview = await listener.requests.dropFirst(beforeMultiview).map(\.target)
        XCTAssertTrue(multiview.contains { $0.hasPrefix("/playlist.ts") })
        XCTAssertTrue(multiview.contains { $0.hasPrefix("/Videos/123/stream.ts") })
        XCTAssertEqual(multiview.filter { $0.hasPrefix("/LiveStreams/Close?") && $0.contains("family-live") }.count, 1)
        XCTAssertEqual(root.revision, revisionBeforeMultiview, "Multiview must not change ordinary watch history")
        viewer.appearance.theme = .dark
        try await render("LiveBuffer-dark-760", size: CGSize(width: 760, height: 580), scheme: .dark) {
            MacPlaybackSettings(session: session, page: .liveTV)
        }
        try store.remove(id: family.account.id)
        session.tune(replacement.route)
        XCTAssertNil(session.player)
        XCTAssertNotNil(session.failure)
        XCTAssertFalse(session.busy)
        await (playlist.provider as? any ProviderTeardown)?.teardown()
    }

    private func checkSimultaneousLiveSources(session: MacSession, root: MacLibrary,
                                              server: MacLibrary, playlist: MacLibrary) async throws {
        let channels = root.liveCatalog.snapshot.channels
        let primary = try XCTUnwrap(channels.first { $0.name == "Nature" && $0.route.accountID == server.account.id })
        let side = try XCTUnwrap(channels.first { $0.name == "Coastline" && $0.route.accountID == playlist.account.id })
        session.liveBuffer = .tenSeconds
        session.tune(primary.route)
        defer { session.cancelPreparation(); session.closePlayer() }
        try await waitFor("Jellyfin did not tune") { session.livePlayback != nil || session.failure != nil }
        let live = try XCTUnwrap(session.livePlayback)
        let first = try XCTUnwrap(session.player)
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        window.contentView = NSHostingView(rootView: MacLiveWorkspace(playback: live).environment(session))
        window.orderBack(nil)
        defer { window.close() }
        try await waitFor("Jellyfin did not present") { first.engine.hasFirstFrameReadyForDisplay && first.state == .playing }
        XCTAssertTrue(live.coordinator.begin())
        live.choose(side.route, replacing: nil)
        try await waitFor("IPTV did not join the playing server") {
            live.players.count == 2 && live.coordinator.panes.last?.hasPresentedFrame == true
        }
        let pane = try XCTUnwrap(live.coordinator.panes.last)
        let stream = try XCTUnwrap(pane.preparation.current)
        let second = try XCTUnwrap(live.players[stream.id])
        XCTAssertFalse(first === second)
        for (player, owner) in [(first, server), (second, playlist)] {
            guard case .authenticatedHTTP(let source) = player.request?.playbackSource else {
                return XCTFail("Missing source-qualified live stream")
            }
            XCTAssertEqual(source.accountID, owner.account.id)
            XCTAssertEqual(source.credentialRevision, owner.account.credentialRevision)
            XCTAssertEqual(player.engine.volume, 0)
        }
        let start = (first.engine.currentTime, second.engine.currentTime)
        try await waitFor("Both live pictures must advance in the same interval") {
            first.engine.currentTime > start.0 + 1 && second.engine.currentTime > start.1 + 1 &&
                first.engine.playbackPhase == .playing && second.engine.playbackPhase == .playing
        }
        live.coordinator.selectAudio(pane.id)
        try await waitFor("Playlist did not take playback control") { session.player === second }
        XCTAssertEqual(first.engine.volume, 0)
        XCTAssertEqual(second.engine.volume, 0)
        live.exit()
        await live.coordinator.pendingCleanup().value
        XCTAssertEqual(first.engine.state, .idle)
        XCTAssertTrue(session.library === root && session.player === second)
        let position = second.engine.currentTime
        try await waitFor("Exiting Multiview interrupted IPTV") { second.engine.currentTime > position + 0.25 }
        session.closePlayer()
        await live.coordinator.pendingCleanup().value
        XCTAssertTrue(live.players.isEmpty)
        XCTAssertEqual(second.engine.state, .idle)
    }

    func testHomeLivePreviewShowsReadySourceBeforeSlowFirstSourceAndRestoresOrder() async throws {
        try await checkHeldHomePreview(.finish)
    }

    func testHomeLivePreviewKeepsTwoUsersOnOneServerDistinct() async throws {
        try await checkHeldHomePreview(.sameServer)
    }

    func testHomeLivePreviewDiscardsRevokedSourceAfterReenrollment() async throws {
        try await checkHeldHomePreview(.revoke)
    }

    func testCancelledHomeLivePreviewPreservesPublishedChannels() async throws {
        try await checkHeldHomePreview(.cancel)
    }

    func testHomeLivePreviewDoesNotOverwriteNewerGuide() async throws {
        try await checkHeldHomePreview(.guide)
    }

    private enum PreviewCompletion { case finish, sameServer, revoke, cancel, guide }

    private func checkHeldHomePreview(_ completion: PreviewCompletion) async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = AsyncStream.makeStream(of: Void.self)
        let waiting = expectation(description: "First lineup held")
        let readyLineup = LoopbackHTTPServer.Response.json(#"{"Items":[{"Id":"123","Name":"Second","ChannelNumber":"2"}]}"#)
        let listener = try LoopbackHTTPServer { request in
            guard request.target.hasPrefix("/LiveTv/Channels") else { return .init(status: 404) }
            if request.target.contains("UserId=second") { return readyLineup }
            waiting.fulfill()
            for await _ in gate.stream { break }
            return .json(#"{"Items":[{"Id":"123","Name":"First","ChannelNumber":"1"}]}"#)
        }
        let other = try LoopbackHTTPServer { request in
            if request.target == "/LiveTv/Info" { return .json(#"{"IsEnabled":true}"#) }
            guard request.target.hasPrefix("/LiveTv/Channels") else { return .init(status: 404) }
            return readyLineup
        }
        addTeardownBlock { gate.continuation.finish(); await listener.stop(); await other.stop() }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let viewer = MacViewer(profileID: "viewer", defaults: defaults, liveTVStorage: InMemorySecureStore())
        func account(_ id: String, _ address: URL) throws -> Account {
            let serverID = completion == .sameServer ? "shared" : id
            let server = MediaServer(id: serverID, name: serverID, baseURL: address, provider: .jellyfin)
            return try store.registerAuthenticatedSession(.init(server: server, userID: id, userName: id,
                                                                 deviceID: "test", accessToken: "fixture")).account
        }
        let address = try await listener.start()
        let first = try MacLibrary(account: account("first", address), store: store, profileID: viewer.profileID, viewer: viewer)
        defer { first.deactivate() }
        let otherAddress = completion == .sameServer ? address : try await other.start()
        let otherAccount = try account("second", otherAddress)
        first.include([otherAccount], store: store, profileID: viewer.profileID, localState: nil)
        let second = try XCTUnwrap(first.additional.first)
        first.liveTV = .init(status: .available, channelCount: 1)
        if completion == .finish {
            await second.discoverLiveTV()
            XCTAssertEqual(second.livePreview?.channels.map(\.name), ["Second"])
        } else {
            second.liveTV = .init(status: .available, channelCount: 1)
        }
        XCTAssertEqual(first.liveTVAccounts.map(\.account.userID), ["first", "second"])
        let catalog = first.liveCatalog
        let loading = Task { await catalog.loadHome() }
        defer { loading.cancel(); gate.continuation.finish() }
        await fulfillment(of: [waiting], timeout: 5)
        try await waitFor("A ready channel was blocked by the first server") {
            catalog.snapshot.channels.map(\.name) == ["Second"]
        }
        XCTAssertTrue(catalog.loading, "First server must still be pending")
        XCTAssertFalse(catalog.failed, "First server should still be connected")
        let ready = try XCTUnwrap(catalog.snapshot.channels.first?.route)
        XCTAssertEqual(ready.accountID, second.account.id)
        XCTAssertEqual(try catalog.resolve(ready).0.account.userID, "second")
        switch completion {
        case .finish, .sameServer: break
        case .revoke:
            try first.showLiveTV(false, on: first)
            try first.showLiveTV(true, on: first)
            first.liveTV = .init(status: .available, channelCount: 1)
        case .cancel:
            loading.cancel()
        case .guide:
            _ = try await catalog.guide([.init(id: "456", name: "Guide")], for: first, supportsGuide: true)
        }
        gate.continuation.finish()
        await loading.value
        XCTAssertFalse(catalog.loading)
        XCTAssertFalse(catalog.failed)
        XCTAssertEqual(try catalog.resolve(ready).0.account.userID, "second")
        let expected: [String] = switch completion {
        case .finish, .sameServer: ["First", "Second"]
        case .guide: ["Guide", "Second"]
        case .cancel, .revoke: ["Second"]
        }
        XCTAssertEqual(catalog.model.channels.map(\.name), expected)
        XCTAssertEqual(catalog.snapshot.channels.map(\.name), expected)
        let requests = await listener.requests + other.requests
        XCTAssertEqual(requests.filter { $0.target.hasPrefix("/LiveTv/Channels") }.count, 2)
    }

    func testUnreadableChannelPreferencesKeepRecoveryReachableWithoutDisclosingChannels() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "com.plozz.liveTV.preferences"
        let corrupt = Data("invalid".utf8)
        defaults.set(corrupt, forKey: key)
        let listener = try LoopbackHTTPServer { request in
            switch request.target.prefix(while: { $0 != "?" }) {
            case "/LiveTv/Info": return .json(#"{"IsEnabled":true}"#)
            case "/LiveTv/Channels": return .json(#"{"Items":[{"Id":"123","Name":"Nature"}]}"#)
            default: return .init(status: 404)
            }
        }
        addTeardownBlock { await listener.stop() }
        let server = MediaServer(id: "tv", name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore())
        session.restore { store }
        session.choosingServer = true
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        await root.discoverLiveTV()
        XCTAssertEqual(root.liveTVAccounts.count, 1)
        let catalog = root.liveCatalog
        await catalog.loadHome()
        XCTAssertEqual(catalog.model.preferencesIssue, .loadFailed)
        XCTAssertTrue(catalog.snapshot.isEmpty)
        catalog.model.retryPreferences()
        XCTAssertEqual(defaults.data(forKey: key), corrupt)
        defaults.set(try JSONEncoder().encode(LiveTVPreferences.empty), forKey: key)
        catalog.model.retryPreferences()
        await catalog.loadHome()
        XCTAssertEqual(catalog.snapshot.channels.map(\.name), ["Nature"])
        let requests = await listener.requests
        XCTAssertEqual(requests.filter { $0.target.hasPrefix("/LiveTv/Channels") }.count, 1)
        XCTAssertFalse(requests.contains { $0.target.contains("PlaybackInfo") })
    }

    func testLiveSourceDisabledDuringOpenReleasesTunerAndDoesNotRetryOnRestore() async throws {
        try await checkLateLiveOpen(.disable)
    }

    func testCancelledLiveOpenReleasesLateTunerWithoutStartingPlayback() async throws {
        try await checkLateLiveOpen(.cancel)
    }

    func testRemovedAccountCannotPublishLateLivePlayer() async throws {
        try await checkLateLiveOpen(.removeAccount)
    }

    private enum LiveInterruption { case disable, cancel, removeAccount }

    private func checkLateLiveOpen(_ interruption: LiveInterruption) async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let storage = InMemorySecureStore()
        let gate = AsyncStream.makeStream(of: Void.self)
        let opening = expectation(description: "Server received the tuner request")
        let released = expectation(description: "Encoding lease released")
        let listener = try LoopbackHTTPServer { request in
            switch request.target.prefix(while: { $0 != "?" }) {
            case "/LiveTv/Info": return .json(#"{"IsEnabled":true}"#)
            case "/LiveTv/Channels": return .json(#"{"Items":[{"Id":"123","Name":"Nature"}]}"#)
            case "/Items/123/PlaybackInfo":
                opening.fulfill()
                for await _ in gate.stream { break }
                return .json(#"{"PlaySessionId":"watch","MediaSources":[{"Id":"station","LiveStreamId":"late","Container":"ts","SupportsDirectStream":true}]}"#)
            case "/LiveStreams/Close": return .init(status: 204)
            case "/Videos/ActiveEncodings":
                released.fulfill()
                return .init(status: 204)
            default: return .init(status: 404)
            }
        }
        addTeardownBlock { gate.continuation.finish(); await listener.stop() }
        let server = MediaServer(id: "tv", name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: storage)
        session.restore { store }
        session.choosingServer = true
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let root = try XCTUnwrap(session.library)
        defer { session.closePlayer(); root.deactivate() }
        let config = LiveTVSourcesStore(secureStore: storage)
        let id = root.account.id
        try config.save(.init(servers: [.init(name: "Cinema", accountID: id, isEnabled: false)]))
        await root.discoverLiveTV()
        XCTAssertTrue(root.liveTVAccounts.isEmpty)
        let initial = await listener.requests
        XCTAssertTrue(initial.isEmpty, "A disabled server must not be probed, even without a removal marker")
        try root.showLiveTV(true, on: root)
        await root.discoverLiveTV()
        XCTAssertEqual(root.liveTVAccounts.count, 1)
        await root.liveCatalog.loadHome()
        let route = try XCTUnwrap(root.liveCatalog.snapshot.channels.first?.route)
        session.tune(route)
        await fulfillment(of: [opening], timeout: 5)
        switch interruption {
        case .disable: try root.showLiveTV(false, on: root)
        case .cancel: session.cancelPreparation()
        case .removeAccount: try store.remove(id: id)
        }
        gate.continuation.finish()
        await fulfillment(of: [released], timeout: 5)
        try await waitFor("Tuner release did not finish") { !session.busy }
        XCTAssertNil(session.player)
        XCTAssertTrue(root.liveCatalog.model.recentChannelIDs.isEmpty)
        XCTAssertEqual(session.failure == nil, interruption == .cancel)
        let requests = await listener.requests.map(\.target)
        XCTAssertEqual(requests.filter { $0.hasPrefix("/LiveStreams/Close?") && $0.contains("late") }.count, 1)
        XCTAssertEqual(requests.filter { $0.hasPrefix("/Videos/ActiveEncodings") }.count, 1)
        XCTAssertFalse(requests.contains { $0.hasPrefix("/Videos/123/") || $0.hasPrefix("/Sessions/Playing") })
        guard interruption == .disable else { return }
        let other = MacViewer(profileID: "other", defaults: defaults, liveTVStorage: storage)
        XCTAssertFalse(try other.hiddenLiveTVAccounts().contains(id))
        session.liveBuffer = .twentySeconds
        let restored = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: storage)
        restored.restore { store }
        XCTAssertEqual(restored.liveBuffer, .twentySeconds)
        let restoredRoot = try XCTUnwrap(restored.library)
        defer { restoredRoot.deactivate() }
        await restoredRoot.discoverLiveTV()
        XCTAssertTrue(restoredRoot.liveTVHidden)
        XCTAssertTrue(restoredRoot.liveTVAccounts.isEmpty)
        try restoredRoot.showLiveTV(true, on: restoredRoot)
        XCTAssertTrue(try restoredRoot.liveSource().isEnabled)
        let viewer = try XCTUnwrap(restored.viewer)
        try viewer.liveTVSuppression.setSuppressed(true, accountID: id)
        XCTAssertThrowsError(try restoredRoot.liveSource(), "Suppression must take effect even before the source save")
        await restoredRoot.discoverLiveTV()
        XCTAssertTrue(restoredRoot.liveTVHidden)
        try storage.setString("invalid", for: LiveTVSourcesStore.baseKey)
        await restoredRoot.discoverLiveTV()
        XCTAssertTrue(restoredRoot.liveTVDiscoveryFailed)
        XCTAssertThrowsError(try restoredRoot.showLiveTV(true, on: restoredRoot))
        XCTAssertEqual(try storage.readString(for: LiveTVSourcesStore.baseKey), "invalid")
        let after = await listener.requests.count
        XCTAssertEqual(after, requests.count)
    }

    func testMissingCoversShareOneBoundedCollagePerAuthorizedLibrary() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let artwork = try [Color.orange, .blue].map { color in
            try XCTUnwrap(ImageRenderer(content: Rectangle().fill(color.gradient).overlay {
                Image(systemName: "mountain.2.fill").font(.largeTitle).foregroundStyle(.white)
            }.frame(width: 160, height: 240)).nsImage?.tiffRepresentation)
        }
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.hasSuffix("/Items") {
                if request.target.contains("ParentId=empty") { return .json(#"{"Items":[],"TotalRecordCount":0}"#) }
                let prefix = path.contains("/u1/") ? "a" : "b"
                let items = (1...10).map { index in
                    #"{"Id":"\#(prefix)\#(index)","Type":"Movie","Name":"Trip \#(index)","ImageTags":{"Primary":"poster"}}"#
                }
                return .json(#"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":10}"#)
            }
            if path.contains("/Images/Primary") {
                if path.contains("/Items/b1/") { return .init(status: 404) }
                return .init(headers: ["Content-Type": "image/tiff"], body: artwork[path.contains("/Items/a") ? 0 : 1])
            }
            return .init(status: 404)
        }
        addTeardownBlock { await listener.stop() }
        let address = try await listener.start()
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { store }
        for (user, name) in [("u2", "Family"), ("u1", "Cinema")] {
            session.choosingServer = true
            let server = MediaServer(id: name, name: name, baseURL: address, provider: .jellyfin)
            try session.connect(UserSession(server: server, userID: user, userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        }
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        let secondary = try XCTUnwrap(root.additional.first)
        root.libraries = [.init(id: "same", title: "Films", kind: .movie)]
        secondary.libraries = root.libraries
        let first = try XCTUnwrap(root.homeLibraries.first)
        let second = try XCTUnwrap(root.homeLibraries.last)
        XCTAssertNotEqual(first.accountID, second.accountID)
        async let a = root.artwork.collage(for: first, library: root)
        async let duplicate = root.artwork.collage(for: first, library: root)
        async let b = root.artwork.collage(for: second, library: root)
        let covers = try await (a, duplicate, b)
        XCTAssertTrue(covers.0 === covers.1)
        XCTAssertFalse(covers.0 === covers.2)
        for scheme in [ColorScheme.light, .dark] {
            let style: CollectionSection.CardStyle = scheme == .light ? .landscape : .featured
            let width: CGFloat = scheme == .light ? 760 : 1240
            try await render("Covers-\(scheme == .light ? "light" : "dark")-\(Int(width))",
                             size: .init(width: width, height: 480), scheme: scheme, inspect: { bitmap in
                let scale = bitmap.pixelsWide / Int(width)
                for side in [-1, 1] {
                    let x = bitmap.pixelsWide / 2 + side * 160 * scale
                    let pixel = try XCTUnwrap(bitmap.colorAt(x: x, y: 190 * scale)?.usingColorSpace(.sRGB))
                    XCTAssertGreaterThan(CGFloat(side) * (pixel.blueComponent - pixel.redComponent), 0.25)
                }
            }) {
                HStack(spacing: 16) {
                    ForEach(root.homeLibraries) { entry in
                        MacLibraryCard(entry: entry, width: 300, showServer: true, style: style)
                    }
                }.environment(session).frame(maxWidth: .infinity, maxHeight: .infinity).background { MacPageBackground() }
            }
        }
        root.libraries.append(.init(id: "empty", title: "Empty", kind: .movie))
        let empty = try XCTUnwrap(root.accountLibraries.last)
        for _ in 0..<2 {
            do {
                _ = try await root.artwork.collage(for: empty, library: root)
                XCTFail("An empty library unexpectedly resolved artwork")
            } catch AppError.notFound {}
        }
        let requests = await listener.requests
        XCTAssertEqual(requests.filter { $0.target.contains("ParentId=empty") }.count, 1)
        XCTAssertEqual(requests.filter { $0.target.contains("ParentId=same") && $0.target.contains("Limit=18") }.count, 2)
        XCTAssertEqual(requests.filter { $0.target.contains("/Images/Primary") }.count, 12)
        root.home.setEnabled(false, for: first.key)
        do {
            _ = try await root.artwork.collage(for: first, library: root)
            XCTFail("Hidden library exposed a cached cover")
        } catch AppError.accessRestricted {}
        try store.remove(id: second.accountID)
        do {
            _ = try await root.artwork.collage(for: second, library: root)
            XCTFail("Retired account exposed a cached cover")
        } catch AppError.accessRestricted {}
        let count = await listener.requests.count
        XCTAssertEqual(count, requests.count)
    }

    func testLibraryFeedCancellationAndRetirementRejectLateRows() async throws {
        for retire in [false, true] {
            let gate = AsyncStream.makeStream(of: Void.self)
            let started = expectation(description: "Rows started")
            started.expectedFulfillmentCount = 4
            let listener = try LoopbackHTTPServer { request in
                started.fulfill()
                for await _ in gate.stream { break }
                return .json(#"[{"Id":"late","Type":"Movie","Name":"Late response"}]"#)
            }
            addTeardownBlock { gate.continuation.finish(); await listener.stop() }
            let store = AccountStore(secureStore: InMemorySecureStore())
            let server = MediaServer(id: "s", name: "Server", baseURL: try await listener.start(), provider: .jellyfin)
            let login = UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture")
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let root = try MacLibrary(account: store.registerAuthenticatedSession(login).account, store: store,
                                      viewer: MacViewer(profileID: ProfileStore.defaultProfileID, defaults: defaults))
            root.libraries = (1...6).map { .init(id: "\($0)", title: "Movies", kind: .movie) }
            let requests = root.shelfRequests(discovering: false)
            let task = Task { await root.shelves.load(requests, for: root) }
            await fulfillment(of: [started], timeout: 5)
            if retire { root.deactivate() } else { task.cancel() }
            gate.continuation.finish()
            await task.value
            let count = await listener.requests.count
            XCTAssertEqual(count, 4)
            XCTAssertFalse(root.shelves.loading)
            XCTAssertTrue(root.shelves.failures.isEmpty)
            XCTAssertTrue(requests.allSatisfy { root.shelves.section(for: $0.id) == nil })
            if !retire { root.deactivate() }
        }
    }

    func testLibraryFeedsSplitNextUpAndRestoreAccountScopedOrder() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let art = Rectangle().fill(Color.indigo.gradient)
            .overlay { Image(systemName: "moon.stars").font(.largeTitle).foregroundStyle(.white) }
            .frame(width: 480, height: 270)
        let bytes = try XCTUnwrap(ImageRenderer(content: art).nsImage?.tiffRepresentation)
        let episodes = (1...8).map { number in
            """
            {"Id":"e\(number)","Type":"Episode","Name":"Night flight","SeriesName":"Skyline \(number)",
             "ParentIndexNumber":1,"IndexNumber":2,"ImageTags":{"Primary":"cover"}}
            """
        }.joined(separator: ",")
        let movies = (1...8).map { number in
            #"{"Id":"m\#(number)","Name":"Mountain \#(number)","Type":"Movie","ImageTags":{"Primary":"cover"}}"#
        }.joined(separator: ",")
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.contains("/Images/") { return .init(headers: ["Content-Type": "image/tiff"], body: bytes) }
            switch path {
            case "/Users/u1/Views": return .json(#"{"Items":[{"Id":"same","Name":"Series","CollectionType":"tvshows"}]}"#)
            case "/Users/u2/Views": return .json(#"{"Items":[{"Id":"same","Name":"Films","CollectionType":"movies"}]}"#)
            case "/Shows/NextUp" where request.target.contains("UserId=u1"):
                return .json(#"{"Items":[\#(episodes)],"TotalRecordCount":8}"#)
            case "/Users/u1/Items/Latest" where request.target.contains("ParentId=same"):
                return .init(status: 403)
            case "/Users/u2/Items/Latest":
                return .json(#"[{"Id":"watched","Type":"Movie","Name":"Done","UserData":{"Played":true}},\#(movies)]"#)
            case "/Users/u1/Items/Latest": return .json("[]")
            case "/Movies/Recommendations":
                return .json(#"[{"RecommendationType":"SimilarToLikedItem","BaselineItemName":"Alpine","Items":[\#(movies)]}]"#)
            default: return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        addTeardownBlock { await listener.stop() }
        let address = try await listener.start()
        let session = MacSession(defaults: defaults, initialVolume: 0)
        let store = AccountStore(secureStore: InMemorySecureStore())
        session.restore { store }
        for (user, name) in [("u2", "Family"), ("u1", "Cinema")] {
            session.choosingServer = true
            let server = MediaServer(id: name, name: name, baseURL: address, provider: .jellyfin)
            try session.connect(UserSession(server: server, userID: user, userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        }
        session.choosingServer = false
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        let viewer = try XCTUnwrap(session.viewer)
        viewer.hero.settings.isEnabled = false
        let home = root.home
        home.setHideWatchedRecentlyAdded(true)
        await root.refresh()
        XCTAssertEqual(root.continuing.first?.id, "e1")
        XCTAssertFalse(root.shelfRequests(discovering: false).contains { $0.kind == .nextUp || $0.kind == .hubs })
        home.setMergeNextUpIntoContinueWatching(false)
        await root.refresh()
        XCTAssertTrue(root.continuing.isEmpty)
        let first = try XCTUnwrap(root.accountLibraries.first)
        let second = try XCTUnwrap(root.additional.first?.accountLibraries.first)
        let next = HomeRowID.library(first.key, kind: .nextUp)
        let failed = HomeRowID.library(first.key, kind: .recentlyAdded)
        let recent = HomeRowID.library(second.key, kind: .recentlyAdded)
        let recommendation = HomeRowID.library(key: second.key, section: "recommendation:SimilarToLikedItem:0")
        let shelves = root.shelves
        await shelves.load(root.shelfRequests(discovering: true), for: root)
        XCTAssertEqual(Set(shelves.failures.keys), [failed])
        XCTAssertEqual(shelves.section(for: next)?.items.first?.sourceAccountID, first.accountID)
        let displayed = try XCTUnwrap(root.homePresentations(saved: []).first { $0.id == recent })
        guard case .library(let shelf) = displayed.source else { return XCTFail("Missing Recently Added shelf") }
        XCTAssertEqual(shelf.section.items.first?.id, "m1")
        XCTAssertEqual(shelves.section(for: recent)?.items.first?.sourceAccountID, second.accountID)
        XCTAssertEqual(shelves.section(for: recommendation)?.items.first?.libraryID, "same")
        let choices = MacHome.choices(for: root)
        let order = [next, recommendation, recent, HomeRowID.global(.continueWatching)]
        home.applyRows(.init(enabled: order, disabled: choices.map(\.id).filter { !order.contains($0) }), choices: choices)
        let request = root.homeRequest
        home.setHomeRowName("New films", for: recent)
        home.setHomeRowAppearance(.init(style: .featured), for: recent)
        XCTAssertEqual(root.homeRequest, request)
        let restored = MacViewer(profileID: viewer.profileID, defaults: defaults)
        XCTAssertEqual(restored.home.visibility.rowSections(choices: choices).enabled, order)
        XCTAssertEqual(restored.home.visibility.homeRowName(for: recent), "New films")
        XCTAssertEqual(restored.home.visibility.homeRowAppearance(for: recent).style, .featured)
        XCTAssertNil(restored.home.visibility.homeRowName(for: failed))
        XCTAssertNil(restored.home.visibility.homeRowAppearance(for: failed).style)
        XCTAssertTrue(MacViewer(profileID: "another", defaults: defaults).home.visibility.mergesNextUpRows)
        await shelves.load(root.shelfRequests(discovering: false), for: root)
        XCTAssertTrue(shelves.failures.isEmpty)
        for row in [next, recommendation] {
            for item in try XCTUnwrap(shelves.section(for: row)).items {
                let url = try XCTUnwrap(item.posterURL)
                _ = try await root.artwork.image(url: url, maxPixels: 560, library: root)
            }
        }
        for scheme in [ColorScheme.light, .dark] {
            viewer.appearance.theme = scheme == .dark ? .dark : .light
            for size in [CGSize(width: 760, height: 480), CGSize(width: 1240, height: 800)] {
                let label = "\(scheme == .dark ? "dark" : "light")-\(Int(size.width))"
                try await render("Feeds-\(label)", size: size, scheme: scheme, inspect: { image in
                    _ = try self.assertWholeCards(image, scale: image.pixelsWide / Int(size.width)) {
                        $0.blueComponent > $0.redComponent + 0.2
                    }
                }) {
                    MacBrowser(library: root).environment(session).defaultAppStorage(defaults).macAppearance(viewer.appearance)
                }
            }
            try await render("FeedSettings-\(scheme == .dark ? "dark" : "light")-760",
                             size: CGSize(width: 760, height: 580), scheme: scheme) {
                MacPlaybackSettings(session: session, page: .editHome)
            }
        }
        home.setMergeNextUpIntoContinueWatching(true)
        XCTAssertFalse(home.visibility.rowSections(choices: choices).enabled.contains(next))
        home.setMergeNextUpIntoContinueWatching(false)
        XCTAssertEqual(home.visibility.rowSections(choices: choices).enabled, order)
        home.setEnabled(false, for: second.key)
        await shelves.load(root.shelfRequests(discovering: true), for: root)
        XCTAssertNil(shelves.section(for: recommendation))
        XCTAssertNil(shelves.section(for: recent))
        XCTAssertNotNil(shelves.section(for: next))
        let requests = await listener.requests
        XCTAssertEqual(requests.filter { $0.target.contains("/Shows/NextUp") && $0.target.contains("ParentId=same") }.count, 1)
        XCTAssertEqual(requests.filter { $0.target.contains("/Movies/Recommendations") }.count, 1)
        let cached = root.shelfRequests(discovering: false)
        try store.remove(id: first.accountID)
        await shelves.load(cached, for: root)
        XCTAssertNil(shelves.section(for: next))
        XCTAssertNotNil(shelves.failures[next])
        let afterRemoval = await listener.requests.count
        XCTAssertEqual(afterRemoval, requests.count)
    }

    func testHomePresetRequiresConfirmationAndRestoresServerMatching() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try await homeEditorSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let home = library.home
        home.setGlobalRowEnabled(false, for: .watchlist)
        let window = keyboardFixtureWindow(size: .init(width: 760, height: 480))
        let host = try mountHomeEditor(session, in: window)
        defer { window.makeFirstResponder(nil); window.contentView = nil; window.close() }
        for confirm in [false, true] {
            try await chooseHomeOption("Match server", in: host) { menu in
                XCTAssertNotNil(menu.item(withTitle: "Combined rows"))
                XCTAssertEqual(menu.item(withTitle: "Custom")?.state, .on)
            }
            try await waitFor("Missing preset confirmation") { window.attachedSheet != nil }
            let sheet = try XCTUnwrap(window.attachedSheet)
            XCTAssertEqual(home.rowPreset, .custom)
            if confirm { sheet.defaultButtonCell?.performClick(nil) }
            else { sheet.cancelOperation(nil) }
            try await waitFor("Preset confirmation did not close") { window.attachedSheet == nil }
            XCTAssertEqual(home.rowPreset, confirm ? .matchServer : .custom)
        }
        XCTAssertEqual(MacViewer(profileID: library.profileID, defaults: defaults).home.rowPreset, .matchServer)
    }

    func testMountedHomeEditorSavesCancelsResetsAndReordersRows() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try await homeEditorSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let home = library.home
        let row = HomeRowID.global(.recentlyAdded)
        let other = HomeRowID.global(.continueWatching)
        let choices = MacHome.choices(for: library)
        home.applyRows(.init(enabled: [row, other], disabled: choices.map(\.id).filter { ![row, other].contains($0) }), choices: choices)
        let window = keyboardFixtureWindow(size: .init(width: 760, height: 480))
        let host = try mountHomeEditor(session, in: window)
        defer { window.close() }
        try await waitFor("Missing Recent row") { self.reorderGrip(row, in: host) != nil }
        func edit(_ text: String, segment: Int, save: Bool) async throws {
            let handle = try XCTUnwrap(reorderGrip(row, in: host))
            try click(window, at: .init(x: host.bounds.midX, y: handle.convert(handle.bounds, to: nil).midY))
            try await waitFor("Editor sheet did not open") { window.attachedSheet?.contentView != nil }
            let sheet = try XCTUnwrap(window.attachedSheet)
            let content = try XCTUnwrap(sheet.contentView)
            try await waitFor("Name field did not get focus") { sheet.firstResponder is NSTextView }
            let editor = try XCTUnwrap(sheet.firstResponder as? NSTextView)
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            let control = try XCTUnwrap(firstView(NSSegmentedControl.self, in: content))
            control.selectedSegment = segment
            XCTAssertTrue(control.sendAction(control.action, to: control.target))
            await Task.yield()
            content.layoutSubtreeIfNeeded()
            sheet.displayIfNeeded()
            let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try attach(bitmap, name: "Draft\(segment)-dark-460")
            try click(sheet, at: .init(x: save ? 410 : 340, y: 36))
            try await waitFor("Editor sheet did not dismiss") { window.attachedSheet == nil }
        }
        try await edit("  Fresh picks  ", segment: 3, save: true)
        XCTAssertEqual(home.visibility.homeRowName(for: row), "Fresh picks")
        XCTAssertEqual(home.visibility.homeRowAppearance(for: row).style, .featured)
        try await edit("Discard", segment: 1, save: false)
        let restored = MacViewer(profileID: library.profileID, defaults: defaults).home
        XCTAssertEqual(restored.visibility.homeRowName(for: row), "Fresh picks")
        XCTAssertEqual(restored.visibility.homeRowAppearance(for: row).style, .featured)
        try await edit(" ", segment: 0, save: true)
        XCTAssertNil(home.visibility.homeRowName(for: row))
        XCTAssertNil(home.visibility.homeRowAppearance(for: row).style)
        let grip = try XCTUnwrap(reorderGrip(row, in: host))
        XCTAssertEqual(grip.accessibilityLabel(), "Recently Added")
        XCTAssertEqual(grip.accessibilityCustomActions()?.map(\.name), ["Move Down"])
        let top = grip.convert(grip.bounds, to: nil).midY
        XCTAssertTrue(window.makeFirstResponder(grip))
        try sendReorderArrow(window, down: true)
        try await waitFor("Move down failed") { home.visibility.rowSections(choices: choices).enabled == [other, row] }
        let deadline = ContinuousClock.now + .seconds(3)
        var moved: CGPoint
        repeat {
            await Task.yield()
            moved = try await renderedPoint("Continue Watching", in: host)
        } while abs(moved.y - top) > 4 && ContinuousClock.now < deadline
        XCTAssertEqual(moved.y, top, accuracy: 4)
        XCTAssertTrue(window.firstResponder === grip)
        try await chooseRowOption("Hide", row: other, in: host)
        try await waitFor("Hide failed") { home.visibility.rowSections(choices: choices).enabled == [row] }
        host.layoutSubtreeIfNeeded()
        try undoHomeRemoval(in: window)
        try await waitFor("Undo did not restore the previous slot") {
            home.visibility.rowSections(choices: choices).enabled == [other, row]
        }
        let saved = MacViewer(profileID: library.profileID, defaults: defaults).home
        XCTAssertEqual(saved.visibility.rowSections(choices: choices).enabled, [other, row])
    }

    private func sendReorderArrow(_ window: NSWindow, down: Bool) throws {
        let arrow = down ? "\u{F701}" : "\u{F700}"
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .function, .numericPad],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: arrow, charactersIgnoringModifiers: arrow, isARepeat: false, keyCode: down ? 125 : 126))
        window.sendEvent(event)
    }

    func testKeyboardReorderFollowsTheHandlePastTheVisibleRows() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try await homeEditorSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let home = library.home
        let ids = try (0..<12).map {
            try home.addUpcomingRow(name: "Row \($0)", categories: Set(UpcomingHomeCategory.allCases), catalog: library.homeCatalog)
        }
        let choices = MacHome.choices(for: library)
        home.applyRows(.init(enabled: ids, disabled: choices.map(\.id).filter { !ids.contains($0) }), choices: choices)
        let window = keyboardFixtureWindow(size: .init(width: 760, height: 380))
        let host = try mountHomeEditor(session, in: window)
        defer { window.close() }
        try await waitFor("Missing first row") { self.reorderGrip(ids[0], in: host) != nil }
        let grip = try XCTUnwrap(reorderGrip(ids[0], in: host))
        let clip = try XCTUnwrap(grip.enclosingScrollView?.contentView)
        XCTAssertGreaterThan(clip.documentRect.height, clip.bounds.height)
        XCTAssertTrue(window.makeFirstResponder(grip))
        let rest = Array(ids.dropFirst())
        for down in [true, false] {
            for next in down ? rest : rest.reversed() {
                try sendReorderArrow(window, down: down)
                try await waitFor("Keyboard move did not advance") {
                    let order = home.visibility.rowSections(choices: choices).enabled
                    guard let index = order.firstIndex(of: ids[0]), let neighbor = order.firstIndex(of: next) else { return false }
                    return index == neighbor + (down ? 1 : -1) && grip.input?.actions?.position == index + 1
                }
            }
            host.layoutSubtreeIfNeeded()
            XCTAssertTrue(window.firstResponder === grip)
            try await waitFor("The focused handle scrolled offscreen") {
                clip.bounds.contains(grip.convert(grip.bounds, to: clip))
            }
        }
        XCTAssertEqual(home.visibility.rowSections(choices: choices).enabled, ids)
    }

    func testContinueWatchingSheetDiscardsAndSavesProfileLabels() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try await homeEditorSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        let viewer = library.viewer
        defer { library.deactivate() }
        library.libraries = [.init(id: "series", title: "Shows", kind: .series)]
        let window = keyboardFixtureWindow(size: .init(width: 760, height: 560))
        let host = try mountHomeEditor(session, in: window)
        defer { window.close() }
        for save in [false, true] {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try click(window, at: await renderedPoint("Continue Watching", in: host))
            try await waitFor("Missing Continue Watching controls") {
                guard let content = window.attachedSheet?.contentView else { return false }
                return firstView(NSSegmentedControl.self, in: content) != nil
            }
            let sheet = try XCTUnwrap(window.attachedSheet)
            let content = try XCTUnwrap(sheet.contentView)
            let labels = try XCTUnwrap(firstView(NSSegmentedControl.self, in: content))
            XCTAssertEqual(labels.selectedSegment, 0)
            labels.selectedSegment = 1
            XCTAssertTrue(labels.sendAction(labels.action, to: labels.target))
            await Task.yield()
            content.layoutSubtreeIfNeeded()
            sheet.displayIfNeeded()
            XCTAssertEqual(viewer.cards.captions.override(for: .continueWatching), .automatic)
            if save {
                let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
                content.cacheDisplay(in: content.bounds, to: bitmap)
                try attach(bitmap, name: "ContinueWatching-Editor")
            }
            try click(sheet, at: .init(x: save ? 510 : 440, y: 36))
            try await waitFor("Continue Watching sheet did not close") { window.attachedSheet == nil }
            let restored = MacViewer(profileID: viewer.profileID, defaults: defaults)
            XCTAssertEqual(restored.cards.captions.override(for: .continueWatching), save ? .show : .automatic)
        }
    }

    func testContinueWatchingArtworkAndRecentlyAddedRewatchAcrossProfiles() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "films", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        library.loaded = true
        library.liveTV = .init(status: .available, channelCount: 3)
        library.hero.settings.isEnabled = false
        let home = library.home
        home.applyRows(.init(enabled: [.global(.continueWatching), .global(.recentlyAdded)],
                             disabled: [.global(.watchlist)]), choices: MacHome.choices(for: library))
        var files: [URL] = []
        defer { for url in files { try? FileManager.default.removeItem(at: url) } }
        func art(_ color: Color, symbol: String) async throws -> URL {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tiff")
            files.append(url)
            let surface = color.gradient
            let art = Rectangle().fill(surface).overlay {
                Image(systemName: symbol).font(.system(size: 68)).foregroundStyle(.white.opacity(0.8))
            }.frame(width: 600, height: 400)
            try XCTUnwrap(ImageRenderer(content: art).nsImage?.tiffRepresentation).write(to: url)
            _ = try await library.artwork.image(url: url, maxPixels: 560, library: library)
            return url
        }
        let wide = try await art(.blue, symbol: "water.waves")
        let still = try await art(.orange, symbol: "sun.max.fill")
        let portrait = try await art(.green, symbol: "mountain.2.fill")
        let logo = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".tiff")
        files.append(logo)
        let mark = Text(verbatim: "OCEAN\nCURRENTS").font(.system(size: 58, weight: .black, design: .rounded))
            .multilineTextAlignment(.center).foregroundStyle(.yellow).padding(8)
        try XCTUnwrap(ImageRenderer(content: mark).nsImage?.tiffRepresentation).write(to: logo)
        let wordmark = try await library.artwork.image(url: logo, maxPixels: 920, library: library)
        let prepared = try XCTUnwrap(MacPreparedLogo.samples.sample(for: wordmark))
        await prepared.resolve()
        XCTAssertNotNil(prepared.value)
        library.continuing = (1...8).map { index in
            var episode = MediaItem(id: "ep\(index)", title: "Hidden coves", kind: .episode)
            episode.parentTitle = "Ocean currents"
            episode.seasonNumber = 2
            episode.episodeNumber = index
            episode.runtime = 3600
            episode.resumePosition = Double(index * 400)
            episode.fallbackArtworkURL = wide
            episode.posterURL = still
            episode.seriesPosterURL = portrait
            episode.logoURL = logo
            return episode.taggingSource(library.account.id)
        }
        var completed = MediaItem(id: "done", title: "Completed", kind: .movie, posterURL: still)
        completed.isPlayed = true
        var rewatch = MediaItem(id: "again", title: "Watching again", kind: .movie, posterURL: wide)
        rewatch.isPlayed = true
        rewatch.runtime = 1800
        rewatch.resumePosition = 900
        library.recent = [completed, rewatch].map { $0.taggingSource(library.account.id) }
        let viewer = try XCTUnwrap(session.viewer)
        for scheme in [ColorScheme.light, .dark] {
            viewer.appearance.theme = scheme == .dark ? .dark : .light
            for style in ContinueWatchingArtworkStyle.allCases {
                home.continueWatchingArtworkStyle = style
                home.setContinueWatchingPlaybackDetails(style == .portraitPosters ? .progressOnly : .detailed)
                home.setHideWatchedRecentlyAdded(style != .thumbnail)
                let size = CGSize(width: style == .portraitPosters ? 1240 : 760, height: style == .portraitPosters ? 800 : 480)
                let label = "\(scheme == .dark ? "dark" : "light")-\(Int(size.width))"
                try await render("Resume\(style.rawValue)-\(label)", size: size, scheme: scheme, inspect: { image in
                    let scale = image.pixelsWide / Int(size.width)
                    func sample(_ y: Int) throws -> NSColor {
                        try XCTUnwrap(image.colorAt(x: 278 * scale, y: y * scale)?.usingColorSpace(.sRGB))
                    }
                    let card = try sample(85)
                    let logoPixels = (90..<136).reduce(0) { count, y in
                        count + (275..<413).filter { x in
                            guard let color = image.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB) else { return false }
                            return color.redComponent > 0.85 && color.greenComponent > 0.7
                                && color.greenComponent > color.blueComponent + 0.4
                        }.count
                    }
                    if style == .logoAndArtwork { XCTAssertGreaterThan(logoPixels, 200) }
                    else { XCTAssertEqual(logoPixels, 0) }
                    _ = try self.assertWholeCards(image, scale: scale) { pixel in
                        switch style {
                        case .logoAndArtwork: pixel.blueComponent > pixel.redComponent + 0.4
                        case .thumbnail: pixel.redComponent > pixel.blueComponent + 0.4
                        case .portraitPosters: pixel.greenComponent > pixel.blueComponent + 0.15
                        }
                    }
                    switch style {
                    case .portraitPosters: XCTAssertGreaterThan(card.greenComponent, card.blueComponent + 0.15)
                    case .thumbnail: XCTAssertGreaterThan(card.redComponent, card.blueComponent + 0.4)
                    case .logoAndArtwork: XCTAssertGreaterThan(card.blueComponent, card.redComponent + 0.4)
                    }
                    let recent = try sample(style == .portraitPosters ? 490 : 375)
                    if style == .thumbnail { XCTAssertGreaterThan(recent.redComponent, recent.blueComponent + 0.4) }
                    else { XCTAssertGreaterThan(recent.blueComponent, recent.redComponent + 0.4) }
                }) {
                    MacBrowser(library: library).environment(session).defaultAppStorage(defaults).macAppearance(viewer.appearance)
                }
            }
        }
        let restored = MacViewer(profileID: session.profileID, defaults: defaults).home
        XCTAssertTrue(restored.visibility.hideWatchedRecentlyAdded)
        XCTAssertEqual(restored.continueWatchingArtworkStyle, .portraitPosters)
        XCTAssertEqual(restored.continueWatchingPlaybackDetails, .progressOnly)
        let guest = MacViewer(profileID: "guest", defaults: defaults).home
        XCTAssertFalse(guest.visibility.hideWatchedRecentlyAdded)
        XCTAssertEqual(guest.continueWatchingArtworkStyle, .logoAndArtwork)
        var movie = MediaItem(id: "movie", title: "Midnight Sun", kind: .movie, runtime: 7200, resumePosition: 1200,
                              posterURL: portrait, backdropURL: still)
        movie.productionYear = 2024
        var next = try XCTUnwrap(library.continuing.first)
        next.id = "next"
        next.resumePosition = nil
        next.episodeNumber = 12
        var missing = MediaItem(id: "missing", title: "North Shore", kind: .movie, runtime: 5400, resumePosition: 3600)
        missing.sourceAccountID = library.account.id
        let mixed = [movie.taggingSource(library.account.id), next, missing] + library.continuing
        for style in ContinueWatchingArtworkStyle.allCases {
            try await render("Mixed-\(style.rawValue)", size: CGSize(width: 984, height: 362), scheme: .dark) {
                MacContinueWatchingRail(title: Text("Continue Watching"), items: mixed, style: style,
                                          details: .detailed, action: .openDetails, openDetails: { _ in })
                    .environment(session)
            }
        }
        let row = HomeRowID.global(.recentlyAdded)
        let choice = try XCTUnwrap(MacHome.choices(for: library).first { $0.id == row })
        home.setGlobalRowEnabled(false, for: .continueWatching)
        home.setHomeRowName("  By the sea  ", for: row)
        library.recent = library.continuing
        for style in CollectionSection.CardStyle.allCases {
            let appearance = HomeRowAppearance(style: style, titleLogo: .on)
            home.setHomeRowAppearance(appearance, for: row)
            let fresh = MacViewer(profileID: session.profileID, defaults: defaults).home
            XCTAssertEqual(fresh.visibility.homeRowAppearance(for: row), appearance)
            XCTAssertEqual(fresh.visibility.homeRowName(for: row), "By the sea")
            XCTAssertNil(guest.visibility.homeRowName(for: row))
            XCTAssertNil(guest.visibility.homeRowAppearance(for: row).style)
            for scheme in [ColorScheme.light, .dark] {
                viewer.appearance.theme = scheme == .dark ? .dark : .light
                let label = scheme == .dark ? "dark" : "light"
                let size = scheme == .dark ? CGSize(width: 1240, height: 800) : CGSize(width: 760, height: 480)
                try await render("Layout\(style.rawValue)-\(label)-\(Int(size.width))", size: size, scheme: scheme, inspect: { image in
                    let scale = image.pixelsWide / Int(size.width)
                    let width = try self.assertWholeCards(image, scale: scale) {
                        style == .poster ? $0.redComponent > $0.blueComponent + 0.4 : $0.blueComponent > $0.redComponent + 0.4
                    }
                    let sampleY = Int(62 + width * (style == .featured ? 0.55 : 0.85))
                    let color = try XCTUnwrap(image.colorAt(x: 276 * scale, y: sampleY * scale)?.usingColorSpace(.sRGB))
                    switch style {
                    case .poster: XCTAssertGreaterThan(color.redComponent - color.blueComponent, 0.3)
                    case .featured: XCTAssertGreaterThan(color.blueComponent - color.redComponent, 0.12)
                    case .landscape: XCTAssertLessThan(abs(color.blueComponent - color.redComponent), 0.15)
                    }
                }) {
                    MacBrowser(library: library).environment(session).defaultAppStorage(defaults).macAppearance(viewer.appearance)
                }
                try await render("LayoutEditor\(style.rawValue)-\(label)-460", size: .init(width: 460, height: 452),
                                 scheme: scheme) {
                    MacHomeRowEditor(choice: choice, home: home, sample: .media(.init(items: library.recent, nativeStyle: .poster)))
                        .environment(session)
                }
            }
        }
    }

    func testVersionChoiceGatesNegotiationAndRemembersOnlyTheOwningAccount() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let media = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")))
        let movie = #"{"Id":"film","Name":"Golden hour","Type":"Movie","RunTimeTicks":350000000}"#
        let files = """
        {"MediaSources":[
          {"Id":"first","Name":"Theatrical","Container":"mp4","SupportsDirectPlay":true,
           "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1280,"Height":720}]},
          {"Id":"second","Name":"Extended","Container":"mp4","SupportsDirectPlay":true,
           "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1920,"Height":1080}]}
        ]}
        """
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            switch path {
            case "/Users/u/Items", "/Users/v/Items":
                guard request.target.contains("Ids=film") else { return .json(#"{"Items":[],"TotalRecordCount":0}"#) }
                return .json(#"{"Items":[\#(movie)],"TotalRecordCount":1}"#)
            case "/Users/u/Items/film", "/Users/v/Items/film": return .json(movie)
            case "/Items/film/PlaybackInfo": return .json(files)
            case "/Videos/film/stream.mp4":
                return MacPlaybackTests.mediaResponse(request, media: media, type: "video/mp4", etag: "film")
            case "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped": return .init(status: 204)
            default: return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        addTeardownBlock { await listener.stop() }
        let server = MediaServer(id: "cinema", name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        try session.connect(UserSession(server: server, userID: "v", userName: "Other", deviceID: "test", accessToken: "fixture"))
        session.choosingServer = true
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let viewer = try XCTUnwrap(session.viewer)
        let library = try XCTUnwrap(session.library)
        let item = MediaItem(id: "film", title: "Golden hour", kind: .movie).taggingSource(library.account.id)
        let other = item.taggingSource(try XCTUnwrap(library.additional.first?.account.id))
        let window = NSWindow(contentViewController: NSHostingController(rootView: MacRootView(session: session)))
        window.isReleasedWhenClosed = false
        window.setContentSize(.init(width: 760, height: 480))
        window.orderFront(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close(); library.deactivate() }
        func negotiations() async -> [String] {
            await listener.requests.filter { $0.method == "POST" && $0.target.hasPrefix("/Items/film/PlaybackInfo") }.map(\.target)
        }
        session.play(item)
        try await waitFor("Missing first-use version prompt") {
            session.versionChoice.prompt?.needsIntroduction == true && window.attachedSheet?.contentView != nil
        }
        let intro = try XCTUnwrap(session.versionChoice.prompt)
        XCTAssertEqual(intro.versions.map(\.playbackMediaSourceID), ["first", "second"])
        for scheme in [ColorScheme.light, .dark] {
            try await render("VersionMode-\(scheme == .light ? "light" : "dark")-500",
                             size: .init(width: 500, height: 320), scheme: scheme) { MacVersionChoice(session: session) }
        }
        func clickChoice(offsetFromCenter: CGFloat) throws {
            let sheet = try XCTUnwrap(window.attachedSheet)
            let scroll = try XCTUnwrap(firstView(NSScrollView.self, in: XCTUnwrap(sheet.contentView)))
            let frame = scroll.convert(scroll.bounds, to: nil)
            try click(sheet, at: CGPoint(x: frame.midX, y: frame.midY + offsetFromCenter))
        }
        try clickChoice(offsetFromCenter: 40)
        try await waitFor("Version list not presented") { session.versionChoice.prompt?.needsIntroduction == false }
        for scheme in [ColorScheme.light, .dark] {
            try await render("Versions-\(scheme == .light ? "light" : "dark")-500",
                             size: .init(width: 500, height: 380), scheme: scheme) { MacVersionChoice(session: session) }
        }
        let sheet = try XCTUnwrap(window.attachedSheet)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        sheet.sendEvent(escape)
        try await waitFor("Escape did not cancel version selection") { !session.busy && window.attachedSheet == nil }
        let cancelled = await negotiations()
        XCTAssertTrue(cancelled.isEmpty)
        XCTAssertNil(session.failure)
        XCTAssertNil(session.player)
        XCTAssertEqual(PlaybackSettingsStore(defaults: defaults).load().versionSelectionMode, .askEveryTime)
        session.play(item)
        try await waitFor("Ask every time did not reopen") { session.versionChoice.prompt != nil && window.attachedSheet != nil }
        let prompt = try XCTUnwrap(session.versionChoice.prompt)
        XCTAssertFalse(prompt.needsIntroduction)
        session.versionChoice.chooseVersion("first", promptID: intro.id)
        XCTAssertEqual(session.versionChoice.prompt?.id, prompt.id)
        XCTAssertEqual(prompt.selectedVersionID, "second")
        try clickChoice(offsetFromCenter: 18)
        try await waitFor("Chosen version never played") { !session.busy }
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)
        try await waitFor("Selected file did not advance") {
            player.engine.hasFirstFrameReadyForDisplay && player.engine.currentTime > 0.5 && player.state == .playing
        }
        session.closePlayer()
        try await waitFor("Version sheet did not close") { window.attachedSheet == nil }
        viewer.playback.settings.versionSelectionMode = .automatic
        session.play(item)
        try await waitFor("Automatic selection did not resolve") { !session.busy }
        XCTAssertNotNil(session.player)
        session.closePlayer()
        session.play(other)
        try await waitFor("Secondary account did not resolve") { !session.busy }
        XCTAssertNotNil(session.player)
        session.closePlayer()
        viewer.playback.settings.versionSelectionMode = .serverOrder
        session.play(other)
        try await waitFor("Server order did not resolve") { !session.busy }
        XCTAssertNotNil(session.player)
        session.closePlayer()
        let paths = await negotiations()
        XCTAssertEqual(paths.count, 4)
        for (path, expected) in zip(paths, [("u", "first"), ("u", "first"), ("v", "second"), ("v", "first")]) {
            XCTAssertTrue(path.contains("UserId=\(expected.0)"))
            XCTAssertTrue(path.contains("MediaSourceId=\(expected.1)"))
        }
        let household = try session.managementModel()
        let secondViewer = household.add(name: "Second viewer", activeAccountIDs: [library.account.id])
        try session.finishProfileEdit(household, reactivate: false)
        viewer.playback.settings.versionSelectionMode = .askEveryTime
        session.play(item)
        try await waitFor("Remembered version was not offered") { session.versionChoice.prompt != nil }
        let stale = try XCTUnwrap(session.versionChoice.prompt)
        XCTAssertEqual(stale.selectedVersionID, "first")
        session.select(profile: secondViewer.id)
        XCTAssertEqual(session.viewer?.profileID, secondViewer.id)
        session.versionChoice.chooseVersion("second", promptID: stale.id)
        XCTAssertNil(session.versionChoice.prompt)
        XCTAssertNil(session.viewer?.playback.settings.versionSelectionMode)
        XCTAssertFalse(session.busy)
        let afterSwitch = await negotiations()
        XCTAssertEqual(afterSwitch, paths)
        XCTAssertNil(session.failure)
    }

    func testAutoplayAsksBeforeOpeningNextEpisodeAndMatchesSeriesFormat() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let media = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")))
        let episodes = ["a", "b"].enumerated().map { index, id in
            """
            {"Id":"\(id)","Name":"Hidden plot \(index)","Type":"Episode","SeriesId":"show","SeasonId":"season",
             "SeriesName":"Golden hour","ParentIndexNumber":1,"IndexNumber":\(index + 1),"RunTimeTicks":350000000}
            """
        }
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            switch path {
            case "/Shows/show/Episodes": return .json(#"{"Items":[\#(episodes.joined(separator: ","))]}"#)
            case "/Users/u/Items" where request.target.contains("Ids=b"): return .json(#"{"Items":[\#(episodes[1])]}"#)
            case "/Users/u/Items/a": return .json(episodes[0])
            case "/Users/u/Items/b": return .json(episodes[1])
            case "/Items/a/PlaybackInfo", "/Items/b/PlaybackInfo":
                let id = path.contains("/a/") ? "a" : "b"
                return .json("""
                {"MediaSources":[
                  {"Id":"\(id)-hd","Name":"Hidden file HD","Container":"mp4","SupportsDirectPlay":true,
                   "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1280,"Height":720}]},
                  {"Id":"\(id)-full","Name":"Hidden file Full","Container":"mp4","SupportsDirectPlay":true,"Bitrate":5200000,
                   "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1920,"Height":1080}]}
                ]}
                """)
            case "/Videos/a/stream.mp4", "/Videos/b/stream.mp4":
                return MacPlaybackTests.mediaResponse(request, media: media, type: "video/mp4", etag: "episode")
            case "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped": return .init(status: 204)
            default: return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        addTeardownBlock { await listener.stop() }
        let server = MediaServer(id: "cinema", name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let viewer = try XCTUnwrap(session.viewer)
        viewer.playback.settings.autoPlayNextEpisode = true
        viewer.playback.settings.versionSelectionMode = .askEveryTime
        viewer.spoilers.settings.isEnabled = true
        let savedStreaming = viewer.playback.settings.streaming
        let playbackStore = PlaybackSettingsStore(defaults: defaults, namespace: viewer.namespace)
        let library = try XCTUnwrap(session.library)
        let season = try await library.provider.episodes(inSeason: "season", ofSeries: "show")
        let first = try XCTUnwrap(season.first).taggingSource(library.account.id)
        let window = NSWindow(contentViewController: NSHostingController(rootView: MacRootView(session: session)))
        window.isReleasedWhenClosed = false
        window.setContentSize(.init(width: 760, height: 480))
        window.orderFront(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close(); library.deactivate() }
        session.play(first, version: MediaVersion(id: "a-hd", height: 720, container: "mp4"))
        try await waitFor("Explicit episode pick did not start") { !session.busy }
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)
        try await waitFor("First episode never became seekable") {
            player.engine.hasFirstFrameReadyForDisplay && player.state == .playing && player.engine.duration > 30
        }
        let seek = try XCTUnwrap(player.seek(player.engine.duration - 1))
        await seek.value
        try await waitFor("EOF did not open the next episode’s file list") {
            session.versionChoice.prompt?.item.id == "b" && window.attachedSheet != nil
        }
        XCTAssertNil(session.player)
        let prompt = try XCTUnwrap(session.versionChoice.prompt)
        XCTAssertEqual(prompt.selectedVersionID, "b-hd")
        XCTAssertTrue(session.spoilers.shouldHideText(for: prompt.item))
        let premature = await listener.requests.filter {
            ($0.method == "POST" && $0.target.hasPrefix("/Items/b/PlaybackInfo")) || $0.target.hasPrefix("/Videos/b/")
        }
        XCTAssertTrue(premature.isEmpty)
        try await render("ProtectedVersions-dark-500", size: .init(width: 500, height: 380), scheme: .dark) {
            MacVersionChoice(session: session)
        }
        session.versionChoice.chooseVersion("b-full", promptID: prompt.id)
        try await waitFor("Second episode negotiation failed") { !session.busy }
        let next = try XCTUnwrap(session.player)
        XCTAssertEqual(next.engine.volume, 0)
        try await waitFor("Second episode did not advance") {
            next.state == .playing && next.engine.hasFirstFrameReadyForDisplay && next.engine.currentTime > 0.5
        }
        guard case .authenticatedHTTP(let source) = next.request?.playbackSource else {
            return XCTFail("Missing selected episode")
        }
        XCTAssertEqual(source.itemID, "b")
        XCTAssertEqual(source.mediaSourceID, "b-full")
        XCTAssertEqual(source.accountID, library.account.id)
        next.toggle()
        try await waitFor("Could not pause the next episode") { next.state == .paused && next.engine.duration > 20 }
        next.speed = 1.25
        next.subtitleDelay = 0.75
        let pausedSeek = try XCTUnwrap(next.seek(16))
        await pausedSeek.value
        try await waitFor("Paused seek did not land") { next.state == .paused && abs(next.engine.currentTime - 16) < 0.5 }
        let previousMenu = try XCTUnwrap(next.streamMenu)
        let initialID = try XCTUnwrap(previousMenu.selectedID)
        XCTAssertEqual(previousMenu.versions.first { $0.id == initialID }?.playbackMediaSourceID, "b-full")
        previousMenu.select(.version(initialID))
        previousMenu.select(.quality(.original))
        XCTAssertTrue(session.player === next)
        let host = try XCTUnwrap(window.contentView)
        next.reveal()
        func openOptions(dx: CGFloat = 0, dy: CGFloat = 0) throws {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let bounds = host.convert(host.bounds, to: nil)
            try queueClick(window, at: CGPoint(x: bounds.midX + 286 + dx, y: bounds.minY + 34 + dy))
        }
        var menuCapture: NSBitmapImageRep?
        try await choose("Version 1 · 720p", inspect: { menu in
            XCTAssertFalse(menu.items.contains { $0.title.contains("Hidden") })
            XCTAssertEqual(menu.items.filter { $0.title == "Version" }.count, 1)
            XCTAssertEqual(menu.item(withTitle: "Version 2 · 1080p")?.state, .on)
            if let window = NSApp.windows.first(where: { $0.isVisible && $0.level == .popUpMenu }),
               let frame = window.contentView?.superview, let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                frame.cacheDisplay(in: frame.bounds, to: bitmap)
                menuCapture = bitmap
            }
        }) { try openOptions(dy: 13) }
        if let menuCapture { try attach(menuCapture, name: "VersionMenu-dark-760") }
        try await waitFor("Changing the paused version did not finish") { !session.busy && session.player !== next }
        let replacement = try XCTUnwrap(session.player)
        try await waitFor("New version did not stay paused at the current position") {
            replacement.state == .paused && replacement.engine.hasFirstFrameReadyForDisplay &&
                abs(replacement.engine.currentTime - 16) < 0.5 && replacement.speed == 1.25
        }
        XCTAssertEqual(replacement.engine.volume, 0)
        XCTAssertEqual(replacement.subtitleDelay, 0.75)
        XCTAssertNil(session.versionChoice.prompt)
        previousMenu.select(.version(try XCTUnwrap(previousMenu.versions.first { $0.playbackMediaSourceID == "b-hd" }).id))
        XCTAssertTrue(session.player === replacement)
        replacement.toggle()
        try await waitFor("New file failed to resume") { replacement.state == .playing && replacement.engine.currentTime > 16.5 }
        let position = replacement.engine.currentTime
        let replacementMenu = try XCTUnwrap(replacement.streamMenu)
        XCTAssertEqual(replacementMenu.versions.first { $0.id == replacementMenu.selectedID }?.playbackMediaSourceID, "b-hd")
        replacementMenu.select(.version(try XCTUnwrap(replacementMenu.versions.first { $0.playbackMediaSourceID == "b-full" }).id))
        try await waitFor("Playing handoff did not finish") { !session.busy && session.player !== replacement }
        let resumed = try XCTUnwrap(session.player)
        XCTAssertEqual(resumed.engine.volume, 0)
        try await waitFor("Playing handoff lost the timeline") {
            resumed.state == .playing && resumed.engine.hasFirstFrameReadyForDisplay && resumed.engine.currentTime > position + 0.25
        }
        XCTAssertLessThan(resumed.engine.currentTime, position + 2)
        resumed.toggle()
        try await waitFor("Pause before quality change failed") { resumed.state == .paused }
        let paused = resumed.engine.currentTime
        resumed.reveal()
        try await choose("1080p · 8 Mbps", in: "Quality", inspect: { menu in
            XCTAssertEqual(menu.item(withTitle: "Maximum")?.state, .on)
        }) { try openOptions(dx: 13) }
        try await waitFor("Quality change reopened the version chooser or stalled") { !session.busy && session.player !== resumed }
        let limited = try XCTUnwrap(session.player)
        guard case .video(let video) = limited.request else { return XCTFail("Missing constrained request") }
        XCTAssertEqual(video.streamingOptions?.quality, .hd1080)
        XCTAssertEqual(try XCTUnwrap(video.streamingOptions?.startPosition), paused, accuracy: 0.5)
        XCTAssertFalse(video.isTranscoding)
        try await waitFor("Quality change lost paused position") {
            limited.state == .paused && limited.engine.hasFirstFrameReadyForDisplay &&
                abs(limited.engine.currentTime - paused) < 0.5 && limited.speed == 1.25
        }
        XCTAssertEqual(limited.engine.volume, 0)
        XCTAssertEqual(limited.streamMenu?.quality, .hd1080)
        XCTAssertEqual(viewer.playback.settings.streaming, savedStreaming)
        XCTAssertEqual(playbackStore.load().streaming, savedStreaming)
        XCTAssertNil(session.versionChoice.prompt)
        func editLimit(_ text: String, cancel: Bool) async throws {
            limited.reveal()
            try await choose("Custom…", in: "Quality", inspect: { menu in
                XCTAssertEqual(menu.items.filter { $0.state == .on }.map(\.title), ["1080p · 8 Mbps"])
            }) { try openOptions() }
            try await waitFor("Custom bitrate field did not receive focus") { window.attachedSheet?.firstResponder is NSTextView }
            let sheet = try XCTUnwrap(window.attachedSheet)
            let editor = try XCTUnwrap(sheet.firstResponder as? NSTextView)
            XCTAssertEqual(editor.string, "8000")
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            await Task.yield()
            XCTAssertEqual(editor.string, text)
            let content = try XCTUnwrap(sheet.contentView)
            content.layoutSubtreeIfNeeded()
            sheet.displayIfNeeded()
            let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try attach(bitmap, name: cancel ? "InvalidQuality-dark-460" : "CustomQuality-light-460")
            func key(_ value: String, code: UInt16) throws {
                let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber, context: nil,
                    characters: value, charactersIgnoringModifiers: value, isARepeat: false, keyCode: code))
                NSApp.sendEvent(event)
            }
            try key("\r", code: 36)
            if cancel {
                await Task.yield()
                XCTAssertTrue(window.attachedSheet === sheet && session.player === limited)
                try key("\u{1b}", code: 53)
            }
            try await waitFor("Custom quality editor did not close") { window.attachedSheet == nil }
        }
        viewer.appearance.theme = .dark
        try await editLimit("128", cancel: true)
        XCTAssertTrue(session.player === limited)
        XCTAssertEqual(limited.state, .paused)
        XCTAssertEqual(limited.engine.currentTime, paused, accuracy: 0.5)
        XCTAssertEqual(limited.streamMenu?.quality, .hd1080)
        XCTAssertEqual(playbackStore.load().streaming, savedStreaming)
        viewer.appearance.theme = .light
        try await editLimit("6500", cancel: false)
        try await waitFor("Custom limit did not resume paused playback") {
            guard let player = session.player, player !== limited else { return false }
            return player.engine.hasFirstFrameReadyForDisplay && player.state == .paused && player.canChangeStream
        }
        let custom = try XCTUnwrap(session.player)
        guard case .video(let adjusted) = custom.request else { return XCTFail("Missing custom request") }
        XCTAssertEqual(adjusted.streamingOptions?.quality, try .custom(maximumHeight: 1080, bitrateKbps: 6500))
        XCTAssertEqual(custom.engine.currentTime, paused, accuracy: 0.5)
        XCTAssertEqual(custom.engine.volume, 0)
        XCTAssertEqual(custom.speed, 1.25)
        XCTAssertEqual(custom.subtitleDelay, 0.75)
        XCTAssertEqual(custom.streamMenu?.quality, adjusted.streamingOptions?.quality)
        XCTAssertEqual(viewer.playback.settings.streaming, savedStreaming)
        XCTAssertEqual(playbackStore.load().streaming, savedStreaming)
        XCTAssertNil(session.versionChoice.prompt)
        let requests = await listener.requests.filter { $0.method == "POST" && $0.target.hasPrefix("/Items/b/PlaybackInfo") }
        XCTAssertEqual(requests.count, 5)
        for (request, id) in zip(requests, ["b-full", "b-hd", "b-full", "b-full", "b-full"]) {
            XCTAssertTrue(request.target.contains("MediaSourceId=\(id)"))
        }
    }

    func testQualityChangePlaysBoundedHLSAndReleasesItBeforeReturningToOriginal() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func fixture(_ name: String, _ ext: String) throws -> Data {
            try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext)))
        }
        let original = try fixture("glow-hd", "mp4")
        let initialization = try fixture("iptv-init", "mp4")
        let segment = try fixture("iptv-segment-0", "m4s")
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            switch path {
            case "/Users/u/Items/film":
                return .json(#"{"Id":"film","Name":"Golden hour","Type":"Movie","RunTimeTicks":350000000}"#)
            case "/Items/film/PlaybackInfo":
                struct Limits: Decodable { let MaxStreamingBitrate: Int? }
                guard let options = try? JSONDecoder().decode(Limits.self, from: request.body) else { return .init(status: 400) }
                let bitrate = options.MaxStreamingBitrate
                let conversion = bitrate == 2_000_000
                let decision = conversion
                    ? #""PlaySessionId":"limited","#
                    : #""PlaySessionId":"direct","#
                let offer = conversion
                    ? #""TranscodingUrl":"/Videos/film/master.m3u8?VideoCodec=h264&AudioCodec=aac","#
                    : ""
                let base = conversion ? 20 : 10
                let named = bitrate == 20_000_000 ? "Other" : "Signs"
                return .json("""
                {\(decision)"MediaSources":[{"Id":"cut","Container":"mp4","Bitrate":5200000,
                \(offer)"SupportsDirectPlay":true,"SupportsTranscoding":\(bitrate != 500_000),
                "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1920,"Height":1080},
                {"Index":\(base),"Type":"Subtitle","Title":"Full","Language":"eng","Codec":"subrip","IsExternal":true},
                {"Index":\(base + 1),"Type":"Subtitle","Title":"\(named)","Language":"eng","Codec":"subrip","IsExternal":true},
                {"Index":\(base + 2),"Type":"Subtitle","Title":"Lyrics","Language":"eng","Codec":"subrip","IsExternal":true}]}]}
                """)
            case _ where path.contains("/Subtitles/"):
                guard let id = path.split(separator: "/").first(where: { Int($0) != nil }) else { return .init(status: 404) }
                let data = Data("1\n00:00:00,000 --> 00:00:30,000\nCaption \(id)\n\n".utf8)
                return MacPlaybackTests.mediaResponse(request, media: data, type: "application/x-subrip", etag: "subtitle-\(id)")
            case "/Videos/film/stream.mp4":
                return MacPlaybackTests.mediaResponse(request, media: original, type: "video/mp4", etag: "original")
            case "/Videos/film/master.m3u8":
                let playlist = """
                #EXTM3U
                #EXT-X-VERSION:7
                #EXT-X-TARGETDURATION:12
                #EXT-X-PLAYLIST-TYPE:VOD
                #EXT-X-MAP:URI="init.mp4"
                #EXTINF:12,
                segment.m4s
                #EXT-X-ENDLIST

                """
                return .init(headers: ["Content-Type": "application/vnd.apple.mpegurl"], body: Data(playlist.utf8))
            case "/Videos/film/init.mp4", "/Videos/film/segment.m4s":
                return MacPlaybackTests.mediaResponse(request, media: path.hasSuffix("init.mp4") ? initialization : segment,
                                                      type: "video/mp4", etag: "\"\(path)\"")
            case "/Sessions/Playing/Stopped" where String(decoding: request.body, as: UTF8.self).contains("direct"):
                return .init(status: 400)
            case "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped", "/Videos/ActiveEncodings":
                return .init(status: 204)
            default: return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        addTeardownBlock { await listener.stop() }
        let server = MediaServer(id: "cinema", name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        let window = NSWindow(contentViewController: NSHostingController(rootView: MacRootView(session: session)))
        window.isReleasedWhenClosed = false
        window.setContentSize(.init(width: 760, height: 480))
        window.orderFront(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close(); library.deactivate() }
        session.play(MediaItem(id: "film", title: "Golden hour", kind: .movie), version: MediaVersion(id: "cut"))
        try await waitFor("Original negotiation stalled") { !session.busy }
        let first = try XCTUnwrap(session.player)
        try await waitFor("Original file did not play") {
            first.state == .playing && first.engine.hasFirstFrameReadyForDisplay && first.engine.currentTime > 1
        }
        XCTAssertEqual(first.engine.volume, 0)
        try await waitFor("Initial Home refresh did not finish") { library.loaded }
        for (id, secondary) in [(11, false), (12, true)] {
            let track = try XCTUnwrap(first.sidecars.first { $0.id == id })
            first.selectMenuTrack(.init(track: track, title: track.displayTitle), secondary: secondary)
        }
        try await waitFor("The original named files didn't decode") {
            first.engine.subtitleCues.first?.text == "Caption 11" && first.engine.secondarySubtitleCues.first?.text == "Caption 12"
        }
        first.subtitleDelay = 0.75
        let revision = library.revision
        let before = await listener.requests.count
        let position = first.engine.currentTime
        try XCTUnwrap(first.streamMenu).select(.quality(.hd720))
        try await waitFor("Quality limit did not negotiate") { !session.busy && session.player !== first }
        let limited = try XCTUnwrap(session.player)
        guard case .video(let video) = limited.request else { return XCTFail("Missing rendition") }
        XCTAssertTrue(video.isTranscoding)
        XCTAssertEqual(video.startPosition, position, accuracy: 0.5)
        XCTAssertEqual(limited.engine.volume, 0)
        try await waitFor("Converted stream did not play") {
            limited.state == .playing && limited.engine.hasFirstFrameReadyForDisplay && limited.engine.currentTime > position + 0.5
        }
        XCTAssertEqual(video.streamingOptions?.subtitleTrack?.sourceTitle, "Signs")
        XCTAssertEqual(video.streamingOptions?.subtitlesOff, false)
        try await waitFor("The rendition did not load both renewed sidecar URLs") {
            limited.engine.subtitleCues.first?.text == "Caption 21" && limited.engine.secondarySubtitleCues.first?.text == "Caption 22"
        }
        XCTAssertEqual(limited.subtitleDelay, 0.75)
        limited.toggle()
        try await waitFor("Rendition didn't pause") { limited.state == .paused }
        let returnPosition = limited.engine.currentTime
        try XCTUnwrap(limited.streamMenu).select(.quality(.original))
        try await waitFor("Returning to Maximum did not finish") { !session.busy && session.player !== limited }
        let resumed = try XCTUnwrap(session.player)
        try await waitFor("Maximum didn't restore both files while paused") {
            resumed.state == .paused && resumed.engine.hasFirstFrameReadyForDisplay &&
                resumed.engine.subtitleCues.first?.text == "Caption 11" && resumed.engine.secondarySubtitleCues.first?.text == "Caption 12"
        }
        XCTAssertEqual(resumed.engine.currentTime, returnPosition, accuracy: 0.5)
        XCTAssertEqual(resumed.subtitleDelay, 0.75)
        resumed.toggle()
        try await waitFor("Maximum did not resume") { resumed.state == .playing && resumed.engine.currentTime > returnPosition }
        XCTAssertEqual(resumed.engine.volume, 0)
        XCTAssertEqual(try XCTUnwrap(resumed.request?.startPosition), returnPosition, accuracy: 0.5)
        let requests = await listener.requests
        let homeRequests = requests.dropFirst(before).filter {
            $0.target.hasPrefix("/Users/u/Views") || $0.target.hasPrefix("/Users/u/Items/Resume")
                || $0.target.hasPrefix("/Users/u/Items/Latest") || $0.target.hasPrefix("/Shows/NextUp")
        }
        XCTAssertEqual(homeRequests.count, 0)
        XCTAssertEqual(library.revision, revision)
        let playlist = try XCTUnwrap(requests.first { $0.target.hasPrefix("/Videos/film/master.m3u8") })
        XCTAssertTrue(playlist.target.contains("MaxHeight=720"))
        XCTAssertTrue(playlist.target.contains("MaxStreamingBitrate=2000000"))
        XCTAssertTrue(requests.contains { $0.target.hasPrefix("/Videos/film/segment.m4s") })
        let rejectedStop = try XCTUnwrap(requests.firstIndex {
            $0.target.hasPrefix("/Sessions/Playing/Stopped") && String(decoding: $0.body, as: UTF8.self).contains("direct")
        })
        let fallback = requests.indices.filter { requests[$0].method == "DELETE" && requests[$0].target.contains("playSessionId=direct") }
        XCTAssertEqual(fallback.count, 1)
        XCTAssertLessThan(rejectedStop, try XCTUnwrap(fallback.first))
        XCTAssertLessThan(try XCTUnwrap(fallback.first), try XCTUnwrap(requests.firstIndex { $0.target.hasPrefix("/Videos/film/master.m3u8") }))
        let releases = requests.indices.filter { requests[$0].method == "DELETE" && requests[$0].target.contains("playSessionId=limited") }
        XCTAssertEqual(releases.count, 1)
        XCTAssertLessThan(try XCTUnwrap(releases.first), try XCTUnwrap(requests.lastIndex { $0.target.hasPrefix("/Items/film/PlaybackInfo") }))
        try XCTUnwrap(resumed.streamMenu).select(.quality(.hd1080High))
        try await waitFor("Losing Signs also lost the secondary file") {
            session.player !== resumed && session.player?.engine.secondarySubtitleCues.first?.text == "Caption 12"
        }
        let missing = try XCTUnwrap(session.player)
        XCTAssertNil(missing.engine.activeSubtitleTrackIndex)
        XCTAssertEqual(missing.sidecars.map(\.sourceTitle), ["Full", "Other"])
        missing.selectSubtitleOff(secondary: false)
        missing.selectSubtitleOff(secondary: true)
        try XCTUnwrap(missing.streamMenu).select(.quality(.hd1080))
        try await waitFor("Off did not survive the next quality switch") {
            session.player !== missing && session.player?.state == .playing && session.player?.canChangeStream == true
        }
        let off = try XCTUnwrap(session.player)
        guard case .video(let offRequest) = off.request else { return XCTFail("Missing replacement request") }
        XCTAssertEqual(offRequest.streamingOptions?.subtitlesOff, true)
        XCTAssertNil(off.engine.activeSubtitleTrackIndex)
        XCTAssertNil(off.engine.activeSecondarySubtitleTrackIndex)
        XCTAssertEqual(off.sidecars.count, 3)
        let beforeRefusal = await listener.requests.count
        try XCTUnwrap(off.streamMenu).select(.quality(.low))
        try await waitFor("Refused quality did not surface a failure") { !session.busy && session.failure != nil }
        XCTAssertNil(session.player)
        try await waitFor("Returning to the library did not refresh watch history") { library.revision != revision }
        let remaining = await listener.requests.dropFirst(beforeRefusal)
        XCTAssertFalse(remaining.contains { $0.target.hasPrefix("/Videos/film/") })
    }

    func testCompletedDetailDownloadConfirmsOnlyTheSelectedCopyForTheCurrentViewer() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let storage = MacPlaybackTests.TemporaryStorage(root: directory)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: suite, name: "Library", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")),
                                 provider: .jellyfin)
        try session.connect(.init(server: server, userID: "viewer", userName: "Viewer", deviceID: suite, accessToken: "fixture"))
        let owner = try XCTUnwrap(session.library)
        let downloads = try MacDownloads(library: owner, profileID: session.profileID,
                                         store: DurableLocalStateStore(secureStore: InMemorySecureStore()),
                                         storageOverride: storage, observer: StaticDownloadNetworkObserver(.unsatisfied),
                                         notificationClient: DownloadNotificationClientStub())
        defer { downloads.retire(); session.library?.deactivate() }
        let account = owner.account
        let movie = MediaItem(id: "movie", title: "Crossing", kind: .movie, sourceAccountID: account.id)
        let version = MediaVersion(id: "4k", sourceItemID: "alternate", sourceAccountID: account.id)
        func saved(_ id: String) throws -> DownloadedMediaRecord {
            let record = DownloadedMediaRecord(
                identity: .sameItemID("alternate"), versionID: id, versionLabel: id, sourceKind: .managedHTTP,
                status: .completed, managedHTTPSource: .init(provider: .jellyfin, accountID: account.id,
                                                            itemID: "alternate", mediaSourceID: id),
                localFileName: "saved.mp4", snapshot: .init(title: movie.title, kind: .movie, sourceAccountID: account.id,
                                                           sourceItemID: "alternate", sourceUserID: account.userID))
            try FileManager.default.createDirectory(at: storage.pinnedFolderURL(forKey: record.identityKey),
                                                    withIntermediateDirectories: true)
            try Data(id.utf8).write(to: storage.pinnedFileURL(for: record))
            return record
        }
        let other = try saved("hd")
        let selected = try saved("4k")
        _ = try await downloads.registry.beginDownloads([other, selected])
        await downloads.reload()
        let alternate = MediaItem(id: "alternate", title: movie.title, kind: .movie, sourceAccountID: account.id)
        XCTAssertNil(downloads.detailRecord(for: alternate, version: nil))
        XCTAssertEqual(downloads.detailRecord(for: alternate.selectingVersion("hd"), version: nil)?.identityKey, other.identityKey)
        XCTAssertNil(downloads.detailRecord(for: alternate.selectingVersion("missing"), version: nil))
        let window = offscreenWindow(size: .init(width: 540, height: 320))
        defer { window.close() }
        func action(_ version: MediaVersion) -> some View {
            MacDownloadAction(downloads: downloads, item: movie, version: version)
                .id(version.id)
                .environment(session).environment(\.macHeroControlSize, .extraLarge)
                .environment(\.locale, Locale(identifier: "en_US"))
        }
        let host = NSHostingView(rootView: action(version))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        func requestRemoval() async throws -> NSWindow {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            let frame = host.convert(host.bounds, to: nil)
            try await choose("Remove Download", inspect: { menu in
                XCTAssertNotNil(menu.item(withTitle: "Play Download"))
                XCTAssertNotNil(menu.item(withTitle: "Download Options"))
            }) { try click(window, at: .init(x: frame.midX, y: frame.midY)) }
            try await waitFor("Missing download removal confirmation") { window.attachedSheet != nil }
            return try XCTUnwrap(window.attachedSheet)
        }
        func removeButton(_ view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == "Remove" { return button }
            return view.subviews.lazy.compactMap { removeButton($0) }.first
        }
        let cancel = try await requestRemoval()
        cancel.cancelOperation(nil)
        try await waitFor("Cancel did not close the confirmation") { window.attachedSheet == nil }
        XCTAssertEqual(downloads.records.count, 2)
        XCTAssertEqual(try Data(contentsOf: storage.pinnedFileURL(for: selected)), Data("4k".utf8))
        let confirm = try await requestRemoval()
        try XCTUnwrap(removeButton(XCTUnwrap(confirm.contentView))).performClick(nil)
        try await waitFor("Only the chosen file should be removed") {
            window.attachedSheet == nil && downloads.records.map(\.identityKey) == [other.identityKey]
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try storage.pinnedFileURL(for: selected).path))
        host.rootView = action(.init(id: "qualified", sourceItemID: "alternate",
                                     sourceAccountID: account.id, providerMediaSourceID: "hd"))
        let stale = try await requestRemoval()
        let remove = try XCTUnwrap(removeButton(XCTUnwrap(stale.contentView)))
        session.addProfile(named: "Guest")
        XCTAssertNotEqual(session.profileID, owner.profileID)
        XCTAssertFalse(downloads.available)
        remove.performClick(nil)
        try await waitFor("Stale confirmation did not close") { window.attachedSheet == nil }
        let remaining = await downloads.registry.all()
        XCTAssertEqual(remaining.map(\.identityKey), [other.identityKey])
        XCTAssertEqual(try Data(contentsOf: storage.pinnedFileURL(for: other)), Data("hd".utf8))
    }

    func testDownloadedEpisodeKeepsSelectedVersionAndHidesSpoilersOffline() async throws {
        let wasOffline = OfflineMode.shared.isEnabled
        defer { OfflineMode.shared.setEnabled(wasOffline) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let media = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")))
        let endpoint = MacPlaybackTests.OriginalFixture()
        await endpoint.reconnect()
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path == "/Users/fixture/Items/alternate" {
                return .json("""
                {"Id":"alternate","Name":"The final ascent","Type":"Episode","RunTimeTicks":350000000,
                 "MediaSources":[{"Id":"other","MediaStreams":[
                    {"Index":3,"Type":"Subtitle","Codec":"subrip","Language":"deu","IsExternal":true}]},
                  {"Id":"source","MediaStreams":[
                    {"Index":4,"Type":"Subtitle","Codec":"subrip","Language":"eng","IsExternal":true},
                    {"Index":5,"Type":"Subtitle","Codec":"subrip","Language":"fra","IsExternal":true}]}]}
                """)
            }
            if path.hasPrefix("/Videos/alternate/source/Subtitles/") {
                let label = path.contains("/4/") ? "English" : "French"
                let cues = "1\n00:00:00,000 --> 00:00:05,000\n\(label) early\n\n2\n00:00:10,000 --> 00:00:20,000\n\(label) late\n\n"
                return .init(headers: ["Content-Type": "application/x-subrip"], body: Data(cues.utf8))
            }
            return await endpoint.response(request, media: media)
        }
        addTeardownBlock { await listener.stop() }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let server = MediaServer(id: "library", name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: server, userID: "fixture", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        let viewer = try XCTUnwrap(session.viewer)
        viewer.spoilers.settings.isEnabled = true
        viewer.subtitleBehavior.settings.subtitleMode = .off
        let downloads = try MacDownloads(library: library, profileID: session.profileID,
                                         store: DurableLocalStateStore(secureStore: InMemorySecureStore()),
                                         storageOverride: MacPlaybackTests.TemporaryStorage(root: directory))
        let observation = Task { await downloads.observe() }
        defer { observation.cancel(); downloads.retire(); session.closePlayer(); library.deactivate() }
        let episode = MediaItem(id: "primary", title: "The final ascent", kind: .episode, parentTitle: "On the ridge",
                                seasonNumber: 2, episodeNumber: 4, seriesID: "ridge", seasonID: "winter", runtime: 35)
        let version = MediaVersion(id: "combined", name: episode.title, height: 1080, container: "mp4",
                                   sourceItemID: "alternate", sourceAccountID: library.account.id, providerMediaSourceID: "source")
        await downloads.save(episode, version: version)
        XCTAssertNil(downloads.failure)
        try await waitFor("Episode transfer did not finish") { downloads.records.first?.status.isActive == false }
        try await waitFor("Episode subtitle transfer did not finish") { downloads.records.first?.subtitleStatus != nil }
        let record = try XCTUnwrap(downloads.records.first)
        XCTAssertEqual(record.status, .completed)
        XCTAssertEqual(record.subtitleStatus, .saved)
        XCTAssertEqual(record.snapshot.sourceItemID, "alternate")
        XCTAssertEqual(record.snapshot.isPlayed, false)
        XCTAssertEqual(record.managedHTTPSource?.mediaSourceID, "source")
        XCTAssertNotNil(record.versionLabel)
        let label = MacDownloadLabel(record, spoilers: session.spoilers)
        XCTAssertEqual(label.title, episode.parentTitle)
        XCTAssertEqual(label.detail, episode.seasonEpisodeLabel)
        var partial = record
        partial.snapshot.seasonNumber = nil
        let masked = String(localized: session.spoilers.maskedTitle(for: episode))
        XCTAssertEqual(MacDownloadLabel(partial, spoilers: session.spoilers).detail, masked)
        partial.snapshot.seriesTitle = nil
        XCTAssertEqual(MacDownloadLabel(partial, spoilers: session.spoilers).title, masked)
        XCTAssertNil(MacDownloadLabel(partial, spoilers: session.spoilers).detail)
        let paths = await listener.requests.map(\.target)
        XCTAssertTrue(paths.contains { $0.hasPrefix("/Videos/alternate/stream.mp4") })
        XCTAssertEqual(paths.filter { $0.contains("/Subtitles/") }.count, 2)
        XCTAssertFalse(paths.contains { $0.contains("/other/Subtitles/") })
        await listener.stop()
        OfflineMode.shared.setEnabled(true)
        for scheme in [ColorScheme.light, .dark] {
            let width = scheme == .light ? 760 : 1240
            try await render("Downloads-\(scheme == .light ? "light" : "dark")-\(width)",
                             size: .init(width: CGFloat(width), height: scheme == .light ? 480 : 800), scheme: scheme) {
                MacDownloadsView(downloads: downloads).environment(session).background { MacPageBackground() }
            }
        }
        await downloads.play(record, session: session)
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)
        XCTAssertEqual(player.title, String(localized: session.spoilers.maskedTitle(for: episode)))
        viewer.spoilers.settings.isEnabled = false
        XCTAssertEqual(player.title, episode.title)
        viewer.spoilers.settings.isEnabled = true
        XCTAssertEqual(player.title, String(localized: session.spoilers.maskedTitle(for: episode)))
        guard case .video(let request) = player.request else { return XCTFail("Expected downloaded video") }
        XCTAssertEqual(request.item.selectedVersionID, version.id)
        XCTAssertEqual(request.item.id, "alternate")
        XCTAssertEqual(request.item.parentTitle, episode.parentTitle)
        XCTAssertEqual(request.item.seasonEpisodeLabel, episode.seasonEpisodeLabel)
        XCTAssertTrue(try XCTUnwrap(request.streamURL).isFileURL)
        try await render("Offline-dark-760", size: .init(width: 760, height: 480), scheme: .dark, beforeCapture: {
            try await self.waitFor("Offline episode did not advance") {
                player.engine.hasFirstFrameReadyForDisplay && player.engine.currentTime > 1
            }
            try await self.verifyDownloadedCaptions(player, beside: XCTUnwrap(request.streamURL))
        }) { MacPlayerView(player: player, close: session.closePlayer) }
        session.closePlayer()
        await player.stop()?.value
        let updated = await downloads.registry.record(forKey: record.identityKey)
        XCTAssertGreaterThan(try XCTUnwrap(updated?.snapshot.resumePosition), 0)
        XCTAssertEqual(updated?.snapshot.isPlayed, false)
        await downloads.play(try XCTUnwrap(updated), session: session)
        let replay = try XCTUnwrap(session.player)
        XCTAssertEqual(replay.engine.volume, 0)
        try await render("OfflineResume-dark-760", size: .init(width: 760, height: 480), scheme: .dark, beforeCapture: {
            try await self.waitFor("Downloaded episode did not resume") {
                replay.engine.hasFirstFrameReadyForDisplay && replay.state == .playing && replay.engine.duration > 3
            }
        }, beforeClose: {
            let seek = try XCTUnwrap(replay.seek(replay.engine.duration - 2))
            await seek.value
            try await self.waitFor("End of the episode did not close playback") { session.player == nil }
        }) {
            MacPlayerView(player: replay, close: session.closePlayer, ended: { session.finished(replay) })
        }
        await replay.stop()?.value
        try await waitFor("Watched state did not reach Downloads") { downloads.records.first?.snapshot.isPlayed == true }
        XCTAssertEqual(downloads.records.first?.snapshot.resumePosition, 0)
        let watched = MacDownloadLabel(try XCTUnwrap(downloads.records.first), spoilers: session.spoilers)
        XCTAssertTrue(watched.detail?.contains(episode.title) == true)
        await downloads.remove(record)
    }

    private func verifyDownloadedCaptions(_ player: MacPlayer, beside media: URL) async throws {
        player.toggle()
        try await waitFor("Could not pause downloaded episode") { player.state == .paused }
        let host = try XCTUnwrap(bitmapWindow.contentView)
        XCTAssertEqual(player.sidecars.count, 2)
        for (language, label) in [("en", "English"), ("fr", "French")] {
            let track = try XCTUnwrap(player.sidecars.first { LanguageMatch.matches($0.language, language) })
            guard case .localFile(let file) = track.deliverySource else { return XCTFail("Expected a saved caption file") }
            XCTAssertEqual(file.deletingLastPathComponent(), media.deletingLastPathComponent())
            player.selectMenuTrack(.init(track: track, title: track.displayTitle), secondary: false)
            try await waitFor("Could not decode saved \(label) captions") {
                player.engine.subtitleCues.first?.text == "\(label) early"
            }
            for (position, line) in [(12.0, "late"), (7.0, ""), (2.0, "early")] {
                let seek = try XCTUnwrap(player.seek(position))
                await seek.value
                try await waitFor("Offline seek did not settle") {
                    player.state == .paused && player.pendingPosition == nil && abs(player.engine.currentTime - position) < 0.5
                }
                if line.isEmpty {
                    let bitmap = try renderedShelf(host)
                    let recognition = VNRecognizeTextRequest()
                    try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([recognition])
                    let text = try XCTUnwrap(recognition.results).compactMap { $0.topCandidates(1).first?.string }
                    XCTAssertFalse(text.contains { $0.contains("early") || $0.contains("late") }, "Stale caption in the gap: \(text)")
                } else {
                    _ = try await renderedPoint("\(label) \(line)", in: host)
                }
            }
        }
        player.selectSubtitleOff(secondary: false)
        try await waitFor("Saved captions did not turn off") {
            player.engine.activeSubtitleTrackIndex == nil && player.engine.subtitleCues.isEmpty
        }
        XCTAssertEqual(player.engine.volume, 0)
    }

    func testProtectedSeriesArtRejectsResizedEpisodeAliasesButKeepsPlexParentArt() throws {
        func protected(_ item: MediaItem, portrait: Bool) -> [ArtworkReference] {
            MacEpisodeArtwork(item, candidates: item.artworkReferences(for: .episodeThumbnail),
                              spoilers: .init(isEnabled: true, mode: .placeholder), portrait: portrait).candidates
        }
        let still = try XCTUnwrap(URL(string: "https://example.invalid/Items/episode/Images/Primary?maxWidth=560"))
        let resized = try XCTUnwrap(URL(string: "https://example.invalid/Items/episode/Images/Primary?maxWidth=240"))
        var item = MediaItem(id: "e", title: "Finale", kind: .episode, posterURL: still, seriesPosterURL: resized)
        item.fallbackArtworkURL = still
        XCTAssertTrue(protected(item, portrait: true).isEmpty)
        let parent = try XCTUnwrap(URL(string: "https://example.invalid/photo/:/transcode?width=1280&url=parent"))
        item.posterURL = URL(string: "https://example.invalid/photo/:/transcode?width=560&url=episode")
        item.seriesPosterURL = URL(string: "https://example.invalid/photo/:/transcode?width=900&url=episode")
        item.backdropURL = parent
        item.fallbackArtworkURL = parent
        XCTAssertEqual(protected(item, portrait: true), [.remote(parent)])
        item.fallbackArtworkURL = nil
        item.seriesPosterURL = parent
        XCTAssertTrue(protected(item, portrait: false).isEmpty)
        let revision = CredentialRevision()
        item.posterURL = AuthenticatedArtworkReference(accountID: "a", credentialRevision: revision, resourceID: "e", size: 320).url
        item.seriesPosterURL = AuthenticatedArtworkReference(accountID: "a", credentialRevision: revision, resourceID: "e", size: 480).url
        XCTAssertTrue(protected(item, portrait: true).isEmpty)
    }

    func testSpoilerProtectionUsesSeriesArtWithoutRequestingTheEpisode() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let blue = try XCTUnwrap(ImageRenderer(content: Rectangle().fill(Color.blue.gradient)
            .frame(width: 760, height: 400)).nsImage?.tiffRepresentation)
        let still = try XCTUnwrap(ImageRenderer(content: Color.orange.overlay {
            Image(systemName: "sun.max.fill").font(.system(size: 140)).foregroundStyle(.white)
        }.frame(width: 760, height: 400)).nsImage?.tiffRepresentation)
        let listener = try LoopbackHTTPServer { request in
            .init(headers: ["Content-Type": "image/tiff"], body: request.target == "/series" ? blue : still)
        }
        addTeardownBlock { await listener.stop() }
        let address = try await listener.start()
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "library", name: "Cinema", baseURL: address, provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        let viewer = try XCTUnwrap(session.viewer)
        defer { library.deactivate() }
        library.loaded = true
        library.hero.settings.sources = [.continueWatching]
        library.hero.settings.autoAdvance = false
        library.hero.settings.showsRatings = true
        library.home.continueWatchingArtworkStyle = .thumbnail
        library.home.setGlobalRowEnabled(false, for: .watchlist)
        library.home.setGlobalRowEnabled(true, for: .recentlyAdded)
        let series = address.appendingPathComponent("series")
        let image = address.appendingPathComponent("episode")
        var episode = MediaItem(id: "e1", title: "Race to the summit", kind: .episode,
                                overview: "The team makes a surprising discovery.", parentTitle: "On the ridge",
                                seasonNumber: 1, episodeNumber: 3, officialRating: "TV-G", runtime: 1800,
                                posterURL: image, backdropURL: image)
        episode.logoURL = address.appendingPathComponent("logo")
        episode.seriesPosterURL = image.appending(queryItems: [URLQueryItem(name: "maxWidth", value: "400")])
        episode.fallbackArtworkURL = series
        episode.ratings = [.init(source: .imdb, value: 8.2, scale: .outOfTen)]
        episode = episode.taggingSource(library.account.id)
        viewer.spoilers.settings = .init(isEnabled: true, mode: .placeholder, hideRatingsUntilWatched: true)
        XCTAssertEqual(MacViewer(profileID: session.profileID, defaults: defaults).spoilers.settings, session.spoilers)
        XCTAssertEqual(MacViewer(profileID: "another", defaults: defaults).spoilers.settings, .default)
        enum State: String, CaseIterable { case placeholder, blur, started, finished }
        for state in State.allCases {
            if state == .blur { viewer.spoilers.settings.mode = .blur }
            if state == .started { episode.resumePosition = 600 }
            if state == .finished {
                episode.isPlayed = true
                episode.resumePosition = nil
                library.hero.settings.hideWatched = false
                episode.logoURL = nil
            }
            let expected = episode.isPlayed ? episode.title : String(localized: session.spoilers.maskedTitle(for: episode))
            XCTAssertEqual(session.spoilers.title(for: episode), expected)
            library.continuing = [episode]
            library.recent = [episode]
            let placeholder = state == .placeholder
            for pixels in [560, 2560] {
                _ = try await library.artwork.image(url: placeholder ? series : image, maxPixels: pixels,
                                                    library: library, blurred: state == .blur)
            }
            for scheme in [ColorScheme.light, .dark] {
                viewer.appearance.theme = scheme == .dark ? .dark : .light
                let size = scheme == .dark ? CGSize(width: 1240, height: 800) : CGSize(width: 760, height: 480)
                let label = "\(scheme == .dark ? "dark" : "light")-\(Int(size.width))"
                try await render("Spoiler\(state.rawValue.capitalized)-\(label)", size: size, scheme: scheme, inspect: { bitmap in
                    let scale = bitmap.pixelsWide / Int(size.width)
                    let pixel = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide - 40 * scale, y: 60 * scale)?.usingColorSpace(.sRGB))
                    let difference = pixel.blueComponent - pixel.redComponent
                    XCTAssertGreaterThan(placeholder ? difference : -difference, 0.2)
                    if !placeholder {
                        let middle = (bitmap.pixelsWide + 205 * scale) / 2
                        let y = Int(min(220, size.height * 0.3)) * scale
                        let blues = try (0...60).map { offset in
                            try XCTUnwrap(bitmap.colorAt(x: middle + offset * scale, y: y)?.usingColorSpace(.sRGB)).blueComponent
                        }
                        let edge = try XCTUnwrap(zip(blues, blues.dropFirst(3)).map { abs($0 - $1) }.max())
                        if state == .blur { XCTAssertLessThan(edge, 0.05) }
                        else { XCTAssertGreaterThan(edge, 0.15) }
                    }
                    try self.assertHeroBlendsIntoPage(bitmap, size: size)
                }) {
                    MacBrowser(library: library).environment(session).macAppearance(viewer.appearance)
                }
                if placeholder {
                    try await render("SpoilerSettings-\(scheme == .dark ? "dark" : "light")-760",
                                     size: .init(width: 760, height: 580), scheme: scheme, scrollToEnd: true) {
                        MacPlaybackSettings(session: session)
                    }
                }
            }
            let paths = await listener.requests.map(\.target)
            XCTAssertTrue(paths.contains("/series"))
            XCTAssertEqual(paths.contains { $0.hasPrefix("/episode") }, !placeholder)
            XCTAssertFalse(paths.contains("/logo"))
        }
    }

    @Observable fileprivate final class HeroSelection {
        var id: String? { didSet { if let id { history.append(id) } } }
        var history: [String] = []
        var changes: Int { history.count }
    }

    func testRapidHeroReversalFinishesEachManualMoveBeforeAutoAdvance() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish() }
        func art(_ color: Color) throws -> Data {
            let image = color.frame(width: 760, height: 384).overlay { Color.white.frame(width: 18, height: 100) }
            return try XCTUnwrap(ImageRenderer(content: image).nsImage?.tiffRepresentation)
        }
        let orange = try art(.orange), blue = try art(.blue)
        let server = try LoopbackHTTPServer { request in
            if request.target == "/missing" { return .init(status: 404) }
            if request.target == "/blue" {
                for await _ in gate.stream { break }
                return .init(headers: ["Content-Type": "image/tiff"], body: blue)
            }
            if request.target == "/orange" { return .init(headers: ["Content-Type": "image/tiff"], body: orange) }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let url = try await server.start()
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        try session.connect(.init(server: .init(id: "s", name: "Cinema", baseURL: url, provider: .jellyfin),
                                  userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.choosingServer = false
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        var titles = ["Golden hour", "Ocean currents", "Coastline"].enumerated().map { index, name in
            MediaItem(id: name, title: name, kind: .movie, backdropURL: url.appendingPathComponent(index == 1 ? "blue" : "orange"))
                .taggingSource(library.account.id)
        }
        titles[1].backdropURL = nil
        titles[1].artworkSelections = [.init(placement: .homeHero, references: [
            .remote(url.appendingPathComponent("missing")), .remote(url.appendingPathComponent("blue"))
        ])]
        _ = try await library.artwork.image(url: url.appendingPathComponent("orange"), maxPixels: 2560, library: library)
        var settings = HeroSettings.default
        settings.autoAdvance = true
        settings.autoAdvanceSeconds = 4
        @Bindable var selected = HeroSelection()
        let host = NSHostingView(rootView: ScrollView {
            MacHomeCarousel(titles: titles, settings: settings, obscured: false, reduceMotion: false, selectedID: $selected.id)
        }.environment(session).environment(\.appearsActive, true).environment(\.macTransparencyPreference, .off)
            .environment(\.themePalette, .dark).environment(\.colorScheme, .dark).background(Color.black))
        host.sizingOptions = []
        let window = heroActionPanel(size: .init(width: 760, height: 480))
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await waitFor("Inactive carousel") {
            selected.id == titles[0].stablePresentationID && firstView(MacHeroTrackingArea.Surface.self, in: host)?.page != nil
        }
        let y = host.bounds.height - DesktopHomeHero.height(in: host.bounds.height) / 2
        try click(window, at: .init(x: 730, y: y))
        let deadline = ContinuousClock.now + .seconds(3)
        while await !server.requests.contains(where: { $0.target == "/blue" }) {
            guard ContinuousClock.now < deadline else { return XCTFail("First move did not request artwork") }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(selected.id, titles[0].stablePresentationID, "Wait for the actual fallback before sliding")
        let left = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{f702}", charactersIgnoringModifiers: "\u{f702}", isARepeat: false, keyCode: 123))
        NSApp.sendEvent(left)
        let repeated = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{f702}", charactersIgnoringModifiers: "\u{f702}", isARepeat: true, keyCode: 123))
        for _ in 0..<8 { NSApp.sendEvent(repeated) }
        gate.continuation.finish()
        let completion = ContinuousClock.now + .seconds(3)
        var sawBlue = false
        var blends = 0
        while selected.changes < 3, ContinuousClock.now < completion {
            let frame = try await compositedFixture(window)
            let color = try XCTUnwrap(frame.colorAt(x: frame.pixelsWide / 4, y: frame.pixelsHigh / 4)?.usingColorSpace(.sRGB))
            let difference = color.blueComponent - color.redComponent
            if difference > 0.5 { sawBlue = true }
            if abs(difference) < 0.45, blends == (sawBlue ? 1 : 0) {
                try captureControl(frame, name: sawBlue ? "Hero-return" : "Hero-outbound")
                blends += 1
            }
        }
        _ = try await renderedPoint("Golden hour", in: host)
        XCTAssertTrue(sawBlue, "A rapid reversal must first reach the incoming artwork")
        XCTAssertEqual(blends, 2, "Both changes should animate, not jump")
        XCTAssertEqual(selected.history, [titles[0], titles[1], titles[0]].map(\.stablePresentationID))
        try click(window, at: .init(x: 730, y: y))
        try await waitFor("Held key repeats displaced the next deliberate input") { selected.changes >= 4 }
        XCTAssertEqual(selected.history.last, titles[1].stablePresentationID)
        let landed = try await compositedFixture(window)
        let pixel = try XCTUnwrap(landed.colorAt(x: landed.pixelsWide / 4, y: landed.pixelsHigh / 4)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(pixel.blueComponent - pixel.redComponent, 0.5)
        try captureControl(landed, name: "Hero-landed")
        let paths = await server.requests.map(\.target)
        XCTAssertEqual(paths.filter { $0 == "/missing" }.count, 1, "Landing must not restart artwork selection")
    }

    func testPendingHeroArtworkCannotReplaceASupersedingSelection() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let image = try XCTUnwrap(ImageRenderer(content: Color.blue.frame(width: 300, height: 120)).nsImage?.tiffRepresentation)
        let gate = AsyncStream.makeStream(of: Void.self)
        let requested = expectation(description: "Incoming backdrop requested")
        let server = try LoopbackHTTPServer { request in
            if request.target == "/pending" {
                requested.fulfill()
                for await _ in gate.stream { break }
            } else if request.target == "/missing" {
                return .init(status: 404)
            }
            return .init(headers: ["Content-Type": "image/tiff"], body: image)
        }
        addTeardownBlock { await server.stop() }
        defer { gate.continuation.finish() }
        let url = try await server.start()
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let source = MediaServer(id: "s", name: "Cinema", baseURL: url, provider: .jellyfin)
        try session.connect(UserSession(server: source, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.choosingServer = false
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let titles = ["first", "pending", "last", "missing"].map { name in
            MediaItem(id: name, title: name, kind: .movie, backdropURL: url.appendingPathComponent(name))
                .taggingSource(library.account.id)
        }
        _ = try await library.artwork.image(url: url.appendingPathComponent("first"), maxPixels: 2560, library: library)
        var settings = HeroSettings.default
        settings.autoAdvance = false
        @Bindable var selected = HeroSelection()
        func carousel(_ items: [MediaItem], reduceMotion: Bool = false) -> some View {
            ScrollView {
                MacHomeCarousel(titles: items, settings: settings, obscured: false,
                                reduceMotion: reduceMotion, selectedID: $selected.id)
            }.environment(session).environment(\.appearsActive, true)
        }
        let host = NSHostingView(rootView: carousel(titles))
        host.sizingOptions = []
        let window = previewWindow
        window.setContentSize(.init(width: 760, height: 480))
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await waitFor("No carousel") {
            selected.id == titles[0].stablePresentationID && firstView(MacHeroTrackingArea.Surface.self, in: host) != nil
        }
        let next = CGPoint(x: 730, y: 480 - DesktopHomeHero.height(in: 480) / 2)
        try click(window, at: next)
        await fulfillment(of: [requested], timeout: 3)
        XCTAssertEqual(selected.id, titles[0].stablePresentationID)
        let remaining = [titles[0], titles[2], titles[3]]
        host.rootView = carousel(remaining)
        host.layoutSubtreeIfNeeded()
        gate.continuation.finish()
        try click(window, at: next)
        try await waitFor("A removed target blocked the next title") { selected.id == titles[2].stablePresentationID }
        XCTAssertEqual(selected.changes, 2)
        try click(window, at: next)
        try await waitFor("Unavailable artwork left paging stuck") { selected.id == titles[3].stablePresentationID }
        host.rootView = carousel(remaining, reduceMotion: true)
        host.layoutSubtreeIfNeeded()
        try click(window, at: next)
        XCTAssertEqual(selected.id, titles[0].stablePresentationID, "Reduce Motion must commit without staging a slide")
        XCTAssertEqual(selected.changes, 4)
    }

    func testHomeKeepsArtworkTopAndPagesFromBothEdgesAcrossResizes() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "home", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.choosingServer = false
        let library = try XCTUnwrap(session.library)
        let viewer = try XCTUnwrap(session.viewer)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".tiff")
        defer { library.deactivate(); try? FileManager.default.removeItem(at: url) }
        let art = LinearGradient(colors: [.indigo, .purple, .orange], startPoint: .leading, endPoint: .trailing)
            .frame(width: 1280, height: 720)
            .overlay(alignment: .top) { Color.green.frame(height: 28) }
        try XCTUnwrap(ImageRenderer(content: art).nsImage?.tiffRepresentation).write(to: url)
        _ = try await library.artwork.image(url: url, maxPixels: 2560, library: library)
        let titles = ["Daybreak", "The mountain trail", "Coastline"].map { name in
            var item = MediaItem(id: name, title: name, kind: .movie,
                                 overview: "A journey through the mountains to the ocean.",
                                 productionYear: 2026, officialRating: "PG-13", genres: ["Adventure", "Drama"],
                                 runtime: 5_400, backdropURL: url)
            item.mediaInfo = .init(video: .init(width: 3840, videoRangeType: "DOVIWithHDR10"),
                                   audio: .init(codec: "eac3", channels: 6))
            return item.taggingSource(library.account.id)
        }
        var settings = HeroSettings.default
        settings.autoAdvance = false
        viewer.appearance.gradientEnabled = false
        @Bindable var selection = HeroSelection()
        func home(_ items: [MediaItem]) -> some View {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 24) {
                        MacHomeCarousel(titles: items, settings: settings, obscured: false,
                                        reduceMotion: false, selectedID: $selection.id)
                        Color.cyan.frame(height: 140)
                    }
                }
                .background { MacPageBackground() }
            }
            .environment(session).macAppearance(viewer.appearance).environment(\.appearsActive, true)
            .environment(\._accessibilityReduceTransparency, true)
        }
        let host = NSHostingView(rootView: home(titles))
        host.sizingOptions = []
        let window = previewWindow
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await waitFor("No initial hero selection") { selection.id == titles.first?.stablePresentationID }
        for scheme in [ColorScheme.light, .dark] {
            viewer.appearance.theme = scheme == .dark ? .dark : .light
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            for size in [CGSize(width: 760, height: 480), CGSize(width: 1240, height: 800), CGSize(width: 2300, height: 900)] {
                window.setContentSize(size)
                let height = DesktopHomeHero.height(in: size.height)
                let image = try await settledHero(in: host, scheme: scheme, playOrigin: .init(
                    x: DesktopMediaRailLayout.pageInset, y: height - 40 - 36))
                try attach(image, name: "HeroTop-\(scheme == .dark ? "dark" : "light")-\(Int(size.width))")
                let scale = image.pixelsWide / Int(size.width)
                for x in [8, Int(size.width / 2), Int(size.width) - 8] {
                    let top = try XCTUnwrap(image.colorAt(x: x * scale, y: 5 * scale)?.usingColorSpace(.sRGB))
                    XCTAssertGreaterThan(top.greenComponent - max(top.redComponent, top.blueComponent), 0.09, "Top marker at \(x), \(size)")
                }
                let peek = try XCTUnwrap(image.colorAt(x: 90 * scale, y: image.pixelsHigh - 12 * scale)?.usingColorSpace(.sRGB))
                XCTAssertGreaterThan(peek.blueComponent - peek.redComponent, 0.3, "Missing first row at \(size)")
                let y = size.height - height / 2
                for (x, target) in [(CGFloat(12), 2), (size.width - 12, 0)] {
                    try click(window, at: CGPoint(x: x, y: y))
                    try await waitFor("Edge \(x) did not wrap the carousel at \(size)") {
                        selection.id == titles[target].stablePresentationID
                    }
                    await Task.yield()
                    host.layoutSubtreeIfNeeded()
                }
            }
        }
        host.rootView = home([titles[0]])
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        let before = selection.changes
        for x in [CGFloat(30), host.bounds.width - 30] {
            try click(window, at: CGPoint(x: x, y: host.bounds.height - DesktopHomeHero.height(in: host.bounds.height) / 2))
        }
        XCTAssertEqual(selection.changes, before)
    }

    func testHeroResumeButtonFitsCompactMovieDurationWithoutShrinkingTheControl() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let movie = MediaItem(id: "movie", title: "Daybreak", kind: .movie, runtime: 6240)
        var resumed = movie
        resumed.resumePosition = 420
        let window = heroActionPanel(size: .init(width: 480, height: 120))
        defer { window.close() }
        let linearRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let space = try XCTUnwrap(NSColorSpace(cgColorSpace: linearRGB))
        func check(_ scheme: ColorScheme, opaque: Bool) async throws {
            let palette = ThemePalette.palette(for: .system, systemColorScheme: scheme)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            var size = CGSize.zero
            window.contentView = NSHostingView(rootView: HStack(spacing: 0) {
                MacHeroPlay(item: movie, detail: true, version: nil, quality: .original).frame(width: 240)
                MacHeroPlay(item: resumed, detail: false, version: nil, quality: .original)
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                    .frame(width: 240)
            }
            .frame(height: 120).background(palette.backgroundBase)
            .environment(session).environment(\.macHeroControlSize, .extraLarge)
            .environment(\.macTransparencyPreference, opaque ? .off : .on)
            .environment(\.themePalette, palette).environment(\.colorScheme, scheme).tint(palette.accent)
            .environment(\.locale, Locale(identifier: "en_US")))
            let image = try await activeHeroCapture(window)
            let name = "HeroResume-\(opaque ? "opaque" : "standard")-\(scheme)"
            try captureControl(image, name: name)
            XCTAssertLessThanOrEqual(size.width, 168, "Keep the full 1h 37m resume control compact")
            XCTAssertGreaterThan(size.width, 110, "Do not fall back to a text-only button")
            XCTAssertEqual(size.height, 36, accuracy: 2)
            let scale = window.backingScaleFactor
            for (label, range) in [("Play", 115..<144), ("1h 37m", 369..<419)] {
                var luminance: [CGFloat] = []
                for y in Int(52 * scale)..<Int(68 * scale) {
                    for x in Int(CGFloat(range.lowerBound) * scale)..<Int(CGFloat(range.upperBound) * scale) {
                        let color = try XCTUnwrap(image.colorAt(x: x, y: image.pixelsHigh - y)?.usingColorSpace(space))
                        luminance.append(0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent)
                    }
                }
                luminance.sort()
                let low = luminance[luminance.count * 5 / 100]
                let high = luminance[luminance.count * 95 / 100]
                XCTAssertGreaterThanOrEqual((high + 0.05) / (low + 0.05), 4.5, "\(name): \(label)")
                let fill = luminance[luminance.count / 2]
                XCTAssertEqual(fill > 0.5, scheme == .dark, "\(name): \(label) has the wrong tint")
            }
        }
        for scheme in [ColorScheme.light, .dark] {
            if #available(macOS 26, *) { try await check(scheme, opaque: false) }
            try await check(scheme, opaque: true)
        }
    }

    func testRubberBandKeepsHomeAndDetailArtworkAtTheWindowEdge() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "home", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".tiff")
        defer { library.deactivate(); try? FileManager.default.removeItem(at: url) }
        let picture = LinearGradient(colors: [.blue, .indigo], startPoint: .leading, endPoint: .trailing)
            .frame(width: 1280, height: 720)
        try XCTUnwrap(ImageRenderer(content: picture).nsImage?.tiffRepresentation).write(to: url)
        _ = try await library.artwork.image(url: url, maxPixels: 2560, library: library)
        let item = MediaItem(id: "film", title: "Daybreak", kind: .movie, backdropURL: url)
        let window = previewWindow
        window.setContentSize(.init(width: 760, height: 480))
        defer { window.orderOut(nil); window.contentView = nil }
        for detail in [false, true] {
            for reduced in [false, true] {
                let host = NSHostingView(rootView: ScrollView {
                    LazyVStack(spacing: 0) {
                        MacHero(item: item, detail: detail)
                        Color.gray.frame(height: 600)
                    }
                }.background(.red).environment(session).environment(\._accessibilityReduceMotion, reduced))
                host.sizingOptions = []
                window.contentView = host
                window.orderFront(nil)
                await Task.yield()
                host.layoutSubtreeIfNeeded()
                let scroll = try XCTUnwrap(firstView(NSScrollView.self, in: host))
                let clip = scroll.contentView
                let rest = clip.bounds.origin
                scroll.verticalScrollElasticity = .allowed
                func pull(_ phase: CGScrollPhase, _ delta: Int32) throws {
                    let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                                      wheel1: delta, wheel2: 0, wheel3: 0))
                    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
                    scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
                }
                try pull(.began, 24)
                defer { try? pull(.ended, 0) }
                for _ in 0..<10 {
                    try pull(.changed, 144)
                    if clip.bounds.minY < rest.y - 60 { break }
                    try await Task.sleep(for: .milliseconds(12))
                }
                let name = "Pull-\(detail ? "Detail" : "Home")-\(reduced ? "Reduced" : "Standard")"
                let deadline = ContinuousClock.now + .seconds(2)
                while true {
                    await Task.yield()
                    host.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: image)
                    let scale = image.pixelsWide / 760
                    let covered = [8, 380, 752].allSatisfy { x in
                        guard let pixel = image.colorAt(x: x * scale, y: 3 * scale)?.usingColorSpace(.sRGB) else { return false }
                        return pixel.blueComponent > pixel.redComponent + 0.15
                    }
                    if (covered && clip.bounds.minY < rest.y - 20) || ContinuousClock.now >= deadline {
                        try attach(image, name: name)
                        XCTAssertLessThan(clip.bounds.minY, rest.y - 20, name)
                        XCTAssertTrue(covered, "\(name) exposed the window background")
                        break
                    }
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
        }
    }

    // A manually created NSWindow lacks the SwiftUI scene delegate that translates hover-only
    // toolbar visibility into AppKit fullscreen options.
    private final class FullscreenToolbar: NSObject, NSWindowDelegate {
        func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions)
            -> NSApplication.PresentationOptions {
            proposedOptions.union([.autoHideToolbar, .autoHideMenuBar, .autoHideDock])
        }
    }

    private func chooseHomeCommand(_ name: String, in window: NSWindow, at point: CGPoint) async throws {
        try await choose(name, inspect: { menu in
            XCTAssertEqual(menu.item(withTitle: "Refresh")?.keyEquivalent, "r")
        }) {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }

    func testHomeMenuRefreshesCustomizesAndKeepsUpcomingOnItsOwnStack() async throws {
        let listener = try LoopbackHTTPServer { request in
            if request.target.contains("/Items/Latest") { return .json("[]") }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await listener.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore())
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(.init(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.choosingServer = false
        let library = try XCTUnwrap(session.library)
        let viewer = try XCTUnwrap(session.viewer)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        library.home.setGlobalRowEnabled(true, for: .upcoming)
        defer { library.deactivate() }
        let host = NSHostingView(rootView: MacRootView(session: session)
            .environment(\.locale, Locale(identifier: "en_US")).defaultAppStorage(defaults))
        let window = offscreenWindow(size: .init(width: 940, height: 640))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try await waitFor("Missing Home window") { library.loaded && firstView(NSTableView.self, in: host) != nil }
        func command(_ name: String) async throws {
            try await chooseHomeCommand(name, in: window, at: .init(x: 650, y: 340))
        }
        let revision = library.revision
        try await command("Refresh")
        try await waitFor("Refresh is unreachable") { revision != library.revision }
        try await command("Edit Home")
        _ = try await renderedPoint("Done", in: host)
        XCTAssertNil(window.attachedSheet)
        let done = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertTrue(window.performKeyEquivalent(with: done))
        try await waitFor("Return did not finish editing Home") { self.reorderGrip(HomeRowID.global(.continueWatching), in: host) == nil }
        try await command("Upcoming")
        try await rendered("Nothing upcoming yet", in: host)
        let home = try await rendered("Home", in: host)
        let watchlist = try await rendered("Watchlist", in: host)
        try queueClick(window, at: watchlist)
        try await rendered("No saved titles", in: host)
        try queueClick(window, at: home)
        try await rendered("Nothing upcoming yet", in: host)
        try queueClick(window, at: watchlist)
        try await rendered("No saved titles", in: host)
        library.editHomeRequested = true
        let finish = try await renderedPoint("Done", in: host)
        XCTAssertFalse(library.editHomeRequested)
        XCTAssertNil(window.attachedSheet)
        try click(window, at: finish)
        try await waitFor("Home editor stayed open") { self.reorderGrip(HomeRowID.global(.continueWatching), in: host) == nil }
    }

    func testHomeUsesTheWholeWindowBehindNativeControls() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let art = LinearGradient(colors: [.indigo, .purple, .orange], startPoint: .leading, endPoint: .trailing)
            .frame(width: 1280, height: 720)
            .overlay(alignment: .top) { Color.green.frame(height: 36) }
        let image = try XCTUnwrap(ImageRenderer(content: art).nsImage?.tiffRepresentation)
        let films = ["Daybreak", "Coastline", "The mountain trail"].enumerated().map { index, name in
            """
            {"Id":"film\(index)","Name":"\(name)","Type":"Movie","BackdropImageTags":["wide"],
             "ImageTags":{"Primary":"poster"},"RunTimeTicks":36000000000,
             "UserData":{"PlaybackPositionTicks":18000000000,"PlayedPercentage":50.0,"Played":false}}
            """
        }.joined(separator: ",")
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.contains("/Images/") {
                return .init(headers: ["Content-Type": "image/tiff"], body: image)
            }
            if path == "/Users/u/Items/Resume" || path == "/Users/u/Items" {
                return .json(#"{"Items":[\#(films)],"TotalRecordCount":3}"#)
            }
            if path == "/Users/u/Items/film0" {
                return .json(#"{"Id":"film0","Name":"Daybreak","Type":"Movie"}"#)
            }
            if path == "/Users/u/Items/Latest" { return .json("[]") }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await listener.stop() }
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore())
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.choosingServer = false
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let viewer = try XCTUnwrap(session.viewer)
        try session.moveSetup(viewer, to: .theme)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        library.home.setGlobalRowEnabled(false, for: .watchlist)
        library.hero.settings.sources = [.continueWatching]
        library.hero.settings.autoAdvance = false
        let controller = NSHostingController(rootView: MacRootView(session: session)
            .frame(minWidth: 760, minHeight: 480).defaultAppStorage(defaults).environment(\.appearsActive, true)
            .environment(\._accessibilityReduceMotion, true))
        controller.sizingOptions = []
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.styleMask.insert(.fullSizeContentView)
        window.title = "Plozz"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.setContentSize(.init(width: 1240, height: 800))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let frame = try XCTUnwrap(window.contentView?.superview)
        func capture(_ name: String, hero: Bool = true, in window: NSWindow) async throws {
            let frame = try XCTUnwrap(window.contentView?.superview)
            frame.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let scale = window.backingScaleFactor
            var image = try await compositedFixture(window)
            if hero {
                let deadline = ContinuousClock.now + .seconds(5)
                while ContinuousClock.now < deadline {
                    let top = try XCTUnwrap(image.colorAt(x: image.pixelsWide / 2, y: Int(6 * scale))?.usingColorSpace(.sRGB))
                    if top.greenComponent - max(top.redComponent, top.blueComponent) > 0.09 { break }
                    image = try await compositedFixture(window)
                }
                let pixel = try XCTUnwrap(image.colorAt(x: image.pixelsWide / 2, y: Int(6 * scale))?.usingColorSpace(.sRGB))
                XCTAssertGreaterThan(pixel.greenComponent - max(pixel.redComponent, pixel.blueComponent), 0.09,
                                     "Top marker missing: \(name), layout \(window.contentLayoutRect), frame \(frame.bounds)")
            }
            try attach(image, name: name)
            XCTAssertEqual(CGFloat(image.pixelsHigh) / scale, window.frame.height, accuracy: 1)
        }
        try await waitFor("The sidebar did not take over window controls") {
            window.standardWindowButton(.closeButton)?.isHidden == true
        }
        try await waitFor("The app root did not display the fixture artwork") {
            library.loaded && library.continuing.count == 3 && library.continuing.contains {
                guard let url = $0.heroBackdropURL ?? $0.backdropURL else { return false }
                return library.artwork.cached(url, maxPixels: 2560) != nil
            }
        }
        let split = try XCTUnwrap(firstView(NSSplitView.self, in: controller.view))
        func toggleSidebar() throws {
            let shortcut = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [.control, .command], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{13}",
                charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
            XCTAssertTrue(window.performKeyEquivalent(with: shortcut))
        }
        let sidebar = try XCTUnwrap(split.arrangedSubviews.first)
        let table = try XCTUnwrap(firstView(NSTableView.self, in: sidebar))
        func moveToDestination(_ index: Int) async throws {
            let row = try XCTUnwrap(table.rowView(atRow: index, makeIfNecessary: false))
            try await waitFor("Sidebar row \(index) isn't interactive") {
                let point = row.convert(.init(x: row.bounds.midX, y: row.bounds.midY), to: frame)
                return frame.hitTest(point)?.isDescendant(of: row) == true
            }
            let rect = row.convert(row.bounds, to: nil)
            XCTAssertLessThanOrEqual(rect.maxY, window.contentLayoutRect.maxY + 1)
            XCTAssertTrue(window.makeFirstResponder(table))
            let down = index > table.selectedRow
            let key = down ? "\u{f701}" : "\u{f700}"
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: down ? 125 : 126))
            NSApp.sendEvent(event)
            try await waitFor("Sidebar did not select row \(index)") { table.selectedRow == index }
        }
        func sidebarExpanded() -> Bool {
            frame.layoutSubtreeIfNeeded()
            return !split.isSubviewCollapsed(sidebar) && sidebar.frame.width >= 160 && sidebar.frame.minX >= 0
                && (sidebar.layer?.animationKeys() ?? []).isEmpty && (split.layer?.animationKeys() ?? []).isEmpty
        }
        for scheme in [ColorScheme.dark, .light] {
            let mode = scheme == .dark ? "dark" : "light"
            viewer.appearance.theme = scheme == .dark ? .dark : .light
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            for width in [1240, 760] {
                window.setContentSize(.init(width: width, height: width == 760 ? 480 : 800))
                await Task.yield()
                try await waitFor("Sidebar did not settle after resizing", until: sidebarExpanded)
                let labels = window.toolbar?.items.map(\.label) ?? []
                XCTAssertTrue(Set(labels).isDisjoint(with: ["Toggle Sidebar", "Upcoming", "Edit Home", "Refresh"]))
                try await capture("WindowHome-\(mode)-\(width)", in: window)
                let rows = table.visibleRect
                let navigation = try XCTUnwrap(table.bitmapImageRepForCachingDisplay(in: rows))
                table.cacheDisplay(in: rows, to: navigation)
                try attach(navigation, name: "WindowSidebar-\(mode)-\(width)")
                if width == 760 {
                    let page = try XCTUnwrap(firstView(NSScrollView.self, in: try XCTUnwrap(split.arrangedSubviews.last)))
                    let rail = try XCTUnwrap(firstView(NSScrollView.self, in: try XCTUnwrap(page.documentView)))
                    let top = page.contentView.bounds.origin
                    rail.scrollToVisible(rail.bounds)
                    try await waitFor("The middle of the row is not visible") {
                        rail.visibleRect.contains(CGPoint(x: rail.bounds.midX, y: rail.bounds.midY))
                    }
                    let initialX = rail.contentView.bounds.minX
                    let endX = try XCTUnwrap(rail.documentView).bounds.width - rail.contentView.bounds.width
                    XCTAssertGreaterThan(endX, initialX + 100)
                    let rect = rail.convert(rail.bounds, to: nil)
                    let point = CGPoint(x: rect.maxX - 30, y: rect.midY)
                    await Task.yield()
                    try click(window, at: point)
                    try await waitFor("Next did not reveal the whole last card") {
                        frame.layoutSubtreeIfNeeded()
                        let clip = rail.contentView
                        return clip.bounds.minX >= endX - 1 && (clip.layer?.animationKeys() ?? []).isEmpty
                    }
                    let paged = try await compositedFixture(window)
                    try attach(paged, name: "Paged-\(mode)-760")
                    if scheme == .dark {
                        // AppKit shifts width between the clip origin and
                        // the leading inset when the rail stops extending
                        // under the sidebar.
                        var offset: CGFloat { rail.contentView.bounds.minX + rail.contentInsets.left }
                        let x = offset
                        let y = page.contentView.bounds.minY
                        XCTAssertGreaterThan(rail.contentView.bounds.minX, initialX + 100)
                        XCTAssertGreaterThan(y, top.y)
                        func cardX(in image: NSBitmapImageRep) throws -> CGFloat {
                            let card = try recognizedText(in: image).first { $0.topCandidates(1).first?.string == "Coastline" }
                            return try XCTUnwrap(card).boundingBox.midX * window.frame.width
                        }
                        let xBeforeEdit = try cardX(in: paged)
                        let key = HomeRowID.global(.continueWatching)
                        for editing in [true, false] {
                            if editing {
                                let heading = CGPoint(x: rect.maxX - MacRailLayout.inset,
                                                      y: rect.maxY + DesktopMediaRailLayout.headingSpacing
                                                          + DesktopMediaRailLayout.headingHeight / 2)
                                try await chooseHomeCommand("Edit Home", in: window, at: heading)
                            } else {
                                let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
                                NSApp.sendEvent(escape)
                            }
                            try await waitFor("Home did not change editing mode") {
                                frame.layoutSubtreeIfNeeded()
                                return (self.reorderGrip(key, in: controller.view) != nil) == editing
                                    && (rail.contentView.layer?.animationKeys() ?? []).isEmpty
                            }
                            window.displayIfNeeded()
                            let image = try await compositedFixture(window)
                            try attach(image, name: editing ? "Editing-paged" : "Restored-paged")
                            XCTAssertNil(window.attachedSheet)
                            XCTAssertTrue(rail.window === window)
                            XCTAssertTrue(rail.enclosingScrollView === page)
                            XCTAssertEqual(page.contentView.bounds.minY, y, accuracy: 1)
                            XCTAssertEqual(offset, x, accuracy: 1)
                            let shift = editing ? 2 * MacPageLayout.spacing - MacRailLayout.inset : 0
                            XCTAssertEqual(try cardX(in: image), xBeforeEdit + shift, accuracy: 2)
                        }
                    }
                    let pagedRect = rail.convert(rail.bounds, to: nil)
                    let sidebarEdge = sidebar.convert(sidebar.bounds, to: nil).maxX
                    try click(window, at: .init(x: max(pagedRect.minX, sidebarEdge) + 30, y: pagedRect.midY))
                    try await waitFor("Previous did not restore the first card") { abs(rail.contentView.bounds.minX - initialX) < 1 }
                    XCTAssertNil(session.player)
                    page.documentView?.scroll(top)
                    try await waitFor("Home did not return to the hero") { abs(page.contentView.bounds.minY - top.y) < 1 }
                }
                if width == 1240 {
                    try queueClick(window, at: .init(x: 111, y: window.frame.height - 26))
                } else {
                    try toggleSidebar()
                }
                try await waitFor("Sidebar didn't collapse") { split.isSubviewCollapsed(sidebar) }
                try await capture("WindowWide-\(mode)-\(width)", in: window)
                XCTAssertTrue(window.isMovable)
                XCTAssertTrue(window.standardWindowButton(.closeButton)?.isEnabled == true)
                if width == 760 && scheme == .dark {
                    let scroll = try XCTUnwrap(firstView(NSScrollView.self, in: try XCTUnwrap(split.arrangedSubviews.last)))
                    let document = try XCTUnwrap(scroll.documentView)
                    let initial = scroll.contentView.bounds.origin
                    document.scroll(.init(x: 0, y: initial.y + 115))
                    try await waitFor("Home did not scroll") { scroll.contentView.bounds.minY > initial.y + 30 }
                    try await capture("WindowScrolled-dark-760", hero: false, in: window)
                    document.scroll(initial)
                    try await waitFor("Home didn't scroll back") { abs(scroll.contentView.bounds.minY - initial.y) < 1 }
                    try await capture("WindowRestored-dark-760", in: window)
                }
                try toggleSidebar()
                try await waitFor("Sidebar didn't reopen", until: sidebarExpanded)
            }
            try await moveToDestination(1)
            try await waitFor("Search is not reachable") { firstView(NSSearchField.self, in: frame) != nil }
            let field = try XCTUnwrap(firstView(NSSearchField.self, in: frame))
            XCTAssertTrue(window.makeFirstResponder(field))
            XCTAssertNotNil(field.currentEditor())
            try await capture("WindowSearch-\(mode)-760", hero: false, in: window)
            try await moveToDestination(0)
            try await waitFor("Home did not return") { firstView(NSSearchField.self, in: frame) == nil }
            let settings = NSWindow(contentViewController: NSHostingController(rootView:
                MacPlaybackSettings(session: session).defaultAppStorage(defaults)))
            settings.isReleasedWhenClosed = false
            settings.title = "Settings"
            settings.styleMask.insert(.fullSizeContentView)
            settings.titleVisibility = .hidden
            settings.titlebarAppearsTransparent = true
            settings.appearance = window.appearance
            settings.orderFront(nil)
            defer { settings.close() }
            let content = try XCTUnwrap(settings.contentView)
            try await waitFor("Settings didn't load") { firstView(NSSearchField.self, in: content) != nil }
            try await capture("WindowSettings-\(mode)", hero: false, in: settings)
        }
        window.collectionBehavior = .fullScreenPrimary
        let toolbar = FullscreenToolbar()
        window.delegate = toolbar
        defer { withExtendedLifetime(toolbar) { window.delegate = nil } }
        window.makeKeyAndOrderFront(nil)
        let entered = expectation(forNotification: NSWindow.didEnterFullScreenNotification, object: window)
        window.toggleFullScreen(nil)
        await fulfillment(of: [entered], timeout: 6)
        XCTAssertTrue(window.styleMask.contains(.fullScreen))
        let hero = try XCTUnwrap(firstView(MacHeroTrackingArea.Surface.self, in: frame))
        XCTAssertEqual(hero.convert(hero.bounds, to: nil).maxY, window.frame.height, accuracy: 1)
        XCTAssertEqual(window.contentLayoutRect.height, window.frame.height, accuracy: 1)
        try await capture("WindowFullscreen-light-\(Int(window.frame.width))", in: window)
        let exited = expectation(forNotification: NSWindow.didExitFullScreenNotification, object: window)
        window.toggleFullScreen(nil)
        await fulfillment(of: [exited], timeout: 6)
        XCTAssertFalse(window.styleMask.contains(.fullScreen))
    }

    func testHomeClickChangesDisplayedArtworkAndAutomaticAdvanceWraps() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.choosingServer = false
        let library = try XCTUnwrap(session.library)
        library.home.setGlobalRowEnabled(false, for: .watchlist)
        library.hero.settings.sources = [.continueWatching]
        library.hero.settings.autoAdvance = false
        library.hero.settings.autoAdvanceSeconds = 4
        library.loaded = true
        var files = [URL]()
        defer { for file in files { try? FileManager.default.removeItem(at: file) } }
        for (title, color) in [("Golden hour", Color.orange), ("Ocean currents", Color.blue)] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tiff")
            files.append(url)
            let art = color.frame(width: 760, height: 300)
                .overlay { Color.white.frame(width: 18, height: 110) }
            try XCTUnwrap(ImageRenderer(content: art).nsImage?.tiffRepresentation).write(to: url)
            _ = try await library.artwork.image(url: url, maxPixels: 2560, library: library)
            library.continuing.append(MediaItem(id: title, title: title, kind: .movie, backdropURL: url).taggingSource(library.account.id))
        }
        library.liveTV = .init(status: .available, channelCount: 3)
        let viewer = try XCTUnwrap(session.viewer)
        viewer.appearance.theme = .dark
        func browser(active: Bool) -> some View {
            MacBrowser(library: library).environment(session).defaultAppStorage(defaults)
                .macAppearance(viewer.appearance).environment(\.appearsActive, active)
        }
        let host = NSHostingView(rootView: browser(active: true))
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.contentView = host
        window.appearance = NSAppearance(named: .darkAqua)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func capture() async throws -> NSBitmapImageRep {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            return try await compositedFixture(window)
        }
        let scale = window.backingScaleFactor
        func sampleColor(_ frame: NSBitmapImageRep) throws -> NSColor {
            try XCTUnwrap(frame.colorAt(x: Int(680 * scale), y: frame.pixelsHigh - Int(420 * scale))?.usingColorSpace(.sRGB))
        }
        func showingBlue() async throws -> Bool {
            let color = try await sampleColor(capture())
            return color.blueComponent > color.redComponent + 0.3
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while true {
            let color = try await sampleColor(capture())
            if color.redComponent > color.blueComponent + 0.3,
               firstView(MacHeroTrackingArea.Surface.self, in: host)?.bounds.isEmpty == false { break }
            guard ContinuousClock.now < deadline else { return XCTFail("The first slide did not render") }
        }
        let tracking = try XCTUnwrap(firstView(MacHeroTrackingArea.Surface.self, in: host))
        let hero = tracking.convert(tracking.bounds, to: nil)
        func verifySlide(_ name: String, toBlue: Bool, forward: Bool = true) async throws {
            var middle: NSBitmapImageRep?
            let deadline = ContinuousClock.now + .seconds(10)
            while true {
                let frame = try await capture()
                let color = try sampleColor(frame)
                let difference = color.blueComponent - color.redComponent
                XCTAssertGreaterThan(max(color.blueComponent, color.redComponent), 0.23, "Dark flash during \(name)")
                if middle == nil, abs(difference) < 0.22 { middle = frame }
                if (toBlue ? difference : -difference) > 0.45 { break }
                guard ContinuousClock.now < deadline else { return XCTFail("No completed \(name) backdrop change") }
            }
            let shot = try XCTUnwrap(middle, "\(name) jumped without an intermediate frame")
            try attach(shot, name: "\(name)-dark-760")
            let scale = CGFloat(shot.pixelsWide) / host.bounds.width
            let y = shot.pixelsHigh - Int((host.bounds.height - DesktopHomeHero.height(in: host.bounds.height) * 0.45) * scale)
            let center = hero.midX
            func stripe(onLeft: Bool) throws -> CGFloat {
                let sign: CGFloat = onLeft ? -1 : 1
                let blue = onLeft == (forward == toBlue)
                var contrast: CGFloat = 0
                for offset in 25...185 {
                    let x = Int((center + sign * CGFloat(offset)) * scale)
                    let near = Int((center + sign * CGFloat(offset + 28)) * scale)
                    let pixel = try XCTUnwrap(shot.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    let background = try XCTUnwrap(shot.colorAt(x: near, y: y)?.usingColorSpace(.sRGB))
                    let difference = blue ? pixel.blueComponent - background.blueComponent
                                          : pixel.redComponent - background.redComponent
                    contrast = max(contrast, difference)
                }
                return contrast
            }
            XCTAssertGreaterThan(try stripe(onLeft: true), 0.08, "Wrong left artwork panel in \(name)")
            XCTAssertGreaterThan(try stripe(onLeft: false), 0.08, "Wrong right artwork panel in \(name)")
        }
        try click(window, at: CGPoint(x: hero.midX + 21, y: hero.minY + 16))
        try await verifySlide("SlideDot", toBlue: true)
        try click(window, at: CGPoint(x: hero.maxX - 30, y: hero.midY))
        try await verifySlide("SlideNext", toBlue: false)
        try click(window, at: CGPoint(x: hero.minX + 30, y: hero.midY))
        try await verifySlide("SlidePrevious", toBlue: true, forward: false)
        library.hero.settings.autoAdvance = true
        func gauge(_ layer: CALayer?) -> CALayer? {
            guard let layer else { return nil }
            if layer.animation(forKey: HeroPagingGauge.animationKey) != nil { return layer }
            for child in layer.sublayers ?? [] {
                if let match = gauge(child) { return match }
            }
            return nil
        }
        try await waitFor("The active dot did not fill") {
            guard let width = gauge(host.layer)?.presentation()?.bounds.width else { return false }
            return width > 13 && width < HeroPagingIndicatorMetrics.activeWidth
        }
        try await attach(capture(), name: "Clicked-dark-760")
        let surface = try XCTUnwrap(firstView(MacHeroTrackingArea.Surface.self, in: host))
        XCTAssertGreaterThan(surface.visibleRect.width, 500)
        XCTAssertGreaterThan(surface.visibleRect.height, 250)
        XCTAssertTrue(surface.trackingAreas.contains { $0.options.contains([.mouseMoved, .mouseEnteredAndExited, .inVisibleRect]) })
        func move(x: CGFloat, y: CGFloat) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: .mouseMoved, location: CGPoint(x: x, y: y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
            surface.mouseMoved(with: event)
        }
        try move(x: 650, y: 375)
        try await waitFor("Pointer movement did not pause the gauge") { gauge(host.layer) == nil }
        try await Task.sleep(for: .milliseconds(900))
        try move(x: 610, y: 370)
        try await Task.sleep(for: .milliseconds(850))
        XCTAssertNil(gauge(host.layer), "Movement must extend the idle deadline")
        try await waitFor("An idle pointer did not resume the gauge") { gauge(host.layer) != nil }
        try move(x: 605, y: 370)
        try await waitFor("Movement after idle did not pause the gauge") { gauge(host.layer) == nil }
        let exit = ContinuousClock.now
        surface.mouseExited(with: try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseExited, location: CGPoint(x: 650, y: 50), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, trackingNumber: 1, userData: nil)))
        try await waitFor("Leaving the hero did not resume the gauge") { gauge(host.layer) != nil }
        XCTAssertLessThan(exit.duration(to: .now), .seconds(1))
        let beforeInactivity = try await showingBlue()
        XCTAssertTrue(beforeInactivity)
        host.rootView = browser(active: false)
        try await waitFor("An inactive window kept rotating") { gauge(host.layer) == nil }
        try await Task.sleep(for: .seconds(library.hero.settings.autoAdvanceSeconds) + .milliseconds(150))
        XCTAssertNil(gauge(host.layer))
        let whileInactive = try await showingBlue()
        XCTAssertTrue(whileInactive)
        host.rootView = browser(active: true)
        try await waitFor("The active window did not restart the gauge") { gauge(host.layer) != nil }
        let afterInactivity = try await showingBlue()
        XCTAssertTrue(afterInactivity)
        try await verifySlide("SlideAutomatic", toBlue: false)
        library.hero.settings.autoAdvance = false
        window.makeFirstResponder(nil)
        try await waitFor("Hero did not keep keyboard control when automatic paging was disabled") {
            firstView(MacHeroTrackingArea.Surface.self, in: host)?.page != nil
        }
        let field = NSTextField(frame: CGRect(x: 10, y: 20, width: 130, height: 24))
        field.stringValue = "Viewer"
        host.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.setSelectedRange(.init(location: 2, length: 0))
        let right = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\u{f703}", charactersIgnoringModifiers: "\u{f703}", isARepeat: false, keyCode: 124))
        NSApp.sendEvent(right)
        XCTAssertEqual(editor.selectedRange().location, 3, "The carousel stole the editor's arrow key")
        window.makeFirstResponder(nil)
        field.removeFromSuperview()
        for (key, code, blue) in [("\u{f703}", UInt16(124), true), ("\u{f702}", UInt16(123), false)] {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            NSApp.sendEvent(event)
            try await verifySlide(blue ? "SlideRight" : "SlideLeft", toBlue: blue, forward: blue)
        }
    }

    func testClickingSmallEdgeDotsSelectsTheRepresentedTitleAfterWindowMoves() async throws {
        let titles = (0..<10).map { MediaItem(id: String($0), title: "Movie \($0)", kind: .movie) }
        var selected: MediaItem?
        func pager(_ index: Int) -> some View {
            MacHeroPager(index: index, titles: titles) { selected = $0 }
                .transaction { $0.disablesAnimations = true }
                .frame(width: 300, height: 60)
        }
        let host = NSHostingView(rootView: pager(0))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 60),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        for (index, x, target) in [(0, 237, 7), (7, 237, 9), (9, 63, 2)] {
            host.rootView = pager(index)
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try click(window, at: CGPoint(x: x, y: 30))
            try await waitFor("Click from slide \(index) did not select \(target)") {
                selected?.id == titles[target].id
            }
        }
    }

    private func render<Content: View>(_ name: String, size: CGSize, scheme: ColorScheme, qr: URL? = nil,
                                      hasHeaderBack: Bool = false,
                                      scrollToEnd: Bool = false, composited: Bool = false,
                                      inspect: (NSBitmapImageRep) throws -> Void = { _ in },
                                      beforeCapture: () async throws -> Void = {},
                                      beforeClose: () async throws -> Void = {},
                                      @ViewBuilder content: () -> Content) async throws {
        let palette = ThemePalette.palette(for: .system, systemColorScheme: scheme)
        let window = composited ? previewWindow : bitmapWindow
        window.setContentSize(size)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let opaque = composited ? await useOpaqueFixtureSurface(window) : NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let host = NSHostingView(rootView: content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(qr == nil ? Color(nsColor: .windowBackgroundColor) : Color.gray)
            .tint(palette.accent).environment(\.themePalette, palette).environment(\.colorScheme, scheme)
            .environment(\._accessibilityReduceTransparency, opaque))
        host.sizingOptions = []
        window.contentView = host
        if composited { window.orderFront(nil) } else { window.orderBack(nil) }
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        await Task.yield()
        func capture() throws -> NSBitmapImageRep {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return bitmap
        }
        try await beforeCapture()
        var bitmap = try capture()
        if composited, !opaque, #available(macOS 26, *) {
            bitmap = try await compositedFixture(window)
        }
        if scrollToEnd {
            func detailScroll(in view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView, scroll.bounds.width > size.width / 2 { return scroll }
                for child in view.subviews {
                    if let scroll = detailScroll(in: child) { return scroll }
                }
                return nil
            }
            let scroll = try XCTUnwrap(detailScroll(in: host))
            let document = try XCTUnwrap(scroll.documentView)
            let clip = scroll.contentView
            let end = document.isFlipped ? document.bounds.maxY - clip.bounds.height : document.bounds.minY
            clip.scroll(to: NSPoint(x: 0, y: end))
            scroll.reflectScrolledClipView(clip)
            await Task.yield()
            bitmap = try capture()
            XCTAssertEqual(clip.bounds.minY, end, accuracy: 2)
        }
        if let qr {
            let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                                    options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
            let deadline = ContinuousClock.now + .seconds(6)
            while true {
                let image = CIImage(cgImage: try XCTUnwrap(bitmap.cgImage))
                let codes = detector.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
                if codes == [qr.absoluteString] { break }
                guard ContinuousClock.now < deadline else { XCTFail("Unreadable pairing QR: \(name)"); break }
                try await Task.sleep(for: .milliseconds(40))
                bitmap = try capture()
            }
            try assertCenteredActions(bitmap, size: size, name: name, hasHeaderBack: hasHeaderBack)
        }
        XCTAssertEqual(host.bounds.size, size, name)
        try attach(bitmap, name: composited && opaque ? "\(name)-opaque" : name)
        try inspect(bitmap)
        try await beforeClose()
    }

    private func assertContinuousBrowseBackground(_ image: NSBitmapImageRep, scale: Int) throws {
        func rgb(_ x: Int, _ y: Int) throws -> [CGFloat] {
            let color = try XCTUnwrap(image.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(color.alphaComponent, 0.99)
            return [color.redComponent, color.greenComponent, color.blueComponent]
        }
        let height = image.pixelsHigh / scale
        for x in [124, 400] {
            for (toolbar, page) in zip(try rgb(x, 26), try rgb(x, 60)) {
                XCTAssertEqual(toolbar, page, accuracy: 0.012, "Toolbar must not have a separate fill")
            }
        }
        let sidebar = try rgb(124, height - 56)
        let divider = try rgb(124, height - 49)
        XCTAssertGreaterThan(abs(sidebar[0] - divider[0]), 0.025, "Missing divider above the profile")
        for y in [height - 51, height - 45, height - 24] {
            for (above, below) in zip(sidebar, try rgb(124, y)) {
                XCTAssertEqual(above, below, accuracy: 0.012, "Profile footer seam at y=\(y)")
            }
        }
        let top = try rgb(224, 100)
        let bottom = try rgb(224, height - 24)
        XCTAssertGreaterThan(top[2] - bottom[2], 0.04, "The theme gradient must remain visible")
    }

    private func assertWholeCards(_ image: NSBitmapImageRep, scale: Int, matches: (NSColor) -> Bool) throws -> CGFloat {
        var runs: [Int] = []
        var width = 0
        var leadingEdge: Int?
        for x in 210 * scale ..< image.pixelsWide {
            let pixel = try XCTUnwrap(image.colorAt(x: x, y: 77 * scale)?.usingColorSpace(.sRGB))
            if matches(pixel) {
                if leadingEdge == nil { leadingEdge = x }
                width += 1
            } else if width > 0 { runs.append(width); width = 0 }
        }
        XCTAssertGreaterThanOrEqual(runs.count, 1)
        let first = try XCTUnwrap(runs.first)
        let available = CGFloat(image.pixelsWide - (try XCTUnwrap(leadingEdge))) / CGFloat(scale)
        let poster = MacRailLayout(width: available, scale: UIDensity.default.scale)
        XCTAssertEqual(CGFloat(width * 4) / CGFloat(scale), poster.cardWidth, accuracy: 6)
        XCTAssertEqual(try XCTUnwrap(runs.last), first, accuracy: 2 * scale)
        return CGFloat(first) / CGFloat(scale)
    }

    private func assertHeroBlendsIntoPage(_ bitmap: NSBitmapImageRep, size: CGSize, detail: Bool = false) throws {
        let scale = CGFloat(bitmap.pixelsWide) / size.width
        let edge = detail ? MacHero.detailHeight(width: size.width - 205, viewport: size.height)
            : DesktopHomeHero.height(in: size.height)
        for inset in [24, 76, 120] {
            func rgb(_ y: CGFloat) throws -> [CGFloat] {
                let pixel = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide - Int(CGFloat(inset) * scale),
                                                        y: Int(y * scale))?.usingColorSpace(.sRGB))
                return [pixel.redComponent, pixel.greenComponent, pixel.blueComponent]
            }
            let page = try rgb(edge + 2)
            let last = try rgb(edge - 2)
            let artwork = try rgb(edge * 0.28)
            XCTAssertLessThan(zip(page, last).map { abs($0 - $1) }.max() ?? 1, 0.04)
            XCTAssertGreaterThan(zip(page, artwork).map { abs($0 - $1) }.max() ?? 0, 0.10)
        }
    }

    private func attach(_ bitmap: NSBitmapImageRep, name: String) throws {
        let image = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: image, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func assertCenteredActions(_ bitmap: NSBitmapImageRep, size: CGSize, name: String, hasHeaderBack: Bool) throws {
        let scale = CGFloat(bitmap.pixelsWide) / size.width
        func brightness(_ x: Int, _ y: Int) throws -> CGFloat {
            try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).brightnessComponent
        }
        let center = bitmap.pixelsWide / 2
        let edge = center + Int(240 * scale)
        let bottom = try XCTUnwrap((bitmap.pixelsHigh / 2 ..< bitmap.pixelsHigh).last { y in
            try abs(brightness(edge, y) - brightness(edge, bitmap.pixelsHigh - 1)) > 0.2
        })
        let midline = bottom - Int(40 * scale)
        let range = (center - Int(240 * scale))...edge
        let buttons = try range.filter { x in
            try abs(brightness(x, midline) - brightness(x, bottom - Int(12 * scale))) > 0.04
        }
        let left = try XCTUnwrap(buttons.first)
        let right = try XCTUnwrap(buttons.last)
        let width = CGFloat(right - left) / scale
        if hasHeaderBack {
            XCTAssertGreaterThan(width, 100, name)
            XCTAssertLessThan(width, 220, name)
        } else {
            XCTAssertGreaterThan(width, 190, name)
        }
        XCTAssertEqual(CGFloat(left + right) / 2, CGFloat(center), accuracy: scale * 3, name)
    }
}

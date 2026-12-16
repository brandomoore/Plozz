import AppKit
import CoreImage
import CoreModels
@testable import EnginePlozzigenMac
import FeatureAuthCore
import FeatureDiscoveryCore
import ProviderPlex
import ProviderSilo
import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacSetupPresentationTests: XCTestCase {
    private struct ThemeProbe: View {
        @Environment(\.themePalette) private var palette
        @Environment(\.colorScheme) private var scheme
        @Environment(\.gradientBackgroundsEnabled) private var gradient
        let report: (ThemePalette, ColorScheme, Bool) -> Void

        var body: some View {
            MacPageBackground()
                .onAppear { report(palette, scheme, gradient) }
                .onChange(of: palette) { report(palette, scheme, gradient) }
                .onChange(of: gradient) { report(palette, scheme, gradient) }
        }
    }

    func testMacThemeFollowsSystemAfterExplicitOverrideAndKeepsGradientIndependent() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ThemeSettingsModel(store: ThemeSettingsStore(defaults: defaults))
        var observed: (ThemePalette, ColorScheme, Bool)?
        let host = NSHostingView(rootView: ThemeProbe { observed = ($0, $1, $2) }
            .macAppearance(model).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 180),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        for theme in [AppTheme.pureBlack, .dark, .system, .light] {
            model.theme = theme
            for gradient in [true, false] {
                model.gradientEnabled = gradient
                let expected = ThemePalette.palette(for: theme, systemColorScheme: .light)
                try await waitFor("Incorrect Mac palette for \(theme), gradient: \(gradient)") {
                    observed?.0 == expected && observed?.1 == (expected.isLight ? .light : .dark) && observed?.2 == gradient
                }
            }
        }
    }

    private struct Discovery: ServerDiscovering {
        let server: MediaServer
        func discover(timeout: TimeInterval) -> AsyncStream<MediaServer> {
            AsyncStream { $0.yield(server); $0.finish() }
        }
    }

    private func waitFor(_ description: String, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !ready() {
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
                         qr: EmbyConnectService.approvalURL) {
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

    func testNearbyServerValidationAndPasswordRetry() async throws {
        let http = MobileOnboardingHTTP(rejectsFirstPassword: true, rejectsFirstQuickConnect: true)
        let address = try XCTUnwrap(URL(string: "https://living-room.example.test"))
        let server = MediaServer(id: "living-room", name: "Living Room", baseURL: address, provider: .jellyfin)
        let model = ServerPickerViewModel(provider: .jellyfin, discovery: Discovery(server: server),
                                          validator: ServerValidator(provider: .jellyfin, http: http),
                                          store: DiscoveryOnlyServerStore())
        model.startScan()
        defer { model.stopScan() }
        try await waitFor("Missing nearby server") { model.phase == .idle && !model.discoveredServers.isEmpty }
        let found = try XCTUnwrap(model.discoveredServers.first)
        var validated: MediaServer?
        try await render("Nearby-dark-760", size: CGSize(width: 760, height: 480), scheme: .dark, beforeClose: {
            model.manualURLText = found.baseURL.absoluteString
            validated = await model.submitManualURL()
            XCTAssertEqual(model.phase, .idle)
        }) {
            MacManagedSignIn(kind: .jellyfin, deviceID: "test", connect: { _ in XCTFail("Unexpected connection") }, picker: model)
        }
        let approved = try XCTUnwrap(validated)
        XCTAssertEqual(approved.id, found.id)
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
        model.chooseAnotherProfile()
        XCTAssertNil(model.pinError)
        model.select(profile)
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
        let host = NSHostingView(rootView: MacPlayerView(player: player, close: session.closePlayer))
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 480),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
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
        try await waitFor("Couldn't pause") { player.state == .paused }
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
                for y in stride(from: bitmap.pixelsHigh - 230 * scale, to: bitmap.pixelsHigh - 112 * scale, by: 2) {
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
        }
        XCTAssertEqual(MacViewer(profileID: session.profileID, defaults: defaults).subtitles.style.secondary?.placement, .below)
        XCTAssertNil(MacViewer(profileID: "another", defaults: defaults).subtitles.style.secondary)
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
                    NavigationStack { MacHome(library: library) }.environment(session)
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
            }) {
                MacBrowser(library: library).environment(session).defaultAppStorage(defaults).macAppearance(viewer.appearance)
            }
            viewer.appearance.theme = scheme == .dark ? .dark : .light
            viewer.appearance.gradientEnabled = true
            for page in [MacPlaybackSettings.Page.appearance, .libraries, .playback, .subtitles] {
                try await render("Settings\(page)-\(scheme == .dark ? "dark" : "light")-560",
                                 size: CGSize(width: 560, height: 580), scheme: scheme) {
                    MacPlaybackSettings(session: session, page: page).defaultAppStorage(defaults)
                }
            }
            try await render("Rows-\(scheme == .dark ? "dark" : "light")-430",
                             size: CGSize(width: 430, height: 280), scheme: scheme) {
                MacHome.MacHomeRows(home: library.home, choices: HomeRowChoice.shared.filter {
                    [.global(.continueWatching), .global(.recentlyAdded), .global(.watchlist)].contains($0.id)
                })
            }
            for section in [MacSubtitleSettings.Section.background, .secondary] {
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
                try await render("Welcome-\(label)", size: size, scheme: scheme) {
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
                    MacAccountPairing(code: "ABCD", url: link, expiresAt: Date().addingTimeInterval(180), method: .plex)
                }
                try await render("EmbyPairing-\(label)", size: size, scheme: scheme, qr: EmbyConnectService.approvalURL) {
                    MacAccountPairing(code: "EXAMPLE", url: EmbyConnectService.approvalURL, expiresAt: nil, method: .emby)
                        .environment(\.macSignInBack, {})
                }
                try await render("SiloPairing-\(label)", size: size, scheme: scheme, qr: link) {
                    MacAccountPairing(code: "EXAMPLE", url: link, expiresAt: Date().addingTimeInterval(300),
                                      method: .silo(address: URL(string: "https://example.invalid/activate"), match: "Cinema"))
                }
                try await render("Servers-\(label)", size: size, scheme: scheme) {
                    MacPlexServers(servers: [
                        .init(id: "1", name: "Cinema", baseURL: link, accessToken: "fixture", isOwned: true),
                        .init(id: "2", name: "Family", baseURL: link, accessToken: "fixture", isOwned: false)
                    ]) { _ in XCTFail("Unexpected connection") }
                }
                for kind in [nil] + MacProviderChoices.providers.filter({ $0 != .plex }).map(Optional.some) {
                    try await render("\(kind?.rawValue ?? "Connect")-\(label)", size: size, scheme: scheme) {
                        MacSignIn(deviceID: "fixture", connect: { _ in XCTFail("Unexpected connection") },
                                  connectMany: { _ in XCTFail("Unexpected connections") }, initialProvider: kind) { _ in
                            XCTFail("Unexpected share")
                        }
                    }
                }
            }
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
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: CGPoint(x: x, y: 30), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            try await waitFor("Click from slide \(index) did not select \(target)") {
                selected?.id == titles[target].id
            }
        }
    }

    private func render<Content: View>(_ name: String, size: CGSize, scheme: ColorScheme, qr: URL? = nil,
                                      inspect: (NSBitmapImageRep) throws -> Void = { _ in },
                                      beforeClose: () async throws -> Void = {},
                                      @ViewBuilder content: () -> Content) async throws {
        let palette = ThemePalette.palette(for: .system, systemColorScheme: scheme)
        let host = NSHostingView(rootView: content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(qr == nil ? Color(nsColor: .windowBackgroundColor) : Color.gray)
            .tint(palette.accent).environment(\.themePalette, palette).environment(\.colorScheme, scheme))
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        await Task.yield()
        func capture() throws -> NSBitmapImageRep {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return bitmap
        }
        var bitmap = try capture()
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
            try assertCenteredActions(bitmap, size: size, name: name)
        }
        XCTAssertEqual(host.bounds.size, size, name)
        try attach(bitmap, name: name)
        try inspect(bitmap)
        try await beforeClose()
    }

    private func assertHeroBlendsIntoPage(_ bitmap: NSBitmapImageRep, size: CGSize) throws {
        let scale = CGFloat(bitmap.pixelsWide) / size.width
        let edge = min(440, size.height * 0.6)
        // Sample the artwork away from both text and the centered paging buttons.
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

    private func assertCenteredActions(_ bitmap: NSBitmapImageRep, size: CGSize, name: String) throws {
        // Compare the button midline to the empty gradient just below it. Both
        // capsules must contribute pixels, not just the high-contrast primary.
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
        XCTAssertGreaterThan(CGFloat(right - left) / scale, 190, name)
        XCTAssertEqual(CGFloat(left + right) / 2, CGFloat(center), accuracy: scale * 3, name)
    }
}

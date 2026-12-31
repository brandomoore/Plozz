import AppKit
import CoreModels
import FeatureAuthCore
import ProviderSilo
@testable import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacSettingsPolishTests: XCTestCase {
    @MainActor @Observable final class Updates: MacSoftwareUpdating {
        var canCheck = true
        var automatic = true
        var installs = false
        var lastChecked: Date?
        func check() {
            canCheck = false
            lastChecked = .now
        }
        func setAutomatic(_ enabled: Bool) { automatic = enabled }
        func setInstalls(_ enabled: Bool) { installs = enabled }
    }

    func testDirectUpdatesKeepInstallChoiceAndAllowManualChecks() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        XCTAssertFalse(MacPlaybackSettings(session: session).sidebarGroups.flatMap(\.pages).contains(.general))
        XCTAssertNil(MacSettingsCatalog(session: session).pages["mac-update-install"])
        XCTAssertEqual(MacSettingsCatalog(session: session, hasUpdates: true).pages["mac-update-install"], .general)
        let updates = Updates()
        let viewer = try XCTUnwrap(session.viewer)
        for theme in [AppTheme.light, .dark] {
            viewer.appearance.theme = theme
            let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .general, updates: updates)
                .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "en_US"))
                .environment(\.appearsActive, true).transaction { $0.disablesAnimations = true })
            host.sizingOptions = []
            let window = offscreenWindow(size: .init(width: 760, height: 500))
            window.appearance = NSAppearance(named: theme == .dark ? .darkAqua : .aqua)
            window.contentView = host
            window.orderBack(nil)
            defer { window.close() }
            let install = try await renderedPoint("Automatically download", in: host, capture: "Updates-\(theme.rawValue)")
            if theme == .dark { continue }
            try click(window, at: install)
            XCTAssertTrue(updates.installs)
            let checks = try await renderedPoint("Automatically check", in: host)
            try click(window, at: checks)
            XCTAssertFalse(updates.automatic)
            let manual = try await renderedPoint("Check for Updates", in: host, capture: "Updates-manual")
            try click(window, at: install)
            XCTAssertTrue(updates.installs, "Disabling checks must not overwrite the installation preference")
            try click(window, at: manual)
            XCTAssertNotNil(updates.lastChecked)
            try click(window, at: checks)
            XCTAssertTrue(updates.automatic)
            updates.canCheck = true
        }
    }

    func testCardLabelsOpensFromTitleWhitespaceAndChevron() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "test", defaults: defaults)
        let state = DisclosureState()
        let host = NSHostingView(rootView: MacCardLabels(cards: viewer.cards, expanded: Bindable(state).expanded)
            .disclosureGroupStyle(MacSettingsDisclosureStyle())
            .frame(width: 480, height: 480, alignment: .topLeading))
        let window = offscreenWindow(size: .init(width: 480, height: 480))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        for x in [6, 35, 245, 473] {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            try click(window, at: CGPoint(x: x, y: 468))
            XCTAssertTrue(state.expanded)
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            try click(window, at: CGPoint(x: x, y: 468))
            XCTAssertFalse(state.expanded)
        }
    }

    @MainActor @Observable final class DisclosureState {
        var expanded = false
    }

    func testSearchTracksViewerAndVisibleControls() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0,
                                 localState: try DurableLocalStateStore(secureStore: InMemorySecureStore()))
        func ids() -> Set<String> { Set(MacSettingsCatalog(session: session).entries.map(\.id)) }
        XCTAssertTrue(ids().isEmpty)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        XCTAssertTrue(ids().contains("theme"))
        XCTAssertTrue(ids().contains("sources-add-source"))
        let sourceSearch = SettingsSearchIndex(entries: MacSettingsCatalog(session: session).entries, locale: Locale(identifier: "en"))
        XCTAssertEqual(sourceSearch.results(for: "Connect a server").first?.id, "sources-add-source")
        XCTAssertTrue(MacPlaybackSettings(session: session).sidebarGroups.flatMap(\.pages).contains(.libraries))
        XCTAssertFalse(ids().contains("external-template"))
        XCTAssertEqual(MacSettingsCatalog(session: session).pages["icloud-sync"], .sync)
        XCTAssertTrue(ids().contains("audio-language"))
        XCTAssertFalse(ids().contains("remember-audio"))
        XCTAssertFalse(ids().contains("subtitle-remember"))
        XCTAssertTrue(ids().isDisjoint(with: ["resume-rewind", "home-row-arrangement", "top-shelf", "version-selection"]))
        session.choosingServer = true
        let server = MediaServer(id: "fixture", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        defer { session.library?.deactivate() }
        let viewer = try XCTUnwrap(session.viewer)
        let cardIDs: Set<String> = ["watch-indicators", "watch-indicator-color", "episode-count",
                                    "episode-count-style", "display-size"]
        let catalog = MacSettingsCatalog(session: session)
        XCTAssertTrue(ids().isSuperset(of: cardIDs))
        XCTAssertTrue(cardIDs.allSatisfy { catalog.pages[$0] == .appearance })
        let cards = SettingsSearchIndex(entries: catalog.entries, locale: Locale(identifier: "en"))
        XCTAssertEqual(cards.results(for: "watch indicator color").first?.id, "watch-indicator-color")
        XCTAssertEqual(cards.results(for: "episode count style").first?.id, "episode-count-style")
        XCTAssertEqual(cards.results(for: "display size").first?.id, "display-size")
        viewer.watchStatus.indicator = .hidden
        XCTAssertFalse(ids().contains("watch-indicator-color"))
        XCTAssertTrue(ids().contains("episode-count-style"))
        viewer.watchStatus.showsUnwatchedEpisodeCount = false
        XCTAssertFalse(ids().contains("episode-count-style"))
        XCTAssertTrue(ids().isSuperset(of: ["episode-count", "progress-bars", "watch-indicators"]))
        XCTAssertTrue(ids().contains("remember-audio"))
        XCTAssertTrue(ids().isSuperset(of: ["downloads-quality", "downloads-speed", "downloads-confirm", "offline-mode"]))
        XCTAssertFalse(ids().contains("downloads-bitrate"))
        viewer.downloadSettings.policy.quality = .hd720
        XCTAssertTrue(ids().contains("downloads-bitrate"))
        XCTAssertTrue(ids().contains("subtitle-remember"))
        viewer.playback.settings.setSkipMarkersEnabled(true)
        viewer.playback.settings.skipContentCategories.insert(.anime)
        viewer.playback.settings.setConfiguredSkipMode(.autoDelay, for: .intro, category: .anime)
        XCTAssertTrue(ids().isSuperset(of: ["skip-content-anime", "skip-content-other", "skip-rule-intro-anime",
                                           "skip-rule-intro-anime-delay"]))
        viewer.playback.settings.skipContentCategories.remove(.anime)
        XCTAssertTrue(ids().contains("skip-content-anime"))
        XCTAssertFalse(ids().contains("skip-rule-intro-anime"))
        viewer.playback.settings.setSkipMarkersEnabled(false)
        XCTAssertFalse(ids().contains("skip-content-anime"))
        XCTAssertTrue(ids().isSuperset(of: ["audio-separate", "subtitle-separate", "quality-local", "quality-remote",
                                           "quality-codec", "quality-force", "external-player", "hero-trailers-muted"]))
        XCTAssertTrue(ids().contains("trailer-volume"))
        XCTAssertFalse(ids().contains("theme-music-volume"))
        viewer.heroBackground.settings.detailMode = .themeMusic
        XCTAssertTrue(ids().contains("trailer-volume"))
        viewer.heroBackground.settings.trailerSources = .off
        XCTAssertFalse(ids().contains("trailer-volume"))
        XCTAssertFalse(ids().contains("hero-trailers"))
        XCTAssertTrue(ids().contains("theme-music-volume"))
        viewer.subtitlePolicy.overrides[.anime] = .init(mode: .forcedOnly)
        viewer.audioPolicy.overrides[.movie] = .device
        XCTAssertTrue(ids().isSuperset(of: ["subtitle-default-anime", "audio-language-movie"]))
        XCTAssertFalse(ids().contains("music-style"))
        session.library?.libraries = [.init(id: "songs", title: "Songs", kind: .folder, isMusic: true)]
        XCTAssertTrue(ids().isSuperset(of: ["music-style", "mac-lyrics"]))
        XCTAssertTrue(ids().isSuperset(of: ["style-horizontal", "outline-width", "file-position", "line-background-opacity"]))
        viewer.subtitles.style.border.isEnabled = false
        XCTAssertFalse(ids().contains("outline-width"))
        viewer.playback.settings.audioLanguagePreference = .language("pt-BR")
        viewer.playback.settings.rememberAudioTrackPerSeries = false
        let restored = MacViewer(profileID: viewer.profileID, defaults: defaults)
        XCTAssertEqual(restored.playback.settings.audioLanguagePreference, .language("pt-BR"))
        XCTAssertFalse(restored.playback.settings.rememberAudioTrackPerSeries)
        XCTAssertTrue(ids().isSuperset(of: ["resume-rewind", "auto-hide-delay", "home-row-arrangement", "version-selection"]))
        XCTAssertEqual(MacSettingsCatalog(session: session).pages["trailer-sources"], .trailersAndMusic)
        let routes = MacSettingsCatalog(session: session).pages
        XCTAssertEqual(routes["home-row-arrangement"], .editHome)
        XCTAssertEqual(routes["card-label-view-browse"], .libraryPresentation)
        XCTAssertEqual(routes["detail-logo-size"], .detail)
        XCTAssertEqual(routes["detail-seasons"], .detail)
        XCTAssertEqual(routes["content-ratings"], .ratingsAndSpoilers)
        XCTAssertEqual(routes["manage-profiles"], .profiles)
        let groups = MacPlaybackSettings(session: session).sidebarGroups
        let personal = try XCTUnwrap(groups.first { $0.title == ProfileSettingsCategory.Section.personalization.title })
        XCTAssertEqual(personal.pages, [.appearance, .editHome, .navigation, .detail, .ratingsAndSpoilers,
                                        .language, .libraryPresentation, .musicPlayer])
        XCTAssertTrue(groups.allSatisfy { !$0.pages.isEmpty })
        let index = SettingsSearchIndex(entries: MacSettingsCatalog(session: session).entries, locale: Locale(identifier: "en"))
        XCTAssertEqual(index.results(for: "Player URL template").first?.id, "external-template")
        XCTAssertEqual(index.results(for: "season picker").first?.id, "detail-seasons")
        XCTAssertEqual(routes["external-template"], .playback)
        XCTAssertEqual(index.results(for: "Match server").first?.id, "home-row-arrangement")
        XCTAssertEqual(index.results(for: "Edit Home").first?.id, "home-row-arrangement")
        XCTAssertFalse(ids().contains("live-buffer"))
        viewer.hero.settings.isEnabled = true
        viewer.hero.settings.showsRatings = true
        XCTAssertTrue(ids().isSuperset(of: ["hero-logo-size", "hero-text-size", "hero-rating-count",
                                            "detail-logo-size", "detail-text-size", "detail-rating-count",
                                            "detail-rating-source-imdb", "rating-limit", "mac-related"]))
        XCTAssertFalse(ids().contains("hero-rating-source-imdb"))
        XCTAssertEqual(routes["detail-rating-source-imdb"], .ratingsAndSpoilers)
        viewer.detailPage.settings.showsHeaderRatings = false
        XCTAssertFalse(ids().contains("detail-rating-count"))
        XCTAssertTrue(ids().contains("detail-rating-source-imdb"))
        XCTAssertTrue(ids().contains("hero-rating-count"))
        viewer.playback.settings.controlsAutoHide = .never
        viewer.hero.settings.isEnabled = false
        XCTAssertTrue(ids().isDisjoint(with: ["auto-hide-delay", "hero-items", "hero-ratings", "hero-rating-count", "hero-logo-size"]))
        session.addProfile(named: "Other")
        XCTAssertFalse(session.viewer === viewer)
        XCTAssertTrue(ids().isSuperset(of: cardIDs))
        XCTAssertEqual(session.viewer?.downloadSettings.policy.quality, .original)
        XCTAssertEqual(session.viewer?.playback.settings.audioLanguagePreference, .original)
        XCTAssertEqual(session.viewer?.playback.settings.rememberAudioTrackPerSeries, true)
        XCTAssertTrue(ids().contains("auto-hide-delay"))
        session.select(profile: viewer.profileID)
        XCTAssertEqual(session.viewer?.watchStatus.indicator, .hidden)
        XCTAssertEqual(session.viewer?.watchStatus.showsUnwatchedEpisodeCount, false)
        XCTAssertTrue(ids().isDisjoint(with: ["watch-indicator-color", "episode-count-style"]))
    }

    func testKeyboardSearchRevealsSettingsAndReturnsWithoutEditing() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.releaseNotes = ReleaseNotesModel(catalog: .empty, currentReleaseID: nil,
                                                 store: ReleaseNotesStore(defaults: defaults))
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "fixture", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        defer { session.library?.deactivate() }
        let viewer = try XCTUnwrap(session.viewer)
        viewer.playback.settings.setSkipMarkersEnabled(true)
        viewer.playback.settings.skipContentCategories.insert(.anime)
        let playback = viewer.playback.settings
        let captions = viewer.cards.captions
        for theme in [AppTheme.dark, .light, .pureBlack] {
            viewer.appearance.theme = theme
            let host = NSHostingView(rootView: MacPlaybackSettings(session: session).defaultAppStorage(defaults)
                .environment(\.locale, Locale(identifier: "en_US")))
            host.sizingOptions = []
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 580),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.appearance = NSAppearance(named: theme == .light ? .aqua : .darkAqua)
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            defer { window.close() }
            func field(in view: NSView) -> NSSearchField? {
                if let input = view as? NSSearchField { return input }
                for child in view.subviews {
                    if let input = field(in: child) { return input }
                }
                return nil
            }
            func wait(_ message: String, for condition: () -> Bool) async throws {
                let deadline = ContinuousClock.now + .seconds(4)
                while true {
                    await Task.yield()
                    host.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    if condition() { return }
                    guard ContinuousClock.now < deadline else {
                        XCTFail(message)
                        throw AppError.invalidResponse
                    }
                    try await Task.sleep(for: .milliseconds(15))
                }
            }
            func command(_ key: String, _ code: UInt16) throws {
                let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
                XCTAssertTrue(window.performKeyEquivalent(with: event))
            }
            func capture(_ name: String) throws -> NSBitmapImageRep {
                let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: image)
                let shot = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                         uniformTypeIdentifier: "public.png")
                shot.name = "SettingsSearch-\(theme.rawValue)-\(name)"
                shot.lifetime = .keepAlways
                add(shot)
                return image
            }
            try await wait("Settings didn't open") { !host.subviews.isEmpty }
            func checkSelection(_ image: NSBitmapImageRep) throws {
                let scale = image.pixelsWide / 760
                func table(_ view: NSView) -> NSTableView? {
                    if let table = view as? NSTableView { return table }
                    return view.subviews.lazy.compactMap(table).first
                }
                let list = try XCTUnwrap(table(host))
                XCTAssertGreaterThanOrEqual(list.selectedRow, 0)
                let rect = host.convert(list.rect(ofRow: list.selectedRow), from: list)
                let center = Int(host.isFlipped ? rect.midY : host.bounds.height - rect.midY)
                let band = (center - 11)..<(center + 11)
                XCTAssertTrue(host.bounds.contains(rect))
                for y in stride(from: center - 11, through: center + 11, by: 2) {
                    for x in 17..<34 {
                        let color = try XCTUnwrap(image.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB))
                        guard color.saturationComponent * color.brightnessComponent < 0.15 else {
                            return XCTFail("Unexpected colored Settings icon in \(theme)")
                        }
                    }
                }
                for interval in [18..<40, 46..<150] {
                    let pixels = try band.flatMap { y in
                        try interval.map { x in
                            try XCTUnwrap(image.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB)).brightnessComponent
                        }
                    }
                    XCTAssertGreaterThan((pixels.max() ?? 0) - (pixels.min() ?? 1), 0.4, "Unreadable selected \(theme) row")
                }
            }
            try checkSelection(capture("active"))
            window.resignKey()
            window.displayIfNeeded()
            try checkSelection(capture("inactive"))
            window.makeKeyAndOrderFront(nil)
            if theme == .light {
                func formScroll(in view: NSView) -> NSScrollView? {
                    if let scroll = view as? NSScrollView, scroll.bounds.width > host.bounds.width / 2,
                       let document = scroll.documentView, document.bounds.height > scroll.bounds.height { return scroll }
                    return view.subviews.lazy.compactMap(formScroll).first
                }
                let form = try XCTUnwrap(formScroll(in: host))
                let document = try XCTUnwrap(form.documentView)
                let offset = form.contentView.bounds.height * 0.75
                form.contentView.scroll(to: .init(x: 0, y: document.isFlipped ? offset : document.bounds.height - offset - form.bounds.height))
                form.reflectScrolledClipView(form.contentView)
                let labels = try await renderedPoint("Card labels", in: host)
                try click(window, at: labels)
                let rows = try await renderedPoint("Home rows", in: host, capture: "expanded-labels")
                try await choose("Off") { try queueClick(window, at: .init(x: 701, y: rows.y)) }
                try await wait("The Home rows picker did not apply") {
                    viewer.cards.captions.customization(in: .home) == .hide
                }
                XCTAssertEqual(MacViewer(profileID: viewer.profileID, defaults: defaults).cards.captions.customization(in: .home), .hide)
                XCTAssertEqual(viewer.cards.captions.customization(in: .search), captions.customization(in: .search))
                viewer.cards.captions = captions
            }
            if theme == .pureBlack { continue }
            try command("f", 3)
            for (query, id) in [("rewind on resume", "resume-rewind"), ("search results labels", "card-label-view-search"),
                                ("anime intros behavior", "skip-rule-intro-anime"),
                                ("related titles", "mac-related"), ("movie show logo size", "detail-logo-size"),
                                ("ratings spoilers IMDb", "detail-rating-source-imdb"), ("show content ratings", "content-ratings"),
                                ("show release notes on startup", "release-notes-startup")] {
                try await wait("Search didn't receive keyboard focus") { field(in: host)?.currentEditor() != nil }
                let editor = try XCTUnwrap(field(in: host)?.currentEditor() as? NSTextView)
                editor.insertText(query, replacementRange: .init(location: 0, length: editor.string.utf16.count))
                try await wait("Query didn't update") { field(in: host)?.stringValue == query }
                let index = SettingsSearchIndex(entries: MacSettingsCatalog(session: session).entries, locale: Locale(identifier: "en_US"))
                XCTAssertEqual(index.results(for: query).first?.id, id)
                _ = try capture("\(id)-results")
                editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                try await wait("Return did not reveal \(id)") { field(in: host)?.currentEditor() == nil }
                let destination = try capture(id)
                let scale = destination.pixelsWide / 760
                let outline = (52..<570).filter { y in
                    [250, 348, 490, 562, 700].allSatisfy { x in
                        guard let color = destination.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB) else { return false }
                        return theme == .dark ? color.brightnessComponent > 0.60 : color.brightnessComponent < 0.48
                    }
                }
                XCTAssertGreaterThanOrEqual(outline.count, 2, "Missing visible row outline for \(id)")
                try command("[", 33)
                try await wait("Back lost the query or keyboard focus") {
                    field(in: host)?.stringValue == query && field(in: host)?.currentEditor() != nil
                }
                _ = try capture("\(id)-returned")
                XCTAssertEqual(viewer.playback.settings, playback)
                XCTAssertEqual(viewer.cards.captions, captions)
                XCTAssertFalse(viewer.related.enabled)
                XCTAssertEqual(viewer.detailPage.settings, .default)
                XCTAssertTrue(viewer.contentRatings.showsRatings)
                XCTAssertTrue(session.releaseNotes.showsOnStartup)
            }
        }
    }

    private struct PlaybackPreferencesForm: View {
        enum Section { case tracks, streaming }
        let session: MacSession
        let section: Section

        var body: some View {
            Form {
                if let viewer = session.viewer {
                    switch section {
                    case .tracks:
                        MacSettingsSection(title: PlaybackFormSection.audio.title, systemImage: "speaker.wave.2") {
                            MacAudioPreferences(playback: viewer.playback, policy: viewer.audioPolicy, hasLibrary: session.library != nil)
                        }
                        MacSubtitlePreferences(behavior: viewer.subtitleBehavior, policy: viewer.subtitlePolicy)
                    case .streaming:
                        if let support = session.library?.qualitySupport {
                            @Bindable var playback = viewer.playback
                            MacStreamingPreferences(settings: $playback.settings.streaming, support: support)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .environment(\.locale, Locale(identifier: "en_US"))
            .transaction { $0.disablesAnimations = true }
        }
    }

    private func playbackSession(defaults: UserDefaults, store: AccountStore) throws -> MacSession {
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { store }
        session.choosingServer = true
        let server = MediaServer(id: "fixture", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        return session
    }

    private func switches(in view: NSView) -> [NSSwitch] {
        if let control = view as? NSSwitch, !control.isHiddenOrHasHiddenAncestor { return [control] }
        return view.subviews.flatMap { switches(in: $0) }
    }

    func testCardMenusPersistForTheActiveViewerOnly() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "guest", defaults: defaults)
        let host = NSHostingView(rootView: Form {
            MacSettingsSection(title: "Cards", systemImage: "rectangle.stack") {
                MacCardAppearanceControls(watch: viewer.watchStatus, density: viewer.density)
            }
        }
        .formStyle(.grouped)
        .environment(\.locale, Locale(identifier: "en_US"))
        .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 560, height: 480))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let frames = switches(in: host).map { $0.convert($0.bounds, to: nil) }.sorted { $0.midY > $1.midY }
        XCTAssertEqual(frames.count, 2)
        let count = try XCTUnwrap(frames.first)
        let progress = try XCTUnwrap(frames.last)
        let row = (count.midY - progress.midY) / 2
        try await selectMenuItem("Green", replacing: "White", in: window, at: .init(x: count.midX, y: count.midY + row))
        try await selectMenuItem("Floating", replacing: "Attached", in: window, at: .init(x: count.midX, y: count.midY - row))
        try await selectMenuItem("Huge", replacing: "Default", in: window, at: .init(x: progress.midX, y: progress.midY - row))
        try click(window, at: .init(x: count.midX, y: count.midY))
        await Task.yield()
        let restored = MacViewer(profileID: "guest", defaults: defaults)
        XCTAssertEqual(restored.watchStatus.color, .green)
        XCTAssertEqual(restored.watchStatus.episodeCountStyle, .floating)
        XCTAssertFalse(restored.watchStatus.showsUnwatchedEpisodeCount)
        XCTAssertEqual(restored.density.density, .extraLarge)
        XCTAssertEqual(UIDensitySettingsStore(defaults: defaults).load(), .default)
    }

    func testDefaultPlayerKeepsUnavailableChoicesDisabledAndPlozzSelectionDeviceWide() async throws {
        let cases: [(ExternalPlayer, String, String)] = [
            (.infuse, "", "Infuse (not installed)"), (.vlc, "", "VLC (not installed)"),
            (.nativePlayer, "", "Native Player (unavailable)"), (.custom, "", "Custom (unavailable)"),
            (.custom, "fixture-player://open?source={url}", "Custom (not installed)")
        ]
        for (saved, template, title) in cases {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = AccountStore(secureStore: InMemorySecureStore())
            let session = try playbackSession(defaults: defaults, store: store)
            defer { session.library?.deactivate() }
            let original = session.profileID
            let installed: ExternalPlayer = saved == .vlc ? .infuse : .vlc
            let available = ["Plozz", installed.name]
            func settings(_ session: MacSession, legacy: ExternalPlayer) -> some View {
                Form {
                    MacSettingsSection(title: PlaybackFormSection.advanced.title, systemImage: "gearshape") {
                        MacExternalPlayerPicker(legacy: .init(player: legacy, customURLTemplate: template),
                                                model: session.externalPlayer) { choice in
                            choice.player == installed ? URL(fileURLWithPath: "/Applications/Fixture.app") : nil
                        }
                    }
                }
                .id(session.profileID)
                .formStyle(.grouped)
                .environment(\.scenePhase, .active)
                .environment(\.locale, Locale(identifier: "en_US"))
                .transaction { $0.disablesAnimations = true }
            }
            let host = NSHostingView(rootView: settings(session, legacy: saved))
            host.sizingOptions = []
            let window = offscreenWindow(size: .init(width: 560, height: 310))
            window.contentView = host
            window.orderBack(nil)
            defer { window.close() }
            func render(_ name: String? = nil) async throws {
                await Task.yield()
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                guard let name else { return }
                let image = try renderedShelf(host)
                let shot = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                         uniformTypeIdentifier: "public.png")
                shot.name = "PlayerChoice-\(name)"
                shot.lifetime = .keepAlways
                add(shot)
            }
            try await render(saved == .nativePlayer ? "Unavailable" : nil)
            XCTAssertEqual(session.externalPlayer.settings.player, saved)
            XCTAssertEqual(ExternalPlayerSettingsModel(defaults: defaults).settings.player, saved)
            let point = CGPoint(x: 512, y: 310 - 68)
            try await selectMenuItem("Plozz", replacing: title, in: window, at: point, choices: available)
            XCTAssertEqual(session.externalPlayer.settings.player, .builtIn)
            XCTAssertEqual(session.externalPlayer.settings.customURLTemplate, template)
            XCTAssertEqual(ExternalPlayerSettingsModel(defaults: defaults).settings.player, .builtIn)
            session.addProfile(named: "Guest")
            XCTAssertNotEqual(session.profileID, original)
            host.rootView = settings(session, legacy: installed)
            try await render()
            XCTAssertEqual(session.externalPlayer.settings.player, .builtIn)
            try await selectMenuItem(installed.name, replacing: "Plozz", in: window, at: point, choices: available)
            XCTAssertEqual(session.externalPlayer.settings.player, installed)
            try await render()
            try await selectMenuItem("Plozz", replacing: installed.name, in: window, at: point, choices: available)
            let restored = MacSession(defaults: defaults, initialVolume: 0)
            restored.restore { store }
            defer { restored.library?.deactivate() }
            restored.select(profile: original)
            XCTAssertEqual(restored.viewer?.profileID, original)
            host.rootView = settings(restored, legacy: saved)
            try await render(saved == .nativePlayer ? "Restored" : nil)
            XCTAssertEqual(restored.externalPlayer.settings.player, .builtIn)
            try await selectMenuItem("Plozz", replacing: "Plozz", in: window, at: point, choices: available)
        }
    }

    func testCustomPlayerEditorAndPlayWithShareTheSavedDeviceTemplate() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = try playbackSession(defaults: defaults, store: store)
        defer { session.library?.deactivate() }
        let model = session.externalPlayer
        let template = "fixture-player://open?source={url}"
        let lookup: MacExternalPlayer.ApplicationLookup = { settings in
            settings.player == .custom && settings.customURLTemplate == template
                ? URL(fileURLWithPath: "/Applications/Fixture.app") : nil
        }
        let host = NSHostingView(rootView: Form {
            MacSettingsSection(title: PlaybackFormSection.advanced.title, systemImage: "gearshape") {
                MacExternalPlayerPicker(legacy: .init(), model: model, applicationURL: lookup)
                MacCustomPlayerEditor(model: model, expanded: true)
            }
        }
        .formStyle(.grouped)
        .environment(\.locale, Locale(identifier: "en_US"))
        .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 560, height: 440))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func input(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            for child in view.subviews {
                if let field = input(in: child) { return field }
            }
            return nil
        }
        func submit(_ text: String) async throws {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let field = try XCTUnwrap(input(in: host))
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.insertText(text, replacementRange: .init(location: 0, length: editor.string.utf16.count))
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            await Task.yield()
            host.layoutSubtreeIfNeeded()
        }
        try await submit("https://example.invalid/play?url={url}")
        XCTAssertEqual(ExternalPlayerSettingsModel(defaults: defaults).settings, .init())
        try await submit(template)
        XCTAssertEqual(model.settings, .init(player: .custom, customURLTemplate: template))
        try await selectMenuItem("Plozz", replacing: "Custom player", in: window,
                                 at: .init(x: 512, y: 440 - 68), choices: ["Plozz", "Custom player"])
        session.addProfile(named: "Guest")
        let saved = ExternalPlayerSettingsModel(defaults: defaults).settings
        XCTAssertEqual(saved, .init(player: .builtIn, customURLTemplate: template))
        XCTAssertEqual(session.externalPlayer.settings, saved)
        let options = MacExternalPlayer.playWithOptions(saved, applicationURL: lookup)
        var selection: ExternalPlayer?
        let actions = NSHostingView(rootView: Menu("More actions") {
            MacExternalPlayerActions(players: options) { selection = $0 }
        }.environment(\.locale, Locale(identifier: "en_US")).frame(width: 560, height: 440))
        window.contentView = actions
        await Task.yield()
        actions.layoutSubtreeIfNeeded()
        try await choose("Custom player", in: "Play With") { try click(window, at: .init(x: 280, y: 220)) }
        XCTAssertEqual(selection, .custom)
        XCTAssertEqual(model.settings, saved)
    }

    func testSubtitleFontMenuFollowsProfileAndRestoresOnRelaunch() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = try playbackSession(defaults: defaults, store: store)
        defer { session.library?.deactivate() }
        func settings(_ session: MacSession) -> some View {
            MacPlaybackSettings(session: session, page: .subtitles)
                .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "en_US"))
                .transaction { $0.disablesAnimations = true }
        }
        let host = NSHostingView(rootView: settings(session))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 800, height: 940))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func fontPoint() async throws -> CGPoint {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let frames = switches(in: host).map { $0.convert($0.bounds, to: nil) }.sorted { $0.midY > $1.midY }
            let remember = try XCTUnwrap(frames.dropFirst().first)
            return .init(x: remember.midX, y: remember.midY - 38)
        }
        let choices = SubtitleFontFamily.allCases.map(\.displayName) + ["System Fonts"]
        let menlo = try XCTUnwrap(NSFontManager.shared.font(withFamily: "Menlo", traits: [], weight: 5,
                                                           size: NSFont.systemFontSize))
        let viewer = try XCTUnwrap(session.viewer)
        try await selectMenuItem("Lexend", replacing: "Atkinson Hyperlegible", in: window, at: fontPoint(),
                                 choices: choices)
        XCTAssertEqual(viewer.subtitles.style.fontFamily, .lexend)
        try await selectMenuItem("Menlo", replacing: nil, in: window, at: fontPoint(), submenu: "System Fonts")
        XCTAssertEqual(viewer.subtitles.style.systemFont, .named(menlo.fontName))
        session.addProfile(named: "Guest")
        let guest = try XCTUnwrap(session.viewer)
        XCTAssertNotEqual(guest.profileID, viewer.profileID)
        XCTAssertNil(guest.subtitles.style.systemFont)
        try await selectMenuItem("Roboto", replacing: "Atkinson Hyperlegible", in: window, at: fontPoint(), choices: choices)
        XCTAssertEqual(guest.subtitles.style.fontFamily, .roboto)

        session.select(profile: viewer.profileID)
        let restored = MacSession(defaults: defaults, initialVolume: 0)
        restored.restore { store }
        defer { restored.library?.deactivate() }
        host.rootView = settings(restored)
        let saved = try XCTUnwrap(restored.viewer)
        XCTAssertEqual(saved.profileID, viewer.profileID)
        XCTAssertEqual(saved.subtitles.style.systemFont, .named(menlo.fontName))
        try await selectMenuItem("Menlo", replacing: "Menlo", in: window, at: fontPoint(), submenu: "System Fonts")
        try await selectMenuItem("Lexend", replacing: "Menlo", in: window, at: fontPoint(), choices: choices + ["Menlo"])
        XCTAssertNil(saved.subtitles.style.systemFont)
        XCTAssertNil(saved.subtitles.style.fontDescriptor)
        XCTAssertEqual(saved.subtitles.style.fontFamily, .lexend)
        restored.select(profile: guest.profileID)
        try await selectMenuItem("Roboto", replacing: "Roboto", in: window, at: fontPoint(), choices: choices)
        restored.select(profile: viewer.profileID)
        try await selectMenuItem("Lexend", replacing: "Lexend", in: window, at: fontPoint(), choices: choices)
    }

    func testStreamingControlsFollowProfileAndRestoreOnRelaunch() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = try playbackSession(defaults: defaults, store: store)
        defer { session.library?.deactivate() }
        let support = try XCTUnwrap(session.library?.qualitySupport)
        let locale = Locale(identifier: "en_US")
        let qualities = support.supportedPresets.map { $0.title.macString(locale: locale) } + ["Custom…"]
        let codecs = support.codecs.map { $0.title.macString(locale: locale) }
        let host = NSHostingView(rootView: PlaybackPreferencesForm(session: session, section: .streaming))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 560, height: 320))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        func check(_ previous: StreamingQualitySettings, changeTo selection: StreamingQualitySettings? = nil) async throws {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let viewer = try XCTUnwrap(host.rootView.session.viewer)
            XCTAssertEqual(viewer.playback.settings.streaming, previous)
            let controls = switches(in: host)
            XCTAssertEqual(controls.count, 1)
            let force = try XCTUnwrap(controls.first)
            XCTAssertEqual(force.state, previous.forceTranscoding ? .on : .off)
            let frame = force.convert(force.bounds, to: nil)
            let next = selection ?? previous
            for (row, before, after, choices) in [(3, previous.local.title, next.local.title, qualities),
                                                  (2, previous.remote.title, next.remote.title, qualities),
                                                  (1, previous.codec.title, next.codec.title, codecs)] {
                try await selectMenuItem(after.macString(locale: locale), replacing: before.macString(locale: locale),
                                         in: window, at: .init(x: frame.midX, y: frame.midY + CGFloat(row) * 38),
                                         choices: choices)
            }
            if previous.forceTranscoding != next.forceTranscoding {
                try click(window, at: .init(x: 100, y: frame.midY))
                await Task.yield()
                host.layoutSubtreeIfNeeded()
            }
            XCTAssertEqual(force.state, next.forceTranscoding ? .on : .off)
            XCTAssertEqual(viewer.playback.settings.streaming, next)
        }

        var home = StreamingQualitySettings.default
        home.local = .hd1080
        home.remote = .hd720
        home.codec = .preferH264
        home.forceTranscoding = true
        let homeID = session.profileID
        try await check(.default, changeTo: home)
        session.addProfile(named: "Guest")
        let guestID = session.profileID
        XCTAssertNotEqual(guestID, homeID)
        var guest = StreamingQualitySettings.default
        guest.local = .hd720High
        guest.remote = .sd480
        guest.codec = .preferHEVC
        try await check(.default, changeTo: guest)
        session.select(profile: homeID)
        try await check(home)

        let restored = MacSession(defaults: defaults, initialVolume: 0)
        restored.restore { store }
        defer { restored.library?.deactivate() }
        XCTAssertEqual(restored.profileID, homeID)
        host.rootView = PlaybackPreferencesForm(session: restored, section: .streaming)
        var unforced = home
        unforced.forceTranscoding = false
        try await check(home, changeTo: unforced)
        restored.select(profile: guestID)
        try await check(guest)
        restored.select(profile: homeID)
        try await check(unforced)
    }

    func testSiloOnlyStreamingShowsUnsupportedSavedChoicesUntilExplicitRecovery() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = try playbackSession(defaults: defaults, store: store)
        defer { session.library?.deactivate() }
        let jellyfin = try XCTUnwrap(session.library?.account)
        let host = NSHostingView(rootView: PlaybackPreferencesForm(session: session, section: .streaming))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 640, height: 520))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        func forceFrame() async throws -> CGRect {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let force = try XCTUnwrap(switches(in: host).first)
            return force.convert(force.bounds, to: nil)
        }
        let frame = try await forceFrame()
        // Recover the remote warning first so the codec row returns to its original
        // coordinates.
        let remote = CGPoint(x: frame.midX, y: frame.midY + 76)
        let codec = CGPoint(x: frame.midX, y: frame.midY + 38)
        let low = "240p · 500 Kbps"
        let hevc = "Prefer HEVC (H.265)"
        try await selectMenuItem(low, replacing: "Maximum", in: window, at: remote)
        try await selectMenuItem(hevc, replacing: "Automatic", in: window, at: codec)
        let saved = try XCTUnwrap(session.viewer?.playback.settings.streaming)
        XCTAssertEqual(saved.remote, .low)
        XCTAssertEqual(saved.codec, .preferHEVC)

        let auth = SiloAuthentication(baseURL: try XCTUnwrap(URL(string: "https://silo.example.test")),
                                      http: OnboardingPreviewHTTP(approved: true))
        let challenge = try await auth.beginPairing()
        let poll = try await auth.poll(challenge, deviceID: "test")
        let tokens = try XCTUnwrap(poll.tokens)
        let profiles = try await auth.profiles(token: tokens.access_token)
        let login = try await auth.makeSession(tokens: tokens, profile: XCTUnwrap(profiles.first { !$0.has_pin }),
                                               profileToken: nil, deviceID: "test")
        let silo = try store.registerAuthenticatedSession(login).account
        session.profiles.setActiveAccountIDs([silo.id], forProfile: session.profileID)
        let restored = MacSession(defaults: defaults, initialVolume: 0)
        restored.restore { store }
        defer { restored.library?.deactivate() }
        XCTAssertEqual(restored.profileID, session.profileID)
        XCTAssertEqual(restored.library?.qualitySupport, .silo)
        host.rootView = PlaybackPreferencesForm(session: restored, section: .streaming)
        let restricted = try await forceFrame()
        let settings = PlaybackSettingsStore(defaults: defaults)
        XCTAssertEqual(restored.viewer?.playback.settings.streaming, saved)
        XCTAssertEqual(settings.load().streaming, saved)
        let locale = Locale(identifier: "en_US")
        let allowed = StreamingQualitySupport.silo
        let presets = allowed.supportedPresets.map { $0.title.macString(locale: locale) } + ["Custom…"]
        let codecs = allowed.codecs.map { $0.title.macString(locale: locale) }
        try await selectMenuItem("Custom…", replacing: low, in: window, at: remote, choices: presets)
        let opening = ContinuousClock.now + .seconds(4)
        while !(window.attachedSheet?.firstResponder is NSTextView), ContinuousClock.now < opening {
            try await Task.sleep(for: .milliseconds(20))
        }
        let sheet = try XCTUnwrap(window.attachedSheet)
        let editor = try XCTUnwrap(sheet.firstResponder as? NSTextView)
        XCTAssertEqual(editor.string, "500")
        let field = editor.convert(editor.bounds, to: nil)
        let resolution = CGPoint(x: field.maxX - 24, y: field.midY + 38)
        let heights = allowed.heights.map { "\($0)p" }
        try await selectMenuItem("720p", replacing: "240p", in: sheet, at: resolution, choices: heights)
        try await selectMenuItem("720p", replacing: "720p", in: sheet, at: resolution, choices: heights)
        XCTAssertEqual(settings.load().streaming, saved)
        sheet.cancelOperation(nil)
        let closing = ContinuousClock.now + .seconds(4)
        while window.attachedSheet != nil, ContinuousClock.now < closing {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard window.attachedSheet == nil else { return XCTFail("Cancel did not dismiss the custom quality editor") }
        XCTAssertEqual(settings.load().streaming, saved)
        try await selectMenuItem("720p · 2 Mbps", replacing: low, in: window, at: remote, choices: presets)
        let codecOnly = try await forceFrame()
        XCTAssertLessThan(restricted.midY, codecOnly.midY, "Missing quality warning")
        XCTAssertLessThan(codecOnly.midY, frame.midY, "Missing codec warning")
        var recovered = saved
        recovered.remote = .hd720
        XCTAssertEqual(settings.load().streaming, recovered)
        try await selectMenuItem("Prefer H.264", replacing: hevc, in: window, at: codec, choices: codecs)
        recovered.codec = .preferH264
        let valid = try await forceFrame()
        XCTAssertEqual(valid.midY, frame.midY, accuracy: 1)
        XCTAssertEqual(settings.load().streaming, recovered)
        try await selectMenuItem("720p · 2 Mbps", replacing: "720p · 2 Mbps", in: window, at: remote, choices: presets)
        try await selectMenuItem("Prefer H.264", replacing: "Prefer H.264", in: window, at: codec, choices: codecs)

        restored.profiles.setActiveAccountIDs([silo.id, jellyfin.id], forProfile: restored.profileID)
        restored.select(profile: restored.profileID)
        XCTAssertEqual(restored.library?.qualitySupport, .standard)
        _ = try await forceFrame()
        XCTAssertEqual(restored.viewer?.playback.settings.streaming, recovered)
        try await selectMenuItem(low, replacing: "720p · 2 Mbps", in: window, at: remote, choices: presets + [low])
        try await selectMenuItem(hevc, replacing: "Prefer H.264", in: window, at: codec, choices: codecs + [hevc])
        XCTAssertEqual(settings.load().streaming, saved)
    }

    func testTrackCategoryControlsFollowProfileAndRestoreOnRelaunch() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = try playbackSession(defaults: defaults, store: store)
        defer { session.library?.deactivate() }
        let host = NSHostingView(rootView: PlaybackPreferencesForm(session: session, section: .tracks))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 560, height: 760))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        enum Section { case audio, subtitles }
        func point(_ section: Section, row: Int = 0) async throws -> CGPoint {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let controls = switches(in: host).map { (frame: $0.convert($0.bounds, to: nil), state: $0.state) }
                .sorted { $0.frame.midY > $1.frame.midY }
            guard controls.count == 3 else {
                XCTFail("Expected both category switches and Remember audio per series")
                throw AppError.invalidResponse
            }
            let spacing = (controls[0].frame.midY - controls[1].frame.midY) / (controls[0].state == .on ? 5 : 2)
            let anchor = controls[section == .audio ? 0 : 2].frame
            return CGPoint(x: row == 0 ? 100 : anchor.midX, y: anchor.midY - CGFloat(row) * spacing)
        }
        func select(_ title: String, in section: Section, row: Int, replacing previous: String) async throws {
            try await selectMenuItem(title, replacing: previous, in: window, at: point(section, row: row))
        }
        func toggle(_ section: Section) async throws {
            try click(window, at: await point(section))
            await Task.yield()
        }

        let original = try XCTUnwrap(session.viewer)
        try await select("Japanese", in: .audio, row: 1, replacing: "Original language")
        try await select("Off", in: .subtitles, row: 1, replacing: "On")
        try await select("French", in: .subtitles, row: 2, replacing: "Device Default")
        try await select("Prefer SDH", in: .subtitles, row: 3, replacing: "Prefer Non-SDH")
        var behavior = SubtitleBehavior(subtitleMode: .off, preferredSubtitleLanguage: "fr", hearingImpairedPreference: .preferSDH)
        XCTAssertEqual(original.playback.settings.audioLanguagePreference, .language("ja"))
        XCTAssertEqual(original.subtitleBehavior.settings, behavior)

        try await toggle(.audio)
        try await toggle(.subtitles)
        XCTAssertEqual(original.audioPolicy.overrides, AudioPolicy.smartDefaultOverrides())
        let base = SubtitlePolicy.inheriting(from: behavior).basePolicy
        XCTAssertEqual(original.subtitlePolicy.overrides, SubtitlePolicy.smartDefaultOverrides(base: base))
        try await select("German", in: .audio, row: 1, replacing: "Device language")
        try await select("Spanish", in: .audio, row: 2, replacing: "Device language")
        try await select("Italian", in: .audio, row: 3, replacing: "Original language")
        try await select("On", in: .subtitles, row: 1, replacing: "Forced Only")
        try await select("Off", in: .subtitles, row: 2, replacing: "On")
        try await select("Forced Only", in: .subtitles, row: 3, replacing: "On")
        try await select("Swedish", in: .subtitles, row: 5, replacing: "French")
        behavior.preferredSubtitleLanguage = "sv"
        let audio: [ContentCategory: AudioLanguagePreference] = [
            .movie: .language("de"), .tvShow: .language("es"), .anime: .language("it")
        ]
        var subtitles = SubtitlePolicy.smartDefaultOverrides(base: base)
        subtitles[.movie]?.mode = .all
        subtitles[.tvShow]?.mode = .off
        subtitles[.anime]?.mode = .forcedOnly
        XCTAssertEqual(original.audioPolicy.overrides, audio)
        XCTAssertEqual(original.subtitlePolicy.overrides, subtitles)
        let resolved = original.subtitlePolicy.resolvedPolicy(behavior: original.subtitleBehavior.settings)
        for category in ContentCategory.allCases {
            XCTAssertEqual(resolved.effectiveRule(for: category).preferredLanguage, "sv")
        }

        session.addProfile(named: "Guest")
        let guest = try XCTUnwrap(session.viewer)
        XCTAssertNotEqual(guest.profileID, original.profileID)
        XCTAssertTrue(guest.audioPolicy.overrides.isEmpty)
        XCTAssertTrue(guest.subtitlePolicy.overrides.isEmpty)
        try await select("Device language", in: .audio, row: 1, replacing: "Original language")
        try await select("Forced Only", in: .subtitles, row: 1, replacing: "On")
        XCTAssertEqual(guest.playback.settings.audioLanguagePreference, .device)
        XCTAssertEqual(guest.subtitleBehavior.settings.subtitleMode, .forcedOnly)
        try await toggle(.audio)
        try await toggle(.subtitles)
        try await select("Japanese", in: .audio, row: 3, replacing: "Original language")
        try await select("Off", in: .subtitles, row: 3, replacing: "On")
        session.select(profile: original.profileID)
        let returned = try XCTUnwrap(session.viewer)
        XCTAssertEqual(returned.audioPolicy.overrides, audio)
        XCTAssertEqual(returned.subtitlePolicy.overrides, subtitles)
        try await toggle(.audio)
        XCTAssertTrue(returned.audioPolicy.overrides.isEmpty)
        XCTAssertEqual(returned.subtitlePolicy.overrides, subtitles)
        try await toggle(.subtitles)
        XCTAssertTrue(returned.subtitlePolicy.overrides.isEmpty)
        XCTAssertEqual(returned.playback.settings.audioLanguagePreference, .language("ja"))
        XCTAssertEqual(returned.subtitleBehavior.settings, behavior)

        let restored = MacSession(defaults: defaults, initialVolume: 0)
        restored.restore { store }
        defer { restored.library?.deactivate() }
        let viewer = try XCTUnwrap(restored.viewer)
        XCTAssertEqual(viewer.profileID, original.profileID)
        XCTAssertTrue(viewer.audioPolicy.overrides.isEmpty)
        XCTAssertTrue(viewer.subtitlePolicy.overrides.isEmpty)
        XCTAssertEqual(viewer.playback.settings.audioLanguagePreference, .language("ja"))
        XCTAssertEqual(viewer.subtitleBehavior.settings, behavior)
        host.rootView = PlaybackPreferencesForm(session: restored, section: .tracks)
        try await select("Japanese", in: .audio, row: 1, replacing: "Japanese")
        try await select("Off", in: .subtitles, row: 1, replacing: "Off")
        try await select("Swedish", in: .subtitles, row: 2, replacing: "Swedish")
        try await select("Prefer SDH", in: .subtitles, row: 3, replacing: "Prefer SDH")
        restored.select(profile: guest.profileID)
        XCTAssertEqual(restored.viewer?.playback.settings.audioLanguagePreference, .device)
        XCTAssertEqual(restored.viewer?.subtitleBehavior.settings.subtitleMode, .forcedOnly)
        XCTAssertEqual(restored.viewer?.audioPolicy.overrides[.anime], .language("ja"))
        XCTAssertEqual(restored.viewer?.subtitlePolicy.overrides[.anime]?.mode, .off)
        try await select("Japanese", in: .audio, row: 3, replacing: "Japanese")
        try await select("Off", in: .subtitles, row: 3, replacing: "Off")
    }

    func testContentRatingControlFollowsProfileAndRestoresOnRelaunch() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { store }
        session.choosingServer = true
        let server = MediaServer(id: "fixture", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        defer { session.library?.deactivate() }
        let original = try XCTUnwrap(session.viewer)
        let home = original.hero.settings
        let detail = original.detailPage.settings
        let spoilers = original.spoilers.settings
        XCTAssertTrue(original.contentRatings.showsRatings)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 580), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session).defaultAppStorage(defaults)
            .environment(\.locale, Locale(identifier: "en_US")).transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func editor(in view: NSView) -> NSTextView? {
            if let field = view as? NSSearchField { return field.currentEditor() as? NSTextView }
            for child in view.subviews {
                if let result = editor(in: child) { return result }
            }
            return nil
        }
        func wait(_ ready: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            repeat {
                await Task.yield()
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                if ready() { return }
                try await Task.sleep(for: .milliseconds(15))
            } while ContinuousClock.now < deadline
            XCTFail("Content rating controls did not settle")
            throw AppError.invalidResponse
        }
        try await wait { !host.subviews.isEmpty }
        let find = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        XCTAssertTrue(window.performKeyEquivalent(with: find))
        try await wait { editor(in: host) != nil }
        let input = try XCTUnwrap(editor(in: host))
        input.insertText("show content ratings", replacementRange: input.selectedRange())
        try await wait { input.string == "show content ratings" }
        input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await wait { editor(in: host) == nil }
        let contentRatings = try await renderedPoint("Show content ratings", in: host)
        try click(window, at: .init(x: 712, y: contentRatings.y))
        try await wait { !original.contentRatings.showsRatings }
        XCTAssertFalse(original.contentRatings.showsRatings)
        XCTAssertEqual(original.hero.settings, home)
        XCTAssertEqual(original.detailPage.settings, detail)
        XCTAssertEqual(original.spoilers.settings, spoilers)
        session.addProfile(named: "Guest")
        let guest = try XCTUnwrap(session.viewer)
        XCTAssertNotEqual(guest.profileID, original.profileID)
        XCTAssertTrue(guest.contentRatings.showsRatings)
        let originalName = try XCTUnwrap(session.roster.first { $0.id == original.profileID }?.name)
        let profile = try await renderedPoint("Guest", in: host, capture: "Settings-Profile")
        try await choose(originalName) { try queueClick(window, at: profile) }
        try await wait { session.profileID == original.profileID }
        XCTAssertEqual(session.viewer?.contentRatings.showsRatings, false)
        let restored = MacSession(defaults: defaults, initialVolume: 0)
        restored.restore { store }
        defer { restored.library?.deactivate() }
        XCTAssertEqual(restored.profileID, original.profileID)
        XCTAssertEqual(restored.viewer?.contentRatings.showsRatings, false)
        restored.select(profile: guest.profileID)
        XCTAssertEqual(restored.viewer?.contentRatings.showsRatings, true)
    }

    func testTrailerVolumeFollowsTheViewerWithoutChangingThemeOrMute() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try playbackSession(defaults: defaults, store: AccountStore(secureStore: InMemorySecureStore()))
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let viewer = library.viewer
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        viewer.heroBackground.settings.trailerVolume = .init(0.42)
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .trailersAndMusic)
            .modifier(MacAmbientScope(session: session, library: library))
            .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 850, height: 720))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        _ = try await renderedPoint("Trailer volume", in: host, capture: "Trailer-volume-Mac")
        let trailer = session.ambient.trailer
        XCTAssertEqual(trailer.player.volume, 0.42, accuracy: 0.001)
        trailer.setMuted(true)
        viewer.heroBackground.settings.trailerVolume = .init(0.13)
        let deadline = ContinuousClock.now + .seconds(2)
        while trailer.player.volume != 0.13, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(trailer.player.volume, 0.13, accuracy: 0.001)
        XCTAssertTrue(trailer.player.isMuted)
        XCTAssertEqual(viewer.themeMusic.settings.volume, .default)
    }

    func testSeasonPickerMenuPersistsForTheCurrentViewer() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let viewer = try XCTUnwrap(session.viewer)
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .detail)
            .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 800, height: 620))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let point = try await renderedPoint("Tabs", in: host, capture: "Season-picker-settings")
        try await selectMenuItem("Adaptive", replacing: "Tabs", in: window, at: point, choices: ["Tabs", "Menu", "Adaptive"])
        _ = try await renderedPoint("Adaptive", in: host)
        XCTAssertEqual(MacViewer(profileID: viewer.profileID, defaults: defaults).detailPage.settings.seasonPickerStyle, .adaptive)
        XCTAssertEqual(MacViewer(profileID: "Guest", defaults: defaults).detailPage.settings.seasonPickerStyle, .tabs)
    }

    func testSeasonPickerStaysOnDeviceWhenDetailSettingsSync() throws {
        let macSuite = UUID().uuidString
        let phoneSuite = UUID().uuidString
        let mac = try XCTUnwrap(UserDefaults(suiteName: macSuite))
        let phone = try XCTUnwrap(UserDefaults(suiteName: phoneSuite))
        defer {
            mac.removePersistentDomain(forName: macSuite)
            phone.removePersistentDomain(forName: phoneSuite)
        }
        let local = DetailPageSettingsModel(store: DetailPageSettingsStore(defaults: mac, namespace: "viewer"))
        local.settings.seasonPickerStyle = .adaptive
        XCTAssertNil(ProfileSettingsTransfer.capture(namespace: "viewer", defaults: mac)[DetailPageSettingsStore.baseKey])
        let remote = DetailPageSettingsStore(defaults: phone, namespace: "viewer")
        remote.save(.init(showsHeaderRatings: false, seasonPickerStyle: .menu))
        let snapshot = ProfileSettingsTransfer.capture(namespace: "viewer", defaults: phone)
        ProfileSettingsTransfer.apply(snapshot, namespace: "viewer", defaults: mac)
        let restored = DetailPageSettingsStore(defaults: mac, namespace: "viewer").load()
        XCTAssertEqual(restored.seasonPickerStyle, .adaptive)
        XCTAssertFalse(restored.showsHeaderRatings)
        XCTAssertEqual(remote.load().seasonPickerStyle, .menu)
    }

    func testDetailHeaderControlsPersistWithoutChangingHomeOrAnotherProfile() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "Cinema", defaults: defaults)
        @Bindable var model = viewer.detailPage
        let home = viewer.hero.settings
        let host = NSHostingView(rootView: Form {
            MacSettingsSection(title: "Movie & show details", systemImage: "film") {
                MacHeaderControls(logo: $model.settings.logoSize, text: $model.settings.textSize,
                                  ratings: $model.settings)
            }
        }.formStyle(.grouped).macAppearance(viewer.appearance).environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 560, height: 720))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func capture(_ name: String) throws {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            let shot = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                     uniformTypeIdentifier: "public.png")
            shot.name = "DetailControls-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
        }
        await Task.yield()
        try capture("Default")
        try click(window, at: .init(x: 410, y: 720 - 66))
        try click(window, at: .init(x: 296, y: 720 - 104))
        try await waitForEdits()
        func waitForEdits() async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while model.settings.logoSize.scale <= 1 || model.settings.textSize.scale >= 1 {
                guard ContinuousClock.now < deadline else { return XCTFail("The header controls didn't finish editing") }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try capture("Edited")
        let restored = MacViewer(profileID: viewer.profileID, defaults: defaults)
        XCTAssertGreaterThan(restored.detailPage.settings.logoSize.scale, 1)
        XCTAssertLessThan(restored.detailPage.settings.textSize.scale, 1)
        XCTAssertEqual(restored.hero.settings, home)
        XCTAssertEqual(MacViewer(profileID: "Guest", defaults: defaults).detailPage.settings, .default)
    }

    func testRatingsPageEditsTheSourcesHomeAndDetailsShare() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let viewer = try XCTUnwrap(session.viewer)
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .ratingsAndSpoilers)
            .environment(\._accessibilityReduceMotion, false)
            .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 800, height: 900))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let disclosure = try await renderedPoint("Unavailable", in: host, capture: "Ratings-collapsed")
        let collapsedSpoilers = try await renderedPoint("Hide spoilers", in: host)
        // Score marks spread horizontally but must stay on the disclosure title line.
        func firstRedMark(in frame: NSBitmapImageRep) throws -> Int? {
            let scale = CGFloat(frame.pixelsWide) / host.bounds.width
            let top = Int(host.bounds.height - disclosure.y)
            for x in stride(from: Int(disclosure.x) + 50, to: Int(host.bounds.width), by: 3) {
                for y in stride(from: top - 6, through: top + 6, by: 3) {
                    let color = try XCTUnwrap(frame.colorAt(x: Int(CGFloat(x) * scale),
                                                            y: Int(CGFloat(y) * scale))?.usingColorSpace(.sRGB))
                    if color.redComponent - max(color.greenComponent, color.blueComponent) > 0.55 { return x }
                }
            }
            return nil
        }
        let defaultX = try XCTUnwrap(firstRedMark(in: renderedShelf(host)))
        let limit = try await renderedPoint("Maximum ratings shown", in: host)
        try await selectMenuItem("Unlimited", replacing: "5", in: window, at: .init(x: host.bounds.maxX - 44, y: limit.y),
                                 choices: (1...10).map(String.init) + ["Unlimited"])
        XCTAssertEqual(viewer.hero.effectiveSettings.ratingPreferences.headerRatingLimit, .unlimited)
        XCTAssertEqual(MacViewer(profileID: viewer.profileID, defaults: defaults).detailPage.settings.headerRatingLimit,
                       .unlimited)
        let collapsedX = try XCTUnwrap(firstRedMark(in: renderedShelf(host)))
        XCTAssertLessThan(collapsedX, defaultX, "Unlimited should reveal the sixth source.")
        try click(window, at: disclosure)
        let animationDeadline = ContinuousClock.now + .seconds(2)
        while true {
            let frame = try renderedShelf(host)
            if let x = try firstRedMark(in: frame), x < collapsedX - 20 {
                try captureControl(frame, name: "Ratings-opening")
                break
            }
            guard ContinuousClock.now < animationDeadline else { return XCTFail("Rating marks didn't move into the preview") }
            try await Task.sleep(for: .milliseconds(10))
        }
        let lastSource = try await renderedPoint("Critics", in: host)
        let explanation = try await renderedPoint("connect a server or tracker", in: host)
        let imdb = try await renderedPoint("IMDb", in: host, capture: "Ratings-page")
        let expandedX = try XCTUnwrap(firstRedMark(in: renderedShelf(host)))
        XCTAssertLessThan(expandedX, collapsedX - 80)
        XCTAssertGreaterThan(explanation.y, imdb.y, "Explain availability before the rating switches.")
        XCTAssertGreaterThan(imdb.y, lastSource.y)
        try click(window, at: .init(x: host.convert(CGPoint(x: host.bounds.maxX - 40, y: 0), to: nil).x, y: imdb.y))
        let deadline = ContinuousClock.now + .seconds(3)
        while viewer.detailPage.settings.isEnabled(.init(.imdb), for: .movies) {
            guard ContinuousClock.now < deadline else { return XCTFail("The IMDb source didn't toggle") }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(viewer.detailPage.settings.isEnabled(.init(.imdb), for: .shows))
        XCTAssertFalse(viewer.hero.effectiveSettings.ratingPreferences.isEnabled(.init(.imdb), for: .movies))
        XCTAssertFalse(MacViewer(profileID: viewer.profileID, defaults: defaults).detailPage.settings
            .isEnabled(.init(.imdb), for: .movies))
        try click(window, at: try await renderedPoint("Unavailable", in: host))
        let collapseDeadline = ContinuousClock.now + .seconds(4)
        while abs(try await renderedPoint("Hide spoilers", in: host).y - collapsedSpoilers.y) > 1 {
            guard ContinuousClock.now < collapseDeadline else { return XCTFail("Rating switches didn't collapse") }
        }
        let edited = try renderedShelf(host)
        XCTAssertGreaterThan(try XCTUnwrap(firstRedMark(in: edited)), collapsedX + 15,
                             "Turning off IMDb should shorten the collapsed icon strip.")
        try captureControl(edited, name: "Ratings-collapsed-after-edit")
    }

    func testRatingDragChangesSharedPriorityWithoutMovingAnimeOnlySources() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let viewer = try XCTUnwrap(session.viewer)
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .ratingsAndSpoilers)
            .environment(\.accessibilityEnabled, true)
            .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 800, height: 900))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try click(window, at: await renderedPoint("Unavailable", in: host))
        _ = try await renderedPoint("Critics", in: host)
        let imdb = RatingProviderID(.imdb)
        let tomato = RatingProviderID(.rottenTomatoes)
        let audience = RatingProviderID(.rottenTomatoesAudience)
        let original: [RatingProviderID] = [.init(.anilist), .myAnimeList, tomato, audience, imdb]
        let before = viewer.detailPage.settings
        let grip = try XCTUnwrap(reorderGrip(imdb, in: host))
        XCTAssertTrue(grip.canBecomeKeyView)
        let children = try XCTUnwrap(grip.enclosingScrollView?.accessibilityChildren())
        XCTAssertTrue(children.contains { $0 as? NSView === grip })
        XCTAssertEqual(grip.accessibilityRole(), .handle)
        XCTAssertEqual(grip.accessibilityLabel(), "IMDb")
        let count = children.compactMap { $0 as? MacReorderGrip<RatingProviderID>.Grip }.count
        XCTAssertEqual(grip.accessibilityValue() as? String, "3 of \(count)")
        XCTAssertEqual(grip.accessibilityCustomActions()?.map(\.name), ["Move Up", "Move Down"])
        try await dragRow(imdb, to: tomato, in: host) { XCTAssertEqual(viewer.detailPage.settings, before) }
        let expected: [RatingProviderID] = [.init(.anilist), .myAnimeList, imdb, tomato, audience]
        XCTAssertEqual(viewer.hero.effectiveSettings.ratingPreferences.orderedProviders(original), expected)
        let restored = MacViewer(profileID: viewer.profileID, defaults: defaults).detailPage.settings
        XCTAssertEqual(restored.orderedProviders(original), expected)
        XCTAssertEqual(restored.isEnabled(imdb, for: .movies), before.isEnabled(imdb, for: .movies))
        let deadline = ContinuousClock.now + .seconds(2)
        while grip.accessibilityCustomActions()?.count != 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(grip.accessibilityCustomActions()?.map(\.name), ["Move Down"])
        XCTAssertEqual(grip.accessibilityValue() as? String, "1 of \(count)")
        XCTAssertTrue(try XCTUnwrap(grip.accessibilityCustomActions()?.first?.handler)())
        XCTAssertEqual(viewer.detailPage.settings.orderedProviders(original), [.init(.anilist), .myAnimeList, tomato, imdb, audience])
    }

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
            let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .ratingsAndSpoilers)
                .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "en_US"))
                .environment(\._accessibilityReduceMotion, reduced))
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 580),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.contentView = host
            window.orderFront(nil)
            defer { window.close() }
            func previewChroma() throws -> CGFloat {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let rect = CGRect(x: 440, y: host.isFlipped ? 138 : 438, width: 4, height: 4)
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
                host.cacheDisplay(in: rect, to: bitmap)
                let color = try XCTUnwrap(bitmap.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))
                return color.redComponent - color.blueComponent
            }
            XCTAssertLessThan(try previewChroma(), 0.05)
            func capture(_ name: String) throws {
                let bitmap = try renderedShelf(host)
                let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                              uniformTypeIdentifier: "public.png")
                attachment.name = name
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            await Task.yield()
            let editHome = try await renderedPoint("Edit Home", in: host, capture: "Personalization")
            try click(window, at: editHome)
            let deadline = ContinuousClock.now + .seconds(3)
            var blended = false
            while true {
                let chroma = try previewChroma()
                if chroma > 0.30 { break }
                if chroma > 0.08 { blended = true }
                guard ContinuousClock.now < deadline else {
                    try capture("Screens-Timeout")
                    return XCTFail("Home settings did not appear: \(chroma)")
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(blended, !reduced)
            try click(window, at: .init(x: 230, y: 557))
            XCTAssertLessThan(try previewChroma(), 0.05)
            if reduced { try capture("Ratings-Spoilers") }
            try click(window, at: .init(x: 259, y: 557))
            XCTAssertGreaterThan(try previewChroma(), 0.30)
            if reduced { try capture("Screens-Home") }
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
                var host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .playback)
                    .defaultAppStorage(defaults)
                    .environment(\.appearsActive, active)
                    .transaction { $0.disablesAnimations = true })
                host.sizingOptions = []
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 580),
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
                        try click(window, at: host.convert(.init(x: 712, y: host.isFlipped ? 112 : 468), to: nil))
                        XCTAssertTrue(viewer.playback.settings.autoPlayNextEpisode)
                    }
                    let name = "Autoplay\(enabled ? "On" : "Off")-\(active ? "active" : "inactive")-\(theme.rawValue)-760"
                    let offscreen = enabled && !window.occlusionState.contains(.visible)
                    if offscreen {
                        host = NSHostingView(rootView: host.rootView)
                        host.sizingOptions = []
                        window.contentView = host
                    }
                    let track = try await captureAutoplaySwitch(in: host, enabled: enabled, name: offscreen ? "\(name)-offscreen" : name)
                    if !enabled || accent.saturationComponent < 0.15 {
                        XCTAssertLessThan(track.saturationComponent, 0.18, name)
                    } else {
                        XCTAssertGreaterThan(track.saturationComponent, accent.saturationComponent * 0.4, name)
                        let difference = abs(track.hueComponent - accent.hueComponent)
                        XCTAssertLessThan(min(difference, 1 - difference), 0.08, name)
                    }
                }
                try click(window, at: host.convert(.init(x: 266, y: host.isFlipped ? 112 : 468), to: nil))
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
            var samples: [NSColor] = []
            for y in 90...145 {
                func pixel(_ x: CGFloat) throws -> NSColor {
                    try XCTUnwrap(bitmap.colorAt(x: Int(x * scale), y: Int(CGFloat(y) * scale))?.usingColorSpace(.sRGB))
                }
                let thumb = try pixel(enabled ? 722 : 702)
                let track = try pixel(enabled ? 702 : 722)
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
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let failure = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                    uniformTypeIdentifier: "public.png")
        failure.name = "Unsettled-\(name)"
        failure.lifetime = .keepAlways
        add(failure)
        XCTFail("Autoplay switch did not render \(name); visible=\(host.window?.occlusionState.contains(.visible) == true)")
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
        let size = CGSize(width: 760, height: 580)
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .playback)
            .environment(\.locale, Locale(identifier: "en_US"))
            .defaultAppStorage(defaults)
            .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = offscreenWindow(size: size)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        let controls = try await renderedPoint("Auto-hide controls", in: host)
        let row = Int(size.height - controls.y)
        func rendersDelayThumb() throws -> Bool {
            let bitmap = try renderedShelf(host)
            let scale = CGFloat(bitmap.pixelsWide) / size.width
            // At 3.75 seconds the thumb lies between labels and menu values in the row
            // below auto-hide mode.
            for y in stride(from: row + 24, through: row + 50, by: 3) {
                var run = 0
                for x in stride(from: 430, through: 530, by: 2) {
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
                    try captureControl(renderedShelf(host), name: "Delay-\(mode)")
                    return XCTFail("Incorrect auto-hide delay visibility for \(mode)")
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(PlaybackControlsDelay.seconds(after: .playPause, in: defaults), 3.75)
            XCTAssertEqual(PlaybackControlsDelay.seconds(after: .interaction, in: defaults), 4)
        }
    }
}

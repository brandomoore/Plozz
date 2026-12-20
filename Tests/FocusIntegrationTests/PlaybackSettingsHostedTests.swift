import CoreModels
import CoreUI
import FeatureProfiles
import Observation
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import FeaturePlayback
@testable import FeatureSettings

@MainActor
private final class PlayerSupportFocusController<Content: View>: UIHostingController<Content> {
    var target: (any UIFocusEnvironment)?
    override var preferredFocusEnvironments: [any UIFocusEnvironment] {
        target.map { [$0] } ?? super.preferredFocusEnvironments
    }
}

@MainActor
final class PlaybackSettingsHostedTests: XCTestCase {
    func testSentDiagnosticCodeIsReadableOnTVWithoutMobileActions() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let reference = DiagnosticReference()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView:
            SettingsPanel(title: "Send Diagnostics") {
                DiagnosticSubmissionStatus(result: .sent(reference))
            }
            .frame(width: SettingsFormMetrics.pageWidth)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.themePalette, .dark)
            .environment(\.locale, Locale(identifier: "en_US"))
            .preferredColorScheme(.dark)
        )
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let text = try visibleText(in: window, attachment: "tv-diagnostic-code")
        XCTAssertTrue(text.contains("Report code"), text)
        XCTAssertTrue(text.contains("Include this code in your bug report."), text)
        XCTAssertFalse(text.contains("GitHub"), text)
    }

    func testDefaultZoomUpdatesItsNativeControlsWithoutChangingOtherPlatforms() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let suite = "DefaultVideoZoomTV-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let playback = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults))
        let page = PlaybackDetailView(
            playback: playback,
            subtitleBehavior: SubtitleBehaviorModel(store: SubtitleBehaviorStore(defaults: defaults)),
            subtitleStyle: SubtitleStyleModel(store: SubtitleStyleStore(defaults: defaults)),
            subtitlePolicy: SubtitlePolicyModel(store: SubtitlePolicyStore(defaults: defaults)),
            audioPolicy: AudioPolicyModel(store: AudioPolicyStore(defaults: defaults))
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let player = try XCTUnwrap(page.playbackFormRows.first { $0.id == "player" })
        let navigation = SettingsPageNavigation<Int>()
        let host = PlayerSupportFocusController(rootView:
            SettingsPageStack(navigation: navigation, pageWidth: SettingsFormMetrics.pageWidth, onRootBack: {}) {
                SettingsFormLayout(title: Text("Playback"), rows: [player])
            } destination: { _ in EmptyView() }
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .frame(width: SettingsFormMetrics.pageWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        try await Task.sleep(for: .milliseconds(350))
        let initial = try visibleText(in: window, attachment: "Default-player-zoom")
        XCTAssertTrue(initial.contains("Default player zoom"), initial)
        XCTAssertEqual(playback.settings.videoZoom.television.mode, .fit)
        let zoomFrame = try XCTUnwrap(profileFocusFrames(in: window).first)
        let zoomValue = try visibleText(in: window, attachment: nil, crop: zoomFrame)
        XCTAssertTrue(zoomValue.localizedCaseInsensitiveContains("Normal"), zoomValue)
        XCTAssertTrue(initial.contains("Auto-hide controls"), initial)
        XCTAssertTrue(initial.contains("Player tabs"), initial)
        XCTAssertFalse(initial.contains("Chapters"), initial)
        XCTAssertEqual(nativeFocusItems(in: window).count, 3)
        playback.settings.videoZoom.television = .init(mode: .custom, customPercent: 117)
        try await Task.sleep(for: .milliseconds(350))
        let custom = try visibleText(in: window, attachment: nil)
        XCTAssertTrue(custom.contains("Custom"), custom)
        XCTAssertTrue(custom.contains("117%"), custom)
        let targets = nativeFocusItems(in: window).sorted {
            (nativeFocusFrame($0, in: window)?.minY ?? 0) < (nativeFocusFrame($1, in: window)?.minY ?? 0)
        }
        XCTAssertGreaterThan(targets.count, 1)
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        let target = try XCTUnwrap(targets.dropFirst().first)
        host.target = target
        system.requestFocusUpdate(to: host)
        system.updateFocusIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(system.focusedItem === target)
        XCTAssertEqual(playback.settings.videoZoom.phone, .onDemandDefault)
        XCTAssertEqual(playback.settings.videoZoom.tablet, .onDemandDefault)
        XCTAssertEqual(playback.settings.videoZoom.television.customPercent, 117, "Focus must not adjust zoom.")
    }

    func testVideoGroupShowsEachFadeWithItsMatchingGuidance() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let suite = "VideoFadesTV-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let page = PlaybackDetailView(
            playback: PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults)),
            subtitleBehavior: SubtitleBehaviorModel(store: SubtitleBehaviorStore(defaults: defaults)),
            subtitleStyle: SubtitleStyleModel(store: SubtitleStyleStore(defaults: defaults)),
            subtitlePolicy: SubtitlePolicyModel(store: SubtitlePolicyStore(defaults: defaults)),
            audioPolicy: AudioPolicyModel(store: AudioPolicyStore(defaults: defaults))
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView:
            SettingsFormLayout(title: Text("Playback"), rows: [page.videoGroup])
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .frame(width: SettingsFormMetrics.pageWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        try await Task.sleep(for: .milliseconds(350))
        let scroll = try XCTUnwrap(scrollView(in: window))
        let bottom = max(-scroll.adjustedContentInset.top,
                         scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        try await Task.sleep(for: .milliseconds(150))
        var text = (try visibleText(in: window, attachment: "Video-display-fades-TV"))[...]
        for part in ["Fade when switching between SDR, HDR, and Dolby Vision",
                     "If Match Dynamic Range is off, turn this off for faster transitions.",
                     "Fade when switching frame rates",
                     "If Match Frame Rate is off, turn this off for faster transitions."] {
            let match = try XCTUnwrap(text.range(of: part), "Missing or misplaced: \(part) in \(text)")
            text = text[match.upperBound...]
        }
    }

    func testUpscalingRowShowsAutomaticAndReflectsProfileChoiceWithNativeFocus() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let suite = "VideoUpscalingTV-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = PlaybackSettingsStore(defaults: defaults)
        let playback = PlaybackSettingsModel(store: store)
        let page = PlaybackDetailView(
            playback: playback,
            subtitleBehavior: SubtitleBehaviorModel(store: SubtitleBehaviorStore(defaults: defaults)),
            subtitleStyle: SubtitleStyleModel(store: SubtitleStyleStore(defaults: defaults)),
            subtitlePolicy: SubtitlePolicyModel(store: SubtitlePolicyStore(defaults: defaults)),
            audioPolicy: AudioPolicyModel(store: AudioPolicyStore(defaults: defaults))
        )
        let upscaling = try XCTUnwrap(page.pictureRows.first { $0.id == "video-upscaling" })
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView:
            SettingsFormLayout(title: Text("Playback"), rows: [upscaling])
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .frame(width: SettingsFormMetrics.pageWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        try await Task.sleep(for: .milliseconds(400))
        let initial = try visibleText(in: window, attachment: "Video-upscaling-default-TV")
        XCTAssertTrue(initial.contains("Video upscaling"), initial)
        XCTAssertTrue(initial.contains("Automatic"), initial)
        XCTAssertTrue(initial.contains("720p or below"), initial)
        XCTAssertEqual(profileFocusFrames(in: window).count, 1)
        XCTAssertNotNil(UIFocusSystem.focusSystem(for: window)?.focusedItem)
        playback.settings.videoUpscaling = .off
        try await Task.sleep(for: .milliseconds(250))
        let disabled = try visibleText(in: window, attachment: "Video-upscaling-off-TV")
        XCTAssertTrue(disabled.localizedCaseInsensitiveContains("Off"), disabled)
        XCTAssertFalse(disabled.contains("720p or below"), disabled)
        XCTAssertNotNil(UIFocusSystem.focusSystem(for: window)?.focusedItem)
        XCTAssertEqual(store.load().videoUpscaling, .off)
    }

    func testVersionSelectionIsOneLabeledMenuForEverySavedMode() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let suite = "VersionSelectionMenuTV-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let playback = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults))
        let page = PlaybackDetailView(
            playback: playback,
            subtitleBehavior: SubtitleBehaviorModel(store: SubtitleBehaviorStore(defaults: defaults)),
            subtitleStyle: SubtitleStyleModel(store: SubtitleStyleStore(defaults: defaults)),
            subtitlePolicy: SubtitlePolicyModel(store: SubtitlePolicyStore(defaults: defaults)),
            audioPolicy: AudioPolicyModel(store: AudioPolicyStore(defaults: defaults))
        )
        let row = try XCTUnwrap(page.versionSelectionRows.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView:
            SettingsFormLayout(title: Text("Playback"), rows: [row])
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .frame(width: SettingsFormMetrics.pageWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        let modes: [(PlaybackVersionSelectionMode?, String)] = [
            (nil, "Choose on first play"), (.askEveryTime, "Ask every time"),
            (.automatic, "Choose automatically"), (.serverOrder, "Use first from server")
        ]
        for (mode, value) in modes {
            playback.settings.versionSelectionMode = mode
            try await Task.sleep(for: .milliseconds(400))
            let text = try visibleText(in: window, attachment: "Version-selection-menu-\(mode?.rawValue ?? "unset")")
            XCTAssertEqual(text.components(separatedBy: "Version selection").count - 1, 1, text)
            XCTAssertTrue(text.contains(value), text)
            for (other, otherValue) in modes where other != mode {
                XCTAssertFalse(text.contains(otherValue), "Unselected choices belong inside the menu: \(text)")
            }
            XCTAssertEqual(profileFocusFrames(in: window).count, 2, "Only the menu and existing help button are focusable.")
            XCTAssertEqual(playback.settings.versionSelectionMode, mode, "Rendering must not select a mode.")
        }
    }

    func testExternalPlayerFocusPreviewsOnlyLimitationsWithoutChangingSelection() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let suite = "ExternalPlayerSupportTV-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let model = ExternalPlayerSettingsModel(defaults: defaults)
        model.settings.player = .nativePlayer
        let row = try XCTUnwrap(ExternalPlayerSettingsRows.external(
            model: model, installedPlayers: Set(ExternalPlayer.supported)
        ).first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let host = PlayerSupportFocusController(rootView:
            SettingsFormLayout(title: Text("External player"), rows: [row])
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .frame(width: SettingsFormMetrics.pageWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        try await Task.sleep(for: .milliseconds(400))
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        let targets = try nativeFocusItems(in: window).map { item in
            (item: item, frame: try XCTUnwrap(nativeFocusFrame(item, in: window)))
        }.sorted { $0.frame.minY < $1.frame.minY }.map(\.item)
        XCTAssertEqual(targets.count, ExternalPlayer.supported.count)
        guard targets.count == ExternalPlayer.supported.count else { return }
        func focus(_ player: ExternalPlayer) async throws {
            let index = try XCTUnwrap(ExternalPlayer.supported.firstIndex(of: player))
            let target = targets[index]
            host.target = target
            system.requestFocusUpdate(to: host)
            system.updateFocusIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
            host.target = nil
            XCTAssertTrue(system.focusedItem === target)
            XCTAssertEqual(model.settings.player, .nativePlayer, "Focus must not change the default.")
        }
        try await focus(.nativePlayer)
        let native = try visibleText(in: window, attachment: "External-player-Native-support")
        for phrase in ["Native Player limitations", "Live TV", "non-WebDAV",
                       "WebDAV passwords", "extra login headers", "pinned certificates"] {
            XCTAssertTrue(native.contains(phrase), native)
        }
        XCTAssertFalse(native.contains("library videos"), native)
        XCTAssertFalse(native.contains("server-converted"), native)
        XCTAssertFalse(native.contains("Native Player support"), native)
        try await focus(.infuse)
        let infuse = try visibleText(in: window, attachment: "External-player-Infuse-support")
        XCTAssertTrue(infuse.contains("WebDAV passwords"), infuse)
        XCTAssertTrue(infuse.contains("Infuse limitations"), infuse)
        XCTAssertFalse(infuse.contains("Native Player limitations"), infuse)
        try await focus(.vlc)
        let vlc = try visibleText(in: window, attachment: "External-player-VLC-support")
        XCTAssertTrue(vlc.contains("SMB, NFS, SFTP, FTPS"), vlc)
        XCTAssertTrue(vlc.contains("VLC limitations"), vlc)
        XCTAssertTrue(vlc.contains("Watch progress isn't returned"), vlc)
        XCTAssertFalse(vlc.contains("library videos"), vlc)
        try await focus(.builtIn)
        let builtIn = try visibleText(in: window, attachment: "External-player-built-in")
        XCTAssertFalse(builtIn.contains("server-converted"), builtIn)
        XCTAssertFalse(builtIn.contains("limitations"), builtIn)
        XCTAssertFalse(builtIn.contains("WebDAV"), builtIn)
    }

    func testCinemaPreviewsFocusOnlyApplicableControlsForTheSelectedSource() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let suite = "CinemaPreviewsTV-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        let plex = Account(
            server: MediaServer(
                id: "plex", name: "Server", baseURL: URL(string: "https://example.invalid")!, provider: .plex
            ),
            userID: "viewer", userName: "Viewer", deviceID: "test"
        )
        let playback = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults))
        let share = Account(
            server: MediaServer(id: "nas", name: "NAS", baseURL: URL(string: "smb://example.invalid")!, provider: .mediaShare),
            userID: "viewer", userName: "Viewer", deviceID: "test"
        )
        var libraries = ["Movies", "Classics"].map {
            AggregatedLibrary(
                accountID: plex.id, accountName: "Viewer", serverName: "Server", providerKind: .plex,
                library: MediaLibrary(id: $0, title: $0, kind: .movie)
            )
        }
        libraries.append(AggregatedLibrary(
            accountID: share.id, accountName: "Viewer", serverName: "NAS", providerKind: .mediaShare,
            library: MediaLibrary(id: "root", title: "Upcoming", kind: .folder)
        ))
        let support = try XCTUnwrap(CinemaPreviewSettingsSupport(
            isKids: false, accounts: [plex, share], libraries: .loaded(libraries), disabledLibraryKeys: []
        ))
        let background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore(
            HeroBackgroundSettings(detailMode: .off, trailerSources: .off)
        ))
        let navigation = SettingsPageNavigation<SettingsRoute>()
        let music = ThemeMusicSettingsModel(store: ThemeMusicSettingsStore(defaults: defaults))
        window.rootViewController = UIHostingController(rootView:
            SettingsPageStack(navigation: navigation, pageWidth: SettingsFormMetrics.pageWidth, onRootBack: nil) {
                TrailersAndMusicSettingsView(background: background, themeMusic: music)
            } destination: { _ in
                CinemaPreviewSettingsPage(model: playback)
            }
            .environment(playback)
            .environment(\.cinemaPreviewSupport, support)
            .environment(\.themePalette, .dark)
        )
        window.makeKeyAndVisible()
        func checkFocusTargets(_ expected: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            repeat {
                window.layoutIfNeeded()
                if nativeFocusItems(in: window).count == expected { return }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            XCTAssertEqual(nativeFocusItems(in: window).count, expected)
        }
        try await checkFocusTargets(4) // Back, playback disclosure, trailer sources and detail background.
        let focused = try XCTUnwrap(UIFocusSystem.focusSystem(for: window)?.focusedItem)
        let frame = try XCTUnwrap(nativeFocusFrame(focused, in: window))
        XCTAssertEqual(frame.midY, try XCTUnwrap(profileFocusFrames(in: window).dropFirst().first).midY, accuracy: 1)
        navigation.push(.trailersAndMusic)
        try await checkFocusTargets(8)
        playback.settings.cinemaPreviews.trailerFolder = .init(libraryKey: try XCTUnwrap(libraries.last?.key))
        _ = try visibleText(in: window, attachment: "Automatic-trailers-TV")
        playback.settings.cinemaPreviews = .init(source: .server)
        try await checkFocusTargets(3)
        playback.settings.cinemaPreviews.source = .plozz
        try await checkFocusTargets(8)
        playback.settings.cinemaPreviews.source = .discover
        try await checkFocusTargets(5)
        _ = try visibleText(in: window, attachment: "Discover-trailers-TV")
        playback.settings.cinemaPreviews.source = .mixed
        try await checkFocusTargets(8)
    }

    func testPlayerTabsShareOneSettingsGroupWithoutAnInfoToggle() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let suite = "PlayerTabsTV-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let playback = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults))
        let page = PlaybackDetailView(
            playback: playback,
            subtitleBehavior: SubtitleBehaviorModel(store: SubtitleBehaviorStore(defaults: defaults)),
            subtitleStyle: SubtitleStyleModel(store: SubtitleStyleStore(defaults: defaults)),
            subtitlePolicy: SubtitlePolicyModel(store: SubtitlePolicyStore(defaults: defaults)),
            audioPolicy: AudioPolicyModel(store: AudioPolicyStore(defaults: defaults))
        )
        XCTAssertEqual(page.playbackFormRows.map(\.id), [
            "autoplay-up-next", "skip-intros-mode", "resuming-playback", "seeking", "player",
            "audio", "video", "versions", "disc-playback", "playback-advanced"
        ])
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView:
            PlayerTabSettingsView(model: playback)
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .frame(width: SettingsFormMetrics.pageWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        try await Task.sleep(for: .milliseconds(400))
        let text = try visibleText(in: window, attachment: "Player-tabs-settings-TV")
        for label in ["Player tabs", "Chapters", "Cast", "Episodes", "Playlist", "Continue Watching"] {
            XCTAssertTrue(text.contains(label), text)
        }
        XCTAssertFalse(text.contains("Info"), text)
        XCTAssertEqual(profileFocusFrames(in: window).count, 6, "Five switches and Back")
        XCTAssertNotNil(UIFocusSystem.focusSystem(for: window)?.focusedItem)
    }

    func testProfileSettingsKeepAutomaticSignInSeparateFromProfiles() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let model = ProfileSettingsControlModel()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView:
            ProfileSettingsControlFixture(model: model)
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .frame(width: SettingsFormMetrics.pageWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await Task.sleep(for: .milliseconds(350))
        let automatic = try visibleText(in: window, attachment: "profile-settings-sign-in-off")
        for label in ["Automatically Sign In", "Alex", "Family", "Add Profile"] {
            XCTAssertTrue(automatic.contains(label), automatic)
        }
        for removed in ["Show Profiles on Return", "Each profile keeps", "Sign in to the last-used", "Open players are unaffected"] {
            XCTAssertFalse(automatic.contains(removed), automatic)
        }
        XCTAssertNotNil(UIFocusSystem.focusSystem(for: window)?.focusedItem)
        let frames = profileFocusFrames(in: window)
        XCTAssertEqual(frames.count, 4, "Only automatic sign-in, two profiles, and Add Profile remain focusable.")
        let signIn = try XCTUnwrap(frames.first)
        let firstProfile = try XCTUnwrap(frames.dropFirst().first)
        let addProfile = try XCTUnwrap(frames.last)
        let expectedHeight = SettingsRowMetrics.minHeight(.primary)
            + 2 * SettingsRowMetrics.verticalPadding(.primary)
        for frame in [signIn, addProfile] {
            XCTAssertEqual(frame.height, expectedHeight, accuracy: 1)
            XCTAssertEqual(frame.minX, signIn.minX, accuracy: 1)
            XCTAssertEqual(frame.width, signIn.width, accuracy: 1)
        }
        XCTAssertEqual(
            firstProfile.minY - signIn.maxY,
            2 * SettingsFormMetrics.groupInset + SettingsFormMetrics.sectionSpacing,
            accuracy: 1,
            "Automatic sign-in stays in its own standard section above the profile list."
        )
        model.automaticallySignIn = true
        try await Task.sleep(for: .milliseconds(200))
        let enabled = try visibleText(in: window, attachment: "profile-settings-sign-in-on")
        XCTAssertTrue(enabled.contains("On"), enabled)
        XCTAssertFalse(enabled.contains("Show Profiles on Return"), enabled)
        XCTAssertEqual(profileFocusFrames(in: window).count, 4)
        model.automaticallySignIn = false
        try await Task.sleep(for: .milliseconds(200))
        let disabled = try visibleText(in: window, attachment: "profile-settings-sign-in-off-again")
        XCTAssertTrue(disabled.contains("Off"), disabled)
        XCTAssertFalse(disabled.contains("Show Profiles on Return"), disabled)
        XCTAssertEqual(profileFocusFrames(in: window).count, 4)
        model.signInError = "Could not save automatic sign-in."
        try await Task.sleep(for: .milliseconds(200))
        let error = try visibleText(in: window, attachment: "profile-settings-sign-in-error")
        XCTAssertTrue(error.contains("Could not save automatic sign-in"), error)
    }

    func testDiagnosticsDistinguishStreamCopyFromHDMIPassthrough() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        var diagnostics = PlaybackDiagnostics(
            audioCodec: "Dolby Atmos", audioChannels: 6, audioSampleRate: 48_000, audioBitrate: 768_000,
            audioPipelineDescription: "Stream-copy (EAC3+JOC Atmos)",
            audioOutput: .init(connections: [.format("HDMI")]), mode: .plozzigen
        )
        diagnostics.audioDelivery = .streamCopy
        diagnostics.hdmiPassthroughActive = false
        diagnostics.audioSourceQuality = PlaybackDiagnostics.sourceQuality(for: .init(codec: "eac3", profile: "Atmos"))
        window.rootViewController = UIHostingController(rootView:
            PlaybackDiagnosticsOverlay(diagnostics: diagnostics)
                .televisionPanel(width: 1_200)
                .scaleEffect(1.5)
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
        )
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let text = try visibleText(in: window, attachment: "HDMI-stream-copy")
        for label in ["Passthrough", "Inactive", "Source quality", "Lossy", "HDMI", "Processing"] {
            XCTAssertTrue(text.contains(label), text)
        }
        XCTAssertFalse(text.contains("Audio delivery"), text)
    }

    func testAudioOutputSettingsShareOneGroup() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let suite = "audio-output-settings-hosted-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let playback = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults))
        let page = PlaybackDetailView(
            playback: playback,
            subtitleBehavior: SubtitleBehaviorModel(store: SubtitleBehaviorStore(defaults: defaults)),
            subtitleStyle: SubtitleStyleModel(store: SubtitleStyleStore(defaults: defaults)),
            subtitlePolicy: SubtitlePolicyModel(store: SubtitlePolicyStore(defaults: defaults)),
            audioPolicy: AudioPolicyModel(store: AudioPolicyStore(defaults: defaults))
        )
        XCTAssertEqual(page.audioRows.map(\.id), ["audio-defaults", "lossless-surround"])
        XCTAssertTrue(page.videoGroup.hasGroupedContent)
        XCTAssertEqual(page.pictureRows.map(\.id), ["video-upscaling"]
            + (AppReleaseChannel.current.isBeta ? ["dolby-vision-fel"] : []))
        XCTAssertEqual(page.bufferRows.map(\.id), ["read-ahead", "live-buffer", "local-live-rewind"])
        let outputRow = try XCTUnwrap(page.audioRows.first { $0.id == "lossless-surround" })
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView:
            SettingsFormLayout(title: Text("Playback"), rows: [outputRow])
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .frame(width: SettingsFormMetrics.pageWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        try await Task.sleep(for: .milliseconds(400))
        let text = try visibleText(in: window, attachment: "Playback-audio-output-group")
        for label in ["Prefer lossless audio", "regular HDMI ARC", "Only applies when audio needs conversion",
                      "HDMI audio passthrough", "Experimental", "HDMI only", "Apple TV Settings", "Video and Audio",
                      "turn off Enhance Dialogue and Reduce Loud Sounds", "Audio Format",
                      "turn off Continuous Audio Connection", "turn on Dolby Atmos"] {
            XCTAssertTrue(text.contains(label), text)
        }
        for label in ["Spatial audio", "height channel support", "TrueHD Atmos",
                      "DTS:X", "Rendering layout", "DTS core", "DTS-HD"] {
            XCTAssertFalse(text.contains(label), text)
        }
    }

    func testSkipMarkerPagesShowEveryKindAndIndependentContentTiming() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let suite = "SkipSettingsTV-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let playback = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView:
            SkipMarkerSettingsView(model: playback)
            .frame(width: SettingsFormMetrics.pageWidth)
            .toggleStyle(SettingsSwitchToggleStyle())
            .environment(\.themePalette, .dark)
            .environment(\.locale, Locale(identifier: "en_US"))
            .background(.black)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        try await Task.sleep(for: .milliseconds(400))
        let manual = try visibleText(in: window, attachment: "skip-settings-TV-manual")
        XCTAssertTrue(manual.contains("Default behavior"), manual)
        XCTAssertTrue(manual.contains("Show skip button"), manual)
        XCTAssertFalse(manual.contains("Skip after"), manual)
        for label in ["Intros, credits & more", "Movies", "TV Shows", "Anime"] {
            XCTAssertTrue(manual.contains(label), manual)
        }
        XCTAssertFalse(manual.contains("Set each marker separately"), manual)
        let page = try await allPageText(in: window, attachment: "skip-marker-page-TV")
        for label in ["Intros", "Credits", "Recaps", "Previews", "Commercials",
                      "Use community markers", "From IntroDB", "Shares"] {
            XCTAssertTrue(page.contains(label), page)
        }
        for kind in MediaSegment.Kind.skippable {
            playback.settings.setConfiguredSkipMode(.autoDelay, for: kind, category: .movie)
            playback.settings.setSkipAutomaticDelay(30, for: kind, category: .movie)
            playback.settings.setConfiguredSkipMode(.off, for: kind, category: .anime)
            window.rootViewController = UIHostingController(rootView:
                SkipMarkerContentSettingsView(model: playback, kind: kind)
                    .frame(width: SettingsFormMetrics.pageWidth)
                    .environment(\.themePalette, .dark)
                    .environment(\.locale, Locale(identifier: "en_US"))
                    .background(.black)
            )
            try await Task.sleep(for: .milliseconds(200))
            let automatic = try visibleText(in: window, attachment: "skip-\(kind.rawValue)-TV-content")
            for label in ["Movies", "TV Shows", "Anime", "Show skip button (default)",
                          "Skip after", "30 seconds", "Off"] {
                XCTAssertTrue(automatic.localizedCaseInsensitiveContains(label), automatic)
            }
            let movie = SkipMarkerRuleControls(model: playback, scope: .content(kind, .movie))
            movie.behavior.wrappedValue = .instant
            try await Task.sleep(for: .milliseconds(100))
            let immediate = try visibleText(in: window, attachment: "skip-\(kind.rawValue)-TV-immediate")
            XCTAssertTrue(immediate.contains("Skip instantly"), immediate)
            XCTAssertFalse(immediate.contains("Skip after"), immediate)
            XCTAssertEqual(playback.settings.configuredSkipMode(for: kind, category: .tvShow), .on)
            XCTAssertEqual(playback.settings.configuredSkipDelay(for: kind, category: .tvShow), 5)
            XCTAssertEqual(playback.settings.configuredSkipMode(for: kind, category: .anime), .off)
        }
    }

    func testSharedSkipDefaultAndAnimeExceptionUseTheSamePickerBindings() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let suite = "SkipDefaultTV-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = PlaybackSettingsStore(defaults: defaults, namespace: "viewer")
        let playback = PlaybackSettingsModel(store: store)
        let shared = SkipMarkerRuleControls(model: playback, scope: .defaultBehavior)
        let anime = SkipMarkerRuleControls(model: playback, scope: .content(.intro, .anime))
        XCTAssertEqual(shared.behaviors, [.manual, .instant, .delayed])
        XCTAssertEqual(anime.behaviors, [.useDefault, .manual, .instant, .delayed, .off])
        shared.behavior.wrappedValue = .off
        XCTAssertEqual(shared.behaviors, [.manual, .instant, .delayed, .off])
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView:
            SkipMarkerSettingsView(model: playback)
                .frame(width: SettingsFormMetrics.pageWidth)
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .background(.black)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        shared.behavior.wrappedValue = .instant
        try await Task.sleep(for: .milliseconds(300))
        let instant = try visibleText(in: window, attachment: "skip-default-TV-instant")
        XCTAssertTrue(instant.contains("Default behavior"), instant)
        XCTAssertTrue(instant.contains("Skip instantly"), instant)
        XCTAssertFalse(instant.contains("Skip after"), instant)
        for category in [ContentCategory.movie, .tvShow, .anime] {
            for kind in MediaSegment.Kind.skippable {
                XCTAssertEqual(store.load().skipMarkerModes(for: category).mode(for: kind), .autoInstant)
            }
        }
        anime.behavior.wrappedValue = .manual
        window.rootViewController = UIHostingController(rootView:
            SkipMarkerContentSettingsView(model: playback, kind: .intro)
                .frame(width: SettingsFormMetrics.pageWidth)
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .background(.black)
        )
        try await Task.sleep(for: .milliseconds(300))
        let exception = try visibleText(in: window, attachment: "skip-default-TV-anime-exception")
        for label in ["Movies", "TV Shows", "Anime", "Skip instantly (default)", "Show skip button"] {
            XCTAssertTrue(exception.contains(label), exception)
        }
        XCTAssertFalse(exception.contains("Default:"), exception)
        XCTAssertFalse(exception.contains("Use default"), exception)
        shared.behavior.wrappedValue = .delayed
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(store.load().skipMarkerModes(for: .movie).delay(for: .intro), 5)
        XCTAssertEqual(anime.behavior.wrappedValue, .manual)
        anime.behavior.wrappedValue = .useDefault
        try await Task.sleep(for: .milliseconds(200))
        let inherited = try visibleText(in: window, attachment: "skip-default-TV-inherited")
        XCTAssertTrue(inherited.contains("Skip after 5 seconds (default)"), inherited)
        XCTAssertFalse(inherited.contains("Show skip button"), inherited)
        XCTAssertTrue(store.load().skipMarkerRules.isEmpty)
        shared.behavior.wrappedValue = .instant
        XCTAssertEqual(anime.behavior.wrappedValue, .useDefault)
        XCTAssertEqual(store.load().skipMarkerModes(for: .anime).mode(for: .intro), .autoInstant)
        XCTAssertEqual(PlaybackSettingsStore(defaults: defaults).load(), .default)
    }

    func testAdvancedPlaybackOmitsRetiredConversionControls() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let suite = "FELSettingsHosted-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView:
            PlaybackAdvancedSettingsView(model: ExternalPlayerSettingsModel(defaults: defaults))
            .environment(\.settingsInWorkspace, true)
            .environment(\.themePalette, .dark)
            .environment(\.locale, Locale(identifier: "en_US"))
            .frame(width: SettingsFormMetrics.pageWidth)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        try await Task.sleep(for: .milliseconds(400))
        let text = try visibleText(in: window, attachment: "Advanced playback settings")
        XCTAssertTrue(text.contains("External player"), text)
        let page = try await allPageText(in: window, attachment: "Advanced-without-conversion")
        for label in [
            "FEL", "experimental", "May impact performance.", "Disables spatial audio.",
            "Rendering layout", "9.1.6", "DTS:X", "height channel support"
        ] {
            XCTAssertFalse(page.contains(label), page)
        }
        XCTAssertFalse(text.contains("Dolby Atmos"), text)
    }

    func testLibrarySourcesShowConfiguredNamesAndUpdateWithProfileSelection() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let fixtures: [(String, String, ProviderKind)] = [
            ("plex", "Family Plex", .plex), ("jellyfin", "Cinema Server", .jellyfin),
            ("share", "Archive NAS", .mediaShare), ("silo", "Weekend Silo", .silo),
            ("emby", "Family Emby", .emby)
        ]
        let accounts = fixtures.map { id, name, provider in
            Account(
                id: id, server: MediaServer(
                    id: id, name: name,
                    baseURL: URL(string: "\(provider == .mediaShare ? "smb" : "https")://\(id).example/Media")!,
                    provider: provider
                ), userID: "viewer", userName: "Viewer", deviceID: "test"
            )
        }
        let selection = LibrarySourceSelection(includedIDs: Set(accounts.map(\.id)))
        var rootRenders = 0
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView:
            LibrarySummaryHost(accounts: accounts, selection: selection) {
                rootRenders += 1
            }
            .environment(SettingsNavigationModel())
            .environment(\.themePalette, .dark)
            .environment(\.locale, Locale(identifier: "en_US"))
            .frame(width: SettingsFormMetrics.pageWidth)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await Task.sleep(for: .milliseconds(400))
        let initialRenders = rootRenders
        XCTAssertGreaterThan(initialRenders, 0)
        for included: Set<String> in [Set(accounts.map(\.id)), ["silo", "emby"], []] {
            selection.includedIDs = included
            try await Task.sleep(for: .milliseconds(200))
            let text = try visibleText(in: window, attachment: "settings-library-sources-\(included.count)")
            XCTAssertTrue(text.contains("Libraries"), text)
            let visibleNames = Array(fixtures.filter { included.contains($0.0) }.prefix(3)).map(\.1)
            for (_, name, _) in fixtures {
                XCTAssertEqual(text.contains(name), visibleNames.contains(name), text)
            }
            XCTAssertEqual(text.replacingOccurrences(of: " ", with: "").contains("+2more"),
                           included.count == 5, text)
            XCTAssertEqual(text.contains("Choose what to watch"), included.isEmpty, text)
            XCTAssertEqual(rootRenders, initialRenders, "Source selection must update only the Libraries row.")
        }
    }

    func testPlaybackShowsOnlySkipToggleAndConditionalSettingsLink() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let suite = "playback-settings-hosted-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let playback = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView:
            PlaybackDetailView(
                playback: playback,
                subtitleBehavior: SubtitleBehaviorModel(store: SubtitleBehaviorStore(defaults: defaults)),
                subtitleStyle: SubtitleStyleModel(store: SubtitleStyleStore(defaults: defaults)),
                subtitlePolicy: SubtitlePolicyModel(store: SubtitlePolicyStore(defaults: defaults)),
                audioPolicy: AudioPolicyModel(store: AudioPolicyStore(defaults: defaults))
            )
            .environment(\.settingsInWorkspace, true)
            .environment(\.themePalette, .dark)
            .environment(\.locale, Locale(identifier: "en_US"))
            .frame(width: SettingsFormMetrics.pageWidth)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        try await Task.sleep(for: .milliseconds(400))
        window.layoutIfNeeded()
        let scroll = try XCTUnwrap(scrollView(in: window))
        for enabled in [false, true] {
            playback.settings.setSkipMarkersEnabled(enabled)
            try await Task.sleep(for: .milliseconds(400))
            let top = -scroll.adjustedContentInset.top
            let bottom = max(top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            var visible = ""
            var visibleLabels = Set<String>()
            var skipLabelX: CGFloat?
            var customizeLabelX: CGFloat?
            for offset in stride(from: top, through: bottom + 540, by: 540) {
                scroll.setContentOffset(CGPoint(x: 0, y: min(offset, bottom)), animated: false)
                try await Task.sleep(for: .milliseconds(100))
                window.layoutIfNeeded()
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
                }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["en-US"]
                try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
                let observations = request.results ?? []
                for observation in observations {
                    guard let label = observation.topCandidates(1).first?.string else { continue }
                    visibleLabels.insert(label)
                    let x = observation.boundingBox.minX * window.bounds.width
                    if label.hasPrefix("Skip intros, credits") { skipLabelX = x }
                    if label == "Customize" { customizeLabelX = x }
                }
                let page = observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                visible += " " + page
                if page.contains("Skip intros, credits")
                    || page.contains("Version selection") || page.contains("Video buffer")
                    || page.contains("Live TV buffer") || page.contains("Autoplay")
                    || page.contains("Preferred audio language") {
                    let attachment = XCTAttachment(image: image)
                    attachment.name = "Playback-skip-enabled-\(enabled)-\(Int(offset))"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
                if offset >= bottom { break }
            }
            for label in [
                "Version selection", "Choose on first play",
                "Remember series version choices",
                "Remember audio per series",
                "Autoplay next episode", "Autoplay next playlist item",
                "Show Up Next card", "Show at least", "Show and hide controls by tapping the remote",
                "Skip intros, credits & more",
                "Video buffer", "Live TV buffer", "Automatic", "temporary storage",
                "adds live delay"
            ] {
                XCTAssertTrue(visible.contains(label), "Missing inline control \(label): \(visible)")
            }
            for option in ["Ask every time", "Choose automatically", "Use first from server",
                           "1 minute", "5 minutes", "10 minutes", "Maximum available", "45 seconds"] {
                XCTAssertFalse(visible.contains(option), "Choices must stay inside their menus: \(visible)")
            }
            XCTAssertFalse(visible.contains("Turn off if playback stutters"), visible)
            XCTAssertFalse(visible.contains("Applies to new playback sessions"), visible)
            XCTAssertFalse(visible.contains("How Plozz picks the audio language"), visible)
            XCTAssertFalse(visible.contains("The next episode starts when one finishes"), visible)
            XCTAssertFalse(visible.contains("The player closes when an episode finishes"), visible)
            XCTAssertFalse(visible.contains("Show a Skip button, or skip automatically"), visible)
            XCTAssertFalse(visible.contains("When your server has no intro or credits marker"), visible)
            for label in ["height channel support", "TrueHD Atmos", "DTS:X", "Rendering layout"] {
                XCTAssertFalse(visible.contains(label), visible)
            }
            XCTAssertEqual(visible.contains("Customize"), enabled, visible)
            XCTAssertFalse(visible.contains("Remember per series"), visible)
            XCTAssertFalse(visible.contains("Reuse the version type"), visible)
            if enabled {
                XCTAssertEqual(try XCTUnwrap(customizeLabelX), try XCTUnwrap(skipLabelX), accuracy: 5,
                               "The disclosure label should align with its parent toggle.")
            }
            XCTAssertFalse(visible.contains("Skip markers"), visible)
            for label in ["Set each marker separately", "Use community markers", "Show skip button",
                          "Skip after", "Intros", "Credits", "Recaps", "Previews", "Commercials"] {
                XCTAssertFalse(visibleLabels.contains(label), "Customization belongs on the child page: \(label)")
            }
        }
        playback.settings.autoPlayNextEpisode = false
        for showCard in [false, true] {
            playback.settings.showUpNextCard = showCard
            let text = try await allPageText(in: window, attachment: "Playback-Up-Next-card-\(showCard)-autoplay-off")
            XCTAssertTrue(text.contains("Autoplay next episode"), text)
            XCTAssertTrue(text.contains("Show Up Next card"), text)
            XCTAssertEqual(text.contains("Show at least"), showCard, text)
            XCTAssertFalse(playback.settings.autoPlayNextEpisode, "Showing the card must not enable autoplay.")
        }
    }

    private func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    private func allPageText(in window: UIWindow, attachment name: String) async throws -> String {
        let scroll = try XCTUnwrap(scrollView(in: window))
        let top = -scroll.adjustedContentInset.top
        let bottom = max(top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        var text = ""
        for offset in stride(from: top, through: bottom + 540, by: 540) {
            scroll.setContentOffset(CGPoint(x: 0, y: min(offset, bottom)), animated: false)
            try await Task.sleep(for: .milliseconds(100))
            text += " " + (try visibleText(in: window, attachment: "\(name)-\(Int(offset))"))
            if offset >= bottom { break }
        }
        return text
    }

    private func nativeFocusItems(in window: UIWindow) -> [any UIFocusItem] {
        var containers: [any UIFocusItemContainer] = [window]
        var visited = Set<ObjectIdentifier>()
        var items: [ObjectIdentifier: any UIFocusItem] = [:]
        while let container = containers.popLast() {
            guard visited.insert(ObjectIdentifier(container)).inserted else { continue }
            for item in container.focusItems(in: container.coordinateSpace.convert(window.bounds, from: window)) {
                if let child = item.focusItemContainer { containers.append(child) }
                if let view = item as? UIView { containers.append(view) }
                if item.canBecomeFocused, !(item is UIScrollView) { items[ObjectIdentifier(item)] = item }
            }
        }
        return Array(items.values)
    }

    private func profileFocusFrames(in window: UIWindow) -> [CGRect] {
        nativeFocusItems(in: window).compactMap { item in
            nativeFocusFrame(item, in: window)
        }.sorted { $0.minY < $1.minY }
    }

    private func nativeFocusFrame(_ item: any UIFocusItem, in window: UIWindow) -> CGRect? {
        var environment: (any UIFocusEnvironment)? = item
        while let current = environment {
            if let container = current.focusItemContainer {
                return container.coordinateSpace.convert(item.frame, to: window)
            }
            environment = current.parentFocusEnvironment
        }
        XCTFail("The control must have a native focus coordinate space.")
        return nil
    }

    private func visibleText(in window: UIWindow, attachment name: String?, crop: CGRect? = nil) throws -> String {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        if let name {
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let request = VNRecognizeTextRequest()
        // Character recognition avoids prose-model corrections to numeric layouts.
        request.recognitionLevel = crop == nil ? .accurate : .fast
        request.usesLanguageCorrection = crop == nil
        request.recognitionLanguages = ["en-US"]
        var recognizedImage = try XCTUnwrap(image.cgImage)
        if let crop {
            let scale = CGFloat(recognizedImage.width) / window.bounds.width
            recognizedImage = try XCTUnwrap(recognizedImage.cropping(to: CGRect(
                x: crop.minX * scale, y: crop.minY * scale,
                width: crop.width * scale, height: crop.height * scale
            ).integral))
        }
        try VNImageRequestHandler(cgImage: recognizedImage).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }
}

@MainActor @Observable
final class ProfileSettingsControlModel {
    var automaticallySignIn = false
    var signInError: LocalizedStringResource?
}

private struct ProfileSettingsControlFixture: View {
    var model: ProfileSettingsControlModel

    var body: some View {
        NavigationStack {
            ProfileSettingsContent(
                profiles: [
                    Profile(id: "alex", name: "Alex"),
                    Profile(id: "family", name: "Family", avatarSymbol: "person.2.fill", colorIndex: 1)
                ],
                activeProfileID: "alex",
                automaticSignIn: AutomaticSignInSettings(
                    isEnabled: Binding(
                        get: { model.automaticallySignIn },
                        set: { model.automaticallySignIn = $0 }
                    ),
                    error: model.signInError
                ),
                onAddProfile: {}
            )
            .navigationDestination(for: SettingsRoute.self) { _ in
                Text("Profile settings")
            }
        }
    }
}

private struct LibrarySummaryHost: View {
    let accounts: [Account]
    let selection: LibrarySourceSelection
    let onRender: () -> Void

    var body: some View {
        let _ = onRender()
        SettingsLibrariesRow(
            accounts: accounts,
            isAccountIncluded: { selection.includedIDs.contains($0) }
        )
    }
}

@MainActor @Observable
private final class LibrarySourceSelection {
    var includedIDs: Set<String>

    init(includedIDs: Set<String>) {
        self.includedIDs = includedIDs
    }
}

#if os(iOS)
@testable import AppShelliOS
import class AVKit.AVRoutePickerView
import CoreModels
import CoreUI
import EnginePlozzigen
@testable import FeaturePlayback
import Observation
import SwiftUI
import UIKit
import XCTest

@MainActor
final class PlayerTransportPositionTests: XCTestCase {
    func testOnlyTheSameWiredRouteBridgesAnInactiveDisplayScene() {
        var route = WiredDisplayContinuation()
        XCTAssertFalse(route.update(hasWindow: false, deviceSceneIsActive: false, output: "dock"))
        XCTAssertTrue(route.update(hasWindow: true, deviceSceneIsActive: true, output: "dock"))
        XCTAssertTrue(route.update(hasWindow: false, deviceSceneIsActive: false, output: "dock"))
        XCTAssertTrue(route.update(hasWindow: true, deviceSceneIsActive: false, output: "dock"))
        XCTAssertFalse(route.update(hasWindow: false, deviceSceneIsActive: false, output: nil))
        XCTAssertFalse(route.update(hasWindow: false, deviceSceneIsActive: false, output: "dock"))
        XCTAssertTrue(route.update(hasWindow: true, deviceSceneIsActive: true, output: "dock"))
        XCTAssertFalse(route.update(hasWindow: false, deviceSceneIsActive: false, output: "other"))
        XCTAssertTrue(route.update(hasWindow: true, deviceSceneIsActive: true, output: "dock"))
        XCTAssertFalse(route.update(hasWindow: false, deviceSceneIsActive: true, output: "dock"))
    }

    func testDisplayAccessoryOnlyRoutesToItsRegisteringPlayer() {
        let display = ExternalVideoDisplay()
        let first = UUID(), second = UUID()
        let monitor = UIWindow(frame: .zero)
        display.setEligible(true, player: first)
        display.setEligible(true, player: second)
        display.connect(monitor, owner: first)
        XCTAssertIdentical(display.destination(for: first), monitor)
        XCTAssertNil(display.destination(for: second))
        display.disconnect(monitor)
        XCTAssertNil(display.destination(for: first))
        XCTAssertFalse(display.canAwaitReconnection(for: first))
        XCTAssertTrue(display.canAwaitReconnection(for: second))
    }

    func testExternalDisplayMovesPictureNotControlsAndRestoresBackgroundPolicy() async throws {
        XCTAssertEqual(UISceneSession.Role.windowExternalDisplayNonInteractive.rawValue,
                       "UIWindowSceneSessionRoleExternalDisplayNonInteractive")
        XCTAssertNotNil(NSClassFromString("PlozzExternalDisplaySceneDelegate"))
        func wait(for condition: () throws -> Bool, line: UInt = #line) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while try !condition() {
                guard ContinuousClock.now < deadline else { XCTFail("Player state did not settle", line: line); return }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.session.role == .windowApplication })
        try await wait { scene.activationState == .foregroundActive }
        let previous = scene.keyWindow
        let local = UIWindow(windowScene: scene)
        func transportBrightness() throws -> UInt8 {
            let center = CGRect(x: local.bounds.midX - 32, y: local.bounds.midY - 32, width: 64, height: 64)
            let image = UIGraphicsImageRenderer(bounds: center).image { _ in
                XCTAssertTrue(local.drawHierarchy(in: local.bounds, afterScreenUpdates: true))
            }
            let bytes = try pixels(image)
            return try XCTUnwrap(stride(from: 0, to: bytes.count, by: 4).map { bytes[$0] }.max())
        }
        let monitor = UIWindow(windowScene: scene)
        monitor.windowLevel = .init(rawValue: UIWindow.Level.normal.rawValue - 1)
        monitor.frame = CGRect(x: 0, y: 0, width: 960, height: 540)
        let display = ExternalVideoDisplay.shared
        let delayKey = PlaybackControlsDelay.storageKey
        let priorDelay = UserDefaults.standard.object(forKey: delayKey)
        UserDefaults.standard.set(2.0, forKey: delayKey)
        defer {
            UserDefaults.standard.set(priorDelay, forKey: delayKey)
            display.disconnect(monitor)
            local.isHidden = true
            local.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let engine = BackgroundRecoveryEngine()
        engine.output.backgroundColor = UIColor(red: 0.08, green: 0.31, blue: 0.38, alpha: 1)
        let request = PlaybackRequest(
            item: .init(id: "fixture", title: "Northbound", kind: .movie, runtime: engine.duration),
            streamURL: try XCTUnwrap(URL(string: "https://fixture.invalid/video.mp4"))
        )
        let model = PlayerViewModel(
            provider: LayoutProvider(), itemID: "fixture",
            engineFactory: .init(makeNative: { _ in engine }),
            adoptedResolved: .init(itemID: "fixture", request: request, engineKind: .native)
        )
        var brightness: CGFloat = 0.65
        let levels = PlayerTouchLevelControl(
            readBrightness: { _ in brightness },
            writeBrightness: { screen, value in
                XCTAssertIdentical(screen, scene.screen)
                brightness = value
            }
        )
        local.rootViewController = UIHostingController(rootView: ZStack {
            PlayerView(viewModel: model, showsSharedControls: false)
            PlozziOSPlayerControlsOverlay(
                viewModel: model, keyboardActions: .init(), hasVersions: false, versionsPresented: false,
                onShowVersions: {}, onClose: {}
            )
        }.environment(\.playerTouchLevelControl, levels).environment(\.themePalette, .dark).preferredColorScheme(.dark))
        local.makeKeyAndVisible()
        try await wait {
            model.phase == .ready && engine.output.window === local && UIApplication.shared.isIdleTimerDisabled
        }
        engine.currentTime = 150
        engine.onProgress?()
        model.liveSubtitles.beginLiveFeed()
        model.liveSubtitles.updateLiveCues([.init(id: 1, start: 149, end: 153, body: .text(.init("We're here.")))])
        XCTAssertEqual(brightness, 0.65)
        display.connect(monitor)
        let keepAwake = UIDevice.current.userInterfaceIdiom == .pad
        try await wait {
            model.controls.externalDisplayActive && engine.output.window === monitor
                && model.liveSubtitles.primary.first?.id == 1 && brightness == (keepAwake ? 0 : 0.65)
        }
        XCTAssertTrue(local.isKeyWindow)
        XCTAssertEqual(model.wantsForegroundDisplayAwake, keepAwake)
        try await wait { UIApplication.shared.isIdleTimerDisabled == keepAwake }
        NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene)
        try await wait { !UIApplication.shared.isIdleTimerDisabled && brightness == 0.65 }
        XCTAssertFalse(engine.isPaused)
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        try await wait { brightness == (keepAwake ? 0 : 0.65) && UIApplication.shared.isIdleTimerDisabled == keepAwake }
        display.disconnect(monitor)
        try await wait { engine.output.window === local && brightness == 0.65 }
        display.connect(monitor)
        try await wait { engine.output.window === monitor && brightness == (keepAwake ? 0 : 0.65) }
        model.setPaused(true)
        try await wait {
            !UIApplication.shared.isIdleTimerDisabled && brightness == 0.65 && !model.controls.subtitleLayout.frames.isEmpty
        }
        model.setPaused(false)
        try await wait { UIApplication.shared.isIdleTimerDisabled == keepAwake }
        XCTAssertEqual(engine.output.bounds.size, monitor.bounds.size)
        func capture(_ window: UIWindow, name: String) {
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        capture(monitor, name: "External picture")
        try await wait { try transportBrightness() > 180 }
        capture(local, name: "Device controls")
        if keepAwake {
            try await wait { try brightness == 0 && model.controls.subtitleLayout.frames.isEmpty && transportBrightness() == 0 }
            XCTAssertIdentical(engine.output.window, monitor)
            XCTAssertFalse(engine.isPaused)
            capture(local, name: "Device with controls hidden")
        }
        display.disconnect(monitor)
        try await wait {
            !model.controls.externalDisplayActive && engine.output.window === local && UIApplication.shared.isIdleTimerDisabled
                && brightness == 0.65
        }
        XCTAssertIdentical(engine.output.window, local)
        XCTAssertTrue(model.wantsForegroundDisplayAwake)
        XCTAssertEqual(engine.currentTime, 150)
        XCTAssertEqual(engine.loadCount, 1)
        display.connect(monitor)
        try await wait { model.controls.externalDisplayActive && engine.output.window === monitor }
        NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene)
        NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: scene)
        try await wait { !UIApplication.shared.isIdleTimerDisabled }
        XCTAssertFalse(engine.isPaused)
        for phase in [PlayerViewModel.Phase.loading, .ready] {
            let previousHost = try XCTUnwrap(engine.output.superview)
            model.handoffSetPhase(phase)
            try await wait {
                engine.output.superview !== previousHost && engine.output.window === monitor
                    && model.controls.externalDisplayActive
            }
        }
        XCTAssertFalse(engine.isPaused)
        display.disconnect(monitor)
        try await wait { engine.isPaused && !model.controls.externalDisplayActive }
        await model.stop()
    }

    func testVideoDoesNotLayOutTransportBeforeInputEvenWithImmediateOrDisabledAutoHide() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let key = PlaybackControlsDelay.storageKey
        let original = UserDefaults.standard.object(forKey: key)
        let suite = "PlayerTransportPositionTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            UserDefaults.standard.set(original, forKey: key)
            defaults.removePersistentDomain(forName: suite)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        UserDefaults.standard.set(0.0, forKey: key)
        let settings = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults))
        for mode in [PlaybackControlsAutoHide.whilePlaying, .never] {
            settings.settings.controlsAutoHide = mode
            let model = PlayerViewModel(provider: LayoutProvider(), itemID: "fixture")
            model.controls.duration = 1200
            let layout = model.controls.subtitleLayout
            let keyboard = PlozziOSPlayerKeyboardActions()
            let transport = expectation(description: "Unexpected startup transport for \(mode)")
            transport.isInverted = true
            withObservationTracking {
                _ = layout.frames
            } onChange: {
                transport.fulfill()
            }
            window.rootViewController = UIHostingController(rootView: PlozziOSPlayerControlsOverlay(
                viewModel: model, keyboardActions: keyboard,
                hasVersions: false, versionsPresented: false, onShowVersions: {}, onClose: {}
            ).environment(settings).environment(\.scenePhase, .active))
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            await fulfillment(of: [transport], timeout: 0.2)
            XCTAssertNotNil(keyboard.playPause)
            window.rootViewController = nil
        }
    }

    func testAirPlayDismissalRestartsAutoHideAfterAFullInteractionDelay() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let key = PlaybackControlsDelay.storageKey
        let original = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(1.0, forKey: key)
        defer {
            UserDefaults.standard.set(original, forKey: key)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let model = PlayerViewModel(provider: LayoutProvider(), itemID: "fixture")
        model.controls.duration = 1200
        model.controls.intendsPause = false
        model.controls.controlsVisible = true
        window.rootViewController = UIHostingController(rootView: PlozziOSPlayerControlsOverlay(
            viewModel: model, keyboardActions: .init(), hasVersions: false,
            versionsPresented: false, onShowVersions: {}, onClose: {}
        ).environment(\.scenePhase, .active))
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        func routePicker(in view: UIView) -> AVRoutePickerView? {
            if let picker = view as? AVRoutePickerView { return picker }
            return view.subviews.lazy.compactMap { routePicker(in: $0) }.first
        }
        let picker = try XCTUnwrap(routePicker(in: window))
        let delegate = try XCTUnwrap(picker.delegate)
        let delay = PlaybackControlsDelay.seconds(after: .interaction)
        delegate.routePickerViewWillBeginPresentingRoutes?(picker)
        try await Task.sleep(for: .seconds(delay + 0.5))
        XCTAssertIdentical(picker.window, window)
        delegate.routePickerViewDidEndPresentingRoutes?(picker)
        try await Task.sleep(for: .seconds(delay - 0.5))
        XCTAssertIdentical(picker.window, window)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertNil(picker.window)
    }

    func testCinemaTransportStartsHiddenAndKeyboardSkipCrossesClipsWhilePaused() async throws {
        func wait(for condition: () -> Bool, line: UInt = #line) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(condition(), line: line)
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let session = CinemaPreviewSession()
        let intro = MediaItem(id: "intro", title: "Studio", kind: .video, runtime: 3)
        let trailer = MediaItem(id: "trailer", title: "Trailer", kind: .video, runtime: 60)
        let last = MediaItem(id: "last", title: "Last trailer", kind: .video, runtime: 30)
        let advertised = MediaItem(id: "advertised", title: "Advertised movie", kind: .movie)
        var landings: [TimeInterval] = []
        let run = Task {
            try await session.run(feature: .init(id: "movie", title: "Movie", kind: .movie), discover: {
                [.init(clip: intro), .init(clip: trailer, advertised: advertised, isTrailer: true),
                 .init(clip: last, advertised: advertised, isTrailer: true)]
            }, isCurrent: { true }, makePlayer: { clip, position in
                let engine = BackgroundRecoveryEngine()
                engine.duration = try XCTUnwrap(clip.runtime)
                let request = PlaybackRequest(
                    item: clip, streamURL: try XCTUnwrap(URL(string: "https://fixture.invalid/clip.mp4"))
                )
                let model = PlayerViewModel(
                    provider: LayoutProvider(), itemID: clip.id, startPosition: position,
                    engineFactory: .init(makeNative: { _ in engine }),
                    adoptedResolved: .init(itemID: clip.id, request: request, engineKind: .native),
                    cinemaSession: session
                )
                model.controls.skipGesture.forwardInterval = .ten
                landings.append(position)
                return model
            }, markWatched: { _ in XCTFail("A keyboard skip is not a playthrough") })
        }
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            session.cancel()
            run.cancel()
        }

        try await wait { session.player?.phase == .ready }
        let model = try XCTUnwrap(session.player)
        let layout = model.controls.subtitleLayout
        let keyboard = PlozziOSPlayerKeyboardActions()
        let host = UIHostingController(rootView: PlozziOSPlayerControlsOverlay(
            viewModel: model, keyboardActions: keyboard,
            hasVersions: false, versionsPresented: false, onShowVersions: {}, onClose: {}
        )
            .environment(\.scenePhase, .active)
            .environment(\._accessibilityReduceMotion, true)
            .environment(\.themePalette, .dark))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await wait { keyboard.playPause != nil }
        XCTAssertNil(layout.frame(for: .timeline))
        XCTAssertNil(layout.frame(for: .topControls))
        try XCTUnwrap(keyboard.playPause)()
        try await wait { layout.frame(for: .timeline) != nil && layout.frame(for: .tab("cinema")) != nil }
        XCTAssertNil(layout.frame(for: .tab("info")), "An intro has no movie metadata")
        try XCTUnwrap(keyboard.skip)(.forward)
        try await wait { session.index == 1 && session.player?.phase == .ready }
        XCTAssertEqual(landings, [0, 7])
        XCTAssertTrue(session.player?.controls.intendsPause == true)
        func checkRow(_ size: CGSize) async throws -> CGFloat {
            let preview = try XCTUnwrap(session.player)
            preview.controls.infoCard.overview = "Synopsis"
            preview.controls.infoCard.cast = [.init(id: "person", name: "Person", role: "Character")]
            let frames = preview.controls.subtitleLayout
            let strip = PlayerTouchCardStrip(
                model: preview.controls, availableSize: size, isCardOpen: .constant(false), player: preview,
                onRestart: {}, onNextEpisode: {}, onPreviousEpisode: {}
            )
            .frame(width: size.width - 2 * PlayerTouchLayout.horizontalInset)
            .environment(\.locale, Locale(identifier: "en"))
            .environment(\.themePalette, .dark)
            let stripHost = UIHostingController(rootView: strip)
            stripHost.safeAreaRegions = []
            window.rootViewController = stripHost
            try await wait {
                frames.frame(for: .tab("cinema")) != nil && frames.frame(for: .tab("cast")) != nil
            }
            let info = try XCTUnwrap(frames.frame(for: .tab("info")))
            let cast = try XCTUnwrap(frames.frame(for: .tab("cast")))
            let buttons = try XCTUnwrap(frames.frame(for: .tab("cinema")))
            XCTAssertEqual(info.midY, buttons.midY, accuracy: 1)
            XCTAssertEqual(cast.midY, buttons.midY, accuracy: 1)
            XCTAssertLessThan(cast.maxX, buttons.minX)
            XCTAssertGreaterThanOrEqual(buttons.height, 44)
            XCTAssertEqual(buttons.maxX - info.minX, size.width - 2 * PlayerTouchLayout.horizontalInset, accuracy: 1)
            window.rootViewController = nil
            try await wait { frames.frame(for: .tab("cinema")) == nil }
            return buttons.width
        }
        let sizes = [CGSize(width: 375, height: 812), .init(width: 812, height: 375), .init(width: 1194, height: 834)]
        var widths: [CGFloat] = []
        for size in sizes { widths.append(try await checkRow(size)) }
        session.skip()
        try await wait { session.index == 2 && session.player?.phase == .ready }
        for (size, width) in zip(sizes, widths) {
            let finalWidth = try await checkRow(size)
            XCTAssertLessThan(finalWidth, width, "The last trailer should have only one action")
        }
        session.skip()
        try await run.value
    }

    func testUpNextClearsTheTransientTimelineThenRestsAtThePlayerEdge() async throws {
        func wait(for condition: () -> Bool, line: UInt = #line) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(condition(), line: line)
        }
        func activeScene() -> UIWindowScene? {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }
        }
        try await wait { activeScene() != nil }
        let scene = try XCTUnwrap(activeScene())
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let engine = BackgroundRecoveryEngine()
        engine.duration = 1_800
        let request = PlaybackRequest(
            item: .init(id: "episode", title: "The Crossing", kind: .episode, runtime: engine.duration),
            streamURL: try XCTUnwrap(URL(string: "https://fixture.invalid/video.mp4"))
        )
        let model = PlayerViewModel(
            provider: LayoutProvider(), itemID: "episode", engineFactory: .init(makeNative: { _ in engine }),
            adoptedResolved: .init(itemID: "episode", request: request, engineKind: .native)
        )
        await model.load()
        XCTAssertEqual(model.phase, .ready)
        model.setPaused(true)
        let controls = model.controls
        controls.title = "Northbound"
        controls.subtitle = "S1, E3 · The Crossing"
        controls.currentSeconds = 1_770
        controls.upNextCard.info = .init(
            item: .init(id: "next", title: "After Dark", kind: .episode, allowsTitleBasedMetadataMatching: false),
            showName: Text(verbatim: "Northbound"), metaLine: "S1 · E4", thumbnailURLs: [], blurThumbnail: false
        )
        controls.upNextCard.presentation = .passive
        let keyboard = PlozziOSPlayerKeyboardActions()
        let host = UIHostingController(rootView: PlozziOSPlayerControlsOverlay(
            viewModel: model, keyboardActions: keyboard,
            hasVersions: false, versionsPresented: false, onShowVersions: {}, onClose: {}
        )
            .environment(\.scenePhase, .active)
            .environment(\._accessibilityReduceMotion, true)
            .environment(\.themePalette, .dark)
            .preferredColorScheme(.dark)
            .background(Color(red: 0.15, green: 0.30, blue: 0.34)))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()

        let layout = controls.subtitleLayout
        func capture(_ name: String) {
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        for size in [CGSize(width: 852, height: 393), CGSize(width: 393, height: 852), CGSize(width: 1024, height: 768)] {
            window.frame = CGRect(origin: .zero, size: size)
            host.view.frame = window.bounds
            window.layoutIfNeeded()
            try await wait {
                guard let timeline = layout.frame(for: .timeline), let card = layout.frame(for: .card) else { return false }
                return abs(timeline.midX - size.width / 2) < 1
                    && size.width - card.maxX + 1 >= window.safeAreaInsets.bottom
            }
            let raised = try XCTUnwrap(layout.frame(for: .card))
            XCTAssertLessThan(raised.maxY, try XCTUnwrap(layout.frame(for: .title)).minY)
            capture("Up Next \(Int(size.width))x\(Int(size.height)) shown")

            try XCTUnwrap(keyboard.skip)(.forward)
            try await wait { layout.frame(for: .title) == nil && layout.frame(for: .timeline) != nil }
            XCTAssertLessThan(try XCTUnwrap(layout.frame(for: .card)).maxY, try XCTUnwrap(layout.frame(for: .timeline)).minY)
            try await wait { layout.frame(for: .timeline) == nil && (layout.frame(for: .card)?.minY ?? 0) > raised.minY + 44 }
            let resting = try XCTUnwrap(layout.frame(for: .card))
            XCTAssertTrue(window.bounds.contains(resting))
            XCTAssertEqual(size.height - resting.maxY, size.width - resting.maxX, accuracy: 1)
            XCTAssertGreaterThanOrEqual(size.height - resting.maxY + 1, window.safeAreaInsets.bottom)
            XCTAssertEqual(resting.maxX, raised.maxX, accuracy: 1)
            XCTAssertEqual(resting.size, raised.size)
            capture("Up Next \(Int(size.width))x\(Int(size.height)) hidden")

            try XCTUnwrap(keyboard.playPause)()
            try await wait { layout.frame(for: .title) != nil && layout.frame(for: .timeline) != nil }
            let returned = try XCTUnwrap(layout.frame(for: .card))
            XCTAssertLessThan(returned.maxY, try XCTUnwrap(layout.frame(for: .title)).minY)
            XCTAssertLessThan(returned.minY, resting.minY - 44)
            XCTAssertEqual(returned.maxX, resting.maxX, accuracy: 1)
        }
        await model.stop()
    }

    func testPlayingVideoCanHandOffToPiPOnEitherSideOfBackgroundEntry() async throws {
        let fixtures = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Fixtures", withExtension: nil))
        let request = PlaybackRequest(
            item: .init(id: "pip", title: "Fixture", kind: .movie),
            streamURL: fixtures.appendingPathComponent("embedded.mp4")
        )
        let engine = NativeVideoEngine(startsMuted: true)
        let surface = engine.makeVideoOutputView()
        defer { withExtendedLifetime(surface) {} }
        let model = PlayerViewModel(
            provider: LayoutProvider(), itemID: "pip", engineFactory: .init(makeNative: { _ in engine }),
            adoptedResolved: .init(itemID: "pip", request: request, engineKind: .native)
        )
        await model.load()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertNotNil(engine.pictureInPicturePlayerLayer()?.player)

        var possible = true
        model.automaticPiP.readiness = { possible ? .ready : .unavailable }
        for startsBeforeBackground in [true, false] {
            possible = true
            model.didBecomeInactive()
            XCTAssertFalse(model.controls.intendsPause, "Home must not issue a pause before AVKit can start PiP")
            possible = false
            model.didBecomeInactive()
            if startsBeforeBackground { engine.setPictureInPictureActive(true) }
            model.didEnterBackground()
            XCTAssertFalse(engine.isPaused, "The scene callback can precede AVKit's delegate")
            engine.setPictureInPictureActive(true)
            model.externalPlaybackChanged(continuing: true, whileAppInBackground: true)
            await model.resumeAfterBackground()
            engine.setPictureInPictureActive(false)
            XCTAssertFalse(model.controls.intendsPause)
        }

        possible = true
        model.didBecomeInactive()
        model.didEnterBackground()
        model.handoffPrepareMediaServicesRecovery()
        let deadline = ContinuousClock.now + .seconds(5)
        while !model.controls.intendsPause, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(model.controls.intendsPause, "A reload must not cancel the fallback when iOS declines PiP")
        XCTAssertTrue(engine.isPaused, "iOS can decline automatic PiP without a delegate callback")
        await model.stop()
    }

    func testPausedPlayerRecoversThroughNativeSceneEventsWithFrozenSwiftUIEnvironment() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let engine = BackgroundRecoveryEngine()
        let request = PlaybackRequest(
            item: .init(id: "fixture", title: "Fixture", kind: .movie, runtime: 1200),
            streamURL: try XCTUnwrap(URL(string: "https://fixture.invalid/video.mp4"))
        )
        let model = PlayerViewModel(
            provider: LayoutProvider(), itemID: "fixture",
            engineFactory: .init(makeNative: { _ in engine }),
            adoptedResolved: .init(itemID: "fixture", request: request, engineKind: .native)
        )
        let host = UIHostingController(rootView: PlayerView(
            viewModel: model, showsSharedControls: false, onDismiss: {}
        ).environment(\.scenePhase, .active))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let readyDeadline = ContinuousClock.now + .seconds(5)
        while model.phase != .ready, ContinuousClock.now < readyDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.phase, .ready)
        engine.currentTime = 234.572
        engine.onProgress?()
        model.setPaused(true)
        engine.seekTargets = []

        NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene)
        NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: scene)
        engine.needsBackgroundReload = true
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        let recoveredDeadline = ContinuousClock.now + .seconds(5)
        while (engine.seekTargets.isEmpty || model.showBringUpSpinner), ContinuousClock.now < recoveredDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(engine.reloadCount, 1)
        XCTAssertEqual(engine.seekTargets, [234.572])
        XCTAssertEqual(engine.currentTime, 234.572, accuracy: 0.001)
        XCTAssertTrue(engine.isPaused)
        XCTAssertTrue(model.controls.intendsPause)

        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        await Task.yield()
        XCTAssertEqual(engine.reloadCount, 1, "A duplicate activation must not reopen playback.")
        model.setPaused(false)
        XCTAssertFalse(engine.isPaused, "Play should operate on the rebuilt engine.")
        NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: nil)
        XCTAssertFalse(model.controls.intendsPause, "Unscoped notifications must not pause this scene.")
        await model.stop()
    }

    func testPlayerSceneReaderDetachesAndDoesNotDeliverUnscopedNotifications() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        var phases: [ScenePhase] = []
        let reader = PlayerSceneLifecycleReader.SceneView { phases.append($0) }
        window.addSubview(reader)
        defer { reader.removeFromSuperview() }
        XCTAssertTrue(reader.window?.windowScene === scene)
        phases = []
        NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
        XCTAssertTrue(phases.isEmpty)
        NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene)
        NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: scene)
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        XCTAssertEqual(phases, [.inactive, .background, .active])
        reader.removeFromSuperview()
        phases = []
        NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: scene)
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        XCTAssertTrue(phases.isEmpty)
    }

    func testScrubbingDisablesLevelGesturesWithoutRestoringPlaybackBrightness() async throws {
        let model = PlayerViewModel(provider: LayoutProvider(), itemID: "fixture")
        model.controls.duration = 1200
        model.controls.intendsPause = true
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        var brightness: CGFloat = 0.6
        var writes: [CGFloat] = []
        let control = PlayerTouchLevelControl(
            readBrightness: { _ in brightness },
            writeBrightness: { _, value in brightness = value; writes.append(value) }
        )
        let host = UIHostingController(rootView: PlozziOSPlayerControlsOverlay(
            viewModel: model, keyboardActions: PlozziOSPlayerKeyboardActions(),
            hasVersions: false, versionsPresented: false, onShowVersions: {}, onClose: {}
        )
            .environment(\.playerTouchLevelControl, control)
            .environment(\.scenePhase, .active)
        )
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            control.deactivate()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        func gestureView(in view: UIView) -> UIView? {
            if view.gestureRecognizers?.contains(where: {
                $0.delegate is PlayerTouchGestureSurface.Coordinator
            }) == true { return view }
            return view.subviews.lazy.compactMap { gestureView(in: $0) }.first
        }
        let mounted = ContinuousClock.now + .seconds(5)
        while gestureView(in: host.view) == nil, ContinuousClock.now < mounted {
            try await Task.sleep(for: .milliseconds(20))
        }
        let surface = try XCTUnwrap(gestureView(in: host.view))
        let recognizers = try XCTUnwrap(surface.gestureRecognizers)
        let pan = try XCTUnwrap(recognizers.compactMap { $0 as? UIPanGestureRecognizer }.first)
        let indicator = try XCTUnwrap(recognizers.compactMap { $0 as? UILongPressGestureRecognizer }
            .first { $0.minimumPressDuration == 0 })
        XCTAssertTrue(pan.isEnabled)
        XCTAssertTrue(indicator.isEnabled)

        for value in [0.25, 1.0] {
            _ = try control.begin(.brightness, in: surface)
            try control.set(.brightness, value: value, in: surface)
            let beforeScrub = writes
            model.controls.isScrubbing = true
            let suspended = ContinuousClock.now + .seconds(5)
            while pan.isEnabled, ContinuousClock.now < suspended {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertFalse(pan.isEnabled, "Neither brightness nor volume swipes may run during a seek.")
            XCTAssertFalse(indicator.isEnabled, "Direct level-meter touches must also be suspended.")
            XCTAssertEqual(brightness, CGFloat(value), "Seeking must preserve low and maximum brightness.")
            XCTAssertEqual(writes, beforeScrub, "Entering scrub mode must not write brightness.")
            model.controls.isScrubbing = false
            let resumed = ContinuousClock.now + .seconds(5)
            while !pan.isEnabled, ContinuousClock.now < resumed {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(pan.isEnabled)
            XCTAssertTrue(indicator.isEnabled)
            XCTAssertEqual(writes, beforeScrub, "Ending a seek must not write brightness either.")
        }
        control.deactivate()
        XCTAssertEqual(brightness, 0.6, "Actual playback deactivation must still restore the original level.")
    }

    func testInlineLiveControlsFitPreviewWithoutFullscreenCards() async throws {
        let input = LiveChannelInput.stream(
            url: try XCTUnwrap(URL(string: "https://fixture.invalid/live.m3u8")), httpHeaders: [:]
        )
        let tracks = LiveChannelPlayerModel(engine: try PlozzigenVideoEngine(), input: input)
        defer { tracks.stop() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: LiveLayoutFixture(input: input, tracks: tracks, inline: true)
            .environment(\.themePalette, .dark)
            .environment(\.colorScheme, .dark)
            .background(.blue))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for size in [CGSize(width: 320, height: 160), CGSize(width: 393, height: 180),
                     CGSize(width: 834, height: 360), CGSize(width: 852, height: 170)] {
            window.frame = CGRect(origin: .zero, size: size)
            host.view.frame = window.bounds
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            let center = try XCTUnwrap(tracks.subtitles.controlsLayout.frame(for: .centerTransport))
            let title = try XCTUnwrap(tracks.subtitles.controlsLayout.frame(for: .title))
            XCTAssertGreaterThan(center.height, 44)
            XCTAssertLessThanOrEqual(center.height, 64)
            XCTAssertEqual(center.midY, size.height / 2, accuracy: 1)
            XCTAssertLessThanOrEqual(center.maxY, title.minY)
            XCTAssertGreaterThanOrEqual(center.minY, 0)
            XCTAssertLessThanOrEqual(title.maxY, size.height)
            XCTAssertGreaterThanOrEqual(title.height, 44)
            XCTAssertNil(tracks.subtitles.controlsLayout.frame(for: .timeline))
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "Inline preview controls \(Int(size.width))x\(Int(size.height))"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testLivePresentationControlsWithoutExternalRoutesHaveNoStopButtonOrEmptyPill() async throws {
        let engine = try PlozzigenVideoEngine()
        defer { engine.stop() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for permitsExternalPresentation in [true, false] {
            var invalidate: (@MainActor () -> Void)?
            let context = LiveChannelPresentationContext(
                engine: engine, sessionID: UUID(),
                permitsExternalPresentation: permitsExternalPresentation,
                isVisible: true, showsControls: true, intendsPlayback: false, isAudioOnly: false,
                automaticPictureInPictureEnabled: true, automaticPiP: .init(),
                hasSelectedSubtitle: false,
                continuationChanged: { _ in }, restoreUI: { true },
                registerInvalidation: { invalidate = $0 },
                stopPlayback: { XCTFail("Presentation controls must not stop playback.") }
            )
            let host = UIHostingController(rootView: PlozziOSLivePresentationControls(context: context))
            host.safeAreaRegions = []
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let size = host.sizeThatFits(in: CGSize(width: 400, height: 100))
            XCTAssertEqual(size.width, 0, accuracy: 0.5, "No Stop button or empty glass group may remain.")
            XCTAssertEqual(size.height, 0, accuracy: 0.5)
            XCTAssertNotNil(invalidate, "The presentation lifecycle must stay mounted without visible controls.")
            invalidate?()
            window.rootViewController = nil
        }
    }

    func testVODCaptionsUseAvailableSpaceAndHonorControlAvoidancePreference() async throws {
        let model = PlayerViewModel(provider: LayoutProvider(), itemID: "fixture")
        model.controls.duration = 1200
        model.controls.intendsPause = true
        model.controls.title = "A title"
        try await assertCaptionAvoidance(
            model: model.liveSubtitles, layout: model.controls.subtitleLayout, label: "VOD", supportsDual: true,
            captions: LiveSubtitleOverlay(model: model.liveSubtitles, controls: model.controls),
            chrome: PlozziOSPlayerControlsOverlay(
                viewModel: model, keyboardActions: PlozziOSPlayerKeyboardActions(),
                hasVersions: false, versionsPresented: false, onShowVersions: {}, onClose: {}
            )
        )
    }

    func testLiveCaptionsUseAvailableSpaceAndHonorControlAvoidancePreference() async throws {
        let input = LiveChannelInput.stream(
            url: try XCTUnwrap(URL(string: "https://fixture.invalid/live.m3u8")), httpHeaders: [:]
        )
        let tracks = LiveChannelPlayerModel(engine: try PlozzigenVideoEngine(), input: input)
        defer { tracks.stop() }
        for hasProgram in [true, false] {
            try await assertCaptionAvoidance(
                model: tracks.subtitles, layout: tracks.subtitles.controlsLayout,
                label: hasProgram ? "Live" : "Channel only", supportsDual: false,
                captions: LiveChannelSubtitleSurface(model: tracks, zoom: tracks.videoZoom.settings),
                chrome: LiveLayoutFixture(input: input, tracks: tracks, hasProgram: hasProgram)
            )
        }
    }

    private func assertCaptionAvoidance(
        model: LiveSubtitleModel, layout: SubtitleControlsLayout, label: String, supportsDual: Bool,
        captions: some View, chrome: some View
    ) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let visibility = CaptionChromeVisibility()
        let host = UIHostingController(rootView: CaptionAvoidanceFixture(
            visibility: visibility, captions: captions, chrome: chrome
        ))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        func captionFrames(in view: UIView) -> [CGRect] {
            if let line = view as? SubtitleLineView { return [line.convert(line.bounds, to: window)] }
            return view.subviews.flatMap { captionFrames(in: $0) }
        }
        func captionBounds() throws -> CGRect {
            let frames = captionFrames(in: host.view)
            XCTAssertFalse(frames.isEmpty)
            return frames.reduce(CGRect.null) { $0.union($1) }
        }
        let sizes = [
            CGSize(width: 956, height: 440), CGSize(width: 440, height: 956),
            CGSize(width: 568, height: 320), CGSize(width: 320, height: 568),
            CGSize(width: 1024, height: 768), CGSize(width: 768, height: 1024),
            CGSize(width: 1600, height: 1000), CGSize(width: 1920, height: 1080)
        ]
        for mode in supportsDual ? ["single", "dual", "no-room"] : ["single", "no-room"] {
            model.style.followsSystemStyle = false
            model.style.fontFamily = .system
            model.style.fontScale = mode == "no-room" ? 4 : 1
            model.style.verticalPosition = 0.06
            model.style.secondary = mode == "dual" ? .init() : nil
            let text = mode == "no-room" ? "Larger subtitle\nLarger subtitle" : "A visible subtitle."
            model.loadPrimary(SubtitleCueParser.parse("WEBVTT\n\n00:00:00.000 --> 00:01:00.000\n\(text)\n", id: 1))
            model.loadSecondary(mode == "dual"
                ? SubtitleCueParser.parse("WEBVTT\n\n00:00:00.000 --> 00:01:00.000\nAnother subtitle.\n", id: 2)
                : nil)
            model.tick(1)
            let originalStyle = model.style
            for size in mode == "no-room" ? [sizes[0]] : sizes {
                visibility.visible = false
                visibility.isRunningOnMac = size.width >= 1600
                window.frame = CGRect(origin: .zero, size: size)
                host.view.frame = window.bounds
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(300))
                let original = try captionBounds()
                XCTAssertEqual(captionFrames(in: host.view).count, mode == "dual" ? 2 : 1)
                XCTAssertTrue(layout.frames.isEmpty)
                visibility.visible = true
                try await Task.sleep(for: .milliseconds(500))
                window.layoutIfNeeded()
                let center = try XCTUnwrap(layout.frame(for: .centerTransport))
                let moved = try captionBounds()
                let expectedHeight: CGFloat = PlayerTouchLayout.usesCompactTransport(in: size) ? 44 : 92
                XCTAssertEqual(center.height, expectedHeight, accuracy: 1, "\(label) must use the shared transport geometry.")
                for region in [SubtitleControlsLayout.Region.title, .timeline] {
                    let frame = try XCTUnwrap(layout.frame(for: region))
                    XCTAssertFalse(center.intersects(frame), "\(label) \(size): \(region) \(frame) overlaps \(center).")
                }
                XCTAssertLessThan(center.height, 100, "Report the actual row, never its full-screen centering container.")
                if mode == "no-room" {
                    XCTAssertGreaterThan(original.height, center.minY)
                    XCTAssertEqual(moved, original, "Insufficient room must retain the original position, not a partial lift.")
                } else {
                    let overlapsControls = layout.frames.contains { $0.intersects(original) }
                    if overlapsControls {
                        let clearPositions = layout.frames.map {
                            original.offsetBy(dx: 0, dy: $0.minY - SubtitleOverlayGeometry.controlsClearance - original.maxY)
                        }.filter { candidate in
                            candidate.minY <= original.minY && window.bounds.contains(candidate)
                                && !layout.frames.contains { $0.intersects(candidate) }
                        }
                        let closest = try XCTUnwrap(clearPositions.max { $0.minY < $1.minY })
                        XCTAssertEqual(moved.minY, closest.minY, accuracy: 1,
                            "Use the nearest clear gap, including below the timeline or center buttons.")
                    } else {
                        XCTAssertEqual(moved, original, "Already-clear captions should not move, even below the timeline.")
                    }
                    XCTAssertTrue(window.bounds.contains(moved))
                    XCTAssertFalse(layout.frames.contains(where: { $0.intersects(moved) }))
                    let pixel = 1 / window.screen.scale + 0.001
                    XCTAssertEqual(moved.width, original.width, accuracy: pixel)
                    XCTAssertEqual(moved.height, original.height, accuracy: pixel)
                }
                XCTAssertEqual(model.style, originalStyle)
                let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
                })
                attachment.name = "\(label) \(mode) subtitles \(Int(size.width))x\(Int(size.height))"
                attachment.lifetime = .keepAlways
                add(attachment)
                model.style.avoidsPlayerControls = false
                try await Task.sleep(for: .milliseconds(200))
                window.layoutIfNeeded()
                XCTAssertEqual(try captionBounds(), original, "Disabling avoidance keeps captions at their saved position.")
                XCTAssertFalse(layout.frames.isEmpty, "Controls remain visible and measured when avoidance is disabled.")
                model.style.avoidsPlayerControls = true
                visibility.visible = false
                try await Task.sleep(for: .milliseconds(300))
                XCTAssertTrue(layout.frames.isEmpty)
                XCTAssertEqual(try captionBounds(), original)
            }
        }
    }

    @Observable final class CaptionChromeVisibility {
        var visible = false
        var isRunningOnMac = false
    }

    private struct CaptionAvoidanceFixture<Captions: View, Chrome: View>: View {
        let visibility: CaptionChromeVisibility
        let captions: Captions
        let chrome: Chrome

        var body: some View {
            ZStack {
                Color.black
                captions
                if visibility.visible { chrome }
            }
            .environment(\.themePalette, .light)
            .environment(\.colorScheme, .light)
            .environment(\.plozziOSIsRunningOnMac, visibility.isRunningOnMac)
            .ignoresSafeArea()
        }
    }

    func testScrubPreviewGrowsWithoutMovingTheTimelineInPhoneAndTabletWindows() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let model = PlayerViewModel(provider: LayoutProvider(), itemID: "fixture")
        model.controls.duration = 1200
        model.controls.currentSeconds = 600
        model.controls.title = "A title"
        model.controls.subtitle = "Season 1, Episode 2"
        let thumbnail = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 160, height: 90)).image { context in
            UIColor.cyan.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
        }.cgImage)
        let host = UIHostingController(rootView: ScrubLayoutFixture(model: model, thumbnail: thumbnail))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for size in [
            CGSize(width: 956, height: 440), CGSize(width: 440, height: 956),
            CGSize(width: 568, height: 320), CGSize(width: 320, height: 568),
            CGSize(width: 1024, height: 768), CGSize(width: 768, height: 1024)
        ] {
            model.controls.isScrubbing = false
            window.frame = CGRect(origin: .zero, size: size)
            host.view.frame = window.bounds
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            let original = try XCTUnwrap(model.controls.subtitleLayout.frame(for: .timeline))
            model.controls.isScrubbing = true
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(model.controls.subtitleLayout.frame(for: .timeline), original)
            XCTAssertNil(model.controls.subtitleLayout.frame(for: .title))
            XCTAssertNil(model.controls.subtitleLayout.frame(for: .trackControls))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "Larger scrub preview \(Int(size.width))x\(Int(size.height))"
            attachment.lifetime = .keepAlways
            add(attachment)
            let bitmap = try pixels(image)
            var minX = Int(size.width), minY = Int(size.height), maxX = 0, maxY = 0
            for y in 0..<Int(size.height) {
                for x in 0..<Int(size.width) {
                    let i = (y * Int(size.width) + x) * 4
                    if bitmap[i] < 80, bitmap[i + 1] > 200, bitmap[i + 2] > 200 {
                        minX = min(minX, x); maxX = max(maxX, x)
                        minY = min(minY, y); maxY = max(maxY, y)
                    }
                }
            }
            let preview = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
            let expected = PlayerTouchLayout.scrubPreviewSize(availableSize: size)
            XCTAssertGreaterThan(preview.width, 240, "The rendered preview must be larger than the former 240-point preview.")
            XCTAssertEqual(preview.width, expected.width, accuracy: 2)
            XCTAssertEqual(preview.height, expected.height, accuracy: 2)
            XCTAssertGreaterThanOrEqual(preview.minX, 0)
            XCTAssertGreaterThanOrEqual(preview.minY, 0)
            XCTAssertLessThanOrEqual(preview.maxX, size.width)
            XCTAssertLessThan(preview.maxY, original.minY, "The thumbnail must never cover the bar or timestamps.")
            for columns in [21..<64, (Int(size.width) - 64)..<(Int(size.width) - 21)] {
                let ink = (Int(original.minY)..<Int(original.maxY)).flatMap { y in
                    columns.map { x in bitmap[(y * Int(size.width) + x) * 4] }
                }
                XCTAssertGreaterThan(ink.max() ?? 0, 200, "Scrubbing must not dim the timestamp labels.")
            }
            model.controls.isScrubbing = false
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(model.controls.subtitleLayout.frame(for: .timeline), original)
            XCTAssertNotNil(model.controls.subtitleLayout.frame(for: .title))
        }
    }

    func testTransportIsCenteredOnTheVideoAfterResizing() async throws {
        let model = PlayerViewModel(provider: LayoutProvider(), itemID: "fixture")
        model.controls.duration = 3600
        model.controls.currentSeconds = 600
        model.controls.title = "A title"
        model.controls.subtitle = "Season 1, Episode 2"
        model.controls.intendsPause = true
        try await assertCentered(
            PlozziOSPlayerControlsOverlay(
                viewModel: model, keyboardActions: PlozziOSPlayerKeyboardActions(),
                hasVersions: false, versionsPresented: false, onShowVersions: {}, onClose: {}
            ), label: "VOD", bottomFrame: { model.controls.subtitleLayout.frame(for: .transport) }
        )
    }

    func testLiveTransportUsesTheSameVideoCenterInPortraitAndLandscape() async throws {
        let input = LiveChannelInput.stream(
            url: try XCTUnwrap(URL(string: "https://fixture.invalid/live.m3u8")), httpHeaders: [:]
        )
        let tracks = LiveChannelPlayerModel(engine: try PlozzigenVideoEngine(), input: input)
        defer { tracks.stop() }
        try await assertCentered(
            LiveLayoutFixture(input: input, tracks: tracks), label: "Live",
            bottomFrame: {
                [SubtitleControlsLayout.Region.title, .trackControls]
                    .compactMap { tracks.subtitles.controlsLayout.frame(for: $0) }
                    .reduce(nil as CGRect?) { $0?.union($1) ?? $1 }
            }
        )
    }

    func testLiveTrackControlsStayAtTheBottomTrailingEdgeAboveTheTimeline() async throws {
        for hasProgram in [false, true] {
            try await assertLiveTrackControls(hasProgram: hasProgram)
        }
    }

    private func assertLiveTrackControls(hasProgram: Bool) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let input = LiveChannelInput.stream(
            url: try XCTUnwrap(URL(string: "https://fixture.invalid/live.m3u8")), httpHeaders: [:]
        )
        let tracks = LiveChannelPlayerModel(engine: try PlozzigenVideoEngine(), channelID: "sample", input: input)
        let host = UIHostingController(rootView: LiveLayoutFixture(
            input: input, tracks: tracks, hasProgram: hasProgram, canGoLive: false, canMultiview: true
        )
            .background(.black)
            .environment(\.themePalette, .dark)
            .environment(\.colorScheme, .dark)
        )
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            tracks.stop()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        func menuButton(in view: UIView) -> PlayerOptionsMenuControl? {
            if let button = view as? PlayerOptionsMenuControl { return button }
            return view.subviews.lazy.compactMap { menuButton(in: $0) }.first
        }
        func hasMultiview(_ menu: UIMenu) -> Bool {
            menu.children.contains { item in
                if let child = item as? UIMenu { return hasMultiview(child) }
                return item.title == "Multiview"
            }
        }
        for size in [
            CGSize(width: 440, height: 956), CGSize(width: 956, height: 440),
            CGSize(width: 393, height: 852), CGSize(width: 852, height: 393),
            CGSize(width: 320, height: 568),
            CGSize(width: 768, height: 1024), CGSize(width: 1024, height: 768)
        ] {
            window.frame = CGRect(origin: .zero, size: size)
            host.view.frame = window.bounds
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(500))
            let layout = tracks.subtitles.controlsLayout
            let controls = try XCTUnwrap(layout.frame(for: .trackControls))
            let timeline = try XCTUnwrap(layout.frame(for: .timeline))
            let title = try XCTUnwrap(layout.frame(for: .title))
            let top = try XCTUnwrap(layout.frame(for: .topControls))
            XCTAssertEqual(controls.width, 44, accuracy: 1)
            let button = try XCTUnwrap(menuButton(in: host.view))
            let menu = try XCTUnwrap(button.menuProvider?())
            XCTAssertTrue(hasMultiview(menu), "Multiview must remain in the live playback menu.")
            XCTAssertEqual(controls.height, 44, accuracy: 1)
            XCTAssertEqual(controls.maxX, timeline.maxX, accuracy: 1, "Keep actions at the trailing edge.")
            XCTAssertEqual(controls.maxY, timeline.minY, accuracy: 1, "Place actions directly above the seek bar.")
            XCTAssertGreaterThan(controls.minY, size.height / 2)
            XCTAssertEqual(top.width, 44, accuracy: 1, "Only Close belongs in this overlay's top bar.")
            if size.height > size.width {
                let spacing: CGFloat = size.height < 600 ? 0 : 8
                XCTAssertLessThanOrEqual(title.maxY + spacing, controls.minY + 1, "Portrait keeps a separate title row.")
            }
            let center = try XCTUnwrap(layout.frame(for: .centerTransport))
            XCTAssertLessThan(center.maxY, min(title.minY, controls.minY))
            if size.width == 440 || size.width == 956 || size.width == 768 {
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "Live bottom actions \(Int(size.width))x\(Int(size.height)) programme \(hasProgram)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testChannelOnlyLiveHeaderClearsTransportInCompactAndTabletWindows() async throws {
        let input = LiveChannelInput.stream(
            url: try XCTUnwrap(URL(string: "https://fixture.invalid/live.m3u8")), httpHeaders: [:]
        )
        let tracks = LiveChannelPlayerModel(engine: try PlozzigenVideoEngine(), input: input)
        defer { tracks.stop() }
        for phase in [LiveChannelPlaybackPhase.playing, .reconnecting] {
            try await assertCentered(
                LiveLayoutFixture(input: input, tracks: tracks, hasProgram: false, phase: phase),
                label: "Channel only \(phase)", hasActivityIndicator: phase == .reconnecting,
                bottomFrame: { tracks.subtitles.controlsLayout.frame(for: .title) }
            )
        }
    }

    private func assertCentered(
        _ content: some View, label: String, hasActivityIndicator: Bool = false, bottomFrame: () -> CGRect?
    ) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: content
            .environment(\.plozzReduceTransparency, true)
            .environment(\.themePalette, .light)
            .environment(\.colorScheme, .light)
            .background(.black)
        )
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for size in [
            CGSize(width: 956, height: 440), CGSize(width: 440, height: 956),
            CGSize(width: 852, height: 393), CGSize(width: 393, height: 852),
            CGSize(width: 320, height: 568),
            CGSize(width: 1024, height: 768), CGSize(width: 768, height: 1024)
        ] {
            window.frame = CGRect(origin: .zero, size: size)
            host.view.frame = window.bounds
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(500))
            let bottom = try XCTUnwrap(bottomFrame())
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "\(label) centered on video \(Int(size.width))x\(Int(size.height))"
            attachment.lifetime = .keepAlways
            add(attachment)
            let bitmap = try pixels(image)
            func bright(x: Int, y: Int) -> Bool {
                let offset = (y * Int(size.width) + x) * 4
                return min(bitmap[offset], bitmap[offset + 1], bitmap[offset + 2]) > 180
            }
            let centerRows = (Int(size.height / 2 - 50)..<Int(size.height / 2 + 50)).filter {
                bright(x: Int(size.width / 2) + 16, y: $0)
            }
            let centerY = CGFloat(try XCTUnwrap(centerRows.first) + XCTUnwrap(centerRows.last) + 1) / 2
            XCTAssertEqual(centerY, size.height / 2, accuracy: 1.5,
                           "Transport must match the native player's video center.")
            let compact = PlayerTouchLayout.usesCompactTransport(contentHeight: size.height - 48)
            XCTAssertLessThan(centerY + (compact ? 22 : 46), bottom.minY, "Transport must stay above bottom controls.")
            let offset = compact ? 64 : Int(78 + PlayerTouchLayout.transportSpacing(
                availableWidth: size.width - 42, portrait: size.height > size.width
            ))
            for offset in hasActivityIndicator ? [-offset, offset] : [-offset, 0, offset] {
                let x = Int(size.width / 2) + offset
                let y = Int(centerY)
                let darkPixels = ((y - 15)..<(y + 15)).reduce(0) { total, row in
                    total + ((x - 15)..<(x + 15)).filter { column in
                        bitmap[(row * Int(size.width) + column) * 4] < 60
                    }.count
                }
                XCTAssertGreaterThan(darkPixels, 50, "\(label): transport icons need dark ink on light fallback.")
            }
        }
    }

    private struct ScrubLayoutFixture: View {
        let model: PlayerViewModel
        let thumbnail: CGImage

        var body: some View {
            GeometryReader { geometry in
                VStack {
                    Spacer()
                    PlozziOSPlayerTransport(
                        viewModel: model, showsTransport: true, showsUpNext: false, playbackControls: EmptyView(),
                        timelineOnly: model.controls.isScrubbing, displayedSeconds: 600,
                        isScrubbing: model.controls.isScrubbing, scrubPreviewImage: thumbnail, showsScrubPreview: true,
                        pictureInPictureAvailable: false, onTogglePictureInPicture: {},
                        onScrubChanged: { _ in }, onScrubEditingChanged: { _ in },
                        onSkipBackward: {}, onPlayPause: {}, onSkipForward: {},
                        supportsVideoZoom: false, hasVersions: false, menuPresentation: .init(),
                        isCardOpen: .constant(false),
                        onInteraction: {}, availableSize: geometry.size
                    )
                }
                .modifier(PlayerTouchChromePadding())
            }
            .background(.black)
            .environment(\.themePalette, .light)
            .environment(\.colorScheme, .light)
            .ignoresSafeArea()
        }
    }

    private struct LiveLayoutFixture: View {
        let input: LiveChannelInput
        let tracks: LiveChannelPlayerModel
        var hasProgram = true
        var phase = LiveChannelPlaybackPhase.playing
        var canGoLive = true
        var canMultiview = false
        var inline = false
        @FocusState private var focus: LiveChannelControl?
        private let now = Date()

        var body: some View {
            LiveChannelOverlay(
                title: "Sample Channel", logoURL: nil, plozzChannelID: nil, channelID: "sample", input: input,
                program: hasProgram
                    ? .init(title: "Evening News", start: now.addingTimeInterval(-900), end: now.addingTimeInterval(900))
                    : nil,
                earlierPrograms: [], libraryItem: nil, openLibraryItem: nil, phase: phase,
                isAtLiveEdge: true, behindLiveSeconds: 0, canPause: true, canGoLive: canGoLive,
                seekWindowSeconds: 3600, onSeekBy: { _ in }, onSeekBehindLive: { _ in },
                focus: $focus, onClose: {}, onPrevious: {}, onPlayPause: {}, onGoLive: {}, onNext: {},
                onMultiview: canMultiview ? {} : nil, guideContent: nil, pendingGuideOpen: false, consumeGuideOpen: {},
                onGuideCardChange: { _ in }, loadOnNow: { [] }, onTuneChannel: nil,
                tracks: tracks, diagnosticsEnabled: false, toggleDiagnostics: {},
                onTracksPresentationChange: { _ in }, onControlActivity: {}, onDismissControls: {},
                onExpandPreview: inline ? {} : nil
            )
        }
    }

    private func pixels(_ image: UIImage) throws -> [UInt8] {
        let image = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }
}

@MainActor
final class BackgroundRecoveryEngine: VideoEngine {
    let output = UIView()
    var loadCount = 0
    let displayName = "background-recovery-fixture"
    var status: VideoEngineStatus = .idle
    var isPaused = false
    var preventsDisplaySleep = false
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 1200
    var furthestObservedPosition: TimeInterval = 0
    var hasPresentedVideoFrame: Bool { status == .ready }
    var needsBackgroundReload = false
    var audioTracks: [MediaTrack] = []
    var subtitleTracks: [MediaTrack] = []
    var onProgress: (@MainActor () -> Void)?
    var onFailure: (@MainActor (AppError) -> Void)?
    var onEnded: (@MainActor () -> Void)?
    var onTracksChanged: (@MainActor () -> Void)?
    var onSubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var onSecondarySubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var onProbedSourceFactsChanged: (@MainActor (EngineProbedSourceFacts) -> Void)?
    var reloadCount = 0
    var seekTargets: [TimeInterval] = []

    func load(request: PlaybackRequest, startPosition: TimeInterval) async {
        loadCount += 1
        currentTime = startPosition
        status = .ready
    }

    func reloadAfterForeground() async throws {
        reloadCount += 1
        needsBackgroundReload = false
        currentTime = 0
    }

    func play() { isPaused = false }
    func pause() { isPaused = true }
    func seek(to seconds: TimeInterval) async {
        seekTargets.append(seconds)
        currentTime = seconds
        onProgress?()
    }
    func stop() { status = .idle }
    func selectAudioTrack(_ track: MediaTrack?) {}
    func selectSubtitleTrack(_ track: MediaTrack?) {}
    func setPlaybackSpeed(_ rate: Double) {}
    func makeVideoOutputView() -> UIView { output }
}

private struct LayoutProvider: MediaProvider {
    let kind = ProviderKind.jellyfin
    let session = UserSession(
        server: MediaServer(id: "fixture", name: "Fixture", baseURL: URL(string: "https://fixture.invalid")!,
                            provider: .jellyfin),
        userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture"
    )
    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        throw AppError.notFound
    }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}
#endif

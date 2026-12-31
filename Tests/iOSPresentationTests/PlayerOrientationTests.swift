import CoreModels
import SwiftUI
import UIKit
import XCTest
@testable import AppShelliOS
@testable import FeaturePlayback
@testable import PlozziOSPresentationHost

final class PlayerOrientationTestWindow: UIWindow, PresentationOrientationWindow {
    var supportedPresentationOrientations: UIInterfaceOrientationMask {
        PlozziOSWindowOrientation.supportedOrientations(for: self)
    }
}

@MainActor
final class PlayerOrientationTests: XCTestCase {
    #if canImport(SwiftUI, _version: 8.0.85)
    func testFullscreenPlayerDisablesVerticalBarReservationWithoutChangingEmbeddedLayout() throws {
        guard #available(iOS 27.1, *) else { throw XCTSkip("Requires vertical-bar layout APIs.") }
        for embedded in [false, true] {
            let orientation = PlozziOSPlayerOrientation(preference: .auto)
            let player = PlozziOSOrientationHostingController(
                rootView: AnyView(Color.black.ignoresSafeArea()),
                orientation: orientation, ownsWindowOrientation: embedded
            )
            defer { player.tearDown() }
            for preference in PlaybackOrientation.allCases {
                orientation.updatePreference(preference)
                XCTAssertEqual(player.preferredVerticalBarBehavior, embedded ? .automatic : .disabled)
            }
        }
    }
    #endif

    func testLandscapeDirectionRequiresStableSidewaysGravity() {
        var direction = PlozziOSLandscapeDirection()
        XCTAssertNil(direction.update(x: -1, y: 0, z: 0))
        XCTAssertEqual(direction.update(x: -1, y: 0, z: 0), .landscapeRight)
        XCTAssertNil(direction.update(x: 1, y: 0, z: 0))
        XCTAssertEqual(direction.update(x: 1, y: 0, z: 0), .landscapeLeft)
        for (x, y, z) in [
            (0.0, -1.0, 0.0), (0, 1, 0), (0, 0, 1), (0, 0, -1),
            (0.7, 0.7, 0), (0.75, 0, 0), (0.8, 0.6, 0), (0.8, 0, 0.7),
            (Double.nan, 0, 0), (1, Double.infinity, 0)
        ] {
            XCTAssertNil(direction.update(x: x, y: y, z: z))
            XCTAssertNil(direction.update(x: 1, y: 0, z: 0), "Uncertain readings must reset stabilization.")
        }
        XCTAssertEqual(direction.update(x: 0.8, y: 0.3, z: 0.5), .landscapeLeft)
    }

    func testFixedLandscapeNamesDescribeTheTopOfThePhone() {
        for (preference, mask, interface) in [
            (PlaybackOrientation.landscapeLeft, UIInterfaceOrientationMask.landscapeRight, UIInterfaceOrientation.landscapeRight),
            (.landscapeRight, .landscapeLeft, .landscapeLeft)
        ] {
            let orientation = PlozziOSPlayerOrientation(preference: preference)
            orientation.updateAvailability(true)
            let player = PlozziOSOrientationHostingController(rootView: AnyView(Color.clear), orientation: orientation)
            XCTAssertEqual(player.supportedInterfaceOrientations, mask)
            XCTAssertEqual(player.preferredInterfaceOrientationForPresentation, interface)
            XCTAssertFalse(player.tracksLandscapeMotion)
            player.tearDown()
        }
    }

    func testLandscapeMotionRotatesWithoutSystemRotationEventsAndStopsForFixedPreferences() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = PlayerOrientationTestWindow(windowScene: scene)
        let anchor = UIViewController()
        let orientation = PlozziOSPlayerOrientation(preference: .landscape)
        let player = PlozziOSOrientationHostingController(rootView: AnyView(Color.blue), orientation: orientation)
        window.rootViewController = anchor
        window.makeKeyAndVisible()
        defer {
            player.tearDown()
            anchor.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await waitUntil { scene.activationState == .foregroundActive }
        await withCheckedContinuation { continuation in
            anchor.present(player, animated: true) { continuation.resume() }
        }
        try await waitUntil { player.tracksLandscapeMotion && player.transitionCoordinator == nil }
        func gravity(_ x: Double, _ y: Double = 0, _ z: Double = 0) {
            player.receiveLandscapeGravity(x: x, y: y, z: z)
            player.receiveLandscapeGravity(x: x, y: y, z: z)
        }
        for (x, target) in [(-1.0, UIInterfaceOrientation.landscapeRight), (1, .landscapeLeft)] {
            gravity(x)
            try await waitUntil { scene.effectiveGeometry.interfaceOrientation == target && player.transitionCoordinator == nil }
            XCTAssertEqual(player.supportedInterfaceOrientations, .landscape)
        }
        gravity(0, -1)
        gravity(0, 0, 1)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(scene.effectiveGeometry.interfaceOrientation, .landscapeLeft)

        let menu = UIViewController()
        menu.modalPresentationStyle = .pageSheet
        await withCheckedContinuation { continuation in player.present(menu, animated: true) { continuation.resume() } }
        gravity(-1)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(scene.effectiveGeometry.interfaceOrientation, .landscapeLeft)
        await withCheckedContinuation { continuation in menu.dismiss(animated: true) { continuation.resume() } }
        gravity(-1)
        try await waitUntil { scene.effectiveGeometry.interfaceOrientation == .landscapeRight && player.transitionCoordinator == nil }

        for preference in [PlaybackOrientation.landscapeLeft, .landscapeRight, .portrait, .auto] {
            orientation.updatePreference(preference)
            try await waitUntil { player.transitionCoordinator == nil }
            XCTAssertFalse(player.tracksLandscapeMotion)
            gravity(1)
            gravity(-1)
            if preference != .auto {
                let expected = PlozziOSPlayerOrientation.mask(for: preference)
                try await waitUntil {
                    PlozziOSPlayerOrientation.mask(for: scene.effectiveGeometry.interfaceOrientation) == expected
                }
            }
        }
        orientation.updatePreference(.landscape)
        try await waitUntil { player.tracksLandscapeMotion && player.transitionCoordinator == nil }
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        XCTAssertFalse(player.tracksLandscapeMotion)
        gravity(-1)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await waitUntil { player.tracksLandscapeMotion }
        player.prepareForDismissal()
        XCTAssertFalse(player.tracksLandscapeMotion)
        gravity(1)
        player.tearDown()
        XCTAssertFalse(player.tracksLandscapeMotion)
    }

    func testPhoneBrowsingIsPortraitWhileIPadKeepsAllOrientations() {
        XCTAssertEqual(PlozziOSWindowOrientation.browsingMask(for: .phone), .portrait)
        XCTAssertEqual(PlozziOSWindowOrientation.browsingMask(for: .pad), .all)
    }

    func testPlayerStartsLandscapeAndCanCloseDuringPresentation() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = PlayerOrientationTestWindow(windowScene: scene)
        let anchor = PlozziOSPlayerPresentation<Color>.Anchor()
        let coordinator = PlozziOSPlayerPresentation<Color>.Coordinator()
        let request = PlayerCloseProbe.makeRequest()
        coordinator.anchor = anchor
        coordinator.preference = .landscape
        coordinator.request = request
        coordinator.makeContent = { _, _ in AnyView(Color.blue.ignoresSafeArea()) }
        anchor.view.backgroundColor = .systemBackground
        window.rootViewController = anchor
        window.makeKeyAndVisible()
        defer {
            coordinator.host?.tearDown()
            anchor.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await waitUntil {
            scene.activationState == .foregroundActive && anchor.view.bounds.height > anchor.view.bounds.width
                && anchor.view.layer.presentation() != nil
        }
        window.layoutIfNeeded()
        coordinator.reconcile()
        let player = try XCTUnwrap(coordinator.host)
        XCTAssertTrue(player.orientation.isPlaybackActive)
        XCTAssertTrue(player.orientation.isRotating)
        let underlay = try XCTUnwrap(anchor.view.subviews.first { $0.accessibilityIdentifier == "player-opening-underlay" })
        XCTAssertGreaterThan(underlay.bounds.height, underlay.bounds.width)
        XCTAssertFalse(underlay.isUserInteractionEnabled)
        let deadline = ContinuousClock.now + .seconds(3)
        var frames = 0
        while (player.isBeingPresented || player.view.window == nil), ContinuousClock.now < deadline {
            if player.view.window != nil {
                frames += 1
                XCTAssertGreaterThan(player.view.bounds.width, player.view.bounds.height,
                                     "The player must not appear portrait and rotate after opening.")
                if frames == 1 { player.orientation.close() }
            }
            try await Task.sleep(for: .milliseconds(16))
        }
        XCTAssertGreaterThan(frames, 0)
        XCTAssertEqual(player.supportedInterfaceOrientations, .landscape)
        try await waitUntil { coordinator.host == nil }
        XCTAssertNil(underlay.superview)
        if !UIAccessibility.isReduceMotionEnabled {
            XCTAssertNotNil(player.transitioningDelegate,
                            "An early Close must preserve the landscape slide even before scene geometry catches up.")
        }
        try await waitUntil { scene.effectiveGeometry.interfaceOrientation == .portrait }
    }

    func testAutoRotationReturnsOnlyAutomaticallyExpandedPlaybackToTheGuide() {
        var policy = PlozziOSLiveRotationPolicy()
        XCTAssertEqual(policy.effectivePreference(.auto, isPresented: false, canExpand: true), .auto)
        XCTAssertEqual(policy.interfaceChanged(.landscapeLeft, preference: .auto,
                                              isPresented: false, canExpand: true), .expand)
        XCTAssertEqual(policy.interfaceChanged(.portrait, preference: .auto,
                                              isPresented: true, canExpand: false), .returnToGuide)
        XCTAssertFalse(policy.automaticallyExpanded)
        XCTAssertNil(policy.interfaceChanged(.portrait, preference: .auto,
                                             isPresented: true, canExpand: false),
                     "Manually opened fullscreen stays fullscreen when rotated upright.")
    }

    func testClosingSidewaysWaitsForPhysicalUprightNotForcedPortrait() {
        var policy = PlozziOSLiveRotationPolicy()
        policy.closed(interface: .landscapeLeft, device: .landscapeRight)
        XCTAssertEqual(policy.effectivePreference(.auto, isPresented: false, canExpand: true), .portrait)
        XCTAssertNil(policy.interfaceChanged(.portrait, preference: .auto, isPresented: false, canExpand: true))
        policy.deviceChanged(.landscapeLeft)
        XCTAssertTrue(policy.awaitsUpright)
        XCTAssertNil(policy.interfaceChanged(.landscapeRight, preference: .auto, isPresented: false, canExpand: true))
        policy.deviceChanged(.portrait)
        XCTAssertFalse(policy.awaitsUpright)
        XCTAssertEqual(policy.interfaceChanged(.landscapeRight, preference: .auto,
                                              isPresented: false, canExpand: true), .expand)
    }

    func testUnavailablePreviewAndFixedPreferencesNeverAutoExpand() {
        var policy = PlozziOSLiveRotationPolicy()
        policy.deviceChanged(.landscapeLeft)
        XCTAssertFalse(policy.automaticallyExpanded, "Physical motion alone must not bypass system rotation lock.")
        XCTAssertEqual(policy.effectivePreference(.auto, isPresented: false, canExpand: false), .portrait)
        XCTAssertNil(policy.interfaceChanged(.landscapeLeft, preference: .auto, isPresented: false, canExpand: false))
        for preference in [PlaybackOrientation.portrait, .landscape, .landscapeLeft, .landscapeRight] {
            XCTAssertEqual(policy.effectivePreference(preference, isPresented: false, canExpand: true), .portrait)
            XCTAssertNil(policy.interfaceChanged(.landscapeLeft, preference: preference, isPresented: false, canExpand: true))
            XCTAssertEqual(policy.effectivePreference(preference, isPresented: true, canExpand: true), preference)
        }
    }

    func testPlayerCoverUsesItsPreferenceBeforePlaybackStarts() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = PlayerOrientationTestWindow(windowScene: scene)
        let anchor = PlozziOSPlayerPresentation<Color>.Anchor()
        let coordinator = PlozziOSPlayerPresentation<Color>.Coordinator()
        coordinator.anchor = anchor
        coordinator.preference = .landscape
        coordinator.makeContent = { _, _ in AnyView(Color.black) }
        window.rootViewController = anchor
        window.makeKeyAndVisible()
        defer {
            coordinator.host?.tearDown()
            anchor.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await waitUntil { scene.activationState == .foregroundActive }

        for preference in [PlaybackOrientation.portrait, .landscape, .landscapeLeft, .landscapeRight] {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
            try await waitUntil { scene.effectiveGeometry.interfaceOrientation == .portrait }
            coordinator.preference = preference
            coordinator.request = PlayerCloseProbe.makeRequest()
            coordinator.reconcile()
            try await waitUntil { coordinator.host?.orientation.isAvailable == true }
            let player = try XCTUnwrap(coordinator.host)
            XCTAssertEqual(player.orientation.isRotating, preference != .portrait)
            try await waitUntil { player.transitionCoordinator == nil }
            XCTAssertTrue(player.orientation.isPlaybackActive)
            XCTAssertEqual(player.supportedInterfaceOrientations, PlozziOSPlayerOrientation.mask(for: preference))
            try await waitUntil {
                guard let current = PlozziOSPlayerOrientation.mask(for: scene.effectiveGeometry.interfaceOrientation)
                else { return false }
                return !PlozziOSPlayerOrientation.mask(for: preference).intersection(current).isEmpty
            }
            try await waitUntil { !player.orientation.isRotating }
            XCTAssertEqual(player.view.bounds.size, window.bounds.size)
            player.orientation.close()
            try await waitUntil { coordinator.host == nil && anchor.presentedViewController == nil }
            try await waitUntil { scene.effectiveGeometry.interfaceOrientation == .portrait }
        }
    }

    func testPhoneChoosesVersionsBeforeApplyingPlaybackOrientation() {
        let versions: [MediaVersion] = [
            .init(id: "hd", width: 1920, height: 1080), .init(id: "uhd", width: 3840, height: 2160)
        ]
        func request(_ versions: [MediaVersion]) -> PlozziOSPlaybackRequest {
            .init(
                item: .init(id: "versions", title: "Versions", kind: .movie, versions: versions),
                startPosition: 0, versionPreferences: VersionPreferenceStore(namespace: "versions-fixture")
            )
        }
        func opens(_ request: PlozziOSPlaybackRequest, _ mode: PlaybackVersionSelectionMode? = .askEveryTime) -> Bool {
            PlozziOSPlayerOrientation.opensForVersionChoice(request, versionSelectionMode: mode)
        }
        let multiple = request(versions)
        XCTAssertTrue(opens(multiple))
        XCTAssertTrue(opens(multiple, nil))
        XCTAssertFalse(opens(multiple, .automatic))
        XCTAssertFalse(opens(multiple, .serverOrder))
        XCTAssertTrue(opens(request([])), "An unknown inventory may still need a choice.")
        XCTAssertFalse(opens(request(Array(versions.prefix(1)))))
    }

    func testPrePlayPreferenceUpdatesDoNotActivateRotation() {
        let orientation = PlozziOSPlayerOrientation(preference: .landscape, isPlaybackActive: false)
        orientation.updateAvailability(true)
        XCTAssertEqual(orientation.requestedMask, .portrait)
        XCTAssertEqual(orientation.supportedMask, .portrait)
        orientation.updatePreference(.portrait)
        XCTAssertEqual(orientation.supportedMask, .portrait)
        orientation.beginPlayback()
        XCTAssertEqual(orientation.supportedMask, .portrait)
    }

    func testVersionChoiceTemporarilyOverridesAutomaticAndFixedPlayback() {
        for preference in PlaybackOrientation.allCases {
            let orientation = PlozziOSPlayerOrientation(preference: preference)
            orientation.updateAvailability(true)
            orientation.beginVersionChoice()
            XCTAssertEqual(orientation.supportedMask, .portrait)
            orientation.beginPlayback()
            XCTAssertEqual(orientation.supportedMask, PlozziOSPlayerOrientation.mask(for: preference))
        }
    }

    func testLandscapePlayerKeepsOrientationWhileNativeAudioMenuIsOpen() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = PlayerOrientationTestWindow(windowScene: scene)
        let anchor = UIViewController()
        window.rootViewController = anchor
        window.makeKeyAndVisible()
        let orientation = PlozziOSPlayerOrientation(preference: .landscape, isPlaybackActive: false)
        let options = TrackMenuBuilder.audioOptions(
            tracks: [
                .init(id: 1, kind: .audio, displayTitle: "French (France)", language: "fr-FR",
                      codec: "eac3", channels: 6, isAtmos: true),
                .init(id: 2, kind: .audio, displayTitle: "Français Audiodescription", language: "fr-FR",
                      codec: "eac3", channels: 2),
                .init(id: 3, kind: .audio, displayTitle: "English", language: "en",
                      codec: "eac3", channels: 6, isAtmos: true)
            ], selectedID: 1, preferred: [], locale: .init(identifier: "fr")
        )
        let player = PlozziOSOrientationHostingController(
            rootView: AnyView(PlayerAudioMenuButton(
                options: options, onSelect: { _ in }, onPresentationChange: { _ in }
            )), orientation: orientation
        )
        defer {
            player.tearDown()
            anchor.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        try await waitUntil { scene.effectiveGeometry.interfaceOrientation == .portrait }
        await withCheckedContinuation { continuation in
            anchor.present(player, animated: true) { continuation.resume() }
        }
        orientation.beginPlayback()
        try await waitUntil { scene.effectiveGeometry.interfaceOrientation.isLandscape }
        func audioButton(in view: UIView) -> PlayerOptionsMenuControl? {
            if let button = view as? PlayerOptionsMenuControl { return button }
            return view.subviews.lazy.compactMap { audioButton(in: $0) }.first
        }
        let button = try XCTUnwrap(audioButton(in: player.view))
        let interaction = try XCTUnwrap(button.contextMenuInteraction)
        defer { interaction.dismissMenu() }
        for _ in 0..<2 {
            button.performPrimaryAction()
            try await waitUntil { button.presentedMenu != nil && player.presentedViewController != nil }
            for _ in 0..<20 {
                XCTAssertEqual(player.supportedInterfaceOrientations, .landscape,
                               "A native menu must not relax the player's landscape preference.")
                XCTAssertEqual(PlozziOSWindowOrientation.supportedOrientations(for: window), .landscape)
                XCTAssertTrue(scene.effectiveGeometry.interfaceOrientation.isLandscape)
                XCTAssertNotNil(button.presentedMenu)
                try await Task.sleep(for: .milliseconds(50))
            }
            interaction.dismissMenu()
            try await waitUntil { button.presentedMenu == nil && player.presentedViewController == nil }
            XCTAssertEqual(player.supportedInterfaceOrientations, .landscape)
        }
    }

    func testPlaybackWaitsForNativePrePlaySheetDismissal() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = PlayerOrientationTestWindow(windowScene: scene)
        let anchor = UIViewController()
        let player = PlozziOSOrientationHostingController(
            rootView: AnyView(Color.black),
            orientation: PlozziOSPlayerOrientation(preference: .landscape, isPlaybackActive: false)
        )
        window.rootViewController = anchor
        window.makeKeyAndVisible()
        defer {
            player.tearDown()
            anchor.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await waitUntil { scene.activationState == .foregroundActive }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        try await waitUntil { scene.effectiveGeometry.interfaceOrientation == .portrait }
        await withCheckedContinuation { continuation in
            anchor.present(player, animated: true) { continuation.resume() }
        }
        try await waitUntil { player.orientation.isAvailable }
        try await waitUntil { player.transitionCoordinator == nil }
        let picker = PortraitPrePlayController(rootView: Color.gray)
        picker.modalPresentationStyle = .pageSheet
        await withCheckedContinuation { continuation in
            player.present(picker, animated: true) { continuation.resume() }
        }

        player.orientation.beginPlayback()
        XCTAssertTrue(player.orientation.isRotating)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(scene.effectiveGeometry.interfaceOrientation, .portrait)
        XCTAssertFalse(player.orientation.hasGeometryRequestFailed)
        XCTAssertEqual(player.orientation.supportedMask, .landscape)
        XCTAssertEqual(player.supportedInterfaceOrientations, [.portrait, .landscape])
        await withCheckedContinuation { continuation in
            picker.dismiss(animated: true) { continuation.resume() }
        }
        try await waitUntil(diagnostics: { self.orientationState(player, window, scene) }) {
            scene.effectiveGeometry.interfaceOrientation.isLandscape && !player.orientation.isRotating
        }
        XCTAssertFalse(player.orientation.hasGeometryRequestFailed)
    }

    func testGeometryRejectionRetriesAreBoundedAndStaleFailuresAreIgnored() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = PlayerOrientationTestWindow(windowScene: scene)
        let anchor = UIViewController()
        window.rootViewController = anchor
        window.makeKeyAndVisible()
        defer {
            (anchor.presentedViewController as? PlozziOSOrientationHostingController)?.tearDown()
            anchor.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await waitUntil { scene.activationState == .foregroundActive }
        for rejectsPermanently in [false, true] {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
            try await waitUntil { scene.effectiveGeometry.interfaceOrientation == .portrait }
            var requests = 0
            var reportedOrientation = UIInterfaceOrientation.portrait
            var delayedFailure: (@MainActor (Error) -> Void)?
            let orientation = PlozziOSPlayerOrientation(preference: .landscape, isPlaybackActive: false)
            let player = PlozziOSOrientationHostingController(
                rootView: AnyView(Color.black), orientation: orientation,
                currentInterfaceOrientation: { _ in reportedOrientation },
                requestGeometry: { _, _, onError in
                    requests += 1
                    delayedFailure = onError
                    if requests == 1 || rejectsPermanently {
                        onError(NSError(domain: "orientation-test", code: 101))
                    } else {
                        reportedOrientation = .landscapeRight
                    }
                }
            )
            await withCheckedContinuation { continuation in
                anchor.present(player, animated: true) { continuation.resume() }
            }
            orientation.beginPlayback()
            if rejectsPermanently {
                try await waitUntil { requests == 3 && orientation.hasGeometryRequestFailed }
                try await waitUntil { !orientation.isRotating }
                try await Task.sleep(for: .milliseconds(350))
                XCTAssertEqual(requests, 3, "Rejected geometry must not create an unbounded retry loop.")
                XCTAssertEqual(orientation.supportedMask, .landscape)
            } else {
                try await waitUntil {
                    reportedOrientation.isLandscape && !orientation.hasGeometryRequestFailed
                }
                XCTAssertEqual(requests, 2)
            }
            player.tearDown()
            orientation.clearGeometryFailure()
            delayedFailure?(NSError(domain: "stale-orientation-test", code: 101))
            XCTAssertFalse(orientation.hasGeometryRequestFailed, "A dismissed host must ignore late failures.")
            await withCheckedContinuation { continuation in
                player.dismiss(animated: false) { continuation.resume() }
            }
        }
    }

    func testLiveExpansionRotatesAndCollapseRestoresWithoutRecreatingContent() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = PlayerOrientationTestWindow(windowScene: scene)
        let probe = LiveOrientationProbe()
        let host = UIHostingController(rootView: LiveOrientationFixture(probe: probe))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await waitUntil { probe.appearances == 1 && scene.activationState == .foregroundActive }

        for (preference, guideMask, playerMask) in [
            (PlaybackOrientation.landscape, UIInterfaceOrientationMask.portrait, UIInterfaceOrientationMask.landscape),
            (.landscapeLeft, .portrait, .landscapeRight),
            (.landscapeRight, .portrait, .landscapeLeft),
            (.portrait, .portrait, .portrait)
        ] {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: guideMask))
            try await waitUntil {
                guard let mask = PlozziOSPlayerOrientation.mask(for: scene.effectiveGeometry.interfaceOrientation)
                else { return false }
                return !guideMask.intersection(mask).isEmpty
            }
            let preceding = scene.effectiveGeometry.interfaceOrientation
            host.rootView = LiveOrientationFixture(probe: probe, expanded: true, preference: preference)
            try await waitUntil(diagnostics: { self.orientationState(host, window, scene) }) {
                guard let mask = PlozziOSPlayerOrientation.mask(for: scene.effectiveGeometry.interfaceOrientation)
                else { return false }
                return PlozziOSWindowOrientation.supportedOrientations(for: window) == playerMask
                    && !playerMask.intersection(mask).isEmpty
            }
            XCTAssertNil(host.presentedViewController, "Live playback must remain in place, not open a second player.")
            XCTAssertEqual(probe.appearances, 1)
            XCTAssertEqual(probe.attachments, 1)
            XCTAssertEqual(probe.disappearances, 0)

            if preference == .landscape {
                let owner = try XCTUnwrap(PlozziOSWindowOrientation.owner(for: window))
                try await waitUntil { owner.tracksLandscapeMotion && owner.transitionCoordinator == nil }
                for (x, target) in [(-1.0, UIInterfaceOrientation.landscapeRight), (1, .landscapeLeft)] {
                    owner.receiveLandscapeGravity(x: x, y: 0, z: 0)
                    owner.receiveLandscapeGravity(x: x, y: 0, z: 0)
                    try await waitUntil {
                        scene.effectiveGeometry.interfaceOrientation == target && owner.transitionCoordinator == nil
                    }
                    XCTAssertEqual(probe.appearances, 1)
                    XCTAssertEqual(probe.attachments, 1)
                }
            }

            host.rootView = LiveOrientationFixture(probe: probe, expanded: false, preference: preference)
            try await waitUntil {
                PlozziOSWindowOrientation.supportedOrientations(for: window) == .portrait
                    && scene.effectiveGeometry.interfaceOrientation == preceding
            }
            XCTAssertEqual(probe.appearances, 1)
            XCTAssertEqual(probe.attachments, 1)
            XCTAssertEqual(probe.disappearances, 0)
        }
    }

    func testLiveAutoAndPreferenceChangesUseTheExistingContent() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = PlayerOrientationTestWindow(windowScene: scene)
        let probe = LiveOrientationProbe()
        let host = UIHostingController(rootView: LiveOrientationFixture(probe: probe, expanded: true, preference: .auto))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await waitUntil {
            probe.appearances == 1
                && PlozziOSWindowOrientation.supportedOrientations(for: window) == .all
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        try await waitUntil { scene.effectiveGeometry.interfaceOrientation == .portrait }
        XCTAssertEqual(PlozziOSWindowOrientation.supportedOrientations(for: window), .all)

        host.rootView = LiveOrientationFixture(probe: probe, expanded: true, preference: .landscape)
        try await waitUntil(diagnostics: { self.orientationState(host, window, scene) }) {
            PlozziOSWindowOrientation.supportedOrientations(for: window) == .landscape
                && scene.effectiveGeometry.interfaceOrientation.isLandscape
        }
        host.rootView = LiveOrientationFixture(probe: probe, expanded: true, preference: .auto)
        try await waitUntil { PlozziOSWindowOrientation.supportedOrientations(for: window) == .all }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        try await waitUntil { scene.effectiveGeometry.interfaceOrientation == .portrait }
        XCTAssertEqual(probe.appearances, 1)
        XCTAssertEqual(probe.attachments, 1)
        XCTAssertEqual(probe.disappearances, 0)
    }

    func testCoveringEmbeddedLiveOwnerDoesNotReleaseItsOrientation() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = PlayerOrientationTestWindow(windowScene: scene)
        let root = UIViewController()
        let player = PlozziOSOrientationHostingController(
            rootView: AnyView(Color.black), orientation: .init(preference: .landscape),
            ownsWindowOrientation: true
        )
        root.addChild(player)
        root.view.addSubview(player.view)
        player.view.frame = root.view.bounds
        player.didMove(toParent: root)
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            player.tearDown()
            root.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await waitUntil {
            PlozziOSWindowOrientation.supportedOrientations(for: window) == .landscape
                && scene.effectiveGeometry.interfaceOrientation.isLandscape
        }
        let controls = UIHostingController(rootView: Color.gray)
        controls.modalPresentationStyle = .fullScreen
        await withCheckedContinuation { continuation in
            root.present(controls, animated: true) { continuation.resume() }
        }
        XCTAssertNil(player.view.window, "The native cover must have completed the embedded owner's disappearance.")
        XCTAssertTrue(player.orientation.host === player)
        XCTAssertEqual(PlozziOSWindowOrientation.supportedOrientations(for: window), .landscape)

        player.willMove(toParent: nil)
        player.view.removeFromSuperview()
        player.removeFromParent()
        player.tearDown()
        XCTAssertEqual(PlozziOSWindowOrientation.supportedOrientations(for: window), .portrait)
        await withCheckedContinuation { continuation in
            controls.dismiss(animated: true) { continuation.resume() }
        }
        XCTAssertNil(player.orientation.host)
        XCTAssertEqual(PlozziOSWindowOrientation.supportedOrientations(for: window), .portrait)
    }

    func testWindowOwnershipIsIsolatedAndOldOwnersCannotReleaseReplacements() {
        let window = UIWindow()
        let otherWindow = UIWindow()
        let old = PlozziOSOrientationHostingController(
            rootView: AnyView(Color.clear), orientation: .init(preference: .portrait), ownsWindowOrientation: true
        )
        let replacement = PlozziOSOrientationHostingController(
            rootView: AnyView(Color.clear), orientation: .init(preference: .landscape), ownsWindowOrientation: true
        )
        old.orientation.updateAvailability(true)
        replacement.orientation.updateAvailability(true)
        PlozziOSWindowOrientation.acquire(old, for: window)
        XCTAssertEqual(PlozziOSWindowOrientation.supportedOrientations(for: window), .portrait)
        let browsingMask = PlozziOSWindowOrientation.browsingMask(for: UIDevice.current.userInterfaceIdiom)
        XCTAssertEqual(PlozziOSWindowOrientation.supportedOrientations(for: otherWindow), browsingMask)
        PlozziOSWindowOrientation.acquire(replacement, for: window)
        XCTAssertFalse(PlozziOSWindowOrientation.release(old, for: window))
        XCTAssertEqual(PlozziOSWindowOrientation.supportedOrientations(for: window), .landscape)
        XCTAssertTrue(PlozziOSWindowOrientation.release(replacement, for: window))
        XCTAssertEqual(PlozziOSWindowOrientation.supportedOrientations(for: window), browsingMask)
        XCTAssertEqual(PlozziOSWindowOrientation.supportedOrientations(for: nil), .all)
    }

    func testOldControllerTeardownPreservesReplacementHost() {
        let orientation = PlozziOSPlayerOrientation(preference: .portrait)
        let old = PlozziOSOrientationHostingController(rootView: AnyView(Color.clear), orientation: orientation)
        let replacement = PlozziOSOrientationHostingController(rootView: AnyView(Color.clear), orientation: orientation)
        old.tearDown()
        XCTAssertTrue(orientation.host === replacement)
        replacement.tearDown()
        XCTAssertNil(orientation.host)
    }

    private func orientationState(_ host: UIViewController, _ window: UIWindow, _ scene: UIWindowScene) -> String {
        func describe(_ controller: UIViewController) -> String {
            let state = (controller as? PlozziOSOrientationHostingController).map {
                "available=\($0.orientation.isAvailable) mask=\($0.orientation.supportedMask.rawValue) failed=\($0.orientation.hasGeometryRequestFailed) window=\($0.view.window != nil)"
            } ?? ""
            return "\(type(of: controller)) [\(state)] children: \(controller.children.map(describe))"
        }
        return "window=\(window.bounds) screen=\(window.screen.bounds) scene=\(scene.effectiveGeometry.interfaceOrientation.rawValue) mask=\(PlozziOSWindowOrientation.supportedOrientations(for: window).rawValue) applicationMask=\(UIApplication.shared.supportedInterfaceOrientations(for: window).rawValue) rootMask=\(host.supportedInterfaceOrientations.rawValue) \(describe(host))"
    }

    private func waitUntil(
        diagnostics: () -> String = { "" }, _ condition: () -> Bool,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), "The native orientation/lifecycle transition did not complete. \(diagnostics())", file: file, line: line)
    }

    func testCloseDismissesOwnedControllerWithoutAnotherPresenterUpdate() async throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = PlayerOrientationTestWindow(windowScene: scene)
        let anchor = PlozziOSPlayerPresentation<Color>.Anchor()
        let coordinator = PlozziOSPlayerPresentation<Color>.Coordinator()
        var request: PlozziOSPlaybackRequest? = PlayerCloseProbe.makeRequest()
        var disappearances = 0
        coordinator.anchor = anchor
        coordinator.request = request
        coordinator.makeContent = { _, _ in AnyView(Color.black.onDisappear { disappearances += 1 }) }
        coordinator.clearRequest = { id in
            if request?.id == id { request = nil }
        }
        window.rootViewController = anchor
        window.makeKeyAndVisible()
        defer {
            anchor.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        coordinator.reconcile()
        try await Task.sleep(for: .milliseconds(500))
        let player = try XCTUnwrap(coordinator.host)
        XCTAssertTrue(anchor.presentedViewController === player)
        player.orientation.close()
        XCTAssertNil(request, "The parent's request is cleared.")
        let deadline = ContinuousClock.now + .seconds(2)
        while (coordinator.host != nil || disappearances < 1), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(16))
        }
        XCTAssertNil(coordinator.host, "Close must dismiss UIKit without waiting for an offscreen SwiftUI update.")
        XCTAssertNil(anchor.presentedViewController)
        XCTAssertNil(player.orientation.host)
        XCTAssertEqual(disappearances, 1, "Dismissal must run the player's cleanup lifecycle.")
        guard coordinator.host == nil else { return }

        request = PlayerCloseProbe.makeRequest()
        coordinator.request = request
        coordinator.reconcile()
        try await Task.sleep(for: .milliseconds(500))
        let replacement = try XCTUnwrap(coordinator.host)
        let replacementID = request?.id
        player.orientation.close()
        XCTAssertEqual(request?.id, replacementID)
        XCTAssertTrue(coordinator.host === replacement, "A stale X must not dismiss the replacement player.")
        replacement.orientation.close()
        let replacementDeadline = ContinuousClock.now + .seconds(2)
        while (coordinator.host != nil || disappearances < 2), ContinuousClock.now < replacementDeadline {
            try await Task.sleep(for: .milliseconds(16))
        }
        XCTAssertNil(coordinator.host)
        XCTAssertEqual(disappearances, 2)
    }

    func testDismissalRevealsPortraitBrowsingWithoutAnotherRotation() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = PlayerOrientationTestWindow(windowScene: scene)
        let anchor = PlozziOSPlayerPresentation<Color>.Anchor()
        let coordinator = PlozziOSPlayerPresentation<Color>.Coordinator()
        coordinator.anchor = anchor
        coordinator.makeContent = { _, _ in AnyView(Color.blue.ignoresSafeArea()) }
        anchor.view.backgroundColor = .systemBackground
        window.rootViewController = anchor
        window.makeKeyAndVisible()
        defer {
            coordinator.host?.tearDown()
            anchor.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await waitUntil { scene.activationState == .foregroundActive }

        for target in [UIInterfaceOrientation.portrait, .landscapeLeft, .landscapeRight] {
            try await waitUntil { anchor.view.layer.presentation() != nil && anchor.view.window === window }
            var scope: String? = "original"
            coordinator.browsingIdentity = { scope }
            coordinator.preference = target == .portrait ? .portrait : .landscape
            coordinator.request = PlayerCloseProbe.makeRequest()
            coordinator.reconcile()
            try await waitUntil { coordinator.host?.orientation.isAvailable == true }
            let player = try XCTUnwrap(coordinator.host)
            try await waitUntil { player.transitionCoordinator == nil }
            player.orientation.beginPlayback()
            let mask = try XCTUnwrap(PlozziOSPlayerOrientation.mask(for: target))
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
            try await waitUntil { scene.effectiveGeometry.interfaceOrientation == target && player.transitionCoordinator == nil }

            let browsingSize = CGSize(
                width: min(window.bounds.width, window.bounds.height),
                height: max(window.bounds.width, window.bounds.height)
            )
            let frame = coordinator.returnFrame
            let revokesAccess = target == .landscapeRight
            if revokesAccess { scope = nil }
            var verticalBarExit = false
            #if canImport(SwiftUI, _version: 8.0.85)
            if #available(iOS 27.1, *) {
                verticalBarExit = target.isLandscape && !UIAccessibility.isReduceMotionEnabled
                    && window.traitCollection.verticalBarEdge != .unspecified
            }
            #endif
            player.orientation.close()
            if verticalBarExit {
                XCTAssertNotNil(frame)
                XCTAssertNotNil(transitionSnapshot(in: window), "Freeze controls before camera clearance changes.")
            }
            XCTAssertEqual(player.modalTransitionStyle,
                           target.isLandscape && UIAccessibility.isReduceMotionEnabled ? .crossDissolve : .coverVertical)
            if target.isLandscape, !UIAccessibility.isReduceMotionEnabled {
                XCTAssertNotNil(player.transitioningDelegate, "Landscape exits must retain a visible slide.")
            }
            XCTAssertEqual(PlozziOSWindowOrientation.supportedOrientations(for: window), .portrait,
                           "The incoming browsing screen must not inherit the outgoing player's landscape policy.")
            XCTAssertTrue(player.orientation.host === player, "Keep the presentation owner alive through UIKit dismissal.")
            let dismissalDeadline = ContinuousClock.now + .seconds(2)
            var browsingFrames = 0
            var slideFrames: [CGRect] = []
            while player.view.window != nil, ContinuousClock.now < dismissalDeadline {
                if anchor.view.window != nil {
                    browsingFrames += 1
                    if verticalBarExit, let frame {
                        if revokesAccess {
                            XCTAssertNil(frame.superview, "Never replay another authorization scope's browsing frame.")
                        } else {
                            XCTAssertTrue(frame.superview === anchor.view.superview)
                            XCTAssertEqual(frame.frame, anchor.view.frame)
                            XCTAssertTrue(frame.accessibilityElementsHidden)
                        }
                    }
                    XCTAssertEqual(window.bounds.size, browsingSize)
                    XCTAssertEqual(anchor.view.bounds.size, browsingSize,
                                   "Browsing must already be portrait when the exit first reveals it.")
                    XCTAssertEqual(anchor.view.layer.presentation()?.affineTransform() ?? anchor.view.transform, .identity,
                                   "Browsing must not visibly rotate during the exit.")
                }
                if let snapshot = transitionSnapshot(in: window) {
                    if anchor.view.window == nil {
                        XCTAssertEqual(snapshot.convert(snapshot.bounds, to: player.view), player.view.bounds,
                                       "Cover the player before UIKit rotates its window.")
                    } else {
                        let layer = snapshot.layer.presentation() ?? snapshot.layer
                        slideFrames.append(layer.convert(layer.bounds, to: window.layer.presentation() ?? window.layer))
                    }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertGreaterThan(browsingFrames, 0)
            if target.isLandscape, !UIAccessibility.isReduceMotionEnabled {
                XCTAssertGreaterThan(slideFrames.count, 2)
                for frame in slideFrames {
                    XCTAssertEqual(frame.width, browsingSize.width, accuracy: 1)
                    XCTAssertEqual(frame.height, browsingSize.height, accuracy: 1)
                    XCTAssertEqual(frame.minY, 0, accuracy: 1)
                }
                let positions = slideFrames.map(\.minX)
                XCTAssertGreaterThan((positions.max() ?? 0) - (positions.min() ?? 0), browsingSize.width / 2)
            }
            try await waitUntil { coordinator.host == nil && anchor.presentedViewController == nil }
            try await waitUntil { frame?.superview == nil }
            XCTAssertNil(player.orientation.host)
            XCTAssertEqual(PlozziOSWindowOrientation.supportedOrientations(for: window), .portrait)
            try await waitUntil { scene.effectiveGeometry.interfaceOrientation == .portrait }
        }
    }

    private func transitionSnapshot(in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == "player-transition-snapshot" { return view }
        return view.subviews.lazy.compactMap { self.transitionSnapshot(in: $0) }.first
    }

    func testCloseDoesNotDependOnPresentingViewUpdatesAndAllowsReopening() async throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let probe = PlayerCloseProbe()
        let host = UIHostingController(rootView: PlayerCloseFixture(probe: probe))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            host.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while (probe.appearances == 0 || host.presentedViewController != nil || probe.orientation?.host != nil),
              ContinuousClock.now < deadline {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
        }
        XCTAssertGreaterThan(probe.appearances, 0, "The real UIKit cover must have appeared.")
        XCTAssertNil(probe.request, "Close must clear the request.")
        XCTAssertNil(host.presentedViewController, "An early close must not be lost during the presentation animation.")
        XCTAssertNil(probe.orientation?.host, "Close must release the player's presentation owner.")
        guard host.presentedViewController == nil, probe.orientation?.host == nil else { return }

        let oldOrientation = probe.orientation
        probe.closesOnAppear = false
        probe.request = PlayerCloseProbe.makeRequest()
        host.rootView = PlayerCloseFixture(probe: probe, generation: 1)
        let reopenDeadline = ContinuousClock.now + .seconds(3)
        while (host.presentedViewController == nil || probe.appearances < 2), ContinuousClock.now < reopenDeadline {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
        }
        XCTAssertNotNil(host.presentedViewController, "Closing must not prevent another player from opening.")
        XCTAssertEqual(probe.appearances, 2)
        try await Task.sleep(for: .milliseconds(400))
        let reopenedRequest = probe.request?.id
        oldOrientation?.close()
        XCTAssertEqual(probe.request?.id, reopenedRequest, "An old close action must not clear a newer player.")
        XCTAssertNotNil(host.presentedViewController)
        probe.orientation?.close()
        let closeDeadline = ContinuousClock.now + .seconds(3)
        while host.presentedViewController != nil, ContinuousClock.now < closeDeadline {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
        }
        XCTAssertNil(host.presentedViewController)
    }

    func testPreferencesAndCurrentOrientationMasksAreDifferent() {
        XCTAssertEqual(PlozziOSPlayerOrientation.mask(for: .auto), .all)
        XCTAssertEqual(PlozziOSPlayerOrientation.mask(for: PlaybackOrientation.landscape), .landscape)
        XCTAssertEqual(PlozziOSPlayerOrientation.mask(for: PlaybackOrientation.portrait), .portrait)
        for orientation in [UIInterfaceOrientation.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight] {
            let mask = PlozziOSPlayerOrientation.mask(for: orientation)
            XCTAssertEqual(mask?.rawValue, 1 << orientation.rawValue)
        }

        XCTAssertNil(PlozziOSPlayerOrientation.mask(for: UIInterfaceOrientation.unknown))
    }

    func testIPadsAndWindowedPresentationsStayAutomatic() {
        let screen = CGSize(width: 1024, height: 1366)
        XCTAssertTrue(PlozziOSPlayerOrientation.supportsPreference(
            idiom: .phone, windowSize: screen, screenSize: screen, choosingVersion: true
        ))
        XCTAssertFalse(PlozziOSPlayerOrientation.supportsPreference(
            idiom: .pad, windowSize: screen, screenSize: screen, choosingVersion: true
        ))
        XCTAssertFalse(PlozziOSPlayerOrientation.supportsPreference(
            idiom: .phone, windowSize: CGSize(width: 500, height: 1366), screenSize: screen, choosingVersion: true
        ))
        XCTAssertFalse(PlozziOSPlayerOrientation.supportsPreference(
            idiom: .pad, windowSize: screen, screenSize: screen
        ))
        XCTAssertFalse(PlozziOSPlayerOrientation.supportsPreference(
            idiom: .pad, windowSize: CGSize(width: 500, height: 1366), screenSize: screen
        ))
        XCTAssertFalse(PlozziOSPlayerOrientation.supportsPreference(
            idiom: .phone, windowSize: CGSize(width: 500, height: 1366), screenSize: screen
        ))
        XCTAssertFalse(PlozziOSPlayerOrientation.supportsPreference(
            idiom: .phone,
            windowSize: CGSize(width: 1366, height: 1024), screenSize: screen
        ))
        XCTAssertFalse(PlozziOSPlayerOrientation.supportsPreference(
            idiom: .phone, windowSize: screen, screenSize: screen
        ))
        let compact = CGSize(width: 402, height: 874)
        XCTAssertTrue(PlozziOSPlayerOrientation.supportsPreference(
            idiom: .phone, windowSize: compact, screenSize: compact
        ))
        XCTAssertTrue(PlozziOSPlayerOrientation.supportsPreference(
            idiom: .phone, windowSize: CGSize(width: compact.height, height: compact.width), screenSize: compact
        ))
        XCTAssertEqual(PlozziOSWindowOrientation.browsingMask(for: .phone, windowSize: screen), .all)
        XCTAssertEqual(PlozziOSWindowOrientation.browsingMask(for: .phone, windowSize: compact), .portrait)
        XCTAssertEqual(PlozziOSWindowOrientation.browsingMask(
            for: .phone, windowSize: CGSize(width: 599, height: 900)
        ), .portrait)
        XCTAssertEqual(PlozziOSWindowOrientation.browsingMask(
            for: .phone, windowSize: CGSize(width: 900, height: 600)
        ), .all)
    }

    func testWindowedModeSuspendsPreferenceButGeometryFailureDoesNotAbandonIt() {
        let orientation = PlozziOSPlayerOrientation(preference: .landscape)
        XCTAssertEqual(orientation.supportedMask, .all)
        orientation.updateAvailability(true)
        XCTAssertEqual(orientation.supportedMask, .landscape)
        orientation.updateAvailability(false)
        XCTAssertEqual(orientation.supportedMask, .all)
        XCTAssertEqual(orientation.preference, .landscape)
        orientation.updateAvailability(true)
        orientation.geometryRequestFailed(NSError(domain: "orientation-test", code: 1))
        XCTAssertEqual(orientation.supportedMask, .landscape)
        XCTAssertEqual(orientation.preference, .landscape)
        XCTAssertTrue(orientation.hasGeometryRequestFailed)
        orientation.clearGeometryFailure()
        XCTAssertFalse(orientation.hasGeometryRequestFailed)
        XCTAssertFalse(PlozziOSPlayerOrientation(preference: .landscape).hasGeometryRequestFailed)
    }

    func testDismissalPreservesSystemPolicyWhenPhonePreferenceIsUnavailable() {
        let orientation = PlozziOSPlayerOrientation(preference: .landscape)
        let host = PlozziOSOrientationHostingController(rootView: AnyView(Color.black), orientation: orientation)
        defer { host.tearDown() }
        host.prepareForDismissal()
        XCTAssertEqual(host.supportedInterfaceOrientations, .all)
        XCTAssertEqual(host.modalTransitionStyle, .coverVertical)
        XCTAssertTrue(orientation.host === host)
    }

    func testHostingControllerReleasesOrientationOwnershipOnTeardown() {
        let orientation = PlozziOSPlayerOrientation(preference: .portrait)
        let host = PlozziOSOrientationHostingController(rootView: AnyView(Color.black), orientation: orientation)
        orientation.updateAvailability(true)
        XCTAssertTrue(orientation.host === host)
        XCTAssertEqual(host.supportedInterfaceOrientations, .portrait)
        host.tearDown()
        XCTAssertNil(orientation.host)
    }
}

private final class PortraitPrePlayController: UIHostingController<Color> {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
}

@MainActor
private final class LiveOrientationProbe {
    var appearances = 0
    var attachments = 0
    var disappearances = 0
}

private struct LiveOrientationFixture: View {
    let probe: LiveOrientationProbe
    var expanded = false
    var preference: PlaybackOrientation = .landscape

    var body: some View {
        Color.black
            .background(PlayerCloseAttachment { probe.attachments += 1 })
            .onAppear { probe.appearances += 1 }
            .onDisappear { probe.disappearances += 1 }
            .plozziOSLivePlayerOrientation(isPresented: expanded, orientation: preference)
    }
}

@MainActor
private final class PlayerCloseProbe {
    var request: PlozziOSPlaybackRequest? = makeRequest()
    var orientation: PlozziOSPlayerOrientation?
    var appearances = 0
    var closesOnAppear = true

    static func makeRequest() -> PlozziOSPlaybackRequest {
        .init(
            item: .init(id: "close-fixture", title: "Fixture", kind: .movie),
            startPosition: 0, versionPreferences: VersionPreferenceStore(namespace: "close-fixture")
        )
    }
}

private struct PlayerCloseFixture: View {
    let probe: PlayerCloseProbe
    var generation = 0

    var body: some View {
        Text("Presenter \(generation)")
            .plozziOSPlayerCover(item: Binding(
                get: { probe.request }, set: { probe.request = $0 }
            ), orientation: .auto, versionSelectionMode: .automatic) { _, orientation in
                Color.black
                    .background(PlayerCloseAttachment {
                        probe.orientation = orientation
                        probe.appearances += 1
                        if probe.closesOnAppear { orientation.close() }
                    })
            }
    }
}

private struct PlayerCloseAttachment: UIViewRepresentable {
    let attached: () -> Void

    func makeUIView(context: Context) -> AttachmentView {
        let view = AttachmentView()
        view.attached = attached
        return view
    }

    func updateUIView(_ view: AttachmentView, context: Context) {}

    final class AttachmentView: UIView {
        var attached: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, let attached else { return }
            self.attached = nil
            attached()
        }
    }
}

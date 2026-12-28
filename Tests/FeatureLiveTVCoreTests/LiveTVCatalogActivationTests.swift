import CoreModels
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVCatalogActivationTests: XCTestCase {
    func testVisibleGuideStartsItsPendingRequestWhenStorageReopens() {
        func launch(storageAvailable: Bool) -> LiveTVCatalogActivation {
            .init(isActive: true, hasBeenActive: true, preloadsCatalog: false,
                  isAuthorized: true, storageAvailable: storageAvailable)
        }
        XCTAssertFalse(launch(storageAvailable: false).loadsCatalog)
        XCTAssertEqual(launch(storageAvailable: false).taskID(reloadRequest: 0), -1)
        XCTAssertEqual(launch(storageAvailable: true).taskID(reloadRequest: 0), 0)
    }

    func testOpeningJoinsHiddenPreload() {
        let hidden = activation(active: false)
        let open = activation(active: true, visited: true)
        XCTAssertTrue(hidden.loadsCatalog)
        XCTAssertEqual(hidden.taskID(reloadRequest: 7), 7)
        XCTAssertEqual(open.taskID(reloadRequest: 7), 7)
    }

    func testPreloadDoesNotRestartAfterFirstVisitAndReentryLoads() {
        let hidden = activation(active: false, visited: true)
        XCTAssertFalse(hidden.loadsCatalog)
        XCTAssertEqual(hidden.taskID(reloadRequest: 7), -1)
        XCTAssertEqual(activation(active: true, visited: true).taskID(reloadRequest: 7), 7)
    }

    func testAuthorizationLossCancelsCatalogTask() {
        XCTAssertEqual(activation(active: false, authorized: false).taskID(reloadRequest: 7), -1)
        XCTAssertEqual(activation(active: true, authorized: false).taskID(reloadRequest: 7), -1)
    }

    func testNonPreloadingShellsIncludingIOSOnlyLoadWhileVisible() {
        XCTAssertFalse(activation(active: false, preloads: false).loadsCatalog)
        XCTAssertTrue(activation(active: true, preloads: false).loadsCatalog)
    }

    func testRetainedDestinationMountsForVisitOrCompletedPreload() {
        XCTAssertFalse(LiveTVCatalogActivation.mountsDestination(isActive: false, hasAppeared: false))
        XCTAssertTrue(LiveTVCatalogActivation.mountsDestination(isActive: true, hasAppeared: false))
        XCTAssertTrue(LiveTVCatalogActivation.mountsDestination(isActive: false, hasAppeared: true))
        XCTAssertTrue(LiveTVCatalogActivation.shouldPreload(preloads: true, hasAppeared: false))
        XCTAssertFalse(LiveTVCatalogActivation.shouldPreload(preloads: false, hasAppeared: false))
        XCTAssertFalse(LiveTVCatalogActivation.shouldPreload(preloads: true, hasAppeared: true))
    }

    func testConnectionWarmupRespectsActivationLifecyclePlaybackPolicyAndSourceLoad() {
        // Hidden preload before first visit warms once sources are loaded and playback is allowed.
        XCTAssertTrue(LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: activation(active: false, visited: false, preloads: true),
            allowsPlayback: true, isBackground: false,
            hasLoadedSources: true, sourceApplicationFailed: false
        ))
        // Leaving Live TV on tvOS (visited == true, active == false, preloads == true) must NOT re-warm.
        XCTAssertFalse(LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: activation(active: false, visited: true, preloads: true),
            allowsPlayback: true, isBackground: false,
            hasLoadedSources: true, sourceApplicationFailed: false
        ))
        // iOS Wi-Fi-only cellular restriction (allowsPlayback == false) must block warmup.
        XCTAssertFalse(LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: activation(active: true, visited: true, preloads: false),
            allowsPlayback: false, isBackground: false,
            hasLoadedSources: true, sourceApplicationFailed: false
        ))
        // Background scenePhase must block warmup.
        XCTAssertFalse(LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: activation(active: true, visited: true, preloads: true),
            allowsPlayback: true, isBackground: true,
            hasLoadedSources: true, sourceApplicationFailed: false
        ))
        // Unloaded or failed source configuration must fail closed (never warm before disabled/suppressed sources are known).
        XCTAssertFalse(LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: activation(active: true, visited: false, preloads: false),
            allowsPlayback: true, isBackground: false,
            hasLoadedSources: false, sourceApplicationFailed: false
        ))
        XCTAssertFalse(LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: activation(active: true, visited: false, preloads: false),
            allowsPlayback: true, isBackground: false,
            hasLoadedSources: true, hasAppliedSources: false, sourceApplicationFailed: false
        ))
        XCTAssertFalse(LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: activation(active: true, visited: false, preloads: false),
            allowsPlayback: true, isBackground: false,
            hasLoadedSources: true, sourceApplicationFailed: true
        ))
    }

    private func activation(
        active: Bool, visited: Bool = false, preloads: Bool = true, authorized: Bool = true
    ) -> LiveTVCatalogActivation {
        .init(isActive: active, hasBeenActive: visited, preloadsCatalog: preloads, isAuthorized: authorized)
    }
}

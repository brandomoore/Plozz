#if canImport(AVFoundation)
import CoreModels
import XCTest
@testable import FeaturePlayback

@MainActor
final class LiveTVDisplayModeTests: XCTestCase {
    private func mode(
        _ range: SourceDynamicRange?, _ rate: Double?, hasPicture: Bool = true, menuIsFiftyHertz: Bool = false,
        currentMode: LiveTVDisplayMode = .menu
    ) -> LiveTVDisplayMode? {
        LiveTVDisplayModePolicy.mode(
            range: range, frameRate: rate, hasPicture: hasPicture, menuIsFiftyHertz: menuIsFiftyHertz,
            currentMode: currentMode)
    }

    func testSDRChannelsOnlySwitchWhenTheMenuRunsAtTheOtherRate() {
        for rate in [25, 50] as [Double] {
            XCTAssertEqual(mode(.sdr, rate), .sdr50, "\(rate)")
            XCTAssertEqual(mode(.sdr, rate, menuIsFiftyHertz: true), .menu, "\(rate)")
        }
        for rate in [23.976, 24, 29.97, 30, 59.94, 60] {
            XCTAssertEqual(mode(.sdr, rate), .menu, "\(rate)")
            XCTAssertEqual(mode(.sdr, rate, menuIsFiftyHertz: true), .sdr60, "\(rate)")
        }
    }

    func testHDRChannelsSwitchAtTheirOwnFrameRateFamily() {
        XCTAssertEqual(mode(.hdr10, 50), .hdr(.hdr10, refreshRate: 50))
        XCTAssertEqual(mode(.hlg, 25), .hdr(.hlg, refreshRate: 50))
        XCTAssertEqual(mode(.dolbyVision, 59.94), .hdr(.dolbyVision, refreshRate: 60))
        XCTAssertEqual(mode(.hdr10, 60, menuIsFiftyHertz: true), .hdr(.hdr10, refreshRate: 60))
    }

    func testAnHDRChannelWithoutAFrameRateSwitchesOnceItsPictureIsUp() {
        for rate in [nil, 0] as [Double?] {
            XCTAssertNil(mode(.hdr10, rate, hasPicture: false), "The rate may still arrive")
            XCTAssertEqual(mode(.hdr10, rate), .hdr(.hdr10, refreshRate: 60))
            XCTAssertNil(mode(.sdr, rate), "An SDR channel keeps the current mode")
        }
        XCTAssertNil(mode(nil, 50))
    }

    func testTheMenuRateIsReadOnlyWhileTheMenuFormatIsShowing() {
        var screen = 50
        var written: [LiveTVDisplayMode] = []
        let controller = LiveTVDisplayModeController(write: { written.append($0); return true }, refreshRate: { screen })
        XCTAssertNil(controller.change(range: .sdr, frameRate: 50, hasPicture: true), "The menu already runs at 50 Hz")
        let sixty = controller.change(range: .sdr, frameRate: 60, hasPicture: true)
        XCTAssertEqual(sixty, .sdr60)
        controller.apply(.sdr60)
        screen = 60 // The TV now shows the requested mode, not the menu's.
        XCTAssertNil(controller.change(range: .sdr, frameRate: 60, hasPicture: true), "No second switch for the next 60 fps channel")
        XCTAssertEqual(controller.change(range: .sdr, frameRate: 50, hasPicture: true), .menu)
        controller.reset()
        XCTAssertEqual(written, [.sdr60, .menu])
    }

    func testAskingForAModeDoesNotSwitchTheTVByItself() {
        var written: [LiveTVDisplayMode] = []
        let controller = LiveTVDisplayModeController(write: { written.append($0); return true }, refreshRate: { 60 })
        XCTAssertEqual(controller.change(range: .hdr10, frameRate: 50, hasPicture: true), .hdr(.hdr10, refreshRate: 50))
        XCTAssertEqual(written, [], "The fade reaches black first")
        XCTAssertEqual(controller.mode, .menu)
    }

    func testEachKindOfSwitchFollowsItsOwnFadeSetting() {
        for hdr in [false, true] {
            for frameRate in [false, true] {
                let settings = PlaybackSettings(fadeOnDynamicRangeChange: hdr, fadeOnFrameRateChange: frameRate)
                let transition = LiveChannelDisplayTransition()
                XCTAssertEqual(transition.beginModeSwitch(from: .sdr, to: .sdr, settings: settings) != nil, frameRate)
                XCTAssertEqual(transition.veil.isVeiled, frameRate)
                XCTAssertEqual(transition.beginModeSwitch(from: .sdr, to: .hdr10, settings: settings) != nil, hdr)
                XCTAssertEqual(transition.veil.isVeiled, hdr)
                XCTAssertEqual(transition.beginModeSwitch(from: .hdr10, to: .sdr, settings: settings) != nil, hdr)
                transition.reset()
            }
        }
    }

    func testWithoutMatchContentAModeSwitchNeverHidesThePicture() {
        let transition = LiveChannelDisplayTransition(displayCanSwitchMode: { false })
        XCTAssertNil(transition.beginModeSwitch(from: .sdr, to: .hdr10, settings: .default))
        XCTAssertFalse(transition.veil.isVeiled)
    }

    /// The real veil timings: black first, then the switch, then the picture returns after the TV has settled.
    func testAModeSwitchWaitsForBlackAndTheSettleSignalBringsThePictureBack() async throws {
        let transition = LiveChannelDisplayTransition(
            veil: .init(configuration: .init(minVeil: 0.01, veilFade: 0.01)))
        let token = try XCTUnwrap(transition.beginModeSwitch(from: .sdr, to: .hdr10, settings: .default))
        transition.displayDidSettle() // An earlier switch's signal must not lift this fade.
        XCTAssertTrue(transition.veil.isVeiled)
        let ready = await transition.preparePlayback(token)
        XCTAssertTrue(ready)
        XCTAssertTrue(transition.veil.isVeiled)
        transition.displayDidSettle()
        for _ in 0..<200 where transition.veil.isVeiled { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(transition.veil.isVeiled)
    }

    func testAChannelChangeDuringTheFadeCancelsTheSwitch() async throws {
        let transition = LiveChannelDisplayTransition(veil: .init(configuration: .init(veilFade: 0.01)))
        let token = try XCTUnwrap(transition.beginModeSwitch(from: .sdr, to: .hdr10, settings: .default))
        _ = transition.beginPlayback(isFullscreen: false, changesSource: true, range: .hdr10, settings: .default)
        let ready = await transition.preparePlayback(token)
        XCTAssertFalse(ready)
        XCTAssertFalse(transition.veil.isVeiled)
    }

    func testSDRChannelWithoutFrameRateAndRadioExitHDRBackToMenu() {
        for rate in [nil, 0] as [Double?] {
            XCTAssertNil(mode(.sdr, rate, hasPicture: false, currentMode: .hdr(.hdr10, refreshRate: 60)))
            XCTAssertEqual(mode(.sdr, rate, hasPicture: true, currentMode: .hdr(.hdr10, refreshRate: 60)), .menu)
            XCTAssertNil(mode(.sdr, rate, hasPicture: true, currentMode: .sdr50))
            XCTAssertNil(mode(.sdr, rate, hasPicture: true, currentMode: .menu))
        }

        var written: [LiveTVDisplayMode] = []
        let controller = LiveTVDisplayModeController(write: { written.append($0); return true }, refreshRate: { 60 })
        controller.apply(.hdr(.dolbyVision, refreshRate: 60))
        XCTAssertEqual(controller.change(range: .sdr, frameRate: nil, hasPicture: true), .menu)
        XCTAssertEqual(controller.change(range: nil, frameRate: nil, hasPicture: false, isAudioOnly: true), .menu)
        controller.apply(.menu)
        XCTAssertNil(controller.change(range: nil, frameRate: nil, hasPicture: false, isAudioOnly: true))
        controller.apply(.sdr50)
        XCTAssertEqual(controller.change(range: nil, frameRate: nil, hasPicture: false, isAudioOnly: true), .menu)
        controller.apply(.menu)
        controller.apply(.sdr60)
        XCTAssertEqual(controller.change(range: nil, frameRate: nil, hasPicture: false, isAudioOnly: true), .menu)
        XCTAssertEqual(written, [.hdr(.dolbyVision, refreshRate: 60), .menu, .sdr50, .menu, .sdr60])
    }

    func testLeavingFullscreenOrEnteringMultiviewResetsHDRAndFiftyHertzDisplayMode() {
        var written: [LiveTVDisplayMode] = []
        let controller = LiveTVDisplayModeController(write: { written.append($0); return true }, refreshRate: { 60 })

        let hdr50 = controller.reconcile(
            isExpanded: true, isActive: true, isAuthorized: true, isMultiview: false,
            range: .hdr10, frameRate: 50, hasPicture: true
        )
        XCTAssertEqual(hdr50, .hdr(.hdr10, refreshRate: 50))
        controller.apply(.hdr(.hdr10, refreshRate: 50))

        XCTAssertNil(controller.reconcile(
            isExpanded: false, isActive: true, isAuthorized: true, isMultiview: false,
            range: .hdr10, frameRate: 50, hasPicture: true
        ))
        XCTAssertEqual(controller.mode, .menu)

        let sdr50 = controller.reconcile(
            isExpanded: true, isActive: true, isAuthorized: true, isMultiview: false,
            range: .sdr, frameRate: 50, hasPicture: true
        )
        XCTAssertEqual(sdr50, .sdr50)
        controller.apply(.sdr50)

        XCTAssertNil(controller.reconcile(
            isExpanded: true, isActive: true, isAuthorized: true, isMultiview: true,
            range: .sdr, frameRate: 50, hasPicture: true
        ))
        XCTAssertEqual(controller.mode, .menu)

        controller.apply(.hdr(.dolbyVision, refreshRate: 60))
        XCTAssertNil(controller.reconcile(
            isExpanded: true, isActive: false, isAuthorized: true, isMultiview: false,
            range: .dolbyVision, frameRate: 60, hasPicture: true
        ))
        XCTAssertEqual(controller.mode, .menu)

        controller.apply(.sdr50)
        XCTAssertNil(controller.reconcile(
            isExpanded: true, isActive: true, isAuthorized: false, isMultiview: false,
            range: .sdr, frameRate: 50, hasPicture: true
        ))
        XCTAssertEqual(controller.mode, .menu)

        XCTAssertEqual(written, [
            .hdr(.hdr10, refreshRate: 50), .menu,
            .sdr50, .menu,
            .hdr(.dolbyVision, refreshRate: 60), .menu,
            .sdr50, .menu
        ])
    }

    func testDelayedResetDoesNotClobberVODCriteriaAndNilWindowDoesNotCommitMode() {
        final class SpyDisplayManager: LiveTVDisplayManagerTarget {
            var preferredCriteriaObject: AnyObject?
        }

        var currentManager: SpyDisplayManager?
        let controller = LiveTVDisplayModeController(
            manager: { currentManager },
            criteria: { mode in mode == .menu ? nil : NSObject() },
            refreshRate: { 60 }
        )

        controller.apply(.hdr(.hdr10, refreshRate: 50))
        XCTAssertEqual(controller.mode, .menu, "A failed write with no window must not commit the mode.")

        let manager = SpyDisplayManager()
        currentManager = manager
        controller.apply(.hdr(.hdr10, refreshRate: 50))
        XCTAssertEqual(controller.mode, .hdr(.hdr10, refreshRate: 50))
        let liveCriteria = manager.preferredCriteriaObject
        XCTAssertNotNil(liveCriteria)

        let vodCriteria = NSObject()
        manager.preferredCriteriaObject = vodCriteria
        controller.reset()
        XCTAssertEqual(controller.mode, .menu)
        XCTAssertTrue(manager.preferredCriteriaObject === vodCriteria, "Delayed Live TV reset must not clear VOD criteria.")

        controller.apply(.sdr50)
        XCTAssertEqual(controller.mode, .sdr50)
        let secondLiveCriteria = manager.preferredCriteriaObject
        XCTAssertNotNil(secondLiveCriteria)
        currentManager = nil
        controller.reset()
        XCTAssertEqual(controller.mode, .menu)
        XCTAssertNil(manager.preferredCriteriaObject, "Reset must still clear Live TV's own criteria even if key window is nil.")
    }
}
#endif

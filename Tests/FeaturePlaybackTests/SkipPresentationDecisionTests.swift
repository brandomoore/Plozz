import XCTest
@testable import CoreModels

final class SkipPresentationDecisionTests: XCTestCase {
    private typealias D = SkipPresentationDecision

    // MARK: Grace-window seek landing

    func testGraceSeekOffersManualButtonWithoutStealingFocus() {
        let action = D.action(
            skipMode: .autoInstant, wasSeekEntered: true,
            presentingButton: false, focusIsSurface: true,
            isScrubbing: false, autoDelayDeadlineReached: false)
        XCTAssertEqual(action, .presentManual(stealFocus: false))
    }

    func testGraceSeekSuppressedWhenSkipOff() {
        XCTAssertEqual(
            D.action(skipMode: .off, wasSeekEntered: true, presentingButton: true,
                     focusIsSurface: true, isScrubbing: false, autoDelayDeadlineReached: false),
            .tearDownIfPresenting)
        XCTAssertEqual(
            D.action(skipMode: .off, wasSeekEntered: true, presentingButton: false,
                     focusIsSurface: true, isScrubbing: false, autoDelayDeadlineReached: false),
            .none)
    }

    func testGraceSeekDefersWhileScrubbingOrOffSurface() {
        XCTAssertEqual(
            D.action(skipMode: .on, wasSeekEntered: true, presentingButton: false,
                     focusIsSurface: true, isScrubbing: true, autoDelayDeadlineReached: false),
            .none)
        XCTAssertEqual(
            D.action(skipMode: .on, wasSeekEntered: true, presentingButton: false,
                     focusIsSurface: false, isScrubbing: false, autoDelayDeadlineReached: false),
            .none)
    }

    // MARK: Natural entry per mode

    func testOffTearsDownButton() {
        XCTAssertEqual(
            D.action(skipMode: .off, wasSeekEntered: false, presentingButton: true,
                     focusIsSurface: true, isScrubbing: false, autoDelayDeadlineReached: false),
            .tearDownIfPresenting)
    }

    func testOnPresentsManualStealingFocus() {
        XCTAssertEqual(
            D.action(skipMode: .on, wasSeekEntered: false, presentingButton: false,
                     focusIsSurface: true, isScrubbing: false, autoDelayDeadlineReached: false),
            .presentManual(stealFocus: true))
        XCTAssertEqual(
            D.action(skipMode: .on, wasSeekEntered: false, presentingButton: true,
                     focusIsSurface: true, isScrubbing: false, autoDelayDeadlineReached: false),
            .none)
    }

    func testAutoInstantSkipsUnlessScrubbing() {
        XCTAssertEqual(
            D.action(skipMode: .autoInstant, wasSeekEntered: false, presentingButton: false,
                     focusIsSurface: true, isScrubbing: false, autoDelayDeadlineReached: false),
            .autoInstant)
        XCTAssertEqual(
            D.action(skipMode: .autoInstant, wasSeekEntered: false, presentingButton: false,
                     focusIsSurface: true, isScrubbing: true, autoDelayDeadlineReached: false),
            .none)
    }

    func testAutoDelayArmsThenFiresAtDeadline() {
        XCTAssertEqual(
            D.action(skipMode: .autoDelay, wasSeekEntered: false, presentingButton: false,
                     focusIsSurface: true, isScrubbing: false, autoDelayDeadlineReached: false),
            .beginAutoDelay)
        XCTAssertEqual(
            D.action(skipMode: .autoDelay, wasSeekEntered: false, presentingButton: true,
                     focusIsSurface: true, isScrubbing: false, autoDelayDeadlineReached: true),
            .fireAutoDelay)
        XCTAssertEqual(
            D.action(skipMode: .autoDelay, wasSeekEntered: false, presentingButton: true,
                     focusIsSurface: true, isScrubbing: true, autoDelayDeadlineReached: true),
            .none)
        XCTAssertEqual(
            D.action(skipMode: .autoDelay, wasSeekEntered: false, presentingButton: true,
                     focusIsSurface: true, isScrubbing: false, autoDelayDeadlineReached: false),
            .none)
    }

    func testAutoDelayDefersArmingOffSurface() {
        XCTAssertEqual(
            D.action(skipMode: .autoDelay, wasSeekEntered: false, presentingButton: false,
                     focusIsSurface: false, isScrubbing: false, autoDelayDeadlineReached: false),
            .none)
    }
}

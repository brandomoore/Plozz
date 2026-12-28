#if canImport(AVFoundation)
import XCTest

@testable import FeaturePlayback

/// Pins the scrub gesture state machine that historically broke silently on a
/// TV: an axis lock that let a vertical drift move the head, a pause-to-seek gate
/// that leaked a seek, a flick misread as a landing (seek + rebuffer churn), or a
/// multi-swipe traversal that reset its momentum on each swipe. All pure, so the
/// whole gesture is driven here without UIKit.
final class ScrubGestureInterpreterTests: XCTestCase {

    private func makeInterpreter() -> ScrubGestureInterpreter {
        ScrubGestureInterpreter(axisDeadZone: 18, speedSmoothing: 0.25, flickCommitThreshold: 1000)
    }

    // MARK: Axis lock + dead-zone

    func testFastBrushCannotStartOrCommitASeek() {
        var g = makeInterpreter()
        for x in [-89.0, 89.0] {
            g.begin()
            XCTAssertEqual(g.changed(translationX: x, translationY: 2, velocityX: 3_000,
                                     isScrubbing: false, seekWithoutPausing: true, isPaused: false, elapsed: 0.150),
                           .pendingHorizontal)
            XCTAssertEqual(g.axis, .undecided)
            XCTAssertEqual(g.ended(gestureEnded: true, velocityX: 3_000, isScrubbing: false), .none)
        }
    }

    func testClearSwipeStartsOnCrossingAndKeepsTravelInBothDirections() {
        for sign in [-1.0, 1.0] {
            var g = makeInterpreter()
            g.begin()
            _ = g.changed(translationX: sign * 30, translationY: 0, velocityX: 100,
                          isScrubbing: false, seekWithoutPausing: true, isPaused: false, elapsed: 0.040)
            XCTAssertEqual(g.changed(translationX: sign * 90, translationY: 60, velocityX: 100,
                                     isScrubbing: false, seekWithoutPausing: true, isPaused: false),
                           .advance(deltaPoints: sign * 72, smoothedSpeed: 25,
                                    beginScrub: true, continueTraversal: false))
            XCTAssertEqual(g.ended(gestureEnded: true, velocityX: 0, isScrubbing: true), .commit)
        }
    }

    func testFastBrushCannotSeekOnLiftOrAfterResting() {
        var g = makeInterpreter()
        for (x, duration) in [(-333.0, 0.030), (-177, 0.015), (-60, 0.045)] {
            g.begin()
            XCTAssertEqual(g.changed(translationX: x, translationY: 0, velocityX: -2_200,
                                     isScrubbing: false, seekWithoutPausing: true, isPaused: false,
                                     elapsed: duration), .pendingHorizontal)
            XCTAssertEqual(g.changed(translationX: x - 4, translationY: 0, velocityX: 0,
                                     isScrubbing: false, seekWithoutPausing: true, isPaused: false,
                                     elapsed: 0.210), .pendingHorizontal)
            XCTAssertEqual(g.ended(gestureEnded: true, velocityX: 0, isScrubbing: false), .none)
        }
    }

    func testEarlyBrushThatDoublesBackCannotConfirmByReturningToItsPeak() {
        var g = makeInterpreter()
        g.begin()
        for x in [150.0, 100, 150, -160, 150] {
            XCTAssertEqual(g.changed(translationX: x, translationY: 2, velocityX: 0,
                                     isScrubbing: false, seekWithoutPausing: true, isPaused: false,
                                     elapsed: 0.020), .pendingHorizontal)
        }
        XCTAssertEqual(g.ended(gestureEnded: true, velocityX: 0, isScrubbing: false), .none)
    }

    func testEarlySwipeConfirmsAtFiftyMillisecondsAndKeepsAccumulatedTravel() {
        for sign in [-1.0, 1.0] {
            var g = makeInterpreter()
            g.begin()
            XCTAssertEqual(g.changed(translationX: sign * 110, translationY: 0, velocityX: 0,
                                     isScrubbing: false, seekWithoutPausing: true, isPaused: false,
                                     elapsed: 0.049), .pendingHorizontal)
            XCTAssertEqual(g.changed(translationX: sign * 128, translationY: 0, velocityX: 0,
                                     isScrubbing: false, seekWithoutPausing: true, isPaused: false,
                                     elapsed: 0.001),
                           .advance(deltaPoints: sign * 110, smoothedSpeed: 0,
                                    beginScrub: true, continueTraversal: false))
        }
    }

    func testShortSwipeStillWorksWhenContinuingAFlick() {
        var g = makeInterpreter()
        g.begin()
        XCTAssertEqual(g.changed(translationX: 90, translationY: 0, velocityX: 0,
                                 isScrubbing: false, seekWithoutPausing: true, isPaused: false, elapsed: 0.050),
                       .advance(deltaPoints: 72, smoothedSpeed: 0, beginScrub: true, continueTraversal: false))
        XCTAssertEqual(g.ended(gestureEnded: true, velocityX: 1_500, isScrubbing: true), .bridgeCommit)
        g.begin()
        XCTAssertEqual(g.changed(translationX: -25, translationY: 0, velocityX: 0,
                                 isScrubbing: true, seekWithoutPausing: true, isPaused: false),
                       .advance(deltaPoints: -7, smoothedSpeed: 0, beginScrub: false, continueTraversal: true))
    }

    func testBelowDeadZoneIsIgnoredAndLeavesAxisUndecided() {
        var g = makeInterpreter()
        g.begin()
        let outcome = g.changed(translationX: 10, translationY: 4, velocityX: 0,
                                isScrubbing: false, seekWithoutPausing: true, isPaused: true)
        XCTAssertEqual(outcome, .ignore)
        XCTAssertEqual(g.axis, .undecided)
    }

    func testHorizontalPastDeadZoneKeepsTheTravelBeyondTheDeadZone() {
        var g = makeInterpreter()
        g.begin()
        // The threshold consumes 18 points, not the whole first delivered sample.
        let outcome = g.changed(translationX: 20, translationY: 3, velocityX: 800,
                                isScrubbing: false, seekWithoutPausing: true, isPaused: true)
        guard case let .advance(delta, smoothed, beginScrub, continueTraversal) = outcome else {
            return XCTFail("expected advance, got \(outcome)")
        }
        XCTAssertEqual(delta, 2, accuracy: 0.0001)
        XCTAssertTrue(beginScrub)
        XCTAssertFalse(continueTraversal)
        // Fresh scrub resets smoothing to 0 first, then EMA: 800 * 0.25 = 200.
        XCTAssertEqual(smoothed, 200, accuracy: 0.0001)
        XCTAssertEqual(g.axis, .horizontal)
    }

    func testVerticalDownEntersControlBarAndLocksVertical() {
        var g = makeInterpreter()
        g.begin()
        let outcome = g.changed(translationX: 3, translationY: 90, velocityX: 0,
                                isScrubbing: false, seekWithoutPausing: true, isPaused: true)
        XCTAssertEqual(outcome, .enterControlBar)
        XCTAssertEqual(g.axis, .verticalIgnored)
        // Subsequent samples in the same gesture do nothing (locked vertical).
        let next = g.changed(translationX: 90, translationY: 70, velocityX: 500,
                             isScrubbing: false, seekWithoutPausing: true, isPaused: true)
        XCTAssertEqual(next, .ignore)
    }

    func testCoalescedInitialTravelIsNotDiscardedInEitherDirection() {
        for x in [178.719, 333.251, 764.738, 1501.275, -178.719, -1501.275] {
            var gesture = makeInterpreter()
            gesture.begin()
            let outcome = gesture.changed(
                translationX: x, translationY: 0, velocityX: 0,
                isScrubbing: false, seekWithoutPausing: true, isPaused: true
            )
            guard case let .advance(delta, _, began, _) = outcome else {
                return XCTFail("Expected captured horizontal travel to advance the scrubber.")
            }
            XCTAssertTrue(began)
            XCTAssertEqual(delta, x - (x < 0 ? -18 : 18), accuracy: 0.001)
            let next = gesture.changed(
                translationX: x + 10, translationY: 0, velocityX: 0,
                isScrubbing: true, seekWithoutPausing: true, isPaused: true
            )
            guard case let .advance(nextDelta, _, _, _) = next else {
                return XCTFail("Expected incremental movement after the initial sample.")
            }
            XCTAssertEqual(nextDelta, 10, accuracy: 0.001)
        }
    }

    func testVerticalUpMovesUpAndLocksVertical() {
        var g = makeInterpreter()
        g.begin()
        let outcome = g.changed(translationX: 3, translationY: -60, velocityX: 0,
                                isScrubbing: false, seekWithoutPausing: true, isPaused: true)
        XCTAssertEqual(outcome, .moveUp)
        XCTAssertEqual(g.axis, .verticalIgnored)
        let next = g.changed(translationX: 90, translationY: -70, velocityX: 500,
                             isScrubbing: false, seekWithoutPausing: true, isPaused: true)
        XCTAssertEqual(next, .ignore)
    }

    func testVerticalNavigationDoesNotRequirePausing() {
        for (translationY, expected) in [(90.0, ScrubGestureInterpreter.PanOutcome.enterControlBar),
                                         (-60.0, .moveUp)] {
            var g = makeInterpreter()
            g.begin()
            XCTAssertEqual(
                g.changed(translationX: 3, translationY: translationY, velocityX: 0,
                          isScrubbing: false, seekWithoutPausing: false, isPaused: false),
                expected)
            XCTAssertEqual(g.ended(gestureEnded: true, velocityX: 0, isScrubbing: false), .none)
        }
    }

    // MARK: Vertical navigation distance

    func testRightSwipeWhoseFirstSampleLeansDownStillScrubs() {
        // The pan's first delivered sample can catch the thumb rolling downward
        // before it travels right. Locking there opened Info and the rest of the
        // swipe moved focus to Cast; it must wait and then scrub.
        for (firstX, firstY) in [(8.0, 20.0), (2.0, 19.0), (12.0, 50.0)] {
            var g = makeInterpreter()
            g.begin()
            XCTAssertEqual(
                g.changed(translationX: firstX, translationY: firstY, velocityX: 600,
                          isScrubbing: false, seekWithoutPausing: true, isPaused: true),
                .ignore)
            XCTAssertEqual(g.axis, .undecided)
            let outcome = g.changed(translationX: 60, translationY: firstY + 6, velocityX: 1500,
                                    isScrubbing: false, seekWithoutPausing: true, isPaused: true)
            guard case let .advance(delta, _, beginScrub, _) = outcome else {
                return XCTFail("expected advance after (\(firstX), \(firstY)), got \(outcome)")
            }
            XCTAssertEqual(delta, 42, accuracy: 0.0001)
            XCTAssertTrue(beginScrub)
            XCTAssertEqual(g.axis, .horizontal)
        }
    }

    func testCoalescedRightFlickWithDownwardFirstSampleScrubsOnLift() {
        var g = makeInterpreter()
        g.begin()
        XCTAssertEqual(
            g.changed(translationX: 6, translationY: 24, velocityX: 0,
                      isScrubbing: false, seekWithoutPausing: true, isPaused: true),
            .ignore)
        // The lift is the only other sample a coalesced flick delivers.
        let lift = g.changed(translationX: 260, translationY: 30, velocityX: 1200,
                             isScrubbing: false, seekWithoutPausing: true, isPaused: true)
        guard case let .advance(delta, _, beginScrub, _) = lift else {
            return XCTFail("expected advance, got \(lift)")
        }
        XCTAssertEqual(delta, 242, accuracy: 0.0001)
        XCTAssertTrue(beginScrub)
    }

    func testDownRequiresMoreTravelThanUpEvenWithPauseToSeek() {
        for (distance, expected) in [(90.0, ScrubGestureInterpreter.PanOutcome.enterControlBar),
                                     (-54.0, .moveUp)] {
            var g = makeInterpreter()
            g.begin()
            for y in [distance / 2, distance * 0.99] {
                XCTAssertEqual(
                    g.changed(translationX: 2, translationY: y, velocityX: 0,
                              isScrubbing: false, seekWithoutPausing: false, isPaused: false),
                    .ignore)
                XCTAssertEqual(g.axis, .undecided)
            }
            XCTAssertEqual(
                g.changed(translationX: 4, translationY: distance, velocityX: 0,
                          isScrubbing: false, seekWithoutPausing: false, isPaused: false),
                expected)
            XCTAssertEqual(g.axis, .verticalIgnored)
        }
    }

    func testSwipeDownWithSidewaysWobbleStillEntersControlBar() {
        var g = makeInterpreter()
        g.begin()
        // Waiting for vertical travel never hands a downward swipe to scrubbing:
        // horizontal still needs at least as much x as y.
        for (x, y) in [(3.0, 30.0), (20.0, 45.0), (25.0, 89.0)] {
            XCTAssertEqual(
                g.changed(translationX: x, translationY: y, velocityX: 300,
                          isScrubbing: false, seekWithoutPausing: true, isPaused: true),
                .ignore)
        }
        XCTAssertEqual(
            g.changed(translationX: 25, translationY: 90, velocityX: 300,
                      isScrubbing: false, seekWithoutPausing: true, isPaused: true),
            .enterControlBar)
    }

    func testDiagonalDownwardRollCanResolveToSeekOrInfoWithoutAnotherSwipe() {
        for direction in [-1.0, 1.0] {
            var g = makeInterpreter()
            g.begin()
            XCTAssertEqual(g.changed(translationX: direction * 80, translationY: 100, velocityX: 500,
                                     isScrubbing: false, seekWithoutPausing: true, isPaused: false), .ignore)
            XCTAssertEqual(g.axis, .undecided)
            XCTAssertEqual(g.changed(translationX: direction * 130, translationY: 105, velocityX: 0,
                                     isScrubbing: false, seekWithoutPausing: true, isPaused: false, elapsed: 0.045),
                           .pendingHorizontal)
            XCTAssertEqual(g.changed(translationX: direction * 160, translationY: 105, velocityX: 0,
                                     isScrubbing: false, seekWithoutPausing: true, isPaused: false),
                           .advance(deltaPoints: direction * 142, smoothedSpeed: 0,
                                    beginScrub: true, continueTraversal: false))
            g.begin()
            XCTAssertEqual(g.changed(translationX: direction * 80, translationY: 100, velocityX: 500,
                                     isScrubbing: false, seekWithoutPausing: false, isPaused: false), .ignore)
            XCTAssertEqual(g.changed(translationX: direction * 80, translationY: 120, velocityX: 0,
                                     isScrubbing: false, seekWithoutPausing: false, isPaused: false), .enterControlBar)
        }
    }

    func testShortVerticalTwitchDoesNothing() {
        var g = makeInterpreter()
        g.begin()
        XCTAssertEqual(
            g.changed(translationX: 2, translationY: 40, velocityX: 0,
                      isScrubbing: false, seekWithoutPausing: true, isPaused: true),
            .ignore)
        XCTAssertEqual(g.ended(gestureEnded: true, velocityX: 0, isScrubbing: false), .none)
    }

    func testAxisLockKeepsScrubbingDespiteVerticalDrift() {
        var g = makeInterpreter()
        g.begin()
        _ = g.changed(translationX: 20, translationY: 0, velocityX: 400,
                      isScrubbing: false, seekWithoutPausing: true, isPaused: true)
        // A later sample drifts more vertically than horizontally, but the axis is
        // already locked horizontal → it must still advance, never bleed vertical.
        let outcome = g.changed(translationX: 25, translationY: 90, velocityX: 400,
                                isScrubbing: true, seekWithoutPausing: true, isPaused: true)
        guard case let .advance(delta, _, beginScrub, _) = outcome else {
            return XCTFail("expected advance, got \(outcome)")
        }
        XCTAssertEqual(delta, 5, accuracy: 0.0001)
        XCTAssertFalse(beginScrub)
    }

    // MARK: Pause-to-seek gate

    func testPauseToSeekGateFlashesAndSuppressesWhilePlaying() {
        var g = makeInterpreter()
        g.begin()
        // seekWithoutPausing off AND playing → horizontal swipe must NOT scrub.
        let outcome = g.changed(translationX: 30, translationY: 2, velocityX: 900,
                                isScrubbing: false, seekWithoutPausing: false, isPaused: false)
        XCTAssertEqual(outcome, .flashAndSuppress)
        XCTAssertEqual(g.axis, .verticalIgnored)
        // Rest of the gesture is suppressed.
        let next = g.changed(translationX: 120, translationY: 2, velocityX: 900,
                             isScrubbing: false, seekWithoutPausing: false, isPaused: false)
        XCTAssertEqual(next, .ignore)
    }

    func testPauseToSeekGateDoesNotFireWhenAlreadyPaused() {
        var g = makeInterpreter()
        g.begin()
        // Paused → scrub engages even with seekWithoutPausing off.
        let outcome = g.changed(translationX: 30, translationY: 2, velocityX: 400,
                                isScrubbing: false, seekWithoutPausing: false, isPaused: true)
        guard case .advance(_, _, let beginScrub, _) = outcome else {
            return XCTFail("expected advance, got \(outcome)")
        }
        XCTAssertTrue(beginScrub)
    }

    // MARK: Velocity smoothing (EMA)

    func testSmoothedSpeedCarriesMomentumAcrossSamples() {
        var g = makeInterpreter()
        g.begin()
        // Begin: reset to 0 then EMA → 1000*0.25 = 250.
        _ = g.changed(translationX: 20, translationY: 0, velocityX: 1000,
                      isScrubbing: false, seekWithoutPausing: true, isPaused: true)
        // Next: 250 + (2000-250)*0.25 = 687.5.
        let outcome = g.changed(translationX: 40, translationY: 0, velocityX: 2000,
                                isScrubbing: true, seekWithoutPausing: true, isPaused: true)
        guard case let .advance(_, smoothed, _, _) = outcome else {
            return XCTFail("expected advance, got \(outcome)")
        }
        XCTAssertEqual(smoothed, 687.5, accuracy: 0.0001)
    }

    func testSmoothingRespondsEquallyAt24And60Hz() {
        func speed(after intervals: [Double]) -> Double {
            var gesture = makeInterpreter()
            gesture.begin()
            var result = 0.0
            for (index, elapsed) in intervals.enumerated() {
                let outcome = gesture.changed(
                    translationX: 20 + Double(index), translationY: 0, velocityX: 2000,
                    isScrubbing: index > 0, seekWithoutPausing: true, isPaused: true,
                    elapsed: elapsed
                )
                if case let .advance(_, speed, _, _) = outcome { result = speed }
            }
            return result
        }
        let sixtyHz = speed(after: Array(repeating: 1.0 / 60.0, count: 10))
        let twentyFourHz = speed(after: Array(repeating: 1.0 / 24.0, count: 4))
        XCTAssertEqual(twentyFourHz, sixtyHz, accuracy: 0.0001)
    }

    func testCoalescedSampleUsesElapsedTimeRatherThanOneFilterStep() {
        var gesture = makeInterpreter()
        gesture.begin()
        let outcome = gesture.changed(
            translationX: 500, translationY: 0, velocityX: 2000,
            isScrubbing: false, seekWithoutPausing: true, isPaused: true,
            elapsed: 0.1
        )
        guard case let .advance(delta, speed, _, _) = outcome else {
            return XCTFail("Expected coalesced input to advance immediately.")
        }
        XCTAssertEqual(delta, 482)
        XCTAssertEqual(speed, 2000 * (1 - pow(0.75, 6)), accuracy: 0.0001)
    }

    // MARK: Multi-swipe traversal continuation

    func testContinueTraversalWhenAlreadyScrubbing() {
        var g = makeInterpreter()
        g.begin()
        // A fresh gesture whose first horizontal sample lands while a prior flick
        // left isScrubbing true → continue the session (no begin), and momentum
        // is preserved (smoothing not reset to 0).
        // Prime some momentum on a first gesture.
        _ = g.changed(translationX: 20, translationY: 0, velocityX: 4000,
                      isScrubbing: false, seekWithoutPausing: true, isPaused: true)
        g.begin()
        let outcome = g.changed(translationX: 30, translationY: 0, velocityX: 0,
                                isScrubbing: true, seekWithoutPausing: true, isPaused: true)
        guard case let .advance(delta, smoothed, beginScrub, continueTraversal) = outcome else {
            return XCTFail("expected advance, got \(outcome)")
        }
        XCTAssertEqual(delta, 12, accuracy: 0.0001)
        XCTAssertTrue(continueTraversal)
        XCTAssertFalse(beginScrub)
        // Momentum from the first gesture (1000) decays but was NOT reset to 0:
        // 1000 + (0-1000)*0.25 = 750.
        XCTAssertEqual(smoothed, 750, accuracy: 0.0001)
    }

    // MARK: Flick vs. deliberate landing on lift

    func testFastFlickLiftBridgesCommit() {
        var g = makeInterpreter()
        g.begin()
        _ = g.changed(translationX: 20, translationY: 0, velocityX: 400,
                      isScrubbing: true, seekWithoutPausing: true, isPaused: true)
        let end = g.ended(gestureEnded: true, velocityX: 1500, isScrubbing: true)
        XCTAssertEqual(end, .bridgeCommit)
        XCTAssertEqual(g.axis, .undecided)
    }

    func testSlowLandingCommitsImmediately() {
        var g = makeInterpreter()
        g.begin()
        _ = g.changed(translationX: 20, translationY: 0, velocityX: 400,
                      isScrubbing: true, seekWithoutPausing: true, isPaused: true)
        let end = g.ended(gestureEnded: true, velocityX: 200, isScrubbing: true)
        XCTAssertEqual(end, .commit)
    }

    func testBriefFlickMustFinishInItsOriginalDirectionUnlessItSlowsDown() {
        func lift(x: Double, y: Double, velocity: Double, elapsed: TimeInterval = 0.015) -> ScrubGestureInterpreter.EndOutcome {
            var g = makeInterpreter()
            g.begin()
            _ = g.changed(translationX: 150, translationY: 5, velocityX: 2500,
                          isScrubbing: false, seekWithoutPausing: true, isPaused: false, elapsed: 0.060)
            _ = g.changed(translationX: x, translationY: y, velocityX: velocity,
                          isScrubbing: true, seekWithoutPausing: true, isPaused: true, elapsed: elapsed)
            return g.ended(gestureEnded: true, velocityX: velocity, isScrubbing: true)
        }
        XCTAssertEqual(lift(x: 250, y: 10, velocity: 5000), .bridgeCommit)
        XCTAssertEqual(lift(x: 120, y: 110, velocity: 2000), .cancel)
        XCTAssertEqual(lift(x: -120, y: 0, velocity: -2000), .cancel)
        XCTAssertEqual(lift(x: 65, y: 0, velocity: -2000), .cancel)
        XCTAssertEqual(lift(x: 65, y: 0, velocity: -100), .commit)
        XCTAssertEqual(lift(x: -120, y: 0, velocity: -2000, elapsed: 0.100), .bridgeCommit)
        XCTAssertEqual(lift(x: 12, y: 0, velocity: 0), .cancel)
    }

    func testCancelledGestureDiscardsPreviewRatherThanBridging() {
        var g = makeInterpreter()
        g.begin()
        _ = g.changed(translationX: 20, translationY: 0, velocityX: 400,
                      isScrubbing: true, seekWithoutPausing: true, isPaused: true)
        let end = g.ended(gestureEnded: false, velocityX: 5000, isScrubbing: true)
        XCTAssertEqual(end, .cancel)
    }

    func testEndWithoutHorizontalScrubIsNoOp() {
        var g = makeInterpreter()
        g.begin()
        // Never locked horizontal → nothing to commit.
        let end = g.ended(gestureEnded: true, velocityX: 5000, isScrubbing: false)
        XCTAssertEqual(end, .none)
    }
}
#endif

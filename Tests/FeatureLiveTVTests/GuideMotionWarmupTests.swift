#if os(tvOS)
import QuartzCore
import XCTest
import FeatureLiveTVCore
@testable import FeatureLiveTV

/// Work that would cost a frame mid-glide waits for the glide (saved listings), or is done ahead while still (spare cells).
@MainActor
final class GuideMotionWarmupTests: XCTestCase {
    func testWaitUntilStoppedReturnsAtOnceWhenStill() async {
        let gate = LiveTVGuideMotionGate()
        await gate.waitUntilStopped()
    }

    func testWaitUntilStoppedResumesWhenTheGlideStopsWithoutTheQuietPeriod() async {
        let gate = LiveTVGuideMotionGate()
        gate.isMoving = true
        let started = CACurrentMediaTime()
        let waiter = Task { @MainActor in
            await gate.waitUntilStopped()
            return CACurrentMediaTime()
        }
        try? await Task.sleep(for: .milliseconds(50))
        gate.isMoving = false
        let resumed = await waiter.value
        // Well under the 0.9 s quiet period `waitUntilStill` holds out for.
        XCTAssertLessThan(resumed - started, 0.6)
    }

    /// The touch guide's list and a dragged timeline row report separately: one stopping keeps the guide moving.
    func testGuideMovesWhileAnyReportedSourceMoves() {
        let gate = LiveTVGuideMotionGate()
        gate.setMoving(true, source: "list")
        gate.setMoving(true, source: "timeline")
        gate.setMoving(false, source: "list")
        XCTAssertTrue(gate.isMoving)
        gate.setMoving(false, source: "timeline")
        XCTAssertFalse(gate.isMoving)
        gate.setMoving(false, source: "timeline")
        XCTAssertFalse(gate.isMoving)
    }

    func testLongestWaitPassingMidGlideReleasesHeldWorkWhenTheGlideStops() async {
        let gate = LiveTVGuideMotionGate(longestWait: .milliseconds(50))
        gate.isMoving = true
        var released = false
        let waiter = Task { @MainActor in
            await gate.waitUntilStill()
            released = true
        }
        try? await Task.sleep(for: .milliseconds(250))
        // The cap has passed, but a glide is on screen: the work must not land on its frames.
        XCTAssertFalse(released)
        let stopped = CACurrentMediaTime()
        gate.isMoving = false
        await waiter.value
        XCTAssertTrue(released)
        // At the stop, without waiting out the quiet period.
        XCTAssertLessThan(CACurrentMediaTime() - stopped, 0.6)
    }

    func testLongestWaitPassingWhileStillReleasesHeldWorkAtOnce() async {
        let gate = LiveTVGuideMotionGate(longestWait: .milliseconds(50))
        gate.isMoving = true
        gate.isMoving = false
        let started = CACurrentMediaTime()
        // Moving again before the quiet period ends keeps the guide un-quiet; then still past the cap.
        gate.isMoving = true
        gate.isMoving = false
        await gate.waitUntilStill()
        XCTAssertLessThan(CACurrentMediaTime() - started, 0.6)
    }

    func testWaitUntilStoppedGivesUpAfterItsOwnCap() async {
        let gate = LiveTVGuideMotionGate(longestStop: .milliseconds(50))
        gate.isMoving = true
        let started = CACurrentMediaTime()
        await gate.waitUntilStopped()
        XCTAssertLessThan(CACurrentMediaTime() - started, 0.6)
        gate.isMoving = false
    }

    func testWaitUntilStillAndStoppedResumePromptlyOnCancellation() async {
        let gate = LiveTVGuideMotionGate(longestWait: .seconds(8), longestStop: .seconds(8))
        gate.isMoving = true
        let started = CACurrentMediaTime()
        let stillTask = Task { @MainActor in await gate.waitUntilStill() }
        let stopTask = Task { @MainActor in await gate.waitUntilStopped() }
        try? await Task.sleep(for: .milliseconds(30))
        stillTask.cancel()
        stopTask.cancel()
        await stillTask.value
        await stopTask.value
        XCTAssertLessThan(CACurrentMediaTime() - started, 1.0)
        gate.isMoving = false
    }

    func testPrewarmFillsTheRowPoolWithHiddenCellsAndStopsAtItsDeadline() {
        let row = PrototypeGuideGlassRow()
        XCTAssertTrue(row.prewarm(to: 6, until: CACurrentMediaTime() + 10))
        XCTAssertEqual(row.cellCapacity, 6)
        XCTAssertEqual(row.shownCellCount, 0)
        XCTAssertEqual(row.programmes.subviews.count, 6)
        XCTAssertTrue(row.programmes.subviews.allSatisfy(\.isHidden))
        // Already full: nothing more is built.
        XCTAssertTrue(row.prewarm(to: 4, until: CACurrentMediaTime() + 10))
        XCTAssertEqual(row.cellCapacity, 6)
        // Past its deadline it builds nothing and reports the row unfinished.
        XCTAssertFalse(row.prewarm(to: 10, until: CACurrentMediaTime() - 1))
        XCTAssertEqual(row.cellCapacity, 6)
    }

    func testGuideFontsAreOneInstancePerSizeAndWeight() {
        let medium = PrototypeGuideGlassCell.font(28, .medium)
        XCTAssertTrue(medium === PrototypeGuideGlassCell.font(28, .medium))
        XCTAssertFalse(medium === PrototypeGuideGlassCell.font(28, .semibold))
        XCTAssertFalse(medium === PrototypeGuideGlassCell.font(30, .medium))
        XCTAssertEqual(medium.pointSize, 28)
    }

    func testWarmCellCountCoversTheBusiestRowWithAMarginWithinBounds() {
        XCTAssertEqual(PrototypeGuideCellWarmup.cellCount(busiestRow: 0), 16)
        XCTAssertEqual(PrototypeGuideCellWarmup.cellCount(busiestRow: 20), 24)
        XCTAssertEqual(PrototypeGuideCellWarmup.cellCount(busiestRow: 60), 32)
    }

    /// A focus request whose control never takes it is dropped after about a second, so it cannot pull focus back on every
    /// layout pass (the guide stopped answering the remote when it retried forever).
    func testAFocusRequestThatNeverLandsIsDroppedAfterASecondOfRetries() {
        XCTAssertTrue(PrototypeGuideFocusRetry.allows(attempt: 1))
        XCTAssertTrue(PrototypeGuideFocusRetry.allows(attempt: PrototypeGuideFocusRetry.limit))
        XCTAssertFalse(PrototypeGuideFocusRetry.allows(attempt: PrototypeGuideFocusRetry.limit + 1))
        XCTAssertLessThanOrEqual(PrototypeGuideFocusRetry.limit, 60)
    }
}
#endif

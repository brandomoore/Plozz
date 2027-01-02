import XCTest
@testable import AppRuntime
import HomeBrowseKit

@MainActor
final class StartupBackgroundWorkGateTests: XCTestCase {
    func testWaitersSuspendUntilReleaseAndResumeIdempotently() async {
        let gate = StartupBackgroundWorkGate(fallbackDelay: .seconds(30))
        XCTAssertFalse(gate.isReleased)

        var resumedA = false
        var resumedB = false
        let taskA = Task { @MainActor in
            await gate.waitUntilReleased()
            resumedA = true
        }
        let taskB = Task { @MainActor in
            await gate.waitUntilReleased()
            resumedB = true
        }

        await Task.yield()
        await Task.yield()
        XCTAssertFalse(resumedA)
        XCTAssertFalse(resumedB)

        gate.release()
        gate.release() // Idempotent
        await taskA.value
        await taskB.value

        XCTAssertTrue(gate.isReleased)
        XCTAssertTrue(resumedA)
        XCTAssertTrue(resumedB)

        var resumedC = false
        await gate.waitUntilReleased()
        resumedC = true
        XCTAssertTrue(resumedC)
    }

    func testBoundedFallbackTimerReleasesGateWhenHomeNeverSettles() async {
        let gate = StartupBackgroundWorkGate(fallbackDelay: .milliseconds(40))
        XCTAssertFalse(gate.isReleased)

        await gate.waitUntilReleased()
        XCTAssertTrue(gate.isReleased)
    }

    func testLibraryInventoryDefersOnlyIndexingPastLaunchFallback() async throws {
        let gate = StartupBackgroundWorkGate(fallbackDelay: .milliseconds(30))
        gate.deferIndexForLibraryInventory()
        var indexed = false
        let index = Task {
            try await gate.waitForIndexWindow()
            indexed = true
        }
        try await gate.waitForLaunchWindow()
        let cancelled = Task { try await gate.waitForIndexWindow() }
        await Task.yield()
        cancelled.cancel()
        do {
            try await cancelled.value
            XCTFail("Cancelled profile must not start indexing.")
        } catch is CancellationError {}
        XCTAssertFalse(indexed)
        gate.homeLoadSettled()
        try await index.value
        XCTAssertTrue(indexed)
    }

    func testCancellingOneWaiterDoesNotReleaseOtherWaiters() async {
        let gate = StartupBackgroundWorkGate(fallbackDelay: .seconds(30))
        var cancelledFinished = false
        var survivingFinished = false

        let cancelledTask = Task { @MainActor in
            await gate.waitUntilReleased()
            cancelledFinished = true
        }
        let survivingTask = Task { @MainActor in
            await gate.waitUntilReleased()
            survivingFinished = true
        }

        await Task.yield()
        await Task.yield()
        cancelledTask.cancel()
        await cancelledTask.value

        XCTAssertTrue(cancelledFinished)
        XCTAssertFalse(gate.isReleased)
        XCTAssertFalse(survivingFinished)

        gate.release()
        await survivingTask.value
        XCTAssertTrue(survivingFinished)
    }

    func testImmediatelyReleasedGateNeverSuspends() async {
        let gate = StartupBackgroundWorkGate.immediatelyReleased
        XCTAssertTrue(gate.isReleased)
        await gate.waitUntilReleased()
        XCTAssertTrue(gate.isReleased)
    }

    func testNavigationHoldsOptionalLaunchWorkButCancellationAndDeadlineStillWin() async throws {
        let activity = HomeNavigationActivity()
        let gate = StartupBackgroundWorkGate(fallbackDelay: .milliseconds(100), initiallyReleased: true)
        gate.homeNavigation = activity
        activity.recordInteraction()
        let started = ContinuousClock.now
        let cancelled = Task { try await gate.waitForLaunchWindow() }
        await Task.yield()
        cancelled.cancel()
        do {
            try await cancelled.value
            XCTFail("Cancelled work must not start.")
        } catch is CancellationError {}
        try await gate.waitForLaunchWindow()
        XCTAssertGreaterThanOrEqual(started.duration(to: .now), .milliseconds(100))
        XCTAssertFalse(activity.isIdle(for: HomeNavigationActivity.settleInterval))
    }
}

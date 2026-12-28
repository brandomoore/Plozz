import XCTest
@testable import AppRuntime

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

        // Subsequent waiter returns immediately without blocking.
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
}

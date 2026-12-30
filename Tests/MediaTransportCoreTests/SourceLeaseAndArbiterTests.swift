import Foundation
import XCTest
@testable import MediaTransportCore

private final class BlockingByteSource: MediaTransportByteSource, @unchecked Sendable {
    let gate = AsyncTestGate()
    private let lock = NSLock()
    private var shutdownCountStorage = 0
    let byteSize: Int64 = 1
    let supportsPersistentByteReuse = false
    var shutdownCount: Int { lock.withLock { shutdownCountStorage } }

    func read(at offset: Int64, length: Int) async throws -> Data {
        await gate.wait()
        return Data([42])
    }

    func shutdown() async {
        lock.withLock { shutdownCountStorage += 1 }
    }
}

private final class RetryingDrainScannerResource: MediaIOScannerResource, @unchecked Sendable {
    enum FakeError: Error { case closeFailed }

    private let lock = NSLock()
    private var drainCheckCountStorage = 0
    private var forceCloseCountStorage = 0

    var isDrained: Bool {
        lock.withLock {
            drainCheckCountStorage += 1
            return false
        }
    }
    var drainCheckCount: Int { lock.withLock { drainCheckCountStorage } }
    var forceCloseCount: Int { lock.withLock { forceCloseCountStorage } }

    func cancel() async {}

    func forceClose() async throws {
        lock.withLock { forceCloseCountStorage += 1 }
        throw FakeError.closeFailed
    }
}

private final class BlockingForceCloseScannerResource: MediaIOScannerResource, @unchecked Sendable {
    enum FakeError: Error { case closeFailed }

    let forceCloseGate = AsyncTestGate()
    var isDrained: Bool { false }

    func cancel() async {}

    func forceClose() async throws {
        await forceCloseGate.wait()
        throw FakeError.closeFailed
    }
}

private final class HangingScannerResource: MediaIOScannerResource, @unchecked Sendable {
    enum FakeError: Error { case closeFailed }

    let cancelGate = AsyncTestGate()
    let forceCloseGate = AsyncTestGate()
    private let lock = NSLock()
    private var cancelCountStorage = 0
    private var forceCloseCountStorage = 0

    var cancelCount: Int { lock.withLock { cancelCountStorage } }
    var forceCloseCount: Int { lock.withLock { forceCloseCountStorage } }
    var isDrained: Bool { false }

    func cancel() async {
        lock.withLock { cancelCountStorage += 1 }
        await cancelGate.wait()
    }

    func forceClose() async throws {
        lock.withLock { forceCloseCountStorage += 1 }
        await forceCloseGate.wait()
        throw FakeError.closeFailed
    }
}

private final class CancelHangsForceCloseSucceedsResource: MediaIOScannerResource, @unchecked Sendable {
    let cancelGate = AsyncTestGate()
    private let lock = NSLock()
    private var forceCloseCountStorage = 0

    var forceCloseCount: Int { lock.withLock { forceCloseCountStorage } }
    var isDrained: Bool { false }

    func cancel() async { await cancelGate.wait() }

    func forceClose() async throws {
        lock.withLock { forceCloseCountStorage += 1 }
    }
}

private final class NeverDrainsResource: MediaIOScannerResource, @unchecked Sendable {
    private let lock = NSLock()
    private var forceCloseCountStorage = 0

    var forceCloseCount: Int { lock.withLock { forceCloseCountStorage } }
    var isDrained: Bool { false }

    func cancel() async {}

    func forceClose() async throws {
        lock.withLock { forceCloseCountStorage += 1 }
    }
}

final class SourceLeaseAndArbiterTests: XCTestCase {
    func testPersistentReusePolicySurvivesPreparationAndCursorCloning() async throws {
        let sources: [any MediaTransportByteSource] = [
            BlockingByteSource(), FakeByteSource(data: Data())
        ]
        for source in sources {
            let lease = MediaTransportSourceLease(source: source)
            XCTAssertEqual(lease.supportsPersistentByteReuse, source.supportsPersistentByteReuse)
            let borrow = try lease.makePreparationBorrow()
            XCTAssertEqual(borrow.supportsPersistentByteReuse, source.supportsPersistentByteReuse)
            await borrow.shutdown()
            let cursor = try XCTUnwrap(lease.makeCursor())
            let clone = try XCTUnwrap(cursor.clone())
            XCTAssertEqual(cursor.supportsPersistentByteReuse, source.supportsPersistentByteReuse)
            XCTAssertEqual(clone.supportsPersistentByteReuse, source.supportsPersistentByteReuse)
            cursor.close()
            clone.close()
            await lease.waitForFinalShutdown()
        }
    }

    func testBackgroundAdmissionTracksScannerAndPlayback() async throws {
        let arbiter = MediaIOArbiter(accountID: "account")
        var allowed = await arbiter.permitsBackgroundWork()
        XCTAssertTrue(allowed)

        let scanner = try await arbiter.acquireScanner(resource: FakeScannerResource())
        allowed = await arbiter.permitsBackgroundWork()
        XCTAssertFalse(allowed)
        await scanner.finishAndWait()
        allowed = await arbiter.permitsBackgroundWork()
        XCTAssertTrue(allowed)

        let playback = try await arbiter.acquirePlayback()
        allowed = await arbiter.permitsBackgroundWork()
        XCTAssertFalse(allowed)
        await playback.releaseAndWait()
        allowed = await arbiter.permitsBackgroundWork()
        XCTAssertTrue(allowed)
    }

    func testLeaseWithoutCursorShutsDownWhenClosed() async {
        let source = FakeByteSource(data: Data())
        let lease = MediaTransportSourceLease(source: source)

        lease.close()
        await lease.waitForFinalShutdown()

        XCTAssertEqual(source.shutdownCount, 1)
        XCTAssertNil(lease.makeCursor())
    }

    func testClonedCursorsAreIndependentAndFinalCloseShutsDownOnce() async throws {
        let source = FakeByteSource(data: Data([0, 1, 2, 3]))
        let lease = MediaTransportSourceLease(source: source)
        let first = try XCTUnwrap(lease.makeCursor())
        let second = try XCTUnwrap(first.clone())

        first.close()
        XCTAssertEqual(source.shutdownCount, 0)
        let bytes = try await second.read(at: 1, length: 2)
        XCTAssertEqual(bytes, Data([1, 2]))
        second.close()
        await lease.waitForFinalShutdown()
        XCTAssertEqual(source.shutdownCount, 1)
        XCTAssertNil(first.clone())
    }

    func testCursorCancellationDoesNotSkipInflightDrain() async throws {
        let source = BlockingByteSource()
        let lease = MediaTransportSourceLease(source: source)
        let cursor = try XCTUnwrap(lease.makeCursor())
        let read = Task { try await cursor.read(at: 0, length: 1) }
        await source.gate.waitUntilEntered()

        cursor.cancel()
        cursor.close()
        XCTAssertEqual(source.shutdownCount, 0)
        source.gate.open()
        _ = try await read.value
        await lease.waitForFinalShutdown()
        XCTAssertEqual(source.shutdownCount, 1)
    }

    func testPlaybackCancelsAndDrainsScannerAndRejectsLateCompletion() async throws {
        let arbiter = MediaIOArbiter(
            accountID: "account",
            deadline: FakeDrainDeadline(drains: true)
        )
        let scannerResource = FakeScannerResource()
        let scanner = try await arbiter.acquireScanner(resource: scannerResource)
        let playback = try await arbiter.acquirePlayback()

        XCTAssertEqual(scannerResource.cancelCount, 1)
        XCTAssertEqual(scannerResource.forceCloseCount, 0)
        scanner.finish()
        do {
            _ = try await arbiter.acquireScanner(resource: FakeScannerResource())
            XCTFail("scanner admitted during playback")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
        playback.release()
        var nextScanner: MediaIOScannerLease?
        for _ in 0..<1_000 {
            if let admitted = try? await arbiter.acquireScanner(resource: FakeScannerResource()) {
                nextScanner = admitted
                break
            }
            await Task.yield()
        }
        XCTAssertNotNil(nextScanner)
    }

    func testTimeoutForceClosesScannerBeforePlayback() async throws {
        let arbiter = MediaIOArbiter(
            accountID: "account",
            deadline: FakeDrainDeadline(drains: false)
        )
        let scanner = FakeScannerResource()
        let scannerLease = try await arbiter.acquireScanner(resource: scanner)
        let playback = try await arbiter.acquirePlayback()

        XCTAssertEqual(scanner.cancelCount, 1)
        XCTAssertEqual(scanner.forceCloseCount, 1)
        scannerLease.finish()
        playback.release()
    }

    func testForceCloseFailureReturnsResourceBusy() async throws {
        let arbiter = MediaIOArbiter(
            accountID: "account",
            deadline: FakeDrainDeadline(drains: false)
        )
        let scanner = FakeScannerResource()
        scanner.forceCloseFails = true
        let scannerLease = try await arbiter.acquireScanner(resource: scanner)

        do {
            _ = try await arbiter.acquirePlayback()
            XCTFail("playback admitted after failed force close")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
        scanner.forceCloseFails = false
        let playback = try await arbiter.acquirePlayback()
        XCTAssertEqual(scanner.forceCloseCount, 2)
        playback.release()
        scannerLease.finish()
    }

    func testOverlappingPlaybackLeasesBlockScannerUntilAllRelease() async throws {
        let arbiter = MediaIOArbiter(accountID: "account")
        let firstPlayback = try await arbiter.acquirePlayback()
        let secondPlayback = try await arbiter.acquirePlayback()
        do {
            _ = try await arbiter.acquireScanner(resource: FakeScannerResource())
            XCTFail("scanner admitted during overlapping playback")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
        await firstPlayback.releaseAndWait()
        do {
            _ = try await arbiter.acquireScanner(resource: FakeScannerResource())
            XCTFail("scanner admitted before final playback released")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
        await secondPlayback.releaseAndWait()
        let scanner = try await arbiter.acquireScanner(resource: FakeScannerResource())
        await scanner.finishAndWait()
    }

    func testReplacingScannerCreatesDisposableGeneration() async throws {
        let arbiter = MediaIOArbiter(
            accountID: "account",
            deadline: FakeDrainDeadline(drains: true)
        )
        let firstResource = FakeScannerResource()
        let secondResource = FakeScannerResource()
        let first = try await arbiter.acquireScanner(resource: firstResource)
        let second = try await arbiter.acquireScanner(resource: secondResource)
        XCTAssertNotEqual(first.generation, second.generation)
        XCTAssertEqual(firstResource.cancelCount, 1)

        first.finish()
        let playback = try await arbiter.acquirePlayback()
        XCTAssertEqual(secondResource.cancelCount, 1)
        second.finish()
        playback.release()
    }

    func testPlaybackReservationPreemptsScannerReplacement() async throws {
        let drainGate = AsyncTestGate()
        let arbiter = MediaIOArbiter(
            accountID: "account",
            deadline: ControlledDrainDeadline(results: [true], gate: drainGate)
        )
        let firstResource = FakeScannerResource()
        let first = try await arbiter.acquireScanner(resource: firstResource)
        let secondResource = FakeScannerResource()
        let replacement = Task {
            try await arbiter.acquireScanner(resource: secondResource)
        }
        await drainGate.waitUntilEntered()

        let playbackTask = Task { try await arbiter.acquirePlayback() }
        _ = await waitUntilAsync { await arbiter.pendingPlaybackReservations() == 1 }

        drainGate.open()

        do {
            _ = try await replacement.value
            XCTFail("scanner replacement installed despite a playback reservation")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
        let playback = try await playbackTask.value
        XCTAssertEqual(firstResource.cancelCount, 1)
        _ = first
        playback.release()
    }

    func testPermanentlyBlockedCancelAndForceCloseReturnsBoundedFailure() async throws {
        let resource = HangingScannerResource()
        let drainTimeout = Duration.milliseconds(300)
        let arbiter = MediaIOArbiter(
            accountID: "account",
            drainTimeout: drainTimeout
        )
        let scanner = try await arbiter.acquireScanner(resource: resource)

        let clock = ContinuousClock()
        let start = clock.now
        do {
            _ = try await arbiter.acquirePlayback()
            XCTFail("playback admitted despite an unclosable scanner")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
        let elapsed = start.duration(to: clock.now)

        XCTAssertEqual(
            resource.forceCloseCount,
            1,
            "force-close must be invoked within the absolute deadline even when cancel blocks"
        )
        let tolerance = Duration.milliseconds(150)
        XCTAssertGreaterThanOrEqual(
            elapsed,
            drainTimeout - tolerance,
            "escalation returned before exhausting the single transition deadline"
        )
        XCTAssertLessThan(
            elapsed,
            drainTimeout + tolerance,
            "elapsed exceeded one absolute deadline (stages summed instead of sharing it)"
        )

        scanner.finish()
        resource.cancelGate.open()
        resource.forceCloseGate.open()
    }

    func testZeroDeadlineReservesNoForceCloseAndReportsBoundedFailure() async throws {
        let resource = HangingScannerResource()
        let arbiter = MediaIOArbiter(
            accountID: "account",
            drainTimeout: .zero
        )
        let scanner = try await arbiter.acquireScanner(resource: resource)

        let clock = ContinuousClock()
        let start = clock.now
        do {
            _ = try await arbiter.acquirePlayback()
            XCTFail("playback admitted under a zero transition deadline")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
        let elapsed = start.duration(to: clock.now)

        XCTAssertEqual(
            resource.forceCloseCount,
            0,
            "a zero deadline must reserve no force-close window (no hidden minimum floor)"
        )
        XCTAssertEqual(
            resource.cancelCount,
            0,
            "a zero deadline must reserve no graceful-cancel window either"
        )
        XCTAssertLessThan(
            elapsed,
            .milliseconds(50),
            "zero deadline returned late — an implicit minimum window was granted"
        )

        scanner.finish()
        resource.cancelGate.open()
        resource.forceCloseGate.open()
    }

    func testBlockedCancelPreservesForceCloseReserve() async throws {
        let resource = CancelHangsForceCloseSucceedsResource()
        let arbiter = MediaIOArbiter(
            accountID: "account",
            drainTimeout: .milliseconds(300)
        )
        let scanner = try await arbiter.acquireScanner(resource: resource)
        let playback = try await arbiter.acquirePlayback()

        XCTAssertEqual(
            resource.forceCloseCount,
            1,
            "a cancel that consumes its whole graceful slice still leaves the force-close reserve"
        )
        playback.release()
        scanner.finish()
        resource.cancelGate.open()
    }

    func testCancelReturnsButDrainNeverSignalsThenForceCloseSucceeds() async throws {
        let resource = NeverDrainsResource()
        let arbiter = MediaIOArbiter(
            accountID: "account",
            drainTimeout: .milliseconds(120)
        )
        let scanner = try await arbiter.acquireScanner(resource: resource)
        let playback = try await arbiter.acquirePlayback()

        XCTAssertGreaterThanOrEqual(
            resource.forceCloseCount,
            1,
            "force-close establishes closure when the resource never signals drained"
        )
        playback.release()
        scanner.finish()
    }

    func testArbiterRetiresWhileResourceOperationNeverReturns() async throws {
        let resource = HangingScannerResource()
        weak var weakArbiter: MediaIOArbiter?
        var lease: MediaIOScannerLease?
        do {
            let arbiter = MediaIOArbiter(
                accountID: "account",
                drainTimeout: .milliseconds(80)
            )
            weakArbiter = arbiter
            lease = try await arbiter.acquireScanner(resource: resource)
            do {
                _ = try await arbiter.acquirePlayback()
                XCTFail("playback admitted despite an unclosable scanner")
            } catch let error as MediaTransportError {
                XCTAssertEqual(error, .resourceBusy)
            }
        }
        lease = nil
        _ = await waitUntilAsync { weakArbiter == nil }
        XCTAssertNil(
            weakArbiter,
            "arbiter must retire even while a resource operation never returns"
        )
        resource.cancelGate.open()
        resource.forceCloseGate.open()
    }

    func testRepeatedFailedForceCloseUsesBoundedDrainPolling() async throws {
        let arbiter = MediaIOArbiter(
            accountID: "account",
            drainTimeout: .milliseconds(50)
        )
        let resource = RetryingDrainScannerResource()
        let scanner = try await arbiter.acquireScanner(resource: resource)

        for _ in 0..<2 {
            do {
                _ = try await arbiter.acquirePlayback()
                XCTFail("playback admitted after failed force close")
            } catch let error as MediaTransportError {
                XCTAssertEqual(error, .resourceBusy)
            }
        }

        XCTAssertGreaterThanOrEqual(resource.drainCheckCount, 2)
        XCTAssertEqual(resource.forceCloseCount, 2)
        scanner.finish()
    }

    func testScannerFinishDuringFailedPlaybackHandoffIsNotRestored() async throws {
        let arbiter = MediaIOArbiter(
            accountID: "account",
            deadline: FakeDrainDeadline(drains: false)
        )
        let resource = BlockingForceCloseScannerResource()
        let scanner = try await arbiter.acquireScanner(resource: resource)
        let playbackRequest = Task {
            try await arbiter.acquirePlayback()
        }
        await resource.forceCloseGate.waitUntilEntered()

        await scanner.finishAndWait()
        resource.forceCloseGate.open()
        do {
            _ = try await playbackRequest.value
            XCTFail("playback admitted after force close failed")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }

        let replacement = try await arbiter.acquireScanner(resource: FakeScannerResource())
        replacement.finish()
    }

    // MARK: - shutdownAndDrain (finding A7 primitive)

    func testShutdownAndDrainRejectsNewAdmissionWithNoLeases() async throws {
        let arbiter = MediaIOArbiter(accountID: "shutdown-empty")
        await arbiter.shutdownAndDrain()

        let permits = await arbiter.permitsBackgroundWork()
        XCTAssertFalse(permits, "a retired arbiter permits no background work")
        do {
            _ = try await arbiter.acquireScanner(resource: FakeScannerResource())
            XCTFail("a retired arbiter must reject scanner admission")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
        do {
            _ = try await arbiter.acquirePlayback()
            XCTFail("a retired arbiter must reject playback admission")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
    }

    func testShutdownAndDrainDrainsActiveScanner() async throws {
        let arbiter = MediaIOArbiter(
            accountID: "shutdown-scanner",
            deadline: FakeDrainDeadline(drains: true)
        )
        let resource = FakeScannerResource()
        let lease = try await arbiter.acquireScanner(resource: resource)

        await arbiter.shutdownAndDrain()

        XCTAssertEqual(resource.cancelCount, 1, "retirement drains the active scanner")
        let permits = await arbiter.permitsBackgroundWork()
        XCTAssertFalse(permits)
        lease.finish() // a stale finish after retirement is harmless
    }

    func testShutdownAndDrainWaitsForHeldPlaybackLease() async throws {
        let arbiter = MediaIOArbiter(accountID: "shutdown-lease")
        let lease = try await arbiter.acquirePlayback()

        let done = ShutdownDoneFlag()
        let shutdown = Task {
            await arbiter.shutdownAndDrain()
            done.set()
        }

        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertFalse(done.isSet, "retirement must wait for the held playback lease to drain")
        do {
            _ = try await arbiter.acquirePlayback()
            XCTFail("a shutting-down arbiter must reject new playback admission")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }

        await lease.releaseAndWait()
        await shutdown.value
        XCTAssertTrue(done.isSet, "retirement completes once the final lease drains")
    }

    // MARK: - shutdownAndDrain vs. in-flight admission races (Batch 3 follow-up)

    func testShutdownDuringScannerReplacementDrainRejectsInstallation() async throws {
        let drainGate = AsyncTestGate()
        let arbiter = MediaIOArbiter(
            accountID: "shutdown-vs-scanner",
            deadline: ControlledDrainDeadline(results: [true], gate: drainGate)
        )
        let firstResource = FakeScannerResource()
        let first = try await arbiter.acquireScanner(resource: firstResource)
        let secondResource = FakeScannerResource()
        let replacement = Task {
            try await arbiter.acquireScanner(resource: secondResource)
        }
        await drainGate.waitUntilEntered()

        let done = ShutdownDoneFlag()
        let shutdown = Task {
            await arbiter.shutdownAndDrain()
            done.set()
        }
        _ = await waitUntilAsync { await arbiter.isRetired() }

        drainGate.open()

        do {
            _ = try await replacement.value
            XCTFail("scanner replacement installed after retirement began")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
        await shutdown.value
        XCTAssertTrue(done.isSet)
        let permits = await arbiter.permitsBackgroundWork()
        XCTAssertFalse(permits, "no scanner may remain admitted after retirement")
        do {
            _ = try await arbiter.acquireScanner(resource: FakeScannerResource())
            XCTFail("a retired arbiter must reject fresh scanner admission")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
        _ = first
    }

    func testShutdownWaitsForReservationBlockedBehindTransition() async throws {
        let drainGate = AsyncTestGate()
        let arbiter = MediaIOArbiter(
            accountID: "shutdown-vs-reservation",
            deadline: ControlledDrainDeadline(results: [true], gate: drainGate)
        )
        let firstResource = FakeScannerResource()
        let first = try await arbiter.acquireScanner(resource: firstResource)
        let replacement = Task {
            try await arbiter.acquireScanner(resource: FakeScannerResource())
        }
        await drainGate.waitUntilEntered()

        let reservation = Task { try await arbiter.acquirePlayback() }
        _ = await waitUntilAsync { await arbiter.pendingPlaybackReservations() == 1 }

        let done = ShutdownDoneFlag()
        let shutdown = Task {
            await arbiter.shutdownAndDrain()
            done.set()
        }
        _ = await waitUntilAsync { await arbiter.isRetired() }

        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertFalse(done.isSet, "retirement must not return while a reservation is in-flight")

        drainGate.open()

        do {
            _ = try await reservation.value
            XCTFail("a reservation must not be granted a lease after retirement began")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
        do {
            _ = try await replacement.value
            XCTFail("scanner replacement installed after retirement began")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
        await shutdown.value
        XCTAssertTrue(done.isSet, "retirement completes once the reservation exits")
        let pending = await arbiter.pendingPlaybackReservations()
        XCTAssertEqual(pending, 0)
        _ = first
    }

    func testShutdownWithMultipleReservationsAndCancellationLeavesCleanCounts() async throws {
        let drainGate = AsyncTestGate()
        let arbiter = MediaIOArbiter(
            accountID: "shutdown-multi-reservation",
            deadline: ControlledDrainDeadline(results: [true], gate: drainGate)
        )
        let firstResource = FakeScannerResource()
        let first = try await arbiter.acquireScanner(resource: firstResource)
        let replacement = Task {
            try await arbiter.acquireScanner(resource: FakeScannerResource())
        }
        await drainGate.waitUntilEntered()

        let cancelled = Task { try await arbiter.acquirePlayback() }
        let rejected = Task { try await arbiter.acquirePlayback() }
        _ = await waitUntilAsync { await arbiter.pendingPlaybackReservations() == 2 }

        let done = ShutdownDoneFlag()
        let shutdown = Task {
            await arbiter.shutdownAndDrain()
            done.set()
        }
        _ = await waitUntilAsync { await arbiter.isRetired() }

        cancelled.cancel()
        drainGate.open()

        do {
            _ = try await cancelled.value
            XCTFail("a cancelled reservation must not be granted a lease")
        } catch is CancellationError {
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
        do {
            _ = try await rejected.value
            XCTFail("a reservation must not be granted a lease after retirement began")
        } catch let error as MediaTransportError {
            XCTAssertEqual(error, .resourceBusy)
        }
        _ = try? await replacement.value
        await shutdown.value

        XCTAssertTrue(done.isSet)
        let pending = await arbiter.pendingPlaybackReservations()
        XCTAssertEqual(pending, 0, "all reservation counts released")
        await arbiter.shutdownAndDrain()
        _ = first
    }
}

private final class ShutdownDoneFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

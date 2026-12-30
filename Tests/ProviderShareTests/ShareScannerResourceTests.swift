import XCTest
@testable import ProviderShare
import MediaTransportCore

final class ShareScannerResourceTests: XCTestCase {
    private final class BlockingInvalidator: ScanGenerationInvalidating, @unchecked Sendable {
        private let lock = NSLock()
        private var entered = false
        private var opened = false
        private var callCount = 0
        private var revisions: [UInt64] = []
        private var generations: [UUID?] = []
        private var enterWaiters: [CheckedContinuation<Void, Never>] = []
        private var openWaiters: [CheckedContinuation<Void, Never>] = []

        var invalidateCount: Int { lock.withLock { callCount } }
        var invalidatedRevisions: [UInt64] { lock.withLock { revisions } }
        var invalidatedGenerations: [UUID?] { lock.withLock { generations } }

        func invalidateScanGeneration(revision: UInt64, scanGeneration: UUID?) async -> Bool {
            let enterWaiters: [CheckedContinuation<Void, Never>] = lock.withLock {
                callCount += 1
                revisions.append(revision)
                generations.append(scanGeneration)
                entered = true
                let waiters = self.enterWaiters
                self.enterWaiters.removeAll()
                return waiters
            }
            enterWaiters.forEach { $0.resume() }
            await withCheckedContinuation { continuation in
                let isOpen = lock.withLock { () -> Bool in
                    guard !opened else { return true }
                    openWaiters.append(continuation)
                    return false
                }
                if isOpen { continuation.resume() }
            }
            return true
        }

        func waitUntilEntered() async {
            await withCheckedContinuation { continuation in
                let hasEntered = lock.withLock { () -> Bool in
                    guard !entered else { return true }
                    enterWaiters.append(continuation)
                    return false
                }
                if hasEntered { continuation.resume() }
            }
        }

        func open() {
            let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
                opened = true
                let waiters = openWaiters
                openWaiters.removeAll()
                return waiters
            }
            waiters.forEach { $0.resume() }
        }
    }

    private final class RecordingListerCloser: ScanListerForceClosing, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var generations: [UUID] = []
        var closeCount: Int { lock.withLock { count } }
        var closedGenerations: [UUID] { lock.withLock { generations } }

        func forceCloseActiveListers(scanGeneration: UUID) async {
            lock.withLock {
                count += 1
                generations.append(scanGeneration)
            }
        }
    }

    func testForceCloseReachesListerClosureDespiteBlockedInvalidator() async throws {
        let invalidator = BlockingInvalidator()
        let closer = RecordingListerCloser()
        let generation = UUID()
        let resource = ShareScannerResource(
            scanner: closer,
            store: invalidator,
            lifecycleRevision: 42,
            scanGeneration: generation
        )

        let cancelTask = Task { await resource.cancel() }
        await invalidator.waitUntilEntered()

        let forceCloseTask = Task { try await resource.forceClose() }

        let reachedClosure = await waitUntilTrue { closer.closeCount >= 1 }
        XCTAssertTrue(
            reachedClosure,
            "force-close did not reach active lister closure while graceful cancel was blocked"
        )
        let markedDrained = await waitUntilTrue { resource.isDrained }
        XCTAssertTrue(
            markedDrained,
            "force-close should mark drained after closing listers, before its own invalidation"
        )
        XCTAssertEqual(closer.closeCount, 1)

        invalidator.open()
        await cancelTask.value
        try await forceCloseTask.value
        XCTAssertEqual(invalidator.invalidateCount, 2)
        XCTAssertEqual(invalidator.invalidatedRevisions, [42, 42])
        XCTAssertEqual(invalidator.invalidatedGenerations, [generation, generation])
        XCTAssertEqual(closer.closedGenerations, [generation])
        XCTAssertEqual(closer.closeCount, 1)
    }

    func testForceCloseCancelsInFlightScanTaskSynchronously() async throws {
        let invalidator = BlockingInvalidator()
        let closer = RecordingListerCloser()
        let resource = ShareScannerResource(
            scanner: closer,
            store: invalidator,
            lifecycleRevision: 73,
            scanGeneration: UUID()
        )

        let observedCancellation = CancellationProbe()
        let scanTask = Task {
            while !Task.isCancelled {
                await Task.yield()
            }
            observedCancellation.mark()
        }
        resource.attach(scanTask)

        let forceCloseTask = Task { try await resource.forceClose() }
        let cancelledPromptly = await waitUntilTrue { observedCancellation.isMarked }
        XCTAssertTrue(
            cancelledPromptly,
            "force-close must cancel the in-flight scan task synchronously, independent of the blocked invalidator"
        )

        invalidator.open()
        await scanTask.value
        try await forceCloseTask.value
        XCTAssertEqual(invalidator.invalidatedRevisions, [73])
    }

    private final class CancellationProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var marked = false
        var isMarked: Bool { lock.withLock { marked } }
        func mark() { lock.withLock { marked = true } }
    }

    private func waitUntilTrue(
        iterations: Int = 2_000,
        _ predicate: @Sendable () -> Bool
    ) async -> Bool {
        for _ in 0..<iterations {
            if predicate() { return true }
            await Task.yield()
        }
        return predicate()
    }
}

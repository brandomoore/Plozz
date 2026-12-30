import Foundation
import XCTest
@testable import ProviderShare

final class ShareMetadataWorkCompositionTests: XCTestCase {
    private final class Latch: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    private final class LockedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func trueFrom(_ n: Int) -> Bool {
            lock.withLock {
                count += 1
                return count >= n
            }
        }
    }

    private actor FakeLocal: ShareLocalMetadataRunning {
        private(set) var sliceCalls = 0
        private(set) var resolveOneCalls = 0
        private(set) var lastSliceMaxItems = 0
        private let sliceResult: ShareEnrichmentSliceResult
        private let oneOutcome: ShareLocalMetadataOutcome

        init(
            sliceResult: ShareEnrichmentSliceResult = .init(attempted: 1, hasMore: false),
            oneOutcome: ShareLocalMetadataOutcome = .resolved
        ) {
            self.sliceResult = sliceResult
            self.oneOutcome = oneOutcome
        }

        func resolvePendingSlice(maxItems: Int, maxDuration: Duration) async -> ShareEnrichmentSliceResult {
            sliceCalls += 1
            lastSliceMaxItems = maxItems
            return sliceResult
        }

        func resolveOne(itemID: String) async -> ShareLocalMetadataOutcome {
            resolveOneCalls += 1
            return oneOutcome
        }
    }

    private actor FakeExternal: ShareExternalMetadataRunning {
        private(set) var sliceCalls = 0
        private(set) var itemCalls = 0
        private(set) var beforeResolveResults: [Bool] = []
        private(set) var lastConcurrency = 0
        private(set) var lastMaxItems = 0
        private let invokeBeforeResolve: Bool
        private let latchBeforeResolve: Latch?

        init(invokeBeforeResolve: Bool = false, latchBeforeResolve: Latch? = nil) {
            self.invokeBeforeResolve = invokeBeforeResolve
            self.latchBeforeResolve = latchBeforeResolve
        }

        func enrichPendingSlice(
            maxItems: Int,
            maxDuration: Duration,
            concurrency: Int,
            beforeResolve: (@Sendable (String) async -> Bool)?
        ) async -> ShareEnrichmentSliceResult {
            sliceCalls += 1
            lastConcurrency = concurrency
            lastMaxItems = maxItems
            if invokeBeforeResolve, let beforeResolve {
                latchBeforeResolve?.set()
                beforeResolveResults.append(await beforeResolve("item-1"))
            }
            return .init(attempted: 1, hasMore: false)
        }

        func enrichOne(itemID: String) async {
            itemCalls += 1
        }
    }

    private actor FakeArtwork: ShareLocalArtworkProbing {
        private(set) var sliceCalls = 0
        private let result: ShareEnrichmentSliceResult

        init(result: ShareEnrichmentSliceResult = .init(attempted: 0, hasMore: false)) {
            self.result = result
        }

        func resolvePendingSlice(maxItems: Int, maxDuration: Duration) async -> ShareEnrichmentSliceResult {
            sliceCalls += 1
            return result
        }
    }

    // MARK: - runSlice

    func testRunSliceRunsExternalWhenNotCancelled() async {
        let local = FakeLocal(sliceResult: .init(attempted: 2, hasMore: false))
        let artwork = FakeArtwork()
        let external = FakeExternal()
        let result = await ShareMetadataWorkComposition.runSlice(
            accountKey: "a",
            budget: .testing(items: 10, sliceDuration: .seconds(1)),
            local: local,
            artwork: artwork,
            external: external,
            isCancelled: { false }
        )
        let localSlices = await local.sliceCalls
        let externalSlices = await external.sliceCalls
        XCTAssertEqual(localSlices, 1)
        XCTAssertEqual(externalSlices, 1, "external must run with the remaining budget when not cancelled")
        XCTAssertEqual(result.attempted, 3, "attempts combine local + external")
    }

    func testACancelledSliceStartsNeitherLane() async {
        let local = FakeLocal(sliceResult: .init(attempted: 2, hasMore: false))
        let artwork = FakeArtwork()
        let external = FakeExternal()
        let result = await ShareMetadataWorkComposition.runSlice(
            accountKey: "a",
            budget: .testing(items: 10, sliceDuration: .milliseconds(20)),
            local: local,
            artwork: artwork,
            external: external,
            isCancelled: { true }
        )
        let localSlices = await local.sliceCalls
        let externalSlices = await external.sliceCalls
        XCTAssertEqual(localSlices, 0, "cancellation must not start device work")
        XCTAssertEqual(externalSlices, 0, "cancellation must not start an external pass")
        XCTAssertTrue(result.hasMore, "a cancelled slice reports more work remaining")
    }

    func testRunSliceBeforeResolveSkipsLocalOnCancellation() async {
        let latch = Latch()
        let local = FakeLocal()
        let artwork = FakeArtwork()
        let external = FakeExternal(invokeBeforeResolve: true, latchBeforeResolve: latch)
        _ = await ShareMetadataWorkComposition.runSlice(
            accountKey: "a",
            budget: .testing(items: 10, sliceDuration: .milliseconds(20)),
            local: local,
            artwork: artwork,
            external: external,
            isCancelled: { latch.isSet }
        )
        let externalSlices = await external.sliceCalls
        let beforeResults = await external.beforeResolveResults
        let resolveOneCalls = await local.resolveOneCalls
        XCTAssertEqual(externalSlices, 1, "the external pass started before the cancellation")
        XCTAssertEqual(beforeResults, [false], "beforeResolve short-circuits to false on cancellation")
        XCTAssertEqual(resolveOneCalls, 0, "a cancelled beforeResolve must not call local resolveOne")
    }

    func testExternalIsNotStarvedByAnEndlessLocalBacklog() async {
        let local = FakeLocal(sliceResult: .init(attempted: 6, hasMore: true))
        let artwork = FakeArtwork(result: .init(attempted: 4, hasMore: true))
        let external = FakeExternal()
        let result = await ShareMetadataWorkComposition.runSlice(
            accountKey: "a",
            budget: .testing(
                items: 10,
                sliceDuration: .milliseconds(20),
                externalSliceDuration: .milliseconds(20)
            ),
            local: local,
            artwork: artwork,
            external: external,
            isCancelled: { false }
        )
        let externalSlices = await external.sliceCalls
        XCTAssertEqual(externalSlices, 1, "external must run alongside local work")
        let localMax = await local.lastSliceMaxItems
        XCTAssertEqual(localMax, 10, "the device lane gets the whole item budget")
        XCTAssertTrue(result.hasMore)
    }

    func testDeviceLaneKeepsWorkingForTheWholeSlice() async {
        let local = FakeLocal(sliceResult: .init(attempted: 1, hasMore: true))
        let artwork = FakeArtwork(result: .init(attempted: 1, hasMore: true))
        let external = FakeExternal()
        _ = await ShareMetadataWorkComposition.runSlice(
            accountKey: "a",
            budget: .testing(
                items: 4,
                sliceDuration: .milliseconds(5),
                externalSliceDuration: .milliseconds(60)
            ),
            local: local,
            artwork: artwork,
            external: external,
            isCancelled: { false }
        )
        let passes = await local.sliceCalls
        XCTAssertGreaterThan(passes, 1, "device work must not stop after one pass")
    }

    func testExternalStillRunsWhileShareIOIsBusy() async {
        let local = FakeLocal(sliceResult: .init(attempted: 0, hasMore: true))
        let artwork = FakeArtwork(result: .init(attempted: 0, hasMore: true))
        let external = FakeExternal()
        _ = await ShareMetadataWorkComposition.runSlice(
            accountKey: "a",
            budget: .testing(items: 10, sliceDuration: .seconds(1)),
            local: local,
            artwork: artwork,
            external: external,
            sharePermits: { false },
            isCancelled: { false }
        )
        let localSlices = await local.sliceCalls
        let artworkSlices = await artwork.sliceCalls
        let externalSlices = await external.sliceCalls
        XCTAssertEqual(localSlices, 0, "share I/O must not run while the share is busy")
        XCTAssertEqual(artworkSlices, 0, "share I/O must not run while the share is busy")
        XCTAssertEqual(externalSlices, 1, "internet work does not contend with the share")
    }

    // MARK: - runItem

    func testRunItemRunsExternalOnResolvedLocalOutcome() async {
        let local = FakeLocal(oneOutcome: .resolved)
        let external = FakeExternal()
        await ShareMetadataWorkComposition.runItem(
            accountKey: "a",
            itemID: "item-1",
            local: local,
            external: external,
            isCancelled: { false }
        )
        let resolveOneCalls = await local.resolveOneCalls
        let itemCalls = await external.itemCalls
        XCTAssertEqual(resolveOneCalls, 1)
        XCTAssertEqual(itemCalls, 1, "a resolved local outcome falls through to external fill-missing")
    }

    func testRunItemSkipsExternalOnCancellation() async {
        let local = FakeLocal(oneOutcome: .resolved)
        let external = FakeExternal()
        await ShareMetadataWorkComposition.runItem(
            accountKey: "a",
            itemID: "item-1",
            local: local,
            external: external,
            isCancelled: { true }
        )
        let itemCalls = await external.itemCalls
        XCTAssertEqual(itemCalls, 0, "cancellation after local must not start external item work")
    }

    func testRunItemSkipsExternalOnTransientLocalOutcome() async {
        let local = FakeLocal(oneOutcome: .transientFailure)
        let external = FakeExternal()
        await ShareMetadataWorkComposition.runItem(
            accountKey: "a",
            itemID: "item-1",
            local: local,
            external: external,
            isCancelled: { false }
        )
        let itemCalls = await external.itemCalls
        XCTAssertEqual(itemCalls, 0, "a transient local failure retries later, not via external")
    }

    func testRunItemSkipsExternalOnCancelledLocalOutcome() async {
        let local = FakeLocal(oneOutcome: .cancelled)
        let external = FakeExternal()
        await ShareMetadataWorkComposition.runItem(
            accountKey: "a",
            itemID: "item-1",
            local: local,
            external: external,
            isCancelled: { false }
        )
        let itemCalls = await external.itemCalls
        XCTAssertEqual(itemCalls, 0, "a cancelled local outcome must not fall through to external")
    }

    func testExternalWorkReceivesTheBudgetsConcurrencyWidth() async {
        let local = FakeLocal(sliceResult: .init(attempted: 0, hasMore: false))
        let artwork = FakeArtwork()
        let external = FakeExternal()
        _ = await ShareMetadataWorkComposition.runSlice(
            accountKey: "a",
            budget: .testing(items: 10, sliceDuration: .seconds(1), externalConcurrency: 6),
            local: local,
            artwork: artwork,
            external: external,
            isCancelled: { false }
        )
        let width = await external.lastConcurrency
        XCTAssertEqual(width, 6)
    }

    func testCapacitySampleCoversOnlyDeviceBoundWork() async {
        let local = FakeLocal(sliceResult: .init(attempted: 10, hasMore: false))
        let artwork = FakeArtwork()
        let external = FakeExternal()
        let result = await ShareMetadataWorkComposition.runSlice(
            accountKey: "a",
            budget: .testing(
                items: 10,
                sliceDuration: .milliseconds(20),
                externalSliceDuration: .milliseconds(20)
            ),
            local: local,
            artwork: artwork,
            external: external,
            isCancelled: { false }
        )
        XCTAssertNotNil(result.capacity)
        XCTAssertEqual(result.capacity?.saturated, true)
    }

    func testNoCapacitySampleWhenShareWorkWasSkipped() async {
        let local = FakeLocal(sliceResult: .init(attempted: 0, hasMore: false))
        let artwork = FakeArtwork()
        let external = FakeExternal()
        let result = await ShareMetadataWorkComposition.runSlice(
            accountKey: "a",
            budget: .testing(items: 10, sliceDuration: .seconds(1)),
            local: local,
            artwork: artwork,
            external: external,
            sharePermits: { false },
            isCancelled: { false }
        )
        XCTAssertNil(result.capacity)
    }

    func testExternalItemBudgetIsIndependentOfTheAdaptedDeviceBudget() async {
        let local = FakeLocal(sliceResult: .init(attempted: 0, hasMore: false))
        let artwork = FakeArtwork()
        let external = FakeExternal()
        _ = await ShareMetadataWorkComposition.runSlice(
            accountKey: "a",
            budget: .testing(
                items: 4,                 // device lane shrunk to its floor
                sliceDuration: .milliseconds(20),
                externalItemsPerSlice: 48,
                externalSliceDuration: .milliseconds(20)
            ),
            local: local,
            artwork: artwork,
            external: external,
            isCancelled: { false }
        )
        let offered = await external.lastMaxItems
        XCTAssertEqual(offered, 48, "external work must use its own allowance")
    }
}

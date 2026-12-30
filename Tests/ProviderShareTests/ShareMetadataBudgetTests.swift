import XCTest
@testable import ProviderShare

final class ShareMetadataBudgetTests: XCTestCase {

    private struct FakeProcessInfo: ProcessInfoReading {
        var thermalState: ProcessInfo.ThermalState = .nominal
        var isLowPowerModeEnabled: Bool = false
        var activeProcessorCount: Int = 8
    }

    // MARK: - Device sizing

    func testMoreCoresEarnALargerSlice() {
        let weak = ShareMetadataBudget.forCurrentDevice(
            processInfo: FakeProcessInfo(activeProcessorCount: 2)
        )
        let strong = ShareMetadataBudget.forCurrentDevice(
            processInfo: FakeProcessInfo(activeProcessorCount: 10)
        )
        XCTAssertGreaterThan(strong.itemsPerSlice, weak.itemsPerSlice)
    }

    func testEvenTheWeakestDeviceKeepsMakingProgress() {
        let budget = ShareMetadataBudget.forCurrentDevice(
            processInfo: FakeProcessInfo(activeProcessorCount: 1)
        )
        XCTAssertGreaterThanOrEqual(
            budget.itemsPerSlice, ShareMetadataBudget.minimumItemsPerSlice
        )
    }

    func testAVeryWideDeviceIsStillCapped() {
        let budget = ShareMetadataBudget.forCurrentDevice(
            processInfo: FakeProcessInfo(activeProcessorCount: 64)
        )
        XCTAssertLessThanOrEqual(
            budget.itemsPerSlice, ShareMetadataBudget.maximumItemsPerSlice
        )
    }

    // MARK: - Device state overrides capability

    func testThermalPressureOverridesCoreCount() {
        let hot = ShareMetadataBudget.forCurrentDevice(
            processInfo: FakeProcessInfo(thermalState: .serious, activeProcessorCount: 16)
        )
        let cool = ShareMetadataBudget.forCurrentDevice(
            processInfo: FakeProcessInfo(activeProcessorCount: 16)
        )
        XCTAssertLessThan(hot.itemsPerSlice, cool.itemsPerSlice)
        XCTAssertGreaterThan(
            hot.delayBetweenSlices, cool.delayBetweenSlices,
            "a hot device must also back off between slices, not just shrink them"
        )
    }

    func testCriticalThermalStateBacksOffHardest() {
        let critical = ShareMetadataBudget.forCurrentDevice(
            processInfo: FakeProcessInfo(thermalState: .critical, activeProcessorCount: 16)
        )
        let serious = ShareMetadataBudget.forCurrentDevice(
            processInfo: FakeProcessInfo(thermalState: .serious, activeProcessorCount: 16)
        )
        XCTAssertGreaterThan(critical.delayBetweenSlices, serious.delayBetweenSlices)
    }

    func testLowPowerModeIsRespected() {
        let saving = ShareMetadataBudget.forCurrentDevice(
            processInfo: FakeProcessInfo(isLowPowerModeEnabled: true, activeProcessorCount: 16)
        )
        let normal = ShareMetadataBudget.forCurrentDevice(
            processInfo: FakeProcessInfo(activeProcessorCount: 16)
        )
        XCTAssertLessThan(saving.itemsPerSlice, normal.itemsPerSlice)
    }

    func testConstrainedReportingMatchesTheOverrides() {
        XCTAssertTrue(ShareMetadataBudget.isConstrained(
            processInfo: FakeProcessInfo(thermalState: .serious)))
        XCTAssertTrue(ShareMetadataBudget.isConstrained(
            processInfo: FakeProcessInfo(thermalState: .critical)))
        XCTAssertTrue(ShareMetadataBudget.isConstrained(
            processInfo: FakeProcessInfo(isLowPowerModeEnabled: true)))
        XCTAssertFalse(ShareMetadataBudget.isConstrained(processInfo: FakeProcessInfo()))
    }

    // MARK: - Feedback

    func testOverrunningTheBudgetShrinksIt() {
        let budget = ShareMetadataBudget(
            itemsPerSlice: 32, sliceDuration: .seconds(2), delayBetweenSlices: .zero
        )
        let next = budget.adjusted(after: .seconds(5), saturated: true)
        XCTAssertLessThan(next.itemsPerSlice, budget.itemsPerSlice)
    }

    func testComfortablyFinishingAFullSliceGrowsIt() {
        let budget = ShareMetadataBudget(
            itemsPerSlice: 8, sliceDuration: .seconds(2), delayBetweenSlices: .zero
        )
        let next = budget.adjusted(after: .milliseconds(400), saturated: true)
        XCTAssertGreaterThan(next.itemsPerSlice, budget.itemsPerSlice)
    }

    func testShrinkIsFasterThanGrowth() {
        let start = ShareMetadataBudget(
            itemsPerSlice: 16, sliceDuration: .seconds(2), delayBetweenSlices: .zero
        )
        let grown = start.adjusted(after: .milliseconds(100), saturated: true).itemsPerSlice - 16
        let shrunk = 16 - start.adjusted(after: .seconds(9), saturated: true).itemsPerSlice
        XCTAssertGreaterThan(shrunk, grown)
    }

    func testFeedbackNeverGoesBelowTheFloor() {
        var budget = ShareMetadataBudget(
            itemsPerSlice: ShareMetadataBudget.minimumItemsPerSlice,
            sliceDuration: .seconds(2),
            delayBetweenSlices: .zero
        )
        for _ in 0..<10 {
            budget = budget.adjusted(after: .seconds(30), saturated: true)
        }
        XCTAssertEqual(budget.itemsPerSlice, ShareMetadataBudget.minimumItemsPerSlice)
    }

    func testFeedbackNeverExceedsTheCeiling() {
        var budget = ShareMetadataBudget(
            itemsPerSlice: ShareMetadataBudget.maximumItemsPerSlice,
            sliceDuration: .seconds(2),
            delayBetweenSlices: .zero
        )
        for _ in 0..<10 {
            budget = budget.adjusted(after: .milliseconds(1), saturated: true)
        }
        XCTAssertEqual(budget.itemsPerSlice, ShareMetadataBudget.maximumItemsPerSlice)
    }

    func testASliceWithNoDeviceBoundWorkIsNotEvidence() {
        let budget = ShareMetadataBudget(
            itemsPerSlice: 16, sliceDuration: .seconds(2), delayBetweenSlices: .zero
        )
        let sample: ShareMetadataCapacitySample? = nil
        let next = sample.map { budget.adjusted(after: $0.elapsed, saturated: $0.saturated) }
        XCTAssertNil(next)
    }

    func testProviderLatencyDoesNotShrinkTheBudget() {
        let budget = ShareMetadataBudget(
            itemsPerSlice: 32, sliceDuration: .seconds(2), delayBetweenSlices: .zero
        )
        let deviceBound = ShareMetadataCapacitySample(elapsed: .milliseconds(120), saturated: false)
        let next = budget.adjusted(after: deviceBound.elapsed, saturated: deviceBound.saturated)
        XCTAssertEqual(next.itemsPerSlice, 32)
    }

    func testAPartialSliceDoesNotGrowTheBudget() {
        let budget = ShareMetadataBudget(
            itemsPerSlice: 16, sliceDuration: .seconds(2), delayBetweenSlices: .zero
        )
        let next = budget.adjusted(after: .milliseconds(50), saturated: false)
        XCTAssertEqual(next.itemsPerSlice, budget.itemsPerSlice)
    }
}

import XCTest
@testable import CoreModels

final class GlassPerformanceBudgetTests: XCTestCase {
    func testAppleTVHDIsBelowTheHardwareFloor() {
        let budget = GlassPerformanceBudget.forHardware(physicalMemoryBytes: 2 * 1024 * 1024 * 1024)
        XCTAssertFalse(budget.hardwareAllowsGlass)
        XCTAssertTrue(budget.reducesTransparency)
    }

    func testAppleTV4KMeetsTheHardwareFloor() {
        let budget = GlassPerformanceBudget.forHardware(physicalMemoryBytes: 3 * 1024 * 1024 * 1024)
        XCTAssertTrue(budget.hardwareAllowsGlass)
        XCTAssertFalse(budget.reducesTransparency)
    }

    func testUnknownMemoryFailsOpen() {
        XCTAssertTrue(GlassPerformanceBudget.forHardware(physicalMemoryBytes: 0).hardwareAllowsGlass)
    }

    func testDolbyVisionIsDemandingAtAnySize() {
        XCTAssertTrue(
            GlassPerformanceBudget.contentIsDemanding(
                hdrFormat: .dolbyVision, width: 1920, bitrate: 8_000_000
            )
        )
    }

    func testFourKHDRIsDemanding() {
        XCTAssertTrue(
            GlassPerformanceBudget.contentIsDemanding(
                hdrFormat: .hdr10, width: 3840, bitrate: nil
            )
        )
    }

    func testFourKSDRIsNotDemanding() {
        XCTAssertFalse(
            GlassPerformanceBudget.contentIsDemanding(
                hdrFormat: .sdr, width: 3840, bitrate: 12_000_000
            )
        )
    }

    func testRemuxBitrateIsDemandingRegardlessOfFormat() {
        XCTAssertTrue(
            GlassPerformanceBudget.contentIsDemanding(
                hdrFormat: .sdr, width: 1920, bitrate: 80_000_000
            )
        )
    }

    func testUnknownSourceIsNotDemanding() {
        XCTAssertFalse(
            GlassPerformanceBudget.contentIsDemanding(hdrFormat: nil, width: nil, bitrate: nil)
        )
        XCTAssertFalse(GlassPerformanceBudget.contentIsDemanding(source: nil))
    }

    func testProviderDolbyVisionTokenIsRead() {
        var video = MediaSourceMetadata.VideoStream()
        video.videoRangeType = "DOVI"
        video.width = 3840
        var source = MediaSourceMetadata()
        source.video = video
        XCTAssertTrue(GlassPerformanceBudget.contentIsDemanding(source: source))
    }

    func testProviderDolbyVisionProfileIsRead() {
        var video = MediaSourceMetadata.VideoStream()
        video.dolbyVisionProfile = 5
        var source = MediaSourceMetadata()
        source.video = video
        XCTAssertTrue(GlassPerformanceBudget.contentIsDemanding(source: source))
    }

    func testEngineProbeDrivesShareWithNoProviderMetadata() {
        let result = GlassPerformanceBudget.demand(
            for: nil,
            resolvedRange: .dolbyVision,
            probedWidth: 3840
        )
        XCTAssertTrue(result.isDemanding)
        XCTAssertTrue(result.isHDR)
    }

    func testEngineProbeOverridesProviderMetadata() {
        var video = MediaSourceMetadata.VideoStream()
        video.videoRange = "SDR"
        video.width = 1920
        var source = MediaSourceMetadata()
        source.video = video
        let result = GlassPerformanceBudget.demand(
            for: source,
            resolvedRange: .dolbyVision,
            probedWidth: 3840
        )
        XCTAssertTrue(result.isDemanding)
    }

    func testProbedSDRKeepsGlass() {
        let result = GlassPerformanceBudget.demand(
            for: nil,
            resolvedRange: .sdr,
            probedWidth: 3840
        )
        XCTAssertFalse(result.isDemanding)
        XCTAssertFalse(result.isHDR)
    }

    func testOrdinarySourceKeepsGlass() {
        var video = MediaSourceMetadata.VideoStream()
        video.videoRange = "SDR"
        video.width = 1920
        video.bitrate = 6_000_000
        var source = MediaSourceMetadata()
        source.video = video
        XCTAssertFalse(GlassPerformanceBudget.contentIsDemanding(source: source))
    }

    func testContentSuspensionIsIndependentOfHardware() {
        var budget = GlassPerformanceBudget(hardwareAllowsGlass: true)
        XCTAssertFalse(budget.reducesTransparency)
        budget.contentIsDemanding = true
        XCTAssertTrue(budget.reducesTransparency)
        budget.contentIsDemanding = false
        XCTAssertFalse(budget.reducesTransparency)
    }

    func testExplicitOnRetainsItsTransparencyOverride() {
        XCTAssertFalse(
            TransparencyPreference.on.reducesTransparency(
                systemReduceTransparency: true
            )
        )
    }

    func testSystemPreferenceHonoursAccessibility() {
        XCTAssertTrue(
            TransparencyPreference.system.reducesTransparency(
                systemReduceTransparency: true
            )
        )
        XCTAssertFalse(
            TransparencyPreference.system.reducesTransparency(
                systemReduceTransparency: false
            )
        )
    }

    func testExplicitOffStaysReduced() {
        XCTAssertTrue(
            TransparencyPreference.off.reducesTransparency(
                systemReduceTransparency: false
            )
        )
    }
}

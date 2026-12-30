import XCTest
@testable import FeaturePlayback

final class ScrubGeometryTests: XCTestCase {
    #if canImport(SwiftUI)
    func testLiveTouchPreviewCapPreservesLargerVODPreviewAndFitsSmallViewports() {
        for viewport in [CGSize(width: 844, height: 390), CGSize(width: 390, height: 844),
                         CGSize(width: 1024, height: 768)] {
            let live = PlayerTouchLayout.scrubPreviewSize(availableSize: viewport, maximumWidth: 180)
            let vod = PlayerTouchLayout.scrubPreviewSize(availableSize: viewport)
            XCTAssertEqual(live.width, 180)
            XCTAssertEqual(live.height, 101.25)
            XCTAssertGreaterThan(vod.width, live.width)
            XCTAssertLessThanOrEqual(vod.width, 360)
        }
        let narrow = PlayerTouchLayout.scrubPreviewSize(
            availableSize: CGSize(width: 200, height: 300), maximumWidth: 180
        )
        XCTAssertEqual(narrow.width, 158)
        XCTAssertEqual(PlayerTouchLayout.scrubPreviewSize(availableSize: .zero, maximumWidth: 180), .zero)
    }
    #endif

    private let tuning = ScrubGeometry.Tuning(
        baseSecondsPerPoint: 0.18,
        accelOnsetSpeed: 500,
        accelSaturationSpeed: 3500,
        maxAccelMultiplier: 6)
    private let duration = 3600.0

    func testNoAccelerationBelowOnsetSpeed() {
        let mult = ScrubGeometry.accelerationMultiplier(
            speedPointsPerSecond: 200, tuning: tuning)
        XCTAssertEqual(mult, 1, accuracy: 0.0001)

        let delta = ScrubGeometry.scrubDeltaSeconds(
            translationDeltaPoints: 100, speedPointsPerSecond: 200, tuning: tuning)
        XCTAssertEqual(delta, 100 * 0.18, accuracy: 0.0001)
    }

    func testGainReachesCeilingAtSaturation() {
        let mult = ScrubGeometry.accelerationMultiplier(
            speedPointsPerSecond: 3500, tuning: tuning)
        XCTAssertEqual(mult, tuning.maxAccelMultiplier, accuracy: 0.0001)
    }

    func testGainIsHalfwayAtMidpointSpeed() {
        let midSpeed = (tuning.accelOnsetSpeed + tuning.accelSaturationSpeed) / 2
        let mult = ScrubGeometry.accelerationMultiplier(
            speedPointsPerSecond: midSpeed, tuning: tuning)
        XCTAssertEqual(mult, 1 + (tuning.maxAccelMultiplier - 1) * 0.5, accuracy: 0.0001)
    }

    func testAccelerationMonotonicInSpeed() {
        var previous = 0.0
        for speed in stride(from: 0.0, through: 12000, by: 250) {
            let mult = ScrubGeometry.accelerationMultiplier(
                speedPointsPerSecond: speed, tuning: tuning)
            XCTAssertGreaterThanOrEqual(mult, previous)
            previous = mult
        }
    }

    func testAccelerationCapped() {
        let mult = ScrubGeometry.accelerationMultiplier(
            speedPointsPerSecond: 1_000_000, tuning: tuning)
        XCTAssertEqual(mult, tuning.maxAccelMultiplier, accuracy: 0.0001)
    }

    func testFastFlickReachesMuchFurtherThanSlowDrag() {
        let slow = ScrubGeometry.scrubDeltaSeconds(
            translationDeltaPoints: 300, speedPointsPerSecond: 200, tuning: tuning)
        let fast = ScrubGeometry.scrubDeltaSeconds(
            translationDeltaPoints: 300, speedPointsPerSecond: 5000, tuning: tuning)
        XCTAssertGreaterThan(fast, slow * 5)
    }

    func testAdvanceIsDirectional() {
        let back = ScrubGeometry.advance(
            scrubSeconds: 1000, translationDeltaPoints: -50,
            speedPointsPerSecond: 100, tuning: tuning, duration: duration)
        XCTAssertLessThan(back, 1000)

        let forward = ScrubGeometry.advance(
            scrubSeconds: 1000, translationDeltaPoints: 50,
            speedPointsPerSecond: 100, tuning: tuning, duration: duration)
        XCTAssertGreaterThan(forward, 1000)
    }

    func testAdvanceClampsToZeroAndDuration() {
        let low = ScrubGeometry.advance(
            scrubSeconds: 10, translationDeltaPoints: -100000,
            speedPointsPerSecond: 8000, tuning: tuning, duration: duration)
        XCTAssertEqual(low, 0, accuracy: 0.0001)

        let high = ScrubGeometry.advance(
            scrubSeconds: duration - 5, translationDeltaPoints: 100000,
            speedPointsPerSecond: 8000, tuning: tuning, duration: duration)
        XCTAssertEqual(high, duration, accuracy: 0.0001)
    }

    func testAccumulatedDragMatchesSingleEquivalentDrag() {
        let speed = 300.0
        var accumulated = 1000.0
        for _ in 0..<60 {
            accumulated = ScrubGeometry.advance(
                scrubSeconds: accumulated, translationDeltaPoints: 5,
                speedPointsPerSecond: speed, tuning: tuning, duration: duration)
        }
        let single = ScrubGeometry.advance(
            scrubSeconds: 1000, translationDeltaPoints: 300,
            speedPointsPerSecond: speed, tuning: tuning, duration: duration)
        XCTAssertEqual(accumulated, single, accuracy: 0.0001)
    }
}

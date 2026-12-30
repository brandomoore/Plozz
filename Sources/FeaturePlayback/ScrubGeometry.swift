import Foundation

enum ScrubGeometry {
    struct Tuning: Equatable {
        var baseSecondsPerPoint: Double
        var accelOnsetSpeed: Double
        var accelSaturationSpeed: Double
        var maxAccelMultiplier: Double
    }

    static func accelerationMultiplier(
        speedPointsPerSecond speed: Double,
        tuning: Tuning
    ) -> Double {
        let lo = tuning.accelOnsetSpeed
        let hi = max(lo + 1, tuning.accelSaturationSpeed)
        let t = min(max((speed - lo) / (hi - lo), 0), 1)
        let smooth = t * t * (3 - 2 * t)
        return 1 + (tuning.maxAccelMultiplier - 1) * smooth
    }

    static func scrubDeltaSeconds(
        translationDeltaPoints dx: Double,
        speedPointsPerSecond speed: Double,
        tuning: Tuning
    ) -> TimeInterval {
        dx * tuning.baseSecondsPerPoint
            * accelerationMultiplier(speedPointsPerSecond: speed, tuning: tuning)
    }

    static func advance(
        scrubSeconds: TimeInterval,
        translationDeltaPoints dx: Double,
        speedPointsPerSecond speed: Double,
        tuning: Tuning,
        duration: TimeInterval
    ) -> TimeInterval {
        let next = scrubSeconds + scrubDeltaSeconds(
            translationDeltaPoints: dx, speedPointsPerSecond: speed, tuning: tuning)
        return min(max(0, next), duration)
    }
}

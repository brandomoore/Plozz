import CoreModels
import Foundation

/// Includes the still-art lead-in only when a trailer is ready.
public enum HeroTrailerTimeline {
    public static let leadIn: TimeInterval = 3

    public static func duration(
        autoAdvanceSeconds: Int,
        mode: HeroBackgroundMode,
        trailerDuration: TimeInterval
    ) -> TimeInterval {
        if mode == .trailer, trailerDuration > 0 {
            return leadIn + trailerDuration
        }
        return Double(autoAdvanceSeconds)
    }
}

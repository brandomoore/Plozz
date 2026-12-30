import CoreGraphics
import Foundation

public struct HeroGaugeState: Equatable, Sendable {
    public let fraction: CGFloat
    public let remaining: TimeInterval?

    public init(fraction: CGFloat, remaining: TimeInterval?) {
        self.fraction = fraction
        self.remaining = remaining
    }

    /// During a transition the view points to the incoming slide but dwellStart still belongs
    /// to the outgoing slide.
    public static func resolve(
        autoAdvance: Bool,
        dwellStart: Date,
        dwellDuration: TimeInterval,
        now: Date,
        isTransitioning: Bool = false,
        trailerElapsed: Double? = nil,
        trailerDuration: Double? = nil
    ) -> HeroGaugeState {
        guard autoAdvance else { return HeroGaugeState(fraction: 1, remaining: nil) }

        if let trailerDuration, let trailerElapsed,
           trailerDuration > 0, trailerElapsed.isFinite, trailerElapsed >= 0 {
            let fraction = clamp(CGFloat(trailerElapsed / trailerDuration))
            return HeroGaugeState(
                fraction: fraction,
                remaining: max(0, trailerDuration - trailerElapsed)
            )
        }

        let duration = max(dwellDuration, 1)
        let elapsed = now.timeIntervalSince(dwellStart)
        guard !isTransitioning, elapsed < duration else {
            return HeroGaugeState(fraction: 0, remaining: duration)
        }
        return HeroGaugeState(
            fraction: clamp(CGFloat(elapsed / duration)),
            remaining: max(0, duration - elapsed)
        )
    }

    private static func clamp(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), 1)
    }
}

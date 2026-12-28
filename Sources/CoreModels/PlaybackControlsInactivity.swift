import Foundation
import os

/// Local to this device, unlike the profile's choice of when controls may hide.
public enum PlaybackControlsDelay {
    public enum Trigger: Sendable {
        case initialPresentation, playPause, interaction
    }

    public static let storageKey = "com.plozz.controlsAutoHideSeconds"
    public static let range = 0.0...10.0
    public static let options = Array(stride(from: range.lowerBound, through: range.upperBound, by: 0.25))
    public static let sliderStep = 0.05

    public static func sliderValue(_ value: Double) -> Double {
        (value / sliderStep).rounded() * sliderStep
    }

    public static func interactionDelay(for seconds: TimeInterval) -> TimeInterval {
        max(seconds, PlaybackControlsInactivity.defaultGrace)
    }

    public static func seconds(after trigger: Trigger, in defaults: UserDefaults = .standard) -> TimeInterval {
        guard let stored = defaults.object(forKey: storageKey) else { return PlaybackControlsInactivity.defaultGrace }
        guard let seconds = stored as? Double, range.contains(seconds),
              abs(seconds - sliderValue(seconds)) < 0.000001 else {
            Logger(subsystem: "com.plozz.app", category: "settings")
                .error("Invalid controls delay; using the default.")
            return PlaybackControlsInactivity.defaultGrace
        }
        // A short delay on Play must not dismiss controls the viewer just opened.
        return trigger == .interaction ? interactionDelay(for: seconds) : seconds
    }
}

public struct PlaybackControlsInactivity: Equatable, Sendable {
    public static let defaultGrace: TimeInterval = 4
    public private(set) var lastInteractionAt: TimeInterval?

    public init() {}

    public mutating func recordInteraction(at time: TimeInterval) {
        lastInteractionAt = max(lastInteractionAt ?? time, time)
    }

    public func remainingDelay(
        startedAt: TimeInterval,
        now: TimeInterval,
        grace: TimeInterval = PlaybackControlsInactivity.defaultGrace
    ) -> TimeInterval {
        max(0, max(startedAt, lastInteractionAt ?? startedAt) + grace - now)
    }
}

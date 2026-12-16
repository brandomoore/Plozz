import Foundation
import os

/// Local to this device, unlike the profile's choice of when controls may hide.
public enum PlaybackControlsDelay {
    public static let storageKey = "com.plozz.controlsAutoHideSeconds"
    public static let range = 0.0...10.0
    public static let step = 0.25
    public static let options = Array(stride(from: range.lowerBound, through: range.upperBound, by: step))

    public static func seconds(in defaults: UserDefaults = .standard) -> TimeInterval {
        guard let stored = defaults.object(forKey: storageKey) else { return PlaybackControlsInactivity.defaultGrace }
        guard let seconds = stored as? Double, options.contains(seconds) else {
            Logger(subsystem: "com.plozz.app", category: "settings")
                .error("Invalid controls delay; using the default.")
            return PlaybackControlsInactivity.defaultGrace
        }
        return seconds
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

import Foundation

public enum WatchProgressMath {
    package static func knownDuration(
        engineDuration: TimeInterval,
        controlsDuration: TimeInterval,
        itemRuntime: TimeInterval?
    ) -> TimeInterval? {
        let candidates = [engineDuration, controlsDuration, itemRuntime ?? 0]
        return candidates.first { $0.isFinite && $0 > 0 }
    }

    public static func watchedPercent(
        position: TimeInterval,
        engineDuration: TimeInterval,
        itemRuntime: TimeInterval?
    ) -> Double {
        guard position.isFinite, position >= 0 else { return 0 }
        let duration = (engineDuration.isFinite && engineDuration > 0)
            ? engineDuration
            : itemRuntime
        guard let duration, duration > 0 else { return 0 }
        return min(max(position / duration * 100, 0), 100)
    }
}

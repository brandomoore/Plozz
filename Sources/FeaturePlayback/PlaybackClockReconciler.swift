import Foundation

enum PlaybackClockReconciler {
    struct EngineSnapshot: Equatable {
        var currentTime: TimeInterval
        var duration: TimeInterval
        var bufferedPosition: TimeInterval
        var isPaused: Bool
        var isLoading = false
    }

    struct Resolution: Equatable {
        var duration: TimeInterval?
        var currentSeconds: TimeInterval?
        var clearPendingSeek: Bool
        var bufferedSeconds: TimeInterval?
        var isPaused: Bool?
        var shouldEvaluateSkip: Bool
    }

    /// An exact seek can land one second ahead at the next keyframe. The release tolerance must
    /// exceed that or the playhead can stay pinned.
    static let pendingSeekReleaseTolerance: TimeInterval = 1.25

    static func reconcile(
        snapshot: EngineSnapshot,
        isScrubbing: Bool,
        pendingSeekTarget: TimeInterval?,
        isResumeConfirming: Bool
    ) -> Resolution {
        let duration: TimeInterval? = snapshot.duration > 0 ? snapshot.duration : nil

        guard !isScrubbing else {
            return Resolution(
                duration: duration,
                currentSeconds: nil,
                clearPendingSeek: false,
                bufferedSeconds: nil,
                isPaused: nil,
                shouldEvaluateSkip: false)
        }

        // The engine reports zero while rebuilding. Using that clock for a scrub or skip
        // would jump to the start of the title.
        guard !snapshot.isLoading else {
            return Resolution(
                duration: duration,
                currentSeconds: nil,
                clearPendingSeek: false,
                bufferedSeconds: nil,
                isPaused: isResumeConfirming ? nil : snapshot.isPaused,
                shouldEvaluateSkip: false)
        }

        var currentSeconds: TimeInterval?
        var clearPendingSeek = false
        if let pending = pendingSeekTarget {
            if abs(snapshot.currentTime - pending) < pendingSeekReleaseTolerance {
                clearPendingSeek = true
                currentSeconds = snapshot.currentTime
            }
        } else {
            currentSeconds = snapshot.currentTime
        }

        let isPaused: Bool? = isResumeConfirming ? nil : snapshot.isPaused

        return Resolution(
            duration: duration,
            currentSeconds: currentSeconds,
            clearPendingSeek: clearPendingSeek,
            bufferedSeconds: snapshot.bufferedPosition,
            isPaused: isPaused,
            shouldEvaluateSkip: true)
    }
}

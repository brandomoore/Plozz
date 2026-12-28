#if canImport(AVFoundation)
import CoreGraphics
import Foundation

/// The gesture *state machine* around the scrub transfer function — extracted
/// from `PlayerInputViewController.handlePan` so its fragile semantics are
/// unit-tested rather than discovered on a TV.
///
/// It owns only the per-gesture interpretation: locking a pan to an axis past a
/// dead-zone, the "pause to seek" gate, low-pass-filtering the jittery recogniser
/// velocity that drives scrub acceleration, and distinguishing a deliberate
/// landing from a mid-traversal flick on lift. The point→seconds math stays in
/// ``ScrubGeometry``; the UIKit recogniser reading and the side effects
/// (begin/commit scrub, reveal controls, seek) stay in the view controller,
/// which just applies the outcomes this returns.
struct ScrubGestureInterpreter {
    static let flickBridgeWindow: Duration = .milliseconds(300)
    enum Axis: Equatable { case undecided, horizontal, verticalIgnored }

    /// What the host controller should do for one `.changed` pan sample.
    enum PanOutcome: Equatable {
        /// Still deciding the axis (travel below the dead-zone, or a vertical lean
        /// short of `verticalNavigationDistance`), or a suppressed vertical drag —
        /// do nothing this sample.
        case ignore
        /// Consume a possible directional move on Live TV without locking the axis.
        case pendingHorizontal
        /// A deliberate downward swipe — reveal the Info card.
        case enterControlBar
        /// A deliberate upward swipe — use the same destination as an Up press.
        case moveUp
        /// Pause-to-seek gate: a horizontal swipe while playing with seek-without-
        /// pausing off — flash the transport for feedback and suppress the gesture.
        case flashAndSuppress
        /// Advance the scrub head by `deltaPoints` at `smoothedSpeed`. On the
        /// sample that first locks horizontal, exactly one of `beginScrub` /
        /// `continueTraversal` is true (a fresh session vs. resuming a flick-bridged
        /// one); both are false on every later sample. The first sample excludes
        /// only the dead-zone distance, not movement coalesced before delivery.
        case advance(deltaPoints: Double, smoothedSpeed: Double,
                     beginScrub: Bool, continueTraversal: Bool)
    }

    /// What the host controller should do when the gesture ends.
    enum EndOutcome: Equatable {
        case none
        /// Discard the preview without moving the playhead.
        case cancel
        /// A deliberate landing — commit the seek (and resume) immediately.
        case commit
        /// A fast flick — keep the scrub session alive and bridge to a possible
        /// follow-up swipe instead of seeking now.
        case bridgeCommit
    }

    /// Distance (points) a touch must travel before we lock to an axis.
    let axisDeadZone: Double
    /// Vertical travel (points) before a swipe leaves the scrub surface for the
    /// controls. Longer than the dead-zone so a horizontal swipe whose first
    /// delivered sample still leans vertical can lock horizontal on a later one.
    let verticalNavigationDistance: Double
    private let opensInfoOnSwipeDown: Bool
    private static let protectedSwipeDistance = 90.0
    private static let protectedDirectionRatio = 1.5
    private static let minimumSeekContact: TimeInterval = 0.050
    private static let briefFlickDuration: TimeInterval = 0.100

    private static func isClearSwipe(along: Double, across: Double) -> Bool {
        abs(along) >= protectedSwipeDistance && abs(along) >= protectedDirectionRatio * abs(across)
    }

    /// EMA weight at the 60 Hz reference cadence. Actual samples are weighted by
    /// elapsed time, so matching 24 Hz video does not slow the acceleration ramp.
    let speedSmoothing: Double
    /// Lift speed (points/sec) at or above which a scrub is treated as a
    /// mid-traversal flick (defer the commit) rather than a deliberate landing.
    let flickCommitThreshold: Double

    private(set) var axis: Axis = .undecided
    private var contactDuration: TimeInterval = 0
    private var earlyCrossingX: Double?
    private var playingSwipeDirection: FloatingPointSign?
    private var lastTranslationY: Double = 0
    /// The pan `translation.x` from the previous scrub sample. Each sample scrubs
    /// by the increment since this value, seeded at the dead-zone boundary so
    /// delayed delivery cannot discard most or all of a short swipe.
    private var lastTranslationX: Double = 0
    /// Low-pass-filtered pan speed (points/sec). Reset to 0 only when a fresh
    /// scrub begins, so a flick-bridged continuation carries its momentum.
    private var smoothedSpeed: Double = 0

    init(axisDeadZone: Double = 18,
         verticalNavigationDistance: Double = 54,
         opensInfoOnSwipeDown: Bool = true,
         speedSmoothing: Double = 0.25,
         flickCommitThreshold: Double = 1000) {
        precondition((0...1).contains(speedSmoothing))
        self.axisDeadZone = axisDeadZone
        self.verticalNavigationDistance = verticalNavigationDistance
        self.opensInfoOnSwipeDown = opensInfoOnSwipeDown
        self.speedSmoothing = speedSmoothing
        self.flickCommitThreshold = flickCommitThreshold
    }

    /// Resets the per-gesture axis lock at `.began`. Deliberately leaves
    /// `smoothedSpeed` intact so a multi-swipe traversal keeps its momentum.
    mutating func begin() {
        axis = .undecided
        contactDuration = 0
        earlyCrossingX = nil
        playingSwipeDirection = nil
        lastTranslationX = 0
    }

    /// Interprets one `.changed` pan sample. `isScrubbing`/`seekWithoutPausing`/
    /// `isPaused` are the model flags read at the moment the axis is decided.
    mutating func changed(
        translationX: Double,
        translationY: Double,
        velocityX: Double,
        isScrubbing: Bool,
        seekWithoutPausing: Bool,
        isPaused: Bool,
        elapsed: TimeInterval = 1.0 / 60.0
    ) -> PanOutcome {
        precondition(elapsed.isFinite && elapsed >= 0)
        var beginScrub = false
        var continueTraversal = false

        contactDuration += elapsed
        if axis == .undecided {
            let absX = abs(translationX)
            let absY = abs(translationY)
            // Wait for a clear directional signal before committing to an axis.
            guard max(absX, absY) >= axisDeadZone else { return .ignore }
            if absX >= absY {
                // Gate only entry. Keep the original dead-zone origin so a deliberate
                // swipe (even one delivered entirely on lift) retains its travel.
                if !isScrubbing, !isPaused, seekWithoutPausing {
                    guard Self.isClearSwipe(along: absX, across: absY) else { return .pendingHorizontal }
                    // A brush can clear the entire distance in one sample. A resting
                    // finger or a stationary lift must not confirm that early jump.
                    if let previous = earlyCrossingX, previous.sign != translationX.sign {
                        return .pendingHorizontal
                    }
                    if contactDuration < Self.minimumSeekContact {
                        if let previous = earlyCrossingX, abs(previous) > absX { return .pendingHorizontal }
                        earlyCrossingX = translationX
                        return .pendingHorizontal
                    }
                    if let earlyCrossingX, absX - abs(earlyCrossingX) < axisDeadZone {
                        return .pendingHorizontal
                    }
                    playingSwipeDirection = translationX.sign
                }
                axis = .horizontal
                if isScrubbing {
                    // Continuing a multi-swipe traversal — a previous flick left
                    // the session alive with a commit pending.
                    continueTraversal = true
                } else if !seekWithoutPausing, !isPaused {
                    // Pause-to-seek mode while playing: a horizontal swipe neither
                    // seeks nor pauses; flash the transport and suppress the rest.
                    axis = .verticalIgnored
                    return .flashAndSuppress
                } else {
                    beginScrub = true
                    smoothedSpeed = 0
                }
                lastTranslationX = translationX < 0 ? -axisDeadZone : axisDeadZone
            } else {
                // Leaving the surface needs more travel than a scrub. UIKit can deliver
                // a right swipe's first sample while it still leans downward; locking
                // there opened Info and the rest of the swipe moved focus to Cast.
                guard absY >= verticalNavigationDistance else { return .ignore }
                // Keep diagonal thumb rolls undecided so they can still become a seek.
                if translationY > 0, opensInfoOnSwipeDown {
                    guard Self.isClearSwipe(along: absY, across: absX) else { return .ignore }
                }
                axis = .verticalIgnored
                if translationY < 0 { return .moveUp }
                return opensInfoOnSwipeDown ? .enterControlBar : .ignore
            }
        }

        guard axis == .horizontal else { return .ignore }

        let dx = translationX - lastTranslationX
        lastTranslationX = translationX
        lastTranslationY = translationY
        let rawSpeed = abs(velocityX)
        let weight = 1 - pow(1 - speedSmoothing, elapsed * 60)
        smoothedSpeed += (rawSpeed - smoothedSpeed) * weight
        return .advance(deltaPoints: dx, smoothedSpeed: smoothedSpeed,
                        beginScrub: beginScrub, continueTraversal: continueTraversal)
    }

    /// Interprets the gesture ending. `gestureEnded` is true for `.ended` (a real
    /// lift) and false for `.cancelled`/`.failed`. Always clears the axis lock.
    mutating func ended(gestureEnded: Bool, velocityX: Double, isScrubbing: Bool) -> EndOutcome {
        defer { axis = .undecided }
        guard axis == .horizontal, isScrubbing else { return .none }
        guard gestureEnded else { return .cancel }
        let flick = abs(velocityX) >= flickCommitThreshold
        if let playingSwipeDirection {
            // Judge the finger, not the accelerated preview. A quick brush can
            // cross the entry threshold and then roll back or veer off-axis.
            if abs(lastTranslationX) <= axisDeadZone { return .cancel }
            if flick, contactDuration < Self.briefFlickDuration {
                guard lastTranslationX.sign == playingSwipeDirection,
                      Self.isClearSwipe(along: lastTranslationX, across: lastTranslationY) else { return .cancel }
            }
        }
        return flick ? .bridgeCommit : .commit
    }
}
#endif

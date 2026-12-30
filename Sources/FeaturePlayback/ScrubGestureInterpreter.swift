#if canImport(AVFoundation)
import CoreGraphics
import Foundation

struct ScrubGestureInterpreter {
    static let flickBridgeWindow: Duration = .milliseconds(300)
    enum Axis: Equatable { case undecided, horizontal, verticalIgnored }

    enum PanOutcome: Equatable {
        case ignore
        case pendingHorizontal
        case enterControlBar
        case moveUp
        case flashAndSuppress
        case advance(deltaPoints: Double, smoothedSpeed: Double,
                     beginScrub: Bool, continueTraversal: Bool)
    }

    enum EndOutcome: Equatable {
        case none
        case cancel
        case commit
        case bridgeCommit
    }

    let axisDeadZone: Double
    let verticalNavigationDistance: Double
    private let opensInfoOnSwipeDown: Bool
    private static let protectedSwipeDistance = 90.0
    private static let protectedDirectionRatio = 1.5
    private static let minimumSeekContact: TimeInterval = 0.050
    private static let briefFlickDuration: TimeInterval = 0.100

    private static func isClearSwipe(along: Double, across: Double) -> Bool {
        abs(along) >= protectedSwipeDistance && abs(along) >= protectedDirectionRatio * abs(across)
    }

    let speedSmoothing: Double
    let flickCommitThreshold: Double

    private(set) var axis: Axis = .undecided
    private var contactDuration: TimeInterval = 0
    private var earlyCrossingX: Double?
    private var playingSwipeDirection: FloatingPointSign?
    private var lastTranslationY: Double = 0
    /// UIKit can coalesce most of a short swipe into the first sample, so measure from the
    /// dead-zone boundary rather than that sample.
    private var lastTranslationX: Double = 0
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

    mutating func begin() {
        axis = .undecided
        contactDuration = 0
        earlyCrossingX = nil
        playingSwipeDirection = nil
        lastTranslationX = 0
    }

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
            guard max(absX, absY) >= axisDeadZone else { return .ignore }
            if absX >= absY {
                if !isScrubbing, !isPaused, seekWithoutPausing {
                    guard Self.isClearSwipe(along: absX, across: absY) else { return .pendingHorizontal }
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
                    continueTraversal = true
                } else if !seekWithoutPausing, !isPaused {
                    axis = .verticalIgnored
                    return .flashAndSuppress
                } else {
                    beginScrub = true
                    smoothedSpeed = 0
                }
                lastTranslationX = translationX < 0 ? -axisDeadZone : axisDeadZone
            } else {
                // UIKit can deliver a horizontal swipe with an initially downward
                // tilt, so leaving the scrub surface needs more travel than
                // starting a scrub.
                guard absY >= verticalNavigationDistance else { return .ignore }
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

    mutating func ended(gestureEnded: Bool, velocityX: Double, isScrubbing: Bool) -> EndOutcome {
        defer { axis = .undecided }
        guard axis == .horizontal, isScrubbing else { return .none }
        guard gestureEnded else { return .cancel }
        let flick = abs(velocityX) >= flickCommitThreshold
        if let playingSwipeDirection {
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

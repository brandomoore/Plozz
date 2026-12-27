import Foundation

/// A horizontal swipe through a live channel's rewind window, as VOD's scrub
/// surface does it: the playhead follows the finger (`preview`) and the seek is
/// made once, where it lifts (`commit`).
///
/// Kept free of UIKit so the axis lock and the seconds mapping are testable;
/// `LiveChannelTimelineScrubPan` feeds it the Siri Remote's pan samples.
struct LiveChannelTimelineScrub {
    /// Seconds behind live the scrub is showing; nil when not scrubbing.
    private(set) var behindLive: TimeInterval?
    private(set) var handledHorizontalPan = false
    private var startBehind: TimeInterval = 0
    // Native focus owns vertical moves here. Lock them out of scrubbing at the normal distance.
    private var gesture = ScrubGestureInterpreter(opensInfoOnSwipeDown: false)
    private var lastSpeed: Double = 0
    private var lastSampleTime: TimeInterval = 0
    private var continuingFlick = false
    private var gestureTuning = Self.tuning(windowSeconds: 0)

    var bridgesOnLift: Bool { behindLive != nil && lastSpeed >= gesture.flickCommitThreshold }

    mutating func begin(behindLive current: TimeInterval, continuingFlick: Bool = false) {
        startBehind = max(0, current)
        self.continuingFlick = continuingFlick
        handledHorizontalPan = false
        gesture.begin()
        lastSampleTime = 0
        lastSpeed = 0
        behindLive = nil
    }

    /// One pan sample. Right moves toward live (less behind).
    mutating func change(
        translationX: Double, translationY: Double, speed: Double, windowSeconds: TimeInterval,
        isArchive: Bool = false, seekWithoutPausing: Bool = true, isPaused: Bool = false,
        preventAccidentalTouches: Bool = true, contactDuration: TimeInterval
    ) {
        lastSpeed = speed
        let elapsed = max(0, contactDuration - lastSampleTime)
        lastSampleTime = contactDuration
        let outcome = gesture.changed(
            translationX: translationX, translationY: translationY, velocityX: speed,
            isScrubbing: continuingFlick || behindLive != nil, seekWithoutPausing: seekWithoutPausing,
            isPaused: isPaused, preventAccidentalTouches: preventAccidentalTouches,
            elapsed: elapsed
        )
        if outcome == .flashAndSuppress || outcome == .pendingHorizontal { handledHorizontalPan = true }
        guard case let .advance(dx, smoothedSpeed, _, _) = outcome else { return }
        handledHorizontalPan = true
        if behindLive == nil { gestureTuning = Self.tuning(windowSeconds: windowSeconds, isArchive: isArchive) }
        let delta = ScrubGeometry.scrubDeltaSeconds(
            translationDeltaPoints: dx, speedPointsPerSecond: smoothedSpeed,
            tuning: gestureTuning
        )
        behindLive = min(max((behindLive ?? startBehind) - delta, 0), max(0, windowSeconds))
    }

    /// The scrub's landing, or nil if the swipe never became one.
    mutating func end() -> TimeInterval? {
        defer { cancel() }
        return behindLive
    }

    mutating func cancel() {
        behindLive = nil
        gesture.begin()
    }

    /// Keep a normal swipe from consuming most of a newly tuned channel's history.
    private static func tuning(windowSeconds: TimeInterval, isArchive: Bool = false) -> ScrubGeometry.Tuning {
        let scale = min(max(windowSeconds / 7_200, 0.05), 1.6)
        let shortWindowGain = isArchive ? 1 : min(1, max(0, windowSeconds) / 30)
        return ScrubGeometry.Tuning(
            baseSecondsPerPoint: 0.18 * scale * shortWindowGain,
            accelOnsetSpeed: 500,
            accelSaturationSpeed: 3_500,
            maxAccelMultiplier: 5
        )
    }
}

#if os(tvOS)
import SwiftUI
import UIKit

/// The Siri Remote's touch surface while the timeline holds focus. Watches the
/// window like `LiveChannelRemotePresses`, without consuming or redirecting any
/// other input: focus still moves on a vertical swipe.
struct LiveChannelTimelineScrubPan: UIViewRepresentable {
    let isEnabled: Bool
    let began: () -> Void
    let changed: (_ translation: CGPoint, _ speed: Double, _ contactDuration: TimeInterval) -> Void
    let ended: (_ committed: Bool) -> Void

    func makeUIView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.isUserInteractionEnabled = false
        update(view)
        return view
    }

    func updateUIView(_ view: ObserverView, context: Context) { update(view) }

    static func dismantleUIView(_ view: ObserverView, coordinator: ()) { view.detach() }

    private func update(_ view: ObserverView) {
        view.isEnabled = isEnabled
        view.began = began
        view.changed = changed
        view.ended = ended
    }

    final class ObserverView: UIView, UIGestureRecognizerDelegate {
        var isEnabled = false {
            didSet { if !isEnabled, oldValue { recognizer?.isEnabled = false; recognizer?.isEnabled = true } }
        }
        var began: (() -> Void)?
        var changed: ((CGPoint, Double, TimeInterval) -> Void)?
        var ended: ((Bool) -> Void)?
        private var recognizer: UIPanGestureRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            let pan = PlayerSurfacePanGestureRecognizer(target: self, action: #selector(pan(_:)))
            pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            pan.cancelsTouchesInView = false
            pan.delegate = self
            window.addGestureRecognizer(pan)
            recognizer = pan
        }

        func detach() {
            recognizer.map { $0.view?.removeGestureRecognizer($0) }
            recognizer = nil
        }

        @objc private func pan(_ gesture: PlayerSurfacePanGestureRecognizer) {
            guard isEnabled else { return }
            switch gesture.state {
            case .began, .changed, .ended:
                guard let start = gesture.contactStartTimestamp, let time = gesture.sampleTimestamp else { return }
                if gesture.state == .began { began?() }
                changed?(gesture.translation(in: gesture.view), Double(abs(gesture.velocity(in: gesture.view).x)), time - start)
                if gesture.state == .ended { ended?(true) }
            case .cancelled, .failed:
                ended?(false)
            default:
                break
            }

            func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
                isEnabled
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool { isEnabled }
    }
}
#endif

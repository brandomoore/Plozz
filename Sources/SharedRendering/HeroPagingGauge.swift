import Foundation
import QuartzCore

public enum HeroPagingGauge {
    public static let animationKey = "plozz.heroPagingGauge"

    public static func prepare(_ layer: CALayer, height: CGFloat, midY: CGFloat) {
        layer.anchorPoint = CGPoint(x: 0, y: 0.5)
        layer.position = CGPoint(x: 0, y: midY)
        layer.cornerRadius = height / 2
    }

    public static func width(
        fraction: CGFloat,
        trackWidth: CGFloat,
        height: CGFloat
    ) -> CGFloat {
        let clamped = min(max(fraction, 0), 1)
        return height + (trackWidth - height) * clamped
    }

    public static func setStatic(
        _ layer: CALayer,
        fraction: CGFloat,
        trackWidth: CGFloat,
        height: CGFloat
    ) {
        layer.removeAnimation(forKey: animationKey)
        layer.removeAnimation(forKey: collapseKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.bounds = CGRect(
            x: 0,
            y: 0,
            width: width(fraction: fraction, trackWidth: trackWidth, height: height),
            height: height
        )
        layer.opacity = 1
        CATransaction.commit()
    }

    /// A trailer can restart the clock at zero mid-slide, and the layer has no presentation
    /// copy outside the render tree. Project the existing ramp so the gauge never runs
    /// backward.
    public static func projectedFraction(
        from fraction: CGFloat,
        started: Date,
        remaining: TimeInterval,
        now: Date
    ) -> CGFloat {
        let clamped = min(max(fraction, 0), 1)
        guard remaining > 0 else { return 1 }
        let elapsed = now.timeIntervalSince(started)
        guard elapsed > 0 else { return clamped }
        let travelled = CGFloat(elapsed / remaining) * (1 - clamped)
        return min(clamped + travelled, 1)
    }

    public static func collapse(
        _ layer: CALayer,
        height: CGFloat,
        duration: TimeInterval
    ) {
        let onScreen = layer.presentation()?.bounds.width ?? layer.bounds.width
        layer.removeAnimation(forKey: animationKey)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.bounds = CGRect(x: 0, y: 0, width: 0, height: height)
        layer.opacity = 0
        CATransaction.commit()

        guard duration > 0, onScreen > 0 else { return }
        let shrink = CABasicAnimation(keyPath: "bounds.size.width")
        shrink.fromValue = onScreen
        shrink.toValue = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [shrink, fade]
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        group.isRemovedOnCompletion = true
        layer.add(group, forKey: collapseKey)
    }

    public static let collapseKey = "plozz.heroPagingGauge.collapse"

    public static func animate(
        _ layer: CALayer,
        from fraction: CGFloat,
        remaining: TimeInterval,
        trackWidth: CGFloat,
        height: CGFloat
    ) {
        let start = width(fraction: fraction, trackWidth: trackWidth, height: height)
        let end = width(fraction: 1, trackWidth: trackWidth, height: height)
        guard remaining > 0, start < end else {
            setStatic(layer, fraction: 1, trackWidth: trackWidth, height: height)
            return
        }

        layer.removeAnimation(forKey: animationKey)
        layer.removeAnimation(forKey: collapseKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.bounds = CGRect(x: 0, y: 0, width: end, height: height)
        layer.opacity = 1
        CATransaction.commit()

        let animation = CABasicAnimation(keyPath: "bounds.size.width")
        animation.fromValue = start
        animation.toValue = end
        animation.duration = remaining
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        animation.fillMode = .forwards
        layer.add(animation, forKey: animationKey)
    }
}

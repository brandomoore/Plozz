#if os(iOS) || os(tvOS)
import UIKit

enum VideoGlowTiming {
    static let fadeIn: TimeInterval = 3
}

/// A palette for the margins only. Never filter, resize, or duplicate the playing surface.
@MainActor
final class PlayerAmbientLighting {
    let layer = CAGradientLayer()
    private let margins = CAShapeLayer()
    private let horizontal = CAGradientLayer()
    private let vertical = CAGradientLayer()
    private var lastPicture: CGRect?
    private let sampler: VideoPreviewColorSampler

    init() {
        let gradient = layer
        sampler = VideoPreviewColorSampler { [weak gradient] in gradient?.updateVideoColors($0, visibleOpacity: 0.38) }
        layer.startPoint = CGPoint(x: 0, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 0.5)
        layer.opacity = 0
        layer.zPosition = 1
        layer.mask = margins
        margins.fillRule = .evenOdd
        horizontal.startPoint = CGPoint(x: 0, y: 0.5)
        horizontal.endPoint = CGPoint(x: 1, y: 0.5)
        vertical.startPoint = CGPoint(x: 0.5, y: 0)
        vertical.endPoint = CGPoint(x: 0.5, y: 1)
    }

    func update(in host: CALayer, picture: CGRect, engine: any VideoEngine) {
        if layer.superlayer !== host { host.addSublayer(layer) }
        if layer.frame != host.bounds || lastPicture != picture {
            lastPicture = picture
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.frame = host.bounds
            let bounds = layer.bounds
            let rect = picture.offsetBy(dx: -host.bounds.minX, dy: -host.bounds.minY).intersection(bounds)
            let path = CGMutablePath()
            path.addRect(bounds)
            if !rect.isEmpty { path.addRect(rect) }
            margins.frame = bounds
            margins.path = rect.isEmpty ? nil : path
            margins.mask = nil
            horizontal.mask = nil
            if !rect.isEmpty {
                let reach = min(bounds.width, bounds.height) * 0.6
                if rect.minX > 0 || rect.maxX < bounds.width {
                    setFalloff(horizontal, from: rect.minX, to: rect.maxX, length: bounds.width, reach: reach)
                    margins.mask = horizontal
                }
                if rect.minY > 0 || rect.maxY < bounds.height {
                    setFalloff(vertical, from: rect.minY, to: rect.maxY, length: bounds.height, reach: reach)
                    (margins.mask ?? margins).mask = vertical
                }
            }
            CATransaction.commit()
        }
        sampler.update(engine: engine, enabled: true)
    }

    private func setFalloff(_ gradient: CAGradientLayer, from near: CGFloat, to far: CGFloat,
                            length: CGFloat, reach: CGFloat) {
        // Clip a screen-sized falloff at the display edge rather than fitting a complete fade into each bar.
        let start = max(0, near - reach)
        let end = min(length, far + reach)
        gradient.frame = layer.bounds
        gradient.locations = [start, near, far, end].map { NSNumber(value: Double($0 / length)) }
        gradient.colors = [1 - (near - start) / reach, 1, 1, 1 - (end - far) / reach].map {
            UIColor(white: 1, alpha: max(0, $0)).cgColor
        }
    }

    func stop() {
        layer.removeFromSuperlayer()
        sampler.stop()
    }
}

extension CALayer {
    @MainActor
    func setVideoGlowOpacity(_ target: Float, animated: Bool, fadeIn: TimeInterval = VideoGlowTiming.fadeIn) {
        guard opacity != target else {
            if !animated { removeAnimation(forKey: "visibility") }
            return
        }
        let current = animation(forKey: "visibility") == nil ? opacity : presentation()?.opacity ?? opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        opacity = target
        CATransaction.commit()
        guard animated else { removeAnimation(forKey: "visibility"); return }
        let transition = CABasicAnimation(keyPath: "opacity")
        transition.fromValue = current
        transition.toValue = target
        transition.duration = target > 0 ? fadeIn : 0.6
        transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        add(transition, forKey: "visibility")
    }
}

extension CAGradientLayer {
    @MainActor
    func updateVideoColors(_ samples: [SIMD4<Float>], visibleOpacity: Float = 1, animated: Bool = true) {
        let animates = animated && !UIAccessibility.isReduceMotionEnabled
        let wasVisible = opacity > 0 || (animation(forKey: "visibility") != nil && (presentation()?.opacity ?? 0) > 0)
        // Palette updates must not restart or shorten the visibility ramp.
        let hasLight = !samples.isEmpty && (opacity > 0 || samples.contains { $0.w > 0 })
        setVideoGlowOpacity(hasLight ? visibleOpacity : 0, animated: animates)
        if samples.isEmpty && animates { return }
        let next = samples.map {
            UIColor(red: CGFloat($0.x), green: CGFloat($0.y), blue: CGFloat($0.z), alpha: CGFloat($0.w)).cgColor
        }
        let previous = colors as? [CGColor] ?? []
        if animates, previous == next { return }
        let displayed = presentation()?.colors as? [CGColor] ?? previous
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        colors = next.isEmpty ? nil : next
        CATransaction.commit()
        guard animates, wasVisible, !displayed.isEmpty, !next.isEmpty else { removeAnimation(forKey: "colors"); return }
        let transition = CABasicAnimation(keyPath: "colors")
        transition.fromValue = displayed
        transition.toValue = next
        transition.duration = 0.6
        add(transition, forKey: "colors")
    }
}
#endif

#if os(iOS) || os(tvOS)
import UIKit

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
        sampler = VideoPreviewColorSampler { [weak gradient] in gradient?.updateVideoColors($0) }
        layer.startPoint = CGPoint(x: 0, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 0.5)
        layer.opacity = 0.38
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

extension CAGradientLayer {
    @MainActor
    func updateVideoColors(_ samples: [SIMD4<Float>], animated: Bool = true) {
        let next = samples.map {
            UIColor(red: CGFloat($0.x), green: CGFloat($0.y), blue: CGFloat($0.z), alpha: CGFloat($0.w)).cgColor
        }
        let previous = colors as? [CGColor] ?? []
        let animates = animated && !UIAccessibility.isReduceMotionEnabled
        let transparent = { (colors: [CGColor]) in colors.map { UIColor(cgColor: $0).withAlphaComponent(0).cgColor } }
        let target = next.isEmpty && animates ? transparent(previous) : next
        if animates, previous == target { return }
        let displayed = presentation()?.colors as? [CGColor] ?? previous
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        colors = target.isEmpty ? nil : target
        CATransaction.commit()
        guard animates, !target.isEmpty else { removeAllAnimations(); return }
        let transition = CABasicAnimation(keyPath: "colors")
        transition.fromValue = displayed.isEmpty ? transparent(target) : displayed
        transition.toValue = target
        transition.duration = 0.6
        add(transition, forKey: "colors")
    }
}
#endif

#if os(iOS) || os(tvOS)
import UIKit

/// A palette for the margins only. Never filter, resize, or duplicate the playing surface.
@MainActor
final class PlayerAmbientLighting {
    let layer = CAGradientLayer()
    private let mask = CALayer()
    private let edges = (0..<4).map { _ in CAGradientLayer() }
    private var lastPicture: CGRect?
    private let sampler: VideoPreviewColorSampler

    init() {
        let gradient = layer
        sampler = VideoPreviewColorSampler { [weak gradient] in gradient?.updateVideoColors($0) }
        layer.startPoint = CGPoint(x: 0, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 0.5)
        layer.opacity = 0.38
        layer.zPosition = 1
        layer.mask = mask
        for edge in edges {
            edge.colors = [UIColor.white.cgColor, UIColor.clear.cgColor]
            mask.addSublayer(edge)
        }
    }

    func update(in host: CALayer, picture: CGRect, engine: any VideoEngine) {
        if layer.superlayer !== host { host.addSublayer(layer) }
        if layer.frame != host.bounds || lastPicture != picture {
            lastPicture = picture
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.frame = host.bounds
            mask.frame = layer.bounds
            let rect = picture.offsetBy(dx: -host.bounds.minX, dy: -host.bounds.minY)
            let bounds = layer.bounds
            let reach = min(bounds.width, bounds.height) * 0.3
            let top = min(reach, rect.minY), bottom = min(reach, bounds.maxY - rect.maxY)
            let left = min(reach, rect.minX), right = min(reach, bounds.maxX - rect.maxX)
            let frames = [
                CGRect(x: 0, y: rect.minY - top, width: bounds.width, height: top),
                CGRect(x: 0, y: rect.maxY, width: bounds.width, height: bottom),
                CGRect(x: rect.minX - left, y: rect.minY, width: left, height: rect.height),
                CGRect(x: rect.maxX, y: rect.minY, width: right, height: rect.height)
            ]
            let starts = [CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0),
                          CGPoint(x: 1, y: 0.5), CGPoint(x: 0, y: 0.5)]
            for (index, edge) in edges.enumerated() {
                edge.frame = frames[index]
                edge.startPoint = starts[index]
                edge.endPoint = CGPoint(x: 1 - edge.startPoint.x, y: 1 - edge.startPoint.y)
            }
            CATransaction.commit()
        }
        sampler.update(engine: engine, enabled: true)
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

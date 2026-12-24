#if os(macOS)
import AppKit
import CoreModels
import SwiftUI

/// Animate the complete detail column, including the hero's background extension.
/// The stack itself can pop immediately, keeping its native Back action and scroll state.
struct MacPageTransition: NSViewRepresentable {
    let stack: UUID
    let depth: Int
    let motion: MacPageMotion
    var sharesHomeHero = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction

    final class Anchor: NSView {
        var stack: UUID?
        var depth: Int?
        var sharesHomeHero = false
        weak var animatedLayer: CALayer?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        // A marker inside NavigationStack detaches with the root page. Resolve the
        // native split from its background instead, even on an already pushed stack.
        var detailLayer: CALayer? {
            var branch: NSView = self
            while let parent = branch.superview {
                for sibling in parent.subviews where sibling !== branch && !sibling.isHidden {
                    if let split = splitView(in: sibling) { return split.arrangedSubviews.last?.layer }
                }
                branch = parent
            }
            return nil
        }

        private func splitView(in view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView { return split }
            for child in view.subviews where !child.isHidden {
                if let split = splitView(in: child) { return split }
            }
            return nil
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ anchor: Anchor, context: Context) {
        defer { anchor.depth = depth; anchor.stack = stack; anchor.sharesHomeHero = sharesHomeHero }
        guard let previous = anchor.depth else { return }
        guard previous != depth || anchor.stack != stack || reduceMotion else { return }
        guard anchor.stack == stack, !reduceMotion, !context.transaction.disablesAnimations else {
            anchor.animatedLayer?.removeAnimation(forKey: kCATransition)
            anchor.animatedLayer?.removeAnimation(forKey: MacPageMotion.movementKey)
            anchor.animatedLayer = nil
            return
        }
        guard let layer = anchor.detailLayer else { return }
        anchor.animatedLayer = layer
        let handoff = (previous == 0 && depth == 1 && sharesHomeHero)
            || (previous == 1 && depth == 0 && anchor.sharesHomeHero)
        (handoff ? .dissolve : motion).animate(layer, forward: previous < depth, direction: direction)
    }
}

enum MacPageMotion: String {
    case dissolve, lift, glide

    static func key(namespace: String?) -> String {
        SettingsKey.scoped("com.plozz.mac.pageMotion", namespace: namespace)
    }

    fileprivate static let movementKey = "plozz.pageMovement"

    @MainActor func animate(_ layer: CALayer, forward: Bool, direction: LayoutDirection) {
        let fade = CATransition()
        fade.type = .fade
        // Hold the outgoing frame until the compositor starts blending the new page.
        fade.fillMode = .backwards
        fade.duration = self == .dissolve ? 0.22 : 0.26
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(fade, forKey: kCATransition)
        guard self != .dissolve else {
            layer.removeAnimation(forKey: Self.movementKey)
            return
        }
        let zoom = CABasicAnimation(keyPath: "sublayerTransform")
        zoom.fillMode = .backwards
        let bounds = layer.bounds
        // Scale about the entry edge rather than sliding a gap into the mirrored backdrop.
        let scaleDelta = min(0.07, 84 / max(1, bounds.width))
        let leading = forward == (direction == .leftToRight)
        let x = self == .glide ? (leading ? bounds.minX : bounds.maxX) : bounds.midX
        let y = self == .lift ? (forward ? bounds.maxY : bounds.minY) : bounds.midY
        var transform = CATransform3DMakeTranslation(-scaleDelta * x, -scaleDelta * y, 0)
        transform = CATransform3DScale(transform, 1 + scaleDelta, 1 + scaleDelta, 1)
        zoom.fromValue = transform
        zoom.toValue = layer.sublayerTransform
        zoom.duration = 0.46
        zoom.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.14, 0.18, 1)
        layer.add(zoom, forKey: Self.movementKey)
    }
}
#endif

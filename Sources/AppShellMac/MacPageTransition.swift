#if os(macOS)
import AppKit
import CoreModels
import SwiftUI

extension EnvironmentValues {
    @Entry var macHeroScroll: MacHeroScroll?
}

/// Align the incoming document while the column dissolves, then let it settle at
/// its native scroll position. Neither scroll view's actual offset changes.
@MainActor final class MacHeroScroll {
    fileprivate static let dissolveDuration = 0.15
    fileprivate weak var home: NSView?
    fileprivate weak var detail: NSView?
    private weak var column: CALayer?
    private weak var movingDocument: CALayer?
    private var pending: (toDetail: Bool, offset: CGFloat, interrupted: Bool)?

    fileprivate func cancel() {
        movingDocument?.removeAnimation(forKey: MacPageMotion.movementKey)
        movingDocument = nil
        pending = nil
    }

    fileprivate func begin(toDetail: Bool, in column: CALayer) {
        let source = toDetail ? home : detail
        var shift: CGFloat = 0
        if let movingDocument, movingDocument.animation(forKey: MacPageMotion.movementKey) != nil,
           let visible = movingDocument.presentation() {
            shift = visible.position.y - movingDocument.position.y
        }
        cancel()
        guard let source, source.window != nil, let scroll = source.enclosingScrollView else { return }
        let offset = max(0, scroll.contentView.bounds.minY - shift)
        guard offset < source.bounds.height else { return }
        // On a quick reversal a second dissolve would replay the model position
        // instead of the frame currently on screen. Continue from that frame instead.
        let interrupted = abs(shift) > 0.5
        if interrupted { column.removeAnimation(forKey: kCATransition) }
        self.column = column
        pending = (toDetail, offset, interrupted)
        align()
    }

    fileprivate func align() {
        guard let pending else { return }
        let destination = pending.toDetail ? detail : home
        guard let destination, destination.window != nil, destination.bounds.height > 0,
              let scroll = destination.enclosingScrollView,
              let layer = scroll.documentView?.layer else { return }
        self.pending = nil
        let offset = scroll.contentView.bounds.minY
        let distance = offset - pending.offset
        guard pending.interrupted || column?.animation(forKey: kCATransition) != nil,
              offset < destination.bounds.height, abs(distance) > 0.5 else { return }

        let shift = CABasicAnimation(keyPath: "position.y")
        shift.isAdditive = true
        shift.fromValue = distance
        shift.toValue = 0
        shift.fillMode = .backwards
        shift.beginTime = pending.interrupted ? 0 : Self.dissolveDuration
        shift.duration = 0.30
        shift.timingFunction = CAMediaTimingFunction(controlPoints: 0.34, 0, 0.18, 1)
        // Keep the delay relative to the compositor commit, not the start of layout.
        let group = CAAnimationGroup()
        group.animations = [shift]
        group.duration = shift.beginTime + shift.duration
        layer.add(group, forKey: MacPageMotion.movementKey)
        movingDocument = layer
    }
}

struct MacHeroScrollMarker: NSViewRepresentable {
    let scroll: MacHeroScroll
    let detail: Bool

    final class Marker: NSView {
        var input: MacHeroScrollMarker?

        func attach() {
            // SwiftUI also makes transient measurement views for the lazy Home stack.
            guard let input, window != nil else { return }
            if input.detail { input.scroll.detail = self } else { input.scroll.home = self }
            input.scroll.align()
        }

        // Retained Home already has a layer on reattachment. A new detail
        // document may not have one until its first in-window layout.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        override func layout() {
            super.layout()
            input?.scroll.align()
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        view.input = self
        view.attach()
    }
}

/// Animate the complete detail column, including the hero's background extension.
/// The stack itself can pop immediately, keeping its native Back action and scroll state.
struct MacPageTransition: NSViewRepresentable {
    let stack: UUID
    let depth: Int
    let motion: MacPageMotion
    var sharesHomeHero = false
    var heroScroll: MacHeroScroll?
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
        guard anchor.stack == stack, !reduceMotion, !context.transaction.disablesAnimations,
              let layer = anchor.detailLayer else {
            heroScroll?.cancel()
            anchor.animatedLayer?.removeAnimation(forKey: kCATransition)
            anchor.animatedLayer?.removeAnimation(forKey: MacPageMotion.movementKey)
            anchor.animatedLayer = nil
            return
        }
        anchor.animatedLayer = layer
        let handoff = (previous == 0 && depth == 1 && sharesHomeHero)
            || (previous == 1 && depth == 0 && anchor.sharesHomeHero)
        (handoff ? .dissolve : motion).animate(layer, forward: previous < depth, direction: direction,
                                              fadeDuration: handoff ? MacHeroScroll.dissolveDuration : nil)
        if handoff { heroScroll?.begin(toDetail: previous < depth, in: layer) }
        else { heroScroll?.cancel() }
    }
}

enum MacPageMotion: String {
    case dissolve, lift, glide

    static func key(namespace: String?) -> String {
        SettingsKey.scoped("com.plozz.mac.pageMotion", namespace: namespace)
    }

    fileprivate static let movementKey = "plozz.pageMovement"

    @MainActor func animate(_ layer: CALayer, forward: Bool, direction: LayoutDirection, fadeDuration: CFTimeInterval? = nil) {
        let fade = CATransition()
        fade.type = .fade
        // Hold the outgoing frame until the compositor starts blending the new page.
        fade.fillMode = .backwards
        fade.duration = fadeDuration ?? (self == .dissolve ? 0.22 : 0.26)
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

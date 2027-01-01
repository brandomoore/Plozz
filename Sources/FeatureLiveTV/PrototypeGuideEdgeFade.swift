#if os(tvOS)
import CoreGraphics

struct PrototypeGuideEdgeFade: Equatable {
    var before = false
    var after = false

    private static let tolerance: CGFloat = 0.5
    private static let endSlack: CGFloat = rampWidth / 2

    init(before: Bool = false, after: Bool = false) {
        self.before = before
        self.after = after
    }

    init(logicalOffset: CGFloat, maximumOffset: CGFloat) {
        before = logicalOffset > Self.tolerance
        after = logicalOffset < maximumOffset - Self.endSlack
    }

    var isActive: Bool { before || after }

    var rulerStrengths: (leading: CGFloat, trailing: CGFloat) { (before ? 1 : 0, 0) }

    static let rampWidth: CGFloat = 48
    private static let samples = 12

    static func rampAlphas(strength: CGFloat) -> [CGFloat] {
        (0...samples).map { step in
            let u = CGFloat(step) / CGFloat(samples)
            return 1 - strength * (1 - u * u * (3 - 2 * u))
        }
    }

    struct Layout: Equatable {
        struct Ramp: Equatable {
            var frame: CGRect
            var edgeOnLeft: Bool
        }
        var solids: [CGRect]
        var leading: Ramp
        var trailing: Ramp
        var trailingInset: CGFloat = 0
    }

    static func layout(width: CGFloat, height: CGFloat, pinnedWidth: CGFloat, isRTL: Bool,
                       ramp: CGFloat = rampWidth, pixelScale: CGFloat = 1, trailingInset: CGFloat = 0) -> Layout {
        func snap(_ x: CGFloat) -> CGFloat { (x * pixelScale).rounded() / pixelScale }
        let pinned = snap(min(max(0, pinnedWidth), max(0, width)))
        let w = snap(max(0, width))
        let inset = min(snap(max(0, trailingInset)), max(0, w - pinned))
        let r = snap(min(ramp, max(0, width - pinned - inset) / 2))
        func box(_ x0: CGFloat, _ x1: CGFloat) -> CGRect { CGRect(x: x0, y: 0, width: max(0, x1 - x0), height: height) }
        if isRTL {
            let edge = w - pinned
            return Layout(
                solids: [box(inset + r, edge - r), box(edge, w)],
                leading: .init(frame: box(edge - r, edge), edgeOnLeft: false),
                trailing: .init(frame: box(inset, inset + r), edgeOnLeft: true),
                trailingInset: inset)
        }
        return Layout(
            solids: [box(0, pinned), box(pinned + r, w - inset - r)],
            leading: .init(frame: box(pinned, pinned + r), edgeOnLeft: true),
            trailing: .init(frame: box(w - inset - r, w - inset), edgeOnLeft: false),
            trailingInset: inset)
    }

    func exemption(for focused: CGRect?, in layout: Layout) -> CGRect? {
        guard before, let focused, !focused.isEmpty else { return nil }
        let ramp = layout.leading.frame
        let minX = max(focused.minX, ramp.minX), maxX = min(focused.maxX, ramp.maxX)
        guard maxX > minX else { return nil }
        return CGRect(x: minX, y: focused.minY, width: maxX - minX, height: focused.height)
    }

    func alpha(at x: CGFloat, in layout: Layout, width: CGFloat? = nil, isRTL: Bool = false) -> CGFloat {
        if layout.trailingInset > 0, let width,
           isRTL ? x < layout.trailingInset : x >= width - layout.trailingInset { return 0 }
        if layout.solids.contains(where: { $0.minX <= x && x < $0.maxX }) { return 1 }
        for (piece, shown) in [(layout.leading, before), (layout.trailing, after)] where piece.frame.minX <= x && x < piece.frame.maxX {
            let alphas = Self.rampAlphas(strength: shown ? 1 : 0)
            let t = (x - piece.frame.minX) / max(piece.frame.width, 0.0001)
            let u = piece.edgeOnLeft ? t : 1 - t
            let position = u * CGFloat(alphas.count - 1)
            let low = min(alphas.count - 2, Int(position))
            return alphas[low] + (alphas[low + 1] - alphas[low]) * (position - CGFloat(low))
        }
        return 1
    }
}

import UIKit

final class GuideEdgeFadeContainer: UIView {
    private let clipView = UIView()
    private let content: UIView
    private let maskRoot = CALayer()
    private let solids = [CALayer(), CALayer()]
    private let leadingRamp = CAGradientLayer()
    private let trailingRamp = CAGradientLayer()
    private(set) var fade = PrototypeGuideEdgeFade()
    private var pinnedWidth: CGFloat = 0
    private var isRTL = false
    private var trailingInset: CGFloat = 0
    private var laidOut: PrototypeGuideEdgeFade.Layout?
    private var focusedFrame: CGRect?
    private var exempt: CGRect?
    private let exemptLayer: CALayer = {
        let layer = CALayer()
        layer.backgroundColor = UIColor.white.cgColor
        layer.edgeAntialiasingMask = []
        return layer
    }()

    init(content: UIView) {
        self.content = content
        super.init(frame: .zero)
        for piece in solids {
            piece.backgroundColor = UIColor.white.cgColor
            piece.edgeAntialiasingMask = []
            maskRoot.addSublayer(piece)
        }
        for ramp in [leadingRamp, trailingRamp] {
            ramp.startPoint = CGPoint(x: 0, y: 0.5)
            ramp.endPoint = CGPoint(x: 1, y: 0.5)
            ramp.edgeAntialiasingMask = []
            maskRoot.addSublayer(ramp)
        }
        maskRoot.addSublayer(exemptLayer)
        exemptLayer.isHidden = true
        clipView.backgroundColor = .clear
        clipView.clipsToBounds = true
        addSubview(clipView)
        clipView.addSubview(content)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var frame: CGRect { didSet { syncContent() } }
    override var bounds: CGRect { didSet { syncContent() } }

    private func syncContent() {
        let inset = min(max(0, trailingInset), max(0, bounds.width))
        let clipFrame = CGRect(
            x: isRTL ? inset : 0, y: 0,
            width: max(0, bounds.width - inset), height: bounds.height)
        if clipView.frame != clipFrame { clipView.frame = clipFrame }
        let contentFrame = CGRect(
            x: isRTL ? -inset : 0, y: 0,
            width: bounds.width, height: bounds.height)
        if content.frame != contentFrame { content.frame = contentFrame }
    }

    func apply(_ newFade: PrototypeGuideEdgeFade, pinnedWidth: CGFloat, trailingInset: CGFloat = 0, isRTL: Bool,
               focused: CGRect? = nil, animated: Bool) {
        focusedFrame = focused
        let geometryStable = pinnedWidth == self.pinnedWidth && isRTL == self.isRTL && trailingInset == self.trailingInset
        if geometryStable, newFade == fade {
            guard newFade.isActive else { return }
            let next = newFade.exemption(for: focused, in: laidOut ?? currentLayout())
            guard next != exempt else { return }
            exempt = next
            writeExemption()
            return
        }
        let geometryChanged = pinnedWidth != self.pinnedWidth || isRTL != self.isRTL
            || trailingInset != self.trailingInset
        fade = newFade
        exempt = nil
        self.pinnedWidth = pinnedWidth
        self.trailingInset = trailingInset
        self.isRTL = isRTL
        if geometryChanged { syncContent() }
        refresh(animated: animated && !geometryChanged)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        syncContent()
        guard needsMask, maskRoot.frame != bounds else { return }
        refresh(animated: false)
    }

    private func currentLayout() -> PrototypeGuideEdgeFade.Layout {
        let scale = max(1, window?.screen.scale ?? traitCollection.displayScale)
        return PrototypeGuideEdgeFade.layout(
            width: bounds.width, height: bounds.height, pinnedWidth: pinnedWidth, isRTL: isRTL, pixelScale: scale,
            trailingInset: trailingInset)
    }

    private func writeExemption() {
        guard layer.mask === maskRoot else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let exempt {
            exemptLayer.frame = exempt
            exemptLayer.isHidden = false
        } else {
            exemptLayer.isHidden = true
        }
        CATransaction.commit()
    }

    private var needsMask: Bool { fade.isActive }

    private func refresh(animated: Bool) {
        guard needsMask else {
            if layer.mask != nil { layer.mask = nil }
            return
        }
        let scale = max(1, window?.screen.scale ?? traitCollection.displayScale)
        let layout = PrototypeGuideEdgeFade.layout(
            width: bounds.width, height: bounds.height, pinnedWidth: pinnedWidth, isRTL: isRTL, pixelScale: scale,
            trailingInset: trailingInset)
        let attaching = layer.mask !== maskRoot
        CATransaction.begin()
        if animated && !attaching {
            CATransaction.setAnimationDuration(0.1)
        } else {
            CATransaction.setDisableActions(true)
        }
        if laidOut != layout || attaching {
            laidOut = layout
            maskRoot.frame = bounds
            for (piece, frame) in zip(solids, layout.solids) { piece.frame = frame }
            leadingRamp.frame = layout.leading.frame
            trailingRamp.frame = layout.trailing.frame
        }
        let leadingAlphas = PrototypeGuideEdgeFade.rampAlphas(strength: fade.before ? 1 : 0)
        let trailingAlphas = PrototypeGuideEdgeFade.rampAlphas(strength: fade.after ? 1 : 0)
        func colors(_ alphas: [CGFloat], edgeOnLeft: Bool) -> [CGColor] {
            (edgeOnLeft ? alphas : alphas.reversed()).map { UIColor(white: 1, alpha: $0).cgColor }
        }
        leadingRamp.colors = colors(leadingAlphas, edgeOnLeft: layout.leading.edgeOnLeft)
        trailingRamp.colors = colors(trailingAlphas, edgeOnLeft: layout.trailing.edgeOnLeft)
        if attaching { layer.mask = maskRoot }
        CATransaction.commit()
        exempt = fade.exemption(for: focusedFrame, in: layout)
        writeExemption()
    }
}
#endif

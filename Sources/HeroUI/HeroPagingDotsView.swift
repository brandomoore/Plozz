#if canImport(UIKit)
import SwiftUI
import UIKit
import CoreUI
import FeatureHomeCore

public final class HeroPagingDotsView: UIView {
    public struct Configuration: Equatable {
        public var count: Int
        public var activeIndex: Int
        public var autoAdvance: Bool
        public var gaugeFraction: CGFloat
        public var gaugeRemaining: TimeInterval?
        public var rampID: String

        public init(
            count: Int,
            activeIndex: Int,
            autoAdvance: Bool,
            gaugeFraction: CGFloat,
            gaugeRemaining: TimeInterval?,
            rampID: String
        ) {
            self.count = count
            self.activeIndex = activeIndex
            self.autoAdvance = autoAdvance
            self.gaugeFraction = gaugeFraction
            self.gaugeRemaining = gaugeRemaining
            self.rampID = rampID
        }
    }

    private typealias Metrics = HeroPagingIndicatorMetrics

    private var dotLayers: [Int: CALayer] = [:]
    private var fillLayers: [Int: CALayer] = [:]
    private var configuration: Configuration?
    private var tint: UIColor = .white
    private var statedRamp: (id: String, fraction: CGFloat, remaining: TimeInterval, at: Date)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    public func apply(_ configuration: Configuration, tint: UIColor) {
        let previous = self.configuration
        let tintChanged = self.tint != tint
        self.configuration = configuration
        self.tint = tint

        let pageChanged = previous?.activeIndex != configuration.activeIndex
            || previous?.count != configuration.count
        if previous?.count != configuration.count { invalidateIntrinsicContentSize() }
        layoutDots(animated: pageChanged && previous != nil, tintChanged: tintChanged)

        let rampChanged = previous?.rampID != configuration.rampID
        let gaugeChanged = pageChanged
            || rampChanged
            || previous?.gaugeRemaining != configuration.gaugeRemaining
            || previous?.autoAdvance != configuration.autoAdvance
        if gaugeChanged { refreshGauge(restarting: pageChanged || rampChanged) }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        layoutDots(animated: false, tintChanged: true)
        refreshGauge(restarting: false)
    }

    public override var intrinsicContentSize: CGSize {
        CGSize(width: contentWidth(), height: Metrics.dotSize)
    }

    private func contentWidth() -> CGFloat {
        guard let configuration, configuration.count > 0 else { return 0 }
        let visible = min(configuration.count, Metrics.maxVisible)
        let others = CGFloat(max(visible - 1, 0))
        return others * Metrics.dotSize
            + Metrics.activeWidth
            + others * Metrics.dotSpacing
    }

    // MARK: Layout

    private struct Slot {
        let dot: HeroPagingDots.Dot
        let frame: CGRect
        let isActive: Bool
    }

    private func slots() -> [Slot] {
        guard let configuration, configuration.count > 0, bounds.height > 0 else {
            return []
        }
        let layout = HeroPagingDots.layout(
            count: configuration.count,
            index: configuration.activeIndex,
            maxVisible: Metrics.maxVisible,
            edgeShrink: Metrics.edgeShrink
        )
        var totalWidth: CGFloat = 0
        for dot in layout {
            let isActive = dot.index == configuration.activeIndex
            totalWidth += isActive ? Metrics.activeWidth : Metrics.dotSize
        }
        totalWidth += Metrics.dotSpacing * CGFloat(max(layout.count - 1, 0))

        var x = ((bounds.width - totalWidth) / 2).rounded()
        var result: [Slot] = []
        for dot in layout {
            let isActive = dot.index == configuration.activeIndex
            let slotWidth = isActive ? Metrics.activeWidth : Metrics.dotSize
            let scale = Metrics.scale(for: dot.size)
            let size = CGSize(
                width: isActive ? Metrics.activeWidth : Metrics.dotSize * scale,
                height: isActive ? Metrics.dotSize : Metrics.dotSize * scale
            )
            let frame = CGRect(
                x: x + (slotWidth - size.width) / 2,
                y: (bounds.height - size.height) / 2,
                width: size.width,
                height: size.height
            )
            result.append(Slot(dot: dot, frame: frame, isActive: isActive))
            x += slotWidth + Metrics.dotSpacing
        }
        return result
    }

    private func layoutDots(animated: Bool, tintChanged: Bool) {
        let slots = self.slots()
        let liveIndices = Set(slots.map(\.dot.index))

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(Metrics.morphDuration)
            CATransaction.setAnimationTimingFunction(
                CAMediaTimingFunction(name: .easeInEaseOut)
            )
        }

        for slot in slots {
            let dotLayer = dotLayers[slot.dot.index] ?? makeDotLayer(at: slot.frame)
            if dotLayers[slot.dot.index] == nil {
                dotLayers[slot.dot.index] = dotLayer
                layer.addSublayer(dotLayer)
            }
            if tintChanged {
                dotLayer.backgroundColor = tint.withAlphaComponent(0.28).cgColor
            }
            dotLayer.frame = slot.frame
            dotLayer.cornerRadius = slot.frame.height / 2
            dotLayer.opacity = 1

            let fill = fillLayers[slot.dot.index] ?? makeFillLayer(in: dotLayer)
            if fillLayers[slot.dot.index] == nil {
                fillLayers[slot.dot.index] = fill
            }
            if tintChanged { fill.backgroundColor = tint.cgColor }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            HeroPagingGauge.prepare(
                fill,
                height: slot.frame.height,
                midY: slot.frame.height / 2
            )
            CATransaction.commit()
            let isCollapsing = fill.animation(forKey: HeroPagingGauge.collapseKey) != nil
            if slot.isActive {
                fill.isHidden = false
                fill.opacity = 1
            } else if animated, !fill.isHidden, !isCollapsing {
                HeroPagingGauge.collapse(
                    fill,
                    height: slot.frame.height,
                    duration: Metrics.morphDuration
                )
            } else if !isCollapsing {
                fill.isHidden = true
                HeroPagingGauge.setStatic(
                    fill,
                    fraction: 0,
                    trackWidth: slot.frame.width,
                    height: slot.frame.height
                )
            }
        }

        for (index, dotLayer) in dotLayers where !liveIndices.contains(index) {
            dotLayers[index] = nil
            fillLayers[index] = nil
            if animated {
                dotLayer.opacity = 0
                CATransaction.setCompletionBlock { dotLayer.removeFromSuperlayer() }
            } else {
                dotLayer.removeFromSuperlayer()
            }
        }

        CATransaction.commit()
    }

    private func makeDotLayer(at frame: CGRect) -> CALayer {
        let dotLayer = CALayer()
        dotLayer.frame = frame
        dotLayer.cornerRadius = frame.height / 2
        dotLayer.backgroundColor = tint.withAlphaComponent(0.28).cgColor
        dotLayer.opacity = 0
        return dotLayer
    }

    private func makeFillLayer(in dotLayer: CALayer) -> CALayer {
        let fill = CALayer()
        fill.backgroundColor = tint.cgColor
        fill.isHidden = true
        dotLayer.addSublayer(fill)
        return fill
    }

    // MARK: Gauge

    private func refreshGauge(restarting: Bool) {
        guard let configuration,
              let active = slots().first(where: \.isActive),
              let fill = fillLayers[active.dot.index] else { return }

        fill.isHidden = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        HeroPagingGauge.prepare(
            fill,
            height: active.frame.height,
            midY: active.frame.height / 2
        )
        CATransaction.commit()

        guard configuration.autoAdvance, let remaining = configuration.gaugeRemaining else {
            statedRamp = nil
            HeroPagingGauge.setStatic(
                fill,
                fraction: configuration.autoAdvance ? configuration.gaugeFraction : 1,
                trackWidth: active.frame.width,
                height: active.frame.height
            )
            return
        }
        let now = Date()
        var fraction = configuration.gaugeFraction
        if !restarting, let stated = statedRamp, stated.id == configuration.rampID {
            fraction = max(
                fraction,
                HeroPagingGauge.projectedFraction(
                    from: stated.fraction,
                    started: stated.at,
                    remaining: stated.remaining,
                    now: now
                )
            )
        }
        statedRamp = (configuration.rampID, fraction, remaining, now)
        HeroPagingGauge.animate(
            fill,
            from: fraction,
            remaining: remaining,
            trackWidth: active.frame.width,
            height: active.frame.height
        )
    }
}
#endif

public struct HeroPagingDotsRepresentable: UIViewRepresentable {
    public let configuration: HeroPagingDotsView.Configuration
    public let tint: UIColor

    public init(
        configuration: HeroPagingDotsView.Configuration,
        tint: UIColor
    ) {
        self.configuration = configuration
        self.tint = tint
    }

    public func makeUIView(context: Context) -> HeroPagingDotsView {
        let view = HeroPagingDotsView(frame: .zero)
        view.apply(configuration, tint: tint)
        return view
    }

    public func updateUIView(_ view: HeroPagingDotsView, context: Context) {
        view.apply(configuration, tint: tint)
    }
}

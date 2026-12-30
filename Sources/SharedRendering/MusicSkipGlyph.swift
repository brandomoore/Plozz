// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
import SwiftUI

package enum MusicSkipDirection {
    case forward, backward

    var sign: CGFloat { self == .forward ? 1 : -1 }
}

package struct MusicSkipGlyph<Arrow: View, Stop: View>: View {
    let size: CGFloat
    let travel: MusicSkipDirection
    let direction: MusicSkipDirection
    let generation: Int
    let arrow: Arrow
    let stop: Stop
    package enum Shape { case arrowAndBar, doubleArrow }
    let shape: Shape
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    package init(size: CGFloat, travel: MusicSkipDirection, direction: MusicSkipDirection, generation: Int,
                 arrow: Arrow, stop: Stop, shape: Shape) {
        self.size = size
        self.travel = travel
        self.direction = direction
        self.generation = generation
        self.arrow = arrow
        self.stop = stop
        self.shape = shape
    }

    @State private var run = 0

    private var unit: CGFloat { size / 24 }
    private var split: CGFloat { shape == .doubleArrow ? 0.5 : 19 / 24 }
    private var exit: CGFloat { shape == .doubleArrow ? 12 : 16 }
    private var entry: CGFloat { exit + 1 }

    private var exitEnds: Double { 0.55 }
    private var entryBegins: Double { 0.3 }

    package var body: some View {
        Color.clear
            .frame(width: size, height: size)
            .keyframeAnimator(initialValue: 0.0, trigger: run) { content, progress in
                content.overlay { glyph(reduceMotion ? 0 : progress) }
            } keyframes: { _ in
                MoveKeyframe(0.0)
                SpringKeyframe(1.0, spring: .init(response: 0.425, dampingRatio: 0.8))
            }
            .onChange(of: generation) { _, _ in
                guard travel == direction, !reduceMotion else { return }
                run &+= 1
            }
    }

    private func glyph(_ progress: Double) -> some View {
        ZStack {
            departingArrow(ramp(progress, from: 0, to: exitEnds))
            arrivingArrow(progress)
            endBar(progress)
        }
        .scaleEffect(x: travel.sign, y: 1)
    }

    private func departingArrow(_ exitProgress: Double) -> some View {
        arrow
            .scaleEffect(1 - ramp(exitProgress, from: 0.15, to: 0.9),
                         anchor: tipAnchor)
            .offset(x: exit * unit * exitProgress)
            .opacity(1 - ramp(exitProgress, from: 0.55, to: 0.88))
            .frame(width: size, height: size)
            .mask { barClip }
    }

    private func arrivingArrow(_ handover: Double) -> some View {
        arrow
            .scaleEffect(ramp(handover, from: entryBegins, to: 0.94))
            .offset(x: -entry * unit
                * (1 - ramp(handover, from: entryBegins, to: 1)))
    }

    private var tipAnchor: UnitPoint { UnitPoint(x: shape == .doubleArrow ? 0.5 : 16.5 / 24, y: 0.5) }

    private var barClip: some View {
        LinearGradient(
            stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: split),
                .init(color: .clear, location: split),
                .init(color: .clear, location: 1),
            ],
            startPoint: .leading, endPoint: .trailing
        )
    }

    private func endBar(_ handover: Double) -> some View {
        let hit = impact(handover)
        return stop
            .scaleEffect(x: 1 - 0.18 * hit, y: 1 + 0.14 * hit, anchor: .center)
            .offset(x: 1.1 * unit * hit)
    }

    private func impact(_ handover: Double) -> Double {
        let window = ramp(handover, from: 0.05, to: 0.55)
        guard window > 0, window < 1 else { return 0 }
        return pow(sin(.pi * window), 1.5)
    }

    private func ramp(_ value: Double, from start: Double, to end: Double) -> Double {
        min(1, max(0, (value - start) / (end - start)))
    }
}

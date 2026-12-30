#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit
import CoreModels
import CoreUI

struct MusicFormatBadge: View {
    let quality: PlaybackQuality
    @ScaledMetric(relativeTo: .caption) private var scale: CGFloat = 1

    var body: some View {
        if let format = quality.detectedFormat {
            let label: Text = switch format {
            case .atmos: Text(verbatim: "Atmos")
            case .lossless: Text(quality.headline)
            case .codec(let name): Text(verbatim: name)
            }
            HStack(spacing: 4 * scale) {
                Image(systemName: symbol(for: format))
                    .accessibilityHidden(true)
                label
            }
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(.primary.opacity(0.85))
            .padding(.horizontal, 7 * scale)
            .padding(.vertical, 2 * scale)
            .background(.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 5 * scale))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Audio format \(label)"))
            .accessibilityValue(Text(verbatim: quality.detail ?? ""))
        }
    }

    private func symbol(for format: PlaybackQuality.DetectedFormat) -> String {
        switch format {
        case .atmos: "dot.radiowaves.left.and.right"
        case .lossless: "waveform.path"
        case .codec: quality.isDirectPlay ? "waveform" : "arrow.triangle.2.circlepath"
        }
    }
}

@MainActor
@Observable
final class MusicScrubModel {
    var duration: TimeInterval = 0
    var currentSeconds: TimeInterval = 0

    var isScrubbing = false
    var scrubSeconds: TimeInterval = 0
    var isFocused = false

    var onCommit: ((TimeInterval) -> Void)?

    var displaySeconds: TimeInterval { isScrubbing ? scrubSeconds : currentSeconds }

    var progressFraction: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, displaySeconds / duration))
    }
}

private enum MusicScrubGeometry {
    static func accelerationMultiplier(speed: Double) -> Double {
        let onset = 500.0, saturation = 3500.0, maxMultiplier = 5.0
        let t = min(max((speed - onset) / (saturation - onset), 0), 1)
        let smooth = t * t * (3 - 2 * t)
        return 1 + (maxMultiplier - 1) * smooth
    }

    static func advance(
        scrubSeconds: TimeInterval,
        dx: Double,
        speed: Double,
        duration: TimeInterval
    ) -> TimeInterval {
        let durationScale = min(max(duration / 1800, 0.25), 1.0)
        let baseSecondsPerPoint = 0.18 * durationScale
        let delta = dx * baseSecondsPerPoint * accelerationMultiplier(speed: speed)
        return min(max(0, scrubSeconds + delta), duration)
    }
}

struct MusicScrubSurface: UIViewRepresentable {
    let model: MusicScrubModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> FocusableSurfaceView {
        let view = FocusableSurfaceView()
        view.backgroundColor = .clear
        view.onFocusChange = { focused in
            context.coordinator.model.isFocused = focused
        }
        let pan = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePan(_:))
        )
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ uiView: FocusableSurfaceView, context: Context) {
        context.coordinator.model = model
    }

    final class FocusableSurfaceView: UIView {
        var onFocusChange: ((Bool) -> Void)?
        override var canBecomeFocused: Bool { true }
        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
            onFocusChange?(context.nextFocusedView === self)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var model: MusicScrubModel
        private var lastTranslationX: CGFloat = 0
        private var smoothedSpeed: Double = 0

        init(model: MusicScrubModel) { self.model = model }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard model.duration > 0, let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                model.isScrubbing = true
                model.scrubSeconds = model.currentSeconds
                lastTranslationX = gesture.translation(in: view).x
                smoothedSpeed = 0
            case .changed:
                let translationX = gesture.translation(in: view).x
                let dx = Double(translationX - lastTranslationX)
                lastTranslationX = translationX
                let rawSpeed = abs(Double(gesture.velocity(in: view).x))
                smoothedSpeed += (rawSpeed - smoothedSpeed) * 0.25
                model.scrubSeconds = MusicScrubGeometry.advance(
                    scrubSeconds: model.scrubSeconds,
                    dx: dx,
                    speed: smoothedSpeed,
                    duration: model.duration
                )
            case .ended, .cancelled, .failed:
                if model.isScrubbing {
                    let target = model.scrubSeconds
                    model.onCommit?(target)
                    if gesture.state == .ended, target != model.currentSeconds {
                        TouchFeedback.shared.emit(.selection)
                    }
                    model.currentSeconds = target
                    model.isScrubbing = false
                }
            default:
                break
            }
        }
    }
}

struct MusicScrubBar: View {
    let model: MusicScrubModel
    var suppressProgressAnimation: Bool = false
    /// An invisible or offscreen scrubber can still receive directional clicks on tvOS, so
    /// remove it until focus settles.
    var isFocusable: Bool = true

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let focused = model.isFocused
            let fraction = max(0, min(1, model.progressFraction))
            let knobX = width * CGFloat(fraction)
            let barHeight: CGFloat = focused ? 18 : 10
            let knobWidth: CGFloat = focused ? 8 : 4
            let knobHeight: CGFloat = focused ? (model.isScrubbing ? 44 : 36) : barHeight

            ZStack(alignment: .leading) {
                glassTrack(height: barHeight)
                UnevenRoundedRectangle(
                    topLeadingRadius: barHeight / 2,
                    bottomLeadingRadius: barHeight / 2,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 0,
                    style: .continuous
                )
                    .fill(.white.opacity(focused ? 0.85 : 0.5))
                    .frame(width: max(knobWidth, knobX), height: barHeight)
                RoundedRectangle(cornerRadius: knobWidth / 2, style: .continuous)
                    .fill(.white)
                    .frame(width: knobWidth, height: knobHeight)
                    .offset(x: knobX - knobWidth / 2)
                    .shadow(radius: 4)
            }
            .frame(maxHeight: .infinity, alignment: .center)
            .animation(.easeOut(duration: 0.18), value: focused)
            .animation(.easeOut(duration: 0.12), value: model.isScrubbing)
            .animation((model.isScrubbing || suppressProgressAnimation) ? nil : .spring(response: 0.34, dampingFraction: 0.85), value: knobX)
            .overlay { if isFocusable { MusicScrubSurface(model: model) } }
        }
    }

    @ViewBuilder
    private func glassTrack(height: CGFloat) -> some View {
        if #available(tvOS 26.0, iOS 26.0, *) {
            Capsule()
                .fill(.clear)
                .frame(height: height)
                .glassEffect(.regular, in: Capsule())
        } else {
            Capsule()
                .fill(.white.opacity(0.22))
                .frame(height: height)
        }
    }
}
#endif

#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public extension View {
    func plozzCardFocusLift(
        isFocused: Bool,
        cornerRadius: CGFloat,
        outlineScale: CGFloat,
        outlineReach: CGFloat = 0
    ) -> some View {
        modifier(CardFocusTreatmentModifier(
            isFocused: isFocused,
            cornerRadius: cornerRadius,
            outlineScale: outlineScale,
            outlineReach: outlineReach
        ))
    }

    func plozzCardFocusTransition(
        isFocused: Bool,
        focusedZIndex: Double = 2,
        animates: Bool = true
    ) -> some View {
        modifier(CardFocusTransitionSelector(
            isFocused: isFocused,
            focusedZIndex: focusedZIndex,
            animates: animates
        ))
    }
}

private struct CardFocusTreatmentModifier: ViewModifier {
    let isFocused: Bool
    let cornerRadius: CGFloat
    let outlineScale: CGFloat
    let outlineReach: CGFloat
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    func body(content: Content) -> some View {
        if focusStyle.usesSystemEffect {
            content
        } else {
            content.modifier(CardFocusLiftModifier(
                isFocused: isFocused, cornerRadius: cornerRadius,
                outlineScale: outlineScale, outlineReach: outlineReach
            ))
        }
    }
}

// MARK: - Lift

private struct CardFocusLiftModifier: ViewModifier {
    let isFocused: Bool
    let cornerRadius: CGFloat
    let outlineScale: CGFloat
    let outlineReach: CGFloat

    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var measuredSize: CGSize = .zero
    @State private var framing = CardFraming()
    @State private var lean: CGVector = .zero
    @State private var hasLeaned = false
    /// SwiftUI coalesces two writes to lean in one turn. Schedule the unwind separately or the
    /// tilt never appears.
    @State private var arrival = 0

    private var isHighlight: Bool { focusStyle == .highlight }
    private var leansOnArrival: Bool { isHighlight && !reduceMotion }

    private var measuresSize: Bool { isHighlight && outlineReach > 0 }

    private var scale: CGFloat {
        guard !reduceMotion else { return 1 }
        guard isHighlight else { return outlineScale }
        return PlozzTheme.Metrics.highlightFocusScale(
            outlineScale: outlineScale,
            contentSize: measuredSize,
            outlineReach: outlineReach
        )
    }

    func body(content: Content) -> some View {
        content
            .modifier(CardSizeReader(isEnabled: measuresSize, size: $measuredSize))
            .background {
                if leansOnArrival && isFocused {
                    Color.clear
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .global)
                        } action: { frame in
                            framing.frame = frame
                            guard !hasLeaned, frame != .zero else { return }
                            hasLeaned = true
                            applyArrivalLean(from: frame)
                        }
                }
            }
            .overlay {
                if isHighlight && isFocused {
                    CardFocusSheen(cornerRadius: cornerRadius, animates: !reduceMotion)
                        .transition(.opacity)
                }
            }
            .scaleEffect(isFocused ? scale : 1)
            .modifier(CardArrivalLean(lean: lean, isEnabled: leansOnArrival))
            .onChange(of: isFocused) { _, focused in
                guard leansOnArrival else { return }
                if focused {
                    hasLeaned = false
                } else {
                    CardFocusMomentum.shared.depart(from: framing.frame)
                    hasLeaned = false
                    lean = .zero
                }
            }
            .task(id: arrival) { await unwindLean() }
    }

    private func applyArrivalLean(from frame: CGRect) {
        guard let travel = CardFocusMomentum.shared.arrive(at: frame) else {
            lean = .zero
            return
        }
        var immediate = Transaction()
        immediate.disablesAnimations = true
        withTransaction(immediate) {
            lean = travel
            arrival &+= 1
        }
    }

    private func unwindLean() async {
        guard lean != .zero else { return }
        withAnimation(
            PlozzTheme.Metrics.cardFocusAnimation(
                isFocused: true,
                focusStyle: focusStyle,
                reduceMotion: reduceMotion
            )
        ) {
            lean = .zero
        }
    }
}

private final class CardFraming {
    var frame: CGRect = .zero
}

private struct CardArrivalLean: ViewModifier {
    let lean: CGVector
    let isEnabled: Bool

    private var magnitude: CGFloat { max(abs(lean.dx), abs(lean.dy)) }

    func body(content: Content) -> some View {
        let leaning = isEnabled && magnitude > 0
        return content.rotation3DEffect(
            .degrees(leaning ? PlozzTheme.Metrics.highlightLeanDegrees * Double(magnitude) : 0),
            axis: leaning ? (x: lean.dy, y: lean.dx, z: 0) : (x: 0, y: 1, z: 0),
            perspective: leaning ? PlozzTheme.Metrics.highlightLeanPerspective : 0
        )
    }
}

private struct CardSizeReader: ViewModifier {
    let isEnabled: Bool
    @Binding var size: CGSize

    func body(content: Content) -> some View {
        if isEnabled {
            content.onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { newSize in
                size = newSize
            }
        } else {
            content
        }
    }
}

// MARK: - Sheen

private struct CardFocusSheen: View {
    let cornerRadius: CGFloat
    let animates: Bool

    @State private var sweep: CGFloat = -0.4

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    var body: some View {
        ZStack {
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.20), location: 0),
                        .init(color: .white.opacity(0.12), location: 0.45),
                        .init(color: .white.opacity(0.07), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            if animates {
                shape.fill(sweepGradient)
            }
        }
        .allowsHitTesting(false)
        .task {
            guard animates else { return }
            sweep = -0.4
            withAnimation(.easeOut(duration: PlozzTheme.Metrics.highlightSheenDuration)) {
                sweep = 1.4
            }
        }
    }

    private var sweepGradient: LinearGradient {
        let lead = min(max(sweep - 0.22, 0), 1)
        let crest = min(max(sweep, 0), 1)
        let trail = min(max(sweep + 0.22, 0), 1)
        return LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .clear, location: lead),
                .init(color: .white.opacity(0.38), location: crest),
                .init(color: .clear, location: trail),
                .init(color: .clear, location: 1)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

// MARK: - Transition

private struct CardFocusTransitionSelector: ViewModifier {
    let isFocused: Bool
    let focusedZIndex: Double
    let animates: Bool
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    func body(content: Content) -> some View {
        if focusStyle.usesSystemEffect {
            content
        } else {
            content.modifier(CardFocusTransitionModifier(
                isFocused: isFocused, focusedZIndex: focusedZIndex, animates: animates
            ))
        }
    }
}

private struct CardFocusTransitionModifier: ViewModifier {
    let isFocused: Bool
    let focusedZIndex: Double
    let animates: Bool

    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isSettling = false
    @State private var settleGeneration = 0

    private var isHighlight: Bool { focusStyle == .highlight && !reduceMotion }

    private var animation: Animation? {
        guard animates, !reduceMotion, !focusStyle.usesSystemEffect else { return nil }
        return PlozzTheme.Metrics.cardFocusAnimation(
            isFocused: isFocused,
            focusStyle: focusStyle,
            reduceMotion: reduceMotion
        )
    }

    func body(content: Content) -> some View {
        content
            .zIndex(isFocused || isSettling ? focusedZIndex : 0)
            .animation(animation, value: isFocused)
            .modifier(CardSettleTracker(
                isFocused: isFocused,
                isEnabled: isHighlight && animates,
                isSettling: $isSettling,
                generation: $settleGeneration
            ))
    }
}

private struct CardSettleTracker: ViewModifier {
    let isFocused: Bool
    let isEnabled: Bool
    @Binding var isSettling: Bool
    @Binding var generation: Int

    func body(content: Content) -> some View {
        content.onChange(of: isFocused) { _, focused in
            let mine = generation &+ 1
            generation = mine
            guard isEnabled, !focused else {
                isSettling = false
                return
            }
            isSettling = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(PlozzTheme.Metrics.highlightSettleDuration))
                guard generation == mine else { return }
                isSettling = false
            }
        }
    }
}
#endif

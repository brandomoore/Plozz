#if canImport(SwiftUI)
import SwiftUI

public struct CompactCardSubtitle {
    let short: Text
    let minimum: Text

    public init(short: Text, minimum: Text) {
        self.short = short
        self.minimum = minimum
    }
}

public struct FocusedMarqueeMotion<Content: View>: View {
    public enum Style { case player, caption }

    private let text: Text
    private let distance: CGFloat
    private let isFocused: Bool
    private let style: Style
    private let content: (CGFloat) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var titleRevision = 0

    public init(text: Text, distance: CGFloat, isFocused: Bool, style: Style,
                @ViewBuilder content: @escaping (CGFloat) -> Content) {
        self.text = text
        self.distance = distance
        self.isFocused = isFocused
        self.style = style
        self.content = content
    }

    public var body: some View {
        if isFocused, !reduceMotion, distance > 0 {
            Active(distance: distance, style: style, content: content)
                .id(distance)
                .id(titleRevision)
                .transition(.identity)
                .onChange(of: text) { titleRevision &+= 1 }
        } else {
            content(0).transition(.identity)
        }
    }

    private struct Active: View {
        let distance: CGFloat
        let style: Style
        let content: (CGFloat) -> Content
        @State private var progress: CGFloat = 0

        var body: some View {
            content(progress)
                .task {
                    try? await animate()
                }
        }

        private func animate() async throws {
            let player = style == .player
            let out = player ? max(2, Double(distance) / 55) : Double(distance) / PlozzTheme.Metrics.marqueePointsPerSecond
            let back = player ? out : Double(distance) / PlozzTheme.Metrics.marqueeReturnPointsPerSecond
            try await Task.sleep(for: .seconds(player ? 0.5 : PlozzTheme.Metrics.marqueeStartDelay))
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: out)) { progress = 1 }
                try await Task.sleep(for: .seconds(out + (player ? 0.5 : PlozzTheme.Metrics.marqueeEndHold)))
                withAnimation(.easeInOut(duration: back)) { progress = 0 }
                try await Task.sleep(for: .seconds(back + (player ? 0.5 : PlozzTheme.Metrics.marqueeRestHold)))
            }
        }
    }
}

public struct PlozzMarqueeText: View {
    private let text: Text
    private let compactText: CompactCardSubtitle?
    private let font: Font
    private let color: Color
    private let inset: CGFloat
    private let fadeWidth: CGFloat
    private let playerTiming: Bool
    private let isFocused: Bool

    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0

    public init(
        text: Text,
        font: Font,
        color: Color,
        inset: CGFloat,
        fadeWidth: CGFloat? = nil,
        isFocused: Bool,
        playerTiming: Bool = false,
        compactText: CompactCardSubtitle? = nil
    ) {
        self.text = text
        self.compactText = compactText
        self.font = font
        self.color = color
        self.inset = inset
        self.fadeWidth = fadeWidth ?? inset * PlozzTheme.Metrics.marqueeFadeRatio
        self.playerTiming = playerTiming
        self.isFocused = isFocused
    }

    private var lead: CGFloat { inset }

    private var fadeEnd: CGFloat {
        guard containerWidth > 0 else { return 0 }
        return containerWidth - inset
    }

    private var fadeStart: CGFloat {
        max(fadeEnd - fadeWidth, lead)
    }

    private var overflow: CGFloat {
        guard containerWidth > 0 else { return 0 }
        return max(0, textWidth - (fadeStart - lead))
    }

    private var needsFade: Bool { overflow > 0.5 }

    @ViewBuilder
    public var body: some View {
        #if os(iOS)
        Group {
            if let compactText {
                ViewThatFits(in: .horizontal) {
                    text.fixedSize(horizontal: true, vertical: false)
                    compactText.short.fixedSize(horizontal: true, vertical: false)
                    compactText.minimum
                }
            } else {
                text
            }
        }
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, inset)
            .frame(maxWidth: .infinity, alignment: .leading)
        #else
        text
            .font(font)
            .lineLimit(1)
            .minimumScaleFactor(1)
            .fixedSize(horizontal: false, vertical: true)
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                FocusedMarqueeMotion(text: text, distance: needsFade ? overflow : 0,
                                     isFocused: isFocused, style: playerTiming ? .player : .caption) { progress in
                    line.offset(x: lead - overflow * progress)
                }
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                containerWidth = width
            }
            // Adding a mask on focus rebuilds the caption subtree instead of animating
            // it. Keep mask presence independent of focus.
            .modifier(EdgeFade(
                lead: lead,
                fadeStart: fadeStart,
                fadeEnd: fadeEnd,
                width: containerWidth,
                isEnabled: needsFade
            ))
            .clipped()
        #endif
    }

    private var line: some View {
        text
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(1)
            .fixedSize(horizontal: true, vertical: true)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                textWidth = width
            }
    }
}

private struct EdgeFade: ViewModifier {
    let lead: CGFloat
    let fadeStart: CGFloat
    let fadeEnd: CGFloat
    let width: CGFloat
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled, width > 0 {
            content.mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: leadStop),
                        .init(color: .black, location: fadeStartStop),
                        .init(color: .clear, location: fadeEndStop),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        } else {
            content
        }
    }

    private var leadStop: CGFloat { clamp(lead / width) }
    private var fadeStartStop: CGFloat { max(clamp(fadeStart / width), leadStop) }
    private var fadeEndStop: CGFloat { max(clamp(fadeEnd / width), fadeStartStop) }

    private func clamp(_ value: CGFloat) -> CGFloat { min(max(value, 0), 1) }
}
#endif

#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public struct SpoilerRevealBox<Content: View>: View {
    private let isHidden: Bool
    private let prompt: LocalizedStringResource
    private let identity: String
    private let blurRadius: CGFloat
    private let content: Content
    private let onReveal: (() -> Void)?

    @State private var isRevealed = false
    @Environment(\.themePalette) private var palette

    /// Detail pages can change titles in place. Change `identity` with the subject so revealing
    /// one title doesn't expose the next.
    public init(
        isHidden: Bool,
        prompt: LocalizedStringResource,
        identity: String,
        blurRadius: CGFloat = SpoilerRevealBox.defaultBlurRadius,
        onReveal: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.isHidden = isHidden
        self.prompt = prompt
        self.identity = identity
        self.blurRadius = blurRadius
        self.content = content()
        self.onReveal = onReveal
    }

    public static var defaultBlurRadius: CGFloat {
        #if os(tvOS)
        22
        #else
        14
        #endif
    }

    private var isMasked: Bool { isHidden && !isRevealed }

    public var body: some View {
        content
            .blur(radius: isMasked ? blurRadius : 0)
            .disabled(isMasked)
            .accessibilityHidden(isMasked)
            .overlay {
                if isMasked {
                    Button {
                        withAnimation(.easeOut(duration: 0.22)) { isRevealed = true }
                        onReveal?()
                    } label: {
                        SpoilerRevealPrompt(prompt: prompt, palette: palette)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SpoilerRevealButtonStyle())
                    .focusEffectDisabled()
                    .accessibilityLabel(Text(prompt))
                    .accessibilityHint(Text(
                        "Ratings are hidden until you've watched this. Reveals them anyway.",
                        comment: "Accessibility hint on the control that lifts the spoiler blur over a title's ratings."
                    ))
                }
            }
            .onChange(of: identity) { isRevealed = false }
            .onChange(of: isHidden) { isRevealed = false }
    }
}

private struct SpoilerRevealPrompt: View {
    let prompt: LocalizedStringResource
    let palette: ThemePalette

    var body: some View {
        HStack(spacing: iconSpacing) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: fontSize * 0.9, weight: .semibold))
            Text(prompt)
                .font(.system(size: fontSize, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(palette.primaryText)
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .background(palette.cardOpaqueSurface.opacity(0.92), in: Capsule())
        .overlay(Capsule().stroke(palette.cardBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
    }

    private var fontSize: CGFloat {
        #if os(tvOS)
        26
        #else
        15
        #endif
    }

    private var iconSpacing: CGFloat {
        #if os(tvOS)
        12
        #else
        7
        #endif
    }

    private var horizontalPadding: CGFloat {
        #if os(tvOS)
        26
        #else
        16
        #endif
    }

    private var verticalPadding: CGFloat {
        #if os(tvOS)
        14
        #else
        9
        #endif
    }
}

private struct SpoilerRevealButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        RevealBody(configuration: configuration)
    }

    private struct RevealBody: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .scaleEffect(scale)
                .animation(.easeOut(duration: 0.18), value: isFocused)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }

        private var scale: CGFloat {
            if configuration.isPressed { return 0.96 }
            return isFocused ? 1.06 : 1
        }
    }
}
#endif

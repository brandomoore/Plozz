#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public extension View {
    func plozzFocusHalo(
        cornerRadius: CGFloat,
        focusScale: CGFloat,
        isFocused: Bool
    ) -> some View {
        modifier(FocusHaloModifier(
            cornerRadius: cornerRadius,
            focusScale: focusScale,
            isFocused: isFocused
        ))
    }
}

private struct FocusHaloModifier: ViewModifier {
    let cornerRadius: CGFloat
    let focusScale: CGFloat
    let isFocused: Bool

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        if focusStyle.usesSystemEffect {
            content.plozzSystemCardProjection(cornerRadius: cornerRadius)
        } else if focusStyle.drawsFocusOutline {
            outlined(content)
        } else {
            content
                .background {
                    if isFocused {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(palette.cardSurface)
                            .shadow(color: .black.opacity(0.36), radius: 20, y: 10)
                            .transition(.opacity)
                    }
                }
                .plozzCardFocusLift(
                    isFocused: isFocused,
                    cornerRadius: cornerRadius,
                    outlineScale: focusScale,
                    outlineReach: metrics.circleFocusPadding
                )
        }
    }

    private func outlined(_ content: Content) -> some View {
        let pad = metrics.circleFocusPadding
        return content
            .background {
                // Zero opacity still renders live glass and its shadow. Build the
                // effect only for the focused card.
                if isFocused {
                    Color.clear
                        .plozzGlassCard(cornerRadius: cornerRadius + pad, isFocused: true)
                        .padding(-pad)
                        .shadow(color: .black.opacity(0.36), radius: 20, y: 10)
                        .transition(.opacity)
                }
            }
            .scaleEffect(isFocused ? focusScale : 1)
    }
}

public struct BorderlessCardCaption: View {
    private let title: Text
    private let subtitle: String?   // l10n:content — media title/subtitle from the server
    private let horizontalInset: CGFloat
    private let reservesSubtitleSpace: Bool
    private let isFocused: Bool
    private let providerKind: ProviderKind?
    private let mediaShareTransport: MediaShareTransportKind?
    private let usesPosterTypography: Bool
    private let compactSubtitle: CompactCardSubtitle?

    @Environment(\.plozzMetrics) private var metrics

    public init(
        title: Text,
        subtitle: String?,   // l10n:content — media title/subtitle from the server
        horizontalInset: CGFloat,
        reservesSubtitleSpace: Bool = true,
        isFocused: Bool = false,
        providerKind: ProviderKind? = nil,
        mediaShareTransport: MediaShareTransportKind? = nil,
        usesPosterTypography: Bool = false,
        compactSubtitle: CompactCardSubtitle? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.horizontalInset = horizontalInset
        self.reservesSubtitleSpace = reservesSubtitleSpace
        self.isFocused = isFocused
        self.providerKind = providerKind
        self.mediaShareTransport = mediaShareTransport
        self.usesPosterTypography = usesPosterTypography
        self.compactSubtitle = compactSubtitle
    }

    private var titleFontSize: CGFloat { usesPosterTypography ? metrics.posterTitleFontSize : metrics.cardTitleFontSize }
    private var subtitleFontSize: CGFloat { usesPosterTypography ? metrics.posterSubtitleFontSize : metrics.cardSubtitleFontSize }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let providerKind {
                HStack(spacing: PlozzTheme.Spacing.small) {
                    ProviderBrandMark(
                        provider: providerKind, size: titleFontSize,
                        mediaShareTransport: mediaShareTransport
                    )
                    .accessibilityHidden(true)
                    titleLine(inset: 0)
                }
                .padding(.horizontal, horizontalInset)
            } else {
                titleLine(inset: horizontalInset)
            }
            if let subtitle {
                PlozzMarqueeText(
                    text: Text(subtitle),
                    font: .system(size: subtitleFontSize),
                    color: .secondary,
                    inset: horizontalInset,
                    isFocused: isFocused,
                    compactText: compactSubtitle
                )
            } else if reservesSubtitleSpace {
                Text(verbatim: " ")
                    .font(.system(size: subtitleFontSize))
                    #if os(tvOS)
                    .fixedSize(horizontal: false, vertical: true)
                    #endif
                    .hidden()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func titleLine(inset: CGFloat) -> some View {
        PlozzMarqueeText(
            text: title,
            font: .system(size: titleFontSize, weight: .semibold),
            color: .primary,
            inset: inset,
            fadeWidth: horizontalInset * PlozzTheme.Metrics.marqueeFadeRatio,
            isFocused: isFocused
        )
    }
}
#endif

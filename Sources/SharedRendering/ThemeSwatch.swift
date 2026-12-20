#if canImport(SwiftUI)
import SwiftUI
import CoreModels

/// Fixed, theme-independent colours for a preview swatch. Deliberately NOT
/// derived from `ThemePalette` or the environment colour scheme: a swatch is a
/// *picture* of a theme, so it must always show that theme's own look no matter
/// which theme is currently applied.
struct ThemePreviewColors {
    let palette: ThemePalette
    let card: Color
    let cardBorder: Color
    let textPrimary: Color
    let textSecondary: Color
    let accent: Color

    /// One fixed accent for every swatch, so the graphics never pick up the
    /// app's (theme-tinted) accent.
    static let accentBlue = Color(red: 0.20, green: 0.60, blue: 1.0)

    static let light = ThemePreviewColors(
        palette: .light,
        card: Color(white: 0.99),
        cardBorder: Color.black.opacity(0.10),
        textPrimary: Color.black.opacity(0.80),
        textSecondary: Color.black.opacity(0.42),
        accent: accentBlue
    )
    static let dark = ThemePreviewColors(
        palette: .dark,
        card: Color(red: 0.26, green: 0.26, blue: 0.29),
        cardBorder: Color.white.opacity(0.12),
        textPrimary: Color.white.opacity(0.90),
        textSecondary: Color.white.opacity(0.45),
        accent: accentBlue
    )
    static let pureBlack = ThemePreviewColors(
        palette: .pureBlack,
        card: Color(white: 0.11),
        cardBorder: Color.white.opacity(0.16),
        textPrimary: Color.white.opacity(0.92),
        textSecondary: Color.white.opacity(0.45),
        accent: accentBlue
    )
}

/// A miniature Home screen for the larger onboarding and TV previews.
private struct MiniPreview: View {
    let colors: ThemePreviewColors

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pad = min(16, min(w, h) * 0.14)
            let contentW = w - pad * 2
            let gap = max(min(6, pad), w * 0.05)
            let cardW = (contentW - gap) / 2
            let barH = max(4, h * 0.05)
            let titleGap = h * 0.07
            let cardCorner = min(cardW, h) * 0.08

            VStack(alignment: .leading, spacing: titleGap) {
                // Faux title bar.
                HStack(spacing: w * 0.03) {
                    Capsule().fill(colors.accent).frame(width: w * 0.18, height: barH)
                    Capsule().fill(colors.textSecondary).frame(width: w * 0.30, height: barH)
                }
                // Two wide poster tiles that fill the remaining height.
                HStack(spacing: gap) {
                    ForEach(0..<2, id: \.self) { index in
                        RoundedRectangle(cornerRadius: cardCorner, style: .continuous)
                            .fill(colors.card)
                            .overlay(
                                RoundedRectangle(cornerRadius: cardCorner, style: .continuous)
                                    .strokeBorder(colors.cardBorder, lineWidth: 1)
                            )
                            .frame(width: cardW)
                            .overlay(alignment: .bottomLeading) {
                                Capsule()
                                    .fill(index == 0 ? colors.accent : colors.textSecondary)
                                    .frame(width: cardW * 0.42, height: barH * 0.85)
                                    .padding(w * 0.03)
                            }
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .padding(pad)
            .frame(width: w, height: h, alignment: .topLeading)
        }
    }
}

/// The per-theme preview graphic. Light, Dark, and Pure Black show their own fixed look;
/// System splits the same graphic between light and dark to signal "follows your device." Fills whatever
/// frame the caller gives it, so it scales for both the full onboarding card
/// and the compact Settings card.
public struct ThemeSwatch: View {
    private let theme: AppTheme
    private let cornerRadius: CGFloat
    private let compact: Bool
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled

    public init(theme: AppTheme, cornerRadius: CGFloat = 16, compact: Bool = false) {
        self.theme = theme
        self.cornerRadius = cornerRadius
        self.compact = compact
    }

    private func preview(_ colors: ThemePreviewColors) -> some View {
        ZStack {
            if gradientEnabled {
                ThemeMesh.mesh(
                    colors: ThemeMesh.meshColors(tint: nil, palette: colors.palette)
                )
            } else {
                colors.palette.backgroundBase
            }
            if compact {
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(colors.textPrimary).frame(width: 17.5, height: 2.5)
                    HStack(spacing: 6) {
                        ForEach(0..<2, id: \.self) { index in
                            VStack(alignment: .leading, spacing: 2.5) {
                                let tile = RoundedRectangle(cornerRadius: 2.5)
                                tile.fill(colors.card)
                                    .overlay(tile.strokeBorder(colors.textSecondary, lineWidth: 1))
                                    .frame(height: 21)
                                Capsule().fill(colors.textSecondary)
                                    .frame(width: index == 0 ? 11 : 9, height: 2)
                            }
                        }
                    }
                }
                .frame(maxWidth: 40)
                .padding(.horizontal, 8)
                .accessibilityHidden(true)
            } else {
                MiniPreview(colors: colors)
            }
        }
    }

    public var body: some View {
        Group {
            switch theme {
            case .system:
                // Both layers render the IDENTICAL full-width layout, then each is
                // masked to its half so every element lines up exactly across the
                // split. The light layer overruns the seam by 0.5pt (and sits under
                // the dark layer) to avoid a hairline gap.
                GeometryReader { geo in
                    ZStack {
                        preview(.light)
                            .mask(alignment: .leading) {
                                Rectangle().frame(width: geo.size.width / 2 + 0.5)
                            }
                        preview(.dark)
                            .mask(alignment: .trailing) {
                                Rectangle().frame(width: geo.size.width / 2)
                            }
                    }
                }
            case .light:
                preview(.light)
            case .dark:
                preview(.dark)
            case .pureBlack:
                preview(.pureBlack)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color(white: 0.5).opacity(0.35), lineWidth: 1)
        )
    }
}

#endif

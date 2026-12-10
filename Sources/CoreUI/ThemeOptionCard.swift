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
                AmbientGradientBackground.mesh(
                    colors: AmbientGradientBackground.meshColors(tint: nil, palette: colors.palette)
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

/// Focus + selection chrome for a theme card, mirroring `FocusableSettingsPanel`
/// (Settings' About panel) and the profile tiles: a resting hairline border, an
/// accent wash + ring when selected, and on focus a soft accent outline blooming
/// around the whole card plus a gentle shadow + lift — never the inverted/filled
/// tvOS focus background.
///
/// Implemented as a `ButtonStyle` reading `\.isFocused` (rather than a `.plain`
/// button with a manual overlay) so the system focus fill never draws. The accent
/// is passed in — not read from `\.themePalette` — because that custom environment
/// value doesn't reliably reach a `fullScreenCover`. The card's size/padding comes
/// from the label, so this style is scale-agnostic.
public struct ThemeCardButtonStyle: ButtonStyle {
    let accent: Color
    let isSelected: Bool
    let cornerRadius: CGFloat

    public init(accent: Color, isSelected: Bool, cornerRadius: CGFloat = 28) {
        self.accent = accent
        self.isSelected = isSelected
        self.cornerRadius = cornerRadius
    }

    public func makeBody(configuration: Configuration) -> some View {
        ThemeCardButtonBody(configuration: configuration, accent: accent, isSelected: isSelected, cornerRadius: cornerRadius)
    }
}

private struct ThemeCardButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let accent: Color
    let isSelected: Bool
    let cornerRadius: CGFloat
    @Environment(\.isFocused) private var isFocused
    @Environment(\.settingsFormTextInset) private var textInset
    @Environment(\.settingsContainedCornerRadius) private var containedCornerRadius

    private var isContained: Bool {
        #if os(tvOS)
        textInset > 0
        #else
        false
        #endif
    }

    private var corner: CGFloat {
        isContained ? containedCornerRadius : cornerRadius
    }

    var body: some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        // Accent wash marks the ACTIVE theme so selection reads
                        // at a glance, even when another card is focused.
                        RoundedRectangle(cornerRadius: corner, style: .continuous)
                            .fill(accent.opacity(isSelected ? 0.22 : 0))
                    )
            )
            // Resting border: a soft accent ring when selected, else a hairline.
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent.opacity(0.7) : Color.primary.opacity(0.08),
                        lineWidth: isSelected ? 2 : 1
                    )
            )
            // Focus outline (accent), shown only when focused.
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(accent, lineWidth: 4)
                    .opacity(isFocused ? 1 : 0)
            )
            .shadow(color: .black.opacity(isFocused ? 0.28 : 0), radius: isFocused ? 14 : 0, y: isFocused ? 6 : 0)
            .scaleEffect(isFocused && !isContained ? 1.01 : 1)
            .animation(.easeOut(duration: 0.16), value: isFocused)
            .animation(.easeOut(duration: 0.16), value: isSelected)
    }
}

/// A selectable theme card: a preview swatch above the theme name. Used both by
/// the onboarding theme picker (`compact: false`, a fixed-width card) and
/// Settings ▸ Appearance
/// (`compact: true`, a smaller, flexible-width card that shares available space).
///
/// The caller owns focus (apply `.focused(...)`) and selection state; tapping
/// invokes `action`.
public struct ThemeOptionCard: View {
    private let theme: AppTheme
    private let isSelected: Bool
    private let accent: Color
    private let compact: Bool
    private let action: () -> Void

    public init(
        theme: AppTheme,
        isSelected: Bool,
        accent: Color,
        compact: Bool = false,
        action: @escaping () -> Void
    ) {
        self.theme = theme
        self.isSelected = isSelected
        self.accent = accent
        self.compact = compact
        self.action = action
    }

    public var body: some View {
        PreviewCard(
            title: theme.displayName,
            isSelected: isSelected,
            accent: accent,
            compact: compact,
            action: action
        ) {
            ThemeSwatch(theme: theme, cornerRadius: PlozzTheme.Metrics.Radius.content)
        }
    }
}

/// A selectable "picture + label" card shared by the theme picker and the music
/// player style picker, so both use identical sizing, focus/selection chrome
/// (`ThemeCardButtonStyle`) and the compact/full geometry. The `swatch` closure
/// supplies the preview graphic (e.g. `ThemeSwatch` or `MusicStyleSwatch`).
///
/// The caller owns focus (apply `.focused(...)`) and selection state; tapping
/// invokes `action`.
public struct PreviewCard<Swatch: View>: View {
    private let title: LocalizedStringResource
    private let detail: LocalizedStringResource?
    private let isSelected: Bool
    private let accent: Color
    private let compact: Bool
    private let swatchHeight: CGFloat?
    private let swatchAspectRatio: CGFloat?
    private let titleLineLimit: Int?
    private let titleSizeGroup: [LocalizedStringResource]
    private let cornerRadius: CGFloat
    private let contentInset: CGFloat
    private let action: () -> Void
    private let swatch: () -> Swatch

    public init(
        title: LocalizedStringResource,
        detail: LocalizedStringResource? = nil,
        isSelected: Bool,
        accent: Color,
        compact: Bool = false,
        swatchHeight: CGFloat? = nil,
        swatchAspectRatio: CGFloat? = nil,
        titleLineLimit: Int? = 1,
        titleSizeGroup: [LocalizedStringResource] = [],
        cornerRadius: CGFloat = PlozzTheme.Metrics.Radius.panel,
        contentInset: CGFloat = PlozzTheme.Metrics.Radius.inset,
        action: @escaping () -> Void,
        @ViewBuilder swatch: @escaping () -> Swatch
    ) {
        self.title = title
        self.detail = detail
        self.isSelected = isSelected
        self.accent = accent
        self.compact = compact
        self.swatchHeight = swatchHeight
        self.swatchAspectRatio = swatchAspectRatio
        self.titleLineLimit = titleLineLimit
        self.titleSizeGroup = titleSizeGroup
        self.cornerRadius = cornerRadius
        self.contentInset = contentInset
        self.action = action
        self.swatch = swatch
    }

    private var titleFont: Font {
        #if os(tvOS)
        if compact { return SettingsRowMetrics.titleFont }
        #endif
        return compact ? .headline : .title3.weight(.semibold)
    }

    public var body: some View {
        Button(action: action) {
            VStack(spacing: compact ? 10 : 18) {
                if let swatchAspectRatio {
                    swatch().aspectRatio(swatchAspectRatio, contentMode: .fit)
                } else {
                    swatch().frame(height: swatchHeight ?? (compact ? 124 : 200))
                }

                VStack(spacing: compact ? 2 : 6) {
                    ZStack(alignment: .top) {
                        // Keep related titles the same height without fixed line counts.
                        ForEach(titleSizeGroup.indices, id: \.self) { index in
                            Text(titleSizeGroup[index])
                                .hidden()
                                .accessibilityHidden(true)
                        }
                        Text(title)
                    }
                    .font(titleFont)
                    .lineLimit(titleLineLimit)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
                    if !compact, let detail {
                        Text(detail)
                            .font(.footnote)
                            .plozzForeground(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2, reservesSpace: true)
                    }
                }
            }
            .frame(maxWidth: compact ? .infinity : nil)
            .frame(width: compact ? nil : 320)
            .padding(contentInset)
        }
        .buttonStyle(ThemeCardButtonStyle(
            accent: accent,
            isSelected: isSelected,
            cornerRadius: cornerRadius
        ))
        .focusEffectDisabled()
    }
}
#endif

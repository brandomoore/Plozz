#if canImport(SwiftUI)
import SwiftUI
import CoreModels

/// Pass the accent explicitly because the custom theme environment doesn't reliably reach a
/// fullScreenCover.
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
                        RoundedRectangle(cornerRadius: corner, style: .continuous)
                            .fill(accent.opacity(isSelected ? 0.22 : 0))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent.opacity(0.7) : Color.primary.opacity(0.08),
                        lineWidth: isSelected ? 2 : 1
                    )
            )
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

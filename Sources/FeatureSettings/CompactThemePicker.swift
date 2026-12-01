#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

/// The compact Settings picker keeps the selection treatment of the onboarding cards.
///
/// The swatches are theme-independent graphics, so this needs no device colour
/// scheme — it simply binds the selection.
public struct CompactThemePicker: View {
    @Binding var selection: AppTheme
    @Environment(\.themePalette) private var palette

    public init(selection: Binding<AppTheme>) {
        self._selection = selection
    }

    public var body: some View {
        #if os(iOS)
        AppearancePreviewStrip {
            ForEach(AppTheme.pickerOrder) { option($0) }
        }
        #else
        HStack(alignment: .top, spacing: 16) {
            ForEach(AppTheme.pickerOrder) { theme in
                ThemeOptionCard(
                    theme: theme,
                    isSelected: selection == theme,
                    accent: palette.accent,
                    compact: true,
                    action: { selection = theme }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #endif
    }

    #if os(iOS)
    private func option(_ theme: AppTheme) -> some View {
        PreviewCard(
            title: theme.displayName, isSelected: selection == theme,
            accent: palette.accent, compact: true, swatchHeight: 44,
            titleLineLimit: nil, titleSizeGroup: AppTheme.pickerOrder.map(\.displayName),
            cornerRadius: MobileSettingsMetrics.previewCardCornerRadius,
            contentInset: MobileSettingsMetrics.previewCardInset,
            action: { selection = theme }
        ) {
            ThemeSwatch(theme: theme, cornerRadius: MobileSettingsMetrics.previewContentCornerRadius, compact: true)
                .frame(minWidth: 44 - 2 * MobileSettingsMetrics.previewCardInset)
        }
        .accessibilityLabel(Text(theme.displayName))
        .accessibilityAddTraits(selection == theme ? .isSelected : [])
        .accessibilityIdentifier("theme-option-\(theme.rawValue)")
    }
    #endif
}

#if os(iOS)
struct AppearancePreviewStrip<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: MobileSettingsMetrics.previewGridInset) {
                content()
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .settingsPreviewRow()
    }
}

struct AppearancePreviewLayout<Option: Identifiable, Content: View>: View {
    let options: [Option]
    @ViewBuilder let content: (Option, [Option]) -> Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        layout
            .settingsPreviewRow()
    }

    @ViewBuilder private var layout: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: MobileSettingsMetrics.previewGridInset) {
                ForEach(options) { content($0, [$0]) }
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: MobileSettingsMetrics.previewGridInset) {
                    ForEach(options) { content($0, options).frame(width: 144) }
                }
                Grid(horizontalSpacing: MobileSettingsMetrics.previewGridInset, verticalSpacing: MobileSettingsMetrics.previewGridInset) {
                    ForEach(Array(stride(from: 0, to: options.count, by: 2)), id: \.self) { index in
                        let row = Array(options[index..<min(index + 2, options.count)])
                        GridRow {
                            content(options[index], row)
                            if index + 1 < options.count {
                                content(options[index + 1], row)
                            } else {
                                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
#endif

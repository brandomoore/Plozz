#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

#if os(iOS)
public struct CompactMusicStylePicker<Preview: View>: View {
    @Binding private var selection: MusicPlayerAppearance
    private let preview: (MusicPlayerAppearance) -> Preview
    @Environment(\.themePalette) private var palette

    public init(
        selection: Binding<MusicPlayerAppearance>,
        @ViewBuilder preview: @escaping (MusicPlayerAppearance) -> Preview
    ) {
        _selection = selection
        self.preview = preview
    }

    public var body: some View {
        AppearancePreviewLayout(options: MusicPlayerAppearance.pickerOrder) { appearance, row in
            PreviewCard(
                title: appearance.displayName, isSelected: selection == appearance,
                accent: palette.accent, compact: true, swatchAspectRatio: 1.6,
                titleLineLimit: nil,
                titleSizeGroup: row.map(\.displayName),
                cornerRadius: MobileSettingsMetrics.previewCardCornerRadius,
                contentInset: MobileSettingsMetrics.previewCardInset,
                action: { selection = appearance }
            ) {
                preview(appearance)
            }
            .accessibilityLabel(Text(appearance.displayName))
            .accessibilityAddTraits(selection == appearance ? .isSelected : [])
            .accessibilityIdentifier("music-appearance-\(appearance.rawValue)")
        }
    }
}
#endif

/// tvOS ignores default focus on directional moves and can land on the nearer toggle. Keep it out
/// of focus until a style card receives focus.
struct MusicPlayerStyleDetail: View {
    @Binding var appearance: MusicPlayerAppearance
    @Binding var showTrackDetails: Bool
    @Environment(\.themePalette) private var palette
    @Environment(SettingsSearchRequest.self) private var searchRequest: SettingsSearchRequest?
    @FocusState private var focused: FocusTarget?
    @State private var cardFocused = false

    private enum FocusTarget: Hashable {
        case style(MusicPlayerAppearance)
        case toggle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: controlSpacing) {
            HStack(alignment: .top, spacing: 16) {
                ForEach(MusicPlayerAppearance.pickerOrder) { style in
                    PreviewCard(
                        title: style.displayName,
                        isSelected: appearance == style,
                        accent: palette.accent,
                        compact: true,
                        titleLineLimit: nil,
                        titleSizeGroup: MusicPlayerAppearance.pickerOrder.map(\.displayName),
                        action: { appearance = style }
                    ) {
                        MusicStyleSwatch(appearance: style, cornerRadius: PlozzTheme.Metrics.Radius.content)
                    }
                    .focused($focused, equals: .style(style))
                    .settingsSearchAnchor(
                        appearance == style ? "music-style" : "music-style-option-\(style.rawValue)",
                        focusAction: { focused = .style(style) }
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            FocusGatedSwitch(
                "Show album, quality & lyrics source", isOn: $showTrackDetails,
                canFocus: cardFocused || searchRequest?.targetID == "music-track-details"
            )
            .focused($focused, equals: .toggle)
            .settingsSearchAnchor("music-track-details", focusAction: { focused = .toggle })
        }
        .tvOSFocusSection()
        .onChange(of: focused) { _, new in
            switch new {
            case .style:
                cardFocused = true
            case .none:
                cardFocused = false
            case .toggle:
                break
            }
        }
    }

    private var controlSpacing: CGFloat {
        #if os(tvOS)
        SettingsFormMetrics.illustratedGroupSpacing
        #else
        28
        #endif
    }
}
#endif

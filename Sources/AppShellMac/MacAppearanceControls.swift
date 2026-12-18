#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

private enum MacAppearanceMetrics {
    static let spacing: CGFloat = 10
    static let inset: CGFloat = 6
    static let compactHeight: CGFloat = 55
    static let regularHeight: CGFloat = 76
    static let cardHeight: CGFloat = 128
}

struct MacThemeControls: View {
    @Bindable var model: ThemeSettingsModel
    var compact = true

    var body: some View {
        MacPreviewPicker(options: AppTheme.pickerOrder, selection: $model.theme, title: \.displayName,
                         identifier: "theme-option") { theme in
            ThemeSwatch(theme: theme, cornerRadius: CardGeometry.contentRadius, compact: compact)
                .frame(height: compact ? MacAppearanceMetrics.compactHeight : MacAppearanceMetrics.regularHeight)
        }
        .environment(\.gradientBackgroundsEnabled, model.gradientEnabled)
        .accessibilityLabel("Theme")
        .macSetting("theme")

        Toggle(isOn: $model.gradientEnabled) {
            Text("Gradient Backgrounds").frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(MacSettingsSwitchStyle())
        .accessibilityIdentifier("gradient-backgrounds")
        .macSetting("gradient-backgrounds")
    }
}

struct MacTransparencyControl: View {
    @Bindable var model: TransparencyPreferenceModel

    var body: some View {
        Picker("Liquid Glass", selection: $model.preference) {
            ForEach(TransparencyPreference.allCases) { preference in
                Text(preference == .system ? "System" : preference.displayName).tag(preference)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("liquid-glass")
        .macSetting("liquid-glass")
    }
}

struct MacCardAppearanceControls: View {
    @Bindable var watch: WatchStatusIndicatorSettingsModel
    @Bindable var density: UIDensitySettingsModel

    var body: some View {
        MacPreviewPicker(options: WatchStatusIndicator.allCases, selection: $watch.indicator, title: \.displayName,
                         identifier: "watch-indicator", detail: \.detail) { indicator in
            WatchStatusIndicatorSwatch(indicator: indicator, cornerRadius: CardGeometry.contentRadius)
                .frame(height: MacAppearanceMetrics.regularHeight)
        }
        .accessibilityLabel("Watch indicators")
        .macSetting("watch-indicators")
        if watch.indicator != .hidden {
            Picker("Color", selection: $watch.color) {
                ForEach(WatchIndicatorColor.allCases) { color in
                    Label {
                        Text(color.displayName)
                    } icon: {
                        Image(systemName: "circle.fill").foregroundStyle(MediaWatchIndicatorStyle.fill(color))
                    }
                    .tag(color)
                }
            }
            .macSetting("watch-indicator-color")
        }
        Toggle("Show unwatched episode count", isOn: $watch.showsUnwatchedEpisodeCount)
            .macSetting("episode-count")
        if watch.showsUnwatchedEpisodeCount {
            Picker(LocalizedStringResource("episodeCountStyle.label", defaultValue: "Episode count style"),
                   selection: $watch.episodeCountStyle) {
                ForEach(EpisodeCountBadgeStyle.allCases) { style in Text(style.displayName).tag(style) }
            }
            .macSetting("episode-count-style")
        }
        Toggle("Show progress bars", isOn: $watch.showsProgressBars)
            .macSetting("progress-bars")
        Picker("Display Size", selection: $density.density) {
            ForEach(UIDensity.allCases) { size in
                Label(size.displayName, systemImage: size.symbolName).tag(size)
            }
        }
        .macSetting("display-size")
    }
}

struct MacCardStyleControl: View {
    @Bindable var cards: CardStyleSettingsModel
    let watchStatus: WatchStatusIndicatorSettingsModel

    var body: some View {
        MacPreviewPicker(options: CardStyle.allCases, selection: $cards.style, title: \.displayName,
                         identifier: "card-style", detail: \.detail) { style in
            MacAppearanceCardPreview(style: style, showsCaptions: cards.captions.showsLabels(in: .home),
                                     showsProgress: watchStatus.showsProgressBars)
        }
        .accessibilityLabel("Card style")
        .macSetting("card-style")
    }
}

private struct MacAppearanceCardPreview: View {
    let style: CardStyle
    let showsCaptions: Bool
    let showsProgress: Bool
    @Environment(\.macReduceTransparency) private var opaque

    var body: some View {
        ContinueWatchingPreview(
            style: .portraitPosters, cornerRadius: CardGeometry.contentRadius, playbackDetails: .progressOnly,
            showsCaptions: showsCaptions, reduceTransparency: opaque,
            sizeForStyle: { _ in CGSize(width: 2, height: 3) }
        ) { width, height, _ in
            if showsProgress {
                ResumeProgressCapsule(progress: 0.5, onLight: false, width: width * 0.8, height: height * 0.035)
                    .frame(height: height * 0.85, alignment: .bottom)
            }
        }
        .macCardPresentation(style)
        .frame(width: MacAppearanceMetrics.cardHeight * 2 / 3, height: MacAppearanceMetrics.cardHeight)
    }
}

struct MacLogoPicker: View {
    @AppStorage("com.plozz.logo") private var brand = PlozzLogoChoice.standard

    var body: some View {
        MacPreviewPicker(options: PlozzLogoChoice.allCases, selection: $brand, title: \.title,
                         identifier: "logo-option") { choice in
            MacLogo(brand: choice)
                .padding(MacAppearanceMetrics.inset)
                .frame(maxWidth: .infinity)
                .frame(height: MacAppearanceMetrics.compactHeight)
                .background { MacPageBackground() }
                .clipShape(CardGeometry.content)
        }
        .accessibilityLabel("Plozz logo")
    }
}

struct MacPreviewPicker<Option: RawRepresentable, Preview: View>: View
where Option.RawValue == String {
    let options: [Option]
    @Binding var selection: Option
    let title: KeyPath<Option, LocalizedStringResource>
    let identifier: String
    var detail: KeyPath<Option, LocalizedStringResource>?
    @ViewBuilder let preview: (Option) -> Preview
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: String?

    var body: some View {
        HStack(alignment: .top, spacing: MacAppearanceMetrics.spacing) {
            ForEach(options, id: \.rawValue) { option in
                let selected = selection.rawValue == option.rawValue
                let name = Text(option[keyPath: title])
                let hint = detail.map { Text(option[keyPath: $0]) }
                Button {
                    selection = option
                } label: {
                    VStack(spacing: MacAppearanceMetrics.inset) {
                        preview(option)
                            .frame(maxWidth: .infinity)
                            .accessibilityHidden(true)
                        HStack(spacing: MacAppearanceMetrics.inset) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .accessibilityHidden(true)
                            ZStack {
                                // Reserve the tallest localized title across the row.
                                ForEach(options, id: \.rawValue) { candidate in
                                    Text(candidate[keyPath: title]).hidden().accessibilityHidden(true)
                                }
                                name
                            }
                            .font(.body.weight(.medium))
                            .multilineTextAlignment(.center)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                }
                .buttonStyle(MacCardButtonStyle(selected: selected))
                .focused($focused, equals: option.rawValue)
                .help(hint ?? name)
                .accessibilityLabel(name)
                .accessibilityHint(hint ?? Text(verbatim: ""))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("\(identifier)-\(option.rawValue)")
            }
        }
        .accessibilityElement(children: .contain)
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]),
                  let focused, let index = options.firstIndex(where: { $0.rawValue == focused }) else { return .ignored }
            let forward = (press.key == .rightArrow) == (layoutDirection == .leftToRight)
            let next = index + (forward ? 1 : -1)
            guard options.indices.contains(next) else { return .ignored }
            selection = options[next]
            self.focused = selection.rawValue
            return .handled
        }
    }
}

struct MacCardButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(CardFace(selected: selected, pressed: configuration.isPressed))
    }

    private struct CardFace: ViewModifier {
        let selected: Bool
        let pressed: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.themePalette) private var palette
        @State private var hovered = false

        func body(content: Content) -> some View {
            content
                .padding(CardGeometry.inset)
                .background(palette.fill.opacity(pressed ? 1 : hovered && enabled ? 0.85 : 0.55), in: CardGeometry.card)
                .overlay {
                    CardGeometry.card.strokeBorder(selected ? .primary.opacity(0.55) : palette.cardBorder,
                                                   lineWidth: selected ? 1.5 : 0.5)
                        .allowsHitTesting(false)
                }
                .contentShape(CardGeometry.card)
                .contentShape(.focusEffect, CardGeometry.card)
                .onHover { hovered = $0 }
                .opacity(enabled ? 1 : 0.5)
        }
    }
}
#endif

#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

private enum MacAppearanceMetrics {
    static let spacing: CGFloat = 10
    static let inset: CGFloat = 6
    static let compactHeight: CGFloat = 55
    static let regularHeight: CGFloat = 76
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
            Text("Gradient backgrounds").frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(MacSettingsSwitchStyle())
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("gradient-backgrounds")
        .padding(MacAppearanceMetrics.spacing)
        .background {
            MacPageBackground().environment(\.gradientBackgroundsEnabled, model.gradientEnabled)
                .clipShape(CardGeometry.card)
        }
        .macSetting("gradient-backgrounds")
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

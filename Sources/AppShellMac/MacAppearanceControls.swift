#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

private enum MacAppearanceMetrics {
    static let spacing: CGFloat = 10
    static let inset: CGFloat = 6
    static let cornerRadius: CGFloat = 12
    static let previewRadius: CGFloat = 8
    static let compactHeight: CGFloat = 55
    static let regularHeight: CGFloat = 76
}

struct MacThemeControls: View {
    @Bindable var model: ThemeSettingsModel
    var compact = true

    var body: some View {
        MacAppearancePicker(options: AppTheme.pickerOrder, selection: $model.theme, title: \.displayName,
                            identifier: "theme-option", compact: compact) { theme in
            ThemeSwatch(theme: theme, cornerRadius: MacAppearanceMetrics.previewRadius, compact: compact)
        }
        .environment(\.gradientBackgroundsEnabled, model.gradientEnabled)
        .accessibilityLabel("Theme")
        .macSetting("theme")

        MacBackgroundPreview(gradient: $model.gradientEnabled, compact: compact)
            .macSetting("gradient-backgrounds")
    }
}

/// Show the actual welcome mark and page behind a working control, including
/// when the Settings form's own grouped surface covers the window background.
private struct MacBackgroundPreview: View {
    @Binding var gradient: Bool
    let compact: Bool
    @AppStorage("com.plozz.logo") private var brand = PlozzLogoChoice.standard

    var body: some View {
        HStack(spacing: MacAppearanceMetrics.spacing) {
            MacLogo(brand: brand)
                .frame(width: compact ? 100 : 136, height: compact ? 44 : 60)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            Toggle("Gradient backgrounds", isOn: $gradient)
                .toggleStyle(MacSettingsSwitchStyle())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("gradient-backgrounds")
        }
        .padding(MacAppearanceMetrics.spacing)
        .background {
            MacPageBackground().environment(\.gradientBackgroundsEnabled, gradient)
                .clipShape(.rect(cornerRadius: MacAppearanceMetrics.cornerRadius))
        }
    }
}

struct MacLogoPicker: View {
    @AppStorage("com.plozz.logo") private var brand = PlozzLogoChoice.standard

    var body: some View {
        MacAppearancePicker(options: PlozzLogoChoice.allCases, selection: $brand, title: \.title,
                            identifier: "logo-option", compact: true) { choice in
            MacLogo(brand: choice)
                .padding(MacAppearanceMetrics.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { MacPageBackground() }
                .clipShape(.rect(cornerRadius: MacAppearanceMetrics.previewRadius))
        }
        .accessibilityLabel("Plozz logo")
    }
}

private struct MacAppearancePicker<Option: Identifiable & RawRepresentable, Preview: View>: View
where Option.RawValue == String {
    let options: [Option]
    @Binding var selection: Option
    let title: KeyPath<Option, LocalizedStringResource>
    let identifier: String
    let compact: Bool
    @ViewBuilder let preview: (Option) -> Preview
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Option.ID?

    var body: some View {
        HStack(alignment: .top, spacing: MacAppearanceMetrics.spacing) {
            ForEach(options) { option in
                let selected = selection.id == option.id
                let name = Text(option[keyPath: title])
                Button {
                    selection = option
                } label: {
                    VStack(spacing: MacAppearanceMetrics.inset) {
                        preview(option)
                            .frame(maxWidth: .infinity)
                            .frame(height: compact ? MacAppearanceMetrics.compactHeight : MacAppearanceMetrics.regularHeight)
                            .accessibilityHidden(true)
                        HStack(spacing: MacAppearanceMetrics.inset) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .accessibilityHidden(true)
                            ZStack {
                                // Reserve the tallest localized title across the row.
                                ForEach(options) { candidate in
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
                    .padding(.vertical, MacAppearanceMetrics.inset)
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .contentShape(.rect)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: MacAppearanceMetrics.cornerRadius))
                .focused($focused, equals: option.id)
                .help(name)
                .accessibilityLabel(name)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("\(identifier)-\(option.rawValue)")
            }
        }
        .accessibilityElement(children: .contain)
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]),
                  let focused, let index = options.firstIndex(where: { $0.id == focused }) else { return .ignored }
            let forward = (press.key == .rightArrow) == (layoutDirection == .leftToRight)
            let next = index + (forward ? 1 : -1)
            guard options.indices.contains(next) else { return .ignored }
            selection = options[next]
            self.focused = selection.id
            return .handled
        }
    }
}
#endif

#if canImport(SwiftUI)
import SwiftUI

// MARK: - Platform-native settings toggles

public struct SettingsSwitchToggleStyle: ToggleStyle {
    @Environment(\.settingsFormRowsFlushLeading) private var groupFlushLeading
    var flushLeading: Bool

    public init(flushLeading: Bool = true) {
        self.flushLeading = flushLeading
    }

    public func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        Toggle(configuration)
            .toggleStyle(.switch)
            .tint(nil)
            .settingsControlContentPadding()
        #else
        Toggle(configuration)
            .toggleStyle(.automatic)
            .font(SettingsRowMetrics.titleFont)
            .buttonStyle(SettingsFormButtonStyle())
            .padding(.leading, flushLeading && groupFlushLeading ? -SettingsRowMetrics.horizontalPadding : 0)
        #endif
    }
}

/// On tvOS, `focusable(false)` can't remove a Toggle's internal button from focus, and disabling
/// the Toggle dims it.
public struct FocusGatedSwitch: View {
    private let title: LocalizedStringResource
    @Binding private var isOn: Bool
    private let canFocus: Bool
    @Environment(\.settingsFormRowsFlushLeading) private var flushLeading
    private var hInset: CGFloat { SettingsRowMetrics.horizontalPadding }

    public init(_ title: LocalizedStringResource, isOn: Binding<Bool>, canFocus: Bool = true) {
        self.title = title
        self._isOn = isOn
        self.canFocus = canFocus
    }

    public var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: SettingsRowMetrics.spacing(.primary)) {
                Text(title)
                    .font(SettingsRowMetrics.titleFont)
                    .lineLimit(2)
                    .minimumScaleFactor(0.82)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                Spacer(minLength: SettingsRowMetrics.spacing(.primary))
                SettingsToggleValue(isOn: isOn)
            }
            .frame(minHeight: SettingsRowMetrics.minHeight(.primary))
            .padding(.vertical, SettingsRowMetrics.verticalPadding(.primary))
            .padding(.horizontal, hInset)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsFocusButtonStyle())
        .padding(.leading, flushLeading ? -hInset : 0)
        .disabled(!canFocus)
    }
}

public struct SettingsSwitchButton<Label: View>: View {
    private let isOn: Bool
    private let flushLeading: Bool
    private let action: () -> Void
    @ViewBuilder private let label: () -> Label
    @Environment(\.settingsFormRowsFlushLeading) private var groupFlushLeading
    private var hInset: CGFloat { SettingsRowMetrics.horizontalPadding }

    public init(
        isOn: Bool,
        flushLeading: Bool = true,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.isOn = isOn
        self.flushLeading = flushLeading
        self.action = action
        self.label = label
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: SettingsRowMetrics.spacing(.primary)) {
                label()
                    .font(SettingsRowMetrics.titleFont)
                    .lineLimit(1)
                Spacer(minLength: SettingsRowMetrics.spacing(.primary))
                SettingsToggleValue(isOn: isOn)
            }
            .frame(minHeight: SettingsRowMetrics.minHeight(.primary))
            .padding(.vertical, SettingsRowMetrics.verticalPadding(.primary))
            .padding(.horizontal, hInset)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsFocusButtonStyle())
        .padding(.leading, flushLeading && groupFlushLeading ? -hInset : 0)
    }
}

private struct SettingsToggleValue: View {
    let isOn: Bool

    var body: some View {
        Group {
            if isOn { Text("On") }
            else { Text("Off") }
        }
        .font(SettingsRowMetrics.titleFont)
        .settingsRowSecondary()
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .frame(minWidth: 48, alignment: .trailing)
    }
}
#endif

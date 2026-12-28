#if canImport(SwiftUI)
import SwiftUI

#if os(tvOS)
package struct SettingsSectionLabel: View {
    let title: Text
    let icon: String?
    let assetIcon: String?
    let value: Text?
    let subtitle: Text?
    let subtitleContent: AnyView?
    let accessorySymbol: String
    let isExperimental: Bool

    package init(title: Text, icon: String?, assetIcon: String?, value: Text?, subtitle: Text?,
                 subtitleContent: AnyView? = nil, accessorySymbol: String = "chevron.forward", isExperimental: Bool = false) {
        self.title = title
        self.icon = icon
        self.assetIcon = assetIcon
        self.value = value
        self.subtitle = subtitle
        self.subtitleContent = subtitleContent
        self.accessorySymbol = accessorySymbol
        self.isExperimental = isExperimental
    }

    package var body: some View {
        SettingsRowLabel(icon: icon, assetIcon: assetIcon, title: title, isExperimental: isExperimental, secondary: {
            Group {
                if let subtitleContent {
                    subtitleContent
                } else {
                    subtitle
                }
            }
            .font(SettingsRowMetrics.helperFont)
            .settingsRowSecondary()
            .lineLimit(2)
        }, trailing: {
            HStack(spacing: 10) {
                value?.font(.caption).settingsRowSecondary()
                Image(systemName: accessorySymbol)
                    .font(.caption.weight(.semibold))
                    .settingsRowSecondary()
            }
        })
    }
}
#endif

/// A settings choice is one focusable row; the system still owns its menu.
/// Inline picker options override grouped containers that otherwise add a submenu.
package struct SettingsMenuRow<Options: View>: View {
    let title: LocalizedStringResource
    let value: Text
    var subtitle: LocalizedStringResource? = nil
    var icon: String? = nil
    var isExperimental = false
    @ViewBuilder var options: () -> Options

    package init(title: LocalizedStringResource, value: Text, subtitle: LocalizedStringResource? = nil,
                 icon: String? = nil, isExperimental: Bool = false, @ViewBuilder options: @escaping () -> Options) {
        self.title = title
        self.value = value
        self.subtitle = subtitle
        self.icon = icon
        self.isExperimental = isExperimental
        self.options = options
    }

    package var body: some View {
        #if os(tvOS)
        Menu {
            options().pickerStyle(.inline)
        } label: {
            SettingsSectionLabel(
                title: Text(title), icon: icon, assetIcon: nil,
                value: value, subtitle: subtitle.map(Text.init),
                accessorySymbol: "chevron.up.chevron.down", isExperimental: isExperimental
            )
        }
        .menuStyle(.button)
        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
        .accessibilityLabel(isExperimental ? Text(title) + Text(verbatim: ", ") + Text("Experimental") : Text(title))
        .accessibilityValue(value)
        #else
        SettingsControlMenu(title, value: value, icon: icon, subtitle: subtitle) {
            options().pickerStyle(.inline)
        }
        #endif
    }
}
#endif

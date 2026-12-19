#if canImport(SwiftUI)
import CoreUI
import SwiftUI

/// A settings choice is one focusable row; the system still owns its menu.
/// Inline picker options override grouped containers that otherwise add a submenu.
struct SettingsMenuRow<Options: View>: View {
    let title: LocalizedStringResource
    let value: Text
    var subtitle: LocalizedStringResource? = nil
    var icon: String? = nil
    #if os(tvOS)
    var isExperimental = false
    #endif
    @ViewBuilder var options: () -> Options

    var body: some View {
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

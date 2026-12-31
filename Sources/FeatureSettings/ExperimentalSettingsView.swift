#if os(tvOS)
import CoreUI
import SwiftUI

struct ExperimentalSettingsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsFormMetrics.controlSpacing) {
                SettingsPageHeader("Experimental")
                ExperimentalSettingsNotice()
                    .settingsWorkspaceEntry()
                SettingsSectionGroup {
                    SettingsRouteLink(value: .sonos) {
                        SettingsDisclosureLabel {
                            Label {
                                Text(verbatim: "Sonos")
                            } icon: {
                                Image(systemName: "hifispeaker.2")
                            }
                        }
                    }
                    .buttonStyle(SettingsFormButtonStyle())
                    .settingsSearchAnchor("experimental-sonos")
                    .accessibilityIdentifier("settings-experimental-sonos")
                }
            }
            .padding(.horizontal, SettingsFormMetrics.pageInset)
            .padding(.bottom, SettingsFormMetrics.pageBottomInset)
        }
        .scrollClipDisabled()
    }
}

private struct ExperimentalSettingsNotice: View {
    var body: some View {
        FocusableSettingsPanel {
            HStack(alignment: .top, spacing: PlozzTheme.Spacing.medium) {
                Image(systemName: "flask")
                    .font(.largeTitle)
                    .plozzForeground(.secondary)
                    .frame(width: 48, alignment: .center)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: PlozzTheme.Spacing.xSmall) {
                    Text("Try new features early",
                         comment: "Heading of the notice at the top of Settings › Experimental.")
                        .font(.headline)
                    Text("These are still being tested. They may change, break or be removed, and support is limited or not available.",
                         comment: "Notice at the top of Settings › Experimental describing experimental features.")
                        .font(SettingsRowMetrics.helperFont)
                        .plozzForeground(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityIdentifier("settings-experimental-notice")
    }
}
#endif

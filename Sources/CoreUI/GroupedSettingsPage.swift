#if canImport(SwiftUI)
import SwiftUI

package struct GroupedSettingsPage<Content: View>: View {
    let title: Text
    let backIdentifier: String
    @ViewBuilder let content: () -> Content
    package init(title: LocalizedStringResource, backIdentifier: String = "live-tv-settings-back", @ViewBuilder content: @escaping () -> Content) {
        self.title = Text(title)
        self.backIdentifier = backIdentifier
        self.content = content
    }

    package init(verbatim title: String, backIdentifier: String, @ViewBuilder content: @escaping () -> Content) { // l10n:content — provider or user-supplied title
        self.title = Text(verbatim: title)
        self.backIdentifier = backIdentifier
        self.content = content
    }
    #if os(tvOS)
    @SettingsPageDismiss private var dismiss
    @Environment(\.settingsInWorkspace) private var inWorkspace
    #endif

    package var body: some View {
        #if os(tvOS)
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsFormMetrics.sectionSpacing) {
                SettingsPageHeader(title)
                    .environment(\.settingsPageBackButton, inWorkspace ? AnyView(
                        SettingsBackButton { dismiss() }
                            .accessibilityIdentifier(backIdentifier)
                    ) : nil)
                content()
                    .settingsPageEntryFocus()
            }
            .padding(.horizontal, SettingsFormMetrics.pageInset)
            .padding(.top, SettingsFormMetrics.pageTopInset)
            .padding(.bottom, SettingsFormMetrics.pageBottomInset)
        }
        .scrollClipDisabled()
        .background { SettingsPageBackground() }
        #else
        SettingsPageScroll(content: content)
            .navigationTitle(title)
        #endif
    }
}
#endif

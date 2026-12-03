#if os(iOS) && canImport(SwiftUI)
import SwiftUI

/// Canonical root for an iPhone/iPad settings screen. It pairs the standard
/// settings list behavior with Plozz's theme-aware page surface so new screens
/// cannot accidentally fall back to SwiftUI's system grouped colors.
public struct SettingsPageList<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        List {
            content
        }
        .settingsPageSurface()
    }
}

/// Gives native, individually selectable list rows the Settings card and page surfaces.
public struct SettingsGroupedSheetList<Content: View>: View {
    @Environment(\.themePalette) private var palette
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        List {
            ForEach(sections: content) { section in
                Section {
                    ForEach(section.content) { row in
                        let radius = MobileSettingsMetrics.groupCornerRadius
                        row.listRowBackground(
                            Color.clear.settingsGroupSurface(cornerRadius: radius)
                                // Keep only the group's outside border; List draws the row separators.
                                .padding(.top, row.id == section.content.first?.id ? 0 : -radius)
                                .padding(.bottom, row.id == section.content.last?.id ? 0 : -radius)
                                .clipped()
                        )
                    }
                } header: {
                    section.header
                } footer: {
                    section.footer
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .settingsPageBackground(paintsDialogBackground: true)
        .tint(palette.primaryText)
    }
}

/// Composite panels can contain several NavigationLinks. Hosting a whole panel
/// in one List cell lets native row activation push all of its destinations.
public struct SettingsPageScroll<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MobileSettingsMetrics.sectionSpacing) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .settingsPageSurface()
    }
}

public struct SettingsPageSurface: ViewModifier {
    @Environment(\.themePalette) private var palette
    private let titleDisplayMode: ToolbarTitleDisplayMode
    private let horizontalInset: CGFloat

    public init(
        titleDisplayMode: ToolbarTitleDisplayMode = .inline,
        horizontalInset: CGFloat = MobileSettingsMetrics.pageInset
    ) {
        self.titleDisplayMode = titleDisplayMode
        self.horizontalInset = horizontalInset
    }

    public func body(content: Content) -> some View {
        content
            .tint(palette.primaryText)
            .toggleStyle(SettingsSwitchToggleStyle())
            .listStyle(.plain)
            .listRowSpacing(MobileSettingsMetrics.sectionSpacing)
            .scrollContentBackground(.hidden)
            .contentMargins(.vertical, 24, for: .scrollContent)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaPadding(.horizontal, horizontalInset)
            // Pushed navigation hosts need their own copy of the sheet background.
            .settingsPageBackground(paintsDialogBackground: true)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarTitleDisplayMode(titleDisplayMode)
    }
}

public extension View {
    func settingsPageSurface(
        titleDisplayMode: ToolbarTitleDisplayMode = .inline,
        horizontalInset: CGFloat = MobileSettingsMetrics.pageInset
    ) -> some View {
        modifier(SettingsPageSurface(
            titleDisplayMode: titleDisplayMode, horizontalInset: horizontalInset))
    }
}
#endif

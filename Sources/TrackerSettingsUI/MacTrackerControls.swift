#if os(macOS)
import SharedRendering
import SwiftUI

struct SettingsSectionGroup<Content: View, Footer: View>: View {
    let title: LocalizedStringResource?
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    init(_ title: LocalizedStringResource? = nil, @ViewBuilder content: () -> Content,
         @ViewBuilder footer: () -> Footer = { EmptyView() }) {
        self.title = title
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        Section { content } header: {
            if let title { Text(title) }
        } footer: { footer.foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    }
}

struct SettingsDescribedControl<Control: View, Description: View>: View {
    @ViewBuilder let control: Control
    @ViewBuilder let description: Description

    var body: some View {
        control
        description.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct GroupedSettingsPage<Content: View>: View {
    let title: LocalizedStringResource
    @ViewBuilder let content: Content

    var body: some View {
        Form { content }.formStyle(.grouped).navigationTitle(Text(title))
    }
}

struct SettingsCheckmark: View {
    let isChecked: Bool
    var body: some View {
        Image(systemName: isChecked ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
    }
}

extension View {
    func settingsActionRow() -> some View { buttonStyle(.automatic) }
    func settingsRowSecondary() -> some View { foregroundStyle(.secondary) }
    func plozzForeground(_ style: HierarchicalShapeStyle) -> some View { foregroundStyle(style) }
    func settingsSearchAnchor(_ id: String, fallbackFor targets: [String] = []) -> some View {
        modifier(TrackerSearchAnchor(id: id, targets: targets))
    }
}

private struct TrackerSearchAnchor: ViewModifier {
    let id: String
    let targets: [String]
    @Environment(\.macSettingsTarget) private var target
    func body(content: Content) -> some View {
        content.macSetting(target.flatMap { targets.contains($0) ? $0 : nil } ?? id)
    }
}
#endif

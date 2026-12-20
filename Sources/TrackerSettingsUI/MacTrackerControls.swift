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
    var backIdentifier: String?
    @ViewBuilder let content: Content

    var body: some View {
        Form { content }.formStyle(.grouped).navigationTitle(Text(title))
    }
}

enum SettingsFormMetrics {
    static let relatedControlSpacing: CGFloat = 8
}

struct SettingsMenuRow<Options: View>: View {
    let title: LocalizedStringResource
    let value: Text
    @ViewBuilder let options: Options

    var body: some View {
        LabeledContent { options.pickerStyle(.menu).labelsHidden() } label: { Text(title) }
            .accessibilityValue(value)
    }
}

struct SettingsCheckmark: View {
    let isChecked: Bool
    var body: some View {
        Image(systemName: isChecked ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
    }
}

extension View {
    func settingsSignInFields() -> some View { textFieldStyle(.roundedBorder) }
    func settingsActionRow() -> some View { controlSize(.large) }
    func settingsRowSecondary() -> some View { foregroundStyle(.secondary) }
    func plozzForeground(_ style: HierarchicalShapeStyle) -> some View { foregroundStyle(style) }
    func settingsSearchAnchor(_ id: String, fallbackFor targets: [String] = []) -> some View {
        modifier(TrackerSearchAnchor(id: id, targets: targets))
    }
}

struct SettingsDisclosureLabel<Title: View, Value: View>: View {
    @ViewBuilder let title: Title
    @ViewBuilder let value: Value

    var body: some View {
        HStack {
            title
            Spacer()
            value.foregroundStyle(.secondary)
            Image(systemName: "chevron.forward").accessibilityHidden(true)
        }
        .contentShape(.rect)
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

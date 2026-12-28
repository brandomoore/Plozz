#if canImport(SwiftUI)
import SharedRendering
import SwiftUI

extension ContainerValues {
    @Entry var settingsContentOwnsInsets = false
    // The group inserts the padded row, not the content inside it.
    @Entry package var settingsRowTransition: AnyTransition = .opacity
}

#if os(iOS)
private struct SettingsSignInTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .frame(minHeight: 44)
            .padding(.vertical, MobileSettingsMetrics.rowVerticalInset - MobileSettingsMetrics.controlVerticalInset)
    }
}

public enum MobileSettingsMetrics {
    public static let pageInset: CGFloat = 16
    public static let sectionSpacing: CGFloat = 28
    public static let groupCornerRadius = CardGeometry.groupRadius
    public static let rowInset: CGFloat = 16
    public static let rowVerticalInset: CGFloat = 10
    static let multilineActionInset: CGFloat = 16
    public static let descriptionBottomInset: CGFloat = 12
    public static let controlVerticalInset: CGFloat = 4
    static let controlContentInset = descriptionBottomInset - controlVerticalInset
    public static let rowMinHeight: CGFloat = 52
    public static let previewGridInset = CardGeometry.gridInset
    public static let previewCardInset = CardGeometry.inset
    public static let previewCardCornerRadius = CardGeometry.radius
    public static let previewContentCornerRadius = CardGeometry.contentRadius
}

// A control's own inset can be nested inside a label or a described row.
// The guide propagates through those wrappers to the group's layout.
private enum SettingsControlPadding: AlignmentID {
    static func defaultValue(in dimensions: ViewDimensions) -> CGFloat { dimensions[.top] }
    static let alignment = VerticalAlignment(Self.self)
}

extension View {
    func settingsControlOwnsPadding() -> some View {
        alignmentGuide(SettingsControlPadding.alignment) { $0[.top] }
    }

    func settingsControlContentPadding() -> some View {
        padding(.vertical, MobileSettingsMetrics.controlContentInset)
            .settingsControlOwnsPadding()
    }
}

private enum MobileSettingsRowLayout: Layout {
    case group, action, customInsets

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let row = subviews[0].dimensions(in: ProposedViewSize(width: proposal.width, height: nil))
        // A centered chevron or selection number can sit a few points off
        // the title's baseline. Only count a gap large enough for another line.
        let multiline = row[.lastTextBaseline] - row[.firstTextBaseline] >= 8
            && row[explicit: SettingsControlPadding.alignment] == nil
        let inset: CGFloat = switch self {
        case .group: multiline ? MobileSettingsMetrics.descriptionBottomInset : MobileSettingsMetrics.controlVerticalInset
        case .action: multiline ? MobileSettingsMetrics.multilineActionInset : MobileSettingsMetrics.rowVerticalInset
        case .customInsets: 0
        }
        return CGSize(width: row.width, height: max(MobileSettingsMetrics.rowMinHeight, row.height + 2 * inset))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                          proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

struct SettingsRowTitleAnchorKey: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] { [] }
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value += nextValue()
    }
}

private struct SettingsRowSeparator: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.displayScale) private var displayScale
    let titles: [Anchor<CGRect>]

    var body: some View {
        GeometryReader { geometry in
            let inset = titles.map { anchor in
                let rect = geometry[anchor]
                return layoutDirection == .leftToRight ? rect.minX : geometry.size.width - rect.maxX
            }.min() ?? MobileSettingsMetrics.rowInset
            Rectangle()
                .fill(palette.separator)
                .frame(height: 1 / displayScale)
                .padding(.leading, max(MobileSettingsMetrics.rowInset, inset))
                .frame(maxHeight: .infinity, alignment: .bottom)
                // Keep the hairline inside the row at fractional layout boundaries.
                .offset(y: (floor(geometry.frame(in: .global).maxY * displayScale) / displayScale)
                    - geometry.frame(in: .global).maxY)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SettingsActionRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MobileSettingsRowLayout.action {
            configuration.label
                .plozzForeground(.primary)
                .environment(\.settingsRowIsDestructive, configuration.role == .destructive)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, MobileSettingsMetrics.rowInset)
        }
        .contentShape(Rectangle())
        .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
#endif

public extension View {
    /// Simple credential forms keep native placeholders and persistent accessible names.
    @ViewBuilder func settingsSignInFields() -> some View {
        #if os(iOS)
        textFieldStyle(SettingsSignInTextFieldStyle())
        #else
        self
        #endif
    }

    /// A single action owns its padded hit area; the containing group adds no second inset.
    @ViewBuilder func settingsActionRow() -> some View {
        #if os(iOS)
        buttonStyle(SettingsActionRowStyle())
            .containerValue(\.settingsContentOwnsInsets, true)
        #else
        self
        #endif
    }

    @ViewBuilder func settingsPreviewRow() -> some View {
        #if os(iOS)
        settingsRowInsets(horizontal: MobileSettingsMetrics.previewGridInset, vertical: MobileSettingsMetrics.previewGridInset)
        #else
        self
        #endif
    }

    /// Illustrations and stacked controls need the full text gutter above them,
    /// rather than the compact vertical inset of a single-line native control.
    @ViewBuilder func settingsIllustratedRow() -> some View {
        #if os(iOS)
        settingsRowInsets(horizontal: MobileSettingsMetrics.rowInset, vertical: MobileSettingsMetrics.rowInset)
        #else
        self
        #endif
    }

    #if os(iOS)
    /// Replaces the group's default insets for a row that lays out its own content.
    func settingsRowInsets(horizontal: CGFloat, vertical: CGFloat) -> some View {
        padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .containerValue(\.settingsContentOwnsInsets, true)
    }
    #endif

    /// Use inside a control's label when it shares a row with other controls.
    @ViewBuilder func settingsControlTarget() -> some View {
        #if os(iOS)
        frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        #else
        self
        #endif
    }
}

#if os(iOS)
/// Only the value participates in the system menu transition. Forward taps
/// elsewhere in this row to the same native control, not to the List cell.
private struct SettingsMenuActivation: UIViewRepresentable {
    let valueFrame: CGRect

    final class Target: UIView {
        var valueFrame = CGRect.zero

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            !valueFrame.isEmpty && bounds.contains(point) && !valueFrame.contains(point)
        }

        @objc func activateMenu() {
            let center = CGPoint(x: valueFrame.midX, y: valueFrame.midY)
            guard let window, bounds.contains(center),
                  let control = window.hitTest(convert(center, to: window), with: nil) as? UIControl,
                  control.showsMenuAsPrimaryAction, control.isEnabled,
                  bounds.insetBy(dx: -1, dy: -1).contains(convert(control.bounds, from: control)) else { return }
            control.performPrimaryAction()
        }
    }

    func makeUIView(context: Context) -> Target {
        let target = Target()
        target.addGestureRecognizer(UITapGestureRecognizer(target: target, action: #selector(Target.activateMenu)))
        return target
    }

    func updateUIView(_ target: Target, context: Context) {
        target.valueFrame = valueFrame
        target.isUserInteractionEnabled = context.environment.isEnabled
    }
}

private struct MenuValueBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct SettingsMenuContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        LabeledContent {
            configuration.content.anchorPreference(key: MenuValueBounds.self, value: .bounds) { $0 }
        } label: {
            configuration.label.settingsControlContentPadding()
        }
    }
}

private extension View {
    func settingsMenuTarget() -> some View {
        labeledContentStyle(SettingsMenuContentStyle())
            // Stacked accessibility layouts otherwise shrink to the wider of the two texts.
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlayPreferenceValue(MenuValueBounds.self) { anchor in
                if let anchor {
                    GeometryReader { geometry in
                        SettingsMenuActivation(valueFrame: geometry[anchor])
                            .accessibilityHidden(true)
                    }
                }
            }
            .transformPreference(MenuValueBounds.self) { $0 = nil }
    }
}

public struct SettingsControlMenu<Content: View>: View {
    private let title: LocalizedStringResource
    private let value: Text
    private let icon: String?
    private let subtitle: LocalizedStringResource?
    private let inset: Bool
    private let titleIdentifier: String?
    private let content: Content

    public init(
        _ title: LocalizedStringResource, value: Text, icon: String? = nil,
        subtitle: LocalizedStringResource? = nil, inset: Bool = true, titleIdentifier: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.value = value
        self.icon = icon
        self.subtitle = subtitle
        self.inset = inset
        self.titleIdentifier = titleIdentifier
        self.content = content()
    }

    public var body: some View {
        let margin = inset ? MobileSettingsMetrics.rowInset : 0
        SettingsDescribedControl {
            LabeledContent {
                Menu { content } label: {
                    SettingsMenuValue(value)
                        .padding(.trailing, margin)
                        .settingsControlTarget()
                        .accessibilityHidden(true)
                }
                .buttonStyle(.plain)
            } label: {
                Group {
                    if let icon {
                        Label { Text(title) } icon: { Image(systemName: icon) }
                    } else if let titleIdentifier {
                        Text(title).accessibilityIdentifier(titleIdentifier)
                    } else {
                        Text(title)
                    }
                }
            }
            .padding(.leading, margin)
        } description: {
            if let subtitle {
                Text(subtitle)
                    .padding(.horizontal, margin)
            }
        }
        .padding(.vertical, inset ? MobileSettingsMetrics.controlVerticalInset : 0)
        .settingsMenuTarget()
        .containerValue(\.settingsContentOwnsInsets, inset)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(title))
        .accessibilityValue(value)
    }
}
#endif

public extension View {
    /// Use `inset: false` inside composite rows that already supply their own margins.
    @ViewBuilder func settingsMenuPicker(inset: Bool = true) -> some View {
        #if os(iOS)
        pickerStyle(.menu)
            .frame(minHeight: 44)
            .padding(.horizontal, inset ? MobileSettingsMetrics.rowInset : 0)
            .padding(.vertical, inset ? MobileSettingsMetrics.controlVerticalInset : 0)
            .settingsMenuTarget()
            .containerValue(\.settingsContentOwnsInsets, inset)
        #else
        pickerStyle(.menu)
        #endif
    }
}

public struct SettingsMenuValue: View {
    private let value: Text

    public init(_ value: Text) { self.value = value }

    public var body: some View {
        HStack(spacing: 8) {
            value
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
        }
        .foregroundStyle(.primary)
    }
}

/// A native settings input with a persistent accessible name and optional save status.
public struct SettingsInputRow<Input: View>: View {
    private let title: LocalizedStringResource
    private let status: Text?
    private let axis: Axis
    private let input: Input

    public init(
        _ title: LocalizedStringResource, status: Text? = nil, axis: Axis = .vertical,
        @ViewBuilder input: () -> Input
    ) {
        self.title = title
        self.status = status
        self.axis = axis
        self.input = input()
    }

    public var body: some View {
        if axis == .horizontal {
            LabeledContent {
                VStack(alignment: .trailing, spacing: 4) {
                    input
                        .multilineTextAlignment(.trailing)
                        #if os(iOS)
                        .textFieldStyle(.plain)
                        #endif
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityLabel(Text(title))
                    if let status { status.font(SettingsRowMetrics.descriptionFont) }
                }
            } label: {
                Text(title)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
            .settingsFormRowLayout()
        } else {
            VStack(alignment: .leading, spacing: 4) {
                input
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .accessibilityLabel(Text(title))
                if let status { status.font(SettingsRowMetrics.descriptionFont) }
            }
        }
    }
}

public struct SettingsMenuLabel: View {
    private let title: LocalizedStringResource
    private let value: Text

    public init(_ title: LocalizedStringResource, value: LocalizedStringResource) {
        self.title = title
        self.value = Text(value)
    }

    public init(_ title: LocalizedStringResource, value: Text) {
        self.title = title
        self.value = value
    }

    public var body: some View {
        LabeledContent {
            SettingsMenuValue(value)
        } label: {
            Text(title)
        }
    }
}

/// A drill-in label inside a settings group; the group owns its content insets.
public struct SettingsDisclosureLabel<Title: View, Value: View>: View {
    private let title: Title
    private let value: Value

    public init(
        @ViewBuilder title: () -> Title,
        @ViewBuilder value: () -> Value = { EmptyView() }
    ) {
        self.title = title()
        self.value = value()
    }

    public var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                value
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .settingsRowSecondary()
        } label: {
            title
        }
    }
}

/// A group occupies one native List cell. On iOS, navigation beside other
/// controls must use a Button and navigationDestination: a NavigationLink can
/// claim the cell's primary action, including taps on a sibling picker's label.
public struct SettingsSectionGroup<Content: View, Footer: View>: View {
    @Environment(\.themePalette) private var palette
    private var isFirstCard = true
    private var isLastCard = true
    #if os(iOS)
    public func connectedCard(first: Bool, last: Bool) -> Self {
        var group = self
        group.isFirstCard = first
        group.isLastCard = last
        return group
    }
    #endif

    private let title: Text?
    private let content: Content
    private let footer: Footer
    /// Optional control shown at the trailing edge of the header row.
    ///
    /// Type-erased so adding one doesn't change this type's generic signature,
    /// which would touch every call site in the app. A header accessory is a
    /// single small control, so the cost is irrelevant here.
    private let accessory: AnyView?

    /// Section header that is app COPY — the common case, so literals still work.
    public init(
        _ title: LocalizedStringResource? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.title = title.map(Text.init)
        self.content = content()
        self.footer = footer()
        self.accessory = nil
    }

    /// A section whose header carries an action — "Manage", "Edit", "See All".
    ///
    /// Sitting the control ON the header keeps it next to the rows it acts on.
    /// The same button in the navigation bar is easy to miss, especially on iPad
    /// where it ends up an entire pane away from its list.
    public init<Accessory: View>(
        _ title: LocalizedStringResource? = nil,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.title = title.map(Text.init)
        self.content = content()
        self.footer = footer()
        self.accessory = AnyView(accessory())
    }

    /// Section header that is verbatim CONTENT — e.g. the legal/trademark
    /// attribution sections, whose wording is deliberately not translated.
    public init(
        verbatim title: String,   // l10n:content — deliberately verbatim (legal/attribution headings)
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.title = Text(verbatim: title)
        self.content = content()
        self.footer = footer()
        self.accessory = nil
    }

    public var body: some View {
        #if os(tvOS)
        let cornerRadius = SettingsFormMetrics.groupCornerRadius
        let horizontalInset = SettingsFormMetrics.groupInset
        let verticalInset = SettingsFormMetrics.groupInset
        let captionSpacing: CGFloat = 4
        #elseif os(iOS)
        let cornerRadius = MobileSettingsMetrics.groupCornerRadius
        let horizontalInset = MobileSettingsMetrics.rowInset
        let captionSpacing: CGFloat = 8
        #else
        let cornerRadius: CGFloat = 18
        let horizontalInset: CGFloat = 16
        let verticalInset: CGFloat = 12
        let captionSpacing: CGFloat = 4
        #endif
        VStack(alignment: .leading, spacing: captionSpacing) {
            if title != nil || accessory != nil {
                HStack(alignment: .firstTextBaseline) {
                    if let title {
                        title
                            .font(.footnote.weight(.semibold))
                            .plozzForeground(.secondary)
                            .textCase(.uppercase)
                    }
                    Spacer(minLength: 12)
                    if let accessory {
                        accessory
                            .font(.footnote.weight(.semibold))
                    }
                }
                #if os(iOS)
                .padding(.horizontal, horizontalInset)
                #else
                .padding(.top, 8)
                #endif
            }

            let cardRadii = SettingsFormMetrics.rowCornerRadii(first: isFirstCard, last: isLastCard, outer: cornerRadius)
            VStack(spacing: 0) {
                Group(subviews: content) { subviews in
                    ForEach(subviews) { subview in
                        #if os(iOS)
                        let first = subview.id == subviews.first?.id
                        let last = subview.id == subviews.last?.id
                        let radii = RectangleCornerRadii(
                            topLeading: first ? cardRadii.topLeading : 0, bottomLeading: last ? cardRadii.bottomLeading : 0,
                            bottomTrailing: last ? cardRadii.bottomTrailing : 0, topTrailing: first ? cardRadii.topTrailing : 0
                        )
                        #endif
                        let ownsInsets = subview.containerValues.settingsContentOwnsInsets
                        let row = subview
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, ownsInsets ? 0 : horizontalInset)
                        #if os(iOS)
                        let layout: MobileSettingsRowLayout = ownsInsets ? .customInsets : .group
                        let paddedRow = layout { row }
                        #else
                        let paddedRow = row.padding(.vertical, ownsInsets ? 0 : verticalInset)
                        #endif
                        paddedRow
                            .contentShape(Rectangle())
                            .transition(subview.containerValues.settingsRowTransition)
                            #if os(iOS)
                            .modifier(SettingsSearchRowHighlight(cornerRadii: radii))
                            .overlayPreferenceValue(SettingsRowTitleAnchorKey.self) { titles in
                                if !last {
                                    SettingsRowSeparator(titles: titles)
                                }
                            }
                            .transformPreference(SettingsRowTitleAnchorKey.self) { $0.removeAll() }
                            #endif
                        #if !os(iOS)
                        if subview.id != subviews.last?.id {
                            Rectangle()
                                .fill(palette.separator)
                                .frame(height: 1)
                                .padding(.horizontal, horizontalInset)
                        }
                        #endif
                    }
                }
            }
            #if os(iOS)
            // Subviews resolve their environment before the per-row modifiers are applied.
            .environment(\.settingsSearchRowOwnsHighlight, true)
            #endif
            .labelStyle(SettingsIconLabelStyle())
            #if os(tvOS)
            .buttonStyle(SettingsFormButtonStyle())
            .toggleStyle(SettingsSwitchToggleStyle(flushLeading: false))
            .environment(\.settingsFormRowsFlushLeading, false)
            #else
            .buttonStyle(SettingsSectionButtonStyle())
            .toggleStyle(SettingsSwitchToggleStyle())
            // A group is one List cell. Automatic pickers can claim the whole
            // cell's primary action, stealing taps from sibling controls.
            .pickerStyle(.menu)
            #endif
            .settingsGroupSurface(cornerRadii: cardRadii)

            footer
                .font(SettingsRowMetrics.helperFont)
                .plozzForeground(.secondary)
                .padding(.horizontal, 16)
        }
        #if !os(iOS)
        .padding(.top, 8)
        #endif
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        #if !os(tvOS)
        .listRowSeparator(.hidden)
        #endif
    }
}

private struct SettingsSectionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

public extension SettingsSectionGroup where Footer == EmptyView {
    init(
        _ title: LocalizedStringResource? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.init(title, content: content, footer: { EmptyView() })
    }

    init(
        verbatim title: String,   // l10n:content — deliberately verbatim (legal/attribution headings)
        @ViewBuilder content: () -> Content
    ) {
        self.init(verbatim: title, content: content, footer: { EmptyView() })
    }

    /// Header-accessory variant for a section with no footer.
    init<Accessory: View>(
        _ title: LocalizedStringResource? = nil,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content
    ) {
        self.init(title, accessory: accessory, content: content, footer: { EmptyView() })
    }
}
#endif

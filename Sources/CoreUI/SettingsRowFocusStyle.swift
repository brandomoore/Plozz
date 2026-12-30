#if canImport(SwiftUI)
import SwiftUI

public enum SettingsRowSize {
    case standard
    case prominent
    case contained
    case navigation
}

public enum SettingsRowProminence {
    case primary
    case secondary
}

public enum SettingsFormMetrics {
    public static let pageWidth: CGFloat = 960
    public static let sectionSpacing = PlozzTheme.Spacing.large + PlozzTheme.Spacing.xxSmall
    public static let controlSpacing = PlozzTheme.Spacing.large
    public static let relatedControlSpacing = PlozzTheme.Spacing.small
    public static let navigationRowSpacing = PlozzTheme.Spacing.xSmall
    public static let groupCornerRadius = PlozzTheme.Metrics.mediumCardCornerRadius
    public static let connectedGroupSpacing = PlozzTheme.Spacing.xSmall
    public static let connectedGroupInnerCornerRadius: CGFloat = 8
    public static func rowCornerRadii(
        first: Bool, last: Bool, outer: CGFloat, inner: CGFloat = connectedGroupInnerCornerRadius
    ) -> RectangleCornerRadii {
        let top = first ? outer : inner
        let bottom = last ? outer : inner
        return .init(topLeading: top, bottomLeading: bottom, bottomTrailing: bottom, topTrailing: top)
    }
    public static let dividerFocusClearance = PlozzTheme.Spacing.xSmall
    static let descriptionBoundarySpacing = PlozzTheme.Spacing.large + PlozzTheme.Spacing.xxSmall
    public static let illustratedGroupSpacing = PlozzTheme.Spacing.medium
    public static var groupInset: CGFloat {
        #if os(tvOS)
        illustratedGroupSpacing
        #else
        PlozzTheme.Spacing.large
        #endif
    }
    public static let pageInset = sectionSpacing
    public static var headingInset: CGFloat {
        #if os(tvOS)
        groupInset + SettingsRowMetrics.horizontalPadding
        #else
        PlozzTheme.Spacing.medium
        #endif
    }
    public static let pageTopInset = PlozzTheme.Spacing.xSmall
    public static let pageBottomInset = PlozzTheme.Spacing.xxxLarge + PlozzTheme.Spacing.small
}

public enum SettingsRowMetrics {
    public static let titleFont: Font = .body
    public static var optionFont: Font {
        #if os(tvOS)
        titleFont
        #else
        .headline
        #endif
    }
    public static var helperFont: Font {
        descriptionFont
    }
    public static var descriptionFont: Font {
        #if os(tvOS)
        .caption
        #else
        .footnote
        #endif
    }
    public static let segmentedTrackInset: CGFloat = 4

    public static let formRowSpacing: CGFloat = 8
    public static let formSectionSpacing: CGFloat = 24
    public static var formGroupInset: CGFloat {
        #if os(tvOS)
        SettingsFormMetrics.groupInset
        #else
        10
        #endif
    }
    public static let navigationCornerRadius = SettingsFormMetrics.groupCornerRadius
    public static var formRowCornerRadius: CGFloat {
        #if os(tvOS)
        SettingsFormMetrics.groupCornerRadius - formGroupInset
        #else
        PlozzTheme.Metrics.Radius.card - formGroupInset
        #endif
    }

    public static func minHeight(_ p: SettingsRowProminence) -> CGFloat {
        p == .primary ? 46 : 40
    }

    public static func verticalPadding(_ p: SettingsRowProminence) -> CGFloat {
        p == .primary ? 14 : 11
    }

    public static func spacing(_ p: SettingsRowProminence) -> CGFloat {
        p == .primary ? 20 : 16
    }

    public static let horizontalPadding: CGFloat = 12
    public static let iconColumnWidth: CGFloat = 30
    public static let iconTitleSpacing: CGFloat = 16
    public static var iconTitleInset: CGFloat {
        horizontalPadding + iconColumnWidth + iconTitleSpacing
    }

    public static var leadingPull: CGFloat { horizontalPadding }
}

public struct SettingsFocusButtonStyle: ButtonStyle {
    var size: SettingsRowSize

    public init(size: SettingsRowSize = .standard) {
        self.size = size
    }

    public func makeBody(configuration: Configuration) -> some View {
        SettingsFocusBody(configuration: configuration, size: size)
    }
}

public struct SettingsFormButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        SettingsFormButtonBody(configuration: configuration)
    }
}

private struct SettingsFormButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        SettingsFocusRow(isFocused: isFocused, isPressed: configuration.isPressed, size: .contained) {
            Group {
                if configuration.role == .destructive {
                    configuration.label
                        .plozzForeground(.primary)
                        .environment(\.settingsRowIsDestructive, true)
                } else {
                    configuration.label
                }
            }
            .settingsFormRowLayout()
        }
    }
}

public extension View {
    @ViewBuilder
    func settingsFormRowLayout() -> some View {
        #if os(tvOS)
        self
            .environment(\.settingsFormTextInset, 0)
            .frame(
                maxWidth: .infinity,
                minHeight: SettingsRowMetrics.minHeight(.primary),
                alignment: .leading
            )
            .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
            .padding(.vertical, SettingsRowMetrics.verticalPadding(.primary))
        #else
        self
        #endif
    }

    func settingsFormTextLayout() -> some View {
        modifier(SettingsFormTextLayout())
    }
}

private struct SettingsFormTextLayout: ViewModifier {
    @Environment(\.settingsFormTextInset) private var inset

    func body(content: Content) -> some View {
        #if os(tvOS)
        content
            .environment(\.settingsFormTextInset, 0)
            .padding(.horizontal, inset)
        #else
        content
        #endif
    }
}

public struct PlozzPanelHeaderButtonStyle: ButtonStyle {
    private let cornerRadius: CGFloat

    public init(cornerRadius: CGFloat = 14) {
        self.cornerRadius = cornerRadius
    }

    public func makeBody(configuration: Configuration) -> some View {
        PlozzPanelHeaderButtonBody(
            configuration: configuration,
            cornerRadius: cornerRadius
        )
    }
}

private struct PlozzPanelHeaderButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let cornerRadius: CGFloat

    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let foreground = colorScheme == .dark ? Color.white : Color.black
        let focusForeground = colorScheme == .dark ? Color.black : Color.white

        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(isFocused ? focusForeground : foreground)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(
                shape.fill(
                    isFocused
                    ? foreground
                    : foreground.opacity(colorScheme == .dark ? 0.12 : 0.08)
                )
            )
            .overlay(shape.stroke(foreground.opacity(isFocused ? 0 : 0.18), lineWidth: 1))
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(nil, value: isFocused)
    }
}

private struct SettingsFocusBody: View {
    let configuration: ButtonStyle.Configuration
    let size: SettingsRowSize
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        SettingsFocusRow(isFocused: isFocused, isPressed: configuration.isPressed, size: size) {
            configuration.label
        }
    }
}

public struct SettingsFocusRow<Content: View>: View {
    private let isFocused: Bool
    private let isPressed: Bool
    private let size: SettingsRowSize
    private let content: Content
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.settingsRowsHaveDividers) private var hasDividers
    @Environment(\.settingsFormTextInset) private var textInset
    @Environment(\.settingsContainedCornerRadius) private var containedCornerRadius

    public init(
        isFocused: Bool, isPressed: Bool = false, size: SettingsRowSize = .standard,
        @ViewBuilder content: () -> Content
    ) {
        self.isFocused = isFocused
        self.isPressed = isPressed
        self.size = size
        self.content = content()
    }

    private var effectiveSize: SettingsRowSize {
        #if os(tvOS)
        size == .standard && textInset > 0 ? .contained : size
        #else
        size
        #endif
    }

    private var corner: CGFloat {
        switch effectiveSize {
        case .standard: 16
        case .prominent: 18
        case .contained: containedCornerRadius
        case .navigation: SettingsRowMetrics.navigationCornerRadius
        }
    }

    private var focusInsetH: CGFloat {
        switch effectiveSize {
        case .standard: 16
        case .prominent: 10
        case .contained, .navigation: 0
        }
    }

    private var focusInsetV: CGFloat {
        if hasDividers { return 0 }
        return switch effectiveSize {
        case .standard: 4
        case .prominent: 6
        case .contained, .navigation: 0
        }
    }

    private var focusFill: Color {
        colorScheme == .dark ? Color.white : Color.black
    }
    private var focusForeground: Color {
        colorScheme == .dark ? Color.black : Color.white
    }

    public var body: some View {
        content
            .environment(\.settingsFormTextInset, 0)
            .font(SettingsRowMetrics.titleFont)
            .environment(\.settingsRowIsFocused, isFocused)
            .environment(\.settingsRowFocusForeground, focusForeground)
            .background(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(isFocused ? focusFill : Color.clear)
                    .padding(.horizontal, isFocused ? -focusInsetH : 0)
                    .padding(.vertical, isFocused ? -focusInsetV : 0)
                    .shadow(
                        color: Color.black.opacity(isFocused ? 0.30 : 0),
                        radius: isFocused ? 14 : 0,
                        y: isFocused ? 6 : 0
                    )
            )
            .background {
                if effectiveSize == .navigation {
                    Color.clear.settingsGroupSurface(cornerRadius: corner)
                }
            }
            .contentShape(Rectangle())
            .foregroundStyle(isFocused ? AnyShapeStyle(focusForeground) : AnyShapeStyle(.primary))
            .opacity(isPressed ? 0.88 : 1.0)
    }
}

// MARK: - Focus-aware environment values

private struct SettingsRowIsFocusedKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct SettingsRowIsDestructiveKey: EnvironmentKey {
    static let defaultValue = false
}

private struct SettingsRowFocusForegroundKey: EnvironmentKey {
    static let defaultValue: Color = .white
}

private struct SettingsFormRowsFlushLeadingKey: EnvironmentKey {
    static let defaultValue = true
}

private struct SettingsRowsHaveDividersKey: EnvironmentKey {
    static let defaultValue = false
}

private struct SettingsFormTextInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

public extension EnvironmentValues {
    @Entry var settingsContainedCornerRadius: CGFloat = SettingsRowMetrics.formRowCornerRadius

    var settingsRowIsDestructive: Bool {
        get { self[SettingsRowIsDestructiveKey.self] }
        set { self[SettingsRowIsDestructiveKey.self] = newValue }
    }

    var settingsFormTextInset: CGFloat {
        get { self[SettingsFormTextInsetKey.self] }
        set { self[SettingsFormTextInsetKey.self] = newValue }
    }

    var settingsFormRowsFlushLeading: Bool {
        get { self[SettingsFormRowsFlushLeadingKey.self] }
        set { self[SettingsFormRowsFlushLeadingKey.self] = newValue }
    }

    var settingsRowsHaveDividers: Bool {
        get { self[SettingsRowsHaveDividersKey.self] }
        set { self[SettingsRowsHaveDividersKey.self] = newValue }
    }

    var settingsRowIsFocused: Bool {
        get { self[SettingsRowIsFocusedKey.self] }
        set { self[SettingsRowIsFocusedKey.self] = newValue }
    }
    var settingsRowFocusForeground: Color {
        get { self[SettingsRowFocusForegroundKey.self] }
        set { self[SettingsRowFocusForegroundKey.self] = newValue }
    }
}

// MARK: - Adaptive helpers used by row content

public struct SettingsRowSecondaryStyle: ViewModifier {
    public init() {}

    public func body(content: Content) -> some View {
        content.plozzForeground(.secondary)
    }
}

public struct SettingsRowIconStyle: ViewModifier {
    @Environment(\.settingsRowIsDestructive) private var isDestructive
    @Environment(\.settingsRowIsFocused) private var focused
    @Environment(\.settingsRowFocusForeground) private var focusFg
    @Environment(\.themePalette) private var palette

    public init() {}

    public func body(content: Content) -> some View {
        #if os(iOS)
        content
            .symbolRenderingMode(.monochrome)
            .fontWeight(.medium)
            .plozzForeground(.primary)
        #else
        if isDestructive {
            content.plozzForeground(.primary)
        } else {
            content.foregroundStyle(focused ? focusFg : palette.secondaryText)
        }
        #endif
    }
}

public struct SettingsRowGreenIndicatorStyle: ViewModifier {
    @Environment(\.settingsRowIsFocused) private var focused
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public func body(content: Content) -> some View {
        let tint: Color = {
            guard focused else { return .green }
            return colorScheme == .dark
                ? Color(red: 0.10, green: 0.50, blue: 0.22)  // darker on white card
                : Color(red: 0.55, green: 0.95, blue: 0.65)  // lighter on black card
        }()
        return content.foregroundStyle(tint)
    }

}

public struct SettingsSelectionIndicator: View {
    public init() {}

    public var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.title3)
            .settingsRowGreenIndicator()
    }
}

public struct SettingsCheckmark: View {
    public let isChecked: Bool
    public var prominence: SettingsRowProminence

    public init(isChecked: Bool, prominence: SettingsRowProminence = .primary) {
        self.isChecked = isChecked
        self.prominence = prominence
    }

    private var glyphFont: Font {
        #if os(tvOS)
        SettingsRowMetrics.descriptionFont.weight(.semibold)
        #else
        prominence == .primary ? .headline.weight(.bold) : .callout.weight(.bold)
        #endif
    }

    public var body: some View {
        Image(systemName: "checkmark")
            .font(glyphFont)
            .opacity(isChecked ? 1 : 0)
            .accessibilityHidden(true)
    }
}

public struct SettingsIconLabelStyle: LabelStyle {
    @ScaledMetric(relativeTo: .body) private var iconColumnWidth = SettingsRowMetrics.iconColumnWidth

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        Label {
            configuration.title
                #if os(iOS)
                .plozzForeground(.primary)
                .anchorPreference(key: SettingsRowTitleAnchorKey.self, value: .bounds) { [$0] }
                #endif
        } icon: {
            configuration.icon
                .frame(width: iconColumnWidth)
                .settingsRowIcon()
        }
    }
}

public extension View {
    func settingsRowSecondary() -> some View { modifier(SettingsRowSecondaryStyle()) }
    func settingsRowIcon() -> some View { modifier(SettingsRowIconStyle()) }
    func settingsRowGreenIndicator() -> some View { modifier(SettingsRowGreenIndicatorStyle()) }
}

// MARK: - Settings typography scale (10-foot UI)

public extension View {
    func settingsFeatureTitle() -> some View {
        font(.title2.weight(.bold)).foregroundStyle(.primary)
    }

    func settingsSectionHeader() -> some View {
        #if os(tvOS)
        font(SettingsRowMetrics.descriptionFont.weight(.semibold))
            .textCase(.uppercase)
            .tracking(1.8)
            .plozzForeground(.secondary)
            .settingsFormTextLayout()
        #else
        font(.subheadline.weight(.bold))
            .textCase(.uppercase)
            .tracking(1.8)
            .plozzForeground(.secondary)
        #endif
    }

    func settingsHelperText() -> some View {
        font(SettingsRowMetrics.helperFont).plozzForeground(.secondary)
            .settingsFormTextLayout()
    }

    func settingsSectionDescription() -> some View {
        font(SettingsRowMetrics.descriptionFont).plozzForeground(.tertiary)
            .settingsFormTextLayout()
    }
}
#endif

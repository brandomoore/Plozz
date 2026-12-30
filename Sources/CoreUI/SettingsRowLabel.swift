#if canImport(SwiftUI)
import SwiftUI

// MARK: - Shared row body (one- or two-line)

private extension VerticalAlignment {
    enum RowTitleIcon: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat {
            d[VerticalAlignment.center]
        }
    }
    static let rowTitleIcon = VerticalAlignment(RowTitleIcon.self)
}

package struct ExperimentalSettingsLabel: View {
    let title: Text
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var horizontalInset: CGFloat = 10
    @ScaledMetric(relativeTo: .caption) private var verticalInset: CGFloat = 4

    package init(title: Text) { self.title = title }

    package var body: some View {
        ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 8) { title; badge }
            }
            VStack(alignment: .leading, spacing: 4) { title; badge }
        }
        .accessibilityElement(children: .combine)
    }

    private var badge: some View {
        Text("Experimental")
            .font(.caption.weight(.medium))
            .settingsRowSecondary()
            .padding(.horizontal, horizontalInset)
            .padding(.vertical, verticalInset)
            .background(.quaternary, in: Capsule())
    }
}

public struct SettingsRowLabel<Secondary: View, Trailing: View>: View {
    private let icon: String?
    private let assetIcon: String?
    private let customIcon: AnyView?
    private let title: Text
    private var isExperimental = false
    private let secondary: Secondary
    private let trailing: Trailing
    private let contentInsets: EdgeInsets?

    private var titleFont: Font {
        #if os(tvOS)
        SettingsRowMetrics.titleFont
        #else
        .callout.weight(.medium)
        #endif
    }

    public init(
        icon: String?,
        assetIcon: String? = nil,
        title: LocalizedStringResource,
        @ViewBuilder secondary: () -> Secondary = { EmptyView() },
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.init(icon: icon, assetIcon: assetIcon, title: Text(title),
                  secondary: secondary, trailing: trailing)
    }

    public init(
        icon: String?,
        assetIcon: String? = nil,
        title: Text,
        isExperimental: Bool = false,
        @ViewBuilder secondary: () -> Secondary = { EmptyView() },
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.icon = icon
        self.assetIcon = assetIcon
        self.customIcon = nil
        self.contentInsets = nil
        self.title = title
        self.isExperimental = isExperimental
        self.secondary = secondary()
        self.trailing = trailing()
    }

    public init<Icon: View>(
        title: Text,
        contentInsets: EdgeInsets? = nil,
        @ViewBuilder icon: () -> Icon,
        @ViewBuilder secondary: () -> Secondary = { EmptyView() },
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.icon = nil
        self.assetIcon = nil
        self.customIcon = AnyView(icon())
        self.title = title
        self.contentInsets = contentInsets
        self.secondary = secondary()
        self.trailing = trailing()
    }

    public var body: some View {
        Group {
            if let contentInsets {
                rowContent.padding(contentInsets)
            } else {
                #if os(tvOS)
                rowContent.settingsFormRowLayout()
                #else
                rowContent
                    .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
                    .padding(.vertical, 12)
                #endif
            }
        }
        .contentShape(Rectangle())
    }

    private var rowContent: some View {
        HStack(spacing: 16) {
            HStack(alignment: .rowTitleIcon, spacing: SettingsRowMetrics.iconTitleSpacing) {
                if let customIcon {
                    customIcon
                        .alignmentGuide(.rowTitleIcon) { $0[VerticalAlignment.center] }
                } else if let assetIcon {
                    SettingsBrandIcon(name: assetIcon)
                        .frame(width: SettingsRowMetrics.iconColumnWidth, height: SettingsRowMetrics.iconColumnWidth)
                        .settingsRowIcon()
                        .alignmentGuide(.rowTitleIcon) { $0[VerticalAlignment.center] }
                } else if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 22, weight: .regular))
                        .frame(width: SettingsRowMetrics.iconColumnWidth, height: SettingsRowMetrics.iconColumnWidth)
                        .settingsRowIcon()
                        .alignmentGuide(.rowTitleIcon) { $0[VerticalAlignment.center] }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Group {
                        if isExperimental {
                            ExperimentalSettingsLabel(title: title)
                        } else {
                            title
                        }
                    }
                    .font(titleFont)
                    .alignmentGuide(.rowTitleIcon) { $0[VerticalAlignment.center] }
                    secondary
                }
            }
            Spacer(minLength: 12)
            trailing
        }
    }
}

public struct SettingsBrandIcon: View {
    private let name: String
    #if os(iOS)
    @ScaledMetric private var iconSize: CGFloat
    #else
    private let iconSize: CGFloat
    #endif

    public init(name: String) {
        self.name = name
        let isSeerr = name == ProfileSettingsCategory.seerr.assetIcon
        #if os(iOS)
        _iconSize = ScaledMetric(wrappedValue: isSeerr ? 16 : 22, relativeTo: .body)
        #else
        iconSize = isSeerr ? 20 : 22
        #endif
    }

    public var body: some View {
        Image(decorative: name)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: iconSize, height: iconSize)
    }
}
#endif

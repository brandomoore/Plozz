#if canImport(SwiftUI)
import SwiftUI

// The shared, theme-aware list-row focus style (`SettingsFocusButtonStyle`), its
// `SettingsRowSize`, the `settingsRowIsFocused` / `settingsRowFocusForeground`
// environment values, and the `.settingsRowSecondary()/Icon()/GreenIndicator()`
// helpers now live in CoreUI (`SettingsRowFocusStyle.swift`) so other modules —
// e.g. the music rails' "See All" — can focus identically instead of drifting
// from a private copy.
//
// The row BODY now lives here too, rather than in FeatureSettings: the profile
// actions (Appearance / Profile Lock / Kids Profile) are rendered from
// FeatureProfiles as well as from Settings, and a second hand-rolled row would
// have been the start of exactly the drift this file exists to prevent.

// MARK: - Shared row body (one- or two-line)

private extension VerticalAlignment {
    /// Aligns the leading icon to the vertical center of the *title line* rather
    /// than the whole title+subtitle block, so on two-line rows the icon pairs
    /// with the title instead of floating between the two lines. On one-line rows
    /// the title *is* the block, so this collapses to a plain centered icon.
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

/// The shared body of a Settings list row: a leading icon, a primary `title`,
/// an optional SECOND line beneath the title, and a trailing accessory.
///
/// Wrap it in a `NavigationLink` or `Button` and apply
/// ``SettingsFocusButtonStyle`` to turn it into a live nav / toggle row — the
/// two-column shape stays identical whether the second line is descriptive
/// text, a strip of account avatars, or nothing at all, so every row reads as
/// one control family. Leave `secondary` unset for a plain one-line row; pass a
/// view (a subtitle, an avatar strip…) for the two-line variant. The `trailing`
/// slot carries a value + chevron for navigation, or an On/Off word for an
/// in-place toggle.
///
/// Row content adapts to focus automatically: pair inner text with
/// `.settingsRowSecondary()` so it inverts against the focus card.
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

    /// Row label that is app COPY — the common case, so literals work unchanged.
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

    /// Row label already built as `Text` — used when the caller must decide
    /// between copy and verbatim content (e.g. a brand name).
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
            // Icon + text share a custom alignment so the icon centers on the
            // TITLE line, not the two-line block. The trailing accessory stays in
            // the outer HStack (default center), so the chevron keeps centering on
            // the full row height.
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

/// A template mark inside the same icon column as the neighboring SF Symbols.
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

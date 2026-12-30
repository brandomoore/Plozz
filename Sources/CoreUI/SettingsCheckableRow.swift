#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public struct SettingsCheckableRow: View {
    let title: Text
    var subtitle: Text? = nil
    var subtitleProvider: ProviderKind? = nil
    var titleLineLimit: Int? = 1
    var subtitleLineLimit: Int? = 2
    var icon: String? = nil
    let isChecked: Bool
    var isEnabled: Bool = true
    var prominence: SettingsRowProminence = .primary
    var flushLeading: Bool = true
    var size: SettingsRowSize = .standard
    var usesGroupInsets = false
    let action: () -> Void
    @Environment(\.settingsFormRowsFlushLeading) private var groupFlushLeading
    @ScaledMetric(relativeTo: .footnote) private var sourceMarkSize: CGFloat = 20

    public init(
        title: Text, subtitle: Text? = nil, subtitleProvider: ProviderKind? = nil, titleLineLimit: Int? = 1,
        subtitleLineLimit: Int? = 2, icon: String? = nil, isChecked: Bool,
        isEnabled: Bool = true, prominence: SettingsRowProminence = .primary,
        flushLeading: Bool = true, size: SettingsRowSize = .standard, usesGroupInsets: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.subtitleProvider = subtitleProvider
        self.titleLineLimit = titleLineLimit
        self.subtitleLineLimit = subtitleLineLimit
        self.icon = icon
        self.isChecked = isChecked
        self.isEnabled = isEnabled
        self.prominence = prominence
        self.flushLeading = flushLeading
        self.size = size
        self.usesGroupInsets = usesGroupInsets
        self.action = action
    }

    private var labelInset: CGFloat { SettingsRowMetrics.horizontalPadding }

    private var rowSpacing: CGFloat { SettingsRowMetrics.spacing(prominence) }
    private var iconSize: CGFloat { prominence == .primary ? 24 : 20 }
    private var iconFrame: CGFloat { prominence == .primary ? 34 : 30 }
    private var titleFont: Font {
        if usesGroupInsets { return .body.weight(.medium) }
        #if os(tvOS)
        return SettingsRowMetrics.titleFont
        #else
        return prominence == .primary ? .headline.weight(.semibold) : .callout.weight(.medium)
        #endif
    }
    private var minRowHeight: CGFloat { SettingsRowMetrics.minHeight(prominence) }
    private var verticalPadding: CGFloat { SettingsRowMetrics.verticalPadding(prominence) }
    private var ownsGroupInsets: Bool {
        #if os(tvOS)
        false
        #else
        usesGroupInsets
        #endif
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: rowSpacing) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: iconSize, weight: .semibold))
                        .frame(width: iconFrame, alignment: .center)
                        .settingsRowIcon()
                }
                VStack(alignment: .leading, spacing: 2) {
                    title
                        .font(titleFont)
                        .lineLimit(titleLineLimit)
                    if let subtitle {
                        HStack(spacing: 6) {
                            if let subtitleProvider {
                                ProviderBrandMark(provider: subtitleProvider, size: sourceMarkSize, showsBackground: false)
                                    .accessibilityHidden(true)
                            }
                            subtitle
                                .font(SettingsRowMetrics.descriptionFont)
                                .settingsRowSecondary()
                                .lineLimit(subtitleLineLimit)
                        }
                    }
                }
                Spacer(minLength: rowSpacing)
                SettingsCheckmark(isChecked: isChecked, prominence: prominence)
            }
            .frame(minHeight: ownsGroupInsets ? 44 : minRowHeight)
            .padding(.vertical, ownsGroupInsets ? 12 : verticalPadding)
            .padding(.horizontal, ownsGroupInsets ? 16 : labelInset)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.35)
        }
        .buttonStyle(SettingsFocusButtonStyle(size: size))
        .disabled(!isEnabled)
        .padding(.leading, !usesGroupInsets && flushLeading && groupFlushLeading ? -labelInset : 0)
        .accessibilityAddTraits(isChecked ? .isSelected : [])
        .containerValue(\.settingsContentOwnsInsets, ownsGroupInsets)
    }
}

#endif

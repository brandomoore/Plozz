#if canImport(SwiftUI)
import SwiftUI

public struct LabeledSettingRow<Trailing: View>: View {
    private let title: LocalizedStringResource
    private let subtitle: LocalizedStringResource?
    private let labelWidth: CGFloat
    private let trailingAlignment: Alignment
    private let trailing: Trailing

    public init(
        _ title: LocalizedStringResource,
        subtitle: LocalizedStringResource? = nil,
        labelWidth: CGFloat = 240,
        trailingAlignment: Alignment = .leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.labelWidth = labelWidth
        self.trailingAlignment = trailingAlignment
        self.trailing = trailing()
    }

    public var body: some View {
        #if os(tvOS)
        ViewThatFits(in: .horizontal) {
            horizontalRow
            VStack(alignment: .leading, spacing: SettingsFormMetrics.relatedControlSpacing) {
                label(wrapping: true)
                trailing
                    .frame(maxWidth: .infinity, alignment: trailingAlignment)
            }
        }
        .settingsFormTextLayout()
        #else
        horizontalRow
        #endif
    }

    private var horizontalRow: some View {
        HStack(alignment: .center, spacing: 24) {
            label(wrapping: false)
            trailing
                .frame(maxWidth: .infinity, alignment: trailingAlignment)
        }
    }

    private func label(wrapping: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(SettingsRowMetrics.titleFont)
                .lineLimit(wrapping ? nil : 1)
                .fixedSize(horizontal: !wrapping, vertical: wrapping)
            if let subtitle {
                Text(subtitle)
                    #if os(tvOS)
                    .font(SettingsRowMetrics.helperFont)
                    .settingsRowSecondary()
                    #else
                    .font(.footnote)
                    .plozzForeground(.secondary)
                    #endif
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(
            minWidth: wrapping ? 0 : labelWidth,
            maxWidth: wrapping ? .infinity : nil,
            alignment: .leading
        )
    }
}

#endif

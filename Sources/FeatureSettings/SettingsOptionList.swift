#if canImport(SwiftUI)
import SwiftUI
import CoreUI

struct SettingsCheckGroup<Content: View>: View {
    var rowSize: SettingsRowSize = .standard
    @ViewBuilder var content: () -> Content
    private var cornerRadius: CGFloat {
        #if os(tvOS)
        rowSize == .contained ? SettingsFormMetrics.groupCornerRadius : PlozzTheme.Metrics.Radius.card
        #else
        PlozzTheme.Metrics.Radius.card
        #endif
    }

    var body: some View {
        content()
            .padding(.vertical, rowSize == .contained ? SettingsRowMetrics.formGroupInset : 10)
            .padding(.horizontal, rowSize == .contained ? SettingsRowMetrics.formGroupInset : 22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
            #if os(tvOS)
            .environment(\.settingsFormTextInset, rowSize == .contained ? SettingsRowMetrics.horizontalPadding : 0)
            #endif
    }
}

struct SettingsCheckList<Option: Hashable & Identifiable>: View {
    let options: [Option]
    var title: (Option) -> Text
    var subtitle: (Option) -> Text? = { _ in nil }
    var icon: (Option) -> String? = { _ in nil }
    var isEnabled: (Option) -> Bool = { _ in true }
    var bordered: Bool = true
    var prominence: SettingsRowProminence = .secondary
    var flushLeading: Bool = true
    var isChecked: (Option) -> Bool
    var onToggle: (Option) -> Void

    private var list: some View {
        SettingsControlRows(nonTVSpacing: SettingsRowMetrics.formRowSpacing) {
            ForEach(options) { option in
                SettingsCheckableRow(
                    title: title(option),
                    subtitle: subtitle(option),
                    icon: icon(option),
                    isChecked: isChecked(option),
                    isEnabled: isEnabled(option),
                    prominence: prominence,
                    flushLeading: flushLeading,
                    action: { onToggle(option) }
                )
            }
        }
    }

    var body: some View {
        if bordered {
            SettingsCheckGroup { list }
        } else {
            list
        }
    }
}

#endif

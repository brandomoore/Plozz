#if canImport(SwiftUI)
import SwiftUI
import CoreUI

/// The shared bordered container that groups a checkmark list in the Settings
/// detail pane — the same treatment as the Customize Home "Rows on Home" cards,
/// so every checkmark section (Theme, Display Size, Music Player style, Circadian
/// options, …) reads as one grouped box. ``SettingsOptionList`` / ``SettingsCheckList``
/// wrap themselves in it by default; pass `bordered: false` when the list already
/// sits inside another container (e.g. a Customize Home group card) to avoid a
/// double border. Standard rows retain their horizontal focus bleed; contained
/// form rows use equal insets and a radius derived from this container.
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

/// A vertical, checkable list of **independent** options — each row toggles on/off
/// on its own (multi-select), unlike ``SettingsOptionList``'s single selection.
///
/// Used by the Customize Home screen (and Your Servers & Libraries) to pick which
/// rows / libraries are on. Reuses ``SettingsCheckableRow`` so the checkmark and
/// focus card match Display Size / Theme exactly (maintainer's "share checkmarks"
/// direction), but defaults to `.secondary` prominence: these lists are the
/// **children** of a master toggle, so they read a step lighter than the
/// primary single-select pickers.
struct SettingsCheckList<Option: Hashable & Identifiable>: View {
    let options: [Option]
    var title: (Option) -> Text
    var subtitle: (Option) -> Text? = { _ in nil }
    var icon: (Option) -> String? = { _ in nil }
    /// Per-option enablement. A `false` row is dimmed and non-focusable (e.g. a
    /// source that depends on an integration that isn't configured yet).
    var isEnabled: (Option) -> Bool = { _ in true }
    /// Wrap the list in the shared bordered container. Default `true`; pass
    /// `false` when the list already sits inside another container (e.g. a
    /// Customize Home group card that provides its own border + header).
    var bordered: Bool = true
    /// Row weight. Defaults to `.secondary` because a multi-select list is a
    /// sub-section under a master toggle; override to `.primary` for a rare
    /// top-level multi-select.
    var prominence: SettingsRowProminence = .secondary
    /// Pass `false` when the list sits inside a bordered card so its rows' focus
    /// cards nest concentrically with the card instead of hugging its border.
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

#if canImport(SwiftUI)
import CoreModels
import SwiftUI

/// A tappable "…" menu drawn on media artwork, populated from the same
/// environment action handler that backs the press-and-hold context menu.
///
/// Exists because a long-press is discoverable on tvOS (where every card is
/// focused before it's chosen) but effectively hidden on a touch card — the
/// episode rows on the detail page already had a visible affordance while
/// Continue Watching cards only had the hidden gesture. Sharing one definition
/// keeps both surfaces offering the same actions.
///
/// Renders nothing when no handler is installed or the item has no actions, so
/// it never leaves a dead control on a card.
public struct MediaItemEllipsisMenu: View {
    private let item: MediaItem

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.mediaItemActionHandler) private var handler
    @Environment(\.mediaItemActionContext) private var context
    @Environment(\.mediaItemNavigator) private var navigator
    @Environment(\.mediaTitleActions) private var titleActions

    public init(item: MediaItem) {
        self.item = item
    }

    /// Padding that places the GLYPH `inset` from the artwork edge while keeping
    /// the full tap target. The target is deliberately larger than the glyph, so
    /// padding the control by `inset` would push the dots much further in than
    /// asked; this subtracts the target's own slack instead.
    private var edgePadding: CGFloat {
        max(metrics.artworkMenuInset - (metrics.artworkMenuTargetSize - metrics.artworkMenuGlyphSize) / 2, 0)
    }

    public var body: some View {
        let actions = availableActions()
        let titleAction = titleActions?.action(for: item)
        if !actions.isEmpty || titleAction != nil {
            Menu {
                ForEach(actions) { action in
                    Button(role: action.isDestructive ? .destructive : nil) {
                        perform(action)
                    } label: {
                        Label(action.title, systemImage: action.systemImage)
                    }
                    .accessibilityLabel(Text(action.title))
                    .accessibilityValue(
                        action.accessibilityState.map(Text.init) ?? Text(verbatim: "")
                    )
                }
                if let titleAction {
                    Button(action: titleAction.perform) { Label(titleAction.title, systemImage: titleAction.symbol) }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: metrics.artworkMenuGlyphSize, weight: .bold))
                    .foregroundStyle(.white)
                    // Flat by design: legibility comes from the artwork scrim, not
                    // from a shadow on the glyph. The tap target is deliberately
                    // larger than the glyph — sizing the frame TO the glyph (the
                    // first cut) produced a 21pt control, half Apple's minimum.
                    .frame(
                        width: metrics.artworkMenuTargetSize,
                        height: metrics.artworkMenuTargetSize
                    )
                    .contentShape(Circle())
            }
            .padding(edgePadding)
            .accessibilityLabel("More actions for \(item.title)")
        }
    }

    private func availableActions() -> [MediaItemAction] {
        let actions = handler?.actions(for: item, context: context) ?? []
        return actions.filter { !$0.isNavigation || navigator != nil }
    }

    private func perform(_ action: MediaItemAction) {
        if action.isNavigation {
            if let navigator, let target = item.navigationTarget(for: action) {
                navigator(target)
            }
        } else {
            handler?.perform(action, on: item, context: context)
        }
    }
}

#endif

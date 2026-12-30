#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public struct MediaItemEllipsisMenu: View {
    private let item: MediaItem

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.mediaItemActionHandler) private var handler
    @Environment(\.mediaItemActionContext) private var context
    @Environment(\.mediaItemNavigator) private var navigator

    public init(item: MediaItem) {
        self.item = item
    }

    private var edgePadding: CGFloat {
        max(metrics.artworkMenuInset - (metrics.artworkMenuTargetSize - metrics.artworkMenuGlyphSize) / 2, 0)
    }

    public var body: some View {
        let actions = availableActions()
        if !actions.isEmpty {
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
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: metrics.artworkMenuGlyphSize, weight: .bold))
                    .foregroundStyle(.white)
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

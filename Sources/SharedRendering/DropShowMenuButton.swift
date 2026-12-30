import CoreModels
import SwiftUI

package struct DropShowMenuButton: View {
    let item: MediaItem
    let model: DroppedShowsModel?
    let isCurrent: @MainActor () -> Bool

    package init(item: MediaItem, model: DroppedShowsModel?, isCurrent: @escaping @MainActor () -> Bool = { true }) {
        self.item = item
        self.model = model
        self.isCurrent = isCurrent
    }

    package var body: some View {
        if let model, let action = MediaItemActionCatalog.dropAction(for: item, isDropped: model.isDropped(item)) {
            Button {
                guard isCurrent() else { return }
                model.setDropped(action == .dropShow, for: item)
            } label: {
                Label { Text(action.title) } icon: { Image(systemName: action.systemImage) }
            }
            .accessibilityValue(action.accessibilityState.map(Text.init) ?? Text(verbatim: ""))
        }
    }
}

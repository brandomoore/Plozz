#if os(tvOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVGlassFavouriteFiltersPage: View {
    let model: LiveTVModel
    let top: CGFloat
    let canvasHeight: CGFloat
    var preferredFocusID: String?
    let onNew: () -> Void
    let onEdit: (String) -> Void
    let onBack: () -> Void

    private struct Hold: Equatable {
        var filterID: String
        var confirming = false
    }

    @State private var hold: Hold?
    @Environment(\.locale) private var locale

    private var rows: [LiveTVGlassFilterRow] {
        model.favoriteFilterList.map {
            LiveTVGlassFilterRow(id: $0.id, name: model.favoriteFilterName($0), count: model.favoriteFilterCount($0))
        }
    }

    var body: some View {
        let rows = rows
        let items = LiveTVGlassFavouriteFiltersPlan.items(rows: rows, locale: locale)
        let metrics = LiveTVGlassFavouriteFiltersPlan.metrics(maxHeight: canvasHeight - top - 30)
        ZStack(alignment: .topLeading) {
            LiveTVGlassListPanel(
                items: items,
                metrics: metrics,
                look: .menu,
                initialFocusID: LiveTVGlassFavouriteFiltersPlan.initialFocusID(
                    preferred: preferredFocusID, selected: model.selectedFavoriteFilterID, rows: rows),
                onSelect: { id in
                    if id == LiveTVGlassFavouriteFiltersPlan.newRowID { onNew() } else { onEdit(id) }
                },
                onHold: { id in
                    if rows.contains(where: { $0.id == id }) { hold = Hold(filterID: id) }
                },
                onBack: onBack
            )
            .disabled(hold != nil)
            if let hold, let index = rows.firstIndex(where: { $0.id == hold.filterID }) {
                holdMenu(hold, index: index, rows: rows, items: items, metrics: metrics)
            }
        }
        .frame(
            width: metrics.width + LiveTVGlassFavouriteFiltersPlan.holdMenuGap + LiveTVGlassFilterHoldMenu.metrics.width,
            alignment: .topLeading)
        .onChange(of: rows.map(\.id)) { _, ids in
            if let hold, !ids.contains(hold.filterID) { self.hold = nil }
        }
    }

    private func holdMenu(
        _ hold: Hold, index: Int, rows: [LiveTVGlassFilterRow], items: [LiveTVGlassListItem], metrics: LiveTVGlassListMetrics
    ) -> some View {
        let content = hold.confirming
            ? LiveTVGlassFilterHoldMenu.confirmation(name: rows[index].name, locale: locale)
            : LiveTVGlassFilterHoldMenu.content(index: index, count: rows.count)
        let rowTop = rowTop(of: hold.filterID, items: items, metrics: metrics)
        return LiveTVGlassContextMenu(
            entries: content.entries,
            title: content.title,
            metrics: LiveTVGlassFilterHoldMenu.metrics,
            initialFocusID: content.initialFocusID,
            onSelect: { select($0, hold: hold) },
            onClose: { self.hold = hold.confirming ? Hold(filterID: hold.filterID) : nil }
        )
        .id(hold.confirming)
        .offset(
            x: metrics.width + LiveTVGlassFavouriteFiltersPlan.holdMenuGap,
            y: LiveTVGlassFilterHoldMenu.top(rowTop: top + rowTop, content: content, canvasHeight: canvasHeight) - top)
    }

    private func rowTop(of id: String, items: [LiveTVGlassListItem], metrics: LiveTVGlassListMetrics) -> CGFloat {
        var top = metrics.padding
        for item in items {
            if item.id == id { break }
            top += metrics.height(of: item)
        }
        return top - metrics.scrollOffset(items: items, focusedID: id)
    }

    private func select(_ id: String, hold: Hold) {
        switch id {
        case "edit":
            self.hold = nil
            onEdit(hold.filterID)
        case "up", "down":
            self.hold = nil
            model.moveFavoriteFilter(id: hold.filterID, id == "up" ? .up : .down)
        case LiveTVGlassFilterHoldMenu.deleteID:
            self.hold = Hold(filterID: hold.filterID, confirming: true)
        case LiveTVGlassFilterHoldMenu.confirmDeleteID:
            self.hold = nil
            model.deleteFavoriteFilter(id: hold.filterID)
        default:
            self.hold = Hold(filterID: hold.filterID)
        }
    }
}
#endif

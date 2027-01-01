#if os(tvOS)
import CoreGraphics
import CoreModels
import FeatureLiveTVCore
import Foundation

struct LiveTVGlassFilterRow: Identifiable, Equatable {
    let id: String
    var name: String
    var count: Int
}

enum LiveTVGlassFavouriteFiltersPlan {
    static let newRowID = "filters-new"
    static let backRowID = "filters-back"

    static func metrics(maxHeight: CGFloat) -> LiveTVGlassListMetrics {
        LiveTVGlassListMetrics(
            width: LiveTVGlassQuickMenuLayout.minWidth, padding: 14, rowHeight: 62, labelHeight: 52,
            fontSize: 28, cornerRadius: 45, maxHeight: maxHeight)
    }

    static let holdMenuGap: CGFloat = 16

    static func items(rows: [LiveTVGlassFilterRow], locale: Locale = .current) -> [LiveTVGlassListItem] {
        var items: [LiveTVGlassListItem] = [
            .title(id: backRowID, text: LiveTVDisplayText.resolve("Smart Guides", locale: locale)),
            .row(.init(id: newRowID, title: LiveTVDisplayText.resolve("New Smart Guide", locale: locale), icon: "plus")),
            .divider(id: "filters")
        ]
        items += rows.map {
            .row(.init(id: $0.id, title: $0.name, count: LiveTVGlassFormatting.shortCount($0.count), isFacet: true))
        }
        if !rows.isEmpty { items.append(.footer(LiveTVDisplayText.resolve("Hold Select to move or delete", locale: locale))) }
        return items
    }

    static func size(rowCount: Int, maxHeight: CGFloat) -> CGSize {
        let metrics = metrics(maxHeight: maxHeight)
        let placeholders = (0..<rowCount).map { LiveTVGlassFilterRow(id: "row-\($0)", name: "", count: 0) }
        return CGSize(
            width: metrics.width + holdMenuGap + LiveTVGlassFilterHoldMenu.metrics.width,
            height: metrics.panelHeight(for: items(rows: placeholders)))
    }

    static func focusID(afterDeleting id: String, rows: [LiveTVGlassFilterRow]) -> String {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return newRowID }
        let remaining = rows.filter { $0.id != id }
        return remaining.isEmpty ? newRowID : remaining[min(index, remaining.count - 1)].id
    }

    static func initialFocusID(preferred: String?, selected: String?, rows: [LiveTVGlassFilterRow]) -> String {
        for id in [preferred, selected] {
            if let id, rows.contains(where: { $0.id == id }) { return id }
        }
        return newRowID
    }
}

enum LiveTVGlassFilterHoldMenu {
    static let metrics = LiveTVGlassListMetrics(
        width: 380, padding: 14, rowHeight: 62, labelHeight: 52, fontSize: 28, cornerRadius: 44, maxHeight: 1080)
    static let deleteID = "delete"
    static let confirmDeleteID = "confirm-delete"
    static let cancelID = "cancel"

    struct Content: Equatable {
        var title: String?
        var entries: [LiveTVGlassContextEntry]
        var initialFocusID: String
    }

    static func content(index: Int, count: Int) -> Content {
        var entries = [LiveTVGlassContextEntry(id: "edit", title: "Edit", icon: "pencil")]
        if index > 0 { entries.append(.init(id: "up", title: "Move Up", icon: "chevron.up")) }
        if index < count - 1 { entries.append(.init(id: "down", title: "Move Down", icon: "chevron.down")) }
        entries.append(.init(id: deleteID, title: "Delete", icon: "trash", isDestructive: true))
        return Content(title: nil, entries: entries, initialFocusID: "edit")
    }

    static func confirmation(name: String, locale: Locale = .current) -> Content {
        Content(
            title: LiveTVDisplayText.resolve("Delete “\(name)”?", locale: locale),
            entries: [
                .init(id: confirmDeleteID, title: "Delete", icon: "trash", isDestructive: true),
                .init(id: cancelID, title: "Cancel", icon: "xmark")
            ],
            initialFocusID: cancelID)
    }

    static func height(of content: Content) -> CGFloat {
        2 * metrics.padding + CGFloat(content.entries.count) * metrics.rowHeight + (content.title == nil ? 0 : metrics.labelHeight)
    }

    static func top(rowTop: CGFloat, content: Content, canvasHeight: CGFloat) -> CGFloat {
        let wanted = rowTop - metrics.padding - (content.title == nil ? 0 : metrics.labelHeight)
        return min(max(wanted, 24), max(24, canvasHeight - height(of: content) - 24))
    }
}

enum LiveTVGlassTagPickerNote: Equatable {
    case pickTags
    case duplicate
    case saveFailed
    case channels(Int)

    func resource(locale: Locale) -> LocalizedStringResource {
        switch self {
        case .pickTags: "Pick tags — channels must have them all"
        case .duplicate: "Already a Smart Guide"
        case .saveFailed: "Couldn’t save the Smart Guide"
        case .channels(1): "1 channel"
        case let .channels(count):
            "\(count) channels"
        }
    }

    var text: String { LiveTVDisplayText.resolve(resource(locale: .current), locale: .current) }
}

struct LiveTVGlassTagPickerDraft: Equatable {
    let editingID: String?
    private(set) var tagIDs: [String]
    var name: String

    init(editing filter: LiveTVFavoriteFilter?, defaultTagIDs: [String] = []) {
        editingID = filter?.id
        tagIDs = filter?.tagIDs ?? defaultTagIDs
        name = filter?.name ?? ""
    }

    mutating func replaceTags(_ ids: [String]) { tagIDs = ids }

    func isPicked(_ id: String) -> Bool { tagIDs.contains(id) }

    mutating func toggle(_ id: String) {
        if let index = tagIDs.firstIndex(of: id) { tagIDs.remove(at: index); return }
        if let opposite = LiveTVFilterTagCatalog.opposite(of: id) { tagIDs.removeAll { $0 == opposite } }
        tagIDs.append(id)
    }

    var title: LocalizedStringResource {
        editingID == nil ? "New Smart Guide" : "Edit Smart Guide"
    }

    var displayName: String {
        name.isEmpty ? (tagIDs.isEmpty ? "" : LiveTVFilterTagCatalog.name(for: tagIDs)) : name
    }

    func note(check: LiveTVFavoriteFilterState.SaveCheck, matchingCount: Int, saveFailed: Bool) -> LiveTVGlassTagPickerNote {
        if saveFailed { return .saveFailed }
        if tagIDs.isEmpty { return .pickTags }
        if check == .duplicate { return .duplicate }
        return .channels(matchingCount)
    }

    static func canSave(_ check: LiveTVFavoriteFilterState.SaveCheck) -> Bool { check == .ok }
}

enum LiveTVGlassTagPickerMetrics {
    static let top: CGFloat = 40
    static let maxWidth: CGFloat = 1_180
    static let bottomMargin: CGFloat = 40
    static let rightMargin: CGFloat = 40
    static let padding: CGFloat = 40
    static let cornerRadius: CGFloat = 44
    static let titleSize: CGFloat = 38
    static let titleHeight: CGFloat = 52
    static let noteSize: CGFloat = 26
    static let fontSize: CGFloat = 26
    static let chipHeight: CGFloat = 56
    static let chipPadding: CGFloat = 26
    static let spacing: CGFloat = 14
    static let nameWidth: CGFloat = 620
    static let fieldWidth: CGFloat = 520
    static let labelHeight: CGFloat = 50
    static let labelSize: CGFloat = 23
    static let sectionGap: CGFloat = 12
    static let bottomFade: CGFloat = 70

    static var fixedRowTop: CGFloat { padding + titleHeight + 22 }
    static var fixedHeight: CGFloat { fixedRowTop + chipHeight + 18 }

    static func width(leading: CGFloat, canvasWidth: CGFloat, scale: CGFloat) -> CGFloat {
        min(maxWidth * scale, canvasWidth - leading - rightMargin) / scale
    }

    static func height(canvasHeight: CGFloat, scale: CGFloat) -> CGFloat {
        (canvasHeight - top - bottomMargin) / scale
    }
}

enum LiveTVGlassTagSheetMetrics {
    static let margin: CGFloat = 40
    static let padding: CGFloat = 48
    static let cornerRadius: CGFloat = 44
    static let titleSize: CGFloat = 34
    static let titleHeight: CGFloat = 52
    static let noteSize: CGFloat = 26
    static let fontSize: CGFloat = 26
    static let chipHeight: CGFloat = 56
    static let spacing: CGFloat = 14
    static let buttonPadding: CGFloat = 26
    static let nameWidth: CGFloat = 620
    static let searchWidth: CGFloat = 560
    static let labelColumn: CGFloat = 250
    static let labelSize: CGFloat = 24
    static let sectionGap: CGFloat = 30
    static let tagPadding: CGFloat = 18
    static let tagGap: CGFloat = 2
    static let bottomFade: CGFloat = 70
    static let moreMenuWidth: CGFloat = 560
    static let moreRowHeight: CGFloat = 92

    static var fixedRowTop: CGFloat { padding + titleHeight + 22 }
    static var fixedHeight: CGFloat { fixedRowTop + chipHeight + 18 }

    static func size(canvas: CGSize, scale: CGFloat) -> CGSize {
        CGSize(width: (canvas.width - 2 * margin) / scale, height: (canvas.height - 2 * margin) / scale)
    }
}

enum LiveTVGlassTagHighlight {
    static func parts(of title: String, query: String) -> (before: String, match: String?, after: String) {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, let range = title.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return (title, nil, "")
        }
        return (String(title[..<range.lowerBound]), String(title[range]), String(title[range.upperBound...]))
    }
}

enum LiveTVGlassTagMoreMenu {
    struct Row: Identifiable, Equatable {
        enum Kind: Equatable { case saveDefault, restoreDefault }
        let kind: Kind
        let title: LocalizedStringResource
        let subtitle: String
        let isEnabled: Bool
        var id: Kind { kind }
    }

    @MainActor
    static func rows(draft: LiveTVGlassTagPickerDraft, model: LiveTVModel, locale: Locale) -> [Row] {
        rows(
            draftTagIDs: draft.tagIDs, defaultTagIDs: model.favoriteFilterDefaultTagIDs,
            canSave: model.canSaveFavoriteFilterDefault(draft.tagIDs), canRestore: model.canRestoreFavoriteFilterDefault(draft.tagIDs),
            locale: locale)
    }

    static func rows(
        draftTagIDs: [String], defaultTagIDs: [String], canSave: Bool, canRestore: Bool, locale: Locale = .current
    ) -> [Row] {
        let draftName = draftTagIDs.isEmpty ? LiveTVDisplayText.resolve("No tags", locale: locale)
            : LiveTVFilterTagCatalog.name(for: draftTagIDs)
        return [
            Row(
                kind: .saveDefault, title: "Save as Default",
                subtitle: LiveTVDisplayText.resolve("New Smart Guides start with \(draftName)", locale: locale), isEnabled: canSave),
            Row(
                kind: .restoreDefault, title: "Restore Default",
                subtitle: defaultTagIDs.isEmpty ? LiveTVDisplayText.resolve("No default saved", locale: locale)
                    : LiveTVFilterTagCatalog.name(for: defaultTagIDs), isEnabled: canRestore)
        ]
    }
}
#endif

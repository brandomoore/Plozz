#if os(tvOS)
import FeatureLiveTVCore
import Foundation

enum LiveTVFilterListRow: Equatable {
    case myChannels
    case filter(String)
    case providerGroup(String)
    case newFilter
    case setUpMyChannels
    case search

    static let myChannelsID = "all"
    static let newFilterID = "newFilter"
    static let setUpMyChannelsID = "setUpMyChannels"
    static let searchID = "search"
    static let searchFieldID = "findSmartGuide"
    static let filterPrefix = "filter:"
    static let providerGroupPrefix = "group:"

    init?(entryID: String) {
        switch entryID {
        case Self.myChannelsID: self = .myChannels
        case Self.newFilterID: self = .newFilter
        case Self.setUpMyChannelsID: self = .setUpMyChannels
        case Self.searchID: self = .search
        case let id where id.hasPrefix(Self.filterPrefix) && id.count > Self.filterPrefix.count:
            self = .filter(String(id.dropFirst(Self.filterPrefix.count)))
        case let id where id.hasPrefix(Self.providerGroupPrefix) && id.count > Self.providerGroupPrefix.count:
            self = .providerGroup(String(id.dropFirst(Self.providerGroupPrefix.count)))
        default: return nil
        }
    }

    var entryID: String {
        switch self {
        case .myChannels: Self.myChannelsID
        case let .filter(id): Self.filterPrefix + id
        case let .providerGroup(name): Self.providerGroupPrefix + name
        case .newFilter: Self.newFilterID
        case .setUpMyChannels: Self.setUpMyChannelsID
        case .search: Self.searchID
        }
    }
}

struct LiveTVFilterListFilter: Equatable {
    var id: String
    var name: String
    var channelCount: Int?
}

struct LiveTVFilterListGroup: Equatable {
    var name: String
    var channelCount: Int
}

enum LiveTVFilterList {
    static func entries(
        allowsManaging: Bool, myChannelsCount: Int, mergedTotal: Int, showsTotal: Bool,
        filters: [LiveTVFilterListFilter], selectedFilterID: String?, categoryIsSelected: Bool,
        providerGroups: [LiveTVFilterListGroup]? = nil, selectedCategory: String? = nil, query: String = "",
        locale: Locale = .current
    ) -> [LiveTVGlassQuickMenuEntry] {
        func title(_ copy: LocalizedStringResource) -> String { LiveTVDisplayText.resolve(copy, locale: locale) }
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ entry: LiveTVGlassQuickMenuEntry) -> Bool {
            guard !words.isEmpty, entry.kind == .myChannels || entry.kind == .favoriteFilter else { return true }
            return entry.title.range(of: words, options: [.caseInsensitive, .diacriticInsensitive], locale: locale) != nil
        }
        var entries: [LiveTVGlassQuickMenuEntry]
        if allowsManaging {
            entries = [LiveTVGlassQuickMenuEntry(
                id: LiveTVFilterListRow.searchFieldID, kind: .searchField,
                title: providerGroups == nil ? title("Find a Smart Guide") : title("Find a Group"),
                glyph: .search)]
            entries.append(LiveTVGlassQuickMenuEntry.myChannels(
                id: LiveTVFilterListRow.myChannelsID, title: title("My Channels"), count: myChannelsCount,
                mergedTotal: mergedTotal, showsTotal: showsTotal,
                isSelected: !categoryIsSelected && selectedFilterID == nil))
            if let providerGroups {
                entries += providerGroups.map { group in
                    LiveTVGlassQuickMenuEntry(
                        id: LiveTVFilterListRow.providerGroup(group.name).entryID, kind: .favoriteFilter, title: group.name,
                        count: LiveTVGlassFormatting.shortCount(group.channelCount),
                        isSelected: selectedFilterID == nil && group.name == selectedCategory)
                }
            } else {
                entries += filters.map { filter in
                    LiveTVGlassQuickMenuEntry(
                        id: LiveTVFilterListRow.filter(filter.id).entryID, kind: .favoriteFilter, title: filter.name,
                        count: filter.channelCount.map(LiveTVGlassFormatting.shortCount), isSelected: filter.id == selectedFilterID)
                }
                entries.append(.init(
                    id: LiveTVFilterListRow.newFilterID, kind: .newFilter, title: title("New Smart Guide"),
                    glyph: .plus))
            }
            entries = entries.filter(matches)
        } else {
            entries = [LiveTVGlassQuickMenuEntry(
                id: LiveTVFilterListRow.myChannelsID, kind: .myChannels, title: title("Kids' Channels"),
                count: LiveTVGlassFormatting.shortCount(myChannelsCount), isSelected: true)]
        }
        return entries
    }

    static func focusEntryID(afterDeleting id: String, filterIDs: [String]) -> String {
        guard let index = filterIDs.firstIndex(of: id) else { return LiveTVFilterListRow.myChannelsID }
        let remaining = filterIDs.filter { $0 != id }
        guard !remaining.isEmpty else { return LiveTVFilterListRow.myChannelsID }
        return LiveTVFilterListRow.filter(remaining[min(index, remaining.count - 1)]).entryID
    }

    static func returnFocusID(afterOpening row: LiveTVFilterListRow) -> String? {
        switch row {
        case .myChannels, .filter, .providerGroup, .newFilter, .setUpMyChannels, .search: row.entryID
        }
    }
}

enum LiveTVFilterOption: String, Equatable {
    case edit, move, delete
    case setUp

    var title: LocalizedStringResource {
        switch self {
        case .edit: "Edit"
        case .move: "Move"
        case .delete: "Delete"
        case .setUp: "Set Up My Channels"
        }
    }

    var icon: String {
        switch self {
        case .edit: "pencil"
        case .move: "arrow.up.arrow.down"
        case .delete: "trash"
        case .setUp: "slider.horizontal.3"
        }
    }

    var entry: LiveTVGlassContextEntry {
        LiveTVGlassContextEntry(id: rawValue, title: title, icon: icon, isDestructive: self == .delete)
    }
}

enum LiveTVFilterOptions {
    static func options(for row: LiveTVFilterListRow, allowsManaging: Bool) -> [LiveTVFilterOption] {
        switch row {
        case .filter: [.edit, .move, .delete]
        case .myChannels: allowsManaging ? [.setUp] : []
        case .providerGroup, .newFilter, .setUpMyChannels, .search: []
        }
    }
}

enum LiveTVFilterMove {
    static func canMove(_ direction: LiveTVFavoriteFilterState.Direction, filterID: String, order: [String]) -> Bool {
        guard let index = order.firstIndex(of: filterID) else { return false }
        switch direction {
        case .up: return index > 0
        case .down: return index < order.count - 1
        }
    }

    static func order(
        after direction: LiveTVFavoriteFilterState.Direction, filterID: String, in order: [String]
    ) -> [String] {
        guard canMove(direction, filterID: filterID, order: order), let index = order.firstIndex(of: filterID) else { return order }
        var moved = order
        moved.swapAt(index, direction == .up ? index - 1 : index + 1)
        return moved
    }

    struct Step: Equatable {
        let filterID: String
        let direction: LiveTVFavoriteFilterState.Direction
    }

    static func steps(from source: IndexSet, to destination: Int, order: [String]) -> [Step] {
        var current = order
        let valid = source.filter { order.indices.contains($0) }
        var target = order.enumerated().filter { !valid.contains($0.offset) }.map(\.element)
        let insertAt = min(max(0, destination - valid.filter { $0 < destination }.count), target.count)
        target.insert(contentsOf: valid.sorted().map { order[$0] }, at: insertAt)
        var steps: [Step] = []
        for (index, id) in target.enumerated() {
            guard var position = current.firstIndex(of: id) else { continue }
            while position > index {
                steps.append(Step(filterID: id, direction: .up))
                current.swapAt(position, position - 1)
                position -= 1
            }
        }
        return steps
    }
}
#endif

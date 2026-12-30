import Foundation

public enum MediaItemSortOrder {
    public static func alphabetBucket(for item: MediaItem) -> String {
        LibraryLetterIndex.bucket(forPrefix: sortName(item))
    }

    public static func supportsLocalOrdering(_ field: SortField) -> Bool {
        switch field {
        case .random: return false
        default: return true
        }
    }

    public static func isOrderedBefore(
        _ lhs: MediaItem,
        _ rhs: MediaItem,
        sort: SortDescriptor,
        identityTieBreak: Bool = true
    ) -> Bool {
        isOrderedBefore(lhs, rhs, sort: sort, identityTieBreak: identityTieBreak, names: nil)
    }

    public static func sorted(_ items: [MediaItem], by sort: SortDescriptor) -> [MediaItem] {
        sorted(items, by: sort, checkCancellation: {})
    }

    public static func sorted(
        _ items: [MediaItem], by sort: SortDescriptor, checkCancellation: () throws -> Void
    ) rethrows -> [MediaItem] {
        try sorted(items, by: sort, groupByShowName: false, checkCancellation: checkCancellation)
    }

    static func sorted(
        _ items: [MediaItem], by sort: SortDescriptor, groupByShowName: Bool, checkCancellation: () throws -> Void
    ) rethrows -> [MediaItem] {
        let names = try items.enumerated().map { index, item in
            if index.isMultiple(of: 256) { try checkCancellation() }
            return sortName(item)
        }
        let showNames: [String]? = groupByShowName ? try items.indices.map { index in
            if index.isMultiple(of: 256) { try checkCancellation() }
            let item = items[index]
            if item.kind == .season || item.kind == .episode, let title = item.parentTitle,
               !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return derivedSortName(title)
            }
            return names[index]
        } : nil
        var comparisons = 0
        return try items.indices.sorted {
            comparisons += 1
            if comparisons.isMultiple(of: 256) { try checkCancellation() }
            if let showNames, let order = compareNames(
                items[$0], items[$1], ascending: sort.direction == .ascending, names: (showNames[$0], showNames[$1])
            ) { return order }
            return isOrderedBefore(items[$0], items[$1], sort: sort, identityTieBreak: true, names: (names[$0], names[$1]))
        }.map { items[$0] }
    }

    private static func isOrderedBefore(
        _ lhs: MediaItem, _ rhs: MediaItem, sort: SortDescriptor,
        identityTieBreak: Bool, names: (String, String)?
    ) -> Bool {
        let ascending = sort.direction == .ascending
        let order: Bool?
        switch sort.field {
        case .name, .random:
            order = compareNames(lhs, rhs, ascending: ascending, names: names)
        case .dateAdded:
            order = compare(lhs.librarySortValues?.dateAdded, rhs.librarySortValues?.dateAdded, ascending: ascending)
        case .lastEpisodeDateAdded:
            order = compare(lhs.librarySortValues?.lastEpisodeDateAdded, rhs.librarySortValues?.lastEpisodeDateAdded, ascending: ascending)
        case .communityRating:
            order = compare(lhs.librarySortValues?.audienceRating, rhs.librarySortValues?.audienceRating, ascending: ascending)
        case .year:
            order = compare(lhs.productionYear, rhs.productionYear, ascending: ascending)
        case .criticRating:
            order = compare(lhs.librarySortValues?.criticRating, rhs.librarySortValues?.criticRating, ascending: ascending)
        case .userRating:
            order = compare(lhs.librarySortValues?.userRating, rhs.librarySortValues?.userRating, ascending: ascending)
        case .contentRating:
            order = compare(lhs.officialRating, rhs.officialRating, ascending: ascending)
        case .progress:
            order = compare(lhs.playedPercentage ?? 0, rhs.playedPercentage ?? 0, ascending: ascending)
        case .plays:
            order = compare(lhs.librarySortValues?.playCount, rhs.librarySortValues?.playCount, ascending: ascending)
        case .lastPlayed:
            order = compare(lhs.lastPlayedAt, rhs.lastPlayedAt, ascending: ascending)
        case .releaseDate:
            if let result = compare(lhs.releaseDate, rhs.releaseDate, ascending: ascending) {
                return result
            }
            if let result = compare(lhs.productionYear, rhs.productionYear, ascending: ascending) {
                return result
            }
            order = compareNames(lhs, rhs, ascending: true, names: names)
        case .runtime:
            if let result = compare(lhs.runtime, rhs.runtime, ascending: ascending) {
                return result
            }
            order = compareNames(lhs, rhs, ascending: true, names: names)
        }
        if let order { return order }
        if let order = compareNames(lhs, rhs, ascending: true, names: names) { return order }
        guard identityTieBreak else { return false }
        if lhs.sourceAccountID != rhs.sourceAccountID {
            return (lhs.sourceAccountID ?? "") < (rhs.sourceAccountID ?? "")
        }
        return lhs.id < rhs.id
    }

    public static func sortName(_ item: MediaItem) -> String {
        if let name = item.librarySortValues?.sortName, !name.isEmpty {
            return name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        return derivedSortName(item.title)
    }

    private static func derivedSortName(_ title: String) -> String {
        let folded = title
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for article in ["the ", "a ", "an "] where folded.hasPrefix(article) {
            return ignoringLeadingApostrophes(in: String(folded.dropFirst(article.count)))
        }
        return ignoringLeadingApostrophes(in: folded)
    }

    package static let leadingApostrophes = "'‘’"

    package static func ignoringLeadingApostrophes(in key: String) -> String {
        let scalars = key.unicodeScalars
        guard let start = scalars.firstIndex(where: { !leadingApostrophes.unicodeScalars.contains($0) }),
              start != scalars.startIndex else { return key }
        return String(scalars[start...])
    }

    private static func compareNames(
        _ lhs: MediaItem,
        _ rhs: MediaItem,
        ascending: Bool, names: (String, String)? = nil
    ) -> Bool? {
        let result = (names?.0 ?? sortName(lhs)).compare(names?.1 ?? sortName(rhs), options: [.numeric])
        guard result != .orderedSame else { return nil }
        return ascending ? result == .orderedAscending : result == .orderedDescending
    }

    private static func compare<Value: Comparable>(
        _ lhs: Value?,
        _ rhs: Value?,
        ascending: Bool
    ) -> Bool? {
        switch (lhs, rhs) {
        case let (left?, right?):
            guard left != right else { return nil }
            return ascending ? left < right : left > right
        case (nil, .some): return false
        case (.some, nil): return true
        case (nil, nil): return nil
        }
    }
}

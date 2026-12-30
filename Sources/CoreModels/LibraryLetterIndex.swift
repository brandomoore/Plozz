import Foundation

public struct LibraryLetterIndexEntry: Equatable, Sendable {
    public let letter: String
    /// A nil index requires an exact lookup, not an estimated offset, because cross-server
    /// deduplication can change each letter's position.
    public let startIndex: Int?

    public init(letter: String, startIndex: Int? = nil) {
        self.letter = letter
        self.startIndex = startIndex
    }
}

public enum LibraryLetterIndex {
    public static func deferredEntries(direction: SortDirection) -> [LibraryLetterIndexEntry] {
        let letters = direction == .ascending ? railLetters : Array(railLetters.reversed())
        return letters.map { LibraryLetterIndexEntry(letter: $0) }
    }

    public static func findPosition(
        pageSize: Int = 200,
        fetch: @Sendable (Int, Int) async throws -> MediaPage,
        matches: @Sendable (MediaItem) async throws -> Bool
    ) async throws -> Int? {
        let limit = max(1, min(pageSize, 200))
        var offset = 0
        var previousLastIDs = Set<String>()
        while true {
            try Task.checkCancellation()
            let page = try await fetch(offset, limit)
            try Task.checkCancellation()
            guard page.startIndex == offset, page.totalCount >= 0,
                  page.items.count <= limit else { throw AppError.invalidResponse }
            for (index, item) in page.items.enumerated() {
                try Task.checkCancellation()
                if try await matches(item) {
                    try Task.checkCancellation()
                    return offset + index
                }
            }
            if page.items.isEmpty {
                guard offset >= page.totalCount else { throw AppError.serverUnreachable }
                return nil
            }
            let last = page.items[page.items.count - 1]
            let key = "\(last.sourceAccountID ?? ""):\(last.id)"
            guard previousLastIDs.insert(key).inserted else { throw AppError.invalidResponse }
            let (next, overflow) = offset.addingReportingOverflow(page.items.count)
            guard !overflow else { throw AppError.invalidResponse }
            offset = next
            if page.totalCount > 0, offset >= page.totalCount { return nil }
        }
    }

    public static let railLetters: [String] = {
        let letters = (UnicodeScalar("A").value...UnicodeScalar("Z").value)
            .compactMap { UnicodeScalar($0).map(String.init) }
        return ["#"] + letters
    }()

    public static func bucket(forPrefix prefix: String) -> String {
        guard let first = prefix.uppercased().first else { return "#" }
        return (first >= "A" && first <= "Z") ? String(first) : "#"
    }

    public static func entries(
        bucketCountsAscending: [(letter: String, count: Int)],
        direction: SortDirection
    ) -> [LibraryLetterIndexEntry] {
        let ordered = direction == .ascending ? bucketCountsAscending : Array(bucketCountsAscending.reversed())
        var entries: [LibraryLetterIndexEntry] = []
        var seen = Set<String>()
        var cumulativeBefore = 0
        for (letter, rawCount) in ordered {
            let count = max(0, rawCount)
            guard count > 0 else { continue }
            if seen.insert(letter).inserted {
                entries.append(LibraryLetterIndexEntry(letter: letter, startIndex: cumulativeBefore))
            }
            cumulativeBefore += count
        }
        return entries
    }

    public static func entries(
        lessThanOffsetsByLetter offsetsByLetter: [String: Int],
        totalCount: Int,
        lastLetterCount: Int? = nil,
        direction: SortDirection
    ) -> [LibraryLetterIndexEntry] {
        guard totalCount > 0 else { return [] }
        let letters = railLetters.filter { $0 != "#" }   // "A"…"Z", ascending.

        func offset(before letter: String) -> Int {
            min(max(0, offsetsByLetter[letter] ?? 0), totalCount)
        }

        var buckets: [(letter: String, count: Int)] = []
        buckets.append((letter: "#", count: offset(before: "A")))
        for (i, letter) in letters.enumerated() {
            let start = offset(before: letter)
            let nextStart: Int = (i + 1 < letters.count)
                ? max(start, offset(before: letters[i + 1]))
                : lastLetterCount.map { min(totalCount, start + max(0, $0)) } ?? totalCount
            buckets.append((letter: letter, count: nextStart - start))
        }
        if let lastLetterCount {
            let end = min(totalCount, offset(before: "Z") + max(0, lastLetterCount))
            buckets.append((letter: "#", count: totalCount - end))
        }
        return entries(bucketCountsAscending: buckets, direction: direction)
    }
}

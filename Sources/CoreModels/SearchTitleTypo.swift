import Foundation

/// A last-resort *lookup*, not an identity rule. Never merge media by spelling.
public struct SearchTitleTypo: Sendable {
    public static let resultLimit = 3
    public let words: [String]

    public init?(_ query: LibrarySearchQuery) {
        guard query.titleWithoutYear == nil, query.text.utf8.count <= 96,
              query.text.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || "-'’".contains($0) }) else { return nil }
        let words = MediaItemIdentity.normalizedTitle(query.text).split(separator: " ").map(String.init)
        guard (1...8).contains(words.count), words.contains(where: Self.editable) else { return nil }
        self.words = words
    }

    public static func editable(_ word: String) -> Bool {
        (6...32).contains(word.count) && word.allSatisfy(\.isLetter)
            && !word.allSatisfy { "ivxlcdm".contains($0) }
    }

    /// One letter inserted, dropped, substituted, or swapped with its neighbor
    /// in exactly one long word. Require the same first two letters and all
    /// other words (including sequel numbers) in the same order.
    public func accepts(_ normalizedTitle: String) -> Bool {
        guard normalizedTitle.utf8.count <= 100 else { return false }
        let parts = normalizedTitle.split(separator: " ")
        guard parts.count == words.count else { return false }
        var changed = false
        for (lhs, rhs) in zip(words, parts) where lhs != rhs {
            guard !changed, Self.editable(lhs), Self.editable(String(rhs)),
                  lhs.prefix(2) == rhs.prefix(2) else { return false }
            let a = Array(lhs), b = Array(rhs)
            guard abs(a.count - b.count) <= 1 else { return false }
            let i = zip(a, b).prefix(while: ==).count
            if a.count == b.count {
                guard a.dropFirst(i + 1).elementsEqual(b.dropFirst(i + 1))
                        || (i + 1 < a.count && a[i] == b[i + 1] && a[i + 1] == b[i]
                            && a.dropFirst(i + 2).elementsEqual(b.dropFirst(i + 2))) else { return false }
            } else {
                let (long, short) = a.count > b.count ? (a, b) : (b, a)
                guard long.dropFirst(i + 1).elementsEqual(short.dropFirst(i)) else { return false }
            }
            changed = true
        }
        return changed
    }

    public func confirmed(_ items: [MediaItem], correction: String) -> [MediaItem] {
        guard accepts(correction) else { return [] }
        return Array(items.lazy.filter { item in
            (item.kind == .movie || item.kind == .series)
                && (MediaItemIdentity.normalizedTitle(item.title) == correction
                    || item.originalTitle.map(MediaItemIdentity.normalizedTitle) == correction)
        }.prefix(Self.resultLimit))
    }
}

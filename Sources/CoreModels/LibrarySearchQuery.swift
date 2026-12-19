import Foundation

/// Search comparison keys are deliberately independent of cross-server merge identity.
public struct LibrarySearchQuery: Sendable {
    public let text: String
    public let titleWithoutYear: String?
    private let year: Int?
    private let key: TitleKey
    private let tokens: [Substring]
    private let stem: TitleKey?
    /// Only a whole, letter-only input can be interpreted as omitted word spaces.
    public let compactTitleTerm: String?

    public init(_ text: String) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        key = TitleKey(self.text)
        tokens = key.words.split(separator: " ")
        compactTitleTerm = (4...64).contains(key.words.count) && key.literal.allSatisfy(\.isLetter) ? key.words : nil
        if let match = self.text.wholeMatch(of: #/(.+?)\s+(?:\(([0-9]{4})\)|([0-9]{4}))/#),
           let digits = match.2 ?? match.3, let value = Int(digits), (1880...2199).contains(value) {
            let prefix = String(match.1)
            titleWithoutYear = prefix
            stem = TitleKey(prefix)
            year = value
        } else {
            titleWithoutYear = nil
            stem = nil
            year = nil
        }
    }

    /// Pass discovery separately when combining it with library hits. Equal matches
    /// keep provider order unless this catalog supplies comparable popularity scores.
    public func ranked(_ items: [MediaItem], includingDiscovery discovery: [MediaItem] = [],
                       popularityByID: [String: Double] = [:], preservingWholeTitles: Bool = false,
                       prioritizingCredit: (MediaItem) -> Bool = { _ in false }) -> [MediaItem] {
        let preferLibrary = !discovery.isEmpty && tokens.count == 1 && year == nil
        let ordered = (items + discovery).enumerated().map { index, item in
            let titleRank = rank(item)
            let isTitle = item.kind == .movie || item.kind == .series
            let isWhole = isTitle && titleRank <= 3
            let strength = preservingWholeTitles && isWhole ? titleRank - 5 : prioritizingCredit(item) ? -1 : titleRank
            let isEpisode = item.kind == .episode
            // A playable "Avatar: …" belongs ahead of request-only "Avatar"
            // namesakes, but "Avatars" and incidental mentions do not.
            let strongLibraryTitle = preferLibrary && index < items.count && isTitle && titleRank <= Self.leadingTitleRank
            // A single common word can be the exact title of dozens of episodes.
            // Prefer title-level word matches; let an exact episode phrase compete.
            let tier: Int
            if strength < 0 || strongLibraryTitle { tier = -1 }
            else if strength == Self.backendOnlyRank { tier = 3 }
            else if isEpisode { tier = strength <= 3 ? (tokens.count > 1 ? 0 : 1) : 2 }
            else { tier = strength == 8 ? 1 : 0 }
            return (item: item, rank: strength, order: (tier, strength, isEpisode ? 1 : 0))
        }.sorted { $0.order < $1.order }
        var result = ordered.map(\.item)
        guard !popularityByID.isEmpty else { return result }

        // Only compare like-for-like search hits from the same catalog. Keep
        // unscored slots, other kinds, and backend-only suggestions in native order.
        struct Bucket: Hashable {
            let rank: Int
            let kind: MediaItemKind
        }
        var buckets: [Bucket: [(slot: Int, score: Double)]] = [:]
        for (index, hit) in ordered.enumerated() where (0..<Self.backendOnlyRank).contains(hit.rank) {
            guard let score = popularityByID[hit.item.id], score.isFinite, score > 0 else { continue }
            buckets[Bucket(rank: hit.rank, kind: hit.item.kind), default: []].append((index, score))
        }
        for slots in buckets.values where slots.count > 1 {
            for (target, source) in zip(slots, slots.sorted(by: { $0.score > $1.score })) {
                result[target.slot] = ordered[source.slot].item
            }
        }
        return result
    }

    private static let leadingTitleRank = 4
    private static let backendOnlyRank = 9

    public var canSearchCredits: Bool {
        key.words.count >= 2 && titleWithoutYear == nil && key.words.contains(where: \.isLetter)
    }

    /// Match the start of a name or surname, not a character name or a substring inside a word.
    public func matchesPerson(_ name: String) -> Bool {
        matchesCreditName(name)
    }

    public func matchesCreditName(_ name: String) -> Bool {
        guard canSearchCredits else { return false }
        let name = Self.words(Self.fold(name))
        return (" " + name).contains(" " + key.words)
    }

    /// A complete multiword name is strong enough to prefer filmography to title text.
    /// Unlike a surname alone, it need not compete with an exact title.
    public func matchesFullPersonName(_ name: String) -> Bool {
        tokens.count > 1 && canSearchCredits && Self.words(Self.fold(name)) == key.words
    }

    public func matchesCompleteSurname(_ name: String) -> Bool {
        guard tokens.count == 1, canSearchCredits else { return false }
        let parts = Self.words(Self.fold(name)).split(separator: " ")
        return parts.count > 1 && parts.last == tokens.first
    }

    /// A voice action must not start a film or change a watchlist on a partial or fuzzy match.
    public func matchesSpokenName(_ name: String) -> Bool {
        guard !key.literal.isEmpty else { return false }
        let folded = Self.fold(name)
        return folded == key.literal || (!key.words.isEmpty && Self.words(folded) == key.words)
    }

    public func matchesSpokenTitle(_ item: MediaItem) -> Bool {
        guard !key.literal.isEmpty else { return false }
        let title = Self.fold(item.title)
        if title == key.literal { return true }
        guard !key.words.isEmpty else { return false }
        let titles = [Self.words(title), item.originalTitle.map { Self.words(Self.fold($0)) }].compactMap { $0 }
        if titles.contains(key.words) { return true }
        guard let stem, !stem.words.isEmpty, item.productionYear == year else { return false }
        return titles.contains(stem.words)
    }

    /// Do not issue a second request for an already resolved year or a literal
    /// numeric title such as "Blade Runner 2049".
    public func refinementTitle(after items: [MediaItem]) -> String? {
        guard let titleWithoutYear else { return nil }
        return items.contains {
            matchesExplicitYear($0) || Self.joiningPunctuation(Self.fold($0.title)) == key.joined
                || $0.originalTitle.map { Self.joiningPunctuation(Self.fold($0)) } == key.joined
        } ? nil : titleWithoutYear
    }

    public func matchesExplicitYear(_ item: MediaItem) -> Bool {
        guard let stem, !stem.words.isEmpty, item.productionYear == year else { return false }
        return [item.title, item.originalTitle].compactMap { $0 }.contains {
            TitleKey($0).matches(stem)
        }
    }

    public func matchesWholeDisplayTitle(_ item: MediaItem) -> Bool {
        (item.kind == .movie || item.kind == .series) && rank(item) <= 3
    }

    private func rank(_ item: MediaItem) -> Int {
        let title = TitleKey(item.title)
        if title.joined == key.joined { return 0 }
        let original = item.originalTitle == item.title ? nil : item.originalTitle.map(TitleKey.init)
        if let stem, !stem.words.isEmpty, item.productionYear == year,
           title.matches(stem) || original?.matches(stem) == true { return 1 }
        guard !key.words.isEmpty else { return Self.backendOnlyRank }
        let compact = title.spaceJoinedMatch(compactTitleTerm)
        if title.matches(key) || compact == .whole { return 2 }
        if original?.matches(key) == true || original?.spaceJoinedMatch(compactTitleTerm) == .whole { return 3 }
        if title.words.hasPrefix(key.words + " ") || title.alias.hasPrefix(key.alias + " ") || compact == .leading {
            return Self.leadingTitleRank
        }
        if title.words.hasPrefix(key.words) || title.alias.hasPrefix(key.alias) || original?.words.hasPrefix(key.words) == true { return 5 }
        if (" " + title.words + " ").contains(" " + key.words + " ")
            || (" " + title.alias + " ").contains(" " + key.alias + " ") { return 6 }
        let titleTokens = title.words.split(separator: " ")
        if tokens.allSatisfy({ token in titleTokens.contains { $0.hasPrefix(token) } }) { return 7 }
        if title.words.contains(key.words) || original?.words.contains(key.words) == true { return 8 }
        return Self.backendOnlyRank
    }

    private struct TitleKey: Sendable {
        let literal: String
        let words: String
        let joined: String
        let alias: String

        init(_ text: String) {
            literal = fold(text)
            words = LibrarySearchQuery.words(literal)
            joined = joiningPunctuation(literal)
            alias = joined == literal ? words : LibrarySearchQuery.words(joined)
        }

        func matches(_ other: TitleKey) -> Bool { words == other.words || alias == other.alias }

        func spaceJoinedMatch(_ term: String?) -> JoinedMatch? {
            guard let term, joined.contains(where: \.isWhitespace) else { return nil }
            return spaceJoinedPrefix(in: joined, term: term)
        }
    }

    // Drop separators only between letters. Keep sequel numbers, symbols and actual word boundaries.
    private static let joiners = CharacterSet(charactersIn: "-‐‑‒–—·./")
    private static func joiningPunctuation(_ text: String) -> String {
        guard text.rangeOfCharacter(from: joiners) != nil else { return text }
        return text.replacingOccurrences(of: #"(?<=\p{L})[-‐‑‒–—·./](?=\p{L})"#, with: "", options: .regularExpression)
    }

    private enum JoinedMatch { case whole, leading }

    private static func spaceJoinedPrefix(in title: String, term: String) -> JoinedMatch? {
        // Consume whole leading words only: "ironman" matches "Iron Man 2", not "Iron Mankind".
        var remainder = term[...]
        var consumed = 0
        for word in title.split(whereSeparator: \.isWhitespace) {
            if remainder.isEmpty { return consumed > 1 ? .leading : nil }
            guard remainder.hasPrefix(word) else { return nil }
            remainder.removeFirst(word.count)
            consumed += 1
        }
        return remainder.isEmpty && consumed > 1 ? .whole : nil
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func words(_ folded: String) -> String {
        folded.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}

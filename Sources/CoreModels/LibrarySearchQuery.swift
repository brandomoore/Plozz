import Foundation

/// Search comparison keys are deliberately independent of cross-server merge identity.
public struct LibrarySearchQuery: Sendable {
    public let text: String
    public let titleWithoutYear: String?
    private let year: Int?
    private let literal: String
    private let words: String
    private let tokens: [Substring]
    private let stem: String?

    public init(_ text: String) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        literal = Self.fold(self.text)
        words = Self.words(literal)
        tokens = words.split(separator: " ")
        if let match = self.text.wholeMatch(of: #/(.+?)\s+(?:\(([0-9]{4})\)|([0-9]{4}))/#),
           let digits = match.2 ?? match.3, let value = Int(digits), (1880...2199).contains(value) {
            let prefix = String(match.1)
            titleWithoutYear = prefix
            stem = Self.words(Self.fold(prefix))
            year = value
        } else {
            titleWithoutYear = nil
            stem = nil
            year = nil
        }
    }

    /// Equal matches keep provider order unless this catalog supplies comparable popularity scores.
    public func ranked(_ items: [MediaItem], popularityByID: [String: Double] = [:],
                       prioritizingCredit: (MediaItem) -> Bool = { _ in false }) -> [MediaItem] {
        let ordered = items.map { item in
            let strength = prioritizingCredit(item) ? -1 : rank(item)
            let isEpisode = item.kind == .episode
            // A single common word can be the exact title of dozens of episodes.
            // Prefer title-level word matches; let an exact episode phrase compete.
            let tier: Int
            if strength < 0 { tier = -1 }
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

    private static let backendOnlyRank = 9

    public var canSearchCredits: Bool {
        words.count >= 2 && titleWithoutYear == nil && words.contains(where: \.isLetter)
    }

    /// Match the start of a name or surname, not a character name or a substring inside a word.
    public func matchesPerson(_ name: String) -> Bool {
        guard canSearchCredits else { return false }
        let name = Self.words(Self.fold(name))
        return (" " + name).contains(" " + words)
    }

    /// A complete multiword name is strong enough to prefer filmography to title text.
    /// A surname prefix or a single ambiguous word still uses normal title relevance.
    public func matchesFullPersonName(_ name: String) -> Bool {
        tokens.count > 1 && canSearchCredits && Self.words(Self.fold(name)) == words
    }

    /// A voice action must not start a film or change a watchlist on a partial or fuzzy match.
    public func matchesSpokenTitle(_ item: MediaItem) -> Bool {
        !literal.isEmpty && (Self.fold(item.title) == literal || (!words.isEmpty && rank(item) <= 3))
    }

    /// Do not issue a second request for an already resolved year or a literal
    /// numeric title such as "Blade Runner 2049".
    public func refinementTitle(after items: [MediaItem]) -> String? {
        guard let titleWithoutYear else { return nil }
        return items.contains {
            matchesExplicitYear($0) || Self.fold($0.title) == literal || $0.originalTitle.map(Self.fold) == literal
        } ? nil : titleWithoutYear
    }

    public func matchesExplicitYear(_ item: MediaItem) -> Bool {
        guard let stem, !stem.isEmpty, item.productionYear == year else { return false }
        return Self.words(Self.fold(item.title)) == stem
            || item.originalTitle.map { Self.words(Self.fold($0)) } == stem
    }

    private func rank(_ item: MediaItem) -> Int {
        let title = Self.fold(item.title)
        if title == literal { return 0 }
        let titleWords = Self.words(title)
        let originalWords = item.originalTitle.map { Self.words(Self.fold($0)) }
        if let stem, !stem.isEmpty, item.productionYear == year,
           titleWords == stem || originalWords == stem { return 1 }
        guard !words.isEmpty else { return Self.backendOnlyRank }
        if titleWords == words { return 2 }
        if originalWords == words { return 3 }
        if titleWords.hasPrefix(words + " ") { return 4 }
        if titleWords.hasPrefix(words) || originalWords?.hasPrefix(words) == true { return 5 }
        if (" " + titleWords + " ").contains(" " + words + " ") { return 6 }
        let titleTokens = titleWords.split(separator: " ")
        if tokens.allSatisfy({ token in titleTokens.contains { $0.hasPrefix(token) } }) { return 7 }
        if titleWords.contains(words) || originalWords?.contains(words) == true { return 8 }
        return Self.backendOnlyRank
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

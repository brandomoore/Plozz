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

    /// Swift's stable sort preserves provider relevance among equally strong matches.
    public func ranked(_ items: [MediaItem]) -> [MediaItem] {
        items.map { (item: $0, rank: rank($0)) }
            .sorted { $0.rank < $1.rank }.map(\.item)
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
        guard !words.isEmpty else { return 9 }
        if titleWords == words { return 2 }
        if originalWords == words { return 3 }
        if titleWords.hasPrefix(words + " ") { return 4 }
        if titleWords.hasPrefix(words) || originalWords?.hasPrefix(words) == true { return 5 }
        if (" " + titleWords + " ").contains(" " + words + " ") { return 6 }
        let titleTokens = titleWords.split(separator: " ")
        if tokens.allSatisfy({ token in titleTokens.contains { $0.hasPrefix(token) } }) { return 7 }
        if titleWords.contains(words) || originalWords?.contains(words) == true { return 8 }
        return 9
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

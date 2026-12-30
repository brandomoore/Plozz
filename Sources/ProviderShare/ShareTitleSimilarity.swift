import Foundation
import CoreModels

enum ShareTitleSimilarity {
    private static let variantWords: Set<String> = [
        "abridged", "recap", "parody", "condensed", "compilation", "fandub", "gagdub", "reaction",
    ]

    static func addsVariantWord(base: String, extended: String) -> Bool {
        let baseTokens = Set(base.split(separator: " ").map(String.init))
        let addedTokens = Set(extended.split(separator: " ").map(String.init)).subtracting(baseTokens)
        return !addedTokens.isDisjoint(with: variantWords)
    }

    static func titlesNearlyIdentical(_ a: String, _ b: String) -> Bool {
        let na = MediaItemIdentity.normalizedTitle(a)
        let nb = MediaItemIdentity.normalizedTitle(b)
        guard !na.isEmpty, !nb.isEmpty, na != nb else { return na == nb && !na.isEmpty }
        let digitsA = na.filter { $0.isNumber }, digitsB = nb.filter { $0.isNumber }
        guard digitsA == digitsB else { return false }
        let dist = levenshtein(na, nb)
        let shorter = min(na.count, nb.count)
        return dist <= 2 && shorter >= 8 && dist * 6 <= shorter
    }

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let s = Array(a), t = Array(b)
        if s.isEmpty { return t.count }
        if t.isEmpty { return s.count }
        var prev = Array(0...t.count)
        var curr = [Int](repeating: 0, count: t.count + 1)
        for i in 1...s.count {
            curr[0] = i
            for j in 1...t.count {
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[t.count]
    }
}

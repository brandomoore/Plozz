import CoreModels
import Foundation
#if canImport(UIKit)
import UIKit
#endif

enum SearchSpelling {
    @MainActor static func correction(_ typo: SearchTitleTypo) -> String? {
        #if canImport(UIKit)
        let languages = UITextChecker.availableLanguages
        let locale = Locale.current
        guard let language = languages.first(where: { Locale(identifier: $0).identifier == locale.identifier })
            ?? languages.first(where: { Locale(identifier: $0).language.languageCode == locale.language.languageCode }) else { return nil }
        let checker = UITextChecker()
        var candidate: String?
        for (index, word) in typo.words.enumerated() where SearchTitleTypo.editable(word) {
            let range = NSRange(word.startIndex..., in: word)
            guard checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: language) == range else { continue }
            guard candidate == nil else { return nil }
            func alternatives(for spelling: String) -> [String: Int] {
                let guesses = checker.guesses(forWordRange: NSRange(spelling.startIndex..., in: spelling), in: spelling, language: language) ?? []
                var options: [String: Int] = [:]
                for guess in guesses.prefix(6) {
                    var words = typo.words
                    let replacement = MediaItemIdentity.normalizedTitle(guess)
                    words[index] = replacement
                    let title = words.joined(separator: " ")
                    guard typo.accepts(title) else { continue }
                    // A swapped pair or a missed/doubled letter is stronger evidence
                    // than replacing an arbitrary letter ("hallowen" vs "hallowed").
                    let common = zip(word, replacement).prefix(while: ==).count
                    let (long, short) = word.count > replacement.count ? (word, replacement) : (replacement, word)
                    let repeated = long.count != short.count && long.prefix(common).last == long.dropFirst(common).first
                    let swapped = word.count == replacement.count && zip(word, replacement).filter(!=).count == 2
                    options[title] = repeated || swapped ? 0 : 1
                }
                return options
            }
            var options = alternatives(for: word)
            // Some proper names exist only in the title-case system dictionary.
            if options.isEmpty { options = alternatives(for: word.capitalized(with: locale)) }
            guard let best = options.values.min() else { return nil }
            let bestTitles = options.filter { $0.value == best }
            guard bestTitles.count == 1 else { return nil }
            candidate = bestTitles.first?.key
        }
        return candidate
        #else
        return nil
        #endif
    }
}

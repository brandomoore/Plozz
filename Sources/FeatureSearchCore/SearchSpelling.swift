import CoreModels
import Foundation
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

enum SearchSpelling {
    @MainActor static func correction(_ typo: SearchTitleTypo) -> String? {
        #if canImport(UIKit) || os(macOS)
        #if canImport(UIKit)
        let languages = UITextChecker.availableLanguages
        let checker = UITextChecker()
        #else
        let checker = NSSpellChecker.shared
        let languages = checker.availableLanguages
        let document = NSSpellChecker.uniqueSpellDocumentTag()
        defer { checker.closeSpellDocument(withTag: document) }
        #endif
        let locale = Locale.current
        guard let language = languages.first(where: { Locale(identifier: $0).identifier == locale.identifier })
            ?? languages.first(where: { Locale(identifier: $0).language.languageCode == locale.language.languageCode }) else { return nil }
        var candidate: String?
        for (index, word) in typo.words.enumerated() where SearchTitleTypo.editable(word) {
            let range = NSRange(word.startIndex..., in: word)
            #if canImport(UIKit)
            let misspelled = checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: language)
            #else
            let misspelled = checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false,
                                                   inSpellDocumentWithTag: document, wordCount: nil)
            #endif
            guard misspelled == range else { continue }
            guard candidate == nil else { return nil }
            func alternatives(for spelling: String) -> [String: Int] {
                let span = NSRange(spelling.startIndex..., in: spelling)
                #if canImport(UIKit)
                let guesses = checker.guesses(forWordRange: span, in: spelling, language: language) ?? []
                #else
                let guesses = checker.guesses(forWordRange: span, in: spelling, language: language,
                                              inSpellDocumentWithTag: document) ?? []
                #endif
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

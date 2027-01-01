import Foundation

public struct LiveTVSearchPhrase: Equatable, Sendable {
    public let readings: [String]
    public let window: LiveTVSearchWindow?

    public init(_ text: String) {
        (readings, window) = Self.read(String(text.prefix(2_048)))
    }

    public var name: String { readings.first ?? "" }

    public func firstReading(where hasMatch: (String) throws -> Bool) rethrows -> String {
        for reading in readings where try hasMatch(reading) { return reading }
        return name
    }

    public static func nameText(from text: String) -> String { LiveTVSearchPhrase(text).name }

    private struct Word: Equatable {
        let text: String
        let key: String
        let isCountryUS: Bool
    }

    private static func read(_ text: String) -> ([String], LiveTVSearchWindow?) {
        if let quoted = quotedSubject(text) {
            let words = normalizedWords(quoted)
            let window = timeSuffix(in: normalizedWords(text))?.window
            return (words.isEmpty ? [] : [words.map(\.text).joined(separator: " ")], window)
        }
        let words = normalizedWords(text)
        guard !words.isEmpty else {
            let typed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return (typed.isEmpty ? [] : [typed], nil)
        }
        let time = timeSuffix(in: words)
        var readings: [[Word]] = []
        let parsed = parse(time.map { Array(words.dropLast($0.length)) } ?? words)
        readings.append(contentsOf: parsed)
        readings.append(words)
        var seen = Set<String>()
        var result: [String] = []
        for reading in readings where !reading.isEmpty {
            let joined = reading.map(\.text).joined(separator: " ")
            if seen.insert(joined).inserted { result.append(joined) }
            if result.count == 3 { break }
        }
        return (result, time?.window)
    }

    private static func parse(_ input: [Word]) -> [[Word]] {
        var words = input[...]
        func dropPrefix(_ candidates: [[String]]) -> Bool {
            guard let match = candidates.first(where: { starts(words, with: $0) }) else { return false }
            guard words.count > match.count else { return false }
            words = words.dropFirst(match.count)
            return true
        }
        func dropSuffix(_ candidates: [[String]]) {
            guard let match = candidates.first(where: { ends(words, with: $0) }), words.count > match.count else { return }
            words = words.dropLast(match.count)
        }

        while dropPrefix(politeness) {}
        dropSuffix(trailingPoliteness)
        let hadCommand = dropPrefix(commands)
        if hadCommand, let first = words.first, objects.contains(first.key), !first.isCountryUS, words.count > 1 {
            words = words.dropFirst()
        }
        if hadCommand, words.allSatisfy({ objects.contains($0.key) }) { return [] }
        let hadQuantifier = dropPrefix(quantifiers.map { [$0] })
        if hadCommand || hadQuantifier { _ = dropPrefix([["the"]]) }
        dropSuffix(trailingQualifiers)

        var nounEnd = words.startIndex
        while nounEnd < words.endIndex, nouns.contains(words[nounEnd].key) { nounEnd += 1 }
        let nounRun = words[words.startIndex..<nounEnd]
        let hasNoun = nounRun.contains { !fillers.contains($0.key) }
        let afterNouns = words[nounEnd...]
        let introducers = hasNoun ? connectors : (hadCommand || hadQuantifier ? strongConnectors : [])
        if let connector = introducers.first(where: { starts(afterNouns, with: $0) }),
           afterNouns.count > connector.count {
            words = afterNouns.dropFirst(connector.count)
            dropSuffix(trailingQualifiers)
            return trailingNounReadings(Array(words))
        }
        guard hadCommand || hadQuantifier || hasNoun else {
            return trailingNounReadings(Array(words))
        }
        if hasNoun, nounEnd < words.endIndex {
            let rest = Array(words[nounEnd...])
            if hadCommand || hadQuantifier, nounRun.allSatisfy({ !singularNouns.contains($0.key) }) {
                return trailingNounReadings(rest)
            }
            if hadCommand || hadQuantifier {
                return trailingNounReadings(Array(words)) + trailingNounReadings(rest)
            }
        }
        return trailingNounReadings(Array(words))
    }

    private static func trailingNounReadings(_ words: [Word]) -> [[Word]] {
        guard words.count > 1, let last = words.last else { return [words] }
        if pluralNouns.contains(last.key) { return [Array(words.dropLast())] }
        if singularNouns.contains(last.key) { return [words, Array(words.dropLast())] }
        return [words]
    }

    private static func starts(_ words: ArraySlice<Word>, with keys: [String]) -> Bool {
        words.count >= keys.count && zip(words, keys).allSatisfy { $0.key == $1 }
    }

    private static func ends(_ words: ArraySlice<Word>, with keys: [String]) -> Bool {
        words.count >= keys.count && zip(words.suffix(keys.count), keys).allSatisfy { $0.key == $1 }
    }

    private static func timeSuffix(in words: [Word]) -> (window: LiveTVSearchWindow, length: Int)? {
        let keys = words.map(\.key)
        guard var match = timeSuffixMatch(keys), match.length < words.count else { return nil }
        if match.length + 1 < keys.count, keys[keys.count - match.length - 1] == "on" { match.length += 1 }
        let rest = Array(words.dropLast(match.length))
        let subject = parse(rest).first ?? rest
        guard !subject.isEmpty, !subject.allSatisfy({ wordingWords.contains($0.key) }) else { return nil }
        return match
    }

    private static let wordingWords: Set<String> = {
        var words = objects.union(quantifiers)
        for list in [politeness, commands, connectors] { for phrase in list { words.formUnion(phrase) } }
        return words
    }()

    private static func timeSuffixMatch(_ keys: [String]) -> (window: LiveTVSearchWindow, length: Int)? {
        if let hours = hoursSuffix(keys) { return hours }
        for (window, phrases) in fixedTimes {
            if let phrase = phrases.first(where: { keys.count >= $0.count && Array(keys.suffix($0.count)) == $0 }) {
                return (window, phrase.count)
            }
        }
        return nil
    }

    private static func hoursSuffix(_ keys: [String]) -> (window: LiveTVSearchWindow, length: Int)? {
        guard let last = keys.last, last == "hour" || last == "hours",
              let next = keys.lastIndex(of: "next"), next < keys.count - 1 else { return nil }
        let count = keys[(next + 1)..<(keys.count - 1)].filter { $0 != "of" }
        let hours: Int
        switch count.count {
        case 0: hours = 1
        case 1:
            guard let value = Int(count[count.startIndex]) ?? hourWords[count[count.startIndex]] else { return nil }
            hours = value
        default: return nil
        }
        var start = next
        if start > 0, keys[start - 1] == "the" { start -= 1 }
        if start > 0, ["in", "within", "over", "for", "during", "on"].contains(keys[start - 1]) { start -= 1 }
        if start > 0, keys[start - 1] == "on" { start -= 1 }
        return (LiveTVSearchWindow(hours: hours), keys.count - start)
    }

    private static let hourWords: [String: Int] = [
        "one": 1, "a": 1, "an": 1, "two": 2, "couple": 2, "three": 3, "few": 3, "four": 4, "several": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
    ]

    private static let fixedTimes: [(LiveTVSearchWindow, [[String]])] = [
        (.now, phrases([
            "on right now", "right now", "on at the moment", "at the moment", "on now", "currently on", "now",
            "currently",
        ])),
        (.tonight, phrases(["on later tonight", "later tonight", "on tonight", "tonight", "this evening"])),
        (.today, phrases(["on later today", "later today", "on today", "today"])),
        (.anyTime, phrases([
            "at any time", "any time", "anytime", "coming up", "upcoming", "on later", "later", "next", "soon",
        ])),
    ]

    private static func phrases(_ list: [String]) -> [[String]] {
        list.map { $0.split(separator: " ").map(String.init) }.sorted { $0.count > $1.count }
    }

    private static let politeness = phrases([
        "please", "can you", "could you", "would you", "will you", "can i", "could i", "hey", "ok", "okay",
    ])
    private static let trailingPoliteness = phrases(["please", "for me", "for us"])
    private static let commands = phrases([
        "search for", "search", "look for", "looking for", "look up", "find", "show", "get", "list", "give",
        "i want to watch", "i want to see", "i want to find", "i want", "id like to watch", "id like to see", "id like",
        "i would like to watch", "i would like to see", "im looking for", "i am looking for",
        "where can i watch", "where can i find", "where can i see", "where is", "wheres",
        "is there", "are there", "is anything", "do you have", "do we have", "have you got",
        "what", "which", "whats on", "what is on", "whats playing", "what is playing",
        "play", "watch", "tune to", "switch to", "go to", "put on", "open",
    ])
    private static let objects: Set<String> = ["me", "us"]
    private static let quantifiers = ["all", "any", "every", "some", "more", "other"]
    private static let pluralNouns: Set<String> = [
        "channels", "stations", "shows", "programs", "programmes", "movies", "films", "episodes", "listings", "results",
        "things",
    ]
    private static let singularNouns: Set<String> = [
        "channel", "station", "show", "program", "programme", "movie", "film", "episode",
    ]
    private static let fillers: Set<String> = ["the", "of", "a", "an", "tv"]
    private static let nouns: Set<String> = pluralNouns.union(singularNouns).union(fillers)
        .union(["anything", "something", "everything", "stuff", "content"])
    private static let connectors = phrases([
        "that have", "that has", "that had", "that contain", "that contains", "that match", "that matches",
        "that mention", "that mentions", "that show", "that shows", "that play", "that plays", "that are", "that is",
        "that air", "that airs", "which have", "which has", "which contain", "which contains", "which match",
        "which matches", "which show", "which shows", "which play", "which plays", "which are",
        "where the name is", "whose name is", "whose name has", "whose name contains",
        "with the name", "with the word", "with the words", "with the title", "with name", "with title",
        "are showing", "are playing", "are airing", "is showing", "is playing", "is airing", "are on", "is on",
        "have", "has", "with", "about", "on", "for", "showing", "playing", "airing", "having",
        "similar to", "related to", "like",
    ] + strongConnectorList)
    private static let strongConnectorList = [
        "matching", "that match", "containing", "including", "mentioning", "featuring", "called", "named", "titled",
        "with the name", "with the word", "with the words", "with the title",
    ]
    private static let strongConnectors = phrases(strongConnectorList)
    private static let trailingQualifiers = phrases([
        "in the name", "in its name", "in their name", "in the names", "in the title", "in its title",
        "in their title", "in the titles", "in the description", "in the details", "in the guide", "in it",
        "in them", "on tv", "on live tv", "on the guide",
    ])

    private static func quotedSubject(_ text: String) -> String? {
        for (open, close) in [("\"", "\""), ("\u{201C}", "\u{201D}"), ("\u{00AB}", "\u{00BB}")] {
            guard let start = text.range(of: open),
                  let end = text.range(of: close, range: start.upperBound..<text.endIndex) else { continue }
            let inner = text[start.upperBound..<end.lowerBound]
            if inner.contains(where: { $0.isLetter || $0.isNumber }) { return String(inner) }
        }
        return nil
    }

    private static func normalizedWords(_ text: String) -> [Word] {
        let folded = text.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var cleaned = ""
        cleaned.reserveCapacity(folded.count)
        for character in folded {
            switch character {
            case "\u{2019}", "\u{2018}", "`": cleaned.append("'")
            case ",", "?", "!", ";", ":", "\"", "\u{201C}", "\u{201D}", "\u{00AB}", "\u{00BB}", "(", ")", "[", "]":
                cleaned.append(" ")
            default: cleaned.append(character)
            }
        }
        var raw = cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
        raw = raw.compactMap { word in
            var word = word
            if word.hasSuffix("."), !word.dropLast().contains("."), word.filter(\.isLetter).count >= 4 {
                word.removeLast()
            }
            word = word.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            return word.contains(where: { $0.isLetter || $0.isNumber || $0 == "&" }) ? word : nil
        }
        var words = raw.map { word in
            let text = word.lowercased()
            return Word(
                text: text, key: text.filter { $0 != "'" && $0 != "." }, isCountryUS: word == "US" || word == "U.S."
            )
        }
        var index = 0
        while index + 1 < words.count {
            if words[index].key == "four", words[index + 1].key == "k" {
                words.replaceSubrange(index...index + 1, with: [Word(text: "4k", key: "4k", isCountryUS: false)])
            }
            index += 1
        }
        return words
    }
}

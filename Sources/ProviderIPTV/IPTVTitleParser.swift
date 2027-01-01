import Foundation

struct IPTVParsedName: Equatable, Sendable {
    var title: String
    var year: Int?
    var country: String?
    var codes: [String]
    var qualityClaims: [String]

    var label: String? {
        let rest = codes.filter { !IPTVTitleParser.isQualityCode($0) }
        return rest.isEmpty ? nil : rest.joined(separator: "-")
    }
}

struct IPTVMatchQuery: Equatable, Sendable {
    var title: String
    var nativeTitle: String?
    var year: Int?
}

enum IPTVTitleParser {
    static func parse(_ raw: String, wordPrefixIsCode: Bool = true) -> IPTVParsedName {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var text = Substring(trimmed)
        var codes: [String] = []
        if let (tokens, rest) = splitPrefix(text), isCodePrefix(tokens), wordPrefixIsCode || isKnownCode(tokens) {
            codes = tokens.map { $0.uppercased() }
            text = rest
        }
        var year: Int?
        var country: String?
        for _ in 0..<2 {
            if country == nil, let value = trailingGroup(&text, length: 2, where: { $0.isASCII && $0.isUppercase }) {
                country = String(value)
            } else if year == nil, let value = trailingGroup(&text, length: 4, where: { $0.isASCII && $0.isNumber }),
                      let number = Int(value), (1888...2100).contains(number) {
                year = number
            }
        }
        let title = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return IPTVParsedName(
            title: title.isEmpty ? trimmed : title,
            year: year, country: country, codes: codes,
            qualityClaims: codes.filter(isQualityCode)
        )
    }

    private static func isCodeCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "+")
    }

    private static func splitPrefix(_ text: Substring) -> ([Substring], Substring)? {
        var end = text.startIndex
        while end < text.endIndex, isCodeCharacter(text[end]) || text[end] == "-" {
            end = text.index(after: end)
        }
        var run = text[text.startIndex..<end]
        guard !run.isEmpty, run.count <= 30 else { return nil }
        var cursor = end
        if run.last == "-" {
            run = run.dropLast()
        } else {
            while cursor < text.endIndex, text[cursor] == " " { cursor = text.index(after: cursor) }
            guard cursor < text.endIndex, text[cursor] == "-" else { return nil }
            cursor = text.index(after: cursor)
        }
        guard cursor < text.endIndex, text[cursor].isWhitespace else { return nil }
        while cursor < text.endIndex, text[cursor].isWhitespace { cursor = text.index(after: cursor) }
        guard cursor < text.endIndex else { return nil }
        let tokens = run.split(separator: "-", omittingEmptySubsequences: false)
        guard (1...4).contains(tokens.count), tokens.allSatisfy({ (1...6).contains($0.count) }) else { return nil }
        return (tokens, text[cursor...])
    }

    private static func trailingGroup(
        _ text: inout Substring, length: Int, where isValid: (Character) -> Bool
    ) -> Substring? {
        while let last = text.last, last.isWhitespace { text = text.dropLast() }
        guard text.last == ")" else { return nil }
        let close = text.index(before: text.endIndex)
        guard let open = text.index(close, offsetBy: -(length + 1), limitedBy: text.startIndex), text[open] == "(" else {
            return nil
        }
        let inner = text[text.index(after: open)..<close]
        guard inner.allSatisfy(isValid) else { return nil }
        var before = text[..<open]
        while let last = before.last, last.isWhitespace { before = before.dropLast() }
        guard !before.isEmpty else { return nil }
        text = before
        return inner
    }

    private static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: pattern, options: options) }
        catch { preconditionFailure("Invalid regex: \(error)") }
    }

    private static let episodeExpression = regex(
        #"^.*?\bS\d{1,3}\s*E\d{1,4}\s*-\s+(\S.*)$"#, options: [.caseInsensitive]
    )

    static func episodeTitle(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = episodeExpression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return text }
        return String(text[range])
    }

    static func isQualityCode(_ code: String) -> Bool {
        let upper = code.uppercased()
        if ["UHD", "FHD", "HDR", "HDR10", "DV", "3D", "CAM", "HEVC"].contains(upper) { return true }
        guard upper.count == 2, let first = upper.first, let last = upper.last else { return false }
        return (first == "4" || first == "8") && last.isLetter
    }

    private static func isCodePrefix(_ tokens: [Substring]) -> Bool {
        guard tokens.allSatisfy({ $0.contains(where: \.isLetter) }) else { return false }
        if tokens.allSatisfy({ $0 == $0.uppercased() }) { return true }
        guard tokens.allSatisfy({ $0.count <= 3 }) else { return false }
        return tokens.count > 1 || tokens.contains { isQualityCode(String($0)) }
    }

    static func wordPrefix(_ raw: String) -> String? {
        guard let (tokens, _) = splitPrefix(Substring(raw.trimmingCharacters(in: .whitespacesAndNewlines))),
              isCodePrefix(tokens), !isKnownCode(tokens) else { return nil }
        return tokens.joined(separator: "-")
    }

    private static func isKnownCode(_ tokens: [Substring]) -> Bool {
        tokens.contains { $0.contains("+") || isQualityCode(String($0)) }
            || tokens.allSatisfy { isoCodes.contains($0.uppercased()) }
    }

    private static let isoCodes = Set(
        (Locale.LanguageCode.isoLanguageCodes.map(\.identifier) + Locale.Region.isoRegions.map(\.identifier))
            .filter { $0.count == 2 }.map { $0.uppercased() }
    )

    static func matchQuery(_ raw: String, wordPrefixIsCode: Bool = true) -> IPTVMatchQuery? {
        let name = raw.replacingOccurrences(of: "\u{00A0}", with: " ")
        let parsed = parse(name, wordPrefixIsCode: wordPrefixIsCode)
        if parsed.codes.contains(where: { ["SOC", "MV"].contains($0) }) { return nil }
        if matches(eventExpression, name) { return nil }
        var title = parsed.title
        var year = parsed.year
        title = replacing(oddPrefixExpression, in: title, with: "")
        if let bar = title.firstIndex(where: { $0 == "|" || $0 == "｜" }) { title = String(title[..<bar]) }
        if !title.contains(" "), title.filter({ $0 == "." }).count >= 2 {
            var words = title.split(separator: ".").map(String.init)
            if year == nil, let last = words.last, let number = Int(last), (1888...2100).contains(number) {
                year = number
                words.removeLast()
            }
            title = words.joined(separator: " ")
        }
        var native: String?
        if let split = title.firstIndex(where: isNonLatinLetter),
           title[..<split].contains(where: { $0.isLetter }) {
            let rest = title[split...].trimmingCharacters(in: .whitespaces)
            native = rest.isEmpty ? nil : rest
            title = String(title[..<split])
        }
        if year == nil, let found = firstYear(in: title) { year = found }
        title = replacing(groupExpression, in: title, with: " ")
        title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -:–"))
        guard title.contains(where: \.isLetter) || title.contains(where: \.isNumber) else { return nil }
        return IPTVMatchQuery(title: title, nativeTitle: native, year: year)
    }

    private static func isNonLatinLetter(_ character: Character) -> Bool {
        guard character.isLetter, let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0x1E00...0x1EFF, 0xFF21...0xFF5A: return false
        default: return true
        }
    }

    private static func firstYear(in text: String) -> Int? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = yearGroupExpression.firstMatch(in: text, range: range),
              let found = Range(match.range(at: 1), in: text), let number = Int(text[found]),
              (1888...2100).contains(number) else { return nil }
        return number
    }

    private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func replacing(_ expression: NSRegularExpression, in text: String, with template: String) -> String {
        expression.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template
        )
    }

    private static let eventExpression = regex(
        #"\b\d{1,2}[./]\d{1,2}[./]\d{2,4}\b|\b\d{4}[-.]\d{2}[-.]\d{2}\b|\s(?:vs?\.?|v)\s"#
            + #"|\b(?:WWE|AEW|UFC|NBA|NFL|NHL|MLB|F1|Formula 1|Formule 1|Grand Prix|MotoGP|WRC|Rallye|Giro"#
            + #"|Trailer|Awards?|Live in|Concert|Highlights|Qualifying|Qualifications|Gruppenphase|WM 20\d\d)\b"#,
        options: [.caseInsensitive]
    )
    private static let oddPrefixExpression = regex(#"^[A-Z]{2,3}=[A-Z]{2,3}\s+-\s+"#)
    private static let yearGroupExpression = regex(#"\((\d{4})\)"#)
    private static let groupExpression = regex(
        #"\(\s*(?:\d{4}|[A-Za-z]{2})\s*\)"#
    )
}

struct IPTVWordPrefixes {
    static let minimumTitles = 20
    private var uses: [String: (titles: Set<String>, entries: [IPTVRecord])?] = [:]

    mutating func add(_ entry: IPTVRecord) {
        guard let prefix = entry.listingName.flatMap(IPTVTitleParser.wordPrefix)?.uppercased() else { return }
        var use: (titles: Set<String>, entries: [IPTVRecord])
        switch uses[prefix] {
        case .some(nil): return
        case .some(.some(let found)): use = found
        case nil: use = ([], [])
        }
        uses[prefix] = .some(nil)
        use.titles.insert(entry.item.title.lowercased())
        use.entries.append(entry)
        if use.titles.count < Self.minimumTitles { uses[prefix] = .some(use) }
    }

    var titled: [IPTVRecord] { uses.values.flatMap { $0?.entries ?? [] } }
}

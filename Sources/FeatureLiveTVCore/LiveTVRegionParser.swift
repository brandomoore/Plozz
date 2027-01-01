import Foundation

enum LiveTVRegionParser {
    static func places(inRawName raw: String, country: String? = nil) -> [String] {
        if let country, let rule = countryRules[country] {
            return countryPlaces(inRawName: raw, rule: rule)
        }
        let name = body(of: raw)
        guard !name.isEmpty, !raw.drop(while: \.isWhitespace).hasPrefix("24/7") else { return [] }
        var tokens = tokenize(name)
        guard mayContainPlace(tokens, lexemes: northAmericanLexemes) else { return [] }
        if let leading = leadingCityWithState(in: tokens) { return leading }
        let hadBrandSuffix = stripTrailingNoise(&tokens)
        let words = tokens.filter { !separators.contains($0) }.joined(separator: " ")
        if brandsContainingAPlace.contains(where: { words.hasSuffix($0) }) { return [] }
        return trailingPlaces(in: tokens, mayBeOnlyAPlace: hadBrandSuffix)
    }

    private struct CountryRule {
        let index: [String: Entry]
        let lexemes: Set<String>
        let maxWords: Int
        let brandExclusions: [String]
        let extraNoiseWords: Set<String>
        let serviceSuffixes: Set<String>
        let allowBareKeys: Set<String>
        let directionalPlaces: Set<String>
        let directionalPrefixWords: Set<String>
        let allowMultiplePlaces: Bool
    }

    private static let commonCountryNoiseWords: Set<String> = [
        "HD", "SD", "FHD", "UHD", "4K", "8K", "RAW", "60FPS", "50FPS", "HEVC", "VIP", "LIVE", "TV",
        "◉", "+1", "+", "3840P", "1080P", "720P", "NA", "SAT", "LOW", "BIT", "LOWBIT"
    ]

    private static let countryRules: [String: CountryRule] = {
        func make(
            _ code: String,
            exclusions: [String] = [],
            extraNoise: Set<String> = [],
            serviceSuffixes: Set<String> = [],
            allowBare: [String] = [],
            directionalPlaces: Set<String> = [],
            directionalPrefixes: Set<String> = [],
            allowMultiple: Bool = false
        ) -> CountryRule {
            let idx = buildIndex(from: LiveTVPlaceNames.countryTables[code] ?? "")
            return CountryRule(
                index: idx, lexemes: lexemes(in: idx),
                maxWords: idx.values.map(\.words).max() ?? 1,
                brandExclusions: exclusions,
                extraNoiseWords: commonCountryNoiseWords.union(extraNoise),
                serviceSuffixes: serviceSuffixes,
                allowBareKeys: Set(allowBare.map(normalizedKey)),
                directionalPlaces: directionalPlaces,
                directionalPrefixWords: directionalPrefixes,
                allowMultiplePlaces: allowMultiple
            )
        }
        return [
            "FR": make("FR", exclusions: ["PARIS PREMIERE"], extraNoise: ["1ERE", "PREMIERE"], serviceSuffixes: ["1ERE", "PREMIERE", "TV"]),
            "GB": make("GB", exclusions: ["COMEDY CENTRAL", "MANCHESTER UNITED", "WESTWORLD", "SOUTH PARK", "EASTENDERS"], extraNoise: ["1"], serviceSuffixes: ["LIVE", "TV"], directionalPlaces: ["East of England", "West of England", "South of England", "Northern England", "Midlands"], directionalPrefixes: ["BBC", "ITV", "STV", "CHANNEL"]),
            "DE": make("DE", exclusions: ["FC BAYERN", "BAYERN MUNCHEN", "BAYERN MUNICH", "COMEDY CENTRAL"], extraNoise: ["FERNSEHEN"], serviceSuffixes: ["TV", "FERNSEHEN"], allowBare: ["BR Fernsehen Nord", "BR Fernsehen Sud", "BR Fernsehen HD Nord", "BR Fernsehen HD Sud", "Hessischer Rundfunk", "HR", "SR", "Allgautv", "Augsburgtv", "TVIngolstadt"], allowMultiple: true),
            "AT": make("AT", exclusions: ["RED BULL SALZBURG"], extraNoise: ["FERNSEHEN"], serviceSuffixes: ["TV", "FERNSEHEN"], allowBare: ["ORF2B", "ORF2K", "ORF2N", "ORF2O", "ORF2S", "ORF2St", "ORF2T", "ORF2V", "ORF2W", "Tiroler Heimat", "Landle"]),
            "ES": make("ES", exclusions: ["REAL MADRID", "REALMADRID", "SEVILL AFC", "SEVILLA FC", "BETIS", "ATLETICO DE MADRID", "FC BARCELONA", "BARCA"], extraNoise: ["INT", "INTERNACIONAL", "GLOBAL", "EUROPA", "1", "2", "3", "4", "7", "8"], serviceSuffixes: ["TV", "SAT", "INT", "INTERNACIONAL", "GLOBAL", "EUROPA"], allowBare: ["AndaluciaTV", "Canal Sur", "CanalSur", "CanalSur2", "Canal Sur A", "AragonTV", "TPA", "IB3", "IB 3", "TVCanaria", "CMM", "CMMTV", "CyL7", "CyL8", "TV3", "TV3 Cat", "TV3 Cast", "TeveCat", "CanalExtremadura", "TVG", "TVGA2", "TeleMadrid", "Tele Madrid", "La Otra", "LaOtra", "7RM", "TVMurciana", "ETB", "ETB1", "ETB2", "ETB3", "ETB4", "A Punt", "APunt", "Beteve", "HuelvaTV", "LebrijaTV"]),
            "NL": make("NL", exclusions: ["WILD WEST", "COMEDY CENTRAL"], extraNoise: ["TOTAAL"], serviceSuffixes: ["TV", "TOTAAL"], allowBare: ["AT5", "L1", "NH", "Oost", "UStad", "Studio040", "Den Haag Totaal"], directionalPlaces: ["Zuid-Holland", "Groningen"], directionalPrefixes: ["TV", "RTV", "OMROEP"]),
            "MX": make("MX", exclusions: ["ACAPULCO SHORE", "REAL MADRID", "LA ROSA DE GUADALUPE"], extraNoise: ["4"]),
            "BR": make("BR"),
            "AU": make("AU"),
            "PL": make("PL")
        ]
    }()

    private static func matchCountryPlaceEnding(
        at end: Int, in tokens: [String], rule: CountryRule
    ) -> (start: Int, entry: Entry, matchedKey: String)? {
        guard end > 0 else { return nil }
        if closers.contains(tokens[end - 1]) {
            let openChar = tokens[end - 1] == ")" ? "(" : "["
            guard let open = tokens[..<end].lastIndex(of: openChar), open + 1 < end - 1 else { return nil }
            let inner = Array(tokens[(open + 1)..<(end - 1)])
            let k = key(of: inner)
            if let entry = rule.index[k] {
                return (open, entry, k)
            }
            return nil
        }
        if let matched = placeEnding(at: end, in: tokens, table: rule.index, maxWords: rule.maxWords) {
            return (matched.start, matched.entry, key(of: tokens[matched.start..<end]))
        }
        return nil
    }

    private static func countryPlaces(inRawName raw: String, rule: CountryRule) -> [String] {
        let name = body(of: raw)
        guard !name.isEmpty, !raw.drop(while: \.isWhitespace).hasPrefix("24/7") else { return [] }
        var tokens = tokenize(name)
        guard mayContainPlace(tokens, lexemes: rule.lexemes) else { return [] }
        let rawWords = tokens.filter { !separators.contains($0) }.joined(separator: " ")
        if rule.brandExclusions.contains(where: { rawWords.contains($0) }) { return [] }
        var hadServiceSuffix = false
        while let last = tokens.last {
            if separators.contains(last) && !closers.contains(last) { tokens.removeLast(); continue }
            if matchCountryPlaceEnding(at: tokens.count, in: tokens, rule: rule) != nil { break }
            if closers.contains(last) {
                let openChar = last == ")" ? "(" : "["
                guard let open = tokens.lastIndex(of: openChar) else { break }
                let innerWords = tokens[(open + 1)..<(tokens.count - 1)].filter { !separators.contains($0) }
                if !innerWords.isEmpty, innerWords.allSatisfy({ rule.extraNoiseWords.contains($0) }) {
                    tokens.removeSubrange(open...)
                    continue
                }
                break
            }
            if rule.extraNoiseWords.contains(last) {
                if rule.serviceSuffixes.contains(last) { hadServiceSuffix = true }
                tokens.removeLast()
                continue
            }
            break
        }
        var end = tokens.count
        var found: [(start: Int, entry: Entry, matchedKey: String)] = []
        while end > 0 {
            guard let matched = matchCountryPlaceEnding(at: end, in: tokens, rule: rule) else { break }
            found.insert(matched, at: 0)
            end = matched.start
            guard rule.allowMultiplePlaces, end > 1, ["/", "-"].contains(tokens[end - 1]) else { break }
            end -= 1
        }
        guard let first = found.first else { return [] }
        let prefixWords = tokens[..<first.start].filter { !separators.contains($0) }
        guard !prefixWords.isEmpty || hadServiceSuffix || rule.allowBareKeys.contains(first.matchedKey) else { return [] }
        if !rule.directionalPlaces.isEmpty {
            let prefixSet = Set(prefixWords)
            if found.contains(where: { rule.directionalPlaces.contains($0.entry.canonical) && !rule.allowBareKeys.contains($0.matchedKey) }) {
                guard !prefixSet.isDisjoint(with: rule.directionalPrefixWords) else { return [] }
            }
        }
        var names: [String] = []
        for item in found where names.last != item.entry.canonical { names.append(item.entry.canonical) }
        return names
    }

    static let brandsContainingAPlace = ["TELE QUEBEC", "TV5 QUEBEC", "TV 5 QUEBEC", "MADISON SQUARE GARDEN"]

    private static let titleWords: Set<String> = ["IN", "OF", "THE", "ON", "AT", "AND", "&", "OUT", "TO", "FROM"]

    private static let separators: Set<String> = ["/", "-", ",", "(", ")", "[", "]", "|", "–", "—"]
    private static let closers: Set<String> = [")", "]"]

    static func body(of raw: String) -> String {
        var text: String
        if raw.utf8.allSatisfy({ $0 < 128 }) {
            text = raw.uppercased()
        } else {
            text = raw.decomposedStringWithCompatibilityMapping
                .replacingOccurrences(of: "Ł", with: "L").replacingOccurrences(of: "ł", with: "l")
                .folding(options: [.diacriticInsensitive], locale: nil).uppercased()
        }
        if let colon = text.firstIndex(of: ":") {
            let prefix = text[..<colon]
            if prefix.count <= 8, prefix.allSatisfy({ $0.isLetter || $0.isNumber || " &/".contains($0) }) {
                text = String(text[text.index(after: colon)...])
            }
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func tokenize(_ name: String) -> [String] {
        var tokens: [String] = []
        var word = ""
        func flush() { if !word.isEmpty { tokens.append(word); word = "" } }
        for character in name {
            switch character {
            case "'", "’", ".": continue
            case " ", "_": flush()
            case "/", "-", ",", "(", ")", "[", "]", "|", "–", "—":
                flush(); tokens.append(String(character))
            default: word.append(character)
            }
        }
        flush()
        return tokens
    }

    private static let noiseWords: Set<String> = [
        "HD", "SD", "FHD", "UHD", "4K", "8K", "RAW", "60FPS", "50FPS", "CITY", "AREA", "LIVE", "DT", "HDTV", "NET", "IP", "HS"
    ]

    private static let brandSuffixWords: Set<String> = ["NEWS", "FIRST", "PLUS", "LOCAL", "CABLE"]

    static let stateCodes: Set<String> = [
        "AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "FL", "GA", "HI", "ID", "IL", "IN", "IA", "KS", "KY", "LA", "ME", "MD", "MA", "MI",
        "MN", "MS", "MO", "MT", "NE", "NV", "NH", "NJ", "NM", "NY", "NC", "ND", "OH", "OK", "OR", "PA", "RI", "SC", "SD", "TN", "TX", "UT",
        "VT", "VA", "WA", "WV", "WI", "WY", "DC", "ON", "QC", "BC", "AB", "SK", "MB", "NS", "NB", "NL", "PE"
    ]

    private static let networkWords: Set<String> = ["ABC", "NBC", "CBS", "FOX", "CW", "PBS", "MNT", "PC", "ION"]

    private static func isCallSign(_ word: String) -> Bool {
        guard let first = word.first, "KWC".contains(first), !isPlace(word), word.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
        let stem = word.trimmingCharacters(in: .decimalDigits)
        if (3...4).contains(stem.count), stem.allSatisfy(\.isLetter), word.count - stem.count <= 1 { return true }
        return (5...7).contains(word.count) && (stem.hasSuffix("DT") || stem.hasSuffix("LD") || stem.hasSuffix("CD") || stem.hasSuffix("TV"))
    }

    private static func isNoiseToken(_ token: String) -> Bool {
        if noiseWords.contains(token) || brandSuffixWords.contains(token) { return true }
        if networkWords.contains(token) { return true }
        if token.allSatisfy(\.isNumber) { return true }
        return descriptorShape.firstMatch(in: token, range: NSRange(token.startIndex..., in: token)) != nil
    }

    private static let descriptorShape: NSRegularExpression = {
        do { return try NSRegularExpression(pattern: #"^(?:[A-Z]{1,2}\d{1,2}|\d{3,4}[PI])$"#) }
        catch { preconditionFailure("Invalid regex: \(error)") }
    }()

    private static func isDroppableInBrackets(_ word: String) -> Bool {
        if isPlace(word) { return false }
        return isCallSign(word) || word.count <= 5 && word.allSatisfy(\.isLetter) || isNoiseToken(word)
    }

    private static func stripTrailingNoise(_ tokens: inout [String]) -> Bool {
        var brandSuffix = false
        defer { dropUnknownLastOfList(&tokens) }
        while let last = tokens.last, tokens.count > 0 {
            if separators.contains(last) && !closers.contains(last) { tokens.removeLast(); continue }
            if closers.contains(last) {
                guard let open = tokens.lastIndex(where: { $0 == "(" || $0 == "[" }) else { return brandSuffix }
                let inner = Array(tokens[(open + 1)..<(tokens.count - 1)])
                let words = inner.filter { !separators.contains($0) }
                if !endsInPlace(inner), !endsInPlace(inner.last.map { stateCodes.contains($0) } == true ? Array(inner.dropLast()) : inner),
                   words.allSatisfy(isDroppableInBrackets) || words.contains(where: isCallSign) { tokens.removeSubrange(open...) } else { tokens.removeLast(); tokens.remove(at: open) }
                continue
            }
            if endsInPlace(tokens) { return brandSuffix }
            if brandSuffixWords.contains(last) { brandSuffix = true }
            if let glued = removingGluedQuality(last) { tokens[tokens.count - 1] = glued; continue }
            if isNoiseToken(last) || (isCallSign(last) && tokens.count > 1) { tokens.removeLast(); continue }
            if stateCodes.contains(last), tokens.count > 1, endsInPlace(Array(tokens.dropLast())) { tokens.removeLast(); continue }
            return brandSuffix
        }
        return brandSuffix
    }

    private static func dropUnknownLastOfList(_ tokens: inout [String]) {
        guard tokens.count >= 3, tokens[tokens.count - 2] == "/", !separators.contains(tokens[tokens.count - 1]),
              !endsInPlace(tokens), endsInPlace(Array(tokens.dropLast(2))) else { return }
        tokens.removeLast(2)
    }

    private static func removingGluedQuality(_ word: String) -> String? {
        for suffix in ["FHD", "UHD", "HD", "SD"] where word.hasSuffix(suffix) && word.count - suffix.count >= 4 {
            let stem = String(word.dropLast(suffix.count))
            if isPlace(stem) { return stem }
        }
        return nil
    }

    private struct Entry { let canonical: String; let words: Int; let type: Character }

    private static let index: [String: Entry] = buildIndex(from: LiveTVPlaceNames.table)

    private static func buildIndex(from table: String) -> [String: Entry] {
        var result: [String: Entry] = [:]
        for line in table.split(separator: "\n") {
            let parts = line.split(separator: "|").map(String.init)
            guard parts.count == 3, let type = parts[2].first else { continue }
            let key = normalizedKey(parts[0])
            if result[key] == nil { result[key] = Entry(canonical: parts[1], words: key.split(whereSeparator: { $0 == " " || $0 == "-" }).count, type: type) }
        }
        return result
    }

    private static let maximumWords: Int = index.values.map(\.words).max() ?? 1
    private static let northAmericanLexemes = lexemes(in: index)

    private static func lexemes(in index: [String: Entry]) -> Set<String> {
        Set(index.keys.flatMap { tokenize($0).filter { !separators.contains($0) } })
    }

    private static func mayContainPlace(_ tokens: [String], lexemes: Set<String>) -> Bool {
        tokens.contains { token in
            if lexemes.contains(token) { return true }
            guard token.hasSuffix("D") else { return false }
            for suffix in ["FHD", "UHD", "HD", "SD"] where token.hasSuffix(suffix) {
                if lexemes.contains(String(token.dropLast(suffix.count))) { return true }
            }
            return false
        }
    }

    static func normalizedKey(_ term: String) -> String {
        let text = term.decomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "Ł", with: "L").replacingOccurrences(of: "ł", with: "l")
            .folding(options: [.diacriticInsensitive], locale: nil).uppercased()
        return key(of: tokenize(text)[...])
    }

    private static func key<S: Sequence>(of tokens: S) -> String where S.Element == String {
        var result = ""
        var glue = false
        for token in tokens {
            if token == "-" { glue = true; continue }
            if separators.contains(token) { continue }
            if !result.isEmpty { result += glue ? "-" : " " }
            glue = false
            result += token
        }
        return result
    }

    private static func isPlace(_ word: String) -> Bool { index[word] != nil }

    private static func endsInPlace(_ tokens: [String]) -> Bool {
        var end = tokens.count
        while end > 0, separators.contains(tokens[end - 1]), !closers.contains(tokens[end - 1]) { end -= 1 }
        return placeEnding(at: end, in: tokens) != nil
    }

    private static func placeEnding(
        at end: Int, in tokens: [String], table: [String: Entry] = index, maxWords: Int = maximumWords
    ) -> (start: Int, entry: Entry)? {
        guard end > 0, !separators.contains(tokens[end - 1]) else { return nil }
        for size in stride(from: min(maxWords * 2, end), through: 1, by: -1) {
            let slice = tokens[(end - size)..<end]
            guard let first = slice.first, !separators.contains(first) else { continue }
            if slice.contains(where: { separators.contains($0) && $0 != "-" }) { continue }
            if let entry = table[key(of: slice)] { return (end - size, entry) }
        }
        return nil
    }

    private static func trailingPlaces(in tokens: [String], mayBeOnlyAPlace: Bool) -> [String] {
        var end = tokens.count
        var found: [(entry: Entry, separated: Bool)] = []
        var separated = false
        while end > 0 {
            var place = placeEnding(at: end, in: tokens)
            var wrapped = false
            if place == nil, end >= 3, closers.contains(tokens[end - 1]), let inside = placeEnding(at: end - 1, in: tokens),
               inside.start > 0, tokens[inside.start - 1] == "(" || tokens[inside.start - 1] == "[" {
                place = (inside.start - 1, inside.entry); wrapped = true
            }
            guard let place else { break }
            found.insert((place.entry, separated || wrapped), at: 0)
            end = place.start
            separated = false
            if end > 0, ["/", "-", ",", "|"].contains(tokens[end - 1]) { separated = tokens[end - 1] != ","; end -= 1 }
            if end > 0, found.count == 1, !separated, wrapped == false, tokens[end - 1] == "-" { separated = true }
        }
        guard !found.isEmpty, end > 0 || mayBeOnlyAPlace else { return [] }
        let before = tokens[..<end].filter { !separators.contains($0) }
        if before.last == "THE", before.count >= 2, titleWords.contains(before[before.count - 2]) { return [] }
        if before.last != "THE", let word = before.last, titleWords.contains(word) { return [] }
        var entries = found.map(\.entry)
        if entries.count >= 2, entries[0].canonical.split(separator: " ").count == 1,
           LiveTVTMDbLogoMatcher.carrierWords.contains(entries[0].canonical.lowercased()) { entries.removeFirst(); found.removeFirst() }
        if entries.count == 2, entries.contains(where: { $0.type == "m" }) { entries = entries.filter { $0.type == "m" } }
        if entries.count >= 2, let last = found.last, "sf".contains(last.entry.type), !last.separated, found[found.count - 2].entry.type == "p" {
            entries.removeLast()
        }
        var names: [String] = []
        for entry in entries where names.last != entry.canonical { names.append(entry.canonical) }
        return names
    }

    private static func leadingCityWithState(in tokens: [String]) -> [String]? {
        guard let comma = tokens.firstIndex(of: ","), comma > 0, comma + 1 < tokens.count, stateCodes.contains(tokens[comma + 1]),
              let place = placeEnding(at: comma, in: tokens), place.start == 0 else { return nil }
        return [place.entry.canonical]
    }
}

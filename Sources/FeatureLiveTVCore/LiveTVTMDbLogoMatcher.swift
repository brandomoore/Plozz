import Foundation
import MetadataKit

struct LiveTVNameRegex: Sendable {
    private let expression: NSRegularExpression
    init(_ pattern: String, caseInsensitive: Bool = false) {
        do {
            expression = try NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
        } catch {
            preconditionFailure("Invalid regex: \(error)")
        }
    }
    func replacing(_ text: String, with template: String = "") -> String {
        expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
    func firstRange(in text: String) -> Range<String.Index>? {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)).flatMap { Range($0.range, in: text) }
    }
    func matches(_ text: String) -> Bool { firstRange(in: text) != nil }
}

public struct LiveTVTMDbChannelQuery: Equatable, Sendable {
    public let name: String
    public let groups: [String]
    public let country: String?

    public init(name: String, groups: [String] = [], country: String? = nil) {
        self.name = name
        self.groups = groups
        self.country = country
    }

    public init(channel: LiveTVChannel) {
        self.init(name: channel.name, groups: channel.groups ?? [], country: channel.country)
    }
}

public struct LiveTVTMDbCandidate: Equatable, Sendable {
    public let networkID: Int
    public let networkName: String
    public let confidence: Double
    public let rule: LiveTVTMDbMatchRule
}

public enum LiveTVTMDbMatchRule: String, Equatable, Sendable {
    case exactName
    case alternateName
    case alias
    case collapsedName
    case family
    case groupBrand
    case affiliate
    case curated
}

public struct LiveTVTMDbLogoMatcher: Sendable {
    public static let exactConfidence = 0.9
    public static let aliasConfidence = 0.7
    public static let alternateConfidence = 0.5
    public static let unknownCountryPenalty = 0.15
    public static let acceptanceThreshold = 0.5
    public static let minimumLead = 0.05

    static let aliases: [String: [String]] = [
        normalized("CTV NEWS CHANNEL"): ["CTV News Channel"],
        normalized("CTV"): ["CTV", "CTV Television Network"],
        normalized("CBC"): ["CBC Television", "CBC"],
        normalized("GLOBAL"): ["Global TV", "Global Television Network"],
        normalized("GLLOBL"): ["Global TV", "Global Television Network"],
        normalized("GLOBAL NEWS"): ["Global News"],
        normalized("CW"): ["The CW"],
        normalized("ABC"): ["American Broadcasting Company"],
        normalized("MSNBC"): ["MS NOW"],
        normalized("FS1"): ["Fox Sports 1"],
        normalized("FS2"): ["Fox Sports 2"],
        normalized("LCN"): ["Le Canal Nouvelles"],
        normalized("TNT SPORT"): ["TNT Sports"],
        normalized("PREMIER SPORT"): ["Premier Sports"],
        normalized("BBC 1"): ["BBC One"],
        normalized("BBC 2"): ["BBC Two"],
        normalized("BBC 3"): ["BBC Three"],
        normalized("BBC 4"): ["BBC Four"],
        normalized("BBC CBBC"): ["CBBC"],
        normalized("BBC CBEEBIES"): ["CBeebies"],
        normalized("ITV 1"): ["ITV1"],
        normalized("ITV 3"): ["ITV3"],
        normalized("DAVE"): ["U&Dave"],
        normalized("YESTERDAY"): ["U&Yesterday"],
        normalized("WATCH"): ["U&W"],
        normalized("DRAMA"): ["U&Drama"],
        normalized("ALIBI"): ["U&Alibi"],
        normalized("GOLD"): ["U&Gold"],
        normalized("EDEN"): ["U&Eden"],
        normalized("BFM"): ["BFM TV"],
        normalized("BFMTV"): ["BFM TV"],
        normalized("EURO SPORT"): ["Eurosport"],
        normalized("BEIN SPORT"): ["BeIN Sports"]
    ]

    static let countryAliases: [String: [String: [String]]] = [
        "GB": [
            normalized("HISTORY"): ["Sky History"],
            normalized("HISTORY CHANNEL"): ["Sky History"]
        ]
    ]

    public static let collapsedConfidence = 0.85
    public static let familyConfidence = 0.6
    public static let groupBrandConfidence = 0.55

    private let networksByKey: [String: [TMDbNetworkEntry]]
    private let networksByCollapsedKey: [String: [TMDbNetworkEntry]]
    private let networksByID: [Int: TMDbNetworkEntry]
    private let usesCuratedTMDbIDs: Bool

    public init(networks: [TMDbNetworkEntry], usesCuratedTMDbIDs: Bool = true) {
        self.usesCuratedTMDbIDs = usesCuratedTMDbIDs
        networksByKey = Dictionary(grouping: networks) { Self.normalized($0.name) }
        networksByCollapsedKey = Dictionary(grouping: networks) { Self.collapsedKey($0.name) }
        networksByID = Dictionary(networks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func candidates(for query: LiveTVTMDbChannelQuery) -> [LiveTVTMDbCandidate] {
        let primary = Self.primaryKey(query.name)
        guard !primary.isEmpty else { return [] }
        if let service = Self.numberedService(primary, query: query) {
            return directoryCandidates(service, rule: .family)
        }
        guard !LiveTVChannelKind.isEventForLogos(name: query.name, groups: query.groups) else { return [] }
        if Self.isRegionalSportsMarket(primary, query: query) {
            let local = directoryCandidates(primary, rule: .exactName)
            return local.isEmpty ? directoryCandidates("Fox Sports Networks", rule: .family) : local
        }
        let alternate = Self.alternateKey(query.name)
        let channelCountry = Self.country(for: query)
        var found = curatedCandidates(Self.curatedEntry(for: query))
        if found.isEmpty { found = nameCandidates(primary: primary, alternate: alternate, country: channelCountry) }
        if found.isEmpty { found = familyCandidates(alternate) }
        if found.isEmpty, let rest = Self.removingCarrier(alternate) {
            found = nameCandidates(primary: rest, alternate: rest, country: channelCountry)
            if found.isEmpty { found = familyCandidates(rest) }
        }
        if found.isEmpty { found = affiliateCandidates(primary: primary) }
        if found.isEmpty { found = groupBrandCandidates(alternate: alternate, groups: query.groups) }
        if found.isEmpty { found = curatedCandidates(Self.curatedEntry(for: query, descriptors: true)) }
        return found.sorted { ($0.confidence, $1.networkID) > ($1.confidence, $0.networkID) }
    }

    private static let regionalSportsMarkets: Set<String> = [
        "arizona", "carolinas", "detroit", "florida", "kansas city", "midwest", "mid west", "north",
        "ohio", "oklahoma", "san diego", "south", "southeast", "south east", "southwest", "south west",
        "sun", "tennessee", "west", "wisconsin"
    ]

    private static func isRegionalSportsMarket(_ primary: String, query: LiveTVTMDbChannelQuery) -> Bool {
        let prefix = "fox sports "
        let name = primary.lowercased()
        return name.hasPrefix(prefix) && regionalSportsMarkets.contains(String(name.dropFirst(prefix.count)))
            && consistentCountry(query) == "US"
    }

    private static func consistentCountry(_ query: LiveTVTMDbChannelQuery) -> String? {
        var codes = Set(query.groups.compactMap(prefixCountry))
        if let code = prefixCountry(query.name) { codes.insert(code) }
        if let declared = query.country, !declared.isEmpty {
            for token in declared.split(whereSeparator: { ";,/".contains($0) }) {
                guard let code = declaredCountry(String(token)) else { return nil }
                codes.insert(code)
            }
        }
        return codes.count == 1 ? codes.first : nil
    }

    private static func numberedService(_ primary: String, query: LiveTVTMDbChannelQuery) -> String? {
        guard primary.last?.isNumber == true else { return nil }
        let words = primary.split(separator: " ")
        guard (3...6).contains(words.count) else { return nil }
        let isPPV = words[words.count - 2].uppercased() == "PPV"
        let isViXSports = words.count == 3 && words[0].lowercased() == "vix+" && words[1].lowercased() == "deportes"
        guard isPPV || isViXSports, let slot = words.last,
              slot.count <= 3, slot.allSatisfy({ $0.isASCII && $0.isNumber }),
              let number = Int(slot), number > 0, let country = consistentCountry(query),
              country == "US" || country == "CA",
              LiveTVChannelKind.showLoopTitle(name: query.name, groups: query.groups) == nil else { return nil }
        if isViXSports { return country == "US" ? "ViX" : nil }
        let brand = words.dropLast(2).joined(separator: " ")
        return isUsableBrandPrefix(brand) ? brand : nil
    }

    private func directoryCandidates(_ name: String, rule: LiveTVTMDbMatchRule) -> [LiveTVTMDbCandidate] {
        let confidence = rule == .exactName ? Self.exactConfidence : Self.familyConfidence
        return (networksByKey[Self.normalized(name)] ?? []).map {
            LiveTVTMDbCandidate(networkID: $0.id, networkName: $0.name, confidence: confidence, rule: rule)
        }.sorted { $0.networkID < $1.networkID }
    }

    public static func exactCuratedWikidataQID(for query: LiveTVTMDbChannelQuery, country: String?) -> String? {
        curatedEntry(for: query, descriptors: false)?.wikidataQID
    }

    public static func descriptorCuratedWikidataQID(for query: LiveTVTMDbChannelQuery, country: String?) -> String? {
        curatedEntry(for: query, descriptors: true)?.wikidataQID
    }

    public static func curatedWikidataQID(for query: LiveTVTMDbChannelQuery, country: String?) -> String? {
        exactCuratedWikidataQID(for: query, country: country) ?? descriptorCuratedWikidataQID(for: query, country: country)
    }

    public static func isCrossBorderNetwork(_ name: String) -> Bool {
        crossBorderNetworks.contains(normalized(name))
    }

    static func isCrossBorderNetwork(_ name: String, stationKey: String) -> Bool {
        guard name.utf8.allSatisfy({ $0 < 128 && $0 != 0x2B }) else { return isCrossBorderNetwork(name) }
        return crossBorderNetworks.contains(stationKey)
    }

    public static func curatedEntry(for query: LiveTVTMDbChannelQuery, descriptors: Bool = false) -> LiveTVCuratedBrand? {
        let primary = primaryKey(query.name)
        if descriptors, primary.lowercased().hasPrefix("vix+ "), numberedService(primary, query: query) == "ViX" {
            return LiveTVCuratedBrand(key: "vix", tmdbNetworkID: nil, wikidataQID: "Q111560476",
                                      acceptsDescriptors: true, country: "US")
        }
        if descriptors, isFuboPPVSports(primary, query: query) {
            return LiveTVCuratedBrand(key: "fuboppvsports", tmdbNetworkID: nil, wikidataQID: "Q28408034",
                                      acceptsDescriptors: true, country: country(for: query))
        }
        guard !LiveTVChannelKind.isEventForLogos(name: query.name, groups: query.groups) else { return nil }
        let alternate = alternateKey(query.name)
        let country = country(for: query)
        if isRegionalSportsMarket(primary, query: query) {
            return descriptors ? LiveTVCuratedBrand(key: "foxsportsnetworks", tmdbNetworkID: nil,
                wikidataQID: "Q46578", acceptsDescriptors: true, country: "US") : nil
        }
        func entry(_ key: String) -> LiveTVCuratedBrand? {
            if key == "spectrumnews1" || key == "foxsports" {
                guard consistentCountry(query) == "US" else { return nil }
            }
            guard let entry = LiveTVCuratedBrands.entries[key], entry.country == nil || entry.country == country else { return nil }
            return entry
        }
        if !descriptors {
            if let exact = entry(collapsedKey(alternate)) { return exact }
            guard let family = familyCuratedEntry(alternate, entry: entry) else { return nil }
            if family.acceptsDescriptors,
               alternate.contains(where: \.isNumber)
               || alternate.lowercased().split(separator: " ").contains(where: { numberWords.contains(String($0)) }) {
                return nil
            }
            return family
        }
        let words = splitGlued(alternate.split(separator: " ").map(String.init))
        for size in stride(from: words.count, through: 1, by: -1) {
            let slice = words[0..<size]
            let key = collapsedKey(slice.joined(separator: " "))
            if size == 1, Self.guardedSingleWordDescriptorKeys.contains(key) { continue }
            if let entry = entry(key), entry.acceptsDescriptors { return entry }
        }
        return nil
    }

    private static let guardedSingleWordDescriptorKeys: Set<String> = ["super", "movie", "court"]

    private static func isFuboPPVSports(_ primary: String, query: LiveTVTMDbChannelQuery) -> Bool {
        guard LiveTVChannelKind.showLoopTitle(name: query.name, groups: query.groups) == nil,
              let channelCountry = country(for: query), channelCountry == "CA" || channelCountry == "US" else { return false }
        let words = primary.lowercased().split(separator: " ")
        guard words.count >= 3, words[0] == "fubo", words[1] == "ppv", words[2] == "sports" else { return false }
        if words.count == 3 { return true }
        guard words.count == 4 else { return false }
        let tail = words[3]
        if tail.allSatisfy({ $0.isASCII && $0.isNumber }), let slot = Int(tail), (1...999).contains(slot) { return true }
        return tail == "3840p" || tail == "2160p"
    }

    private static func familyCuratedEntry(_ text: String, entry lookup: (String) -> LiveTVCuratedBrand?) -> LiveTVCuratedBrand? {
        let words = splitGlued(text.split(separator: " ").map(String.init))
        guard words.count >= 2 else { return nil }
        for size in stride(from: words.count - 1, through: 1, by: -1) {
            guard let entry = lookup(collapsedKey(words[0..<size].joined(separator: " "))) else { continue }
            return isVariantTail(Array(words[size...]), allowBareCallSigns: false) ? entry : nil
        }
        return nil
    }

    private func curatedCandidates(_ entry: LiveTVCuratedBrand?) -> [LiveTVTMDbCandidate] {
        guard usesCuratedTMDbIDs, let entry, let id = entry.tmdbNetworkID, let network = networksByID[id] else { return [] }
        return [LiveTVTMDbCandidate(networkID: id, networkName: network.name, confidence: 1.0, rule: .curated)]
    }

    private func nameCandidates(primary: String, alternate: String, country: String? = nil) -> [LiveTVTMDbCandidate] {
        let primaryNorm = Self.normalized(primary)
        let alternateNorm = Self.normalized(alternate)
        var best: [Int: LiveTVTMDbCandidate] = [:]
        func add(_ network: TMDbNetworkEntry, _ confidence: Double, _ rule: LiveTVTMDbMatchRule) {
            if let existing = best[network.id], existing.confidence >= confidence { return }
            best[network.id] = LiveTVTMDbCandidate(
                networkID: network.id, networkName: network.name, confidence: confidence, rule: rule
            )
        }
        let exact = networksByKey[primaryNorm] ?? []
        for network in exact { add(network, Self.exactConfidence, .exactName) }
        if exact.isEmpty, alternateNorm != primaryNorm {
            for network in networksByKey[alternateNorm] ?? [] { add(network, Self.alternateConfidence, .alternateName) }
        }
        for key in Set([primaryNorm, alternateNorm]) {
            let scoped = country.flatMap { Self.countryAliases[$0]?[key] } ?? []
            for name in (Self.aliases[key] ?? []) + scoped {
                for network in networksByKey[Self.normalized(name)] ?? [] {
                    add(network, Self.aliasConfidence, .alias)
                }
            }
        }
        if best.isEmpty {
            let primaryEndsWithCentral = primary.split(whereSeparator: \.isWhitespace).last?.lowercased() == "central"
            let collapsedKeys = primaryEndsWithCentral
                ? Set([Self.collapsedKey(primary)])
                : Set([Self.collapsedKey(primary), Self.collapsedKey(alternate)])
            for key in collapsedKeys {
                for network in networksByCollapsedKey[key] ?? [] { add(network, Self.collapsedConfidence, .collapsedName) }
            }
        }
        if best.isEmpty {
            for candidate in [primary, alternate] {
                if let singular = Self.singularized(candidate) {
                    for network in networksByKey[Self.normalized(singular)] ?? [] {
                        add(network, Self.alternateConfidence, .alternateName)
                    }
                }
            }
        }
        return Array(best.values)
    }

    private static func singularized(_ text: String) -> String? {
        var words = text.split(separator: " ").map(String.init)
        guard words.count >= 2, let last = words.last, last.count >= 4 else { return nil }
        let lower = last.lowercased()
        guard lower.hasSuffix("s"),
              lower != "news",
              !lower.hasSuffix("ss"), !lower.hasSuffix("us"),
              !lower.hasSuffix("is"), !lower.hasSuffix("as") else { return nil }
        words[words.count - 1] = String(last.dropLast())
        return words.joined(separator: " ")
    }

    private func familyCandidates(_ text: String) -> [LiveTVTMDbCandidate] {
        let words = Self.splitGlued(text.split(separator: " ").map(String.init))
        guard words.count >= 2 else { return [] }
        for size in stride(from: words.count - 1, through: 1, by: -1) {
            let prefix = words[0..<size].joined(separator: " ")
            let networks = brandNetworks(prefix)
            guard !networks.isEmpty else { continue }
            guard Self.isUsableBrandPrefix(prefix),
                  Self.isVariantTail(Array(words[size...]), allowBareCallSigns: false) else { return [] }
            if Self.normalized(prefix) == "foxsports" {
                return directoryCandidates(prefix, rule: .family)
            }
            return networks.map {
                LiveTVTMDbCandidate(networkID: $0.id, networkName: $0.name, confidence: Self.familyConfidence, rule: .family)
            }
        }
        return []
    }

    private func brandNetworks(_ name: String) -> [TMDbNetworkEntry] {
        var result: [Int: TMDbNetworkEntry] = [:]
        for network in networksByCollapsedKey[Self.collapsedKey(name)] ?? [] { result[network.id] = network }
        let key = Self.normalized(name)
        for aliasName in Self.aliases[key] ?? [] {
            for network in networksByKey[Self.normalized(aliasName)] ?? [] { result[network.id] = network }
        }
        if usesCuratedTMDbIDs, let id = LiveTVCuratedBrands.entries[Self.collapsedKey(name)]?.tmdbNetworkID, let network = networksByID[id] {
            result[id] = network
        }
        return result.values.sorted { $0.id < $1.id }
    }

    static let genericBrandWords: Set<String> = [
        "tv", "live", "movie", "movies", "sports", "sport", "news", "kids", "music", "comedy", "drama", "action", "family",
        "world", "free", "now", "plus", "go", "max", "one", "super", "classic", "channel", "network", "television", "city",
        "local", "national", "america", "american", "the", "new", "home", "life", "cinema", "film", "radio", "video"
    ]

    static func isUsableBrandPrefix(_ prefix: String) -> Bool {
        if normalized(prefix) == normalized("THE FIRST") { return false }
        let letters = prefix.filter(\.isLetter).count
        guard letters >= 2 else { return false }
        return prefix.split(whereSeparator: \.isWhitespace).contains { word in
            let key = normalized(String(word))
            return key.contains(where: \.isLetter) && !genericBrandWords.contains(key)
        }
    }

    private static let gluedNumber = LiveTVNameRegex(#"^[A-Za-z]{2,}(?=\d{1,3}$)"#)

    private static let glueableSuffixes = ["television", "network", "channel"]

    static func splitGlued(_ words: [String]) -> [String] {
        words.flatMap { word -> [String] in
            if let plus = word.firstIndex(of: "+"), plus > word.startIndex, word.index(after: plus) < word.endIndex {
                let after = word.index(after: plus)
                return [String(word[...plus]), String(word[after...])]
            }
            if let match = gluedNumber.firstRange(in: word) { return [String(word[match]), String(word[match.upperBound...])] }
            let lower = word.lowercased()
            if let suffix = glueableSuffixes.first(where: { lower.hasSuffix($0) && lower.count - $0.count >= 3 }) {
                let cut = word.index(word.endIndex, offsetBy: -suffix.count)
                return [String(word[..<cut]), String(word[cut...])]
            }
            return [word]
        }
    }

    private static let numberWords: Set<String> = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"
    ]

    private static let variantWords: Set<String> = ["local", "net", "world", "original", "originals", "premiere", "replay", "series"]

    private static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: pattern, options: options) }
        catch { preconditionFailure("Invalid regex: \(error)") }
    }

    private static let bareCallSign = regex(#"^[kw][a-z]{3}$"#)

    static func isVariantTail(_ tokens: [String], allowBareCallSigns: Bool) -> Bool {
        let folded = tokens.flatMap { token in
            token.split(whereSeparator: { $0.isWhitespace || $0 == "-" })
        }.map { token -> String in
            token.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                .replacingOccurrences(of: "'", with: "")
                .trimmingCharacters(in: .punctuationCharacters.union(.symbols).union(.whitespaces))
        }.filter { !$0.isEmpty }
        var index = 0
        while index < folded.count {
            var consumed = 0
            for size in stride(from: min(LiveTVGazetteer.maximumPhraseWords, folded.count - index), through: 1, by: -1) {
                let phrase = folded[index..<index + size].joined(separator: " ")
                if LiveTVGazetteer.places.contains(phrase) { consumed = size; break }
                if size == 1, isVariantWord(phrase, allowBareCallSigns: allowBareCallSigns) { consumed = 1; break }
            }
            guard consumed > 0 else { return false }
            index += consumed
        }
        return true
    }

    private static func isVariantWord(_ word: String, allowBareCallSigns: Bool) -> Bool {
        if let number = Int(word) { return (1...999).contains(number) }
        if numberWords.contains(word) || variantWords.contains(word) || genericNameWords.contains(word) { return true }
        return allowBareCallSigns && bareCallSign.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)) != nil
    }

    static let carrierWords: Set<String> = [
        "rogers", "bell", "shaw", "at&t", "att", "spectrum", "telus", "cogeco", "cox", "xfinity", "prime", "sling"
    ]

    private static let carrierCountryTags: Set<String> = ["CA", "US", "UK", "GB"]

    static func removingCarrier(_ text: String) -> String? {
        let words = text.split(separator: " ").map(String.init)
        guard words.count >= 2, carrierWords.contains(words[0].lowercased()) else { return nil }
        var rest = words.dropFirst()
        if rest.count >= 2, let tag = rest.first, carrierCountryTags.contains(tag.uppercased()) {
            rest = rest.dropFirst()
        }
        return rest.joined(separator: " ")
    }

    static let affiliateBrands: Set<String> = ["abc", "nbc", "cbs", "fox", "cw", "pbs", "telemundo", "univision", "unimas", "ion", "mynetworktv"]

    private static let parenCallSign = regex(#"\(\s*(?!(?:WEST|KIDS)\b)[KWC][A-Z]{2,3}(?:-[A-Z]{1,2})?\d?\s*\)"#)
    private static let bareCallSignBefore = regex(#"\b[KW][A-Z]{2,3}(?:-[A-Z0-9]{1,3})?\s+(?:ABC|NBC|CBS|FOX|CW|PBS|MNT|UNIVISION|UNIMAS|TELEMUNDO)\b"#)
    private static let trailingCallSign = regex(#"\b[KW][A-Z]{3}(?:-(?:DT|CD|LP|LD|TV)\d?)\b"#)

    private func affiliateCandidates(primary: String) -> [LiveTVTMDbCandidate] {
        let foldedPrimary = primary.folding(options: [.diacriticInsensitive], locale: nil)
        let words = foldedPrimary.lowercased().split(whereSeparator: { " ,/:".contains($0) }).map { $0.trimmingCharacters(in: .punctuationCharacters) }
        let brands = Set(words.filter { Self.affiliateBrands.contains($0) })
        guard brands.count == 1, let brand = brands.first else { return [] }
        let upper = foldedPrimary.uppercased()
        let range = NSRange(upper.startIndex..., in: upper)
        guard Self.parenCallSign.firstMatch(in: upper, range: range) != nil
            || Self.bareCallSignBefore.firstMatch(in: upper, range: range) != nil
            || Self.trailingCallSign.firstMatch(in: upper, range: range) != nil
        else { return [] }
        let targetBrand = brand == "unimas" ? "UNIMÁS" : brand.uppercased()
        return brandNetworks(targetBrand).map {
            LiveTVTMDbCandidate(networkID: $0.id, networkName: $0.name, confidence: Self.groupBrandConfidence, rule: .affiliate)
        }
    }

    private func groupBrandCandidates(alternate: String, groups: [String]) -> [LiveTVTMDbCandidate] {
        let words = alternate.split(separator: " ").map(String.init)
        guard words.count >= 2 else { return [] }
        for group in groups {
            let brand = Self.groupBrand(group)
            guard !brand.isEmpty else { continue }
            let brandWords = brand.split(separator: " ").map(String.init)
            guard brandWords.count < words.count else { continue }
            let lower = words.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
            let target = brandWords.map { $0.lowercased() }
            guard let start = (0...(lower.count - target.count)).first(where: { Array(lower[$0..<$0 + target.count]) == target })
            else { continue }
            let networks = brandNetworks(brand)
            guard !networks.isEmpty, Self.isUsableBrandPrefix(brand) else { continue }
            var rest = words
            rest.removeSubrange(start..<start + target.count)
            let affiliate = Self.affiliateBrands.contains(Self.normalized(brand))
            guard Self.isVariantTail(rest, allowBareCallSigns: affiliate) else { continue }
            return networks.map {
                LiveTVTMDbCandidate(networkID: $0.id, networkName: $0.name, confidence: Self.groupBrandConfidence, rule: .groupBrand)
            }
        }
        return []
    }

    private static let fpsWord = LiveTVNameRegex(#"\b60\s?FPS\b"#, caseInsensitive: true)

    static func groupBrand(_ group: String) -> String {
        let label = group.split(separator: "|", maxSplits: 1).last.map(String.init) ?? group
        var text = alternateKey(label)
        text = fpsWord.replacing(text, with: " ")
        text = text.replacingOccurrences(of: "/", with: " ")
        let words = text.split(separator: " ").map(String.init).filter {
            !["raw", "hd", "network", "networks", "channel", "channels"].contains($0.lowercased())
        }
        return words.joined(separator: " ")
    }

    private static func curatedAppliesToCountry(
        _ candidate: LiveTVTMDbCandidate, _ origins: [Int: String?], _ channelCountry: String?
    ) -> Bool {
        guard let channelCountry, !["CA", "US"].contains(channelCountry),
              let origin = (origins[candidate.networkID] ?? nil)?.uppercased(), !origin.isEmpty else { return true }
        return origin == channelCountry
    }

    public static func select(
        from candidates: [LiveTVTMDbCandidate],
        originCountries: [Int: String?],
        channelCountry: String?,
        allowForeignExact: Bool = true
    ) -> LiveTVTMDbCandidate? {
        if let curated = candidates.filter({ $0.rule == .curated && curatedAppliesToCountry($0, originCountries, channelCountry) })
            .min(by: { $0.networkID < $1.networkID }) { return curated }
        var scored: [(candidate: LiveTVTMDbCandidate, score: Double, nativeOrigin: Bool)] = []
        for candidate in candidates {
            let known = (originCountries[candidate.networkID] ?? nil)?.uppercased()
            var score = candidate.confidence
            var native = false
            if let known, !known.isEmpty {
                native = known == channelCountry
                if let channelCountry, known != channelCountry,
                   !allowsCrossBorder(candidate, known: known, channelCountry: channelCountry,
                                      candidates: candidates, originCountries: originCountries) { continue }
            } else {
                score -= unknownCountryPenalty
            }
            guard score >= acceptanceThreshold - 1e-9 else { continue }
            scored.append((candidate, score, native))
        }
        var brands: [String: [(candidate: LiveTVTMDbCandidate, score: Double, nativeOrigin: Bool)]] = [:]
        for item in scored { brands[collapsedKey(item.candidate.networkName), default: []].append(item) }
        if channelCountry == nil {
            for (key, group) in brands where Set(group.map { (originCountries[$0.candidate.networkID] ?? nil) ?? "" }).count > 1 {
                brands[key] = nil
                for item in group { brands["\(key)#\(item.candidate.networkID)"] = [item] }
            }
        }
        var representatives = brands.values.compactMap { group in
            group.min { lhs, rhs in
                if lhs.nativeOrigin != rhs.nativeOrigin { return lhs.nativeOrigin }
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.candidate.networkID < rhs.candidate.networkID
            }
        }
        representatives.sort { ($0.score, $1.candidate.networkID) > ($1.score, $0.candidate.networkID) }
        guard let top = representatives.first else {
            guard allowForeignExact else { return nil }
            return uniqueForeignExact(from: candidates, originCountries: originCountries, channelCountry: channelCountry)
        }
        if representatives.count > 1, top.score - representatives[1].score < minimumLead - 1e-9 { return nil }
        return top.candidate
    }

    private static func uniqueForeignExact(
        from candidates: [LiveTVTMDbCandidate],
        originCountries: [Int: String?],
        channelCountry: String?
    ) -> LiveTVTMDbCandidate? {
        guard let channelCountry else { return nil }
        let exact = candidates.filter { $0.rule == .exactName }
        let uniqueIDs = Set(exact.map(\.networkID))
        guard uniqueIDs.count == 1, let candidate = exact.first else { return nil }
        guard candidate.confidence >= acceptanceThreshold - 1e-9 else { return nil }
        guard let known = (originCountries[candidate.networkID] ?? nil)?.uppercased(),
              !known.isEmpty, known != channelCountry else { return nil }
        if channelCountry == "US", known == "CA" { return nil }
        let key = normalized(candidate.networkName)
        guard key.count >= 4 || key == "cnn" else { return nil }
        guard !genericBrandWords.contains(key), !genericBrandWords.contains(collapsedKey(candidate.networkName)) else { return nil }
        return candidate
    }

    static let crossBorderNetworks: Set<String> = Set([
        "A&E", "AMC", "Disney Channel", "Disney Junior", "Disney XD", "CNN", "CNBC", "MSNBC", "Fox News", "FX", "FXX",
        "HBO", "MTV", "CMT", "BET", "Lifetime", "Discovery", "Discovery Channel", "Animal Planet", "Cartoon Network",
        "Adult Swim", "Comedy Central", "Nickelodeon", "Golf Channel", "Food Network", "Syfy", "TLC", "TBS", "TNT",
        "ESPN", "ESPN2", "Paramount Network", "National Geographic", "Nat Geo Wild", "BBC America", "E!", "Oxygen",
        "Showtime", "Starz", "Cinemax", "Bravo", "USA Network", "Travel Channel", "HGTV", "History", "Investigation Discovery",
        "CBS", "NBC", "ABC", "FOX", "PBS"
    ].map { normalized($0) })

    private static func allowsCrossBorder(
        _ candidate: LiveTVTMDbCandidate, known: String, channelCountry: String,
        candidates: [LiveTVTMDbCandidate], originCountries: [Int: String?]
    ) -> Bool {
        guard channelCountry == "CA", known == "US" else { return false }
        let name = normalized(candidate.networkName)
        guard crossBorderNetworks.contains(name) else { return false }
        return !candidates.contains { other in
            normalized(other.networkName) == name && ((originCountries[other.networkID] ?? nil)?.uppercased() == "CA")
        }
    }

    public static func country(for query: LiveTVTMDbChannelQuery) -> String? {
        if LiveTVMarketAffiliate(query.name) != nil { return "US" }
        let nameCountry = prefixCountry(query.name)
        for group in query.groups {
            let trimmed = group.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.uppercased().hasPrefix("ASIA|"), let nameCountry { return nameCountry }
            if let code = prefixCountry(trimmed) { return code }
        }
        if let nameCountry { return nameCountry }
        return declaredCountry(query.country)
    }

    private static let countryPrefix = LiveTVNameRegex(#"^(?:[A-Za-z]{2})\s*(?:EN|FR)?\s*[:|]"#)

    private static let knownCountryCodes: Set<String> = Set(
        Locale.Region.isoRegions.map(\.identifier).filter { $0.count == 2 && $0.allSatisfy(\.isLetter) }
    )

    private static func prefixCountry(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let bar = trimmed.firstIndex(of: "|") {
            let prefix = trimmed[..<bar].trimmingCharacters(in: .whitespaces).uppercased()
            let suffix = String(trimmed[trimmed.index(after: bar)...])
            if let placed = LiveTVLineupPlace.groupPlacement(prefix: prefix, suffix: suffix, fullGroup: trimmed).country {
                return placed
            }
        }
        guard let match = countryPrefix.firstRange(in: trimmed) else {
            return nil
        }
        let raw = String(trimmed[match].prefix(2)).uppercased()
        if LiveTVLineupPlace.packagePrefixes.contains(raw) { return nil }
        let code = raw == "UK" ? "GB" : raw
        return knownCountryCodes.contains(code) ? code : nil
    }

    private static func declaredCountry(_ value: String?) -> String? {
        guard let first = value?.split(whereSeparator: { ";,/".contains($0) }).first else { return nil }
        let text = first.trimmingCharacters(in: .whitespaces)
        if text.count == 2, text.allSatisfy(\.isLetter) { return text.uppercased() == "UK" ? "GB" : text.uppercased() }
        switch text.lowercased() {
        case "canada": return "CA"
        case "united states", "united states of america", "usa": return "US"
        case "united kingdom", "great britain": return "GB"
        default: return nil
        }
    }

    private static let qualityWords = regex(
        #"\b(UHD|FHD|HD|SD|RAW|HEVC|H264|H265|HDR10?|60\s?FPS|50\s?FPS|3840P|2160P|1080P|720P|4K|8K|VIP|BACKUP|BK\d?|LQ)\b"#, options: [.caseInsensitive]
    )

    private static let gluedQuality = regex(
        #"(?<=[A-Za-z]{3})(HD|SD)(?=$|[\s(\[)])"#
    )

    private static let feedNotes = regex(
        #"\(\s*(?:[KWC][A-Z]{2,3}(?:-[A-Z]{1,2})?|[A-Z]|CA|US)\s*\)|\[[^\]]*\]"#
    )

    private static let affiliateNumber = regex(
        #"^(ABC|NBC|CBS|FOX|CW|PBS|UNIVISION|TELEMUNDO|ION|MYNETWORKTV|CITYTV)\s+\d{1,2}\b"#,
        options: [.caseInsensitive]
    )

    public static func isEventListing(_ name: String) -> Bool {
        LiveTVChannelKind.isEventForLogos(name: name, groups: [])
    }

    private static let sourcePrefix = LiveTVNameRegex(
        #"^\s*(?:CA|US|GB|UK|FR|DE|AT|ES|IT|NL|MX|BR|PL|AU|NZ|IE|BE|CH|SE|NO|DK|FI|PT|TR|IN|UA|AF|RK|AT&T|PRIME|TUBI|VIP|NOW|TV|24/7)\s*(?:EN|FR)?\s*(?::+|;|\|)\s*"#,
        caseInsensitive: true
    )
    private static let footballEmojiBetweenLetters = LiveTVNameRegex(#"(?<=[A-Za-z])⚽(?=[A-Za-z])"#)
    private static let trailingTimeshift = LiveTVNameRegex(#"\s*\+[1-4]\s*$"#)
    private static let hashAndSpace = CharacterSet(charactersIn: "#◉").union(.whitespacesAndNewlines)
    private static let adFreeTag = LiveTVNameRegex(#"\(\s*AD[\s-]?FREE\s*\)"#, caseInsensitive: true)
    private static let emptyParens = LiveTVNameRegex(#"\(\s*\)"#)
    private static let slashBetweenLetters = LiveTVNameRegex(#"([A-Za-z])/([A-Za-z])"#)

    static func correctingSpelling(_ text: String) -> String {
        guard text.utf8.count >= 6 else { return text }
        var changed = false
        let words = text.split(separator: " ").map { word -> String in
            let lower = word.lowercased()
            guard lower.count >= 6, lower.allSatisfy(\.isLetter), !LiveTVGazetteer.brandVocabulary.contains(lower) else { return String(word) }
            let near = LiveTVGazetteer.brandVocabulary.filter { abs($0.count - lower.count) <= 1 && isOneEditApart(Array($0), Array(lower)) }
            guard near.count == 1, let fix = near.first else { return String(word) }
            changed = true
            return fix.uppercased()
        }
        return changed ? words.joined(separator: " ") : text
    }

    private static let strayLeadingSlash = LiveTVNameRegex(#"(^|\s)/+|/+(\s|$)"#)
    private static let whitespaceRun = LiveTVNameRegex(#"\s+"#)
    private static let parenthesised = LiveTVNameRegex(#"\([^)]*\)"#)

    static func cleaned(_ raw: String) -> String {
        var text = raw.utf8.allSatisfy { $0 < 0x80 } ? raw : IPTVChannelName.foldingSuperscripts(raw).decomposedStringWithCompatibilityMapping
        if Self.hasByte(text, ":") || Self.hasByte(text, "|") || Self.hasByte(text, ";") {
            let once = sourcePrefix.replacing(text)
            text = (Self.hasByte(once, ":") || Self.hasByte(once, "|")) ? sourcePrefix.replacing(once) : once
        }
        if !text.utf8.allSatisfy({ $0 < 0x80 }) {
            text = text.replacingOccurrences(of: "\u{FE0F}", with: "")
                .replacingOccurrences(of: "\u{2069}", with: "")
                .replacingOccurrences(of: "\u{25C9}", with: "")
            if text.contains("⚽") {
                text = footballEmojiBetweenLetters.replacing(text, with: "O")
            }
        }
        return text.trimmingCharacters(in: Self.hashAndSpace)
    }

    public static func primaryKey(_ raw: String) -> String { LiveTVNameKeyMemo.shared.keys(for: raw).primary }

    fileprivate static func computePrimaryKey(_ raw: String) -> String {
        var text = cleaned(raw)
        if Self.hasByte(text, "D") {
            text = gluedQuality.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " $1"
            )
        }
        text = qualityWords.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " "
        )
        if Self.hasByte(text, "(") {
            text = adFreeTag.replacing(text, with: " ")
            text = emptyParens.replacing(text, with: " ")
        }
        if Self.hasByte(text, "/") { text = strayLeadingSlash.replacing(text, with: " ") }
        if Self.hasByte(text, "_") { text = text.replacingOccurrences(of: "_", with: " ") }
        if Self.hasByte(text, "/") { text = slashBetweenLetters.replacing(text, with: "$1 $2") }
        text = collapsingSpaces(text)
        text = correctingSpelling(text.trimmingCharacters(in: CharacterSet(charactersIn: " -_/")))
        return text
    }

    public static func alternateKey(_ raw: String) -> String { LiveTVNameKeyMemo.shared.keys(for: raw).alternate }

    private static func hasByte(_ text: String, _ character: Unicode.Scalar) -> Bool {
        text.utf8.contains(UInt8(ascii: character))
    }

    static func collapsingSpaces(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in text.unicodeScalars {
            if scalar.value <= 0x20 || (scalar.value > 0x7F && scalar.properties.isWhitespace) {
                pendingSpace = !scalars.isEmpty
            } else {
                if pendingSpace { scalars.append(" "); pendingSpace = false }
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    fileprivate static func computeAlternateKey(primary: String) -> String {
        var text = primary
        if Self.hasByte(text, "(") || Self.hasByte(text, "[") {
            text = feedNotes.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
            text = parenthesised.replacing(text, with: " ")
        }
        text = collapsingSpaces(text).trimmingCharacters(in: CharacterSet(charactersIn: " -_/"))
        if Self.hasByte(text, "+") {
            text = trailingTimeshift.replacing(text)
        }
        if text.utf8.contains(where: { $0 >= 0x30 && $0 <= 0x39 }) {
            text = affiliateNumber.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1"
            )
        }
        var words = text.split(separator: " ").map(String.init)
        while words.count > 1, let size = trailingPlaceWords(words) { words.removeLast(size) }
        if words.count >= 3, words.last?.lowercased() == "news", let size = trailingPlaceWords(Array(words.dropLast())) {
            words.removeLast(size + 1)
            while words.count > 1, let more = trailingPlaceWords(words) { words.removeLast(more) }
        }
        return words.joined(separator: " ")
    }

    static func uniqueMisspelledPlace(_ word: String) -> Bool {
        let text = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
        guard text.count >= 6, text.allSatisfy(\.isLetter), !LiveTVGazetteer.places.contains(text),
              let initial = text.first else { return false }
        var found = 0
        for place in LiveTVGazetteer.singleWordPlaces[initial] ?? [] where abs(place.count - text.count) <= 1 && place.count >= 6 {
            if isOneEditApart(Array(place), Array(text)) { found += 1; if found > 1 { return false } }
        }
        return found == 1
    }

    static func isOneEditApart(_ a: [Character], _ b: [Character]) -> Bool {
        if a == b { return false }
        if a.count == b.count { return zip(a, b).filter { $0 != $1 }.count == 1 }
        let (long, short) = a.count > b.count ? (a, b) : (b, a)
        var i = 0
        while i < short.count, long[i] == short[i] { i += 1 }
        return Array(long[(i + 1)...]) == Array(short[i...])
    }

    private static func trailingPlaceWords(_ words: [String]) -> Int? {
        for size in stride(from: min(LiveTVGazetteer.maximumPhraseWords, words.count - 1), through: 1, by: -1) {
            let phrase = words.suffix(size).map {
                $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                    .replacingOccurrences(of: "'", with: "")
                    .trimmingCharacters(in: .punctuationCharacters)
            }.joined(separator: " ")
            if LiveTVGazetteer.places.contains(phrase) { return size }
        }
        if let word = words.last, uniqueMisspelledPlace(word) { return 1 }
        return nil
    }

    private static let genericNameWords: Set<String> = ["television", "tv", "network", "networks", "channel"]

    public static func collapsedKey(_ text: String) -> String {
        var words = text.decomposedStringWithCompatibilityMapping.lowercased()
            .split(whereSeparator: { $0 == " " }).map(String.init)
        if words.count > 1, words[0] == "the" { words.removeFirst() }
        while words.count > 1, let last = words.last, genericNameWords.contains(last) { words.removeLast() }
        return normalized(words.joined(separator: " "))
    }

    public static func normalized(_ text: String) -> String {
        let folded = text.decomposedStringWithCompatibilityMapping.lowercased()
            .replacingOccurrences(of: "&", with: "and").replacingOccurrences(of: "+", with: "plus")
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter {
            $0.properties.isAlphabetic || $0.properties.numericType != nil
        }))
    }
}

final class LiveTVNameKeyMemo: @unchecked Sendable {
    struct Keys: Sendable {
        let primary: String
        let alternate: String
    }

    static let shared = LiveTVNameKeyMemo()
    static let capacity = 60_000
    private let lock = NSLock()
    private var table: [String: Keys] = [:]

    func keys(for raw: String) -> Keys {
        lock.lock()
        if let hit = table[raw] { lock.unlock(); return hit }
        lock.unlock()
        let primary = LiveTVTMDbLogoMatcher.computePrimaryKey(raw)
        let keys = Keys(primary: primary, alternate: LiveTVTMDbLogoMatcher.computeAlternateKey(primary: primary))
        lock.lock()
        if table.count >= Self.capacity { table.removeAll(keepingCapacity: true) }
        table[raw] = keys
        lock.unlock()
        return keys
    }
}

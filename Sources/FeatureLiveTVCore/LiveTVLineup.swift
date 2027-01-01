import CoreModels
import CryptoKit
import Foundation
import os

public struct LiveTVLineup: Codable, Equatable, Sendable {
    public var placeIDs: Set<String>
    public var includesEveryPlace: Bool
    public var removedGroupIDs: Set<String>
    public var includesAdult: Bool
    public var adultApproval: String?
    public var keepsFavouritesAndRecents: Bool
    public var keepsLiveEvents: Bool
    public var searchesLeftOut: Bool

    public init(
        placeIDs: Set<String>, removedGroupIDs: Set<String> = [], includesAdult: Bool = false,
        keepsFavouritesAndRecents: Bool = true, keepsLiveEvents: Bool = true, searchesLeftOut: Bool = true,
        includesEveryPlace: Bool = false
    ) {
        self.placeIDs = placeIDs
        self.includesEveryPlace = includesEveryPlace
        self.removedGroupIDs = removedGroupIDs
        self.includesAdult = includesAdult
        self.keepsFavouritesAndRecents = keepsFavouritesAndRecents
        self.keepsLiveEvents = keepsLiveEvents
        self.searchesLeftOut = searchesLeftOut
    }

    public static let standard = LiveTVLineup(placeIDs: [], includesEveryPlace: true)

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        placeIDs = try values.decode(Set<String>.self, forKey: .placeIDs)
        removedGroupIDs = try values.decode(Set<String>.self, forKey: .removedGroupIDs)
        includesAdult = try values.decode(Bool.self, forKey: .includesAdult)
        keepsFavouritesAndRecents = try values.decode(Bool.self, forKey: .keepsFavouritesAndRecents)
        keepsLiveEvents = try values.decode(Bool.self, forKey: .keepsLiveEvents)
        searchesLeftOut = try values.decode(Bool.self, forKey: .searchesLeftOut)
        adultApproval = try values.decodeIfPresent(String.self, forKey: .adultApproval)
        includesEveryPlace = try values.decodeIfPresent(Bool.self, forKey: .includesEveryPlace) ?? false
    }

    public func allowing(_ access: LiveTVAdultAccess?) -> LiveTVLineup {
        if includesAdult, access?.allows(adultApproval) == true { return self }
        var lineup = self
        lineup.includesAdult = false
        lineup.adultApproval = nil
        return lineup
    }

    func keepsPlace(_ id: String) -> Bool { includesEveryPlace || placeIDs.contains(id) }

    public func keeps(code: String) -> Bool {
        keepsPlace(code) || LiveTVLineupPlace.regionIDs(containing: code).contains(where: placeIDs.contains)
    }

    public func keepsGroup(_ id: String) -> Bool { !removedGroupIDs.contains(id) }
}

public enum LiveTVLineupPlace {
    public struct Region: Sendable {
        public let id: String
        public let title: String
        let codes: Set<String>
        let prefixes: Set<String>
    }

    public static let regions: [Region] = [
        Region(id: "region.africa", title: "Africa", codes: LiveTVChannelTagging.africaRegion, prefixes: ["AFR", "AF", "AFRICA"]),
        Region(id: "region.arabic", title: "Arabic", codes: LiveTVChannelTagging.arabicRegion, prefixes: ["ARAB", "AR", "ARABIC"]),
        Region(
            id: "region.latin-america", title: "Latin America", codes: LiveTVChannelTagging.latinAmericaRegion,
            prefixes: ["LATAM", "LAT", "LA"]),
        Region(id: "region.balkans", title: "Balkans", codes: LiveTVChannelTagging.balkansRegion, prefixes: ["EXYU", "BALK", "BALKAN"]),
        Region(id: "region.asia", title: "Asia", codes: [], prefixes: ["ASIA"]),
        Region(id: "region.europe", title: "Europe", codes: [], prefixes: ["EU", "EUR", "EUROPE"]),
        Region(id: "region.kurdistan", title: "Kurdistan", codes: [], prefixes: ["KU", "KURD"]),
        Region(id: "region.caribbean", title: "Caribbean", codes: [], prefixes: ["CARIB", "CARIBBEAN", "CRB", "CR"])
    ]

    static let countryPrefixAliases: [String: String] = [
        "UK": "GB", "ARG": "AR", "ARM": "AM", "ETH": "ET", "SRI": "LK", "NIG": "NG", "GHA": "GH", "SEN": "SN", "IRL": "IE",
        "AFG": "AF", "CHL": "CL", "CAM": "CM", "CON": "CD", "GUI": "GN", "MOZ": "MZ", "TOG": "TG", "NIC": "NI", "UGA": "UG",
        "BAN": "BD", "SOM": "SO", "BU": "BG", "CG": "ME", "SR": "RS", "IN-PREM": "IN", "PAK-PREM": "PK", "AL-VIP": "AL",
        "BH": "BA", "KN": "KE", "PR": "PE", "SU": "SR", "FL": "FI"
    ]

    static let packagePrefixes: Set<String> = ["TV", "MC", "SS", "TF", "NF", "SC", "TK"]

    private static let isoCountryCodes: Set<String> = Set(
        Locale.Region.isoRegions.map(\.identifier).filter { $0.count == 2 && $0.allSatisfy(\.isLetter) })

    static func isISOCountry(_ code: String) -> Bool { isoCountryCodes.contains(code) }

    static let reusedISOCodes: Set<String> = isoCountryCodes.filter {
        $0 != "TV" && (countryPrefixAliases[$0] != nil || packagePrefixes.contains($0) || region(forPrefix: $0) != nil)
    }

    private static let subdivisionCodes: [String: Set<String>] = [
        "US": ["AL", "AR", "AZ", "CA", "CO", "DE", "GA", "ID", "IL", "IN", "KY", "LA", "MA", "MD", "ME", "MN", "MO", "MS", "MT", "NC", "NE", "PA", "SC",
               "SD", "TN", "VA"],
        "CA": ["NL", "NU", "PE", "SK"],
        "AU": ["NT", "SA"]
    ]

    static func statedCountry(of row: some LiveTVLineupRow, tags: [IPTVChannelTag], classifier: inout LiveTVLineupClassifier) -> String? {
        guard let code = tags.lazy.compactMap(\.country).first else { return nil }
        let isReused = reusedISOCodes.contains(code)
        if case .country(let country) = classifier.placement(of: row),
           isReused || subdivisionCodes[country]?.contains(code) == true { return country }
        return isReused ? nil : code
    }

    static func region(forPrefix prefix: String) -> Region? { regions.first { $0.prefixes.contains(prefix) } }

    static func contains(_ country: String, inRegion id: String) -> Bool {
        if regions.first(where: { $0.id == id })?.codes.contains(country) == true { return true }
        let place = Locale.Region(country)
        return switch id {
        case "region.asia": place.continent?.identifier == "142"
        case "region.europe": place.continent?.identifier == "150"
        case "region.caribbean": place.containingRegion?.identifier == "029"
        case "region.kurdistan": ["IQ", "IR", "SY", "TR"].contains(country)
        default: false
        }
    }

    static let collidingCountryPrefixes: Set<String> = Set(["AG", "CH", "MA", "TN", "UK", "VI"]).union(reusedISOCodes)

    static func strippingDiasporaTimezone(_ text: String) -> String {
        text.replacingOccurrences(of: #"[+-]\s*\d{1,2}\s*H\s+[A-Za-z]{2,12}\b"#, with: " ", options: .regularExpression)
    }

    static func groupPlacement(prefix: String, suffix: String, fullGroup: String) -> (country: String?, regionID: String?, isExplicitlyCountryless: Bool) {
        let cleanedSuffix = strippingDiasporaTimezone(suffix)
        let suffixUpper = IPTVChannelName.foldingSuperscripts(cleanedSuffix)
            .folding(options: [.diacriticInsensitive], locale: nil).uppercased()
        let suffixWords = Set(suffixUpper.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))

        if prefix == "HR", suffixWords.contains("HORSE"), suffixWords.contains("RACING") {
            return (nil, nil, true)
        }
        if prefix == "FR", suffixWords.contains("AFRICA") || suffixWords.contains("AFRIQUE") {
            return (nil, "region.africa", false)
        }
        if let region = region(forPrefix: prefix) {
            if let code = countryNamed(in: cleanedSuffix) { return (code, nil, false) }
            return (nil, region.id, false)
        }
        if collidingCountryPrefixes.contains(prefix), let code = countryNamed(in: cleanedSuffix) {
            return (code, nil, false)
        }
        if let alias = countryPrefixAliases[prefix] {
            return (alias, nil, false)
        }
        if !packagePrefixes.contains(prefix), isISOCountry(prefix) { return (prefix, nil, false) }
        if !packagePrefixes.contains(prefix),
           let raw = IPTVChannelName.split(fullGroup).tags.lazy.compactMap(\.country).first {
            let key = raw.uppercased()
            let code = LiveTVChannelTagging.countryCodes[key] ?? (key.count == 2 ? key : nil)
            if let code { return (code, nil, false) }
        }
        let named = LiveTVCountryConvention.countriesNamed(in: fullGroup)
        if named.count == 1 { return (named.first, nil, false) }
        return (nil, named.isEmpty ? LiveTVCountryConvention.regionNamed(in: fullGroup) : nil, false)
    }

    static func countryNamed(in text: String) -> String? {
        var found: String?
        let words = IPTVChannelName.foldingSuperscripts(strippingDiasporaTimezone(text))
            .folding(options: [.diacriticInsensitive], locale: nil).uppercased()
            .split(whereSeparator: { !$0.isLetter }).map(String.init)
        var start = 0
        while start < words.count {
            var length = min(3, words.count - start)
            while length > 0 {
                if let code = country(named: words[start..<(start + length)].joined(separator: " ")) {
                    if let found, found != code { return nil }
                    found = code
                    break
                }
                length -= 1
            }
            start += max(length, 1)
        }
        return found
    }

    static func country(named name: String) -> String? { countryByName[name] ?? countryByLocalName[name] }

    private static let englishWordsInLocalNames: Set<String> = ["ISLAND", "SOMALI", "GRANADA", "NORFOLK", "MAURICE", "ASCENSION"]

    private static let countryByLocalName: [String: String] = {
        var found: [String: Set<String>] = [:]
        func add(_ code: String, in locale: Locale) {
            guard let name = locale.localizedString(forRegionCode: code) else { return }
            let key = name.folding(options: [.diacriticInsensitive], locale: nil).uppercased()
                .split(whereSeparator: { !$0.isLetter }).joined(separator: " ")
            guard key.utf8.contains(where: { $0 >= 0x80 }) ? key.count >= 2 : key.count >= 5,
                  key.split(separator: " ").count <= 3, !englishWordsInLocalNames.contains(key) else { return }
            found[key, default: []].insert(code)
        }
        for identifier in Locale.availableIdentifiers {
            let parts = identifier.split(separator: "_")
            if parts.count > 1, let code = parts.last.map(String.init), isISOCountry(code) { add(code, in: Locale(identifier: identifier)) }
        }
        for language in ["ar", "de", "es", "fr", "it", "nl", "pl", "pt", "ru", "tr"] {
            let locale = Locale(identifier: language)
            for code in isoCountryCodes { add(code, in: locale) }
        }
        return found.compactMapValues { $0.count == 1 ? $0.first : nil }
    }()

    static let countryByName: [String: String] = {
        var table: [String: String] = [:]
        let locale = Locale(identifier: "en_GB")
        for region in Locale.Region.isoRegions where region.identifier.count == 2 && region.identifier.allSatisfy(\.isLetter) {
            guard let name = locale.localizedString(forRegionCode: region.identifier) else { continue }
            let key = name.folding(options: [.diacriticInsensitive], locale: nil).uppercased()
                .split(whereSeparator: { !$0.isLetter }).joined(separator: " ")
            if key.split(separator: " ").count <= 3 { table[key] = region.identifier }
        }
        let aliases: [String: String] = [
            "UK": "GB", "BRITAIN": "GB", "ENGLAND": "GB", "USA": "US", "AMERICA": "US", "TURKEY": "TR", "CZECH REPUBLIC": "CZ",
            "CZECHIA": "CZ", "UAE": "AE", "EMIRATES": "AE", "IVORY COAST": "CI", "BOSNIA": "BA", "MACEDONIA": "MK",
            "CABO VERDE": "CV", "CAPE VERDE": "CV", "ETHOPIA": "ET", "SOUTH KOREA": "KR", "KOREA": "KR", "RUSSIA": "RU",
            "IRAN": "IR", "VIETNAM": "VN", "CHINA": "CN", "ALGERIE": "DZ", "SAUDI": "SA", "PALESTINE": "PS",
            "DOMINICANA": "DO", "VENEZULA": "VE", "PHILIPINES": "PH", "السعودية": "SA", "الامارات": "AE", "فلسطين": "PS"
        ]
        table.merge(aliases) { _, alias in alias }
        return table
    }()

    public static func regionIDs(containing code: String) -> [String] {
        regions.filter { $0.codes.contains(code) }.map(\.id)
    }

    public static func title(ofCode code: String) -> String {
        LiveTVChannelTagging.countryTitleByCode[code]
            ?? Locale(identifier: "en_GB").localizedString(forRegionCode: code) ?? code
    }

    public static func shortTitle(ofCode code: String) -> String {
        switch code {
        case "GB": "UK"
        case "US": "US"
        default: title(ofCode: code)
        }
    }
}

public struct LiveTVLineupInventory: Codable, Equatable, Sendable {
    public struct Group: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public var count: Int

        public init(id: String, title: String, count: Int) {
            self.id = id
            self.title = title
            self.count = count
        }
    }

    public var total: Int
    public var codeCounts: [String: Int]
    public var groups: [Group]
    public var adultCount: Int
    public var regionCounts: [String: Int]

    public init(total: Int, codeCounts: [String: Int], groups: [Group], adultCount: Int, regionCounts: [String: Int] = [:]) {
        self.total = total
        self.codeCounts = codeCounts
        self.groups = groups
        self.adultCount = adultCount
        self.regionCounts = regionCounts
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        total = try container.decode(Int.self, forKey: .total)
        codeCounts = try container.decode([String: Int].self, forKey: .codeCounts)
        groups = try container.decode([Group].self, forKey: .groups)
        adultCount = try container.decode(Int.self, forKey: .adultCount)
        regionCounts = try container.decodeIfPresent([String: Int].self, forKey: .regionCounts) ?? [:]
    }

    public static let empty = LiveTVLineupInventory(total: 0, codeCounts: [:], groups: [], adultCount: 0)

    public func count(ofRegion region: LiveTVLineupPlace.Region) -> Int {
        codeCounts.reduce(0) { $0 + (region.codes.contains($1.key) ? $1.value : 0) } + (regionCounts[region.id] ?? 0)
    }

    func merging(_ other: LiveTVLineupInventory) -> LiveTVLineupInventory {
        var merged = self
        merged.total += other.total
        merged.adultCount += other.adultCount
        merged.codeCounts.merge(other.codeCounts, uniquingKeysWith: +)
        merged.regionCounts.merge(other.regionCounts, uniquingKeysWith: +)
        for group in other.groups {
            if let index = merged.groups.firstIndex(where: { $0.id == group.id }) { merged.groups[index].count += group.count }
            else { merged.groups.append(group) }
        }
        merged.groups.sort { ($0.count, $1.title) > ($1.count, $0.title) }
        return merged
    }

    public func keptCount(by lineup: LiveTVLineup) -> Int {
        codeCounts.reduce(0) { $0 + (lineup.keeps(code: $1.key) ? $1.value : 0) }
            + regionCounts.reduce(0) { $0 + (lineup.keepsPlace($1.key) ? $1.value : 0) }
            + groups.reduce(0) { $0 + (lineup.keepsGroup($1.id) ? $1.count : 0) }
            + (lineup.includesAdult ? adultCount : 0)
    }
}

public struct LiveTVLeftOutChannel: Equatable, Sendable {
    public let id: String
    public let name: String
}

struct LiveTVLineupClassifier {
    enum Placement: Equatable {
        case country(String)
        case region(String)
        case group(String)
        case adult
    }

    private struct GroupInfo {
        var code: String?
        var regionID: String?
        var isAdult: Bool
        var isExplicitlyCountryless: Bool
        var prefix: String
    }

    private(set) var lastRule = "none"
    private var groupInfo: [String: GroupInfo] = [:]
    private var countryByList: [String: String?] = [:]

    mutating func placement(of channel: some LiveTVLineupRow) -> Placement {
        if channel.lineupIsAdult {
            lastRule = "adult"
            return .adult
        }
        let groups = channel.lineupGroups
        var groupCode: String?
        var groupRegion: String?
        var adult = false
        var countrylessGroup = false
        for group in groups {
            let info = information(group)
            adult = adult || info.isAdult
            countrylessGroup = countrylessGroup || info.isExplicitlyCountryless
            if groupCode == nil { groupCode = info.code }
            if groupRegion == nil { groupRegion = info.regionID }
        }
        lastRule = "adult"
        if adult || Self.nameIsAdult(channel.lineupName) { return .adult }
        if let code = providerCode(of: channel) { lastRule = "provider-country"; return .country(code) }
        if let groupCode { lastRule = "group-country:" + (groups.first.map { information($0).prefix } ?? ""); return .country(groupCode) }
        if let groupRegion { lastRule = "group-region:" + (groups.first.map { information($0).prefix } ?? ""); return .region(groupRegion) }
        if countrylessGroup { lastRule = "group-countryless"; return .group(groups.first ?? "") }
        if let named = namePrefixPlacement(of: channel) { lastRule = "name-prefix:" + (Self.namePrefixToken(channel.lineupName) ?? ""); return named }
        lastRule = "none"
        return .group(groups.first ?? "")
    }

    mutating func groupCountry(of channel: some LiveTVLineupRow) -> String? {
        for group in channel.lineupGroups { if let code = information(group).code { return code } }
        return nil
    }

    mutating func prefixClass(of channel: some LiveTVLineupRow, placement: Placement) -> (prefix: String, kind: String) {
        var prefix = channel.lineupGroups.first.map { information($0).prefix } ?? ""
        if prefix.isEmpty { prefix = Self.namePrefixToken(channel.lineupName) ?? "" }
        switch placement {
        case .country: return (prefix, "country")
        case .region: return (prefix, "region")
        case .group: return (prefix, "none")
        case .adult: return (prefix, "adult")
        }
    }

    private func namePrefixPlacement(of channel: some LiveTVLineupRow) -> Placement? {
        guard let token = Self.namePrefixToken(channel.lineupName) else { return nil }
        if let region = LiveTVLineupPlace.region(forPrefix: token) { return .region(region.id) }
        if let code = LiveTVLineupPlace.countryPrefixAliases[token] { return .country(code) }
        if LiveTVLineupPlace.packagePrefixes.contains(token) { return nil }
        return LiveTVLineupPlace.isISOCountry(token) ? .country(token) : nil
    }

    static func namePrefixToken(_ name: String) -> String? {
        let text = name.drop { $0 == "|" || $0 == " " }
        guard let end = text.prefix(14).firstIndex(where: { $0 == ":" || $0 == "|" }) else { return nil }
        let words = text[..<end].split(separator: " ")
        guard (1...2).contains(words.count), words.dropFirst().allSatisfy({ $0.count <= 3 }),
              let first = words.first, first.first?.isLetter == true else { return nil }
        return first.uppercased()
    }

    private mutating func providerCode(of channel: some LiveTVLineupRow) -> String? {
        if let list = channel.lineupCountry, !list.isEmpty {
            if let known = countryByList[list] {
                if let known { return known }
            } else {
                let code = LiveTVChannel.metadataValues(list).lazy.compactMap(Self.isoCode).first
                countryByList[list] = code
                if let code { return code }
            }
        }
        return nil
    }

    private mutating func information(_ group: String) -> GroupInfo {
        if let known = groupInfo[group] { return known }
        let tokens = IPTVChannelName.foldingSuperscripts(group).uppercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "+" })
        let isAdult = Self.isAdult(tokens.map(String.init))
        let prefix = Self.prefix(of: group)
        let suffix = group.firstIndex(of: "|").map { String(group[group.index(after: $0)...]) } ?? group
        let placed = LiveTVLineupPlace.groupPlacement(prefix: prefix, suffix: suffix, fullGroup: group)
        let info = GroupInfo(
            code: placed.country, regionID: placed.regionID, isAdult: isAdult,
            isExplicitlyCountryless: placed.isExplicitlyCountryless, prefix: prefix
        )
        groupInfo[group] = info
        return info
    }

    private static func prefix(of group: String) -> String {
        let text = IPTVChannelName.foldingSuperscripts(group)
        guard let bar = text.firstIndex(of: "|") else { return "" }
        let token = text[..<bar].trimmingCharacters(in: .whitespaces).uppercased()
        return token.count <= 8 && token.allSatisfy({ $0.isLetter || $0.isNumber }) ? token : ""
    }

    private static func isoCode(_ value: String) -> String? {
        let key = value.uppercased()
        return LiveTVChannelTagging.countryCodes[key] ?? LiveTVCountryConvention.country(of: key)
    }

    private static let adultWords: Set<String> = [
        "XXX", "18+", "+18", "PORN", "PORNO", "HENTAI", "EROTIC", "EROTICA", "EROTIK", "EROTIQUE", "EROTICO", "EROTICOS",
        "ADULT", "ADULTS", "ADULTE", "ADULTES", "ADULTO", "ADULTOS", "ADULTI", "ERWACHSENE", "VOLWASSENEN", "DOROSLYCH", "YETISKIN",
        "ВЗРОСЛЫЕ", "ВЗРОСЛЫХ", "للكبار"
    ]
    private static let harmlessAfterAdult: Set<String> = ["SWIM", "CONTEMPORARY", "HITS", "EDUCATION", "LEARNING"]

    private static func isAdult(_ tokens: [String]) -> Bool {
        let words = tokens.map { $0.folding(options: [.diacriticInsensitive], locale: nil).replacingOccurrences(of: "Ł", with: "L") }
        return words.indices.contains { index in
            guard adultWords.contains(words[index]) || adultWords.contains(tokens[index]) else { return false }
            guard words[index] == "ADULT" else { return true }
            if index > 0, words[index - 1] == "YOUNG" { return false }
            return index + 1 == words.count || !harmlessAfterAdult.contains(words[index + 1])
        }
    }

    private static func nameIsAdult(_ name: String) -> Bool {
        var run = 0
        for byte in name.utf8 {
            if byte == 0x58 || byte == 0x78 { run += 1; if run == 3 { return true } } else { run = 0 }
        }
        return false
    }

    static func isAdultDisplayName(_ name: String) -> Bool {
        if nameIsAdult(name) { return true }
        let tokens = IPTVChannelName.foldingSuperscripts(name).uppercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "+" })
            .map(String.init)
        return isAdult(tokens)
    }
}

protocol LiveTVLineupRow: Sendable {
    var lineupID: String { get }
    var lineupName: String { get }
    var lineupNumber: String? { get }
    var lineupGuideID: String? { get }
    var lineupGuideName: String? { get }
    var lineupIsRadio: Bool { get }
    var lineupIsAdult: Bool { get }
    var lineupCountry: String? { get }
    var lineupGroups: [String] { get }
    var lineupEventGroups: [String] { get }
}

extension LiveTVLineupRow {
    var lineupIsAdult: Bool { false }
}

extension LiveTVChannel: LiveTVLineupRow {
    var lineupID: String { id }
    var lineupName: String { name }
    var lineupNumber: String? { String(number) }
    var lineupGuideID: String? { guideID }
    var lineupGuideName: String? { guideName }
    var lineupIsRadio: Bool { false }
    var lineupIsAdult: Bool { isAdult }
    var lineupCountry: String? { country }
    var lineupGroups: [String] { groups ?? [] }
    var lineupEventGroups: [String] { categories }
}

extension LiveTVLastSeenSnapshot.Entry: LiveTVLineupRow {
    var lineupID: String { channel.id }
    var lineupName: String { channel.name }
    var lineupNumber: String? { String(channel.number) }
    var lineupGuideID: String? { channel.guideID }
    var lineupGuideName: String? { channel.guideName }
    var lineupIsRadio: Bool { false }
    var lineupIsAdult: Bool { channel.isAdult }
    var lineupCountry: String? { channel.country }
    var lineupGroups: [String] { channel.groups ?? [] }
    var lineupEventGroups: [String] { channel.categories }
}

extension ServerLiveTVChannel: LiveTVLineupRow {
    var lineupID: String { id }
    var lineupName: String { name }
    var lineupNumber: String? { number }
    var lineupGuideID: String? { guideID }
    var lineupGuideName: String? { guideName }
    var lineupIsRadio: Bool { isRadio }
    var lineupIsAdult: Bool { isAdult }
    var lineupCountry: String? { guideCountry }
    var lineupGroups: [String] { groups }
    var lineupEventGroups: [String] { groups.isEmpty ? [isRadio ? "Radio" : "Live TV"] : groups }
}

struct LiveTVLineupSummary: Equatable, Sendable {
    var read = 0
    var kept = 0
    var keptByCountry: [String: Int] = [:]
    var keptByGroupWithoutCountry: [String: Int] = [:]
    var keptAdult = 0
    var keptAlways = 0
    var placeholders = 0
    var keptByRegion: [String: Int] = [:]
    var prefixCounts: [PrefixKey: Int] = [:]

    struct PrefixKey: Hashable, Sendable {
        let prefix: String
        let kind: String
    }

    var dropped: Int { read - kept - placeholders }
    var keptWithoutCountry: Int { keptByGroupWithoutCountry.values.reduce(0, +) }

    func logFields(source: String, topGroups: Int = 30, topPrefixes: Int = 60) -> String {
        let countries = keptByCountry.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(12)
            .map { "\($0.key)=\($0.value)" }.joined(separator: "|")
        let groups = keptByGroupWithoutCountry.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(topGroups)
            .map { "\($0.key.isEmpty ? "(none)" : $0.key)=\($0.value)" }.joined(separator: "|")
        let regions = keptByRegion.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "\($0.key)=\($0.value)" }.joined(separator: "|")
        let prefixes = prefixCounts.sorted { ($1.value, $0.key.prefix, $0.key.kind) < ($0.value, $1.key.prefix, $1.key.kind) }
            .prefix(topPrefixes).map { "\($0.key.prefix.isEmpty ? "(none)" : $0.key.prefix):\($0.key.kind)=\($0.value)" }.joined(separator: "|")
        return "source=\(source) read=\(read) kept=\(kept) dropped=\(dropped)"
            + " byReason=country:\(keptByCountry.values.reduce(0, +)),region:\(keptByRegion.values.reduce(0, +)),nocountry:\(keptWithoutCountry),always:\(keptAlways),adult:\(keptAdult)"
            + " countries=\(countries) regions=\(regions) noCountryGroups=\(groups) prefixes=\(prefixes)"
    }
}

enum LiveTVLineupFilter {
    struct Result<Row: LiveTVLineupRow> {
        var kept: [Row]
        var leftOut: [LiveTVLeftOutChannel]
        var inventory: LiveTVLineupInventory
        var summary: LiveTVLineupSummary
        var audit: LiveTVLineupAudit?
    }

    private struct DigestKey: Hashable, Sendable {
        let a: UInt64
        let b: UInt64
        let c: UInt64
        let d: UInt64

        init(_ digest: SHA256.Digest) {
            var a: UInt64 = 0, b: UInt64 = 0, c: UInt64 = 0, d: UInt64 = 0
            digest.withUnsafeBytes { raw in
                a = raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self)
                b = raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
                c = raw.loadUnaligned(fromByteOffset: 16, as: UInt64.self)
                d = raw.loadUnaligned(fromByteOffset: 24, as: UInt64.self)
            }
            self.a = a; self.b = b; self.c = c; self.d = d
        }

        static func parse(serverChannelID id: String) -> DigestKey? {
            let prefix = "server-channel-"
            guard id.hasPrefix(prefix) else { return nil }
            let hex = id.utf8.dropFirst(prefix.utf8.count)
            guard hex.count == 64 else { return nil }
            var bytes = [UInt8](repeating: 0, count: 32)
            var index = hex.startIndex
            for byteIndex in 0..<32 {
                guard let high = hexValue(hex[index]) else { return nil }
                index = hex.index(after: index)
                guard let low = hexValue(hex[index]) else { return nil }
                index = hex.index(after: index)
                bytes[byteIndex] = (high << 4) | low
            }
            return bytes.withUnsafeBytes { raw in
                DigestKey(
                    a: raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self),
                    b: raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self),
                    c: raw.loadUnaligned(fromByteOffset: 16, as: UInt64.self),
                    d: raw.loadUnaligned(fromByteOffset: 24, as: UInt64.self)
                )
            }
        }

        private init(a: UInt64, b: UInt64, c: UInt64, d: UInt64) {
            self.a = a; self.b = b; self.c = c; self.d = d
        }

        private static func hexValue(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39: byte - 0x30
            case 0x61...0x66: byte - 0x61 + 10
            default: nil
            }
        }
    }

    private struct ChunkResult<Row: LiveTVLineupRow>: Sendable {
        var kept: [Row] = []
        var leftOut: [LiveTVLeftOutChannel] = []
        var codeCounts: [String: Int] = [:]
        var groupCounts: [String: Int] = [:]
        var groupOrder: [String] = []
        var regionCounts: [String: Int] = [:]
        var adultCount = 0
        var summary = LiveTVLineupSummary()
    }

    static func apply<Row: LiveTVLineupRow>(
        _ lineup: LiveTVLineup, to channels: [Row], keepIDs: Set<String> = [],
        scopedID: (Row) -> String = { $0.lineupID }, serverKeepPrefix: String? = nil, audit: LiveTVLineupAudit? = nil
    ) -> Result<Row> {
        audit?.begin(rows: channels.count)
        defer { if audit?.defersWork != true { audit?.finish() } }
        let keptRegions = LiveTVLineupPlace.regions.filter { lineup.placeIDs.contains($0.id) }
        var keptCountryCodes = lineup.placeIDs
        for region in keptRegions { keptCountryCodes.formUnion(region.codes) }
        let keepsEveryPlace = lineup.includesEveryPlace

        var keepServerDigests: Set<DigestKey> = []
        var keepOtherIDs: Set<String> = []
        var prefixHasher: SHA256?
        if lineup.keepsFavouritesAndRecents, !keepIDs.isEmpty {
            if let serverKeepPrefix {
                var hasher = SHA256()
                let prefixBytes = Array(serverKeepPrefix.utf8)
                prefixBytes.withUnsafeBytes { hasher.update(bufferPointer: $0) }
                prefixHasher = hasher
                for id in keepIDs {
                    if let digest = DigestKey.parse(serverChannelID: id) {
                        keepServerDigests.insert(digest)
                    } else {
                        keepOtherIDs.insert(id)
                    }
                }
            } else {
                keepOtherIDs = keepIDs
            }
        }
        let keepsAnyServer = prefixHasher != nil && !keepServerDigests.isEmpty
        let keepsAnyOther = !keepOtherIDs.isEmpty
        let cutTime = Date()
        let stampZone = LiveTVEventTimeZoneInference.infer(
            from: channels.lazy.map(\.lineupName).filter(LiveTVEventSlotClassifier.mentionsStamp))?.timeZone ?? .current

        let workers = (audit == nil && !keepsAnyOther && channels.count >= 4_096)
            ? min(6, ProcessInfo.processInfo.activeProcessorCount, channels.count / 2_048)
            : 1
        let merged: ChunkResult<Row>
        if workers > 1 {
            let immutableKeptCountryCodes = keptCountryCodes
            let immutableKeepServerDigests = keepServerDigests
            let immutablePrefixHasher = prefixHasher
            let chunkBox = OSAllocatedUnfairLock(initialState: [ChunkResult<Row>?](repeating: nil, count: workers))
            DispatchQueue.concurrentPerform(iterations: workers) { worker in
                let start = channels.count * worker / workers
                let end = channels.count * (worker + 1) / workers
                let chunk = applyChunk(
                    lineup: lineup, slice: channels[start..<end],
                    keepsEveryPlace: keepsEveryPlace, keptCountryCodes: immutableKeptCountryCodes,
                    keepServerDigests: immutableKeepServerDigests, keepOtherIDs: [],
                    prefixHasher: immutablePrefixHasher, keepsAnyServer: keepsAnyServer, keepsAnyOther: false,
                    cutTime: cutTime, stampZone: stampZone,
                    scopedID: { _ in "" }, allowsScopedIDFallback: false, audit: nil
                )
                chunkBox.withLock { $0[worker] = chunk }
            }
            var acc = ChunkResult<Row>()
            acc.kept.reserveCapacity(channels.count)
            acc.summary.read = channels.count
            var seenGroups = Set<String>()
            for maybeChunk in chunkBox.withLock({ $0 }) {
                guard let chunk = maybeChunk else { continue }
                acc.kept.append(contentsOf: chunk.kept)
                acc.leftOut.append(contentsOf: chunk.leftOut)
                acc.codeCounts.merge(chunk.codeCounts, uniquingKeysWith: +)
                acc.regionCounts.merge(chunk.regionCounts, uniquingKeysWith: +)
                acc.groupCounts.merge(chunk.groupCounts, uniquingKeysWith: +)
                for group in chunk.groupOrder where seenGroups.insert(group).inserted {
                    acc.groupOrder.append(group)
                }
                acc.adultCount += chunk.adultCount
                acc.summary.placeholders += chunk.summary.placeholders
                acc.summary.keptAdult += chunk.summary.keptAdult
                acc.summary.keptAlways += chunk.summary.keptAlways
                acc.summary.keptByCountry.merge(chunk.summary.keptByCountry, uniquingKeysWith: +)
                acc.summary.keptByRegion.merge(chunk.summary.keptByRegion, uniquingKeysWith: +)
                acc.summary.keptByGroupWithoutCountry.merge(chunk.summary.keptByGroupWithoutCountry, uniquingKeysWith: +)
                acc.summary.prefixCounts.merge(chunk.summary.prefixCounts, uniquingKeysWith: +)
            }
            merged = acc
        } else {
            merged = applyChunk(
                lineup: lineup, slice: channels[...],
                keepsEveryPlace: keepsEveryPlace, keptCountryCodes: keptCountryCodes,
                keepServerDigests: keepServerDigests, keepOtherIDs: keepOtherIDs,
                prefixHasher: prefixHasher, keepsAnyServer: keepsAnyServer, keepsAnyOther: keepsAnyOther,
                cutTime: cutTime, stampZone: stampZone,
                scopedID: scopedID, allowsScopedIDFallback: true, audit: audit
            )
        }
        var summary = merged.summary
        summary.read = channels.count
        summary.kept = merged.kept.count
        let groups = merged.groupOrder.map {
            LiveTVLineupInventory.Group(id: $0, title: $0.isEmpty ? "Everything Else" : $0, count: merged.groupCounts[$0] ?? 0)
        }.sorted { ($0.count, $1.title) > ($1.count, $0.title) }
        return Result(
            kept: merged.kept, leftOut: merged.leftOut,
            inventory: LiveTVLineupInventory(
                total: channels.count - summary.placeholders, codeCounts: merged.codeCounts,
                groups: groups, adultCount: merged.adultCount, regionCounts: merged.regionCounts
            ),
            summary: summary, audit: audit
        )
    }

    private static func applyChunk<Row: LiveTVLineupRow>(
        lineup: LiveTVLineup, slice: ArraySlice<Row>,
        keepsEveryPlace: Bool, keptCountryCodes: Set<String>,
        keepServerDigests: Set<DigestKey>, keepOtherIDs: Set<String>,
        prefixHasher: SHA256?, keepsAnyServer: Bool, keepsAnyOther: Bool,
        cutTime: Date, stampZone: TimeZone,
        scopedID: (Row) -> String, allowsScopedIDFallback: Bool, audit: LiveTVLineupAudit?
    ) -> ChunkResult<Row> {
        var classifier = LiveTVLineupClassifier()
        var out = ChunkResult<Row>()
        out.kept.reserveCapacity(slice.count)
        var groupIsEvent: [String: Bool] = [:]
        let isEventGroup: (String) -> Bool = { group in
            if let known = groupIsEvent[group] { return known }
            let value = LiveTVEventSlotClassifier.isEventGroup(group)
            groupIsEvent[group] = value
            return value
        }
        @inline(__always) func keepsCountry(_ code: String) -> Bool {
            keepsEveryPlace || keptCountryCodes.contains(code)
        }
        for channel in slice {
            let eventGroups = channel.lineupEventGroups
            let name = channel.lineupName
            if LiveTVChannelKind.isSectionMarker(name: name, groups: channel.lineupGroups)
                || LiveTVDiscontinuedChannel.isDiscontinuedChannelName(name) {
                out.summary.placeholders += 1
                continue
            }
            var classifiedEventSlot: LiveTVEventSlot?
            if LiveTVEventSlotClassifier.isCandidate(name: name, groups: eventGroups, groupIsEvent: isEventGroup) {
                if let slot = LiveTVEventSlotClassifier.classify(name: name, groups: eventGroups, timeZone: stampZone) {
                    if LiveTVPlaceholder.isPlaceholder(slot, inEventGroup: eventGroups.contains(where: isEventGroup), now: cutTime) {
                        out.summary.placeholders += 1
                        continue
                    }
                    classifiedEventSlot = slot
                }
            }
            let placement = classifier.placement(of: channel)
            let prefixClass = classifier.prefixClass(of: channel, placement: placement)
            out.summary.prefixCounts[LiveTVLineupSummary.PrefixKey(prefix: prefixClass.prefix, kind: prefixClass.kind), default: 0] += 1
            let inLineup: Bool
            switch placement {
            case .country(let code):
                out.codeCounts[code, default: 0] += 1
                inLineup = keepsCountry(code) || classifier.groupCountry(of: channel).map(keepsCountry) == true
                if inLineup { out.summary.keptByCountry[code, default: 0] += 1 }
            case .region(let id):
                out.regionCounts[id, default: 0] += 1
                inLineup = keepsEveryPlace || lineup.placeIDs.contains(id)
                if inLineup { out.summary.keptByRegion[id, default: 0] += 1 }
            case .group(let id):
                if out.groupCounts[id] == nil { out.groupOrder.append(id) }
                out.groupCounts[id, default: 0] += 1
                inLineup = lineup.keepsGroup(id)
                if inLineup { out.summary.keptByGroupWithoutCountry[id, default: 0] += 1 }
            case .adult:
                out.adultCount += 1
                inLineup = lineup.includesAdult
                if inLineup { out.summary.keptAdult += 1 }
            }
            if inLineup {
                out.kept.append(channel)
                audit?.record(channel, scopedID: scopedID(channel), placement: placement, rule: classifier.lastRule, kept: true, reason: Self.reason(of: placement))
                continue
            }
            if placement != .adult {
                if lineup.keepsLiveEvents, classifiedEventSlot != nil {
                    out.kept.append(channel); out.summary.keptAlways += 1
                    audit?.record(channel, scopedID: scopedID(channel), placement: placement, rule: classifier.lastRule, kept: true, reason: "always-keep:live-event")
                    continue
                }
                var isKeptByID = false
                if keepsAnyServer, var hasher = prefixHasher {
                    var rawID = channel.lineupID
                    rawID.withUTF8 { bytes in hasher.update(bufferPointer: UnsafeRawBufferPointer(bytes)) }
                    isKeptByID = keepServerDigests.contains(DigestKey(hasher.finalize()))
                }
                if !isKeptByID, keepsAnyOther, allowsScopedIDFallback {
                    isKeptByID = keepOtherIDs.contains(scopedID(channel))
                }
                if isKeptByID {
                    out.kept.append(channel); out.summary.keptAlways += 1
                    audit?.record(channel, scopedID: scopedID(channel), placement: placement, rule: classifier.lastRule, kept: true, reason: "always-keep:favourite-or-recent")
                    continue
                }
            }
            audit?.record(channel, scopedID: scopedID(channel), placement: placement, rule: classifier.lastRule, kept: false, reason: Self.reason(of: placement) + "-off")
            if lineup.searchesLeftOut, placement != .adult { out.leftOut.append(LiveTVLeftOutChannel(id: channel.lineupID, name: name)) }
        }
        return out
    }

    private static func reason(of placement: LiveTVLineupClassifier.Placement) -> String {
        switch placement {
        case .country: "country"
        case .region: "region"
        case .group: "group"
        case .adult: "adult"
        }
    }

    static func withoutAdult<Row: LiveTVLineupRow>(_ channels: [Row]) -> [Row] {
        var classifier = LiveTVLineupClassifier()
        return channels.filter { classifier.placement(of: $0) != .adult }
    }

    static func narrow<Row: LiveTVLineupRow>(_ lineup: LiveTVLineup, _ channels: [Row], keepIDs: Set<String>) -> [Row] {
        apply(lineup, to: channels, keepIDs: keepIDs).kept
    }
}

extension LiveTVLineupFilter.Result: Sendable where Row: Sendable {}

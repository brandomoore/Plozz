import Foundation

public struct LiveTVPlaceholderLogo: Hashable, Sendable {
    public let sourceID: String
    public let url: URL
}

public enum LiveTVLogoPlaceholders {
    public static let minimumBrandKeys = 3

    public static func brandKey(_ name: String) -> String {
        LiveTVTMDbLogoMatcher.normalized(LiveTVTMDbLogoMatcher.alternateKey(droppingTrailingCountryCode(name)))
    }

    private static let countryCodes: Set<String> = [
        "DK", "NO", "SE", "FI", "IS", "UK", "US", "CA", "DE", "FR", "ES", "IT", "NL", "BE", "PL", "PT", "AT", "CH", "IE", "AU", "NZ"
    ]

    private static func droppingTrailingCountryCode(_ name: String) -> String {
        let words = name.split(separator: " ")
        guard words.count >= 3, let last = words.last, countryCodes.contains(String(last)) else { return name }
        return words.dropLast().joined(separator: " ")
    }

    public static func placeholders(in channels: [LiveTVChannel]) -> Set<LiveTVPlaceholderLogo> {
        placeholders(in: channels.lazy.flatMap { channel -> [(sourceID: String, url: URL, name: String)] in
            guard channel.source != .plozz, !channel.isSectionMarker else { return [] }
            return channel.guideLogoURL.map { [(channel.playlistSourceID ?? channel.source.rawValue, $0, channel.name)] } ?? []
        })
    }

    private static let affiliateNoiseWords: Set<String> = [
        "hd", "uhd", "fhd", "sd", "4k", "8k", "raw", "us", "city", "a3", "virtual", "local", "east", "west"
    ]

    private static let nonNewsSubBrandWords = BrandSignature.subBrandWords.subtracting(["news"])

    private static let excludedStandaloneCallSigns: Set<String> = {
        var words = Set(LiveTVGuideStationData.unbracketedNotCallSigns.map { $0.lowercased() })
        words.formUnion([
            "kick", "kill", "kind", "king", "keep", "knee", "knew", "knot", "know",
            "wait", "wake", "walk", "wall", "want", "warm", "wash", "wave", "ways",
            "wear", "well", "went", "were", "what", "when", "whom", "wide", "wife",
            "wifi", "wiki", "will", "wind", "wing", "wins", "wire", "wise", "wish",
            "with", "wolf", "wont", "wood", "word", "wore", "worn", "wrap", "writ", "walt"
        ])
        return words
    }()

    private static func splitFusedNetworkTokens(_ words: [String]) -> [String] {
        var result: [String] = []
        result.reserveCapacity(words.count)
        for word in words {
            if let lastLetter = word.lastIndex(where: { !$0.isNumber }) {
                let next = word.index(after: lastLetter)
                if next < word.endIndex {
                    let prefix = String(word[..<next])
                    let digits = String(word[next...])
                    if digits.count <= 2, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                       let number = Int(digits), (1...99).contains(number),
                       LiveTVCallSignData.networks[prefix] != nil {
                        result.append(prefix)
                        result.append(digits)
                        continue
                    }
                }
            }
            result.append(word)
        }
        return result
    }

    private static func standaloneBroadcastCallSign(in words: [String]) -> String? {
        var found: Set<String> = []
        for word in words where word.utf8.count == 4 {
            let bytes = Array(word.utf8)
            guard bytes[0] == 0x6B || bytes[0] == 0x77,
                  bytes.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A }),
                  !excludedStandaloneCallSigns.contains(word) else { continue }
            found.insert(word)
        }
        return found.count == 1 ? found.first : nil
    }

    private static func broadcastCallSign(in name: String, words: [String]) -> String? {
        if let sign = LiveTVCallSignData.callSign(inDisplayName: name)?.base, sign.count == 4 { return sign }
        if let sign = LiveTVGuideStationIndex.callSign(in: name)?.base, sign.count == 4 { return sign }
        return standaloneBroadcastCallSign(in: words)
    }

    private static func normalizedAffiliateWords(_ name: String) -> [String] {
        let primary = BrandSignature.droppingGroupPrefix(LiveTVTMDbLogoMatcher.primaryKey(name))
        let split = splitFusedNetworkTokens(LiveTVGuideStationIndex.words(of: primary))
        return split.filter { !affiliateNoiseWords.contains($0) }
    }

    private static func uniqueNetwork(inWords words: [String]) -> String? {
        let networks = LiveTVCallSignData.networks(inWords: words)
        return networks.count == 1 ? networks.first : nil
    }

    private static func hasAffiliateEvidence(name: String, words: [String], network: String) -> Bool {
        if broadcastCallSign(in: name, words: words) != nil { return true }
        for (index, word) in words.enumerated() where LiveTVCallSignData.networks[word] == network {
            guard index + 1 < words.count else { continue }
            let next = words[index + 1]
            if next.count <= 2, next.allSatisfy({ $0.isASCII && $0.isNumber }),
               let number = Int(next), (1...99).contains(number) {
                return true
            }
        }
        return false
    }

    private static func placeholderBrand(_ name: String, words: [String]) -> String {
        if let affiliate = LiveTVMarketAffiliate(name) { return affiliate.network }
        if let network = uniqueNetwork(inWords: words),
           !words.contains(where: nonNewsSubBrandWords.contains),
           hasAffiliateEvidence(name: name, words: words, network: network) {
            return network
        }
        return brandKey(name)
    }

    private struct LogoBrandRecord {
        let signature: BrandSignature
        let callSign: String?
        let network: String?
        let hasNonNewsSubBrand: Bool
    }

    static func placeholders<Entries: Sequence>(
        in entries: Entries
    ) -> Set<LiveTVPlaceholderLogo> where Entries.Element == (sourceID: String, url: URL, name: String) {
        var brandsByLogo: [LiveTVPlaceholderLogo: [String: LogoBrandRecord]] = [:]
        var callSignNetworks: [LiveTVPlaceholderLogo: [String: Set<String>]] = [:]
        var countsByLogo: [LiveTVPlaceholderLogo: Int] = [:]
        for entry in entries where !entry.name.hasPrefix("#") {
            let words = normalizedAffiliateWords(entry.name)
            let brand = placeholderBrand(entry.name, words: words)
            guard !brand.isEmpty else { continue }
            let logo = LiveTVPlaceholderLogo(sourceID: entry.sourceID, url: entry.url)
            let hasNonNews = words.contains(where: nonNewsSubBrandWords.contains)
            let callSign = broadcastCallSign(in: entry.name, words: words)
            let network = hasNonNews ? nil : uniqueNetwork(inWords: words)
            if let callSign, let network {
                callSignNetworks[logo, default: [:]][callSign, default: []].insert(network)
            }
            if brandsByLogo[logo]?[brand] == nil {
                brandsByLogo[logo, default: [:]][brand] = LogoBrandRecord(
                    signature: BrandSignature(entry.name),
                    callSign: callSign,
                    network: network,
                    hasNonNewsSubBrand: hasNonNews
                )
                countsByLogo[logo, default: 0] += 1
            }
        }
        var placeholders = Set<LiveTVPlaceholderLogo>()
        for (logo, brandRecords) in brandsByLogo where (countsByLogo[logo] ?? 0) >= minimumBrandKeys {
            let signMap = callSignNetworks[logo]
            var families: [[BrandSignature]] = []
            for (_, record) in brandRecords {
                if record.network == nil, !record.hasNonNewsSubBrand,
                   let sign = record.callSign, let nets = signMap?[sign], nets.count == 1,
                   let targetNetwork = nets.first, brandRecords[targetNetwork] != nil {
                    continue
                }
                let signature = record.signature
                var merged = [signature]
                var rest: [[BrandSignature]] = []
                for family in families {
                    if family.contains(where: { $0.isRelated(to: signature) }) { merged += family } else { rest.append(family) }
                }
                rest.append(merged)
                families = rest
                if families.count >= 32 { break }
            }
            if families.count >= minimumBrandKeys {
                placeholders.insert(logo)
            }
        }
        return placeholders
    }

    struct BrandSignature: Equatable {
        let lead: String
        let words: [String]
        let initials: String?
        let owner: String?
        let categories: Set<String>

        init(_ name: String) {
            var cleaned = Array(
                LiveTVGuideStationIndex.words(of: LiveTVTMDbLogoMatcher.primaryKey(Self.droppingGroupPrefix(name)))
                    .drop { $0 == "the" }
            )
            if cleaned.count >= 2, cleaned[0] == "canal", cleaned[1] != "plus",
               !LiveTVGuideStationData.genericCategoryWords.contains(cleaned[1]) {
                cleaned.removeFirst()
            }
            words = cleaned
            lead = cleaned.first { !LiveTVGuideStationData.genericCategoryWords.contains($0) } ?? cleaned.first ?? ""
            initials = cleaned.count >= 2 ? String(cleaned.compactMap(\.first)) : nil
            categories = Set(cleaned).intersection(Self.subBrandWords)
            if let byIndex = cleaned.firstIndex(of: "by"), byIndex >= 1, byIndex + 1 < cleaned.count,
               let candidate = cleaned[(byIndex + 1)...].drop(while: { $0 == "the" }).first,
               candidate.count >= 2,
               !LiveTVGuideStationData.genericCategoryWords.contains(candidate) {
                owner = candidate
            } else {
                owner = nil
            }
        }

        static func droppingGroupPrefix(_ name: String) -> String {
            guard let separator = name.firstIndex(where: { $0 == ":" || $0 == "|" }),
                  name.distance(from: name.startIndex, to: separator) <= maximumGroupPrefix else { return name }
            let rest = name[name.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? name : rest
        }

        static let maximumGroupPrefix = 10

        static let subBrandWords = LiveTVGuideStationData.genericCategoryWords.subtracting(["tv", "live"])

        private static func isBrandPrefixInitials(short: String, longWords: [String]) -> Bool {
            guard longWords.count >= 2 else { return false }
            let prefix = longWords[0]
            guard prefix.count >= 2, short.count > prefix.count, short.hasPrefix(prefix) else { return false }
            let suffix = short.dropFirst(prefix.count)
            let tail = longWords.dropFirst()
            if String(tail.compactMap(\.first)) == suffix { return true }
            let trimmed = tail.filter { $0 != "channel" && $0 != "tv" }
            return !trimmed.isEmpty && String(trimmed.compactMap(\.first)) == suffix
        }

        func isRelated(to other: BrandSignature) -> Bool {
            guard !lead.isEmpty, !other.lead.isEmpty else { return false }
            if let owner, owner == other.lead || owner == other.owner { return true }
            if let otherOwner = other.owner, otherOwner == lead { return true }
            if Self.isBrandPrefixInitials(short: lead, longWords: other.words)
                || Self.isBrandPrefixInitials(short: other.lead, longWords: words) { return true }
            guard categories == other.categories else { return false }
            if lead == other.lead || lead == other.initials || other.lead == initials { return true }
            let (short, long) = lead.count <= other.lead.count ? (lead, other.lead) : (other.lead, lead)
            return short.count >= Self.minimumStem && long.hasPrefix(short)
        }

        static let minimumStem = 4
    }
}

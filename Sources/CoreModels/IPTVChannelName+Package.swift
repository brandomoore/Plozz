import Foundation

extension IPTVChannelName {
    private static let packageTierWords: Set<String> = ["VIP", "GOLD", "SAT"]
    private static let broadcastLanguageCodes: Set<String> = [
        "EN", "FR", "ES", "DE", "IT", "PT", "NL", "AR", "RU", "PL", "TR", "SV", "DA", "NO", "FI"
    ]

    public static func packagePrefix(in name: String, groups: [String]) -> (label: String, rest: String)? {
        guard !groups.isEmpty, let colon = name.firstIndex(of: ":") else { return nil }
        guard name.utf8.distance(from: name.startIndex, to: colon) <= 16 else { return nil }
        let rawPrefix = name[name.startIndex..<colon].trimmingCharacters(in: .whitespaces)
        guard (2...12).contains(rawPrefix.count), let first = rawPrefix.unicodeScalars.first, first.isASCII, first.properties.isAlphabetic,
              !rawPrefix.contains("|") else { return nil }
        let rest = name[name.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        let folded = rawPrefix.uppercased()

        if let sep = folded.firstIndex(where: { $0 == "-" || $0 == " " }) {
            let cc = String(folded[..<sep])
            let tier = String(folded[folded.index(after: sep)...]).trimmingCharacters(in: .whitespaces)
            guard cc.utf8.count == 2, (pairKey(cc).map(regionCodes.contains) == true || cc == "UK"),
                  packageTierWords.contains(tier) else { return nil }
            for group in groups {
                let rawLabel = foldingSuperscripts(group).split(separator: "|", maxSplits: 1).last.map(String.init) ?? group
                if rawLabel.split(whereSeparator: \.isWhitespace).contains(where: { $0.uppercased() == tier }) {
                    return (tier, "\(cc): \(rest)")
                }
            }
            return nil
        }

        guard !rawPrefix.contains(where: \.isWhitespace) else { return nil }
        let isLanguageCode = rawPrefix.utf8.count == 2 && pairKey(rawPrefix).map(languageCodes.contains) == true
        let isRegionCode = rawPrefix.utf8.count == 2 && (pairKey(rawPrefix).map(regionCodes.contains) == true || folded == "UK")
        if isLanguageCode && broadcastLanguageCodes.contains(folded) { return nil }

        for group in groups {
            let groupSplit = split(group)
            let groupWords = groupSplit.name.split(whereSeparator: \.isWhitespace)
            let rawGroupWords = (foldingSuperscripts(group).split(separator: "|", maxSplits: 1).last.map(String.init) ?? group)
                .split(whereSeparator: \.isWhitespace)
            let groupCountry = groupSplit.tags.lazy.compactMap(\.country).first
            let matchesFirst = groupWords.first?.uppercased() == folded
            let matchesCollapsedTwo = groupWords.count >= 2 && (groupWords[0] + groupWords[1]).uppercased() == folded
            let matchesTierWord = packageTierWords.contains(folded) && rawGroupWords.contains { $0.uppercased() == folded }
            let matchesTwoLetterAbbrev: Bool = {
                guard folded.utf8.count == 2, let groupCountry, groupCountry != folded else { return false }
                return groupWords.contains { w in
                    let u = w.uppercased()
                    return u == folded || (u.count >= 4 && u.hasPrefix(folded))
                }
            }()
            guard matchesFirst || matchesCollapsedTwo || matchesTierWord || matchesTwoLetterAbbrev else { continue }
            if isRegionCode {
                guard let groupCountry, groupCountry != folded else { continue }
            }
            return (folded, rest)
        }
        return nil
    }

    public static func split(_ name: String, groups: [String]) -> (name: String, tags: [IPTVChannelTag]) {
        split(name, package: packagePrefix(in: name, groups: groups))
    }

    public struct BatchSplitter: Sendable {
        private var packageMiss: (prefix: String, groups: [String])?

        public init() {}

        public mutating func split(_ name: String, groups: [String]) -> (name: String, tags: [IPTVChannelTag]) {
            guard let colon = name.firstIndex(of: ":"), name.utf8.distance(from: name.startIndex, to: colon) <= 16 else {
                return IPTVChannelName.split(name, groups: groups)
            }
            let prefix = String(name[..<colon])
            if let packageMiss, packageMiss.prefix == prefix, packageMiss.groups == groups {
                return IPTVChannelName.split(name)
            }
            let package = IPTVChannelName.packagePrefix(in: name, groups: groups)
            if package == nil,
               name[name.index(after: colon)...].unicodeScalars.contains(where: { !CharacterSet.whitespaces.contains($0) }) {
                packageMiss = (prefix, groups)
            }
            return IPTVChannelName.split(name, package: package)
        }
    }

    private static func split(_ name: String, package: (label: String, rest: String)?) -> (name: String, tags: [IPTVChannelTag]) {
        guard let package else { return split(name) }
        var result = split(package.rest)
        let leading = result.tags.prefix { $0.country != nil || $0.language != nil }.count
        result.tags.insert(.package(package.label), at: leading)
        return result
    }
}

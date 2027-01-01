import Foundation

public enum LiveTVChannelKind: String, Equatable, Sendable {
    case sectionMarker
    case event
    case radio
    case showLoop
    case fast
    case linear

    static let fastPrefixes: Set<String> = ["AT&T", "PRIME", "RK", "TUBI"]

    private static let shelfName = LiveTVNameRegex(
        #"\b(ORIGINALS?|PREMIERE|SERIES?|ESTRENOS|REPLAY|A LA CARTE|CANALPLAY|OCS GO|BEIN OD|BARN|FILMS?|MOVIES)\s+\d{1,2}\b|\b(CINEMANIA|LUXPLAY)\b|\b(DISNEY\+?\s+(?:FILMS?|ENFANTS?)|HBO\s+FILMS?)\b"#,
        caseInsensitive: true
    )
    private static let fastGroupLabels: [String] = [
        "PREMIUM PLAY", "RELAX", "RAKUTEN TV", "FAZENDA", "NETFLIX 4K", "PRIME VIDEO", "HULU 4K", "HBO 4K"
    ]
    private static let oneplayPrefix = LiveTVNameRegex(#"^ONEPLAY\s*[-:]?\s*"#, caseInsensitive: true)

    public static func classify(
        name: String, groups: [String], stations: LiveTVGuideStationIndex? = nil, country: @autoclosure () -> String? = nil
    ) -> LiveTVChannelKind {
        if isSectionMarker(name: name, groups: groups) { return .sectionMarker }
        if isLoopGroup(groups), showLoopTitle(name: name, groups: groups, includingActors: true) != nil { return .showLoop }
        if isLuxplayShowLoop(name: name, groups: groups) { return .showLoop }
        if isEvent(name: name, groups: groups) { return .event }
        if isRadio(name: name, groups: groups) { return .radio }
        if showLoopTitle(name: name, groups: groups, includingActors: true) != nil { return .showLoop }
        if let package = IPTVChannelName.packagePrefix(in: name, groups: groups) {
            if shelfName.matches(package.rest) { return .fast }
            if let stations, stations.resolution(
                facts: LiveTVGuideStationIndex.RowFacts(name: name, groups: groups), country: country()) != nil { return .linear }
        }
        if let prefix = namePrefix(name), fastPrefixes.contains(prefix) { return .fast }
        if shelfName.matches(name) {
            return .fast
        }
        if isFastGroup(groups) {
            if let stations, stations.resolution(
                facts: LiveTVGuideStationIndex.RowFacts(name: name, groups: groups), country: country()) != nil { return .linear }
            return .fast
        }
        return .linear
    }

    public static func isSectionMarker(name: String, groups: [String]) -> Bool {
        guard IPTVChannelName.opensLikeSectionMarker(name) else { return false }
        if groups.isEmpty { return IPTVChannelName.isSectionMarker(name: name, groupTitle: nil) }
        return groups.contains { IPTVChannelName.isSectionMarker(name: name, groupTitle: $0) }
    }

    private static let frequency = LiveTVNameRegex(#"\b\d{2,4}(?:[.,]\d)?\s*(?:FM|AM)\b|\b(?:FM|AM)\s*\d{2,4}[.,]\d\b|\bFM\b"#, caseInsensitive: true)

    static let radioBrandFollowers: Set<String> = ["CANADA", "TELE", "TELEVISION", "TV"]
    private static let tvSignalWords: Set<String> = ["tv", "television", "fernsehen"]

    public static func isRadio(name: String) -> Bool {
        isRadio(name: name, groups: [])
    }

    public static func isRadio(name: String, groups: [String]) -> Bool {
        let cleaned = IPTVChannelName.split(name).name
        let words = LiveTVGuideStationIndex.words(of: cleaned)
        if words.contains(where: tvSignalWords.contains) { return false }
        if frequency.matches(cleaned) { return true }
        for (index, word) in words.enumerated() where word == "radio" || word == "radyo" {
            let next = index + 1 < words.count ? words[index + 1].uppercased() : nil
            if let next, radioBrandFollowers.contains(next) { continue }
            return true
        }
        return groups.contains { group in
            let label = group.split(separator: "|", maxSplits: 1).last.map(String.init) ?? group
            let gWords = LiveTVGuideStationIndex.words(of: IPTVChannelName.foldingSuperscripts(label))
            for (index, word) in gWords.enumerated() where word == "radio" || word == "radyo" {
                let next = index + 1 < gWords.count ? gWords[index + 1].uppercased() : nil
                if let next, radioBrandFollowers.contains(next) { continue }
                return true
            }
            return false
        }
    }

    private static let replayName = LiveTVNameRegex(#"\b(SERIES INFO|RED BUTTON|REPLAYS?|HIGHLIGHTS|OFF AIR|OVERFLOW\s*\d*)\b"#, caseInsensitive: true)
    private static let replayGroup = LiveTVNameRegex(#"\b(REPLAYS?|IPLAYER|ON\s*DEMAND|VOD)\b"#, caseInsensitive: true)

    public static func isReplaySlot(name: String, groups: [String], hasGuideID: Bool) -> Bool {
        replayName.matches(name) || (!hasGuideID && groups.contains { replayGroup.matches(IPTVChannelName.foldingSuperscripts($0)) })
    }

    public static func isEvent(name: String, groups: [String]) -> Bool {
        LiveTVEventSlotClassifier.isEventSlot(name: name, groups: groups)
    }

    public static func isEventForLogos(name: String, groups: [String]) -> Bool {
        isEvent(name: name, groups: groups) && !LiveTVEventSlotClassifier.isNumberedLiveEventSlot(name: name)
    }

    static func tokens(of text: String) -> [String] {
        text.decomposedStringWithCompatibilityMapping.uppercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "+" && $0 != "/" })
            .map(String.init)
    }

    static let showGroupLabels = ["CINEMA TV SHOWS", "NETFLIX ON AIR", "DIZILER", "NETFLIX SERIES"]

    private static func isFastGroup(_ groups: [String]) -> Bool {
        groups.contains { group in
            let label = group.split(separator: "|", maxSplits: 1).last.map(String.init) ?? group
            let folded = IPTVChannelName.foldingSuperscripts(label).uppercased().trimmingCharacters(in: .whitespaces)
            return fastGroupLabels.contains { folded.hasPrefix($0) }
        }
    }

    private static func isLuxplayShowLoop(name: String, groups: [String]) -> Bool {
        let inLuxplay = groups.contains { group in
            let label = group.split(separator: "|", maxSplits: 1).last.map(String.init) ?? group
            return IPTVChannelName.foldingSuperscripts(label).uppercased().contains("LUXPLAY")
        }
        guard inLuxplay else { return false }
        return !IPTVChannelName.foldingSuperscripts(name).uppercased().contains("LUXPLAY")
    }

    public static func showLoopTitle(name: String, groups: [String], includingActors: Bool = false) -> String? {
        guard !isSectionMarker(name: name, groups: groups) else { return nil }
        return loopTitle(name: name, groups: groups, includingActors: includingActors, inGroup: isLoopGroup(groups))
    }

    static func catalogLoopTitle(name: String, groups: [String], loopGroups: inout [String: Bool]) -> String? {
        let inGroup = groups.contains { group in
            if let known = loopGroups[group] { return known }
            let value = isLoopGroup([group])
            loopGroups[group] = value
            return value
        }
        guard inGroup
                || name.utf8.contains(where: { $0 == UInt8(ascii: "/") || $0 >= 128 })
                || contains24H(name),
              !isSectionMarker(name: name, groups: groups) else { return nil }
        return loopTitle(name: name, groups: groups, includingActors: true, inGroup: inGroup)
    }

    static func hasExplicitLoopName(_ name: String) -> Bool {
        let prefix = namePrefix(name)
        if prefix == "24/7" || prefix == "24H" { return true }
        let split = IPTVChannelName.split(name).name
        if startsWithLoopMarker(split) || startsWith24HColonMarker(split) { return true }
        return trailing24HTitle(from: LiveTVTMDbLogoMatcher.primaryKey(split)) != nil
    }

    private static func startsWith24HColonMarker(_ text: String) -> Bool {
        guard text.count > 4, text.uppercased().hasPrefix("24H:") else { return false }
        return !text.dropFirst(4).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static let linear24HStemWords: Set<String> = [
        "news", "info", "infos", "sport", "sports", "tv", "canal", "channel", "radio",
        "music", "musique", "cinema", "film", "films", "weather", "meteo", "haber", "noticias", "tele", "tve"
    ]

    private static func contains24H(_ text: String) -> Bool {
        let bytes = text.utf8
        guard bytes.count >= 3 else { return false }
        var i = bytes.startIndex
        let limit = bytes.index(bytes.endIndex, offsetBy: -2)
        while i < limit {
            if bytes[i] == UInt8(ascii: "2") {
                let i1 = bytes.index(after: i)
                let i2 = bytes.index(after: i1)
                if bytes[i1] == UInt8(ascii: "4"), (bytes[i2] | 0x20) == UInt8(ascii: "h") {
                    return true
                }
            }
            i = bytes.index(after: i)
        }
        return false
    }

    private static func trailing24HTitle(from primary: String) -> String? {
        let upper = primary.uppercased()
        guard upper.hasSuffix(" 24H") else { return nil }
        let stem = String(primary.dropLast(4)).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ":-")))
        guard !stem.isEmpty else { return nil }
        let words = stem.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty, !words.allSatisfy(linear24HStemWords.contains) else { return nil }
        if let last = words.last, ["news", "info", "infos", "haber", "noticias"].contains(last) { return nil }
        return stem
    }

    private static func loopTitle(name: String, groups: [String], includingActors: Bool, inGroup: Bool) -> String? {
        let splitName = IPTVChannelName.split(name).name
        let prefix = namePrefix(name)
        let hasPrefix = prefix == "24/7" || prefix == "24H" || startsWithLoopMarker(splitName) || startsWith24HColonMarker(splitName)
        let primary = LiveTVTMDbLogoMatcher.primaryKey(splitName)
        let trailing24H = trailing24HTitle(from: primary)
        guard hasPrefix || inGroup || trailing24H != nil else { return nil }
        if !includingActors, groups.contains(where: { $0.uppercased().contains("MOVIES/ACTORS") }) { return nil }
        var title = oneplayPrefix.replacing(primary)
        while title.uppercased().hasPrefix("24/7"), let rest = Optional(String(title.dropFirst(4)).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ":-")))),
              !rest.isEmpty {
            title = rest
        }
        while title.uppercased().hasPrefix("24H:") || title.uppercased().hasPrefix("24H "),
              let rest = Optional(String(title.dropFirst(4)).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ":-")))),
              !rest.isEmpty {
            title = rest
        }
        if let stripped = trailing24HTitle(from: title) { title = stripped }
        return title.isEmpty ? nil : title
    }

    private static func isLoopGroup(_ groups: [String]) -> Bool {
        groups.contains { group in
            let label = group.split(separator: "|", maxSplits: 1).last.map(String.init) ?? group
            let folded = label.decomposedStringWithCompatibilityMapping.uppercased().trimmingCharacters(in: .whitespaces)
            return folded.split(whereSeparator: \.isWhitespace).contains("24/7") || showGroupLabels.contains { folded.hasPrefix($0) }
        }
    }

    private static func startsWithLoopMarker(_ text: String) -> Bool {
        guard text.hasPrefix("24/7"), text.count > 4 else { return false }
        let after = text.index(text.startIndex, offsetBy: 4)
        let sep = text[after]
        guard sep == " " || sep == ":" || sep == "-" else { return false }
        return !text[text.index(after: after)...].trimmingCharacters(in: .whitespaces).isEmpty
    }

    static func namePrefix(_ name: String) -> String? {
        guard let end = name.firstIndex(where: { $0 == ":" || $0 == "|" }) else { return nil }
        let prefix = name[name.startIndex..<end].trimmingCharacters(in: .whitespaces).uppercased()
        return prefix.isEmpty || prefix.count > 12 ? nil : prefix
    }
}

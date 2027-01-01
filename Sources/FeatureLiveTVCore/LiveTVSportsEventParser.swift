import Foundation

public enum LiveTVSportsLeague: String, CaseIterable, Sendable, Codable {
    case mls, nba, wnba, nfl, nhl, mlb, uefaChampionsLeague, uefaEuropaLeague
    case cfl, ncaab, ncaaf, wta

    public var glyphSymbolName: String {
        switch self {
        case .mls, .uefaChampionsLeague, .uefaEuropaLeague: "soccerball"
        case .nba, .wnba, .ncaab: "basketball"
        case .nfl, .cfl, .ncaaf: "football"
        case .nhl: "hockey.puck"
        case .mlb: "baseball"
        case .wta: "tennis.racket"
        }
    }

    public var wikidataItem: String {
        switch self {
        case .mls: "Q18543"
        case .nba: "Q155223"
        case .wnba: "Q2593221"
        case .nfl: "Q1215884"
        case .nhl: "Q1215892"
        case .mlb: "Q1163715"
        case .uefaChampionsLeague: "Q18756"
        case .uefaEuropaLeague: "Q18760"
        case .cfl: "Q1032175"
        case .ncaab: "Q996954"
        case .ncaaf: "Q271805"
        case .wta: "Q948442"
        }
    }

    static func league(forTag tag: String) -> LiveTVSportsLeague? {
        switch tag.trimmingCharacters(in: .whitespaces).uppercased() {
        case "MLS": .mls
        case "NBA": .nba
        case "WNBA": .wnba
        case "NFL": .nfl
        case "NHL": .nhl
        case "MLB": .mlb
        case "UEFA", "UCL", "UEFA CHAMPIONS LEAGUE", "CHAMPIONS LEAGUE": .uefaChampionsLeague
        case "UEL", "UEFA EUROPA LEAGUE", "EUROPA LEAGUE": .uefaEuropaLeague
        case "CFL": .cfl
        case "NCAAB", "NCAAM", "NCAAW": .ncaab
        case "NCAAF": .ncaaf
        case "WTA": .wta
        default: nil
        }
    }

    static func league(inGroups groups: [String]) -> LiveTVSportsLeague? {
        for group in groups {
            for token in LiveTVChannelKind.tokens(of: group) {
                if let league = league(forTag: token) { return league }
            }
        }
        return nil
    }
}

public struct LiveTVSportsEvent: Equatable, Sendable {
    public let league: LiveTVSportsLeague
    public let teams: [String]
    public let teamsAreAwayThenHome: Bool

    public init(league: LiveTVSportsLeague, teams: [String], teamsAreAwayThenHome: Bool = false) {
        self.league = league
        self.teams = teams
        self.teamsAreAwayThenHome = teamsAreAwayThenHome
    }
}

public enum LiveTVSportsEventParser {
    public static func parse(_ name: String, groups: [String] = []) -> LiveTVSportsEvent? {
        let brackets = bracketGroups(in: name)
        let header = slotHeader(in: name)
        guard let league = brackets.lazy.compactMap({ LiveTVSportsLeague.league(forTag: $0.text) }).first
            ?? header?.league
            ?? LiveTVSportsLeague.league(inGroups: groups) else {
            return nil
        }
        let teams = teams(in: name, slotTitleStart: header?.titleStart)
        return LiveTVSportsEvent(league: league, teams: teams.names, teamsAreAwayThenHome: teams.separator == " @ ")
    }

    private static func slotHeader(in name: String) -> (league: LiveTVSportsLeague, titleStart: String.Index)? {
        guard let colon = name.firstIndex(of: ":") else { return nil }
        let header = name[..<colon]
        guard let bar = header.firstIndex(of: "|") else { return nil }
        let country = header[..<bar].trimmingCharacters(in: .whitespaces)
        guard country.count == 2, country.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        let slot = header[header.index(after: bar)...].split(whereSeparator: \.isWhitespace)
        guard slot.count == 2,
              let league = LiveTVSportsLeague.league(forTag: String(slot[0])),
              let first = slot[1].first, first.isASCII && first.isNumber else { return nil }
        return (league, name.index(after: colon))
    }

    private static func teams(in name: String, slotTitleStart: String.Index?) -> (names: [String], separator: String?) {
        var title: String
        if let slotTitleStart {
            let afterColon = name[slotTitleStart...]
            title = String(afterColon.split(separator: "|", maxSplits: 1).first ?? afterColon)
        } else {
            guard let bar = name.lastIndex(of: "|") else { return ([], nil) }
            title = String(name[name.index(after: bar)...])
        }
        for group in bracketGroups(in: title).reversed() {
            title.removeSubrange(group.range)
        }
        title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for separator in [" vs. ", " vs ", " v ", " @ "] {
            let parts = title.components(separatedBy: separator)
            guard parts.count == 2 else { continue }
            let teams = parts.map { $0.trimmingCharacters(in: .whitespaces) }
            return teams.contains(where: \.isEmpty) ? ([], nil) : (teams, separator)
        }
        return ([], nil)
    }

    private static func bracketGroups(in text: String) -> [(text: String, range: Range<String.Index>)] {
        var groups: [(String, Range<String.Index>)] = []
        var index = text.startIndex
        while let open = text[index...].firstIndex(of: "("), let close = text[open...].firstIndex(of: ")") {
            let end = text.index(after: close)
            groups.append((String(text[text.index(after: open)..<close]), open..<end))
            index = end
        }
        return groups
    }
}

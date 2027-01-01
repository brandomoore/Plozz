import Foundation

public enum LiveTVSportGlyph: String, CaseIterable, Sendable {
    case basketball, hockey, soccer, americanFootball, baseball, tennis, golf, wrestling, volleyball, rugby, cricket
    case combat, motorsport, cycling, darts, skiing

    public var symbolName: String {
        switch self {
        case .basketball: "basketball"
        case .hockey: "hockey.puck"
        case .soccer: "soccerball"
        case .americanFootball: "football"
        case .baseball: "baseball"
        case .tennis: "tennis.racket"
        case .golf: "figure.golf"
        case .wrestling: "figure.wrestling"
        case .volleyball: "volleyball"
        case .rugby: "rugbyball"
        case .cricket: "cricket.ball"
        case .combat: "figure.boxing"
        case .motorsport: "flag.checkered"
        case .cycling: "figure.outdoor.cycle"
        case .darts: "target"
        case .skiing: "figure.skiing.downhill"
        }
    }

    static let keywords: [(glyph: LiveTVSportGlyph, words: [String])] = [
        (.basketball, ["BASKETBALL", "NBA", "WNBA", "NCAAB", "NCAAM", "NCAAW", "HOOPS"]),
        (.hockey, ["HOCKEY", "NHL", "WHL", "OHL", "QMJHL", "AHL"]),
        (.soccer, ["SOCCER", "MLS", "UEFA", "FIFA", "FUTBOL", "UCL", "MATCHWEEK"]),
        (.americanFootball, ["FOOTBALL", "NFL", "NCAAF", "CFL", "NFHS"]),
        (.baseball, ["BASEBALL", "MLB", "MILB", "SOFTBALL"]),
        (.tennis, ["TENNIS", "ATP", "WTA"]),
        (.golf, ["GOLF", "PGA", "LPGA"]),
        (.wrestling, ["WRESTLING", "WWE", "AEW"]),
        (.volleyball, ["VOLLEYBALL"]),
        (.rugby, ["RUGBY"]),
        (.cricket, ["CRICKET"]),
        (.combat, ["BOXING", "MMA", "UFC", "MATCHROOM", "KICKBOXING"]),
        (.motorsport, ["F1", "RACING", "NASCAR", "INDYCAR", "MOTOGP", "MOTORSPORT", "MOTORSPORTS"]),
        (.cycling, ["CYCLING"]),
        (.darts, ["DARTS"]),
        (.skiing, ["SKIING", "SKI", "SNOWBOARD"])
    ]

    public static func glyph(name: String, groups: [String]) -> LiveTVSportGlyph? {
        for text in [name] + groups {
            let tokens = LiveTVChannelKind.tokens(of: text)
            for entry in keywords {
                for word in entry.words where tokens.contains(where: { $0 == word || $0 == "FLO" + word }) { return entry.glyph }
            }
        }
        return nil
    }
}

public struct LiveTVSportsBroadcaster: Equatable, Sendable {
    public let displayName: String

    static let table: [(tokens: [String], name: String)] = [
        (["FLO", "FLOSPORTS", "FLSP"], "FloSports"),
        (["ESPN+", "ESPN"], "ESPN+"),
        (["TSN+", "TSN"], "TSN"),
        (["SPORTSNET+", "SPORTSNET"], "Sportsnet"),
        (["DAZN"], "DAZN"),
        (["PEACOCK"], "Peacock"),
        (["PARAMOUNT+"], "Paramount+"),
        (["APPLE"], "Apple TV"),
        (["VICTORY+"], "Victory+"),
        (["BTN+", "BTN"], "Big Ten Network"),
        (["CBC"], "CBC"),
        (["FIFA+"], "FIFA+"),
        (["STAN"], "Stan"),
        (["ROGERS"], "Sportsnet"),
        (["MAX"], "HBO Max"),
        (["BALLY"], "Bally Sports")
    ]

    public static func broadcaster(name: String, groups: [String]) -> LiveTVSportsBroadcaster? {
        for text in groups + [name] {
            let tokens = LiveTVChannelKind.tokens(of: text)
            for entry in table where entry.tokens.contains(where: tokens.contains) { return LiveTVSportsBroadcaster(displayName: entry.name) }
        }
        return nil
    }
}

public enum LiveTVSportsComposition: Equatable, Sendable {
    case twoCrests(league: LiveTVSportsLeague)
    case oneCrest(league: LiveTVSportsLeague)
    case leagueBadge(LiveTVSportsLeague)
    case broadcaster(name: String, glyph: LiveTVSportGlyph?)
    case glyph(LiveTVSportGlyph)
    case text

    public static func compose(
        name: String, groups: [String], crestCount: Int = 0, broadcasterLogoAvailable: Bool = false
    ) -> LiveTVSportsComposition {
        let glyph = LiveTVSportGlyph.glyph(name: name, groups: groups)
        if let event = LiveTVSportsEventParser.parse(name, groups: groups) {
            if crestCount >= 2 { return .twoCrests(league: event.league) }
            if crestCount == 1 { return .oneCrest(league: event.league) }
            return .leagueBadge(event.league)
        }
        if broadcasterLogoAvailable, let broadcaster = LiveTVSportsBroadcaster.broadcaster(name: name, groups: groups) {
            return .broadcaster(name: broadcaster.displayName, glyph: glyph)
        }
        if let glyph { return .glyph(glyph) }
        return .text
    }
}

public struct LiveTVSportsMatchup: Equatable, Sendable {
    public let league: LiveTVSportsLeague
    public let leftTeam: String
    public let rightTeam: String
    public let hasAwayHome: Bool

    public static func matchup(name: String, groups: [String]) -> LiveTVSportsMatchup? {
        guard let event = LiveTVSportsEventParser.parse(name, groups: groups), event.teams.count == 2 else { return nil }
        return LiveTVSportsMatchup(
            league: event.league, leftTeam: event.teams[0], rightTeam: event.teams[1], hasAwayHome: event.teamsAreAwayThenHome
        )
    }
}

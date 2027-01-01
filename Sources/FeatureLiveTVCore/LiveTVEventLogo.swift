import Foundation

enum LiveTVEventLogo: String {
    case milb, wnba

    var qid: String {
        switch self {
        case .milb: "Q84129"
        case .wnba: LiveTVSportsLeague.wnba.wikidataItem
        }
    }

    var file: String {
        switch self {
        case .milb: "Minor League Baseball Logo.svg"
        case .wnba: "WNBA logo.png"
        }
    }

    static func numberedTag(name: String, groups: [String]) -> Self? {
        guard let bar = name.prefix(65).firstIndex(of: "|") else { return nil }
        let header = name[..<bar].trimmingCharacters(in: .whitespaces)
        guard header.last == ")", let open = header.lastIndex(of: "(") else { return nil }
        let prefix = header[..<open].trimmingCharacters(in: .whitespaces).uppercased()
        guard ["", "US", "(US)", "CA", "(CA)"].contains(prefix) else { return nil }
        let words = header[header.index(after: open)...].dropLast().split(whereSeparator: \.isWhitespace)
        guard words.count == 2, words[1].count <= 4, words[1].allSatisfy(\.isNumber),
              let number = Int(words[1]), number > 0, let tag = Self(rawValue: words[0].lowercased()),
              LiveTVChannelKind.isEvent(name: name, groups: groups) else { return nil }
        if let explicit = LiveTVSportsEventParser.parse(name, groups: groups), explicit.league.rawValue != tag.rawValue { return nil }
        return tag
    }
}

import Foundation

public enum EditionParser {
    private static let editionRules: [(needles: [String], label: String)] = [
        (["ultimate edition", "ultimate cut"], "Ultimate Edition"),
        (["extended directors cut"], "Extended Director's Cut"),
        (["directors cut"], "Director's Cut"),
        (["final cut"], "Final Cut"),
        (["richard donner cut", "donner cut"], "Donner Cut"),
        (["assembly cut"], "Assembly Cut"),
        (["theatrical cut", "theatrical"], "Theatrical"),
        (["extended edition", "extended cut", "extended"], "Extended"),
        (["unrated"], "Unrated"),
        (["uncensored"], "Uncensored"),
        (["censored"], "Censored"),
        (["uncut"], "Uncut"),
        (["remastered", "remaster"], "Remastered"),
        (["special edition"], "Special Edition"),
        (["collectors edition"], "Collector's Edition"),
        (["anniversary edition", "anniversary"], "Anniversary Edition"),
        (["imax enhanced", "imax"], "IMAX"),
        (["open matte"], "Open Matte"),
        (["redux"], "Redux")
    ]

    private static let sourceRules: [(needles: [String], label: String)] = [
        (["uhd bluray", "uhd blu ray", "uhd bd"], "UHD BluRay"),
        (["bluray remux", "blu ray remux", "bd remux", "remux"], "Remux"),
        (["bluray", "blu ray", "bdrip", "brrip", "bdmv", "bd25", "bd50"], "BluRay"),
        (["web dl", "webdl"], "WEB-DL"),
        (["webrip", "web rip"], "WEBRip"),
        ([" web "], "WEB"),
        (["hdtv"], "HDTV"),
        (["dvdrip", " dvd "], "DVD"),
        (["hdrip"], "HDRip"),
        ([" cam ", "camrip"], "CAM")
    ]

    public static func edition(from name: String?) -> String? {
        guard let haystack = normalize(name) else { return nil }
        for rule in editionRules where rule.needles.contains(where: { haystack.contains($0) }) {
            return rule.label
        }
        return nil
    }

    public static func sourceQuality(from name: String?) -> String? {
        guard let haystack = normalize(name) else { return nil }
        for rule in sourceRules where rule.needles.contains(where: { haystack.contains($0) }) {
            return rule.label
        }
        return nil
    }

    private static func normalize(_ name: String?) -> String? {
        guard let name else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var scalars = String.UnicodeScalarView()
        for scalar in trimmed.lowercased().unicodeScalars {
            switch scalar {
            case "'", "\u{2019}":
                continue
            case ".", "_", "-", "/", "(", ")", "[", "]", ":", ",":
                scalars.append(" ")
            default:
                scalars.append(scalar)
            }
        }
        let collapsed = String(scalars)
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : " \(collapsed) "
    }
}

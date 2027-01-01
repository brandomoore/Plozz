import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// The package prefix (`PRIME:` in `CA| PRIME`) and a table of Canadian names in the formats playlists use, with every expected
/// value written by hand, never generated from the parser's output.
@MainActor
final class LiveTVCanadianParseCorpusTests: XCTestCase {
    /// Stations named like a real guide's display names (`Global (CIHF) Dartmouth`); the second name of CIHF is the server's alias.
    private let guide: [String: [String]] = [
        "CIHFDT.ca@SD": ["Global (CIHF) Dartmouth", "Global Halifax"],
        "GlobalBC.ca": ["Global BC"], "CityTVCalgary.ca": ["Citytv Calgary"], "CityTVEdmonton.ca": ["Citytv Edmonton"],
        "YTV.ca": ["YTV"], "HGTV.ca": ["HGTV Canada"], "TVA.ca": ["TVA"], "RDINews.ca": [], "CTVNC.ca": ["CTV News Channel"],
        "CP24.ca": ["CP24"], "AMC.ca": ["AMC"],
        "CKEMDT.ca@SD": ["Citytv Edmonton HDTV"], "FoodNetwork.ca@SD": ["Flavour Network DV"],
        "GSNCanada.ca@SD": ["GSN (Canada)"]
    ]

    private func channel(_ name: String, _ group: String, id: String = "row") -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: 0, name: name, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "", groups: [group])
    }

    private func station(of channels: [LiveTVChannel]) -> [String: String] {
        let assignments = LiveTVGuideMatcher().matching(channels: channels, guideChannels: guide, trustsGuideIDs: true).assignments
        return assignments.mapValues(\.guideChannelID)
    }

    // MARK: Package prefix

    func testPackagePrefixLeavesTheNameAndBecomesATag() {
        let split = IPTVChannelName.split("PRIME: GLOBAL HALIFAX ᴿᴬᵂ", groups: ["CA| PRIME ᶠᴴᴰ ⁶⁰ᶠᵖˢ"])
        XCTAssertEqual(split.name, "GLOBAL HALIFAX")
        XCTAssertEqual(split.tags, [.package("PRIME"), .raw])
        let prefix = IPTVChannelName.packagePrefix(in: "AT&T: 100 DAYS! ᴿᴬᵂ", groups: ["US| AT&T ᶠᴴᴰ ⁶⁰ᶠᵖˢ"])
        XCTAssertEqual(prefix?.label, "AT&T")
        XCTAssertEqual(prefix?.rest, "100 DAYS! ᴿᴬᵂ")
    }

    func testAPrefixThatIsNotTheGroupsOwnWordStaysInTheName() {
        XCTAssertEqual(IPTVChannelName.split("NOW: ALIBI", groups: ["CA| PRIME ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]).name, "NOW: ALIBI")
        XCTAssertEqual(IPTVChannelName.split("RK: 90 MINUTES ᴿᴬᵂ", groups: ["US| ROKU ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]).name, "RK: 90 MINUTES")
        XCTAssertNil(IPTVChannelName.packagePrefix(in: "PRIME: X", groups: []))
        XCTAssertNil(IPTVChannelName.packagePrefix(in: "PRIME:", groups: ["CA| PRIME"]), "nothing after the label")
        XCTAssertNil(IPTVChannelName.packagePrefix(in: "24/7: MATLOCK", groups: ["US| 24/7 SHOWS"]), "a word starts with a letter")
    }

    func testCountryAndLanguagePrefixesKeepTheirOwnRule() {
        let canadian = IPTVChannelName.split("CA EN: GLOBAL HALIFAX HD", groups: ["CA| NEWS TV EN"])
        XCTAssertEqual(canadian.name, "GLOBAL HALIFAX")
        XCTAssertEqual(canadian.tags, [.country("CA"), .language("EN"), .hd])
        XCTAssertEqual(canadian.tags, IPTVChannelName.split("CA EN: GLOBAL HALIFAX HD").tags)
        // `FR:` is a country code even where the group's first word is `FR`.
        let french = IPTVChannelName.split("FR: TF1 HD", groups: ["FR| FR HD"])
        XCTAssertEqual(french.name, "TF1")
        XCTAssertEqual(french.tags, [.country("FR"), .hd])
        XCTAssertNil(IPTVChannelName.packagePrefix(in: "EN: NEWS", groups: ["CA| EN NEWS"]), "a language code")
    }

    func testAPackageTagIsNeverABadge() {
        let tags: [IPTVChannelTag] = [.package("PRIME"), .raw]
        XCTAssertEqual(IPTVChannelTag.displayTexts(for: tags, measured: nil), ["RAW"])
        XCTAssertFalse(IPTVChannelTag.displayTexts(for: tags, measured: LiveChannelResolutionLabel(height: 1_080)).contains("PRIME"))
        XCTAssertTrue(IPTVChannelTag.displayTexts(for: tags, measured: LiveChannelResolutionLabel(height: 1_080)).contains("RAW"))
    }

    // MARK: The same station, two rows

    func testBothGlobalHalifaxRowsAreTheSameStationAndIdentity() {
        let hd = channel("CA EN: GLOBAL HALIFAX HD", "CA| NEWS TV EN", id: "hd")
        let prime = channel("PRIME: GLOBAL HALIFAX ᴿᴬᵂ", "CA| PRIME ᶠᴴᴰ ⁶⁰ᶠᵖˢ", id: "prime")
        let stations = station(of: [hd, prime])
        XCTAssertEqual(stations["hd"], "CIHFDT.ca@SD")
        XCTAssertEqual(stations["prime"], "CIHFDT.ca@SD")
        let facts = { (row: LiveTVChannel) in LiveTVGuideStationIndex.RowFacts(name: row.name, groups: row.categories) }
        XCTAssertEqual(facts(hd).words, facts(prime).words)
        XCTAssertEqual(LiveTVChannelRegion.region(for: hd), LiveTVChannelRegion.region(for: prime))
        let model = LiveTVModel(channels: [hd, prime])
        XCTAssertEqual(model.channel(id: "prime")?.name, model.channel(id: "hd")?.name)
        // The matcher also reads a row the model already cleaned.
        let cleaned = channel(model.channel(id: "prime")?.name ?? "", "CA| PRIME ᶠᴴᴰ ⁶⁰ᶠᵖˢ", id: "cleaned")
        XCTAssertEqual(station(of: [cleaned])["cleaned"], "CIHFDT.ca@SD")
    }

    func testWithoutAGroupTheMatcherReadsTheRowAsBefore() {
        let facts = LiveTVGuideStationIndex.RowFacts(name: "PRIME: GLOBAL HALIFAX ᴿᴬᵂ")
        XCTAssertEqual(facts.raw, "PRIME: GLOBAL HALIFAX ᴿᴬᵂ")
        let corroborated = LiveTVGuideStationIndex.RowFacts(name: "PRIME: GLOBAL HALIFAX ᴿᴬᵂ", groups: ["CA| PRIME ᶠᴴᴰ ⁶⁰ᶠᵖˢ"])
        XCTAssertEqual(corroborated.words, ["global", "halifax"])
    }

    // MARK: Kind

    func testAPackageRowOfAKnownStationIsLinearAndAnyOtherStaysFast() {
        let index = LiveTVGuideStationIndex(guideChannels: guide)
        let group = ["CA| PRIME ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]
        XCTAssertEqual(LiveTVChannelKind.classify(name: "PRIME: GLOBAL HALIFAX ᴿᴬᵂ", groups: group, stations: index, country: "CA"), .linear)
        XCTAssertEqual(LiveTVChannelKind.classify(name: "PRIME: VINTAGE CINEMA 1970S ᴿᴬᵂ", groups: group, stations: index, country: "CA"), .fast)
        XCTAssertEqual(LiveTVChannelKind.classify(name: "PRIME: GLOBAL HALIFAX ᴿᴬᵂ", groups: group), .fast, "no guide: today's rule")
        XCTAssertEqual(LiveTVChannelKind.classify(name: "AT&T: STINGRAY HITS", groups: []), .fast)
        XCTAssertEqual(LiveTVChannelKind.classify(name: "CA EN: GLOBAL HALIFAX HD", groups: ["CA| NEWS TV EN"], stations: index, country: "CA"), .linear)
        XCTAssertEqual(
            LiveTVChannelKind.classify(name: "PRIME: HULU ORIGINALS 3 ᴿᴬᵂ", groups: group, stations: index, country: "CA"), .fast, "a shelf stays FAST")
    }

    func testCoverageCountsAKnownPackageStationAsALinearChannel() {
        let rows = [
            channel("CA EN: GLOBAL HALIFAX HD", "CA| NEWS TV EN", id: "hd"),
            channel("PRIME: GLOBAL HALIFAX ᴿᴬᵂ", "CA| PRIME ᶠᴴᴰ ⁶⁰ᶠᵖˢ", id: "prime"),
            channel("PRIME: VINTAGE CINEMA 1970S ᴿᴬᵂ", "CA| PRIME ᶠᴴᴰ ⁶⁰ᶠᵖˢ", id: "fast")
        ]
        let coverage = LiveTVGuideCoverage.measure(channels: rows, stations: guide)
        XCTAssertEqual(coverage.linear, 2)
        XCTAssertEqual(coverage.matched, 2)
        XCTAssertEqual(coverage.placeholders, 1)
    }

    func testXMLTVDisplayNameQualitySuffixesAndParentheticalCountryQualifiersMatch() {
        let rows = [
            channel("PRIME: FLAVOUR NETWORK ᶠᴴᴰ", "CA| PRIME ᶠᴴᴰ ⁶⁰ᶠᵖˢ", id: "flavour"),
            channel("CA: GSN", "CA| CANADA ᶠᴴᴰ ⁶⁰ᶠᵖˢ", id: "gsn")
        ]
        let stations = station(of: rows)
        XCTAssertEqual(stations["flavour"], "FoodNetwork.ca@SD")
        XCTAssertEqual(stations["gsn"], "GSNCanada.ca@SD")
        let index = LiveTVGuideStationIndex(guideChannels: ["CKEMDT.ca@SD": ["Citytv Edmonton HDTV"]])
        XCTAssertEqual(index.resolve(name: "CITYTV EDMONTON", country: "CA"), "CKEMDT.ca@SD")
    }

    // MARK: Corpus

    private struct Entry {
        let name: String, group: String, display: String, language: String, region: String, network: String, tags: String
        let kind: String, station: String

        init(_ name: String, _ group: String, _ display: String, language: String = "", region: String = "", network: String = "",
             tags: String, kind: String = "linear", station: String = "") {
            (self.name, self.group, self.display, self.language, self.region) = (name, group, display, language, region)
            (self.network, self.tags, self.kind, self.station) = (network, tags, kind, station)
        }
    }

    private static let entries: [Entry] = [
        Entry("CA EN: GLOBAL HALIFAX FHD", "CA| STATIONS EN", "GLOBAL HALIFAX", language: "EN", region: "Halifax", network: "global", tags: "CA EN FHD", station: "CIHFDT.ca@SD"),
        Entry("PRIME: GLOBAL HALIFAX ᴿᴬᵂ", "CA| PRIME ᶠᴴᴰ", "GLOBAL HALIFAX", region: "Halifax", network: "global", tags: "PRIME RAW", station: "CIHFDT.ca@SD"),
        Entry("CA EN: GLOBAL MARITIMES FHD", "CA| STATIONS EN", "GLOBAL MARITIMES", language: "EN", region: "Maritimes", network: "global", tags: "CA EN FHD"),
        Entry("PRIME: GLOBAL BC HD", "CA| PRIME ᶠᴴᴰ", "GLOBAL BC", region: "British Columbia", network: "global", tags: "PRIME HD", station: "GlobalBC.ca"),
        Entry("CA: GLOBAL BC FHD", "CA| CANADA ᶠᴴᴰ", "GLOBAL BC", region: "British Columbia", network: "global", tags: "CA FHD", station: "GlobalBC.ca"),
        Entry("CA EN: GLOBAL VANCOUVER FHD", "CA| STATIONS EN", "GLOBAL VANCOUVER", language: "EN", region: "Vancouver", network: "global", tags: "CA EN FHD", station: "GlobalBC.ca"),
        Entry("PRIME: CITYTV CALGARY HD", "CA| PRIME ᶠᴴᴰ", "CITYTV CALGARY", region: "Calgary", tags: "PRIME HD", station: "CityTVCalgary.ca"),
        Entry("PRIME: CITYTV EDMONTON HD", "CA| PRIME ᶠᴴᴰ", "CITYTV EDMONTON", region: "Edmonton", tags: "PRIME HD", station: "CityTVEdmonton.ca"),
        Entry("CA EN: CITYTV MONTREAL FHD", "CA| STATIONS EN", "CITYTV MONTREAL", language: "EN", region: "Montréal", tags: "CA EN FHD"),
        Entry("PRIME: YTV HD", "CA| PRIME ᶠᴴᴰ", "YTV", tags: "PRIME HD", station: "YTV.ca"),
        Entry("CA EN: YTV EAST FHD", "CA| CHILDREN EN", "YTV EAST", language: "EN", region: "East", tags: "CA EN FHD", station: "YTV.ca"),
        Entry("PRIME: HGTV HD", "CA| PRIME ᶠᴴᴰ", "HGTV", tags: "PRIME HD", station: "HGTV.ca"),
        Entry("PRIME: DISCOVERY CHANNEL HD", "CA| PRIME ᶠᴴᴰ", "DISCOVERY CHANNEL", network: "discovery", tags: "PRIME HD", kind: "fast"),
        Entry("PRIME: VINTAGE CINEMA 1970S ᴿᴬᵂ", "CA| PRIME ᶠᴴᴰ", "VINTAGE CINEMA 1970S", tags: "PRIME RAW", kind: "fast"),
        Entry("PRIME: COTTAGE LIFE (CANADA) ᴿᴬᵂ", "CA| PRIME ᶠᴴᴰ", "COTTAGE LIFE (CANADA)", tags: "PRIME RAW", kind: "fast"),
        Entry("PRIME: SMALL TOWN HEART & HOME ᴿᴬᵂ", "CA| PRIME ᶠᴴᴰ", "SMALL TOWN HEART & HOME", tags: "PRIME RAW", kind: "fast"),
        Entry("PRIME: AMC CANADA HD", "CA| PRIME ᶠᴴᴰ", "AMC CANADA", tags: "PRIME HD", station: "AMC.ca"),
        Entry("NOW: ALIBI", "CA| PRIME ᶠᴴᴰ", "NOW: ALIBI", tags: ""),
        Entry("CA EN: CBC CALGARY FHD", "CA| STATIONS EN", "CBC CALGARY", language: "EN", region: "Calgary", network: "cbc", tags: "CA EN FHD"),
        Entry("CA EN: CBC MONCTON (HD)", "CA| STATIONS EN", "CBC MONCTON", language: "EN", region: "Moncton", network: "cbc", tags: "CA EN HD"),
        Entry("CA: CTV2", "CA| CANADA ᶠᴴᴰ", "CTV2", network: "ctv", tags: "CA"),
        Entry("CA EN: CTV NEWS CHANNEL FHD", "CA| STATIONS EN", "CTV NEWS CHANNEL", language: "EN", network: "ctv", tags: "CA EN FHD", station: "CTVNC.ca"),
        Entry("CA EN: CTV2 ATLANTIC FHD", "CA| STATIONS EN", "CTV2 ATLANTIC", language: "EN", region: "Atlantic", network: "ctv", tags: "CA EN FHD"),
        Entry("CA:  CTV Timmins FHD", "CA| CANADA ᶠᴴᴰ", "CTV Timmins", region: "Timmins", network: "ctv", tags: "CA FHD"),
        Entry("CA FR: ICI RDI FHD", "CA| STATIONS FR", "ICI RDI", language: "FR", tags: "CA FR FHD", station: "RDINews.ca"),
        Entry("CA: ICI RDI", "CA| CANADA ᶠᴴᴰ", "ICI RDI", tags: "CA", station: "RDINews.ca"),
        Entry("CA FR: ICI RADIO-CANADA TÉLÉ REGINA  HD", "CA| STATIONS FR", "ICI RADIO-CANADA TÉLÉ REGINA", language: "FR", region: "Regina", tags: "CA FR HD"),
        Entry("CA FR: ICI TELE ACADIE FHD", "CA| STATIONS FR", "ICI TELE ACADIE", language: "FR", region: "Acadie", tags: "CA FR FHD"),
        Entry("CA FR: TV 5 QUÉBEC  FHD", "CA| STATIONS FR", "TV 5 QUÉBEC", language: "FR", tags: "CA FR FHD"),
        Entry("CA FR: NOOVO V-TELE FHD", "CA| STATIONS FR", "NOOVO V-TELE", language: "FR", tags: "CA FR FHD"),
        Entry("CA FR: TVA FHD", "CA| STATIONS FR", "TVA", language: "FR", tags: "CA FR FHD", station: "TVA.ca"),
        Entry("CA FR: TVA SPORTS 2 FHD", "CA| STATIONS FR", "TVA SPORTS 2", language: "FR", tags: "CA FR FHD"),
        Entry("CA FR: TVA MONTREAL WEST  FHD", "CA| STATIONS FR", "TVA MONTREAL WEST", language: "FR", region: "Montréal", tags: "CA FR FHD"),
        Entry("CA: SPORTSNET WEST ⁽ᴮᴷ²⁾ ᴿᴬᵂ", "CA| SPORT ᶠᴴᴰ", "SPORTSNET WEST", region: "West", network: "sportsnet", tags: "CA BK RAW"),
        Entry("CA EN: CP24 FHD (R)", "CA| STATIONS EN", "CP24", language: "EN", tags: "CA EN FHD", station: "CP24.ca"),
        Entry("CA EN: CP24 FHD (R) BACKUP", "CA| STATIONS EN", "CP24", language: "EN", tags: "CA EN FHD BK", station: "CP24.ca"),
        Entry("CA EN: OMNI HD (CA)", "CA| STATIONS EN", "OMNI", language: "EN", tags: "CA EN HD"),
        Entry("CA EN: CBC WINNIPEGHD", "CA| STATIONS EN", "CBC WINNIPEG", language: "EN", region: "Winnipeg", network: "cbc", tags: "CA EN HD"),
        Entry("CA EN: CBC MONCTON(HD)", "CA| STATIONS EN", "CBC MONCTON", language: "EN", region: "Moncton", network: "cbc", tags: "CA EN HD"),
        Entry("CA EN: CTV2 WINDSOR HD(R)", "CA| STATIONS EN", "CTV2 WINDSOR", language: "EN", region: "Windsor", network: "ctv", tags: "CA EN HD"),
        Entry("CA EN: MTV SD (CA)", "CA| STATIONS EN", "MTV", language: "EN", tags: "CA EN"),
        Entry("CA FR: UNIS TV (FR)", "CA| STATIONS FR", "UNIS TV", language: "FR", tags: "CA FR"),
        Entry("CA EN: HBO 3 (R)", "CA| STATIONS EN", "HBO 3", language: "EN", network: "hbo", tags: "CA EN"),
        Entry("CA EN: SLICE(R)", "CA| STATIONS EN", "SLICE", language: "EN", tags: "CA EN"),
        Entry("CA FR: TSN/RDS EXTRA 9", "CA| STATIONS FR", "TSN/RDS EXTRA 9", language: "FR", network: "rds tsn", tags: "CA FR")
    ]

    /// Every column of every row is asserted. All rows are Canadian.
    func testCanadianNamesMatchEveryExpectedValue() throws {
        let entries = Self.entries
        let index = LiveTVGuideStationIndex(guideChannels: guide)
        let networkIDs = Set(LiveTVFilterTagCatalog.tags(in: .network).map(\.id))
        var mismatches: [String] = []
        for (offset, entry) in entries.enumerated() {
            let row = channel(entry.name, entry.group, id: "row\(offset)")
            let named = try XCTUnwrap(LiveTVModel(channels: [row]).channel(id: row.id), entry.name)
            var classifier = LiveTVLineupClassifier()
            let country = LiveTVGuideStationIndex.country(of: row, classifier: &classifier) ?? ""
            let region = LiveTVChannelRegion.region(for: row) ?? ""
            let network = LiveTVChannelTagIndex.storedTagIDs(of: named).filter(networkIDs.contains).sorted().joined(separator: " ")
            let kind = LiveTVChannelKind.classify(name: row.name, groups: row.categories, stations: index, country: country).rawValue
            let station = self.station(of: [row])[row.id] ?? ""
            let got: [(String, String, String)] = [
                ("display", entry.display, named.name), ("country", "CA", country), ("language", entry.language, named.language ?? ""),
                ("region", entry.region, region), ("network", entry.network, network),
                ("tags", entry.tags, named.tags.map(\.badgeText).joined(separator: " ")), ("kind", entry.kind, kind),
                ("station", entry.station, station)
            ]
            for (column, expected, actual) in got where expected != actual {
                mismatches.append("\(entry.name) [\(entry.group)] \(column): expected '\(expected)' got '\(actual)'")
            }
        }
        XCTAssertGreaterThanOrEqual(entries.count, 30)
        XCTAssertEqual(mismatches.count, 0, "\(mismatches.count) wrong values in \(entries.count) rows\n" + mismatches.joined(separator: "\n"))
    }
}

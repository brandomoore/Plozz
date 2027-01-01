import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// One invented lineup written in many layouts. Every layout must read as the same channels in the same countries.
final class LiveTVPlaylistFormatTests: XCTestCase {
    private let stations: [(name: String, code: String)] = [
        ("ITV 3", "GB"), ("Film4", "GB"), ("Dave", "GB"), ("Sky Witness", "GB"), ("TSN 1", "CA"), ("CTV Comedy", "CA"),
        ("Food Network", "CA"), ("Comedy Central", "US"), ("TNT", "US"), ("Bravo", "US"), ("Sat.1 Gold", "DE"), ("RTL Zwei", "DE"),
        ("Canal+ Sport", "FR"), ("TF1", "FR"), ("Rai 1", "IT"), ("M-Net", "ZA")
    ]
    private let names = ["GB": "United Kingdom", "CA": "Canada", "US": "USA", "DE": "Germany", "FR": "France", "IT": "Italy", "ZA": "South Africa"]
    private let alpha3 = ["GB": "GBR", "CA": "CAN", "US": "USA", "DE": "DEU", "FR": "FRA", "IT": "ITA", "ZA": "ZAF"]

    private func channel(_ index: Int, _ name: String, groups: [String], guideID: String? = nil, country: String? = nil) -> LiveTVChannel {
        LiveTVChannel(
            id: "c\(index)", number: index + 1, name: name, category: groups.first ?? "Other", symbol: "tv", accent: 0,
            source: .iptv, tagline: "", guideID: guideID, country: country, groups: groups)
    }

    private func flag(_ code: String) -> String {
        String(String.UnicodeScalarView(code.unicodeScalars.compactMap { Unicode.Scalar($0.value - 65 + 0x1F1E6) }))
    }

    private func check(
        _ layout: String, groups: (String) -> [String] = { _ in ["General"] },
        guideID: (String) -> String? = { _ in nil }, _ write: (String, String) -> String
    ) {
        let rows = stations.enumerated().map { index, station in
            channel(index, write(station.name, station.code), groups: groups(station.code), guideID: guideID(station.code))
        }
        var classifier = LiveTVLineupClassifier()
        for (row, station) in zip(LiveTVCountryConvention.normalizing(rows), stations) {
            XCTAssertEqual(IPTVChannelName.split(row.name).name, station.name, "\(layout): name of \(station)")
            XCTAssertEqual(classifier.placement(of: row), .country(station.code), "\(layout): country of \(station)")
        }
    }

    func testEveryLayoutReadsAsTheSameLineup() {
        let short = { (code: String) in code == "GB" ? "UK" : code }
        check("prefix colon") { "\(short($1)): \($0)" }
        check("prefix bar") { "\(short($1))| \($0)" }
        check("prefix bracket") { "[\(short($1))] \($0)" }
        check("prefix parenthesis") { "(\(short($1))) \($0)" }
        check("prefix dash") { "\(short($1)) - \($0)" }
        check("prefix bullet") { "\(short($1)) • \($0)" }
        check("prefix bare") { "\(short($1)) \($0)" }
        check("prefix flag") { "\(self.flag($1)) \($0)" }
        check("prefix alpha-3") { "\(self.alpha3[$1]!): \($0)" }
        check("prefix name") { "\(self.names[$1]!) - \($0)" }
        check("suffix bare") { "\($0) \(short($1))" }
        check("suffix after quality") { "\($0) FHD \(short($1))" }
        check("suffix before quality") { "\($0) \(short($1)) HD" }
        check("suffix bracket") { "\($0) [\(short($1))]" }
        check("suffix parenthesis") { "\($0) (\(short($1))) 4K" }
        check("suffix bar") { "\($0) | \(short($1))" }
        check("suffix dash") { "\($0) - \(short($1))" }
        check("suffix flag") { "\($0) \(self.flag($1))" }
        check("suffix alpha-3") { "\($0) \(self.alpha3[$1]!)" }
    }

    func testGroupsAloneNameTheCountry() {
        for write in [{ (n: String) in "Live: \(n)" }, { "\($0) | Sport" }, { "TV - \($0)" }, { "\($0) Entertainment" }, { "★ \($0) ★" }] {
            check("group") { [write(self.names[$0]!)] } _: { name, _ in name }
        }
    }

    func testAMixedGroupIsSettledByTheName() {
        let rows = stations.enumerated().map { channel($0, "\($1.name) \($1.code)", groups: [["US", "CA"].contains($1.code) ? "Live: USA & Canada" : "Live: Other Countries"]) }
        var classifier = LiveTVLineupClassifier()
        XCTAssertEqual(LiveTVCountryConvention.normalizing(rows).map { classifier.placement(of: $0) }, stations.map { .country($0.code) })
    }

    func testStatesAreNotCountries() {
        let cities = ["CBS 5 ATLANTA GA", "FOX 2 DALLAS TX", "ABC 7 CHICAGO IL", "NBC 4 LOS ANGELES CA", "CBS 2 NEW YORK NY",
                      "ABC 9 ORLANDO FL", "FOX 6 INDIANAPOLIS IN", "NBC 3 PHILADELPHIA PA", "CBS 4 DENVER CO", "ABC 6 COLUMBUS OH",
                      "FOX 8 MOBILE AL", "NBC 2 BALTIMORE MD"]
        for group in ["General", "USA Locals"] {
            let rows = cities.enumerated().map { channel($0, $1, groups: [group]) }
            XCTAssertEqual(LiveTVCountryConvention.normalizing(rows).map(\.name), cities, group)
        }
    }

    func testAnUnusualEndingIsLeftAlone() {
        let titles = ["This Is Us", "THIS IS US", "Catch ME IN", "News 24", "Canal 5", "Discovery ID", "Sky One", "MTV", "E!", "24/7 FRIENDS", "K IT", "Drive IN"]
        let rows = titles.enumerated().map { channel($0, $1, groups: ["General"]) }
        XCTAssertEqual(LiveTVCountryConvention.normalizing(rows).map(\.name), titles)
    }

    func testNormalizingTwiceChangesNothingMore() {
        let rows = stations.enumerated().map { channel($0, "\($1.name) HD \($1.code)", groups: ["General"]) }
        let once = LiveTVCountryConvention.normalizing(rows)
        XCTAssertEqual(LiveTVCountryConvention.normalizing(once), once)
        XCTAssertEqual(once.map(\.id), rows.map(\.id))
    }

    func testGroupPhrasesThatOnlyResembleCountries() {
        XCTAssertEqual(LiveTVCountryConvention.countriesNamed(in: "USA & Canada"), ["US", "CA"])
        XCTAssertEqual(LiveTVCountryConvention.countriesNamed(in: "ENGLISH US | 24/7 COMEDY"), ["US"])
        for title in ["New Mexico Locals", "New Jersey", "Latin America", "In The News", "African Countries", "Georgia Bulldogs"] {
            XCTAssertEqual(LiveTVCountryConvention.countriesNamed(in: title), [], title)
        }
    }

    func testATitleAfterAColonIsNotALabel() {
        let row = channel(0, "WestTV: USA", groups: ["US| WESTTV"])
        XCTAssertEqual(LiveTVCountryConvention.normalizing([row]).first?.name, "WestTV: USA")
    }

    func testAStateCodeEndingIsACountryWhereTheListSaysSo() {
        var rows = stations.enumerated().map { channel($0, "\($1.name) \($1.code)", groups: ["Live: Other Countries"]) }
        rows.append(channel(90, "Nessma TN", groups: ["Live: Arab Countries"], guideID: "Unrelated.eg"))
        rows.append(channel(91, "E! ME", groups: ["Live: ex-Yu Countries"]))
        let read = LiveTVCountryConvention.normalizing(rows).suffix(2)
        XCTAssertEqual(read.map(\.name), ["Nessma", "E!"])
        XCTAssertEqual(read.map(\.country), ["TN", "ME"])
    }

    func testAGuideIDUsedAsFillerIsDroppedAndARebrandKeepsIts() {
        let filler = ["Northern News", "Quiz Hour", "Film Vault", "WestTV Drama"].enumerated().map {
            channel($0, $1, groups: ["UK| GENERAL"], guideID: "WestTVDrama.uk")
        }
        XCTAssertEqual(LiveTVCountryConvention.normalizing(filler).map(\.guideID), [nil, nil, nil, "WestTVDrama.uk"])
        let rebrand = ["Savanna HD", "Savanna FHD", "Savanna 4K", "WestTV Wild"].enumerated().map {
            channel($0, $1, groups: ["UK| GENERAL"], guideID: "WestTVWild.uk")
        }
        XCTAssertEqual(LiveTVCountryConvention.normalizing(rebrand), rebrand)
    }

    func testStationIDsThatDisagreeKeepRowsApart() {
        func pair(_ left: String, _ right: String) -> Int {
            let rows = [("a", left), ("b", right)].map { source, id in
                LiveTVChannel(
                    id: source, number: 1, name: "UK: Northern Sports Premier League", category: "UK| SPORTS", symbol: "tv", accent: 0,
                    source: .iptv, tagline: "", guideID: id, configuredSourceID: source, groups: ["UK| SPORTS"])
            }
            return LiveTVChannelDeduplicator.deduplicate(channels: rows).logicalChannels.count
        }
        XCTAssertEqual(pair("NorthernSportsPremierLeague.uk", "NorthernSportsPremiereLeague.uk"), 2)
    }

    func testALargeListIsReadQuickly() {
        let rows = (0..<60_000).map { channel($0, "\(stations[$0 % 16].name) \($0) FHD \(stations[$0 % 16].code)", groups: ["Live: Mixed \($0 % 200)"]) }
        let elapsed = ContinuousClock().measure { XCTAssertEqual(LiveTVCountryConvention.normalizing(rows).first?.country, "GB") }
        print("COUNTRY_CONVENTION rows=60000 seconds=\(elapsed)")
    }

    /// Plain names are read byte by byte; one character of another script anywhere sends a name down the general path.
    func testPlainAndOtherNamesAreReadTheSameWay() {
        let endings = ["", " HD", " UK", " UK HD", " HD UK", " [UK]", " (UK) FHD", " - UK", " | UK", " TX", " USA", " 4K UHD", " UKTV", " 24", "  UK "]
        let openings = ["", "UK: ", "UK| ", "[UK] ", "UK - ", "UK ", " UK: ", "GERMANY: ", "BRAND: "]
        for opening in openings {
            for ending in endings {
                func read(_ word: String) -> [LiveTVChannel] {
                    LiveTVCountryConvention.normalizing((0..<24).map {
                        channel($0, "\(opening)\(word) \($0)\(ending)", groups: ["Live: United Kingdom"])
                    })
                }
                let plain = read("Savanna"), other = read("Savännä")
                XCTAssertEqual(plain.map(\.country), other.map(\.country), "\(opening)…\(ending)")
                XCTAssertEqual(plain.map(\.name), other.map { $0.name.replacingOccurrences(of: "ä", with: "a") }, "\(opening)…\(ending)")
            }
        }
    }

    func testSectionTitlesInAnySymbol() {
        for title in ["▬ Albania [AL] ▬", "=== SPORTS ===", "--- KIDS ---", "★★★ MOVIES ★★★", "━━ NEWS ━━", "##### NEWS #####"] {
            let group = "Live: " + title.filter { $0.isLetter || $0 == " " }.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " AL", with: "")
            XCTAssertTrue(channel(0, title, groups: [group]).isSectionMarker, title)
        }
        for name in ["E!", "+ Canal", "★ Sports 1", "-NBC-", "▬ Boxing: Smith vs Jones ▬", "*MULTI*"] {
            XCTAssertFalse(channel(0, name, groups: ["Sports"]).isSectionMarker, name)
        }
    }

    func testDatedPlaceholdersAreNotChannels() {
        XCTAssertTrue(LiveTVPlaceholder.isPlaceholder(name: "(US) (PRIME 089) |  (2098-12-31 08:00:55)", groups: ["USA"], eventGroups: ["USA"]))
        // Only the date decides: the same slot is a channel while its event is ahead, and nothing once it is long over.
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let now = Date()
        func isHidden(startingIn hours: Double, group: String) -> Bool {
            let stamp = format.string(from: now.addingTimeInterval(hours * 3_600))
            return LiveTVPlaceholder.isPlaceholder(
                name: "US (WestTV+ 344) | Wrestling: Winter Duals (Mat 2) (\(stamp))", groups: [group], eventGroups: [group], now: now)
        }
        XCTAssertFalse(isHidden(startingIn: 48, group: "ENGLISH US | WESTTV+"))
        XCTAssertFalse(isHidden(startingIn: -8, group: "ENGLISH US | WESTTV+"), "a stamp gives no end: an all-day meet is still on")
        XCTAssertTrue(isHidden(startingIn: -72, group: "ENGLISH US | WESTTV+"))
        XCTAssertTrue(isHidden(startingIn: -8, group: "US| WESTTV PPV"))
        XCTAssertFalse(LiveTVPlaceholder.isPlaceholder(name: "Channel (2160p)", groups: ["USA"], eventGroups: ["USA"]))
    }

    func testFilmsAndEpisodesAreNotChannelsAndDoNotCountAgainstTheLimit() throws {
        var text = "#EXTM3U\n#EXTINF:-1,Channel A\nhttp://example.com/live/u/p/1.m3u8\n"
        for index in 0...LiveTVPlaylistParser.maximumEntries {
            text += "#EXTINF:-1,Film \(index)\nhttp://example.com/movie/u/p/\(index).mkv\n"
        }
        text += "#EXTINF:3600,Stored\nhttp://example.com/a.mp4\n#EXTINF:-1,Loop\nhttp://example.com/loop.mp4\n"
        text += "#EXTINF:-1 tvg-type=\"live\",Marked\nhttp://example.com/movie/b.mkv\n"
        let result = try LiveTVPlaylistParser().parse(text)
        XCTAssertEqual(result.channels.map(\.name), ["Channel A", "Loop", "Marked"])
        XCTAssertEqual(result.entryCount, 3)
    }
}

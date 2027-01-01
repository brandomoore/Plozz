import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// The guide works the same for every kept country: matching by tvg-id, then by name and country, and the 24/7 loops that never
/// have a guide. Names use the formats lists write (`US| 24/7 COMEDY`, `UK: 24/7 SPIN CITY 4K`, `NOW: ALIBI`); the CA loops
/// follow the same pattern with a `CA| 24/7` group.
@MainActor
final class LiveTVGuideAllCountriesTests: XCTestCase {
    private func channel(
        _ id: String, _ name: String, group: String, guideID: String? = nil, country: String? = nil
    ) -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: 0, name: name, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "",
            guideID: guideID, country: country, groups: [group])
    }

    // MARK: Station index

    private let stations: [String: [String]] = [
        "AMC.us": ["AMC"], "AMC.us2": [], "AMC.ca": ["AMC Canada"], "BBC2.uk": ["BBC Two"], "BBCAmerica.us": ["BBC America"],
        "CTVToronto.ca": ["CTV Toronto"], "Alibi.uk": ["Alibi"], "ESPN.us": ["ESPN"], "ESPN.br": ["ESPN Brasil"],
        "Dave.uk": ["Dave"], "Dave": []
    ]

    func testRowsAreReadByNameAndTheirOwnCountry() {
        let index = LiveTVGuideStationIndex(guideChannels: stations)
        XCTAssertEqual(index.resolve(name: "US: AMC HD", country: "US"), "AMC.us", "the plain id wins over AMC.us2")
        XCTAssertEqual(index.resolve(name: "CA EN: AMC HD", country: "CA"), "AMC.ca")
        XCTAssertEqual(index.resolve(name: "UK: BBC Two HD", country: "GB"), "BBC2.uk", "UK is the .uk suffix and the display name")
        XCTAssertEqual(index.resolve(name: "NOW: ALIBI ᶠᴴᴰ", country: "GB"), "Alibi.uk")
        XCTAssertEqual(index.resolve(name: "US| BBC America 4K", country: "US"), "BBCAmerica.us")
        XCTAssertEqual(index.resolve(name: "CA EN: CTV TORONTO HD", country: "CA"), "CTVToronto.ca")
    }

    func testARowNeverTakesAStationOfAnotherCountry() {
        let index = LiveTVGuideStationIndex(guideChannels: stations)
        XCTAssertEqual(index.resolution(name: "CA EN: BBC AMERICA", country: "CA")?.method, .foreignFeed,
                       "Canada shares US feeds, in English: the one sanctioned exception")
        XCTAssertNil(index.resolve(name: "CA FR: BBC AMERICA", country: "CA"), "the US feed is not French")
        XCTAssertNil(index.resolve(name: "US: CTV TORONTO", country: "US"))
        XCTAssertNil(index.resolve(name: "UK: ESPN", country: "GB"), "ESPN.us and ESPN.br are not UK stations")
        XCTAssertEqual(index.resolve(name: "US: ESPN", country: "US"), "ESPN.us")
    }

    func testExactStemWinsOverInternationalOrSecondaryStationWithSameDisplayName() {
        let international = LiveTVGuideStationIndex(guideChannels: [
            "ESPN2.us@SD": ["ESPN2 HD"],
            "ESPN2LatinAmerica.us@Chile": ["ESPN 2"],
            "TCM.us@East": ["Turner Classic Movies USA"],
            "TCMLatinAmerica.us@South": ["TCM"],
            "ScrippsNews.us@SD": ["Scripps News"],
            "Newsy.us@SD": ["Scripps News"],
            "Sport1.us": ["Sport"],
            "Sport2.us": ["Sport"]
        ])
        XCTAssertEqual(international.resolve(name: "US: ESPN 2 HD", country: "US"), "ESPN2.us@SD")
        XCTAssertEqual(international.resolve(name: "US: TCM HD", country: "US"), "TCM.us@East")
        XCTAssertEqual(international.resolve(name: "US: SCRIPPS NEWS ᶠᴴᴰ", country: "US"), "ScrippsNews.us@SD")
        XCTAssertNil(international.resolve(name: "US: SPORT", country: "US"), "Two non-exact stems stay ambiguous")
    }

    func testARowWithoutACountryNeedsAnUnambiguousStation() {
        let index = LiveTVGuideStationIndex(guideChannels: stations)
        XCTAssertNil(index.resolve(name: "ESPN", country: nil), "US and Brazil both claim it")
        XCTAssertEqual(index.resolve(name: "BBC America", country: nil), "BBCAmerica.us")
        XCTAssertEqual(index.resolve(name: "Dave", country: "GB"), "Dave.uk", "a station with no suffix is a candidate for any country")
        XCTAssertNil(index.resolve(name: "Nothing On Here", country: "US"))
    }

    // MARK: Matcher

    func testTrustedMatchingGivesRowsWithoutAGuideIDTheirStationByNameAndCountry() {
        let us = channel("us", "US: AMC HD", group: "US| ENTERTAINMENT")
        let uk = channel("uk", "NOW: ALIBI ᶠᴴᴰ", group: "UK| NOW TV ENTERTAINMENT ᶠᴴᴰ")
        let ca = channel("ca", "CA EN: CTV TORONTO HD", group: "CA| CANADA")
        let own = channel("own", "UK: BBC Two HD", group: "UK| ENTERTAINMENT", guideID: "BBC2.uk")
        let staleID = channel("stale", "US: ESPN", group: "US| SPORTS", guideID: "ESPN.removed")
        let none = channel("none", "US: Some Local Channel", group: "US| LOCAL")
        let result = LiveTVGuideMatcher().matching(
            channels: [us, uk, ca, own, staleID, none], guideChannels: stations, trustsGuideIDs: true)
        XCTAssertEqual(result.assignments["us"]?.guideChannelID, "AMC.us")
        XCTAssertEqual(result.assignments["uk"]?.guideChannelID, "Alibi.uk")
        XCTAssertEqual(result.assignments["ca"]?.guideChannelID, "CTVToronto.ca")
        XCTAssertEqual(result.assignments["own"]?.guideChannelID, "BBC2.uk")
        XCTAssertEqual(result.assignments["own"]?.method, .exactID, "a tvg-id that names a station is read first")
        XCTAssertEqual(result.assignments["stale"]?.guideChannelID, "ESPN.us", "a tvg-id with no station falls back to the name")
        XCTAssertEqual(result.assignments["stale"]?.method, .displayName)
        XCTAssertNil(result.assignments["none"])
    }

    func testAnOverrideStillWinsOverTheNameRule() {
        let row = channel("us", "US: AMC HD", group: "US| ENTERTAINMENT")
        let result = LiveTVGuideMatcher().matching(
            channels: [row], guideChannels: stations, overrides: ["us": "ESPN.us"], trustsGuideIDs: true)
        XCTAssertEqual(result.assignments["us"]?.guideChannelID, "ESPN.us")
        XCTAssertEqual(result.assignments["us"]?.method, .userConfirmed)
    }

    // MARK: 24/7 loops

    func testLoopTitlesReadTheShowForEveryCountry() {
        XCTAssertEqual(LiveTVChannelKind.showLoopTitle(name: "24/7: SPIN CITY", groups: ["US| 24/7 COMEDY ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]), "SPIN CITY")
        XCTAssertEqual(LiveTVChannelKind.showLoopTitle(name: "24/7: A TOUCH OF FROST", groups: ["US| 24/7 COMEDY ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]), "A TOUCH OF FROST")
        XCTAssertEqual(LiveTVChannelKind.showLoopTitle(name: "UK: 24/7 SPIN CITY 4K", groups: ["UK| 24/7 ᶠᴴᴰ"]), "SPIN CITY")
        XCTAssertEqual(LiveTVChannelKind.showLoopTitle(name: "UK: 24/7 24/7 DAD'S ARMY 4K", groups: ["UK| 24/7 ᶠᴴᴰ"]), "DAD'S ARMY")
        XCTAssertEqual(LiveTVChannelKind.showLoopTitle(name: "CA EN: 24/7 SEINFELD HD", groups: ["CA| 24/7 COMEDY"]), "SEINFELD")
        XCTAssertEqual(LiveTVChannelKind.showLoopTitle(name: "24/7: 90210", groups: ["US| 24/7 ACTION/ADVENTURE ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]), "90210")
    }

    func testASectionHeaderIsNotALoop() {
        let group = "US| 24/7 ACTION/ADVENTURE ᶠᴴᴰ ⁶⁰ᶠᵖˢ"
        let header = "## 24/7 ACTION/ADVENTURE ᶠᴴᴰ ⁶⁰ᶠᵖˢ ##"
        XCTAssertNil(LiveTVChannelKind.showLoopTitle(name: header, groups: [group]))
        XCTAssertEqual(LiveTVChannelKind.classify(name: header, groups: [group]), .sectionMarker)
        XCTAssertEqual(LiveTVChannelKind.classify(name: "24/7: 90210", groups: [group]), .showLoop)
        XCTAssertEqual(LiveTVChannelKind.classify(name: "## DISNEY+ ORIGINAL ᶠᴴᴰ ⁶⁰ᶠᵖˢ ##", groups: ["US| DISNEY+ NETWORK ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]),
                       .sectionMarker, "a header that opens with its group's own word labels the run")
        XCTAssertEqual(LiveTVChannelKind.classify(name: "## UK|BBC One H D ##", groups: ["UK| ENTERTAINMENT"]), .linear,
                       "a decorated name that carries its own country tag is a channel (rule C)")
    }

    func testEveryCountryLoopShowsOneCellTitledWithItsShow() throws {
        let rows = [
            channel("us", "24/7: SPIN CITY", group: "US| 24/7 COMEDY ᶠᴴᴰ ⁶⁰ᶠᵖˢ"),
            channel("uk", "UK: 24/7 SPIN CITY 4K", group: "UK| 24/7 ᶠᴴᴰ"),
            channel("ca", "CA EN: 24/7 SEINFELD HD", group: "CA| 24/7 COMEDY"),
            channel("plain", "US: ESPN", group: "US| SPORTS")
        ]
        let model = LiveTVModel(channels: rows)
        let now = model.now
        for (id, title) in [("us", "SPIN CITY"), ("uk", "SPIN CITY"), ("ca", "SEINFELD")] {
            let programs = model.programs(for: id, from: now.addingTimeInterval(-3_600), hours: 6)
            XCTAssertEqual(programs.count, 1, id)
            let cell = try XCTUnwrap(programs.first)
            XCTAssertEqual(cell.title, title, id)
            XCTAssertTrue(cell.isContinuousLoop, id)
            XCTAssertLessThanOrEqual(cell.start, now.addingTimeInterval(-3_600), "the cell spans the whole window: \(id)")
            XCTAssertGreaterThanOrEqual(cell.end, now.addingTimeInterval(5 * 3_600), id)
            XCTAssertEqual(model.currentProgram(for: id)?.title, title, "the hero reads the show as on now: \(id)")
        }
        XCTAssertFalse(model.programs(for: "plain", from: now, hours: 3).contains { $0.isContinuousLoop })
        XCTAssertTrue(LiveTVProgram.loopTag == "24/7")
    }

    func testALoopWatchesAndCountsAsHavingAGuide() {
        let model = LiveTVModel(channels: [channel("us", "24/7: SPIN CITY", group: "US| 24/7 COMEDY ᶠᴴᴰ ⁶⁰ᶠᵖˢ")])
        model.tune("us")
        XCTAssertEqual(model.playingChannelID, "us")
        model.guideOnly = true
        XCTAssertEqual(model.visibleChannels.map(\.id), ["us"], "a loop is not hidden by the Guide filter")
    }

    func testASectionHeaderIsNeverACatalogChannelOrALoopCell() {
        let model = LiveTVModel(channels: [
            channel("header", "## 24/7 COMEDY ᶠᴴᴰ ⁶⁰ᶠᵖˢ ##", group: "US| 24/7 COMEDY ᶠᴴᴰ ⁶⁰ᶠᵖˢ"),
            channel("show", "24/7: SPIN CITY", group: "US| 24/7 COMEDY ᶠᴴᴰ ⁶⁰ᶠᵖˢ")
        ])
        XCTAssertEqual(model.visibleChannels.map(\.id), ["show"])
    }

    // MARK: Prefixes

    func testSurinameIsACountryAndMonacoRadioIsNot() {
        var classifier = LiveTVLineupClassifier()
        let suriname = ServerLiveTVChannel(id: "1", name: "SU: PREMIUM+ DORPSFEEST FHD", groups: ["SU| SURINAME FHD"])
        XCTAssertEqual(classifier.placement(of: suriname), .country("SR"))
        let radio = ServerLiveTVChannel(id: "2", name: "MC: 2000S R&B", groups: ["MC| RADIO HITS"])
        if case .country(let code) = classifier.placement(of: radio) { XCTFail("MC| RADIO HITS is a package, not \(code)") }
        let serbia = ServerLiveTVChannel(id: "3", name: "SR: AGRO TV", groups: [])
        XCTAssertEqual(classifier.placement(of: serbia), .country("RS"), "the SR name prefix stays Serbia")
    }

    // MARK: Coverage

    func testCoverageCountsLinearRowsByCountryAndKeepsLoopsAndHeadersApart() {
        let rows = [
            channel("us1", "US: AMC HD", group: "US| ENTERTAINMENT"),
            channel("us2", "US: Unknown Local", group: "US| LOCAL"),
            channel("uk1", "NOW: ALIBI ᶠᴴᴰ", group: "UK| NOW TV ENTERTAINMENT ᶠᴴᴰ"),
            channel("ca1", "CA EN: CTV TORONTO HD", group: "CA| CANADA"),
            channel("loop", "24/7: SPIN CITY", group: "US| 24/7 COMEDY ᶠᴴᴰ ⁶⁰ᶠᵖˢ"),
            channel("header", "## 24/7 COMEDY ᶠᴴᴰ ⁶⁰ᶠᵖˢ ##", group: "US| 24/7 COMEDY ᶠᴴᴰ ⁶⁰ᶠᵖˢ")
        ]
        let coverage = LiveTVGuideCoverage.measure(channels: rows, stations: stations, stationsWithListings: ["AMC.us", "Alibi.uk"])
        XCTAssertEqual(coverage.kept, 5, "the header is not a channel")
        XCTAssertEqual(coverage.linear, 4)
        XCTAssertEqual(coverage.matched, 2, "CTV Toronto has a station but no listings in the window")
        XCTAssertEqual(coverage.loops, 1)
        XCTAssertEqual(coverage.byCountry["US"], .init(matched: 1, total: 2))
        XCTAssertEqual(coverage.byCountry["GB"], .init(matched: 1, total: 1))
        XCTAssertEqual(coverage.byCountry["CA"], .init(matched: 0, total: 1))
        XCTAssertEqual(
            coverage.logLine,
            "LIVE_TV event=guideCoverage kept=5 linear=4 matched=2 byCountry=CA:0/1,US:1/2,GB:1/1 loops=1 placeholders=0 radio=0 replay=0 foreign=0 sources=id:0,id-case:0,name:2,name-foreign-feed:0,iptv-org:0 channels=2/4 channelsByCountry=CA:0/1,US:1/2,GB:1/1")
    }

    /// Skipped unless `PLOZZ_COVERAGE_CHANNELS` (the lineup snapshot's `channels.jsonl`) and `PLOZZ_COVERAGE_STATIONS` (one XMLTV
    /// station id per line) are set; the report goes to `PLOZZ_COVERAGE_REPORT`. Names only: nothing here reads a URL.
    func testRealListCoverageReport() throws {
        let env = ProcessInfo.processInfo.environment
        func value(_ key: String) -> String? { env[key] ?? env["TEST_RUNNER_" + key] }
        guard let channelsPath = value("PLOZZ_COVERAGE_CHANNELS"), let stationsPath = value("PLOZZ_COVERAGE_STATIONS") else {
            throw XCTSkip("Set PLOZZ_COVERAGE_CHANNELS and PLOZZ_COVERAGE_STATIONS to measure a saved list.")
        }
        var rows: [LiveTVChannel] = []
        for line in try String(contentsOfFile: channelsPath, encoding: .utf8).split(separator: "\n") {
            guard let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = object["stableID"] as? String, let name = object["name"] as? String else { continue }
            let groups = object["groups"] as? [String] ?? []
            rows.append(LiveTVChannel(
                id: id, number: 0, name: name, category: groups.first ?? "", symbol: "tv", accent: 0, source: .iptv, tagline: "",
                guideID: object["epgID"] as? String, groups: groups))
        }
        var stations: [String: [String]] = [:]
        for id in try String(contentsOfFile: stationsPath, encoding: .utf8).split(separator: "\n") { stations[String(id)] = [] }
        let allRows = LiveTVLineupFilter.apply(
            LiveTVLineup(placeIDs: [], includesAdult: true, keepsLiveEvents: false), to: rows)
        let cut = LiveTVLineupFilter.apply(.canadaUSAndUK, to: rows)
        let kept = cut.kept
        let coverage = LiveTVGuideCoverage.measure(channels: kept, stations: stations)
        var report = [coverage.logLine, "placeholdersDroppedAtCut\t\(cut.summary.placeholders)\tread\t\(rows.count)\tkept\t\(kept.count)",
                      "placeholdersWholeList\t\(allRows.summary.placeholders)"]
        var classifier = LiveTVLineupClassifier()
        for channel in coverage.unmatched {
            guard case .country(let code) = classifier.placement(of: channel), code == "US" || code == "GB" else { continue }
            report.append("unmatched\t\(code)\t\(channel.name)\t\(channel.guideID ?? "-")")
        }
        if let out = value("PLOZZ_COVERAGE_REPORT") { try report.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8) }
        XCTAssertGreaterThan(coverage.linear, 0)
    }

    // MARK: Placeholders

    private func serverRow(_ id: String, _ name: String, group: String) -> ServerLiveTVChannel {
        ServerLiveTVChannel(id: id, name: name, groups: [group])
    }

    func testPlaceholdersAreDroppedAtTheLineupCut() {
        let rows = [
            serverRow("real", "US: AMC HD", group: "US| ENTERTAINMENT"),
            serverRow("disney", "## DISNEY+ ORIGINAL ᶠᴴᴰ ⁶⁰ᶠᵖˢ ##", group: "US| DISNEY+ NETWORK ᶠᴴᴰ ⁶⁰ᶠᵖˢ"),
            serverRow("spectrum", "## SPECTRUM NETWORK ᶠᴴᴰ ⁶⁰ᶠᵖˢ ##", group: "US| SPECTRUM NETWORK ᶠᴴᴰ ⁶⁰ᶠᵖˢ"),
            serverRow("paramount", "## PARAMOUNT+ ORIGINAL ᶠᴴᴰ ⁶⁰ᶠᵖˢ ##", group: "US| PARAMOUNT+ ORIGINAL ᶠᴴᴰ ⁶⁰ᶠᵖˢ"),
            serverRow("header", "##### CANADA NEWS ENGLISH #####", group: "CA| NEWS TV EN"),
            serverRow("idle", "- NO EVENT STREAMING - | 8K EXCLUSIVE | ARG: FANATIZ PPV 10", group: "US| FANATIZ PPV"),
            serverRow("ended", "(A 001) | Old Game (2020-01-02 19:00:00)", group: "US| VICTORY+ PPV"),
            serverRow("loop", "24/7: SPIN CITY", group: "US| 24/7 COMEDY ᶠᴴᴰ ⁶⁰ᶠᵖˢ")
        ]
        let result = LiveTVLineupFilter.apply(.canadaUSAndUK, to: rows)
        XCTAssertEqual(result.kept.map(\.id), ["real", "loop"])
        XCTAssertEqual(result.summary.placeholders, 6)
        XCTAssertEqual(result.inventory.total, 2, "placeholders are in no count")
        XCTAssertEqual(result.inventory.codeCounts["US"], 2)
    }

    func testAnUpcomingOrLiveEventSlotIsNotAPlaceholder() {
        let soon = DateFormatter()
        soon.locale = Locale(identifier: "en_US_POSIX")
        soon.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let stamp = soon.string(from: Date().addingTimeInterval(3_600))
        let rows = [serverRow("soon", "(A 001) | Soon Game (\(stamp))", group: "US| VICTORY+ PPV")]
        XCTAssertEqual(LiveTVLineupFilter.apply(.canadaUSAndUK, to: rows).kept.map(\.id), ["soon"])
    }

    func testPlaceholdersAreNeverInTheCatalogEvenWhenFavouritedOrInEvents() {
        let model = LiveTVModel(channels: [
            channel("real", "US: AMC HD", group: "US| ENTERTAINMENT"),
            channel("disney", "## DISNEY+ ORIGINAL ᶠᴴᴰ ⁶⁰ᶠᵖˢ ##", group: "US| DISNEY+ NETWORK ᶠᴴᴰ ⁶⁰ᶠᵖˢ"),
            channel("idle", "- NO EVENT STREAMING - | 8K EXCLUSIVE | ARG: FANATIZ PPV 10", group: "AR| FANATIZ EVENTS PPV"),
            channel("ended", "(A 001) | Old Game (2020-01-02 19:00:00)", group: "US| VICTORY+ PPV")
        ])
        XCTAssertEqual(model.channels.map(\.id), ["real"])
        XCTAssertEqual(model.browseSummary.totalCount, 1)
        model.category = LiveTVEventSlotClassifier.filterName
        XCTAssertTrue(model.visibleChannels.isEmpty)
        XCTAssertEqual(model.activeEventCount, 0)
        model.category = nil
        XCTAssertEqual(model.guideChannels.count, 1)
        model.query = "disney"
        XCTAssertTrue(model.visibleChannels.isEmpty)
    }

    func testGroupBrandPrefixFallsBackToBareChannelNameWhileKeepingFullNameFirst() {
        let guide: [String: [String]] = [
            "Bravo.us@East": ["Bravo USA - Eastern Feed"],
            "Bravo.us@West": ["Bravo USA - Pacific Feed"],
            "CNBC.us@SD": ["CNBC USA HD"],
            "NBCNewsNow.us@SD": ["NBC News NOW"]
        ]
        let matcher = LiveTVGuideMatcher()
        let rows = [
            channel("bravo-e", "US: NBC BRAVO (EAST) (H) ᴿᴬᵂ", group: "US| NBC ᶠᴴᴰ ⁶⁰ᶠᵖˢ"),
            channel("bravo-w", "US: NBC BRAVO (WEST) (H) ᴿᴬᵂ", group: "US| NBC ᶠᴴᴰ ⁶⁰ᶠᵖˢ"),
            channel("cnbc", "US: NBC CNBC ᶠᴴᴰ", group: "US| NBC ᶠᴴᴰ ⁶⁰ᶠᵖˢ"),
            channel("nbcnow", "US: NBC NEWS NOW ᶠᴴᴰ", group: "US| NBC ᶠᴴᴰ ⁶⁰ᶠᵖˢ")
        ]
        let matched = matcher.matching(channels: rows, guideChannels: guide, trustsGuideIDs: true)
        XCTAssertEqual(matched.assignments["bravo-e"]?.guideChannelID, "Bravo.us@East")
        XCTAssertEqual(matched.assignments["bravo-w"]?.guideChannelID, "Bravo.us@West")
        XCTAssertEqual(matched.assignments["cnbc"]?.guideChannelID, "CNBC.us@SD")
        XCTAssertEqual(matched.assignments["nbcnow"]?.guideChannelID, "NBCNewsNow.us@SD")
    }

    func testCountryPrefixed247RowIsClassifiedAsShowLoopNotLinear() {
        XCTAssertEqual(LiveTVChannelKind.showLoopTitle(name: "US: 24/7 CHEERS HD", groups: ["US| MOVIES ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]), "CHEERS")
        XCTAssertEqual(LiveTVChannelKind.showLoopTitle(name: "US: 24/7 THE F.B.I. 4K", groups: ["US| MOVIES ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]), "THE F.B.I.")
        XCTAssertNil(LiveTVChannelKind.showLoopTitle(name: "US: HEADLINES 24/7 ᴿᴬᵂ", groups: ["US| NEWS ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]))
    }

    func testUKPlusOneAndRegionalAtFeedsResolveWithoutPollutingBaseStation() {
        let guide: [String: [String]] = [
            "E4.uk@SD": ["E4"],
            "E4.uk@Plus1": ["E4+1"],
            "Channel4.uk@UK": ["Channel 4"],
            "Channel4.uk@UKPlus1": ["Channel 4+1"],
            "DiscoveryChannel.uk@UK": ["Discovery"],
            "DiscoveryChannel.uk@UKPlus1": ["Discovery+1"],
            "BBCOne.uk@SouthWest": ["BBC ONE S West"],
            "BBCOne.uk@London": ["BBC ONE Lon"],
            "ITV1.uk@TyneTees": ["ITV1"],
            "ITV1.uk@London": ["ITV1"],
            "UAlibi.uk@Plus1": ["U&Alibi+1"],
            "NickJr.uk@Plus1": ["Nick Jr+1"]
        ]
        let matcher = LiveTVGuideMatcher()
        let rows = [
            channel("e4", "UK: E4 ᶠᴴᴰ ◉", group: "UK| GENERAL"),
            channel("e4p1", "UK: E4 +1 ᶠᴴᴰ ◉", group: "UK| GENERAL"),
            channel("ch4p1", "UK: CHANNEL 4 +1 ᶠᴴᴰ ◉", group: "UK| GENERAL"),
            channel("discp1", "UK: DISCOVERY +1 ᶠᴴᴰ ◉", group: "UK| DOCUMENTARY"),
            channel("bbcsw", "UK: BBC ONE SOUTH WEST ᶠᴴᴰ ◉", group: "UK| GENERAL"),
            channel("itvtt", "UK: ITV 1 TYNE TEES ◉", group: "UK| GENERAL"),
            channel("itvlon", "UK: ITV LONDON FHD ◉", group: "UK| GENERAL"),
            channel("alibip1", "UK: ALIBI +1 ᶠᴴᴰ ◉", group: "UK| GENERAL"),
            channel("nickjrp1", "UK: NICK JUNIOR +1", group: "UK| KIDS")
        ]
        let matched = matcher.matching(channels: rows, guideChannels: guide, trustsGuideIDs: true)
        XCTAssertEqual(matched.assignments["e4"]?.guideChannelID, "E4.uk@SD")
        XCTAssertEqual(matched.assignments["e4p1"]?.guideChannelID, "E4.uk@Plus1")
        XCTAssertEqual(matched.assignments["ch4p1"]?.guideChannelID, "Channel4.uk@UKPlus1")
        XCTAssertEqual(matched.assignments["discp1"]?.guideChannelID, "DiscoveryChannel.uk@UKPlus1")
        XCTAssertEqual(matched.assignments["bbcsw"]?.guideChannelID, "BBCOne.uk@SouthWest")
        XCTAssertEqual(matched.assignments["itvtt"]?.guideChannelID, "ITV1.uk@TyneTees")
        XCTAssertEqual(matched.assignments["itvlon"]?.guideChannelID, "ITV1.uk@London")
        XCTAssertEqual(matched.assignments["alibip1"]?.guideChannelID, "UAlibi.uk@Plus1")
        XCTAssertEqual(matched.assignments["nickjrp1"]?.guideChannelID, "NickJr.uk@Plus1")
    }

    func testTopTenGlobalMatcherAndClassifierRules() {
        let guide: [String: [String]] = [
            "GolfPlus.fr": ["Golf+"],
            "GolfChannel.fr": ["Golf Channel"],
            "CanalPlus.fr": ["Canal+"],
            "tv3.dk": ["TV3"],
            "tv3plus.dk": ["TV3+"],
            "tv2ostjylland.dk": ["TV2 Ostjylland"],
            "dk4.dk": ["DK 4"],
            "TrtSporYildiz.tr": ["TRT Spor Yildiz"],
            "SportsTV.tr": ["Sports TV"],
            "skydocumentarieshd.de": ["Sky Documentaries"],
            "Kabel1.de": ["Kabel Eins"],
            "KabelEinsDoku.de": ["Kabel 1 Doku"],
            "FilmAksion.al": ["AL: FILM AKSION"],
            "filmaksion.al": ["SAT: FILM AKSION ᶠᴴᴰ"],
            "euronews.al": ["Euronews"],
            "100nltv.nl": ["100% NL TV"],
            "NatGeoWild.nl": ["Nat Geo Wild"],
            "InvestigationDiscovery.nl": ["Investigation Discovery"],
            "RaiNews.it": ["Rai News 24"],
            "Italia2.it": ["Italia 2"],
            "tv4sportlive2.se": ["TV4 Sport Live 2"]
        ]
        let matcher = LiveTVGuideMatcher()
        let rows = [
            channel("golfplus", "FR: GOLF+ 4K", group: "FR| SPORT FHD"),
            channel("canalplus", "FR: CANAL+ 4K", group: "FR| CINÉMA FHD"),
            channel("tv3plus", "GOLD: TV3+ ᶠᴴᴰ", group: "DK| DENMARK ᴳᴼᴸᴰ ᶠᴴᴰ"),
            channel("tv2ost", "GOLD: TV2 (ØSTJYLLAND) ᶠᴴᴰ", group: "DK| DENMARK ᴳᴼᴸᴰ ᶠᴴᴰ"),
            channel("dk4", "DK: DK 4 ᶠᴴᴰ ⱽᴵᴾ", group: "DK| DENMARK ᶠᴴᴰ ⱽᴵᴾ"),
            channel("yildiz", "TR VIP: TRT SPOR YıLDıZ 4K+", group: "TR| SPOR KANALLARI VIP"),
            channel("tabii", "TR: TABII SPORT ᶠᴴᴰ", group: "TR| TABII SPOR ᶠᴴᴰ"),
            channel("skydoc", "DE: SKY DOCUMENTARIES HD (1080P)", group: "DE| DOCUMENTARY"),
            channel("kabel", "JOYN: KABEL EINS ᶠᴴᴰ", group: "DE| JOYN ᶠᴴᴰ"),
            channel("kabeldoku", "DE: KABEL 1 DOKU HD", group: "DE| DOCUMENTARY", guideID: "KabelEinsDoku.de"),
            channel("filmaksion", "AL-VIP: FILM AKSION ᶠᴴᴰ", group: "AL| ALBANIA ᶠᴴᴰ ⱽᴵᴾ"),
            channel("euroal", "AL-VIP: EURO NEWS ALBANIA ᶠᴴᴰ", group: "AL| ALBANIA ᶠᴴᴰ ⱽᴵᴾ"),
            channel("nl100", "T2: 100% NL ᶠᴴᴰ", group: "NL| TELE2 VERMAAK ᶠᴴᴰ ᴳᴼᴸᴰ"),
            channel("ngw", "PLAY+: NATIONAL GEOGRAPHIC WILD ᶠᴴᴰ", group: "NL| CANAL+ VERMAAK ᶠᴴᴰ"),
            channel("idnl", "NL: ID ᶠᴴᴰ ◉", group: "NL| DOCUMENTAIRE FHD"),
            channel("rainews", "IT: RAI NEWS 24 HD", group: "IT| GENERALE FHD", guideID: "RaiNews.it"),
            channel("italia2", "IT: ITALIA 2 [NOT 24/7]", group: "IT| REGIONALI FHD"),
            channel("tv4live2", "SE: TV4 Live 2 ᶠᴴᴰ ⁵⁰ᶠᵖˢ", group: "SE| SWEDEN ᶠᴴᴰ", guideID: "tv4sportlive2.se")
        ]
        let matched = matcher.matching(channels: rows, guideChannels: guide, trustsGuideIDs: true)
        XCTAssertEqual(matched.assignments["golfplus"]?.guideChannelID, "GolfPlus.fr")
        XCTAssertEqual(matched.assignments["canalplus"]?.guideChannelID, "CanalPlus.fr")
        XCTAssertEqual(matched.assignments["tv3plus"]?.guideChannelID, "tv3plus.dk")
        XCTAssertEqual(matched.assignments["tv2ost"]?.guideChannelID, "tv2ostjylland.dk")
        XCTAssertEqual(matched.assignments["dk4"]?.guideChannelID, "dk4.dk")
        XCTAssertEqual(matched.assignments["yildiz"]?.guideChannelID, "TrtSporYildiz.tr")
        XCTAssertNil(matched.assignments["tabii"], "Generic single-word remainder must not falsely match SportsTV.tr")
        XCTAssertEqual(matched.assignments["skydoc"]?.guideChannelID, "skydocumentarieshd.de")
        XCTAssertEqual(matched.assignments["kabel"]?.guideChannelID, "Kabel1.de")
        XCTAssertEqual(matched.assignments["kabeldoku"]?.guideChannelID, "KabelEinsDoku.de")
        XCTAssertNotNil(matched.channelsByGuideID["FilmAksion.al"])
        XCTAssertNotNil(matched.channelsByGuideID["filmaksion.al"], "Case-duplicate spelling must also be attached")
        XCTAssertEqual(matched.assignments["euroal"]?.guideChannelID, "euronews.al")
        XCTAssertEqual(matched.assignments["nl100"]?.guideChannelID, "100nltv.nl")
        XCTAssertEqual(matched.assignments["ngw"]?.guideChannelID, "NatGeoWild.nl")
        XCTAssertEqual(matched.assignments["idnl"]?.guideChannelID, "InvestigationDiscovery.nl")
        XCTAssertEqual(matched.assignments["rainews"]?.guideChannelID, "RaiNews.it")
        XCTAssertEqual(matched.assignments["italia2"]?.guideChannelID, "Italia2.it")
        XCTAssertEqual(matched.assignments["tv4live2"]?.guideChannelID, "tv4sportlive2.se")

        // Negative time-shifts, 24/7 + PPV precedence, group-aware radio + TV-brand exemption, ONDEMAND, (MX) PPV service
        XCTAssertTrue(LiveTVGuideStationIndex.isTimeShifted("MX: LAS ESTRELLAS -1 HORA"))
        XCTAssertTrue(LiveTVGuideStationIndex.isTimeShifted("VIP: CANAL 9 DELAY -3HRS HD (TOLUCA)"))
        XCTAssertEqual(LiveTVChannelKind.classify(name: "DE: BOX ACTION 4K", groups: ["DE| 24/7 CINEMA PPV FHD"]), .showLoop)
        XCTAssertEqual(LiveTVChannelKind.classify(name: "NL: BAANTJER ᶠᴴᴰ", groups: ["NL| NETFLIX 24/7 ᶠᴴᴰ"]), .showLoop)
        XCTAssertEqual(LiveTVChannelKind.classify(name: "TR: Joy Türk Akustik", groups: ["TR| RADIO MUZIK"]), .radio)
        XCTAssertEqual(LiveTVChannelKind.classify(name: "DE: RADIO BREMEN TV", groups: ["DE| GENERAL FHD"]), .linear)
        XCTAssertEqual(LiveTVChannelKind.classify(name: "VIP: RADIO Y TV DE OAXACA (OAXACA)", groups: ["MX| MEXICO ᶠᴴᴰ ⱽᴵᴾ"]), .linear)
        XCTAssertEqual(LiveTVChannelKind.classify(name: "IT: RADIO KISS KISS TV HD", groups: ["IT| REGIONALI FHD"]), .linear)
        XCTAssertTrue(LiveTVChannelKind.isReplaySlot(name: "SE: MARVEL ACTION 4K", groups: ["SE| ONDEMAND ᶠᴴᴰ"], hasGuideID: false))
        XCTAssertEqual(LiveTVEventSlotClassifier.service(in: "(MX) (Dazn 001) | Nicolson vs. Turner (2026-04-29 03:00:00)"), "Dazn 001")
    }
}

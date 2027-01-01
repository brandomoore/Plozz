import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// Region parsing: names in the formats playlists use. The four Canadian Halifax feeds are Halifax; the football event naming FC Halifax Town is not a region.
final class LiveTVRegionTagTests: XCTestCase {
    private func row(_ id: String, _ name: String, _ group: String) -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: 0, name: name, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "", groups: [group])
    }

    func testRegionNameNormalizationForASCIIAndUnicode() {
        let cases: [(String, String)] = [
            ("ca en: \tcbc Halifax  hd\n", "CBC HALIFAX HD"),
            ("\n CBC\tHalifax \r HD ", "CBC HALIFAX HD"),
            ("US: FOX (WNYW) NEW YORK 1080P", "FOX (WNYW) NEW YORK 1080P"),
            ("LONG PROVIDER: CBC HALIFAX", "LONG PROVIDER: CBC HALIFAX"),
            ("CA FR: ICI TÉLÉ MONTRÉAL ᴴᴰ", "ICI TELE MONTREAL HD"),
            ("PL: TVP Łódź ᴴᴰ", "TVP LODZ HD"),
            ("CA: CBC\u{00A0}HALIFAX", "CBC HALIFAX"),
            ("", "")
        ]
        for (name, expected) in cases {
            XCTAssertEqual(LiveTVRegionParser.body(of: name), expected, name)
        }
    }

    func testRegionPrecheckKeepsGluedAndCompoundPlaces() {
        XCTAssertEqual(LiveTVRegionParser.places(inRawName: "CA: CBC MONTREALHD"), ["Montréal"])
        XCTAssertEqual(LiveTVRegionParser.places(inRawName: "ICI TELE OTTAWA-GATINEAU HD"), ["Ottawa", "Gatineau"])
        XCTAssertEqual(LiveTVRegionParser.places(inRawName: "FRANCE 3 BRETAGNE", country: "FR"), ["Bretagne"])
        XCTAssertTrue(LiveTVRegionParser.places(inRawName: "CHANNEL 123 HD").isEmpty)
        XCTAssertTrue(LiveTVRegionParser.places(inRawName: "UNKNOWN CHANNEL", country: "FR").isEmpty)
        XCTAssertTrue(LiveTVRegionParser.places(inRawName: "").isEmpty)
    }

    func testHalifaxCorpus() {
        let rows: [(channel: LiveTVChannel, expected: String?)] = [
            (row("cbc", "CA EN: CBC HALIFAX HD", "CA| KIDS TV EN"), "Halifax"),
            (row("ctv", "CA EN: CTV HALIFAX", "CA| ENTERTAINMENT EN"), "Halifax"),
            (row("global", "CA EN: GLOBAL HALIFAX SD", "CA| ENTERTAINMENT EN"), "Halifax"),
            (row("news", "CA EN: GLOBAL NEWS HALIFAX HD", "CA| NEWS TV EN"), "Halifax"),
            (row("event", "National League 4 | Kidderminster vs FC Halifax Town // UK Sat 14 Nov 3:00pm // ET Sat 14 Nov 10:00am",
                 "UK| NATIONAL LEAGUE PPV"), nil)
        ]
        for (channel, expected) in rows {
            XCTAssertEqual(LiveTVChannelRegion.region(for: channel), expected, channel.name)
        }
        XCTAssertEqual(rows.compactMap { LiveTVChannelRegion.region(for: $0.channel) }.filter { $0 == "Halifax" }.count, 4)
    }

    func testProviderNamesNameTheirPlaceWhateverTheSpelling() {
        let cases: [(String, String, String?)] = [
            ("CA EN: CBC MONTREALHD", "CA| ENTERTAINMENT EN", "Montréal"),
            ("CA: CBC REGINA(HD)", "CA| ENTERTAINMENT EN", "Regina"),
            ("CA FR: ICI TELE OTTAWA-GATINEAU FHD", "CA| ENTERTAINMENT FR", "Ottawa-Gatineau"),
            ("CA EN: CTV NEWS CHANNEL", "CA| NEWS TV EN", nil),
            ("CA EN: CBC NEWS NETWORK", "CA| NEWS TV EN", nil)
        ]
        for (name, group, expected) in cases {
            XCTAssertEqual(LiveTVChannelRegion.region(for: row(name, name, group)), expected, name)
        }
    }

    // MARK: Every format

    /// Every built row (`LiveTVRegionRows`) reads exactly the place it was built from; national rows, games, shows and films read none.
    func testEveryNameFormatReadsItsPlaceAndNothingElse() {
        var failures: [String] = []
        for entry in LiveTVRegionRows.all {
            let got = LiveTVChannelRegion.places(for: row(entry.name, entry.name, entry.group))
            if got != entry.expected { failures.append("\(entry.name) [\(entry.group)] expected \(entry.expected) got \(got)") }
        }
        XCTAssertGreaterThan(LiveTVRegionRows.all.filter { !$0.expected.isEmpty }.count, 1_500)
        XCTAssertGreaterThan(LiveTVRegionRows.all.filter(\.expected.isEmpty).count, 100)
        XCTAssertEqual(failures.count, 0, "\(failures.count) of \(LiveTVRegionRows.all.count) rows\n" + failures.prefix(60).joined(separator: "\n"))
    }

    /// Misspelled places and names that can be read two ways are printed, not asserted: how they should count is undecided.
    func testMisspelledAndAmbiguousNamesAreReported() {
        let rows: [(name: String, group: String, place: String)] = [
            ("CA EN: GLOBAL CALARY NEWS", "CA| STATIONS EN", "Calgary"), ("US: CBS 10 COLUMBHD", "US| LOCAL STATIONS", "Columbus"),
            ("US: FOX NET [BINGHAMPTON]", "US| LOCAL STATIONS", "Binghamton"), ("CA: TVA HULL FHD", "CA| STATIONS FR", "Hull|Gatineau"),
            ("TV: MACON, GA WMGT NBC 41 A3 HD LOS ANGELES ᶜᶦᵗʸ ᴿᴬᵂ", "US| TV ᶠᴴᴰ", "Macon|Los Angeles"),
            ("US: ABC (KOMO) SEATTLE WASHINGTON", "US| LOCAL STATIONS", "Seattle"),
            ("US: FOX SPORTS FLORIDA FHD", "US| SPORT ᶠᴴᴰ", "Florida"), ("US: CBS 8 MONROEÂ€“EL DORADO FHD", "US| LOCAL STATIONS", "Monroe|El Dorado")
        ]
        let reads = rows.map { entry in
            "\(entry.name): \(LiveTVChannelRegion.places(for: row(entry.name, entry.name, entry.group)).joined(separator: "|")) (intended \(entry.place))"
        }
        print("REGION-REPORT misspelled/ambiguous:\n" + reads.joined(separator: "\n"))
        XCTAssertEqual(reads.count, rows.count)
    }
}

/// The label under a shared network logo is decided once per lineup by the model.
@MainActor
final class LiveTVRegionLabelModelTests: XCTestCase {
    private func row(_ id: String, _ name: String, _ group: String) -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: 0, name: name, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "", groups: [group])
    }

    func testOnlyRegionalChannelsOfASharedLogoGetTheirPlace() async throws {
        let channels = [
            row("a", "CA EN: CBC CALGARY HD", "CA| ENTERTAINMENT EN"),
            row("b", "CA EN: CBC HALIFAX HD", "CA| ENTERTAINMENT EN"),
            row("c", "CA EN: CBC NEWS NETWORK", "CA| NEWS TV EN"),
            row("d", "CA EN: CTV CALGARY", "CA| ENTERTAINMENT EN"),
            row("e", "US: ABC (WSET) LYNCHBURG VA", "US| ABC")
        ]
        let model = LiveTVModel(channels: channels)
        let override = URL(string: "https://logos.example.test/cbc.png")!
        let other = URL(string: "https://logos.example.test/ctv.png")!
        model.setLogoURLs([
            LiveTVChannelLogoKey(channel: channels[0]): override, LiveTVChannelLogoKey(channel: channels[1]): override,
            LiveTVChannelLogoKey(channel: channels[2]): override, LiveTVChannelLogoKey(channel: channels[3]): other,
            LiveTVChannelLogoKey(channel: channels[4]): other
        ])
        // The counts are computed in the background once the logos settle; a row reads them in O(1).
        for _ in 0..<200 where model.regionLabel(for: channels[0]) == nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(model.regionLabel(for: channels[0]), "Calgary")
        XCTAssertEqual(model.regionLabel(for: channels[1]), "Halifax")
        XCTAssertNil(model.regionLabel(for: channels[2]), "a national row has no region")
        XCTAssertEqual(model.regionLabel(for: channels[3]), "Calgary", "shared by two regional rows")
        XCTAssertEqual(model.regionLabel(for: channels[4]), "Lynchburg")
    }

    func testALogoOfOneRegionalChannelAndAChannelWithoutALogoShowNoLabel() {
        let channels = [row("a", "CA EN: CBC CALGARY HD", "CA| ENTERTAINMENT EN"), row("b", "CA EN: CBC HALIFAX HD", "CA| ENTERTAINMENT EN")]
        let model = LiveTVModel(channels: channels)
        model.setLogoURLs([LiveTVChannelLogoKey(channel: channels[0]): URL(string: "https://logos.example.test/one.png")!])
        XCTAssertNil(model.regionLabel(for: channels[0]), "alone with its logo")
        XCTAssertNil(model.regionLabel(for: channels[1]), "no logo drawn: the name is drawn")
    }
}

/// Region tags for Smart Guides: the canonical places of the region parser, offered only when the lineup carries them.
@MainActor
final class LiveTVRegionFilterTagTests: XCTestCase {
    private func row(_ id: String, _ name: String, _ group: String) -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: 0, name: name, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "", groups: [group])
    }

    private func tagID(_ place: String) -> String { LiveTVFilterTagCatalog.regionTagID(place) }

    func testARegionalRowCarriesItsPlaceTagAndNationalRowsCarryNone() {
        let halifax = Set(LiveTVChannelTagIndex.storedTagIDs(of: row("a", "CA EN: CBC HALIFAX HD", "CA| ENTERTAINMENT EN")))
        XCTAssertTrue(halifax.contains(tagID("Halifax")))
        XCTAssertEqual(halifax.filter { $0.hasPrefix("region-") }.count, 1)
        let national = Set(LiveTVChannelTagIndex.storedTagIDs(of: row("b", "CA EN: CBC NEWS NETWORK", "CA| NEWS TV EN")))
        XCTAssertTrue(national.filter { $0.hasPrefix("region-") }.isEmpty)
        let both = Set(LiveTVChannelTagIndex.storedTagIDs(of: row("c", "CA FR: ICI TELE OTTAWA-GATINEAU", "CA| ENTERTAINMENT FR")))
        let places = LiveTVChannelRegion.places(for: row("c", "CA FR: ICI TELE OTTAWA-GATINEAU", "CA| ENTERTAINMENT FR"))
        XCTAssertFalse(places.isEmpty)
        XCTAssertTrue(both.isSuperset(of: places.map(tagID)), "one tag per place of the row")
    }

    func testEventsAndShowLoopsCarryNoRegionTag() {
        let event = Set(LiveTVChannelTagIndex.storedTagIDs(of: row("d", "US: NHL 01: Calgary Flames vs Halifax Mooseheads", "US| NHL")))
        XCTAssertTrue(event.filter { $0.hasPrefix("region-") }.isEmpty)
    }

    private func regionTitles(_ model: LiveTVModel, selected: [String] = []) -> [String: Int] {
        let section = model.filterTagSections(selectedTagIDs: selected).first { $0.id == LiveTVFilterTag.Section.region.rawValue }
        return Dictionary(uniqueKeysWithValues: (section?.tags ?? []).map { ($0.tag.title, $0.count) })
    }

    private var northAmericaModel: LiveTVModel {
        LiveTVModel(channels: [
            row("a", "CA EN: CBC HALIFAX HD", "CA| ENTERTAINMENT EN"), row("b", "CA EN: CTV HALIFAX", "CA| ENTERTAINMENT EN"),
            row("c", "CA EN: CBC CALGARY HD", "CA| ENTERTAINMENT EN"), row("d", "CA EN: CBC NEWS NETWORK", "CA| NEWS TV EN"),
            row("e", "CA EN: CTV MONCTON", "CA| ENTERTAINMENT EN"),
            row("f", "US EN: ABC ABILENE HD", "US| GENERAL EN"), row("g", "US EN: NBC AKRON", "US| GENERAL EN")
        ])
    }

    func testNoRegionSectionUntilACountryIsPicked() {
        XCTAssertTrue(regionTitles(northAmericaModel).isEmpty)
        XCTAssertTrue(regionTitles(northAmericaModel, selected: ["news", "sports"]).isEmpty, "non-country tags do not open it")
    }

    func testRegionsFollowThePickedCountries() {
        let model = northAmericaModel
        let canada = regionTitles(model, selected: ["canada"])
        XCTAssertEqual(canada["Halifax"], 2)
        XCTAssertEqual(canada["Calgary"], 1)
        XCTAssertNotNil(canada["Moncton"])
        XCTAssertNil(canada["Abilene"])
        XCTAssertNil(canada["Akron"])
        let us = regionTitles(model, selected: ["united-states"])
        XCTAssertNotNil(us["Abilene"])
        XCTAssertNotNil(us["Akron"])
        XCTAssertNil(us["Calgary"])
        XCTAssertNil(us["Halifax"])
        XCTAssertNil(us["Toronto"], "no channel of the lineup carries it")
        let both = regionTitles(model, selected: ["canada", "united-states"])
        XCTAssertEqual(Set(both.keys), ["Halifax", "Calgary", "Moncton", "Abilene", "Akron"])
    }

    func testASelectedRegionStaysOfferedWhenItsCountryIsNotPicked() {
        let model = northAmericaModel
        let kept = regionTitles(model, selected: ["united-states", LiveTVFilterTagCatalog.regionTagID("Halifax")])
        XCTAssertNotNil(kept["Halifax"], "a picked region is never dropped")
        XCTAssertNil(kept["Calgary"])
        XCTAssertNotNil(kept["Abilene"])
        XCTAssertEqual(Set(regionTitles(model, selected: [LiveTVFilterTagCatalog.regionTagID("Halifax")]).keys), ["Halifax"],
                       "with no country only the picked region shows")
        XCTAssertEqual(regionTitles(model, selected: [LiveTVFilterTagCatalog.regionTagID("Toronto")])["Toronto"], 0,
                       "even a region the lineup no longer carries")
    }

    func testRegionScopeIsPureOverTheCarriedPlaces() {
        let carried = ["Calgary", "Abilene", "Halifax"].map { LiveTVFilterTagCatalog.regionTagID($0) }
            .compactMap(LiveTVFilterTagCatalog.tag(id:))
        let carriedByCountry = ["canada": Set([LiveTVFilterTagCatalog.regionTagID("Calgary"), LiveTVFilterTagCatalog.regionTagID("Halifax")]),
                                "united-states": Set([LiveTVFilterTagCatalog.regionTagID("Abilene")])]
        func offered(_ selected: [String]) -> [String] {
            LiveTVRegionTagScope.offeredRegionTags(carriedRegionTags: carried, selectedTagIDs: selected) { carriedByCountry[$0] ?? [] }.map(\.title)
        }
        XCTAssertEqual(offered([]), [])
        XCTAssertEqual(Set(offered(["canada"])), ["Calgary", "Halifax"])
        XCTAssertEqual(offered(["united-states"]), ["Abilene"])
        XCTAssertEqual(Set(offered(["canada", "united-states"])), ["Calgary", "Halifax", "Abilene"])
    }

    func testCatalogHasNoDuplicateRegionIDsAndKeepsEarlierTagsFirst() {
        let regional = LiveTVFilterTagCatalog.tags(in: .region)
        XCTAssertGreaterThan(regional.count, 900)
        XCTAssertEqual(Set(regional.map(\.id)).count, regional.count)
        XCTAssertEqual(LiveTVFilterTagCatalog.all.prefix(while: { $0.section != .region }).count, LiveTVFilterTagCatalog.all.firstIndex { $0.section == .region })
        XCTAssertEqual(LiveTVFilterTagCatalog.tag(id: "united-kingdom")?.section, .countryRegion)
    }

    /// Every Canadian city represented in provider feeds generates its canonical region tag under Canada,
    /// while feed directions (`East`, `West`, `Pacific`), national networks and US cities are excluded.
    func testCanadianProviderCitiesGenerateAllExpectedRegionTags() {
        let cityRows: [(name: String, group: String, expectedPlaces: [String])] = [
            ("CA EN: CTV2 BARRIE HD", "CA| ENTERTAINMENT EN", ["Barrie"]),
            ("CA EN: CBC CALGARY HD", "CA| ENTERTAINMENT EN", ["Calgary"]),
            ("CA: CBC CHARLOTTETOWN (HD)", "CA| ENTERTAINMENT EN", ["Charlottetown"]),
            ("CA EN: CBC EDMONTON HD", "CA| KIDS TV EN", ["Edmonton"]),
            ("CA: CBC FREDERICTON (HD)", "CA| ENTERTAINMENT EN", ["Fredericton"]),
            ("CA EN: CBC HALIFAX HD", "CA| ENTERTAINMENT EN", ["Halifax"]),
            ("CA: TVA HULL HD", "CA| CANADA ᶠᴴᴰ ⁶⁰ᶠᵖˢ", ["Hull"]),
            ("CA EN: GLOBAL NEWS KINGSTON HD", "CA| NEWS TV EN", ["Kingston"]),
            ("CA EN: CTV KITCHENER HD", "CA| ENTERTAINMENT EN", ["Kitchener"]),
            ("CA: CTV LETHBRIDGE", "CA| CANADA ᶠᴴᴰ ⁶⁰ᶠᵖˢ", ["Lethbridge"]),
            ("CA: CTV2 LONDON HD(R)", "CA| ENTERTAINMENT EN", ["London"]),
            ("CA FR: ICI RADIO CANADA TELE MONCTON FHD", "CA| DOCUMENTARY TV FR", ["Moncton"]),
            ("CA EN: CBC MONTREALHD", "CA| ENTERTAINMENT EN", ["Montréal"]),
            ("CA FR: ICI TELE OTTAWA-GATINEAU FHD", "CA| ENTERTAINMENT FR", ["Ottawa", "Gatineau"]),
            ("CA EN: GLOBAL NEWS PETERBOROUGH FHD", "CA| NEWS TV EN", ["Peterborough"]),
            ("CA FR: V QUEBEC CITY HD", "CA| ENTERTAINMENT FR", ["Québec"]),
            ("CA: CBC REGINA(HD)", "CA| ENTERTAINMENT EN", ["Regina"]),
            ("CA FR: ICI TELE SAGUENAY HD", "CA| ENTERTAINMENT FR", ["Saguenay"]),
            ("CA: CTV SASKATOON SASKATCHEWAN FHD", "CA| CANADA ᶠᴴᴰ ⁶⁰ᶠᵖˢ", ["Saskatoon"]),
            ("CA FR: V SHERBROOKE", "CA| ENTERTAINMENT FR", ["Sherbrooke"]),
            ("CA: CBC ST JOHN'S (HD)", "CA| ENTERTAINMENT EN", ["St. John's"]),
            ("CA: CTV Sudbury HD", "CA| CANADA ᶠᴴᴰ ⁶⁰ᶠᵖˢ", ["Sudbury"]),
            ("CA: CTV Timmins FHD", "CA| CANADA ᶠᴴᴰ ⁶⁰ᶠᵖˢ", ["Timmins"]),
            ("CA EN: CITY NEWS TORONTO ON HD", "CA| NEWS TV EN", ["Toronto"]),
            ("CA EN: CBC VANCOUVER HD", "CA| ENTERTAINMENT EN", ["Vancouver"]),
            ("CA EN: CBC WINDSOR NEWS HD", "CA| NEWS TV EN", ["Windsor"]),
            ("CA EN: CBC WINNIPEG HD", "CA| ENTERTAINMENT EN", ["Winnipeg"]),
            ("CA EN: CBC YELLOWKNIFE", "CA| ENTERTAINMENT EN", ["Yellowknife"])
        ]
        let nonRegionRows: [(name: String, group: String)] = [
            ("CA EN: CBC NEWS NETWORK HD", "CA| NEWS TV EN"),
            ("CA EN: CTV NEWS CHANNEL HD", "CA| NEWS TV EN"),
            ("CA FR: TELE QUEBEC", "CA| ENTERTAINMENT FR"),
            ("CA FR: TV 5 QUÉBEC HD", "CA| ENTERTAINMENT FR"),
            ("CA EN: YTV EAST HD", "CA| KIDS TV EN"),
            ("CA EN: SPORTSNET PACIFIC HD", "CA| SPORTS TV EN"),
            ("US: ABC (WSET) LYNCHBURG VA", "US| ABC")
        ]
        var channels: [LiveTVChannel] = []
        for (offset, entry) in cityRows.enumerated() {
            let channel = row("city-\(offset)", entry.name, entry.group)
            XCTAssertEqual(LiveTVChannelRegion.places(for: channel), entry.expectedPlaces, entry.name)
            channels.append(channel)
        }
        for (offset, entry) in nonRegionRows.enumerated() {
            channels.append(row("other-\(offset)", entry.name, entry.group))
        }
        let model = LiveTVModel(channels: channels)
        let offered = regionTitles(model, selected: ["canada"])
        let expectedCities = Set(cityRows.flatMap(\.expectedPlaces))
        XCTAssertEqual(Set(offered.keys), expectedCities)
        for city in expectedCities {
            XCTAssertEqual(offered[city], 1, city)
        }
        XCTAssertNil(offered["East"], "feed direction words are never region filter tags")
        XCTAssertNil(offered["Pacific"])
        XCTAssertNil(offered["Lynchburg"], "US cities never appear under Canada")
    }

    /// Every row that names a place carries one tag per place of its country; a row that names none carries no region tag.
    func testEveryBuiltRowCarriesExactlyItsPlaceTags() {
        var places: [String: Set<String>] = [:]
        for entry in LiveTVRegionRows.all where !entry.expected.contains(where: ["East", "West"].contains) {
            let tags = LiveTVChannelTagIndex.storedTagIDs(of: row(entry.name, entry.name, entry.group)).filter { $0.hasPrefix("region-") }
            XCTAssertEqual(Set(tags), Set(entry.expected.map(tagID)), entry.name)
            places[entry.country, default: []].formUnion(tags)
        }
        XCTAssertGreaterThanOrEqual(places["US"]?.count ?? 0, LiveTVRegionRows.markets.count)
        XCTAssertGreaterThanOrEqual(places["CA"]?.count ?? 0, LiveTVRegionRows.canadianCities.count)
    }
}

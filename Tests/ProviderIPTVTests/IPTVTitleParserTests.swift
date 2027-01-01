import CoreModels
import Foundation
import XCTest
@testable import ProviderIPTV

/// Xtream panels pack language, service and claimed quality into each VOD/series name
/// (`CODE - Title (Year) (Country)`). The names below are copied from a real panel's listing.
final class IPTVTitleParserTests: XCTestCase {
    func testCodePrefixYearAndCountryAreReadOffTheTitle() {
        let parsed = IPTVTitleParser.parse("4K-A+ - Before (2024) (US)")
        XCTAssertEqual(parsed.title, "Before")
        XCTAssertEqual(parsed.year, 2024)
        XCTAssertEqual(parsed.country, "US")
        XCTAssertEqual(parsed.codes, ["4K", "A+"])
        XCTAssertEqual(parsed.qualityClaims, ["4K"])
        XCTAssertEqual(parsed.label, "A+")
    }

    func testRealPrefixVariety() {
        let cases: [(String, String, Int?, String?, [String], String?)] = [
            ("EN - Mission: Impossible - Dead Reckoning (2023)", "Mission: Impossible - Dead Reckoning", 2023, nil, ["EN"], "EN"),
            ("IN-TL - Pushpa 2 (2024)", "Pushpa 2", 2024, nil, ["IN", "TL"], "IN-TL"),
            ("4K-DE-DV - MobLand (2025) (GB)", "MobLand", 2025, "GB", ["4K", "DE", "DV"], "DE"),
            ("4K-FR-HDR - Dune (2021)", "Dune", 2021, nil, ["4K", "FR", "HDR"], "FR"),
            ("DSC+ - Gold Rush (2010) (US)", "Gold Rush", 2010, "US", ["DSC+"], "DSC+"),
            ("SOC- Toulouse", "Toulouse", nil, nil, ["SOC"], "SOC"),
            ("4k-FR - Le Film (FR) (2020)", "Le Film", 2020, "FR", ["4K", "FR"], "FR"),
            ("in-mm - Ponniyin Selvan (2022)", "Ponniyin Selvan", 2022, nil, ["IN", "MM"], "IN-MM"),
            ("4K-IN - House of David  (2025) (US)", "House of David", 2025, "US", ["4K", "IN"], "IN"),
            ("EN - 1917 (2019)", "1917", 2019, nil, ["EN"], "EN"),
            ("3D-DE - Avatar (2009)", "Avatar", 2009, nil, ["3D", "DE"], "DE"),
        ]
        for (raw, title, year, country, codes, label) in cases {
            let parsed = IPTVTitleParser.parse(raw)
            XCTAssertEqual(parsed.title, title, raw)
            XCTAssertEqual(parsed.year, year, raw)
            XCTAssertEqual(parsed.country, country, raw)
            XCTAssertEqual(parsed.codes, codes, raw)
            XCTAssertEqual(parsed.label, label, raw)
        }
    }

    func testTitlesThatOnlyLookLikeCodesAreKept() {
        for raw in [
            "Thor - Love and Thunder", "9-1-1 - Lone Star", "The Last Match - Part 2", "Muriel's Wedding",
            "Spider-Man - Far From Home", "ËN - Your Highness",
        ] {
            let parsed = IPTVTitleParser.parse(raw)
            XCTAssertEqual(parsed.title, raw, raw)
            XCTAssertEqual(parsed.codes, [], raw)
        }
        let bare = IPTVTitleParser.parse("DE (2009)")
        XCTAssertEqual(bare.title, "DE", "A year is read off the end, never the whole name.")
        XCTAssertEqual(bare.year, 2009)
        XCTAssertNil(IPTVTitleParser.parse("Blade Runner 2049").year, "Only a parenthesised year is a year.")
        XCTAssertEqual(IPTVTitleParser.parse("(2009)").title, "(2009)")
    }

    func testOnlyQualityCodesLeaveNoLabel() {
        let parsed = IPTVTitleParser.parse("4K - Planet Earth III (2023)")
        XCTAssertEqual(parsed.qualityClaims, ["4K"])
        XCTAssertNil(parsed.label)
    }

    func testEpisodeTitleDropsTheRepeatedShowNameAndCode() {
        XCTAssertEqual(IPTVTitleParser.episodeTitle("Before - S01E01 - The Imposter"), "The Imposter")
        XCTAssertEqual(IPTVTitleParser.episodeTitle("Star Wars: Visions - s02e10 - The Bandits of Golak"), "The Bandits of Golak")
        XCTAssertEqual(IPTVTitleParser.episodeTitle("Before - S01E01"), "Before - S01E01", "Nothing to keep after the code.")
        XCTAssertEqual(IPTVTitleParser.episodeTitle("Pilot"), "Pilot")
    }

    func testListingEntryShowsTheCleanTitleWithTheCodesAsTheEdition() throws {
        let record = try IPTVMapping.listEntry(
            ["stream_id": .text("26804"), "name": .text("4K-A+ - Before (2024) (US)")], library: "movies"
        )
        XCTAssertEqual(record.item.title, "Before")
        XCTAssertEqual(record.item.productionYear, 2024)
        XCTAssertEqual(record.item.edition, "A+", "Copies of one title are told apart by their language/service code.")
        XCTAssertEqual(
            record.listingStamp?.hasPrefix(IPTVMapping.listingFormat + "4K-A+ - Before (2024) (US)|"), true,
            "The listing stamp still tracks the panel's own name."
        )
        let series = try IPTVMapping.listEntry(
            ["series_id": .text("28051"), "name": .text("EN - Matlock (2024) (US)")], library: "series"
        )
        XCTAssertEqual(series.item.title, "Matlock")
        XCTAssertEqual(series.item.edition, "EN")
        let live = try IPTVMapping.listEntry(["stream_id": .text("7"), "name": .text("UK - BBC One HD")], library: "live")
        XCTAssertEqual(live.item.title, "UK - BBC One HD", "Channel names are Live TV's own concern.")
    }

    func testEpisodeRecordUsesTheEpisodesOwnTitle() throws {
        let series = IPTVRecord(
            item: MediaItem(id: "series:26804", title: "Before", kind: .series, libraryID: "series"), streamID: "26804"
        )
        let season = IPTVMapping.season(series, number: 1)
        let entry = try JSONDecoder().decode(
            IPTVObject.self, from: Data(#"{"id":"1142436","episode_num":1,"title":"Before - S01E01 - The Imposter"}"#.utf8)
        )
        let episode = try IPTVMapping.episode(entry, series: series, season: season).item
        XCTAssertEqual(episode.title, "The Imposter")
        XCTAssertEqual(episode.parentTitle, "Before")
    }

    // MARK: - Search queries for titles without an id (names copied from a panel's listing)

    func testMatchQueryCleansWhatTheDisplayTitleKeeps() {
        let cases: [(String, String, String?, Int?)] = [
            ("IR - Khafaghan (2024) \u{00A0}فیلم کوتاه خفقان", "Khafaghan", "فیلم کوتاه خفقان", 2024),
            ("IR - Setareh Forouzan (1969) ستاره فروزان", "Setareh Forouzan", "ستاره فروزان", 1969),
            ("IR - Film (1393) فیلم", "Film", "فیلم", nil),
            ("IN=BI - Rupasi", "Rupasi", nil, nil),
            ("PK - Bhool Jaa Ay Dil  (2020) ( PK)", "Bhool Jaa Ay Dil", nil, 2020),
            ("PK - Dilnaz Naseeb Wali ｜ HUM TV", "Dilnaz Naseeb Wali", nil, nil),
            ("AF-FR - MINGA.et.la.cuillère.cassée.2016", "MINGA et la cuillère cassée", nil, 2016),
            ("GR - ΕΝΑ ΜΙΚΡΟ ΛΑΘΟΣ (1979)", "ΕΝΑ ΜΙΚΡΟ ΛΑΘΟΣ", nil, 1979),
            ("IL - ארוחה של החיים", "ארוחה של החיים", nil, nil),
            ("PK - Beqadar (PK)", "Beqadar", nil, nil),
            ("EN - Mission: Impossible - Dead Reckoning (2023)", "Mission: Impossible - Dead Reckoning", nil, 2023),
        ]
        for (raw, title, native, year) in cases {
            XCTAssertEqual(
                IPTVTitleParser.matchQuery(raw), IPTVMatchQuery(title: title, nativeTitle: native, year: year), raw
            )
        }
    }

    func testMatchQuerySkipsWhatTMDBDoesNotList() {
        for raw in [
            "SOC - Toulouse", "SOC- Team A vs Team B",
            "DE - Fussball WM 2026 Gruppenphase: Katar vs Schweiz",
            "FR - Formule 1 Grand Prix Monaco Les Qualifications.2024-05-25",
            "EN - Team A v Team B 20.03.25",
            "MV - Pet Shop Boys - Domino Dancing",
            "IN - Kark Rogue Trailer", "PK - 9th Kashmir HUM Awards (2024)",
            "EN - André Rieu - Live in Dresden  (2009)", "EN - WWE Raw",
        ] {
            XCTAssertNil(IPTVTitleParser.matchQuery(raw), raw)
        }
    }
}

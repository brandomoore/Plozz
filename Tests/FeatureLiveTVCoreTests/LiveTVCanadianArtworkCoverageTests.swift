import Foundation
import MetadataKit
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVCanadianArtworkCoverageTests: XCTestCase {
    private static let networks: [TMDbNetworkEntry] = [
        (28, "Univision"),
        (92, "Citytv"),
        (110, "CTV"),
        (129, "A&E"),
        (218, "Global TV"),
        (354, "UniMás"),
        (666, "Bloomberg Television"),
        (1019, "Sportsnet"),
        (1043, "Nat Geo Wild"),
        (1847, "Family Jr."),
        (2392, "Crime + Investigation"),
        (2707, "Yes TV"),
        (4161, "Noovo"),
        (560, "TVA")
    ].map { TMDbNetworkEntry(id: $0.0, name: $0.1) }

    private static let originCountries: [Int: String?] = [
        28: "US", 92: "CA", 110: "CA", 129: "US", 218: "CA", 354: "US",
        666: "US", 1019: "CA", 1043: "US", 1847: "CA", 2392: "GB",
        2707: "CA", 4161: "CA", 560: "CA"
    ]

    private let matcher = LiveTVTMDbLogoMatcher(networks: networks)

    private func match(_ name: String, groups: [String] = [], country: String? = nil) -> Int? {
        let query = LiveTVTMDbChannelQuery(name: name, groups: groups, country: country)
        return LiveTVTMDbLogoMatcher.select(
            from: matcher.candidates(for: query),
            originCountries: Self.originCountries,
            channelCountry: LiveTVTMDbLogoMatcher.country(for: query)
        )?.networkID
    }

    func testCaliforniaDigitalAndLowPowerAffiliatesResolveAsUS() {
        let samples: [(String, Int)] = [
            ("CA: SAN DIEGO: UNIMÁS 36 KDTF-LD", 354),
            ("CA: BAKERSFIELD: UNIMÁS 31 KBTF-CD", 354),
            ("CA: CHICO-REDDING: UNIVISION 28 KUVS-DT", 28),
            ("CA: EUREKA: UNIVISION 28 KUVS-LP", 28),
            ("CA: FRESNO: UNIVISION 21 KFTV-TV", 28)
        ]
        for (name, expectedID) in samples {
            XCTAssertNotNil(LiveTVMarketAffiliate(name), "expected affiliate parse for \(name)")
            let query = LiveTVTMDbChannelQuery(name: name, groups: ["CA| CALIFORNIA"])
            XCTAssertEqual(LiveTVTMDbLogoMatcher.country(for: query), "US", name)
            XCTAssertEqual(match(name, groups: ["CA| CALIFORNIA"]), expectedID, name)
        }
    }

    func testCanadianRegionalCitiesHyphenatedPlacesAndGlobalTypos() {
        XCTAssertTrue(LiveTVTMDbLogoMatcher.isVariantTail(["TROIS-RIVIÈRES"], allowBareCallSigns: false))
        XCTAssertEqual(match("CA FR: TVA TROIS-RIVIÈRES"), 560)
        XCTAssertEqual(match("CA FR: TVA RIVIERE DU LOUP"), 560)
        XCTAssertEqual(match("CA FR: TVA CARLETON SUR MER"), 560)
        XCTAssertEqual(match("CA FR: TVA RIMOUSKI"), 560)
        XCTAssertEqual(match("CA FR: TVA ABITIBI"), 560)
        XCTAssertEqual(match("CA EN: CTV SYDNEY HD"), 110)
        XCTAssertEqual(match("CA EN: GLOBAL OKANAGAN HD"), 218)
        XCTAssertEqual(match("CA EN: CBC SAINT JOHN'S HD"), nil) // CBC not in minimal fixture, verify alternateKey below
        XCTAssertEqual(LiveTVTMDbLogoMatcher.alternateKey("CA EN: CBC SAINT JOHN'S HD"), "CBC")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.alternateKey("CA EN: CTV BURLINGTON HD"), "CTV")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.primaryKey("CA: GLLOBAL EDMONTON"), "GLOBAL EDMONTON")
        XCTAssertEqual(match("CA: GlLOBL REGINA"), 218)
    }

    func testCFLNumberedSlotHeadersParseLeagueAndTeams() {
        let bare = LiveTVSportsEventParser.parse("CA | CFL 00ⓧ: Montreal Alouettes vs Hamilton Tiger-Cats")
        XCTAssertEqual(bare, LiveTVSportsEvent(league: .cfl, teams: ["Montreal Alouettes", "Hamilton Tiger-Cats"]))
        XCTAssertEqual(bare?.league.wikidataItem, "Q1032175")

        let withSchedule = LiveTVSportsEventParser.parse(
            "CA | CFL 01ⓧ: Saskatchewan Roughriders vs B.C. Lions | Sat 8th Nov 6:30 PM ET"
        )
        XCTAssertEqual(withSchedule, LiveTVSportsEvent(league: .cfl, teams: ["Saskatchewan Roughriders", "B.C. Lions"]))

        XCTAssertNil(LiveTVSportsEventParser.parse("CA | NBA TV: Lakers vs Celtics"))
    }

    func testFuboPPVSportsResolvesToWikidataLogo() {
        for name in ["CA: FUBO PPV SPORTS ᵁᴴᴰ ³⁸⁴⁰ᴾ", "CA: FUBO PPV SPORTS 1", "CA: FUBO PPV SPORTS 10"] {
            let query = LiveTVTMDbChannelQuery(name: name, groups: ["CA| FUBO PPV"])
            XCTAssertNil(LiveTVTMDbLogoMatcher.exactCuratedWikidataQID(for: query, country: "CA"), name)
            XCTAssertEqual(LiveTVTMDbLogoMatcher.descriptorCuratedWikidataQID(for: query, country: "CA"), "Q28408034", name)
            XCTAssertEqual(LiveTVTMDbLogoMatcher.curatedWikidataQID(for: query, country: "CA"), "Q28408034", name)
        }
        for rejected in ["24/7: CA: FUBO PPV SPORTS 1", "CA: FUBO PPV SPORTS 1 vs Team B", "GB: FUBO PPV SPORTS 1"] {
            let query = LiveTVTMDbChannelQuery(name: rejected)
            XCTAssertNil(LiveTVTMDbLogoMatcher.curatedWikidataQID(for: query, country: LiveTVTMDbLogoMatcher.country(for: query)), rejected)
        }
    }

    func testCuratedBrandsHaveUniqueKeysAndResolveRepresentativeCanadianChannels() {
        XCTAssertEqual(LiveTVCuratedBrands.entries.count, LiveTVCuratedBrands.table.count)

        XCTAssertEqual(match("CA EN: CITY"), 92)
        XCTAssertEqual(match("CA EN: CITY TV HD"), 92)
        XCTAssertEqual(match("CA FR: NOOVOO MONTREAL"), 4161)
        XCTAssertEqual(match("CA EN: SPORTSN ET EAST"), 1019)
        XCTAssertEqual(match("CA EN: FAMILY JUNIOR HD"), 1847)
        XCTAssertEqual(match("CA EN: YES TV"), 2707)
        XCTAssertEqual(match("CA EN: A&E HD"), 129)
        XCTAssertEqual(match("CA EN: CRIME & INVESTIGATION"), 2392)
        XCTAssertEqual(match("CA EN: NAT GEO WILD HD"), 1043)
        XCTAssertEqual(match("CA EN: BLOOMBERG TV"), 666)

        XCTAssertEqual(LiveTVTMDbLogoMatcher.curatedWikidataQID(for: .init(name: "CA EN: APTN HD"), country: "CA"), "Q2821715")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.curatedWikidataQID(for: .init(name: "CA EN: ATN AASTHA"), country: "CA"), "Q4662749")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.curatedWikidataQID(for: .init(name: "CA EN: ATN PUNJABI"), country: "CA"), "Q2819549")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.curatedWikidataQID(for: .init(name: "CA EN: TRACE TOCA"), country: "CA"), "Q17640134")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.curatedWikidataQID(for: .init(name: "CA EN: TRACE AFRICA"), country: "CA"), "Q2838009")
        XCTAssertNil(LiveTVTMDbLogoMatcher.curatedWikidataQID(for: .init(name: "US: YES TV"), country: "US"))
    }
}

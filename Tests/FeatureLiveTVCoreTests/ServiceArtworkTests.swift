import MetadataKit
import XCTest
@testable import FeatureLiveTVCore

final class ServiceArtworkTests: XCTestCase {
    private let matcher = LiveTVTMDbLogoMatcher(networks: [
        .init(id: 11, name: "Peacock"), .init(id: 12, name: "Netflix"),
        .init(id: 13, name: "Fox Sports Networks"), .init(id: 14, name: "Fox Sports"),
        .init(id: 15, name: "Fox Sports Detroit"), .init(id: 16, name: "News"),
        .init(id: 17, name: "Fixture Valley"), .init(id: 18, name: "Fox Sports 1"),
        .init(id: 19, name: "ViX")
    ])

    private func ids(_ name: String, groups: [String] = [], country: String? = nil) -> [Int] {
        matcher.candidates(for: .init(name: name, groups: groups, country: country)).map(\.networkID)
    }

    func testNumberedPPVUsesExactDirectoryBrandWithoutSupplyingChannels() {
        for slot in ["1", "07", "099", "100", "999"] {
            XCTAssertEqual(ids("US: Peacock PPV \(slot)"), [11])
            XCTAssertEqual(ids("US| NETFLIX PPV \(slot) HD"), [12])
            XCTAssertEqual(ids("Fixture Valley PPV \(slot)", country: "CA"), [17])
        }
        let empty = LiveTVTMDbLogoMatcher(networks: [])
        XCTAssertTrue(empty.candidates(for: .init(name: "US: Peacock PPV 1")).isEmpty)
    }

    func testPPVDoesNotTurnTitlesGenericWordsOrConflictingRegionsIntoServiceLogos() {
        for name in ["Peacock PPV 0", "Peacock PPV 1000", "Peacock PPV -1", "Peacock PPV 1x",
                     "Peacock PPV 4 vs Fixture", "24/7: Peacock PPV 2", "Peacock+ PPV 3",
                     "News PPV 1", "Not Peacock PPV 1", "PPV 7", "Peacock PPV 1 +1"] {
            XCTAssertTrue(ids("US: " + name).isEmpty, name)
        }
        XCTAssertTrue(ids("Peacock PPV 1").isEmpty)
        XCTAssertTrue(ids("GB: Peacock PPV 1").isEmpty)
        XCTAssertTrue(ids("CA: Peacock PPV 1", groups: ["US| SPORTS"]).isEmpty)
    }

    func testPremiumSportsTierIsNotAGeneralPlusAlias() {
        XCTAssertEqual(ids("US: ViX+ Deportes 12"), [19])
        let slot = LiveTVTMDbChannelQuery(name: "US: ViX+ Deportes 12")
        XCTAssertNil(LiveTVTMDbLogoMatcher.exactCuratedWikidataQID(for: slot, country: "US"))
        XCTAssertEqual(LiveTVTMDbLogoMatcher.descriptorCuratedWikidataQID(for: slot, country: "US"), "Q111560476")
        for name in ["ViX+ Deportes 12", "CA: ViX+ Deportes 12", "US: ViX+ Deportes 00",
                     "US: ViX+ Deportes 2 Extra", "US: ViX+ Noticias 12", "US: ViX+ PPV 12"] {
            XCTAssertFalse(ids(name).contains(19), name)
            XCTAssertNotEqual(LiveTVTMDbLogoMatcher.curatedWikidataQID(for: .init(name: name), country: "US"),
                              "Q111560476", name)
        }
        XCTAssertTrue(ids("US: ViX+ Deportes 12", country: "US;CA").isEmpty)
    }

    func testSpectrumOneDoesNotSupplyNewsThirteenOrNY1() {
        func qid(_ name: String) -> String? {
            LiveTVTMDbLogoMatcher.curatedWikidataQID(for: .init(name: name), country: "US")
        }
        XCTAssertEqual(qid("US: Spectrum News 1 Rochester"), "Q8045983")
        XCTAssertEqual(qid("US: Spectrum News 1"), "Q8045983")
        for other in ["US: Spectrum News", "US: Spectrum News 13", "US: Spectrum News NY1",
                      "US: Spectrum Noticias NY1", "CA: Spectrum News 1", "Spectrum News 1"] {
            XCTAssertNotEqual(qid(other), "Q8045983", other)
        }
    }

    func testRegionalWikiFallbackDefersToLocalArtwork() {
        let query = LiveTVTMDbChannelQuery(name: "US: Fox Sports Ohio")
        XCTAssertNil(LiveTVTMDbLogoMatcher.exactCuratedWikidataQID(for: query, country: "US"))
        XCTAssertEqual(LiveTVTMDbLogoMatcher.descriptorCuratedWikidataQID(for: query, country: "US"), "Q46578")
        XCTAssertNil(LiveTVTMDbLogoMatcher.curatedWikidataQID(for: .init(name: "AU: Fox Sports Ohio"), country: "AU"))
    }

    func testUSRegionalFamilyDoesNotBorrowTheAustralianNetwork() {
        for region in ["Florida", "Ohio", "Arizona", "San Diego", "Southwest", "Wisconsin", "Midwest"] {
            XCTAssertEqual(ids("US: Fox Sports " + region), [13], region)
        }
        XCTAssertEqual(ids("US: Fox Sports Detroit"), [15])
        for other in ["Fox Sports Racing", "Fox Sports Deportes", "Fox Sports 1", "Fox Sports 2",
                      "Fox Sports Soccer", "Fox Sports 9", "Fox Sports West +1", "Fox Sports Florida vs Ohio"] {
            XCTAssertFalse(ids("US: " + other).contains(13), other)
        }
        XCTAssertFalse(ids("AU: Fox Sports West").contains(13))
        XCTAssertFalse(ids("CA: Fox Sports Florida", groups: ["US| SPORTS"]).contains(13))
        XCTAssertFalse(ids("Fox Sports West").contains(13))
    }
}

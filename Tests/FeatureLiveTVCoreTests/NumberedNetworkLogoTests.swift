import MetadataKit
import XCTest
@testable import FeatureLiveTVCore

final class NumberedNetworkLogoTests: XCTestCase {
    func testNumberedNetworksOutrankParentsInTheirOwnMarket() {
        let networks = [
            494: "CTV Two", 110: "CTV", 2317: "FS1", 875: "Fox Sports 2", 360: "Fox Sports Networks",
            70: "ESPN2", 8452: "ESPN2", 100: "ESPN"
        ]
        let matcher = LiveTVTMDbLogoMatcher(networks: networks.map { TMDbNetworkEntry(id: $0.key, name: $0.value) })
        for (label, expected) in [("CA EN: CTV 2 London HD", 494), ("CA: CTV2 Ottawa", 494),
                                  ("US: FOX SPORTS 1 HD", 2317), ("US: FOX SPORTS 2", 875), ("US: ESPN2", 70)] {
            let query = LiveTVTMDbChannelQuery(name: label)
            XCTAssertEqual(matcher.candidates(for: query).map(\.networkID), [expected], label)
            XCTAssertNil(LiveTVTMDbLogoMatcher.exactCuratedWikidataQID(for: query, country: nil), label)
        }
        XCTAssertNotEqual(LiveTVTMDbLogoMatcher.curatedEntry(for: .init(name: "TW: CTV 2"))?.tmdbNetworkID, 494)
        XCTAssertNotEqual(LiveTVTMDbLogoMatcher.curatedEntry(for: .init(name: "US: FOX SPORTS 12"))?.tmdbNetworkID, 2317)
    }

    func testUnlistedNumberedServiceChecksCountryDirectoryBeforeFamily() {
        let query = LiveTVTMDbChannelQuery(name: "US: FOX SPORTS 9")
        XCTAssertNil(LiveTVTMDbLogoMatcher.exactCuratedWikidataQID(for: query, country: "US"))
        XCTAssertNotNil(LiveTVTMDbLogoMatcher.descriptorCuratedWikidataQID(for: query, country: "US"))
    }
}

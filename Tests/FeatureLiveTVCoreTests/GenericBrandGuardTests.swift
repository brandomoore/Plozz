import MetadataKit
import XCTest
@testable import FeatureLiveTVCore

final class GenericBrandGuardTests: XCTestCase {
    func testGenericLabelsDoNotLicenseFamilyMatching() {
        XCTAssertFalse(LiveTVTMDbLogoMatcher.isUsableBrandPrefix("LIVE SPORTS"))
        XCTAssertFalse(LiveTVTMDbLogoMatcher.isUsableBrandPrefix("MOVIE CHANNEL"))
        XCTAssertTrue(LiveTVTMDbLogoMatcher.isUsableBrandPrefix("Fixture Sports"))
    }

    func testKidsIsNotAStationCallSign() {
        let matcher = LiveTVTMDbLogoMatcher(networks: [.init(id: 1, name: "NBC")])
        XCTAssertTrue(matcher.candidates(for: .init(name: "US: NBC (KIDS) Fixture")).isEmpty)
        XCTAssertEqual(matcher.candidates(for: .init(name: "US: NBC (WAAA) Fixture")).first?.networkID, 1)
    }
}

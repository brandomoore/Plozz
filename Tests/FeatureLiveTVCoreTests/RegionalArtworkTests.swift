import Foundation
import XCTest
@testable import FeatureLiveTVCore

final class RegionalArtworkTests: XCTestCase {
    private let first = URL(string: "https://fixture.test/first.png")!
    private let second = URL(string: "https://fixture.test/second.png")!

    func testSharedAffiliateLogoSurvivesUnknownMarketsButNotUnrelatedNetworks() {
        func rejected(_ names: [String]) -> Bool {
            let entries = names.map { (sourceID: "guide", url: first, name: $0) }
            return !LiveTVLogoPlaceholders.placeholders(in: entries).isEmpty
        }
        let variants = ["US: NBC 3 (WAAA) Pine Ridge", "US: NBC 5 (WBBB) Cedar Grove", "US: NBC 8 (WCCC) Grand Junction"]
        XCTAssertFalse(rejected(variants))
        XCTAssertTrue(rejected(variants + ["US: ABC 9", "US: CBS 7"]))
        XCTAssertTrue(rejected(variants + ["US: NBC Sports", "US: NBC News"]))
    }

    func testMarketRequiresPrimaryDialStationAndNetwork() throws {
        let title = "CA: Los Angeles: Univision 34 KZZZ"
        let affiliate = try XCTUnwrap(LiveTVMarketAffiliate(title))
        var index = LiveTVMarketAffiliate.Index()
        index.add(stem: "KZZZDT342", names: ["KZZZ HDTV Univision 34"], icon: second)
        XCTAssertNil(index.icon(for: affiliate))
        index.add(stem: "KZZZDT341", names: ["UNI (KZZZ) Los Angeles, CA"], icon: first)
        XCTAssertEqual(index.icon(for: affiliate), first)
        for mismatch in ["UniMás 34 KZZZ", "Univision 33 KZZZ", "Univision 34 KYYY"] {
            let other = try XCTUnwrap(LiveTVMarketAffiliate("CA| Los Angeles| " + mismatch))
            XCTAssertNil(index.icon(for: other))
        }
        for suffix in ["-XX", "-DT2", " +1", " Sports", " 2"] {
            XCTAssertNil(LiveTVMarketAffiliate(title + suffix))
        }
        XCTAssertNil(LiveTVMarketAffiliate("CA: Toronto: Univision 34 KZZZ"))
        index.add(stem: "KZZZ341", names: ["KZZZ HDTV Univision 34"], icon: second)
        XCTAssertNil(index.icon(for: affiliate))
    }

    func testMarketPlaceholderGroupingKeepsNetworkConflicts() {
        let names = ["CA: Fresno: UniMás 41 KAAA-DT", "CA| Sacramento| UniMás 33 KBBB", "CA: Los Angeles: UniMás 55 KCCC"]
        func rejected(_ titles: [String]) -> Bool {
            let entries = titles.map { (sourceID: "fixture", url: first, name: $0) }
            return !LiveTVLogoPlaceholders.placeholders(in: entries).isEmpty
        }
        XCTAssertFalse(rejected(names))
        XCTAssertTrue(rejected(names + ["NBC News", "ABC Sports"]))
    }

    func testCanadianCityEditionsRequireLocalOrRepeatedBrandEvidence() {
        var index = LiveTVRegionalArtwork()
        index.addCanadianLabel("Fixture (CBLT) Toronto, ON", icon: first)
        XCTAssertEqual(index.canadianIcon(for: "CA EN: Fixture Toronto HD"), first)
        XCTAssertNil(index.canadianIcon(for: "CA EN: Fixture Winnipeg"))
        index.addCanadianLabel("Fixture Calgary HDTV", icon: first)
        XCTAssertEqual(index.canadianIcon(for: "CA EN: Fixture Winnipeg"), first)
        for title in ["Fixture Sports", "Fixture News Calgary", "Fixture 2 Calgary", "Fixture+ Calgary", "Fixture Ottawa FR"] {
            XCTAssertNil(index.canadianIcon(for: title), title)
        }
        index.addCanadianLabel("Fixture Vancouver", icon: second)
        XCTAssertNil(index.canadianIcon(for: "Fixture Winnipeg"))
        XCTAssertEqual(index.canadianIcon(for: "Fixture Vancouver"), second)
        index.addCanadianLabel("Fixture Vancouver", icon: first)
        XCTAssertNil(index.canadianIcon(for: "Fixture Vancouver"))
    }

    func testLocalSignRequiresAConsistentMarketBrand() {
        var index = LiveTVRegionalArtwork()
        index.addAffiliate(network: "nbc", sign: "waaa", icon: first)
        XCTAssertEqual(index.affiliateIcon(network: "nbc", sign: "waaa"), first)
        XCTAssertNil(index.affiliateIcon(network: "abc", sign: "waaa"))
        XCTAssertNil(index.affiliateIcon(network: "nbc", sign: "waaa2"))
        index.addAffiliate(network: "abc", sign: "waaa", icon: second)
        XCTAssertNil(index.affiliateIcon(network: "nbc", sign: "waaa"))
    }

    func testRegionalArtworkDoesNotAssignProgrammes() throws {
        let names = ["CBLTDT.ca": ["CBC (CBLT) Toronto, ON"], "CBOTDT.ca": ["CBC (CBOT) Ottawa, ON"]]
        let rows = ["CA: CBC Winnipeg", "US: CBC Winnipeg", "CA: CBC News Winnipeg"].map {
            LiveTVChannel(id: $0, number: 0, name: $0, category: "Live TV", symbol: "tv", accent: 0, source: .iptv, tagline: "")
        }
        let matcher = LiveTVGuideMatcher()
        let icons = try matcher.channelIcons(channels: rows, names: names, icons: names.mapValues { _ in first }, trustsGuideIDs: false)
        XCTAssertEqual(icons, [rows[0].id: first])
        XCTAssertNil(matcher.matching(channels: rows, guideChannels: names).assignments[rows[0].id])
    }

    func testIrelandIsRecognisedAsARegionalFamilyTail() {
        XCTAssertTrue(LiveTVGazetteer.places.contains("ireland"))
        XCTAssertTrue(LiveTVTMDbLogoMatcher.isVariantTail(["1", "Ireland"], allowBareCallSigns: false))
        XCTAssertEqual(LiveTVTMDbLogoMatcher.alternateKey("UK: Atlas Sports 1 Ireland HD"), "Atlas Sports 1")
    }
}

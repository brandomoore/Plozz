import XCTest
@testable import FeatureLiveTVCore

final class IPTVOrgStationIDTests: XCTestCase {
    func testParsesChannelAndFeed() throws {
        let id = try XCTUnwrap(IPTVOrgStationID("NBCNewsNOW.us@SD"))
        XCTAssertEqual(id.channelID, "NBCNewsNOW.us")
        XCTAssertEqual(id.feedID, "SD")
        XCTAssertEqual(id.country, "us")
        XCTAssertEqual(id.rawValue, "NBCNewsNOW.us@SD")
    }

    func testParsesChannelWithoutFeedAndTrimsWhitespace() throws {
        let id = try XCTUnwrap(IPTVOrgStationID("  A&EEast.us \n"))
        XCTAssertEqual(id.channelID, "A&EEast.us")
        XCTAssertNil(id.feedID)
        XCTAssertEqual(IPTVOrgStationID("Movies!.us@East")?.feedID, "East")
        XCTAssertEqual(IPTVOrgStationID("HGTV+.ca")?.country, "ca")
    }

    func testRejectsOtherGuideSchemesAndMalformedIDs() {
        for value in [
            nil, "", "   ", "ESPN2.HD.us2", "plex.tv.ION.plex", "Spectrum.News.1.-.Milwaukee.-.STVA.us2",
            "6a1610bebdf296985fd95603-66635fc0ca7b22f4c3a2d743", "NBCNewsNOW", "NBCNewsNOW.US",
            "NBCNewsNOW.usa", "NBCNewsNOW.us@", "NBCNewsNOW.us@S D", "NBCNewsNOW.us@SD@HD",
            ".us@SD", "NBC News.us", String(repeating: "A", count: 300) + ".us",
        ] as [String?] {
            XCTAssertNil(IPTVOrgStationID(value), String(describing: value))
        }
    }
}

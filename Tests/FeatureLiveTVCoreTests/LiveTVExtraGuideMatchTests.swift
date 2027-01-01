import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// An added XMLTV guide (iptv-org's, real ids and display names) read for a provider's Canadian rows, whose own guide ids are
/// the provider's spelling (`Cp24.ca`, no `@SD` feed). Rows the added guide carries take its listings.
@MainActor
final class LiveTVExtraGuideMatchTests: XCTestCase {
    private let iptvOrg: [String: [String]] = [
        "CP24.ca@SD": ["CP24 (CablePulse 24)"], "CICTDT.ca@SD": ["Global Calgary HDTV"], "CITVDT.ca@SD": ["Global Edmonton"],
        "CIHFDT.ca@SD": ["Global (CIHF) Dartmouth"], "CTVNewsChannel.ca@SD": ["CTV News Channel"],
        "CBCNewsNetwork.ca@SD": ["CBC News Network"], "CNN.us@SD": ["CNN"], "CNBC.us@SD": ["CNBC USA HD"],
        "FoxNewsChannel.us@SD": ["Fox News HD"], "CFTODT.ca@SD": ["CTV Toronto"]
    ]

    private func row(_ name: String, guideID: String?, group: String = "CA| NEWS TV EN", id: String) -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: 0, name: name, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "",
            guideID: guideID, groups: [group])
    }

    func testAnAddedGuideMatchesTheProvidersCanadianRows() {
        let rows = [
            row("CA EN: CP24 FHD (R)", guideID: "Cp24.ca", id: "cp24"),
            row("CA EN: CNN HD", guideID: "cnn.us", id: "cnn"),
            row("CA EN: CTV NEWS CHANNEL HD", guideID: "CTVNewsChannel.ca", id: "ctvnc"),
            row("CA EN: CBC NEWS NETWORK HD", guideID: "CBCNews.ca", id: "cbcnn"),
        ]
        let found = LiveTVGuideMatcher().matching(channels: rows, guideChannels: iptvOrg, trustsGuideIDs: true)
            .assignments.mapValues(\.guideChannelID)
        XCTAssertEqual(found, [
            "cp24": "CP24.ca@SD", "cnn": "CNN.us@SD",
            "ctvnc": "CTVNewsChannel.ca@SD", "cbcnn": "CBCNewsNetwork.ca@SD",
        ])
    }
}

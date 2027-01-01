import CoreModels
import Foundation
import XCTest
@testable import FeatureSettings

final class LiveTVXtreamSourceTests: XCTestCase {
    func testOnlyUsableXtreamAccountsOfferAStreamFormat() {
        let accounts = [
            account("xtream", .iptv), account("playlist", .iptv), account("other-profile", .iptv), account("jellyfin", .jellyfin)
        ]
        let sources = LiveTVXtreamSource.sources(in: accounts, names: ["xtream": "Provider"]) { id in
            guard id != "other-profile" else { throw AppError.unauthorized }
            return id == "playlist" ? .playlist : .xtream
        }
        XCTAssertEqual(sources, [LiveTVXtreamSource(id: "xtream", name: "Provider")])
    }

    private func account(_ id: String, _ provider: ProviderKind) -> Account {
        Account(
            id: id, server: MediaServer(id: id, name: id, baseURL: URL(string: "https://example.com")!, provider: provider),
            userID: "user", userName: "user", deviceID: "device"
        )
    }
}

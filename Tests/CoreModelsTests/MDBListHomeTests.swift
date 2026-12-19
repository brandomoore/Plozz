import Foundation
import XCTest
@testable import CoreModels

final class MDBListHomeTests: XCTestCase {
    func testRowRoundTripPreservesListAndFilterButNotLinkOrDuplicateSelection() throws {
        let list = MDBListReference(id: 45, title: "  Weekend  ")
        var source = HomeContentSource(mdbList: list)
        XCTAssertTrue(source.isValid)
        XCTAssertTrue(source.includesUnavailableTitles)
        XCTAssertTrue(try JSONDecoder().decode(HomeContentSource.self, from: JSONEncoder().encode(source)).includesUnavailableTitles)
        source.includesUnavailableTitles = false
        let renamed = HomeContentSource(mdbList: .init(id: 45, title: "Renamed"))
        let section = CollectionSection(sources: [source, renamed])
        let data = try JSONEncoder().encode(section)
        let decoded = try JSONDecoder().decode(CollectionSection.self, from: data)
        XCTAssertEqual(decoded.title, "Weekend")
        XCTAssertEqual(decoded.sources, [source])
        XCTAssertEqual(decoded.sources.first?.mdbList, list)
        XCTAssertEqual(decoded.sources.first?.includesUnavailableTitles, false)
        let link = HomeContentSource(mdbList: .init(id: 45, title: "https://mdblist.com/lists/name/private?key=secret"))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(link), as: UTF8.self).contains("secret"))
        XCTAssertFalse(HomeContentSource(mdbList: .init(id: 0, title: "Invalid")).isValid)
        XCTAssertFalse(HomeContentSource(feed: .mdbList(45), accountID: "other", title: "Invalid").isValid)
        let legacy = Data(#"{"feed":{"home":{"_0":"watchlist"}},"title":"watchlist"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(HomeContentSource.self, from: legacy), HomeContentSource(home: .watchlist))
    }

    func testCatalogDiscoveryRequiresAnUnrestrictedViewer() {
        let server = MediaServer(id: "server", name: "Server", baseURL: URL(string: "https://plex.test")!, provider: .plex)
        let session = UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture")
        let account = Account(id: "plex", from: session)
        var profile = Profile(name: "Viewer")
        XCTAssertFalse(profile.allowsMDBListDiscovery(on: []))
        XCTAssertTrue(profile.allowsMDBListDiscovery(on: [account]))
        profile.plexHomeUserBindings = ["plex": .init(homeUserID: "managed", name: "User")]
        XCTAssertFalse(profile.allowsMDBListDiscovery(on: [account]))
        profile.plexHomeUserBindings?["plex"]?.isManaged = true
        XCTAssertFalse(profile.allowsMDBListDiscovery(on: [account]))
        profile.plexHomeUserBindings?["plex"]?.isManaged = false
        XCTAssertTrue(profile.allowsMDBListDiscovery(on: [account]))
        profile.isKids = true
        XCTAssertFalse(profile.allowsMDBListDiscovery(on: [account]))
    }
}

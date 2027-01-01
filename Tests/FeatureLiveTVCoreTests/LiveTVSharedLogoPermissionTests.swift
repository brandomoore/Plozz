import Foundation
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVSharedLogoPermissionTests: XCTestCase {
    func testAProfileThatMayNotManageChannelsCannotChangeTheSharedLogos() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SharedLogo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = LiveTVChannelLogoService(
            store: LiveTVChannelLogoStore(fileURL: directory.appendingPathComponent("logos.json")),
            directory: .init(fileURL: directory.appendingPathComponent("n.json"), fetch: { _ in Data() }),
            wikidata: .init(fileURL: directory.appendingPathComponent("w.json"), fetch: { _ in (Data(), 500) }),
            accessProvider: { .directToken("t") })
        let model = LiveTVModel(channels: [], logoService: service)
        let channel = LiveTVChannel(
            id: "1", number: 1, name: "Example One", category: "News", symbol: "tv", accent: 0, source: .iptv, tagline: "")
        XCTAssertTrue(model.canChangeLogo(of: channel, allowsManaging: true))
        XCTAssertFalse(model.canChangeLogo(of: channel, allowsManaging: false))
    }
}

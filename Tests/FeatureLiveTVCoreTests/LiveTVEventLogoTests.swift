import Foundation
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVEventLogoTests: XCTestCase {
    private func slot(_ label: String) -> LiveTVChannel {
        LiveTVChannel(id: "slot", number: 1, name: label, category: "Live TV", symbol: "tv", accent: 0, source: .iptv, tagline: "")
    }

    func testLeagueHeaderDoesNotUseEventTitleOrOtherLeagues() {
        for name in ["US (MLB 004) | MiLB", "US (MiLB) | Game", "US (MiLB 00) | Game", "US (MiLB 4B) | Game", "US: Channel | (WNBA 02)"] {
            XCTAssertNil(LiveTVEventLogo.numberedTag(name: name, groups: []))
        }
        XCTAssertNil(LiveTVEventLogo.numberedTag(name: "US (MiLB 04) | Game", groups: ["US| NFL EVENTS PPV"]))
    }

    func testNumberedLeagueArtSurvivesEventChangesButNotLeagueChanges() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let service = LiveTVChannelLogoService(
            store: LiveTVChannelLogoStore(fileURL: tmp.appendingPathComponent("logos.json")),
            directory: .init(fileURL: tmp.appendingPathComponent("tmdb.json"), fetch: { _ in Data() }),
            wikidata: .init(fileURL: tmp.appendingPathComponent("wiki.json"), fetch: { _ in (Data(), 500) }),
            accessProvider: { .disabled }
        )
        let first = slot("US (MiLB 014) | East vs West (2026-08-02 14:00:00)")
        let rename = slot("US (MiLB 014) | North vs South (2026-08-03 14:00:00)")
        let different = slot("US (WNBA 014) | North vs South (2026-08-03 14:00:00)")
        XCTAssertEqual(LiveTVLogoRequest(channel: first).identity, LiveTVLogoRequest(channel: rename).identity)
        XCTAssertNotEqual(LiveTVLogoRequest(channel: first).identity, LiveTVLogoRequest(channel: different).identity)
        for (row, badge) in [(first, LiveTVEventLogo.milb), (different, .wnba)] {
            let request = LiveTVLogoRequest(channel: row)
            XCTAssertEqual(request.identity.nameKey, "event:league:" + badge.rawValue)
            await service.resolve([request], publish: { _ in })
            XCTAssertEqual(service.displayedLogo(for: row, tmdbEnabled: false)?.source, .wikidata)
            XCTAssertTrue(service.pendingRequests([request]).isEmpty)
        }
    }
}

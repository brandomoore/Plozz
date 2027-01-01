import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVChannelNameTests: XCTestCase {
    func testCleanupChangesOnlyPresentationAndNeverCombinesProviderChannels() throws {
        let channels = [
            channel("one", sourceID: "first"),
            channel("two", sourceID: "second")
        ]
        let model = LiveTVModel(channels: channels)
        let program = LiveTVProgram(
            id: "program", channelID: "one", title: "News", subtitle: "",
            start: model.now.addingTimeInterval(-60), end: model.now.addingTimeInterval(600)
        )
        try model.replacePrograms([program])
        model.toggleFavorite("one")
        model.tune("one")
        XCTAssertTrue(model.recordWatched("one"))
        XCTAssertEqual(model.channels.map(\.name), ["BBC One", "BBC One"])
        XCTAssertEqual(model.channels.map(\.id), channels.map(\.id))
        for (original, displayed) in zip(channels, model.channels) {
            XCTAssertEqual(displayed.streamURL, original.streamURL)
            XCTAssertEqual(displayed.httpHeaders, original.httpHeaders)
            XCTAssertEqual(displayed.guideID, original.guideID)
            XCTAssertEqual(displayed.guideName, original.guideName)
            XCTAssertEqual(displayed.configuredSourceID, original.configuredSourceID)
            XCTAssertEqual(displayed.country, original.country)
            XCTAssertEqual(displayed.number, original.number)
        }
        XCTAssertEqual(model.currentProgram(for: "one"), program)
        XCTAssertEqual(model.playingChannelID, "one")
        XCTAssertEqual(model.favoriteIDs, ["one"])
        XCTAssertEqual(model.recentChannelIDs, ["one"])
        XCTAssertEqual(model.channels.map(\.tags), [[.country("GB"), .hd], [.country("GB"), .hd]])
        XCTAssertEqual(model.currentProgram(for: "one"), program)
        XCTAssertEqual(model.playingChannelID, "one")
    }

    func testCustomNamesAndNonIPTVSourcesAreNotRewritten() throws {
        let channels = [channel("iptv")] + [LiveTVSource.plex, .jellyfin, .emby, .plozz].map {
            channel($0.rawValue, source: $0)
        }
        let model = LiveTVModel(channels: channels)
        XCTAssertEqual(model.channels.dropFirst().map(\.name), channels.dropFirst().map(\.name))
        let custom = "## My H D ##"
        XCTAssertTrue(model.setMetadataOverride(.init(name: custom), channelID: "iptv"))
        XCTAssertEqual(model.channel(id: "iptv")?.name, custom)
        XCTAssertTrue(model.setMetadataOverride(.init(category: "Personal"), channelID: "iptv"))
        XCTAssertEqual(model.channel(id: "iptv")?.name, "BBC One")
        XCTAssertEqual(model.channel(id: "iptv")?.category, "Personal")
        XCTAssertTrue(model.setMetadataOverride(nil, channelID: "iptv"))
        try model.replaceChannels([channel("iptv", name: "## UK|BBC One U H D ##")])
        XCTAssertEqual(model.channel(id: "iptv")?.name, "BBC One")
        XCTAssertEqual(model.channel(id: "iptv")?.tags, [.country("GB"), .uhd])
    }

    func testRecoveryLabelsDoNotPersistCleanedNamesWhenASourceDisappears() throws {
        let original = channel("one")
        let model = LiveTVModel(channels: [original])
        model.toggleFavorite(original.id)
        XCTAssertTrue(model.hideChannel(try XCTUnwrap(model.channel(id: original.id))))
        try model.replaceChannels([])
        XCTAssertEqual(model.unavailableFavorites.first?.name, original.name)
        XCTAssertEqual(model.hiddenChannels.first?.name, original.name)
    }

    func testDisplayedNamesDriveSearchAndSortingWithoutHidingSameNamedChannels() {
        let model = LiveTVModel(channels: [
            channel("z", name: "## Zed H D ##"),
            channel("a", name: "** Alpha H D **"),
            channel("other-a", name: "Alpha HD", sourceID: "other")
        ])
        model.sort = .name
        XCTAssertEqual(model.visibleChannels.map(\.name), ["Alpha", "Alpha", "Zed"])
        model.query = "Alpha"
        XCTAssertEqual(Set(model.visibleChannels.map(\.id)), ["a", "other-a"])
    }

    func testManualCorrectionIsParsedAndResetRestoresProvider() throws {
        let original = channel("iptv")
        let model = LiveTVModel(channels: [original])
        XCTAssertTrue(model.renameChannel(original.id, to: "UK: BBC Two UHD"))
        let updated = try XCTUnwrap(model.channel(id: original.id))
        XCTAssertEqual(updated.name, "BBC Two")
        XCTAssertTrue(updated.tags.contains(.uhd))
        XCTAssertEqual(updated.guideName, "UK: BBC Two UHD")
        XCTAssertEqual(updated.streamURL, original.streamURL)
        XCTAssertTrue(model.renameChannel(original.id, to: nil))
        XCTAssertEqual(model.channel(id: original.id)?.name, "BBC One")
        XCTAssertEqual(model.channel(id: original.id)?.guideName, original.guideName)
    }

    private func channel(
        _ id: String, name: String = "## UK|BBC One H D ##",
        sourceID: String = "source", source: LiveTVSource = .iptv
    ) -> LiveTVChannel {
        .init(
            id: id, number: 7, name: name, category: "News", symbol: "tv", accent: 0,
            source: source, tagline: "", streamURL: URL(string: "https://example.test/\(id).m3u8"),
            guideID: "bbc-one-\(sourceID)", guideName: "Original guide name",
            httpHeaders: ["User-Agent": "PlozzFixture"], configuredSourceID: sourceID,
            language: "en", country: "UK", groups: ["News"]
        )
    }
}

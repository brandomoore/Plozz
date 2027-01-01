import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// Hiding and editing a channel that is combined from two providers.
@MainActor
final class LiveTVCombinedChannelEditsTests: XCTestCase {
    private final class Store: LiveTVPreferencesStoring, @unchecked Sendable {
        var value: LiveTVPreferences
        init(_ value: LiveTVPreferences = .init(favoriteIDs: [], recentChannelIDs: [])) { self.value = value }
        func load() throws -> LiveTVPreferences { value }
        func save(_ preferences: LiveTVPreferences) throws { value = preferences }
    }

    private func channel(_ id: String, _ name: String, source: String, group: String = "US| General", number: Int = 1) -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: number, name: name, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "",
            configuredSourceID: source, groups: [group]
        )
    }

    private var rows: [LiveTVChannel] {
        [channel("a-1", "US: Marigold News HD", source: "a"), channel("b-1", "US| Marigold News", source: "b"),
         channel("a-2", "US: Juniper Sports HD", source: "a", number: 2)]
    }

    private func model(_ rows: [LiveTVChannel], store: Store, priority: [String] = ["a", "b"]) -> LiveTVModel {
        let model = LiveTVModel(channels: rows, preferencesStore: store)
        model.providerPriority = priority
        model.deduplicateChannels = true
        return model
    }

    // MARK: Hiding

    func testHidingACombinedChannelHidesItWhicheverCopyIsListed() throws {
        let store = Store()
        let first = model(rows, store: store)
        XCTAssertEqual(Set(first.visibleChannels.map(\.id)), ["a-1", "a-2"])
        XCTAssertTrue(first.hideChannel(try XCTUnwrap(first.channel(id: "a-1"))))
        XCTAssertEqual(store.value.hiddenChannelIDs, ["a-1", "b-1"])
        XCTAssertEqual(first.visibleChannels.map(\.id), ["a-2"])
        XCTAssertEqual(first.hiddenChannelEntries.map(\.id), ["a-1"], "One channel, one entry.")

        let otherOrder = model(rows, store: store, priority: ["b", "a"])
        XCTAssertEqual(otherOrder.visibleChannels.map(\.id), ["a-2"])
        try first.replaceChannels(rows.filter { $0.id != "a-1" })
        XCTAssertEqual(first.visibleChannels.map(\.id), ["a-2"], "The other provider's copy does not come back.")
    }

    func testAnOlderHideOfOneCopyKeepsTheCombinedChannel() {
        for copy in ["a-1", "b-1"] {
            let saved = LiveTVPreferences(
                favoriteIDs: [], recentChannelIDs: [], hiddenChannels: [.init(id: copy, name: "Marigold News")])
            let model = model(rows, store: Store(saved))
            XCTAssertEqual(Set(model.visibleChannels.map(\.id)), ["a-1", "a-2"], copy)
            XCTAssertTrue(model.hiddenChannelEntries.isEmpty, copy)
            XCTAssertTrue(model.hideChannel(rows[0]), copy)
            XCTAssertEqual(model.visibleChannels.map(\.id), ["a-2"], copy)
        }
    }

    func testShowingACombinedChannelAgainRestoresEveryCopy() throws {
        let store = Store()
        let model = model(rows, store: store)
        XCTAssertTrue(model.hideChannel(try XCTUnwrap(model.channel(id: "a-1"))))
        model.setScanHiddenChannelIDs(["a-1"])
        XCTAssertTrue(model.showChannel("a-1"), "The other copy still works.")
        XCTAssertEqual(Set(model.visibleChannels.map(\.id)), ["a-1", "a-2"])
        XCTAssertTrue(store.value.hiddenChannels.isEmpty)
    }

    /// Settings knows the saved rows only, not which of them are copies of one channel.
    func testRestoringEitherCopyInSettingsBringsTheChannelBack() throws {
        for copy in ["a-1", "b-1"] {
            let store = Store()
            let model = model(rows, store: store)
            XCTAssertTrue(model.hideChannel(try XCTUnwrap(model.channel(id: "a-1"))))
            store.value = store.value.restoringChannel(id: copy)
            model.reloadPreferences()
            XCTAssertEqual(Set(model.visibleChannels.map(\.id)), ["a-1", "a-2"], copy)
        }
    }

    func testAPreparedCatalogFollowsTheSameHidingRule() async throws {
        for (hidden, visible) in [(["a-1"], Set(["a-1", "a-2"])), (["a-1", "b-1"], ["a-2"])] {
            let saved = LiveTVPreferences(
                favoriteIDs: [], recentChannelIDs: [], hiddenChannels: hidden.map { .init(id: $0, name: "Marigold News") })
            let model = model([], store: Store(saved))
            await model.prepareCatalog(channels: rows)
            try model.replaceChannels(rows)
            XCTAssertEqual(Set(model.visibleChannels.map(\.id)), visible)
        }
    }

    // MARK: Editing

    func testEditsKeepACombinedChannelCombined() throws {
        let model = model(rows, store: Store())
        XCTAssertTrue(model.renameChannel("a-1", to: "Morning Channel"))
        XCTAssertEqual(Set(model.channels.map(\.id)), ["a-1", "a-2"])
        XCTAssertEqual(model.channel(id: "a-1")?.name, "Morning Channel")
        XCTAssertEqual(model.backingChannels(for: "a-1").map(\.id), ["a-1", "b-1"])

        XCTAssertTrue(model.setMetadataOverride(
            .init(name: "Morning Channel", category: "Mine", language: "fr", country: "CH"), channelID: "a-1"))
        let edited = try XCTUnwrap(model.channel(id: "a-1"))
        XCTAssertEqual(model.channels.count, 2)
        XCTAssertEqual(edited.categories, ["Mine"])
        XCTAssertEqual(edited.language, "fr")
        XCTAssertEqual(edited.country, "CH")

        XCTAssertTrue(model.setMetadataOverride(nil, channelID: "a-1"))
        XCTAssertEqual(model.channel(id: "a-1")?.name, "Marigold News")
        XCTAssertEqual(model.channel(id: "a-1")?.categories, ["US| General"])
    }

    func testAnEditNeverCombinesChannels() {
        let model = model(rows + [channel("b-2", "US| Larkspur Movies", source: "b", number: 3)], store: Store())
        XCTAssertTrue(model.renameChannel("b-2", to: "US| Juniper Sports"))
        XCTAssertEqual(Set(model.channels.map(\.id)), ["a-1", "a-2", "b-2"])
    }

    func testAnEditSavedForAnotherCopyShowsAndCanBeCleared() {
        let saved = LiveTVPreferences(
            favoriteIDs: [], recentChannelIDs: [], channelOverrides: ["b-1": .init(name: "Morning Channel", category: "Mine")])
        let store = Store(saved)
        let model = model(rows, store: store)
        XCTAssertEqual(model.channel(id: "a-1")?.name, "Morning Channel")
        XCTAssertEqual(model.channel(id: "a-1")?.categories, ["Mine"])
        XCTAssertTrue(model.renameChannel("a-1", to: nil))
        XCTAssertEqual(model.channel(id: "a-1")?.name, "Marigold News")
        XCTAssertEqual(model.channel(id: "a-1")?.categories, ["Mine"], "Other edits are kept.")
        XCTAssertTrue(model.setMetadataOverride(nil, channelID: "a-1"))
        XCTAssertTrue(store.value.channelOverrides.isEmpty)
    }

    func testRenamingInALargeLineupShowsAtOnceWithoutMatchingAgain() async throws {
        let lineup = (1...300).flatMap { number in
            [channel("a-\(number)", "US: Marigold \(number) HD", source: "a", number: number),
             channel("b-\(number)", "US| Marigold \(number)", source: "b", number: number)]
        }
        XCTAssertGreaterThan(lineup.count, LiveTVModel.synchronousDeduplicationLimit)
        let model = model(lineup, store: Store())
        await model.waitForDeduplication()
        XCTAssertEqual(model.channels.count, 300)
        let passes = await LiveTVModel.deduplicationPassCount
        XCTAssertTrue(model.renameChannel("a-7", to: "Morning Channel"))
        XCTAssertEqual(model.channel(id: "a-7")?.name, "Morning Channel")
        XCTAssertEqual(model.channels.count, 300)
        await model.waitForDeduplication()
        XCTAssertEqual(model.channels.count, 300)
        XCTAssertEqual(model.channel(id: "a-7")?.name, "Morning Channel")
        let after = await LiveTVModel.deduplicationPassCount
        XCTAssertEqual(after, passes)
    }

    func testARenameKeepsTheProvidersOrder() {
        let several = (1...4).map { channel("a-\($0)", "US: Marigold \($0)", source: "a", number: $0) }
        let model = model(several, store: Store())
        XCTAssertTrue(model.renameChannel("a-2", to: "Morning Channel"))
        XCTAssertEqual(model.channels.map(\.id), ["a-1", "a-2", "a-3", "a-4"])
    }
}

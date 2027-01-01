import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVStableChannelNumberModelTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "LiveTVStableChannelNumberModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func channel(_ id: String, providerNumber: Int) -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: providerNumber, name: "Channel \(id)", category: "News", symbol: "tv", accent: 0,
            source: .iptv, tagline: "")
    }

    private func numbers(_ model: LiveTVModel) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: model.channels.map { ($0.id, $0.number) })
    }

    func testFirstNumbersFollowTheLineupOrderNotTheProviderNumbers() throws {
        let store = LiveTVPreferencesStore(defaults: makeDefaults())
        let model = LiveTVModel(
            channels: [channel("c", providerNumber: 16_986), channel("a", providerNumber: 5), channel("b", providerNumber: 90)],
            preferencesStore: store)
        XCTAssertEqual(numbers(model), ["a": 1, "b": 2, "c": 3])
        XCTAssertEqual(try store.load().stableChannelNumbers.assignments.mapValues(\.number), ["a": 1, "b": 2, "c": 3])
    }

    func testANumberSurvivesAProviderRenumberAndAReorder() throws {
        let store = LiveTVPreferencesStore(defaults: makeDefaults())
        let model = LiveTVModel(
            channels: [channel("a", providerNumber: 16_986), channel("b", providerNumber: 16_987)], preferencesStore: store)
        XCTAssertEqual(numbers(model), ["a": 1, "b": 2])
        // The provider renumbers the same stream IDs the next day and lists them in another order.
        try model.replaceChannels([channel("b", providerNumber: 16_328), channel("a", providerNumber: 16_484)])
        XCTAssertEqual(numbers(model), ["a": 1, "b": 2])
        // A relaunch reads the same numbers from the profile's store.
        let relaunched = LiveTVModel(
            channels: [channel("b", providerNumber: 1), channel("a", providerNumber: 2)], preferencesStore: store)
        XCTAssertEqual(numbers(relaunched), ["a": 1, "b": 2])
    }

    func testANewChannelGetsTheNextFreeNumberAndARemovedOneGetsItsOldNumberBack() throws {
        let store = LiveTVPreferencesStore(defaults: makeDefaults())
        let model = LiveTVModel(
            channels: [channel("a", providerNumber: 1), channel("b", providerNumber: 2), channel("c", providerNumber: 3)],
            preferencesStore: store)
        try model.replaceChannels([channel("a", providerNumber: 1), channel("c", providerNumber: 2), channel("d", providerNumber: 3)])
        XCTAssertEqual(numbers(model), ["a": 1, "c": 3, "d": 4], "A removed channel's number is not reused")
        try model.replaceChannels([
            channel("a", providerNumber: 1), channel("b", providerNumber: 2), channel("c", providerNumber: 3),
            channel("d", providerNumber: 4)
        ])
        XCTAssertEqual(numbers(model), ["a": 1, "b": 2, "c": 3, "d": 4])
    }

    func testCatalogReplacementAndTheBackgroundPreparationUseTheSameNumbers() async throws {
        let model = LiveTVModel(
            channels: [channel("a", providerNumber: 1)], preferencesStore: LiveTVPreferencesStore(defaults: makeDefaults()))
        let next = [channel("z", providerNumber: 1), channel("a", providerNumber: 2)]
        await model.prepareCatalog(channels: next)
        try model.replaceCatalog(channels: next, programs: [])
        XCTAssertEqual(numbers(model), ["a": 1, "z": 2])
        XCTAssertEqual(model.preparedInstallCount, 1, "The prepared build matches the numbered lineup")
    }

    func testEachProfileHasItsOwnNumbers() throws {
        let defaults = makeDefaults()
        let owner = LiveTVModel(
            channels: [channel("a", providerNumber: 1), channel("b", providerNumber: 2)],
            preferencesStore: LiveTVPreferencesStore(defaults: defaults))
        let guest = LiveTVModel(
            channels: [channel("b", providerNumber: 1), channel("a", providerNumber: 2)],
            preferencesStore: LiveTVPreferencesStore(defaults: defaults, namespace: "guest"))
        XCTAssertEqual(numbers(owner), ["a": 1, "b": 2])
        XCTAssertEqual(numbers(guest), ["b": 1, "a": 2])
    }

    func testSavingOtherPreferencesKeepsTheNumbers() throws {
        let store = LiveTVPreferencesStore(defaults: makeDefaults())
        let model = LiveTVModel(
            channels: [channel("a", providerNumber: 1), channel("b", providerNumber: 2)], preferencesStore: store)
        model.toggleFavorite("b")
        XCTAssertEqual(try store.load().stableChannelNumbers.number(for: "b"), 2)
        XCTAssertEqual(try store.load().favoriteIDs, ["b"])
    }

    func testANumberAMergedPeerAssignedIsNotOverwrittenByTheModelsNextSave() throws {
        let store = LiveTVPreferencesStore(defaults: makeDefaults())
        let model = LiveTVModel(
            channels: [channel("a", providerNumber: 1), channel("b", providerNumber: 2)], preferencesStore: store)
        var stored = try store.load()
        stored.stableChannelNumbers = stored.stableChannelNumbers.merging(assignments: ["peer": .init(number: 9, assignedAt: 1)])
        try store.save(stored)
        model.toggleFavorite("a")
        XCTAssertEqual(try store.load().stableChannelNumbers.number(for: "peer"), 9)
    }

    func testNumberingANewLineupKeepsPreferencesSavedSinceTheModelLoaded() throws {
        let store = LiveTVPreferencesStore(defaults: makeDefaults())
        let model = LiveTVModel(channels: [channel("a", providerNumber: 1)], preferencesStore: store)
        // Settings, or another device's sync, saves a favourite and a hidden channel while this model is open.
        try store.save(LiveTVPreferences(
            favoriteIDs: ["a"], hiddenChannels: [LiveTVHiddenChannel(id: "hidden", name: "Hidden")],
            stableChannelNumbers: try store.load().stableChannelNumbers))
        try model.replaceChannels([channel("a", providerNumber: 1), channel("b", providerNumber: 2)])
        let saved = try store.load()
        XCTAssertEqual(saved.favoriteIDs, ["a"])
        XCTAssertEqual(saved.hiddenChannelIDs, ["hidden"])
        XCTAssertEqual(saved.stableChannelNumbers.number(for: "b"), 2)
    }

    func testChannelsBeyondTheSavedNumbersFollowThemInsteadOfSharingOne() {
        let saved = LiveTVStableChannelNumbers(assignments: [
            "a": .init(number: 1, assignedAt: 1), "b": .init(number: 2, assignedAt: 1), "gone": .init(number: 3, assignedAt: 1)
        ])
        let lineup = [
            channel("x", providerNumber: 2), channel("a", providerNumber: 7), channel("y", providerNumber: 1),
            channel("b", providerNumber: 9)
        ]
        let numbered = LiveTVModel.renumbered(lineup, using: saved)
        XCTAssertEqual(numbered.map(\.number), [5, 1, 4, 2])
        XCTAssertEqual(LiveTVModel.renumbered(numbered, using: saved), numbered, "Numbering again changes nothing")
        // Provider numbers already past the saved ones are kept.
        let past = [channel("a", providerNumber: 1), channel("x", providerNumber: 40)]
        XCTAssertEqual(LiveTVModel.renumbered(past, using: saved).map(\.number), [1, 40])
        // The rows shown before the rest of the lineup loads already have the numbers they keep.
        XCTAssertEqual(LiveTVModel.renumbered([lineup[0]], using: saved), [numbered[0]])
    }

    func testAModelWithoutAPreferencesStoreShowsTheNumbersItWasGiven() {
        let model = LiveTVModel(channels: [channel("a", providerNumber: 101)])
        XCTAssertEqual(numbers(model), ["a": 101])
    }
}

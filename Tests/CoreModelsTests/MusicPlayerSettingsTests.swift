import XCTest
@testable import CoreModels

final class MusicPlayerSettingsStoreTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "MusicPlayerSettingsStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testDefaultsWhenEmpty() {
        let store = MusicPlayerSettingsStore(defaults: makeDefaults())
        XCTAssertEqual(store.loadAppearance(), .default)
        XCTAssertEqual(store.loadAppearance(), .matchTheme)
        XCTAssertFalse(store.loadShowTrackDetails())
    }

    func testAppearanceRoundTripForEveryCase() {
        let defaults = makeDefaults()
        let store = MusicPlayerSettingsStore(defaults: defaults)
        for appearance in MusicPlayerAppearance.allCases {
            store.saveAppearance(appearance)
            XCTAssertEqual(store.loadAppearance(), appearance, "\(appearance) did not round-trip")
            XCTAssertEqual(MusicPlayerSettingsStore(defaults: defaults).loadAppearance(), appearance)
        }
    }

    func testShowTrackDetailsRoundTrip() {
        let defaults = makeDefaults()
        let store = MusicPlayerSettingsStore(defaults: defaults)
        store.saveShowTrackDetails(true)
        XCTAssertTrue(store.loadShowTrackDetails())
        XCTAssertTrue(MusicPlayerSettingsStore(defaults: defaults).loadShowTrackDetails())
        store.saveShowTrackDetails(false)
        XCTAssertFalse(store.loadShowTrackDetails())
        XCTAssertFalse(MusicPlayerSettingsStore(defaults: defaults).loadShowTrackDetails())
    }

    func testCorruptAppearanceFallsBackToDefault() {
        let defaults = makeDefaults()
        defaults.set("not-a-real-appearance", forKey: MusicPlayerAppearance.storageKey)
        XCTAssertEqual(MusicPlayerSettingsStore(defaults: defaults).loadAppearance(), .default)
    }

    func testPrimaryProfileUsesLegacyKeys() {
        let defaults = makeDefaults()
        defaults.set(MusicPlayerAppearance.pureBlack.rawValue, forKey: "musicPlayerAppearance")
        defaults.set(true, forKey: "musicShowTrackDetails")

        let store = MusicPlayerSettingsStore(defaults: defaults, namespace: nil)
        XCTAssertEqual(store.loadAppearance(), .pureBlack, "primary profile should read the legacy appearance key")
        XCTAssertTrue(store.loadShowTrackDetails(), "primary profile should read the legacy show-details key")
    }

    func testNamespaceIsolatesProfiles() {
        let defaults = makeDefaults()
        let primary = MusicPlayerSettingsStore(defaults: defaults, namespace: nil)
        let alice = MusicPlayerSettingsStore(defaults: defaults, namespace: "alice")
        let bob = MusicPlayerSettingsStore(defaults: defaults, namespace: "bob")

        primary.saveAppearance(.dark)
        primary.saveShowTrackDetails(false)
        alice.saveAppearance(.light)
        alice.saveShowTrackDetails(true)
        bob.saveAppearance(.pureBlack)
        bob.saveShowTrackDetails(false)

        XCTAssertEqual(primary.loadAppearance(), .dark)
        XCTAssertFalse(primary.loadShowTrackDetails())
        XCTAssertEqual(alice.loadAppearance(), .light)
        XCTAssertTrue(alice.loadShowTrackDetails())
        XCTAssertEqual(bob.loadAppearance(), .pureBlack)
        XCTAssertFalse(bob.loadShowTrackDetails())

        XCTAssertEqual(defaults.string(forKey: "musicPlayerAppearance.alice"), MusicPlayerAppearance.light.rawValue)
        XCTAssertEqual(defaults.string(forKey: "musicPlayerAppearance"), MusicPlayerAppearance.dark.rawValue)
    }

    @MainActor
    func testModelPersistsOnChange() {
        let defaults = makeDefaults()
        let model = MusicPlayerSettingsModel(store: MusicPlayerSettingsStore(defaults: defaults))
        XCTAssertEqual(model.appearance, .default)
        XCTAssertFalse(model.showTrackDetails)

        model.appearance = .pureBlack
        model.showTrackDetails = true

        let reloaded = MusicPlayerSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.loadAppearance(), .pureBlack)
        XCTAssertTrue(reloaded.loadShowTrackDetails())
    }
}

import XCTest
@testable import CoreModels

/// Up Next "Always show" defaults OFF, round-trips, and decodes to OFF from
/// payloads written before it existed, so upgrades keep today's behaviour.
final class UpNextAlwaysShowSettingsTests: XCTestCase {
    private func makeStore() -> (PlaybackSettingsStore, UserDefaults) {
        let suite = "UpNextAlwaysShowSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (PlaybackSettingsStore(defaults: defaults), defaults)
    }

    func testDefaultKeepsCurrentBehaviour() {
        XCTAssertFalse(PlaybackSettings.default.upNextAlwaysShow)
    }

    func testRoundTripsFlag() {
        let (store, _) = makeStore()
        var settings = store.load()
        settings.upNextAlwaysShow = true
        store.save(settings)
        XCTAssertTrue(store.load().upNextAlwaysShow)
        XCTAssertTrue(store.load().showUpNextCard, "Unrelated fields stay intact")
    }

    func testLegacyPayloadDecodesToOff() throws {
        let (store, defaults) = makeStore()
        let key = SettingsKey.scoped("com.plozz.playbackSettings", namespace: nil)
        let legacy = try JSONSerialization.data(withJSONObject: ["skipIntros": "on", "showUpNextCard": false])
        defaults.set(legacy, forKey: key)
        let loaded = store.load()
        XCTAssertFalse(loaded.showUpNextCard, "Existing fields still decode")
        XCTAssertFalse(loaded.upNextAlwaysShow)
    }
}

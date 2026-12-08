import XCTest
@testable import CoreModels

/// "Show controls when skipping" defaults ON, round-trips, and decodes to ON from
/// payloads written before it existed, so upgrades keep today's behaviour.
final class ShowControlsOnSkipSettingsTests: XCTestCase {
    private func makeStore() -> (PlaybackSettingsStore, UserDefaults) {
        let suite = "ShowControlsOnSkipSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (PlaybackSettingsStore(defaults: defaults), defaults)
    }

    func testDefaultKeepsCurrentBehaviour() {
        XCTAssertTrue(PlaybackSettings.default.showsControlsOnSkip)
    }

    func testRoundTripsFlag() {
        let (store, _) = makeStore()
        var settings = store.load()
        settings.showsControlsOnSkip = false
        store.save(settings)
        XCTAssertFalse(store.load().showsControlsOnSkip)
        XCTAssertTrue(store.load().seekWithoutPausing, "Unrelated fields stay intact")
    }

    func testLegacyPayloadDecodesToOn() throws {
        let (store, defaults) = makeStore()
        let key = SettingsKey.scoped("com.plozz.playbackSettings", namespace: nil)
        let legacy = try JSONSerialization.data(withJSONObject: ["skipIntros": "on", "seekWithoutPausing": false])
        defaults.set(legacy, forKey: key)
        let loaded = store.load()
        XCTAssertFalse(loaded.seekWithoutPausing, "Existing fields still decode")
        XCTAssertTrue(loaded.showsControlsOnSkip)
    }
}

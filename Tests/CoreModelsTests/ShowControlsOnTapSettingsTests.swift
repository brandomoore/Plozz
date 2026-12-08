import XCTest
@testable import CoreModels

/// "Show controls on tap" defaults ON, round-trips, decodes to ON from older
/// payloads, and only takes effect while seeking without pausing is on.
final class ShowControlsOnTapSettingsTests: XCTestCase {
    func testDefaultKeepsCurrentBehaviour() {
        XCTAssertTrue(PlaybackSettings.default.showsControlsOnTap)
        XCTAssertTrue(PlaybackSettings.default.tapRevealsControls)
    }

    func testTapOptionAppliesOnlyWhileSeekingWithoutPausing() {
        var settings = PlaybackSettings.default
        settings.showsControlsOnTap = false
        XCTAssertFalse(settings.tapRevealsControls)
        settings.seekWithoutPausing = false
        XCTAssertTrue(settings.tapRevealsControls, "A hidden option must not change behaviour.")
    }

    func testRoundTripsAndDecodesLegacyPayloads() throws {
        let suite = "ShowControlsOnTapSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let store = PlaybackSettingsStore(defaults: defaults)
        var settings = store.load()
        settings.showsControlsOnTap = false
        store.save(settings)
        XCTAssertFalse(store.load().showsControlsOnTap)

        let key = SettingsKey.scoped("com.plozz.playbackSettings", namespace: nil)
        defaults.set(try JSONSerialization.data(withJSONObject: ["skipIntros": "on"]), forKey: key)
        XCTAssertTrue(store.load().showsControlsOnTap)
    }
}

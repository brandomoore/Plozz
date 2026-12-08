import XCTest
@testable import CoreModels

/// "Show controls on tap" defaults ON, round-trips independently of seeking
/// without pausing, and decodes to ON from older payloads.
final class ShowControlsOnTapSettingsTests: XCTestCase {
    func testDefaultKeepsCurrentBehaviour() {
        XCTAssertTrue(PlaybackSettings.default.showsControlsOnTap)
    }

    func testTapOptionIsIndependentOfSeekingWithoutPausing() {
        var settings = PlaybackSettings.default
        settings.showsControlsOnTap = false
        settings.seekWithoutPausing = false
        XCTAssertFalse(settings.showsControlsOnTap)
        XCTAssertFalse(settings.seekWithoutPausing)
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

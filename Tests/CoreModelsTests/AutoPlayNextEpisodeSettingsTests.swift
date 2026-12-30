import XCTest
@testable import CoreModels

final class AutoPlayNextEpisodeSettingsTests: XCTestCase {

    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "AutoPlayNextEpisodeSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    func testDefaultIsAutoPlayOn() {
        XCTAssertTrue(PlaybackSettings.default.autoPlayNextEpisode,
                      "Default must keep advancing — the setting only ever takes that away")
    }

    func testRoundTripsFlag() {
        let (defaults, _) = makeDefaults()
        let store = PlaybackSettingsStore(defaults: defaults)
        var settings = store.load()
        settings.autoPlayNextEpisode = false
        store.save(settings)
        XCTAssertFalse(store.load().autoPlayNextEpisode)
        XCTAssertTrue(store.load().showUpNextCard, "Unrelated fields stay intact")
        XCTAssertEqual(store.load().skipIntros, PlaybackSettings.default.skipIntros, "Unrelated fields stay intact")
    }

    func testLegacyPayloadWithoutFieldDecodesToOn() throws {
        let (defaults, _) = makeDefaults()
        let key = SettingsKey.scoped("com.plozz.playbackSettings", namespace: nil)
        let legacy = try JSONSerialization.data(
            withJSONObject: ["skipIntros": "on", "showUpNextCard": false])
        defaults.set(legacy, forKey: key)

        let loaded = PlaybackSettingsStore(defaults: defaults).load()
        XCTAssertEqual(loaded.skipIntros, .on)
        XCTAssertFalse(loaded.showUpNextCard, "Existing fields still decode")
        XCTAssertTrue(loaded.autoPlayNextEpisode,
                      "Missing field must default to ON so an upgrade behaves exactly as before")
    }

    func testAutoPlayAndUpNextCardAreIndependent() {
        let (defaults, _) = makeDefaults()
        let store = PlaybackSettingsStore(defaults: defaults)

        for (autoPlay, card) in [(true, true), (true, false), (false, true), (false, false)] {
            var settings = PlaybackSettings.default
            settings.autoPlayNextEpisode = autoPlay
            settings.showUpNextCard = card
            store.save(settings)

            let loaded = store.load()
            XCTAssertEqual(loaded.autoPlayNextEpisode, autoPlay, "autoPlay=\(autoPlay) card=\(card)")
            XCTAssertEqual(loaded.showUpNextCard, card, "autoPlay=\(autoPlay) card=\(card)")
        }
    }

    func testPerProfileNamespacingIsIndependent() {
        let (defaults, _) = makeDefaults()
        let primary = PlaybackSettingsStore(defaults: defaults, namespace: nil)
        let guest = PlaybackSettingsStore(defaults: defaults, namespace: "guest-profile")

        var off = PlaybackSettings.default
        off.autoPlayNextEpisode = false
        guest.save(off)

        XCTAssertFalse(guest.load().autoPlayNextEpisode, "Guest profile is OFF")
        XCTAssertTrue(primary.load().autoPlayNextEpisode, "Primary profile is unaffected")
    }

    func testPlaylistAutoplayDefaultsOnAndIsIndependentPerProfile() throws {
        let (defaults, _) = makeDefaults()
        let primary = PlaybackSettingsStore(defaults: defaults)
        let guest = PlaybackSettingsStore(defaults: defaults, namespace: "playlist-guest")

        XCTAssertTrue(primary.load().autoPlayNextPlaylistItem)
        var guestSettings = guest.load()
        guestSettings.autoPlayNextPlaylistItem = false
        guestSettings.autoPlayNextEpisode = true
        guest.save(guestSettings)

        XCTAssertFalse(guest.load().autoPlayNextPlaylistItem)
        XCTAssertTrue(guest.load().autoPlayNextEpisode)
        XCTAssertTrue(primary.load().autoPlayNextPlaylistItem)

        let legacy = try JSONSerialization.data(withJSONObject: ["autoPlayNextEpisode": false])
        defaults.set(legacy, forKey: SettingsKey.scoped("com.plozz.playbackSettings", namespace: nil))
        XCTAssertTrue(primary.load().autoPlayNextPlaylistItem)
        XCTAssertFalse(primary.load().autoPlayNextEpisode)
    }
}

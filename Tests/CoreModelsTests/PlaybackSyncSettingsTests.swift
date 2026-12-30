import XCTest
@testable import CoreModels

final class PlaybackSyncSettingsTests: XCTestCase {

    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "PlaybackSyncSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    func testDefaultIsSyncOn() {
        XCTAssertTrue(PlaybackSettings.default.syncWatchAcrossServers,
                      "Default must preserve today's cross-server fan-out")
    }

    func testRemoteTapSettingMigratesOnAndPersistsIndependentlyOfSeeking() throws {
        var settings = try JSONDecoder().decode(PlaybackSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(settings.showsControlsOnTap)
        settings.showsControlsOnTap = false
        let restored = try JSONDecoder().decode(PlaybackSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertFalse(restored.showsControlsOnTap)
        XCTAssertTrue(restored.seekWithoutPausing)
    }

    func testRoundTripsSyncFlag() {
        let (defaults, _) = makeDefaults()
        let store = PlaybackSettingsStore(defaults: defaults)
        var settings = store.load()
        settings.syncWatchAcrossServers = false
        store.save(settings)
        XCTAssertFalse(store.load().syncWatchAcrossServers)
        XCTAssertEqual(store.load().skipIntros, PlaybackSettings.default.skipIntros, "Unrelated fields stay intact")
    }

    func testLegacyPayloadWithoutFieldDecodesToOn() throws {
        let (defaults, _) = makeDefaults()
        let key = SettingsKey.scoped("com.plozz.playbackSettings", namespace: nil)
        let legacy = try JSONSerialization.data(withJSONObject: ["skipIntros": "on"])
        defaults.set(legacy, forKey: key)

        let store = PlaybackSettingsStore(defaults: defaults)
        let loaded = store.load()
        XCTAssertEqual(loaded.skipIntros, .on)
        XCTAssertTrue(loaded.syncWatchAcrossServers,
                      "Missing field must default to ON so upgrades keep syncing")
    }

    func testPerProfileNamespacingIsIndependent() {
        let (defaults, _) = makeDefaults()
        let primary = PlaybackSettingsStore(defaults: defaults, namespace: nil)
        let guestNS = "guest-profile"
        let guest = PlaybackSettingsStore(defaults: defaults, namespace: guestNS)

        var off = PlaybackSettings.default
        off.syncWatchAcrossServers = false
        guest.save(off)

        XCTAssertFalse(guest.load().syncWatchAcrossServers, "Guest profile is OFF")
        XCTAssertTrue(primary.load().syncWatchAcrossServers, "Primary profile is unaffected (still default ON)")
    }

    func testStaticReaderSeesPersistedValueOffMain() {
        let (defaults, _) = makeDefaults()
        let ns = "p1"
        XCTAssertTrue(PlaybackSettingsStore.currentSyncAcrossServers(defaults: defaults, namespace: ns))

        var off = PlaybackSettings.default
        off.syncWatchAcrossServers = false
        PlaybackSettingsStore(defaults: defaults, namespace: ns).save(off)

        XCTAssertFalse(PlaybackSettingsStore.currentSyncAcrossServers(defaults: defaults, namespace: ns),
                       "Static reader must observe the freshly persisted OFF value")
    }

    // MARK: Audio-language preference (migration from the legacy boolean)

    func testDefaultAudioPreferenceIsOriginal() {
        XCTAssertEqual(PlaybackSettings.default.audioLanguagePreference, .original,
                       "Default preserves today's prefer-original behaviour")
    }

    func testLegacyPreferOriginalTrueMigratesToOriginal() throws {
        let (defaults, _) = makeDefaults()
        let key = SettingsKey.scoped("com.plozz.playbackSettings", namespace: nil)
        let legacy = try JSONSerialization.data(withJSONObject: ["preferOriginalLanguageAudio": true])
        defaults.set(legacy, forKey: key)

        let loaded = PlaybackSettingsStore(defaults: defaults).load()
        XCTAssertEqual(loaded.audioLanguagePreference, .original,
                       "Legacy prefer-original=true maps to .original")
    }

    func testLegacyPreferOriginalFalseMigratesToDevice() throws {
        let (defaults, _) = makeDefaults()
        let key = SettingsKey.scoped("com.plozz.playbackSettings", namespace: nil)
        let legacy = try JSONSerialization.data(withJSONObject: ["preferOriginalLanguageAudio": false])
        defaults.set(legacy, forKey: key)

        let loaded = PlaybackSettingsStore(defaults: defaults).load()
        XCTAssertEqual(loaded.audioLanguagePreference, .device,
                       "Legacy prefer-original=false maps to .device")
    }

    func testAudioPreferenceRoundTripsAndPrefersNewKeyOverLegacy() throws {
        let (defaults, _) = makeDefaults()
        let store = PlaybackSettingsStore(defaults: defaults)
        var settings = store.load()
        settings.audioLanguagePreference = .language("en")
        store.save(settings)
        XCTAssertEqual(store.load().audioLanguagePreference, .language("en"))

        let key = SettingsKey.scoped("com.plozz.playbackSettings", namespace: nil)
        let both = try JSONSerialization.data(withJSONObject: [
            "audioLanguagePreference": "lang:ko",
            "preferOriginalLanguageAudio": true
        ])
        defaults.set(both, forKey: key)
        XCTAssertEqual(store.load().audioLanguagePreference, .language("ko"),
                       "The new preference key takes precedence over the legacy bool")
    }

    func testMissingAudioFieldDefaultsToOriginal() throws {
        let (defaults, _) = makeDefaults()
        let key = SettingsKey.scoped("com.plozz.playbackSettings", namespace: nil)
        let legacy = try JSONSerialization.data(withJSONObject: ["skipIntros": "on"])
        defaults.set(legacy, forKey: key)
        XCTAssertEqual(PlaybackSettingsStore(defaults: defaults).load().audioLanguagePreference, .original,
                       "Missing audio field defaults to .original")
    }
}

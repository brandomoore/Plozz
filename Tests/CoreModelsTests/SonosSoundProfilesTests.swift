import CoreModels
import XCTest

final class SonosSoundProfilesTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "SonosSoundProfilesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testRoundTripsThroughStore() {
        let store = SonosSoundProfilesStore(defaults: makeDefaults())
        XCTAssertEqual(store.load(), .default)

        var profiles = SonosSoundProfiles(selectedPlayerID: "RINCON_1", selectedRoomName: "Living Room")
        profiles.showFormatLabel = false
        profiles.changes[.movies] = [
            SonosProfileChange(setting: .speechEnhancement, value: 3),
            SonosProfileChange(setting: nil)
        ]
        profiles.nightSchedule = SonosNightSchedule(isEnabled: true, startMinutes: 1320, endMinutes: 420)
        profiles.before = SonosSettingsSnapshot([.volume: 12, .subLevel: -2])
        store.save(profiles)

        let loaded = store.load()
        XCTAssertEqual(loaded, profiles)
        XCTAssertEqual(loaded.before?.values[.subLevel], -2)
        XCTAssertEqual(loaded.changes(for: .tvShows), [])
        XCTAssertTrue(loaded.isSetUp)
    }

    func testProfilePreferencesAreScopedWhileRoomSelectionIsDeviceScoped() {
        let defaults = makeDefaults()
        let primary = SonosSoundProfilesStore(defaults: defaults)
        let secondary = SonosSoundProfilesStore(defaults: defaults, namespace: "profile-b")
        primary.save(SonosSoundProfiles(
            selectedPlayerID: "RINCON_LIVING",
            selectedRoomName: "Living Room",
            showVolumeOnScreen: false,
            formatLabelMode: .never,
            changes: [.movies: [SonosProfileChange(setting: .subLevel, value: -4)]],
            nightSchedule: SonosNightSchedule(isEnabled: true, startMinutes: 23 * 60, endMinutes: 6 * 60)
        ))

        let loadedSecondary = secondary.load()
        XCTAssertEqual(loadedSecondary.selectedPlayerID, "RINCON_LIVING", "physical speaker is shared by device")
        XCTAssertEqual(loadedSecondary.selectedRoomName, "Living Room")
        XCTAssertTrue(loadedSecondary.showVolumeOnScreen, "volume overlay preference is per-profile")
        XCTAssertEqual(loadedSecondary.formatLabelMode, .whenItChanges, "format label preference is per-profile")
        XCTAssertTrue(loadedSecondary.changes(for: .movies).isEmpty, "sound profile changes are per-profile")
        XCTAssertFalse(loadedSecondary.nightSchedule.isEnabled, "night schedule is per-profile")

        secondary.update {
            $0.formatLabelMode = .always
            $0.changes[.movies] = [SonosProfileChange(setting: .bass, value: 3)]
        }
        XCTAssertEqual(primary.load().formatLabelMode, .never)
        XCTAssertEqual(primary.load().changes(for: .movies).first?.setting, .subLevel)
        XCTAssertEqual(secondary.load().formatLabelMode, .always)
        XCTAssertEqual(secondary.load().changes(for: .movies).first?.setting, .bass)
    }

    func testClearAllWipesDeviceSelectionAndAllProfileNamespaces() {
        let defaults = makeDefaults()
        let primary = SonosSoundProfilesStore(defaults: defaults)
        let secondary = SonosSoundProfilesStore(defaults: defaults, namespace: "profile-2")
        primary.save(SonosSoundProfiles(
            selectedPlayerID: "RINCON_1",
            selectedRoomName: "Living Room",
            changes: [.movies: [SonosProfileChange(setting: .subLevel, value: -2)]]
        ))
        secondary.update {
            $0.showVolumeOnScreen = false
            $0.changes[.tvShows] = [SonosProfileChange(setting: .bass, value: 4)]
        }
        defaults.set(Data("disabled".utf8), forKey: SettingsKey.scoped(SonosSoundProfilesStore.disabledStorageKey, namespace: "profile-2"))

        SonosSoundProfilesStore.clearAll(defaults: defaults, profileIDs: ["profile-2"])

        XCTAssertEqual(primary.load(), .default)
        XCTAssertEqual(secondary.load(), .default)
        XCTAssertNil(defaults.data(forKey: SettingsKey.scoped(SonosSoundProfilesStore.disabledStorageKey, namespace: "profile-2")))
    }

    func testCorruptDataFallsBackToDefault() {
        let defaults = makeDefaults()
        defaults.set(Data("nope".utf8), forKey: SonosSoundProfilesStore.storageKey)
        XCTAssertEqual(SonosSoundProfilesStore(defaults: defaults).load(), .default)
    }

    func testNightScheduleWrapsPastMidnight() {
        let schedule = SonosNightSchedule(isEnabled: true, startMinutes: 22 * 60, endMinutes: 7 * 60)
        XCTAssertTrue(schedule.contains(minuteOfDay: 23 * 60))
        XCTAssertTrue(schedule.contains(minuteOfDay: 0))
        XCTAssertTrue(schedule.contains(minuteOfDay: 6 * 60 + 59))
        XCTAssertFalse(schedule.contains(minuteOfDay: 7 * 60))
        XCTAssertFalse(schedule.contains(minuteOfDay: 12 * 60))
    }

    func testNightScheduleSameDayAndDisabled() {
        var schedule = SonosNightSchedule(isEnabled: true, startMinutes: 60, endMinutes: 120)
        XCTAssertTrue(schedule.contains(minuteOfDay: 90))
        XCTAssertFalse(schedule.contains(minuteOfDay: 120))
        schedule.isEnabled = false
        XCTAssertFalse(schedule.contains(minuteOfDay: 90))
        XCTAssertFalse(SonosNightSchedule(isEnabled: true, startMinutes: 60, endMinutes: 60).contains(minuteOfDay: 60))
    }

    func testChangeValuesAreClampedToSettingRange() {
        XCTAssertEqual(SonosProfileChange(setting: .subLevel, value: 99).value, 15)
        XCTAssertEqual(SonosProfileChange(setting: .nightMode, value: -3).value, 0)
        XCTAssertTrue(SonosSetting.nightMode.isToggle)
        XCTAssertTrue(SonosSetting.subLevel.isSigned)
    }

    func testNewSettingsHaveTheMocksRanges() {
        XCTAssertEqual(SonosSetting.bass.range, -10...10)
        XCTAssertEqual(SonosSetting.heightLevel.range, -10...10)
        XCTAssertEqual(SonosSetting.volume.range, 0...100)
        XCTAssertTrue(SonosSetting.loudness.isToggle && SonosSetting.trueplay.isToggle)
        XCTAssertTrue(SonosSetting.musicSurroundMode.isTwoState && !SonosSetting.musicSurroundMode.isToggle)
        XCTAssertEqual(SonosProfileChange(setting: .treble, value: 40).value, 10)
    }

    func testFormatLabelModeRoundTripsAndKeepsTheOnOffFlag() throws {
        var profiles = SonosSoundProfiles()
        XCTAssertEqual(profiles.formatLabelMode, .whenItChanges)
        profiles.formatLabelMode = .never
        XCTAssertFalse(profiles.showFormatLabel)
        profiles.showFormatLabel = true
        XCTAssertEqual(profiles.formatLabelMode, .whenItChanges)
        profiles.formatLabelMode = .always
        let decoded = try JSONDecoder().decode(SonosSoundProfiles.self, from: JSONEncoder().encode(profiles))
        XCTAssertEqual(decoded.formatLabelMode, .always)
    }

    func testLegacyVolumeLimitNormalizesIntoUnifiedVolumeSetting() throws {
        let night = [SonosProfileChange(setting: .volume, value: 30), SonosProfileChange(setting: .volumeLimit, value: 15)]
        let profiles = SonosSoundProfiles(changes: [.night: night])
        let decoded = try JSONDecoder().decode(SonosSoundProfiles.self, from: JSONEncoder().encode(profiles))
        XCTAssertEqual(decoded.changes(for: .night).map(\.setting), [.volume])
        XCTAssertEqual(decoded.changes(for: .night).first?.value, 15)
    }

    func testOlderProfilesWithOnlyTheOnOffFlagStillDecode() throws {
        let json = #"{"showVolumeOnScreen":true,"showFormatLabel":false,"changes":{"night":[{"id":"\#(UUID().uuidString)","setting":"volumeLimit","value":20}]}}"#
        let decoded = try JSONDecoder().decode(SonosSoundProfiles.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.formatLabelMode, .never)
        XCTAssertEqual(decoded.changes(for: .night).first?.setting, .volume)
        XCTAssertEqual(decoded.changes(for: .night).first?.value, 20)
    }

    func testSettingsSearchCatalogIncludesSonosForAdultTVOnly() {
        let tvAdult = SettingsSearchCatalog.entries(on: .television, isKids: false)
        let tvKids = SettingsSearchCatalog.entries(on: .television, isKids: true)
        let mobileAdult = SettingsSearchCatalog.entries(on: .phone, isKids: false)
        XCTAssertTrue(tvAdult.contains { $0.id == "experimental-sonos" })
        XCTAssertTrue(tvAdult.contains { $0.id == "sonos-sound-profiles" })
        XCTAssertFalse(tvKids.contains { $0.id == "experimental-sonos" || $0.id == "sonos-sound-profiles" })
        XCTAssertFalse(mobileAdult.contains { $0.id == "experimental-sonos" || $0.id == "sonos-sound-profiles" })
    }
}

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

    func testStoresAreScopedPerProfile() {
        let defaults = makeDefaults()
        let primary = SonosSoundProfilesStore(defaults: defaults)
        let other = SonosSoundProfilesStore(defaults: defaults, namespace: "kid")
        primary.save(SonosSoundProfiles(selectedPlayerID: "A"))
        XCTAssertNil(other.load().selectedPlayerID)
        other.update { $0.selectedPlayerID = "B" }
        XCTAssertEqual(primary.load().selectedPlayerID, "A")
        XCTAssertEqual(other.load().selectedPlayerID, "B")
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
        XCTAssertEqual(SonosSetting.volumeLimit.range, 0...100)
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

    func testANightStartVolumeStaysApartFromTheLimitOnceSaved() throws {
        let night = [SonosProfileChange(setting: .volume, value: 15), SonosProfileChange(setting: .volumeLimit, value: 30)]
        let profiles = SonosSoundProfiles(changes: [.night: night])
        let decoded = try JSONDecoder().decode(SonosSoundProfiles.self, from: JSONEncoder().encode(profiles))
        XCTAssertEqual(decoded.changes(for: .night), night)
    }

    func testOlderProfilesWithOnlyTheOnOffFlagStillDecode() throws {
        let json = #"{"showVolumeOnScreen":true,"showFormatLabel":false,"changes":{"night":[{"id":"\#(UUID().uuidString)","setting":"volume","value":20}]}}"#
        let decoded = try JSONDecoder().decode(SonosSoundProfiles.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.formatLabelMode, .never)
        // night's volume row was the limit
        XCTAssertEqual(decoded.changes(for: .night).first?.setting, .volumeLimit)
    }
}

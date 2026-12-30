import CoreModels
import XCTest
@testable import FeaturePlayback

final class SonosPlaybackStartTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(hour: Int, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2025, month: 3, day: 4, hour: hour, minute: minute))!
    }

    private func profiles(
        room: String? = "RINCON_1",
        night: SonosNightSchedule = SonosNightSchedule(),
        changes: [SonosProfileKind: [SonosProfileChange]] = [:]
    ) -> SonosSoundProfiles {
        SonosSoundProfiles(
            selectedPlayerID: room, showVolumeOnScreen: false, formatLabelMode: .never,
            changes: changes, nightSchedule: night
        )
    }

    func testNotSetUpHasNoPlan() {
        XCTAssertNil(SonosPlaybackStart.plan(profiles: profiles(room: nil), kind: .movies, at: date(hour: 12), calendar: calendar))
    }

    func testTitleKindIsAppliedWhenItHasChanges() throws {
        let p = profiles(changes: [.movies: [SonosProfileChange(setting: .speechEnhancement, value: 2)]])
        let plan = try XCTUnwrap(SonosPlaybackStart.plan(profiles: p, kind: .movies, at: date(hour: 12), calendar: calendar))
        XCTAssertEqual(plan.appliedKind, .movies)
        XCTAssertEqual(plan.titleChanges, [SonosPlaybackChange(setting: .speechEnhancement, value: 2)])
        XCTAssertFalse(plan.isNightActive)
        XCTAssertFalse(plan.showsVolume)
        XCTAssertFalse(plan.showsFormat)
    }

    func testKindWithoutChangesAndNightOffAppliesNothing() throws {
        let p = profiles(changes: [.movies: [SonosProfileChange(setting: .speechEnhancement, value: 2)]])
        let plan = try XCTUnwrap(SonosPlaybackStart.plan(profiles: p, kind: .tvShows, at: date(hour: 12), calendar: calendar))
        XCTAssertNil(plan.appliedKind)
    }

    func testNightWinsInsideItsWindowAndWrapsPastMidnight() throws {
        let night = SonosNightSchedule(isEnabled: true, startMinutes: 22 * 60, endMinutes: 7 * 60)
        let p = profiles(night: night, changes: [.movies: [SonosProfileChange(setting: .speechEnhancement, value: 2)]])
        for hour in [23, 2] {
            let plan = try XCTUnwrap(SonosPlaybackStart.plan(profiles: p, kind: .movies, at: date(hour: hour), calendar: calendar))
            XCTAssertEqual(plan.appliedKind, .night, "hour \(hour)")
            XCTAssertTrue(plan.isNightActive)
        }
        let day = try XCTUnwrap(SonosPlaybackStart.plan(profiles: p, kind: .movies, at: date(hour: 12), calendar: calendar))
        XCTAssertEqual(day.appliedKind, .movies)
    }

    func testDisabledScheduleIsNeverNight() throws {
        let night = SonosNightSchedule(isEnabled: false, startMinutes: 0, endMinutes: 23 * 60)
        let plan = try XCTUnwrap(SonosPlaybackStart.plan(profiles: profiles(night: night), kind: .movies, at: date(hour: 5), calendar: calendar))
        XCTAssertFalse(plan.isNightActive)
        XCTAssertNil(plan.appliedKind)
    }

    func testNightBeginsAndEndsWhileATitleStaysOpen() {
        let schedule = SonosNightSchedule(isEnabled: true, startMinutes: 22 * 60, endMinutes: 7 * 60)
        func change(_ from: Date, _ to: Date, _ schedule: SonosNightSchedule) -> Bool? {
            SonosPlaybackStart.nightChange(schedule, from: from, to: to, calendar: calendar)
        }
        XCTAssertEqual(change(date(hour: 21, minute: 59), date(hour: 22), schedule), true)
        XCTAssertNil(change(date(hour: 22), date(hour: 22, minute: 1), schedule), "once, not every reading")
        XCTAssertEqual(change(date(hour: 6, minute: 59), date(hour: 7), schedule), false)
        XCTAssertEqual(change(date(hour: 3), date(hour: 23), schedule), true, "the Apple TV slept through the day")
        let off = SonosNightSchedule(isEnabled: false, startMinutes: 22 * 60, endMinutes: 7 * 60)
        XCTAssertNil(change(date(hour: 21, minute: 59), date(hour: 22), off))
        XCTAssertEqual(change(date(hour: 6, minute: 59), date(hour: 7), off), false, "Night by hand ends when its label says")
    }

    func testNightEndsIsZeroPaddedClockTime() throws {
        let night = SonosNightSchedule(isEnabled: true, startMinutes: 22 * 60, endMinutes: 7 * 60 + 5)
        let plan = try XCTUnwrap(SonosPlaybackStart.plan(profiles: profiles(night: night), kind: .movies, at: date(hour: 12), calendar: calendar))
        XCTAssertEqual(plan.nightEnds, "07:05")
        XCTAssertEqual(SonosPlaybackStart.clock(minutes: 0), "00:00")
        XCTAssertEqual(SonosPlaybackStart.clock(minutes: 23 * 60 + 59), "23:59")
    }

    func testVolumeLimitBecomesALoweringVolumeChangeAndNilRowsAreDropped() {
        let rows = [
            SonosProfileChange(setting: nil),
            SonosProfileChange(setting: .nightMode, value: 1),
            SonosProfileChange(setting: .volumeLimit, value: 25)
        ]
        XCTAssertEqual(SonosPlaybackStart.changes(from: rows), [
            SonosPlaybackChange(setting: .nightMode, value: 1),
            SonosPlaybackChange(setting: .volume, value: 25)
        ])
    }

    func testStartVolumeAndLimitCombineToTheLowerValue() {
        let rows = [
            SonosProfileChange(setting: .volume, value: 30),
            SonosProfileChange(setting: .volumeLimit, value: 20)
        ]
        XCTAssertEqual(SonosPlaybackStart.changes(from: rows), [SonosPlaybackChange(setting: .volume, value: 20)])
    }

    func testNightChangesAreAlwaysPlannedForTheMoonButton() throws {
        let p = profiles(changes: [.night: [SonosProfileChange(setting: .volumeLimit, value: 15)]])
        let plan = try XCTUnwrap(SonosPlaybackStart.plan(profiles: p, kind: .otherVideo, at: date(hour: 12), calendar: calendar))
        XCTAssertNil(plan.appliedKind)
        XCTAssertEqual(plan.nightChanges, [SonosPlaybackChange(setting: .volume, value: 15)])
    }

    func testProfileKindForMediaKind() {
        XCTAssertEqual(SonosPlaybackStart.profileKind(for: .movie), .movies)
        XCTAssertEqual(SonosPlaybackStart.profileKind(for: .episode), .tvShows)
        XCTAssertEqual(SonosPlaybackStart.profileKind(for: .video), .otherVideo)
    }
}

import XCTest
@testable import FeatureLiveTVCore

/// The guide's reminders (remote map G7, I1, S1–S5): session state only, one per start time, set up on first use.
final class LiveTVRemindersTests: XCTestCase {
    private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func entry(_ channel: String, _ id: String, start: TimeInterval) -> LiveTVReminders.Entry {
        .init(channelID: channel, programID: id, title: id, start: base.addingTimeInterval(start))
    }

    func testTheFirstSelectNeedsSetupAndSetsNothing() {
        var reminders = LiveTVReminders()
        XCTAssertEqual(reminders.select(entry("a", "p1", start: 3_600)), .needsSetup)
        XCTAssertFalse(reminders.isOn)
        XCTAssertTrue(reminders.entries.isEmpty, "Select before Turn On sets no reminder")
    }

    func testTurnOnSetsTheReminderAndLaterSelectsToggleWithoutAskingAgain() {
        var reminders = LiveTVReminders()
        let first = entry("a", "p1", start: 3_600)
        XCTAssertEqual(reminders.turnOn(setting: first), .set)
        XCTAssertTrue(reminders.isOn)
        XCTAssertTrue(reminders.contains(channelID: "a", programID: "p1"))
        XCTAssertEqual(reminders.select(first), .changed(.removed), "Select on a programme that has one removes it")
        XCTAssertFalse(reminders.contains(channelID: "a", programID: "p1"))
        XCTAssertEqual(reminders.select(first), .changed(.set), "and again sets it, with no second setup")
    }

    func testOneReminderPerStartTimeMovesTheOldOne() {
        var reminders = LiveTVReminders()
        let a = entry("a", "p1", start: 3_600)
        let b = entry("b", "p2", start: 3_600 + 20)
        _ = reminders.turnOn(setting: a)
        XCTAssertEqual(reminders.select(b), .changed(.moved(replacing: a)), "the same start minute on another channel moves it")
        XCTAssertEqual(reminders.entries, [b])
        XCTAssertFalse(reminders.contains(channelID: "a", programID: "p1"))
    }

    func testDifferentStartTimesCoexist() {
        var reminders = LiveTVReminders()
        _ = reminders.turnOn(setting: entry("a", "p1", start: 3_600))
        XCTAssertEqual(reminders.select(entry("a", "p2", start: 5_400)), .changed(.set))
        XCTAssertEqual(reminders.programIDs(on: "a"), ["p1", "p2"])
        XCTAssertEqual(reminders.programIDs(on: "b"), [])
    }

    func testTheChoicesCycleThroughEveryOptionAndWrap() {
        var reminders = LiveTVReminders()
        var seen = [reminders.lead]
        for _ in LiveTVReminders.Lead.allCases { reminders.cycleLead(); seen.append(reminders.lead) }
        XCTAssertEqual(Set(seen).count, LiveTVReminders.Lead.allCases.count)
        XCTAssertEqual(seen.first, seen.last, "after one lap it is where it started")
        let action = reminders.action
        reminders.cycleAction()
        XCTAssertNotEqual(reminders.action, action)
        reminders.cycleAction()
        XCTAssertEqual(reminders.action, action)
    }

    /// iOS chooses When and Then from pickers: each value is set directly, and setting changes nothing else.
    func testSettingLeadAndActionChoosesThemDirectly() {
        var reminders = LiveTVReminders()
        _ = reminders.turnOn(setting: entry("a", "p1", start: 3_600))
        reminders.setLead(.tenMinutes)
        reminders.setAction(.switchToChannel)
        XCTAssertEqual(reminders.lead, .tenMinutes)
        XCTAssertEqual(reminders.action, .switchToChannel)
        XCTAssertTrue(reminders.isOn)
        XCTAssertEqual(reminders.entries.map(\.programID), ["p1"])
        reminders.setLead(.atStart)
        XCTAssertEqual(reminders.lead, .atStart)
    }

    func testRemindersAreInMemoryOnlyAndNewSessionsStartEmpty() {
        var reminders = LiveTVReminders()
        _ = reminders.turnOn(setting: entry("a", "p1", start: 3_600))
        let fresh = LiveTVReminders()
        XCTAssertFalse(fresh.isOn)
        XCTAssertTrue(fresh.entries.isEmpty)
    }
}

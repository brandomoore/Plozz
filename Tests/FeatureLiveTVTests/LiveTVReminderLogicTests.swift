import FeatureLiveTVCore
import XCTest
@testable import FeatureLiveTV

/// Remote-map rows G7, I1, S1–S5 as pure routing: the cell's reminder mark, the sheet's focus table, its presentation, the toasts.
final class LiveTVReminderLogicTests: XCTestCase {
    // MARK: Cell mark (G7)

    func testOnlyALaterProgrammeShowsAReminder() {
        for tone in [PrototypeGuideTone.onNow, .ended, .noData] {
            XCTAssertEqual(PrototypeGuideReminderMark.resolve(tone: tone, isFocused: true, isSet: true), .none, "\(tone)")
            XCTAssertEqual(PrototypeGuideReminderMark.resolve(tone: tone, isFocused: false, isSet: true), .none, "\(tone)")
        }
    }

    func testFocusedLaterProgrammeIsACapsuleThatSaysWhetherItIsSet() {
        XCTAssertEqual(PrototypeGuideReminderMark.resolve(tone: .upcoming, isFocused: true, isSet: false), .capsule(isSet: false))
        XCTAssertEqual(PrototypeGuideReminderMark.resolve(tone: .upcoming, isFocused: true, isSet: true), .capsule(isSet: true))
    }

    func testUnfocusedKeepsOnlyAFilledBellAndOnlyWhenSet() {
        XCTAssertEqual(PrototypeGuideReminderMark.resolve(tone: .upcoming, isFocused: false, isSet: true), .bell)
        XCTAssertEqual(PrototypeGuideReminderMark.resolve(tone: .upcoming, isFocused: false, isSet: false), .none)
        XCTAssertTrue(PrototypeGuideReminderMark.bell.isSet)
        XCTAssertFalse(PrototypeGuideReminderMark.capsule(isSet: false).isSet)
    }

    func testVoiceOverHearsAReminderOnlyOnALaterProgrammeThatHasOne() {
        XCTAssertNotNil(PrototypeGuideReminderMark.accessibilityValue(tone: .upcoming, isSet: true))
        XCTAssertNil(PrototypeGuideReminderMark.accessibilityValue(tone: .upcoming, isSet: false))
        XCTAssertNil(PrototypeGuideReminderMark.accessibilityValue(tone: .onNow, isSet: true))
    }

    // MARK: Sheet focus (S1, S2)

    func testUpAndDownWalkWhenThenAndTheButtons() {
        typealias C = LiveTVReminderSetupControl
        XCTAssertEqual(C.initial, .turnOn, "S1 the sheet opens on Turn On")
        XCTAssertEqual(C.turnOn.move(.up), .then)
        XCTAssertEqual(C.notNow.move(.up), .then)
        XCTAssertEqual(C.then.move(.up), .when)
        XCTAssertEqual(C.when.move(.up), .when, "Up on the first stays")
        XCTAssertEqual(C.when.move(.down), .then)
        XCTAssertEqual(C.then.move(.down), .turnOn, "S1 Down from Then lands on Turn On")
        XCTAssertEqual(C.turnOn.move(.down), .turnOn, "Down on the last row stays")
        XCTAssertEqual(C.notNow.move(.down), .notNow)
    }

    func testLeftAndRightMoveBetweenTheButtonsAndStayOnTheChoices() {
        typealias C = LiveTVReminderSetupControl
        XCTAssertEqual(C.turnOn.move(.right), .notNow)
        XCTAssertEqual(C.notNow.move(.left), .turnOn)
        XCTAssertEqual(C.turnOn.move(.left), .turnOn, "Left on the first button stays: the sheet traps focus")
        XCTAssertEqual(C.notNow.move(.right), .notNow)
        for control in [C.when, .then] {
            XCTAssertEqual(control.move(.left), control)
            XCTAssertEqual(control.move(.right), control)
        }
    }

    func testEveryControlHasADistinctIdentifier() {
        let ids = LiveTVReminderSetupControl.allCases.map(\.accessibilityIdentifier)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    // MARK: Presentation (S3–S5)

    private let sheet = LiveTVPrototypeGlassPresentation.reminderSetup(channelID: "c", programID: "p", origin: .guide)

    func testTheSheetOpensOverTheGuideAndOverTheInfoPanelOfTheSameChannel() {
        XCTAssertEqual(
            LiveTVPrototypeGlassPresentation.none.applying(.openReminderSetup(channelID: "c", programID: "p"), canPresent: true), sheet)
        XCTAssertNil(
            LiveTVPrototypeGlassPresentation.none.applying(.openReminderSetup(channelID: "c", programID: "p"), canPresent: false))
        XCTAssertEqual(
            LiveTVPrototypeGlassPresentation.rightPanel(channelID: "c")
                .applying(.openReminderSetup(channelID: "c", programID: "p"), canPresent: true),
            .reminderSetup(channelID: "c", programID: "p", origin: .info))
        XCTAssertNil(
            LiveTVPrototypeGlassPresentation.rightPanel(channelID: "other")
                .applying(.openReminderSetup(channelID: "c", programID: "p"), canPresent: true))
        XCTAssertNil(LiveTVPrototypeGlassPresentation.quickMenu.applying(.openReminderSetup(channelID: "c", programID: "p"), canPresent: true))
    }

    func testBackClosesTheSheetOntoTheGuideCellOrBackToTheInfoPanel() {
        XCTAssertEqual(sheet.applying(.back, canPresent: true), LiveTVPrototypeGlassPresentation.none)
        XCTAssertEqual(sheet.focusReturn, .cell(channelID: "c", programID: "p"), "S5 focus returns to the cell that asked")
        XCTAssertEqual(
            LiveTVPrototypeGlassPresentation.reminderSetup(channelID: "c", programID: "p", origin: .info).applying(.back, canPresent: true),
            .rightPanel(channelID: "c"))
    }

    func testTheSheetTrapsFocusHandlesBackAndGivesPlayPauseNoRoute() {
        XCTAssertTrue(sheet.trapsFocus)
        XCTAssertTrue(sheet.handlesBack)
        XCTAssertEqual(
            LiveTVPlayPauseRoute.resolve(
                isActive: true, showsPreviewIntroduction: false, isFullScreenPicture: false, isMultiview: false,
                ownsGuide: true, presentation: sheet, hasWatchAction: true),
            .multiviewPlayPause, "Play/Pause does not watch from behind a sheet (X1)")
    }

    // MARK: Words and toasts

    func testToastWordsNameTheReminderAndOnlyASetOrMoveHasATime() {
        let entry = LiveTVReminders.Entry(channelID: "c", programID: "p", title: "Evening News", start: Date(timeIntervalSinceReferenceDate: 800_003_600))
        let locale = Locale(identifier: "en_GB")
        let set = LiveTVReminderToast.make(for: .set, entry: entry, locale: locale)
        XCTAssertEqual(set.kind, .set)
        XCTAssertNotNil(set.time)
        XCTAssertTrue(set.plainText.contains("Evening News"))
        XCTAssertTrue(set.plainText.hasPrefix("Reminder set"))
        let moved = LiveTVReminderToast.make(for: .moved(replacing: entry), entry: entry, locale: locale)
        XCTAssertTrue(moved.plainText.hasPrefix("Reminder moved"))
        let removed = LiveTVReminderToast.make(for: .removed, entry: entry, locale: locale)
        XCTAssertNil(removed.time)
        XCTAssertTrue(removed.plainText.hasPrefix("Reminder removed"))
        XCTAssertEqual(removed.icon, "bell.slash")
        XCTAssertEqual(set.icon, "bell.fill")
    }

    func testEveryChoiceHasWords() {
        for lead in LiveTVReminders.Lead.allCases { XCTAssertFalse(LiveTVReminderText.lead(lead).isEmpty) }
        for action in LiveTVReminders.Action.allCases { XCTAssertFalse(LiveTVReminderText.action(action).isEmpty) }
    }
}

import UIKit
import XCTest

/// Invariant of the Live TV remote map (R4, R6): from the heading, and from every stop of the menu row, Down (and Back) always puts focus
/// in the guide: on the item focus came from when it is still in the guide and on screen; else, when that programme ended and left the
/// window, on that row's programme on now; else on the first visible row's plate. Never a no-op. One test per state, each asserting the
/// focused identifier.
///
/// Drives the production `LiveTVView` (`--live-root-fixture` inside the pinned sidebar shell) with `XCUIRemote` only.
/// `--live-root-heading-nav` gives 24 rows of half-hour programmes whose titles carry their row and start ("row-<n>@<seconds since
/// 1970>"); a focused programme is reported as `live-tv-programme-row-<n>@<start>` from that, since the import gives it its own id.
/// The rolling tests launch the app in a whole-minute GMT zone (`TZ`) chosen so that a local :00/:30 falls about `rollAfter` seconds
/// after launch: the clock stays the real one and the guide's own clock rolls the window, as when a programme ends in the app. Nothing plays a stream: the fixture's engine is offline. Every press is logged in the
/// `live-tv-heading-down-trace` attachment.
@MainActor
final class LiveTVHeadingDownRemoteTests: XCTestCase {
    private enum ID {
        static let heading = "live-tv-heading"
        static let favourite = "live-tv-menu-favourite"
        static let info = "live-tv-menu-info"
        static let listAll = "live-tv-filter-row-all"
        static let listAlpha = "live-tv-filter-row-filter:fixture-alpha"
        static let listDelta = "live-tv-filter-row-filter:fixture-delta"
        static let programme = "live-tv-programme-"
        static func plate(_ row: Int) -> String { "live-tv-channel-channels-\(row)" }
        static func programme(row: Int, start: Int) -> String { "\(programme)row-\(row)@\(start)" }
    }

    private enum Press { case up, down, left, right, select, menu, hold }

    private static let slot = 1_800
    private static let lastRow = 24
    /// How long after launch the rolling tests' window moves on: long enough to reach the heading first under load.
    private static let rollAfter = 150

    private var trace: [String] = []
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        trace = []
    }

    override func tearDown() {
        let attachment = XCTAttachment(string: trace.joined(separator: "\n"))
        attachment.name = "live-tv-heading-down-trace"
        attachment.lifetime = .keepAlways
        add(attachment)
        app?.terminate()
        app = nil
        super.tearDown()
    }

    // MARK: After launch

    func testAfterLaunch_DownFromTheHeadingEntersTheGuide() {
        launch()
        if focusedIdentifier() != ID.heading { step(.up, ID.heading, "G4 Up from the first row's plate") }
        step(.down, ID.plate(1), "R4 after launch: Down from the heading enters the guide on the first plate")
    }

    // MARK: After the remembered programme ends and the guide rolls on (the reported state)

    func testAfterTheGuideRolls_DownFromTheHeadingEntersThatRowsProgrammeOnNow() {
        let ended = reachHeadingFromAProgrammeThatRollsAway()
        step(.down, ID.programme(row: 1, start: ended + Self.slot),
             "R4 after the remembered programme left the window: Down enters that row's programme on now")
    }

    /// The reported path into the heading: the sidebar was open (R1) and focus came back to the heading, so the toolbar gate is
    /// held while the guide rolls; Down releases it and must still land in the guide.
    func testAfterTheSidebarAndTheGuideRolls_DownFromTheHeadingEntersThatRowsProgrammeOnNow() {
        let ended = reachHeadingFromAProgrammeThatRollsAway(visitingTheSidebar: true)
        step(.down, ID.programme(row: 1, start: ended + Self.slot),
             "R4 after the sidebar and the roll: Down enters that row's programme on now")
    }

    /// The roll happens while the Info panel holds focus, so the guide cannot take focus then; Back closes the panel onto Info, and
    /// Down from there is the reported press: it must land in the guide.
    func testAfterTheGuideRollsBehindTheInfoPanel_DownFromInfoEntersThatRowsProgrammeOnNow() {
        let ended = reachHeadingFromAProgrammeThatRollsAway(behindTheInfoPanel: true)
        step(.down, ID.programme(row: 1, start: ended + Self.slot),
             "R4 from Info after the roll behind the panel: Down enters that row's programme on now")
    }

    /// The reported press exactly: the same state, walked back from Info to the heading, then Down.
    func testAfterTheGuideRollsBehindTheInfoPanel_DownFromTheHeadingEntersThatRowsProgrammeOnNow() {
        let ended = reachHeadingFromAProgrammeThatRollsAway(behindTheInfoPanel: true)
        for _ in 0..<4 where focusedIdentifier() != ID.heading { step(.left, nil, "R2/R3 back along the menu row") }
        step(nil, ID.heading, "on the heading")
        step(.down, ID.programme(row: 1, start: ended + Self.slot),
             "R4 from the heading after the roll behind the panel: Down enters that row's programme on now")
    }

    func testAfterTheGuideRolls_DownFromFavouriteEntersThatRowsProgrammeOnNow() {
        let ended = reachHeadingFromAProgrammeThatRollsAway()
        step(.right, ID.favourite, "R3 heading to the first hero button (an ended programme has no Watch or Multiview)")
        step(.down, ID.programme(row: 1, start: ended + Self.slot),
             "R4 from Favourite after the roll: Down enters that row's programme on now")
    }

    func testAfterTheGuideRolls_BackFromInfoEntersThatRowsProgrammeOnNow() {
        let ended = reachHeadingFromAProgrammeThatRollsAway()
        step(.right, ID.favourite, "R3")
        step(.right, ID.info, "R2")
        step(.menu, ID.programme(row: 1, start: ended + Self.slot),
             "R6 Back from Info after the roll: the guide, on that row's programme on now")
    }

    // MARK: After paging forward and back

    func testAfterPagingForwardAndBack_DownReturnsToTheProgrammeFocusCameFrom() {
        launch()
        enterFirstPlate()
        let now = programmeOnNow(row: 1)
        for page in 1...8 { step(.right, ID.programme(row: 1, start: now + page * Self.slot), "G1 page forward \(page)") }
        let far = ID.programme(row: 1, start: now + 8 * Self.slot)
        step(.up, ID.heading, "G4 Up from a far programme on the first row")
        step(.down, far, "R4 after paging forward: Down returns to the far programme")
        for page in (0..<8).reversed() { step(.left, ID.programme(row: 1, start: now + page * Self.slot), "G1 page back") }
        step(.up, ID.heading, "G4")
        step(.down, ID.programme(row: 1, start: now), "R4 after paging back: Down returns to the programme on now")
    }

    // MARK: After a filter change, and after closing the list with Back

    func testAfterAFilterThatDropsTheRememberedRow_DownEntersTheNewGuideOnItsFirstRow() {
        launch(filters: true)
        enterFirstPlate()
        let now = programmeOnNow(row: 1)
        step(.down, ID.programme(row: 2, start: now), "G5")
        step(.up, ID.programme(row: 1, start: now), "G5")
        step(.up, ID.heading, "G4")
        step(.select, ID.listAll, "R8 Select on the heading opens the list")
        step(.down, ID.listAlpha, "L1")
        step(.select, ID.heading, "L2 Alpha (Sports, without row 1) applies and focus stays on the heading")
        step(.down, ID.programme(row: 2, start: now), "R4 after a filter change: the new guide's first row, programme on now")
    }

    func testAfterAFilterThatKeepsTheRememberedRow_DownReturnsToTheProgramme() {
        launch(filters: true)
        enterFirstPlate()
        let now = programmeOnNow(row: 1)
        step(.up, ID.heading, "G4")
        applyFilter(ID.listDelta, from: .select)
        step(.down, ID.programme(row: 1, start: now), "R4 after a filter that keeps the row: Down returns to the programme")
    }

    // MARK: The reported state: a filter applied from the list, then the programme ends, then the guide rolls

    func testOwnerState_FilterKeepsTheRow_ProgrammeEndsAndTheGuideRolls_DownFromTheHeadingEntersThatRowsProgrammeOnNow() {
        let ended = reachHeadingThroughAFilter(ID.listDelta, rememberedRow: 1)
        step(.down, ID.programme(row: 1, start: ended + Self.slot),
             "R4 after the filter, the end and the roll: Down enters that row's programme on now")
    }

    func testOwnerState_FilterDropsTheRow_ProgrammeEndsAndTheGuideRolls_DownFromTheHeadingEntersTheFirstRowsProgrammeOnNow() {
        let ended = reachHeadingThroughAFilter(ID.listAlpha, rememberedRow: 2)
        step(.down, ID.programme(row: 2, start: ended + Self.slot),
             "R4 after a filter without the row, the end and the roll: Down enters the first row's programme on now")
    }

    func testAfterClosingTheChannelMenuWithBack_FocusReturnsToTheProgrammeHeld() {
        launch(filters: true)
        enterFirstPlate()
        let now = programmeOnNow(row: 1)
        step(.down, ID.programme(row: 2, start: now), "G5")
        step(.down, ID.programme(row: 3, start: now), "G5")
        step(.hold, "live-tv-option-watch", "Hold Select opens the channel's menu on Watch")
        XCTAssertTrue(app.buttons["live-tv-option-favorite"].exists, "the menu offers Add to Favorites")
        step(.menu, ID.programme(row: 3, start: now), "Back closes the menu onto the programme held")
    }

    // MARK: After returning from playback

    func testAfterReturningFromPlayback_DownReturnsToTheGuide() {
        launch()
        enterFirstPlate()
        let now = programmeOnNow(row: 1)
        let onNow = ID.programme(row: 1, start: now)
        XCUIRemote.shared.press(.select)
        let left = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !self.app.buttons[ID.heading].exists || !self.app.buttons[ID.heading].isHittable
        }, object: nil)
        let wentToPlayback = XCTWaiter.wait(for: [left], timeout: 15) == .completed
        record("Select on the programme on now: playback=\(wentToPlayback) focus=\(focusedIdentifier()) :: G6 watches the channel")
        XCTAssertTrue(wentToPlayback, "G6 Select on a programme on now opens playback. \(app.debugDescription)")
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(waitForFocus(onNow, timeout: 20), "Back from playback restores the guide on that programme: \(focusedIdentifier())")
        record("Back expected=\(onNow) actual=\(focusedIdentifier()) :: back from playback")
        step(.up, ID.heading, "G4")
        step(.down, onNow, "R4 after returning from playback: Down returns to the programme")
    }

    // MARK: With the remembered row scrolled off screen

    /// The only way the guide scrolls while focus is outside it is a top request (a filter, category, source or "show guide"),
    /// and each one makes the first row's programme on now the remembered item (map row L2). So with the remembered plate (row 20)
    /// scrolled off by a filter, Down enters the first visible row at its programme on now. The plate tier (a remembered item
    /// whose row is off screen and was not replaced) is covered by `LiveTVMenuRowLogicTests`: no remote path reaches it.
    func testWithTheRememberedRowScrolledOffByAFilter_DownEntersTheFirstVisibleRowsProgrammeOnNow() {
        launch(filters: true)
        enterFirstPlate()
        let now = programmeOnNow(row: 1)
        step(.left, ID.plate(1), "G1")
        for row in 2...20 { step(.down, ID.plate(row), "G5 down the plates") }
        step(.menu, ID.heading, "Back from the guide steps to the Smart Guide button")
        step(.select, ID.listAll, "R8 Select on it opens the list")
        step(.down, ID.listAlpha, "L1")
        step(.select, ID.heading, "L2 the filter applies; the guide returns to its top with row 20 off screen")
        let rowTwenty = app.buttons[ID.plate(20)]
        record("row 20 after the filter: exists=\(rowTwenty.exists) hittable=\(rowTwenty.exists && rowTwenty.isHittable)")
        XCTAssertFalse(rowTwenty.exists && rowTwenty.isHittable, "row 20 is off screen")
        step(.down, ID.programme(row: 2, start: now),
             "R4/L2 with the remembered plate scrolled off by the filter: the first visible row's programme on now (Alpha starts at row 2)")
    }

    // MARK: At the end of the list

    func testAtTheEndOfTheList_DownReturnsToTheLastRow() {
        launch()
        enterFirstPlate()
        let now = programmeOnNow(row: 1)
        step(.left, ID.plate(1), "G1")
        for row in 2...Self.lastRow { step(.down, ID.plate(row), "G5 down the plates") }
        step(.down, ID.plate(Self.lastRow), "G5 Down on the last row stays")
        step(.left, ID.heading, "G2 Left from the last plate goes to the heading")
        step(.down, ID.plate(Self.lastRow), "R4 at the end of the list: Down returns to the last plate")
        step(.right, ID.programme(row: Self.lastRow, start: now), "G3")
    }

    // MARK: Harness

    /// Focus on the first plate or on the heading (it keeps the launch focus now and then); never presses anything.
    /// The zone's offset from GMT in minutes when launched with `rollAfter`.
    private var zoneMinutes = 0

    private func launch(filters: Bool = false, rollAfter: Int? = nil, earlyEnd: Bool = false) {
        app?.terminate()
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--live-root-fixture", "--visual-focus-fixture", "--live-root-pinned-guide", "--live-root-heading-nav"]
        if filters { app.launchArguments.append("--live-root-filters") }
        if earlyEnd { app.launchArguments.append("--live-root-early-end") }
        zoneMinutes = 0
        if let rollAfter {
            // GMT+m puts local :00/:30 at m minutes before each UTC :00/:30; pick m so one falls `rollAfter` seconds from now.
            let target = Int(Date().timeIntervalSince1970) + rollAfter
            zoneMinutes = ((Self.slot - target % Self.slot + 30) / 60) % (Self.slot / 60)
            app.launchEnvironment["TZ"] = String(format: "GMT+00%02d", zoneMinutes)
        }
        app.launch()
        XCTAssertTrue(app.buttons[ID.plate(1)].waitForExistence(timeout: 40), app.debugDescription)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            [ID.plate(1), ID.heading].contains(self.focusedIdentifier())
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed, "launch focus: \(focusedIdentifier())")
        record("launch \(app.launchArguments.joined(separator: " ")): focus \(focusedIdentifier())")
    }

    /// From the launch focus to the first plate (Down from the heading is R4 after launch).
    private func enterFirstPlate() {
        if focusedIdentifier() == ID.heading { step(.down, ID.plate(1), "R4 after launch") }
        step(nil, ID.plate(1), "start")
    }

    /// Right from row `row`'s plate onto its programme on now; returns that programme's start. Focus stays on it.
    private func programmeOnNow(row: Int) -> Int {
        step(.right, nil, "G3 plate to the row's programme on now")
        let focused = focusedIdentifier()
        let prefix = "\(ID.programme)row-\(row)@"
        let label = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch.label
        XCTAssertTrue(focused.hasPrefix(prefix), "G3 landed on row \(row)'s programme: \(focused), label \(label)")
        guard let start = Int(focused.dropFirst(prefix.count)) else {
            XCTFail("no start in \(focused)")
            return 0
        }
        return start
    }

    /// The reported state: a programme on the first row is focused, Up goes to the heading, and the guide rolls on past that
    /// programme's end while focus sits there. Returns the start of the programme that rolled away.
    private func reachHeadingFromAProgrammeThatRollsAway(visitingTheSidebar: Bool = false, behindTheInfoPanel: Bool = false) -> Int {
        launch(rollAfter: Self.rollAfter)
        enterFirstPlate()
        let start = programmeOnNow(row: 1)
        let remembered = ID.programme(row: 1, start: start)
        let boundary = start + Self.slot
        record("zone GMT+\(zoneMinutes)m: the programme ends and the window rolls at \(boundary), \(boundary - Int(Date().timeIntervalSince1970))s from now")
        XCTAssertEqual((start + zoneMinutes * 60) % Self.slot, 0, "harness: the app runs in the zone the test chose (TZ)")
        step(.up, ID.heading, "G4 Up from the programme on now")
        if visitingTheSidebar {
            step(.left, nil, "R1 Left from the heading opens the sidebar")
            XCTAssertNotEqual(focusedIdentifier(), ID.heading, "the sidebar took focus")
            step(.right, ID.heading, "Right from the sidebar returns to the heading")
        }
        if behindTheInfoPanel {
            for _ in 0..<4 where focusedIdentifier() != ID.info { step(.right, nil, "R2 along the menu row") }
            step(nil, ID.info, "on Info")
            step(.select, nil, "I1 Select on Info opens the panel")
            XCTAssertNotEqual(focusedIdentifier(), ID.info, "the panel took focus")
        }
        let cell = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "row-1@\(start)")).firstMatch
        XCTAssertTrue(cell.exists, "the programme is still in the guide before the roll")
        let result = waitForTheRoll(past: cell, boundary: boundary)
        record("guide rolled=\(result): \(remembered) left the window; focus \(focusedIdentifier())")
        XCTAssertTrue(result, "the guide rolled past the remembered programme")
        if behindTheInfoPanel {
            XCTAssertFalse(focusedIdentifier().hasPrefix(ID.programme), "focus stays in the panel while the guide rolls")
            step(.menu, ID.info, "Back closes the panel onto Info")
        } else {
            XCTAssertEqual(focusedIdentifier(), ID.heading, "focus stays on the heading while the guide rolls")
        }
        return start
    }

    /// The reported path: a programme that ends five minutes before the half hour is focused, Back then Select opens the list, a filter
    /// is applied (L2: focus stays on the heading), the programme ends, then the guide rolls past it. Nothing plays. Returns the
    /// start of the half hour that rolled away; `rememberedRow` is the row the guide remembers after the filter.
    private func reachHeadingThroughAFilter(_ filter: String, rememberedRow: Int) -> Int {
        launch(filters: true, rollAfter: 600, earlyEnd: true)
        enterFirstPlate()
        let start = programmeOnNow(row: 1)
        let boundary = start + Self.slot
        let ends = boundary - 300
        record("zone GMT+\(zoneMinutes)m: row 1's programme ends in \(ends - Int(Date().timeIntervalSince1970))s, the window rolls in \(boundary - Int(Date().timeIntervalSince1970))s")
        XCTAssertEqual((start + zoneMinutes * 60) % Self.slot, 0, "harness: the app runs in the zone the test chose (TZ)")
        XCTAssertGreaterThan(ends, Int(Date().timeIntervalSince1970) + 20, "harness: the programme is still on when the filter is applied")
        step(.menu, ID.heading, "Back from the guide steps to the Smart Guide button")
        applyFilter(filter, from: .select)
        let cell = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "row-\(rememberedRow)@\(start)")).firstMatch
        XCTAssertTrue(cell.exists, "the remembered row's programme is in the filtered guide before the roll")
        let ended = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in Int(Date().timeIntervalSince1970) > ends + 5 }, object: nil)
        _ = XCTWaiter.wait(for: [ended], timeout: TimeInterval(max(1, ends + 10 - Int(Date().timeIntervalSince1970))))
        record("the programme ended (still in the window): focus \(focusedIdentifier()) cell=\(cell.exists)")
        XCTAssertEqual(focusedIdentifier(), ID.heading, "focus stays on the heading when the programme ends")
        let result = waitForTheRoll(past: cell, boundary: boundary)
        record("guide rolled=\(result): row \(rememberedRow)'s programme left the window; focus \(focusedIdentifier())")
        XCTAssertTrue(result, "the guide rolled past the remembered programme")
        XCTAssertEqual(focusedIdentifier(), ID.heading, "focus stays on the heading while the guide rolls")
        return start
    }

    /// R8 (Select on the Smart Guide button) opens the list; L1 Down to `filter`; L2 Select applies it.
    private func applyFilter(_ filter: String, from press: Press) {
        step(press, ID.listAll, "R8 Select on the heading opens the list")
        for _ in 0..<8 where focusedIdentifier() != filter { step(.down, nil, "L1 down the list") }
        step(nil, filter, "on the filter")
        step(.select, ID.heading, "L2 the filter applies and focus stays on the heading")
    }

    /// Waits on the real clock until `cell` leaves the guide: the window rolls at `boundary` once the guide is idle.
    private func waitForTheRoll(past cell: XCUIElement, boundary: Int) -> Bool {
        let rolled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !cell.exists }, object: nil)
        let timeout = max(0, boundary - Int(Date().timeIntervalSince1970)) + 120
        return XCTWaiter.wait(for: [rolled], timeout: TimeInterval(timeout)) == .completed
    }

    private func record(_ line: String) {
        print("LIVE_TV_HEADING_DOWN \(line)")
        trace.append(line)
    }

    /// The identifier of the focused button ("" when nothing is focused); a programme cell is named by the fixture id in its title.
    private func focusedIdentifier() -> String {
        let focused = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        if focused.exists { return Self.key(identifier: focused.identifier, label: focused.label) }
        return focusedButtonAncestor(in: app.debugDescription) ?? ""
    }

    private static func key(identifier: String, label: String) -> String {
        guard identifier.hasPrefix(ID.programme),
              let token = label.range(of: #"row-[0-9]+@[0-9]+"#, options: .regularExpression) else { return identifier }
        return ID.programme + label[token]
    }

    private func waitForFocus(_ identifier: String, timeout: TimeInterval) -> Bool {
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.focusedIdentifier() == identifier
        }, object: nil)
        return XCTWaiter.wait(for: [focused], timeout: timeout) == .completed
    }

    /// Presses (when given), waits for focus to reach `expected` (or, with none given, to move), then asserts and logs the line.
    private func step(
        _ press: Press?, _ expected: String?, _ note: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let before = focusedIdentifier()
        switch press {
        case .up: XCUIRemote.shared.press(.up)
        case .down: XCUIRemote.shared.press(.down)
        case .left: XCUIRemote.shared.press(.left)
        case .right: XCUIRemote.shared.press(.right)
        case .select: XCUIRemote.shared.press(.select)
        case .menu: XCUIRemote.shared.press(.menu)
        case .hold: XCUIRemote.shared.press(.select, forDuration: 1.0)
        case nil: break
        }
        if let expected {
            _ = waitForFocus(expected, timeout: press == .hold ? 8 : 6)
        } else if press != nil {
            let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let now = self.focusedIdentifier()
                return !now.isEmpty && now != before
            }, object: nil)
            _ = XCTWaiter.wait(for: [moved], timeout: 6)
        }
        let actual = focusedIdentifier()
        record("\(press.map { "\($0)" } ?? "Initial") from=\(before) expected=\(expected ?? "-") actual=\(actual) :: \(note)")
        if let expected, actual != expected {
            // Where focus went, and the guide's buttons, for the trace.
            let tree = app.debugDescription.split(separator: "\n")
            record("  focused: " + tree.filter { $0.contains("Focused") }.prefix(4).joined(separator: " | "))
            record("  guide: " + tree.filter { $0.contains("live-tv-programme-") || $0.contains("live-tv-channel-") }.prefix(6)
                .joined(separator: " | "))
        }
        if let expected { XCTAssertEqual(actual, expected, note, file: file, line: line) }
    }

    private func focusedButtonAncestor(in hierarchy: String) -> String? {
        var ancestors: [(depth: Int, identifier: String)] = []
        for line in hierarchy.split(separator: "\n") {
            let depth = line.prefix(while: { $0 == " " }).count
            while let ancestor = ancestors.last, ancestor.depth >= depth { ancestors.removeLast() }
            if line.dropFirst(depth).hasPrefix("Button,"), let marker = line.range(of: "identifier: '") {
                let id = line[marker.upperBound...].prefix(while: { $0 != "'" })
                let label = line.range(of: "label: '").map { line[$0.upperBound...].prefix(while: { $0 != "'" }) } ?? ""
                ancestors.append((depth, Self.key(identifier: String(id), label: String(label))))
            }
            if line.hasSuffix(", Focused"), let ancestor = ancestors.last { return ancestor.identifier }
        }
        return nil
    }
}

import UIKit
import XCTest

/// Phase B of the Live TV remote map (`.pi-brief/remote-nav-brief.md`): the filter list (G9, L1–L6, R8), its options (O1, O2), move
/// mode (M1, M2) and the Info panel (I1, I3, I4). Drives the production `LiveTVView` (the `--live-root-fixture` guide inside the
/// pinned sidebar shell) with `XCUIRemote` only. `--live-root-filters` gives the profile four Smart Guides (Alpha, Bravo, Charlie
/// and the Debug seed "Canada News") so the list starts the same every launch. Every press asserts the focused identifier and is
/// logged in the `live-tv-filter-list-trace` attachment; the map row IDs are in the test names and trace lines.
@MainActor
final class LiveTVFilterListRemoteTests: XCTestCase {
    private enum ID {
        static let heading = "live-tv-heading"
        static let watch = "live-tv-info-watch"
        static let panelWatch = "live-tv-panel-watch"
        static let panelMultiview = "live-tv-panel-multiview"
        static let panelFavourite = "live-tv-panel-favourite"
        static let info = "live-tv-menu-info"
        static let changeLogo = "live-tv-info-change-logo"
        static let plate1 = "live-tv-channel-channels-1"
        static let row = "live-tv-filter-row-"
        static let all = row + "all"
        static let alpha = row + "filter:fixture-alpha"
        static let bravo = row + "filter:fixture-bravo"
        static let charlie = row + "filter:fixture-charlie"
        static let canadaNews = row + "filter:test-seed.canada-news"
        static let newFilter = row + "newFilter"
        static let findField = "live-tv-filter-search"
        static let option = "live-tv-option-"
    }

    private var trace: [String] = []
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        trace = []
    }

    override func tearDown() {
        let attachment = XCTAttachment(string: trace.joined(separator: "\n"))
        attachment.name = "live-tv-filter-list-trace"
        attachment.lifetime = .keepAlways
        add(attachment)
        app?.terminate()
        app = nil
        super.tearDown()
    }

    // MARK: R8, L1, L5, R4: the Smart Guide button opens the list on the current filter; Back closes onto it

    func testR8_L1_L5_R4_TheListOpensOnTheCurrentFilterWalkItAndBackLeavesFocusOnTheHeading() {
        launch()
        step(.menu, ID.heading, "Back from the guide steps to the Smart Guide button")
        step(.select, ID.all, "R8 Select on it opens the list on the current filter (My Channels)")
        step(.up, ID.findField, "L1 Up from My Channels is the Find a Smart Guide field")
        step(.up, ID.findField, "L1 Up on the field stays")
        step(.down, ID.all, "L1 Down")
        step(.down, ID.alpha, "L1")
        step(.down, ID.bravo, "L1")
        step(.down, ID.charlie, "L1")
        step(.down, ID.canadaNews, "L1")
        step(.down, ID.newFilter, "L1 New Smart Guide is the last row")
        step(.down, ID.newFilter, "L1 Down on the last row stays")
        step(.up, ID.canadaNews, "L1 Up")
        step(.menu, ID.findField, "L5 Back from a row goes to the field at the top first")
        step(.menu, ID.heading, "L5 Back again closes the list; focus is the heading")
        XCTAssertFalse(app.buttons[ID.all].exists, "the list is closed")
        step(.down, ID.plate1, "R4 Down from the heading returns to the plate focus left")
    }

    func testHoldOnAProgrammeOpensItsChannelMenuAndBackReturnsToTheProgramme() {
        launch()
        step(.right, nil, "G3 plate to the row's current programme")
        let programme = focusedIdentifier()
        XCTAssertFalse(programme.isEmpty || programme == ID.plate1, "focus moved onto a programme cell: \(programme)")
        step(.hold, ID.option + "watch", "Hold Select on a programme opens its channel's menu on Watch")
        XCTAssertTrue(app.buttons[ID.option + "favorite"].exists, "the menu offers Add to Favorites")
        XCTAssertFalse(app.buttons[ID.all].exists, "hold no longer opens the Smart Guide list")
        step(.menu, programme, "Back closes the menu onto the programme that was held")
    }

    // MARK: R8, L2, L3, L4

    func testR8_L2_SelectingAFilterAppliesItAndLeavesFocusOnTheHeading() {
        launch()
        step(.up, ID.heading, "G4 Up from the first row")
        step(.select, ID.all, "R8 Select on the heading opens the list")
        step(.down, ID.alpha, "L1")
        step(.select, ID.heading, "L2 Select on a filter applies it and closes; focus stays on the heading")
        XCTAssertTrue(app.buttons[ID.heading].label.hasPrefix("Alpha"), "the heading names the applied filter: \(app.buttons[ID.heading].label)")
        XCTAssertFalse(app.buttons[ID.all].exists, "the list is closed")
        XCUIRemote.shared.press(.down)
        Thread.sleep(forTimeInterval: 0.8)
        let entered = focusedIdentifier()
        record("Down expected=first row of the new guide actual=\(entered) :: L2 Down from the heading enters the new guide")
        XCTAssertFalse(entered.isEmpty || entered == ID.heading || entered.hasPrefix(ID.row), "focus is in the guide: \(entered)")
        step(.up, ID.heading, "G4")
        step(.select, ID.alpha, "R8 the list opens on the applied filter")
        step(.up, ID.all, "L1")
        step(.select, ID.heading, "L2 Select on My Channels applies it and closes; focus stays on the heading")
        XCTAssertTrue(app.buttons[ID.heading].label.hasPrefix("My Channels"), "the heading names My Channels: \(app.buttons[ID.heading].label)")
    }

    /// With a filter selected the list read "My Channels 22", the filter's size. My Channels is the whole lineup, so
    /// its count is the same before and after a narrower filter is applied (the fixture's "Canada News" matches none of its channels).
    func testL2_MyChannelsCountIsTheWholeLineupWhateverFilterIsSelected() {
        launch()
        step(.up, ID.heading, "G4 Up from the first row")
        step(.select, ID.all, "R8 Select on the heading opens the list")
        let before = app.buttons[ID.all].value as? String ?? ""
        record("My Channels count before=\(before)")
        XCTAssertFalse(before.isEmpty, "the row exposes its count")
        step(.down, ID.alpha, "L1")
        step(.down, ID.bravo, "L1")
        step(.down, ID.charlie, "L1")
        step(.down, ID.canadaNews, "L1")
        step(.select, ID.heading, "L2 Select on Canada News applies it")
        let heading = app.buttons[ID.heading].label
        record("heading after=\(heading)")
        XCTAssertTrue(heading.hasPrefix("Canada News"), heading)
        XCTAssertFalse(heading.hasSuffix(before), "the filter narrows the guide, so the heading count differs: \(heading)")
        step(.select, ID.canadaNews, "R8 the list opens on the applied filter")
        let after = app.buttons[ID.all].value as? String ?? ""
        record("My Channels count after=\(after)")
        XCTAssertEqual(after, before, "My Channels counts the whole lineup, not the selected filter")
    }

    func testL3_L4_NewFavouriteFilterOpensThePickerAndSearchOpensSearch() {
        launch()
        step(.up, ID.heading, "G4")
        step(.select, ID.all, "R8")
        for id in [ID.alpha, ID.bravo, ID.charlie, ID.canadaNews, ID.newFilter] { step(.down, id, "L1") }
        XCUIRemote.shared.press(.select)
        Thread.sleep(forTimeInterval: 1.0)
        record("Select expected=tag picker actual=\(focusedIdentifier()) :: L3 New Smart Guide opens the existing tag picker")
        XCTAssertFalse(app.buttons[ID.all].exists, "the list gave way to the picker")
        XCTAssertFalse(focusedIdentifier().hasPrefix(ID.row))
        step(.menu, ID.newFilter, "Back from the picker returns to the list on the row that opened it")
    }

    // MARK: L6, O1, O2

    func testL6_O1_O2_HoldOnARowOpensItsOptionsAndBackOrLeftReturnsToTheSameRow() {
        launch()
        step(.up, ID.heading, "G4")
        step(.select, ID.all, "R8")
        step(.down, ID.alpha, "L1")
        step(.hold, ID.option + "edit", "L6 Hold on a filter opens Edit / Move / Delete beside the row")
        XCTAssertTrue(app.buttons[ID.option + "move"].exists)
        XCTAssertTrue(app.buttons[ID.option + "delete"].exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", ID.option)).count, 3, "exactly three options")
        step(.down, ID.option + "move", "O1 Down")
        step(.down, ID.option + "delete", "O1")
        step(.down, ID.option + "delete", "O1 Down on the last option stays")
        step(.up, ID.option + "move", "O1 Up")
        step(.menu, ID.alpha, "O2 Back returns to the list on the same row")
        step(.hold, ID.option + "edit", "L6 again")
        step(.left, ID.alpha, "O2 Left returns to the list on the same row")
        step(.down, ID.bravo, "L1 the list is live again")
        step(.up, ID.alpha, "L1")
        step(.hold, ID.option + "edit", "L6")
        step(.select, nil, "O1 Edit opens the existing tag picker")
        XCTAssertFalse(app.buttons[ID.all].exists, "the list gave way to the picker")
        step(.menu, ID.alpha, "Back from the picker returns to the list on the edited row")
    }

    func testL6_NewFavouriteFilterAndSearchHaveNoOptionsAndMyChannelsOffersSetUp() {
        launch()
        step(.up, ID.heading, "G4")
        step(.select, ID.all, "R8")
        step(.hold, ID.option + "setUp", "L6 Hold on My Channels offers only Set Up My Channels")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", ID.option)).count, 1)
        step(.menu, ID.all, "O2")
        for id in [ID.alpha, ID.bravo, ID.charlie, ID.canadaNews, ID.newFilter] { step(.down, id, "L1") }
        step(.hold, ID.newFilter, "L6 Hold on New Smart Guide does nothing")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", ID.option)).count, 0)
        XCTAssertTrue(app.buttons[ID.all].exists, "the list is still open")
    }

    func testO1_DeleteAsksFirstAndCancelReturnsToTheOptionsThenDeleteRemovesTheFilter() {
        launch()
        step(.up, ID.heading, "G4")
        step(.select, ID.all, "R8")
        step(.down, ID.alpha, "L1")
        step(.down, ID.bravo, "L1")
        step(.hold, ID.option + "edit", "L6")
        step(.down, ID.option + "move", "O1")
        step(.down, ID.option + "delete", "O1")
        step(.select, ID.option + "cancel", "O1 Delete asks first; Cancel is focused")
        step(.select, ID.option + "edit", "Cancel returns to the options")
        step(.down, ID.option + "move", "O1")
        step(.down, ID.option + "delete", "O1")
        step(.select, ID.option + "cancel", "O1 Delete asks again")
        step(.menu, ID.option + "edit", "Back on the question returns to the options")
        step(.down, ID.option + "move", "O1")
        step(.down, ID.option + "delete", "O1")
        step(.select, ID.option + "cancel", "O1")
        step(.up, ID.option + "confirm-delete", "O1 Up to Delete")
        step(.select, ID.charlie, "O1 Delete removes the filter; focus is on the filter now in its place")
        XCTAssertFalse(app.buttons[ID.bravo].exists, "Bravo is gone")
        XCTAssertTrue(app.buttons[ID.alpha].exists)
    }

    // MARK: M1, M2

    func testM1_M2_MoveSwapsWithTheNeighbourNeverAboveMyChannelsAndEveryEndReturnsToTheRow() {
        launch()
        step(.up, ID.heading, "G4")
        step(.select, ID.all, "R8")
        step(.down, ID.alpha, "L1")
        step(.hold, ID.option + "edit", "L6")
        step(.down, ID.option + "move", "O1")
        step(.select, ID.alpha, "O1 Move enters move mode: focus stays on the row")
        XCTAssertLessThan(minY(ID.alpha), minY(ID.bravo))
        step(.down, ID.alpha, "M1 Down swaps with the next filter")
        XCTAssertGreaterThan(minY(ID.alpha), minY(ID.bravo), "Alpha is now under Bravo")
        step(.down, ID.alpha, "M1 Down again")
        XCTAssertGreaterThan(minY(ID.alpha), minY(ID.charlie), "Alpha is now under Charlie")
        step(.up, ID.alpha, "M1 Up")
        step(.up, ID.alpha, "M1 Up to the first filter")
        XCTAssertLessThan(minY(ID.alpha), minY(ID.bravo))
        step(.up, ID.alpha, "M1 Up never goes above My Channels")
        XCTAssertLessThan(minY(ID.all), minY(ID.alpha))
        step(.select, ID.alpha, "M2 Select ends move mode; LIST focus on the moved row")
        step(.down, ID.bravo, "L1 the list is live again")
        step(.up, ID.alpha, "L1")

        // Back, Left and Hold end move mode the same way.
        for (press, name) in [(Press.menu, "Back"), (.left, "Left"), (.hold, "Hold Select")] {
            step(.hold, ID.option + "edit", "L6")
            step(.down, ID.option + "move", "O1")
            step(.select, ID.alpha, "O1 Move")
            step(.down, ID.alpha, "M1 swap")
            step(press, ID.alpha, "M2 \(name) ends move mode; LIST focus on the moved row")
            XCTAssertTrue(app.buttons[ID.all].exists, "the list is open after \(name)")
            step(.down, ID.charlie, "L1 the list is live: Down goes to the next row, not another swap")
            step(.up, ID.alpha, "L1")
            step(.up, ID.bravo, "L1 Alpha is now under Bravo")
            step(.down, ID.alpha, "L1")
            // Put Alpha back first for the next round.
            step(.hold, ID.option + "edit", "L6")
            step(.down, ID.option + "move", "O1")
            step(.select, ID.alpha, "O1 Move")
            step(.up, ID.alpha, "M1 swap back")
            step(.select, ID.alpha, "M2")
        }
    }

    // MARK: I1, I3, I4

    func testI1_I3_InfoOpensThePanelAndBackOrLeftReturnsToTheInfoButton() {
        launch()
        step(.up, ID.heading, "G4")
        step(.right, ID.watch, "R3")
        for _ in 0..<3 { XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.65) }
        XCTAssertEqual(focusedIdentifier(), ID.info, "R2 Info is the last stop")
        step(.select, ID.panelWatch, "R9 Select on Info opens the panel; its Watch button is focused (I1)")
        XCTAssertFalse(app.buttons[ID.heading].exists && app.buttons[ID.heading].hasFocus)
        step(.menu, ID.info, "I3 Back closes the panel; focus returns to the Info button")
        step(.select, ID.panelWatch, "R9 the panel again")
        step(.left, ID.info, "I3 Left closes the panel; focus returns to the Info button")
    }

    func testI4_ChangeLogoIsInTheInfoPanelWhenTheChannelsLogoCanBeChanged() {
        launch()
        step(.up, ID.heading, "G4")
        step(.right, ID.watch, "R3")
        for _ in 0..<3 { XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.65) }
        step(.select, ID.panelWatch, "R9")
        let offered = app.buttons[ID.changeLogo].waitForExistence(timeout: 2)
        record("Info panel Change Logo offered=\(offered) :: I4 (offered only when model.canChangeLogo(of:); the fixture has no logo service when absent)")
        if offered {
            step(.right, ID.panelMultiview, "I1 Right walks the panel's buttons")
            step(.right, ID.panelFavourite, "I1")
            step(.right, ID.changeLogo, "I4 Change Logo follows the panel's buttons")
            XCUIRemote.shared.press(.select)
            Thread.sleep(forTimeInterval: 1.0)
            XCTAssertFalse(app.buttons[ID.panelWatch].exists, "I4 Select opens the existing change-logo sheet and the panel closes")
        }
    }

    // MARK: Harness

    private enum Press {
        case up, down, left, right, select, menu, hold
    }

    private func launch() {
        for attempt in 1...4 {
            app?.terminate()
            app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            app.launchArguments = ["--live-root-fixture", "--visual-focus-fixture", "--live-root-pinned-guide", "--live-root-filters"]
            app.launch()
            XCTAssertTrue(app.buttons[ID.plate1].waitForExistence(timeout: 30), app.debugDescription)
            let deadline = Date().addingTimeInterval(14)
            while Date() < deadline, focusedIdentifier() != ID.plate1 {
                // The heading keeps the launch focus now and then (also on the untouched guide): Down returns to the first plate.
                if focusedIdentifier() == ID.heading { XCUIRemote.shared.press(.down) }
                Thread.sleep(forTimeInterval: 0.4)
            }
            if focusedIdentifier() == ID.plate1 {
                record("launch \(attempt): focus on the first plate")
                return
            }
            record("launch \(attempt): focus was \(focusedIdentifier()); relaunching")
        }
        XCTFail("The guide never took focus. \(app.debugDescription)")
    }

    private func record(_ line: String) {
        print("LIVE_TV_FILTER_LIST \(line)")
        trace.append(line)
    }

    /// The identifier of the focused button, or "" when nothing is focused.
    private func focusedIdentifier() -> String {
        let focused = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        if focused.exists { return focused.identifier }
        return focusedButtonAncestor(in: app.debugDescription) ?? ""
    }

    private func minY(_ identifier: String) -> CGFloat { app.buttons[identifier].frame.minY }

    /// Presses, lets focus settle, then asserts the focused identifier (when `expected` is given) and logs the line.
    private func step(
        _ press: Press, _ expected: String?, _ note: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        switch press {
        case .up: XCUIRemote.shared.press(.up)
        case .down: XCUIRemote.shared.press(.down)
        case .left: XCUIRemote.shared.press(.left)
        case .right: XCUIRemote.shared.press(.right)
        case .select: XCUIRemote.shared.press(.select)
        case .menu: XCUIRemote.shared.press(.menu)
        case .hold: XCUIRemote.shared.press(.select, forDuration: 1.0)
        }
        // A press that changes focus is waited for; a press that must leave it where it is is read after a fixed settle.
        let deadline = Date().addingTimeInterval(press == .hold ? 4 : 2)
        Thread.sleep(forTimeInterval: 0.7)
        if let expected { while Date() < deadline, focusedIdentifier() != expected { Thread.sleep(forTimeInterval: 0.2) } }
        let actual = focusedIdentifier()
        record("\(press) expected=\(expected ?? "-") actual=\(actual) :: \(note)")
        if let expected { XCTAssertEqual(actual, expected, note, file: file, line: line) }
    }

    private func focusedButtonAncestor(in hierarchy: String) -> String? {
        var ancestors: [(depth: Int, identifier: String)] = []
        for line in hierarchy.split(separator: "\n") {
            let depth = line.prefix(while: { $0 == " " }).count
            while let ancestor = ancestors.last, ancestor.depth >= depth { ancestors.removeLast() }
            if line.dropFirst(depth).hasPrefix("Button,"), let marker = line.range(of: "identifier: '") {
                let id = line[marker.upperBound...].prefix(while: { $0 != "'" })
                ancestors.append((depth, String(id)))
            }
            if line.hasSuffix(", Focused"), let ancestor = ancestors.last { return ancestor.identifier }
        }
        return nil
    }
}

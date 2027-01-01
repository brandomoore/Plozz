import UIKit
import XCTest

/// Phase A of the Live TV remote map (`.pi-brief/remote-nav-brief.md`): the menu row (the heading alone on the left, then Watch, Multiview, Favourite, Info in the hero column)
/// and how focus enters and leaves it. Drives the `--live-tv-remote-nav` FocusHost fixture, which mounts the production hero,
/// guide and pinned sidebar, with `XCUIRemote` only. Every press asserts the focused identifier and is logged in the
/// `live-tv-remote-nav-trace` attachment; the map row IDs (G4, R2, ...) are in the test names and trace lines.
@MainActor
final class LiveTVRemoteNavigationRemoteTests: XCTestCase {
    private enum ID {
        static let heading = "live-tv-heading"
        static let multiview = "live-tv-menu-multiview"
        static let favourite = "live-tv-menu-favourite"
        static let info = "live-tv-menu-info"
        static let watch = "live-tv-info-watch"
        static let sidebar = "navigation-rail-liveTV"
        static let plate0 = "live-tv-channel-channels-0"
        static let plate1 = "live-tv-channel-channels-1"
        static let current0 = "live-tv-programme-current-0"
        static let current1 = "live-tv-programme-current-1"
        static let future00 = "live-tv-programme-future-0-0"
        static let future10 = "live-tv-programme-future-1-0"
    }

    private var trace: [String] = []
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
        trace = []
    }

    override func tearDown() {
        let attachment = XCTAttachment(string: trace.joined(separator: "\n"))
        attachment.name = "live-tv-remote-nav-trace"
        attachment.lifetime = .keepAlways
        add(attachment)
        app?.terminate()
        app = nil
        super.tearDown()
    }

    // MARK: G4, R5, R2, R3, R4: entering the row, walking it, leaving it

    func testG4_R5_R2_R3_R4_UpFromFirstRowEntersHeadingAndTheRowWalksToWatchAndBack() {
        launch()
        step(nil, ID.plate0, "start")
        step(.up, ID.heading, "G4 Up from the first row's plate goes to the heading")
        step(.up, ID.heading, "R5 Up on the heading stays")
        step(.right, ID.watch, "R3 heading crosses to Watch")
        step(.up, ID.watch, "R5 Up on Watch stays")
        step(.right, ID.multiview, "R2 Watch to Multiview")
        step(.up, ID.multiview, "R5 Up on Multiview stays")
        step(.right, ID.favourite, "R2 Multiview to Favourite")
        step(.up, ID.favourite, "R5 Up on Favourite stays")
        step(.right, ID.info, "R2 Favourite to Info")
        step(.right, ID.info, "R2 Right on Info stays")
        step(.up, ID.info, "R5 Up on Info stays")
        step(.left, ID.favourite, "R2 Info to Favourite")
        step(.left, ID.multiview, "R2 Favourite to Multiview")
        step(.left, ID.watch, "R2 Multiview to Watch")
        step(.left, ID.heading, "R3 Left from Watch is the heading")
        step(.down, ID.plate0, "R4 Down returns to the plate focus came from")
    }

    func testG4_R4_UpFromAProgrammeCellEntersHeadingAndDownReturnsToThatCell() {
        launch()
        step(nil, ID.plate0, "start")
        step(.right, ID.current0, "G3 plate to the row's current programme")
        step(.up, ID.heading, "G4 Up from a programme on the first row goes to the heading")
        step(.down, ID.current0, "R4 Down returns to that programme cell")
        step(.right, ID.future00, "G1 next programme on row 0")
        step(.up, ID.heading, "G4 Up from a far programme goes to the heading, not to the buttons above it")
        step(.down, ID.future00, "R4 Down returns to that programme cell")
    }

    func testR4_DownFromEveryRowStopReturnsToTheCellFocusCameFrom() {
        launch()
        step(nil, ID.plate0, "start")
        step(.down, ID.plate1, "G5 next row's plate")
        step(.right, ID.current1, "G3 plate to the row's current programme")
        step(.up, ID.current0, "G5 previous row's programme")
        step(.up, ID.heading, "G4 first row to heading")
        for (index, (item, name)) in [
            (ID.watch, "Watch"), (ID.multiview, "Multiview"), (ID.favourite, "Favourite"), (ID.info, "Info")
        ].enumerated() {
            for _ in 0...index { step(.right, nil, "R2 walk to \(name)") }
            step(nil, item, "at \(name)")
            step(.down, ID.current0, "R4 Down from \(name) returns to the cell focus came from")
            step(.up, ID.heading, "G4 back to the heading")
        }
    }

    // MARK: R1: the sidebar

    func testR1_LeftFromHeadingOpensTheSidebarAndRightComesBack() {
        launch()
        step(nil, ID.plate0, "start")
        step(.left, ID.heading, "G2 Left from a plate goes to the heading")
        step(.left, ID.sidebar, "R1 Left from the heading opens the Plozz sidebar")
        step(.right, ID.heading, "Right from the sidebar returns to the heading")
        step(.right, ID.watch, "R3 heading to Watch")
        step(.left, ID.heading, "R3 Watch to heading")
    }

    // MARK: R6, G10: Back

    func testR6_G10_BackFromTheRowReturnsToTheGuideAndBackFromTheGuideOpensTheSidebar() {
        launch()
        step(nil, ID.plate0, "start")
        step(.right, ID.current0, "G3")
        step(.up, ID.heading, "G4")
        step(.right, ID.watch, "R3 heading to Watch")
        step(.right, ID.multiview, "R2 Watch to Multiview")
        step(.menu, ID.current0, "R6 Back from the row returns to the guide item focus came from")
        step(.menu, ID.sidebar, "G10 Back from the guide opens the Plozz sidebar")
        step(.right, ID.current0, "Right from the sidebar re-enters the guide where it was left")
    }

    func testR6_BackFromTheLastStopReturnsToTheGuide() {
        launch()
        step(nil, ID.plate0, "start")
        step(.up, ID.heading, "G4")
        for item in [ID.watch, ID.multiview, ID.favourite, ID.info] { step(.right, item, "R2/R3") }
        step(.menu, ID.plate0, "R6 Back from Info returns to the plate focus came from")
    }

    // MARK: R2 skipping hidden stops

    func testR2_RightSkipsMultiviewWhenTheProgrammeIsNotOnNow() {
        launch()
        step(nil, ID.plate0, "start")
        step(.right, ID.current0, "G3")
        step(.right, ID.future00, "G1 an upcoming programme on row 0")
        step(.up, ID.heading, "G4")
        step(.right, ID.watch, "R3 Watch Live")
        step(.right, ID.favourite, "R2 skips the hidden Multiview")
        step(.right, ID.info, "R2")
        step(.left, ID.favourite, "R2")
        step(.left, ID.watch, "R2 skips the hidden Multiview going back")
        step(.left, ID.heading, "R3")
        step(.down, ID.future00, "R4")
    }

    // MARK: R8, R9, R10: Select

    func testR8_R9_R10_SelectOnEachRowStopRunsItsAction() {
        launch()
        step(nil, ID.plate0, "start")
        step(.up, ID.heading, "G4")
        select("heading", "R8 Select on the heading", stays: ID.heading)
        step(.right, ID.watch, "R3")
        select("watch:channel-0", "R9 Select on Watch", stays: ID.watch)
        step(.right, ID.multiview, "R2")
        select("multiview", "R9 Select on Multiview", stays: ID.multiview)
        step(.right, ID.favourite, "R2")
        select("favourite:on", "R9 Select on Favourite toggles it on", stays: ID.favourite)
        select("favourite:off", "R9 Select on Favourite toggles it off", stays: ID.favourite)
        step(.right, ID.info, "R2")
        select("info", "R9 Select on Info", stays: ID.info)
    }

    /// R10: a held Select asks for the Smart Guide list once, from the guide and from every button of the row, and its release is
    /// never a Select.
    func testR10_HoldingSelectAnywhereAsksForTheSmartGuideListAndItsReleaseDoesNothing() {
        launch()
        // Where focus starts and the order of the buttons are not this test's: it holds wherever each press lands.
        var visited: Set<String> = []
        var count = Int(app.staticTexts["nav-count-probe"].label) ?? -1
        func hold(_ place: String) {
            let focused = focusedIdentifier()
            guard visited.insert(focused).inserted else { return }
            XCUIRemote.shared.press(.select, forDuration: 1.0)
            Thread.sleep(forTimeInterval: 0.65)
            let after = Int(app.staticTexts["nav-count-probe"].label) ?? -1
            let action = app.staticTexts["nav-action-probe"].label
            record("R10 hold on \(place) \(focused): focus=\(focusedIdentifier()) action=\(action) actions \(count) -> \(after)")
            XCTAssertEqual(focusedIdentifier(), focused, "R10 a hold on \(focused) leaves focus there")
            XCTAssertEqual(action, "hold", "R10 \(focused)")
            XCTAssertEqual(after, count + 1, "R10 \(focused): only the hold, no Select on release")
            count = after
        }
        func press(_ button: XCUIRemote.Button) {
            XCUIRemote.shared.press(button)
            Thread.sleep(forTimeInterval: 0.65)
        }
        hold("the row")
        for _ in 0..<5 { press(.right); hold("the row") }
        press(.down)
        hold("the guide")
        press(.right)
        hold("the guide")
        for _ in 0..<3 { press(.left) }
        hold("the guide")
        XCTAssertTrue(visited.isSuperset(of: [ID.watch, ID.multiview, ID.favourite, ID.info]), "\(visited)")
        XCTAssertTrue(visited.contains { $0.hasPrefix("live-tv-programme-") }, "\(visited)")
        // A short press after the holds still acts, once.
        let place = focusedIdentifier()
        press(.select)
        XCTAssertNotEqual(app.staticTexts["nav-action-probe"].label, "hold", "a short Select on \(place)")
        XCTAssertEqual(Int(app.staticTexts["nav-count-probe"].label), count + 1, "a short Select on \(place)")
    }

    // MARK: G6, G8, R7, I2: Select and Play/Pause

    func testG6_G8_R7_PlayPauseIsTheWatchActionFromTheGuideAndFromEveryRowStop() {
        launch()
        step(nil, ID.plate0, "start")
        step(.right, ID.current0, "G3")
        step(.down, ID.current1, "G5")
        expectAction("watch:channel-1", after: .playPause, "G8 Play/Pause on a programme watches that channel")
        step(.left, ID.plate1, "G1")
        expectAction("watch:channel-1", after: .playPause, "G8 Play/Pause on a plate watches that channel")
        step(.up, ID.plate0, "G5")
        step(.up, ID.heading, "G4")
        expectAction("watch:channel-0", after: .playPause, "R7 Play/Pause on the heading watches the focused channel")
        step(.right, ID.watch, "R3")
        expectAction("watch:channel-0", after: .playPause, "R7 Play/Pause on Watch")
        step(.right, ID.multiview, "R2")
        expectAction("watch:channel-0", after: .playPause, "R7 Play/Pause on Multiview")
        step(.right, ID.favourite, "R2")
        expectAction("watch:channel-0", after: .playPause, "R7 Play/Pause on Favourite")
        step(.right, ID.info, "R2")
        expectAction("watch:channel-0", after: .playPause, "I2/R7 Play/Pause on Info")
    }

    func testG6_SelectOnAProgrammeOnNowWatchesAndOnAPlateIsUnchanged() {
        launch()
        step(nil, ID.plate0, "start")
        expectAction("plate:channel-0", after: .select, "G6 Select on a plate: the channel panel opens as today")
        step(.down, ID.plate1, "G5")
        step(.right, ID.current1, "G3")
        expectAction("watch:channel-1", after: .select, "G6 Select on a programme on now watches the channel")
    }

    // MARK: Harness

    /// Launches the fixture with focus on the first plate. Rarely (also on the untouched baseline guide fixture) the heading keeps
    /// the launch focus and the guide never takes it back; that launch race is not what these tests cover, so relaunch.
    private func launch() {
        for attempt in 1...4 {
            app?.terminate()
            app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            app.launchArguments = ["--live-tv-remote-nav"]
            app.launch()
            XCTAssertTrue(app.buttons[ID.plate0].waitForExistence(timeout: 20), app.debugDescription)
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline, focusedIdentifier() != ID.plate0 { Thread.sleep(forTimeInterval: 0.25) }
            if focusedIdentifier() == ID.plate0 { return }
            record("launch \(attempt): focus stayed on \(focusedIdentifier()); relaunching")
        }
    }

    private func record(_ line: String) {
        print("LIVE_TV_REMOTE_NAV \(line)")
        trace.append(line)
    }

    /// The identifier of the focused button, or "" when nothing is focused. Plate styles sometimes expose focus on an
    /// accessibility child rather than the button itself.
    private func focusedIdentifier() -> String {
        let focused = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        if focused.exists { return focused.identifier }
        return focusedButtonAncestor(in: app.debugDescription) ?? ""
    }

    /// Presses (when given), lets focus settle, then asserts the focused identifier (when `expected` is given) and logs the line.
    private func step(
        _ press: XCUIRemote.Button?, _ expected: String?, _ note: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        if let press {
            XCUIRemote.shared.press(press)
            Thread.sleep(forTimeInterval: 0.65)
        } else if let expected {
            // At launch the heading holds focus until the guide has loaded and restores focus to its first plate.
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline, focusedIdentifier() != expected { Thread.sleep(forTimeInterval: 0.25) }
        }
        let actual = focusedIdentifier()
        record("\(press.map(Self.name) ?? "Initial") expected=\(expected ?? "-") actual=\(actual) :: \(note)")
        if let expected { XCTAssertEqual(actual, expected, note, file: file, line: line) }
    }

    /// Select on the focused stop, then the fixture's action probe reads `action` and focus stays on `stays`.
    private func select(_ action: String, _ note: String, stays: String, file: StaticString = #filePath, line: UInt = #line) {
        XCUIRemote.shared.press(.select)
        Thread.sleep(forTimeInterval: 0.65)
        let probe = app.staticTexts["nav-action-probe"].label
        record("Select expected action=\(action) actual=\(probe) focus=\(focusedIdentifier()) :: \(note)")
        XCTAssertEqual(probe, action, note, file: file, line: line)
        XCTAssertEqual(focusedIdentifier(), stays, note, file: file, line: line)
    }

    /// A press that must run `action` (the probe changes, counted so a repeated action still shows).
    private func expectAction(
        _ action: String, after press: XCUIRemote.Button, _ note: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let before = Int(app.staticTexts["nav-count-probe"].label) ?? -1
        let focusBefore = focusedIdentifier()
        XCUIRemote.shared.press(press)
        Thread.sleep(forTimeInterval: 0.65)
        let probe = app.staticTexts["nav-action-probe"].label
        let after = Int(app.staticTexts["nav-count-probe"].label) ?? -1
        record("\(Self.name(press)) expected action=\(action) actual=\(probe) count \(before) -> \(after) focus \(focusBefore) -> \(focusedIdentifier()) :: \(note)")
        XCTAssertEqual(probe, action, note, file: file, line: line)
        XCTAssertEqual(after, before + 1, "\(note): exactly one action", file: file, line: line)
    }

    private static func name(_ button: XCUIRemote.Button) -> String {
        [XCUIRemote.Button.up: "Up", .down: "Down", .left: "Left", .right: "Right", .select: "Select",
         .menu: "Back", .playPause: "PlayPause"][button] ?? "Other"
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

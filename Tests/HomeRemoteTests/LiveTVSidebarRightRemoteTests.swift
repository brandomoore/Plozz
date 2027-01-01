import UIKit
import XCTest

/// Right from the Plozz sidebar opened from the Live TV guide (G10, R6) and from the heading (R1), on the production-wired screen
/// (`--live-root-fixture` inside the real `NavigationRailShell`, pinned guide). Drives it with `XCUIRemote` only; every press asserts
/// the focused identifier and is logged in the `live-tv-sidebar-right-trace` attachment.
///
/// Remote map: R1 Left from the heading opens the sidebar and Right from the sidebar returns to the heading (R3 is not involved);
/// G10 Back from the guide opens the sidebar and Right from the sidebar re-enters the guide where it was left.
@MainActor
final class LiveTVSidebarRightRemoteTests: XCTestCase {
    private enum ID {
        static let heading = "live-tv-heading"
        static let watch = "live-tv-info-watch"
        static let sidebar = "navigation-rail-liveTV"
        static func plate(_ row: Int) -> String { "live-tv-channel-channels-\(row)" }
        static func programme(row: Int, start: Int) -> String { "live-tv-programme-row-\(row)@\(start)" }
        static let programmePrefix = "live-tv-programme-"
    }

    private enum Press { case up, down, left, right, menu }

    private static let slot = 1_800

    private var trace: [String] = []
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        trace = []
    }

    override func tearDown() {
        let attachment = XCTAttachment(string: trace.joined(separator: "\n"))
        attachment.name = "live-tv-sidebar-right-trace"
        attachment.lifetime = .keepAlways
        add(attachment)
        app?.terminate()
        app = nil
        super.tearDown()
    }

    // MARK: R1: the sidebar opened from the heading

    func testR1_FromTheHeading_RightFromTheSidebarReturnsToTheHeading() {
        launch()
        enterFirstPlate()
        step(.left, ID.heading, "G2 Left from the plate goes to the heading")
        step(.left, ID.sidebar, "R1 Left from the heading opens the Plozz sidebar")
        step(.right, ID.heading, "R1 Right from the sidebar returns to the heading")
        step(.right, ID.watch, "R3 heading to Watch")
    }

    // MARK: G10 and R6: the sidebar opened from the guide

    func testG10_FromTheGuide_RightFromTheSidebarReentersTheProgrammeWhereItWasLeft() {
        launch()
        enterFirstPlate()
        let start = programmeOnNow(row: 1)
        let onNow = ID.programme(row: 1, start: start)
        step(.menu, ID.sidebar, "G10 Back from the guide opens the Plozz sidebar")
        step(.right, onNow, "G10/R1 Right from the sidebar re-enters the guide on the programme it was left on")
    }

    // MARK: Harness

    private func launch() {
        app?.terminate()
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--live-root-fixture", "--visual-focus-fixture", "--live-root-pinned-guide", "--live-root-heading-nav"]
        app.launch()
        XCTAssertTrue(app.buttons[ID.plate(1)].waitForExistence(timeout: 40), app.debugDescription)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            [ID.plate(1), ID.heading].contains(self.focusedIdentifier())
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed, "launch focus: \(focusedIdentifier())")
        record("launch: focus \(focusedIdentifier())")
    }

    /// From the launch focus to the first plate (Down from the heading enters the guide after launch).
    private func enterFirstPlate() {
        if focusedIdentifier() == ID.heading { step(.down, ID.plate(1), "R4 after launch") }
        step(nil, ID.plate(1), "start")
    }

    /// Right from row `row`'s plate onto its programme on now; returns that programme's start.
    private func programmeOnNow(row: Int) -> Int {
        step(.right, nil, "G3 plate to the row's programme on now")
        let focused = focusedIdentifier()
        let prefix = "\(ID.programmePrefix)row-\(row)@"
        XCTAssertTrue(focused.hasPrefix(prefix), "G3 landed on row \(row)'s programme: \(focused)")
        guard let start = Int(focused.dropFirst(prefix.count)) else {
            XCTFail("no start in \(focused)")
            return 0
        }
        return start
    }

    private func record(_ line: String) {
        print("LIVE_TV_SIDEBAR_RIGHT \(line)")
        trace.append(line)
    }

    /// The identifier of the focused button ("" when nothing is focused); a programme cell is named by the fixture id in its title.
    private func focusedIdentifier() -> String {
        let focused = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        if focused.exists { return Self.key(identifier: focused.identifier, label: focused.label) }
        return ""
    }

    private static func key(identifier: String, label: String) -> String {
        guard identifier.hasPrefix(ID.programmePrefix),
              let token = label.range(of: #"row-[0-9]+@[0-9]+"#, options: .regularExpression) else { return identifier }
        return ID.programmePrefix + label[token]
    }

    private func waitForFocus(_ identifier: String, timeout: TimeInterval) -> Bool {
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.focusedIdentifier() == identifier
        }, object: nil)
        return XCTWaiter.wait(for: [focused], timeout: timeout) == .completed
    }

    /// Presses (when given), waits for focus to reach `expected` (or, with none given, to move), then asserts and logs the line.
    private func step(_ press: Press?, _ expected: String?, _ note: String, file: StaticString = #filePath, line: UInt = #line) {
        let before = focusedIdentifier()
        switch press {
        case .up: XCUIRemote.shared.press(.up)
        case .down: XCUIRemote.shared.press(.down)
        case .left: XCUIRemote.shared.press(.left)
        case .right: XCUIRemote.shared.press(.right)
        case .menu: XCUIRemote.shared.press(.menu)
        case nil: break
        }
        if let expected {
            _ = waitForFocus(expected, timeout: 6)
        } else if press != nil {
            let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let now = self.focusedIdentifier()
                return !now.isEmpty && now != before
            }, object: nil)
            _ = XCTWaiter.wait(for: [moved], timeout: 6)
        }
        let actual = focusedIdentifier()
        record("\(press.map { "\($0)" } ?? "Initial") from=\(before) expected=\(expected ?? "-") actual=\(actual) :: \(note)")
        if let expected { XCTAssertEqual(actual, expected, note, file: file, line: line) }
    }
}

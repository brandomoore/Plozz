import CoreGraphics
import UIKit
import XCTest

/// Phase C of the Live TV remote map (`.pi-brief/remote-nav-brief.md`): reminders (G7, I1 reminder part, S1–S5). Drives the production
/// `LiveTVView` (`--live-root-fixture --visual-focus-fixture --live-root-pinned-guide`) with `XCUIRemote` only.
/// `--live-root-upcoming` gives every channel later programmes ("Evening Highlights", "Late Night Sports Roundup Extended Edition",
/// "Overnight Replay") on shared start times, and hosts the app's transient toast, whose words are read from `reminder-toast-probe`.
/// Reminders are UI and session state only: nothing here expects a notification, a persisted reminder or a channel switch.
///
/// Every press asserts the focused identifier; every focused element is also checked against the focus-rendering gate
/// (hard gate check 2): the focus fill sampled across its full width in the screenshot must be uniform (no grey part, no split).
/// One screenshot per map row's end state is attached (`shot-<row>`), with the trace in `live-tv-reminder-trace`.
@MainActor
final class LiveTVReminderRemoteTests: XCTestCase {
    private enum ID {
        static let heading = "live-tv-heading"
        static let watch = "live-tv-info-watch"
        static let info = "live-tv-menu-info"
        static let plate1 = "live-tv-channel-channels-1"
        static let plate2 = "live-tv-channel-channels-2"
        static let when = "live-tv-reminder-when"
        static let then = "live-tv-reminder-then"
        static let turnOn = "live-tv-reminder-turn-on"
        static let notNow = "live-tv-reminder-not-now"
        static let sheet = "live-tv-reminder-setup"
        static let panelRemind = "live-tv-panel-remind"
        static let panelWatch = "live-tv-panel-watch"
        static let toast = "reminder-toast-probe"
    }

    private enum Press { case up, down, left, right, select, menu }

    /// The programme cells' identifiers. The guide's ids are hashed by the source, so the walk reads them off the focused cell.
    private var now1 = "", evening1 = "", evening2 = "", late1 = ""
    private var trace: [String] = []
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipIf(true, "Reminders are hidden until something delivers them (`LiveTVReminders.isAvailable`).")
        continueAfterFailure = false
        trace = []
    }

    override func tearDown() {
        let attachment = XCTAttachment(string: trace.joined(separator: "\n"))
        attachment.name = "live-tv-reminder-trace"
        attachment.lifetime = .keepAlways
        add(attachment)
        app?.terminate()
        app = nil
        super.tearDown()
    }

    // MARK: G7, S1, S5: the first Select on a later programme asks to turn reminders on; Back closes it with no reminder

    func testG7_S1_S5_FirstSelectOnALaterProgrammeOpensTheSheetOnTurnOnAndBackSetsNothing() {
        launchOnEvening()
        step(.select, ID.turnOn, "G7/S1 the first Select on a later programme opens Turn On Reminders, on Turn On")
        XCTAssertTrue(app.descendants(matching: .any)[ID.sheet].exists, "the sheet is on screen")
        XCTAssertEqual(toastLog(), "", "nothing was set yet")
        shot("S1-sheet-opened")
        step(.menu, evening1, "S5 Back closes the sheet onto the cell that asked, with no reminder")
        XCTAssertFalse(app.descendants(matching: .any)[ID.sheet].exists, "the sheet closed")
        XCTAssertFalse(cellHasReminder(evening1), "S5 no reminder was set")
        XCTAssertEqual(toastLog(), "", "S5 no toast")
        shot("S5-back-no-reminder")
    }

    // MARK: S1, S2, S3: the sheet's focus table and its two choices

    func testS1_S2_S3_TheSheetsFocusTableAndTheChoicesCycleOnSelect() {
        launchOnEvening()
        step(.select, ID.turnOn, "S1 sheet opens on Turn On")
        step(.up, ID.then, "S1 Up from Turn On goes to Then")
        step(.up, ID.when, "S1 Up from Then goes to When")
        step(.up, ID.when, "S1 Up on When stays")
        step(.left, ID.when, "S2 Left on When stays: the sheet traps focus")
        step(.right, ID.when, "S2 Right on When stays")
        step(.down, ID.then, "S1 Down from When goes to Then")
        step(.down, ID.turnOn, "S1 Down from Then lands on Turn On")
        step(.down, ID.turnOn, "S1 Down on Turn On stays")
        step(.right, ID.notNow, "S2 Right goes to Not Now")
        step(.right, ID.notNow, "S2 Right on Not Now stays")
        step(.up, ID.then, "S1 Up from Not Now goes to Then")
        step(.down, ID.turnOn, "S1 Down from Then lands on Turn On")
        step(.left, ID.turnOn, "S2 Left on Turn On stays: the sheet traps focus")
        shot("S2-turn-on-focused")
        step(.up, ID.then, "S1")
        step(.up, ID.when, "S1")
        let when = value(of: ID.when)
        step(.select, ID.when, "S3 Select on When cycles its value and stays on it")
        XCTAssertNotEqual(value(of: ID.when), when, "S3 When changed: \(when) -> \(value(of: ID.when))")
        let then = value(of: ID.then)
        step(.down, ID.then, "S1")
        step(.select, ID.then, "S3 Select on Then cycles its value and stays on it")
        XCTAssertNotEqual(value(of: ID.then), then, "S3 Then changed: \(then) -> \(value(of: ID.then))")
        shot("S3-choices-cycled")
        step(.down, ID.turnOn, "S1")
        step(.right, ID.notNow, "S2")
        step(.select, evening1, "S5 Not Now closes onto the cell with no reminder")
        XCTAssertFalse(cellHasReminder(evening1), "Not Now sets no reminder")
        XCTAssertEqual(toastLog(), "", "Not Now shows no toast")
        // Reminders are still off: the sheet comes back, and the choices made last time are kept for the session.
        step(.select, ID.turnOn, "G7 the sheet asks again after Not Now")
        step(.up, ID.then, "S1")
        step(.up, ID.when, "S1")
        XCTAssertNotEqual(value(of: ID.when), when, "the choice was kept for the session")
    }

    // MARK: S4, G7: Turn On sets the reminder; Select toggles it; one per start time

    func testS4_G7_TurnOnSetsTheReminderThenSelectTogglesAndOnePerStartTimeMovesIt() {
        launchOnEvening()
        step(.select, ID.turnOn, "S1")
        step(.select, evening1, "S4 Turn On sets the reminder and closes onto the cell that asked")
        XCTAssertTrue(cellHasReminder(evening1), "S4 the cell has its reminder")
        XCTAssertTrue(toastLog().contains("Reminder set"), "S4 toast: \(toastLog())")
        XCTAssertTrue(toastLog().contains("Evening Highlights"), "the toast names the programme: \(toastLog())")
        shot("S4-turn-on-reminder-set")

        step(.select, evening1, "G7 Select on a programme that has one removes it (no second sheet)")
        XCTAssertFalse(app.descendants(matching: .any)[ID.sheet].exists, "no sheet the second time")
        XCTAssertFalse(cellHasReminder(evening1), "G7 the reminder is gone")
        XCTAssertTrue(toastLog().contains("Reminder removed"), "toast: \(toastLog())")
        shot("G7-reminder-removed")
        step(.select, evening1, "G7 Select sets it again")
        XCTAssertTrue(cellHasReminder(evening1))

        step(.right, nil, "G3 Right to the next later programme")
        late1 = focusedIdentifier()
        XCTAssertTrue(cellLabel(late1).contains("Late Night"), "the next later programme: \(cellLabel(late1))")
        step(.select, late1, "G7 a different start time: its own reminder")
        XCTAssertTrue(cellHasReminder(late1) && cellHasReminder(evening1), "reminders at different times coexist")
        shot("G7-two-reminders")

        step(.left, evening1, "G3")
        step(.down, nil, "G7 Down to the next channel's programme at the same start")
        // Down from a cell lands on the cell beneath; it is the second channel's "Evening Highlights" (same start time).
        evening2 = focusedIdentifier()
        XCTAssertNotEqual(evening2, evening1)
        XCTAssertTrue(cellLabel(evening2).contains("Evening Highlights"), "the next channel's programme: \(cellLabel(evening2))")
        step(.select, evening2, "G7 one reminder per start time: this one moves here")
        XCTAssertTrue(toastLog().contains("Reminder moved"), "toast: \(toastLog())")
        XCTAssertTrue(cellHasReminder(evening2), "the new cell has it")
        XCTAssertFalse(cellHasReminder(evening1), "the old cell lost it: one per start time")
        XCTAssertTrue(cellHasReminder(late1), "a different start time is untouched")
        shot("G7-moved-to-next-channel")
    }

    // MARK: G7 other cells: on-now and a plate keep their own Select

    func testG7_SelectOnTheProgrammeOnNowIsNotAReminder() {
        launch()
        stepOntoNow()
        XCUIRemote.shared.press(.select)
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertFalse(app.descendants(matching: .any)[ID.sheet].exists, "no reminder sheet for the programme on now")
        XCTAssertEqual(toastLog(), "", "no reminder toast for the programme on now")
        shot("G7-on-now-select-is-not-a-reminder")
    }

    // MARK: I1: the Info panel's Remind Me, then the sheet from the panel

    func testI1_InfoPanelHeadlinesTheLaterProgrammeWithRemindMeAndTheSheetReturnsToThePanel() {
        launchOnEvening()
        step(.up, ID.heading, "G4 Up from the first row")
        step(.right, ID.watch, "R3")
        for _ in 0..<3 { XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.65) }
        XCTAssertEqual(focusedIdentifier(), ID.info, "R2 Info is the last stop")
        step(.select, ID.panelRemind, "I1 Info on a later programme: the panel leads with Remind Me")
        XCTAssertTrue(app.buttons[ID.panelRemind].label.contains("Remind Me"), "label: \(app.buttons[ID.panelRemind].label)")
        shot("I1-panel-remind-me")
        step(.select, ID.turnOn, "I1 Select on Remind Me the first time opens the sheet")
        step(.menu, ID.panelRemind, "S5 Back from the sheet returns to the panel's Remind Me, nothing set")
        XCTAssertTrue(app.buttons[ID.panelRemind].label.contains("Remind Me"), "no reminder: \(app.buttons[ID.panelRemind].label)")
        step(.select, ID.turnOn, "I1")
        step(.select, ID.panelRemind, "S4 Turn On sets it and returns to the panel")
        XCTAssertTrue(app.buttons[ID.panelRemind].label.contains("Reminder Set"), "label: \(app.buttons[ID.panelRemind].label)")
        XCTAssertTrue(toastLog().contains("Reminder set"), "toast: \(toastLog())")
        shot("I1-panel-reminder-set")
        step(.right, ID.panelWatch, "I1 Right goes on to Watch Live")
        step(.left, ID.panelRemind, "I1 Left returns to Remind Me")
        step(.select, ID.panelRemind, "I1 Select toggles it off")
        XCTAssertTrue(app.buttons[ID.panelRemind].label.contains("Remind Me"), "label: \(app.buttons[ID.panelRemind].label)")
        step(.menu, ID.info, "I3 Back closes the panel onto the Info button")
    }

    /// I1/I3 on the reminder-led panel: the press means what the focus it STARTED from says, never where focus lands afterwards.
    /// Left from Watch Live walks to Remind Me (native); Left from Remind Me, the first control, closes onto Info.
    func testI3_LeftFromWatchLiveWalksToRemindMeAndLeftFromRemindMeClosesOntoInfo() {
        launchOnEvening()
        step(.up, ID.heading, "G4 Up from the first row")
        step(.right, ID.watch, "R3")
        for _ in 0..<3 { XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.65) }
        XCTAssertEqual(focusedIdentifier(), ID.info, "R2 Info is the last stop")
        step(.select, ID.panelRemind, "I1 the panel leads with Remind Me")
        step(.right, ID.panelWatch, "I1 Right goes on to Watch Live")
        step(.left, ID.panelRemind, "I1 Left from Watch Live walks to Remind Me and does not close the panel")
        XCTAssertTrue(app.buttons[ID.panelRemind].exists, "the panel is still open")
        step(.left, ID.info, "I3 Left from Remind Me, the first control, closes onto the Info button")
        XCTAssertFalse(app.buttons[ID.panelRemind].exists, "the panel closed")
        shot("I3-left-from-remind-me-closes")
    }

    // MARK: Harness

    private func launch() {
        for attempt in 1...4 {
            app?.terminate()
            app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            app.launchArguments = ["--live-root-fixture", "--visual-focus-fixture", "--live-root-pinned-guide", "--live-root-upcoming"]
            app.launch()
            XCTAssertTrue(app.buttons[ID.plate1].waitForExistence(timeout: 30), app.debugDescription)
            let deadline = Date().addingTimeInterval(14)
            while Date() < deadline, focusedIdentifier() != ID.plate1 {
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

    /// Launches and walks plate → on now → the first later programme of the first row.
    private func launchOnEvening() {
        launch()
        stepOntoNow()
        step(.right, nil, "G3 on to the first later programme")
        evening1 = focusedIdentifier()
        XCTAssertTrue(cellLabel(evening1).contains("Evening Highlights"), "the first later programme: \(cellLabel(evening1))")
    }

    private func stepOntoNow() {
        step(.right, nil, "G3 plate to the programme on now")
        now1 = focusedIdentifier()
        XCTAssertTrue(now1.hasPrefix("live-tv-programme-"), "focus is on a programme: \(now1)")
        XCTAssertTrue(cellLabel(now1).contains("Championship final"), "the programme on now: \(cellLabel(now1))")
    }

    private func cellLabel(_ identifier: String) -> String { app.buttons[identifier].label }

    private func record(_ line: String) {
        print("LIVE_TV_REMINDER \(line)")
        trace.append(line)
    }

    private func focusedIdentifier() -> String {
        let focused = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        if focused.exists { return focused.identifier }
        return focusedButtonAncestor(in: app.debugDescription) ?? ""
    }

    private func value(of identifier: String) -> String {
        (app.buttons[identifier].value as? String) ?? app.buttons[identifier].label
    }

    /// Whether the programme cell reports a reminder (its accessibility value says so; the bell itself is hidden from VoiceOver).
    private func cellHasReminder(_ identifier: String) -> Bool {
        let button = app.buttons[identifier]
        return ((button.value as? String) ?? "").localizedCaseInsensitiveContains("reminder set")
            || button.label.localizedCaseInsensitiveContains("reminder set")
    }

    private func toastLog() -> String {
        let probe = app.staticTexts[ID.toast]
        return probe.exists ? probe.label : ""
    }

    /// Presses, lets focus settle, asserts the focused identifier (when `expected` is given), checks the focus fill and logs the line.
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
        }
        let deadline = Date().addingTimeInterval(2.5)
        Thread.sleep(forTimeInterval: 0.7)
        if let expected { while Date() < deadline, focusedIdentifier() != expected { Thread.sleep(forTimeInterval: 0.2) } }
        let actual = focusedIdentifier()
        record("\(press) expected=\(expected ?? "-") actual=\(actual) :: \(note)")
        if let expected { XCTAssertEqual(actual, expected, note, file: file, line: line) }
        if !actual.isEmpty { assertUniformFocusFill(of: actual, note, file: file, line: line) }
    }

    private func failureShot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "failure-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "shot-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        record("screenshot shot-\(name)")
    }

    // MARK: Focus rendering (hard gate check 2)

    /// Samples the screenshot along two horizontal lines through the focused element (just inside its top and bottom edges, clear of
    /// its text), across its full visible width. The focus fill must be one colour (no grey part, no split) and bright.
    private func assertUniformFocusFill(of identifier: String, _ note: String, file: StaticString, line: UInt) {
        let element = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        guard element.exists else { return }
        let screen = app.frame
        let frame = element.frame.intersection(screen)
        guard frame.width > 40, frame.height > 20 else { return }
        let shot = app.screenshot().image
        guard let cg = shot.cgImage else { return }
        let scale = CGFloat(cg.width) / screen.width
        guard let rows = Self.sampleRows(of: cg, frame: frame, scale: scale) else { return }
        // A focused CURRENT programme deliberately draws the elapsed-time track (unchanged from base): the part before "now" is darker,
        // so the row is two uniform levels with one step (darker first, in reading order). Every other element is one level.
        let isCurrent = identifier.hasPrefix("live-tv-programme-") && cellLabel(identifier).contains("Championship final")
        for (index, row) in rows.enumerated() {
            guard let low = row.min(), let high = row.max() else { continue }
            let spread = high - low
            if !isCurrent || spread <= 0.10 {
                let report = String(format: "%@ row%d n=%d spread=%.3f min=%.3f", identifier, index, row.count, spread, low)
                record("  focus-fill \(report)")
                if spread > 0.10 { failureShot("fill-\(identifier)-row\(index)-frame-\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width))x\(Int(frame.height))") }
                XCTAssertLessThanOrEqual(spread, 0.10, "focus fill is not uniform (\(report)) :: \(note)", file: file, line: line)
                continue
            }
            // Two levels: the elapsed track, then the fill. Cut at the largest jump between neighbouring samples.
            var cut = 1
            var jump: CGFloat = 0
            for i in 1..<row.count where abs(row[i] - row[i - 1]) > jump { jump = abs(row[i] - row[i - 1]); cut = i }
            let track = Array(row[..<cut]), fill = Array(row[cut...])
            let trackSpread = (track.max() ?? 0) - (track.min() ?? 0), fillSpread = (fill.max() ?? 0) - (fill.min() ?? 0)
            let trackMean = track.reduce(0, +) / CGFloat(max(track.count, 1)), fillMean = fill.reduce(0, +) / CGFloat(max(fill.count, 1))
            let report = String(format: "%@ row%d elapsed-track samples=%d fill samples=%d edge at sample %d of %d, track spread=%.3f mean=%.3f, fill spread=%.3f mean=%.3f", identifier, index, track.count, fill.count, cut, row.count, trackSpread, trackMean, fillSpread, fillMean)
            record("  focus-fill \(report)")
            XCTAssertLessThanOrEqual(trackSpread, 0.10, "elapsed track is not uniform (\(report)) :: \(note)", file: file, line: line)
            XCTAssertLessThanOrEqual(fillSpread, 0.10, "fill beyond the track is not uniform (\(report)) :: \(note)", file: file, line: line)
            XCTAssertLessThan(trackMean, fillMean, "the part before now is the darker one (\(report)) :: \(note)", file: file, line: line)
            XCTAssertGreaterThan(fill.count, 3, "there is fill beyond the track (\(report)) :: \(note)", file: file, line: line)
        }
    }

    /// Two rows of luminance values inside `frame`: 16% down from the top and 16% up from the bottom (clear of the text), from a pill's
    /// rounded end to the other, every fourth pixel. A half-highlighted cell (white on one side, grey on the other) has a large spread.
    private static func sampleRows(of image: CGImage, frame: CGRect, scale: CGFloat) -> [[CGFloat]]? {
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let inset = min(frame.height * 0.5, frame.width / 4)
        var rows: [[CGFloat]] = []
        for fraction in [0.16, 0.84] {
            let y = Int((frame.minY + frame.height * fraction) * scale)
            guard y >= 0, y < height else { continue }
            var row: [CGFloat] = []
            var x = Int((frame.minX + inset) * scale)
            let end = min(Int((frame.maxX - inset) * scale), width - 1)
            while x < end {
                let o = (y * width + x) * 4
                row.append((0.2126 * CGFloat(data[o]) + 0.7152 * CGFloat(data[o + 1]) + 0.0722 * CGFloat(data[o + 2])) / 255)
                x += 4
            }
            if row.count > 4 { rows.append(row) }
        }
        return rows.isEmpty ? nil : rows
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

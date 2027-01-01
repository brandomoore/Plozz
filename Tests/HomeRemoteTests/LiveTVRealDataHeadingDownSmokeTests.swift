import XCTest

/// Local-only real-data smoke check (never CI): attaches to the Plozz already installed on a simulator and only
/// presses the remote. It skips unless `PLOZZ_REAL_DATA_SMOKE=1` is in the runner environment. Never press Select inside the
/// guide (that watches); auto-preview must be off before it runs.
final class LiveTVRealDataHeadingDownSmokeTests: XCTestCase {
    private static let heading = "live-tv-heading"
    private var app: XCUIApplication!
    private var trace: [String] = []

    func testOwnerState_ReapplyTheFilter_ProgrammeEndsAndTheGuideRolls_DownFromTheHeadingEntersTheGuide() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PLOZZ_REAL_DATA_SMOKE"] == "1", "real-data smoke is opt-in")
        continueAfterFailure = true
        defer {
            let attachment = XCTAttachment(string: trace.joined(separator: "\n"))
            attachment.name = "real-data-heading-down-trace"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz")
        app.activate()
        XCTAssertTrue(app.buttons[Self.heading].waitForExistence(timeout: 60), "Live TV heading on screen")
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !self.focused().isEmpty }, object: nil)
        _ = XCTWaiter.wait(for: [settled], timeout: 20)
        record("start: focus \(focused()) heading '\(app.buttons[Self.heading].label)'")
        shot("0-start")

        // Into the guide (launch / R4), then Up to the heading (G4).
        if focused() == Self.heading { press(.down, "R4 Down from the heading") }
        XCTAssertTrue(inGuide(), "Down from the heading entered the guide: \(focused())")
        for _ in 0..<40 where focused() != Self.heading { press(.up, "Up towards the heading") }
        XCTAssertEqual(focused(), Self.heading)

        // R8 Select on the heading opens the list on the current filter; L2 Select re-applies it (owner's filter unchanged).
        press(.select, "R8 Select on the heading opens the list")
        let filter = focused()
        XCTAssertTrue(filter.hasPrefix("live-tv-filter-row-"), "the list opened on a filter row: \(filter)")
        let applies = filter.hasPrefix("live-tv-filter-row-") && !filter.lowercased().contains("new") && !filter.lowercased().contains("search")
        press(applies ? .select : .menu, applies ? "L2 re-apply \(filter)" : "R4 Back closes the list (not a filter row)")
        XCTAssertEqual(focused(), Self.heading, "L2 focus stays on the heading")
        shot("1-filter-applied")

        // L2: Down enters the first row's programme on now; Up returns to the heading with it remembered.
        press(.down, "L2 Down after the filter")
        let remembered = focused()
        XCTAssertTrue(inGuide(), "Down after the filter entered the guide: \(remembered)")
        let rememberedLabel = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch.label
        record("remembered \(remembered) '\(rememberedLabel)'")
        press(.up, "G4 Up to the heading")
        XCTAssertEqual(focused(), Self.heading)

        // Wait on the real clock for the next :00/:30 roll (+150 s for the guide to roll), never pressing anything.
        let now = Date().timeIntervalSince1970
        let roll = (floor(now / 1_800) + 1) * 1_800 + 150
        record("waiting \(Int(roll - now)) s for the guide to roll")
        let cell = app.buttons.matching(NSPredicate(format: "label == %@", rememberedLabel)).firstMatch
        let rolled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in Date().timeIntervalSince1970 >= roll }, object: nil)
        _ = XCTWaiter.wait(for: [rolled], timeout: roll - now + 5)
        record("after the roll: focus \(focused()) rememberedStillInGuide=\(cell.exists) heading '\(app.buttons[Self.heading].label)'")
        XCTAssertEqual(focused(), Self.heading, "focus never moves off the heading by itself")
        shot("2-before-down")

        press(.down, "Down after the programme ended and the guide rolled")
        XCTAssertTrue(inGuide(), "Down from the heading entered the guide: \(focused())")
        shot("3-after-down")
    }

    private enum Press { case up, down, select, menu }

    private func press(_ press: Press, _ note: String) {
        let before = focused()
        switch press {
        case .up: XCUIRemote.shared.press(.up)
        case .down: XCUIRemote.shared.press(.down)
        case .select: XCUIRemote.shared.press(.select)
        case .menu: XCUIRemote.shared.press(.menu)
        }
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.focused() != before }, object: nil)
        _ = XCTWaiter.wait(for: [moved], timeout: 3)
        record("\(note): \(before) -> \(focused())")
    }

    private func inGuide() -> Bool {
        let id = focused()
        return id.hasPrefix("live-tv-programme-") || id.hasPrefix("live-tv-channel-")
    }

    private func focused() -> String {
        let button = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return button.exists ? button.identifier : ""
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func record(_ line: String) {
        print("REAL_DATA_HEADING_DOWN \(Date()) \(line)")
        trace.append(line)
    }
}

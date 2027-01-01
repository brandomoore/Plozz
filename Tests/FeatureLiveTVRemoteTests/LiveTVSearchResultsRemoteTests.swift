import XCTest

/// Search results on the real Live TV screen, opened as a Siri request or `plozz://livetv/search` link opens them: Down
/// from the keyboard enters the results and each further Down moves to the next result, in order, without jumping back or
/// leaving them, on every tab, including while the catalogue changes underneath (`-PlozzLiveTVCatalogChurn`: the channel
/// scan, guide refreshes and programme boundaries do this on a real lineup).
final class LiveTVSearchResultsRemoteTests: XCTestCase {
    private static let churn = "-PlozzLiveTVCatalogChurn"

    /// The default answer is the guide of the channels airing a programme the search names: here every channel whose
    /// programmes are named "Row 2…" (Row 2, Row 20–24), each cell marked, and no other channel.
    @MainActor
    func testTheSearchGuideListsTheChannelsAiringAMatch() {
        let (path, app) = walkGuide(search: "Row 2", arguments: [])
        XCTAssertEqual(Set(path.map(\.row)), Self.rowTwoChannels, "\(path)")
        XCTAssertTrue(path.allSatisfy { $0.value.contains("Matches your search") }, "\(path)")
        let summary = app.staticTexts["live-tv-search-guide-summary"]
        XCTAssertTrue(summary.label.hasPrefix("6 channels air"), summary.label)
        XCTAssertTrue(summary.label.contains("Row 2"), summary.label)
    }

    /// A time in the words ("… now") is the guide's window; the words before it are what it searches for.
    @MainActor
    func testTheSearchGuideReadsTheTimeFromTheWords() {
        let (path, app) = walkGuide(search: "show channels playing Row 2 now", arguments: [])
        XCTAssertEqual(Set(path.map(\.row)), Self.rowTwoChannels, "\(path)")
        let window = app.segmentedControls["live-tv-search-window"]
        XCTAssertTrue(window.buttons["Now"].isSelected, app.debugDescription)
        XCTAssertTrue(app.staticTexts["live-tv-search-guide-summary"].label.hasSuffix("now"),
                      app.staticTexts["live-tv-search-guide-summary"].label)
    }

    /// Words naming only programmes ("Update"), no channel: the guide still lists the channels airing them, rather than
    /// saying no channel matches.
    @MainActor
    func testTheSearchGuideListsChannelsWhoseNamesDoNotMatch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--live-root-fixture", "--live-root-heading-nav", "--live-root-early-end", "--live-root-search=Update"
        ]
        app.launch()
        addTeardownBlock { app.terminate() }
        let summary = app.staticTexts["live-tv-search-guide-summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 20), app.debugDescription)
        let found = NSPredicate(format: "label BEGINSWITH '24 channels'")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: found, object: summary)], timeout: 20),
                       .completed, summary.label)
        let cell = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'live-tv-programme-'")).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["No matching channels"].exists, app.debugDescription)
    }

    @MainActor
    func testDownWalksTheSearchGuideWhileTheCatalogueChanges() {
        let (path, _) = walkGuide(search: "Row 2", arguments: [Self.churn])
        XCTAssertEqual(Set(path.map(\.row)), Self.rowTwoChannels, "\(path)")
    }

    @MainActor
    func testDownWalksTheAllResultsInOrder() {
        let path = walk(tab: "All", arguments: [], presses: 17, resultPrefix: "live-tv-search-").map(\.identifier)
        assertAllSections(path)
    }

    @MainActor
    func testDownWalksTheAllResultsInOrderWhileTheCatalogueChanges() {
        let path = walk(tab: "All", arguments: [Self.churn], presses: 17, resultPrefix: "live-tv-search-").map(\.identifier)
        assertAllSections(path)
    }

    @MainActor
    func testDownWalksTheProgramResultsWhileTheCatalogueChanges() {
        let path = walk(tab: "Programs", arguments: [Self.churn], presses: 12, resultPrefix: "live-tv-search-").map(\.identifier)
        XCTAssertTrue(path.prefix(6).allSatisfy { $0.hasPrefix("live-tv-search-on-now-") }, "\(path)")
        XCTAssertTrue(path.dropFirst(6).allSatisfy { $0.hasPrefix("live-tv-search-program-") }, "\(path)")
    }

    /// Channels is the guide of matching channels; focus moves to the next row's programme (or channel) each time.
    @MainActor
    func testDownWalksTheChannelGuideWhileTheCatalogueChanges() {
        let path = walk(tab: "Channels", arguments: [Self.churn], presses: 5, resultPrefix: "live-tv-")
        XCTAssertEqual(path.map(\.row), ["Row 2", "Row 20", "Row 21", "Row 22", "Row 23", "Row 24"], "\(path)")
    }

    // MARK: -

    private static let rowTwoChannels: Set<String> = ["Row 2", "Row 20", "Row 21", "Row 22", "Row 23", "Row 24"]

    /// Walks the guide tab's six rows, then presses Down once more: the last row stays focused (no other channel is listed).
    @MainActor
    private func walkGuide(search: String, arguments: [String]) -> ([Focus], XCUIApplication) {
        let app = XCUIApplication()
        let path = walk(tab: "Guide", arguments: arguments, presses: 5, resultPrefix: "live-tv-programme-",
                        search: search, app: app)
        XCUIRemote.shared.press(.down)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(currentFocus(in: app), path.last, "Down past the last airing channel. Path: \(path)")
        return (path, app)
    }

    private func assertAllSections(_ path: [String]) {
        // Channels (6), then On now (6), then later programmes.
        XCTAssertEqual(path.prefix(6).map(Self.section), Array(repeating: 0, count: 6), "\(path)")
        XCTAssertEqual(path.dropFirst(6).prefix(6).map(Self.section), Array(repeating: 1, count: 6), "\(path)")
        XCTAssertTrue(path.dropFirst(12).allSatisfy { Self.section($0) == 2 }, "\(path)")
    }

    private static func section(_ identifier: String) -> Int {
        if identifier.hasPrefix("live-tv-search-channel-") { return 0 }
        if identifier.hasPrefix("live-tv-search-on-now-") { return 1 }
        return 2
    }

    /// Opens a search for "Row 2" on `tab`, enters the results with Down and presses Down `presses` more times. Returns the
    /// focused result after each step; fails if focus leaves the results, returns to one it visited or moves up a section.
    struct Focus: Equatable, CustomStringConvertible {
        let identifier: String
        let label: String
        /// Not compared: a cell's times and marks describe it, they do not identify it.
        var value = ""

        static func == (lhs: Focus, rhs: Focus) -> Bool { lhs.identifier == rhs.identifier && lhs.label == rhs.label }
        /// "Row 20" from "Row 20" or "Row 20 row-20@1796952600".
        var row: String { label.split(separator: " ").prefix(2).joined(separator: " ") }
        var description: String { "\(identifier) (\(label))" }
    }

    @MainActor
    private func walk(
        tab: String, arguments: [String], presses: Int, resultPrefix: String,
        search: String = "Row 2", app: XCUIApplication = XCUIApplication()
    ) -> [Focus] {
        continueAfterFailure = false
        app.launchArguments = ["--live-root-fixture", "--live-root-heading-nav", "--live-root-search=\(search)"] + arguments
        app.launch()
        addTeardownBlock { app.terminate() }

        let scope = app.segmentedControls["live-tv-search-scope"]
        XCTAssertTrue(scope.waitForExistence(timeout: 20), app.debugDescription)

        // Down from the keyboard reaches the tab picker on the guide (the default); Right moves along it, choosing as it goes.
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(waitFor(scope.buttons["Guide"], focused: true), app.debugDescription)
        for _ in 0..<(["Guide", "All", "Channels", "Programs"].firstIndex(of: tab) ?? 0) {
            XCUIRemote.shared.press(.right)
        }
        XCTAssertTrue(waitFor(scope.buttons[tab], focused: true), app.debugDescription)
        if tab == "All" {
            let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'live-tv-search-channel-'")).firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 20), app.debugDescription)
        }
        if tab == "Guide" {
            // The guide's time picker sits between the tabs and the rows.
            let summary = app.staticTexts["live-tv-search-guide-summary"]
            XCTAssertTrue(summary.waitForExistence(timeout: 20), app.debugDescription)
            let found = NSPredicate(format: "label BEGINSWITH '6 channels'")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: found, object: summary)], timeout: 20),
                           .completed, summary.label)
            XCUIRemote.shared.press(.down)
            let window = app.segmentedControls["live-tv-search-window"]
            let onPicker = NSPredicate(format: "hasFocus == true")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: onPicker, object: window.buttons.matching(onPicker).firstMatch)], timeout: 5),
                .completed, app.debugDescription)
        }
        // Let the tab's results draw, then let the catalogue change under them before entering.
        Thread.sleep(forTimeInterval: 2.5)

        var path: [Focus] = []
        for press in 0...presses {
            XCUIRemote.shared.press(.down)
            let focused = settledFocus(in: app, prefix: resultPrefix, after: path.last)
            XCTAssertNotNil(focused, "Down \(press + 1): focus left the results. Path: \(path). \(app.debugDescription)")
            guard let focused else { return path }
            XCTAssertFalse(path.contains(focused), "Down \(press + 1): focus jumped back to \(focused). Path: \(path)")
            if let last = path.last, resultPrefix == "live-tv-search-" {
                XCTAssertGreaterThanOrEqual(Self.section(focused.identifier), Self.section(last.identifier),
                                            "Down \(press + 1): focus jumped up a section. Path: \(path + [focused])")
            }
            path.append(focused)
        }
        // Each focused result stays focused while the catalogue keeps changing.
        if let last = path.last {
            Thread.sleep(forTimeInterval: 2.5)
            XCTAssertEqual(currentFocus(in: app), last, "Focus moved by itself. Path: \(path)")
        }
        return path
    }

    @MainActor
    private func waitFor(_ element: XCUIElement, focused: Bool) -> Bool {
        let predicate = NSPredicate(format: "hasFocus == %@", NSNumber(value: focused))
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 5) == .completed
    }

    @MainActor
    private func currentFocus(in app: XCUIApplication) -> Focus? {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return focused.exists
            ? Focus(identifier: focused.identifier, label: focused.label, value: (focused.value as? String) ?? "") : nil
    }

    /// The identifier of the focused result once focus has settled on one other than `previous`; nil if it never does.
    @MainActor
    private func settledFocus(in app: XCUIApplication, prefix: String, after previous: Focus?) -> Focus? {
        let deadline = Date().addingTimeInterval(4)
        repeat {
            if let focus = currentFocus(in: app), focus.identifier.hasPrefix(prefix),
               !["live-tv-search-scope", "live-tv-search-field", "live-tv-search-window"].contains(focus.identifier),
               focus != previous {
                Thread.sleep(forTimeInterval: 0.4)
                if currentFocus(in: app) == focus { return focus }
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        return nil
    }
}

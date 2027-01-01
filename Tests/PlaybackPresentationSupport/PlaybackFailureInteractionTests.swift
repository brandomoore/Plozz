import XCTest

@MainActor
final class PlaybackFailureInteractionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        #if os(tvOS)
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        #else
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        #endif
    }

    override func tearDown() {
        if let testRun, testRun.failureCount > 0 {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.lifetime = .keepAlways
            add(tree)
            capture("failure")
        }
        app.terminate()
        app = nil
        super.tearDown()
    }

    func testDetailsAreOptionalAndReturnToRetryAndBack() {
        launch(["--failure-light"])
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'http_status'")).firstMatch.exists)
        capture("summary")
        activate(app.buttons["playback-failure-details"])
        assertDetails("The server reported that the playback stream is no longer available.")
        let report = app.descendants(matching: .any).matching(identifier: "playback-diagnostic-report").firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 5), app.debugDescription)
        // tvOS splits the report into focusable blocks so the remote can scroll it: read them all.
        let text = reportText()
        XCTAssertTrue(text.contains("http_status=410"), text)
        XCTAssertTrue(text.contains("engine_failure=sourceRefused"))
        XCTAssertFalse(text.contains("expired"))
        capture("details")
        #if os(tvOS)
        XCUIRemote.shared.press(.menu)
        #else
        activate(app.buttons["playback-diagnostics-close"])
        #endif
        XCTAssertTrue(app.buttons["playback-failure-details"].waitForExistence(timeout: 5))
        activate(app.buttons["playback-failure-retry"])
        XCTAssertTrue(app.staticTexts["Retried"].waitForExistence(timeout: 5))
        activate(app.buttons["player-failed-back"])
        XCTAssertTrue(app.staticTexts["failure-fixture-closed"].waitForExistence(timeout: 5))
    }

    #if os(tvOS)
    /// Phase H: the report was one focus target taller than the screen, so the remote could not scroll it. It is now blocks of lines:
    /// Down walks every block to the last, and the last one is on screen.
    func testDetailsReportScrollsWithTheRemoteBlockByBlock() {
        launch(["--failure-light"])
        activate(app.buttons["playback-failure-details"])
        let first = app.descendants(matching: .any).matching(identifier: "playback-diagnostic-report").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5), app.debugDescription)
        let blocks = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'playback-diagnostic-report'"))
        XCTAssertGreaterThan(blocks.count, 1, "the report is more than one block: \(reportText())")
        var visited: [String] = []
        for _ in 0..<(blocks.count + 3) {
            let focused = app.descendants(matching: .any).matching(
                NSPredicate(format: "hasFocus == true AND identifier BEGINSWITH 'playback-diagnostic-report'")).firstMatch
            if focused.exists, visited.last != focused.identifier { visited.append(focused.identifier) }
            XCUIRemote.shared.press(.down)
            Thread.sleep(forTimeInterval: 0.6)
        }
        XCTAssertGreaterThan(visited.count, 1, "Down moved focus through the report's blocks: \(visited)")
        let last = blocks.element(boundBy: blocks.count - 1)
        XCTAssertTrue(last.hasFocus || visited.contains(last.identifier), "the last block was reached: \(visited)")
        XCTAssertLessThanOrEqual(last.frame.maxY, app.frame.maxY + 1, "the last block is scrolled into view")
        capture("details-scrolled")
    }
    #endif

    func testLongCopyKeepsOnlyDetailsRetryAndBack() {
        launch(["--failure-long", "--failure-reduced"])
        let message = app.staticTexts["playback-failure-message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(message.frame.maxX, app.frame.maxX)
        XCTAssertGreaterThanOrEqual(message.frame.minX, app.frame.minX)
        XCTAssertEqual(app.buttons.count, 3, app.debugDescription)
        XCTAssertFalse(app.buttons["Playback options"].exists)
        XCTAssertFalse(app.buttons["player-failed-streaming-quality"].exists)
        capture("long-summary")
        activate(app.buttons["playback-failure-retry"])
        XCTAssertTrue(app.staticTexts["Retried"].waitForExistence(timeout: 5))
        activate(app.buttons["player-failed-back"])
        XCTAssertTrue(app.staticTexts["failure-fixture-closed"].waitForExistence(timeout: 5))
    }

    func testDiagnosticsExpandWithoutSendingAndRetryClosesDetails() {
        launch([])
        activate(app.buttons["playback-failure-details"])
        let disclosure = app.buttons["diagnostics-disclosure"]
        let message = app.descendants(matching: .any)["diagnostics-message"].firstMatch
        XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
        XCTAssertFalse(message.exists)
        capture("collapsed")
        activate(disclosure)
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["diagnostics-submit"].isEnabled)
        capture("expanded")
        activate(app.buttons["content-failure-retry"])
        XCTAssertTrue(app.staticTexts["Retried"].waitForExistence(timeout: 5))
        XCTAssertFalse(disclosure.exists)
    }

    func testLiveFailureUsesTheSameDetailsAndNativeActions() {
        launch(["--failure-live", "--failure-reduced"])
        capture("live")
        activate(app.buttons["playback-failure-details"])
        assertDetails("The player did not present channel video before the startup time limit.")
        let report = app.descendants(matching: .any).matching(identifier: "playback-diagnostic-report").firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        XCTAssertTrue(reportText().contains("failure=startupTimedOut"))
        capture("live-details")
    }

    private func assertDetails(_ expected: String) {
        let message = app.staticTexts["diagnostic-error-message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(message.label, expected)
        XCTAssertFalse(message.label.contains("format=plozz-"))
        #if os(iOS)
        XCTAssertTrue(app.buttons["Share details"].exists)
        #else
        XCTAssertFalse(app.buttons["Share details"].exists)
        #endif
    }

    #if os(iOS)
    func testLargeTextAndRightToLeftLayoutCanScrollToDetailsAndBack() {
        launch(["--failure-long", "--failure-large", "--failure-rtl"])
        capture("accessibility-rtl-top")
        activate(app.buttons["playback-failure-details"])
        XCTAssertTrue(app.staticTexts["diagnostic-error-message"].waitForExistence(timeout: 5))
        activate(app.buttons["playback-diagnostics-close"])
        activate(app.buttons["player-failed-back"])
        XCTAssertTrue(app.staticTexts["failure-fixture-closed"].waitForExistence(timeout: 5))
    }

    func testLandscapeActionsRemainReachable() {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        launch(["--failure-long"])
        XCUIDevice.shared.orientation = .landscapeLeft
        let landscape = NSPredicate { [self] _, _ in
            MainActor.assumeIsolated {
                let frame = app.windows.firstMatch.frame
                return frame.width > frame.height
            }
        }
        XCTAssertEqual(XCTWaiter.wait(for: [
            XCTNSPredicateExpectation(predicate: landscape, object: nil)
        ], timeout: 10), .completed, app.debugDescription)
        let message = app.staticTexts["playback-failure-message"]
        XCTAssertGreaterThanOrEqual(message.frame.minX, app.windows.firstMatch.frame.minX)
        XCTAssertLessThanOrEqual(message.frame.maxX, app.windows.firstMatch.frame.maxX)
        activate(app.buttons["playback-failure-retry"])
        XCTAssertTrue(app.staticTexts["Retried"].waitForExistence(timeout: 5))
        capture("landscape")
        activate(app.buttons["player-failed-back"])
        XCTAssertTrue(app.staticTexts["failure-fixture-closed"].waitForExistence(timeout: 5))
    }
    #endif

    private func launch(_ arguments: [String]) {
        app.launchArguments = ["--playback-failure-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + arguments
        app.launch()
        XCTAssertTrue(app.buttons["playback-failure-details"].waitForExistence(timeout: 10), app.debugDescription)
    }

    private func activate(_ target: XCUIElement) {
        XCTAssertTrue(target.waitForExistence(timeout: 5), app.debugDescription)
        #if os(tvOS)
        for _ in 0..<12 {
            if hasFocus(target) { break }
            let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            let dx = target.frame.midX - focused.frame.midX
            let dy = target.frame.midY - focused.frame.midY
            XCUIRemote.shared.press(abs(dy) > abs(dx) ? (dy > 0 ? .down : .up) : (dx > 0 ? .right : .left))
        }
        XCTAssertTrue(hasFocus(target), app.debugDescription)
        XCUIRemote.shared.press(.select)
        #else
        for _ in 0..<8 {
            if target.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(target.isHittable, app.debugDescription)
        target.tap()
        #endif
    }

    #if os(tvOS)
    private func hasFocus(_ target: XCUIElement) -> Bool {
        target.hasFocus || target.descendants(matching: .any)
            .matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists
    }
    #endif

    /// Every report block's text (iOS and the Mac have one; tvOS has several).
    private func reportText() -> String {
        let blocks = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'playback-diagnostic-report'"))
        return (0..<blocks.count).map { blocks.element(boundBy: $0).label }.joined(separator: "\n")
    }

    private func capture(_ name: String) {
        #if os(iOS)
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        #else
        let image = XCTAttachment(screenshot: app.screenshot())
        #endif
        image.name = "playback-failure-\(name)"
        image.lifetime = .keepAlways
        add(image)
    }
}

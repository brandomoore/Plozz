import XCTest

@MainActor
final class PlayerInfoRevealRemoteTests: XCTestCase {
    func testDownFromCreditsOpensInfoWithoutSkipping() throws {
        try exerciseSkipDismissal(kind: "credits", label: "Skip Credits", end: 420)
    }

    func testDownFromIntroOpensInfoAndCancelsDelayedSkip() throws {
        try exerciseSkipDismissal(kind: "intro", label: "Skip Intro", end: 65, delayed: true)
    }

    func testCreditsReachedWithHiddenTransportFocusSkip() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--player-presentation-back-fixture", "--player-marker=credits", "--player-marker-lead=15"]
        app.launch()
        defer { app.terminate() }
        expect(app, "player-back-phase", "ready")
        expect(app, "player-back-surface-focus", "true")
        expect(app, "player-back-controls", "false")
        let skip = app.buttons["Skip Credits"]
        XCTAssertTrue(skip.waitForExistence(timeout: 30), app.debugDescription)
        let landed = NSPredicate { [unowned self] _, _ in self.nativeFocusIsOn(skip, in: app) }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: landed, object: nil)], timeout: 3)
        capture(app, name: "credits-hidden-transport")
        XCTAssertEqual(result, .completed,
                       "focus=\(app.staticTexts["player-marker-focus"].label) skip=\(skip.frame)")
    }

    func testRightArrowSeekRevealsHiddenTransport() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--player-presentation-back-fixture"]
        app.launch()
        defer { app.terminate() }
        expect(app, "player-back-phase", "ready")
        expect(app, "player-back-surface-focus", "true")
        expect(app, "player-back-controls", "false")
        XCUIRemote.shared.press(.right)
        capture(app, name: "right-arrow-seek")
        expect(app, "player-back-controls", "true")
    }

    func testRightArrowWithControlsOffShowsSideBadgeOnly() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--player-presentation-back-fixture", "--hide-controls-on-skip"]
        app.launch()
        defer { app.terminate() }
        expect(app, "player-back-phase", "ready")
        expect(app, "player-back-surface-focus", "true")
        expect(app, "player-back-controls", "false")
        XCUIRemote.shared.press(.right)
        XCUIRemote.shared.press(.right)
        // Quick repeats add up; the transport never appears.
        expect(app, "player-skip-badge", "forward:20")
        XCTAssertEqual(app.staticTexts["player-back-controls"].label, "false")
        capture(app, name: "right-arrow-side-badge")
        let badge = app.descendants(matching: .any)["player-skip-side-badge"]
        let gone = NSPredicate { _, _ in !badge.exists }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: nil)], timeout: 3), .completed)
        expect(app, "player-back-controls", "false")
    }

    /// The native focus item is the Skip button itself, not a full-screen host that merely contains it.
    private func nativeFocusIsOn(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists else { return false }
        if element.hasFocus { return true }
        let rect = NSCoder.cgRect(for: app.staticTexts["player-marker-focus"].label)
        let target = element.frame
        guard !rect.isEmpty, rect.width <= target.width * 1.5, rect.height <= target.height * 1.5 else { return false }
        return target.insetBy(dx: -24, dy: -24).contains(CGPoint(x: rect.midX, y: rect.midY))
    }

    private func exerciseSkipDismissal(kind: String, label: String, end: Int, delayed: Bool = false) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--player-presentation-back-fixture", "--player-marker=\(kind)"]
        if delayed { app.launchArguments.append("--delayed-skip") }
        app.launch()
        defer { app.terminate() }
        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            if element.hasFocus { return true }
            // SwiftUI can expose the accessible button separately from its virtual UIKit focus item.
            let rect = NSCoder.cgRect(for: app.staticTexts["player-marker-focus"].label)
            return !rect.isEmpty && element.frame.contains(CGPoint(x: rect.midX, y: rect.midY))
        }
        let skip = app.buttons[label]
        XCTAssertTrue(skip.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(focused(skip), app.debugDescription)
        let playhead = app.staticTexts["player-marker-playhead"]
        let deadline = delayed ? try XCTUnwrap(Int(app.staticTexts["player-marker-deadline"].label)) : 0
        XCUIRemote.shared.press(.down)
        let info = app.buttons["player-tab-info"]
        let entered = NSPredicate { _, _ in focused(info) && !skip.exists }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: entered, object: nil)],
                                      timeout: 5), .completed, app.debugDescription)
        XCUIRemote.shared.press(.right)
        let reachedCast = NSPredicate { _, _ in focused(app.buttons["player-tab-cast"]) }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: reachedCast, object: nil)],
                                      timeout: 5), .completed, app.debugDescription)
        XCUIRemote.shared.press(.menu)
        expect(app, "player-back-surface-focus", "true")
        let before = try XCTUnwrap(Int(playhead.label))
        let advancing = NSPredicate { _, _ in
            guard let now = Int(playhead.label) else { return false }
            return now > max(before, deadline) && now < end && !skip.exists
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: advancing, object: nil)],
                                      timeout: delayed ? 15 : 5), .completed, app.debugDescription)
    }

    func testFirstDownWarmRepeatsAndReopenKeepFocusAndRestingGeometry() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--player-presentation-back-fixture", "--player-info-reopen"]
        app.launch()
        defer { app.terminate() }
        expect(app, "player-back-phase", "ready")
        expect(app, "player-back-surface-focus", "true")
        expect(app, "player-back-controls", "false")
        capture(app, name: "fresh-hidden")

        var restingInfo: CGRect?
        func assertInfoFocusAndGeometry() {
            let info = app.buttons["Info"]
            expect(app, "player-back-surface-focus", "false")
            XCTAssertTrue(info.isEnabled)
            XCTAssertTrue(info.isHittable)
            if let first = restingInfo {
                XCTAssertEqual(info.frame.minY, first.minY, accuracy: 1)
                XCTAssertEqual(info.frame.height, first.height, accuracy: 1)
            } else {
                restingInfo = info.frame
            }
            XCTAssertGreaterThan(app.buttons["Restart"].frame.minY, info.frame.maxY)
        }
        for name in ["first", "warm-1", "warm-2"] {
            print("PLAYER_INFO_INPUT \(name) down \(Date().timeIntervalSince1970)")
            XCUIRemote.shared.press(.down)
            XCTAssertTrue(app.buttons["Info"].waitForExistence(timeout: 5))
            capture(app, name: name)
            assertInfoFocusAndGeometry()
            XCUIRemote.shared.press(.menu)
            expect(app, "player-back-surface-focus", "true")
            XCUIRemote.shared.press(.menu)
            expect(app, "player-back-controls", "false")
        }
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.buttons["player-info-reopen"].waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.select)
        expect(app, "player-back-make-count", "2")
        expect(app, "player-back-phase", "ready")
        expect(app, "player-back-surface-focus", "true")
        capture(app, name: "reopened-hidden")
        print("PLAYER_INFO_INPUT reopened down \(Date().timeIntervalSince1970)")
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(app.buttons["Info"].waitForExistence(timeout: 5))
        capture(app, name: "reopened")
        assertInfoFocusAndGeometry()
    }

    private func capture(_ app: XCUIApplication, name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "player-info-\(name)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "player-info-\(name)-hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        let info = app.buttons["Info"]
        let restart = app.buttons["Restart"]
        print("PLAYER_INFO_FRAME \(name) info=\(info.exists ? info.frame : .null) restart=\(restart.exists ? restart.frame : .null)")
    }

    private func expect(_ app: XCUIApplication, _ identifier: String, _ value: String) {
        XCTAssertEqual(XCTWaiter.wait(for: [
            XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in
                    let element = app.staticTexts[identifier]
                    return element.exists && element.label == value
                }, object: nil
            )
        ], timeout: 10), .completed, "\(identifier) should become \(value)")
    }
}

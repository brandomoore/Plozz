import XCTest
import notify

@MainActor
final class SetupSummaryRemoteTests: XCTestCase {
    func testLibrarySetupEntersRowsAndRemoteReachesContinue() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--added-profile-setup-fixture", "--connected-setup-libraries"]
        app.launch()
        defer { app.terminate() }
        func row(_ number: Int) -> XCUIElement {
            app.switches["Library \(number)"]
        }
        func assertFocus(_ element: XCUIElement, line: UInt = #line) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                element.exists && self.focused(element)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, app.debugDescription, line: line)
        }
        assertFocus(row(1))
        XCUIRemote.shared.press(.up)
        let back = app.buttons["Back"]
        let close = app.buttons["Close"]
        XCTAssertTrue(focused(back) || focused(close), app.debugDescription)
        XCUIRemote.shared.press(.down)
        assertFocus(row(1))
        let initialValue = row(1).value as? String
        XCUIRemote.shared.press(.select)
        XCTAssertNotEqual(row(1).value as? String, initialValue)
        for number in 2...8 {
            XCUIRemote.shared.press(.down)
            assertFocus(row(number))
        }
        XCUIRemote.shared.press(.down)
        let next = app.buttons["library-selection-continue"]
        assertFocus(next)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Seerr"].waitForExistence(timeout: 5), app.debugDescription)
        XCUIRemote.shared.press(.menu)
        assertFocus(row(1))
        XCTAssertNotEqual(row(1).value as? String, initialValue)
    }

    func testLibraryDiscoveryRespectsFocusDuringSetup() {
        continueAfterFailure = false
        for visitHeader in [false, true] {
            let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            let release = "com.thatcube.Plozz.library-focus.\(UUID().uuidString)"
            app.launchArguments = ["--added-profile-setup-fixture", "--connected-setup-libraries"]
            app.launchEnvironment["PLOZZ_SETUP_LIBRARIES_NOTIFICATION"] = release
            app.launch()
            defer { notify_post(release); app.terminate() }
            let later = app.buttons["library-selection-continue"]
            XCTAssertTrue(later.waitForExistence(timeout: 5))
            XCTAssertEqual(later.label, "Choose later")
            XCTAssertTrue(focused(later), app.debugDescription)
            if visitHeader {
                XCUIRemote.shared.press(.up)
                XCTAssertTrue(focused(app.buttons["Back"]) || focused(app.buttons["Close"]), app.debugDescription)
            }
            XCTAssertEqual(notify_post(release), UInt32(NOTIFY_STATUS_OK))
            let first = app.switches["Library 1"]
            XCTAssertTrue(first.waitForExistence(timeout: 5))
            if visitHeader {
                XCTAssertTrue(focused(app.buttons["Back"]) || focused(app.buttons["Close"]), app.debugDescription)
                XCUIRemote.shared.press(.down)
            }
            XCTAssertTrue(focused(first), app.debugDescription)
        }
    }

    func testMenuRevisitsAddedProfileStepsAndCloseReturnsToPicker() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--added-profile-setup-fixture"]
        app.launch()
        defer { app.terminate() }
        let noPIN = app.buttons["No PIN"]
        let create = app.buttons["Create PIN"]
        let back = app.buttons["Back"]
        let close = app.buttons["Close"]
        XCTAssertTrue(noPIN.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(focused(noPIN) || focused(create), app.debugDescription)
        XCTAssertLessThan(close.frame.maxY, create.frame.minY)
        XCTAssertLessThan(back.frame.maxX, close.frame.minX)
        if focused(noPIN) { XCUIRemote.shared.press(.right) }
        XCTAssertTrue(focused(create), app.debugDescription)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Create a PIN"].waitForExistence(timeout: 5), app.debugDescription)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(noPIN.waitForExistence(timeout: 5), app.debugDescription)
        for title in ["Choose navigation for this profile", "Choose theme for this profile", "Seerr", "Add Source"] {
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 5), "\(title): \(app.debugDescription)")
            let back = app.buttons["Back"]
            XCTAssertFalse(back.exists && focused(back), "\(title): \(app.debugDescription)")
        }
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Close"].exists)
        XCUIRemote.shared.press(.menu)
        let viewer = app.buttons.matching(NSPredicate(format: "label == %@", "Remote viewer")).firstMatch
        let viewerFocused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            viewer.exists && self.focused(viewer)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [viewerFocused], timeout: 5), .completed, app.debugDescription)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["No PIN"].waitForExistence(timeout: 5), "Resume at the unfinished PIN offer.")
        XCUIRemote.shared.press(.up)
        if focused(back) { XCUIRemote.shared.press(.right) }
        XCTAssertTrue(focused(close), app.debugDescription)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(viewer.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testPickerKeepsAllMethodsVisibleAndCancelReachable() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--setup-picker-fixture"]
        app.launch()
        defer { app.terminate() }
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["iPhone or iPad"].isHittable)
        XCTAssertTrue(app.staticTexts["Nearby devices"].isHittable)
        XCTAssertTrue(app.staticTexts["Enter a code"].isHittable)
        for _ in 0..<4 where !focused(cancel) { XCUIRemote.shared.press(.down) }
        XCTAssertTrue(focused(cancel), app.debugDescription)
        capture(app, name: "setup-picker-cancel")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["setup-closed"].waitForExistence(timeout: 5))
    }

    func testRemoteReachesLastServerAndProfileWithoutLosingDone() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--setup-summary-fixture"]
        app.launch()
        defer { app.terminate() }
        let done = app.buttons["sync-setup-continue"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        let footerFrame = done.frame
        XCTAssertTrue(app.frame.contains(footerFrame))
        let viewport = app.scrollViews.firstMatch.frame
        XCTAssertEqual(viewport.minY, app.frame.minY, accuracy: 1, "Scrolling must reach the page's top edge.")
        capture(app, name: "setup-summary-top")
        let lastServer = app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH %@", "Server 24")
        ).firstMatch
        var reachedServer = false
        let lastProfile = app.descendants(matching: .any)["setup-summary-profile-profile-39"].firstMatch
        for step in 0..<40 {
            if !reachedServer && lastServer.exists && viewport.contains(lastServer.frame) && lastServer.isHittable {
                reachedServer = true
            }
            if lastProfile.exists && viewport.contains(lastProfile.frame) && lastProfile.isHittable { break }
            XCUIRemote.shared.press(.down)
            if step == 5 { capture(app, name: "setup-summary-scrolling-to-page-edge") }
        }
        XCTAssertTrue(reachedServer, "Native focus must scroll through every server.")
        XCTAssertTrue(lastProfile.isHittable, "Native focus must reach the final profile row.")
        XCTAssertTrue(viewport.contains(lastProfile.frame), "The final profile must be fully inside the viewport.")
        XCTAssertEqual(done.frame.midY, footerFrame.midY, accuracy: 2)
        capture(app, name: "setup-summary-last-profiles")
        for _ in 0..<8 where !focused(done) { XCUIRemote.shared.press(.down) }
        XCTAssertTrue(focused(done), app.debugDescription)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["setup-closed"].waitForExistence(timeout: 5))
    }

    private func focused(_ element: XCUIElement) -> Bool {
        element.hasFocus || element.descendants(matching: .any)
            .matching(NSPredicate(format: "hasFocus == true")).count > 0
    }

    private func capture(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

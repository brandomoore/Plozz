import XCTest

@MainActor
final class OfflineModeInteractionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
    }

    override func tearDown() async throws {
        app.terminate()
        app = nil
        try await super.tearDown()
    }

    func testPickerMovesEditingAndOfflineModeIntoTheMenu() {
        launch(page: "profiles")
        XCTAssertFalse(app.switches["offline-mode-toggle"].exists)
        app.buttons["profile-picker-options"].tap()
        XCTAssertTrue(app.buttons["profile-picker-edit"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["profile-picker-offline-mode"].exists)
        app.buttons["profile-picker-edit"].tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Add Profile"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["profile-picker-options"].exists)
    }

    func testNoticeDismissalKeepsTheModeEnabled() {
        launch(page: "home")
        let dismiss = app.buttons["offline-status-dismiss"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
        XCTAssertEqual(dismiss.frame.width, 44, accuracy: 0.01)
        XCTAssertEqual(dismiss.frame.height, 44, accuracy: 0.01)
        XCTAssertFalse(app.buttons["home-add-source"].exists)
        dismiss.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.1)).tap()
        XCTAssertFalse(app.buttons["offline-status-dismiss"].exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertTrue(app.staticTexts["No Downloads"].exists)
        XCTAssertFalse(app.buttons["home-add-source"].exists)
    }

    func testModeNoticeRequiresConfirmationToLeaveOfflineBrowsing() {
        launch(page: "home")
        let action = app.buttons["offline-status-action"]
        XCTAssertTrue(action.isHittable)
        XCTAssertGreaterThanOrEqual(action.frame.height, 44)
        action.tap()
        let alert = app.alerts["Turn Off Offline Mode?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(action.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["No Downloads"].exists)
        action.tap()
        alert.buttons["Turn Off"].tap()
        XCTAssertTrue(action.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No Downloads"].waitForNonExistence(timeout: 5))
    }

    func testExpiredSourceOffersSignInOverHomeWithoutReplacingComingSoon() {
        app.launchArguments = ["--offline-review-fixture", "--offline-page=home-sign-in"]
        app.launch()
        let action = app.buttons["home-sign-in-action"]
        let release = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Northern Lights")).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(action.label, "Sign in to Home server again")
        XCTAssertTrue(release.waitForExistence(timeout: 8), app.debugDescription)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Home sign-in notice"
        image.lifetime = .keepAlways
        add(image)
        action.tap()
        XCTAssertTrue(app.textFields["server-sign-in-username"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Home server"].exists)
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), app.debugDescription)
        cancel.tap()
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        app.buttons["home-sign-in-dismiss"].tap()
        XCTAssertTrue(action.waitForNonExistence(timeout: 3))
        XCTAssertTrue(release.isHittable)
    }

    func testPlexRecoveryKeepsTheNamedActionAccessibleAtLargeTextSizes() {
        app.launchArguments = ["--offline-review-fixture", "--offline-page=home-sign-in", "--offline-plex-source", "--offline-large-text"]
        app.launch()
        let action = app.buttons["home-sign-in-action"]
        XCTAssertTrue(action.waitForExistence(timeout: 12))
        XCTAssertEqual(action.label, "Sign in to Home server again")
        XCTAssertTrue(action.isHittable)
        XCTAssertTrue(app.buttons["home-sign-in-dismiss"].isHittable)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Plex Home sign-in notice at large text size"
        image.lifetime = .keepAlways
        add(image)
    }

    private func launch(page: String) {
        app.launchArguments = ["--offline-review-fixture", "--offline-page=\(page)"]
        app.launch()
        XCTAssertTrue(app.buttons["offline-status-dismiss"].waitForExistence(timeout: 10), app.debugDescription)
    }
}

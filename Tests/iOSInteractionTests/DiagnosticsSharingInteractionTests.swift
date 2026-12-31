import XCTest

@MainActor
final class DiagnosticsSharingInteractionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
    }

    override func tearDown() {
        if let testRun, testRun.failureCount > 0 { capture("failure") }
        app.terminate()
        app = nil
        super.tearDown()
    }

    func testEnableSharingRequiresConsentAndNeverSendsAutomatically() {
        launch()
        let enable = app.buttons["diagnostics-enable-sharing"]
        XCTAssertTrue(enable.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(enable.isEnabled)
        XCTAssertTrue(app.staticTexts["Turn on Share Diagnostics to send a report."].exists)
        XCTAssertFalse(app.buttons["diagnostics-submit"].exists)
        capture("sharing-off")
        enable.tap()
        let decline = app.buttons["Don't Share"]
        XCTAssertTrue(decline.waitForExistence(timeout: 5), app.debugDescription)
        decline.tap()
        XCTAssertTrue(enable.waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["diagnostics-sharing-toggle"].value as? String, "0")
        XCTAssertEqual(app.staticTexts["diagnostics-submission-count"].label, "0")

        enable.tap()
        let consent = app.buttons["Share Diagnostics"]
        XCTAssertTrue(consent.waitForExistence(timeout: 5))
        capture("sharing-consent")
        consent.tap()
        let send = app.buttons["diagnostics-submit"]
        XCTAssertTrue(send.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(send.isEnabled, "A required message must still be provided after opting in.")
        XCTAssertEqual(app.switches["diagnostics-sharing-toggle"].value as? String, "1")
        XCTAssertEqual(app.staticTexts["diagnostics-submission-count"].label, "0")
        capture("sharing-on-message-required")

        let message = messageField
        XCTAssertTrue(message.exists, app.debugDescription)
        message.tap()
        message.typeText("Silo search returned no matches")
        XCTAssertTrue(send.isEnabled)
        send.tap()
        XCTAssertEqual(app.staticTexts["diagnostics-submission-count"].label, "1")
        let code = app.staticTexts["diagnostics-reference"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        XCTAssertEqual(code.label.count, 5)
        XCTAssertEqual(send.label, "Sent")
        capture("report-code")
        XCTAssertNotEqual(message.value as? String, "Silo search returned no matches")
        XCTAssertFalse(send.isEnabled)
        let copy = app.buttons["Copy code"]
        XCTAssertEqual(copy.frame.midY, code.frame.midY, accuracy: 1)
        XCTAssertGreaterThanOrEqual(copy.frame.minX, code.frame.maxX)
        XCTAssertLessThanOrEqual(copy.frame.minX - code.frame.maxX, 8)
        copy.tap()
        XCTAssertTrue(app.buttons["Copied"].exists)
        let openedDraft = app.staticTexts["diagnostics-opened-draft"]
        XCTAssertFalse(openedDraft.exists)
        app.descendants(matching: .any)["Create bug report on GitHub"].firstMatch.tap()
        XCTAssertTrue(openedDraft.waitForExistence(timeout: 5))
        let query = URLComponents(string: openedDraft.label)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "report-code" }?.value, code.label)
        XCTAssertNil(query?.first { $0.name == "logs" })
    }

    func testFailedSubmissionKeepsDraftForRetry() {
        launch(arguments: ["--diagnostics-enabled", "--diagnostics-fail"])
        let field = messageField
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Sync stopped")
        let send = app.buttons["diagnostics-submit"]
        send.tap()
        XCTAssertEqual(app.staticTexts["diagnostics-submission-count"].label, "1")
        XCTAssertEqual(field.value as? String, "Sync stopped")
        XCTAssertTrue(send.isEnabled)
    }

    func testPartialHandoffShowsTheReportCodeAndKeepsTheMessageForRetry() {
        launch(arguments: ["--diagnostics-enabled", "--diagnostics-partial"])
        let field = messageField
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Episodes disappeared")
        let send = app.buttons["diagnostics-submit"]
        send.tap()
        XCTAssertTrue(app.staticTexts["diagnostics-reference"].waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Episodes disappeared")
        XCTAssertTrue(send.isEnabled)
    }

    func testCopiedActivityRequiresADescription() {
        launch(arguments: ["--diagnostics-enabled"])
        let field = messageField
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("format=plozz-activity-1 message_text=excluded")
        let send = app.buttons["diagnostics-submit"]
        let hint = app.staticTexts["Add a short description of what happened."]
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        XCTAssertFalse(send.isEnabled)
        field.typeText(" ghost episode")
        XCTAssertTrue(send.isEnabled)
        XCTAssertFalse(hint.exists)
    }

    func testErrorDetailsOfferTheFormWithoutAutomaticallySubmittingOrLosingTheDraft() {
        launch(arguments: ["--diagnostics-error-details"])
        app.buttons["content-failure-details"].tap()
        let field = messageField
        let disclosure = app.buttons["diagnostics-disclosure"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Continue Watching"].exists)
        XCTAssertFalse(field.exists)
        XCTAssertFalse(app.buttons["diagnostics-enable-sharing"].exists)
        disclosure.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'format=plozz-'")).firstMatch.exists)
        XCTAssertFalse(app.buttons["Share details"].exists)
        app.buttons["diagnostics-enable-sharing"].tap()
        app.buttons["Share Diagnostics"].tap()
        let send = app.buttons["diagnostics-submit"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertFalse(send.isEnabled)
        field.tap()
        field.typeText("   ")
        XCTAssertFalse(send.isEnabled)
        field.typeText("The row never loaded")
        XCTAssertTrue(send.isEnabled)
        disclosure.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        disclosure.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue((field.value as? String)?.contains("The row never loaded") == true)
        send.tap()
        XCTAssertTrue(app.staticTexts[
            "Couldn't submit diagnostics. Check that Share Diagnostics is on and try again."
        ].waitForExistence(timeout: 5))
        XCTAssertTrue((field.value as? String)?.contains("The row never loaded") == true)
        XCTAssertTrue(send.isEnabled)
    }

    func testTwoReportsCanBeSubmittedWithoutReopeningDetails() {
        launch(arguments: ["--diagnostics-error-details", "--diagnostics-enabled", "--diagnostics-accept", "--light"])
        app.buttons["content-failure-details"].tap()
        let disclosure = app.buttons["diagnostics-disclosure"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
        XCTAssertFalse(messageField.exists)
        capture("error-summary")
        disclosure.tap()
        let field = messageField
        let send = app.buttons["diagnostics-submit"]
        let confirmation = app.staticTexts["diagnostics-reference"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        assertInfoPlacement(beside: send)
        capture("error-expanded")
        for note in ["Missing episode", "Playback failed again"] {
            XCTAssertTrue(field.isEnabled)
            XCTAssertFalse(send.isEnabled)
            field.tap()
            field.typeText(note)
            XCTAssertFalse(confirmation.exists)
            XCTAssertTrue(send.isEnabled)
            send.tap()
            XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Include this code in your bug report."].exists)
            XCTAssertFalse((field.value as? String)?.contains(note) == true)
            XCTAssertFalse(send.isEnabled)
        }
    }

    func testOnboardingInfoUsesNeutralThemeInk() throws {
        for isLight in [false, true] {
            launch(arguments: ["--diagnostics-onboarding"] + (isLight ? ["--light"] : []))
            let info = app.buttons["About Diagnostic Sharing"]
            XCTAssertTrue(info.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(info.frame.width, info.frame.height, accuracy: 1)
            XCTAssertGreaterThanOrEqual(info.frame.height, 44)
            let repository = app.descendants(matching: .any)["diagnostics-consent-repository"].firstMatch
            XCTAssertTrue(repository.isHittable)
            XCTAssertEqual(repository.frame.height, info.frame.height, accuracy: 1)
            try assertNeutralInk(info)
            capture("onboarding-neutral-\(isLight ? "light" : "dark")")
            tapInfoTargetEdge(info)
            let done = app.buttons["Done"]
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            capture("onboarding-information-neutral-\(isLight ? "light" : "dark")")
            done.tap()
            XCTAssertTrue(info.waitForExistence(timeout: 5))
            app.terminate()
        }
    }

    func testPreviousParticipantSeesChangedPurposeBeforeChoosing() {
        launch(arguments: ["--diagnostics-onboarding", "--diagnostics-changed"])
        XCTAssertTrue(app.staticTexts["Diagnostics have changed"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Sharing is off until you agree to include weekly feature counts."].exists)
        app.buttons["Don't Share"].tap()
        XCTAssertTrue(app.switches["diagnostics-sharing-toggle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["diagnostics-sharing-toggle"].value as? String, "0")
    }

    func testOnboardingKeepsDisclosureInInformationWithoutChoosingConsent() {
        for shares in [false, true] {
            launch(arguments: ["--diagnostics-onboarding"])
            let share = app.buttons["Share Diagnostics"]
            let decline = app.buttons["Don't Share"]
            XCTAssertTrue(share.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(share.isHittable)
            XCTAssertTrue(decline.isHittable)
            let card = app.otherElements["diagnostics-consent-card"]
            XCTAssertTrue(card.exists, app.debugDescription)
            let inner = card.frame.insetBy(dx: 28, dy: 0)
            for button in [share, decline] {
                XCTAssertEqual(button.frame.minX, inner.minX, accuracy: 1)
                XCTAssertEqual(button.frame.maxX, inner.maxX, accuracy: 1)
            }
            XCTAssertLessThan(share.frame.maxY, decline.frame.minY)
            XCTAssertTrue(app.staticTexts["Help improve Plozz?"].exists)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(
                format: "label CONTAINS %@", "Only grouped usage percentages are public."
            )).firstMatch.exists)
            let disclosures = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "through Sentry"))
            XCTAssertEqual(disclosures.count, 0)
            let repository = app.descendants(matching: .any)["diagnostics-consent-repository"].firstMatch
            XCTAssertEqual(repository.label, "GitHub repo")
            let info = app.buttons["About Diagnostic Sharing"]
            XCTAssertTrue(info.isHittable)
            XCTAssertEqual(repository.frame.height, info.frame.height, accuracy: 1)
            XCTAssertEqual(share.frame.height, info.frame.height, accuracy: 1)
            XCTAssertEqual(decline.frame.height, info.frame.height, accuracy: 1)
            capture("onboarding-simple")
            tapInfoTargetEdge(info)
            XCTAssertTrue(app.staticTexts["Automatic Reports"].waitForExistence(timeout: 5))
            XCTAssertEqual(disclosures.count, 2)
            XCTAssertTrue(app.staticTexts[
                "Sharing is optional. Change anytime in Settings > Help & Diagnostics."
            ].exists)
            XCTAssertTrue(app.descendants(matching: .any)["privacy-policy-link"].firstMatch.exists)
            capture("onboarding-information")
            app.buttons["Done"].tap()
            XCTAssertTrue(share.waitForExistence(timeout: 5))
            XCTAssertTrue(decline.exists, "Reading details must not choose consent.")
            (shares ? share : decline).tap()
            let toggle = app.switches["diagnostics-sharing-toggle"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            XCTAssertEqual(toggle.value as? String, shares ? "1" : "0")
            XCTAssertEqual(app.staticTexts["diagnostics-submission-count"].label, "0")
            app.terminate()
        }
    }

    func testUnavailableBuildUsesNativeDisabledControlsAndExplainsWhy() {
        launch(arguments: ["--diagnostics-unavailable"])
        let send = app.buttons["diagnostics-submit"]
        XCTAssertTrue(send.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(send.isEnabled)
        XCTAssertTrue(app.buttons["diagnostics-information-button"].isEnabled)
        XCTAssertFalse(app.switches["diagnostics-sharing-toggle"].isEnabled)
        XCTAssertFalse(app.buttons["diagnostics-enable-sharing"].exists)
        XCTAssertTrue(app.staticTexts["Diagnostic sharing is unavailable in this build."].exists)
        XCTAssertEqual(app.staticTexts["diagnostics-submission-count"].label, "0")
        capture("sharing-unavailable")
    }

    func testMessageSurvivesConsentWithoutSubmission() {
        launch()
        let message = messageField
        XCTAssertTrue(message.waitForExistence(timeout: 10), app.debugDescription)
        message.tap()
        message.typeText("Search returned no matches")
        app.buttons["diagnostics-enable-sharing"].tap()
        let consent = app.buttons["Share Diagnostics"]
        XCTAssertTrue(consent.waitForExistence(timeout: 5))
        consent.tap()
        let send = app.buttons["diagnostics-submit"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertTrue(send.isEnabled)
        XCTAssertEqual(message.value as? String, "Search returned no matches")
        XCTAssertEqual(app.staticTexts["diagnostics-submission-count"].label, "0")
    }

    func testSendingWaitsForAcknowledgmentBeforeShowingSentAndTheCode() throws {
        launch(arguments: ["--diagnostics-sending", "--diagnostics-enabled"])
        let field = messageField
        let send = app.buttons["diagnostics-submit"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Search returned no matches")
        XCTAssertTrue(send.isEnabled)
        capture("ready")
        send.tap()
        let acknowledgment = app.buttons["Acknowledge test report"]
        XCTAssertTrue(acknowledgment.waitForExistence(timeout: 5))
        XCTAssertEqual(send.label, "Sending…")
        XCTAssertFalse(send.isEnabled)
        XCTAssertFalse(app.staticTexts["diagnostics-reference"].exists)
        XCTAssertEqual(field.value as? String, "Search returned no matches")
        capture("sending")
        acknowledgment.tap()
        XCTAssertTrue(app.staticTexts["diagnostics-reference"].waitForExistence(timeout: 5))
        XCTAssertEqual(send.label, "Sent")
        XCTAssertFalse(send.isEnabled)
        XCTAssertEqual(app.staticTexts["diagnostics-submission-count"].label, "1")
        capture("sent")
        let screenshot = app.screenshot()
        let create = app.descendants(matching: .any)["Create bug report on GitHub"].firstMatch
        let standardHeight = try visibleButtonHeight(create, in: screenshot)
        XCTAssertEqual(standardHeight, 48, accuracy: 1)
        for action in [app.buttons["diagnostics-information-button"], app.buttons["Copy code"], send] {
            XCTAssertEqual(try visibleButtonHeight(action, in: screenshot), standardHeight, accuracy: 1, action.label)
        }
    }

    private func assertInfoPlacement(beside action: XCUIElement) {
        let info = app.buttons["diagnostics-information-button"]
        XCTAssertLessThan(action.frame.maxX, info.frame.minX)
        XCTAssertEqual(info.frame.midY, action.frame.midY, accuracy: 1)
        XCTAssertEqual(info.frame.maxX, messageField.frame.maxX, accuracy: 2)
    }

    func testInformationExplainsSharingWithoutEnablingOrSending() {
        launch()
        let info = app.buttons["diagnostics-information-button"]
        XCTAssertTrue(info.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(info.frame.width, 44)
        XCTAssertGreaterThanOrEqual(info.frame.height, 44)
        assertInfoPlacement(beside: app.buttons["diagnostics-enable-sharing"])
        let disclosures = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "through Sentry"))
        XCTAssertEqual(disclosures.count, 0, "Detailed disclosures should not crowd the settings page.")
        capture("sharing-standard-info")
        tapInfoTargetEdge(info)
        XCTAssertTrue(app.staticTexts["Automatic Reports"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Manual Reports"].exists)
        XCTAssertEqual(disclosures.count, 2)
        XCTAssertTrue(app.descendants(matching: .any)["privacy-policy-link"].firstMatch.exists)
        capture("sharing-information")
        app.buttons["Done"].tap()
        XCTAssertTrue(info.waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["diagnostics-sharing-toggle"].value as? String, "0")
        XCTAssertEqual(app.staticTexts["diagnostics-submission-count"].label, "0")
    }

    private func tapInfoTargetEdge(_ info: XCUIElement) {
        info.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: -21))
            .tap()
    }

    private func visibleButtonHeight(_ button: XCUIElement, in screenshot: XCUIScreenshot) throws -> CGFloat {
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let scale = CGFloat(image.width) / app.frame.width
        let frame = button.frame.insetBy(dx: 0, dy: -2)
        let crop = try XCTUnwrap(image.cropping(to: frame.applying(CGAffineTransform(scaleX: scale, y: scale))))
        let (width, height) = (crop.width, crop.height)
        var gray = [UInt8](repeating: 0, count: width * height)
        try gray.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let middle = height / 2
        var tallest = 0
        for x in 0..<width {
            let top = Int(gray[x])
            let bottom = Int(gray[(height - 1) * width + x])
            guard let first = (0..<middle).first(where: { abs(Int(gray[$0 * width + x]) - top) > 8 }),
                  let last = (middle..<height).last(where: { abs(Int(gray[$0 * width + x]) - bottom) > 8 })
            else { continue }
            tallest = max(tallest, last - first + 1)
        }
        XCTAssertGreaterThan(tallest, 0, button.label)
        return CGFloat(tallest) / scale
    }

    private func launch(arguments: [String] = []) {
        app.launchArguments = ["--diagnostics-sharing-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + arguments
        app.launch()
    }

    private var messageField: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "diagnostics-message").firstMatch
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "diagnostics-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

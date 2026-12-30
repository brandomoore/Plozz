import UIKit
import XCTest

@MainActor
final class ProfilePickerInteractionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
    }

    override func tearDown() async throws {
        if app.state == .runningForeground {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.lifetime = .keepAlways
            add(image)
        }
        app.terminate()
        app = nil
        try await super.tearDown()
    }

    func testSelectionCancelAndFreshPresentation() {
        launch()
        XCTAssertFalse(app.staticTexts["Choose a profile to continue."].exists)
        app.buttons["Alex"].tap()
        XCTAssertTrue(app.staticTexts["fixture-profile-result"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["fixture-profile-result"].label, "Alex")
        app.buttons["Open picker"].tap()
        XCTAssertTrue(app.buttons["Sam"].waitForExistence(timeout: 3))
        app.buttons["profile-picker-close"].tap()
        XCTAssertEqual(app.staticTexts["fixture-profile-result"].label, "Cancelled")
    }

    func testEditModeAndLongPressPushOneProfilePage() {
        launch()
        app.buttons["profile-picker-options"].tap()
        app.buttons["profile-picker-edit"].tap()
        XCTAssertFalse(app.buttons["Add Profile"].exists)
        XCTAssertFalse(app.buttons["profile-picker-close"].exists)
        app.buttons["Alex"].tap()
        XCTAssertTrue(app.navigationBars["Alex"].waitForExistence(timeout: 3), app.debugDescription)
        app.navigationBars.buttons["BackButton"].tap()
        XCTAssertTrue(app.buttons["profile-picker-edit"].waitForExistence(timeout: 3))
        app.buttons["profile-picker-edit"].tap()
        XCTAssertTrue(app.buttons["Add Profile"].waitForExistence(timeout: 3))
        app.buttons["Sam"].press(forDuration: 1)
        app.buttons["Edit Profile"].tap()
        XCTAssertTrue(app.navigationBars["Sam"].waitForExistence(timeout: 3))
        app.navigationBars.buttons["BackButton"].tap()
        XCTAssertTrue(app.buttons["Alex"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.navigationBars.buttons["BackButton"].exists)
    }

    func testReselectingCurrentSymbolDismissesBrowseAll() {
        launch()
        app.buttons["profile-picker-options"].tap()
        app.buttons["profile-picker-edit"].tap()
        app.buttons["Alex"].tap()
        app.buttons["profile.appearance"].tap()
        let browse = app.buttons["Browse all symbols"]
        XCTAssertTrue(browse.waitForExistence(timeout: 3))
        browse.tap()
        let sheet = app.navigationBars["Symbols"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 3))
        let current = app.buttons["Person"].firstMatch
        XCTAssertTrue(current.isSelected)
        current.tap()
        XCTAssertTrue(sheet.wait(for: \.exists, toEqual: false, timeout: 3))
        XCTAssertTrue(browse.wait(for: \.isHittable, toEqual: true, timeout: 3))
    }

    func testAdultAndKidsCreationRemainSeparateEntryPoints() {
        for title in ["Add Profile", "Add Kids Profile"] {
            launch()
            app.buttons[title].tap()
            XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 3), app.debugDescription)
            XCTAssertTrue(app.textFields.firstMatch.exists, app.debugDescription)
            app.buttons["Cancel"].tap()
            if app.alerts["Discard changes?"].waitForExistence(timeout: 1) {
                app.alerts.buttons["Discard"].tap()
            }
            XCTAssertTrue(app.staticTexts["fixture-profile-result"].waitForExistence(timeout: 3))
            XCTAssertEqual(app.staticTexts["fixture-profile-result"].label, "Cancelled")
        }
    }

    func testRestrictedLaunchPickerExposesNoManagementOrDismissal() {
        launch(["--restricted-picker", "--launch-picker"])
        XCTAssertFalse(app.buttons["profile-picker-edit"].exists)
        XCTAssertFalse(app.buttons["profile-picker-close"].exists)
        XCTAssertFalse(app.buttons["Add Profile"].exists)
        XCTAssertFalse(app.buttons["Add Kids Profile"].exists)
        app.buttons["Jamie"].tap()
        XCTAssertTrue(app.staticTexts["fixture-profile-result"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["fixture-profile-result"].label, "Jamie")
    }

    func testResumedProfileOpensSelectedSourceWithOneTap() {
        app.launchArguments = ["--profile-selection-fixture", "--root-profile-selection"]
        app.launch()

        let addProfile = app.buttons["Add Profile"]
        XCTAssertTrue(addProfile.waitForExistence(timeout: 10), app.debugDescription)
        addProfile.tap()
        let name = app.textFields["profile-name-input"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Taylor")
        app.buttons["Continue"].tap()

        let jellyfin = app.buttons["add-server-provider-jellyfin"]
        XCTAssertTrue(jellyfin.waitForExistence(timeout: 8), app.debugDescription)
        app.navigationBars.buttons["Back"].tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Taylor")
        name.tap()
        name.typeText(" Smith")
        app.buttons["Continue"].tap()
        XCTAssertTrue(jellyfin.waitForExistence(timeout: 5))
        app.navigationBars.buttons["Close"].tap()
        let profile = app.buttons["Taylor Smith"]
        XCTAssertTrue(profile.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Taylor"].exists)
        profile.tap()
        XCTAssertTrue(jellyfin.wait(for: \.isHittable, toEqual: true, timeout: 8))
        jellyfin.tap()

        let address = app.textFields["add-server-address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Jellyfin"].exists)
        app.navigationBars.buttons["Cancel"].tap()
        let emby = app.buttons["add-server-provider-emby"]
        XCTAssertTrue(emby.wait(for: \.isHittable, toEqual: true, timeout: 5))
        emby.tap()
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Emby"].exists)
    }

    func testRevisitingConnectedProfileKeepsItsSourceAndResumesAtAppearance() throws {
        app.launchArguments = ["--profile-selection-fixture", "--root-profile-selection", "--connected-profile-setup"]
        app.launch()
        let profile = app.buttons["Connected viewer"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        profile.tap()
        let back = app.navigationBars.buttons["Back"]
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
        XCTAssertTrue(app.staticTexts["Family Jellyfin"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.textFields["add-server-address"].exists)
        app.buttons["Continue"].tap()
        let next = app.buttons["Continue"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()
        let skip = app.buttons["Not now"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5), app.debugDescription)
        skip.tap()
        let appearance = app.staticTexts["Theme for this profile"]
        XCTAssertTrue(appearance.waitForExistence(timeout: 5))
        let gradient = app.switches["Gradient Backgrounds"].firstMatch
        XCTAssertEqual(gradient.value as? String, "1")
        gradient.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(gradient.value as? String, "0")
        app.buttons["Black"].tap()
        let black = try appearanceBackground("Black without gradients")
        app.buttons["Dark"].tap()
        let dark = try appearanceBackground("Dark without gradients")
        XCTAssertGreaterThan(dark - black, 10, "Dark and Black must change the page, not just the selected card.")
        gradient.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertGreaterThan(abs(try appearanceBackground("Dark with gradients") - dark), 3)
        back.tap()
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        app.navigationBars.buttons["Close"].tap()
        XCTAssertTrue(profile.wait(for: \.isHittable, toEqual: true, timeout: 5))
        profile.tap()
        XCTAssertTrue(appearance.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["Dark"].isSelected)
        XCTAssertEqual(gradient.value as? String, "1")
    }

    private func appearanceBackground(_ name: String) throws -> Int {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let image = try XCTUnwrap(screenshot.image.cgImage)
        // The side gutter near the heading contains only the live page background.
        let crop = try XCTUnwrap(image.cropping(to: CGRect(
            x: CGFloat(image.width) * 0.02, y: CGFloat(image.height) * 0.2, width: 8, height: 8
        )))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8,
            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel.prefix(3).map(Int.init).reduce(0, +) / 3
    }

    func testPlexPINStaysInsidePickerAndCancelReturnsToProfiles() throws {
        app.launchArguments = ["--profile-selection-fixture"]
        app.launch()
        XCTAssertTrue(app.buttons["Protected"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["Protected"].value as? String, "Profile Lock")
        let pickerTitleHeight = app.staticTexts["Who’s watching?"].frame.height
        let pickerClose = app.buttons["profile-picker-close"].frame
        app.buttons["Protected"].tap()
        XCTAssertTrue(app.staticTexts["Plex PIN"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(
            app.staticTexts["profile-pin-name"].frame.height, pickerTitleHeight, accuracy: 1,
            "The profile name must become the PIN screen's primary heading."
        )
        XCTAssertEqual(app.staticTexts["profile-pin-name"].label, "Protected")
        XCTAssertFalse(app.staticTexts["Server identity"].exists)
        XCTAssertLessThan(app.staticTexts["pin-entry-title"].frame.height, pickerTitleHeight)
        try assertHomeIsCovered()
        let close = app.navigationBars.buttons["profile-pin-close"]
        XCTAssertEqual(close.label, "Close")
        XCTAssertEqual(close.frame.size, pickerClose.size)
        XCTAssertLessThan(close.frame.maxY, app.staticTexts["profile-pin-name"].frame.minY)
        XCTAssertEqual(close.frame.midX, pickerClose.midX, accuracy: 2)
        XCTAssertEqual(close.frame.midY, pickerClose.midY, accuracy: 2)
        XCTAssertFalse(app.buttons["Cancel"].exists)
        app.buttons["1"].tap()
        close.tap()
        XCTAssertTrue(app.buttons["Protected"].waitForExistence(timeout: 5), app.debugDescription)
        try assertHomeIsCovered()
        app.buttons["Protected"].tap()
        XCTAssertTrue(app.buttons["2"].waitForExistence(timeout: 5))
        for digit in ["2", "4", "6", "8"] { app.buttons[digit].tap() }
        let result = app.staticTexts["fixture-selection-result"]
        XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(result.label, "Selected")
    }

    func testImportedViewerFinishesPlexVerificationBeforeLibrariesCanAdvance() {
        app.launchArguments = ["--profile-selection-fixture", "--root-profile-selection", "--imported-plex-setup",
                               "--slow-plex-check", "--unprotected-plex-check"]
        app.launch()
        let viewer = app.buttons["Family"]
        XCTAssertTrue(viewer.wait(for: \.isHittable, toEqual: true, timeout: 10))
        viewer.tap()
        let verifying = app.buttons["profile-picker-cancel-verification"]
        XCTAssertTrue(verifying.wait(for: \.isHittable, toEqual: true, timeout: 4), app.debugDescription)
        XCTAssertFalse(app.buttons["Continue"].isHittable)
        let next = app.buttons["Continue"].firstMatch
        XCTAssertTrue(next.wait(for: \.isHittable, toEqual: true, timeout: 12), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Libraries for Family"].exists)
        XCTAssertFalse(app.buttons["Add Another Plex Account"].exists)
        XCTAssertGreaterThan(next.frame.minY, app.navigationBars.firstMatch.frame.maxY)
        let movies = app.buttons["Movies"].firstMatch
        XCTAssertTrue(movies.wait(for: \.isHittable, toEqual: true, timeout: 6), app.debugDescription)
        let selected = movies.isSelected
        movies.tap()
        XCTAssertEqual(movies.isSelected, !selected)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Imported viewer libraries"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        next.tap()
        XCTAssertTrue(app.buttons["Not now"].wait(for: \.isHittable, toEqual: true, timeout: 6), app.debugDescription)
        app.navigationBars.buttons["Back"].tap()
        XCTAssertTrue(movies.waitForExistence(timeout: 5))
        XCTAssertEqual(movies.isSelected, !selected)
        app.navigationBars.buttons["Close"].tap()
        XCTAssertTrue(viewer.wait(for: \.isHittable, toEqual: true, timeout: 6))
    }

    func testProtectedImportedViewerCannotEnterLibrariesUntilPlexAcceptsPIN() {
        app.launchArguments = ["--profile-selection-fixture", "--root-profile-selection", "--imported-plex-setup"]
        app.launch()
        let viewer = app.buttons["Protected"]
        XCTAssertTrue(viewer.waitForExistence(timeout: 10))
        viewer.tap()
        XCTAssertTrue(app.staticTexts["Plex PIN"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.navigationBars["Libraries for Protected"].exists)
        enterPIN(["2", "4", "6", "8"])
        XCTAssertTrue(app.navigationBars["Libraries for Protected"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["Continue"].isHittable)
    }

    func testDirectSettingsSwitchHandsOffFromPlexPINToInteractiveLibraries() {
        app.launchArguments = ["--profile-selection-fixture", "--root-profile-selection", "--imported-plex-setup"]
        app.launch()
        let alex = app.buttons["Alex"]
        XCTAssertTrue(alex.waitForExistence(timeout: 10))
        alex.tap()
        // The outgoing viewer has no Plex Home mapping. Decline its watchlist
        // before opening Settings; the target viewer still needs fresh PIN proof.
        let decline = app.buttons["Don't use this server's watchlist"]
        XCTAssertTrue(decline.wait(for: \.isHittable, toEqual: true, timeout: 12))
        decline.tap()
        let settings = app.buttons["Settings for Alex"].firstMatch
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 12), app.debugDescription)
        let opensHomeMenu = settings.identifier == "home-profile-menu"
        settings.tap()
        if opensHomeMenu {
            let wholeApp = app.buttons["home-profile-settings"]
            XCTAssertTrue(wholeApp.waitForExistence(timeout: 5))
            wholeApp.tap()
        }
        let settingsMenu = app.scrollViews.containing(.staticText, identifier: "settings-expanded-title").firstMatch
        let profiles = settingsMenu.buttons["Profiles"].firstMatch
        for _ in 0..<6 {
            if profiles.isHittable, profiles.frame.midY < app.frame.maxY - 110 { break }
            settingsMenu.swipeUp()
        }
        XCTAssertTrue(profiles.isHittable, app.debugDescription)
        profiles.tap()
        app.buttons["Protected"].tap()
        XCTAssertTrue(app.staticTexts["Enter your Plex PIN"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.navigationBars["Libraries for Protected"].exists)
        enterPIN(["2", "4", "6", "8"])
        XCTAssertTrue(app.navigationBars["Libraries for Protected"].waitForExistence(timeout: 8), app.debugDescription)
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.buttons["Not now"].wait(for: \.isHittable, toEqual: true, timeout: 6))
    }

    func testProfilePINFlowsDirectlyIntoPlexPINBeforeCompletion() throws {
        app.launchArguments = ["--profile-selection-fixture", "--two-pins"]
        app.launch()
        XCTAssertTrue(app.buttons["Protected"].waitForExistence(timeout: 10))
        app.buttons["Protected"].tap()
        XCTAssertTrue(app.buttons["1"].waitForExistence(timeout: 5))
        try assertHomeIsCovered()
        for digit in ["1", "2", "3", "4"] { app.buttons[digit].tap() }
        XCTAssertTrue(app.staticTexts["Plex PIN"].waitForExistence(timeout: 5), app.debugDescription)
        try assertHomeIsCovered()
        for digit in ["2", "4", "6", "8"] { app.buttons[digit].tap() }
        let result = app.staticTexts["fixture-selection-result"]
        XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(result.label, "Selected")

        app.buttons["Open picker"].tap()
        let current = app.buttons["Protected"]
        XCTAssertTrue(current.wait(for: \.isHittable, toEqual: true, timeout: 5))
        current.tap()
        XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 5),
                      "Reselecting the unlocked profile should close the picker without either PIN.")
    }

    func testDisabledPlexSourceDoesNotAdvertiseOrAskForPIN() {
        app.launchArguments = ["--profile-selection-fixture", "--disabled-plex-source"]
        app.launch()
        let profile = app.buttons["Protected"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        XCTAssertEqual(profile.value as? String ?? "", "")
        profile.tap()
        let result = app.staticTexts["fixture-selection-result"]
        XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(result.label, "Selected")
        XCTAssertFalse(app.buttons["1"].exists)
        XCTAssertFalse(app.staticTexts["Plex PIN"].exists)
    }

    func testDisabledPlexSourceStillAdvertisesAndRequiresMatchingLocalPIN() {
        app.launchArguments = ["--profile-selection-fixture", "--disabled-plex-source", "--matched-plex-pin"]
        app.launch()
        let profile = app.buttons["Protected"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        XCTAssertEqual(profile.value as? String, "Profile Lock")
        profile.tap()
        enterPIN(["2", "4", "6", "8"])
        XCTAssertTrue(app.staticTexts["fixture-selection-result"].wait(
            for: \.isHittable, toEqual: true, timeout: 5
        ))
        XCTAssertFalse(app.staticTexts["Plex PIN"].exists)
    }

    func testLocalToPlexAndBackRequiresTheLocalPINAgain() throws {
        app.launchArguments = ["--profile-selection-fixture", "--local-profile"]
        app.launch()
        XCTAssertTrue(app.buttons["Local"].waitForExistence(timeout: 10))
        app.buttons["Local"].tap()
        enterPIN(["1", "3", "5", "7"])
        let result = app.staticTexts["fixture-selection-result"]
        XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.buttons["Open picker"].tap()
        XCTAssertTrue(app.buttons["Protected"].waitForExistence(timeout: 5))
        app.buttons["Protected"].tap()
        enterPIN(["2", "4", "6", "8"])
        XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.buttons["Open picker"].tap()
        XCTAssertTrue(app.buttons["Local"].waitForExistence(timeout: 5))
        app.buttons["Local"].tap()
        XCTAssertTrue(app.buttons["1"].waitForExistence(timeout: 5), app.debugDescription)
        try assertHomeIsCovered()
        enterPIN(["1", "3", "5", "7"])
        XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    func testMatchingPINCompletesWithoutAnEmptyOrSecondPINPage() {
        app.launchArguments = [
            "--profile-selection-fixture", "--matched-plex-pin", "--slow-plex-authentication"
        ]
        app.launch()
        XCTAssertTrue(app.buttons["Protected"].waitForExistence(timeout: 10))
        app.buttons["Protected"].tap()
        enterPIN(["2", "4", "6", "8"])
        XCTAssertTrue(app.staticTexts["Enter your PIN"].exists, app.debugDescription)
        XCTAssertTrue(app.buttons["1"].exists, "Keep the entered PIN surface while authentication finishes.")
        XCTAssertFalse(app.staticTexts["Plex PIN"].exists)
        XCTAssertTrue(app.staticTexts["fixture-selection-result"].wait(
            for: \.isHittable, toEqual: true, timeout: 6
        ))
    }

    func testAcceptedPlexPINStaysInPlaceUntilHomeIsRevealed() throws {
        let standard = try measurePINHandoff(textSize: "UICTContentSizeCategoryL")
        app.terminate()
        let larger = try measurePINHandoff(textSize: "UICTContentSizeCategoryAccessibilityM")
        XCTAssertGreaterThan(larger.diameter, standard.diameter)
        XCTAssertEqual(larger.diameter / larger.lineHeight, standard.diameter / standard.lineHeight, accuracy: 0.1)
    }

    private func measurePINHandoff(textSize: String) throws -> (diameter: CGFloat, lineHeight: CGFloat) {
        app.launchArguments = ["--profile-selection-fixture", "--hold-home-handoff",
                               "-UIPreferredContentSizeCategoryName", textSize]
        app.launch()
        let profile = app.buttons["Protected"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        profile.tap()
        let heading = app.staticTexts["profile-pin-name"]
        let key = app.buttons["2"]
        XCTAssertTrue(key.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let initialHeading = heading.frame
        let initialKey = key.frame
        let progress = app.activityIndicators["Loading"]
        XCTAssertFalse(progress.exists)
        enterPIN(["2", "4", "6", "8"])

        let reveal = app.buttons["Reveal Home"]
        XCTAssertTrue(reveal.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(heading.exists, "Keep the entered PIN on screen after authorization.")
        XCTAssertEqual(heading.frame.midX, initialHeading.midX, accuracy: 1)
        XCTAssertEqual(heading.frame.midY, initialHeading.midY, accuracy: 1)
        XCTAssertTrue(progress.waitForExistence(timeout: 3), app.debugDescription)
        let indicator = progress.frame
        XCTAssertEqual(indicator.midY, heading.frame.midY, accuracy: 1)
        XCTAssertGreaterThan(indicator.minX, heading.frame.maxX)
        XCTAssertLessThan(indicator.minX - heading.frame.maxX, initialHeading.height / 2)
        XCTAssertLessThan(indicator.height, initialHeading.height * 0.8)
        XCTAssertEqual(key.frame.midX, initialKey.midX, accuracy: 1)
        XCTAssertEqual(key.frame.midY, initialKey.midY, accuracy: 1)
        XCTAssertFalse(key.isEnabled)
        try assertHomeIsCovered()
        reveal.tap()
        XCTAssertTrue(app.staticTexts["fixture-selection-result"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        return (indicator.height, initialHeading.height)
    }

    private func enterPIN(_ digits: [String]) {
        XCTAssertTrue(app.buttons[digits[0]].wait(for: \.isHittable, toEqual: true, timeout: 5))
        for digit in digits { app.buttons[digit].tap() }
    }

    func testProfileStaysOnPickerUntilPlexConfirmsPIN() throws {
        app.launchArguments = ["--profile-selection-fixture", "--slow-plex-check"]
        app.launch()
        let profile = app.buttons["Protected"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        let originalFrame = profile.frame
        profile.tap()
        XCTAssertTrue(app.activityIndicators["profile-picker-verifying"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["profile-pin-name"].exists)
        XCTAssertTrue(app.staticTexts["Who’s watching?"].exists)
        XCTAssertFalse(app.buttons["1"].exists)
        XCTAssertFalse(app.staticTexts["Plex PIN"].exists)
        XCTAssertFalse(app.buttons["Alex"].isEnabled)
        XCTAssertFalse(app.buttons["profile-picker-edit"].exists)
        try assertHomeIsCovered()
        XCTAssertTrue(app.staticTexts["Plex PIN"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["profile-pin-name"].label, "Protected")
        XCTAssertFalse(app.buttons["profile-picker-close"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "profile-pin-close").count, 1)
        app.buttons["profile-pin-close"].tap()
        XCTAssertTrue(profile.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(profile.frame.midX, originalFrame.midX, accuracy: 1)
        XCTAssertEqual(profile.frame.midY, originalFrame.midY, accuracy: 1)
        try assertHomeIsCovered()
    }

    func testCancellingPlexVerificationReturnsToPickerWithoutALatePIN() throws {
        app.launchArguments = ["--profile-selection-fixture", "--slow-plex-check"]
        app.launch()
        XCTAssertTrue(app.buttons["Protected"].waitForExistence(timeout: 10))
        app.buttons["Protected"].tap()
        let cancel = app.buttons["profile-picker-cancel-verification"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 2), app.debugDescription)
        cancel.tap()
        XCTAssertTrue(app.buttons["Alex"].wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertFalse(app.staticTexts["Plex PIN"].waitForExistence(timeout: 6))
        try assertHomeIsCovered()
        app.buttons["Alex"].tap()
        XCTAssertTrue(app.staticTexts["fixture-selection-result"].wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    func testUnprotectedPlexVerificationCompletesWithoutAPINPage() throws {
        app.launchArguments = [
            "--profile-selection-fixture", "--launch-selection", "--slow-plex-check", "--unprotected-plex-check"
        ]
        app.launch()
        let profile = app.buttons["Family"]
        XCTAssertTrue(profile.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertEqual(profile.value as? String ?? "", "")
        let originalFrame = profile.frame
        profile.tap()
        XCTAssertTrue(app.activityIndicators["profile-picker-verifying"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Who’s watching?"].exists)
        XCTAssertEqual(profile.frame.midX, originalFrame.midX, accuracy: 1)
        XCTAssertEqual(profile.frame.midY, originalFrame.midY, accuracy: 1)
        XCTAssertFalse(app.staticTexts["profile-pin-name"].exists)
        XCTAssertFalse(app.buttons["1"].exists)
        XCTAssertFalse(app.otherElements["pin-requirement-check"].exists)
        try assertHomeIsCovered()
        XCTAssertTrue(app.staticTexts["fixture-selection-result"].wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(app.staticTexts["fixture-selection-result"].label, "Selected")
        XCTAssertFalse(app.staticTexts["Plex PIN"].exists)
    }

    func testLaunchPickerCancellationStaysInsideSelectionUntilAnotherProfileIsChosen() throws {
        app.launchArguments = ["--profile-selection-fixture", "--launch-selection"]
        app.launch()
        XCTAssertTrue(app.buttons["Protected"].waitForExistence(timeout: 10))
        app.buttons["Protected"].tap()
        XCTAssertTrue(app.staticTexts["Plex PIN"].waitForExistence(timeout: 5), app.debugDescription)
        try assertHomeIsCovered()
        app.buttons["profile-pin-close"].tap()
        XCTAssertTrue(app.buttons["Alex"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["profile-picker-close"].exists)
        try assertHomeIsCovered()
        app.buttons["Alex"].tap()
        let result = app.staticTexts["fixture-selection-result"]
        XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(result.label, "Selected")
    }

    func testInitialProfileLockWaitsForTapThenContinuesToPlex() throws {
        app.launchArguments = [
            "--profile-selection-fixture", "--launch-selection", "--two-pins",
            "--initial-profile-lock"
        ]
        app.launch()
        XCTAssertTrue(app.buttons["Protected"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["1"].exists, "An existing lock must wait for an explicit profile tap.")
        XCTAssertFalse(app.buttons["profile-picker-close"].exists)
        try assertHomeIsCovered()
        app.buttons["Protected"].tap()
        XCTAssertTrue(app.buttons["1"].waitForExistence(timeout: 5), app.debugDescription)
        try assertHomeIsCovered()
        for digit in ["1", "2", "3", "4"] { app.buttons[digit].tap() }
        XCTAssertTrue(app.staticTexts["Plex PIN"].waitForExistence(timeout: 5), app.debugDescription)
        try assertHomeIsCovered()
        for digit in ["2", "4", "6", "8"] { app.buttons[digit].tap() }
        let result = app.staticTexts["fixture-selection-result"]
        XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(result.label, "Selected")
    }

    func testPendingPlexRequestWaitsForAnExplicitProfileTap() throws {
        for launchArguments in [[], ["--launch-selection"]] {
            if app.state != .notRunning { app.terminate() }
            app.launchArguments = ["--profile-selection-fixture", "--initial-plex-pin"] + launchArguments
            app.launch()
            XCTAssertTrue(app.buttons["Protected"].waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertFalse(app.staticTexts["Plex PIN"].exists)
            XCTAssertFalse(app.buttons["1"].exists)
            try assertHomeIsCovered()
            app.buttons["Protected"].tap()
            XCTAssertTrue(app.staticTexts["Plex PIN"].waitForExistence(timeout: 5))
            try assertHomeIsCovered()
            app.buttons["profile-pin-close"].tap()
            XCTAssertTrue(app.buttons["Alex"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["1"].exists)
            app.buttons["Alex"].tap()
            let result = app.staticTexts["fixture-selection-result"]
            XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
            XCTAssertEqual(result.label, "Selected")
        }
    }

    func testPendingProfileLockDoesNotPreventChoosingADifferentProfile() throws {
        app.launchArguments = [
            "--profile-selection-fixture", "--launch-selection", "--two-pins",
            "--initial-profile-lock"
        ]
        app.launch()
        XCTAssertTrue(app.buttons["Alex"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["1"].exists)
        try assertHomeIsCovered()
        app.buttons["Alex"].tap()
        let result = app.staticTexts["fixture-selection-result"]
        XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(result.label, "Selected")
        XCTAssertFalse(app.buttons["1"].exists)
    }

    func testCancellingPlexWithLockedFallbackAllowsANewSelection() throws {
        app.launchArguments = ["--profile-selection-fixture", "--locked-fallback"]
        app.launch()
        XCTAssertTrue(app.buttons["Protected"].waitForExistence(timeout: 10))
        app.buttons["Protected"].tap()
        XCTAssertTrue(app.staticTexts["Plex PIN"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["profile-pin-close"].tap()
        XCTAssertTrue(app.buttons["Protected"].waitForExistence(timeout: 5), app.debugDescription)
        try assertHomeIsCovered()
        app.buttons["Protected"].tap()
        XCTAssertTrue(app.staticTexts["Plex PIN"].waitForExistence(timeout: 5), app.debugDescription)
        try assertHomeIsCovered()
        for digit in ["2", "4", "6", "8"] { app.buttons[digit].tap() }
        let result = app.staticTexts["fixture-selection-result"]
        XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(result.label, "Selected")
    }

    func testFailedPlexVerificationRetainsProfileIdentityAndAllowsRetry() throws {
        app.launchArguments = ["--profile-selection-fixture", "--failed-plex-check"]
        app.launch()
        XCTAssertTrue(app.buttons["Protected"].waitForExistence(timeout: 10))
        app.buttons["Protected"].tap()
        XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Protected"].exists)
        XCTAssertFalse(app.buttons["1"].exists)
        try assertHomeIsCovered()
        app.buttons["Try Again"].tap()
        XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Protected"].exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Protected"].waitForExistence(timeout: 5))
    }

    private func assertHomeIsCovered(file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertFalse(app.staticTexts["fixture-selection-result"].isHittable, file: file, line: line)
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "picker-or-pin-covered"
        attachment.lifetime = .keepAlways
        add(attachment)
        let image = try XCTUnwrap(screenshot.image.cgImage)
        var rgba = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &rgba, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let exposedHome = stride(from: 0, to: rgba.count, by: 4).filter {
            rgba[$0] > 180 && rgba[$0 + 1] < 80 && rgba[$0 + 2] > 180
        }.count
        XCTAssertLessThan(exposedHome, 10, "The magenta Home backdrop must remain covered.", file: file, line: line)
    }

    private func launch(_ arguments: [String] = []) {
        if app.state != .notRunning { app.terminate() }
        app.launchArguments = ["--profile-picker-fixture"] + arguments
        app.launch()
        XCTAssertTrue(app.buttons["Alex"].waitForExistence(timeout: 10), app.debugDescription)
    }
}

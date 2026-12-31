import AVKit
import XCTest

@MainActor
final class PlayerRotationInteractionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
    }

    override func tearDown() {
        if let testRun, testRun.failureCount > 0 {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app = nil
        super.tearDown()
    }

    func testRotateButtonTurnsOnlyTheOpenPhonePlayer() {
        app.launchEnvironment["PLOZZ_TEST_CONTROLS_DELAY"] = "10"
        launch("--auto", "--gesture-player-fixture")
        openPlayer()
        let close = app.buttons["Close player"]
        let turn = app.buttons["player-rotate"]
        let video = app.otherElements["rotation-video-surface"].firstMatch
        XCTAssertTrue(close.isHittable)
        video.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        XCTAssertTrue(app.buttons["Pause"].waitForNonExistence(timeout: 2))
        XCTAssertTrue(app.buttons["Show controls"].waitForExistence(timeout: 2))
        XCTAssertFalse(close.exists)
        XCTAssertFalse(turn.exists)
        revealControls()
        XCTAssertTrue(close.waitForExistence(timeout: 2))
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertFalse(turn.exists)
            rotate(.landscapeLeft)
            XCTAssertFalse(turn.exists)
        } else {
            for landscape in [true, false] {
                revealControls()
                XCTAssertTrue(turn.wait(for: \.isHittable, toEqual: true, timeout: 3))
                XCTAssertLessThan(close.frame.midX, app.windows.firstMatch.frame.midX)
                XCTAssertGreaterThan(turn.frame.midX, app.windows.firstMatch.frame.midX)
                turn.tap()
                assertOrientation(landscape: landscape)
            }
            rotate(.landscapeLeft)
            rotate(.portrait)
        }
        XCTAssertEqual(app.staticTexts["rotation-load-count"].label, "Loads 1")
        closePlayer()
        XCTAssertEqual(app.staticTexts["saved-orientation"].label, "auto")
        openPlayer()
        rotate(.landscapeRight)
    }

    func testHoldPinsExactSideUntilHoldTapOrDismissal() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        app.launchEnvironment["PLOZZ_SHOTS_NFS_HOST"] = "fixture.invalid"
        app.launchEnvironment["PLOZZ_SHOTS_HOLD_CONTROLS"] = "1"
        launch("--auto")
        openPlayer()
        rotate(.landscapeLeft)
        let turn = app.buttons["player-rotate"]
        let angle = app.staticTexts["rotation-interface-orientation"]
        let side = angle.label
        turn.press(forDuration: 0.8)
        XCTAssertTrue(turn.wait(for: \.label, toEqual: "Unlock orientation", timeout: 3))
        XCUIDevice.shared.orientation = .landscapeRight
        let flipped = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", side), object: angle)
        flipped.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [flipped], timeout: 2), .completed)
        XCUIDevice.shared.orientation = .portrait
        assertStaysLandscape(true)
        turn.press(forDuration: 0.8)
        XCTAssertTrue(turn.wait(for: \.label, toEqual: "Rotate player", timeout: 3))
        rotate(.landscapeRight)
        rotate(.portrait)
        turn.press(forDuration: 0.8)
        XCTAssertTrue(turn.wait(for: \.label, toEqual: "Unlock orientation", timeout: 3))
        turn.tap()
        XCTAssertTrue(turn.wait(for: \.label, toEqual: "Rotate player", timeout: 3))
        rotate(.landscapeRight)
        rotate(.portrait)
        turn.press(forDuration: 0.8)
        XCTAssertTrue(turn.wait(for: \.label, toEqual: "Unlock orientation", timeout: 3))
        XCTAssertEqual(app.staticTexts["rotation-load-count"].label, "Loads 1")
        closePlayer()
        XCTAssertEqual(app.staticTexts["saved-orientation"].label, "auto")
        openPlayer()
        XCTAssertEqual(turn.label, "Rotate player")
        rotate(.landscapeLeft)
    }

    func testAutoRotatesExistingPlayerWithoutChangingSettings() {
        launch("--auto")
        openPlayer()
        assertNoOrientationInPlaybackOptions()
        rotate(.landscapeLeft)
        rotate(.landscapeRight)
        rotate(.portrait)
        XCTAssertEqual(app.staticTexts["rotation-load-count"].label, "Loads 1")
        closePlayer()
        XCTAssertEqual(app.staticTexts["saved-orientation"].label, "auto")
        openPlayer()
        rotate(.landscapeLeft)
        XCTAssertEqual(app.staticTexts["rotation-load-count"].label, "Loads 2")
    }

    func testPlaybackStartsHiddenAndShortDelaysApplyOnlyAfterResume() {
        for delay in ["0", "0.25", "10"] {
            app.launchEnvironment["PLOZZ_TEST_CONTROLS_DELAY"] = delay
            launch("--auto", "--gesture-player-fixture")
            app.buttons["Open rotation player"].tap()
            let rate = app.staticTexts["gesture-rate"]
            XCTAssertTrue(rate.wait(for: \.label, toEqual: "1.0", timeout: 25))
            let pause = app.buttons["Pause"]
            XCTAssertTrue(app.buttons["Show controls"].waitForExistence(timeout: 2))
            XCTAssertFalse(pause.exists)
            XCTAssertFalse(app.otherElements["player-timeline"].exists)
            let video = app.otherElements["rotation-video-surface"].firstMatch
            video.tap()
            XCTAssertTrue(pause.waitForExistence(timeout: 2))
            pause.tap()
            XCTAssertTrue(rate.wait(for: \.label, toEqual: "0.0", timeout: 3))
            app.buttons["Play"].tap()
            XCTAssertTrue(rate.wait(for: \.label, toEqual: "1.0", timeout: 3))
            if delay == "10" {
                XCTAssertTrue(pause.exists)
                XCTAssertTrue(app.otherElements["player-timeline"].exists)
            } else {
                XCTAssertTrue(pause.waitForNonExistence(timeout: 2))
                video.tap()
            }
            let options = app.buttons["player-playback-options"]
            XCTAssertTrue(options.waitForExistence(timeout: 2))
            options.tap()
            XCTAssertTrue(app.buttons["Playback Speed"].waitForExistence(timeout: 3))
            app.terminate()
        }
    }

    func testGoingHomeAutomaticallyContinuesVideoInPictureInPicture() throws {
        try XCTSkipUnless(AVPictureInPictureController.isPictureInPictureSupported(),
                          "System Picture in Picture is unsupported on this destination.")
        launch("--auto", "--gesture-player-fixture")
        openPlayer()
        XCTAssertTrue(app.buttons["Picture in Picture"].waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let pip = home.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[c] 'Picture in Picture'")
        ).firstMatch
        XCTAssertTrue(pip.waitForExistence(timeout: 10), home.debugDescription)
        app.activate()
        XCTAssertTrue(app.staticTexts["gesture-rate"].wait(for: \.label, toEqual: "1.0", timeout: 10))
        XCTAssertEqual(app.staticTexts["rotation-load-count"].label, "Loads 1")
    }

    func testLandscapeDefaultAllowsBothSidesAndPersistsOnReopen() {
        launch()
        openPlayer()
        if UIDevice.current.userInterfaceIdiom == .pad {
            assertOrientation(landscape: false)
            rotate(.landscapeLeft)
            rotate(.landscapeRight)
            rotate(.portrait)
            assertNoOrientationInPlaybackOptions()
            closePlayer()
            XCTAssertEqual(app.staticTexts["saved-orientation"].label, "landscape")
            return
        }
        assertOrientation(landscape: true)
        assertNoOrientationInPlaybackOptions()
        rotate(.landscapeLeft)
        rotate(.landscapeRight)
        XCUIDevice.shared.orientation = .portrait
        assertStaysLandscape(true)
        revealControls()
        app.buttons["player-rotate"].tap()
        assertOrientation(landscape: false)
        XCTAssertEqual(app.staticTexts["rotation-load-count"].label, "Loads 1")
        closePlayer()
        XCTAssertEqual(app.staticTexts["saved-orientation"].label, "landscape")
        assertOrientation(landscape: false, player: false)
        openPlayer()
        assertOrientation(landscape: true)
        XCTAssertEqual(app.staticTexts["rotation-load-count"].label, "Loads 2")
    }

    func testPortraitPreferenceKeepsPhoneBrowsingPortraitWhileIPadRotates() {
        launch("--portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        assertOrientation(landscape: UIDevice.current.userInterfaceIdiom == .pad, player: false)
        openPlayer()
        if UIDevice.current.userInterfaceIdiom == .pad {
            assertOrientation(landscape: true)
            rotate(.portrait)
            rotate(.landscapeRight)
            assertNoOrientationInPlaybackOptions()
            closePlayer()
            XCTAssertEqual(app.staticTexts["saved-orientation"].label, "portrait")
            return
        }

        assertOrientation(landscape: false)
        assertNoOrientationInPlaybackOptions()
        XCUIDevice.shared.orientation = .landscapeRight
        assertStaysLandscape(false)
        closePlayer()
        assertOrientation(landscape: false, player: false)
        XCUIDevice.shared.orientation = .portrait
        XCUIDevice.shared.orientation = .landscapeLeft
        assertStaysLandscape(false)
        XCTAssertEqual(app.staticTexts["saved-orientation"].label, "portrait")
    }

    func testFixedLandscapeDirectionsSurviveMotionAndReopening() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        for (argument, preference, expected) in [
            ("--landscape-left", "landscapeLeft", UIInterfaceOrientation.landscapeRight),
            ("--landscape-right", "landscapeRight", UIInterfaceOrientation.landscapeLeft)
        ] {
            launch(argument)
            for _ in 0..<2 {
                openPlayer()
                let value = String(expected.rawValue)
                XCTAssertTrue(app.staticTexts["rotation-interface-orientation"].wait(for: \.label, toEqual: value, timeout: 10))
                for device in [UIDeviceOrientation.landscapeLeft, .landscapeRight, .portrait] {
                    XCUIDevice.shared.orientation = device
                    assertStaysLandscape(true)
                    XCTAssertEqual(app.staticTexts["rotation-interface-orientation"].label, value)
                }
                closePlayer()
                XCTAssertEqual(app.staticTexts["saved-orientation"].label, preference)
                assertOrientation(landscape: false, player: false)
            }
            app.terminate()
        }
    }

    func testPlayerXClosesFromNestedNavigationAndReopens() {
        launch("--nested-player-presentation")
        openPlayer()
        closePlayer()
        openPlayer()
        closePlayer()
    }

    func testUprightPhoneChoosesVersionInPortraitThenPlaysLandscape() {
        launch("--version-choice-fixture", "--nested-player-presentation")
        let phone = UIDevice.current.userInterfaceIdiom != .pad
        app.buttons["Open rotation player"].tap()
        let ask = app.buttons["version-choice-ask"]
        XCTAssertTrue(ask.waitForExistence(timeout: 15), app.debugDescription)
        assertOrientation(landscape: false, player: false)
        assertStaysLandscape(false)
        XCTAssertFalse(app.otherElements["rotation-video-surface"].exists)
        ask.tap()
        let version = app.buttons["version-choice-rotation-1080"]
        XCTAssertTrue(version.waitForExistence(timeout: 5), app.debugDescription)
        let fourK = app.buttons["version-choice-rotation-4k"]
        XCTAssertTrue(fourK.exists)
        XCTAssertLessThan(version.frame.midY, fourK.frame.midY)
        XCTAssertEqual(version.frame.maxY, fourK.frame.minY, accuracy: 1)
        XCTAssertEqual(version.frame.width, fourK.frame.width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(version.frame.height, 44)
        assertOrientation(landscape: false, player: false)
        version.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Show controls"].waitForExistence(timeout: 25), app.debugDescription)
        assertOrientation(landscape: phone)
        XCTAssertEqual(app.staticTexts["rotation-selected-version"].label, "rotation-1080")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.3)).tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5), app.debugDescription)
        closePlayer()
    }

    func testSidewaysVersionChoiceKeepsPhonePortraitAndIPadLandscape() {
        launch("--version-choice-fixture", "--nested-player-presentation")
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = .landscapeLeft
        assertOrientation(landscape: pad, player: false)
        app.buttons["Open rotation player"].tap()
        let ask = app.buttons["version-choice-ask"]
        XCTAssertTrue(ask.waitForExistence(timeout: 15), app.debugDescription)
        assertOrientation(landscape: pad, player: false)
        ask.tap()
        let version = app.buttons["version-choice-rotation-1080"]
        XCTAssertTrue(version.waitForExistence(timeout: 5), app.debugDescription)
        XCUIDevice.shared.orientation = .landscapeRight
        assertStaysLandscape(pad)
        version.tap()
        XCTAssertTrue(app.buttons["Show controls"].waitForExistence(timeout: 25), app.debugDescription)
        assertOrientation(landscape: true)
        XCTAssertEqual(app.staticTexts["rotation-selected-version"].label, "rotation-1080")
    }

    func testVersionMenuReturnsToPlaybackOrientationOnClose() {
        app.launchEnvironment["PLOZZ_SHOTS_NFS_HOST"] = "fixture.invalid"
        app.launchEnvironment["PLOZZ_SHOTS_HOLD_CONTROLS"] = "1"
        launch("--version-choice-fixture", "--nested-player-presentation")
        app.buttons["Open rotation player"].tap()
        app.buttons["version-choice-ask"].tap()
        app.buttons["version-choice-rotation-1080"].tap()
        let options = app.buttons.matching(NSPredicate(
            format: "identifier IN %@", ["player-playback-options", "player-settings"]
        )).firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 25), app.debugDescription)
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        assertOrientation(landscape: phone)
        options.tap()
        app.buttons["Version"].tap()
        let close = app.buttons["version-picker-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
        assertOrientation(landscape: false, player: false)
        close.tap()
        assertOrientation(landscape: phone)
        XCTAssertEqual(app.staticTexts["rotation-load-count"].label, "Loads 1")
    }

    func testCancellingVersionChoiceClosesThePlayerAndAllowsReopening() {
        launch("--version-choice-fixture", "--nested-player-presentation")
        for _ in 0..<2 {
            app.buttons["Open rotation player"].tap()
            let cancel = app.buttons["version-choice-cancel"]
            XCTAssertTrue(cancel.waitForExistence(timeout: 15), app.debugDescription)
            cancel.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
            XCTAssertTrue(app.buttons["Open rotation player"].isHittable)
            XCTAssertFalse(app.otherElements["rotation-video-surface"].exists)
            XCTAssertFalse(app.buttons["Close player"].exists)
            assertOrientation(landscape: false, player: false)
        }
    }

    func testLoadingAndReadyCloseButtonsUseTheSameLeadingPosition() {
        launch("--slow-player-fixture")
        app.buttons["Open rotation player"].tap()
        let close = app.buttons["Close player"]
        XCTAssertTrue(close.waitForExistence(timeout: 10), app.debugDescription)
        assertOrientation(landscape: UIDevice.current.userInterfaceIdiom != .pad, player: false)
        assertStaysLandscape(UIDevice.current.userInterfaceIdiom != .pad)
        let loading = close.frame
        XCTAssertLessThan(loading.midX, app.windows.firstMatch.frame.midX)
        XCTAssertEqual(loading.width, 44, accuracy: 1)
        XCTAssertTrue(app.buttons["Show controls"].waitForExistence(timeout: 25), app.debugDescription)
        XCTAssertFalse(close.exists)
        revealControls()
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        XCTAssertEqual(close.frame.minX, loading.minX, accuracy: 1)
        XCTAssertEqual(close.frame.minY, loading.minY, accuracy: 1)
        closePlayer()
    }

    func testCompletedVideoReturnsToBrowsingInPortraitAndLandscape() {
        for landscape in [false, true] {
            launch("--end-player", "--nested-player-presentation", landscape ? "--auto" : "--portrait")
            openPlayer()
            if landscape {
                rotate(.landscapeLeft)
            } else {
                assertOrientation(landscape: false)
            }
            XCTAssertTrue(app.buttons["Open rotation player"].wait(
                for: \.isHittable, toEqual: true, timeout: 30
            ), "Natural end of the video must dismiss the player: \(app.debugDescription)")
            XCTAssertTrue(app.otherElements["rotation-video-surface"].firstMatch.waitForNonExistence(timeout: 5))
            assertOrientation(
                landscape: landscape && UIDevice.current.userInterfaceIdiom == .pad,
                player: false
            )
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
    }

    func testFailedPlayerBackClosesFromNestedNavigationAndReopens() {
        launch("--failed-player-fixture", "--nested-player-presentation", "--portrait")
        for _ in 0..<2 {
            app.buttons["Open rotation player"].tap()
            let back = app.buttons["player-failed-back"]
            XCTAssertTrue(back.waitForExistence(timeout: 15), app.debugDescription)
            if !back.isHittable { app.swipeUp() }
            back.tap()
            XCTAssertTrue(app.buttons["Open rotation player"].wait(
                for: \.isHittable, toEqual: true, timeout: 10
            ), app.debugDescription)
            XCTAssertFalse(back.exists)
        }
    }

    func testPlayerXClosesWithEmbyStreamingQualityAndAutomaticRotation() {
        launch("--emby-streaming-fixture", "--auto")
        openPlayer()
        rotate(.landscapeLeft)
        rotate(.portrait)
        closePlayer()
        openPlayer()
        closePlayer()
    }

    func testFailedConversionExplainsForceTranscodingOnlyWhenEnabled() {
        for enabled in [false, true] {
            app.launchArguments = [
                "--rotation-player-fixture", "--failed-conversion-fixture", "--portrait",
                "--large-player-text", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
            ] + (enabled ? ["--force-transcoding"] : [])
            app.launch()
            XCTAssertTrue(app.buttons["Open rotation player"].waitForExistence(timeout: 10))
            app.buttons["Open rotation player"].tap()
            let message = app.staticTexts["playback-failure-message"]
            XCTAssertTrue(message.waitForExistence(timeout: 15), app.debugDescription)
            XCTAssertEqual(message.label, "The server didn’t offer a converted stream for these settings.")
            let hint = app.staticTexts["playback-failure-hint"]
            if enabled {
                XCTAssertTrue(hint.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertEqual(hint.label, "Force transcoding is on. Try turning it off in Streaming quality.")
                XCTAssertGreaterThanOrEqual(hint.frame.minX, app.windows.firstMatch.frame.minX)
                XCTAssertLessThanOrEqual(hint.frame.maxX, app.windows.firstMatch.frame.maxX)
                let image = XCTAttachment(screenshot: app.screenshot())
                image.name = "forced-transcoding-failure"
                image.lifetime = .keepAlways
                add(image)
            } else {
                XCTAssertFalse(hint.exists)
            }
            let back = app.buttons["player-failed-back"]
            for _ in 0..<6 {
                if back.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(back.isHittable, app.debugDescription)
            back.tap()
            XCTAssertTrue(app.buttons["Open rotation player"].waitForExistence(timeout: 10))
            app.terminate()
        }
    }

    func testEmbyQualitySheetDoesNotReplacePlayerAndXStillCloses() {
        app.launchEnvironment["PLOZZ_SHOTS_NFS_HOST"] = "fixture.invalid"
        app.launchEnvironment["PLOZZ_SHOTS_HOLD_CONTROLS"] = "1"
        launch("--emby-streaming-fixture", "--portrait")
        openPlayer()
        func openQuality(expectedSubtitle: String? = nil) {
            revealControls()
            app.buttons["player-playback-options"].tap()
            let quality = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Quality'")).firstMatch
            XCTAssertTrue(quality.waitForExistence(timeout: 5), app.debugDescription)
            if let expectedSubtitle { XCTAssertTrue(quality.label.contains(expectedSubtitle), quality.label) }
            quality.tap()
            XCTAssertTrue(app.buttons["720p · 2 Mbps"].waitForExistence(timeout: 5), app.debugDescription)
        }
        openQuality()
        app.buttons["Advanced…"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["rotation-load-count"].label, "Loads 1",
                       "Opening and cancelling quality must not recreate the player.")
        openQuality()
        app.buttons["Advanced…"].tap()
        XCTAssertTrue(app.buttons["Advanced"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Advanced"].tap()
        app.switches["Force transcoding"].switches.firstMatch.tap()
        XCTAssertEqual(app.switches["Force transcoding"].value as? String, "1", app.debugDescription)
        app.buttons["Apply"].tap()
        XCTAssertTrue(app.buttons["Apply"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 25), app.debugDescription)
        XCTAssertTrue(app.staticTexts["rotation-load-count"].wait(
            for: \.label, toEqual: "Loads 2", timeout: 10
        ), "Changing quality must reload exactly once without reopening the player: \(app.staticTexts["rotation-load-count"].label)")
        openQuality()
        app.buttons["720p · 2 Mbps"].tap()
        XCTAssertTrue(app.staticTexts["rotation-load-count"].wait(for: \.label, toEqual: "Loads 3", timeout: 10))
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 25), app.debugDescription)
        openQuality(expectedSubtitle: "720p · 2 Mbps")
        XCTAssertTrue(app.buttons["720p · 2 Mbps"].isSelected)
        app.buttons["Advanced…"].tap()
        app.buttons["Advanced"].tap()
        XCTAssertEqual(app.switches["Force transcoding"].value as? String, "1",
                       "A quick preset must preserve the transcoding setting from the full editor.")
        app.buttons["Cancel"].tap()
        closePlayer()
    }

    private func launch(_ arguments: String...) {
        app.launchArguments = ["--rotation-player-fixture"] + arguments
        app.launch()
        XCTAssertTrue(app.buttons["Open rotation player"].waitForExistence(timeout: 10))
    }

    private func openPlayer() {
        app.buttons["Open rotation player"].tap()
        XCTAssertTrue(app.otherElements["rotation-video-surface"].firstMatch.waitForExistence(timeout: 25), app.debugDescription)
        if app.launchEnvironment["PLOZZ_SHOTS_HOLD_CONTROLS"] == "1" {
            XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 30), app.debugDescription)
        } else {
            XCTAssertTrue(app.buttons["Show controls"].waitForExistence(timeout: 25), app.debugDescription)
            revealControls()
            XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5), app.debugDescription)
        }
    }

    private func revealControls() {
        let reveal = app.buttons["Show controls"]
        if reveal.exists {
            reveal.tap()
        }
    }

    private func assertNoOrientationInPlaybackOptions() {
        revealControls()
        app.buttons.matching(NSPredicate(
            format: "identifier IN %@", ["player-playback-options", "player-settings"]
        )).firstMatch.tap()
        let speed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Playback Speed'")).firstMatch
        XCTAssertTrue(speed.waitForExistence(timeout: 5), app.debugDescription)
        for title in ["Lock rotation", "Unlock rotation", "Orientation", "Player orientation"] {
            XCTAssertFalse(app.buttons[title].exists, app.debugDescription)
        }
        app.otherElements["rotation-video-surface"].firstMatch.tap()
        XCTAssertTrue(speed.waitForNonExistence(timeout: 5))
    }

    private func closePlayer() {
        if !app.buttons["Close player"].isHittable {
            app.otherElements["rotation-video-surface"].firstMatch.tap()
        }
        // After rotation XCTest can report the entire corner as the 44-point button's frame.
        app.buttons["Close player"].coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 22, dy: 22)).tap()
        XCTAssertTrue(app.buttons["Open rotation player"].wait(
            for: \.isHittable, toEqual: true, timeout: 10
        ), app.debugDescription)
    }

    private func rotate(_ orientation: UIDeviceOrientation, player: Bool = true) {
        XCUIDevice.shared.orientation = orientation
        assertOrientation(landscape: orientation.isLandscape, player: player)
        if player {
            let expected: String
            switch orientation {
            case .landscapeLeft: expected = String(UIInterfaceOrientation.landscapeRight.rawValue)
            case .landscapeRight: expected = String(UIInterfaceOrientation.landscapeLeft.rawValue)
            default: expected = String(UIInterfaceOrientation.portrait.rawValue)
            }
            XCTAssertTrue(app.staticTexts["rotation-interface-orientation"].wait(
                for: \.label, toEqual: expected, timeout: 10
            ))
        }
    }

    private func assertOrientation(landscape: Bool, player: Bool = true) {
        let predicate = NSPredicate { [self] _, _ in
            MainActor.assumeIsolated {
                let window = app.windows.firstMatch.frame
                guard (window.width > window.height) == landscape else { return false }
                guard player else { return true }
                let surface = app.otherElements["rotation-video-surface"].firstMatch.frame
                return (surface.width > surface.height) == landscape
                    && surface.width > window.width * 0.85 && surface.height > window.height * 0.85
            }
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 10),
            .completed, app.debugDescription
        )
    }

    private func assertStaysLandscape(_ landscape: Bool) {
        let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            MainActor.assumeIsolated {
                let frame = app.windows.firstMatch.frame
                return (frame.width > frame.height) != landscape
            }
        }, object: nil)
        rotated.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 2), .completed)
    }
}

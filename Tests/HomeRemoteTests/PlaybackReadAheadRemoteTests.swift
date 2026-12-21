import XCTest

@MainActor
final class PlaybackReadAheadRemoteTests: XCTestCase {
    func testControlsDelayAdjustsByQuarterSecondsAndRetainsFocus() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--read-ahead-settings-fixture", "--playback-settings-workspace", "--zoom-settings-fixture"]
        app.launch()
        defer { app.terminate() }
        let row = app.buttons["Auto-hide delay"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        for _ in 0..<4 {
            if hasFocus(row) { break }
            XCUIRemote.shared.press(.down)
        }
        XCTAssertTrue(hasFocus(row))
        XCTAssertEqual(row.value as? String, "4 seconds")
        XCUIRemote.shared.press(.right)
        XCTAssertTrue(waitUntil { self.hasFocus(row) && row.value as? String == "4.25 seconds" })
        XCUIRemote.shared.press(.left)
        XCTAssertTrue(waitUntil { self.hasFocus(row) && row.value as? String == "4 seconds" })
    }

    func testSDHPreferenceIsAvailableWithoutSubtitleDownloads() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--read-ahead-settings-fixture", "--subtitle-settings-workspace"]
        app.launch()
        defer { app.terminate() }
        let menu = app.buttons["settings-group-subtitle-sdh"]
        XCTAssertTrue(app.staticTexts["read-ahead-saved"].waitForExistence(timeout: 10))
        for _ in 0..<20 {
            if hasFocus(menu) { break }
            XCUIRemote.shared.press(.down)
        }
        XCTAssertTrue(hasFocus(menu))
        XCTAssertFalse(app.staticTexts["Downloading subtitles"].exists)
        XCTAssertGreaterThan(menu.frame.width, 800)
        XCTAssertEqual(menu.frame.width, app.buttons["Subtitle language"].frame.width, accuracy: 1)
        XCTAssertTrue(menu.isHittable)
        XCUIRemote.shared.press(.select)
        let prefer = app.cells.containing(.any, identifier: "Prefer SDH").firstMatch
        XCTAssertTrue(prefer.waitForExistence(timeout: 5))
        for _ in 0..<5 {
            if prefer.hasFocus { break }
            XCUIRemote.shared.press(.up)
        }
        if !prefer.hasFocus { XCUIRemote.shared.press(.down) }
        XCTAssertTrue(waitUntil { prefer.hasFocus })
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(waitUntil {
            app.staticTexts["Use SDH when available; otherwise use regular subtitles."].exists
        })
        XCUIRemote.shared.press(.select)
        let strict = app.cells.containing(.any, identifier: "Only SDH").firstMatch
        XCTAssertTrue(strict.waitForExistence(timeout: 5))
        let regular = app.cells.containing(.any, identifier: "Prefer Non-SDH").firstMatch
        for _ in 0..<4 {
            if regular.hasFocus { break }
            XCUIRemote.shared.press(.up)
        }
        XCTAssertTrue(waitUntil { regular.hasFocus })
        XCUIRemote.shared.press(.down)
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(waitUntil { strict.hasFocus })
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(waitUntil {
            app.staticTexts["Use only SDH. Leave subtitles off if unavailable."].exists
        })
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "SDH selection for network shares"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testFocusOnlyPreviewsAndSelectPersistsAcrossLaunches() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--read-ahead-settings-fixture", "--playback-settings-workspace", "--reset-read-ahead"
        ]
        app.launch()
        defer { app.terminate() }
        let row = app.buttons.matching(NSPredicate(format: "label == %@", "Video buffer")).firstMatch
        XCTAssertTrue(app.staticTexts["read-ahead-saved"].waitForExistence(timeout: 10))
        for _ in 0..<35 {
            if hasFocus(row) { break }
            XCUIRemote.shared.press(.down)
        }
        XCTAssertTrue(hasFocus(row))
        XCTAssertTrue(row.label.contains("Video buffer"))
        XCTAssertLessThan(row.frame.height, 160)
        XCTAssertEqual(row.value as? String, "Automatic")
        XCTAssertFalse(app.buttons["Maximum available"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label == %@",
            "Larger buffers use more temporary storage. Duration depends on the video and available space. Unavailable with Apple’s native player."
        )).firstMatch.exists)
        let choices = ["Automatic", "1 minute", "5 minutes", "10 minutes", "Maximum available"]
        XCUIRemote.shared.press(.select)
        let automatic = app.cells.containing(.any, identifier: "Automatic").firstMatch
        XCTAssertTrue(automatic.waitForExistence(timeout: 5))
        for _ in 0..<choices.count {
            if automatic.hasFocus { break }
            XCTAssertEqual(app.staticTexts["read-ahead-saved"].label, "automatic")
            XCUIRemote.shared.press(.up)
        }
        XCTAssertTrue(waitUntil { automatic.hasFocus })
        for title in choices.dropFirst() {
            XCUIRemote.shared.press(.down)
            let choice = app.cells.containing(.any, identifier: title).firstMatch
            XCTAssertTrue(waitUntil { choice.hasFocus })
            XCTAssertEqual(app.staticTexts["read-ahead-saved"].label, "automatic")
        }
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(waitUntil { app.staticTexts["read-ahead-saved"].label == "maximumAvailable" })
        XCTAssertTrue(waitUntil { self.hasFocus(row) })
        XCTAssertEqual(row.value as? String, "Maximum available")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Compact video buffer selection"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.terminate()
        app.launchArguments = ["--read-ahead-settings-fixture", "--playback-settings-workspace"]
        app.launch()
        XCTAssertTrue(app.staticTexts["read-ahead-saved"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["read-ahead-saved"].label, "maximumAvailable")
    }

    private func waitUntil(_ condition: @escaping () -> Bool) -> Bool {
        XCTWaiter.wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        ], timeout: 5) == .completed
    }

    func testLiveBufferOnlyPersistsOnSelectAndKeepsVideoBufferIndependent() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--read-ahead-settings-fixture", "--playback-settings-workspace", "--reset-read-ahead"
        ]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["live-buffer-saved"].waitForExistence(timeout: 10))
        let row = app.buttons.matching(NSPredicate(format: "label == %@", "Live TV buffer")).firstMatch
        for _ in 0..<40 {
            if hasFocus(row) { break }
            XCUIRemote.shared.press(.down)
        }
        XCTAssertTrue(hasFocus(row))
        XCTAssertLessThan(row.frame.height, 160)
        XCTAssertEqual(row.value as? String, "Automatic")
        XCTAssertFalse(app.buttons["45 seconds"].exists)
        XCUIRemote.shared.press(.select)
        let choices = ["Automatic", "10 seconds", "20 seconds", "30 seconds", "45 seconds"]
        let automatic = app.cells.containing(.any, identifier: "Automatic").firstMatch
        XCTAssertTrue(automatic.waitForExistence(timeout: 5))
        for _ in 0..<choices.count {
            if automatic.hasFocus { break }
            XCUIRemote.shared.press(.up)
        }
        XCTAssertTrue(waitUntil { automatic.hasFocus })
        XCUIRemote.shared.press(.down)
        let tenSeconds = app.cells.containing(.any, identifier: "10 seconds").firstMatch
        XCTAssertTrue(waitUntil { tenSeconds.hasFocus })
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(waitUntil { self.hasFocus(row) })
        XCTAssertEqual(app.staticTexts["live-buffer-saved"].label, "automatic")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(waitUntil { automatic.hasFocus })
        for title in choices.dropFirst() {
            XCUIRemote.shared.press(.down)
            let choice = app.cells.containing(.any, identifier: title).firstMatch
            XCTAssertTrue(waitUntil { choice.hasFocus })
            XCTAssertEqual(app.staticTexts["live-buffer-saved"].label, "automatic")
        }
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(waitUntil { app.staticTexts["live-buffer-saved"].label == "fortyFiveSeconds" })
        XCTAssertEqual(app.staticTexts["read-ahead-saved"].label, "automatic")
        XCTAssertTrue(waitUntil { self.hasFocus(row) })
        XCTAssertEqual(row.value as? String, "45 seconds")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Compact Live TV buffer selection"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.terminate()
        app.launchArguments = ["--read-ahead-settings-fixture", "--playback-settings-workspace"]
        app.launch()
        XCTAssertTrue(app.staticTexts["live-buffer-saved"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["live-buffer-saved"].label, "fortyFiveSeconds")
        XCTAssertEqual(app.staticTexts["read-ahead-saved"].label, "automatic")
    }

    private func hasFocus(_ element: XCUIElement) -> Bool {
        element.exists && (element.hasFocus || element.descendants(matching: .any)
            .matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists)
    }

    func testPassthroughChoicesAndTestConsentAreIndependent() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--read-ahead-settings-fixture", "--playback-settings-workspace", "--passthrough-settings-fixture"]
        app.launch()
        defer { app.terminate() }
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "HDMI audio passthrough")).firstMatch
        XCTAssertTrue(waitUntil { self.hasFocus(row) })
        XCTAssertTrue(row.label.contains("Experimental"))
        XCTAssertTrue(row.isEnabled, "The saved preference must be editable without an HDMI receiver.")
        XCTAssertEqual(row.value as? String, "Off")
        let remote = XCUIRemote.shared
        remote.press(.select)
        let first = app.buttons["hdmi-choice-AC-3"]
        XCTAssertTrue(waitUntil { self.hasFocus(first) })
        let test = app.buttons["hdmi-test"]
        remote.press(.right)
        XCTAssertTrue(waitUntil { self.hasFocus(test) })
        XCTAssertEqual(test.label, "Test AC-3")
        let help = app.buttons["hdmi-troubleshooting"]
        remote.press(.right)
        XCTAssertTrue(waitUntil { self.hasFocus(help) })
        remote.press(.select)
        let setup = app.alerts.firstMatch
        XCTAssertTrue(setup.waitForExistence(timeout: 5))
        let message = setup.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        for instruction in ["Enhance Dialogue", "Reduce Loud Sounds", "Continuous Audio Connection",
                            "Dolby Atmos", "AC-3", "Dolby Digital"] {
            XCTAssertTrue(message.contains(instruction), message)
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Apple TV setup"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.hasFocus(help) })
        remote.press(.left)
        XCTAssertTrue(waitUntil { self.hasFocus(test) })
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-start"]) })
        XCTAssertTrue(help.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "loud static")).firstMatch.exists)
        remote.press(.menu)
        XCTAssertTrue(waitUntil { self.hasFocus(test) })
        XCTAssertEqual(first.value as? String, "Off")
        remote.press(.left)
        XCTAssertTrue(waitUntil { self.hasFocus(first) })
        for accept in [false, true] {
            remote.press(.select)
            let alert = app.alerts.firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            let decision = alert.buttons.matching(identifier: accept ? "Enable" : "Cancel").firstMatch
            if !hasFocus(decision) { remote.press(accept ? .right : .left) }
            XCTAssertTrue(waitUntil { self.hasFocus(decision) })
            remote.press(.select)
            XCTAssertTrue(waitUntil { self.hasFocus(first) && first.value as? String == (accept ? "On" : "Off") })
        }
        XCTAssertEqual(app.buttons["hdmi-choice-E-AC-3"].value as? String, "Off")
        XCTAssertEqual(app.buttons["hdmi-choice-DTS-HD"].value as? String, "Off")
        for name in ["E-AC-3", "DTS core", "DTS-HD", "TrueHD", "LPCM"] {
            remote.press(.down)
            XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-choice-\(name)"]) && test.label == "Test \(name)" })
        }
        remote.press(.playPause)
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-start"]) })
        XCTAssertTrue(app.staticTexts["LPCM · 7.1"].exists)
        XCTAssertFalse(help.exists)
        remote.press(.menu)
        XCTAssertTrue(waitUntil { self.hasFocus(test) && test.label == "Test LPCM" })
        remote.press(.left)
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-choice-LPCM"]) })
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-choice-height"]) && test.label == "Test heights" })
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-start"]) })
        XCTAssertTrue(app.staticTexts["DTS-HD · 5.1.4"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "loud static")).firstMatch.exists)
        remote.press(.menu)
        XCTAssertTrue(waitUntil { self.hasFocus(test) && test.label == "Test heights" })
        XCTAssertEqual(app.buttons["hdmi-choice-DTS-HD"].value as? String, "Off")
        remote.press(.menu)
        XCTAssertTrue(waitUntil { self.hasFocus(row) && row.value as? String == "1 selected" })
    }

    func testPlaybackAudioRowNoLongerOffersHeightConversion() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--read-ahead-settings-fixture"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["read-ahead-saved"].waitForExistence(timeout: 10))
        let row = app.buttons["settings-master-lossless-surround"]
        for _ in 0..<40 {
            if hasFocus(row) { break }
            XCUIRemote.shared.press(.down)
        }
        XCTAssertTrue(hasFocus(row))
        XCUIRemote.shared.press(.right)
        let lossless = app.descendants(matching: .any).matching(identifier: "lossless-surround-toggle").firstMatch
        XCTAssertTrue(waitUntil { self.hasFocus(lossless) })
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "spatial-audio-toggle").firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Spatial audio (height channel support)"].exists)
    }
}

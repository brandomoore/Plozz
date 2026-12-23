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

    func testEightChannelDTSHDRequiresSeparateConfirmation() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--read-ahead-settings-fixture", "--passthrough-settings-fixture",
                               "--hdmi-listening-room", "--hdmi-silent-tests"]
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let dts = app.buttons["hdmi-choice-DTS-HD"]
        let wide = app.buttons["hdmi-choice-DTS-HD-HBR"]
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-choice-AC-3"]) })
        XCTAssertFalse(wide.exists)
        for _ in 0..<3 { remote.press(.down) }
        XCTAssertTrue(waitUntil { self.hasFocus(dts) })
        func confirm() {
            remote.press(.select)
            let enable = app.alerts.firstMatch.buttons["Enable"]
            XCTAssertTrue(enable.waitForExistence(timeout: 5))
            if !hasFocus(enable) { remote.press(.right) }
            XCTAssertTrue(waitUntil { self.hasFocus(enable) })
            remote.press(.select)
        }
        confirm()
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-skip"]) })
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.hasFocus(dts) })
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.hasFocus(wide) && wide.value as? String == "Off" })
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "DTS-HD eight-channel opt-in"
        preview.lifetime = .keepAlways
        add(preview)
        remote.press(.right)
        let trial = app.buttons["hdmi-test-DTS-HD-HBR"]
        XCTAssertTrue(waitUntil { self.hasFocus(trial) })
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-start"]) })
        XCTAssertTrue(app.staticTexts["DTS-HD (high bitrate, 8-channel) · 7.1"].exists)
        remote.press(.menu)
        XCTAssertTrue(waitUntil { self.hasFocus(trial) && wide.value as? String == "Off" })
        remote.press(.left)
        XCTAssertTrue(waitUntil { self.hasFocus(wide) })
        confirm()
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-skip"]) })
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.hasFocus(wide) && wide.value as? String == "On" })
        remote.press(.up)
        XCTAssertTrue(waitUntil { self.hasFocus(dts) })
        remote.press(.select)
        XCTAssertTrue(waitUntil { !wide.exists && dts.value as? String == "Off" })
    }

    func testPassthroughChoicesAndTestConsentAreIndependent() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        continueAfterFailure = false
        app.launchArguments = ["--read-ahead-settings-fixture", "--playback-settings-workspace",
                               "--passthrough-settings-fixture", "--hdmi-silent-tests"]
        app.launchEnvironment["PLOZZ_HDMI_UNAVAILABLE"] = "TrueHD"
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
        XCTAssertEqual(first.label, "Dolby Digital (AC-3)")
        let hint = app.staticTexts["hdmi-focus-hint"]
        XCTAssertTrue(hint.label.contains("standard Dolby Digital"))
        XCTAssertFalse(app.staticTexts["Which formats should I enable?"].exists)
        let testsHeading = app.staticTexts["Speaker tests"]
        XCTAssertTrue(testsHeading.exists)
        XCTAssertLessThan(app.buttons["hdmi-choice-TrueHD"].frame.maxY, testsHeading.frame.minY)
        let surround = app.buttons["hdmi-choice-LPCM"]
        XCTAssertGreaterThan(surround.frame.minY, testsHeading.frame.maxY)
        XCTAssertTrue(surround.label.contains("Surround speakers"))
        let test = app.buttons["hdmi-test-AC-3"]
        XCTAssertEqual(first.frame.midY, test.frame.midY, accuracy: 2)
        let formats = XCTAttachment(screenshot: app.screenshot())
        formats.name = "Passthrough formats and speaker tests"
        formats.lifetime = .keepAlways
        add(formats)
        remote.press(.right)
        XCTAssertTrue(waitUntil { self.hasFocus(test) })
        XCTAssertEqual(test.label, "Test Dolby Digital (AC-3)")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-start"]) })
        XCTAssertTrue(app.staticTexts["Dolby Digital (AC-3) · 5.1"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "not PCM")).firstMatch.exists)
        XCTAssertFalse(app.buttons["hdmi-skip"].exists)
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
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "loud static")).firstMatch.exists)
        remote.press(.left)
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-start"]) })
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["hdmi-channel"].waitForExistence(timeout: 5))
        remote.press(.playPause)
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
            if accept {
                XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-skip"]) })
                XCTAssertTrue(app.buttons["hdmi-start"].exists)
                XCTAssertTrue(app.staticTexts["Dolby Digital (AC-3) · 5.1"].exists)
                let offer = XCTAttachment(screenshot: app.screenshot())
                offer.name = "Optional test after enabling AC-3"
                offer.lifetime = .keepAlways
                add(offer)
                remote.press(.select)
            }
            XCTAssertTrue(waitUntil { self.hasFocus(first) && first.value as? String == (accept ? "On" : "Off") })
        }
        XCTAssertEqual(app.buttons["hdmi-choice-E-AC-3"].value as? String, "Off")
        XCTAssertEqual(app.buttons["hdmi-choice-DTS-HD"].value as? String, "Off")
        for (name, label, guidance) in [
            ("E-AC-3", "Dolby Digital Plus (E-AC-3)", "Dolby Digital Plus soundtracks"),
            ("DTS core", "DTS (core)", "standard DTS"),
            ("DTS-HD", "DTS-HD", "DTS-HD soundtracks"),
            ("TrueHD", "Dolby TrueHD", "Dolby TrueHD soundtracks")
        ] {
            remote.press(.down)
            let toggle = app.buttons["hdmi-choice-\(name)"]
            XCTAssertTrue(waitUntil { self.hasFocus(toggle) })
            XCTAssertEqual(toggle.label, label)
            let rowHint = hint.label
            XCTAssertTrue(rowHint.contains(guidance), rowHint)
            if name == "E-AC-3" || name == "TrueHD" {
                XCTAssertTrue(rowHint.contains("Dolby Atmos"))
            } else if name == "DTS-HD" {
                XCTAssertTrue(rowHint.contains("DTS:X"))
            } else if name == "DTS core" {
                XCTAssertFalse(rowHint.contains("DTS-HD"))
            }
            if name == "TrueHD" || name == "DTS core" {
                let preview = XCTAttachment(screenshot: app.screenshot())
                preview.name = "\(name) focus guidance"
                preview.lifetime = .keepAlways
                add(preview)
            }
            remote.press(.right)
            let action = app.buttons["hdmi-test-\(name)"]
            XCTAssertTrue(waitUntil { self.hasFocus(action) && action.label == "Test \(label)" })
            XCTAssertEqual(hint.label, rowHint)
            if name == "TrueHD" {
                remote.press(.select)
                let start = app.buttons["hdmi-start"]
                XCTAssertTrue(waitUntil { self.hasFocus(start) })
                XCTAssertFalse(hint.exists)
                XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "doesn’t include Dolby Atmos")).firstMatch.exists)
                remote.press(.select)
                XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["Done"]) })
                XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "No test audio was sent")).firstMatch.exists)
                XCTAssertFalse(app.buttons["Enable"].exists)
                remote.press(.right)
                XCTAssertTrue(waitUntil { self.hasFocus(help) })
                let failure = XCTAttachment(screenshot: app.screenshot())
                failure.name = "TrueHD unavailable"
                failure.lifetime = .keepAlways
                add(failure)
                remote.press(.right)
                XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-retry"]) })
                remote.press(.select)
                XCTAssertTrue(waitUntil { self.hasFocus(start) })
                XCTAssertTrue(app.staticTexts["Dolby TrueHD · 5.1"].exists)
                remote.press(.menu)
                XCTAssertTrue(waitUntil { self.hasFocus(action) })
                XCTAssertEqual(toggle.value as? String, "Off")
            }
            remote.press(.left)
            XCTAssertTrue(waitUntil { self.hasFocus(toggle) })
        }
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.hasFocus(surround) })
        XCTAssertTrue(hint.label.contains("without using passthrough"))
        remote.press(.playPause)
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-start"]) })
        XCTAssertTrue(app.staticTexts["LPCM · 7.1"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "doesn’t use passthrough")).firstMatch.exists)
        XCTAssertFalse(help.exists)
        let instructions = XCTAttachment(screenshot: app.screenshot())
        instructions.name = "Surround speaker instructions"
        instructions.lifetime = .keepAlways
        add(instructions)
        remote.press(.select)
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 32))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "not passthrough")).firstMatch.exists)
        XCTAssertFalse(app.buttons["Enable"].exists)
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.hasFocus(surround) })
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-choice-height"]) })
        XCTAssertTrue(hint.label.contains("above you"))
        let speakers = XCTAttachment(screenshot: app.screenshot())
        speakers.name = "Standalone height speaker test"
        speakers.lifetime = .keepAlways
        add(speakers)
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-start"]) })
        XCTAssertTrue(app.staticTexts["DTS-HD · 5.1.4"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "loud static")).firstMatch.exists)
        remote.press(.menu)
        XCTAssertTrue(waitUntil { self.hasFocus(app.buttons["hdmi-choice-height"]) })
        XCTAssertEqual(app.buttons["hdmi-choice-DTS-HD"].value as? String, "Off")
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.hasFocus(help) })
        XCTAssertFalse(hint.exists)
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

import Vision
import XCTest

@MainActor
final class PlaybackOptionsRemoteTests: XCTestCase {
    func testLongSubtitleListKeepsFocusOnSelectionAndReopensAtTheSelectedTrack() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--subtitle-style-input-fixture", "--production-player-input", "--long-subtitle-list"]
        app.launch()
        defer { app.terminate() }

        let remote = XCUIRemote.shared
        let toolbar = app.buttons["player-control-captions.bubble"]
        let off = app.buttons["player-option-row-0"]
        let track = app.buttons["player-option-row-26"]
        let next = app.buttons["player-option-row-27"]
        XCTAssertTrue(toolbar.waitForExistence(timeout: 10))
        remote.press(.up)
        XCTAssertTrue(waitUntil { toolbar.hasFocus })
        remote.press(.select)
        XCTAssertTrue(waitUntil { off.exists && off.hasFocus })
        for _ in 0..<26 { remote.press(.down) }
        XCTAssertTrue(waitUntil { track.exists && track.hasFocus })
        remote.press(.select)
        XCTAssertTrue(waitUntil { track.isSelected && track.hasFocus })
        remote.press(.menu)
        XCTAssertTrue(waitUntil { toolbar.hasFocus })
        remote.press(.select)
        XCTAssertTrue(waitUntil { track.exists && track.isSelected && track.isHittable && track.hasFocus })
        remote.press(.down)
        XCTAssertTrue(waitUntil { next.exists && next.hasFocus })
        remote.press(.up)
        XCTAssertTrue(waitUntil { track.hasFocus })
    }

    func testAudioMarqueeOnRepeatedRemoteHandoffs() throws {
        try checkMarquee(downloads: false)
    }

    func testSubtitleDownloadMarqueeOnRepeatedRemoteHandoffs() throws {
        try checkMarquee(downloads: true)
    }

    private func checkMarquee(downloads: Bool) throws {
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled, "This scenario exercises two moving titles.")
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--subtitle-style-input-fixture", "--production-player-input", "--marquee-tracks"]
        app.launch()
        defer { app.terminate() }
        let toolbar = app.buttons[downloads ? "player-control-captions.bubble" : "player-control-waveform"]
        XCTAssertTrue(toolbar.waitForExistence(timeout: 10))
        XCUIRemote.shared.press(.up)
        for _ in 0..<8 where !toolbar.hasFocus {
            let current = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
            XCUIRemote.shared.press(current.exists && current.frame.midX > toolbar.frame.midX ? .left : .right)
        }
        XCTAssertTrue(toolbar.hasFocus, app.debugDescription)
        XCUIRemote.shared.press(.select)
        if downloads {
            let entry = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Download subtitles'")).firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout: 5), app.debugDescription)
            for _ in 0..<4 where !entry.hasFocus { XCUIRemote.shared.press(.down) }
            XCTAssertTrue(entry.hasFocus)
            XCUIRemote.shared.press(.select)
        }
        let first = downloads ? app.buttons.matching(NSPredicate(format: "label CONTAINS 'First archive'")).firstMatch
            : app.buttons["player-option-row-0"]
        let second = downloads ? app.buttons.matching(NSPredicate(format: "label CONTAINS 'Second archive'")).firstMatch
            : app.buttons["player-option-row-1"]
        XCTAssertTrue(first.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<6 where !first.hasFocus { XCUIRemote.shared.press(.down) }
        XCTAssertTrue(first.hasFocus, app.debugDescription)
        let screenWidth = app.frame.width
        var restingInset: CGFloat?
        func waitForEnd(_ tail: String, resting: String, in row: XCUIElement) throws {
            let deadline = Date().addingTimeInterval(16)
            var screen = ""
            // Full-screen recognition on a 4K TV can take longer than the
            // marquee holds at the end. Sample just the two rows under test.
            let rows = first.frame.union(second.frame)
            let origin = row.frame.minX
            repeat {
                let screenshot = XCUIScreen.main.screenshot()
                let full = try XCTUnwrap(screenshot.image.cgImage)
                let scale = CGFloat(full.width) / screenWidth
                let crop = rows.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
                let image = try XCTUnwrap(full.cropping(to: crop))
                let rowX = origin - crop.minX / scale
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .fast
                request.usesLanguageCorrection = false
                try VNImageRequestHandler(cgImage: image).perform([request])
                let lines = request.results ?? []
                screen = lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " | ")
                guard let line = lines.first(where: { $0.topCandidates(1).first?.string.hasPrefix(resting) == true }) else {
                    return XCTFail("Unfocused title lost its beginning: \(screen)")
                }
                // Vision locates the line vertically; its estimated horizontal
                // bounds jitter. Measure the actual first bright glyph instead.
                let box = line.boundingBox
                let band = CGRect(x: (rowX + 5) * scale, y: (1 - box.maxY) * CGFloat(image.height),
                                  width: 180 * scale, height: box.height * CGFloat(image.height)).integral
                let glyphX = try self.firstBrightColumn(in: XCTUnwrap(image.cropping(to: band)))
                let inset = (band.minX + CGFloat(glyphX)) / scale - rowX
                if let restingInset {
                    XCTAssertEqual(inset, restingInset, accuracy: 2,
                                   "Unfocused \(resting) moved away from its leading inset: \(screen)")
                } else { restingInset = inset }
                if screen.contains(tail) { return }
                Thread.sleep(forTimeInterval: 0.18)
            } while Date() < deadline
            XCTFail("Focused title never revealed \(tail): \(screen)")
        }
        try waitForEnd("FINAL MIX", resting: "Russian", in: second)
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(second.hasFocus)
        try waitForEnd("SECOND MIX", resting: "English", in: first)
        for dwell in [0.1, 0.8, 1.5, 0.1] {
            XCUIRemote.shared.press(.up)
            XCTAssertTrue(first.hasFocus)
            Thread.sleep(forTimeInterval: dwell)
            XCUIRemote.shared.press(.down)
            XCTAssertTrue(second.hasFocus)
        }
        try waitForEnd("SECOND MIX", resting: "English", in: first)
        if downloads {
            for _ in 0..<8 { XCUIRemote.shared.press(.down) }
            for _ in 0..<9 { XCUIRemote.shared.press(.up) }
            XCTAssertTrue(first.hasFocus)
            try waitForEnd("FINAL MIX", resting: "Russian", in: second)
            XCUIRemote.shared.press(.down)
            XCTAssertTrue(second.hasFocus)
            try waitForEnd("SECOND MIX", resting: "English", in: first)
        }
    }

    private func firstBrightColumn(in image: CGImage) throws -> Int {
        let width = image.width, height = image.height
        var ink = [UInt8](repeating: 0, count: width * height)
        try ink.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return try XCTUnwrap((0..<width).first { x in (0..<height).contains { ink[$0 * width + x] > 160 } },
                             "No visible glyphs at the beginning of the unfocused title.")
    }

    func testInitiallyFocusedMoreRecoversFirstRejectedLeft() {
        let app = checkInitiallyFocusedMoreEscape(.left, destination: "live-channel-audio")
        XCUIRemote.shared.press(.down)
        assertNativeFocus("live-channel-timeline", in: app, step: "down-out-of-audio")
        XCTAssertTrue(nativeTransportReport(app).contains("failed=2"))
    }

    func testInitiallyFocusedMoreRecoversFirstRejectedDown() {
        checkInitiallyFocusedMoreEscape(.down, destination: "live-channel-timeline")
    }

    func testInitiallyFocusedMoreOpensAndNavigatesMenu() {
        continueAfterFailure = false
        let app = launchInitiallyFocusedMore()
        XCUIRemote.shared.press(.select)
        assertNativeFocus("player-settings-row-6", in: app, step: "menu-entry")
        XCUIRemote.shared.press(.down)
        assertNativeFocus("player-settings-row-0", in: app, step: "menu-down")
        XCUIRemote.shared.press(.up)
        assertNativeFocus("player-settings-row-6", in: app, step: "menu-up")
        XCUIRemote.shared.press(.menu)
        assertNativeFocus("live-channel-playback", in: app, step: "menu-return")
        XCTAssertTrue(nativeTransportReport(app).contains("rejected=0"))
    }

    func testBehindLiveTransportEntersTimelineWithoutRemoteCorrection() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--toolbar-footage", "--library-channel-actions", "--preview"]
        app.launch()
        defer { app.terminate() }
        let watch = app.buttons["Watch channel"]
        XCTAssertTrue(waitUntil { watch.exists && watch.hasFocus }, app.debugDescription)
        XCUIRemote.shared.press(.select)
        assertNativeFocus("live-channel-reveal-surface", in: app, step: "before-reveal")
        XCUIRemote.shared.press(.select)
        assertNativeFocus("live-channel-timeline", in: app, step: "normal-timeline-entry")
        XCUIRemote.shared.press(.up)
        assertNativeFocus("live-channel-go-live", in: app, step: "normal-first-up")
    }

    @discardableResult
    private func checkInitiallyFocusedMoreEscape(_ direction: XCUIRemote.Button, destination: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = launchInitiallyFocusedMore()
        XCUIRemote.shared.press(direction)
        assertNativeFocus(destination, in: app, step: "first-\(direction)")
        let report = nativeTransportReport(app)
        XCTAssertNotNil(report.range(of: #"rejected=[1-9]\d*"#, options: .regularExpression), report)
        XCTAssertTrue(report.contains("failed=1"), report)
        return app
    }

    private func launchInitiallyFocusedMore() -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--library-channel-actions", "--more-first-transport", "--reject-more-geometry"]
        addTeardownBlock { app.terminate() }
        app.launch()
        assertNativeFocus("live-channel-playback", in: app, step: "before-any-input")
        let report = nativeTransportReport(app)
        XCTAssertTrue(report.contains("rejected=0"), report)
        XCTAssertTrue(report.contains("failed=0"), report)
        XCTAssertTrue(report.contains("initialMatchesCurrent=true"), report)
        return app
    }

    private func nativeTransportReport(_ app: XCUIApplication) -> String {
        app.staticTexts["live-transport-native-focus"].value as? String ?? ""
    }

    private func assertNativeFocus(_ id: String, in app: XCUIApplication, step: String) {
        let focused = waitUntil { app.buttons[id].exists && app.buttons[id].hasFocus }
        recordNativeFocus(in: app, step: step)
        if !focused { capture("\(step)-focus-failure") }
        XCTAssertTrue(focused, "\(step): expected \(id). \(app.debugDescription)")
    }

    private func recordNativeFocus(in app: XCUIApplication, step: String) {
        let elements = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true"))
            .allElementsBoundByIndex.map {
                ["identifier": $0.identifier, "label": $0.label, "frame": String(describing: $0.frame)]
            }
        let attachment = XCTAttachment(string: "\(step)\n\(elements)\n\(app.debugDescription)")
        attachment.name = "Native focus — \(step)"
        attachment.lifetime = .keepAlways
        add(attachment)
        print("LIVE_TRANSPORT_NATIVE_FOCUS \(step) \(elements)")
    }

    func testAudioSyncResetAndBack() throws {
        try checkSyncPanel(category: "Audio", syncLabel: "Audio Sync", valueID: "audio-sync-milliseconds", step: 10)
    }

    func testSubtitleSyncResetAndBack() throws {
        try checkSyncPanel(category: "Subtitles", syncLabel: "Subtitle Sync", valueID: "subtitle-sync-milliseconds", step: 50)
    }

    private func checkSyncPanel(category: String, syncLabel: String, valueID: String, step: Int) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--subtitle-style-input-fixture", "--production-player-input", "--sync-controls"]
        app.launch()
        defer { app.terminate() }
        let toolbar = app.buttons[category]
        XCTAssertTrue(toolbar.waitForExistence(timeout: 10))
        XCUIRemote.shared.press(.up)
        for _ in 0..<12 where !toolbar.hasFocus { XCUIRemote.shared.press(.left) }
        for _ in 0..<12 where !toolbar.hasFocus { XCUIRemote.shared.press(.right) }
        XCTAssertTrue(toolbar.hasFocus, app.debugDescription)
        XCUIRemote.shared.press(.select)
        let sync = app.buttons[syncLabel]
        func openSync() {
            XCTAssertTrue(sync.waitForExistence(timeout: 5))
            for _ in 0..<4 where !sync.hasFocus { XCUIRemote.shared.press(.up) }
            for _ in 0..<2 where !sync.hasFocus { XCUIRemote.shared.press(.left) }
            XCTAssertTrue(sync.hasFocus, app.debugDescription)
            XCUIRemote.shared.press(.select)
        }
        openSync()
        let control = app.buttons.matching(NSPredicate(format: "value MATCHES %@", "[-+0-9.]+s")).firstMatch
        let back = app.buttons["player-options-back"]
        let reset = app.buttons["Reset"]
        let value = app.staticTexts[valueID]
        XCTAssertTrue(waitUntil { control.exists && control.hasFocus }, app.debugDescription)
        XCTAssertTrue(reset.isEnabled, "A nonzero offset must not make Reset steal entry focus.")
        for _ in 0..<3 {
            XCUIRemote.shared.press(.up)
            XCTAssertTrue(waitUntil { back.hasFocus }, app.debugDescription)
            XCUIRemote.shared.press(.down)
            XCTAssertTrue(waitUntil { control.hasFocus }, app.debugDescription)
            XCUIRemote.shared.press(.down)
            XCTAssertTrue(waitUntil { reset.hasFocus }, app.debugDescription)
            XCUIRemote.shared.press(.up)
            XCTAssertTrue(waitUntil { control.hasFocus }, app.debugDescription)
        }
        XCUIRemote.shared.press(.right)
        XCTAssertTrue(waitUntil { value.label == String(200 + step) })
        XCTAssertTrue(control.hasFocus)
        XCUIRemote.shared.press(.right, forDuration: 0.8)
        XCTAssertGreaterThan(try XCTUnwrap(Int(value.label)), 200 + step * 2)
        XCTAssertTrue(control.hasFocus)
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(waitUntil { reset.hasFocus })
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(waitUntil { value.label == "0" }, "Reset did not clear the \(category) offset.")
        XCTAssertFalse(reset.isEnabled)
        XCTAssertTrue(waitUntil { control.hasFocus },
                      "Reset cleared \(category) but did not return focus to the stepper. \(app.debugDescription)")
        capture("\(category) Sync after Reset")
        XCUIRemote.shared.press(.up)
        XCTAssertTrue(waitUntil { back.hasFocus }, app.debugDescription)
        XCUIRemote.shared.press(.select)
        openSync()
        XCTAssertTrue(waitUntil { control.exists && control.hasFocus }, "Reopening at zero must focus the stepper.")
        XCTAssertEqual(value.label, "0")
        XCTAssertFalse(reset.isEnabled)
        XCTAssertEqual(app.staticTexts["subtitle-navigation-open-attempts"].label, "0")
        capture("\(category) Sync native focus")
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(sync.waitForExistence(timeout: 5), "Remote Back must return to \(category).")
    }

    func testRemoteInlineSpeedZoomSubmenuAndBackUseTheProductionPlayer() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--subtitle-style-input-fixture", "--production-player-input", "--playback-options"]
        app.launch()
        defer { app.terminate() }
        let playback = app.buttons["player-control-ellipsis"]
        XCTAssertTrue(playback.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["player-control-speedometer"].exists)
        XCUIRemote.shared.press(.up)
        for _ in 0..<3 where !playback.hasFocus { XCUIRemote.shared.press(.right) }
        XCTAssertTrue(waitUntil { playback.hasFocus }, app.debugDescription)
        XCUIRemote.shared.press(.select)

        let zoom = app.buttons["player-settings-row-0"]
        let speed = app.buttons["player-settings-row-2"]
        XCTAssertTrue(waitUntil { zoom.hasFocus })
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(waitUntil { speed.hasFocus })
        XCUIRemote.shared.press(.right)
        XCTAssertTrue(waitUntil { app.staticTexts["player-options-speed"].label == "1.55" })
        XCTAssertTrue(speed.hasFocus)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(speed.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(waitUntil { playback.hasFocus }, app.debugDescription)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(waitUntil { zoom.hasFocus })
        XCUIRemote.shared.press(.select)
        let fit = app.buttons["player-option-row-10"]
        let fill = app.buttons["player-option-row-11"]
        let stretch = app.buttons["player-option-row-12"]
        let custom = app.buttons["player-settings-row-13"]
        XCTAssertTrue(waitUntil { fit.exists && fit.hasFocus })
        XCTAssertTrue(fit.label.contains("Normal"))
        XCTAssertEqual(fill.label, "Crop")
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(waitUntil { fill.hasFocus })
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(waitUntil { app.staticTexts["player-zoom-mode"].label == "fill" && zoom.hasFocus })
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(waitUntil { fill.exists && fill.hasFocus })
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(waitUntil { stretch.hasFocus })
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(waitUntil { app.staticTexts["player-zoom-mode"].label == "stretch" && zoom.hasFocus })
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(waitUntil { stretch.exists && stretch.hasFocus })
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(waitUntil { custom.hasFocus })
        XCUIRemote.shared.press(.left)
        XCTAssertTrue(waitUntil { app.staticTexts["player-zoom-percent"].label == "99" })
        XCTAssertTrue(custom.hasFocus)
        XCTAssertTrue(fit.exists && fill.exists, "Custom adjusts in the same Zoom Mode list.")
        XCUIRemote.shared.press(.right, forDuration: 0.8)
        let percent = try XCTUnwrap(Int(app.staticTexts["player-zoom-percent"].label))
        XCTAssertGreaterThan(percent, 101)
        XCTAssertTrue(custom.hasFocus)
        XCTAssertEqual(app.staticTexts["subtitle-navigation-open-attempts"].label, "0")

        XCTAssertFalse(zoom.exists, "The Zoom Mode list replaces the parent menu.")
        XCUIRemote.shared.press(.playPause)
        XCTAssertTrue(waitUntil { app.staticTexts["player-options-play-pause"].label == "1" },
                      "The native input host must not swallow the player's Play/Pause command.")
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(waitUntil { zoom.hasFocus && speed.exists },
                      "Back returns to More with Zoom Mode focused and Speed available.")
        XCTAssertEqual(app.staticTexts["player-zoom-percent"].label, String(percent))
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(waitUntil { app.staticTexts["player-options-panel-open"].label == "false" && playback.hasFocus },
                      "The next Back closes only the menu and restores its toolbar control.")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(waitUntil { zoom.exists && zoom.hasFocus })
        XCTAssertEqual(app.staticTexts["player-zoom-mode"].label, "custom")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Production player Playback menu"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testMovieAndBehindLiveToolbarsOpenMoreAndRestoreRemoteFocus() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        for live in [false, true] {
            app.launchArguments = ["--toolbar-footage"] + (live ? ["--library-channel-actions", "--preview"] :
                ["--subtitle-style-input-fixture", "--playback-options", "--production-player-input"])
            app.launch()
            if live {
                let watch = app.buttons["Watch channel"]
                XCTAssertTrue(waitUntil { watch.exists && watch.hasFocus }, app.debugDescription)
                XCUIRemote.shared.press(.select)
                assertNativeFocus("live-channel-reveal-surface", in: app, step: "before-reveal")
                XCUIRemote.shared.press(.select)
            }
            let audio = app.buttons[live ? "live-channel-audio" : "player-control-waveform"]
            let subtitles = app.buttons[live ? "live-channel-subtitles" : "player-control-captions.bubble"]
            let more = app.buttons[live ? "live-channel-playback" : "player-control-ellipsis"]
            let jump = app.buttons["live-channel-go-live"]
            XCTAssertTrue(more.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertLessThan(subtitles.frame.maxX, audio.frame.minX)
            XCTAssertLessThan(audio.frame.maxX, more.frame.minX)
            XCTAssertFalse(app.buttons["player-control-speedometer"].exists)
            if live {
                XCTAssertTrue(jump.waitForExistence(timeout: 5))
                XCTAssertEqual(jump.label, "Jump to live")
                XCTAssertLessThan(jump.frame.maxX, subtitles.frame.minX)
            }
            XCUIRemote.shared.press(.up)
            for _ in 0..<4 where !more.hasFocus { XCUIRemote.shared.press(.right) }
            XCTAssertTrue(waitUntil { more.hasFocus }, app.debugDescription)
            let name = live ? "live" : "movie"
            capture("\(name)-row")
            XCUIRemote.shared.press(.select)
            let zoom = app.buttons["player-settings-row-0"]
            let other = app.buttons[live ? "player-settings-row-6" : "player-settings-row-4"]
            XCTAssertTrue(waitUntil { zoom.exists && other.exists && (live ? other.hasFocus : zoom.hasFocus) }, app.debugDescription)
            XCTAssertEqual(app.buttons["player-settings-row-2"].exists, !live)
            capture("\(name)-more")
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(waitUntil { more.hasFocus && !zoom.exists }, app.debugDescription)
            if live {
                XCUIRemote.shared.press(.left)
                XCTAssertTrue(waitUntil { audio.hasFocus }, app.debugDescription)
                XCUIRemote.shared.press(.left)
                XCTAssertTrue(waitUntil { subtitles.hasFocus }, app.debugDescription)
                XCUIRemote.shared.press(.left)
                XCTAssertTrue(waitUntil { jump.hasFocus }, app.debugDescription)
                XCUIRemote.shared.press(.select)
                XCTAssertTrue(jump.waitForNonExistence(timeout: 5))
            }
            app.terminate()
        }
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitUntil(_ condition: @escaping () -> Bool) -> Bool {
        XCTWaiter.wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        ], timeout: 5) == .completed
    }
}

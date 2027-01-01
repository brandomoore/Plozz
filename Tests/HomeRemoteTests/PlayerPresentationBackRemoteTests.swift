import XCTest
import notify

@MainActor
final class PlayerPresentationBackRemoteTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testSpatialBoostPromptResolvesBothChoicesWithoutReloadingThePlayer() {
        for keepOn in [true, false] {
            let app = launch(extra: ["--player-spatial-boost"])
            defer { app.terminate() }
            let alert = app.alerts["Volume Boost and spatial audio"]
            XCTAssertTrue(alert.waitForExistence(timeout: 10))
            let keep = alert.buttons.matching(identifier: "Use Volume Boost").firstMatch
            let disable = alert.buttons.matching(identifier: "Use spatial audio").firstMatch
            waitUntil("The native alert must own remote focus") { keep.exists && disable.exists && keep.hasFocus }
            if keepOn {
                let screenshot = XCTAttachment(screenshot: app.screenshot())
                screenshot.name = "Volume Boost on Apple TV"
                screenshot.lifetime = .keepAlways
                add(screenshot)
            }
            if !keepOn {
                XCUIRemote.shared.press(.down)
                waitUntil("Disable must be reachable with the remote") { disable.hasFocus }
            }
            XCUIRemote.shared.press(.select)
            expect(app, "player-spatial-boost-decision", String(keepOn))
            XCTAssertFalse(alert.exists)
            expect(app, "player-back-load-count", "1")
        }
    }

    func testPlexSelectToFirstFrame() throws {
        guard let broker = ProcessInfo.processInfo.environment["PLOZZ_PLEX_STARTUP_BROKER"] else {
            throw XCTSkip("Requires the internal Plex startup broker.")
        }
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--plex-play-startup"]
        app.launchEnvironment["PLOZZ_PLEX_STARTUP_BROKER"] = broker
        defer { app.terminate() }
        for _ in 0..<3 {
            app.launch()
            let play = app.buttons["startup-play"]
            let setup = app.staticTexts["startup-setup"]
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                play.exists || (setup.exists && setup.label.contains("failed"))
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 35), .completed, "Plex setup did not finish")
            XCTAssertTrue(play.exists, setup.exists ? setup.label : "Missing Play")
            waitUntil("Play must own native focus before Select") { play.exists && play.hasFocus }
            XCUIRemote.shared.press(.select)
            let result = app.staticTexts["startup-frame-ms"]
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                result.exists && result.label != "pending"
            }, object: nil)], timeout: 35), .completed)
            let times = result.label.split(separator: ",").compactMap { Int($0) }
            guard times.count == 3 else { return XCTFail("No advancing video frame: \(result.label)") }
            XCTAssertGreaterThanOrEqual(times[0], times[2])
            XCTAssertGreaterThanOrEqual(times[2], times[1])
            XCTContext.runActivity(named: "Plex Select to first frame: \(times[0]) ms; to model: \(times[1]) ms; to engine ready: \(times[2]) ms") { _ in }
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(play.waitForExistence(timeout: 10))
            app.terminate()
        }
    }

    func testLoadedSurfaceMenuDismissesBeforeAnyTouchpadTap() {
        let app = launch()
        defer { app.terminate() }
        waitForLoadedSurface(app)
        expect(app, "player-back-controls", "false")
        expect(app, "player-back-make-count", "1")
        expect(app, "player-back-load-count", "1")
        XCUIRemote.shared.press(.menu)
        assertDismissed(app)
        expect(app, "player-back-stop-count", "1")
    }

    func testDownloadBackReturnsToChooserThenToolbarThenSurface() {
        let app = launch()
        defer { app.terminate() }
        waitForLoadedSurface(app)
        let subtitles = app.buttons["player-control-captions.bubble"]
        XCUIRemote.shared.press(.up)
        expect(app, "player-back-surface-focus", "false")
        expect(app, "player-back-controls", "true")
        XCTAssertTrue(subtitles.waitForExistence(timeout: 10))
        XCUIRemote.shared.press(.select)
        let download = app.buttons["Download subtitles…"]
        waitUntil("Chooser should initially focus Download") {
            download.exists && download.hasFocus
        }
        XCUIRemote.shared.press(.select)
        let result = app.buttons.matching(NSPredicate(
            format: "label CONTAINS %@", "Back regression subtitle"
        )).firstMatch
        waitUntil("Real download/search screen must show its result") {
            result.exists && result.hasFocus
        }
        XCUIRemote.shared.press(.menu)
        waitUntil("Back must return only to the subtitle chooser") {
            !result.exists && download.exists && download.hasFocus
        }
        expect(app, "player-back-panel", "true")
        XCTAssertFalse(app.staticTexts["player-back-dismissed"].exists)
        XCUIRemote.shared.press(.menu)
        expect(app, "player-back-panel", "false")
        XCUIRemote.shared.press(.select)
        waitUntil("The restored toolbar button must reopen the subtitle chooser") {
            download.exists && download.hasFocus
        }
        XCUIRemote.shared.press(.menu)
        expect(app, "player-back-panel", "false")
        XCUIRemote.shared.press(.menu)
        expect(app, "player-back-surface-focus", "true")
        expect(app, "player-back-controls", "true")
        XCUIRemote.shared.press(.menu)
        expect(app, "player-back-controls", "false")
        XCTAssertFalse(app.staticTexts["player-back-dismissed"].exists)
        XCUIRemote.shared.press(.menu)
        assertDismissed(app)
    }

    func testLoadingIndicatorKeepsItsFrameAcrossPlayerCreation() {
        let preparation = "plozz.prepare.\(UUID().uuidString)"
        let frame = "plozz.frame.\(UUID().uuidString)"
        let app = launch(environment: [
            "PLOZZ_PLAYER_PREPARATION_NOTIFICATION": preparation,
            "PLOZZ_PLAYER_FRAME_NOTIFICATION": frame
        ])
        defer { app.terminate() }
        let indicators = app.activityIndicators.matching(identifier: "player-loading")
        waitUntil("One spinner before player creation") { indicators.count == 1 }
        expect(app, "player-back-make-count", "0")
        let initial = indicators.firstMatch.frame
        XCTAssertEqual(notify_post(preparation), UInt32(NOTIFY_STATUS_OK))
        expect(app, "player-back-load-count", "1")
        XCTAssertEqual(indicators.count, 1)
        XCTAssertEqual(indicators.firstMatch.frame, initial)
        XCTAssertEqual(notify_post(frame), UInt32(NOTIFY_STATUS_OK))
        waitForLoadedSurface(app)
        waitUntil("First frame removes the spinner") { indicators.count == 0 }
    }

    func testMenuCancelsPreModelDetailResolution() {
        let app = launch(extra: ["--player-back-hold-details"])
        defer { app.terminate() }
        expect(app, "player-back-preparing", "true")
        expect(app, "player-back-make-count", "0")
        XCUIRemote.shared.press(.menu)
        assertDismissed(app)
        expect(app, "player-back-cancelled", "true")
        expect(app, "player-back-preparing", "false")
        expect(app, "player-back-make-count", "0")
        expect(app, "player-back-load-count", "0")
    }

    func testPlayPauseResumesWhileTransportIsVisible() {
        let app = launch()
        defer { app.terminate() }
        waitForLoadedSurface(app)
        expect(app, "player-back-paused", "false")
        XCUIRemote.shared.press(.playPause)
        expect(app, "player-back-paused", "true")
        expect(app, "player-back-controls", "true")
        XCUIRemote.shared.press(.playPause)
        expect(app, "player-back-paused", "false")
        expect(app, "player-back-load-count", "1")
    }

    func testMenuCancelsActualInitialVersionChoice() {
        let app = launch(extra: ["--player-back-versions"])
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["version-choice-low"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["version-choice-cancel"].exists)
        waitUntil("The first server file receives focus even when a higher resolution follows") {
            app.buttons["version-choice-low"].hasFocus
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Server order on Apple TV"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        expect(app, "player-back-preparing", "true")
        expect(app, "player-back-make-count", "0")
        for _ in 0..<13 { XCUIRemote.shared.press(.down) }
        waitUntil("The final version must be reachable") { app.buttons["version-choice-extra-12"].hasFocus }
        let end = XCTAttachment(screenshot: app.screenshot())
        end.name = "End of version list"
        end.lifetime = .keepAlways
        add(end)
        XCUIRemote.shared.press(.up)
        waitUntil("Back must be available from the middle of a long list") {
            app.buttons["version-choice-extra-11"].hasFocus
        }
        XCUIRemote.shared.press(.menu)
        assertDismissed(app)
        expect(app, "player-back-cancelled", "true")
        expect(app, "player-back-preparing", "false")
        expect(app, "player-back-make-count", "0")
        expect(app, "player-back-load-count", "0")
    }

    func testUpNextHandsFocusToVersionsAndPlaysTheSelectedFile() {
        let app = launch(extra: ["--player-up-next-versions"])
        defer { app.terminate() }
        let next = app.buttons["player-up-next"]
        waitUntil("Up Next must receive native focus") { next.exists && next.hasFocus }
        XCUIRemote.shared.press(.select)
        let high = app.buttons["version-choice-high"]
        let low = app.buttons["version-choice-low"]
        waitUntil("The first server version must receive focus without a directional press") { high.exists && high.hasFocus }
        XCUIRemote.shared.press(.down)
        waitUntil("Down must stay inside the version choices") { low.exists && low.hasFocus }
        XCUIRemote.shared.press(.select)
        expect(app, "player-back-selected-version", "low")
        expect(app, "player-back-make-count", "2")
        waitForLoadedSurface(app)
    }

    func testPlaylistMovieCardReturnsFromVersionChoiceAndPlaysSelectedFile() {
        let app = launch(extra: ["--player-up-next-versions", "--playlist-up-next"])
        defer { app.terminate() }
        let card = app.buttons["player-up-next"]
        waitUntil("The next movie must receive focus") { card.exists && card.hasFocus }
        XCUIRemote.shared.press(.select)
        let high = app.buttons["version-choice-high"]
        waitUntil("The version picker owns focus") { high.exists && high.hasFocus }
        XCUIRemote.shared.press(.menu)
        waitUntil("Back keeps the current playlist slot") { !high.exists && card.exists && card.hasFocus }
        expect(app, "player-back-stop-count", "0")
        XCUIRemote.shared.press(.select)
        waitUntil("The same movie can be selected again") { high.exists && high.hasFocus }
        XCUIRemote.shared.press(.select)
        expect(app, "player-back-selected-version", "high")
        expect(app, "player-back-make-count", "2")
        waitForLoadedSurface(app)
        XCTAssertFalse(card.exists)
    }

    func testLateUpNextNeverFlashesSkipCreditsAndSelectOpensVersions() {
        let signal = "com.thatcube.Plozz.up-next.neighbor.\(UUID().uuidString)"
        let app = launch(extra: ["--player-up-next-versions", "--up-next-with-preview"],
                         environment: ["PLOZZ_UP_NEXT_NEIGHBOR_NOTIFICATION": signal])
        defer { app.terminate() }
        let card = app.buttons["player-up-next"]
        let skip = app.buttons["Skip Credits"]
        let deadline = app.staticTexts["player-marker-deadline"]
        waitUntil("The player has processed the credits marker") { deadline.exists && deadline.label != "none" }
        XCTAssertFalse(skip.exists)
        XCTAssertFalse(card.exists)
        XCTAssertEqual(notify_post(signal), UInt32(NOTIFY_STATUS_OK))
        waitUntil("Up Next must receive focus without a directional press") { card.exists && card.hasFocus && !skip.exists }
        XCUIRemote.shared.press(.select)
        let version = app.buttons["version-choice-high"]
        waitUntil("Select must open the next episode's versions") { version.exists && version.hasFocus }
        XCUIRemote.shared.press(.menu)
        waitUntil("Cancelling must restore only Up Next") { card.exists && card.hasFocus && !skip.exists }
        XCUIRemote.shared.press(.menu)
        waitUntil("Dismissing Up Next still allows skipping to the preview") { !card.exists && skip.exists && skip.hasFocus }
        XCUIRemote.shared.press(.select)
        waitUntil("Skipping must stay in the same episode") { !skip.exists && !card.exists }
        expect(app, "player-back-make-count", "1")
        XCTAssertFalse(version.exists)
    }

    func testEpisodeEndingUnderUpNextHandsFocusToVersions() {
        let signal = "com.thatcube.Plozz.up-next.end.\(UUID().uuidString)"
        let app = launch(extra: ["--player-up-next-versions", "--player-up-next-ends", "--up-next-with-preview"],
                         environment: ["PLOZZ_UP_NEXT_END_NOTIFICATION": signal])
        defer { app.terminate() }
        let next = app.buttons["player-up-next"]
        waitUntil("Up Next must receive native focus") { next.exists && next.hasFocus }
        XCTAssertFalse(app.buttons["Skip Credits"].exists)
        XCTAssertEqual(notify_post(signal), UInt32(NOTIFY_STATUS_OK))
        let high = app.buttons["version-choice-high"]
        waitUntil("Autoplay at the end must move focus from Up Next to the versions") { high.exists && high.hasFocus }
        XCUIRemote.shared.press(.down)
        let low = app.buttons["version-choice-low"]
        waitUntil("Down must stay inside the version choices") { low.exists && low.hasFocus }
        XCUIRemote.shared.press(.select)
        expect(app, "player-back-selected-version", "low")
        waitForLoadedSurface(app)
    }

    func testBackFromUpNextVersionsReturnsToTheCurrentPlayer() {
        let app = launch(extra: ["--player-up-next-versions", "--remember-720p"])
        defer { app.terminate() }
        let next = app.buttons["player-up-next"]
        waitUntil("Up Next must receive native focus") { next.exists && next.hasFocus }
        XCUIRemote.shared.press(.select)
        let version = app.buttons["version-choice-high"]
        waitUntil("Focus starts at the top even when the second row is remembered") { version.exists && version.hasFocus }
        XCUIRemote.shared.press(.down)
        waitUntil("The remembered version remains reachable") { app.buttons["version-choice-low"].hasFocus }
        XCUIRemote.shared.press(.menu)
        waitUntil("Back must return focus to Up Next without dismissing playback") {
            !version.exists && next.exists && next.hasFocus
        }
        expect(app, "player-back-make-count", "1")
        expect(app, "player-back-stop-count", "0")
        XCUIRemote.shared.press(.select)
        waitUntil("The same episode's picker can be reopened") { version.exists && version.hasFocus }
    }

    func testFirstUpNextVersionChoiceHandsFocusFromIntroductionToVersions() {
        let app = launch(extra: ["--player-up-next-versions", "--first-version-choice"])
        defer { app.terminate() }
        let next = app.buttons["player-up-next"]
        waitUntil("Up Next must receive native focus") { next.exists && next.hasFocus }
        XCUIRemote.shared.press(.select)
        let ask = app.buttons["version-choice-ask"]
        waitUntil("Ask every time must receive initial focus") { ask.exists && ask.hasFocus }
        let title = app.staticTexts["How should versions be selected?"]
        let info = app.buttons["automatic-version-information"]
        XCTAssertGreaterThanOrEqual(info.frame.minX, title.frame.maxX)
        XCTAssertEqual(info.frame.midY, title.frame.midY, accuracy: 2)
        XCUIRemote.shared.press(.up)
        waitUntil("Up from the first choice must reach Info") { info.hasFocus }
        XCUIRemote.shared.press(.select)
        let help = app.alerts["How automatic selection works"]
        XCTAssertTrue(help.waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(help.waitForNonExistence(timeout: 5))
        if info.hasFocus { XCUIRemote.shared.press(.down) }
        waitUntil("Reading help must leave the choices usable") { ask.hasFocus }
        XCUIRemote.shared.press(.select)
        let version = app.buttons["version-choice-high"]
        waitUntil("Choosing Ask must move focus to the first file") { version.exists && version.hasFocus }
    }

    func testRateLimitedVersionLookupRetriesWithoutClosingPlayer() {
        let app = launch(extra: ["--player-rate-limited"])
        defer { app.terminate() }
        let alert = app.alerts.firstMatch
        let retry = alert.buttons.matching(identifier: "Try Again").firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.buttons.matching(identifier: "Close player").firstMatch.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Rate-limited version lookup"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let focusedRetry = alert.buttons.matching(NSPredicate(format: "label == %@ AND hasFocus == true", "Try Again")).firstMatch
        if !focusedRetry.exists { XCUIRemote.shared.press(.up) }
        XCTAssertTrue(focusedRetry.exists)
        XCUIRemote.shared.press(.select)
        waitForLoadedSurface(app)
        expect(app, "player-back-load-count", "1")
        XCTAssertFalse(app.staticTexts["player-back-dismissed"].exists)
    }

    private func launch(extra: [String] = [], environment: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--player-presentation-back-fixture"] + extra
        app.launchEnvironment.merge(environment) { _, new in new }
        app.launch()
        return app
    }

    private func waitForLoadedSurface(_ app: XCUIApplication) {
        expect(app, "player-back-phase", "ready")
        expect(app, "player-back-surface-focus", "true")
    }

    private func assertDismissed(_ app: XCUIApplication) {
        XCTAssertTrue(
            app.staticTexts["player-back-dismissed"].waitForExistence(timeout: 10),
            "Menu must dismiss the actual PlayerPresentation cover."
        )
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func expect(_ app: XCUIApplication, _ identifier: String, _ value: String) {
        waitUntil("\(identifier) should become \(value)") {
            let element = app.staticTexts[identifier]
            return element.exists && element.label == value
        }
    }

    private func waitUntil(_ message: String, _ condition: @escaping () -> Bool) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in condition() }, object: nil
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: 10), .completed, message
        )
    }
}

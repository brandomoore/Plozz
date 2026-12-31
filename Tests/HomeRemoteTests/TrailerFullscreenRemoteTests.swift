import XCTest

@MainActor
final class TrailerFullscreenRemoteTests: XCTestCase {
    func testFailedTrailerUsesArtworkDwellInsteadOfTrailerDuration() {
        continueAfterFailure = false
        let app = launch(style: "--pinned-home", extraArguments: ["--hero-trailer-failure"])
        defer { app.terminate() }
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 30))
        let initialLabel = hero.label
        XCTAssertEqual(XCTWaiter.wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                hero.exists && hero.label != initialLabel
            }, object: nil)
        ], timeout: 20), .completed, "An unplayable 140-second trailer must not hold its artwork for 140 seconds.")
    }

    func testUpOpensPinnedHomeTrailerAndBackRestoresHeroFocus() {
        checkHome(style: "--pinned-home", opensPlayer: true)
    }

    func testUpKeepsTopBarNavigationInsteadOfOpeningHomeTrailer() {
        checkHome(style: "--top-bar-home", opensPlayer: false)
    }

    func testUpKeepsNativeSidebarNavigationInsteadOfOpeningHomeTrailer() {
        checkHome(style: "--native-sidebar-home", opensPlayer: false)
    }

    private func checkHome(style: String, opensPlayer: Bool) {
        continueAfterFailure = false
        let app = launch(style: style)
        defer { app.terminate() }
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 30))
        if !hero.hasFocus { XCUIRemote.shared.press(style == "--top-bar-home" ? .down : .right) }
        wait { hero.hasFocus }
        wait { app.staticTexts["hero-trailer-state"].label == "playing" }
        let originalLabel = hero.label
        XCUIRemote.shared.press(.up)
        let player = app.otherElements["trailer-fullscreen-player"]
        if opensPlayer {
            for round in 0..<3 {
                if round > 0 { XCUIRemote.shared.press(.up) }
                XCTAssertTrue(player.waitForExistence(timeout: 8), app.debugDescription)
                wait { self.hasVisibleTransport(in: app) }
                XCUIRemote.shared.press(.playPause)
                XCUIRemote.shared.press(.right)
                XCUIRemote.shared.press(.left)
                hideTransportAndReturn(in: app, player: player)
                wait { !player.exists && hero.hasFocus }
                XCTAssertEqual(hero.label, originalLabel)
            }
        } else {
            if style == "--native-sidebar-home", hero.hasFocus {
                XCUIRemote.shared.press(.left)
            }
            wait { !hero.hasFocus }
            XCTAssertFalse(player.exists)
        }
    }

    func testDetailUpOpensTrailerAndShowsTheDelayedHint() {
        continueAfterFailure = false
        let app = launch(style: "--top-bar-home")
        defer { app.terminate() }
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 30))
        if !hero.hasFocus { XCUIRemote.shared.press(.down) }
        wait { hero.hasFocus }
        XCUIRemote.shared.press(.right)
        XCUIRemote.shared.press(.select)
        let play = app.buttons["detail-hero-play"]
        XCTAssertTrue(play.waitForExistence(timeout: 15), app.debugDescription)
        wait { play.hasFocus }
        XCTAssertTrue(app.staticTexts["Up for playback controls"].waitForExistence(timeout: 12))
        capture(app, name: "Detail trailer playback hint")
        XCUIRemote.shared.press(.up)
        let player = app.otherElements["trailer-fullscreen-player"]
        XCTAssertTrue(player.waitForExistence(timeout: 8), app.debugDescription)
        wait { self.hasVisibleTransport(in: app) }
        capture(app, name: "Plozz full-screen trailer controls")
        hideTransportAndReturn(in: app, player: player)
        wait { !player.exists && play.hasFocus }
    }

    func testTrailerButtonReusesTheActiveTrailerPlayer() {
        checkTrailerButton(ambient: true)
    }

    func testTrailerButtonKeepsItsRegularRouteWithoutAmbientPlayback() {
        checkTrailerButton(ambient: false)
    }

    private func checkTrailerButton(ambient: Bool) {
        continueAfterFailure = false
        let app = launch(style: "--top-bar-home", delay: "10", extraArguments:
            ["--continue-watching-action-probe"] + (ambient ? ["--software-hero-trailer"] : ["--ambient-trailers-off"])
        )
        defer { app.terminate() }
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 30))
        if !hero.hasFocus { XCUIRemote.shared.press(.down) }
        wait { hero.hasFocus }
        if ambient { wait { app.staticTexts["hero-trailer-state"].label == "playing" } }
        XCUIRemote.shared.press(.right)
        XCUIRemote.shared.press(.select)
        let play = app.buttons["detail-hero-play"]
        XCTAssertTrue(play.waitForExistence(timeout: 15))
        wait { play.hasFocus }
        let trailer = app.buttons["detail-hero-trailer"]
        XCTAssertTrue(trailer.waitForExistence(timeout: 10))
        XCUIRemote.shared.press(.right)
        wait { trailer.hasFocus }
        XCUIRemote.shared.press(.select)
        let player = app.otherElements["trailer-fullscreen-player"]
        if ambient {
            XCTAssertTrue(player.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(hasVisibleTransport(in: app))
            XCUIRemote.shared.press(.up)
            wait { self.hasVisibleTransport(in: app) }
            XCUIRemote.shared.press(.menu) // Leave the track row.
            wait { !app.buttons.matching(NSPredicate(format: "hasFocus == true AND identifier BEGINSWITH 'player-control-'")).firstMatch.exists }
            hideTransportAndReturn(in: app, player: player)
            XCTAssertEqual(XCTWaiter.wait(for: [
                XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    !player.exists && trailer.hasFocus
                }, object: nil)
            ], timeout: 10), .completed, app.debugDescription)
            XCTAssertTrue(app.staticTexts["home-playback-probe"].label.hasPrefix("0:"))
        } else {
            wait { app.staticTexts["home-playback-probe"].label.hasPrefix("1:trailer-") }
            XCTAssertFalse(player.exists)
        }
    }

    private func hideTransportAndReturn(in app: XCUIApplication, player: XCUIElement) {
        XCUIRemote.shared.press(.menu)
        wait { player.exists && !self.hasVisibleTransport(in: app) }
        XCUIRemote.shared.press(.menu)
    }

    private func hasVisibleTransport(in app: XCUIApplication) -> Bool {
        // The timeline stays mounted when hidden. Check the white title over the left video bars.
        guard let image = app.screenshot().image.cgImage,
              let region = image.cropping(to: CGRect(
                x: 0, y: image.height * 2 / 3, width: image.width / 4, height: image.height / 3
              )) else {
            XCTFail("Could not read the trailer frame.")
            return false
        }
        var pixels = [UInt8](repeating: 0, count: region.width * region.height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: region.width, height: region.height, bitsPerComponent: 8,
                bytesPerRow: region.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return XCTFail("Could not sample the trailer frame.") }
            context.draw(region, in: CGRect(x: 0, y: 0, width: region.width, height: region.height))
        }
        return stride(from: 0, to: pixels.count, by: 4).lazy.filter {
            pixels[$0] > 220 && pixels[$0 + 1] > 220 && pixels[$0 + 2] > 220
        }.prefix(100).count == 100
    }

    private func launch(style: String, delay: String = "0", extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", style, "--hero-showcase-home",
            "--cached-home-hero", "--home-performance-fixture", "--hero-trailer-controls"
        ] + extraArguments
        app.launchEnvironment["PLOZZ_TEST_CONTROLS_DELAY"] = delay
        app.launch()
        return app
    }

    private func wait(_ condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(XCTWaiter.wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        ], timeout: 10), .completed, file: file, line: line)
    }

    private func capture(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

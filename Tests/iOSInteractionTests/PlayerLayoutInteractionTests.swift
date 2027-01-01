import UIKit
import XCTest

@MainActor
final class PlayerLayoutInteractionTests: XCTestCase {
    func testAirPlayTapKeepsPlayerControlsPastAutoHide() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        app.launchEnvironment["PLOZZ_TEST_CONTROLS_DELAY"] = "1"
        for live in [false, true] {
            app.launchArguments = ["--player-layout-fixture", "--airplay", "-AppleLanguages", "(en)"]
                + (live ? ["--live-presentation-row"] : ["--playing"])
            app.launch()
            if live {
                app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.3)).tap()
            } else {
                app.buttons["Show controls"].tap()
            }
            let close = app.buttons[live ? "live-channel-close" : "Close player"]
            let airPlay = app.buttons["AirPlay"]
            XCTAssertTrue(airPlay.waitForExistence(timeout: 3))
            XCTAssertTrue(close.exists)
            airPlay.tap()
            XCTAssertFalse(close.waitForNonExistence(timeout: 6))
            XCTAssertTrue(airPlay.exists)
            XCTAssertTrue(app.buttons[live ? "live-channel-play-pause" : "Pause"].exists)
            let timeline = live ? "live-channel-timeline" : "player-timeline"
            XCTAssertTrue(app.descendants(matching: .any)[timeline].firstMatch.exists)
            app.terminate()
        }
    }

    private func playbackOptions(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "identifier IN %@", ["player-playback-options", "player-settings"]
        )).firstMatch
    }

    func testClassicTabletopUsesTileInsetAndCentersTransportBetweenRows() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        var headerPositions: [CGFloat] = []
        for classic in [true, false] {
            app.launchArguments = ["--player-layout-fixture", "--tabletop-menu", "--populated-player",
                                   "-AppleLanguages", "(en)"]
            if classic { app.launchArguments.append("--tabletop-original-controls") }
            app.launch()
            let close = app.buttons["Close player"]
            XCTAssertTrue(close.waitForExistence(timeout: 10))
            headerPositions.append(close.frame.minY)
            if classic {
                let options = playbackOptions(in: app)
                let center = (close.frame.maxY + options.frame.minY) / 2
                for label in ["Jump back", "Play", "Jump forward"] {
                    XCTAssertEqual(app.buttons[label].frame.midY, center, accuracy: 2)
                }
            }
            app.terminate()
        }
        XCTAssertEqual(headerPositions[0], headerPositions[1], accuracy: 1)
    }

    func testTabletopScrubbingKeepsBothRowsAndExpandsAroundTheFinger() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        app.launchArguments = ["--player-layout-fixture", "--populated-player", "--tabletop-menu",
                               "--scrubbing", "-AppleLanguages", "(en)"]
        app.launch()
        let scrubber = app.descendants(matching: .any)["player-timeline-scrubber"].firstMatch
        XCTAssertTrue(scrubber.waitForExistence(timeout: 10))
        let play = app.buttons["Play"]
        let info = app.buttons["Info"]
        let center = scrubber.frame.midY
        let upper = play.frame
        let lower = info.frame
        XCTAssertGreaterThanOrEqual(lower.height, 44)
        scrubber.coordinate(withNormalizedOffset: .init(dx: 0.4, dy: 0.5)).press(
            forDuration: 0.2, thenDragTo: scrubber.coordinate(withNormalizedOffset: .init(dx: 0.7, dy: 0.5))
        )
        XCTAssertEqual(scrubber.frame.midY, center, accuracy: 1)
        XCTAssertGreaterThan(play.frame.maxY, upper.maxY)
        XCTAssertLessThan(info.frame.minY, lower.minY)
        XCTAssertGreaterThanOrEqual(app.frame.maxY - info.frame.maxY, 44)
        info.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 1))
            .withOffset(.init(dx: 0, dy: 22)).tap()
        XCTAssertTrue(play.waitForNonExistence(timeout: 3))
    }

    func testLandscapePlayerPanelsKeepTheSameHeight() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        app.launchArguments = ["--player-layout-fixture", "--all-player-tabs", "--capture-player-landscape",
                               "-AppleLanguages", "(en)"]
        app.launch()
        let info = app.buttons["player-tab-info"]
        XCTAssertTrue(info.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        info.tap()
        XCTAssertTrue(app.buttons["Restart"].waitForExistence(timeout: 3))
        let top = info.frame.minY
        let panel = app.otherElements["player-info-panel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 3))
        let infoFrame = panel.frame
        XCTAssertGreaterThan(infoFrame.height, 0)
        capture(app, name: "Landscape Info")
        let resume = app.otherElements.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "player-continue-watching-"
        )).firstMatch
        for (id, card) in [("chapters", app.buttons["player-chapter-1"]),
                           ("cast", app.buttons["player-cast-face-actor"]),
                           ("continue-watching", resume)] {
            let tab = app.buttons["player-tab-\(id)"]
            tab.tap()
            XCTAssertTrue(tab.isSelected)
            XCTAssertEqual(tab.frame.minY, top, accuracy: 1, id)
            XCTAssertTrue(card.waitForExistence(timeout: 3), id)
            XCTAssertEqual(card.frame.minY, infoFrame.minY, accuracy: 1, id)
            XCTAssertEqual(card.frame.height, infoFrame.height, accuracy: 1, id)
            capture(app, name: "Landscape panel \(id)")
        }
    }

    func testTabletopTabsRiseAboveCardsAndReturnOnDismissal() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        app.launchArguments = ["--player-layout-fixture", "--populated-player", "--tabletop-menu", "--all-player-tabs",
                               "-AppleLanguages", "(en)"]
        app.launch()
        let info = app.buttons["Info"]
        let cast = app.buttons["Cast"]
        let play = app.buttons["Play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        let anchors = [app.buttons["Close player"], playbackOptions(in: app), info, cast]
        let frames = anchors.map(\.frame)
        let original = play.frame
        let tabs = ["info", "chapters", "cast", "episodes", "playlist", "continue-watching"].map {
            app.buttons["player-tab-\($0)"]
        }
        for tab in tabs {
            XCTAssertTrue(tab.exists)
            if app.frame.width >= 669 {
                XCTAssertTrue(tab.isHittable, tab.identifier)
                XCTAssertLessThanOrEqual(tab.frame.maxX, app.frame.maxX)
            }
        }
        info.tap()
        let timeline = app.descendants(matching: .any)["player-timeline-scrubber"].firstMatch
        XCTAssertTrue(play.waitForNonExistence(timeout: 3))
        XCTAssertFalse(timeline.exists)
        for id in ["tabletop-brightness", "tabletop-volume"] {
            XCTAssertFalse(app.descendants(matching: .any)[id].firstMatch.exists)
        }
        let raised = anchors.map(\.frame)
        XCTAssertEqual(raised.prefix(2), frames.prefix(2))
        XCTAssertLessThan(info.frame.minY, frames[2].minY)
        let panel = app.otherElements["player-info-panel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 3))
        XCTAssertGreaterThan(info.frame.minY, frames[0].maxY + 8)
        XCTAssertEqual(panel.frame.minY, info.frame.maxY + 12, accuracy: 1)
        XCTAssertEqual(panel.frame.maxY, frames[2].maxY, accuracy: 1)
        XCTAssertEqual(cast.frame.minY, info.frame.minY, accuracy: 1)
        let stats = app.buttons["Playback Info"]
        XCTAssertTrue(stats.isHittable)
        XCTAssertLessThan(stats.frame.maxY, frames[2].maxY)
        cast.tap()
        let face = app.buttons["player-cast-face-actor"]
        XCTAssertTrue(face.waitForExistence(timeout: 3))
        XCTAssertGreaterThan(face.frame.minY, cast.frame.maxY)
        XCTAssertEqual(anchors.map(\.frame), raised)
        XCTAssertFalse(play.exists)
        cast.tap()
        XCTAssertTrue(play.wait(for: \.frame, toEqual: original, timeout: 3))
        XCTAssertEqual(anchors.map(\.frame), frames)
        info.tap()
        XCTAssertTrue(info.wait(for: \.frame, toEqual: raised[2], timeout: 3))
        info.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 1))
            .withOffset(.init(dx: 0, dy: frames[2].maxY - raised[2].maxY + 22)).tap()
        XCTAssertTrue(play.wait(for: \.frame, toEqual: original, timeout: 3))
        XCTAssertEqual(anchors.map(\.frame), frames)
    }

    func testTabletopMoreMenuKeepsThePlaybackRowInPlace() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        app.launchArguments = [
            "--player-layout-fixture", "--populated-player", "--tabletop-menu",
            "--capture-player-landscape", "-AppleLanguages", "(en)"
        ]
        app.launch()
        let brightness = app.descendants(matching: .any)["tabletop-brightness"].firstMatch
        XCTAssertTrue(app.buttons["Close player"].waitForExistence(timeout: 10))
        XCTAssertTrue(brightness.waitForExistence(timeout: 5))
        let volume = app.descendants(matching: .any)["tabletop-volume"].firstMatch
        let row = [brightness, app.buttons["Jump back"], app.buttons["Jump forward"], volume]
        let frames = row.map(\.frame)
        XCTAssertTrue(frames.allSatisfy { !$0.isEmpty })
        brightness.tap()
        XCTAssertTrue(brightness.isSelected)
        XCTAssertEqual(row.map(\.frame), frames)
        playbackOptions(in: app).tap()
        XCTAssertTrue(app.buttons["Zoom"].waitForExistence(timeout: 5))
        XCTAssertEqual(row.map(\.frame), frames)
    }

    func testTabletopBrightnessSupportsContinuousAndTwoTouchAdjustment() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        app.launchArguments = ["--player-layout-fixture", "--tabletop-levels", "-AppleLanguages", "(en)"]
        app.launch()
        let brightness = app.descendants(matching: .any)["tabletop-brightness"].firstMatch
        let volume = app.descendants(matching: .any)["tabletop-volume"].firstMatch
        XCTAssertTrue(brightness.waitForExistence(timeout: 10))
        for tile in [brightness, volume] {
            XCTAssertTrue(try XCTUnwrap(tile.value as? String).contains("%"))
            XCTAssertFalse(tile.isSelected)
        }
        XCTAssertLessThan(brightness.frame.maxX, volume.frame.minX)
        let originalFrame = brightness.frame
        XCTAssertEqual(originalFrame.height, 160, accuracy: 1)
        XCTAssertEqual(volume.frame.height, originalFrame.height, accuracy: 1)
        func point(_ y: CGFloat) -> XCUICoordinate {
            brightness.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y))
        }
        point(0.5).press(forDuration: 0.1, thenDragTo: point(-0.6))
        XCTAssertEqual(brightness.frame, originalFrame)
        XCTAssertEqual(brightness.value as? String, "100%")
        XCTAssertTrue(brightness.isSelected)
        XCTAssertTrue(brightness.wait(for: \.isSelected, toEqual: false, timeout: 5))
        XCTAssertEqual(brightness.value as? String, "100%")
        brightness.tap()
        XCTAssertTrue(brightness.isSelected)
        XCTAssertEqual(brightness.frame, originalFrame)
        XCTAssertNotNil(brightness.value as? String)
        point(0.25).press(forDuration: 0.1, thenDragTo: point(0.75))
        let percent = try XCTUnwrap(brightness.value as? String)
        XCTAssertEqual(brightness.frame, originalFrame)
        XCTAssertEqual(try XCTUnwrap(Int(percent.filter(\.isNumber))), 25, accuracy: 2)
        let volumeFrame = volume.frame
        volume.tap()
        XCTAssertTrue(volume.isSelected || app.staticTexts["Volume unavailable"].exists)
        XCTAssertEqual(volume.frame, volumeFrame)
        XCTAssertEqual(brightness.frame, originalFrame)
    }

    func testVolumeBoostStaysOpenAndChecksOnlyAppliedLevels() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        app.launchArguments = ["--player-layout-fixture", "--live-player", "--populated-player", "--boost-menu",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            app.launch()
            XCTAssertTrue(app.buttons["live-channel-close"].waitForExistence(timeout: 10))
            func openBoost() {
                let separate = app.frame.width > app.frame.height
                let opener = app.buttons[separate ? "live-channel-audio" : "live-channel-playback-options"]
                XCTAssertTrue(opener.waitForExistence(timeout: 5))
                opener.tap()
                if !separate { app.buttons["Audio"].tap() }
                app.buttons["Volume Boost"].tap()
            }
            openBoost()
            let off = app.buttons["Off"]
            XCTAssertTrue(off.wait(for: \.isSelected, toEqual: true, timeout: 5))
            app.buttons["25%"].tap()
            XCTAssertTrue(off.isSelected)
            XCTAssertFalse(app.buttons["25%"].isSelected)
            for (choice, previous) in [("50%", "Off"), ("300%", "50%"), ("Off", "300%")] {
                app.buttons[choice].tap()
                XCTAssertTrue(app.buttons[choice].wait(for: \.isSelected, toEqual: true, timeout: 5))
                XCTAssertFalse(app.buttons[previous].isSelected)
            }
            if orientation.isLandscape {
                app.buttons["100%"].tap()
                let alert = app.alerts.firstMatch
                XCTAssertTrue(alert.waitForExistence(timeout: 5))
                alert.buttons["Use Volume Boost"].tap()
                XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
                XCTAssertTrue(off.waitForNonExistence(timeout: 5))
                openBoost()
                XCTAssertTrue(app.buttons["100%"].wait(for: \.isSelected, toEqual: true, timeout: 5))
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
                XCTAssertTrue(off.waitForNonExistence(timeout: 5))
            }
            app.terminate()
        }
    }

    func testCircadianPictureChangesWhileWarmthAndDimnessChoicesStayOpen() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--player-layout-fixture", "--playback-menu", "--white-video",
                               "--circadian-schedule", "--circadian-always-on",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let more = playbackOptions(in: app)
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        app.buttons["Circadian Mode"].tap()
        let picture = CGRect(x: 8, y: app.frame.midY, width: 6, height: 6)
        func pictureLevel() throws -> Double {
            try brightness(XCUIScreen.main.screenshot().image, in: picture, screen: app.frame)
        }
        for (title, first, second) in [("Warmth", "Toasty", "Roasting"), ("Dimness", "Low", "Dark")] {
            let submenu = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
            submenu.tap()
            let lighter = app.buttons[first]
            let darker = app.buttons[second]
            lighter.tap()
            XCTAssertTrue(lighter.wait(for: \.isSelected, toEqual: true, timeout: 5))
            let before = try pictureLevel()
            darker.tap()
            XCTAssertTrue(darker.wait(for: \.isSelected, toEqual: true, timeout: 5))
            XCTAssertFalse(lighter.isSelected)
            let after = try pictureLevel()
            XCTAssertLessThan(after, before - 0.01, "\(title) must affect the picture while its choices are open")
            lighter.tap()
            XCTAssertTrue(lighter.wait(for: \.isSelected, toEqual: true, timeout: 5))
            XCTAssertFalse(darker.isSelected)
            XCTAssertGreaterThan(try pictureLevel(), after + 0.01)
            submenu.tap()
        }
    }

    func testCircadianSelectionShowsSettingsOnlyWhenOnAndPreservesTheSchedule() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        app.launchArguments = ["--player-layout-fixture", "--populated-player", "--video",
                               "--capture-player-landscape", "--circadian-schedule",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        func captureSchedule(_ name: String) {
            capture(app, name: name)
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "\(name) hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        func row(_ title: String) -> XCUIElement {
            app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        }
        func openCircadian() {
            let more = app.buttons["player-settings"]
            XCTAssertTrue(more.waitForExistence(timeout: 10))
            more.tap()
            let circadian = row("Circadian Mode")
            XCTAssertTrue(circadian.waitForExistence(timeout: 5))
            circadian.tap()
        }
        openCircadian()
        let on = row("On")
        let off = row("Off")
        let schedule = row("Schedule")
        XCTAssertTrue(off.waitForExistence(timeout: 5))
        XCTAssertLessThan(on.frame.midY, off.frame.midY)
        XCTAssertFalse(schedule.exists)
        XCTAssertFalse(row("Warmth").exists)
        XCTAssertFalse(row("Dimness").exists)
        captureSchedule("Circadian Off selections")
        on.tap()
        XCTAssertTrue(schedule.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(schedule.frame.midY, off.frame.midY)
        captureSchedule("Circadian On with settings")
        let dimness = row("Dimness")
        if !dimness.isHittable {
            let origin = off.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.75))
            origin.press(forDuration: 0.05, thenDragTo: origin.withOffset(.init(dx: 0, dy: -app.frame.height * 0.42)))
        }
        XCTAssertTrue(dimness.isHittable)
        captureSchedule("Circadian settings list")
        if !schedule.isHittable {
            let origin = dimness.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
            origin.press(forDuration: 0.05, thenDragTo: origin.withOffset(.init(dx: 0, dy: app.frame.height * 0.3)))
        }
        XCTAssertTrue(schedule.label.contains("Auto"), schedule.label)
        schedule.tap()
        XCTAssertTrue(row("Location").waitForExistence(timeout: 5), app.debugDescription)
        captureSchedule("Automatic schedule in the player menu")
        row("Manual").tap()
        let start = row("Turns on")
        XCTAssertTrue(start.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(row("Turns off").isHittable)
        XCTAssertFalse(app.navigationBars["Schedule"].exists)
        captureSchedule("Manual schedule in the player menu")
        start.tap()
        let quarterHour = app.buttons["+15 min"].firstMatch
        XCTAssertTrue(quarterHour.waitForExistence(timeout: 5), app.debugDescription)
        quarterHour.tap()
        quarterHour.tap()
        XCTAssertTrue(start.label.contains("8:30"), start.label)
        captureSchedule("Adjusting the start time in the player menu")
        start.tap()
        let end = row("Turns off")
        XCTAssertTrue(end.waitForExistence(timeout: 5))
        end.tap()
        app.buttons["+1 min"].firstMatch.tap()
        XCTAssertTrue(end.label.contains("6:01"), end.label)
        captureSchedule("Adjusting the end time in the player menu")
        end.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(start.isHittable)
        XCTAssertTrue(end.isHittable)
        XCTAssertTrue(start.label.contains("8:30"), start.label)
        XCTAssertTrue(end.label.contains("6:01"), end.label)
        XCTAssertFalse(app.navigationBars["Schedule"].exists)
        captureSchedule("Updated manual schedule over video")
        app.coordinate(withNormalizedOffset: .init(dx: 0.05, dy: 0.5)).tap()
        openCircadian()
        off.tap()
        XCTAssertTrue(schedule.waitForNonExistence(timeout: 5))
        on.tap()
        XCTAssertTrue(schedule.waitForExistence(timeout: 5))
        XCTAssertTrue(schedule.label.contains("Manual"), schedule.label)
        XCTAssertTrue(schedule.label.contains("8:30"), schedule.label)
        XCTAssertTrue(schedule.label.contains("6:01"), schedule.label)
        captureSchedule("Saved manual schedule after re-enabling Circadian")
    }

    func testContinueWatchingArtworkAndPaddingSelectTheCard() {
        assertContinueWatchingCardTaps(options: [])
    }

    func testContinueWatchingBorderlessHiddenLabelsStillSelectTheCard() {
        assertContinueWatchingCardTaps(options: ["--cw-borderless", "--cw-hide-labels"])
    }

    private func assertContinueWatchingCardTaps(options: [String]) {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            for artwork in [[], ["--cw-thumbnail"], ["--cw-portrait-artwork"]] {
                XCUIDevice.shared.orientation = orientation
                app.launchArguments = ["--player-layout-fixture", "--continue-watching-player-fixture"] + options + artwork
                app.launch()
                wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    (app.frame.width > app.frame.height) == orientation.isLandscape
                }, object: nil)], timeout: 10)
                let tab = app.buttons["player-tab-continue-watching"]
                XCTAssertTrue(tab.waitForExistence(timeout: 10), app.debugDescription)
                tab.tap()
                let cards = app.otherElements.matching(NSPredicate(
                    format: "identifier BEGINSWITH %@", "player-continue-watching-"
                ))
                XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
                var selections = 0
                for (index, provider) in ["plex", "silo"].enumerated() {
                    let card = cards.element(boundBy: index)
                    XCTAssertTrue(card.isHittable, app.debugDescription)
                    let vertical = card.frame.width > card.frame.height * 3
                    let points: [CGVector] = vertical
                        ? [.init(dx: 0.08, dy: 0.5), .init(dx: 0.9, dy: 0.5)]
                        : [.init(dx: 0.5, dy: 0.25), .init(dx: 0.5, dy: 0.9), .init(dx: 0.02, dy: 0.5)]
                    for point in points {
                        card.coordinate(withNormalizedOffset: point).tap()
                        selections += 1
                        XCTAssertTrue(app.staticTexts["player-cw-selection"].wait(
                            for: \.label, toEqual: "\(provider)-continue:\(selections)", timeout: 3
                        ), "The card must own taps on its artwork and padding: \(orientation), \(artwork), \(options), \(point).")
                        XCTAssertTrue(card.exists, "A card tap must not fall through and dismiss the player controls.")
                    }
                }
                app.terminate()
            }
        }
    }

    func testChapterOpeningDoesNotFadeUntilARealScrollAndResetsOnReopen() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--player-layout-fixture", "--chapter-scroll-fixture"]
        app.launch()
        defer { app.terminate() }
        let tab = app.buttons["player-tab-chapters"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        for opening in 0..<2 {
            tab.tap()
            let panel = app.descendants(matching: .any)["player-chapters"].firstMatch
            let current = app.buttons["player-chapter-6"]
            XCTAssertTrue(current.waitForExistence(timeout: 5))
            wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                panel.exists && abs(current.frame.minY - panel.frame.minY) < 1
            }, object: nil)], timeout: 5)
            capture(app, name: "Chapter opening \(opening) at current chapter")
            let frame = panel.frame
            let originalY = current.frame.minY
            func band(_ offset: CGFloat) -> CGRect {
                CGRect(x: frame.maxX - 30, y: frame.minY + offset, width: 4, height: 2)
            }
            let initial = XCUIScreen.main.screenshot().image
            let backdrop = try brightness(initial, in: band(-6), screen: app.frame)
            let top = try brightness(initial, in: band(2), screen: app.frame)
            let interior = try brightness(initial, in: band(23), screen: app.frame)
            XCTAssertGreaterThan(backdrop - top, (backdrop - interior) * 0.85,
                                 "The current chapter must open fully opaque, including after reopening.")

            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: frame.midX, dy: frame.minY + 100))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(
                    CGVector(dx: frame.midX, dy: frame.minY + 80)
                ), withVelocity: .slow, thenHoldForDuration: 0.3)
            XCTAssertLessThan(current.frame.minY, originalY - 5, "Exercise a real scroll, not just a touch.")
            capture(app, name: "Chapter opening \(opening) after manual scroll")
            let scrolled = XCUIScreen.main.screenshot().image
            let edge = try brightness(scrolled, in: band(2), screen: app.frame)
            let middle = try brightness(scrolled, in: band(12), screen: app.frame)
            let inner = try brightness(scrolled, in: band(23), screen: app.frame)
            XCTAssertGreaterThan(edge, middle + 0.02)
            XCTAssertGreaterThan(middle, inner + 0.02, "A real scroll must enable the progressive top fade.")
            tab.tap()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        }
    }

    func testLiveHeaderKeepsIdentityAndTimelineStableAcrossPlaybackStates() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            for (hasProgram, scheduled) in [(true, false), (false, false), (false, true)] {
                app.launchArguments = ["--player-layout-fixture", "--live-player", "--cycle-live-phase", "--light"]
                if !hasProgram { app.launchArguments.append("--no-guide-program") }
                if scheduled { app.launchArguments.append("--scheduled-channel") }
                app.launch()
                let title = app.staticTexts["live-channel-program-title"]
                XCTAssertTrue(title.waitForExistence(timeout: 10))
                wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    (app.frame.width > app.frame.height) == orientation.isLandscape
                }, object: nil)], timeout: 10)
                let channel = app.staticTexts["live-channel-name"]
                XCTAssertEqual(channel.exists, hasProgram)
                XCTAssertEqual(title.label, hasProgram ? "Evening News" : "Sample Channel")
                let originalTitle = title.frame
                let originalChannel = hasProgram ? channel.frame : originalTitle
                let scrubber = app.descendants(matching: .any)["live-channel-timeline-scrubber"].firstMatch
                let originalTimeline = scrubber.frame
                let header = app.descendants(matching: .any)["live-channel-title-block"].firstMatch
                XCTAssertEqual(header.images.count, 0, "Artwork belongs in the panels, not the compact header.")
                XCTAssertEqual(originalTitle.minX, app.buttons["live-channel-info"].frame.minX, accuracy: 1)
                XCTAssertEqual(originalChannel.minX, originalTitle.minX, accuracy: 1)
                if hasProgram {
                    XCTAssertGreaterThanOrEqual(originalTitle.minY - originalChannel.maxY, 3)
                }
                let next = app.buttons["fixture-next-live-phase"]
                for index in 0...10 {
                    if index > 0 {
                        next.tap()
                        wait(for: [XCTNSPredicateExpectation(
                            predicate: NSPredicate(format: "value == %@", "\(index)"), object: next
                        )], timeout: 5)
                    }
                    let position = app.staticTexts["live-channel-position"]
                    let visible = index == 0 || index >= 8
                    XCTAssertEqual(position.exists, visible, "Position badge at playback phase \(index).")
                    if visible {
                        let delayed = index == 8 || index == 9
                        XCTAssertEqual(position.label, scheduled
                            ? (delayed ? "DELAYED" : "ON NOW")
                            : (delayed ? "BEHIND LIVE" : "LIVE"))
                        XCTAssertGreaterThan(position.frame.minX, (hasProgram ? channel : title).frame.maxX)
                    }
                    XCTAssertEqual(title.frame, originalTitle)
                    if hasProgram { XCTAssertEqual(channel.frame, originalChannel) }
                    XCTAssertEqual(scrubber.frame, originalTimeline)
                    for text in ["CONNECTING", "BUFFERING", "SEEKING", "RECONNECTING", "PAUSED", "PLAYBACK ERROR", "PLAYBACK ENDED"] {
                        XCTAssertFalse(header.staticTexts[text].exists)
                    }
                    if index == 0 || index == 1 || index == 8 {
                        capture(app, name: "Live header \(orientation) guide-\(hasProgram) scheduled-\(scheduled) phase-\(index)")
                    }
                }
                app.terminate()
            }
        }
    }

    func testLivePanelsKeepTabSeparationInPortrait() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--player-layout-fixture", "--live-player", "--light"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["live-channel-info"].waitForExistence(timeout: 10))
        for (tab, panel) in [
            ("live-channel-info", "live-channel-info-panel"),
            ("live-channel-on-now", "live-channel-on-now-other"),
            ("live-channel-guide", "live-channel-guide-panel")
        ] {
            let button = app.buttons[tab]
            button.tap()
            let card = app.descendants(matching: .any)[panel].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            XCTAssertGreaterThanOrEqual(card.frame.minY - button.frame.maxY, 11.5)
            XCTAssertGreaterThan(button.frame.minY, app.buttons["live-channel-close"].frame.maxY)
            capture(app, name: "Live portrait \(tab) separation")
        }
    }

    func testLiveAndVODUseMatchingNativeControlsAndEdgeSpacingAfterRotation() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            var reference: [CGRect] = []
            for live in [false, true] {
                app.launchArguments = ["--player-layout-fixture", "--light"]
                if live { app.launchArguments.append("--live-player") }
                app.launch()
                let close = app.buttons[live ? "live-channel-close" : "Close player"]
                XCTAssertTrue(close.waitForExistence(timeout: 10))
                let landscape = orientation.isLandscape
                wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    (app.frame.width > app.frame.height) == landscape
                        && (landscape ? close.frame.minY < 40 : close.frame.minX < 40)
                }, object: nil)], timeout: 10)
                let names = live
                    ? ["live-channel-previous", "live-channel-play-pause", "live-channel-next"]
                    : ["Jump back", "Play", "Jump forward"]
                let frames = names.map { app.buttons[$0].frame }
                let info = app.buttons[live ? "live-channel-info" : "Info"]
                XCTAssertTrue(info.exists)
                if live {
                    XCTAssertEqual(frames, Array(reference.prefix(3)))
                    XCTAssertEqual(close.frame, reference[3])
                    XCTAssertEqual(info.frame, reference[4])
                    let title = app.staticTexts["live-channel-program-title"].frame
                    for frame in frames { XCTAssertFalse(frame.intersects(title)) }
                    let scrubber = app.descendants(matching: .any)["live-channel-timeline-scrubber"].firstMatch
                    XCTAssertTrue(scrubber.exists)
                    XCTAssertGreaterThanOrEqual(scrubber.frame.height, 44)
                    let current = app.descendants(matching: .any)["live-timeline-current-time"].firstMatch.frame
                    let end = app.descendants(matching: .any)["live-timeline-end-time"].firstMatch.frame
                    XCTAssertEqual(current.midY, scrubber.frame.midY, accuracy: 1)
                    XCTAssertEqual(end.midY, scrubber.frame.midY, accuracy: 1)
                    XCTAssertEqual(scrubber.frame.minX - current.maxX, 4, accuracy: 1)
                    XCTAssertEqual(end.minX - scrubber.frame.maxX, 4, accuracy: 1)
                } else {
                    reference = frames + [close.frame, info.frame]
                }
                if app.frame.size == CGSize(width: 956, height: 440)
                    || app.frame.size == CGSize(width: 440, height: 956) {
                    XCTAssertEqual(close.frame.minY, landscape ? 24 : 62, accuracy: 1)
                    XCTAssertEqual(app.frame.maxY - info.frame.maxY, landscape ? 24 : 34, accuracy: 1)
                }
                capture(app, name: "\(live ? "Live" : "VOD") real \(landscape ? "landscape" : "portrait") geometry")
                attachMeasurements(["window \(app.frame)", "close \(close.frame)", "info \(info.frame)", "center \(frames)"])
                app.terminate()
            }
        }
    }

    func testLiveStartsHiddenAndAllowsOpeningAndUsingControlsAtAnyDelay() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        app.launchArguments = ["--player-layout-fixture", "--live-presentation-row", "--capture-player-landscape"]
        for delay in ["0", "0.25", "10"] {
            app.launchEnvironment["PLOZZ_TEST_CONTROLS_DELAY"] = delay
            app.launch()
            let transport = app.buttons["live-channel-play-pause"]
            XCTAssertTrue(app.buttons["fullscreen-row-probe"].waitForExistence(timeout: 10))
            XCTAssertFalse(transport.exists)
            app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.3)).tap()
            XCTAssertTrue(transport.waitForExistence(timeout: 3))
            app.buttons["fullscreen-row-probe"].tap()
            XCTAssertTrue(app.buttons["preview-row-probe"].waitForExistence(timeout: 3))
            app.terminate()
        }
    }

    func testCompactLivePresentationRowDropsFullscreenCameraClearance() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        app.launchArguments = ["--player-layout-fixture", "--live-presentation-row", "--capture-player-landscape"]
        app.launch()
        defer { app.terminate() }

        let fullscreen = app.buttons["fullscreen-row-probe"]
        XCTAssertTrue(fullscreen.waitForExistence(timeout: 10))
        let viewport = app.frame
        XCTAssertGreaterThan(viewport.width, viewport.height)
        let fullscreenFrame = fullscreen.frame
        let closeSlot: CGFloat = 44 + 12
        let fullscreenLeading = fullscreenFrame.minX - viewport.minX - closeSlot
        if viewport.size == CGSize(width: 678, height: 466) {
            XCTAssertEqual(fullscreenLeading, 84, accuracy: 1, "Clear the folded Duo's upper-left camera.")
        } else {
            XCTAssertGreaterThanOrEqual(fullscreenLeading, 21)
        }

        fullscreen.tap()
        let preview = app.buttons["preview-row-probe"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        let previewFrame = preview.frame
        attachMeasurements(["Fullscreen row: \(fullscreenFrame)", "Compact row: \(previewFrame)", "Window: \(viewport)"])
        XCTAssertEqual(previewFrame.minX - viewport.minX, closeSlot, accuracy: 1,
                       "The compact row must use preview-local spacing, even when it overlaps the camera corner.")
        XCTAssertEqual(previewFrame.minY, viewport.minY, accuracy: 1)
    }

    func testLevelMetersKeepEqualEdgeInsetsInBothLandscapeRotations() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        var previousInset: CGFloat?
        for mask in ["--capture-player-landscape", "--capture-player-landscape-left"] {
            app.launchArguments = ["--player-layout-fixture", "--player-level-meters", mask]
            app.launch()
            let meters = app.descendants(matching: .any).matching(identifier: "player-gesture-level-value")
            let brightness = meters.matching(NSPredicate(format: "label == %@", "Brightness")).firstMatch
            let volume = meters.matching(NSPredicate(format: "label == %@", "Volume")).firstMatch
            XCTAssertTrue(brightness.waitForExistence(timeout: 10))
            XCTAssertTrue(volume.waitForExistence(timeout: 5))
            let viewport = app.windows.firstMatch.frame
            XCTAssertGreaterThan(viewport.width, viewport.height)
            let left = brightness.frame.minX - viewport.minX
            let right = viewport.maxX - volume.frame.maxX
            XCTAssertEqual(left, right, accuracy: 1)
            if let previousInset { XCTAssertEqual(left, previousInset, accuracy: 1) }
            if viewport.size == CGSize(width: 678, height: 466) || viewport.size == CGSize(width: 951, height: 669) {
                XCTAssertEqual(left, 8, accuracy: 1)
            }
            previousInset = left
            attachMeasurements(["Window: \(viewport)", "Brightness: \(brightness.frame)", "Volume: \(volume.frame)"])
            app.terminate()
        }
    }

    func testOpeningInfoWithAMatchedSongKeepsTheVideoAndTabsInTheViewport() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        for mask in ["--capture-player-landscape", "--capture-player-landscape-left"] {
            app.launchArguments = ["--player-layout-fixture", "--matched-player-song", "--video", mask]
            app.launch()
            let info = app.buttons["Info"]
            XCTAssertTrue(info.waitForExistence(timeout: 10))
            let viewport = app.windows.firstMatch.frame
            let originalInfo = info.frame
            let video = app.descendants(matching: .any)["fixture-video-surface"].firstMatch
            XCTAssertTrue(video.exists)
            let originalVideo = video.frame
            XCTAssertEqual(originalVideo.width, viewport.width, accuracy: 1)
            XCTAssertEqual(originalVideo.height, viewport.height, accuracy: 1)
            let close = app.buttons["Close player"].frame
            let timeline = app.descendants(matching: .any)["player-timeline"].firstMatch.frame
            app.buttons["Recognize song"].tap()
            info.tap()
            let song = app.descendants(matching: .any)["player-song"].firstMatch
            XCTAssertTrue(song.waitForExistence(timeout: 5))
            attachMeasurements(["Window: \(viewport)", "Video: \(originalVideo) -> \(video.frame)",
                                "Info: \(originalInfo) -> \(info.frame)", "Song: \(song.frame)",
                                "Close: \(close)", "Timeline: \(timeline)"])
            XCTAssertEqual(video.frame, originalVideo)
            XCTAssertEqual(info.frame.minX, originalInfo.minX, accuracy: 1)
            XCTAssertTrue(viewport.contains(song.frame))
            for button in [info, song, app.buttons["Restart"], app.buttons["Playback Info"]] {
                XCTAssertTrue(button.isHittable, button.debugDescription)
            }
            XCTAssertLessThanOrEqual(app.buttons["Next Episode"].frame.maxX, song.frame.minX)
            if viewport.size == CGSize(width: 951, height: 669) {
                XCTAssertEqual(timeline.minX - viewport.minX, 21, accuracy: 1)
                XCTAssertEqual(viewport.maxX - timeline.maxX, 21, accuracy: 1)
            }
            info.tap()
            XCTAssertTrue(song.waitForNonExistence(timeout: 5))
            XCTAssertEqual(video.frame, originalVideo)
            XCTAssertEqual(info.frame.minX, originalInfo.minX, accuracy: 1)
            app.terminate()
        }
    }

    func testLandscapePlayerMarginsInBothRotations() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        for live in [false, true] {
            let close = app.buttons[live ? "live-channel-close" : "Close player"]
            let info = app.buttons[live ? "live-channel-info" : "Info"]
            let timeline = app.descendants(matching: .any)[live ? "live-channel-timeline" : "player-timeline"].firstMatch
            let options = app.buttons[live ? "live-channel-settings" : "player-settings"]
            for left in [false, true] {
                let mask = left ? "--capture-player-landscape-left" : "--capture-player-landscape"
                app.launchArguments = ["--player-layout-fixture", "--populated-player", "--video", mask] + (live ? ["--live-player"] : [])
                app.launch()
                XCTAssertTrue(close.waitForExistence(timeout: 10))
                wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height && options.exists && close.frame.minY < 40
                }, object: nil)], timeout: 10)
                if live {
                    let bar = app.descendants(matching: .any)["live-channel-timeline-scrubber"].firstMatch
                    bar.coordinate(withNormalizedOffset: .init(dx: 0.6, dy: 0.5)).press(
                        forDuration: 0.2, thenDragTo: bar.coordinate(withNormalizedOffset: .init(dx: 0.39, dy: 0.5))
                    )
                }
                if live { XCTAssertTrue(app.buttons["live-channel-go-live"].waitForExistence(timeout: 5)) }
                let prefix = live ? "live-channel" : "player"
                let audio = app.buttons["\(prefix)-audio"]
                let subtitles = app.buttons["\(prefix)-subtitles"]
                let rate = app.buttons["\(prefix)-playback-speed"]
                let row = live ? [app.buttons["live-channel-go-live"], subtitles, audio, options]
                    : [subtitles, audio, options]
                for (first, next) in zip(row, row.dropFirst()) {
                    XCTAssertTrue(first.isHittable && next.isHittable)
                    XCTAssertGreaterThanOrEqual(first.frame.width, 44)
                    XCTAssertGreaterThanOrEqual(next.frame.width, 44)
                    XCTAssertLessThanOrEqual(first.frame.maxX, next.frame.minX + 1)
                    XCTAssertEqual(first.frame.midY, next.frame.midY, accuracy: 1)
                }
                for button in [subtitles, audio, options] {
                    XCTAssertEqual(button.frame.size, close.frame.size)
                }
                XCTAssertEqual(audio.frame.minX - subtitles.frame.maxX, 12, accuracy: 1)
                XCTAssertEqual(options.frame.minX - audio.frame.maxX, 12, accuracy: 1)
                if !live && !left {
                    let image = uprightImage(XCUIScreen.main.screenshot().image, screen: app.frame)
                    for button in [subtitles, audio, app.buttons["AirPlay"]] {
                        let ink = try visibleBounds(image, in: button.frame.insetBy(dx: 5, dy: 5),
                                                    screen: app.frame, threshold: 200)
                        XCTAssertEqual(ink.height, 20, accuracy: 2, button.identifier)
                    }
                }
                XCTAssertFalse(rate.exists)
                let viewport = app.windows.firstMatch.frame
                let leading = timeline.frame.minX - viewport.minX
                let trailing = viewport.maxX - timeline.frame.maxX
                let elements = app.descendants(matching: .any)
                let timelinePrefix = live ? "live-timeline" : "player-timeline"
                let current = elements["\(timelinePrefix)-current-time"].firstMatch
                let end = elements["\(timelinePrefix)-end-time"].firstMatch
                let scrubber = elements[live ? "live-channel-timeline-scrubber" : "player-timeline-scrubber"].firstMatch
                XCTAssertEqual(current.frame.minX, timeline.frame.minX, accuracy: 1)
                XCTAssertEqual(end.frame.maxX, options.frame.maxX, accuracy: 1)
                XCTAssertEqual(end.frame.maxX, timeline.frame.maxX, accuracy: 1)
                for target in [current, scrubber, end] { XCTAssertGreaterThanOrEqual(target.frame.height, 44) }
                XCTAssertGreaterThanOrEqual(leading, 20.5)
                if viewport.size == CGSize(width: 678, height: 466) {
                    let corner = CGRect(x: left ? 594 : 0, y: left ? 384 : 0, width: 84, height: 82)
                    XCTAssertEqual(leading, 21, accuracy: 1)
                    XCTAssertEqual(trailing, 21, accuracy: 1)
                    XCTAssertEqual(end.frame.maxY, left ? corner.minY : 391, accuracy: 1)
                    XCTAssertTrue(end.frame.intersection(corner).isEmpty)
                    XCTAssertEqual(close.frame.minX, left ? 21 : 84, accuracy: 1)
                    XCTAssertEqual(info.frame.minX, 21, accuracy: 1)
                    XCTAssertEqual(viewport.maxX - options.frame.maxX, 21, accuracy: 1)
                    let title = live ? app.staticTexts["live-channel-program-title"] : app.staticTexts["Wayward"]
                    XCTAssertEqual(title.frame.minX, 21, accuracy: 1)
                    for button in app.buttons.allElementsBoundByIndex {
                        XCTAssertTrue(button.frame.intersection(corner).isEmpty, button.debugDescription)
                    }
                } else {
                    if viewport.size == CGSize(width: 956, height: 440) {
                        XCTAssertEqual(leading, 62, accuracy: 1)
                    } else if viewport.size == CGSize(width: 951, height: 669) {
                        XCTAssertEqual(leading, 21, accuracy: 1)
                    }
                    XCTAssertEqual(leading, trailing, accuracy: 1)
                    XCTAssertEqual(close.frame.minX, timeline.frame.minX, accuracy: 1)
                    XCTAssertEqual(info.frame.minX, timeline.frame.minX, accuracy: 1)
                    XCTAssertEqual(options.frame.maxX, timeline.frame.maxX, accuracy: 1)
                }
                for button in [close, info, options] { XCTAssertTrue(button.isHittable) }
                if !live {
                    let label = end.label
                    end.tap()
                    XCTAssertNotEqual(end.label, label, "The end label must still switch clock modes.")
                    XCTAssertEqual(end.frame.maxX, options.frame.maxX, accuracy: 1)
                }
                let state = "\(live ? "Live" : "Main") \(left ? "landscape-left" : "landscape-right")"
                attachMeasurements([state, "Margins: \(leading), \(trailing)", app.debugDescription])
                let top = options.frame.minY
                options.tap()
                let last = app.buttons[live ? "Zoom" : "Version"]
                XCTAssertTrue(last.waitForExistence(timeout: 3))
                XCTAssertLessThan(last.frame.maxY, top, "The open menu must not cover the transport row.")
                app.terminate()
            }
        }
    }

    func testRotatingMovieKeepsSpeedAndQualityInMore() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        app.launchArguments = ["--player-layout-fixture", "--populated-player", "--video"]
        if ProcessInfo.processInfo.environment["PLOZZ_CAPTURE_OPEN_MOVIE"] == "1" {
            app.launchArguments.append("--capture-open-movie")
            app.launchEnvironment["PLOZZ_SHOTS_NFS_HOST"] = "fixture.invalid"
            app.launchEnvironment["PLOZZ_SHOTS_HOLD_CONTROLS"] = "1"
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        let constrainScene = UIDevice.current.userInterfaceIdiom == .phone
        if constrainScene { app.launchArguments.append("--capture-player-landscape-left") }
        app.launch()
        let more = app.buttons["player-settings"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["player-playback-speed"].exists)
        func frame(_ name: String) throws {
            let image = uprightImage(XCUIScreen.main.screenshot().image, screen: app.frame)
            let attachment = XCTAttachment(data: try XCTUnwrap(image.pngData()), uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        try frame("Movie landscape closed")
        let top = more.frame.minY
        more.tap()
        let speed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Playback Speed'")).firstMatch
        XCTAssertTrue(speed.waitForExistence(timeout: 3))
        speed.tap()
        let preset = app.buttons["1.25×"]
        XCTAssertTrue(preset.waitForExistence(timeout: 3))
        try frame("Movie landscape Speed submenu")
        preset.tap()
        XCTAssertTrue(preset.waitForNonExistence(timeout: 3))
        more.tap()
        XCTAssertTrue(speed.waitForExistence(timeout: 3))
        XCTAssertTrue(speed.label.contains("1.25×"))
        let quality = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Quality'")).firstMatch
        XCTAssertTrue(quality.waitForExistence(timeout: 3))
        XCTAssertTrue(quality.label.contains("1080p · 8 Mbps"))
        XCTAssertLessThan(app.buttons["Version"].frame.maxY, top)
        try frame("Movie landscape open")
        quality.tap()
        let currentQuality = app.buttons["1080p · 8 Mbps"]
        XCTAssertTrue(currentQuality.waitForExistence(timeout: 3))
        XCTAssertTrue(currentQuality.isSelected)
        try frame("Movie landscape Quality submenu")
        let advanced = app.buttons["Advanced…"]
        if app.frame.height < 440, !advanced.isHittable {
            let start = app.buttons["480p · 1 Mbps"].coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(.init(dx: 0, dy: -110)))
        }
        XCTAssertTrue(advanced.wait(for: \.isHittable, toEqual: true, timeout: 3))
        advanced.tap()
        XCTAssertTrue(app.navigationBars["Streaming quality"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCUIDevice.shared.orientation = .portrait
        if constrainScene {
            app.terminate()
            app.launchArguments.removeAll { $0 == "--capture-player-landscape-left" }
            app.launch()
        }
        let portrait = app.buttons["player-playback-options"]
        XCTAssertTrue(portrait.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["player-playback-speed"].exists)
        XCTAssertFalse(app.buttons["player-audio"].exists || app.buttons["player-subtitles"].exists)
        portrait.tap()
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
    }

    func testLandscapePlayerCaptureFillsPhoneDisplay() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        app.launchArguments = ["--player-layout-fixture", "--capture-player-landscape", "--live-player"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["live-channel-play-pause"].waitForExistence(timeout: 10))
        let rotated = NSPredicate { _, _ in app.frame.width > app.frame.height }
        wait(for: [XCTNSPredicateExpectation(predicate: rotated, object: nil)], timeout: 10)

        let pixels = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let frame = app.frame
        let shortSide = CGFloat(min(pixels.width, pixels.height))
        let longSide = CGFloat(max(pixels.width, pixels.height))
        let expectedHeight = frame.width * shortSide / longSide
        XCTAssertEqual(frame.height, expectedHeight, accuracy: 1,
                       "The player window must fill the phone display. For Duo, build with the iOS 27.1 SDK or newer.")
    }

    func testLiveInlineTimelineSeeksWithinTheBarAndPreservesChannelActions() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        app.launchArguments = ["--player-layout-fixture", "--live-player", "--light"]
        app.launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let play = app.buttons["live-channel-play-pause"]
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        play.tap()
        XCTAssertEqual(play.label, "Play")
        play.tap()
        XCTAssertEqual(play.label, "Pause")
        let fixture = app.descendants(matching: .any)["live-player-layout-fixture"].firstMatch
        app.buttons["live-channel-next"].tap()
        XCTAssertTrue((fixture.value as? String)?.hasPrefix("channel:1,") == true)
        app.buttons["live-channel-previous"].tap()
        XCTAssertTrue((fixture.value as? String)?.hasPrefix("channel:0,") == true)
        let scrubber = app.descendants(matching: .any)["live-channel-timeline-scrubber"].firstMatch
        let original = scrubber.frame
        scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
            .press(forDuration: 0.2, thenDragTo: scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)))
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertEqual(scrubber.frame, original)
        let value = fixture.value as? String ?? ""
        let landing = Int(value.components(separatedBy: "behind:").last?.components(separatedBy: ",").first ?? "")
        XCTAssertEqual(Double(landing ?? -1), 3600 - 4500 * 0.25, accuracy: 20)
        XCTAssertTrue(value.hasSuffix("scrubs:1"))
        let jump = app.buttons["live-channel-go-live"]
        XCTAssertEqual(jump.label, "Jump to live")
        jump.tap()
        XCTAssertTrue((fixture.value as? String)?.contains("behind:0,") == true)
        XCTAssertFalse(jump.exists)
        let settings = app.buttons["live-channel-settings"]
        (settings.exists ? settings : app.buttons["live-channel-playback-options"]).tap()
        XCTAssertTrue(app.buttons["Zoom"].waitForExistence(timeout: 3))
    }

    func testNativeFullscreenPlayerEdgeReferenceAfterRotation() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments = ["--player-layout-fixture", "--native-avkit", "--light"]
        app.launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let fullscreen = app.buttons["Fullscreen Button"]
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        XCTAssertTrue(fullscreen.waitForExistence(timeout: 10))
        fullscreen.tap()
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                (app.frame.width > app.frame.height) == orientation.isLandscape
            }, object: nil)], timeout: 10)
            if !app.buttons["Play"].exists {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
            }
            XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5))
            if app.frame.size == CGSize(width: 956, height: 440)
                || app.frame.size == CGSize(width: 440, height: 956) {
                XCTAssertEqual(
                    app.buttons["Close Button"].frame.midY, orientation.isLandscape ? 46 : 84, accuracy: 1
                )
                XCTAssertEqual(
                    app.frame.maxY - app.sliders["Current position"].frame.midY - 22,
                    orientation.isLandscape ? 24 : 34, accuracy: 1
                )
            }
            capture(app, name: "Native AVKit fullscreen edge reference \(orientation.isLandscape ? "landscape" : "portrait")")
            attachMeasurements([app.debugDescription])
        }
    }

    func testLivePanelsUseNativeMediaGlassInBothAppearances() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        for appearance in ["light", "dark"] {
            for empty in [false, true] {
                app.launchArguments = ["--player-layout-fixture", "--live-player", "--\(appearance)"]
                if empty { app.launchArguments.append("--empty-on-now") }
                app.launch()
                XCTAssertTrue(app.buttons["live-channel-info"].waitForExistence(timeout: 10))
                for (tab, panel) in [
                    ("live-channel-info", "live-channel-info-panel"),
                    ("live-channel-on-now", empty ? "live-channel-on-now-empty" : "live-channel-on-now-other"),
                    ("live-channel-guide", "live-channel-guide-panel")
                ] {
                    app.buttons[tab].tap()
                    let card = app.descendants(matching: .any)[panel].firstMatch
                    XCTAssertTrue(card.waitForExistence(timeout: 5))
                    XCTAssertGreaterThanOrEqual(card.frame.minY - app.buttons[tab].frame.maxY, 11.5)
                    capture(app, name: "Live \(tab) \(appearance) \(empty ? "empty" : "populated")")
                    attachMeasurements(["\(tab): \(card.frame), window: \(app.frame)"])
                    XCTAssertLessThanOrEqual(card.frame.maxX, app.frame.maxX)
                    XCTAssertLessThanOrEqual(card.frame.maxY, app.frame.maxY)
                    let padding = CGRect(x: card.frame.maxX - 16, y: card.frame.midY - 10, width: 8, height: 20)
                    XCTAssertLessThan(
                        try brightness(XCUIScreen.main.screenshot().image, in: padding, screen: app.frame), 0.4,
                        "Live panels must not retain regular glass's pale backing over black video."
                    )
                    if tab == "live-channel-info" {
                        let action = app.buttons["live-channel-playback-info"]
                        XCTAssertTrue(action.isHittable)
                        let ink = try visibleBounds(
                            uprightImage(XCUIScreen.main.screenshot().image, screen: app.frame),
                            in: action.frame.insetBy(dx: 8, dy: 8), screen: app.frame, threshold: 200
                        )
                        XCTAssertGreaterThan(ink.width, 8, "Secondary actions need the main player's light foreground.")
                        XCTAssertGreaterThan(ink.height, 8)
                    } else if tab == "live-channel-guide" {
                        XCTAssertFalse(card.staticTexts["Evening News"].exists)
                        let heading = card.staticTexts["Channels"].firstMatch
                        XCTAssertTrue(heading.exists)
                        XCTAssertLessThan(heading.frame.minX - card.frame.minX, card.frame.width * 0.2)
                        let station = card.buttons.matching(
                            NSPredicate(format: "identifier BEGINSWITH %@", "live-tv-channel-channels-")
                        ).firstMatch
                        XCTAssertTrue(station.exists)
                        XCTAssertLessThanOrEqual(station.frame.height, 65, "Full-width phone guides keep compact rows.")
                        let ink = try visibleBounds(
                            uprightImage(XCUIScreen.main.screenshot().image, screen: app.frame),
                            in: heading.frame, screen: app.frame, threshold: 128
                        )
                        XCTAssertGreaterThan(ink.width, 30, "Guide headings need light ink over media glass.")
                        XCTAssertGreaterThan(ink.height, 8)
                    }
                }
                app.terminate()
            }
        }
    }

    func testPlaybackMenuKeepsNativeMediaContrastInBothAppearances() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        var levels: [Double] = []
        for appearance in ["light", "dark"] {
            for backdrop in ["black", "white", "video"] {
                XCUIDevice.shared.orientation = backdrop == "video" ? .landscapeLeft : .portrait
                app.launchArguments = ["--player-layout-fixture", "--playback-menu", "--\(appearance)"]
                if backdrop == "white" { app.launchArguments.append("--white-video") }
                if backdrop == "video" { app.launchArguments.append("--video") }
                app.launch()
                let landscape = app.frame.width > app.frame.height
                let options = app.buttons[landscape ? "player-settings" : "player-playback-options"]
                XCTAssertTrue(options.waitForExistence(timeout: 10))
                options.tap()
                XCTAssertTrue(app.buttons["Zoom"].waitForExistence(timeout: 5))
                let speed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Playback Speed'")).firstMatch
                if !landscape { XCTAssertTrue(app.buttons["Audio"].exists) }
                XCTAssertFalse(app.buttons["Playback Sync"].exists)
                capture(app, name: "Plozz native menu \(appearance) \(backdrop) video")
                if backdrop == "black" {
                    let image = XCUIScreen.main.screenshot().image
                    let interior = speed.frame.insetBy(dx: 12, dy: 6)
                    let level = try brightness(image, in: interior, screen: app.frame)
                    levels.append(level)
                    XCTAssertLessThan(level, 0.45, "The media menu must not become a white-tinted surface in Light mode.")
                    let ink = try visibleBounds(image, in: interior, screen: app.frame, threshold: 200)
                    XCTAssertGreaterThan(ink.width, 80, "The native menu's title must retain light ink.")
                    XCTAssertLessThan(ink.height, interior.height - 2, "Measure label ink, not a pale menu background.")
                }
                speed.tap()
                app.buttons["Custom…"].tap()
                XCTAssertTrue(app.navigationBars["Playback Speed"].waitForExistence(timeout: 5))
                app.buttons["Done"].tap()
                XCTAssertTrue(app.navigationBars["Playback Speed"].waitForNonExistence(timeout: 5))
                XCTAssertTrue(options.waitForExistence(timeout: 5))
                options.tap()
                XCTAssertTrue(app.buttons["Zoom"].waitForExistence(timeout: 5))
                app.terminate()
            }
        }
        XCTAssertEqual(levels[0], levels[1], accuracy: 0.08)
    }

    func testSubtitleAndAudioTimingRespectIndependentCapabilities() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        func openTracks(_ name: String, expectedSpeed: Bool? = nil) {
            let more = app.buttons["player-playback-options"]
            let direct = app.buttons["player-\(name.lowercased())"]
            if direct.exists {
                if let expectedSpeed {
                    XCTAssertEqual(app.buttons["player-playback-speed"].exists, expectedSpeed)
                }
                direct.tap()
            } else {
                more.tap()
                XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 5))
                if let expectedSpeed {
                    let speed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Playback Speed'"))
                    XCTAssertEqual(speed.firstMatch.exists, expectedSpeed)
                    XCTAssertFalse(app.buttons["Playback Sync"].exists)
                }
                app.buttons[name].tap()
            }
        }
        func openSubtitleSettings() {
            openTracks("Subtitles")
            app.buttons["Advanced…"].tap()
            XCTAssertTrue(app.navigationBars["Subtitles"].waitForExistence(timeout: 5))
        }
        for (subtitles, audio, speed) in [
            (true, false, true), (false, true, true), (true, true, true), (false, false, true), (true, true, false)
        ] {
            app.launchArguments = ["--player-layout-fixture", "--populated-player", "-AppleLanguages", "(en)"]
            if subtitles { app.launchArguments.append("--subtitle-delay") }
            if audio { app.launchArguments.append("--audio-delay") }
            if !speed { app.launchArguments.append("--no-playback-speed") }
            app.launch()
            XCTAssertTrue(app.buttons["Close player"].waitForExistence(timeout: 10))
            openSubtitleSettings()
            let slider = app.sliders["player-subtitle-delay"]
            XCTAssertEqual(slider.exists, subtitles)
            XCTAssertFalse(app.steppers["player-audio-delay"].exists)
            if subtitles {
                let original = try XCTUnwrap(slider.value as? String)
                slider.adjust(toNormalizedSliderPosition: 0.75)
                let adjusted = try XCTUnwrap(slider.value as? String)
                XCTAssertNotEqual(adjusted, original)
                app.buttons["Done"].tap()
                openSubtitleSettings()
                XCTAssertEqual(slider.value as? String, adjusted)
            }
            app.buttons["Done"].tap()
            openTracks("Audio", expectedSpeed: speed)
            let sync = app.buttons["Audio Sync…"]
            let track = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'English'")).firstMatch
            XCTAssertTrue(track.waitForExistence(timeout: 5))
            XCTAssertEqual(sync.exists, audio)
            if audio {
                sync.tap()
                XCTAssertTrue(app.steppers["player-audio-delay"].waitForExistence(timeout: 5))
                XCTAssertFalse(slider.exists)
            }
            app.terminate()
        }
    }

    func testBackgroundingCancelsScrubPresentation() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        XCUIDevice.shared.orientation = .portrait
        defer { app.terminate() }
        for playing in [false, true] {
            app.launchArguments = ["--player-layout-fixture", "--scrubbing"]
            if playing { app.launchArguments.append("--playing") }
            app.launch()
            let transport = app.buttons[playing ? "Pause" : "Play"]
            XCTAssertTrue(app.buttons["player-timeline-current-time"].waitForExistence(timeout: 10))
            XCTAssertFalse(transport.exists)
            XCUIDevice.shared.press(.home)
            app.activate()
            XCTAssertTrue(transport.waitForExistence(timeout: 10))
            XCTAssertTrue(app.buttons["Info"].exists)
            XCTAssertTrue(app.buttons["player-timeline-current-time"].exists)
            if playing {
                wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    !transport.exists
                }, object: nil)], timeout: 8)
            }
            app.terminate()
        }
    }

    func testScrubbingShowsOnlyTimelineAndRestoresControlsWithoutMovingIt() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            app.launchArguments = ["--player-layout-fixture", "--scrubbing", "--light"]
            app.launch()
            let current = app.buttons["player-timeline-current-time"]
            XCTAssertTrue(current.waitForExistence(timeout: 10))
            let scrubber = app.descendants(matching: .any)["player-timeline-scrubber"].firstMatch
            let original = scrubber.frame
            XCTAssertTrue(app.buttons["player-timeline-end-time"].exists)
            for label in ["Close player", "Play", "Jump back", "Jump forward", "Subtitles", "Info", "Cast"] {
                XCTAssertFalse(app.buttons[label].exists, "\(label) must not remain accessible while scrubbing.")
            }
            XCTAssertFalse(app.staticTexts["Wayward"].exists)
            XCTAssertFalse(app.descendants(matching: .any)["player-track-controls"].firstMatch.exists)
            XCTAssertEqual(app.buttons.count, 2, "Only the two timestamp labels should remain in the control tree.")
            capture(app, name: "Timeline-only scrubbing \(orientation.rawValue)")
            scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: scrubber.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)
                ))
            XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["Info"].exists)
            XCTAssertEqual(scrubber.frame, original, "Scrub completion must not move the finger's target.")
            scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: scrubber.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)
                ))
            let probe = app.descendants(matching: .any)["player-layout-fixture"].firstMatch
            XCTAssertEqual(probe.value as? String, "scrubbing:false,starts:1",
                           "A real drag must enter and leave the same scrub state used by the overlay.")
            XCTAssertEqual(scrubber.frame, original)
            app.terminate()
        }
    }

    func testInfoAndCastDoNotAddALightBackingOverDarkVideo() throws {
        try assertInfoAndCastAppearance(whiteVideo: false)
    }

    func testInfoAndCastRemainReadableOverBrightVideo() throws {
        try assertInfoAndCastAppearance(whiteVideo: true)
    }

    private func assertInfoAndCastAppearance(whiteVideo: Bool) throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        let backdrop = whiteVideo ? "white" : "black"
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            for appearance in ["light", "dark"] {
                app.launchArguments = ["--player-layout-fixture", "--\(appearance)"]
                if whiteVideo { app.launchArguments.append("--white-video") }
                app.launch()
                XCTAssertTrue(app.buttons["Info"].waitForExistence(timeout: 10))
                app.buttons["Info"].tap()
                let title = app.staticTexts["Now Playing"]
                XCTAssertTrue(title.waitForExistence(timeout: 5))
                capture(app, name: "Info \(appearance) \(orientation.rawValue) over \(backdrop) video")
                let titleFrame = title.frame
                let infoImage = uprightImage(XCUIScreen.main.screenshot().image, screen: app.frame)
                let infoBackground = try brightness(infoImage, in: CGRect(
                    x: titleFrame.minX - 8, y: titleFrame.midY - 2, width: 4, height: 4
                ), screen: app.frame)
                XCTAssertLessThan(infoBackground, whiteVideo ? 0.8 : 0.45,
                                  "Info must retain separation between the dimmed video and light text.")
                let infoInk = try visibleBounds(infoImage, in: titleFrame,
                                                screen: app.frame, threshold: 230)
                XCTAssertGreaterThan(infoInk.width, 20, "Info must retain legible video-overlay text.")
                app.buttons["Cast"].tap()
                let face = app.buttons["player-cast-face-actor"]
                XCTAssertTrue(face.waitForExistence(timeout: 5))
                capture(app, name: "Cast \(appearance) \(orientation.rawValue) over \(backdrop) video")
                let faceFrame = face.frame
                let castImage = uprightImage(XCUIScreen.main.screenshot().image, screen: app.frame)
                let castBackground = try brightness(castImage, in: CGRect(
                    x: faceFrame.minX + 8, y: faceFrame.midY - 2, width: 4, height: 4
                ), screen: app.frame)
                XCTAssertLessThan(castBackground, whiteVideo ? 0.8 : 0.45,
                                  "Cast must use the same unpainted video surface as Info.")
                let castInk = try visibleBounds(castImage, in: app.staticTexts["Actor"].firstMatch.frame,
                                                screen: app.frame, threshold: 230)
                XCTAssertGreaterThan(castInk.width, 20, "Cast names must remain readable in Light mode.")
                face.tap()
                XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5))
                capture(app, name: "Cast detail \(appearance) \(orientation.rawValue) over \(backdrop) video")
                app.buttons["Back"].tap()
                XCTAssertTrue(face.waitForExistence(timeout: 5))
                app.terminate()
            }
        }
    }

    func testPlaybackRolloversDoNotMoveTheScrubber() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        for longVideo in [false, true] {
            app.launchArguments = ["--player-layout-fixture", "--timeline-rollovers"]
            if longVideo { app.launchArguments.append("--long-video") }
            app.launch()
            let current = app.buttons["player-timeline-current-time"]
            let remaining = app.buttons["player-timeline-end-time"]
            let advance = app.buttons["fixture-next-time"]
            XCTAssertTrue(current.waitForExistence(timeout: 10))
            let scrubber = app.descendants(matching: .any)["player-timeline-scrubber"].firstMatch
            let currentFrame = current.frame
            let remainingFrame = remaining.frame
            let scrubberFrame = scrubber.frame
            for step in 1...(longVideo ? 10 : 6) {
                advance.tap()
                wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    advance.value as? String == "\(step)"
                }, object: nil)], timeout: 5)
                XCTAssertEqual(current.frame, currentFrame)
                XCTAssertEqual(remaining.frame, remainingFrame)
                XCTAssertEqual(scrubber.frame, scrubberFrame,
                               "Playback ticks must not move or resize the actual scrubber hit target.")
            }
            XCTAssertEqual(current.value as? String, longVideo ? "1:30:00" : "20:00")
            XCTAssertEqual(remaining.value as? String, longVideo ? "-0:00:00" : "-00:00")
            app.terminate()
        }
    }

    func testTimeLabelsUseTheVideoDurationFromTheStart() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        for longVideo in [false, true] {
            app.launchArguments = ["--player-layout-fixture"]
            if longVideo { app.launchArguments.append("--long-video") }
            app.launch()
            let current = app.buttons["player-timeline-current-time"]
            let remaining = app.buttons["player-timeline-end-time"]
            XCTAssertTrue(current.waitForExistence(timeout: 10))
            XCTAssertEqual(current.value as? String, longVideo ? "0:10:00" : "10:00")
            XCTAssertEqual(remaining.value as? String, longVideo ? "-1:20:00" : "-10:00")
            capture(app, name: longVideo ? "Hour-plus timeline" : "Short episode timeline")
            app.terminate()
        }
    }

    func testNativeAVKitPlayerAppearanceInLightAndDark() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer { app.terminate() }
        for appearance in ["light", "dark"] {
            app.launchArguments = ["--player-layout-fixture", "--native-avkit", "--\(appearance)"]
            app.launch()
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
            XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 10))
            capture(app, name: "AVKit native \(appearance)")
            attachMeasurements([app.debugDescription])
            app.terminate()
        }
    }

    func testPlayerLayoutAppearanceOverVideo() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        for appearance in ["light", "dark"] {
            app.launchArguments = ["--player-layout-fixture", "--video", "--\(appearance)"]
            app.launch()
            XCTAssertTrue(app.buttons["Info"].waitForExistence(timeout: 10))
            capture(app, name: "Plozz \(appearance) controls over video portrait")
            XCUIDevice.shared.orientation = .landscapeLeft
            wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.frame.width > app.frame.height
            }, object: nil)], timeout: 10)
            capture(app, name: "Plozz \(appearance) controls over video landscape")
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
    }

    func testLightControlsRemainLegibleOverWhiteVideo() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        app.launchArguments = ["--player-layout-fixture", "--white-video", "--light"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 10))
        capture(app, name: "Plozz light controls over white video")
        let image = XCUIScreen.main.screenshot().image
        for name in ["Play", "Jump back", "Jump forward"] {
            let ink = try visibleBounds(image, in: app.buttons[name].frame.insetBy(dx: 12, dy: 12),
                                        screen: app.frame, threshold: 230)
            XCTAssertGreaterThan(ink.width, 20, "\(name) must retain visible white ink over bright video.")
            XCTAssertGreaterThan(ink.height, 20)
        }
    }

    func testNativePlayerGeometryMatchesReferenceAndSurvivesRotation() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        app.launchArguments = ["--player-layout-fixture"]
        app.launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["Close player"].waitForExistence(timeout: 10))
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height
                && app.buttons["Close player"].frame.minY < 40
        }, object: nil)], timeout: 10)
        capture(app, name: "Native player landscape")
        var measurements: [String] = []
        for name in ["Close player", "Jump back", "Play", "Jump forward", "Info", "Cast", "Episodes", "Playlist", "Subtitles"] {
            let button = app.buttons[name]
            XCTAssertTrue(button.exists, name)
            measurements.append("\(name): \(button.frame)")
        }
        let timeline = app.descendants(matching: .any)["player-timeline"].firstMatch.frame
        measurements.append("timeline: \(timeline)")
        let play = app.buttons["Play"].frame
        let compact = app.frame.height < 400
        XCTAssertEqual(play.midX, app.frame.midX, accuracy: 1)
        XCTAssertEqual(play.midY, app.frame.midY, accuracy: 1)
        XCTAssertEqual(play.width, compact ? 44 : 92, accuracy: 1)
        XCTAssertEqual(app.buttons["Jump back"].frame.midX, play.midX - (compact ? 64 : 146), accuracy: 1)
        XCTAssertEqual(app.buttons["Jump forward"].frame.midX, play.midX + (compact ? 64 : 146), accuracy: 1)
        XCTAssertGreaterThanOrEqual(
            app.descendants(matching: .any)["player-timeline-scrubber"].firstMatch.frame.height, 44
        )
        if app.frame.size == CGSize(width: 956, height: 440) {
            let close = app.buttons["Close player"].frame
            XCTAssertEqual(close.minX, 62, accuracy: 1)
            XCTAssertEqual(close.minY, 24, accuracy: 1)
            XCTAssertEqual(close.width, 44, accuracy: 1)
            let info = app.buttons["Info"].frame
            XCTAssertEqual(info.minX, 62, accuracy: 1)
            XCTAssertEqual(info.minY, 372, accuracy: 1)
            XCTAssertEqual(info.height, 44, accuracy: 1)
            XCTAssertEqual(info.width, 56, accuracy: 1)
            XCTAssertEqual(timeline.midY, 353, accuracy: 1)
        }
        attachMeasurements(measurements)
        XCUIDevice.shared.orientation = .portrait
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width < app.frame.height
                && app.buttons["Close player"].frame.minX < 40
        }, object: nil)], timeout: 10)
        capture(app, name: "Native player portrait")
        XCTAssertEqual(app.buttons["Play"].frame.midY, app.frame.midY, accuracy: 1)
        XCTAssertTrue(app.buttons["Jump back"].isHittable)
        XCTAssertTrue(app.buttons["Jump forward"].isHittable)
        XCTAssertTrue(app.buttons["Subtitles"].isHittable)
        XCTAssertTrue(app.buttons["player-playback-options"].isHittable)
        if app.frame.size == CGSize(width: 440, height: 956) {
            XCTAssertEqual(app.buttons["Close player"].frame.minX, 21, accuracy: 1)
            XCTAssertEqual(app.buttons["Close player"].frame.minY, 62, accuracy: 1)
            XCTAssertEqual(app.buttons["Jump back"].frame.midX, 103, accuracy: 1)
            XCTAssertEqual(app.buttons["Jump forward"].frame.midX, 337, accuracy: 1)
            XCTAssertEqual(app.buttons["Info"].frame.minX, 21, accuracy: 1)
            XCTAssertEqual(app.buttons["Info"].frame.minY, 878, accuracy: 1)
            XCTAssertEqual(app.descendants(matching: .any)["player-timeline"].firstMatch.frame.midY, 859, accuracy: 1)
            let info = app.buttons["Info"].frame
            let image = XCUIScreen.main.screenshot().image
            let glass = try visibleBounds(image, in: info, screen: app.frame, threshold: 20)
            XCTAssertEqual(glass.width, 56, accuracy: 1)
            XCTAssertEqual(glass.height, 42, accuracy: 1,
                           "Compare the visible glass, not the outer touch target.")
            let ink = try visibleBounds(image, in: info, screen: app.frame, threshold: 180)
            XCTAssertEqual(ink.width, 25.3, accuracy: 1)
            XCTAssertEqual(ink.height, 11, accuracy: 1)
            let current = app.buttons["player-timeline-current-time"].frame
            let end = app.buttons["player-timeline-end-time"].frame
            let scrubber = app.descendants(matching: .any)["player-timeline-scrubber"].firstMatch.frame
            XCTAssertEqual(current.width, 44, accuracy: 1)
            XCTAssertEqual(end.width, 44, accuracy: 1)
            XCTAssertEqual(scrubber.width, 302, accuracy: 1,
                           "Unused long-duration time columns must not squeeze the portrait track.")
            XCTAssertEqual(scrubber.minX - current.maxX, 4, accuracy: 1)
            XCTAssertEqual(end.minX - scrubber.maxX, 4, accuracy: 1)
            let currentInk = try visibleBounds(image, in: current, screen: app.frame, threshold: 130)
            let endInk = try visibleBounds(image, in: end, screen: app.frame, threshold: 130)
            XCTAssertEqual(current.minX + currentInk.minX, info.minX, accuracy: 2)
            XCTAssertEqual(end.minX + endInk.maxX, 419, accuracy: 2)
        }
        let tabs = ["Info", "Cast", "Episodes", "Playlist"].map { app.buttons[$0] }
        for tab in tabs {
            XCTAssertTrue(tab.isHittable)
            XCTAssertGreaterThanOrEqual(tab.frame.height, 44)
        }
        for (left, right) in zip(tabs, tabs.dropFirst()) {
            XCTAssertEqual(right.frame.minX - left.frame.maxX, 8, accuracy: 1)
        }
        attachMeasurements(["Portrait"] + ["Close player", "Jump back", "Play", "Jump forward", "Info", "Cast", "Episodes", "Playlist", "Subtitles"]
            .map { "\($0): \(app.buttons[$0].frame)" })
    }

    private func uprightImage(_ image: UIImage, screen: CGRect) -> UIImage {
        UIGraphicsImageRenderer(size: screen.size).image { context in
            if screen.width > screen.height, let source = image.cgImage,
               source.width < source.height {
                // In `landscapeLeft`, screen captures still store pixels in
                // portrait orientation.
                context.cgContext.translateBy(x: 0, y: screen.height)
                context.cgContext.rotate(by: -.pi / 2)
                UIImage(cgImage: source).draw(in: CGRect(
                    x: 0, y: 0, width: screen.height, height: screen.width
                ))
            } else {
                image.draw(in: CGRect(origin: .zero, size: screen.size))
            }
        }
    }

    private func brightness(_ image: UIImage, in frame: CGRect, screen: CGRect) throws -> Double {
        let source = try XCTUnwrap(uprightImage(image, screen: screen).cgImage)
        let scale = CGFloat(source.width) / screen.width
        let crop = try XCTUnwrap(source.cropping(to: CGRect(
            x: (frame.minX - screen.minX) * scale, y: (frame.minY - screen.minY) * scale,
            width: frame.width * scale, height: frame.height * scale
        ).integral))
        var bytes = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: crop.width, height: crop.height,
                bitsPerComponent: 8, bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        }
        return stride(from: 0, to: bytes.count, by: 4).reduce(0) {
            $0 + Double(bytes[$1]) * 0.2126 + Double(bytes[$1 + 1]) * 0.7152 + Double(bytes[$1 + 2]) * 0.0722
        } / Double(crop.width * crop.height) / 255
    }

    private func visibleBounds(_ image: UIImage, in frame: CGRect, screen: CGRect, threshold: UInt8) throws -> CGRect {
        let cgImage = try XCTUnwrap(image.cgImage)
        let scale = CGFloat(cgImage.width) / screen.width
        let crop = try XCTUnwrap(cgImage.cropping(to: CGRect(
            x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale
        )))
        var bytes = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: crop.width, height: crop.height,
                bitsPerComponent: 8, bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        }
        var minX = crop.width, minY = crop.height, maxX = -1, maxY = -1
        for y in 0..<crop.height {
            for x in 0..<crop.width {
                let offset = (y * crop.width + x) * 4
                if min(bytes[offset], bytes[offset + 1], bytes[offset + 2]) > threshold {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        XCTAssertGreaterThanOrEqual(maxX, minX)
        return CGRect(
            x: CGFloat(minX) / scale, y: CGFloat(minY) / scale,
            width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale
        )
    }

    private func attachMeasurements(_ lines: [String]) {
        let attachment = XCTAttachment(string: lines.joined(separator: "\n"))
        attachment.name = "Control frames in points"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func capture(_ app: XCUIApplication, name: String) {
        Thread.sleep(forTimeInterval: 0.7)
        let attachment = XCTAttachment(image: uprightImage(XCUIScreen.main.screenshot().image, screen: app.frame))
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

import UIKit
import XCTest

@MainActor
final class PlayerUpNextInteractionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
    }

    private func openPausedPlayer(_ orientation: UIDeviceOrientation = .landscapeLeft, arguments: [String] = []) {
        XCUIDevice.shared.orientation = orientation
        app.launchArguments = [
            "--rotation-player-fixture", "--gesture-player-fixture",
            "--keyboard-up-next-fixture", "--auto"
        ] + arguments
        app.launch()
        XCTAssertTrue(app.buttons["Open rotation player"].waitForExistence(timeout: 10))
        app.buttons["Open rotation player"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 25), app.debugDescription)
        let pause = app.buttons["Pause"]
        XCTAssertFalse(pause.exists)
        backgroundPoint.tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 3))
        pause.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["gesture-rate"].wait(for: \.label, toEqual: "0.0", timeout: 3))
    }

    override func tearDown() async throws {
        if testRun?.failureCount ?? 0 > 0 { capture("up-next-failure") }
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app = nil
        try await super.tearDown()
    }

    func testCardStaysAboveTransportInLandscapeAndPortrait() {
        openPausedPlayer()
        assertCardClearsTransport()
        XCTAssertFalse(card.buttons["Play"].exists, "The episode card replaces the separate Play button.")
        XCTAssertTrue(app.buttons["player-up-next"].isHittable)
        XCTAssertGreaterThanOrEqual(app.buttons["Dismiss Up Next"].frame.height + 0.000_001, 44)
        capture("up-next-landscape")

        XCUIDevice.shared.orientation = .portrait
        let portrait = NSPredicate { [self] _, _ in
            let frame = app.windows.firstMatch.frame
            return frame.height > frame.width
        }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: portrait, evaluatedWith: app)], timeout: 5), .completed)
        assertCardClearsTransport()
        capture("up-next-portrait")
    }

    func testCardLowersWithHiddenControlsAndReturnsAboveTimelineWithoutAdvancing() {
        openPausedPlayer()
        assertCardClearsTransport()
        let initialFrame = card.frame
        backgroundPoint.tap()
        XCTAssertTrue(app.otherElements["player-timeline"].waitForNonExistence(timeout: 3))
        let window = app.windows.firstMatch.frame
        let lowered = NSPredicate { [self] _, _ in
            card.exists && window.contains(card.frame)
                && abs((window.maxX - card.frame.maxX) - (window.maxY - card.frame.maxY)) <= 1
                && card.frame.minY > initialFrame.minY + 44
        }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: lowered, evaluatedWith: app)], timeout: 3), .completed)
        XCTAssertEqual(card.frame.maxX, initialFrame.maxX, accuracy: 1)
        XCTAssertTrue(app.buttons["player-up-next"].isHittable)
        XCTAssertTrue(app.buttons["Dismiss Up Next"].isHittable)
        capture("up-next-controls-hidden")

        backgroundPoint.tap()
        XCTAssertTrue(app.otherElements["player-timeline"].waitForExistence(timeout: 3))
        assertCardClearsTransport()
        XCTAssertEqual(card.frame.maxY, initialFrame.maxY, accuracy: 1)
        capture("up-next-controls-revealed")
        app.buttons["Dismiss Up Next"].tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Keyboard episode 1"))
            .firstMatch.exists, "Resolving the next episode for prefetch must not be mistaken for advancing.")
        XCTAssertEqual(app.staticTexts["gesture-rate"].label, "0.0")
    }

    func testTappingEpisodeCardAdvancesWithoutASeparatePlayButton() {
        openPausedPlayer()
        app.buttons["player-up-next"].tap()
        XCTAssertTrue(app.staticTexts["rotation-load-count"].wait(for: \.label, toEqual: "Loads 2", timeout: 10))
        XCTAssertTrue(app.staticTexts["gesture-rate"].wait(for: \.label, toEqual: "1.0", timeout: 10))
        XCTAssertTrue(card.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Pause"].exists)
        backgroundPoint.tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 3))
        app.buttons["Pause"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Keyboard episode 2"))
            .firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testUpNextReplacesSkipCreditsUntilDismissed() {
        openPausedPlayer(arguments: ["--up-next-with-preview"])
        let skip = app.buttons["Skip Credits"]
        XCTAssertTrue(app.buttons["player-up-next"].isHittable)
        XCTAssertFalse(skip.exists)
        app.buttons["Dismiss Up Next"].tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 3))
        XCTAssertTrue(skip.waitForExistence(timeout: 3))
        XCTAssertTrue(skip.isHittable)
        skip.tap()
        XCTAssertTrue(skip.waitForNonExistence(timeout: 3))
        XCTAssertFalse(card.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Keyboard episode 1"))
            .firstMatch.exists)
        XCTAssertEqual(app.staticTexts["rotation-load-count"].label, "Loads 1")
    }

    func testCancellingUpNextVersionChoiceReturnsToTheSamePausedEpisode() {
        openPausedPlayer(arguments: ["--version-choice-fixture", "--nested-player-presentation", "--up-next-with-preview"])
        let window = app.windows.firstMatch
        let playerSize = window.frame.size
        app.buttons["player-up-next"].tap()
        let cancel = app.buttons["version-choice-cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        XCTAssertEqual(window.frame.width > window.frame.height, UIDevice.current.userInterfaceIdiom == .pad)
        cancel.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(window.wait(for: \.frame.size, toEqual: playerSize, timeout: 5))
        XCTAssertFalse(app.buttons["Skip Credits"].exists)
        XCTAssertEqual(app.staticTexts["gesture-rate"].label, "0.0")
        app.buttons["player-up-next"].tap()
        XCTAssertTrue(app.buttons["version-choice-next-1080"].waitForExistence(timeout: 5))
    }

    func testPlaylistMovieCardKeepsItsSlotOnCancelAndPlaysOnSelection() {
        openPausedPlayer(arguments: ["--version-choice-fixture", "--playlist-up-next"])
        let next = app.buttons["player-up-next"]
        XCTAssertTrue(next.label.contains("Playlist movie 2"), next.label)
        next.tap()
        let cancel = app.buttons["version-choice-cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["gesture-rate"].label, "0.0")
        next.tap()
        let version = app.buttons["version-choice-next-1080"]
        XCTAssertTrue(version.waitForExistence(timeout: 5))
        version.tap()
        XCTAssertTrue(app.staticTexts["rotation-load-count"].wait(for: \.label, toEqual: "Loads 2", timeout: 10))
        XCTAssertTrue(card.waitForNonExistence(timeout: 5))
    }

    func testCardFitsPortraitAtAccessibilityTextSize() {
        openPausedPlayer(.portrait, arguments: ["--large-player-text"])
        assertCardClearsTransport()
        XCTAssertTrue(app.buttons["player-up-next"].isHittable)
        XCTAssertTrue(app.buttons["Dismiss Up Next"].isHittable)
        capture("up-next-accessibility-portrait")
    }

    func testWrappedTitleKeepsTheCardBetweenPlaybackControlsAndTimeline() {
        openPausedPlayer(.portrait, arguments: ["--long-up-next-title"])
        assertCardClearsTransport()
        XCTAssertTrue(app.buttons["player-up-next"].isHittable)
        XCTAssertTrue(app.buttons["Dismiss Up Next"].isHittable)
        capture("up-next-wrapped-title")
    }

    private var card: XCUIElement { app.otherElements["player-up-next-card"] }

    private var backgroundPoint: XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.3))
    }

    private func assertCardClearsTransport(file: StaticString = #filePath, line: UInt = #line) {
        let trackControls = app.buttons.matching(NSPredicate(
            format: "label IN %@", ["Playback options", "Playback settings", "Subtitles"]
        )).firstMatch
        let playPause = app.buttons["Play"]
        let settled = NSPredicate { [self] _, _ in
            guard card.exists, trackControls.exists, playPause.exists,
                  app.otherElements["player-timeline"].exists else { return false }
            return card.frame.maxY + 12 <= trackControls.frame.minY
                && playPause.frame.maxY + 12 <= card.frame.minY
                && !card.frame.intersects(app.otherElements["player-timeline"].frame)
                && app.windows.firstMatch.frame.contains(card.frame)
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: settled, evaluatedWith: app)], timeout: 5),
            .completed, file: file, line: line
        )
        XCTAssertTrue(trackControls.exists, file: file, line: line)
        XCTAssertLessThanOrEqual(playPause.frame.maxY + 12, card.frame.minY, file: file, line: line)
        XCTAssertLessThanOrEqual(card.frame.maxY + 12, trackControls.frame.minY, file: file, line: line)
        XCTAssertFalse(card.frame.intersects(app.otherElements["player-timeline"].frame), file: file, line: line)
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(window.contains(card.frame), "Up Next must fit inside the player.", file: file, line: line)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

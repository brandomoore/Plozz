import XCTest
import UIKit

@MainActor
final class SearchKeyboardInteractionTests: XCTestCase {
    private var app: XCUIApplication!
    private let noMatches = "No results. Try a different search."

    private var results: XCUIElement {
        app.scrollViews["search-matches"]
    }

    private func result(_ id: String) -> XCUIElement {
        app.buttons["search-result-account:search-keyboard:\(id)"]
    }

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
    }

    override func tearDown() {
        if let testRun, testRun.failureCount > 0 {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        app.terminate()
        app = nil
        super.tearDown()
    }

    func testBlankSpaceDismissesKeyboardBeforeEnteringQuery() {
        let field = launch()
        XCTAssertEqual(field.placeholderValue, "Titles, people, and studios")
        assertKeyboardDismissed()
        focus(field)
        tapBelowHeader(field)
        assertKeyboardDismissed()
        XCTAssertFalse(app.buttons["Clear search"].exists)
        focus(field)
        field.typeText("empty")
        XCTAssertEqual(field.value as? String, "empty")
    }

    func testPersonResultOpensFromCastFilterAndKeepsQueryOnReturn() {
        let field = launch(arguments: ["--search-kids", "--search-hidden-library"])
        focus(field)
        field.typeText("Alex Rivera")
        let portrait = app.buttons["search-person-search-keyboard:director"]
        XCTAssertTrue(result("credited").waitForExistence(timeout: 8))
        XCTAssertFalse(result("hidden").exists)
        XCTAssertTrue(portrait.exists)
        app.buttons["search-scope-castAndCrew"].tap()
        XCTAssertFalse(result("credited").exists)
        XCTAssertTrue(portrait.isHittable)
        portrait.tap()
        XCTAssertTrue(app.staticTexts["Alex Rivera"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Known for"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Hidden credit")).firstMatch.exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(portrait.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Alex Rivera")
    }

    func testStudioOpensCreditedMovieWithoutTitleMatchAndKeepsQueryOnReturn() {
        let field = launch(arguments: ["--studio-search", "--search-kids"])
        focus(field)
        field.typeText("Pixar")
        let studios = app.buttons["search-scope-studios"]
        XCTAssertTrue(studios.waitForExistence(timeout: 8))
        studios.tap()
        let studio = app.buttons["search-studio-studio:pixar"]
        XCTAssertTrue(studio.wait(for: \.isHittable, toEqual: true, timeout: 5))
        studio.tap()
        XCTAssertTrue(result("up").wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(result("up").label.contains("Up"))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(studio.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Pixar")
    }

    func testNamesakePortraitsOpenDistinctFilmographies() {
        let field = launch(arguments: ["--search-kids"])
        focus(field)
        field.typeText("Steve McQueen")
        let filter = app.buttons["search-scope-castAndCrew"]
        XCTAssertTrue(filter.waitForExistence(timeout: 8))
        filter.tap()
        let actor = app.buttons["search-person-search-keyboard:classic"]
        let director = app.buttons["search-person-search-keyboard:filmmaker"]
        XCTAssertTrue(actor.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(actor.frame.minX, director.frame.minX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(director.frame.minY, actor.frame.maxY - 1)
        XCTAssertGreaterThan(actor.frame.width, results.frame.width * 0.8)
        for (id, title, unrelated) in [("classic", "Bullitt", "Widows"), ("filmmaker", "Widows", "Bullitt")] {
            let row = app.buttons["search-person-search-keyboard:\(id)"]
            XCTAssertTrue(row.label.contains(title))
            row.tap()
            XCTAssertTrue(app.staticTexts["Known for"].firstMatch.waitForExistence(timeout: 5))
            let credits = app.descendants(matching: .any)
            XCTAssertTrue(credits.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch.exists)
            XCTAssertFalse(credits.matching(NSPredicate(format: "label CONTAINS %@", unrelated)).firstMatch.exists)
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(row.waitForExistence(timeout: 5))
        }
    }

    func testCompletedPersonSearchKeepsPlayableCreditBeforeKnownForAndTitleOnlyInMovies() {
        let field = launch(arguments: ["--search-with-discover", "--search-hidden-library"])
        focus(field)
        field.typeText("Alex Rivera")
        let knownFor = app.buttons["search-result-seer:movie:92"]
        let textOnly = app.buttons["search-result-seer:movie:91"]
        XCTAssertTrue(knownFor.waitForExistence(timeout: 8), "The discovery response must have arrived")
        app.buttons["search-scope-topResults"].tap()
        let listed = results.buttons.allElementsBoundByAccessibilityElement.map(\.identifier)
            .filter { $0.hasPrefix("search-result-") || $0.hasPrefix("search-person-") }
        XCTAssertEqual(listed, [result("credited").identifier, knownFor.identifier, "search-person-search-keyboard:director"])
        XCTAssertFalse(textOnly.exists)
        app.buttons["search-scope-movies"].tap()
        XCTAssertTrue(textOnly.waitForExistence(timeout: 5))
        XCTAssertTrue(textOnly.label.contains("Available to request"))
    }

    func testMixedResultsShowTypeYearAndEpisodeAndKeepQueryWhenFiltered() throws {
        let field = launch(arguments: ["--search-with-discover"])
        focus(field)
        field.typeText("war")
        let top = app.buttons["search-scope-topResults"]
        XCTAssertTrue(top.waitForExistence(timeout: 8))
        top.tap()
        assertKeyboardDismissed()
        let series = result("series"), movie = result("movie"), episode = result("episode")
        XCTAssertTrue(series.label.contains("TV Show · 2020"), series.label)
        XCTAssertTrue(movie.label.contains("Movie · 2019"), movie.label)
        XCTAssertTrue(episode.label.contains("The Show · S3 E2"), episode.label)
        XCTAssertEqual(series.frame.minX, 20, accuracy: 2)
        let screenshot = app.screenshot()
        if app.frame.width >= 768 {
            XCTAssertGreaterThanOrEqual(series.frame.height, 144, "Regular iPad results should not use phone-sized thumbnails.")
            XCTAssertEqual(movie.frame.minY, series.frame.minY, accuracy: 2)
            XCTAssertGreaterThan(movie.frame.minX, series.frame.minX)
            if app.frame.width < 1024 {
                XCTAssertGreaterThan(episode.frame.minY, series.frame.minY, "Fit two readable results across an 11-inch iPad.")
            }
            // The fixture poster is dark teal under its white unwatched flag.
            let posterWidth = series.frame.height * 2 / 3
            let corner = CGPoint(x: series.frame.minX + posterWidth, y: series.frame.minY)
            func pixel(atInset fraction: CGFloat) throws -> [UInt8] {
                try sampleColor(screenshot, in: CGRect(
                    x: corner.x - fraction * posterWidth, y: corner.y + 0.06 * posterWidth, width: 1, height: 1
                ))
            }
            XCTAssertTrue(try pixel(atInset: 0.08).allSatisfy { $0 > 190 }, "The watch preference must remain visible.")
            XCTAssertTrue(try pixel(atInset: 0.25).allSatisfy { $0 < 150 }, "The flag must not cover the poster.")
        } else if app.frame.width < 500 {
            XCTAssertEqual(movie.frame.minX, series.frame.minX, accuracy: 2)
            XCTAssertGreaterThan(movie.frame.minY, series.frame.minY)
            // Just inside the enlarged flag's diagonal, outside the old 20 pt flag.
            let flag = try sampleColor(screenshot, in: CGRect(
                x: series.frame.minX + 44, y: series.frame.midY - 32, width: 1, height: 1
            ))
            XCTAssertTrue(flag.allSatisfy { $0 > 190 }, "The compact unwatched flag must stand out on the artwork.")
        }
        let capture = XCTAttachment(screenshot: screenshot)
        capture.name = "Unified Search - Top Results"
        capture.lifetime = .keepAlways
        add(capture)
        app.buttons["search-scope-movies"].tap()
        XCTAssertTrue(movie.isHittable)
        XCTAssertFalse(series.exists)
        XCTAssertFalse(episode.exists)
        let outside = app.buttons["search-result-seer:movie:91"]
        XCTAssertTrue(outside.waitForExistence(timeout: 8))
        XCTAssertTrue(outside.label.contains("Available to request"), outside.label)
        XCTAssertFalse(app.buttons["search-scope-notInLibrary"].exists)
        XCTAssertEqual(field.value as? String, "war")
    }

    func testCompactSearchUsesPosterCornerForUnwatchedCountAndRequestMark() throws {
        let field = launch(arguments: ["--search-with-discover"])
        try XCTSkipUnless(app.frame.width < 500, "Compact portrait layout")
        focus(field)
        field.typeText("indicators")
        let counted = result("counted")
        XCTAssertTrue(counted.waitForExistence(timeout: 8))
        XCTAssertFalse(counted.label.contains("12 unwatched"), counted.label)
        XCTAssertEqual(counted.value as? String, "Unwatched episodes: 12")
        let pending = app.buttons["search-result-seer:movie:92"]
        XCTAssertTrue(pending.waitForExistence(timeout: 8))
        XCTAssertTrue(pending.label.contains("Requested"), pending.label)
        let outside = app.buttons["search-result-seer:movie:91"]
        XCTAssertTrue(outside.label.contains("Available to request"), outside.label)
        XCTAssertFalse(outside.label.contains("Not in Your Library"), outside.label)
        XCTAssertFalse(app.buttons["search-scope-notInLibrary"].exists)
        app.buttons["search-scope-topResults"].tap()
        assertKeyboardDismissed()

        // Both discovery rows have no poster bitmap in this fixture. The plus
        // and the requested clock should both paint the top-trailing corner.
        let shot = app.screenshot()
        @MainActor func cornerContrast(_ row: XCUIElement) throws -> Int {
            let center = CGPoint(x: row.frame.minX + 42, y: row.frame.midY - 28)
            let background = try sampleColor(shot, in: CGRect(x: center.x - 18, y: center.y, width: 2, height: 2))
            return try [-5, 0, 5].map { offset in
                let pixel = try sampleColor(shot, in: CGRect(x: center.x + CGFloat(offset) - 1, y: center.y - 1, width: 2, height: 2))
                return colorDistance(background, pixel)
            }.max() ?? 0
        }
        XCTAssertGreaterThan(try cornerContrast(outside), 90)
        XCTAssertGreaterThan(try cornerContrast(pending), 90)
        // Compare the upper-left face on identical placeholders, clear of both glyphs.
        @MainActor func backing(_ row: XCUIElement) throws -> [UInt8] {
            try sampleColor(shot, in: CGRect(x: row.frame.minX + 35, y: row.frame.midY - 35.5, width: 2, height: 1))
        }
        XCTAssertLessThan(try colorDistance(backing(pending), backing(outside)), 15)
    }

    func testClearingRestoresBrowseFiltersWithoutDuplicateChrome() {
        let field = launch(arguments: ["--search-with-discover"])
        let filters = app.buttons["discover-filter-menu"]
        XCTAssertTrue(filters.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Discover"].exists)
        XCTAssertFalse(app.buttons["discover-settings-avatar"].exists)
        XCTAssertTrue(app.buttons["search-settings-avatar"].isHittable)
        filters.tap()
        app.descendants(matching: .any)["Hide watched"].firstMatch.tap()
        focus(field)
        let cancel = app.buttons["Cancel search"]
        XCTAssertTrue(cancel.isHittable)
        XCTAssertFalse(filters.exists)
        field.typeText("war")
        XCTAssertTrue(result("series").waitForExistence(timeout: 8))
        XCTAssertFalse(filters.exists)
        app.buttons["Clear search"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertFalse(filters.exists)
        cancel.tap()
        XCTAssertTrue(filters.waitForExistence(timeout: 5))
        filters.tap()
        XCTAssertTrue(app.buttons["Clear Filters"].waitForExistence(timeout: 5))
    }

    func testFocusedSearchRecallsOnlyOpenedTitlesAndPeopleAndClearKeepsEditing() {
        let field = launch(arguments: ["--search-with-discover"])
        let browse = app.buttons["discover-filter-menu"]
        XCTAssertTrue(browse.waitForExistence(timeout: 8))
        focus(field)
        XCTAssertTrue(browse.wait(for: \.exists, toEqual: false, timeout: 8))
        let clear = app.buttons["Clear recent searches"]
        XCTAssertFalse(clear.exists)
        field.typeText("Alex Rivera")
        let personID = "search-person-search-keyboard:director"
        let movieID = "search-result-account:search-keyboard:credited"
        let person = app.buttons[personID]
        XCTAssertTrue(person.waitForExistence(timeout: 8))
        person.tap()
        XCTAssertTrue(app.staticTexts["Known for"].firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        let movie = app.buttons[movieID]
        XCTAssertTrue(movie.waitForExistence(timeout: 5))
        movie.tap()
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 8))
        app.navigationBars.buttons.firstMatch.tap()
        focus(field)
        app.buttons["Clear search"].tap()
        let recent = app.scrollViews["search-recents"]
        XCTAssertTrue(recent.staticTexts["Recently Searched"].waitForExistence(timeout: 8))
        XCTAssertEqual(recent.buttons.allElementsBoundByAccessibilityElement.map(\.identifier)
            .filter { $0.hasPrefix("search-person-") || $0.hasPrefix("search-result-") },
                       [movieID, personID])
        recent.buttons[personID].tap()
        let back = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 15))
        XCTAssertTrue(app.staticTexts["Alex Rivera"].firstMatch.exists)
        back.tap()
        XCTAssertTrue(recent.waitForExistence(timeout: 10))
        app.buttons["Cancel search"].tap()
        XCTAssertTrue(browse.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(clear.exists)
        XCTContext.runActivity(named: "Focus Search with populated history") { _ in
            focus(field)
            XCTAssertTrue(clear.isHittable)
            XCTAssertGreaterThanOrEqual(clear.frame.minY, field.frame.maxY)
        }
        XCTAssertLessThan(person.frame.midY, movie.frame.midY)
        clear.tap()
        XCTAssertFalse(person.exists)
        XCTAssertFalse(movie.exists)
        XCTAssertFalse(clear.exists)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertFalse(browse.exists)
        app.buttons["Cancel search"].tap()
        XCTAssertTrue(browse.wait(for: \.isHittable, toEqual: true, timeout: 10))
    }

    func testHiddenAndKidsProfilesStayLibraryOnly() {
        for arguments in [[], ["--search-with-discover", "--search-kids"]] {
            let field = launch(arguments: arguments)
            XCTAssertTrue(app.staticTexts["Find titles, people, and studios across your libraries."].exists)
            XCTAssertFalse(app.buttons["discover-filter-menu"].exists)
            focus(field)
            field.typeText("empty")
            XCTAssertTrue(app.staticTexts[noMatches].waitForExistence(timeout: 8))
            app.buttons["Clear search"].tap()
            field.typeText("war")
            XCTAssertTrue(result("movie").waitForExistence(timeout: 8))
            XCTAssertFalse(app.buttons["search-scope-notInLibrary"].exists)
            app.terminate()
        }
    }

    func testContentTapPreservesQueryAcrossSearchStates() {
        for (query, marker) in [
            ("slow", "Searching"),
            ("failed", "Search unavailable"), ("result", "Keyboard result 01")
        ] {
            let field = launch()
            focus(field)
            field.typeText(query)
            if query == "result" {
                XCTAssertTrue(result("01").waitForExistence(timeout: 8), app.debugDescription)
                app.buttons["search-scope-movies"].tap()
            } else {
                XCTAssertTrue(app.staticTexts.matching(
                    NSPredicate(format: "label BEGINSWITH %@", marker)
                ).firstMatch.waitForExistence(timeout: 8), app.debugDescription)
                tapBelowHeader(field)
            }
            assertKeyboardDismissed()
            XCTAssertEqual(field.value as? String, query)
            app.terminate()
        }
    }

    func testNoMatchesShowsTheMascotWithAndWithoutTheKeyboard() throws {
        let field = launch()
        focus(field)
        field.typeText("empty")
        let message = app.staticTexts[noMatches]
        XCTAssertTrue(message.waitForExistence(timeout: 8))
        for keyboardVisible in [true, false] {
            if !keyboardVisible {
                tapBelowHeader(field)
                assertKeyboardDismissed()
            }
            XCTAssertEqual(field.value as? String, "empty")
            XCTAssertTrue(message.isHittable)
            let screenshot = app.screenshot()
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = keyboardVisible ? "search-no-matches-editing" : "search-no-matches"
            attachment.lifetime = .keepAlways
            add(attachment)

            // The mascot has colored strokes; blank space and the system search glyph are neutral.
            let image = try XCTUnwrap(screenshot.image.cgImage)
            let width = CGFloat(image.width), height = CGFloat(image.height)
            let content = try XCTUnwrap(image.cropping(to: CGRect(
                x: width * 0.30, y: height * 0.15, width: width * 0.40, height: height * 0.44
            )))
            let pixels = try sampledRGBA(content, side: 96)
            let coloredPixels = stride(from: 0, to: pixels.count, by: 4).filter { offset in
                let r = Int(pixels[offset]), g = Int(pixels[offset + 1]), b = Int(pixels[offset + 2])
                return max(r, g, b) - min(r, g, b) > 12
            }
            XCTAssertGreaterThan(coloredPixels.count, 20, "Missing visible mascot above the message")
        }
    }

    func testFieldAndClearButtonKeepKeyboardAvailable() {
        let field = launch()
        focus(field)
        field.typeText("empty")
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        app.buttons["Clear search"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        field.typeText("result")
        XCTAssertEqual(field.value as? String, "result")
    }

    func testRetryStillRunsOnTheFirstTap() {
        let field = launch()
        focus(field)
        field.typeText("retry")
        let retry = app.buttons["Try Again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 8))
        retry.tap()
        XCTAssertTrue(result("01").waitForExistence(timeout: 8))
        assertKeyboardDismissed()
        XCTAssertEqual(field.value as? String, "retry")
    }

    func testResultStillOpensOnTheFirstTap() {
        let field = launch()
        focus(field)
        field.typeText("result")
        let result = self.result("01")
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        result.tap()
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(field.wait(for: \.exists, toEqual: false, timeout: 5), app.debugDescription)
        assertKeyboardDismissed()
    }

    func testScrollingDismissesKeyboardWithoutClearingQuery() {
        let field = launch()
        focus(field)
        field.typeText("many")
        XCTAssertTrue(result("01").waitForExistence(timeout: 8))
        results.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(
                withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)
            ))
        assertKeyboardDismissed()
        XCTAssertEqual(field.value as? String, "many")
    }

    func testSwipeBackRestoresSearchQueryAndResults() {
        let field = launch()
        focus(field)
        field.typeText("result")
        let result = self.result("01")
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        app.buttons["search-scope-movies"].tap()
        result.tap()
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 8))
        let back = app.navigationBars.buttons.firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            back.isHittable && back.frame.maxX < 80 && !field.exists
        }, object: nil)
        wait(for: [ready], timeout: 15)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.25))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(
                withNormalizedOffset: CGVector(dx: 0.9, dy: 0.25)
            ), withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "result")
        XCTAssertTrue(app.buttons["search-scope-movies"].isSelected)
        XCTAssertTrue(result.isHittable)
        assertKeyboardDismissed()
    }

    func testResultsScrollUnderTheTransparentHeader() throws {
        app.launchArguments = ["--navigation-interaction-fixture", "--navigation-scroll-fixture",
                               "--search-poster-rail",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let search = app.buttons.matching(NSPredicate(format: "label == %@", "Search")).firstMatch
        XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 10))
        search.tap()
        let field = app.textFields["Search your libraries"]
        XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 10))
        focus(field)
        field.typeText("navigation")
        let first = app.buttons.containing(.staticText, identifier: "Search Navigation item 01").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        let filter = app.buttons["search-scope-topResults"]
        filter.tap()
        assertKeyboardDismissed()
        let cancel = app.buttons["Cancel search"]
        let fieldY = field.frame.minY
        if #available(iOS 26, *), UIDevice.current.userInterfaceIdiom == .phone {
            let bar = app.navigationBars.firstMatch
            XCTAssertTrue(bar.exists, "The system navigation bar owns the compact scroll edge.")
            XCTAssertEqual(cancel.frame.minY, bar.frame.minY, accuracy: 2,
                           "The empty navigation bar must not push the docked field down.")
        }
        let filterFrame = filter.frame
        let posterCenter = CGPoint(x: first.frame.minX + 28, y: first.frame.midY)
        // A later row stays in the viewport even if SwiftUI discards the first row's AX node.
        let anchor = app.staticTexts["Search Navigation item 05"].firstMatch
        let initialAnchorY = anchor.frame.minY
        func scroll(_ initialY: CGFloat, to targetY: CGFloat) -> CGFloat {
            let currentY = initialY + anchor.frame.minY - initialAnchorY
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.68))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: targetY - currentY - 8)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
            return initialY + anchor.frame.minY - initialAnchorY
        }
        func brightLabelPixels(at y: CGFloat, screenshot: XCUIScreenshot? = nil) throws -> Int {
            try brightPixelCount(in: CGRect(x: filterFrame.midX - 25, y: y - 6, width: 50, height: 12),
                                 screenshot: screenshot)
        }
        let resting = app.screenshot()
        let restingInk = try brightLabelPixels(at: filterFrame.midY, screenshot: resting)
        XCTAssertGreaterThan(restingInk, 90)
        let statusY = scroll(filterFrame.midY, to: 12)
        XCTAssertGreaterThan(statusY, 6)
        XCTAssertLessThan(statusY, 20)
        let statusInk = try brightLabelPixels(at: statusY)
        let systemInk = try brightLabelPixels(at: statusY, screenshot: resting)
        XCTAssertLessThan(statusInk, systemInk + restingInk / 4,
                          "The scrolling label should blur behind the status bar, not compete with its text.")
        let posterY = max(cancel.frame.maxY + 4, posterCenter.y + anchor.frame.minY - initialAnchorY)
        XCTAssertLessThan(posterY + 4, first.frame.maxY - 4)
        let rgb = try sampleColor(app.screenshot(), in: CGRect(x: posterCenter.x, y: posterY, width: 4, height: 4))
        XCTAssertGreaterThan(min(Int(rgb[0]), Int(rgb[2])) - Int(rgb[1]), 90,
                             "The result poster vanished at y=\(posterY): \(rgb)")
        if UIDevice.current.userInterfaceIdiom == .phone {
            let topInset = cancel.frame.minY
            let center = scroll(posterCenter.y, to: topInset / 2)
            XCTAssertEqual(center, topInset / 2, accuracy: 5)
            let screenshot = app.screenshot()
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = "Search poster behind status bar"
            attachment.lifetime = .keepAlways
            add(attachment)
            func posterColor(at y: CGFloat) throws -> Int {
                let pixel = try sampleColor(screenshot, in: CGRect(x: posterCenter.x - 2, y: y, width: 4, height: 2))
                return min(Int(pixel[0]), Int(pixel[2])) - Int(pixel[1])
            }
            // The same solid poster spans the inset; there should be no uniform bar ending at the field.
            let upper = try posterColor(at: topInset * 0.14)
            let lower = try posterColor(at: topInset * 0.88)
            XCTAssertGreaterThan(lower, 150, "Artwork should still show just inside the safe area: \(lower)")
            XCTAssertGreaterThan(lower - upper, 45, "The backdrop should soften toward the screen edge: \(upper), \(lower)")
        }
        XCTAssertEqual(field.frame.minY, fieldY, accuracy: 1)
        XCTAssertTrue(cancel.isHittable)
        XCTAssertLessThanOrEqual(results.frame.minY, cancel.frame.minY + 1,
                                 "The scrolling viewport must include the field, not start below it.")
    }

    func testCancelRestoresTheHeaderAndSettingsOpensOnTheFirstTap() {
        let field = launch()
        let profileFrame = app.buttons["search-settings-avatar"].frame
        focus(field)
        field.typeText("empty")
        XCTAssertFalse(app.buttons["search-settings-avatar"].exists)
        let cancel = app.buttons["Cancel search"]
        XCTAssertEqual(cancel.frame.width, 44, accuracy: 1)
        XCTAssertEqual(cancel.frame.height, 44, accuracy: 1)
        XCTAssertEqual(cancel.frame.midX, profileFrame.midX, accuracy: 1)
        XCTAssertEqual(cancel.frame.midY, profileFrame.midY, accuracy: 1)
        cancel.tap()
        assertKeyboardDismissed()
        XCTAssertFalse(app.buttons["Clear search"].exists)
        XCTAssertEqual(app.buttons["search-settings-avatar"].frame, profileFrame)
        app.buttons["search-settings-avatar"].tap()
        XCTAssertTrue(app.staticTexts["search-fixture-settings"].waitForExistence(timeout: 5))
    }

    func testSearchSurfaceChangesToGlassAndReturnsToFlatWithoutReplacingTheField() throws {
        let field = launch()
        let resting = try surfaceColor(field, name: "search-flat")
        let restingFrame = field.frame
        focus(field)
        let active = try surfaceColor(field, name: "search-glass")
        XCTAssertLessThan(field.frame.minY, restingFrame.minY - 30, "Active search moves up into the title's space.")
        XCTAssertTrue(app.buttons["Cancel search"].isHittable)
        XCTAssertGreaterThanOrEqual(app.buttons["Cancel search"].frame.height, 44)
        XCTAssertGreaterThan(colorDistance(resting, active), 8, "Focus must visibly replace the flat fill with glass.")
        field.typeText("empty")
        XCTAssertTrue(app.staticTexts[noMatches].waitForExistence(timeout: 8))
        tapBelowHeader(field)
        assertKeyboardDismissed()
        let queried = try surfaceColor(field, name: "search-glass-with-query")
        XCTAssertLessThan(colorDistance(active, queried), 5, "A retained query keeps the active search surface.")
        focus(field)
        app.buttons["Clear search"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        tapBelowHeader(field)
        assertKeyboardDismissed()
        let flatAgain = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            let frame = field.frame
            guard abs(frame.minY - restingFrame.minY) <= 1,
                  let rgb = try? sampleColor(app.screenshot(), in: CGRect(
                    x: frame.midX, y: frame.minY - 7, width: 8, height: 3
                  )) else { return false }
            return colorDistance(resting, rgb) < 3
        }, object: nil)
        wait(for: [flatAgain], timeout: 10)
        XCTAssertEqual(field.frame.minY, restingFrame.minY, accuracy: 1)
        focus(field)
        field.typeText("result")
        XCTAssertEqual(field.value as? String, "result", "Changing surfaces must not tear down editing.")
    }

    func testReducedTransparencyKeepsSearchFlatWhileEditing() throws {
        let field = launch(arguments: ["--search-opaque"])
        let resting = try surfaceColor(field, name: "search-opaque-rest")
        focus(field)
        let active = try surfaceColor(field, name: "search-opaque-editing")
        XCTAssertLessThan(colorDistance(resting, active), 3)
        field.typeText("empty")
        XCTAssertEqual(field.value as? String, "empty")
    }

    func testDiscoverScrollChangesOnlyTheGlassEnabledField() throws {
        for opaque in [false, true] {
            let field = launch(arguments: ["--search-with-discover", "--search-poster-rail", "--search-scroll-probe"]
                               + (opaque ? ["--search-opaque"] : []))
            XCTAssertTrue(app.buttons.containing(.staticText, identifier: "Rail poster 1").firstMatch
                .wait(for: \.isHittable, toEqual: true, timeout: 10))
            let restingFrame = field.frame
            let sample = CGRect(x: restingFrame.midX, y: restingFrame.minY - 7, width: 8, height: 3)
            let resting = try surfaceColor(field, name: "discover-field-rest")
            try assertDiscoverFilterScrollsBehindHeader(field)
            XCTAssertLessThan(field.frame.minY, restingFrame.minY - 30)
            let docked = try surfaceColor(field, name: "discover-field-docked")
            if opaque {
                XCTAssertLessThan(colorDistance(resting, docked), 5)
            } else {
                XCTAssertGreaterThan(colorDistance(resting, docked), 8)
            }
            app.buttons["Restore Discover position"].tap()
            let width = app.frame.width
            let restored = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
                guard abs(field.frame.minY - restingFrame.minY) <= 2,
                      let rgb = try? sampleColor(XCUIScreen.main.screenshot(), in: sample, screenWidth: width) else { return false }
                return colorDistance(resting, rgb) < 5
            }, object: nil)
            wait(for: [restored], timeout: 60)
            app.terminate()
        }
    }

    private func assertDiscoverFilterScrollsBehindHeader(_ field: XCUIElement) throws {
        let filter = app.buttons["discover-filter-menu"]
        func glyph() -> CGRect {
            let frame = filter.frame
            return CGRect(x: frame.midX - 11, y: frame.midY - 7, width: 22, height: 14)
        }
        let resting = glyph()
        let before = app.screenshot()
        let ink = try brightPixelCount(in: resting, screenshot: before)
        XCTAssertGreaterThan(ink, 90)
        app.buttons["Position Discover filter"].tap()
        let scrolled = glyph()
        XCTAssertEqual(resting.midY - scrolled.midY, 64, accuracy: 3)
        XCTAssertGreaterThan(scrolled.minY, 0)
        XCTAssertLessThan(scrolled.maxY, field.frame.minY)
        if UIDevice.current.userInterfaceIdiom == .phone {
            let systemInk = try brightPixelCount(in: scrolled, screenshot: before)
            XCTAssertLessThan(try brightPixelCount(in: scrolled), systemInk + ink / 4,
                              "The filter should no longer draw sharply behind the status bar.")
        } else {
            XCTAssertGreaterThan(try brightPixelCount(in: scrolled), ink / 12,
                                 "The filter can soften under the iPad toolbar, but should not be clipped there.")
        }
    }

    func testPartiallyVisibleDiscoverPosterStillDrawsAndRailKeepsItsPlace() throws {
        let field = launch(arguments: ["--search-with-discover", "--search-poster-rail"])
        let first = app.buttons.containing(.staticText, identifier: "Rail poster 1").firstMatch
        let railCards = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Rail poster '"))
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        let restingY = field.frame.minY
        let origin = app.coordinate(withNormalizedOffset: .zero)
        func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
            origin.withOffset(CGVector(dx: x, dy: y))
        }
        func drag(_ start: XCUICoordinate, to end: XCUICoordinate) {
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.35)
        }
        let y = first.frame.midY
        let firstLabel = first.label
        drag(point(app.frame.width * 0.9, y), to: point(app.frame.width * 0.15, y))
        let width = app.frame.width
        let visible = try XCTUnwrap(railCards.allElementsBoundByIndex.first {
            let frame = $0.frame
            return !frame.isEmpty && frame.midX > 25 && frame.midX < width - 25
        })
        let label = visible.label
        XCTAssertNotEqual(label, firstLabel)
        let poster = railCards.matching(NSPredicate(format: "label == %@", label)).firstMatch
        let original = poster.frame
        // Move the top of the artwork behind the field, leaving a strip exposed below it.
        let distance = original.minY - restingY + 115
        let start = point(app.frame.midX, app.frame.height * 0.74)
        drag(start, to: start.withOffset(CGVector(dx: 0, dy: -distance)))
        XCTAssertLessThan(field.frame.minY, restingY - 30)
        XCTAssertLessThan(poster.frame.minY, field.frame.maxY)
        let sampleY = field.frame.maxY + 12
        XCTAssertLessThan(sampleY, poster.frame.minY + original.width * 1.5)
        let rgb = try sampleColor(app.screenshot(), in: CGRect(x: poster.frame.midX, y: sampleY, width: 4, height: 4))
        XCTAssertGreaterThan(Int(rgb[0]) - Int(rgb[1]), 90, "The exposed poster strip must not be culled: \(rgb)")
        XCTAssertGreaterThan(Int(rgb[2]) - Int(rgb[1]), 90)
        app.swipeUp()
        app.swipeUp()
        XCTAssertTrue(!poster.exists || poster.frame.maxY <= field.frame.minY)
        for _ in 0..<5 where field.frame.minY < restingY - 2 { app.swipeDown() }
        XCTAssertEqual(poster.frame.minX, original.minX, accuracy: 3)
        XCTAssertEqual(poster.frame.minY, original.minY, accuracy: 3)
    }

    func testRestingSearchSeparatesFromEveryThemeAndGradientBackground() throws {
        var failures: [String] = []
        for theme in ["light", "dark", "oled", "system-light", "system-dark"] {
            for gradient in [false, true] {
                for opaque in [false, true] {
                    let name = "\(theme)-gradient-\(gradient)-opaque-\(opaque)"
                    let field = launch(arguments: ["--search-surface-check", "--search-\(theme)"]
                        + (gradient ? ["--search-gradient"] : []) + (opaque ? ["--search-opaque"] : []))
                    let frame = field.frame
                    let fillArea = CGRect(x: frame.midX, y: frame.minY - 7, width: 8, height: 3)
                    let edgeArea = CGRect(x: frame.midX, y: frame.midY - 22, width: 8, height: 1)
                    let shadowArea = CGRect(x: frame.midX, y: frame.midY + 24, width: 8, height: 2)
                    let surface = app.screenshot()
                    let attachment = XCTAttachment(screenshot: surface)
                    attachment.name = "search-rest-\(name)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                    let fill = try sampleColor(surface, in: fillArea)
                    let edge = try sampleColor(surface, in: edgeArea)
                    let shadow = try sampleColor(surface, in: shadowArea)
                    app.buttons["Hide search fixture"].tap()
                    XCTAssertTrue(app.buttons["Search fixture hidden"].waitForExistence(timeout: 5))
                    let background = app.screenshot()
                    let pageFill = try sampleColor(background, in: fillArea)
                    let pageEdge = try sampleColor(background, in: edgeArea)
                    let pageShadow = try sampleColor(background, in: shadowArea)
                    // Light uses elevation shadow; Black uses its rim; gradient surfaces use a wash.
                    let separation = max(
                        colorDistance(fill, pageFill), colorDistance(edge, pageEdge), colorDistance(shadow, pageShadow)
                    )
                    if separation < 12 { failures.append("\(name): surface separation \(separation)") }
                    if gradient && !opaque {
                        let direction = theme.contains("light") ? -1 : 1
                        let lift = zip(fill, pageFill).map { (Int($0) - Int($1)) * direction }.reduce(0, +)
                        if lift < 12 { failures.append("\(name): gradient-relative lift \(lift)") }
                    }
                    app.terminate()
                }
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    private func surfaceColor(_ field: XCUIElement, name: String) throws -> [UInt8] {
        Thread.sleep(forTimeInterval: 0.6)
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        // Sample the surface above the text, away from its caret and glyphs.
        let area = CGRect(x: field.frame.midX, y: field.frame.minY - 7, width: 8, height: 3)
        return try sampleColor(screenshot, in: area)
    }

    private func sampleColor(_ screenshot: XCUIScreenshot, in area: CGRect, screenWidth: CGFloat? = nil) throws -> [UInt8] {
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let scale = CGFloat(image.width) / (screenWidth ?? app.frame.width)
        let crop = try XCTUnwrap(image.cropping(to: CGRect(
            x: area.minX * scale, y: area.minY * scale,
            width: area.width * scale, height: area.height * scale
        )))
        return Array(try sampledRGBA(crop, side: 1).prefix(3))
    }

    private func brightPixelCount(in rect: CGRect, screenshot: XCUIScreenshot? = nil) throws -> Int {
        let image = try XCTUnwrap((screenshot ?? app.screenshot()).image.cgImage)
        let scale = CGFloat(image.width) / app.frame.width
        let crop = try XCTUnwrap(image.cropping(to: rect.applying(.init(scaleX: scale, y: scale))))
        let bytes = try sampledRGBA(crop, side: 48)
        return stride(from: 0, to: bytes.count, by: 4).filter { bytes[$0] > 170 }.count
    }

    private func sampledRGBA(_ image: CGImage, side: Int) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return pixels
    }

    private func colorDistance(_ first: [UInt8], _ second: [UInt8]) -> Int {
        zip(first, second).map { abs(Int($0) - Int($1)) }.reduce(0, +)
    }

    @discardableResult
    private func launch(arguments: [String] = []) -> XCUIElement {
        app.launchArguments = ["--search-keyboard-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + arguments
        app.launch()
        let field = app.textFields["Search your libraries"]
        XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        return field
    }

    private func focus(_ field: XCUIElement) {
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    }

    private func tapBelowHeader(_ field: XCUIElement) {
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
            .withOffset(CGVector(dx: 0, dy: 40)).tap()
    }

    private func assertKeyboardDismissed() {
        XCTAssertTrue(app.keyboards.firstMatch.wait(for: \.exists, toEqual: false, timeout: 5))
    }
}

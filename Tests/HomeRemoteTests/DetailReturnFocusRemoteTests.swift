import XCTest
import ObjectiveC.runtime

@MainActor
final class DetailReturnFocusRemoteTests: XCTestCase {
    func testPersonalRatingRemoteAdjustsHalfStarsAndSaves() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchEnvironment["PLOZZ_FEATURE_SHOT"] = "view.personal-rating"
        app.launch()
        defer { app.terminate() }
        let tile = app.buttons["detail-personal-rating"]
        XCTAssertTrue(tile.waitForExistence(timeout: 15), app.debugDescription)
        for _ in 0..<3 where !tile.hasFocus { XCUIRemote.shared.press(.right) }
        XCTAssertTrue(tile.hasFocus)
        XCUIRemote.shared.press(.select)
        let stars = app.descendants(matching: .any)["personal-rating-stars"]
        XCTAssertTrue(stars.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
        XCUIRemote.shared.press(.left)
        XCTAssertEqual(stars.value as? String, "8 / 10")
        XCUIRemote.shared.press(.left)
        XCTAssertEqual(stars.value as? String, "7.5 / 10")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(app.buttons["personal-rating-save"].hasFocus, app.debugDescription)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(tile.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        XCTAssertEqual(tile.value as? String, "7.5 / 10")
    }

    func testMovieRowsKeepTheirVerticalLandingDuringHorizontalNavigation() throws {
        continueAfterFailure = false
        for (heading, options, moves) in [
            ("Extras", ["--movie-trailer", "--many-extras"], 10),
            ("Related", ["--cast-empty"], 2),
            ("Cast", [], 10), ("Cast", ["--movie-trailer"], 10),
            ("Cast", ["--movie-trailer", "--rapid-entry"], 10)
        ] {
            let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            app.launchArguments = ["--episode-breadcrumb-fixture", "--series-navigation", "--movie-browser", "--row-drift"] + options
            app.launch()
            defer { app.terminate() }
            XCTAssertTrue(app.buttons["detail-hero-play"].waitForExistence(timeout: 20))
            let title = app.staticTexts[heading]
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            let trailer = heading == "Cast" && options.contains("--movie-trailer")
            if trailer {
                let clip = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Official Trailer"))
                XCTAssertTrue(clip.firstMatch.waitForExistence(timeout: 10))
            }
            XCTAssertTrue(app.buttons["detail-hero-play"].hasFocus)
            try withImmediateRemoteInput {
                XCUIRemote.shared.press(.down, forDuration: 0.03)
                if trailer {
                    if !options.contains("--rapid-entry") { Thread.sleep(forTimeInterval: 1) }
                    XCUIRemote.shared.press(.down, forDuration: 0.03)
                }
            }
            Thread.sleep(forTimeInterval: 1.2)
            let label = heading == "Cast" ? "Character" : (heading == "Extras" ? "Trailer" : "Related Show")
            assertSeriesRowFocused(label, in: app)
            let landing = title.frame.minY
            let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            guard focused.exists else {
                XCTFail("No focus after entering \(heading): \(app.debugDescription)")
                continue
            }
            let start = focused.frame
            let reverse = start.midX > app.frame.midX / 2
            func traverse(_ direction: XCUIRemote.Button) throws {
                try withImmediateRemoteInput {
                    for _ in 1..<moves { XCUIRemote.shared.press(direction, forDuration: 0.03) }
                }
                // Let XCTest wait for the last focus animation before reading
                // the frame. The display link measures the entire burst.
                XCUIRemote.shared.press(direction)
                assertSeriesFocusVisible(in: app)
                // Cast can expose either the portrait initials or the role
                // as its focused accessibility element after recycling.
                let nextHeading = heading == "Extras" ? "Cast" : (heading == "Cast" ? "Related" : "About")
                let rowBottom = app.staticTexts[nextHeading].frame.minY
                let center = focused.frame.midY
                XCTAssertTrue(center > landing && center < rowBottom, "\(heading): \(center) outside \(landing)...\(rowBottom)")
            }
            try traverse(reverse ? .left : .right)
            XCTAssertGreaterThan(abs(focused.frame.midX - start.midX), 300)
            try traverse(reverse ? .right : .left)
            XCTAssertEqual(focused.frame.midX, start.midX, accuracy: 250)
            let drift = app.staticTexts["movie-open-drift"].value as? String
            print("ROW \(heading) \(options) landing=\(landing) now=\(title.frame.minY) drift=\(drift ?? "missing")")
            XCTAssertEqual(title.frame.minY, landing, accuracy: 1)
            XCTAssertEqual(drift, "0")
            XCUIRemote.shared.press(.down)
            if heading == "Cast" { assertSeriesRowFocused("Related Show", in: app) }
            assertSeriesFocusVisible(in: app)
            XCUIRemote.shared.press(.up)
            assertSeriesFocusVisible(in: app)
            XCUIRemote.shared.press(.up)
            if trailer { assertSeriesRowFocused("Official Trailer", in: app) }
            else { XCTAssertTrue(app.buttons["detail-hero-play"].hasFocus) }
        }
    }

    func testMovieDownFocusesLoadingRowBeforeExtrasArrive() throws {
        for (zoom, delayed) in [(false, true), (false, false), (true, false)] {
            let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            app.launchArguments = ["--episode-breadcrumb-fixture", "--series-navigation", "--movie-browser",
                                   "--manual-movie-entry", "--movie-trailer", "--late-movie-extras"]
            if zoom { app.launchArguments.append("--zoom-movie-entry") }
            if delayed { app.launchArguments += ["-PlozzHardwareTier", "legacy", "--delayed-first-down"] }
            app.launch()
            defer { app.terminate() }
            XCTAssertTrue(app.buttons["Go to Movie"].waitForExistence(timeout: 20))
            try withImmediateRemoteInput {
                XCUIRemote.shared.press(.select, forDuration: 0.03)
                if delayed {
                    XCTAssertTrue(app.buttons["detail-hero-play"].wait(for: \.hasFocus, toEqual: true, timeout: 10))
                    // A mounted page can outlive the three-second orphaned push timeout.
                    Thread.sleep(forTimeInterval: 3.2)
                }
                XCUIRemote.shared.press(.down, forDuration: 0.03)
                let loading = app.descendants(matching: .any)["media-row-loading-entry"].buttons["Loading"]
                XCTAssertTrue(loading.waitForExistence(timeout: 3), app.debugDescription)
                XCTAssertTrue(loading.wait(for: \.hasFocus, toEqual: true, timeout: 2), app.debugDescription)
            }
            let clip = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Official Trailer")).firstMatch
            XCTAssertTrue(clip.waitForExistence(timeout: 6))
            assertSeriesRowFocused("Official Trailer", in: app)
            assertSeriesFocusVisible(in: app)
        }
    }

    func testMovieDownAcrossOpeningAndRowArrival() throws {
        for delay in [0.25, 0.55, 0.8, 1.05, 1.25, 1.45, 1.7, 2.0, 2.3] {
            let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            app.launchArguments = ["--episode-breadcrumb-fixture", "--series-navigation", "--movie-browser",
                                   "--manual-movie-entry", "--movie-trailer"]
            if delay == 2.3 { app.launchArguments.append("--slow-movie-extras") }
            app.launch()
            defer { app.terminate() }
            XCTAssertTrue(app.buttons["Go to Movie"].waitForExistence(timeout: 20))
            try withImmediateRemoteInput {
                XCUIRemote.shared.press(.select, forDuration: 0.03)
                Thread.sleep(forTimeInterval: delay)
                XCUIRemote.shared.press(.down, forDuration: 0.03)
            }
            Thread.sleep(forTimeInterval: 2.6)
            assertSeriesRowFocused("Official Trailer", in: app)
            assertSeriesFocusVisible(in: app, checkImmediately: true)
            let heading = app.staticTexts["Extras"].frame.minY
            XCTAssertTrue((240...300).contains(heading), "Down after \(delay)s: \(heading)")
            XCUIRemote.shared.press(.down)
            assertSeriesRowFocused("Character", in: app)
            assertSeriesFocusVisible(in: app, checkImmediately: true)
        }
    }

    func testMovieReversesWhileExtrasArePending() throws {
        for presses: [XCUIRemote.Button] in [[.down, .up], [.down, .up, .down], [.down, .down]] {
            let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            app.launchArguments = ["--episode-breadcrumb-fixture", "--series-navigation", "--movie-browser",
                                   "--manual-movie-entry", "--movie-trailer"]
            app.launch()
            defer { app.terminate() }
            XCTAssertTrue(app.buttons["Go to Movie"].waitForExistence(timeout: 20))
            try withImmediateRemoteInput {
                XCUIRemote.shared.press(.select, forDuration: 0.03)
                Thread.sleep(forTimeInterval: 0.85)
                for button in presses { XCUIRemote.shared.press(button, forDuration: 0.03) }
            }
            Thread.sleep(forTimeInterval: 2.4)
            if presses.last == .up {
                XCTAssertTrue(app.buttons["detail-hero-play"].hasFocus)
            } else {
                assertSeriesRowFocused("Official Trailer", in: app)
            }
            assertSeriesFocusVisible(in: app, checkImmediately: true)
        }
    }

    func testImmediateMovieDownDoesNotReplayRevealWhenLoadingGivesWayToCast() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--episode-breadcrumb-fixture", "--series-navigation", "--movie-browser",
                               "--manual-movie-entry", "--movie-cast-landing", "--pending-empty-extras",
                               "-PlozzHardwareTier", "legacy"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Go to Movie"].waitForExistence(timeout: 20))
        try withImmediateRemoteInput {
            XCUIRemote.shared.press(.select, forDuration: 0.03)
            XCUIRemote.shared.press(.down, forDuration: 0.03)
        }
        let rail = app.scrollViews["detail-cast-rail"]
        XCTAssertTrue(rail.waitForExistence(timeout: 10))
        let focused = rail.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(focused.waitForExistence(timeout: 5))
        assertSeriesFocusVisible(in: app)
        let probe = app.staticTexts["movie-open-drift"]
        XCTAssertEqual(probe.label, "travelled")
        XCTAssertEqual(probe.value as? String, "0", "A return toward Play would reverse the page before Cast arrives")
    }

    func testLegacyMovieCastAnimatesAndLandsWithoutOvershoot() throws {
        try checkMovieCastLanding(legacy: true)
    }

    func testMovieCastLandsWithoutOvershootAfterRelated() throws {
        try checkMovieCastLanding(legacy: false)
    }

    private func checkMovieCastLanding(legacy: Bool) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--episode-breadcrumb-fixture", "--series-navigation", "--movie-browser", "--movie-cast-landing"]
        if legacy { app.launchArguments += ["-PlozzHardwareTier", "legacy"] }
        app.launch()
        defer { app.terminate() }
        let play = app.buttons["detail-hero-play"]
        let heading = app.staticTexts["Cast & Crew"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Related"].waitForExistence(timeout: 10))
        XCTAssertTrue(play.wait(for: \.hasFocus, toEqual: true, timeout: 10))
        let probe = app.staticTexts["movie-open-drift"]
        func press(_ sequence: String) throws {
            try withImmediateRemoteInput {
                for direction in sequence {
                    XCUIRemote.shared.press(direction == "D" ? .down : .up, forDuration: 0.03)
                }
            }
            assertSeriesFocusVisible(in: app)
        }
        func checkLanding(_ sequence: String, row: String, y: CGFloat) throws {
            try press(sequence)
            assertSeriesRowFocused(row, in: app)
            XCTAssertEqual(heading.frame.minY, y, accuracy: 1, sequence)
            let overshoot = try XCTUnwrap((probe.value as? String).flatMap(Int.init))
            XCTAssertLessThanOrEqual(overshoot, 1, "\(sequence) scrolled beyond \(row) before correcting")
        }
        try press("D")
        assertSeriesRowFocused("Director", in: app)
        let castY = heading.frame.minY
        XCTAssertTrue((240...300).contains(castY))
        if legacy {
            XCTAssertEqual(probe.label, "travelled", "The page must pass through intermediate positions on the first Down")
        }
        try press("D")
        assertSeriesRowFocused("Related Show", in: app)
        let relatedY = heading.frame.minY
        XCTAssertLessThan(relatedY, castY)
        try press("U")
        assertSeriesRowFocused("Director", in: app)
        XCTAssertEqual(heading.frame.minY, castY, accuracy: 1)
        try press("U")
        XCTAssertTrue(play.hasFocus)
        try checkLanding("D", row: "Director", y: castY)
        try checkLanding("UDD", row: "Related Show", y: relatedY)
        try checkLanding("UUD", row: "Director", y: castY)
        try checkLanding("UD", row: "Director", y: castY)
        try press("U")
        XCTAssertTrue(play.hasFocus)
        try checkLanding("DD", row: "Related Show", y: relatedY)
        try press("D")
        assertSeriesRowFocused("Night Crossing", in: app)
        try press("U")
        assertSeriesRowFocused("Related Show", in: app)
    }

    func testMovieRapidTraversalAndReversals() throws {
        try exerciseMovieRows(style: "system")
    }

    func testMovieRapidTraversalWithCustomFocus() throws {
        try exerciseMovieRows(style: "highlight")
        try exerciseMovieRows(style: "outlined")
    }

    private func exerciseMovieRows(style: String) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--episode-breadcrumb-fixture", "--series-navigation", "--movie-browser", "--movie-trailer", "--\(style)"]
        app.launch()
        defer { app.terminate() }
        let play = app.buttons["detail-hero-play"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Extras"].waitForExistence(timeout: 10))
        for (sequence, expected) in [
            ("DD", "Character"), ("UU", "Play"),
            ("DDD", "Related Show"), ("UU", "Official Trailer"), ("U", "Play"),
            ("DDDD", "Night Crossing"), ("UUUU", "Play"),
            ("DUD", "Official Trailer"), ("DUD", "Character"), ("DUU", "Official Trailer"),
            ("UDDU", "Official Trailer"), ("U", "Play"),
            ("DDU", "Official Trailer"), ("U", "Play"),
            ("DDDU", "Character"), ("UU", "Play"),
            ("DDDDUU", "Character"), ("UUD", "Official Trailer"), ("U", "Play"),
            ("DUDUDD", "Character"), ("DUUD", "Character"), ("UU", "Play")
        ] {
            try withImmediateRemoteInput {
                for direction in sequence {
                    XCUIRemote.shared.press(direction == "D" ? .down : .up, forDuration: 0.03)
                }
            }
            Thread.sleep(forTimeInterval: 1.2)
            if expected == "Play" {
                XCTAssertTrue(play.hasFocus, sequence)
            } else {
                assertSeriesRowFocused(expected, in: app)
            }
            assertSeriesFocusVisible(in: app)
        }
    }

    func testMovieOpeningWithAndWithoutImmediateDown() throws {
        continueAfterFailure = false
        for (row, options, presses) in [
            ("Official Trailer", ["--movie-trailer"], [XCUIRemote.Button]()),
            ("Official Trailer", ["--movie-trailer"], [.down]),
            ("Character", ["--related-empty"], [.down]),
            ("Related Show", ["--cast-empty"], [.down]),
            ("Official Trailer", ["--movie-trailer"], [.down, .up])
        ] {
            let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            app.launchArguments = ["--episode-breadcrumb-fixture", "--series-navigation", "--movie-browser",
                                   "--manual-movie-entry"] + options
            app.launch()
            defer { app.terminate() }
            XCTAssertTrue(app.buttons["Go to Movie"].waitForExistence(timeout: 20))
            try withImmediateRemoteInput {
                XCUIRemote.shared.press(.select, forDuration: 0.03)
                for button in presses { XCUIRemote.shared.press(button, forDuration: 0.03) }
            }
            Thread.sleep(forTimeInterval: 3.2)
            if presses.last != .down {
                XCTAssertTrue(app.buttons["detail-hero-play"].hasFocus)
                XCTAssertEqual(app.staticTexts["movie-open-drift"].value as? String, "0")
                XCUIRemote.shared.press(.down)
                Thread.sleep(forTimeInterval: 1.2)
            }
            assertSeriesRowFocused(row, in: app)
            assertSeriesFocusVisible(in: app)
        }
    }

    func testMovieBrowserStartsWithFirstAvailableRow() throws {
        continueAfterFailure = false
        for (row, arguments) in [
            ("Official Trailer", ["--movie-trailer"]),
            ("Character", ["--related-empty"]),
            ("Related Show", ["--cast-empty"])
        ] {
            let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            app.launchArguments = ["--episode-breadcrumb-fixture", "--series-navigation", "--movie-browser"] + arguments
            app.launch()
            defer { app.terminate() }
            let play = app.buttons["detail-hero-play"]
            XCTAssertTrue(play.waitForExistence(timeout: 20))
            let first = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", row)).firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 10), app.debugDescription)
            func capture(_ name: String) {
                let shot = XCTAttachment(screenshot: app.screenshot())
                shot.name = "\(row) \(name)"
                shot.lifetime = .keepAlways
                add(shot)
            }
            capture("hero")
            XCTAssertTrue(play.hasFocus, app.debugDescription)
            XCUIRemote.shared.press(.down)
            Thread.sleep(forTimeInterval: 1.2)
            capture("browser")
            assertSeriesRowFocused(row, in: app)
            assertSeriesFocusVisible(in: app)
            if row != "Official Trailer" {
                let title = app.staticTexts.matching(NSPredicate(format: "label == %@", "Night Crossing"))
                    .allElementsBoundByIndex.first { $0.frame.midY > 0 && $0.frame.midY < 272 }
                XCTAssertEqual(try XCTUnwrap(title).frame.midX, app.frame.midX, accuracy: 2)
            }
            let heading = row == "Official Trailer" ? "Extras" : (row == "Character" ? "Cast" : "Related")
            let headingY = app.staticTexts[heading].frame.minY
            XCTAssertTrue((240...300).contains(headingY), "No space should remain for absent rows: \(headingY)")
            let position = first.frame.midY
            if row == "Official Trailer" {
                XCUIRemote.shared.press(.down)
                assertSeriesRowFocused("Character", in: app)
                assertSeriesFocusVisible(in: app)
                XCUIRemote.shared.press(.up)
                assertSeriesRowFocused(row, in: app)
                Thread.sleep(forTimeInterval: 0.8)
                XCTAssertEqual(first.frame.midY, position, accuracy: 2)
            }
            try withImmediateRemoteInput {
                XCUIRemote.shared.press(.up)
                XCUIRemote.shared.press(.down)
            }
            Thread.sleep(forTimeInterval: 1.2)
            assertSeriesRowFocused(row, in: app)
            XCTAssertEqual(first.frame.midY, position, accuracy: 2)
            try withImmediateRemoteInput {
                XCUIRemote.shared.press(.up)
                if row == "Official Trailer" {
                    // A settled screenshot misses the mask slicing through the thumbnail.
                    Thread.sleep(forTimeInterval: 0.2)
                    capture("return in motion")
                }
            }
            Thread.sleep(forTimeInterval: 1)
            XCTAssertTrue(play.hasFocus)
            capture("returned hero")
            XCTAssertGreaterThanOrEqual(
                app.staticTexts[heading].frame.minY, app.frame.maxY,
                "The whole row must travel offscreen, not fade or clip in place."
            )
        }
    }

    func testReversingHeroReturnKeepsEpisodesOnTheirStage() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--episode-breadcrumb-fixture", "--series-navigation"]
        app.launch()
        defer { app.terminate() }
        let play = app.buttons["detail-hero-play"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        let season = app.buttons["Season 2"]
        let episode = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "Fixture Episode 1,")
        ).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        XCTAssertTrue(play.hasFocus)
        XCUIRemote.shared.press(.down)
        if season.hasFocus { XCUIRemote.shared.press(.down) }
        assertSeriesRowFocused("Fixture Episode", in: app)
        XCUIRemote.shared.press(.up)
        XCTAssertTrue(season.hasFocus)
        // Measure after the full 0.9s transition, not during a crossing.
        Thread.sleep(forTimeInterval: 1.2)
        let seasonY = season.frame.midY
        let episodeY = episode.frame.minY
        XCTAssertTrue(app.frame.contains(episode.frame))

        for delay in [0.0, 0.04, 0.1, 0.18, 0.25, 0.36, 0.45, 0.6] {
            try withImmediateRemoteInput {
                // Down from Play can land on the season or directly on the
                // episode. Two Ups reach the hero from either destination.
                for reversal in 0..<4 {
                    if reversal > 0 { XCUIRemote.shared.press(.up, forDuration: 0.03) }
                    XCUIRemote.shared.press(.up, forDuration: 0.03)
                    Thread.sleep(forTimeInterval: delay)
                    XCUIRemote.shared.press(.down, forDuration: 0.03)
                }
            }
            Thread.sleep(forTimeInterval: 1.2)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "Reversal after \(Int(delay * 1000)) ms"
            add(shot)
            XCTAssertEqual(season.frame.midY, seasonY, accuracy: 2, "Reversal after \(delay)s")
            XCTAssertEqual(episode.frame.minY, episodeY, accuracy: 2, "Reversal after \(delay)s")
            XCTAssertTrue(app.frame.contains(episode.frame))
            if !season.hasFocus {
                assertSeriesRowFocused("Fixture Episode", in: app)
                XCUIRemote.shared.press(.up)
                XCTAssertTrue(season.hasFocus)
            }
        }
    }

    func testSingleCastMemberCannotBeSkippedForRelated() throws {
        try checkLowerRowEntry(arguments: ["--cast-single"])
    }

    func testEmptyRelatedRowDoesNotBlockCastEntry() throws {
        try checkLowerRowEntry(arguments: ["--related-empty"], hasRelated: false)
    }

    func testAbsentCastAllowsDirectEntryIntoSingleRelatedCard() throws {
        try checkLowerRowEntry(arguments: ["--cast-empty", "--related-single"], hasCast: false)
    }

    func testRapidPassThroughEpisodesPreservesTheBrowsedEpisode() throws {
        try checkLowerRowEntry(arguments: [], passesThroughHero: true)
    }

    private func checkLowerRowEntry(
        arguments: [String], hasCast: Bool = true, hasRelated: Bool = true, passesThroughHero: Bool = false
    ) throws {
        continueAfterFailure = false
        for style in ["system", "highlight", "outlined"] {
            let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            app.launchArguments = ["--episode-breadcrumb-fixture", "--series-navigation", "--\(style)"] + arguments
            app.launch()
            defer { app.terminate() }
            let play = app.buttons["detail-hero-play"]
            XCTAssertTrue(play.waitForExistence(timeout: 20))
            // Row navigation starts after the separately covered cinematic entrance.
            Thread.sleep(forTimeInterval: 2)
            let focus = NSPredicate(format: "hasFocus == true")
            XCTAssertEqual(XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: focus, object: play)], timeout: 10
            ), .completed)
            XCUIRemote.shared.press(.down)
            if app.buttons["Season 2"].hasFocus { XCUIRemote.shared.press(.down) }
            assertSeriesRowFocused("Fixture Episode", in: app)
            let nextRow = hasCast ? "Character" : "Related Show"
            XCTAssertTrue(app.descendants(matching: .any).matching(
                NSPredicate(format: "label CONTAINS %@", nextRow)
            ).firstMatch.waitForExistence(timeout: 10))
            var focused: XCUIElement { app.descendants(matching: .any).matching(focus).firstMatch }
            let horizontalMoves = passesThroughHero ? [0, 0, 3, 0] : [0, 2, 1, 5]
            var castMember = 1
            for (roundTrip, moves) in horizontalMoves.enumerated() {
                for _ in 0..<moves { XCUIRemote.shared.press(.right) }
                assertSeriesRowFocused("Fixture Episode", in: app)
                let episodeNumber = roundTrip < 2 ? 1 : 4
                let rememberedEpisode = "E\(episodeNumber) · Fixture Episode \(episodeNumber),"
                if passesThroughHero { assertSeriesRowFocused(rememberedEpisode, in: app) }
                XCUIRemote.shared.press(.down)
                assertSeriesRowFocused(nextRow, in: app)
                assertSeriesFocusVisible(in: app)
                if passesThroughHero {
                    XCTAssertEqual(focused.label, "Character \(castMember)")
                    for _ in 0..<(roundTrip % 3) {
                        XCUIRemote.shared.press(.right)
                        castMember += 1
                        XCTAssertEqual(focused.label, "Character \(castMember)")
                    }
                    XCUIRemote.shared.press(.up)
                    XCUIRemote.shared.press(.up)
                    XCUIRemote.shared.press(.up)
                    XCTAssertTrue(play.hasFocus, "Rapid Up must reach the hero.")
                    XCUIRemote.shared.press(.down)
                    if app.buttons["Season 2"].hasFocus { XCUIRemote.shared.press(.down) }
                    assertSeriesRowFocused(rememberedEpisode, in: app)
                    assertSeriesFocusVisible(in: app)
                    continue
                }
                XCUIRemote.shared.press(.up)
                assertSeriesRowFocused("Fixture Episode", in: app)
                assertSeriesFocusVisible(in: app)
            }
            if hasCast && hasRelated {
                XCUIRemote.shared.press(.down)
                assertSeriesRowFocused("Character", in: app)
                XCUIRemote.shared.press(.down)
                assertSeriesRowFocused("Related Show", in: app)
                XCUIRemote.shared.press(.up)
                assertSeriesRowFocused("Character", in: app)
                assertSeriesFocusVisible(in: app)
            }
        }
    }

    func testEpisodeCastDirectionsRevealTheFocusedRow() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--episode-breadcrumb-fixture", "--series-navigation"]
        app.launch()
        defer { app.terminate() }
        let play = app.buttons["detail-hero-play"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 2)
        let focus = NSPredicate(format: "hasFocus == true")
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: focus, object: play)], timeout: 10
        ), .completed)
        XCUIRemote.shared.press(.down)
        if app.buttons["Season 2"].hasFocus { XCUIRemote.shared.press(.down) }
        var focused: XCUIElement { app.descendants(matching: .any).matching(focus).firstMatch }
        assertSeriesRowFocused("Fixture Episode", in: app)
        XCTAssertTrue(app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "Character")
        ).firstMatch.waitForExistence(timeout: 10))
        for trip in 0..<4 {
            XCUIRemote.shared.press(.down)
            assertSeriesRowFocused("Character", in: app)
            assertSeriesFocusVisible(in: app)
            let person = trip == 0 ? 1 : 2
            XCTAssertEqual(focused.label, "Character \(person)")
            if trip == 0 {
                let attachment = XCTAttachment(screenshot: app.screenshot())
                attachment.name = "detail-cast-before-related"
                attachment.lifetime = .keepAlways
                add(attachment)
                XCUIRemote.shared.press(.right)
                XCTAssertEqual(focused.label, "Character 2")
            }
            XCUIRemote.shared.press(.up)
            assertSeriesRowFocused("Fixture Episode", in: app)
            assertSeriesFocusVisible(in: app)
        }
    }

    private func assertSeriesFocusVisible(
        in app: XCUIApplication, checkImmediately: Bool = false, file: StaticString = #filePath, line: UInt = #line
    ) {
        func focusIsVisible() -> Bool {
            guard let root = try? app.snapshot() else { return false }
            var nodes = [root]
            while let node = nodes.popLast() {
                if node.hasFocus { return !node.frame.isEmpty && root.frame.contains(node.frame) }
                nodes.append(contentsOf: node.children)
            }
            return false
        }
        // A single snapshot of a large detail tree can occupy most of the
        // predicate wait. Check the current frame before scheduling retries.
        if checkImmediately && focusIsVisible() { return }
        let visible = NSPredicate { _, _ in focusIsVisible() }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: visible, object: nil)], timeout: 3
        ), .completed, "The focused row must come fully onscreen.", file: file, line: line)
    }

    private func assertSeriesRowFocused(
        _ label: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let matches = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", label))
        let ownsFocus = matches.allElementsBoundByIndex.contains {
            $0.hasFocus || $0.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists
        }
        if !ownsFocus {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "series-navigation-missing-\(label)"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertTrue(ownsFocus, "Expected native focus in \(label)", file: file, line: line)
    }

    func testSequentialNativeLibraryDetailsNeverRetainADismissedPage() throws {
        try checkSequentialNativeDetails(waitForTrailer: false)
    }

    func testSequentialNativeLibraryTrailersBelongOnlyToTheCurrentDetail() throws {
        try checkSequentialNativeDetails(waitForTrailer: true)
    }

    private func checkSequentialNativeDetails(waitForTrailer: Bool) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--native-sidebar-home", "--library-detail-sequence"
        ]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        let routeDepth = app.staticTexts["detail-sequence-route-depth"]
        let pageDepth = app.staticTexts["detail-sequence-page-depth"]
        let trailerOwner = app.staticTexts["detail-sequence-trailer-owner"]
        let ready = NSPredicate { _, _ in
            app.descendants(matching: .any).matching(
                NSPredicate(format: "hasFocus == true AND label BEGINSWITH %@", "Fixture movie")
            ).firstMatch.exists
        }
        if app.buttons["Home"].firstMatch.hasFocus { XCUIRemote.shared.press(.select) }
        if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 3) != .completed {
            XCUIRemote.shared.press(.down)
        }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 10
        ), .completed)
        for visit in 0..<(waitForTrailer ? 4 : 8) {
            XCTAssertEqual(routeDepth.label, "0", "visit \(visit)")
            XCTAssertEqual(pageDepth.label, "0", "visit \(visit)")
            if visit > 0 { XCUIRemote.shared.press(visit.isMultiple(of: 2) ? .left : .right) }
            let card = app.descendants(matching: .any).matching(
                NSPredicate(format: "hasFocus == true AND label BEGINSWITH %@", "Fixture movie")
            ).firstMatch
            let title = card.label
            XCTAssertFalse(title.isEmpty)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.staticTexts["Detail fixture \(title)"].waitForExistence(timeout: 10))
            XCTAssertEqual(routeDepth.label, "1")
            XCTAssertEqual(pageDepth.label, "1")
            if waitForTrailer {
                let index = try XCTUnwrap(title.split(separator: " ").last)
                let playing = NSPredicate { _, _ in trailerOwner.label == "home-movie-\(index)" }
                XCTAssertEqual(XCTWaiter.wait(
                    for: [XCTNSPredicateExpectation(predicate: playing, object: nil)], timeout: 8
                ), .completed, "Only the currently opened movie may own the trailer.")
            }
            if visit.isMultiple(of: 2) { Thread.sleep(forTimeInterval: 1.5) }
            XCUIRemote.shared.press(.menu)
            let returned = NSPredicate { _, _ in routeDepth.label == "0" && pageDepth.label == "0" }
            let result = XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: returned, object: nil)], timeout: 5
            )
            if result != .completed {
                let tree = XCTAttachment(string: app.debugDescription)
                tree.name = "stale-detail-after-visit-\(visit)"
                tree.lifetime = .keepAlways
                add(tree)
                let image = XCTAttachment(screenshot: app.screenshot())
                image.name = "detail-return-visit-\(visit)"
                image.lifetime = .keepAlways
                add(image)
            }
            XCTAssertEqual(result, .completed, "Back must remove the real route, not only its picture.")
            XCTAssertEqual(trailerOwner.label, "none", "A library return must not keep the dismissed trailer.")
            assertFocused(title, in: app)
        }
    }

    func testTagGridReturnsFocusToTheSelectedCardAndTag() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--production-home-fixture", "--pinned-home", "--immersive-home", "--tag-browse"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        let remote = XCUIRemote.shared
        assertFocused("Fixture movie 0", in: app)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Detail fixture Fixture movie 0"].waitForExistence(timeout: 10))
        let adventure = app.buttons["Adventure"]
        for _ in 0..<10 where !adventure.hasFocus { remote.press(.down) }
        assertFocused("Adventure", in: app)
        remote.press(.right)
        assertFocused("Space travel", in: app)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "focused-tag"
        image.lifetime = .keepAlways
        add(image)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["home-row-browser-title"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["home-row-browser-title"].label, "Space travel")
        assertFocused("Fixture movie 1", in: app)
        remote.press(.right)
        assertFocused("Fixture movie 2", in: app)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Detail fixture Fixture movie 2"].waitForExistence(timeout: 10))
        remote.press(.menu)
        assertFocused("Fixture movie 2", in: app)
        remote.press(.menu)
        assertFocused("Space travel", in: app)
        remote.press(.left)
        assertFocused("Adventure", in: app)
    }

    func testRepeatedDetailVisitsReturnToTheSelectedHomeCard() {
        checkRepeatedDetailVisits(showcase: false)
    }

    func testShowcaseAcceptsDirectionsAfterReturningWithoutLosingPosition() {
        checkRepeatedDetailVisits(showcase: true)
    }

    func testTopTabsShowcaseKeepsRapidReturnLeftPressesInTheSameRow() throws {
        try checkRapidReturn(showcase: true)
    }

    func testTopTabsHeroKeepsRapidReturnLeftPressesInTheSameRow() throws {
        try checkRapidReturn(showcase: false)
    }

    func testPopulatedShowcaseKeepsRapidReturnLeftPressesInTheSameRow() throws {
        try checkRapidReturn(showcase: true, libraryRows: true)
    }

    func testProfilePopulatedShowcaseDetailReturns() throws {
        try checkRapidReturn(showcase: true, libraryRows: true, repetitions: 3)
    }

    private func checkRapidReturn(showcase: Bool, libraryRows: Bool = false, repetitions: Int = 1) throws {
        continueAfterFailure = false
        let attach = ProcessInfo.processInfo.environment["PLOZZ_PERFORMANCE_ATTACH"] == "1"
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--production-home-fixture", "--top-bar-home", "--return-focus-trace"]
        if showcase { app.launchArguments.append("--immersive-home") }
        if libraryRows {
            app.launchArguments += ["--progressive-library-rows", "--populated-home-return"]
        }
        if attach {
            XCTAssertEqual(app.state, .runningForeground, "The profiling runner owns the running fixture.")
        } else {
            app.launch()
        }
        defer { if !attach { app.terminate() } }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        let homeTab = app.buttons["top-navigation-home"]
        if homeTab.exists && homeTab.hasFocus { XCUIRemote.shared.press(.down) }
        if !showcase { XCUIRemote.shared.press(.down) }
        for _ in 0..<5 {
            if app.buttons["Fixture movie 0"].hasFocus { break }
            XCUIRemote.shared.press(.left)
        }
        assertFocused("Fixture movie 0", in: app)
        XCUIRemote.shared.press(.down)
        assertFocused("Fixture movie 24", in: app)
        if libraryRows {
            for index in [44, 64] {
                XCUIRemote.shared.press(.down)
                assertFocused("Fixture movie \(index)", in: app)
            }
        }
        let rowStart = libraryRows ? 64 : 24
        for _ in 0..<5 { XCUIRemote.shared.press(.right) }
        assertFocused("Fixture movie \(rowStart + 5)", in: app)
        for delay in libraryRows ? Array(repeating: 0.0, count: repetitions) : [0.15, 0.28, 0.4] {
            let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            let title = focused.label
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.staticTexts["Detail fixture \(title)"].waitForExistence(timeout: 10))
            Thread.sleep(forTimeInterval: 2)
            try withImmediateRemoteInput {
                print("PLZRETURN menu.begin epoch=\(Date().timeIntervalSince1970)")
                XCUIRemote.shared.press(.menu)
                print("PLZRETURN menu.end epoch=\(Date().timeIntervalSince1970)")
                Thread.sleep(forTimeInterval: delay)
                let started = ProcessInfo.processInfo.systemUptime
                for index in 0..<3 {
                    print("PLZRETURN left.begin index=\(index) epoch=\(Date().timeIntervalSince1970)")
                    XCUIRemote.shared.press(.left, forDuration: 0.02)
                    print("PLZRETURN left.end index=\(index) epoch=\(Date().timeIntervalSince1970)")
                }
                XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 0.8)
            }
            let next = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            XCTAssertTrue(next.exists)
            let index = try XCTUnwrap(Int(next.label.split(separator: " ").last ?? ""), app.debugDescription)
            XCTAssertTrue((rowStart..<(rowStart + 20)).contains(index),
                          "Only Left was pressed; native focus must remain in the source row.")
            let sourceIndex = try XCTUnwrap(Int(title.split(separator: " ").last ?? ""))
            XCTAssertLessThanOrEqual(index, sourceIndex, "Return input cannot move focus to the right.")
            XCUIRemote.shared.press(.left)
            assertFocused("Fixture movie \(index - 1)", in: app)
            for _ in 0..<(sourceIndex - index + 1) { XCUIRemote.shared.press(.right) }
            assertFocused(title, in: app)
        }
    }

    private func withImmediateRemoteInput(_ action: () throws -> Void) throws {
        // Runner-only: XCTest's idle wait would turn a rapid burst into settled
        // navigation. Restore the original implementation even if a press fails.
        let process = try XCTUnwrap(NSClassFromString("XCUIApplicationProcess"))
        let selector = NSSelectorFromString("waitForQuiescenceIncludingAnimationsIdle:isPreEvent:")
        let method = try XCTUnwrap(class_getInstanceMethod(process, selector))
        XCTAssertEqual(method_getNumberOfArguments(method), 4)
        guard method_getNumberOfArguments(method) == 4 else { return }
        let skip: @convention(block) (AnyObject, Bool, Bool) -> Void = { _, _, _ in }
        let replacement = imp_implementationWithBlock(skip)
        let original = method_setImplementation(method, replacement)
        defer {
            method_setImplementation(method, original)
            imp_removeBlock(replacement)
        }
        try action()
    }

    private func checkRepeatedDetailVisits(showcase: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--production-home-fixture", "--pinned-home"]
        if showcase { app.launchArguments.append("--immersive-home") }
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        if showcase {
            assertFocused("Fixture movie 0", in: app)
        } else {
            let hero = app.buttons["home-hero-action-row"]
            XCTAssertTrue(hero.waitForExistence(timeout: 20))
            XCTAssertTrue(hero.hasFocus)
            XCUIRemote.shared.press(.down)
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertFalse(app.buttons["Navigation"].isEnabled, "Navigation must start closed while Home receives focus.")
        XCUIRemote.shared.press(.down)
        Thread.sleep(forTimeInterval: 1)
        assertFocused("Fixture movie 24", in: app)
        XCUIRemote.shared.press(.right)
        XCUIRemote.shared.press(.right)
        assertFocused("Fixture movie 26", in: app)
        for visit in 0..<5 {
            if visit == 3 { XCUIRemote.shared.press(.left) }
            let index = visit < 3 ? 26 : 25
            let title = "Fixture movie \(index)"
            assertFocused(title, in: app)
            let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            let before = focused.frame
            XCUIRemote.shared.press(.select)
            let opened = app.staticTexts["Detail fixture \(title)"].waitForExistence(timeout: 10)
            if !opened {
                let hierarchy = XCTAttachment(string: app.debugDescription)
                hierarchy.name = "failed-detail-open"
                hierarchy.lifetime = .keepAlways
                add(hierarchy)
            }
            XCTAssertTrue(opened)
            Thread.sleep(forTimeInterval: 2)
            XCUIRemote.shared.press(.menu)
            assertFocused(title, in: app)
            let returned = focused.frame
            XCTAssertEqual(returned.minX, before.minX, accuracy: 2)
            XCTAssertEqual(returned.minY, before.minY, accuracy: 2)
            XCTAssertEqual(returned.width, before.width, accuracy: 2)
            XCTAssertEqual(returned.height, before.height, accuracy: 2)
            XCUIRemote.shared.press(.right)
            assertFocused("Fixture movie \(index + 1)", in: app)
            XCUIRemote.shared.press(.left)
            assertFocused(title, in: app)
            XCTAssertFalse(app.buttons["Navigation"].isEnabled)
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "home-focus-after-repeated-detail-visits"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testLongCastFocusVisitsEveryMemberInBothDirections() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--episode-breadcrumb-fixture", "--series-navigation", "--movie-browser",
                               "--long-cast", "--row-drift"]
        app.launch()
        defer { app.terminate() }
        let heading = app.staticTexts["Cast"]
        XCTAssertTrue(heading.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["detail-hero-play"].wait(for: \.hasFocus, toEqual: true, timeout: 10))
        XCUIRemote.shared.press(.down)
        assertSeriesRowFocused("Character 1", in: app)
        assertSeriesFocusVisible(in: app)
        let landing = heading.frame.minY

        // Recycled cards can expose initials or the role as focused. Compare
        // with the name in one snapshot so scrolling can't move it between reads.
        func checkMember(_ index: Int) {
            let identifier = "cast-name-actor-\(index)"
            let aligned = NSPredicate { _, _ in
                guard let root = try? app.snapshot() else { return false }
                var nodes = [root]
                var focus: CGRect?
                var name: CGRect?
                while let node = nodes.popLast() {
                    if node.hasFocus { focus = node.frame }
                    if node.identifier == identifier { name = node.frame }
                    nodes.append(contentsOf: node.children)
                }
                guard let focus, let name else { return false }
                return root.frame.contains(focus) && abs(focus.midX - name.midX) <= 2
            }
            XCTAssertEqual(XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: aligned, object: nil)], timeout: 3
            ), .completed, "Expected visible focus on cast member \(index)")
        }

        checkMember(1)
        for index in 2...24 {
            XCUIRemote.shared.press(.right)
            checkMember(index)
        }
        for index in (1..<24).reversed() {
            XCUIRemote.shared.press(.left)
            checkMember(index)
        }
        XCTAssertEqual(heading.frame.minY, landing, accuracy: 1)
        XCTAssertEqual(app.staticTexts["movie-open-drift"].value as? String, "0")
    }

    private func assertFocused(_ title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        let predicate = NSPredicate { _, _ in
            focused.exists && (focused.label == title || focused.staticTexts[title].exists)
        }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 5)
        if result != .completed {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "failed-return-focus-\(title)"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertEqual(result, .completed, "Expected focus on \(title)", file: file, line: line)
    }
}

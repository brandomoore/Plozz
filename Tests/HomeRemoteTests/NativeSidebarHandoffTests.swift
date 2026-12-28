import XCTest
import notify

@MainActor
final class NativeSidebarHandoffTests: XCTestCase {
    func testSearchCategoryRowScrollsAndFiltersWithTheRemote() throws {
        continueAfterFailure = false
        try inspectSearchTags(language: "fr", labels: ["Meilleurs résultats", "Films", "Séries TV", "Épisodes",
                                                      "Autres", "Distribution et équipe", "Pas dans votre bibliothèque"])
        try inspectSearchTags(language: "en", labels: ["Top Results", "Movies", "TV Shows", "Episodes",
                                                      "Other", "Cast & Crew", "Not in Your Library"])
    }

    private func inspectSearchTags(language: String, labels: [String]) throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        let resubmit = "com.thatcube.Plozz.test.search-tags.\(UUID().uuidString)"
        app.launchEnvironment["PLOZZ_FIXTURE_RESUBMIT_QUERY"] = resubmit
        app.launchArguments = ["--all-search-scopes", "-AppleLanguages", "(\(language))"]
        app.launch()
        defer { app.terminate() }
        let tags = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search-scope-'"))
        let buttons = ["topResults", "movies", "tvShows", "episodes", "other", "castAndCrew", "notInLibrary"].map {
            tags["search-scope-\($0)"]
        }
        let row = app.scrollViews["search-category-row"].firstMatch
        XCTAssertTrue(buttons[0].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(row.exists, app.debugDescription)
        let keyboard = app.keyboards.firstMatch.frame
        XCTAssertFalse(keyboard.isEmpty)
        let isGrid = keyboard.height > keyboard.width
        let viewport = row.frame.intersection(app.frame)
        XCTAssertFalse(viewport.isEmpty)
        XCTAssertFalse(viewport.intersects(keyboard), "The category row must not cover the keyboard")
        func capture(_ state: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "\(language) \(isGrid ? "grid" : "linear") tags - \(state)"
            shot.lifetime = .keepAlways
            add(shot)
        }
        XCTAssertTrue(viewport.contains(buttons[0].frame), "\(buttons[0].frame) outside \(viewport) at entry")
        capture("initial")
        let remote = XCUIRemote.shared
        for _ in 0..<9 where app.keyboards.firstMatch.hasFocus { remote.press(isGrid ? .right : .down) }
        let focusedTag = tags.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        if !focusedTag.exists { remote.press(.up) }
        XCTAssertTrue(buttons[0].wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        for index in buttons.indices {
            if index != 0 { remote.press(.right) }
            XCTAssertTrue(buttons[index].wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
            XCTAssertTrue(buttons[index].wait(for: \.isSelected, toEqual: true, timeout: 3), buttons[index].label)
            XCTAssertEqual(buttons[index].label, labels[index])
            XCTAssertEqual(buttons[index].frame.midY, row.frame.midY, accuracy: 3)
            XCTAssertTrue(viewport.insetBy(dx: -1, dy: -1).contains(buttons[index].frame), "\(buttons[index].label): \(buttons[index].frame) outside \(viewport)")
            if index == 0 { capture("first focused") }
        }
        capture("last category")
        XCTAssertTrue(app.buttons["War at Sea"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Warner Lane"].exists)
        remote.press(.down)
        assertFocused(app.buttons["War at Sea"], app: app)
        XCTAssertTrue(buttons[6].isSelected)
        remote.press(.up)
        XCTAssertTrue(buttons[6].wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        XCTAssertTrue(app.buttons["War at Sea"].exists)
        if !isGrid {
            remote.press(.up)
            XCTAssertTrue(app.keyboards.firstMatch.hasFocus, app.debugDescription)
            for _ in 0..<4 { remote.press(.left) }
            for _ in 0..<4 where app.keyboards.firstMatch.hasFocus { remote.press(.down) }
            XCTAssertTrue(buttons[6].wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
            XCTAssertTrue(app.buttons["War at Sea"].exists)
        }
        remote.press(.left)
        XCTAssertTrue(app.buttons["Warner Lane"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["War at Sea"].exists)
        for _ in 0..<4 { remote.press(.left) }
        XCTAssertTrue(buttons[1].wait(for: \.isSelected, toEqual: true, timeout: 3))
        remote.press(.down)
        XCTAssertEqual(notify_post(resubmit), UInt32(NOTIFY_STATUS_OK))
        XCTAssertTrue(buttons[0].wait(for: \.isSelected, toEqual: true, timeout: 3))
        XCTAssertTrue(app.buttons["Warner Lane"].waitForExistence(timeout: 3))
    }

    func testUnavailableImportedLinkShowsFailureOnPushedDetail() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--native-sidebar-detail-fixture", "--unavailable-external-title",
                               "-com.plozz.syncSetup.enabled", "NO", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        let card = app.buttons["Fixture movie 0"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30))
        if hasFocus(app.buttons["Home"].firstMatch, app: app) { XCUIRemote.shared.press(.right) }
        assertFocused(card, app: app)
        XCUIRemote.shared.press(.select)
        let open = app.buttons["detail-hero-play"].firstMatch
        assertFocused(open, app: app)
        XCTAssertTrue(open.label.contains("Open in Apple TV"), open.label)
        XCUIRemote.shared.press(.select)
        let alert = app.alerts["Couldn't Open Link"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        assertFocused(open, app: app)
    }

    func testEmptySearchBrowsePlacesFilterBesideFirstRailTitle() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--discover-fixture", "--embedded-discover", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        let filter = app.buttons.containing(.staticText, identifier: "Filter: All").firstMatch
        let heading = app.staticTexts.matching(NSPredicate(format: "label == 'Trending'")).firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(heading.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(filter.frame.midY, heading.frame.midY, accuracy: 6)
        XCTAssertGreaterThan(filter.frame.minX, heading.frame.maxX)
    }

    func testDiscoverNotInLibraryCanBeSelectedAndClearedWithRemote() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--discover-fixture", "--embedded-discover", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let label = NSPredicate(format: "elementType == %d AND label BEGINSWITH 'Filter:'",
                                XCUIElement.ElementType.staticText.rawValue)
        let filter = app.buttons.containing(label).firstMatch
        let focusedFilter = app.otherElements.containing(label).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        let owned = app.buttons["Title 1"].firstMatch
        let external = app.buttons["Title 2"].firstMatch

        func selectFilter(_ label: String) {
            XCTAssertTrue(filter.waitForExistence(timeout: 5), app.debugDescription)
            if !focusedFilter.exists {
                let focusedCard = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
                for _ in 0..<6 where focusedCard.exists && focusedCard.frame.maxX < filter.frame.minX {
                    remote.press(.right)
                }
                remote.press(.up)
            }
            XCTAssertTrue(focusedFilter.waitForExistence(timeout: 3), app.debugDescription)
            remote.press(.select)
            let item = app.cells.containing(NSPredicate(format: "label ==[c] %@", label)).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
            for _ in 0..<4 where !hasFocus(item, app: app) { remote.press(.down) }
            assertFocused(item, app: app, timeout: 3)
            remote.press(.select)
            if app.otherElements["Available now"].firstMatch.exists { remote.press(.menu) }
        }

        XCTAssertTrue(owned.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(external.waitForExistence(timeout: 10), app.debugDescription)
        selectFilter("Not in your library")
        XCTAssertTrue(owned.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(external.exists, app.debugDescription)
        XCTAssertFalse(app.buttons["Title 3"].firstMatch.exists, app.debugDescription)
        selectFilter("Clear Filters")
        XCTAssertTrue(owned.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(external.exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts["Filter: All"].exists, app.debugDescription)
    }

    func testAvailableNowReachesPopularMovieWithoutFocusingPlaceholders() {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--discover-fixture", "--embedded-discover", "--sparse-owned-discover",
                               "--exhausted-trending", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["No titles match these filters."].firstMatch.waitForExistence(timeout: 10))
        let movie = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "popularMovies 61")).firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testDictatedSearchOpensNativeResultsFromPushedHomeDetail() throws {
        try verifyDictatedSearch(fromPlayer: false)
    }

    func testDictatedSearchDismissesVideoPlayerAndOpensNativeResults() throws {
        try verifyDictatedSearch(fromPlayer: true)
    }

    private func verifyDictatedSearch(fromPlayer: Bool) throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let notification = "com.thatcube.Plozz.test.search.\(UUID().uuidString)"
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchEnvironment["PLOZZ_FIXTURE_DICTATED_SEARCH"] = notification
        app.launchArguments = ["--native-sidebar-detail-fixture", "-com.plozz.syncSetup.enabled", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Fixture movie 0"].firstMatch.waitForExistence(timeout: 30))
        if hasFocus(app.buttons["Home"].firstMatch, app: app) { XCUIRemote.shared.press(.right) }
        let focusedCard = app.buttons.matching(NSPredicate(format: "hasFocus == true AND label BEGINSWITH 'Fixture movie '")).firstMatch
        XCTAssertTrue(focusedCard.waitForExistence(timeout: 10), app.debugDescription)
        XCUIRemote.shared.press(.select)
        assertFocused(app.buttons["detail-hero-play"].firstMatch, app: app)
        if fromPlayer {
            XCUIRemote.shared.press(.select)
            // This catalog has no video file. The normal player cover still owns
            // its Retry action until the dictated search dismisses that cover.
            let retry = app.buttons.matching(NSPredicate(format: "label IN %@", ["Retry", "Try Again"])).firstMatch
            XCTAssertTrue(retry.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        }
        XCTAssertEqual(notify_post(notification), UInt32(NOTIFY_STATUS_OK))
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        // Some tvOS versions append a dictation hint to the field's AX value.
        let populated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@ OR value BEGINSWITH %@", "war", "war, "), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [populated], timeout: 10), .completed, app.debugDescription)
        XCTAssertTrue(app.buttons["War"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["detail-hero-play"].firstMatch.isHittable)
        if fromPlayer { XCTAssertFalse(app.buttons["Retry"].firstMatch.isHittable) }
        #else
        throw XCTSkip("Uses the simulator dictation handoff fixture.")
        #endif
    }

    func testSettingsOpensDirectlyFromPushedTitleDetail() throws {
        try selectFromPushedDetail("Settings", afterEntry: returnFromPlaybackToHome) { app in
            let playback = app.buttons["settings-section-playback"].firstMatch
            XCTAssertTrue(playback.waitForExistence(timeout: 3), app.debugDescription)
            XCTAssertTrue(playback.isHittable, app.debugDescription)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.buttons["settings-category-back"].waitForExistence(timeout: 3),
                          "Select must open the category without Back or another handoff. \(app.debugDescription)")
        }
    }

    /// Metadata Providers inside Artwork is a nested page: Back returns to Artwork
    /// and its button rather than to the Settings root.
    func testMetadataProvidersBackReturnsToArtwork() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--native-sidebar-detail-fixture", "--focus-trail", "-com.plozz.syncSetup.enabled", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let card = app.buttons["Fixture movie 0"].firstMatch
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), app.debugDescription)
        if hasFocus(app.buttons["Home"].firstMatch, app: app) { XCUIRemote.shared.press(.right) }
        assertFocused(card, app: app)
        XCUIRemote.shared.press(.left)
        for _ in 0..<10 where !hasFocus(settings, app: app) { XCUIRemote.shared.press(.down) }
        assertFocused(settings, app: app)
        XCUIRemote.shared.press(.select)

        func moveDown(to element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 5), app.debugDescription)
            for _ in 0..<20 where !hasFocus(element, app: app) { XCUIRemote.shared.press(.down) }
            assertFocused(element, app: app, timeout: 5)
        }
        moveDown(to: app.buttons["settings-section-appearance"].firstMatch)
        XCUIRemote.shared.press(.select)
        moveDown(to: app.buttons["settings-page-artwork"].firstMatch)
        XCUIRemote.shared.press(.select)
        let providers = app.buttons["artwork-metadata-providers"].firstMatch
        moveDown(to: providers)
        let providersFrame = providers.frame
        let artworkBack = app.buttons["settings-workspace-back"].firstMatch
        XCTAssertTrue(artworkBack.exists, app.debugDescription)
        let backFrame = artworkBack.frame
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["settings-category-back"].firstMatch.waitForExistence(timeout: 5)
                      || app.buttons["settings-workspace-back"].firstMatch.waitForExistence(timeout: 5),
                      app.debugDescription)
        XCTAssertFalse(providers.isHittable, "Metadata must cover Artwork. \(app.debugDescription)")
        let beforeBack = focusTrail(app).count
        XCUIRemote.shared.press(.menu)
        assertFocused(providers, app: app, timeout: 5)
        // Returning must hand focus straight to the source row: no frame on Back, no other row first.
        let returned = focusTrail(app).entries(after: beforeBack)
        let landed = returned.compactMap { $0 }
        XCTAssertFalse(landed.contains { backFrame.insetBy(dx: -8, dy: -8).contains(CGPoint(x: $0.midX, y: $0.midY)) },
                       "Back flashed focus on return: \(returned)")
        let first = try XCTUnwrap(landed.first, "No focus recorded after Back: \(returned)")
        XCTAssertTrue(providersFrame.insetBy(dx: -24, dy: -24).contains(CGPoint(x: first.midX, y: first.midY)),
                      "First focus after Back must be Metadata Providers \(providersFrame): \(returned)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Back from Metadata Providers"
        shot.lifetime = .keepAlways
        add(shot)
        #else
        throw XCTSkip("Requires an owned simulator and its FocusHost fixture.")
        #endif
    }

    func testSearchOpensDirectlyFromPushedTitleDetail() throws {
        try selectFromPushedDetail("Search") { app in
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 3), app.debugDescription)
            field.typeText("war")
            let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "War")).firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 10), app.debugDescription)
            let filters = app.segmentedControls.containing(.button, identifier: "Top Results").firstMatch
            XCTAssertTrue(filters.buttons["Episodes"].wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            XCTAssertFalse(filters.buttons["Other"].exists)
            XCUIRemote.shared.press(.down)
            let focusedFilter = filters.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
            XCTAssertTrue(focusedFilter.waitForExistence(timeout: 4), app.debugDescription)
            let capture = XCTAttachment(screenshot: app.screenshot())
            capture.name = "Search filters from keyboard"
            capture.lifetime = .keepAlways
            add(capture)
            XCUIRemote.shared.press(.right)
            assertFocused(filters.buttons["Movies"], app: app)
            XCUIRemote.shared.press(.select)
            XCUIRemote.shared.press(.down)
            XCTAssertTrue(app.buttons.matching(NSPredicate(
                format: "hasFocus == true AND label == 'War' AND value CONTAINS '2019'"
            )).firstMatch.waitForExistence(timeout: 4), app.debugDescription)
            XCTAssertFalse(app.buttons["The Show"].exists)
        }
    }

    private func returnFromPlaybackToHome(_ app: XCUIApplication, capture: (String) -> Void) {
        XCUIRemote.shared.press(.menu)
        let playback = app.buttons["settings-section-playback"].firstMatch
        XCTAssertTrue(playback.waitForExistence(timeout: 5) && playback.isHittable, app.debugDescription)
        XCTAssertFalse(app.buttons["settings-category-back"].exists)
        capture("Back from Playback")
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["Settings"].firstMatch, app: app)
        let home = app.buttons["Home"].firstMatch
        for _ in 0..<10 where !hasFocus(home, app: app) { XCUIRemote.shared.press(.up) }
        assertFocused(home, app: app)
        XCUIRemote.shared.press(.select)
        let play = app.buttons["detail-hero-play"].firstMatch
        let card = app.buttons["Fixture movie 0"].firstMatch
        // Returning to the prior tab must restore usable Home content; whether
        // the system retains the pushed detail isn't part of Settings entry.
        let homeContent = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.hasFocus(card, app: app)
                || (self.hasFocus(play, app: app) && app.staticTexts["Fixture movie 0"].exists)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [homeContent], timeout: 5), .completed, app.debugDescription)
        XCTAssertFalse(playback.isHittable)
        capture(hasFocus(card, app: app) ? "returned to Home card" : "returned to Home detail")
    }

    private func selectFromPushedDetail(
        _ destination: String, afterEntry: (XCUIApplication, (String) -> Void) -> Void = { _, _ in },
        check: (XCUIApplication) -> Void
    ) throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--native-sidebar-detail-fixture", "-com.plozz.syncSetup.enabled", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        func capture(_ step: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            let hierarchy = XCTAttachment(string: app.debugDescription)
            for (kind, attachment) in [("screen", image), ("hierarchy", hierarchy)] {
                attachment.name = "\(destination) - \(step) - \(kind)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
        let card = app.buttons["Fixture movie 0"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), app.debugDescription)
        if hasFocus(app.buttons["Home"].firstMatch, app: app) { XCUIRemote.shared.press(.right) }
        assertFocused(card, app: app)
        XCUIRemote.shared.press(.select)
        let play = app.buttons["detail-hero-play"].firstMatch
        assertFocused(play, app: app)
        capture("pushed detail")
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["Home"].firstMatch, app: app)
        let tab = app.buttons[destination].firstMatch
        for _ in 0..<10 where !hasFocus(tab, app: app) { XCUIRemote.shared.press(.down) }
        assertFocused(tab, app: app)
        capture("sidebar")
        XCUIRemote.shared.press(.select)
        capture("after selection")
        check(app)
        XCTAssertFalse(play.isHittable, "The pushed title must not cover \(destination).")
        capture("destination")
        afterEntry(app, capture)
        #else
        throw XCTSkip("Requires an owned simulator and its FocusHost fixture.")
        #endif
    }

    func testBackReturnsShowcaseToTopBeforeOpeningTheNativeSidebar() throws {
        try exerciseBackToTop(showsHero: true)
    }

    func testBackReturnsShowcaseToFirstRowWithoutHeroBeforeOpeningTheNativeSidebar() throws {
        try exerciseBackToTop(showsHero: false)
    }

    private func exerciseBackToTop(showsHero: Bool) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--production-home-fixture", "--native-sidebar-home"]
            + [showsHero ? "--hero-showcase-home" : "--immersive-home"]
        app.launch()
        defer { app.terminate() }
        let first = app.buttons[showsHero ? "home-hero-action-row" : "Fixture movie 0"]
        XCTAssertTrue(first.waitForExistence(timeout: 30))
        assertFocused(first, app: app)
        let initialFrame = first.frame
        for _ in 0..<3 { XCUIRemote.shared.press(.down) }
        let card = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND hasFocus == true", "Fixture movie "
        )).firstMatch
        XCTAssertTrue(card.exists, app.debugDescription)
        XCTAssertNotEqual(card.label, "Fixture movie 0")
        let cardLabel = card.label

        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Detail fixture \(cardLabel)"].waitForExistence(timeout: 10))
        XCUIRemote.shared.press(.menu)
        assertFocused(app.buttons[cardLabel], app: app)

        XCUIRemote.shared.press(.menu)
        assertFocused(first, app: app)
        XCTAssertFalse(hasFocus(app.buttons["Home"], app: app),
                       "The first Back returns to content, not navigation.")
        let screenshot = XCTAttachment(screenshot: try topContentScreenshot(app, showsHero: showsHero))
        screenshot.name = "Back restored Home top, hero \(showsHero)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        // After a detail pop, the transformed hero's accessibility frame can
        // differ from its painted position, which the screenshot checks above.
        if !showsHero {
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in abs(first.frame.minY - initialFrame.minY) < 1 },
                object: nil
            )], timeout: 5), .completed, "Back must reveal the full first row.")
        }

        XCUIRemote.shared.press(.menu)
        assertFocused(app.buttons["Home"], app: app)
        XCUIRemote.shared.press(.right)
        assertFocused(first, app: app)
    }

    func testSelectingActiveHomeReturnsFromDeepShowcaseRowsToFeaturedHero() throws {
        try exerciseHomeReselection(layout: ["--hero-showcase-home"], showsHero: true)
    }

    func testSelectingActiveHomeReturnsFromClassicRowsToFeaturedHero() throws {
        try exerciseHomeReselection(layout: [], showsHero: true)
    }

    func testSelectingActiveHomeReturnsToFirstRowWithoutHero() throws {
        for layout in [["--immersive-home"], ["--hero-disabled-home"]] {
            try exerciseHomeReselection(layout: layout, showsHero: false)
        }
    }

    func testRightReturnsToShowcaseWithoutReactivatingHome() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--production-home-fixture", "--native-sidebar-home", "--hero-showcase-home"]
        app.launch()
        defer { app.terminate() }
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 30))
        if !hasFocus(hero, app: app) { XCUIRemote.shared.press(.right) }
        assertFocused(hero, app: app)
        for _ in 0..<3 { XCUIRemote.shared.press(.down) }
        for _ in 0..<6 {
            if hasFocus(app.buttons["Home"], app: app) { break }
            XCUIRemote.shared.press(.left)
        }
        assertFocused(app.buttons["Home"], app: app)
        let activations = app.staticTexts["native-production-selection-count"].label
        XCUIRemote.shared.press(.right)
        let focusedRow = NSPredicate { _, _ in
            app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH %@ AND hasFocus == true", "Fixture movie "
            )).firstMatch.exists
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: focusedRow, object: nil
        )], timeout: 5), .completed, app.debugDescription)
        XCTAssertFalse(hero.isHittable, "Right returns to browsing; only Select resets the featured stage.")
        XCTAssertEqual(app.staticTexts["native-production-selection-count"].label, activations)
    }

    private func exerciseHomeReselection(layout: [String], showsHero: Bool) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--production-home-fixture", "--native-sidebar-home"] + layout
        app.launch()
        defer { app.terminate() }
        let first = app.buttons[showsHero ? "home-hero-action-row" : "Fixture movie 0"]
        XCTAssertTrue(first.waitForExistence(timeout: 30), app.debugDescription)
        if !hasFocus(first, app: app) { XCUIRemote.shared.press(.right) }
        if !showsHero && !hasFocus(first, app: app) { XCUIRemote.shared.press(.left) }
        assertFocused(first, app: app, timeout: 15)
        let initialFrame = first.frame
        let initialImage = XCTAttachment(screenshot: try topContentScreenshot(app, showsHero: showsHero))
        initialImage.name = "Native Home initial \(layout)"
        initialImage.lifetime = .keepAlways
        add(initialImage)
        let focusedCard = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND hasFocus == true", "Fixture movie "
        )).firstMatch
        for cycle in 0..<2 {
            for _ in 0..<3 { XCUIRemote.shared.press(.down) }
            XCTAssertTrue(focusedCard.exists, app.debugDescription)
            XCTAssertNotEqual(focusedCard.label, "Fixture movie 0")

            for _ in 0..<6 {
                if hasFocus(app.buttons["Home"], app: app) { break }
                XCUIRemote.shared.press(.left)
            }
            assertFocused(app.buttons["Home"], app: app)
            let activations = app.staticTexts["native-production-selection-count"].label
            XCUIRemote.shared.press(.select)
            assertFocused(first, app: app)
            XCTAssertNotEqual(app.staticTexts["native-production-selection-count"].label, activations)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in abs(first.frame.minY - initialFrame.minY) < 1 },
                object: nil
            )], timeout: 5), .completed, "Reselecting Home must reveal its full top content.")
            let attachment = XCTAttachment(screenshot: try topContentScreenshot(app, showsHero: showsHero))
            attachment.name = "Native Home reselection \(layout) cycle=\(cycle)"
            attachment.lifetime = .keepAlways
            add(attachment)
            if layout.contains("--hero-showcase-home") {
                XCUIRemote.shared.press(.down)
                assertFocused(app.buttons["Fixture movie 0"], app: app)
            }
        }
    }

    private func topContentScreenshot(_ app: XCUIApplication, showsHero: Bool) throws -> XCUIScreenshot {
        guard showsHero else { return app.screenshot() }
        let deadline = Date().addingTimeInterval(5)
        var screenshot = app.screenshot()
        repeat {
            let image = try XCTUnwrap(screenshot.image.cgImage)
            // Sample the white focused Play pill, not the title: cached artwork
            // can replace the fixture title with a colored logo.
            let controls = try XCTUnwrap(image.cropping(to: CGRect(
                x: Double(image.width) * 0.03, y: Double(image.height) * 0.72,
                width: Double(image.width) * 0.17, height: Double(image.height) * 0.09
            )))
            var pixels = [UInt8](repeating: 0, count: controls.width * controls.height * 4)
            try pixels.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(
                    data: bytes.baseAddress, width: controls.width, height: controls.height,
                    bitsPerComponent: 8, bytesPerRow: controls.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                        | CGBitmapInfo.byteOrder32Big.rawValue
                ))
                context.draw(controls, in: CGRect(x: 0, y: 0, width: controls.width, height: controls.height))
            }
            let brightPixels = stride(from: 0, to: pixels.count, by: 4).filter {
                pixels[$0] > 200 && pixels[$0 + 1] > 200 && pixels[$0 + 2] > 200
            }.count
            if brightPixels > 500 {
                return screenshot
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            screenshot = app.screenshot()
        } while Date() < deadline
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "Missing rendered Home hero"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTFail("The hero controls must be visible, not merely a focused transparent action row.")
        return screenshot
    }

    func testProductionHomeDoesNotReclaimFocusDuringNativeSidebarSelection() {
        exerciseProductionHome(enterUsing: .select)
    }

    func testRightReturnsToProductionHomeWithoutSelectingTheHighlightedTab() {
        exerciseProductionHome(enterUsing: .right)
    }

    private func exerciseProductionHome(enterUsing button: XCUIRemote.Button) {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--production-home-fixture", "--native-sidebar-home"]
        app.launchEnvironment["PLZHFOCUS_STDOUT"] = "1"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 15), app.debugDescription)
        if !hasFocus(hero, app: app) { XCUIRemote.shared.press(.right) }
        assertFocused(hero, app: app)
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["Home"], app: app)
        XCUIRemote.shared.press(.playPause)
        XCTAssertEqual(app.staticTexts["native-production-armed"].label, "settings")
        XCUIRemote.shared.press(.down)
        assertFocused(app.buttons["Settings"], app: app)
        XCUIRemote.shared.press(button)
        if button == .right {
            assertFocused(hero, app: app)
            XCTAssertFalse(app.buttons["native-production-settings"].exists)
            XCTAssertEqual(app.staticTexts["native-production-premature-focus"].label, "1",
                           "The recorder must detect the intentional return to Home.")
            return
        }
        let destination = app.buttons["native-production-settings"]
        XCTAssertTrue(destination.waitForExistence(timeout: 10), app.debugDescription)
        assertFocused(destination, app: app)
        XCTAssertEqual(app.staticTexts["native-production-premature-focus"].label, "0", app.debugDescription)
    }

    func testNativeSidebarDoesNotVisitOutgoingContentWhenSelectingAnotherPage() {
        exerciseNativeSidebar(enterUsing: .select)
    }

    func testRightReturnsToCurrentNativePageWithoutSelectingTheHighlightedTab() {
        exerciseNativeSidebar(enterUsing: .right)
    }

    private func exerciseNativeSidebar(enterUsing button: XCUIRemote.Button) {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--native-sidebar-handoff-fixture"]
        app.launch()
        defer { app.terminate() }

        let home = app.buttons["native-page-home"]
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        if !hasFocus(home, app: app) { XCUIRemote.shared.press(.right) }
        assertFocused(home, app: app)
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["Home"], app: app)
        XCUIRemote.shared.press(.playPause)
        XCUIRemote.shared.press(.down)
        assertFocused(app.buttons["Settings"], app: app)
        XCUIRemote.shared.press(button)
        if button == .right {
            assertFocused(home, app: app)
            XCTAssertFalse(app.buttons["native-page-settings"].exists)
            XCTAssertEqual(app.staticTexts["native-premature-focus-home"].label, "1")
            return
        }

        let settings = app.buttons["native-page-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        assertFocused(settings, app: app)
        XCTAssertEqual(app.staticTexts["native-premature-focus-settings"].label, "0", app.debugDescription)
        XCTAssertEqual(app.staticTexts["native-unpresented-focus-settings"].label, "0",
                       "Destination focus must wait for appearance and a rendered frame.")
        XCTAssertEqual(app.staticTexts["native-handoff-status"].label, "ready")

        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["Settings"], app: app)
        XCUIRemote.shared.press(.playPause)
        XCUIRemote.shared.press(.up)
        assertFocused(app.buttons["Home"], app: app)
        XCUIRemote.shared.press(.select)
        assertFocused(home, app: app)
        XCTAssertEqual(app.staticTexts["native-premature-focus-home"].label, "0")
        XCTAssertEqual(app.staticTexts["native-unpresented-focus-home"].label, "0")
        XCTAssertEqual(app.staticTexts["native-handoff-status"].label, "ready")

        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["Home"], app: app)
        XCUIRemote.shared.press(.select)
        assertFocused(home, app: app)
        XCTAssertEqual(app.staticTexts["native-handoff-status"].label, "ready")
    }

    /// Focus history from the fixture's `--focus-trail` recorder: total count plus recent frames.
    private struct FocusTrail {
        let count: Int
        let recent: [CGRect?]

        /// Entries recorded after `count` had been reached, oldest first.
        func entries(after previous: Int) -> [CGRect?] {
            Array(recent.suffix(max(0, min(recent.count, count - previous))))
        }
    }

    private func focusTrail(_ app: XCUIApplication) -> FocusTrail {
        let text = app.staticTexts["focus-trail"].firstMatch.label
        let parts = text.split(separator: "#", maxSplits: 1).map(String.init)
        let recent = (parts.count > 1 ? parts[1] : "").split(separator: "|").map { entry -> CGRect? in
            entry == "none" ? nil : NSCoder.cgRect(for: String(entry))
        }
        return FocusTrail(count: Int(parts.first ?? "") ?? 0, recent: recent)
    }

    private func assertFocused(
        _ element: XCUIElement, app: XCUIApplication, timeout: TimeInterval = 15,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let expected = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(element, app: app) },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: timeout), .completed,
                       app.debugDescription, file: file, line: line)
    }

    private func hasFocus(_ element: XCUIElement, app: XCUIApplication) -> Bool {
        guard element.exists else { return false }
        if element.hasFocus { return true }
        let identifier = element.identifier.isEmpty ? element.label : element.identifier
        return app.cells.containing(.button, identifier: identifier)
            .matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists
    }
}

import XCTest
import Vision
import UIKit

@MainActor
final class SettingsInteractionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
    }

    override func tearDown() {
        if let testRun, testRun.failureCount > 0, app.state == .runningForeground {
            capture("failure")
        }
        app.terminate()
        app = nil
        super.tearDown()
    }

    func testSettingsTabKeepsTheCurrentPageAndNavigationStack() {
        verifyNavigationRetention(directPresentation: false)
    }

    func testReselectingSearchFocusesTheExistingField() {
        for opaque in [false, true] {
            launchNavigation(arguments: ["--navigation-scroll-fixture"] + (opaque ? ["--opaque-navigation"] : []))
            let search = app.buttons.matching(NSPredicate(format: "label == %@", "Search")).firstMatch
            XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
            search.tap()
            let field = app.textFields["Search your libraries"]
            XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertFalse(app.keyboards.firstMatch.exists)
            search.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
            field.typeText("navigation")
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
                .withOffset(CGVector(dx: 0, dy: 40)).tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            search.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            XCTAssertEqual(field.value as? String, "navigation")
            // The system keyboard covers the compact native tab bar.
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
                .withOffset(CGVector(dx: 0, dy: 40)).tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            app.buttons.matching(NSPredicate(format: "label == %@", "Downloads")).firstMatch.tap()
            XCTAssertTrue(app.buttons["Download Settings"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            search.tap()
            XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertFalse(app.keyboards.firstMatch.exists)
            XCTAssertEqual(field.value as? String, "navigation")
            app.terminate()
        }
    }

    func testRetappingNavigationScrollsThePageToTopWithoutResettingOtherTabs() throws {
        for opaque in [false, true] {
            launchNavigation(arguments: ["--navigation-scroll-fixture"] + (opaque ? ["--opaque-navigation"] : []))
            let movies = app.buttons.matching(NSPredicate(format: "label == %@", "Movies")).firstMatch
            XCTAssertTrue(movies.waitForExistence(timeout: 10), app.debugDescription)
            movies.tap()
            let browse = app.buttons["library-mode-titles"]
            XCTAssertTrue(browse.waitForExistence(timeout: 5))
            browse.tap()
            let first = app.staticTexts["Navigation item 01"].firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 10), app.debugDescription)
            let originalY = first.frame.minY
            scrollPageDown()
            XCTAssertFalse(first.isHittable)
            let retained = try XCTUnwrap(app.staticTexts.matching(
                NSPredicate(format: "label BEGINSWITH %@", "Navigation item")
            ).allElementsBoundByIndex.first { $0.isHittable })
            let retainedLabel = retained.label
            let retainedY = retained.frame.minY

            let search = app.buttons.matching(NSPredicate(format: "label == %@", "Search")).firstMatch
            search.tap()
            let field = app.textFields["Search your libraries"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText("navigation")
            let searchFirst = app.staticTexts["Search Navigation item 01"].firstMatch
            XCTAssertTrue(searchFirst.waitForExistence(timeout: 10))
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
                .withOffset(CGVector(dx: 0, dy: 40)).tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            let searchY = searchFirst.frame.minY
            scrollPageDown()
            XCTAssertFalse(searchFirst.isHittable)
            search.tap()
            XCTAssertTrue(searchFirst.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            XCTAssertEqual(searchFirst.frame.minY, searchY, accuracy: 2)
            XCTAssertEqual(field.value as? String, "navigation")

            field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
                .withOffset(CGVector(dx: 0, dy: 40)).tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            movies.tap()
            let restored = app.staticTexts[retainedLabel].firstMatch
            XCTAssertTrue(restored.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertEqual(restored.frame.minY, retainedY, accuracy: 2)
            movies.tap()
            XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            XCTAssertEqual(first.frame.minY, originalY, accuracy: 2)
            capture("navigation-retap-\(opaque ? "opaque" : "native")")
            app.terminate()
        }
    }

    private func scrollPageDown() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(
                withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)
            ))
    }

    func testOpaqueNavigationPreservesSettingsBackAndTabActions() {
        verifyNavigationRetention(
            directPresentation: false, settingsFirst: true, arguments: ["--opaque-navigation"]
        )
        XCTAssertFalse(app.tabBars.firstMatch.isHittable)
        let search = app.buttons.matching(NSPredicate(format: "label == %@", "Search")).firstMatch
        XCTAssertTrue(search.isHittable)
        search.tap()
        XCTAssertTrue(app.textFields["Search your libraries"].waitForExistence(timeout: 5))
        capture("opaque-search-navigation")
        app.buttons.matching(NSPredicate(format: "label == %@", "Downloads")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Download Settings"].waitForExistence(timeout: 5))
        app.buttons["Download Settings"].tap()
        XCTAssertTrue(app.buttons["BackButton"].waitForExistence(timeout: 5))
        let edge = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        let destination = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        edge.press(forDuration: 0.1, thenDragTo: destination)
        XCTAssertTrue(app.buttons["Download Settings"].waitForExistence(timeout: 5),
                      "Opaque Back styling must preserve the native edge-swipe gesture.")
    }

    func testLiquidGlassToggleRestoresNativeTabsWithoutLosingPushedPage() {
        launchNavigation(settingsFirst: true, arguments: ["--opaque-navigation"])
        let downloads = app.buttons.matching(NSPredicate(format: "label == %@", "Downloads")).firstMatch
        XCTAssertTrue(downloads.waitForExistence(timeout: 10))
        downloads.tap()
        app.buttons["Download Settings"].tap()
        XCTAssertTrue(app.buttons["BackButton"].waitForExistence(timeout: 5))
        for value in ["On", "Off"] {
            app.buttons.matching(NSPredicate(format: "label == %@", "Settings")).firstMatch.tap()
            let appearance = categoryButton("Appearance")
            reveal(appearance, settingsMenu: true)
            appearance.tap()
            let glass = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Liquid Glass")).firstMatch
            reveal(glass)
            glass.tap()
            app.buttons[value].tap()
            app.buttons["BackButton"].firstMatch.tap()
            app.buttons["Close"].tap()
            XCTAssertTrue(app.buttons["BackButton"].waitForExistence(timeout: 5))
            XCTAssertEqual(app.tabBars.firstMatch.isHittable, value == "On")
            capture("live-liquid-glass-\(value.lowercased())")
        }
        app.buttons["BackButton"].tap()
        XCTAssertTrue(app.buttons["Download Settings"].waitForExistence(timeout: 5))
    }

    func testOpaqueNavigationKeepsOverflowDestinationsReachable() {
        launchNavigation(settingsInMore: true, arguments: ["--opaque-navigation", "--navigation-destination", "downloads"])
        let overflow = app.scrollViews["opaque-navigation-overflow"]
        XCTAssertTrue(overflow.waitForExistence(timeout: 10))
        XCTAssertLessThan(overflow.frame.height, 120, "Overflow must not consume the page's height.")
        let settings = app.buttons.matching(NSPredicate(format: "label == %@", "Settings")).firstMatch
        for _ in 0..<6 where !settings.isHittable { overflow.swipeLeft() }
        XCTAssertTrue(settings.isHittable)
        settings.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
        let navigation = categoryButton("App navigation")
        reveal(navigation, settingsMenu: true, fullyVisible: true)
        navigation.tap()
        XCTAssertTrue(app.descendants(matching: .any)["navigation-tab-preview"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["navigation-more-divider"].exists)
        app.navigationBars["App navigation"].buttons["BackButton"].tap()
        app.buttons["Close"].tap()
        let downloads = app.buttons.matching(NSPredicate(format: "label == %@", "Downloads")).firstMatch
        for _ in 0..<6 where !downloads.isHittable { overflow.swipeRight() }
        XCTAssertTrue(downloads.isHittable)
        downloads.tap()
        XCTAssertTrue(app.buttons["Download Settings"].waitForExistence(timeout: 5))
        capture("opaque-navigation-overflow")
    }

    func testSettingsClosePreservesNestedNativeBackNavigation() {
        launchNavigation()
        let open = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Settings for "
        )).firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        let close = app.buttons["Close"]
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let playback = categoryButton("Playback")
        reveal(playback, settingsMenu: true)
        playback.tap()
        let advanced = app.buttons["playback-advanced"]
        reveal(advanced)
        advanced.tap()
        XCTAssertTrue(app.navigationBars["Advanced"].waitForExistence(timeout: 5))
        let back = app.buttons["BackButton"].firstMatch
        XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        capture("settings-native-nested-back")
        back.tap()
        XCTAssertTrue(app.navigationBars["Playback"].waitForExistence(timeout: 5))
        if !close.exists {
            XCTAssertTrue(back.isHittable)
            back.tap()
        }
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        capture("settings-native-close")
        close.tap()
        XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(close.exists)
    }

    func testTabletSidebarSwitchesCategoriesFromPushedSettingsPages() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        launchNavigation(directPresentation: true)
        app.buttons["fixture-open-settings"].tap()
        for (category, child, childTitle, next) in [
            ("Playback", "playback-advanced", "Advanced", "Subtitles"),
            ("Appearance", "appearance-cards", "Cards", "Playback"),
            ("Movie & show details", "detail-trailers-music", "Trailers & theme music", "Appearance")
        ] {
            let source = categoryButton(category)
            reveal(source, settingsMenu: true, towardTop: true)
            source.tap()
            XCTAssertTrue(app.navigationBars[category].waitForExistence(timeout: 5))
            let link = app.buttons[child]
            reveal(link)
            link.tap()
            XCTAssertTrue(app.navigationBars[childTitle].waitForExistence(timeout: 5))
            let destination = categoryButton(next)
            reveal(destination, settingsMenu: true, towardTop: true)
            destination.tap()
            XCTAssertTrue(app.navigationBars[next].waitForExistence(timeout: 5),
                          "The sidebar must replace a pushed page without requiring Back. \(app.debugDescription)")
            XCTAssertFalse(app.navigationBars[childTitle].exists)
            XCTAssertFalse(app.navigationBars[next].buttons["BackButton"].exists,
                           "A category change must discard the previous category's child stack.")
        }
    }

    func testTabletSidebarDiscardsMultiplePushedPages() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        openSettingsPage("Playback")
        let advanced = app.buttons["playback-advanced"]
        reveal(advanced)
        advanced.tap()
        XCTAssertTrue(app.navigationBars["Advanced"].waitForExistence(timeout: 5))
        app.buttons["playback-external-player"].tap()
        XCTAssertTrue(app.navigationBars["External player"].waitForExistence(timeout: 5))
        button("Custom player").tap()
        XCTAssertTrue(app.navigationBars["Custom player"].waitForExistence(timeout: 5))
        categoryButton("Appearance").tap()
        XCTAssertTrue(app.navigationBars["Appearance"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Custom player"].exists)
        categoryButton("Playback").tap()
        XCTAssertTrue(app.navigationBars["Playback"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Playback"].buttons["BackButton"].exists)
    }

    func testDisclosureRowsIncludeTheirPaddedCorners() {
        launch()
        for bottom in [false, true] {
            for trailing in [false, true] {
                let cards = app.buttons["appearance-cards"]
                XCTAssertTrue(cards.waitForExistence(timeout: 5))
                XCTAssertGreaterThanOrEqual(cards.frame.height, 44)
                cards.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                    dx: trailing ? cards.frame.width - 3 : 3,
                    dy: bottom ? cards.frame.height - 3 : 3
                )).tap()
                XCTAssertTrue(app.navigationBars["Cards"].waitForExistence(timeout: 5))
                app.navigationBars.buttons["BackButton"].tap()
            }
        }
    }

    func testCompositeCardTargetsAreLargeAndSeparate() {
        for arguments in [[], ["--large-text"]] {
            launch(arguments: arguments)
            app.buttons["appearance-cards"].tap()
            let labels = app.buttons["card-label-picker"]
            let customize = app.buttons["card-label-customization"]
            reveal(labels, fullyVisible: true)
            XCTAssertGreaterThanOrEqual(labels.frame.height, 44)
            XCTAssertGreaterThanOrEqual(customize.frame.height, 44)
            XCTAssertLessThanOrEqual(labels.frame.maxY, customize.frame.minY)
            labels.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: 3, dy: 3)).tap()
            XCTAssertTrue(app.buttons["card-labels-off"].waitForExistence(timeout: 5))
            app.buttons["card-labels-off"].tap()
            XCTAssertTrue(app.navigationBars["Cards"].exists)
            customize.tap()
            let choice = app.buttons["card-label-view-home"]
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            // Native List can report the menu container across the split view.
            // Its nested button is the actual visible trigger.
            let trigger = choice.buttons.firstMatch
            XCTAssertTrue(trigger.exists)
            XCTAssertGreaterThanOrEqual(trigger.frame.height, 44)
            trigger.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: 3, dy: 3)).tap()
            XCTAssertTrue(app.buttons["On"].waitForExistence(timeout: 5))
            app.buttons["On"].tap()
            XCTAssertEqual(choice.value as? String, "On")
            app.terminate()
        }
    }

    func testExternalPlayerMenuIncludesItsCornersAndPreservesAvailability() {
        openSettingsPage("Playback")
        let advanced = app.buttons["playback-advanced"]
        reveal(advanced)
        advanced.tap()
        app.buttons["playback-external-player"].tap()
        let menu = app.buttons["external-player-selection"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        let trigger = menu.buttons.firstMatch
        XCTAssertTrue(trigger.exists)
        XCTAssertGreaterThanOrEqual(trigger.frame.height, 44)
        trigger.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 3, dy: 3)).tap()
        let builtIn = app.buttons["external-player-builtIn"]
        XCTAssertTrue(builtIn.waitForExistence(timeout: 5))
        for id in ["external-player-infuse", "external-player-vlc"] {
            let option = app.buttons[id]
            if option.exists && option.label.contains("not installed") {
                XCTAssertFalse(option.isEnabled)
            }
        }
        builtIn.tap()
        XCTAssertTrue(app.navigationBars["External player"].exists)
        XCTAssertEqual(menu.value as? String, "Plozz")
    }

    func testPhoneSettingsTitleScrollsIntoNavigationBar() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        launchNavigation(directPresentation: true)
        app.buttons["fixture-open-settings"].tap()
        let list = app.scrollViews.containing(.button, identifier: "settings-category-playback").firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        let title = list.staticTexts["settings-expanded-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let expanded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            title.frame.height > 30 && title.frame.minY >= list.frame.minY + 16
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 5), .completed, app.debugDescription)
        let expandedHeight = title.frame.height
        XCTAssertGreaterThan(expandedHeight, 30)
        XCTAssertGreaterThanOrEqual(title.frame.minY, list.frame.minY + 16)
        capture("settings-title-expanded")
        list.swipeUp()
        let inlineTitle = app.navigationBars["Settings"].staticTexts["Settings"].firstMatch
        let collapsed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            inlineTitle.exists && inlineTitle.frame.height < expandedHeight && inlineTitle.frame.height < 30
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [collapsed], timeout: 5), .completed, app.debugDescription)
        capture("settings-title-collapsed")
        list.swipeDown()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            title.isHittable && title.frame.minY >= list.frame.minY + 16
        }, object: nil)], timeout: 5), .completed, app.debugDescription)
    }

    func testTabletSettingsSearchStaysVisibleWhenScrolling() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        launchNavigation(directPresentation: true)
        app.buttons["fixture-open-settings"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(field.isHittable)
        XCTAssertFalse(app.navigationBars.staticTexts["Settings"].exists)
        XCTAssertFalse(app.staticTexts["settings-expanded-title"].exists)
        capture("settings-sidebar-search")
        app.scrollViews.containing(.button, identifier: "settings-category-playback").firstMatch.swipeUp()
        XCTAssertTrue(field.isHittable)
        XCTAssertFalse(app.navigationBars.staticTexts["Settings"].exists)
    }

    func testSettingsSearchFindsSynonymsAndReturnsToResults() throws {
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        defer { XCUIDevice.shared.orientation = .portrait }
        launchNavigation(directPresentation: true)
        app.buttons["fixture-open-settings"].tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 3) {
            app.buttons["Search"].tap()
        }
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertGreaterThan(field.frame.midY, app.frame.midY, "Use the native bottom search field.")
        }
        field.tap()
        field.typeText("resume playback")
        let result = app.buttons["settings-search-result-ask-before-resuming"]
        XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
        capture("settings-search-results")
        result.tap()
        let target = app.switches["playback-ask-before-resuming"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertTrue(target.isHittable, "Search must reveal the control, not only open Playback.")
        XCTAssertGreaterThanOrEqual(target.frame.minY, app.navigationBars["Playback"].frame.maxY,
                                    "The complete control must clear the navigation header.")
        capture("settings-search-landed")
        if UIDevice.current.userInterfaceIdiom == .phone {
            app.buttons["BackButton"].tap()
        } else {
            XCTAssertEqual(field.value as? String, "resume playback")
        }
        XCTAssertTrue(result.waitForExistence(timeout: 5), "Back must keep the query and results.")
    }

    func testSettingsSearchOpensHeroAndPreservesItsDisabledState() {
        launchNavigation(directPresentation: true)
        app.buttons["fixture-open-settings"].tap()
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2) { app.buttons["Search"].tap() }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("hero")
        let result = app.buttons["settings-search-result-hero-enabled"]
        let background = app.buttons["settings-search-result-detail-background"]
        XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(background.exists)
        XCTAssertLessThan(result.frame.minY, background.frame.minY)
        capture("settings-search-hero-results")
        result.tap()

        let enabled = app.switches["hero-enabled"]
        XCTAssertTrue(enabled.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(enabled.isHittable)
        XCTAssertTrue(app.navigationBars["Hero"].exists)
        capture("settings-search-hero-page")
        if enabled.value as? String == "1" { enabled.tap() }
        XCTAssertEqual(enabled.value as? String, "0")
        XCTAssertFalse(app.buttons["hero-settings-titles"].exists)

        if UIDevice.current.userInterfaceIdiom == .phone { app.buttons["BackButton"].tap() }
        if UIDevice.current.userInterfaceIdiom == .phone {
            let results = app.collectionViews["settings-search-results"]
            results.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
                .press(forDuration: 0.05, thenDragTo: results.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)
                ))
        }
        background.tap()
        XCTAssertTrue(app.navigationBars["Trailers & theme music"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["detail-background"].label, "Autoplay on detail pages")
        XCTAssertEqual(app.switches["hero-trailers"].label, "Autoplay in Home hero")
        if UIDevice.current.userInterfaceIdiom == .phone { app.buttons["BackButton"].tap() }
        if UIDevice.current.userInterfaceIdiom == .phone {
            app.collectionViews["settings-search-results"].swipeDown()
        }
        result.tap()
        XCTAssertTrue(enabled.waitForExistence(timeout: 5))
        XCTAssertTrue(enabled.isHittable)
        XCTAssertEqual(enabled.value as? String, "0", "Finding Hero must not enable it.")
        enabled.tap()
        let sources = app.buttons["hero-settings-titles"]
        XCTAssertTrue(sources.waitForExistence(timeout: 5))
        if !sources.isHittable {
            app.scrollViews.containing(.switch, identifier: "hero-enabled").firstMatch.swipeUp()
        }
        sources.tap()
        XCTAssertTrue(app.navigationBars["Hero content sources"].waitForExistence(timeout: 5),
                      "Search must open the real Hero page, including its nested settings.")
    }

    func testSettingsSearchHighlightsGroupedRowsInSheet() throws {
        for (query, id, target) in [
            ("collections", "hero-source-collection", app.switches["Collections"]),
            ("watchlist", "hero-watchlist-rotation", app.switches["Prefer less recently shown Watchlist items"]),
            ("collections", "artwork-view-collections", app.buttons["artwork-view-collections"]),
            ("resume playback", "ask-before-resuming", app.switches["playback-ask-before-resuming"])
        ] {
            try verifySheetSearchHighlight(query: query, id: id, target: target)
            if id == "hero-source-collection" {
                XCTAssertEqual(target.value as? String, "0", "Search must not enable Collections.")
                let random = app.switches["Random from Library"]
                let libraries = app.buttons["hero-settings-libraries"]
                XCTAssertTrue(libraries.exists)
                random.switches.firstMatch.tap()
                XCTAssertFalse(libraries.exists, "Tapping the native switch must not activate its neighboring navigation row.")
                XCTAssertTrue(app.navigationBars["Hero content sources"].exists)
                random.switches.firstMatch.tap()
                libraries.tap()
                XCTAssertTrue(app.navigationBars["Random libraries"].waitForExistence(timeout: 5))
            }
            app.terminate()
        }
    }

    func testSettingsSearchHighlightsNativeRowInSheet() throws {
        try verifySheetSearchHighlight(query: "language", id: "language", target: app.buttons["settings-category-language"])
    }

    private func verifySheetSearchHighlight(query: String, id: String, target: XCUIElement) throws {
        launchNavigation(directPresentation: true)
        app.buttons["fixture-open-settings"].tap()
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2) { app.buttons["Search"].tap() }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(query)
        let result = app.buttons["settings-search-result-\(id)"]
        XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
        let viewport = app.frame
        result.tap()
        // Capture before accessibility queries consume the short-lived cue.
        let arrival = XCUIScreen.main.screenshot().image
        // A polling wait adds at least a second after XCTest's tap-idle wait,
        // which can consume much of the cue on iPad.
        XCTAssertTrue(target.exists, app.debugDescription)
        let frame = target.frame.insetBy(dx: 0, dy: -8)
        XCTAssertFalse(frame.isEmpty)
        Thread.sleep(forTimeInterval: 4.5)
        let settled = XCUIScreen.main.screenshot().image
        XCTAssertEqual(target.frame.insetBy(dx: 0, dy: -8), frame,
                       "Compare the same stationary row, not navigation or keyboard movement.")
        for (name, image) in [("arrival", arrival), ("settled", settled)] {
            let attachment = XCTAttachment(image: image)
            attachment.name = "settings-search-sheet-\(id)-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        func pixels(_ image: UIImage) throws -> [UInt8] {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let cropped = UIGraphicsImageRenderer(size: frame.size, format: format).image { _ in
                image.draw(in: CGRect(x: -frame.minX, y: -frame.minY,
                                      width: viewport.width, height: viewport.height))
            }
            let cgImage = try XCTUnwrap(cropped.cgImage)
            var bytes = [UInt8](repeating: 0, count: cgImage.width * cgImage.height * 4)
            let context = try XCTUnwrap(CGContext(
                data: &bytes, width: cgImage.width, height: cgImage.height, bitsPerComponent: 8,
                bytesPerRow: cgImage.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
            return bytes
        }
        let before = try pixels(arrival)
        let after = try pixels(settled)
        let brighter = stride(from: 0, to: before.count, by: 4).filter {
            Int(before[$0]) - Int(after[$0]) > 10
        }.count
        XCTAssertGreaterThan(brighter, 500, "Search must visibly light \(id) in the real sheet, not merely reveal it.")
    }

    func testProtectedSearchResultOpensAfterPINWithoutLosingTheDestination() {
        launch(settingsRoot: true, arguments: ["--kids-settings", "--parental-pin"])
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2) { app.buttons["Search"].tap() }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("included libraries")
        let result = app.buttons["settings-search-result-profile-library-inclusion"]
        XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
        result.tap()
        XCTAssertTrue(app.staticTexts["Enter the Parental PIN"].waitForExistence(timeout: 5))
        for digit in ["1", "2", "3", "4"] { app.buttons[digit].tap() }
        XCTAssertTrue(app.navigationBars["Sources"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Enter the Parental PIN"].exists)
        if UIDevice.current.userInterfaceIdiom == .phone {
            app.buttons["BackButton"].tap()
        }
        XCTAssertTrue(result.waitForExistence(timeout: 5), "Unlocking must not dismiss the searched destination.")
        XCTAssertEqual(field.value as? String, "included libraries")
    }

    func testPhoneSearchReturnRestoresKeyboardAndKeepsQueryWhenDismissed() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        launchNavigation(directPresentation: true)
        app.buttons["fixture-open-settings"].tap()
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2) { app.buttons["Search"].tap() }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("hero")
        let result = app.buttons["settings-search-result-hero-enabled"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        XCTAssertTrue(app.switches["hero-enabled"].waitForExistence(timeout: 5))
        app.buttons["BackButton"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "Back restores editing.")
        XCTAssertEqual(field.value as? String, "hero")
        capture("settings-search-restored")

        let results = app.collectionViews["settings-search-results"]
        XCTAssertTrue(results.waitForExistence(timeout: 5), app.debugDescription)
        // The expanded catalog fills the page; tap the native row gutter, not a result.
        results.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.2)).tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate { [app] _, _ in
            app?.keyboards.firstMatch.exists == false
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
        XCTAssertEqual(field.value as? String, "hero", "Dismissing the keyboard must not hide the query.")
        capture("settings-search-query-without-keyboard")
        let clear = field.buttons["Clear text"]
        XCTAssertTrue(clear.isHittable, "The unfocused query must remain clearable.")
        clear.tap()
        XCTAssertFalse(result.exists)
        XCTAssertTrue(app.buttons["settings-search-result-subtitle-size"].exists)
    }

    func testSettingsSearchRevealsNestedSubtitleAndCardControls() {
        for (query, id) in [
            ("theme", "theme"),
            ("make subtitles bigger", "subtitle-size"), ("show progress bars", "progress-bars")
        ] {
            launchNavigation(directPresentation: true)
            app.buttons["fixture-open-settings"].tap()
            XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
            let field = app.searchFields.firstMatch
            if !field.waitForExistence(timeout: 2) { app.buttons["Search"].tap() }
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText(query)
            let result = app.buttons["settings-search-result-\(id)"]
            XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
            result.tap()
            let target: XCUIElement
            switch id {
            case "theme":
                target = app.collectionViews.buttons.matching(NSPredicate(
                    format: "label == %@ OR label BEGINSWITH %@", "Appearance", "Appearance,"
                )).firstMatch
            case "subtitle-size": target = app.staticTexts["Text Size"].firstMatch
            default: target = app.switches["progress-bars-toggle"].firstMatch
            }
            XCTAssertTrue(target.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(target.isHittable, "Reveal \(id) without a manual scroll.")
            capture("settings-search-\(id)")
            if id == "theme" {
                target.tap()
                XCTAssertTrue(app.buttons["Light"].waitForExistence(timeout: 3),
                              "The highlighted picker must still accept taps.")
            }
            app.terminate()
        }
    }

    func testSettingsSearchOpensRelocatedPlaybackPreferences() {
        for (label, id, title) in [
            ("Chapters", "player-tab-chapters", "Player tabs"),
            ("Remember subtitles per series", "subtitle-remember", "Subtitles"),
            ("Sync watch state across servers", "cross-server-watch-sync", "Trackers")
        ] {
            launch(settingsRoot: true)
            let field = app.searchFields.firstMatch
            if !field.waitForExistence(timeout: 2) { app.buttons["Search"].tap() }
            field.tap()
            field.typeText(label)
            let result = app.buttons["settings-search-result-\(id)"]
            XCTAssertTrue(result.waitForExistence(timeout: 5))
            result.tap()
            let page = app.navigationBars[title]
            let target = app.switches[id == "cross-server-watch-sync" ? id : label].firstMatch
            XCTAssertTrue(page.waitForExistence(timeout: 5))
            XCTAssertTrue(target.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertGreaterThanOrEqual(target.frame.minY, page.frame.maxY)
            XCTAssertLessThanOrEqual(target.frame.maxY, app.frame.maxY)
            if id == "cross-server-watch-sync" {
                let description = app.staticTexts.matching(NSPredicate(format: "label == %@",
                    "Sync watched status and playback progress across all your servers. Mark a movie watched in Plozz, and it’s marked watched on every server that has it."
                )).firstMatch
                XCTAssertTrue(description.exists)
                XCTAssertGreaterThanOrEqual(description.frame.minY, target.frame.maxY)
                capture("cross-server-watch-sync")
            }
            app.terminate()
        }
    }

    func testSettingsSearchCustomQualityCancelAndApplyKeepSettingsOpen() {
        launchNavigation(directPresentation: true, arguments: ["--streaming-settings-source"])
        app.buttons["fixture-open-settings"].tap()
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2) { app.buttons["Search"].tap() }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("maximum resolution")
        let result = app.buttons["settings-search-result-quality-custom-height-local"]
        XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
        result.tap()
        XCTAssertTrue(app.navigationBars["Custom quality"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.navigationBars.matching(identifier: "Custom quality").count, 1)
        let bitrate = app.textFields.matching(NSPredicate(
            format: "label CONTAINS %@", "Total bitrate in Kbps"
        )).firstMatch
        let original = bitrate.value as? String ?? ""
        XCTAssertFalse(original.isEmpty)
        bitrate.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        bitrate.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: original.count) + "5000")
        XCTAssertEqual(bitrate.value as? String, "5000")
        // Finish the numeric field's editing session before using the native toolbar.
        bitrate.typeText("\n")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Custom quality"].waitForNonExistence(timeout: 5),
                      "Cancel must leave the editor.")
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5), "Cancel must not close Settings.")
        }
        XCTAssertTrue(result.waitForExistence(timeout: 5), "Cancel must preserve the search results.")
        XCTAssertEqual(field.value as? String, "maximum resolution")
        result.tap()
        XCTAssertTrue(bitrate.waitForExistence(timeout: 5))
        XCTAssertEqual(bitrate.value as? String, original, "Cancel must not save the draft.")
        bitrate.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        bitrate.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: original.count) + "5000")
        XCTAssertEqual(bitrate.value as? String, "5000")
        bitrate.typeText("\n")
        XCTAssertTrue(app.buttons["Apply"].isEnabled)
        app.buttons["Apply"].tap()
        XCTAssertTrue(app.navigationBars["Custom quality"].waitForNonExistence(timeout: 5),
                      "Apply must leave the editor.")
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        XCTAssertTrue(bitrate.waitForExistence(timeout: 5))
        XCTAssertEqual(bitrate.value as? String, "5000", "Apply must persist the selected network's quality.")
    }

    func testPhoneBrowsingAndSettingsStayPortraitWithoutPlayback() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        launchNavigation(directPresentation: true)
        let downloads = app.tabBars.buttons["Downloads"]
        XCTAssertTrue(downloads.waitForExistence(timeout: 10))
        for page in 0..<3 {
            if page == 1 {
                downloads.tap()
                XCTAssertTrue(app.buttons["Download Settings"].waitForExistence(timeout: 5))
            } else if page == 2 {
                app.buttons["fixture-open-settings"].tap()
                XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
            }
            XCUIDevice.shared.orientation = .landscapeLeft
            let rotates = XCTNSPredicateExpectation(predicate: NSPredicate { [app] _, _ in
                guard let app else { return false }
                return app.frame.width > app.frame.height
            }, object: nil)
            rotates.isInverted = true
            XCTAssertEqual(XCTWaiter.wait(for: [rotates], timeout: 1), .completed)
            XCUIDevice.shared.orientation = .portrait
        }
    }

    func testDirectSettingsPresentationKeepsTheCurrentPageAndNavigationStack() {
        verifyNavigationRetention(directPresentation: true)
    }

    func testReorderedSettingsTabKeepsTheCurrentPageAndNavigationStack() {
        verifyNavigationRetention(directPresentation: false, settingsFirst: true)
    }

    private func verifyNavigationRetention(
        directPresentation: Bool, settingsFirst: Bool = false, arguments: [String] = []
    ) {
        launchNavigation(directPresentation: directPresentation, settingsFirst: settingsFirst, arguments: arguments)
        let settings = directPresentation
            ? app.buttons["fixture-open-settings"]
            : app.buttons.matching(NSPredicate(format: "label == %@", "Settings")).firstMatch
        let downloads = app.buttons.matching(NSPredicate(format: "label == %@", "Downloads")).firstMatch
        XCTAssertTrue(downloads.waitForExistence(timeout: 10), app.debugDescription)
        settings.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Home"].firstMatch.isSelected)
        app.buttons["Close"].tap()
        downloads.tap()
        XCTAssertTrue(app.buttons["Download Settings"].waitForExistence(timeout: 5))

        for iteration in 0..<2 {
            settings.tap()
            XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5), app.debugDescription)
            capture("settings-over-downloads-\(iteration)")
            XCTAssertTrue(app.buttons.matching(identifier: "Downloads").allElementsBoundByIndex.contains { $0.isSelected },
                          "Settings must not replace the selected content tab.")
            app.buttons["Close"].tap()
            XCTAssertTrue(app.buttons["Download Settings"].waitForExistence(timeout: 5))
        }

        app.buttons["Download Settings"].tap()
        let back = app.buttons["BackButton"]
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
        app.collectionViews.firstMatch.swipeUp()
        let retainedRow = app.switches["Download Failed"]
        XCTAssertTrue(retainedRow.isHittable)
        capture("before-settings-over-pushed-downloads")
        let retainedY = retainedRow.frame.minY
        settings.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
        capture("settings-over-pushed-downloads")
        XCTAssertTrue(app.buttons.matching(identifier: "Downloads").allElementsBoundByIndex.contains { $0.isSelected })
        app.buttons["Close"].tap()
        XCTAssertTrue(back.waitForExistence(timeout: 5), "The pushed page must survive the drawer.")
        XCTAssertEqual(retainedRow.frame.minY, retainedY, accuracy: 2, "Closing Settings must retain scroll position.")
        back.tap()
        XCTAssertTrue(app.buttons["Download Settings"].waitForExistence(timeout: 5))
    }

    func testSettingsFromMoreKeepsTheMorePage() throws {
        launchNavigation(settingsInMore: true)
        let more = app.tabBars.buttons["More"]
        try XCTSkipIf(app.windows.firstMatch.frame.width >= 600, "Regular-width iPad has direct tabs.")
        XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
        more.tap()
        XCTAssertTrue(app.navigationBars["More"].waitForExistence(timeout: 5))
        app.tables.cells.containing(.staticText, identifier: "Settings").firstMatch.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
        capture("settings-over-more")
        XCTAssertTrue(more.isSelected)
        app.buttons["Close"].tap()
        XCTAssertTrue(app.navigationBars["More"].waitForExistence(timeout: 5))
        XCTAssertTrue(more.isSelected)
    }

    func testMoreDestinationsKeepTheirHeadersAndReturnThroughTheCorrectStack() throws {
        launchNavigation(arguments: ["--content-in-more"])
        try XCTSkipIf(app.windows.firstMatch.frame.width >= 600, "Regular-width iPad has direct tabs.")
        let more = app.tabBars.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
        more.tap()
        for title in ["Downloads", "Search"] {
            let row = app.tables.cells.containing(.staticText, identifier: title).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
            row.tap()
            let back = app.buttons["more-navigation-back"]
            XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            XCTAssertEqual(app.navigationBars.allElementsBoundByIndex.filter(\.isHittable).count, 1)
            capture("more-single-header-\(title)")
            if title == "Downloads" {
                let heading = app.scrollViews.staticTexts[title]
                let avatar = app.buttons["downloads-settings-avatar"]
                XCTAssertTrue(heading.exists && avatar.isHittable, app.debugDescription)
                XCTAssertEqual(heading.frame.midY, avatar.frame.midY, accuracy: 6)
                app.buttons["Download Settings"].tap()
                let innerBack = app.buttons["BackButton"]
                XCTAssertTrue(innerBack.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertFalse(back.exists, "A deeper page must go back within the existing destination stack.")
                innerBack.tap()
                XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5))
            } else {
                let heading = app.staticTexts[title].firstMatch
                let field = app.textFields["Search your libraries"]
                XCTAssertTrue(heading.isHittable && field.isHittable, app.debugDescription)
                XCTAssertGreaterThan(heading.frame.midY, back.frame.midY)
                XCTAssertLessThan(heading.frame.maxY, field.frame.minY)
                XCTAssertFalse(app.keyboards.firstMatch.exists)
                field.tap()
                field.typeText("Orbit")
                XCTAssertTrue(app.buttons["search-result-account:navigation-library:orbit"].waitForExistence(timeout: 8),
                              "A query typed inside More must reach the provider and display its matching movie.")
            }
            back.tap()
            XCTAssertTrue(app.navigationBars["More"].waitForExistence(timeout: 5), app.debugDescription)
        }
    }

    func testUpcomingCanReopenFromMoreAfterBack() throws {
        launchNavigation(arguments: ["--content-in-more"])
        try XCTSkipIf(app.windows.firstMatch.frame.width >= 600, "Regular-width iPad has direct tabs.")
        app.tabBars.buttons["More"].tap()
        let row = app.tables.cells.containing(.staticText, identifier: "Upcoming").firstMatch
        let back = app.buttons["more-navigation-back"]
        for _ in 0..<2 {
            XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
            row.tap()
            XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5))
            back.tap()
            XCTAssertTrue(app.navigationBars["More"].waitForExistence(timeout: 5))
        }
    }

    func testLiveTVCatalogLoadsFromMore() throws {
        launchNavigation(arguments: ["--content-in-more", "--live-tv-in-more"])
        try XCTSkipIf(app.windows.firstMatch.frame.width >= 600, "Regular-width iPad has direct tabs.")
        let more = app.tabBars.buttons["More"]
        XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        more.tap()
        let row = app.tables.cells.containing(.staticText, identifier: "Live TV").firstMatch
        let back = app.buttons["more-navigation-back"]
        let setup = app.buttons["live-tv-setup-playlist"]
        for _ in 0..<2 {
            XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            row.tap()
            XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            XCTAssertTrue(setup.wait(for: \.isHittable, toEqual: true, timeout: 10),
                          "The visible Live TV page must finish loading and show setup with no configured sources.")
            back.tap()
            XCTAssertTrue(app.navigationBars["More"].waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(setup.isHittable)
        }
    }

    func testMoreBackgroundMatchesNormalPageWithGradient() throws {
        try verifyMoreBackground(gradient: true)
    }

    func testMoreBackgroundMatchesNormalPageWithoutGradient() throws {
        try verifyMoreBackground(gradient: false)
    }

    private func verifyMoreBackground(gradient: Bool) throws {
        for light in [false, true] {
            let name = "more-background-\(light ? "light" : "dark")-\(gradient ? "gradient" : "flat")"
            launchNavigation(arguments: ["--content-in-more"]
                + (light ? ["--search-light-theme"] : [])
                + (gradient ? [] : ["--navigation-flat-background"]))
            try XCTSkipIf(app.windows.firstMatch.frame.width >= 600, "Regular-width iPad has direct tabs.")
            let more = app.tabBars.buttons["More"]
            XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            more.tap()
            let bar = app.navigationBars["More"]
            XCTAssertTrue(bar.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            let search = app.tables.cells.containing(.staticText, identifier: "Search").firstMatch
            XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            let screen = app.frame
            let rows = app.tables.cells.allElementsBoundByIndex.filter(\.isHittable)
            let lastRow = try XCTUnwrap(rows.map(\.frame.maxY).max())
            // Inside each More row but outside Search's inset field and navigation controls.
            let x = screen.minX + 6
            let regions: [(String, CGRect)] = rows.enumerated().map { index, row in
                ("row-\(index)", CGRect(x: x, y: row.frame.midY, width: 6, height: 6))
            } + [
                ("below-rows", CGRect(x: x, y: lastRow + 60, width: 6, height: 6)),
                ("lower-page", CGRect(x: x, y: screen.height * 0.83, width: 6, height: 6))
            ]
            let initial = app.screenshot()
            capture("\(name)-at-rest")
            search.tap()
            let back = app.buttons["more-navigation-back"]
            XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            XCTAssertTrue(app.textFields["Search your libraries"].waitForExistence(timeout: 5))
            let normal = app.screenshot()
            capture("\(name)-search")
            back.tap()
            XCTAssertTrue(bar.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            XCTAssertTrue(search.isHittable)
            XCTAssertTrue(more.isSelected)
            let returned = app.screenshot()
            capture("\(name)-returned")
            for (region, frame) in regions {
                let expected = try backgroundColor(normal, in: frame)
                for (phase, screenshot) in [("at-rest", initial), ("returned", returned)] {
                    let actual = try backgroundColor(screenshot, in: frame)
                    let difference = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(
                        difference, 8,
                        "\(name) \(phase) \(region) must match the normal page: \(actual) versus \(expected)"
                    )
                }
            }
            let top = try backgroundColor(normal, in: regions[0].1)
            let bottom = try backgroundColor(normal, in: regions[regions.count - 1].1)
            let variation = zip(top, bottom).map { abs(Int($0) - Int($1)) }.max() ?? 0
            if gradient {
                XCTAssertGreaterThan(variation, 8, "The reference must really render the enabled gradient.")
            } else {
                XCTAssertLessThanOrEqual(variation, 2, "The reference must really render the disabled gradient.")
            }
            app.terminate()
        }
    }

    private func backgroundColor(_ screenshot: XCUIScreenshot, in frame: CGRect) throws -> [UInt8] {
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let scale = CGFloat(image.width) / app.frame.width
        let crop = try XCTUnwrap(image.cropping(to: CGRect(
            x: frame.minX * scale, y: frame.minY * scale,
            width: frame.width * scale, height: frame.height * scale
        )))
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return Array(pixel.prefix(3))
    }

    func testAllLibrariesFromMoreCombinesMoviesAndShows() throws {
        launchNavigation(arguments: ["--libraries-in-more", "--all-libraries-fixture"])
        let more = app.tabBars.buttons["More"]
        if more.waitForExistence(timeout: 5) { more.tap() }
        let row = app.tables.cells.containing(.staticText, identifier: "All Libraries").firstMatch
        if row.waitForExistence(timeout: 3) {
            row.tap()
        } else {
            app.buttons["All Libraries"].firstMatch.tap()
        }
        XCTAssertTrue(app.navigationBars["All Libraries"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.scrollViews.staticTexts["Harbor"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.scrollViews.staticTexts["Orbit"].waitForExistence(timeout: 10), app.debugDescription)
        capture("all-libraries-combined-grid")
    }

    func testDefaultAndFiveExplicitPagesDoNotCreateMore() throws {
        let fixture = ["--libraries-in-more", "--all-libraries-fixture"]
        launchNavigation(arguments: fixture + ["--default-navigation"])
        XCTAssertTrue(app.tabBars.buttons["Downloads"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.tabBars.buttons["Home"].exists)
        XCTAssertTrue(app.tabBars.buttons["Search"].exists)
        XCTAssertFalse(app.tabBars.buttons["More"].exists)
        XCTAssertFalse(app.buttons["All Libraries"].exists)
        capture("three-default-pages")
        app.terminate()
        launchNavigation(arguments: fixture + ["--five-navigation-pages"])
        XCTAssertTrue(app.buttons["All Libraries"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.tabBars.buttons["More"].exists)
        app.buttons["All Libraries"].firstMatch.tap()
        XCTAssertTrue(app.scrollViews["library-page"].staticTexts["All Libraries"].waitForExistence(timeout: 5), app.debugDescription)
        capture("five-explicit-pages")
    }

    func testSearchLosesMoreBackButtonWhenSixTabsBecomeFive() throws {
        launchNavigation(arguments: ["--libraries-in-more"])
        try XCTSkipIf(app.windows.firstMatch.frame.width >= 600, "Requires compact More navigation.")
        let more = app.tabBars.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
        more.tap()
        app.tables.cells.containing(.staticText, identifier: "Search").firstMatch.tap()
        let back = app.buttons["more-navigation-back"]
        XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5))

        app.tabBars.buttons["Downloads"].tap()
        app.buttons["downloads-settings-avatar"].tap()
        let navigation = categoryButton("App navigation")
        reveal(navigation, settingsMenu: true)
        navigation.tap()
        let liveTV = app.tables.cells.containing(.staticText, identifier: "Live TV").firstMatch
        reveal(liveTV, fullyVisible: true)
        liveTV.press(forDuration: 1)
        app.buttons["Hide"].firstMatch.tap()
        app.navigationBars["App navigation"].buttons["BackButton"].tap()
        app.buttons["Close"].tap()

        let search = app.tabBars.buttons["Search"]
        XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertFalse(more.exists)
        if !search.isSelected { search.tap() }
        XCTAssertTrue(app.textFields["Search your libraries"].waitForExistence(timeout: 5))
        XCTAssertTrue(back.waitForNonExistence(timeout: 3), "Direct Search has no More list to return to.")
        XCTAssertFalse(app.navigationBars.buttons["BackButton"].exists, "Search is the root of its own stack.")
    }

    func testLibraryFromMoreKeepsItsTitleAndProfileBesideBack() throws {
        launchNavigation(arguments: ["--libraries-in-more"])
        try XCTSkipIf(app.windows.firstMatch.frame.width >= 600, "Regular-width iPad has direct tabs.")
        let more = app.tabBars.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
        more.tap()
        let row = app.tables.cells.containing(.staticText, identifier: "Movies").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        let back = app.buttons["more-navigation-back"]
        XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        let bar = app.navigationBars["Movies"]
        let heading = bar.staticTexts["Movies"]
        let avatar = bar.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Settings for "
        )).firstMatch
        XCTAssertTrue(heading.exists, app.debugDescription)
        XCTAssertTrue(avatar.isHittable, app.debugDescription)
        XCTAssertEqual(app.navigationBars.allElementsBoundByIndex.filter(\.isHittable).count, 1)
        XCTAssertEqual(heading.frame.midY, back.frame.midY, accuracy: 6)
        XCTAssertEqual(avatar.frame.midY, back.frame.midY, accuracy: 6)
        capture("more-single-header-Movies")
        XCTAssertFalse(app.buttons["library-edit"].exists)
        avatar.tap()
        let edit = app.buttons["library-profile-edit"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["library-profile-settings"].exists)
        edit.tap()
        let library = app.buttons["edit-library-choose"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        XCTAssertTrue(library.label.contains("Movies"))
        app.navigationBars["Edit library"].buttons["Close"].tap()
        XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5))
        back.tap()
        XCTAssertTrue(app.navigationBars["More"].waitForExistence(timeout: 5))
    }

    func testAdaptiveNavigationPageCaptures() {
        launchNavigation(settingsInMore: true)
        for title in ["Home", "Watchlist", "Live TV", "Downloads", "Search", "Settings"] {
            let tab = app.buttons[title].firstMatch
            if tab.waitForExistence(timeout: 2), tab.isHittable {
                tab.tap()
            } else {
                let more = app.tabBars.buttons["More"]
                XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
                more.tap()
                let row = app.tables.cells.containing(.staticText, identifier: title).firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
                row.tap()
            }
            if title == "Settings" {
                XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5), app.debugDescription)
            } else if title == "Search" {
                XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
            } else {
                XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), app.debugDescription)
            }
            capture("adaptive-\(title)-\(Int(app.frame.width))x\(Int(app.frame.height))")
            if title == "Settings" { app.buttons["Close"].tap() }
        }
    }

    func testSearchInputRemainsReadableAndEditableAcrossThemes() {
        XCUIDevice.shared.orientation = .portrait
        for (theme, arguments) in [
            ("dark", [String]()),
            ("light", ["--search-light-theme"]),
            ("black", ["--search-black-theme"])
        ] {
            launchNavigation(settingsInMore: true, arguments: arguments)
            let search = app.buttons["Search"].firstMatch
            if search.waitForExistence(timeout: 2), search.isHittable {
                search.tap()
            } else {
                let more = app.tabBars.buttons["More"]
                XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
                more.tap()
                let row = app.tables.cells.containing(.staticText, identifier: "Search").firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
                row.tap()
            }
            let field = app.textFields["Search your libraries"]
            XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(field.isHittable)
            let settingsTab = app.buttons["Settings"].firstMatch
            let toolbarAvatar = app.navigationBars.buttons.matching(
                NSPredicate(format: "label BEGINSWITH %@", "Settings for ")
            ).firstMatch
            if (settingsTab.exists && settingsTab.isHittable) || toolbarAvatar.exists {
                XCTAssertTrue(app.buttons["search-settings-avatar"].waitForNonExistence(timeout: 5))
            } else {
                XCTAssertTrue(app.buttons["search-settings-avatar"].exists)
            }
            capture("search-\(theme)-empty")
            field.tap()
            field.typeText("Sample")
            XCTAssertEqual(field.value as? String, "Sample")
            capture("search-\(theme)-editing")
            let clear = app.buttons["Clear search"]
            XCTAssertTrue(clear.isHittable)
            clear.tap()
            XCTAssertEqual(field.value as? String, "Movies, shows, people, and studios")
            XCTAssertFalse(clear.exists)
        }
    }

    func testCardsRowNavigatesWithoutOpeningDisplaySize() {
        launch()
        let cards = app.buttons["appearance-cards"]
        XCTAssertTrue(cards.waitForExistence(timeout: 5), app.debugDescription)
        cards.tap()
        XCTAssertTrue(app.navigationBars["Cards"].waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.buttons["card-label-picker"].exists)
        let picker = app.buttons["watch-indicator-picker"]
        let color = app.staticTexts.matching(NSPredicate(format: "label == %@", "Color")).firstMatch
        let preview = app.descendants(matching: .any)["watch-indicator-preview"].firstMatch
        let heading = app.staticTexts["WATCH INDICATORS"]
        XCTAssertEqual(preview.frame.minY - heading.frame.maxY, 8 + 16, accuracy: 1,
                       "The preview starts a full row inset below the section's 8-point header gap.")
        XCTAssertEqual(color.frame.minY - picker.frame.maxY, 2 * 16, accuracy: 2,
                       "The two illustrated rows each contribute one full inset at their shared divider.")
        capture("after-tapping-cards")
        XCTAssertFalse(app.buttons["Micro"].exists)
        XCTAssertFalse(app.buttons["Huge"].exists)
    }

    func testEpisodeCountToggleUpdatesCompactWatchIndicatorPreview() throws {
        launch()
        app.buttons["appearance-cards"].tap()
        XCTAssertTrue(app.navigationBars["Cards"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["appearance-cards"].waitForNonExistence(timeout: 5))
        let toggle = app.switches["unwatched-episode-count-toggle"]
        reveal(toggle, fullyVisible: true)
        let preview = app.descendants(matching: .any)["watch-indicator-preview"].firstMatch
        let picker = app.buttons["watch-indicator-picker"]
        for mode in ["watched", "unwatched", "hidden"] {
            reveal(picker, fullyVisible: true)
            picker.tap()
            app.buttons["watch-indicator-option-\(mode)"].tap()
            reveal(preview, fullyVisible: true)
            let enabled = try XCTUnwrap(preview.screenshot().image.pngData())
            tapNativeSwitch(toggle)
            XCTAssertEqual(toggle.value as? String, "0")
            reveal(preview, fullyVisible: true)
            XCTAssertNotEqual(try XCTUnwrap(preview.screenshot().image.pngData()), enabled)
            tapNativeSwitch(toggle)
            XCTAssertEqual(toggle.value as? String, "1")
        }
        XCTAssertFalse(app.buttons["watch-indicator-color-white"].exists)
        XCTAssertTrue(app.buttons["episode-count-style"].exists)
        capture("watch-count-previews")
    }

    func testWideCardPreviewChoicesStaySideBySideAndSelectIndependently() throws {
        launch()
        let orientation = XCUIDevice.shared.orientation
        defer { XCUIDevice.shared.orientation = orientation }
        if app.frame.width < 750 {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        try XCTSkipIf(app.frame.width < 750, "Requires a wide mobile window.")
        app.buttons["appearance-cards"].tap()
        XCTAssertTrue(app.navigationBars["Cards"].waitForExistence(timeout: 5))
        let labelChoices = ["recommended", "on", "off"].map { app.buttons["card-labels-\($0)"] }
        XCTAssertTrue(labelChoices[0].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["card-label-picker"].exists)
        for choice in labelChoices {
            XCTAssertEqual(choice.frame.midY, labelChoices[0].frame.midY, accuracy: 1)
            choice.tap()
            XCTAssertTrue(choice.isSelected)
            XCTAssertEqual(labelChoices.filter(\.isSelected).count, 1)
        }
        let watchChoices = ["watched", "unwatched", "hidden"].map {
            app.buttons["watch-indicator-preview-\($0)"]
        }
        reveal(watchChoices[0], fullyVisible: true)
        XCTAssertFalse(app.buttons["watch-indicator-picker"].exists)
        for (index, choice) in watchChoices.enumerated() {
            XCTAssertEqual(choice.frame.midY, watchChoices[0].frame.midY, accuracy: 1)
            choice.tap()
            XCTAssertEqual(app.buttons["watch-indicator-color-white"].exists, index != 2)
            XCTAssertEqual(app.switches["unwatched-episode-count-toggle"].value as? String, "1")
            XCTAssertTrue(labelChoices[2].isSelected, "Watch choices must not change labels.")
        }
        capture("wide-card-preview-choices")
    }

    func testEpisodeCountStyleChangesWithoutSelectingAnotherWatchIndicator() throws {
        launch()
        app.buttons["appearance-cards"].tap()
        XCTAssertTrue(app.navigationBars["Cards"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["appearance-cards"].waitForNonExistence(timeout: 5))
        let style = app.buttons["episode-count-style"]
        reveal(style, fullyVisible: true)
        XCTAssertEqual(style.label, "Episode count style")
        func selectedIndicator() throws -> String {
            let picker = app.buttons["watch-indicator-picker"]
            if picker.exists { return try XCTUnwrap(picker.value as? String) }
            let selected = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH 'watch-indicator-preview-' AND selected == true"
            ))
            XCTAssertEqual(selected.count, 1)
            return selected.element.label
        }
        let originalValue = try selectedIndicator()
        for choice in ["Attached", "Floating"] {
            style.tap()
            let option = app.buttons["episode-count-style-\(choice.lowercased())"]
            XCTAssertTrue(option.waitForExistence(timeout: 3), app.debugDescription)
            option.tap()
            XCTAssertEqual(style.value as? String, choice, "The native picker must expose its selected value.")
            XCTAssertEqual(try selectedIndicator(), originalValue)
        }
        let toggle = app.switches["unwatched-episode-count-toggle"]
        tapNativeSwitch(toggle)
        XCTAssertFalse(style.exists)
        tapNativeSwitch(toggle)
        XCTAssertEqual(style.value as? String, "Floating", "Hiding counts must retain the style.")
        capture("episode-count-floating")
    }

    func testProgressBarsUseNativeIndependentToggleAndSurviveNavigation() {
        launch()
        app.buttons["appearance-cards"].tap()
        XCTAssertTrue(app.navigationBars["Cards"].waitForExistence(timeout: 5))
        let progress = app.switches["progress-bars-toggle"]
        reveal(progress, fullyVisible: true)
        XCTAssertEqual(progress.value as? String, "1")
        tapNativeSwitch(progress)
        XCTAssertEqual(progress.value as? String, "0")
        XCTAssertEqual(app.switches["unwatched-episode-count-toggle"].value as? String, "1")
        app.navigationBars["Cards"].buttons.firstMatch.tap()
        app.buttons["appearance-cards"].tap()
        reveal(progress, fullyVisible: true)
        XCTAssertEqual(progress.value as? String, "0")
        tapNativeSwitch(progress)
        XCTAssertEqual(progress.value as? String, "1")
    }

    func testWatchIndicatorColorsStayInOneRowAndSelectionSurvivesNavigation() {
        launch()
        app.buttons["appearance-cards"].tap()
        XCTAssertTrue(app.navigationBars["Cards"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["appearance-cards"].waitForNonExistence(timeout: 5))
        let white = app.buttons["watch-indicator-color-white"]
        revealColorRail()
        XCTAssertTrue(white.isSelected)
        let colors = ["white", "blue", "green", "yellow", "orange", "red", "pink", "purple"]
        let buttons = colors.map { app.buttons["watch-indicator-color-\($0)"] }
        XCTAssertEqual(app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "watch-indicator-color-"
        )).count, 8)
        let y = white.frame.midY
        for button in buttons {
            XCTAssertEqual(button.frame.midY, y, accuracy: 1, "The palette must never wrap.")
            XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }

        let blue = buttons[1]
        blue.tap()
        XCTAssertTrue(blue.isSelected)
        XCTAssertFalse(white.isSelected)
        let purple = buttons[7]
        if !purple.isHittable {
            let rail = app.scrollViews.containing(.button, identifier: "watch-indicator-color-blue").firstMatch
            rail.swipeLeft()
        }
        XCTAssertTrue(purple.isHittable)
        purple.tap()
        XCTAssertTrue(purple.isSelected)
        XCTAssertFalse(blue.isSelected)
        capture("watch-color-purple")
        app.navigationBars.buttons["BackButton"].tap()
        XCTAssertTrue(app.buttons["appearance-cards"].waitForExistence(timeout: 5))
        app.buttons["appearance-cards"].tap()
        XCTAssertTrue(app.navigationBars["Cards"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["appearance-cards"].waitForNonExistence(timeout: 5))
        revealColorRail()
        XCTAssertTrue(purple.isSelected)
        XCTAssertTrue(purple.isHittable, "Returning must reveal the selected color on the rail.")
    }

    private func revealColorRail() {
        let page = app.collectionViews.firstMatch
        let rail = app.scrollViews.containing(.button, identifier: "watch-indicator-color-white").firstMatch
        for _ in 0..<4 {
            if rail.exists, page.frame.contains(rail.frame), rail.frame.minY > app.navigationBars.firstMatch.frame.maxY {
                return
            }
            // A short drag on the page gutter doesn't pan the nested horizontal rail
            // or fling the entire row past the top of a compact screen.
            page.coordinate(withNormalizedOffset: .init(dx: 0.04, dy: 0.76))
                .press(forDuration: 0.1, thenDragTo: page.coordinate(withNormalizedOffset: .init(dx: 0.04, dy: 0.5)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTFail("The color rail didn't scroll fully into view.")
    }

    func testDisplaySizeIsLastInCardsAndRemainsAnIndependentMenu() {
        launch()
        XCTAssertFalse(app.buttons["appearance-display-size"].exists)
        app.buttons["appearance-cards"].tap()
        XCTAssertTrue(app.buttons["appearance-cards"].waitForNonExistence(timeout: 5))
        let size = app.buttons["appearance-display-size"]
        reveal(size, fullyVisible: true)
        let style = app.staticTexts["STYLE"].firstMatch
        XCTAssertTrue(style.exists)
        XCTAssertLessThan(style.frame.minY, size.frame.minY)
        size.tap()
        XCTAssertTrue(app.buttons["Small"].waitForExistence(timeout: 3), app.debugDescription)
        app.buttons["Small"].tap()
        XCTAssertTrue(app.navigationBars["Cards"].exists)
        XCTAssertTrue(size.staticTexts["Small"].exists, app.debugDescription)
        capture("cards-display-size-last")
    }

    func testCardsOpenFromTheFullSettingsNavigation() {
        openSettingsPage("Appearance")
        app.buttons["appearance-cards"].tap()
        XCTAssertTrue(app.navigationBars["Cards"].waitForExistence(timeout: 3), app.debugDescription)
        assertInlineTitle("Cards")
        XCTAssertFalse(app.buttons["Micro"].exists)
    }

    func testConfiguredTrackersShowEveryInteriorDivider() throws {
        app.launchEnvironment["WETRAKR_CLIENT_ID"] = "fixture"
        openSettingsPage("Trackers", verifyTitleLayout: false)
        let ids = ["trakt", "simkl", "wetrakr", "anilist", "mal", "publicmetadb"]
        let rows = ids.map { app.buttons["settings-page-\($0)"] }
        for row in rows { XCTAssertTrue(row.waitForExistence(timeout: 3), row.identifier) }
        let screenshot = app.screenshot()
        capture("configured-tracker-list")
        let scale = CGFloat(try XCTUnwrap(screenshot.image.cgImage).width) / app.frame.width
        for (upper, lower) in zip(rows, rows.dropFirst()) {
            let middle = (upper.frame.maxY + lower.frame.minY) / 2
            let x = upper.frame.midX
            func sample(_ y: CGFloat) throws -> [UInt8] {
                try backgroundColor(screenshot, in: CGRect(x: x, y: y, width: 12, height: 1 / scale))
            }
            let fill = try sample(middle - 5)
            let contrasts = try (-6...6).map { offset in
                let color = try sample(((middle * scale).rounded() + CGFloat(offset)) / scale)
                return zip(color, fill).map { abs(Int($0) - Int($1)) }.max() ?? 0
            }
            XCTAssertGreaterThan(contrasts.max() ?? 0, 5, "Missing divider between \(upper.label) and \(lower.label)")
        }
    }

    func testTrackerOnlySwitchPreservesTheHiddenCrossServerPreference() {
        openSettingsPage("Trackers")
        let trackerOnly = app.switches["tracker-only-watch-history"].firstMatch
        let crossServer = app.switches["cross-server-watch-sync"].firstMatch
        XCTAssertTrue(trackerOnly.waitForExistence(timeout: 5))
        XCTAssertTrue(trackerOnly.label.contains("Experimental"), trackerOnly.label)
        XCTAssertTrue(crossServer.exists)
        let card = app.cells.containing(.switch, identifier: "tracker-only-watch-history").firstMatch
        let title = trackerOnly.staticTexts["Use only trackers for watch history"]
        let helper = card.staticTexts.matching(NSPredicate(format: "label == %@",
            "Trackers like Simkl and Trakt provide your watch history. Plozz won’t read history from or send playback progress to media servers like Plex, Jellyfin, Emby, or Silo."
        )).firstMatch
        XCTAssertGreaterThanOrEqual((title.frame.minY - card.frame.minY).rounded(), 12)
        XCTAssertGreaterThanOrEqual((helper.frame.minY - trackerOnly.frame.maxY).rounded(), 8)
        capture("tracker-only-experimental")
        let previous = crossServer.value as? String
        tapNativeSwitch(trackerOnly)
        XCTAssertTrue(crossServer.waitForNonExistence(timeout: 5))
        tapNativeSwitch(trackerOnly)
        XCTAssertTrue(crossServer.waitForExistence(timeout: 5))
        XCTAssertEqual(crossServer.value as? String, previous)
    }

    func testMDBListShowsCodeBeforeOpeningBrowserAndKeepsItOnReturn() {
        app.launchArguments = ["--mdblist-approval-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let connect = app.buttons["mdblist.connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        let code = app.staticTexts["connection-code"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        XCTAssertEqual(code.label, "DEMO-CODE")
        let open = app.buttons["Open MDBList"]
        let address = app.staticTexts["mdblist.com/oauth/device/"]
        XCTAssertTrue(address.exists)
        XCTAssertLessThan(open.frame.maxY, address.frame.minY)
        XCTAssertLessThan(address.frame.maxY, code.frame.minY)
        XCTAssertTrue(app.descendants(matching: .any)["connection-code-countdown"].exists)
        capture("MDBList approval")
        open.tap()
        let back = app.buttons["Return to Plozz"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        XCTAssertEqual(code.label, "DEMO-CODE")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(connect.waitForExistence(timeout: 5))
    }

    func testMDBListLinkWithoutConnecting() {
        app.launchArguments = ["--mdblist-link-fixture", "--mdblist-disconnected", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let field = app.textFields["MDBList URL"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.textFields["Filter lists"].exists)
        XCTAssertFalse(app.textFields["List name"].exists)
        field.tap()
        field.typeText("https://mdblist.com/lists/viewer/latest-tv-shows")
        app.buttons["Use link"].tap()
        XCTAssertTrue(app.staticTexts["Latest TV Shows"].waitForExistence(timeout: 5), app.debugDescription)
    }

    func testMDBListPublicLinkSelection() {
        app.launchArguments = ["--mdblist-link-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let field = app.textFields["MDBList URL"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText("https://mdblist.com/lists/linaspurinis/top-watched-movies-of-the-week")
        app.buttons["Use link"].tap()
        XCTAssertTrue(app.staticTexts["14: Top Watched Movies of The Week / >60"].waitForExistence(timeout: 5), app.debugDescription)
        app.terminate()
        app.launch()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("https://mdblist.com/lists/viewer/both")
        app.buttons["Use link"].tap()
        let shows = app.buttons.matching(NSPredicate(format: "label CONTAINS 'TV Shows'")).firstMatch
        XCTAssertTrue(shows.waitForExistence(timeout: 5), app.debugDescription)
        shows.tap()
        XCTAssertTrue(app.staticTexts["3: Both"].waitForExistence(timeout: 5), app.debugDescription)
    }

    func testMDBListWatchlistRequiresConfirmationBeforeWritingAndDisablesImmediately() {
        app.launchArguments = ["--mdblist-watchlist-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let toggle = app.switches["mdblist.watchlist"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let alert = app.alerts["Sync watchlist?"]
        tapNativeSwitch(toggle)
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts["All titles you’ve added to your watchlist in Plozz will sync with MDBList."].exists)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Writes: 0"].exists)
        XCTAssertEqual(toggle.value as? String, "0")

        tapNativeSwitch(toggle)
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Enable sync"].tap()
        XCTAssertTrue(app.staticTexts["Writes: 1"].waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1")
        tapNativeSwitch(toggle)
        XCTAssertTrue(app.staticTexts["Writes: 2"].waitForExistence(timeout: 5))
        XCTAssertFalse(alert.exists)
        XCTAssertEqual(toggle.value as? String, "0")
    }

    func testTrackersOpenNamedAccountPagesAndReturnToOneList() {
        app.launchEnvironment["MDBLIST_DEVICE_CLIENT_ID"] = "fixture"
        openSettingsPage("Trackers", arguments: ["--streaming-settings-source"])
        XCTAssertFalse(app.buttons["settings-page-wetrakr"].exists)
        XCTAssertFalse(app.buttons["settings-page-lastfm"].exists)
        XCTAssertFalse(app.buttons["publicmetadb.pair"].exists, "The index has links, not account controls.")
        for (id, title) in [("trakt", "Trakt"), ("simkl", "Simkl"), ("anilist", "AniList"),
                            ("mal", "MyAnimeList"), ("mdblist", "MDBList"), ("publicmetadb", "PublicMetaDB")] {
            let row = app.buttons["settings-page-\(id)"]
            reveal(row)
            row.tap()
            let bar = app.navigationBars[title]
            XCTAssertTrue(bar.waitForExistence(timeout: 5), app.debugDescription)
            if id == "publicmetadb" || id == "mdblist" {
                let connect = app.buttons[id == "mdblist" ? "mdblist.connect" : "publicmetadb.pair"]
                XCTAssertTrue(connect.waitForExistence(timeout: 5))
                XCTAssertEqual(connect.label, "Connect \(title)")
                let account = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Account")).firstMatch
                XCTAssertLessThan(connect.frame.minY - account.frame.maxY, 24, "Connect should be the first row.")
                capture("disconnected-\(id)")
            } else {
                XCTAssertFalse(app.buttons["publicmetadb.pair"].exists)
            }
            bar.buttons["BackButton"].tap()
            XCTAssertTrue(app.navigationBars["Trackers"].waitForExistence(timeout: 5))
        }
    }

    func testTrackerSearchOpensAccountControlWithoutVisitingIndex() {
        launchNavigation(directPresentation: true)
        app.buttons["fixture-open-settings"].tap()
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2) { app.buttons["Search"].tap() }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("PublicMetaDB API key")
        let result = app.buttons["settings-search-result-publicmetadb-account"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        let bar = app.navigationBars["PublicMetaDB"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let connect = app.buttons["publicmetadb.pair"]
        XCTAssertTrue(connect.waitForExistence(timeout: 5))
        XCTAssertTrue(connect.isHittable, "The connection prerequisite must be visible without scrolling.")
        if UIDevice.current.userInterfaceIdiom == .phone {
            bar.buttons["BackButton"].tap()
        }
        XCTAssertTrue(result.waitForExistence(timeout: 5), "Search must not add Trackers to the back stack.")
    }

    func testProfilesToolbarEditsWithoutScrollingToTheEnd() {
        openSettingsPage("Profiles", verifyTitleLayout: false, arguments: ["--long-profile-roster"])
        let bar = app.navigationBars["Profiles"]
        let edit = bar.buttons["settings-profiles-edit"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertGreaterThan(edit.frame.midX, bar.frame.midX)
        let add = app.buttons["Add Profile"]
        XCTAssertFalse(add.exists && add.isHittable)
        capture("profiles-toolbar")
        edit.tap()
        XCTAssertTrue(edit.wait(for: \.label, toEqual: "Done", timeout: 3))
        let viewer = button("Viewer 1")
        XCTAssertTrue(viewer.isHittable)
        viewer.tap()
        let profile = app.navigationBars["Viewer 1"]
        XCTAssertTrue(profile.waitForExistence(timeout: 3))
        profile.buttons["BackButton"].tap()
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 3))
        viewer.swipeUp()
        XCTAssertFalse(viewer.exists && viewer.isHittable)
        XCTAssertTrue(edit.isHittable)
        edit.tap()
        XCTAssertTrue(edit.wait(for: \.label, toEqual: "Edit", timeout: 3))
    }

    func testRootOrganizationMatchesAcrossAdaptiveLayouts() {
        let titles = [
            "Playback", "Subtitles", "Trailers & theme music", "Live TV", "Downloads", "Appearance",
            "Edit Home", "App navigation", "Movie & show details", "Ratings & spoilers", "Language", "Sources", "Trackers", "Seerr"
        ]
        for arguments in [[], ["--compact-settings"], ["--large-text"]] {
            launch(settingsRoot: true, arguments: arguments)
            capture("settings-root-\(arguments.joined())")
            for title in titles {
                let row = categoryButton(title)
                reveal(row, settingsMenu: true)
                XCTAssertTrue(row.isHittable, title)
            }
            let language = categoryButton("Language")
            reveal(language, settingsMenu: true, towardTop: true, fullyVisible: true)
            // The floating search field can cover the center of a partially hittable row.
            let search = app.searchFields.firstMatch
            if search.exists, search.frame.intersects(language.frame) {
                let page = app.scrollViews.firstMatch
                page.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.65))
                    .press(forDuration: 0.1, thenDragTo: page.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.45)),
                           withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            XCTAssertTrue(language.staticTexts["Language"].exists,
                          "The native menu must include the setting's label, not only its current language.")
            capture("settings-language-\(arguments.joined())")
            XCTAssertFalse(button("Customize Home").exists)
            XCTAssertFalse(button("Detail Page").exists)
            XCTAssertFalse(button("Circadian Mode").exists)
            XCTAssertFalse(button("Spoiler Protection").exists)
            language.staticTexts["Language"].tap()
            XCTAssertTrue(app.buttons["English"].waitForExistence(timeout: 3), app.debugDescription)
            app.buttons["English"].tap()
            XCTAssertTrue(categoryButton("Language").isHittable)
            for title in ["Profiles", "Parental PIN", "iCloud Sync", "Metadata Providers"] {
                let row = button(title)
                reveal(row, settingsMenu: true)
                XCTAssertTrue(row.isHittable)
            }
            capture("settings-everyone-\(arguments.joined())")
            reveal(button("Help & Diagnostics"), settingsMenu: true)
            XCTAssertTrue(app.staticTexts.matching(
                NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "Version", "Version, ")
            ).firstMatch.exists)
            XCTAssertTrue(app.links["Discord"].exists || app.buttons["Discord"].exists)
            capture("settings-community-\(arguments.joined())")
            app.terminate()
        }
    }

    func testMozzBetaOpensThePublicInviteFromMobileSettings() {
        for arguments in [[], ["--compact-settings"], ["--large-text"], ["--kids-settings"]] {
            launch(settingsRoot: true, arguments: arguments + ["--capture-settings-links"])
            let link = app.descendants(matching: .any).matching(identifier: "settings-mozz-beta").firstMatch
            reveal(link, settingsMenu: true, fullyVisible: true)
            XCTAssertTrue(link.isHittable, app.debugDescription)
            XCTAssertTrue(link.label.contains("Mozz"), link.label)
            XCTAssertTrue(link.label.contains("Free, open-source music player"), link.label)
            XCTAssertTrue(link.label.contains("TestFlight public beta"), link.label)
            XCTAssertGreaterThanOrEqual(link.frame.height, 44)
            if !arguments.contains("--large-text"), link.frame.width >= 370 {
                XCTAssertLessThanOrEqual(link.frame.height, 84, "Keep the existing three-line row height.")
            }
            capture("settings-mozz-beta-\(arguments.joined())")
            link.tap()
            let destination = app.staticTexts["fixture-opened-settings-url"]
            XCTAssertTrue(destination.waitForExistence(timeout: 3), app.debugDescription)
            XCTAssertEqual(destination.label, "https://testflight.apple.com/join/dmeawSSM")
            XCTAssertTrue(app.navigationBars["Settings"].exists)
            app.terminate()
        }
    }

    func testNestedAppearanceKeepsIndependentNavigation() {
        openSettingsPage("Appearance")
        for child in ["Music player", "Cards", "Artwork", "Circadian Mode"] {
            let row = button(child)
            reveal(row)
            row.tap()
            XCTAssertTrue(app.navigationBars[child].waitForExistence(timeout: 5), app.debugDescription)
            capture("settings-child-\(child)")
            app.navigationBars.buttons["BackButton"].tap()
            XCTAssertTrue(app.navigationBars["Appearance"].waitForExistence(timeout: 5), app.debugDescription)
        }
    }

    func testAllScreensToggleKeepsItsNativeActionBesideNavigation() {
        openSettingsPage("Ratings & spoilers")
        let ratings = app.switches["show-content-ratings"]
        XCTAssertTrue(ratings.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.switches["Hide ratings until watched"].exists)
        let value = ratings.value as? String
        tapNativeSwitch(ratings)
        XCTAssertNotEqual(ratings.value as? String, value)
        XCTAssertTrue(app.navigationBars["Ratings & spoilers"].exists)
        capture("all-screens-ratings-off")
        tapNativeSwitch(ratings)
        XCTAssertEqual(ratings.value as? String, value)
    }

    func testAppNavigationCanHideAndRestoreMusicAlongsideVideoLibraries() {
        openSettingsPage("App navigation", verifyTitleLayout: false, arguments: ["--music-navigation-fixture"])
        let hide = app.buttons["Hide Music"]
        XCTAssertTrue(hide.waitForExistence(timeout: 8), app.debugDescription)
        hide.tap()
        XCTAssertTrue(hide.waitForNonExistence(timeout: 3))
        app.buttons["navigation-add-tab"].tap()
        button("Music").tap()
        app.buttons["navigation-add-done"].tap()
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
    }

    func testSourcesCanEditLibraryCoversWithoutPinningTheLibrary() {
        openSettingsPage("Sources", arguments: ["--libraries-in-more", "--all-libraries-fixture"])
        let editor = app.buttons["sources-edit-library"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
        editor.tap()
        let movies = button("Movies")
        XCTAssertTrue(movies.waitForExistence(timeout: 5), app.debugDescription)
        movies.tap()
        let covers = app.buttons["collection-cover-layout"]
        XCTAssertTrue(covers.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(covers.label, "Collection covers")
        selectCustomization(covers, expecting: "Landscape")
        capture("edit-library-movies")
        let choose = app.buttons["edit-library-choose"]
        choose.tap()
        button("Shows").tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND value == %@", "collection-cover-layout", "Auto"
        )).firstMatch.waitForExistence(timeout: 5))
        choose.tap()
        button("Movies").tap()
        XCTAssertEqual(covers.value as? String, "Landscape")
    }

    func testSettingsOpensTheVisualHomeEditorAndReturnsToSettings() {
        launchNavigation(directPresentation: true, arguments: ["--libraries-in-more", "--all-libraries-fixture"])
        app.buttons["fixture-open-settings"].tap()
        let home = categoryButton("Edit Home")
        reveal(home, settingsMenu: true, fullyVisible: true)
        home.tap()
        XCTAssertTrue(app.buttons["home-edit-add"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["home-sections-settings"].exists)
        capture("visual-editor-from-settings")
        app.buttons["home-edit-options"].tap()
        XCTAssertTrue(app.buttons["home-row-preset"].waitForExistence(timeout: 4))
        app.buttons["home-edit-close"].tap()
        app.buttons["home-edit-done"].tap()
        XCTAssertTrue(home.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    func testHomeOptionsSearchReturnsToTheSameResults() {
        launchNavigation(directPresentation: true, arguments: ["--libraries-in-more"])
        app.buttons["fixture-open-settings"].tap()
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2) { app.buttons["Search"].tap() }
        field.tap()
        field.typeText("row preset")
        let result = app.buttons["settings-search-result-home-row-preset"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        XCTAssertTrue(app.buttons["home-row-preset"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        finishHomeEditing()
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "row preset")
    }

    func testAppNavigationEntryAndTitleStayConsistent() {
        launchNavigation(directPresentation: true, arguments: ["--libraries-in-more", "--all-libraries-fixture"])
        app.buttons["fixture-open-settings"].tap()
        let navigation = categoryButton("App navigation")
        reveal(navigation, settingsMenu: true, fullyVisible: true)
        XCTAssertGreaterThanOrEqual(navigation.frame.height, 44)
        XCTAssertFalse(button("Screens & Navigation").exists)
        capture("app-navigation-entry")
        navigation.tap()
        XCTAssertTrue(app.navigationBars["App navigation"].waitForExistence(timeout: 3))
        assertInlineTitle("App navigation")
        let divider = app.descendants(matching: .any)["navigation-more-divider"].firstMatch
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(divider.waitForExistence(timeout: 5), app.debugDescription)
            let preview = app.staticTexts["navigation-tab-preview"]
            XCTAssertTrue(preview.label.contains("Live TV"))
            XCTAssertFalse(preview.label.contains("Search"))
            let searchCell = app.tables.cells.containing(.staticText, identifier: "Search").firstMatch
            let grip = searchCell.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'")).firstMatch
            let live = app.buttons["Hide Live TV"]
            let start = grip.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
            let end = start.withOffset(.init(dx: 0, dy: live.frame.minY - grip.frame.midY))
            start.press(forDuration: 0.5, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
            XCTAssertTrue(preview.label.contains("Search"), preview.label)
            XCTAssertFalse(preview.label.contains("Live TV"), preview.label)
            XCTAssertGreaterThan(live.frame.minY, divider.frame.maxY)
        }
        let add = app.buttons["navigation-add-tab"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertFalse(app.tables.firstMatch.staticTexts["Hidden"].exists)
        capture("app-navigation-page")
        add.tap()
        let search = app.textFields["Search tabs, libraries or sources"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Collection server\n")
        button("Movies").tap()
        button("Shows").tap()
        app.buttons["navigation-add-done"].tap()
        XCTAssertTrue(app.buttons["Hide Movies"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Hide Shows"].exists)
        let movies = app.tables.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Movies")).firstMatch
        reveal(movies)
        movies.tap()
        XCTAssertTrue(app.buttons["edit-library-choose"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["edit-library-choose"].label.contains("Movies"))
        app.navigationBars["Edit library"].buttons["BackButton"].tap()
        let preview = app.buttons["library-tab-preview-collections"]
        reveal(preview)
        preview.tap()
        XCTAssertTrue(preview.isSelected)
        let hide = app.buttons["Hide Collections"]
        reveal(hide)
        hide.tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 4))
        app.buttons["Show Collections"].tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 4))
        let discover = app.switches["discover-in-search"]
        reveal(discover, fullyVisible: true)
        capture("library-tabs-and-discover")
        let previous = discover.value as? String
        tapNativeSwitch(discover)
        let choice = discover.value as? String
        XCTAssertNotEqual(choice, previous)
        let reset = app.buttons["navigation-reset"]
        reveal(reset, towardTop: true, fullyVisible: true)
        reset.tap()
        XCTAssertTrue(divider.waitForNonExistence(timeout: 3))
        reveal(discover, fullyVisible: true)
        XCTAssertEqual(discover.value as? String, choice)
        tapNativeSwitch(discover)
    }

    func testThemeMusicMuteUsesTheDetailToolbarAndCurrentPlayback() {
        app.terminate()
        app.launchArguments = ["--theme-mute-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let mute = app.buttons["theme-music-mute"]
        XCTAssertTrue(mute.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(mute.label, "Mute theme music")
        XCTAssertFalse(app.buttons["trailer-mute"].exists)
        mute.tap()
        XCTAssertTrue(app.buttons.matching(identifier: "theme-music-mute")
            .matching(NSPredicate(format: "label == %@", "Unmute theme music")).firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["theme-player-audio"].label, "Muted")
        capture("theme-music-muted")
        mute.tap()
        XCTAssertTrue(app.buttons.matching(identifier: "theme-music-mute")
            .matching(NSPredicate(format: "label == %@", "Mute theme music")).firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["theme-player-audio"].label, "Audible")
        capture("theme-music-unmuted")
        tapNativeSwitch(app.switches["Current item"])
        XCTAssertFalse(mute.exists, "Another item's theme must not expose this detail's control.")
        tapNativeSwitch(app.switches["Current item"])
        XCTAssertTrue(mute.waitForExistence(timeout: 3))
        tapNativeSwitch(app.switches["Active detail"])
        XCTAssertFalse(mute.exists, "A covered detail cannot control foreground audio.")
        tapNativeSwitch(app.switches["Active detail"])
        XCTAssertTrue(mute.waitForExistence(timeout: 3))
        app.buttons["Stop theme"].tap()
        XCTAssertFalse(mute.exists)
    }

    func testScreenCardLabelControlsShareCentralOverrides() {
        launch(settingsRoot: true, arguments: ["--libraries-in-more"])
        let screens: [(String, String, [String])] = [
            ("Edit Home", "home", ["home", "continueWatchingPortrait", "homeLibraries"]),
            ("App navigation", "library", ["recommended", "browse", "collections", "playlists", "continueWatchingPortrait"]),
            ("Movie & show details", "detail", ["episodes", "related", "extras"])
        ]
        for (title, scope, views) in screens {
            let link = categoryButton(title)
            reveal(link, settingsMenu: true, fullyVisible: true)
            link.tap()
            if scope == "home" {
                app.buttons["home-edit-options"].tap()
            } else {
                XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), app.debugDescription)
            }
            XCTAssertFalse(app.buttons["card-label-view-\(views[0])"].exists)
            let customize = app.buttons[scope == "home" ? "home-options-labels" : "\(scope)-customize-labels"]
            reveal(customize)
            customize.tap()
            let labelsTitle = scope == "home" ? "Card labels" : "Customize labels"
            XCTAssertTrue(app.navigationBars[labelsTitle].waitForExistence(timeout: 3))
            XCTAssertEqual(app.buttons["card-label-page"].exists, scope == "library")
            for view in views {
                let row: XCUIElement
                if scope == "library" {
                    let name = view == "continueWatchingPortrait" ? "Recommended" : view.capitalized
                    selectCustomization(app.buttons["card-label-page"], expecting: name)
                    row = app.buttons["card-label-view-\(view)"]
                } else {
                    row = app.buttons["card-label-view-\(view)"]
                }

                reveal(row)
                if scope == "library", view == "continueWatchingPortrait" {
                    XCTAssertEqual(row.value as? String, "Off", "Home and Libraries must share this override.")
                } else {
                    selectCustomization(row, expecting: "Off")
                }
            }
            XCTAssertFalse(app.buttons["card-label-view-filmography"].exists)
            XCTAssertFalse(app.buttons["card-label-view-search"].exists)
            capture("screen-card-labels-\(title)")
            app.navigationBars[labelsTitle].buttons["BackButton"].tap()
            if scope == "home" {
                finishHomeEditing()
            } else if app.navigationBars[title].buttons["BackButton"].exists {
                app.navigationBars[title].buttons["BackButton"].tap()
            }
        }
        let appearance = categoryButton("Appearance")
        reveal(appearance, settingsMenu: true, fullyVisible: true)
        appearance.tap()
        app.buttons["appearance-cards"].tap()
        let customize = app.buttons["card-label-customization"]
        reveal(customize)
        customize.tap()
        let page = app.buttons["card-label-page"]
        for (name, views) in [
            ("Home", ["home", "continueWatchingPortrait", "homeLibraries"]),
            ("Recommended", ["recommended", "continueWatchingPortrait"]),
            ("Browse", ["browse"]), ("Collections", ["collections"]), ("Playlists", ["playlists"]),
            ("Movie & show details", ["episodes", "related", "extras"])
        ] {
            reveal(page, towardTop: true, fullyVisible: true)
            selectCustomization(page, expecting: name)
            for view in views {
                let row = app.buttons["card-label-view-\(view)"]
                reveal(row)
                XCTAssertEqual(row.value as? String, "Off", "The central editor must show the contextual edit for \(view).")
            }
            capture("all-labels-\(name)")
        }
        for (name, view) in [("Search", "search"), ("Watchlist", "watchlist"), ("People", "filmography")] {
            reveal(page, towardTop: true, fullyVisible: true)
            selectCustomization(page, expecting: name)
            XCTAssertEqual(app.buttons["card-label-view-\(view)"].value as? String, "On",
                           "Unrelated pages must be preserved.")
        }
        selectCustomization(page, expecting: "Movie & show details")
        let episodes = app.buttons["card-label-view-episodes"]
        reveal(episodes)
        selectCustomization(episodes, expecting: "On")
        for title in ["Customize labels", "Cards", "Appearance"] {
            let back = app.navigationBars[title].buttons["BackButton"]
            if title != "Appearance" || back.exists { back.tap() }
        }
        let screenSettings = categoryButton("Movie & show details")
        reveal(screenSettings, settingsMenu: true, fullyVisible: true)
        screenSettings.tap()
        reveal(app.buttons["detail-customize-labels"])
        app.buttons["detail-customize-labels"].tap()
        XCTAssertTrue(episodes.waitForExistence(timeout: 3))
        XCTAssertEqual(episodes.value as? String, "On", "Central edits must flow back into the screen's controls.")
        XCTAssertEqual(app.buttons["card-label-view-related"].value as? String, "Off")
        XCTAssertEqual(app.buttons["card-label-view-extras"].value as? String, "Off")
        capture("detail-labels-round-trip")
    }

    func testHomeLibraryLabelsInheritDefaultAndOverridesFollowPreview() {
        openSettingsPage("Edit Home")
        app.buttons["home-edit-options"].tap()
        let customize = app.buttons["home-options-labels"]
        reveal(customize)
        customize.tap()
        let parent = app.buttons["card-label-view-home"]
        let libraries = app.buttons["card-label-view-homeLibraries"]
        let watching = app.buttons["card-label-view-continueWatchingPortrait"]
        let preview = app.descendants(matching: .any)["card-label-preview-home"].firstMatch
        XCTAssertTrue(parent.waitForExistence(timeout: 3))
        selectCustomization(parent, expecting: "Off")
        reveal(libraries)
        XCTAssertEqual(libraries.value as? String, "Use default")
        XCTAssertEqual(watching.value as? String, "Use default")
        XCTAssertLessThan(preview.frame.maxY, watching.frame.minY)
        XCTAssertLessThan(watching.frame.minY, libraries.frame.minY)
        XCTAssertTrue(preview.label.contains("Libraries: Off"), preview.label)
        selectCustomization(libraries, expecting: "On")
        XCTAssertTrue(preview.label.contains("Libraries: On"), preview.label)
        XCTAssertEqual(watching.value as? String, "Use default")
        selectCustomization(libraries, expecting: "Use default")
        XCTAssertTrue(preview.label.contains("Libraries: Off"), preview.label)
        reveal(parent, towardTop: true)
        selectCustomization(parent, expecting: "On")
        reveal(libraries)
        XCTAssertTrue(preview.label.contains("Libraries: On"), preview.label)
        capture("home-library-label-override-below-preview")
    }

    func testLibraryLabelEditorUsesTouchSelectionAndPreservesUseDefault() {
        openSettingsPage("App navigation")
        XCTAssertFalse(app.buttons["card-label-view-recommended"].exists)
        let customize = app.buttons["library-customize-labels"]
        reveal(customize)
        customize.tap()
        XCTAssertTrue(app.navigationBars["Customize labels"].waitForExistence(timeout: 3))
        let target = app.buttons["card-label-page"]
        let value = app.buttons["card-label-view-recommended"]
        let watching = app.buttons["card-label-view-continueWatchingPortrait"]
        XCTAssertEqual(target.label, "Page")
        XCTAssertEqual(target.value as? String, "Recommended")
        XCTAssertTrue(value.exists)
        XCTAssertTrue(watching.exists, "Recommended must show both options together.")
        XCTAssertEqual(value.label, "Default")
        XCTAssertEqual(watching.label, "Continue Watching")
        let overrides = app.staticTexts["OVERRIDES"]
        XCTAssertTrue(overrides.exists)
        XCTAssertLessThan(value.frame.maxY, overrides.frame.minY)
        XCTAssertLessThan(overrides.frame.maxY, watching.frame.minY)
        XCTAssertEqual(value.value as? String, "Mixed")
        let explanation = app.staticTexts["card-label-mixed-help"]
        XCTAssertTrue(explanation.exists)
        XCTAssertTrue(explanation.label.contains("series artwork"))
        XCTAssertFalse(explanation.label.contains("Showcase"), "Mobile help must describe mobile behavior.")
        capture("library-labels-mixed-explained")
        selectCustomization(value, expecting: "Off")
        XCTAssertFalse(explanation.exists, "Mixed help must follow the selected setting.")
        capture("library-labels-recommended-off")
        XCTAssertEqual(watching.value as? String, "Use default")
        let home = app.descendants(matching: .any)["card-label-preview-home"].firstMatch
        let recommended = app.descendants(matching: .any)["card-label-preview-recommended"].firstMatch
        XCTAssertFalse(home.exists, "The preview should stay on the selected page.")
        XCTAssertTrue(recommended.exists)
        XCTAssertLessThan(recommended.frame.maxY, watching.frame.minY,
                          "Recommended must place its Overrides section below the preview too.")
        XCTAssertTrue(app.staticTexts["Continue Watching is shared with Home."].exists)
        selectCustomization(watching, expecting: "On")
        capture("library-labels-watching-shared-on")
        XCTAssertEqual(value.value as? String, "Off", "Continue Watching must not edit the page's labels.")
        selectCustomization(target, expecting: "Browse")
        XCTAssertFalse(watching.exists, "Continue Watching is not another page or a Browse option.")
        XCTAssertFalse(overrides.exists)
        XCTAssertEqual(app.buttons["card-label-view-browse"].label, "Card labels")
        XCTAssertEqual(app.buttons["card-label-view-browse"].value as? String, "On")
        capture("library-labels-browse")
        selectCustomization(target, expecting: "Recommended")
        XCTAssertEqual(value.value as? String, "Off")
        XCTAssertEqual(watching.value as? String, "On")
        selectCustomization(watching, expecting: "Use default")
        app.navigationBars["Customize labels"].buttons["BackButton"].tap()
        XCTAssertTrue(customize.waitForExistence(timeout: 3))
    }

    func testKidsLibrariesRemainGatedWithTheAlignedCategories() {
        for arguments in [["--kids-settings", "--parental-pin"],
                          ["--kids-settings", "--parental-pin", "--compact-settings"]] {
            launch(settingsRoot: true, arguments: arguments)
            XCTAssertTrue(categoryButton("Playback").exists)
            XCTAssertFalse(categoryButton("Sources").exists)
            XCTAssertFalse(categoryButton("Downloads").exists)
            XCTAssertFalse(categoryButton("Seerr").exists)
            let library = button("Sources")
            app.scrollViews.firstMatch.swipeUp()
            reveal(library, settingsMenu: true, fullyVisible: true)
            library.tap()
            XCTAssertTrue(app.staticTexts["Enter the Parental PIN"].waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(app.buttons["Add Source"].exists)
            capture("settings-kids-parental-gate-\(arguments.joined())")
            for digit in 0...9 {
                let key = app.buttons[String(digit)]
                XCTAssertTrue(key.isHittable, "Every PIN digit must remain tappable.")
                XCTAssertEqual(key.frame.width, 74, accuracy: 1)
                XCTAssertEqual(key.frame.height, 74, accuracy: 1)
            }
            let delete = app.buttons["Delete"]
            XCTAssertTrue(delete.isHittable)
            XCTAssertEqual(delete.frame.width, 164, accuracy: 1)
            XCTAssertEqual(delete.frame.height, 74, accuracy: 1)
            app.buttons["1"].tap()
            app.buttons["9"].tap()
            delete.tap()
            for digit in ["2", "3", "4"] { app.buttons[digit].tap() }
            XCTAssertTrue(app.navigationBars["Sources"].waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(app.staticTexts["Enter the Parental PIN"].exists)
            app.terminate()
        }
        launch(settingsRoot: true, arguments: ["--kids-settings"])
        let library = categoryButton("Sources")
        reveal(library, settingsMenu: true)
        library.tap()
        XCTAssertTrue(app.navigationBars["Sources"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Enter the Parental PIN"].exists)
    }

    func testSyncBreakdownAndReviewPreview() {
        openSettingsPage("iCloud Sync", verifyTitleLayout: false, arguments: ["--sync-breakdown-fixture"])
        let troubleshooting = button("Troubleshooting")
        reveal(troubleshooting)
        troubleshooting.tap()
        XCTAssertTrue(app.navigationBars["Troubleshooting"].waitForExistence(timeout: 5))
        let settings = app.descendants(matching: .any)["cloud-sync-category-settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        capture("sync-data-breakdown")
        let erase = app.buttons["cloud-sync-erase"]
        reveal(erase)
        capture("sync-troubleshooting-recovery")
        erase.tap()
        let proceed = app.buttons["cloud-sync-erase-continue"]
        XCTAssertTrue(proceed.waitForExistence(timeout: 5))
        XCTAssertEqual(proceed.label, "Erase Sync Data…")
        XCTAssertTrue(app.staticTexts["From iCloud"].exists)
        XCTAssertTrue(app.staticTexts["From this device"].exists)
        XCTAssertTrue(app.staticTexts["Not affected"].exists)
        XCTAssertFalse(app.staticTexts["Start over with iCloud Sync"].exists)
        capture("sync-erasure-review")
        revealSyncErasureControl(proceed)
        capture("sync-erasure-review-actions")
    }

    func testSyncTroubleshootingIsPublicWithSyncOffAndBothCancellationsAreSafe() {
        openSettingsPage("iCloud Sync", verifyTitleLayout: false)
        XCTAssertFalse(app.buttons["Turn Off Developer Mode"].exists)
        let troubleshooting = button("Troubleshooting")
        reveal(troubleshooting)
        troubleshooting.tap()
        XCTAssertTrue(app.navigationBars["Troubleshooting"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Refresh Breakdown"].exists)
        XCTAssertFalse(app.buttons["cloud-sync-reload"].isEnabled)
        let erase = app.buttons["cloud-sync-erase"]
        reveal(erase)
        erase.tap()
        XCTAssertTrue(app.buttons["cloud-sync-erase-continue"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        let cancel = app.buttons["cloud-sync-erase-cancel"]
        revealSyncErasureControl(cancel)
        cancel.tap()
        XCTAssertTrue(app.buttons["cloud-sync-erase-continue"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Troubleshooting"].waitForExistence(timeout: 5))
        reveal(erase)
        erase.tap()
        let proceed = app.buttons["cloud-sync-erase-continue"]
        revealSyncErasureControl(proceed)
        proceed.tap()
        let alert = app.alerts["Erase sync data?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        capture("sync-erasure-final-confirmation")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(proceed.isEnabled)
        cancel.tap()
        XCTAssertTrue(proceed.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Troubleshooting"].waitForExistence(timeout: 5))
    }

    func testSyncErasureFinalConfirmationInvokesOnlyOnce() {
        app.launchArguments = ["--sync-erasure-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        app.buttons["Review Erasure"].tap()
        let proceed = app.buttons["cloud-sync-erase-continue"]
        revealSyncErasureControl(proceed)
        proceed.tap()
        let alert = app.alerts["Erase sync data?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        proceed.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["cloud-sync-erase-final"].firstMatch.tap()
        XCTAssertTrue(proceed.waitForExistence(timeout: 5))
        XCTAssertFalse(proceed.isEnabled)
        app.buttons["cloud-sync-erase-cancel"].tap()
        XCTAssertTrue(proceed.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["fixture-erasure-count"].label, "Erasures: 1")
    }

    func testSyncErasureCannotStartWithoutAuthorization() {
        app.launchArguments = ["--sync-erasure-fixture", "--sync-erasure-denied", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        app.buttons["Review Erasure"].tap()
        let proceed = app.buttons["cloud-sync-erase-continue"]
        revealSyncErasureControl(proceed)
        XCTAssertFalse(proceed.isEnabled)
        app.buttons["cloud-sync-erase-cancel"].tap()
        XCTAssertTrue(proceed.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["fixture-erasure-count"].label, "Erasures: 0")
    }

    func testCustomMetadataProvidersCanDisableAndReenableFromTheRow() {
        openSettingsPage("Metadata Providers", verifyTitleLayout: false,
                         arguments: ["--all-metadata-providers-enabled"])
        let provider = app.staticTexts["TMDB"].firstMatch
        let neighbor = app.staticTexts["TheTVDB"].firstMatch
        XCTAssertTrue(provider.waitForExistence(timeout: 5))
        XCTAssertLessThan(abs(provider.frame.midY - neighbor.frame.midY), 60)
        provider.press(forDuration: 1)
        let disable = app.buttons["Disable"]
        XCTAssertTrue(disable.waitForExistence(timeout: 3))
        disable.tap()

        let divider = app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Disabled'")).firstMatch
        for _ in 0..<4 where !provider.isHittable || provider.frame.maxY > app.frame.height * 0.85 {
            scrollPageDown()
        }
        XCTAssertTrue(divider.isHittable)
        XCTAssertTrue(provider.isHittable)
        XCTAssertGreaterThan(provider.frame.midY, divider.frame.midY)
        provider.press(forDuration: 1)
        let enable = app.buttons["Enable"]
        XCTAssertTrue(enable.waitForExistence(timeout: 3))
        enable.tap()
        let empty = app.staticTexts["Drag a provider here to turn it off"]
        for _ in 0..<4 where !empty.isHittable || empty.frame.maxY > app.frame.height * 0.85 {
            scrollPageDown()
        }
        XCTAssertTrue(empty.isHittable)
        XCTAssertLessThan(provider.frame.midY, divider.frame.midY)
    }

    func testMetadataProviderCanBeDraggedIntoAndOutOfTheEmptyDropTarget() {
        openSettingsPage("Metadata Providers", verifyTitleLayout: false,
                         arguments: ["--all-metadata-providers-enabled"])
        let provider = app.staticTexts["MusicBrainz"].firstMatch
        let divider = app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Disabled'")).firstMatch
        let empty = app.staticTexts["Drag a provider here to turn it off"]
        for _ in 0..<4 where !empty.isHittable || empty.frame.maxY > app.frame.height * 0.85 {
            scrollPageDown()
        }
        XCTAssertTrue(empty.isHittable)
        capture("metadata-provider-disabled-drop-target")

        let section = app.collectionViews.cells.containing(.table, identifier: nil).firstMatch
        let footer = section.staticTexts["Drag to reorder, or touch and hold a provider for options."]
        let target = empty.frame
        let sideInset = target.minX - section.frame.minX
        XCTAssertEqual(section.frame.maxX - target.maxX, sideInset, accuracy: 1)
        // The section cell includes its footer, separated from the card by an 8-point gap.
        XCTAssertEqual(footer.frame.minY - 8 - target.maxY, sideInset, accuracy: 1)

        let reorder = NSPredicate(format: "label BEGINSWITH 'Reorder'")
        let destinationCell = app.tables.cells.containing(.staticText, identifier: empty.label).firstMatch
        XCTAssertTrue(destinationCell.exists)
        XCTAssertFalse(destinationCell.buttons.matching(reorder).firstMatch.exists,
                       "The empty destination must not have a reorder handle.")
        func dragProvider(to target: XCUIElement) {
            let grip = app.tables.cells.containing(.staticText, identifier: "MusicBrainz")
                .buttons.matching(reorder).firstMatch
            XCTAssertTrue(grip.isHittable)
            let center = CGVector(dx: 0.5, dy: 0.5)
            grip.coordinate(withNormalizedOffset: center).press(
                forDuration: 1, thenDragTo: target.coordinate(withNormalizedOffset: center),
                withVelocity: .slow, thenHoldForDuration: 0.5
            )
        }
        dragProvider(to: empty)
        XCTAssertTrue(empty.waitForNonExistence(timeout: 3))
        XCTAssertGreaterThan(provider.frame.midY, divider.frame.midY)
        dragProvider(to: app.staticTexts["Deezer"].firstMatch)
        XCTAssertTrue(empty.waitForExistence(timeout: 3))
        XCTAssertLessThan(provider.frame.midY, divider.frame.midY)
    }

    func testMetadataArtworkLinkReturnsWithoutStackingDuplicatePages() {
        openSettingsPage("Metadata Providers", verifyTitleLayout: false)
        let hadBackButton = app.navigationBars.buttons["BackButton"].exists
        for _ in 0..<2 {
            let artwork = app.buttons["metadata-artwork-preferences"]
            XCTAssertTrue(artwork.waitForExistence(timeout: 5), app.debugDescription)
            reveal(artwork)
            artwork.tap()
            XCTAssertTrue(app.navigationBars["Artwork"].waitForExistence(timeout: 5), app.debugDescription)
            let metadata = app.buttons["artwork-metadata-providers"]
            reveal(metadata)
            metadata.tap()
            XCTAssertTrue(app.navigationBars["Metadata Providers"].waitForExistence(timeout: 5))
        }
        XCTAssertEqual(app.navigationBars.buttons["BackButton"].exists, hadBackButton)
        if hadBackButton {
            app.navigationBars.buttons["BackButton"].tap()
            XCTAssertFalse(app.navigationBars["Artwork"].exists)
            XCTAssertFalse(app.navigationBars["Metadata Providers"].exists)
        }
    }

    func testArtworkMetadataLinkReturnsToTheSameProfilePreferences() {
        openSettingsPage("Appearance", verifyTitleLayout: false)
        app.buttons["appearance-artwork"].tap()
        XCTAssertTrue(app.navigationBars["Artwork"].waitForExistence(timeout: 5))
        let library = app.buttons["artwork-preset-library"]
        library.tap()
        let metadata = app.buttons["artwork-metadata-providers"]
        reveal(metadata)
        metadata.tap()
        XCTAssertTrue(app.navigationBars["Metadata Providers"].waitForExistence(timeout: 5))
        let artwork = app.buttons["metadata-artwork-preferences"]
        reveal(artwork)
        artwork.tap()
        XCTAssertTrue(app.navigationBars["Artwork"].waitForExistence(timeout: 5))
        XCTAssertTrue(library.isSelected)
        app.navigationBars.buttons["BackButton"].tap()
        XCTAssertTrue(app.navigationBars["Appearance"].waitForExistence(timeout: 5))
    }

    func testLogoChoicesChangeTheInstalledIconAndSurviveRelaunch() throws {
        launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func showPicker() {
            let page = app.collectionViews.firstMatch
            let first = app.buttons["plozz-logo-Default"]
            for _ in 0..<8 {
                if first.exists, page.frame.contains(first.frame), first.isHittable { return }
                page.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.75))
                    .press(forDuration: 0.1, thenDragTo: page.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.45)),
                           withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            XCTFail("Could not scroll the logo choices into view.")
        }
        showPicker()
        let first = app.buttons["plozz-logo-Default"]
        XCTAssertEqual(app.buttons["plozz-logo-Mascot"].label, "Plozzy")
        XCTAssertGreaterThan(first.frame.minY, app.buttons["appearance-circadian"].frame.maxY)
        let icon = first.images.firstMatch.frame
        XCTAssertGreaterThan(icon.width, 0)
        XCTAssertEqual(icon.minY - first.frame.minY, icon.minX - first.frame.minX, accuracy: 1)
        XCTAssertEqual(icon.midX, first.frame.midX, accuracy: 1)
        XCTAssertFalse(app.buttons["plozz-logo-Legible"].exists)
        XCTAssertFalse(app.buttons["plozz-logo-Filled"].exists)
        for name in ["Mascot", "Classic"] {
            let frame = app.buttons["plozz-logo-\(name)"].frame
            XCTAssertEqual(frame.minY, first.frame.minY, accuracy: 1)
            XCTAssertGreaterThan(frame.minX, first.frame.minX)
        }
        let strip = app.scrollViews.containing(.button, identifier: "plozz-logo-Default").firstMatch
        for name in ["Mascot", "Classic", "Default"] {
            let option = app.buttons["plozz-logo-\(name)"]
            if option.frame.maxX > strip.frame.maxX { strip.swipeLeft() }
            if option.frame.minX < strip.frame.minX { strip.swipeRight() }
            option.tap()
            let confirmation = springboard.alerts.buttons["OK"].firstMatch
            if confirmation.waitForExistence(timeout: 3) {
                confirmation.tap()
            } else if !option.isEnabled {
                // Duo can composite the native confirmation over the app without
                // exposing it in either the app's or SpringBoard's accessibility tree.
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                let image = try XCTUnwrap(app.screenshot().image.cgImage)
                try VNImageRequestHandler(cgImage: image).perform([request])
                let words = request.results ?? []
                if words.contains(where: { $0.topCandidates(1).first?.string.localizedCaseInsensitiveContains("changed the icon") == true }),
                   let ok = words.first(where: { $0.topCandidates(1).first?.string == "OK" }) {
                    app.coordinate(withNormalizedOffset: .init(dx: ok.boundingBox.midX, dy: 1 - ok.boundingBox.midY)).tap()
                }
            }
            XCTAssertTrue(option.wait(for: \.isSelected, toEqual: true, timeout: 10), app.debugDescription)
            capture("logo-picker-\(name)")
            if name == "Mascot" {
                app.terminate()
                launch()
                showPicker()
                XCTAssertTrue(option.isSelected, "The picker should read back the installed alternate on launch.")
            }
        }
    }

    func testAppearanceStripsScrollAtAccessibilityTextSizes() {
        launch(arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        for (firstID, lastID) in [("theme-option-oled", "theme-option-system"),
                                  ("plozz-logo-Default", "plozz-logo-Classic")] {
            let first = app.buttons[firstID]
            reveal(first)
            let last = app.buttons[lastID]
            let strip = app.scrollViews.containing(.button, identifier: firstID).firstMatch
            let initialX = first.frame.minX
            XCTAssertEqual(first.frame.minY, last.frame.minY, accuracy: 1)
            if last.frame.maxX > strip.frame.maxX {
                for _ in 0..<4 where !strip.frame.contains(last.frame) { strip.swipeLeft() }
                XCTAssertLessThan(first.frame.minX, initialX)
            }
            XCTAssertTrue(last.isHittable)
        }
    }

    func testThemeCardsMenusAndMusicLinkKeepSeparateActions() {
        launch()
        XCTAssertTrue(app.navigationBars["Appearance"].waitForExistence(timeout: 5))
        let light = app.buttons["theme-option-light"]
        XCTAssertTrue(light.waitForExistence(timeout: 3), app.debugDescription)
        let system = app.buttons["theme-option-system"]
        for name in ["oled", "dark", "light"] {
            let frame = app.buttons["theme-option-\(name)"].frame
            XCTAssertEqual(frame.minY, system.frame.minY, accuracy: 1)
            XCTAssertEqual(frame.width, system.frame.width, accuracy: 1)
            XCTAssertGreaterThanOrEqual(frame.width, 75)
        }
        capture("appearance-theme-strip")
        light.tap()
        XCTAssertTrue(light.isSelected)
        let gradient = app.switches["Gradient Backgrounds"]
        reveal(gradient)
        let before = gradient.value as? String
        tapNativeSwitch(gradient)
        XCTAssertNotEqual(gradient.value as? String, before)
        XCTAssertTrue(light.isSelected)
        let glass = button("Liquid Glass")
        reveal(glass)
        glass.tap()
        let systemOption = app.buttons.matching(NSPredicate(
            format: "label == %@ AND identifier != %@", "System", "theme-option-system"
        )).firstMatch
        XCTAssertTrue(systemOption.waitForExistence(timeout: 3), app.debugDescription)
        systemOption.tap()
        XCTAssertTrue(app.navigationBars["Appearance"].exists)
        let music = app.buttons["appearance-musicPlayer"]
        reveal(music)
        music.tap()
        XCTAssertTrue(app.navigationBars["Music player"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Match App Theme"].waitForExistence(timeout: 3))
    }

    func testLabelEditsEnterCustomAndPresetsReplaceAllViews() {
        launch()
        app.buttons["appearance-cards"].tap()
        let picker = app.buttons["card-label-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        picker.tap()
        let labels = app.buttons["card-labels-on"]
        XCTAssertTrue(labels.waitForExistence(timeout: 3))
        let appDefault = app.buttons["card-labels-recommended"]
        let hidden = app.buttons["card-labels-off"]
        XCTAssertEqual(appDefault.label, "App default")
        XCTAssertTrue(labels.label.contains("Show labels everywhere"))
        XCTAssertTrue(hidden.label.contains("Hide labels everywhere"))
        XCTAssertFalse(app.staticTexts["Plozz chooses where labels help."].exists)
        XCTAssertFalse(app.staticTexts["View customizations override this choice."].exists)
        labels.tap()
        XCTAssertTrue(picker.label.contains("Show labels everywhere") || picker.staticTexts["Show labels everywhere"].exists)
        capture("compact-labels-shown")
        XCTAssertTrue(app.navigationBars["Cards"].exists)
        let customization = app.buttons["card-label-customization"]
        reveal(customization)
        XCTAssertFalse(customization.label.contains("defaults"))
        customization.tap()
        let home = app.buttons["card-label-view-home"]
        XCTAssertTrue(home.waitForExistence(timeout: 3))
        XCTAssertEqual(home.value as? String, "On")
        selectCustomization(home, expecting: "Off")
        selectCustomization(home, expecting: "Mixed")
        selectCustomization(home, expecting: "On")
        selectCustomization(home, expecting: "Off")
        let browse = app.buttons["card-label-view-browse"]
        let page = app.buttons["card-label-page"]
        selectCustomization(page, expecting: "Browse")
        selectCustomization(browse, expecting: "Off")
        selectCustomization(browse, expecting: "On")
        let episodes = app.buttons["card-label-view-episodes"]
        selectCustomization(page, expecting: "Movie & show details")
        selectCustomization(episodes, expecting: "Off")
        let filmography = app.buttons["card-label-view-filmography"]
        selectCustomization(page, expecting: "People")
        selectCustomization(filmography, expecting: "Off")
        app.navigationBars.buttons.firstMatch.tap()
        reveal(customization)
        XCTAssertTrue(customization.label.hasSuffix("Custom"))
        reveal(picker, towardTop: true)
        XCTAssertTrue(picker.label.contains("Custom") || picker.staticTexts["Custom"].exists)
        picker.tap()
        labels.tap()
        XCTAssertTrue(picker.label.contains("Show labels everywhere") || picker.staticTexts["Show labels everywhere"].exists)
        reveal(customization)
        XCTAssertFalse(customization.label.hasSuffix("Custom"))
        customization.tap()
        for (name, row) in [("Home", home), ("Browse", browse),
                            ("Movie & show details", episodes), ("People", filmography)] {
            selectCustomization(page, expecting: name)
            reveal(row)
            XCTAssertEqual(row.value as? String, "On")
        }
        app.navigationBars.buttons.firstMatch.tap()
        reveal(picker, towardTop: true)
        picker.tap()
        hidden.tap()
        reveal(customization)
        customization.tap()
        selectCustomization(page, expecting: "Browse")
        XCTAssertEqual(browse.value as? String, "Off")
        app.navigationBars.buttons.firstMatch.tap()
        reveal(picker, towardTop: true)
        picker.tap()
        appDefault.tap()
        reveal(customization)
        customization.tap()
        XCTAssertEqual(home.value as? String, "Mixed")
        selectCustomization(page, expecting: "Browse")
        XCTAssertEqual(browse.value as? String, "On")
        XCTAssertFalse(app.buttons["card-label-remove-customizations"].exists)
        capture("labels-restored-preset")
    }

    func testArtworkEditsEnterCustomAndPresetReselectionReplacesAllViews() {
        func returnToArtwork() {
            let verticalBack = app.toolbars.buttons["BackButton"]
            (verticalBack.exists ? verticalBack : app.navigationBars.buttons.firstMatch).tap()
        }
        launch()
        app.buttons["appearance-artwork"].tap()
        let providers = app.buttons["artwork-preset-online"]
        XCTAssertTrue(providers.waitForExistence(timeout: 3))
        let titles = app.switches["plain-text-titles"]
        reveal(titles, fullyVisible: true)
        XCTAssertEqual(titles.label, "Replace logos with plain text titles")
        XCTAssertEqual(titles.value as? String, "0")
        tapNativeSwitch(titles)
        XCTAssertEqual(titles.value as? String, "1")
        capture("plain-text-titles")
        reveal(providers, towardTop: true, fullyVisible: true)
        providers.tap()
        XCTAssertEqual(titles.value as? String, "1")
        let customize = app.buttons["artwork-customization"]
        reveal(customize)
        XCTAssertFalse(customize.label.contains("defaults"))
        customize.tap()
        let hero = app.buttons["artwork-view-home"]
        XCTAssertTrue(hero.waitForExistence(timeout: 3))
        XCTAssertEqual(hero.label, "Showcase / hero")
        selectCustomization(hero, expecting: "Library")
        for area in ["homeRows", "recommended", "collections", "playlists"] {
            let row = app.buttons["artwork-view-\(area)"]
            reveal(row, fullyVisible: true)
            XCTAssertEqual(row.value as? String, "Metadata providers",
                           "A different location must not inherit the edited Home hero choice.")
            selectCustomization(row, expecting: "Library")
        }
        XCTAssertFalse(app.buttons["artwork-view-recommendedHero"].exists,
                       "Mobile Recommended has no hero to customize.")
        let browse = app.buttons["artwork-view-browse"]
        reveal(browse, towardTop: true, fullyVisible: true)
        XCTAssertTrue(browse.waitForExistence(timeout: 3))
        XCTAssertEqual(browse.value as? String, "Metadata providers")
        for _ in 0..<3 {
            selectCustomization(browse, expecting: "Library")
            selectCustomization(browse, expecting: "Metadata providers")
        }
        let downloads = app.buttons["artwork-view-downloads"]
        reveal(downloads, fullyVisible: true)
        XCTAssertEqual(downloads.value as? String, "Metadata providers")
        selectCustomization(downloads, expecting: "Library")
        returnToArtwork()
        reveal(customize)
        XCTAssertTrue(customize.label.hasSuffix("Custom"))
        for preset in ["recommended", "library", "online"] {
            XCTAssertFalse(app.buttons["artwork-preset-\(preset)"].isSelected)
        }
        reveal(providers, towardTop: true)
        providers.tap()
        XCTAssertTrue(providers.isSelected)
        reveal(customize)
        XCTAssertFalse(customize.label.hasSuffix("Custom"))
        customize.tap()
        reveal(downloads)
        XCTAssertEqual(downloads.value as? String, "Metadata providers")
        reveal(browse, towardTop: true, fullyVisible: true)
        selectCustomization(browse, expecting: "Library")
        returnToArtwork()
        let library = app.buttons["artwork-preset-library"]
        reveal(library, towardTop: true)
        library.tap()
        reveal(customize)
        customize.tap()
        XCTAssertEqual(browse.value as? String, "Library")
        reveal(downloads)
        XCTAssertEqual(downloads.value as? String, "Library")
        returnToArtwork()
        let recommended = app.buttons["artwork-preset-recommended"]
        reveal(recommended, towardTop: true)
        recommended.tap()
        reveal(customize)
        customize.tap()
        XCTAssertEqual(app.buttons["artwork-view-continueWatching"].value as? String, "Metadata providers")
        XCTAssertEqual(browse.value as? String, "Library")
        XCTAssertFalse(app.buttons["artwork-remove-customizations"].exists)
        capture("artwork-restored-preset")
    }

    func testArtworkMenusShowOnlySupportedChoicesAndPreserveOtherRows() throws {
        launch()
        app.buttons["appearance-artwork"].tap()
        let recommended = app.buttons["artwork-preset-recommended"]
        XCTAssertTrue(recommended.waitForExistence(timeout: 3))
        let customize = app.buttons["artwork-customization"]
        reveal(customize)
        customize.tap()
        let homeGroup = app.cells.containing(.button, identifier: "artwork-view-home").firstMatch
        let librariesGroup = app.cells.containing(.button, identifier: "artwork-view-browse").firstMatch
        XCTAssertTrue(homeGroup.waitForExistence(timeout: 3))
        XCTAssertTrue(homeGroup.buttons["artwork-view-homeRows"].exists,
                      "Artwork uses one shared Settings group for each section, not individual native rows.")
        XCTAssertTrue(librariesGroup.buttons["artwork-view-recommended"].exists)
        XCTAssertFalse(homeGroup.buttons["artwork-view-browse"].exists)
        capture("artwork-shared-settings-surface")
        let browse = app.buttons["artwork-view-browse"]
        reveal(browse, fullyVisible: true)
        XCTAssertEqual(browse.value as? String, "Library")
        let titleFrame = app.staticTexts["artwork-view-browse-title"].frame
        let dismissMenu = app.navigationBars["Artwork by view"]
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        browse.tap()
        let library = app.buttons["Library"]
        XCTAssertTrue(library.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(library.isSelected, "The menu must check the same effective value shown in the row.")
        XCTAssertTrue(app.buttons["Metadata providers"].exists)
        XCTAssertFalse(app.buttons["Use default"].exists)
        XCTAssertFalse(app.buttons["Mixed"].exists)
        try assertMenuKeepsRowTitle("Browse", in: titleFrame)
        capture("artwork-choice-menu")
        dismissMenu.tap()
        XCTAssertTrue(browse.waitForExistence(timeout: 3))
        XCTAssertEqual(browse.value as? String, "Library")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(recommended.isSelected, "Opening and dismissing a menu must not customize the preset.")

        reveal(customize)
        customize.tap()
        let hero = app.buttons["artwork-view-home"]
        selectCustomization(hero, expecting: "Library")
        selectCustomization(browse, expecting: "Metadata providers")
        selectCustomization(browse, expecting: "Library")
        reveal(hero, towardTop: true, fullyVisible: true)
        XCTAssertEqual(hero.value as? String, "Library", "Changing Browse must not change the hero.")
        app.navigationBars.buttons.firstMatch.tap()
        reveal(customize)
        XCTAssertTrue(customize.label.hasSuffix("Custom"))
        reveal(recommended, towardTop: true)
        recommended.tap()
        XCTAssertTrue(recommended.isSelected)
        reveal(customize)
        customize.tap()
        let details = app.buttons["artwork-view-details"]
        reveal(details, fullyVisible: true)
        XCTAssertEqual(details.value as? String, "Mixed")
        for value in ["Library", "Metadata providers", "Mixed"] {
            selectCustomization(details, expecting: value)
        }
        app.navigationBars.buttons.firstMatch.tap()
        reveal(customize)
        XCTAssertTrue(customize.label.hasSuffix("Custom"), "Mixed is an explicit per-view choice.")
        reveal(recommended, towardTop: true)
        recommended.tap()
        XCTAssertTrue(recommended.isSelected, "The preset remains the reset for all customizations.")
    }

    func testArtworkSearchRevealsALowerGroupedRowWithoutChangingItsValue() {
        launchNavigation(directPresentation: true)
        app.buttons["fixture-open-settings"].tap()
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2) { app.buttons["Search"].tap() }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("downloads artwork")
        let result = app.buttons["settings-search-result-artwork-view-downloads"]
        XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
        result.tap()
        let target = app.buttons["artwork-view-downloads"]
        XCTAssertTrue(target.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(target.isHittable, "Search must reveal the row inside the lazy grouped cell.")
        XCTAssertEqual(target.value as? String, "Library")
        XCTAssertGreaterThanOrEqual(target.frame.minY, app.navigationBars["Artwork by view"].frame.maxY)
        capture("artwork-search-grouped-downloads")
    }

    func testLabelMenuKeepsItsTitleInTheRowWithoutRepeatingIt() throws {
        launch()
        app.buttons["appearance-cards"].tap()
        let customization = app.buttons["card-label-customization"]
        reveal(customization)
        customization.tap()
        let home = app.buttons["card-label-view-home"]
        XCTAssertTrue(home.waitForExistence(timeout: 3))
        let title = app.staticTexts["card-label-view-home-title"]
        let titleFrame = title.frame
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Mixed"].waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.buttons["Mixed"].isSelected)
        XCTAssertTrue(app.buttons["On"].exists)
        XCTAssertTrue(app.buttons["Off"].exists)
        XCTAssertFalse(app.buttons["Use default"].exists)
        try assertMenuKeepsRowTitle("Default", in: titleFrame)
        capture("label-choice-menu")
        app.buttons["Off"].tap()
        XCTAssertEqual(home.value as? String, "Off")
        selectCustomization(home, expecting: "Mixed")
        selectCustomization(app.buttons["card-label-page"], expecting: "Browse")
        let browse = app.buttons["card-label-view-browse"]
        browse.tap()
        XCTAssertTrue(app.buttons["On"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["On"].isSelected)
        XCTAssertTrue(app.buttons["Off"].exists)
        XCTAssertFalse(app.buttons["Mixed"].exists)
        XCTAssertFalse(app.buttons["Use default"].exists)
        app.buttons["Off"].tap()
        XCTAssertEqual(browse.value as? String, "Off")
    }

    func testArtworkPresetsHaveAnExternalHeadingAndSeparateCustomizationGroup() {
        launch()
        app.buttons["appearance-artwork"].tap()
        let recommended = app.buttons["artwork-preset-recommended"]
        XCTAssertTrue(recommended.waitForExistence(timeout: 3))
        let group = app.cells.containing(.button, identifier: "artwork-preset-recommended").firstMatch
        XCTAssertTrue(group.exists, app.debugDescription)
        let heading = app.staticTexts["artwork-preset-heading"]
        XCTAssertTrue(heading.exists)
        XCTAssertLessThanOrEqual(heading.frame.maxY, group.frame.minY)
        let customize = app.buttons["artwork-customization"]
        reveal(customize, fullyVisible: true)
        let customizationGroup = app.cells.containing(.button, identifier: "artwork-customization").firstMatch
        XCTAssertTrue(customizationGroup.exists, app.debugDescription)
        XCTAssertGreaterThanOrEqual(customizationGroup.frame.minY, group.frame.maxY)
        XCTAssertGreaterThan(app.staticTexts["Customize by view"].frame.minY - group.frame.maxY, 24)
        for name in ["recommended", "library", "online"] {
            XCTAssertTrue(group.buttons["artwork-preset-\(name)"].exists)
            XCTAssertFalse(customizationGroup.buttons["artwork-preset-\(name)"].exists)
        }
        capture("artwork-separated-presets")
    }

    private func assertMenuKeepsRowTitle(_ title: String, in frame: CGRect) throws {
        XCTAssertFalse(frame.isEmpty)
        let image = app.screenshot().image
        let cgImage = try XCTUnwrap(image.cgImage)
        let scale = CGFloat(cgImage.width) / image.size.width
        let crop = try XCTUnwrap(cgImage.cropping(to: CGRect(
            x: (frame.minX - 2) * scale, y: (frame.minY - 2) * scale,
            width: (frame.width + 4) * scale, height: (frame.height + 4) * scale
        )))
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: crop).perform([request])
        let copy = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        XCTAssertEqual(copy, title, "Opening a value menu must leave the original row title visible.")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(
            format: "label == %@ AND identifier == ''", title
        )).count, 0, "The native menu must not repeat the row title as a header.")
    }

    private func selectCustomization(_ row: XCUIElement, option: String? = nil, expecting value: String) {
        reveal(row, fullyVisible: true)
        XCTAssertGreaterThanOrEqual(row.frame.height, 44 - 0.001)
        row.tap()
        let title = option ?? value
        let choice = app.buttons[title]
        XCTAssertTrue(choice.waitForExistence(timeout: 3), app.debugDescription)
        choice.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertEqual(row.value as? String, value, app.debugDescription)
    }

    func testSettingsSectionsOpenTheirOwnDestinations() {
        for title in [
            "Playback", "Subtitles", "Trailers & theme music", "Live TV", "Appearance", "Ratings & spoilers",
            "Trackers", "Edit Home", "App navigation", "Movie & show details", "Circadian Mode",
            "Profiles", "Sources", "Downloads", "Seerr", "Metadata Providers", "Help & Diagnostics", "Attributions"
        ] {
            openSettingsPage(title)
            app.terminate()
        }
    }

    func testUnavailableRatingSourcesExpandBeforeEditing() {
        openSettingsPage("Ratings & spoilers")
        let priority = app.buttons["Rating sources"]
        XCTAssertTrue(priority.waitForExistence(timeout: 3), app.debugDescription)
        priority.tap()
        XCTAssertTrue(app.navigationBars["Rating sources"].waitForExistence(timeout: 3), app.debugDescription)
        let categories = app.segmentedControls.firstMatch
        XCTAssertTrue(categories.buttons["Movies"].isSelected)
        categories.buttons["TV Shows"].tap()
        XCTAssertTrue(categories.buttons["TV Shows"].isSelected)
        categories.buttons["Anime"].tap()
        XCTAssertTrue(categories.buttons["Anime"].isSelected)
        categories.buttons["Movies"].tap()
        XCTAssertFalse(app.staticTexts["Online"].exists)
        let elements = app.descendants(matching: .any)
        let other = elements["rating-preview-other"].firstMatch
        let available = elements["rating-preview-available"].firstMatch
        let disclosure = app.buttons["rating-sources-unavailable"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertFalse(app.switches["Letterboxd"].exists)
        XCTAssertFalse(other.exists)
        disclosure.tap()
        let letterboxd = NSPredicate(format: "label BEGINSWITH %@", "Letterboxd rating ")
        let badge = other.descendants(matching: .any).matching(letterboxd).firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertFalse(available.descendants(matching: .any).matching(letterboxd).firstMatch.exists)
        let source = app.switches["Letterboxd"]
        XCTAssertTrue(source.waitForExistence(timeout: 3), app.debugDescription)
        reveal(source, fullyVisible: true)
        let original = source.value as? String
        source.tap()
        XCTAssertNotEqual(source.value as? String, original)
        XCTAssertTrue(badge.waitForNonExistence(timeout: 3))
        source.tap()
        XCTAssertEqual(source.value as? String, original)
        XCTAssertTrue(badge.waitForExistence(timeout: 3))
        reveal(disclosure, fullyVisible: true)
        disclosure.tap()
        XCTAssertTrue(source.waitForNonExistence(timeout: 3))
    }

    func testPlaybackIntervalMenusChangeOnlyTheirOwnSelection() {
        openSettingsPage("Playback")
        let backward = button("Jump back")
        let forward = button("Jump forward")
        let rewind = button("Rewind on resume")
        reveal(rewind, fullyVisible: true)
        let rewindBefore = rewind.label
        reveal(backward, fullyVisible: true)
        let forwardBefore = forward.label
        backward.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        let five = seconds(5)
        XCTAssertTrue(app.buttons[five].waitForExistence(timeout: 3))
        app.buttons[five].tap()
        XCTAssertTrue(backward.staticTexts[five].exists)
        XCTAssertEqual(forward.label, forwardBefore)
        reveal(forward, fullyVisible: true)
        forward.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let sixty = seconds(60)
        app.buttons[sixty].tap()
        XCTAssertTrue(forward.staticTexts[sixty].exists)
        XCTAssertTrue(backward.staticTexts[five].exists)
        reveal(rewind, towardTop: true, fullyVisible: true)
        XCTAssertEqual(rewind.label, rewindBefore)
        rewind.tap()
        let two = seconds(2)
        XCTAssertTrue(app.buttons[two].waitForExistence(timeout: 3))
        app.buttons[two].tap()
        XCTAssertTrue(rewind.staticTexts[two].exists)
        reveal(forward, fullyVisible: true)
        XCTAssertTrue(forward.staticTexts[sixty].exists)
    }

    func testPlaybackGroupsPlayerSeekingAndAudioControlsByTopic() throws {
        app.launchEnvironment["PLOZZ_TEST_CONTROLS_DELAY"] = "0.25"
        launchPlayback("--custom-zoom-fixture")
        XCTAssertTrue(app.switches["Autoplay next episode"].isHittable)
        capturePlaybackScreen("Playback-first-screen")
        let seek = app.switches["Seek without pausing"].firstMatch
        reveal(seek, fullyVisible: true)
        let seeking = app.cells.containing(.switch, identifier: "Seek without pausing").firstMatch
        XCTAssertTrue(seeking.staticTexts["Jump back"].exists)
        XCTAssertTrue(seeking.staticTexts["Jump forward"].exists)

        let tabs = app.buttons["playback-player-tabs"]
        reveal(tabs, fullyVisible: true)
        let player = app.cells.containing(.button, identifier: "default-video-zoom").firstMatch
        XCTAssertTrue(player.sliders["custom-video-zoom"].waitForExistence(timeout: 5))
        XCTAssertTrue(player.staticTexts["Auto-hide controls"].exists)
        let delay = player.sliders["auto-hide-delay"]
        XCTAssertTrue(delay.exists)
        XCTAssertEqual(delay.label, "Auto-hide delay")
        XCTAssertTrue(player.staticTexts["Applies when you resume playback. Controls you open stay visible for 4 seconds."].exists)
        let initialHeight = player.frame.height
        XCTAssertEqual(delay.value as? String, "0.25 seconds")
        capturePlaybackScreen("Playback-short-delay")
        let thumb = delay.coordinate(withNormalizedOffset: .init(dx: 0.08, dy: 0.5))
        thumb.press(forDuration: 0.1, thenDragTo: delay.coordinate(withNormalizedOffset: .init(dx: 0.46, dy: 0.5)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
        let value = try XCTUnwrap(delay.value as? String)
        let seconds = try XCTUnwrap(Double(value.prefix { $0 != " " }))
        XCTAssertEqual(seconds, 4.5, accuracy: 0.35)
        XCTAssertEqual(seconds * 20, (seconds * 20).rounded(), accuracy: 0.000001)
        capturePlaybackScreen("Playback-fractional-delay")
        delay.adjust(toNormalizedSliderPosition: 1)
        XCTAssertEqual(delay.value as? String, "10 seconds")
        XCTAssertTrue(player.staticTexts["Applies when you resume playback. Controls you open stay visible for 10 seconds."].exists)
        XCTAssertEqual(player.frame.height, initialHeight, accuracy: 1)
        XCTAssertTrue(player.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "device’s Settings app", "Start PiP Automatically"
        )).firstMatch.exists)
        XCTAssertTrue(player.switches["playback-volume-brightness-gestures"].exists)
        XCTAssertEqual(player.buttons["playback-orientation"].exists, UIDevice.current.userInterfaceIdiom == .phone)

        XCTAssertTrue(player.buttons["playback-player-tabs"].exists)
        XCTAssertFalse(app.switches["Chapters"].exists)
        tabs.tap()
        let child = app.navigationBars["Player tabs"]
        XCTAssertTrue(child.waitForExistence(timeout: 5))
        for title in ["Chapters", "Cast", "Episodes", "Playlist", "Continue Watching"] {
            XCTAssertTrue(app.switches[title].isHittable, title)
        }
        capturePlaybackScreen("Playback-player-tabs")
        let back = app.buttons["BackButton"]
        (back.exists ? back : child.buttons.firstMatch).tap()
        XCTAssertTrue(tabs.wait(for: \.isHittable, toEqual: true, timeout: 5))

        reveal(app.switches["lossless-surround-toggle"].firstMatch, fullyVisible: true)
        let audio = app.cells.containing(.switch, identifier: "Background Audio").firstMatch
        let language = audio.staticTexts["Preferred audio language"]
        XCTAssertTrue(language.exists)
        XCTAssertGreaterThanOrEqual(language.frame.minY - audio.frame.minY, 11)
        capturePlaybackScreen("Playback-audio-language")
        XCTAssertTrue(audio.switches["Remember audio per series"].exists)
        XCTAssertTrue(audio.switches["lossless-surround-toggle"].exists)
        XCTAssertTrue(audio.switches["Identify songs"].exists)
        XCTAssertFalse(audio.switches["Remember subtitles per series"].exists)
    }

    private func capturePlaybackScreen(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testPlayerOrientationChoicesStayInPlaybackSettingsOnIPhone() {
        openSettingsPage("Playback")
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertFalse(app.staticTexts["playback-orientation-ipad-help"].exists)
            XCTAssertFalse(app.buttons["playback-orientation"].exists)
            return
        }
        let orientation = app.buttons["playback-orientation"]
        reveal(orientation)
        XCTAssertTrue(orientation.staticTexts["Landscape auto"].exists)
        for choice in ["Landscape left", "Landscape right", "Portrait", "Follow device orientation", "Landscape auto"] {
            orientation.tap()
            XCTAssertTrue(app.buttons[choice].waitForExistence(timeout: 3))
            app.buttons[choice].tap()
            XCTAssertTrue(orientation.staticTexts[choice].exists)
        }
    }

    func testPlaybackSettingsKeepTechnicalDetailsInAdvanced() {
        launchPlayback()
        let advanced = app.buttons["streaming-advanced"]
        let local = button("Local network")
        reveal(local, fullyVisible: true)
        XCTAssertFalse(app.buttons["streaming-codec"].exists)
        XCTAssertFalse(app.switches["streaming-force-transcoding"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@", "For movies and episodes from Plex"
        )).firstMatch.exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Applies only to the full-screen video player."
        )).firstMatch.exists)
        capture("playback-simplified")

        XCTAssertTrue(local.isEnabled)
        XCTAssertFalse(app.buttons["streaming-unavailable"].exists)
        XCTAssertFalse(app.staticTexts["Unavailable for network shares."].exists)
        local.tap()
        XCTAssertTrue(app.buttons["1080p · 8 Mbps"].waitForExistence(timeout: 3))
        app.buttons["1080p · 8 Mbps"].tap()
        XCTAssertTrue(app.navigationBars["Playback"].exists, "Quality menus must not open Advanced.")
        let remoteBefore = button("Remote Wi-Fi / Ethernet").label
        let cellularBefore = button("Cellular").label
        reveal(advanced, fullyVisible: true)
        advanced.tap()
        XCTAssertTrue(app.navigationBars["Streaming quality"].waitForExistence(timeout: 5))
        for prefix in ["Lets the server", "Uses your server", "Silo currently", "Limits apply"] {
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(
                format: "label BEGINSWITH %@", prefix
            )).firstMatch.exists)
        }
        XCTAssertFalse(app.staticTexts["May change HDR and audio formats."].exists)
        capture("playback-advanced-minimal")
        let codec = app.buttons["streaming-codec"]
        codec.tap()
        app.buttons["Prefer H.264"].tap()
        XCTAssertEqual(codec.value as? String, "Prefer H.264")
        let force = app.switches["streaming-force-transcoding"]
        tapNativeSwitch(force)
        XCTAssertEqual(force.value as? String, "1")
        XCTAssertTrue(app.staticTexts["May change HDR and audio formats."].waitForExistence(timeout: 3))
        capture("playback-advanced-warning")
        tapNativeSwitch(force)
        XCTAssertTrue(app.staticTexts["May change HDR and audio formats."].waitForNonExistence(timeout: 3))
        tapNativeSwitch(force)
        app.navigationBars.buttons["BackButton"].tap()
        XCTAssertTrue(advanced.waitForExistence(timeout: 5))
        XCTAssertEqual(local.value as? String, "1080p · 8 Mbps")
        XCTAssertEqual(button("Remote Wi-Fi / Ethernet").label, remoteBefore)
        XCTAssertEqual(button("Cellular").label, cellularBefore)
        advanced.tap()
        XCTAssertTrue(codec.waitForExistence(timeout: 5))
        XCTAssertEqual(codec.value as? String, "Prefer H.264")
        XCTAssertEqual(force.value as? String, "1")
    }

    func testCustomQualityEditorCancelKeepsTheExistingQuality() {
        launchPlayback()
        let local = button("Local network")
        reveal(local, fullyVisible: true)
        let original = local.value as? String
        local.tap()
        app.buttons["Custom…"].tap()
        XCTAssertTrue(app.navigationBars["Custom quality"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Custom quality"].waitForNonExistence(timeout: 5),
                      "Cancel must work before entering text.")
        local.tap()
        app.buttons["Custom…"].tap()
        XCTAssertTrue(app.navigationBars["Custom quality"].waitForExistence(timeout: 5))
        let bitrate = app.textFields.matching(NSPredicate(
            format: "label CONTAINS %@", "Total bitrate in Kbps"
        )).firstMatch
        let initial = bitrate.value as? String ?? ""
        bitrate.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        bitrate.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: initial.count) + "5000")
        XCTAssertEqual(bitrate.value as? String, "5000")
        bitrate.typeText("\n")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Custom quality"].waitForNonExistence(timeout: 5),
                      "Cancel must leave the editor without applying the draft.")
        XCTAssertEqual(local.value as? String, original)
    }

    func testStreamingQualityMakesShareOnlyRestrictionExplicit() {
        launchPlayback("--share-only-playback")
        let quality = app.buttons["streaming-unavailable"]
        reveal(quality, fullyVisible: true)
        XCTAssertFalse(quality.isEnabled)
        XCTAssertTrue(quality.staticTexts["Original quality"].exists)
        XCTAssertTrue(app.staticTexts["Unavailable for network shares."].exists)
        XCTAssertFalse(button("Local network").exists)
        XCTAssertFalse(button("Remote Wi-Fi / Ethernet").exists)
        XCTAssertFalse(button("Cellular").exists)
        XCTAssertFalse(app.buttons["streaming-advanced"].exists)
        capture("playback-quality-unavailable")
        let buffer = app.buttons["playback-read-ahead"]
        reveal(buffer, fullyVisible: true)
        XCTAssertTrue(buffer.isEnabled)
    }

    func testUnavailableStreamingQualityExplanationRemainsVisibleAtAccessibilitySize() {
        launchPlayback("--share-only-playback", "--large-text")
        let quality = app.buttons["streaming-unavailable"]
        reveal(quality, fullyVisible: true)
        XCTAssertFalse(quality.isEnabled)
        XCTAssertTrue(quality.staticTexts["Original quality"].exists)
        let explanation = app.staticTexts["Unavailable for network shares."]
        reveal(explanation, fullyVisible: true)
        XCTAssertTrue(explanation.isHittable)
        capture("playback-quality-unavailable-large-text")
    }

    func testPlaybackAdvancedKeepsUnsupportedCodecsDisabled() {
        launchPlayback("--silo-streaming")
        let advanced = app.buttons["streaming-advanced"]
        reveal(advanced, fullyVisible: true)
        advanced.tap()
        let codec = app.buttons["streaming-codec"]
        XCTAssertTrue(codec.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Silo currently converts"
        )).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Choose a supported codec."].exists)
        codec.tap()
        XCTAssertTrue(app.buttons["Prefer HEVC (H.265)"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Prefer HEVC (H.265)"].isEnabled)
        app.buttons["Prefer H.264"].tap()
        XCTAssertEqual(codec.value as? String, "Prefer H.264")
        XCTAssertTrue(app.staticTexts["Choose a supported codec."].waitForNonExistence(timeout: 3))
    }

    func testPlaybackValueMenusRemainEditableAtAccessibilitySize() {
        launchPlayback("--large-text")
        for title in ["Local network", "Remote Wi-Fi / Ethernet", "Cellular"] {
            let row = button(title)
            reveal(row, fullyVisible: true)
            XCTAssertGreaterThanOrEqual(row.frame.height, 44)
            capture("playback-editable-\(title)")
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
            XCTAssertTrue(app.buttons["1080p · 8 Mbps"].waitForExistence(timeout: 3))
            app.buttons["1080p · 8 Mbps"].tap()
            XCTAssertEqual(row.value as? String, "1080p · 8 Mbps")
        }
        let advanced = app.buttons["streaming-advanced"]
        reveal(advanced, fullyVisible: true)
        advanced.tap()
        let codec = app.buttons["streaming-codec"]
        XCTAssertTrue(codec.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(codec.frame.height, 44)
        codec.tap()
        app.buttons["Prefer HEVC (H.265)"].tap()
        XCTAssertEqual(codec.value as? String, "Prefer HEVC (H.265)")
        capture("playback-editable-codec-large-text")
    }

    func testPlaybackPrivacyDisclosureRemainsVisibleAtAccessibilitySize() throws {
        launchPlayback("--large-text")
        let customize = app.buttons["skip-marker-settings"]
        reveal(customize, fullyVisible: true)
        customize.tap()
        let copy = "From IntroDB and TheIntroDB when your server has none. Shares IMDb/TMDB IDs."
        let disclosure = app.staticTexts[copy]
        reveal(disclosure, fullyVisible: true)
        XCTAssertTrue(disclosure.isHittable)
        let image = try XCTUnwrap(disclosure.screenshot().image.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.customWords = ["IntroDB", "TheIntroDB", "IMDb", "TMDB"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let rendered = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        // OCR confuses I/l in this font; the accessibility lookup checks the exact copy.
        let normalize = { (text: String) in text.lowercased().replacingOccurrences(of: "l", with: "i") }
        XCTAssertEqual(normalize(rendered), normalize(copy), "The complete disclosure must be visible, not truncated.")
        capture("playback-large-text")
    }

    func testReadAheadPresetsPersistForShareOnlyPlayback() {
        launchPlayback("--share-only-playback", "--reset-read-ahead")
        let picker = app.buttons["playback-read-ahead"]
        reveal(picker, fullyVisible: true)
        let video = app.cells.containing(.button, identifier: "playback-read-ahead").firstMatch
        for id in ["video-upscaling", "live-playback-buffer"] {
            XCTAssertTrue(video.buttons[id].exists, "\(id) belongs in the same Video section as the video buffer.")
        }
        XCTAssertFalse(video.buttons["default-video-zoom"].exists, "Zoom is a Player preference.")
        XCTAssertTrue(picker.staticTexts["Automatic"].exists)
        for choice in ["1 minute", "5 minutes", "10 minutes", "Maximum available", "Automatic", "10 minutes"] {
            picker.tap()
            XCTAssertTrue(app.buttons[choice].waitForExistence(timeout: 3))
            app.buttons[choice].tap()
            XCTAssertTrue(picker.staticTexts[choice].exists)
        }
        capture("read-ahead-share-only")
        app.terminate()
        launchPlayback("--share-only-playback")
        reveal(picker, fullyVisible: true)
        XCTAssertTrue(picker.staticTexts["10 minutes"].exists)
        picker.tap()
        app.buttons["Automatic"].tap()
    }

    func testReadAheadMaximumRemainsEditableAtAccessibilitySize() {
        launchPlayback("--large-text", "--reset-read-ahead")
        let picker = app.buttons["playback-read-ahead"]
        reveal(picker, fullyVisible: true)
        XCTAssertTrue(picker.label.contains("Video buffer"))
        picker.tap()
        XCTAssertTrue(app.buttons["Maximum available"].waitForExistence(timeout: 3))
        app.buttons["Maximum available"].tap()
        XCTAssertTrue(picker.staticTexts["Maximum available"].exists)
        let explanation = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Larger buffers")).firstMatch
        reveal(explanation, fullyVisible: true)
        XCTAssertTrue(explanation.isHittable)
        capture("read-ahead-maximum-large-text")
        reveal(picker, fullyVisible: true)
        picker.tap()
        app.buttons["Automatic"].tap()
    }

    private func launchPlayback(_ arguments: String...) {
        app.launchArguments = [
            "--playback-settings-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ] + arguments
        app.launch()
        XCTAssertTrue(app.navigationBars["Playback"].waitForExistence(timeout: 5))
    }

    func testAutomaticVersionHelpLeavesTheSelectionUnchanged() {
        launchPlayback()
        let picker = app.buttons["playback-version-selection"]
        reveal(picker, fullyVisible: true)
        picker.tap()
        app.buttons["Choose automatically"].tap()
        let info = app.buttons["automatic-version-information"]
        XCTAssertTrue(info.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertGreaterThanOrEqual(info.frame.width, 44 - 0.01)
        XCTAssertGreaterThanOrEqual(info.frame.height, 44 - 0.01)
        XCTAssertFalse(picker.frame.intersects(info.frame), app.debugDescription)
        capture("automatic-version-setting")
        info.tap()
        let help = app.alerts["How automatic selection works"]
        XCTAssertTrue(help.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(help.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "lower-bitrate HDR", "previous choice takes priority"
        )).firstMatch.exists)
        capture("automatic-version-examples")
        help.buttons["Done"].tap()
        XCTAssertTrue(help.waitForNonExistence(timeout: 5))
        XCTAssertTrue(picker.label.contains("Choose automatically") || picker.value as? String == "Choose automatically")
        picker.tap()
        app.buttons["Ask every time"].tap()
        XCTAssertTrue(info.waitForNonExistence(timeout: 5))
        XCTAssertTrue(picker.label.contains("Ask every time") || picker.value as? String == "Ask every time")
    }

    func testCompactSkipDefaultsShowEffectiveValueAndNativeMenuChoices() {
        launchPlayback()
        let customize = app.buttons["skip-marker-settings"]
        reveal(customize, fullyVisible: true)
        customize.tap()
        let shared = app.buttons["skip-behavior-default"]
        XCTAssertTrue(shared.waitForExistence(timeout: 5), app.debugDescription)
        shared.tap()
        app.buttons["Skip instantly"].tap()
        XCTAssertEqual(shared.value as? String, "Skip instantly")
        app.buttons["skip-marker-intro"].tap()
        let movie = app.buttons["skip-behavior-intro-movie"]
        let anime = app.buttons["skip-behavior-intro-anime"]
        XCTAssertTrue(movie.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(movie.value as? String, "Skip instantly (default)")
        anime.tap()
        app.buttons["Show skip button"].tap()
        XCTAssertEqual(anime.value as? String, "Show skip button")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Default:")).firstMatch.exists)
        capture("compact-skip-default-closed")
        movie.tap()
        let choices = ["Use default", "Show skip button", "Skip instantly", "Skip after", "Off"]
        for title in choices {
            XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 5), app.debugDescription)
        }
        for (previous, next) in zip(choices, choices.dropFirst()) {
            XCTAssertLessThan(app.buttons[previous].frame.midY, app.buttons[next].frame.midY)
        }
        XCTAssertGreaterThan(
            app.buttons["Off"].frame.minY - app.buttons["Skip after"].frame.maxY,
            app.buttons["Skip after"].frame.minY - app.buttons["Skip instantly"].frame.maxY
        )
        capture("compact-skip-default-menu-open")
        app.buttons["Show skip button"].tap()
        XCTAssertEqual(movie.value as? String, "Show skip button")
        XCTAssertEqual(anime.value as? String, "Show skip button")
        movie.tap()
        app.buttons["Use default"].tap()
        XCTAssertEqual(movie.value as? String, "Skip instantly (default)")
        XCTAssertEqual(anime.value as? String, "Show skip button")
        movie.tap()
        app.buttons["Off"].tap()
        XCTAssertEqual(movie.value as? String, "Off")
        XCTAssertEqual(anime.value as? String, "Show skip button")
        movie.tap()
        app.buttons["Use default"].tap()
        XCTAssertEqual(movie.value as? String, "Skip instantly (default)")
    }

    func testSpoilerSwitchesAndMenuRemainIndependent() {
        openSettingsPage("All screens", verifyTitleLayout: false)
        let protection = app.switches["Protect unwatched episodes"]
        let ratings = app.switches["Hide ratings until watched"]
        let treatment = button("Thumbnail treatment")
        XCTAssertFalse(treatment.isEnabled)
        tapNativeSwitch(protection)
        XCTAssertTrue(treatment.isEnabled)
        treatment.tap()
        XCTAssertTrue(app.buttons["Placeholder Art"].waitForExistence(timeout: 3))
        app.buttons["Placeholder Art"].tap()
        XCTAssertTrue(treatment.staticTexts["Placeholder Art"].exists)
        XCTAssertEqual(protection.value as? String, "1")
        XCTAssertEqual(ratings.value as? String, "0")
        tapNativeSwitch(ratings)
        XCTAssertEqual(ratings.value as? String, "1")
        XCTAssertTrue(treatment.staticTexts["Placeholder Art"].exists)
        tapNativeSwitch(protection)
        XCTAssertFalse(treatment.isEnabled)
        XCTAssertEqual(ratings.value as? String, "1")
    }

    func testSubtitleLanguagePickerSelectsAPresetAndRestoresDeviceDefault() {
        openSettingsPage("Subtitles", verifyTitleLayout: false)
        let language = button("Subtitle language")
        reveal(language, fullyVisible: true)
        XCTAssertEqual(language.value as? String, "Device Default")
        language.tap()
        app.buttons["Spanish"].tap()
        XCTAssertEqual(language.value as? String, "Spanish")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        language.tap()
        app.buttons["Device Default"].tap()
        XCTAssertEqual(language.value as? String, "Device Default")
    }

    func testSubtitleToggleInsertsOnlyItsOwnNavigationRow() {
        openSettingsPage("Subtitles", verifyTitleLayout: false)
        let liveStyle = app.switches["Use a separate style for Live TV"]
        XCTAssertEqual(liveStyle.value as? String, "0")
        tapNativeSwitch(liveStyle)
        let liveLink = button("Customize Live TV subtitles")
        XCTAssertTrue(liveLink.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(button("Customize subtitle style").exists)
        tapNativeSwitch(liveStyle)
        XCTAssertFalse(liveLink.exists)
        let hearing = app.buttons["subtitle-sdh"]
        reveal(hearing)
        let forced = button("Forced subtitles")
        let forcedBefore = forced.label
        hearing.tap()
        capture("subtitle-search-menu")
        XCTAssertTrue(app.buttons["Prefer SDH"].waitForExistence(timeout: 3), app.debugDescription)
        app.buttons["Prefer SDH"].tap()
        XCTAssertTrue(hearing.staticTexts["Prefer SDH"].exists)
        XCTAssertEqual(forced.label, forcedBefore)
        let fallback = app.staticTexts["Use SDH when available; otherwise use regular subtitles."]
        reveal(fallback, fullyVisible: true)
        XCTAssertTrue(fallback.isHittable)
        reveal(hearing, fullyVisible: true)
        hearing.tap()
        app.buttons["Only SDH"].tap()
        XCTAssertTrue(hearing.staticTexts["Only SDH"].exists)
        let strict = app.staticTexts["Use only SDH. Leave subtitles off if unavailable."]
        reveal(strict, fullyVisible: true)
        XCTAssertTrue(strict.isHittable)
        capture("subtitle-sdh-behavior")
    }

    func testCircadianPictureMenusAndPreviewKeepSeparateActions() {
        openSettingsPage("Circadian Mode", verifyTitleLayout: false)
        tapNativeSwitch(app.switches["Circadian Mode"])
        button("Schedule").tap()
        app.buttons["Always On"].tap()
        let warmth = button("Warmth")
        let dimness = button("Dimness")
        let dimnessBefore = dimness.label
        warmth.tap()
        app.buttons["Toasty"].tap()
        XCTAssertTrue(warmth.staticTexts["Toasty"].exists)
        XCTAssertEqual(dimness.label, dimnessBefore)
        dimness.tap()
        app.buttons["Sorta Dark"].tap()
        XCTAssertTrue(dimness.staticTexts["Sorta Dark"].exists)
        XCTAssertTrue(warmth.staticTexts["Toasty"].exists)
        let preview = button("Preview a Day")
        reveal(preview)
        preview.tap()
        XCTAssertTrue(app.staticTexts["Simulated time"].waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertFalse(app.buttons["Toasty"].exists)
    }

    func testLiveTVSegmentedPickerAndSwitchesRemainIndependent() {
        openSettingsPage("Live TV", verifyTitleLayout: false)
        let sort = app.segmentedControls.firstMatch
        XCTAssertTrue(sort.waitForExistence(timeout: 3))
        sort.buttons["Name"].tap()
        XCTAssertTrue(sort.buttons["Name"].isSelected)
        let preview = app.switches["Preview after watching"]
        let recent = app.switches["Recently watched"]
        let recentBefore = recent.value as? String
        let previewBefore = preview.value as? String
        capture("live-tv-native-switches")
        tapNativeSwitch(preview)
        XCTAssertNotEqual(preview.value as? String, previewBefore)
        XCTAssertEqual(recent.value as? String, recentBefore)
        XCTAssertTrue(sort.buttons["Name"].isSelected)
    }

    func testContinueWatchingRowOpensItsOwnSettings() {
        openSettingsPage("Edit Home")
        let label = app.buttons["home-edit-home-continueWatching"]
        XCTAssertTrue(label.waitForExistence(timeout: 3), app.debugDescription)
        label.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        capture("after-tapping-continue-watching-label")
        XCTAssertTrue(app.navigationBars["Continue Watching"].waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.switches["home-merge-next-up"].exists)
        XCTAssertFalse(app.navigationBars["Rows on Home"].exists)
    }

    func testContinueWatchingOffersThreeStablePresentationChoices() {
        openSettingsPage("Edit Home")
        app.buttons["home-edit-home-continueWatching"].tap()
        XCTAssertTrue(app.navigationBars["Continue Watching"].waitForExistence(timeout: 3))
        let merge = app.switches["home-merge-next-up"]
        XCTAssertTrue(merge.label.contains("Include Next Up"))
        XCTAssertTrue(merge.label.contains("Combines Next Up rows here."))
        let choices = ["logoAndArtwork", "thumbnail", "portraitPosters"].map {
            app.buttons["continue-watching-style-\($0)"]
        }
        for selected in [1, 2, 0] {
            let choice = choices[selected]
            reveal(choice)
            choice.tap()
            for (index, option) in choices.enumerated() {
                XCTAssertTrue(option.exists)
                XCTAssertEqual(option.isSelected, index == selected)
            }
            XCTAssertEqual(choice.label, ["Artwork + logo", "Thumbnail", "Poster"][selected])
            let labels = app.buttons["card-label-view-continueWatchingPortrait"]
            XCTAssertTrue(labels.exists)
            selectCustomization(labels, expecting: "On")
            capture("continue-watching-\(selected)-labels-on")
            selectCustomization(labels, expecting: "Off")
            capture("continue-watching-\(selected)-labels-off")
            let details = app.buttons["continue-watching-playback-details"]
            XCTAssertTrue(details.exists)
            for option in choices {
                XCTAssertFalse(option.frame.intersects(details.frame),
                               "Decorative preview content must not expand a choice over the playback control.")
            }
            selectCustomization(details, expecting: "Progress only")
            selectCustomization(details, expecting: "Detailed")
            if selected == 2 { capture("continue-watching-three-presentations") }
        }
        XCTAssertFalse(app.segmentedControls["continue-watching-layout"].exists)
    }

    func testContinueWatchingLabelsShareTheAppearanceOverride() {
        openSettingsPage("Edit Home")
        app.buttons["home-edit-home-continueWatching"].tap()
        let portrait = app.buttons["continue-watching-style-portraitPosters"]
        reveal(portrait, fullyVisible: true)
        portrait.tap()
        let labels = app.buttons["card-label-view-continueWatchingPortrait"]
        XCTAssertTrue(labels.waitForExistence(timeout: 3))
        XCTAssertEqual(labels.value as? String, "Use default")
        let details = app.buttons["continue-watching-playback-details"]
        XCTAssertTrue(details.exists)
        XCTAssertEqual(details.value as? String, "Detailed")
        selectCustomization(details, expecting: "Progress only")
        selectCustomization(labels, expecting: "On")
        capture("continue-watching-portrait-labels")
        finishHomeEditing()
        let appearance = categoryButton("Appearance")
        reveal(appearance, settingsMenu: true)
        appearance.tap()
        app.buttons["appearance-cards"].tap()
        let customize = app.buttons["card-label-customization"]
        reveal(customize)
        customize.tap()
        XCTAssertTrue(labels.waitForExistence(timeout: 3))
        XCTAssertEqual(labels.value as? String, "On")
        selectCustomization(labels, expecting: "Off")
        capture("appearance-portrait-labels")
        for title in ["Customize labels", "Cards", "Appearance"] {
            app.navigationBars[title].buttons["BackButton"].tap()
        }
        let home = categoryButton("Edit Home")
        reveal(home, settingsMenu: true)
        home.tap()
        app.buttons["home-edit-home-continueWatching"].tap()
        XCTAssertTrue(labels.waitForExistence(timeout: 3))
        XCTAssertEqual(labels.value as? String, "Off")
        let landscape = app.buttons["continue-watching-style-logoAndArtwork"]
        reveal(landscape, fullyVisible: true)
        landscape.tap()
        XCTAssertTrue(labels.exists)
        XCTAssertEqual(labels.value as? String, "Off")
        XCTAssertTrue(details.exists)
        XCTAssertEqual(details.value as? String, "Progress only")
        reveal(portrait, fullyVisible: true)
        portrait.tap()
        XCTAssertTrue(labels.waitForExistence(timeout: 3))
        XCTAssertEqual(labels.value as? String, "Off", "Changing artwork must preserve the label override.")
        XCTAssertEqual(details.value as? String, "Progress only", "Artwork and caption changes must preserve playback details.")
        selectCustomization(details, expecting: "Detailed")
        selectCustomization(labels, expecting: "Use default")
    }

    func testContinueWatchingGroupedControlsKeepSelectionsIndependent() {
        openSettingsPage("Edit Home")
        app.buttons["home-edit-home-continueWatching"].tap()
        XCTAssertTrue(app.navigationBars["Continue Watching"].waitForExistence(timeout: 3))
        let artwork = app.buttons["continue-watching-style-portraitPosters"]
        let details = app.buttons["continue-watching-playback-details"]
        let labels = app.buttons["card-label-view-continueWatchingPortrait"]
        let merge = app.switches["home-merge-next-up"]
        let action = app.buttons["continue-watching-action"]
        reveal(artwork, fullyVisible: true)
        artwork.tap()
        XCTAssertLessThan(artwork.frame.maxY, details.frame.minY)
        XCTAssertLessThan(details.frame.maxY, labels.frame.minY)
        XCTAssertLessThan(labels.frame.maxY, merge.frame.minY)
        XCTAssertLessThan(merge.frame.maxY, action.frame.minY)
        selectCustomization(details, expecting: "Progress only")
        selectCustomization(labels, expecting: "On")
        let mergeBefore = merge.value as? String
        selectCustomization(action, expecting: "Play")
        XCTAssertEqual(merge.value as? String, mergeBefore)
        XCTAssertEqual(details.value as? String, "Progress only")
        XCTAssertEqual(labels.value as? String, "On")
        XCTAssertTrue(artwork.isSelected)
        reveal(merge, fullyVisible: true)
        tapNativeSwitch(merge)
        XCTAssertNotEqual(merge.value as? String, mergeBefore)
        XCTAssertEqual(action.value as? String, "Play")
        capture("continue-watching-grouped-controls")
    }

    func testTrailerAutoplayGroupsEachMuteSwitchWithItsOwnControl() {
        openSettingsPage("Trailers & theme music", verifyTitleLayout: false, arguments: ["--trailer-libraries-fixture"])
        let verticalBack = app.toolbars.buttons["BackButton"]
        assertInlineTitle("Trailers & theme music", centered: !verticalBack.exists)
        let volume = app.sliders["trailer-volume"]
        let preview = app.buttons["trailer-preview"]
        let home = app.switches["hero-trailers"]
        let homeMute = app.switches["hero-trailers-muted"]
        let details = app.buttons["detail-background"]
        let detailMute = app.switches["detail-trailer-muted"]
        XCTAssertTrue(detailMute.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(homeMute.frame.minY, home.frame.maxY, accuracy: 1)
        XCTAssertEqual(detailMute.frame.minY, details.frame.maxY, accuracy: 1)
        XCTAssertTrue(volume.exists)
        let gap = home.frame.minY - preview.frame.maxY
        XCTAssertGreaterThan(gap, 1)
        XCTAssertEqual(details.frame.minY - homeMute.frame.maxY, gap, accuracy: 1)
        capture("trailer-autoplay-groups")

        let homeValue = homeMute.value as? String
        let detailValue = detailMute.value as? String
        XCTAssertEqual(volume.normalizedSliderPosition, 0.25, accuracy: 0.01)
        volume.adjust(toNormalizedSliderPosition: 1)
        let level = volume.normalizedSliderPosition
        // XCTest drags to a point on the track; the thumb inset varies by device.
        XCTAssertGreaterThan(level, 0.9)
        XCTAssertEqual(volume.value as? String, "\(Int((level * 100).rounded()))%")
        XCTAssertTrue(preview.wait(for: \.label, toEqual: "Stop preview", timeout: 5))
        volume.adjust(toNormalizedSliderPosition: 0)
        let quieter = volume.normalizedSliderPosition
        XCTAssertLessThan(quieter, 0.1)
        XCTAssertEqual(volume.value as? String, "\(Int((quieter * 100).rounded()))%")
        XCTAssertEqual(preview.label, "Stop preview")
        preview.tap()
        XCTAssertTrue(preview.wait(for: \.label, toEqual: "Play preview", timeout: 5))
        XCTAssertEqual(homeMute.value as? String, homeValue)
        XCTAssertEqual(detailMute.value as? String, detailValue)
        tapNativeSwitch(homeMute)
        XCTAssertNotEqual(homeMute.value as? String, homeValue)
        XCTAssertEqual(detailMute.value as? String, detailValue)
        tapNativeSwitch(home)
        XCTAssertFalse(homeMute.exists)
        XCTAssertEqual(detailMute.value as? String, detailValue)
        XCTAssertEqual(volume.normalizedSliderPosition, quieter, accuracy: 0.001)
    }

    func testTrailersBeforePlaybackOpensMovieLibrariesAndRetainsSelectionOnBack() {
        openSettingsPage("Trailers & theme music", arguments: ["--trailer-libraries-fixture"])
        let playback = app.buttons["cinema-previews"]
        XCTAssertTrue(playback.waitForExistence(timeout: 5), app.debugDescription)
        capture("trailers-and-music")
        playback.tap()
        let enabled = app.switches["cinema-previews-enabled"]
        XCTAssertTrue(enabled.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(enabled.value as? String, "1")
        XCTAssertEqual(enabled.label, "Play trailers & pre-rolls")
        let source = app.buttons["cinema-previews-source"]
        XCTAssertEqual(source.value as? String, "Automatic")
        XCTAssertEqual(app.buttons["cinema-previews-count"].value as? String, "1")
        let libraries = app.buttons["cinema-previews-libraries"]
        reveal(libraries)
        capture("trailers-automatic")
        libraries.tap()
        let editor = app.navigationBars["Plozz trailer libraries"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
        let festival = app.staticTexts["Festival Picks"]
        let movies = app.staticTexts["Movies"]
        XCTAssertTrue(festival.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Shows"].exists)
        capture("trailer-libraries")
        festival.press(forDuration: 1)
        app.buttons["Move Up"].tap()
        XCTAssertLessThan(festival.frame.minY, movies.frame.minY)
        movies.press(forDuration: 1)
        app.buttons["Disable"].tap()
        let divider = app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Disabled'")).firstMatch
        XCTAssertGreaterThan(movies.frame.minY, divider.frame.maxY)
        editor.buttons.firstMatch.tap()
        XCTAssertTrue(enabled.waitForExistence(timeout: 5))
        XCTAssertEqual(enabled.value as? String, "1")
        app.navigationBars["Trailers before playback"].buttons.firstMatch.tap()
        XCTAssertTrue(playback.waitForExistence(timeout: 5))
        playback.tap()
        libraries.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(movies.frame.minY, divider.frame.maxY)
        movies.press(forDuration: 1)
        app.buttons["Enable"].tap()
        XCTAssertLessThan(movies.frame.maxY, divider.frame.minY)
    }

    func testTrailerSettingsRetainIndependentChoicesWhenChangingSource() {
        openSettingsPage("Trailers & theme music", arguments: ["--trailer-libraries-fixture"])
        app.buttons["cinema-previews"].tap()
        let enabled = app.switches["cinema-previews-enabled"]
        let source = app.buttons["cinema-previews-source"]
        let scope = app.buttons["cinema-previews-before"]
        let count = app.buttons["cinema-previews-count"]
        let libraries = app.buttons["cinema-previews-libraries"]
        let movies = app.switches["Hide watched movies"]
        let trailers = app.switches["Hide watched trailers"]
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertEqual(source.value as? String, "Automatic")
        XCTAssertEqual(count.value as? String, "1")
        XCTAssertEqual(scope.value as? String, "Movies")
        tapNativeSwitch(movies)
        XCTAssertEqual(trailers.value as? String, "1")
        selectCustomization(scope, expecting: "Episodes")
        selectCustomization(source, expecting: "Server")
        XCTAssertFalse(libraries.exists)
        XCTAssertFalse(scope.exists)
        selectCustomization(count, expecting: "Pre-roll only")
        XCTAssertFalse(movies.exists)
        XCTAssertFalse(trailers.exists)
        selectCustomization(source, expecting: "My Libraries")
        XCTAssertEqual(count.value as? String, "2")
        XCTAssertEqual(scope.value as? String, "Movies")
        XCTAssertEqual(movies.value as? String, "0")
        tapNativeSwitch(trailers)
        selectCustomization(scope, expecting: "Both")
        selectCustomization(count, expecting: "5")
        tapNativeSwitch(enabled)
        XCTAssertFalse(source.exists)
        tapNativeSwitch(enabled)
        XCTAssertEqual(source.value as? String, "My Libraries")
        XCTAssertEqual(count.value as? String, "5")
        XCTAssertEqual(scope.value as? String, "Both")
        XCTAssertEqual(trailers.value as? String, "0")
        XCTAssertTrue(libraries.exists)
    }

    func testHeroSettingsNavigationKeepsProfileModelsAndEdits() {
        openSettingsPage("Edit Home")
        app.buttons["home-edit-hero"].tap()
        for (page, title, setting) in [
            ("ratings", "Ratings", "hero-ratings"),
            ("trailers", "Trailers & theme music", "hero-trailers")
        ] {
            let link = app.buttons["hero-settings-\(page)"]
            reveal(link)
            link.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), app.debugDescription)
            let toggle = app.switches[setting]
            XCTAssertTrue(toggle.waitForExistence(timeout: 3), app.debugDescription)
            let before = toggle.value as? String
            tapNativeSwitch(toggle)
            let after = toggle.value as? String
            XCTAssertNotEqual(after, before)
            app.navigationBars[title].buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars["Hero"].waitForExistence(timeout: 3))
            reveal(link)
            if page == "ratings" {
                XCTAssertTrue(link.label.contains(after == "1" ? "On" : "Off"), link.label)
            }
            link.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 3))
            XCTAssertEqual(toggle.value as? String, after, "Reopening must use the same profile model.")
            app.navigationBars[title].buttons.firstMatch.tap()
        }
    }

    func testNestedHeroSettingsNavigationKeepsProfileModels() {
        openSettingsPage("Edit Home")
        app.buttons["home-edit-hero"].tap()
        let sources = app.buttons["hero-settings-titles"]
        reveal(sources)
        sources.tap()
        XCTAssertTrue(app.navigationBars["Hero content sources"].waitForExistence(timeout: 5))
        for (source, page, title, content) in [
            ("Random from Library", "libraries", "Random libraries", "All libraries on Home"),
            ("Collections", "collections", "Choose collections", "Weekend picks"),
            ("Discovery", "discovery", "Discovery", "Show provider labels")
        ] {
            let toggle = app.switches[source]
            reveal(toggle, fullyVisible: true)
            if toggle.value as? String != "1" { tapNativeSwitch(toggle) }
            let link = app.buttons["hero-settings-\(page)"]
            reveal(link)
            link.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), app.debugDescription)
            let control = page == "collections" ? app.buttons[content] : app.staticTexts[content].firstMatch
            XCTAssertTrue(control.waitForExistence(timeout: 3), app.debugDescription)
            if page == "discovery" {
                let labels = app.switches["Show provider labels"]
                let before = labels.value as? String
                tapNativeSwitch(labels)
                XCTAssertNotEqual(labels.value as? String, before)
            }
            app.navigationBars[title].buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars["Hero content sources"].waitForExistence(timeout: 3))
            XCTAssertEqual(toggle.value as? String, "1", "Nested navigation must not replace the source settings.")
        }
    }

    private func finishHomeEditing() {
        app.buttons["home-edit-close"].tap()
        app.buttons["home-edit-done"].tap()
    }

    private func openHomeSections() {
        let sections = app.buttons["home-sections-settings"]
        XCTAssertTrue(sections.waitForExistence(timeout: 5), app.debugDescription)
        sections.tap()
        XCTAssertTrue(app.navigationBars["Home rows"].waitForExistence(timeout: 3), app.debugDescription)
    }

    func testHomeSectionArtworkAndMergeKeepSeparateActions() {
        openSettingsPage("Edit Home")
        let add = app.buttons["home-edit-add"]
        let options = app.buttons["home-edit-options"]
        XCTAssertLessThan(add.frame.maxX, options.frame.minX)
        XCTAssertLessThan(options.frame.maxX, app.buttons["home-edit-done"].frame.minX)
        options.tap()
        let preset = app.buttons["home-row-preset"]
        XCTAssertTrue(preset.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(preset.frame.height, 44)
        XCTAssertLessThan(preset.frame.maxY, app.buttons["home-options-labels"].frame.minY)
        XCTAssertFalse(app.buttons["home-sections-settings"].exists)
        capture("home-options-from-settings")
        app.buttons["home-edit-close"].tap()
        let watching = app.buttons["home-edit-home-continueWatching"]
        XCTAssertTrue(watching.waitForExistence(timeout: 3), app.debugDescription)
        watching.tap()
        let merge = app.switches["home-merge-next-up"]
        let original = merge.value as? String
        let thumbnail = app.buttons["continue-watching-style-thumbnail"]
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertLessThan(thumbnail.frame.height, thumbnail.frame.width * 1.5,
                          "Artwork cards should scale with width, not keep the old 200pt swatch slot.")
        XCTAssertGreaterThanOrEqual(thumbnail.frame.height, 44)
        capture("home-section-compact-artwork")
        thumbnail.tap()
        XCTAssertTrue(app.navigationBars["Continue Watching"].exists)
        XCTAssertEqual(merge.value as? String, original)
        tapNativeSwitch(merge)
        let updated = merge.value as? String
        XCTAssertNotEqual(original, updated)
        app.buttons["home-edit-close"].tap()
        XCTAssertTrue(watching.wait(for: \.isHittable, toEqual: true, timeout: 3))
        watching.tap()
        XCTAssertEqual(merge.value as? String, updated)
        XCTAssertTrue(thumbnail.isSelected, app.debugDescription)
    }

    func testCreatingANamedUpcomingRowKeepsItsFiltersSeparateFromTheOriginal() {
        app.launchArguments = ["--collection-settings-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        openHomeSections()
        app.buttons["home-section-add"].tap()
        XCTAssertFalse(app.buttons["home-add-upcoming-copy"].exists)
        app.buttons["home-add-collection"].tap()
        XCTAssertTrue(app.navigationBars["Choose a source"].waitForExistence(timeout: 5))
        let upcoming = app.buttons["home-content-choice-upcoming"]
        reveal(upcoming)
        upcoming.tap()
        XCTAssertTrue(app.buttons["collection-section-source"].waitForExistence(timeout: 5))
        let otherEpisodes = app.switches["upcoming-include-otherEpisodes"]
        let name = app.textFields["collection-section-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), app.debugDescription)
        reveal(otherEpisodes)
        tapNativeSwitch(otherEpisodes)
        XCTAssertEqual(otherEpisodes.value as? String, "0")
        reveal(name)
        name.tap()
        name.typeText("Movie nights")
        app.buttons["collection-section-save"].tap()
        XCTAssertTrue(app.navigationBars["Home rows"].waitForExistence(timeout: 5))
        let original = app.buttons["home-section-home-upcoming"]
        reveal(original)
        original.tap()
        reveal(otherEpisodes)
        XCTAssertEqual(otherEpisodes.value as? String, "1")
        app.navigationBars.buttons["BackButton"].tap()
        let copy = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home-section-home-upcoming-")).firstMatch
        reveal(copy)
        XCTAssertTrue(copy.label.contains("Movie nights"), copy.label)
        copy.tap()
        reveal(otherEpisodes)
        XCTAssertEqual(otherEpisodes.value as? String, "0")
    }

    func testUpcomingLayoutCanBeSavedAndReset() {
        app.launchArguments = ["--collection-settings-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        openHomeSections()
        let row = app.buttons["home-section-home-upcoming"]
        let layout = app.buttons["collection-section-card-style"]
        for choice in ["Landscape", "Default"] {
            reveal(row)
            row.tap()
            XCTAssertTrue(layout.waitForExistence(timeout: 5))
            if choice == "Default" { XCTAssertEqual(layout.value as? String, "Landscape") }
            layout.tap()
            app.buttons[choice].tap()
            XCTAssertEqual(app.buttons["collection-section-title-logo"].exists, choice == "Landscape")
            app.buttons["home-section-name-save"].tap()
            XCTAssertTrue(app.navigationBars["Home rows"].waitForExistence(timeout: 5))
        }
        reveal(row)
        row.tap()
        XCTAssertTrue(layout.waitForExistence(timeout: 5))
        XCTAssertEqual(layout.value as? String, "Default")
    }

    func testHomeRowPresetsRequireConfirmationAndKeepRowsEditable() {
        openSettingsPage("Edit Home")
        app.buttons["home-edit-options"].tap()
        let preset = app.buttons["home-row-preset"]
        XCTAssertTrue(preset.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(preset.label.contains("Match server") || preset.value as? String == "Match server")
        preset.tap()
        let same = app.buttons["Match server"]
        XCTAssertTrue(same.waitForExistence(timeout: 3), app.debugDescription)
        same.tap()
        XCTAssertFalse(app.staticTexts["Replace your row arrangement?"].exists)

        preset.tap()
        app.buttons["Combined rows"].tap()
        XCTAssertTrue(app.staticTexts["Replace your row arrangement?"].waitForExistence(timeout: 3))
        capture("home-row-preset-confirmation")
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else {
            let dismissRegion = app.otherElements["PopoverDismissRegion"]
            XCTAssertTrue(dismissRegion.exists, app.debugDescription)
            dismissRegion.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.95)).tap()
        }
        XCTAssertTrue(app.staticTexts["Replace your row arrangement?"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(preset.label.contains("Match server") || preset.value as? String == "Match server")

        preset.tap()
        app.buttons["Combined rows"].tap()
        let confirm = app.buttons["Combined rows"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), app.debugDescription)
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Replace your row arrangement?"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.navigationBars["Home options"].exists)
        XCTAssertFalse(app.staticTexts["HIDDEN"].exists)
        XCTAssertTrue(preset.label.contains("Combined rows") || preset.value as? String == "Combined rows")
        capture("home-row-shared-preset")
        app.buttons["home-edit-close"].tap()
        XCTAssertTrue(app.buttons["home-edit-home-recentlyAdded"].waitForExistence(timeout: 3))
    }

    func testHomeRowNativeDragReordersAndPersists() {
        openSettingsPage("Edit Home")
        let hero = app.buttons["home-edit-hero"]
        let heroLabel = hero.label
        let watching = app.buttons["home-edit-home-continueWatching"]
        let watchlist = app.buttons["home-edit-home-watchlist"]
        XCTAssertTrue(watchlist.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertLessThan(watching.frame.minY, watchlist.frame.minY)
        capture("home-row-before-native-drag")
        let start = watching.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        let destination = watchlist.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.85))
        start.press(forDuration: 0.8, thenDragTo: destination, withVelocity: .slow, thenHoldForDuration: 1)
        let reordered = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in watching.frame.minY > watchlist.frame.minY }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [reordered], timeout: 3), .completed, app.debugDescription)
        XCTAssertTrue(app.buttons["home-edit-done"].isHittable)
        XCTAssertFalse(app.buttons["home-edit-close"].exists)
        capture("home-row-after-native-drag")
        app.buttons["home-edit-options"].tap()
        let preset = app.buttons["home-row-preset"]
        XCTAssertTrue(preset.label.contains("Custom") || preset.value as? String == "Custom")
        finishHomeEditing()
        categoryButton("Edit Home").tap()
        XCTAssertTrue(hero.waitForExistence(timeout: 3))
        XCTAssertEqual(hero.label, heroLabel)
        XCTAssertGreaterThan(watching.frame.minY, watchlist.frame.minY)
    }

    func testScreenCustomizationHierarchyKeepsNavigationAndPageScopesSeparate() {
        openSettingsPage("App navigation")
        let tabs = app.buttons["library-tab-preview-recommended"]
        let labels = app.buttons["library-customize-labels"]
        reveal(labels)
        XCTAssertLessThan(tabs.frame.maxY, labels.frame.minY)
        XCTAssertFalse(app.staticTexts["Recommended rows"].exists)
        XCTAssertFalse(app.buttons["home-row-preset"].exists)
        XCTAssertFalse(app.buttons["home-section-reorder"].exists)
        capture("library-customization-scopes")
        openSettingsPage("Detail Page")
        let detailLabels = app.buttons["detail-customize-labels"]
        reveal(detailLabels)
        let trailers = app.buttons["detail-trailers-music"]
        XCTAssertTrue(trailers.exists)
        XCTAssertLessThan(trailers.frame.maxY, detailLabels.frame.minY)
        XCTAssertFalse(app.buttons["home-section-reorder"].exists)
        capture("detail-customization-scopes")
        detailLabels.tap()
        XCTAssertTrue(app.buttons["card-label-view-episodes"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["card-label-page"].exists, "Detail labels stay in the existing scoped editor.")
    }

    func testHomeSectionsCanBeRemovedAndAddedWithoutChangingTheirSettings() {
        openSettingsPage("Edit Home")
        let watching = app.buttons["home-edit-home-continueWatching"]
        watching.tap()
        let merge = app.switches["home-merge-next-up"]
        tapNativeSwitch(merge)
        let value = merge.value as? String
        app.buttons["home-edit-close"].tap()
        app.buttons["home-remove-home-continueWatching"].tap()
        XCTAssertTrue(watching.waitForNonExistence(timeout: 3))
        app.buttons["home-edit-options"].tap()
        app.buttons["home-hidden-continue-watching-settings"].tap()
        XCTAssertTrue(app.navigationBars["Continue Watching"].waitForExistence(timeout: 3))
        XCTAssertEqual(merge.value as? String, value)
        XCTAssertFalse(app.buttons["home-section-remove"].exists)
        app.navigationBars["Continue Watching"].buttons["BackButton"].tap()
        app.buttons["home-edit-close"].tap()
        app.buttons["home-edit-add"].tap()
        XCTAssertEqual(app.buttons["home-add-collection"].label, "Custom row")
        app.buttons["home-add-existing"].tap()
        app.buttons["home-add-home-continueWatching"].tap()
        XCTAssertTrue(watching.wait(for: \.isHittable, toEqual: true, timeout: 5))
        watching.tap()
        XCTAssertEqual(merge.value as? String, value)
        capture("home-section-restored-settings")
    }

    func testFeaturedCardIncludingMetadataAndBottomPaddingSelectsExactlyOnce() {
        app.launchArguments = ["--featured-card-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let card = app.buttons["Featured title"]
        XCTAssertTrue(card.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(card.frame.width, min(440, max(220, app.windows.firstMatch.frame.width - 48)), accuracy: 1)
        XCTAssertEqual(card.frame.height, card.frame.width * 1.125, accuracy: 1,
                       "The touch target must cover the artwork's full height, not just its upper image.")
        capture("featured-card-touch-target")
        let count = app.staticTexts["featured-selection-count"]
        for (index, point) in [
            CGVector(dx: 0.5, dy: 0.15),
            CGVector(dx: 0.5, dy: 0.75),
            CGVector(dx: 0.5, dy: 0.90),
            CGVector(dx: 0.85, dy: 0.96)
        ].enumerated() {
            card.coordinate(withNormalizedOffset: point).tap()
            XCTAssertTrue(count.wait(for: \.label, toEqual: "\(index + 1)", timeout: 3),
                          "The entire card must select exactly once at \(point): \(app.debugDescription)")
        }
        let following = app.staticTexts["featured-following-row"]
        let initialY = following.frame.minY
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
            .press(forDuration: 0.05, thenDragTo:
                card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        XCTAssertLessThan(following.frame.minY, initialY - 80)
        XCTAssertEqual(count.label, "4", "Scrolling must not activate the card.")
    }

    func testCollectionSelectionOpensEditorAndKeepsSettingsAcrossNestedNavigation() {
        app.launchArguments = [
            "--collection-settings-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launch()
        openHomeSections()
        let add = app.buttons["home-section-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10), app.debugDescription)
        add.tap()
        app.buttons["home-add-collection"].tap()
        XCTAssertTrue(app.navigationBars["Choose a source"].waitForExistence(timeout: 5))
        let source = app.buttons["collection-section-source"]
        let layout = app.buttons["collection-section-layout-landscape"]
        let done = app.buttons["home-content-done"]
        XCTAssertFalse(done.exists)
        app.buttons["home-content-collections"].tap()
        let weekend = button("Weekend picks")
        XCTAssertTrue(weekend.waitForExistence(timeout: 5), app.debugDescription)
        weekend.tap()
        XCTAssertTrue(app.navigationBars["Create row"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(source.label.contains("Weekend picks"))
        XCTAssertFalse(app.buttons["collection-section-display"].exists)
        reveal(layout)
        layout.tap()
        XCTAssertTrue(layout.isSelected)
        XCTAssertTrue(app.staticTexts["Orbit"].waitForExistence(timeout: 5), app.debugDescription)
        capture("collection-section-created-from-picker")
        let save = app.buttons["collection-section-save"]
        save.tap()
        XCTAssertTrue(app.navigationBars["Home rows"].waitForExistence(timeout: 5))
        reveal(weekend)
        weekend.tap()
        XCTAssertTrue(app.navigationBars["Edit row"].waitForExistence(timeout: 5))
        source.tap()
        app.buttons["home-content-collections"].tap()
        let favorites = button("Favorites")
        XCTAssertTrue(favorites.waitForExistence(timeout: 5), app.debugDescription)
        favorites.tap()
        weekend.tap()
        done.tap()
        done.tap()
        XCTAssertTrue(layout.isSelected)
        save.tap()
        XCTAssertTrue(app.navigationBars["Home rows"].waitForExistence(timeout: 5))
        reveal(favorites)
        favorites.tap()
        XCTAssertTrue(app.navigationBars["Edit row"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(layout.isSelected)
        XCTAssertTrue(app.staticTexts["Orbit"].waitForExistence(timeout: 5))
        capture("collection-section-reopened-after-saving")
    }

    private func openSettingsPage(
        _ title: String, verifyTitleLayout: Bool = true, arguments: [String] = []
    ) {
        launch(settingsRoot: true, arguments: title == "Edit Home" ? arguments + ["--libraries-in-more"] : arguments)
        let parent: String? = switch title {
        case "Music player", "Circadian Mode": "Appearance"
        default: nil
        }
        if let parent {
            let row = categoryButton(parent)
            reveal(row, settingsMenu: true)
            row.tap()
            XCTAssertTrue(app.navigationBars[parent].waitForExistence(timeout: 3), app.debugDescription)
        }

        let heading = title == "Detail Page" ? "Movie & show details" : title
        let row = parent == nil ? categoryButton(heading) : button(heading)
        reveal(row, settingsMenu: parent == nil)
        row.tap()
        if heading == "Edit Home" {
            XCTAssertTrue(app.buttons["home-edit-add"].waitForExistence(timeout: 5), app.debugDescription)
            return
        }
        XCTAssertTrue(app.navigationBars[heading].waitForExistence(timeout: 3), app.debugDescription)
        if verifyTitleLayout { assertInlineTitle(heading) }
    }

    private func revealSyncErasureControl(_ element: XCUIElement) {
        for _ in 0..<8 {
            if element.isHittable { return }
            app.scrollViews["cloud-sync-erase-review"].swipeUp()
        }
        XCTAssertTrue(element.isHittable, app.debugDescription)
    }

    private func assertInlineTitle(_ title: String, centered: Bool = true) {
        let bar = app.navigationBars[title]
        let heading = bar.staticTexts[title].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 3), app.debugDescription)
        var titleRegion = bar.frame
        let sidebar = app.navigationBars.containing(.searchField, identifier: "Search settings").firstMatch
        // iPad reports a full-window bar, but centers its title in the detail column.
        if sidebar.exists, sidebar.frame.width < bar.frame.width {
            // Floating iPad sidebars have an outer inset and the same gap on their inner edge.
            if sidebar.frame.midX < bar.frame.midX {
                titleRegion.origin.x = sidebar.frame.maxX + max(0, sidebar.frame.minX - bar.frame.minX)
                titleRegion.size.width = bar.frame.maxX - titleRegion.minX
            } else {
                titleRegion.size.width = sidebar.frame.minX - bar.frame.minX
                    - max(0, bar.frame.maxX - sidebar.frame.maxX)
            }
        }
        if centered {
            XCTAssertEqual(heading.frame.midX, titleRegion.midX, accuracy: 4, app.debugDescription)
        } else {
            XCTAssertGreaterThanOrEqual(heading.frame.minX, titleRegion.minX)
            XCTAssertLessThanOrEqual(heading.frame.maxX, titleRegion.maxX)
        }
        XCTAssertLessThanOrEqual(bar.frame.height, 64, "Subpages must not reserve a large-title block.")
        XCTAssertLessThanOrEqual(heading.frame.height, 32, "Subpages must use the native inline title font.")
    }

    private func tapNativeSwitch(_ row: XCUIElement) {
        let control = row.switches.firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 3), "Expected the native switch inside its labeled row.")
        control.tap()
    }

    private func button(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "label == %@ OR label BEGINSWITH %@", title, title + ","
        )).firstMatch
    }

    private func categoryButton(_ title: String) -> XCUIElement {
        let identifiers = [
            "Playback": "playback", "Subtitles": "subtitles", "Trailers & theme music": "trailersAndMusic", "Live TV": "liveTV",
            "Sources": "libraries", "Appearance": "appearance", "Edit Home": "editHome",
            "App navigation": "navigation", "Movie & show details": "detail", "Ratings & spoilers": "ratingsAndSpoilers",
            "Trackers": "trackers", "Language": "language"
        ]
        if let identifier = identifiers[title] {
            return app.buttons["settings-category-\(identifier)"]
        }
        return button(title)
    }

    private func seconds(_ count: Int) -> String {
        Duration.seconds(count).formatted(.units(allowed: [.seconds], width: .abbreviated).locale(Locale(identifier: "en_US")))
    }

    private func launch(settingsRoot: Bool = false, arguments: [String] = []) {
        app.launchArguments = [
            settingsRoot ? "--settings-interaction-fixture" : "--appearance-interaction-fixture",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ] + arguments
        app.launch()
    }

    private func launchNavigation(
        settingsInMore: Bool = false,
        directPresentation: Bool = false,
        settingsFirst: Bool = false,
        arguments: [String] = []
    ) {
        app.launchArguments = [
            "--navigation-interaction-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ] + arguments
        if settingsInMore { app.launchArguments.append("--settings-in-more") }
        if directPresentation { app.launchArguments.append("--settings-direct-presentation") }
        if settingsFirst { app.launchArguments.append("--settings-first") }
        app.launch()
    }

    private func settingsPageFrame(containing identifier: String) -> CGRect {
        var frame = app.scrollViews.containing(.any, identifier: identifier).firstMatch.frame
        let sidebar = app.navigationBars["Settings"]
        // iPad's scroll view extends behind the floating sidebar; its content uses the safe area.
        if sidebar.exists, sidebar.frame.width < frame.width {
            if sidebar.frame.midX < frame.midX {
                frame = CGRect(x: sidebar.frame.maxX, y: frame.minY,
                               width: frame.maxX - sidebar.frame.maxX, height: frame.height)
            } else {
                frame.size.width = sidebar.frame.minX - frame.minX
            }
        }
        return frame
    }

    private func reveal(
        _ element: XCUIElement,
        settingsMenu: Bool = false,
        towardTop: Bool = false,
        fullyVisible: Bool = false
    ) {
        for _ in 0..<10 {
            var scroll = settingsMenu
                ? app.scrollViews.firstMatch
                : (app.collectionViews.count > 0
                    ? app.collectionViews.element(boundBy: app.collectionViews.count - 1)
                    : app.scrollViews.element(boundBy: app.scrollViews.count - 1))
            if element.exists, !element.identifier.isEmpty {
                let collection = app.collectionViews.containing(.any, identifier: element.identifier).firstMatch
                let container = app.scrollViews.containing(.any, identifier: element.identifier).firstMatch
                if !settingsMenu, collection.exists {
                    scroll = collection
                } else if container.exists {
                    scroll = container
                }
            }
            var viewport = scroll.frame.intersection(app.windows.firstMatch.frame)
            if fullyVisible, app.navigationBars.firstMatch.exists {
                let top = max(viewport.minY, app.navigationBars.firstMatch.frame.maxY)
                let search = app.searchFields.firstMatch
                let bottom = settingsMenu && search.exists && search.frame.minY > viewport.midY
                    ? min(viewport.maxY, search.frame.minY) : viewport.maxY
                viewport = CGRect(x: viewport.minX, y: top, width: viewport.width,
                                  height: max(0, bottom - top))
            }
            if element.exists && element.isHittable
                && (!fullyVisible || viewport.contains(element.frame)) {
                return
            }
            if fullyVisible, element.exists, element.frame.minY < viewport.minY {
                scroll.swipeDown()
            } else if fullyVisible, element.exists, element.frame.maxY > viewport.maxY {
                scroll.swipeUp()
            } else if towardTop {
                scroll.swipeDown()
            } else {
                scroll.swipeUp()
            }
        }
        XCTFail("Could not reveal the requested row before tapping it. \(app.debugDescription)")
    }

    private func capture(_ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
        for (index, screen) in XCUIScreen.screens.enumerated() where index > 0 {
            let display = XCTAttachment(screenshot: screen.screenshot())
            display.name = "\(name)-display-\(index)"
            display.lifetime = .keepAlways
            add(display)
        }
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = name + "-hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }
}

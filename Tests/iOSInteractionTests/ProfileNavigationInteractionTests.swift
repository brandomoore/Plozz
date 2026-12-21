import XCTest

@MainActor
final class ProfileNavigationInteractionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        app.launchArguments = [
            "--navigation-interaction-fixture", "--profile-rail-fixture",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
    }

    override func tearDown() {
        if let testRun, testRun.failureCount > 0 { capture("profile-placement-failure") }
        app.terminate()
        app = nil
        super.tearDown()
    }

    func testHomeProfileMenuKeepsActionsOffTheAvatarAndReopensSettingsAndEdit() {
        app.launch()
        let profile = app.buttons["home-profile-menu"]
        let edit = app.buttons["home-profile-edit"]
        let settings = app.buttons["home-profile-settings"]
        let close = app.buttons["Close"]
        let done = app.buttons["home-edit-done"]
        var overlappedTrigger = false
        func openMenu() {
            XCTAssertTrue(profile.wait(for: \.isHittable, toEqual: true, timeout: 10))
            let trigger = CGPoint(x: profile.frame.midX, y: profile.frame.midY)
            profile.tap()
            XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertTrue(edit.isHittable)
            if edit.frame.contains(trigger) || settings.frame.contains(trigger) {
                overlappedTrigger = true
            }
        }
        for attempt in 1...2 {
            openMenu()
            if attempt == 1 { capture("home-profile-menu") }
            settings.tap()
            XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5))
            if attempt == 1 { capture("home-profile-settings") }
            close.tap()
            openMenu()
            edit.tap()
            XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 5))
            done.tap()
        }
        XCTAssertTrue(profile.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(overlappedTrigger, "A second tap on the avatar must not land on an action.")
    }

    func testVerticalRailKeepsProfileInTheSamePlaceAcrossRootPages() {
        app.launch()
        XCTAssertTrue(app.staticTexts["profile-toolbar-layout"].wait(
            for: \.label, toEqual: "vertical", timeout: 10
        ), "Run this case on a device with a native vertical toolbar.")
        verifyPages(["Home", "Watchlist", "Live TV", "Downloads", "Search"], vertical: true)
    }

    func testVerticalRailKeepsProfileInPlaceOnMusicAndUpcoming() {
        app.launchArguments.append("--music-navigation-fixture")
        app.launch()
        XCTAssertTrue(app.staticTexts["profile-toolbar-layout"].wait(
            for: \.label, toEqual: "vertical", timeout: 10
        ))
        verifyPages(["Home", "Music", "Upcoming"], vertical: true)
    }

    func testVerticalSearchFilterFollowsProfileOnlyWhileBrowsing() {
        app.launchArguments = ["--search-keyboard-fixture", "--search-with-discover",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let profile = app.buttons["Settings for Search viewer"]
        XCTAssertTrue(profile.wait(for: \.isHittable, toEqual: true, timeout: 10))
        let filter = app.buttons["discover-filter-menu"]
        assertRailAction(filter, below: profile)
        capture("profile-rail-discover")
        app.textFields["Search your libraries"].tap()
        XCTAssertTrue(filter.waitForNonExistence(timeout: 5))
        app.buttons["Cancel search"].tap()
        assertRailAction(filter, below: profile)
    }

    func testOrdinaryDevicesKeepTopRightProfilesAndInlineSearch() {
        app.launch()
        XCTAssertTrue(app.staticTexts["profile-toolbar-layout"].wait(
            for: \.label, toEqual: "horizontal", timeout: 10
        ), "Run this case on a device without a native vertical toolbar.")
        verifyPages(["Home", "Watchlist", "Downloads"], vertical: false)
        select("Search")
        let inlineAvatar = app.buttons["search-settings-avatar"]
        XCTAssertTrue(inlineAvatar.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(app.navigationBars.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Settings for ")
        ).firstMatch.exists)
        inlineAvatar.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
    }

    func testPinnedLibraryUsesRootTitleAndProfileMenu() {
        app.launchArguments.append("--navigation-scroll-fixture")
        app.launch()
        let layout = app.staticTexts["profile-toolbar-layout"]
        XCTAssertTrue(layout.waitForExistence(timeout: 10))
        let movies = app.buttons["Movies"].firstMatch
        XCTAssertTrue(movies.wait(for: \.isHittable, toEqual: true, timeout: 10))
        let profiles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Settings for "))
        XCTAssertTrue(profiles.firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 10))
        let homeFrame = profiles.firstMatch.frame
        select("Downloads")
        let downloads = app.staticTexts["Downloads"].firstMatch
        XCTAssertTrue(downloads.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let reference = downloads.frame
        capture("downloads-header-\(layout.label)")
        movies.tap()
        let profile = app.buttons["library-profile-menu"]
        XCTAssertTrue(profile.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        XCTAssertEqual(profiles.count, 1)
        XCTAssertFalse(app.buttons["library-edit"].exists)
        XCTAssertFalse(app.buttons["BackButton"].exists)
        let title = app.scrollViews["library-page"].staticTexts["Movies"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(title.frame.minX, reference.minX, accuracy: 1)
        XCTAssertEqual(title.frame.midY, reference.midY, accuracy: 1)
        XCTAssertEqual(title.frame.height, reference.height, accuracy: 1)
        if layout.label == "vertical" {
            XCTAssertEqual(profile.frame.midX, homeFrame.midX, accuracy: 2)
            XCTAssertEqual(profile.frame.midY, homeFrame.midY, accuracy: 2)
        } else {
            XCTAssertEqual(title.frame.midY, profile.frame.midY, accuracy: 1)
        }
        capture("pinned-library-\(layout.label)")
        profile.tap()
        let edit = app.buttons["library-profile-edit"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(edit.label, "Edit library")
        XCTAssertTrue(app.buttons["library-profile-settings"].exists)
        edit.tap()
        let library = app.buttons["edit-library-choose"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        XCTAssertTrue(library.label.contains("Movies"))
        app.buttons["Close"].tap()
        XCTAssertTrue(profile.wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.buttons["library-mode-titles"].tap()
        XCTAssertTrue(app.staticTexts["Navigation item 01"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(title.frame.midY, reference.midY, accuracy: 1)
        capture("pinned-library-browse-\(layout.label)")
        if layout.label == "vertical" {
            XCTAssertEqual(profile.frame.midX, homeFrame.midX, accuracy: 2)
            XCTAssertEqual(profile.frame.midY, homeFrame.midY, accuracy: 2)
        }
        profile.tap()
        let settings = app.buttons["library-profile-settings"]
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
        settings.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
    }

    func testRestrictedLibraryProfileOpensSettingsWithoutEditing() {
        app.launchArguments += ["--navigation-scroll-fixture", "--restricted-library-fixture"]
        app.launch()
        select("Movies")
        XCTAssertTrue(app.buttons["library-mode-titles"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["library-edit"].exists)
        XCTAssertFalse(app.buttons["library-profile-menu"].exists)
        let profile = app.buttons["Settings for Navigation"].firstMatch
        XCTAssertTrue(profile.wait(for: \.isHittable, toEqual: true, timeout: 5))
        profile.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
    }

    private func verifyPages(_ pages: [String], vertical: Bool) {
        var homeFrame: CGRect?
        for title in pages {
            select(title)
            let avatars = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Settings for "))
            let avatar = avatars.firstMatch
            XCTAssertTrue(avatar.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
            XCTAssertEqual(avatars.count, 1, "Exactly one profile entry on \(title).")
            if let homeFrame {
                if vertical {
                    XCTAssertEqual(avatar.frame.midX, homeFrame.midX, accuracy: 2, "\(title) profile X")
                }
                if !vertical && title == "Downloads" {
                    XCTAssertTrue(app.buttons["downloads-settings-avatar"].exists)
                    XCTAssertEqual(avatar.frame.midY, app.buttons["Download Settings"].frame.midY, accuracy: 2)
                } else {
                    XCTAssertEqual(avatar.frame.midY, homeFrame.midY, accuracy: 2, "\(title) profile Y")
                }
            } else {
                homeFrame = avatar.frame
                XCTAssertGreaterThan(avatar.frame.midX, app.frame.midX)
            }
            if !vertical {
                // Native grouped actions have different padding from a single horizontal item.
                XCTAssertGreaterThan(avatar.frame.midX, app.frame.maxX - 80)
                if title == "Home" {
                    XCTAssertEqual(avatar.identifier, "home-profile-menu")
                } else {
                    XCTAssertEqual(app.navigationBars.buttons.matching(
                        NSPredicate(format: "label BEGINSWITH %@", "Settings for ")
                    ).firstMatch.exists, title != "Downloads")
                }
            }
            if vertical {
                switch title {
                case "Watchlist":
                    assertRailAction(app.buttons["watchlist-filter-menu"], below: avatar)
                    assertRailAction(app.buttons["watchlist-sort-menu"], below: avatar)
                case "Downloads":
                    assertRailAction(app.buttons["Download Settings"], below: avatar)
                case "Upcoming":
                    assertRailAction(app.buttons["upcoming.filters"], below: avatar)
                    assertRailAction(app.buttons["upcoming.calendar"], below: avatar)
                default: break
                }
            }
            if vertical && title == "Search" {
                XCTAssertFalse(app.buttons["search-settings-avatar"].exists)
                let field = app.textFields["Search your libraries"]
                XCTAssertTrue(field.isHittable)
                field.tap()
                field.typeText("Sample")
                let entered = expectation(for: NSPredicate(format: "value == %@", "Sample"), evaluatedWith: field)
                wait(for: [entered], timeout: 5)
                XCTAssertEqual(field.value as? String, "Sample", app.debugDescription)
                app.buttons["Clear search"].tap()
            }
            capture("profile-\(vertical ? "rail" : "top")-\(title)")
            let opensHomeMenu = avatar.identifier == "home-profile-menu"
            avatar.tap()
            if opensHomeMenu {
                app.buttons["home-profile-settings"].tap()
            }
            let close = app.buttons["Close"]
            XCTAssertTrue(close.waitForExistence(timeout: 10), app.debugDescription)
            close.tap()
            XCTAssertTrue(avatar.wait(for: \.isHittable, toEqual: true, timeout: 5))
        }
    }

    private func assertRailAction(_ action: XCUIElement, below profile: XCUIElement) {
        XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertEqual(action.frame.midX, profile.frame.midX, accuracy: 2, action.identifier)
        XCTAssertGreaterThanOrEqual(action.frame.minY, profile.frame.maxY, action.identifier)
    }

    private func select(_ title: String) {
        let tab = app.buttons[title].firstMatch
        XCTAssertTrue(tab.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        tab.tap()
    }

    private func capture(_ name: String) {
        for (index, screen) in XCUIScreen.screens.enumerated() {
            let attachment = XCTAttachment(screenshot: screen.screenshot())
            attachment.name = "\(name)-screen-\(index)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}

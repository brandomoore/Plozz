import XCTest
import UIKit
import notify

@MainActor
final class ShowcaseNavigationTests: XCTestCase {
    func testRapidDownTwiceFromFeaturedHeroFocusesSecondShelf() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--stale-showcase-entry", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let hero = app.buttons["home-hero-action-row"]
        var before: XCUIScreenshot?
        let ready = NSPredicate { [self] _, _ in
            guard hero.exists, hero.hasFocus, hero.label == "Harbor Signal, Resume" else { return false }
            // The focus leaf is transparent and can be ready before Resume is drawn.
            // Look for its broad bright fill, not just a few pixels of text.
            let frame = hero.frame
            let viewport = app.frame
            let shot = app.screenshot()
            before = shot
            guard frame.width >= 160, frame.height > 0, viewport.contains(frame),
                  let image = shot.image.cgImage else { return false }
            let sx = CGFloat(image.width) / viewport.width, sy = CGFloat(image.height) / viewport.height
            let primary = CGRect(x: (frame.minX - viewport.minX) * sx, y: (frame.midY - 12 - viewport.minY) * sy,
                                 width: 160 * sx, height: 24 * sy)
            guard let crop = image.cropping(to: primary), let bright = try? brightPixelCount(in: crop) else { return false }
            return bright > crop.width * crop.height / 3
        }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 15)
        let witness = XCTAttachment(screenshot: before ?? app.screenshot())
        witness.name = "Featured hero before Down"
        witness.lifetime = .keepAlways
        add(witness)
        XCTAssertEqual(result, .completed, "Expected a painted, focused Resume action before input.")

        let remote = XCUIRemote.shared
        remote.press(.down)
        remote.press(.down)

        let second = app.buttons["Shelf 2 movie"]
        let move = app.staticTexts["showcase-native-down"]
        let arrived = NSPredicate { _, _ in
            second.exists && second.hasFocus && move.exists && move.label == "Shelf 1 movie → Shelf 2 movie"
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: arrived, object: nil)], timeout: 5),
                       .completed, "Expected native Down from shelf 1 to shelf 2.\n\(app.debugDescription)")
    }

    func testLoadingDiscoveryCannotHideShortRowGutters() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        let release = "com.thatcube.Plozz.DiscoveryShortRow.\(UUID())"
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--immersive-home",
            "--short-showcase-rows", "--showcase-discover-fixture", "--discovery-short-row"
        ]
        app.launchEnvironment["PLOZZ_HOME_DISCOVER_RELEASE_NOTIFICATION"] = release
        app.launch()
        defer { notify_post(release); app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["Fixture movie 24"].waitForExistence(timeout: 15))
        let discovery = app.staticTexts["home-fixture-discover-state"]
        XCTAssertEqual(discovery.label, "pending")
        func expectFocus(_ index: Int, _ message: String = "") {
            let target = app.buttons["Fixture movie \(index)"]
            let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "hasFocus == true"), object: target
            )], timeout: 15)
            if result != .completed {
                let tree = XCTAttachment(string: app.debugDescription)
                tree.lifetime = .keepAlways
                add(tree)
                let image = XCTAttachment(screenshot: app.screenshot())
                image.lifetime = .keepAlways
                add(image)
            }
            XCTAssertEqual(result, .completed, message)
        }
        let first = app.buttons["Fixture movie 0"]
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        if !first.hasFocus { XCUIRemote.shared.press(.right) }
        expectFocus(0)
        for _ in 0..<5 { XCUIRemote.shared.press(.right) }
        expectFocus(5)
        XCUIRemote.shared.press(.down)
        expectFocus(24, "The one-card row must remain reachable past a non-focusable loading row.")
        XCUIRemote.shared.press(.down)
        expectFocus(44)
        for _ in 0..<5 { XCUIRemote.shared.press(.right) }
        expectFocus(49)
        XCUIRemote.shared.press(.up)
        expectFocus(24)
        notify_post(release)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "ready"), object: discovery
        )], timeout: 15), .completed)
        XCUIRemote.shared.press(.up)
        let discoveredCard = app.buttons.matching(NSPredicate(
            format: "hasFocus == true AND label MATCHES %@", "Fixture movie (48[0-9]|49[0-9]|50[0-3])"
        )).firstMatch
        XCTAssertTrue(discoveredCard.waitForExistence(timeout: 15))
        let firstDiscoveryCard = discoveredCard.label
        for _ in 0..<5 { XCUIRemote.shared.press(.right) }
        XCTAssertTrue(discoveredCard.waitForExistence(timeout: 15))
        XCTAssertNotEqual(discoveredCard.label, firstDiscoveryCard, "Navigate the curated row without assuming its order.")
        XCUIRemote.shared.press(.down)
        expectFocus(24, "Loading completion must restore the newly available adjacent row.")
    }

    func testNativeSidebarShowcaseCannotSkipShortRows() throws {
        try checkShortRows(navigation: "--native-sidebar-home")
    }

    func testPinnedShowcaseCannotSkipShortRows() throws {
        try checkShortRows(navigation: "--pinned-home")
    }

    func testShowcaseWithoutHeroCannotSkipShortRows() throws {
        try checkShortRows(navigation: "--native-sidebar-home", showsHero: false)
    }

    func testTopBarShowcaseCannotSkipShortRows() throws {
        try checkShortRows(navigation: "--top-bar-home")
    }

    func testHighlightedShowcaseChoosesNearestCardInShortRows() throws {
        try checkShortRows(navigation: "--native-sidebar-home", focusStyle: "highlight")
    }

    private func checkShortRows(
        navigation: String, showsHero: Bool = true, focusStyle: String = "system"
    ) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", navigation, "--short-showcase-rows", "--focus-style=\(focusStyle)",
            showsHero ? "--hero-showcase-home" : "--immersive-home"
        ]
        app.launch()
        defer { app.terminate() }
        if showsHero {
            let hero = app.buttons["home-hero-action-row"]
            XCTAssertTrue(hero.waitForExistence(timeout: 30))
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in hero.hasFocus }, object: nil
            )], timeout: 15), .completed, app.debugDescription)
            XCUIRemote.shared.press(.down)
        } else {
            XCTAssertTrue(app.buttons["Fixture movie 0"].waitForExistence(timeout: 30))
        }
        waitForStableCard(in: app)

        func assertRow(_ indices: Range<Int>) throws {
            waitForStableCard(in: app)
            let card = focusedCard(in: app)
            let index = try XCTUnwrap(Int(card.label.split(separator: " ").last ?? ""))
            XCTAssertTrue(indices.contains(index), "Expected row \(indices), focused \(card.label).")
            XCTAssertTrue(card.isHittable)
        }
        func moveToRightSide() {
            for _ in 0..<5 { XCUIRemote.shared.press(.right) }
            waitForStableCard(in: app)
            XCTAssertGreaterThan(focusedCard(in: app).frame.midX, app.frame.width * 0.6)
        }

        moveToRightSide()
        let departure = focusedCard(in: app).frame
        XCUIRemote.shared.press(.down)
        try assertRow(24..<44)
        let arrival = focusedCard(in: app).frame
        XCTAssertLessThanOrEqual(abs(arrival.midX - departure.midX), (arrival.width + departure.width) / 2,
                                 "Full rows must retain native column-aligned entry.")

        for count in 1...3 {
            let shortStart = 44 + (count - 1) * 40
            let wideStart = shortStart + 20
            moveToRightSide()
            XCUIRemote.shared.press(.down)
            try assertRow(shortStart..<(shortStart + count))
            XCTAssertEqual(focusedCard(in: app).label, "Fixture movie \(shortStart + count - 1)",
                           "Entering from the right must choose the nearest card, not the row's first card.")
            XCUIRemote.shared.press(.down)
            try assertRow(wideStart..<(wideStart + 20))
            moveToRightSide()
            XCUIRemote.shared.press(.up)
            try assertRow(shortStart..<(shortStart + count))
            XCTAssertEqual(focusedCard(in: app).label, "Fixture movie \(shortStart + count - 1)")
            XCUIRemote.shared.press(.down)
            try assertRow(wideStart..<(wideStart + 20))
            for _ in 0..<20 {
                if focusedCard(in: app).label == "Fixture movie \(wideStart)" { break }
                XCUIRemote.shared.press(.left)
            }
            try assertRow(wideStart..<(wideStart + 1))
            XCUIRemote.shared.press(.up)
            try assertRow(shortStart..<(shortStart + 1))
            XCUIRemote.shared.press(.down)
            try assertRow(wideStart..<(wideStart + 20))
            if count == 3 {
                XCUIRemote.shared.press(.right)
                try assertRow((wideStart + 1)..<(wideStart + 2))
                XCUIRemote.shared.press(.up)
                try assertRow((shortStart + 1)..<(shortStart + 2))
                XCUIRemote.shared.press(.down)
                try assertRow(wideStart..<(wideStart + 20))
            }
        }
    }

    func testPinnedNavigationReturnsToFeaturedHeroWithOneRightPress() throws {
        try checkPinnedReturn(showcase: true, fromRows: false)
    }

    func testPinnedNavigationReturnsToShowcaseRowWithOneRightPress() throws {
        try checkPinnedReturn(showcase: true, fromRows: true)
    }

    func testPinnedNavigationReturnsToClassicRowsWithOneRightPress() throws {
        try checkPinnedReturn(showcase: false, fromRows: true)
    }

    private func checkPinnedReturn(showcase: Bool, fromRows: Bool) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--cached-home-hero",
            "--home-performance-fixture", "--held-home-artwork"
        ] + (showcase ? ["--hero-showcase-home"] : ["--hero-disabled-home"])
        app.launchEnvironment["PLZHFOCUS_STDOUT"] = "1"
        app.launch()
        defer { app.terminate() }
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        func awaitFocus(_ element: XCUIElement) {
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in element.exists && element.hasFocus }, object: nil
            )], timeout: 5), .completed, app.debugDescription)
        }
        if showcase { awaitFocus(hero) }
        if fromRows {
            if showcase { XCUIRemote.shared.press(.down) }
            waitForStableCard(in: app)
        }
        let originLabel = fromRows ? focusedCard(in: app).label : hero.label
        let returned = NSPredicate { [self] _, _ in
            fromRows
                ? focusedCard(in: app).elementType == .button && focusedCard(in: app).label == originLabel
                : hero.hasFocus && hero.label == originLabel
        }
        let home = app.buttons["Home"]
        for _ in 0..<3 {
            XCUIRemote.shared.press(.left)
            awaitFocus(home)
            XCUIRemote.shared.press(.right)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: returned, object: nil
            )], timeout: 5), .completed, app.debugDescription)
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            XCTAssertTrue(returned.evaluate(with: nil),
                          "Returned focus must remain in content without repeated Right input.")
        }
    }

    func testHeroBoundaryLatencyAcrossNavigationStyles() throws {
        for style in ["--pinned-home", "--top-bar-home", "--native-sidebar-home"] {
            let start = "com.thatcube.Plozz.HeroBoundary.\(UUID().uuidString)"
            let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            app.launchEnvironment["PLOZZ_HERO_BOUNDARY_START"] = start
            app.launchArguments = [
                "--production-home-fixture", style, "--hero-showcase-home", "--cached-home-hero",
                "--home-performance-fixture", "--held-home-artwork", "--hero-showcase-latency-probe"
            ]
            app.launch()
            defer { app.terminate() }
            let hero = app.buttons["home-hero-action-row"]
            XCTAssertTrue(hero.waitForExistence(timeout: 30))
            if !hero.hasFocus { XCUIRemote.shared.press(style == "--top-bar-home" ? .down : .select) }
            let report = app.staticTexts["hero-boundary-latency"]
            XCTAssertTrue(report.waitForExistence(timeout: 30))
            let ready = NSPredicate { _, _ in report.label == "ready" && hero.hasFocus }
            XCTAssertEqual(XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 15
            ), .completed)
            XCTAssertEqual(notify_post(start), UInt32(NOTIFY_STATUS_OK))
            let completed = NSPredicate { _, _ in !["waiting", "ready"].contains(report.label) }
            XCTAssertEqual(XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: completed, object: nil)], timeout: 40
            ), .completed)
            print("HERO_BOUNDARY_LATENCY \(style) \(report.label)")
            let data = Data(report.label.utf8)
            let samples = try JSONDecoder().decode([[String: Double]].self, from: data)
            XCTAssertEqual(samples.count, 10)
            XCTAssertTrue(samples.allSatisfy { ($0["firstFrameMS"] ?? .infinity) < 2000 })
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            attachment.name = "Hero boundary latency \(style)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testFeaturedHeroAndShowcaseRestoreTheSameSlideAndCard() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--hero-showcase-home",
            "--cached-home-hero", "--home-performance-fixture", "--distinct-home-artwork"
        ]
        app.launch()
        defer { app.terminate() }
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 30))
        let heroFocused = NSPredicate { _, _ in hero.hasFocus }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: heroFocused, object: nil)], timeout: 10
        ), .completed, app.debugDescription)
        let slide = hero.label
        XCUIRemote.shared.press(.down)
        waitForStableCard(in: app)
        XCUIRemote.shared.press(.right)
        waitForStableCard(in: app)
        let card = focusedCard(in: app).label
        for _ in 0..<3 {
            XCUIRemote.shared.press(.up)
            XCTAssertEqual(XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: heroFocused, object: nil)], timeout: 5
            ), .completed)
            XCTAssertEqual(hero.label, slide)
            XCUIRemote.shared.press(.down)
            waitForStableCard(in: app)
            XCTAssertEqual(focusedCard(in: app).label, card)
        }

        XCUIRemote.shared.press(.down)
        waitForStableCard(in: app)
        XCTAssertNotEqual(focusedCard(in: app).label, card)
        XCUIRemote.shared.press(.up)
        waitForStableCard(in: app)
        XCTAssertEqual(focusedCard(in: app).label, card)
    }

    func testFeaturedPosterShelvesWaitForHorizontalBrowsing() throws {
        try checkFeaturedPosterLookahead()
    }

    func testLegacyShowcaseWarmsPostersOnTheFirstHorizontalMove() throws {
        try checkFeaturedPosterLookahead(extraArguments: ["-PlozzHardwareTier", "legacy"])
    }

    private func checkFeaturedPosterLookahead(extraArguments: [String] = []) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--native-sidebar-home", "--hero-showcase-home",
            "--cached-home-hero", "--short-showcase-rows", "--distinct-home-artwork", "--focus-style=system"
        ] + extraArguments
        // Full-width ordinary shelves 2 and 6; shelf 6 originally starts detached.
        let starts = [24, 104]
        app.launchEnvironment["PLOZZ_FIXTURE_POSTER_PROBE"] = starts.flatMap { Array($0..<($0 + 20)) }
            .map(String.init).joined(separator: ",")
        app.launch()
        defer { app.terminate() }
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 30))
        func awaitCondition(_ message: String, _ condition: @escaping () -> Bool) {
            let check = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [check], timeout: 10), .completed, message)
        }
        awaitCondition("Featured action must own focus") { hero.hasFocus }
        let probe = app.staticTexts["home-decoded-posters"]
        func decoded(_ index: Int) -> Bool {
            probe.exists && probe.label.split(separator: ",").contains(Substring(String(index)))
        }
        func press(_ key: XCUIRemote.Button, _ count: Int) {
            for _ in 0..<count { XCUIRemote.shared.press(key) }
        }
        for start in starts {
            press(.down, start == starts[0] ? 2 : 4)
            waitForStableCard(in: app)
            let label = focusedCard(in: app).label
            let entry = try XCTUnwrap(Int(label.split(separator: " ").last ?? ""))
            XCTAssertTrue((start..<(start + 20)).contains(entry), "Expected shelf starting at \(start); got \(label).")
            XCTAssertLessThan(entry + 12, start + 20, "The fixture needs 12 browsable posters past native entry.")
            awaitCondition("Vertical entry must load the displayed poster \(entry)") { decoded(entry) }
            XCTAssertFalse(decoded(entry + 12), "Attachment or vertical entry warmed an offscreen full poster.")
            XCTAssertFalse(decoded(entry + 9), "Entering a shelf is not a horizontal move.")
            press(.right, 1)
            awaitCondition("The first Right should warm eight posters ahead") { decoded(entry + 9) }
            press(.right, 3)
            waitForStableCard(in: app)
            XCTAssertEqual(focusedCard(in: app).label, "Fixture movie \(entry + 4)")
            awaitCondition("Right must warm a full poster eight cards ahead of focus") { decoded(entry + 12) }
            press(.right, 3)
            awaitCondition("Lookahead must continue past the lazy shelf edge") { decoded(entry + 15) }
            press(.right, 5)
            waitForStableCard(in: app)
            XCTAssertEqual(focusedCard(in: app).label, "Fixture movie \(entry + 12)")
            let witness = XCTAttachment(screenshot: app.screenshot())
            witness.name = "Featured horizontal traversal to poster \(entry + 12)"
            witness.lifetime = .keepAlways
            add(witness)
            press(.left, 12)
            waitForStableCard(in: app)
            XCTAssertEqual(focusedCard(in: app).label, "Fixture movie \(entry)")
        }
    }

    func testPartialServerFailureKeepsContinueWatchingFocusThroughReconciliation() throws {
        try checkPartialServerFailure(leavesResume: false)
    }

    func testPartialServerFailureDoesNotStealFocusBackFromDiscover() throws {
        try checkPartialServerFailure(leavesResume: true)
    }

    private func checkPartialServerFailure(leavesResume: Bool) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        let resumeNotification = "com.thatcube.Plozz.HomeFixtureRows.\(UUID().uuidString)"
        let publicationNotification = "com.thatcube.Plozz.HomeResumePublication.\(UUID().uuidString)"
        app.launchArguments = [
            "--production-home-fixture", "--immersive-home", "--showcase-discover-fixture",
            "--progressive-home-load", "--partial-home-failure"
        ]
        app.launchEnvironment["PLOZZ_HOME_ROWS_RELEASE_NOTIFICATION"] = resumeNotification
        app.launchEnvironment["PLOZZ_HOME_RESUME_PUBLICATION_NOTIFICATION"] = publicationNotification
        app.launch()
        defer {
            notify_post(resumeNotification)
            notify_post(publicationNotification)
            app.terminate()
        }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        let loading = app.descendants(matching: .any)["media-row-loading-entry"].firstMatch
        let focused = NSPredicate { _, _ in
            loading.exists && app.staticTexts["home-native-focus-history"].label.split(separator: "|").last == "Loading"
        }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: focused, object: nil)], timeout: 10
        ), .completed, app.debugDescription)
        let discoveryReady = NSPredicate { _, _ in
            app.staticTexts["home-fixture-discover-state"].label == "ready"
        }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: discoveryReady, object: nil)], timeout: 10
        ), .completed)

        XCTAssertEqual(notify_post(resumeNotification), UInt32(NOTIFY_STATUS_OK))
        let reconciling = NSPredicate { _, _ in app.staticTexts["home-resume-publication"].label == "waiting" }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: reconciling, object: nil)], timeout: 10
        ), .completed)
        XCTAssertTrue(loading.exists
                      && app.staticTexts["home-native-focus-history"].label.split(separator: "|").last == "Loading",
                      "A failed source must not replace the focused loading row while healthy cards reconcile.")
        XCTAssertEqual(app.staticTexts["home-fixture-resume-state"].label, "pending")
        var expectedCard = "Fixture movie 0"
        if leavesResume {
            XCUIRemote.shared.press(.down)
            waitForStableCard(in: app)
            expectedCard = focusedCard(in: app).label
            let index = try XCTUnwrap(Int(expectedCard.split(separator: " ").last ?? ""))
            XCTAssertTrue((24..<48).contains(index))
        }
        XCTAssertEqual(notify_post(publicationNotification), UInt32(NOTIFY_STATUS_OK))
        let ready = NSPredicate { [self] _, _ in
            app.staticTexts["home-fixture-resume-state"].label == "ready"
                && focusedCard(in: app).label == expectedCard
        }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 10
        ), .completed)
        let history = app.staticTexts["home-native-focus-history"].label
        XCTAssertTrue(history.contains("Loading"))
        XCTAssertTrue(history.contains(expectedCard))
        let movieLabels = history.split(separator: "|").filter { $0.hasPrefix("Fixture movie ") }
        XCTAssertTrue(movieLabels.allSatisfy { $0 == expectedCard },
                      "Row publication must never choose a different native focus target: \(history)")

        if !leavesResume {
            XCUIRemote.shared.press(.down)
            waitForStableCard(in: app)
            let index = try XCTUnwrap(Int(focusedCard(in: app).label.split(separator: " ").last ?? ""))
            XCTAssertTrue((24..<48).contains(index), "Normal navigation to Discover must remain available.")
        }
    }

    func testDiscoverUsesCachedCardsBeforeTheLiveRequestFinishes() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        let notification = "com.thatcube.Plozz.HomeFixtureDiscover.\(UUID().uuidString)"
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--immersive-home",
            "--showcase-discover-fixture", "--cached-showcase-discover"
        ]
        app.launchEnvironment["PLOZZ_HOME_DISCOVER_RELEASE_NOTIFICATION"] = notification
        app.launch()
        defer { notify_post(notification); app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        try enterMediaRow(in: app)
        XCTAssertTrue(app.staticTexts["Discover"].exists)
        XCUIRemote.shared.press(.down)
        waitForStableCard(in: app)
        let card = focusedCard(in: app)
        XCTAssertEqual(card.label, "Fixture movie 34", "The first Down must reach cached Discover without the network.")
        let before = card.frame
        XCTAssertEqual(notify_post(notification), UInt32(NOTIFY_STATUS_OK))
        let fresh = NSPredicate { _, _ in app.staticTexts["home-fixture-discover-state"].label == "ready" }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: fresh, object: nil)], timeout: 10
        ), .completed)
        waitForStableCard(in: app)
        XCTAssertEqual(focusedCard(in: app).label, card.label)
        XCTAssertEqual(focusedCard(in: app).frame.minY, before.minY, accuracy: 0.5)
    }

    func testDiscoverHeadingClearsFocusedTitlesRatingBadge() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--immersive-home",
            "--showcase-discover-fixture", "--cached-showcase-discover", "--showcase-rated-discover"
        ]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        try enterMediaRow(in: app)
        XCUIRemote.shared.press(.down)
        waitForStableCard(in: app)
        let badge = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH[c] %@", "IMDb rating")).firstMatch
        let heading = app.staticTexts["Discovery"]
        XCTAssertTrue(badge.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(heading.exists)
        let gap = heading.frame.minY - badge.frame.maxY
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "showcase-ratings-to-discover"
        image.lifetime = .keepAlways
        add(image)
        XCTAssertGreaterThanOrEqual(gap, 39, "Expected Home's 40-point metadata clearance; measured \(gap)")
    }

    func testLargestSeriesPostersKeepRatingAndGenresAboveEachShowcaseHeading() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--production-home-fixture", "--pinned-home", "--hero-showcase-home",
                               "--cached-home-hero", "--cw-density=extraLarge", "--showcase-series-hubs",
                               "--home-artwork-cache-namespace=series-hubs"]
        app.launch()
        defer { app.terminate() }
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 30))
        XCTAssertTrue(hero.wait(for: \.hasFocus, toEqual: true, timeout: 8))
        for (index, row, genre) in [(0, "Start Watching", "Comedy"), (24, "Rediscover", "Crime")] {
            XCUIRemote.shared.press(.down)
            waitForStableCard(in: app)
            XCTAssertEqual(focusedCard(in: app).label, "Fixture movie \(index)")
            let heading = app.staticTexts[row]
            let metadata = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", genre)).firstMatch
            let badge = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "TV-MA")).firstMatch
            XCTAssertTrue(app.images["showcase-title-logo"].firstMatch.waitForExistence(timeout: 8),
                          "Measure the decoded wordmark, not the fallback title.")
            XCTAssertTrue(metadata.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(heading.exists && badge.exists, app.debugDescription)
            let gap = heading.frame.minY - max(metadata.frame.maxY, badge.frame.maxY)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "\(row) at largest poster size (\(Int(gap))pt clearance)"
            shot.lifetime = .keepAlways
            add(shot)
            XCTAssertGreaterThanOrEqual(gap, 39, "\(row): metadata-to-heading gap \(gap)")
        }
    }

    func testDiscoverReservesItsHeadingBeforeAnUncachedRequestFinishes() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        let notification = "com.thatcube.Plozz.HomeFixtureDiscover.\(UUID().uuidString)"
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--immersive-home", "--showcase-discover-fixture"
        ]
        app.launchEnvironment["PLOZZ_HOME_DISCOVER_RELEASE_NOTIFICATION"] = notification
        app.launch()
        defer { notify_post(notification); app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        try enterMediaRow(in: app)
        let heading = app.staticTexts["Discover"]
        XCTAssertTrue(heading.exists, "An uncached row reserves its slot instead of inserting after navigation begins.")
        let before = heading.frame
        let focus = focusedCard(in: app).label
        XCTAssertEqual(notify_post(notification), UInt32(NOTIFY_STATUS_OK))
        let ready = NSPredicate { _, _ in app.staticTexts["home-fixture-discover-state"].label == "ready" }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 10
        ), .completed)
        waitForStableCard(in: app)
        XCTAssertEqual(heading.frame.minY, before.minY, accuracy: 0.5)
        XCTAssertEqual(focusedCard(in: app).label, focus)
    }

    func testLowerRowArrivalDoesNotMoveFocusOrTheContinueWatchingAnchor() throws {
        try checkUnrequestedRowArrival(showcase: true)
    }

    func testLowerRowArrivalDoesNotMoveFocusOrTheFullscreenHero() throws {
        try checkUnrequestedRowArrival(showcase: false)
    }

    func testLowerRowArrivalDoesNotMoveFocusOrTheClassicStartingRow() throws {
        try checkUnrequestedRowArrival(showcase: false, heroDisabled: true)
    }

    private func checkUnrequestedRowArrival(showcase: Bool, heroDisabled: Bool = false) throws {
        continueAfterFailure = false
        let fullscreen = !showcase && !heroDisabled
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        let resumeNotification = "com.thatcube.Plozz.HomeFixtureRows.\(UUID().uuidString)"
        let recentNotification = "com.thatcube.Plozz.HomeFixtureRecent.\(UUID().uuidString)"
        app.launchArguments = ["--production-home-fixture", "--pinned-home", "--progressive-home-load"]
        app.launchArguments.append(heroDisabled ? "--hero-disabled-home" : showcase ? "--immersive-home" : "--cached-home-hero")
        app.launchEnvironment["PLOZZ_HOME_ROWS_RELEASE_NOTIFICATION"] = resumeNotification
        app.launchEnvironment["PLOZZ_HOME_RECENT_RELEASE_NOTIFICATION"] = recentNotification
        app.launch()
        defer {
            notify_post(recentNotification)
            notify_post(resumeNotification)
            app.terminate()
        }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        let heading = app.staticTexts["Continue Watching"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        let hero = app.buttons["home-hero-action-row"]
        if fullscreen {
            XCTAssertTrue(hero.waitForExistence(timeout: 10), "This must exercise the real full-screen hero.")
        }
        let before = heading.frame
        let heroBefore = fullscreen ? hero.frame : .zero
        let heroWasFocused = fullscreen && hero.hasFocus
        let focusedButtons = app.buttons.matching(NSPredicate(format: "hasFocus == true"))
        let initialFocus = focusedButtons.firstMatch.exists ? focusedButtons.firstMatch.label : nil
        XCTAssertGreaterThan(before.minY, 0)
        XCTAssertLessThan(before.maxY, app.frame.maxY)

        XCTAssertEqual(notify_post(recentNotification), UInt32(NOTIFY_STATUS_OK))
        let recentReady = NSPredicate { _, _ in app.staticTexts["home-fixture-latest-state"].label == "ready" }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: recentReady, object: nil)], timeout: 5
        ), .completed, "Readiness must be verified even when the fullscreen hero leaves that row off-screen.")
        XCTAssertEqual(app.staticTexts["home-fixture-resume-state"].label, "pending")
        let afterFocus = focusedButtons.firstMatch.exists ? focusedButtons.firstMatch.label : nil
        XCTAssertEqual(afterFocus, initialFocus, "No remote input was sent; fresh data must not choose a different row.")
        XCTAssertEqual(heading.frame.minY, before.minY, accuracy: 0.5)
        XCTAssertEqual(heading.frame.maxY, before.maxY, accuracy: 0.5)
        XCTAssertFalse(focusedCard(in: app).elementType == .button)
        if fullscreen {
            XCTAssertEqual(hero.hasFocus, heroWasFocused)
            XCTAssertEqual(hero.frame.minY, heroBefore.minY, accuracy: 0.5)
        }
        let waiting = XCTAttachment(screenshot: app.screenshot())
        waiting.name = "home-waiting-with-ready-lower-row-\(heroDisabled ? "classic" : showcase ? "showcase" : "fullscreen")"
        waiting.lifetime = .keepAlways
        add(waiting)

        XCTAssertEqual(notify_post(resumeNotification), UInt32(NOTIFY_STATUS_OK))
        let finished = NSPredicate { _, _ in app.staticTexts["home-fixture-resume-state"].label == "ready" }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: finished, object: nil)], timeout: 10
        ), .completed)
        XCTAssertEqual(heading.frame.minY, before.minY, accuracy: 0.5)
        if fullscreen {
            XCTAssertTrue(hero.exists)
            XCTAssertEqual(hero.hasFocus, heroWasFocused)
            XCTAssertEqual(hero.frame.minY, heroBefore.minY, accuracy: 0.5)
        } else {
            let card = focusedCard(in: app)
            if card.elementType == .button {
                let index = try XCTUnwrap(Int(card.label.split(separator: " ").last ?? ""))
                XCTAssertTrue((0..<24).contains(index), "Finishing Continue Watching must not select a lower row.")
            }
        }
    }

    func testFreshMergedRowsAreUsableBeforeResumeInShowcase() throws {
        try checkProgressiveRows(layout: "--immersive-home", libraryRows: false)
    }

    func testColdResumeHeroDoesNotWaitForRecentlyAdded() {
        checkColdResumeHero(mixed: false)
    }

    func testColdMixedHeroKeepsFirstLiveSlideAsLineupFills() {
        checkColdResumeHero(mixed: true)
    }

    func testColdHeroShowsResumeWhileRandomLibraryRequestIsPending() {
        checkColdHeroBeforeRandom(emptyHistory: false)
    }

    func testColdHeroShowsRecentMovieWithoutHistoryWhileRandomIsPending() {
        checkColdHeroBeforeRandom(emptyHistory: true)
    }

    private func checkColdHeroBeforeRandom(emptyHistory: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        let release = "com.thatcube.Plozz.HomeRandom.\(UUID().uuidString)"
        app.launchArguments = ["--production-home-fixture", "--pinned-home", "--hero-showcase-home", "--held-random-hero"]
            + (emptyHistory ? ["--empty-home-resume"] : [])
        app.launchEnvironment["PLOZZ_HOME_RANDOM_RELEASE_NOTIFICATION"] = release
        app.launch()
        defer { notify_post(release); app.terminate() }

        let resume = app.staticTexts["home-fixture-resume-state"]
        XCTAssertTrue(resume.waitForExistence(timeout: 20))
        XCTAssertEqual(resume.label, "ready")
        let hero = app.buttons["home-hero-action-row"]
        let started = ContinuousClock.now
        let opened = hero.waitForExistence(timeout: 5)
        let elapsed = started.duration(to: .now)
        let first = opened ? hero.label : ""
        let count = app.staticTexts["home-fixture-hero-count"]
        let openingCount = count.label
        if opened {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = emptyHistory ? "Recently Added before Random" : "Continue Watching before Random"
            image.lifetime = .keepAlways
            add(image)
        }
        XCTAssertEqual(notify_post(release), UInt32(NOTIFY_STATUS_OK))
        XCTAssertTrue(hero.waitForExistence(timeout: 12))
        let filled = NSPredicate { _, _ in (Int(count.label) ?? 0) > 1 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: filled, object: nil)],
                                      timeout: 20), .completed)
        print("Hero before Random: \(opened), probe: \(elapsed), filled: \(count.label)")
        XCTAssertTrue(opened, "The opening slide must not wait for Random.")
        XCTAssertEqual(openingCount, "1")
        XCTAssertEqual(hero.label, first)
        XCTAssertTrue(first.hasPrefix(emptyHistory ? "Fixture movie 24," : "Fixture movie 0,"))
    }

    private func checkColdResumeHero(mixed: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        let release = "com.thatcube.Plozz.HomeRecent.\(UUID().uuidString)"
        app.launchArguments = ["--production-home-fixture", "--pinned-home", "--progressive-home-load",
                               "--hero-showcase-home"]
            + (mixed ? ["--distinct-home-artwork", "--reject-first-hero-art"] : ["--resume-only-hero"])
        app.launchEnvironment["PLOZZ_HOME_RECENT_RELEASE_NOTIFICATION"] = release
        app.launch()
        defer { notify_post(release); app.terminate() }

        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 20), "A live resume hero cannot depend on Recently Added.")
        XCTAssertEqual(app.staticTexts["home-fixture-latest-state"].label, "pending")
        let count = app.staticTexts["home-fixture-hero-count"]
        if mixed {
            XCTAssertEqual(count.label, "1")
            let first = hero.label
            XCTAssertTrue(first.hasPrefix("Fixture movie 1,"), "Skip the first resume item whose backdrop failed validation.")
            XCTAssertEqual(notify_post(release), UInt32(NOTIFY_STATUS_OK))
            let completed = NSPredicate { _, _ in
                (Int(count.label) ?? 0) > 1 && hero.exists && hero.label == first
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: completed, object: nil)],
                                          timeout: 20), .completed)
        } else {
            XCTAssertGreaterThan(Int(count.label) ?? 0, 1)
        }
    }

    func testColdShowcaseCanReachResumeWhileFeaturedIsPending() throws {
        try checkColdResumeEntry(navigation: "--pinned-home")
    }

    func testColdNativeSidebarCanReachResumeWhileFeaturedIsPending() throws {
        try checkColdResumeEntry(navigation: "--native-sidebar-home")
    }

    func testColdTopNavigationCanReachResumeWhileFeaturedIsPending() throws {
        try checkColdResumeEntry(navigation: "--top-bar-home")
    }

    func testColdCarouselCanReachResumeWhileFeaturedIsPending() throws {
        try checkColdResumeEntry(navigation: "--top-bar-home", showcase: false)
    }

    func testColdShowcaseIdleEntryReachesLoadedHero() throws {
        try checkColdResumeEntry(navigation: "--native-sidebar-home", movesToRow: false)
    }

    func testColdCarouselIdleEntryReachesLoadedHero() throws {
        try checkColdResumeEntry(navigation: "--top-bar-home", showcase: false, movesToRow: false)
    }

    private func checkColdResumeEntry(navigation: String, showcase: Bool = true, movesToRow: Bool = true) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        let release = "com.thatcube.Plozz.HomeFeatured.\(UUID().uuidString)"
        app.launchArguments = ["--production-home-fixture", navigation, "--progressive-home-load",
                               "--pending-featured-hero", "--showcase-discover-fixture"]
            + (showcase ? ["--hero-showcase-home"] : [])
        app.launchEnvironment["PLOZZ_HOME_DISCOVER_RELEASE_NOTIFICATION"] = release
        app.launch()
        defer { notify_post(release); app.terminate() }

        let resume = app.staticTexts["home-fixture-resume-state"]
        let discovery = app.staticTexts["home-fixture-discover-state"]
        let ready = NSPredicate { _, _ in resume.exists && resume.label == "ready" }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)],
                                      timeout: 30), .completed)
        XCTAssertEqual(discovery.label, "pending")
        XCTAssertFalse(app.buttons["home-hero-action-row"].exists)
        let heroFocused = NSPredicate { _, _ in app.buttons["home-hero-action-row"].hasFocus }
        let placeholder = app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ AND hasFocus == true", "Loading Home content"
        )).firstMatch
        XCTAssertTrue(placeholder.waitForExistence(timeout: 8),
                      "Home must receive focus automatically while Featured is pending.")
        if !movesToRow {
            XCTAssertEqual(notify_post(release), UInt32(NOTIFY_STATUS_OK))
            let hero = app.buttons["home-hero-action-row"]
            XCTAssertTrue(hero.waitForExistence(timeout: 20),
                          "Expected loaded actions; hero count \(app.staticTexts["home-fixture-hero-count"].label), discovery \(discovery.label)")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: heroFocused, object: nil)],
                                          timeout: 10), .completed, app.debugDescription)
            return
        }
        XCUIRemote.shared.press(.down)
        let card = app.buttons.matching(NSPredicate(format: "hasFocus == true AND label MATCHES %@",
                                                    "Fixture movie [0-9]+")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8), "Down must reach Continue Watching while the hero is pending.")
        let title = card.label
        let index = try XCTUnwrap(Int(title.split(separator: " ").last ?? ""))
        XCTAssertTrue((0..<24).contains(index))
        XCTAssertEqual(discovery.label, "pending")
        XCTAssertEqual(notify_post(release), UInt32(NOTIFY_STATUS_OK))
        let loaded = NSPredicate { _, _ in
            (Int(app.staticTexts["home-fixture-hero-count"].label) ?? 0) > 0 && card.exists && card.label == title
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: loaded, object: nil)],
                                      timeout: 15), .completed)
        XCUIRemote.shared.press(.up)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: heroFocused, object: nil)],
                                      timeout: 10), .completed)
    }

    func testFeaturedShowcaseDownEntersReadyRowBeforeResume() throws {
        try checkReadyRowBeforeResume()
    }

    func testLegacyShowcaseDownEntersReadyRowBeforeResume() throws {
        try checkReadyRowBeforeResume(extraArguments: ["-PlozzHardwareTier", "legacy"])
    }

    private func checkReadyRowBeforeResume(extraArguments: [String] = []) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        let notification = "com.thatcube.Plozz.HomeFixtureRows.\(UUID().uuidString)"
        app.launchArguments = ["--production-home-fixture", "--pinned-home", "--progressive-home-load",
                               "--hero-showcase-home", "--cached-home-hero"] + extraArguments
        app.launchEnvironment["PLOZZ_HOME_ROWS_RELEASE_NOTIFICATION"] = notification
        app.launch()
        defer {
            notify_post(notification)
            app.terminate()
        }

        let hero = app.buttons["home-hero-action-row"]
        let recent = app.staticTexts["home-fixture-latest-state"]
        let resume = app.staticTexts["home-fixture-resume-state"]
        let ready = NSPredicate { _, _ in recent.exists && recent.label == "ready" && hero.hasFocus }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)],
                                      timeout: 30), .completed)
        XCTAssertEqual(resume.label, "pending")
        let card = app.buttons.matching(NSPredicate(format: "hasFocus == true AND label MATCHES %@",
                                                    "Fixture movie [0-9]+")).firstMatch
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(card.waitForExistence(timeout: 10), "One Down must reach a real card, not the loading slot.")
        let first = try XCTUnwrap(Int(card.label.split(separator: " ").last ?? ""))
        XCTAssertTrue((24..<43).contains(first), "Expected the ready Recently Added shelf.")
        XCUIRemote.shared.press(.up)
        let returned = NSPredicate { _, _ in hero.hasFocus }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: returned, object: nil)],
                                      timeout: 10), .completed)
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCUIRemote.shared.press(.right)
        let nextTitle = "Fixture movie \(first + 1)"
        let next = app.buttons.matching(NSPredicate(format: "label == %@ AND hasFocus == true", nextTitle)).firstMatch
        var anchor = CGRect.null
        let focused = NSPredicate { _, _ in
            guard let frame = try? next.snapshot().frame else { return false }
            defer { anchor = frame }
            return !frame.isEmpty && frame == anchor
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: nil)],
                                      timeout: 15), .completed, "Right must focus \(nextTitle) and settle before Resume is released.")
        XCTAssertEqual(resume.label, "pending")
        XCTAssertEqual(notify_post(notification), UInt32(NOTIFY_STATUS_OK))
        let loaded = NSPredicate { _, _ in
            guard resume.label == "ready", let frame = try? next.snapshot().frame else { return false }
            return abs(frame.minX - anchor.minX) < 0.5 && abs(frame.minY - anchor.minY) < 0.5
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: loaded, object: nil)],
                                      timeout: 15), .completed, "Late resume data must preserve the card and its position.")
    }

    func testLoadingFocusRespectsEveryStyleAndContinueWatchingCardVariation() throws {
        for focusStyle in ["system", "highlight", "outlined"] {
            for framed in [false, true] {
                for seriesArtwork in [true, false] {
                    try XCTContext.runActivity(named: "\(focusStyle), framed=\(framed), series=\(seriesArtwork)") { _ in
                        try checkProgressiveRows(
                            layout: "--immersive-home", libraryRows: false,
                            focusStyle: focusStyle, framed: framed, seriesArtwork: seriesArtwork
                        )
                    }
                }
            }
        }
    }

    func testFreshMergedRowsAreUsableBeforeResumeWithoutHero() throws {
        try checkProgressiveRows(layout: "--hero-disabled-home", libraryRows: false)
    }

    func testFreshMergedRowsAreUsableBeforeResumeWithCarousel() throws {
        try checkProgressiveRows(layout: nil, libraryRows: false)
    }

    func testManualNavigationBelowFullscreenHeroSurvivesLateResume() throws {
        try checkProgressiveRows(layout: "--cached-home-hero", libraryRows: false)
    }

    func testTwentyLibraryRowsDoNotBlockTheFirstReadyShowcaseRow() throws {
        try checkProgressiveRows(layout: "--immersive-home", libraryRows: true)
    }

    func testTwentyLibraryRowsDoNotBlockTheFirstReadyClassicRow() throws {
        try checkProgressiveRows(layout: "--hero-disabled-home", libraryRows: true)
    }

    func testEmptyResumeResultKeepsTheManuallyFocusedShowcaseCardStable() throws {
        try checkProgressiveRows(layout: "--immersive-home", libraryRows: false, emptyResume: true)
    }

    func testEmptyResumeResultKeepsTheManuallyFocusedClassicCardSelected() throws {
        try checkProgressiveRows(layout: "--hero-disabled-home", libraryRows: false, emptyResume: true)
    }

    func testEmptyResumeResultKeepsTheManuallyFocusedFullscreenCardStable() throws {
        try checkProgressiveRows(layout: "--cached-home-hero", libraryRows: false, emptyResume: true)
    }

    private func checkProgressiveRows(
        layout: String?, libraryRows: Bool, emptyResume: Bool = false,
        focusStyle: String = "system", framed: Bool = false, seriesArtwork: Bool = true
    ) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        let notification = "com.thatcube.Plozz.HomeFixtureRows.\(UUID().uuidString)"
        app.launchArguments = ["--production-home-fixture", "--pinned-home", "--progressive-home-load"]
        if let layout { app.launchArguments.append(layout) }
        if libraryRows { app.launchArguments.append("--progressive-library-rows") }
        if emptyResume { app.launchArguments.append("--empty-home-resume") }
        app.launchArguments.append("--focus-style=\(focusStyle)")
        if framed { app.launchArguments.append("--framed-cards") }
        if !seriesArtwork { app.launchArguments.append("--episode-home-artwork") }
        app.launchEnvironment["PLOZZ_HOME_ROWS_RELEASE_NOTIFICATION"] = notification
        app.launch()
        defer {
            notify_post(notification)
            app.terminate()
        }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        let resumeState = app.staticTexts["home-fixture-resume-state"]
        XCTAssertEqual(resumeState.label, "pending")
        if layout == nil || layout == "--cached-home-hero" {
            if layout == "--cached-home-hero" {
                XCTAssertTrue(app.buttons["home-hero-action-row"].waitForExistence(timeout: 10))
            }
            XCUIRemote.shared.press(.right)
            XCUIRemote.shared.press(.down)
        } else {
            XCUIRemote.shared.press(.down)
        }
        try enterMediaRow(in: app)
        waitForStableCard(in: app)
        let enteredIndex = try XCTUnwrap(Int(focusedCard(in: app).label.split(separator: " ").last ?? ""))
        XCTAssertTrue((24..<43).contains(enteredIndex), "Focus must enter the already loaded Recently Added row.")
        XCUIRemote.shared.press(.right)
        waitForStableCard(in: app)
        let selected = focusedCard(in: app)
        let label = selected.label
        let frame = selected.frame
        XCTAssertEqual(label, "Fixture movie \(enteredIndex + 1)")
        XCTAssertEqual(resumeState.label, "pending", "A real card must be usable before the slow requests finish.")

        let before = XCTAttachment(screenshot: app.screenshot())
        before.name = "focused-card-before-late-rows"
        before.lifetime = .keepAlways
        add(before)
        XCTAssertEqual(notify_post(notification), UInt32(NOTIFY_STATUS_OK))
        let settled = NSPredicate { [self] _, _ in
            let card = focusedCard(in: app)
            // Without a hero, removing an empty first row reaches the scroll
            // view's top boundary. Its selection and horizontal position survive;
            // its old vertical position no longer exists in the shorter page.
            let keepsVerticalAnchor = emptyResume && layout == "--hero-disabled-home"
                ? card.frame.minY >= 0 && card.frame.maxY <= app.frame.maxY
                : abs(card.frame.minY - frame.minY) < 0.5
            return resumeState.label == "ready" && card.label == label
                && abs(card.frame.minX - frame.minX) < 0.5
                && keepsVerticalAnchor
        }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 10
        ), .completed, "Late rows must preserve the focused card and its on-screen position.")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "progressive-home-\(layout ?? "carousel")-\(focusStyle)-framed-\(framed)-series-\(seriesArtwork)-libraries-\(libraryRows)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testNativeSidebarButtonRemainsVisibleWithCarousel() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--production-home-fixture", "--native-sidebar-home"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 15))
        if !hero.hasFocus { XCUIRemote.shared.press(.select) }
        try assertNativeSidebarButtonPainted(in: app, name: "carousel-native-sidebar")
    }

    func testNativeSidebarReturnsToHeroBeforeRevealingHome() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--native-sidebar-home", "--hero-showcase-home",
            "--cached-home-hero", "--home-performance-fixture", "--held-home-artwork",
            "--gradient-off", "--gradient-black",
            "--home-artwork-cache-namespace=native-hero-sidebar-remote"
        ]
        app.launch()
        defer { app.terminate() }
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 30))
        if !hero.hasFocus { XCUIRemote.shared.press(.select) }
        let heroFocused = NSPredicate { _, _ in hero.hasFocus }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: heroFocused, object: nil)], timeout: 10
        ), .completed)
        try assertNativeSidebarButtonPainted(in: app, name: "hero-native-sidebar")
        for cycle in 0..<3 {
            XCUIRemote.shared.press(.down)
            waitForStableCard(in: app)
            let card = focusedCard(in: app).label
            try assertNativeSidebarButtonPainted(
                in: app, name: "hero-native-sidebar-first-row-\(cycle)", visible: false
            )
            XCUIRemote.shared.press(.down)
            waitForStableCard(in: app)
            XCTAssertNotEqual(focusedCard(in: app).label, card)
            XCUIRemote.shared.press(.up)
            waitForStableCard(in: app)
            XCTAssertEqual(focusedCard(in: app).label, card)
            try assertNativeSidebarButtonPainted(
                in: app, name: "hero-native-sidebar-return-row-\(cycle)", visible: false
            )
            XCUIRemote.shared.press(.up)
            XCTAssertEqual(XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: heroFocused, object: nil)], timeout: 5
            ), .completed)
            try assertNativeSidebarButtonPainted(in: app, name: "hero-native-sidebar-return-\(cycle)")
        }
    }

    func testNativeSidebarButtonRemainsVisibleInShowcase() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--native-sidebar-home", "--immersive-home",
        ]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        try enterMediaRow(in: app)
        try assertNativeSidebarButtonPainted(in: app, name: "showcase-native-sidebar-initial")
        XCUIRemote.shared.press(.down)
        try assertNativeSidebarButtonPainted(in: app, name: "showcase-native-sidebar-lower-row", visible: false)
        XCUIRemote.shared.press(.up)
        try assertNativeSidebarButtonPainted(in: app, name: "showcase-native-sidebar-back-at-top")
        XCUIRemote.shared.press(.down)
        XCUIRemote.shared.press(.select)
        let detail = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Detail fixture")
        ).firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        XCUIRemote.shared.press(.menu)
        try enterMediaRow(in: app)
        XCUIRemote.shared.press(.up)
        try assertNativeSidebarButtonPainted(in: app, name: "showcase-native-sidebar-after-detail")
        XCUIRemote.shared.press(.left)
        XCTAssertTrue(app.buttons["Home"].firstMatch.waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.select)
        try enterMediaRow(in: app)
        try assertNativeSidebarButtonPainted(in: app, name: "showcase-native-sidebar-return")
    }

    private func assertNativeSidebarButtonPainted(
        in app: XCUIApplication, name: String, visible: Bool = true
    ) throws {
        Thread.sleep(forTimeInterval: 0.6)
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "\(name)-hierarchy"
        tree.lifetime = .keepAlways
        add(tree)
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let scale = CGFloat(image.width) / app.frame.width
        let region = CGRect(x: 20 * scale, y: 20 * scale, width: 480 * scale, height: 140 * scale)
        let crop = try XCTUnwrap(image.cropping(to: region))
        let visiblePixels = try brightPixelCount(in: crop)
        if visible {
            XCTAssertGreaterThan(visiblePixels, 100,
                                 "The native sidebar label must be visibly painted, not merely present in accessibility.")
        } else {
            XCTAssertLessThanOrEqual(visiblePixels, 100,
                                     "Preserve native chrome auto-hiding when browsing below the first row.")
        }
    }

    private func brightPixelCount(in crop: CGImage) throws -> Int {
        var bytes = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        return try bytes.withUnsafeMutableBytes { buffer -> Int in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: crop.width, height: crop.height,
                bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
            return stride(from: 0, to: buffer.count, by: 4).filter {
                min(buffer[$0], buffer[$0 + 1], buffer[$0 + 2]) > 160
            }.count
        }
    }

    func testScheduleBadgeClearsTallLogoDuringHorizontalNavigation() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--immersive-home",
            "--showcase-schedule-fixture",
        ]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        try enterMediaRow(in: app)
        for _ in 0..<4 {
            let badge = app.descendants(matching: .any)["showcase-schedule"].firstMatch
            let logo = app.images["showcase-title-logo"].firstMatch
            XCTAssertTrue(badge.waitForExistence(timeout: 5))
            XCTAssertTrue(logo.waitForExistence(timeout: 5), "Measure decoded artwork, not the fallback title.")
            XCTAssertLessThanOrEqual(logo.frame.height, 124.5)
            XCTAssertGreaterThanOrEqual(logo.frame.minY - badge.frame.maxY, 15.5)
            XCTAssertGreaterThanOrEqual(badge.frame.minY, app.frame.minY)
            XCUIRemote.shared.press(.right)
            Thread.sleep(forTimeInterval: 0.2)
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "showcase-schedule-above-tall-logo"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testLargerPostersAndCompactHeadingsWithNativeFocus() throws {
        try checkGeometry(focusStyle: "system")
    }

    func testLargerPostersAndCompactHeadingsWithHighlightFocus() throws {
        try checkGeometry(focusStyle: "highlight")
    }

    func testDelayedHomeLoadFinishesAfterBackgrounding() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--immersive-home", "--slow-home-load",
        ]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        XCTAssertEqual(app.scrollViews["showcase-rows"].label, "Loading")
        XCUIRemote.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        app.activate()
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Fixture movie")
        ).firstMatch.waitForExistence(timeout: 20), "Wait for real cards, not the loading row's heading.")
        try enterMediaRow(in: app)
        XCTAssertTrue(focusedCard(in: app).label.contains("Fixture movie"))
        XCTAssertLessThan(app.staticTexts["Continue Watching"].frame.maxY, focusedCard(in: app).frame.minY)
    }

    func testNativeVerticalReversalsKeepAnchorsAndHorizontalFocus() throws {
        try checkVerticalReversals()
    }

    func testLegacyVerticalReversalsKeepAnchorsAndHorizontalFocus() throws {
        try checkVerticalReversals(extraArguments: ["-PlozzHardwareTier", "legacy"])
    }

    private func checkVerticalReversals(extraArguments: [String] = []) throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--immersive-home",
        ] + extraArguments
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        try enterMediaRow(in: app)
        let viewport = app.scrollViews["showcase-rows"]
        XCTAssertTrue(viewport.exists, "Rows move inside a native scroll viewport, not a translated stack.")
        XCTAssertEqual(viewport.frame.maxY, app.frame.maxY, accuracy: 0.5)
        XCTAssertTrue(viewport.staticTexts.matching(identifier: "media-row-title").count >= 2)
        for _ in 0..<8 { XCUIRemote.shared.press(.right) }
        waitForStableCard(in: app)
        let first = focusedCard(in: app)
        var firstLabel = first.label
        var firstFrame = first.frame
        let firstHeading = app.staticTexts["Continue Watching"].frame
        let description = app.staticTexts["A locally supplied movie for measuring the production Home view."].firstMatch
        let firstHeroY = description.frame.minY
        XCUIRemote.shared.press(.down)
        for _ in 0..<3 { XCUIRemote.shared.press(.right) }
        waitForStableCard(in: app)
        let second = focusedCard(in: app)
        var secondLabel = second.label
        var secondFrame = second.frame
        let secondHeading = app.staticTexts["Recently Added"].frame
        let secondHeroY = description.frame.minY
        XCTAssertNotEqual(firstLabel, secondLabel)
        // Ordinary Home rows use native column-aligned entry. Establish the
        // reciprocal pair after moving horizontally on the lower row.
        XCUIRemote.shared.press(.up)
        waitForStableCard(in: app)
        firstLabel = focusedCard(in: app).label
        firstFrame = focusedCard(in: app).frame
        XCUIRemote.shared.press(.down)
        waitForStableCard(in: app)
        secondLabel = focusedCard(in: app).label
        secondFrame = focusedCard(in: app).frame
        for _ in 0..<3 {
            XCUIRemote.shared.press(.down)
            XCTAssertEqual(focusedCard(in: app).label, secondLabel, "The last row must retain focus without drift.")
        }
        for _ in 0..<8 {
            XCUIRemote.shared.press(.up)
            XCUIRemote.shared.press(.down)
        }
        waitForCard(in: app, label: secondLabel, frame: secondFrame)
        XCTAssertEqual(focusedCard(in: app).label, secondLabel)
        XCTAssertEqual(focusedCard(in: app).frame.minX, secondFrame.minX, accuracy: 0.5)
        XCTAssertEqual(focusedCard(in: app).frame.minY, secondFrame.minY, accuracy: 0.5)
        XCTAssertEqual(app.staticTexts["Recently Added"].frame.minY, secondHeading.minY, accuracy: 0.5)
        XCTAssertEqual(description.frame.minY, secondHeroY, accuracy: 0.5)
        XCUIRemote.shared.press(.up)
        waitForCard(in: app, label: firstLabel, frame: firstFrame)
        XCTAssertEqual(focusedCard(in: app).label, firstLabel)
        XCTAssertEqual(focusedCard(in: app).frame.minX, firstFrame.minX, accuracy: 0.5)
        XCTAssertEqual(focusedCard(in: app).frame.minY, firstFrame.minY, accuracy: 0.5)
        XCTAssertEqual(app.staticTexts["Continue Watching"].frame.minY, firstHeading.minY, accuracy: 0.5)
        XCTAssertEqual(description.frame.minY, firstHeroY, accuracy: 0.5)

        XCUIRemote.shared.press(.down)
        let detailLabel = focusedCard(in: app).label
        XCTAssertNotEqual(detailLabel, firstLabel)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Detail fixture \(detailLabel)"].waitForExistence(timeout: 10))
        XCUIRemote.shared.press(.menu)
        let returned = NSPredicate { [self] _, _ in focusedCard(in: app).label == detailLabel }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: returned, object: nil)], timeout: 10
        ), .completed, "Returning from detail preserves the same card and horizontal window.")
        XCTAssertEqual(app.staticTexts["Recently Added"].frame.minY, secondHeading.minY, accuracy: 0.5)
    }

    func testEnteringFromSidebarPinsTheRowWhereReturningDoes() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--production-home-fixture", "--pinned-home", "--immersive-home"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        let heading = app.staticTexts["Continue Watching"]
        XCTAssertTrue(heading.waitForExistence(timeout: 20))
        let resting = heading.frame.minY
        if focusedCard(in: app).elementType == .button { XCUIRemote.shared.press(.left) }
        XCUIRemote.shared.press(.right)
        Thread.sleep(forTimeInterval: 1)
        let entered = heading.frame.minY
        XCUIRemote.shared.press(.down)
        Thread.sleep(forTimeInterval: 1)
        XCUIRemote.shared.press(.up)
        Thread.sleep(forTimeInterval: 1)
        let returned = heading.frame.minY
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "showcase-entered-from-sidebar"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertEqual(entered, returned, accuracy: 0.5, "resting=\(resting) entered=\(entered) returned=\(returned)")
        XCTAssertEqual(resting, returned, accuracy: 0.5, "resting=\(resting) entered=\(entered) returned=\(returned)")
    }

    func testHorizontalNavigationHitches() throws {
        try measureNavigation(vertical: false)
    }

    func testPendingArtworkNeverGatesHorizontalOrVerticalNavigation() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--immersive-home", "--held-home-artwork"
        ]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        try enterMediaRow(in: app)
        let started = app.staticTexts["home-held-artwork-started"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in (Int(started.label) ?? 0) > 0 }, object: nil
        )], timeout: 5), .completed)
        let initial = focusedCard(in: app).label
        for _ in 0..<3 { XCUIRemote.shared.press(.right) }
        waitForStableCard(in: app)
        let moved = focusedCard(in: app).label
        XCTAssertNotEqual(moved, initial)
        let heading = app.staticTexts["Continue Watching"]
        let headingY = heading.frame.minY
        XCUIRemote.shared.press(.down)
        waitForStableCard(in: app)
        XCTAssertNotEqual(focusedCard(in: app).label, moved)
        XCTAssertLessThan(heading.frame.minY, headingY - 20)
        XCUIRemote.shared.press(.up)
        waitForStableCard(in: app)
        XCTAssertEqual(heading.frame.minY, headingY, accuracy: 0.5)
        XCUIRemote.shared.press(.left)
        waitForStableCard(in: app)
        XCTAssertNotEqual(focusedCard(in: app).label, moved)
        XCTAssertEqual(app.staticTexts["home-held-artwork-completed"].label, "0",
                       "All navigation must complete while the actual artwork loader is still held.")
    }

    func testVerticalNavigationHitches() throws {
        try measureNavigation(vertical: true)
    }

    func testLegacyShowcaseRapidReversalsVisitEveryShelf() throws {
        guard #available(tvOS 26, *) else { throw XCTSkip("Presented-frame metrics require tvOS 26.") }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--native-sidebar-home", "--hero-showcase-home",
            "--progressive-library-rows", "--populated-home-return", "--cached-home-hero",
            "--distinct-home-artwork", "--focus-trail", "--showcase-focus-trail", "-PlozzHardwareTier", "legacy"
        ]
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        XCTAssertTrue(app.buttons["home-hero-action-row"].wait(for: \.hasFocus, toEqual: true, timeout: 30))
        for index in [0, 24, 44] {
            remote.press(.down)
            XCTAssertTrue(app.buttons["Fixture movie \(index)"].wait(for: \.hasFocus, toEqual: true, timeout: 8))
        }
        let trail = app.staticTexts["focus-trail"]
        let expected = Array(repeating: ["64", "44", "24", "0", "24", "44"], count: 2).flatMap { $0 }
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: [XCTHitchMetric(application: app), XCTCPUMetric(application: app)], options: options) {
            let before = Int(trail.label.prefix { $0 != "#" })
            startMeasuring()
            for _ in 0..<2 {
                for key: XCUIRemote.Button in [.down, .up, .up, .up, .down, .down] { remote.press(key) }
            }
            stopMeasuring()
            assertShowcaseTrail(trail.label, after: before, expected: expected)
            XCTAssertTrue(app.buttons["Fixture movie 44"].hasFocus)
        }
    }

    private func assertShowcaseTrail(_ trace: String, after before: Int?, expected: [String]) {
        let parts = trace.split(separator: "#")
        guard parts.count == 2, let before else { return XCTFail("Missing focus trail: \(trace)") }
        XCTAssertEqual(Int(parts[0]), before + expected.count)
        let visited = parts[1].split(separator: "|").map { String($0.prefix { $0 != ":" }) }
        XCTAssertEqual(Array(visited.suffix(expected.count)), expected)
    }

    func testHeldVerticalNavigationAcrossStagedShelvesWithPendingArtwork() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--native-sidebar-home", "--hero-showcase-home",
            "--progressive-library-rows", "--populated-home-return", "--cached-home-hero",
            "--held-home-artwork", "--focus-trail", "--showcase-focus-trail", "-PlozzHardwareTier", "legacy"
        ]
        app.launch()
        defer { app.terminate() }
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.wait(for: \.hasFocus, toEqual: true, timeout: 30))
        let started = app.staticTexts["home-held-artwork-started"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in (Int(started.label) ?? 0) > 0 }, object: nil
        )], timeout: 10), .completed)
        let trail = app.staticTexts["focus-trail"]
        let rows = (0..<8).map { String(24 + $0 * 20) }
        let expected = rows + ["L"] + rows.reversed() + ["0"]
        let first = app.buttons["Fixture movie 0"]
        func roundTrip(measuring: Bool) {
            let remote = XCUIRemote.shared
            if hero.exists && hero.hasFocus { remote.press(.down) }
            XCTAssertTrue(first.wait(for: \.hasFocus, toEqual: true, timeout: 8))
            let before = Int(trail.label.prefix { $0 != "#" })
            if measuring { startMeasuring() }
            remote.press(.down, forDuration: 2.5)
            remote.press(.up, forDuration: 2.5)
            if measuring { stopMeasuring() }
            let trace = trail.label
            print("SHOWCASE_HELD return=\(trace)")
            assertShowcaseTrail(trace, after: before, expected: expected)
            XCTAssertTrue(first.hasFocus || (hero.exists && hero.hasFocus))
            XCTAssertEqual(app.staticTexts["home-held-artwork-completed"].label, "0")
        }
        if #available(tvOS 26, *), ProcessInfo.processInfo.environment["PLOZZ_GRID_ARM"] == "showcase" {
            let options = XCTMeasureOptions()
            options.iterationCount = 4
            options.invocationOptions = [.manuallyStart, .manuallyStop]
            measure(metrics: [XCTHitchMetric(application: app), XCTCPUMetric(application: app),
                              XCTMemoryMetric(application: app)], options: options) {
                roundTrip(measuring: true)
            }
        } else {
            roundTrip(measuring: false)
        }
    }

    func testHeldDownFromFeaturedKeepsMovingThroughTheReadyShelves() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--hero-showcase-home",
            "--progressive-library-rows", "--populated-home-return", "--cached-home-hero",
            "--held-home-artwork", "--focus-trail", "--showcase-focus-trail", "-PlozzHardwareTier", "legacy"
        ]
        app.launch()
        defer { app.terminate() }
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.wait(for: \.hasFocus, toEqual: true, timeout: 30))
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 20))
        let trail = app.staticTexts["focus-trail"]
        XCUIRemote.shared.press(.down, forDuration: 2.5)
        let expected = ["0"] + (0..<8).map { String(24 + $0 * 20) } + ["L"]
        assertShowcaseTrail(trail.label, after: 0, expected: expected)
        XCTAssertEqual(app.staticTexts["home-held-artwork-completed"].label, "0")
    }

    func testCarouselHeroGradientNavigationHitches() throws {
        guard #available(tvOS 26.0, *) else { throw XCTSkip("Presented-frame metrics require tvOS 26.") }
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--home-performance-fixture", "--distinct-home-artwork",
            "--gradient-performance", "--gradient-black"
        ]
        if ProcessInfo.processInfo.environment["PLOZZ_GRADIENT_DISABLED"] == "1" {
            app.launchArguments.append("--gradient-off")
        }
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 20))
        XCTAssertTrue(hero.hasFocus)
        let initial = hero.label
        for _ in 0..<6 { XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertNotEqual(hero.label.components(separatedBy: ",").first, initial.components(separatedBy: ",").first,
                          "Measure actual hero slide changes, not just movement between action buttons.")
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: [XCTHitchMetric(application: app)], options: options) {
            startMeasuring()
            for _ in 0..<6 { XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.5) }
            stopMeasuring()
            XCTAssertTrue(hero.hasFocus)
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Carousel gradient after hero navigation"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testStandardContinueWatchingHoldsAcrossClassicAndShowcase() throws {
        continueAfterFailure = false
        for layout in [[], ["--hero-showcase-home", "--continue-watching-posters"]] {
            let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            app.launchArguments = [
                "--production-home-fixture", "--pinned-home", "--home-performance-fixture",
                "--home-menu-control", "--remove-only-menu", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                "--continue-watching-action-probe", "--focus-trail", "--showcase-focus-trail",
                "-PlozzHardwareTier", "standard"
            ] + layout
            app.launch()
            defer { app.terminate() }
            let hero = app.buttons["home-hero-action-row"]
            XCTAssertTrue(hero.waitForExistence(timeout: 30))
            XCTAssertTrue(hero.wait(for: \.hasFocus, toEqual: true, timeout: 10))
            let remote = XCUIRemote.shared
            remote.press(.down)
            waitForStableCard(in: app)
            XCTAssertEqual(focusedCard(in: app).label, "Fixture movie 0")

            func hold(_ direction: XCUIRemote.Button, from start: Int, step: Int) throws -> Int {
                remote.press(direction, forDuration: 4)
                waitForStableCard(in: app)
                let card = focusedCard(in: app)
                let end = try XCTUnwrap(Int(card.label.dropFirst("Fixture movie ".count)))
                XCTAssertTrue((0..<75).contains(end) && app.frame.contains(card.frame))
                XCTAssertGreaterThan((end - start) * step, 20, "One hold must cross several viewports.")
                let trail = app.staticTexts["focus-trail"].label
                let visited = trail.split(separator: "#").last?.split(separator: "|")
                    .compactMap { Int($0.prefix { $0 != ":" }) } ?? []
                XCTAssertEqual(Array(visited.suffix(12)), Array(stride(from: end - 11 * step, through: end, by: step)),
                               "Native focus must move one card at a time.")
                return end
            }

            _ = try hold(.right, from: 0, step: 1)
            for _ in 0..<3 {
                if focusedCard(in: app).label == "Fixture movie 74" { break }
                remote.press(.right, forDuration: 4)
                waitForStableCard(in: app)
            }
            XCTAssertEqual(focusedCard(in: app).label, "Fixture movie 74")
            remote.press(.left)
            remote.press(.left)
            waitForStableCard(in: app)
            XCTAssertEqual(focusedCard(in: app).label, "Fixture movie 72")
            remote.press(.select, forDuration: 0.6)
            let dismissal = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", "Remove from Continue Watching")).firstMatch
            XCTAssertTrue(dismissal.waitForExistence(timeout: 5))
            remote.press(.select)
            waitForStableCard(in: app)
            let remaining = focusedCard(in: app)
            let index = try XCTUnwrap(Int(remaining.label.dropFirst("Fixture movie ".count)))
            XCTAssertTrue((65...74).contains(index) && app.frame.contains(remaining.frame))
            XCTAssertFalse(app.buttons["Fixture movie 72"].exists)
            let reversed = try hold(.left, from: index, step: -1)
            remote.press(.select, forDuration: 0.6)
            let remove = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", "Remove from Continue Watching")).firstMatch
            XCTAssertTrue(remove.waitForExistence(timeout: 5))
            let menu = XCTAttachment(screenshot: app.screenshot())
            menu.name = "Continue Watching menu \(layout.isEmpty ? "Classic" : "Showcase")"
            menu.lifetime = .keepAlways
            add(menu)
            remote.press(.menu)
            waitForStableCard(in: app)
            XCTAssertEqual(focusedCard(in: app).label, "Fixture movie \(reversed)")
            remote.press(.playPause)
            XCTAssertTrue(app.staticTexts["home-playback-probe"].wait(
                for: \.label, toEqual: "1:home-movie-\(reversed)", timeout: 5
            ))
        }
    }

    func testLegacyContinueWatchingReversesAcrossTheWindowBoundary() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--hero-showcase-home",
            "--cached-home-hero", "--distinct-home-artwork", "--home-performance-fixture",
            "--continue-watching-action-probe", "--focus-trail", "--showcase-focus-trail", "-PlozzHardwareTier", "legacy"
        ]
        app.launch()
        defer { app.terminate() }
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 30))
        XCTAssertTrue(hero.wait(for: \.hasFocus, toEqual: true, timeout: 10))
        let remote = XCUIRemote.shared
        remote.press(.down)
        waitForStableCard(in: app)
        XCTAssertEqual(focusedCard(in: app).label, "Fixture movie 0")
        for _ in 0..<34 { remote.press(.right) }
        waitForStableCard(in: app)
        XCTAssertEqual(focusedCard(in: app).label, "Fixture movie 34")
        for _ in 0..<32 { remote.press(.left) }
        waitForStableCard(in: app)
        let card = focusedCard(in: app)
        XCTAssertEqual(card.label, "Fixture movie 2")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Legacy Showcase after reversing"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertTrue(app.frame.contains(card.frame), "Reversed card \(card.frame) outside \(app.frame)")
        // Verify remote activation of the visible card, not a touch hit point
        // in the overlapping hero and rail accessibility containers.
        remote.press(.select)
        let playback = app.staticTexts["home-playback-probe"]
        XCTAssertTrue(playback.wait(for: \.label, toEqual: "1:home-movie-2", timeout: 5))
        remote.press(.playPause)
        XCTAssertTrue(playback.wait(for: \.label, toEqual: "2:home-movie-2", timeout: 5))
        let trail = app.staticTexts["focus-trail"]
        for attempt in 0..<4 {
            remote.press(.right, forDuration: 4)
            waitForStableCard(in: app)
            if attempt == 0 {
                let visited = trail.label.split(separator: "#").last?.split(separator: "|")
                    .compactMap { Int($0.prefix { $0 != ":" }) } ?? []
                let last = try XCTUnwrap(visited.last)
                XCTAssertGreaterThan(last, 20, "A single hold must outlive the first rendered window.")
                XCTAssertEqual(visited, Array((last - visited.count + 1)...last), "A hold must not skip cards.")
            }
            if focusedCard(in: app).label == "Fixture movie 74" { break }
        }
        XCTAssertEqual(focusedCard(in: app).label, "Fixture movie 74")
        remote.press(.left, forDuration: 2)
        waitForStableCard(in: app)
        XCTAssertNotEqual(focusedCard(in: app).label, "Fixture movie 74")
        XCTAssertTrue(app.frame.contains(focusedCard(in: app).frame))
    }

    func testHorizontalRowAndHeroAnchorsStayFixed() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--immersive-home",
            "--home-performance-fixture", "--distinct-home-artwork",
        ]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        try enterMediaRow(in: app)
        let title = app.staticTexts["Continue Watching"]
        let description = app.staticTexts["A locally supplied movie for measuring the production Home view."].firstMatch
        XCTAssertTrue(description.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        var rowPositions = [title.frame.minY]
        var heroPositions = [description.frame.minY]
        for direction in [XCUIRemote.Button.right, .left] {
            for _ in 0..<16 {
                XCUIRemote.shared.press(direction)
                Thread.sleep(forTimeInterval: 0.65)
                rowPositions.append(title.frame.minY)
                heroPositions.append(description.frame.minY)
            }
        }
        let evidence = XCTAttachment(string: "rowY=\(rowPositions)\nheroY=\(heroPositions)")
        evidence.name = "showcase-horizontal-anchors"
        evidence.lifetime = .keepAlways
        add(evidence)
        XCTAssertLessThanOrEqual((rowPositions.max() ?? 0) - (rowPositions.min() ?? 0), 0.5)
        XCTAssertLessThanOrEqual((heroPositions.max() ?? 0) - (heroPositions.min() ?? 0), 0.5)
    }

    func testDeepHorizontalTraversalKeepsRowAndHeroAnchorsFixed() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--immersive-home",
            "--home-performance-fixture", "--distinct-home-artwork",
        ]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        try enterMediaRow(in: app)
        let heading = app.staticTexts["Continue Watching"]
        let description = app.staticTexts["A locally supplied movie for measuring the production Home view."].firstMatch
        XCTAssertTrue(description.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        let headingY = heading.frame.minY
        let heroY = description.frame.minY
        let initialLabel = focusedCard(in: app).label
        // A held press does not produce a fixed repeat count. Verify the actual
        // endpoint as well as the anchors, rather than assuming three holds suffice.
        for _ in 0..<4 {
            XCUIRemote.shared.press(.right, forDuration: 4)
            Thread.sleep(forTimeInterval: 0.3)
            XCTAssertEqual(heading.frame.minY, headingY, accuracy: 0.5)
            XCTAssertEqual(description.frame.minY, heroY, accuracy: 0.5)
            if focusedCard(in: app).label == "Fixture movie 74" { break }
        }
        XCTAssertEqual(focusedCard(in: app).label, "Fixture movie 74",
                       "Traverse the entire long row, beyond its initially realized native posters.")
        for _ in 0..<4 {
            XCUIRemote.shared.press(.left, forDuration: 4)
            Thread.sleep(forTimeInterval: 0.3)
            XCTAssertEqual(heading.frame.minY, headingY, accuracy: 0.5)
            XCTAssertEqual(description.frame.minY, heroY, accuracy: 0.5)
            if focusedCard(in: app).label == initialLabel { break }
        }
        XCTAssertEqual(focusedCard(in: app).label, initialLabel)
    }

    private func measureNavigation(vertical: Bool) throws {
        guard #available(tvOS 26.0, *) else {
            throw XCTSkip("Presented-frame measurements require tvOS 26.")
        }
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--immersive-home",
            "--home-performance-fixture", "--distinct-home-artwork",
        ]
        if ProcessInfo.processInfo.environment["PLOZZ_GRADIENT_COMPARISON"] == "1" {
            app.launchArguments += ["--gradient-performance", "--gradient-black"]
            if ProcessInfo.processInfo.environment["PLOZZ_GRADIENT_DISABLED"] == "1" {
                app.launchArguments.append("--gradient-off")
            }
        }
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        try enterMediaRow(in: app)
        let first = focusedCard(in: app)
        let originalLabel = first.label
        XCTAssertTrue(originalLabel.contains("Fixture movie"), "The workload must start on a real card.")
        XCUIRemote.shared.press(.down)
        XCTAssertNotEqual(focusedCard(in: app).label, originalLabel, "The lower row must be reachable.")
        XCUIRemote.shared.press(.up)
        XCTAssertEqual(focusedCard(in: app).label, originalLabel)

        let options = XCTMeasureOptions()
        options.iterationCount = 3
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: [XCTHitchMetric(application: app)], options: options) {
            startMeasuring()
            if vertical {
                for _ in 0..<6 {
                    XCUIRemote.shared.press(.down)
                    XCUIRemote.shared.press(.up)
                }
            } else {
                XCUIRemote.shared.press(.right, forDuration: 3)
            }
            stopMeasuring()
            if !vertical {
                XCTAssertNotEqual(focusedCard(in: app).label, originalLabel)
                XCUIRemote.shared.press(.left, forDuration: 4)
            }
            XCTAssertEqual(focusedCard(in: app).label, originalLabel, "Navigation must return to the same card.")
        }
    }

    private func checkGeometry(focusStyle: String) throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--immersive-home",
            "--focus-style=\(focusStyle)",
        ]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Production Home ready"].waitForExistence(timeout: 30))
        try enterMediaRow(in: app)
        let first = focusedCard(in: app)
        let initialLabel = first.label
        let currentTitle = app.staticTexts["Continue Watching"]
        XCTAssertLessThan(currentTitle.frame.maxY, first.frame.minY, "The active title must clear focused artwork.")
        let inactiveTitle = app.staticTexts["Recently Added"]
        let preview = app.buttons.allElementsBoundByIndex
            .filter {
                $0.frame.height > 100 && $0.frame.width > 200 && $0.frame.width < 400
                    && $0.frame.minY > inactiveTitle.frame.minY
                    && $0.frame.minY < inactiveTitle.frame.maxY + 100
            }
            .min { $0.frame.minX < $1.frame.minX }
        if preview == nil {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "Missing Showcase preview card"
            tree.lifetime = .keepAlways
            add(tree)
        }
        let next = try XCTUnwrap(preview)
        let inactiveGap = next.frame.minY - inactiveTitle.frame.maxY
        let gapAboveHeading = inactiveTitle.frame.minY - first.frame.maxY
        // Native button frames include 20pt vertical focus margins at rest.
        XCTAssertEqual(gapAboveHeading, focusStyle == "system" ? 30 : 44, accuracy: 0.5)
        XCTAssertEqual(inactiveGap, focusStyle == "system" ? -10 : 10, accuracy: 0.5)
        let previewScreenshot = XCTAttachment(screenshot: app.screenshot())
        previewScreenshot.name = "showcase-preview-spacing-\(focusStyle)"
        previewScreenshot.lifetime = .keepAlways
        add(previewScreenshot)
        XCTAssertGreaterThan(app.frame.maxY - next.frame.minY, 20, "Down needs real visible card area.")
        XCUIRemote.shared.press(.down)
        waitForStableCard(in: app)
        let poster = focusedCard(in: app)
        let activeGap = poster.frame.minY - inactiveTitle.frame.maxY
        XCTAssertGreaterThanOrEqual(poster.frame.width, 280, "Showcase uses full-size posters instead of 70% artwork.")
        // A 280pt slot includes two 10pt side margins; the 2:3 artwork is 260x390.
        // Native focus expands its AX frame; custom focus keeps the layout frame.
        XCTAssertGreaterThanOrEqual(poster.frame.height, 390)
        XCTAssertEqual(poster.label, "Fixture movie 24", "Hidden captions must retain the media title.")
        XCTAssertGreaterThan(activeGap, 8, "Focus growth must leave clear space beneath the row label.")
        XCTAssertEqual(activeGap, focusStyle == "system" ? 10 : 30, accuracy: 0.5,
                       "More resting space must preserve the existing focused heading clearance.")
        XCTAssertGreaterThan(activeGap, inactiveGap, "The active heading makes room for focus; previews stay compact.")
        let spacing = XCTAttachment(string: "above=\(gapAboveHeading)\nbelow=\(inactiveGap)\nactive=\(activeGap)")
        spacing.name = "showcase-heading-spacing-\(focusStyle)"
        spacing.lifetime = .keepAlways
        add(spacing)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "showcase-poster-\(focusStyle)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        for _ in 0..<4 {
            XCUIRemote.shared.press(.up)
            XCTAssertEqual(focusedCard(in: app).label, initialLabel)
            XCUIRemote.shared.press(.down)
            XCTAssertEqual(focusedCard(in: app).label, poster.label)
        }
    }

    private func enterMediaRow(in app: XCUIApplication) throws {
        if focusedCard(in: app).elementType != .button {
            XCUIRemote.shared.press(.right)
        }
        let ready = NSPredicate { [self] _, _ in focusedCard(in: app).elementType == .button }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 5)
        if result != .completed {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "showcase-focus-tree"
            tree.lifetime = .keepAlways
            add(tree)
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "showcase-focus-failure"
            image.lifetime = .keepAlways
            add(image)
            XCTAssertEqual(result, .completed, "The workload requires actual media focus.")
            throw NSError(domain: "ShowcaseNavigationTests", code: 1)
        }
    }

    private func waitForStableCard(in app: XCUIApplication) {
        var previousLabel = ""
        var previousFrame = CGRect.zero
        var unchangedSince = Date()
        let settled = NSPredicate { [self] _, _ in
            guard let card = try? focusedCard(in: app).snapshot() else { return false }
            let frame = card.frame
            guard card.elementType == .button, card.label == previousLabel,
                  abs(frame.minX - previousFrame.minX) < 0.5,
                  abs(frame.minY - previousFrame.minY) < 0.5 else {
                previousLabel = card.label
                previousFrame = frame
                unchangedSince = Date()
                return false
            }
            return Date().timeIntervalSince(unchangedSince) >= 0.2
        }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 5
        ), .completed, "Capture anchor geometry only after native focus scrolling settles.")
    }

    private func waitForCard(in app: XCUIApplication, label: String, frame: CGRect) {
        let settled = NSPredicate { [self] _, _ in
            let card = focusedCard(in: app)
            return card.label == label && abs(card.frame.minX - frame.minX) < 0.5
                && abs(card.frame.minY - frame.minY) < 0.5
        }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 3
        ), .completed, "Native scrolling must settle at the same focused-card anchor.")
    }

    private func focusedCard(in app: XCUIApplication) -> XCUIElement {
        let native = app.buttons.matching(
            NSPredicate(format: "hasFocus == true AND label MATCHES %@", "Fixture movie [0-9]+")
        ).firstMatch
        if native.exists { return native }
        return app.buttons.allElementsBoundByIndex
            .filter {
                $0.label.contains("Fixture movie") && $0.frame.width > 100 && $0.frame.height > 100
                    && ($0.hasFocus || $0.descendants(matching: .any)
                        .matching(NSPredicate(format: "hasFocus == true")).count > 0)
            }
            .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height } ?? app
    }
}

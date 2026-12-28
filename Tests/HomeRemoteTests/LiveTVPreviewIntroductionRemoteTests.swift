import XCTest
import Vision

@MainActor
final class LiveTVPreviewIntroductionRemoteTests: XCTestCase {
    func testChannelAvailabilityOpensWithoutLibraryChannels() {
        let app = launch(suite: "SourcesNavigation.\(UUID())", reset: true)
        defer { app.terminate() }
        assertFocused(app.buttons["live-tv-preview-enable"])
        XCUIRemote.shared.press(.menu)
        _ = focusFirstGuideContent(in: app)
        XCUIRemote.shared.press(.select, forDuration: 1)
        let sources = app.cells.containing(.any, identifier: "TV Sources").firstMatch
        XCTAssertTrue(sources.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<10 where !containsFocus(sources) {
            XCUIRemote.shared.press(.down)
        }
        assertFocused(sources)
        XCUIRemote.shared.press(.select)
        let check = app.buttons["live-tv-check-channel-availability"]
        XCTAssertTrue(check.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["live-tv-manage-library-channels"].exists)
        for _ in 0..<12 where !containsFocus(check) {
            XCUIRemote.shared.press(.down)
        }
        assertFocused(check)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Check channels"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["live-tv-cancel-scan"].exists)
        capture("sources-standalone-channel-availability", in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(check.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testRefreshChannelsReplacesAnEmptyCachedServerCatalog() {
        exerciseExplicitCatalogRefresh(fromSources: false)
    }

    func testRefreshSourcesReplacesAnEmptyCachedServerCatalog() {
        exerciseExplicitCatalogRefresh(fromSources: true)
    }

    private func exerciseExplicitCatalogRefresh(fromSources: Bool) {
        let app = launch(
            suite: "PreviewRefresh.\(UUID().uuidString)", reset: true, refreshCatalog: true
        )
        defer { app.terminate() }
        assertFocused(app.buttons["live-tv-search"])
        XCUIRemote.shared.press(.down)
        XCUIRemote.shared.press(.down)
        XCUIRemote.shared.press(.right)
        let refresh = app.buttons["Refresh channels"]
        assertFocused(refresh)
        XCTAssertFalse(app.staticTexts["Refreshed fixture channel"].exists,
                       "Automatic entry must retain the saved empty catalog")
        if fromSources {
            XCUIRemote.shared.press(.down)
            assertFocused(app.buttons["TV Sources"])
            XCUIRemote.shared.press(.select)
            let sourceRefresh = app.buttons["Refresh sources"]
            for _ in 0..<20 where !containsFocus(sourceRefresh) {
                XCUIRemote.shared.press(.down)
            }
            assertFocused(sourceRefresh)
            XCUIRemote.shared.press(.select)
            XCUIRemote.shared.press(.menu)
        } else {
            XCUIRemote.shared.press(.select)
        }
        let channel = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                        "live-tv-channel-content-", "Refreshed fixture channel")
        ).firstMatch
        XCTAssertTrue(channel.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(refresh.exists)
    }

    func testFavoriteMultiviewsEmptySheetHasCompactHeaderAndDismisses() {
        let app = openMultiviews(saved: false)
        defer { app.terminate() }
        assertCompactMultiviewHeader(in: app)
        let description = app.staticTexts["Favorite a Multiview to open its channels and layout here."]
        XCTAssertTrue(description.exists)
        XCTAssertLessThanOrEqual(description.frame.width, 420)
        XCTAssertLessThan(description.frame.height, 100)
        XCTAssertGreaterThan(description.frame.minY, app.staticTexts["live-multiview-favorites-title"].frame.maxY + 32)
        capture("multiview-favorites-empty", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["live-multiview-favorites-title"].waitForNonExistence(timeout: 5))
    }

    func testFavoriteMultiviewsSavedRowsScrollWithoutMovingHeader() {
        let app = openMultiviews(saved: true)
        defer { app.terminate() }
        assertCompactMultiviewHeader(in: app)
        let headerY = app.staticTexts["live-multiview-favorites-title"].frame.minY
        XCTAssertGreaterThan(headerY, 200, "A long saved list must stay in a compact sheet")
        for index in 1...8 {
            if index > 1 { XCUIRemote.shared.press(.down) }
            let row = app.buttons["live-multiview-saved-fixture-\(index)"]
            assertFocused(row)
            XCTAssertLessThan(row.frame.height, 150)
            XCTAssertLessThanOrEqual(row.frame.maxY, app.frame.maxY - 80)
            if index == 2 { capture("multiview-favorites-saved", in: app) }
        }
        XCTAssertEqual(app.staticTexts["live-multiview-favorites-title"].frame.minY, headerY, accuracy: 1)
        XCTAssertTrue(app.buttons["live-tv-close-sheet"].isHittable)
        capture("multiview-favorites-scrolled", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["live-multiview-favorites-title"].waitForNonExistence(timeout: 5))
    }

    private func openMultiviews(saved: Bool) -> XCUIApplication {
        let app = launch(
            suite: "PreviewIntroduction.\(UUID().uuidString)", reset: true,
            nativeSidebar: true, savedMultiviews: saved
        )
        assertFocused(app.buttons["live-tv-preview-enable"])
        XCUIRemote.shared.press(.menu)
        _ = focusFirstGuideContent(in: app)
        XCUIRemote.shared.press(.left)
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["All categories"])
        let multiviewsReady = NSPredicate { _, _ in app.buttons["live-tv-multiview-favorites"].isEnabled }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: multiviewsReady, object: nil)], timeout: 5
        ), .completed)
        XCUIRemote.shared.press(.up)
        assertFocused(app.buttons["live-tv-manage-channels"])
        XCUIRemote.shared.press(.up)
        assertFocused(app.buttons["live-tv-multiview-favorites"])
        XCUIRemote.shared.press(.select)
        assertFocused(app.buttons[saved ? "live-multiview-saved-fixture-1" : "live-tv-close-sheet"])
        return app
    }

    private func assertCompactMultiviewHeader(in app: XCUIApplication) {
        let title = app.staticTexts["live-multiview-favorites-title"]
        let done = app.buttons["live-tv-close-sheet"]
        XCTAssertTrue(title.exists)
        XCTAssertLessThan(title.frame.height, 70)
        XCTAssertLessThanOrEqual(done.frame.height, 60)
        XCTAssertLessThan(done.frame.width, 140)
        XCTAssertLessThanOrEqual(title.frame.maxX + 16, done.frame.minX)
    }

    func testLeadingEdgeRevealsOnlyCategoriesInsideNativeSidebar() {
        exerciseNativeSidebar(rtl: false)
    }

    func testNativeSidebarClearsChannelNameAndPreviewStaysInHeaderCorner() throws {
        try assertCornerPreview(rtl: false)
    }

    func testCornerPreviewStaysOnPhysicalRightInRTL() throws {
        try assertCornerPreview(rtl: true)
    }

    private func assertCornerPreview(rtl: Bool) throws {
        let app = launch(suite: "GuideMedia.\(UUID())", reset: true, rtl: rtl, nativeSidebar: true, videoFixture: true)
        defer { app.terminate() }
        assertFocused(app.buttons["live-tv-preview-enable"])
        let cornerCard = app.buttons["live-tv-preview-corner"]
        XCUIRemote.shared.press(cornerCard.frame.midX < app.buttons["live-tv-preview-enable"].frame.midX ? .left : .right)
        assertFocused(app.buttons["live-tv-preview-corner"])
        assertStatus("unanswered; playback=false", in: app)
        XCUIRemote.shared.press(.select)
        assertStatus("chosen-on; playback=true", in: app)
        _ = focusFirstGuideContent(in: app, rtl: rtl)

        let image = try XCTUnwrap(app.screenshot().image.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: image).perform([request])
        let words = try XCTUnwrap(request.results)
        func topLine(_ text: String) throws -> CGRect {
            try XCTUnwrap(words.filter { $0.topCandidates(1).first?.string.localizedCaseInsensitiveContains(text) == true }
                .map(\.boundingBox).max(by: { $0.maxY < $1.maxY }), "Missing visible \(text)")
        }
        let pill = try topLine("Live TV")
        let title = try topLine("Fixture channel one")
        XCTAssertGreaterThan((pill.minY - title.maxY) * app.frame.height, 16,
                             "The channel name must clear the collapsed tab, including its padding.")
        XCTAssertGreaterThan(title.midY, 0.6, "Measure the header, not a row label.")

        let w = image.width, h = image.height
        let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let rgb = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let guide = app.descendants(matching: .any)["live-tv-guide-panel"]
        XCTAssertTrue(guide.exists)
        let guideTop = (guide.frame.minY - app.frame.minY) * CGFloat(h) / app.frame.height
        var points = CGRect.null
        // The panel's glass can reflect a stripe of picture color below the actual video.
        for y in 0..<max(0, min(h, Int(guideTop))) {
            for x in 0..<w {
                let i = (y * w + x) * 4
                if rgb[i] > 220, rgb[i + 1] < 30, rgb[i + 2] > 220 {
                    points = points.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        XCTAssertGreaterThan(points.width, 0.08 * CGFloat(w), "A ready preview must be visible.")
        XCTAssertGreaterThan(points.minX, 0.6 * CGFloat(w))
        XCTAssertLessThan(points.maxY, 0.55 * CGFloat(h))
        XCTAssertEqual(points.width / max(1, points.height), 16.0 / 9, accuracy: 0.2)
        let right = CGFloat(w) - points.maxX
        let screenshot = XCTAttachment(image: UIImage(cgImage: image))
        screenshot.name = "Corner \(Int(points.width))x\(Int(points.height)); top \(Int(points.minY)), right \(Int(right)), bottom \(Int(guideTop - points.maxY))"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertEqual(points.minY, right, accuracy: 1)
        XCTAssertEqual(guideTop - points.maxY, right, accuracy: 1)
        XCTAssertEqual(right, (app.frame.maxX - guide.frame.maxX) * CGFloat(w) / app.frame.width, accuracy: 1)
        let origin = try XCTUnwrap(points.isNull ? nil : points.origin)
        // Eight points diagonally in, the guide curve still cuts away the video; the old logo curve did not.
        let cornerX = Int(origin.x + 8 * CGFloat(w) / app.frame.width)
        let cornerY = Int(origin.y + 8 * CGFloat(h) / app.frame.height)
        let corner = (cornerY * w + cornerX) * 4
        XCTAssertFalse(rgb[corner] > 220 && rgb[corner + 1] < 30 && rgb[corner + 2] > 220)
    }

    func testRTLLeadingEdgeRevealsOnlyCategoriesInsideNativeSidebar() {
        exerciseNativeSidebar(rtl: true)
    }

    func testLeadingEdgeRevealsOnlyCategoriesWithNativeSidebarAndPreview() {
        exerciseNativeSidebar(rtl: false, preview: true)
    }

    func testHorizontalNavigationReturnsAfterGuideBrowsing() {
        exerciseNativeSidebar(rtl: false, topBar: true)
    }

    func testHorizontalSetupStartsOnTheFirstAction() {
        let app = launch(
            suite: "HorizontalSetup.\(UUID().uuidString)", reset: true,
            nativeTopBar: true, emptySources: true
        )
        defer { app.terminate() }
        let navigation = app.buttons["top-navigation-liveTV"]
        let playlist = app.buttons["live-tv-setup-playlist"]
        XCTAssertTrue(playlist.waitForExistence(timeout: 10))
        assertFocused(playlist)
        let appearance = XCTAttachment(screenshot: app.screenshot())
        appearance.name = "live-tv-setup-first-choice-focused"
        appearance.lifetime = .keepAlways
        add(appearance)
        XCUIRemote.shared.press(.down)
        assertFocused(app.buttons["live-tv-setup-server"])
        XCUIRemote.shared.press(.menu)
        assertFocused(navigation)
        XCUIRemote.shared.press(.right)
        assertFocused(app.buttons["top-navigation-search"])
    }

    func testBackFromGuideFocusesCategoriesBeforeNativeMenu() {
        exerciseDirectNativeMenu(fromCategories: false)
    }

    func testLeftFromCategoriesRevealsNativeMenu() {
        exerciseDirectNativeMenu(fromCategories: true)
    }

    func testBackFromGuideFocusesCategoriesBeforeHorizontalNavigation() {
        exerciseDirectNativeMenu(fromCategories: false, topBar: true)
    }

    func testBackFromCategoriesRevealsHorizontalNavigation() {
        exerciseDirectNativeMenu(fromCategories: true, topBar: true)
    }

    func testBackFromRTLGuideFocusesCategoriesBeforeNativeMenu() {
        exerciseDirectNativeMenu(fromCategories: false, rtl: true)
    }

    func testRightFromRTLCategoriesRevealsNativeMenu() {
        exerciseDirectNativeMenu(fromCategories: true, rtl: true)
    }

    private func exerciseDirectNativeMenu(fromCategories: Bool, rtl: Bool = false, topBar: Bool = false) {
        let app = launch(
            suite: "PreviewIntroduction.\(UUID().uuidString)", reset: true, rtl: rtl,
            nativeSidebar: !topBar, nativeTopBar: topBar
        )
        defer { app.terminate() }
        assertFocused(app.buttons["live-tv-preview-enable"])
        XCUIRemote.shared.press(.select)
        _ = focusFirstGuideContent(in: app, rtl: rtl)
        let playbackID = app.staticTexts["preview-playback-session"].label
        let leading: XCUIRemote.Button = rtl ? .right : .left
        if fromCategories {
            XCUIRemote.shared.press(leading)
            XCUIRemote.shared.press(leading)
            assertFocused(app.buttons["All categories"])
        }
        let menu = topBar ? app.descendants(matching: .any)["top-navigation"] : app.collectionViews["Sidebar"]
        let controls = ["live-tv-sidebar-category-all", "live-tv-source", "live-tv-search",
                        "live-tv-multiview-favorites", "live-tv-manage-channels"].map { app.buttons[$0] }
        for iteration in 0..<3 {
            var returnControl = app.buttons["All categories"]
            if !fromCategories {
                XCUIRemote.shared.press(.menu)
                let enteredSidebar = NSPredicate { _, _ in controls.contains(where: self.containsFocus) }
                XCTAssertEqual(XCTWaiter.wait(for: [
                    XCTNSPredicateExpectation(predicate: enteredSidebar, object: nil)
                ], timeout: 5), .completed, "One Back must put focus in the guide sidebar")
                guard let focused = controls.first(where: containsFocus) else {
                    return XCTFail("The guide sidebar lost focus before the next press")
                }
                returnControl = focused
                assertNativeNavigationCollapsed(in: app)
            }
            XCUIRemote.shared.press(fromCategories && !topBar ? leading : .menu)
            let visible = NSPredicate { _, _ in
                self.containsFocus(menu) && !menu.frame.isEmpty
            }
            let result = XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: visible, object: nil)], timeout: 5
            )
            capture("\(fromCategories && !topBar ? "one-leading" : "one-back")-native-menu-\(iteration)", in: app)
            XCTAssertEqual(result, .completed, "One press must reveal native navigation, not an embedded Live TV page\n\(app.debugDescription)")
            XCUIRemote.shared.press(topBar ? .down : (rtl ? .left : .right))
            assertFocused(returnControl)
            if !fromCategories {
                if returnControl.identifier == "live-tv-source" { XCUIRemote.shared.press(.down) }
                if returnControl.identifier != "live-tv-sidebar-category-all" { XCUIRemote.shared.press(.down) }
                assertFocused(app.buttons["All categories"])
                XCUIRemote.shared.press(rtl ? .left : .right)
                _ = focusFirstGuideContent(in: app, rtl: rtl)
            }
            assertNativeNavigationCollapsed(in: app)
            XCTAssertEqual(app.staticTexts["preview-playback-session"].label, playbackID)
        }
    }

    func testNativeSearchAndDestinationReentry() {
        let app = launch(
            suite: "PreviewIntroduction.\(UUID().uuidString)", reset: true, nativeSidebar: true
        )
        defer {
            capture("native-search-reentry-final", in: app)
            app.terminate()
        }
        assertFocused(app.buttons["live-tv-preview-enable"])
        XCUIRemote.shared.press(.menu)
        _ = focusFirstGuideContent(in: app)
        XCUIRemote.shared.press(.left)
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["All categories"])
        XCUIRemote.shared.press(.up)
        assertFocused(app.buttons["live-tv-manage-channels"])
        XCUIRemote.shared.press(.up)
        assertFocused(app.buttons["live-tv-multiview-favorites"])
        XCUIRemote.shared.press(.up)
        assertFocused(app.buttons["live-tv-search"])
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.searchFields.firstMatch.waitForNonExistence(timeout: 5))
        assertFocused(app.buttons["live-tv-search"])
        assertNativeNavigationCollapsed(in: app)

        XCUIRemote.shared.press(.menu)
        let menu = app.collectionViews["Sidebar"]
        let menuFocused = NSPredicate { _, _ in self.containsFocus(menu) }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: menuFocused, object: nil)], timeout: 5
        ), .completed, app.debugDescription)
        let home = menu.cells.containing(.button, identifier: "Home").firstMatch
        for _ in 0..<menu.cells.count where !containsFocus(home) {
            let focused = menu.cells.matching(NSPredicate(format: "hasFocus == true")).firstMatch
            XCTAssertTrue(focused.exists)
            XCUIRemote.shared.press(focused.frame.midY < home.frame.midY ? .down : .up)
        }
        assertFocused(home)
        XCUIRemote.shared.press(.select)
        assertFocused(app.buttons["Fixture destination"])
        XCUIRemote.shared.press(.menu)
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: menuFocused, object: nil)], timeout: 5
        ), .completed)
        XCUIRemote.shared.press(.down)
        XCUIRemote.shared.press(.select)
        if containsFocus(menu) { XCUIRemote.shared.press(.right) }
        _ = focusFirstGuideContent(in: app)
        assertStatus("chosen-off; playback=false", in: app)
        assertNativeNavigationCollapsed(in: app)
        capture("native-search-and-destination-return", in: app)
    }

    func testSavedGuideStartsFocusedWithoutARemotePress() {
        let suite = "GuideEntry.\(UUID().uuidString)"
        let first = launch(suite: suite, reset: true, nativeSidebar: true)
        assertFocused(first.buttons["live-tv-preview-enable"])
        XCUIRemote.shared.press(.menu)
        assertStatus("chosen-off; playback=false", in: first)
        first.terminate()
        let app = launch(suite: suite, nativeSidebar: true)
        defer { app.terminate() }
        assertGuideEntry(in: app)
    }

    func testReturningAfterChangingCategoriesToGuideStartsInGuide() {
        exerciseChangingStartView(topBar: false)
    }

    func testRetainedTopBarDestinationHonorsChangedGuidePreference() {
        exerciseChangingStartView(topBar: true)
    }

    private func exerciseChangingStartView(topBar: Bool) {
        let app = launch(suite: "ChangeGuideEntry.\(UUID().uuidString)", reset: true,
                         nativeSidebar: !topBar, nativeTopBar: topBar, changesStartView: true)
        defer { app.terminate() }
        let panelFocused = NSPredicate { _, _ in
            self.containsFocus(app.buttons["All categories"]) || self.containsFocus(app.buttons["live-tv-source"])
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: panelFocused, object: nil)],
                                      timeout: 10), .completed, app.debugDescription)
        let menu = app.collectionViews["Sidebar"]
        XCUIRemote.shared.press(.menu)
        let liveTV = topBar ? app.buttons["top-navigation-liveTV"]
            : menu.cells.containing(.button, identifier: "Live TV").firstMatch
        assertFocused(liveTV)
        XCUIRemote.shared.press(topBar ? .left : .up)
        assertFocused(topBar ? app.buttons["top-navigation-home"]
                      : menu.cells.containing(.button, identifier: "Home").firstMatch)
        XCUIRemote.shared.press(.select)
        let setting = app.buttons["Open to Guide"]
        assertFocused(setting)
        XCUIRemote.shared.press(.select)
        XCUIRemote.shared.press(.menu)
        XCUIRemote.shared.press(topBar ? .right : .down)
        assertFocused(liveTV)
        XCUIRemote.shared.press(.select)
        assertGuideEntry(in: app)
    }

    private func assertGuideEntry(in app: XCUIApplication) {
        assertFocused(app.buttons["live-tv-channel-content-channels-1-whole"])
        // A collapsed sidebar can still be present offscreen in the native accessibility tree.
        let logo = app.buttons["live-tv-channel-channels-1"]
        XCTAssertLessThan(logo.frame.minX, app.frame.width * 0.1)
        capture("guide-focused-categories-collapsed", in: app)
    }

    private func exerciseNativeSidebar(rtl: Bool, preview: Bool = false, topBar: Bool = false) {
        let app = launch(
            suite: "PreviewIntroduction.\(UUID().uuidString)", reset: true, rtl: rtl,
            nativeSidebar: !topBar, nativeTopBar: topBar
        )
        defer {
            capture("native-sidebar-final-state", in: app)
            app.terminate()
        }
        let leading: XCUIRemote.Button = rtl ? .right : .left
        assertFocused(app.buttons["live-tv-preview-enable"])
        if !preview {
            let direction: XCUIRemote.Button = app.buttons["live-tv-preview-disable"].frame.midX
                < app.buttons["live-tv-preview-enable"].frame.midX ? .left : .right
            XCUIRemote.shared.press(direction)
            assertFocused(app.buttons["live-tv-preview-corner"])
            XCUIRemote.shared.press(direction)
            assertFocused(app.buttons["live-tv-preview-disable"])
        }
        XCUIRemote.shared.press(.select)
        assertStatus(preview ? "chosen-on; playback=true" : "chosen-off; playback=false", in: app)
        let content = focusFirstGuideContent(in: app, rtl: rtl)
        let station = app.buttons["live-tv-channel-channels-1"]
        let appMenu = topBar ? app.descendants(matching: .any)["top-navigation"] : app.collectionViews["Sidebar"]
        assertCategoriesHidden(in: app)
        assertNativeNavigationCollapsed(in: app)
        var selectedCategory = "All categories"
        for iteration in 0..<3 {
            if iteration > 0 {
                XCUIRemote.shared.press(rtl ? .left : .right)
                assertCategoriesHidden(in: app)
                XCUIRemote.shared.press(rtl ? .left : .right)
                assertFocused(content)
                assertCategoriesHidden(in: app)
            }
            let nativeFocusVisits = app.staticTexts["preview-native-focus-visits"].label
            XCUIRemote.shared.press(leading)
            if iteration != 1 { assertFocused(station) }
            if iteration == 2 { XCUIRemote.shared.press(leading, forDuration: 0.6) }
            else { XCUIRemote.shared.press(leading) }
            assertFocused(app.buttons[selectedCategory])
            assertBrowseAlignment(in: app)
            assertNativeNavigationCollapsed(in: app)
            XCTAssertTrue(app.buttons[selectedCategory].isEnabled)
            XCTAssertEqual(app.staticTexts["preview-native-focus-visits"].label, nativeFocusVisits,
                           "Native app navigation must not briefly steal focus before categories settle")
            XCTAssertFalse(containsFocus(app.collectionViews["Sidebar"]),
                           "Revealing categories must not open the app menu")
            if iteration == 0 {
                selectedCategory = "Entertainment & Lifestyle"
                XCUIRemote.shared.press(.down)
                assertFocused(app.buttons[selectedCategory])
                XCUIRemote.shared.press(.select)
                XCTAssertTrue(app.buttons[selectedCategory].isSelected)
            }
        }
        capture("native-sidebar-category-reveal", in: app)
        let collapsedTree = XCTAttachment(string: app.debugDescription)
        collapsedTree.name = "native-sidebar-category-reveal"
        collapsedTree.lifetime = .keepAlways
        add(collapsedTree)
        let playbackID = app.staticTexts["preview-playback-session"].label
        XCUIRemote.shared.press(.menu)
        let navigationFocused = NSPredicate { _, _ in
            self.containsFocus(appMenu) || self.containsFocus(app.buttons["Live TV"])
        }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: navigationFocused, object: nil)], timeout: 5
        ), .completed, "Back from Live TV controls must reveal and focus the app menu\n\(app.debugDescription)")
        let menuVisible = NSPredicate { _, _ in appMenu.exists && !appMenu.frame.isEmpty }
        let menuResult = XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: menuVisible, object: nil)], timeout: 5
        )
        capture("native-sidebar-after-categories", in: app)
        let navigationTree = XCTAttachment(string: app.debugDescription)
        navigationTree.name = "native-sidebar-after-categories"
        navigationTree.lifetime = .keepAlways
        add(navigationTree)
        XCTAssertEqual(menuResult, .completed, "Back must expand the app menu")
        XCUIRemote.shared.press(topBar ? .down : (rtl ? .left : .right))
        let menuHidden = NSPredicate { _, _ in !self.containsFocus(appMenu) }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: menuHidden, object: nil)], timeout: 5
        ), .completed, "Returning to Live TV must hide native navigation again")
        assertNativeNavigationCollapsed(in: app)
        if !app.buttons[selectedCategory].exists {
            _ = focusFirstGuideContent(in: app, rtl: rtl)
            XCUIRemote.shared.press(leading)
            XCUIRemote.shared.press(leading)
        }
        assertFocused(app.buttons[selectedCategory])
        XCTAssertTrue(app.buttons[selectedCategory].isSelected)
        assertBrowseAlignment(in: app)
        XCTAssertEqual(app.staticTexts["preview-playback-session"].label, playbackID,
                       "Opening and closing native navigation must not replace playback")
    }

    private func assertNativeNavigationCollapsed(in app: XCUIApplication) {
        XCTAssertFalse(containsFocus(app.collectionViews["Sidebar"]))
        XCTAssertFalse(containsFocus(app.tabBars.firstMatch))
        XCTAssertFalse(containsFocus(app.descendants(matching: .any)["top-navigation"]))
        do {
            let image = try XCTUnwrap(app.screenshot().image.cgImage)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: image).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            XCTAssertTrue(text.contains { $0.contains("Live TV") },
                          "Browsing must remain inside the native navigation layout: \(text)")
        } catch {
            XCTFail("Unable to verify native chrome visibility: \(error)")
        }
    }

    private func focusFirstGuideContent(in app: XCUIApplication, rtl: Bool = false) -> XCUIElement {
        let content = app.buttons["live-tv-channel-content-channels-1-whole"]
        let station = app.buttons["live-tv-channel-channels-1"]
        let guideEntered = NSPredicate { _, _ in self.containsFocus(content) || self.containsFocus(station) }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: guideEntered, object: nil)], timeout: 5
        ), .completed, app.debugDescription)
        if containsFocus(station) { XCUIRemote.shared.press(rtl ? .left : .right) }
        assertFocused(content)
        return content
    }

    private func assertBrowseAlignment(in app: XCUIApplication) {
        let measurement = app.staticTexts["preview-browse-top-alignment"]
        XCTAssertTrue(measurement.waitForExistence(timeout: 5))
        guard let headerY = Double(measurement.label) else { return XCTFail("Missing header position") }
        if app.buttons["top-navigation-liveTV"].exists {
            XCTAssertGreaterThanOrEqual(headerY, app.buttons["top-navigation-liveTV"].frame.maxY + 16,
                                        "Guide controls must clear the horizontal navigation strip.")
            let bar = app.descendants(matching: .any)["top-navigation"]
            let lastItem = app.buttons["top-navigation-search"]
            XCTAssertEqual(bar.frame.midX, app.frame.midX, accuracy: 1,
                           "A short bar must be centered on the page.")
            XCTAssertEqual(
                bar.frame.maxX - lastItem.frame.maxX,
                lastItem.hasFocus ? 8 : 20, accuracy: 1,
                "The trailing item has eight points of panel inset plus its unfocused label padding."
            )
            XCTAssertEqual(app.buttons["live-tv-search"].frame.minX, 80, accuracy: 1,
                           "Centering a short bar must not move the guide's title-safe content keyline.")
        } else {
            XCTAssertGreaterThanOrEqual(headerY, 136, "The guide must clear the collapsed native tab.")
        }
    }

    func testRTLLeadingEdgeRevealsCategoriesAndReturnsToTheSameChannel() {
        let app = launch(suite: "PreviewIntroduction.\(UUID().uuidString)", reset: true, rtl: true)
        defer { app.terminate() }
        assertFocused(app.buttons["live-tv-preview-enable"])
        XCUIRemote.shared.press(.menu)
        assertStatus("chosen-off; playback=false", in: app)
        let second = app.buttons["live-tv-channel-content-channels-2-whole"]
        XCUIRemote.shared.press(.down)
        assertFocused(second)
        assertCategoriesHidden(in: app)
        XCUIRemote.shared.press(.right)
        XCUIRemote.shared.press(.right)
        assertFocused(app.buttons["All categories"])
        assertFullHeightCategories(in: app, beside: second)
        capture("rtl-categories-revealed", in: app)
        XCUIRemote.shared.press(.left)
        assertCategoriesHidden(in: app)
        XCUIRemote.shared.press(.left)
        assertFocused(second)
        capture("rtl-guide-same-channel", in: app)
    }

    func testAffirmativeInitiallyFocusedAndStartsPreviewOnlyAfterSelection() {
        let suite = "PreviewIntroduction.\(UUID().uuidString)"
        let app = launch(suite: suite, reset: true)
        defer { app.terminate() }
        assertFocused(app.buttons["live-tv-preview-enable"])
        let heading = app.staticTexts["Enable live previews?"].frame
        let firstChoice = app.buttons["live-tv-preview-enable"].frame
        XCTAssertGreaterThan(firstChoice.minY, heading.maxY)
        XCTAssertLessThan(firstChoice.minY - heading.maxY, heading.height,
                          "The choices should follow the question without a caption.")
        capture("preview-choice-affirmative", in: app)
        assertStatus("unanswered; playback=false", in: app)
        XCUIRemote.shared.press(.select)
        assertStatus("chosen-on; playback=true", in: app)
        XCTAssertFalse(app.buttons["live-tv-preview-enable"].exists)
        app.terminate()
        _ = launch(suite: suite)
        assertStatus("chosen-on; playback=true", in: app)
        XCTAssertFalse(app.buttons["live-tv-preview-enable"].exists)
    }

    func testRightReachesKeepOffAndChoiceIsProfileScoped() {
        let suite = "PreviewIntroduction.\(UUID().uuidString)"
        let app = launch(suite: suite, reset: true, nativeSidebar: true)
        defer { app.terminate() }
        assertFocused(app.buttons["live-tv-preview-enable"])
        XCUIRemote.shared.press(.right)
        assertFocused(app.buttons["live-tv-preview-corner"])
        assertStatus("unanswered; playback=false", in: app)
        XCUIRemote.shared.press(.right)
        assertFocused(app.buttons["live-tv-preview-disable"])
        capture("preview-choice-keep-off", in: app)
        assertStatus("unanswered; playback=false", in: app)
        XCUIRemote.shared.press(.select)
        assertStatus("chosen-off; playback=false", in: app)
        XCTAssertFalse(app.buttons["live-tv-preview-enable"].exists)
        let content = focusFirstGuideContent(in: app)
        assertCategoriesHidden(in: app)
        let expandedGuideX = content.frame.minX
        capture("preview-categories-collapsed", in: app)
        XCUIRemote.shared.press(.left)
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["All categories"])
        XCTAssertGreaterThan(content.frame.minX - expandedGuideX, 300)
        assertFullHeightCategories(in: app, beside: content)
        capture("preview-wider-categories", in: app)
        XCUIRemote.shared.press(.down)
        assertFocused(app.buttons["Entertainment & Lifestyle"])
        XCUIRemote.shared.press(.select)
        XCUIRemote.shared.press(.right)
        assertCategoriesHidden(in: app)
        XCUIRemote.shared.press(.right)
        assertFocused(content)
        XCUIRemote.shared.press(.left)
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["Entertainment & Lifestyle"])
        assertStatus("chosen-off; playback=false", in: app)
        app.terminate()
        _ = launch(suite: suite)
        assertStatus("chosen-off; playback=false", in: app)
        XCTAssertFalse(app.buttons["live-tv-preview-enable"].exists)
        app.terminate()
        _ = launch(suite: suite, secondProfile: true)
        assertFocused(app.buttons["live-tv-preview-enable"])
        assertStatus("unanswered; playback=false", in: app)
        XCUIRemote.shared.press(.menu)
        assertStatus("chosen-off; playback=false", in: app)
        XCTAssertFalse(app.buttons["live-tv-preview-enable"].exists)
    }

    private func launch(
        suite: String, reset: Bool = false, secondProfile: Bool = false, rtl: Bool = false,
        nativeSidebar: Bool = false, savedMultiviews: Bool = false, nativeTopBar: Bool = false,
        refreshCatalog: Bool = false, emptySources: Bool = false, changesStartView: Bool = false,
        videoFixture: Bool = false
    ) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--preview-introduction-fixture", "--preview-suite=\(suite)",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ] + (reset ? ["--reset-preview-choice"] : [])
          + (secondProfile ? ["--second-preview-profile"] : [])
          + (changesStartView ? ["--change-live-tv-start-view"] : [])
          + (rtl ? ["--preview-rtl"] : [])
          + (nativeSidebar ? ["--preview-native-sidebar"] : [])
          + (savedMultiviews ? ["--preview-saved-multiviews"] : [])
          + (nativeTopBar ? ["--preview-native-top-bar"] : [])
          + (refreshCatalog ? ["--preview-refresh-catalog"] : [])
          + (emptySources ? ["--preview-empty-sources"] : [])
          + (videoFixture ? ["--preview-video-fixture"] : [])
        app.launch()
        return app
    }

    private func assertFocused(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 15),
                      XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost").debugDescription,
                      file: file, line: line)
        let focused = NSPredicate { _, _ in self.containsFocus(element) }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: focused, object: nil)], timeout: 5
        ), .completed, XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost").debugDescription,
                       file: file, line: line)
        XCTAssertGreaterThanOrEqual(element.frame.height, 50, file: file, line: line)
    }

    private func containsFocus(_ element: XCUIElement) -> Bool {
        element.exists && (element.hasFocus || element.descendants(matching: .any)
            .matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists)
    }

    private func assertStatus(
        _ expected: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let status = app.staticTexts["preview-fixture-status"]
        let matches = NSPredicate { _, _ in status.exists && status.label == expected }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: matches, object: nil)], timeout: 10
        ), .completed, app.debugDescription, file: file, line: line)
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func assertFullHeightCategories(
        in app: XCUIApplication, beside channel: XCUIElement,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let source = app.buttons["live-tv-source"]
        let search = app.buttons["live-tv-search"]
        let categories = app.scrollViews["live-tv-category-list"]
        XCTAssertTrue(categories.exists, file: file, line: line)
        let panel = app.descendants(matching: .any)["live-tv-guide-panel"]
        XCTAssertEqual(source.frame.minY, panel.frame.minY + 24, accuracy: 1, file: file, line: line)
        XCTAssertLessThan(source.frame.maxY, search.frame.minY, file: file, line: line)
        XCTAssertLessThan(search.frame.maxY, categories.frame.minY, file: file, line: line)
        XCTAssertFalse(source.frame.intersects(channel.frame), file: file, line: line)
        XCTAssertGreaterThanOrEqual(categories.frame.maxY, app.frame.maxY - 40, file: file, line: line)
        XCTAssertEqual(app.buttons["All categories"].frame.width, source.frame.width, accuracy: 1, file: file, line: line)
    }

    private func assertCategoriesHidden(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let hidden = NSPredicate { _, _ in !app.buttons["All categories"].exists }
        let result = XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: hidden, object: nil)], timeout: 5
        )
        capture("guide-category-visibility", in: app)
        XCTAssertEqual(result, .completed, app.debugDescription, file: file, line: line)
    }
}

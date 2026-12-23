import XCTest

@MainActor
final class UpcomingNavigationTests: XCTestCase {
    func testWeekStripPagesAndJumpsWithoutFilteringTheAgenda() throws {
        let app = launch(sparse: false, extraArguments: ["--capture-thirty", "--capture-many-days"])
        defer { app.terminate() }
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "01. ")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20), app.debugDescription)
        assertFocused(today(in: app), in: app)
        let nextWeek = app.buttons["upcoming.week.next"]
        for _ in 0..<8 where !nextWeek.hasFocus { XCUIRemote.shared.press(.right) }
        assertFocused(nextWeek, in: app)
        XCUIRemote.shared.press(.select)
        assertFocused(nextWeek, in: app)
        XCUIRemote.shared.press(.select)
        assertFocused(nextWeek, in: app)
        for _ in 0..<7 { XCUIRemote.shared.press(.left) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        let today = calendar.startOfDay(for: Date())
        let initialWeek = try XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: today))
        let day = try XCTUnwrap(calendar.date(byAdding: .weekOfYear, value: 2, to: initialWeek.start))
        assertFocused(app.buttons["upcoming.week.day.\(Int(day.timeIntervalSinceReferenceDate))"], in: app)
        XCUIRemote.shared.press(.select)
        let offset = try XCTUnwrap(calendar.dateComponents([.day], from: today, to: day).day)
        assertFocused(app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Upcoming day \(offset)"
        )).firstMatch, in: app)
        XCTAssertFalse(nextWeek.isHittable, "The week strip must scroll away rather than stay pinned.")
        XCTAssertFalse(app.buttons["upcoming.calendar"].isHittable, "The page header must scroll away too.")
        XCTAssertFalse(app.buttons["upcoming.filters"].isHittable)
        XCTAssertFalse(app.buttons["upcoming.layout"].isHittable)
        XCUIRemote.shared.press(.up)
        assertFocused(app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Upcoming day \(offset - 1)"
        )).firstMatch, in: app)
    }

    func testDenseDateScrollsHorizontallyAndDownThroughOffscreenDates() {
        let app = launch(sparse: false, extraArguments: ["--capture-thirty", "--capture-many-days"])
        defer { app.terminate() }
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "01. ")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20), app.debugDescription)
        moveFocus(to: first, in: app)
        assertFocused(first, in: app)
        for number in 2...9 {
            XCUIRemote.shared.press(.right)
            assertFocused(app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH %@", String(format: "%02d. ", number)
            )).firstMatch, in: app)
        }
        XCUIRemote.shared.press(.down)
        let movie = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "A saved movie")).firstMatch
        assertFocused(movie, in: app)
        for day in 3..<20 {
            XCUIRemote.shared.press(.down)
            assertFocused(app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH %@", "Upcoming day \(day)"
            )).firstMatch, in: app)
        }
        for day in (3..<19).reversed() {
            XCUIRemote.shared.press(.up)
            assertFocused(app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH %@", "Upcoming day \(day)"
            )).firstMatch, in: app)
        }
        XCUIRemote.shared.press(.up)
        assertFocused(movie, in: app)
        attach(app, name: "Upcoming deep agenda return")
    }

    func testPinnedEntryStartsAtWeekAndRestoresReleaseFromNavigation() {
        let app = launch()
        defer { app.terminate() }
        let first = firstRelease(in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 20), app.debugDescription)
        assertFocused(today(in: app), in: app)
        XCUIRemote.shared.press(.down)
        assertFocused(first, in: app)
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["Upcoming"], in: app)
        XCUIRemote.shared.press(.right)
        assertFocused(first, in: app)
        XCUIRemote.shared.press(.left)
        XCUIRemote.shared.press(.up)
        assertFocused(app.buttons["Home"], in: app)
        XCUIRemote.shared.press(.select)
        assertFocused(app.buttons["Home fixture"], in: app)
        XCUIRemote.shared.press(.left)
        XCUIRemote.shared.press(.down)
        XCUIRemote.shared.press(.select)
        assertFocused(today(in: app), in: app)
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["Upcoming"], in: app)
        XCUIRemote.shared.press(.right)
        assertFocused(today(in: app), in: app)
        XCUIRemote.shared.press(.down)
        assertFocused(first, in: app)
        attach(app, name: "Upcoming first release focused")
    }

    func testLayoutMenuSharesTheDateHeaderAndRestoresFocus() {
        let app = launch()
        defer { app.terminate() }
        let layout = app.buttons["upcoming.layout"]
        let filters = app.buttons["upcoming.filters"]
        let calendar = app.buttons["upcoming.calendar"]
        XCTAssertTrue(layout.waitForExistence(timeout: 20), app.debugDescription)
        assertFocused(today(in: app), in: app)
        XCTAssertEqual(layout.value as? String, "Timeline")
        XCTAssertEqual(app.staticTexts["upcoming.week.range"].frame.midY, layout.frame.midY, accuracy: 2)
        XCTAssertEqual(calendar.frame.midY, layout.frame.midY, accuracy: 2)
        moveFocus(to: calendar, in: app)
        XCUIRemote.shared.press(.right)
        assertFocused(filters, in: app)
        XCUIRemote.shared.press(.right)
        assertFocused(layout, in: app)
        for name in ["Week", "Month"] {
            chooseLayout(name, in: app)
            let next = app.buttons["Next"]
            let today = app.buttons["Today"]
            XCTAssertEqual(next.frame.midY, layout.frame.midY, accuracy: 2)
            XCTAssertEqual(filters.frame.midY, layout.frame.midY, accuracy: 2)
            XCTAssertEqual(next.frame.height, today.frame.height, accuracy: 2)
            XCTAssertEqual(next.frame.height, filters.frame.height, accuracy: 2)
            XCTAssertEqual(today.frame.minX - app.buttons["Previous"].frame.maxX, next.frame.minX - today.frame.maxX, accuracy: 1)
            XCTAssertLessThan(next.frame.maxX, filters.frame.minX)
            XCTAssertLessThan(filters.frame.maxX, layout.frame.minX)
            XCTAssertFalse(calendar.exists)
        }
        XCUIRemote.shared.press(.select)
        let timeline = app.cells.containing(.any, identifier: "Timeline").firstMatch
        XCTAssertTrue(timeline.waitForExistence(timeout: 5), app.debugDescription)
        XCUIRemote.shared.press(.menu)
        assertFocused(layout, in: app)
        XCTAssertEqual(layout.value as? String, "Month")
        chooseLayout("Timeline", in: app)
        XCUIRemote.shared.press(.left)
        assertFocused(filters, in: app)
        XCUIRemote.shared.press(.left)
        assertFocused(calendar, in: app)
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["Upcoming"], in: app)
    }

    func testPinnedMonthStartsOnTodayAndRestoresTheHeader() {
        let app = launch(sparse: false, fixture: "view.upcoming-month-busy")
        defer { app.terminate() }
        let layout = app.buttons["upcoming.layout"]
        let today = monthDay(Date(), in: app)
        XCTAssertTrue(today.waitForExistence(timeout: 20), app.debugDescription)
        assertFocused(today, in: app)
        XCTAssertTrue(today.isSelected)
        XCUIRemote.shared.press(.select)
        assertFocused(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "The Simpsons")).firstMatch, in: app)
        XCUIRemote.shared.press(.left)
        assertFocused(today, in: app)
        moveFocus(to: layout, in: app)
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["upcoming.filters"], in: app)
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["Next"], in: app)
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["Today"], in: app)
        XCUIRemote.shared.press(.left)
        assertFocused(app.buttons["Upcoming"], in: app)
        XCUIRemote.shared.press(.right)
        assertFocused(app.buttons["Today"], in: app)
    }

    func testMonthDaysAndTheirReleasesReachEachOther() throws {
        let app = launch(sparse: false, extraArguments: ["--capture-calendar-edge"])
        defer { app.terminate() }
        let layout = app.buttons["upcoming.layout"]
        XCTAssertTrue(layout.waitForExistence(timeout: 20), app.debugDescription)
        moveFocus(to: layout, in: app)
        chooseLayout("Month", in: app)

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let weekEnd = try XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: today)?.end)
        let monthEnd = try XCTUnwrap(calendar.dateInterval(of: .month, for: today)?.end)
        let edge = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: min(weekEnd, monthEnd)))
        let spokenDate = Date.FormatStyle(locale: Locale(identifier: "en_US")).weekday(.wide).month(.wide).day().year()

        let first = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "The Simpsons")).firstMatch
        XCUIRemote.shared.press(.down)
        assertFocused(first, in: app)
        XCTAssertTrue(app.staticTexts[today.formatted(spokenDate)].exists)
        XCUIRemote.shared.press(.left)
        assertFocused(monthDay(today, in: app), in: app)
        XCUIRemote.shared.press(.select)
        assertFocused(first, in: app)
        XCUIRemote.shared.press(.left)
        assertFocused(monthDay(today, in: app), in: app)

        let steps = try XCTUnwrap(calendar.dateComponents([.day], from: today, to: edge).day)
        for _ in 0..<steps {
            XCUIRemote.shared.press(.right)
        }
        assertFocused(monthDay(edge, in: app), in: app)
        XCTAssertTrue(app.staticTexts[edge.formatted(spokenDate)].exists)
        guard weekEnd <= monthEnd else { return }
        // The last column can have other releases alongside Severance.
        let releases = app.scrollViews["upcoming.month.releases"]
        XCTAssertTrue(releases.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Severance")).firstMatch.exists)
        XCUIRemote.shared.press(.right)
        assertFocused(releases, in: app)
        XCUIRemote.shared.press(.left)
        assertFocused(monthDay(edge, in: app), in: app)
    }

    func testHeaderControlsReachSparseReleaseRowsInBothDirections() {
        let app = launch()
        defer { app.terminate() }
        let first = firstRelease(in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 20), app.debugDescription)
        XCUIRemote.shared.press(.down)
        assertFocused(first, in: app)
        for control in [app.buttons["upcoming.calendar"], app.buttons["upcoming.filters"]] {
            // The nearest header control depends on today's column in the week.
            moveFocus(to: control, in: app)
            assertFocused(control, in: app)
            XCUIRemote.shared.press(.down)
            XCUIRemote.shared.press(.down)
            assertFocused(first, in: app)
        }
        XCUIRemote.shared.press(.down)
        let later = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Later upcoming movie")).firstMatch
        assertFocused(later, in: app)
        XCUIRemote.shared.press(.up)
        assertFocused(first, in: app)
        attach(app, name: "Upcoming calendar-to-agenda focus")
    }

    func testCalendarHasUniformDaysAndSelectionScrollsWithoutRemovingEarlierReleases() {
        let app = launch()
        defer { app.terminate() }
        let first = firstRelease(in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        moveFocus(to: app.buttons["upcoming.calendar"], in: app)
        XCUIRemote.shared.press(.select)
        let month = app.staticTexts["upcoming.calendar.month"]
        XCTAssertTrue(month.waitForExistence(timeout: 5))
        let expectedMonth = Date().formatted(.dateTime.month(.wide).year().locale(Locale(identifier: "en_US")))
        XCTAssertEqual(month.label, expectedMonth)
        XCTAssertTrue(app.staticTexts["Today"].exists)
        let one = app.buttons["upcoming.calendar.day.1"]
        let ten = app.buttons["upcoming.calendar.day.10"]
        XCTAssertEqual(one.frame.width, ten.frame.width, accuracy: 1)
        XCTAssertEqual(one.frame.height, ten.frame.height, accuracy: 1)
        attach(app, name: "Upcoming calendar")

        let calendar = Calendar.current
        let laterDate = calendar.date(byAdding: .day, value: 10, to: Date())!
        if !calendar.isDate(laterDate, equalTo: Date(), toGranularity: .month) {
            moveFocus(to: app.buttons["upcoming.calendar.next"], in: app)
            XCUIRemote.shared.press(.select)
        }
        moveFocus(to: app.buttons["upcoming.calendar.day.\(calendar.component(.day, from: laterDate))"], in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(month.waitForNonExistence(timeout: 5))
        let later = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Later upcoming movie")).firstMatch
        let aligned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            later.exists && later.frame.minY > 0 && later.frame.minY < app.frame.height / 2
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [aligned], timeout: 5), .completed, app.debugDescription)
        assertFocused(later, in: app)
        attach(app, name: "Upcoming selected date")
        XCUIRemote.shared.press(.up)
        assertFocused(first, in: app)
    }

    private func monthDay(_ date: Date, in app: XCUIApplication) -> XCUIElement {
        let style = Date.FormatStyle(locale: Locale(identifier: "en_US")).weekday().month().day()
        return app.buttons[date.formatted(style)]
    }

    private func chooseLayout(_ name: String, in app: XCUIApplication) {
        let menu = app.buttons["upcoming.layout"]
        XCUIRemote.shared.press(.select)
        let choice = app.cells.containing(.any, identifier: name).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
        moveFocus(to: choice, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
        assertFocused(menu, in: app)
        XCTAssertEqual(menu.value as? String, name)
    }

    private func moveFocus(to target: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(target.exists, app.debugDescription)
        for _ in 0..<24 {
            if hasFocus(target) { return }
            let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            XCTAssertTrue(focused.exists, app.debugDescription)
            let origin = focused.frame
            let destination = target.frame
            if abs(origin.midY - destination.midY) > destination.height / 2 {
                XCUIRemote.shared.press(origin.midY < destination.midY ? .down : .up)
            } else {
                XCUIRemote.shared.press(origin.midX < destination.midX ? .right : .left)
            }
        }
        XCTFail("Could not reach \(target) using the remote: \(app.debugDescription)")
    }

    private func launch(sparse: Bool = true, extraArguments: [String] = [], fixture: String? = nil) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--upcoming-capture-fixture", "--capture-pinned",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ] + (sparse ? ["--capture-sparse"] : []) + extraArguments
        app.launchEnvironment["PLZHFOCUS_STDOUT"] = "1"
        app.launchEnvironment["PLOZZ_FEATURE_SHOT"] = fixture
        app.launch()
        return app
    }

    private func firstRelease(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "First upcoming movie")).firstMatch
    }

    private func today(in app: XCUIApplication) -> XCUIElement {
        let day = Calendar.current.startOfDay(for: Date())
        return app.buttons["upcoming.week.day.\(Int(day.timeIntervalSinceReferenceDate))"]
    }

    private func hasFocus(_ element: XCUIElement) -> Bool {
        element.hasFocus || element.descendants(matching: .any)
            .matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists
    }

    private func assertFocused(
        _ element: XCUIElement, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            element.exists && self.hasFocus(element)
        }, object: nil)
        let result = XCTWaiter.wait(for: [expectation], timeout: 5)
        if result != .completed { attach(app, name: "Upcoming focus failure") }
        XCTAssertEqual(result, .completed, app.debugDescription, file: file, line: line)
    }

    private func attach(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

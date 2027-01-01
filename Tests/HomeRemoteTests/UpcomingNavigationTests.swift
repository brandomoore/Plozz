import XCTest

@MainActor
final class UpcomingNavigationTests: XCTestCase {
    func testRemoveFromUpcomingHidesOnlyTheChosenTitle() {
        let app = launch(extraArguments: ["--capture-pinned"], standard: false)
        defer { app.terminate() }
        let today = monthDay(Date(), in: app)
        XCTAssertTrue(today.waitForExistence(timeout: 20), app.debugDescription)
        assertFocused(today, in: app)
        XCUIRemote.shared.press(.select)
        let first = firstRelease(in: app)
        assertFocused(first, in: app)
        XCUIRemote.shared.press(.select, forDuration: 1)
        let remove = app.cells.containing(.any, identifier: "Remove from Upcoming").firstMatch
        assertFocused(remove, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(first.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Undo hide"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Later upcoming movie")).firstMatch.exists)
    }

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
        XCTAssertFalse(app.buttons["upcoming.layout"].exists)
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

    func testCalendarWithPinnedRail() throws { try checkCalendar(navigation: "--capture-pinned") }
    func testCalendarWithNativeSidebar() throws { try checkCalendar(navigation: "--capture-sidebar") }
    func testCalendarWithTopBar() throws { try checkCalendar(navigation: "--capture-top") }

    func testReleaseFocusPagesTheCalendarAcrossMonthEndAndBack() throws {
        let app = launch(extraArguments: ["--capture-pinned", "--capture-month-boundary"], standard: false)
        defer { app.terminate() }
        let calendar = Calendar.current
        let withinFeed = try XCTUnwrap(calendar.date(byAdding: .weekOfYear, value: 10, to: Date()))
        let boundary = try XCTUnwrap(calendar.dateInterval(of: .month, for: withinFeed)).start
        let last = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: boundary))
        let heading = Date.FormatStyle(locale: Locale(identifier: "en_US")).month(.wide).year()
        let remote = XCUIRemote.shared
        let first = firstRelease(in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        assertFocused(monthDay(Date(), in: app), in: app)
        remote.press(.select)
        assertFocused(first, in: app)
        XCTAssertTrue(monthDay(last, in: app).isSelected)
        remote.press(.down)
        assertFocused(app.buttons["Later upcoming movie"], in: app)
        XCTAssertTrue(app.staticTexts[boundary.formatted(heading)].exists)
        XCTAssertTrue(monthDay(boundary, in: app).isSelected)
        XCTAssertFalse(monthDay(last, in: app).exists)
        remote.press(.up)
        assertFocused(first, in: app)
        XCTAssertTrue(app.staticTexts[last.formatted(heading)].exists)
        XCTAssertTrue(monthDay(last, in: app).isSelected)
        XCTAssertFalse(monthDay(boundary, in: app).exists)
        remote.press(.left)
        assertFocused(monthDay(last, in: app), in: app)
    }

    private func checkCalendar(navigation: String) throws {
        let app = launch(extraArguments: [navigation], standard: false)
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let today = monthDay(Date(), in: app)
        XCTAssertTrue(today.waitForExistence(timeout: 20), app.debugDescription)
        assertFocused(today, in: app)
        XCTAssertTrue(today.isSelected)
        XCTAssertFalse(app.buttons["upcoming.layout"].exists)
        XCTAssertTrue(app.staticTexts["Nothing airs"].exists)
        let first = firstRelease(in: app)
        let later = app.buttons["Later upcoming movie"]
        let filters = app.buttons["upcoming.filters"]
        remote.press(.select)
        assertFocused(first, in: app)
        remote.press(.down)
        assertFocused(later, in: app)
        let laterDay = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 10, to: Date()))
        XCTAssertTrue(monthDay(laterDay, in: app).isSelected)
        remote.press(.left)
        assertFocused(monthDay(laterDay, in: app), in: app)
        remote.press(.select)
        assertFocused(later, in: app)
        remote.press(.select)
        assertFocused(app.buttons["upcoming.fixture.detail"], in: app)
        remote.press(.menu)
        assertFocused(later, in: app)
        remote.press(.up)
        assertFocused(first, in: app)
        remote.press(.up)
        assertFocused(filters, in: app)
        remote.press(.select)
        XCTAssertTrue(app.cells.containing(.any, identifier: "Reset filters").firstMatch.waitForExistence(timeout: 5))
        remote.press(.menu)
        assertFocused(filters, in: app)
        remote.press(.left)
        assertFocused(app.buttons["Next"], in: app)
        remote.press(.left)
        assertFocused(app.buttons["Today"], in: app)
        remote.press(.select)
        XCTAssertTrue(today.isSelected)
        remote.press(.right)
        assertFocused(app.buttons["Next"], in: app)
        remote.press(.select)
        let nextMonth = try XCTUnwrap(Calendar.current.date(byAdding: .month, value: 1, to: Date()))
        XCTAssertTrue(monthDay(nextMonth, in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(monthDay(nextMonth, in: app).isSelected)
        remote.press(.left)
        remote.press(.left)
        assertFocused(app.buttons["Previous"], in: app)
        remote.press(.select)
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertTrue(today.isSelected)
        assertFocused(app.buttons["Today"], in: app)
        if navigation == "--capture-top" {
            remote.press(.up)
            assertFocused(app.buttons["top-navigation-upcoming"], in: app)
            remote.press(.left)
            assertFocused(app.buttons["top-navigation-home"], in: app)
            remote.press(.right)
            assertFocused(app.buttons["top-navigation-upcoming"], in: app)
            remote.press(.down)
            assertFocused(today, in: app)
            remote.press(.select)
        } else {
            func destination(_ label: String) -> XCUIElement {
                // The native sidebar gives focus to the button on tvOS 26 and its
                // enclosing cell on tvOS 27.
                if #available(tvOS 27, *), navigation == "--capture-sidebar" {
                    return app.cells.containing(.button, identifier: label).firstMatch
                }
                return app.buttons[label].firstMatch
            }
            remote.press(.left)
            assertFocused(destination("Upcoming"), in: app)
            remote.press(.up)
            assertFocused(destination("Home"), in: app)
            remote.press(.down)
            assertFocused(destination("Upcoming"), in: app)
            remote.press(.right)
            assertFocused(app.buttons["Today"], in: app)
            remote.press(.right)
            assertFocused(app.buttons["Next"], in: app)
            remote.press(.right)
            assertFocused(filters, in: app)
            remote.press(.down)
        }
        assertFocused(first, in: app)
        attach(app, name: "Upcoming \(navigation) release return")
    }

    func testCalendarDirectionsAndOffscreenReleases() throws {
        let app = launch(sparse: false, extraArguments: ["--capture-pinned", "--capture-many-days"], standard: false)
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let todayButton = monthDay(today, in: app)
        XCTAssertTrue(todayButton.waitForExistence(timeout: 20))
        assertFocused(todayButton, in: app)
        remote.press(.select)
        assertFocused(app.buttons["The Simpsons"].firstMatch, in: app)
        attach(app, name: "Upcoming portrait agenda")
        let row = app.buttons["The Simpsons"].firstMatch.frame
        let heading = app.staticTexts["This week"].firstMatch
        XCTAssertTrue(heading.exists)
        XCTAssertGreaterThan(row.minX, heading.frame.minX, "The date column must stay outside release focus.")
        remote.press(.down)
        assertFocused(app.buttons["Severance"], in: app)
        let firstOfDay = app.buttons["Severance"].frame
        remote.press(.down)
        assertFocused(app.buttons["Silo"], in: app)
        let sameDay = app.buttons["Silo"].frame
        XCTAssertEqual(sameDay.minX, firstOfDay.minX, accuracy: 4)
        XCTAssertEqual(sameDay.maxX, firstOfDay.maxX, accuracy: 4)
        remote.press(.down)
        assertFocused(app.buttons["A saved movie"], in: app)
        for offset in 3...12 {
            remote.press(.down)
            assertFocused(app.buttons["Upcoming day \(offset)"], in: app)
        }
        remote.press(.up)
        assertFocused(app.buttons["Upcoming day 11"], in: app)
        attach(app, name: "Upcoming scrolled release focus")
        let date = try XCTUnwrap(calendar.date(byAdding: .day, value: 11, to: today))
        remote.press(.left)
        assertFocused(monthDay(date, in: app), in: app)
        attach(app, name: "Upcoming return to date")
        let offset = calendar.component(.day, from: date) > 7 ? -7 : 7
        let neighbor = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: date))
        remote.press(offset < 0 ? .up : .down)
        assertFocused(monthDay(neighbor, in: app), in: app)
        remote.press(offset < 0 ? .down : .up)
        assertFocused(monthDay(date, in: app), in: app)
        let weekEnd = try XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: date)?.end)
        let monthEnd = try XCTUnwrap(calendar.dateInterval(of: .month, for: date)?.end)
        let edge = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: min(weekEnd, monthEnd)))
        let steps = try XCTUnwrap(calendar.dateComponents([.day], from: date, to: edge).day)
        for _ in 0..<steps { remote.press(.right) }
        assertFocused(monthDay(edge, in: app), in: app)
        remote.press(.right)
        assertFocused(app.buttons["Upcoming day \(11 + steps)"], in: app)
        remote.press(.left)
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

    private func launch(sparse: Bool = true, extraArguments: [String] = [], standard: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--upcoming-capture-fixture",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ] + (sparse ? ["--capture-sparse"] : []) + extraArguments
        if standard { app.launchArguments += ["--capture-pinned", "--capture-standard-agenda"] }
        app.launchEnvironment["PLZHFOCUS_STDOUT"] = "1"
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

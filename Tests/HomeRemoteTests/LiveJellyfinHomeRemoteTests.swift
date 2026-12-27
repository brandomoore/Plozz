import Foundation
import XCTest
import notify

final class LiveJellyfinHomeRemoteTests: XCTestCase {
    private func processorTicks() -> (total: UInt64, idle: UInt64) {
        var info = host_cpu_load_info_data_t()
        var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let capacity = Int(size)
        let port = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics(port, HOST_CPU_LOAD_INFO, $0, &size)
            }
        }
        precondition(result == KERN_SUCCESS)
        let (user, system, idle, nice) = info.cpu_ticks
        return (UInt64(user) + UInt64(system) + UInt64(idle) + UInt64(nice), UInt64(idle))
    }

    @MainActor
    func testPhysicalShowcaseRoute() throws {
        guard #available(tvOS 26, *),
              let route = ProcessInfo.processInfo.environment["PLOZZ_SHOWCASE_ROUTE"],
              let run = ProcessInfo.processInfo.environment["PLOZZ_SHOWCASE_RUN"],
              UUID(uuidString: run) != nil else { throw XCTSkip("Physical Showcase opt-in only") }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        let ready = expectation(description: "Confirmed live host")
        var token: Int32 = 0
        XCTAssertEqual(notify_register_dispatch("com.thatcube.Plozz.probe.\(run)", &token, .main) { _ in ready.fulfill() }, UInt32(NOTIFY_STATUS_OK))
        defer {
            notify_cancel(token)
            notify_post("com.thatcube.Plozz.audit.\(run)")
        }
        print("SHOWCASE waiting")
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 60), .completed)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        func snapshot(_ name: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "\(name)-AX"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        let hero = app.buttons["home-hero-action-row"]
        let viewport = app.scrollViews["showcase-rows"]
        let focused = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        let rows = viewport.scrollViews
        func position(_ tag: String) {
            print("SHOWCASE \(tag) hero=\(hero.exists && hero.hasFocus) viewport=\(viewport.exists) focus=\(focused.exists ? focused.frame : .zero)")
            for (index,row) in rows.allElementsBoundByIndex.prefix(7).enumerated() {
                let cards = row.buttons
                let hasFocus = cards.matching(NSPredicate(format: "hasFocus == true")).count
                print("SHOWCASE row=\(index) cards=\(cards.count) focused=\(hasFocus) y=\(row.frame.minY)")
            }
        }
        if route.hasPrefix("probe") {
            position("before")
            snapshot("before")
            for key in route.dropFirst(5) {
                XCUIRemote.shared.press(["R": .right, "L": .left, "U": .up, "D": .down][key]!)
                position("after-\(key)")
                snapshot("after-\(key)")
            }
            return
        }
        XCTAssertTrue(viewport.waitForExistence(timeout: 15))
        if hero.exists && hero.hasFocus { XCUIRemote.shared.press(.down) }
        position("ready")
        let card = viewport.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 6))
        let first = card.label
        if let notBefore = ProcessInfo.processInfo.environment["PLOZZ_SHOWCASE_NOT_BEFORE"].flatMap(Double.init) {
            let wait = notBefore - ProcessInfo.processInfo.systemUptime
            if wait > 0 { Thread.sleep(forTimeInterval: min(wait, 90)) }
            XCTAssertTrue(card.exists && card.hasFocus && card.label == first)
        }
        let paths = route.split(separator: ":")
        let keys: [Character: XCUIRemote.Button] = ["R": .right, "L": .left, "U": .up, "D": .down]
        guard (3...4).contains(paths.count), let milliseconds = Int(paths[0]), (0...2500).contains(milliseconds),
              !paths[1].isEmpty, paths[1].allSatisfy({ keys[$0] != nil }),
              let count = Int(paths[2]), (1...10).contains(count),
              paths.count == 3 || paths[3] == "groups" || paths[3] == "hold" else {
            return XCTFail("Expected milliseconds:directions:iterations[:groups|hold]")
        }
        let holds = paths.count == 4 && paths[3] == "hold"
        let buttons = paths[1].compactMap { keys[$0] }
        let interval = Double(milliseconds) / 1000
        let options = XCTMeasureOptions()
        options.iterationCount = count
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        var iteration = 0
        measure(metrics: [XCTClockMetric(), XCTHitchMetric(application: app), XCTCPUMetric(application: app), XCTMemoryMetric(application: app)], options: options) {
            var times = [Int]()
            iteration += 1
            let thermal = ProcessInfo.processInfo.thermalState.rawValue
            let ticks = processorTicks()
            let begin = ProcessInfo.processInfo.systemUptime
            self.startMeasuring()
            let origin = ProcessInfo.processInfo.systemUptime
            for (index,button) in buttons.enumerated() {
                let pause = paths.count == 4 && !holds ? Double(index / 3) * 0.65 : 0
                let wait = origin + interval * Double(index) + pause - ProcessInfo.processInfo.systemUptime
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                times.append(Int((ProcessInfo.processInfo.systemUptime - origin) * 1000))
                if holds {
                    XCUIRemote.shared.press(button, forDuration: interval)
                } else {
                    XCUIRemote.shared.press(button)
                }
            }
            Thread.sleep(forTimeInterval: 0.9)
            let end = ProcessInfo.processInfo.systemUptime
            self.stopMeasuring()
            let after = processorTicks()
            let busy = 1 - Double(after.idle - ticks.idle) / Double(after.total - ticks.total)
            print("SHOWCASE load=\(busy) cores=\(ProcessInfo.processInfo.activeProcessorCount) thermal=\(thermal),\(ProcessInfo.processInfo.thermalState.rawValue)")
            print("SHOWCASE sample=\(iteration) times=\(times) origin=\(origin) duration=\(end-origin) setup=\(origin-begin)")
            notify_post("com.thatcube.Plozz.audit.\(run)")
            guard card.exists, card.label == first else {
                snapshot("failed-route")
                XCTFail("Route missed the initial card")
                return
            }
        }
        position("complete")
    }

    @MainActor
    func testContinueWatchingMenusWithRealPlexLibrary() throws {
        guard let broker = ProcessInfo.processInfo.environment["PLOZZ_JELLYFIN_HOME_BROKER"] else {
            throw XCTSkip("Requires the authorized read-only live Home broker.")
        }
        continueAfterFailure = false
        for focusStyle in ["system", "highlight", "outlined"] {
            for portrait in [false, true] {
                let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
                app.launchArguments = [
                    "--live-jellyfin-home", "--live-home-context-menu", "--focus-style=\(focusStyle)",
                    "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
                ] + (portrait ? ["--continue-watching-posters"] : [])
                app.launchEnvironment = [
                    "PLOZZ_JELLYFIN_HOME_BROKER": broker + "/plex",
                    "PLOZZ_LIVE_HOME_PROVIDER": "plex",
                    "PLOZZ_LIVE_HOME_RUN_ID": UUID().uuidString
                ]
                app.launch()
                defer { app.terminate() }
                let runID = try XCTUnwrap(app.launchEnvironment["PLOZZ_LIVE_HOME_RUN_ID"])
                exerciseContinueWatchingMenus(
                    app, runID: runID, configuration: "\(focusStyle), portrait=\(portrait)"
                )
            }
        }
    }

    @MainActor
    private func exerciseContinueWatchingMenus(
        _ app: XCUIApplication, runID: String, configuration: String
    ) {
        XCTAssertTrue(app.buttons["live-home-start"].waitForExistence(timeout: 35), app.debugDescription)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Real Home data ready"].waitForExistence(timeout: 60))
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 20))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in hero.exists && hero.hasFocus }, object: nil
        )], timeout: 10), .completed)
        XCTAssertTrue(app.staticTexts["Continue Watching"].exists)
        XCUIRemote.shared.press(.down)
        let card = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertNotEqual(card.identifier, "home-hero-action-row")
        let label = card.label
        for duration in [0.6, 1.2] {
            XCUIRemote.shared.press(.select, forDuration: duration)
            let watched = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", "Mark as Watched")).firstMatch
            let opened = watched.waitForExistence(timeout: 5)
            if !opened {
                let screenshot = XCTAttachment(screenshot: app.screenshot())
                screenshot.name = "Live Plex context menu failure"
                screenshot.lifetime = .keepAlways
                add(screenshot)
                let tree = XCTAttachment(string: app.debugDescription)
                tree.name = "Live Plex context menu accessibility tree"
                tree.lifetime = .keepAlways
                add(tree)
            }
            XCTAssertTrue(opened, "Plex menu: \(configuration), hold=\(duration)")
            XCTAssertTrue(app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", "Remove from Continue Watching")).firstMatch.exists)
            XCUIRemote.shared.press(.menu)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in card.exists && card.hasFocus && card.label == label },
                object: nil
            )], timeout: 10), .completed)
        }
        XCTAssertEqual(notify_post("com.thatcube.Plozz.live-home.\(runID).finish"), UInt32(NOTIFY_STATUS_OK))
        XCTAssertTrue(app.staticTexts["Real Home measured"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testShowcaseWithRealJellyfinLibrary() throws {
        try exerciseShowcase(provider: "jellyfin")
    }

    @MainActor
    func testShowcaseWithRealPlexLibrary() throws {
        try exerciseShowcase(provider: "plex")
    }

    @MainActor
    private func exerciseShowcase(provider: String) throws {
        guard let broker = ProcessInfo.processInfo.environment["PLOZZ_JELLYFIN_HOME_BROKER"] else {
            throw XCTSkip("Requires the authorized read-only live Home broker.")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--live-jellyfin-home", "--live-showcase-home"]
        app.launchEnvironment = [
            "PLOZZ_JELLYFIN_HOME_BROKER": broker + "/" + provider,
            "PLOZZ_LIVE_HOME_PROVIDER": provider,
            "PLOZZ_LIVE_HOME_RUN_ID": UUID().uuidString
        ]
        app.launch()
        defer { app.terminate() }
        let start = app.buttons["live-home-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 35))
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Real Home data ready"].waitForExistence(timeout: 60))
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 20))
        let initial = XCTAttachment(screenshot: app.screenshot())
        initial.name = "Live Showcase initial focus"
        initial.lifetime = .keepAlways
        add(initial)
        for _ in 0..<6 {
            if hero.exists && hero.hasFocus { break }
            XCUIRemote.shared.press(.up)
        }
        XCTAssertEqual(XCTWaiter.wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in hero.exists && hero.hasFocus }, object: nil)
        ], timeout: 10), .completed)
        func focusedCard() -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        }
        XCUIRemote.shared.press(.down)
        let rowQuery = app.scrollViews["showcase-rows"].scrollViews
        XCTAssertEqual(XCTWaiter.wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in rowQuery.count >= 4 }, object: nil)
        ], timeout: 5), .completed)
        let rows = rowQuery.allElementsBoundByIndex
        XCTAssertGreaterThanOrEqual(rows.count, 4, "The live library must provide several real Home rows.")
        var shortRows = 0
        func assertGutterEntry(_ row: XCUIElement, from departure: CGRect) {
            let cards = row.buttons.allElementsBoundByIndex.sorted { $0.frame.maxX < $1.frame.maxX }
            if cards.count <= 3, let last = cards.last, departure.minX > last.frame.maxX {
                XCTAssertTrue(last.hasFocus, "A short real row must select its nearest edge card.")
            }
        }
        for (index, row) in rows.enumerated() {
            let departure = focusedCard().frame
            if index > 0 { XCUIRemote.shared.press(.down) }
            XCTAssertEqual(XCTWaiter.wait(for: [
                XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    row.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists
                }, object: nil)
            ], timeout: 5), .completed, "Down must enter the immediately adjacent real row.")
            if index > 0 { assertGutterEntry(row, from: departure) }
            if row.buttons.count <= 3 { shortRows += 1 }
            for _ in 0..<4 { XCUIRemote.shared.press(.right) }
            if row.buttons.count > 1 {
                let cards = row.buttons.allElementsBoundByIndex
                let right = try XCTUnwrap(cards.firstIndex { $0.hasFocus })
                XCUIRemote.shared.press(.left)
                let left = try XCTUnwrap(cards.firstIndex { $0.hasFocus })
                if right == left {
                    let failure = XCTAttachment(screenshot: app.screenshot())
                    failure.name = "Live Showcase horizontal focus"
                    failure.lifetime = .keepAlways
                    add(failure)
                }
                XCTAssertNotEqual(right, left, "The live row must support horizontal navigation; row \(index), cards \(cards.count).")
                XCUIRemote.shared.press(.right)
                XCTAssertTrue(cards[right].hasFocus)
            }
        }
        for row in rows.dropLast().reversed() {
            let departure = focusedCard().frame
            XCUIRemote.shared.press(.up)
            XCTAssertEqual(XCTWaiter.wait(for: [
                XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    row.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists
                }, object: nil)
            ], timeout: 5), .completed, "Up must enter the immediately adjacent real row.")
            assertGutterEntry(row, from: departure)
        }
        XCUIRemote.shared.press(.up)
        XCTAssertTrue(hero.exists && hero.hasFocus, "Up must return through the live rows to the Showcase hero.")
        let runID = try XCTUnwrap(app.launchEnvironment["PLOZZ_LIVE_HOME_RUN_ID"])
        XCTAssertEqual(notify_post("com.thatcube.Plozz.live-home.\(runID).finish"), UInt32(NOTIFY_STATUS_OK))
        XCTAssertTrue(app.staticTexts["Real Home measured"].waitForExistence(timeout: 10))
        print("LIVE_SHOWCASE passed provider=\(provider) realLibrary=true readOnly=true rows=\(rows.count) shortRows=\(shortRows)")
    }

    func testProfileRealHome() throws {
        #if targetEnvironment(simulator)
        guard ProcessInfo.processInfo.environment["PLOZZ_PERFORMANCE_ATTACH"] == "1",
              ProcessInfo.processInfo.environment["PLOZZ_JELLYFIN_HOME_BROKER"] != nil,
              let runID = ProcessInfo.processInfo.environment["PLOZZ_LIVE_HOME_RUN_ID"] else {
            throw XCTSkip("Requires the explicitly authorized live profiling lane.")
        }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        XCTAssertEqual(app.state, .runningForeground)
        let start = app.buttons["live-home-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 35))
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasFocus == true"), object: start)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Real Home data ready"].waitForExistence(timeout: 35))
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 5)
        XCTAssertTrue(hero.hasFocus)
        func focusedLabel() -> String {
            app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch.label
        }
        var rowDepth = 0
        for depth in 1...8 {
            XCUIRemote.shared.press(.down)
            let before = focusedLabel()
            XCUIRemote.shared.press(.right)
            let moved = !before.isEmpty && before != focusedLabel()
            XCUIRemote.shared.press(.left)
            if moved {
                rowDepth = depth
                break
            }
        }
        XCTAssertGreaterThan(rowDepth, 0, "Real data must include a horizontally navigable media row.")
        for _ in 0..<rowDepth { XCUIRemote.shared.press(.up) }
        XCTAssertTrue(hero.hasFocus)
        XCTAssertEqual(notify_post("com.thatcube.Plozz.live-home.\(runID).navigation"), UInt32(NOTIFY_STATUS_OK))
        for _ in 0..<3 {
            for _ in 0..<rowDepth { XCUIRemote.shared.press(.down) }
            XCTAssertFalse(hero.hasFocus)
            let before = focusedLabel()
            for _ in 0..<4 { XCUIRemote.shared.press(.right) }
            XCTAssertTrue(before != focusedLabel(), "Native horizontal focus must actually move.")
            for _ in 0..<4 { XCUIRemote.shared.press(.left) }
            for _ in 0..<rowDepth { XCUIRemote.shared.press(.up) }
            XCTAssertTrue(hero.hasFocus)
        }
        XCTAssertEqual(notify_post("com.thatcube.Plozz.live-home.\(runID).finish"), UInt32(NOTIFY_STATUS_OK))
        XCTAssertTrue(app.staticTexts["Real Home measured"].waitForExistence(timeout: 10))
        #else
        throw XCTSkip("The live profiling lane is simulator-only.")
        #endif
    }
}

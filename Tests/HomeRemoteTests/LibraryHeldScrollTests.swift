import XCTest
import UIKit

@MainActor
final class LibraryHeldScrollTests: XCTestCase {
    func testScanBoundaryCalibration() throws {
        guard let arm = ProcessInfo.processInfo.environment["PLOZZ_GRID_ARM"],
              ["boundary-idle", "boundary-scan"].contains(arm) else { throw XCTSkip("Opt-in scan calibration") }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchEnvironment["PLOZZ_SCAN_ARM"] = String(arm.dropFirst("boundary-".count))
        app.launchArguments = [
            "--production-home-fixture", "--pinned-home", "--hero-showcase-home", "--cached-home-hero",
            "--home-performance-fixture", "--held-home-artwork", "--hero-showcase-latency-probe",
            "-PlozzHardwareTier", "legacy"
        ]
        app.launch()
        defer { app.terminate() }
        let report = app.staticTexts["hero-boundary-latency"]
        XCTAssertTrue(report.waitForExistence(timeout: 20))
        let complete = NSPredicate { _, _ in !["waiting", "ready"].contains(report.label) }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: complete, object: nil)], timeout: 40), .completed)
        let samples = try JSONDecoder().decode([[String: Double]].self, from: Data(report.label.utf8))
        XCTAssertEqual(samples.count, 10)
    }

    func testHomeScanNavigation() throws {
        guard #available(tvOS 26.0, *),
              let arm = ProcessInfo.processInfo.environment["PLOZZ_GRID_ARM"],
              ["idle", "scan", "control"].contains(arm) else { throw XCTSkip("Opt-in Home scan comparison") }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--production-home-fixture", "-PlozzHardwareTier", "legacy"]
        if arm == "control" { app.launchArguments.append("--home-hitch-positive-control") }
        app.launchEnvironment = ["PLOZZ_SCAN_ARM": arm, "PLZPERF_ANIMATIONS": "1"]
        app.launch()
        defer { app.terminate() }
        let hero = app.buttons["home-hero-action-row"]
        XCTAssertTrue(hero.wait(for: \.hasFocus, toEqual: true, timeout: 20))
        let options = XCTMeasureOptions()
        options.iterationCount = 4
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        let route: [XCUIRemote.Button] = [.down, .right, .right, .right, .right, .left, .left, .left, .left, .down, .up, .up]
        measure(metrics: [XCTHitchMetric(application: app), XCTCPUMetric(application: app)], options: options) {
            startMeasuring()
            let start = ProcessInfo.processInfo.systemUptime
            for (index, direction) in route.enumerated() {
                Thread.sleep(forTimeInterval: max(0, start + Double(index) * 0.5 - ProcessInfo.processInfo.systemUptime))
                XCUIRemote.shared.press(direction)
            }
            Thread.sleep(forTimeInterval: 0.5)
            stopMeasuring()
            XCTAssertTrue(hero.hasFocus)
        }
    }

    func testSeeAllGridHitches() throws {
        guard #available(tvOS 26.0, *),
              let arm = ProcessInfo.processInfo.environment["PLOZZ_GRID_ARM"] else {
            throw XCTSkip("Opt-in physical See All measurement requires tvOS 26.")
        }
        continueAfterFailure = false
        XCTAssertTrue(["control", "swiftui", "native"].contains(arm))
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--library-held-scroll-fixture", "--borderless", "--see-all-grid-fixture"]
        if arm == "swiftui" { app.launchArguments.append("--swiftui-grid") }
        if arm == "control" { app.launchArguments.append("--grid-hitch-positive-control") }
        app.launch()
        defer { app.terminate() }
        let first = app.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH %@ AND hasFocus == true", "Library item 000"
        )).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(first.elementType == .cell, arm != "swiftui")
        let options = XCTMeasureOptions()
        options.iterationCount = 4
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        var descending = true
        let rows = 14
        let columns = 7
        let interval = 0.7
        measure(metrics: [XCTClockMetric(), XCTHitchMetric(application: app), XCTCPUMetric(application: app)],
                options: options) {
            XCTAssertEqual(focusedIndex(in: app), descending ? 0 : rows * columns)
            var lateness = 0.0
            startMeasuring()
            let start = ProcessInfo.processInfo.systemUptime
            for step in 0..<rows {
                let deadline = start + Double(step) * interval
                Thread.sleep(forTimeInterval: max(0, deadline - ProcessInfo.processInfo.systemUptime))
                lateness = max(lateness, ProcessInfo.processInfo.systemUptime - deadline)
                XCUIRemote.shared.press(descending ? .down : .up)
            }
            Thread.sleep(forTimeInterval: max(0, start + Double(rows) * interval + 0.35 - ProcessInfo.processInfo.systemUptime))
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            stopMeasuring()
            let end = focusedIndex(in: app)
            print("GRID arm=\(arm) down=\(descending) end=\(String(describing: end)) seconds=\(elapsed) late=\(lateness)")
            XCTAssertEqual(end, descending ? rows * columns : 0)
            XCTAssertEqual(elapsed, Double(rows) * interval + 0.35, accuracy: 0.15)
            if arm != "control" { XCTAssertLessThan(lateness, 0.1) }
            descending.toggle()
        }
    }

    func testSeeAllRapidDownKeepsMovingThroughReusedCells() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--library-held-scroll-fixture", "--borderless", "--see-all-grid-fixture"]
        app.launch()
        defer { app.terminate() }
        let first = app.cells.matching(NSPredicate(format: "label == 'Library item 000' AND hasFocus == true")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15), app.debugDescription)
        let start = ProcessInfo.processInfo.systemUptime
        for step in 0..<14 {
            let deadline = start + Double(step) * 0.35
            Thread.sleep(forTimeInterval: max(0, deadline - ProcessInfo.processInfo.systemUptime))
            XCUIRemote.shared.press(.down)
        }
        XCTAssertEqual(focusedIndex(in: app), 98)
    }

    func testPagedLibraryHeldDownHitches() throws {
        guard #available(tvOS 26.0, *),
              let arm = ProcessInfo.processInfo.environment["PLOZZ_GRID_ARM"],
              ["hold500", "hold500k"].contains(arm) else {
            throw XCTSkip("Opt-in physical Browse hold measurement requires tvOS 26.")
        }
        continueAfterFailure = false
        let large = arm == "hold500k"
        let total = large ? 500_000 : 500
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--library-held-scroll-fixture", "--borderless"] + (large ? ["--large-library"] : [])
        app.launch()
        defer { app.terminate() }
        let status = app.staticTexts["library-hold-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        let options = XCTMeasureOptions()
        options.iterationCount = 4
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: [XCTClockMetric(), XCTHitchMetric(application: app),
                          XCTCPUMetric(application: app), XCTMemoryMetric(application: app)], options: options) {
            do {
                for _ in 0..<4 where self.focusedIndex(in: app) == nil { XCUIRemote.shared.press(.down) }
                let start = try XCTUnwrap(self.focusedIndex(in: app))
                XCTAssertTrue((0..<6).contains(start))
                let before = try self.scrollPosition(in: app)
                XCTAssertGreaterThan(before.viewport, 0)
                self.startMeasuring()
                let started = ProcessInfo.processInfo.systemUptime
                XCUIRemote.shared.press(.down, forDuration: 4)
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                self.stopMeasuring()
                let after = try self.scrollPosition(in: app)
                let peak = try XCTUnwrap(Int(app.staticTexts["library-peak-cells"].label))
                let landed = try self.focusedTitleAfterHold(in: app)
                let rows = landed / 6 - start / 6
                let counts = try self.libraryCounts(in: app, total: total)
                print("BROWSE_HOLD \(counts) rows=\(rows) end=\(landed) peakCells=\(peak) offset=\(before.offset)->\(after.offset) seconds=\(elapsed)")
                XCTAssertGreaterThanOrEqual(rows, 18)
                XCTAssertGreaterThan(after.offset - before.offset, before.viewport * 3)
                XCTAssertTrue((1..<60).contains(peak))
                XCUIRemote.shared.press(.up)
                XCTAssertEqual(self.focusedIndex(in: app), landed - 6)
                XCUIRemote.shared.press(.up, forDuration: 5)
            } catch {
                XCTFail("Unverified Browse hold: \(error)")
            }
        }
    }

    private func libraryCounts(in app: XCUIApplication, total: Int) throws -> String {
        let status = app.staticTexts["library-hold-status"].label
        XCTAssertTrue(status.hasSuffix("total=\(total)"))
        let loaded = try XCTUnwrap(status.split(separator: " ").first.flatMap { Int($0.dropFirst("loaded=".count)) })
        XCTAssertGreaterThan(loaded, 0)
        XCTAssertLessThan(loaded, 1_000, "Neither a short hold nor a deep jump should materialize a large catalog.")
        return status
    }

    func testSeeAllHeldDownTraversesReusedRows() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--library-held-scroll-fixture", "--borderless", "--see-all-grid-fixture"]
        app.launch()
        defer { app.terminate() }
        let first = app.cells.matching(NSPredicate(format: "label == 'Library item 000' AND hasFocus == true")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15), app.debugDescription)
        XCUIRemote.shared.press(.down, forDuration: 4)
        let landed = try focusedTitleAfterHold(in: app)
        XCTAssertGreaterThanOrEqual(landed, 10 * 7, "One hold must cross at least ten seven-card rows.")
        XCUIRemote.shared.press(.up)
        XCTAssertEqual(focusedIndex(in: app), landed - 7, "Reversing direction must move one row without a second press.")
    }

    func testVisibleCardsAndNavigationAlignInEveryLibraryMode() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        defer { app.terminate() }
        for pinnedSidebar in [true, false] {
            for customFocus in [false, true] {
                for borderless in [true, false] {
                    app.launchArguments = [
                        "--library-held-scroll-fixture", "--library-interaction-fixture"
                    ]
                    if pinnedSidebar { app.launchArguments.append("--library-alignment-pinned-sidebar") }
                    if customFocus { app.launchArguments.append("--library-mode-custom-focus-fixture") }
                    if borderless { app.launchArguments.append("--borderless") }
                    app.launch()
                    let bar = app.descendants(matching: .any)
                        .matching(identifier: "library-content-mode").firstMatch
                    XCTAssertTrue(bar.waitForExistence(timeout: 15), app.debugDescription)
                    let originalFrame = bar.frame
                    for (mode, title) in [
                        ("recommended", "A: Library item 000"), ("titles", "A: Library item 000"),
                        ("collections", "Collection item 0"), ("playlists", "Playlist item 0")
                    ] {
                        try selectMode(mode, in: app)
                        let cards = !customFocus && mode != "recommended" ? app.cells : app.buttons
                        let card = cards.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
                        XCTAssertTrue(card.waitForExistence(timeout: 15), app.debugDescription)
                        XCTAssertFalse(card.hasFocus, "Measure resting artwork with focus on navigation.")
                        XCTAssertEqual(bar.frame, originalFrame, "Changing pages must not move or resize navigation.")
                        let screenshot = app.screenshot()
                        let image = try XCTUnwrap(screenshot.image.cgImage)
                        let scale = CGFloat(image.width) / app.frame.width
                        let artworkLeft = try blueArtworkLeadingEdge(in: image, y: Int(card.frame.midY * scale)) / scale
                        let visibleLeft = artworkLeft - (borderless ? 0 : 12)
                        let context = "\(mode)-pinned-\(pinnedSidebar)-custom-\(customFocus)-borderless-\(borderless)"
                        let attachment = XCTAttachment(screenshot: screenshot)
                        attachment.name = "library-visible-keyline-\(context)"
                        attachment.lifetime = .keepAlways
                        add(attachment)
                        print("LIBRARY_VISIBLE_KEYLINE \(context) navigation=\(bar.frame.minX) card=\(visibleLeft)")
                        XCTAssertEqual(visibleLeft, bar.frame.minX, accuracy: 1,
                                       "Align the rendered card surface, not its invisible padded slot: \(context)")
                    }
                    app.terminate()
                }
            }
        }
    }

    private func blueArtworkLeadingEdge(in image: CGImage, y: Int) throws -> CGFloat {
        XCTAssertTrue((0..<image.height).contains(y), "The sampled artwork must be on screen.")
        let row = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: y, width: image.width, height: 1)))
        var pixels = [UInt8](repeating: 0, count: image.width * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: image.width, height: 1, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(row, in: CGRect(x: 0, y: 0, width: image.width, height: 1))
        }
        let edge = try XCTUnwrap((0..<image.width).first { x in
            pixels[x * 4] < 25 && (110...150).contains(pixels[x * 4 + 1]) && pixels[x * 4 + 2] > 240
        }, "The fixture's blue artwork must actually render before its alignment can pass.")
        return CGFloat(edge)
    }

    func testLibraryHeaderStaysFixedAcrossModesAndFocusedTabsKeepEvenInsets() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        defer { app.terminate() }
        for pinnedSidebar in [true, false] {
            for opaque in [false, true] {
                app.launchArguments = ["--library-showcase-fixture"]
                if pinnedSidebar { app.launchArguments.append("--library-showcase-pinned-sidebar") }
                if opaque { app.launchArguments.append("--library-showcase-opaque-controls") }
                app.launch()
                let bar = app.descendants(matching: .any)
                    .matching(identifier: "library-content-mode").firstMatch
                let heading = app.staticTexts["media-row-title"].firstMatch
                let recommended = app.buttons["library-content-mode-recommended"]
                XCTAssertTrue(heading.waitForExistence(timeout: 15), app.debugDescription)
                XCTAssertTrue(bar.waitForExistence(timeout: 5), app.debugDescription)
                for _ in 0..<8 where !recommended.hasFocus { XCUIRemote.shared.press(.up) }
                XCTAssertTrue(recommended.hasFocus, app.debugDescription)
                Thread.sleep(forTimeInterval: 0.3)
                let screenshot = XCTAttachment(screenshot: app.screenshot())
                screenshot.name = "library-tabs-pinned-\(pinnedSidebar)-opaque-\(opaque)"
                screenshot.lifetime = .keepAlways
                add(screenshot)

                XCTAssertEqual(bar.frame.minX, heading.frame.minX, accuracy: 1,
                               "Align the mode container to Showcase without moving the shared content.")
                let description = app.staticTexts["showcase-description"]
                XCTAssertTrue(description.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertEqual(description.frame.minX, heading.frame.minX, accuracy: 1,
                               "Showcase details, row headings, and navigation must share one keyline.")
                let expectedFrame = bar.frame
                for mode in ["recommended", "titles", "collections", "playlists"] {
                    let tab = app.buttons["library-content-mode-\(mode)"]
                    if mode != "recommended" { XCUIRemote.shared.press(.right) }
                    XCTAssertTrue(tab.hasFocus, app.debugDescription)
                    Thread.sleep(forTimeInterval: 0.2)
                    let top = tab.frame.minY - bar.frame.minY
                    let bottom = bar.frame.maxY - tab.frame.maxY
                    XCTAssertEqual(top, 6, accuracy: 1, "Focus must preserve the capsule's inner padding.")
                    XCTAssertEqual(bottom, top, accuracy: 1)
                    if mode == "recommended" {
                        XCTAssertEqual(tab.frame.minX - bar.frame.minX, top, accuracy: 1,
                                       "The first focused pill must remain concentric with its container.")
                    } else if mode == "playlists" {
                        XCTAssertEqual(bar.frame.maxX - tab.frame.maxX, top, accuracy: 1,
                                       "The last focused pill must retain the same trailing clearance.")
                    }
                }
                for mode in ["titles", "collections", "playlists", "recommended"] {
                    try selectMode(mode, in: app)
                    XCTAssertEqual(bar.frame.minX, expectedFrame.minX, accuracy: 1,
                                   "Switching to \(mode) must not move the navigation horizontally.")
                    XCTAssertEqual(bar.frame.minY, expectedFrame.minY, accuracy: 1,
                                   "Switching to \(mode) must not move the navigation vertically.")
                    XCTAssertEqual(bar.frame.width, expectedFrame.width, accuracy: 1)
                    XCTAssertEqual(bar.frame.height, expectedFrame.height, accuracy: 1)
                }
                app.terminate()
            }
        }
    }

    func testLibraryShowcaseKeepsHomesMetadataToRowHeadingSpacing() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        defer { app.terminate() }
        var gaps: [CGFloat] = []
        for homeComparison in [true, false] {
            app.launchArguments = ["--library-showcase-fixture"]
            if homeComparison { app.launchArguments.append("--library-showcase-home-comparison") }
            app.launch()
            let description = app.staticTexts["showcase-description"]
            XCTAssertTrue(description.waitForExistence(timeout: 15), app.debugDescription)
            let heading = app.staticTexts["Continue Watching"].firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 0.4)
            gaps.append(heading.frame.minY - description.frame.maxY)
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = homeComparison ? "home-showcase-clearance" : "library-showcase-clearance"
            image.lifetime = .keepAlways
            add(image)
            app.terminate()
        }
        print("SHOWCASE_CLEARANCE home=\(gaps[0]) library=\(gaps[1])")
        XCTAssertEqual(gaps[0], 40, accuracy: 1, "Home's existing breathing room must not change.")
        XCTAssertEqual(gaps[1], gaps[0], accuracy: 1,
                       "The library header must not compress the hidden details footprint.")
    }

    func testSelectingEveryLibraryModeKeepsRemoteFocusOnThatTab() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--library-held-scroll-fixture", "--library-interaction-fixture",
            "--library-mode-loading-fixture", "--borderless",
        ]
        app.launch()
        defer { app.terminate() }
        let modes = ["recommended", "titles", "collections", "playlists"]
        XCTAssertTrue(app.buttons["library-content-mode-recommended"].waitForExistence(timeout: 15))
        for source in modes {
            try selectMode(source, in: app)
            for destination in modes where destination != source {
                try selectMode(destination, in: app)
                try selectMode(source, in: app)
            }
        }
    }

    func testLibraryModeFocusSurvivesEmptyAndFailedPages() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        defer { app.terminate() }
        for state in ["empty", "failed"] {
            app.launchArguments = [
                "--library-held-scroll-fixture", "--library-interaction-fixture",
                "--library-mode-loading-fixture", "--library-mode-\(state)-fixture",
            ]
            app.launch()
            XCTAssertTrue(app.buttons["library-content-mode-recommended"].waitForExistence(timeout: 15))
            for mode in ["collections", "playlists", "titles", "recommended"] {
                try selectMode(mode, in: app)
            }
            app.terminate()
        }
    }

    func testCustomLibraryGridKeepsRemoteModeFocus() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--library-held-scroll-fixture", "--library-interaction-fixture",
            "--library-mode-loading-fixture", "--library-mode-custom-focus-fixture",
        ]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["library-content-mode-recommended"].waitForExistence(timeout: 15))
        for mode in ["collections", "playlists", "titles", "recommended"] {
            try selectMode(mode, in: app)
        }
    }

    func testNativeLetterRailJumpsAndTracksScrolling() throws {
        try checkLetterRail(customFocus: false)
    }

    func testNativeHoldAfterQuarterMillionTitleJump() throws {
        try checkLetterRail(customFocus: false, large: true)
    }

    func testCustomLetterRailJumpsAndTracksScrolling() throws {
        try checkLetterRail(customFocus: true)
    }

    private func checkLetterRail(customFocus: Bool, large: Bool = false) throws {
        continueAfterFailure = false
        let midpoint = large ? 250_000 : 250
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--library-held-scroll-fixture", "--library-interaction-fixture"]
        if customFocus { app.launchArguments.append("--library-mode-custom-focus-fixture") }
        if large { app.launchArguments.append("--large-library") }
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["library-content-mode-recommended"].waitForExistence(timeout: 15))
        try selectMode("titles", in: app)
        for _ in 0..<4 where focusedIndex(in: app) == nil { XCUIRemote.shared.press(.down) }
        XCTAssertNotNil(focusedIndex(in: app), app.debugDescription)
        let a = app.buttons["A"]
        let m = app.buttons["M"]
        XCTAssertFalse(a.exists, "Keep the rail hidden on entry.")
        for _ in 0..<6 { XCUIRemote.shared.press(.down) }
        XCTAssertTrue(a.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(a.isSelected)
        for _ in 0..<7 where !a.hasFocus && !m.hasFocus {
            XCUIRemote.shared.press(.right)
        }
        if a.hasFocus { XCUIRemote.shared.press(.down) }
        XCTAssertTrue(m.hasFocus, app.debugDescription)
        let firstM = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "M: Library item \(midpoint)")).firstMatch
        XCTAssertTrue(firstM.waitForExistence(timeout: 8), app.debugDescription)
        XCUIRemote.shared.press(.left)
        let selected = try XCTUnwrap(focusedIndex(in: app), app.debugDescription)
        XCTAssertTrue((midpoint..<(midpoint + 18)).contains(selected), "Leaving M should focus a visible title near the jump.")
        XCUIRemote.shared.press(.select)
        let detail = app.staticTexts["library-detail-identity"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertEqual(detail.label, "held-\(selected)|fixture")
        XCUIRemote.shared.press(.menu)
        let returned = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.focusedIndex(in: app) == selected }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 5), .completed, app.debugDescription)
        for _ in 0..<5 { XCUIRemote.shared.press(.down) }
        XCTAssertTrue(m.wait(for: \.isSelected, toEqual: true, timeout: 5), app.debugDescription)
        for _ in 0..<9 { XCUIRemote.shared.press(.up) }
        XCTAssertTrue(a.wait(for: \.isSelected, toEqual: true, timeout: 5), app.debugDescription)
        if large {
            let before = try XCTUnwrap(focusedIndex(in: app))
            let start = try scrollPosition(in: app)
            XCUIRemote.shared.press(.down, forDuration: 4)
            let after = try focusedTitleAfterHold(in: app)
            let end = try scrollPosition(in: app)
            XCTAssertGreaterThanOrEqual(after - before, 18 * 6)
            XCTAssertGreaterThan(end.offset - start.offset, start.viewport * 3)
            XCTAssertTrue(m.wait(for: \.isSelected, toEqual: true, timeout: 5))
            let status = try libraryCounts(in: app, total: 500_000)
            print("BROWSE_DEEP_HOLD \(status) start=\(before) end=\(after) offset=\(start.offset)->\(end.offset)")
            XCUIRemote.shared.press(.up)
            XCTAssertEqual(focusedIndex(in: app), after - 6)
        }
    }

    private func selectMode(_ mode: String, in app: XCUIApplication) throws {
        let tab = app.buttons["library-content-mode-\(mode)"]
        for _ in 0..<8 where !tab.hasFocus {
            if let current = focusedFrame(in: try app.snapshot()) {
                XCUIRemote.shared.press(current.midY > tab.frame.maxY ? .up :
                    (current.midX > tab.frame.midX ? .left : .right))
            } else {
                XCUIRemote.shared.press(.up)
            }
        }
        XCTAssertTrue(tab.hasFocus, "\(mode) must receive focus before selection. \(app.debugDescription)")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(tab.hasFocus, "\(mode) must retain focus during loading. \(app.debugDescription)")
        Thread.sleep(forTimeInterval: 0.7)
        XCTAssertEqual(tab.value as? String, "Selected", app.debugDescription)
        XCTAssertTrue(tab.hasFocus, "\(mode) must retain focus after loading. \(app.debugDescription)")
        if mode != "recommended" {
            let sort = app.buttons["library-sort-menu"]
            XCTAssertTrue(sort.exists, app.debugDescription)
            XCTAssertEqual(sort.frame.midY, tab.frame.midY, accuracy: 4,
                           "Sort must share the navigation row in \(mode).")
        }
    }

    func testNativeContextMenuNavigationRestoresTheSameScrolledCell() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--library-held-scroll-fixture", "--library-interaction-fixture", "--all-library-items"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["library-hold-status"].waitForExistence(timeout: 15))
        try selectMode("titles", in: app)
        for _ in 0..<4 where focusedIndex(in: app) == nil { XCUIRemote.shared.press(.down) }
        for _ in 0..<6 { XCUIRemote.shared.press(.down) }
        let selected = try XCTUnwrap(focusedIndex(in: app))
        Thread.sleep(forTimeInterval: 0.6)
        let offset = try scrollPosition(in: app).offset
        XCTAssertGreaterThan(offset, 500)
        XCUIRemote.shared.press(.select, forDuration: 1)
        let menuAction = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Go to Movie'")).firstMatch
        XCTAssertTrue(menuAction.waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["library-detail-identity"].exists, "Long press must not activate the cell.")
        XCUIRemote.shared.press(.select)
        let detail = app.staticTexts["library-detail-identity"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertEqual(detail.label, "held-\(selected)|fixture")
        XCUIRemote.shared.press(.menu)
        let returned = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.focusedIndex(in: app) == selected }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 5), .completed, app.debugDescription)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(try scrollPosition(in: app).offset, offset, accuracy: 24,
                       "Native focus may adjust a few points, but must preserve the scrolled row.")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertEqual(detail.label, "held-\(selected)|fixture")
    }

    func testNativeCollectionModeAndPagedMemberNavigation() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--library-held-scroll-fixture", "--library-interaction-fixture", "--borderless"]
        app.launch()
        defer { app.terminate() }
        let collections = app.buttons["library-content-mode-collections"]
        XCTAssertTrue(collections.waitForExistence(timeout: 15), app.debugDescription)
        for _ in 0..<8 where !collections.hasFocus {
            if let current = focusedFrame(in: try app.snapshot()) {
                let target = collections.frame
                XCUIRemote.shared.press(current.midY > target.maxY ? .up : (current.midX > target.midX ? .left : .right))
            } else {
                XCUIRemote.shared.press(.up)
            }
        }
        XCTAssertTrue(collections.hasFocus, app.debugDescription)
        XCUIRemote.shared.press(.select)
        let firstCollection = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Collection item 0'")).firstMatch
        XCTAssertTrue(firstCollection.waitForExistence(timeout: 5))
        for _ in 0..<4 where focusedLabel(in: try app.snapshot(), prefix: "Collection item ") == nil {
            XCUIRemote.shared.press(.down)
        }
        XCTAssertNotNil(focusedLabel(in: try app.snapshot(), prefix: "Collection item "))
        XCUIRemote.shared.press(.select)
        let member = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Member item '")).firstMatch
        XCTAssertTrue(member.waitForExistence(timeout: 5))
        for _ in 0..<4 where focusedLabel(in: try app.snapshot(), prefix: "Member item ") == nil {
            XCUIRemote.shared.press(.down)
        }
        XCTAssertNotNil(focusedLabel(in: try app.snapshot(), prefix: "Member item "))
        XCUIRemote.shared.press(.down, forDuration: 5)
        let index = app.otherElements["List index"].firstMatch
        if index.exists && index.hasFocus { XCUIRemote.shared.press(.left) }
        let returned = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                guard let snapshot = try? app.snapshot() else { return false }
                return self.focusedLabel(in: snapshot, prefix: "Member item ") != nil
            }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 5), .completed)
        let label = try XCTUnwrap(focusedLabel(in: try app.snapshot(), prefix: "Member item "))
        let selected = try XCTUnwrap(Int(label.dropFirst("Member item ".count)))
        XCTAssertGreaterThan(selected, 30)
        XCUIRemote.shared.press(.select)
        let detail = app.staticTexts["library-detail-identity"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertEqual(detail.label, "member-\(selected)|fixture")
    }

    func testNativeFramedHoldTraversesPreloadedAndPagedLibraries() throws {
        try exerciseHold(borderless: false, preloaded: true)
        try exerciseHold(borderless: false, preloaded: false)
    }

    func testNativeBorderlessHoldTraversesPreloadedAndPagedLibraries() throws {
        try exerciseHold(borderless: true, preloaded: true)
        try exerciseHold(borderless: true, preloaded: false)
    }

    func testNativeHoldKeepsScrollingWhileTheNextMetadataPagesArePending() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--library-held-scroll-fixture", "--borderless", "--delayed-library-page"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["library-hold-status"].waitForExistence(timeout: 15))
        for _ in 0..<4 where focusedIndex(in: app) == nil { XCUIRemote.shared.press(.down) }
        XCTAssertNotNil(focusedIndex(in: app))
        let before = try scrollPosition(in: app)
        XCUIRemote.shared.press(.down, forDuration: 5)
        let after = try scrollPosition(in: app)
        XCTAssertGreaterThan(after.offset - before.offset, after.viewport * 3)
        XCTAssertTrue(app.staticTexts["library-hold-status"].label.contains("loaded=28"))
        let nativeIndex = app.otherElements["List index"].firstMatch
        let indexFocused = nativeIndex.exists && nativeIndex.hasFocus
        let loadingFocused = focusedLabel(in: try app.snapshot(), prefix: "Loading") != nil
        XCTAssertTrue(indexFocused || loadingFocused)
        if indexFocused { XCUIRemote.shared.press(.left) }
        Thread.sleep(forTimeInterval: 0.6)
        let exited = try scrollPosition(in: app)
        XCTAssertGreaterThan(exited.offset, after.offset - after.viewport,
                             "Leaving fast scroll must not return to the old loaded frontier.")
        XCUIRemote.shared.press(.select)
        let selection = app.staticTexts["library-hold-selection"]
        XCTAssertFalse(selection.exists && !selection.label.isEmpty, "A loading slot must not open an item.")
        let loaded = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                !app.staticTexts["library-hold-status"].label.contains("loaded=28")
            }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 25), .completed)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertGreaterThan(try scrollPosition(in: app).offset, after.offset - after.viewport,
                             "Metadata arriving must not restore offscreen remembered focus.")
    }

    private func exerciseHold(borderless: Bool, preloaded: Bool) throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--library-held-scroll-fixture"]
            + (borderless ? ["--borderless"] : [])
            + (preloaded ? ["--all-library-items"] : [])
        app.launch()
        defer { app.terminate() }
        let status = app.staticTexts["library-hold-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        for _ in 0..<4 where focusedIndex(in: app) == nil {
            XCUIRemote.shared.press(.down)
        }
        let initial = try XCTUnwrap(focusedIndex(in: app), "The initial card must receive actual focus.")
        if preloaded {
            let horizontal: XCUIRemote.Button = initial % 6 == 5 ? .left : .right
            XCUIRemote.shared.press(horizontal)
            XCTAssertEqual(focusedIndex(in: app), initial + (horizontal == .right ? 1 : -1))
            XCUIRemote.shared.press(horizontal == .right ? .left : .right)
            XCTAssertEqual(focusedIndex(in: app), initial)
            XCUIRemote.shared.press(.down)
            XCTAssertEqual(focusedIndex(in: app), initial + 6)
            XCUIRemote.shared.press(.up)
            XCTAssertEqual(focusedIndex(in: app), initial)
        }
        let before = try scrollPosition(in: app)
        XCTAssertGreaterThan(before.viewport, 0)

        XCUIRemote.shared.press(.down, forDuration: 5)

        let after = try scrollPosition(in: app)
        let peakCells = try XCTUnwrap(Int(app.staticTexts["library-peak-cells"].label))
        XCTAssertGreaterThan(peakCells, 0)
        XCTAssertLessThan(peakCells, 60, "The library must recycle cells rather than retain its full wall.")
        XCTAssertGreaterThan(after.offset - before.offset, after.viewport * 3,
                             "Holding Down must continue past the initial native cards.")
        let selectedIndex = try focusedTitleAfterHold(in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertEqual(
            app.staticTexts["library-hold-selection"].label,
            String(format: "%@: Library item %03d", selectedIndex < 250 ? "A" : "M", selectedIndex)
        )
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "library-hold-\(borderless)-\(preloaded)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        print("LIBRARY_HOLD borderless=\(borderless) preloaded=\(preloaded) offset=\(before.offset)->\(after.offset) \(status.label)")
    }

    private func focusedTitleAfterHold(in app: XCUIApplication) throws -> Int {
        let index = app.otherElements["List index"].firstMatch
        if index.exists && index.hasFocus {
            XCUIRemote.shared.press(.left)
            let returned = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in self.focusedIndex(in: app) != nil }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 4), .completed,
                           "Leaving fast scroll must restore a real card. \(app.debugDescription)")
        }
        return try XCTUnwrap(focusedIndex(in: app), app.debugDescription)
    }

    private func scrollPosition(in app: XCUIApplication) throws -> (offset: Double, viewport: Double) {
        let parts = app.staticTexts["library-scroll-position"].label.split(separator: "|")
        XCTAssertEqual(parts.count, 2)
        return (try XCTUnwrap(parts.first.flatMap { Double($0) }),
                try XCTUnwrap(parts.last.flatMap { Double($0) }))
    }

    private func focusedIndex(in app: XCUIApplication) -> Int? {
        do {
            return focusedIndex(in: try app.snapshot())
        } catch {
            XCTFail("Could not capture actual focus: \(error)")
            return nil
        }
    }

    private func focusedIndex(in snapshot: any XCUIElementSnapshot) -> Int? {
        for child in snapshot.children {
            if let index = focusedIndex(in: child) { return index }
        }

        return snapshot.hasFocus ? captionIndex(in: snapshot) : nil
    }

    private func focusedFrame(in snapshot: any XCUIElementSnapshot) -> CGRect? {
        for child in snapshot.children {
            if let frame = focusedFrame(in: child) { return frame }
        }
        return snapshot.hasFocus ? snapshot.frame : nil
    }

    private func focusedLabel(in snapshot: any XCUIElementSnapshot, prefix: String) -> String? {
        for child in snapshot.children {
            if let label = focusedLabel(in: child, prefix: prefix) { return label }
        }
        return snapshot.hasFocus && snapshot.label.hasPrefix(prefix) ? snapshot.label : nil
    }

    private func captionIndex(in snapshot: any XCUIElementSnapshot) -> Int? {
        if let range = snapshot.label.range(of: "Library item "),
           let index = Int(snapshot.label[range.upperBound...].prefix(while: \.isNumber)) {
            return index
        }
        for child in snapshot.children {
            if let index = captionIndex(in: child) { return index }
        }
        return nil
    }
}

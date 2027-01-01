import UIKit
import XCTest

/// The guide's own pages over a playing picture, on the production-wired screen (`LiveTVView` in the pinned rail shell).
///
/// The rule: while the Smart Guides page, the filter editor (new or edit) or Set Up My Channels is open, the screen is
/// that page and the picture behind it, nothing else: no guide, rows, plates, hero, heading or app menu. Closing it brings the guide
/// back as it was left: the same list (not rebuilt), the same offset and the same focus, with the picture still playing.
@MainActor
final class LiveTVGlassPagesRemoteTests: XCTestCase {
    private let heading = "live-tv-heading"
    private let railLiveTV = "navigation-rail-liveTV"
    private let playing = "Engines 1 loads 1 stops 0 audible 1"

    func testNewFavouriteFilterOverPlaybackShowsOnlyTheEditorAndThePicture() throws {
        let app = launch()
        defer { app.terminate() }
        let reference = try startPlayingBehindGuide(in: app)
        let before = guideState(in: app)

        openTray(in: app)
        openFavouriteFiltersPage(in: app)
        try assertOnlyPageAndPicture("favourite-filters-page", reference: reference, region: .filtersPage, in: app)
        choose("New Smart Guide", in: app)
        XCTAssertTrue(app.buttons["More"].waitForExistence(timeout: 10),
                      "The editor did not open. \(app.debugDescription)")
        try assertOnlyPageAndPicture("new-favourite-filter", reference: reference, region: .wholeScreenSheet, in: app)

        XCUIRemote.shared.press(.menu)   // editor → Smart Guides page
        XCTAssertTrue(app.buttons["New Smart Guide"].waitForExistence(timeout: 10), app.debugDescription)
        try assertOnlyPageAndPicture("favourite-filters-page-after-editor", reference: reference, region: .filtersPage, in: app)
        pressMenu(closing: "New Smart Guide", in: app)   // page → tray
        XCUIRemote.shared.press(.menu)   // tray → guide
        assertGuideRestored(to: before, in: app)
        capture("guide-after-new-favourite-filter", in: app)
    }

    func testEditFavouriteFilterOverPlaybackShowsOnlyTheEditorAndThePicture() throws {
        let app = launch()
        defer { app.terminate() }
        let reference = try startPlayingBehindGuide(in: app)
        let before = guideState(in: app)

        openTray(in: app)
        openFavouriteFiltersPage(in: app)
        choose(savedFilterRow(in: app), named: "Canada News", in: app)
        XCTAssertTrue(app.buttons["More"].waitForExistence(timeout: 10),
                      "The editor did not open. \(app.debugDescription)")
        try assertOnlyPageAndPicture("edit-favourite-filter", reference: reference, region: .wholeScreenSheet, in: app)

        XCUIRemote.shared.press(.menu)   // editor → page
        XCTAssertTrue(app.buttons["New Smart Guide"].waitForExistence(timeout: 10), app.debugDescription)
        pressMenu(closing: "New Smart Guide", in: app)   // page → tray
        XCUIRemote.shared.press(.menu)   // tray → guide
        assertGuideRestored(to: before, in: app)
        capture("guide-after-edit-favourite-filter", in: app)
    }

    func testSetUpMyChannelsOverPlaybackShowsOnlyTheSheetAndThePicture() throws {
        let app = launch()
        defer { app.terminate() }
        let reference = try startPlayingBehindGuide(in: app)
        let before = guideState(in: app)

        openTray(in: app)
        choose("Set Up My Channels", in: app)
        XCTAssertTrue(app.buttons["Apply"].waitForExistence(timeout: 10), "Set Up My Channels did not open. \(app.debugDescription)")
        try assertOnlyPageAndPicture("set-up-my-channels", reference: reference, region: .lineupSheet, in: app)

        pressMenu(closing: "Apply", in: app)   // lineup → tray
        XCUIRemote.shared.press(.menu)   // tray → guide
        assertGuideRestored(to: before, in: app)
        capture("guide-after-set-up-my-channels", in: app)
    }

    /// Opt-in timing (`TEST_RUNNER_PLOZZ_GLASS_TIMING_CYCLES=<n>`): each cycle opens the tray, the Smart Guides page and New
    /// Smart Guide, then Backs out to the guide. The app-side probe times every Select/Menu press to the first display frame
    /// with focus moved, and the tray's Back to the first frame with the guide drawn again. Lines start `GLASS_TIMING`.
    func testGlassPagesOpenAndCloseTiming() throws {
        guard let cycles = ProcessInfo.processInfo.environment["PLOZZ_GLASS_TIMING_CYCLES"].flatMap(Int.init), cycles > 0 else {
            throw XCTSkip("Set TEST_RUNNER_PLOZZ_GLASS_TIMING_CYCLES to measure.")
        }
        let app = launch()
        defer { app.terminate() }
        _ = try startPlayingBehindGuide(in: app)
        let timing = app.staticTexts["glass-pages-timing"]
        let editorNote = app.buttons["More"]
        var lines: [String] = []
        for cycle in 1...cycles {
            let start = timingEntries(timing).count
            openTray(in: app)
            openFavouriteFiltersPage(in: app)
            choose("New Smart Guide", in: app)
            XCTAssertTrue(editorNote.waitForExistence(timeout: 10))
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(app.buttons["New Smart Guide"].waitForExistence(timeout: 10))
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(app.buttons["Set Up My Channels"].waitForExistence(timeout: 10))
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(app.buttons[heading].waitForExistence(timeout: 10))
            assertFocus(heading, in: app)
            // Wait for the last press's measurement to complete (the guide drawn again and focus home).
            let complete = NSPredicate { _, _ in
                let entries = self.timingEntries(timing)
                return entries.count >= start + 6 && !(entries.last?.contains("guide=-") ?? true)
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: complete, object: nil)], timeout: 10),
                           .completed, "cycle \(cycle): \(timingEntries(timing))")
            // The six presses: tray, page, editor, editor Back, page Back, tray Back (the guide returns).
            let legs = ["open-tray", "open-page", "open-editor", "back-editor", "back-page", "back-guide"]
            let entries = Array(timingEntries(timing).dropFirst(start).prefix(6))
            for (leg, entry) in zip(legs, entries) {
                let line = "GLASS_TIMING cycle=\(cycle) leg=\(leg) \(entry)"
                print(line)
                lines.append(line)
            }
        }
        let attachment = XCTAttachment(string: lines.joined(separator: "\n"))
        attachment.name = "glass-pages-timing"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: Flow

    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--live-root-fixture", "--visual-focus-fixture", "--live-root-pinned-guide", "--glass-pages-fixture"]
        app.launch()
        XCTAssertTrue(app.buttons["live-tv-channel-channels-1"].waitForExistence(timeout: 20), app.debugDescription)
        return app
    }

    /// Watch from the hero, then Back from the full-screen picture: the guide over the playing picture, focus on the heading.
    /// Returns a screenshot of the bare full-screen picture, the reference for "only the picture" outside a page.
    private func startPlayingBehindGuide(in app: XCUIApplication) throws -> CGImage {
        // The hero's buttons share the heading's line; Up from the heading reaches them.
        moveFocus(to: app.buttons[heading], in: app)
        XCUIRemote.shared.press(.up)
        let watch = app.buttons["live-tv-info-watch"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in watch.exists && watch.hasFocus }, object: nil)], timeout: 10), .completed,
                       "Up from the heading did not reach Watch; focused: \(focused(in: app).debugDescription)")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["multiview-fixture-player-1"].waitForExistence(timeout: 10), app.debugDescription)
        assertMetrics(playing, in: app)
        let video = app.otherElements["multiview-fixture-video-1"]
        let fullScreen = NSPredicate { _, _ in video.exists && video.frame.insetBy(dx: -1, dy: -1).contains(app.frame) }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: fullScreen, object: nil)], timeout: 20),
                       .completed, "The picture did not fill the screen: \(video.exists ? "\(video.frame)" : "missing")")
        let reference = try XCTUnwrap(capture("full-screen-picture", in: app).cgImage)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.buttons[heading].waitForExistence(timeout: 20), app.debugDescription)
        moveFocus(to: app.buttons[heading], in: app)
        assertFocus(heading, in: app)
        assertMetrics(playing, in: app)
        capture("guide-over-picture", in: app)
        return reference
    }

    private func openTray(in app: XCUIApplication) {
        assertFocus(heading, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["Set Up My Channels"].waitForExistence(timeout: 10), app.debugDescription)
    }

    private func openFavouriteFiltersPage(in app: XCUIApplication) {
        choose("Edit Smart Guides", in: app)
        XCTAssertTrue(app.buttons["New Smart Guide"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(savedFilterRow(in: app).exists, app.debugDescription)
    }

    /// Menu on a page, then wait for the page's own control to leave the screen, so the next Menu lands on the tray.
    private func pressMenu(closing control: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCUIRemote.shared.press(.menu)
        let element = app.buttons[control]
        let closed = NSPredicate { _, _ in !element.exists }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: closed, object: nil)], timeout: 10), .completed,
                       "\(control) did not close", file: file, line: line)
    }

    /// The saved filter's row on the Smart Guides page ("Canada News, <count>"; the tray lists it by name alone).
    private func savedFilterRow(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Canada News,'")).firstMatch
    }

    private func choose(_ label: String, in app: XCUIApplication) {
        choose(app.buttons[label], named: label, in: app)
    }

    private func choose(_ target: XCUIElement, named label: String, in app: XCUIApplication) {
        XCTAssertTrue(target.waitForExistence(timeout: 10), "Missing \(label). \(app.debugDescription)")
        moveFocus(to: target, in: app)
        XCUIRemote.shared.press(.select)
    }

    // MARK: Assertions

    private enum Region {
        /// The editor: the whole screen, 40 pt from every edge.
        case wholeScreenSheet
        /// Set Up My Channels: from the heading's leading edge (less 12) to 40 pt from the right, 40 pt from top and bottom.
        case lineupSheet
        /// The Smart Guides page at the heading's place: everything right of the tray's width is outside it.
        case filtersPage

        /// Bands outside the panel, as fractions of the screen; each avoids the fixture's own diagnostics (metrics at the top
        /// centre, focus diagnostics along the bottom).
        var outside: [CGRect] {
            switch self {
            case .wholeScreenSheet:
                // 40 pt of 1920 × 1080: top and side bands 6–32 pt in.
                return [CGRect(x: 0.004, y: 0.006, width: 0.3, height: 0.022), CGRect(x: 0.7, y: 0.006, width: 0.296, height: 0.022),
                        CGRect(x: 0.004, y: 0.1, width: 0.012, height: 0.8), CGRect(x: 0.984, y: 0.1, width: 0.012, height: 0.8)]
            case .lineupSheet:
                return [CGRect(x: 0.004, y: 0.006, width: 0.3, height: 0.022), CGRect(x: 0.7, y: 0.006, width: 0.296, height: 0.022),
                        CGRect(x: 0.004, y: 0.1, width: 0.03, height: 0.8), CGRect(x: 0.984, y: 0.1, width: 0.012, height: 0.8)]
            case .filtersPage:
                return [CGRect(x: 0.45, y: 0.06, width: 0.54, height: 0.88), CGRect(x: 0.004, y: 0.006, width: 0.3, height: 0.022)]
            }
        }
    }

    /// The page is open and nothing else is: no guide rows, plates, hero, heading or rail in the accessibility tree, the guide
    /// list kept but not drawn, and outside the page the screen is the full-screen picture (dimmed evenly at most).
    private func assertOnlyPageAndPicture(
        _ name: String, reference: CGImage, region: Region, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        continueAfterFailure = true
        defer { continueAfterFailure = false }
        // The app menu is removed from the tree. The guide list is UIKit-hosted and stays in the accessibility tree (as it does
        // under the tray today); what must hold is that it is not drawn (below) and that no part of it takes focus.
        let rail = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'navigation-rail-'"))
        let gone = NSPredicate { _, _ in rail.count == 0 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: nil)], timeout: 10), .completed,
                       "\(name): the app menu is still on screen: "
                       + rail.allElementsBoundByIndex.prefix(12).map { "\($0.identifier)" }.joined(separator: ", "),
                       file: file, line: line)
        let guideFocused = app.descendants(matching: .any).matching(NSPredicate(
            format: "hasFocus == true AND (identifier BEGINSWITH 'live-tv-channel-' OR identifier BEGINSWITH 'live-tv-programme-' "
                + "OR identifier == %@ OR identifier == 'live-tv-info-watch')", heading))
        XCTAssertEqual(guideFocused.count, 0, "\(name): focus is on the hidden guide", file: file, line: line)
        let hidden = NSPredicate { _, _ in self.guideState(in: app).opacity == "0.00" }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: hidden, object: nil)], timeout: 10), .completed,
                       "\(name): the guide list is still drawn: \(guideState(in: app).raw)", file: file, line: line)
        XCTAssertEqual(app.staticTexts["multiview-fixture-navigation"].label, "Navigation hidden",
                       "\(name): the app menu was not asked to hide", file: file, line: line)
        assertMetrics(playing, in: app, file: file, line: line)

        let shot = try XCTUnwrap(capture(name, in: app).cgImage)
        let result = pictureOnly(shot, reference: reference, bands: region.outside)
        let evidence = XCTAttachment(string: "\(name): \(result.summary)")
        evidence.name = "\(name)-outside-the-page"
        evidence.lifetime = .keepAlways
        add(evidence)
        XCTAssertGreaterThanOrEqual(result.matching, 0.98,
                                    "\(name): outside the page the screen is not only the picture. \(result.summary)",
                                    file: file, line: line)
    }

    /// The bare picture is one colour (the full-screen player's own scrims and controls sit at its top and bottom edges, so its colour
    /// is read in the middle band, left of the fixture's centre label). `shot` must be that colour times one common factor (the
    /// presentation's even dimming) everywhere in `bands`, within a small tolerance. Text, glass, plates or rows break that.
    private func pictureOnly(_ shot: CGImage, reference: CGImage, bands: [CGRect]) -> (matching: Double, summary: String) {
        let a = rgba(shot)
        let b = rgba(reference)
        guard shot.width == reference.width, shot.height == reference.height else { return (0, "size mismatch") }
        var colour = [Double](repeating: 0, count: 3)
        var count = 0.0
        for y in stride(from: Int(0.3 * Double(reference.height)), to: Int(0.55 * Double(reference.height)), by: 6) {
            for x in stride(from: Int(0.05 * Double(reference.width)), to: Int(0.35 * Double(reference.width)), by: 6) {
                for channel in 0..<3 { colour[channel] += Double(b[(y * reference.width + x) * 4 + channel]) }
                count += 1
            }
        }
        colour = colour.map { $0 / count }
        guard let bright = colour.indices.max(by: { colour[$0] < colour[$1] }), colour[bright] > 40 else { return (0, "no picture colour") }
        var samples: [[Double]] = []
        for band in bands {
            let x0 = Int(band.minX * Double(shot.width)), x1 = Int(band.maxX * Double(shot.width))
            let y0 = Int(band.minY * Double(shot.height)), y1 = Int(band.maxY * Double(shot.height))
            for y in stride(from: y0, to: y1, by: 3) {
                for x in stride(from: x0, to: x1, by: 3) {
                    let offset = (y * shot.width + x) * 4
                    samples.append((0..<3).map { Double(a[offset + $0]) })
                }
            }
        }
        guard !samples.isEmpty else { return (0, "no samples") }
        let ratios = samples.map { $0[bright] / colour[bright] }.sorted()
        let factor = ratios[ratios.count / 2]
        let matching = samples.filter { sample in (0..<3).allSatisfy { abs(sample[$0] - colour[$0] * factor) <= 14 } }.count
        let fraction = Double(matching) / Double(samples.count)
        return (fraction, String(format: "%d samples, picture %@, factor %.3f, %.4f match the picture",
                                 samples.count, colour.map { String(Int($0)) }.joined(separator: ","), factor, fraction))
    }

    private func rgba(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { storage in
            let context = CGContext(
                data: storage.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    private struct GuideState: Equatable {
        var raw: String
        private func field(_ name: String) -> String {
            raw.split(separator: " ").first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) } ?? ""
        }
        var list: String { field("list") }
        var offset: String { field("offset") }
        var rows: String { field("rows") }
        var opacity: String { field("opacity") }
    }

    private func guideState(in app: XCUIApplication) -> GuideState {
        let probe = app.staticTexts["glass-pages-guide"]
        return GuideState(raw: probe.exists ? probe.value as? String ?? "" : "missing")
    }

    /// Back on the guide: the same list object (not rebuilt), offset and rows, drawn again, focus on the heading, the picture
    /// still playing (no new load or stop).
    private func assertGuideRestored(to before: GuideState, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.buttons[heading].waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
        assertFocus(heading, in: app, file: file, line: line)
        let drawn = NSPredicate { _, _ in self.guideState(in: app).opacity == "1.00" }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: drawn, object: nil)], timeout: 10), .completed,
                       guideState(in: app).raw, file: file, line: line)
        let after = guideState(in: app)
        XCTAssertFalse(before.list.isEmpty || before.list == "none", before.raw, file: file, line: line)
        XCTAssertEqual(after.list, before.list, "The guide list was rebuilt", file: file, line: line)
        XCTAssertEqual(after.offset, before.offset, "The guide moved", file: file, line: line)
        XCTAssertEqual(after.rows, before.rows, file: file, line: line)
        XCTAssertTrue(app.buttons["live-tv-channel-channels-1"].exists, app.debugDescription, file: file, line: line)
        XCTAssertTrue(app.buttons[railLiveTV].exists, "The app menu did not come back", file: file, line: line)
        XCTAssertEqual(app.staticTexts["multiview-fixture-navigation"].label, "Navigation visible", file: file, line: line)
        assertMetrics(playing, in: app, file: file, line: line)
    }

    private func assertMetrics(_ expected: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let metrics = app.staticTexts["multiview-fixture-metrics"]
        let matches = NSPredicate { _, _ in metrics.exists && metrics.label == expected }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: matches, object: nil)], timeout: 10), .completed,
                       "Metrics: \(metrics.exists ? metrics.label : "missing"), expected \(expected)", file: file, line: line)
    }

    // MARK: Focus

    private func focused(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
    }

    private func assertFocus(_ identifier: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let target = app.buttons[identifier]
        let matches = NSPredicate { _, _ in target.exists && target.hasFocus }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: matches, object: nil)], timeout: 10), .completed,
                       "Expected focus on \(identifier); focused: \(focused(in: app).debugDescription)", file: file, line: line)
    }

    /// Moves native focus onto `target` with directional presses toward its frame.
    private func moveFocus(to target: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        guard target.waitForExistence(timeout: 10) else {
            XCTFail("Missing \(target). \(app.debugDescription)", file: file, line: line)
            return
        }
        var lastFrame: CGRect?
        for _ in 0..<20 {
            if target.hasFocus || target.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists {
                return
            }
            let current = focused(in: app)
            guard current.exists else {
                XCUIRemote.shared.press(.down)
                continue
            }
            let from = current.frame, to = target.frame
            // A vertical press that did not move focus (nothing above or below in that column) is followed by a sideways one.
            let blockedVertically = from == lastFrame
            lastFrame = from
            if !blockedVertically, to.minY >= from.maxY - 1 { XCUIRemote.shared.press(.down) }
            else if !blockedVertically, to.maxY <= from.minY + 1 { XCUIRemote.shared.press(.up) }
            else { XCUIRemote.shared.press(to.midX > from.midX ? .right : .left) }
        }
        XCTFail("Focus cannot reach \(target); focused: \(focused(in: app).debugDescription)", file: file, line: line)
    }

    private func timingEntries(_ timing: XCUIElement) -> [String] {
        guard timing.exists, let value = timing.value as? String, !value.isEmpty, value != "glass-pages-timing" else { return [] }
        return value.split(separator: ";").map(String.init)
    }

    @discardableResult
    private func capture(_ name: String, in app: XCUIApplication) -> UIImage {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        return screenshot.image
    }
}

import UIKit
import XCTest

/// The guide's soft scroll edges on the production-wired Live TV screen (`PlozzFocusHost`
/// `--live-root-fixture --visual-focus-fixture --live-root-pinned-guide`). Pixels, not view state: the screen is
/// screenshotted at Now, paged forward and at the end of the guide's data, and each edge's presence is read from how
/// much the programme rows still stand out from the background at that edge.
@MainActor
final class GuideSoftEdgeRemoteTests: XCTestCase {
    /// One screenshot as a luminance plane (0...255), addressed in points.
    private struct Shot {
        let name: String
        let width: Int
        let height: Int
        let scale: CGFloat
        let lum: [UInt8]

        init?(name: String, _ screenshot: XCUIScreenshot, pointWidth: CGFloat) {
            guard let image = screenshot.image.cgImage else { return nil }
            let w = image.width, h = image.height
            var rgba = [UInt8](repeating: 0, count: w * h * 4)
            rgba.withUnsafeMutableBytes { storage in
                let context = CGContext(
                    data: storage.baseAddress, width: w, height: h, bitsPerComponent: 8,
                    bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            var plane = [UInt8](repeating: 0, count: w * h)
            for i in 0..<(w * h) {
                plane[i] = UInt8((Int(rgba[i * 4]) * 299 + Int(rgba[i * 4 + 1]) * 587 + Int(rgba[i * 4 + 2]) * 114) / 1000)
            }
            self.name = name
            width = w
            height = h
            scale = CGFloat(w) / pointWidth
            lum = plane
        }

        /// Mean luminance of the box (points).
        func mean(x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>) -> Double {
            let x0 = max(0, Int(x.lowerBound * scale)), x1 = min(width, max(x0 + 1, Int(x.upperBound * scale)))
            let y0 = max(0, Int(y.lowerBound * scale)), y1 = min(height, max(y0 + 1, Int(y.upperBound * scale)))
            var sum = 0
            for row in y0..<y1 { for column in x0..<x1 { sum += Int(lum[row * width + column]) } }
            return Double(sum) / Double((x1 - x0) * (y1 - y0))
        }

        func maximum(x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>) -> Int {
            let x0 = max(0, Int(x.lowerBound * scale)), x1 = min(width, max(x0 + 1, Int(x.upperBound * scale)))
            let y0 = max(0, Int(y.lowerBound * scale)), y1 = min(height, max(y0 + 1, Int(y.upperBound * scale)))
            var best = 0
            for row in y0..<y1 { for column in x0..<x1 { best = max(best, Int(lum[row * width + column])) } }
            return best
        }

        /// Mean absolute difference of two shots over a box, 0...1.
        func difference(_ other: Shot, x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>) -> Double {
            let x0 = Int(x.lowerBound * scale), x1 = Int(x.upperBound * scale)
            let y0 = Int(y.lowerBound * scale), y1 = Int(y.upperBound * scale)
            var sum = 0
            for row in y0..<y1 {
                for column in x0..<x1 { sum += abs(Int(lum[row * width + column]) - Int(other.lum[row * width + column])) }
            }
            return Double(sum) / Double((x1 - x0) * (y1 - y0) * 255)
        }
    }

    private struct Geometry {
        var rows: ClosedRange<CGFloat>      // the three unfocused programme rows
        var background: ClosedRange<CGFloat> // empty screen just under the rows
        var plates: ClosedRange<CGFloat>    // x of the channel plates
        var plateBand: ClosedRange<CGFloat>
        var ruler: ClosedRange<CGFloat>
        /// Backdrop beside the timeline at the rows' own height, on each side: the glass background darkens steadily
        /// downwards, so a strip below the rows is not the backdrop the rows fade into.
        var leftBackdrop: ClosedRange<CGFloat>
        var rightBackdrop: ClosedRange<CGFloat>
        var splitX: CGFloat
    }

    /// How far the rows stand out at `x` (a thin column) from the backdrop beside the timeline at the same height,
    /// in luminance levels. A fully faded edge reads 0.
    private func contrast(_ shot: Shot, _ geometry: Geometry, x: ClosedRange<CGFloat>) -> Double {
        let backdrop = x.lowerBound > geometry.splitX ? geometry.rightBackdrop : geometry.leftBackdrop
        return shot.mean(x: x, y: geometry.rows) - shot.mean(x: backdrop, y: geometry.rows)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--live-root-fixture", "--visual-focus-fixture", "--live-root-pinned-guide"]
        app.launch()
        return app
    }

    func testSoftEdgesAppearOnlyWhereMoreGuideLies() throws {
        continueAfterFailure = true
        let app = launch()
        defer { app.terminate() }
        let plate = (1...4).map { app.buttons["live-tv-channel-channels-\($0)"] }
        XCTAssertTrue(plate[0].waitForExistence(timeout: 20))
        if app.buttons["live-tv-heading"].hasFocus { XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.8) }
        XCUIRemote.shared.press(.right) // onto the first programme
        Thread.sleep(forTimeInterval: 1.0)

        let screen = app.frame.width
        let geometry = Geometry(
            rows: (plate[1].frame.minY + 6)...(plate[3].frame.maxY - 6),
            background: (plate[3].frame.maxY + 40)...(plate[3].frame.maxY + 100),
            plates: plate[0].frame.minX...plate[0].frame.maxX,
            plateBand: plate[0].frame.minY...plate[3].frame.maxY,
            ruler: (plate[0].frame.minY - 62)...(plate[0].frame.minY - 10),
            leftBackdrop: (plate[0].frame.maxX + 2)...(plate[0].frame.maxX + 6),
            rightBackdrop: (screen - 76)...(screen - 50),
            splitX: screen / 2)
        func capture(_ name: String) throws -> Shot {
            let screenshot = app.screenshot()
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            if let out = ProcessInfo.processInfo.environment["SOFTEDGE_OUT"] {
                try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: out).appendingPathComponent("\(name).png"))
            }
            return try XCTUnwrap(Shot(name: name, screenshot, pointWidth: screen))
        }

        let now = try capture("now")
        for _ in 1...14 { XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.35) }
        Thread.sleep(forTimeInterval: 1.0)
        let paged = try capture("paged")

        // Where the rows stop on the right, read against the empty strip beyond them (the glass background has a
        // gradient, so only the difference from that strip counts).
        // The collection's right edge: its own frame when exposed, else the screen's 80 pt margin.
        let collection = app.collectionViews.firstMatch
        let trailing = collection.exists && collection.frame.maxX > screen / 2 ? collection.frame.maxX : screen - 80
        print("SOFTEDGE collection exists=\(collection.exists) frame=\(collection.frame) trailing=\(trailing)")
        // The drawn timeline ends one cell gap (12 pt at 1080p, 7.5 pt at 4K) short of that edge, on every row.
        let drawnEnd = trailing - (screen > 2_500 ? 7.5 : 12)
        let rightEdge = (drawnEnd - 12)...(drawnEnd - 4)
        let rightInside = (drawnEnd - 110)...(drawnEnd - 100)
        func trailingIsCrisp(_ shot: Shot) -> Bool {
            contrast(shot, geometry, x: rightEdge) / contrast(shot, geometry, x: rightInside) > 0.85
        }
        // Hold Right until the guide's data runs out: the trailing edge's softness is gone (the visible extent grows
        // by the width of the ramp that disappears).
        var end = paged
        for _ in 1...90 {
            XCUIRemote.shared.press(.right, forDuration: 2.0)
            Thread.sleep(forTimeInterval: 0.6)
            end = try capture("end")
            if trailingIsCrisp(end) { break }
        }
        XCTAssertTrue(trailingIsCrisp(end), "Never reached the end of the guide's data")

        // The timeline's leading edge is sharp at Now.
        let gap = geometry.plates.upperBound + 2
        let leadingFloor = contrast(now, geometry, x: gap...(gap + 4))
        var leading = gap
        while leading < 700, contrast(now, geometry, x: leading...(leading + 1)) - leadingFloor < 6 { leading += 1 }
        XCTAssertLessThan(leading, 400, "Could not find the timeline's leading edge")

        /// The rows' contrast in `window`, relative to the same shot's contrast in `reference` (fully inside the
        /// timeline, beyond any ramp), so the background gradient cancels.
        func ratio(_ shot: Shot, _ window: ClosedRange<CGFloat>, against reference: ClosedRange<CGFloat>) -> Double {
            contrast(shot, geometry, x: window) / contrast(shot, geometry, x: reference)
        }
        let leftEdge = (leading + 4)...(leading + 12)
        let leftInside = (leading + 100)...(leading + 110)

        // Left: none at Now (compared with the cell just inside it), present once paged and at the end.
        XCTAssertGreaterThan(ratio(now, (leading + 14)...(leading + 22), against: (leading + 30)...(leading + 40)), 0.5, "left edge must be crisp at Now")
        XCTAssertLessThan(ratio(paged, leftEdge, against: leftInside), 0.35, "left edge must fade once paged")
        XCTAssertLessThan(ratio(end, leftEdge, against: leftInside), 0.35, "left edge must fade at the end")
        // Right: present at Now and paged, gone at the end.
        XCTAssertLessThan(ratio(now, rightEdge, against: rightInside), 0.35, "right edge must fade at Now")
        XCTAssertLessThan(ratio(paged, rightEdge, against: rightInside), 0.35, "right edge must fade while paged")
        XCTAssertGreaterThan(ratio(end, rightEdge, against: rightInside), 0.85, "right edge must be crisp at the end of the data")
        // The ramp is ~48 pt: fully opaque again beyond it.
        XCTAssertGreaterThan(ratio(paged, (leading + 56)...(leading + 66), against: leftInside), 0.85)
        XCTAssertGreaterThan(ratio(now, (drawnEnd - 66)...(drawnEnd - 56), against: rightInside), 0.85)

        // The focused cell is never faded: row 1's cell (white, focused) spans the window once paged (at Now the focused
        // cell depends on the clock), so the ramps that soften rows 2-4 beside it must leave it fully drawn at both ends.
        let focusedRow = (plate[0].frame.minY + 10)...(plate[0].frame.maxY - 10)
        func focusedContrast(_ shot: Shot, _ window: ClosedRange<CGFloat>, left: Bool) -> Double {
            let backdrop = left ? geometry.leftBackdrop : geometry.rightBackdrop
            return shot.mean(x: window, y: focusedRow) - shot.mean(x: backdrop, y: focusedRow)
        }
        for (shot, name) in [(paged, "when paged")] {
            let inside = focusedContrast(shot, (leading + 100)...(leading + 110), left: true)
            XCTAssertGreaterThan(inside, 120, "the focused cell spans the window \(name)")
            XCTAssertGreaterThan(focusedContrast(shot, leftEdge, left: true) / inside, 0.9,
                                 "the focused cell is not faded at the leading edge \(name)")
            XCTAssertGreaterThan(focusedContrast(shot, rightEdge, left: false) / inside, 0.9,
                                 "the focused cell is not faded at the trailing edge \(name)")
        }

        // The channel plates are never faded: their column does not change between the three states.
        let plateColumns = (geometry.plates.lowerBound - 10)...(geometry.plates.upperBound + 4)
        XCTAssertLessThan(now.difference(paged, x: plateColumns, y: geometry.plateBand), 0.01, "plates changed when paging")
        XCTAssertLessThan(now.difference(end, x: plateColumns, y: geometry.plateBand), 0.01, "plates changed at the end")

        // Ruler: the day capsule (pinned at the leading edge once paged) stays crisp inside the ramp, and the
        // ruler's first label at Now is not softened.
        XCTAssertGreaterThan(paged.maximum(x: (leading + 4)...(leading + 40), y: geometry.ruler), 200,
                             "the pinned day capsule must stay crisp")
        XCTAssertGreaterThan(now.maximum(x: leading...(leading + 48), y: geometry.ruler), 150,
                             "the ruler's first label must be crisp at Now")
        print("SOFTEDGE leading=\(leading) trailing=\(trailing) "
              + "now[L=\(ratio(now, (leading + 14)...(leading + 22), against: (leading + 30)...(leading + 40))) R=\(ratio(now, rightEdge, against: rightInside))] "
              + "paged[L=\(ratio(paged, leftEdge, against: leftInside)) R=\(ratio(paged, rightEdge, against: rightInside))] "
              + "end[L=\(ratio(end, leftEdge, against: leftInside)) R=\(ratio(end, rightEdge, against: rightInside))] "
              + "plates paged=\(now.difference(paged, x: plateColumns, y: geometry.plateBand)) end=\(now.difference(end, x: plateColumns, y: geometry.plateBand))")
    }

    /// Frame pacing of horizontal page moves on the production-wired screen, for an A/B of the soft edges. The
    /// fixture's own recorder writes per-frame samples (and every page-forward / page-back crosses the edge flags).
    /// Skipped unless PLOZZ_GUIDE_PROFILE_DIR names an empty directory.
    func testHorizontalPageMoveFramePacing() throws {
        guard let path = ProcessInfo.processInfo.environment["PLOZZ_GUIDE_PROFILE_DIR"] else {
            throw XCTSkip("Set PLOZZ_GUIDE_PROFILE_DIR to an empty capture directory to run this diagnostic")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--live-root-fixture", "--visual-focus-fixture", "--live-root-pinned-guide"]
        app.launchEnvironment["PLOZZ_GUIDE_PROFILE_DIR"] = path
        app.launchEnvironment["PLOZZ_GUIDE_PROFILE_TRACE"] = "0"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["live-tv-channel-channels-1"].waitForExistence(timeout: 20))
        if app.buttons["live-tv-heading"].hasFocus { XCUIRemote.shared.press(.down); Thread.sleep(forTimeInterval: 0.8) }
        XCUIRemote.shared.press(.right)
        Thread.sleep(forTimeInterval: 1.0)
        // Out through twelve pages (Now -> paged flips the left edge), and back to Now (flips it again).
        for _ in 0..<12 { XCUIRemote.shared.press(.right); Thread.sleep(forTimeInterval: 0.45) }
        for _ in 0..<12 { XCUIRemote.shared.press(.left); Thread.sleep(forTimeInterval: 0.45) }
        try "1".write(to: directory.appendingPathComponent("checkpoint-request"), atomically: true, encoding: .utf8)
        let url = directory.appendingPathComponent("app-1.tsv")
        let deadline = Date().addingTimeInterval(8)
        while !FileManager.default.fileExists(atPath: url.path), Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "The fixture recorder wrote no samples")
    }
}

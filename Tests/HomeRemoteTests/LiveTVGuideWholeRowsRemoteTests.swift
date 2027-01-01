import UIKit
import XCTest

/// J4: the guide shows whole rows only, top and bottom, on the production-wired screen with the glass sheet up (a picture
/// plays under it: `--live-root-guide-sheet`). Frames: every plate the list shows lies wholly inside the list's clip.
/// Pixels: the strip between the ruler and the first row, and the strip between the last row and the sheet's bottom edge,
/// hold only sheet glass: no cell fill, not even a sliver a few points tall.
@MainActor
final class LiveTVGuideWholeRowsRemoteTests: XCTestCase {
    private var app: XCUIApplication!
    private var log: [String] = []

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
        log = []
    }

    override func tearDown() {
        let attachment = XCTAttachment(string: log.joined(separator: "\n"))
        attachment.name = "whole-rows-log"
        attachment.lifetime = .keepAlways
        add(attachment)
        app?.terminate()
        app = nil
        super.tearDown()
    }

    private func plate(_ row: Int) -> XCUIElement { app.buttons["live-tv-channel-channels-\(row)"] }

    private func launch() {
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--live-root-fixture", "--visual-focus-fixture", "--live-root-pinned-guide",
                               "--live-root-heading-nav"]
        app.launch()
        XCTAssertTrue(plate(1).waitForExistence(timeout: 40), app.debugDescription)
        // The glass sheet is up once a picture plays under the guide: Watch, then Back to the guide (preview after watching).
        let watch = app.buttons["live-tv-info-watch"]
        if plate(1).hasFocus { XCUIRemote.shared.press(.up); settle() }
        for _ in 0..<3 where !watch.hasFocus { XCUIRemote.shared.press(.right); settle(0.6) }
        XCTAssertTrue(watch.hasFocus, "Watch is focused")
        XCUIRemote.shared.press(.select)
        settle(4)
        XCUIRemote.shared.press(.menu)
        settle(3)
        // Back in the guide on whatever row focus returned to: up to the first plate (a held press ends at the top).
        XCUIRemote.shared.press(.up, forDuration: 4)
        settle()
        if !plate(1).hasFocus && !app.buttons["live-tv-heading"].hasFocus && !watch.hasFocus { XCUIRemote.shared.press(.up); settle() }
        if app.buttons["live-tv-heading"].hasFocus || watch.hasFocus { XCUIRemote.shared.press(.down); settle() }
    }

    private func settle(_ seconds: TimeInterval = 1.2) { Thread.sleep(forTimeInterval: seconds) }

    private struct Shot {
        let width: Int
        let height: Int
        let scale: CGFloat
        let lum: [UInt8]

        init?(_ screenshot: XCUIScreenshot, pointWidth: CGFloat) {
            guard let image = screenshot.image.cgImage else { return nil }
            let w = image.width, h = image.height
            var rgba = [UInt8](repeating: 0, count: w * h * 4)
            rgba.withUnsafeMutableBytes { storage in
                let context = CGContext(
                    data: storage.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            var plane = [UInt8](repeating: 0, count: w * h)
            for i in 0..<(w * h) {
                plane[i] = UInt8((Int(rgba[i * 4]) * 299 + Int(rgba[i * 4 + 1]) * 587 + Int(rgba[i * 4 + 2]) * 114) / 1000)
            }
            width = w
            height = h
            scale = CGFloat(w) / pointWidth
            lum = plane
        }

        /// Mean luminance of one pixel row over the x range (points).
        func rowMean(pixelRow: Int, x: ClosedRange<CGFloat>) -> Double {
            let x0 = max(0, Int(x.lowerBound * scale)), x1 = min(width, max(x0 + 1, Int(x.upperBound * scale)))
            guard pixelRow >= 0, pixelRow < height else { return 0 }
            var sum = 0
            for column in x0..<x1 { sum += Int(lum[pixelRow * width + column]) }
            return Double(sum) / Double(x1 - x0)
        }

        /// The most any pixel row in the band (points) differs, over `x`, from the same row over `reference`.
        func cellFill(y: ClosedRange<CGFloat>, x: ClosedRange<CGFloat>, reference: ClosedRange<CGFloat>) -> Double {
            let y0 = Int((y.lowerBound * scale).rounded(.up)), y1 = Int((y.upperBound * scale).rounded(.down))
            guard y1 > y0 else { return 0 }
            return (y0..<y1).map { abs(rowMean(pixelRow: $0, x: x) - rowMean(pixelRow: $0, x: reference)) }.max() ?? 0
        }
    }

    /// Asserts whole rows now. `label` names the state in the failures.
    private func assertWholeRows(_ label: String) throws {
        let collection = app.collectionViews.firstMatch
        XCTAssertTrue(collection.exists, "\(label): no list")
        let clip = collection.frame
        var shown: [(row: Int, frame: CGRect)] = []
        for row in 1...24 {
            let element = plate(row)
            guard element.exists else { continue }
            let frame = element.frame
            if frame.intersection(clip).height > 0.5 { shown.append((row, frame)) }
        }
        XCTAssertFalse(shown.isEmpty, "\(label): no rows shown")
        log.append("\(label): clip y \(clip.minY)–\(clip.maxY); rows " + shown.map {
            "\($0.row)[\($0.frame.minY)–\($0.frame.maxY)]" }.joined(separator: " "))
        for entry in shown {
            XCTAssertGreaterThanOrEqual(entry.frame.minY, clip.minY - 0.5, "\(label): row \(entry.row) is cut at the top")
            XCTAssertLessThanOrEqual(entry.frame.maxY, clip.maxY + 0.5, "\(label): row \(entry.row) is cut at the bottom")
        }

        // Pixels. The strips between the rows' ends and the clip's edges hold only glass: compare them with the sheet's
        // own padding to the left of the plates, at the same height.
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = label
        attachment.lifetime = .keepAlways
        add(attachment)
        if let out = ProcessInfo.processInfo.environment["WHOLEROWS_OUT"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: out).appendingPathComponent("\(label).png"))
        }
        let width = app.frame.width
        let shot = try XCTUnwrap(Shot(screenshot, pointWidth: width))
        let first = try XCTUnwrap(shown.first), last = try XCTUnwrap(shown.last)
        let plateFrame = plate(first.row).frame
        let timeline: ClosedRange<CGFloat> = (plateFrame.maxX + 40)...(plateFrame.maxX + 400)
        let pad: ClosedRange<CGFloat> = (plateFrame.minX - 18)...(plateFrame.minX - 6)
        // Above the first row: from the clip's top to the first row's top (the list's lead-in), but only the part the
        // ruler does not own: the ruler sits above the clip.
        func band(_ low: CGFloat, _ high: CGFloat) -> Double {
            high > low ? shot.cellFill(y: low...high, x: timeline, reference: pad) : 0
        }
        let aboveFill = band(clip.minY + 0.5, first.frame.minY - 0.5)
        let belowFill = band(last.frame.maxY + 0.5, clip.maxY - 0.5)
        log.append("\(label): fill above=\(aboveFill) below=\(belowFill)")
        XCTAssertLessThan(aboveFill, 6, "\(label): a sliver of a row shows above the first row")
        XCTAssertLessThan(belowFill, 6, "\(label): a sliver of a row shows below the last row")
    }

    func testOnlyWholeRowsShowAtLaunchAndAfterEveryMove() throws {
        launch()
        try assertWholeRows("launch")
        for step in 1...10 {
            XCUIRemote.shared.press(.down)
            settle()
            try assertWholeRows("down-\(step)")
        }
        XCUIRemote.shared.press(.down, forDuration: 1.5)
        settle()
        try assertWholeRows("held-down")
        XCUIRemote.shared.press(.down, forDuration: 6)
        settle()
        try assertWholeRows("end")
        XCUIRemote.shared.press(.up, forDuration: 6)
        settle()
        try assertWholeRows("top")
        for step in 1...6 { XCUIRemote.shared.press(.right); settle(0.5); _ = step }
        try assertWholeRows("paged-right")
        XCUIRemote.shared.press(.down, forDuration: 1.5)
        settle()
        try assertWholeRows("paged-held-down")
        for _ in 1...6 { XCUIRemote.shared.press(.left); settle(0.5) }
        try assertWholeRows("paged-left")
    }
}

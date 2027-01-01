#if os(tvOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit
import XCTest
@testable import FeatureLiveTV

/// Hosted renders of the real hero, heading and right panel at both layout sizes, measured against the mockup's own DOM geometry
/// (headless Chrome, `#v=browse&r=1080|4k&q4t=1`, converted to 1920 pt space). The renders are written to
/// `$PLOZZ_LIVETV_SNAPSHOT_DIR` (default: the temporary directory) with the comparison table.
@MainActor
final class LiveTVGlassScreenHostedTests: XCTestCase {
    private let canvas = CGSize(width: 1_920, height: 1_080)
    private let tolerance: CGFloat = 4
    private var table: [String] = []

    override func tearDown() async throws {
        LiveTVGlassLayout.override = nil
        try await super.tearDown()
    }

    // MARK: Mockup geometry (1920 pt space)

    private struct Mockup {
        var titleCenterY: CGFloat
        var watchY, watchHeight: CGFloat
        var panelX, panelWidth: CGFloat
    }

    /// From the mockup's DOM: `.atitle`, the first `.abtn.pill`, `.lg.panel`. The hero is upper left (`data-hp=left`): its text and
    /// its buttons start on the column of the Smart Guide's name, which the guide's time row places
    /// (`PrototypeGlassHeading.captionX`), so the columns are checked against that rather than the mockup's own margins.
    /// The hero is bottom-anchored on its block (`heroBlockBottom`), which Plozz raises `menuRowClearance` above the mockup's `hb` (a
    /// 4K point is 0.75 of a 1080p one) with the guide left where it was, so the Watch pill sits that much higher than the mockup's.
    private static let mockup1080 = Mockup(
        titleCenterY: 101.31 + 57.19 / 2, watchY: 270 - LiveTVGlassLayout.menuRowClearance, watchHeight: 60, panelX: 1280,
        panelWidth: 600)
    private static let mockup4K = Mockup(
        titleCenterY: 93.61 + 51.14 / 2,
        watchY: 243 + LiveTVGlassLayout.uhdBlockDrop - LiveTVGlassLayout.menuRowClearance * LiveTVGlassLayout.uhdScale,
        watchHeight: 54, panelX: 1320, panelWidth: 570)

    // MARK: Fixtures

    private func hostedHero(
        _ glass: LiveTVGlassLayout, withProgram: Bool = true, playing: Bool = false, glassBacking: Bool = false,
        background: Color = .black
    ) -> some View {
        let layout = LiveTVPreviewLayout(
            size: canvas, navigationInset: 64, hidesSidebar: true, glass: glass)
        let channel = LiveTVModel().channels[0]
        let now = Date()
        let program = withProgram ? LiveTVProgram(
            id: "p", channelID: channel.id, title: "CBC News: Toronto", subtitle: "News",
            start: now.addingTimeInterval(-600), end: now.addingTimeInterval(1_800)) : nil
        let inputs = PrototypeGlassHeroInputs(
            headingTitle: "Canada", isHeadingOpen: false, openHeading: {}, focusScope: nil,
            isPlaying: playing, now: now, isFavorite: false, toggleFavorite: {}, multiview: {}, info: {},
            glassBacking: glassBacking)
        return ZStack(alignment: .topLeading) {
            background
            PrototypeGlassHero(channel: channel, program: program, layout: layout, inputs: inputs, watch: {})
                .frame(width: layout.heroWidth, height: layout.heroHeight, alignment: layout.heroAlignment)
                .offset(x: layout.contentFrame.minX - layout.bounds.minX, y: layout.contentFrame.minY - layout.bounds.minY)
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
        .environment(\.liveTVGlassLayout, glass)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, Locale(identifier: "en_US"))
        // The glass capsule Watch rests in cannot be rendered offscreen; Reduce Transparency draws it as a flat 22% white fill.
        .environment(\.plozzReduceTransparency, true)
    }

    // MARK: Pixels

    private struct Pixels {
        let width: Int, height: Int
        let luma: [UInt8]
        let image: CGImage

        func ink(in rect: CGRect, above threshold: UInt8 = 150) -> CGRect? {
            var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
            for y in max(0, Int(rect.minY))..<min(height, Int(rect.maxY)) {
                for x in max(0, Int(rect.minX))..<min(width, Int(rect.maxX)) where luma[y * width + x] > threshold {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            return maxX < 0 ? nil : CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        }

        /// The rows holding a horizontal run of the flat capsule Watch rests in under Reduce Transparency (22% white over black) of
        /// at least `minimumRun` points: a pill, never text (white glyphs and their antialiasing are brighter or too short).
        func restingPillBounds(in rect: CGRect, minimumRun: Int = 90) -> CGRect? {
            var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
            for y in max(0, Int(rect.minY))..<min(height, Int(rect.maxY)) {
                var run = 0, runStart = 0
                for x in max(0, Int(rect.minX))...min(width - 1, Int(rect.maxX)) {
                    let value = luma[y * width + x]
                    if (45...70).contains(value) {
                        if run == 0 { runStart = x }
                        run += 1
                    } else {
                        if run >= minimumRun { minX = min(minX, runStart); maxX = max(maxX, x - 1); minY = min(minY, y); maxY = max(maxY, y) }
                        run = 0
                    }
                }
            }
            return maxX < 0 ? nil : CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        }
    }

    private func render(_ view: some View, name: String) throws -> Pixels {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        let width = image.width, height = image.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        try rgba.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var luma = [UInt8](repeating: 0, count: width * height)
        for index in 0..<(width * height) {
            let r = Int(rgba[index * 4]), g = Int(rgba[index * 4 + 1]), b = Int(rgba[index * 4 + 2])
            luma[index] = UInt8((r * 299 + g * 587 + b * 114) / 1_000)
        }
        if let data = UIImage(cgImage: image).pngData() {
            try? data.write(to: Self.outputDirectory.appendingPathComponent("\(name).png"))
        }
        return Pixels(width: width, height: height, luma: luma, image: image)
    }

    private static var outputDirectory: URL = {
        let base = ProcessInfo.processInfo.environment["PLOZZ_LIVETV_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("PlozzLiveTVRes4K")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    private func row(_ element: String, mockup: CGFloat, app: CGFloat) {
        table.append("| \(element) | \(String(format: "%.1f", mockup)) | \(String(format: "%.1f", app)) | \(String(format: "%+.1f", app - mockup)) |")
        XCTAssertEqual(app, mockup, accuracy: tolerance, element)
    }

    private func writeTable(_ name: String) {
        let text = "| element | mockup (pt) | app (pt) | Δ |\n|---|---|---|---|\n" + table.joined(separator: "\n") + "\n"
        try? text.write(to: Self.outputDirectory.appendingPathComponent("\(name).md"), atomically: true, encoding: .utf8)
        print("LIVETV-RES4K \(name)\n\(text)")
    }

    // MARK: Hero and heading

    private func checkHero(_ glass: LiveTVGlassLayout, _ mockup: Mockup, _ name: String) throws {
        LiveTVGlassLayout.override = glass
        let pixels = try render(hostedHero(glass), name: "hero-\(name)")
        let watch = try XCTUnwrap(pixels.restingPillBounds(in: CGRect(x: 0, y: 0, width: 960, height: 520)), "Watch pill")
        let column = PrototypeGlassHeading.captionX(glass)
        row("\(name) Watch pill x", mockup: column, app: watch.minX)
        row("\(name) Watch pill y", mockup: mockup.watchY, app: watch.minY)
        row("\(name) Watch pill height", mockup: mockup.watchHeight, app: watch.height)
        let title = try XCTUnwrap(pixels.ink(in: CGRect(x: 0, y: 0, width: 960, height: watch.minY - 4)), "hero title")
        row("\(name) hero text left", mockup: column, app: title.minX)
        let titleLine = try XCTUnwrap(pixels.ink(in: CGRect(x: 0, y: 0, width: 960, height: watch.minY - 4), above: 200))
        _ = titleLine
        // The Smart Guide's name sits in the guide's top-left, on the time row, below the hero's buttons.
        let centre = PrototypeGlassHeading.centerY(glass)
        let heading = try XCTUnwrap(
            pixels.ink(in: CGRect(x: 40, y: max(watch.maxY + 4, centre - 60), width: 460, height: 120)), "heading")
        row("\(name) heading name left", mockup: column, app: heading.minX)
        row("\(name) heading centre y (the time row's)", mockup: centre, app: heading.midY)
        writeTable("hero-\(name)")
        table = []
    }

    func testHeroAndHeadingMatchTheMockupAt1080p() throws {
        try checkHero(.hd1080, Self.mockup1080, "1080")
    }

    func testHeroAndHeadingMatchTheMockupAt4K() throws {
        try checkHero(.uhd4K, Self.mockup4K, "4K")
    }

    /// Mockup hero without a programme, Plozz-like over a playing picture: one line, "No guide information", over the buttons —
    /// no channel-name title and no labels — on the free shade (`.herofree`), not a panel.
    func testAHeroWithoutAGuideIsOneLineOnTheFreeShade() throws {
        for (glass, name) in [(LiveTVGlassLayout.hd1080, "1080"), (.uhd4K, "4K")] {
            LiveTVGlassLayout.override = glass
            // Over black the shade is invisible: what is drawn is the text and the Resume pill.
            let dark = try render(hostedHero(glass, withProgram: false, playing: true, glassBacking: true), name: "hero-noguide-\(name)")
            let resume = try XCTUnwrap(dark.restingPillBounds(in: CGRect(x: 0, y: 0, width: 960, height: 520)), "Resume pill")
            let text = try XCTUnwrap(dark.ink(in: CGRect(x: 0, y: 0, width: 960, height: resume.minY - 4)), "\(name) text")
            XCTAssertLessThan(text.height, glass.ui(25) * 1.3, "\(name): one 25 pt line, no 52 pt channel-name title")
            XCTAssertEqual(resume.minY - text.maxY, glass.ui(26), accuracy: glass.ui(25) * 0.5, "\(name): the line sits right over the buttons")
            // Over white the shade shows beside the text, and nothing is drawn far from it.
            let light = try render(
                hostedHero(glass, withProgram: false, playing: true, glassBacking: true, background: .white), name: "hero-noguide-shade-\(name)")
            let besideText = Int(light.luma[Int(resume.midY) * light.width + Int(resume.minX - glass.ui(20))])
            XCTAssertLessThan(besideText, 200, "\(name): the soft shade reaches past the text")
            XCTAssertEqual(Int(light.luma[40 * light.width + 40]), 255, "\(name): no panel or shade far from the text")
        }
    }

    func testHeroIsSmallerAt4KThanAt1080p() throws {
        LiveTVGlassLayout.override = .hd1080
        let hd = try XCTUnwrap(render(hostedHero(.hd1080), name: "hero-compare-1080")
            .restingPillBounds(in: CGRect(x: 0, y: 0, width: 960, height: 520)))
        LiveTVGlassLayout.override = .uhd4K
        let uhd = try XCTUnwrap(render(hostedHero(.uhd4K), name: "hero-compare-4K")
            .restingPillBounds(in: CGRect(x: 0, y: 0, width: 960, height: 520)))
        XCTAssertEqual(uhd.height / hd.height, 0.9, accuracy: 0.03)
    }

    // MARK: Guide

    /// The guide's frame, from the real layout code (the screen-aligned preview frame and the guide metrics), against the mockup's
    /// DOM rects: ruler top, first-row top, row pitch, plate and first cell.
    func testGuideGeometryMatchesTheMockupAtBothSizes() {
        // [ruler top, row 0 top, pitch, plate x, plate width, row height, first cell x] from the mockup DOM.
        let expected: [(LiveTVGlassLayout, String, [CGFloat])] = [
            (.hd1080, "1080", [358, 424, 92, 92, 204, 82, 308]),
            // 4K: the mockup's ruler and first row, lowered with the whole hero-and-guide block (`uhdBlockDrop`); the first
            // row sits 16.5 pt (22 × 0.75) lower for the time row raised to the Smart Guide heading's height.
            (.uhd4K, "4K", [322.5 + LiveTVGlassLayout.uhdBlockDrop, 387 + LiveTVGlassLayout.uhdBlockDrop, 69, 79.5, 157.5, 61.5, 244.5])]
        for (glass, name, mockup) in expected {
            LiveTVGlassLayout.override = glass
            let layout = LiveTVPreviewLayout(size: canvas, navigationInset: 64, hidesSidebar: true, glass: glass)
            let rulerTop = layout.contentFrame.minY - layout.bounds.minY + layout.heroHeight + LiveTVLayout.sectionGap
            let firstRow = rulerTop + LiveTVLayout.rulerHeight + LiveTVLayout.rulerGap + LiveTVLayout.guideLead
            let plateX = layout.contentFrame.minX - layout.bounds.minX
            row("\(name) ruler top", mockup: mockup[0], app: rulerTop)
            row("\(name) first row top", mockup: mockup[1], app: firstRow)
            row("\(name) row pitch", mockup: mockup[2], app: LiveTVLayout.rowHeight + LiveTVLayout.rowGap)
            row("\(name) plate x", mockup: mockup[3], app: plateX)
            row("\(name) plate width", mockup: mockup[4], app: LiveTVLayout.stationColumnWidth)
            row("\(name) row height", mockup: mockup[5], app: LiveTVLayout.rowHeight)
            row("\(name) first cell x", mockup: mockup[6], app: plateX + LiveTVLayout.stationColumnWidth + LiveTVLayout.columnGap)
            row("\(name) window minutes", mockup: CGFloat(glass.windowMinutes), app: LiveTVLayout.viewportSeconds(for: 1_696) / 60)
            writeTable("guide-\(name)")
            table = []
        }
    }

    // MARK: Right panel

    private func content(upcoming count: Int, description: String?) -> LiveTVGlassChannelPanelContent {
        LiveTVGlassChannelPanelContent(
            channelName: "CBC News: Toronto", logoURL: nil, numberText: "301",
            now: .init(title: "CBC News: Toronto", meta: "8m left", progress: 0.4, description: description),
            isFavorite: false, watchTitle: "Watch",
            upcoming: (0..<count).map {
                LiveTVGlassUpcomingProgram(id: "\($0)", title: "Upcoming programme \($0)", timeText: "\(7 + $0):00", startsTomorrow: $0 >= 5)
            })
    }

    private func hostedPanel(
        _ glass: LiveTVGlassLayout, content: LiveTVGlassChannelPanelContent, hasRecordings: Bool = false
    ) -> some View {
        ZStack(alignment: .topTrailing) {
            Color.black
            LiveTVGlassChannelPanel(
                content: content, canvasHeight: canvas.height, onWatch: {}, onMultiview: {}, onToggleFavorite: {},
                onChangeLogo: hasRecordings ? {} : nil, onWatchFromStart: hasRecordings ? {} : nil,
                onGuideTime: hasRecordings ? {} : nil, onClose: {})
                .padding(.trailing, glass.panelMargin)
                .padding(.top, glass.panelMargin)
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .topTrailing)
        .environment(\.liveTVGlassLayout, glass)
        .environment(\.colorScheme, .dark)
    }

    /// The panel's drawn size comes from the real layout: the mockup's 760 × 0.75 = 570 wide at 4K, 600 at 1080p, 40 / 30 pt from the edges.
    func testPanelWidthAndEdgesFollowTheMockupAtBothSizes() {
        for (glass, mockup, name) in [(LiveTVGlassLayout.hd1080, Self.mockup1080, "1080"), (.uhd4K, Self.mockup4K, "4K")] {
            let host = UIHostingController(rootView: LiveTVGlassChannelPanel(
                content: content(upcoming: 4, description: "Saturday's stories from across the city."),
                canvasHeight: canvas.height, onWatch: {}, onMultiview: {}, onToggleFavorite: {}, onClose: {})
                .environment(\.liveTVGlassLayout, glass))
            let size = host.sizeThatFits(in: CGSize(width: 1_000, height: canvas.height))
            row("\(name) panel width", mockup: mockup.panelWidth, app: size.width)
            row("\(name) panel left edge", mockup: mockup.panelX, app: canvas.width - glass.panelMargin - size.width)
            XCTAssertLessThanOrEqual(size.height, canvas.height - 2 * glass.panelMargin + 0.5, "\(name) panel fits the canvas")
            writeTable("panel-\(name)")
            table = []
        }
    }

    func testPanelRendersAtBothSizesWithoutClipping() throws {
        for (glass, name, hasRecordings) in [
            (LiveTVGlassLayout.hd1080, "1080", false), (.uhd4K, "4K", false),
            (.hd1080, "1080-recordings", true), (.uhd4K, "4K-recordings", true)
        ] {
            LiveTVGlassLayout.override = glass
            let pixels = try render(
                hostedPanel(glass, content: content(upcoming: 6, description: "A long description of the programme that wraps."),
                            hasRecordings: hasRecordings),
                name: "panel-\(name)")
            let ink = try XCTUnwrap(pixels.ink(in: CGRect(x: 0, y: 0, width: 1_920, height: 1_080), above: 120), "\(name) panel ink")
            XCTAssertGreaterThanOrEqual(ink.minX, canvas.width - glass.panelMargin - glass.panelWidth - 2, "\(name) left")
            XCTAssertLessThanOrEqual(ink.maxX, canvas.width - glass.panelMargin + 2, "\(name) right")
            XCTAssertGreaterThanOrEqual(ink.minY, glass.panelMargin - 2, "\(name) top")
            XCTAssertLessThanOrEqual(ink.maxY, canvas.height - glass.panelMargin + 2, "\(name) bottom")
        }
    }
}
#endif

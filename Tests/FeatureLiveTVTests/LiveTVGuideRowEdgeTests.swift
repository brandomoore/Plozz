#if DEBUG && os(tvOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit
import XCTest
@testable import FeatureLiveTV

/// J2: every row shows the same leading and trailing edge. Measured on the real native guide list (the collection that
/// clips the timeline), rendered to pixels: the first covered column of each row is the timeline's leading edge, and the
/// last covered column is the trailing edge, one cell gap in from the list's right edge, for every row whether a cell is
/// cut by the window, a gap, a programme starting at the window's first time, or a programme ending on the trailing edge.
@MainActor
final class LiveTVGuideRowEdgeTests: XCTestCase {
    override func setUp() { super.setUp(); LiveTVGlassLayout.override = .hd1080 }
    override func tearDown() { LiveTVGlassLayout.override = nil; super.tearDown() }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let width: CGFloat = 1_400

    /// The production list with one row. The row's timeline is paged the way the list's own timeline is.
    private struct EdgeListFixture: View {
        let programs: [LiveTVProgram]
        let start: Date
        let width: CGFloat
        let timelineOffset: CGFloat
        let paged: Bool
        let rtl: Bool
        @State private var scroll = LiveTVGuideScrollController()
        @FocusState private var focus: LiveTVBrowseFocus?

        private let channel = LiveTVChannel(
            id: "station", number: 28, name: "Test station", category: "News",
            symbol: "tv", accent: 0, source: .iptv, tagline: "")

        var body: some View {
            let timeline = LiveTVTimelineScroll(offset: timelineOffset)
            if paged {
                timeline.pageSeconds = LiveTVLayout.viewportSeconds(for: width)
                timeline.pageWidth = LiveTVLayout.timelineWidth(for: width)
            }
            let row = LiveTVGuideRow(
                channel: channel, programs: programs, start: start,
                now: start.addingTimeInterval(3_600 * 2.5), width: width,
                timeline: timeline, focus: $focus, railActive: false,
                returnTarget: nil, favorite: false, playing: false,
                toggleFavorite: {}, tune: {}, details: { _ in },
                controls: {}, top: {}, goToNow: {})
            return LiveTVNativeGuideList(
                rows: [.init(channelID: channel.id)], scrollController: scroll,
                scrolled: { _, _ in }, revision: { _ in 0 },
                timelineWidth: LiveTVLayout.timelineContentWidth(for: width),
                pinnedWidth: LiveTVLayout.stationWidth(for: width) + LiveTVLayout.columnGap,
                initialTimelineOffset: timelineOffset
            ) { _ in
                row.inPlane(.stationary).frame(maxHeight: .infinity, alignment: .top)
            } scrollingContent: { _ in
                row.inPlane(.programmes).frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(width: width, height: LiveTVLayout.rowHeight + 2 * LiveTVLayout.smallGap + LiveTVLayout.rowGap)
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        }
    }

    private func program(_ id: String, _ from: TimeInterval, _ to: TimeInterval) -> LiveTVProgram {
        LiveTVProgram(
            id: id, channelID: "station", title: id, subtitle: "",
            start: start.addingTimeInterval(from), end: start.addingTimeInterval(to))
    }

    /// Pixel alpha of the list along the middle of the row, column by column.
    private func coverage(
        _ programs: [LiveTVProgram], offset: CGFloat, paged: Bool, rtl: Bool
    ) throws -> (alpha: [UInt8], height: Int) {
        let controller = UIHostingController(rootView: EdgeListFixture(
            programs: programs, start: start, width: width, timelineOffset: offset, paged: paged, rtl: rtl))
        controller.safeAreaRegions = []
        controller.view.backgroundColor = .clear
        let height = LiveTVLayout.rowHeight + 2 * LiveTVLayout.smallGap + LiveTVLayout.rowGap
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
        window.backgroundColor = .clear
        window.rootViewController = controller
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        controller.view.layoutIfNeeded()
        // The soft edges (a ramp that fades the timeline to nothing at each end) hide where a row really stops, so measure
        // the guide's one mask with the ramps off: only the trailing inset's cut remains. The ramps have their own tests.
        let pinned = LiveTVLayout.stationWidth(for: width) + LiveTVLayout.columnGap
        let container = try XCTUnwrap(Self.edgeContainer(in: window), "the guide's edge container")
        container.apply(PrototypeGuideEdgeFade(), pinnedWidth: pinned, trailingInset: LiveTVLayout.cellGap,
                        isRTL: rtl, animated: false)
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { context in
            window.layer.render(in: context.cgContext)
        }
        let pixels = try rgba(XCTUnwrap(image.cgImage))
        let columns = Int(width)
        func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * columns + x) * 4 + 3] }
        // The row's rows of fill: find its vertical middle in a column inside the timeline.
        let probe = Int(LiveTVLayout.stationWidth(for: width)) + 40
        let filled = (0..<Int(height)).filter { alpha(probe, $0) >= 4 }
        let middle = ((filled.first ?? 0) + (filled.last ?? 0)) / 2
        return ((0..<columns).map { alpha($0, middle) }, Int(height))
    }

    private static func edgeContainer(in view: UIView) -> GuideEdgeFadeContainer? {
        if let container = view as? GuideEdgeFadeContainer { return container }
        for child in view.subviews { if let found = edgeContainer(in: child) { return found } }
        return nil
    }

    private func rgba(_ image: CGImage) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }

    func testEveryRowHasTheSameLeadingAndTrailingEdgeAtEveryPosition() throws {
        for layout in [LiveTVGlassLayout.hd1080, .uhd4K] {
            LiveTVGlassLayout.override = layout
            for paged in [false, true] {
                for rtl in [false, true] {
                    try assertEveryRowIsFlush(paged: paged, rtl: rtl, layout: layout)
                }
            }
        }
    }

    private func assertEveryRowIsFlush(paged: Bool, rtl: Bool, layout: LiveTVGlassLayout) throws {
        let viewport = LiveTVLayout.viewportSeconds(for: width)
        let pinned = LiveTVLayout.stationWidth(for: width) + LiveTVLayout.columnGap
        // Left to right the station is on the left: the timeline's leading edge is at `pinned` and its trailing edge one gap in from the
        // right. Right to left the station is on the right and the directions mirror: leading at `width - pinned`, trailing at one gap.
        let gap = LiveTVLayout.cellGap
        let leading = rtl ? width - pinned : pinned
        let trailing = rtl ? gap : width - gap
        for windowStart: TimeInterval in [5_400, 12_600, 19_800] where windowStart + viewport <= LiveTVLayout.timelineSpanSeconds {
            let offset = LiveTVLayout.timelineX(windowStart, for: width)
            let ws = windowStart
            let rows: [(String, [LiveTVProgram])] = [
                // Cut by the leading edge: starts before the window and runs into it.
                ("cut", [program("cut-a", ws - 1_800, ws + 1_800), program("cut-b", ws + 1_800, ws + 5_400)]),
                // Gap at the leading edge: no listing at the window's first time.
                ("gap", [program("gap-a", ws + 1_800, ws + 5_400)]),
                // Starts exactly at the window's first time.
                ("starts-at-edge", [program("edge-a", ws, ws + 3_600), program("edge-b", ws + 3_600, ws + 7_200)]),
                // Ends exactly at the trailing edge.
                ("ends-at-trailing", [program("end-a", ws - 3_600, ws + 3_600), program("end-b", ws + 3_600, ws + viewport)]),
                // A gap that runs past the trailing edge after a programme that ends before it.
                ("gap-to-trailing", [program("trail-a", ws - 7_200, ws - 1_800)]),
            ]
            for (name, programs) in rows {
                let measured = try coverage(programs, offset: offset, paged: paged, rtl: rtl)
                // The timeline's columns: right of the station (LTR) or left of it (RTL).
                let timeline = rtl ? Array(0..<Int(width - pinned)) : Array(Int(pinned)..<Int(width))
                let columns = timeline.filter { measured.alpha[$0] >= 4 }
                let first = try XCTUnwrap(columns.first, "\(name): nothing drawn")
                let last = try XCTUnwrap(columns.last, "\(name): nothing drawn")
                let label = "\(Int(layout.rowHeight)) pt rows, paged \(paged), rtl \(rtl), \(name) at \(ws)"
                let near = rtl ? CGFloat(last + 1) : CGFloat(first)
                let far = rtl ? CGFloat(first) : CGFloat(last + 1)
                XCTAssertEqual(near, leading, accuracy: 1, "\(label): leading edge")
                XCTAssertEqual(far, trailing, accuracy: 1, "\(label): trailing edge")
            }
        }
    }
}
#endif

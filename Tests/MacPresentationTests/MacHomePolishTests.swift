import AppKit
import CoreModels
import SwiftUI
import XCTest
@testable import AppShellMac

final class MacHomePolishTests: XCTestCase {
    func testHeroUsesOnlyMatchingSeriesCopyAndKeepsEpisodeDetailsDistinct() {
        var series = MediaItem(id: "show", title: "Ocean currents", kind: .series).taggingSource("first")
        series.taglines = ["  "]
        series.overview = "A voyage through [the Pacific](https://example.invalid)."
        var episode = MediaItem(id: "episode", title: "Hidden coves", kind: .episode).taggingSource("first")
        episode.seriesID = series.id
        episode.parentTitle = series.title
        episode.seriesSynopsis = MediaSeriesSynopsis(series: series)
        episode.overview = "The crew arrives."
        episode.logoURL = URL(string: "https://example.invalid/logo")
        let home = MacHeroCopy(item: episode, detail: false, spoilers: .default)
        XCTAssertEqual(home.title, "Ocean currents")
        XCTAssertEqual(home.summary, "A voyage through the Pacific.")
        let detail = MacHeroCopy(item: episode, detail: true, spoilers: .default)
        XCTAssertEqual(detail.title, "Hidden coves")
        XCTAssertEqual(detail.summary, "The crew arrives.")
        let protected = MacHeroCopy(item: episode, detail: true, spoilers: .init(isEnabled: true))
        XCTAssertEqual(protected.title, "Ocean currents")
        XCTAssertNil(protected.summary)
        XCTAssertNil(protected.logoURL)
        episode.seriesSynopsis = MediaSeriesSynopsis(series: series.taggingSource("second"))
        XCTAssertNil(MacHeroCopy(item: episode, detail: false, spoilers: .default).summary)
    }

    func testPagingReturnsFromAnOverlappingLastPageAndStopsAtBothEnds() {
        let posters = MacRailLayout(width: 1307 - 56, preferredWidth: 170, scale: 1)
        XCTAssertEqual(posters.count, 6)
        XCTAssertEqual(6 * posters.cardWidth + 5 * posters.spacing, 1251, accuracy: 0.01)
        func page(_ first: Int) -> MacRailPaging {
            MacRailPaging(first: first, total: 8, count: 3)
        }
        let first = page(0)
        XCTAssertNil(first.previous)
        XCTAssertEqual(first.next, 3)
        let middle = page(3)
        XCTAssertEqual(middle.previous, 0)
        XCTAssertEqual(middle.next, 5)
        let last = page(5)
        XCTAssertNil(last.next)
        XCTAssertEqual(last.previous, 3)
        let short = MacRailPaging(first: 0, total: 2, count: 3)
        XCTAssertNil(short.previous)
        XCTAssertNil(short.next)
    }

    @MainActor
    func testRailChevronsOnlyDrawWhenTheRowIsHovered() throws {
        for forward in [true, false] {
            func ink(hovered: Bool) throws -> Int {
                let arrow = MacRailArrow(forward: forward, heading: Text("Movies"), rowHovered: hovered) {}
                    .environment(\.themePalette, .dark)
                    .background(.black)
                let image = NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: arrow).cgImage))
                return (0..<image.pixelsWide).reduce(0) { total, x in
                    total + (0..<image.pixelsHigh).filter { y in
                        (image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0) > 0.3
                    }.count
                }
            }
            XCTAssertEqual(try ink(hovered: false), 0)
            XCTAssertGreaterThan(try ink(hovered: true), 10)
        }
    }

    @MainActor
    func testRightToLeftPagingAndResizeKeepWholeCardsWithReducedMotion() async throws {
        let host = NSHostingView(rootView: MacCardRail(title: Text("Movies"), customTitle: nil) { width in
            ForEach(0..<11, id: \.self) { index in
                (index == 4 ? Color.green : Color.red).frame(width: width, height: 80)
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .environment(\._accessibilityReduceMotion, true)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.white))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 760, height: 116))
        defer { window.close() }
        window.contentView = host
        window.orderBack(nil)
        func verifyLeadingCard(_ green: Bool, width: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            var pixels: [Int] = []
            repeat {
                await Task.yield()
                let image = try renderedShelf(host)
                let scale = image.pixelsWide / width
                pixels = try (0..<width).filter { x in
                    let pixel = try XCTUnwrap(image.colorAt(x: x * scale, y: 66 * scale)?.usingColorSpace(.sRGB))
                    return green ? pixel.greenComponent > pixel.redComponent + 0.3 : pixel.redComponent > pixel.greenComponent + 0.3
                }
                if pixels.last == width - 29, !green || pixels.count == (width - 40) / 4 - 16 { return }
                try await Task.sleep(for: .milliseconds(15))
            } while ContinuousClock.now < deadline
            XCTFail("Expected green=\(green) at \(width): \(Array(IndexSet(pixels).rangeView))")
        }
        try await verifyLeadingCard(false, width: 760)
        try click(window, at: .init(x: 14, y: 40))
        try await verifyLeadingCard(true, width: 760)
        window.setContentSize(.init(width: 840, height: 116))
        try await verifyLeadingCard(true, width: 840)
        try click(window, at: .init(x: 826, y: 40))
        try await verifyLeadingCard(false, width: 840)
    }

    @MainActor
    func testMixedContinueWatchingCardsKeepBothGuttersWhilePaging() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        let items = (0..<8).map { index in
            var item = MediaItem(id: "\(index)", title: "Film \(index)", kind: index == 1 ? .episode : .movie)
            if index == 1 {
                item.parentTitle = "Ocean currents"
                item.title = "A very long episode title that cannot fit on one line"
                item.seasonNumber = 1
                item.episodeNumber = 3
            } else if index == 0 {
                item.runtime = 3600
                item.resumePosition = 1200
            }
            return item
        }
        var opened: [String] = []
        let rail = MacContinueWatchingRail(title: Text("Continue Watching"), items: items, style: .thumbnail,
                                          details: .progressOnly, action: .openDetails) { opened.append($0.id) }
        let host = NSHostingView(rootView: rail.environment(session)
            .environment(\.colorScheme, .dark).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(red: 0, green: 0, blue: 1)))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 904, height: 310))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        // Sample the actual artwork placeholders, not the frames proposed by the rail.
        func surface(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> Bool {
            let scale = image.pixelsWide / 904
            let pixel = try XCTUnwrap(image.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB))
            return pixel.redComponent > 0.03 || pixel.blueComponent < 0.97
        }
        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = scrollView(in: child) { return scroll }
            }
            return nil
        }
        func capture(at offset: CGFloat? = nil) async throws -> NSBitmapImageRep {
            let deadline = ContinuousClock.now + .seconds(5)
            while true {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let observed = scrollView(in: host)?.contentView.bounds.minX
                if let x = observed, abs(x - (offset ?? x)) < 0.25 {
                    let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: image)
                    if try surface(image, 53, 62) && !surface(image, 308, 62) { return image }
                }
                guard ContinuousClock.now < deadline else {
                    XCTFail("Rail did not settle: expected \(String(describing: offset)), observed \(String(describing: observed))")
                    throw AppError.invalidResponse
                }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        let image = try await capture()
        let clip = try XCTUnwrap(scrollView(in: host)).contentView
        let initialX = clip.bounds.minX
        let runs = IndexSet(try (0..<904).filter { try surface(image, $0, 62) })
        XCTAssertEqual(Array(runs.rangeView), [28..<300, 316..<588, 604..<876])
        XCTAssertFalse(try surface(image, 0, 62))
        var artworkBounds: [Range<Int>] = []
        for x in [72, 360, 648] {
            let pixels = IndexSet(try (25..<220).filter { try surface(image, x, $0) })
            let artwork = try XCTUnwrap(pixels.rangeView.first)
            artworkBounds.append(artwork)
            XCTAssertEqual(artwork.count, 153)
            // The second caption line is part of the button even when there's no episode title.
            try click(window, at: .init(x: CGFloat(x), y: host.bounds.height - CGFloat(artwork.upperBound + 38)))
        }
        XCTAssertEqual(Set(artworkBounds).count, 1)
        XCTAssertEqual(opened, ["0", "1", "2"])
        let midY = clip.convert(clip.bounds, to: nil).midY
        try click(window, at: .init(x: host.bounds.width - 14, y: midY))
        let nextX = initialX + 3 * (272 + 16)
        let next = try await capture(at: nextX)
        XCTAssertEqual(clip.bounds.minX, nextX, accuracy: 1)
        XCTAssertEqual(IndexSet(try (0..<904).filter { try surface(next, $0, 62) }), runs)
        try click(window, at: .init(x: 72, y: host.bounds.height - 62))
        XCTAssertEqual(opened.last, "3")
        try click(window, at: .init(x: 14, y: midY))
        let previous = try await capture(at: initialX)
        XCTAssertEqual(clip.bounds.minX, initialX, accuracy: 1)
        let restored = IndexSet(try (0..<904).filter { try surface(previous, $0, 62) })
        XCTAssertEqual(restored, runs)
        try click(window, at: .init(x: 72, y: host.bounds.height - 62))
        XCTAssertEqual(opened, ["0", "1", "2", "3", "0"])
    }
}

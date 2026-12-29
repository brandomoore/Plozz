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
        XCTAssertTrue(protected.logoReferences.isEmpty)
        episode.seriesSynopsis = MediaSeriesSynopsis(series: series.taggingSource("second"))
        XCTAssertNil(MacHeroCopy(item: episode, detail: false, spoilers: .default).summary)
    }

    func testPagingReturnsFromAnOverlappingLastPageAndStopsAtBothEnds() {
        let posters = MacRailLayout(width: 1357 - MacRailLayout.inset, scale: 1)
        XCTAssertEqual(posters.count, 8)
        XCTAssertEqual(8 * posters.pitch + posters.cardWidth / 4 + MacRailLayout.inset, 1357, accuracy: 0.01)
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
            func ink(hovered: Bool) throws -> CGRect {
                let arrow = MacRailArrow(forward: forward, heading: Text("Movies"), rowHovered: hovered) {}
                    .environment(\.themePalette, .dark)
                    .environment(\.colorScheme, .dark)
                    .background(.black)
                let image = NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: arrow).cgImage))
                var bounds = CGRect.null
                for x in 0..<image.pixelsWide {
                    for y in 0..<image.pixelsHigh {
                        let pixel = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                        if pixel.brightnessComponent > 0.65 {
                            bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                        }
                    }
                }
                return bounds
            }
            XCTAssertTrue(try ink(hovered: false).isNull)
            let glyph = try ink(hovered: true)
            XCTAssertEqual(glyph.height, 23, accuracy: 3)
            XCTAssertEqual(glyph.midX, 24, accuracy: 2)
        }
    }

    @MainActor
    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    @MainActor
    func testOverflowShowsTheNextCardAndThePreviousEdgeAfterPaging() async throws {
        let host = NSHostingView(rootView: MacCardRail(title: Text("Movies"), customTitle: nil) { width in
            ForEach(0..<12, id: \.self) { _ in
                Color.white.frame(width: width, height: 80)
            }
        }.background(.black))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 800, height: 116))
        defer { window.close() }
        window.contentView = host
        window.orderBack(nil)
        func brightness(_ image: NSBitmapImageRep, _ x: Int) throws -> CGFloat {
            let scale = image.pixelsWide / 800
            return try XCTUnwrap(image.colorAt(x: x * scale, y: 70 * scale)?.usingColorSpace(.sRGB)).brightnessComponent
        }
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            await Task.yield()
            _ = try renderedShelf(host)
        } while (scrollView(in: host)?.documentView?.bounds.width ?? 0) < 1800 && ContinuousClock.now < deadline
        let scroll = try XCTUnwrap(scrollView(in: host))
        let resting = try renderedShelf(host)
        XCTAssertLessThan(try brightness(resting, 41), 0.05)
        XCTAssertGreaterThan(try brightness(resting, 49), 0.95)
        XCTAssertGreaterThan(try brightness(resting, 799), 0.95)
        scroll.contentView.scroll(to: .init(x: 90, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        await Task.yield()
        let moving = try renderedShelf(host)
        XCTAssertGreaterThan(try brightness(moving, 1), 0.95)
    }

    @MainActor
    func testPreviousDuringAnimatedLastPageReturnsToFirstCard() async throws {
        let host = NSHostingView(rootView: MacCardRail(title: Text("Movies"), customTitle: nil) { width in
            ForEach(0..<5, id: \.self) { _ in
                Color.white.frame(width: width, height: 80)
            }
        }.environment(\._accessibilityReduceMotion, false))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 800, height: 116))
        defer { window.close() }
        window.contentView = host
        window.orderBack(nil)
        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while !condition() {
                guard ContinuousClock.now < deadline else {
                    XCTFail("Page did not reach its target: \(String(describing: scrollView(in: host)?.contentView.bounds))")
                    throw AppError.invalidResponse
                }
                await Task.yield()
            }
        }
        let layout = MacRailLayout(width: 800 - MacRailLayout.inset, scale: 1)
        try await waitUntil { abs((scrollView(in: host)?.documentView?.bounds.width ?? 0) - (800 - MacRailLayout.inset + layout.pitch)) < 1 }
        let clip = try XCTUnwrap(scrollView(in: host)).contentView
        let initialX = clip.bounds.minX
        try click(window, at: .init(x: 770, y: 40))
        try await waitUntil { clip.bounds.minX - initialX >= 140 }
        try click(window, at: .init(x: 30, y: 40))
        try await waitUntil { abs(clip.bounds.minX - initialX) < 1 }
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
        let window = offscreenWindow(size: .init(width: 800, height: 116))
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
                let layout = MacRailLayout(width: CGFloat(width) - MacRailLayout.inset, scale: 1)
                if pixels.last == width - 49, !green || abs(CGFloat(pixels.count) - layout.cardWidth) < 2 { return }
                try await Task.sleep(for: .milliseconds(15))
            } while ContinuousClock.now < deadline
            try captureControl(renderedShelf(host), name: "RTL-\(width)")
            XCTFail("Expected green=\(green) at \(width): \(Array(IndexSet(pixels).rangeView))")
        }
        try await verifyLeadingCard(false, width: 800)
        try click(window, at: .init(x: 30, y: 40))
        try await verifyLeadingCard(true, width: 800)
        window.setContentSize(.init(width: 880, height: 116))
        try await verifyLeadingCard(true, width: 880)
        try click(window, at: .init(x: 850, y: 40))
        try await verifyLeadingCard(false, width: 880)
    }

    func testHomeRailsShareThePosterPeekAndLastPageInsetAcrossWindowSizes() {
        for density in UIDensity.allCases {
            for width: CGFloat in [520, 896, 944, 1200, 1776] {
                let posters = MacRailLayout(width: width, scale: density.scale)
                for style in CollectionSection.CardStyle.allCases {
                    let row = MacRailLayout(width: width, preferredWidth: style.macWidth, scale: density.scale, home: true)
                    let visible = width - CGFloat(row.count) * row.pitch
                    XCTAssertEqual(visible, posters.cardWidth / 4, accuracy: 0.001)
                    XCTAssertEqual(row.trailingInset, row.spacing + visible, accuracy: 0.001)
                    let other = MacRailLayout(width: width, preferredWidth: style.macWidth, scale: density.scale)
                    XCTAssertEqual(width - CGFloat(other.count) * other.pitch, other.cardWidth / 4, accuracy: 0.001)
                    if style == .featured {
                        XCTAssertEqual(row.count, other.count)
                        XCTAssertGreaterThanOrEqual(row.cardWidth, other.cardWidth)
                    }
                }
            }
        }
    }

    @MainActor
    func testMixedContinueWatchingCardsKeepPosterPeekWhilePaging() async throws {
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
        let host = NSHostingView(rootView: rail.environment(session).environment(\.macHomeRailLayout, true)
            .environment(\.colorScheme, .dark).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(red: 0, green: 0, blue: 1)))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 944, height: 310))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        // Sample the actual artwork placeholders, not the frames proposed by the rail.
        func surface(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> Bool {
            let scale = image.pixelsWide / 944
            let pixel = try XCTUnwrap(image.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB))
            return pixel.redComponent > 0.03 || pixel.blueComponent < 0.97
        }
        let layout = MacRailLayout(width: 944 - MacRailLayout.inset, preferredWidth: 260, scale: 1, home: true)
        let posters = MacRailLayout(width: 944 - MacRailLayout.inset, scale: 1)
        func capture(at offset: CGFloat? = nil) async throws -> NSBitmapImageRep {
            let deadline = ContinuousClock.now + .seconds(5)
            while true {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let observed = scrollView(in: host)?.contentView.bounds.minX
                if let x = observed, abs(x - (offset ?? x)) < 1 {
                    let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: image)
                    if try surface(image, 75, 62) && !surface(image, Int(40 + layout.pitch), 62) { return image }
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
        let runs = IndexSet(try (0..<944).filter { try surface(image, $0, 62) })
        let widths = runs.rangeView.map(\.count)
        XCTAssertEqual(widths.count, 4)
        XCTAssertEqual(CGFloat(try XCTUnwrap(widths.last)), posters.cardWidth / 4, accuracy: 1)
        XCTAssertFalse(try surface(image, 0, 62))
        var artworkBounds: [Range<Int>] = []
        for x in [72, 360, 648] {
            let pixels = IndexSet(try (25..<220).filter { try surface(image, x, $0) })
            let artwork = try XCTUnwrap(pixels.rangeView.first)
            artworkBounds.append(artwork)
            XCTAssertEqual(CGFloat(artwork.count), layout.cardWidth * 9 / 16, accuracy: 1)
            // The second caption line is part of the button even when there's no episode title.
            try click(window, at: .init(x: CGFloat(x), y: host.bounds.height - CGFloat(artwork.upperBound + 38)))
        }
        XCTAssertEqual(Set(artworkBounds).count, 1)
        XCTAssertEqual(opened, ["0", "1", "2"])
        let midY = host.bounds.height - CGFloat(artworkBounds[0].lowerBound + artworkBounds[0].count / 2)
        try click(window, at: .init(x: host.bounds.width - 13, y: midY))
        await Task.yield()
        XCTAssertEqual(clip.bounds.minX, initialX, "The scrollbar strip must not page the row")
        try click(window, at: .init(x: host.bounds.width - 18, y: midY + 16))
        let nextX = initialX + 3 * layout.pitch
        let next = try await capture(at: nextX)
        XCTAssertEqual(clip.bounds.minX, nextX, accuracy: 1)
        XCTAssertTrue(try surface(next, 1, 62))
        XCTAssertTrue(try surface(next, 943, 62))
        try click(window, at: .init(x: 72, y: host.bounds.height - 62))
        XCTAssertEqual(opened.last, "3")
        try click(window, at: .init(x: 30, y: midY))
        let previous = try await capture(at: initialX)
        XCTAssertEqual(clip.bounds.minX, initialX, accuracy: 1)
        let restored = IndexSet(try (0..<944).filter { try surface(previous, $0, 62) })
        XCTAssertEqual(restored.rangeView.count, runs.rangeView.count)
        for (a, b) in zip(restored.rangeView, runs.rangeView) {
            XCTAssertEqual(a.lowerBound, b.lowerBound, accuracy: 1)
            XCTAssertEqual(a.upperBound, b.upperBound, accuracy: 1)
        }
        try click(window, at: .init(x: 72, y: host.bounds.height - 62))
        XCTAssertEqual(opened, ["0", "1", "2", "3", "0"])
    }
}

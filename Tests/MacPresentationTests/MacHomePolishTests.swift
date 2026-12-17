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

    func testMousePagingKeepsThePartialCardAsTheNextLeadingCardAndStopsAtTheEnd() {
        // Eight 200pt cards with 16pt gaps, viewed through a 698pt rail.
        func page(_ offset: CGFloat) -> MacRailPaging {
            MacRailPaging(offset: offset, maximum: 1014, pitch: 216, count: 3)
        }
        let first = page(0)
        XCTAssertNil(first.previous)
        XCTAssertEqual(first.next, 648)
        let middle = page(648.25)
        XCTAssertEqual(middle.previous, 0)
        XCTAssertEqual(middle.next, 1014)
        let last = page(1014)
        XCTAssertNil(last.next)
        XCTAssertEqual(last.previous, 432)
        let short = MacRailPaging(offset: 0, maximum: -100, pitch: 216, count: 3)
        XCTAssertNil(short.previous)
        XCTAssertNil(short.next)
    }

    @MainActor
    func testMixedContinueWatchingCardsKeepTheirSizeAndScrollThroughTheLeadingInset() async throws {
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
        let host = NSHostingView(rootView: rail.environment(session).environment(\.macRailInset, 52)
            .environment(\.colorScheme, .dark).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(red: 0, green: 0, blue: 1)))
        host.sizingOptions = []
        // 52pt inset + three 272pt cards and 16pt gaps + a 68pt peek.
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 984, height: 310),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }

        // Sample the actual artwork placeholders, not the frames proposed by the rail.
        func surface(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> Bool {
            let scale = image.pixelsWide / 984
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
                    if try surface(image, 53, 62) && !surface(image, 330, 62) { return image }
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
        let runs = IndexSet(try (0..<984).filter { try surface(image, $0, 62) })
        XCTAssertEqual(Array(runs.rangeView), [52..<324, 340..<612, 628..<900, 916..<984])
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
        try click(window, at: .init(x: host.bounds.width - 42, y: host.bounds.height - 12))
        let nextX = initialX + 3 * (272 + 16)
        let next = try await capture(at: nextX)
        XCTAssertEqual(clip.bounds.minX, nextX, accuracy: 1)
        XCTAssertTrue(try surface(next, 0, 62))
        XCTAssertFalse(try surface(next, 44, 62))
        try click(window, at: .init(x: 72, y: host.bounds.height - 62))
        XCTAssertEqual(opened.last, "3")
        try click(window, at: .init(x: host.bounds.width - 78, y: host.bounds.height - 12))
        let previous = try await capture(at: initialX)
        XCTAssertEqual(clip.bounds.minX, initialX, accuracy: 1)
        let restored = IndexSet(try (0..<984).filter { try surface(previous, $0, 62) })
        XCTAssertEqual(restored, runs)
        try click(window, at: .init(x: 72, y: host.bounds.height - 62))
        XCTAssertEqual(opened, ["0", "1", "2", "3", "0"])
    }
}

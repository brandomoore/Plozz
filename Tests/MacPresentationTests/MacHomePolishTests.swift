import CoreModels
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
}

#if DEBUG && os(tvOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit
import XCTest
@testable import FeatureLiveTV

/// J4: the guide holds whole rows only. The sheet and the list share one pitch, and the furthest the list scrolls is a whole
/// number of rows, so a list whose height is whole rows never rests on a cut one at the top or the bottom.
@MainActor
final class LiveTVGuideWholeRowsTests: XCTestCase {
    private typealias Guide = LiveTVNativeGuideList<Int, Text, Text>

    private func withLayout(_ layout: LiveTVGlassLayout, _ body: () throws -> Void) rethrows {
        let saved = LiveTVGlassLayout.override
        LiveTVGlassLayout.override = layout
        defer { LiveTVGlassLayout.override = saved }
        try body()
    }

    /// The real list, sized to `shown` whole rows, scrolled to the end: the last row's bottom is the list's bottom, and the
    /// offset is a whole number of rows (the old content size ended a gap below the last row, so the end rested 10 pt
    /// further on and cut the top row).
    func testTheEndOfTheListRestsOnWholeRowsAtEveryPitch() throws {
        for layout in [LiveTVGlassLayout.hd1080, .uhd4K] {
            try withLayout(layout) {
                let gap = LiveTVLayout.rowGap
                // The base height, a larger-text height and an odd one.
                for height in [layout.rowHeight, layout.rowHeight * 1.5, layout.rowHeight + 13.3] {
                    // UIKit rests offsets on display pixels, so the pitch the list is given is on one (the plan guarantees it).
                    let aligned = LiveTVLayout.pixelAligned(height, scale: UIScreen.main.scale)
                    try assertEndRestsOnWholeRows(rowHeight: aligned + gap, shown: 6, gap: gap)
                }
            }
        }
    }

    private func assertEndRestsOnWholeRows(rowHeight pitch: CGFloat, shown: Int, gap: CGFloat) throws {
        let rows = (0..<40).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let scroll = LiveTVGuideScrollController()
        let list = Guide(
            rows: rows, rowHeight: pitch, scrollController: scroll, scrolled: { _, _ in }, revision: { _ in 0 },
            timelineWidth: 5_000, pinnedWidth: 140, stationaryContent: { Text($0.channelID) },
            scrollingContent: { _ in Text("Programme") })
        let height = LiveTVGuideCollectionLayout.wholeRowsHeight(
            available: min(LiveTVLayout.smallGap, gap) + CGFloat(shown) * pitch, pitch: pitch, gap: gap)
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1_920, height: height))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        controller.update(list, environment: EnvironmentValues())
        controller.view.layoutIfNeeded()
        let collection: UICollectionView = try XCTUnwrap(controller.collectionView)
        scroll.scrollTo(rows[rows.count - 1], anchor: .center)
        controller.view.layoutIfNeeded()
        let last = try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: rows.count - 1, section: 0))?.frame)
        let offset = collection.contentOffset.y
        XCTAssertEqual(offset + collection.bounds.height, last.maxY - gap, accuracy: 0.01,
                       "pitch \(pitch): the last row ends at the list's bottom edge")
        let wholeRows = (offset / pitch).rounded()
        XCTAssertEqual(offset, wholeRows * pitch, accuracy: 0.01, "pitch \(pitch): the end rests on a row edge")
        assertWholeRows(collection, gap: gap, "pitch \(pitch) at the end")
    }

    /// Every row with any of its drawn part (its frame less the gap under it) inside the list lies wholly inside it.
    private func assertWholeRows(_ collection: UICollectionView, gap: CGFloat, _ label: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let top = collection.contentOffset.y, bottom = top + collection.bounds.height
        var shown = 0
        for attributes in collection.collectionViewLayout.layoutAttributesForElements(in: collection.bounds) ?? [] {
            let drawn = attributes.frame.minY...(attributes.frame.maxY - gap)
            guard drawn.upperBound > top + 0.01, drawn.lowerBound < bottom - 0.01 else { continue }
            shown += 1
            XCTAssertGreaterThanOrEqual(drawn.lowerBound, top - 0.01, "\(label): row \(attributes.indexPath.item) is cut at the top",
                                        file: file, line: line)
            XCTAssertLessThanOrEqual(drawn.upperBound, bottom + 0.01, "\(label): row \(attributes.indexPath.item) is cut at the bottom",
                                     file: file, line: line)
        }
        XCTAssertGreaterThan(shown, 0, "\(label): rows are shown", file: file, line: line)
    }

    /// The sheet is sized by the pitch the list draws rows at: at 1080p and 4K, at the base and a larger-text row height, for
    /// a guide with few rows and with many, and the list holds exactly the rows the sheet shows.
    func testTheSheetHoldsWholeRowsOfTheListsPitch() {
        for (glass, scale) in [(LiveTVGlassLayout.hd1080, CGFloat(1)), (.uhd4K, 2), (.hd1080, 2)] {
            let canvas = CGSize(width: 1_920, height: 1_080)
            for requested in [glass.rowHeight, glass.rowHeight * 1.1, glass.rowHeight * 1.37, glass.rowHeight * 1.5] {
                let height = LiveTVLayout.pixelAligned(requested, scale: scale)
                for rowCount in [1, 3, 5, 200] {
                    let plan = PrototypeGuideSheetPlan(
                        glass: glass, canvas: canvas, rowCount: rowCount, rowHeight: requested, displayScale: scale)
                    let pitch = height + glass.rowGap
                    XCTAssertEqual(plan.rowPitch, pitch)
                    XCTAssertEqual(height * scale, (height * scale).rounded(), accuracy: 0.0001, "a scaled row is whole pixels")
                    XCTAssertEqual(plan.listHeight, min(LiveTVLayout.smallGap, glass.rowGap) + CGFloat(plan.fitRows) * pitch - glass.rowGap,
                                   accuracy: 0.001, "the list ends on a row's bottom edge")
                    XCTAssertLessThanOrEqual(plan.fitRows, rowCount)
                    XCTAssertEqual(plan.frame.maxY - plan.padding, plan.rowsTop + CGFloat(plan.fitRows) * pitch - glass.rowGap,
                                   accuracy: 0.001, "the sheet ends one padding under the last whole row")
                    // As many rows as fit above the bottom margin, no more.
                    let bottom = canvas.height - glass.ui(PrototypePlayingGlass.bottomMargin)
                    XCTAssertLessThanOrEqual(plan.frame.maxY, bottom + 0.001)
                    if plan.fitRows < rowCount {
                        XCTAssertGreaterThan(plan.frame.maxY + pitch, bottom, "one more row would not fit")
                    }
                }
            }
        }
    }

    /// Without a height the plan keeps the glass layout's own (nothing scales it).
    func testThePlanDefaultsToTheGlassLayoutsRowHeight() {
        let glass = LiveTVGlassLayout.hd1080
        let canvas = CGSize(width: 1_920, height: 1_080)
        XCTAssertEqual(PrototypeGuideSheetPlan(glass: glass, canvas: canvas, rowCount: 50),
                       PrototypeGuideSheetPlan(glass: glass, canvas: canvas, rowCount: 50, rowHeight: glass.rowHeight))
    }

    /// A filter change replaces the rows while the list is scrolled far down and the screen then goes to the top (`goToTop`):
    /// the new list rests at the top, whole rows from the first, whether it is longer or shorter than the window.
    func testReplacingTheRowsThenGoingToTheTopLeavesWholeRows() throws {
        let gap = LiveTVLayout.rowGap
        let pitch = LiveTVLayout.rowHeight + gap
        let shown = 6
        func rows(_ count: Int) -> [LiveTVGuideRowID] { (0..<count).map { LiveTVGuideRowID(channelID: "channel-\($0)") } }
        let scroll = LiveTVGuideScrollController()
        func list(_ rows: [LiveTVGuideRowID]) -> Guide {
            Guide(rows: rows, rowHeight: pitch, scrollController: scroll, scrolled: { _, _ in }, revision: { _ in 0 },
                  timelineWidth: 5_000, pinnedWidth: 140, stationaryContent: { Text($0.channelID) },
                  scrollingContent: { _ in Text("Programme") })
        }
        let height = min(LiveTVLayout.smallGap, gap) + CGFloat(shown) * pitch - gap
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1_920, height: height))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        let all = rows(40)
        controller.update(list(all), environment: EnvironmentValues())
        controller.view.layoutIfNeeded()
        let collection: UICollectionView = try XCTUnwrap(controller.collectionView)
        scroll.scrollTo(all[39], anchor: .center)
        controller.view.layoutIfNeeded()
        XCTAssertEqual(collection.contentOffset.y, CGFloat(34) * pitch, accuracy: 0.01)
        for count in [9, 2, 30] {
            let next = rows(count)
            controller.update(list(next), environment: EnvironmentValues())
            controller.view.layoutIfNeeded()
            scroll.scrollTo(next[0], anchor: .top)
            controller.view.layoutIfNeeded()
            XCTAssertLessThanOrEqual(collection.contentOffset.y, min(LiveTVLayout.smallGap, gap) + 0.01, "\(count) rows: the list rests at the top")
            assertWholeRows(collection, gap: gap, "\(count) rows")
        }
    }
}
#endif

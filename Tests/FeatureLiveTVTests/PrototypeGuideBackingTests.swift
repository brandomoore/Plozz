#if os(tvOS)
import CoreGraphics
import CoreUI
import XCTest
@testable import FeatureLiveTV

/// The glass behind the guide over a playing picture is placed from the plain layout, so playback starting moves nothing.
final class PrototypeGuideBackingTests: XCTestCase {
    func testTheBackingHoldsTheRulerAndRowsFromThePlainLayoutAndEndsUnderTheLastRow() {
        let glass = LiveTVGlassLayout.hd1080
        let canvas = CGSize(width: 1920, height: 1080)
        let rowsBottom: CGFloat = 1_000
        let (frame, radius) = PrototypeGuideBacking.placement(glass: glass, canvas: canvas, rowsBottom: rowsBottom)
        let padding = PrototypePlayingGlass.sheetPadding * glass.pixelScale
        // Above the ruler, which stays where the plain layout puts it, with room over the filter heading at its start.
        let headingTop = PrototypeGlassHeading.centerY(glass) - glass.ui(PrototypeGlassHeading.height) / 2
        XCTAssertEqual(frame.minY, min(glass.guideTop - glass.ui(PrototypePlayingGlass.rulerInset),
                                       headingTop - glass.ui(PrototypePlayingGlass.headingTopMargin)))
        XCTAssertEqual(glass.guideSheetDrop, 0)
        XCTAssertLessThan(frame.minY, glass.guideTop)
        // Round the plates and programmes, ending the gap under the last row.
        XCTAssertEqual(frame.minX, glass.leadingInset - padding)
        XCTAssertEqual(frame.maxX, canvas.width - glass.trailingInset - glass.cellGap + padding)
        XCTAssertEqual(frame.maxY, rowsBottom + padding)
        XCTAssertEqual(radius, glass.cellRadius + padding)
        // Never past the screen's bottom edge; without the list's bounds, its bottom corners go off screen.
        XCTAssertEqual(PrototypeGuideBacking.placement(glass: glass, canvas: canvas, rowsBottom: 1_075).frame.maxY, canvas.height)
        XCTAssertEqual(PrototypeGuideBacking.placement(glass: glass, canvas: canvas, rowsBottom: nil).frame.maxY,
                       canvas.height + radius)
    }

    @MainActor
    func testTheListShowsAtMostNineWholeRows() {
        XCTAssertEqual(LiveTVLayout.guideVisibleRows, 9)
        // Room for eleven rows of pitch 92 (gap 10): nine are kept.
        let lead = min(LiveTVLayout.smallGap, 10)
        let height = LiveTVGuideCollectionLayout.wholeRowsHeight(
            available: lead + 11 * 92 - 10, pitch: 92, gap: 10, maxRows: LiveTVLayout.guideVisibleRows)
        XCTAssertEqual(height, lead + 9 * 92 - 10)
        // Fewer fit: fewer kept.
        XCTAssertEqual(LiveTVGuideCollectionLayout.wholeRowsHeight(available: lead + 5 * 92 - 10, pitch: 92, gap: 10, maxRows: 9),
                       lead + 5 * 92 - 10)
    }
}
#endif

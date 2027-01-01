#if os(tvOS)
@testable import FeatureLiveTV
import SwiftUI
import XCTest

final class LiveTVChannelListFocusTests: XCTestCase {
    func testDownFromTheMenuRowReturnsToTheCardLeftThenTheHerosChannelThenTheFirst() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(LiveTVChannelListFocus.entry(remembered: "b", selected: "c", channelIDs: ids), "b")
        XCTAssertEqual(LiveTVChannelListFocus.entry(remembered: "gone", selected: "c", channelIDs: ids), "c",
                       "A Smart Guide change can drop the remembered card")
        XCTAssertEqual(LiveTVChannelListFocus.entry(remembered: nil, selected: nil, channelIDs: ids), "a")
        XCTAssertNil(LiveTVChannelListFocus.entry(remembered: nil, selected: nil, channelIDs: []))
    }

    func testUpFromTheFirstRowAndLeftFromTheFirstColumnLeaveForTheMenuRow() {
        XCTAssertTrue(LiveTVChannelListFocus.leavesGrid(direction: .up, index: 2, columns: 3))
        XCTAssertFalse(LiveTVChannelListFocus.leavesGrid(direction: .up, index: 3, columns: 3))
        XCTAssertTrue(LiveTVChannelListFocus.leavesGrid(direction: .left, index: 3, columns: 3))
        XCTAssertFalse(LiveTVChannelListFocus.leavesGrid(direction: .left, index: 4, columns: 3))
        XCTAssertFalse(LiveTVChannelListFocus.leavesGrid(direction: .down, index: 0, columns: 3))
    }

    /// Regression: every row of a 50,000-channel list was a focus region, and one press of the remote took minutes.
    func testOnlyRowsNearFocusAreBuiltHoweverLongTheLineup() {
        let rowCount = 19_167
        for row in 0..<rowCount {
            let built = LiveTVChannelListFocus.builtRows(
                around: LiveTVChannelListFocus.anchorRow(for: row), rowCount: rowCount)
            XCTAssertLessThanOrEqual(built.count, 3 * LiveTVChannelListFocus.rowBlock)
            XCTAssertTrue(built.contains(row))
            // Focus always has a block of built rows to move into, up and down, except at the ends of the list.
            XCTAssertLessThanOrEqual(built.lowerBound, max(0, row - LiveTVChannelListFocus.rowBlock))
            XCTAssertGreaterThan(built.upperBound, min(rowCount - 1, row + LiveTVChannelListFocus.rowBlock))
        }
    }

    func testBuiltRowsStayInsideAShortenedOrEmptyLineup() {
        XCTAssertEqual(LiveTVChannelListFocus.builtRows(around: 0, rowCount: 0), 0..<0)
        XCTAssertEqual(LiveTVChannelListFocus.builtRows(around: 19_160, rowCount: 5), 0..<5)
        XCTAssertEqual(LiveTVChannelListFocus.builtRows(around: 19_160, rowCount: 100), 40..<100)
    }
}
#endif

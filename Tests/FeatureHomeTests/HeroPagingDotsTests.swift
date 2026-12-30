import XCTest
@testable import FeatureHome
@testable import FeatureHomeCore

final class HeroPagingDotsTests: XCTestCase {
    private typealias Size = HeroPagingDots.Size

    private func layout(count: Int, index: Int) -> [HeroPagingDots.Dot] {
        HeroPagingDots.layout(count: count, index: index, maxVisible: 8, edgeShrink: 2)
    }

    // MARK: - No windowing at or below the cap

    func testAtOrBelowCapShowsEveryDotFullSize() {
        for count in [1, 2, 5, 8] {
            let dots = layout(count: count, index: 0)
            XCTAssertEqual(dots.count, count, "count \(count): shows every dot")
            XCTAssertEqual(dots.map(\.index), Array(0..<count))
            XCTAssertTrue(dots.allSatisfy { $0.size == .full }, "count \(count): all full size")
        }
    }

    // MARK: - Windowing kicks in beyond the cap

    func testStartShowsFullLeadingDotsAndShrinksTrailingEdge() {
        let dots = layout(count: 20, index: 0)
        XCTAssertEqual(dots.count, 8)
        XCTAssertEqual(dots.map(\.index), Array(0...7))
        XCTAssertEqual(dots.map(\.size), [.full, .full, .full, .full, .full, .full, .medium, .small])
    }

    func testActiveIsHeldAtSlotFiveWhileScrollingThroughTheMiddle() {
        let dots = layout(count: 20, index: 10)
        XCTAssertEqual(dots.count, 8)
        XCTAssertEqual(dots.map(\.index), Array(5...12))
        XCTAssertEqual(dots.map(\.size), [.small, .medium, .full, .full, .full, .full, .medium, .small])
        XCTAssertEqual(dots[5].index, 10)
        XCTAssertEqual(dots[5].size, .full)
    }

    func testEachAdvanceInTheMiddleScrollsTheWindowByOne() {
        let a = layout(count: 20, index: 8)
        let b = layout(count: 20, index: 9)
        XCTAssertEqual(a.first?.index, 3, "windowStart = 8 - 5 = 3")
        XCTAssertEqual(b.first?.index, 4, "advancing one scrolls the window by one")
        XCTAssertEqual(a[5].index, 8)
        XCTAssertEqual(b[5].index, 9)
    }

    // MARK: - The ends: edge dots grow back and the active reaches them

    func testThirdFromLastIsWhereTheWindowStopsScrollingAndTrailingDotsGrow() {
        let dots = layout(count: 20, index: 17)
        XCTAssertEqual(dots.map(\.index), Array(12...19))
        XCTAssertEqual(dots.map(\.size), [.small, .medium, .full, .full, .full, .full, .full, .full])
        XCTAssertEqual(dots[5].index, 17)
        XCTAssertEqual(dots[6].size, .full)
        XCTAssertEqual(dots[7].size, .full)
    }

    func testLastTwoSlidesPutTheActiveDotInTheGrownEdgeSlots() {
        let penultimate = layout(count: 20, index: 18)
        XCTAssertEqual(penultimate.map(\.index), Array(12...19), "window stays clamped at the end")
        XCTAssertEqual(penultimate[6].index, 18)
        XCTAssertEqual(penultimate[6].size, .full, "active reaches slot 6 only at the end")

        let last = layout(count: 20, index: 19)
        XCTAssertEqual(last.map(\.index), Array(12...19))
        XCTAssertEqual(last[7].index, 19)
        XCTAssertEqual(last[7].size, .full, "active reaches the final slot only on the last slide")
    }

    // MARK: - Directionality of the shrink

    func testOnlyTheHiddenSideShrinks() {
        let start = layout(count: 20, index: 3)
        XCTAssertEqual(start.first?.size, .full, "no hidden content left → leading dot full")
        XCTAssertEqual(start.last?.size, .small, "hidden content right → trailing edge shrinks")

        let middle = layout(count: 20, index: 10)
        XCTAssertEqual(middle.first?.size, .small)
        XCTAssertEqual(middle.last?.size, .small)
    }

    func testExactlyOneOverCapWindowsCleanly() {
        let start = layout(count: 9, index: 0)
        XCTAssertEqual(start.map(\.index), Array(0...7))
        XCTAssertEqual(start.last?.size, .small, "the 9th slide is hidden → right edge shrinks")

        let end = layout(count: 9, index: 8)
        XCTAssertEqual(end.map(\.index), Array(1...8), "window scrolled by one to reveal the last slide")
        XCTAssertEqual(end.first?.size, .small, "now the 1st slide is hidden → left edge shrinks")
        XCTAssertEqual(end.last?.size, .full, "the last slide is full and active-reachable")
        XCTAssertEqual(end[7].index, 8)
    }

    // MARK: - Robustness

    func testAlwaysExactlyMaxVisibleWhenWindowed() {
        for index in 0..<20 {
            XCTAssertEqual(layout(count: 20, index: index).count, 8, "index \(index): always 8 dots")
        }
    }

    func testOutOfRangeIndexIsClamped() {
        XCTAssertEqual(layout(count: 20, index: -5).map(\.index), Array(0...7))
        XCTAssertEqual(layout(count: 20, index: 999).map(\.index), Array(12...19))
    }
}

import CoreGraphics
import XCTest
@testable import FeatureLiveTV

final class PrototypeGuideEdgeFadeTests: XCTestCase {
    func testNowShowsOnlyTheTrailingEdge() {
        let fade = PrototypeGuideEdgeFade(logicalOffset: 0, maximumOffset: 4_000)
        XCTAssertFalse(fade.before)
        XCTAssertTrue(fade.after)
    }

    func testPagedForwardShowsBothEdges() {
        let fade = PrototypeGuideEdgeFade(logicalOffset: 1_500, maximumOffset: 4_000)
        XCTAssertTrue(fade.before)
        XCTAssertTrue(fade.after)
    }

    func testDataEndShowsOnlyTheLeadingEdge() {
        let fade = PrototypeGuideEdgeFade(logicalOffset: 4_000, maximumOffset: 4_000)
        XCTAssertTrue(fade.before)
        XCTAssertFalse(fade.after)
    }

    func testSubpointRoundingNeverReadsAsMore() {
        XCTAssertEqual(PrototypeGuideEdgeFade(logicalOffset: 0.3, maximumOffset: 4_000).before, false)
        XCTAssertEqual(PrototypeGuideEdgeFade(logicalOffset: 3_999.7, maximumOffset: 4_000).after, false)
        // Measured on the fixture: navigation stops 15.5 pt short of the limit at the end of the data.
        XCTAssertEqual(PrototypeGuideEdgeFade(logicalOffset: 85_413.5, maximumOffset: 85_429).after, false)
        XCTAssertEqual(PrototypeGuideEdgeFade(logicalOffset: 3_970, maximumOffset: 4_000).after, true)
        XCTAssertEqual(PrototypeGuideEdgeFade(logicalOffset: 0.6, maximumOffset: 4_000).before, true)
    }

    func testAGuideThatFitsSoftensNothing() {
        let fade = PrototypeGuideEdgeFade(logicalOffset: 0, maximumOffset: 0)
        XCTAssertEqual(fade, PrototypeGuideEdgeFade())
        XCTAssertFalse(fade.isActive)
    }

    func testOverscrolledOffsetsClampToTheSameDecision() {
        XCTAssertEqual(PrototypeGuideEdgeFade(logicalOffset: -20, maximumOffset: 400), PrototypeGuideEdgeFade(before: false, after: true))
        XCTAssertEqual(PrototypeGuideEdgeFade(logicalOffset: 460, maximumOffset: 400), PrototypeGuideEdgeFade(before: true, after: false))
    }

    func testRulerSoftensOnlyItsLeadingEdgeOnceThePageMoved() {
        let now = PrototypeGuideEdgeFade(logicalOffset: 0, maximumOffset: 4_000).rulerStrengths
        XCTAssertEqual(now.leading, 0); XCTAssertEqual(now.trailing, 0)
        let paged = PrototypeGuideEdgeFade(logicalOffset: 1_500, maximumOffset: 4_000).rulerStrengths
        XCTAssertEqual(paged.leading, 1); XCTAssertEqual(paged.trailing, 0)
        let end = PrototypeGuideEdgeFade(logicalOffset: 4_000, maximumOffset: 4_000).rulerStrengths
        XCTAssertEqual(end.leading, 1); XCTAssertEqual(end.trailing, 0)
        XCTAssertEqual(PrototypeGuideEdgeFade(logicalOffset: 0, maximumOffset: 0).rulerStrengths.leading, 0)
    }

    // MARK: Mask geometry

    private func alpha(_ fade: PrototypeGuideEdgeFade, at x: CGFloat, width: CGFloat = 1_800, pinned: CGFloat = 300,
                       rtl: Bool = false) -> CGFloat {
        let layout = PrototypeGuideEdgeFade.layout(width: width, height: 100, pinnedWidth: pinned, isRTL: rtl)
        return fade.alpha(at: x, in: layout)
    }

    func testLeftToRightMaskKeepsPlatesOpaqueAndRampsOnlyTheTimelineEdges() {
        let fade = PrototypeGuideEdgeFade(before: true, after: true)
        for x in stride(from: CGFloat(0), through: 299, by: 25) {
            XCTAssertEqual(alpha(fade, at: x), 1, accuracy: 0.001, "plate x=\(x)")
        }
        XCTAssertEqual(alpha(fade, at: 300), 0, accuracy: 0.001)
        XCTAssertEqual(alpha(fade, at: 324), 0.5, accuracy: 0.03)
        XCTAssertEqual(alpha(fade, at: 348), 1, accuracy: 0.001)
        XCTAssertEqual(alpha(fade, at: 1_000), 1, accuracy: 0.001)
        XCTAssertEqual(alpha(fade, at: 1_751), 1, accuracy: 0.02)
        XCTAssertEqual(alpha(fade, at: 1_799.9), 0, accuracy: 0.01)
    }

    func testAbsentEdgesLeaveTheMaskFullyOpaque() {
        for x in stride(from: CGFloat(0), to: 1_800, by: 7) {
            XCTAssertEqual(alpha(PrototypeGuideEdgeFade(), at: x), 1, accuracy: 0.0001)
        }
        let right = PrototypeGuideEdgeFade(before: false, after: true)
        XCTAssertEqual(alpha(right, at: 300), 1, accuracy: 0.001, "no leading edge at Now")
        XCTAssertEqual(alpha(right, at: 1_799.9), 0, accuracy: 0.01)
    }

    func testRightToLeftMirrorsThePlatesAndBothEdges() {
        let earlier = PrototypeGuideEdgeFade(before: true, after: false)
        // Plates are on the right; the leading (earlier) edge is the timeline's right edge, beside them.
        for x in stride(from: CGFloat(1_501), through: 1_799, by: 25) {
            XCTAssertEqual(alpha(earlier, at: x, rtl: true), 1, accuracy: 0.001, "plate x=\(x)")
        }
        XCTAssertEqual(alpha(earlier, at: 1_499.9, rtl: true), 0, accuracy: 0.01)
        XCTAssertEqual(alpha(earlier, at: 1_452, rtl: true), 1, accuracy: 0.001)
        XCTAssertEqual(alpha(earlier, at: 0, rtl: true), 1, accuracy: 0.001, "no trailing edge yet")
        let later = PrototypeGuideEdgeFade(before: false, after: true)
        XCTAssertEqual(alpha(later, at: 0, rtl: true), 0, accuracy: 0.001)
        XCTAssertEqual(alpha(later, at: 48, rtl: true), 1, accuracy: 0.001)
    }

    func testLayoutNeverOverlapsAndCoversTheWholeWidth() {
        for rtl in [false, true] {
            for (width, pinned) in [(1_800, 300), (400, 300), (1_000, 0)] as [(CGFloat, CGFloat)] {
                let layout = PrototypeGuideEdgeFade.layout(width: width, height: 10, pinnedWidth: pinned, isRTL: rtl)
                let pieces = (layout.solids + [layout.leading.frame, layout.trailing.frame])
                    .filter { $0.width > 0 }.sorted { $0.minX < $1.minX }
                XCTAssertEqual(pieces.first?.minX ?? 0, 0, accuracy: 0.001)
                XCTAssertEqual(pieces.last?.maxX ?? 0, width, accuracy: 0.001)
                for (a, b) in zip(pieces, pieces.dropFirst()) { XCTAssertEqual(a.maxX, b.minX, accuracy: 0.001) }
            }
        }
    }

    func testRampAlphasRunFromTheEdgeToOpaqueAndAbsentOnesAreAllOpaque() {
        let shown = PrototypeGuideEdgeFade.rampAlphas(strength: 1)
        XCTAssertEqual(shown.first, 0)
        XCTAssertEqual(shown.last, 1)
        XCTAssertEqual(shown, shown.sorted())
        let hidden = PrototypeGuideEdgeFade.rampAlphas(strength: 0)
        XCTAssertEqual(hidden.count, shown.count)
        XCTAssertTrue(hidden.allSatisfy { $0 == 1 })
    }

    func testPixelSnappingKeepsPiecesAdjacent() {
        let layout = PrototypeGuideEdgeFade.layout(width: 1_717.3, height: 10, pinnedWidth: 165.5, isRTL: false, pixelScale: 2)
        let pieces = (layout.solids + [layout.leading.frame, layout.trailing.frame]).sorted { $0.minX < $1.minX }
        for (a, b) in zip(pieces, pieces.dropFirst()) { XCTAssertEqual(a.maxX, b.minX, accuracy: 0.0001) }
        for piece in pieces { XCTAssertEqual(piece.minX * 2, (piece.minX * 2).rounded(), accuracy: 0.0001) }
    }

    func testTrailingInsetEndsTheDrawnTimelineOneGapShortInBothDirections() {
        for isRTL in [false, true] {
            let layout = PrototypeGuideEdgeFade.layout(
                width: 1_000, height: 100, pinnedWidth: 200, isRTL: isRTL, trailingInset: 12)
            let fade = PrototypeGuideEdgeFade(before: true, after: true)
            let outside = isRTL ? 6 : CGFloat(994)
            let justInside = isRTL ? 12.5 : CGFloat(987.5)
            XCTAssertEqual(fade.alpha(at: outside, in: layout, width: 1_000, isRTL: isRTL), 0)
            XCTAssertLessThan(fade.alpha(at: justInside, in: layout, width: 1_000, isRTL: isRTL), 0.2)
            XCTAssertEqual(fade.alpha(at: 500, in: layout, width: 1_000, isRTL: isRTL), 1)
        }
        XCTAssertEqual(PrototypeGuideEdgeFade.layout(width: 1_000, height: 100, pinnedWidth: 200, isRTL: false),
                       PrototypeGuideEdgeFade.layout(width: 1_000, height: 100, pinnedWidth: 200, isRTL: false, trailingInset: 0))
    }

    func testAFocusedCellIsExemptFromTheShownLeadingRampOnly() {
        let layout = PrototypeGuideEdgeFade.layout(width: 1_000, height: 400, pinnedWidth: 200, isRTL: false, trailingInset: 12)
        let both = PrototypeGuideEdgeFade(before: true, after: true)
        // Under the trailing ramp (940...988) a focused cell fades like the other rows: its end never stands out.
        let tail = CGRect(x: 700, y: 100, width: 400, height: 80)
        XCTAssertNil(both.exemption(for: tail, in: layout))
        // Spanning both ramps: only its start, under the leading ramp (200...248), stays solid.
        let wide = CGRect(x: -500, y: 0, width: 3_000, height: 80)
        XCTAssertEqual(both.exemption(for: wide, in: layout), CGRect(x: 200, y: 0, width: 48, height: 80))
        XCTAssertEqual(both.exemption(for: CGRect(x: 220, y: 10, width: 300, height: 80), in: layout),
                       CGRect(x: 220, y: 10, width: 28, height: 80))
        // A cell clear of the ramps, a hidden leading ramp, no focus, and the channel column need no exemption.
        XCTAssertNil(both.exemption(for: CGRect(x: 400, y: 0, width: 200, height: 80), in: layout))
        XCTAssertNil(PrototypeGuideEdgeFade(before: false, after: true).exemption(for: wide, in: layout))
        XCTAssertNil(both.exemption(for: nil, in: layout))
        XCTAssertNil(both.exemption(for: CGRect(x: 0, y: 0, width: 190, height: 80), in: layout))
    }
}

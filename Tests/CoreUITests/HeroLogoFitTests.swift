import CoreGraphics
import XCTest
@testable import CoreUI

final class HeroLogoFitTests: XCTestCase {

    private let slot = CGSize(width: 496, height: 160)

    private func fit(aspect: CGFloat) -> CGSize {
        HeroLogoFit.fittedSize(
            for: CGSize(width: 1000, height: 1000 * aspect),
            maxWidth: slot.width,
            maxHeight: slot.height
        )
    }

    private func area(_ size: CGSize) -> CGFloat { size.width * size.height }

    private let veryWide: CGFloat = 0.11   // The Old Man
    private let wide: CGFloat = 0.25       // Avatar
    private let squarish: CGFloat = 0.85   // 17 Again
    private let tall: CGFloat = 1.40       // Sleepy Princess

    // MARK: The point of the whole type

    func testEveryShapeLandsWithinHalfAStopOfTheSame() {
        let areas = [veryWide, 0.22, wide, squarish, tall].map { area(fit(aspect: $0)) }
        let spread = areas.max()! / areas.min()!
        XCTAssertLessThan(spread, 1.6, "was 3.4x under a plain height cap")
    }

    func testATallLogoIsNoLongerShrunkForBeingTall() {
        let size = fit(aspect: tall)
        XCTAssertGreaterThan(area(size), 40_000)
        XCTAssertGreaterThan(size.width, 160)
    }

    func testAVeryWideLogoIsNoLongerAThinStrip() {
        let size = fit(aspect: veryWide)
        XCTAssertGreaterThan(area(size), 40_000)
        XCTAssertGreaterThan(size.height, 60)
    }

    // MARK: Preserving what already looked right

    func testAnOrdinaryWideWordmarkIsUnchanged() {
        let size = fit(aspect: wide)
        XCTAssertEqual(size.width, 496, accuracy: 1)
        XCTAssertEqual(size.height, 124, accuracy: 1)
    }

    // MARK: Bounds

    func testNeitherDimensionEscapesItsFlexCeiling() {
        for aspect in [0.05, 0.11, 0.25, 0.85, 1.4, 3.0] {
            let size = fit(aspect: CGFloat(aspect))
            XCTAssertLessThanOrEqual(size.width, slot.width * HeroLogoFit.widthFlex + 0.5)
            XCTAssertLessThanOrEqual(size.height, slot.height * HeroLogoFit.heightFlex + 0.5)
        }
    }

    func testTheDrawnAspectRatioIsNeverDistorted() {
        for aspect in [0.05, 0.11, 0.25, 0.85, 1.4, 3.0] {
            let size = fit(aspect: CGFloat(aspect))
            XCTAssertEqual(size.height / size.width, CGFloat(aspect), accuracy: 0.001)
        }
    }

    func testASmallSourceIsScaledUpRatherThanLeftTiny() {
        let tiny = HeroLogoFit.fittedSize(
            for: CGSize(width: 100, height: 25),
            maxWidth: slot.width,
            maxHeight: slot.height
        )
        let large = HeroLogoFit.fittedSize(
            for: CGSize(width: 2000, height: 500),
            maxWidth: slot.width,
            maxHeight: slot.height
        )
        XCTAssertEqual(tiny.width, large.width, accuracy: 0.5)
        XCTAssertEqual(tiny.height, large.height, accuracy: 0.5)
    }

    func testADegenerateSizeFallsBackToTheSlot() {
        let zero = HeroLogoFit.fittedSize(
            for: .zero,
            maxWidth: slot.width,
            maxHeight: slot.height
        )
        XCTAssertEqual(zero, slot)
    }

    func testFixedChannelSlotsContainEveryLogoShapeWithoutCroppingOrDistortion() {
        for aspect in [0.05, 0.25, 1.0, 3.0] {
            for coverage in [0.05, 0.32, 0.95] {
                let fitted = HeroLogoFit.fittedSize(
                    for: CGSize(width: 1_000, height: 1_000 * aspect),
                    maxWidth: 100, maxHeight: 52,
                    coverage: coverage, constrainsToBounds: true
                )
                XCTAssertLessThanOrEqual(fitted.width, 100.001)
                XCTAssertLessThanOrEqual(fitted.height, 52.001)
                XCTAssertEqual(fitted.height / fitted.width, aspect, accuracy: 0.001)
            }
        }
    }
}

final class HeroLogoInkTests: XCTestCase {

    private let slot = CGSize(width: 300, height: 120)

    func testReferenceInkIsUnchanged() {
        XCTAssertEqual(HeroLogoFit.inkScale(coverage: HeroLogoFit.referenceInk), 1, accuracy: 0.001)
    }

    func testThinArtGrowsAndHeavyArtShrinks() {
        XCTAssertGreaterThan(HeroLogoFit.inkScale(coverage: 0.15), 1)
        XCTAssertLessThan(HeroLogoFit.inkScale(coverage: 0.55), 1)
    }

    func testScaleFallsMonotonicallyAsInkRises() {
        var previous = CGFloat.greatestFiniteMagnitude
        for step in 1...40 {
            let coverage = Double(step) / 40
            guard coverage <= HeroLogoFit.inkFadeStart else { break }
            let scale = HeroLogoFit.inkScale(coverage: coverage)
            XCTAssertLessThanOrEqual(scale, previous)
            previous = scale
        }
    }

    func testCurveIsContinuousAcrossItsWholeRange() {
        var previous = HeroLogoFit.inkScale(coverage: 0.001)
        for step in 1...1000 {
            let scale = HeroLogoFit.inkScale(coverage: Double(step) / 1000)
            XCTAssertLessThan(abs(scale - previous), 0.02, "step at coverage \(Double(step) / 1000)")
            previous = scale
        }
    }

    func testCorrectionIsDampedNotEqualising() {
        let half = HeroLogoFit.inkScale(coverage: HeroLogoFit.referenceInk / 2)
        XCTAssertGreaterThan(half, 1.15)
        XCTAssertLessThan(half, 1.35)
    }

    func testScaleIsClampedAtBothEnds() {
        for coverage in [0.0001, 0.005, 0.03, 0.94, 0.99] {
            let scale = HeroLogoFit.inkScale(coverage: coverage)
            XCTAssertGreaterThanOrEqual(scale, HeroLogoFit.minInkScale)
            XCTAssertLessThanOrEqual(scale, HeroLogoFit.maxInkScale)
        }
    }

    func testNonWordmarkCoverageIsLeftAlone() {
        XCTAssertEqual(HeroLogoFit.inkScale(coverage: 0.95), 1, accuracy: 0.0001)
        XCTAssertEqual(HeroLogoFit.inkScale(coverage: 0.0), 1, accuracy: 0.0001)
        XCTAssertEqual(HeroLogoFit.inkScale(coverage: 1.0), 1, accuracy: 0.0001)
    }

    func testCorrectionFadesOutSmoothlyRatherThanCuttingOff() {
        let justInside = HeroLogoFit.inkScale(coverage: HeroLogoFit.inkFadeEnd - 0.01)
        XCTAssertEqual(justInside, 1, accuracy: 0.02, "no jump at the far end of the fade")
        var previous = HeroLogoFit.inkScale(coverage: HeroLogoFit.inkFadeStart)
        for step in 1...20 {
            let coverage = HeroLogoFit.inkFadeStart
                + (HeroLogoFit.inkFadeEnd - HeroLogoFit.inkFadeStart) * Double(step) / 20
            let scale = HeroLogoFit.inkScale(coverage: coverage)
            XCTAssertGreaterThanOrEqual(scale, previous - 0.0001)
            XCTAssertLessThanOrEqual(scale, 1.0001)
            previous = scale
        }
    }

    func testDefaultCoverageMatchesTheUncorrectedFit() {
        let image = CGSize(width: 1000, height: 260)
        let plain = HeroLogoFit.fittedSize(for: image, maxWidth: slot.width, maxHeight: slot.height)
        let explicit = HeroLogoFit.fittedSize(
            for: image, maxWidth: slot.width, maxHeight: slot.height, coverage: 1
        )
        XCTAssertEqual(plain.width, explicit.width, accuracy: 0.001)
        XCTAssertEqual(plain.height, explicit.height, accuracy: 0.001)
    }

    func testInkChangesTheDrawnSizeForIdenticalShapes() {
        let image = CGSize(width: 1000, height: 300)
        let thin = HeroLogoFit.fittedSize(
            for: image, maxWidth: slot.width, maxHeight: slot.height, coverage: 0.14
        )
        let heavy = HeroLogoFit.fittedSize(
            for: image, maxWidth: slot.width, maxHeight: slot.height, coverage: 0.52
        )
        XCTAssertGreaterThan(thin.width * thin.height, heavy.width * heavy.height)
    }

    func testInkNarrowsTheSpreadRatherThanInvertingIt() {
        let image = CGSize(width: 1000, height: 300)
        func inkArea(_ coverage: Double) -> CGFloat {
            let size = HeroLogoFit.fittedSize(
                for: image, maxWidth: slot.width, maxHeight: slot.height, coverage: coverage
            )
            return size.width * size.height * CGFloat(coverage)
        }
        let thin = inkArea(0.14)
        let heavy = inkArea(0.52)
        XCTAssertLessThan(thin, heavy, "a thin logo must not end up inkier than a heavy one")

        func plainInkArea(_ coverage: Double) -> CGFloat {
            let size = HeroLogoFit.fittedSize(for: image, maxWidth: slot.width, maxHeight: slot.height)
            return size.width * size.height * CGFloat(coverage)
        }
        let before = plainInkArea(0.52) / plainInkArea(0.14)
        let after = heavy / thin
        XCTAssertLessThan(after, before, "the gap in painted ink must close, not widen")
    }

    func testInkNeverPushesALogoPastItsCeilings() {
        for coverage in [0.05, 0.14, 0.32, 0.6, 0.9] {
            let wide = HeroLogoFit.fittedSize(
                for: CGSize(width: 1000, height: 90),
                maxWidth: slot.width, maxHeight: slot.height, coverage: coverage
            )
            XCTAssertLessThanOrEqual(
                wide.width,
                slot.width * HeroLogoFit.widthFlex + 0.001,
                "ink must not widen a logo past the width ceiling at coverage \(coverage)"
            )
            let tall = HeroLogoFit.fittedSize(
                for: CGSize(width: 300, height: 1000),
                maxWidth: slot.width, maxHeight: slot.height, coverage: coverage
            )
            XCTAssertLessThanOrEqual(
                tall.height,
                slot.height * HeroLogoFit.heightFlex + 0.001,
                "ink must not heighten a logo past the height ceiling at coverage \(coverage)"
            )
        }
    }
}

final class HeroLogoPinnedBoxTests: XCTestCase {

    private let column = CGSize(width: 620, height: 200)

    private func pinned() -> CGSize {
        HeroLogoFit.pinnedBox(budget: column, drawnWidth: column.width)
    }

    private func drawn(aspect: CGFloat, in box: CGSize, coverage: Double = 1) -> CGSize {
        HeroLogoFit.fittedSize(
            for: CGSize(width: 1000, height: 1000 * aspect),
            maxWidth: box.width,
            maxHeight: box.height,
            coverage: coverage
        )
    }

    func testTheTradePreservesTheBudgetArea() {
        let box = pinned()
        XCTAssertEqual(
            box.width * box.height,
            column.width * column.height,
            accuracy: 0.5,
            "the width the pin takes must come back as height"
        )
        XCTAssertLessThan(box.width, column.width, "the nominal box must narrow")
        XCTAssertGreaterThan(box.height, column.height, "and grow taller by the same factor")
    }

    func testNoLogoIsEverDrawnWiderThanTheColumn() {
        let box = pinned()
        for aspect in [0.08, 0.11, 0.18, 0.25, 0.55, 0.85, 1.4, 2.2] as [CGFloat] {
            for coverage in [0.03, 0.12, 0.32, 0.55, 0.95] {
                let size = drawn(aspect: aspect, in: box, coverage: coverage)
                XCTAssertLessThanOrEqual(
                    size.width,
                    column.width + 0.001,
                    "aspect \(aspect) at coverage \(coverage) overran the column"
                )
            }
        }
    }

    func testTheUnpinnedBoxDidOverrunTheColumn() {
        let size = drawn(aspect: 0.18, in: column)
        XCTAssertGreaterThan(
            size.width,
            column.width,
            "a wide wordmark used to flex past the column it was capped to"
        )
    }

    func testEveryWideWordmarkLandsAtTheSameDrawnWidth() {
        let box = pinned()
        let widths = [0.08, 0.11, 0.18].map { drawn(aspect: $0, in: box).width }
        XCTAssertEqual(widths.max()! - widths.min()!, 0, accuracy: 0.001)
        XCTAssertEqual(widths[0], column.width, accuracy: 0.001)
    }

    func testInkStillMovesTheShapesThatDoNotReachTheCap() {
        let box = pinned()
        let thin = drawn(aspect: 0.85, in: box, coverage: 0.12)
        let heavy = drawn(aspect: 0.85, in: box, coverage: 0.55)
        XCTAssertGreaterThan(
            thin.width * thin.height,
            heavy.width * heavy.height,
            "a sparse wordmark must still be drawn larger than a dense one"
        )
    }

    func testAShapeThatClampsInNeitherBoxIsUnchanged() {
        let before = drawn(aspect: 0.55, in: column)
        let after = drawn(aspect: 0.55, in: pinned())
        XCTAssertEqual(before.width, after.width, accuracy: 0.001)
        XCTAssertEqual(before.height, after.height, accuracy: 0.001)
    }

    func testMaxHeightBoundsTheGiveBack() {
        let box = HeroLogoFit.pinnedBox(
            budget: column,
            drawnWidth: column.width,
            maxHeight: 210
        )
        XCTAssertEqual(box.height, 210, accuracy: 0.001)
        XCTAssertLessThan(box.width * box.height, column.width * column.height)
    }

    func testABudgetInsideTheCapIsUntouched() {
        let box = HeroLogoFit.pinnedBox(budget: column, drawnWidth: 10_000)
        XCTAssertEqual(box.width, column.width, accuracy: 0.001)
        XCTAssertEqual(box.height, column.height, accuracy: 0.001)
    }

    func testDegenerateInputReturnsTheBudget() {
        for bad in [CGSize(width: 0, height: 200), CGSize(width: 620, height: 0)] {
            XCTAssertEqual(HeroLogoFit.pinnedBox(budget: bad, drawnWidth: 620), bad)
        }
        XCTAssertEqual(HeroLogoFit.pinnedBox(budget: column, drawnWidth: 0), column)
    }
}

final class LogoToneLiftTests: XCTestCase {

    private func lift(needsHelp: Double?, luminance: Double) -> Double {
        LogoToneLift.lift(needsHelp: needsHelp, luminance: luminance)
    }

    func testDarkLogoInTroubleIsLifted() {
        XCTAssertGreaterThan(lift(needsHelp: 0.36, luminance: 0.34), 0.08)
    }

    func testDarkButReadableLogoIsLeftAlone() {
        XCTAssertEqual(lift(needsHelp: 0, luminance: 0.30), 0, accuracy: 0.0001)
    }

    func testBrightLogoInTroubleIsStillHelped() {
        XCTAssertGreaterThan(lift(needsHelp: 0.35, luminance: 0.72), 0)
    }

    func testLogoWithNoHeadroomIsNotLifted() {
        XCTAssertEqual(lift(needsHelp: 1, luminance: 1.0), 0, accuracy: 0.0001)
    }

    func testUnmeasuredArtworkIsLeftAlone() {
        XCTAssertEqual(lift(needsHelp: nil, luminance: 0.30), 0, accuracy: 0.0001)
    }

    func testLiftRisesWithNeedAndWithHeadroom() {
        var previous = -1.0
        for step in 0...20 {
            let value = lift(needsHelp: Double(step) / 20, luminance: 0.34)
            XCTAssertGreaterThanOrEqual(value, previous)
            previous = value
        }
        previous = Double.greatestFiniteMagnitude
        for step in 0...20 {
            let value = lift(needsHelp: 0.5, luminance: Double(step) / 20)
            XCTAssertLessThanOrEqual(value, previous)
            previous = value
        }
    }

    func testLiftIsContinuous() {
        var previous = lift(needsHelp: 0, luminance: 0.34)
        for step in 1...200 {
            let value = lift(needsHelp: Double(step) / 200, luminance: 0.34)
            XCTAssertLessThan(abs(value - previous), 0.02)
            previous = value
        }
    }

    func testLiftIsCapped() {
        for luminance in stride(from: 0.0, through: 1.0, by: 0.05) {
            XCTAssertLessThanOrEqual(lift(needsHelp: 1, luminance: luminance), LogoToneLift.liftCap)
        }
    }

    func testLiftRestoresSaturationRatherThanBleaching() {
        XCTAssertGreaterThan(LogoToneLift.saturationPerLift, 1)
        XCTAssertLessThanOrEqual(LogoToneLift.liftCap, 0.25, "a lift this large would wash the ink out")
    }
}

import CoreGraphics
import CoreModels
import XCTest
@testable import CoreUI

final class ExtendedArtworkGeometryTests: XCTestCase {
    func testPortraitReflectionPreservesTheCompletePosterAtEveryRowWidth() {
        for width in [CGFloat(90), 112, 132, 220, 280, 300, 420] {
            let height = width / ContinueWatchingCardShape.portraitAspectRatio
            let geometry = ExtendedArtworkGeometry(
                slot: CGSize(width: width, height: height), artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
                minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare
            )
            XCTAssertEqual(height, width * 1.5, accuracy: 0.001)
            XCTAssertEqual(geometry.renderedWidth / geometry.pictureHeight, 2.0 / 3.0, accuracy: 0.001)
            XCTAssertEqual(geometry.renderedWidth, width / 1.1, accuracy: 0.001)
            XCTAssertEqual(geometry.renderedWidth + geometry.sideReflectionWidth * 2, width, accuracy: 0.001)
            XCTAssertGreaterThan(geometry.sideReflectionWidth, 0)
            XCTAssertEqual(geometry.reflectionHeight,
                           geometry.pictureHeight * PlozzTheme.Metrics.continueWatchingPortraitReflectionShare,
                           accuracy: 0.001)
            XCTAssertEqual(geometry.reflectionStart, ContinueWatchingCardShape.portraitGeometry.reflectionStart,
                           accuracy: 0.001)
        }
    }

    func testProgressOnlyPortraitUsesTheStandardPosterWithoutAnExtension() {
        let aspect = ContinueWatchingPlaybackDetails.progressOnly.cardAspectRatio
        XCTAssertEqual(aspect, 2.0 / 3.0, accuracy: 0.001)
        let geometry = ExtendedArtworkGeometry(
            slot: CGSize(width: 200, height: 200 / aspect), artworkAspectRatio: 2.0 / 3.0, sideCrop: 0
        )
        XCTAssertEqual(geometry.reflectionHeight, 0)
        XCTAssertEqual(ContinueWatchingPlaybackDetails.detailed.cardAspectRatio,
                       ContinueWatchingCardShape.portraitAspectRatio)
    }

    func testAbsolutePlaybackReservationPreservesPosterAspectAndOuterSize() {
        let size = CGSize(width: 120, height: 180)
        for reserved: CGFloat in [24, 40, 54] {
            let geometry = ExtendedArtworkGeometry(
                slot: size, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
                minimumReflectionShare: 0.1, minimumReflectionHeight: reserved
            )
            XCTAssertEqual(geometry.reflectionHeight, reserved, accuracy: 0.001)
            XCTAssertEqual(geometry.pictureHeight + geometry.reflectionHeight, size.height, accuracy: 0.001)
            XCTAssertEqual(geometry.renderedWidth / geometry.pictureHeight, 2.0 / 3.0, accuracy: 0.001)
            XCTAssertEqual(geometry.renderedWidth + 2 * geometry.sideReflectionWidth, size.width, accuracy: 0.001)
        }
    }

    private let sixteenByNine: CGFloat = 16.0 / 9.0

    private func geometry(
        width: CGFloat = 480,
        height: CGFloat,
        sideCrop: CGFloat = 0
    ) -> ExtendedArtworkGeometry {
        ExtendedArtworkGeometry(
            slot: CGSize(width: width, height: height),
            artworkAspectRatio: sixteenByNine,
            sideCrop: sideCrop
        )
    }

    // MARK: The picture keeps its shape

    func testPictureKeepsItsAspectRatioWhenNothingIsTrimmed() {
        let result = geometry(height: 348)
        XCTAssertEqual(result.renderedWidth, 480, accuracy: 0.001)
        XCTAssertEqual(result.pictureHeight, 480 / sixteenByNine, accuracy: 0.001)
    }

    func testSideTrimMakesThePictureStandTaller() {
        let untrimmed = geometry(height: 348)
        let trimmed = geometry(height: 348, sideCrop: 0.03)
        XCTAssertGreaterThan(trimmed.pictureHeight, untrimmed.pictureHeight)
        XCTAssertLessThan(trimmed.reflectionHeight, untrimmed.reflectionHeight)
        XCTAssertEqual(trimmed.renderedWidth, 480 / 0.94, accuracy: 0.001)
        XCTAssertEqual(trimmed.pictureHeight, (480 / 0.94) / sixteenByNine, accuracy: 0.001)
    }

    func testRenderedWidthNeverFallsShortOfTheCard() {
        for crop in [CGFloat(0), 0.01, 0.03, 0.1, 0.25] {
            XCTAssertGreaterThanOrEqual(geometry(height: 348, sideCrop: crop).renderedWidth, 480)
        }
    }

    func testAbsurdSideCropIsFloored() {
        let absurd = geometry(height: 348, sideCrop: 0.9)
        XCTAssertEqual(absurd.renderedWidth, 480 / 0.5, accuracy: 0.001)
    }

    func testNegativeSideCropIsIgnoredRatherThanInverted() {
        XCTAssertEqual(geometry(height: 348, sideCrop: -0.2).renderedWidth, 480, accuracy: 0.001)
    }

    // MARK: The two bands

    func testBandsFillTheCardExactly() {
        for height in [CGFloat(200), 270, 300, 348, 400] {
            let result = geometry(height: height, sideCrop: 0.03)
            XCTAssertEqual(
                result.pictureHeight + result.reflectionHeight,
                height,
                accuracy: 0.001,
                "bands must add up to the card at height \(height)"
            )
        }
    }

    func testSixteenByNineSlotHasNoReflection() {
        let result = geometry(height: 480 / (16.0 / 9.0))
        XCTAssertEqual(result.reflectionHeight, 0, accuracy: 0.001)
        XCTAssertEqual(result.reflectionStart, 1, accuracy: 0.001)
    }

    func testShortSlotClampsThePictureInsteadOfOverflowing() {
        let result = geometry(height: 120)
        XCTAssertEqual(result.pictureHeight, 120, accuracy: 0.001)
        XCTAssertEqual(result.reflectionHeight, 0, accuracy: 0.001)
    }

    func testDegenerateSlotDoesNotProduceNegativeBands() {
        let empty = geometry(width: 0, height: 0)
        XCTAssertEqual(empty.pictureHeight, 0, accuracy: 0.001)
        XCTAssertEqual(empty.reflectionHeight, 0, accuracy: 0.001)
        XCTAssertEqual(empty.reflectionStart, 1, accuracy: 0.001)
    }

    func testMirrorLineIsScaleInvariant() {
        let small = geometry(width: 240, height: 174, sideCrop: 0.03)
        let large = geometry(width: 720, height: 522, sideCrop: 0.03)
        XCTAssertEqual(small.reflectionStart, large.reflectionStart, accuracy: 0.0001)
    }

    func testBandsDependOnTheDrawnShapeNotTheSource() {
        let result = ExtendedArtworkGeometry(
            slot: CGSize(width: 480, height: 348),
            artworkAspectRatio: sixteenByNine,
            sideCrop: 0.03
        )
        XCTAssertEqual(result.pictureHeight, (480 / 0.94) / sixteenByNine, accuracy: 0.001)
    }
}

final class ContinueWatchingCardShapeTests: XCTestCase {

    static let card: (width: CGFloat, height: CGFloat, stage: CGFloat) = {
        let width = PlozzTheme.Metrics.landscapeWidth * ContinueWatchingCardShape.widthScale
        let height = width / ContinueWatchingCardShape.aspectRatio
        return (width, height, height * ContinueWatchingCardShape.mirrorLine)
    }()

    static let chipInset = PlozzTheme.Metrics.resumeChipInset


    func testCardIsTallerThanItsArtwork() {
        XCTAssertLessThan(ContinueWatchingCardShape.aspectRatio, 16.0 / 9.0)
        XCTAssertGreaterThan(ContinueWatchingCardShape.geometry.reflectionHeight, 0)
    }

    func testCardStaysLandscape() {
        XCTAssertGreaterThan(ContinueWatchingCardShape.aspectRatio, 1.2)
    }

    func testPictureKeepsMostOfTheCard() {
        XCTAssertGreaterThan(ContinueWatchingCardShape.mirrorLine, 0.8)
        XCTAssertLessThan(ContinueWatchingCardShape.mirrorLine, 0.92)
    }

    func testAspectRatioFollowsTheChosenReflectionShare() {
        let share = PlozzTheme.Metrics.continueWatchingReflectionShare
        let geometry = ContinueWatchingCardShape.geometry
        XCTAssertEqual(
            geometry.reflectionHeight / geometry.pictureHeight,
            share,
            accuracy: 0.001
        )
    }

    func testScrimRunsWellAboveTheMirrorLine() {
        XCTAssertLessThan(ContinueWatchingCardShape.scrimStart, ContinueWatchingCardShape.mirrorLine)
        let run = 1 - ContinueWatchingCardShape.scrimStart
        let band = 1 - ContinueWatchingCardShape.mirrorLine
        XCTAssertGreaterThan(run, band * 1.5, "the ramp needs materially more distance than the band")
    }

    func testScrimLeavesTheTopOfThePictureAlone() {
        XCTAssertGreaterThan(ContinueWatchingCardShape.scrimStart, 0.6)
    }

    func testScrimIsLighterThanOnACardWithNoReflection() {
        XCTAssertLessThan(ContinueWatchingCardShape.scrimDepth, 0.78)
    }

    func testLogoSitsBetweenThePictureCentreAndTheCardCentre() {
        XCTAssertGreaterThan(
            ContinueWatchingCardShape.logoCenter,
            ContinueWatchingCardShape.mirrorLine / 2
        )
        XCTAssertLessThan(ContinueWatchingCardShape.logoCenter, 0.5)
    }

    func testLogoStaysInsideThePictureEvenWhenTall() {
        let card = Self.card
        let box = ContinueWatchingCardShape.logoBox(
            cardWidth: card.width,
            stage: card.stage,
            edgeInset: Self.chipInset
        )
        let tallest = box.height * HeroLogoFit.heightFlex
        let foot = ContinueWatchingCardShape.logoCenter
            + (tallest / card.height) / 2
        let head = ContinueWatchingCardShape.logoCenter
            - (tallest / card.height) / 2
        XCTAssertLessThan(foot, ContinueWatchingCardShape.mirrorLine)
        XCTAssertGreaterThan(head, 0)
    }

    func testWidestLogoKeepsClearOfTheCardEdges() {
        let card = Self.card
        let box = ContinueWatchingCardShape.logoBox(
            cardWidth: card.width,
            stage: card.stage,
            edgeInset: Self.chipInset
        )
        let widest = box.width * HeroLogoFit.widthFlex
        let margin = (card.width - widest) / 2

        XCTAssertLessThanOrEqual(widest, card.width * 0.81, "drawn no wider than ~80% of the card")
        XCTAssertGreaterThanOrEqual(
            margin,
            Self.chipInset,
            "a logo must sit no closer to the edge than the chip's own chrome"
        )
    }

    func testEdgeClearanceFollowsAnUnusuallyLargeChipInset() {
        let card = Self.card
        let hugeInset = card.width * 0.2
        let box = ContinueWatchingCardShape.logoBox(
            cardWidth: card.width,
            stage: card.stage,
            edgeInset: hugeInset
        )
        let widest = box.width * HeroLogoFit.widthFlex
        XCTAssertGreaterThanOrEqual((card.width - widest) / 2, hugeInset - 0.5)
    }

    func testEdgeClearancePreservesTheLogoAreaBudget() {
        let card = Self.card
        let box = ContinueWatchingCardShape.logoBox(
            cardWidth: card.width,
            stage: card.stage,
            edgeInset: Self.chipInset
        )
        let budget = (card.width * ContinueWatchingCardShape.logoWidthFraction)
            * (card.stage * ContinueWatchingCardShape.logoHeightFraction)
        let actual = box.width * box.height
        XCTAssertEqual(actual / budget, 1, accuracy: 0.03)
    }

    func testCardIsNarrowerThanAPlainLandscapeCard() {
        XCTAssertLessThan(ContinueWatchingCardShape.widthScale, 1)
        XCTAssertGreaterThan(ContinueWatchingCardShape.widthScale, 0.75)
    }

    func testLogoIsLargerThanTheFlatCardTreatment() {
        let flatWidth = PlozzTheme.Metrics.landscapeWidth
        let flatHeight = PlozzTheme.Metrics.landscapeHeight
        let width = flatWidth * ContinueWatchingCardShape.widthScale
        let cardHeight = width / ContinueWatchingCardShape.aspectRatio

        let was = (flatWidth * 0.66) * (flatHeight * 0.34)
        let now = (width * ContinueWatchingCardShape.logoWidthFraction)
            * (cardHeight
                * ContinueWatchingCardShape.mirrorLine
                * ContinueWatchingCardShape.logoHeightFraction)

        XCTAssertGreaterThan(now, was)
    }

    func testFourCardsAndAPeekFitOnAStandardTV() {
        let screen: CGFloat = 1920
        let leadingSafeArea: CGFloat = 60
        let metrics = PlozzMetrics(density: .standard, dynamicTypeSize: .large)
        let slot = metrics.cardSlotWidth(
            for: .landscape,
            cardStyle: .framed,
            showsSeriesArtwork: true
        )
        let pitch = slot + metrics.cardSpacing

        let fourthCardTrailingEdge = leadingSafeArea + 3 * pitch + slot
        XCTAssertLessThanOrEqual(
            fourthCardTrailingEdge,
            screen,
            "the fourth card must fit fully on screen"
        )

        let fifthCardLeadingEdge = leadingSafeArea + 4 * pitch
        let peek = screen - fifthCardLeadingEdge
        XCTAssertGreaterThan(peek, slot * 0.15, "the fifth card must visibly peek")
        XCTAssertLessThan(peek, slot * 0.5, "a half-shown fifth card is not a peek")
    }

    func testWideLogosAreTheOnesConstrainedByWidth() {
        XCTAssertLessThan(ContinueWatchingCardShape.logoWidthFraction, 0.9)
        let budget = ContinueWatchingCardShape.logoWidthFraction
            * ContinueWatchingCardShape.logoHeightFraction
        XCTAssertGreaterThan(budget, 0.35)
    }

    func testArtworkCarriesAnEvenDim() {
        XCTAssertGreaterThan(ContinueWatchingCardShape.artworkDim, 0.2)
        XCTAssertLessThan(ContinueWatchingCardShape.artworkDim, 0.45)
    }

    func testReflectionOverCoversItsOwnBand() {
        let card = ExtendedArtworkGeometry(
            slot: CGSize(width: 432, height: 313),
            artworkAspectRatio: 16.0 / 9.0,
            sideCrop: PlozzTheme.Metrics.continueWatchingArtworkSideCrop
        )
        XCTAssertGreaterThanOrEqual(card.renderedWidth, 432)
        XCTAssertGreaterThan(card.pictureHeight, card.reflectionHeight)
    }
}

final class ArtworkGradientRampTests: XCTestCase {

    func testRampStartsAtExactlyZero() {
        let stops = ArtworkGradientRamp.stops(peak: 0.55, from: 0, to: 1)
        XCTAssertEqual(ArtworkGradientRamp.eased(0, bias: 1), 0, accuracy: 0.0001)
        XCTAssertEqual(stops.first?.location, 0)
    }

    func testRampReachesItsPeakAtTheEnd() {
        XCTAssertEqual(ArtworkGradientRamp.eased(1, bias: 1), 1, accuracy: 0.0001)
        XCTAssertEqual(ArtworkGradientRamp.stops(peak: 0.55, from: 0.3, to: 1).last?.location, 1)
    }

    func testRampEasesInAndOutRatherThanRunningStraight() {
        let f = { ArtworkGradientRamp.eased($0, bias: 1) }
        XCTAssertLessThan(f(0.1), 0.1)
        XCTAssertGreaterThan(f(0.9), 0.9)
        XCTAssertEqual(f(0.5), 0.5, accuracy: 0.0001)
    }

    func testRampRisesMonotonically() {
        var previous: CGFloat = -1
        for step in 0...20 {
            let value = ArtworkGradientRamp.eased(CGFloat(step) / 20, bias: 1.4)
            XCTAssertGreaterThanOrEqual(value, previous)
            previous = value
        }
    }

    func testRampIsClampedOutsideItsRange() {
        XCTAssertEqual(ArtworkGradientRamp.eased(-3, bias: 1), 0, accuracy: 0.0001)
        XCTAssertEqual(ArtworkGradientRamp.eased(4, bias: 1), 1, accuracy: 0.0001)
    }

    func testBiasHoldsTheRampLighterForLonger() {
        for t in [CGFloat(0.2), 0.4, 0.6, 0.8] {
            XCTAssertLessThan(
                ArtworkGradientRamp.eased(t, bias: 1.4),
                ArtworkGradientRamp.eased(t, bias: 1)
            )
        }
        XCTAssertEqual(ArtworkGradientRamp.eased(0, bias: 1.4), 0, accuracy: 0.0001)
        XCTAssertEqual(ArtworkGradientRamp.eased(1, bias: 1.4), 1, accuracy: 0.0001)
    }

    func testStopsAreOrderedAndInsideTheirSpan() {
        let stops = ArtworkGradientRamp.stops(peak: 0.78, from: 0.8, to: 1)
        XCTAssertGreaterThan(stops.count, 2, "a two-stop ramp is the straight line this replaces")
        for (earlier, later) in zip(stops, stops.dropFirst()) {
            XCTAssertLessThanOrEqual(earlier.location, later.location)
        }
        XCTAssertEqual(stops.first?.location, 0.8)
        XCTAssertEqual(stops.last?.location, 1)
    }

    func testFadingStopsRunFromPeakToNothing() {
        let stops = ArtworkGradientRamp.fadingStops(peak: 0.5, from: 0, to: 0.34)
        XCTAssertEqual(stops.first?.location, 0)
        XCTAssertEqual(stops.last?.location, 0.34)
        for (earlier, later) in zip(stops, stops.dropFirst()) {
            XCTAssertLessThanOrEqual(earlier.location, later.location)
        }
    }

    func testDegenerateSpanStillProducesAUsableStop() {
        XCTAssertEqual(ArtworkGradientRamp.stops(peak: 0.5, from: 0.6, to: 0.6).count, 1)
        XCTAssertEqual(ArtworkGradientRamp.fadingStops(peak: 0.5, from: 1, to: 0).count, 1)
    }

    func testWashAndScrimCompoundSmoothlyRatherThanToNearBlack() {
        let washPeak: CGFloat = 0.34
        let scrimPeak = ContinueWatchingCardShape.scrimDepth
        let mirror = ContinueWatchingCardShape.mirrorLine
        let scrimStart = ContinueWatchingCardShape.scrimStart

        func scrim(atCard y: CGFloat) -> CGFloat {
            scrimPeak * ArtworkGradientRamp.eased((y - scrimStart) / (1 - scrimStart), bias: 1)
        }
        func combined(atCard y: CGFloat) -> CGFloat {
            let wash = y < mirror
                ? 0
                : washPeak * ArtworkGradientRamp.eased((y - mirror) / (1 - mirror), bias: 1.4)
            return 1 - (1 - wash) * (1 - scrim(atCard: y))
        }

        XCTAssertEqual(
            washPeak * ArtworkGradientRamp.eased(0, bias: 1.4), 0, accuracy: 0.0001
        )
        XCTAssertGreaterThan(combined(atCard: 1), 0.75)
        XCTAssertLessThan(combined(atCard: 1), 0.85)
        XCTAssertEqual(combined(atCard: 0.5), 0, accuracy: 0.001)
        var previous: CGFloat = -1
        for step in 0...40 {
            let value = combined(atCard: CGFloat(step) / 40)
            XCTAssertGreaterThanOrEqual(value, previous)
            previous = value
        }
    }
}

#if canImport(SwiftUI)
import CoreModels
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

final class ContinueWatchingDynamicTypeTests: XCTestCase {

    private func width(_ size: DynamicTypeSize) -> CGFloat {
        PlozzMetrics(density: .standard, dynamicTypeSize: size).continueWatchingWidth
    }

    func testDefaultTextSizeIsUnchanged() {
        let metrics = PlozzMetrics(density: .standard, dynamicTypeSize: .large)
        XCTAssertEqual(
            metrics.continueWatchingWidth,
            (metrics.landscapeWidth * ContinueWatchingCardShape.widthScale).rounded(),
            accuracy: 1
        )
    }

    func testLargerTextWidensTheCard() {
        if assertFixedMetricsOnUnscaledPlatform() { return }
        XCTAssertGreaterThan(width(.accessibility1), width(.large))
    }

    func testWidthNeverShrinksAsTextGrows() {
        let sizes: [DynamicTypeSize] = [
            .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge,
            .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5
        ]
        for (smaller, larger) in zip(sizes, sizes.dropFirst()) {
            XCTAssertLessThanOrEqual(
                width(smaller),
                width(larger),
                "\(larger) must not be narrower than \(smaller)"
            )
        }
    }

    func testWidthIsCappedAtTheAccessibilitySizes() {
        let base = width(.large)
        XCTAssertLessThanOrEqual(width(.accessibility5), base * 1.6 + 1)
    }

    func testProgressBarGrowsWithLargeTextOnly() {
        if assertFixedMetricsOnUnscaledPlatform() { return }
        let base = PlozzMetrics(density: .standard, dynamicTypeSize: .large)
        let large = PlozzMetrics(density: .standard, dynamicTypeSize: .accessibility1)
        XCTAssertGreaterThan(large.resumeChipBarHeight, base.resumeChipBarHeight)
    }

    func testProgressBarWidthCeilingGrowsButStaysDamped() {
        if assertFixedMetricsOnUnscaledPlatform() { return }
        let base = PlozzMetrics(density: .standard, dynamicTypeSize: .large)
        let large = PlozzMetrics(density: .standard, dynamicTypeSize: .accessibility5)
        XCTAssertGreaterThan(large.resumeChipBarWidth, base.resumeChipBarWidth)
        let fontGrowth = large.resumeChipFontSize / base.resumeChipFontSize
        let widthGrowth = large.resumeChipBarWidth / base.resumeChipBarWidth
        XCTAssertLessThan(widthGrowth, fontGrowth, "the bar must grow more slowly than the text")
    }

    func testProgressBarHeightGrowthIsDampedAndCapped() {
        if assertFixedMetricsOnUnscaledPlatform() { return }
        let base = PlozzMetrics(density: .standard, dynamicTypeSize: .large)
        let biggest = PlozzMetrics(density: .standard, dynamicTypeSize: .accessibility5)
        let fontGrowth = biggest.resumeChipFontSize / base.resumeChipFontSize
        let barGrowth = biggest.resumeChipBarHeight / base.resumeChipBarHeight
        XCTAssertGreaterThan(barGrowth, 1)
        XCTAssertLessThan(barGrowth, fontGrowth, "the bar must grow more slowly than the text")
        XCTAssertLessThanOrEqual(barGrowth, 1.5 + 0.01)
    }

    func testDefaultTextSizeKeepsTheTunedBarExactly() {
        let metrics = PlozzMetrics(density: .standard, dynamicTypeSize: .large)
        XCTAssertEqual(metrics.resumeChipBarWidth, PlozzTheme.Metrics.resumeChipBarWidth)
        XCTAssertEqual(metrics.resumeChipBarHeight, PlozzTheme.Metrics.resumeChipBarHeight)
        XCTAssertEqual(metrics.heroProgressBarHeight, 10)
    }

    func testSmallerTextDoesNotShrinkTheBar() {
        let base = PlozzMetrics(density: .standard, dynamicTypeSize: .large)
        for size in [DynamicTypeSize.xSmall, .small, .medium] {
            let metrics = PlozzMetrics(density: .standard, dynamicTypeSize: size)
            XCTAssertEqual(metrics.resumeChipBarHeight, base.resumeChipBarHeight)
            XCTAssertEqual(metrics.resumeChipBarWidth, base.resumeChipBarWidth)
            XCTAssertEqual(metrics.heroProgressBarHeight, base.heroProgressBarHeight)
        }
    }

    func testHeroPlayButtonBarAdaptsToText() {
        if assertFixedMetricsOnUnscaledPlatform() { return }
        let base = PlozzMetrics(density: .standard, dynamicTypeSize: .large)
        let large = PlozzMetrics(density: .standard, dynamicTypeSize: .accessibility1)
        XCTAssertGreaterThan(large.heroProgressBarHeight, base.heroProgressBarHeight)
        let fontGrowth = large.resumeChipFontSize / base.resumeChipFontSize
        let barGrowth = large.heroProgressBarHeight / base.heroProgressBarHeight
        XCTAssertLessThan(barGrowth, fontGrowth)
    }

    private func assertFixedMetricsOnUnscaledPlatform(
        file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        #if canImport(UIKit)
        let traits = UITraitCollection(
            preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge
        )
        let growth = UIFontMetrics(forTextStyle: .subheadline)
            .scaledValue(for: 100, compatibleWith: traits) / 100
        guard growth == 1 else { return false }
        #endif
        let base = PlozzMetrics(density: .standard, dynamicTypeSize: .large)
        for size in [DynamicTypeSize.accessibility1, .accessibility5] {
            let large = PlozzMetrics(density: .standard, dynamicTypeSize: size)
            XCTAssertEqual(large.resumeChipFontSize, base.resumeChipFontSize, file: file, line: line)
            XCTAssertEqual(large.continueWatchingWidth, base.continueWatchingWidth, file: file, line: line)
            XCTAssertEqual(large.resumeChipBarWidth, base.resumeChipBarWidth, file: file, line: line)
            XCTAssertEqual(large.resumeChipBarHeight, base.resumeChipBarHeight, file: file, line: line)
            XCTAssertEqual(large.heroProgressBarHeight, base.heroProgressBarHeight, file: file, line: line)
        }
        return true
    }

    func testHeroBarIsHeavierThanTheCardChipBar() {
        for size in [DynamicTypeSize.large, .accessibility1, .accessibility5] {
            let metrics = PlozzMetrics(density: .standard, dynamicTypeSize: size)
            XCTAssertGreaterThanOrEqual(
                metrics.heroProgressBarHeight,
                metrics.resumeChipBarHeight,
                "hero bar should not be lighter than the card chip's at \(size)"
            )
        }
    }

    func testProgressBarIsNeverAHairline() {
        for density in [UIDensity.compact, .standard, .extraLarge] {
            for size in [DynamicTypeSize.xSmall, .large, .accessibility5] {
                let metrics = PlozzMetrics(density: density, dynamicTypeSize: size)
                XCTAssertGreaterThanOrEqual(metrics.resumeChipBarHeight, 3)
            }
        }
    }

    func testRailSlotFollowsTheCardWidth() {
        let metrics = PlozzMetrics(density: .standard, dynamicTypeSize: .accessibility1)
        let slot = metrics.cardSlotWidth(
            for: .landscape,
            cardStyle: .framed,
            showsSeriesArtwork: true
        )
        XCTAssertEqual(slot, metrics.continueWatchingWidth + metrics.cardInset * 2, accuracy: 0.5)
        XCTAssertEqual(
            metrics.cardSlotWidth(for: .landscape, cardStyle: .framed),
            metrics.landscapeCardSlotWidth,
            accuracy: 0.5
        )
    }
}
#endif

final class ContinueWatchingAdaptiveDimTests: XCTestCase {

    private func tone(_ r: Double, _ g: Double, _ b: Double) -> ResolvedLogoTone {
        ResolvedLogoTone(
            luminance: 0.2126 * r + 0.7152 * g + 0.0722 * b,
            coverage: 0.3, red: r, green: g, blue: b
        )
    }

    private func backdrop(_ r: Double, _ g: Double, _ b: Double) -> HeroBackgroundSample {
        HeroBackgroundSample(
            red: r, green: g, blue: b,
            luminance: 0.2126 * r + 0.7152 * g + 0.0722 * b
        )
    }

    private func dim(_ logo: ResolvedLogoTone?, _ background: HeroBackgroundSample?) -> CGFloat {
        ContinueWatchingCardShape.artworkDim(logo: logo, background: background)
    }

    private var brightAndClear: CGFloat {
        dim(tone(0.85, 0.15, 0.12), backdrop(0.55, 0.62, 0.72))
    }

    func testBrightArtworkUses40PercentDimWithA65PercentMaximum() {
        XCTAssertEqual(brightAndClear, 0.40, accuracy: 0.001)
        let matching = dim(tone(0.85, 0.65, 0.30), backdrop(0.85, 0.65, 0.30))
        XCTAssertEqual(matching, 0.65, accuracy: 0.001)
        XCTAssertEqual(matching - brightAndClear, 0.25, accuracy: 0.001)
    }

    func testLogoOnArtworkOfItsOwnColourIsHelped() {
        let boosted = dim(tone(0.85, 0.45, 0.15), backdrop(0.75, 0.38, 0.12))
        XCTAssertGreaterThan(boosted, brightAndClear + 0.1)
    }

    func testBoldLogoOnADarkBackdropIsLeftAlone() {
        let yellowOnNight = dim(tone(0.95, 0.80, 0.15), backdrop(0.06, 0.08, 0.16))
        XCTAssertLessThan(yellowOnNight, ContinueWatchingCardShape.artworkDim * 0.6)
    }

    func testDarkArtworkIsBarelyDimmed() {
        let dark = dim(tone(0.92, 0.92, 0.92), backdrop(0.10, 0.10, 0.12))
        let bright = dim(tone(0.92, 0.92, 0.92), backdrop(0.62, 0.62, 0.60))
        XCTAssertLessThan(dark, bright)
        XCTAssertLessThan(dark, ContinueWatchingCardShape.artworkDim * 0.7)
    }

    func testDarkArtworkStillGetsHelpWhenTheLogoBlends() {
        let blends = dim(tone(0.55, 0.15, 0.12), backdrop(0.15, 0.08, 0.05))
        let clear = dim(tone(0.95, 0.95, 0.95), backdrop(0.15, 0.08, 0.05))
        XCTAssertGreaterThan(blends, clear + 0.05)
    }

    func testHueAloneIsEnoughSeparation() {
        let logo = tone(0.80, 0.12, 0.12)
        let sky = backdrop(0.20, 0.45, 0.75)
        XCTAssertLessThan(
            abs(logo.luminance - sky.luminance), 0.2,
            "fixture must actually be a luminance match for this test to mean anything"
        )
        XCTAssertEqual(dim(logo, sky), brightAndClear, accuracy: 0.02)
    }

    func testBrightnessAloneIsEnoughSeparation() {
        let white = tone(0.97, 0.97, 0.97)
        let grey = backdrop(0.62, 0.62, 0.62)
        XCTAssertEqual(dim(white, grey), brightAndClear, accuracy: 0.02)
    }

    func testUnknownInputsAreTheBaseDim() {
        let base = ContinueWatchingCardShape.artworkDim
        XCTAssertEqual(dim(nil, nil), base, accuracy: 0.001)
        XCTAssertEqual(dim(tone(0.5, 0.5, 0.5), nil), base, accuracy: 0.001)
        XCTAssertEqual(dim(nil, backdrop(0.5, 0.5, 0.5)), base, accuracy: 0.001)
    }

    func testDimRisesSmoothlyAsTonesConverge() {
        let logo = tone(0.70, 0.55, 0.30)
        var last = dim(logo, backdrop(0, 0, 0))
        for step in 1...40 {
            let t = Double(step) / 40
            let value = dim(logo, backdrop(0.70 * t, 0.55 * t, 0.30 * t))
            XCTAssertLessThan(abs(value - last), 0.03, "step at t=\(t)")
            last = value
        }
        XCTAssertGreaterThan(last, dim(logo, backdrop(0, 0, 0)) + 0.05)
    }

    func testSameLogoIsTreatedDifferentlyByItsBackdrop() {
        let logo = tone(0.90, 0.62, 0.18)
        let onDark = dim(logo, backdrop(0.07, 0.09, 0.15))
        let onItsOwnColour = dim(logo, backdrop(0.82, 0.55, 0.16))
        XCTAssertGreaterThan(onItsOwnColour, onDark + 0.2)
    }

    func testDimStaysWithinBounds() {
        for r in stride(from: 0.0, through: 1.0, by: 0.1) {
            for l in stride(from: 0.0, through: 1.0, by: 0.25) {
                let value = dim(tone(l, l, l), backdrop(r, r, r))
                XCTAssertGreaterThan(value, 0)
                XCTAssertLessThanOrEqual(value, 0.65)
            }
        }
    }

    func testBrightnessScaleIsSmoothAndRising() {
        var previous = ContinueWatchingCardShape.brightnessScale(0)
        XCTAssertGreaterThan(previous, 0, "even black artwork keeps a little dim")
        for step in 1...200 {
            let value = ContinueWatchingCardShape.brightnessScale(Double(step) / 200)
            XCTAssertGreaterThanOrEqual(value, previous - 0.0001)
            XCTAssertLessThan(abs(value - previous), 0.02)
            previous = value
        }
        XCTAssertEqual(ContinueWatchingCardShape.brightnessScale(1), 1, accuracy: 0.001)
    }
}

final class ContinueWatchingBrightInkTests: XCTestCase {

    private func dim(brightInk: Double) -> CGFloat {
        ContinueWatchingCardShape.artworkDim(
            logo: ResolvedLogoTone(
                luminance: 0.62, coverage: 0.3,
                red: 0.85, green: 0.55, blue: 0.72, brightInk: brightInk
            ),
            background: HeroBackgroundSample(
                red: 0.75, green: 0.70, blue: 0.80, luminance: 0.72
            )
        )
    }

    func testBrightInkEarnsABrighterCard() {
        XCTAssertLessThan(dim(brightInk: 0.40), dim(brightInk: 0.0) - 0.08)
    }

    func testBrightInkDoesNotFullyExcuseALogo() {
        let outlined = dim(brightInk: 0.35)
        let none = dim(brightInk: 0.0)
        let clear = ContinueWatchingCardShape.artworkDim(
            logo: ResolvedLogoTone(
                luminance: 0.95, coverage: 0.3,
                red: 0.97, green: 0.97, blue: 0.97, brightInk: 1
            ),
            background: HeroBackgroundSample(red: 0.05, green: 0.05, blue: 0.07, luminance: 0.05)
        )
        XCTAssertLessThan(outlined, none)
        XCTAssertGreaterThan(outlined, clear)
    }

    func testBrightInkResponseIsSmoothAndMonotonic() {
        var previous = dim(brightInk: 0)
        for step in 1...100 {
            let value = dim(brightInk: Double(step) / 100)
            XCTAssertLessThanOrEqual(value, previous + 0.0001)
            XCTAssertLessThan(abs(value - previous), 0.02)
            previous = value
        }
    }

    func testLogosWithoutBrightInkAreUnchanged() {
        let thinOrange = ResolvedLogoTone(
            luminance: 0.51, coverage: 0.12,
            red: 0.85, green: 0.45, blue: 0.15, brightInk: 0
        )
        let fire = HeroBackgroundSample(red: 0.75, green: 0.38, blue: 0.12, luminance: 0.44)
        XCTAssertGreaterThan(
            ContinueWatchingCardShape.artworkDim(logo: thinOrange, background: fire),
            ContinueWatchingCardShape.artworkDim
        )
    }
}

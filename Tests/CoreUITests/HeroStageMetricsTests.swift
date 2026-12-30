import CoreGraphics
import XCTest
@testable import CoreUI

final class HeroStageMetricsTests: XCTestCase {

    private let windowHeights: [CGFloat] = [667, 844, 956]

    private func height(
        window: CGFloat?,
        accessibilityExtra: CGFloat = 0
    ) -> CGFloat {
        HeroStageMetrics.portraitHomeHeight(
            windowHeight: window,
            fallback: 610,
            accessibilityExtra: accessibilityExtra
        )
    }

    func testLeavesTheNextRowPeekingOnEveryPhone() {
        for window in windowHeights {
            let hero = height(window: window)
            XCTAssertLessThan(hero, window, "window \(window)")
            XCTAssertGreaterThanOrEqual(
                window - hero,
                100,
                "window \(window)"
            )
        }
    }

    func testGrowsWithThePhone() {
        XCTAssertGreaterThan(height(window: 956), height(window: 844))
    }

    func testFallsBackUntilTheWindowHasBeenMeasured() {
        XCTAssertEqual(height(window: nil), 610)
        XCTAssertEqual(
            height(window: 0, accessibilityExtra: 160),
            770
        )
    }

    func testDynamicTypeAllowanceSurvivesTheClamp() {
        XCTAssertEqual(
            height(window: 4000, accessibilityExtra: 160),
            HeroStageMetrics.portraitHomeMaximumHeight + 160
        )
    }

    func testAccessibilityTextNeverPushesTheHeroPastTheWindow() {
        for window in windowHeights + [667] {
            let hero = height(window: window, accessibilityExtra: 160)
            XCTAssertLessThanOrEqual(
                hero,
                window - HeroStageMetrics.minimumPeek + 0.001,
                "window \(window)"
            )
        }
    }

    func testAccessibilityTextStillGetsExtraRoomWhereItFits() {
        for window in windowHeights + [667] {
            XCTAssertGreaterThanOrEqual(
                height(window: window, accessibilityExtra: 160),
                height(window: window),
                "window \(window)"
            )
        }
    }

    func testPeekGuaranteeNeverCollapsesTheHero() {
        XCTAssertEqual(
            height(window: 120),
            HeroStageMetrics.portraitHomeMinimumHeight
        )
    }

    func testShortWindowKeepsTheFloor() {
        XCTAssertEqual(
            height(window: 568),
            HeroStageMetrics.portraitHomeMinimumHeight
        )
    }

    func testMirrorsTheShortfallInsteadOfCroppingIt() {
        let geometry = HeroStageMetrics.geometry(width: 440, height: 727)
        XCTAssertGreaterThan(geometry.reflectionHeight, 0)
        XCTAssertEqual(
            HeroStageMetrics.topReflectionHeight + geometry.pictureHeight + geometry.reflectionHeight,
            727,
            accuracy: 0.001
        )
        XCTAssertEqual(
            geometry.pictureHeight,
            440 / HeroStageMetrics.portraitPictureAspectRatio,
            accuracy: 0.001
        )
    }

    func testTopReflectionReservesExactly24PointsWithoutGrowingTheStage() {
        XCTAssertEqual(HeroStageMetrics.topReflectionHeight, 24)
        for (width, height) in [(CGFloat(375), CGFloat(520)), (402, 664), (440, 727), (393, 444)] {
            let geometry = HeroStageMetrics.geometry(width: width, height: height)
            XCTAssertEqual(24 + geometry.pictureHeight + geometry.reflectionHeight, height, accuracy: 0.001)
            XCTAssertLessThanOrEqual(geometry.pictureHeight, height - 24)
            XCTAssertGreaterThanOrEqual(geometry.reflectionHeight, 0)
        }
    }

    func testTopReflectionDoesNotOverrunAnUnmeasuredOrTinyStage() {
        for height in [CGFloat.zero, 12, 24] {
            let geometry = HeroStageMetrics.geometry(width: 393, height: height)
            XCTAssertEqual(geometry.pictureHeight, 0)
            XCTAssertEqual(geometry.reflectionHeight, 0)
        }
    }

    func testCapsHowMuchOfTheStageTheMirrorMayTake() {
        let geometry = HeroStageMetrics.geometry(width: 393, height: 900)
        let total = geometry.pictureHeight + geometry.reflectionHeight
        let share = geometry.reflectionHeight / total
        XCTAssertGreaterThan(share, 0)
        XCTAssertLessThanOrEqual(
            share,
            HeroStageMetrics.maximumReflectionShare + 0.001
        )
    }

    func testNoMirrorWhenThePictureAlreadyFillsTheStage() {
        let geometry = HeroStageMetrics.geometry(width: 440, height: 400)
        XCTAssertEqual(geometry.reflectionHeight, 0)
        XCTAssertEqual(HeroStageMetrics.sideCrop(width: 440, height: 400), 0)
    }

    func testDegenerateSizesDoNotCrop() {
        XCTAssertEqual(HeroStageMetrics.sideCrop(width: 0, height: 700), 0)
        XCTAssertEqual(HeroStageMetrics.sideCrop(width: 393, height: 0), 0)
    }

    // MARK: The bottom dissolve

    private func meltStart(
        width: CGFloat,
        height: CGFloat,
        dark: Bool = true
    ) -> CGFloat {
        HeroStageMetrics.meltStart(
            width: width,
            height: height,
            mirrorScale: dark ? 1.0 : 0.86,
            floor: dark ? 0.62 : 0.38
        )
    }

    func testNarrowPhoneWithNoMirrorStillGetsARealDissolve() {
        let height: CGFloat = 520
        let geometry = HeroStageMetrics.geometry(width: 375, height: height)
        XCTAssertEqual(geometry.reflectionHeight, 0)
        XCTAssertEqual(geometry.reflectionStart, 1)

        let span = (1 - meltStart(width: 375, height: height)) * height
        XCTAssertGreaterThanOrEqual(span, HeroStageMetrics.minimumMeltSpan - 0.001)
    }

    func testEveryPhoneGetsAtLeastTheMinimumMeltSpan() {
        let stages: [(CGFloat, CGFloat)] = [(375, 520), (402, 664), (440, 727)]
        for (width, height) in stages {
            for dark in [true, false] {
                let start = meltStart(width: width, height: height, dark: dark)
                let span = (1 - start) * height
                XCTAssertGreaterThanOrEqual(
                    span,
                    HeroStageMetrics.minimumMeltSpan - 0.001,
                    "\(width)x\(height) dark=\(dark)"
                )
                XCTAssertGreaterThan(start, 0, "\(width)x\(height)")
                XCTAssertLessThan(start, 1, "\(width)x\(height)")
            }
        }
    }

    func testKeepsThePictureWholeDownToTheMirrorLineWhenThereIsRoom() {
        let height: CGFloat = 727
        let mirrorLine = (HeroStageMetrics.topReflectionHeight
            + HeroStageMetrics.geometry(width: 440, height: height).pictureHeight) / height
        XCTAssertLessThan(mirrorLine, 1)

        let start = meltStart(width: 440, height: height)
        XCTAssertGreaterThan(start, 0.7)
        XCTAssertLessThanOrEqual(start, mirrorLine + 0.001)
    }

    func testLightModeStartsNoLaterThanDark() {
        for (width, height) in [(375.0 as CGFloat, 520.0 as CGFloat), (440, 727)] {
            XCTAssertLessThanOrEqual(
                meltStart(width: width, height: height, dark: false),
                meltStart(width: width, height: height, dark: true) + 0.001,
                "\(width)x\(height)"
            )
        }
    }

    func testMinimumMeltSpanNeverEatsMoreThanHalfTheHero() {
        XCTAssertEqual(meltStart(width: 375, height: 100), 0.5, accuracy: 0.001)
    }

    func testMeltStartFallsBackOnDegenerateSizes() {
        XCTAssertEqual(meltStart(width: 0, height: 520), 0.62)
        XCTAssertEqual(meltStart(width: 375, height: 0), 0.62)
    }

    func testCompactDetailProtectsTextAcrossExistingStageSizes() {
        for width in [CGFloat(320), 375, 393, 440] {
            for height in [CGFloat(610), 770] {
                for isLight in [false, true] {
                    let start = HeroStageMetrics.compactDetailMeltStart(
                        width: width, height: height, isLight: isLight
                    )
                    XCTAssertGreaterThan(start, 0)
                    XCTAssertLessThanOrEqual(start, isLight ? 0.4 : 0.5)
                    XCTAssertLessThan(
                        start,
                        meltStart(width: width, height: height, dark: !isLight),
                        "The shorter detail stage must not wait for Home's late dissolve."
                    )
                    XCTAssertGreaterThanOrEqual((1 - start) * height, HeroStageMetrics.minimumMeltSpan)
                }
                let geometry = HeroStageMetrics.geometry(width: width, height: height)
                XCTAssertEqual(
                    HeroStageMetrics.topReflectionHeight + geometry.pictureHeight + geometry.reflectionHeight,
                    height, accuracy: 0.01
                )
                XCTAssertLessThanOrEqual(geometry.reflectionHeight / height, HeroStageMetrics.maximumReflectionShare + 0.001)
            }
        }
    }

    func testCompactDetailDissolveHasFiniteEarlyLayoutFallbacks() {
        for (width, height) in [(CGFloat.zero, CGFloat(610)), (393, 0)] {
            for isLight in [false, true] {
                let start = HeroStageMetrics.compactDetailMeltStart(
                    width: width, height: height, isLight: isLight
                )
                XCTAssertTrue(start.isFinite)
                XCTAssertGreaterThanOrEqual(start, 0)
                XCTAssertLessThanOrEqual(start, 0.5)
            }
        }
    }
}

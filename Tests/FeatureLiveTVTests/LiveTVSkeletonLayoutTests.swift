#if canImport(SwiftUI)
import CoreModels
import SwiftUI
import XCTest
@testable import FeatureLiveTV

@MainActor
final class LiveTVSkeletonLayoutTests: XCTestCase {
    #if os(tvOS)
    func testHorizontalNavigationInsetsBrowsingWithoutShrinkingFullscreenBounds() {
        let keylines = EdgeInsets(top: 124, leading: 96, bottom: 0, trailing: 80)
        for safeArea in [
            EdgeInsets(),
            EdgeInsets(top: 60, leading: 80, bottom: 0, trailing: 80),
            EdgeInsets(top: 90, leading: 90, bottom: 0, trailing: 70)
        ] {
            let size = CGSize(
                width: 1920 - safeArea.leading - safeArea.trailing,
                height: 1080 - safeArea.top
            )
            let layout = LiveTVPreviewLayout(
                size: size, safeAreaInsets: safeArea,
                nativeNavigation: true, topNavigationInsets: keylines
            )
            let frame = layout.contentFrame.offsetBy(dx: safeArea.leading, dy: safeArea.top)
            XCTAssertEqual(frame.minY, 140)
            XCTAssertEqual(frame.minX, 96)
            XCTAssertEqual(frame.maxX, 1840)
            XCTAssertEqual(layout.bounds.offsetBy(dx: safeArea.leading, dy: safeArea.top),
                           CGRect(x: 0, y: 0, width: 1920, height: 1080))
            let skeleton = LiveTVPreviewLayout(
                size: size, safeAreaInsets: safeArea,
                topNavigationInsets: keylines
            )
            XCTAssertEqual(skeleton.contentFrame, layout.contentFrame)
        }
    }

    func testPinnedGuideHorizontalGeometryIgnoresTransientTitleSafeInsets() {
        let screen = CGSize(width: 1920, height: 1080)
        for navigationInset: CGFloat in [0, 64] {
            let reference = LiveTVPreviewLayout(size: screen, navigationInset: navigationInset)
            for leading: CGFloat in [0, 32, 64, 80, 90] {
                for trailing: CGFloat in [0, 80, 90] {
                    let layout = LiveTVPreviewLayout(
                        size: CGSize(width: screen.width - leading - trailing, height: screen.height),
                        safeAreaInsets: EdgeInsets(top: 0, leading: leading, bottom: 0, trailing: trailing),
                        navigationInset: navigationInset
                    )
                    let frame = layout.contentFrame.offsetBy(dx: leading, dy: 0)
                    XCTAssertEqual(frame, reference.contentFrame)
                    XCTAssertEqual(layout.guideWidth, reference.guideWidth)
                    XCTAssertEqual(layout.videoFrame.offsetBy(dx: leading, dy: 0), reference.videoFrame)
                }
            }
        }
    }
    #endif

    func testHeroArtworkGeometryUsesTheSameLayoutAtEveryViewport() {
        for size in [CGSize(width: 1920, height: 1080), CGSize(width: 1024, height: 768),
                     CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)] {
            for largeText in [false, true] {
                let layout = LiveTVPreviewLayout(size: size, largeText: largeText)
                let expectedHeight = max(0, min(layout.heroHeight - LiveTVLayout.smallGap, layout.compact ? 92 : 220))
                XCTAssertEqual(layout.heroArtworkSize.height, expectedHeight.rounded())
                XCTAssertEqual(layout.heroArtworkSize.width, (expectedHeight * 16 / 9).rounded())
                XCTAssertGreaterThan(layout.guideWidth, 0)
            }
        }
    }

    @MainActor
    func testSkeletonAndNativeRowsShareDensityAndColumnMetrics() {
        for width: CGFloat in [320, 600, 1000, 1500] {
            for scale: CGFloat in [1, 1.4, 2] {
                let height = LiveTVLayout.rowHeight(for: width, scaledHeight: LiveTVLayout.rowHeight * scale)
                let base = LiveTVLayout.baseRowHeight(for: width)
                XCTAssertEqual(height, base * scale, accuracy: 0.001)
                XCTAssertEqual(LiveTVLayout.stationWidth(for: width)
                    + LiveTVLayout.columnGap + LiveTVLayout.timelineWidth(for: width), width, accuracy: 0.001)
                XCTAssertEqual(LiveTVLayout.timelineX(1800, for: width),
                               LiveTVLayout.timelineWidth(for: width) * 1800 / LiveTVLayout.viewportSeconds(for: width))
            }
        }
    }

    func testSkeletonRowHeightMatchesGuideRule() {
        let scaled = LiveTVLayout.rowHeight
        for width: CGFloat in [320, 1000, 1500] {
            let base = LiveTVLayout.rowHeight(for: width, scaledHeight: scaled)
            // A phone, and the TV, keep the layout's height whatever the room.
            XCTAssertEqual(LiveTVGuideSkeletonRows.rowHeight(
                width: width, scaledHeight: scaled, room: 900, scale: 2, isTablet: false), base)
            #if os(iOS)
            for room: CGFloat in [0, 400, 700.6, 900] {
                let expected = LiveTVLayout.pixelAligned(
                    max(base, LiveTVLayout.touchRowHeight(filling: room.rounded(.down), width: width, scale: 2)), scale: 2)
                XCTAssertEqual(LiveTVGuideSkeletonRows.rowHeight(
                    width: width, scaledHeight: scaled, room: room, scale: 2, isTablet: true), expected)
            }
            #endif
        }
        #if os(iOS)
        // A tall tablet room: nine whole rows fill it, so the skeleton's rows are taller than the base.
        let tall = LiveTVGuideSkeletonRows.rowHeight(
            width: 1000, scaledHeight: scaled, room: 900, scale: 2, isTablet: true)
        XCTAssertGreaterThan(tall, LiveTVLayout.rowHeight(for: 1000, scaledHeight: scaled))
        #endif
    }
}
#endif

#if os(tvOS)
import CoreModels
import CoreUI
@testable import FeatureHome
import QuartzCore
import SwiftUI
import UIKit
import XCTest

/// NEON point 4: on legacy Apple TV hardware the Showcase rows drop their
/// full-screen `layer.mask` offscreen pass for a rectangular clip.
@MainActor
final class LegacyCompositingUITests: XCTestCase {
    /// The clip window replaces the Showcase rows' `layer.mask`. Its edge must
    /// follow the viewport exactly as the mask did, while the rows it clips stay
    /// exactly where the unclipped host put them.
    func testFocusHeroClipWindowEdgeFollowsTheViewportWhileContentStaysStill() {
        let viewSize = CGSize(width: 1920, height: 1080)
        let parent = UIView(frame: CGRect(origin: .zero, size: viewSize))
        let clip = FocusHeroClipWindow()
        let content = UIView()
        parent.addSubview(clip)
        clip.addSubview(content)
        let geometry = FocusHeroClipWindow.Geometry(viewSize: viewSize)
        clip.bounds.size = geometry.size
        clip.center = geometry.center
        content.bounds = CGRect(origin: .zero, size: viewSize)
        content.center = geometry.contentCenter(viewSize: viewSize)

        XCTAssertTrue(clip.clipsToBounds)
        XCTAssertNil(clip.layer.mask, "The legacy path must not install a layer mask.")
        let restingOrigin = content.convert(CGPoint.zero, to: parent)
        XCTAssertEqual(restingOrigin.x, 0, accuracy: 0.01)
        XCTAssertEqual(restingOrigin.y, 0, accuracy: 0.01)

        for offset: CGFloat in [0, 320, 612.5, 48] {
            UIView.performWithoutAnimation {
                clip.transform = CGAffineTransform(translationX: 0, y: offset)
            }
            let origin = content.convert(CGPoint.zero, to: parent)
            XCTAssertEqual(origin.x, 0, accuracy: 0.01, "offset=\(offset)")
            XCTAssertEqual(origin.y, 0, accuracy: 0.01, "Rows must not travel with the clip edge (offset=\(offset)).")
            let visibleTop = clip.convert(clip.bounds.origin, to: parent).y
            XCTAssertEqual(
                visibleTop, offset + FocusHeroLayout.fadeBand / 2, accuracy: 0.01,
                "The hard edge sits mid-band, where the mask kept half the row."
            )
        }
        // Same horizontal reach as the mask: the focus-lift overhang stays visible.
        XCTAssertEqual(geometry.size.width, viewSize.width + FocusHeroLayout.maskHorizontalOverhang * 2)
    }

    func testFocusHeroClipWindowMirrorsTheViewportAnimationOntoItsBounds() throws {
        let clip = FocusHeroClipWindow()
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.y")
        animation.values = [0, 40, 120]
        animation.duration = 0.4
        clip.layer.add(animation, forKey: "plozz.home.viewport-height")

        let mirrorKey = "plozz.home.viewport-height" + FocusHeroClipWindow.Layer.followSuffix
        let mirror = try XCTUnwrap(clip.layer.animation(forKey: mirrorKey) as? CAKeyframeAnimation)
        XCTAssertEqual(mirror.keyPath, "bounds.origin.y")
        XCTAssertEqual(mirror.values as? [Int], [0, 40, 120])
        XCTAssertEqual(mirror.duration, 0.4)

        clip.layer.removeAnimation(forKey: "plozz.home.viewport-height")
        XCTAssertNil(clip.layer.animation(forKey: "plozz.home.viewport-height"))
        XCTAssertNil(clip.layer.animation(forKey: mirrorKey))

        // Unrelated animations are not mirrored.
        let fade = CABasicAnimation(keyPath: "opacity")
        clip.layer.add(fade, forKey: "fade")
        XCTAssertNil(clip.layer.animation(forKey: "fade" + FocusHeroClipWindow.Layer.followSuffix))
    }

    func testFocusHeroRowMotionDrivesTheClipWindowLikeTheMask() {
        let motion = FocusHeroRowMotion()
        let clip = FocusHeroClipWindow()
        let content = UIView()
        clip.addSubview(content)
        motion.mask = clip
        motion.height = 300
        motion.applyTargets()
        let offset = clip.transform.ty
        XCTAssertEqual(clip.bounds.origin.y, offset, accuracy: 0.01,
                       "Stationary targets must keep the clipped content in place.")
    }
}
#endif

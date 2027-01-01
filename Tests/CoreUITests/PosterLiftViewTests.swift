#if os(tvOS)
import CoreModels
import XCTest
@testable import CoreUI

@MainActor
final class PosterLiftViewTests: XCTestCase {
    func testOlderAppleTVsGetACheaperEffect() {
        let expected: [(String, PosterLiftView.Effect)] = [
            ("AppleTV5,3", .outline), ("AppleTV6,2", .outline), ("AppleTV11,1", .zoom),
            ("AppleTV14,1", .full), ("AppleTV18,1", .full), ("AppleTV99,1", .full),
        ]
        for (model, effect) in expected {
            let tier = HardwarePerformanceTier.resolve(modelIdentifier: model, override: nil)
            XCTAssertEqual(PosterLiftView.Effect.suited(to: tier, model: model), effect, model)
        }
    }

    func testLiftingAddsNoLayersAndSettlesBack() {
        for effect in [PosterLiftView.Effect.full, .zoom] {
            let poster = PosterLiftView(effect: effect)
            poster.frame = CGRect(x: 0, y: 0, width: 220, height: 330)
            poster.layoutIfNeeded()
            let layers = poster.layer.sublayers?.count
            poster.setLifted(true, with: nil)
            XCTAssertEqual(poster.layer.sublayers?.count, layers)
            XCTAssertEqual(poster.raised.layer.transform.m11, PosterLiftView.growth, accuracy: 0.0001)
            poster.setLifted(false, with: nil)
            XCTAssertTrue(CATransform3DIsIdentity(poster.raised.layer.transform))
            XCTAssertTrue(poster.raised.motionEffects.isEmpty)
        }
    }

    /// Opening a title zooms its page out of the poster, starting where the lifted one is.
    func testThePageZoomsOutOfTheLiftedPoster() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1_920, height: 1_080))
        let poster = PosterLiftView(effect: .full)
        poster.frame = CGRect(x: 400, y: 300, width: 220, height: 330)
        window.addSubview(poster)
        poster.layoutIfNeeded()
        let rest = try XCTUnwrap(NativeFocusProjection.artworkFrame(of: poster.picture, in: window))
        XCTAssertEqual(rest.width, 220, accuracy: 0.5)
        poster.setLifted(true, with: nil)
        let lifted = try XCTUnwrap(NativeFocusProjection.artworkFrame(of: poster.picture, in: window))
        XCTAssertEqual(lifted.width, 220 * PosterLiftView.growth, accuracy: 0.5)
        XCTAssertEqual(lifted.midX, rest.midX, accuracy: 0.5)
    }

    func testTheOutlineMovesNothing() {
        let poster = PosterLiftView(effect: .outline)
        poster.frame = CGRect(x: 0, y: 0, width: 220, height: 330)
        poster.setLifted(true, with: nil)
        XCTAssertTrue(CATransform3DIsIdentity(poster.raised.layer.transform))
        XCTAssertEqual(poster.subviews.filter { !$0.isHidden }.count, 2)
        poster.setLifted(false, with: nil)
        XCTAssertEqual(poster.subviews.filter { !$0.isHidden }.count, 1)
    }
}
#endif

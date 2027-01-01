#if canImport(UIKit) && canImport(AVFoundation)
import AVFoundation
import FeatureHomeCore
import XCTest

@MainActor
final class HeroTrailerDisplaySleepTests: XCTestCase {
    func testIdleHeroDoesNotCreateAPlayer() {
        let controller = HeroTrailerController()
        defer { controller.stop() }
        XCTAssertNil(controller.player, "An idle hero should not create a video session")
    }
}
#endif

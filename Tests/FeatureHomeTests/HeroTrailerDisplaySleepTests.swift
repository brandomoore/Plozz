#if canImport(UIKit) && canImport(AVFoundation)
import AVFoundation
import FeatureHomeCore
import XCTest

@MainActor
final class HeroTrailerDisplaySleepTests: XCTestCase {
    func testAmbientTrailerPlayerLetsTheDisplaySleep() {
        let controller = HeroTrailerController()
        defer { controller.stop() }
        XCTAssertFalse(controller.player.preventsDisplaySleepDuringVideoPlayback)
    }
}
#endif

@testable import FeaturePlayback
import XCTest

final class LiveChannelDisplayPolicyTests: XCTestCase {
    /// Live TV engines never match the display on TV; `LiveTVDisplayModeController` holds the one request instead.
    func testLiveTVEnginesNeverMatchTheDisplayOnTV() {
        #if os(tvOS)
        for expanded in [false, true] {
            for multiview in [false, true] {
                XCTAssertFalse(
                    LiveChannelDisplayPolicy.matchesDisplay(isExpanded: expanded, isMultiview: multiview),
                    "expanded=\(expanded) multiview=\(multiview)")
            }
        }
        #endif
    }
}

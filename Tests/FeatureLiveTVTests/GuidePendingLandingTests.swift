#if os(tvOS)
@testable import FeatureLiveTV
import XCTest

/// A press that comes while a released hold is still gliding to its row must go on from that row. It used to go on from
/// the row focus waited on, which the glide had scrolled out of the built rows: Up found nothing there and focus stayed
/// stranded off screen.
final class GuidePendingLandingTests: XCTestCase {
    func testAPressDuringAPendingLandingMovesTheLandingOneRow() {
        XCTAssertEqual(PrototypeGuideVerticalScrollAccelerator.pendingLanding(14, rowCount: 62, movingDown: false), 13)
        XCTAssertEqual(PrototypeGuideVerticalScrollAccelerator.pendingLanding(14, rowCount: 62, movingDown: true), 15)
    }

    func testThePressIsStillTakenAtEitherEnd() {
        XCTAssertEqual(PrototypeGuideVerticalScrollAccelerator.pendingLanding(0, rowCount: 62, movingDown: false), 0)
        XCTAssertEqual(PrototypeGuideVerticalScrollAccelerator.pendingLanding(61, rowCount: 62, movingDown: true), 61)
    }

    func testAStaleLandingIsIgnored() {
        XCTAssertNil(PrototypeGuideVerticalScrollAccelerator.pendingLanding(70, rowCount: 62, movingDown: false))
        XCTAssertNil(PrototypeGuideVerticalScrollAccelerator.pendingLanding(-1, rowCount: 62, movingDown: true))
    }
}
#endif

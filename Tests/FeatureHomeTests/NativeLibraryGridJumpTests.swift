#if os(tvOS)
import XCTest
@testable import FeatureHome

@MainActor
final class NativeLibraryGridJumpTests: XCTestCase {
    func testALongJumpSlidesOnlyItsLastScreen() {
        typealias Grid = NativeLibraryGridController
        XCTAssertEqual(Grid.jumpStart(from: 0, screen: 1_080, to: 90_000), 88_920)
        XCTAssertEqual(Grid.jumpStart(from: 90_000, screen: 1_080, to: 500), 1_580, "Upward, from below")
        XCTAssertNil(Grid.jumpStart(from: 0, screen: 1_080, to: 1_500), "A near letter slides as it always has")
        XCTAssertNil(Grid.jumpStart(from: 0, screen: 1_080, to: nil))
        XCTAssertNil(Grid.jumpStart(from: 0, screen: 0, to: 90_000))
    }
}
#endif

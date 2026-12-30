import XCTest
import CoreModels
@testable import ProviderJellyfin

final class JellyfinRuntimeInferenceTests: XCTestCase {

    func testRuntimeIsRecoveredFromPositionAndPercentage() {
        let inferred = JellyfinProvider.runtimeInferredFromProgress(
            position: 300, fraction: 0.25
        )
        XCTAssertEqual(try XCTUnwrap(inferred), 1200, accuracy: 1)
    }

    func testAContainerWithNoPositionInfersNothing() {
        XCTAssertNil(
            JellyfinProvider.runtimeInferredFromProgress(position: nil, fraction: 0.5)
        )
    }

    func testATinyFractionIsRefused() {
        XCTAssertNil(
            JellyfinProvider.runtimeInferredFromProgress(position: 5, fraction: 0.001)
        )
    }

    func testAnImplausibleResultIsRefused() {
        XCTAssertNil(
            JellyfinProvider.runtimeInferredFromProgress(position: 86_000, fraction: 0.02)
        )
    }

    func testNoProgressInfersNothing() {
        XCTAssertNil(
            JellyfinProvider.runtimeInferredFromProgress(position: 300, fraction: nil)
        )
    }
}

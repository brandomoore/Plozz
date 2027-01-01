import CoreModels
import XCTest
@testable import EnginePlozzigen

final class PlozzigenResumeStartTests: XCTestCase {
    func testOnDemandResumesUseExactStartPositionByDefault() {
        for choice in PlaybackReadAhead.allCases {
            XCTAssertNil(PlozzigenVideoEngine.onDemandLoadOptions(readAhead: choice).resumeSnapBackSeconds)
        }
    }
}

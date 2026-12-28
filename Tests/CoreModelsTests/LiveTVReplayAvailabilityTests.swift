import CoreModels
import Foundation
import XCTest

final class LiveTVReplayAvailabilityTests: XCTestCase {
    func testRetentionCoversTheOriginalStartAndRunningAiringsStopAtTuneTime() throws {
        let policy = try XCTUnwrap(LiveTVReplayAvailability(retentionDays: 1))
        let start = Date(timeIntervalSince1970: 1_700_000_000), end = start.addingTimeInterval(3_600)
        func window(at elapsed: TimeInterval) -> DateInterval? {
            policy.playableInterval(start: start, end: end, at: start.addingTimeInterval(elapsed))
        }
        XCTAssertNil(window(at: -1))
        XCTAssertNil(window(at: 0.9))
        XCTAssertEqual(window(at: 1.9), DateInterval(start: start, duration: 1))
        XCTAssertEqual(window(at: 86_400), DateInterval(start: start, end: end))
        XCTAssertNil(window(at: 86_400.01))
        XCTAssertNil(policy.playableInterval(start: start, end: start, at: end))
        XCTAssertNil(policy.playableInterval(start: start, end: start.addingTimeInterval(180_000), at: end))
        XCTAssertNil(LiveTVReplayAvailability(retentionDays: 366))
    }

    func testXtreamRejectsUnrepresentableAndAmbiguousStartsAndDoesNotRoundUp() throws {
        let policy = try XCTUnwrap(LiveTVReplayAvailability(retentionDays: 3, xtreamTimeZoneID: "America/New_York"))
        let formatter = ISO8601DateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2025-11-02T07:00:00Z"))
        let end = start.addingTimeInterval(3_600)
        XCTAssertNil(policy.playableInterval(start: start, end: end, at: start.addingTimeInterval(59.999)))
        XCTAssertEqual(policy.playableInterval(start: start, end: end, at: start.addingTimeInterval(119.9))?.duration, 60)
        XCTAssertNil(policy.playableInterval(start: start.addingTimeInterval(1), end: end, at: end))
        for instant in ["2025-11-02T05:30:00Z", "2025-11-02T06:30:00Z"] {
            let repeated = try XCTUnwrap(formatter.date(from: instant))
            XCTAssertNil(policy.playableInterval(start: repeated, end: end, at: end))
        }
    }
}

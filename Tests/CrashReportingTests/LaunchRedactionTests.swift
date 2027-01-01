#if canImport(Sentry)
import CoreModels
import Sentry
import XCTest
@testable import CrashReporting

final class LaunchRedactionTests: XCTestCase {
    private let slow = LaunchDiagnostic(
        kind: .slow,
        marks: [.appInit: 1_500, .launchPrepared: 2_000, .interfaceReady: 3_000, .restoreStarted: 3_000,
                .restoreProfiles: 4_000, .restoreServers: 11_000, .restoreFinished: 12_000, .firstScreen: 12_000],
        restore: .restored, restorePendingAtLaunch: true, screen: .content
    )

    func testASlowLaunchBecomesOneGroupedWarningWithOnlyItsTimings() throws {
        let event = try XCTUnwrap(SentryCrashReporter.launchEvent(slow))
        XCTAssertEqual(event.level, .warning)
        XCTAssertEqual(event.message?.formatted, "Slow launch")
        XCTAssertEqual(event.fingerprint, ["launch", "slow", "restoreServers"])
        XCTAssertEqual(event.tags?["report.kind"], "launch")
        XCTAssertEqual(event.tags?["launch.slowest"], "restoreServers")
        XCTAssertEqual(event.tags?["launch.restore_pending"], "yes")
        XCTAssertEqual(event.tags?["launch.screen"], "content")
        let launch = try XCTUnwrap(event.context?["launch"])
        XCTAssertEqual(Set(launch.keys), [
            "kind", "marks", "restore", "restorePendingAtLaunch", "prewarmed", "totalMilliseconds", "screen"
        ])
        XCTAssertEqual(launch["totalMilliseconds"] as? Int, 12_000)
        XCTAssertEqual((launch["marks"] as? [String: Int])?["restoreServers"], 11_000)
    }

    func testAnythingOutsideTheClosedVocabularyIsDroppedOrRejected() throws {
        let event = try XCTUnwrap(SentryCrashReporter.launchEvent(slow))
        event.tags?["host"] = "private.invalid"
        event.extra = ["token": "credential"]
        event.context?["launch"]?["server"] = "https://private.invalid"
        let cleaned = try XCTUnwrap(CrashRedaction.scrub(event))
        XCTAssertNil(cleaned.tags?["host"])
        XCTAssertNil(cleaned.extra)
        XCTAssertNil(cleaned.context?["launch"]?["server"])

        cleaned.context?["launch"]?["marks"] = ["appInit": 10, "Private profile": 20]
        XCTAssertNil(CrashRedaction.scrub(cleaned), "an unknown mark is never forwarded")
        let unknownKind = try XCTUnwrap(SentryCrashReporter.launchEvent(slow))
        unknownKind.context?["launch"]?["kind"] = "custom"
        XCTAssertNil(CrashRedaction.scrub(unknownKind))
    }

    func testAnUnfinishedLaunchIsGroupedByWhereItStopped() throws {
        let unfinished = LaunchDiagnostic(
            kind: .unfinished, marks: [.appInit: 900, .restoreStarted: 2_000, .restoreStalled: 62_000], restore: .running
        )
        let event = try XCTUnwrap(SentryCrashReporter.launchEvent(unfinished))
        XCTAssertEqual(event.message?.formatted, "Launch never reached a screen")
        XCTAssertEqual(event.fingerprint, ["launch", "unfinished", "restoreStalled"])
        XCTAssertEqual(event.tags?["launch.last"], "restoreStalled")
        XCTAssertNil(event.tags?["launch.screen"])
    }
}
#endif

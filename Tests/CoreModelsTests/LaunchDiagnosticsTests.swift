import Foundation
import XCTest
@testable import CoreModels

final class LaunchDiagnosticsTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private let start = Date(timeIntervalSince1970: 1_000_000)

    override func setUp() {
        suiteName = "LaunchDiagnosticsTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ value: Date) { self.value = value }
        var date: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
    }

    private final class Reports: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [LaunchDiagnostic] = []
        var all: [LaunchDiagnostic] { lock.withLock { items } }
        func append(_ item: LaunchDiagnostic) { lock.withLock { items.append(item) } }
    }

    private func make(_ clock: Clock) -> (LaunchDiagnostics, Reports) {
        let diagnostics = LaunchDiagnostics(defaults: defaults, now: { clock.date })
        let reports = Reports()
        diagnostics.start { reports.append($0) }
        return (diagnostics, reports)
    }

    func testAFastLaunchSendsNothing() {
        let clock = Clock(start.addingTimeInterval(0.4))
        let (diagnostics, reports) = make(clock)
        diagnostics.begin(build: "1", processStart: start)
        clock.advance(2)
        diagnostics.finish(screen: .content)
        XCTAssertTrue(reports.all.isEmpty)
        XCTAssertNil(defaults.data(forKey: LaunchDiagnostics.storageKey), "a finished launch leaves nothing behind")
    }

    func testALaunchOverEightSecondsIsReportedOnceWithItsSlowestStep() throws {
        let clock = Clock(start.addingTimeInterval(1.5))
        let (diagnostics, reports) = make(clock)
        diagnostics.begin(build: "1", processStart: start)
        clock.advance(0.5)
        diagnostics.mark(.launchPrepared)
        clock.advance(1)
        diagnostics.mark(.interfaceReady)
        diagnostics.noteRestorePendingAtLaunch()
        diagnostics.restoreStarted()
        clock.advance(1)
        diagnostics.restoreActivity(.profilesAndSettings)
        clock.advance(7)
        diagnostics.restoreActivity(.servers)
        clock.advance(1)
        diagnostics.restoreFinished(.restored)
        diagnostics.finish(screen: .content)
        diagnostics.finish(screen: .content)

        let slow = try XCTUnwrap(reports.all.first { $0.kind == .slow })
        XCTAssertEqual(reports.all.filter { $0.kind == .slow }.count, 1)
        XCTAssertEqual(slow.milliseconds(at: .appInit), 1_500, "measured from process start, so the grey screen counts")
        XCTAssertEqual(slow.milliseconds(at: .firstScreen), 12_000)
        XCTAssertEqual(slow.totalMilliseconds, 12_000)
        XCTAssertEqual(slow.slowest, .restoreServers)
        XCTAssertEqual(slow.restore, .restored)
        XCTAssertTrue(slow.restorePendingAtLaunch)
        XCTAssertEqual(slow.screen, .content)
        XCTAssertTrue(slow.isValid)

        let restore = try XCTUnwrap(reports.all.first { $0.kind == .restore }, "the 9 s restore is reported on its own too")
        XCTAssertEqual(restore.totalMilliseconds, 9_000)
        XCTAssertEqual(restore.slowest, .restoreServers)
    }

    func testAReportWaitsUntilAReporterStarts() {
        let clock = Clock(start)
        let diagnostics = LaunchDiagnostics(defaults: defaults, now: { clock.date })
        diagnostics.begin(build: "1", processStart: start)
        clock.advance(9)
        diagnostics.finish(screen: .profiles)
        let reports = Reports()
        diagnostics.start { reports.append($0) }
        XCTAssertEqual(reports.all.map(\.kind), [.slow])
        diagnostics.stop()
        diagnostics.restoreStarted()
        clock.advance(1)
        diagnostics.restoreFinished(.unavailable)
        XCTAssertEqual(reports.all.count, 1, "nothing is delivered after stop")
    }

    func testALaunchThatNeverReachedAScreenIsReportedByTheNextLaunchOfTheSameBuild() throws {
        let clock = Clock(start)
        let first = LaunchDiagnostics(defaults: defaults, now: { clock.date })
        first.begin(build: "7", processStart: start)
        first.noteRestorePendingAtLaunch()
        first.restoreStarted()
        clock.advance(70)
        first.mark(.restoreStalled)
        // The process is killed here.

        let (second, reports) = make(clock)
        second.begin(build: "7", processStart: clock.date)
        let report = try XCTUnwrap(reports.all.first)
        XCTAssertEqual(report.kind, .unfinished)
        XCTAssertEqual(report.last, .restoreStalled)
        XCTAssertEqual(report.totalMilliseconds, 70_000)
        XCTAssertEqual(report.restore, .running)
        XCTAssertTrue(report.restorePendingAtLaunch)
    }

    func testAnUnfinishedLaunchOfAnotherBuildOrOneLeftForTheBackgroundIsNotReported() {
        let clock = Clock(start)
        let installed = LaunchDiagnostics(defaults: defaults, now: { clock.date })
        installed.begin(build: "7", processStart: start)
        let (updated, reports) = make(clock)
        updated.begin(build: "8", processStart: start)
        updated.noteBackground()
        let (next, nextReports) = make(clock)
        next.begin(build: "8", processStart: start)
        XCTAssertTrue(reports.all.isEmpty, "a reinstall kills the old build mid-launch")
        XCTAssertTrue(nextReports.all.isEmpty, "the user left during launch")
    }

    func testAPrewarmedOrImplausibleStartIsMeasuredFromAppInit() {
        let clock = Clock(start.addingTimeInterval(3_600))
        let (prewarmed, reports) = make(clock)
        prewarmed.begin(build: "1", processStart: start, prewarmed: true)
        clock.advance(2)
        prewarmed.finish(screen: .content)
        let (stale, staleReports) = make(clock)
        stale.begin(build: "2", processStart: start)
        clock.advance(2)
        stale.finish(screen: .content)
        XCTAssertTrue(reports.all.isEmpty)
        XCTAssertTrue(staleReports.all.isEmpty)
    }

    func testARestoreThatFailsOrIsAbandonedIsReportedButNotOneThatIsCancelled() {
        let clock = Clock(start)
        let (diagnostics, reports) = make(clock)
        diagnostics.begin(build: "1", processStart: start)
        diagnostics.finish(screen: .onboarding)
        diagnostics.restoreStarted()
        clock.advance(1)
        diagnostics.restoreFinished(.unavailable)
        diagnostics.restoreStarted()
        clock.advance(61)
        diagnostics.mark(.restoreStalled)
        diagnostics.restoreFinished(.manual)
        diagnostics.restoreStarted()
        diagnostics.restoreFinished(.cancelled)
        XCTAssertEqual(reports.all.map(\.restore), [.unavailable, .manual])
        XCTAssertNil(defaults.data(forKey: LaunchDiagnostics.storageKey), "a restore after the first screen is not a launch")
    }

    func testNothingIsRecordedBeforeBegin() {
        let clock = Clock(start)
        let (diagnostics, reports) = make(clock)
        diagnostics.mark(.interfaceReady)
        diagnostics.restoreStarted()
        diagnostics.restoreFinished(.unavailable)
        diagnostics.finish(screen: .content)
        XCTAssertTrue(reports.all.isEmpty)
        XCTAssertNil(defaults.data(forKey: LaunchDiagnostics.storageKey))
    }

    func testDecodedRecordsWithUnknownMarksOrOutOfRangeValuesAreInvalid() throws {
        let valid = LaunchDiagnostic(kind: .slow, marks: [.appInit: 10, .firstScreen: 9_000])
        XCTAssertTrue(valid.isValid)
        let bytes = try JSONEncoder().encode(valid)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        json["marks"] = ["appInit": 10, "https://example.com": 5]
        let unknown = try JSONDecoder().decode(LaunchDiagnostic.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(unknown.isValid)
        json["marks"] = ["appInit": -4]
        let negative = try JSONDecoder().decode(LaunchDiagnostic.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(negative.isValid)
        XCTAssertNotNil(LaunchDiagnostics.processStartDate(), "the kernel reports when this process started")
    }
}

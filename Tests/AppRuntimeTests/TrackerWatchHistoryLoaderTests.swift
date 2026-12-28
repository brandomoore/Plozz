import CoreModels
import Observation
import XCTest
@testable import TrackerRuntime

@MainActor
final class TrackerWatchHistoryLoaderTests: XCTestCase {
    @Observable fileprivate final class Reader: TrackerHistorySyncReading {
        let historySyncTrackerID: String
        let historySyncNamespace: String? = "p"
        var historyActivationID: String? = "active"
        var historyConnectionID: String? = "first"
        var trackerEnabled: Bool { historyActivationID != nil }
        var onHistorySyncDisconnect: (@MainActor () throws -> Void)?
        var fails = false
        var attempts = 0

        init(_ name: String) { historySyncTrackerID = name }
        func setTrackerEnabled(_ enabled: Bool) { historyActivationID = enabled ? "active" : nil }
        func historySnapshot(expectedConnectionID: String) async throws -> TrackerHistorySnapshot {
            attempts += 1
            guard !fails else { throw TrackerHistoryError.incompleteSnapshot }
            return try .init(trackerID: historySyncTrackerID, connectionID: expectedConnectionID,
                             observations: [.init(recordID: historySyncTrackerID, kind: .movie,
                                                  identities: [.external(source: "tmdb", value: historySyncTrackerID)],
                                                  fact: .watched(at: nil))], expectedCount: 1)
        }
    }

    private func wait(for condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw WaitError.timedOut }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private enum WaitError: Error { case timedOut }

    func testFailedRefreshKeepsOnlyStillAuthorizedConnections() async throws {
        let a = Reader("a"), b = Reader("b")
        let history = TrackerWatchHistory(enabled: false)
        let loader = TrackerWatchHistoryLoader(readers: [a, b]) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        XCTAssertEqual(a.attempts + b.attempts, 0)
        history.setEnabled(true)
        try await wait { history.observations.count == 2 }
        b.fails = true
        history.requestRefresh()
        try await wait { history.refreshFailed }
        XCTAssertEqual(Set(history.observations.map(\.recordID)), ["a", "b"])
        b.historyConnectionID = "replacement"
        try await wait { history.observations.map(\.recordID) == ["a"] }
        a.setTrackerEnabled(false)
        try await wait { history.observations.isEmpty }
        b.historyConnectionID = nil
        try await wait { !history.refreshFailed }
        XCTAssertTrue(history.enabled)
    }
}

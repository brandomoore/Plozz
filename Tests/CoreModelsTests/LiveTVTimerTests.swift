import CoreModels
import Foundation
import XCTest

final class LiveTVTimerTests: XCTestCase {
    func testSleepHandlesZeroAndNegativeDurationsWithoutUnderflow() async throws {
        try await LiveTVTimer.sleep(for: .zero)
        try await LiveTVTimer.sleep(for: .seconds(-1))
        try await LiveTVTimer.sleep(for: Duration(secondsComponent: Int64.min, attosecondsComponent: 0))
    }

    func testSleepRespectsPreexistingCancellationOnZeroAndNegativeDurations() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await LiveTVTimer.sleep(for: .seconds(-5))
        }
        do {
            try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testAfterClampsNonFiniteAndHugeIntervalsWithoutTrapping() {
        let queue = DispatchQueue(label: "com.plozz.tests.livetv-timer")
        for value in [Double.nan, Double.infinity, -Double.infinity, -10.0] {
            let fired = expectation(description: "fired for \(value)")
            let work = LiveTVTimer.after(seconds: value, on: queue) {
                fired.fulfill()
            }
            wait(for: [fired], timeout: 2)
            work.cancel()
        }

        let distant = LiveTVTimer.after(seconds: Date.distantFuture.timeIntervalSinceNow, on: queue) {}
        distant.cancel()
    }

    @MainActor
    func testAfterMainClampsNonFiniteAndHugeIntervalsWithoutTrapping() async {
        for value in [Double.nan, Double.infinity, -Double.infinity, -5.0] {
            let fired = expectation(description: "main fired for \(value)")
            let work = LiveTVTimer.afterMain(seconds: value) {
                fired.fulfill()
            }
            await fulfillment(of: [fired], timeout: 2)
            work.cancel()
        }

        let distant = LiveTVTimer.afterMain(seconds: Date.distantFuture.timeIntervalSinceNow) {}
        distant.cancel()
    }
}

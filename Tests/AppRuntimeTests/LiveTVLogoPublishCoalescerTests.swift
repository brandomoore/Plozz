import Foundation
import XCTest
@testable import AppRuntime

final class LiveTVLogoPublishCoalescerTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    /// A guide load resolves hundreds of logos one by one; iCloud hears about them once.
    func testABurstOfLogoChangesPublishesOnce() async throws {
        let publishes = Counter()
        let coalescer = LiveTVLogoPublishCoalescer(delay: .milliseconds(200)) { publishes.increment() }
        for _ in 0..<500 { coalescer.request() }
        XCTAssertEqual(publishes.count, 0, "nothing is published while the changes are still arriving")
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(publishes.count, 1)
    }

    /// A change after a publish is not lost: it schedules the next one.
    func testAChangeAfterAPublishPublishesAgain() async throws {
        let publishes = Counter()
        let coalescer = LiveTVLogoPublishCoalescer(delay: .milliseconds(100)) { publishes.increment() }
        coalescer.request()
        try await Task.sleep(for: .milliseconds(400))
        coalescer.request()
        coalescer.request()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(publishes.count, 2)
    }
}

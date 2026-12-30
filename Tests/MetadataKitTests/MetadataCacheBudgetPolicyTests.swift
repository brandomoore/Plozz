import XCTest
@testable import MetadataKit

final class MetadataCacheBudgetPolicyTests: XCTestCase {
    private func sized(_ key: String, expiresIn seconds: TimeInterval, size: Int) -> MetadataCacheBudgetPolicy.SizedEntry {
        MetadataCacheBudgetPolicy.SizedEntry(key: key, expires: Date().addingTimeInterval(seconds), estimatedSize: size)
    }

    func testWithinBudgetEvictsNothing() {
        let policy = MetadataCacheBudgetPolicy()
        let entries = [sized("a", expiresIn: 10, size: 100), sized("b", expiresIn: 20, size: 100)]
        XCTAssertEqual(policy.evictionKeys(entries, maxBytes: 10_000), [])
    }

    func testEvictsOldestExpiringFirstUntilWithinBudget() {
        let policy = MetadataCacheBudgetPolicy()
        let entries = [
            sized("newest", expiresIn: 300, size: 200),
            sized("middle", expiresIn: 200, size: 200),
            sized("oldest", expiresIn: 100, size: 200),
        ]
        let evicted = policy.evictionKeys(entries, maxBytes: 300)
        XCTAssertEqual(evicted, ["oldest", "middle"], "oldest-expiring entries are evicted first")
    }

    func testDeterministicTieBreakByKey() {
        let policy = MetadataCacheBudgetPolicy()
        let expires = Date().addingTimeInterval(100)
        let entries = [
            MetadataCacheBudgetPolicy.SizedEntry(key: "bbb", expires: expires, estimatedSize: 200),
            MetadataCacheBudgetPolicy.SizedEntry(key: "aaa", expires: expires, estimatedSize: 200),
        ]
        let evicted = policy.evictionKeys(entries, maxBytes: 250)
        XCTAssertEqual(evicted, ["aaa"], "ties broken deterministically by key")
    }

    func testTinyBudgetCanEvictEverything() {
        let policy = MetadataCacheBudgetPolicy()
        let entries = [sized("a", expiresIn: 10, size: 100), sized("b", expiresIn: 20, size: 100)]
        XCTAssertEqual(Set(policy.evictionKeys(entries, maxBytes: 0)), ["a", "b"])
    }

    func testEmptyInputEvictsNothing() {
        let policy = MetadataCacheBudgetPolicy()
        XCTAssertEqual(policy.evictionKeys([], maxBytes: 0), [])
    }
}

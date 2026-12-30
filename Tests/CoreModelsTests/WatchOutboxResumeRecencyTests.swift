import XCTest
@testable import CoreModels

final class WatchOutboxResumeRecencyTests: XCTestCase {

    private final class Clock: @unchecked Sendable {
        var date: Date
        init(_ date: Date) { self.date = date }
    }

    private final class FakeApplier: WatchMutationApplying, @unchecked Sendable {
        private let lock = NSLock()
        var failingAccounts: Set<String> = []
        private(set) var resumeWrites: [(TimeInterval, String)] = []

        func setPlayed(_ played: Bool, on target: WatchMutationTarget) async throws {
            if failingAccounts.contains(target.accountID) { throw AppError.serverUnreachable }
        }
        func setResumePosition(_ seconds: TimeInterval, on target: WatchMutationTarget, capturedAt: Date) async throws {
            if failingAccounts.contains(target.accountID) { throw AppError.serverUnreachable }
            lock.lock(); resumeWrites.append((seconds, target.id)); lock.unlock()
        }
        func scrobbleTrakt(_ intent: TraktScrobbleIntent) async throws {}
    }

    private func target(_ account: String, _ item: String) -> WatchMutationTarget {
        WatchMutationTarget(accountID: account, itemID: item)
    }

    private func resume(_ seconds: TimeInterval, capturedAt: Date, canonical: String = "imdb:tt1", targets: [WatchMutationTarget]) -> WatchMutation {
        WatchMutation(capturedAt: capturedAt, canonicalMediaID: canonical, resumePosition: seconds, targets: targets)
    }

    private func finish(capturedAt: Date, canonical: String = "imdb:tt1", targets: [WatchMutationTarget]) -> WatchMutation {
        WatchMutation(capturedAt: capturedAt, canonicalMediaID: canonical, played: true, clearResume: true, targets: targets)
    }

    private let playTime = Date(timeIntervalSince1970: 1_000)   // when the user actually watched
    private let drainTime = Date(timeIntervalSince1970: 9_000)  // much later (server was offline)

    func testInProgressResumeRecordsAppliedRecency() async {
        let store = InMemoryWatchMutationStore()
        let applier = FakeApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier, now: { self.drainTime })

        await reconciler.enqueue(resume(900, capturedAt: playTime, targets: [target("plex", "rk1")]))
        await reconciler.drain()

        let record = await reconciler.snapshot().appliedRecency["plex:rk1"]
        XCTAssertEqual(record?.capturedAt, playTime, "The play's real time is recorded, not the drain clock")
        XCTAssertEqual(record?.appliedAt, drainTime, "appliedAt is when we actually wrote (device clock)")
    }

    func testFinishClearsAppliedRecency() async {
        let store = InMemoryWatchMutationStore()
        let applier = FakeApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier, now: { self.drainTime })

        await reconciler.enqueue(resume(900, capturedAt: playTime, targets: [target("plex", "rk1")]))
        await reconciler.drain()
        let recorded = await reconciler.snapshot().appliedRecency["plex:rk1"]
        XCTAssertNotNil(recorded)

        await reconciler.enqueue(finish(capturedAt: playTime.addingTimeInterval(60), targets: [target("plex", "rk1")]))
        await reconciler.drain()
        let cleared = await reconciler.snapshot().appliedRecency["plex:rk1"]
        XCTAssertNil(cleared, "A finish clears the resume record")
    }

    func testFinishOnlyWriteRecordsNoRecency() async {
        let store = InMemoryWatchMutationStore()
        let applier = FakeApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier, now: { self.drainTime })

        await reconciler.enqueue(finish(capturedAt: playTime, targets: [target("plex", "rk1")]))
        await reconciler.drain()
        let snapshot = await reconciler.snapshot()
        XCTAssertTrue(snapshot.appliedRecency.isEmpty)
    }

    func testCompletionWithoutResumeWriteClearsEarlierAppliedRecency() async {
        let applier = FakeApplier()
        let reconciler = WatchStateReconciler(
            store: InMemoryWatchMutationStore(), applier: applier, now: { self.drainTime }
        )
        let targets = [target("plex", "rk1")]
        await reconciler.enqueue(resume(900, capturedAt: playTime, targets: targets))
        await reconciler.drain()
        let before = await reconciler.snapshot()
        XCTAssertNotNil(before.appliedRecency["plex:rk1"])

        await reconciler.enqueue(WatchMutation(
            capturedAt: playTime.addingTimeInterval(60), canonicalMediaID: "imdb:tt1",
            played: true, clearResume: false, targets: targets
        ))
        await reconciler.drain()
        let after = await reconciler.snapshot()
        XCTAssertTrue(after.pending.isEmpty)
        XCTAssertTrue(after.appliedRecency.isEmpty)
        XCTAssertEqual(applier.resumeWrites.count, 1)
    }

    func testAppliedRecencyPrunedAfterTTL() async {
        let store = InMemoryWatchMutationStore()
        let applier = FakeApplier()
        let clock = Clock(drainTime)
        let reconciler = WatchStateReconciler(
            store: store, applier: applier, now: { clock.date }, resumeRecencyTTL: 60
        )

        await reconciler.enqueue(resume(900, capturedAt: playTime, targets: [target("plex", "rk1")]))
        await reconciler.drain()
        let present = await reconciler.snapshot().appliedRecency["plex:rk1"]
        XCTAssertNotNil(present)

        clock.date = drainTime.addingTimeInterval(61)
        await reconciler.drain()
        let pruned = await reconciler.snapshot().appliedRecency["plex:rk1"]
        XCTAssertNil(pruned, "A record older than the TTL is pruned")
    }

    func testNewestWinsAndFailedWriteRecordsNothing() async {
        let clock = Clock(drainTime)
        let store = InMemoryWatchMutationStore()
        let applier = FakeApplier()
        applier.failingAccounts = ["plex"]
        let reconciler = WatchStateReconciler(store: store, applier: applier, now: { clock.date })

        await reconciler.enqueue(resume(900, capturedAt: playTime, targets: [target("plex", "rk1")]))
        await reconciler.drain()
        let whileOffline = await reconciler.snapshot().appliedRecency["plex:rk1"]
        XCTAssertNil(whileOffline, "A failed write records no recency")

        applier.failingAccounts = []
        clock.date = clock.date.addingTimeInterval(30)
        await reconciler.drain()
        let afterConverge = await reconciler.snapshot().appliedRecency["plex:rk1"]
        XCTAssertEqual(afterConverge?.capturedAt, playTime)
    }
}

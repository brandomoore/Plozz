import XCTest
@testable import CoreModels

// MARK: - Test applier

/// Records writes and lets a test fail specific accounts (offline servers) or
/// Trakt, so we can assert the reconciler retries instead of dropping a watch.
private final class FakeWatchApplier: WatchMutationApplying, @unchecked Sendable {
    struct PlayedWrite: Equatable { let played: Bool; let accountID: String; let itemID: String }
    struct ResumeWrite: Equatable { let seconds: TimeInterval; let accountID: String; let itemID: String }

    private let lock = NSLock()
    private(set) var playedWrites: [PlayedWrite] = []
    private(set) var playedAttempts: [PlayedWrite] = []
    private(set) var resumeWrites: [ResumeWrite] = []
    private(set) var traktScrobbles: [TraktScrobbleIntent] = []
    private(set) var simklScrobbles: [TraktScrobbleIntent] = []
    private(set) var anilistScrobbles: [TraktScrobbleIntent] = []
    private(set) var malScrobbles: [TraktScrobbleIntent] = []
    private(set) var wetrakrWrites: [(Date, String, String)] = []
    var wetrakrAccountIdentity: String?
    var wetrakrFails = false
    var beforeWetrakrCompletion: (@Sendable () async -> Void)?

    /// Accounts whose writes currently fail (simulating an offline / asleep server).
    var failingAccounts: Set<String> = []
    var failingResumeAccounts: Set<String> = []
    var failure: AppError = .serverUnreachable
    /// When true, Trakt mirroring throws (simulating an offline tracker).
    var traktFails = false
    var targetExpansion: WatchTargetExpansion = .none

    func setPlayed(_ played: Bool, on target: WatchMutationTarget) async throws {
        lock.lock(); playedAttempts.append(.init(played: played, accountID: target.accountID, itemID: target.itemID)); lock.unlock()
        if failingAccounts.contains(target.accountID) { throw failure }
        lock.lock(); playedWrites.append(.init(played: played, accountID: target.accountID, itemID: target.itemID)); lock.unlock()
    }

    func setResumePosition(_ seconds: TimeInterval, on target: WatchMutationTarget, capturedAt: Date) async throws {
        if failingAccounts.contains(target.accountID) || failingResumeAccounts.contains(target.accountID) {
            throw failure
        }
        lock.lock(); resumeWrites.append(.init(seconds: seconds, accountID: target.accountID, itemID: target.itemID)); lock.unlock()
    }

    func scrobbleTrakt(_ intent: TraktScrobbleIntent) async throws {
        if traktFails { throw AppError.serverUnreachable }
        lock.lock(); traktScrobbles.append(intent); lock.unlock()
    }

    func scrobbleSimkl(_ intent: TraktScrobbleIntent) async throws {
        lock.lock(); simklScrobbles.append(intent); lock.unlock()
    }

    func scrobbleAniList(_ intent: TraktScrobbleIntent) async throws {
        lock.lock(); anilistScrobbles.append(intent); lock.unlock()
    }

    func scrobbleMAL(_ intent: TraktScrobbleIntent) async throws {
        lock.lock(); malScrobbles.append(intent); lock.unlock()
    }

    func scrobbleWetrakr(
        _ intent: TraktScrobbleIntent, capturedAt: Date,
        idempotencyKey: String, expectedAccountIdentity: String
    ) async throws {
        lock.lock()
        wetrakrWrites.append((capturedAt, idempotencyKey, expectedAccountIdentity))
        lock.unlock()
        await beforeWetrakrCompletion?()
        if wetrakrFails { throw AppError.serverUnreachable }
    }

    func expandTargets(for mutation: WatchMutation) async -> WatchTargetExpansion {
        targetExpansion
    }
}

private func target(_ account: String, _ item: String) -> WatchMutationTarget {
    WatchMutationTarget(accountID: account, itemID: item)
}

private final class WatchOutboxTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 10_000)
    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date.addTimeInterval(seconds) } }
}

final class WatchOutboxRetryTests: XCTestCase {
    func testUnwatchedResetRetriesUntilBothCompletionAndProgressAreCleared() async throws {
        let clock = WatchOutboxTestClock()
        let applier = FakeWatchApplier()
        applier.failingResumeAccounts = ["plex"]
        let store = InMemoryWatchMutationStore()
        let reconciler = WatchStateReconciler(store: store, applier: applier, now: { clock.now })
        let intent = WatchMutation(
            capturedAt: clock.now, canonicalMediaID: "movie",
            played: false, clearResume: true,
            targets: [target("plex", "px"), target("jellyfin", "jf")], kind: .movie
        )
        await reconciler.enqueue(intent)
        await reconciler.drain()
        let pending = await reconciler.snapshot().pending
        XCTAssertEqual(pending.first?.targets.map(\.id), ["plex:px"])
        XCTAssertEqual(Set(applier.playedWrites.map(\.accountID)), ["plex", "jellyfin"])
        XCTAssertTrue(applier.playedWrites.allSatisfy { !$0.played })
        XCTAssertEqual(applier.resumeWrites, [.init(seconds: 0, accountID: "jellyfin", itemID: "jf")])
        let replay = try XCTUnwrap(MediaItemMutation(watchMutation: XCTUnwrap(pending.first)))
        XCTAssertEqual(replay.scopedItemIDs, ["plex:px", "jellyfin:jf"])
        XCTAssertEqual(replay.resumePosition, 0)
        XCTAssertEqual(replay.playedPercentage, 0)

        let restored = WatchStateReconciler(store: store, applier: applier, now: { clock.now })
        applier.failingResumeAccounts = []
        clock.advance(30)
        await restored.drain()
        let final = await restored.snapshot()
        XCTAssertTrue(final.pending.isEmpty)
        XCTAssertEqual(applier.resumeWrites.last, .init(seconds: 0, accountID: "plex", itemID: "px"))
        XCTAssertTrue(applier.traktScrobbles.isEmpty)
        XCTAssertTrue(applier.simklScrobbles.isEmpty)
        XCTAssertTrue(applier.anilistScrobbles.isEmpty)
        XCTAssertTrue(applier.malScrobbles.isEmpty)
    }

    func testThreeRejectedTargetsDoNotStormDuringTenMinutesOfFrequentDrains() async throws {
        let clock = WatchOutboxTestClock()
        let applier = FakeWatchApplier()
        applier.failingAccounts = ["silo"]
        applier.failure = .invalidResponse
        let reconciler = WatchStateReconciler(
            store: InMemoryWatchMutationStore(), applier: applier, now: { clock.now }
        )
        for item in ["movie", "episode1", "episode2"] {
            await reconciler.enqueue(playedMutation(
                canonical: item, capturedAt: clock.now, targets: [target("silo", item)]
            ))
        }
        for _ in 0..<600 {
            await reconciler.drain()
            clock.advance(1)
        }
        XCTAssertEqual(applier.playedAttempts.count, 15, "Each target tries at 0, 30, 90, 210 and 450 seconds")
        let pending = await reconciler.snapshot().pending
        XCTAssertEqual(pending.count, 3, "Failed writes are never reported as success or discarded")
        XCTAssertTrue(pending.allSatisfy { $0.targetRetries.values.first?.failures == 5 })
        XCTAssertTrue(applier.playedWrites.isEmpty)
    }

    func testCooldownSurvivesRelaunchAndCoalescingWithoutBlockingHealthyCopies() async throws {
        let clock = WatchOutboxTestClock()
        let applier = FakeWatchApplier()
        applier.failingAccounts = ["offline"]
        let store = InMemoryWatchMutationStore()
        let reconciler = WatchStateReconciler(store: store, applier: applier, now: { clock.now })
        await reconciler.enqueue(playedMutation(capturedAt: clock.now, targets: [target("offline", "item")]))
        await reconciler.drain()
        let persisted = try JSONDecoder().decode(
            WatchOutboxState.self, from: JSONEncoder().encode(store.load())
        )
        let restored = WatchStateReconciler(
            store: InMemoryWatchMutationStore(persisted), applier: applier, now: { clock.now }
        )
        clock.advance(1)
        await restored.enqueue(playedMutation(
            played: false, capturedAt: clock.now,
            targets: [target("offline", "item"), target("healthy", "copy")]
        ))
        applier.failingAccounts = []
        await restored.drain()
        XCTAssertEqual(applier.playedAttempts.map(\.accountID), ["offline", "healthy"])
        XCTAssertEqual(applier.playedWrites, [.init(played: false, accountID: "healthy", itemID: "copy")])
        clock.advance(28)
        await restored.drain()
        XCTAssertEqual(applier.playedAttempts.count, 2)
        clock.advance(1)
        await restored.drain()
        XCTAssertEqual(applier.playedWrites.last, .init(played: false, accountID: "offline", itemID: "item"))
        let final = await restored.snapshot()
        XCTAssertTrue(final.pending.isEmpty)
    }

    func testRetryDelayCapsAtFifteenMinutesAndHonorsLongerServerDelay() async throws {
        let clock = WatchOutboxTestClock()
        let applier = FakeWatchApplier()
        applier.failingAccounts = ["offline"]
        let reconciler = WatchStateReconciler(
            store: InMemoryWatchMutationStore(), applier: applier, now: { clock.now }
        )
        await reconciler.enqueue(playedMutation(capturedAt: clock.now, targets: [target("offline", "item")]))
        for delay in [30.0, 60, 120, 240, 480, 900, 900] {
            await reconciler.drain()
            let pending = await reconciler.snapshot().pending
            let retry = try XCTUnwrap(pending.first?.targetRetries.values.first)
            XCTAssertEqual(retry.notBefore.timeIntervalSince(clock.now), delay)
            clock.advance(delay)
        }
        applier.failure = .rateLimited(retryAfter: 3600)
        await reconciler.drain()
        let pending = await reconciler.snapshot().pending
        XCTAssertEqual(pending.first?.targetRetries.values.first?.notBefore, clock.now.addingTimeInterval(3600))
    }

    func testCancellationDoesNotBackOffAndLegacyIntentsRemainImmediatelyEligible() async throws {
        let clock = WatchOutboxTestClock()
        let applier = FakeWatchApplier()
        applier.failingAccounts = ["server"]
        applier.failure = .cancelled
        let original = playedMutation(capturedAt: clock.now, targets: [target("server", "item")])
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        payload.removeValue(forKey: "targetRetries")
        let legacy = try JSONDecoder().decode(WatchMutation.self, from: JSONSerialization.data(withJSONObject: payload))
        XCTAssertTrue(legacy.targetRetries.isEmpty)
        let reconciler = WatchStateReconciler(
            store: InMemoryWatchMutationStore(), applier: applier, now: { clock.now }
        )
        await reconciler.enqueue(legacy)
        await reconciler.drain()
        let pending = await reconciler.snapshot().pending
        XCTAssertTrue(try XCTUnwrap(pending.first).targetRetries.isEmpty)
        applier.failingAccounts = []
        await reconciler.drain()
        XCTAssertEqual(applier.playedAttempts.count, 2)
        let final = await reconciler.pendingCount
        XCTAssertEqual(final, 0)
    }

    func testFailedServerDoesNotHoldTrackerMirrorsOrSuccessfulTargets() async throws {
        let clock = WatchOutboxTestClock()
        let applier = FakeWatchApplier()
        applier.failingAccounts = ["offline"]
        let reconciler = WatchStateReconciler(
            store: InMemoryWatchMutationStore(), applier: applier, now: { clock.now }
        )
        var mutation = playedMutation(
            capturedAt: clock.now, targets: [target("offline", "item"), target("healthy", "copy")]
        )
        mutation.trakt = .init(kind: .movie, title: nil, year: nil, seasonNumber: nil,
                               episodeNumber: nil, providerIDs: ["Tmdb": "1"], progress: 100)
        mutation.traktPending = true
        await reconciler.enqueue(mutation)
        await reconciler.drain()
        for _ in 0..<50 { await reconciler.drain() }
        XCTAssertEqual(applier.playedAttempts.count, 2)
        XCTAssertEqual(applier.playedWrites.count, 1)
        XCTAssertEqual(applier.traktScrobbles.count, 1)
        let pending = await reconciler.snapshot().pending
        XCTAssertEqual(pending.first?.targets, [target("offline", "item")])
    }
}

final class WetrakrWatchMutationTests: XCTestCase {
    private func mutation() -> WatchMutation {
        WatchMutation(
            capturedAt: Date(timeIntervalSince1970: 1000),
            canonicalMediaID: "tmdb:1", played: true, targets: [],
            trakt: .init(kind: .movie, title: "Movie", year: nil, seasonNumber: nil,
                         episodeNumber: nil, providerIDs: ["Tmdb": "1"], progress: 100)
        )
    }

    func testCapturesConnectionAndTimestampBeforePersistingAndRetrying() async throws {
        let applier = FakeWatchApplier()
        applier.wetrakrAccountIdentity = "first-grant"
        applier.wetrakrFails = true
        let reconciler = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: applier)
        await reconciler.enqueue(mutation())
        var state = await reconciler.snapshot()
        XCTAssertEqual(state.pending.first?.wetrakrAccountIdentity, "first-grant")
        XCTAssertEqual(state.pending.first?.wetrakrCapturedAt, Date(timeIntervalSince1970: 1000))
        let restored = try JSONDecoder().decode(WatchOutboxState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(restored, state)
        await reconciler.drain()
        state = await reconciler.snapshot()
        XCTAssertEqual(state.pending.first?.wetrakrPending, true)
        applier.wetrakrAccountIdentity = "second-grant"
        applier.wetrakrFails = false
        await reconciler.drain()
        XCTAssertEqual(applier.wetrakrWrites.count, 2)
        XCTAssertEqual(applier.wetrakrWrites[0].0, applier.wetrakrWrites[1].0)
        XCTAssertEqual(applier.wetrakrWrites[0].1, applier.wetrakrWrites[1].1)
        XCTAssertEqual(applier.wetrakrWrites[1].2, "first-grant")
        let final = await reconciler.snapshot()
        XCTAssertTrue(final.pending.isEmpty)
    }

    func testLaterSignInDoesNotRetroactivelyUploadAWatchedTitle() async {
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: applier)
        await reconciler.enqueue(mutation())
        applier.wetrakrAccountIdentity = "later-grant"
        await reconciler.drain()
        XCTAssertTrue(applier.wetrakrWrites.isEmpty)
    }

    func testOlderOutboxRecordsDoNotAcquireANewTracker() throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(mutation())) as? [String: Any])
        json.removeValue(forKey: "wetrakrPending")
        json.removeValue(forKey: "wetrakrAccountIdentity")
        json.removeValue(forKey: "wetrakrCapturedAt")
        let decoded = try JSONDecoder().decode(WatchMutation.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(decoded.wetrakrPending)
        XCTAssertNil(decoded.wetrakrIdempotencyKey)
    }

    func testCompletionCheckpointsAndFinalStopWriteOncePerViewingSession() async throws {
        let applier = FakeWatchApplier()
        applier.wetrakrAccountIdentity = "viewer"
        let store = InMemoryWatchMutationStore()
        let reconciler = WatchStateReconciler(store: store, applier: applier)
        for viewing in 0..<3 {
            await reconciler.beginLiveSession(accountID: "server", itemID: "movie")
            // Repeated start notifications must not create a second viewing.
            await reconciler.beginLiveSession(accountID: "server", itemID: "movie")
            for minute in 90...100 {
                var completed = mutation()
                completed.capturedAt = Date(timeIntervalSince1970: Double(1000 + viewing * 10000 + minute * 60))
                completed.targets = [target("server", "movie")]
                completed.optimisticTargets = completed.targets
                if minute == 100 {
                    await reconciler.finishLiveSession(accountID: "server", itemID: "movie", mutation: completed)
                } else {
                    await reconciler.enqueue(completed)
                    await reconciler.drain()
                }
            }
        }
        XCTAssertEqual(applier.wetrakrWrites.count, 3, "Previously sent 33 writes for these three viewings")
        XCTAssertEqual(Set(applier.wetrakrWrites.map(\.1)).count, 3, "Real rewatches retain distinct keys")
        let state = await reconciler.snapshot()
        XCTAssertTrue(state.pending.isEmpty)
        XCTAssertEqual(state.appliedWetrakr.count, 3)
        let restored = try JSONDecoder().decode(WatchOutboxState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(restored, state)
    }

    func testFailedCheckpointKeepsItsOriginalRetryIdentityAtFinalStop() async {
        let applier = FakeWatchApplier()
        applier.wetrakrAccountIdentity = "viewer"
        applier.wetrakrFails = true
        let reconciler = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: applier)
        await reconciler.beginLiveSession(accountID: "server", itemID: "movie")
        var completed = mutation()
        completed.targets = [target("server", "movie")]
        completed.optimisticTargets = completed.targets
        await reconciler.enqueue(completed)
        await reconciler.drain()
        completed.capturedAt.addTimeInterval(60)
        applier.wetrakrFails = false
        await reconciler.finishLiveSession(accountID: "server", itemID: "movie", mutation: completed)
        XCTAssertEqual(applier.wetrakrWrites.count, 2)
        XCTAssertEqual(applier.wetrakrWrites[0].0, applier.wetrakrWrites[1].0)
        XCTAssertEqual(applier.wetrakrWrites[0].1, applier.wetrakrWrites[1].1)
    }

    func testAppliedCompletionSurvivesRelaunchAndCannotSuppressAnotherGrant() async {
        let applier = FakeWatchApplier()
        applier.wetrakrAccountIdentity = "first"
        let store = InMemoryWatchMutationStore()
        let reconciler = WatchStateReconciler(store: store, applier: applier)
        await reconciler.beginLiveSession(accountID: "server", itemID: "movie")
        var completed = mutation()
        completed.targets = [target("server", "movie")]
        completed.optimisticTargets = completed.targets
        await reconciler.enqueue(completed)
        await reconciler.drain()
        var saved = store.load()
        XCTAssertEqual(saved.pending.count, 1)
        saved.pending[0].wetrakrPending = true
        let restored = WatchStateReconciler(store: InMemoryWatchMutationStore(saved), applier: applier)
        await restored.drain()
        XCTAssertEqual(applier.wetrakrWrites.count, 1)
        applier.wetrakrAccountIdentity = "second"
        completed.capturedAt.addTimeInterval(60)
        await reconciler.enqueue(completed)
        await reconciler.drain()
        XCTAssertEqual(applier.wetrakrWrites.count, 2)
        XCTAssertNotEqual(applier.wetrakrWrites[0].1, applier.wetrakrWrites[1].1)
        XCTAssertEqual(applier.wetrakrWrites[1].2, "second")
    }

    func testCheckpointCoalescingDuringDeliveryDoesNotDispatchTwice() async {
        let started = expectation(description: "History write started")
        let latch = WetrakrWriteLatch()
        let applier = FakeWatchApplier()
        applier.wetrakrAccountIdentity = "viewer"
        applier.beforeWetrakrCompletion = {
            started.fulfill()
            await latch.wait()
        }
        let reconciler = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: applier)
        await reconciler.beginLiveSession(accountID: "server", itemID: "movie")
        var completed = mutation()
        completed.targets = [target("server", "movie")]
        completed.optimisticTargets = completed.targets
        await reconciler.enqueue(completed)
        let firstDrain = Task { await reconciler.drain() }
        await fulfillment(of: [started], timeout: 3)
        completed.capturedAt.addTimeInterval(60)
        await reconciler.enqueue(completed)
        await latch.open()
        await firstDrain.value
        await reconciler.endLiveSession(accountID: "server", itemID: "movie")
        XCTAssertEqual(applier.wetrakrWrites.count, 1)
        let final = await reconciler.snapshot()
        XCTAssertTrue(final.pending.isEmpty)
    }
}

private actor WetrakrWriteLatch {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if !opened { await withCheckedContinuation { waiters.append($0) } }
    }
    func open() {
        opened = true
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume() }
    }
}

private func playedMutation(canonical: String = "imdb:tt1", played: Bool = true, capturedAt: Date, targets: [WatchMutationTarget], trakt: TraktScrobbleIntent? = nil) -> WatchMutation {
    WatchMutation(
        capturedAt: capturedAt,
        canonicalMediaID: canonical,
        played: played,
        clearResume: played,
        targets: targets,
        trakt: trakt
    )
}

private final class WatchOutboxMemoryStore:
    SecureStoring,
    @unchecked Sendable
{
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func setString(_ value: String, for key: String) throws {
        lock.lock()
        storage[key] = value
        lock.unlock()
    }

    func string(for key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func readString(for key: String) throws -> String? {
        string(for: key)
    }

    func removeValue(for key: String) throws {
        lock.lock()
        storage[key] = nil
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage.count
    }
}

private final class PersistenceFailureCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    func increment() {
        lock.lock()
        storage += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private struct FailingWatchMutationStore: WatchMutationStoring {
    func load() -> WatchOutboxState { .empty }
    func save(_ state: WatchOutboxState) throws {
        throw DurableLocalStateError.malformedPayload
    }
}

// MARK: - Cold start

final class WatchOutboxColdStartTests: XCTestCase {
    func testDurableStoreSurvivesRecreationAndIsolatesProfiles() throws {
        let backing = WatchOutboxMemoryStore()
        let durable = try DurableLocalStateStore(secureStore: backing)
        let first = try DurableWatchMutationStore(
            store: durable,
            profileID: "profile-a"
        )
        let expected = WatchOutboxState(
            clock: ["movie": Date(timeIntervalSince1970: 123)]
        )
        try first.save(expected)

        let afterRestart = try DurableWatchMutationStore(
            store: durable,
            profileID: "profile-a"
        )
        let otherProfile = try DurableWatchMutationStore(
            store: durable,
            profileID: "profile-b"
        )

        XCTAssertEqual(afterRestart.load(), expected)
        XCTAssertEqual(otherProfile.load(), .empty)
    }

    func testDurableStoreChunksStateBeyondSingleRecordLimit() throws {
        let durable = try DurableLocalStateStore(
            secureStore: WatchOutboxMemoryStore(),
            maximumPayloadBytes: 4_096
        )
        let store = try DurableWatchMutationStore(
            store: durable,
            profileID: "profile"
        )
        let clock = Dictionary(
            uniqueKeysWithValues: (0..<500).map {
                (
                    "movie-\($0)-" + String(repeating: "x", count: 40),
                    Date(timeIntervalSince1970: TimeInterval($0))
                )
            }

        )
        let expected = WatchOutboxState(clock: clock)

        try store.save(expected)

        XCTAssertEqual(
            try DurableWatchMutationStore(
                store: durable,
                profileID: "profile"
            ).load(),
            expected
        )
    }

    func testRepeatedChunkedSavesUseBoundedAlternatingSlots() throws {
        let backing = WatchOutboxMemoryStore()
        let durable = try DurableLocalStateStore(
            secureStore: backing,
            maximumPayloadBytes: 4_096
        )
        let store = try DurableWatchMutationStore(
            store: durable,
            profileID: "profile"
        )
        for generation in 0..<50 {
            let clock = Dictionary(
                uniqueKeysWithValues: (0..<(100 + generation)).map {
                    (
                        "movie-\($0)-" + String(repeating: "x", count: 40),
                        Date(timeIntervalSince1970: TimeInterval($0))
                    )
                }
            )
            try store.save(WatchOutboxState(clock: clock))
        }

        XCTAssertLessThanOrEqual(
            backing.count,
            1 + 2 * 32,
            "manifest plus two bounded chunk slots"
        )
    }

    func testStaleStoreCannotOverwriteNewerCommittedRevision() throws {
        let durable = try DurableLocalStateStore(
            secureStore: WatchOutboxMemoryStore(),
            maximumPayloadBytes: 4_096
        )
        let first = try DurableWatchMutationStore(
            store: durable,
            profileID: "profile"
        )
        let stale = try DurableWatchMutationStore(
            store: durable,
            profileID: "profile"
        )
        XCTAssertEqual(first.load(), .empty)
        XCTAssertEqual(stale.load(), .empty)
        let committed = WatchOutboxState(
            clock: ["new": Date(timeIntervalSince1970: 2)]
        )
        try first.save(committed)

        XCTAssertThrowsError(
            try stale.save(
                WatchOutboxState(
                    clock: ["old": Date(timeIntervalSince1970: 1)]
                )
            )
        ) {
            XCTAssertEqual(
                $0 as? DurableLocalStateError,
                .writeConflict
            )
        }
        XCTAssertEqual(
            try DurableWatchMutationStore(
                store: durable,
                profileID: "profile"
            ).load(),
            committed
        )
    }

    func testMalformedPresentFieldFailsStrictDecode() {
        XCTAssertThrowsError(
            try JSONDecoder().decode(
                WatchOutboxState.self,
                from: Data(#"{"pending":"corrupt"}"#.utf8)
            )
        )
    }

    /// A brand-new install: an empty file store must load `.empty` without throwing
    /// or force-unwrapping, the reconciler must start at zero pending, and a drain on
    /// an empty queue must be a safe no-op.
    func testFreshStoreIsEmptyAndDrainIsNoOp() async throws {
        let durable = try DurableLocalStateStore(
            secureStore: WatchOutboxMemoryStore()
        )
        let store = try DurableWatchMutationStore(
            store: durable,
            profileID: "newuser"
        )

        XCTAssertEqual(store.load(), .empty, "A never-written store reads as empty")

        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier)
        let initialPending = await reconciler.pendingCount
        XCTAssertEqual(initialPending, 0)

        await reconciler.drain() // must not crash on empty state
        let afterPending = await reconciler.pendingCount
        XCTAssertEqual(afterPending, 0)
        XCTAssertTrue(applier.playedWrites.isEmpty)
    }

    func testPersistenceFailureIsSurfacedAndMutationRemainsInMemory() async {
        let failures = PersistenceFailureCounter()
        let confirmations = PersistenceFailureCounter()
        let reconciler = WatchStateReconciler(
            store: FailingWatchMutationStore(),
            applier: FakeWatchApplier(),
            onPersistenceFailure: { failures.increment() }
        )

        await reconciler.enqueue(
            playedMutation(
                capturedAt: Date(),
                targets: [target("plex", "p1")]
            ),
            onPersisted: { confirmations.increment() }
        )

        XCTAssertEqual(failures.value, 1)
        let pending = await reconciler.pendingCount
        XCTAssertEqual(pending, 1)
        XCTAssertEqual(confirmations.value, 0)
    }

    func testDurableEnqueueConfirmationExcludesStaleIntentsAndRetries() async {
        let confirmations = PersistenceFailureCounter()
        let applier = FakeWatchApplier()
        applier.failingAccounts = ["plex"]
        let reconciler = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: applier)
        let time = Date()
        await reconciler.enqueue(
            playedMutation(capturedAt: time, targets: [target("plex", "p1")]),
            onPersisted: { confirmations.increment() }
        )
        XCTAssertEqual(confirmations.value, 1, "Durable offline intent is accepted before network delivery")
        await reconciler.enqueue(
            playedMutation(capturedAt: time.addingTimeInterval(-1), targets: [target("plex", "p1")]),
            onPersisted: { confirmations.increment() }
        )
        await reconciler.drain()
        applier.failingAccounts = []
        await reconciler.drain()
        XCTAssertEqual(confirmations.value, 1)
    }

    func testFinalPlaybackAcknowledgesDurableIntentWithoutClaimingDelivery() async {
        let confirmations = PersistenceFailureCounter()
        let applier = FakeWatchApplier()
        applier.failingAccounts = ["plex"]
        let reconciler = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: applier)
        let mutation = playedMutation(capturedAt: Date(), targets: [target("plex", "p1")])
        await reconciler.beginLiveSession(accountID: "plex", itemID: "p1")
        await reconciler.finishLiveSession(accountID: "plex", itemID: "p1", mutation: mutation) {
            confirmations.increment()
        }
        XCTAssertEqual(confirmations.value, 1)
        let pending = await reconciler.pendingCount
        XCTAssertEqual(pending, 1)
        XCTAssertTrue(applier.playedWrites.isEmpty)
        let failedStore = WatchStateReconciler(store: FailingWatchMutationStore(), applier: applier)
        await failedStore.finishLiveSession(accountID: "plex", itemID: "p1", mutation: mutation) {
            confirmations.increment()
        }
        XCTAssertEqual(confirmations.value, 1, "A failed save cannot update a local download as acknowledged.")
    }

    /// A new user's very first watch must enqueue and converge end-to-end.
    func testFirstEverWatchEnqueuesAndConverges() async throws {
        let store = InMemoryWatchMutationStore()
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier)

        await reconciler.enqueue(playedMutation(capturedAt: Date(), targets: [target("jellyfin", "j1")]))
        await reconciler.drain()

        XCTAssertEqual(applier.playedWrites, [.init(played: true, accountID: "jellyfin", itemID: "j1")])
        let pending = await reconciler.pendingCount
        XCTAssertEqual(pending, 0, "A fully-applied first watch is pruned")
    }
}

// MARK: - Durability across relaunch (offline write survives, no rewind)

final class WatchOutboxDurabilityTests: XCTestCase {
    func testFanoutProtectsEveryTargetFromStaleCorrectedMetadata() async throws {
        for expand in [false, true] {
            let durable = try DurableLocalStateStore(secureStore: WatchOutboxMemoryStore())
            let store = try DurableWatchMutationStore(store: durable, profileID: "profile")
            let applier = FakeWatchApplier()
            applier.targetExpansion = .init(targets: [target("server", "a")])
            let reconciler = WatchStateReconciler(store: store, applier: applier)
            var newer = playedMutation(capturedAt: Date(timeIntervalSince1970: 2_000),
                                       targets: [target("server", "b")] + (expand ? [] : [target("server", "a")]))
            newer.kind = .movie
            newer.expansionPending = expand
            newer.identities = [.external(source: "imdb", value: "tt111"), .external(source: "tmdb", value: "123")]
            var older = playedMutation(played: false, capturedAt: Date(timeIntervalSince1970: 1_000),
                                       targets: [target("server", "a")])
            older.kind = .movie
            older.identities = [.external(source: "imdb", value: "tt111"), .external(source: "tmdb", value: "999")]
            await reconciler.enqueue(newer)
            await reconciler.enqueue(older)
            let restoredStore = try DurableWatchMutationStore(store: durable, profileID: "profile")
            let restored = WatchStateReconciler(store: restoredStore, applier: applier)
            await restored.drain()
            XCTAssertEqual(applier.playedWrites, [
                .init(played: true, accountID: "server", itemID: "b"),
                .init(played: true, accountID: "server", itemID: "a")
            ])
        }
    }

    func testMetadataCorrectionsCannotRewindTheSamePhysicalSource() async throws {
      for changesCanonicalKey in [false, true] {
        for newestFirst in [false, true] {
            let durable = try DurableLocalStateStore(secureStore: WatchOutboxMemoryStore())
            let store = try DurableWatchMutationStore(store: durable, profileID: "profile")
            let applier = FakeWatchApplier()
            let reconciler = WatchStateReconciler(store: store, applier: applier)
            var newer = playedMutation(capturedAt: Date(timeIntervalSince1970: 2_000),
                                       targets: [target("server", "1")])
            newer.kind = .movie
            newer.identities = [.external(source: "imdb", value: "tt111"),
                                .external(source: "tmdb", value: "222")]
            var older = newer
            older.id = UUID()
            older.capturedAt = Date(timeIntervalSince1970: 1_000)
            older.played = false
            older.identities = [.external(source: "imdb", value: "tt111"),
                                .external(source: "tmdb", value: "111")]
            if changesCanonicalKey {
                newer.canonicalMediaID = "imdb:tt222"
                newer.identities = [.external(source: "imdb", value: "tt222"),
                                    .external(source: "tmdb", value: "111")]
            }
            for mutation in newestFirst ? [newer, older] : [older, newer] {
                let accepted = await reconciler.enqueue(mutation)
                XCTAssertEqual(accepted, !newestFirst || mutation.id == newer.id)
            }
            let restoredStore = try DurableWatchMutationStore(store: durable, profileID: "profile")
            let restored = WatchStateReconciler(store: restoredStore, applier: applier)
            await restored.drain()
            XCTAssertEqual(applier.playedWrites, [.init(played: true, accountID: "server", itemID: "1")])
        }
      }
    }

    func testCoalescedClockRetainsRejectionAcrossSparseActionsAndRelaunch() async throws {
        let durable = try DurableLocalStateStore(secureStore: WatchOutboxMemoryStore())
        let store = try DurableWatchMutationStore(store: durable, profileID: "profile")
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier)
        var a = playedMutation(capturedAt: Date(timeIntervalSince1970: 1_000), targets: [target("server", "a")])
        a.rejectedSourceIDs = ["server:b"]
        let b = playedMutation(played: false, capturedAt: Date(timeIntervalSince1970: 2_000),
                               targets: [target("server", "b")])
        let newerA = playedMutation(capturedAt: Date(timeIntervalSince1970: 3_000),
                                    targets: [target("server", "a")])
        await reconciler.enqueue(a)
        await reconciler.enqueue(b)
        await reconciler.enqueue(newerA)
        let restoredStore = try DurableWatchMutationStore(store: durable, profileID: "profile")
        let restored = WatchStateReconciler(store: restoredStore, applier: applier)
        await restored.drain()
        XCTAssertEqual(applier.playedWrites, [
            .init(played: true, accountID: "server", itemID: "a"),
            .init(played: false, accountID: "server", itemID: "b")
        ])
        var stale = newerA
        stale.capturedAt = Date(timeIntervalSince1970: 2_500)
        let accepted = await restored.enqueue(stale)
        XCTAssertFalse(accepted)
    }

    func testSameCanonicalMisTaggedTitlesKeepSeparateWritesAndClocks() async {
        let store = InMemoryWatchMutationStore()
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier)
        var a = playedMutation(capturedAt: Date(timeIntervalSince1970: 1_000), targets: [target("a", "1")])
        a.kind = .movie
        a.anchorTitle = "scream 6"
        a.anchorYear = 2023
        var b = a
        b.id = UUID()
        b.anchorTitle = "scream 7"
        b.anchorYear = 2026
        b.capturedAt = Date(timeIntervalSince1970: 2_000)
        b.played = false
        b.targets = [target("b", "1")]
        b.optimisticTargets = b.targets
        await reconciler.enqueue(a)
        await reconciler.enqueue(b)
        let restored = WatchStateReconciler(store: store, applier: applier)
        await restored.drain()
        XCTAssertEqual(applier.playedWrites, [
            .init(played: true, accountID: "a", itemID: "1"),
            .init(played: false, accountID: "b", itemID: "1")
        ])
    }

    func testConflictingSameCanonicalActionsBothDeliverAcrossRelaunch() async throws {
        let store = InMemoryWatchMutationStore()
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier)
        var a = playedMutation(capturedAt: Date(timeIntervalSince1970: 1_000), targets: [target("a", "1")])
        a.rejectedSourceIDs = ["b:1"]
        var b = a
        b.id = UUID()
        b.capturedAt = Date(timeIntervalSince1970: 2_000)
        b.played = false
        b.targets = [target("b", "1")]
        b.optimisticTargets = b.targets
        b.rejectedSourceIDs = ["a:1"]
        await reconciler.enqueue(a)
        await reconciler.enqueue(b)
        let restored = WatchStateReconciler(store: store, applier: applier)
        await restored.drain()
        XCTAssertEqual(applier.playedWrites, [
            .init(played: true, accountID: "a", itemID: "1"),
            .init(played: false, accountID: "b", itemID: "1")
        ])
        var stale = a
        stale.id = UUID()
        stale.capturedAt = Date(timeIntervalSince1970: 900)
        let accepted = await restored.enqueue(stale)
        XCTAssertFalse(accepted)
    }

    func testRejectedSourcesSurviveCoalescingPersistenceAndQueuedExpansion() async throws {
        let origin = target("server", "owned")
        let wrong = target("server", "wrong")
        let older = playedMutation(
            capturedAt: Date(timeIntervalSince1970: 1_000), targets: [origin, wrong]
        )
        var newer = playedMutation(
            capturedAt: Date(timeIntervalSince1970: 2_000), targets: [origin]
        )
        newer.rejectedSourceIDs = [wrong.id]
        newer.expansionPending = true
        let coalesced = WatchStateReconciler.coalesce(existing: older, incoming: newer)
        XCTAssertEqual(coalesced.targets, [origin])
        XCTAssertEqual(coalesced.optimisticTargets, [origin])
        let encoded = try JSONEncoder().encode(coalesced)
        let restored = try JSONDecoder().decode(WatchMutation.self, from: encoded)
        XCTAssertEqual(restored.rejectedSourceIDs, [wrong.id])
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "rejectedSourceIDs")
        XCTAssertThrowsError(try JSONDecoder().decode(
            WatchMutation.self, from: JSONSerialization.data(withJSONObject: object)
        ))
        let applier = FakeWatchApplier()
        applier.targetExpansion = WatchTargetExpansion(targets: [origin, wrong])
        let reconciler = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: applier)
        await reconciler.enqueue(restored)
        await reconciler.drain()
        XCTAssertEqual(applier.playedWrites, [.init(played: true, accountID: "server", itemID: "owned")])
    }

    /// An offline write must survive an app relaunch: the intent is persisted before
    /// the (failing) network call, reloaded from disk by a fresh reconciler, and then
    /// applied once the server is reachable — never silently dropped.
    func testOfflineWriteSurvivesRelaunchThenConverges() async throws {
        let clock = WatchOutboxTestClock()
        let durable = try DurableLocalStateStore(
            secureStore: WatchOutboxMemoryStore()
        )

        // Session 1: enqueue while the server is unreachable; drain fails to apply.
        let applier1 = FakeWatchApplier()
        applier1.failingAccounts = ["plex"]
        do {
            let store1 = try DurableWatchMutationStore(
                store: durable,
                profileID: "prof"
            )
            let reconciler1 = WatchStateReconciler(store: store1, applier: applier1, now: { clock.now })
            await reconciler1.enqueue(playedMutation(capturedAt: Date(), targets: [target("plex", "p1")]))
            await reconciler1.drain()
            let pending1 = await reconciler1.pendingCount
            XCTAssertEqual(pending1, 1, "A failed write stays queued")
            XCTAssertTrue(applier1.playedWrites.isEmpty)
        }

        // Session 2 ("relaunch"): a brand-new reconciler reads the persisted intent.
        let applier2 = FakeWatchApplier() // server now reachable
        let store2 = try DurableWatchMutationStore(
            store: durable,
            profileID: "prof"
        )
        let reconciler2 = WatchStateReconciler(store: store2, applier: applier2, now: { clock.now })
        let reloaded = await reconciler2.pendingCount
        XCTAssertEqual(reloaded, 1, "Intent reloaded from disk")

        clock.advance(30)
        await reconciler2.drain()
        XCTAssertEqual(applier2.playedWrites, [.init(played: true, accountID: "plex", itemID: "p1")])
        let converged = await reconciler2.pendingCount
        XCTAssertEqual(converged, 0, "Converged on relaunch, then pruned")
    }

    func testLegacyPayloadUsesRemainingTargetsForOptimisticReplay() throws {
        let original = playedMutation(
            capturedAt: Date(timeIntervalSince1970: 1_000),
            targets: [target("jellyfin", "j1")]
        )
        let encoded = try JSONEncoder().encode(original)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object.removeValue(forKey: "optimisticTargets")

        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(WatchMutation.self, from: legacyData)

        XCTAssertEqual(decoded.optimisticTargets, original.targets)
    }

    /// "Fail toward writing": if one of two servers is down, the reachable one
    /// converges immediately and the unreachable target stays queued (the watch is
    /// never dropped), then lands on the next drain.
    func testPartialFanOutKeepsOnlyTheFailedTarget() async throws {
        let clock = WatchOutboxTestClock()
        let store = InMemoryWatchMutationStore()
        let applier = FakeWatchApplier()
        applier.failingAccounts = ["plex"]
        let reconciler = WatchStateReconciler(store: store, applier: applier, now: { clock.now })

        await reconciler.enqueue(playedMutation(capturedAt: Date(), targets: [target("jellyfin", "j1"), target("plex", "p1")]))
        await reconciler.drain()

        XCTAssertEqual(applier.playedWrites, [.init(played: true, accountID: "jellyfin", itemID: "j1")])
        let pendingAfterFail = await reconciler.pendingCount
        XCTAssertEqual(pendingAfterFail, 1, "Only the unreachable server stays queued")
        let partial = await reconciler.snapshot().pending
        XCTAssertEqual(partial.first?.targets, [target("plex", "p1")])
        XCTAssertEqual(
            Set(partial.first?.optimisticTargets ?? []),
            Set([target("jellyfin", "j1"), target("plex", "p1")]),
            "UI replay must retain both copies after the successful target is drained"
        )

        applier.failingAccounts = []
        clock.advance(30)
        await reconciler.drain()
        let pendingAfterRetry = await reconciler.pendingCount
        XCTAssertEqual(pendingAfterRetry, 0)
        XCTAssertEqual(applier.playedWrites.last, .init(played: true, accountID: "plex", itemID: "p1"))
    }

    func testExpandedTargetsRemainAvailableForOptimisticReplay() async throws {
        let store = InMemoryWatchMutationStore()
        let applier = FakeWatchApplier()
        applier.failingAccounts = ["plex"]
        applier.targetExpansion = WatchTargetExpansion(targets: [target("plex", "p1")])
        let reconciler = WatchStateReconciler(store: store, applier: applier)
        let mutation = WatchMutation(
            capturedAt: Date(),
            canonicalMediaID: "tmdb:1",
            played: true,
            targets: [target("jellyfin", "j1")],
            expansionPending: true,
            identities: [.external(source: "tmdb", value: "1")],
            kind: .movie
        )

        await reconciler.enqueue(mutation)
        await reconciler.drain()

        let pending = await reconciler.snapshot().pending
        XCTAssertEqual(pending.first?.targets, [target("plex", "p1")])
        XCTAssertEqual(
            Set(pending.first?.optimisticTargets ?? []),
            Set([target("jellyfin", "j1"), target("plex", "p1")])
        )
    }
}

// MARK: - Stale-write suppression

final class WatchOutboxStaleWriteTests: XCTestCase {
    /// A late offline write (older `capturedAt`) for a title that already has a newer
    /// accepted action must be DROPPED so it can't rewind state.
    func testOlderWriteAfterNewerAcceptedIsDropped() async throws {
        let store = InMemoryWatchMutationStore()
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier)

        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)

        // Newer action accepted first.
        let acceptedNewer = await reconciler.enqueue(playedMutation(canonical: "imdb:tt9", played: true, capturedAt: t2, targets: [target("a", "x")]))
        XCTAssertTrue(acceptedNewer)
        // A late, older write for the same title — must be suppressed.
        let acceptedOlder = await reconciler.enqueue(playedMutation(canonical: "imdb:tt9", played: false, capturedAt: t1, targets: [target("a", "x")]))
        XCTAssertFalse(acceptedOlder)

        await reconciler.drain()
        XCTAssertEqual(applier.playedWrites, [.init(played: true, accountID: "a", itemID: "x")],
                       "Only the newer action is applied; the stale one never rewinds it")
    }

    /// A newer action for a title that already had an older queued write supersedes
    /// it (latest-wins), so the older value is never written.
    func testNewerWriteSupersedesOlderQueued() async throws {
        let store = InMemoryWatchMutationStore()
        let applier = FakeWatchApplier()
        applier.failingAccounts = ["a"] // keep the first one queued
        let reconciler = WatchStateReconciler(store: store, applier: applier)

        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)

        await reconciler.enqueue(playedMutation(canonical: "imdb:tt9", played: false, capturedAt: t1, targets: [target("a", "x")]))
        await reconciler.enqueue(playedMutation(canonical: "imdb:tt9", played: true, capturedAt: t2, targets: [target("b", "y")]))
        let coalesced = await reconciler.pendingCount
        XCTAssertEqual(coalesced, 1, "Same title coalesces to one entry")
        let queued = await reconciler.snapshot().pending
        XCTAssertEqual(
            Set(queued.first?.optimisticTargets ?? []),
            Set([target("a", "x"), target("b", "y")]),
            "Coalescing must preserve every title copy for optimistic replay"
        )

        applier.failingAccounts = []
        await reconciler.drain()
        XCTAssertEqual(Set(applier.playedWrites.map(\.accountID)), Set(["a", "b"]))
        XCTAssertTrue(applier.playedWrites.allSatisfy(\.played),
                      "The newer played=true wins on every coalesced target")
    }
}

// MARK: - Trakt mirror idempotency

final class WatchOutboxTraktProgressTests: XCTestCase {
    private func progress(_ percentage: Double, at time: Date = Date()) -> WatchMutation {
        WatchMutation(
            capturedAt: time, canonicalMediaID: "imdb:tt1",
            resumePosition: percentage * 10, targets: [target("server", "movie")],
            traktProgress: TraktScrobbleIntent(
                kind: .movie, title: "Movie", year: nil, seasonNumber: nil,
                episodeNumber: nil, providerIDs: ["Imdb": "tt1"], progress: percentage
            )
        )
    }

    func testPartialProgressPersistsAndRetriesWithoutHistoryMirrorsOrDuplicateServerWrites() async throws {
        let applier = FakeWatchApplier()
        applier.traktFails = true
        applier.wetrakrAccountIdentity = "connected"
        let store = InMemoryWatchMutationStore()
        let reconciler = WatchStateReconciler(store: store, applier: applier)
        await reconciler.enqueue(progress(50))
        await reconciler.drain()
        let pending = await reconciler.snapshot()
        XCTAssertEqual(pending.pending.first?.traktProgress?.progress, 50)
        XCTAssertEqual(pending.pending.first?.isFullyApplied, false)
        XCTAssertEqual(pending.pending.first?.targets, [])
        XCTAssertNil(pending.pending.first?.trakt)
        XCTAssertEqual(pending.pending.first?.wetrakrPending, false)
        let stored = try JSONDecoder().decode(WatchOutboxState.self, from: JSONEncoder().encode(pending))
        XCTAssertEqual(stored, pending)
        try store.save(stored)
        applier.traktFails = false
        let restored = WatchStateReconciler(store: store, applier: applier)
        await restored.drain()
        await restored.drain()
        XCTAssertEqual(applier.traktScrobbles.map(\.progress), [50])
        XCTAssertEqual(applier.resumeWrites.count, 1)
        XCTAssertTrue(applier.playedWrites.isEmpty)
        XCTAssertTrue(applier.simklScrobbles.isEmpty)
        XCTAssertTrue(applier.anilistScrobbles.isEmpty)
        XCTAssertTrue(applier.malScrobbles.isEmpty)
        XCTAssertTrue(applier.wetrakrWrites.isEmpty)
        let final = await restored.snapshot()
        XCTAssertTrue(final.pending.isEmpty)
        XCTAssertTrue(final.appliedTrakt.isEmpty)
    }

    func testLaterSameDayProgressCompletionAndRewatchAreNotSuppressed() async {
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: applier)
        let time = Date()
        for (index, percentage) in [50.0, 80, 100, 20].enumerated() {
            var mutation = progress(percentage, at: time.addingTimeInterval(Double(index)))
            if percentage == 100 {
                mutation.trakt = mutation.traktProgress
                mutation.traktPending = true
                mutation.traktProgress = nil
                mutation.played = true
                mutation.resumePosition = nil
                mutation.clearResume = true
            }
            await reconciler.enqueue(mutation)
            await reconciler.drain()
        }
        XCTAssertEqual(applier.traktScrobbles.map(\.progress), [50, 80, 100, 20])
        let state = await reconciler.snapshot()
        XCTAssertEqual(state.appliedTrakt.count, 1)
        XCTAssertTrue(state.pending.isEmpty)
    }

    func testNewerProgressWinsAndLaterNonProgressActionsDiscardPendingPause() {
        let old = progress(50)
        let newer = progress(80, at: old.capturedAt.addingTimeInterval(1))
        XCTAssertEqual(WatchStateReconciler.coalesce(existing: old, incoming: newer).traktProgress?.progress, 80)
        for action in ["complete", "unwatch", "dismiss", "in-app-resume"] {
            var mutation = newer
            mutation.traktProgress = nil
            switch action {
            case "complete":
                mutation.played = true
                mutation.trakt = newer.traktProgress
                mutation.trakt?.progress = 100
                mutation.traktPending = true
            case "unwatch": mutation.played = false
            case "dismiss": mutation.resumePosition = nil; mutation.clearResume = true
            default: break
            }
            XCTAssertNil(WatchStateReconciler.coalesce(existing: old, incoming: mutation).traktProgress)
        }
    }

    func testEarlierUndeliveredCompletionIsPreservedAlongsideNewPartialWatch() async {
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: applier)
        let partial = progress(30)
        var complete = playedMutation(
            capturedAt: partial.capturedAt.addingTimeInterval(-1),
            targets: partial.targets, trakt: partial.traktProgress
        )
        complete.trakt?.progress = 100
        await reconciler.enqueue(complete)
        await reconciler.enqueue(partial)
        await reconciler.drain()
        XCTAssertEqual(applier.traktScrobbles.map(\.progress), [100, 30])
        XCTAssertEqual(applier.simklScrobbles.map(\.progress), [100])
        XCTAssertEqual(applier.anilistScrobbles.map(\.progress), [100])
        XCTAssertEqual(applier.malScrobbles.map(\.progress), [100])
    }

    func testLegacyOutboxDoesNotInventPausedPlayback() throws {
        let mutation = playedMutation(capturedAt: Date(), targets: [])
        let data = try JSONEncoder().encode(mutation)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["traktProgress"])
        let decoded = try JSONDecoder().decode(WatchMutation.self, from: data)
        XCTAssertNil(decoded.traktProgress)
    }
}

final class WatchOutboxTraktTests: XCTestCase {
    func testOtherTrackerWritesDoNotRequestTraktSettlement() async {
        let refresh = expectation(description: "Coalesced successful destinations")
        let reconciler = WatchStateReconciler(
            store: InMemoryWatchMutationStore(), applier: FakeWatchApplier(),
            onTrackerHistoryChanged: { trackers in
                XCTAssertEqual(trackers, ["simkl", "anilist", "myanimelist"])
                refresh.fulfill()
            }
        )
        var watch = playedMutation(capturedAt: Date(), targets: [], trakt: intent())
        watch.traktPending = false
        watch.wetrakrPending = false
        await reconciler.enqueue(watch)
        await reconciler.drain()
        await fulfillment(of: [refresh], timeout: 1)
    }

    func testRepeatingManualTrackerWatchRefreshesWithoutPostingTwice() async {
        let applier = FakeWatchApplier()
        let refresh = expectation(description: "Refresh on first watch and explicit retry")
        refresh.expectedFulfillmentCount = 2
        let reconciler = WatchStateReconciler(
            store: InMemoryWatchMutationStore(), applier: applier, permitsSourceHistory: { false },
            onTrackerHistoryChanged: { trackers in
                XCTAssertTrue(trackers.contains("trakt"))
                refresh.fulfill()
            }
        )
        let now = Date()
        for _ in 0..<2 {
            var watch = playedMutation(capturedAt: now, targets: [target("jellyfin", "j1")], trakt: intent())
            watch.isExplicitReset = true
            watch.simklPending = false
            watch.anilistPending = false
            watch.malPending = false
            await reconciler.enqueue(watch)
            await reconciler.drain()
        }
        await fulfillment(of: [refresh], timeout: 1)
        XCTAssertEqual(applier.traktScrobbles.count, 1)
        XCTAssertTrue(applier.playedAttempts.isEmpty)
    }

    func testTrackerOnlyAdmissionSurvivesToggleOffRelaunchAndQueuedTwinExpansion() async throws {
        let mode = TrackerWatchHistory()
        let store = InMemoryWatchMutationStore()
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier, permitsSourceHistory: { !mode.enabled })
        let now = Date()
        var old = playedMutation(capturedAt: now, targets: [target("jellyfin", "a")])
        old.expansionPending = true
        await reconciler.enqueue(old)

        await mode.setEnabled(true)
        var latest = playedMutation(capturedAt: now.addingTimeInterval(1), targets: [target("share", "b")], trakt: intent())
        latest.expansionPending = true
        let captured = reconciler.preparingSourceDelivery(latest)
        await mode.setEnabled(false)
        await reconciler.enqueue(captured)
        let queued = await reconciler.snapshot().pending
        XCTAssertEqual(queued.count, 1)
        XCTAssertTrue(try XCTUnwrap(queued.first).targets.isEmpty)
        XCTAssertFalse(try XCTUnwrap(queued.first).expansionPending)
        let restored = WatchStateReconciler(store: store, applier: applier)
        await restored.drain()
        XCTAssertTrue(applier.playedAttempts.isEmpty)
        XCTAssertTrue(applier.resumeWrites.isEmpty)
        XCTAssertEqual(applier.traktScrobbles.count, 1)
        XCTAssertEqual(applier.simklScrobbles.count, 1)
    }

    func testTrackerOnlyDrainRetiresExistingSourceTargetsButKeepsTrackerDelivery() async {
        let mode = TrackerWatchHistory()
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(
            store: InMemoryWatchMutationStore(), applier: applier, permitsSourceHistory: { !mode.enabled }
        )
        await reconciler.enqueue(playedMutation(capturedAt: Date(), targets: [target("plex", "a")], trakt: intent()))
        await mode.setEnabled(true)
        await reconciler.drain()
        await mode.setEnabled(false)
        await reconciler.drain()
        let state = await reconciler.snapshot()
        XCTAssertTrue(state.pending.isEmpty)
        XCTAssertTrue(applier.playedAttempts.isEmpty)
        XCTAssertTrue(applier.resumeWrites.isEmpty)
        XCTAssertEqual(applier.traktScrobbles.count, 1)
    }

    private func intent() -> TraktScrobbleIntent {
        TraktScrobbleIntent(kind: .movie, title: "Dune", year: 2021, seasonNumber: nil, episodeNumber: nil, providerIDs: ["imdb": "tt1160419"], progress: 100)
    }

    /// Trakt is mirrored exactly once even across repeated drains (idempotency
    /// ledger), and a finished watch still scrobbles.
    func testTraktMirroredOnceAcrossDrains() async throws {
        let store = InMemoryWatchMutationStore()
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier)

        await reconciler.enqueue(playedMutation(capturedAt: Date(), targets: [target("jellyfin", "j1")], trakt: intent()))
        await reconciler.drain()
        await reconciler.drain() // a second foreground drain must not double-post

        XCTAssertEqual(applier.traktScrobbles.count, 1)
    }

    func testFinishedWatchMirrorsThroughEveryTrackerAdapter() async {
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(
            store: InMemoryWatchMutationStore(),
            applier: applier
        )

        await reconciler.enqueue(
            playedMutation(
                capturedAt: Date(),
                targets: [target("share", "movie")],
                trakt: intent()
            )
        )
        await reconciler.drain()

        XCTAssertEqual(applier.traktScrobbles.count, 1)
        XCTAssertEqual(applier.simklScrobbles.count, 1)
        XCTAssertEqual(applier.anilistScrobbles.count, 1)
        XCTAssertEqual(applier.malScrobbles.count, 1)
    }

    func testNewerUnwatchCancelsQueuedFinishedWatchForEveryTracker() async {
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(
            store: InMemoryWatchMutationStore(),
            applier: applier
        )
        let finishTime = Date(timeIntervalSince1970: 1_000)
        await reconciler.enqueue(
            playedMutation(
                capturedAt: finishTime,
                targets: [target("share", "movie")],
                trakt: intent()
            )
        )
        await reconciler.enqueue(
            playedMutation(
                played: false,
                capturedAt: finishTime.addingTimeInterval(1),
                targets: [target("share", "movie")]
            )
        )

        await reconciler.drain()

        XCTAssertEqual(
            applier.playedWrites,
            [.init(played: false, accountID: "share", itemID: "movie")]
        )
        XCTAssertTrue(applier.traktScrobbles.isEmpty)
        XCTAssertTrue(applier.simklScrobbles.isEmpty)
        XCTAssertTrue(applier.anilistScrobbles.isEmpty)
        XCTAssertTrue(applier.malScrobbles.isEmpty)
    }

    /// A Trakt failure keeps the mirror pending (server target may already be done)
    /// so it retries — never silently dropped.
    func testTraktFailureRetriesWithoutDroppingServerWrite() async throws {
        let store = InMemoryWatchMutationStore()
        let applier = FakeWatchApplier()
        applier.traktFails = true
        let reconciler = WatchStateReconciler(store: store, applier: applier)

        await reconciler.enqueue(playedMutation(capturedAt: Date(), targets: [target("jellyfin", "j1")], trakt: intent()))
        await reconciler.drain()
        XCTAssertEqual(applier.playedWrites.count, 1, "Server write succeeded")
        let pendingTrakt = await reconciler.pendingCount
        XCTAssertEqual(pendingTrakt, 1, "Trakt mirror still pending")

        applier.traktFails = false
        await reconciler.drain()
        XCTAssertEqual(applier.traktScrobbles.count, 1)
        let done = await reconciler.pendingCount
        XCTAssertEqual(done, 0)
    }
}

// MARK: - Live-session guard (never clobber the now-playing session)

/// The bug these tests pin: a convergence drain that lands on the exact
/// `(account,item)` currently streaming in-app must NOT write to that server
/// while it plays (an out-of-band write — even a session-less one — could race
/// the live now-playing session). The reconciler defers such a target until the
/// live session ends, then converges it. Deferral is never a drop.
final class WatchOutboxLiveSessionTests: XCTestCase {
    func testFinishReplacesDeferredCheckpointBeforeAnyServerWrite() async {
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: applier)
        let episode = target("a", "e3")
        let started = Date()
        await reconciler.beginLiveSession(accountID: "a", itemID: "e3")
        await reconciler.enqueue(WatchMutation(
            capturedAt: started, canonicalMediaID: "show/1/3",
            resumePosition: 1_200, targets: [episode], kind: .episode
        ))
        await reconciler.drain()
        XCTAssertTrue(applier.resumeWrites.isEmpty)
        await reconciler.finishLiveSession(
            accountID: "a", itemID: "e3",
            mutation: WatchMutation(
                capturedAt: started.addingTimeInterval(1), canonicalMediaID: "show/1/3",
                played: true, clearResume: true, targets: [episode], kind: .episode
            )
        )
        XCTAssertEqual(applier.resumeWrites.map(\.seconds), [0], "Never restore old progress after completion")
        XCTAssertEqual(applier.playedWrites.map(\.played), [true])
        let count = await reconciler.pendingCount
        XCTAssertEqual(count, 0)
    }

    private func resumeMutation(capturedAt: Date, targets: [WatchMutationTarget]) -> WatchMutation {
        WatchMutation(
            capturedAt: capturedAt,
            canonicalMediaID: "imdb:tt1",
            resumePosition: 120,
            targets: targets
        )
    }

    /// A drain while item X is the live-playing session emits NO write to X; the
    /// mutation stays queued (deferred, not dropped) and converges once the live
    /// session ends.
    func testDrainDuringLiveSessionDefersWriteToThatItemThenConverges() async throws {
        let store = InMemoryWatchMutationStore()
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier)

        // X is the server currently streaming in-app.
        await reconciler.beginLiveSession(accountID: "jellyfin", itemID: "j1")
        await reconciler.enqueue(resumeMutation(capturedAt: Date(), targets: [target("jellyfin", "j1")]))
        await reconciler.drain()

        XCTAssertTrue(applier.resumeWrites.isEmpty, "No write may land on the live-playing item")
        XCTAssertTrue(applier.playedWrites.isEmpty)
        let deferred = await reconciler.pendingCount
        XCTAssertEqual(deferred, 1, "The write is deferred, not dropped")

        // Playback ends → the deferred write converges.
        await reconciler.endLiveSession(accountID: "jellyfin", itemID: "j1")
        XCTAssertEqual(
            applier.resumeWrites,
            [.init(seconds: 120, accountID: "jellyfin", itemID: "j1")],
            "The deferred write converges once the live session ends"
        )
        let done = await reconciler.pendingCount
        XCTAssertEqual(done, 0)
    }

    /// A drain during a live session still converges the OTHER servers holding the
    /// title immediately — only the live server is deferred. This is the real
    /// cross-server case: keep converging Plex while Jellyfin is the live stream.
    func testDrainDuringLiveSessionStillConvergesOtherServers() async throws {
        let store = InMemoryWatchMutationStore()
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier)

        await reconciler.beginLiveSession(accountID: "jellyfin", itemID: "j1")
        await reconciler.enqueue(resumeMutation(
            capturedAt: Date(),
            targets: [target("jellyfin", "j1"), target("plex", "p1")]
        ))
        await reconciler.drain()

        XCTAssertEqual(
            applier.resumeWrites,
            [.init(seconds: 120, accountID: "plex", itemID: "p1")],
            "The non-live server converges immediately"
        )
        XCTAssertFalse(
            applier.resumeWrites.contains(.init(seconds: 120, accountID: "jellyfin", itemID: "j1")),
            "The live server is never written while playing"
        )
        let pending = await reconciler.pendingCount
        XCTAssertEqual(pending, 1, "The live target is still queued")

        await reconciler.endLiveSession(accountID: "jellyfin", itemID: "j1")
        XCTAssertTrue(applier.resumeWrites.contains(.init(seconds: 120, accountID: "jellyfin", itemID: "j1")))
        let done = await reconciler.pendingCount
        XCTAssertEqual(done, 0)
    }

    /// The guard is item-scoped: a live session for one item never defers writes
    /// for a *different* item on the same account.
    func testLiveSessionGuardIsScopedToTheExactItem() async throws {
        let store = InMemoryWatchMutationStore()
        let applier = FakeWatchApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier)

        await reconciler.beginLiveSession(accountID: "jellyfin", itemID: "j1")
        await reconciler.enqueue(resumeMutation(capturedAt: Date(), targets: [target("jellyfin", "j2")]))
        await reconciler.drain()

        XCTAssertEqual(
            applier.resumeWrites,
            [.init(seconds: 120, accountID: "jellyfin", itemID: "j2")],
            "A different item on the same account is unaffected"
        )
        let done = await reconciler.pendingCount
        XCTAssertEqual(done, 0)
    }
}

// MARK: - Actor reentrancy during apply (r8-reconciler-reentrancy)

/// An applier whose FIRST write parks in-flight until the test releases it, so we
/// can drive the actor-reentrancy race: while a drain is suspended writing the
/// older action, a NEWER action for the same coalesce key is enqueued (and
/// coalesces onto the same pending entry). Without the drain-time guard the newer
/// action was silently lost; this fixture proves it now converges.
private final class GatedWatchApplier: WatchMutationApplying, @unchecked Sendable {
    struct ResumeWrite: Equatable { let seconds: TimeInterval; let accountID: String; let itemID: String }

    private let lock = NSLock()
    private(set) var resumeWrites: [ResumeWrite] = []

    private var gateArmed = true            // only the first write parks
    private var enteredAlready = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var releaser: CheckedContinuation<Void, Never>?
    private var releaseSignalled = false

    /// Suspends until the first gated write is parked in-flight.
    func waitUntilFirstWriteInFlight() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if enteredAlready { lock.unlock(); cont.resume() }
            else { enteredWaiter = cont; lock.unlock() }
        }
    }

    /// Releases the parked first write so the drain resumes.
    func releaseFirstWrite() {
        lock.lock()
        if let r = releaser { releaser = nil; lock.unlock(); r.resume() }
        else { releaseSignalled = true; lock.unlock() }
    }

    private func gateIfNeeded() async {
        lock.lock()
        guard gateArmed else { lock.unlock(); return }
        gateArmed = false
        enteredAlready = true
        let waiter = enteredWaiter; enteredWaiter = nil
        lock.unlock()
        waiter?.resume()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if releaseSignalled { releaseSignalled = false; lock.unlock(); cont.resume() }
            else { releaser = cont; lock.unlock() }
        }
    }

    func setPlayed(_ played: Bool, on target: WatchMutationTarget) async throws {
        await gateIfNeeded()
    }

    func setResumePosition(_ seconds: TimeInterval, on target: WatchMutationTarget, capturedAt: Date) async throws {
        await gateIfNeeded()
        lock.lock()
        resumeWrites.append(.init(seconds: seconds, accountID: target.accountID, itemID: target.itemID))
        lock.unlock()
    }

    func scrobbleTrakt(_ intent: TraktScrobbleIntent) async throws {}
}

final class WatchOutboxReentrancyTests: XCTestCase {
    private func resume(_ seconds: TimeInterval, at capturedAt: Date, target t: WatchMutationTarget) -> WatchMutation {
        WatchMutation(capturedAt: capturedAt, canonicalMediaID: "imdb:ttReentrant",
                      resumePosition: seconds, targets: [t])
    }

    /// A newer action that coalesces onto the pending entry *while the drain is
    /// suspended applying the older one* must still converge — the drain must not
    /// write its stale in-flight copy back over the coalesced newer state (or, if
    /// the older copy finished, drop the newer entry entirely).
    func testCoalesceDuringApplyDoesNotLoseNewerWrite() async throws {
        let store = InMemoryWatchMutationStore()
        let applier = GatedWatchApplier()
        let reconciler = WatchStateReconciler(store: store, applier: applier)
        let t = target("a", "x")

        let t1 = Date()
        await reconciler.enqueue(resume(100, at: t1, target: t))

        // Drain parks inside the first setResumePosition(100).
        let drainTask = Task { await reconciler.drain() }
        await applier.waitUntilFirstWriteInFlight()

        // While parked, a NEWER resume for the same title coalesces in.
        await reconciler.enqueue(resume(250, at: t1.addingTimeInterval(5), target: t))

        applier.releaseFirstWrite()
        await drainTask.value

        XCTAssertTrue(
            applier.resumeWrites.contains(.init(seconds: 250, accountID: "a", itemID: "x")),
            "The newer resume that coalesced during apply must still be written"
        )
        XCTAssertEqual(
            applier.resumeWrites.last, .init(seconds: 250, accountID: "a", itemID: "x"),
            "Final converged state must reflect the NEWER action, not the stale in-flight one"
        )
        let pending = await reconciler.pendingCount
        XCTAssertEqual(pending, 0, "Both writes converge and the entry is pruned")
    }

    func testConfirmationWaitsForServerWriteAndSuppressesSupersededState() async {
        let applier = GatedWatchApplier()
        let confirmations = PersistenceFailureCounter()
        let (events, continuation) = AsyncStream<WatchMutation>.makeStream()
        let reconciler = WatchStateReconciler(
            store: InMemoryWatchMutationStore(), applier: applier,
            onServerStateApplied: {
                confirmations.increment()
                continuation.yield($0)
            }
        )
        let first = Date()
        await reconciler.enqueue(playedMutation(capturedAt: first, targets: [target("a", "e3")]))
        let drain = Task { await reconciler.drain() }
        await applier.waitUntilFirstWriteInFlight()
        XCTAssertEqual(confirmations.value, 0, "Optimistic intent is not server confirmation")
        await reconciler.enqueue(playedMutation(
            played: false, capturedAt: first.addingTimeInterval(1), targets: [target("a", "e3")]
        ))
        applier.releaseFirstWrite()
        await drain.value
        continuation.finish()
        var confirmed: [WatchMutation] = []
        for await event in events { confirmed.append(event) }
        XCTAssertEqual(confirmed.count, 1)
        XCTAssertEqual(confirmed.first?.played, false)
    }

    func testConfirmationContainsOnlyAppliedTargetsAndSurvivesTrackerFailure() async {
        let applier = FakeWatchApplier()
        applier.failingAccounts = ["offline"]
        applier.traktFails = true
        let (events, continuation) = AsyncStream<WatchMutation>.makeStream()
        let reconciler = WatchStateReconciler(
            store: InMemoryWatchMutationStore(), applier: applier,
            onServerStateApplied: { continuation.yield($0) }
        )
        let online = target("online", "e3")
        let offline = target("offline", "e3")
        let live = target("live", "e3")
        await reconciler.beginLiveSession(accountID: live.accountID, itemID: live.itemID)
        await reconciler.enqueue(playedMutation(
            capturedAt: Date(), targets: [online, offline, live],
            trakt: TraktScrobbleIntent(
                kind: .episode, title: "Show", year: nil, seasonNumber: 1, episodeNumber: 3,
                providerIDs: ["imdb": "tt1"], progress: 100
            )
        ))
        await reconciler.drain()
        await reconciler.drain()
        continuation.finish()
        var confirmed: [WatchMutation] = []
        for await event in events { confirmed.append(event) }
        XCTAssertEqual(confirmed.count, 1, "Failed, deferred and tracker-only retries are not confirmations")
        XCTAssertEqual(confirmed.first?.targets, [online])
        let pending = await reconciler.snapshot().pending
        XCTAssertEqual(pending.first?.targets, [offline, live])
    }
}

import XCTest
@testable import ProviderShare

final class ShareMetadataWorkSchedulerTests: XCTestCase {
    private actor Recorder {
        var events: [String] = []
        var active = 0
        var maxActive = 0
        var sliceCalls: [String: Int] = [:]
        var cancelled = 0

        func begin(_ event: String) {
            events.append(event)
            active += 1
            maxActive = max(maxActive, active)
        }

        func end() {
            active -= 1
        }

        func nextSlice(_ account: String) -> Int {
            let next = (sliceCalls[account] ?? 0) + 1
            sliceCalls[account] = next
            return next
        }

        func noteCancelled() {
            cancelled += 1
        }
    }

    private actor Gate {
        var isOpen = false
        func open() { isOpen = true }
    }

    private actor AdmissionGate {
        private var isFirstCall = true
        private var firstCallStarted = false
        private var firstCallContinuation: CheckedContinuation<Void, Never>?
        private var startWaiters: [CheckedContinuation<Void, Never>] = []
        private var laterCallsAllowed = false

        func mayRun() async -> Bool {
            if isFirstCall {
                isFirstCall = false
                firstCallStarted = true
                let waiters = startWaiters
                startWaiters.removeAll()
                waiters.forEach { $0.resume() }
                await withCheckedContinuation { continuation in
                    firstCallContinuation = continuation
                }
                return true
            }
            return laterCallsAllowed
        }

        func waitUntilFirstCallStarts() async {
            guard !firstCallStarted else { return }
            await withCheckedContinuation { continuation in
                startWaiters.append(continuation)
            }
        }

        func releaseFirstCall() {
            firstCallContinuation?.resume()
            firstCallContinuation = nil
        }

        func allowLaterCalls() {
            laterCallsAllowed = true
        }
    }

    private actor WorkGate {
        private var started = false
        private var isOpen = false
        private var continuation: CheckedContinuation<Void, Never>?
        private var startWaiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            started = true
            let waiters = startWaiters
            startWaiters.removeAll()
            waiters.forEach { $0.resume() }
            guard !isOpen else { return }
            await withCheckedContinuation { continuation = $0 }
        }

        func waitUntilStarted() async {
            guard !started else { return }
            await withCheckedContinuation { startWaiters.append($0) }
        }

        func open() {
            isOpen = true
            continuation?.resume()
            continuation = nil
        }
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ predicate: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if await predicate() { return true }
            try? await clock.sleep(for: .milliseconds(5))
        }
        return await predicate()
    }

    func testExcludedAutomaticWorkStaysQueuedWithoutAnIdleWorker() async {
        let recorder = Recorder()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, automaticAccountKeys: ["active"])
        for account in ["inactive", "active"] {
            await scheduler.register(
                accountKey: account, mayRun: { true },
                runSlice: { _ in
                    _ = await recorder.nextSlice(account)
                    return .init(attempted: 1, hasMore: false)
                },
                runItem: { _ in _ = await recorder.nextSlice("item-\(account)") }
            )
            await scheduler.enqueueBacklog(accountKey: account)
        }
        await scheduler.enqueueItem(accountKey: "inactive", itemID: "automatic-detail")
        let activeFinished = await waitUntil {
            let snapshot = await scheduler.snapshot()
            return (await recorder.sliceCalls)["active"] == 1 && !snapshot.isWorkerRunning
        }
        XCTAssertTrue(activeFinished)
        var calls = await recorder.sliceCalls
        XCTAssertNil(calls["inactive"])
        XCTAssertNil(calls["item-inactive"])
        let paused = await scheduler.snapshot()
        XCTAssertEqual(paused.queuedBacklogs, 1)
        XCTAssertEqual(paused.queuedItems, 1)
        await scheduler.setAutomaticAccountKeys(["inactive"], revision: 2)
        let resumed = await waitUntil {
            let snapshot = await scheduler.snapshot()
            let calls = await recorder.sliceCalls
            return calls["inactive"] == 1 && calls["item-inactive"] == 1 && !snapshot.isWorkerRunning
        }
        XCTAssertTrue(resumed)
        calls = await recorder.sliceCalls
        XCTAssertEqual(calls["active"], 1)
        await scheduler.remove(accountKey: "active")
        await scheduler.remove(accountKey: "inactive")
    }

    func testExplicitPassOnExcludedSourceDoesNotAuthorizeLaterAutomaticWork() async {
        let recorder = Recorder()
        let scheduler = ShareMetadataWorkScheduler(
            adaptiveBudget: false,
            configuration: .init(delayBetweenSlices: .milliseconds(1)),
            automaticAccountKeys: []
        )
        await scheduler.register(
            accountKey: "disabled", mayRun: { true },
            runSlice: { _ in
                let count = await recorder.nextSlice("disabled")
                return .init(attempted: 1, hasMore: count < 2)
            },
            runItem: { _ in _ = await recorder.nextSlice("item") }
        )
        await scheduler.enqueueBacklog(accountKey: "disabled")
        await scheduler.enqueueBacklog(accountKey: "disabled", userRequested: true)
        let finished = await waitUntil {
            let snapshot = await scheduler.snapshot()
            return (await recorder.sliceCalls)["disabled"] == 2 && !snapshot.isWorkerRunning
        }
        XCTAssertTrue(finished)
        await scheduler.enqueueBacklog(accountKey: "disabled")
        await scheduler.enqueueItem(accountKey: "disabled", itemID: "manual", userRequested: true)
        let itemFinished = await waitUntil {
            let snapshot = await scheduler.snapshot()
            return (await recorder.sliceCalls)["item"] == 1 && !snapshot.isWorkerRunning
        }
        XCTAssertTrue(itemFinished)
        let calls = await recorder.sliceCalls
        XCTAssertEqual(calls["disabled"], 2)
        let paused = await scheduler.snapshot()
        XCTAssertEqual(paused.queuedBacklogs, 1)
        XCTAssertFalse(paused.isWorkerRunning)
        await scheduler.remove(accountKey: "disabled")
    }

    func testProfileChangeDoesNotWaitForCancellationInsensitiveMetadata() async {
        let recorder = Recorder()
        let gate = WorkGate()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, automaticAccountKeys: ["old"])
        await scheduler.register(
            accountKey: "old", mayRun: { true },
            runSlice: { _ in
                _ = await recorder.nextSlice("old")
                await gate.wait()
                return .init(attempted: 1, hasMore: true)
            },
            runItem: { _ in }
        )
        await scheduler.register(
            accountKey: "new", mayRun: { true },
            runSlice: { _ in
                _ = await recorder.nextSlice("new")
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )
        await scheduler.enqueueBacklog(accountKey: "old")
        let oldStarted = await waitUntil { (await recorder.sliceCalls)["old"] == 1 }
        XCTAssertTrue(oldStarted)
        await scheduler.setAutomaticAccountKeys(["new"], revision: 3)
        await scheduler.setAutomaticAccountKeys(["old"], revision: 2)
        await scheduler.enqueueBacklog(accountKey: "new")
        let newFinished = await waitUntil { (await recorder.sliceCalls)["new"] == 1 }
        XCTAssertTrue(newFinished, "The new profile must not wait for old HTTP/transport teardown.")
        await gate.open()
        let idle = await waitUntil { !(await scheduler.snapshot()).isWorkerRunning }
        XCTAssertTrue(idle)
        let calls = await recorder.sliceCalls
        XCTAssertEqual(calls["old"], 1, "Neither a stale scope nor late cancelled work may restart the old profile.")
        await scheduler.remove(accountKey: "old")
        await scheduler.remove(accountKey: "new")
    }

    func testScopeRevokedDuringAdmissionCannotStartAResolver() async {
        let recorder = Recorder()
        let gate = AdmissionGate()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, automaticAccountKeys: ["source"])
        await scheduler.register(
            accountKey: "source", mayRun: { await gate.mayRun() },
            runSlice: { _ in
                _ = await recorder.nextSlice("source")
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )
        await scheduler.enqueueBacklog(accountKey: "source")
        await gate.waitUntilFirstCallStarts()
        await scheduler.setAutomaticAccountKeys([], revision: 1)
        await gate.releaseFirstCall()
        let idle = await waitUntil { !(await scheduler.snapshot()).isWorkerRunning }
        XCTAssertTrue(idle)
        let calls = await recorder.sliceCalls
        XCTAssertTrue(calls.isEmpty)
        await scheduler.remove(accountKey: "source")
    }

    func testReenabledSourceWaitsForItsEarlierPauseCallback() async {
        let recorder = Recorder()
        let pause = WorkGate()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, automaticAccountKeys: ["source"])
        await scheduler.register(
            accountKey: "source", mayRun: { true },
            runSlice: { _ in
                _ = await recorder.nextSlice("work")
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in },
            pauseForScope: {
                _ = await recorder.nextSlice("pause")
                await pause.wait()
            }
        )
        let disabling = Task { await scheduler.setAutomaticAccountKeys([], revision: 1) }
        let pausing = await waitUntil { (await recorder.sliceCalls)["pause"] == 1 }
        XCTAssertTrue(pausing)
        await scheduler.enqueueBacklog(accountKey: "source")
        await scheduler.setAutomaticAccountKeys(["source"], revision: 2)
        let held = await scheduler.snapshot()
        XCTAssertFalse(held.isWorkerRunning, "The stale pause must finish before new work can advertise progress.")
        await pause.open()
        await disabling.value
        let resumed = await waitUntil { (await recorder.sliceCalls)["work"] == 1 }
        XCTAssertTrue(resumed)
        await scheduler.remove(accountKey: "source")
    }

    func testExplicitMetadataPassRetainsIntentAcrossForegroundSuspension() async {
        let recorder = Recorder()
        let gate = WorkGate()
        let scheduler = ShareMetadataWorkScheduler(
            adaptiveBudget: false,
            configuration: .init(delayBetweenSlices: .milliseconds(1)),
            automaticAccountKeys: []
        )
        await scheduler.register(
            accountKey: "excluded", mayRun: { true },
            runSlice: { _ in
                let call = await recorder.nextSlice("work")
                if call == 1 { await gate.wait() }
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in },
            finishPass: { _ = await recorder.nextSlice("finish") }
        )
        await scheduler.enqueueBacklog(accountKey: "excluded", userRequested: true)
        let started = await waitUntil { (await recorder.sliceCalls)["work"] == 1 }
        XCTAssertTrue(started)
        await scheduler.setBackgroundWorkAllowed(false)
        await gate.open()
        await scheduler.setBackgroundWorkAllowed(true)
        let resumed = await waitUntil {
            let snapshot = await scheduler.snapshot()
            return (await recorder.sliceCalls)["work"] == 2 && !snapshot.isWorkerRunning
        }
        XCTAssertTrue(resumed)
        let calls = await recorder.sliceCalls
        XCTAssertEqual(calls["finish"], 1, "Reset the preceding logical pass once; suspension must not reset it again.")
        await scheduler.enqueueBacklog(accountKey: "excluded")
        let paused = await scheduler.snapshot()
        XCTAssertFalse(paused.isWorkerRunning)
        await scheduler.remove(accountKey: "excluded")
    }

    func testAutomaticDuplicateCannotStripAnExplicitPassOfItsRemainingPermission() async {
        let recorder = Recorder()
        let gate = WorkGate()
        let scheduler = ShareMetadataWorkScheduler(
            adaptiveBudget: false,
            configuration: .init(delayBetweenSlices: .milliseconds(1)),
            automaticAccountKeys: []
        )
        await scheduler.register(
            accountKey: "excluded", mayRun: { true },
            runSlice: { _ in
                let count = await recorder.nextSlice("work")
                if count == 1 { await gate.wait() }
                return .init(attempted: 1, hasMore: count < 2)
            },
            runItem: { _ in }
        )
        await scheduler.enqueueBacklog(accountKey: "excluded", userRequested: true)
        let started = await waitUntil { (await recorder.sliceCalls)["work"] == 1 }
        XCTAssertTrue(started)
        await scheduler.enqueueBacklog(accountKey: "excluded")
        await gate.open()
        let finished = await waitUntil {
            let snapshot = await scheduler.snapshot()
            return (await recorder.sliceCalls)["work"] == 2 && !snapshot.isWorkerRunning
        }
        XCTAssertTrue(finished, "Coalescing an automatic request must retain the explicit pass's remaining slices.")
        await scheduler.remove(accountKey: "excluded")
    }

    func testExplicitRefreshCanAdoptAnAlreadyRunningItem() async {
        let recorder = Recorder()
        let gate = WorkGate()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, automaticAccountKeys: ["source"])
        await scheduler.register(
            accountKey: "source", mayRun: { true },
            runSlice: { _ in .init(attempted: 0, hasMore: false) },
            runItem: { _ in
                _ = await recorder.nextSlice("item")
                await gate.wait()
                if Task.isCancelled { await recorder.noteCancelled() }
            }
        )
        await scheduler.enqueueItem(accountKey: "source", itemID: "title")
        let started = await waitUntil { (await recorder.sliceCalls)["item"] == 1 }
        XCTAssertTrue(started)
        await scheduler.enqueueItem(accountKey: "source", itemID: "title", userRequested: true)
        await scheduler.setAutomaticAccountKeys([], revision: 1)
        await gate.open()
        let finished = await waitUntil { !(await scheduler.snapshot()).isWorkerRunning }
        XCTAssertTrue(finished)
        let cancelled = await recorder.cancelled
        XCTAssertEqual(cancelled, 0)
        let snapshot = await scheduler.snapshot()
        XCTAssertEqual(snapshot.queuedItems, 0)
        await scheduler.remove(accountKey: "source")
    }

    func testBacklogSlicesAreSerializedAcrossAccounts() async {
        let recorder = Recorder()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 3,
            maxSliceDuration: .milliseconds(50),
            delayBetweenSlices: .milliseconds(1),
            interactiveIdleDelay: .milliseconds(10),
            blockedPollDelay: .milliseconds(1)
        ))

        for account in ["a", "b"] {
            await scheduler.register(
                accountKey: account,
                mayRun: { true },
                runSlice: { budget in
                    await recorder.begin("slice-\(account)")
                    try? await Task.sleep(for: .milliseconds(10))
                    await recorder.end()
                    let call = await recorder.nextSlice(account)
                    return ShareEnrichmentSliceResult(attempted: 1, hasMore: call < 2)
                },
                runItem: { _ in }
            )
        }

        await scheduler.enqueueBacklog(accountKey: "a")
        await scheduler.enqueueBacklog(accountKey: "b")
        let finished = await waitUntil {
            let snapshot = await scheduler.snapshot()
            let calls = await recorder.sliceCalls
            return snapshot.queuedBacklogs == 0
                && snapshot.runningAccountKey == nil
                && calls["a"] == 2
                && calls["b"] == 2
        }

        XCTAssertTrue(finished)
        let maxActive = await recorder.maxActive
        XCTAssertEqual(maxActive, 1)
    }

    func testPreferredBacklogRunsFirstAndOtherProfilesEventuallyRun() async {
        let recorder = Recorder()
        let gate = Gate()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 1,
            maxSliceDuration: .seconds(1),
            delayBetweenSlices: .milliseconds(1),
            interactiveIdleDelay: .milliseconds(1),
            blockedPollDelay: .milliseconds(1)
        ))
        await scheduler.setPreferredAccountKeys(["active"])

        for account in ["inactive", "active"] {
            await scheduler.register(
                accountKey: account,
                mayRun: { await gate.isOpen },
                runSlice: { budget in
                    await recorder.begin(account)
                    await recorder.end()
                    let call = await recorder.nextSlice(account)
                    return ShareEnrichmentSliceResult(
                        attempted: 1,
                        hasMore: account == "active" && call < 2
                    )
                },
                runItem: { _ in }
            )
        }

        await scheduler.enqueueBacklog(accountKey: "inactive")
        await scheduler.enqueueBacklog(accountKey: "active")
        await gate.open()

        let finished = await waitUntil {
            (await recorder.events).count == 3
        }
        XCTAssertTrue(finished)
        let events = await recorder.events
        XCTAssertEqual(events.first, "active")
        XCTAssertEqual(events.filter { $0 == "active" }.count, 2)
        XCTAssertEqual(events.filter { $0 == "inactive" }.count, 1)
    }

    func testBlockedPreferredBacklogFallsBackToOtherProfile() async {
        let recorder = Recorder()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 1,
            maxSliceDuration: .seconds(1),
            delayBetweenSlices: .milliseconds(1),
            interactiveIdleDelay: .milliseconds(1),
            blockedPollDelay: .milliseconds(1)
        ))
        await scheduler.setPreferredAccountKeys(["active"])
        await scheduler.register(
            accountKey: "active",
            mayRun: { false },
            runSlice: { budget in
                await recorder.begin("active")
                await recorder.end()
                return ShareEnrichmentSliceResult(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )
        await scheduler.register(
            accountKey: "inactive",
            mayRun: { true },
            runSlice: { budget in
                await recorder.begin("inactive")
                await recorder.end()
                return ShareEnrichmentSliceResult(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )

        await scheduler.enqueueBacklog(accountKey: "active")
        await scheduler.enqueueBacklog(accountKey: "inactive")

        let finished = await waitUntil {
            (await recorder.events) == ["inactive"]
        }
        XCTAssertTrue(finished)
    }

    func testOpenedItemJumpsAheadOfBlockedBacklog() async {
        let recorder = Recorder()
        let gate = Gate()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 1,
            maxSliceDuration: .seconds(1),
            delayBetweenSlices: .milliseconds(1),
            interactiveIdleDelay: .milliseconds(1),
            blockedPollDelay: .milliseconds(1)
        ))
        await scheduler.register(
            accountKey: "a",
            mayRun: { await gate.isOpen },
            runSlice: { budget in
                await recorder.begin("backlog")
                await recorder.end()
                return ShareEnrichmentSliceResult(attempted: 1, hasMore: false)
            },
            runItem: { itemID in
                await recorder.begin("item-\(itemID)")
                await recorder.end()
            }
        )

        await scheduler.enqueueBacklog(accountKey: "a")
        await scheduler.enqueueItem(accountKey: "a", itemID: "opened")
        await gate.open()
        let finished = await waitUntil {
            (await recorder.events).count == 2
        }

        XCTAssertTrue(finished)
        let events = await recorder.events
        XCTAssertEqual(events, ["item-opened", "backlog"])
    }

    func testInteractiveActivityCancelsCurrentBacklogSlice() async {
        let recorder = Recorder()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 10,
            maxSliceDuration: .seconds(2),
            delayBetweenSlices: .milliseconds(1),
            interactiveIdleDelay: .seconds(1),
            blockedPollDelay: .milliseconds(1)
        ))
        await scheduler.register(
            accountKey: "a",
            mayRun: { true },
            runSlice: { budget in
                await recorder.begin("slice")
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    await recorder.noteCancelled()
                }
                await recorder.end()
                return ShareEnrichmentSliceResult(attempted: 0, hasMore: true)
            },
            runItem: { _ in }
        )

        await scheduler.enqueueBacklog(accountKey: "a")
        let started = await waitUntil { await recorder.active == 1 }
        XCTAssertTrue(started)
        await scheduler.noteInteractiveActivity(accountKey: "a")
        let cancelled = await waitUntil { await recorder.cancelled == 1 }
        await scheduler.remove(accountKey: "a")

        XCTAssertTrue(cancelled)
    }

    func testBackgroundSuspensionStopsRunningWorkUntilForegroundResume() async {
        let recorder = Recorder()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 1,
            maxSliceDuration: .seconds(1),
            delayBetweenSlices: .milliseconds(1),
            interactiveIdleDelay: .milliseconds(1),
            blockedPollDelay: .milliseconds(1)
        ))
        await scheduler.register(
            accountKey: "a",
            mayRun: { true },
            runSlice: { _ in
                let call = await recorder.nextSlice("a")
                await recorder.begin("slice-\(call)")
                if call == 1 {
                    do {
                        try await Task.sleep(for: .seconds(5))
                    } catch {
                        await recorder.noteCancelled()
                    }
                }
                await recorder.end()
                return .init(attempted: 1, hasMore: call == 1)
            },
            runItem: { _ in }
        )

        await scheduler.enqueueBacklog(accountKey: "a")
        let started = await waitUntil { await recorder.active == 1 }
        XCTAssertTrue(started)

        await scheduler.setBackgroundWorkAllowed(false)
        let stopped = await waitUntil {
            let cancelled = await recorder.cancelled
            let active = await recorder.active
            return cancelled == 1 && active == 0
        }
        XCTAssertTrue(stopped)
        try? await Task.sleep(for: .milliseconds(50))
        let whileInactive = await recorder.events
        let inactiveSnapshot = await scheduler.snapshot()
        XCTAssertEqual(whileInactive, ["slice-1"])
        XCTAssertEqual(inactiveSnapshot.queuedBacklogs, 1)
        XCTAssertNil(inactiveSnapshot.runningAccountKey)

        await scheduler.setBackgroundWorkAllowed(true)
        let resumed = await waitUntil { await recorder.sliceCalls["a"] == 2 }
        XCTAssertTrue(resumed)
        await scheduler.remove(accountKey: "a")
        let finalEvents = await recorder.events
        XCTAssertEqual(finalEvents, ["slice-1", "slice-2"])
    }

    func testForegroundServesOtherAccountsWhileCancelledWorkStillDrains() async {
        let recorder = Recorder()
        let gate = WorkGate()
        let scheduler = ShareMetadataWorkScheduler(
            adaptiveBudget: false,
            configuration: .init(
                maxItemsPerSlice: 1,
                maxSliceDuration: .seconds(1),
                delayBetweenSlices: .milliseconds(1),
                interactiveIdleDelay: .milliseconds(1),
                blockedPollDelay: .milliseconds(1)
            )
        )
        await scheduler.register(
            accountKey: "stalled",
            mayRun: { true },
            runSlice: { _ in
                await recorder.begin("stalled")
                await gate.wait()
                if Task.isCancelled {
                    await recorder.noteCancelled()
                }
                await recorder.end()
                return .init(attempted: 0, hasMore: true)
            },
            runItem: { _ in }
        )
        await scheduler.register(
            accountKey: "ready",
            mayRun: { true },
            runSlice: { _ in
                await recorder.begin("ready")
                await recorder.end()
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )

        await scheduler.enqueueBacklog(accountKey: "stalled")
        await gate.waitUntilStarted()

        let suspension = Task {
            await scheduler.setBackgroundWorkAllowed(false, revision: 1)
            await recorder.begin("suspended")
            await recorder.end()
        }
        let suspensionReturned = await waitUntil {
            (await recorder.events).contains("suspended")
        }
        XCTAssertTrue(
            suspensionReturned,
            "suspension admission must not await cancellation-insensitive work"
        )

        await scheduler.setBackgroundWorkAllowed(true, revision: 2)
        await scheduler.enqueueBacklog(accountKey: "ready")
        let unrelatedResumed = await waitUntil {
            (await recorder.events).contains("ready")
        }
        XCTAssertTrue(
            unrelatedResumed,
            "foreground must resume unrelated accounts while old work drains"
        )

        await gate.open()
        _ = await suspension.value
        let oldCancelled = await waitUntil { await recorder.cancelled == 1 }
        XCTAssertTrue(oldCancelled)
        await scheduler.remove(accountKey: "stalled")
        await scheduler.remove(accountKey: "ready")
    }

    func testStaleBackgroundRevisionCannotOverrideNewerForegroundState() async {
        let recorder = Recorder()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false)
        await scheduler.register(
            accountKey: "a",
            mayRun: { true },
            runSlice: { _ in
                await recorder.begin("slice")
                await recorder.end()
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )

        await scheduler.setBackgroundWorkAllowed(true, revision: 2)
        await scheduler.setBackgroundWorkAllowed(false, revision: 1)
        await scheduler.enqueueBacklog(accountKey: "a")

        let ran = await waitUntil { await recorder.events == ["slice"] }
        XCTAssertTrue(ran)
        await scheduler.remove(accountKey: "a")
    }

    func testStaleAdmissionCallbackCannotStartWorkAfterLifecycleRestart() async {
        let recorder = Recorder()
        let gate = AdmissionGate()
        let scheduler = ShareMetadataWorkScheduler(
            adaptiveBudget: false,
            configuration: .init(
                maxItemsPerSlice: 1,
                maxSliceDuration: .seconds(1),
                delayBetweenSlices: .milliseconds(1),
                interactiveIdleDelay: .milliseconds(1),
                blockedPollDelay: .milliseconds(1)
            )
        )
        await scheduler.register(
            accountKey: "a",
            mayRun: { await gate.mayRun() },
            runSlice: { _ in
                await recorder.begin("slice")
                await recorder.end()
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )

        await scheduler.enqueueBacklog(accountKey: "a")
        await gate.waitUntilFirstCallStarts()
        await scheduler.setBackgroundWorkAllowed(false, revision: 1)
        await scheduler.setBackgroundWorkAllowed(true, revision: 2)
        await gate.allowLaterCalls()
        await gate.releaseFirstCall()

        let recovered = await waitUntil {
            await recorder.events == ["slice"]
        }
        XCTAssertTrue(recovered)
        try? await Task.sleep(for: .milliseconds(20))
        let finalEvents = await recorder.events
        XCTAssertEqual(
            finalEvents,
            ["slice"],
            "the stale pre-suspension admission must not also launch"
        )
        await scheduler.remove(accountKey: "a")
    }

    func testInterruptInvalidatesAdmissionAlreadyInFlight() async {
        let recorder = Recorder()
        let gate = AdmissionGate()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 1,
            maxSliceDuration: .seconds(1),
            delayBetweenSlices: .milliseconds(1),
            interactiveIdleDelay: .milliseconds(1),
            blockedPollDelay: .milliseconds(1)
        ))
        await scheduler.register(
            accountKey: "a",
            mayRun: { await gate.mayRun() },
            runSlice: { budget in
                await recorder.begin("slice")
                await recorder.end()
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )

        await scheduler.enqueueBacklog(accountKey: "a")
        await gate.waitUntilFirstCallStarts()
        await scheduler.interrupt(accountKey: "a")
        await gate.releaseFirstCall()
        try? await Task.sleep(for: .milliseconds(30))
        let beforeRecovery = await recorder.events
        XCTAssertTrue(beforeRecovery.isEmpty, "stale admission must not start work")

        await gate.allowLaterCalls()
        let recovered = await waitUntil { (await recorder.events).count == 1 }
        await scheduler.remove(accountKey: "a")
        XCTAssertTrue(recovered)
    }

    func testSuspensionBlocksRetryAcrossAdmissionTransition() async {
        let recorder = Recorder()
        let gate = AdmissionGate()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 1,
            maxSliceDuration: .seconds(1),
            delayBetweenSlices: .milliseconds(1),
            interactiveIdleDelay: .milliseconds(1),
            blockedPollDelay: .milliseconds(1)
        ))
        await scheduler.register(
            accountKey: "a",
            mayRun: { await gate.mayRun() },
            runSlice: { budget in
                await recorder.begin("slice")
                await recorder.end()
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )

        await scheduler.enqueueBacklog(accountKey: "a")
        await gate.waitUntilFirstCallStarts()
        await scheduler.suspend(accountKey: "a")
        await gate.allowLaterCalls()
        await gate.releaseFirstCall()
        try? await Task.sleep(for: .milliseconds(30))
        let whileSuspended = await recorder.events
        XCTAssertTrue(whileSuspended.isEmpty)

        await scheduler.resume(accountKey: "a")
        let resumed = await waitUntil { (await recorder.events).count == 1 }
        await scheduler.remove(accountKey: "a")
        XCTAssertTrue(resumed)
    }

    func testRemovalInvalidatesAdmissionAndWaitsForRunningWork() async {
        let recorder = Recorder()
        let gate = AdmissionGate()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 1,
            maxSliceDuration: .seconds(1),
            delayBetweenSlices: .milliseconds(1),
            interactiveIdleDelay: .milliseconds(1),
            blockedPollDelay: .milliseconds(1)
        ))
        await scheduler.register(
            accountKey: "a",
            mayRun: { await gate.mayRun() },
            runSlice: { budget in
                await recorder.begin("slice")
                try? await Task.sleep(for: .seconds(5))
                await recorder.end()
                return .init(attempted: 0, hasMore: true)
            },
            runItem: { _ in }
        )

        await scheduler.enqueueBacklog(accountKey: "a")
        await gate.waitUntilFirstCallStarts()
        let removal = Task { await scheduler.remove(accountKey: "a") }
        await gate.allowLaterCalls()
        await gate.releaseFirstCall()
        await removal.value
        try? await Task.sleep(for: .milliseconds(30))

        let events = await recorder.events
        let snapshot = await scheduler.snapshot()
        XCTAssertTrue(events.isEmpty)
        XCTAssertNil(snapshot.runningAccountKey)
        XCTAssertEqual(snapshot.queuedBacklogs, 0)
    }

    func testRemovedWorkCannotRequeueIntoReplacementRegistration() async {
        let recorder = Recorder()
        let gate = WorkGate()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 1,
            maxSliceDuration: .seconds(1),
            delayBetweenSlices: .milliseconds(1),
            interactiveIdleDelay: .milliseconds(1),
            blockedPollDelay: .milliseconds(1)
        ))
        await scheduler.register(
            accountKey: "a",
            mayRun: { true },
            runSlice: { budget in
                await recorder.begin("old")
                await gate.wait()
                await recorder.end()
                return .init(attempted: 0, hasMore: true)
            },
            runItem: { _ in }
        )
        await scheduler.enqueueBacklog(accountKey: "a")
        await gate.waitUntilStarted()

        let removal = Task { await scheduler.remove(accountKey: "a") }
        try? await Task.sleep(for: .milliseconds(10))
        await scheduler.register(
            accountKey: "a",
            mayRun: { true },
            runSlice: { budget in
                await recorder.begin("new")
                await recorder.end()
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )
        await scheduler.enqueueBacklog(accountKey: "a")
        await gate.open()
        await removal.value
        let replacementRan = await waitUntil {
            (await recorder.events).filter { $0 == "new" }.count == 1
        }
        try? await Task.sleep(for: .milliseconds(20))
        let events = await recorder.events
        await scheduler.remove(accountKey: "a")

        XCTAssertTrue(replacementRan)
        XCTAssertEqual(events.filter { $0 == "new" }.count, 1)
    }

    // MARK: - A3: stale work discarded on replacement DURING admission (no requeue)

    func testStaleBacklogDiscardedWhenRegistrationReplacedDuringAdmission() async {
        let recorder = Recorder()
        let gate = AdmissionGate()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 1,
            maxSliceDuration: .seconds(1),
            delayBetweenSlices: .milliseconds(1),
            interactiveIdleDelay: .milliseconds(1),
            blockedPollDelay: .milliseconds(1)
        ))
        await scheduler.register(
            accountKey: "a",
            mayRun: { await gate.mayRun() },
            runSlice: { budget in
                await recorder.begin("old")
                await recorder.end()
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )
        await scheduler.enqueueBacklog(accountKey: "a")
        await gate.waitUntilFirstCallStarts()

        await scheduler.remove(accountKey: "a")
        await scheduler.register(
            accountKey: "a",
            mayRun: { true },
            runSlice: { budget in
                await recorder.begin("new")
                await recorder.end()
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )
        await gate.releaseFirstCall()
        try? await Task.sleep(for: .milliseconds(60))

        let events = await recorder.events
        let snapshot = await scheduler.snapshot()
        await scheduler.remove(accountKey: "a")

        XCTAssertFalse(events.contains("old"), "stale work must not run under the replacement")
        XCTAssertFalse(
            events.contains("new"),
            "a replacement with no new enqueue must not inherit stale queued work"
        )
        XCTAssertEqual(snapshot.queuedBacklogs, 0, "stale work must be discarded, not requeued")
    }

    func testStaleUrgentItemDiscardedWhenRegistrationReplacedDuringAdmission() async {
        let recorder = Recorder()
        let gate = AdmissionGate()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 1,
            maxSliceDuration: .seconds(1),
            delayBetweenSlices: .milliseconds(1),
            interactiveIdleDelay: .milliseconds(1),
            blockedPollDelay: .milliseconds(1)
        ))
        await scheduler.register(
            accountKey: "a",
            mayRun: { await gate.mayRun() },
            runSlice: { budget in .init(attempted: 0, hasMore: false) },
            runItem: { itemID in
                await recorder.begin("old-item-\(itemID)")
                await recorder.end()
            }
        )
        await scheduler.enqueueItem(accountKey: "a", itemID: "x")
        await gate.waitUntilFirstCallStarts()

        await scheduler.remove(accountKey: "a")
        await scheduler.register(
            accountKey: "a",
            mayRun: { true },
            runSlice: { budget in .init(attempted: 0, hasMore: false) },
            runItem: { itemID in
                await recorder.begin("new-item-\(itemID)")
                await recorder.end()
            }
        )
        await gate.releaseFirstCall()
        try? await Task.sleep(for: .milliseconds(60))

        let events = await recorder.events
        let snapshot = await scheduler.snapshot()
        await scheduler.remove(accountKey: "a")

        XCTAssertTrue(events.isEmpty, "no stale urgent item may run under the replacement")
        XCTAssertEqual(snapshot.queuedItems, 0, "stale urgent work must be discarded, not requeued")
    }

    // MARK: - A6: bounded preferred-backlog fairness and aging

    func testNonPreferredBacklogAdmittedWithinBurstQuotaUnderInfinitePreferred() async {
        let recorder = Recorder()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 1,
            maxSliceDuration: .seconds(1),
            delayBetweenSlices: .zero,
            interactiveIdleDelay: .milliseconds(1),
            blockedPollDelay: .milliseconds(1),
            preferredBacklogBurst: 2,
            nonPreferredAgePromotion: .seconds(1000)
        ))
        await scheduler.setPreferredAccountKeys(["p"])
        await scheduler.register(
            accountKey: "p",
            mayRun: { true },
            runSlice: { budget in
                await recorder.begin("p")
                await recorder.end()
                return .init(attempted: 1, hasMore: true)
            },
            runItem: { _ in }
        )
        await scheduler.register(
            accountKey: "n",
            mayRun: { true },
            runSlice: { budget in
                await recorder.begin("n")
                await recorder.end()
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )
        await scheduler.enqueueBacklog(accountKey: "p")
        await scheduler.enqueueBacklog(accountKey: "n")

        let admitted = await waitUntil {
            (await recorder.events).contains("n")
        }
        let events = await recorder.events
        await scheduler.remove(accountKey: "p")
        await scheduler.remove(accountKey: "n")

        XCTAssertTrue(admitted, "a runnable non-preferred account must not be starved")
        XCTAssertEqual(
            Array(events.prefix(3)), ["p", "p", "n"],
            "preferred bias runs the burst, then admits one non-preferred account"
        )
    }

    func testAgedNonPreferredBacklogRunsUnderSteadyPreferred() async {
        let recorder = Recorder()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 1,
            maxSliceDuration: .seconds(1),
            delayBetweenSlices: .zero,
            interactiveIdleDelay: .milliseconds(1),
            blockedPollDelay: .milliseconds(1),
            preferredBacklogBurst: 100_000,
            nonPreferredAgePromotion: .milliseconds(30)
        ))
        await scheduler.setPreferredAccountKeys(["p"])
        await scheduler.register(
            accountKey: "p",
            mayRun: { true },
            runSlice: { budget in
                await recorder.begin("p")
                await recorder.end()
                return .init(attempted: 1, hasMore: true)
            },
            runItem: { _ in }
        )
        await scheduler.register(
            accountKey: "n",
            mayRun: { true },
            runSlice: { budget in
                await recorder.begin("n")
                await recorder.end()
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )
        await scheduler.enqueueBacklog(accountKey: "p")
        await scheduler.enqueueBacklog(accountKey: "n")

        let promoted = await waitUntil {
            (await recorder.events).contains("n")
        }
        let events = await recorder.events
        await scheduler.remove(accountKey: "p")
        await scheduler.remove(accountKey: "n")

        XCTAssertTrue(promoted, "an aged non-preferred account must eventually run")
        let firstNonPreferred = events.firstIndex(of: "n") ?? 0
        XCTAssertGreaterThanOrEqual(
            firstNonPreferred, 1,
            "aging promotes only after a wait, so preferred work runs first"
        )
    }

    func testBlockedNonPreferredCannotConsumePreferredBurstQuota() async {
        let recorder = Recorder()
        let scheduler = ShareMetadataWorkScheduler(adaptiveBudget: false, configuration: .init(
            maxItemsPerSlice: 1,
            maxSliceDuration: .seconds(1),
            delayBetweenSlices: .zero,
            interactiveIdleDelay: .milliseconds(1),
            blockedPollDelay: .milliseconds(1),
            preferredBacklogBurst: 2,
            nonPreferredAgePromotion: .seconds(1000)
        ))
        await scheduler.setPreferredAccountKeys(["p"])
        await scheduler.register(
            accountKey: "p",
            mayRun: { true },
            runSlice: { budget in
                await recorder.begin("p")
                await recorder.end()
                return .init(attempted: 1, hasMore: true)
            },
            runItem: { _ in }
        )
        await scheduler.register(
            accountKey: "n",
            mayRun: { false },
            runSlice: { budget in
                await recorder.begin("n")
                await recorder.end()
                return .init(attempted: 1, hasMore: false)
            },
            runItem: { _ in }
        )
        await scheduler.enqueueBacklog(accountKey: "p")
        await scheduler.enqueueBacklog(accountKey: "n")

        let progressed = await waitUntil {
            (await recorder.events).filter { $0 == "p" }.count >= 5
        }
        let events = await recorder.events
        await scheduler.remove(accountKey: "p")
        await scheduler.remove(accountKey: "n")

        XCTAssertTrue(progressed, "a blocked non-preferred account must not stall preferred progress")
        XCTAssertEqual(events.filter { $0 == "n" }.count, 0, "the blocked account never runs")
    }
}

import Foundation

public protocol MediaIOScannerResource: AnyObject, Sendable {
    var isDrained: Bool { get }
    func cancel() async
    func forceClose() async throws
}

public protocol MediaIODrainDeadline: Sendable {
    func waitForDrain(
        of resource: any MediaIOScannerResource,
        timeout: Duration
    ) async -> Bool
}

public struct MediaIOOneSecondDeadline: MediaIODrainDeadline {
    public init() {}

    public func waitForDrain(
        of resource: any MediaIOScannerResource,
        timeout: Duration
    ) async -> Bool {
        guard timeout > .zero else { return false }
        guard !resource.isDrained else { return true }

        let clock = ContinuousClock()
        let end = clock.now.advanced(by: timeout)
        let pollInterval = Duration.milliseconds(10)
        while clock.now < end {
            let remaining = clock.now.duration(to: end)
            do {
                try await clock.sleep(for: remaining < pollInterval ? remaining : pollInterval)
            } catch {
                return resource.isDrained
            }
            if resource.isDrained { return true }
        }
        return resource.isDrained
    }
}

/// A task group waits for cancelled children to exit, so an unresponsive scanner could block
/// playback beyond the deadline.
final class MediaIORaceLatch<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var settled = false
    private var value: Value?
    private var continuation: CheckedContinuation<Value, Never>?

    func wait() async -> Value {
        await withCheckedContinuation { continuation in
            let resolved: Value? = lock.withLock {
                if settled { return value }
                self.continuation = continuation
                return nil
            }
            if let resolved { continuation.resume(returning: resolved) }
        }
    }

    func resolve(_ newValue: Value) {
        let waiter: CheckedContinuation<Value, Never>? = lock.withLock {
            guard !settled else { return nil }
            settled = true
            value = newValue
            let waiter = continuation
            continuation = nil
            return waiter
        }
        waiter?.resume(returning: newValue)
    }
}

struct MediaIOTransitionSchedule {
    let cancelCutoff: ContinuousClock.Instant
    let drainCutoff: ContinuousClock.Instant
    let finalDeadline: ContinuousClock.Instant

    init(start: ContinuousClock.Instant, total: Duration) {
        let clamped = total > .zero ? total : .zero
        let cancel = clamped / 2
        let verify = clamped / 5
        self.cancelCutoff = start.advanced(by: cancel)
        self.drainCutoff = start.advanced(by: cancel + verify)
        self.finalDeadline = start.advanced(by: clamped)
    }

    func remaining(until cutoff: ContinuousClock.Instant, now: ContinuousClock.Instant) -> Duration {
        let interval = now.duration(to: cutoff)
        return interval > .zero ? interval : .zero
    }
}

public final class MediaIOScannerLease: @unchecked Sendable {
    public let generation: UInt64

    private let arbiter: MediaIOArbiter
    private let lock = NSLock()
    private var finishTask: Task<Void, Never>?

    fileprivate init(generation: UInt64, arbiter: MediaIOArbiter) {
        self.generation = generation
        self.arbiter = arbiter
    }

    deinit {
        finish()
    }

    public func finish() {
        _ = taskForFinish()
    }

    public func finishAndWait() async {
        await taskForFinish().value
    }

    private func taskForFinish() -> Task<Void, Never> {
        lock.withLock {
            if let finishTask {
                return finishTask
            }
            let arbiter = self.arbiter
            let generation = self.generation
            let task = Task { [arbiter, generation] in
                await arbiter.finishScanner(generation: generation)
            }
            finishTask = task
            return task
        }
    }
}

public final class MediaIOPlaybackLease: @unchecked Sendable {
    private let id: UUID
    private let arbiter: MediaIOArbiter
    private let lock = NSLock()
    private var releaseTask: Task<Void, Never>?

    fileprivate init(id: UUID, arbiter: MediaIOArbiter) {
        self.id = id
        self.arbiter = arbiter
    }

    deinit {
        release()
    }

    public func release() {
        _ = taskForRelease()
    }

    public func releaseAndWait() async {
        await taskForRelease().value
    }

    private func taskForRelease() -> Task<Void, Never> {
        lock.withLock {
            if let releaseTask {
                return releaseTask
            }
            let arbiter = self.arbiter
            let id = self.id
            let task = Task { [arbiter, id] in
                await arbiter.releasePlayback(id: id)
            }
            releaseTask = task
            return task
        }
    }
}

public actor MediaIOArbiter {
    private struct ScannerAdmission {
        let generation: UInt64
        let resource: any MediaIOScannerResource
    }

    private enum BoundedStage: Sendable, Equatable {
        case completed
        case failed
        case timedOut
    }

    public let accountID: String
    private let deadline: any MediaIODrainDeadline
    private let drainTimeout: Duration
    private var nextGeneration: UInt64 = 0
    private var activeScanner: ScannerAdmission?
    private var playbackIDs: Set<UUID> = []
    private var playbackReservations = 0
    private var transitionInProgress = false
    private var transitionWaiters: [CheckedContinuation<Void, Never>] = []
    private var isShutDown = false
    private var shutdownDrainWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        accountID: String,
        deadline: any MediaIODrainDeadline = MediaIOOneSecondDeadline(),
        drainTimeout: Duration = .seconds(1)
    ) {
        self.accountID = accountID
        self.deadline = deadline
        self.drainTimeout = drainTimeout
    }

    public func acquireScanner(
        resource: any MediaIOScannerResource
    ) async throws -> MediaIOScannerLease {
        guard !isShutDown else { throw MediaTransportError.resourceBusy }
        guard playbackIDs.isEmpty, playbackReservations == 0, !transitionInProgress else {
            throw MediaTransportError.resourceBusy
        }
        nextGeneration &+= 1
        let generation = nextGeneration
        if let replaced = activeScanner {
            let drained = await runDrainTransition(replaced)
            if !drained {
                throw MediaTransportError.resourceBusy
            }
        }
        try Task.checkCancellation()
        guard !isShutDown, playbackIDs.isEmpty, playbackReservations == 0,
              activeScanner == nil, !transitionInProgress else {
            throw MediaTransportError.resourceBusy
        }
        activeScanner = ScannerAdmission(
            generation: generation,
            resource: resource
        )
        return MediaIOScannerLease(generation: generation, arbiter: self)
    }

    public func acquirePlayback() async throws -> MediaIOPlaybackLease {
        guard !isShutDown else { throw MediaTransportError.resourceBusy }
        playbackReservations += 1
        defer {
            playbackReservations -= 1
            resumeShutdownDrainIfComplete()
        }

        while true {
            try Task.checkCancellation()
            guard !isShutDown else { throw MediaTransportError.resourceBusy }
            if transitionInProgress {
                await awaitTransitionClear()
                continue
            }
            guard let scanner = activeScanner else {
                guard !isShutDown else { throw MediaTransportError.resourceBusy }
                let id = UUID()
                playbackIDs.insert(id)
                return MediaIOPlaybackLease(id: id, arbiter: self)
            }
            let drained = await runDrainTransition(scanner)
            if !drained {
                throw MediaTransportError.resourceBusy
            }
        }
    }

    public func permitsBackgroundWork() -> Bool {
        !isShutDown
            && playbackIDs.isEmpty
            && playbackReservations == 0
            && activeScanner == nil
            && !transitionInProgress
    }

    public func shutdownAndDrain() async {
        isShutDown = true
        while transitionInProgress {
            await awaitTransitionClear()
        }
        if let scanner = activeScanner {
            _ = await runDrainTransition(scanner)
        }
        // A reservation can still be inside `acquirePlayback` without holding a lease.
        // Shutdown must not release the arbiter until admission returns.
        while !playbackIDs.isEmpty || playbackReservations > 0 {
            await awaitShutdownDrain()
        }
    }

    private func awaitShutdownDrain() async {
        await withCheckedContinuation { continuation in
            shutdownDrainWaiters.append(continuation)
        }
    }

    private func resumeShutdownDrainIfComplete() {
        guard isShutDown, playbackIDs.isEmpty, playbackReservations == 0,
              !shutdownDrainWaiters.isEmpty else { return }
        let waiters = shutdownDrainWaiters
        shutdownDrainWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func runDrainTransition(_ scanner: ScannerAdmission) async -> Bool {
        transitionInProgress = true
        let closed = await stopAndDrain(scanner)
        if closed, activeScanner?.generation == scanner.generation {
            activeScanner = nil
        }
        endTransition()
        return closed
    }

    private func awaitTransitionClear() async {
        await withCheckedContinuation { continuation in
            transitionWaiters.append(continuation)
        }
    }

    private func endTransition() {
        transitionInProgress = false
        let waiters = transitionWaiters
        transitionWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func stopAndDrain(_ scanner: ScannerAdmission) async -> Bool {
        let resource = scanner.resource
        let clock = ContinuousClock()
        let schedule = MediaIOTransitionSchedule(start: clock.now, total: drainTimeout)

        let cancelReturned = await runBounded(
            timeout: schedule.remaining(until: schedule.cancelCutoff, now: clock.now),
            timedOutValue: false
        ) {
            await resource.cancel()
            return true
        }

        if cancelReturned {
            let drained = await deadline.waitForDrain(
                of: resource,
                timeout: schedule.remaining(until: schedule.drainCutoff, now: clock.now)
            )
            if drained { return true }
        }

        let closed = await runBounded(
            timeout: schedule.remaining(until: schedule.finalDeadline, now: clock.now),
            timedOutValue: BoundedStage.timedOut
        ) {
            do {
                try await resource.forceClose()
                return BoundedStage.completed
            } catch {
                return BoundedStage.failed
            }
        }
        return closed == .completed
    }

    private func runBounded<R: Sendable>(
        timeout: Duration,
        timedOutValue: R,
        operation: @escaping @Sendable () async -> R
    ) async -> R {
        guard timeout > .zero else { return timedOutValue }
        let latch = MediaIORaceLatch<R>()
        let operationTask = Task.detached { latch.resolve(await operation()) }
        let timerTask = Task.detached {
            do {
                try await ContinuousClock().sleep(for: timeout)
                latch.resolve(timedOutValue)
            } catch {
                latch.resolve(timedOutValue)
            }
        }
        let result = await latch.wait()
        timerTask.cancel()
        operationTask.cancel()
        return result
    }

    fileprivate func finishScanner(generation: UInt64) {
        guard activeScanner?.generation == generation else { return }
        activeScanner = nil
    }

    fileprivate func releasePlayback(id: UUID) {
        playbackIDs.remove(id)
        resumeShutdownDrainIfComplete()
    }

    func pendingPlaybackReservations() -> Int {
        playbackReservations
    }

    func isRetired() -> Bool {
        isShutDown
    }
}

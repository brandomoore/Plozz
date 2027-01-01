import Foundation

public final class LiveTVScheduledWork: @unchecked Sendable {
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var done = false

    fileprivate init(timer: DispatchSourceTimer) {
        self.timer = timer
    }

    public func cancel() {
        lock.lock()
        guard !done else {
            lock.unlock()
            return
        }
        done = true
        let timer = self.timer
        self.timer = nil
        lock.unlock()
        timer?.cancel()
    }

    fileprivate func fire(_ work: () -> Void) {
        lock.lock()
        guard !done else {
            lock.unlock()
            return
        }
        done = true
        let timer = self.timer
        self.timer = nil
        lock.unlock()
        timer?.cancel()
        work()
    }
}

public enum LiveTVTimer {
    public static func sleep(for duration: Duration) async throws {
        try Task.checkCancellation()
        guard duration > .zero else { return }
        let components = duration.components
        let secondsNanos = components.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        let attoNanos = components.attoseconds / 1_000_000_000
        let total: UInt64
        if secondsNanos.overflow {
            total = UInt64(Int.max)
        } else {
            let sum = secondsNanos.partialValue.addingReportingOverflow(attoNanos)
            total = sum.overflow ? UInt64(Int.max) : min(UInt64(max(0, sum.partialValue)), UInt64(Int.max))
        }
        try await sleep(nanoseconds: total)
    }

    public static func sleep(nanoseconds: UInt64) async throws {
        try Task.checkCancellation()
        guard nanoseconds > 0 else { return }

        final class State: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<Void, Error>?
            private var timer: DispatchSourceTimer?
            private var done = false

            func start(nanoseconds: UInt64, continuation: CheckedContinuation<Void, Error>) {
                lock.lock()
                if done {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
                self.timer = timer
                let clamped = Int(min(nanoseconds, UInt64(Int.max)))
                let leeway = DispatchTimeInterval.nanoseconds(min(clamped / 20, 10_000_000))
                timer.schedule(deadline: .now() + .nanoseconds(clamped), leeway: leeway)
                timer.setEventHandler { [weak self] in self?.finish(with: .success(())) }
                timer.resume()
                lock.unlock()
            }

            func cancel() {
                finish(with: .failure(CancellationError()))
            }

            private func finish(with result: Result<Void, Error>) {
                lock.lock()
                guard !done else {
                    lock.unlock()
                    return
                }
                done = true
                let continuation = self.continuation
                let timer = self.timer
                self.continuation = nil
                self.timer = nil
                lock.unlock()
                timer?.cancel()
                continuation?.resume(with: result)
            }
        }

        let state = State()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.start(nanoseconds: nanoseconds, continuation: continuation)
            }
        } onCancel: {
            state.cancel()
        }
    }

    @discardableResult
    public static func after(
        deadline: DispatchTime,
        on queue: DispatchQueue,
        perform: @escaping @Sendable () -> Void
    ) -> LiveTVScheduledWork {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let work = LiveTVScheduledWork(timer: timer)
        timer.schedule(deadline: deadline)
        timer.setEventHandler {
            work.fire(perform)
        }
        timer.resume()
        return work
    }

    private static let maximumDelaySeconds: TimeInterval = 86_400 * 365

    private static func clampedSeconds(_ seconds: TimeInterval) -> TimeInterval {
        seconds.isFinite ? min(max(0, seconds), maximumDelaySeconds) : 0
    }

    @discardableResult
    public static func after(
        seconds: TimeInterval,
        on queue: DispatchQueue,
        perform: @escaping @Sendable () -> Void
    ) -> LiveTVScheduledWork {
        after(deadline: .now() + clampedSeconds(seconds), on: queue, perform: perform)
    }

    @discardableResult
    @MainActor
    public static func afterMain(
        seconds: TimeInterval,
        perform: @escaping @MainActor () -> Void
    ) -> LiveTVScheduledWork {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let work = LiveTVScheduledWork(timer: timer)
        timer.schedule(deadline: .now() + clampedSeconds(seconds))
        timer.setEventHandler {
            work.fire {
                MainActor.assumeIsolated { perform() }
            }
        }
        timer.resume()
        return work
    }
}

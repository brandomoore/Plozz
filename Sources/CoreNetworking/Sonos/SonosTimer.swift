import Foundation

public enum SonosTimer {
    public static func sleep(for duration: Duration) async throws {
        try Task.checkCancellation()
        let components = duration.components
        let nanoseconds = Int64(components.seconds) * 1_000_000_000 + components.attoseconds / 1_000_000_000
        guard nanoseconds > 0 else { return }

        final class State: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<Void, Error>?
            private var timer: DispatchSourceTimer?
            private var done = false

            func start(nanoseconds: Int64, continuation: CheckedContinuation<Void, Error>) {
                lock.lock()
                if done {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                self.timer = timer
                let leeway = DispatchTimeInterval.nanoseconds(Int(min(nanoseconds / 10, 50_000_000)))
                timer.schedule(deadline: .now() + .nanoseconds(Int(min(nanoseconds, Int64(Int.max)))), leeway: leeway)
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
}

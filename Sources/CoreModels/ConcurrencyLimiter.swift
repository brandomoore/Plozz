import Foundation

public actor ConcurrencyLimiter {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private var available: Int
    private var waiters: [Waiter] = []

    var pendingWaiterCount: Int { waiters.count }

    public init(limit: Int) {
        self.available = max(1, limit)
    }

    private func acquire(cancellable: Bool = false) async -> Bool {
        if cancellable, Task.isCancelled { return false }
        if available > 0 {
            available -= 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation {
                (continuation: CheckedContinuation<Bool, Never>) in
                if cancellable, Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    waiters.append(
                        Waiter(id: id, continuation: continuation)
                    )
                }
            }
        } onCancel: {
            guard cancellable else { return }
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else {
            return
        }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(returning: false)
    }

    private func release() {
        if waiters.isEmpty {
            available += 1
        } else {
            waiters.removeFirst().continuation.resume(returning: true)
        }
    }

    public nonisolated func run<T: Sendable>(_ operation: @Sendable () async -> T) async -> T {
        _ = await acquire()
        let result = await operation()
        await release()
        return result
    }

    public nonisolated func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        _ = await acquire()
        do {
            let result = try await operation()
            await release()
            return result
        } catch {
            await release()
            throw error
        }
    }

    public nonisolated func runUnlessCancelled(
        _ operation: @Sendable () async -> Void
    ) async -> Bool {
        guard await acquire(cancellable: true) else { return false }
        await operation()
        await release()
        return true
    }

    public nonisolated func runUnlessCancelled<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        guard await acquire(cancellable: true) else { throw CancellationError() }
        do {
            try Task.checkCancellation()
            let result = try await operation()
            await release()
            return result
        } catch {
            await release()
            throw error
        }
    }
}

import Foundation

public actor EnrichmentScheduler {
    public static let shared = EnrichmentScheduler()

    private let maxConcurrent: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var generation: UInt64 = 0

    public init(maxConcurrent: Int = 2) {
        self.maxConcurrent = max(1, maxConcurrent)
    }

    public func bumpGeneration() -> UInt64 {
        generation &+= 1
        return generation
    }

    public func isCurrent(_ token: UInt64) -> Bool { token == generation }

    public func run<T: Sendable>(
        token: UInt64,
        _ operation: @Sendable () async -> T
    ) async -> T? {
        guard token == generation else { return nil }
        await acquire()
        defer { release() }
        guard token == generation else { return nil }
        return await operation()
    }

    private func acquire() async {
        if running < maxConcurrent {
            running += 1
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    private func release() {
        if waiters.isEmpty {
            running -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

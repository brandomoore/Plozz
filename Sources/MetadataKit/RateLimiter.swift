import Foundation

public actor RateLimiter {
    private let capacity: Double
    private let refillPerSecond: Double
    private var tokens: Double
    private var lastRefill: Date

    public init(requestsPerSecond: Double, burst: Int) {
        self.refillPerSecond = max(requestsPerSecond, 0.0001)
        self.capacity = Double(max(burst, 1))
        self.tokens = self.capacity
        self.lastRefill = Date()
    }

    public func acquire() async {
        while true {
            refill()
            if tokens >= 1 {
                tokens -= 1
                return
            }
            let wait = (1 - tokens) / refillPerSecond
            try? await Task.sleep(for: .seconds(wait))
            if Task.isCancelled { return }
        }
    }

    private func refill() {
        let now = Date()
        let elapsed = now.timeIntervalSince(lastRefill)
        if elapsed > 0 {
            tokens = min(capacity, tokens + elapsed * refillPerSecond)
            lastRefill = now
        }
    }
}

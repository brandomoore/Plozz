import Foundation
import CoreModels

public actor ProviderCircuitBreaker {
    public struct Policy: Sendable, Equatable {
        public var failureThreshold: Int
        public var transientCooldown: TimeInterval
        public var authCooldown: TimeInterval
        public var rateCooldownFallback: TimeInterval

        public init(
            failureThreshold: Int = 3,
            transientCooldown: TimeInterval = 60,
            authCooldown: TimeInterval = 300,
            rateCooldownFallback: TimeInterval = 60
        ) {
            self.failureThreshold = max(1, failureThreshold)
            self.transientCooldown = transientCooldown
            self.authCooldown = authCooldown
            self.rateCooldownFallback = rateCooldownFallback
        }
    }

    private let policy: Policy
    private let now: @Sendable () -> Date
    private var openUntil: Date?
    private var openReason: ProviderFailureKind?
    private var consecutiveTransient = 0
    private var probeInFlight = false

    public init(policy: Policy = Policy(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.policy = policy
        self.now = now
    }

    /// Calling allow consumes the only half-open probe slot until record reports the outcome.
    public func allow() -> Bool {
        guard let until = openUntil else { return true } // closed
        if now() < until { return false }                // still cooling down
        if probeInFlight { return false }                // a probe is already out
        probeInFlight = true                             // admit exactly one probe
        return true
    }

    public var isTripped: Bool {
        guard let until = openUntil else { return false }
        return now() < until
    }

    public var trippedReason: ProviderFailureKind? { isTripped ? openReason : nil }

    public var trippedState: (isTripped: Bool, reason: ProviderFailureKind?) {
        let tripped = isTripped
        return (tripped, tripped ? openReason : nil)
    }

    @discardableResult
    public func record(_ health: ProviderHealth) -> Bool {
        probeInFlight = false
        guard !Task.isCancelled else { return false }
        switch health {
        case .ok, .empty:
            let wasOpen = openUntil != nil
            consecutiveTransient = 0
            openUntil = nil
            openReason = nil
            return wasOpen
        case .failure(let kind):
            switch kind {
            case .transient:
                consecutiveTransient += 1
                if consecutiveTransient >= policy.failureThreshold {
                    trip(kind, cooldown: policy.transientCooldown)
                }
            case .unauthorized:
                trip(kind, cooldown: policy.authCooldown)
            case .rateLimited(let retryAfter):
                trip(kind, cooldown: max(0, retryAfter ?? policy.rateCooldownFallback))
            }
            return false
        }
    }

    public func reset() {
        openUntil = nil
        openReason = nil
        consecutiveTransient = 0
        probeInFlight = false
    }

    private func trip(_ reason: ProviderFailureKind, cooldown: TimeInterval) {
        openUntil = now().addingTimeInterval(cooldown)
        openReason = reason
    }
}

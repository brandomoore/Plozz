import Foundation

struct ShareBacklogFairnessPolicy: Sendable {
    struct Candidate: Sendable, Equatable {
        var accountKey: String
        var isPreferred: Bool
        var enqueuedAt: ContinuousClock.Instant
    }

    let preferredBurst: Int

    let agePromotion: Duration

    init(preferredBurst: Int, agePromotion: Duration) {
        self.preferredBurst = max(1, preferredBurst)
        self.agePromotion = agePromotion
    }

    func order(
        candidates: [Candidate],
        consecutivePreferredAdmissions: Int,
        now: ContinuousClock.Instant
    ) -> [String] {
        let preferred = candidates.filter(\.isPreferred)
        let nonPreferred = candidates.filter { !$0.isPreferred }

        let aged = nonPreferred
            .filter { $0.enqueuedAt.duration(to: now) >= agePromotion }
            .sorted { $0.enqueuedAt < $1.enqueuedAt }

        var front: [Candidate] = aged
        if front.isEmpty,
           consecutivePreferredAdmissions >= preferredBurst,
           let oldestNonPreferred = nonPreferred.min(by: { $0.enqueuedAt < $1.enqueuedAt }) {
            front = [oldestNonPreferred]
        }

        let placed = Set(front.map(\.accountKey))
        let remainder = preferred.filter { !placed.contains($0.accountKey) }
            + nonPreferred.filter { !placed.contains($0.accountKey) }
        return (front + remainder).map(\.accountKey)
    }
}

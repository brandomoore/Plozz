import CoreModels
import Foundation

/// Optimistic history is scoped to exact server targets, never a title match.
package struct HomePendingHistory: Sendable {
    private let newest: [String: WatchMutation]

    package init(_ pending: [WatchMutation]) {
        newest = pending.reduce(into: [:]) { result, mutation in
            for target in mutation.effectiveOptimisticTargets {
                let key = target.accountID + "\u{1}" + target.itemID
                if let prior = result[key], prior.capturedAt >= mutation.capturedAt { continue }
                result[key] = mutation
            }
        }
    }

    package static func keys(of item: MediaItem) -> Set<String> {
        if item.usesPlaybackOriginForHistory, let account = item.sourceAccountID {
            return [account + "\u{1}" + item.id]
        }
        var keys = Set(item.sources.map { $0.accountID + "\u{1}" + $0.itemID })
        if let account = item.sourceAccountID { keys.insert(account + "\u{1}" + item.id) }
        return keys
    }

    package func current(for item: MediaItem) -> WatchMutation? {
        guard !newest.isEmpty else { return nil }
        let best = Self.keys(of: item).compactMap { newest[$0] }.max { $0.capturedAt < $1.capturedAt }
        guard let best, best.capturedAt >= (item.lastPlayedAt ?? .distantPast)
                || (best.clearResume && best.playbackObservation.includes(item)) else { return nil }
        return best
    }

    package func dismisses(_ item: MediaItem) -> Bool {
        guard let intent = current(for: item) else { return false }
        return intent.clearResume && intent.played == nil
    }

    package func resume(_ item: MediaItem) -> MediaItem? {
        guard let m = current(for: item) else { return item }
        if m.played == true || m.clearResume || m.resumePosition == 0 { return nil }
        guard let resume = m.resumePosition, resume > 0,
              !ContinueWatchingPolicy.preservesSuggestion(item, afterResume: resume) else { return item }
        var updated = item
        updated.lastPlayedAt = m.capturedAt
        updated.resumePosition = resume
        let targetKeys = Set(m.targets.map { $0.accountID + "\u{1}" + $0.itemID })
        updated.sources = updated.sources.map { ref in
            guard targetKeys.contains(ref.accountID + "\u{1}" + ref.itemID) else { return ref }
            var r = ref
            if (r.lastPlayedAt ?? .distantPast) < m.capturedAt { r.lastPlayedAt = m.capturedAt }
            r.resumePosition = resume
            return r
        }
        return updated
    }
}

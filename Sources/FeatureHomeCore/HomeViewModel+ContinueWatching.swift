import Foundation
import CoreModels
import CoreNetworking

extension HomeViewModel {
    /// Allow only seconds of feed lag after delivery; queued writes cover offline plays.
    public nonisolated static func reconcileContinueWatching(
        _ items: [MediaItem],
        pending: [WatchMutation],
        appliedRecency: [String: AppliedResumeRecord] = [:],
        carryForward: [MediaItem] = [],
        serverConfirmed: Set<String> = [],
        now: Date = Date(),
        clampFreshness: TimeInterval = 30 * 60,
        carryForwardWindow: TimeInterval = 20
    ) -> [MediaItem] {
        guard !pending.isEmpty || !appliedRecency.isEmpty else {
            return items.filter(ContinueWatchingPolicy.admits)
        }

        let history = PendingHistory(pending)

        let candidates = items + carriedForward(
            carryForward,
            fetched: items,
            pending: pending,
            appliedRecency: appliedRecency,
            serverConfirmed: serverConfirmed,
            now: now,
            window: carryForwardWindow
        )
        var overlaid: [MediaItem] = []
        overlaid.reserveCapacity(candidates.count)
        for rawItem in candidates {
            // Plex can stamp a delayed resume at delivery. Correct that inflation
            // before comparing pending watches to the server's recency.
            let item = appliedRecency.isEmpty
                ? rawItem
                : clampInflatedRecency(rawItem, appliedRecency: appliedRecency, now: now, clampFreshness: clampFreshness)
            if let updated = history.resume(item) { overlaid.append(updated) }
        }
        return HomeAggregator.sortedByRecency(overlaid.filter(ContinueWatchingPolicy.admits))
    }

    typealias PendingHistory = HomePendingHistory

    private nonisolated static func carriedForward(
        _ candidates: [MediaItem],
        fetched: [MediaItem],
        pending: [WatchMutation],
        appliedRecency: [String: AppliedResumeRecord],
        serverConfirmed: Set<String>,
        now: Date,
        window: TimeInterval
    ) -> [MediaItem] {
        guard !candidates.isEmpty else { return [] }
        func scopeKey(_ accountID: String, _ itemID: String) -> String { accountID + "\u{1}" + itemID }

        var present = Set<String>()
        for item in fetched {
            for source in item.sources { present.insert(scopeKey(source.accountID, source.itemID)) }
            if let account = item.sourceAccountID { present.insert(scopeKey(account, item.id)) }
        }
        var queued = Set<String>()
        for mutation in pending where (mutation.resumePosition ?? 0) > 0 && mutation.played != true {
            for target in mutation.targets { queued.insert(scopeKey(target.accountID, target.itemID)) }
        }
        var recentlyWritten = Set<String>()
        for (key, record) in appliedRecency where now.timeIntervalSince(record.appliedAt) <= window {
            guard let separator = key.firstIndex(of: ":") else { continue }
            recentlyWritten.insert(
                scopeKey(String(key[key.startIndex..<separator]), String(key[key.index(after: separator)...]))
            )
        }

        var carried: [MediaItem] = []
        for candidate in candidates {
            guard (candidate.resumePosition ?? 0) > 0 else { continue }
            let keys = PendingHistory.keys(of: candidate)
            guard !keys.isDisjoint(with: queued) || !keys.isDisjoint(with: recentlyWritten) else { continue }
            guard keys.isDisjoint(with: present) else { continue }
            guard keys.isDisjoint(with: serverConfirmed) else { continue }
            var prediction = candidate
            prediction.isServerWatchHistoryMember = false
            carried.append(prediction)
        }
        if !carried.isEmpty {
            ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.carryForwardLine(
                titles: carried.map(\.title)
            ))
        }
        return carried
    }

    public nonisolated static func unmatchedPendingTargets(
        in items: [MediaItem],
        pending: [WatchMutation]
    ) -> [String] {
        guard !pending.isEmpty else { return [] }
        func key(_ accountID: String, _ itemID: String) -> String { accountID + "\u{1}" + itemID }
        var present = Set<String>()
        for item in items {
            for source in item.sources { present.insert(key(source.accountID, source.itemID)) }
            if let account = item.sourceAccountID { present.insert(key(account, item.id)) }
        }
        var unmatched: [String] = []
        var seen = Set<String>()
        for mutation in pending where (mutation.resumePosition ?? 0) > 0 && mutation.played != true {
            for target in mutation.targets {
                let target_key = key(target.accountID, target.itemID)
                guard !present.contains(target_key), seen.insert(target_key).inserted else { continue }
                unmatched.append("\(target.accountID):\(target.itemID)")
            }
        }
        return unmatched
    }

    nonisolated private static func clampInflatedRecency(
        _ item: MediaItem,
        appliedRecency: [String: AppliedResumeRecord],
        now: Date,
        clampFreshness: TimeInterval
    ) -> MediaItem {
        func recordKey(_ accountID: String, _ itemID: String) -> String { accountID + ":" + itemID }
        func freshCapture(_ accountID: String, _ itemID: String) -> Date? {
            guard let record = appliedRecency[recordKey(accountID, itemID)],
                  now.timeIntervalSince(record.appliedAt) <= clampFreshness else { return nil }
            return record.capturedAt
        }

        var updated = item
        if !updated.sources.isEmpty, !item.usesPlaybackOriginForHistory {
            var didClamp = false
            updated.sources = updated.sources.map { ref in
                guard let capturedAt = freshCapture(ref.accountID, ref.itemID),
                      let reported = ref.lastPlayedAt, reported > capturedAt else { return ref }
                didClamp = true
                var r = ref
                r.lastPlayedAt = capturedAt
                return r
            }
            guard didClamp else { return item }
            if let folded = MediaItemMerger.unifiedWatchState(from: updated.sources).lastPlayedAt,
               folded < (updated.lastPlayedAt ?? .distantFuture) {
                updated.lastPlayedAt = folded
            }
            return updated
        }
        if let account = item.sourceAccountID,
           let capturedAt = freshCapture(account, item.id),
           let reported = item.lastPlayedAt, reported > capturedAt {
            updated.lastPlayedAt = capturedAt
        }
        return updated
    }
}

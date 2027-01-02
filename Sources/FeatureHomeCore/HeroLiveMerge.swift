import CoreModels
import Foundation

public enum HeroLiveMerge {
    public static let retentionGrace = 3

    /// A single slide or disabled auto-advance can keep a slot pinned indefinitely, so
    /// deferrals must be bounded.
    public static let pinnedDeferralLimit = 2

    public struct Outcome: Equatable, Sendable {
        public var items: [MediaItem]
        public var admitted: [String]
        public var retired: [String]
        public var misses: [String: Int]

        public init(
            items: [MediaItem],
            admitted: [String] = [],
            retired: [String] = [],
            misses: [String: Int] = [:]
        ) {
            self.items = items
            self.admitted = admitted
            self.retired = retired
            self.misses = misses
        }

        public var changedIdentitySet: Bool {
            !admitted.isEmpty || !retired.isEmpty
        }
    }

    public static func replaceLaunchSnapshot(
        showing: [MediaItem],
        fresh: [MediaItem],
        limit: Int,
        pinnedItemIDs: Set<String> = [],
        freshIsAuthoritative: Bool = false
    ) -> Outcome {
        guard limit > 0 else { return Outcome(items: []) }
        guard !fresh.isEmpty else {
            return freshIsAuthoritative
                ? Outcome(items: [])
                : Outcome(items: Array(showing.prefix(limit)))
        }
        var ordered = fresh
        if !pinnedItemIDs.isEmpty {
            let freshTokens = fresh.map { HeroDedupe.tokens(for: $0) }
            var claimed = [Bool](repeating: false, count: fresh.count)
            var kept: [MediaItem] = []
            var keptTokens: [Set<String>] = []

            for item in showing where pinnedItemIDs.contains(item.id) || pinnedItemIDs.contains(item.stablePresentationID) {
                let tokens = HeroDedupe.tokens(for: item)
                guard !keptTokens.contains(where: { !$0.isDisjoint(with: tokens) }) else { continue }
                if let match = fresh.indices.first(where: { !claimed[$0] && !freshTokens[$0].isDisjoint(with: tokens) }) {
                    claimed[match] = true
                    kept.append(fresh[match])
                    keptTokens.append(freshTokens[match])
                } else {
                    kept.append(item)
                    keptTokens.append(tokens)
                }
            }

            if !kept.isEmpty {
                var remaining: [MediaItem] = []
                for idx in fresh.indices where !claimed[idx] {
                    guard !keptTokens.contains(where: { !$0.isDisjoint(with: freshTokens[idx]) }) else { continue }
                    remaining.append(fresh[idx])
                }
                ordered = kept + remaining
            } else if let pinned = pinnedItemIDs.first(where: { id in
                ordered.contains { $0.id == id || $0.stablePresentationID == id }
            }), let index = ordered.firstIndex(where: {
                $0.id == pinned || $0.stablePresentationID == pinned
            }) {
                ordered.insert(ordered.remove(at: index), at: 0)
            }
        }
        let admitted = Array(ordered.prefix(limit))
        return Outcome(items: admitted, admitted: admitted.map(\.id))
    }

    /// Preserve request status only after verifying that both sets belong to the same profile
    /// and Seerr request context.
    public static func merge(
        showing: [MediaItem],
        fresh: [MediaItem],
        limit: Int,
        pinnedItemIDs: Set<String> = [],
        misses: [String: Int] = [:],
        freshIsAuthoritative: Bool = false,
        preservesPinnedItems: Bool = false,
        preservesLineup: Bool = false,
        preservesRequestStatus: Bool = false,
        sourceEligibility: HeroSourceEligibility = .unrestricted
    ) -> Outcome {
        let fresh = preservesRequestStatus
            ? HeroDiscoveryStatus.retainingRequestStatus(
                in: fresh, from: showing, sameRequestContext: true
            ) : fresh
        let eligibleShowing = sourceEligibility.filtering(showing)
        if preservesLineup, !eligibleShowing.isEmpty, limit > 0 {
            let candidates = sourceEligibility.filtering(fresh).map {
                (item: $0, tokens: HeroDedupe.tokens(for: $0))
            }
            let retained = eligibleShowing.prefix(limit).map { item in
                let tokens = HeroDedupe.tokens(for: item)
                guard let match = candidates.first(where: {
                    !tokens.isDisjoint(with: $0.tokens)
                }) else { return item }
                return refreshed(item, from: match.item, isPinned: true)
            }
            return Outcome(
                items: retained,
                retired: showing.filter { !sourceEligibility.allows($0) }.map(\.id)
            )
        }
        var outcome = mergeEligible(
            showing: eligibleShowing,
            fresh: sourceEligibility.filtering(fresh),
            limit: limit,
            pinnedItemIDs: pinnedItemIDs,
            misses: misses,
            freshIsAuthoritative: freshIsAuthoritative,
            preservesPinnedItems: preservesPinnedItems
        )
        let ineligibleIDs = showing.filter { !sourceEligibility.allows($0) }.map(\.id)
        outcome.retired = ineligibleIDs + outcome.retired
        for id in ineligibleIDs { outcome.misses[id] = nil }
        return outcome
    }

    private static func mergeEligible(
        showing: [MediaItem],
        fresh: [MediaItem],
        limit: Int,
        pinnedItemIDs: Set<String>,
        misses: [String: Int],
        freshIsAuthoritative: Bool,
        preservesPinnedItems: Bool
    ) -> Outcome {
        guard limit > 0 else { return Outcome(items: []) }
        guard !showing.isEmpty else {
            let admitted = Array(fresh.prefix(limit))
            return Outcome(items: admitted, admitted: admitted.map(\.id))
        }
        guard !fresh.isEmpty else {
            guard freshIsAuthoritative else {
                return Outcome(items: Array(showing.prefix(limit)), misses: misses)
            }
            return Outcome(items: [], retired: showing.map(\.id))
        }

        let deferralCeiling = retentionGrace + pinnedDeferralLimit
        let effectivePinned = pinnedItemIDs.filter {
            preservesPinnedItems || (misses[$0] ?? 0) < deferralCeiling
        }

        let freshTokens = fresh.map { HeroDedupe.tokens(for: $0) }
        var claimed = [Bool](repeating: false, count: fresh.count)

        var merged: [MediaItem] = []
        merged.reserveCapacity(max(showing.count, limit))
        var nextMisses: [String: Int] = [:]
        var stalestFirst: [Int] = []
        var retired: [String] = []
        var placed: [Set<String>] = []
        for item in showing {
            let tokens = HeroDedupe.tokens(for: item)
            if let duplicate = placed.firstIndex(where: { !$0.isDisjoint(with: tokens) }) {
                guard effectivePinned.contains(item.id) else {
                    retired.append(item.id)
                    continue
                }
                // Two pinned copies can be the endpoints of an iOS swipe. Removing
                // either before the swipe finishes strands the transition.
                guard !effectivePinned.contains(merged[duplicate].id) else {
                    nextMisses[item.id] = (misses[item.id] ?? 0) + 1
                    placed.append(tokens)
                    merged.append(item)
                    continue
                }
                retired.append(merged[duplicate].id)
                nextMisses[merged[duplicate].id] = nil
                merged.remove(at: duplicate)
                placed.remove(at: duplicate)
                stalestFirst = stalestFirst.compactMap {
                    $0 == duplicate ? nil : ($0 > duplicate ? $0 - 1 : $0)
                }
            }
            let match = fresh.indices.first {
                !claimed[$0] && !freshTokens[$0].isDisjoint(with: tokens)
            }
            if let match {
                claimed[match] = true
                let isPinned = effectivePinned.contains(item.id)
                let upgraded = refreshed(item, from: fresh[match], isPinned: isPinned)
                if upgraded.stablePresentationID != fresh[match].stablePresentationID {
                    nextMisses[item.id] = (misses[item.id] ?? 0) + 1
                }
                placed.append(HeroDedupe.tokens(for: upgraded))
                merged.append(upgraded)
                continue
            }
            let missCount = (misses[item.id] ?? 0) + 1
            let ceiling = pinnedItemIDs.contains(item.id)
                ? deferralCeiling
                : retentionGrace
            guard missCount < ceiling
                    || (preservesPinnedItems && pinnedItemIDs.contains(item.id)) else {
                retired.append(item.id)
                continue
            }
            nextMisses[item.id] = missCount
            placed.append(tokens)
            stalestFirst.append(merged.count)
            merged.append(item)
        }

        let arrivals = fresh.indices.filter { !claimed[$0] }.map { fresh[$0] }
        var admitted: [String] = []
        var pending = arrivals[...]

        while let arrival = pending.first, merged.count < limit {
            merged.append(arrival)
            admitted.append(arrival.id)
            pending = pending.dropFirst()
        }

        for slot in stalestFirst where !pending.isEmpty {
            guard slot < limit else { continue }
            guard !effectivePinned.contains(merged[slot].id) else { continue }
            guard let arrival = pending.first else { break }
            retired.append(merged[slot].id)
            nextMisses[merged[slot].id] = nil
            merged[slot] = arrival
            admitted.append(arrival.id)
            pending = pending.dropFirst()
        }

        if merged.count > limit {
            for dropped in merged.dropFirst(limit) {
                retired.append(dropped.id)
                nextMisses[dropped.id] = nil
            }
            merged = Array(merged.prefix(limit))
        }
        return Outcome(
            items: merged,
            admitted: admitted,
            retired: retired,
            misses: nextMisses
        )
    }

    private static func refreshed(
        _ showing: MediaItem,
        from fresh: MediaItem,
        isPinned: Bool
    ) -> MediaItem {
        guard fresh.stablePresentationID == showing.stablePresentationID || !isPinned else {
            var kept = showing
            var verifiedRouting = false
            if !fresh.discoverySources.isEmpty || !showing.discoverySources.isEmpty {
                if fresh.locallyValidatedPlayableSource,
                   let retained = fresh.sources.first(where: {
                       $0.accountID == showing.sourceAccountID && $0.itemID == showing.id
                   }) {
                    kept.sources = fresh.sources
                    kept = kept.selectingSource(retained)
                    verifiedRouting = true
                } else if fresh.locallyValidatedPlayableSource,
                          isExternalPresentation(showing),
                          HeroDiscoveryIdentityVerification.matches(showing, fresh),
                          let upgraded = adoptingVerifiedDiscoverySources(showing, from: fresh) {
                    kept = upgraded
                    verifiedRouting = true
                } else {
                    kept = kept.removingDiscoveryOwnership()
                    kept.availability = fresh.availability ?? .unknown
                    kept.downloadProgress = fresh.downloadProgress
                    kept.hasRequestDownloadActivity = fresh.hasRequestDownloadActivity
                }
            }
            kept.fillingMissingPresentation(from: fresh)
            if verifiedRouting {
                kept.availability = nil
                kept.downloadProgress = nil
                kept.hasRequestDownloadActivity = nil
            }
            return kept
        }
        var upgraded = fresh
        upgraded.fillingMissingPresentation(from: showing)
        return upgraded
    }

    private static func isExternalPresentation(_ item: MediaItem) -> Bool {
        guard item.sourceAccountID == nil, item.kind == .movie || item.kind == .series else { return false }
        // Revocation clears routing fields but leaves the library ID, so missing routes
        // alone cannot identify a catalog-only slide.
        let namespaces = HeroDiscoverySource.allCases.map(\.rawValue) + ["discovery", "seer"]
        return namespaces.contains { item.id.hasPrefix("\($0):\(item.kind.rawValue):") }
    }

    private static func adoptingVerifiedDiscoverySources(
        _ showing: MediaItem,
        from fresh: MediaItem
    ) -> MediaItem? {
        var seen = Set<String>()
        let verified = fresh.sources.compactMap { source -> MediaSourceRef? in
            guard !source.accountID.isEmpty, !source.itemID.isEmpty,
                  source.itemID != showing.id else { return nil }
            let isFreshSelf = source.accountID == fresh.sourceAccountID && source.itemID == fresh.id
            let kindMatches = source.kind == showing.kind || (source.kind == nil && isFreshSelf)
            guard kindMatches, seen.insert(source.id).inserted else { return nil }
            var verified = source
            if verified.kind == nil { verified.kind = fresh.kind }
            return verified
        }
        guard !verified.isEmpty else { return nil }
        var kept = showing.removingDiscoveryOwnership()
        kept.sources = verified
        kept.locallyValidatedPlayableSource = true
        kept.providerIDs = fresh.providerIDs
        kept.runtime = fresh.runtime ?? kept.runtime
        var accounts = Set<String>()
        kept.additionalSourceAccountIDs = verified.map(\.accountID).filter { accounts.insert($0).inserted }
        let state = MediaItemMerger.unifiedWatchState(from: verified)
        kept.resumePosition = state.resumePosition
        kept.playedPercentage = state.playedPercentage
        kept.unwatchedEpisodeCount = state.unwatchedEpisodeCount
        kept.isPlayed = state.isPlayed
        kept.lastPlayedAt = state.lastPlayedAt
        kept.hasBeenPlayed = fresh.hasBeenPlayed || verified.contains { $0.hasBeenPlayed || $0.isPlayed }
        kept.isFavorite = fresh.isFavorite || verified.contains(where: \.isFavorite)
        kept.availability = nil
        return kept
    }
}

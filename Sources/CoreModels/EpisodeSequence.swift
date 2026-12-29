import Foundation

/// UI-independent helpers for moving between episodes — used both
/// for auto-advancing when one finishes and for jumping forward/back mid-playback.
public enum EpisodeSequence {
    public static func isPlaybackCandidate(_ item: MediaItem) -> Bool {
        item.kind == .episode && !item.isUpcomingUnaired && !item.isMetadataOnlyEpisode
    }

    /// Generic folder listings can include future episodes as ordinary files.
    /// Ask for the same season roster as detail before queuing a handoff.
    public static func playbackNeighbors(
        of current: MediaItem, from provider: any MediaProvider
    ) async throws -> (previous: MediaItem?, next: MediaItem?) {
        guard current.kind == .episode, let seasonID = current.seasonID else { return (nil, nil) }
        let listing = try await EpisodeChildListing.fetch(
            from: provider, containerID: seasonID, seriesID: current.seriesID
        )
        let pair = neighbors(of: current, in: listing.items)
        guard let accountID = current.sourceAccountID else { return pair }
        return (pair.previous?.taggingSource(accountID), pair.next?.taggingSource(accountID))
    }

    /// The previous and next episode relative to `current` within `pool`, in true
    /// broadcast order. `pool` may arrive in any order and may mix seasons: it is
    /// sorted by `(seasonNumber, episodeNumber)` with stable id fallbacks so a
    /// season finale rolls into the next season's premiere. Non-episode entries
    /// and the current item's duplicates are ignored. Returns `(nil, nil)` when
    /// `current` isn't found.
    public static func neighbors(
        of current: MediaItem,
        in pool: [MediaItem]
    ) -> (previous: MediaItem?, next: MediaItem?) {
        let ordered = sorted(pool.filter(isPlaybackCandidate))
        guard let index = ordered.firstIndex(where: { $0.id == current.id }) else {
            return (nil, nil)
        }
        let previous = index > 0 ? ordered[index - 1] : nil
        let next = index < ordered.count - 1 ? ordered[index + 1] : nil
        return (previous, next)
    }

    /// `pool` sorted into broadcast order: by season, then episode, then a stable
    /// fallback on id so equal/unknown ordinals stay deterministic. Episodes
    /// missing ordinals sort after numbered ones rather than being dropped.
    public static func sorted(_ pool: [MediaItem]) -> [MediaItem] {
        pool.sorted { lhs, rhs in
            let ls = lhs.seasonNumber ?? Int.max, rs = rhs.seasonNumber ?? Int.max
            if ls != rs { return ls < rs }
            let le = lhs.episodeNumber ?? Int.max, re = rhs.episodeNumber ?? Int.max
            if le != re { return le < re }
            return lhs.id < rhs.id
        }
    }
}

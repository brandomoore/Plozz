import Foundation

public enum EpisodeSequence {
    public static func isPlaybackCandidate(_ item: MediaItem) -> Bool {
        item.kind == .episode && !item.isUpcomingUnaired && !item.isMetadataOnlyEpisode
    }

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

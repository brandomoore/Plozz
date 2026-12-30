import Foundation
import CoreModels

public enum SeriesResume {
    public static func isInProgress(_ item: MediaItem) -> Bool {
        guard !item.isPlayed else { return false }
        if let percentage = item.playedPercentage, percentage > 0, percentage < 1 {
            return true
        }
        if let resume = item.resumePosition, resume > 0 {
            return true
        }
        switch item.kind {
        case .season, .series: return item.hasBeenPlayed
        default: return false
        }
    }

    public static func nextUp(in items: [MediaItem]) -> MediaItem? {
        // Jellyfin and Plex season counts miss partially watched episodes. Last-played time
        // can be the only sign that a viewer has started a later season.
        let unfinished = items.filter { !$0.isPlayed }
        if let recent = mostRecentlyPlayed(in: unfinished) {
            return recent
        }

        let inProgress = items.filter(isInProgress)
        if !inProgress.isEmpty {
            return mostRecentlyPlayed(in: inProgress) ?? inProgress.first
        }

        if let latest = mostRecentlyPlayed(in: items.filter(\.isPlayed)),
           let index = items.firstIndex(where: { $0.id == latest.id }),
           let following = items[items.index(after: index)...].first(where: { !$0.isPlayed }) {
            return following
        }

        if let unwatched = items.first(where: { !$0.isPlayed }) {
            return unwatched
        }
        return items.last
    }

    private static func mostRecentlyPlayed(in items: [MediaItem]) -> MediaItem? {
        items
            .compactMap { item in item.lastPlayedAt.map { (item: item, played: $0) } }
            .max { $0.played < $1.played }?
            .item
    }

    public static func hasStarted(seasons: [MediaItem], episodes: [MediaItem]) -> Bool {
        let pool = seasons.isEmpty ? episodes : seasons
        return pool.contains { $0.isPlayed || isInProgress($0) }
    }

    public static func isFinished(seasons: [MediaItem], episodes: [MediaItem]) -> Bool {
        guard !episodes.contains(where: isInProgress) else { return false }
        let pool = seasons.isEmpty ? episodes : seasons
        guard !pool.isEmpty else { return false }
        return pool.allSatisfy(\.isPlayed)
    }

    public static func restingHero(
        series: MediaItem,
        seasons: [MediaItem],
        episodes: [MediaItem]
    ) -> MediaItem {
        // During a rewatch every season can still report played. Check for a partial
        // episode before trusting season aggregates.
        let resuming = episodes.filter(isInProgress)
        if !resuming.isEmpty {
            return mostRecentlyPlayed(in: resuming) ?? resuming[0]
        }
        guard hasStarted(seasons: seasons, episodes: episodes),
              !isFinished(seasons: seasons, episodes: episodes)
        else { return series }
        return nextUp(in: episodes) ?? series
    }

    public static func restartSeason(in seasons: [MediaItem]) -> MediaItem? {
        seasons.first { ($0.seasonNumber ?? 1) > 0 } ?? seasons.first
    }

    public static func openingSeasonID(
        seasons: [MediaItem],
        episodes: [MediaItem],
        selectedSeasonID: String?,
        preserveSelection: Bool,
        initialSeasonID: String?,
        initialEpisode: MediaItem?,
        resumeEpisode: MediaItem?
    ) -> String? {
        func known(_ id: String?) -> String? {
            id.flatMap { id in seasons.contains { $0.id == id } ? id : nil }
        }
        func season(for episode: MediaItem?) -> String? {
            known(episode?.seasonID)
                ?? episode?.seasonNumber.flatMap { number in
                    seasons.first { $0.seasonNumber == number }?.id
                }
        }
        if preserveSelection, let selected = known(selectedSeasonID) { return selected }
        if let explicit = known(initialSeasonID) ?? season(for: initialEpisode) { return explicit }
        if let resume = season(for: resumeEpisode) { return resume }
        if let selected = known(selectedSeasonID) { return selected }
        if isFinished(seasons: seasons, episodes: episodes) {
            return restartSeason(in: seasons)?.id
        }
        return nextUp(in: seasons)?.id
    }
}

import Foundation
import CoreModels
import HeroKit
import HomeBrowseKit

public typealias SeriesResume = HeroKit.SeriesResume

public struct SeasonEpisodeRef: Equatable, Sendable {
    public let season: Int
    public let episode: Int
    public init(season: Int, episode: Int) {
        self.season = season
        self.episode = episode
    }
}

extension SeriesEpisodeEntry {
    public static func waitsForResume(
        isResolving: Bool, hasResumeSeed: Bool, hasExplicitSelection: Bool
    ) -> Bool {
        isResolving && !hasResumeSeed && !hasExplicitSelection
    }

    public static func openingSeed(
        for series: MediaItem,
        initialEpisode: MediaItem?,
        initialSeasonID: String?,
        resumeEpisode: MediaItem?
    ) -> MediaItem? {
        let requested = initialEpisode ?? (initialSeasonID == nil ? resumeEpisode : nil)
        return playableSeed(requested, for: series)
    }

    public static func resolvedOpeningEpisode(
        initialEpisode: MediaItem?,
        initialSeasonID: String?,
        resumeEpisode: MediaItem?,
        in episodes: [MediaItem]
    ) -> MediaItem? {
        let requested = initialEpisode ?? (initialSeasonID == nil ? resumeEpisode : nil)
        guard let loaded = episode(matching: requested, in: episodes) else { return nil }
        let resolved = DetailPlaybackSelection.applyingResumeItem(resumeEpisode, to: loaded)
        // A completion can reach this page before the server updates its resume target.
        // Only an explicit episode selection should keep the completed episode.
        if initialEpisode == nil, resolved.isPlayed { return nil }
        return resolved
    }

    public static func playableSeed(_ episode: MediaItem?, for series: MediaItem) -> MediaItem? {
        guard let episode,
              episode.kind == .episode,
              episode.locallyValidatedPlayableSource,
              episode.seriesID == series.id,
              episode.sourceAccountID == series.sourceAccountID else { return nil }
        return episode
    }

    public static func seasonID(
        initialEpisode: MediaItem?,
        initialSeasonID: String?,
        seasons: [MediaItem]
    ) -> String? {
        if let id = initialEpisode?.seasonID,
           seasons.contains(where: { $0.id == id }) {
            return id
        }
        if let number = initialEpisode?.seasonNumber,
           let season = seasons.first(where: { $0.seasonNumber == number }) {
            return season.id
        }
        if let initialSeasonID,
           seasons.contains(where: { $0.id == initialSeasonID }) {
            return initialSeasonID
        }
        return seasons.first?.id
    }

    public static func episode(
        matching initialEpisode: MediaItem?,
        in episodes: [MediaItem]
    ) -> MediaItem? {
        guard let initialEpisode else { return nil }
        if let exact = episodes.first(where: {
            $0.sourceAccountID == initialEpisode.sourceAccountID && $0.id == initialEpisode.id
        }) {
            return exact
        }
        if let season = initialEpisode.seasonNumber,
           let episode = initialEpisode.episodeNumber {
            if let exact = SeriesHeroNumbering.episode(
                matching: SeasonEpisodeRef(season: season, episode: episode),
                in: episodes
            ) {
                return exact
            }
            // Some providers omit season numbers on child rows. Matching by episode
            // number alone is safe only within the selected season.
            return episodes.first {
                $0.episodeNumber == episode
                    && ($0.seasonNumber == nil || $0.seasonNumber == season)
            }
        }
        if let episode = initialEpisode.episodeNumber {
            return episodes.first { $0.episodeNumber == episode }
        }
        return nil
    }
}

public enum SeriesHeroNumbering {
    public static func numberedHero(
        _ hero: MediaItem,
        seasons: [MediaItem],
        loadedEpisodesBySeason: [String: [MediaItem]],
        selectedSeasonID: String?,
        selectedSeasonPool: [MediaItem]
    ) -> MediaItem {
        guard hero.kind == .episode else { return hero }
        var copy = hero
        var owningSeasonID = copy.seasonID

        if copy.seasonNumber == nil || copy.episodeNumber == nil || owningSeasonID == nil {
            for (seasonID, episodes) in loadedEpisodesBySeason {
                guard let index = episodes.firstIndex(where: { $0.id == hero.id }) else { continue }
                let match = episodes[index]
                if copy.seasonNumber == nil { copy.seasonNumber = match.seasonNumber }
                if copy.episodeNumber == nil { copy.episodeNumber = match.episodeNumber ?? (index + 1) }
                if owningSeasonID == nil { owningSeasonID = seasonID }
                break
            }
        }

        if copy.seasonNumber == nil {
            let seasonID = owningSeasonID ?? selectedSeasonID
            if let number = seasons.first(where: { $0.id == seasonID })?.seasonNumber {
                copy.seasonNumber = number
            }
        }

        if copy.episodeNumber == nil {
            let pool = (owningSeasonID ?? selectedSeasonID)
                .flatMap { loadedEpisodesBySeason[$0] } ?? selectedSeasonPool
            if let index = pool.firstIndex(where: { $0.id == hero.id }) {
                copy.episodeNumber = index + 1
            }
        }

        return copy
    }

    public static func episode(
        matching target: SeasonEpisodeRef,
        in pool: [MediaItem]
    ) -> MediaItem? {
        pool.first {
            $0.seasonNumber == target.season && $0.episodeNumber == target.episode
        }
    }
}

public enum PlaybackTimecode {
    public static func string(from seconds: TimeInterval) -> String {
        let clamped = seconds.isFinite ? max(0, seconds) : 0
        let total = Int(clamped.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

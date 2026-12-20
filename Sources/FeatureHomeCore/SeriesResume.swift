import Foundation
import CoreModels
import HeroKit
import MetadataKit

public typealias SeriesResume = HeroKit.SeriesResume

/// A season+episode ordinal pair, used to re-locate "the same episode" on a
/// different server (where per-server ids differ) — e.g. preserving the fronted
/// episode across an in-place cross-server switch.
public struct SeasonEpisodeRef: Equatable, Sendable {
    public let season: Int
    public let episode: Int
    public init(season: Int, episode: Int) {
        self.season = season
        self.episode = episode
    }
}

/// Resolves an episode-context entry against the active server's season/episode
/// objects. Provider ids differ across servers, but S/E ordinals remain stable.
public enum SeriesEpisodeEntry {
    /// A parent-page seed must never relabel episode/season prose or scores as
    /// series metadata. Keep only known parent artwork and source-scoped prose.
    public static func seriesSeed(
        from child: MediaItem, seriesID: String, sourceAccountID: String?
    ) -> MediaItem {
        var series = MediaItem(
            id: seriesID, title: child.parentTitle ?? "", kind: .series,
            sourceAccountID: sourceAccountID
        )
        if child.kind == .season { series.seasonID = child.id }
        if child.seriesID == seriesID, child.sourceAccountID == sourceAccountID {
            series.providerIDs = MetadataQuery.parentSeriesIDs(in: child.providerIDs)
        }
        if let synopsis = child.seriesSynopsis,
           synopsis.matches(child), synopsis.seriesID == seriesID,
           synopsis.sourceAccountID == sourceAccountID {
            series.overview = synopsis.overview
            series.taglines = synopsis.tagline.map { [$0] } ?? []
        }
        series.posterURL = child.libraryArtworkURL(child.seriesPosterURL)
        series.backdropURL = child.libraryArtworkURL(child.fallbackArtworkURL)
        series.logoURL = child.libraryArtworkURL(child.logoURL)
        series.artworkSelections = [
            ArtworkSelection(placement: .detailBackdrop, references: child.seriesArtworkReferences()),
            ArtworkSelection(
                placement: .logo, references: child.libraryArtworkReferences(child.artworkReferences(for: .logo))
            )
        ]
        series.artworkSourceAccountIDsByURL = child.artworkSourceAccountIDsByURL
        series.artworkMetadataSourcesByURL = child.artworkMetadataSourcesByURL
        series.allowsTitleBasedMetadataMatching = child.allowsTitleBasedMetadataMatching
            && !series.title.isEmpty
        return series
    }

    /// A loading-slot focus is not a choice of the provisional cached season.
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

    /// The entry snapshot selects an episode; it must not restore old watch state
    /// over the loaded copy. Only the live, mutation-updated resume item may supply
    /// progress that sparse episode metadata omits.
    public static func resolvedOpeningEpisode(
        initialEpisode: MediaItem?,
        initialSeasonID: String?,
        resumeEpisode: MediaItem?,
        in episodes: [MediaItem]
    ) -> MediaItem? {
        let requested = initialEpisode ?? (initialSeasonID == nil ? resumeEpisode : nil)
        guard let loaded = episode(matching: requested, in: episodes) else { return nil }
        let resolved = DetailPlaybackSelection.applyingResumeItem(resumeEpisode, to: loaded)
        // A completion can reach the open page before the server replaces its
        // resume pointer. Only an explicit episode entry should keep that target.
        if initialEpisode == nil, resolved.isPlayed { return nil }
        return resolved
    }

    /// Only a real episode on the currently selected source can seed Play before
    /// the season loads. An ordinal match alone cannot authorize a playback id.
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
            // `episodes` is already the selected season's scoped child list.
            // Some providers omit seasonNumber on those rows, so E-number is the
            // correct fallback here and cannot accidentally cross seasons.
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

/// Pure, UI-independent derivation of the `S{n} · E{m}` numbering a TV-show hero
/// must always show when an *episode* is fronted. Some list/search/seed episodes
/// arrive missing their `seasonNumber`/`episodeNumber` (they know only their own
/// id), so the badge would silently disappear. This fills the gap from the best
/// available source, in priority order, and never invents a wrong number.
public enum SeriesHeroNumbering {
    /// Returns `hero` with its `seasonNumber`/`episodeNumber` filled in as
    /// robustly as possible so `MediaItem.subtitle` emits the `S · E` badge.
    ///
    /// Non-episode heroes (the series or a season) are returned unchanged.
    /// Derivation order for each missing field:
    ///   1. the hero's own value (kept when present);
    ///   2. its richer **loaded counterpart**, matched by id across every loaded
    ///      season — the authoritative numbers the rail itself shows;
    ///   3. `seasonNumber` from the owning/selected **season** item;
    ///   4. `episodeNumber` from the episode's **position** within its season's
    ///      loaded episode list (a correct ordinal fallback).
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

        // 2) Adopt the richer loaded counterpart's numbers (matched by id), and
        //    learn which season it actually sits in.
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

        // 3) seasonNumber from the owning (or selected) season item.
        if copy.seasonNumber == nil {
            let seasonID = owningSeasonID ?? selectedSeasonID
            if let number = seasons.first(where: { $0.id == seasonID })?.seasonNumber {
                copy.seasonNumber = number
            }
        }

        // 4) episodeNumber from the episode's position in its season's pool.
        if copy.episodeNumber == nil {
            let pool = (owningSeasonID ?? selectedSeasonID)
                .flatMap { loadedEpisodesBySeason[$0] } ?? selectedSeasonPool
            if let index = pool.firstIndex(where: { $0.id == hero.id }) {
                copy.episodeNumber = index + 1
            }
        }

        return copy
    }

    /// Finds the episode in `pool` matching a `SeasonEpisodeRef`, used to re-front
    /// "the same episode" after an in-place cross-server switch (per-server ids
    /// differ, so we match by season+episode NUMBER). Returns `nil` when absent.
    public static func episode(
        matching target: SeasonEpisodeRef,
        in pool: [MediaItem]
    ) -> MediaItem? {
        pool.first {
            $0.seasonNumber == target.season && $0.episodeNumber == target.episode
        }
    }
}

/// Formats playback positions/durations as a compact timecode.
public enum PlaybackTimecode {
    /// Renders `seconds` as `m:ss` (under an hour) or `h:mm:ss` (an hour or
    /// more). Negative or non-finite inputs clamp to `0:00`.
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

import CoreModels

/// Resolves a hero container on its owning provider. The caller validates live
/// rows in its viewer and library context before they can influence selection.
public enum HeroEpisodeResolver {
    public enum SeasonSearch: Sendable {
        /// Find progress even when a provider omits it from the season summaries.
        case all
        /// Prefer the current season when summaries establish progress.
        case current
        /// The detail hero restarts completed shows rather than offering the finale.
        case detail
    }

    public static func resolve(
        for item: MediaItem,
        provider: any MediaProvider,
        search: SeasonSearch = .all,
        isolation: isolated (any Actor)? = #isolation,
        validate: ([MediaItem], MediaItem) throws -> [MediaItem] = { rows, _ in rows }
    ) async throws -> MediaItem? {
        guard item.kind.needsPlaybackTargetResolution else { return nil }
        func children(_ rows: [MediaItem], of parent: MediaItem) throws -> [MediaItem] {
            try validate(rows, parent).filter { row in
                if let owner = item.sourceAccountID, let source = row.sourceAccountID, source != owner { return false }
                guard !row.id.isEmpty, row.id != item.id, row.id != parent.id else { return false }
                return row.kind != .episode || (row.id != row.seriesID && row.id != row.seasonID)
            }
        }

        try Task.checkCancellation()
        let rows: [MediaItem]
        if item.kind == .season, let seriesID = item.seriesID, !seriesID.isEmpty {
            rows = try await provider.episodes(inSeason: item.id, ofSeries: seriesID)
        } else {
            rows = try await provider.children(of: item.id)
        }
        try Task.checkCancellation()
        let entries = try children(rows, of: item)
        let loose = entries.filter { $0.kind == .episode }
        if item.kind == .season || !loose.isEmpty {
            return nextEpisode(in: loose, search: search)
        }

        var seasons = entries.filter { $0.kind == .season }.sorted {
            ($0.seasonNumber ?? .max) < ($1.seasonNumber ?? .max)
        }
        let hasProgress = SeriesResume.hasStarted(seasons: seasons, episodes: [])
        if search == .detail || (search == .current && hasProgress) {
            let restart = !hasProgress
                || (search == .detail && SeriesResume.isFinished(seasons: seasons, episodes: []))
            let current = restart ? SeriesResume.restartSeason(in: seasons) : SeriesResume.nextUp(in: seasons)
            guard let current else { return nil }
            seasons = [current]
        }

        var firstUnwatched: MediaItem?
        var lastEpisode: MediaItem?
        for season in seasons {
            try Task.checkCancellation()
            let rows: [MediaItem]
            do {
                rows = try await provider.episodes(inSeason: season.id, ofSeries: item.id)
            } catch {
                try Task.checkCancellation()
                guard search == .all || (search == .current && !hasProgress), !(error is CancellationError) else { throw error }
                if let failure = error as? AppError, failure.interruptsAccountReads || failure.deniesLibraryAccess {
                    throw failure
                }
                continue
            }
            try Task.checkCancellation()
            let episodes = try children(rows, of: season).filter { $0.kind == .episode }
            guard !episodes.isEmpty else { continue }
            if search == .detail { return nextEpisode(in: episodes, search: search) }
            if let resume = episodes.first(where: SeriesResume.isInProgress) { return resume }
            if firstUnwatched == nil { firstUnwatched = episodes.first { !$0.isPlayed } }
            lastEpisode = episodes.last
        }
        return firstUnwatched ?? lastEpisode
    }

    private static func nextEpisode(in episodes: [MediaItem], search: SeasonSearch) -> MediaItem? {
        if search == .detail, SeriesResume.isFinished(seasons: [], episodes: episodes) { return episodes.first }
        return SeriesResume.nextUp(in: episodes)
    }
}

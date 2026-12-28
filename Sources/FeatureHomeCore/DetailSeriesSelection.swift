import Foundation
import CoreModels
import Observation

/// Resolution state for a series (or unredirected season) detail page's resting
/// Play target, driving the hero Play button, technical badges, playback
/// pre-warming, and watched actions independently of whether the lazy episode
/// browser has scrolled into view.
public enum SeriesPlayResolution: Equatable, Sendable {
    /// Opening target is not yet authoritatively resolved.
    case pending
    /// Resolved to a playable library episode for the active source.
    case resolved(MediaItem)
    /// Authoritatively resolved with no playable episode (genuinely empty).
    case empty
    /// The opening season/container fetch failed; not authoritative emptiness.
    case failed(seasonID: String)

    public var target: MediaItem? {
        if case let .resolved(item) = self { return item }
        return nil
    }

    public var isPending: Bool {
        if case .pending = self { return true }
        return false
    }

    public var failedSeasonID: String? {
        if case let .failed(seasonID) = self { return seasonID }
        return nil
    }
}

/// Page-scoped series selection authority owned by ``ItemDetailViewModel``.
///
/// Kept as a dedicated `@Observable` object (referenced `@ObservationIgnored`
/// from `ItemDetailViewModel`) so the hero observes only narrow selection
/// changes instead of every episode-cache mutation or unrelated view-model
/// property.
@MainActor
@Observable
public final class DetailSeriesSelection {
    public internal(set) var playResolution: SeriesPlayResolution = .pending
    public internal(set) var selectedSeasonID: String?
    public internal(set) var railTargetID: String?
    public internal(set) var hasExplicitSeasonSelection = false

    public var playTarget: MediaItem? { playResolution.target }

    @ObservationIgnored internal var isConfigured = false
    @ObservationIgnored internal var initialSeasonID: String?
    @ObservationIgnored internal var initialEpisode: MediaItem?
    @ObservationIgnored internal var initialSourceGeneration: UInt64?
    @ObservationIgnored internal var resolvedSeasonID: String?
    @ObservationIgnored internal var boundSourceGeneration: UInt64 = 0
    @ObservationIgnored internal var pendingSwitchTargetSE: (season: Int, episode: Int)?
    @ObservationIgnored internal var activeLoadTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored internal var activeLoadTokens: [String: UUID] = [:]
    @ObservationIgnored internal var retriedFailedSeasonKey: String?

    public init() {}

    internal func update(
        playResolution: SeriesPlayResolution,
        railTargetID: String?
    ) {
        if self.playResolution != playResolution {
            self.playResolution = playResolution
        }
        if self.railTargetID != railTargetID {
            self.railTargetID = railTargetID
        }
    }

    internal func updatePlayResolution(_ resolution: SeriesPlayResolution) {
        if playResolution != resolution {
            playResolution = resolution
        }
    }

    internal func updateRailTargetID(_ id: String?) {
        if railTargetID != id {
            railTargetID = id
        }
    }

    internal func updateSelectedSeasonID(_ seasonID: String?) {
        if selectedSeasonID != seasonID {
            selectedSeasonID = seasonID
        }
    }

    internal func cancelLoadTask() {
        for task in activeLoadTasks.values {
            task.cancel()
        }
        activeLoadTasks.removeAll()
        activeLoadTokens.removeAll()
    }

    internal func cancelLoadTask(for seasonID: String) {
        activeLoadTasks.removeValue(forKey: seasonID)?.cancel()
        activeLoadTokens.removeValue(forKey: seasonID)
    }

    internal func rebindSameSourceGeneration(_ generation: UInt64) {
        cancelLoadTask()
        let previous = boundSourceGeneration
        boundSourceGeneration = generation
        if initialSourceGeneration == previous {
            initialSourceGeneration = generation
        }
        retriedFailedSeasonKey = nil
    }

    internal func resetForSourceGeneration(_ generation: UInt64) {
        cancelLoadTask()
        boundSourceGeneration = generation
        resolvedSeasonID = nil
        retriedFailedSeasonKey = nil
        if hasExplicitSeasonSelection {
            hasExplicitSeasonSelection = false
        }
        updateSelectedSeasonID(nil)
        update(playResolution: .pending, railTargetID: nil)
    }

    /// Resolves the resting playable episode from an authoritative list of
    /// library episodes for `series` (or an unredirected standalone `.season`).
    public static func resolveTarget(
        in episodes: [MediaItem],
        series: MediaItem,
        seasons: [MediaItem],
        initialEpisode: MediaItem?,
        initialSeasonID: String?,
        resumeEpisode: MediaItem?
    ) -> MediaItem? {
        let playable = episodes.filter { isPlayableEpisode($0, in: series) }
        guard !playable.isEmpty else { return nil }
        if let loaded = SeriesEpisodeEntry.resolvedOpeningEpisode(
            initialEpisode: initialEpisode,
            initialSeasonID: initialSeasonID,
            resumeEpisode: resumeEpisode,
            in: playable
        ) {
            return loaded
        }
        let episodeStarted = playable.contains { $0.isPlayed || SeriesResume.isInProgress($0) }
        let seasonFinished = !playable.contains(where: SeriesResume.isInProgress)
            && playable.allSatisfy(\.isPlayed)
        let hasResumePoint = playable.contains(where: SeriesResume.isInProgress)
            || ((SeriesResume.hasStarted(seasons: seasons, episodes: playable) || episodeStarted)
                && !SeriesResume.isFinished(seasons: seasons, episodes: playable)
                && !(seasons.count <= 1 && seasonFinished))
        return hasResumePoint
            ? SeriesResume.nextUp(in: playable)
            : playable.first
    }

    /// Resolves an episode matching a preserved `(season, episode)` ordinal
    /// after an in-place cross-server source switch.
    internal static func resolveSwitchedTarget(
        season: Int,
        episode: Int,
        in episodes: [MediaItem],
        series: MediaItem,
        seasons: [MediaItem]
    ) -> MediaItem? {
        let playable = episodes.filter { isPlayableEpisode($0, in: series) }
        guard !playable.isEmpty else { return nil }
        let matchingSeason = seasons.isEmpty
            ? playable.filter { $0.seasonNumber == season }
            : playable
        let pool = matchingSeason.isEmpty ? playable : matchingSeason
        if let exact = pool.first(where: { $0.episodeNumber == episode }) {
            return exact
        }
        if episode >= 1, episode <= pool.count {
            return pool[episode - 1]
        }
        return SeriesResume.nextUp(in: pool) ?? pool.first
    }

    internal static func isPlayableEpisode(_ episode: MediaItem, in container: MediaItem) -> Bool {
        if container.kind == .season {
            return episode.kind == .episode
                && episode.scheduledAirDate == nil
                && episode.locallyValidatedPlayableSource
                && (container.sourceAccountID == nil || episode.sourceAccountID == container.sourceAccountID)
                && (episode.seasonID == nil || episode.seasonID == container.id)
                && (container.seriesID == nil || episode.seriesID == nil || episode.seriesID == container.seriesID)
        }
        return SeasonEpisodeList.isLibraryEpisode(episode, of: container)
    }
}

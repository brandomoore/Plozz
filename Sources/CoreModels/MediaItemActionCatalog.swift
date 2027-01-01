import Foundation

public struct MediaItemActionContext: Sendable, Equatable {
    public var orderedSiblings: [MediaItem]

    public var precedingContainerIDs: [String]
    public var isWatchHistoryRow: Bool
    /// Season actions require the complete live roster, not a cached preview.
    public var seasonEpisodes: [MediaItem] = []

    public init(orderedSiblings: [MediaItem] = [], precedingContainerIDs: [String] = [], isWatchHistoryRow: Bool = false) {
        self.orderedSiblings = orderedSiblings
        self.precedingContainerIDs = precedingContainerIDs
        self.isWatchHistoryRow = isWatchHistoryRow
    }

    public static let none = MediaItemActionContext()
}

public enum MediaItemActionCatalog {
    @MainActor package static func supportsTrackerOnlyAction(
        _ action: MediaItemAction, item: MediaItem, history: TrackerWatchHistory? = nil,
        context: MediaItemActionContext = .none
    ) -> Bool {
        switch action {
        case .markUnwatched: return history?.unwatchAction(for: item, seasonEpisodes: context.seasonEpisodes) != nil
        case .removeFromContinueWatching: return history?.canDismiss(item) == true
        case .markWatched, .markWatchedUpToHere:
            guard !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer, !item.isUpcomingUnaired,
                  !item.isMetadataOnlyEpisode else { return false }
            if action == .markWatchedUpToHere { return item.kind == .episode && item.seriesID != nil }
            return [.movie, .episode, .series].contains(item.kind) || (item.kind == .season && item.seriesID != nil)
        default:
            return true
        }
    }

    /// Season flags can misrepresent episode progress. Check both watch actions without
    /// assuming the tracker supports deletion.
    public static func seasonWatchActions(
        for item: MediaItem,
        availableActions: (MediaItem) -> [MediaItemAction]
    ) -> [MediaItemAction] {
        guard item.kind == .season else { return [] }
        var season = item
        return [MediaItemAction.markWatched, .markUnwatched].filter { action in
            season.isPlayed = action == .markUnwatched
            return availableActions(season).contains(action)
        }
    }

    /// A nil downloadState means downloads are unavailable; .some(nil) means supported but not
    /// downloaded. A nil isDropped disables show dropping.
    public static func actions(
        for item: MediaItem,
        supportsWatchState: Bool,
        supportsWatchlist: Bool = false,
        isWatchlisted: Bool? = nil,
        supportsMetadataRefresh: Bool = false,
        downloadState: MediaItemDownloadState?? = nil,
        isDropped: Bool? = nil,
        trackerHistory: TrackerWatchHistory? = nil,
        context: MediaItemActionContext = .none
    ) -> [MediaItemAction] {
        var actions: [MediaItemAction] = []

        if supportsWatchState, isWatchStateEligible(item) {
            if [.movie, .episode, .video].contains(item.kind), (item.resumePosition ?? 0) > 0 {
                actions.append(contentsOf: [.markWatched, .markUnwatched])
            } else {
                actions.append(item.isPlayed ? .markUnwatched : .markWatched)
            }

            if item.kind == .episode, hasUnwatchedUpToHere(item, in: context) {
                actions.append(.markWatchedUpToHere)
            }
        }

        if let watchlistAction = watchlistAction(
            for: item, supportsWatchlist: supportsWatchlist, isWatchlisted: isWatchlisted
        ) {
            actions.append(watchlistAction)
        }

        if canGoToSeason(item, in: context) {
            actions.append(.goToSeason)
        }

        if canGoToMovie(item, in: context) {
            actions.append(.goToMovie)
        }

        if canGoToEpisode(item, in: context) {
            actions.append(.goToEpisode)
        }
        if item.kind != .folder, let containerID = item.fileBrowserContainerID,
           !containerID.isEmpty {
            actions.append(.browseFiles)
        }

        if supportsMetadataRefresh, isWatchStateEligible(item) {
            actions.append(.refreshMetadata)
        }

        if let downloadState, isDownloadEligible(item) {
            switch downloadState {
            case nil:
                actions.append(.startDownload)
            case .inFlight:
                actions.append(.pauseDownload)
            case .interrupted:
                actions.append(.resumeDownload)
            case .downloaded:
                actions.append(.removeDownload)
            }
        }

        // Next Up can include an unplayed episode with no resume point. It must still be
        // dismissible from the history row.
        if supportsWatchState, [.movie, .episode, .video].contains(item.kind),
           context.isWatchHistoryRow || (item.resumePosition ?? 0) > 0 {
            actions.append(.removeFromContinueWatching)
        }

        if let dropAction = dropAction(for: item, isDropped: isDropped, trackerHistory: trackerHistory, context: context) {
            actions.append(dropAction)
        }

        return actions
    }

    public static func dropAction(
        for item: MediaItem, isDropped: Bool?, trackerHistory: TrackerWatchHistory? = nil,
        context: MediaItemActionContext = .none
    ) -> MediaItemAction? {
        guard let isDropped else { return nil }
        let show = DroppedShowIdentity.show(for: item)
        guard !show.isEmpty else { return nil }
        if isDropped { return .undropShow }
        guard !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer else { return nil }
        if item.hasViewingProgress { return .dropShow }
        if item.kind == .episode, context.isWatchHistoryRow, item.lastPlayedAt != nil { return .dropShow }
        if let trackerHistory, trackerHistory.enabled {
            let series = ContinueWatchingOrigin.anchor(item)
            if series.kind == .series, trackerHistory.episodeProgress(for: series) != nil { return .dropShow }
        }
        func started(_ episode: MediaItem) -> Bool {
            episode.kind == .episode && !episode.isExtra && !episode.isTrailer && !episode.isYouTubeTrailer
                && episode.hasViewingProgress
                && DroppedShowIdentity.sameShow(show, DroppedShowIdentity.show(for: episode))
        }
        return context.orderedSiblings.contains(where: started) || context.seasonEpisodes.contains(where: started) ? .dropShow : nil
    }

    public static func watchlistAction(
        for item: MediaItem, supportsWatchlist: Bool, isWatchlisted: Bool? = nil
    ) -> MediaItemAction? {
        guard isWatchlistEligible(item) else { return nil }
        if let isWatchlisted {
            return isWatchlisted ? .removeFromWatchlist : .addToWatchlist
        }
        guard supportsWatchlist else { return nil }
        return item.isFavorite ? .removeFromWatchlist : .addToWatchlist
    }

    private static func isDownloadEligible(_ item: MediaItem) -> Bool {
        !item.opensExternalSource && (item.kind == .movie || item.kind == .episode)
    }

    private static func canGoToEpisode(_ item: MediaItem, in context: MediaItemActionContext) -> Bool {
        item.kind == .episode
    }

    private static func canGoToSeason(_ item: MediaItem, in context: MediaItemActionContext) -> Bool {
        item.kind == .episode && item.seasonID != nil && context.orderedSiblings.isEmpty
    }

    private static func canGoToMovie(_ item: MediaItem, in context: MediaItemActionContext) -> Bool {
        item.kind == .movie && context.orderedSiblings.isEmpty
    }

    public static func siblingsToMarkUpToHere(_ item: MediaItem, in siblings: [MediaItem]) -> [MediaItem] {
        guard let index = siblings.firstIndex(where: { $0.id == item.id }) else { return [] }
        return siblings[...index].filter { !$0.isPlayed }
    }

    private static func isWatchStateEligible(_ item: MediaItem) -> Bool {
        switch item.kind {
        case .movie, .episode, .video, .season, .series: return true
        case .mixedLibrary, .folder, .collection, .playlist, .unknown: return false
        }
    }

    private static func isWatchlistEligible(_ item: MediaItem) -> Bool {
        switch item.kind {
        case .movie, .series: return true
        case .video, .episode, .season, .mixedLibrary, .folder, .collection, .playlist, .unknown:
            return false
        }
    }

    private static func hasUnwatchedUpToHere(_ item: MediaItem, in context: MediaItemActionContext) -> Bool {
        if !context.precedingContainerIDs.isEmpty { return true }
        // Only count unwatched siblings strictly before the target. Otherwise Mark Watched
        // already covers the entire change.
        guard let index = context.orderedSiblings.firstIndex(where: { $0.id == item.id }) else {
            return false
        }
        return context.orderedSiblings[..<index].contains { !$0.isPlayed }
    }
}

extension MediaItem {
    package var hasViewingProgress: Bool {
        isPlayed || hasBeenPlayed || (resumePosition ?? 0) > 0 || (playedPercentage ?? 0) > 0
    }
}

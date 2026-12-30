import Foundation

/// Extra, screen-supplied context that lets the context menu offer list-aware
/// actions. Most screens supply nothing (`.none`); a series/season episode list
/// supplies the ordering so "mark watched up to here" knows what "up to here"
/// means.
public struct MediaItemActionContext: Sendable, Equatable {
    /// The items in the same list as the target, in display order — a season's
    /// episodes, sorted by episode number. Empty where the surrounding screen
    /// doesn't know an ordering (e.g. a Home rail of unrelated items).
    public var orderedSiblings: [MediaItem]

    /// Container ids (earlier seasons) that "mark watched up to here" should mark
    /// fully watched in addition to the preceding `orderedSiblings`. Lets the
    /// action span seasons: marking up to S2E3 also clears all of season 1.
    public var precedingContainerIDs: [String]
    public var isWatchHistoryRow: Bool
    /// Complete live roster for a season menu, never a cached preview.
    public var seasonEpisodes: [MediaItem] = []

    public init(orderedSiblings: [MediaItem] = [], precedingContainerIDs: [String] = [], isWatchHistoryRow: Bool = false) {
        self.orderedSiblings = orderedSiblings
        self.precedingContainerIDs = precedingContainerIDs
        self.isWatchHistoryRow = isWatchHistoryRow
    }

    /// No surrounding-list context — the default for standalone cards.
    public static let none = MediaItemActionContext()
}

/// Pure, UI-independent rules for which `MediaItemAction`s an item offers and
/// which siblings a bulk action touches. Kept free of SwiftUI and providers so
/// it is fully unit-testable on Linux/CI.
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

    /// Season containers do not reliably report aggregate watch state. Ask
    /// about both states without synthesizing an unsupported tracker deletion.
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

    /// The ordered actions to show for `item`.
    ///
    /// - Parameters:
    ///   - item: the focused item the menu is for.
    ///   - supportsWatchState: whether the item's provider can mutate watched
    ///     state (i.e. conforms to `WatchStateProviding`). When `false` no
    ///     watched-state actions are offered.
    ///   - supportsWatchlist: whether the item's provider conforms to
    ///     `WatchlistProviding`. When `true` an add/remove-watchlist action is
    ///     offered for watchlist-eligible items (the item's `isFavorite` flag
    ///     decides add vs remove).
    ///   - supportsMetadataRefresh: whether the item's provider conforms to
    ///     `MetadataRefreshing`. When `true` a "Refresh Metadata" action is
    ///     offered for refreshable items.
    ///   - context: any surrounding-list context (see `MediaItemActionContext`).
    ///   - downloadState: the item's current offline-download state, or `nil` on
    ///     a surface with no download capability (tvOS today). `.some(nil)` means
    ///     downloads ARE available and this item has none yet.
    ///   - isDropped: whether the item's show is dropped, or `nil` where the
    ///     surface can't drop shows.
    public static func actions(
        for item: MediaItem,
        supportsWatchState: Bool,
        supportsWatchlist: Bool = false,
        isWatchlisted: Bool? = nil,
        supportsMetadataRefresh: Bool = false,
        downloadState: MediaItemDownloadState?? = nil,
        isDropped: Bool? = nil,
        context: MediaItemActionContext = .none
    ) -> [MediaItemAction] {
        var actions: [MediaItemAction] = []

        // Watched-state actions: only when the provider can mutate them and the
        // item is a kind that carries a watched state.
        if supportsWatchState, isWatchStateEligible(item) {
            if [.movie, .episode, .video].contains(item.kind), (item.resumePosition ?? 0) > 0 {
                actions.append(contentsOf: [.markWatched, .markUnwatched])
            } else {
                actions.append(item.isPlayed ? .markUnwatched : .markWatched)
            }

            // "Up to here" only makes sense for an episode whose position in its
            // list is known and where something up to that point is still
            // unwatched.
            if item.kind == .episode, hasUnwatchedUpToHere(item, in: context) {
                actions.append(.markWatchedUpToHere)
            }
        }

        // Watchlist action: a single toggle whose direction follows the item's
        // current favourite/watchlist state. Offered for the same content kinds
        // that carry a watched state (movies, episodes, series, …) — not folders.
        if let watchlistAction = watchlistAction(
            for: item, supportsWatchlist: supportsWatchlist, isWatchlisted: isWatchlisted
        ) {
            actions.append(watchlistAction)
        }

        // Navigation actions: independent of watched-state capability.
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

        // Refresh Metadata: a server-side maintenance task, offered last for any
        // refreshable content item when the provider supports it.
        if supportsMetadataRefresh, isWatchStateEligible(item) {
            actions.append(.refreshMetadata)
        }

        // Download actions: only on a surface that has the capability, and only
        // for a kind that is individually downloadable (a series/folder has no
        // single file to fetch).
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

        // Last, and set apart by the menu with Drop Show: these change what the
        // viewer sees on Home rather than acting on the title in front of them,
        // and they are not ones to hit by accident while reaching for
        // "Mark as Watched".
        //
        // A Next Up suggestion belongs to the row without ever having been played.
        // Elsewhere, keep the action for titles with an actual resume point.
        if supportsWatchState, [.movie, .episode, .video].contains(item.kind),
           context.isWatchHistoryRow || (item.resumePosition ?? 0) > 0 {
            actions.append(.removeFromContinueWatching)
        }

        if let dropAction = dropAction(for: item, isDropped: isDropped) {
            actions.append(dropAction)
        }

        return actions
    }

    /// Drop Show for anything that belongs to a show: the series, a season or an
    /// episode. `isDropped` is `nil` where the surface can't drop shows.
    public static func dropAction(for item: MediaItem, isDropped: Bool?) -> MediaItemAction? {
        guard let isDropped, !DroppedShowIdentity.show(for: item).isEmpty else { return nil }
        return isDropped ? .undropShow : .dropShow
    }

    /// The bookmark control and full menu share eligibility and membership rules.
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

    /// Downloadable kinds: a single playable file. A series or folder resolves to
    /// many files, so it has no one download to start, pause or remove.
    private static func isDownloadEligible(_ item: MediaItem) -> Bool {
        !item.opensExternalSource && (item.kind == .movie || item.kind == .episode)
    }

    /// Whether "Episode Info" applies: any episode, wherever it is shown.
    ///
    /// Unlike the other navigation actions this is offered *inside* its own list
    /// too. The series page shows one episode at a time — whatever Play would run
    /// — and episode cards stay deliberately sparse, so the rail is exactly where
    /// someone needs to inspect a different episode's file before playing it.
    private static func canGoToEpisode(_ item: MediaItem, in context: MediaItemActionContext) -> Bool {
        item.kind == .episode
    }

    /// Whether "Go to Season" applies: an episode that knows its season id and is
    /// shown *outside* its season's own list (so it isn't redundant). We treat an
    /// empty `orderedSiblings` as "not already on the season page" — Continue
    /// Watching, Recently Added, Search and Top Shelf deep links all qualify.
    private static func canGoToSeason(_ item: MediaItem, in context: MediaItemActionContext) -> Bool {
        item.kind == .episode && item.seasonID != nil && context.orderedSiblings.isEmpty
    }

    /// Whether "Go to Movie" applies: a movie shown *outside* its own detail page
    /// (Continue Watching, Recently Added, Search), where tapping may play it
    /// immediately. As with `canGoToSeason`, an empty `orderedSiblings` marks
    /// "not already inside a list that the action would be redundant for".
    private static func canGoToMovie(_ item: MediaItem, in context: MediaItemActionContext) -> Bool {
        item.kind == .movie && context.orderedSiblings.isEmpty
    }

    /// The siblings "mark watched up to here" should mark watched: every sibling
    /// up to and including `item` in display order that isn't already watched.
    /// Empty when `item` isn't found in `siblings`.
    public static func siblingsToMarkUpToHere(_ item: MediaItem, in siblings: [MediaItem]) -> [MediaItem] {
        guard let index = siblings.firstIndex(where: { $0.id == item.id }) else { return [] }
        return siblings[...index].filter { !$0.isPlayed }
    }

    /// Whether `item` is a kind that can carry a watched state at all. Folders,
    /// collections and unknowns can't.
    private static func isWatchStateEligible(_ item: MediaItem) -> Bool {
        switch item.kind {
        case .movie, .episode, .video, .season, .series: return true
        case .mixedLibrary, .folder, .collection, .playlist, .unknown: return false
        }
    }

    /// Whether `item` is a kind a user would reasonably save to a watchlist. We
    /// scope this to whole titles — movies and series — rather than individual
    /// episodes/seasons, matching how Plex's account watchlist and a typical
    /// "save for later" mental model work.
    private static func isWatchlistEligible(_ item: MediaItem) -> Bool {
        switch item.kind {
        case .movie, .series: return true
        case .video, .episode, .season, .mixedLibrary, .folder, .collection, .playlist, .unknown:
            return false
        }
    }

    private static func hasUnwatchedUpToHere(_ item: MediaItem, in context: MediaItemActionContext) -> Bool {
        if !context.precedingContainerIDs.isEmpty { return true }
        // Only meaningful when something *strictly before* the target is still
        // unwatched. If the only unwatched item up to here is the target itself,
        // "up to here" is redundant with plain "mark watched", so we hide it.
        guard let index = context.orderedSiblings.firstIndex(where: { $0.id == item.id }) else {
            return false
        }
        return context.orderedSiblings[..<index].contains { !$0.isPlayed }
    }
}

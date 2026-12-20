import Foundation
import CoreModels

/// Choosing the season or episode a viewer should jump back into.
public enum SeriesResume {
    /// Whether `item` is partially watched and worth resuming: it has meaningful
    /// progress (a fractional `playedPercentage` strictly between 0 and 1, or a
    /// positive `resumePosition`) and has not been marked fully played.
    ///
    /// A **container** — a season or a series — expresses progress differently. It
    /// has no resume position of its own, and its `playedPercentage` counts only
    /// *completed* episodes, so a season whose first episode is half-watched
    /// reports no percentage at all. Its progress is simply "started, not
    /// finished", which is what `hasBeenPlayed` records.
    ///
    /// Without this a part-watched season looked identical to an untouched one, so
    /// resolving "which season is the viewer on" fell through to "the first
    /// unwatched one" — Season 1 — even for someone midway through Season 3.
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

    /// The "next up" child to surface when a series/season detail loads.
    ///
    /// **Recency decides, not list order.** Someone watching Season 5 continues in
    /// Season 5 even if Season 1 was never touched — which is what Jellyfin's
    /// *Next Up* and Plex's *On Deck* both do. Ordering alone would send them back
    /// to the earliest gap, offering an episode they deliberately skipped.
    ///
    /// Selection order:
    ///   1. an in-progress item — the **most recently played** when several are
    ///      part-watched, rather than whichever sorts first;
    ///   2. the next unwatched item *after* the most recently completed one
    ///      (finished S5 · E10 → S5 · E11, regardless of gaps earlier in the show);
    ///   3. otherwise the first unwatched item — the only remaining gap;
    ///   4. otherwise the last item (everything is watched — offer the finale).
    ///
    /// `lastPlayedAt` drives steps 1 and 2 and is populated by every backend:
    /// Jellyfin from `UserData.LastPlayedDate`, Plex from `lastViewedAt`, shares
    /// from the watch record. Where it is missing the comparison degrades to list
    /// order, which is the old behaviour.
    ///
    /// Returns `nil` only for an empty list. The input order is treated as the
    /// display order, so callers should pass episodes/seasons already sorted.
    public static func nextUp(in items: [MediaItem]) -> MediaItem? {
        // Recency first, and for containers it is often the *only* signal that
        // works. A season whose sole progress is a part-watched episode reports
        // nothing: Jellyfin's `UnplayedItemCount` and Plex's `viewedLeafCount`
        // both count only *completed* children, so the season someone is actually
        // in the middle of looks untouched, while an earlier season with finished
        // episodes looks "in progress". Ranking by list order then picks the
        // earlier season — the show opens on Season 1 for someone watching
        // Season 3. `lastPlayedAt` is set whenever anything inside was played, so
        // it sees the case the counts miss.
        let unfinished = items.filter { !$0.isPlayed }
        if let recent = mostRecentlyPlayed(in: unfinished) {
            return recent
        }

        let inProgress = items.filter(isInProgress)
        if !inProgress.isEmpty {
            return mostRecentlyPlayed(in: inProgress) ?? inProgress.first
        }

        // Continue from wherever they actually were, not from the earliest gap.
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

    /// The most recently played of `items`, or `nil` when none carries a
    /// timestamp — in which case the caller falls back to list order.
    private static func mostRecentlyPlayed(in items: [MediaItem]) -> MediaItem? {
        items
            .compactMap { item in item.lastPlayedAt.map { (item: item, played: $0) } }
            .max { $0.played < $1.played }?
            .item
    }

    /// Whether the viewer has watched any part of this show.
    ///
    /// Read from the **seasons**, which are always loaded, rather than the
    /// episodes, which are only ever loaded one season at a time: someone who
    /// finished Season 1 and opens on Season 2 would look untouched, because
    /// every Season 2 episode is unwatched. A flat show with no season containers
    /// has its whole episode list to hand, so it answers from that instead.
    public static func hasStarted(seasons: [MediaItem], episodes: [MediaItem]) -> Bool {
        let pool = seasons.isEmpty ? episodes : seasons
        return pool.contains { $0.isPlayed || isInProgress($0) }
    }

    /// Whether every episode of this show has been watched.
    ///
    /// An episode part-way through disqualifies it even when every season reports
    /// played: someone rewatching a finished show is mid-episode, and that is a
    /// resume point. Without this, a show you have seen and are now rewatching
    /// reads as "finished" and offers to start over from episode 1 while you are
    /// nine episodes into the rewatch.
    ///
    /// Explicitly false for an empty list: `allSatisfy` is vacuously true on one,
    /// so an unloaded or genuinely empty show would otherwise report "finished".
    public static func isFinished(seasons: [MediaItem], episodes: [MediaItem]) -> Bool {
        guard !episodes.contains(where: isInProgress) else { return false }
        let pool = seasons.isEmpty ? episodes : seasons
        guard !pool.isEmpty else { return false }
        return pool.allSatisfy(\.isPlayed)
    }

    /// The series browser's resting selection, used to resolve Play independently
    /// of the series-level page header.
    ///
    /// The show itself when there is no resume point to offer: either nothing has
    /// been watched, or all of it has and the pointer is stale. A finished series
    /// is treated as "start over", which is behaviourally identical to one never
    /// started. Otherwise the episode to resume.
    public static func restingHero(
        series: MediaItem,
        seasons: [MediaItem],
        episodes: [MediaItem]
    ) -> MediaItem {
        // An episode part-way through is a resume point whatever the aggregate
        // says. Checked before `hasStarted`/`isFinished` because those read the
        // *seasons*, which cannot see a rewatch: every season of a show you have
        // finished still reports played while you are mid-episode in it.
        let resuming = episodes.filter(isInProgress)
        if !resuming.isEmpty {
            return mostRecentlyPlayed(in: resuming) ?? resuming[0]
        }
        guard hasStarted(seasons: seasons, episodes: episodes),
              !isFinished(seasons: seasons, episodes: episodes)
        else { return series }
        return nextUp(in: episodes) ?? series
    }

    /// The season a restart begins from.
    ///
    /// The first non-special season, because season 0 holds specials and sorts
    /// ahead of season 1 — "start from the beginning" landing on a Christmas
    /// special is not what anyone means. Falls back to whatever is first when
    /// specials are all there is.
    public static func restartSeason(in seasons: [MediaItem]) -> MediaItem? {
        seasons.first { ($0.seasonNumber ?? 1) > 0 } ?? seasons.first
    }

    /// A cached season choice must not outrank a later Continue Watching answer.
    /// Once the viewer starts browsing, their selection takes precedence.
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

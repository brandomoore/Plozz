import Foundation
import CoreModels

/// Builds durable ``WatchMutation`` values from a ``MediaItem`` so the action
/// coordinator (mark watched/unwatched) and the player (resume / finish fan-out)
/// produce identical, cross-server-correct intents. Centralised so the target
/// derivation and Trakt-mirror policy live in exactly one place.
public enum WatchMutationFactory {
    /// Containers have no scrobble identity. Resolve the selection before
    /// enqueueing anything, using only this viewer's actual library episodes.
    @MainActor
    package static func markTrackerEpisodes(
        item: MediaItem, context: MediaItemActionContext, accountID: String, provider: any MediaProvider,
        destination: HistoryRemovalSyncHandling.Destination,
        trackerEdits: (MediaItem, Bool, Date) -> [TrackerHistoryEdit],
        validate: () throws -> Void
    ) async throws {
        let capturedAt = Date()
        try validate()
        guard item.sourceAccountID == nil || item.sourceAccountID == accountID,
              let seriesID = item.kind == .series ? item.id : item.seriesID, !seriesID.isEmpty,
              destination.scope.accounts.contains(where: { $0.accountID == accountID }),
              let history = provider.trackerWatchHistory, history.enabled else { throw AppError.accessRestricted }
        func belongs(_ row: MediaItem) -> Bool {
            (row.sourceAccountID == nil || row.sourceAccountID == accountID) &&
                (row.libraryID == nil || item.libraryID == nil || row.libraryID == item.libraryID) &&
                (row.seriesID == nil || row.seriesID == seriesID)
        }
        let series = try await provider.item(id: seriesID)
        try validate()
        guard series.id == seriesID, series.kind == .series, belongs(series) else { throw AppError.accessRestricted }
        var episodes: [MediaItem] = []
        var seasons: [String] = []
        if item.kind == .episode {
            guard let end = context.orderedSiblings.firstIndex(where: { $0.id == item.id }) else {
                throw AppError.invalidResponse
            }
            let prefix = context.orderedSiblings[...end]
            guard prefix.allSatisfy({ belongs($0) && $0.kind == .episode && $0.seriesID == seriesID &&
                $0.seasonID == item.seasonID }) else { throw AppError.accessRestricted }
            episodes = Array(prefix)
        }
        if item.kind == .season {
            seasons = [item.id]
        } else if item.kind == .series || !context.precedingContainerIDs.isEmpty {
            let children = try await provider.children(of: seriesID)
            try validate()
            let available = children.filter { $0.kind == .season && belongs($0) }.map(\.id)
            if item.kind == .series {
                seasons = available
                episodes = children.filter { $0.kind == .episode && belongs($0) }
            } else {
                guard Set(context.precedingContainerIDs).isSubset(of: available),
                      !context.precedingContainerIDs.contains(where: { $0 == item.seasonID }) else {
                    throw AppError.accessRestricted
                }
                seasons = context.precedingContainerIDs
            }
        }
        for season in seasons {
            let rows = try await provider.episodes(inSeason: season, ofSeries: seriesID)
            try validate()
            episodes += rows.filter { belongs($0) && ($0.seasonID == nil || $0.seasonID == season) }
        }
        var seen = Set<String>()
        var eligible: [MediaItem] = []
        var rejected = false
        for var episode in episodes where episode.kind == .episode {
            guard !episode.id.isEmpty, episode.locallyValidatedPlayableSource, !episode.opensExternalSource,
                  MediaItemActionCatalog.supportsTrackerOnlyAction(.markWatched, item: episode),
                  episode.seasonNumber != nil, episode.episodeNumber != nil else { continue }
            episode.sourceAccountID = accountID
            episode.seriesID = seriesID
            episode.providerIDs.mergeSeriesProviderIDs(from: series.providerIDs)
            if episode.episodeOrdering == nil { episode.episodeOrdering = series.episodeOrdering }
            eligible.append(episode)
            guard !history.project(episode).isPlayed,
                  var mutation = playedToggle(item: episode, played: true, primaryAccountID: accountID,
                                              crossServerSync: false, capturedAt: capturedAt),
                  seen.insert(mutation.coalesceKey).inserted else { continue }
            try validate()
            mutation.discardSourceDelivery()
            mutation.trackerEdits = trackerEdits(episode, true, capturedAt)
            if !(await destination.outbox.enqueue(mutation.bindingServerScope(destination.scope))) { rejected = true }
        }
        if !seen.isEmpty { await destination.outbox.drain() }
        try validate()
        if rejected || eligible.isEmpty { throw AppError.invalidResponse }
        if item.kind == .series {
            TrackerWatchHistory.SeriesSelection(
                history: history, source: .init(accountID: accountID, itemID: seriesID), episodes: eligible
            ).post()
        }
    }

    /// Considered "finished" at or above this watched percentage — finishing marks
    /// the title played, clears resume, and offers the report to eligible trackers.
    public static let finishedThreshold = PlaybackProgress.finishedThreshold

    /// Every server target this title should converge on, addressed by *that
    /// server's* own item id. The **origin** (where the user actually watched it)
    /// is always present, plus the item's own `sources` and any `additionalSources`
    /// the eager identity index knows for the title.
    ///
    /// `additionalSources` are the eager identity index's known servers for the
    /// title (the shared source of truth). They're unioned with the origin and the
    /// item's own `sources` so the fan-out is **origin-agnostic and N-account
    /// complete** even when the item was reached from a Home row that only one
    /// server populated.
    ///
    /// The origin is unioned **unconditionally** (not merely as an empty-result
    /// fallback): a partial / cold index can know the title on a *different* account
    /// than the one played, and dropping the origin there would skip the resume /
    /// played write on the very server the user watched on. Dedup keeps it to one
    /// entry when the origin is already among the sources.
    public static func targets(
        for item: MediaItem,
        primaryAccountID: String?,
        additionalSources: [MediaSourceRef] = [],
        crossServerSync: Bool = true
    ) -> [WatchMutationTarget] {
        var seen = Set<String>()
        var result: [WatchMutationTarget] = []
        func append(accountID: String, itemID: String, providerKind: ProviderKind?) {
            guard seen.insert("\(accountID):\(itemID)").inserted else { return }
            result.append(WatchMutationTarget(
                accountID: accountID,
                itemID: itemID,
                providerKind: providerKind
            ))
        }
        // Origin first and always: you watched it there, so it must converge
        // regardless of how warm (or which-account-warm) the index is. Because
        // dedup is first-wins, resolve the origin's providerKind UP FRONT from the
        // item's own sources ∪ the warm identity snapshot, so the origin entry
        // carries its known kind instead of nil — otherwise the later enriched
        // source for the same accountID+itemID would be dedup-dropped and the
        // provider-kind metadata lost. Stays nil only when genuinely unknown
        // (cold index / origin absent from every source).
        if let originAccountID = item.sourceAccountID ?? primaryAccountID {
            let originKind = (item.sources + additionalSources)
                .first { $0.accountID == originAccountID && $0.itemID == item.id }?
                .providerKind
            append(accountID: originAccountID, itemID: item.id, providerKind: originKind)
        }
        // Cross-server sync OFF: scope the write to the origin server only. We
        // still resolved the origin's providerKind above (that's origin metadata,
        // not a fan-out target), but we skip unioning the item's own peer sources
        // and the identity-index union so no other server is touched.
        guard crossServerSync, !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer else { return result }
        // Episodes deliberately ignore pre-merged peers here. Some providers expose
        // show-level IDs on episodes, so a stale identity snapshot can contain a
        // different episode from the same series. The episode expansion resolver
        // below is the authoritative cross-server path: series identity followed by
        // exact season+episode lookup. The origin above is always retained.
        if item.kind != .episode {
            for source in item.sources + additionalSources where !item.rejectedSourceIDs.contains(source.id) {
                append(accountID: source.accountID, itemID: source.itemID, providerKind: source.providerKind)
            }
        }
        return result
    }

    private static func canonicalID(for item: MediaItem, primaryAccountID: String?) -> String {
        if item.isTrailer || item.isYouTubeTrailer {
            return "trailer:\(item.sourceAccountID ?? primaryAccountID ?? ""):\(item.id)"
        }
        if item.isExtra {
            return "extra:\(item.sourceAccountID ?? primaryAccountID ?? ""):\(item.id)"
        }
        // For episodes the title fallback (used only when no strong external id is
        // present) must key on the SERIES title, not the episode title: generic
        // episode titles like "Pilot" / "Episode 1" collide across unrelated shows,
        // which would coalesce two different series' S1E1 into one outbox entry and
        // cross-apply watched state. The season/episode numbers on the coalesce key
        // then disambiguate within the series. Fall back to the episode title only
        // when the parent series title is unavailable. Passing `kind` lets
        // `canonicalMediaID` scope the fallback to what the merger actually unites
        // (movies-by-title only with a year; episodes by series-title+s/e; nothing
        // for whole series / no-year movies) — see r8-canonicalid.
        let canonicalTitle = (item.kind == .episode ? item.parentTitle : nil) ?? item.title
        return WatchMutation.canonicalMediaID(
            providerIDs: item.providerIDs,
            title: canonicalTitle,
            year: item.productionYear,
            kind: item.kind,
            fallback: item.id
        )
    }

    private static func traktIntent(for item: MediaItem, progress: Double) -> TraktScrobbleIntent {
        TraktScrobbleIntent(
            kind: item.kind,
            title: item.title,
            seriesTitle: item.parentTitle,
            year: item.productionYear,
            seasonNumber: item.seasonNumber,
            episodeNumber: item.episodeNumber,
            episodeNumberEnd: item.episodeNumberEnd,
            episodeOrdering: item.episodeOrdering,
            providerIDs: item.providerIDs,
            progress: progress
        )
    }

    /// The origin episode seed + expansion flag for an episode item, so the
    /// reconciler can fan a watch out to the same episode on every other server
    /// hosting the series. Movies (or items missing a season/episode) get no seed
    /// and never trigger cross-server probing — single-target convergence is
    /// unchanged.
    private static func episodeExpansion(
        for item: MediaItem,
        primaryAccountID: String?
    ) -> (origin: EpisodeOrigin?, pending: Bool) {
        guard !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer,
              item.kind == .episode, item.seasonNumber != nil, item.episodeNumber != nil,
              let accountID = item.sourceAccountID ?? primaryAccountID
        else { return (nil, false) }
        return (EpisodeOrigin(accountID: accountID, itemID: item.id), true)
    }

    /// The persisted identity set + expansion flag + split-guard anchor for a
    /// **non-episode** title (movie or whole series), so the reconciler can fan its
    /// watch out to every server the eager identity index knows for the title —
    /// including servers that hadn't finished indexing when the user stopped —
    /// **without** cross-marking a different movie a server mis-tagged with the same
    /// external id (the anchor title/year splits that apart at drain time). Empty /
    /// not-pending for episodes (they use ``episodeExpansion``) and for items with
    /// no strong identity (nothing to index-match), so single-server convergence is
    /// unchanged. The anchor is only meaningful for movies (the split-guard is
    /// movies-only); it's carried for any non-episode title and left inert otherwise.
    private static func identityExpansion(
        for item: MediaItem
    ) -> (identities: [MediaIdentity], pending: Bool, anchorTitle: String?, anchorYear: Int?) {
        guard item.kind != .episode, !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer else { return ([], false, nil, nil) }
        let identities = MediaItemIdentity.identities(for: item)
        let normalized = MediaItemIdentity.normalizedTitle(item.title)
        return (identities, !identities.isEmpty, normalized.isEmpty ? nil : normalized, item.productionYear)
    }

    /// Both explicit watch-state actions clear resume everywhere. Only marking
    /// watched offers a scrobble. The action coordinator separately captures
    /// explicit edits for trackers whose sync policy supports unwatching.
    public static func playedToggle(item: MediaItem, played: Bool, primaryAccountID: String?, additionalSources: [MediaSourceRef] = [], crossServerSync: Bool = true, capturedAt: Date = Date()) -> WatchMutation? {
        let targets = targets(for: item, primaryAccountID: primaryAccountID, additionalSources: additionalSources, crossServerSync: crossServerSync)
        guard !targets.isEmpty else { return nil }
        // OFF: suppress ALL cross-server expansion seeds too — not just the extra
        // targets. Leaving episodeOrigin/identities/expansionPending populated
        // would let the reconciler re-expand at drain time and silently undo the
        // opt-out, so the origin-only write must carry no expansion intent.
        let episode = crossServerSync ? episodeExpansion(for: item, primaryAccountID: primaryAccountID) : (origin: nil, pending: false)
        let identity = crossServerSync ? identityExpansion(for: item) : (identities: [], pending: false, anchorTitle: nil, anchorYear: nil)
        return WatchMutation(
            capturedAt: capturedAt,
            canonicalMediaID: canonicalID(for: item, primaryAccountID: primaryAccountID),
            seasonNumber: item.seasonNumber,
            episodeNumber: item.episodeNumber,
            played: played,
            clearResume: true,
            targets: targets,
            trakt: played && !item.isExtra && !item.isTrailer && !item.isYouTubeTrailer ? traktIntent(for: item, progress: 100) : nil,
            episodeOrigin: episode.origin,
            expansionPending: episode.pending || identity.pending,
            identities: identity.identities,
            kind: item.kind,
            anchorTitle: identity.anchorTitle,
            anchorYear: identity.anchorYear,
            rejectedSourceIDs: item.rejectedSourceIDs.subtracting(targets.map(\.id)),
            observedLastPlayedAt: observedPlayback(item, primaryAccountID: primaryAccountID,
                                                 additionalSources: additionalSources, targets: targets),
            isExplicitReset: true
        )
    }

    /// Broadcast completion must not use resume writers, which can fall back to
    /// ordinary playback-stop reporting on older servers.
    public static func libraryChannelCompletion(
        item: MediaItem,
        accountID: String,
        additionalSources: [MediaSourceRef] = [],
        crossServerSync: Bool = true,
        capturedAt: Date = Date()
    ) -> WatchMutation? {
        guard item.sourceAccountID == accountID,
              item.kind == .movie || item.kind == .episode,
              var mutation = playedToggle(
                item: item, played: true, primaryAccountID: accountID,
                additionalSources: additionalSources, crossServerSync: crossServerSync,
                capturedAt: capturedAt
              ) else { return nil }
        mutation.resumePosition = nil
        mutation.clearResume = false
        return mutation
    }

    /// Takes a title off Continue Watching by clearing its saved position, on
    /// every server that holds it.
    ///
    /// Deliberately leaves watched state alone. Marking an abandoned film watched
    /// would clear the row too, and it would also tell every server — and any
    /// tracker mirroring them — that it was finished, corrupting the history that
    /// decides what to suggest next. The viewer asked for it off the row, not for
    /// a claim about having seen it.
    ///
    /// Fans out for the same reason every other watch action does: the title can
    /// live on several servers, and taking it off the row on one while leaving it
    /// on another just moves the problem. Resume state converges or it does not
    /// mean anything.
    ///
    /// No Trakt intent, for the same reason as above — nothing was watched.
    public static func removeFromContinueWatching(
        item: MediaItem,
        primaryAccountID: String?,
        additionalSources: [MediaSourceRef] = [],
        crossServerSync: Bool = true,
        capturedAt: Date = Date()
    ) -> WatchMutation? {
        let targets = targets(
            for: item,
            primaryAccountID: primaryAccountID,
            additionalSources: additionalSources,
            crossServerSync: crossServerSync
        )
        guard !targets.isEmpty else { return nil }
        let episode = crossServerSync
            ? episodeExpansion(for: item, primaryAccountID: primaryAccountID)
            : (origin: nil, pending: false)
        let identity = crossServerSync
            ? identityExpansion(for: item)
            : (identities: [], pending: false, anchorTitle: nil, anchorYear: nil)
        return WatchMutation(
            capturedAt: capturedAt,
            canonicalMediaID: canonicalID(for: item, primaryAccountID: primaryAccountID),
            seasonNumber: item.seasonNumber,
            episodeNumber: item.episodeNumber,
            clearResume: true,
            targets: targets,
            episodeOrigin: episode.origin,
            expansionPending: episode.pending || identity.pending,
            identities: identity.identities,
            kind: item.kind,
            anchorTitle: identity.anchorTitle,
            anchorYear: identity.anchorYear,
            rejectedSourceIDs: item.rejectedSourceIDs.subtracting(targets.map(\.id)),
            observedLastPlayedAt: observedPlayback(item, primaryAccountID: primaryAccountID,
                                                 additionalSources: additionalSources, targets: targets),
            isExplicitReset: true
        )
    }

    private static func observedPlayback(
        _ item: MediaItem, primaryAccountID: String?,
        additionalSources: [MediaSourceRef], targets: [WatchMutationTarget]
    ) -> [String: Date] {
        Dictionary(uniqueKeysWithValues: targets.compactMap { target in
            let source = (item.sources + additionalSources).first {
                $0.accountID == target.accountID && $0.itemID == target.itemID
            }
            let isOrigin = target.accountID == (item.sourceAccountID ?? primaryAccountID) && target.itemID == item.id
            guard let date = source?.lastPlayedAt ?? (source == nil && isOrigin ? item.lastPlayedAt : nil) else {
                return nil
            }
            return (target.id, date)
        })
    }

    /// A finished play queues watched state and eligible tracker reports. An
    /// unfinished play can queue resume; external players also opt into a durable Trakt pause.
    public static func playbackStop(item: MediaItem, position: TimeInterval, watchedPercent: Double, primaryAccountID: String?, additionalSources: [MediaSourceRef] = [], crossServerSync: Bool = true, reportTraktProgress: Bool = false, capturedAt: Date = Date()) -> WatchMutation? {
        let targets = targets(for: item, primaryAccountID: primaryAccountID, additionalSources: additionalSources, crossServerSync: crossServerSync)
        guard !targets.isEmpty else { return nil }
        // OFF: origin-only convergence with no expansion seeds (see `playedToggle`).
        let episode = crossServerSync ? episodeExpansion(for: item, primaryAccountID: primaryAccountID) : (origin: nil, pending: false)
        let identity = crossServerSync ? identityExpansion(for: item) : (identities: [], pending: false, anchorTitle: nil, anchorYear: nil)

        if watchedPercent >= finishedThreshold {
            return WatchMutation(
                capturedAt: capturedAt,
                canonicalMediaID: canonicalID(for: item, primaryAccountID: primaryAccountID),
                seasonNumber: item.seasonNumber,
                episodeNumber: item.episodeNumber,
                played: true,
                clearResume: true,
                targets: targets,
                trakt: !item.isExtra && !item.isTrailer && !item.isYouTubeTrailer ? traktIntent(for: item, progress: 100) : nil,
                episodeOrigin: episode.origin,
                expansionPending: episode.pending || identity.pending,
                identities: identity.identities,
                kind: item.kind,
                anchorTitle: identity.anchorTitle,
                anchorYear: identity.anchorYear,
                rejectedSourceIDs: item.rejectedSourceIDs.subtracting(targets.map(\.id))
            )
        }

        // Not finished: only worth recording a real, resumable position.
        guard position > 1 else { return nil }
        return WatchMutation(
            capturedAt: capturedAt,
            canonicalMediaID: canonicalID(for: item, primaryAccountID: primaryAccountID),
            seasonNumber: item.seasonNumber,
            episodeNumber: item.episodeNumber,
            resumePosition: position,
            targets: targets,
            traktProgress: reportTraktProgress && !item.isExtra && !item.isTrailer && !item.isYouTubeTrailer
                && watchedPercent.isFinite && watchedPercent > 0
                ? traktIntent(for: item, progress: watchedPercent) : nil,
            episodeOrigin: episode.origin,
            expansionPending: episode.pending || identity.pending,
            identities: identity.identities,
            kind: item.kind,
            anchorTitle: identity.anchorTitle,
            anchorYear: identity.anchorYear,
            rejectedSourceIDs: item.rejectedSourceIDs.subtracting(targets.map(\.id))
        )
    }
}

import Foundation
import CoreModels

public enum WatchMutationFactory {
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
        func requireHistory() throws {
            try validate()
            guard history.enabled, !history.preparingSnapshot, !history.isRecentPreview else {
                throw TrackerHistoryError.incompleteSnapshot
            }
        }
        try requireHistory()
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
        try requireHistory()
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
            try requireHistory()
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

    public static let finishedThreshold = PlaybackProgress.finishedThreshold

    /// A partially warmed index may list only other servers, so the origin must be included
    /// even when the source list is nonempty.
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
        if let originAccountID = item.sourceAccountID ?? primaryAccountID {
            let originKind = (item.sources + additionalSources)
                .first { $0.accountID == originAccountID && $0.itemID == item.id }?
                .providerKind
            append(accountID: originAccountID, itemID: item.id, providerKind: originKind)
        }
        guard crossServerSync, !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer else { return result }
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

    private static func identityExpansion(
        for item: MediaItem
    ) -> (identities: [MediaIdentity], pending: Bool, anchorTitle: String?, anchorYear: Int?) {
        guard item.kind != .episode, !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer else { return ([], false, nil, nil) }
        let identities = MediaItemIdentity.identities(for: item)
        let normalized = MediaItemIdentity.normalizedTitle(item.title)
        return (identities, !identities.isEmpty, normalized.isEmpty ? nil : normalized, item.productionYear)
    }

    public static func playedToggle(item: MediaItem, played: Bool, primaryAccountID: String?, additionalSources: [MediaSourceRef] = [], crossServerSync: Bool = true, capturedAt: Date = Date()) -> WatchMutation? {
        let targets = targets(for: item, primaryAccountID: primaryAccountID, additionalSources: additionalSources, crossServerSync: crossServerSync)
        guard !targets.isEmpty else { return nil }
        // With sync off, clear the expansion seeds too or the reconciler can add other
        // servers back when draining the outbox.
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

    /// Older servers can turn a resume write into a normal playback stop, which must not be
    /// reported for broadcast completion.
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

    public static func playbackStop(item: MediaItem, position: TimeInterval, watchedPercent: Double, primaryAccountID: String?, additionalSources: [MediaSourceRef] = [], crossServerSync: Bool = true, reportTraktProgress: Bool = false, capturedAt: Date = Date()) -> WatchMutation? {
        let targets = targets(for: item, primaryAccountID: primaryAccountID, additionalSources: additionalSources, crossServerSync: crossServerSync)
        guard !targets.isEmpty else { return nil }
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

import Foundation

@MainActor
public protocol MediaItemActionHandling: AnyObject {
    func actions(for item: MediaItem, context: MediaItemActionContext) -> [MediaItemAction]

    func watchlistAction(for item: MediaItem, context: MediaItemActionContext) -> MediaItemAction?

    func perform(_ action: MediaItemAction, on item: MediaItem, context: MediaItemActionContext)

    func invalidateAccountCaches()

    func isWatchlisted(_ item: MediaItem) -> Bool

    func isActivelyRemovingFromWatchlist(_ item: MediaItem) -> Bool

    func durableWatchlistItems(from candidates: [MediaItem]) -> [MediaItem]

    /// Home can restore before the native watchlist loads. Resolving against an empty runtime
    /// drops native-only entries and cached ownership.
    func isDurableWatchlistPresentationReady() -> Bool

    func durableWatchlistLoadingTargetCount() -> Int?

    func rehydratePersistedArtwork(_ items: [MediaItem]) -> [MediaItem]

    func seedLegacyWatchlist(_ items: [MediaItem]) async

}

public extension MediaItemActionHandling {
    func watchlistAction(for item: MediaItem, context: MediaItemActionContext) -> MediaItemAction? {
        actions(for: item, context: context).first { $0 == .addToWatchlist || $0 == .removeFromWatchlist }
    }

    func invalidateAccountCaches() {}
    func isWatchlisted(_ item: MediaItem) -> Bool { false }
    func isActivelyRemovingFromWatchlist(_ item: MediaItem) -> Bool { false }
    func durableWatchlistItems(from candidates: [MediaItem]) -> [MediaItem] {
        candidates.filter(\.isFavorite)
    }
    func isDurableWatchlistPresentationReady() -> Bool { true }
    func durableWatchlistLoadingTargetCount() -> Int? { nil }
    func rehydratePersistedArtwork(_ items: [MediaItem]) -> [MediaItem] {
        items
    }
    func seedLegacyWatchlist(_ items: [MediaItem]) async {}
}

public extension Notification.Name {
    static let mediaItemDidMutate = Notification.Name("PlozzMediaItemDidMutate")

    static let libraryTitleWatchStateDidCommit = Notification.Name("PlozzLibraryTitleWatchStateDidCommit")

    static let identityIndexDidUpdate = Notification.Name("PlozzIdentityIndexDidUpdate")
    static let universalWatchlistDidChange =
        Notification.Name("PlozzUniversalWatchlistDidChange")

    static let universalWatchlistCacheDidLoad =
        Notification.Name("PlozzUniversalWatchlistCacheDidLoad")

    static let personalRequestsDidChange = Notification.Name("PlozzPersonalRequestsDidChange")

    static let universalWatchlistLoadingProgressDidChange =
        Notification.Name("PlozzUniversalWatchlistLoadingProgressDidChange")

    static let watchlistIntentDidChange =
        Notification.Name("PlozzWatchlistIntentDidChange")
}

public struct LibraryTitleWatchCommit: Sendable {
    public let kind: MediaItemKind
    public let accountIDs: Set<String>

    public init?(confirmed mutation: WatchMutation) {
        guard let kind = mutation.kind, kind == .movie || kind == .video,
              mutation.played != nil || mutation.resumePosition != nil || mutation.clearResume,
              !mutation.targets.isEmpty else { return nil }
        self.kind = kind
        accountIDs = Set(mutation.targets.map(\.accountID))
    }
}

public extension WatchMutation {
    func postConfirmedWatchRefresh() {
        if let commit = LibraryTitleWatchCommit(confirmed: self) {
            NotificationCenter.default.post(name: .libraryTitleWatchStateDidCommit, object: commit)
        } else {
            MediaItemMutation(confirmedWatchMutation: self)?.post()
        }
    }
}

public struct MediaItemMutation: Sendable, Equatable {
    public let itemIDs: Set<String>
    /// Plex ratingKeys can identify unrelated titles on different servers, so never fall back
    /// to a bare ID when scoped targets exist.
    public let scopedItemIDs: Set<String>
    public let cascadesToSeasonEpisodes: Bool
    public let historyDismissal: WatchMutation.PlaybackObservation?
    public var dismissesWatchHistory: Bool { historyDismissal != nil }
    public let played: Bool?
    public let favorite: Bool?
    /// Zero clears the resume point; nil leaves it unchanged.
    public let resumePosition: TimeInterval?
    /// Progress is a fraction from 0 to 1, not a percentage from 0 to 100.
    public let playedPercentage: Double?
    public let item: MediaItem?
    public let kind: MediaItemKind?
    public let refreshContinueWatching: Bool
    public let refreshEpisodeCounts: Bool
    public let refreshedMetadata: MediaItem?

    public init(
        itemIDs: Set<String>,
        scopedItemIDs: Set<String> = [],
        cascadesToSeasonEpisodes: Bool = false,
        historyDismissal: WatchMutation.PlaybackObservation? = nil,
        played: Bool? = nil,
        favorite: Bool? = nil,
        resumePosition: TimeInterval? = nil,
        playedPercentage: Double? = nil,
        item: MediaItem? = nil,
        kind: MediaItemKind? = nil,
        refreshContinueWatching: Bool = false,
        refreshEpisodeCounts: Bool = false,
        refreshedMetadata: MediaItem? = nil
    ) {
        self.itemIDs = itemIDs
        self.scopedItemIDs = scopedItemIDs
        self.cascadesToSeasonEpisodes = cascadesToSeasonEpisodes
        self.historyDismissal = historyDismissal
        self.played = played
        self.favorite = favorite
        self.resumePosition = resumePosition
        self.playedPercentage = playedPercentage
        self.item = item
        self.kind = kind ?? item?.kind
        self.refreshContinueWatching = refreshContinueWatching
        self.refreshEpisodeCounts = refreshEpisodeCounts
        self.refreshedMetadata = refreshedMetadata
    }

    package func allowed(by history: TrackerWatchHistory?) -> Self? {
        guard history?.enabled == true, refreshedMetadata == nil else { return self }
        guard let favorite else { return nil }
        return Self(itemIDs: itemIDs, scopedItemIDs: scopedItemIDs, favorite: favorite, item: item, kind: kind)
    }

    public init?(watchMutation: WatchMutation) {
        let targets = watchMutation.effectiveOptimisticTargets
        guard let played = watchMutation.played,
              !targets.isEmpty
        else {
            return nil
        }
        let resumePosition = watchMutation.resumePosition ?? (watchMutation.clearResume ? 0 : nil)
        self.init(
            itemIDs: Set(targets.map(\.itemID)),
            scopedItemIDs: Set(targets.map(\.id)),
            cascadesToSeasonEpisodes: watchMutation.kind == .season,
            played: played,
            resumePosition: resumePosition,
            playedPercentage: resumePosition == 0 ? (played ? 1 : 0) : nil,
            kind: watchMutation.kind
        )
    }

    public init?(confirmedWatchMutation: WatchMutation) {
        guard let kind = confirmedWatchMutation.kind,
              [.episode, .season, .series].contains(kind),
              confirmedWatchMutation.played != nil,
              !confirmedWatchMutation.targets.isEmpty else { return nil }
        self.init(
            itemIDs: Set(confirmedWatchMutation.targets.map(\.itemID)),
            scopedItemIDs: Set(confirmedWatchMutation.targets.map(\.id)),
            kind: kind,
            refreshContinueWatching: kind == .episode && confirmedWatchMutation.played == true,
            refreshEpisodeCounts: true
        )
    }

    @MainActor
    public static func postContinueWatchingRefresh(accountID: String?, itemID: String, kind: MediaItemKind?) {
        Self(itemIDs: [itemID], scopedItemIDs: accountID.map { [scopeKey($0, itemID)] } ?? [],
             kind: kind, refreshContinueWatching: true).post()
    }

    package var reloadsServerWatchState: Bool { refreshContinueWatching && !refreshEpisodeCounts }

    package func replacesWatchState(of earlier: Self) -> Bool {
        guard !earlier.cascadesToSeasonEpisodes,
              earlier.played != nil || earlier.resumePosition != nil || earlier.playedPercentage != nil else {
            return false
        }
        if !scopedItemIDs.isEmpty, !earlier.scopedItemIDs.isEmpty {
            return !scopedItemIDs.isDisjoint(with: earlier.scopedItemIDs)
        }
        return !itemIDs.isDisjoint(with: earlier.itemIDs)
    }

    private enum Key {
        static let itemIDs = "itemIDs"
        static let scopedItemIDs = "scopedItemIDs"
        static let cascadesToSeasonEpisodes = "cascadesToSeasonEpisodes"
        static let historyDismissal = "historyDismissal"
        static let played = "played"
        static let favorite = "favorite"
        static let resumePosition = "resumePosition"
        static let playedPercentage = "playedPercentage"
        static let item = "item"
        static let kind = "kind"
        static let refreshContinueWatching = "refreshContinueWatching"
        static let refreshEpisodeCounts = "refreshEpisodeCounts"
        static let refreshedMetadata = "refreshedMetadata"
    }

    private static func scopeKey(_ accountID: String, _ itemID: String) -> String {
        "\(accountID):\(itemID)"
    }

    public func matches(accountID: String?, itemID: String) -> Bool {
        if !scopedItemIDs.isEmpty {
            guard let accountID else { return false }
            return scopedItemIDs.contains(Self.scopeKey(accountID, itemID))
        }
        return itemIDs.contains(itemID)
    }

    public func targets(_ item: MediaItem) -> Bool {
        if targetsSeason(of: item) { return true }
        if !scopedItemIDs.isEmpty {
            if matches(accountID: item.sourceAccountID, itemID: item.id) { return true }
            return item.sources.contains { scopedItemIDs.contains($0.id) }
        }
        return itemIDs.contains(item.id) || item.sources.contains { itemIDs.contains($0.itemID) }
    }

    private func targetsSeason(of item: MediaItem) -> Bool {
        guard cascadesToSeasonEpisodes, played != nil,
              item.kind == .episode, let seasonID = item.seasonID else { return false }
        return matches(accountID: item.sourceAccountID, itemID: seasonID)
    }

    public func canUpdateHistory(of item: MediaItem) -> Bool {
        !item.usesPlaybackOriginForHistory || targetsSeason(of: item)
            || matches(accountID: item.sourceAccountID, itemID: item.id)
    }

    public func preservesNextUp(_ item: MediaItem) -> Bool {
        refreshedMetadata == nil && played != true && targets(item) && ContinueWatchingPolicy.preservesSuggestion(item, afterResume: resumePosition)
    }

    public func applied(to item: MediaItem) -> MediaItem {
        if let fresh = refreshedMetadata {
            guard let account = fresh.sourceAccountID, fresh.kind == item.kind,
                  matches(accountID: account, itemID: fresh.id),
                  matches(accountID: item.sourceAccountID, itemID: item.id)
            else { return item }
            var copy = item
            copy.updateLibraryPresentation(from: fresh)
            return copy
        }
        guard targets(item) else {
            guard affectsEpisodeCount(in: item) else { return item }
            var copy = item
            copy.unwatchedEpisodeCount = nil
            for index in copy.sources.indices {
                copy.sources[index].unwatchedEpisodeCount = nil
            }
            return copy
        }
        var copy = item
        if let played {
            copy.isPlayed = played
            copy.librarySortValues?.watched = played
            if item.kind == .series || item.kind == .season {
                copy.unwatchedEpisodeCount = played ? 0 : nil
            }
        }
        if let favorite { copy.isFavorite = favorite }
        if let resumePosition { copy.resumePosition = resumePosition > 0 ? resumePosition : nil }
        if let playedPercentage { copy.playedPercentage = playedPercentage }
        // A later merge rebuilds watch state from the source records and undoes any change
        // made only to the card.
        if !copy.sources.isEmpty {
            copy.sources = copy.sources.map { ref in
                let isCascadedOrigin = targetsSeason(of: item)
                    && ref.accountID == item.sourceAccountID && ref.itemID == item.id
                guard matches(accountID: ref.accountID, itemID: ref.itemID) || isCascadedOrigin else {
                    return ref
                }
                return applyingFields(to: ref)
            }
        }
        if let played {
            copy.hasBeenPlayed = played || copy.sources.contains(where: \.hasBeenPlayed)
        }
        return copy
    }

    /// Repeated notifications and already-watched alternate versions make it unsafe to
    /// decrement episode counts locally.
    public func affectsEpisodeCount(in container: MediaItem) -> Bool {
        guard played != nil || refreshContinueWatching || refreshEpisodeCounts,
              container.kind == .series || container.kind == .season else { return false }
        if targets(container) { return true }
        let changedKind = kind ?? (cascadesToSeasonEpisodes ? .season : refreshContinueWatching ? .episode : nil)
        guard changedKind == .episode || (changedKind == .season && container.kind == .series) else { return false }
        if let changed = item {
            let parentID = container.kind == .series ? changed.seriesID : changed.seasonID
            if let parentID {
                return (container.id == parentID && container.sourceAccountID == changed.sourceAccountID)
                    || container.sources.contains {
                        $0.itemID == parentID && $0.accountID == changed.sourceAccountID
                    }
            }
        }
        guard !scopedItemIDs.isEmpty else { return true }
        let accounts = Set(container.sources.map(\.accountID) + [container.sourceAccountID].compactMap { $0 })
        return accounts.contains { account in scopedItemIDs.contains { $0.hasPrefix("\(account):") } }
    }

    public func applied(to source: MediaSourceRef) -> MediaSourceRef {
        guard matches(accountID: source.accountID, itemID: source.itemID) else { return source }
        return applyingFields(to: source)
    }

    private func applyingFields(to source: MediaSourceRef) -> MediaSourceRef {
        var updated = source
        if let played {
            updated.isPlayed = played
            updated.hasBeenPlayed = played
            if source.kind == .series || source.kind == .season || source.unwatchedEpisodeCount != nil {
                updated.unwatchedEpisodeCount = played ? 0 : nil
            }
        }
        if let favorite { updated.isFavorite = favorite }
        if let resumePosition { updated.resumePosition = resumePosition > 0 ? resumePosition : nil }
        if let playedPercentage { updated.playedPercentage = playedPercentage }
        return updated
    }

    public func post() {
        var userInfo: [String: Any] = [Key.itemIDs: Array(itemIDs)]
        if !scopedItemIDs.isEmpty { userInfo[Key.scopedItemIDs] = Array(scopedItemIDs) }
        if cascadesToSeasonEpisodes { userInfo[Key.cascadesToSeasonEpisodes] = true }
        if let historyDismissal { userInfo[Key.historyDismissal] = historyDismissal }
        if let played { userInfo[Key.played] = played }
        if let favorite { userInfo[Key.favorite] = favorite }
        if let resumePosition { userInfo[Key.resumePosition] = resumePosition }
        if let playedPercentage { userInfo[Key.playedPercentage] = playedPercentage }
        if let item { userInfo[Key.item] = item }
        if let kind { userInfo[Key.kind] = kind.rawValue }
        if refreshContinueWatching { userInfo[Key.refreshContinueWatching] = true }
        if refreshEpisodeCounts { userInfo[Key.refreshEpisodeCounts] = true }
        if let refreshedMetadata { userInfo[Key.refreshedMetadata] = refreshedMetadata }
        NotificationCenter.default.post(
            name: .mediaItemDidMutate,
            object: nil,
            userInfo: userInfo
        )
    }

    public static func from(_ notification: Notification) -> MediaItemMutation? {
        guard let ids = notification.userInfo?[Key.itemIDs] as? [String] else { return nil }
        let scoped = (notification.userInfo?[Key.scopedItemIDs] as? [String]).map(Set.init) ?? []
        let played = notification.userInfo?[Key.played] as? Bool
        let favorite = notification.userInfo?[Key.favorite] as? Bool
        let resumePosition = notification.userInfo?[Key.resumePosition] as? TimeInterval
        let playedPercentage = notification.userInfo?[Key.playedPercentage] as? Double
        let refreshContinueWatching = notification.userInfo?[Key.refreshContinueWatching] as? Bool ?? false
        let refreshEpisodeCounts = notification.userInfo?[Key.refreshEpisodeCounts] as? Bool ?? false
        let refreshedMetadata = notification.userInfo?[Key.refreshedMetadata] as? MediaItem
        guard refreshedMetadata != nil || played != nil || favorite != nil || resumePosition != nil || playedPercentage != nil
                || refreshContinueWatching || refreshEpisodeCounts else {
            return nil
        }
        return MediaItemMutation(
            itemIDs: Set(ids),
            scopedItemIDs: scoped,
            cascadesToSeasonEpisodes: notification.userInfo?[Key.cascadesToSeasonEpisodes] as? Bool ?? false,
            historyDismissal: notification.userInfo?[Key.historyDismissal] as? WatchMutation.PlaybackObservation,
            played: played,
            favorite: favorite,
            resumePosition: resumePosition,
            playedPercentage: playedPercentage,
            item: notification.userInfo?[Key.item] as? MediaItem,
            kind: (notification.userInfo?[Key.kind] as? String).flatMap(MediaItemKind.init(rawValue:)),
            refreshContinueWatching: refreshContinueWatching,
            refreshEpisodeCounts: refreshEpisodeCounts,
            refreshedMetadata: refreshedMetadata
        )
    }
}

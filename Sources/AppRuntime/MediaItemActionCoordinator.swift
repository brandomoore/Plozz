import Foundation
import CoreModels
import CoreNetworking

@MainActor
public final class MediaItemActionCoordinator: MediaItemActionHandling, HistoryRemovalSyncHandling {
    private let providerResolver: (String?) -> (any MediaProvider)?
    private let providerCapabilityResolver:
        (String?) -> (
            supportsWatchState: Bool,
            supportsWatchlist: Bool,
            supportsMetadataRefresh: Bool
        )?
    private let additionalSources: (MediaItem) -> [MediaSourceRef]
    private let primaryAccountID: () -> String?
    private let crossServerWatchSyncEnabled: () -> Bool
    private let trackerOnlyWatchHistory: () -> Bool
    private let trackerHistory: () -> TrackerWatchHistory?
    private let activeNamespace: () -> String?
    private let refreshGeneration: (String, String?) -> Int?
    private let scopedHistoryOutbox: (String?) -> HistoryRemovalSyncHandling.Destination?

    public func historyRemovalDestination(namespace: String?) -> HistoryRemovalSyncHandling.Destination? {
        crossServerWatchSyncEnabled() && !trackerOnlyWatchHistory() ? scopedHistoryOutbox(namespace) : nil
    }
    private let enqueueWatchMutation: (WatchMutation) -> Void
    private let trackerHistoryEdits: (MediaItem, Bool, Date) -> [TrackerHistoryEdit]
    private let universalWatchlistEnabled: () -> Bool
    private let watchlistMembership: (MediaItem) -> Bool
    private let watchlistMembershipRevision: () -> UInt64
    private let performUniversalWatchlist:
        @MainActor (Bool, MediaItem) async -> Bool
    private let presentUniversalWatchlistFeedback:
        @MainActor (String, LocalizedStringResource) -> Void
    private let beginUniversalWatchlistFanOut:
        @MainActor (Bool, MediaItem) -> Void
    private let watchlistProviderChange: (String) -> WatchlistProviderChange?
    private let resolveDurableWatchlist: ([MediaItem]) -> [MediaItem]
    private let durableWatchlistPresentationReady: () -> Bool
    private let durableWatchlistLoadingTarget: () -> Int?
    private let rehydratePersistedArtworkItems:
        ([MediaItem]) -> [MediaItem]
    private let seedLegacyUniversalWatchlist: ([MediaItem]) async -> Void
    private var capabilityCache: [String: ProviderCapabilities] = [:]

    /// Card rendering asks every frame. Cache by cheap item coordinates to avoid walking the
    /// alias graph, but invalidate on index, alias or watchlist changes.
    private var membershipCache: [String: Bool] = [:]
    private var membershipRevision: UInt64?
    private var watchlistChangeObserver: (any NSObjectProtocol)?

    private var watchlistIntents: [String: Bool] = [:]
    private var watchlistFailureFeedback: [String: @MainActor () -> Void] = [:]

    /// Serialize writes per title and reread intent after each await so rapid presses cannot
    /// commit out of order.
    private var watchlistWriters: Set<String> = []

    /// A successful local write posts one change before returning. Skip only that echo because
    /// we patch its cache entry; external changes invalidate the whole cache.
    private var expectedSelfWatchlistNotifications = 0

    private static let watchlistIntentGrace: TimeInterval = 5

    private static func membershipKey(_ item: MediaItem) -> String {
        "\(item.sourceAccountID ?? "-"):\(item.id)"
    }

    private struct ProviderCapabilities {
        let supportsWatchState: Bool
        let supportsWatchlist: Bool
        let supportsMetadataRefresh: Bool
    }

    private let downloadState: (MediaItem) -> MediaItemDownloadState??
    private let performDownloadAction: (MediaItemAction, MediaItem) -> Void
    private let makeActionConfirmation: @MainActor () -> (@MainActor () -> Void)
    private let droppedShows: DroppedShowsModel?
    private let makeWatchlistFailureFeedback: @MainActor () -> (@MainActor () -> Void)

    public init(
        providerResolver: @escaping (String?) -> (any MediaProvider)?,
        providerCapabilityResolver: @escaping (String?) -> (
            supportsWatchState: Bool,
            supportsWatchlist: Bool,
            supportsMetadataRefresh: Bool
        )? = { _ in nil },
        additionalSources: @escaping (MediaItem) -> [MediaSourceRef] = { _ in [] },
        primaryAccountID: @escaping () -> String?,
        crossServerWatchSyncEnabled: @escaping () -> Bool,
        trackerOnlyWatchHistory: @escaping () -> Bool = { false },
        trackerHistory: @escaping () -> TrackerWatchHistory? = { nil },
        activeNamespace: @escaping () -> String? = { nil },
        refreshGeneration: @escaping (String, String?) -> Int? = { _, _ in 0 },
        scopedHistoryOutbox: @escaping (String?) -> HistoryRemovalSyncHandling.Destination? = { _ in nil },
        enqueueWatchMutation: @escaping (WatchMutation) -> Void,
        trackerHistoryEdits: @escaping (MediaItem, Bool, Date) -> [TrackerHistoryEdit] = { _, _, _ in [] },
        universalWatchlistEnabled: @escaping () -> Bool = { false },
        watchlistMembership: @escaping (MediaItem) -> Bool = { _ in false },
        watchlistMembershipRevision: @escaping () -> UInt64 = { 0 },
        performUniversalWatchlist:
            @escaping @MainActor (Bool, MediaItem) async -> Bool = { _, _ in
                false
            },
        presentUniversalWatchlistFeedback:
            @escaping @MainActor (
                String,
                LocalizedStringResource
            ) -> Void = { _, _ in },
        beginUniversalWatchlistFanOut:
            @escaping @MainActor (Bool, MediaItem) -> Void = { _, _ in },
        watchlistProviderChange: @escaping (String) -> WatchlistProviderChange? = { _ in nil },
        resolveDurableWatchlist: @escaping ([MediaItem]) -> [MediaItem] = {
            $0.filter(\.isFavorite)
        },
        durableWatchlistPresentationReady: @escaping () -> Bool = { true },
        durableWatchlistLoadingTarget: @escaping () -> Int? = { nil },
        rehydratePersistedArtworkItems:
            @escaping ([MediaItem]) -> [MediaItem] = { $0 },
        seedLegacyUniversalWatchlist: @escaping ([MediaItem]) async -> Void = { _ in },
        downloadState: @escaping (MediaItem) -> MediaItemDownloadState?? = { _ in nil },
        performDownloadAction: @escaping (MediaItemAction, MediaItem) -> Void = { _, _ in },
        makeActionConfirmation: @escaping @MainActor () -> (@MainActor () -> Void) = { {} },
        makeWatchlistFailureFeedback: @escaping @MainActor () -> (@MainActor () -> Void) = { {} },
        droppedShows: DroppedShowsModel? = nil
    ) {
        self.providerResolver = providerResolver
        self.droppedShows = droppedShows
        self.makeActionConfirmation = makeActionConfirmation
        self.makeWatchlistFailureFeedback = makeWatchlistFailureFeedback
        self.providerCapabilityResolver = providerCapabilityResolver
        self.additionalSources = additionalSources
        self.primaryAccountID = primaryAccountID
        self.crossServerWatchSyncEnabled = crossServerWatchSyncEnabled
        self.trackerOnlyWatchHistory = trackerOnlyWatchHistory
        self.trackerHistory = trackerHistory
        self.activeNamespace = activeNamespace
        self.refreshGeneration = refreshGeneration
        self.scopedHistoryOutbox = scopedHistoryOutbox
        self.enqueueWatchMutation = enqueueWatchMutation
        self.trackerHistoryEdits = trackerHistoryEdits
        self.universalWatchlistEnabled = universalWatchlistEnabled
        self.watchlistMembership = watchlistMembership
        self.watchlistMembershipRevision = watchlistMembershipRevision
        self.performUniversalWatchlist = performUniversalWatchlist
        self.presentUniversalWatchlistFeedback =
            presentUniversalWatchlistFeedback
        self.beginUniversalWatchlistFanOut = beginUniversalWatchlistFanOut
        self.watchlistProviderChange = watchlistProviderChange
        self.resolveDurableWatchlist = resolveDurableWatchlist
        self.durableWatchlistPresentationReady =
            durableWatchlistPresentationReady
        self.durableWatchlistLoadingTarget =
            durableWatchlistLoadingTarget
        self.rehydratePersistedArtworkItems =
            rehydratePersistedArtworkItems
        self.seedLegacyUniversalWatchlist = seedLegacyUniversalWatchlist
        self.downloadState = downloadState
        self.performDownloadAction = performDownloadAction
        watchlistChangeObserver = NotificationCenter.default.addObserver(
            forName: .universalWatchlistDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.expectedSelfWatchlistNotifications > 0 {
                    self.expectedSelfWatchlistNotifications -= 1
                    return
                }
                self.membershipCache.removeAll(keepingCapacity: true)
                self.membershipRevision = nil
            }
        }
    }

    deinit {
        if let watchlistChangeObserver {
            NotificationCenter.default.removeObserver(watchlistChangeObserver)
        }
    }

    /// Intent changes refresh controls only. A durable change notification makes Home resolve
    /// every identity before the button can redraw.
    private func announceWatchlistIntentChanged() {
        NotificationCenter.default.post(
            name: .watchlistIntentDidChange,
            object: nil
        )
    }

    public func actions(for item: MediaItem, context: MediaItemActionContext) -> [MediaItemAction] {
        // Synthetic discovery IDs cannot address server actions. Keep actions for owned
        // titles that resolve to a library copy.
        let sources = additionalSources(item)
        let isExternalDiscovery = TitleClassifier.isDiscoveryRouting(item, identitySources: sources)
        guard !item.isUpcomingUnaired else { return [] }
        let capabilities = isExternalDiscovery
            ? ProviderCapabilities(
                supportsWatchState: false,
                supportsWatchlist: false,
                supportsMetadataRefresh: false
            )
            : capabilities(for: item.sourceAccountID)
        let universalEnabled = universalWatchlistEnabled()
        let trackerOnly = trackerOnlyWatchHistory()
        let history = trackerOnly && !isExternalDiscovery ? trackerHistory() : nil
        let actions = MediaItemActionCatalog.actions(
            for: item,
            supportsWatchState: capabilities.supportsWatchState || history?.enabled == true,
            supportsWatchlist: universalEnabled
                ? false
                : capabilities.supportsWatchlist,
            isWatchlisted: universalEnabled
                ? cachedWatchlistMembership(item)
                : nil,
            supportsMetadataRefresh: !isExternalDiscovery && refreshTarget(item, sources: sources) != nil,
            downloadState: isExternalDiscovery ? nil : downloadState(item),
            isDropped: droppedShows?.isDropped(item),
            trackerHistory: history,
            context: context
        )
        guard trackerOnly else { return actions }
        return actions.filter { action in
            if action == .removeFromContinueWatching {
                return context.isWatchHistoryRow && history?.canDismiss(item) == true
            }
            return MediaItemActionCatalog.supportsTrackerOnlyAction(action, item: item, history: history, context: context)
        }
    }

    public func watchlistAction(for item: MediaItem, context: MediaItemActionContext) -> MediaItemAction? {
        guard universalWatchlistEnabled() else {
            return actions(for: item, context: context)
                .first { $0 == .addToWatchlist || $0 == .removeFromWatchlist }
        }
        guard !item.isUpcomingUnaired else { return nil }
        return MediaItemActionCatalog.watchlistAction(
            for: item, supportsWatchlist: false, isWatchlisted: cachedWatchlistMembership(item)
        )
    }

    public func perform(_ action: MediaItemAction, on item: MediaItem, context: MediaItemActionContext) {
        if trackerOnlyWatchHistory(), action == .markUnwatched {
            var target = item
            if item.kind == .season { target.isPlayed = true }
            guard actions(for: target, context: context).contains(action),
                  let history = trackerHistory(), let source = provider(for: item),
                  source.trackerWatchHistory === history else { return }
            let namespace = activeNamespace()
            guard let remove = history.unwatchAction(for: item, seasonEpisodes: context.seasonEpisodes, validate: {
                guard self.trackerOnlyWatchHistory(), self.trackerHistory() === history,
                      self.activeNamespace() == namespace, self.provider(for: item)?.session == source.session else {
                    throw AppError.accessRestricted
                }
            }) else { return }
            let confirm = makeActionConfirmation()
            Task {
                do {
                    try await remove()
                    confirm()
                } catch {
                    PlozzLog.app.error("Could not remove all matching tracker watches")
                }
            }
            return
        }
        if trackerOnlyWatchHistory(), action == .removeFromContinueWatching {
            guard context.isWatchHistoryRow, actions(for: item, context: context).contains(action),
                  let history = provider(for: item)?.trackerWatchHistory else { return }
            Task {
                guard self.trackerOnlyWatchHistory(), self.provider(for: item)?.trackerWatchHistory === history else { return }
                do {
                    try await history.dismiss(item)
                } catch {
                    PlozzLog.app.error("Could not remove tracker playback from Continue Watching")
                    history.requestRefresh()
                }
            }
            return
        }
        guard !trackerOnlyWatchHistory() || MediaItemActionCatalog.supportsTrackerOnlyAction(action, item: item) else { return }
        switch action {
        case .markWatched, .markUnwatched, .markWatchedUpToHere:
            if action != .markUnwatched { droppedShows?.noteEpisodeWatched(item) }
            performWatchState(action, on: item, context: context)
        case .addToWatchlist, .removeFromWatchlist:
            performWatchlist(adding: action == .addToWatchlist, on: item)
        case .refreshMetadata:
            performRefresh(on: item)
        case .removeFromContinueWatching:
            performRemoveFromContinueWatching(on: item)
        case .dropShow, .undropShow:
            guard actions(for: item, context: context).contains(action),
                  droppedShows?.setDropped(action == .dropShow, for: item) != nil else { return }
            makeActionConfirmation()()
        case .startDownload, .pauseDownload, .resumeDownload, .removeDownload:
            performDownloadAction(action, item)
        case .goToSeason, .goToMovie, .goToEpisode, .browseFiles:
            break
        }
    }

    // MARK: - Watched state

    private func performWatchState(_ action: MediaItemAction, on item: MediaItem, context: MediaItemActionContext) {
        if trackerOnlyWatchHistory(), action == .markWatchedUpToHere || item.kind == .season || item.kind == .series {
            guard let account = item.sourceAccountID ?? primaryAccountID(),
                  let destination = scopedHistoryOutbox(activeNamespace()),
                  let provider = providerResolver(account) else {
                PlozzLog.app.error("Tracker episode selection unavailable")
                return
            }
            let confirm = makeActionConfirmation()
            Task {
                do {
                    let validate = {
                        try Task.checkCancellation()
                        guard self.trackerOnlyWatchHistory(), let current = self.scopedHistoryOutbox(self.activeNamespace()),
                              current.scope == destination.scope, current.outbox === destination.outbox,
                              self.providerResolver(account)?.session == provider.session else {
                            throw AppError.accessRestricted
                        }
                    }
                    try await WatchMutationFactory.markTrackerEpisodes(
                        item: item, context: context, accountID: account, provider: provider,
                        destination: destination, trackerEdits: trackerHistoryEdits, validate: validate
                    )
                    try validate()
                    confirm()
                } catch is CancellationError {
                    return
                } catch {
                    PlozzLog.app.error("Could not mark tracker episodes watched")
                }
            }
            return
        }
        switch action {
        case .markWatched, .markUnwatched:
            performPlayedToggle(played: action == .markWatched, on: item, action: action)
        case .markWatchedUpToHere:
            performMarkUpToHere(on: item, context: context)
        default:
            break
        }
    }

    private func performPlayedToggle(played: Bool, on item: MediaItem, action: MediaItemAction) {
        guard var mutation = WatchMutationFactory.playedToggle(
            item: item,
            played: played,
            primaryAccountID: primaryAccountID(),
            additionalSources: additionalSources(item),
            crossServerSync: crossServerWatchSyncEnabled()
        ) else { return }

        mutation.trackerEdits = trackerHistoryEdits(item, played, mutation.capturedAt)
        if trackerOnlyWatchHistory() {
            mutation.discardSourceDelivery()
            enqueueWatchMutation(mutation)
            return
        }
        var ids = Set(mutation.targets.map(\.itemID))
        ids.insert(item.id)
        // Plex rating keys can coincide across servers. Scope optimistic updates to the
        // exact account and item pairs targeted by the write.
        let scoped = Set(mutation.targets.map(\.id))
        MediaItemMutation(
            itemIDs: ids,
            scopedItemIDs: scoped,
            cascadesToSeasonEpisodes: item.kind == .season,
            played: played,
            resumePosition: 0,
            playedPercentage: played ? 1 : 0,
            item: item
        ).post()

        enqueueWatchMutation(mutation)
    }

    /// Dismissal clears progress with zero but leaves played unset. Removing a card says
    /// nothing about whether the viewer watched it.
    private func performRemoveFromContinueWatching(on item: MediaItem) {
        guard let mutation = WatchMutationFactory.removeFromContinueWatching(
            item: item,
            primaryAccountID: primaryAccountID(),
            additionalSources: additionalSources(item),
            crossServerSync: crossServerWatchSyncEnabled()
        ) else { return }

        var ids = Set(mutation.targets.map(\.itemID))
        ids.insert(item.id)
        let scoped = Set(mutation.targets.map(\.id))
        MediaItemMutation(
            itemIDs: ids,
            scopedItemIDs: scoped,
            historyDismissal: mutation.playbackObservation,
            resumePosition: 0,
            playedPercentage: 0
        ).post()

        enqueueWatchMutation(mutation)
    }

    /// Sibling episode IDs belong to this server and cannot be replayed against another
    /// server's library.
    private func performMarkUpToHere(on item: MediaItem, context: MediaItemActionContext) {
        guard let provider = provider(for: item), let watch = provider as? WatchStateProviding else { return }
        let confirm = makeActionConfirmation()
        let capturedAt = Date()
        let selection = WatchedThroughSelection(item: item, context: context)
        selection.mutation.post()
        Task {
            let permission = WatchMutationDeliveryAuthorization { @MainActor in
                guard !self.trackerOnlyWatchHistory(), provider.trackerWatchHistory?.enabled != true else {
                    throw WatchMutationAuthorizationError.denied
                }
            }
            do {
                try await selection.markPlayed(on: watch, capturedAt: capturedAt, authorization: permission)
                confirm()
            } catch WatchMutationAuthorizationError.denied {
                return
            } catch is CancellationError {
                return
            } catch {
                PlozzLog.app.error("Mark watched up to here failed on an item")
            }
        }
    }

    // MARK: - Watchlist

    private func performWatchlist(adding: Bool, on item: MediaItem) {
        let reportFailure = makeWatchlistFailureFeedback()
        if universalWatchlistEnabled() {
            let performUniversalWatchlist = self.performUniversalWatchlist
            let presentFeedback = self.presentUniversalWatchlistFeedback
            let beginFanOut = self.beginUniversalWatchlistFanOut
            // Acknowledge before the ledger write. The resulting Home rebuild can block
            // the main thread long enough for the toast to expire unseen.
            let feedback = Self.universalWatchlistFeedback(adding: adding)
            presentFeedback(feedback.icon, feedback.text)

            let key = Self.membershipKey(item)
            watchlistIntents[key] = adding
            watchlistFailureFeedback[key] = reportFailure
            announceWatchlistIntentChanged()

            guard !watchlistWriters.contains(key) else { return }
            watchlistWriters.insert(key)

            Task { @MainActor in
                defer {
                    self.watchlistWriters.remove(key)
                    self.watchlistFailureFeedback[key] = nil
                    self.announceWatchlistIntentChanged()
                }
                while let desired = self.watchlistIntents[key] {
                    self.expectedSelfWatchlistNotifications += 1
                    guard await performUniversalWatchlist(desired, item) else {
                        self.expectedSelfWatchlistNotifications -= 1
                        self.watchlistIntents[key] = nil
                        presentFeedback(
                            "exclamationmark.triangle.fill",
                            .watchlistUpdateFailed
                        )
                        self.watchlistFailureFeedback.removeValue(forKey: key)?()
                        return
                    }
                    // Advance the revision with the patched entry or the next
                    // card read will invalidate the entire cache.
                    self.membershipRevision = self.watchlistMembershipRevision()
                    self.membershipCache[key] = desired
                    beginFanOut(desired, item)

                    guard self.watchlistIntents[key] == desired else { continue }
                    self.watchlistFailureFeedback[key] = nil
                    if self.watchlistMembership(item) == desired {
                        self.watchlistIntents[key] = nil
                        return
                    }
                    // Bound the optimistic override so a lagging read cannot
                    // leave the control permanently detached from durable
                    // state.
                    Task { @MainActor in
                        try? await Task.sleep(
                            for: .seconds(Self.watchlistIntentGrace)
                        )
                        if self.watchlistIntents[key] == desired {
                            self.watchlistIntents[key] = nil
                            self.announceWatchlistIntentChanged()
                        }
                    }
                    return
                }
            }
            return
        }
        let targets = watchlistTargets(for: item)
        guard !targets.isEmpty else { return }

        var scoped = Set(unionedSourceRefs(for: item).map(\.id))
        if let account = item.sourceAccountID { scoped.insert("\(account):\(item.id)") }
        MediaItemMutation(itemIDs: [item.id], scopedItemIDs: scoped, favorite: adding).post()
        let changes = targets.map { target in
            target.item.sourceAccountID.flatMap(watchlistProviderChange)
        }
        Task {
            var anySucceeded = false
            for (target, change) in zip(targets, changes) {
                do {
                    try await target.provider.setWatchlisted(adding, item: target.item)
                    anySucceeded = true
                    change?.post()
                } catch {
                    PlozzLog.app.error("Watchlist \(adding ? "add" : "remove") failed on a provider")
                }

            }
            if !anySucceeded {
                MediaItemMutation(itemIDs: [item.id], scopedItemIDs: scoped, favorite: !adding).post()
                reportFailure()
            }
        }
    }

    private static func universalWatchlistFeedback(
        adding: Bool
    ) -> (icon: String, text: LocalizedStringResource) {
        if adding {
            return (
                "bookmark.fill",
                LocalizedStringResource(
                    "watchlist.feedback.added",
                    defaultValue: "Added to Watchlist",
                    comment: "Transient confirmation after a title is saved locally to the user's Watchlist."
                )
            )
        }
        return (
            "bookmark.slash",
            LocalizedStringResource(
                "watchlist.feedback.removed",
                defaultValue: "Removed from Watchlist",
                comment: "Transient confirmation after a title is removed locally from the user's Watchlist."
            )
        )
    }

    /// Favorites address server-local item IDs. Retarget every copy, including separate
    /// libraries on the same account that share an external ID.
    private func watchlistTargets(for item: MediaItem) -> [(provider: any WatchlistProviding, item: MediaItem)] {
        let refs = unionedSourceRefs(for: item)
        guard !refs.isEmpty else {
            let provider = providerResolver(item.sourceAccountID) as? WatchlistProviding
            return provider.map { [(provider: $0, item: item)] } ?? []
        }
        return refs.compactMap { ref in
            guard let provider = providerResolver(ref.accountID) as? WatchlistProviding else { return nil }
            return (provider: provider, item: item.selectingSource(ref))
        }
    }

    private func unionedSourceRefs(for item: MediaItem) -> [MediaSourceRef] {
        var refs = item.sources
        var seen = Set(refs.map(\.id))
        for ref in additionalSources(item)
        where seen.insert(ref.id).inserted {
            refs.append(ref)
        }
        return refs
    }

    // MARK: - Refresh metadata

    private struct RefreshTarget: Equatable {
        let account: String
        let id: String
        let library: String?
        let generation: Int
    }

    private func refreshTarget(_ item: MediaItem, sources: [MediaSourceRef]) -> RefreshTarget? {
        func target(_ account: String, _ id: String, _ library: String?) -> RefreshTarget? {
            guard !id.isEmpty, capabilities(for: account).supportsMetadataRefresh,
                  let generation = refreshGeneration(account, library) else { return nil }
            return RefreshTarget(account: account, id: id, library: library, generation: generation)
        }
        if item.locallyValidatedPlayableSource {
            guard let account = item.sourceAccountID ?? primaryAccountID() else { return nil }
            return target(account, item.id, item.libraryID)
        }
        guard item.hasPlayableLibraryTarget(additionalSources: sources) else { return nil }
        for source in sources where source.kind == item.kind {
            if let result = target(source.accountID, source.itemID, source.libraryID) { return result }
        }
        return nil
    }

    private func performRefresh(on item: MediaItem) {
        guard let target = refreshTarget(item, sources: additionalSources(item)),
              let refresher = providerResolver(target.account) as? MetadataRefreshing else { return }
        let namespace = activeNamespace()
        let session = refresher.session
        Task { [weak self] in
            guard let self, self.refreshGeneration(target.account, target.library) == target.generation else { return }
            do {
                let current = try await refresher.refreshMetadata(itemID: target.id)
                guard self.refreshGeneration(target.account, current.libraryID ?? target.library) == target.generation,
                      self.activeNamespace() == namespace, self.providerResolver(target.account)?.session == session,
                      self.refreshTarget(item, sources: self.additionalSources(item)) == target,
                      current.kind == item.kind, current.locallyValidatedPlayableSource else { return }
                var scoped: Set<String> = ["\(target.account):\(target.id)"]
                if let account = item.sourceAccountID { scoped.insert("\(account):\(item.id)") }
                let tagged = current.taggingSource(target.account)
                RefreshedArtwork.shared.refresh(item, from: tagged)
                MediaItemMutation(itemIDs: [item.id, target.id], scopedItemIDs: scoped,
                                  refreshedMetadata: tagged).post()
            } catch {
                PlozzLog.app.error("Refresh metadata failed for item \(item.id)")
            }
        }
    }

    // MARK: - Provider resolution

    private func provider(for item: MediaItem) -> (any MediaProvider)? {
        providerResolver(item.sourceAccountID)
    }

    private func capabilities(for account: String?) -> ProviderCapabilities {
        let key = account ?? "\u{0}primary"
        if let cached = capabilityCache[key] { return cached }
        guard let value = providerCapabilityResolver(account) else {
            return ProviderCapabilities(
                supportsWatchState: false,
                supportsWatchlist: false,
                supportsMetadataRefresh: false
            )
        }
        let resolved = ProviderCapabilities(
            supportsWatchState: value.supportsWatchState,
            supportsWatchlist: value.supportsWatchlist,
            supportsMetadataRefresh: value.supportsMetadataRefresh
        )
        capabilityCache[key] = resolved
        return resolved
    }

    public func invalidateAccountCaches() {
        capabilityCache.removeAll()
        membershipCache.removeAll()
        membershipRevision = nil
    }

    private func cachedWatchlistMembership(_ item: MediaItem) -> Bool {
        let key = Self.membershipKey(item)
        if let intent = watchlistIntents[key] { return intent }
        let revision = watchlistMembershipRevision()
        if membershipRevision != revision {
            membershipRevision = revision
            membershipCache.removeAll(keepingCapacity: true)
        }
        if let cached = membershipCache[key] { return cached }
        let resolved = watchlistMembership(item)
        membershipCache[key] = resolved
        return resolved
    }

    public func isWatchlisted(_ item: MediaItem) -> Bool {
        universalWatchlistEnabled()
            ? cachedWatchlistMembership(item)
            : item.isFavorite
    }

    public func isActivelyRemovingFromWatchlist(_ item: MediaItem) -> Bool {
        watchlistIntents[Self.membershipKey(item)] == false
    }

    public func durableWatchlistItems(
        from candidates: [MediaItem]
    ) -> [MediaItem] {
        universalWatchlistEnabled()
            ? resolveDurableWatchlist(candidates)
            : candidates.filter(\.isFavorite)
    }

    public func isDurableWatchlistPresentationReady() -> Bool {
        !universalWatchlistEnabled() || durableWatchlistPresentationReady()
    }

    public func durableWatchlistLoadingTargetCount() -> Int? {
        guard universalWatchlistEnabled() else { return nil }
        return durableWatchlistLoadingTarget()
    }

    public func rehydratePersistedArtwork(
        _ items: [MediaItem]
    ) -> [MediaItem] {
        rehydratePersistedArtworkItems(items)
    }

    public func seedLegacyWatchlist(_ items: [MediaItem]) async {
        guard universalWatchlistEnabled() else { return }
        await seedLegacyUniversalWatchlist(items)
    }
}

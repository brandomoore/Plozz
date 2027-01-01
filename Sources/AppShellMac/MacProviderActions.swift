#if os(macOS)
import CoreModels
import MDBListService
import MediaDownloads
import SharedRendering
import SwiftUI
import TrackerRuntime

struct MacProviderActions: View {
    let item: MediaItem
    var context: MediaItemActionContext = .none
    var isCurrent: @MainActor () -> Bool = { true }
    @Environment(MacSession.self) private var session

    var body: some View {
        if let root = session.library,
           let target = MacProviderActionTarget(item: item, root: root, session: session, context: context, isCurrent: isCurrent) {
            ForEach(target.actions) { action in
                if action.isSetApartInMenu { Divider() }
                Button {
                    Task {
                        do {
                            try await target.perform(action) { session.authorizesLinks(to: root) }
                        } catch {
                            guard !Task.isCancelled, !(error is CancellationError), (error as? AppError) != .cancelled,
                                  session.library === root, session.viewer === root.viewer,
                                  !session.switchingProfile, !session.needsUnlock else { return }
                            session.failure = (error as? AppError)?.userMessage ?? "Couldn’t update this title."
                        }
                    }
                } label: {
                    Label { Text(action.title) } icon: { Image(systemName: action.systemImage) }
                }
                .accessibilityIdentifier(action.id)
            }
        }
    }
}

struct MacDownloadMenuAction: View {
    let item: MediaItem
    var version: MediaVersion?
    @Binding var request: MacDownloadRequest?
    var isCurrent: @MainActor () -> Bool = { true }
    @Environment(MacSession.self) private var session

    var body: some View {
        let version = version ?? item.selectedVersion
        if let root = session.library,
           let target = MacProviderActionTarget(item: item, root: root, session: session, isCurrent: isCurrent),
           let downloads = target.downloads,
           let command = downloads.menuCommand(for: item, version: version) {
            let action = command.action
            let current = { @MainActor in target.downloads === downloads && downloads.canSave }
            Button(role: action.isDestructive ? .destructive : nil) {
                guard request == nil, target.downloads === downloads,
                      let latest = downloads.menuCommand(for: item, version: version), action == latest.action,
                      latest.record?.identityKey == command.record?.identityKey,
                      latest.record?.createdAt == command.record?.createdAt else { return }
                switch action {
                case .startDownload, .removeDownload:
                    request = MacDownloadRequest(downloads: downloads, item: item, version: version,
                                                 removal: latest.record, isCurrent: current)
                case .pauseDownload:
                    if let record = latest.record { Task { if current() { await downloads.pause(record) } } }
                case .resumeDownload:
                    if let record = latest.record { Task { if current() { await downloads.resume(record) } } }
                default: break
                }
            } label: {
                Label {
                    switch item.kind {
                    case .season: Text("Download Season")
                    case .series: Text("Download Show")
                    default: Text(action.title)
                    }
                } icon: { Image(systemName: action.systemImage) }
            }
            .accessibilityIdentifier(action.id)
            .disabled(request != nil)
        }
    }
}

private extension MacDownloads {
    func menuCommand(for item: MediaItem, version: MediaVersion?) -> (action: MediaItemAction, record: DownloadedMediaRecord?)? {
        if item.kind == .series || item.kind == .season { return canSave ? (.startDownload, nil) : nil }
        guard eligible(item, version: version) else { return nil }
        let record = detailRecord(for: item, version: version)
        return MediaItemActionCatalog.actions(for: item, supportsWatchState: false, downloadState: .some(record?.menuState))
            .first(where: \.isDownload).map { ($0, record) }
    }
}

@MainActor
struct MacProviderActionTarget {
    private let item: MediaItem
    private let context: MediaItemActionContext
    private let root: MacLibrary
    private let owner: MacLibrary
    private let isCurrent: @MainActor () -> Bool

    init?(item: MediaItem, root: MacLibrary, session: MacSession, context: MediaItemActionContext = .none,
          isCurrent: @escaping @MainActor () -> Bool) {
        self.init(item: item, root: root, context: context) {
            isCurrent() && session.library === root && session.viewer === root.viewer &&
                session.profileID == root.profileID && !session.switchingProfile && !session.needsUnlock &&
                session.unlockRequest == nil && !session.offlineMode
        }
    }

    init?(item: MediaItem, root: MacLibrary, context: MediaItemActionContext = .none,
          isCurrent: @escaping @MainActor () -> Bool) {
        guard let id = item.sourceAccountID, !id.isEmpty, let owner = root.source(id),
              owner.viewer === root.viewer, Self.isLibraryItem(item) else { return nil }
        self.item = item
        self.context = context
        self.root = root
        self.owner = owner
        self.isCurrent = isCurrent
    }

    private static func isLibraryItem(_ item: MediaItem) -> Bool {
        !item.id.isEmpty && item.locallyValidatedPlayableSource && !item.opensExternalSource &&
            !item.isUpcomingUnaired && !item.isExtra && !item.isTrailer && !item.isYouTubeTrailer &&
            (item.kind != .episode || (item.id != item.seriesID && item.id != item.seasonID))
    }

    private var active: Bool {
        isCurrent() && root.source(item.sourceAccountID) === owner &&
            root.discoveryScope.allows(accountID: owner.account.id, libraryID: item.libraryID)
    }

    var downloads: MacDownloads? { active ? owner.downloads : nil }

    private var trackerOnly: Bool {
        owner.playback.trackerWatchHistory.enabled || owner.provider.trackerWatchHistory?.enabled == true
    }

    private var canMarkThrough: Bool {
        guard item.kind == .episode, trackerOnly || owner.provider is any WatchStateProviding,
              trackerOnly || context.precedingContainerIDs.isEmpty,
              let end = context.orderedSiblings.firstIndex(where: { $0.id == item.id }) else { return false }
        let scope = root.discoveryScope
        return context.orderedSiblings[...end].allSatisfy { episode in
            episode.kind == .episode && Self.isLibraryItem(episode) && episode.sourceAccountID == item.sourceAccountID &&
                episode.seriesID == item.seriesID && episode.seasonID == item.seasonID &&
                scope.allows(accountID: owner.account.id, libraryID: episode.libraryID)
        }
    }

    var actions: [MediaItemAction] {
        guard active else { return [] }
        let history = owner.playback.trackerWatchHistory
        let trackerUnwatch = history.enabled && !context.isWatchHistoryRow && item.isPlayed && owner.provider is any WatchStateProviding
        let canMarkTrackerBatch = trackerOnly && [.season, .series].contains(item.kind)
        let supportsWatchState = trackerOnly
            ? owner.trackers != nil && (trackerUnwatch || canMarkThrough || canMarkTrackerBatch)
            : canMarkThrough
        return MediaItemActionCatalog.actions(
            for: item, supportsWatchState: supportsWatchState,
            supportsMetadataRefresh: owner.provider is any MetadataRefreshing,
            isDropped: DroppedShowsModel.shared.isDropped(item), trackerHistory: history, context: context
        ).filter { action in
            guard !trackerOnly || MediaItemActionCatalog.supportsTrackerOnlyAction(
                action, item: item, history: history, context: context
            ) else {
                return false
            }
            switch action {
            case .markWatched: return canMarkTrackerBatch
            case .markUnwatched: return trackerUnwatch
            case .markWatchedUpToHere, .refreshMetadata, .dropShow, .undropShow: return true
            default: return false
            }
        }
    }

    func perform(_ action: MediaItemAction, authorized: @escaping @MainActor () -> Bool) async throws {
        try Task.checkCancellation()
        guard actions.contains(action), owner.authorized, authorized() else { throw AppError.accessRestricted }
        if action == .markUnwatched {
            let validate = { @MainActor in
                guard active, authorized(), owner.authorized, owner.playback.trackerWatchHistory.enabled else {
                    throw AppError.accessRestricted
                }
            }
            let permission = WatchMutationDeliveryAuthorization { try await validate() }
            try await WatchMutationDeliveryAuthorization.$current.withValue(permission) {
                try await owner.setPlayed(false, for: item)
            }
            return
        }
        if trackerOnly, action == .markWatched || action == .markWatchedUpToHere {
            guard let trackers = owner.trackers else { throw AppError.accessRestricted }
            let scope = trackers.watchMutationServerScope
            let visibility = root.discoveryScope
            try await WatchMutationFactory.markTrackerEpisodes(
                item: item, context: context, accountID: owner.account.id, provider: owner.provider,
                destination: (scope, trackers.reconciler),
                trackerEdits: { trackers.services.historyEdits(item: $0, watched: $1, at: $2) }
            ) {
                try Task.checkCancellation()
                guard active, authorized(), owner.authorized, trackerOnly, trackers.authorized,
                      root.discoveryScope == visibility, trackers.watchMutationServerScope == scope else {
                    throw AppError.accessRestricted
                }
            }
            return
        }
        switch action {
        case .dropShow, .undropShow:
            DroppedShowsModel.shared.setDropped(action == .dropShow, for: item)
        case .refreshMetadata:
            guard let refresher = owner.provider as? any MetadataRefreshing else { throw AppError.accessRestricted }
            let scope = root.discoveryScope
            let session = refresher.session
            let current = try await refresher.refreshMetadata(itemID: item.id)
            guard active, authorized(), owner.authorized, root.discoveryScope == scope,
                  owner.provider.session == session else { throw AppError.accessRestricted }
            guard current.kind == item.kind, current.locallyValidatedPlayableSource,
                  scope.allows(accountID: owner.account.id, libraryID: current.libraryID ?? item.libraryID)
            else { throw AppError.accessRestricted }
            let tagged = current.taggingSource(owner.account.id)
            let mutation = MediaItemMutation(itemIDs: [item.id], scopedItemIDs: ["\(owner.account.id):\(item.id)"],
                                             refreshedMetadata: tagged)
            owner.recordRefresh(mutation)
            root.artwork.refreshed.refresh(item, from: tagged)
            if root !== owner { owner.artwork.refreshed.refresh(item, from: tagged) }
            owner.revision = UUID()
            if root !== owner { root.revision = UUID() }
            for model in owner.rowBrowsers.allObjects where model.scopeIsCurrent {
                guard active, authorized(), owner.authorized, root.discoveryScope == scope else { throw AppError.accessRestricted }
                await model.applyMutation(mutation)
            }
        case .markWatchedUpToHere:
            guard let watch = owner.provider as? any WatchStateProviding else { throw AppError.accessRestricted }
            let scope = root.discoveryScope
            let validate = { @MainActor in
                try Task.checkCancellation()
                guard active, root.discoveryScope == scope, owner.authorized, authorized(), !trackerOnly else {
                    throw AppError.accessRestricted
                }
            }
            let permission = WatchMutationDeliveryAuthorization { try await validate() }
            let selection = WatchedThroughSelection(item: item, context: context)
            defer {
                if active, root.discoveryScope == scope, owner.authorized, authorized() {
                    owner.revision = UUID()
                    if root !== owner { root.revision = UUID() }
                }
            }
            try await selection.markPlayed(on: watch, capturedAt: Date(), authorization: permission)
            for model in owner.rowBrowsers.allObjects where model.scopeIsCurrent {
                try validate()
                await model.applyMutation(selection.mutation)
            }
        default: throw AppError.accessRestricted
        }
    }
}
#endif

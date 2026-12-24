#if os(macOS)
import CoreModels
import MediaDownloads
import SharedRendering
import SwiftUI

extension MacSession {
    func titleAction(for item: MediaItem, provider: (any MediaTitleActionProviding)?) -> MediaTitleAction? {
        guard let provider, let root = library, root.active, viewer === root.viewer,
              !switchingProfile, !offlineMode, let action = provider.action(for: item) else { return nil }
        if let id = item.sourceAccountID {
            guard root.source(id)?.active == true,
                  root.discoveryScope.allows(accountID: id, libraryID: item.libraryID) else { return nil }
        }
        return MediaTitleAction(scope: action.scope, title: action.title, symbol: action.symbol) { [weak self, weak root] in
            guard let self, let root, !switchingProfile, !offlineMode, authorizesLinks(to: root) else { return }
            if let id = item.sourceAccountID {
                guard root.source(id)?.authorized == true,
                      root.discoveryScope.allows(accountID: id, libraryID: item.libraryID) else { return }
            }
            action.perform()
        }
    }
}

struct MacTitleMenuAction: View {
    let item: MediaItem
    var isCurrent: @MainActor () -> Bool = { true }
    @Environment(MacSession.self) private var session
    @Environment(\.mediaTitleActions) private var titleActions

    var body: some View {
        if isCurrent(), let action = session.titleAction(for: item, provider: titleActions) {
            Button { if isCurrent() { action.perform() } } label: {
                Label(action.title, systemImage: action.symbol)
            }
        }
    }
}

struct MacProviderActions: View {
    let item: MediaItem
    var context: MediaItemActionContext = .none
    var isCurrent: @MainActor () -> Bool = { true }
    @Environment(MacSession.self) private var session

    var body: some View {
        MacTitleMenuAction(item: item, isCurrent: isCurrent)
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
        // Containers use the bulk picker, never a single file's transfer state.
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
        guard item.kind == .episode, owner.provider is any WatchStateProviding,
              context.precedingContainerIDs.isEmpty,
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
        return MediaItemActionCatalog.actions(
            for: item, supportsWatchState: canMarkThrough,
            supportsMetadataRefresh: owner.provider is any MetadataRefreshing,
            isDropped: DroppedShowsModel.shared.isDropped(item), context: context
        ).filter { action in
            switch action {
            case .markWatchedUpToHere, .refreshMetadata:
                !trackerOnly || MediaItemActionCatalog.supportsTrackerOnlyAction(action, item: item)
            case .dropShow, .undropShow: true
            default: false
            }
        }
    }

    func perform(_ action: MediaItemAction, authorized: @escaping @MainActor () -> Bool) async throws {
        try Task.checkCancellation()
        guard actions.contains(action), owner.authorized, authorized() else { throw AppError.accessRestricted }
        switch action {
        case .dropShow, .undropShow:
            DroppedShowsModel.shared.setDropped(action == .dropShow, for: item)
        case .refreshMetadata:
            guard let refresher = owner.provider as? any MetadataRefreshing else { throw AppError.accessRestricted }
            // Acceptance only queues server work. Don't reload or claim the new metadata is ready.
            try await refresher.refreshMetadata(itemID: item.id)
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

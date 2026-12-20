#if os(macOS)
import CoreModels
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
           let target = MacProviderActionTarget(item: item, root: root, context: context, isCurrent: {
               isCurrent() && session.library === root && session.viewer === root.viewer &&
                   session.profileID == root.profileID && !session.switchingProfile && !session.needsUnlock &&
                   session.unlockRequest == nil && !session.offlineMode
           }) {
            ForEach(target.actions) { action in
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

@MainActor
struct MacProviderActionTarget {
    private let item: MediaItem
    private let context: MediaItemActionContext
    private let root: MacLibrary
    private let owner: MacLibrary
    private let isCurrent: @MainActor () -> Bool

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
            supportsMetadataRefresh: owner.provider is any MetadataRefreshing, context: context
        ).filter { action in
            (action == .markWatchedUpToHere || action == .refreshMetadata) &&
                (!trackerOnly || MediaItemActionCatalog.supportsTrackerOnlyAction(action, item: item))
        }
    }

    func perform(_ action: MediaItemAction, authorized: @escaping @MainActor () -> Bool) async throws {
        try Task.checkCancellation()
        guard actions.contains(action), owner.authorized, authorized() else { throw AppError.accessRestricted }
        switch action {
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

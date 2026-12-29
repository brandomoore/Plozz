#if os(macOS)
import AppKit
import CoreModels
import HomeBrowseKit
import SharedRendering
import SwiftUI

struct MacContinueWatchingActions: View {
    let item: MediaItem
    let openDetails: () -> Void
    @Binding var download: MacDownloadRequest?
    @Environment(MacSession.self) private var session
    @Environment(\.locale) private var locale

    var body: some View {
        if let root = session.library,
           let target = MacContinueWatchingTarget(item: item, root: root, isCurrent: { [session] in
               session.library === root && session.unlockRequest == nil && session.profileID == root.profileID
           }) {
            Button("Details", systemImage: "info.circle") {
                if target.isActive { openDetails() }
            }
            .accessibilityIdentifier("continue-watching-details")
            if target.playable {
                Button("Play", systemImage: "play.fill") {
                    if target.isActive { session.play(item) }
                }
                .accessibilityIdentifier("continue-watching-play")
                if item.hasVisiblePlaybackProgress {
                    Button("Start Over", systemImage: "arrow.counterclockwise") {
                        if target.isActive { session.play(item, restart: true) }
                    }
                    .accessibilityIdentifier("continue-watching-start-over")
                }
            }
            if let show = target.show {
                NavigationLink(value: MacTitleRoute(item: show)) {
                    actionLabel(.goToSeason)
                }
                .accessibilityIdentifier(MediaItemAction.goToSeason.id)
            }
            if target.needsWatchlistLookup {
                Button {
                    perform(.resolveWatchlist, on: target)
                } label: {
                    Label { Text(HomeGlobalRow.watchlist.title) } icon: { Image(systemName: "bookmark") }
                }
                .accessibilityIdentifier("continue-watching-watchlist")
            }
            let actions = target.actions
            ForEach(actions.filter { !$0.isSetApartInMenu }) { actionButton($0, on: target) }
            MacDownloadMenuAction(item: item, request: $download)
            MacProviderActions(item: item)
            ForEach(actions.filter(\.isSetApartInMenu)) { action in
                Divider()
                actionButton(action, on: target)
            }
        }
    }

    private func actionButton(_ action: MediaItemAction, on target: MacContinueWatchingTarget) -> some View {
        Button { perform(.action(action), on: target) } label: { actionLabel(action) }
            .accessibilityIdentifier(action.id)
    }

    private func actionLabel(_ action: MediaItemAction) -> some View {
        Label { Text(action.title) } icon: { Image(systemName: action.systemImage) }
    }

    private func perform(_ command: MacContinueWatchingTarget.Command, on target: MacContinueWatchingTarget) {
        let window = NSApp.keyWindow
        Task {
            do {
                try await target.perform(command) { action, subject in
                    guard let window, window.isVisible, window.attachedSheet == nil else { return false }
                    let alert = NSAlert()
                    alert.messageText = session.spoilers.title(for: subject)
                    if action == .removeFromContinueWatching {
                        alert.informativeText = LocalizedStringResource("Jellyfin will clear any saved playback position.").macString(locale: locale)
                    }
                    let cancel = alert.addButton(withTitle: LocalizedStringResource("Cancel").macString(locale: locale))
                    cancel.keyEquivalent = "\u{1b}"
                    alert.addButton(withTitle: action.title.macString(locale: locale))
                    return await alert.beginSheetModal(for: window) == .alertSecondButtonReturn
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), (error as? AppError) != .cancelled,
                      target.isActive else { return }
                session.failure = (error as? AppError)?.userMessage ?? "Couldn’t update this title."
            }
        }
    }
}

@MainActor
struct MacContinueWatchingTarget {
    enum Command {
        case action(MediaItemAction)
        case resolveWatchlist
    }

    private let item: MediaItem
    private let root: MacLibrary
    private let owner: MacLibrary
    private let isCurrent: @MainActor () -> Bool

    init?(item: MediaItem, root: MacLibrary, isCurrent: @escaping @MainActor () -> Bool) {
        guard isCurrent(), let id = item.sourceAccountID, !id.isEmpty, !item.id.isEmpty,
              let owner = root.source(id), owner.profileID == root.profileID else { return nil }
        // Merged Home cards combine progress and favorite flags across accounts.
        // The menu edits only the provider backing this particular card.
        if let source = item.sources.first(where: { $0.accountID == id && $0.itemID == item.id }),
           item.locallyValidatedPlayableSource, !item.opensExternalSource {
            self.item = item.selectingSource(source)
        } else {
            self.item = item
        }
        self.root = root
        self.owner = owner
        self.isCurrent = isCurrent
    }

    var isActive: Bool {
        isCurrent() && root.source(item.sourceAccountID) === owner && owner.authorized
    }

    var playable: Bool {
        [.movie, .episode, .video].contains(item.kind)
            && item.locallyValidatedPlayableSource && !item.opensExternalSource && !item.isUpcomingUnaired
            && (item.kind != .episode || (item.id != item.seriesID && item.id != item.seasonID))
    }

    var show: MediaItem? {
        item.kind == .episode ? SeriesEpisodeEntry.parent(for: item) : nil
    }

    var actions: [MediaItemAction] {
        guard playable else { return [] }
        return MediaItemActionCatalog.actions(
            for: item, supportsWatchState: owner.provider is any WatchStateProviding || owner.playback.trackerWatchHistory.enabled,
            supportsWatchlist: owner.canToggleFavorite(item), isWatchlisted: owner.universal?.universalWatchlistMembership(item),
            context: .init(isWatchHistoryRow: true)
        ).filter { action in
            if action == .removeFromContinueWatching, owner.playback.trackerWatchHistory.enabled {
                return owner.playback.trackerWatchHistory.canDismiss(item)
            }
            guard !owner.playback.trackerWatchHistory.enabled || MediaItemActionCatalog.supportsTrackerOnlyAction(action, item: item)
            else { return false }
            return switch action {
            case .markWatched, .markUnwatched, .addToWatchlist, .removeFromWatchlist: true
            case .removeFromContinueWatching:
                owner.provider is any ContinueWatchingRemovable && (item.kind != .episode || owner.supportsEpisodeDismissal)
            default: false
            }
        }
    }

    var needsWatchlistLookup: Bool {
        guard playable, owner.supportsFavorites else { return false }
        if show != nil { return true }
        return item.kind == .movie && item.providerIDs["PlexGuid"] != nil && !owner.canToggleFavorite(item)
    }

    private func validate() throws {
        try Task.checkCancellation()
        guard isActive else { throw AppError.accessRestricted }
    }

    func perform(_ command: Command, confirm: @MainActor (MediaItemAction, MediaItem) async -> Bool) async throws {
        try validate()
        let permission = WatchMutationDeliveryAuthorization { try await validate() }
        try await WatchMutationDeliveryAuthorization.$current.withValue(permission) {
            switch command {
            case .resolveWatchlist:
                guard needsWatchlistLookup else { throw AppError.accessRestricted }
                let subject = try await owner.heroWatchlistItem(item)
                try validate()
                guard let action = MediaItemActionCatalog.watchlistAction(for: subject, supportsWatchlist: true),
                      await confirm(action, subject) else { return }
                try validate()
                try await owner.toggle(subject, favorite: true)
            case .action(let action):
                guard actions.contains(action) else { throw AppError.accessRestricted }
                switch action {
                case .markWatched, .markUnwatched:
                    try await owner.setPlayed(action == .markWatched, for: item)
                case .removeFromContinueWatching:
                    if owner.playback.trackerWatchHistory.enabled {
                        try await owner.playback.trackerWatchHistory.dismiss(item)
                        try validate()
                        owner.revision = UUID()
                        break
                    }
                    guard let remover = owner.provider as? any ContinueWatchingRemovable else { throw AppError.accessRestricted }
                    if owner.provider.kind == .jellyfin {
                        guard await confirm(action, item) else { return }
                        try validate()
                    }
                    if let trackers = owner.trackers {
                        try await trackers.dismissFromHistory(item)
                    } else {
                        guard !owner.playback.trackerWatchHistory.enabled else { throw AppError.accessRestricted }
                        try await remover.removeFromContinueWatching(itemID: item.id)
                    }
                    try validate()
                    owner.revision = UUID()
                case .addToWatchlist, .removeFromWatchlist:
                    try await owner.toggle(item, favorite: true)
                default: throw AppError.accessRestricted
                }
            }
            if root !== owner {
                try validate()
                root.revision = UUID()
            }
        }
    }
}
#endif

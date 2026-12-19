#if os(macOS)
import CoreModels
import EnginePlozzigenMac
import SeerService
import SwiftUI
import TrackerRuntime

@MainActor
final class MacCinemaMovieActions {
    let model: CinemaPreviewActionModel
    let bookmark: MacCinemaBookmark
    let seer: SeerService?
    var interacting: Bool { model.interacting }

    init?(advertised: MediaItem, session: MacSession, clip: MacPlayer, isCurrent: @escaping @MainActor () -> Bool) {
        guard let root = session.library, let owner = root.source(advertised.sourceAccountID),
              session.viewer === root.viewer, owner.viewer === root.viewer, session.activeProfile?.isKids == false else { return nil }
        let scope = root.discoveryScope
        let profile = session.activeProfile
        let current = { @MainActor [weak session, weak root, weak owner] in
            guard isCurrent(), let session, let root, let owner, session.activeProfile == profile,
                  !session.switchingProfile, !session.offlineMode, session.library === root, session.viewer === root.viewer,
                  root.source(advertised.sourceAccountID) === owner, owner.authorized, root.discoveryScope == scope
            else { return false }
            return advertised.sourceAccountID.map { scope.allows(accountID: $0, libraryID: advertised.libraryID) } ?? true
        }
        let discovery = root.viewer.discovery
        let service = !advertised.locallyValidatedPlayableSource && discovery?.authorized == true ? discovery?.seer : nil
        let bookmark = MacCinemaBookmark(owner: owner, root: root, isCurrent: current)
        guard let model = CinemaPreviewActionModel(
            advertised: advertised, handler: bookmark, seer: service,
            identitySources: { [weak root] item in root?.homeIdentitySources(item) ?? [] },
            multipleProfiles: { [weak session] in (session?.roster.count ?? 0) > 1 },
            isCurrent: current, setInteracting: { [weak clip] in clip?.setPreviewInteraction($0) }
        ) else { return nil }
        self.bookmark = bookmark
        self.model = model
        seer = service
    }
}

@MainActor @Observable
final class MacCinemaBookmark: MediaItemActionHandling {
    private weak var owner: MacLibrary?
    private weak var root: MacLibrary?
    private let isCurrent: @MainActor () -> Bool
    private var resolved: MediaItem?
    private var resolvedRevision: Revision?
    private(set) var failed = false
    private(set) var pending: (item: MediaItem, revision: Revision)?

    struct Revision: Equatable {
        let root: UUID?
        let owner: UUID?
    }

    var revision: Revision { Revision(root: root?.revision, owner: owner?.revision) }

    init(owner: MacLibrary, root: MacLibrary, isCurrent: @escaping @MainActor () -> Bool) {
        self.owner = owner
        self.root = root
        self.isCurrent = isCurrent
    }

    func load(_ item: MediaItem) async {
        guard isCurrent(), let owner, owner.supportsFavorites,
              owner.universal != nil || owner.provider.kind != .plex || item.providerIDs["PlexGuid"] != nil,
              item.sourceAccountID == owner.account.id || owner.canToggleFavorite(item) else { return }
        let revision = revision
        failed = false
        do {
            let candidate = try await owner.heroWatchlistItem(item)
            guard !Task.isCancelled, isCurrent(), self.revision == revision, item.id == candidate.id else { return }
            resolved = candidate
            resolvedRevision = revision
        } catch {
            guard !Task.isCancelled, isCurrent(), self.revision == revision else { return }
            resolved = nil
            failed = (error as? AppError)?.interruptsAccountReads != true
        }
    }

    func actions(for item: MediaItem, context: MediaItemActionContext) -> [MediaItemAction] {
        guard isCurrent(), let owner, let resolved, resolvedRevision == revision, item.id == resolved.id,
              item.sourceAccountID == resolved.sourceAccountID, owner.canToggleFavorite(resolved),
              let action = MediaItemActionCatalog.watchlistAction(
                for: resolved, supportsWatchlist: owner.supportsFavorites,
                isWatchlisted: owner.universal?.universalWatchlistMembership(resolved)
              ) else { return [] }
        return [action]
    }

    func perform(_ action: MediaItemAction, on item: MediaItem, context: MediaItemActionContext) {
        guard pending == nil, var change = resolved, actions(for: item, context: context).contains(action) else { return }
        change.isFavorite = action == .removeFromWatchlist
        pending = (change, revision)
    }

    func save() async {
        guard let (item, revision) = pending else { return }
        defer { self.pending = nil }
        guard !Task.isCancelled, isCurrent(), self.revision == revision, let root, let owner else { return }
        guard actions(for: item, context: .none).first == (item.isFavorite ? .removeFromWatchlist : .addToWatchlist)
        else { return }
        do {
            let permission = WatchMutationDeliveryAuthorization { [weak self] in
                guard await self?.isCurrent() == true else { throw AppError.accessRestricted }
            }
            try await WatchMutationDeliveryAuthorization.$current.withValue(permission) {
                try await owner.toggle(item, favorite: true)
            }
            guard !Task.isCancelled, isCurrent() else { return }
            if owner !== root { root.revision = UUID() }
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            resolved = nil
            failed = true
        }
    }
}

struct MacCinemaActionBar: View {
    let actions: MacCinemaMovieActions
    @State private var retryStatus = UUID()
    @State private var retryBookmark = UUID()
    @State private var receipt: LocalizedStringResource?

    var body: some View {
        let model = actions.model
        let bookmark = actions.bookmark
        let submission = model.submission
        let scope = model.requestScope
        HStack {
            if model.isCurrent() {
                if let action = model.watchlistAction {
                    Button {
                        model.performWatchlist(action)
                    } label: {
                        Label("Watchlist", systemImage: action == .removeFromWatchlist ? "bookmark.fill" : "bookmark")
                    }
                    .accessibilityLabel(Text(action.title))
                    .accessibilityValue(action == .removeFromWatchlist ? Text("In Watchlist") : Text("Not in Watchlist"))
                    .accessibilityIdentifier("player-cinema-watchlist")
                    .disabled(bookmark.pending != nil || actions.interacting)
                } else if bookmark.failed {
                    Button("Retry Watchlist", systemImage: "arrow.clockwise") { retryBookmark = UUID() }
                        .disabled(actions.interacting)
                }
                if let receipt {
                    Label { Text(receipt) } icon: { Image(systemName: "checkmark") }
                } else if model.canRequest {
                    Button(action: model.beginRequest) {
                        Label { Text(model.requestTitle) } icon: { Image(systemName: "plus.circle") }
                    }
                    .accessibilityIdentifier("player-cinema-request")
                    .disabled(actions.interacting || actions.seer?.requestPickerID != nil)
                } else if model.availabilityFailed, scope != nil {
                    Button("Refresh status", systemImage: "arrow.clockwise") { retryStatus = UUID() }
                }
            }
        }
        .task(id: Membership(revision: bookmark.revision, retry: retryBookmark)) { await bookmark.load(model.item) }
        .task(id: bookmark.pending != nil) { await bookmark.save() }
        .task(id: Availability(scope: scope, retry: retryStatus)) {
            receipt = nil
            await model.refreshAvailability()
        }
        .task(id: submission) {
            guard let submission else { return }
            if let message = await model.submit(submission), !Task.isCancelled { receipt = message }
        }
        .task(id: receipt) {
            guard receipt != nil else { return }
            try? await Task.sleep(for: .milliseconds(1_600))
            if !Task.isCancelled { receipt = nil }
        }
        .modifier(MacRequestDestination(seer: actions.seer, submitting: submission != nil, isCurrent: model.isCurrent))
        .alert("Request as Administrator?", isPresented: Binding(
            get: { model.confirmation != nil }, set: { if !$0, model.confirmation != nil { model.dismiss() } }
        )) {
            Button("Request as Administrator") { model.confirm() }
            Button("Cancel", role: .cancel) { model.dismiss() }
        } message: {
            Text("This profile isn’t linked to a Seerr user. The request will use the unrestricted administrator account.")
        }
        .alert("Request Failed", isPresented: Binding(
            get: { model.failure != nil }, set: { if !$0, model.failure != nil { model.dismiss() } }
        )) {
            Button("OK", role: .cancel) { model.dismiss() }
        } message: {
            if let failure = model.failure { Text(failure) }
        }
        .onDisappear { model.dismiss() }
    }

    private struct Availability: Equatable {
        let scope: CinemaPreviewActionModel.RequestScope?
        let retry: UUID
    }

    private struct Membership: Equatable {
        let revision: MacCinemaBookmark.Revision
        let retry: UUID
    }
}
#endif

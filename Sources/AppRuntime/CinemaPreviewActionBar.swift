#if canImport(SwiftUI) && canImport(AVFoundation)
import CoreModels
import CoreUI
import FeaturePlayback
import SeerService
import SwiftUI

public struct CinemaPreviewActionBar: View {
    @Environment(\.themePalette) private var palette
    @State private var model: CinemaPreviewActionModel
    @State private var membershipRevision = 0
    private let status: TransientStatusPresenter?

    private init(model: CinemaPreviewActionModel, status: TransientStatusPresenter?) {
        _model = State(initialValue: model)
        self.status = status
    }

    public static func factory(
        profileID: String, profiles: ProfilesModel?, accounts: AccountsProvidersModel,
        isAuthorized: @escaping @MainActor () -> Bool,
        identitySources: @escaping @MainActor (MediaItem) -> [MediaSourceRef],
        handler: any MediaItemActionHandling, seer: SeerService, status: TransientStatusPresenter?
    ) -> CinemaPreviewSession.Actions {
        guard let profiles else { return { _, _ in AnyView(EmptyView()) } }
        let generation = profiles.selectionGeneration
        let lockRevision = profiles.activeProfile.effectiveLockRevision
        let kidsRevision = profiles.activeProfile.effectiveKidsProfileRevision
        let signIn = accounts.activeSignInGeneration
        let scope = accounts.watchMutationServerScope
        return { advertised, setInteracting in
            let accountID = advertised.sourceAccountID
            guard let model = CinemaPreviewActionModel(
                advertised: advertised, handler: handler, seer: seer, identitySources: identitySources,
                multipleProfiles: { profiles.profiles.count > 1 },
                isCurrent: {
                    isAuthorized() && profiles.activeProfileID == profileID
                        && profiles.selectionGeneration == generation && !profiles.activeProfile.isKids
                        && profiles.activeProfile.effectiveLockRevision == lockRevision
                        && profiles.activeProfile.effectiveKidsProfileRevision == kidsRevision
                        && accounts.hasResolvedAccounts && accounts.activeSignInGeneration == signIn
                        && accounts.watchMutationServerScope == scope
                        && accountID.map(accounts.activeAccountIDs.contains) != false
                },
                setInteracting: setInteracting
            ) else { return AnyView(EmptyView()) }
            return AnyView(CinemaPreviewActionBar(model: model, status: status)
                .id(SeasonRequestState.itemKey(for: advertised)))
        }
    }

    public var body: some View {
        if model.isCurrent() {
            let _ = membershipRevision
            let submission = model.submission
            HStack {
                watchlistButton
                if model.canRequest {
                    MediaRequestButton(isSubmitting: submission != nil) {
                        model.beginRequest()
                    } label: { loading in
                        Label {
                            #if os(iOS)
                            Text("Request")
                            #else
                            Text(model.requestTitle)
                            #endif
                        } icon: {
                            ActionProgressIcon(systemName: "plus.circle", isLoading: loading)
                        }
                        .lineLimit(1)
                    }
                    .plozzInlineActionButton()
                    .accessibilityLabel(Text(model.requestTitle))
                    .accessibilityIdentifier("player-cinema-request")
                }
            }
            .tint(palette.accent)
            #if !os(iOS)
            .overlay(alignment: .top) {
                if let status {
                    TransientStatusView(presenter: status, palette: palette)
                        .fixedSize()
                        .padding(.bottom, TransientStatusLayout.controlSpacing)
                        .alignmentGuide(.top) { $0[.bottom] }
                }
            }
            #endif
            .alert("Request as Administrator?", isPresented: Binding(
                get: { model.confirmation != nil },
                set: { if !$0, model.confirmation != nil { model.dismiss() } }
            )) {
                Button("Request as Administrator") { model.confirm() }
                Button("Cancel", role: .cancel) { model.dismiss() }
            } message: {
                Text("This profile isn’t linked to a Seerr user. The request will use the unrestricted administrator account.")
            }
            .alert("Request Failed", isPresented: Binding(
                get: { model.failure != nil },
                set: { if !$0, model.failure != nil { model.dismiss() } }
            )) {
                Button("OK", role: .cancel) { model.dismiss() }
            } message: {
                if let failure = model.failure { Text(failure) }
            }
            .task(id: model.requestScope) { await model.refreshAvailability() }
            .task(id: submission) {
                if let submission, let message = await model.submit(submission) {
                    status?.present(icon: "checkmark", text: message)
                }
            }
            .onDisappear { model.dismiss() }
            .onReceive(NotificationCenter.default.publisher(for: .watchlistIntentDidChange)) { _ in
                membershipRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: .universalWatchlistDidChange)) { _ in
                membershipRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: .universalWatchlistCacheDidLoad)) { _ in
                membershipRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: .identityIndexDidUpdate)) { _ in
                if !model.item.locallyValidatedPlayableSource { membershipRevision &+= 1 }
            }
            .onReceive(NotificationCenter.default.publisher(for: .mediaItemDidMutate)) { notification in
                if let mutation = MediaItemMutation.from(notification) { model.apply(mutation) }
            }
        }
    }

    @ViewBuilder private var watchlistButton: some View {
        if let action = model.watchlistAction {
            let saved = action == .removeFromWatchlist
            Button {
                model.performWatchlist(action)
            } label: {
                Label("Watchlist", systemImage: saved ? "bookmark.fill" : "bookmark")
            }
            #if os(iOS)
            .plozzInlineActionButton(iconOnly: true)
            #else
            .plozzInlineActionButton()
            #endif
            .accessibilityLabel(Text(action.title))
            .accessibilityValue(saved ? Text("In Watchlist") : Text("Not in Watchlist"))
            .accessibilityIdentifier("player-cinema-watchlist")
        }
    }
}
#endif

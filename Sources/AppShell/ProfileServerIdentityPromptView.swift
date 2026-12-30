#if canImport(SwiftUI)
import CoreModels
import CoreUI
import FeatureProfiles
import SwiftUI

/// Back must decline server access because an unbound server uses the owner's watchlist. Even a
/// lone Plex user can require a PIN.
struct ProfileServerIdentityPromptView: View {
    let appState: AppState
    let accountID: String
    let onDecline: () -> Void

    @Environment(\.themePalette) private var palette
    @State private var users: LoadState<[PlexHomeUser]> = .idle

    private var account: Account? {
        appState.accountsProviders.accounts.first { $0.id == accountID }
    }

    var body: some View {
        ZStack {
            AppBackground(palette: palette).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header
                    content
                }
                .frame(maxWidth: 1000, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 60)
                .padding(.vertical, 56)
            }
            .scrollClipDisabled()
        }
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        .task { await load() }
        #if os(tvOS)
        .onExitCommand(perform: onDecline)
        #endif
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Who are you on \(account?.server.name ?? "this server")?")
                .font(.system(size: 44, weight: .bold))
                .foregroundStyle(palette.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            Text(
                "Plozz will play as this person here, show their watchlist, and save to it.",
                comment: "Explains that picking a server user makes Plozz act as them: their watchlist is displayed, and watchlist changes are written to it."
            )
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch users {
        case .idle, .loading:
            HStack(spacing: 12) { ProgressView(); Text("Loading users…") }
        case .empty, .failed:
            VStack(alignment: .leading, spacing: 20) {
                Text(
                    "Couldn't load the users for this server. Its watchlist stays out of this profile until you pick someone — switch the server off and on again to try.",
                    comment: "Shown when a server's user list can't be loaded, so nobody can be picked. Explains that the server's own watchlist won't be used here."
                )
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Continue", action: onDecline)
            }
        case let .loaded(list):
            VStack(spacing: 14) {
                PlozzScrollCard {
                    ScrollView {
                        VStack(spacing: 14) {
                            ForEach(list, id: \.id) { user in
                                Button {
                                    appState.plexHomeUsers.setPlexHomeUserForActiveProfile(
                                        accountID: accountID,
                                        user: user
                                    )
                                } label: {
                                    PlexHomeUserRow(
                                        user: user, account: account,
                                        showsOwnerBadge: user.isAdmin
                                    )
                                }
                                .buttonStyle(SettingsFocusButtonStyle())
                            }
                        }
                        .padding(.horizontal, 40)
                        .padding(.vertical, 28)
                    }
                }
                Button(action: onDecline) {
                    Text(
                        "Don't use this server's watchlist",
                        comment: "Button declining to pick a user, which leaves the server's own watchlist out of this profile."
                    )
                }
                .plozzActionButton(role: .secondary)
            }
            #if os(tvOS)
            .focusSection()
            #endif
        }
    }

    private func load() async {
        guard users.value == nil else { return }
        users = .loading
        let list = await appState.plexHomeUsers.plexHomeUsers(forAccountID: accountID)
        users = list.isEmpty ? .empty : .loaded(list)
    }
}
#endif

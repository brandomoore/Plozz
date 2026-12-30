#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

struct ServerUserDetailView: View {
    let scope: ProfileLibrariesScope
    let serverKey: String

    @Environment(\.themePalette) private var palette
    @State private var revision = 0

    private var group: ServerAccountGroup? {
        serverGroups(from: scope.accounts.filter { scope.isAccountIncludedInActiveProfile($0.id) })
            .first { $0.serverKey == serverKey && $0.providerKind != .iptv && $0.providerKind != .mediaShare }
    }

    var body: some View {
        let _ = revision
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                SettingsPageHeader(
                    "Watching as",
                    subtitle: group.map {
                        "Who this profile is on \($0.serverName)."
                    } ?? "Who this profile is on this server."
                )
                if let group {
                    usersPanel(group)
                    addUserPanel(group)
                }
            }
            .frame(maxWidth: PlozzTheme.Metrics.settingsContentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
            .padding(.vertical, 24)
        }
        .scrollClipDisabled()
    }

    private func usersPanel(_ group: ServerAccountGroup) -> some View {
        SettingsPanel(footer: "This profile watches, and keeps its watchlist, as the user you pick.") {
            VStack(spacing: 14) {
                ForEach(group.accounts) { account in
                    Button {
                        choose(account, in: group)
                    } label: {
                        HStack(spacing: 16) {
                            AccountAvatar(
                                name: account.userName,
                                imageURL: account.displayPhotoURL,
                                size: 52
                            )
                            Text(verbatim: account.userName)
                                .font(.callout.weight(.medium))
                            Spacer(minLength: 12)
                            if account.id == selectedAccountID(in: group) {
                                SettingsSelectionIndicator()
                            }
                        }
                        .padding(.vertical, 12)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SettingsFocusButtonStyle())
                }
            }
            .tvOSFocusSection()
        }
    }

    private func addUserPanel(_ group: ServerAccountGroup) -> some View {
        SettingsPanel {
            Button {
                if let server = group.accounts.first?.server {
                    scope.onAddUser(server)
                }
            } label: {
                Label("Add Another User", systemImage: "person.badge.plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 14)
                    .padding(.horizontal, 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SettingsFocusButtonStyle(size: .prominent))
        }
    }

    private func choose(_ chosen: Account, in group: ServerAccountGroup) {
        for account in group.accounts {
            scope.onSetAccountIncluded(account.id, account.id == chosen.id)
        }
        revision += 1
    }

    private func selectedAccountID(in group: ServerAccountGroup) -> String? {
        group.accounts.first {
            scope.isAccountIncludedInActiveProfile($0.id)
        }?.id ?? group.accounts.first?.id
    }
}
#endif

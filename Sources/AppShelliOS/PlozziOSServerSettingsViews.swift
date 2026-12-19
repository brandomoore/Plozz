#if os(iOS)
import AppRuntime
import CoreModels
import CoreSecureStore
import CoreNetworking
import CoreUI
import FeatureLiveTV
import FeatureSettings
import FeatureSyncSetup
import SwiftUI

struct PlozziOSServersSettingsView: View {
    let appModel: PlozziOSAppModel
    let onAddServer: () -> Void

    var body: some View {
        PlozziOSMyLibrariesSettingsView(appModel: appModel, onAddServer: onAddServer)
            .environment(appModel.profiles)
            .modifier(MobileProfileSourceRoutes(appModel: appModel, onAdd: onAddServer,
                                                onAddUser: appModel.beginAddingUser(on:)))
    }
}

struct PlozziOSMyLibrariesSettingsView: View {
    let appModel: PlozziOSAppModel
    let onAddServer: () -> Void
    /// Signs an additional user in to an already-added server. Same capability as
    /// the tvOS "Watching as" page, in the idiom iOS uses for this screen.
    var onAddUser: (MediaServer) -> Void = { _ in }
    var parentalAccess: () -> Bool = { false }
    /// Where this screen is being shown. Shared with tvOS, which renders the same
    /// page in both places for the same reason — see `ProfileLibrariesScope`.
    ///
    /// The controls are identical; only surrounding copy and presentation differ.
    /// Add-account actions are supplied by whichever host owns the screen, so
    /// they remain inside Settings or profile setup instead of escaping either.
    var presentation: ProfileLibrariesScope.Presentation = .settings

    var body: some View {
        if presentation == .settings {
            ProfileSourcesView(
                scope: appModel.sourceSettingsScope(onAdd: onAddServer, onAddUser: onAddUser),
                editLibrary: libraryEditor,
                canManage: { appModel.isActiveProfileAuthorized &&
                    (!appModel.managementRequiresParentalPIN || parentalAccess()) }
            )
                .environment(appModel.profiles)
        } else {
            setupContent
        }
    }

    private var libraryEditor: (@MainActor () -> AnyView)? {
        guard !appModel.isOfflineMode, appModel.accountsProviders.resolvedActiveAccounts.contains(where: {
            $0.provider.kind != .mediaShare && $0.provider.kind != .iptv
        }) else { return nil }
        return { AnyView(PlozziOSEditLibraryView(appModel: appModel, parentalAccess: parentalAccess)) }
    }

    private var setupContent: some View {
        let libraries = (appModel.settings.discoveredLibraries.state.value ?? [])
            .filter { !$0.library.isMusic }
            .map { ProfileLibraryChoice(accountID: $0.accountID, library: $0.library) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return PlozziOSMyLibrariesContent(
            appModel: appModel, onAddServer: onAddServer, onAddUser: onAddUser,
            presentation: presentation, groups: libraryPickerGroups(from: appModel.accounts.filter {
                appModel.accountsProviders.activeAccountIDs.contains($0.id)
            }),
            librariesByAccountID: Dictionary(grouping: libraries, by: \.accountID)
        )
    }
}

extension PlozziOSAppModel {
    func sourceSettingsScope(onAdd: @escaping () -> Void,
                             onAddUser: @escaping (MediaServer) -> Void) -> ProfileLibrariesScope {
        let profile = profiles.activeProfile
        let discovery = settings.discoveredLibraries
        return ProfileLibrariesScope(
            accounts: accounts, activeProfile: profile, discoveredLibraries: discovery.state,
            refreshingLibraryAccountIDs: discovery.refreshingAccountIDs,
            unreachableLibraryAccountIDs: discovery.unreachableAccountIDs,
            libraryFailures: discovery.failures,
            reloadLibraries: { _ = await self.refreshNavigationLibraries() },
            homeVisibility: settings.homeVisibility,
            isAccountIncludedInActiveProfile: { self.profiles.activeProfileID == profile.id
                && self.accountsProviders.activeAccountIDs.contains($0) },
            onSetAccountIncluded: { id, enabled in
                guard self.isActiveProfileAuthorized, self.profiles.activeProfileID == profile.id else { return }
                self.setAccount(id, enabled: enabled, for: profile.id)
            }, onAddAccount: onAdd, onAddUser: onAddUser,
            plexHomeUsersFetcher: { await self.plexHomeUsers.plexHomeUsers(forAccountID: $0) },
            onSelectPlexHomeUser: { self.plexHomeUsers.setPlexHomeUserForActiveProfile(accountID: $0, user: $1) },
            onRescanShare: rescanShare(accountID:), connectedIPTVMode: accountsProviders.connectedIPTVMode(accountID:)
        )
    }
}

struct MobileProfileSourceRoutes: ViewModifier {
    let appModel: PlozziOSAppModel
    let onAdd: () -> Void
    let onAddUser: (MediaServer) -> Void

    func body(content: Content) -> some View {
        let profile = appModel.profiles.activeProfile
        let parentalPIN = appModel.profiles.parentalPIN
        let selection = appModel.profiles.selectionGeneration
        let namespace = appModel.profiles.activeNamespace
        let authorized = {
            appModel.isActiveProfileAuthorized && appModel.profiles.activeProfileID == profile.id
                && appModel.profiles.selectionGeneration == selection
                && appModel.profiles.activeProfile.effectiveLockRevision == profile.effectiveLockRevision
                && appModel.profiles.activeProfile.effectiveKidsProfileRevision == profile.effectiveKidsProfileRevision
                && appModel.profiles.parentalPIN == parentalPIN
        }
        let live: (LiveTVSourcesView.Presentation) -> AnyView = { section in
            AnyView(PlozziOSLiveTVSourcesDestination(
                profileID: profile.id, preferencesNamespace: namespace,
                accountsProviders: appModel.accountsProviders, profiles: appModel.profiles,
                connectServer: onAdd, didConfigurePlaylist: { _ = appModel.recordSuccessfulIPTVSetup() },
                isProfileAuthorized: { authorized() && appModel.isLiveTVProfileAuthorized },
                sourcePresentation: section
            ))
        }
        content
            .environment(\.profileSourceGuideStore, { id in
                guard authorized(), id == profile.id else { return nil }
                return LiveTVSourceStorage.approvalAwareStore(profileID: id, namespace: namespace)
            })
            .environment(\.profileSourcePlaylists, { live(.profilePlaylists) })
            .environment(\.profileSourceDestination, { accountID, canManage in
                AnyView(ProfileSourceDetail(
                    profileID: profile.id, accountID: accountID,
                    scope: { appModel.sourceSettingsScope(onAdd: onAdd, onAddUser: onAddUser) },
                    isAuthorized: { authorized() && canManage() }, liveControls: { live(.profileAccount(accountID)) }
                ).environment(appModel.profiles))
            })
    }
}

private struct PlozziOSMyLibrariesContent: View {
    @Environment(\.managedProviderSetupRouter) private var providerSetupRouter
    @Environment(SettingsSearchRequest.self) private var searchRequest: SettingsSearchRequest?
    let appModel: PlozziOSAppModel
    let onAddServer: () -> Void
    let onAddUser: (MediaServer) -> Void
    let presentation: ProfileLibrariesScope.Presentation
    let groups: [ServerAccountGroup]
    let librariesByAccountID: [String: [ProfileLibraryChoice]]
    private var discovery: DiscoveredLibrariesStore { appModel.settings.discoveredLibraries }
    private var unreachableAccountIDs: Set<String> { discovery.unreachableAccountIDs }
    private var libraryFailures: [String: AppError] { discovery.failures }

    private var profileID: String {
        appModel.profiles.activeProfileID
    }

    private func searchGroup(for target: String) -> ServerAccountGroup? {
        let candidates = groups.filter {
            target == "watcher-plex-user" ? $0.providerKind == .plex
                : target == "watcher-server-user" ? $0.providerKind != .mediaShare : true
        }
        return candidates.first(where: isWatching) ?? candidates.first
    }

    private func searchTargets(for group: ServerAccountGroup) -> [String] {
        let dependentTargets = ["profile-library-inclusion", "watcher-server-user", "watcher-plex-user"].filter {
            searchGroup(for: $0)?.serverKey == group.serverKey
        }
        return (group.serverKey == groups.first?.serverKey ? ["profile-source-inclusion"] : []) + dependentTargets
    }

    var body: some View {
        SettingsPageList {
            if searchRequest?.targetID == "watcher-plex-user",
               searchGroup(for: "watcher-plex-user") == nil {
                Text("Add a Plex server to choose a Plex user.")
                    .settingsSearchAnchor("watcher-plex-user")
            } else if searchRequest?.targetID == "watcher-server-user",
                      searchGroup(for: "watcher-server-user") == nil {
                Text("Add a media server to choose who you watch as.")
                    .settingsSearchAnchor("watcher-server-user")
            }
            ForEach(groups, id: \.serverKey) { group in
                if group.transportKind == .smb {
                    SMBProfileLibrarySection(
                        group: group, libraries: Dictionary(grouping: discovery.state.value ?? [], by: \.accountID),
                        visibility: appModel.settings.homeVisibility,
                        included: { appModel.activeAccountIDs(for: profileID).contains($0) },
                        setIncluded: { appModel.setAccount($0, enabled: $1, for: profileID) },
                        failures: libraryFailures, retry: { await loadLibraries() },
                        first: group.serverKey == groups.first?.serverKey
                    )
                } else {
                    serverGroup(group)
                }
            }
            if (presentation == .settings || groups.isEmpty),
               appModel.permitsSourceSetup(generation: appModel.profiles.selectionGeneration) {
                SettingsSectionGroup {
                    Button(action: onAddServer) {
                        Label {
                            Text(SettingsCopy.addSource)
                        } icon: {
                            Image(systemName: "plus")
                        }
                    }
                    .accessibilityIdentifier("libraries-add-source")
                }
            }
        }
        .navigationTitle("Libraries for \(appModel.profiles.activeProfile.name)")
        .task(id: appModel.navigationLibrariesScopeKey) {
            await loadLibraries()
        }
        // Asks who you are on a Plex server you just switched on — the same
        // question setup asks, at the other moment it matters. Without it,
        // enabling a server later silently plays (and imports a watchlist) as the
        // account owner, which is the leak the setup step exists to prevent.
        //
        // Presented HERE, from the screen that owns the toggle, rather than from
        // the root: this screen is already inside a presented Settings sheet, and
        // SwiftUI won't show a second presentation from a view that's covered —
        // asking from the root would silently never appear.
        //
        // Suppressed during setup, which asks the same question inline.
        .modifier(PlozziOSServerIdentityPresenter(
            appModel: appModel, isEnabled: presentation == .settings && appModel.isSettingsPresented
                && providerSetupRouter?.reauthenticationAccount == nil
        ))
    }

    @ViewBuilder
    private func serverGroup(_ group: ServerAccountGroup) -> some View {
        SettingsSectionGroup {
            // The whole row is the master switch: provider brand + server name on
            // the left, the On/Off switch on the right — matching tvOS, where the
            // server's icon and name *are* the toggle.
            Toggle(
                isOn: Binding(
                    get: { isWatching(group) },
                    set: { setWatching($0, group: group) }
                )
            ) {
                HStack(spacing: 12) {
                    ProviderBrandMark(
                        provider: group.providerKind,
                        size: 32,
                        mediaShareTransport: group.transportKind
                    )
                    Text(group.serverName)
                }
            }
            .settingsSearchAnchor(
                group.serverKey == groups.first?.serverKey
                    ? "profile-source-inclusion" : "profile-source-\(group.serverKey)",
                fallbackFor: isWatching(group) ? [] : searchTargets(for: group)
            )

            if isWatching(group) {
                if !isImportedPlexIdentity(in: group) {
                    identityControl(for: group)
                }

                if let account = activeAccount(in: group),
                   discovery.refreshingAccountIDs.contains(account.id),
                   librariesForActiveIdentity(in: group).isEmpty {
                    HStack {
                        ProgressView()
                        Text("Loading libraries…")
                    }
                } else if librariesForActiveIdentity(in: group).isEmpty {
                    if isUnreachable(group) {
                        libraryFailure(for: group)
                    } else {
                        Text("No video libraries are available.")
                            .plozzForeground(.secondary)
                    }
                } else {
                    // Checkmarks, not switches. The server above IS a switch —
                    // one thing, on or off — while these are a multi-select
                    // subset of it, which is what a checkmark means everywhere
                    // else in the app (Customize Home, Theme, Display Size).
                    // tvOS already drew them this way; a column of identical
                    // switches here made "watch this server" and "show this
                    // library" look like the same kind of decision.
                    ForEach(librariesForActiveIdentity(in: group)) { library in
                        libraryCheckRow(
                            library,
                            isSearchTarget: group.serverKey == searchGroup(for: "profile-library-inclusion")?.serverKey
                                && library.id == librariesForActiveIdentity(in: group).first?.id
                        )
                    }
                    if isUnreachable(group) { libraryFailure(for: group) }
                }
            }
        }
        .settingsSearchGroup(searchTargets(for: group))
    }

    private func libraryFailure(for group: ServerAccountGroup) -> some View {
        let account = activeAccount(in: group)
        let failure = account.flatMap { libraryFailures[$0.id] } ?? .serverUnreachable
        return VStack(alignment: .leading) {
            libraryFailureActions(account: account, failure: failure)
            if let account {
                PlozziOSPlexNetworkRecovery(server: account.server, failure: failure) {
                    await loadLibraries()
                }
                .id(appModel.navigationLibrariesScopeKey)
            }
        }
    }

    private func libraryFailureActions(account: Account?, failure: AppError) -> some View {
        HStack {
            Label {
                if failure == .serverUnreachable {
                    Text("Can't reach this server — it may be offline.")
                } else {
                    Text(failure.userMessage)
                }
            } icon: {
                Image(systemName: failure.requiresSignIn ? "person.crop.circle.badge.exclamationmark" : "exclamationmark.triangle")
            }
            .plozzForeground(.secondary)
            Spacer()
            ProfileUnlockButton(failure)
            if failure.requiresSignIn, let account,
               account.server.provider.supportsAccountReauthentication, let providerSetupRouter {
                Button("Sign In Again") { providerSetupRouter.reauthenticationAccount = account }
            } else if failure.requiresSignIn, let account,
                      account.server.provider == .iptv, let providerSetupRouter {
                Button("Edit connection") { providerSetupRouter.connectIPTV(account: account) }
            } else {
                Button { Task { await loadLibraries() } } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
            }
        }
    }

    /// One library, as a checkmark child of its server's master switch.
    private func libraryCheckRow(_ library: ProfileLibraryChoice, isSearchTarget: Bool) -> some View {
        ProfileLibraryCheckRow(
            library: library, visibility: appModel.settings.homeVisibility,
            isSearchTarget: isSearchTarget
        )
    }

    @ViewBuilder
    private func identityControl(for group: ServerAccountGroup) -> some View {
        if group.providerKind == .plex, let account = activeAccount(in: group) {
            SettingsPageLink {
                PlozziOSPlexHomeUserSettingsView(
                    appModel: appModel,
                    account: account
                )
            } label: {
                HStack(spacing: 12) {
                    PlozziOSPlexIdentityAvatar(
                        url: plexIdentityAvatarURL(for: account),
                        name: plexIdentityName(for: account)
                    )
                    Text(plexIdentityName(for: account))
                }
            }
            .settingsActionRow()
            .settingsSearchAnchor(
                group.serverKey == searchGroup(for: "watcher-plex-user")?.serverKey
                    ? "watcher-plex-user" : "watcher-plex-\(group.serverKey)",
                fallbackFor: group.serverKey == searchGroup(for: "watcher-server-user")?.serverKey
                    ? ["watcher-server-user"] : []
            )
        } else if group.providerKind != .iptv && group.providerKind != .mediaShare, group.accounts.count > 1 {
            Picker(
                "Watching as",
                selection: Binding(
                    get: { activeAccount(in: group)?.id ?? group.accounts[0].id },
                    set: { selectAccount($0, in: group) }
                )
            ) {
                ForEach(group.accounts) { account in
                    Text(account.userName.isEmpty ? "Guest" : account.userName)
                        .tag(account.id)
                }
            }
            .settingsMenuPicker()
            .settingsSearchAnchor(
                group.serverKey == searchGroup(for: "watcher-server-user")?.serverKey
                    ? "watcher-server-user" : "watcher-server-\(group.serverKey)"
            )
        }
        addUserButton(group)
    }

    /// Signs another user in to this server.
    ///
    /// Always shown, including when only one user is signed in — that's precisely
    /// the case where you can't otherwise tell the person you want is missing,
    /// and previously the only route was adding the whole server again from the
    /// chooser. Matches the tvOS "Watching as" page.
    @ViewBuilder
    private func addUserButton(_ group: ServerAccountGroup) -> some View {
        if group.providerKind != .mediaShare, group.providerKind != .iptv,
           let server = group.accounts.first?.server {
            Button {
                onAddUser(server)
            } label: {
                Label(
                    group.providerKind == .plex ? "Add Another Plex Account" : "Add Another User",
                    systemImage: "person.badge.plus"
                )
            }
        }
    }

    private func isImportedPlexIdentity(in group: ServerAccountGroup) -> Bool {
        let profile = appModel.profiles.activeProfile
        guard presentation == .profileSetup, group.providerKind == .plex,
              let account = activeAccount(in: group), let imported = profile.plexHomeImportIdentity,
              imported.ownerUserID == account.userID,
              let binding = profile.homeUserBinding(forPlexAccount: account.id) else { return false }
        return imported.homeUserID == binding.homeUserID
    }

    private func plexIdentityName(for account: Account) -> String {   // l10n:content — Plex user name
        let homeName = appModel.profiles.activeProfile
            .homeUserBinding(forPlexAccount: account.id)?
            .name
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let homeName, !homeName.isEmpty {
            return homeName
        }
        let accountName = account.userName.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        return accountName.isEmpty ? "Plex Administrator" : accountName
    }

    private func plexIdentityAvatarURL(for account: Account) -> URL? {
        guard let binding = appModel.profiles.activeProfile.homeUserBinding(forPlexAccount: account.id)
        else { return account.displayPhotoURL }
        return account.homePhotoURL(userID: binding.homeUserID, fallback: binding.avatarURL.flatMap(URL.init(string:)))
    }

    private func isWatching(_ group: ServerAccountGroup) -> Bool {
        let active = appModel.activeAccountIDs(for: profileID)
        return group.accounts.contains { active.contains($0.id) }
    }

    private struct PlozziOSPlexIdentityAvatar: View {
        let url: URL?
        let name: String

        var body: some View {
            Group {
                if let url {
                    FallbackAsyncImage(
                        urls: [url],
                        variant: .musicThumbnail
                    ) {
                        fallback
                    }
                } else {
                    fallback
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(Circle())
            .accessibilityHidden(true)
        }

        private var fallback: some View {
            Circle()
                .fill(Color.accentColor.opacity(0.18))
                .overlay {
                    Text(initials)
                        .font(.subheadline.bold())
                        .foregroundStyle(.tint)
                }
        }

        private var initials: String {
            let letters = name.split(separator: " ")
                .prefix(2)
                .compactMap(\.first)
                .map(String.init)
                .joined()
            return letters.isEmpty ? "P" : letters.uppercased()
        }
    }

    private func activeAccount(in group: ServerAccountGroup) -> Account? {
        let active = appModel.activeAccountIDs(for: profileID)
        return group.accounts.first { active.contains($0.id) }
    }

    private func setWatching(
        _ enabled: Bool,
        group: ServerAccountGroup,
        for targetProfileID: String? = nil
    ) {
        let profile = targetProfileID ?? profileID
        let selectedID = enabled ? group.accounts.first?.id : nil
        for account in group.accounts {
            appModel.setAccount(
                account.id,
                enabled: account.id == selectedID,
                for: profile
            )
        }
    }

    private func selectAccount(_ accountID: String, in group: ServerAccountGroup) {
        for account in group.accounts {
            appModel.setAccount(
                account.id,
                enabled: account.id == accountID,
                for: profileID
            )
        }
    }

    private func librariesForActiveIdentity(
        in group: ServerAccountGroup
    ) -> [ProfileLibraryChoice] {
        guard let account = activeAccount(in: group) else { return [] }
        return librariesByAccountID[account.id] ?? []
    }

    private func loadLibraries() async {
        await appModel.refreshNavigationLibraries()
    }

    /// Whether every account backing this server card failed its last library
    /// fetch (offline / unreachable).
    private func isUnreachable(_ group: ServerAccountGroup) -> Bool {
        guard let account = activeAccount(in: group) else { return false }
        return unreachableAccountIDs.contains(account.id)
    }
}

private struct ProfileLibraryCheckRow: View {
    let library: ProfileLibraryChoice
    let visibility: HomeLibraryVisibilityModel
    let isSearchTarget: Bool

    var body: some View {
        let isOn = visibility.isVisibleOnHome(library.key, library: library.library)
        Button {
            visibility.setEnabled(
                !visibility.isVisibleOnHome(library.key, library: library.library),
                for: library.key
            )
        } label: {
            HStack {
                Text(verbatim: library.title)
                Spacer(minLength: 12)
                SettingsCheckmark(isChecked: isOn, prominence: .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .settingsActionRow()
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .settingsSearchAnchor(
            isSearchTarget ? "profile-library-inclusion" : "profile-library-\(library.id)"
        )
    }
}

private struct ProfileLibraryChoice: Identifiable {
    let accountID: String
    let library: MediaLibrary

    var id: String { key }
    var key: String { "\(accountID):\(library.id)" }
    var title: String { library.title }   // l10n:content — library name from the server
}
#endif

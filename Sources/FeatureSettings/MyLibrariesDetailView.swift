#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

/// Settings → ‹Profile› → **Libraries**.
///
/// The per-profile half of the "mirror model". *Everyone › Sources*
/// manages the household's sign-ins (the global inventory); this screen is
/// personal. Every signed-in server appears here in one list, each with a
/// **master on/off toggle** for this profile. When a server is on, its card
/// expands to pick:
///  - **who it is** on that server ("Watching as" — a Plex Home user, or one of
///    the server's Jellyfin sign-ins), and
///  - **which libraries** are on, as checkmark children of the master toggle.
///
/// Nothing here is global: the master toggle is the profile's active-account set
/// (never a household sign-out), identity is a per-profile binding, and library
/// visibility is profile-namespaced. "Sign in to another server" is the only
/// action that touches the household — it adds a brand-new server for everyone.
///
/// (The type + `.myLibraries` route keep their earlier names.)
public struct MyLibrariesDetailView: View {
    public let scope: ProfileLibrariesScope

    public init(scope: ProfileLibrariesScope) { self.scope = scope }

    public var body: some View {
        MyLibrariesContentView(scope: scope, allGroups: libraryPickerGroups(
            from: scope.accounts.filter { scope.isAccountIncludedInActiveProfile($0.id) }
        ))
    }
}

private struct MyLibrariesContentView: View {
    let scope: ProfileLibrariesScope
    let allGroups: [ServerAccountGroup]
    @Environment(\.managedProviderSetupRouter) private var providerSetupRouter
    @Environment(SettingsSearchRequest.self) private var searchRequest: SettingsSearchRequest?

    /// Bumped on every server/identity mutation so the pushed view re-renders
    /// immediately and re-reads live state through `context`'s closures. This is
    /// what makes the master switch move the instant it's pressed: the settings
    /// screen is a cached navigation destination, so it does NOT otherwise re-run
    /// its body when `AppState.activeAccountIDs` changes underneath it. Reading a
    /// snapshot value here (a copied `Set`) went stale for the same reason — hence
    /// a local revision counter driving live re-reads instead.
    @State private var revision = 0
    #if os(tvOS)
    @Environment(\.settingsInWorkspace) private var inWorkspace
    #endif

    private func searchGroup(for target: String) -> ServerAccountGroup? {
        let candidates = allGroups.filter {
            target == "watcher-plex-user" ? $0.providerKind == .plex
                : target == "watcher-server-user" ? $0.providerKind != .mediaShare : true
        }
        return candidates.first(where: isWatching) ?? candidates.first
    }

    private func searchFallbacks(for group: ServerAccountGroup) -> [String] {
        guard !isWatching(group) else { return [] }
        return ["profile-library-inclusion", "watcher-server-user", "watcher-plex-user"].filter {
            searchGroup(for: $0)?.serverKey == group.serverKey
        }
    }

    private func isWatching(_ group: ServerAccountGroup) -> Bool {
        group.accounts.contains { scope.isAccountIncludedInActiveProfile($0.id) }
    }

    /// The server's master on/off for this profile: on ⇒ watch it (include a
    /// sign-in), off ⇒ stop watching (drop all its sign-ins from the profile).
    /// The server itself is never removed here — that's a household sign-out on
    /// Everyone › Sources.
    private func toggleWatching(_ group: ServerAccountGroup) {
        let was = isWatching(group)
        was ? stopWatching(group) : startWatching(group)
    }

    public var body: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    SettingsPageHeader(SettingsCopy.libraries)
                    ProfileLibrariesSummary(profile: scope.activeProfile)
                    if searchRequest?.targetID == "watcher-plex-user",
                       searchGroup(for: "watcher-plex-user") == nil {
                        Text("Add a Plex server to choose a Plex user.")
                            .focusable()
                            .settingsSearchAnchor("watcher-plex-user")
                    } else if searchRequest?.targetID == "watcher-server-user",
                              searchGroup(for: "watcher-server-user") == nil {
                        Text("Add a media server to choose who you watch as.")
                            .focusable()
                            .settingsSearchAnchor("watcher-server-user")
                    }
                    if allGroups.isEmpty {
                        emptyInventoryState
                            .settingsWorkspaceEntry()
                    } else {
                        ForEach(allGroups, id: \.serverKey) { group in
                            if group.transportKind == .smb {
                                SMBProfileLibrarySection(
                                    group: group, libraries: Dictionary(grouping: scope.discoveredLibraries.value ?? [], by: \.accountID),
                                    visibility: scope.homeVisibility, included: scope.isAccountIncludedInActiveProfile,
                                    setIncluded: { id, included in
                                        scope.onSetAccountIncluded(id, included)
                                        revision += 1
                                    }, failures: scope.libraryFailures,
                                    retry: scope.reloadLibraries, first: group.serverKey == allGroups.first?.serverKey
                                )
                            } else {
                                serverCard(group, scrollProxy: scrollProxy)
                            }
                        }
                    }
                    addServerSection
                }
                .frame(maxWidth: PlozzTheme.Metrics.settingsContentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
                .padding(.vertical, 24)
            }
            .scrollClipDisabled()
        }
        .task(id: scope.discoveryRevision) { await scope.reloadLibraries() }
    }

    // MARK: - Empty state

    @ViewBuilder private var emptyInventoryState: some View {
        #if os(tvOS)
        if inWorkspace {
            FocusableSettingsPanel {
                Text("No sources yet").font(.headline)
            }
        } else {
            emptyInventoryPanel
        }
        #else
        emptyInventoryPanel
        #endif
    }

    private var emptyInventoryPanel: some View {
        SettingsPanel {
            Text("No sources yet").font(.headline)
        }
    }

    // MARK: - Per-server card

    /// One server, toggled on/off for this profile by its header switch. When on,
    /// the card expands to who you watch as + its libraries; when off it collapses
    /// to just the header, staying in the list so nothing reads as "removed".
    private func serverCard(
        _ group: ServerAccountGroup,
        scrollProxy: ScrollViewProxy
    ) -> some View {
        // `rowContentPadding` + `flushLeading: false` rows make every focus card
        // inside nest concentrically with this panel's border.
        SettingsPanel(contentPadding: .settingsPanelRowContent) {
            VStack(alignment: .leading, spacing: 18) {
                // The whole header row is the master switch: brand + server name
                // on the left, the On/Off switch on the right. A Button (not a
                // Toggle) so the tvOS press reliably fires the side-effectful
                // watch/unwatch action.
                SettingsSwitchButton(
                    isOn: isWatching(group),
                    flushLeading: false,
                    action: {
                        toggleWatching(group)
                        keepServerHeaderVisible(group, using: scrollProxy)
                    }
                ) {
                    HStack(spacing: 16) {
                        ProviderBrandMark(provider: group.providerKind, size: 48, mediaShareTransport: group.transportKind)
                            .frame(width: 48)
                        Text(group.serverName)
                    }
                }
                .id(serverHeaderID(group))
                .settingsWorkspaceEntry(group.serverKey == allGroups.first?.serverKey)
                .settingsSearchAnchor(
                    group.serverKey == allGroups.first?.serverKey
                        ? "profile-source-inclusion" : "profile-source-\(group.serverKey)",
                    fallbackFor: searchFallbacks(for: group)
                )

                if isWatching(group) {
                    // A media share has no watcher identity, so it skips "Watching
                    // as" (and the divider that would head it) and shows libraries.
                    if group.providerKind != .mediaShare && group.providerKind != .iptv {
                        PlozzDivider()
                        watchingAs(group)
                            .settingsSearchAnchor(
                                group.serverKey == searchGroup(for: "watcher-server-user")?.serverKey
                                    ? "watcher-server-user" : "watcher-server-\(group.serverKey)"
                            )
                    }

                    PlozzDivider()

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Libraries")
                            .font(.caption.weight(.semibold))
                            .plozzForeground(.secondary)
                        #if os(tvOS)
                        if scope.presentation == .settings, group.providerKind == .mediaShare {
                            SettingsLibraryUpdateStatus(shareIDs: Set(
                                group.accounts.filter { scope.isAccountIncludedInActiveProfile($0.id) }.map(\.id)
                            ))
                        }
                        #endif
                        librarySection(for: group)
                    }

                }

            }
        }
    }

    private func serverHeaderID(_ group: ServerAccountGroup) -> String {
        "server-header:\(group.serverKey)"
    }

    private func keepServerHeaderVisible(
        _ group: ServerAccountGroup,
        using scrollProxy: ScrollViewProxy
    ) {
        Task { @MainActor in
            await Task.yield()
            var transaction = Transaction()
            transaction.animation = nil
            withTransaction(transaction) {
                scrollProxy.scrollTo(serverHeaderID(group), anchor: .center)
            }
        }
    }

    // MARK: - Watching as (identity)

    /// Who this profile is on the server. Shown only while the server is on and
    /// only when it has a watcher identity (Plex Home users / Jellyfin sign-ins) —
    /// the card gates media shares out before calling this.
    @ViewBuilder
    private func watchingAs(_ group: ServerAccountGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Watching as")
                .font(.caption.weight(.semibold))
                .plozzForeground(.secondary)
            if group.providerKind == .plex {
                ForEach(group.accounts) { account in
                    plexIdentityLink(account)
                        .settingsSearchAnchor(
                            group.serverKey == searchGroup(for: "watcher-plex-user")?.serverKey
                                && account.id == group.accounts.first?.id
                                ? "watcher-plex-user" : "watcher-plex-\(account.id)"
                        )
                }
            } else {
                jellyfinIdentity(group)
            }
        }
    }

    /// Trailing accessory for a "Watching as" selector row.
    private enum IdentityAccessory {
        /// Jellyfin single-select: green check when this sign-in is the chosen one.
        case selected(Bool)
        /// Plex drill-in to the Home-user picker.
        case chevron
        /// Informational only (a lone Jellyfin sign-in — nothing to choose).
        case none
    }

    /// Shared chrome for a "Watching as" selector row so it's the SAME height as a
    /// secondary library checkmark (via ``SettingsRowMetrics``) and focuses
    /// concentrically inside the card. Leading avatar + name + trailing accessory.
    private func identityRow<Avatar: View>(
        title: String,   // l10n:content — Plex/Jellyfin user name
        @ViewBuilder avatar: () -> Avatar,
        accessory: IdentityAccessory
    ) -> some View {
        HStack(spacing: SettingsRowMetrics.spacing(.secondary)) {
            avatar()
            Text(title).font(.callout.weight(.medium)).lineLimit(1)
            Spacer(minLength: SettingsRowMetrics.spacing(.secondary))
            switch accessory {
            case let .selected(on):
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(on ? .green : .secondary)
            case .chevron:
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .settingsRowSecondary()
            case .none:
                EmptyView()
            }
        }
        .frame(minHeight: SettingsRowMetrics.minHeight(.secondary))
        .padding(.vertical, SettingsRowMetrics.verticalPadding(.secondary))
        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        .contentShape(Rectangle())
    }

    /// Plex identity = a Home user, chosen on a drill-in screen (distinct from
    /// the single shared sign-in).
    private func plexIdentityLink(_ account: Account) -> some View {
        let binding = scope.activeProfile.homeUserBinding(forPlexAccount: account.id)
            ?? ownerBinding(for: account)
        return SettingsRouteLink(value: SettingsRoute.plexUser(accountID: account.id)) {
            identityRow(
                title: identityName(for: binding),
                avatar: { plexAvatar(for: binding, size: 34) },
                accessory: .chevron
            )
        }
        .buttonStyle(SettingsFocusButtonStyle())
    }

    /// Jellyfin/Emby identity is one of the server's sign-ins, so it always
    /// drills into its own page — even with a single user.
    ///
    /// The single-user case used to render a plain, unfocusable row. But you
    /// can't tell the person you want is missing until you look, and "sign in as
    /// someone else" lives on that page, so a row that doesn't open leaves no way
    /// to reach it.
    private func jellyfinIdentity(_ group: ServerAccountGroup) -> some View {
        let selected = group.accounts.first {
            scope.isAccountIncludedInActiveProfile($0.id)
        } ?? group.accounts.first
        return SettingsRouteLink(value: SettingsRoute.serverUser(serverKey: group.serverKey)) {
            identityRow(
                title: selected?.userName ?? "",
                avatar: {
                    AccountAvatar(
                        name: selected?.userName ?? "",
                        imageURL: selected.flatMap { resolvedAvatarURL(for: $0) },
                        size: 34
                    )
                },
                accessory: .chevron
            )
        }
        .buttonStyle(SettingsFocusButtonStyle())
    }

    private func setJellyfinIdentity(_ chosen: Account, in group: ServerAccountGroup) {
        for account in group.accounts {
            scope.onSetAccountIncluded(account.id, account.id == chosen.id)
        }
        revision += 1
    }

    private func stopWatching(_ group: ServerAccountGroup) {
        for account in group.accounts {
            scope.onSetAccountIncluded(account.id, false)
        }
        revision += 1
    }

    // MARK: - Add a source

    /// Adding a source is a device-wide action (it affects every profile), so it
    /// lives canonically on Sources; this mirror of it is styled
    /// identically to that page's add row and says "this Apple TV" to
    /// make the device scope obvious next to the per-profile toggles above.
    @ViewBuilder
    private var addServerSection: some View {
        // Signing a new server in to the whole device is a trip out of the
        // profile-setup flow (and a dead end inside a cover), so it's offered
        // only from Settings.
        if scope.presentation == .settings {
            SettingsPanel {
            Button(action: scope.onAddAccount) {
                Label("Add Source to This Apple TV", systemImage: "plus.circle")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 14)
                    .padding(.horizontal, 14)
                    .contentShape(Rectangle())
            }
                .buttonStyle(SettingsFocusButtonStyle(size: .prominent))
                .accessibilityIdentifier("libraries-add-source")
            }
        }
    }

    private func startWatching(_ group: ServerAccountGroup) {
        // Default to a single identity (the first sign-in); the user can change
        // "Watching as" once the server appears above.
        guard let first = group.accounts.first else { return }
        for account in group.accounts {
            scope.onSetAccountIncluded(account.id, account.id == first.id)
        }
        revision += 1
    }

    // MARK: - Libraries on Home (per-profile visibility)

    @ViewBuilder
    private func librarySection(for group: ServerAccountGroup) -> some View {
        switch scope.discoveredLibraries {
        case .idle, .loading, .empty:
            if isRefreshingLibraries(for: group) {
                discoveringLibraries
            } else {
                libraryStatusMessage(for: group)
            }
        case .failed:
            HStack {
                Text("Couldn't load libraries.").font(.footnote).plozzForeground(.secondary)
                Spacer()
                Button { Task { await scope.reloadLibraries() } } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
            }
        case let .loaded(all):
            let libs = libraries(for: group, in: all)
            if libs.isEmpty {
                if isRefreshingLibraries(for: group) {
                    discoveringLibraries
                } else {
                    libraryStatusMessage(for: group)
                }
            } else {
                // The shared multi-select checklist (same `SettingsCheckableRow` +
                // trailing checkmark as Customize Home / Theme / Display Size), so
                // libraries read as consistent checkmark children of the master
                // toggle — no one-off control. `bordered: false`: it already sits
                // inside the server card under the "Libraries" caption.
                SettingsCheckList(
                    options: libs,
                    title: { $0.library.displayName },
                    bordered: false,
                    flushLeading: false,
                    isChecked: { scope.homeVisibility.isVisibleOnHome($0) },
                    onToggle: { lib in
                        scope.homeVisibility.setEnabled(!scope.homeVisibility.isVisibleOnHome(lib), for: lib.key)
                    }
                )
                .settingsSearchAnchor(
                    group.serverKey == searchGroup(for: "profile-library-inclusion")?.serverKey
                        ? "profile-library-inclusion" : "profile-libraries-\(group.serverKey)"
                )
                if isUnreachable(group) { libraryStatusMessage(for: group) }
            }
        }
    }

    private var discoveringLibraries: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text("Discovering libraries…").font(.footnote).plozzForeground(.secondary)
        }
    }

    private func isRefreshingLibraries(for group: ServerAccountGroup) -> Bool {
        group.accounts.contains {
            scope.refreshingLibraryAccountIDs.contains($0.id)
        }
    }

    /// Whether every account backing this server card failed its last library
    /// fetch (server offline / unreachable). Distinguishes a server we couldn't
    /// reach from one that's reachable but genuinely has no libraries.
    private func isUnreachable(_ group: ServerAccountGroup) -> Bool {
        let ids = group.accounts.filter { scope.isAccountIncludedInActiveProfile($0.id) }.map(\.id)
        return !ids.isEmpty && ids.allSatisfy {
            scope.unreachableLibraryAccountIDs.contains($0)
        }
    }

    /// The status shown when a server card has no libraries to list: a clear
    /// "can't reach this server" (with Retry) when it's offline/unreachable, or
    /// the plain "no libraries" when the server is reachable but empty.
    @ViewBuilder
    private func libraryStatusMessage(for group: ServerAccountGroup) -> some View {
        if isUnreachable(group) {
            let account = group.accounts.first {
                scope.isAccountIncludedInActiveProfile($0.id) && scope.libraryFailures[$0.id] != nil
            }
            let failure = account.flatMap { scope.libraryFailures[$0.id] } ?? .serverUnreachable
            HStack(alignment: .firstTextBaseline) {
                Label {
                    if failure == .serverUnreachable {
                        Text("Can't reach this server — it may be offline.")
                    } else {
                        Text(failure.userMessage)
                    }
                } icon: {
                    Image(systemName: failure.requiresSignIn ? "person.crop.circle.badge.exclamationmark" : "exclamationmark.triangle")
                }
                .font(.footnote)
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
                    Button { Task { await scope.reloadLibraries() } } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                }
            }
        } else {
            Text("No libraries found on this server.")
                .font(.footnote)
                .plozzForeground(.secondary)
        }
    }

    private func libraries(for group: ServerAccountGroup, in all: [AggregatedLibrary]) -> [AggregatedLibrary] {
        let accountIDs = Set(group.accounts.map(\.id))
        return all.filter { accountIDs.contains($0.accountID) }
    }

    // MARK: - Plex identity display helpers

    private func ownerBinding(for account: Account) -> PlexHomeUserBinding? {
        let name = account.userName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        return PlexHomeUserBinding(
            homeUserID: "",
            name: name,
            avatarURL: account.avatarURL?.absoluteString,
            requiresPIN: false
        )
    }

    private func plexAvatar(for binding: PlexHomeUserBinding?, size: CGFloat) -> some View {
        let url = binding?.avatarURL.flatMap(URL.init(string:))
        return ZStack {
            Circle().fill(ProviderIcon.tint(.plex).opacity(0.18))
            if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case let .success(image): image.resizable().scaledToFill()
                    default: ProviderIcon(provider: .plex, size: size * 0.55)
                    }
                }
            } else {
                ProviderIcon(provider: .plex, size: size * 0.55)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(ProviderIcon.tint(.plex).opacity(0.45), lineWidth: 1.5))
    }

    private func identityName(for binding: PlexHomeUserBinding?) -> String {   // l10n:content — Plex user name
        guard let binding, !binding.name.isEmpty else { return "Choose Plex user" }
        return binding.requiresPIN == true ? "\(binding.name) • PIN" : binding.name
    }
}

#if os(tvOS)
/// Observe scan ticks here, not in the surrounding library list.
struct SettingsLibraryUpdateStatus: View {
    let shareIDs: Set<String>
    @Environment(ShareScanStatusModel.self) private var status: ShareScanStatusModel?

    var body: some View {
        ForEach(status?.busyStates(forShareIDs: shareIDs) ?? []) { state in
            if let phase = state.phase {
                HStack(spacing: SettingsFormMetrics.relatedControlSpacing) {
                    Text(phase).settingsHelperText()
                    ShareScanProgressBar(fraction: state.fraction, height: 4)
                        .frame(maxWidth: 220)
                    if let fraction = state.fraction {
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .settingsHelperText()
                            .monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings-library-update-\(state.shareID)")
            }
        }
    }
}
#endif
#endif

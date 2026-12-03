#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureLiveTV
import FeatureLiveTVCore
import FeatureSettings

/// "Choose your libraries" — shown right after one or more servers are added
/// (both first run and later adds). It lists the just-added servers' libraries
/// as toggles, all **on** by default, so the user can turn off any library they
/// don't want before continuing. Each toggle is the library's **Enabled** switch
/// (the same on/off shown later in Settings › Your Libraries) — off hides the
/// library everywhere (Home, Search, Music, browse). Writes straight through to
/// `HomeLibraryVisibilityModel`.
///
/// Mirrors `PlexUserSelectionView`'s layout: a pinned header + footer with a
/// clipped scroll between them, and inner gutters so the focus fill/shadow
/// never gets clipped at the width restriction.
struct SelectLibrariesView: View {
    let appState: AppState
    var setup: Setup?

    struct Setup {
        let accountIDs: [String]
        let isCurrent: () -> Bool
        let onContinue: () -> Void
        let onBack: () -> Void
    }

    private var accountIDs: [String] { setup?.accountIDs ?? appState.pendingLibrarySelectionAccountIDs }

    @State private var discovery = LibraryDiscoveryModel()
    @FocusState private var focused: Field?
    @State private var awaitsInitialChoices = true

    private enum Field: Hashable {
        case choices, continueButton
    }

    private var guides: [LiveTVGuidePreparationModel.Status] {
        accountIDs.compactMap { appState.guidePreparation.statuses[$0] }
    }

    /// The just-added accounts' libraries, grouped by server in discovery order.
    private struct ServerGroup: Identifiable {
        let id: String
        let serverName: String
        let providerKind: ProviderKind
        let transportKind: MediaShareTransportKind?
        let libraries: [AggregatedLibrary]
    }

    private func groups(from libraries: [AggregatedLibrary]) -> [ServerGroup] {
        var order: [String] = []
        var byAccount: [String: [AggregatedLibrary]] = [:]
        for library in libraries {
            if byAccount[library.accountID] == nil { order.append(library.accountID) }
            byAccount[library.accountID, default: []].append(library)
        }
        return order.compactMap { accountID in
            guard let libs = byAccount[accountID], let first = libs.first else { return nil }
            return ServerGroup(
                id: accountID,
                serverName: first.serverName,
                providerKind: first.providerKind,
                transportKind: first.transportKind,
                libraries: libs
            )
        }
    }

    var body: some View {
        Group {
            if let request = appState.plexHomeUsers.pendingPlexPINRequest {
                PlexPINEntryView(
                    appState: appState,
                    userName: request.homeUserName,
                    avatarURLString: request.homeUserAvatarURL,
                    dismissOnSuccess: false,
                    onSubmit: { appState.plexHomeUsers.submitPlexPIN($0) },
                    onCancel: { appState.plexHomeUsers.cancelPlexPIN() }
                )
            } else {
                librarySelection
            }
        }
        .task(id: loadID) {
            guard appState.plexHomeUsers.pendingPlexPINRequest == nil else { return }
            await loadLibraries()
        }
    }

    private var loadID: [String] {
        [appState.profilesModel.activeProfileID, String(appState.plexHomeUsers.plexIdentityGeneration)]
            + accountIDs
            + appState.accountsProviders.accounts.map { "\($0.id):\($0.credentialRevision.rawValue)" }
    }

    private var librarySelection: some View {
        VStack(spacing: 0) {
            OnboardingHeader(
                discovery.canSkipSelection && !guides.isEmpty ? Text("Live TV") : Text("Choose your libraries"),
                subtitle: discovery.canSkipSelection && !guides.isEmpty
                    ? Text("You can start watching while the guide loads.")
                    : Text("You can change this any time in Settings.")
            )
            .padding(.bottom, 28)

            content

            if !guides.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(guides) { status in
                        LiveTVGuidePreparationStatus(status: status)
                    }
                }
                .font(.subheadline)
                .frame(maxWidth: 520)
                .padding(.top, 24)
            }

            Button {
                if let setup { setup.onContinue() } else { appState.confirmLibrarySelection() }
            } label: {
                if discovery.state.isLoading {
                    Text("Choose later").frame(minWidth: 260)
                } else {
                    Text("Continue").frame(minWidth: 260)
                }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("library-selection-continue")
            .focused($focused, equals: .continueButton)
            .padding(.top, 24)
        }
        .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
        .padding(.vertical, 48)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: focused) { previous, current in
            // Leaving Choose later for the header cancels the pending entry handoff.
            if previous == .continueButton, current == nil { awaitsInitialChoices = false }
        }
        .onChange(of: discovery.state.value != nil) { _, hasChoices in
            if hasChoices, awaitsInitialChoices {
                awaitsInitialChoices = false
                focused = .choices
            }
        }
        .onExitCommand {
            if let setup { setup.onBack() } else { appState.confirmLibrarySelection() }
        }
    }

    private func loadLibraries() async {
        let scope = loadID
        let ids = accountIDs
        let accounts = appState.accountsProviders.resolvedAccounts(withIDs: ids)
        await discovery.load(from: accounts, expectedAccountIDs: Set(ids), isCurrent: {
            scope == loadID && setup?.isCurrent() != false
        })
        guard setup == nil, !Task.isCancelled, scope == loadID, ids == accountIDs,
              accounts.count == ids.count, discovery.canSkipSelection, guides.isEmpty else { return }
        appState.confirmLibrarySelection()
    }

    @ViewBuilder
    private var content: some View {
        switch discovery.state {
        case .idle, .loading:
            VStack(alignment: .leading, spacing: 16) {
                SetupProgressCard(
                    title: "Finding your libraries",
                    detail: "Checking your connected sources for available libraries.",
                    symbol: "rectangle.stack"
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .empty:
            VStack(alignment: .leading, spacing: 16) {
                if guides.isEmpty {
                    Text("No libraries were found on the servers you added.")
                } else {
                    Label("Playlist added", systemImage: "checkmark.circle")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .failed:
            VStack(spacing: 16) {
                Text("Couldn't load your libraries.")
                    .font(.title3)
                    .plozzForeground(.secondary)
                Button {
                    Task { await loadLibraries() }
                } label: {
                    Label("Try Again", systemImage: "arrow.clockwise")
                }
                .plozzActionButton(role: .secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case let .loaded(all):
            // Clipped scroll wrapped in a card (matching Settings). Inner gutters
            // give the row focus fill/shadow room so it isn't clipped by the card.
            PlozzScrollCard {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        ForEach(smbGroups, id: \.serverKey) { smb in
                            SMBProfileLibrarySection(
                                group: smb, libraries: Dictionary(grouping: all, by: \.accountID),
                                visibility: appState.profileSettings.homeLibraryVisibilityModel,
                                included: { appState.profileFlow.isAccountIncludedInActiveProfile($0) },
                                setIncluded: { id, included in
                                    guard setup?.isCurrent() != false else { return }
                                    appState.profileFlow.setAccount(id, includedInActiveProfile: included)
                                },
                                failures: discovery.failures, retry: { await loadLibraries() }, first: false
                            )
                        }
                        ForEach(groups(from: all).filter { $0.transportKind != .smb }) { group in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 16) {
                                    ProviderBrandMark(provider: group.providerKind, size: 48, mediaShareTransport: group.transportKind)
                                        .frame(width: 48)
                                    Text(group.serverName)
                                        .font(.headline.weight(.semibold))
                                }

                                ForEach(group.libraries) { library in
                                    Toggle(isOn: Binding(
                                        get: { appState.profileSettings.homeLibraryVisibilityModel.isEnabled(library.key) },
                                        set: {
                                            guard setup?.isCurrent() != false else { return }
                                            appState.profileSettings.homeLibraryVisibilityModel.setEnabled($0, for: library.key)
                                        }
                                    )) {
                                        library.library.displayName
                                    }
                                    .toggleStyle(SettingsSwitchToggleStyle())
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 40)
                    .padding(.vertical, 28)
                    .focusSection()
                    .focused($focused, equals: .choices)
                }
            }
        }
    }
    private var smbGroups: [ServerAccountGroup] {
        libraryPickerGroups(from: appState.accountsProviders.accounts.filter {
            accountIDs.contains($0.id)
        }).filter { $0.transportKind == .smb }
    }
}
#endif

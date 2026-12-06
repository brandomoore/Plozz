#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureAuth
import FeatureLiveTV
import FeatureProfiles
import FeatureSettings
import SwiftUI

/// A new profile starts at the first-run provider chooser. Profiles that
/// already have sources review them in the existing Libraries screen.
struct PlozziOSProfileSetupView: View {
    let appModel: PlozziOSAppModel
    let onDone: () -> Void
    @Environment(\.themePalette) private var palette

    private struct ServerDestination: Identifiable {
        let id = UUID()
        let provider: ProviderKind?
        let address: String
    }

    @State private var serverDestination: ServerDestination?

    var body: some View {
        let generation = appModel.profiles.selectionGeneration
        NavigationStack {
            if appModel.profileOnboardingStep == .source {
                sourcePicker
                    .modifier(ProfileSetupControls(appModel: appModel, step: .source, generation: generation))
            } else {
                PlozziOSMyLibrariesSettingsView(
                    appModel: appModel,
                    onAddServer: { showAddServer(provider: nil) },
                    onAddUser: showAddUser(on:),
                    presentation: .profileSetup
                )
                .navigationTitle("Set Up \(appModel.profiles.activeProfile.name)")
                .navigationBarTitleDisplayMode(.inline)
                .modifier(ProfileSetupControls(appModel: appModel, step: .libraries, generation: generation))
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Continue", action: onDone)
                    }
                }
            }
        }
        .guidePreparationOverlay(
            model: appModel.guidePreparation, presenter: appModel.transientStatusPresenter,
            palette: palette
        )
        .offlineStatusOverlay(appModel: appModel, palette: palette)
        .interactiveDismissDisabled()
        .plozzSheet(
            item: $serverDestination, onDismiss: appModel.finishManagedServerPresentation
        ) { destination in
            AddServerView(
                appModel: appModel, initialProvider: destination.provider, initialAddress: destination.address
            )
            .presentationSizing(.page)
        }

        // These belong to the setup cover, not the app root. Keeping them here
        // prevents Home appearing between account/user selection, Plex PIN and
        // the libraries step.
        .plozzSheet(item: .constant(appModel.plexHomeUsers.pendingPlexUserSelection)) { selection in
            PlozziOSPlexUserSelectionView(
                appModel: appModel,
                selection: selection,
                onImportAll: {
                    guard appModel.plexHomeUsers.pendingPlexUserSelection?.id == selection.id else { return .failed }
                    return appModel.importPlexHomeProfilesDuringOnboarding()
                },
                onSelect: { user, all in
                    guard appModel.plexHomeUsers.pendingPlexUserSelection?.id == selection.id else { return false }
                    return appModel.selectPlexUserDuringOnboarding(user, addAllProfiles: all)
                },
                onSetupBack: { appModel.leaveSetupPlexSelection(selection.id, generation: generation, close: false) },
                onSetupClose: { appModel.leaveSetupPlexSelection(selection.id, generation: generation, close: true) }
            )
        }
        .plozzFullScreenCover(item: plexPINBinding) { request in
            PlozziOSPlexPINView(
                model: appModel.plexHomeUsers,
                request: request
            )
        }
        .plozzSheet(item: .constant(appModel.pendingLibrarySelection)) { selection in
            PlozziOSLibrarySelectionView(
                appModel: appModel, accountIDs: selection.accountIDs, selectionID: selection.id
            )
        }
    }

    private var sourcePicker: some View {
        let generation = appModel.profiles.selectionGeneration
        let permitted = appModel.permitsSourceSetup(generation: generation)
            && appModel.profileOnboardingID == appModel.profiles.activeProfileID
        let connected = appModel.connectedSetupAccounts
        let staged = appModel.stagedSetupPlexAccounts
        return ServerOnboardingPage(provider: nil, title: connected.isEmpty ? Text(SettingsCopy.addSource) : Text("Sources")) {
            if !staged.isEmpty {
                SettingsSectionGroup("Choose your Plex user") {
                    Button {
                        appModel.resumeStagedSetupPlex(generation: generation)
                    } label: {
                        HStack {
                            ProviderBrandMark(provider: .plex, size: 32)
                            Text(verbatim: staged.map(\.server.name).formatted(.list(type: .and)))
                        }
                    }
                    .settingsActionRow()
                }
            }
            if !connected.isEmpty {
                SettingsSectionGroup("Connected") {
                    ForEach(connected) { account in
                        HStack {
                            ProviderBrandMark(provider: account.server.provider, size: 32)
                            Text(verbatim: account.server.name)
                            Spacer()
                            Image(systemName: "checkmark").accessibilityHidden(true)
                        }
                    }
                }
                Button("Continue") { appModel.revisitProfileLibraries(generation: generation) }
                    .plozzPageActionButton()
            }
            ServerProviderChoices { provider in
                guard appModel.permitsSourceSetup(generation: generation),
                      appModel.profileOnboardingID == appModel.profiles.activeProfileID else { return }
                showAddServer(provider: provider)
            }
            .disabled(!permitted)
            if let error = appModel.accountError {
                Label { error.text } icon: { Image(systemName: "exclamationmark.triangle") }
            }
        }
        .toolbar {
            if connected.isEmpty && appModel.allowsStandalonePlayback && permitted {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Not Now") { appModel.skipProfileSource(generation: generation) }
                }
            }
        }
    }

    private func showAddUser(on server: MediaServer) {
        appModel.beginAddingUser(on: server)
        serverDestination = ServerDestination(provider: server.provider, address: server.baseURL.absoluteString)
    }

    private func showAddServer(provider: ProviderKind?) {
        appModel.beginManagedServerPresentation()
        serverDestination = ServerDestination(provider: provider, address: "")
    }

    private var plexPINBinding: Binding<PlexHomeUsersModel.PlexPINRequest?> {
        Binding(
            get: { appModel.plexPINRequestForAppPresentation },
            set: { if $0 == nil { appModel.plexHomeUsers.dismissPlexPINIfPresented() } }
        )
    }
}

struct ProfileSetupControls: ViewModifier {
    let appModel: PlozziOSAppModel
    let step: ProfileSetupCheckpoint
    let generation: Int

    func body(content: Content) -> some View {
        content.toolbar {
            if step != .libraries || appModel.canRevisitSource || appModel.permitsSourceSetup(generation: generation) {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Back", systemImage: "chevron.backward") {
                        appModel.goBackInProfileSetup(from: step, generation: generation)
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Close", systemImage: "xmark") {
                    appModel.pauseProfileSetup(from: step, generation: generation)
                }
            }
        }
    }
}

struct PlozziOSServerIdentityPresenter: ViewModifier {
    let appModel: PlozziOSAppModel
    let isEnabled: Bool

    func body(content: Content) -> some View {
        let question = isEnabled ? appModel.presentableIdentityQuestion : nil
        return content.plozzSheet(item: .constant(question)) { presented in
            PlozziOSServerIdentityPromptView(
                appModel: appModel, account: presented.account,
                onDecline: { appModel.declineIdentityPrompt(presented) }
            )
        }
    }
}

/// Reuses the Home-user page from Settings, which is already the screen for this
/// question on iOS — the difference is only that here it's asked rather than
/// gone looking for. See `ProfileServerIdentityPrompts` for why enabling a
/// server later has to ask at all.
struct PlozziOSServerIdentityPromptView: View {
    let appModel: PlozziOSAppModel
    let account: Account
    let onDecline: () -> Void

    var body: some View {
        NavigationStack {
            PlozziOSPlexHomeUserSettingsView(
                appModel: appModel, account: account, onDecline: onDecline
            )
        }
    }
}
/// The whole new-profile setup sequence, in ONE cover.
///
/// One cover switching its content rather than a cover per step: presenting on
/// the step itself would tear the cover down and put a new one up each time, and
/// SwiftUI drops a presentation requested while another is still dismissing —
/// which is exactly how the theme step went missing before.
///
/// A view of its own rather than inline in each presenter: both root and the
/// Settings shell present this (see `ProfileOnboardingOrigin`), and the
/// iOS root's body is already at the type-checker's budget.
struct PlozziOSProfileOnboardingCover: View {
    let appModel: PlozziOSAppModel
    @Environment(\.themePalette) private var palette

    var body: some View {
        let generation = appModel.profiles.selectionGeneration
        let step = appModel.profileOnboardingStep
        let visit = appModel.profileSetupVisit
        let next = {
            guard let step, appModel.profileSetupVisit == visit, appModel.ownsProfileSetupStep(step, generation: generation) else { return }
            appModel.advanceProfileOnboarding()
        }
        ZStack {
            // Never expose the profile picker / tab shell between setup pages.
            AppBackground(palette: palette).ignoresSafeArea()
            switch step {
            case .details:
                if let profile = appModel.profileBeingOnboarded {
                    NavigationStack {
                        ProfileEditorView(
                            editingProfile: profile,
                            photoSourceAccounts: appModel.accountsProviders.navigationAccounts,
                            plexHomeUsersFetcher: { await appModel.plexHomeUsers.plexHomeUsers(forAccountID: $0) },
                            isSetupStep: true,
                            onSave: { appModel.saveSetupDetails($0, generation: generation, continuing: true) },
                            onLiveChange: { appModel.saveSetupDetails($0, generation: generation, continuing: false) },
                            onCancel: { appModel.pauseProfileSetup(from: .details, generation: generation) }
                        )
                    }
                }
            case .source, .libraries:
                PlozziOSProfileSetupView(
                    appModel: appModel,
                    onDone: next
                )
            case .seerr:
                if let profile = appModel.profileBeingOnboarded {
                    NavigationStack {
                        ProfileSeerrSetupView(
                            seer: appModel.seerService,
                            profile: profile,
                            onSelect: { appModel.setSeerrUser($0, for: profile.id) },
                            onContinue: next
                        )
                        .modifier(ProfileSetupControls(appModel: appModel, step: .seerr, generation: generation))
                    }
                } else {
                    Color.clear.onAppear {
                        appModel.advanceProfileOnboarding()
                    }
                }
            case .theme, .navigation:
                NavigationStack {
                    PlozziOSThemeWelcomeView(
                        theme: appModel.settings.theme,
                        onContinue: next
                    )
                    .modifier(ProfileSetupControls(appModel: appModel, step: .theme, generation: generation))
                }
            case .lockOffer:
                if let profile = appModel.profileBeingOnboarded {
                    NavigationStack {
                        ProfileLockOfferView(
                            profile: profile,
                            syncEnabled: SyncSetupFeatureFlag().isEnabled,
                            validatePlexPIN: { await appModel.plexHomeUsers.validatePlexPIN($0, forProfile: profile.id) },
                            onComplete: { lock in
                                guard appModel.profileSetupVisit == visit,
                                      appModel.ownsProfileSetupStep(.lockOffer, generation: generation) else { return }
                                appModel.setLock(lock, forProfile: profile.id)
                                next()
                            },
                            onSkip: next,
                            onBack: { appModel.goBackInProfileSetup(from: .lockOffer, generation: generation) },
                            onClose: { appModel.pauseProfileSetup(from: .lockOffer, generation: generation) }
                        )
                    }
                } else {
                    // The profile was deleted underneath the flow.
                    Color.clear.onAppear {
                        appModel.advanceProfileOnboarding()
                    }
                }
            case nil:
                EmptyView()
            }
        }
        .prepareSeerrSetup(appModel.seerService)
        .id(appModel.profileOnboardingID)
        .interactiveDismissDisabled()
        .transaction { $0.animation = nil }
    }
}
#endif

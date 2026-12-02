#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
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

    @State private var showingAddServer = false
    @State private var addUserServer: MediaServer?
    @State private var selectedProvider: ProviderKind?

    var body: some View {
        NavigationStack {
            if appModel.profileOnboardingStep == .source {
                sourcePicker
            } else {
                PlozziOSMyLibrariesSettingsView(
                    appModel: appModel,
                    onAddServer: showAddServer,
                    onAddUser: showAddUser(on:),
                    presentation: .profileSetup
                )
                .navigationTitle("Set Up \(appModel.profiles.activeProfile.name)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: onDone)
                    }
                }
            }
        }
        .guidePreparationOverlay(
            model: appModel.guidePreparation, presenter: appModel.transientStatusPresenter,
            palette: palette
        )
        .offlineStatusOverlay(appModel: appModel, palette: palette)
        // Setup has to finish deliberately: the model releases the watchlist
        // import when it does, so a swipe-away is handled as an explicit cancel
        // rather than being allowed to strand the profile mid-flow.
        .interactiveDismissDisabled()
        .plozzSheet(
            isPresented: $showingAddServer,
            onDismiss: {
                appModel.finishManagedServerPresentation()
                addUserServer = nil
                selectedProvider = nil
            }
        ) {
            AddServerView(
                appModel: appModel,
                initialProvider: selectedProvider ?? addUserServer?.provider,
                initialAddress: addUserServer?.baseURL.absoluteString ?? ""
            )
            .presentationSizing(.page)
        }

        // These belong to the setup cover, not the app root. Keeping them here
        // prevents Home appearing between account/user selection, Plex PIN and
        // the libraries step.
        .plozzSheet(item: plexUserSelectionBinding) { selection in
            PlozziOSPlexUserSelectionView(
                appModel: appModel,
                selection: selection,
                onImportAll: appModel.importPlexHomeProfilesDuringOnboarding,
                onSelect: appModel.selectPlexUserDuringOnboarding
            )
        }
        .plozzFullScreenCover(item: plexPINBinding) { request in
            PlozziOSPlexPINView(
                model: appModel.plexHomeUsers,
                request: request
            )
        }
        .plozzSheet(item: librarySelectionBinding) { selection in
            PlozziOSLibrarySelectionView(
                appModel: appModel, accountIDs: selection.accountIDs
            )
        }
    }

    private var sourcePicker: some View {
        let generation = appModel.profiles.selectionGeneration
        let permitted = appModel.permitsSourceSetup(generation: generation)
            && appModel.profileOnboardingID == appModel.profiles.activeProfileID
        return ServerOnboardingPage(provider: nil, title: Text(SettingsCopy.addSource)) {
            ServerProviderChoices { provider in
                guard appModel.permitsSourceSetup(generation: generation),
                      appModel.profileOnboardingID == appModel.profiles.activeProfileID else { return }
                selectedProvider = provider
                showAddServer()
            }
            .disabled(!permitted)
            if let error = appModel.accountError {
                Label { error.text } icon: { Image(systemName: "exclamationmark.triangle") }
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Back") { appModel.leaveProfileSourcePicker(generation: generation, skip: false) }
            }
            if appModel.allowsStandalonePlayback && permitted {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Not Now") { appModel.leaveProfileSourcePicker(generation: generation, skip: true) }
                }
            }
        }
    }

    private func showAddUser(on server: MediaServer) {
        addUserServer = server
        appModel.beginAddingUser(on: server)
        showingAddServer = true
    }

    private func showAddServer() {
        appModel.beginManagedServerPresentation()
        showingAddServer = true
    }

    private var plexUserSelectionBinding:
        Binding<PlexHomeUsersModel.PendingPlexUserSelection?>
    {
        Binding(
            get: { appModel.plexHomeUsers.pendingPlexUserSelection },
            set: { if $0 == nil { appModel.cancelPlexUserSelectionDuringOnboarding() } }
        )
    }

    private var plexPINBinding: Binding<PlexHomeUsersModel.PlexPINRequest?> {
        Binding(
            get: { appModel.plexPINRequestForAppPresentation },
            set: { if $0 == nil { appModel.plexHomeUsers.dismissPlexPINIfPresented() } }
        )
    }

    private var librarySelectionBinding:
        Binding<PlozziOSAppModel.PendingLibrarySelection?>
    {
        Binding(
            get: { appModel.pendingLibrarySelection },
            set: { if $0 == nil { appModel.completeLibrarySelection() } }
        )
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
        ZStack {
            // Never expose the profile picker / tab shell between setup pages.
            AppBackground(palette: palette).ignoresSafeArea()
            switch appModel.profileOnboardingStep {
            case .source, .libraries:
                PlozziOSProfileSetupView(
                    appModel: appModel,
                    onDone: { appModel.advanceProfileOnboarding() }
                )
            case .seerr:
                if let profile = appModel.profileBeingOnboarded {
                    ProfileSeerrSetupView(
                        seer: appModel.seerService,
                        profile: profile,
                        onSelect: { user in
                            appModel.setSeerrUser(user, for: profile.id)
                        },
                        onContinue: { appModel.advanceProfileOnboarding() }
                    )
                } else {
                    Color.clear.onAppear {
                        appModel.advanceProfileOnboarding()
                    }
                }
            case .theme:
                NavigationStack {
                    PlozziOSThemeWelcomeView(
                        appModel: appModel,
                        onContinue: { appModel.advanceProfileOnboarding() }
                    )
                }
            case .lockOffer:
                if let profile = appModel.profileBeingOnboarded {
                    ProfileLockOfferView(
                        profile: profile,
                        syncEnabled: SyncSetupFeatureFlag().isEnabled,
                        validatePlexPIN: {
                            await appModel.plexHomeUsers.validatePlexPIN(
                                $0,
                                forProfile: profile.id
                            )
                        },
                        onComplete: { lock in
                            appModel.setLock(lock, forProfile: profile.id)
                            appModel.advanceProfileOnboarding()
                        },
                        onSkip: { appModel.advanceProfileOnboarding() }
                    )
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
        .transaction { $0.animation = nil }
    }
}
#endif

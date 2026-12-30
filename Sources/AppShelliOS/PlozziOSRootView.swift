#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import CrashReporting
import DownloadRuntime
import FeatureAuth
import FeatureHomeCore
import FeatureLiveTV
import FeatureMusic
import FeatureProfiles
import FeatureSettings
import FeatureSyncSetup
import Foundation
import MDBListService
import SeerService
import SwiftUI
import UIKit

typealias PlozziOSUpcomingFeedLoader =
    @Sendable (@escaping @MainActor @Sendable ([UpcomingRelease]) -> Void) async throws -> UpcomingFeedSnapshot

extension EnvironmentValues {
    @Entry var plozziOSUpcomingFeedLoader: PlozziOSUpcomingFeedLoader?
}

extension PlozziOSAppModel {
    var homeHeroSetup: HomeHeroSetup? {
        let generation = profiles.selectionGeneration
        guard pendingFirstRunStep == .seerr || pendingFirstRunStep == .theme
                || (profileOnboardingID == profiles.activeProfileID
                    && [.seerr, .theme, .navigation, .lockOffer].contains(profileOnboardingStep)),
              permitsSourceSetup(generation: generation), !isOfflineMode,
              !requiresLaunchProfileSelection || didCompleteLaunchProfileSelection,
              pendingIdentityAccount == nil, pendingLibrarySelection == nil,
              plexHomeUsers.pendingPlexUserSelection == nil else { return nil }
        return HomeHeroSetup(
            scope: navigationLibrariesScopeKey, selection: generation, accounts: accountsProviders,
            visibility: settings.homeVisibility, settings: settings.hero.effectiveSettings
        )
    }

    var mediaRequestServers: MediaRequestServers? {
        guard allowsHomeContentAccess, !isOfflineMode, !isChangingOfflineMode,
              !profiles.activeProfile.isKids, !profiles.activeProfile.needsSetup else { return nil }
        return MediaRequestServers(profile: profiles.activeProfile, accounts: accountsProviders.homeAccounts)
    }

    var activeMDBListService: MDBListService? {
        mdbListService.availableForPresentation(
            isAuthorized: allowsHomeContentAccess && !isOfflineMode && trackersAreScopedToActiveProfile,
            profile: profiles.activeProfile, activeNamespace: profiles.activeNamespace
        )
    }

    var isPreparingHomeCatalog: Bool {
        allowsHomeContentAccess && !isOfflineMode && !profiles.activeProfile.isKids
            && mdbListService.supportsDeviceAuthorization && !trackersAreScopedToActiveProfile
    }

    var homeCatalogKey: String {
        let scope = navigationLibrariesScopeKey
        if isPreparingHomeCatalog { return "\(scope)#mdblist:preparing" }
        return activeMDBListService?.homeModelKey(scope: scope) ?? scope
    }

    func makeMDBListHome() -> MDBListHomeContext? {
        guard let service = activeMDBListService else { return nil }
        let modelKey = homeCatalogKey
        return MDBListHomeRuntime.make(
            reader: service.homeReader, identitySources: identityIndex.identitySourcesProvider,
            isCurrent: { [weak self] in self?.homeCatalogKey == modelKey },
            allowsDiscovery: { [weak self] in
                guard let self, homeCatalogKey == modelKey else { return false }
                return profiles.activeProfile.allowsMDBListDiscovery(on: accountsProviders.homeAccounts.map(\.account))
            }
        )
    }
}

@MainActor
enum PlozziOSProcessComposition {
    static let appModel = LazyViewState<PlozziOSAppModel>()
}

extension PlozziOSAppModel: SiriMediaSource {
    var siriMediaContext: SiriMediaContext? {
        guard allowsHomeContentAccess, !isChangingOfflineMode,
              plexHomeUsers.plexReauthentication == nil, plexHomeUsers.pendingPlexUserSelection == nil,
              !syncSetup.needsOnboardingChoice, initialSetupRestoration.phase == .hidden else { return nil }
        let online = !isOfflineMode
        let accounts = accountsProviders.homeAccounts
        guard !online || Set(accounts.map(\.account.id)) == Set(accountsProviders.activeAccountIDs(forProfile: profiles.activeProfileID))
        else { return nil }
        let activeMusic = online && music?.authorizationID == PlozziOSMusicRuntime.authorizationID(appModel: self)
        return .init(profile: profiles.activeProfile, generation: profiles.selectionGeneration,
                     authorization: accountsProviders.liveTVAuthorizationID, accounts: online ? accounts : [],
                     hidden: settings.homeVisibility.visibility.disabledKeys, controller: activeMusic ? music?.player.controller : nil,
                     resolver: authenticatedHTTPResolver, live: HomeLiveTVRuntime.model(profileID: profiles.activeProfileID),
                     settings: settings.playback.settings, online: online)
    }
}

extension PlozziOSAppModel: SiriVideoCatalogSource {
    var siriVideoSession: SiriVideoCatalog.Session? {
        let accounts = accountsProviders.resolvedActiveAccounts
        guard allowsHomeContentAccess, !isOfflineMode, !accounts.isEmpty,
              plexHomeUsers.plexReauthentication == nil, plexHomeUsers.pendingPlexUserSelection == nil,
              Set(accounts.map(\.account.id)) == Set(accountsProviders.activeAccountIDs(forProfile: profiles.activeProfileID))
        else { return nil }
        return .init(profile: profiles.activeProfileID,
                     authorization: navigationLibrariesScopeKey + "|" + accountsProviders.liveTVAuthorizationID,
                     accounts: accounts, disabledLibraries: settings.homeVisibility.visibility.disabledKeys, index: identityIndex)
    }
}

public struct PlozziOSRootView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// The reader's text size. Feeds `PlozzMetrics` so the shared type/geometry
    /// table rebuilds when it changes (see where the metrics are injected below).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    @Environment(\.accessibilityReduceTransparency)
    private var systemReduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appModel: PlozziOSAppModel
    @State private var homeViewModelBox = LazyViewState<HomeViewModel>()
    @State private var contentRefreshCoordinator = ContentRefreshCoordinator(profile: .iOS)
    @State private var heroTrailerController = HeroTrailerController()
    @State private var themeMusicController = ThemeMusicController()
    @State private var isLiveTVSelected = false
    @State private var sidebarGeometry = PlozziOSSidebarGeometryModel()
    @State private var showingAddServer = false
    @State private var providerSetupRouter = ManagedProviderSetupRouter()
    @State private var iptvSetup: ManagedProviderSetupRouter.Request?
    @State private var showingSettings = false
    /// Owned here rather than in the tab shell so `receivePairingURL` can see
    /// whether it is up before asking for another sheet.
    @State private var showingProfileSwitcher = false
    @State private var profileSwitcherOnScreen = false
    @State private var profileAccessGateOnScreen = false
    @State private var isSelectingLaunchProfile = false
    @State private var homeEntrance: PlozziOSProfileHomeEntrance?
    @State private var pickerRevision = 0
    /// A pairing link that arrived while a sheet was open — see
    /// `receivePairingURL`.
    @State private var deferredPairingURL: URL?
    @State private var mediaLinks = PlozziOSMediaLinkInbox()
    @State private var pendingWidgetTap: URL?
    @State private var presentedMediaLink: PlozziOSMediaLinkRequest?
    @State private var checkedStartupNotes = false
    @State private var downloadNotifications = PlozziOSDownloadNotificationNavigation.shared
    @State private var notificationDismissals: Set<NotificationPresentation> = []
    /// A synced server the user tapped "Set Up" on, used to pre-fill the Add Server
    /// sheet so they only have to sign in.
    @State private var serverSetupSeed: SyncedAccountDescriptor?
    @State private var additionalUserServer: MediaServer?
    /// Action chosen in the new-server prompt, run after the prompt sheet dismisses so
    /// we never stack two sheets in the same runloop.
    @State private var serverPromptFollowUp: ServerPromptFollowUp?
    /// Drives the "set up from another device" pairing flow launched from the prompt,
    /// carrying which server the user wants signed in (nil = not pairing).
    @State private var pairingServer: SyncedAccountDescriptor?
    /// Cold-launch offers exclude servers explicitly deferred to Settings.
    @State private var showDetectedCover = false
    @State private var detectedSetupServers: [SyncedAccountDescriptor] = []
    /// Set true once we've decided about the detected cover for this launch (shown it,
    /// or the short cold-launch window elapsed), so it never re-pops mid-session.
    @State private var coldLaunchDetectionHandled = false
    /// Defer launching the receive/pairing flow until the detected cover has fully
    /// dismissed, so two full-screen covers never race in the same runloop.
    @State private var detectedFollowUpReceive = false
    /// Drives the unrestricted receive/pairing flow launched from the detected-setup
    /// page (brings the whole household over from the detected device).
    @State private var showReceiveFromDetected = false
    @State private var settingsShellIdentity: (profileID: String, value: String)?
    private var releaseNotes: ReleaseNotesModel { .shared }

    public init(profiles: ProfilesModel) {
        _appModel = State(initialValue: PlozziOSProcessComposition.appModel.value {
            PlozziOSAppModel(profilesModel: profiles)
        })
    }

    init(appModel: PlozziOSAppModel, homeViewModelBox: LazyViewState<HomeViewModel>? = nil) {
        _appModel = State(initialValue: appModel)
        _homeViewModelBox = State(initialValue: homeViewModelBox ?? .init())
    }

    public var body: some View {
        AppLanguageScope(model: appModel.appLanguage) {
            rootContent
        }
        .environment(\.diagnosticSubmissionForm, IssueDiagnosticSubmissionForm(
            sharingEnabled: Binding(
                get: { appModel.crashReporting.isEnabled },
                set: { appModel.crashReporting.isEnabled = $0; appModel.applyCrashReportingPreference() }
            ),
            isConfigured: appModel.crashReportingController.isConfigured
        ))
    }

    private var rootContent: some View {
        Group {
            if needsDiagnosticConsent {
                CrashReportingConsentView { enabled in
                    appModel.crashReporting.isEnabled = enabled
                    appModel.applyCrashReportingPreference()
                }
                .environment(\.themePalette, resolvedPalette)
                .environment(\.colorScheme, resolvedPalette.isLight ? .light : .dark)
            } else if appModel.syncSetup.needsOnboardingChoice {
                ICloudOnboardingView(onChoice: appModel.completeICloudOnboarding)
                    .environment(\.themePalette, resolvedPalette)
                    .environment(\.colorScheme, resolvedPalette.isLight ? .light : .dark)
            } else if appModel.initialSetupRestoration.phase != .hidden {
                ICloudRestorationView(
                    phase: appModel.initialSetupRestoration.phase,
                    activity: appModel.initialSetupRestoration.activity
                        ?? (appModel.providerCredentialSync.isRestoringSignIn ? .signingInToServers : nil),
                    onRetry: appModel.restoreInitialICloudSetup,
                    onSetUpManually: appModel.setUpManuallyAfterICloudRestore
                )
                .environment(\.themePalette, resolvedPalette)
                .environment(\.colorScheme, resolvedPalette.isLight ? .light : .dark)
            } else {
                appContent
                    .environment(
                        \.plozzReduceTransparency,
                        appModel.settings.transparency.preference.reducesTransparency(
                            systemReduceTransparency: systemReduceTransparency
                        )
                    )
                    .task { consumeDeferredPairingURL() }
            }
        }
        .seerRequestDestination(appModel.seerService)
        .signInSyncPermission(
            appModel.providerCredentialSync.publicationPermission,
            canPresent: setupPresentationReady && appModel.isActiveProfileAuthorized
                && !appModel.managementRequiresParentalPIN && !appModel.profiles.activeProfile.needsSetup
                && !needsDiagnosticConsent && !appModel.syncSetup.needsOnboardingChoice
                && appModel.initialSetupRestoration.phase == .hidden
                && !appModel.isSettingsPresented && !releaseNotes.hasPendingStartupNotes
                && appModel.pendingSyncSetupOffer == nil,
            sourceNames: { $0.sourceNames }
        ) { request, allow in
            if appModel.providerCredentialSync.resolvePublicationPermission(request, allow: allow) {
                appModel.scheduleCloudPublish()
            } else {
                appModel.transientStatusPresenter.present(
                    icon: "exclamationmark.triangle", text: "Couldn't save sign-in sync permission.")
            }
        }
        .onChange(
            of: appModel.isActiveProfileAuthorized && !appModel.profiles.activeProfile.needsSetup
                && !appModel.isOfflineMode && appModel.initialSetupRestoration.phase == .hidden,
            initial: true
        ) { _, ready in
            if ready { appModel.continueManualICloudSetupIfReady() }
        }
        .onChange(of: widgetScope, initial: true) { _, scope in
            appModel.homeWidgets.authorize(scope)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            appModel.homeWidgets.authorize(widgetScope)
        }
        .task(id: widgetTapResolution) {
            guard let tap = pendingWidgetTap, let scope = widgetScope, mediaLinkContext.ready else { return }
            guard tap.path == "/\(scope)" else { pendingWidgetTap = nil; return }
            let snapshot = await Task.detached(priority: .userInitiated) { HomeWidgetStore.load() }.value
            guard !Task.isCancelled, widgetScope == scope, pendingWidgetTap == tap,
                  let snapshot, snapshot.scope == scope else { return }
            pendingWidgetTap = nil
            switch snapshot.route(for: tap, authorizedScope: scope) {
            case .upcoming(let id):
                appModel.homeWidgets.selection = .init(id: id, scope: scope)
            case .watching(let url):
                if let link = MediaDeepLink.parse(url) {
                    mediaLinks.receive(link, context: mediaLinkContext)
                    updateMediaLinkPresentation()
                }
            case nil: break
            }
        }
        .onOpenURL { url in
            if url.scheme == "plozz", url.host == "widget" {
                pendingWidgetTap = url
                return
            }
            pendingWidgetTap = nil
            if ExternalPlaybackRuntime.shared.receive(url) { return }
            if let link = MediaDeepLink.parse(url) {
                mediaLinks.receive(link, context: mediaLinkContext)
                updateMediaLinkPresentation()
                return
            }
            if MediaDeepLink.hasReservedRoute(url) { return }
            receivePairingURL(url)
        }
        .onChange(of: mediaLinks.hasPending || presentedMediaLink != nil ? mediaLinkContext : nil) { _, context in
            if context != nil { updateMediaLinkPresentation() }
        }
        .onAppear {
            SiriVideoCatalog.shared.source = appModel
            SiriMediaSession.shared.source = appModel
        }
        .receiveVideoActions(profile: appModel.profiles.activeProfileID,
                             ready: mediaLinkContext.scope != nil && mediaLinkContext.ready && !appModel.isOfflineMode) { link in
            mediaLinks.receive(link, context: mediaLinkContext)
            updateMediaLinkPresentation()
        }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            if let url = activity.webpageURL {
                receivePairingURL(url)
            }
        }
    }

    private var themeMusicAuthorization: ThemeMusicPlaybackAuthorization {
        let scope = appModel.accountsProviders.liveTVAuthorizationID
        return ThemeMusicPlaybackAuthorization(
            id: appModel.isActiveProfileAuthorized ? scope : nil,
            provider: { accountID in
                guard appModel.isActiveProfileAuthorized,
                      appModel.accountsProviders.liveTVAuthorizationID == scope else { return nil }
                return appModel.accountsProviders.homeAccounts.first { $0.account.id == accountID }?.provider
            }
        )
    }

    private var needsDiagnosticConsent: Bool {
        appModel.crashReportingController.isConfigured && appModel.crashReporting.needsConsent
    }

    private var appDownloadContent: some View {
        let setup = appModel.homeHeroSetup
        return Group {
            if !appModel.canEnterApp {
                PlozziOSOnboardingView(appModel: appModel)
            } else if showsLaunchProfilePicker || (showingProfileSwitcher && !appModel.allowsHomeContentAccess
                && !appModel.isAwaitingOtherProfilePIN)
                || homeEntrance.map({ !$0.matches(appModel) || !appModel.allowsHomeContentAccess }) == true {
                // The picker lives outside the shell identity. Don't construct
                // the new viewer's tabs/model while a profile gate owns entry.
                Color.clear
            } else if usesInlineStandaloneFirstRun, appModel.pendingFirstRunStep != nil {
                PlozziOSFirstRunView(
                    step: appModel.pendingFirstRunStep,
                    appModel: appModel,
                    systemColorScheme: systemColorScheme
                )
            } else {
                PlozziOSTabShell(
                    appModel: appModel,
                    homeViewModelBox: homeViewModelBox,
                    onLiveTVActivityChanged: { isLiveTVSelected = $0 },
                    onAddServer: showAddServer,
                    showingSettings: $showingSettings,
                    showingProfileSwitcher: $showingProfileSwitcher,
                    homeEntrance: homeEntrance,
                    onHomeEntranceReady: finishHomeEntrance,
                    deferredPairingURL: $deferredPairingURL,
                    presentedMediaLink: $presentedMediaLink,
                    mediaLinkIsCurrent: { request in
                        let context = mediaLinkContext
                        return presentedMediaLink?.id == request.id && context.scope == request.scope && context.ready
                    },
                    onNotificationPresentationDismissed: { notificationDismissals.remove($0) },
                    systemColorScheme: systemColorScheme
                )
                .allowsHitTesting(!showingProfileSwitcher)
                .accessibilityHidden(showingProfileSwitcher)
            }
        }
        .task(id: setup, priority: .utility) {
            guard let setup else { return }
            await setup.prepare(
                accounts: appModel.accountsProviders, layout: appModel.settings.homeVisibility,
                artwork: appModel.settings.cardStyle.artwork,
                style: horizontalSizeClass == .compact ? .compactPortrait : .landscape,
                isCurrent: { appModel.homeHeroSetup == setup }
            )
        }
        .onChange(of: appModel.isOfflineMode) { _, _ in
            heroTrailerController.stop()
            themeMusicController.stop()
        }
        .scrollContentBackground(.hidden)
        .modifier(MobileProfileSourceRoutes(appModel: appModel, onAdd: showAddServer, onAddUser: { server in
            additionalUserServer = server
            showAddServer()
        }))
        .environment(\.managedProviderSetupRouter, providerSetupRouter)
        .environment(\.profileUnlockAccount, { error in
            guard appModel.isLiveTVProfileAuthorized, !appModel.managementRequiresParentalPIN else { return nil }
            return appModel.accountsProviders.profileUnlockAccount(for: error)
        })
        .background { downloadSelectionPresenter }
        .onChange(of: appModel.isActiveProfileAuthorized) { _, authorized in
            if !authorized { appModel.pendingDownloadSelection = nil }
        }
    }

    private var profileAccessContent: some View {
        appDownloadContent
        .plozzSheet(item: $providerSetupRouter.addressAccount) { account in
            let profileID = appModel.profiles.activeProfileID
            ServerAddressesView(
                account: account, store: appModel.accountStore,
                isAuthorized: {
                    appModel.isActiveProfileAuthorized && !appModel.managementRequiresParentalPIN
                        && appModel.profiles.activeProfileID == profileID && appModel.accountsProviders.activeAccountIDs.contains(account.id)
                },
                onChanged: { appModel.accountsProviders.reloadAccounts(updatingServerAddressesFor: account.id) }
            ).presentationSizing(.page)
        }
        .plozzSheet(item: $providerSetupRouter.reauthenticationAccount) { account in
            PlozziOSAccountReauthenticationView(appModel: appModel, account: account, profilePINOnly: providerSetupRouter.profilePINOnly)
                .presentationSizing(.page)
        }
        .onChange(of: appModel.profiles.activeProfileID) { _, _ in
            providerSetupRouter.addressAccount = nil
            providerSetupRouter.reauthenticationAccount = nil
            contentRefreshCoordinator.reset()
        }
        .onChange(of: providerSetupRouter.request?.id) { _, _ in
            guard let request = providerSetupRouter.request else { return }
            iptvSetup = request
            providerSetupRouter.request = nil
            showAddServer()
        }
        .liveChannelSystemOverlays()
        .onAppear { PlozziOSScreenshotSeed.applyIfRequested(to: appModel) }
        .background(PlozziOSCrashScreenObserver(controller: appModel.crashReportingController))
        .task {
            // Detect on cold launch: fire immediately if the pending set is already
            // warm, and close the cold-launch window after a short grace period so a
            // later (mid-session) detection uses the drawer instead of this cover.
            considerColdLaunchDetection()
            try? await Task.sleep(for: .seconds(8))
            coldLaunchDetectionHandled = true
        }
        .onChange(of: appModel.pendingServersNeedingSetup.map(\.id)) { _, _ in
            considerColdLaunchDetection()
        }
    }

    private var profileScopedPresentationContent: some View {
        profileAccessContent
        .plozzFullScreenCover(isPresented: $showDetectedCover, onDismiss: {
            if detectedFollowUpReceive {
                detectedFollowUpReceive = false
                showReceiveFromDetected = true
            }
        }) {
            PlozziOSDetectedSetupView(
                appModel: appModel,
                servers: detectedSetupServers,
                onSetUpFromDevice: {
                    detectedFollowUpReceive = true
                    showDetectedCover = false
                },
                onSetUpLater: {
                    appModel.deferDetectedSetup(detectedSetupServers.map(\.id))
                    showDetectedCover = false
                }
            )
        }
        .background {
            PlozziOSScenePhaseEffects(appModel: appModel)
        }
        .modifier(PlozziOSSyncSetupOfferPresenter(
            appModel: appModel,
            canPresent: setupPresentationReady && !releaseNotes.hasPendingStartupNotes
                && appModel.isActiveProfileAuthorized && !appModel.managementRequiresParentalPIN
        ))
        .plozzSheet(item: serverPromptBinding, onDismiss: consumeServerPromptFollowUp) { descriptor in
            SyncedServerSetupPrompt(
                descriptor: descriptor,
                palette: resolvedPalette,
                onSignIn: {
                    serverPromptFollowUp = .signIn(descriptor)
                    appModel.clearPendingSyncedServerPrompt()
                },
                onUseOtherDevice: {
                    serverPromptFollowUp = .pairDevice(descriptor)
                    appModel.clearPendingSyncedServerPrompt()
                },
                onNotNow: {
                    serverPromptFollowUp = nil
                    appModel.clearPendingSyncedServerPrompt()
                }
            )
        }
        .plozzFullScreenCover(item: $pairingServer) { descriptor in
            PlozziOSSyncSetupReceiveView(appModel: appModel, requestedServer: descriptor) {
                pairingServer = nil
            }
        }
        .plozzFullScreenCover(isPresented: $showReceiveFromDetected) {
            PlozziOSSyncSetupReceiveView(appModel: appModel) {
                showReceiveFromDetected = false
            }
        }
        .background { AppBackground(palette: resolvedPalette) }
        .id(presentationShellIdentity)
    }

    private var setupPresentationContent: some View {
        // A modifier on the keyed Group can follow its changing child (and
        // restart the picker's entire tile entrance). Give the picker its own
        // sibling identity, independent of the picker -> tabs substitution.
        ZStack {
            profileScopedPresentationContent
                .allowsHitTesting(homeEntrance == nil)
                .accessibilityHidden(homeEntrance != nil)
            if appModel.canEnterApp && (showsLaunchProfilePicker || homeEntrance?.origin == .launch) {
                PlozziOSPickerHost(entrance: homeEntrance) {
                    PlozziOSProfileSelectionView(
                        appModel: appModel,
                        onSelectionStarted: { isSelectingLaunchProfile = true },
                        onComplete: { selectedProfile(from: .launch) }
                    )
                }
                .ignoresSafeArea(.container)
                .id(pickerRevision)
            }
        }
        .onChange(of: appModel.isSettingsPresented) { _, presented in
            if presented {
                themeMusicController.stop()
                heroTrailerController.stop()
            }
            settingsShellIdentity = presented
                ? (appModel.profiles.activeProfileID, shellIdentity) : nil
        }
        .onChange(of: shellIdentity) {
            heroTrailerController.stop()
            themeMusicController.stop()
        }
        // A successful Plex selection changes shellIdentity, not the sheet collecting it.
        // Libraries owns the same question while Settings is presented.
        .modifier(PlozziOSServerIdentityPresenter(
            appModel: appModel, isEnabled: !appModel.isSettingsPresented
                && providerSetupRouter.reauthenticationAccount == nil
                && !showingProfileSwitcher && !showsLaunchProfilePicker && !showingAddServer
        ))
        // Outside the profile-scoped identity, inside its shared environment:
        // changing accounts must not tear down the surface collecting their PIN.
        .plozzFullScreenCover(isPresented: profileAccessGateBinding, onDismiss: {
            profileAccessGateOnScreen = false
        }) {
            PlozziOSProfileAccessGateView(
                appModel: appModel, onCancel: downloadNotifications.cancelPending
            )
            .onAppear { profileAccessGateOnScreen = true }
        }
        .plozzFullScreenCover(isPresented: $showingProfileSwitcher, onDismiss: {
            profileSwitcherOnScreen = false
            consumeDeferredPairingURL()
            notificationDismissals.remove(.profileSwitcher)
        }) {
            PlozziOSPickerHost(entrance: homeEntrance) {
                PlozziOSProfileSelectionView(
                    appModel: appModel,
                    onComplete: { selectedProfile(from: .switcher) },
                    onCancel: { showingProfileSwitcher = false }
                )
            }
            .ignoresSafeArea(.container)
            .id(pickerRevision)
            // Keep the normal Home attached under UIKit's cover; the picker
            // paints its own opaque background, including during PIN checks.
            .presentationBackground(.clear)
            .onAppear { profileSwitcherOnScreen = true }
        }
        // Keep Libraries off the picker (and out of the re-keyed tab shell) until
        // the picker has finished verifying this viewer and its cover has dismissed.
        .plozzFullScreenCover(isPresented: Binding(
            get: {
                !showsLaunchProfilePicker && !showingProfileSwitcher && !profileSwitcherOnScreen && !profileAccessGateOnScreen
                    && appModel.isPresentingProfileOnboarding(from: .launch)
            },
            set: { if !$0 && appModel.isPresentingProfileOnboarding(from: .launch) { appModel.cancelProfileOnboarding() } }
        )) {
            PlozziOSProfileOnboardingCover(appModel: appModel)
                .interactiveDismissDisabled(appModel.initialSetupRestoration.isManualSetupPending)
        }
        .task(id: appModel.plexHomeUsers.pendingPlexPINRequest?.id) {
            appModel.resumeProfileOnboardingIfNeeded()
        }
        .task(id: homeEntrance?.id) {
            guard let request = homeEntrance else { return }
            do { try await ContinuousClock().sleep(until: request.deadline) } catch { return }
            finishHomeEntrance(request, request.profileID)
        }
        .onChange(of: homeEntranceIsInvalid) { _, invalid in
            if invalid, let request = homeEntrance { reconcileHomeEntrance(request) }
        }
        .onDisappear { homeEntrance = nil; isSelectingLaunchProfile = false }
    }

    private func selectedProfile(from origin: PlozziOSProfileHomeEntrance.Origin) {
        if origin == .launch { isSelectingLaunchProfile = false }
        guard canWaitForHome else {
            if origin == .switcher { showingProfileSwitcher = false }
            return
        }
        homeEntrance = .init(origin: origin, profileID: appModel.profiles.activeProfileID,
                             generation: appModel.profiles.selectionGeneration)
        let model = homeViewModelBox.value(forKey: appModel.navigationLibrariesScopeKey, onDiscard: { $0.invalidate() }) {
            PlozziOSTabShell.makeHomeViewModel(appModel: appModel)
        }
        let visibility = appModel.settings.homeVisibility.visibility
        Task { await model.loadIfNeeded(for: visibility) }
    }

    // This is only a presentation delay, never another admission decision.
    // Empty-account Home is the shell's own terminal landing (no Home view).
    private var canWaitForHome: Bool {
        appModel.allowsHomeContentAccess && !appModel.accounts.isEmpty
            && !appModel.pendingStandaloneLiveTVEntry && !showingSettings && !appModel.isSettingsPresented
            && !showingAddServer && !showDetectedCover && pairingServer == nil && !showReceiveFromDetected
            && serverPromptFollowUp == nil && appModel.pendingSyncedServerPrompt == nil
            && appModel.pendingPairingInvite == nil && deferredPairingURL == nil
            && appModel.pendingSyncSetupOffer == nil && !releaseNotes.hasPendingStartupNotes
            && downloadNotifications.pending == nil && downloadNotifications.presentation == nil
    }

    private var homeEntranceIsInvalid: Bool {
        guard let request = homeEntrance else { return false }
        return !request.matches(appModel) || !canWaitForHome || (request.origin == .switcher && !showingProfileSwitcher)
    }

    private func reconcileHomeEntrance(_ request: PlozziOSProfileHomeEntrance) {
        guard homeEntrance?.id == request.id else { return }
        homeEntrance = nil
        if !request.matches(appModel) || appModel.activeProfileNeedsUnlock || appModel.mustChooseProfile
            || appModel.lockedSwitch != nil || appModel.parentalSwitch != nil
            || appModel.plexHomeUsers.pendingPlexPINRequest != nil {
            // A timeout/old readiness callback must never dismiss into a
            // replacement viewer. Return the owning picker to explicit choice.
            pickerRevision += 1
            if request.origin == .launch { isSelectingLaunchProfile = true }
        } else if request.origin == .switcher {
            showingProfileSwitcher = false
        }
    }

    private func finishHomeEntrance(_ request: PlozziOSProfileHomeEntrance, _ profileID: String) {
        guard homeEntrance?.id == request.id, profileID == request.profileID else { return }
        if homeEntranceIsInvalid { reconcileHomeEntrance(request); return }
        request.reveal(reduceMotion: reduceMotion) {
            guard homeEntrance?.id == request.id else { return }
            if homeEntranceIsInvalid { reconcileHomeEntrance(request); return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                homeEntrance = nil
                if request.origin == .switcher { showingProfileSwitcher = false }
            }
        }
    }

    private var appContent: some View {
        setupPresentationContent
        .environment(\.mdbListService, appModel.activeMDBListService)
        .plozzOpaqueNavigationChrome()
        .environment(contentRefreshCoordinator)
        .environment(appModel.settings.playback)
        .background(ContentRefreshLifecycleReader(coordinator: contentRefreshCoordinator))
        .environment(\.familyGuidanceProvider, appModel.familyGuidance)
        .detailPlaybackPreparationEnvironment(
            appModel.detailPlaybackPreparation,
            accountIDs: appModel.accountsProviders.resolvedActiveAccounts.map(\.account.id)
        )
        .environment(\.plozzShowsContentRatings, appModel.settings.contentRatings.showsRatings)
        .environment(\.discPlaybackDefault, appModel.settings.playback.settings.discPlayback)
        .environment(\.useServerVersionFormatting, appModel.settings.playback.settings.useServerVersionFormatting)
        .environment(
            \.versionPickerAudioLanguage,
            appModel.settings.playback.settings.audioLanguagePreference.explicitLanguageCode
        )
        // See the tvOS root: reading `dynamicTypeSize` is what rebuilds the metrics
        // when the reader's text size changes, rather than only on relaunch.
        .environment(
            \.plozzMetrics,
            PlozziOSMediaLayout.metrics(
                density: appModel.settings.density.density,
                dynamicTypeSize: dynamicTypeSize, isRunningOnMac: isRunningOnMac
            )
        )
        .mediaItemActionHandler(appModel.mediaItemActionHandler)
        .onChange(of: appModel.publicMetaDBService.catalogNavigation?.id) { _, request in
            guard request != nil else { return }
            showingSettings = false
        }
        .environment(\.plozzCardCaptionSettings, appModel.settings.cardStyle.captions)
        .environment(
            \.plozzContinueWatchingPresentation,
            ContinueWatchingPresentation(
                visibility: appModel.settings.homeVisibility.visibility
            )
        )
        .environment(\.plozzContinueWatchingPlaybackDetails, appModel.settings.homeVisibility.continueWatchingPlaybackDetails)
        .environment(\.plozzArtworkSettings, appModel.settings.cardStyle.artwork)
        .environment(\.plozzArtworkProviders, appModel.metadataProviderSettingsModel.settings)
        .environment(
            \.plozzCardStyle,
            appModel.settings.cardStyle.style
        )
        .environment(
            \.plozzWatchStatusIndicator,
            appModel.settings.watchIndicator.indicator
        )
        .environment(\.plozzShowsUnwatchedEpisodeCount, appModel.settings.watchIndicator.showsUnwatchedEpisodeCount)
        .environment(\.plozzShowsProgressBars, appModel.settings.watchIndicator.showsProgressBars)
        .environment(\.plozzEpisodeCountBadgeStyle, appModel.settings.watchIndicator.episodeCountStyle)
        .environment(\.plozzWatchIndicatorColor, appModel.settings.watchIndicator.color)
        // See the note in RootView: drives whether an unowned title's corner mark
        // reads as information or as an invitation to request it.
        .environment(\.plozzSeerConnected, appModel.seerService.hasRequestDestination)
        .task(id: appModel.mediaRequestServers, priority: .utility) {
            await appModel.seerService.refreshRequestServers(appModel.mediaRequestServers) { [weak appModel] in
                appModel?.mediaRequestServers
            }
        }
        .environment(
            \.colorScheme,
            resolvedPalette.isLight ? .light : .dark
        )
        .transientStatusOverlay(
            presenter: appModel.transientStatusPresenter,
            palette: resolvedPalette
        )
        .guidePreparationOverlay(
            model: appModel.guidePreparation, presenter: appModel.transientStatusPresenter,
            palette: resolvedPalette
        )
        .offlineStatusOverlay(appModel: appModel, palette: resolvedPalette, isEnabled: !showsLaunchProfilePicker)
        .environment(appModel)
        .environment(appModel.settings.navigation)
        .environment(appModel.settings.homeVisibility)
        .environment(appModel.guidePreparation)
        .environment(appModel.liveTVAlternateAddresses)
        .background { PlozziOSMusicLifecycle(appModel: appModel) }
        .environment(heroTrailerController)
        .themeMusicScope(
            controller: themeMusicController,
            trailerController: heroTrailerController,
            model: appModel.settings.themeMusic,
            background: appModel.settings.heroBackground.settings,
            isBlocked: heroTrailerController.isPlaying || heroTrailerController.isPlaybackSuppressed
                || isLiveTVSelected || appModel.music?.player.controller.hasActivePlayback == true,
            detailAllowed: !appModel.isSettingsPresented && !showingProfileSwitcher
                && appModel.isActiveProfileAuthorized,
            authorization: themeMusicAuthorization,
            authenticatedHTTPResolver: appModel.authenticatedHTTPResolver
        )
        .environment(sidebarGeometry)
        .syncsWindowInterfaceStyle(appModel.settings.theme.theme.preferredColorScheme)
        .modifier(PlozziOSDownloadNotificationRouting(
            navigation: downloadNotifications,
            context: downloadNotificationContext,
            preparePresentation: prepareDownloadNotificationPresentation,
            selectProfile: appModel.selectProfile,
            resolve: {
                appModel.downloads.initializationError == nil
                    ? .resolve($0, records: appModel.downloads.records) : .library
            }
        ))
        .plozzSheet(
            isPresented: $showingAddServer,
            onDismiss: {
                serverSetupSeed = nil
                additionalUserServer = nil
                iptvSetup = nil
                appModel.finishManagedServerPresentation()
                consumeDeferredPairingURL()
                notificationDismissals.remove(.addServer)
            }
        ) {
            AddServerView(
                appModel: appModel,
                initialProvider: iptvSetup == nil ? (additionalUserServer?.provider ?? serverSetupSeed?.provider) : .iptv,
                initialAddress: (additionalUserServer?.baseURL ?? serverSetupSeed?.candidateBaseURLs.first)?.absoluteString ?? "",
                initialIPTVPlaylist: iptvSetup?.playlist, initialIPTVAccount: iptvSetup?.account,
                initialIPTVMode: iptvSetup?.mode ?? .playlist
            )
                .presentationSizing(.page)
        }
        .plozzSheet(
            item: plexUserSelectionBinding
        ) { selection in
            PlozziOSPlexUserSelectionView(appModel: appModel, selection: selection)
        }
        .plozzSheet(
            item: librarySelectionBinding
        ) { selection in
            PlozziOSLibrarySelectionView(
                appModel: appModel, accountIDs: selection.accountIDs
            )
        }
        // Presented ONCE for the whole first-run flow, not per step. Keyed by
        // `item:` the cover tore down and rebuilt on every step change — because
        // FirstRunStep is its own Identifiable id — so the flow dismissed to
        // Home and re-presented between screens. Steps now cross-fade inside it.
        .plozzFullScreenCover(isPresented: firstRunPresentedBinding) {
            PlozziOSFirstRunView(
                step: appModel.pendingFirstRunStep,
                appModel: appModel,
                systemColorScheme: systemColorScheme
            )
        }
        .task(id: releaseNotesStartupReady) {
            if releaseNotesStartupReady {
                releaseNotes.prepareForStartup()
                checkedStartupNotes = true
            }
        }
        .plozzSheet(
            isPresented: Binding(
                get: { releaseNotes.hasPendingStartupNotes },
                set: { presented in
                    if !presented {
                        releaseNotes.dismissStartupNotes()
                    }
                }
            ),
            onDismiss: { releaseNotes.dismissStartupNotes() }
        ) {
            ReleaseNotesStartupView(model: releaseNotes)
                .presentationSizing(.page)
        }
        .installNightShiftOverlay(appModel.settings.nightShift)
        .externalPlayerSupport(
            context: { appModel.externalPlaybackContext() },
            legacySettings: { appModel.settings.playback.settings.externalPlayer },
            onProgress: { try await appModel.finishExternalPlayback($0) }
        )
        .plozzSheet(item: pendingPairingBinding) { pairing in
            Group {
                if let invite = SyncSetupSourceInvite.decode(pairing.invite) {
                    PlozziOSSyncSetupReceiveView(
                        appModel: appModel, sourceInvite: invite,
                        onClose: { appModel.pendingPairingInvite = nil }
                    )
                } else {
                    PlozziOSSyncSetupSendFlow(
                        appModel: appModel,
                        request: .link(pairing.invite),
                        onClose: { appModel.pendingPairingInvite = nil }
                    )
                }
            }
        }
        .environment(\.themePalette, resolvedPalette)
        .environment(\.gradientBackgroundsEnabled, appModel.settings.theme.gradientEnabled)
    }

    @ViewBuilder
    private var downloadSelectionPresenter: some View {
        if let item = appModel.pendingDownloadSelection {
            PlozziOSSingleItemDownloadSheet(item: item) {
                guard appModel.pendingDownloadSelection?.stablePresentationID == item.stablePresentationID else { return }
                appModel.pendingDownloadSelection = nil
            }
            .environment(appModel)
            .id(item.stablePresentationID)
        }
    }

    private struct PlozziOSCrashScreenObserver: View {
        let controller: CrashReportingController

        var body: some View {
            Color.clear
                .frame(width: 0, height: 0)
                .onReceive(NotificationCenter.default.publisher(for: MainThreadStallProbe.contextDidChange)) { _ in
                    controller.setScreen(CrashReportScreen(context: MainThreadStallProbe.context))
                }
        }
    }

    private var resolvedPalette: ThemePalette {
        ThemePalette.palette(
            for: appModel.settings.theme.theme,
            systemColorScheme: systemColorScheme
        )
    }

    private var releaseNotesStartupReady: Bool {
        setupPresentationReady && appModel.pendingSyncSetupOffer == nil
    }

    private var widgetScope: String? {
        showingProfileSwitcher || showsLaunchProfilePicker ? nil : appModel.homeWidgetScope
    }

    private struct WidgetTapResolution: Equatable {
        let url: URL
        let scope: String?
        let revision: UInt64
        let ready: Bool
    }

    private var widgetTapResolution: WidgetTapResolution? {
        pendingWidgetTap.map { .init(url: $0, scope: widgetScope, revision: appModel.homeWidgets.revision, ready: mediaLinkContext.ready) }
    }

    private var mediaLinkContext: PlozziOSMediaLinkInbox.Context {
        let viewer = appModel.allowsHomeContentAccess ? appModel.profiles.activeProfileID : nil
        let scope: PlozziOSMediaLinkRequest.Scope? = viewer != nil && !appModel.accountsProviders.resolvedActiveAccounts.isEmpty
            ? .init(authorization: appModel.accountsProviders.liveTVAuthorizationID,
                    identity: appModel.navigationLibrariesScopeKey,
                    hiddenLibraries: appModel.settings.homeVisibility.visibility.disabledKeys)
            : nil
        let ready = setupPresentationReady && !appModel.isSettingsPresented
            && !needsDiagnosticConsent && !appModel.syncSetup.needsOnboardingChoice
            && appModel.initialSetupRestoration.phase == .hidden && appModel.pendingSyncSetupOffer == nil
            && checkedStartupNotes && !releaseNotes.hasPendingStartupNotes && homeEntrance == nil
            && appModel.plexHomeUsers.pendingPlexUserSelection == nil && providerSetupRouter.reauthenticationAccount == nil
        return .init(viewer: viewer, scope: scope, ready: ready)
    }

    private func updateMediaLinkPresentation() {
        let context = mediaLinkContext
        if !context.ready || presentedMediaLink?.scope != context.scope { presentedMediaLink = nil }
        if let request = mediaLinks.take(in: context) { presentedMediaLink = request }
    }

    private var setupPresentationReady: Bool {
        appModel.canEnterApp
            && !appModel.pendingStandaloneLiveTVEntry
            && !appModel.mustChooseProfile
            && (!appModel.requiresLaunchProfileSelection
                || appModel.didCompleteLaunchProfileSelection)
            && appModel.pendingFirstRunStep == nil
            && !showDetectedCover
            && coldLaunchDetectionHandled
            && !showingSettings
            && !showingProfileSwitcher
            && !showingAddServer
            && pairingServer == nil
            && !showReceiveFromDetected
            && appModel.lockedSwitch == nil
            && appModel.parentalSwitch == nil
            && appModel.plexHomeUsers.pendingPlexPINRequest == nil
            && appModel.pendingIdentityAccount == nil
            && appModel.pendingLibrarySelection == nil
            && appModel.pendingSyncedServerPrompt == nil
            && appModel.pendingPairingInvite == nil
    }

    private var showsLaunchProfilePicker: Bool {
        // Settings owns a newly enabled Plex source's verification/PIN sheet.
        // Replacing its tab shell with the launch picker tears that presenter down.
        let needsPlexLaunchGate = appModel.plexPINRequestForAppPresentation != nil
            && !settingsOwnsActiveProfilePresentation
        return isSelectingLaunchProfile || appModel.mustChooseProfile
            || (!appModel.didCompleteLaunchProfileSelection
                && (appModel.requiresLaunchProfileSelection
                    || needsPlexLaunchGate))
    }

    private var settingsOwnsActiveProfilePresentation: Bool {
        appModel.isSettingsPresented
            && settingsShellIdentity?.profileID == appModel.profiles.activeProfileID
    }

    private var shellIdentity: String {
        if showsLaunchProfilePicker {
            return "profile-picker"
        }
        let profile = appModel.profiles.activeProfile
        return "\(profile.id)#\(appModel.offlineModeGeneration)#"
            + profile.plexPlaybackIdentityKey(
                for: appModel.accountsProviders.homeAccounts.map(\.account)
            )
    }

    private var presentationShellIdentity: String {
        // Settings owns its navigation and nested identity chooser. Rebuild the
        // covered content after dismissal, but never retain a different profile.
        if settingsOwnsActiveProfilePresentation, let settingsShellIdentity {
            return settingsShellIdentity.value
        }
        return shellIdentity
    }

    private var plexUserSelectionBinding:
        Binding<PlexHomeUsersModel.PendingPlexUserSelection?>
    {
        Binding(
            get: {
                // Suppressed during first run: the flow cover renders this step
                // inline, so presenting it here too would stack a sheet on the
                // cover (and reintroduce the dismiss-to-Home hand-off).
                showingSettings || appModel.pendingFirstRunStep != nil || appModel.profileSetupOwnsSourcePresentation
                    ? nil
                    : appModel.plexHomeUsers.pendingPlexUserSelection
            },
            set: { selection in
                if selection == nil {
                    appModel.cancelPlexUserSelectionDuringOnboarding()
                }
            }
        )
    }

    private var profileAccessGateBinding: Binding<Bool> {
        Binding(
            get: {
                guard !showsLaunchProfilePicker, !showingProfileSwitcher,
                      appModel.plexHomeUsers.pendingPlexUserSelection == nil else { return false }
                if appModel.lockedSwitch != nil { return true }
                if appModel.parentalSwitch != nil { return true }
                guard !showingSettings,
                      !appModel.profileSetupOwnsSourcePresentation
                else { return false }
                return appModel.plexPINRequestForAppPresentation != nil
            },
            set: { presented in
                if !presented {
                    appModel.cancelProfileLockPrompt()
                    appModel.cancelParentalSwitch()
                    appModel.plexHomeUsers.dismissPlexPINIfPresented()
                }
            }
        )
    }

    private var librarySelectionBinding:
        Binding<PlozziOSAppModel.PendingLibrarySelection?>
    {
        Binding(
            get: {
                // Same as the Plex-user step: inline during first run, its own
                // sheet when adding a server later.
                showingSettings || appModel.pendingFirstRunStep != nil || appModel.profileSetupOwnsSourcePresentation
                    ? nil
                    : appModel.pendingLibrarySelection
            },
            set: { selection in
                if selection == nil {
                    appModel.completeLibrarySelection()
                }
            }
        )
    }

    /// True while ANY first-run step is pending. The specific step is read inside
    /// the cover so changing it animates in place instead of re-presenting.
    private var firstRunPresentedBinding: Binding<Bool> {
        Binding(
            get: {
                appModel.pendingFirstRunStep != nil
                    && !usesInlineStandaloneFirstRun
            },
            set: { _ in }
        )
    }

    /// Keep standalone setup in the root, behind its ordinary profile picker
    /// and access-gate cover, instead of mounting tabs beneath a new cover.
    private var usesInlineStandaloneFirstRun: Bool {
        appModel.allowsStandalonePlayback && !appModel.admissionContext.hasMediaAccounts
    }

    /// Takes a pairing link, waiting for an open sheet to close first.
    ///
    /// A link can arrive while the app is already foreground with Settings or the
    /// profile picker up. The pairing sheet lives on the root, and one requested
    /// from under an open sheet is the arrangement SwiftUI drops — silently, and
    /// with `pendingPairingInvite` left set so it is never re-requested, which
    /// means the link simply does nothing until relaunch.
    private func receivePairingURL(_ url: URL) {
        guard !needsDiagnosticConsent, !appModel.syncSetup.needsOnboardingChoice,
              appModel.initialSetupRestoration.phase == .hidden else {
            deferredPairingURL = url
            return
        }
        guard showingSettings || showingProfileSwitcher || showingAddServer else {
            appModel.handleIncomingURL(url)
            return
        }
        deferredPairingURL = url
        showingSettings = false
        showingProfileSwitcher = false
        showingAddServer = false
    }

    /// Raises a link parked by `receivePairingURL` now that the sheet that was
    /// covering the root has actually gone.
    private func consumeDeferredPairingURL() {
        guard let url = deferredPairingURL else { return }
        deferredPairingURL = nil
        appModel.handleIncomingURL(url)
    }

    enum NotificationPresentation: Hashable {
        case settings, profileSwitcher, addServer
    }

    private func prepareDownloadNotificationPresentation() {
        guard downloadNotifications.pending != nil else { return }
        if showingSettings || appModel.isSettingsPresented {
            notificationDismissals.insert(.settings)
            showingSettings = false
        }
        if showingProfileSwitcher {
            notificationDismissals.insert(.profileSwitcher)
            showingProfileSwitcher = false
        }
        if showingAddServer {
            notificationDismissals.insert(.addServer)
            showingAddServer = false
        }
    }

    private var downloadNotificationContext: PlozziOSDownloadNotificationNavigation.Context {
        let request = downloadNotifications.pending
        let targetProfileID = request?.target.profileID
        let downloads = appModel.downloads
        return .init(
            requestID: request?.id,
            targetExists: appModel.profiles.profiles.contains { $0.id == targetProfileID },
            activeProfileID: appModel.profiles.activeProfileID,
            canEnterApp: appModel.canEnterApp,
            profileIsAuthorized: appModel.isActiveProfileAuthorized,
            profileGateIsPresented: profileAccessGateBinding.wrappedValue,
            downloadsAreReady: downloads.profileID == targetProfileID
                && (downloads.hasLoadedRecords || downloads.initializationError != nil),
            presentationIsAvailable: notificationDismissals.isEmpty
                && !showingSettings && !appModel.isSettingsPresented
                && !showingProfileSwitcher && !showingAddServer
                && !showDetectedCover && !showReceiveFromDetected && pairingServer == nil
                && appModel.pendingPairingInvite == nil
                && !releaseNotes.hasPendingStartupNotes
                && appModel.pendingSyncedServerPrompt == nil
        )
    }

    private var pendingPairingBinding: Binding<PendingPairing?> {
        Binding(
            get: { appModel.pendingPairingInvite.map(PendingPairing.init(invite:)) },
            set: { newValue in
                if newValue == nil { appModel.pendingPairingInvite = nil }
            }
        )
    }

    private func showAddServer() {
        guard !appModel.isOfflineMode else {
            appModel.transientStatusPresenter.present(icon: "wifi.slash", text: "Unavailable in Offline Mode.")
            return
        }
        if let additionalUserServer { appModel.beginAddingUser(on: additionalUserServer) }
        else { appModel.beginManagedServerPresentation() }
        showingAddServer = true
    }

    /// Adopt a server synced from another device: open the Add Server sheet pre-filled
    /// with its provider + address, so the user only has to sign in.
    private func setUpPendingSyncedServer(_ descriptor: SyncedAccountDescriptor) {
        guard let descriptor = appModel.accountsProviders.scopedSetupDescriptors([descriptor]).first else { return }
        serverSetupSeed = descriptor
        showAddServer()
    }

    /// Presentation binding for the one-time new-server prompt. Clearing it (a button
    /// tap or a swipe-down) dismisses the sheet.
    private var serverPromptBinding: Binding<SyncedAccountDescriptor?> {
        Binding(
            // Suppress the mid-session drawer while the full-page "we found your setup"
            // cover is (or is about to be) presented at cold launch, so the two don't
            // fight over the same server.
            get: {
                guard !appModel.isSettingsPresented && !showDetectedCover && !detectedFollowUpReceive,
                      let prompt = appModel.pendingSyncedServerPrompt else { return nil }
                return appModel.accountsProviders.scopedSetupDescriptors([prompt]).first
            },
            set: { if $0 == nil { appModel.clearPendingSyncedServerPrompt() } }
        )
    }

    private func considerColdLaunchDetection() {
        guard !coldLaunchDetectionHandled else { return }
        let offers = appModel.pendingSetupOffers
        guard !offers.isEmpty else { return }
        coldLaunchDetectionHandled = true
        detectedSetupServers = offers
        // The cover supersedes the drawer for these servers this launch.
        appModel.clearPendingSyncedServerPrompt()
        showDetectedCover = true
    }

    /// Run the action chosen in the prompt once its sheet has fully dismissed. A
    /// swipe-to-dismiss leaves `serverPromptFollowUp == nil`, which behaves like
    /// "Not Now" (the server still lives under Settings ▸ iCloud Sync).
    private func consumeServerPromptFollowUp() {
        guard let follow = serverPromptFollowUp else { return }
        serverPromptFollowUp = nil
        switch follow {
        case .signIn(let descriptor):
            setUpPendingSyncedServer(descriptor)
        case .pairDevice(let descriptor):
            pairingServer = descriptor
        }
    }
}

/// Keeps scene-environment invalidation out of the full app root. Process
/// lifecycle admission is driven independently by UIKit scene notifications.
private struct PlozziOSScenePhaseEffects: View {
    @Environment(\.scenePhase) private var scenePhase
    let appModel: PlozziOSAppModel

    var body: some View {
        Color.clear
            .onChange(of: scenePhase, initial: true) { _, newPhase in
                if newPhase == .active {
                    appModel.accountsProviders.retryUnconfirmedCredentials()
                    appModel.accountsProviders.refreshProfilePhotos()
                    appModel.syncCloudOnForeground()
                }
            }
            .onChange(of: appModel.isActiveProfileAuthorized) { _, authorized in
                if authorized { appModel.retryWatchOutboxIfAllowed() }
            }
            .onChange(of: appModel.profiles.activeProfileID) { _, _ in
                appModel.retryWatchOutboxIfAllowed()
            }
    }
}

private struct PendingPairing: Identifiable {
    let invite: String
    var id: String { invite }
}

enum PlozziOSDestination: Identifiable, Hashable {
    case home
    case watchlist
    case upcoming
    case liveTV
    case downloads
    case music
    case search
    case settings
    case allLibraries
    case library(String)

    var id: Self { self }

    var rawValue: String {
        switch self {
        case .home: "home"
        case .watchlist: "watchlist"
        case .upcoming: "upcoming"
        case .liveTV: "liveTV"
        case .downloads: "downloads"
        case .music: "music"
        case .search: "search"
        case .settings: "settings"
        case .allLibraries: "allLibraries"
        case let .library(key): "library:\(key)"
        }
    }

    init?(rawValue: String) {
        switch rawValue {
        case "home": self = .home
        case "watchlist": self = .watchlist
        case "upcoming": self = .upcoming
        case "liveTV": self = .liveTV
        case "downloads": self = .downloads
        case "music": self = .music
        case "search", "discover": self = .search
        case "settings": self = .settings
        case "allLibraries": self = .allLibraries
        default:
            guard rawValue.hasPrefix("library:") else { return nil }
            self = .library(String(rawValue.dropFirst("library:".count)))
        }
    }

    var diagnosticCategory: String {
        if case .library = self { return "library" }
        if self == .allLibraries { return "library" }
        return rawValue
    }

    var title: LocalizedStringResource {
        switch self {
        case .home: "Home"
        case .watchlist: "Watchlist"
        case .upcoming: "Upcoming"
        case .liveTV: "Live TV"
        case .downloads: "Downloads"
        case .music: "Music"
        case .search: "Search"
        case .settings: "Settings"
        case .allLibraries: AllLibrariesBrowse.title
        case .library: "Libraries"
        }
    }

    var navigationKey: String {
        if case let .library(key) = self { return key }
        return "plozz.navigation.\(rawValue)"
    }

    var systemImage: String {
        switch self {
        case .home: "house"
        case .watchlist: "bookmark"
        case .upcoming: "calendar"
        case .liveTV: "antenna.radiowaves.left.and.right"
        case .downloads: "arrow.down.circle"
        case .music: "music.note"
        case .search: "magnifyingglass"
        case .settings: "gearshape"
        case .allLibraries: "square.stack.3d.up"
        case .library: "rectangle.stack"
        }
    }
}

/// Performs the capture rig's tab requests. See ``PlozziOSScreenshotDirector``.
private struct PlozziOSScreenshotTabRouter: View {
    let director: PlozziOSScreenshotDirector
    let onSelect: (String) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .task(id: director.tab) {
                guard let tab = director.tab else { return }
                director.tab = nil
                onSelect(tab)
                director.finish(.ok)
            }
    }
}

struct PlozziOSNavigationBackground: ViewModifier {
    var hidesRegularTabBackdrop = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        let hidesTabBackdrop = isRunningOnMac || (hidesRegularTabBackdrop && horizontalSizeClass == .regular)
        if #available(iOS 26.0, *) {
            let opaqueChrome = systemReduceTransparency || reduceTransparency
            content
                .toolbarBackground(hidesTabBackdrop || opaqueChrome ? .hidden : .automatic, for: .tabBar)
                // Hide only the full-width edge backdrop; native controls keep their opaque treatment.
                .scrollEdgeEffectHidden(isRunningOnMac || opaqueChrome, for: .top)
                .scrollEdgeEffectHidden(opaqueChrome, for: .bottom)
        } else {
            content
                .toolbarBackground(hidesTabBackdrop ? .hidden : .automatic, for: .tabBar)
        }
    }
}

@MainActor
final class PlozziOSProfileHomeEntrance {
    enum Origin { case launch, switcher }
    let id = UUID()
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    let origin: Origin
    let profileID: String
    let generation: Int
    fileprivate weak var pickerView: UIView?
    fileprivate weak var flight: PlozziOSProfileAvatarFlight?
    fileprivate private(set) var isRevealing = false

    init(origin: Origin, profileID: String, generation: Int) {
        self.origin = origin
        self.profileID = profileID
        self.generation = generation
    }

    func matches(_ app: PlozziOSAppModel) -> Bool {
        app.profiles.activeProfileID == profileID && app.profiles.selectionGeneration == generation
    }

    func reveal(reduceMotion: Bool, completion: @escaping () -> Void) {
        guard !isRevealing else { return }
        isRevealing = true
        guard !reduceMotion, let pickerView, pickerView.window != nil else {
            completion()
            return
        }
        pickerView.isUserInteractionEnabled = false
        pickerView.accessibilityElementsHidden = true
        // Submit the complete fade to the compositor before Home's first layout.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock(completion)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.34
        // Keep both endpoints in one compositor transaction, even if Home
        // becomes ready before the identity has finished traveling.
        let readyAt = CACurrentMediaTime()
        let landedAt = flight?.profileID == profileID ? flight?.landsAt : nil
        fade.beginTime = pickerView.layer.convertTime(max(readyAt, landedAt ?? readyAt) + 0.60, from: nil)
        fade.fillMode = .backwards
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        pickerView.layer.opacity = 0
        pickerView.layer.add(fade, forKey: "picker-reveal")
        CATransaction.commit()
        CATransaction.flush()
    }
}

private struct PlozziOSPickerHost: UIViewControllerRepresentable {
    let entrance: PlozziOSProfileHomeEntrance?
    @ViewBuilder let selection: () -> PlozziOSProfileSelectionView

    func makeCoordinator() -> PlozziOSProfileAvatarFlight { PlozziOSProfileAvatarFlight() }

    private func hostedSelection(_ context: Context) -> AnyView {
        AnyView(selection().environment(\.plozziOSPickerFlight, context.coordinator)
            .environment(\.self, context.environment))
    }

    func makeUIViewController(context: Context) -> UIHostingController<AnyView> {
        let host = UIHostingController(rootView: hostedSelection(context))
        host.view.backgroundColor = .clear
        host.view.layer.allowsGroupOpacity = true
        return host
    }

    func updateUIViewController(_ host: UIHostingController<AnyView>, context: Context) {
        host.rootView = hostedSelection(context)
        entrance?.pickerView = host.view
        entrance?.flight = context.coordinator
        if entrance?.isRevealing != true, host.view.layer.opacity == 0 {
            host.view.layer.removeAnimation(forKey: "picker-reveal")
            host.view.layer.opacity = 1
            host.view.isUserInteractionEnabled = true
            host.view.accessibilityElementsHidden = false
        }
    }
}

struct PlozziOSTabShell: View {
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(PlozziOSSidebarGeometryModel.self)
    private var sidebarGeometry
    @Environment(HeroTrailerController.self)
    private var heroTrailerController
    @State private var selectedDestination: PlozziOSDestination = .home
    @State private var isShowingMorePage = false
    @State private var overflowNavigation = PlozziOSOverflowNavigation()
    @State private var hasVisibleSettingsNavigationEntry = false
    @State private var hasVisibleBottomTabBar = false
    @State private var lastContentDestination: PlozziOSDestination = .home
    @State private var retainsExplicitLiveTVEntry = false
    @State private var retainsExplicitHomeEntry = false
    @State private var retainsExplicitWatchlistEntry = false
    @State private var retainsExplicitDownloadEntry = false
    @State private var downloadNavigationID: UUID?
    @State private var searchNavigationID: UUID?
    @State private var spokenSearch: SiriMediaSession.Search?
    @State private var hasChosenNavigationDestination = false
    @State private var scrollToTopRequest = 0
    @State private var searchFocusRequest = 0
    let homeViewModelBox: LazyViewState<HomeViewModel>
    @Environment(\.plozziOSUpcomingFeedLoader) private var upcomingFeedLoader
    var sharedHomeViewModel: HomeViewModel {
        homeViewModelBox.value(forKey: homeContentIdentity, onDiscard: { $0.invalidate() }) {
            Self.makeHomeViewModel(appModel: appModel)
        }
    }

    private var upcomingScopeKey: String {
        UpcomingFeedLoader.scopeKey(
            profileID: appModel.profiles.activeProfileID,
            accounts: appModel.upcomingAccounts,
            requestIdentity: appModel.seerService.requestIdentity,
            connectionRevision: appModel.seerService.connectionRevision,
            language: locale.identifier, regionCode: Locale.current.region?.identifier
        )
    }

    private func refreshUpcoming() async {
        let scope = upcomingScopeKey
        let accounts = appModel.upcomingAccounts
        let saved = appModel.resolvedUniversalWatchlistItems(candidates: [])
        let region = Locale.current.region?.identifier
        let language = locale.identifier
        let identity = appModel.seerService.requestIdentity
        let seer = appModel.seerService
        let cacheScope = UpcomingFeedLoader.scopeKey(
            profileID: appModel.profiles.activeProfileID, accounts: accounts,
            requestIdentity: identity, connectionRevision: nil, language: language,
            regionCode: region, requestServerURL: seer.savedBaseURLString
        )
        let isCurrent: @MainActor @Sendable () -> Bool = {
            appModel.isLiveTVProfileAuthorized && upcomingScopeKey == scope
        }
        await sharedHomeViewModel.upcoming.refresh(
            scope: scope, namespace: appModel.profiles.activeNamespace,
            cacheScope: upcomingFeedLoader == nil ? cacheScope : nil,
            rehydrate: appModel.mediaItemActionHandler.rehydratePersistedArtwork,
            isCurrent: isCurrent
        ) { progress in
            if let upcomingFeedLoader {
                return try await upcomingFeedLoader(progress)
            }
            return try await UpcomingFeedLoader.load(
                accounts: accounts, watchlist: saved, regionCode: region,
                interval: UpcomingFeedLoader.window(),
                requestedTitles: {
                    try await seer.personallyRequestedTitles(identity: identity, language: language)
                },
                isCurrent: isCurrent, onProgress: progress
            )
        }
    }
    /// The profile picker opened deliberately (from Settings) rather than at
    /// launch. Presented from the ROOT so the Parental PIN and profile-lock gates
    /// it can raise aren't asked for from underneath the Settings sheet — the
    /// arrangement that fails silently.
    /// Set while Settings is closing, so the picker can be raised from its
    /// `onDismiss` rather than in the same turn as the dismissal.
    @State private var wantsProfileSwitcher = false
    /// A direct Settings selection waits for that sheet to finish dismissing.
    @State private var pendingSwitchProfileID: String?

    /// Raises a link parked by `PlozziOSRootView.receivePairingURL` now that the
    /// sheet that was covering the root has actually gone.
    private func consumeDeferredPairingURL() {
        guard let url = deferredPairingURL else { return }
        deferredPairingURL = nil
        appModel.handleIncomingURL(url)
    }
    let appModel: PlozziOSAppModel
    let onAddServer: () -> Void
    @Binding var showingSettings: Bool
    @Binding var showingProfileSwitcher: Bool
    let homeEntrance: PlozziOSProfileHomeEntrance?
    let onHomeEntranceReady: @MainActor (PlozziOSProfileHomeEntrance, String) -> Void
    /// A pairing link parked until this shell's sheets have closed — see
    /// `PlozziOSRootView.receivePairingURL`.
    @Binding var deferredPairingURL: URL?
    @Binding var presentedMediaLink: PlozziOSMediaLinkRequest?
    let mediaLinkIsCurrent: @MainActor (PlozziOSMediaLinkRequest) -> Bool
    let onNotificationPresentationDismissed: (PlozziOSRootView.NotificationPresentation) -> Void
    let systemColorScheme: ColorScheme
    let onLiveTVActivityChanged: (Bool) -> Void

    init(
        appModel: PlozziOSAppModel,
        homeViewModelBox: LazyViewState<HomeViewModel>,
        onLiveTVActivityChanged: @escaping (Bool) -> Void = { _ in },
        onAddServer: @escaping () -> Void,
        showingSettings: Binding<Bool>,
        showingProfileSwitcher: Binding<Bool>,
        homeEntrance: PlozziOSProfileHomeEntrance? = nil,
        onHomeEntranceReady: @escaping @MainActor (PlozziOSProfileHomeEntrance, String) -> Void = { _, _ in },
        deferredPairingURL: Binding<URL?>,
        presentedMediaLink: Binding<PlozziOSMediaLinkRequest?> = .constant(nil),
        mediaLinkIsCurrent: @escaping @MainActor (PlozziOSMediaLinkRequest) -> Bool = { _ in false },
        onNotificationPresentationDismissed:
            @escaping (PlozziOSRootView.NotificationPresentation) -> Void = { _ in },
        systemColorScheme: ColorScheme
    ) {
        self.appModel = appModel
        self.homeViewModelBox = homeViewModelBox
        self.onLiveTVActivityChanged = onLiveTVActivityChanged
        self.onAddServer = onAddServer
        _showingSettings = showingSettings
        _showingProfileSwitcher = showingProfileSwitcher
        self.homeEntrance = homeEntrance
        self.onHomeEntranceReady = onHomeEntranceReady
        _deferredPairingURL = deferredPairingURL
        _presentedMediaLink = presentedMediaLink
        self.mediaLinkIsCurrent = mediaLinkIsCurrent
        self.onNotificationPresentationDismissed = onNotificationPresentationDismissed
        self.systemColorScheme = systemColorScheme
        let visible = Self.configuredDestinations(appModel: appModel)
        let initial: PlozziOSDestination
        initial = AppAdmissionNavigation.initialSelection(
            current: .home,
            visible: visible,
            liveTV: .liveTV,
            fallback: .settings,
            admission: appModel.admissionContext,
            hasPendingLiveTVEntry: appModel.pendingStandaloneLiveTVEntry,
            prefersLiveTV: Self.navigationAvailability(appModel: appModel).prefersLiveTV
        )
        _selectedDestination = State(initialValue: initial)
        _lastContentDestination = State(initialValue: initial)
    }

    static func configuredDestinations(appModel: PlozziOSAppModel) -> [PlozziOSDestination] {
        let navigation = appModel.settings.navigation
        let libraries = appModel.visibleNavigationLibraries
        let libraryKeys = Set(libraries.map(\.key))
        return navigation.resolvedLayout(
            additionallyHiddenKeys: automaticallyHiddenNavigationKeys(appModel: appModel)
        )
            .sections(
                available: navigation.availableNavigationKeys(
                    NavigationDestinationDefaults.iOS(
                        visibleLibraries: libraries, hasMusic: appModel.music?.availability.hasMusic == true
                    )
                ),
                requiredEnabled: navigation.requiredNavigationKeys
            ).enabled
            .compactMap { key -> PlozziOSDestination? in
                switch key {
                case NavigationLibraryLayout.homeKey: return .home
                case NavigationLibraryLayout.watchlistKey: return .watchlist
                case NavigationLibraryLayout.upcomingKey: return .upcoming
                case NavigationLibraryLayout.liveTVKey: return .liveTV
                case NavigationLibraryLayout.searchKey: return .search
                case NavigationLibraryLayout.downloadsKey: return .downloads
                case NavigationLibraryLayout.musicKey: return .music
                case NavigationLibraryLayout.settingsKey: return .settings
                case NavigationLibraryLayout.allLibrariesKey: return .allLibraries
                default: return libraryKeys.contains(key) ? .library(key) : nil
                }
            }
    }

    static func homeRowFallbacks(
        appModel: PlozziOSAppModel, viewModel: HomeViewModel, preparingLiveTV: Bool
    ) -> HomePresentationRow.Fallbacks {
        viewModel.presentationFallbacks(
            upcomingAvailable: appModel.isLiveTVProfileAuthorized && navigationAvailability(appModel: appModel).hasUpcomingContent,
            preparingLiveTV: preparingLiveTV
        )
    }

    private static func navigationAvailability(appModel: PlozziOSAppModel) -> NavigationContentAvailability {
        let navigation = appModel.settings.navigation
        return NavigationContentAvailability(
            accounts: appModel.accountsProviders.navigationAccounts,
            libraries: navigation.contentLibraries,
            discoveredAccountIDs: navigation.discoveredAccountIDs,
            disabledLibraryKeys: appModel.settings.homeVisibility.visibility.disabledKeys,
            hasDiscoverySearch: appModel.seerService.hasRequestDestination,
            hasWatchlistItems: navigation.hasWatchlistItems,
            hasWatchlistTitles: navigation.hasWatchlistTitles
        )
    }

    static func automaticallyHiddenNavigationKeys(appModel: PlozziOSAppModel) -> Set<String> {
        NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys(
            available: NavigationDestinationDefaults.iOS(
                visibleLibraries: appModel.visibleNavigationLibraries,
                hasMusic: appModel.music?.availability.hasMusic == true
            ),
            hasUpcomingContent: navigationAvailability(appModel: appModel).hasUpcomingContent
        )
    }

    private func refreshWatchlistNavigation() {
        if let availability = appModel.navigationWatchlistAvailability {
            appModel.settings.navigation.hasWatchlistItems = availability.hasItems
            appModel.settings.navigation.hasWatchlistTitles = availability.hasTitles
        }
    }

    private var tabDestinations: [PlozziOSDestination] {
        var configured = Self.configuredDestinations(appModel: appModel)
        if retainsExplicitHomeEntry, !configured.contains(.home) {
            configured.insert(.home, at: 0)
        }
        if retainsExplicitDownloadEntry, !configured.contains(.downloads) {
            configured.append(.downloads)
        }
        if retainsExplicitWatchlistEntry, !configured.contains(.watchlist) {
            configured.append(.watchlist)
        }
        return AppAdmissionNavigation.destinations(
            configured,
            liveTV: .liveTV,
            includesExplicitEntry: (appModel.allowsStandalonePlayback && appModel.pendingStandaloneLiveTVEntry)
                || retainsExplicitLiveTVEntry
        )
    }

    private var effectiveSelectedDestination: PlozziOSDestination {
        if appModel.pendingStandaloneLiveTVEntry && appModel.allowsStandalonePlayback {
            return .liveTV
        }
        return resolvedDestination(selectedDestination)
    }

    private var visibleTabDestination: PlozziOSDestination? {
        guard !isShowingMorePage else { return nil }
        // More pushes the row natively without necessarily updating TabView.selection.
        if let index = overflowNavigation.visibleDestinationIndex, tabDestinations.indices.contains(index) {
            return tabDestinations[index]
        }
        return effectiveSelectedDestination
    }

    private var searchIsFrontmost: Bool {
        !showingSettings && !showingProfileSwitcher && visibleTabDestination == .search
    }

    private var liveTVIsActive: Bool {
        visibleTabDestination == .liveTV
    }

    private var destinationSelection: Binding<PlozziOSDestination> {
        Binding(
            get: { effectiveSelectedDestination },
            set: { destination in
                if usesOpaqueBottomBar, destination == effectiveSelectedDestination,
                   destination != .settings, !isShowingMorePage {
                    scrollToTopRequest &+= 1
                    if destination == .search { searchFocusRequest &+= 1 }
                }
                openDestination(destination)
            }
        )
    }

    private func openDestination(_ destination: PlozziOSDestination) {
        hasChosenNavigationDestination = true
        if destination == .settings {
            showSettings()
        } else {
            selectDestination(destination)
        }
    }

    private func selectDestination(_ destination: PlozziOSDestination) {
        isShowingMorePage = false
        selectedDestination = resolvedDestination(destination)
    }

    private func consumeStandaloneEntryIfNeeded() {
        guard appModel.pendingStandaloneLiveTVEntry, appModel.allowsStandalonePlayback else { return }
        retainsExplicitLiveTVEntry = true
        selectDestination(.liveTV)
        lastContentDestination = .liveTV
        appModel.consumeStandaloneLiveTVEntryIntent()
    }

    private var tabDestinationKey: String {
        tabDestinations.map(\.rawValue).joined(separator: "|")
    }

    private func resolvedDestination(
        _ destination: PlozziOSDestination
    ) -> PlozziOSDestination {
        tabDestinations.contains(destination)
            ? destination
            : (tabDestinations.first ?? .settings)
    }

    @ViewBuilder
    private func tabContent(for destination: PlozziOSDestination) -> some View {
        let isOverflow = tabDestinations.firstIndex(of: destination).map(overflowNavigation.destinationIndices.contains) ?? false
        if destination == .music {
            destinationContent(for: destination, keepsNavigationBar: isOverflow)
                .plozzOpaqueNavigationChrome()
                .environment(\.plozziOSIsOverflowDestination, isOverflow)
                .environment(\.plozziOSOverflowNavigation, overflowNavigation)
        } else {
            NavigationStack {
                destinationContent(for: destination, keepsNavigationBar: isOverflow)
                    // Keep the stack itself directly hosted by Tab so iPad can merge its toolbar.
                    .plozzOpaqueNavigationChrome()
                    .toolbar {
                        if isOverflow, destination != .downloads {
                            PlozziOSOverflowBackToolbarItem(action: overflowNavigation.returnToMore)
                        }
                    }
                    .environment(\.plozziOSIsOverflowDestination, isOverflow)
                    .environment(\.plozziOSOverflowNavigation, overflowNavigation)
                    .plozzOpaqueNavigationChrome()
            }
            .id(destination == .downloads ? downloadNavigationID : destination == .search ? searchNavigationID : nil)
        }
    }

    @ViewBuilder
    private func destinationContent(
        for destination: PlozziOSDestination, keepsNavigationBar: Bool = false
    ) -> some View {
        if appModel.isOfflineMode && destination == .liveTV {
            PlozziOSOfflineUnavailableView()
        } else {
        switch destination {
        case .music:
            if let music = appModel.music {
                PlozziOSMusicDestination(appModel: appModel, music: music, onShowSettings: showSettings)
            }
        case .home:
            PlozziOSDestinationView(
                destination: .home,
                appModel: appModel,
                sharedHomeViewModel: sharedHomeViewModel,
                onAddServer: onAddServer,
                onShowSettings: showSettings
            )
            .environment(
                \.plozziOSHomeIsFrontmost,
                effectiveSelectedDestination == .home && !isShowingMorePage && !showingSettings
            )
            .environment(\.openWatchlist, {
                retainsExplicitWatchlistEntry = true
                openDestination(.watchlist)
            })
            .plozziOSLibraryDestination(appModel: appModel)
            .plozziOSItemNavigation(
                appModel: appModel, registersScreenshotRouting: true,
                acceptsCatalogNavigation: effectiveSelectedDestination == .home && !isShowingMorePage
                    && !showingSettings && !appModel.isSettingsPresented
            )
            .toolbarBackground(.hidden, for: .navigationBar)
            .background { AppBackground(palette: palette) }
            .modifier(PlozziOSHomeTabBackground(
                isActive: effectiveSelectedDestination == .home && !isShowingMorePage,
                sidebar: sidebarGeometry
            ))
        case .watchlist:
            PlozziOSDestinationView(
                destination: .watchlist,
                appModel: appModel,
                sharedHomeViewModel: sharedHomeViewModel,
                onAddServer: onAddServer,
                onShowSettings: showSettings
            )
            .plozziOSItemNavigation(appModel: appModel)
            .toolbarBackground(.hidden, for: .navigationBar)
            .background { AppBackground(palette: palette) }
        case .upcoming:
            UpcomingView(model: sharedHomeViewModel.upcoming, interval: UpcomingFeedLoader.window()) {
                PlozziOSSettingsToolbarItem(action: showSettings)
            }
                .plozziOSItemNavigation(appModel: appModel)
                .toolbarBackground(.automatic, for: .navigationBar)
        case .liveTV:
            PlozziOSLiveTVDestination(
                isActive: liveTVIsActive,
                profileID: appModel.profiles.activeProfileID,
                preferencesNamespace: appModel.profiles.activeNamespace,
                playbackOrientation: appModel.settings.playback.settings.orientation,
                accountsProviders: appModel.accountsProviders,
                authenticatedHTTPResolver: appModel.authenticatedHTTPResolver,
                connectServer: onAddServer,
                onShowSettings: showSettings,
                didConfigurePlaylist: {
                    _ = appModel.recordSuccessfulIPTVSetup()
                },
                completeLibraryChannelPlayback: { [appModel,
                    profileID = appModel.profiles.activeProfileID,
                    namespace = appModel.profiles.activeNamespace] item, token in
                    try Task.checkCancellation()
                    guard appModel.profiles.activeProfileID == profileID,
                          appModel.profiles.activeNamespace == namespace,
                          LibraryChannelHistorySettings.shared(namespace: namespace).authorizationID == token,
                          let accountID = item.sourceAccountID,
                          appModel.accountsProviders.resolvedActiveAccounts.contains(where: {
                              $0.account.id == accountID
                          }) else { throw LibraryChannelError.authorizationChanged }
                    try appModel.completeLibraryChannelPlayback(for: item, authorizationID: token)
                },
                isProfileAuthorized: { [appModel] in appModel.isLiveTVProfileAuthorized },
                restoreDestination: { [profileID = appModel.profiles.activeProfileID] in
                    guard appModel.isLiveTVProfileAuthorized,
                          appModel.profiles.activeProfileID == profileID,
                          tabDestinations.contains(.liveTV) else { return false }
                    selectDestination(.liveTV)
                    return effectiveSelectedDestination == .liveTV && !isShowingMorePage
                }
            )
            .environment(appModel.profiles)
            .plozziOSItemNavigation(appModel: appModel)
        case .downloads:
            PlozziOSDestinationView(
                destination: .downloads,
                appModel: appModel,
                sharedHomeViewModel: sharedHomeViewModel,
                onAddServer: onAddServer,
                onShowSettings: showSettings,
                downloadNotificationID: downloadNavigationID
            )
            .toolbarBackground(.hidden, for: .navigationBar)
            .background { AppBackground(palette: palette) }
        case .search:
            PlozziOSDestinationView(
                destination: .search,
                appModel: appModel,
                sharedHomeViewModel: sharedHomeViewModel,
                onAddServer: onAddServer,
                onShowSettings: showSettings,
                keepsNavigationBar: keepsNavigationBar
            )
            .environment(\.plozziOSSearchIsFrontmost, searchIsFrontmost)
            .environment(\.plozziOSSpokenSearch, $spokenSearch)
            .environment(\.plozziOSSearchFocusRequest, searchFocusRequest)
            .plozziOSItemNavigation(appModel: appModel)
            .toolbarBackground(.hidden, for: .navigationBar)
            .background { AppBackground(palette: palette) }
        case .allLibraries:
            PlozziOSAllLibrariesDestinationView(appModel: appModel, onShowSettings: showSettings)
                .id(homeContentIdentity + "|" + allLibrariesSourceSignature(appModel.visibleNavigationLibraries))
                .plozziOSItemNavigation(appModel: appModel)
                .plozziOSLibraryDestination(appModel: appModel)
                .background { AppBackground(palette: palette) }
        case let .library(key):
            if let library = appModel.visibleNavigationLibraries.first(where: { $0.key == key }) {
                PlozziOSLibraryDestinationView(
                    appModel: appModel,
                    route: PlozziOSLibraryRoute(library: library.library, accountID: library.accountID),
                    onShowSettings: showSettings
                )
                .id(homeContentIdentity)
                .plozziOSItemNavigation(appModel: appModel)
                .background { AppBackground(palette: palette) }
            }
        case .settings:
            VStack(spacing: 24) {
                Label { destinationTitle(.settings) } icon: { Image(systemName: "gearshape") }
                    .font(.largeTitle)
                Button("Open Settings", action: showSettings)
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { AppBackground(palette: palette) }
        }
        }
    }

    private func destinationTitle(_ destination: PlozziOSDestination) -> Text {
        if let name = appModel.settings.navigation.libraryLayout.customName(
            for: destination.navigationKey, homeVisibility: appModel.settings.homeVisibility.visibility
        ) {
            return Text(verbatim: name)
        }
        guard case let .library(key) = destination,
              let library = appModel.visibleNavigationLibraries.first(where: { $0.key == key }) else {
            return Text(destination.title)
        }
        return library.library.displayName
    }

    func destinationSystemImage(_ destination: PlozziOSDestination) -> String {
        guard case let .library(key) = destination,
              let library = appModel.visibleNavigationLibraries.first(where: { $0.key == key }) else {
            return destination.systemImage
        }
        return library.library.navigationSymbolName
    }

    static func makeHomeViewModel(
        appModel: PlozziOSAppModel
    ) -> HomeViewModel {
        let scope = appModel.navigationLibrariesScopeKey
        let model = HomeViewModel(
            accounts: appModel.accountsProviders.homeAccounts,
            profileNamespace: appModel.profiles.activeNamespace,
            trackerWatchHistory: appModel.accountsProviders.trackerWatchHistory,
            contentStore: appModel.isOfflineMode
                ? NoOpHomeContentStore()
                : HomeContentStore(namespace: appModel.profiles.activeNamespace),
            identitySources: appModel.identityIndex.identitySourcesProvider,
            currentVisibility: { [weak appModel] in
                appModel?.settings.homeVisibility.visibility ?? .default
            },
            prepareHomeVisibility: { [weak appModel] load in
                guard let appModel else { return }
                let visibility = appModel.settings.homeVisibility
                await visibility.prepareServerDefaults(
                    accounts: appModel.accountsProviders.homeAccounts, homeLoad: load,
                    isCurrent: {
                        appModel.settings.homeVisibility === visibility && appModel.allowsHomeContentAccess
                            && appModel.navigationLibrariesScopeKey == scope
                    }
                )
            },
            isLoadingAllowed: { [weak appModel] in
                guard let appModel else { return false }
                return appModel.allowsHomeContentLoading && appModel.navigationLibrariesScopeKey == scope
            },
            isSnapshotAccessAllowed: { [weak appModel] in
                guard let appModel else { return false }
                return appModel.allowsHomeContentAccess && appModel.navigationLibrariesScopeKey == scope
            },
            sectionDiagnostics: appModel.settings.homeVisibility.sectionDiagnostics,
            pendingWatchMutations: { [weak appModel] in
                await appModel?.pendingWatchMutations() ?? []
            },
            recentlyAppliedRecency: { [weak appModel] in
                await appModel?.appliedWatchRecency() ?? [:]
            },
            mediaItemActionHandler: appModel.mediaItemActionHandler,
            accountsAreResolved: appModel.accountsProviders.hasResolvedAccounts,
            droppedShows: .shared
        )
        model.updateMDBListHome(appModel.makeMDBListHome(), isPreparing: appModel.isPreparingHomeCatalog)
        return model
    }

    private var contentAwareTabs: some View {
        TabView(selection: destinationSelection) {
            ForEach(tabDestinations) { destination in
                if destination == .search && tabDestinations.last == .search {
                    // Preserve native trailing Search until the viewer moves it.
                    Tab(value: PlozziOSDestination.search, role: .search) {
                        tabContent(for: destination)
                    } label: {
                        tabLabel(for: destination)
                    }
                } else {
                    Tab(value: destination) {
                        tabContent(for: destination)
                    } label: {
                        tabLabel(for: destination)
                    }
                }
            }
        }

        .tabViewStyle(.sidebarAdaptable)
        .tint(palette.primaryText)
        .modifier(PlozziOSNavigationBackground(
            hidesRegularTabBackdrop: effectiveSelectedDestination == .home && !isShowingMorePage
        ))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if usesOpaqueBottomBar {
                PlozzOpaqueTabBar(items: tabDestinations, selection: destinationSelection) {
                    tabLabel(for: $0)
                }
            }
        }
        .background {
            PlozziOSSettingsTabAction(
                tabIndex: tabDestinations.firstIndex(of: .settings),
                action: showSettings,
                onOverflowVisibilityChange: { isShowingMorePage = $0 },
                onSettingsVisibilityChange: { hasVisibleSettingsNavigationEntry = $0 },
                onBottomBarVisibilityChange: { hasVisibleBottomTabBar = $0 },
                reservesMusicDockSpace: appModel.music?.authorizationID != nil
                    && appModel.music?.player.controller.hasActivePlayback == true,
                musicDockUsesBottomBar: !usesVerticalToolbar,
                hasOpaqueBottomBar: usesOpaqueBottomBar,
                overflowNavigation: overflowNavigation,
                scrollToTopRequest: scrollToTopRequest,
                onNativeTabReselection: { index in
                    if tabDestinations.firstIndex(of: .search) == index {
                        searchFocusRequest &+= 1
                    }
                },
                onPageReselection: UpcomingView.scrollToToday
            )
            .frame(width: 0, height: 0)
        }
        .plozzFullScreenCover(item: $presentedMediaLink) { request in
            PlozziOSMediaLinkDestination(appModel: appModel, request: request) { mediaLinkIsCurrent(request) }
                .id(request.id)
        }
        .environment(sharedHomeViewModel)
        .background {
            PlozziOSWidgetPublication(appModel: appModel, home: sharedHomeViewModel, upcomingScope: upcomingScopeKey)
        }
        .task(id: "\(upcomingScopeKey)|\(sharedHomeViewModel.upcoming.refreshRevision)|\(appModel.isLiveTVProfileAuthorized)") {
            await refreshUpcoming()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { sharedHomeViewModel.upcoming.refreshIfStale() }
        }
        .homeEditorSnapshot(sharedHomeViewModel)
        .onChange(of: appModel.homeCatalogKey, initial: true) { _, _ in
            sharedHomeViewModel.updateMDBListHome(appModel.makeMDBListHome(), isPreparing: appModel.isPreparingHomeCatalog)
        }
        .onChange(of: appModel.allowsHomeContentLoading, initial: true) { _, allowed in
            if !allowed { sharedHomeViewModel.cancelPendingLoad() }
        }
        .environment(\.hasVisibleSettingsNavigationEntry,
                     hasVisibleSettingsNavigationEntry || (usesOpaqueBottomBar && tabDestinations.contains(.settings)))
        .onAppear { refreshWatchlistNavigation() }
        .onReceive(NotificationCenter.default.publisher(for: .universalWatchlistDidChange)) { _ in
            refreshWatchlistNavigation()
        }
        .onReceive(NotificationCenter.default.publisher(for: .universalWatchlistCacheDidLoad)) { _ in
            refreshWatchlistNavigation()
        }
        .onChange(of: Self.automaticallyHiddenNavigationKeys(appModel: appModel),
                  initial: true) { _, hidden in
            appModel.settings.navigation.automaticallyHiddenKeys = hidden
        }
        .task(id: homeContentIdentity, priority: .utility) {
            await refreshNavigationLibraries()
        }
        .liveTVGuideAutoUpdate(
            accountIDs: appModel.accountsProviders.activeAccountIDs.sorted(),
            authorizationID: appModel.accountsProviders.liveTVAuthorizationID,
            isAuthorized: tabDestinations.contains(.liveTV) && appModel.isLiveTVProfileAuthorized,
            namespace: appModel.profiles.activeNamespace,
            resolver: appModel.accountsProviders.liveTVProviderResolver()
        )
    }

    private var usesOpaqueBottomBar: Bool {
        if #available(iOS 26.0, *) {
            return reduceTransparency && !systemReduceTransparency
                && !usesVerticalToolbar && !sidebarGeometry.isVisible
        }
        return false
    }

    @ViewBuilder
    private func tabLabel(for destination: PlozziOSDestination) -> some View {
        if destination == .downloads {
            PlozziOSDownloadsTabLabel(model: appModel.downloads)
        } else {
            Label {
                destinationTitle(destination)
            } icon: {
                if destination == .settings {
                    ProfileAvatarView(profile: appModel.profiles.activeProfile, size: 28, rendersAsImage: true)
                } else {
                    Image(systemName: destinationSystemImage(destination))
                }
            }
        }
    }

    private func refreshNavigationLibraries() async {
        let navigation = appModel.settings.navigation
        let accounts = appModel.accountsProviders.homeAccounts
        let accountIDs = Set(accounts.map(\.account.id))
        let resolvesInitialCatalogue = !accountIDs.isEmpty
            && accounts.allSatisfy { $0.account.server.provider == .iptv }
            && !navigation.discoveredAccountIDs.isSuperset(of: accountIDs)
        guard await appModel.refreshNavigationLibraries(),
              appModel.settings.navigation === navigation else { return }
        if resolvesInitialCatalogue, !hasChosenNavigationDestination,
           navigation.discoveredAccountIDs.isSuperset(of: accountIDs) {
            selectDestination(AppAdmissionNavigation.initialSelection(
                current: .home, visible: tabDestinations, liveTV: .liveTV, fallback: .settings,
                admission: appModel.admissionContext,
                hasPendingLiveTVEntry: appModel.pendingStandaloneLiveTVEntry,
                prefersLiveTV: Self.navigationAvailability(appModel: appModel).prefersLiveTV
            ))
        }
    }

    var body: some View {
        Group {
            // Setup owns an opaque cover. Rebuilding the hidden tab catalogue
            // for every library edit competes with the controls in that cover.
            if appModel.profiles.activeProfile.needsSetup {
                Color.clear
            } else {
                GeometryReader { proxy in
                    contentAwareTabs
                        .environment(\.plozziOSHomeWindowTop, proxy.safeAreaInsets.top)
                }
                .homeAmbientGradientScope(homeContentIdentity)
                .overlay {
                    if let music = appModel.music, music.authorizationID != nil {
                        MusicPlayerOverlay(
                            session: music.player, hasBottomBar: hasVisibleBottomTabBar && !usesVerticalToolbar,
                            contentLeft: sidebarGeometry.isVisible ? sidebarGeometry.coveredWidth : 0,
                            appearance: music.settings.appearance
                        )
                    }
                }
            }
        }
        .onChange(of: appModel.profiles.activeProfile.needsSetup, initial: true) { _, needsSetup in
            if needsSetup { homeViewModelBox.discard { $0.invalidate() } }
        }
        .onChange(of: appModel.music?.player.navigation.requestGeneration) { _, _ in
            guard appModel.music?.authorizationID != nil else { return }
            openDestination(.music)
        }
        .onChange(of: SiriMediaSession.shared.search?.id, initial: true) { _, id in
            guard let id, let request = SiriMediaSession.shared.takeSearch(id, from: appModel),
                  tabDestinations.contains(.search), !showingProfileSwitcher, !appModel.isOfflineMode else { return }
            showingSettings = false
            appModel.music?.player.isPresented = false
            _ = HomeViewPlaybackHandoff.request()
            searchNavigationID = request.id
            spokenSearch = request
            openDestination(.search)
        }
        .homeLiveTVScope(
            profileID: appModel.profiles.activeProfileID,
            namespace: appModel.profiles.activeNamespace,
            accounts: appModel.accountsProviders,
            isAuthorized: { appModel.isLiveTVProfileAuthorized },
            navigate: {
                guard appModel.isLiveTVProfileAuthorized else { return false }
                retainsExplicitLiveTVEntry = true
                openDestination(.liveTV)
                return true
            }
        )
        .environment(appModel.profiles)
        .environment(\.plozzHomeEntranceReady, homeEntrance.map { request in
            { profileID in onHomeEntranceReady(request, profileID) }
        })
        .onChange(of: bypassedHomeEntranceID, initial: true) { _, id in
            guard let request = homeEntrance, request.id == id else { return }
            onHomeEntranceReady(request, request.profileID)
        }
        .onChange(of: appModel.publicMetaDBService.catalogNavigation?.id, initial: true) { _, request in
            guard request != nil, appModel.publicMetaDBService.hasPendingCatalogNavigation,
                  appModel.isActiveProfileAuthorized else { return }
            retainsExplicitHomeEntry = true
            _ = appModel.consumeStandaloneLiveTVEntryIntent()
            openDestination(.home)
        }
        .onChange(
            of: PlozziOSDownloadNotificationNavigation.shared.presentation?.id, initial: true
        ) { _, _ in
            let navigation = PlozziOSDownloadNotificationNavigation.shared
            guard appModel.isActiveProfileAuthorized,
                  navigation.claimTabSelection(profileID: appModel.profiles.activeProfileID) else { return }
            retainsExplicitDownloadEntry = true
            downloadNavigationID = navigation.presentation?.id
            _ = appModel.consumeStandaloneLiveTVEntryIntent()
            openDestination(.downloads)
        }
        .onChange(of: appModel.pendingStandaloneLiveTVEntry, initial: true) { _, _ in
            consumeStandaloneEntryIfNeeded()
        }
        .onChange(of: tabDestinationKey, initial: true) { _, _ in
            if !hasChosenNavigationDestination,
               Self.navigationAvailability(appModel: appModel).prefersMusic,
               tabDestinations.contains(.music) {
                selectDestination(.music)
            } else {
                selectDestination(selectedDestination)
            }
        }
        .onChange(of: isShowingMorePage) { _, showingMore in
            if showingMore { heroTrailerController.stop() }
        }
        .onChange(of: liveTVIsActive, initial: true) { _, active in
            onLiveTVActivityChanged(active)
        }
        .onDisappear { onLiveTVActivityChanged(false) }
        .onChange(of: selectedDestination, initial: true) { _, destination in
            MainThreadStallProbe.context = destination.diagnosticCategory
            if destination == .settings {
                showSettings()
            } else {
                lastContentDestination = destination
            }
            if destination == .liveTV {
                heroTrailerController.stop()
            } else {
                retainsExplicitLiveTVEntry = false
            }
            if destination != .home { retainsExplicitHomeEntry = false }
            if destination != .watchlist { retainsExplicitWatchlistEntry = false }
            if destination != .downloads { retainsExplicitDownloadEntry = false }
        }
        .background { AppBackground(palette: palette) }
        .background {
            // Switching tabs is the shell's job, so the capture rig's tab requests
            // are consumed here rather than in the Home stack. A zero-size leaf, so
            // reading the request never invalidates the tab view.
            PlozziOSScreenshotTabRouter(
                director: appModel.screenshotDirector,
                onSelect: { name in
                    guard let destination = PlozziOSDestination(rawValue: name) else { return }
                    openDestination(destination)
                }
            )
            #if DEBUG
            // The push seams live on the Home stack, so the router brings this tab
            // forward before it navigates. Registered here because only the shell
            // owns the tab selection.
            .onAppear {
                appModel.screenshotDirector.selectHomeTab = {
                    retainsExplicitHomeEntry = true
                    selectDestination(.home)
                }
            }
            #endif
        }
        .background {
            // Every other request — detail, person, library, play — is performed
            // here too, OUTSIDE the navigation stacks. On the Home screen the
            // router's `.task` was cancelled the moment a pushed page covered it,
            // so only the first request of a run was ever acked; out here nothing
            // covers it, and it reaches the pushes and player through the seams the
            // Home stack and Home view register on the director.
            PlozziOSScreenshotRouter(appModel: appModel)
        }
        // The setup cover is presented from inside Settings when Settings is up,
        // and from the root when it isn't — see `ProfileOnboardingOrigin`. That
        // decision reads this.
        .onChange(of: showingSettings) { _, presented in
            MainThreadStallProbe.context = presented ? "settings" : selectedDestination.diagnosticCategory
            // Only the RISING edge here. Dismissal is animated, and publishing
            // false the moment Close is tapped lets the root ask for the identity
            // sheet while Settings is still covering it — SwiftUI drops that, and
            // nothing re-triggers it. The falling edge is `onDismiss`, which runs
            // when the sheet is actually gone.
            if presented { appModel.noteSettingsPresented(true) }
        }
        .onChange(of: appModel.hasPendingProfileCreation) { _, pending in
            if pending { showingSettings = false }
        }
        .plozzSheet(isPresented: $showingSettings, onDismiss: {
            appModel.noteSettingsPresented(false)
            if appModel.hasPendingProfileCreation {
                appModel.completePendingProfileCreation()
            } else if wantsProfileSwitcher {
                wantsProfileSwitcher = false
                showingProfileSwitcher = true
            } else if let id = pendingSwitchProfileID {
                // This direct Settings action uses the root's authorization
                // cover, so it waits until Settings is actually gone.
                pendingSwitchProfileID = nil
                appModel.selectProfile(id)
            }
            if selectedDestination == .settings {
                let fallback = tabDestinations.first {
                    $0 != .settings
                } ?? .settings
                selectDestination(tabDestinations.contains(lastContentDestination)
                    && lastContentDestination != .settings
                    ? lastContentDestination
                    : fallback)
            }
            consumeDeferredPairingURL()
            onNotificationPresentationDismissed(.settings)
        }) {
            PlozziOSSettingsView(
                appModel: appModel,
                onClose: { showingSettings = false },
                onSwitchProfile: {
                    // Requested, not presented here. Dismissing Settings and
                    // presenting the picker in the SAME turn is the arrangement
                    // SwiftUI drops — and this is the only way to switch profiles
                    // on iOS, so losing it strands the user. The sheet's
                    // `onDismiss` raises the picker once Settings is actually gone.
                    wantsProfileSwitcher = true
                    showingSettings = false
                },
                onSwitchTo: { pendingSwitchProfileID = $0 },
                systemColorScheme: systemColorScheme
            )
            .homeEditorSnapshot(sharedHomeViewModel)
            .environment(\.usesScrollingAppTabs, usesOpaqueBottomBar)
            .environment(\.mdbListService, appModel.activeMDBListService)
            .environment(\.themeMusicPreviewResolver, {
                try await ThemeMusicPreviewResolver.resolve(
                    content: homeViewModelBox.existingValue(forKey: homeContentIdentity)?.state.value,
                    accounts: appModel.accountsProviders.homeAccounts
                )
            })
            .presentationSizing(.page)
            // Elevation edge for the all-black theme: without it the sheet's
            // dark surface blends straight into the dark page behind it, so the
            // drawer doesn't read as a layer above the content. Reuse the exact
            // hairline the settings group cards use (`cardOpaqueBorder`), pin the
            // sheet corner radius so the stroke traces the card's rounded top
            // corners precisely, and mask it to the top so only the floating top
            // rim shows — the sides/bottom sit at the screen edge where a border
            // adds nothing. Dark themes only; a light sheet already separates
            // itself from the page behind it.
            .presentationCornerRadius(Self.settingsSheetCornerRadius)
            .overlay {
                if !settingsPalette.isLight {
                    RoundedRectangle(
                        cornerRadius: Self.settingsSheetCornerRadius,
                        style: .continuous
                    )
                    .strokeBorder(settingsPalette.overlay.border ?? .clear, lineWidth: settingsPalette.overlay.borderWidth)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .white, location: 0),
                                .init(color: .white, location: 0.04),
                                .init(color: .clear, location: 0.12),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }
            }
        }
    }

    /// Corner radius pinned on the Settings sheet so the elevation border can
    /// trace the card's rounded edge exactly (SwiftUI's default sheet radius is
    /// unspecified, which would leave the overlay stroke and the real corner
    /// slightly misaligned).
    private static let settingsSheetCornerRadius: CGFloat = 20

    private var bypassedHomeEntranceID: UUID? {
        guard let homeEntrance, effectiveSelectedDestination != .home || isShowingMorePage else { return nil }
        return homeEntrance.id
    }

    private var settingsPalette: ThemePalette {
        ThemePalette.palette(
            for: appModel.settings.theme.theme,
            systemColorScheme: systemColorScheme
        )
    }

    /// The retained Home model is profile/account scoped. Watchlist shares it
    /// within that scope, then a real profile or credential change replaces it.
    private var homeContentIdentity: String {
        appModel.navigationLibrariesScopeKey
    }

    private func showSettings() {
        hasChosenNavigationDestination = true
        showingSettings = true
    }

}

struct PlozziOSDownloadsTabLabel: View {
    private var navigationTitles = NavigationTitles()
    let model: PlozziOSDownloadsModel

    var body: some View {
        Label {
            navigationTitles(NavigationLibraryLayout.downloadsKey, default: Text("Downloads"))
        } icon: {
            downloadsTabIcon
        }
    }

    /// Overall progress for work that is actively transferring. Completed
    /// siblings in the same season batch remain in the denominator so the tab
    /// ring advances monotonically instead of resetting each time an episode
    /// finishes and the next queued episode starts.
    private var downloadsNavigationProgress: Double? {
        let active = model.records.filter {
            $0.status == .queued
                || $0.status == .preparing
                || $0.status == .downloading
        }
        guard !active.isEmpty else { return nil }

        let activeKeys = Set(active.map(\.identityKey))
        let activeBatchIDs = Set(active.compactMap(\.batchID))
        let tracked = model.records.filter {
            activeKeys.contains($0.identityKey)
                || $0.batchID.map(activeBatchIDs.contains) == true
        }

        // Keep one aggregation strategy for the lifetime of the cohort. Total
        // byte counts arrive only after each transfer starts; switching from
        // item-average to byte-weighted progress at that point makes the ring
        // visibly jump backward.
        let progress = tracked.reduce(0.0) {
            $0 + ($1.fractionCompleted
                ?? ($1.status == .completed ? 1 : 0))
        } / Double(tracked.count)
        return min(max(progress, 0), 1)
    }

    private var downloadsTabIcon: Image {
        guard let progress = downloadsNavigationProgress else {
            return Image(systemName: "arrow.down.circle")
        }
        return Image(uiImage: Self.downloadsProgressImage(progress: progress))
    }

    private static func downloadsProgressImage(progress: Double) -> UIImage {
        let size = CGSize(width: 21, height: 21)
        let lineWidth = 2.5
        let inset = lineWidth / 2
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
        let renderer = UIGraphicsImageRenderer(size: size)

        return renderer.image { _ in
            UIColor.black.withAlphaComponent(0.25).setStroke()
            let track = UIBezierPath(ovalIn: bounds)
            track.lineWidth = lineWidth
            track.stroke()

            UIColor.black.setStroke()
            let ring = UIBezierPath(
                arcCenter: CGPoint(x: size.width / 2, y: size.height / 2),
                radius: (size.width - lineWidth) / 2,
                startAngle: -.pi / 2,
                endAngle: (-.pi / 2) + (2 * .pi * max(progress, 0.02)),
                clockwise: true
            )
            ring.lineWidth = lineWidth
            ring.lineCapStyle = .round
            ring.stroke()
        }
        .withRenderingMode(.alwaysTemplate)
    }

}

// Reject the native transition before it changes navigation insets or scroll position.
// Rejecting only the SwiftUI selection binding is too late for an action-only tab.
struct PlozziOSSettingsTabAction: UIViewControllerRepresentable {
    let tabIndex: Int?
    let action: () -> Void
    var onOverflowVisibilityChange: ((Bool) -> Void)?
    var onSettingsVisibilityChange: ((Bool) -> Void)?
    var onBottomBarVisibilityChange: ((Bool) -> Void)?
    var reservesMusicDockSpace = false
    var musicDockUsesBottomBar = true
    var hasOpaqueBottomBar = false
    var overflowNavigation: PlozziOSOverflowNavigation?
    var scrollToTopRequest = 0
    var onNativeTabReselection: ((Int) -> Void)?
    var onPageReselection: ((UIScrollView) -> Bool)?

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.tabIndex = tabIndex
        controller.moreBackground = MoreBackground(
            palette: context.environment.themePalette,
            gradientEnabled: context.environment.gradientBackgroundsEnabled
        )
        controller.action = action
        controller.onOverflowVisibilityChange = onOverflowVisibilityChange
        controller.onSettingsVisibilityChange = onSettingsVisibilityChange
        controller.onBottomBarVisibilityChange = onBottomBarVisibilityChange
        controller.reservesMusicDockSpace = reservesMusicDockSpace
        controller.musicDockUsesBottomBar = musicDockUsesBottomBar
        controller.hasOpaqueBottomBar = hasOpaqueBottomBar
        controller.overflowNavigation = overflowNavigation
        controller.onNativeTabReselection = onNativeTabReselection
        controller.onPageReselection = onPageReselection
        controller.install()
        controller.receiveScrollToTopRequest(scrollToTopRequest)
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.restore()
        controller.action = nil
        controller.onOverflowVisibilityChange = nil
        controller.onSettingsVisibilityChange = nil
        controller.onBottomBarVisibilityChange = nil
        controller.overflowNavigation = nil
        controller.onNativeTabReselection = nil
        controller.onPageReselection = nil
    }

    fileprivate struct MoreBackground: Equatable {
        let palette: ThemePalette
        let gradientEnabled: Bool

        @MainActor func makeView() -> UIView {
            let view = UIHostingConfiguration {
                AppBackground(palette: palette)
                    .environment(\.gradientBackgroundsEnabled, gradientEnabled)
            }
            .margins(.all, 0)
            .makeContentView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            return view
        }
    }

    final class Controller: UIViewController, UITabBarControllerDelegate, UITableViewDelegate, UINavigationControllerDelegate {
        var tabIndex: Int?
        var action: (() -> Void)?
        var onOverflowVisibilityChange: ((Bool) -> Void)?
        var onSettingsVisibilityChange: ((Bool) -> Void)?
        var onBottomBarVisibilityChange: ((Bool) -> Void)?
        var reservesMusicDockSpace = false
        var musicDockUsesBottomBar = true
        var hasOpaqueBottomBar = false
        var onPageReselection: ((UIScrollView) -> Bool)?
        var onNativeTabReselection: ((Int) -> Void)?
        private final class MusicInset {
            weak var controller: UIViewController?
            var amount: CGFloat = 0
            var nativeBottom: CGFloat = 0
            var bottomGap: CGFloat = 0
            var windowBounds = CGRect.zero
            var hasBottomBar = false

            init(controller: UIViewController) { self.controller = controller }
        }
        private var musicInsets: [ObjectIdentifier: MusicInset] = [:]
        var overflowNavigation: PlozziOSOverflowNavigation?
        private var reportedSettingsVisibility: Bool?
        private var reportedBottomBarVisibility: Bool?
        private var reportedOverflowVisibility: Bool?
        private var previousTabBarHidden: Bool?
        private var lastScrollToTopRequest: Int?
        private weak var owner: UITabBarController?
        private weak var previousDelegate: (any UITabBarControllerDelegate)?
        private weak var overflowTable: UITableView?
        fileprivate var moreBackground: MoreBackground?
        private var installedBackground: MoreBackground?
        private var installedBackgroundView: UIView?
        private var previousBackgroundView: UIView?
        private weak var previousOverflowDelegate: (any UITableViewDelegate)?
        private weak var previousMoreDelegate: (any UINavigationControllerDelegate)?
        private var previousMoreNavigationBarHidden: Bool?
        private var overflowUpdate: Task<Void, Never>?
        private var moreIsTransitioning = false
        private let bottomBarObserver = BottomBarObservationView()
        private let musicContentObserver = BottomBarObservationView()

        private final class BottomBarObservationView: UIView {
            var onChange: (() -> Void)?

            override func didMoveToWindow() {
                super.didMoveToWindow()
                onChange?()
            }

            override func layoutSubviews() {
                super.layoutSubviews()
                onChange?()
            }
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent == nil {
                restore()
            } else {
                Task { @MainActor [weak self] in self?.install() }
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            install()
            reportOverflowVisibility()
            reportSettingsVisibility()
            reportBottomBarVisibility()
        }

        func install() {
            guard tabIndex != nil || onOverflowVisibilityChange != nil || onBottomBarVisibilityChange != nil || reservesMusicDockSpace else {
                restore()
                return
            }
            var ancestor = parent
            while let container = ancestor {
                if let tabs = findTabs(in: container) {
                    if owner !== tabs {
                        restore()
                        owner = tabs
                    }
                    if tabs.delegate !== self {
                        // SwiftUI can overlap old and replacement bridges. Never
                        // chain them: a later layout would link the old one back.
                        if let previous = tabs.delegate as? Controller {
                            previous.restore()
                        }
                        previousDelegate = tabs.delegate
                        tabs.delegate = self
                    }
                    if onBottomBarVisibilityChange != nil || reservesMusicDockSpace, bottomBarObserver.superview !== tabs.tabBar {
                        bottomBarObserver.isUserInteractionEnabled = false
                        bottomBarObserver.accessibilityElementsHidden = true
                        bottomBarObserver.frame = tabs.tabBar.bounds
                        bottomBarObserver.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                        bottomBarObserver.onChange = { [weak self] in self?.reportBottomBarVisibility() }
                        tabs.tabBar.addSubview(bottomBarObserver)
                    }
                    installOverflowAction(in: tabs)
                    reportSettingsVisibility()
                    reportBottomBarVisibility()
                    return
                }
                ancestor = container.parent
            }
        }

        private func findTabs(in controller: UIViewController) -> UITabBarController? {
            if let tabs = controller as? UITabBarController { return tabs }
            for child in controller.children where child !== self {
                if let tabs = findTabs(in: child) { return tabs }
            }
            return nil
        }

        private func tabIndex(of controller: UIViewController, in tabs: UITabBarController) -> Int? {
            let nativeTabs = tabs.tabs
            if nativeTabs.isEmpty { return tabs.viewControllers?.firstIndex { $0 === controller } }
            guard let tab = controller.tab else { return nil }
            return nativeTabs.firstIndex { $0 === tab }
        }

        func restore() {
            if let previousTabBarHidden {
                owner?.setTabBarHidden(previousTabBarHidden, animated: false)
            }
            previousTabBarHidden = nil
            restoreMusicInset()
            musicContentObserver.onChange = nil
            musicContentObserver.removeFromSuperview()
            bottomBarObserver.onChange = nil
            bottomBarObserver.removeFromSuperview()
            if owner?.moreNavigationController.delegate === self {
                owner?.moreNavigationController.delegate = previousMoreDelegate
                if let previousMoreNavigationBarHidden {
                    owner?.moreNavigationController.setNavigationBarHidden(previousMoreNavigationBarHidden, animated: false)
                }
            }
            previousMoreDelegate = nil
            previousMoreNavigationBarHidden = nil
            overflowUpdate?.cancel()
            overflowUpdate = nil
            moreIsTransitioning = false
            restoreOverflowTable()
            if owner?.delegate === self { owner?.delegate = previousDelegate }
            owner = nil
            previousDelegate = nil
            reportedOverflowVisibility = nil
            reportedSettingsVisibility = nil
            reportedBottomBarVisibility = nil
        }

        private func reportBottomBarVisibility() {
            guard let owner, owner.isViewLoaded else { return }
            Task { @MainActor [weak self, weak owner] in
                guard let self, let owner, self.owner === owner, owner.isViewLoaded else { return }
                if self.hasOpaqueBottomBar {
                    if self.previousTabBarHidden == nil { self.previousTabBarHidden = owner.isTabBarHidden }
                    if !owner.isTabBarHidden { owner.setTabBarHidden(true, animated: false) }
                } else if let hidden = self.previousTabBarHidden {
                    self.previousTabBarHidden = nil
                    owner.setTabBarHidden(hidden, animated: false)
                }
                if self.reservesMusicDockSpace,
                   let content = owner.selectedViewController?.view,
                   self.musicContentObserver.superview !== content {
                    self.musicContentObserver.isUserInteractionEnabled = false
                    self.musicContentObserver.accessibilityElementsHidden = true
                    self.musicContentObserver.frame = content.bounds
                    self.musicContentObserver.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    self.musicContentObserver.onChange = { [weak self] in self?.reportBottomBarVisibility() }
                    content.insertSubview(self.musicContentObserver, at: 0)
                }
                // The parent can move or detach its tab bar after this child's layout callback.
                let bar = owner.tabBar
                let frame = bar.convert(bar.bounds, to: owner.view)
                let nativeVisible = !owner.isTabBarHidden && !bar.isHidden && bar.alpha > 0
                    && bar.window != nil && frame.height > 0
                    && frame.minY >= owner.view.bounds.midY
                    && frame.intersects(owner.view.bounds)
                let visible = nativeVisible || self.hasOpaqueBottomBar
                self.updateMusicInset(in: owner, hasBottomBar: visible && self.musicDockUsesBottomBar)
                guard self.reportedBottomBarVisibility != visible else { return }
                self.reportedBottomBarVisibility = visible
                self.onBottomBarVisibilityChange?(visible)
            }
        }

        private func updateMusicInset(in tabs: UITabBarController, hasBottomBar: Bool) {
            func navigation(in controller: UIViewController) -> UINavigationController? {
                if let nav = controller as? UINavigationController { return nav }
                return controller.children.lazy.compactMap { navigation(in: $0) }.first
            }
            guard let selected = tabs.selectedViewController,
                  let window = tabs.view.window else { return }
            let target = navigation(in: selected) ?? selected
            if target.viewIfLoaded?.window != nil {
                let id = ObjectIdentifier(target)
                let inset = musicInsets[id] ?? MusicInset(controller: target)
                if inset.amount == 0 || inset.windowBounds != window.bounds || inset.hasBottomBar != hasBottomBar {
                    inset.nativeBottom = max(0, target.view.safeAreaInsets.bottom - inset.amount)
                    inset.bottomGap = window.bounds.maxY - target.view.convert(target.view.bounds, to: window).maxY
                    inset.windowBounds = window.bounds
                    inset.hasBottomBar = hasBottomBar
                }
                musicInsets[id] = inset
            }
            let clearance = reservesMusicDockSpace
                ? MusicPlayerOverlay.contentClearance(hasBottomBar: hasBottomBar) : 0
            musicInsets = musicInsets.filter { $0.value.controller != nil }
            // Keep visited tabs current while hidden: programmatic tab selection
            // need not deliver a delegate callback or relayout an existing page.
            for inset in musicInsets.values {
                guard let controller = inset.controller else { continue }
                let required = clearance > 0
                    ? max(0, clearance - inset.bottomGap - inset.nativeBottom) : 0
                guard abs(required - inset.amount) > 0.5 else { continue }
                controller.additionalSafeAreaInsets.bottom += required - inset.amount
                inset.amount = required
            }
        }

        private func restoreMusicInset() {
            for inset in musicInsets.values {
                if let controller = inset.controller {
                    controller.additionalSafeAreaInsets.bottom -= inset.amount
                }
            }
            musicInsets.removeAll()
        }

        private func reportSettingsVisibility() {
            guard let owner else { return }
            let tab = tabIndex.flatMap { owner.tabs.indices.contains($0) ? owner.tabs[$0] : nil }
            let visible = tab.map { tab in
                guard !tab.isHidden else { return false }
                if !owner.sidebar.isHidden { return true }
                guard !owner.isTabBarHidden else { return false }
                if tab.hasVisiblePlacement { return true }
                let items = owner.tabBar.items ?? []
                return owner.children.contains { child in
                    child.tab === tab && items.contains { $0 === child.tabBarItem }
                }
            } ?? false
            guard reportedSettingsVisibility != visible else { return }
            reportedSettingsVisibility = visible
            Task { @MainActor [weak self, weak owner] in
                guard let self, let owner, self.owner === owner,
                      self.reportedSettingsVisibility == visible else { return }
                self.onSettingsVisibilityChange?(visible)
            }
        }

        private func installOverflowAction(in tabs: UITabBarController) {
            let more = tabs.moreNavigationController
            if more.delegate !== self {
                previousMoreDelegate = more.delegate
                previousMoreNavigationBarHidden = more.isNavigationBarHidden
                more.delegate = self
            }
            // Layout also runs inside the native push. Only willShow may change
            // the bar during that transition, using UIKit's animation transaction.
            if !moreIsTransitioning {
                updateOverflowNavigation(in: more, showing: more.topViewController, animated: false)
            }
            func findTable(in view: UIView) -> UITableView? {
                if let table = view as? UITableView { return table }
                return view.subviews.lazy.compactMap(findTable).first
            }
            guard let root = tabs.moreNavigationController.viewControllers.first?.viewIfLoaded,
                  let table = findTable(in: root) else { return }
            if overflowTable !== table {
                restoreOverflowTable()
                overflowTable = table
            }
            if table.delegate !== self {
                previousOverflowDelegate = table.delegate
                table.delegate = self
            }
            if let moreBackground,
               installedBackground != moreBackground || table.backgroundView !== installedBackgroundView {
                if installedBackground == nil || table.backgroundView !== installedBackgroundView {
                    previousBackgroundView = table.backgroundView
                }
                let view = moreBackground.makeView()
                table.backgroundView = view
                installedBackgroundView = view
                installedBackground = moreBackground
                for cell in table.visibleCells { cell.backgroundColor = .clear }
            }
        }

        func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
            previousOverflowDelegate?.tableView?(tableView, willDisplay: cell, forRowAt: indexPath)
            if moreBackground != nil { cell.backgroundColor = .clear }
        }

        private func restoreOverflowTable() {
            if overflowTable?.delegate === self { overflowTable?.delegate = previousOverflowDelegate }
            if let table = overflowTable, let installedBackgroundView, table.backgroundView === installedBackgroundView {
                table.backgroundView = previousBackgroundView
            }
            overflowTable = nil
            previousOverflowDelegate = nil
            previousBackgroundView = nil
            installedBackgroundView = nil
            installedBackground = nil
        }

        func navigationController(
            _ navigationController: UINavigationController,
            willShow viewController: UIViewController, animated: Bool
        ) {
            moreIsTransitioning = animated
            previousMoreDelegate?.navigationController?(
                navigationController, willShow: viewController, animated: animated
            )
            updateOverflowNavigation(in: navigationController, showing: viewController, animated: animated)
        }

        private func updateOverflowNavigation(
            in navigationController: UINavigationController,
            showing viewController: UIViewController?,
            animated: Bool
        ) {
            guard let owner, overflowNavigation != nil,
                  navigationController === owner.moreNavigationController else { return }
            let index = viewController.flatMap { tabIndex(of: $0, in: owner) }
            // More wraps the tab's existing SwiftUI NavigationStack. Only the
            // inner bar should draw chrome while a destination is on screen.
            let hidesOuterBar = index != nil || previousMoreNavigationBarHidden == true
            if navigationController.isNavigationBarHidden != hidesOuterBar {
                navigationController.setNavigationBarHidden(hidesOuterBar, animated: animated)
            }
            // UIKit already knows which pages are in More before the user taps
            // a row. Don't reconfigure the incoming SwiftUI stack mid-slide.
            guard overflowUpdate == nil else { return }
            overflowUpdate = Task { @MainActor [weak self, weak owner] in
                guard !Task.isCancelled, let self else { return }
                self.overflowUpdate = nil
                guard let owner, self.owner === owner,
                      let overflow = self.overflowIndices(in: owner) else { return }
                // More can retain its previous top page after that page becomes a direct tab.
                let more = owner.moreNavigationController
                let indices = IndexSet(overflow)
                let index = more.topViewController.flatMap { self.tabIndex(of: $0, in: owner) }
                self.overflowNavigation?.update(
                    destinationIndices: indices,
                    destinationIndex: index.flatMap { indices.contains($0) ? $0 : nil },
                    navigationController: more,
                    isSelected: owner.tabBar.selectedItem === more.tabBarItem
                        || owner.selectedViewController === more || owner.selectedViewController === more.topViewController
                )
            }
        }

        func navigationController(
            _ navigationController: UINavigationController,
            didShow viewController: UIViewController, animated: Bool
        ) {
            moreIsTransitioning = false
            previousMoreDelegate?.navigationController?(
                navigationController, didShow: viewController, animated: animated
            )
            if let owner { installOverflowAction(in: owner) }
            reportOverflowVisibility()
            reportBottomBarVisibility()
        }

        func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
            // Native More bypasses the tab-selection delegate when it pushes a row.
            if let owner, let tabIndex, indexPath.section == 0, let overflow = overflowIndices(in: owner) {
                if overflow.count == tableView.numberOfRows(inSection: 0),
                   overflow.indices.contains(indexPath.row),
                   overflow[indexPath.row] == tabIndex {
                    action?()
                    return nil
                }
            }
            if previousOverflowDelegate?.responds(to: #selector(UITableViewDelegate.tableView(_:willSelectRowAt:))) == true {
                return previousOverflowDelegate?.tableView?(tableView, willSelectRowAt: indexPath)
            }
            return indexPath
        }

        func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            // UITableView can finish a pending selection after the list has
            // started leaving. Forwarding it then can push the same tab twice.
            guard tableView === overflowTable, !moreIsTransitioning,
                  owner?.moreNavigationController.viewControllers.count == 1 else {
                tableView.deselectRow(at: indexPath, animated: false)
                return
            }
            previousOverflowDelegate?.tableView?(tableView, didSelectRowAt: indexPath)
        }

        private func overflowIndices(in tabs: UITabBarController) -> [Int]? {
            let items = tabs.tabBar.items ?? []
            guard items.contains(where: { $0 === tabs.moreNavigationController.tabBarItem }) else { return [] }
            let nativeTabs = tabs.tabs
            if nativeTabs.isEmpty {
                return (tabs.viewControllers ?? []).enumerated().compactMap { index, controller in
                    items.contains { $0 === controller.tabBarItem } ? nil : index
                }
            }
            // UITab.viewController runs the provider. Inspect UIKit's attached
            // direct pages instead, even while SwiftUI is replacing its tabs.
            let direct = Set(tabs.children.compactMap { child -> ObjectIdentifier? in
                guard let tab = child.tab, items.contains(where: { $0 === child.tabBarItem }) else { return nil }
                return ObjectIdentifier(tab)
            })
            // A partial layout isn't a new More row order.
            let overflow = nativeTabs.indices.filter { !direct.contains(ObjectIdentifier(nativeTabs[$0])) }
            guard nativeTabs.count - overflow.count == items.count - 1 else { return nil }
            return overflow
        }

        private func reportOverflowVisibility() {
            guard let owner, !moreIsTransitioning else { return }
            let more = owner.moreNavigationController
            let visible = owner.selectedViewController === more && more.viewControllers.count == 1
            guard reportedOverflowVisibility != visible else { return }
            reportedOverflowVisibility = visible
            Task { @MainActor [weak self, weak owner] in
                guard let self, let owner, self.owner === owner,
                      self.reportedOverflowVisibility == visible else { return }
                self.onOverflowVisibilityChange?(visible)
            }
        }

        func tabBarController(_ tabBarController: UITabBarController, didSelectTab selectedTab: UITab, previousTab: UITab?) {
            previousDelegate?.tabBarController?(tabBarController, didSelectTab: selectedTab, previousTab: previousTab)
            installOverflowAction(in: tabBarController)
            reportOverflowVisibility()
            reportBottomBarVisibility()
        }

        func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
            previousDelegate?.tabBarController?(tabBarController, didSelect: viewController)
            installOverflowAction(in: tabBarController)
            reportOverflowVisibility()
            reportBottomBarVisibility()
        }

        func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
            if let tabIndex, tabBarController.tabs.indices.contains(tabIndex),
               tabBarController.tabs[tabIndex] === tab {
                action?()
                return false
            }
            let reselectsCurrentTab = tabBarController.selectedTab === tab
            let allowed = previousDelegate?.tabBarController?(tabBarController, shouldSelectTab: tab) ?? true
            if allowed && reselectsCurrentTab {
                if let index = tabBarController.tabs.firstIndex(where: { $0 === tab }) {
                    onNativeTabReselection?(index)
                }
                scrollSelectedPageToTop()
            }
            return allowed
        }

        func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
            let index = tabIndex(of: viewController, in: tabBarController)
            if let tabIndex, index == tabIndex {
                action?()
                return false
            }
            let reselectsCurrentTab = tabBarController.selectedViewController === viewController
            let allowed = previousDelegate?.tabBarController?(tabBarController, shouldSelect: viewController) ?? true
            if allowed && reselectsCurrentTab && viewController !== tabBarController.moreNavigationController {
                if let index {
                    onNativeTabReselection?(index)
                }
                scrollSelectedPageToTop()
            }
            return allowed
        }

        func receiveScrollToTopRequest(_ request: Int) {
            defer { lastScrollToTopRequest = request }
            guard let previous = lastScrollToTopRequest, previous != request else { return }
            scrollSelectedPageToTop()
        }

        private func scrollSelectedPageToTop() {
            guard let owner, var selected = owner.selectedViewController else { return }
            if selected === owner.moreNavigationController {
                guard let destination = owner.moreNavigationController.topViewController,
                      destination !== owner.moreNavigationController.viewControllers.first else { return }
                selected = destination
            }
            guard selected.presentedViewController == nil,
                  let root = selected.viewIfLoaded else { return }

            // The outer vertical scroller owns the page; nested horizontal media
            // rails and other retained tabs must keep their positions.
            func pageScroll(in view: UIView) -> UIScrollView? {
                guard !view.isHidden, view.alpha > 0.01 else { return nil }
                if let scroll = view as? UIScrollView,
                   scroll.isScrollEnabled,
                   scroll.convert(scroll.bounds, to: root).intersects(root.bounds),
                   scroll.alwaysBounceVertical || scroll.contentSize.height
                    + scroll.adjustedContentInset.top + scroll.adjustedContentInset.bottom > scroll.bounds.height {
                    return scroll
                }
                return view.subviews.lazy.compactMap { pageScroll(in: $0) }.first
            }
            guard let scroll = pageScroll(in: root) else { return }
            if onPageReselection?(scroll) == true { return }
            let top = -scroll.adjustedContentInset.top
            guard scroll.contentOffset.y > top else { return }
            scroll.setContentOffset(
                CGPoint(x: scroll.contentOffset.x, y: top),
                animated: !UIAccessibility.isReduceMotionEnabled
            )
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || previousDelegate?.responds(to: selector) == true
                || previousOverflowDelegate?.responds(to: selector) == true
                || previousMoreDelegate?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            if previousDelegate?.responds(to: selector) == true { return previousDelegate }
            if previousOverflowDelegate?.responds(to: selector) == true { return previousOverflowDelegate }
            if previousMoreDelegate?.responds(to: selector) == true { return previousMoreDelegate }
            return super.forwardingTarget(for: selector)
        }
    }
}

private struct PlozziOSDestinationView: View {
    @Environment(\.themePalette) private var palette
    let destination: PlozziOSDestination
    let appModel: PlozziOSAppModel
    let sharedHomeViewModel: HomeViewModel
    let onAddServer: () -> Void
    let onShowSettings: () -> Void
    var keepsNavigationBar = false
    var downloadNotificationID: UUID?

    var body: some View {
        ZStack {
            AppBackground(palette: palette)
            destinationContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var destinationContent: some View {
        switch destination {
        case .home:
            PlozziOSHomeLandingView(
                appModel: appModel,
                viewModel: sharedHomeViewModel,
                onAddServer: onAddServer,
                onShowSettings: onShowSettings
            )
            .id(activeAccountsIdentity)
        case .watchlist:
            PlozziOSWatchlistLandingView(
                appModel: appModel,
                viewModel: sharedHomeViewModel,
                onShowSettings: onShowSettings
            )
        case .upcoming, .liveTV, .library, .allLibraries, .music:
            EmptyView()
        case .search:
            PlozziOSSearchView(
                appModel: appModel,
                onShowSettings: onShowSettings,
                keepsNavigationBar: keepsNavigationBar
            )
                .id(activeAccountsIdentity)
        case .downloads:
            PlozziOSDownloadsView(
                model: appModel.downloads,
                appModel: appModel,
                onShowSettings: onShowSettings,
                notificationPresentationID: downloadNotificationID
            )
                .id(appModel.profiles.activeProfileID)
        case .settings:
            EmptyView()
        }
    }

    private var activeAccountsIdentity: String {
        let credentials = appModel.accounts
            .map(\.connectionScopeKey)
            .joined(separator: "|")
        let active = appModel.accountsProviders.activeAccountIDs
            .sorted()
            .joined(separator: ",")
        return "\(credentials)#\(active)"
    }
}

struct PlozziOSWatchlistLandingView: View {
    private var navigationTitles = NavigationTitles()
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.mediaItemArtworkNavigator) private var navigateToItem
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.plozziOSIsOverflowDestination) private var isOverflowDestination
    let appModel: PlozziOSAppModel
    let viewModel: HomeViewModel
    let onShowSettings: () -> Void
    @State private var watchlistIntentRevision = 0

    var body: some View {
        @Bindable var browse = viewModel.watchlistBrowse
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 16) {
                ContentStateView(
                    state: viewModel.state,
                    emptyMessage: "Your Watchlist is empty.",
                    onRetry: { Task { await viewModel.load() } },
                    loadingContent: {
                        watchlistContent(
                            [],
                            loadingPlaceholderCount: horizontalSizeClass == .regular ? 12 : 6
                        )
                    }
                ) { content in
                    watchlistContent(
                        content.watchlist,
                        loadingPlaceholderCount: viewModel.watchlistLoadingPlaceholderCount
                    )
                }
            }
            .padding(.vertical)
        }
        .onScrollGeometryChange(for: CGFloat.self) {
            $0.contentOffset.y
        } action: { oldOffset, newOffset in
            guard oldOffset != newOffset else { return }
            viewModel.noteHomeNavigationInteraction()
        }
        .task(
            id: PlozziOSHomeLoadID(
                visibility: appModel.settings.homeVisibility.visibility,
                viewModel: viewModel,
                isLoadingAllowed: appModel.allowsHomeContentLoading
            )
        ) {
            guard appModel.allowsHomeContentLoading else {
                viewModel.cancelPendingLoad()
                return
            }
            await viewModel.loadIfNeeded(
                for: appModel.settings.homeVisibility.visibility
            )
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .universalWatchlistDidChange
            )
        ) { _ in
            viewModel.scheduleDurableWatchlistRefresh()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .universalWatchlistCacheDidLoad
            )
        ) { _ in
            viewModel.scheduleDurableWatchlistRefresh()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .universalWatchlistLoadingProgressDidChange
            )
        ) { _ in
            viewModel.refreshWatchlistLoadingProgress()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .watchlistIntentDidChange
            )
        ) { _ in
            watchlistIntentRevision &+= 1
        }
        .navigationTitle(navigationTitles(NavigationLibraryLayout.watchlistKey, default: Text("Watchlist")))
        .task {
            guard appModel.allowsHomeContentLoading else { return }
            await appModel.refreshWatchlistOnRevisit()
        }
        .environment(\.plozzCardCaptionView, .watchlist)
        .toolbarTitleDisplayMode(isOverflowDestination ? .inline : .large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                WatchlistSortMenu(sort: $browse.preferences.sort)
                    .labelStyle(.iconOnly)
                WatchlistFilterMenu(filter: $browse.preferences.filter)
                    .labelStyle(.iconOnly)
            }
            .plozziOSPageActions()
            PlozziOSSettingsToolbarItem(action: onShowSettings)
        }
    }

    @ViewBuilder
    private func watchlistContent(
        _ items: [MediaItem],
        loadingPlaceholderCount: Int
    ) -> some View {
        let filteredItems = viewModel.watchlistBrowse.preferences.items(from: items)
        if filteredItems.isEmpty, loadingPlaceholderCount == 0 {
            WatchlistEmptyStateView(isFiltered: !items.isEmpty) {
                viewModel.watchlistBrowse.preferences.filter = .all
            }
        } else {
            LazyVGrid(
                columns: appModel.settings.density.density.iOSPosterGridColumns(
                    horizontalSizeClass: horizontalSizeClass, isRunningOnMac: metrics.usesDesktopSizing
                ),
                spacing: 18
            ) {
                ForEach(MediaRowView.presentationElements(
                    items: filteredItems,
                    loadingPlaceholderCount: loadingPlaceholderCount
                )) { element in
                    switch element {
                    case .item(let item):
                        MediaArtworkZoomButton(id: item.stablePresentationID) { source in
                            navigateToItem?(item, source)
                        } label: {
                            PlozziOSPosterCard(
                                item: item,
                                spoilerSettings: appModel.settings.spoilers.settings,
                                isPendingRemoval: isPendingRemoval(item)
                            )
                        }
                        .buttonStyle(.plain)
                    case .loadingPlaceholder:
                        PlozziOSPosterCard(
                            item: nil,
                            spoilerSettings: appModel.settings.spoilers.settings
                        )
                    }
                }
            }
            .padding(.horizontal)
            .accessibilityIdentifier("watchlist-grid")
        }
    }

    private func isPendingRemoval(_ item: MediaItem) -> Bool {
        _ = watchlistIntentRevision
        return appModel.mediaItemActionHandler
            .isActivelyRemovingFromWatchlist(item)
    }
}

private struct PlozziOSHomeLandingView: View {
    private var navigationTitles = NavigationTitles()
    @Environment(\.plozziOSIsOverflowDestination) private var isOverflowDestination
    let appModel: PlozziOSAppModel
    let viewModel: HomeViewModel
    let onAddServer: () -> Void
    let onShowSettings: () -> Void
    @State private var showingReceive = false

    var body: some View {
        if appModel.accounts.isEmpty {
            PlozziOSHomeEmptyState(
                hasAccounts: false, onAddSource: onAddServer,
                onReceiveSetup: { showingReceive = true }, isOfflineMode: appModel.isOfflineMode
            )
            .navigationTitle(navigationTitles(NavigationLibraryLayout.homeKey, default: Text("Home")))
            .toolbarTitleDisplayMode(isOverflowDestination ? .inline : .large)
            .toolbar {
                PlozziOSSettingsToolbarItem(action: onShowSettings)
            }
            .plozzFullScreenCover(isPresented: $showingReceive) {
                PlozziOSSyncSetupReceiveView(appModel: appModel) { showingReceive = false }
            }
        } else {
            PlozziOSHomeView(
                appModel: appModel,
                viewModel: viewModel,
                onAddServer: onAddServer,
                onShowSettings: onShowSettings
            )
            .id(ObjectIdentifier(viewModel))
        }
    }
}

/// iPhone/iPad counterpart of tvOS's persistent profile-entry gate.
struct PlozziOSProfileAccessGateView: View {
    let appModel: PlozziOSAppModel
    let profile: Profile?
    let onCancel: () -> Void

    @Environment(\.themePalette) private var palette
    @Environment(\.pinProfileTransition) private var profileTransition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expectsTwoPINs: Bool
    @State private var retainedStep: Step?

    private enum Step: Equatable {
        case parental(ParentalSwitchRequest)
        case profile(ParentalSwitchRequest)
        case plex(PlexHomeUsersModel.PlexPINRequest)
    }

    private static func pendingStep(_ app: PlozziOSAppModel) -> Step? {
        if let request = app.parentalSwitch { return .parental(request) }
        if let request = app.lockedSwitch { return .profile(request) }
        return app.plexHomeUsers.pendingPlexPINRequest.map(Step.plex)
    }

    private var displayedStep: Step? {
        let pending = Self.pendingStep(appModel)
        // Keep the entered local PIN in place until Plex actually needs another
        // PIN, rather than replacing it with a blank verification page.
        if case .profile = retainedStep, case .plex = pending,
           appModel.plexHomeUsers.plexPINEntryAvailability == .checking {
            return retainedStep
        }
        return pending ?? retainedStep
    }

    init(appModel: PlozziOSAppModel, profile: Profile? = nil, onCancel: @escaping () -> Void) {
        self.appModel = appModel
        self.profile = profile
        self.onCancel = onCancel
        _retainedStep = State(initialValue: Self.pendingStep(appModel))
        let profile = appModel.lockedSwitch?.target
        _expectsTwoPINs = State(initialValue:
            profile?.isLocked == true
                && profile?.lock?.matchesPlexPIN != true
                && profile?.playsAsPINProtectedPlexUser == true
        )
    }

    var body: some View {
        ZStack {
            AppBackground(palette: palette).ignoresSafeArea()
                .opacity(profileTransition == nil ? 1 : 0)

            switch displayedStep {
            case let .parental(request):
                // First: may you leave the child's profile at all?
                ParentalPINView(
                    destination: request.target,
                    errorMessage: request.error,
                    isSubmitting: appModel.parentalSwitch == nil,
                    onSubmit: { appModel.submitParentalPIN($0) },
                    onCancel: cancel
                )
                .id("parental-pin")
                .transition(profileTransition == nil ? .opacity : .identity)
            case let .profile(lockRequest):
                ProfileLockPINView(
                    profile: lockRequest.target,
                    errorMessage: lockRequest.error,
                    isSyncEnabled: SyncSetupFeatureFlag().isEnabled,
                    sequenceStep: expectsTwoPINs
                        ? .init(current: 1, total: 2)
                        : nil,
                    isSubmitting: appModel.lockedSwitch == nil,
                    onSubmit: { await appModel.submitProfileLockPIN($0) },
                    onCancel: cancel
                )
                .id("profile-pin")
                .transition(profileTransition == nil ? .opacity : .identity)
            case let .plex(request):
                PlozziOSPlexPINView(
                    model: appModel.plexHomeUsers,
                    request: request,
                    profile: profile,
                    sequenceStep: expectsTwoPINs
                        ? .init(current: 2, total: 2)
                        : nil,
                    dismissOnSuccess: false,
                    onCancel: onCancel
                )
                .id("plex-pin")
                .transition(profileTransition == nil ? .opacity : .identity)
            case nil:
                EmptyView()
            }
        }
        .disabled(Self.pendingStep(appModel) == nil)
        .offlineStatusOverlay(appModel: appModel, palette: palette)
        .onChange(of: displayedStep, initial: true) { _, step in
            if let step { retainedStep = step }
        }
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.25),
            value: profileTransition != nil ? [] : [
                    appModel.parentalSwitch?.target.id, appModel.lockedSwitch?.target.id,
                    appModel.plexHomeUsers.pendingPlexPINRequest?.id]
        )
    }

    private func cancel() {
        onCancel()
        if appModel.parentalSwitch != nil {
            appModel.cancelParentalSwitch()
        } else if appModel.lockedSwitch != nil {
            appModel.cancelProfileLockPrompt()
        } else {
            appModel.plexHomeUsers.cancelPlexPIN()
        }
    }
}
#endif

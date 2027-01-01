#if canImport(SwiftUI)
import SwiftUI
#if canImport(AVFoundation)
import AVFoundation
#endif
import AppRuntime
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import FeatureProfiles
import CrashReporting
import FeatureAuth
import FeatureDiscovery
import FeatureDiscoveryCore
import FeatureHome
import FeatureMusic
import FeaturePlayback
import FeatureSettings
import FeatureSyncCloud
import MDBListService
import MetadataKit
import RatingsService
import SeerService

extension AppState: SiriMediaSource {
    var mediaRequestServers: MediaRequestServers? {
        guard isActiveProfileAuthorized, !profilesModel.activeProfile.isKids,
              !profilesModel.activeProfile.needsSetup, !OfflineMode.shared.isEnabled else { return nil }
        return MediaRequestServers(profile: profilesModel.activeProfile, accounts: accountsProviders.homeAccounts)
    }

    package var siriMediaContext: SiriMediaContext? {
        guard isActiveProfileAuthorized, !profilesModel.activeProfile.needsSetup,
              plexHomeUsers.plexReauthentication == nil, plexHomeUsers.pendingPlexUserSelection == nil,
              !syncSetup.needsOnboardingChoice, initialSetupRestoration.phase == .hidden else { return nil }
        let accounts = accountsProviders.homeAccounts
        guard Set(accounts.map(\.account.id)) == Set(accountsProviders.activeAccountIDs(forProfile: profilesModel.activeProfileID))
        else { return nil }
        return .init(profile: profilesModel.activeProfile, generation: profilesModel.selectionGeneration,
                     authorization: accountsProviders.liveTVAuthorizationID, accounts: accounts,
                     hidden: profileSettings.homeLibraryVisibilityModel.visibility.disabledKeys, controller: audioController,
                     resolver: authenticatedHTTPResolver, live: HomeLiveTVRuntime.model(profileID: profilesModel.activeProfileID),
                     settings: profileSettings.playbackModel.settings)
    }
}

extension AppState: SiriVideoCatalogSource {
    public var siriVideoSession: SiriVideoCatalog.Session? {
        guard let scope = mediaLinkScope, let viewer = topShelfViewer else { return nil }
        return .init(profile: profilesModel.activeProfileID, authorization: viewer.homeScope + "|" + scope.authorization,
                     accounts: accountsProviders.resolvedActiveAccounts, disabledLibraries: scope.hiddenLibraries,
                     index: identityIndex)
    }
}

private struct DismissSettingsForExternalNavigation: ViewModifier {
    let pending: PendingPlayRequest
    let canOpenSearch: Bool
    @Environment(TVSearchIntentInbox.self) private var searchInbox: TVSearchIntentInbox?
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.onChange(of: pending.request, initial: true) { _, request in
            if request?.isMediaLink == true { dismiss() }
        }
        .onChange(of: canOpenSearch ? searchInbox?.pending?.id : nil, initial: true) { _, id in
            if id != nil { dismiss() }
        }
    }
}

@MainActor
extension AppState {
    var homeHeroSetup: HomeHeroSetup? {
        let generation = profilesModel.selectionGeneration
        switch state {
        case .onboarding(.selectSeerr, _), .onboarding(.selectTheme, _), .onboarding(.selectNavigation, _):
            break
        case .ready:
            guard profileFlow.ownsSetup(for: profilesModel.activeProfileID, visit: profileFlow.setupVisit),
                  [.seerr, .theme, .navigation, .lockOffer].contains(profileFlow.setupStep) else { return nil }
        default: return nil
        }
        guard permitsSourceSetup(generation: generation), !profilesModel.activeProfile.needsSetup,
              profileFlow.pendingIdentityAccountID == nil, plexHomeUsers.pendingPlexUserSelection == nil else { return nil }
        return HomeHeroSetup(
            scope: currentHomeScopeKey, selection: generation, accounts: accountsProviders,
            visibility: profileSettings.homeLibraryVisibilityModel, settings: profileSettings.heroSettingsModel.effectiveSettings
        )
    }

    var currentHomeScopeKey: String {
        HomeRuntimeScope.homeScopeKey(
            profileID: profilesModel.activeProfileID, accounts: accountsProviders.homeAccounts.map(\.account),
            plexIdentityGeneration: plexHomeUsers.plexIdentityGeneration,
            signInGeneration: accountsProviders.activeSignInGeneration
        )
    }

    func allowsHomeAccess(to key: String) -> Bool {
        isActiveProfileAuthorized && currentHomeScopeKey == key
    }

    var activeMDBListService: MDBListService? {
        mdbListService.availableForPresentation(
            isAuthorized: isActiveProfileAuthorized && trackersAreScopedToActiveProfile,
            profile: profilesModel.activeProfile, activeNamespace: profilesModel.activeNamespace
        )
    }

    private var isPreparingHomeCatalog: Bool {
        isActiveProfileAuthorized && !profilesModel.activeProfile.isKids
            && mdbListService.supportsDeviceAuthorization && !trackersAreScopedToActiveProfile
    }

    var homeCatalogKey: String {
        let scope = currentHomeScopeKey
        if isPreparingHomeCatalog { return "\(scope)#mdblist:preparing" }
        return activeMDBListService?.homeModelKey(scope: scope) ?? scope
    }

    func updateHomeCatalog(_ model: HomeViewModel) {
        model.updateMDBListHome(makeMDBListHome(), isPreparing: isPreparingHomeCatalog)
    }

    func makeMDBListHome() -> MDBListHomeContext? {
        guard let service = activeMDBListService else { return nil }
        let catalogKey = homeCatalogKey
        return MDBListHomeRuntime.make(
            reader: service.homeReader, identitySources: identityIndex.identitySourcesProvider,
            isCurrent: { [weak self] in self?.homeCatalogKey == catalogKey },
            allowsDiscovery: { [weak self] in
                guard let self, homeCatalogKey == catalogKey else { return false }
                return profilesModel.activeProfile.allowsMDBListDiscovery(on: accountsProviders.homeAccounts.map(\.account))
            }
        )
    }
}

@MainActor
private struct RuntimeHomeContentSnapshot: HomeContentSnapshotProviding {
    let appState: AppState
    let models: LazyViewState<HomeViewModel>

    var recommendationScope: HomeRecommendationScope? {
        models.existingValue(forKey: appState.currentHomeScopeKey)?.recommendationScope
    }

    var mdbListHome: MDBListHomeContext? {
        models.existingValue(forKey: appState.currentHomeScopeKey)?.mdbListHome ?? appState.makeMDBListHome()
    }

    func layoutSample(for id: HomeRowID, visibility: HomeLibraryVisibility) -> HomeRowLayoutSample? {
        models.existingValue(forKey: appState.currentHomeScopeKey)?.layoutSample(for: id, visibility: visibility)
    }

    func contentSnapshot(for kind: HomeGlobalRow, visibility: HomeLibraryVisibility) throws -> [MediaItem] {
        guard let model = models.existingValue(forKey: appState.currentHomeScopeKey) else { throw AppError.notFound }
        return try model.contentSnapshot(for: kind, visibility: visibility)
    }
}

enum HomeRuntimeScope {
    static func identityKey(profileID: String, plexPlaybackIdentityKey: String) -> String {
        "\(profileID)#\(plexPlaybackIdentityKey)"
    }

    static func accountScopeKey(_ accounts: [Account]) -> String {
        accounts
            .map(\.connectionScopeKey)
            .sorted()
            .joined(separator: "|")
    }

    static func homeScopeKey(
        profileID: String,
        accounts: [Account],
        plexIdentityGeneration: Int = 0, signInGeneration: UInt64 = 0
    ) -> String {
        "\(profileID)|\(plexIdentityGeneration)|" + accountScopeKey(accounts)
            + (signInGeneration == 0 ? "" : "#auth:\(signInGeneration)")
    }
}

public struct RootView: View {
    @Environment(TVSearchIntentInbox.self) private var searchInbox: TVSearchIntentInbox?
    private static let hardwareTier = HardwarePerformanceTier.resolve()
    @State private var appState: AppState
    @State private var providerSetupRouter = ManagedProviderSetupRouter()
    @State private var showSyncReceive = false
    @State private var showSyncReceiveFromSettings = false
    @State private var showSyncErasure = false
    @State private var showsMarkerPreview = false
    @State private var showSyncSend = false
    @State private var rootPresentation = RootPresentationCoordinator()
    @State private var startupNotesPrepared = false
    @State private var startupLogoIntroCompleted = false
    @State private var settingsCoverPresented = false
    @State private var deferredStartupURL: URL?
    @State private var presentedSetupOffer: SyncPairingRendezvous?
    @State private var homeViewModelBox = LazyViewState<HomeViewModel>()
    @State private var contentRefreshCoordinator = ContentRefreshCoordinator(profile: .tvOS)
    @State private var systemColorScheme: ColorScheme = .dark
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @State private var glassPerformance = GlassPerformanceModel()
    /// A TV can finish switching from HDR to SDR after tvOS reports displayDidSettle, so the
    /// black veil must survive player dismissal.
    @State private var displayVeil = DisplayVeilModel()
    #if os(tvOS)
    @State private var foregroundProtection = TVProfileForegroundState()
    #endif

    @State private var crashReporting = CrashReportingController()
    private var releaseNotes: ReleaseNotesModel { .shared }
    @State private var pendingFeatureIntroduction: FeatureIntroduction?
    @State private var isDismissingFeatureIntroduction = false
    private let featureIntroductionStore: any FeatureIntroductionStoring

    @State private var detailCacheFactory = DetailSnapshotCacheFactory()
    @State private var episodeDiagnosticBox = LazyViewState<EpisodeRailDiagnosticStore>()

    private var episodeDiagnosticStore: EpisodeRailDiagnosticStore? {
        guard appState.isActiveProfileAuthorized else {
            episodeDiagnosticBox.discard { $0.invalidate() }
            return nil
        }
        return episodeDiagnosticBox.value(forKey: appState.currentHomeScopeKey, onDiscard: { $0.invalidate() }) {
            EpisodeRailDiagnosticStore()
        }
    }

    @MainActor
    public init(
        appState: AppState? = nil,
        featureIntroductionStore: (any FeatureIntroductionStoring)? = nil
    ) {
        _appState = State(initialValue: appState ?? AppState())
        LaunchDiagnostics.shared.mark(.stateReady)
        #if DEBUG && os(tvOS)
        _showsMarkerPreview = State(initialValue: PlayerSkipMarkerPreview.isRequested())
        #endif
        self.featureIntroductionStore =
            featureIntroductionStore ?? FeatureIntroductionStore()
    }

    private func setUpPendingServer(_ descriptor: SyncedAccountDescriptor) {
        guard let descriptor = appState.accountsProviders.scopedSetupDescriptors([descriptor]).first else { return }
        if descriptor.provider.permitsCredentialTransfer {
            showSyncReceiveFromSettings = true
        } else if let baseURL = descriptor.candidateBaseURLs.first {
            appState.beginAddingUser(on: MediaServer(
                id: descriptor.serverID,
                name: descriptor.serverName,
                baseURL: baseURL,
                provider: descriptor.provider,
                connectionURLs: descriptor.candidateBaseURLs
            ))
        } else {
            appState.addAccount()
        }
    }

    private var resolvedPalette: ThemePalette {
        ThemePalette.palette(for: appState.profileSettings.themeModel.theme, systemColorScheme: systemColorScheme)
    }

    private func reconcileCrashReporting() {
        crashReporting.setScreen(CrashReportScreen(context: MainThreadStallProbe.context))
        crashReporting.apply(
            enabled: appState.crashReportingModel.isEnabled,
            context: makeCrashContext()
        )
    }

    private func makeCrashContext() -> CrashReportContext {
        var seen = Set<String>()
        let providers = appState.accountsProviders.accounts
            .map { $0.server.provider.displayName }
            .filter { seen.insert($0).inserted }
        return CrashReportContext.make(
            bundleIdentifier: Bundle.main.bundleIdentifier ?? "com.thatcube.Plozz",
            version: AppInfo.marketingVersion,
            build: AppInfo.build,
            providers: providers,
            environment: AppReleaseChannel.current.crashReportEnvironment
        )
    }

    private var rootScopeIdentity: String {
        let profile = appState.profilesModel.activeProfile
        let accounts = appState.accountsProviders.homeAccounts.map(\.account)
        return HomeRuntimeScope.identityKey(
            profileID: profile.id,
            plexPlaybackIdentityKey: profile.plexPlaybackIdentityKey(for: accounts)
        )
    }

    private var startupPresentationReady: Bool {
        guard !showsStartupLogo else { return false }
        guard appState.canEnterApp, !appState.pendingStandaloneLiveTVEntry else { return false }
        guard appState.profileFlow.pendingSetupProfile == nil else { return false }
        guard case .ready = appState.state else { return false }
        return !appState.profileFlow.isChoosingProfile
            && !appState.profileFlow.isForegroundLocked
            && appState.profileFlow.pendingLockedProfile == nil
            && appState.profileFlow.pendingParentalSwitch == nil
            && appState.profileFlow.pendingIdentityAccountID == nil
            && appState.profileFlow.pendingLockOfferProfile == nil
            && !appState.profileFlow.isPickingAppearanceForNewProfile
            && !appState.profileFlow.hasResumableSetup
            && appState.plexHomeUsers.pendingPlexPINRequest == nil
    }

    private var featureIntroductionStartupReady: Bool {
        startupPresentationReady
            && pendingFeatureIntroduction == nil
            && !isDismissingFeatureIntroduction
            && nextFeatureIntroduction != nil
    }

    private var nextFeatureIntroduction: FeatureIntroduction? {
        [.navigationStyles].first {
            featureIntroductionStore.needsPresentation($0)
        }
    }

    private var releaseNotesStartupReady: Bool {
        startupPresentationReady
            && pendingFeatureIntroduction == nil
            && !isDismissingFeatureIntroduction
            && nextFeatureIntroduction == nil
    }

    private var allowsStartupContentFocus: Bool {
        releaseNotesStartupReady && startupNotesPrepared
            && rootPresentation.active == nil && presentationRequests.isEmpty
    }

    private func completeAppearanceIntroductions() {
        featureIntroductionStore.markCompleted(.navigationStyles)
        featureIntroductionStore.markCompleted(.homeLayout)
    }

    private func dismissFeatureIntroduction(_ introduction: FeatureIntroduction) {
        featureIntroductionStore.markCompleted(introduction)
        isDismissingFeatureIntroduction = true
        pendingFeatureIntroduction = nil
    }

    private var librarySelectionOwnsPlexPIN: Bool {
        guard case .onboarding(.selectLibraries, _) = appState.state else { return false }
        return true
    }

    private var presentationRequests: [RootPresentationCoordinator.Destination] {
        guard !showsStartupLogo else { return [] }
        var requests: [RootPresentationCoordinator.Destination] = []
        let flow = appState.profileFlow
        guard !flow.profilePickerOwnsAuthorization || !flow.isPresentingProfileSelection else { return [] }
        if !flow.isForegroundLocked, flow.pendingLockedProfile != nil || flow.pendingParentalSwitch != nil
            || (flow.pendingSetupProfile == nil && !librarySelectionOwnsPlexPIN
                && appState.plexHomeUsers.pendingPlexPINRequest != nil) {
            requests.append(.accessGate)
        }
        if appState.plexHomeUsers.pendingPlexPINRequest == nil,
           flow.pendingIdentityAccountID != nil { requests.append(.serverIdentity) }
        if flow.pendingLockOfferProfile != nil { requests.append(.profileLock) }
        if flow.isPickingAppearanceForNewProfile { requests.append(.profileAppearance) }
        if pendingFeatureIntroduction != nil { requests.append(.introduction) }
        if releaseNotes.hasPendingStartupNotes { requests.append(.releaseNotes) }
        if showSyncSend || rootPresentation.active == .sendSetup
            || (startupPresentationReady && nextFeatureIntroduction == nil && startupNotesPrepared
                && appState.cloudSyncUI.pendingSyncSetupOffer != nil) {
            requests.append(.sendSetup)
        }
        if showSyncReceive || showSyncReceiveFromSettings { requests.append(.receiveSetup) }
        if showSyncErasure { requests.append(.syncErasure) }
        if providerSetupRouter.addressAccount != nil { requests.append(.serverAddresses) }
        if providerSetupRouter.reauthenticationAccount != nil { requests.append(.accountRecovery) }
        if startupPresentationReady && nextFeatureIntroduction == nil && startupNotesPrepared,
           let descriptor = appState.cloudSyncUI.pendingServerPrompt,
           !appState.accountsProviders.scopedSetupDescriptors([descriptor]).isEmpty {
            requests.append(.newServer)
        }
        return requests
    }

    private func rootPresentationDidDismiss() {
        switch rootPresentation.active {
        case .accessGate:
            if rootPresentation.wasDismissedByUser {
                appState.profileFlow.cancelProfileLockPrompt()
                appState.profileFlow.cancelParentalSwitch()
                appState.plexHomeUsers.dismissPlexPINIfPresented()
            }
        case .serverIdentity:
            if rootPresentation.wasDismissedByUser, let id = appState.profileFlow.pendingIdentityAccountID {
                appState.profileFlow.declineIdentityPrompt(for: id)
            }
        case .profileLock:
            if rootPresentation.wasDismissedByUser { appState.profileFlow.dismissLockOffer() }
        case .introduction:
            if let introduction = pendingFeatureIntroduction {
                featureIntroductionStore.markCompleted(introduction)
            }
            pendingFeatureIntroduction = nil
            isDismissingFeatureIntroduction = false
        case .releaseNotes:
            releaseNotes.dismissStartupNotes()
        case .profileAppearance:
            appState.finishNewProfileAppearanceSelection()
            appState.profileFlow.presentPostAppearanceStep()
        case .sendSetup:
            showSyncSend = false
            if let offer = presentedSetupOffer { appState.declineSyncSetupOffer(offer) }
            presentedSetupOffer = nil
            appState.isPresentingSyncSetup = false
        case .receiveSetup:
            showSyncReceive = false
            showSyncReceiveFromSettings = false
            appState.refreshPendingSyncedServers()
        case .syncErasure:
            showSyncErasure = false
        case .serverAddresses:
            providerSetupRouter.addressAccount = nil
        case .accountRecovery:
            providerSetupRouter.reauthenticationAccount = nil
        case .newServer:
            if rootPresentation.wasDismissedByUser { appState.clearPendingServerPrompt() }
        case nil:
            break
        }
        rootPresentation.didDismiss()
        updateRootPresentation()
    }

    private func updateRootPresentation() {
        let requests = presentationRequests
        if rootPresentation.active == nil, requests.first == .sendSetup {
            presentedSetupOffer = showSyncSend ? nil : appState.cloudSyncUI.pendingSyncSetupOffer
            appState.isPresentingSyncSetup = true
        }
        rootPresentation.update(requests)
    }

    @ViewBuilder
    private var rootPresentationContent: some View {
        switch rootPresentation.active {
        case .accessGate:
            ProfileAccessGateView(appState: appState)
        case .serverIdentity:
            if let id = appState.profileFlow.pendingIdentityAccountID {
                ProfileServerIdentityPromptView(
                    appState: appState, accountID: id,
                    onDecline: { appState.profileFlow.declineIdentityPrompt(for: id) }
                )
            }
        case .profileLock:
            if let profile = appState.profileFlow.pendingLockOfferProfile {
                ProfileLockOfferView(
                    profile: profile, syncEnabled: SyncSetupFeatureFlag().isEnabled,
                    validatePlexPIN: { await appState.plexHomeUsers.validatePlexPIN($0, forProfile: profile.id) },
                    onComplete: {
                        appState.setLock($0, forProfile: profile.id)
                        appState.profileFlow.dismissLockOffer()
                    },
                    onSkip: { appState.profileFlow.dismissLockOffer() }
                )
            }
        case .introduction:
            if let introduction = pendingFeatureIntroduction {
                switch introduction {
                case .navigationStyles:
                    SelectNavigationStyleView(appState: appState) { dismissFeatureIntroduction(introduction) }
                default:
                    EmptyView()
                }
            }
        case .releaseNotes:
            ReleaseNotesStartupView(model: releaseNotes)
        case .profileAppearance:
            NewProfileAppearanceFlowView(
                appState: appState, deviceColorScheme: systemColorScheme,
                onComplete: {
                    completeAppearanceIntroductions()
                    appState.finishNewProfileAppearanceSelection()
                }
            )
        case .sendSetup:
            SyncSetupSendView(
                appState: appState,
                offer: presentedSetupOffer,
                onClose: rootPresentation.dismiss
            )
        case .receiveSetup:
            SyncSetupReceiveView(appState: appState, onClose: rootPresentation.dismiss)
        case .syncErasure:
            AppLanguageScope(model: appState.profileSettings.appLanguageModel) {
                SyncEraseDataView(
                    profileID: appState.profilesModel.activeProfileID,
                    isAllowed: !appState.profilesModel.activeProfile.isKids
                        && !appState.profileFlow.managementRequiresParentalPIN,
                    status: SyncStatusProvider { Self.syncStatusPresentation(appState.cloudSyncStatus) },
                    erase: { appState.eraseCloudSyncData() }
                )
            }
            .plozzDialogSurface()
        case .serverAddresses:
            if let account = providerSetupRouter.addressAccount {
                let profileID = appState.profilesModel.activeProfileID
                ServerAddressesView(
                    account: account, store: appState.accountsProviders.accountStore,
                    isAuthorized: {
                        appState.profilesModel.activeProfileID == profileID
                            && appState.isActiveProfileAuthorized && !appState.profileFlow.managementRequiresParentalPIN
                            && appState.accountsProviders.activeAccountIDs.contains(account.id)
                    },
                    onChanged: { appState.accountsProviders.reloadAccounts(updatingServerAddressesFor: account.id) }
                )
                .plozzDialogSurface()
            }
        case .accountRecovery:
            if let account = providerSetupRouter.reauthenticationAccount {
                AccountReauthenticationView(
                    model: appState.accountsProviders.makeAccountReauthentication(
                        account: account, profilePINOnly: providerSetupRouter.profilePINOnly,
                        isAuthorized: {
                            appState.isLiveTVProfileAuthorized
                                && !appState.profileFlow.managementRequiresParentalPIN
                                && appState.accountsProviders.activeAccountIDs.contains(account.id)
                        },
                        onComplete: {
                            providerSetupRouter.reauthenticationAccount = nil
                            appState.plexHomeUsers.ensurePlexIdentityForActiveProfile()
                        }
                    ),
                    onCancel: { providerSetupRouter.reauthenticationAccount = nil }
                ) { model in
                    AuthView(
                        server: account.server, deviceID: model.deviceID, verificationOnly: true,
                        onAuthenticated: model.complete,
                        onCancel: {
                            model.cancel()
                            providerSetupRouter.reauthenticationAccount = nil
                        }
                    )
                }
            }
        case .newServer:
            if let raw = appState.cloudSyncUI.pendingServerPrompt,
               let descriptor = appState.accountsProviders.scopedSetupDescriptors([raw]).first {
                VStack(spacing: 24) {
                    Text("New server from your other device").font(.title2.bold())
                    Text("“\(descriptor.serverName)” is set up on another device. Sign in to watch it here — your login stays private to each device. You can also find it later under Settings ▸ iCloud Sync.")
                        .multilineTextAlignment(.center)
                    HStack(spacing: 24) {
                        Button("Set Up") {
                            appState.clearPendingServerPrompt()
                            setUpPendingServer(descriptor)
                        }
                        Button("Ignore", role: .destructive) { appState.ignorePendingSyncedServer(descriptor.id) }
                        Button("Not Now", role: .cancel) { appState.clearPendingServerPrompt() }
                    }
                }
                .padding(60).frame(maxWidth: 1100)
                .plozzDialogSurface()
            }
        case nil:
            EmptyView()
        }
    }

    private func makeLibraryChannelCompletionHandler(
        profileID: String
    ) -> @MainActor @Sendable (MediaItem, UUID) throws -> Void {
        let namespace = appState.profilesModel.activeNamespace
        return { [appState] item, authorizationID in
            try Task.checkCancellation()
            guard appState.isLiveTVProfileAuthorized,
                  appState.profilesModel.activeProfileID == profileID,
                  appState.profilesModel.activeNamespace == namespace,
                  LibraryChannelHistorySettings.shared(
                    namespace: namespace
                  ).authorizationID == authorizationID,
                  let accountID = item.sourceAccountID,
                  appState.accountsProviders.resolvedActiveAccounts.contains(where: { $0.account.id == accountID })
            else { throw LibraryChannelError.authorizationChanged }
            let accountAuthorization = appState.accountsProviders.liveTVAuthorizationID
            guard let completion = WatchMutationFactory.libraryChannelCompletion(
                item: item,
                accountID: accountID,
                additionalSources: appState.identityIndex.identitySourcesProvider(item),
                crossServerSync: appState.profileSettings.playbackModel.settings.syncWatchAcrossServers
            ) else { throw LibraryChannelError.mediaChanged }
            let mutation = completion.requiringAuthorization(owner: appState) { @MainActor owner in
                owner.isLiveTVProfileAuthorized
                    && owner.profilesModel.activeProfileID == profileID
                    && owner.profilesModel.activeNamespace == namespace
                    && owner.accountsProviders.liveTVAuthorizationID == accountAuthorization
                    && LibraryChannelHistorySettings.shared(namespace: namespace).authorizationID == authorizationID
                    && owner.accountsProviders.resolvedActiveAccounts.contains { $0.account.id == accountID }
            }
            appState.finishLiveWatchSession(
                accountID: nil, itemID: item.id, watchedPercent: 100, mutation: mutation, item: item
            )
        }
    }

    @ViewBuilder
    private var markerPreview: some View {
        #if DEBUG && os(tvOS)
        PlayerMarkerLibraryPreview(appState: appState) { showsMarkerPreview = false }
        #endif
    }

    public var body: some View {
        Group {
            if needsDiagnosticConsent || appState.syncSetup.needsOnboardingChoice
                || appState.initialSetupRestoration.phase != .hidden {
                Group {
                    if !startupLogoIntroCompleted {
                        launchView
                            .background { AppBackground(palette: resolvedPalette) }
                    } else if needsDiagnosticConsent {
                        CrashReportingConsentView(changed: appState.crashReportingModel.diagnosticsHaveChanged) { enabled in
                            appState.crashReportingModel.isEnabled = enabled
                        }
                    } else if appState.syncSetup.needsOnboardingChoice {
                        ICloudOnboardingView(onChoice: appState.completeICloudOnboarding)
                    } else {
                        ICloudRestorationView(
                            phase: appState.initialSetupRestoration.phase,
                            activity: appState.initialSetupRestoration.activity
                                ?? (appState.providerCredentialSync.isRestoringSignIn ? .signingInToServers : nil),
                            onRetry: appState.restoreInitialICloudSetup,
                            onSetUpManually: appState.setUpManuallyAfterICloudRestore
                        )
                    }
                }
                .environment(\.themePalette, resolvedPalette)
                .environment(\.colorScheme, resolvedPalette.isLight ? .light : .dark)
                .background(ColorSchemeMirror { scheme in
                    if systemColorScheme != scheme { systemColorScheme = scheme }
                })
            } else {
                appContent
                    .task(id: showsStartupLogo) {
                        if !showsStartupLogo, let url = deferredStartupURL {
                            deferredStartupURL = nil
                            appState.handle(url: url)
                        }
                    }
            }
        }
        .onChange(of: appState.profilesModel.activeProfileID, initial: true) { _, id in searchInbox?.bind(to: id) }
        .onAppear { SiriVideoCatalog.shared.source = appState }
        .onChange(of: showsStartupLogo, initial: true) { _, launching in
            if !launching { SiriMediaSession.shared.source = appState }
        }
        .modifier(LiveTVSiriNames(appState: appState, isLaunching: showsStartupLogo))
        .receiveVideoActions(profile: appState.profilesModel.activeProfileID,
                             ready: appState.mediaLinkScope != nil && !showsStartupLogo && !needsDiagnosticConsent) { link in
            guard let scope = appState.mediaLinkScope else { return }
            appState.pendingPlay.enqueue(link, scope: scope)
        }
        .seerRequestDestination(appState.seerService)
        .environment(\.episodeRailDiagnostics, episodeDiagnosticStore)
        .environment(\.diagnosticSubmissionForm, IssueDiagnosticSubmissionForm(
            sharingEnabled: Binding(
                get: { appState.crashReportingModel.isEnabled },
                set: { appState.crashReportingModel.isEnabled = $0; reconcileCrashReporting() }
            ),
            isConfigured: crashReporting.isConfigured
        ) { [store = episodeDiagnosticStore] note, issue in
            await CrashDiagnostics.send(note: note, issue: issue, episodeRail: store?.lastSelection)
        })
        .signInSyncPermission(
            appState.providerCredentialSync.publicationPermission,
            canPresent: startupPresentationReady && rootPresentation.active == nil
                && presentationRequests.isEmpty && appState.isActiveProfileAuthorized
                && !settingsCoverPresented && !appState.profileFlow.managementRequiresParentalPIN,
            sourceNames: { $0.sourceNames }
        ) { request, allow in
            if appState.providerCredentialSync.resolvePublicationPermission(request, allow: allow) {
                appState.scheduleCloudPublish()
            } else {
                appState.transientStatusPresenter.present(
                    icon: "exclamationmark.triangle", text: "Couldn't save sign-in sync permission.")
            }
        }
        .onChange(
            of: appState.isActiveProfileAuthorized && !appState.profilesModel.activeProfile.needsSetup
                && appState.initialSetupRestoration.phase == .hidden,
            initial: true
        ) { _, ready in
            if ready { appState.continueManualICloudSetupIfReady() }
        }
        .onChange(of: launchScreen, initial: true) { _, screen in
            LaunchDiagnostics.shared.mark(.interfaceReady)
            guard let screen, let marks = LaunchDiagnostics.shared.finish(screen: screen) else { return }
            let steps = LaunchDiagnostic.Mark.allCases.compactMap { mark in marks[mark.rawValue].map { "\(mark.rawValue)=\($0)" } }
            PlozzLog.boot("Launch screen=\(screen.rawValue) ms \(steps.joined(separator: " "))")
        }
        .onOpenURL { url in
            if needsDiagnosticConsent || appState.syncSetup.needsOnboardingChoice
                || appState.initialSetupRestoration.phase != .hidden || showsStartupLogo {
                deferredStartupURL = url
            } else {
                appState.handle(url: url)
            }
        }
    }

    private var launchScreen: LaunchDiagnostic.Screen? {
        guard startupLogoIntroCompleted else { return nil }
        if needsDiagnosticConsent { return .consent }
        if appState.syncSetup.needsOnboardingChoice { return .onboarding }
        switch appState.initialSetupRestoration.phase {
        case .hidden: break
        case .unavailable: return .restoreUnavailable
        case .checking, .restoring, .slow, .stopping: return nil
        }
        if showsStartupLogo { return nil }
        if appState.profileFlow.isPresentingProfileSelection { return .profiles }
        if appState.profileFlow.pendingSetupProfile != nil { return .profileSetup }
        switch appState.rootPresentationState {
        case .launching: return nil
        case .onboarding: return .accountSetup
        case .ready: return .content
        case .failed: return .error
        }
    }

    private var needsDiagnosticConsent: Bool {
        crashReporting.isConfigured && appState.crashReportingModel.needsConsent
    }

    private var showsStartupLogo: Bool {
        !startupLogoIntroCompleted || appState.rootPresentationState == .launching
    }

    private var launchView: some View {
        LaunchView { startupLogoIntroCompleted = true }
    }

    private var routedContent: some View {
        ZStack {
            if showsStartupLogo {
                launchView
            } else if appState.allowsStandalonePlayback && appState.profileFlow.isPresentingProfileSelection
                && !appState.profileFlow.isForegroundLocked {
                ProfileSelectionView(
                    appState: appState,
                    canCancel: appState.profileFlow.isProfileSelectionCancelable
                )
            } else if let setupProfile = appState.profileFlow.pendingSetupProfile,
                      setupProfile.id == appState.profilesModel.activeProfileID,
                      !appState.profileFlow.isPresentingProfileSelection {
                ProfileSetupFlowView(
                    appState: appState,
                    profile: setupProfile,
                    deviceColorScheme: systemColorScheme,
                    onAppearanceSelected: completeAppearanceIntroductions
                )
                .id(setupProfile.id)
            } else {
                switch appState.rootPresentationState {
            case .launching:
                EmptyView()

            case let .onboarding(step, canReturnToApp):
                OnboardingFlowView(
                    appState: appState,
                    step: step,
                    canReturnToApp: canReturnToApp,
                    deviceColorScheme: systemColorScheme,
                    onSetUpFromAnotherDevice: canReturnToApp ? nil : { showSyncReceive = true },
                    onAppearanceSelected: completeAppearanceIntroductions
                )

            case .ready:
                ZStack {
                if appState.profileFlow.isPresentingProfileSelection && !appState.profileFlow.isForegroundLocked {
                    ProfileSelectionView(appState: appState, canCancel: appState.profileFlow.isProfileSelectionCancelable)
                        .transition(.opacity)
                } else if showsMarkerPreview, !appState.profilesModel.activeProfile.isKids {
                    markerPreview
                } else {
                    // Disabling every server persists across launches. Keep
                    // Settings reachable with no accounts so the viewer can
                    // enable one again.
                    let accounts = appState.accountsProviders.homeAccounts
                    let detailCache = detailCacheFactory.cache(
                        for: DetailSnapshotCacheScope(
                            profileID: appState.profilesModel.activeProfileID,
                            identityMaterial: HomeRuntimeScope.identityKey(
                                profileID: appState.profilesModel.activeProfileID,
                                plexPlaybackIdentityKey: appState.profilesModel.activeProfile
                                    .plexPlaybackIdentityKey(for: accounts.map(\.account))
                            ) + "|" + HomeRuntimeScope.accountScopeKey(accounts.map(\.account))
                        )
                    )
                    let createProfileForSetup: (ProfileDraft) -> Void = { draft in
                        appState.createProfileForSetup(draft, isKids: false)
                    }

                    let debugActions = DebugSettingsActions(
                        resetToFirstRun: { appState.resetToFirstRunForDebugging() },
                        reviewSyncErasure: { showSyncErasure = true }
                    )
                    let syncRepairActions = SyncRepairActions(
                        redownload: { appState.redownloadCloudSync() },
                        reset: { appState.resetCloudSync() }
                    )
                    AppLanguageScope(model: appState.profileSettings.appLanguageModel) {
                    MainTabView(
                        accounts: accounts,
                        accountsProviders: appState.accountsProviders,
                        detailSnapshotCache: detailCache,
                        currentAccounts: { appState.accountsProviders.homeAccounts },
                        networkFileResolver: appState.mediaShare.networkFileResolver,
                        authenticatedHTTPResolver: appState.authenticatedHTTPResolver,
                        offlinePlaybackResolver: appState.offlinePlaybackResolver,
                        profileSettings: appState.profileSettings,
                        syncServices: SyncServices(
                            ratingsProvider: appState.ratingsProvider,
                            trakt: appState.traktService,
                            simkl: appState.simklService,
                            wetrakr: appState.wetrakrService,
                            publicMetaDB: appState.publicMetaDBService,
                            makePublicMetaDBHistoryImport: appState.makePublicMetaDBHistoryImport,
                            makeTraktHistoryImport: appState.makeTraktHistoryImport,
                            makeSimklHistoryImport: appState.makeSimklHistoryImport,
                            makeWetrakrHistoryImport: appState.makeWetrakrHistoryImport,
                            mdbListHistory: MDBListHistoryActions(
                                makeEnrollment: appState.makeMDBListHistoryImport,
                                makeTransfer: appState.makeMDBListHistoryTransfer
                            ),
                            makeAniListHistoryImport: appState.makeAniListHistoryImport,
                            makeMALHistoryImport: appState.makeMALHistoryImport,
                            seer: appState.seerService,
                            anilist: appState.anilistService,
                            mal: appState.malService,
                            lastfm: appState.lastfmService
                        ),
                        seriesTrackStore: SeriesTrackPreferenceStore(namespace: appState.profilesModel.activeNamespace),
                        crashReportingModel: appState.crashReportingModel,
                        crashReportingConfigured: crashReporting.isConfigured,
                        shareScanStatusModel: appState.mediaShare.scanStatus,
                        audioController: appState.audioController,
                        homeLayoutStore: HomeLayoutStore(namespace: appState.profilesModel.activeNamespace),
                        homeContentStore: HomeContentStore(namespace: appState.profilesModel.activeNamespace),
                        watchlistAvailability: { appState.navigationWatchlistAvailability },
                        mediaItemActionHandler: appState.mediaItemActionHandler,
                        enqueueWatchMutation: { appState.enqueueWatchMutation($0) },
                        completeLibraryChannelPlayback: makeLibraryChannelCompletionHandler(
                            profileID: appState.profilesModel.activeProfileID
                        ),
                        isLiveTVProfileAuthorized: { [appState] in appState.isLiveTVProfileAuthorized },
                        watchBridge: appState.makePlaybackWatchBridge(),
                        pendingWatchMutations: { await appState.pendingWatchMutations() },
                        appliedWatchRecency: { await appState.appliedWatchRecency() },
                        displayAccounts: appState.accountsProviders.accounts,
                        activeAccountID: appState.accountsProviders.primaryActiveAccount?.id,
                        profiles: appState.profilesModel.profilesByRecency,
                        activeProfile: appState.profilesModel.activeProfile,
                        liveTVPreferencesNamespace: appState.profilesModel.activeNamespace,
                        plexIdentityGeneration: appState.plexHomeUsers.plexIdentityGeneration,
                        automaticSignIn: AutomaticSignInSettings(
                            isEnabled: Binding(
                                get: { appState.plexHomeUsers.automaticallySignIn },
                                set: { appState.profileFlow.setAutomaticallySignIn($0) }
                            ),
                            error: appState.plexHomeUsers.automaticSignInError
                        ),
                        homeRuntime: HomeTabRuntime(
                            homeViewModel: homeViewModelBox,
                            scopeKey: appState.currentHomeScopeKey,
                            updateHomeCatalog: { [weak appState] in appState?.updateHomeCatalog($0) },
                            allowsHomeAccess: { [weak appState] key in
                                appState?.allowsHomeAccess(to: key) == true
                            },
                            topShelf: appState.topShelfPublication,
                            trackerWatchHistory: appState.accountsProviders.trackerWatchHistory,
                            pendingPlay: appState.pendingPlay,
                            screenshotDirector: appState.screenshotDirector,
                            mediaLinkPresentationReady: allowsStartupContentFocus && !settingsCoverPresented,
                            resolveMediaLink: { try await appState.identityIndex.resolveMediaLink($0, accounts: $1, scope: $2) },
                            startupWorkGate: appState.startupBackgroundWorkGate
                        ),
                        upcomingAccounts: { appState.upcomingAccounts },
                        upcomingWatchlist: {
                            (appState.resolvedUniversalWatchlistItems(candidates: []), appState.mediaAliasLedger.activeSnapshot)
                        },
                        refreshWatchlist: {
                            guard appState.isActiveProfileAuthorized else { return }
                            await appState.refreshWatchlistOnRevisit()
                        },
                        isAccountIncludedInActiveProfile: { appState.profileFlow.isAccountIncludedInActiveProfile($0) },
                        onSetAccountIncluded: { appState.profileFlow.setAccount($0, includedInActiveProfile: $1) },
                        onSaveProfile: { appState.profileFlow.saveProfile($0) },
                        onCreateProfile: createProfileForSetup,
                        onUpdateProfileCosmetics: { appState.profileFlow.updateProfileCosmetics($0) },
                        onDeleteProfile: { appState.profileFlow.removeProfile(id: $0) },
                        onAddAccount: { appState.addAccount() },
                        onAddUser: { appState.beginAddingUser(on: $0) },
                        onRemoveAccount: { appState.removeAccount(id: $0.id) },
                        onRemoveAccountEverywhere: { appState.removeAccountEverywhere(id: $0.id) },
                        offersRemoveEverywhere: appState.offersRemoveEverywhere,
                        onRescanShare: { appState.mediaShare.rescanShare(accountID: $0) },
                        onRebuildLibraryIndex: { accountID in
                            Task { await appState.identityIndex.rebuildLibraryIndex(accountID: accountID) }
                        },
                        onPollShares: { appState.mediaShare.pollSharesForChanges() },
                        onSignOutAll: { appState.signOutAll() },
                        onSwitchProfile: { appState.profileFlow.requestProfileSelection() },
                        debugActions: debugActions,
                        plexHomeUsersFetcher: { await appState.plexHomeUsers.plexHomeUsers(forAccountID: $0) },
                        onSelectPlexHomeUser: { appState.plexHomeUsers.setPlexHomeUserForActiveProfile(accountID: $0, user: $1) },
                        onSetProfileLock: { appState.setLock($1, forProfile: $0) },
                        validatePlexPIN: { pin, profileID in
                            await appState.plexHomeUsers.validatePlexPIN(
                                pin,
                                forProfile: profileID
                            )
                        },
                        onSetKidsProfile: { appState.setKidsProfile($1, forProfile: $0) },
                        isProfileUnlocked: { appState.profileFlow.isUnlockedThisRun($0) },
                        onProfileUnlocked: { appState.profileFlow.noteUnlocked($0) },
                        onSetSeerrUser: { appState.setSeerrUserForProfile(profileID: $0, user: $1) },
                        metadataSettings: appState.makeMetadataSettingsDependencies(),
                        identitySources: appState.identityIndex.identitySourcesProvider,
                        searchTitleIndex: appState.identityIndex.identitySnapshotStore,
                        identityRevision: appState.identityIndex.identityRevisionProvider,
                        onWarmIdentityIndex: { appState.identityIndex.warmIdentityIndex() },
                        onSetUpAnotherDevice: { showSyncSend = true },
                        syncEnabled: appState.syncSetup.isEnabled,
                        onSetSyncEnabled: { appState.setSyncSetupEnabled($0) },
                        syncStatusSummary: SyncStatusProvider(inventory: {
                            guard let sync = appState.cloudSync else { throw CocoaError(.featureUnsupported) }
                            return try await sync.dataInventory()
                        }) {
                            Self.syncStatusPresentation(appState.cloudSyncStatus)
                        },
                        onSyncNow: { appState.syncCloudNow() },
                        syncRepair: syncRepairActions,
                        pendingSyncedServers: appState.accountsProviders.scopedSetupDescriptors(appState.cloudSyncUI.pendingSyncedServers),
                        onIgnorePendingServer: { appState.ignorePendingSyncedServer($0) },
                        onSetUpPendingServer: setUpPendingServer,
                        admissionContext: appState.admissionContext,
                        pendingStandaloneLiveTVEntry: appState.pendingStandaloneLiveTVEntry,
                        onConsumeStandaloneLiveTVEntry: {
                            _ = appState.consumeStandaloneLiveTVEntryIntent()
                        },
                        onConfiguredIPTVPlaylist: {
                            _ = appState.recordSuccessfulIPTVSetup()
                        },
                        settingsEntryRequested: appState.profileFlow.pendingSettingsProfileID
                            == appState.profilesModel.activeProfileID,
                        onConsumeSettingsEntry: {
                            appState.profileFlow.consumeSettingsEntry(for: appState.profilesModel.activeProfileID)
                        }
                    )
                    .id(rootScopeIdentity)
                    .transition(.opacity)
                    }
                }
                }
                .animation(.easeInOut(duration: 0.5), value: appState.profileFlow.isChoosingProfile)

            case let .failed(error, _):
                FailureView(message: error.userMessage) {
                    appState.retry()
                }
            }
            }
        }
    }

    // Combining routing, appearance and lifecycle modifiers into one nested type can overflow
    // the tvOS main-thread stack at launch.
    private var setupContent: some View {
        AnyView(routedContent)
        .modifier(AccountSetupOverlay(
            appState: appState, deviceColorScheme: systemColorScheme,
            presentationEnabled: !showsStartupLogo && !settingsCoverPresented,
            onAppearanceSelected: completeAppearanceIntroductions
        ))
        .environment(\.settingsPageCoverWrapper, { content in
            AnyView(content
                .modifier(DismissSettingsForExternalNavigation(
                    pending: appState.pendingPlay,
                    canOpenSearch: allowsStartupContentFocus && appState.isActiveProfileAuthorized
                ))
                .modifier(AccountSetupOverlay(
                    appState: appState, deviceColorScheme: systemColorScheme,
                    onAppearanceSelected: completeAppearanceIntroductions
                ))
                .onAppear { settingsCoverPresented = true }
                .onDisappear { settingsCoverPresented = false })
        })
        .background { AppBackground(palette: resolvedPalette) }
        .environment(\.mdbListService, appState.activeMDBListService)
        .environment(\.themePalette, resolvedPalette)
        .environment(contentRefreshCoordinator)
        .environment(\.managedProviderSetupRouter, providerSetupRouter)
        .environment(\.profileUnlockAccount, { error in
            guard appState.isActiveProfileAuthorized, !appState.profileFlow.managementRequiresParentalPIN else { return nil }
            return appState.accountsProviders.profileUnlockAccount(for: error)
        })
        .onChange(of: appState.profilesModel.activeProfileID) { _, _ in
            providerSetupRouter.addressAccount = nil
            providerSetupRouter.reauthenticationAccount = nil
            contentRefreshCoordinator.reset()
        }
        .onChange(of: providerSetupRouter.request?.id) { _, _ in
            guard let request = providerSetupRouter.request else { return }
            providerSetupRouter.request = nil
            appState.addAccount(provider: .iptv, playlist: request.playlist, iptvAccount: request.account)
        }
        .environment(\.gradientBackgroundsEnabled, appState.profileSettings.themeModel.gradientEnabled)
        .environment(appState.profileSettings.contentRatingModel)
        .environment(\.plozzShowsContentRatings, appState.profileSettings.contentRatingModel.showsRatings)
        .environment(\.familyGuidanceProvider, appState.familyGuidance)
        .detailPlaybackPreparationEnvironment(
            appState.detailPlaybackPreparation,
            accountIDs: appState.accountsProviders.resolvedActiveAccounts.map(\.account.id)
        )
        .environment(\.detailHeaderSettings, appState.profileSettings.detailPageModel)
        .environment(\.ratingDiscovery, RatingDiscovery(
            scope: appState.currentHomeScopeKey,
            accounts: appState.isActiveProfileAuthorized ? appState.accountsProviders.homeAccounts : [],
            disabledLibraries: appState.profileSettings.homeLibraryVisibilityModel.visibility.disabledKeys,
            online: RatingsServiceConfig.resolved().availableRatingSources
        ))
        .environment(appState.profileSettings.libraryPresentationModel)
        .environment(\.libraryPresentationLoader, LibraryPresentationLoader(
            settings: appState.profileSettings.libraryPresentationModel,
            namespace: appState.profilesModel.activeNamespace
        ))
        .environment(\.useServerVersionFormatting, appState.profileSettings.playbackModel.settings.useServerVersionFormatting)
        .environment(
            \.versionPickerAudioLanguage,
            appState.profileSettings.playbackModel.settings.audioLanguagePreference.explicitLanguageCode
        )
    }

    private var themedContent: some View {
        AnyView(setupContent)
        .transientStatusOverlay(
            presenter: appState.transientStatusPresenter,
            palette: resolvedPalette
        )
        // PlozzMetrics samples typography only at construction, so reading dynamicTypeSize
        // here is what keeps text sizes responsive to changes.
        .environment(
            \.plozzMetrics,
            PlozzMetrics(
                density: appState.profileSettings.uiDensityModel.density,
                dynamicTypeSize: dynamicTypeSize
            )
        )
        .environment(\.plozzCardStyle, appState.profileSettings.cardStyleModel.style)
        .environment(\.plozzCardCaptionSettings, appState.profileSettings.cardStyleModel.captions)
        .environment(
            \.plozzContinueWatchingPresentation,
            ContinueWatchingPresentation(
                visibility: appState.profileSettings.homeLibraryVisibilityModel.visibility,
                isShowcase: appState.profileSettings.heroSettingsModel.settings.immersiveRows
            )
        )
        .environment(
            \.plozzContinueWatchingPlaybackDetails,
            appState.profileSettings.homeLibraryVisibilityModel.continueWatchingPlaybackDetails
        )
        .environment(\.plozzArtworkSettings, appState.profileSettings.cardStyleModel.artwork)
        .environment(\.plozzArtworkProviders, appState.metadataProviderSettingsModel.settings)
        .environment(\.plozzCardFocusStyle, appState.profileSettings.cardStyleModel.focusStyle)
        .environment(\.plozzWatchStatusIndicator, appState.profileSettings.watchStatusIndicatorModel.indicator)
        .environment(\.plozzWatchIndicatorColor, appState.profileSettings.watchStatusIndicatorModel.color)
        .environment(\.plozzShowsUnwatchedEpisodeCount, appState.profileSettings.watchStatusIndicatorModel.showsUnwatchedEpisodeCount)
        .environment(\.plozzShowsProgressBars, appState.profileSettings.watchStatusIndicatorModel.showsProgressBars)
        .environment(\.plozzEpisodeCountBadgeStyle, appState.profileSettings.watchStatusIndicatorModel.episodeCountStyle)
        .environment(\.plozzSeerConnected, appState.seerService.hasRequestDestination)
        .task(id: appState.mediaRequestServers, priority: .utility) {
            await appState.seerService.refreshRequestServers(appState.mediaRequestServers) { [weak appState] in
                appState?.mediaRequestServers
            }
        }
        .environment(\.plozzNavigationStyle, appState.profileSettings.navigationStyleModel.style)
        .environment(
            \.plozzReduceTransparency,
            appState.profileSettings.transparencyModel.preference.reducesTransparency(
                systemReduceTransparency: systemReduceTransparency
            )
        )
        .environment(\.plozzHardwareTier, Self.hardwareTier)
        .environment(\.plozzHDRDisplayActive, glassPerformance.budget.contentIsHDR)
        .environment(appState.profilesModel)
        .environment(appState.profileSettings.navigationStyleModel)
        .environment(appState.profileSettings.homeLibraryVisibilityModel)
        .homeEditorSnapshot(RuntimeHomeContentSnapshot(appState: appState, models: homeViewModelBox))
        .environment(appState.guidePreparation)
        .environment(appState.liveTVAlternateAddresses)
        .environment(appState.extraGuides)
        .environment(glassPerformance)
        .environment(displayVeil)
        #if os(tvOS)
        .environment(\.tvProfileForegroundState, foregroundProtection)
        .environment(\.navigationStartupFocusAllowed, allowsStartupContentFocus)
        .background(
            TVProfileForegroundShield(flow: appState.profileFlow) { dismiss in
                foregroundProfileGate(onUnlock: dismiss)
            }
            .frame(width: 0, height: 0)
        )
        #endif
        // preferredColorScheme overrides the window and masks the device scheme needed by
        // System mode. Set the environment only for descendants.
        .environment(\.colorScheme, resolvedPalette.isLight ? .light : .dark)
    }

    private var appContent: some View {
        let _ = plozzPrintChanges { Self._printChanges() }
        let requests = presentationRequests
        let setup = appState.homeHeroSetup
        return AnyView(themedContent)
        .task(id: setup, priority: .utility) {
            guard let setup else { return }
            await setup.prepare(
                accounts: appState.accountsProviders, layout: appState.profileSettings.homeLibraryVisibilityModel,
                artwork: appState.profileSettings.cardStyleModel.artwork, style: .landscape,
                isCurrent: { appState.homeHeroSetup == setup }
            )
        }
        .task { appState.profileFlow.resumeSetupIfNeeded() }
        .task(id: featureIntroductionStartupReady) {
            if featureIntroductionStartupReady {
                pendingFeatureIntroduction = nextFeatureIntroduction
            }
        }
        .task(id: releaseNotesStartupReady) {
            if releaseNotesStartupReady {
                releaseNotes.prepareForStartup()
                startupNotesPrepared = true
            }
        }
        .onChange(of: requests, initial: true) { _, _ in
            updateRootPresentation()
        }
        .plozzFullScreenCover(
            isPresented: Binding(
                get: { rootPresentation.isPresented },
                set: { if !$0 { rootPresentation.dismiss() } }
            ),
            onDismiss: rootPresentationDidDismiss
        ) {
            rootPresentationContent
                .environment(\.themePalette, resolvedPalette)
                .environment(\.gradientBackgroundsEnabled, appState.profileSettings.themeModel.gradientEnabled)
                .environment(\.colorScheme, resolvedPalette.isLight ? .light : .dark)
                .environment(\.plozzReduceTransparency,
                    appState.profileSettings.transparencyModel.preference.reducesTransparency(
                        systemReduceTransparency: systemReduceTransparency
                    ))
                .environment(\.plozzHardwareTier, Self.hardwareTier)
                .environment(appState.profilesModel)
        }
        .task {
            while case .launching = appState.state {
                let namespace = appState.profilesModel.activeNamespace
                await HomeContentPrewarmer.shared.prepare {
                    HomeContentStore(namespace: namespace)
                }
                guard !Task.isCancelled else { return }
                guard namespace == appState.profilesModel.activeNamespace else { continue }
                await appState.bootstrapForLaunch()
                guard !Task.isCancelled else { return }
            }
            appState.topShelfPublication.start()
            ScreenshotSeed.applyIfRequested(to: appState)
            appState.drainWatchOutbox()
            reconcileCrashReporting()
        }
        .onChange(of: appState.crashReportingModel.isEnabled) { _, _ in
            reconcileCrashReporting()
        }
        .onChange(of: appState.isActiveProfileAuthorized) { _, authorized in
            if authorized {
                appState.retryWatchOutboxIfAllowed()
            } else {
                homeViewModelBox.discard { $0.invalidate() }
            }
        }
        .onChange(of: appState.isActiveProfileAuthorized ? appState.currentHomeScopeKey : nil, initial: true) { previous, current in
            if let previous, previous != current, homeViewModelBox.existingValue(forKey: previous) != nil {
                homeViewModelBox.discard { $0.invalidate() }
            }
            if current != nil, !showsMarkerPreview, !settingsCoverPresented {
                HomeTabRuntime.preloadHomeIfAuthorized(appState: appState, homeViewModelBox: homeViewModelBox)
            }
        }
        .onChange(of: appState.homeCatalogKey) { _, _ in
            if let model = homeViewModelBox.existingValue(forKey: appState.currentHomeScopeKey) {
                appState.updateHomeCatalog(model)
            }
        }
        .onChange(of: appState.profilesModel.activeProfileID) { _, _ in
            appState.retryWatchOutboxIfAllowed()
        }
        .onReceive(NotificationCenter.default.publisher(for: MainThreadStallProbe.contextDidChange)) { _ in
            crashReporting.setScreen(CrashReportScreen(context: MainThreadStallProbe.context))
        }
        .onReceive(NotificationCenter.default.publisher(for: PlayerMarkerPreviewRequest.notification)) { _ in
            if PlayerMarkerPreviewRequest.isAvailable, DeveloperModeModel.shared.isEnabled,
               !appState.profilesModel.activeProfile.isKids {
                showsMarkerPreview = true
            }
        }
        .onChange(of: DeveloperModeModel.shared.isEnabled) { _, enabled in
            if !enabled { showsMarkerPreview = false }
        }
        .onChange(of: appState.state, initial: true) { _, _ in
            #if DEBUG && os(tvOS)
            if PlayerMarkerPreviewRequest.isRequested() {
                HandoffDiagnostics.emit("player MARKER_PREVIEW_ROUTE requested=\(showsMarkerPreview) \(MarkerPreviewLibrarySource.gateSummary(appState))")
            }
            #endif
        }
        .background(
            ColorSchemeMirror { scheme in
                if systemColorScheme != scheme { systemColorScheme = scheme }
            }
        )
        .background(
            ContentRefreshLifecycleReader(coordinator: contentRefreshCoordinator)
        )
        .background(
            ScenePhaseEffects(
                onPhaseChange: { phase in
                    #if os(tvOS)
                    let externalDeparture = ExternalPlaybackRuntime.shared.consumeForegroundDeparture(
                        forProfile: appState.profilesModel.activeProfileID
                    )
                    let shouldLock = foregroundProtection.shouldLock(
                        after: phase,
                        leavingForExternalPlayer: externalDeparture,
                        delay: appState.profileFlow.foregroundReturnDelay
                    )
                    if shouldLock || (phase == .background && appState.profileFlow.isForegroundLocked) {
                        appState.lockBrowsingForForegroundIfNeeded()
                    }
                    if phase == .background { appState.topShelfPublication.prepareForHomeScreen() }
                    #endif
                },
                onBackgroundWorkAllowed: { allowed in
                    appState.setWatchRetryActive(allowed)
                    appState.mediaShare.setBackgroundWorkAllowed(allowed)
                    appState.accountsProviders.setTrackerHistorySyncForeground(allowed)
                    if allowed { Task { await appState.synchronizeTrackerHistoryOnForeground() } }
                },
                onBecameActive: {
                    Task {
                        guard appState.isActiveProfileAuthorized else { return }
                        await appState.refreshWatchlistOnRevisit()
                    }
                    appState.accountsProviders.refreshProfilePhotos()
                    appState.retryUnconfirmedCredentials()
                    appState.drainWatchOutbox()
                    appState.syncCloudOnForeground()
                }
            )
        )
        .externalPlayerSupport(
            context: { appState.externalPlaybackContext() },
            legacySettings: { appState.profileSettings.playbackModel.settings.externalPlayer },
            onProgress: { try await appState.finishExternalPlayback($0) }
        )
        .overlay {
            Color.black
                .opacity(displayVeil.veilOpacity)
                .ignoresSafeArea()
                .allowsHitTesting(displayVeil.veilOpacity > 0.01)
        }
        .modifier(RootDisplaySettleObserver { displayVeil.displayDidSettle() })
        .displayModeSwitchDiagnostics()
        .installNightShiftOverlay(appState.profileSettings.nightShiftModel)
        .modifier(ReducedMotion())
    }

    #if os(tvOS)
    private func foregroundProfileGate(onUnlock: @escaping () -> Void) -> some View {
        ForegroundProfileGateView(appState: appState, onUnlock: onUnlock)
        .environment(\.themePalette, resolvedPalette)
        .environment(\.gradientBackgroundsEnabled, appState.profileSettings.themeModel.gradientEnabled)
        .environment(\.colorScheme, resolvedPalette.isLight ? .light : .dark)
        .environment(\.plozzReduceTransparency,
            appState.profileSettings.transparencyModel.preference.reducesTransparency(
                systemReduceTransparency: systemReduceTransparency
            ))
        .environment(\.plozzHardwareTier, Self.hardwareTier)
        .environment(appState.profilesModel)
    }
    #endif

    private static func syncStatusPresentation(
        _ status: CloudSyncStatus
    ) -> SyncStatusPresentation {
        SyncStatusPresentation(
            summary: status.summary,
            isSyncing: status.phase == .syncing,
            itemCount: status.syncedRecordCount,
            accountTag: status.accountTag,
            isRecovering: status.isRecovering
        )
    }
}

private enum OnboardingPage: Equatable {
    case selectingServer(canReturnToApp: Bool)
    case authenticating(MediaServer)
    case selectPlexUser(PlexHomeUsersModel.PendingPlexUserSelection?)
    case selectLibraries
    case confirmProfile
    case selectSeerr
    case selectTheme
    case selectNavigation

    init(
        step: OnboardingStep,
        canReturnToApp: Bool,
        plexUserSelection: PlexHomeUsersModel.PendingPlexUserSelection?
    ) {
        switch step {
        case .selectingServer:
            self = .selectingServer(canReturnToApp: canReturnToApp)
        case let .authenticating(server):
            self = .authenticating(server)
        case .selectPlexUser:
            self = .selectPlexUser(plexUserSelection)
        case .selectLibraries:
            self = .selectLibraries
        case .confirmProfile:
            self = .confirmProfile
        case .selectSeerr:
            self = .selectSeerr
        case .selectTheme:
            self = .selectTheme
        case .selectNavigation:
            self = .selectNavigation
        }
    }

    var order: Int {
        switch self {
        case .selectingServer: 0
        case .authenticating: 1
        case .selectPlexUser: 2
        case .selectLibraries: 3
        case .confirmProfile: 4
        case .selectSeerr: 5
        case .selectTheme: 6
        case .selectNavigation: 7
        }
    }

    var transitionID: String {
        switch self {
        case let .selectingServer(canReturnToApp):
            "selectingServer-\(canReturnToApp)"
        case let .authenticating(server):
            "authenticating-\(server.id)"
        case let .selectPlexUser(selection):
            "selectPlexUser-\(selection?.accountID ?? "pending")"
        case .selectLibraries:
            "selectLibraries"
        case .confirmProfile:
            "confirmProfile"
        case .selectSeerr:
            "selectSeerr"
        case .selectTheme:
            "selectTheme"
        case .selectNavigation:
            "selectNavigation"
        }
    }
}

struct OnboardingFlowView: View {
    let appState: AppState
    let step: OnboardingStep
    let canReturnToApp: Bool
    let deviceColorScheme: ColorScheme
    var onSetUpFromAnotherDevice: (() -> Void)?
    var onAppearanceSelected: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayedPage: OnboardingPage
    @State private var sourceSetupGeneration: Int
    @State private var pendingPage: OnboardingPage?
    @State private var navigationDirection: OnboardingNavigationDirection = .forward
    @State private var isTransitioning = false

    init(
        appState: AppState,
        step: OnboardingStep,
        canReturnToApp: Bool,
        deviceColorScheme: ColorScheme,
        onSetUpFromAnotherDevice: (() -> Void)? = nil,
        onAppearanceSelected: (() -> Void)? = nil
    ) {
        self.appState = appState
        self.step = step
        self.canReturnToApp = canReturnToApp
        self.deviceColorScheme = deviceColorScheme
        self.onSetUpFromAnotherDevice = onSetUpFromAnotherDevice
        self.onAppearanceSelected = onAppearanceSelected
        _sourceSetupGeneration = State(initialValue: appState.profilesModel.selectionGeneration)
        _displayedPage = State(initialValue: OnboardingPage(
            step: step,
            canReturnToApp: canReturnToApp,
            plexUserSelection: appState.plexHomeUsers.pendingPlexUserSelection
        ))
    }

    var body: some View {
        ZStack {
            OnboardingPageContent(
                page: displayedPage,
                appState: appState,
                generation: sourceSetupGeneration,
                deviceColorScheme: deviceColorScheme,
                onSetUpFromAnotherDevice: onSetUpFromAnotherDevice,
                onAppearanceSelected: onAppearanceSelected
            )
            .id(displayedPage.transitionID)
            .geometryGroup()
            .transition(pageTransition)
            .allowsHitTesting(!isTransitioning)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: currentPage) { _, newPage in
            enqueue(newPage)
        }
        .prepareSeerrSetup(appState.seerService)
    }

    private var currentPage: OnboardingPage {
        OnboardingPage(
            step: step,
            canReturnToApp: canReturnToApp,
            plexUserSelection: appState.plexHomeUsers.pendingPlexUserSelection
        )
    }

    private var pageTransition: AnyTransition {
        OnboardingPageMotion.transition(
            direction: navigationDirection,
            reduceMotion: reduceMotion
        )
    }

    private func enqueue(_ page: OnboardingPage) {
        guard page != displayedPage || isTransitioning else { return }
        pendingPage = page
        guard !isTransitioning else { return }
        transitionToPendingPage()
    }

    private func transitionToPendingPage() {
        guard let nextPage = pendingPage else { return }
        pendingPage = nil
        guard nextPage != displayedPage else { return }

        let outgoingPage = displayedPage
        navigationDirection = direction(from: outgoingPage, to: nextPage)
        isTransitioning = true

        withAnimation(
            OnboardingPageMotion.animation(reduceMotion: reduceMotion),
            completionCriteria: .logicallyComplete
        ) {
            displayedPage = nextPage
        } completion: {
            isTransitioning = false
            if pendingPage == displayedPage {
                pendingPage = nil
            }
            if pendingPage != nil {
                transitionToPendingPage()
            }
        }
    }

    private func direction(
        from oldPage: OnboardingPage,
        to newPage: OnboardingPage
    ) -> OnboardingNavigationDirection {
        newPage.order < oldPage.order ? .backward : .forward
    }
}

private struct OnboardingPageContent: View {
    let page: OnboardingPage
    let appState: AppState
    let generation: Int
    let deviceColorScheme: ColorScheme
    var onSetUpFromAnotherDevice: (() -> Void)?
    var onAppearanceSelected: (() -> Void)?

    @ViewBuilder
    var body: some View {
        let visit = appState.onboardingVisit
        let ownsPage = {
            guard visit == appState.onboardingVisit, generation == appState.profilesModel.selectionGeneration,
                  case let .onboarding(step, canReturn) = appState.state else { return false }
            return page == OnboardingPage(step: step, canReturnToApp: canReturn,
                                          plexUserSelection: appState.plexHomeUsers.pendingPlexUserSelection)
        }
        let permitsSetup = { ownsPage() && appState.permitsSourceSetup(generation: generation) }
        let cancel = { if ownsPage() { appState.cancelAuthentication() } }
        let setupID = appState.profilesModel.activeProfileID
        let setupVisit = appState.profileFlow.setupVisit
        switch page {
        case let .selectingServer(canReturnToApp):
            AddAccountView(
                deviceID: appState.accountsProviders.deviceID,
                canReturnToApp: canReturnToApp,
                initialProvider: appState.pendingOnboardingProvider,
                initialIPTVPlaylist: appState.pendingIPTVPlaylist,
                reconnectingIPTV: appState.pendingIPTVAccount.map {
                    $0.session(token: appState.accountsProviders.accountStore.token(for: $0.id) ?? "")
                },
                onMediaBrowserServerSelected: { server in
                    guard permitsSetup() else { return }
                    appState.selectServer(server)
                },
                onPlexAuthenticated: { session in
                    guard permitsSetup() else { throw AppError.cancelled }
                    guard appState.didAuthenticate(session) else { throw AppError.invalidResponse }
                },
                onIPTVAuthenticated: { [previous = appState.pendingIPTVAccount] session in
                    guard permitsSetup(),
                          previous.map({ original in
                              appState.accountsProviders.navigationAccounts.contains {
                                  $0.id == original.id && $0.credentialRevision == original.credentialRevision
                              }
                          }) != false,
                          appState.didAuthenticate(session, activateIPTVAccount: previous == nil) else {
                        throw IPTVAuthViewModel.CompletionError.persistence
                    }
                },
                onSubsonicAuthenticated: { session in
                    guard permitsSetup() else { throw AppError.cancelled }
                    guard appState.didAuthenticate(session) else { throw AppError.invalidResponse }
                },
                onPlexAuthenticatedMany: { sessions in
                    guard permitsSetup() else { throw AppError.cancelled }
                    guard appState.didAuthenticatePlexMany(sessions) else { throw AppError.invalidResponse }
                },
                onShareConfigured: { draft in
                    guard permitsSetup() else { return }
                    appState.didConfigureShare(
                        host: draft.host,
                        port: draft.port,
                        share: draft.share,
                        username: draft.username,
                        password: draft.password,
                        displayName: draft.displayName,
                        subpath: draft.subpath,
                        libraryConfiguration: draft.libraryConfiguration
                    )
                },
                onWebDAVShareConfigured: { config in
                    guard permitsSetup() else { return }
                    appState.didConfigureWebDAVShare(
                        baseURL: config.baseURL,
                        auth: config.auth,
                        trustPin: config.trustPin,
                        displayName: config.displayName,
                        libraryConfiguration: config.libraryConfiguration
                    )
                },
                onMediaShareConfigured: { result in
                    guard permitsSetup() else { return }
                    switch result {
                    case let .nfs(config):
                        appState.didConfigureNFSShare(
                            host: config.host,
                            port: config.port,
                            exportPath: config.exportPath,
                            subpath: config.subpath,
                            displayName: config.displayName,
                            libraryConfiguration: config.libraryConfiguration
                        )
                    case let .sftp(config):
                        appState.didConfigureSFTPShare(
                            host: config.host,
                            port: config.port,
                            path: config.path,
                            username: config.username,
                            password: config.password,
                            hostKeyPin: config.hostKeyPin,
                            displayName: config.displayName,
                            libraryConfiguration: config.libraryConfiguration
                        )
                    case let .ftp(config):
                        appState.didConfigureFTPShare(
                            baseURL: config.baseURL,
                            auth: config.auth,
                            trustPin: config.trustPin,
                            displayName: config.displayName,
                            libraryConfiguration: config.libraryConfiguration
                        )
                    }

                },
                onCancel: cancel,
                onSetUpFromAnotherDevice: onSetUpFromAnotherDevice,
                onSkipSource: appState.canSkipFirstProfileSource(generation: generation)
                    ? { if permitsSetup() { appState.skipFirstProfileSource(generation: generation) } } : nil,
                onCloseSetup: appState.isConnectingFirstProfileSource
                    ? { appState.closeProfileSetup(for: setupID, visit: setupVisit) } : nil,
                onLeaveProvider: appState.isConnectingFirstProfileSource
                    ? { if ownsPage() { appState.plexHomeUsers.clearUserSelection() } } : nil
            )

        case let .authenticating(server):
            if server.provider == .subsonic {
                SubsonicSignInView(
                    deviceID: appState.accountsProviders.deviceID,
                    address: server.baseURL.absoluteString,
                    onAuthenticated: { session in
                        guard permitsSetup() else { throw AppError.cancelled }
                        guard appState.didAuthenticate(session) else { throw AppError.invalidResponse }
                    },
                    onCancel: cancel
                )
            } else if server.provider == .plex {
                ProgressView("Finishing Plex sign-in…")
                    .font(.title2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                AuthView(server: server, deviceID: appState.accountsProviders.deviceID, onEmbySetup: { session, password in
                    guard !appState.profilesModel.firstRunProfileSetupComplete || appState.profilesModel.activeProfile.needsSetup else { return }
                    appState.seerService.prepareEmbySignIn(session, password: password, accounts: appState.accountsProviders.accounts)
                }, onAuthenticated: { session in
                    guard permitsSetup() else { throw AppError.cancelled }
                    guard appState.didAuthenticate(session) else { throw AppError.invalidResponse }
                }, onCancel: cancel)
            }

        case let .selectPlexUser(selection):
            if let selection {
                PlexUserSelectionView(
                    selection: selection,
                    onSetupBack: appState.isConnectingFirstProfileSource
                        ? { if ownsPage() { appState.backInProfileSetup(for: setupID, visit: setupVisit) } } : nil,
                    onImportAll: { ownsPage() ? appState.importPlexHomeProfilesDuringOnboarding(profileChoices: $0) : .failed },
                    onSelect: { user, addAll, choices in
                        ownsPage() && appState.selectPlexUserDuringOnboarding(user, addAllProfiles: addAll, profileChoices: choices)
                    }
                )
            } else {
                LaunchView()
            }

        case .selectLibraries:
            SelectLibrariesView(appState: appState)

        case .confirmProfile:
            FirstRunProfileView(appState: appState)

        case .selectSeerr:
            ProfileSeerrSetupView(
                seer: appState.seerService,
                profile: appState.profilesModel.activeProfile,
                onSelect: { user in
                    appState.setSeerrUserForProfile(
                        profileID: appState.profilesModel.activeProfileID,
                        user: user
                    )
                },
                onContinue: { appState.completeFirstRunSeerrSetup() }
            )

        case .selectTheme:
            SelectThemeView(
                appState: appState,
                onContinue: { appState.finishThemeSelection() },
                deviceColorScheme: deviceColorScheme
            )
        case .selectNavigation:
            SelectNavigationStyleView(
                appState: appState,
                onContinue: {
                    onAppearanceSelected?()
                    appState.finishNavigationSelection()
                }
            )
        }
    }
}

struct AccountSetupOverlay: ViewModifier {
    let appState: AppState
    let deviceColorScheme: ColorScheme
    var presentationEnabled = true
    var onAppearanceSelected: (() -> Void)?

    private var isPresented: Bool {
        presentationEnabled && appState.presentsAccountSetupOverApp
    }

    func body(content: Content) -> some View {
        content
            .disabled(isPresented)
            .accessibilityHidden(isPresented)
            .overlay {
                if isPresented {
                    ZStack {
                        AppBackground(palette: ThemePalette.palette(
                            for: appState.profileSettings.themeModel.theme,
                            systemColorScheme: deviceColorScheme
                        )).ignoresSafeArea()
                        switch appState.state {
                        case let .onboarding(step, canReturnToApp):
                            OnboardingFlowView(
                                appState: appState, step: step, canReturnToApp: canReturnToApp,
                                deviceColorScheme: deviceColorScheme,
                                onAppearanceSelected: onAppearanceSelected
                            )
                        case let .failed(error, _):
                            FailureView(message: error.userMessage) { appState.retry() }
                        default:
                            EmptyView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
    }
}

struct ProfileSetupFlowView: View {
    let appState: AppState
    let profile: Profile
    @State private var librariesStore = ProfileSetupLibrariesLoader()
    let deviceColorScheme: ColorScheme
    let onAppearanceSelected: () -> Void
    @StateObject private var librariesNavigation = ProfileSetupNavigationState()

    private var setupPalette: ThemePalette {
        ThemePalette.palette(
            for: appState.profileSettings.themeModel.theme,
            systemColorScheme: deviceColorScheme
        )
    }

    var body: some View {
        let flow = appState.profileFlow
        let visit = flow.setupVisit
        let back = { appState.backInProfileSetup(for: profile.id, visit: visit) }
        let close = { appState.closeProfileSetup(for: profile.id, visit: visit) }
        let advance = { appState.advanceProfileSetup(for: profile.id, visit: visit) }
        let managesLibraries = flow.setupStep == .libraries && !appState.isConnectingFirstProfileSource
            && (flow.usesSetupLibraryManagement || appState.accountsProviders.navigationAccounts.isEmpty)
        ZStack {
            AppBackground(palette: setupPalette)
                .ignoresSafeArea()

            if managesLibraries {
                ProfileSetupLibrariesView(
                    scope: appState.profileLibrariesScope(librariesStore: librariesStore),
                    navigationState: librariesNavigation, onBack: back, onClose: close, onDone: advance
                )
                .disabled(showsDetour)
                .opacity(showsDetour ? 0 : 1).accessibilityHidden(showsDetour)
            }

            if let request = appState.plexHomeUsers.pendingPlexPINRequest {
                PlexPINEntryView(
                    appState: appState,
                    userName: request.homeUserName,
                    avatarURLString: request.homeUserAvatarURL,
                    dismissOnSuccess: false,
                    onSubmit: { appState.plexHomeUsers.submitPlexPIN($0) },
                    onCancel: { appState.plexHomeUsers.cancelPlexPIN() }
                )
            } else if appState.isConnectingFirstProfileSource,
                      appState.state == .onboarding(.selectLibraries, canReturnToApp: true) {
                librarySelection(visit: visit, advance: advance, back: back, close: close)
            } else if case let .onboarding(step, canReturnToApp) = appState.state {
                let onboarding = OnboardingFlowView(
                    appState: appState,
                    step: step,
                    canReturnToApp: canReturnToApp,
                    deviceColorScheme: deviceColorScheme
                )
                if appState.isChoosingSetupPlexIdentity {
                    onboarding.onExitCommand(perform: back)
                        .modifier(ProfileSetupControls(back: back, close: close))
                } else {
                    onboarding
                }
            } else if case let .failed(error, _) = appState.state {
                FailureView(message: error.userMessage) { appState.retry() }
                    .modifier(ProfileSetupControls(back: back, close: close))
                    .onExitCommand(perform: back)
            } else if !managesLibraries, flow.ownsSetup(for: profile.id, visit: visit) {
                stageContent(visit: visit, advance: advance, back: back, close: close)
            }
        }
        .transaction { $0.animation = nil }
        .onChange(of: flow.setupStep == .source && appState.state == .ready
                  && appState.profilesModel.sourceMembershipsPrepared
                  && !appState.profilesModel.unconfirmedAccountSelectionProfileIDs.contains(profile.id)
                  && flow.ownsSetup(for: profile.id, visit: visit), initial: true) { _, ready in
            if ready { appState.beginFirstProfileSourceIfNeeded(for: profile.id) }
        }
        .prepareSeerrSetup(appState.seerService)
    }

    private var showsDetour: Bool {
        if appState.plexHomeUsers.pendingPlexPINRequest != nil { return true }
        if case .onboarding = appState.state { return true }
        if case .failed = appState.state { return true }
        return false
    }

    @ViewBuilder
    private func stageContent(
        visit: UUID, advance: @escaping () -> Void, back: @escaping () -> Void, close: @escaping () -> Void
    ) -> some View {
        let liveProfile = appState.profilesModel.activeProfile
        switch appState.profileFlow.setupStep {
        case .details:
            ProfileEditorView(
                editingProfile: liveProfile,
                photoSourceAccounts: appState.profileFlow.canEditSetupSource ? appState.accountsProviders.navigationAccounts : [],
                plexHomeUsersFetcher: { await appState.plexHomeUsers.plexHomeUsers(forAccountID: $0) },
                isSetupStep: true,
                onSave: { appState.saveSetupDetails($0, for: profile.id, visit: visit) },
                onLiveChange: { draft in
                    guard draft.id == profile.id, appState.profileFlow.ownsSetup(for: profile.id, visit: visit) else { return }
                    appState.profileFlow.updateProfileCosmetics(draft)
                },
                onCancel: close
            )
        case .source:
            ScrollView {
                VStack(spacing: 28) {
                    let accounts = appState.profileFlow.canEditSetupSource ? appState.accountsProviders.navigationAccounts : []
                    let staged = appState.stagedPlexSourceAccounts(for: profile.id, visit: visit)
                    Text(accounts.isEmpty && staged.isEmpty ? SettingsCopy.addSource : SettingsCopy.sources)
                        .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    if !appState.profilesModel.sourceMembershipsPrepared
                        || appState.profilesModel.unconfirmedAccountSelectionProfileIDs.contains(profile.id) {
                        Text("Couldn't load your sources.")
                        Button("Try Again") { appState.accountsProviders.reloadAccounts() }
                            .plozzActionButton(role: .secondary)
                    } else if staged.isEmpty, accounts.isEmpty, appState.isReviewingStagedPlexSource(visit: visit) {
                        Button { appState.beginFirstProfileSourceIfNeeded(for: profile.id) } label: { Text(SettingsCopy.addSource) }
                            .plozzActionButton()
                    } else if accounts.isEmpty && staged.isEmpty {
                        ProgressView()
                    } else {
                        if !accounts.isEmpty { Text("Connected").font(.headline) }
                        ForEach(accounts) { account in
                            Label {
                                VStack(alignment: .leading) {
                                    Text(verbatim: account.server.name)
                                    Text(verbatim: liveProfile.homeUserBinding(forPlexAccount: account.id)?.name
                                         ?? account.userName).font(.callout).plozzForeground(.secondary)
                                }
                            } icon: {
                                ProviderBrandMark(provider: account.server.provider, size: 48)
                            }
                        }
                        if !staged.isEmpty {
                            Text("Choose your Plex user").font(.headline)
                            ForEach(staged) { account in
                                Label {
                                    Text(verbatim: account.server.name)
                                } icon: { ProviderBrandMark(provider: .plex, size: 48) }
                            }
                        }
                        Button("Continue", action: advance).plozzActionButton()
                        if !appState.profileFlow.managementRequiresParentalPIN {
                            Button {
                                appState.addAnotherSetupSource(for: profile.id, visit: visit)
                            } label: { Text(SettingsCopy.addSource) }
                            .plozzActionButton(role: .secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .modifier(ProfileSetupControls(back: back, close: close))
            .onExitCommand(perform: back)
        case .libraries:
            librarySelection(visit: visit, advance: advance, back: back, close: close)
        case .seerr:
            ProfileSeerrSetupView(
                seer: appState.seerService,
                profile: liveProfile,
                onSelect: { user in
                    guard appState.profileFlow.ownsSetup(for: profile.id, visit: visit) else { return }
                    appState.setSeerrUserForProfile(profileID: profile.id, user: user)
                },
                onContinue: advance, onSetupBack: back
            )
            .modifier(ProfileSetupControls(back: back, close: close))
        case .theme:
            SelectThemeView(
                appState: appState,
                setupBack: back, onContinue: advance,
                deviceColorScheme: deviceColorScheme
            )
            .modifier(ProfileSetupControls(back: back, close: close))
        case .navigation:
            SelectNavigationStyleView(
                appState: appState,
                setupBack: back,
                onContinue: {
                    guard appState.profileFlow.ownsSetup(for: profile.id, visit: visit) else { return }
                    onAppearanceSelected()
                    advance()
                }
            )
            .modifier(ProfileSetupControls(back: back, close: close))
        case .lockOffer:
            if liveProfile.isLocked {
                VStack(spacing: 28) {
                    ProfileChip(profile: liveProfile)
                    Label("PIN is set", systemImage: "lock.fill")
                    Button("Done") { appState.finishProfileSetupFlow(for: profile.id, visit: visit) }
                        .plozzActionButton()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(ProfileSetupControls(back: back, close: close))
                .onExitCommand(perform: back)
            } else {
                ProfileLockOfferView(
                    profile: liveProfile,
                    syncEnabled: SyncSetupFeatureFlag().isEnabled,
                    validatePlexPIN: {
                        guard appState.profileFlow.ownsSetup(for: profile.id, visit: visit) else { return .unavailable }
                        return await appState.plexHomeUsers.validatePlexPIN($0, forProfile: profile.id)
                    },
                    onComplete: { appState.finishProfileSetupFlow(for: profile.id, visit: visit, lock: $0) },
                    onSkip: { appState.finishProfileSetupFlow(for: profile.id, visit: visit) },
                    onBack: back, onClose: close
                )
            }
        }
    }

    private func librarySelection(
        visit: UUID, advance: @escaping () -> Void, back: @escaping () -> Void, close: @escaping () -> Void
    ) -> some View {
        SelectLibrariesView(appState: appState, setup: .init(
            accountIDs: appState.accountsProviders.navigationAccounts.map(\.id),
            isCurrent: { appState.profileFlow.ownsSetup(for: profile.id, visit: visit) },
            onContinue: advance, onBack: back
        ))
        .modifier(ProfileSetupControls(back: back, close: close))
    }
}

struct ForegroundProfileGateView: View {
    let appState: AppState
    let onUnlock: () -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        let flow = appState.profileFlow
        ZStack {
            AppBackground(palette: palette).ignoresSafeArea()
            if !flow.profilePickerOwnsAuthorization,
               flow.pendingLockedProfile != nil || flow.pendingParentalSwitch != nil
                || appState.plexHomeUsers.pendingPlexPINRequest != nil {
                ProfileAccessGateView(appState: appState, onCancel: flow.cancelForegroundProfileSelection)
            } else {
                ProfileSelectionView(appState: appState, canCancel: false)
            }
        }
        .accessibilityIdentifier("profile.foregroundGate")
        .onChange(of: flow.canFinishForegroundUnlock, initial: true) { _, ready in
            if ready {
                flow.finishForegroundUnlockIfReady()
                if !flow.isForegroundLocked {
                    onUnlock()
                }
            }
        }
    }
}

struct ProfileAccessGateView: View {
    let appState: AppState
    private let selectedProfile: Profile?
    private let onCancel: (() -> Void)?

    @Environment(\.themePalette) private var palette
    @Environment(\.pinProfileTransition) private var profileTransition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expectsTwoPINs: Bool
    @State private var retainedStep: Step?

    private enum Step: Equatable {
        case parental(Profile)
        case profile(Profile)
        case plex(PlexHomeUsersModel.PlexPINRequest)
    }

    private static func pendingStep(_ app: AppState) -> Step? {
        if let profile = app.profileFlow.pendingParentalSwitch { return .parental(profile) }
        if let profile = app.profileFlow.pendingLockedProfile { return .profile(profile) }
        return app.plexHomeUsers.pendingPlexPINRequest.map(Step.plex)
    }

    private var displayedStep: Step? {
        let pending = Self.pendingStep(appState)
        guard profileTransition != nil else { return pending }
        if profileTransition?.isSource == false { return retainedStep }
        if case .profile = retainedStep, case .plex = pending,
           appState.plexHomeUsers.plexPINEntryAvailability == .checking {
            return retainedStep
        }
        return pending ?? retainedStep
    }

    init(appState: AppState, selectedProfile: Profile? = nil, onCancel: (() -> Void)? = nil) {
        self.appState = appState
        self.selectedProfile = selectedProfile
        self.onCancel = onCancel
        _retainedStep = State(initialValue: Self.pendingStep(appState))
        let profile = selectedProfile ?? appState.profileFlow.pendingLockedProfile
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
            case let .parental(target):
                ParentalPINView(
                    destination: target,
                    errorMessage: appState.profileFlow.parentalPINError,
                    onSubmit: { appState.profileFlow.submitParentalPIN($0) },
                    onCancel: { (onCancel ?? appState.profileFlow.cancelParentalSwitch)() }
                )
                .id("parental-pin")
                .transition(profileTransition == nil ? .opacity : .identity)
            case let .profile(profile):
                ProfileLockPINView(
                    profile: profile,
                    errorMessage: appState.profileFlow.profileLockError,
                    isSyncEnabled: SyncSetupFeatureFlag().isEnabled,
                    sequenceStep: expectsTwoPINs
                        ? .init(current: 1, total: 2)
                        : nil,
                    isSubmitting: appState.profileFlow.pendingLockedProfile == nil,
                    onSubmit: { await appState.profileFlow.submitProfileLockPIN($0) },
                    onCancel: { (onCancel ?? appState.profileFlow.cancelProfileLockPrompt)() }
                )
                .id("profile-pin")
                .transition(profileTransition == nil ? .opacity : .identity)
            case let .plex(request):
                PlexPINEntryView(
                    appState: appState,
                    userName: request.homeUserName,
                    avatarURLString: request.homeUserAvatarURL,
                    selectedProfile: selectedProfile,
                    sequenceStep: expectsTwoPINs
                        ? .init(current: 2, total: 2)
                        : nil,
                    dismissOnSuccess: false,
                    onSubmit: { appState.plexHomeUsers.submitPlexPIN($0) },
                    onCancel: { (onCancel ?? appState.plexHomeUsers.cancelPlexPIN)() }
                )
                .id("plex-pin")
                .transition(profileTransition == nil ? .opacity : .identity)
            case nil:
                EmptyView()
            }
        }
        .disabled(Self.pendingStep(appState) == nil)
        .onChange(of: displayedStep, initial: true) { _, step in
            if let step { retainedStep = step }
        }
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.2),
            value: profileTransition != nil ? nil : appState.profileFlow.pendingLockedProfile?.id
        )
    }
}

private struct RootDisplaySettleObserver: ViewModifier {
    let onSettle: () -> Void

    func body(content: Content) -> some View {
        #if os(tvOS)
        content.onReceive(
            NotificationCenter.default.publisher(for: .AVDisplayManagerModeSwitchEnd)
        ) { _ in
            onSettle()
        }
        #else
        content
        #endif
    }
}

/// tvOS ignores numberPad and presents the full QWERTY keyboard for a SecureField.
struct PlexPINEntryView: View {
    let appState: AppState
    let userName: String
    let avatarURLString: String?
    var selectedProfile: Profile? = nil
    var sequenceStep: PINSequenceStep? = nil
    var dismissOnSuccess: Bool = true
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.pinProfileTransition) private var profileTransition

    var body: some View {
        let pendingRequest = appState.plexHomeUsers.pendingPlexPINRequest
        ZStack {
            if appState.plexHomeUsers.plexPINEntryAvailability == .unavailable {
                PlexAccountRecoveryView(
                    name: userName,
                    message: appState.plexHomeUsers.plexPINError ?? ProfileLockCopy.plexSwitchFailed,
                    signIn: appState.plexHomeUsers.plexReauthentication,
                    onSignIn: { appState.plexHomeUsers.beginPlexReauthentication() },
                    onRetry: { appState.plexHomeUsers.retryPlexPINRequirement() },
                    onCancel: onCancel,
                    onCancelSignIn: { appState.plexHomeUsers.cancelPlexReauthentication() }
                )
            } else {
                PINEntryScaffold(
                    title: "Enter your Plex PIN",
                    name: Text(verbatim: selectedProfile?.name ?? userName),
                    showsLock: true,
                    errorMessage: appState.plexHomeUsers.plexPINError,
                    isSubmitting: appState.plexHomeUsers.isSubmittingPlexPIN,
                    availability: pendingRequest == nil
                        ? .checking : appState.plexHomeUsers.plexPINEntryAvailability,
                    onRetry: {
                        guard let pendingRequest, appState.plexHomeUsers.pendingPlexPINRequest == pendingRequest
                        else { return }
                        appState.plexHomeUsers.retryPlexPINRequirement()
                    },
                    sequenceStep: sequenceStep,
                    onSubmit: { pin in
                        guard appState.plexHomeUsers.pendingPlexPINRequest == pendingRequest,
                            appState.plexHomeUsers.plexPINEntryAvailability == .available
                        else { return }
                        PlozzLog.auth.debug("PIN auto-submit at 4 digits")
                        onSubmit(pin)
                    },
                    onCancel: {
                        guard let pendingRequest, appState.plexHomeUsers.pendingPlexPINRequest == pendingRequest
                        else { return }
                        onCancel()
                    }
                ) {
                    if let selectedProfile {
                        ProfileAvatarView(
                            profile: selectedProfile,
                            size: profileTransition?.avatarSize ?? PINLayout.badgeSize
                        )
                    } else {
                        PINBadge {
                            if let url = avatarURLString.flatMap(URL.init(string:)) {
                                FallbackAsyncImage(urls: [url], variant: .musicThumbnail) { PlexPINFallbackGlyph() }
                            } else {
                                PlexPINFallbackGlyph()
                            }
                        }
                        .frame(width: PINLayout.badgeSize, height: PINLayout.badgeSize)
                    }
                }
                .id([pendingRequest?.id, pendingRequest?.accountID, pendingRequest?.homeUserID])
            }
        }
        .onChange(of: pendingRequest?.id) { _, newValue in
            if newValue == nil, dismissOnSuccess {
                PlozzLog.auth.debug("pendingPlexPINRequest cleared — calling dismiss()")
                dismiss()
            }
        }
    }
}

private struct PlexPINFallbackGlyph: View {
    var body: some View {
        Image(systemName: "person.fill")
            .font(.system(size: PINLayout.badgeSize * 0.5))
            .plozzForeground(.secondary)
    }
}

private struct LaunchView: View {
    var onIntroCompleted: (() -> Void)? = nil

    var body: some View {
        VStack {
            PlozzStartupLogo(onIntroCompleted: onIntroCompleted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Loading"))
        .accessibilityIdentifier("startup-logo")
    }
}

private struct FailureView: View {
    let message: LocalizedStringResource
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 72))
                .foregroundStyle(.yellow)
            Text(message)
                .font(.title2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 800)
            Button("Try Again", action: onRetry)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#endif

private struct ScenePhaseEffects: View {
    let onPhaseChange: (ScenePhase) -> Void
    let onBackgroundWorkAllowed: (Bool) -> Void
    let onBecameActive: () -> Void

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .task(id: scenePhase) {
                onBackgroundWorkAllowed(scenePhase == .active)
            }
            .onChange(of: scenePhase, initial: true) { oldPhase, newPhase in
                onPhaseChange(newPhase)
                if oldPhase != newPhase, newPhase == .active { onBecameActive() }
            }
    }
}

private struct ColorSchemeMirror: View {
    let onChange: (ColorScheme) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .task(id: colorScheme) { onChange(colorScheme) }
    }
}

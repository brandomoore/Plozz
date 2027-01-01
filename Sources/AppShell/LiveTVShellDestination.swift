#if os(tvOS)
import CoreModels
import CoreUI
import CoreSecureStore
import AppRuntime
import EnginePlozzigen
import FeatureLiveTV
import FeatureLiveTVCore
import FeaturePlayback
import SwiftUI

struct RetainedLiveTVDestination<Content: View>: View {
    static var preloadDelay: Duration { .seconds(2) }
    let isActive: Bool
    let preloads: Bool
    private let waitForPreload: @MainActor () async throws -> Void
    private let content: () -> Content
    @State private var hasAppeared = false

    init(
        isActive: Bool, preloads: Bool = false, waitForPreload: @escaping @MainActor () async throws -> Void = {},
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.isActive = isActive
        self.preloads = preloads
        self.waitForPreload = waitForPreload
        self.content = content
    }

    var body: some View {
        ZStack {
            if LiveTVCatalogActivation.mountsDestination(isActive: isActive, hasAppeared: hasAppeared) {
                content()
                    .onAppear { hasAppeared = true }
            }
        }
        .task(id: preloads && !isActive && !hasAppeared) {
            guard !isActive, LiveTVCatalogActivation.shouldPreload(preloads: preloads, hasAppeared: hasAppeared) else { return }
            do {
                try await Task.sleep(for: Self.preloadDelay)
                try await waitForPreload()
            } catch is CancellationError { return }
            catch { assertionFailure("Unexpected preload scheduling error: \(error)"); return }
            if !Task.isCancelled { hasAppeared = true }
        }
    }
}

struct LiveTVShellDestination: View {
    let isActive: Bool
    let profileID: String
    let preloadsCatalog: Bool
    let usesNativeNavigation: Bool
    let onExpandedChange: (Bool) -> Void

    @Environment(ProfilesModel.self) private var profiles
    @Environment(PlaybackSettingsModel.self) private var playbackSettings: PlaybackSettingsModel?
    @Environment(NightShiftSettingsModel.self) private var circadian: NightShiftSettingsModel?
    @Environment(LiveTVGuidePreparationModel.self) private var guidePreparation: LiveTVGuidePreparationModel?
    @Environment(LiveTVAlternateAddressesModel.self) private var liveTVAlternateAddresses: LiveTVAlternateAddressesModel?
    @Environment(LiveTVExtraGuidesModel.self) private var extraGuides: LiveTVExtraGuidesModel?
    @Environment(NavigationStyleSettingsModel.self) private var navigationStyle: NavigationStyleSettingsModel?
    @Environment(GlassPerformanceModel.self) private var glassPerformance: GlassPerformanceModel?
    @Environment(DisplayVeilModel.self) private var displayVeil: DisplayVeilModel?
    @Environment(\.managedProviderSetupRouter) private var providerSetupRouter
    @Environment(\.profileSourceDestination) private var profileSourceDestination
    @Environment(\.profileSourceGuideStore) private var profileSourceGuideStore
    @State private var hidesNavigation = false
    @State private var liveOutputGroup = LiveChannelOutputGroup()
    private let preferencesStore: LiveTVPreferencesStore
    private let viewSettingsStore: LiveTVViewSettingsStore
    private let sourceStore: any LiveTVSourcesStoring
    private let preferencesNamespace: String?
    private let accountsProviders: AccountsProvidersModel?
    private let authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)?
    private let connectServer: (() -> Void)?
    private let didConfigurePlaylist: () -> Void
    private let completeLibraryChannelPlayback: @MainActor @Sendable (MediaItem, UUID) throws -> Void
    private let isProfileAuthorized: @MainActor () -> Bool
    private let onOpenTitle: ((MediaItem) -> Void)?

    init(
        isActive: Bool,
        preloadsCatalog: Bool = false,
        profileID: String,
        preferencesNamespace: String?,
        accountsProviders: AccountsProvidersModel? = nil,
        authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)? = nil,
        connectServer: (() -> Void)? = nil,
        didConfigurePlaylist: @escaping () -> Void = {},
        completeLibraryChannelPlayback: @escaping @MainActor @Sendable (MediaItem, UUID) throws -> Void,
        isProfileAuthorized: @escaping @MainActor () -> Bool,
        usesNativeNavigation: Bool = false,
        onExpandedChange: @escaping (Bool) -> Void = { _ in },
        onOpenTitle: ((MediaItem) -> Void)? = nil
    ) {
        self.isActive = isActive
        self.preloadsCatalog = preloadsCatalog
        self.profileID = profileID
        self.usesNativeNavigation = usesNativeNavigation
        self.onExpandedChange = onExpandedChange
        self.preferencesStore = LiveTVPreferencesStore(namespace: preferencesNamespace)
        self.viewSettingsStore = LiveTVViewSettingsStore(namespace: preferencesNamespace)
        self.sourceStore = LiveTVSourceStorage.approvalAwareStore(
            profileID: profileID, namespace: preferencesNamespace
        )
        self.preferencesNamespace = preferencesNamespace
        self.accountsProviders = accountsProviders
        self.authenticatedHTTPResolver = authenticatedHTTPResolver
        self.connectServer = connectServer
        self.didConfigurePlaylist = didConfigurePlaylist
        self.completeLibraryChannelPlayback = completeLibraryChannelPlayback
        self.isProfileAuthorized = isProfileAuthorized
        self.onOpenTitle = onOpenTitle
    }

    var body: some View {
        RetainedFullscreenWorkspace {
            navigationContent
                .environment(profiles)
                .environment(playbackSettings)
                .environment(circadian)
                .environment(guidePreparation)
                .environment(liveTVAlternateAddresses)
                .environment(extraGuides)
                .environment(navigationStyle)
                .environment(glassPerformance)
                .environment(displayVeil)
                .environment(\.managedProviderSetupRouter, providerSetupRouter)
                .environment(\.profileSourceDestination, profileSourceDestination)
                .environment(\.profileSourceGuideStore, profileSourceGuideStore)
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var navigationContent: some View {
        if usesNativeNavigation {
            LiveTVNavigationContainer {
                liveTVContent
            }
        } else {
            liveTVContent
        }
    }

    private var liveTVContent: some View {
        LiveTVCatalogStorageView(
            load: { try LiveTVCatalogStorage.cache(profileID: profileID) },
            loading: isActive ? AnyView(LiveTVLoadingSkeleton()) : AnyView(Color.clear)
        ) { cache in
            LiveTVLibraryRuntimeView(profileID: profileID, profiles: profiles, accounts: accountsProviders) { library in
                liveTVContent(cache: cache, library: library)
            }
        }
        .id(profileID)
    }

    private func liveTVContent(cache: LiveTVIndexedCache, library: LiveTVLibraryRuntime) -> some View {
        LiveTVView(
            isActive: isActive,
            preloadsCatalog: preloadsCatalog,
            usesNativeFullscreen: usesNativeNavigation,
            preferencesStore: preferencesStore,
            viewSettingsStore: viewSettingsStore,
            sourceStore: sourceStore,
            serverProviderResolver: accountsProviders?.liveTVProviderResolver(),
            authenticatedHTTPResolver: authenticatedHTTPResolver,
            isProfileAuthorized: { [profiles, profileID, preferencesNamespace, isProfileAuthorized] in
                isProfileAuthorized()
                    && profiles.activeProfileID == profileID && profiles.activeNamespace == preferencesNamespace
            },
            serverChoices: accountsProviders?.liveTVServerChoices ?? [],
            serverAuthorizationID: accountsProviders?.liveTVAuthorizationID ?? "",
            connectServer: connectServer,
            didConfigurePlaylist: didConfigurePlaylist,
            onExpandedChange: updateExpandedState,
            catalogCache: cache,
            lastSeenStore: LiveTVLastSeenStore(
                profileID: profileID, secureStore: LiveTVSourceStorage.catalogSecrets()
            ),
            sourceLoader: LiveTVCatalogStorage.loader(profileID: profileID, namespace: preferencesNamespace),
            profileID: profileID,
            preferencesNamespace: preferencesNamespace,
            allowsManagingChannels: !profiles.activeProfile.isKids,
            libraryService: library.service,
            libraryHistory: library.history,
            libraryIssue: library.issue,
            automaticChannels: library.automaticChannelsPresentation,
            reloadLibrary: library.retry,
            prepareLibraryChannels: library.prepareForEditing,
            libraryIsAuthorized: { [weak library] in library?.authorizationID != nil },
            sourceApprovalContext: { [profiles] in LiveTVSourceApprovalContext(profiles: profiles) },
            adultAccess: { [profiles] in LiveTVAdultAccess(profiles: profiles) },
            homeModel: HomeLiveTVRuntime.model(profileID: profileID),
            homeAuthorizationID: HomeLiveTVRuntime.authorizationID(profileID: profileID, accounts: accountsProviders),
            onOpenTitle: onOpenTitle
        ) { playback in
            LiveChannelPlayerView(
                channelID: playback.channel.id,
                title: playback.channel.name,
                input: playback.input,
                logoURL: playback.channel.displayedLogoURL,
                plozzChannelMood: playback.channel.plozzChannelMood,
                makeEngine: {
                    library.makeEngine(
                        engine: try PlozzigenVideoEngine(
                            authenticatedHTTPResolver: playback.authenticatedHTTPResolver,
                            liveBufferPreference: { LivePlaybackBufferStore().load() },
                            liveAdaptiveCushion: { [liveOutputGroup, paneID = playback.paneID] in
                                liveOutputGroup.adaptiveCushionSeconds(for: paneID)
                            },
                            videoUpscalingPreference: { [preferencesNamespace] in
                                PlaybackSettingsStore(namespace: preferencesNamespace).load().videoUpscaling
                            },
                            playbackPreferences: PlaybackPreferencesStore(namespace: preferencesNamespace)
                        ),
                        onCompleted: completeLibraryChannelPlayback
                    )
                },
                onPreviousChannel: playback.previousChannel,
                onNextChannel: playback.nextChannel,
                isFavorite: playback.isFavorite,
                canToggleFavorite: playback.canToggleFavorite,
                onToggleFavorite: playback.onToggleFavorite,
                isExpanded: playback.isExpanded,
                usesNativeFullscreen: usesNativeNavigation && !playback.isMultiview,
                isActive: playback.isPlaybackActive,
                onReturnToGuide: playback.returnToGuide,
                playPauseRequest: playback.playPauseRequest,
                onPlaybackStarted: playback.playbackStarted,
                reportingID: playback.reportingID,
                onPlaybackUpdate: playback.playbackUpdate,
                onPlaybackFailed: playback.playbackFailed,
                onVideoAspectRatioChange: playback.videoAspectRatioChanged,
                onPresentedFrameChange: playback.presentedFrameChanged,
                onMeasuredResolution: { sampledChannelID, height in
                    guard sampledChannelID == playback.channel.id else { return }
                    let key = playback.channel.qualityKey
                    LiveChannelMeasuredQualityStore.shared.record(height: height, sourceID: key.sourceID, channelID: sampledChannelID)
                },
                onMultiview: playback.canOpenMultiview ? playback.openMultiview : nil,
                outputGroup: liveOutputGroup,
                outputID: playback.paneID,
                isAudible: playback.isAudible,
                countsAsWatching: playback.countsAsWatching,
                isMultiview: playback.isMultiview,
                bufferAdaptation: playback.isMultiview ? nil : playback.channel.bufferAdaptationScope(namespace: preferencesNamespace),
                trackPreferences: library.trackPreferences,
                displayTransitionSettings: {
                    PlaybackSettingsStore(namespace: preferencesNamespace).load()
                },
                isAuthorized: playback.isAuthorized,
                onStopPlayback: playback.stopPlayback,
                onOpenLibraryItem: playback.openLibraryItem,
                program: playback.program,
                earlierPrograms: playback.earlierPrograms,
                loadOnNow: playback.onNow,
                onTuneChannel: playback.tuneChannel,
                guideOverlay: playback.guideOverlay
            )
            .background(
                TVProfilePlaybackPresence(isActive: isActive && playback.isAuthorized)
                    .frame(width: 0, height: 0)
            )
        }
        .id(profileID)
        .onChange(of: isActive, initial: true) { _, active in
            if !active {
                updateExpandedState(false)
            }
        }
        .onDisappear {
            guard !(isActive && usesNativeNavigation && hidesNavigation) else { return }
            updateExpandedState(false)
        }
    }

    private func updateExpandedState(_ expanded: Bool) {
        hidesNavigation = expanded && isActive
        guard isActive else { return }
        onExpandedChange(expanded)
    }
}

struct LiveTVShellSourcesDestination: View {
    let profileID: String
    let preferencesNamespace: String?
    let accountsProviders: AccountsProvidersModel
    var connectServer: (() -> Void)? = nil
    let didConfigurePlaylist: () -> Void
    var isPresented = true
    var isProfileAuthorized: @MainActor () -> Bool = { true }
    var settingsPreferences: AnyView? = nil
    var sourcePresentation: LiveTVSourcesView.Presentation = .settingsPane
    @Environment(ProfilesModel.self) private var profiles

    var body: some View {
        if sourcePresentation.supportsAccount(in: accountsProviders.liveTVServerChoices) {
            LiveTVCatalogStorageView(load: { try LiveTVCatalogStorage.cache(profileID: profileID) }) { cache in
                if sourcePresentation.isProfileSection {
                    sources(cache: cache, library: nil)
                } else {
                    LiveTVLibraryRuntimeView(profileID: profileID, profiles: profiles, accounts: accountsProviders) { library in
                        sources(cache: cache, library: library)
                    }
                }
            }
            .id(preferencesNamespace)
            .id(profileID)
        }
    }

    private func sources(cache: LiveTVIndexedCache, library: LiveTVLibraryRuntime?) -> some View {
        LiveTVSourcesRuntimeView(
            profileID: profileID, namespace: preferencesNamespace,
            profiles: profiles, accounts: accountsProviders, cache: cache,
            isPresented: isPresented, isProfileAuthorized: isProfileAuthorized
        ) { runtime in
            LiveTVShellSourcesContent(
                runtime: runtime, library: library, accounts: accountsProviders, preferencesNamespace: preferencesNamespace,
                connectServer: connectServer, didConfigurePlaylist: didConfigurePlaylist,
                settingsPreferences: settingsPreferences, sourcePresentation: sourcePresentation
            )
        }
    }
}

struct LiveTVShellSourcesContent: View {
    let runtime: LiveTVSourcesRuntime
    let library: LiveTVLibraryRuntime?
    let accounts: AccountsProvidersModel
    var preferencesNamespace: String? = nil
    let connectServer: (() -> Void)?
    let didConfigurePlaylist: () -> Void
    var settingsPreferences: AnyView? = nil
    var sourcePresentation: LiveTVSourcesView.Presentation = .settingsPane
    @Environment(ProfilesModel.self) private var profiles: ProfilesModel?
    @State private var managesChannels = false
    @State private var scansChannels = false
    @State private var scanOfferSourceID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            LiveTVSourcesView(
                store: runtime.store, catalog: runtime.catalog, presentation: sourcePresentation,
                playlistRecovery: .init(
                    eligible: accounts.recoverablePlaylistAccountIDs(referencedBy:),
                    restore: accounts.recoverPlaylistAccount(_:referencedBy:for:)
                ),
                serverChoices: accounts.liveTVServerChoices,
                serverProviderResolver: accounts.liveTVProviderResolver(),
                connectServer: connectServer, didConfigurePlaylist: didConfigurePlaylist,
                createChannel: { managesChannels = true },
                scanChannels: { scansChannels = true },
                scanCoordinator: runtime.scanBinding.coordinator,
                didImportPlaylist: { scanOfferSourceID = $0 },
                settingsPreferences: settingsPreferences.map { preferences in
                    AnyView(Group {
                        if sourcePresentation == .settingsPane, runtime.isPresentationCurrent {
                            LiveTVLineupSettingsLink(namespace: preferencesNamespace, adultAccess: { [profiles, runtime, preferencesNamespace] in
                                guard let profiles, runtime.isPresentationCurrent,
                                      profiles.activeNamespace == preferencesNamespace else { return nil }
                                return LiveTVAdultAccess(profiles: profiles)
                            })
                        }
                        preferences
                    })
                },
                automaticChannels: library?.automaticChannelsPresentation,
                customChannelCount: library?.service.visibleDefinitions.filter { !$0.isAutomatic }.count ?? 0
            )
            if let scanOfferSourceID, runtime.isPresentationCurrent {
                LiveTVScanImportOffer(
                    coordinator: runtime.scanBinding.coordinator, sourceID: scanOfferSourceID,
                    skip: { self.scanOfferSourceID = nil }
                )
            }
        }
        .settingsPageDestination(isPresented: $managesChannels) {
            if let library { LiveTVShellLibraryChannelsDestination(runtime: runtime, library: library) }
        }
        .settingsPageDestination(isPresented: $scansChannels) {
            LiveTVSourcesScanView(runtime: runtime) {
                LiveTVScanSourcesView(
                    coordinator: runtime.scanBinding.coordinator,
                    sourceNames: LiveTVScanSourcesView.sourceNames(for: runtime.catalog.imports.configuration),
                    filterOptions: runtime.catalog.catalog.scanFilterOptions(),
                    isLoadingCatalog: runtime.catalog.isLoading
                )
            }
        }
        .onChange(of: runtime.authorityID) { _, _ in
            managesChannels = false
            scansChannels = false
            scanOfferSourceID = nil
        }
    }
}

private struct LiveTVShellLibraryChannelsDestination: View {
    let runtime: LiveTVSourcesRuntime
    let library: LiveTVLibraryRuntime

    var body: some View {
        if runtime.isPresentationCurrent {
            LibraryChannelManagementView(
                service: library.service, history: library.history, prepareLibraries: library.prepareForEditing,
                automaticChannels: library.automaticChannelsPresentation)
        } else {
            ContentUnavailableView(
                "Profile access changed", systemImage: "lock",
                description: Text("Reopen Sources to continue."))
        }
    }
}

private extension LiveTVLibraryRuntime {
    var automaticChannelsPresentation: LiveTVAutomaticChannelsState {
        LiveTVAutomaticChannelsState(
            enabled: automaticChannelsEnabled,
            isWorking: isPreparingAutomaticChannels,
            issue: automaticChannelsIssue,
            channelCount: automaticChannelCount,
            skippedItemCount: automaticSkippedItemCount,
            setEnabled: setAutomaticChannelsEnabled,
            retry: retry,
            unavailableSources: automaticUnavailableSources,
            preparation: automaticPreparation
        )
    }
}
#endif

#if os(iOS)
import CoreModels
import CoreSecureStore
import CoreUI
import AppRuntime
import EnginePlozzigen
import FeatureLiveTV
import FeatureLiveTVCore
import FeaturePlayback
import SwiftUI

struct PlozziOSLiveTVDestination: View {
    let isActive: Bool
    let profileID: String
    private let playbackOrientation: PlaybackOrientation

    @Environment(ProfilesModel.self) private var profiles
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.mediaItemNavigator) private var navigateToItem
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @State private var isExpanded = false
    @State private var liveOutputGroup = LiveChannelOutputGroup()
    @State private var network: LiveTVMobileNetworkController
    @State private var externalSessions: [UUID: UUID] = [:]
    @State private var sessionProfileScope: ProfileScope
    private let preferencesNamespace: String?
    private let preferencesStore: LiveTVPreferencesStore
    private let viewSettingsStore: LiveTVViewSettingsStore
    private let sourceStore: any LiveTVSourcesStoring
    private let importModel: LiveTVImportModel?
    private let accountsProviders: AccountsProvidersModel?
    private let authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)?
    private let connectServer: (() -> Void)?
    private let onShowSettings: () -> Void
    private let didConfigurePlaylist: () -> Void
    private let completeLibraryChannelPlayback: @MainActor @Sendable (MediaItem, UUID) throws -> Void
    private let isProfileAuthorized: @MainActor () -> Bool
    private let restoreDestination: @MainActor () async -> Bool

    init(
        isActive: Bool,
        profileID: String,
        preferencesNamespace: String?,
        playbackOrientation: PlaybackOrientation,
        importModel: LiveTVImportModel? = nil,
        accountsProviders: AccountsProvidersModel? = nil,
        authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)? = nil,
        connectServer: (() -> Void)? = nil,
        onShowSettings: @escaping () -> Void,
        didConfigurePlaylist: @escaping () -> Void = {},
        completeLibraryChannelPlayback: @escaping @MainActor @Sendable (MediaItem, UUID) throws -> Void,
        isProfileAuthorized: @escaping @MainActor () -> Bool,
        restoreDestination: @escaping @MainActor () async -> Bool = { false }
    ) {
        self.isActive = isActive
        self.profileID = profileID
        self.preferencesNamespace = preferencesNamespace
        self.playbackOrientation = playbackOrientation
        self.importModel = importModel
        self._sessionProfileScope = State(initialValue: ProfileScope(id: profileID, namespace: preferencesNamespace))
        self.preferencesStore = LiveTVPreferencesStore(namespace: preferencesNamespace)
        self.viewSettingsStore = LiveTVViewSettingsStore(namespace: preferencesNamespace)
        self._network = State(initialValue: LiveTVMobileNetworkController(
            store: LiveTVViewSettingsStore(namespace: preferencesNamespace)
        ))
        self.sourceStore = LiveTVSourceStorage.approvalAwareStore(
            profileID: profileID, namespace: preferencesNamespace
        )
        self.accountsProviders = accountsProviders
        self.authenticatedHTTPResolver = authenticatedHTTPResolver
        self.connectServer = connectServer
        self.onShowSettings = onShowSettings
        self.didConfigurePlaylist = didConfigurePlaylist
        self.completeLibraryChannelPlayback = completeLibraryChannelPlayback
        self.isProfileAuthorized = isProfileAuthorized
        self.restoreDestination = restoreDestination
    }

    static func sourceApprovalContext(profiles: ProfilesModel, profileID: String) -> LiveTVSourceApprovalContext? {
        // When the roster is unavailable, the display fallback gets a new creation date on
        // each read. It cannot authorize sources or serve as a change token.
        guard profiles.activeProfileID == profileID,
              profiles.profiles.contains(where: { $0.id == profileID }) else { return nil }
        return LiveTVSourceApprovalContext(profiles: profiles)
    }

    private func liveTVContent(cache: LiveTVIndexedCache, runtime: LiveTVLibraryRuntime) -> some View {
        LiveTVView(
            isActive: isActive,
            preloadsCatalog: false,
            catalogStorageAvailable: scenePhase == .active && ApplicationStorageLifecycle.shared.acceptsCatalogLoads,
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
            onExpandedChange: { isExpanded = $0 },
            allowsPlayback: isCurrentProfileScope && network.allowsPlayback,
            playbackUnavailableReason: effectiveNetworkBlock?.playbackMessage,
            restoreDestination: restoreDestination,
            catalogCache: cache,
            lastSeenStore: LiveTVLastSeenStore(
                profileID: profileID, secureStore: LiveTVSourceStorage.catalogSecrets()
            ),
            sourceLoader: LiveTVCatalogStorage.loader(profileID: profileID, namespace: preferencesNamespace),
            importModel: importModel,
            profileID: profileID,
            preferencesNamespace: runtime.preferencesNamespace,
            libraryService: runtime.service,
            libraryHistory: runtime.history,
            libraryIssue: runtime.issue,
            automaticChannels: runtime.automaticChannelsPresentation,
            reloadLibrary: runtime.retry,
            prepareLibraryChannels: runtime.prepareForEditing,
            libraryIsAuthorized: { [weak runtime] in runtime?.authorizationID != nil },
            sourceApprovalContext: { [profiles, profileID] in
                Self.sourceApprovalContext(profiles: profiles, profileID: profileID)
            },
            adultAccess: { [profiles] in LiveTVAdultAccess(profiles: profiles) },
            homeModel: HomeLiveTVRuntime.model(profileID: profileID),
            homeAuthorizationID: HomeLiveTVRuntime.authorizationID(profileID: profileID, accounts: accountsProviders),
            onOpenTitle: navigateToItem.map { navigator in { navigator($0) } },
            onShowSettings: onShowSettings
        ) { playback in
            LiveChannelPlayerView(
                channelID: playback.channel.id,
                title: playback.channel.name,
                input: playback.input,
                logoURL: playback.channel.displayedLogoURL ?? playback.channel.logoURL,
                plozzChannelMood: playback.channel.plozzChannelMood,
                makeEngine: {
                    runtime.makeEngine(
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
                        onCompleted: { [profiles, profileID, preferencesNamespace,
                                        completeLibraryChannelPlayback, weak runtime] item, token in
                            try Task.checkCancellation()
                            guard profiles.activeProfileID == profileID,
                                  profiles.activeNamespace == preferencesNamespace,
                                  let runtime, runtime.profileID == profileID,
                                  runtime.preferencesNamespace == preferencesNamespace,
                                  runtime.authorizationID != nil,
                                  runtime.history.authorizationID == token else {
                                throw LibraryChannelError.authorizationChanged
                            }
                            try completeLibraryChannelPlayback(item, token)
                        }
                    )
                },
                onPreviousChannel: playback.previousChannel,
                onNextChannel: playback.nextChannel,
                isFavorite: playback.isFavorite,
                canToggleFavorite: playback.canToggleFavorite,
                onToggleFavorite: playback.onToggleFavorite,
                isExpanded: playback.isExpanded,
                isPreviewVisible: playback.isPreviewVisible,
                onExpandPreview: playback.expandPreview,
                previewReflectionHeight: playback.previewReflectionHeight,
                previewTopReflectionHeight: playback.previewTopReflectionHeight,
                previewLeadingReflectionWidth: playback.previewLeadingReflectionWidth,
                previewTrailingReflectionWidth: playback.previewTrailingReflectionWidth,
                isActive: playback.isPlaybackActive,
                onReturnToGuide: playback.returnToGuide,
                playPauseRequest: playback.playPauseRequest,
                onPlaybackStarted: playback.playbackStarted,
                reportingID: playback.reportingID,
                onPlaybackUpdate: playback.playbackUpdate,
                onPlaybackFailed: playback.playbackFailed,
                onVideoAspectRatioChange: playback.videoAspectRatioChanged,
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
                trackPreferences: runtime.trackPreferences,
                displayTransitionSettings: {
                    PlaybackSettingsStore(namespace: preferencesNamespace).load()
                },
                touchSkipIntervals: {
                    let settings = PlaybackSettingsStore(namespace: preferencesNamespace).load()
                    return (settings.skipBackwardInterval, settings.skipForwardInterval)
                },
                touchLevelsEnabled: {
                    PlaybackSettingsStore(namespace: preferencesNamespace).load().volumeBrightnessGestures
                },
                networkBlock: effectiveNetworkBlock,
                isAuthorized: playback.isAuthorized && isCurrentProfileScope,
                presentationControls: { AnyView(PlozziOSLivePresentationControls(context: $0)) },
                onExternalContinuationChanged: { continuing in
                    if continuing {
                        guard isCurrentProfileScope else {
                            playback.externalContinuationChanged(false)
                            return
                        }
                        externalSessions[playback.paneID] = playback.reportingID
                    } else if externalSessions[playback.paneID] == playback.reportingID {
                        externalSessions.removeValue(forKey: playback.paneID)
                    }
                    playback.externalContinuationChanged(continuing)
                },
                onRestoreUI: {
                    guard isCurrentProfileScope else { return false }
                    let restored = await playback.restorePlayer()
                    return restored && isCurrentProfileScope
                },
                onStopPlayback: playback.stopPlayback,
                onOpenLibraryItem: playback.openLibraryItem,
                program: playback.program,
                earlierPrograms: playback.earlierPrograms,
                loadOnNow: playback.onNow,
                onTuneChannel: playback.tuneChannel,
                guideOverlay: playback.guideOverlay
            )
        }
    }

    var body: some View {
        LiveTVCatalogStorageView(
            load: { try LiveTVCatalogStorage.cache(profileID: profileID) },
            loading: AnyView(LiveTVLoadingSkeleton())
        ) { cache in
            LiveTVLibraryRuntimeView(profileID: profileID, profiles: profiles, accounts: accountsProviders) { runtime in
                liveTVContent(cache: cache, runtime: runtime)
            }
        }
        .id(profileScope)
        .plozziOSLivePlayerOrientation(
            isPresented: isExpanded,
            orientation: playbackOrientation,
            isActive: isActive && isCurrentProfileScope
        )
        .toolbar(isExpanded ? .hidden : .visible, for: .tabBar)
        .toolbar {
            if usesVerticalToolbar && !isExpanded {
                PlozziOSSettingsToolbarItem(action: onShowSettings)
            }
        }
        .onAppear {
            network.start()
        }
        .onDisappear {
            if externalSessions.isEmpty { network.stop() }
        }
        .onChange(of: activeProfileScope) { _, currentScope in
            if currentScope != profileScope {
                network.stop()
                externalSessions.removeAll()
            }
        }
        .onChange(of: profileScope) { _, currentScope in
            network.stop()
            externalSessions.removeAll()
            network = LiveTVMobileNetworkController(store: viewSettingsStore)
            sessionProfileScope = currentScope
            network.start()
        }
        .onChange(of: isActive, initial: true) { _, active in
            if !active {
                isExpanded = false
            }
        }
    }

    private var effectiveNetworkBlock: LiveTVNetworkBlock? {
        isCurrentProfileScope ? network.block : .checkingConnection
    }

    private var isCurrentProfileScope: Bool {
        sessionProfileScope == profileScope && activeProfileScope == profileScope
    }

    private var profileScope: ProfileScope { ProfileScope(id: profileID, namespace: preferencesNamespace) }
    private var activeProfileScope: ProfileScope {
        ProfileScope(id: profiles.activeProfileID, namespace: profiles.activeNamespace)
    }

    private struct ProfileScope: Hashable {
        let id: String
        let namespace: String?
    }
}

struct PlozziOSLiveTVSourcesDestination: View {
    let profileID: String
    let preferencesNamespace: String?
    let accountsProviders: AccountsProvidersModel
    let profiles: ProfilesModel
    var connectServer: (() -> Void)? = nil
    let didConfigurePlaylist: () -> Void
    var isPresented = true
    var isProfileAuthorized: @MainActor () -> Bool = { true }
    var settingsPreferences: AnyView? = nil
    var sourcePresentation: LiveTVSourcesView.Presentation = .settingsPane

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
            .environment(profiles)
            .id(profileID)
            .id(preferencesNamespace)
        }
    }

    private func sources(cache: LiveTVIndexedCache, library: LiveTVLibraryRuntime?) -> some View {
        LiveTVSourcesRuntimeView(
            profileID: profileID, namespace: preferencesNamespace,
            profiles: profiles, accounts: accountsProviders, cache: cache,
            isPresented: isPresented, isProfileAuthorized: isProfileAuthorized
        ) { runtime in
            PlozziOSLiveTVSourcesContent(
                runtime: runtime, library: library, accounts: accountsProviders,
                connectServer: connectServer, didConfigurePlaylist: didConfigurePlaylist,
                settingsPreferences: settingsPreferences, sourcePresentation: sourcePresentation
            )
        }
    }
}

private struct PlozziOSLiveTVSourcesContent: View {
    let runtime: LiveTVSourcesRuntime
    let library: LiveTVLibraryRuntime?
    let accounts: AccountsProvidersModel
    let connectServer: (() -> Void)?
    let didConfigurePlaylist: () -> Void
    var settingsPreferences: AnyView? = nil
    var sourcePresentation: LiveTVSourcesView.Presentation = .settingsPane
    @State private var managesChannels = false
    @State private var scansChannels = false
    @State private var scanOfferSourceID: String?

    var body: some View {
        Group {
            if settingsPreferences != nil || sourcePresentation != .settingsPane {
                sourceContent
            } else {
                SettingsPageScroll { sourceContent }
                    .navigationTitle(Text(SettingsCopy.tvSources))
            }
        }
        .navigationDestination(isPresented: $managesChannels) {
            if runtime.isPresentationCurrent, let library {
                LibraryChannelManagementView(
                    service: library.service, history: library.history, prepareLibraries: library.prepareForEditing,
                    automaticChannels: library.automaticChannelsPresentation)
            } else {
                ContentUnavailableView(
                    "Profile access changed", systemImage: "lock",
                    description: Text("Reopen Sources to continue."))
            }
        }
        .navigationDestination(isPresented: $scansChannels) {
            LiveTVSourcesScanView(runtime: runtime) {
                LiveTVScanSourcesView(
                    coordinator: runtime.scanBinding.coordinator,
                    sourceNames: LiveTVScanSourcesView.sourceNames(for: runtime.catalog.imports.configuration)
                )
            }
        }
        .onChange(of: runtime.authorityID) { _, _ in
            managesChannels = false
            scansChannels = false
            scanOfferSourceID = nil
        }
    }

    private var sourceContent: some View {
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
                settingsPreferences: settingsPreferences,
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

#if os(tvOS)
import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI
#if DEBUG && canImport(QuartzCore)
import QuartzCore
#endif

#if DEBUG
#endif

public struct LiveTVPlayback {
    public let paneID: UUID
    public let channel: LiveTVChannel
    public let input: LiveChannelInput
    public let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
    public let previousChannel: () -> Void
    public let nextChannel: () -> Void
    public let isFavorite: Bool
    public let canToggleFavorite: Bool
    public let onToggleFavorite: () -> Void
    public let isExpanded: Bool
    public let isPreviewVisible: Bool
    public let expandPreview: () -> Void
    public let previewReflectionHeight: CGFloat
    public let previewTopReflectionHeight: CGFloat
    public let previewLeadingReflectionWidth: CGFloat
    public let previewTrailingReflectionWidth: CGFloat
    public let returnToGuide: () -> Void
    public let playPauseRequest: Int
    public let playbackStarted: () -> Void
    public let reportingID: UUID
    public let playbackUpdate: @MainActor (LiveTVPlaybackUpdate) -> Void
    public let playbackFailed: @MainActor (LiveChannelFailureReport) -> Void
    public let videoAspectRatioChanged: @MainActor (Double?) -> Void
    public let presentedFrameChanged: @MainActor (Bool) -> Void
    public let isMultiview: Bool
    public let isAudible: Bool
    public let openMultiview: () -> Bool
    public let canOpenMultiview: Bool
    public let isPlaybackActive: Bool
    public let isAuthorized: Bool
    public let countsAsWatching: Bool
    public let externalContinuationChanged: @MainActor (Bool) -> Void
    public let restorePlayer: @MainActor () async -> Bool
    public let stopPlayback: @MainActor () -> Void
    public let openLibraryItem: ((LibraryChannelItem) -> Void)?
    public let program: LiveChannelProgramInfo?
    public let earlierPrograms: [LiveChannelProgramInfo]
    public let onNow: @MainActor () -> [LiveChannelOnNowItem]
    public let tuneChannel: (String) -> Void
    public let guideOverlay: (LiveChannelGuideEmbedding) -> AnyView
}

private struct LiveTVExternalPlayback: Equatable {
    let paneID: UUID
    let preparedID: UUID
}

private struct LiveTVSearchBookmark {
    let category: String?
    var favoriteFilterID: String?
    let row: LiveTVGuideRowID?
    let guideOffset: TimeInterval
    let timeAnchor: Date
    let timelineOffset: CGFloat
}

@MainActor
private final class PrototypeGuideMount: ObservableObject {
    var awaitingFirstRows: Bool
    @Published var loadingDelayElapsed = false

    init(imports: LiveTVImportModel, loadsCatalog: Bool) {
        awaitingFirstRows = loadsCatalog
        if loadsCatalog { imports.prefetchLastSeen() }
    }
}

public struct LiveTVView<PlayerContent: View>: View {
    @StateObject private var guideMount: PrototypeGuideMount
    @State private var model: LiveTVModel
    @State private var preview: LiveTVPreviewController
    @State private var imports: LiveTVImportModel
    @State private var lineup: LiveTVLineupState
    private let allowsManagingChannels: Bool
    @State private var playback: LiveTVPlaybackCoordinator
    @State private var previewActivity: LiveTVPreviewActivity?
    @State private var playbackResolvers: LiveTVPlaybackResolverContext
    @State private var sourceAuthority: LiveTVPlaybackSourceAuthority
    @State private var appliedSourceAuthorizationID: String?
    @State private var multiview: LiveTVMultiviewCoordinator
    @State private var enrollment = LiveTVServerEnrollmentCoordinator()
    @State private var sources: LiveTVSourceManagementModel?
    @State private var sourceApplicationFailed = false
    @State private var reloadRequest = 0
    @State private var hasBeenActive = false
    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV
    @State private var pendingServerRefresh = false
    @State private var sheet: LiveTVSheet?
    @State private var isPortraitCanvas = false
    @State private var needsPreviewChoice = false
    @State private var heroSelection = LiveTVGuideHeroSelection()
    private var selectedChannelID: String? {
        get { heroSelection.channelID }
        nonmutating set { heroSelection.setChannel(newValue) }
    }
    private var selectedRowID: LiveTVGuideRowID? {
        get { heroSelection.rowID }
        nonmutating set { heroSelection.setRow(newValue) }
    }
    private var focusedProgram: LiveTVProgram? {
        get { heroSelection.program }
        nonmutating set { heroSelection.setProgram(newValue) }
    }
    @State private var isSearching = false
    @State private var searchScope: LiveTVSearchScope = .all
    @State private var searchWindowChoice: LiveTVSearchWindow?
    @State private var searchOpenedFromQuickMenu = false
    @State private var searchFocusRequest = 0
    @State private var searchOrigin: LiveTVSearchBookmark?
    @State private var pendingSearchCategory: String?
    @State private var startsWithCategories: Bool
    @State private var topRequest = 0
    @State private var nowRequest = 0
    @State private var channelSequence = LiveTVChannelSequence(channels: [])
    @State private var channelSequenceTask: Task<Void, Never>?
    @State private var channelSequenceBuilder: (@Sendable () -> LiveTVChannelSequence)?
    @State private var channelSequenceRevision = 0
    @State private var controlsActive = false
    @State private var categorySidebarCollapsed = false
    @State private var categorySidebarRevealing = false
    @State private var toolbarControlsBottom: CGFloat?
    @State private var categoryFocusRequest = 0
    @State private var sidebarRestoresCategoryFocus = false
    @State private var sidebarLastFocusedControl: LiveTVBrowseSidebar.Control?
    @State private var guideHasFocus = false
    @State private var heroAcceptsFocus = false
    @State private var toolbarFocusRequest = 0
    @State private var loadedRequest: Int?
    @State private var interruptedRequest: Int?
    @State private var guideOffset: TimeInterval = 0
    @State private var timelineOffset: CGFloat = 0
    @State private var timeAnchor = LiveTVGuideClock.windowStart(for: Date())
    @State private var pendingTuneID: String?
    @State private var pendingReplay: LiveTVProgram?
    @State private var pendingServerConnection = false
    @State private var pendingIPTVConnection = false
    @State private var pendingIPTVPlaylist: LiveTVPlaylistSource?
    @State private var pendingIPTVMode: IPTVCredential.Mode = .playlist
    @Environment(\.managedProviderSetupRouter) private var providerSetupRouter
    @Environment(ProfilesModel.self) private var profiles: ProfilesModel?
    @State private var externalPlayback: LiveTVExternalPlayback?
    @State private var multiviewSelection: LiveTVMultiviewSelection?
    @State private var multiviewEditingInsets: EdgeInsets?
    @State private var multiviewFocusPresented = false
    @State private var multiviewNativeFocusedPaneID: UUID?
    @State private var multiviewFocusMemory = VideoCardFocusMemory()
    @State private var multiviewFocusRequest = 0
    @State private var multiviewBackRequest = 0
    @State private var multiviewRequestedFocusID: UUID?
    @State private var pendingMultiviewFavorite: LiveTVMultiviewFavorite?
    @State private var multiviewFavoriteIssue: LocalizedStringResource?
    @State private var managesLibraryChannels = false
    @State private var libraryGuideIssue: LibraryChannelError?
    @State private var libraryNavigationIssue: LibraryChannelError?
    @State private var pendingLibraryNavigation: LibraryChannelItem?
    @State private var portableIdentityHold: LiveTVPlaybackIdentityHold
    @State private var pendingPortableReload = false
    @State private var scanBinding: LiveTVScanCatalogBinding
    @State private var showsScanSources = false
    @State private var pendingScanOfferSourceID: String?
    @State private var glassPresentation = LiveTVPrototypeGlassPresentation.none
    @State private var filtersPageFocusID: String?
    @State private var quickMenuReturnFocusID: String?
    @State private var smartGuideQuery = ""
    @Namespace private var glassFocusScope
    @State private var glassReturnsFocusToHeading = false
    @State private var smartGuideFrame: CGRect?
    @State private var infoOpenedFromButton = false
    @State private var filterOptionsConfirmsDelete = false
    @Environment(\.resetFocus) private var resetFocus
    @State private var infoProgramID: String?
    @State private var reminderSetupProgram: LiveTVProgram?
    @Environment(\.transientStatusPresenter) private var statusPresenter
    @State private var topRequestMovesFocus = true
    @State private var smartGuideHoldReturn: LiveTVSelectHold.Return?
    @State private var infoPanelControl = LiveTVGlassChannelPanel.LastControl()
    @State private var channelFilterStyle = LiveTVChannelFilterStyle.favouriteFilters
    @State private var guideDensity = LiveTVGuideDensity.dense
    @State private var guideWallpaper: LiveTVGuideWallpaperModel
    @State private var previewStyle = LiveTVPreviewStyle.behindGuide
    @State private var preferredGuideDisplay = LiveTVGuideDisplay.guide
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled
    @Environment(\.plozzNavigationContentInset) private var navigationInset
    @State private var framedPreparationID: UUID?
    @State private var revealedExpandedPlayer = false
    @FocusState private var menuRowFocus: LiveTVMenuRowItem?
    @State private var idleFadeMenuRowReturn: LiveTVMenuRowItem?
    @State private var initialFocusGoesToHeading = false
    @State private var horizontalPlateRequest: PrototypeGuidePlateRequest?
    @Environment(\.plozzPinnedSidebarInteraction) private var pinnedSidebarInteraction
    @State private var ownsPageBackHandler = false
    @State private var guideIdle = LiveTVGuideIdleFadeController()
    @State private var loadedArtworkWriter = LiveTVSyncArtworkWriter()
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControlEnabled
    @Environment(PlaybackSettingsModel.self) private var playbackSettings: PlaybackSettingsModel?
    @Environment(\.plozzTopNavigationContentInsets) private var topNavigationInsets
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorContrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.liveTVGlassLayout) private var glassLayout
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @Environment(\.calendar) private var calendar
    @Environment(\.retainedFullscreenWorkspace) private var workspace
    private let isActive: Bool
    private let preloadsCatalog: Bool
    private let catalogStorageAvailable: Bool
    private let profileID: String
    private let allowsPlayback: Bool
    private let playbackUnavailableReason: LocalizedStringResource?
    private let restoreDestination: @MainActor () async -> Bool
    private let usesNativeFullscreen: Bool
    private let viewSettingsStore: (any LiveTVViewSettingsStoring)?
    private let sourceStore: (any LiveTVSourcesStoring)?
    private let enrollmentSuppression: LiveTVServerEnrollmentSuppressionStore
    private let libraryService: LibraryChannelService?
    private let libraryHistory: LibraryChannelHistorySettings?
    private let libraryIssue: LibraryChannelError?
    private let automaticChannels: LiveTVAutomaticChannelsState?
    private let reloadLibrary: (() -> Void)?
    private let prepareLibraryChannels: (@MainActor () async throws -> Void)?
    private let libraryIsAuthorized: @MainActor @Sendable () -> Bool
    private let didConfigurePlaylist: () -> Void
    private let serverProviderResolver: LiveTVServerProviderResolver
    private let authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)?
    private let serverChoices: [LiveTVServerChoice]
    private let serverAuthorizationID: String
    private let isProfileAuthorized: @MainActor @Sendable () -> Bool
    private let homeModel: HomeLiveTVModel?
    private let homeAuthorizationID: String?
    private let connectServer: (() -> Void)?
    private let onExpandedChange: (Bool) -> Void
    private let onOpenTitle: ((MediaItem) -> Void)?
    private let onShowSettings: (() -> Void)?
    private let player: (LiveTVPlayback) -> PlayerContent

    public init(
        isActive: Bool = true,
        preloadsCatalog: Bool = false,
        catalogStorageAvailable: Bool = true,
        usesNativeFullscreen: Bool = false,
        preferencesStore: (any LiveTVPreferencesStoring)? = nil,
        viewSettingsStore: (any LiveTVViewSettingsStoring)? = nil,
        sourceStore: (any LiveTVSourcesStoring)? = nil,
        serverProviderResolver: LiveTVServerProviderResolver? = nil,
        authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)? = nil,
        isProfileAuthorized: @escaping @MainActor @Sendable () -> Bool = { true },
        serverChoices: [LiveTVServerChoice] = [],
        serverAuthorizationID: String = "",
        connectServer: (() -> Void)? = nil,
        didConfigurePlaylist: @escaping () -> Void = {},
        onExpandedChange: @escaping (Bool) -> Void = { _ in },
        allowsPlayback: Bool = true,
        playbackUnavailableReason: LocalizedStringResource? = nil,
        restoreDestination: @escaping @MainActor () async -> Bool = { false },
        catalogCache: LiveTVIndexedCache? = nil,
        lastSeenStore: (any LiveTVLastSeenStoring)? = nil,
        sourceLoader: (any LiveTVSourceLoading)? = nil,
        importModel: LiveTVImportModel? = nil,
        profileID: String = ProfileStore.defaultProfileID,
        preferencesNamespace: String?,
        allowsManagingChannels: Bool = true,
        libraryService: LibraryChannelService? = nil,
        libraryHistory: LibraryChannelHistorySettings? = nil,
        libraryIssue: LibraryChannelError? = nil,
        automaticChannels: LiveTVAutomaticChannelsState? = nil,
        reloadLibrary: (() -> Void)? = nil,
        prepareLibraryChannels: (@MainActor () async throws -> Void)? = nil,
        libraryIsAuthorized: @escaping @MainActor @Sendable () -> Bool = { true },
        sourceApprovalContext: @escaping @MainActor @Sendable () -> LiveTVSourceApprovalContext? = { nil },
        adultAccess: @escaping @MainActor () -> LiveTVAdultAccess? = { nil },
        homeModel: HomeLiveTVModel? = nil,
        homeAuthorizationID: String? = nil,
        onOpenTitle: ((MediaItem) -> Void)? = nil,
        onShowSettings: (() -> Void)? = nil,
        @ViewBuilder player: @escaping (LiveTVPlayback) -> PlayerContent
    ) {
        self.isActive = isActive
        self.preloadsCatalog = preloadsCatalog
        self.catalogStorageAvailable = catalogStorageAvailable
        self.profileID = profileID
        _portableIdentityHold = State(initialValue: LiveTVPlaybackIdentityHold(profileID: profileID))
        self.allowsPlayback = allowsPlayback
        self.playbackUnavailableReason = playbackUnavailableReason
        self.restoreDestination = restoreDestination
        self.usesNativeFullscreen = usesNativeFullscreen
        self.viewSettingsStore = viewSettingsStore
        let initialViewSettings = viewSettingsStore?.load()
        let startsWithCategories = initialViewSettings?.startsWithCategories ?? LiveTVViewSettings().startsWithCategories
        _startsWithCategories = State(initialValue: startsWithCategories)
        _guideWallpaper = State(initialValue: LiveTVGuideWallpaperModel(
            choice: (initialViewSettings ?? LiveTVViewSettings()).guideWallpaper))
        self.sourceStore = sourceStore
        self.enrollmentSuppression = LiveTVServerEnrollmentSuppressionStore(
            profileID: profileID, namespace: preferencesNamespace
        )
        self.libraryService = libraryService
        self.libraryHistory = libraryHistory
        self.libraryIssue = libraryIssue
        self.automaticChannels = automaticChannels
        self.reloadLibrary = reloadLibrary
        self.prepareLibraryChannels = prepareLibraryChannels
        self.libraryIsAuthorized = libraryIsAuthorized
        let sourceAuthority = LiveTVPlaybackSourceAuthority(
            profileID: profileID,
            approvals: LiveTVSourceApprovalStore(profileID: profileID, namespace: preferencesNamespace),
            sourceStore: sourceStore, context: sourceApprovalContext
        )
        _sourceAuthority = State(initialValue: sourceAuthority)
        let resolver: LiveTVServerProviderResolver = serverProviderResolver ?? { _ in nil }
        self.serverProviderResolver = resolver
        self.authenticatedHTTPResolver = authenticatedHTTPResolver
        let resolverContext = LiveTVPlaybackResolverContext(
            serverProviderResolver: resolver, authenticatedHTTPResolver: authenticatedHTTPResolver
        )
        _playbackResolvers = State(initialValue: resolverContext)
        let currentResolver: LiveTVServerProviderResolver = { resolverContext.provider(for: $0) }
        self.isProfileAuthorized = isProfileAuthorized
        self.homeModel = homeModel
        self.homeAuthorizationID = homeAuthorizationID
        self.serverChoices = serverChoices
        self.serverAuthorizationID = serverAuthorizationID
        self.connectServer = connectServer
        self.didConfigurePlaylist = didConfigurePlaylist
        let sources = sourceStore.map {
            LiveTVSourceManagementModel(store: $0, canMutate: { false })
        }
        _sources = State(initialValue: sources)
        let imports = importModel ?? LiveTVImportModel(
            configuration: .empty, loader: sourceLoader ?? LiveTVSourceLoader(),
            serverProviderResolver: currentResolver, cache: catalogCache, lastSeen: lastSeenStore
        )
        _imports = State(initialValue: imports)
        _guideMount = StateObject(wrappedValue: PrototypeGuideMount(
            imports: imports, loadsCatalog: (isActive || preloadsCatalog) && isProfileAuthorized()
        ))
        let lineup = LiveTVLineupState(store: preferencesStore == nil ? nil : LiveTVLineupStore(namespace: preferencesNamespace))
        lineup.adultAccess = { isProfileAuthorized() ? adultAccess() : nil }
        _lineup = State(initialValue: lineup)
        self.allowsManagingChannels = allowsManagingChannels
        if preferencesStore != nil { imports.lineupState = lineup }
        self.onExpandedChange = onExpandedChange
        self.onOpenTitle = onOpenTitle
        self.onShowSettings = onShowSettings
        self.player = player
        #if DEBUG
        let isLargeCatalog = ProcessInfo.processInfo.arguments.contains("--live-tv-5000")
        #else
        let isLargeCatalog = false
        #endif
        let model = LiveTVModel(
            now: Date(), scenario: .noGuide,
            isLargeCatalog: isLargeCatalog,
            channels: [], preferencesStore: preferencesStore,
            logoService: LiveTVChannelLogoService.shared,
            favoriteFilterStore: preferencesStore == nil ? nil : LiveTVFavoriteFilterStore(namespace: preferencesNamespace)
        )
        _model = State(initialValue: model)
        if let initialViewSettings {
            model.deduplicateChannels = initialViewSettings.deduplicateChannels
            model.providerPriority = initialViewSettings.providerPriority
        }
        if startsWithCategories { model.category = nil }
        let scanBinding = LiveTVScanCatalogBinding(
            profileID: profileID, model: model,
            coordinator: LiveTVChannelScanCoordinator(store: LiveTVChannelHealthStore(
                namespace: profileID
            )),
            authorization: sourceAuthority.authorization,
            includesAdult: { [weak lineup] in lineup?.loadedLineup.includesAdult == true },
            serverProviderResolver: currentResolver,
            serverChannelReferences: { [weak imports] in imports?.serverChannelReferences ?? [:] }
        )
        _scanBinding = State(initialValue: scanBinding)
        let preview = LiveTVPreviewController(model: model, followsFocus: false)
        _preview = State(initialValue: preview)
        let libraryResolver: @MainActor @Sendable (
            LiveTVChannel
        ) throws -> LiveTVLibraryChannelReference? = { [weak libraryService] channel in
            guard let libraryService, channel.source == .plozz, libraryIsAuthorized(),
                  let definition = libraryService.definitions.first(where: {
                      $0.catalogID == channel.id && $0.isEnabled
                  }) else { return nil }
            let context = try libraryService.playbackCandidate(catalogID: channel.id)
            guard let schedule = context.eligibleSchedule() else {
                throw LibraryChannelError.snapshotUnavailable
            }
            let slot = try schedule.slot(at: Date())
            guard libraryService.isAuthorized(slot.item), context.channelID == definition.id,
                  let authorizationID = context.eligibilityID else {
                throw LiveTVPlaybackPreparationError.authorizationChanged
            }
            return LiveTVLibraryChannelReference(channelID: context.channelID, authorizationID: authorizationID)
        }
        let preparation = LiveTVPlaybackPreparation(
            serverProviderResolver: currentResolver, authenticatedHTTPResolver: resolverContext,
            playlistReplayResolver: { try imports.playlistReplayInput(channel: $0, program: $1, at: $2) },
            libraryChannelResolver: libraryResolver
        )
        let authorizes: @MainActor @Sendable (
            LiveTVChannel, LiveTVServerChannelReference?
        ) -> Bool = { channel, reference in
            isProfileAuthorized() && (sources?.hasLoaded ?? true)
                && (channel.source != .plozz || libraryIsAuthorized())
                && sourceAuthority.allows(channel, configuration: sources?.configuration ?? imports.configuration)
                && LiveTVPlaybackCatalogAuthorization.allows(
                    channel, reference: reference, model: model, imports: imports,
                    configuration: sources?.configuration ?? imports.configuration,
                    libraryService: libraryService
                )
        }
        _playback = State(initialValue: LiveTVPlaybackCoordinator(
            model: model, preview: preview,
            preparation: preparation,
            reference: { imports.serverChannelReferences[$0] },
            isAuthorized: authorizes,
            isGuideOnly: { channelID in
                guard let reference = imports.serverChannelReferences[channelID] else { return false }
                return imports.serverSourceSummaries[reference.sourceID]?.availability?.status == .unsupportedPlaybackMode
            }
        ))
        _multiview = State(initialValue: LiveTVMultiviewCoordinator(
            primary: preparation,
            makePreparation: {
                LiveTVPlaybackPreparation(
                    serverProviderResolver: currentResolver,
                    authenticatedHTTPResolver: resolverContext,
                    libraryChannelResolver: libraryResolver
                )
            },
            reference: { imports.serverChannelReferences[$0] },
            authorizes: authorizes,
            recordWatched: { _ = model.recordWatched($0) }
        ))
    }

    public var body: some View {
        lifecycleContent
    }

    private static var insetsGuideSheet: Bool {
        false
    }

    private var playerAndGuideSurface: some View {
        GeometryReader { geometry in
            let layout = LiveTVPreviewLayout(
                size: geometry.size, safeAreaInsets: geometry.safeAreaInsets,
                navigationInset: isMultiviewWorkspace ? 0 : navigationInset,
                nativeNavigation: usesNativeFullscreen && !isMultiviewWorkspace,
                topNavigationInsets: isMultiviewWorkspace ? EdgeInsets() : topNavigationInsets,
                largeText: typeSize.isAccessibilitySize,
                isSearching: isSearching, hidesSidebar: Self.hidesCategorySidebar || categorySidebarCollapsed,
                insetsGuide: Self.insetsGuideSheet,
                showsVideoPreview: playback.preparation.current != nil || playback.pendingWatchChannelID != nil,
                toolbarControlsBottom: toolbarControlsBottom.map { $0 - geometry.frame(in: .global).minY },
                heroShowsDetails: !showsChannelList,
                glass: guideGlassLayout
            )
            let expanded = multiviewSelection == nil && (presentsExpandedPlayer || multiview.isEnabled)
            let playerTransition: Animation? = reduceMotion ? nil
                : (isMultiviewWorkspace ? MultiviewMotion.animation : .easeInOut(duration: 0.32))
            ZStack(alignment: .topLeading) {

                ForEach(multiview.panes) { pane in
                    if let prepared = pane.preparation.current ?? pane.preparation.retainedForReplacement {
                        let slotFrame = usesMultiviewLayout
                            ? LiveTVMultiviewGeometry.frame(
                                for: pane.id, panes: multiview.panes.map(\.id),
                                primary: multiview.primaryPaneID, layout: multiview.layout,
                                corner: multiview.corner, insetSize: multiview.insetSize,
                                expanded: multiview.expandedPaneID, size: layout.bounds.size,
                                isEditing: multiview.isEditingLayout,
                                aspectRatio: pane.videoAspectRatio.map { CGFloat($0) },
                                editingInsets: multiviewEditingInsets,
                                aspectRatios: LiveTVMultiviewGeometry.aspectRatios(in: multiview.panes)
                            )
                            .offsetBy(dx: layout.bounds.minX, dy: layout.bounds.minY)
                            : (expanded ? layout.bounds : guideVideoFrame(layout))
                        let roundsPicture = usesMultiviewLayout && multiview.expandedPaneID == nil
                        let videoFrame = roundsPicture
                            ? LiveTVMultiviewGeometry.contentFrame(
                                in: slotFrame, aspectRatio: pane.videoAspectRatio.map { CGFloat($0) })
                            : slotFrame
                        let cornerRadius: CGFloat = roundsPicture ? LiveTVMultiviewGeometry.videoCornerRadius : 0
                        let focus = videoCardFocus(for: pane, frame: videoFrame)
                        let containerFrame = LiveTVMultiviewGeometry.focusContainerFrame(
                            for: videoFrame, horizontalInset: focus?.horizontalInset ?? 0, layout: multiview.layout)
                        let reflectionHeight = !expanded && !usesMultiviewLayout && !reduceTransparency
                            ? layout.videoReflectionHeight : 0
                        let topReflectionHeight = reflectionHeight > 0 ? layout.videoTopReflectionHeight : 0
                        let leadingReflectionWidth = reflectionHeight > 0 ? layout.videoLeadingReflectionWidth : 0
                        let trailingReflectionWidth = reflectionHeight > 0 ? layout.videoTrailingReflectionWidth : 0
                        let input = playbackInput(for: pane, prepared: prepared, reflectionHeight: reflectionHeight,
                                                  topReflectionHeight: topReflectionHeight,
                                                  leadingReflectionWidth: leadingReflectionWidth,
                                                  trailingReflectionWidth: trailingReflectionWidth,
                                                  isPreviewVisible: !expanded && layout.heroHeight > 0)
                        player(input)
                    .environment(\.liveTVIsCornerPreview, playsInCorner && !expanded)
                    .environment(\.liveTVShowsActivityInHeader, !expanded && !multiview.isEnabled && !isSearching)
                    .environment(\.playbackReflectionColorScheme, palette.isLight ? .light : .dark)
                    .environment(\.themePalette, ThemePalette.dark)
                    .environment(\.colorScheme, .dark)
                    .overlay {
                        LinearGradient(
                            stops: [
                                .init(color: palette.backgroundBase, location: 0),
                                .init(color: .clear, location: 0.28),
                                .init(color: .clear, location: 1)
                            ],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .opacity(expanded || hidesGuideForPopup || usesMultiviewLayout || layout.compact
                            || usesGuideSheet || playsInCorner ? 0 : 1)
                        .modifier(LiveTVGuideIdleFadeOpacity(isFaded: guideIdle.isFaded, reduceMotion: reduceMotion))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                    .clipShape(.rect(cornerRadius: layout.glass.cellRadius)
                        .inset(by: playsInCorner && !expanded ? 0 : -max(layout.bounds.width, layout.bounds.height)))
                    .modifier(LiveTVVideoPlacement(frame:
                        !usesMultiviewLayout && layoutDirection == .rightToLeft
                            ? CGRect(x: geometry.size.width - videoFrame.maxX, y: videoFrame.minY,
                                     width: videoFrame.width, height: videoFrame.height)
                            : containerFrame, focus: focus))
                    .animation(nil, value: usesMultiviewLayout)
                    .animation(nil, value: multiviewFocusPresented)
                    .animation(multiview.isEditingLayout ? nil : playerTransition, value: multiview.isEditingLayout)
                    .zIndex(showingMultiview && multiview.expandedPaneID == nil && pane.preparation.failure == nil
                        ? (pane.id != multiview.primaryPaneID ? 4 : 3) : (expanded && !multiview.isEnabled ? 1 : 0))
                    .opacity(multiviewSelection != nil && !usesMultiviewLayout
                        ? (pane.id == multiview.audiblePaneID ? 1 : 0)
                        : (multiview.expandedPaneID == nil || multiview.expandedPaneID == pane.id ? 1 : 0))
                    .disabled(multiview.isEnabled && !showingMultiview)
                    .allowsHitTesting(!multiview.isEnabled || (showingMultiview
                        && (multiview.expandedPaneID == nil || multiview.expandedPaneID == pane.id)))
                    .accessibilityHidden(multiview.isEnabled && (!showingMultiview
                        || (multiview.expandedPaneID != nil && multiview.expandedPaneID != pane.id)))
                    .modifier(LiveTVMultiviewVideoEntrance(enabled: isMultiviewWorkspace, reduceMotion: reduceMotion))
                    .transition(reduceMotion ? .identity : .opacity)
                    .animation(playerTransition, value: multiview.expandedPaneID)
                    .animation(playerTransition, value: cornerRadius)
                    .animation(playerTransition, value: videoFrame)
                    .animation(playerTransition, value: preview.isExpanded)
                    }
                }
                .animation(playerTransition, value: multiview.panes.map(\.id))
                .animation(playerTransition, value: multiview.panes.map { ($0.preparation.current ?? $0.preparation.retainedForReplacement) != nil })

                if hasPictureFrame, isSearching || !playsInCorner {
                    Group {
                        if isSearching {
                            PrototypePanelGlass(shape: Rectangle(), showsRim: false)
                        } else if usesGuideSheet {
                            PrototypePlayingScrim()
                        } else {
                            PrototypePreviewScrim(layout: layout, reduceTransparency: reduceTransparency)
                        }
                    }
                    .frame(width: layout.bounds.width, height: layout.bounds.height)
                    .position(
                        x: layoutDirection == .rightToLeft
                            ? geometry.size.width - layout.bounds.midX : layout.bounds.midX,
                        y: layout.bounds.midY
                    )
                    .opacity(expanded || hidesGuideForPopup || model.channels.isEmpty ? 0 : 1)
                    .animation(isMultiviewWorkspace && expanded ? nil : playerTransition, value: expanded)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isSearching)
                    .modifier(LiveTVGuideIdleFadeOpacity(isFaded: guideIdle.isFaded, reduceMotion: reduceMotion))
                }

                guideContent(layout, canvasWidth: geometry.size.width)
                .environment(\.prototypeGuideAnimationsPaused, expanded || hidesGuideForPopup || guideIdleFaded || !isActive)
                .focusSection()
                .focusScope(glassFocusScope)
                .disabled(glassPresentation.trapsFocus)
                .onExitCommand(perform: guideBackAction.handledByGuide ? { performGuideBack(guideBackAction) } : nil)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .backgroundPreferenceValue(PrototypeGuideListBoundsKey.self, alignment: .topLeading) { list in
                    if showsGuideFrost, hasGuideSheetContent, !isSearching {
                        GeometryReader { proxy in
                            PrototypeGuideBacking(
                                glass: layout.glass, canvas: layout.bounds.size, origin: layout.bounds.origin,
                                rowsBottom: list.map { proxy[$0].maxY - layout.bounds.minY }, isGlass: usesGuideSheet)
                        }
                        .opacity(expanded || hidesGuideForPopup ? 0 : 1)
                        .animation(isMultiviewWorkspace && expanded ? nil : playerTransition, value: expanded)
                    }
                }
                .opacity(expanded || hidesGuideForPopup ? 0 : 1)
                .modifier(LiveTVGuideIdleFadeOpacity(isFaded: guideIdle.isFaded, reduceMotion: reduceMotion))
                .offset(y: expanded && !reduceMotion ? geometry.size.height * 0.55 : 0)
                .allowsHitTesting(!expanded && isActive && !showsPreviewIntroduction)
                .accessibilityHidden(expanded || hidesGuideForPopup || !isActive || showsPreviewIntroduction)
                .animation(isMultiviewWorkspace && expanded ? nil : playerTransition, value: expanded)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isSearching)
                glassPresentationLayer(canvas: geometry.size)
                    .zIndex(1)
                if showingMultiview {
                    LiveTVMultiviewOverlay(
                        coordinator: multiview,
                        safeAreaInsets: geometry.safeAreaInsets,
                        editingInsets: multiviewEditingInsets,
                        onEditingInsetsChange: { multiviewEditingInsets = $0 },
                        onFocusPresentationChange: { multiviewFocusPresented = $0 },
                        nativeFocusedPaneID: multiviewNativeFocusedPaneID,
                        onRestoreVideoFocus: {
                            multiviewRequestedFocusID = multiview.audiblePaneID
                            multiviewFocusRequest &+= 1
                        },
                        onRequestVideoFocus: {
                            multiviewRequestedFocusID = $0
                            multiviewFocusRequest &+= 1
                        },
                        backRequest: multiviewBackRequest,
                        exit: { leaveMultiview() },
                        returnToGuide: { leaveMultiview(); leavePlaybackForGuide() },
                        addChannel: { beginMultiviewSelection(.add) },
                        replaceChannel: { beginMultiviewSelection(.replace($0)) },
                        isFavorite: model.favoriteMultiviews.contains(where: multiview.matches),
                        toggleFavorite: toggleMultiviewFavorite
                    )
                    .frame(width: layout.bounds.width, height: layout.bounds.height)
                    .position(x: layout.bounds.midX, y: layout.bounds.midY)
                    .zIndex(2)
                }
            }
            .background {
                if showsIdleBackdrop {
                    IdleGuideBackdrop(wallpaper: guideWallpaper)
                        .frame(width: layout.bounds.width, height: layout.bounds.height)
                        .position(x: layoutDirection == .rightToLeft
                            ? geometry.size.width - layout.bounds.midX : layout.bounds.midX,
                                  y: layout.bounds.midY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.identity)
                }
            }
            .settingsPageBackground()
            .environment(\.videoCardFocusMemory, multiviewFocusMemory)
        }
        .environment(\.themePalette, palette)
        .tint(palette.accent)
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        .overlay(alignment: .bottomLeading) {
            if isActive, !allowsPlayback, !model.channels.isEmpty, let playbackUnavailableReason {
                Label {
                    Text(playbackUnavailableReason)
                } icon: {
                    Image(systemName: "wifi.slash")
                }
                .font(.callout)
                .padding()
                .background(palette.backgroundBase, in: RoundedRectangle(cornerRadius: 12))
                .padding()
                .allowsHitTesting(false)
            }
        }
        .onPlayPauseCommand { performPlayPause() }
        .background { LiveTVGuideRemoteInput(isEnabled: isActive, input: guideIdle.input) }
        .background {
            LiveTVSelectHoldInput(
                resolve: { LiveTVSelectHold.resolve(selectHoldConditions, presentation: glassPresentation) },
                open: { glassTransition(.holdSelect) })
        }
        .onChange(of: guideIdleFadeAllowed, initial: true) { _, allowed in
            #if DEBUG
            HandoffDiagnostics.emit(
                "LIVE_TV event=guideIdleFade allowed=\(allowed) faded=\(guideIdle.isFaded) blockers=\(guideIdleFadeBlockers)"
                    + " guideFocus=\(guideHasFocus) menuRow=\(menuRowFocus.map { String(describing: $0) } ?? "nil")"
                    + " focused=\(Self.debugFocusedItem)")
            #endif
            guideIdle.update(canFade: allowed)
        }
        .onChange(of: guideIdle.isFaded) { _, faded in
            if faded {
                idleFadeMenuRowReturn = menuRowFocus
            } else {
                restoreGuideFocusAfterIdleFade()
            }
        }
    }

    private func videoCardFocus(for pane: LiveTVMultiviewPane, frame: CGRect) -> VideoCardFocus? {
        guard usesMultiviewLayout,
              multiview.expandedPaneID == nil || multiview.expandedPaneID == pane.id else { return nil }
        let presentsEffect = showingMultiview && (multiview.isEditingLayout || multiviewFocusPresented)
            && multiview.expandedPaneID == nil
        return VideoCardFocus(
            identifier: "live-multiview-pane-\(pane.id.uuidString)",
            title: pane.channel?.name ?? "", audible: pane.id == multiview.audiblePaneID,
            presentsEffect: presentsEffect,
            cornerRadius: multiview.expandedPaneID == nil ? LiveTVMultiviewGeometry.videoCornerRadius : 0,
            horizontalInset: presentsEffect ? LiveTVMultiviewGeometry.focusInset(for: frame.width) : 0,
            request: multiviewFocusRequest,
            prefersFocus: showingMultiview && pane.id == (multiviewRequestedFocusID ?? multiview.audiblePaneID),
            focused: { focused in
                if focused { multiviewNativeFocusedPaneID = pane.id }
                else if multiviewNativeFocusedPaneID == pane.id { multiviewNativeFocusedPaneID = nil }
            },
            activate: {
                multiview.selectAudio(pane.id)
                multiview.promote(pane.id)
            },
            promote: { multiview.promote(pane.id) },
            replace: { beginMultiviewSelection(.replace(pane.id)) },
            remove: multiview.panes.count > 1 ? { multiview.remove(pane.id) } : nil,
            back: {
                if multiviewSelection != nil { finishMultiviewSelection() }
                else { multiviewBackRequest &+= 1 }
            },
            caption: AnyView(LiveTVMultiviewFocusCaption(
                channel: pane.channel,
                isFocused: presentsEffect && multiviewNativeFocusedPaneID == pane.id)))
    }

    private func playbackInput(
        for pane: LiveTVMultiviewPane, prepared: LiveTVPreparedStream, reflectionHeight: CGFloat = 0,
        topReflectionHeight: CGFloat = 0, leadingReflectionWidth: CGFloat = 0,
        trailingReflectionWidth: CGFloat = 0, isPreviewVisible: Bool = false
    ) -> LiveTVPlayback {
        let presentationID = playback.presentationID
        return LiveTVPlayback(
            paneID: pane.id,
            channel: prepared.channel, input: prepared.input,
            authenticatedHTTPResolver: playbackResolvers,
            previousChannel: { changeChannel(by: -1) },
            nextChannel: { changeChannel(by: 1) },
            isFavorite: model.favoriteIDs.contains(prepared.channel.id),
            canToggleFavorite: model.preferencesIssue != .loadFailed,
            onToggleFavorite: { model.toggleFavoriteWithFeedback(prepared.channel.id) },
            isExpanded: presentsExpandedPlayer && !multiview.isEnabled,
            isPreviewVisible: isPreviewVisible && !multiview.isEnabled,
            expandPreview: {
                guard activity.acceptsInteraction, !multiview.isEnabled else { return }
                playback.expandPreview(presentationID: presentationID, preparedID: prepared.id)
            },
            previewReflectionHeight: reflectionHeight,
            previewTopReflectionHeight: topReflectionHeight,
            previewLeadingReflectionWidth: leadingReflectionWidth,
            previewTrailingReflectionWidth: trailingReflectionWidth,
            returnToGuide: {
                guard playback.ownsPlayerPresentation(presentationID) else { return }
                leavePlaybackForGuide()
            },
            playPauseRequest: pane.playPauseRequest,
            playbackStarted: {
                CommunityInsights.shared.record(.live)
                CommunityInsights.shared.source(ProviderKind(rawValue: prepared.channel.source.rawValue))
                if multiview.isEnabled {
                    multiview.confirmWatching(pane.id, preparedID: prepared.id)
                } else {
                    playback.confirmWatching(prepared.id)
                    framedPreparationID = prepared.id
                }
            },
            reportingID: prepared.id,
            playbackUpdate: { multiview.report($0, paneID: pane.id, preparedID: prepared.id) },
            playbackFailed: { report in
                if multiview.isEnabled {
                    multiview.playbackFailed(pane.id, preparedID: prepared.id, report: report)
                } else {
                    playback.playbackFailed(prepared.id, report: report)
                }
            },
            videoAspectRatioChanged: {
                multiview.updateVideoAspectRatio($0, paneID: pane.id, preparedID: prepared.id)
            },
            presentedFrameChanged: { shown in
                if shown {
                    framedPreparationID = prepared.id
                } else if framedPreparationID == prepared.id {
                    framedPreparationID = nil
                }
            },
            isMultiview: multiview.isEnabled,
            isAudible: pane.id == multiview.audiblePaneID,
            openMultiview: {
                guard prepared.archiveProgram == nil, !hasAuthorizedExternalPlayback, activity.acceptsInteraction,
                      multiview.begin() else { return false }
                beginMultiviewSelection(.add)
                updatePlaybackAvailability()
                return true
            },
            canOpenMultiview: prepared.archiveProgram == nil && !multiview.isEnabled && !hasAuthorizedExternalPlayback,
            isPlaybackActive: activity.isPlaybackActive,
            isAuthorized: !sourceApplicationFailed
                && authorizesPlayback(prepared),
            countsAsWatching: countsAsWatching(paneID: pane.id),
            externalContinuationChanged: {
                updateExternalPlayback($0, paneID: pane.id, preparedID: prepared.id)
            },
            restorePlayer: { await restorePlayer(paneID: pane.id, preparedID: prepared.id) },
            stopPlayback: { stopPlayer(paneID: pane.id, preparedID: prepared.id) },
            openLibraryItem: onOpenTitle == nil ? nil : openLibraryItem,
            program: (prepared.archiveProgram ?? model.currentProgram(for: prepared.channel.id))?.playerInfo,
            earlierPrograms: prepared.archiveProgram == nil
                ? model.earlierPrograms(for: prepared.channel.id).map(\.playerInfo) : [],
            onNow: { onNowItems(around: prepared.channel.id) },
            tuneChannel: { tune($0) },
            guideOverlay: { embedding in
                AnyView(LiveTVPlayerGuideOverlay(
                    model: model, imports: imports, playingChannelID: prepared.channel.id,
                    libraryCatalog: libraryCatalogRevision, loadLibraryGuide: publishLibraryGuide,
                    embedding: embedding, tune: { tune($0) },
                    isPlayingArchive: prepared.archiveProgram != nil,
                    replay: guideReplay
                ))
            }
        )
    }

    private var tuningLineup: [LiveTVChannel] {
        let visible = model.visibleChannels
        let visibleIDs = Set(visible.map(\.id))
        let sequence = channelSequenceBuilder?() ?? channelSequence
        let sequenced = sequence.channelIDs.filter(visibleIDs.contains).compactMap { model.channel(id: $0) }
        return sequenced.isEmpty ? visible : sequenced
    }

    private func onNowItems(around channelID: String) -> [LiveChannelOnNowItem] {
        let lineup = tuningLineup
        let ordered: [LiveTVChannel]
        if let index = lineup.firstIndex(where: { $0.id == channelID }) {
            ordered = Array(lineup[index...] + lineup[..<index])
        } else {
            ordered = (model.channel(id: channelID).map { [$0] } ?? []) + lineup
        }
        return ordered.prefix(Self.onNowLimit).map { channel in
            channel.playerItem(
                program: model.currentProgram(for: channel.id)?.playerInfo,
                resolvedLogoURL: model.effectiveLogoURL(for: channel)
            )
        }
    }

    private static var onNowLimit: Int { 20 }

    private func stopPlayer(paneID: UUID, preparedID: UUID) {
        guard let pane = multiview.panes.first(where: { $0.id == paneID }),
              pane.preparation.current?.id == preparedID else { return }
        if externalPlayback == LiveTVExternalPlayback(paneID: paneID, preparedID: preparedID) {
            externalPlayback = nil
        }
        if multiview.isEnabled, multiview.panes.count > 1 {
            multiview.remove(paneID)
            finishSinglePictureMultiview()
        } else {
            playback.stop()
            multiview.stop()
        }
        updatePlaybackAvailability()
    }

    private func openLibraryItem(_ item: LibraryChannelItem) {
        guard let onOpenTitle else { return }
        guard isActive, isProfileAuthorized(), libraryIsAuthorized(),
              libraryService?.isAuthorized(item) == true else {
            libraryNavigationIssue = .authorizationChanged
            return
        }
        relinquishPlayback()
        onOpenTitle(item.navigationSubject)
    }

    private func relinquishPlayback() {
        pendingTuneID = nil
        pendingReplay = nil
        externalPlayback = nil
        multiviewSelection = nil
        preview.stop()
        multiview.stop()
        playback.stop()
        onExpandedChange(false)
    }

    private func countsAsWatching(paneID: UUID) -> Bool {
        let isExternal = hasAuthorizedExternalPlayback && externalPlayback?.paneID == paneID
        let visible = sheet == nil && multiviewSelection == nil && (multiview.isEnabled
            ? multiview.expandedPaneID == nil || multiview.expandedPaneID == paneID
            : preview.isExpanded || !isSearching)
        return activity.countsAsWatching(
            isUserRequested: isExternal || multiview.isEnabled || preview.isExpanded || preview.isHoldingWatchedChannel,
            isPictureVisible: visible, isExternallyPresented: isExternal
        )
    }

    private func leaveMultiview() {
        multiviewSelection = nil
        if let retained = multiview.exit() { playback.adoptPreparation(retained) }
        playback.setInteractionActive(activity.acceptsInteraction)
        updatePreviewAvailability()
    }

    private func finishSinglePictureMultiview() {
        guard multiview.isEnabled, multiview.panes.count == 1 else { return }
        let remaining = multiview.panes[0]
        let pendingChannelID = remaining.preparation.current == nil ? remaining.channel?.id : nil
        leaveMultiview()
        if let pendingChannelID, activity.acceptsInteraction {
            playback.watch(pendingChannelID)
        }
    }

    private var sheetContent: some View {
        playerAndGuideSurface
        .environment(model)
        .environment(\.renameGuideChannel, allowsManagingChannels ? { channel in sheet = .renameChannel(channel.id) } : nil)
        .environment(\.changeChannelLogo, allowsManagingChannels ? { sheet = .changeLogo($0) } : nil)
        .onGeometryChange(for: Bool.self) { $0.size.height > $0.size.width } action: { isPortraitCanvas = $0 }
        .modifier(LiveTVSheetPresentation(selection: $sheet, onDismiss: {
            if let item = pendingLibraryNavigation {
                pendingLibraryNavigation = nil
                openLibraryItem(item)
            } else if let favorite = pendingMultiviewFavorite {
                pendingMultiviewFavorite = nil
                restoreMultiviewFavorite(favorite)
            } else if pendingIPTVConnection {
                pendingIPTVConnection = false
                providerSetupRouter?.connectIPTV(playlist: pendingIPTVPlaylist, mode: pendingIPTVMode)
                pendingIPTVPlaylist = nil
            } else if pendingServerConnection {
                pendingServerConnection = false
                connectServer?()
            } else if let id = pendingTuneID {
                pendingTuneID = nil
                tune(id)
            } else if let program = pendingReplay {
                pendingReplay = nil
                tune(program.channelID, archiveProgram: program)
            }
        }) { destination in
            prototypeSheetContent(destination)
        })
    }

    private func prototypeSheetContent(_ destination: LiveTVSheet) -> some View {
            LiveTVSheetContent(
                model: model, imports: imports, destination: destination,
                reload: requestCatalogRefresh,
                showGuide: {
                    model.guideOnly = true
                    topRequest += 1
                },
                guideOffset: Binding(
                    get: { guideOffset },
                    set: { guideOffset = $0; timelineOffset = 0 }
                ),
                goToNow: { nowRequest += 1 },
                guideStart: timeAnchor.addingTimeInterval(guideOffset),
                tune: { pendingTuneID = $0 },
                replay: guideReplay == nil ? nil : { pendingReplay = $0 },
                openMultiview: { pendingMultiviewFavorite = $0; sheet = nil },
                isPortrait: isPortraitCanvas,
                channelActionTitle: multiviewSelection?.title,
                sourceManagement: sources == nil ? nil : { AnyView(sourceSetupDestination($0)) },
                openLibraryItem: onOpenTitle == nil ? nil : {
                    pendingLibraryNavigation = $0
                    sheet = nil
                },
                canMutate: { isActive && isProfileAuthorized() },
                remind: sheetRemind
            )
            .environment(model)
            .environment(\.themePalette, palette)
            .tint(palette.accent)
    }

    private var previewIntroductionContent: some View {
        sheetContent.modifier(LiveTVPreviewIntroductionPresentation(
            isPresented: showsPreviewIntroduction,
            choose: choosePreviews,
            onDismiss: {
                guard isActive, isProfileAuthorized() else { return }
                applyViewSettings()
                updatePreviewAvailability()
                focusInitialChannelIfNeeded()
            }
        ))
    }

    private var presentedContent: some View {
        previewIntroductionContent.alert("Couldn't open title", isPresented: Binding(
            get: { libraryNavigationIssue != nil },
            set: { if !$0 { libraryNavigationIssue = nil } }
        ), presenting: libraryNavigationIssue) { _ in
            Button("OK", role: .cancel) { libraryNavigationIssue = nil }
        } message: { issue in
            Text(issue.message)
        }
        .alert("Multiview", isPresented: Binding(
            get: { isActive && (multiviewFavoriteIssue != nil || (!multiview.isEnabled && multiview.issue != nil)) },
            set: {
                if !$0 {
                    multiviewFavoriteIssue = nil
                    if !multiview.isEnabled { multiview.dismissIssue() }
                }
            }
        )) {
            Button("OK", role: .cancel) {
                multiviewFavoriteIssue = nil
                if !multiview.isEnabled { multiview.dismissIssue() }
            }
        } message: {
            if let issue = multiviewFavoriteIssue ?? multiview.issue { Text(issue) }
        }
        .alert("Can't play this channel", isPresented: Binding(
            get: { isActive && playback.watchFailure != nil },
            set: { if !$0 { playback.dismissFailure() } }
        ), presenting: playback.watchFailure) { failure in
            if let report = failure.playbackFailure {
                Button("Details") { sheet = .diagnostics(.playback(report)) }
            }
            if failure.currentToStop != nil {
                Button("Stop current channel and retry", role: .destructive) {
                    playback.stopCurrentAndRetry(failure)
                }
            }
            Button("OK", role: .cancel) { playback.dismissFailure() }
        } message: { failure in
            Text(failure.message)
        }
        .alert("Live TV preferences unavailable", isPresented: Binding(
            get: { isActive && sheet == nil && model.preferencesIssue != nil },
            set: { if !$0 { model.dismissPreferencesIssue() } }
        )) {
            Button("Retry") { model.retryPreferences() }
            Button("Not now", role: .cancel) { model.dismissPreferencesIssue() }
        } message: {
            if model.preferencesIssue == .loadFailed {
                Text("Your Favorites, recently watched channels, and hidden channels could not be loaded. Retry before making changes. Your saved preferences have not been replaced.")
            } else {
                Text("The change to your Favorites, recently watched channels, or hidden channels could not be saved. Retry to keep it across sessions.")
            }
        }
    }

    @ViewBuilder private var catalogPresentation: some View {
        ZStack {
            if isActive || hasBeenActive || !legacyTV {
                mountedContent
            } else {
                Color.clear
            }
        }
    }

    private var mountedContent: some View {
        presentedContent.onAppear { guideMount.awaitingFirstRows = false }
    }

    private var loadingContent: some View {
        Group {
            if guideMount.awaitingFirstRows && !guideMount.loadingDelayElapsed && isInitialCatalogLoading && loadsCatalog {
                Color.clear.task(id: isInitialCatalogLoading) {
                    guard isInitialCatalogLoading else {
                        guideMount.awaitingFirstRows = false
                        guideMount.loadingDelayElapsed = true
                        return
                    }
                    do { try await LiveTVTimer.sleep(for: .milliseconds(80)) } catch { return }
                    guard !Task.isCancelled else { return }
                    guideMount.loadingDelayElapsed = true
                }
            } else {
                catalogPresentation
            }
        }
        .onChange(of: isInitialCatalogLoading, initial: true) { _, loading in
            if !loading {
                guideMount.awaitingFirstRows = false
                guideMount.loadingDelayElapsed = true
            }
            recordSourceDiagnostics(.guideState)
            HandoffDiagnostics.emit("LIVE_TV event=guideLoading loading=\(loading) channels=\(model.channels.count)")
        }
        .onChange(of: model.channels.count) { _, _ in recordSourceDiagnostics(.guideState) }
        .onChange(of: isSearching, initial: true) { _, searching in
            guard searching else { model.searchesMyChannels = false; return }
            Task { @MainActor in
                try? await LiveTVTimer.sleep(for: .milliseconds(350))
                guard isSearching else { return }
                if model.category != nil { model.category = nil }
                model.searchesMyChannels = isSearching
            }
        }
        .onChange(of: sheet != nil) { _, _ in recordSourceDiagnostics(.sheetChanged) }
        .task(id: catalogActivation.taskID(reloadRequest: reloadRequest)) {
            await reloadCatalog()
        }
        .task(id: connectionWarmupKey) {
            await warmServerConnections()
        }
        .task(id: preview.pendingRequest) {
            await preparePendingPreview()
        }
        .task(id: playback.preparation.current?.channel.id) {
            guard let channelID = playback.preparation.current?.channel.id else { return }
            await imports.reloadServerGuides(
                channelIDs: [channelID],
                from: model.now.addingTimeInterval(-LiveTVImportModel.guideLookback),
                to: model.now, into: model
            )
        }
        .task(id: isActive) { await runGuideClock() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            if isActive { catchUpGuideClock() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            if isActive { catchUpGuideClock() }
        }
    }

    private struct LiveTVConnectionWarmupKey: Equatable {
        let authorization: String
        let accounts: [String]
    }

    private var connectionWarmupKey: LiveTVConnectionWarmupKey? {
        guard LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: catalogActivation,
            allowsPlayback: allowsPlayback,
            isBackground: scenePhase == .background,
            hasLoadedSources: sources?.hasLoaded != false,
            hasAppliedSources: sources == nil || appliedSourceAuthorizationID != nil,
            sourceApplicationFailed: sourceApplicationFailed
        ) else { return nil }
        let accounts = imports.configuration.warmupAccountIDs(for: serverChoices)
        guard !accounts.isEmpty else { return nil }
        return LiveTVConnectionWarmupKey(
            authorization: serverAuthorizationID,
            accounts: accounts
        )
    }

    private func warmServerConnections() async {
        guard !Task.isCancelled, let key = connectionWarmupKey else { return }
        let providers = key.accounts.compactMap { playbackResolvers.provider(for: $0)?.provider }
        guard !providers.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for provider in providers {
                group.addTaskUnlessCancelled(priority: .utility) {
                    await provider.warmLiveTVConnection()
                }
            }
        }
    }

    private func runGuideClock() async {
        guard isActive else { return }
        syncGuideClock(animated: false)
        while isActive && !Task.isCancelled {
            let wait = model.nextClockDeadline(channelIDs: clockChannelIDs).timeIntervalSince(model.now)
            try? await LiveTVTimer.sleep(for: .seconds(max(0.25, wait)))
            guard !Task.isCancelled else { return }
            syncGuideClock(animated: true)
        }
    }

    private var clockChannelIDs: [String] {
        var ids = [selectedChannelID, model.playingChannelID, heroChannel?.id].compactMap { $0 }
        let rows = model.guideRowIDs
        if let anchor = model.guideRowIndex(near: selectedRowID), rows.indices.contains(anchor) {
            ids += rows[max(0, anchor - 4)..<min(rows.count, anchor + 9)].map(\.channelID)
        }
        return ids
    }

    private func syncGuideClock(animated: Bool) {
        model.synchronizeClock()
        applyGuideWindow(animated: animated)
    }

    private func catchUpGuideClock() {
        model.synchronizeClock()
        model.alignGuideWindowToNow()
        applyGuideWindow(animated: false)
    }

    private func applyGuideWindow(animated: Bool) {
        let start = model.guideWindowStart
        guard timeAnchor != start, guideOffset == 0, timelineOffset == 0 else { return }
        if animated, !reduceMotion {
            withAnimation(.easeInOut(duration: LiveTVGuideClock.shiftAnimationDuration)) { timeAnchor = start }
        } else {
            timeAnchor = start
        }
    }

    private func preparePendingPreview() async {
        guard let request = preview.pendingRequest else { return }
        do {
            try await LiveTVTimer.sleep(for: LiveTVPreviewController.settlingDelay)
        } catch is CancellationError {
            return
        } catch {
            assertionFailure("Unexpected preview timer failure: \(error)")
            return
        }
        guard !Task.isCancelled, !needsPreviewChoice, homeModel?.pendingRequest == nil,
              homeModel?.spokenRequest == nil else { return }
        if await playback.preparePreview(request) {
            let elapsed = request.focusedAt.duration(to: ContinuousClock.now).components
            let milliseconds = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
            HandoffDiagnostics.emit(
                "LIVE_TV event=previewCommit settleMs=\(String(format: "%.0f", milliseconds))"
            )
        }
    }

    private var homeObservedContent: some View {
        loadingContent
        .background { LiveTVHomeSnapshotObserver(model: model, publish: publishHomeSnapshot) }
        .onChange(of: homeModel?.pendingRequest, initial: true) { _, _ in
            updatePreviewAvailability()
            handleHomeSelection()
        }
        .onChange(of: loadedRequest) { _, _ in
            publishHomeSnapshot()
            handleHomeSelection()
        }
        .onChange(of: needsPreviewChoice) { _, _ in handleHomeSelection() }
        .task(id: spokenSelectionID) {
            if let id = spokenSelectionID { await handleSpokenSelection(id) }
        }
        .onChange(of: homeModel?.spokenRequest?.id) { _, _ in updatePreviewAvailability() }
    }

    private var portableStateObservedContent: some View {
        homeObservedContent
        .onChange(of: scanBinding.coordinator.scanHiddenChannelIDs) { _, _ in
            scanBinding.synchronizeVisibility()
        }
        .onChange(of: holdsPlaybackIdentity, initial: true) { _, holding in
            portableIdentityHold.update(holding)
            if !holding, pendingPortableReload {
                pendingPortableReload = false
                loadedRequest = nil
                reloadRequest &+= 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .plozzLiveTVPortableStateDidApply)) { notification in
            guard notification.object as? String == profileID else { return }
            model.reloadPreferences()
            refreshSourceAuthority()
            if holdsPlaybackIdentity {
                pendingPortableReload = true
            } else {
                loadedRequest = nil
                reloadRequest &+= 1
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .plozzLiveTVPortableStateDidChange)
                .receive(on: DispatchQueue.main)
        ) { notification in
            guard notification.object as? String == profileID else { return }
            refreshSourceAuthority()
        }
        .onChange(of: libraryCatalogRevision, initial: true) { _, revision in
            guard let revision else { return }
            publishLibraryGuide(
                channelIDs: Set(revision.channels.prefix(LiveTVGuideWindowRequest.rowLimit).map(\.id)),
                range: DateInterval(start: timeAnchor, duration: 6 * 3_600)
            )
        }
    }

    private var playerStateObservedContent: some View {
        portableStateObservedContent
        .onChange(of: playback.preparation.current?.id) { _, _ in
            playback.synchronizePlayerState()
            updatePlaybackAvailability()
        }
        .onChange(of: playback.preparation.isPreparing) { _, _ in
            playback.synchronizePlayerState()
        }
        .onChange(of: playback.canAutoPreview) { _, _ in
            updatePreviewAvailability()
        }
        .onChange(of: playback.acceptedWatchID) { _, _ in
            handleWatchAcceptance()
        }
        .onChange(of: model.channelsRevision) { _, _ in
            playback.validateAuthorization()
            multiview.validateAuthorization()
            updatePlaybackAvailability()
        }
        .task(id: model.channelsRevision, priority: .utility) {
            guard isProfileAuthorized(), !model.channels.isEmpty else { return }
            await loadedArtworkWriter.publishLoadedChannels(
                model.channels, ownerKey: "loaded:\(profileID)", isCurrent: isProfileAuthorized)
        }
        .onChange(of: imports.serverChannelReferencesRevision) { _, _ in
            playback.validateAuthorization()
            multiview.validateAuthorization()
            updatePlaybackAvailability()
        }
    }

    private var playbackObservedContent: some View {
        playerStateObservedContent
        .onReceive(NotificationCenter.default.publisher(for: HomeViewPlaybackHandoff.requested)) { notification in
            guard let handoff = notification.object as? HomeViewPlaybackHandoff else { return }
            relinquishPlayback()
            handoff.retainCleanup(playback.preparation.pendingCleanup())
            handoff.retainCleanup(multiview.pendingCleanup())
        }
        .onChange(of: sources?.mutationRevision) { _, _ in
            guard applySourceConfiguration() else { return }
            loadedRequest = nil
            reloadRequest &+= 1
        }
        .onChange(of: sourceAuthority.contextIdentity) { _, _ in
            scanBinding.deactivate()
            refreshSourceAuthority()
        }
        .onReceive(NotificationCenter.default.publisher(for: .plozzLiveTVSourceApprovalsDidChange)) { _ in
            scanBinding.deactivate()
            refreshSourceAuthority()
        }
        .onChange(of: serverAuthorizationID) { _, _ in
            recordSourceDiagnostics(.authorityChanged)
            enrollment.invalidate()
            playbackResolvers.update(
                serverProviderResolver: serverProviderResolver,
                authenticatedHTTPResolver: authenticatedHTTPResolver
            )
            playback.validateAuthorization()
            multiview.validateAuthorization()
            do {
                try imports.setServerProviderResolver(
                    { [playbackResolvers] in playbackResolvers.provider(for: $0) }, into: model
                )
                playback.validateAuthorization()
                sourceApplicationFailed = false
                loadedRequest = nil
                reloadRequest &+= 1
            } catch {
                sourceApplicationFailed = true
                playback.stop()
                multiview.stop()
            }
            updatePlaybackAvailability()
        }
    }

    private var browsingObservedContent: some View {
        playbackObservedContent
        .onAppear {
            let playback = playback
            heroSelection.channelChanged = { playback.focus($0) }
        }
        .onChange(of: model.sort) { _, _ in persistViewFilters() }
        .onChange(of: controlsActive) { _, active in
            if active { categorySidebarCollapsed = false }
            updatePreviewAvailability()
        }
        .onChange(of: showsChannelList) { _, showsList in
            guard guideHasFocus, !isSearching else { return }
            if let row = selectedRowID.flatMap({ model.guideRow(for: $0.channelID, preferring: $0.section) }) {
                selectedRowID = row
                selectedChannelID = row.channelID
            }
            if showsList {
                guidePlateRequest?.wrappedValue = .lastFocusedItem
            } else {
                preview.requestBrowsingFocus()
            }
        }
        .onChange(of: guideHasFocus) { _, focused in
            if focused && !isSearching {
                categorySidebarCollapsed = true
                heroAcceptsFocus = true
            }
            updatePreviewAvailability()
        }
        .modifier(LiveTVRailExpansionObserver { expanded in
            TVBackDiagnostics.notice("page sees rail expanded=\(expanded) presentation=\(String(describing: glassPresentation)) focus=\(TVBackDiagnostics.focusSummary())")
            glassTransition(expanded ? .railOpened : .railClosed)
        })
        .onAppear {
            if isActive { attachPageBackHandler() }
        }
        .onReceive(NotificationCenter.default.publisher(for: LiveTVLineupStore.didSave)) { note in
            guard let identity = lineup.storeIdentity,
                  note.userInfo?[LiveTVLineupStore.storeKey] as? String == identity,
                  lineup.reloadSaved() else { return }
            showCategory(model.category, enteringGuide: false, keepsFavoriteFilter: true)
            reloadRequest &+= 1
        }
        .onChange(of: lineup.applied.includesAdult ? lineup.adultAccess() : nil, initial: true) { _, _ in lineup.removeLapsedAdult() }
        .onChange(of: lineup.loadedLineup.includesAdult) { _, _ in
            imports.removeAdultChannelsUnlessAllowed(from: model)
            playback.validateAuthorization()
            multiview.validateAuthorization()
            loadedRequest = nil
            reloadRequest &+= 1
        }
        .onDisappear {
            detachPageBackHandler()
        }
        .onChange(of: scenePhase) { _, _ in glassTransition(.reset) }
        .onChange(of: isActive) { _, _ in
            glassTransition(.reset)
            glassTransition(pinnedSidebarInteraction?.railIsExpanded == true ? .railOpened : .railClosed)
        }
        .onChange(of: model.playingChannelID) { _, _ in glassTransition(.reset) }
        .onChange(of: isProfileAuthorized()) { _, _ in glassTransition(.reset) }
        .onChange(of: sheet?.id) { _, id in if id != nil { glassTransition(.reset) } }
        .onChange(of: glassContentIsAvailable) { _, available in
            if !available { glassTransition(.contentUnavailable) }
        }
        #if DEBUG
        .modifier(LiveTVDebugRemoteReceiver(perform: performDebugRemote))
        .task { await churnCatalogForTesting() }
        #endif
        .background {
            LiveTVLinkAndSiriObserver(
                model: model,
                imports: imports,
                profileID: profileID,
                isActive: isActive && activity.acceptsInteraction,
                isAuthorized: isProfileAuthorized,
                isLoading: isInitialCatalogLoading,
                performLink: performLink
            )
        }
        .onChange(of: imports.catalogPhase) { old, new in
            if old == .loading, new != .loading { heroAcceptsFocus = true }
        }
        .onChange(of: isActive) { _, _ in heroAcceptsFocus = false }
        .onChange(of: sheet?.id) { previous, _ in
            if sheet != nil { playback.cancelWatch() }
            else {
                if previous == LiveTVSheet.sources.id, isProfileAuthorized() { model.reloadPreferences() }
                managesLibraryChannels = false
                showsScanSources = false
            }
            updatePreviewAvailability()
            focusInitialChannelIfNeeded()
            handleHomeSelection()
        }
        .onChange(of: model.guideChannels.first?.id, initial: true) { _, _ in
            focusInitialChannelIfNeeded()
        }
        .onChange(of: preview.isRestoringGuideFocus) { _, restoring in
            guard !restoring, initialFocusGoesToHeading else { return }
            initialFocusGoesToHeading = false
            guard isActive, glassPresentation == .none, !preview.isExpanded, !isSearching, sheet == nil else { return }
            menuRowFocus = menuRowEntryStop
        }
        .onChange(of: isActive) { _, active in if !active { initialFocusGoesToHeading = false } }
    }

    private var lifecycleContent: some View {
        browsingObservedContent
        .onChange(of: [isGuideOpen, showsIdleBackdrop, palette == .pureBlack], initial: true) { _, _ in
            guideWallpaper.guideChanged(
                isOpen: isGuideOpen, isVisible: showsIdleBackdrop, tone: palette == .pureBlack ? .black : .dark)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active, isActive { catchUpGuideClock() }
            recordSourceDiagnostics(.guideState)
            updatePlaybackAvailability()
            handleHomeSelection()
        }
        .onChange(of: isProfileAuthorized(), initial: true) { _, authorized in
            if !authorized {
                enrollment.invalidate()
                loadedRequest = nil
            }
            updatePlaybackAvailability()
        }
        .onChange(of: allowsPlayback, initial: true) { _, _ in
            updatePlaybackAvailability()
            handleHomeSelection()
        }
        .onChange(of: isActive, initial: true) { wasActive, active in
            recordSourceDiagnostics(.guideState)
            if active {
                attachPageBackHandler()
            } else {
                detachPageBackHandler()
                if isSearching { closeSearch() }
                if wasActive {
                    homeModel?.cancelRequest()
                    if !model.channels.isEmpty { imports.saveLastSeen(from: model) }
                }
                enrollment.invalidate()
                loadedRequest = nil
                pendingServerConnection = false
                pendingIPTVConnection = false
                pendingIPTVPlaylist = nil
                pendingTuneID = nil
                pendingReplay = nil
                pendingMultiviewFavorite = nil
                sheet = nil
                cancelChannelSequenceTask()
                if !hasAuthorizedExternalPlayback {
                    leaveMultiview()
                    multiview.setActive(false)
                    playback.stop()
                    if wasActive { preview.resetDestinationEntryFocus() }
                }
            }
            HandoffDiagnostics.emit("LIVE_TV event=destinationActive active=\(active) channels=\(model.channels.count)")
            if active {
                hasBeenActive = true
                catchUpGuideClock()
                model.reloadPreferences()
                applyViewSettings()
            }
            updatePlaybackAvailability()
            if active { playback.focus(selectedChannelID) }
            focusInitialChannelIfNeeded()
            handleHomeSelection()
        }
        .onChange(of: hidesAppNavigation, initial: true) { _, hidesChrome in
            onExpandedChange(hidesChrome)
        }
        .onChange(of: preview.isExpanded) { _, expanded in
            markBackPresented(expanded ? .guideToPlayer : .playerToGuide)
            if !expanded { revealedExpandedPlayer = false }
        }
        .onChange(of: presentsExpandedPlayer) { _, presented in
            if presented { revealedExpandedPlayer = true }
        }
        .onChange(of: multiview.panes.count) { previous, current in
            if previous > 1, current == 1 { finishSinglePictureMultiview() }
        }
        .onChange(of: multiview.isEnabled && isActive && isProfileAuthorized(), initial: true) { _, presented in
            workspace?.isPresented = presented
        }
        .onAppear {
            #if DEBUG && os(tvOS)
            LiveTVOpenTrace.mark("view.rootOnAppear")
            #endif
            updatePlaybackAvailability()
        }
        .onDisappear(perform: handleDisappearance)
    }

    private func handleDisappearance() {
        if isActive, isProfileAuthorized(), workspace?.isTransferring == true { return }
        let preservesFullscreen = isActive && isProfileAuthorized() && usesNativeFullscreen && preview.isExpanded
        guard !preservesFullscreen, !hasAuthorizedExternalPlayback else { return }
        cancelChannelSequenceTask()
        enrollment.invalidate()
        leaveMultiview()
        multiview.setActive(false)
        playback.setActive(false)
        scanBinding.deactivate()
        portableIdentityHold.update(false)
        onExpandedChange(false)
    }

    private var holdsPlaybackIdentity: Bool {
        multiview.panes.contains { $0.preparation.current != nil || $0.preparation.isPreparing }
            || playback.pendingWatchChannelID != nil
    }

    @ViewBuilder
    private func guideContent(_ layout: LiveTVPreviewLayout, canvasWidth: CGFloat) -> some View {
        let catalogIsEmpty = model.channels.isEmpty && !isInitialCatalogLoading && sources?.hasLoaded != false
        let showsSourceEmptyState = catalogIsEmpty && libraryIssue == nil && libraryGuideIssue == nil
        ZStack(alignment: .topLeading) {
            if let sources, (!sources.hasLoaded && sources.loadIssue != nil) || sourceApplicationFailed {
                LiveTVGuidePlacement(frame: layout.contentFrame, canvasWidth: canvasWidth) {
                    LiveTVSourceLoadState(
                        issue: sources.loadIssue,
                        applicationFailed: sourceApplicationFailed,
                        retry: requestCatalogRefresh
                    )
                }
            } else if catalogIsEmpty, let automaticChannels,
                      automaticChannels.needsEmptyState, canManageLibraryChannels,
                      !enrollment.statuses.contains(where: { $0.failure != nil }) {
                LiveTVGuidePlacement(frame: layout.contentFrame, canvasWidth: canvasWidth) {
                    LiveTVAutomaticChannelsEmptyView(state: automaticChannels) {
                        managesLibraryChannels = true
                        sheet = .sources
                    }
                }
            } else if showsSourceEmptyState, blockedPlaylistCount > 0 {
                LiveTVGuidePlacement(frame: layout.contentFrame, canvasWidth: canvasWidth) {
                    ContentUnavailableView {
                        Label("Source approval needed", systemImage: "lock")
                    } description: {
                        Text("Ask a parent to approve your IPTV sources. One approval covers every channel in a source.")
                    } actions: {
                        Button("Manage sources") { sheet = .sources }
                    }
                }
            } else if showsSourceEmptyState, let sources,
                      sources.configuration.playlists.isEmpty && browseConfiguration.servers.isEmpty {
                HomeAmbientMeshBackground(isActive: isActive && isGuidePresented && sheet == nil && !showsPreviewIntroduction)
                LiveTVGuidePlacement(frame: layout.contentFrame, canvasWidth: canvasWidth) {
                    LiveTVSetupWelcome(
                        addPlaylist: {
                            if providerSetupRouter != nil { requestIPTVConnection() }
                            else { sheet = .addPlaylist }
                        },
                        useServer: { sheet = .serverSetup },
                        issue: sources.mutationIssue?.message,
                        serverStatuses: enrollment.statuses.filter { status in
                            status.phase != .idle && serverChoices.contains { $0.id == status.id }
                        },
                        retryServers: requestCatalogRefresh,
                        createChannel: canManageLibraryChannels ? {
                            managesLibraryChannels = true
                            sheet = .sources
                        } : nil,
                        automaticChannels: automaticChannels
                    )
                }
            } else if showsSourceEmptyState, let sources,
                      !sources.configuration.playlists.contains(where: \.isEnabled),
                      !browseConfiguration.servers.contains(where: \.isEnabled) {
                LiveTVGuidePlacement(frame: layout.contentFrame, canvasWidth: canvasWidth) {
                    ContentUnavailableView {
                        Label("Your sources are paused", systemImage: "pause.circle")
                    } description: {
                        Text("Enable a source to bring its channels back to the guide.")
                    } actions: {
                        Button("Manage sources") { sheet = .sources }
                    }
                }
            } else {
                catalogGuideContent(layout, canvasWidth: canvasWidth)
            }
        }
    }

    @ViewBuilder
    private func catalogGuideContent(_ layout: LiveTVPreviewLayout, canvasWidth: CGFloat) -> some View {
        if isSearching {
            LiveTVGuidePlacement(frame: layout.bounds, canvasWidth: canvasWidth) {
                LiveTVNativeSearch(
                    query: $model.query, restoresGuideFocus: preview.isRestoringGuideFocus,
                    isPresented: isActive && isGuidePresented && sheet == nil,
                    close: closeSearch, editing: { controlsActive = true }
                ) { dismissSearch in
                    VStack(alignment: .leading, spacing: LiveTVLayout.smallGap) {
                        if let multiviewSelection {
                            LiveTVMultiviewGuideSelectionHeader(
                                selection: multiviewSelection, cancel: finishMultiviewSelection)
                        }
                        HStack(spacing: 14) {
                            searchScopePicker
                            PrototypeSearchGuideHeader(
                                guide: searchScope == .channels ? nil : model.searchGuide,
                                airingCount: model.searchGuideAiringCount,
                                subject: searchScope == .channels ? "" : LiveTVSearchPhrase.subject(of: model.query),
                                window: searchWindow, now: model.now, showsWindow: searchScope != .channels)
                        }
                        .focusSection()
                        if searchScope == .channels, !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            LiveTVSearchSummary(channelCount: model.visibleChannels.count, category: model.category)
                        }
                        searchResults(closeSearch: dismissSearch, layout: layout)
                    }
                    .ignoresSafeArea(.container, edges: [.bottom, .trailing])
                    .environment(\.themePalette, palette)
                    .environment(\.plozzReduceTransparency, reduceTransparency)
                    .environment(\.dynamicTypeSize, typeSize)
                    .environment(\.layoutDirection, layoutDirection)
                    .environment(\.locale, locale)
                }
            }
            .transition(.opacity)
        } else {
            LiveTVGuidePlacement(frame: layout.contentFrame, canvasWidth: canvasWidth) {
                browsingContent(layout)
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func sourceSetupDestination(_ destination: LiveTVSheet) -> some View {
        let presentation: LiveTVSourcesView.Presentation = switch destination {
        case .addSource: .addSource
        default: .page
        }
        if let sources {
            switch destination {
            case .addPlaylist:
                LiveTVSourceAccessGate(model: sources) { _ in
                    LiveTVPlaylistEditor { input in
                        let previous = Set(sources.configuration.playlists.map(\.id))
                        try sources.savePlaylist(input: input)
                        pendingScanOfferSourceID = sources.configuration.playlists.last {
                            !previous.contains($0.id)
                        }?.id
                        didConfigurePlaylist()
                    }
                }
            case .serverSetup:
                LiveTVSourceAccessGate(model: sources) { _ in
                    LiveTVServerSetupView(
                        sources: sources, choices: serverChoices,
                        resolver: serverProviderResolver,
                        connectServer: connectServer == nil ? nil : requestServerConnection
                    )
                }
            default:
                LiveTVSourcesView(
                    model: sources, imports: imports, refresh: requestCatalogRefresh,
                    refreshSource: { try await imports.reloadSource($0, into: model) },
                    presentation: presentation,
                    serverChoices: serverChoices, serverProviderResolver: serverProviderResolver,
                    connectServer: connectServer == nil ? nil : requestServerConnection,
                    connectIPTV: providerSetupRouter == nil ? nil : requestIPTVConnection,
                    sourceFilterID: model.configuredSourceID,
                    browseSource: { sourceID in
                        selectBrowseSource(sourceID)
                        sheet = nil
                    },
                    isProfileAuthorized: { isActive && isProfileAuthorized() },
                    didConfigurePlaylist: didConfigurePlaylist,
                    createChannel: canManageLibraryChannels ? { managesLibraryChannels = true } : nil,
                    scanChannels: { showsScanSources = true },
                    scanCoordinator: scanBinding.coordinator,
                    didImportPlaylist: { pendingScanOfferSourceID = $0 }
                )
                .navigationDestination(isPresented: $managesLibraryChannels) {
                    if let libraryService, let libraryHistory {
                        LibraryChannelManagementView(
                            service: libraryService, history: libraryHistory,
                            prepareLibraries: prepareLibraryChannels, automaticChannels: automaticChannels)
                    }
                }
                .navigationDestination(isPresented: $showsScanSources) {
                    LiveTVSourceAccessGate(model: sources) { _ in
                        if scanBinding.issue != nil {
                            LiveTVSettingsPage(title: "Check channels") {
                                SettingsSectionGroup {
                                    Text("Channel checks are unavailable. Your channel preferences are unchanged.")
                                    Button("Retry", action: scanBinding.retry)
                                        .buttonStyle(LiveTVButtonStyle())
                                }
                            }
                        } else {
                            LiveTVScanSourcesView(
                                coordinator: scanBinding.coordinator,
                                sourceNames: LiveTVScanSourcesView.sourceNames(for: imports.configuration),
                                filterOptions: model.scanFilterOptions()
                            )
                        }
                    }
                }
            }

        }
    }

    private func requestServerConnection() {
        pendingTuneID = nil
        pendingReplay = nil
        pendingServerConnection = true
        sheet = nil
    }

    private func requestIPTVConnection(
        _ playlist: LiveTVPlaylistSource? = nil, mode: IPTVCredential.Mode = .playlist
    ) {
        if sheet != nil {
            pendingIPTVConnection = true
            pendingIPTVPlaylist = playlist
            pendingIPTVMode = mode
            sheet = nil
        } else {
            providerSetupRouter?.connectIPTV(playlist: playlist, mode: mode)
        }
    }

    private var libraryCatalogRevision: LiveTVLibraryCatalogRevision? {
        libraryService.map { LiveTVLibraryCatalogRevision(service: $0, isAuthorized: libraryIsAuthorized()) }
    }

    private var canManageLibraryChannels: Bool {
        libraryService != nil && libraryHistory != nil
    }

    private var isInitialCatalogLoading: Bool {
        guard model.channels.isEmpty else { return false }
        if interruptedRequest == reloadRequest, catalogStorageAvailable { return false }
        if loadedRequest != reloadRequest || imports.catalogPhase == .loading
            || automaticChannels?.isWorking == true {
            return true
        }
        guard libraryIssue == nil, libraryGuideIssue == nil,
              let catalog = libraryCatalogRevision else { return false }
        return !catalog.isLoaded || !catalog.channels.isEmpty
    }

    private func publishLibraryGuide(channelIDs: Set<String>, range: DateInterval) {
        guard let libraryService else { return }
        installCatalogHooks()
        do {
            let channels = libraryIsAuthorized() ? libraryService.channels : []
            let allowed = Set(channels.map(\.id))
            let programs = allowed.isEmpty ? [] : try libraryService.programmes(
                channelIDs: channelIDs.intersection(allowed), from: range.start, to: range.end
            )
            try imports.setGeneratedCatalog(channels: channels, programs: programs, into: model)
            libraryGuideIssue = nil
        } catch {
            libraryGuideIssue = (error as? LibraryChannelError) ?? .storageFailed
            do {
                try imports.setGeneratedCatalog(channels: [], programs: [], into: model)
            } catch {
                sourceApplicationFailed = true
                playback.stop()
                multiview.stop()
                HandoffDiagnostics.emit("LIVE_TV event=libraryCatalogRetirementFailed")
            }
        }
        playback.validateAuthorization()
        multiview.validateAuthorization()
        updatePlaybackAvailability()
    }

    private func requestCatalogRefresh() {
        pendingServerRefresh = true
        reloadRequest &+= 1
    }

    private func publishHomeSnapshot() {
        guard let homeModel, let homeAuthorizationID, homeModel.profileID == profileID,
              isProfileAuthorized(), !sourceApplicationFailed,
              loadedRequest == reloadRequest,
              let configuration = sources?.configuration,
              let authorization = try? sourceAuthority.authorization(configuration: configuration),
              authorization.identity == appliedSourceAuthorizationID else { return }
        homeModel.publish(HomeLiveTVCatalogProjection.snapshot(
            model: model, imports: imports, profileID: profileID, authorization: authorization,
            serverAuthorizationID: homeAuthorizationID, serverProvider: serverProviderResolver
        ))
    }

    private var spokenSelectionID: UUID? {
        guard let request = homeModel?.spokenRequest, isActive, scenePhase == .active,
              loadedRequest == reloadRequest, !needsPreviewChoice, sheet == nil else { return nil }
        return request.id
    }

    private func handleSpokenSelection(_ id: UUID) async {
        guard let homeModel, let request = homeModel.spokenRequest, request.id == id else { return }
        do {
            func authorized() throws -> LiveTVSourceAuthorization {
                try Task.checkCancellation()
                guard spokenSelectionID == id, request.authorization == serverAuthorizationID,
                      homeModel.profileID == profileID, isProfileAuthorized(), activity.acceptsInteraction,
                      allowsPlayback, !sourceApplicationFailed, !multiview.isEnabled, multiviewSelection == nil,
                      model.preferencesIssue == nil, let configuration = sources?.configuration,
                      let authorization = try? sourceAuthority.authorization(configuration: configuration),
                      authorization.identity == appliedSourceAuthorizationID else { throw AppError.accessRestricted }
                return authorization
            }
            let access = try authorized()
            let revision = model.catalogRevision
            let choices = HomeLiveTVCatalogProjection.spokenChannels(
                name: request.name, source: request.source, model: model, imports: imports, profileID: profileID,
                authorization: access, serverAuthorizationID: serverAuthorizationID, serverProvider: serverProviderResolver
            )
            let selection = try await SpokenMedia.chooseMatch(choices, choose: request.choose) {
                "\($0.displayNumber) · \($0.name) · \($0.sourceName)"
            }
            let current = try authorized()
            guard revision == model.catalogRevision, HomeLiveTVCatalogProjection.accepts(
                selection.route, model: model, imports: imports, profileID: profileID, authorization: current,
                serverAuthorizationID: serverAuthorizationID, serverProvider: serverProviderResolver
            ) else { throw AppError.accessRestricted }
            try request.beforeTune()
            tune(selection.route.channelID)
            homeModel.finishChannel(id)
        } catch { homeModel.finishChannel(id, error: error) }
    }

    private func handleHomeSelection() {
        guard let homeModel, let request = homeModel.pendingRequest, isActive else { return }
        guard isProfileAuthorized(), request.route.profileID == profileID else {
            homeModel.cancelRequest()
            return
        }
        guard loadedRequest == reloadRequest, !sourceApplicationFailed,
              scenePhase == .active, activity.acceptsInteraction, !needsPreviewChoice,
              sheet == nil, allowsPlayback else { return }
        guard let homeAuthorizationID, let configuration = sources?.configuration,
              let authorization = try? sourceAuthority.authorization(configuration: configuration),
              authorization.identity == appliedSourceAuthorizationID,
              HomeLiveTVCatalogProjection.accepts(
                request.route, model: model, imports: imports, profileID: profileID,
                authorization: authorization, serverAuthorizationID: homeAuthorizationID,
                serverProvider: serverProviderResolver
              ) else {
            _ = homeModel.consume(request)
            return
        }
        guard homeModel.consume(request) else { return }
        tune(request.route.channelID)
    }

    private var catalogActivation: LiveTVCatalogActivation {
        LiveTVCatalogActivation(
            isActive: isActive, hasBeenActive: hasBeenActive,
            preloadsCatalog: preloadsCatalog, isAuthorized: isProfileAuthorized(),
            storageAvailable: catalogStorageAvailable
        )
    }

    private var loadsCatalog: Bool { catalogActivation.loadsCatalog }

    private func reloadCatalog() async {
        #if DEBUG && os(tvOS)
        LiveTVOpenTrace.mark("view.reloadCatalogEntry")
        #endif
        recordSourceDiagnostics(.guideReload)
        defer { recordSourceDiagnostics(.guideReloaded) }
        guard loadsCatalog, isProfileAuthorized(), loadedRequest != reloadRequest else { return }
        installCatalogHooks()
        let request = reloadRequest
        interruptedRequest = nil
        if let sources {
            sources.reload()
            guard sources.hasLoaded, applySourceConfiguration() else {
                playback.validateAuthorization()
                return
            }
        }
        async let enrolled = enrollAuthorizedServers()
        let result = await imports.reload(into: model, forceServerRefresh: pendingServerRefresh)
        let added = await enrolled
        guard !Task.isCancelled, request == reloadRequest, isProfileAuthorized() else { return }
        guard result != .cancelled else { interruptedRequest = request; return }
        if !added.isEmpty, let sources {
            sources.reload()
            guard sources.hasLoaded, applySourceConfiguration() else { return }
            let result = await imports.reloadServers(into: model, forceRefresh: false)
            guard !Task.isCancelled, request == reloadRequest, isProfileAuthorized() else { return }
            guard result != .cancelled else { interruptedRequest = request; return }
        }
        if !Task.isCancelled, request == reloadRequest {
            loadedRequest = request
            pendingServerRefresh = false
            imports.saveLastSeen(from: model)
        }
    }

    private func enrollAuthorizedServers() async -> [String] {
        guard let sourceStore, sources?.hasLoaded == true, isProfileAuthorized(),
              !serverChoices.isEmpty else { return [] }
        return await enrollment.refresh(
            choices: serverChoices, resolver: serverProviderResolver,
            store: sourceStore,
            suppressedAccountIDs: { try enrollmentSuppression.suppressedAccountIDs() },
            isAuthorized: isProfileAuthorized, diagnosticProfileID: profileID
        )
    }

    private func recordSourceDiagnostics(_ event: LiveTVSourceDiagnostics.Event) {
        LiveTVSourceDiagnostics.shared.record(
            event, identities: [.profile: profileID],
            counts: [
                .channels: model.channels.count, .playlists: sources?.configuration.playlists.count ?? 0,
                .servers: sources?.configuration.servers.count ?? 0, .choices: serverChoices.count
            ],
            flags: [
                .active: isActive, .authorized: isProfileAuthorized(), .loading: isInitialCatalogLoading,
                .failed: sourceApplicationFailed, .present: sources?.hasLoaded == true,
                .current: loadedRequest == reloadRequest, .cancelled: Task.isCancelled,
                .sheet: sheet != nil, .sceneActive: scenePhase == .active
            ]
        )
    }

    @discardableResult
    private func applySourceConfiguration() -> Bool {
        guard let sources, sources.hasLoaded else { return false }
        do {
            let authorization = try sourceAuthority.authorization(configuration: sources.configuration)
            try imports.applyConfiguration(authorization.filtering(sources.configuration), into: model)
            appliedSourceAuthorizationID = authorization.identity
            playback.validateAuthorization()
            multiview.validateAuthorization()
            sourceApplicationFailed = false
            updatePlaybackAvailability()
            return true
        } catch {
            sourceApplicationFailed = true
            externalPlayback = nil
            multiview.setActive(false)
            playback.stop()
            updatePlaybackAvailability()
            return false
        }
    }

    private func refreshSourceAuthority() {
        guard let sources else { return }
        let previousConfiguration = sources.configuration
        sources.reload()
        guard sources.hasLoaded else {
            sourceApplicationFailed = true
            updatePlaybackAvailability()
            return
        }
        let previous = appliedSourceAuthorizationID
        guard applySourceConfiguration() else { return }
        if previous != appliedSourceAuthorizationID || previousConfiguration != sources.configuration {
            loadedRequest = nil
            reloadRequest &+= 1
        }
    }

    private func browseToolbar(_ layout: LiveTVPreviewLayout) -> some View {
        LiveTVBrowseToolbar(
            model: model, active: $controlsActive,
            focusRequest: toolbarFocusRequest,
            compact: layout.contentFrame.width < 650,
            isSearching: isSearching,
            search: { if isSearching { closeSearch() } else { openSearch() } },
            filters: { sheet = .filters },
            multiviews: multiviewSelection == nil ? { sheet = .multiviewFavorites } : nil
        )
        .modifier(LiveTVMultiviewGuideExit(
            cancel: multiviewSelection == nil ? nil : finishMultiviewSelection))
        .liveTVFocusGate(blocksBrowseControls)
    }

    private func browsingContent(_ layout: LiveTVPreviewLayout) -> some View {
        browsingLayout(layout)
            .environment(\.liveTVGlassLayout, layout.glass)
    }

    private func browsingLayout(_ layout: LiveTVPreviewLayout) -> some View {
        LiveTVBrowseLayout(
            layout: layout, extendsGuideToEdges: !isSearching
        ) {
            browsingHeader(layout)
        } sidebar: {
            if !Self.hidesCategorySidebar {
                browsingSidebar
            }
        } guide: {
            VStack(spacing: LiveTVLayout.toolbarGuideGap) {
                if layout.availableSidebarWidth == 0 {
                    browseToolbar(layout)
                }
                if isSearching {
                    searchScopePicker
                    searchResults(closeSearch: closeSearch, layout: layout)
                } else if showsChannelList {
                    channelList(layout)
                } else {
                    guideBrowser(
                        closeSearch: closeSearch,
                        leadingExit: !Self.hidesCategorySidebar && layout.availableSidebarWidth > 0
                            && categorySidebarCollapsed ? revealCategories : nil
                    )
                    .liveTVFocusGate(usesNativeFullscreen && controlsActive && !categorySidebarCollapsed)
                }
            }
        }
    }

    @ViewBuilder
    private var browsingSidebar: some View {
        Group {
            if isInitialCatalogLoading {
                LiveTVLoadingSidebar()
            } else {
                LiveTVBrowseSidebar(
                    model: model, configuration: browseConfiguration, active: $controlsActive,
                    lastFocusedControl: $sidebarLastFocusedControl,
                    focusRequest: toolbarFocusRequest, isSearching: isSearching,
                    categoryFocusRequest: categoryFocusRequest,
                    restoresCategoryFocus: sidebarRestoresCategoryFocus,
                    isRevealing: categorySidebarRevealing,
                    search: { if isSearching { closeSearch() } else { openSearch() } },
                    enterGuide: enterGuide,
                    selectSource: selectBrowseSource,
                    addSource: { sheet = .addSource },
                    selectCategory: { showCategory($0, enteringGuide: false) },
                    multiviews: multiviewSelection == nil ? { sheet = .multiviewFavorites } : nil,
                    manageChannels: multiviewSelection == nil ? { sheet = .organization } : nil
                )
                .modifier(LiveTVMultiviewGuideExit(
                    cancel: multiviewSelection == nil ? nil : finishMultiviewSelection))
            }
        }
        .liveTVFocusGate(blocksBrowseControls)
        .liveTVFocusGate(!controlsActive && !model.guideChannels.isEmpty)
    }

    @ViewBuilder
    private func browsingHeader(_ layout: LiveTVPreviewLayout) -> some View {
        ZStack(alignment: .bottomLeading) {
            LiveTVGuideHeroSlot(selection: heroSelection) {
                let channel = heroChannel, program = heroProgram
                return LiveTVPreviewHero(
                    channel: channel, program: program, layout: layout,
                    watch: { if let id = heroChannel?.id { tune(id) } },
                    watchTitle: multiviewSelection?.title,
                    isLoading: isInitialCatalogLoading,
                    activityLabel: previewActivity?.channelID == channel?.id ? previewActivity?.label : nil,
                    glass: glassHeroInputs(channel: channel, program: program)
                )
            }
            .opacity(isSearching ? 0 : 1)
            .allowsHitTesting(!isSearching)
            .accessibilityHidden(isSearching)
            .disabled(blocksBrowseControls || heroHoldsBackFocus)
        }
        .frame(height: layout.heroHeight, alignment: layout.heroAlignment)
        if let multiviewSelection {
            LiveTVMultiviewGuideSelectionHeader(
                selection: multiviewSelection, cancel: finishMultiviewSelection)
        }
        if !isSearching {
            LiveTVGuideHeroSlot(selection: heroSelection) {
                Group {
                    if heroIsGuideOnly {
                        Text("Guide only · This server's Live TV playback mode isn't supported yet.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            }
        }
        if blockedPlaylistCount > 0 && !isSearching {
            Text("Some IPTV sources need parental approval in Sources.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
        }
        if let issue = libraryGuideIssue ?? libraryIssue, !isSearching {
            HStack {
                Text(issue.message)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                if let reloadLibrary {
                    Button("Retry Plozz channels", action: reloadLibrary)
                        .buttonStyle(LiveTVButtonStyle())
                }
            }
            if let pendingScanOfferSourceID, !isSearching {
                LiveTVScanImportOffer(
                    coordinator: scanBinding.coordinator, sourceID: pendingScanOfferSourceID,
                    skip: { self.pendingScanOfferSourceID = nil }
                )
            }
        }
    }

    private func guideBrowser(
        closeSearch: @escaping () -> Void, leadingExit: (() -> Void)? = nil
    ) -> some View {
        LiveTVBrowser(
            model: model, imports: imports,
            lineupNotice: model.favoriteFilters.selectedFilter.flatMap { lineup.missingCountryNoticeResource(forTagIDs: $0.tagIDs) },
            selection: heroSelection,
            railActive: $controlsActive, hasFocus: $guideHasFocus,
            topRequest: topRequest, topRequestMovesFocus: topRequestMovesFocus, nowRequest: nowRequest, guideOffset: $guideOffset,
            timeAnchor: $timeAnchor, timelineOffset: $timelineOffset,
            restoreFocusRequest: preview.focusRestoreRequest,
            isPresented: isActive && isGuidePresented && sheet == nil,
            isBehindPlayer: isActive && presentsExpandedPlayer,
            isRestoringFocus: preview.isRestoringGuideFocus,
            restoresPlaybackFocus: preview.restoresPlaybackFocus, guideFocusMayScroll: preview.guideFocusMayScroll,
            watchOrigin: preview.watchOrigin,
            focusRestored: {
                preview.completeGuideFocusRestore($0, focusedChannelID: selectedChannelID)
            },
            tune: { tune($0.channelID, origin: $0) }, replay: guideReplay,
            details: { sheet = .program($0) }, openControls: openSearch,
            openSources: { sheet = .sources }, openGuideTime: { sheet = .guideTime },
            openToolbar: usesNativeFullscreen && !isSearching && multiviewSelection == nil
                && !hasPendingWatch ? nil : {
                let toHeading = guideLeadingExit(fallback: nil)
                switch LiveTVPrototypeGuideBrowseBack.resolve(
                    hasPendingWatch: hasPendingWatch,
                    isRestoringFocus: preview.isRestoringGuideFocus, isSearching: isSearching,
                    isSelectingMultiview: multiviewSelection != nil, headingAvailable: toHeading != nil
                ) {
                case .cancelWatch: cancelPendingWatch()
                case .ignore: break
                case .closeSearch: closeSearch()
                case .finishMultiviewSelection: finishMultiviewSelection()
                case .focusHeading:
                    TVBackDiagnostics.notice("guide back: guide -> heading")
                    toHeading?()
                case .focusToolbar:
                    controlsActive = true
                    sidebarRestoresCategoryFocus = false
                    categorySidebarCollapsed = false
                    toolbarFocusRequest &+= 1
                }
            },
            isLoading: isInitialCatalogLoading,
            loadFailed: interruptedRequest == reloadRequest || imports.catalogPhase == .failed || libraryIssue != nil || libraryGuideIssue != nil,
            reload: { reloadLibrary?(); requestCatalogRefresh() },
            openChannelManagement: { sheet = .organization },
            selectionAction: multiviewSelection?.title,
            selectedChannelIDs: multiviewSelection == nil ? [] : Set(multiview.panes.compactMap { $0.channel?.id }),
            libraryCatalog: libraryCatalogRevision,
            loadLibraryGuide: publishLibraryGuide,
            openLibraryItem: onOpenTitle == nil ? nil : openLibraryItem,
            leadingExit: guideLeadingExit(fallback: leadingExit),
            topExit: guideTopExit,
            plateRequest: guidePlateRequest,
            previewChannel: previewChannelSelection,
            onChannelSelect: glassChannelSelect,
            onProgramRemind: guideProgramRemind
        )
        .environment(\.liveTVGuideDensity, guideDensity)
        .environment(\.liveTVRulerShowsLeadingTime,
                     isSearching || PrototypeGlassHeading.captionLeavesFirstTime(glassHeadingTitle, glass: glassLayout))
    }

    private var guideProgramRemind: ((LiveTVChannel, LiveTVProgram) -> Void)? {
        guard LiveTVReminders.isAvailable else { return nil }
        return { _, program in remind(program) }
    }

    private var sheetRemind: ((LiveTVProgram) -> Void)? {
        nil
    }

    private func remind(_ program: LiveTVProgram) {
        guard LiveTVProgramPhase(program: program, now: model.now) == .upcoming else { return }
        switch model.reminders.select(program) {
        case .needsSetup:
            reminderSetupProgram = program
            glassTransition(.openReminderSetup(channelID: program.channelID, programID: program.id))
        case let .changed(change):
            announceReminder(change, for: program)
        }
    }

    private func turnOnReminders() {
        guard let program = reminderSetupProgram else {
            closeReminderSetup()
            return
        }
        let change = model.reminders.turnOn(setting: program)
        closeReminderSetup()
        announceReminder(change, for: program)
    }

    private func closeReminderSetup() {
        glassTransition(.back)
    }

    private func announceReminder(_ change: LiveTVReminders.Change, for program: LiveTVProgram) {
        let toast = LiveTVReminderToast.make(for: change, entry: .init(program), locale: locale, timeZone: timeZone)
        statusPresenter?.present(icon: toast.icon, text: toast.text)
    }

    private var glassChannelSelect: ((LiveTVChannel) -> Void)? {
        { channel in
            infoOpenedFromButton = false
            infoProgramID = nil
            glassTransition(.openRightPanel(channelID: channel.id))
        }
    }

    private var previewChannelSelection: ((LiveTVGuideRowID) -> Void)? {
        nil
    }

    private var guidePlateRequest: Binding<PrototypeGuidePlateRequest?>? {
        if isSearching || glassPresentation.trapsFocus { return nil }
        return $horizontalPlateRequest
    }

    private func guideLeadingExit(fallback: (() -> Void)?) -> (() -> Void)? {
        guard LiveTVPrototypeBackAction.canReachHeading(
            guideFocused: guideHasFocus, hasPlate: guidePlateRequest != nil,
            holdingEntryFocus: heroHoldsBackFocus, blocked: blocksBrowseControls || isSearching || glassPresentation.trapsFocus
        ) else { return nil }
        return { menuRowFocus = menuRowEntryStop }
    }

    private var guideTopExit: (() -> Void)? {
        guideLeadingExit(fallback: nil)
    }

    private func revealCategories() {
        guard activity.acceptsInteraction, !isSearching, !preview.isRestoringGuideFocus,
              sheet == nil, !needsPreviewChoice else { return }
        sidebarRestoresCategoryFocus = true
        categoryFocusRequest &+= 1
        let request = categoryFocusRequest
        categorySidebarRevealing = true
        withAnimation(reduceMotion ? nil : LiveTVLayout.sidebarAnimation, completionCriteria: .removed) {
            categorySidebarCollapsed = false
            controlsActive = true
        } completion: {
            guard categoryFocusRequest == request, controlsActive, !categorySidebarCollapsed,
                  sidebarRestoresCategoryFocus, activity.acceptsInteraction,
                  !isSearching, sheet == nil, !needsPreviewChoice else { return }
            categorySidebarRevealing = false
        }
    }

    private var searchScopePicker: some View {
        HStack(spacing: 14) {
            PrototypeSearchMenu(
                items: [(value: .all, title: "All"), (value: .channels, title: "Channels"), (value: .programs, title: "Programs")],
                selection: $searchScope, accessibilityIdentifier: "live-tv-search-scope")
            if searchScope != .channels {
                PrototypeSearchMenu(
                    items: [(value: true, title: "Include 24/7"), (value: false, title: "Hide 24/7")],
                    selection: Binding(get: { model.searchIncludesLoopChannels }, set: { model.searchIncludesLoopChannels = $0 }),
                    accessibilityIdentifier: "live-tv-search-loops")
            }
        }
        .onChange(of: searchScope) { _, scope in
            focusedProgram = nil
            playback.focus(nil)
            if scope == .channels { model.setSearchGuide(nil) }
        }
    }

    private var searchWindow: Binding<LiveTVSearchWindow> {
        Binding(
            get: { searchWindowChoice ?? LiveTVSearchPhrase(model.query).window ?? .standard },
            set: { searchWindowChoice = $0 }
        )
    }

    private func searchGuide(includesNamedChannels: Bool, closeSearch: @escaping () -> Void) -> some View {
        guideBrowser(closeSearch: closeSearch)
        .searchGuideUpdates(
            model: model, imports: imports, query: model.query, window: searchWindow.wrappedValue,
            includesNamedChannels: includesNamedChannels)
        .onChange(of: LiveTVSearchPhrase(model.query).window) { _, _ in
            searchWindowChoice = nil
        }
    }

    private func channelList(_ layout: LiveTVPreviewLayout) -> some View {
        LiveTVGlassChannelList(
            channels: model.visibleChannels, model: model, layout: layout, selection: heroSelection,
            hasFocus: $guideHasFocus, plateRequest: guidePlateRequest, exit: guideTopExit, hasCaptionBand: !isSearching,
            watch: { tune($0.id, origin: LiveTVGuideRowID(channelID: $0.id)) }
        )
        .task(id: preview.focusRestoreRequest) { await restoreChannelListFocus(preview.focusRestoreRequest) }
    }

    private func restoreChannelListFocus(_ request: Int) async {
        guard preview.isRestoringGuideFocus else { return }
        for _ in 0..<10 where !guideHasFocus && !model.visibleChannels.isEmpty {
            guidePlateRequest?.wrappedValue = .lastFocusedItem
            try? await LiveTVTimer.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
        }
        preview.completeGuideFocusRestore(request, focusedChannelID: selectedChannelID)
    }

    @ViewBuilder
    private func searchResults(closeSearch: @escaping () -> Void, layout: LiveTVPreviewLayout) -> some View {
        if model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Color.clear
        } else if searchScope != .channels {
            searchGuide(includesNamedChannels: searchScope == .all, closeSearch: closeSearch)
        } else {
            VStack(alignment: .leading, spacing: LiveTVLayout.smallGap) {
                if !model.matchingCategories.isEmpty {
                    LiveTVCategorySearchResults(categories: model.matchingCategoryResults) { category in
                        guard model.matchingCategories.contains(category) else { return }
                        pendingSearchCategory = category
                        closeSearch()
                    }
                }
                guideBrowser(closeSearch: closeSearch)
            }
        }
    }

    private var hidesAppNavigation: Bool {
        if multiview.isEnabled { return isActive }
        if isActive, glassPresentation.hidesAppSidebar(isPlaying: isPlayingBehindGuide) { return true }
        if isActive, guideIdle.isFaded { return true }
        return preview.suppressesNavigation(isActive: isActive, isSearching: isSearching)
    }

    private var showingMultiview: Bool { multiview.isEnabled && multiviewSelection == nil }
    private var usesMultiviewLayout: Bool {
        showingMultiview || (isMultiviewWorkspace && multiview.panes.count > 1)
    }
    private var isMultiviewWorkspace: Bool {
        multiview.isEnabled
    }
    private var isGuidePresented: Bool { !showingMultiview && !presentsExpandedPlayer }

    private var holdsGuideForFirstFrame: Bool {
        LiveTVFirstFrameHold.holdsGuide(
            isExpanded: preview.isExpanded, isMultiview: multiview.isEnabled,
            playerRevealed: revealedExpandedPlayer,
            preparationID: playback.preparation.current?.id, framedPreparationID: framedPreparationID)
    }

    private var presentsExpandedPlayer: Bool { preview.isExpanded && !holdsGuideForFirstFrame }

    private var hasPendingWatch: Bool { playback.pendingWatchChannelID != nil || holdsGuideForFirstFrame }

    private func cancelPendingWatch() {
        if holdsGuideForFirstFrame {
            leavePlaybackForGuide()
        } else {
            playback.cancelWatch()
        }
    }

    private func beginMultiviewSelection(_ selection: LiveTVMultiviewSelection) {
        guard activity.acceptsInteraction, multiview.isEnabled else { return }
        multiviewSelection = selection
        returnToGuide()
        if !preview.isRestoringGuideFocus { enterGuide() }
    }

    private func finishMultiviewSelection() {
        preview.completeGuideFocusRestore(preview.focusRestoreRequest, focusedChannelID: selectedChannelID)
        controlsActive = false
        multiviewSelection = nil
        finishSinglePictureMultiview()
    }

    private func toggleMultiviewFavorite() {
        if let favorite = model.favoriteMultiviews.first(where: multiview.matches) {
            if model.removeMultiviewFavorite(favorite.id) { TouchFeedback.shared.emit(.confirmation) }
        } else if let favorite = multiview.favoriteSnapshot() {
            if model.saveMultiviewFavorite(favorite) { TouchFeedback.shared.emit(.confirmation) }
        } else {
            multiviewFavoriteIssue = "Wait for the channels to load before saving this Multiview."
        }
    }

    private func restoreMultiviewFavorite(_ favorite: LiveTVMultiviewFavorite) {
        guard activity.acceptsInteraction else { return }
        guard multiview.restore(favorite, from: model.channels),
              let first = favorite.channelIDs.first else { return }
        updatePlaybackAvailability()
        preview.watch(first)
        finishSinglePictureMultiview()
    }

    private var blocksBrowseControls: Bool {
        if !preview.hasRequestedInitialGuideFocus, !guideHasFocus, menuRowFocus == nil,
           model.guideChannels.first != nil || imports.catalogPhase == .idle || imports.catalogPhase == .loading {
            return true
        }
        return preview.isRestoringGuideFocus
    }

    private var heroHoldsBackFocus: Bool {
        !heroAcceptsFocus && imports.catalogPhase == .loading && !model.guideChannels.isEmpty
    }

    private func focusInitialChannelIfNeeded() {
        if startsWithCategories, !Self.hidesCategorySidebar, preview.requestInitialCategoryFocus(
            isActive: isActive, hasOverlay: isSearching || sheet != nil || needsPreviewChoice
        ) {
            controlsActive = true
            sidebarRestoresCategoryFocus = true
            categoryFocusRequest &+= 1
            return
        }
        guard let row = preview.requestInitialGuideFocus(
            isActive: isActive, hasOverlay: isSearching || sheet != nil || needsPreviewChoice,
            preferredRow: selectedRowID ?? imports.restoredGuideViewport.map { $0.focus ?? $0.anchor }
        ) else { return }
        selectedRowID = row
        selectedChannelID = row.channelID
        focusedProgram = nil
        controlsActive = false
        initialFocusGoesToHeading = true
    }

    private static var hidesCategorySidebar: Bool {
        true
    }

    private var hasMountedPicture: Bool {
        playback.preparation.current != nil || playback.pendingWatchChannelID != nil
            || multiview.panes.contains { $0.preparation.current != nil }
    }

    private var hasPictureFrame: Bool {
        guard let framedPreparationID else { return false }
        return playback.preparation.current?.id == framedPreparationID
            || multiview.panes.contains { $0.preparation.current?.id == framedPreparationID }
    }

    private var guideGlassLayout: LiveTVGlassLayout {
        showsChannelList && !isSearching ? glassLayout.withChannelList() : glassLayout
    }

    private var showsChannelList: Bool {
        guard multiviewSelection == nil else { return false }
        return LiveTVGuideDisplay.shown(
            preferred: preferredGuideDisplay, hasNoGuide: imports.guideAvailability == .none) == .channelList
    }

    private var hasGuideSheetContent: Bool {
        showsChannelList ? !model.visibleChannels.isEmpty : !model.guideRowIDs.isEmpty
    }

    private var usesGuideSheet: Bool {
        var sdkHasLiquidGlass = false
        if #available(tvOS 26.0, *) { sdkHasLiquidGlass = true }
        return PrototypePlayingGlass.usesSDKGlass(
            hasPicture: hasPictureFrame && !playsInCorner, isMultiview: multiview.isEnabled, reduceTransparency: reduceTransparency,
            increasedContrast: colorContrast == .increased, sdkHasLiquidGlass: sdkHasLiquidGlass)
    }

    private var showsIdleBackdrop: Bool {
        PrototypePlayingGlass.showsIdleBackdrop(
            guideVisible: gradientEnabled && isGuidePresented && showsGuideFrost && !isSearching && hasGuideSheetContent,
            hasMountedPicture: hasMountedPicture && !playsInCorner,
            retainingPicture: !playsInCorner && multiview.panes.contains { $0.preparation.retainedForReplacement != nil })
    }

    private var isGuideOpen: Bool { isActive && isGuidePresented && scenePhase != .background }

    private var showsGuideFrost: Bool {
        PrototypePlayingGlass.showsGuideFrost(
            isMultiview: multiview.isEnabled, reduceTransparency: reduceTransparency,
            increasedContrast: colorContrast == .increased)
    }

    private func requestPlateFromMenuRow(_ request: PrototypeGuidePlateRequest) {
        guard isActive, isGuidePresented, sheet == nil, !preview.isRestoringGuideFocus,
              guidePlateRequest != nil, pinnedSidebarInteraction?.railIsExpanded != true else { return }
        controlsActive = false
        horizontalPlateRequest = request
    }

    private var menuRowEntryStop: LiveTVMenuRowItem {
        let actions = LiveTVHeroActions(
            program: heroProgram, isPlayingChannel: heroChannel?.id != nil && heroChannel?.id == model.playingChannelID,
            now: model.now)
        return LiveTVMenuRowNavigation.items(
            hasChannel: heroChannel != nil,
            showsMultiview: actions.showsMultiview && multiviewSelection == nil,
            primary: actions.primary,
            watchIsEnabled: heroChannel?.eventSlot?.isIdle != true
        ).first ?? .smartGuide
    }

    private func glassHeroInputs(
        channel: LiveTVChannel?, program heroProgram: LiveTVProgram?
    ) -> PrototypeGlassHeroInputs {
        let channelID = channel?.id
        return PrototypeGlassHeroInputs(
            headingTitle: glassHeadingTitle,
            isFiltered: model.selectedFavoriteFilterID != nil || model.category != nil,
            isHeadingOpen: glassPresentation.showsFilterList || glassPresentation == .favouriteFilters || glassPresentation == .lineup,
            openHeading: { glassTransition(.toggleQuickMenu) },
            openSearch: { openSearch() },
            reportSmartGuideFrame: { smartGuideFrame = $0 },
            focusScope: glassFocusScope,
            prefersFocus: glassReturnsFocusToHeading,
            navigation: .init(
                focus: $menuRowFocus,
                openSidebar: pinnedSidebarInteraction.map { interaction in { interaction.requestOpen() } },
                requestPlate: requestPlateFromMenuRow
            ),
            isPlaying: channelID != nil && channelID == model.playingChannelID,
            now: model.now,
            isFavorite: channelID.map { model.favoriteIDs.contains($0) } ?? false,
            toggleFavorite: { if let channelID { model.toggleFavoriteWithFeedback(channelID) } },
            multiview: multiviewSelection == nil ? { presentSheetAfterGlassCloses(.multiviewFavorites) } : nil,
            info: {
                if let channelID {
                    infoOpenedFromButton = true
                    infoProgramID = heroProgram.flatMap {
                        $0.channelID == channelID && LiveTVProgramPhase(program: $0, now: model.now) == .upcoming ? $0.id : nil
                    }
                    glassTransition(.openRightPanel(channelID: channelID))
                }
            },
            hasReminder: heroProgram.map { model.reminders.contains(channelID: $0.channelID, programID: $0.id) } ?? false,
            glassBacking: usesGuideSheet,
            hidesDetails: showsChannelList,
            awaitsListings: heroProgram == nil && channel.map {
                let state = imports.gapState(for: $0)
                return state == .loading || state == .unrequested
            } ?? false
        )
    }

    @ViewBuilder
    private func glassPresentationLayer(canvas: CGSize) -> some View {
        ZStack {
            LiveTVPrototypeGlassScrim(dimming: glassPresentation.dimming(isPlaying: isPlayingBehindGuide), reduceTransparency: reduceTransparency)
            glassPanel(canvas: canvas)
        }
        .frame(width: canvas.width, height: canvas.height)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: glassPresentation.dimming(isPlaying: isPlayingBehindGuide))
    }

    @ViewBuilder
    private func glassPanel(canvas: CGSize) -> some View {
        switch glassPresentation {
        case .none, .rail:
            EmptyView()
        case .favouriteFilters:
            let scale = glassLayout.uiScale
            let top = (PrototypeGlassHeading.centerY(glassLayout) - glassLayout.ui(54.5 - PrototypeGlassHeading.height / 2)) / scale
            let size = LiveTVGlassFavouriteFiltersPlan.size(rowCount: model.favoriteFilterList.count, maxHeight: canvas.height / scale - top - 30)
            LiveTVGlassUnitScale(scale: scale) {
                LiveTVGlassFavouriteFiltersPage(
                    model: model, top: top, canvasHeight: canvas.height / scale, preferredFocusID: filtersPageFocusID,
                    onNew: {
                        filtersPageFocusID = LiveTVGlassFavouriteFiltersPlan.newRowID
                        glassTransition(.openTagPicker(editing: nil))
                    },
                    onEdit: { id in
                        filtersPageFocusID = id
                        glassTransition(.openTagPicker(editing: id))
                    },
                    onBack: { glassTransition(.back) })
            }
            .position(x: glassLayout.headingLeadingX - glassLayout.ui(16) + size.width * scale / 2, y: top * scale + size.height * scale / 2)
            .frame(width: canvas.width, height: canvas.height)
        case .lineup:
            let scale = glassLayout.uiScale
            let margin = LiveTVGlassTagSheetMetrics.margin
            let size = LiveTVGlassTagSheetMetrics.size(canvas: canvas, scale: scale)
            LiveTVGlassUnitScale(scale: scale) {
                LiveTVGlassLineupSheet(state: lineup, size: size, onApply: applyGlassLineup, onBack: backFromGlassLineup)
            }
            .position(x: margin + size.width * scale / 2, y: margin + size.height * scale / 2)
            .frame(width: canvas.width, height: canvas.height)
        case let .tagPicker(editing, _):
            let scale = glassLayout.uiScale
            let margin = LiveTVGlassTagSheetMetrics.margin
            let size = LiveTVGlassTagSheetMetrics.size(canvas: canvas, scale: scale)
            LiveTVGlassUnitScale(scale: scale) {
                LiveTVGlassTagPicker(
                    model: model, size: size, editingID: editing,
                    onSave: { saveGlassFilter($0, name: $1, editing: editing) },
                    onDelete: editing.map { id in { deleteGlassFilter(id) } },
                    onBack: { glassTransition(.back) })
            }
            .position(x: margin + size.width * scale / 2, y: margin + size.height * scale / 2)
            .frame(width: canvas.width, height: canvas.height)
        case .quickMenu, .filterOptions, .filterMove:
            filterListPanel(canvas: canvas)
        case let .rightPanel(channelID):
            if let content = glassChannelPanelContent(channelID) {
                LiveTVGlassChannelPanel(
                    content: content,
                    canvasHeight: canvas.height,
                    onWatch: { glassTransition(.close); tune(channelID) },
                    onMultiview: { presentSheetAfterGlassCloses(.multiviewFavorites) },
                    onToggleFavorite: { model.toggleFavoriteWithFeedback(channelID) },
                    onChangeLogo: content.canChangeLogo ? {
                        guard let channel = model.channel(id: channelID) else { return }
                        presentSheetAfterGlassCloses(.changeLogo(channel))
                    } : nil,
                    onRemind: content.reminder == nil ? nil : {
                        if let program = glassInfoPrograms(channelID).headline { remind(program) }
                    },
                    onWatchFromStart: content.canWatchFromStart ? {
                        guard let program = model.currentProgram(for: channelID) else { return }
                        glassTransition(.close)
                        tune(channelID, origin: model.guideRow(for: channelID), archiveProgram: program)
                    } : nil,
                    onGuideTime: content.offersGuideTime ? { presentSheetAfterGlassCloses(.guideTime) } : nil,
                    onClose: { glassTransition(.back) },
                    lastControl: infoPanelControl
                )
                .padding(.trailing, glassLayout.panelMargin)
                .frame(width: canvas.width, height: canvas.height, alignment: .trailing)
            }
        case .reminderSetup:
            let scale = glassLayout.uiScale
            LiveTVGlassUnitScale(scale: scale) {
                LiveTVGlassReminderSetupSheet(
                    lead: model.reminders.lead, action: model.reminders.action,
                    onCycleLead: { model.reminders.cycleLead() }, onCycleAction: { model.reminders.cycleAction() },
                    onTurnOn: turnOnReminders, onNotNow: { glassTransition(.back) })
            }
            .frame(width: canvas.width, height: canvas.height, alignment: .center)
        }
    }

    private func glassTransition(_ event: LiveTVPrototypeGlassEvent) {
        if let interaction = pinnedSidebarInteraction, glassPresentation == .rail, event != .railOpened, event != .railClosed,
           !interaction.railIsExpanded {
            TVBackDiagnostics.notice("glass stale rail cleared before \(String(describing: event))")
            glassPresentation = .none
        }
        let previous = glassPresentation
        var event = event
        if event == .back, previous == .quickMenu, case let .infoPanel(channelID)? = smartGuideHoldReturn {
            event = .returnToRightPanel(channelID: channelID)
        }
        let canPresent = event == .holdSelect ? holdCanPresent : glassCanPresent
        guard let next = previous.applying(event, canPresent: canPresent) else {
            if let reason = previous.dropReason(of: event, canPresent: canPresent) {
                TVBackDiagnostics.notice("event=glassInputDropped reason=\(reason) input=\(String(describing: event)) state=\(String(describing: previous)) active=\(isActive) sheet=\(sheet != nil) expandedPicture=\(preview.isExpanded) multiview=\(multiview.isEnabled) intro=\(showsPreviewIntroduction)")
            }
            return
        }
        if case .openRightPanel = event { infoPanelControl.control = nil }
        if event == .holdSelect {
            smartGuideHoldReturn = .resolve(
                presentation: previous, guideHasFocus: guideHasFocus, menuRowFocus: menuRowFocus, isSearching: isSearching)
        }
        let holdReturn = event == .back ? smartGuideHoldReturn : nil
        if !next.isSmartGuideList { smartGuideHoldReturn = nil }
        glassPresentation = next
        if next.isSmartGuideList || next == .favouriteFilters {
            model.prepareFilterIndexesInBackground()
        }
        if next == .none {
            quickMenuReturnFocusID = nil
            filterOptionsConfirmsDelete = false
            infoProgramID = nil
            reminderSetupProgram = nil
        }
        TVBackDiagnostics.notice("glass event=\(String(describing: event)) \(String(describing: previous)) -> \(String(describing: next))")
        if next.trapsFocus { pinnedSidebarInteraction?.setPageHoldsFocus(true) }
        if next == .none, previous.focusReturn != nil {
            let returnsToHeading = previous.focusReturn == .heading && holdReturn == nil
            glassReturnsFocusToHeading = returnsToHeading
            let returnsToInfoButton: Bool = if case .rightPanel = previous { infoOpenedFromButton } else { false }
            infoOpenedFromButton = false
            let returnsToCell: Bool = if case .reminderSetup(_, _, .guide) = previous { true } else { holdReturn == .guideItem }
            let menuRowReturn: LiveTVMenuRowItem? = if case let .menuRow(item)? = holdReturn { item } else {
                returnsToHeading && !returnsToCell ? .smartGuide : nil
            }
            Task { @MainActor in
                await Task.yield()
                if returnsToCell || holdReturn == .searchResults || menuRowReturn != nil {
                    try? await LiveTVTimer.sleep(for: .milliseconds(40))
                    if sheet == nil, !glassPresentation.trapsFocus {
                        if returnsToCell {
                            requestPlateFromMenuRow(.lastFocusedItem)
                        } else if let menuRowReturn {
                            menuRowFocus = menuRowReturn
                        } else {
                            preview.requestBrowsingFocus(mayScroll: false)
                        }
                    }
                } else {
                    resetFocus(in: glassFocusScope)
                }
                glassReturnsFocusToHeading = false
                if returnsToInfoButton, sheet == nil { menuRowFocus = .info }
                await Task.yield()
                TVBackDiagnostics.notice("glass closed: focus after reset = \(TVBackDiagnostics.focusSummary()) expectedReturn=\(String(describing: previous.focusReturn))")
                if !glassPresentation.trapsFocus { pinnedSidebarInteraction?.setPageHoldsFocus(false) }
            }
        } else if !next.trapsFocus {
            pinnedSidebarInteraction?.setPageHoldsFocus(false)
        }
    }

    private func attachPageBackHandler() {
        pinnedSidebarInteraction?.pageBackHandler = { performGlassPageBack(panelsOnly: $0) }
        ownsPageBackHandler = true
    }

    private func detachPageBackHandler() {
        guard ownsPageBackHandler else { return }
        ownsPageBackHandler = false
        pinnedSidebarInteraction?.pageBackHandler = nil
        pinnedSidebarInteraction?.setPageHoldsFocus(false)
    }

    private func performGlassPageBack(panelsOnly: Bool = false) -> Bool {
        guard isActive else { return false }
        if isSearching {
            TVBackConsumption.closePanel("search") { closeSearch() }
            return true
        }
        if panelsOnly {
            guard glassPresentation.handlesBack else { return false }
            TVBackConsumption.closePanel("page:\(String(describing: glassPresentation))") { glassBack() }
            return true
        }
        if glassPresentation == .none, menuRowFocus != nil {
            performMenuRowBack()
            return true
        }
        if guideHasFocus, guideBackAction == .focusHeading {
            performGuideBack(.focusHeading)
            return true
        }
        guard glassPresentation.handlesBack else {
            TVBackDiagnostics.notice("page back: no panel open (presentation=\(String(describing: glassPresentation)))")
            return false
        }
        TVBackConsumption.closePanel("page:\(String(describing: glassPresentation))") { glassBack() }
        return true
    }

    private func glassBack() {
        if filterOptionsConfirmsDelete, case .filterOptions = glassPresentation {
            filterOptionsConfirmsDelete = false
        } else {
            glassTransition(.back)
        }
    }

    private func performMenuRowBack() {
        TVBackConsumption.closePanel("menuRow") {
            if let interaction = pinnedSidebarInteraction {
                TVBackDiagnostics.notice("guide back: heading -> rail")
                interaction.requestOpen()
            } else {
                requestPlateFromMenuRow(.lastFocusedItem)
            }
        }
    }

    private func performPlayPause() {
        let infoChannelID: String? = if case let .rightPanel(channelID) = glassPresentation { channelID } else { nil }
        let channel = infoChannelID.flatMap { model.channel(id: $0) } ?? heroChannel
        let program = infoChannelID != nil && channel?.id != heroChannel?.id
            ? channel.flatMap { model.currentProgram(for: $0.id) } : heroProgram
        let actions = LiveTVHeroActions(
            program: program, isPlayingChannel: channel?.id != nil && channel?.id == model.playingChannelID, now: model.now)
        let route = LiveTVPlayPauseRoute.resolve(
            isActive: isActive, showsPreviewIntroduction: showsPreviewIntroduction,
            isFullScreenPicture: preview.isExpanded, isMultiview: multiview.isEnabled,
            ownsGuide: sheet == nil && !isSearching && !blocksBrowseControls && !heroHoldsBackFocus,
            presentation: glassPresentation,
            hasWatchAction: channel != nil && actions.primary != .none)
        switch route {
        case .ignore: break
        case .multiviewPlayPause: multiview.requestPlayPause()
        case .watch:
            guard let id = channel?.id else { return }
            if infoChannelID != nil { glassTransition(.close) }
            tune(id)
        }
    }

    private func presentSheetAfterGlassCloses(_ presented: LiveTVSheet) {
        afterGlassCloses { sheet = presented }
    }

    private func afterGlassCloses(_ action: @escaping @MainActor () -> Void) {
        glassTransition(.closeForSheet)
        Task { @MainActor in
            await Task.yield()
            guard glassPresentation == .none else { return }
            action()
        }
    }

    private var glassCanPresent: Bool {
        isActive && sheet == nil && !preview.isExpanded && !multiview.isEnabled && !showsPreviewIntroduction
    }

    private var holdCanPresent: Bool {
        isActive && sheet == nil && !preview.isExpanded && (!multiview.isEnabled || multiviewSelection != nil) && !showsPreviewIntroduction
    }

    private var selectHoldConditions: LiveTVSelectHold.Conditions {
        LiveTVSelectHold.Conditions(
            showsGuide: isActive && scenePhase == .active && isProfileAuthorized() && !sourceApplicationFailed
                && (sources?.hasLoaded ?? true) && !model.channels.isEmpty,
            isFullScreen: presentsExpandedPlayer || showingMultiview,
            isCovered: sheet != nil || showsPreviewIntroduction || needsPreviewChoice || showsAlert
                || pinnedSidebarInteraction?.railIsExpanded == true,
            isSearching: isSearching, searchResultsHaveFocus: guideHasFocus,
            isBusy: holdsGuideForFirstFrame || preview.isRestoringGuideFocus)
    }

    private var showsAlert: Bool {
        libraryNavigationIssue != nil || multiviewFavoriteIssue != nil || multiview.issue != nil
            || playback.watchFailure != nil || model.preferencesIssue != nil
    }

    private var glassContentIsAvailable: Bool {
        Self.glassContentIsAvailable(
            for: glassPresentation,
            allowsManagingChannels: allowsManagingChannels,
            hasFavoriteFilter: { id in model.favoriteFilterList.contains { $0.id == id } },
            hasChannel: { id in model.channel(id: id) != nil }
        )
    }

    static func glassContentIsAvailable(
        for presentation: LiveTVPrototypeGlassPresentation,
        allowsManagingChannels: Bool,
        hasFavoriteFilter: (String) -> Bool,
        hasChannel: (String) -> Bool
    ) -> Bool {
        switch presentation {
        case .none, .rail, .favouriteFilters, .quickMenu: true
        case let .filterOptions(rowID), let .filterMove(rowID):
            if case let .filter(id)? = LiveTVFilterListRow(entryID: rowID) {
                hasFavoriteFilter(id)
            } else {
                true
            }
        case .lineup: allowsManagingChannels
        case let .tagPicker(editing, _): editing.map(hasFavoriteFilter) ?? true
        case let .rightPanel(id), let .reminderSetup(id, _, _): hasChannel(id)
        }
    }

    private var glassQuickMenuHeadingWidth: CGFloat { 0 }

    private var smartGuidePanelOrigin: CGPoint {
        if let frame = smartGuideFrame {
            return CGPoint(x: frame.minX - glassLayout.ui(8), y: frame.minY - glassLayout.ui(7))
        }
        return CGPoint(
            x: glassLayout.headingLeadingX + glassLayout.ui(PrototypeGlassHeading.horizontalPadding) - glassLayout.ui(8),
            y: glassLayout.heroBlockBottom - glassLayout.ui(PrototypeGlassHero.buttonHeight) - glassLayout.ui(7))
    }

    private func glassQuickMenuLayout(entries: [LiveTVGlassQuickMenuEntry]) -> LiveTVGlassQuickMenuLayout {
        LiveTVGlassQuickMenuLayout(
            entries: entries, headingWidth: glassQuickMenuHeadingWidth,
            caption: LiveTVGlassQuickMenuCaption.updated(
                imports.lastGuideRefresh, calendar: calendar, locale: locale, timeZone: timeZone))
    }

    private var glassQuickMenuEntries: [LiveTVGlassQuickMenuEntry] { glassQuickMenuEntries(query: "") }
    @ViewBuilder
    private func filterListPanel(canvas: CGSize) -> some View {
        let menuScale = glassLayout.uiScale
        let entries = glassQuickMenuEntries(query: smartGuideQuery)
        let layout = glassQuickMenuLayout(entries: entries)
        let anchor = smartGuidePanelOrigin
        let left = anchor.x
        let top = anchor.y / menuScale
        let height = layout.height(available: canvas.height / menuScale - top - LiveTVGlassQuickMenuLayout.bottomMargin)
        let optionsRowID: String? = if case let .filterOptions(rowID) = glassPresentation { rowID } else { nil }
        let movingRowID: String? = if case let .filterMove(rowID) = glassPresentation { rowID } else { nil }
        let moveGap = LiveTVGlassFavouriteFiltersPlan.holdMenuGap
        LiveTVGlassUnitScale(scale: menuScale) {
            ZStack(alignment: .topLeading) {
                LiveTVGlassQuickMenu(
                    entries: entries,
                    headingWidth: glassQuickMenuHeadingWidth,
                    layout: layout,
                    maxHeight: height,
                    initialFocusID: quickMenuReturnFocusID,
                    onSelect: selectGlassQuickMenuEntry,
                    onHold: holdGlassQuickMenuEntry,
                    movingID: movingRowID,
                    onMoveRow: moveGlassFilter,
                    onEndMove: { glassTransition(.back) },
                    onClose: { glassTransition(.back) },
                    query: $smartGuideQuery
                )
                .disabled(optionsRowID != nil)
                if let optionsRowID, let row = LiveTVFilterListRow(entryID: optionsRowID),
                   let frame = layout.frames[optionsRowID] {
                    let rowTop = frame.minY - layout.scrollOffset(focusedID: optionsRowID, height: height)
                    filterOptionsMenu(row: row)
                        .offset(x: layout.width + moveGap, y: LiveTVGlassFilterHoldMenu.top(
                            rowTop: top + rowTop, content: filterOptionsContent(row), canvasHeight: canvas.height / menuScale) - top)
                }
            }
            .frame(
                width: layout.width + (optionsRowID == nil ? 0 : moveGap + LiveTVGlassFilterHoldMenu.metrics.width),
                height: height, alignment: .topLeading)
        }
        .position(
            x: left + (layout.width
                + (optionsRowID == nil ? 0 : moveGap + LiveTVGlassFilterHoldMenu.metrics.width)) * menuScale / 2,
            y: top * menuScale + height * menuScale / 2)
        .frame(width: canvas.width, height: canvas.height)
    }

    private func filterOptionsContent(_ row: LiveTVFilterListRow) -> LiveTVGlassFilterHoldMenu.Content {
        if filterOptionsConfirmsDelete, case let .filter(id) = row,
           let filter = model.favoriteFilterList.first(where: { $0.id == id }) {
            return LiveTVGlassFilterHoldMenu.confirmation(name: model.favoriteFilterName(filter), locale: locale)
        }
        let options = LiveTVFilterOptions.options(for: row, allowsManaging: allowsManagingChannels)
        return .init(title: nil, entries: options.map(\.entry), initialFocusID: options.first?.rawValue ?? "")
    }

    private func filterOptionsMenu(row: LiveTVFilterListRow) -> some View {
        let content = filterOptionsContent(row)
        return LiveTVGlassContextMenu(
            entries: content.entries, title: content.title, metrics: LiveTVGlassFilterHoldMenu.metrics,
            initialFocusID: content.initialFocusID,
            onSelect: { selectFilterOption($0, row: row) },
            onClose: {
                if filterOptionsConfirmsDelete { filterOptionsConfirmsDelete = false } else { glassTransition(.back) }
            })
        .id(filterOptionsConfirmsDelete)
    }

    private func holdGlassQuickMenuEntry(_ id: String) {
        guard let row = LiveTVFilterListRow(entryID: id),
              !LiveTVFilterOptions.options(for: row, allowsManaging: allowsManagingChannels).isEmpty else { return }
        quickMenuReturnFocusID = id
        filterOptionsConfirmsDelete = false
        glassTransition(.openFilterOptions(rowID: id))
    }

    private func selectFilterOption(_ id: String, row: LiveTVFilterListRow) {
        if id == LiveTVGlassFilterHoldMenu.confirmDeleteID {
            guard case let .filter(filterID) = row else { return }
            let ids = model.favoriteFilterList.map(\.id)
            guard model.deleteFavoriteFilter(id: filterID) else { return }
            quickMenuReturnFocusID = LiveTVFilterList.focusEntryID(afterDeleting: filterID, filterIDs: ids)
            filterOptionsConfirmsDelete = false
            glassTransition(.back)
            return
        }
        if id == LiveTVGlassFilterHoldMenu.cancelID {
            filterOptionsConfirmsDelete = false
            return
        }
        guard let option = LiveTVFilterOption(rawValue: id) else { return }
        switch (option, row) {
        case let (.edit, .filter(filterID)): glassTransition(.openTagPicker(editing: filterID))
        case (.move, .filter): glassTransition(.beginFilterMove)
        case (.delete, .filter): filterOptionsConfirmsDelete = true
        case (.setUp, .myChannels):
            lineup.beginEditing()
            glassTransition(.openLineup)
        default: break
        }
    }

    private func moveGlassFilter(_ direction: LiveTVFavoriteFilterState.Direction) {
        guard case let .filterMove(rowID) = glassPresentation, case let .filter(filterID)? = LiveTVFilterListRow(entryID: rowID),
              LiveTVFilterMove.canMove(direction, filterID: filterID, order: model.favoriteFilterList.map(\.id)) else { return }
        model.moveFavoriteFilter(id: filterID, direction)
    }

    private func selectGlassQuickMenuEntry(_ id: String) {
        guard let row = LiveTVFilterListRow(entryID: id) else { glassTransition(.close); return }
        quickMenuReturnFocusID = LiveTVFilterList.returnFocusID(afterOpening: row)
        switch row {
        case .newFilter: glassTransition(.openTagPicker(editing: nil))
        case .setUpMyChannels:
            lineup.beginEditing()
            glassTransition(.openLineup)
        case let .filter(filterID):
            glassTransition(.close)
            showFavoriteFilter(filterID, leavesFocus: true)
        case let .providerGroup(name):
            glassTransition(.close)
            showCategory(name, enteringGuide: false, leavesFocus: true)
        case .myChannels:
            glassTransition(.close)
            showCategory(nil, enteringGuide: false, leavesFocus: true)
        case .search: afterGlassCloses { openSearch(fromQuickMenu: true) }
        }
    }

    private func applyGlassLineup() {
        let changed = lineup.apply()
        glassTransition(.back)
        guard changed else { return }
        showCategory(model.category, enteringGuide: false, keepsFavoriteFilter: true)
        reloadRequest &+= 1
    }

    private func backFromGlassLineup() {
        lineup.discard()
        glassTransition(.back)
    }

    private func saveGlassFilter(_ tagIDs: [String], name: String?, editing: String?) -> Bool {
        if let editing {
            guard model.updateFavoriteFilter(id: editing, tagIDs: tagIDs, name: name) else { return false }
        } else {
            guard let created = model.createFavoriteFilter(tagIDs: tagIDs, name: name) else { return false }
            filtersPageFocusID = created.id
            if model.selectFavoriteFilter(created.id) { showCategory(model.category, enteringGuide: false, keepsFavoriteFilter: true) }
        }
        glassTransition(.back)
        return true
    }

    private func deleteGlassFilter(_ id: String) {
        let rows = model.favoriteFilterList.map { LiveTVGlassFilterRow(id: $0.id, name: "", count: 0) }
        guard model.deleteFavoriteFilter(id: id) else { return }
        filtersPageFocusID = LiveTVGlassFavouriteFiltersPlan.focusID(afterDeleting: id, rows: rows)
        glassTransition(.back)
    }

    private var glassHeadingTitle: String {
        var parts = [model.showsEvents ? LiveTVDisplayText.resolve("Events", locale: locale)
                     : model.favoriteFilterHeadingTitle ?? model.category ?? LiveTVDisplayText.resolve("My Channels", locale: locale)]
        if let source = model.source {
            switch source {
            case .iptv: parts.append("IPTV")
            case .jellyfin: parts.append("Jellyfin")
            case .plex: parts.append("Plex")
            case .emby: parts.append("Emby")
            case .plozz: parts.append(LiveTVDisplayText.resolve("Plozz channels", locale: locale))
            }
        }
        if let language = model.language { parts.append(language) }
        if let country = model.country { parts.append(country) }
        return parts.joined(separator: " · ")
    }

    private func glassQuickMenuEntries(query: String) -> [LiveTVGlassQuickMenuEntry] {
        let usesProviderGroups = channelFilterStyle == .providerGroups
        let tagIndexReady = model.favoriteFilters.tagIndexRevision > 0 || model.channels.count <= 500
        let filters: [LiveTVFilterListFilter] = usesProviderGroups ? [] : model.favoriteFilterList.map {
            LiveTVFilterListFilter(
                id: $0.id, name: model.favoriteFilterName($0),
                channelCount: tagIndexReady ? model.favoriteFilterCount($0) : nil)
        }
        return LiveTVFilterList.entries(
            allowsManaging: allowsManagingChannels,
            myChannelsCount: model.myChannelsLineupCount, mergedTotal: lineup.totalCount, showsTotal: model.source == nil,
            filters: filters,
            selectedFilterID: model.selectedFavoriteFilterID, categoryIsSelected: model.category != nil,
            providerGroups: usesProviderGroups
                ? model.browsingCategories
                    .filter { $0.name != LiveTVEventSlotClassifier.filterName }
                    .map { LiveTVFilterListGroup(name: $0.name, channelCount: $0.channelCount) }
                : nil,
            selectedCategory: model.category, query: query, locale: locale)
    }


    private struct GlassInfoPrograms {
        var current: LiveTVProgram?
        var upcoming: [LiveTVProgram]
        var headline: LiveTVProgram?
        var later: [LiveTVProgram]
    }

    private func glassInfoPrograms(_ channelID: String) -> GlassInfoPrograms {
        let now = model.now
        let current = model.currentProgram(for: channelID)
        let upcoming = model.programs(for: channelID, from: now, hours: 72)
            .filter { $0.start > now }
            .sorted { $0.start < $1.start }
        if let infoProgramID, infoProgramID != current?.id, let focused = upcoming.first(where: { $0.id == infoProgramID }) {
            return GlassInfoPrograms(
                current: current, upcoming: upcoming, headline: focused, later: upcoming.filter { $0.start > focused.start })
        }
        let split = LiveTVGlassChannelPanelLayout.headlineAndLater(current: current, next: upcoming)
        return GlassInfoPrograms(current: current, upcoming: upcoming, headline: split.headline, later: split.later)
    }

    private func startsMeta(_ program: LiveTVProgram) -> String {
        let starts = LiveTVDisplayText.resolve(
            "Starts \(LiveTVGlassFormatting.clock(program.start, locale: locale, timeZone: timeZone))", locale: locale)
        guard model.reminders.contains(channelID: program.channelID, programID: program.id) else { return starts }
        return "\(starts) · \(LiveTVDisplayText.resolve("Reminder set", locale: locale))"
    }

    private func glassChannelPanelContent(_ channelID: String) -> LiveTVGlassChannelPanelContent? {
        guard let channel = model.channel(id: channelID) else { return nil }
        let now = model.now
        let infoPrograms = glassInfoPrograms(channelID)
        let current = infoPrograms.current
        let upcoming = infoPrograms.upcoming
        let split = (headline: infoPrograms.headline, later: infoPrograms.later)
        let headlineIsLater = split.headline.map { LiveTVProgramPhase(program: $0, now: now) == .upcoming } ?? false
        let nowContent = split.headline.map { program -> LiveTVGlassChannelPanelContent.Now in
            let isAiring = program.id == current?.id
            return LiveTVGlassChannelPanelContent.Now(
                title: program.title,
                meta: !isAiring ? startsMeta(program)
                    : program.isContinuousLoop ? LiveTVProgram.loopTag
                    : LiveTVGlassFormatting.leftLong(remaining: program.end.timeIntervalSince(now))
                        .map { LiveTVDisplayText.resolve($0, locale: locale) } ?? "",
                progress: isAiring && program.end > program.start && !program.isContinuousLoop
                    ? now.timeIntervalSince(program.start) / program.end.timeIntervalSince(program.start) : nil,
                description: program.details?.description)
        }
        let shortTimeStyle = Date.FormatStyle(
            date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: timeZone)
        let matchup = model.sportsMatchup(for: channel).map { matchup in
            LiveTVGlassMatchup(
                leftTeam: matchup.leftTeam, rightTeam: matchup.rightTeam, crests: model.sportsCrests(for: channel),
                leagueBadgeURL: model.effectiveLogoURL(for: channel), glyphSymbol: matchup.league.glyphSymbolName,
                hasAwayHome: matchup.hasAwayHome, isLive: current != nil,
                startText: current == nil ? upcoming.first.map { $0.start.formatted(shortTimeStyle) } : nil)
        }
        let isEvent = channel.eventSlot != nil
        return LiveTVGlassChannelPanelContent(
            channelName: isEvent ? (LiveTVEventSlotClassifier.service(in: channel.name) ?? "") : channel.name,
            matchup: matchup, logoURL: isEvent ? nil : model.effectiveLogoURL(for: channel),
            logoNeedsDarkBackground: channel.logoNeedsDarkBackground,
            placeholderScreeningKey: model.placeholderScreeningKey(for: channel),
            qualityBadge: channel.guideQualityBadgeText(),
            isEvent: isEvent,
            numberText: LiveTVGlassChannelPanelContent.numberText(forChannelNumber: channel.number, isEvent: isEvent),
            sourceNames: LiveTVGlassChannelPanelContent.sourceNames(
                playlistSourceID: channel.playlistSourceID,
                playlists: imports.configuration.playlists.map { (id: $0.id, name: $0.name) }),
            now: nowContent,
            isFavorite: model.favoriteIDs.contains(channelID),
            canChangeLogo: model.canChangeLogo(of: channel, allowsManaging: allowsManagingChannels),
            reminder: headlineIsLater && LiveTVReminders.isAvailable ? split.headline.map {
                .init(isSet: model.reminders.contains(channelID: channelID, programID: $0.id))
            } : nil,
            watchTitle: headlineIsLater ? "Watch Live" : channelID == model.playingChannelID ? "Resume" : "Watch",
            canWatch: channel.eventSlot?.isIdle != true,
            canWatchFromStart: guideReplay != nil && LiveTVGlassChannelPanelContent.canWatchFromStart(
                channel: channel, headline: split.headline, now: now),
            offersGuideTime: guideReplay != nil && LiveTVGlassChannelPanelContent.offersGuideTime(
                channel: channel, isSearching: isSearching),
            upcoming: LiveTVGlassChannelPanelLayout.mergingConsecutiveTitles(split.later.map { program in
                LiveTVGlassUpcomingProgram(
                    id: program.id, title: program.title,
                    timeText: LiveTVGlassFormatting.clock(program.start, locale: locale, timeZone: timeZone),
                    startsTomorrow: !calendar.isDate(program.start, inSameDayAs: now))
            }).prefix(LiveTVGlassChannelPanelLayout.maxUpcoming).map { $0 })
    }

    private var heroChannel: LiveTVChannel? {
        (selectedChannelID ?? model.playingChannelID).flatMap { model.channel(id: $0) }
            ?? model.visibleChannels.first
    }

    private var blockedPlaylistCount: Int {
        guard let sources, sources.hasLoaded, !sourceApplicationFailed else { return 0 }
        let enabled = Set(sources.configuration.playlists.filter(\.isEnabled).map(\.id))
        return enabled.subtracting(imports.configuration.playlists.map(\.id)).count
    }

    private var heroProgram: LiveTVProgram? {
        if let focusedProgram, focusedProgram.channelID == heroChannel?.id { return focusedProgram }
        return heroChannel.flatMap { model.currentProgram(for: $0.id) }
    }

    private var heroIsGuideOnly: Bool {
        guard let channel = heroChannel, let reference = imports.serverChannelReferences[channel.id] else {
            return false
        }
        return imports.serverSourceSummaries[reference.sourceID]?.availability?.status == .unsupportedPlaybackMode
    }

    private func updatePreviewAvailability() {
        let canFollowFocus = guideHasFocus
        preview.setBrowsingActive(
            activity.acceptsInteraction && playback.canAutoPreview
                && sheet == nil && !needsPreviewChoice && !controlsActive && canFollowFocus && !multiview.isEnabled
                && homeModel?.pendingRequest == nil && homeModel?.spokenRequest == nil
        )
    }

    private func updatePlaybackAvailability() {
        if externalPlayback != nil && !hasAuthorizedExternalPlayback { externalPlayback = nil }
        let active = activity.isPlaybackActive
        scanBinding.setActive(
            isActive && scenePhase == .active && isProfileAuthorized()
                && !sourceApplicationFailed && allowsPlayback && (sources?.hasLoaded ?? true)
        )
        if !active && multiview.isEnabled { leaveMultiview() }
        multiview.setActive(active)
        playback.setActive(active)
        playback.setInteractionActive(activity.acceptsInteraction && !multiview.isEnabled)
        updatePreviewAvailability()
        if activity.acceptsInteraction { playback.focus(selectedChannelID) }
    }

    private func installCatalogHooks() {
        imports.beforeCatalogPublication = { [weak scanBinding] configuration, channels in
            scanBinding?.updateCatalog(configuration, channels: channels)
        }
        imports.beforeSourceRefresh = { [weak scanBinding] in scanBinding?.invalidate($0) }
        imports.generatedProgramLoader = LibraryChannelService.programSearchLoader(
            service: libraryService, isAuthorized: libraryIsAuthorized
        )
    }

    private func authorizesPlayback(_ prepared: LiveTVPreparedStream) -> Bool {
        let channel = prepared.channel
        guard isProfileAuthorized(), sources?.hasLoaded ?? true,
              channel.source != .plozz || libraryIsAuthorized(),
              sourceAuthority.allows(channel, configuration: sources?.configuration ?? imports.configuration),
              LiveTVPlaybackCatalogAuthorization.allows(
                channel, reference: prepared.serverReference, model: model, imports: imports,
                configuration: sources?.configuration ?? imports.configuration,
                libraryService: libraryService
              ) else { return false }
        if case .libraryChannel(let id, let authorizationID) = prepared.input {
            return prepared.authorizationID == authorizationID
                && libraryService?.playbackEligibilityID(channelID: id) == authorizationID
        }
        return true
    }

    private var activity: LiveTVPlaybackActivity {
        LiveTVPlaybackActivity(
            isDestinationActive: isActive, isSceneActive: scenePhase == .active,
            isInBackground: scenePhase == .background,
            isAuthorized: isProfileAuthorized() && !sourceApplicationFailed && (sources?.hasLoaded ?? true),
            allowsPlayback: allowsPlayback,
            hasAuthorizedExternalPresentation: hasAuthorizedExternalPlayback
        )
    }

    private var hasAuthorizedExternalPlayback: Bool {
        guard allowsPlayback, !sourceApplicationFailed, !multiview.isEnabled, multiview.panes.count == 1,
              let externalPlayback,
              let pane = multiview.panes.first(where: { $0.id == externalPlayback.paneID }),
              let prepared = pane.preparation.current, prepared.id == externalPlayback.preparedID else {
            return false
        }
        return authorizesPlayback(prepared)
    }

    private func updateExternalPlayback(_ continuing: Bool, paneID: UUID, preparedID: UUID) {
        let identity = LiveTVExternalPlayback(paneID: paneID, preparedID: preparedID)
        if !continuing {
            if externalPlayback == identity { externalPlayback = nil }
            updatePlaybackAvailability()
            return
        }
        guard allowsPlayback, !sourceApplicationFailed, !multiview.isEnabled,
              let pane = multiview.panes.first(where: { $0.id == paneID }),
              let prepared = pane.preparation.current, prepared.id == preparedID,
              authorizesPlayback(prepared) else { return }
        externalPlayback = identity
        updatePlaybackAvailability()
    }

    private func restorePlayer(paneID: UUID, preparedID: UUID) async -> Bool {
        guard allowsPlayback, !sourceApplicationFailed,
              let pane = multiview.panes.first(where: { $0.id == paneID }),
              let prepared = pane.preparation.current, prepared.id == preparedID,
              authorizesPlayback(prepared) else { return false }
        if !isActive, !(await restoreDestination()) { return false }
        guard pane.preparation.current?.id == preparedID, allowsPlayback, !sourceApplicationFailed,
              authorizesPlayback(prepared) else { return false }
        preview.watch(prepared.channel.id)
        return true
    }

    private var hidesGuideForPopup: Bool {
        !glassPresentation.showsGuideChrome(isPlaying: isPlayingBehindGuide)
    }

    private var guideIdleFaded: Bool {
        guideIdle.isFaded
    }

    private var guideIdleFadeAllowed: Bool { guideIdleFadeConditions.allowsFading(isFaded: guideIdle.isFaded) }

    private func restoreGuideFocusAfterIdleFade() {
        let menuRowReturn = idleFadeMenuRowReturn
        idleFadeMenuRowReturn = nil
        Task { @MainActor in
            try? await LiveTVTimer.sleep(for: .milliseconds(40))
            let conditions = guideIdleFadeConditions
            guard !guideIdle.isFaded, !guideHasFocus, menuRowFocus == nil, conditions.isActive, !conditions.hasPresentation,
                  !conditions.isFullScreen, !conditions.isSearching, !conditions.isMultiview else { return }
            if let menuRowReturn {
                menuRowFocus = menuRowReturn
            } else {
                preview.requestBrowsingFocus(mayScroll: false)
            }
        }
    }

    private var guideIdleFadeConditions: LiveTVGuideIdleFade.Conditions {
        LiveTVGuideIdleFade.Conditions(
            isActive: isActive && scenePhase == .active && isProfileAuthorized(),
            hasPictureUnderGuide: isPlayingBehindGuide && hasPictureFrame && !holdsGuideForFirstFrame,
            guideHasFocus: guideHasFocus || menuRowFocus != nil,
            isFullScreen: preview.isExpanded,
            isMultiview: multiview.isEnabled || multiviewSelection != nil,
            isSearching: isSearching,
            hasPresentation: glassPresentation != .none || sheet != nil || reminderSetupProgram != nil
                || showsPreviewIntroduction || needsPreviewChoice || externalPlayback != nil || showsAlert
                || pinnedSidebarInteraction?.railIsExpanded == true || preview.isRestoringGuideFocus,
            usesAssistiveTechnology: voiceOverEnabled || switchControlEnabled,
            autoHide: playbackSettings?.settings.controlsAutoHide ?? PlaybackSettings.default.controlsAutoHide
        )
    }

    #if DEBUG
    private static var debugFocusedItem: String {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        guard let window, let item = UIFocusSystem.focusSystem(for: window)?.focusedItem else { return "none" }
        let frame = (item as? UIView).map { $0.convert($0.bounds, to: window) }
            ?? item.parentFocusEnvironment?.focusItemContainer.map { $0.coordinateSpace.convert(item.frame, to: window) }
            ?? item.frame
        return "\(type(of: item))@\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width))x\(Int(frame.height))"
    }

    private var guideIdleFadeBlockers: String {
        let c = guideIdleFadeConditions
        let blockers = [
            c.isActive ? nil : "inactive", c.hasPictureUnderGuide ? nil : "noPicture",
            c.guideHasFocus ? nil : "noGuideFocus", c.isFullScreen ? "fullScreen" : nil, c.isMultiview ? "multiview" : nil,
            c.isSearching ? "searching" : nil, c.hasPresentation ? "presentation" : nil,
            c.usesAssistiveTechnology ? "assistive" : nil
        ].compactMap { $0 }
        return blockers.isEmpty ? "none" : blockers.joined(separator: ",")
    }
    #endif

    private var isPlayingBehindGuide: Bool {
        if playsInCorner { return false }
        return !multiview.isEnabled && playback.preparation.current != nil && model.playingChannelID != nil
    }

    private var guideBackAction: LiveTVPrototypeBackAction {
        .resolve(
            presentation: glassPresentation, isStartingWatch: holdsGuideForFirstFrame,
            isFullScreen: presentsExpandedPlayer || multiview.isEnabled,
            isSearching: isSearching, headingAvailable: guideLeadingExit(fallback: nil) != nil,
            isOnHeading: menuRowFocus != nil)
    }

    private func performGuideBack(_ action: LiveTVPrototypeBackAction) {
        guard !TVBackConsumption.wasJustConsumed() else {
            TVBackDiagnostics.notice("guide back ignored: a panel spent this press")
            return
        }
        if glassPresentation == .none, menuRowFocus != nil {
            performMenuRowBack()
            return
        }
        TVBackDiagnostics.notice("guide back entered action=\(String(describing: action)) presentation=\(String(describing: glassPresentation))")
        switch action {
        case .closeSearch:
            TVBackConsumption.closePanel("search") { closeSearch() }
        case .closePresentation:
            glassBack()
        case .cancelStartingWatch:
            TVBackDiagnostics.notice("guide back: cancel the channel starting under the guide")
            leavePlaybackForGuide()
        case .focusHeading:
            TVBackDiagnostics.notice("guide back: guide -> heading")
            TVBackConsumption.closePanel("guideToHeading") { guideLeadingExit(fallback: nil)?() }
        case .shell, .player:
            break
        }
    }

    private func performLink(_ link: LiveTVLink) -> LiveTVLinkReceiver<LiveTVLinkReadiness>.Outcome {
        guard isActive, activity.acceptsInteraction else { return .retry }
        guard isProfileAuthorized() else { return .refused("profile-not-authorized") }
        if case .open = link { return .done }
        if isInitialCatalogLoading { return .retry }
        guard !multiview.isEnabled else { return .refused("multiview") }
        func showGuide() {
            glassTransition(.close)
            sheet = nil
            if presentsExpandedPlayer, playback.ownsPlayerPresentation(playback.presentationID) {
                leavePlaybackForGuide()
            }
        }
        switch link {
        case .open:
            return .done
        case let .search(query):
            showGuide()
            openSearch()
            searchScope = .all
            searchWindowChoice = nil
            model.query = query
            return .done
        case let .watch(channelID):
            guard model.unhiddenCatalogChannels.contains(where: { $0.id == channelID }) else {
                return .refused("channel-not-available")
            }
            if isSearching { closeSearch() }
            glassTransition(.close)
            sheet = nil
            tune(channelID)
            return .done
        case let .smartGuide(id):
            guard model.favoriteFilterList.contains(where: { $0.id == id }) else { return .refused("smart-guide-not-found") }
            showGuide()
            if isSearching { closeSearch() }
            showFavoriteFilter(id)
            return .done
        case .myChannels:
            showGuide()
            if isSearching { closeSearch() }
            showCategory(nil)
            return .done
        }
    }

    #if DEBUG && os(tvOS)
    private func churnCatalogForTesting() async {
        guard ProcessInfo.processInfo.arguments.contains("-PlozzLiveTVCatalogChurn") else { return }
        var hidden = false
        while !Task.isCancelled {
            try? await LiveTVTimer.sleep(for: .seconds(1))
            guard isSearching else { continue }
            let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !query.isEmpty,
                  let bystander = model.channels.last(where: { !$0.name.lowercased().contains(query) }) else { continue }
            hidden.toggle()
            model.setScanHiddenChannelIDs(hidden ? [bystander.id] : [])
            let later = model.now.addingTimeInterval(61)
            if LiveTVGuideClock.windowStart(for: later) == LiveTVGuideClock.windowStart(for: model.now) {
                model.synchronizeClock(to: later)
            }
        }
    }

    private func performDebugRemote(_ command: LiveTVDebugRemoteCommand) -> LiveTVDebugRemoteOutcome {
        guard isActive else { return .ignored("live-tv-inactive") }
        guard isProfileAuthorized() else { return .ignored("profile-not-authorized") }
        switch command {
        case .open:
            return .ok
        case let .tune(name, group):
            switch debugRemoteChannel(name: name, group: group) {
            case let .failure(refusal): return .ignored(refusal.reason)
            case let .success(id):
                glassTransition(.close)
                tune(id)
                return .ok
            }
        case .guide:
            guard preview.isExpanded, !multiview.isEnabled else { return .ignored("not-full-screen") }
            guard playback.ownsPlayerPresentation(playback.presentationID) else { return .ignored("player-not-presented") }
            leavePlaybackForGuide()
            return .ok
        case .quickMenu:
            guard glassPresentation != .quickMenu else { return .ignored("already-open") }
            return debugRemoteGlass(.toggleQuickMenu)
        case .panel:
            guard guideHasFocus, let channelID = selectedRowID?.channelID else { return .ignored("no-focused-row") }
            return debugRemoteGlass(.openRightPanel(channelID: channelID))
        case let .focus(name, group):
            guard !preview.isExpanded, !multiview.isEnabled else { return .ignored("full-screen") }
            guard glassPresentation == .none else { return .ignored("presentation-open") }
            switch debugRemoteChannel(name: name, group: group) {
            case let .failure(refusal): return .ignored(refusal.reason)
            case let .success(id):
                guard let row = model.guideRow(for: id) else { return .ignored("not-in-guide") }
                selectedChannelID = id
                selectedRowID = row
                focusedProgram = nil
                preview.requestBrowsingFocus()
                return .ok
            }
        case .back:
            if multiview.isEnabled { return .ignored("multiview") }
            if preview.isExpanded {
                guard playback.ownsPlayerPresentation(playback.presentationID) else { return .ignored("player-not-presented") }
                leavePlaybackForGuide()
                return .ok
            }
            let action = guideBackAction
            guard action.handledByGuide else { return .ignored("back-belongs-to-shell") }
            performGuideBack(action)
            return .ok
        case let .display(channelList):
            preferredGuideDisplay = channelList ? .channelList : .guide
            return .ok
        case .wake:
            guard guideIdle.isFaded else { return .ignored("not-faded") }
            _ = guideIdle.input()
            return .ok
        case let .select(row):
            guard !preview.isExpanded, !multiview.isEnabled else { return .ignored("full-screen") }
            guard glassPresentation == .none else { return .ignored("presentation-open") }
            let rows = model.guideChannels
            guard rows.indices.contains(row) else { return .ignored("no-row") }
            tune(rows[row].id.channelID, origin: rows[row].id)
            return .ok
        case let .search(query):
            guard !preview.isExpanded, !multiview.isEnabled else { return .ignored("full-screen") }
            guard glassPresentation == .none else { return .ignored("presentation-open") }
            openSearch()
            Task { @MainActor in
                model.query = ""
                var typed = ""
                for letter in query {
                    try? await LiveTVTimer.sleep(for: .milliseconds(220))
                    typed.append(letter)
                    model.query = typed
                }
            }
            return .ok
        case .stop:
            glassTransition(.reset)
            pendingTuneID = nil
            pendingReplay = nil
            externalPlayback = nil
            multiviewSelection = nil
            preview.stop()
            multiview.stop()
            playback.stop()
            onExpandedChange(false)
            updatePlaybackAvailability()
            return .ok
        }
    }

    private func debugRemoteChannel(name: String, group: String?) -> Result<String, LiveTVDebugRemoteRefusal> {
        let keys = model.visibleChannels.map {
            LiveTVDebugRemoteChannelKey(id: $0.id, name: $0.name, groups: $0.categories)
        }
        switch LiveTVDebugRemoteParser.resolve(name: name, group: group, in: keys) {
        case let .match(id): return .success(id)
        case .missing: return .failure(LiveTVDebugRemoteRefusal("channel-not-found"))
        case .ambiguous: return .failure(LiveTVDebugRemoteRefusal("channel-ambiguous"))
        }
    }

    private func debugRemoteGlass(_ event: LiveTVPrototypeGlassEvent) -> LiveTVDebugRemoteOutcome {
        let before = glassPresentation
        glassTransition(event)
        return glassPresentation == before ? .ignored("presentation-refused") : .ok
    }
    #endif

    private func markBackPresented(_ transition: BackLatencyProbe.Transition) {
        #if DEBUG && canImport(QuartzCore)
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated { _ = BackLatencyProbe.shared.presented(transition) }
        }
        #endif
    }

    private func leavePlaybackForGuide() {
        let prepared = playback.preparation.current ?? playback.preparation.retainedForReplacement
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { returnToGuide() }
        var stops = prepared?.archiveProgram != nil
        if previewStyle == .off { stops = true }
        guard let prepared, stops, !multiview.isEnabled, !hasAuthorizedExternalPlayback else { return }
        playback.stop(returningToGuideFrom: prepared.channel.id)
        multiview.stop()
        updatePlaybackAvailability()
    }

    private func returnToGuide() {
        playback.cancelWatch()
        switch model.returnCatchUp() {
        case .immediate:
            catchUpGuideClock()
        case .deferred:
            Task { @MainActor in
                await Task.yield()
                catchUpGuideClock()
            }
        }
        controlsActive = false
        preview.returnToGuide()
    }

    private func openSearch() {
        openSearch(fromQuickMenu: false)
    }

    private func openSearch(fromQuickMenu: Bool) {
        playback.cancelWatch()
        guard !isSearching else {
            searchFocusRequest &+= 1
            return
        }
        searchScope = .all
        searchWindowChoice = nil
        searchOpenedFromQuickMenu = fromQuickMenu
        onExpandedChange(true)
        searchOrigin = LiveTVSearchBookmark(
            category: model.category, favoriteFilterID: model.selectedFavoriteFilterID, row: selectedRowID,
            guideOffset: guideOffset, timeAnchor: timeAnchor, timelineOffset: timelineOffset
        )
        guideOffset = 0
        timelineOffset = 0
        model.alignGuideWindowToNow()
        timeAnchor = model.guideWindowStart
        selectedRowID = model.guideChannels.first?.id
        selectedChannelID = selectedRowID?.channelID
        focusedProgram = nil
        controlsActive = true
        isSearching = true
        searchFocusRequest &+= 1
    }

    private func closeSearch() {
        playback.cancelWatch()
        guard isSearching else {
            return
        }
        let selectedCategory = isActive ? pendingSearchCategory.flatMap {
            model.matchingCategories.contains($0) ? $0 : nil
        } : nil
        pendingSearchCategory = nil
        model.setSearchGuide(nil)
        if let selectedCategory {
            showCategory(selectedCategory)
            return
        }
        model.query = ""
        var hasRowBookmark = false
        if let bookmark = searchOrigin {
            if bookmark.favoriteFilterID == nil {
                model.category = bookmark.category.flatMap { category in
                    model.browsingCategories.contains(where: { $0.name == category }) ? category : nil
                }
            }
            guideOffset = bookmark.guideOffset
            timeAnchor = bookmark.timeAnchor
            timelineOffset = bookmark.timelineOffset
            if let origin = bookmark.row, let row = model.guideRow(for: origin.channelID, preferring: origin.section) {
                selectedRowID = row
                selectedChannelID = row.channelID
                hasRowBookmark = true
            }
        }
        searchOrigin = nil
        isSearching = false
        guard isActive else {
            searchOpenedFromQuickMenu = false
            controlsActive = false
            categorySidebarCollapsed = true
            return
        }
        let destination = LiveTVSearchCloseDestination.resolve(
            openedFromQuickMenu: searchOpenedFromQuickMenu,
            canPresentQuickMenu: searchOpenedFromQuickMenu && glassCanPresent && !glassQuickMenuEntries.isEmpty
        )
        searchOpenedFromQuickMenu = false
        switch destination {
        case let .quickMenu(focusEntryID):
            quickMenuReturnFocusID = focusEntryID
            glassTransition(.toggleQuickMenu)
        case .guide:
            if Self.hidesCategorySidebar {
                controlsActive = false
                categorySidebarCollapsed = true
                if !hasRowBookmark { menuRowFocus = .search }
                Task { @MainActor in
                    await Task.yield()
                    guard !isSearching, isActive, sheet == nil, !glassPresentation.trapsFocus else { return }
                    if hasRowBookmark, guidePlateRequest != nil {
                        requestPlateFromMenuRow(.lastFocusedItem)
                    } else {
                        menuRowFocus = .search
                    }
                }
            } else {
                sidebarLastFocusedControl = .search
                revealCategories()
            }
        }
    }

    private func showFavoriteFilter(_ id: String?, leavesFocus: Bool = false) {
        guard model.selectFavoriteFilter(id) else { return }
        showCategory(model.category, enteringGuide: !leavesFocus, keepsFavoriteFilter: true, leavesFocus: leavesFocus)
    }

    private func showCategory(
        _ category: String?, enteringGuide: Bool = true, keepsFavoriteFilter: Bool = false, leavesFocus: Bool = false
    ) {
        playback.cancelWatch()
        model.setSearchGuide(nil)
        model.query = ""
        if !keepsFavoriteFilter { model.selectFavoriteFilter(nil) }
        model.category = category
        isSearching = false
        searchOpenedFromQuickMenu = false
        searchOrigin = nil
        guideOffset = 0
        timelineOffset = 0
        selectedRowID = model.guideChannels.first?.id
        selectedChannelID = selectedRowID?.channelID
        focusedProgram = nil
        topRequestMovesFocus = !leavesFocus
        topRequest &+= 1
        if enteringGuide { enterGuide() }
    }


    private var browseConfiguration: LiveTVSourcesConfiguration {
        guard isProfileAuthorized(), !sourceApplicationFailed else { return .empty }
        return imports.configuration.presented(for: serverChoices, names: profiles?.activeProfile.sourceNames)
    }

    private func selectBrowseSource(_ sourceID: String?) {
        guard isActive, scenePhase == .active, isProfileAuthorized(), !sourceApplicationFailed,
              sources == nil || applySourceConfiguration(),
              sourceID == nil || browseConfiguration.playlists.contains(where: { $0.id == sourceID && $0.isEnabled })
                || browseConfiguration.servers.contains(where: { $0.id == sourceID && $0.isEnabled }) else { return }
        model.source = nil
        model.configuredSourceID = sourceID
        if let category = model.category, !model.browsingCategories.contains(where: { $0.name == category }) {
            model.category = nil
        }
        searchOrigin = nil
        guideOffset = 0
        timelineOffset = 0
        selectedRowID = model.guideChannels.first?.id
        selectedChannelID = selectedRowID?.channelID
        focusedProgram = nil
        topRequest &+= 1
    }

    private func enterGuide() {
        controlsActive = false
        guard isActive else { return }
        preview.requestBrowsingFocus()
    }

    private func guideVideoFrame(_ layout: LiveTVPreviewLayout) -> CGRect {
        if playsInCorner { return layout.cornerVideoFrame }
        return layout.videoFrame
    }

    private var playsInCorner: Bool {
        previewStyle == .topRight && !showsChannelList && !multiview.isEnabled && multiviewSelection == nil
    }

    private func applyViewSettings() {
        guard let settings = viewSettingsStore?.load() else { return }
        if startsWithCategories != settings.startsWithCategories {
            startsWithCategories = settings.startsWithCategories
            if settings.startsWithCategories { model.category = nil }
        }
        model.sort = settings.sortByName ? .name : .channelNumber
        model.deduplicateChannels = settings.deduplicateChannels
        model.providerPriority = settings.providerPriority
        model.showsRecentChannels = false
        if channelFilterStyle != settings.channelFilterStyle {
            channelFilterStyle = settings.channelFilterStyle
            if model.selectedFavoriteFilterID != nil || model.category != nil { showCategory(nil, enteringGuide: false) }
        }
        preview.setKeepWatchingWhileBrowsing(settings.keepWatchingWhileBrowsing)
        guideWallpaper.choose(settings.guideWallpaper)
        if guideDensity != settings.guideDensity { guideDensity = settings.guideDensity }
        if previewStyle != settings.previewStyle {
            previewStyle = settings.previewStyle
            if previewStyle == .off, !preview.isExpanded, !multiview.isEnabled { playback.stop() }
        }
        if preferredGuideDisplay != settings.guideDisplay { preferredGuideDisplay = settings.guideDisplay }
        preview.setFollowsFocus(false)
    }

    private var showsPreviewIntroduction: Bool {
        needsPreviewChoice && isActive && scenePhase == .active && isProfileAuthorized()
            && !sourceApplicationFailed && (sources?.hasLoaded ?? true)
            && !model.channels.isEmpty && sheet == nil && !preview.isExpanded && !multiview.isEnabled
    }

    private func choosePreviews(_ enabled: Bool) {
        guard isActive, scenePhase == .active, isProfileAuthorized(),
              needsPreviewChoice, let viewSettingsStore else { return }
        var settings = viewSettingsStore.load()
        settings.chooseAutoPreview(enabled)
        viewSettingsStore.save(settings)
        needsPreviewChoice = false
    }

    private func persistViewFilters() {
        guard let viewSettingsStore else { return }
        let current = viewSettingsStore.load()
        var settings = current
        settings.sortByName = model.sort == .name
        if settings != current { viewSettingsStore.save(settings) }
    }

    private var guideReplay: ((LiveTVProgram) -> Void)? {
        multiviewSelection == nil && !multiview.isEnabled ? { tune($0.channelID, archiveProgram: $0) } : nil
    }

    private func tune(
        _ id: String, origin: LiveTVGuideRowID? = nil, expandsPlayer: Bool = true,
        archiveProgram: LiveTVProgram? = nil
    ) {
        guard activity.acceptsInteraction else {
            let phase = scenePhase == .active ? "active" : scenePhase == .background ? "background" : "inactive"
            HandoffDiagnostics.emit(
                "LIVE_TV event=watchIgnored reason=interactionInactive"
                    + " destination=\(isActive) scene=\(phase) authorized=\(isProfileAuthorized())"
                    + " sourcesReady=\(sources?.hasLoaded ?? true) sourcesFailed=\(sourceApplicationFailed)"
                    + " playbackAllowed=\(allowsPlayback) coordinatorActive=\(playback.isActive)"
                    + " coordinatorInteractive=\(playback.isInteractionActive)"
            )
            return
        }
        if let archiveProgram {
            guard multiviewSelection == nil, !multiview.isEnabled, id == archiveProgram.channelID,
                  imports.isProgramSearchResultAvailable(archiveProgram, catalog: model) else { return }
        } else {
            guard model.channel(id: id)?.eventSlot?.isIdle != true else { return }
        }
        if let selection = multiviewSelection {
            guard let channel = model.channel(id: id) else {
                multiviewFavoriteIssue = "This channel is no longer available."
                return
            }
            selection.apply(channel, to: multiview)
            finishMultiviewSelection()
            return
        }
        let selectedOrigin = !presentsExpandedPlayer && selectedRowID?.channelID == id ? selectedRowID : nil
        let shouldUpdateSequence = !presentsExpandedPlayer
        playback.watch(id, origin: origin ?? selectedOrigin, expandsPlayer: expandsPlayer, archiveProgram: archiveProgram)
        if shouldUpdateSequence {
            cancelChannelSequenceTask()
            let revision = channelSequenceRevision
            let guideSnapshot = model.guideChannels
            let rowCount = guideSnapshot.count
            let builder: @Sendable () -> LiveTVChannelSequence = {
                LiveTVChannelSequence(channels: guideSnapshot.map(\.channel))
            }
            if rowCount <= 512 {
                channelSequence = builder()
            } else {
                channelSequenceBuilder = builder
                channelSequenceTask = Task.detached(priority: .userInitiated) {
                    guard !Task.isCancelled else { return }
                    let sequence = builder()
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard !Task.isCancelled, channelSequenceRevision == revision else { return }
                        channelSequence = sequence
                        channelSequenceTask = nil
                        channelSequenceBuilder = nil
                    }
                }
            }
        }
    }

    private func cancelChannelSequenceTask() {
        channelSequenceTask?.cancel()
        channelSequenceTask = nil
        channelSequenceBuilder = nil
        channelSequenceRevision &+= 1
    }

    private func resolvedChannelSequence() -> LiveTVChannelSequence {
        if let builder = channelSequenceBuilder {
            cancelChannelSequenceTask()
            let sequence = builder()
            channelSequence = sequence
            return sequence
        }
        return channelSequence
    }

    private func handleWatchAcceptance() {
        guard isActive, let current = playback.preparation.current else { return }
        if preview.isWatchingInline {
            selectedChannelID = current.channel.id
            if selectedRowID?.channelID != current.channel.id { selectedRowID = preview.watchOrigin }
            return
        }
        guard preview.isExpanded else { return }
        onExpandedChange(true)
        selectedChannelID = current.channel.id
        selectedRowID = preview.watchOrigin
        focusedProgram = nil
        controlsActive = false
    }

    private func changeChannel(by offset: Int) {
        guard let id = resolvedChannelSequence().neighbor(
            of: playback.pendingWatchChannelID ?? playback.preparation.current?.channel.id,
            offset: offset, visibleChannels: model.visibleChannels
        ) else { return }
        tune(id)
    }
}

struct LiveTVImportStatus: View {
    let imports: LiveTVImportModel
    let listedChannels: Int

    var body: some View {
        if imports.playlistPhase == .loading || imports.playlistPhase == .idle {
            Label("Loading playlist", systemImage: "arrow.down.circle")
        } else if imports.playlistPhase == .failed {
            Label("Playlist update failed · Open Sources", systemImage: "wifi.exclamationmark")
        } else {
            VStack(alignment: .trailing, spacing: 4) {
                if imports.enabledSourceIDs.isEmpty {
                    Text("Guide sources off · Channels ready")
                } else {
                    switch imports.guidePhase {
                    case .idle:
                        Label("Guide not loaded · Open Sources", systemImage: "calendar")
                    case .loading:
                        Text("Loading guides · \(imports.completedSourceCount) of \(imports.enabledSourceIDs.count) sources")
                        Text("\(listedChannels) channels with listings so far")
                    case .failed:
                        Label("Guide update failed · Channels ready", systemImage: "wifi.exclamationmark")
                    case .loaded:
                        if let end = imports.coverageEnd, end < Date() {
                            Label("Guide listings are out of date", systemImage: "clock.badge.exclamationmark")
                        } else {
                            Text("Guide listings for \(listedChannels) channels")
                        }
                    }
                    if imports.failedSourceCount > 0 {
                        Text("\(imports.failedSourceCount) guide sources unavailable · Open Sources")
                    }
                }
            }
        }
    }
}

private struct LiveTVRailExpansionObserver: ViewModifier {
    @Environment(\.plozzPinnedSidebarInteraction) private var interaction
    let onChange: (Bool) -> Void

    func body(content: Content) -> some View {
        content.background {
            if let interaction {
                RailObserver(interaction: interaction, onChange: onChange)
            }
        }
    }

    private struct RailObserver: View {
        let interaction: PlozzPinnedSidebarInteraction
        let onChange: (Bool) -> Void
        var body: some View {
            Color.clear.frame(width: 0, height: 0)
                .onChange(of: interaction.railIsExpanded) { _, expanded in onChange(expanded) }
        }
    }
}

private let glassFilterEntryPrefix = "filter:"

private struct LiveTVHomeSnapshotObserver: View {
    let model: LiveTVModel
    let publish: () -> Void

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: model.catalogRevision) { _, _ in publish() }
            .onChange(of: model.recentChannelIDs) { _, _ in publish() }
            .onChange(of: model.favoriteOrder) { _, _ in publish() }
            .onChange(of: model.hiddenChannels) { _, _ in publish() }
            .onChange(of: model.preferencesIssue) { _, _ in publish() }
            .onChange(of: model.logoRevision) { _, _ in publish() }
    }
}

private struct LiveTVLinkReadiness: Equatable {
    let isActive: Bool
    let isAuthorized: Bool
    let isLoading: Bool
    let lineupRevision: Int
    let smartGuideIDs: [String]
}

private struct LiveTVLinkAndSiriObserver: View {
    let model: LiveTVModel
    let imports: LiveTVImportModel
    let profileID: String
    let isActive: Bool
    let isAuthorized: @MainActor @Sendable () -> Bool
    let isLoading: Bool
    let performLink: (LiveTVLink) -> LiveTVLinkReceiver<LiveTVLinkReadiness>.Outcome

    private var readiness: LiveTVLinkReadiness {
        LiveTVLinkReadiness(
            isActive: isActive,
            isAuthorized: isAuthorized(),
            isLoading: isLoading,
            lineupRevision: model.lineupRevision,
            smartGuideIDs: model.favoriteFilterList.map(\.id)
        )
    }

    private var siriSnapshotKey: String {
        "\(profileID)|\(model.lineupRevision)|\(model.favoriteFilterList.map { "\($0.id)=\(model.favoriteFilters.name(of: $0))" })"
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .modifier(LiveTVLinkReceiver(readiness: readiness, perform: performLink))
            .task(id: siriSnapshotKey) { await saveSiriSnapshot() }
    }

    private func saveSiriSnapshot() async {
        guard isAuthorized(), !isLoading, !model.channels.isEmpty else { return }
        try? await LiveTVTimer.sleep(for: .seconds(3))
        guard !Task.isCancelled, isAuthorized() else { return }
        let channels = model.unhiddenCatalogChannels
        let adult = HomeLiveTVCatalogProjection.adultChannelIDs(among: channels.lazy.map(\.id), model: model, imports: imports)
        let snapshot = LiveTVSiriSnapshot(
            profileID: profileID,
            channels: channels.filter { !adult.contains($0.id) }.map { (id: $0.id, name: $0.name) },
            favoriteIDs: model.favoriteIDs,
            smartGuides: model.favoriteFilterList.map { (id: $0.id, name: model.favoriteFilters.name(of: $0)) }
        )
        let result = await Task.detached(priority: .utility) { () -> Result<Bool, any Error> in
            Result { try LiveTVSiriSnapshotStore.save(snapshot) }
        }.value
        guard !Task.isCancelled else { return }
        switch result {
        case .success(true): LiveTVSiriSnapshotStore.didSave?()
        case .success(false): break
        case .failure: LiveTVLinkRouter.logSnapshotFailure()
        }
    }
}
#endif

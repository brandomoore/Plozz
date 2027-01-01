#if os(iOS)
import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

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
    let row: LiveTVGuideRowID?
    let guideOffset: TimeInterval
    let timeAnchor: Date
    let timelineOffset: CGFloat
}

public struct LiveTVView<PlayerContent: View>: View {
    @State private var model: LiveTVModel
    @State private var preview: LiveTVPreviewController
    @State private var imports: LiveTVImportModel
    @State private var lineup: LiveTVLineupState
    @State private var playback: LiveTVPlaybackCoordinator
    @State private var previewActivity: LiveTVPreviewActivity?
    #if os(tvOS)
    @State private var previewVideoID: UUID?
    #endif
    @State private var playbackResolvers: LiveTVPlaybackResolverContext
    @State private var sourceAuthority: LiveTVPlaybackSourceAuthority
    @State private var appliedSourceAuthorizationID: String?
    @State private var multiview: LiveTVMultiviewCoordinator
    @State private var enrollment = LiveTVServerEnrollmentCoordinator()
    @State private var sources: LiveTVSourceManagementModel?
    @State private var sourceApplicationFailed = false
    @State private var reloadRequest = 0
    @State private var hasBeenActive = false
    @State private var pendingServerRefresh = false
    @State private var sheet: LiveTVSheet?
    @State private var isPortraitCanvas = false
    @State private var needsPreviewChoice = false
    @State private var selectedChannelID: String?
    @State private var selectedRowID: LiveTVGuideRowID?
    @State private var isSearching = false
    #if os(iOS)
    @State private var searchRetainsToolbar = false
    #endif
    #if os(tvOS)
    @State private var searchScope: LiveTVSearchScope = .channels
    @State private var guideSlideID: UUID?
    @State private var activeGuideSlide: UUID?
    @State private var completedGuideSlide: UUID?
    @State private var cornerHeaderHeight: CGFloat?
    #endif
    @State private var searchFocusRequest = 0
    @State private var searchOrigin: LiveTVSearchBookmark?
    @State private var pendingSearchCategory: String?
    @State private var showsCategoryDirectory: Bool
    @State private var startsWithCategories: Bool
    @State private var categoryDirectoryReturnID: String?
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
    @State private var toolbarFocusRequest = 0
    @State private var focusedProgram: LiveTVProgram?
    @State private var loadedRequest: Int?
    @State private var interruptedRequest: Int?
    @State private var guideOffset: TimeInterval = 0
    @State private var timelineOffset: CGFloat = 0
    @State private var timeAnchor = LiveTVImportModel.guideStart(at: Date())
    @State private var pendingSheetWatch: SheetWatch?
    private enum SheetWatch {
        case live(String)
        case archive(LiveTVProgram)
    }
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
    #if os(tvOS)
    @State private var multiviewFocusMemory = VideoCardFocusMemory()
    #endif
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
    @State private var previewAfterWatching = true
    #if os(tvOS)
    @State private var previewStyle: LiveTVPreviewStyle
    #endif
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzNavigationContentInset) private var navigationInset
    @Environment(\.plozzTopNavigationContentInsets) private var topNavigationInsets
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale
    #if os(tvOS)
    @Environment(\.retainedFullscreenWorkspace) private var workspace
    #endif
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
        _showsCategoryDirectory = State(initialValue: startsWithCategories)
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
        let lineup = LiveTVLineupState(store: preferencesStore == nil ? nil : LiveTVLineupStore(namespace: preferencesNamespace))
        lineup.adultAccess = { isProfileAuthorized() ? adultAccess() : nil }
        _lineup = State(initialValue: lineup)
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
        #if os(tvOS)
        _needsPreviewChoice = State(initialValue: initialViewSettings?.hasChosenAutoPreview == false)
        _previewStyle = State(initialValue: initialViewSettings?.previewStyle ?? .behindGuide)
        let preview = LiveTVPreviewController(
            model: model, followsFocus: initialViewSettings?.allowsAutomaticPreview ?? true
        )
        #else
        let preview = LiveTVPreviewController(model: model, followsFocus: false)
        #endif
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
                return imports.serverSources.first(where: { $0.id == reference.sourceID })?
                    .availability?.status == .unsupportedPlaybackMode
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

    private var playerAndGuideSurface: some View {
        GeometryReader { geometry in
            #if os(tvOS)
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            let displayFrame = scene?.coordinateSpace.bounds.offsetBy(
                dx: -geometry.frame(in: .global).minX, dy: -geometry.frame(in: .global).minY)
            #else
            let displayFrame: CGRect? = nil
            #endif
            let layout = LiveTVPreviewLayout(
                size: geometry.size, safeAreaInsets: geometry.safeAreaInsets,
                navigationInset: isMultiviewWorkspace ? 0 : navigationInset,
                nativeNavigation: usesNativeFullscreen && !isMultiviewWorkspace,
                topNavigationInsets: isMultiviewWorkspace ? EdgeInsets() : topNavigationInsets,
                largeText: typeSize.isAccessibilitySize,
                isSearching: isSearching, hidesSidebar: categorySidebarCollapsed,
                showsCategories: showsCategoryDirectory,
                showsVideoPreview: playback.preparation.current != nil || playback.pendingWatchChannelID != nil,
                toolbarControlsBottom: toolbarControlsBottom.map { $0 - geometry.frame(in: .global).minY },
                viewportBottom: displayFrame?.maxY
            )
            let backgroundFrame = displayFrame ?? layout.bounds
            let expanded = multiviewSelection == nil && (preview.isExpanded || multiview.isEnabled)
            #if os(tvOS)
            let inGuide = !expanded && !isMultiviewWorkspace
            let slidesGuide = guideSlideID != nil && !isMultiviewWorkspace
            let guideHidden = slidesGuide ? activeGuideSlide != nil : expanded
            let cornerPreview = inGuide && !usesMultiviewLayout && previewStyle == .topRight
            #endif
            #if os(iOS)
            let playerTransition: Animation? = reduceMotion ? nil : .smooth(duration: 0.35)
            #else
            let playerTransition: Animation? = reduceMotion ? nil
                : (isMultiviewWorkspace ? MultiviewMotion.animation : .easeInOut(duration: slidesGuide ? 0.55 : 0.32))
            #endif
            ZStack(alignment: .topLeading) {
                #if !os(tvOS)
                AppBackground(palette: palette)
                #endif

                ForEach(multiview.panes) { pane in
                    if let prepared = pane.preparation.current ?? pane.preparation.retainedForReplacement {
                        #if os(tvOS)
                        let singleVideoFrame = cornerPreview ? layout.cornerPreviewFrame(
                            in: backgroundFrame, aspectRatio: pane.videoAspectRatio.map { CGFloat($0) },
                            headerHeight: cornerHeaderHeight) : backgroundFrame
                        #else
                        let singleVideoFrame = expanded ? backgroundFrame : layout.videoFrame
                        #endif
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
                            : singleVideoFrame
                        #if os(tvOS)
                        let roundsPicture = usesMultiviewLayout && multiview.expandedPaneID == nil
                        let videoFrame = roundsPicture
                            ? LiveTVMultiviewGeometry.contentFrame(
                                in: slotFrame, aspectRatio: pane.videoAspectRatio.map { CGFloat($0) })
                            : slotFrame
                        let cornerRadius: CGFloat = roundsPicture ? LiveTVMultiviewGeometry.videoCornerRadius : 0
                        let focus = videoCardFocus(for: pane, frame: videoFrame)
                        let containerFrame = LiveTVMultiviewGeometry.focusContainerFrame(
                            for: videoFrame, horizontalInset: focus?.horizontalInset ?? 0, layout: multiview.layout)
                        #else
                        let videoFrame = slotFrame
                        let cornerRadius: CGFloat = showingMultiview && multiview.isEditingLayout ? 10 : 0
                        #endif
                        let reflectionHeight = displayFrame == nil && !expanded && !usesMultiviewLayout && !reduceTransparency
                            ? layout.videoReflectionHeight : 0
                        let topReflectionHeight = reflectionHeight > 0 ? layout.videoTopReflectionHeight : 0
                        let leadingReflectionWidth = reflectionHeight > 0 ? layout.videoLeadingReflectionWidth : 0
                        let trailingReflectionWidth = reflectionHeight > 0 ? layout.videoTrailingReflectionWidth : 0
                        player(playbackInput(for: pane, prepared: prepared, reflectionHeight: reflectionHeight,
                                             topReflectionHeight: topReflectionHeight,
                                             leadingReflectionWidth: leadingReflectionWidth,
                                             trailingReflectionWidth: trailingReflectionWidth,
                                             isPreviewVisible: !expanded && layout.heroHeight > 0))
                    #if os(tvOS)
                    .environment(\.liveTVIsCornerPreview, cornerPreview)
                    .environment(\.liveTVShowsActivityInHeader, !expanded && !multiview.isEnabled && !isSearching)
                    #endif
                    .environment(\.playbackReflectionColorScheme, palette.isLight ? .light : .dark)
                    .environment(\.themePalette, ThemePalette.dark)
                    .environment(\.colorScheme, .dark)
                    #if os(iOS)
                    .frame(width: videoFrame.width, height: videoFrame.height)
                    #endif
                    #if !os(tvOS)
                    .clipShape(LiveTVVideoClip(
                        reflectionHeight: reflectionHeight,
                        topReflectionHeight: topReflectionHeight,
                        leftReflectionWidth: layoutDirection == .rightToLeft ? trailingReflectionWidth : leadingReflectionWidth,
                        rightReflectionWidth: layoutDirection == .rightToLeft ? leadingReflectionWidth : trailingReflectionWidth,
                        cornerRadius: cornerRadius))
                    #endif
                    #if os(tvOS)
                    .clipShape(.rect(cornerRadius: LiveTVGuidePanel.radius)
                        .inset(by: cornerPreview ? 0 : -max(backgroundFrame.width, backgroundFrame.height)))
                    .modifier(LiveTVVideoPlacement(frame:
                        !usesMultiviewLayout && layoutDirection == .rightToLeft
                            ? CGRect(x: geometry.size.width - videoFrame.maxX, y: videoFrame.minY,
                                     width: videoFrame.width, height: videoFrame.height)
                            : containerFrame, focus: focus))
                    .animation(nil, value: usesMultiviewLayout)
                    .animation(nil, value: multiviewFocusPresented)
                    .opacity(!inGuide || (showsGuideVideo && previewVideoID == prepared.id)
                        || (slidesGuide && previewStyle == .behindGuide && previewAfterWatching && preview.isRestoringGuideFocus) ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsGuideVideo)
                    .animation(multiview.isEditingLayout ? nil : playerTransition, value: multiview.isEditingLayout)
                    #else
                    .position(
                        x: !showingMultiview && layoutDirection == .rightToLeft
                            ? geometry.size.width - videoFrame.midX : videoFrame.midX,
                        y: videoFrame.midY
                    )
                    .animation(playerTransition, value: videoFrame)
                    #endif
                    #if os(iOS)
                    .zIndex(showingMultiview
                        ? (pane.id != multiview.primaryPaneID ? 1 : 0) : (expanded ? 1 : 0))
                    #else
                    .zIndex(showingMultiview && multiview.expandedPaneID == nil && pane.preparation.failure == nil
                        ? (pane.id != multiview.primaryPaneID ? 4 : 3)
                        : (expanded && !multiview.isEnabled && !slidesGuide ? 1 : 0))
                    #endif
                    .opacity(multiviewSelection != nil && !usesMultiviewLayout
                        ? (pane.id == multiview.audiblePaneID ? 1 : 0)
                        : (multiview.expandedPaneID == nil || multiview.expandedPaneID == pane.id ? 1 : 0))
                    #if os(tvOS)
                    .disabled(multiview.isEnabled && !showingMultiview)
                    .allowsHitTesting(!multiview.isEnabled || (showingMultiview
                        && (multiview.expandedPaneID == nil || multiview.expandedPaneID == pane.id)))
                    .accessibilityHidden(multiview.isEnabled && (!showingMultiview
                        || (multiview.expandedPaneID != nil && multiview.expandedPaneID != pane.id)))
                    #else
                    .allowsHitTesting(!multiview.isEnabled)
                    .accessibilityHidden(multiview.isEnabled)
                    #endif
                    #if os(iOS)
                    .opacity(expanded || layout.heroHeight > 0 ? 1 : 0)
                    .allowsHitTesting(expanded || layout.heroHeight > 0)
                    .accessibilityHidden(!expanded && layout.heroHeight == 0)
                    #endif
                    #if os(tvOS)
                    .modifier(LiveTVMultiviewVideoEntrance(enabled: isMultiviewWorkspace, reduceMotion: reduceMotion))
                    .transition(reduceMotion ? .identity : .opacity)
                    .animation(playerTransition, value: multiview.expandedPaneID)
                    .animation(playerTransition, value: cornerRadius)
                    .animation(playerTransition, value: videoFrame)
                    .animation(playerTransition, value: preview.isExpanded)
                    #endif
                    }
                }
                #if os(tvOS)
                .animation(playerTransition, value: multiview.panes.map(\.id))
                .animation(playerTransition, value: multiview.panes.map { ($0.preparation.current ?? $0.preparation.retainedForReplacement) != nil })
                #endif

                #if os(tvOS)
                HeroLegibilityScrim(tone: palette.backgroundBase, edgePeak: 0.76, wash: 0.20, edges: [.leading])
                    .allowsHitTesting(false).accessibilityHidden(true)
                    .frame(width: backgroundFrame.width, height: backgroundFrame.height)
                    .position(
                        x: layoutDirection == .rightToLeft
                            ? geometry.size.width - backgroundFrame.midX : backgroundFrame.midX,
                        y: backgroundFrame.midY
                    )
                    .opacity(expanded || playback.preparation.current == nil
                        || (inGuide && (previewStyle != .behindGuide || !showsGuideVideo)) ? 0 : 1)
                    .animation(isMultiviewWorkspace && expanded ? nil : playerTransition, value: expanded)
                #endif

                guideContent(layout, canvasWidth: geometry.size.width)
                #if os(tvOS)
                .focusSection()
                #else
                .environment(\.liveTVScrollTopBoundary, geometry.frame(in: .global).minY + layout.bounds.minY)
                #endif
                .frame(width: geometry.size.width, height: geometry.size.height)
                #if os(iOS)
                .contentShape(LiveTVGuideHitRegion(
                    top: layout.heroHeight > 0 ? max(0, layout.videoFrame.maxY) : 0,
                    sidebarWidth: layout.sidebarWidth > 0 ? max(0, layout.videoFrame.minX) : 0,
                    sidebarOnTrailing: layoutDirection == .rightToLeft))
                #endif
                #if os(tvOS)
                .opacity(guideHidden ? 0 : 1)
                #else
                .opacity(expanded ? 0 : 1)
                #endif
                #if os(iOS)
                .offset(y: expanded && !reduceMotion ? 24 : 0)
                #elseif os(tvOS)
                .offset(y: guideHidden && !reduceMotion ? geometry.size.height * 0.55 : 0)
                #else
                .offset(y: expanded && !reduceMotion ? geometry.size.height * 0.55 : 0)
                #endif
                #if os(tvOS)
                .disabled(expanded && !multiview.isEnabled && guideHandoff != .dismissingGuide)
                #else
                .disabled(expanded || !isActive || showsPreviewIntroduction)
                #endif
                .allowsHitTesting(!expanded && isActive && !showsPreviewIntroduction)
                .accessibilityHidden(expanded || !isActive || showsPreviewIntroduction)
                .animation(isMultiviewWorkspace && expanded ? nil : playerTransition, value: expanded)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isSearching)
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
            #if os(tvOS)
            .background {
                Color.clear
                    .frame(width: backgroundFrame.width, height: backgroundFrame.height)
                    .settingsPageBackground()
                    .position(x: layoutDirection == .rightToLeft
                        ? geometry.size.width - backgroundFrame.midX : backgroundFrame.midX,
                              y: backgroundFrame.midY)
            }
            .environment(\.videoCardFocusMemory, multiviewFocusMemory)
            .environment(\.liveTVPreviewHandoff, guideHandoff)
            .onChange(of: expanded && slidesGuide ? guideSlideID : nil) { previousID, slideID in
                withAnimation(playerTransition, completionCriteria: .removed) {
                    activeGuideSlide = slideID
                } completion: {
                    if let slideID, activeGuideSlide == slideID, guideSlideID == slideID,
                       preview.isExpanded, !multiview.isEnabled {
                        completedGuideSlide = slideID
                    } else if slideID == nil, activeGuideSlide == nil, guideSlideID == previousID {
                        guideSlideID = nil
                        completedGuideSlide = nil
                    }
                }
            }
            #elseif os(iOS)
            .background(LiveTVToolbarBottomReader {
                if !expanded, $0 > 0 { toolbarControlsBottom = $0 }
            })
            .toolbar {
                LiveTVTouchBrowseToolbar(
                    model: model, configuration: browseConfiguration,
                    isSearching: isSearching || searchRetainsToolbar,
                    showsDirectory: usesCategoryDirectory(layout),
                    hasSidebar: layout.sidebarWidth > 0,
                    isDisabled: blocksBrowseControls || !isActive || expanded,
                    showGuide: { showCategory(nil) }, showCategories: showCategories,
                    selectSource: selectBrowseSource,
                    addSource: { sheet = .addSource },
                    selectCategory: { showCategory($0, enteringGuide: layout.sidebarWidth == 0) },
                    filters: { sheet = .filters },
                    search: openSearch,
                    sources: { sheet = .sources },
                    multiviews: multiviewSelection == nil ? { sheet = .multiviewFavorites } : nil,
                    cancelSelection: multiviewSelection == nil ? nil : finishMultiviewSelection,
                    settings: onShowSettings
                )
            }
            .navigationTitle(Text(verbatim: ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(expanded ? .hidden : .visible, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .modifier(LiveTVToolbarSearch(
                query: $model.query,
                isPresented: Binding(
                    get: { isSearching },
                    set: { presented in
                        guard presented != isSearching else { return }
                        if presented {
                            guard !blocksBrowseControls, isActive, !expanded else { return }
                            openSearch()
                        } else {
                            closeSearch()
                        }
                    }
                ),
                focusRequest: searchFocusRequest, submit: enterGuide,
                focusChanged: { if $0 { controlsActive = true } },
                dismissed: { searchRetainsToolbar = false }
            ))
            #endif
        }
        #if os(tvOS)
        .onPreferenceChange(LiveTVPreviewActivityKey.self) { previewActivity = $0 }
        .onPreferenceChange(LiveTVPreviewVideoKey.self) { previewVideoID = $0 }
        .onReceive(NotificationCenter.default.publisher(for: LiveTVViewSettingsStore.didChange)) { _ in
            guard isActive, isProfileAuthorized() else { return }
            applyViewSettings()
        }
        #endif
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
        #if os(tvOS)
        .onPlayPauseCommand {
            if isActive && !showsPreviewIntroduction && (!preview.isExpanded || multiview.isEnabled) {
                multiview.requestPlayPause()
            }
        }
        #endif
    }

    private func videoCardFocus(for pane: LiveTVMultiviewPane, frame: CGRect) -> VideoCardFocus? {
        #if os(tvOS)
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
        #else
        nil
        #endif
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
            isExpanded: preview.isExpanded && !multiview.isEnabled,
            isPreviewVisible: isPreviewVisible && !multiview.isEnabled,
            expandPreview: {
                guard activity.acceptsInteraction, !multiview.isEnabled else { return }
                guard playback.expandPreview(presentationID: presentationID, preparedID: prepared.id) else { return }
                #if os(tvOS)
                guideSlideID = !isSearching && prepared.archiveProgram == nil ? UUID() : nil
                #endif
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
                if multiview.isEnabled {
                    multiview.confirmWatching(pane.id, preparedID: prepared.id)
                } else {
                    playback.confirmWatching(prepared.id)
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
            earlierPrograms: prepared.archiveProgram == nil ? model.earlierPrograms(for: prepared.channel.id).map(\.playerInfo) : [],
            onNow: { onNowItems(around: prepared.channel.id) },
            tuneChannel: { tune($0) },
            guideOverlay: { embedding in
                AnyView(LiveTVPlayerGuideOverlay(
                    model: model, imports: imports, playingChannelID: prepared.channel.id,
                    libraryCatalog: libraryCatalogRevision, loadLibraryGuide: publishLibraryGuide,
                    embedding: embedding, tune: { tune($0) },
                    isPlayingArchive: prepared.archiveProgram != nil,
                    replay: multiview.isEnabled ? nil : { tune($0.channelID, archiveProgram: $0) }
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
            channel.playerItem(program: model.currentProgram(for: channel.id)?.playerInfo)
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
        pendingSheetWatch = nil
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
            } else if let request = pendingSheetWatch {
                pendingSheetWatch = nil
                let id: String
                let archive: LiveTVProgram?
                switch request {
                case .live(let channelID):
                    id = channelID
                    archive = nil
                case .archive(let program):
                    id = program.channelID
                    archive = program
                }
                #if os(iOS)
                leaveSearchForChannel(id)
                #endif
                tune(id, archiveProgram: archive)
            }
        }) { destination in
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
                tune: { pendingSheetWatch = .live($0) },
                replay: multiviewSelection == nil && !multiview.isEnabled ? { pendingSheetWatch = .archive($0) } : nil,
                openMultiview: { pendingMultiviewFavorite = $0; sheet = nil },
                isPortrait: isPortraitCanvas,
                channelActionTitle: multiviewSelection?.title,
                sourceManagement: sources == nil ? nil : { AnyView(sourceSetupDestination($0)) },
                openLibraryItem: onOpenTitle == nil ? nil : {
                    pendingLibraryNavigation = $0
                    sheet = nil
                },
                canMutate: { isActive && isProfileAuthorized() }
            )
            .environment(\.themePalette, palette)
            .tint(palette.accent)
        })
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

    private var loadingContent: some View {
        presentedContent
        .onChange(of: isInitialCatalogLoading, initial: true) { _, loading in
            recordSourceDiagnostics(.guideState)
            HandoffDiagnostics.emit("LIVE_TV event=guideLoading loading=\(loading) channels=\(model.channels.count)")
        }
        .onChange(of: model.channels.count) { _, _ in recordSourceDiagnostics(.guideState) }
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
        .task(id: isActive) {
            while isActive && !Task.isCancelled {
                model.synchronizeClock()
                try? await LiveTVTimer.sleep(for: .seconds(30))
            }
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
        .onChange(of: model.catalogRevision) { _, _ in publishHomeSnapshot() }
        .onChange(of: model.recentChannelIDs) { _, _ in publishHomeSnapshot() }
        .onChange(of: model.favoriteOrder) { _, _ in publishHomeSnapshot() }
        .onChange(of: model.hiddenChannels) { _, _ in publishHomeSnapshot() }
        .onChange(of: model.preferencesIssue) { _, _ in publishHomeSnapshot() }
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
        .onChange(of: selectedChannelID) { _, id in playback.focus(id) }
        .onChange(of: model.sort) { _, _ in persistViewFilters() }
        .onChange(of: model.favoritesOnly) { _, _ in persistViewFilters() }
        .onChange(of: model.guideOnly) { _, _ in persistViewFilters() }
        .onChange(of: controlsActive) { _, active in
            if active { categorySidebarCollapsed = false }
            updatePreviewAvailability()
        }
        .onChange(of: guideHasFocus) { _, focused in
            #if os(tvOS)
            if focused && !isSearching { categorySidebarCollapsed = true }
            #endif
            updatePreviewAvailability()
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
        .background {
            LiveTViOSLinkObserver(
                model: model,
                isActive: isActive && activity.acceptsInteraction,
                isAuthorized: isProfileAuthorized(),
                isLoading: isInitialCatalogLoading,
                performLink: performLink
            )
        }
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
    }

    private var lifecycleContent: some View {
        browsingObservedContent
        .onChange(of: scenePhase, initial: true) { _, _ in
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
            if !active {
                if wasActive {
                    homeModel?.cancelRequest()
                    if !model.channels.isEmpty { imports.saveLastSeen(from: model) }
                }
                enrollment.invalidate()
                loadedRequest = nil
                pendingServerConnection = false
                pendingIPTVConnection = false
                pendingIPTVPlaylist = nil
                pendingSheetWatch = nil
                pendingMultiviewFavorite = nil
                sheet = nil
                cancelChannelSequenceTask()
                if !hasAuthorizedExternalPlayback {
                    leaveMultiview()
                    multiview.setActive(false)
                    playback.stop()
                    #if os(tvOS)
                    if wasActive { preview.resetDestinationEntryFocus() }
                    #endif
                }
            }
            HandoffDiagnostics.emit("LIVE_TV event=destinationActive active=\(active) channels=\(model.channels.count)")
            if active {
                hasBeenActive = true
                model.synchronizeClock()
                if guideOffset == 0, timelineOffset == 0 {
                    let current = LiveTVImportModel.guideStart(at: model.now)
                    if timeAnchor != current { timeAnchor = current }
                }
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
        .onChange(of: multiview.panes.count) { previous, current in
            if previous > 1, current == 1 { finishSinglePictureMultiview() }
        }
        #if os(tvOS)
        .onChange(of: multiview.isEnabled && isActive && isProfileAuthorized(), initial: true) { _, presented in
            workspace?.isPresented = presented
        }
        #endif
        .onAppear(perform: updatePlaybackAvailability)
        .onDisappear(perform: handleDisappearance)
    }

    private func handleDisappearance() {
        #if os(tvOS)
        if isActive, isProfileAuthorized(), workspace?.isTransferring == true { return }
        #endif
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
        #if os(tvOS)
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
                        searchScopePicker
                        if searchScope == .channels {
                            LiveTVSearchSummary(channelCount: model.visibleChannels.count, category: model.category)
                        }
                        searchResults(closeSearch: dismissSearch)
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
            LiveTVGuidePlacement(frame: layout.browseFrame, canvasWidth: canvasWidth) {
                browsingContent(layout)
            }
            .transition(.opacity)
        }
        #else
        LiveTVGuidePlacement(frame: layout.contentFrame, canvasWidth: canvasWidth) {
            browsingContent(layout)
        }
        #endif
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
                                sourceNames: LiveTVScanSourcesView.sourceNames(for: imports.configuration)
                            )
                        }
                    }
                }
            }

        }
    }

    private func requestServerConnection() {
        pendingSheetWatch = nil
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
            tune(selection.route.channelID, fromGuide: false)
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
        tune(request.route.channelID, fromGuide: false)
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

    private func usesCategoryDirectory(_ layout: LiveTVPreviewLayout) -> Bool {
        #if os(iOS)
        showsCategoryDirectory && layout.availableSidebarWidth == 0
        #else
        false
        #endif
    }

    private func browsingContent(_ layout: LiveTVPreviewLayout) -> some View {
        LiveTVBrowseLayout(
            layout: layout, extendsGuideToEdges: !usesCategoryDirectory(layout) && !isSearching
        ) {
            browsingHeader(layout)
        } sidebar: {
            browsingSidebar
        } guide: {
            VStack(spacing: LiveTVLayout.toolbarGuideGap) {
                #if os(tvOS)
                if layout.availableSidebarWidth == 0 {
                    browseToolbar(layout)
                }
                #endif
                if usesCategoryDirectory(layout) && !isSearching {
                    if isInitialCatalogLoading || model.categoryChannelCount(nil) == 0 {
                        guideBrowser(closeSearch: closeSearch)
                    } else {
                        LiveTVCategoryDirectory(
                            categories: model.browsingCategories, totalCount: model.categoryChannelCount(nil),
                            returnCategory: categoryDirectoryReturnID, select: { showCategory($0) }
                        )
                    }
                } else if isSearching {
                    #if os(tvOS)
                    searchScopePicker
                    #endif
                    searchResults(closeSearch: closeSearch)
                } else {
                    guideBrowser(
                        closeSearch: closeSearch,
                        leadingExit: layout.availableSidebarWidth > 0 && categorySidebarCollapsed
                            ? revealCategories : nil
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
                    model: model, configuration: browseConfiguration, serverChoices: serverChoices, active: $controlsActive,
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
        #if os(tvOS)
        .liveTVFocusGate(!controlsActive && !model.guideChannels.isEmpty)
        #endif
    }

    @ViewBuilder
    private func browsingHeader(_ layout: LiveTVPreviewLayout) -> some View {
        #if os(iOS)
        if layout.heroHeight > 0 {
            Color.clear
                .frame(height: layout.heroHeight)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        #else
        ZStack(alignment: .bottomLeading) {
            LiveTVPreviewHero(
                channel: heroChannel, program: heroProgram, layout: layout,
                watch: { if let id = heroChannel?.id { tune(id) } },
                watchTitle: multiviewSelection?.title,
                isLoading: isInitialCatalogLoading,
                activityLabel: previewActivity?.channelID == heroChannel?.id ? previewActivity?.label : nil,
                showsProgrammeArtwork: !showsGuideVideo && !isSearching,
                reservesPhysicalRightCorner: previewStyle == .topRight
            )
            .opacity(isSearching ? 0 : 1)
            .allowsHitTesting(!isSearching)
            .accessibilityHidden(isSearching)
            .onGeometryChange(for: CGFloat?.self) { [previewStyle] geometry in
                previewStyle == .topRight ? geometry.size.height : nil
            } action: { cornerHeaderHeight = $0 }
        }
        #endif
        if let multiviewSelection {
            LiveTVMultiviewGuideSelectionHeader(
                selection: multiviewSelection, cancel: finishMultiviewSelection)
        }
        if heroIsGuideOnly && !isSearching {
            Text("Guide only · This server's Live TV playback mode isn't supported yet.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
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
            selectedID: $selectedChannelID, selectedRowID: $selectedRowID,
            railActive: $controlsActive, focusedProgram: $focusedProgram, hasFocus: $guideHasFocus,
            topRequest: topRequest, nowRequest: nowRequest, guideOffset: $guideOffset,
            timeAnchor: $timeAnchor, timelineOffset: $timelineOffset,
            restoreFocusRequest: preview.focusRestoreRequest,
            isPresented: isActive && isGuidePresented && sheet == nil,
            isRestoringFocus: preview.isRestoringGuideFocus,
            restoresPlaybackFocus: preview.restoresPlaybackFocus, watchOrigin: preview.watchOrigin,
            focusRestored: {
                preview.completeGuideFocusRestore($0, focusedChannelID: selectedChannelID)
            },
            tune: { tune($0.channelID, origin: $0) },
            details: { sheet = .program($0) },
            replay: { tune($0.channelID, archiveProgram: $0) }, openControls: openSearch,
            openSources: { sheet = .sources }, openGuideTime: { sheet = .guideTime },
            openToolbar: usesNativeFullscreen && !isSearching && multiviewSelection == nil
                && playback.pendingWatchChannelID == nil ? nil : {
                if playback.pendingWatchChannelID != nil {
                    playback.cancelWatch()
                    return
                }
                guard !preview.isRestoringGuideFocus else { return }
                if isSearching {
                    closeSearch()
                    return
                }
                if multiviewSelection != nil {
                    finishMultiviewSelection()
                    return
                }
                if let leadingExit {
                    leadingExit()
                    return
                }
                controlsActive = true
                sidebarRestoresCategoryFocus = false
                categorySidebarCollapsed = false
                toolbarFocusRequest &+= 1
            },
            isLoading: isInitialCatalogLoading,
            loadFailed: interruptedRequest == reloadRequest || imports.catalogPhase == .failed || libraryIssue != nil || libraryGuideIssue != nil,
            reload: { reloadLibrary?(); requestCatalogRefresh() },
            openChannelManagement: { sheet = .organization },
            hideChannel: hideChannel,
            selectionAction: multiviewSelection?.title,
            selectedChannelIDs: multiviewSelection == nil ? [] : Set(multiview.panes.compactMap { $0.channel?.id }),
            libraryCatalog: libraryCatalogRevision,
            loadLibraryGuide: publishLibraryGuide,
            openLibraryItem: onOpenTitle == nil ? nil : openLibraryItem,
            leadingExit: leadingExit,
            previewChannel: previewChannelSelection
        )
    }

    private var previewChannelSelection: ((LiveTVGuideRowID) -> Void)? {
        #if os(iOS)
        { row in
            leaveSearchForChannel(row.channelID)
            tune(row.channelID, origin: row, expandsPlayer: false)
        }
        #else
        nil
        #endif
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

    #if os(tvOS)
    private var searchScopePicker: some View {
        Picker("Search in", selection: $searchScope) {
            Text("Channels").tag(LiveTVSearchScope.channels)
            Text("Programs").tag(LiveTVSearchScope.programs)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 640, alignment: .leading)
        .accessibilityIdentifier("live-tv-search-scope")
        .onChange(of: searchScope) { _, _ in
            focusedProgram = nil
            playback.focus(nil)
        }
    }
    #endif

    @ViewBuilder
    private func searchResults(closeSearch: @escaping () -> Void) -> some View {
        #if os(iOS)
        if isInitialCatalogLoading || model.channels.isEmpty {
            guideBrowser(closeSearch: closeSearch)
        } else {
            LiveTVMobileSearchResults(
                model: model, imports: imports,
                selectCategory: { category in
                    guard model.matchingCategories.contains(category) else { return }
                    showCategory(category)
                },
                watch: { channel in
                    guard model.programmeSearchChannelIDs.contains(channel.id) else { return }
                    leaveSearchForChannel(channel.id)
                    tune(channel.id, expandsPlayer: false)
                },
                details: { sheet = .program($0) }
            )
        }
        #else
        if searchScope == .channels {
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
            .background { LiveTVGuidePanel().allowsHitTesting(false).accessibilityHidden(true) }
        } else if model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView {
                Label("Search programs", systemImage: "magnifyingglass")
            } description: {
                Text("Search for a program in your available guide.")
            }
        } else {
            ScrollView {
                LiveTVProgramSearchView(
                    imports: imports, model: model, query: model.query,
                    watch: { tune($0.id) },
                    showDetails: { sheet = .program($0) }
                )
                .padding(LiveTVLayout.sectionGap)
            }
            .accessibilityIdentifier("live-tv-program-search-results")
        }
        #endif
    }

    private var hidesAppNavigation: Bool {
        #if os(tvOS)
        if multiview.isEnabled { return isActive }
        return preview.suppressesNavigation(isActive: isActive, isSearching: isSearching)
        #else
        if showingMultiview { return isActive }
        return preview.suppressesNavigation(isActive: isActive)
        #endif
    }

    private var showingMultiview: Bool { multiview.isEnabled && multiviewSelection == nil }
    private var usesMultiviewLayout: Bool {
        showingMultiview || (isMultiviewWorkspace && multiview.panes.count > 1)
    }
    private var isMultiviewWorkspace: Bool {
        #if os(tvOS)
        multiview.isEnabled
        #else
        false
        #endif
    }
    private var isGuidePresented: Bool { !showingMultiview && !preview.isExpanded }

    #if os(tvOS)
    private var guideHandoff: LiveTVPreviewHandoff {
        guard preview.isExpanded, !multiview.isEnabled, let guideSlideID else { return .none }
        guard completedGuideSlide == guideSlideID else { return .dismissingGuide }
        return previewStyle == .behindGuide ? .readyForCover : .none
    }
    #endif

    private func beginMultiviewSelection(_ selection: LiveTVMultiviewSelection) {
        guard activity.acceptsInteraction, multiview.isEnabled else { return }
        #if os(tvOS)
        guideSlideID = nil
        #endif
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
        #if os(tvOS)
        if !preview.hasRequestedInitialGuideFocus,
           model.guideChannels.first != nil || imports.catalogPhase == .idle || imports.catalogPhase == .loading {
            return true
        }
        #endif
        return preview.isRestoringGuideFocus
    }

    private func focusInitialChannelIfNeeded() {
        #if os(tvOS)
        if startsWithCategories && preview.requestInitialCategoryFocus(
            isActive: isActive, hasOverlay: isSearching || sheet != nil || needsPreviewChoice
        ) {
            controlsActive = true
            sidebarLastFocusedControl = .category(model.category)
            sidebarRestoresCategoryFocus = true
            categoryFocusRequest &+= 1
            return
        }
        guard let row = preview.requestInitialGuideFocus(
            isActive: isActive, hasOverlay: isSearching || sheet != nil || needsPreviewChoice,
            preferredRow: selectedRowID
        ) else { return }
        selectedRowID = row
        selectedChannelID = row.channelID
        focusedProgram = nil
        controlsActive = false
        #endif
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

    #if os(tvOS)
    private var showsGuideVideo: Bool {
        guard previewStyle != .off, !isSearching, let current = playback.preparation.current,
              current.archiveProgram == nil, current.id == previewVideoID else { return false }
        if preview.isHoldingWatchedChannel { return true }
        guard current.channel.id == heroChannel?.id else { return false }
        guard let focusedProgram else { return true }
        return focusedProgram.channelID == current.channel.id
            && focusedProgram.id == model.currentProgram(for: current.channel.id)?.id
    }
    #endif

    private var heroIsGuideOnly: Bool {
        guard let channel = heroChannel, let reference = imports.serverChannelReferences[channel.id] else {
            return false
        }
        return imports.serverSources.first(where: { $0.id == reference.sourceID })?
            .availability?.status == .unsupportedPlaybackMode
    }

    private func updatePreviewAvailability() {
        #if os(tvOS)
        let canFollowFocus = guideHasFocus
        #else
        let canFollowFocus = true
        #endif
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
        #if os(tvOS)
        if !preview.isExpanded { guideSlideID = nil }
        #endif
        preview.watch(prepared.channel.id)
        return true
    }

    private func leavePlaybackForGuide() {
        let prepared = playback.preparation.current ?? playback.preparation.retainedForReplacement
        let leaving = prepared?.channel.id
        returnToGuide()
        guard (!previewAfterWatching || prepared?.archiveProgram != nil),
              !multiview.isEnabled, !hasAuthorizedExternalPlayback else { return }
        playback.stop(returningToGuideFrom: leaving)
        multiview.stop()
        updatePlaybackAvailability()
    }

    private func returnToGuide() {
        playback.cancelWatch()
        model.synchronizeClock()
        controlsActive = false
        #if os(tvOS)
        preview.returnToGuide()
        #else
        preview.returnToGuide(restoresFocus: false)
        #endif
    }

    private func openSearch() {
        playback.cancelWatch()
        guard !isSearching else {
            searchFocusRequest &+= 1
            return
        }
        #if os(tvOS)
        onExpandedChange(true)
        #endif
        searchOrigin = LiveTVSearchBookmark(
            category: model.category, row: selectedRowID,
            guideOffset: guideOffset, timeAnchor: timeAnchor, timelineOffset: timelineOffset
        )
        #if os(iOS)
        searchRetainsToolbar = true
        model.category = nil
        #endif
        guideOffset = 0
        timelineOffset = 0
        timeAnchor = LiveTVImportModel.guideStart(at: model.now)
        #if os(tvOS)
        selectedRowID = model.guideChannels.first?.id
        selectedChannelID = selectedRowID?.channelID
        focusedProgram = nil
        #endif
        controlsActive = true
        isSearching = true
        searchFocusRequest &+= 1
    }

    private func closeSearch() {
        playback.cancelWatch()
        guard isSearching else {
            #if os(iOS)
            model.query = ""
            #endif
            return
        }
        let selectedCategory = pendingSearchCategory.flatMap {
            model.matchingCategories.contains($0) ? $0 : nil
        }
        pendingSearchCategory = nil
        if let selectedCategory {
            showCategory(selectedCategory)
            return
        }
        model.query = ""
        if let bookmark = searchOrigin {
            #if os(iOS)
            model.category = bookmark.category.flatMap { category in
                model.browsingCategories.contains(where: { $0.name == category }) ? category : nil
            }
            #endif
            guideOffset = bookmark.guideOffset
            timeAnchor = bookmark.timeAnchor
            timelineOffset = bookmark.timelineOffset
            if let origin = bookmark.row, let row = model.guideRow(for: origin.channelID, preferring: origin.section) {
                selectedRowID = row
                selectedChannelID = row.channelID
            }
        }
        searchOrigin = nil
        isSearching = false
        #if os(tvOS)
        sidebarLastFocusedControl = .search
        revealCategories()
        #else
        enterGuide()
        #endif
    }

    private func showCategory(_ category: String?, enteringGuide: Bool = true, keepsFavoriteFilter: Bool = false) {
        playback.cancelWatch()
        if !keepsFavoriteFilter { _ = model.selectFavoriteFilter(nil) }
        model.query = ""
        model.category = category
        categoryDirectoryReturnID = category
        showsCategoryDirectory = false
        isSearching = false
        searchOrigin = nil
        guideOffset = 0
        timelineOffset = 0
        selectedRowID = model.guideChannels.first?.id
        selectedChannelID = selectedRowID?.channelID
        focusedProgram = nil
        topRequest &+= 1
        if enteringGuide { enterGuide() }
    }

    #if os(iOS)
    private func leaveSearchForChannel(_ id: String) {
        guard isSearching else { return }
        closeSearch()
        if !model.visibleChannels.contains(where: { $0.id == id }) {
            model.category = nil
        }
    }
    #endif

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
            categoryDirectoryReturnID = nil
        }
        searchOrigin = nil
        guideOffset = 0
        timelineOffset = 0
        selectedRowID = model.guideChannels.first?.id
        selectedChannelID = selectedRowID?.channelID
        focusedProgram = nil
        topRequest &+= 1
    }

    private func showCategories() {
        playback.cancelWatch()
        model.query = ""
        model.category = nil
        isSearching = false
        searchOrigin = nil
        showsCategoryDirectory = true
        searchFocusRequest = 0
        controlsActive = true
    }

    private func enterGuide() {
        controlsActive = false
        guard isActive else { return }
        #if os(tvOS)
        preview.requestBrowsingFocus()
        #endif
    }

    private func hideChannel(_ channel: LiveTVChannel, from row: LiveTVGuideRowID) {
        let replacement = LiveTVGuideFocusTarget.rowAfterHiding(row, in: model.guideChannels)
        guard model.hideChannel(channel) else { return }
        selectedRowID = replacement
        selectedChannelID = replacement?.channelID
        focusedProgram = nil
        if replacement != nil {
            enterGuide()
        } else {
            controlsActive = true
            if !multiview.isEnabled && preview.followsFocus && !preview.isHoldingWatchedChannel { playback.stop() }
            toolbarFocusRequest &+= 1
        }
    }

    private func applyViewSettings() {
        guard let settings = viewSettingsStore?.load() else { return }
        if startsWithCategories != settings.startsWithCategories {
            startsWithCategories = settings.startsWithCategories
            showsCategoryDirectory = settings.startsWithCategories
            if settings.startsWithCategories { model.category = nil }
        }
        model.sort = settings.sortByName ? .name : .channelNumber
        model.cleanChannelNames = settings.cleanChannelNames
        model.favoritesOnly = settings.favoritesOnly
        model.guideOnly = settings.guideOnly
        model.showsRecentChannels = settings.showsRecentChannels
        preview.setKeepWatchingWhileBrowsing(settings.keepWatchingWhileBrowsing)
        #if os(tvOS)
        let wasPreviewing = preview.followsFocus
        previewStyle = settings.previewStyle
        previewAfterWatching = settings.previewAfterWatching && settings.allowsAutomaticPreview
        needsPreviewChoice = !settings.hasChosenAutoPreview
        preview.setFollowsFocus(settings.allowsAutomaticPreview)
        if wasPreviewing && !settings.allowsAutomaticPreview && !preview.isExpanded
            && playback.pendingWatchChannelID == nil && !multiview.isEnabled && !hasAuthorizedExternalPlayback {
            playback.stop()
        }
        #else
        previewAfterWatching = settings.previewAfterWatching
        #endif
    }

    private var showsPreviewIntroduction: Bool {
        #if os(tvOS)
        needsPreviewChoice && isActive && scenePhase == .active && isProfileAuthorized()
            && !sourceApplicationFailed && (sources?.hasLoaded ?? true)
            && !model.channels.isEmpty && sheet == nil && !preview.isExpanded && !multiview.isEnabled
        #else
        false
        #endif
    }

    private func choosePreviews(_ style: LiveTVPreviewStyle) {
        guard isActive, scenePhase == .active, isProfileAuthorized(),
              needsPreviewChoice, let viewSettingsStore else { return }
        var settings = viewSettingsStore.load()
        settings.choosePreviewStyle(style)
        viewSettingsStore.save(settings)
        applyViewSettings()
    }

    private func persistViewFilters() {
        guard let viewSettingsStore else { return }
        let current = viewSettingsStore.load()
        var settings = current
        settings.sortByName = model.sort == .name
        settings.favoritesOnly = model.favoritesOnly
        settings.guideOnly = model.guideOnly
        if settings != current { viewSettingsStore.save(settings) }
    }

    private func tune(_ id: String, origin: LiveTVGuideRowID? = nil, expandsPlayer: Bool = true,
                      archiveProgram: LiveTVProgram? = nil, fromGuide: Bool = true) {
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
        showsCategoryDirectory = false
        if let archiveProgram {
            guard multiviewSelection == nil, !multiview.isEnabled, id == archiveProgram.channelID,
                  imports.isProgramSearchResultAvailable(archiveProgram, catalog: model) else { return }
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
        let selectedOrigin = !preview.isExpanded && selectedRowID?.channelID == id ? selectedRowID : nil
        let shouldUpdateSequence = !preview.isExpanded
        #if os(tvOS)
        if !preview.isExpanded, expandsPlayer {
            guideSlideID = fromGuide && !isSearching && !multiview.isEnabled && archiveProgram == nil ? UUID() : nil
            let playingBehindGuide = previewStyle == .behindGuide && showsGuideVideo
                && playback.preparation.current?.channel.id == id && archiveProgram == nil
            HandoffDiagnostics.emit("LIVE_TV event=watchSelect playingBehindGuide=\(playingBehindGuide) slidesGuide=\(guideSlideID != nil)")
        }
        #endif
        playback.watch(id, origin: origin ?? selectedOrigin, expandsPlayer: expandsPlayer, archiveProgram: archiveProgram)
        if shouldUpdateSequence {
            cancelChannelSequenceTask()
            let revision = channelSequenceRevision
            #if os(tvOS)
            let isProgramSearch = isSearching && searchScope == .programs
            let programSearchAllowed = isProgramSearch ? model.programmeSearchChannelIDs : []
            let unhiddenCatalog = isProgramSearch ? model.unhiddenCatalogChannels : []
            let guideSnapshot = isProgramSearch ? [] : model.guideChannels
            let rowCount = isProgramSearch ? unhiddenCatalog.count : guideSnapshot.count
            let builder: @Sendable () -> LiveTVChannelSequence = {
                let channels: [LiveTVChannel]
                if isProgramSearch {
                    channels = unhiddenCatalog.filter { programSearchAllowed.contains($0.id) }
                } else {
                    channels = guideSnapshot.map(\.channel)
                }
                return LiveTVChannelSequence(channels: channels)
            }
            #else
            let guideSnapshot = model.guideChannels
            let rowCount = guideSnapshot.count
            let builder: @Sendable () -> LiveTVChannelSequence = {
                LiveTVChannelSequence(channels: guideSnapshot.map(\.channel))
            }
            #endif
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
        #if os(tvOS)
        onExpandedChange(true)
        #endif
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
        #if os(iOS)
        tune(id, expandsPlayer: preview.isExpanded)
        #else
        tune(id)
        #endif
    }

    private func performLink(_ link: LiveTVLink) -> LiveTVLinkReceiver<LiveTViOSLinkReadiness>.Outcome {
        guard isActive, activity.acceptsInteraction else { return .retry }
        guard isProfileAuthorized() else { return .refused("profile-not-authorized") }
        if case .open = link { return .done }
        if isInitialCatalogLoading { return .retry }
        guard !multiview.isEnabled else { return .refused("multiview") }
        func showGuide() {
            sheet = nil
            if preview.isExpanded, playback.ownsPlayerPresentation(playback.presentationID) {
                leavePlaybackForGuide()
            }
        }
        switch link {
        case .open:
            return .done
        case let .search(query):
            showGuide()
            openSearch()
            model.query = query
            return .done
        case let .watch(channelID):
            guard model.unhiddenCatalogChannels.contains(where: { $0.id == channelID }) else {
                return .refused("channel-not-available")
            }
            if isSearching { closeSearch() }
            sheet = nil
            tune(channelID)
            return .done
        case let .smartGuide(id):
            guard model.favoriteFilterList.contains(where: { $0.id == id }) else { return .refused("smart-guide-not-found") }
            showGuide()
            if isSearching { closeSearch() }
            if model.selectFavoriteFilter(id) {
                showCategory(model.category, enteringGuide: false, keepsFavoriteFilter: true)
            }
            return .done
        case .myChannels:
            showGuide()
            if isSearching { closeSearch() }
            showCategory(nil)
            return .done
        }
    }
}

private struct LiveTViOSLinkReadiness: Equatable {
    let isActive: Bool
    let isAuthorized: Bool
    let isLoading: Bool
    let lineupRevision: Int
    let smartGuideIDs: [String]
}

private struct LiveTViOSLinkObserver: View {
    let model: LiveTVModel
    let isActive: Bool
    let isAuthorized: Bool
    let isLoading: Bool
    let performLink: (LiveTVLink) -> LiveTVLinkReceiver<LiveTViOSLinkReadiness>.Outcome

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .modifier(LiveTVLinkReceiver(
                readiness: LiveTViOSLinkReadiness(
                    isActive: isActive,
                    isAuthorized: isAuthorized,
                    isLoading: isLoading,
                    lineupRevision: model.lineupRevision,
                    smartGuideIDs: model.favoriteFilterList.map(\.id)
                ),
                perform: performLink
            ))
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
#endif

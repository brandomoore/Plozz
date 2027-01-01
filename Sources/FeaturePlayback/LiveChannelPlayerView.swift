#if canImport(SwiftUI) && canImport(AVFoundation) && canImport(UIKit)
import AVFoundation
import CoreModels
import CoreNetworking
import CoreUI
import Observation
import SwiftUI
import UIKit

struct LiveChannelSessionReporting {
    let id: UUID
    let update: @MainActor (LiveTVPlaybackUpdate) -> Void
    let failed: @MainActor (LiveChannelFailureReport) -> Void
}

#if os(iOS)
@MainActor
public final class LiveChannelSystemSession {
    private let model: LiveChannelPlayerModel
    public var canPause: Bool { model.canPause }
    public var paused: Bool { model.phase == .paused }
    public var isComplete: Bool { model.phase == .completed }
    public var behindLiveSeconds: TimeInterval { model.behindLiveSeconds }

    public init(engine: any LiveChannelEngine, channelID: String, input: LiveChannelInput,
                trackPreferences: LiveChannelTrackPreferences, reportID: UUID,
                update: @escaping @MainActor (LiveTVPlaybackUpdate) -> Void,
                failed: @escaping @MainActor (LiveChannelFailureReport) -> Void) {
        model = LiveChannelPlayerModel(engine: engine, channelID: channelID, input: input,
                                       isAudible: false, allowsDisplayMatching: false, allowsFastJoin: true,
                                       trackPreferences: trackPreferences)
        model.setSessionReporting(.init(id: reportID, update: update, failed: failed))
        model.setWatching(false)
    }

    public func start() async { await model.start() }
    public func beginWatching() { model.setWatching(true) }
    public func togglePause() { model.togglePlayPause() }
    public func stop() { model.stop() }
}

public struct LiveChannelRotationTarget: Equatable {
    public let id: UUID
    public let canExpand: Bool
    public let expand: @MainActor () -> Void
    public let returnToGuide: @MainActor () -> Void

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.canExpand == rhs.canExpand
    }
}

public struct LiveChannelRotationTargetKey: PreferenceKey {
    public static var defaultValue: LiveChannelRotationTarget? { nil }
    public static func reduce(value: inout LiveChannelRotationTarget?, nextValue: () -> LiveChannelRotationTarget?) {
        value = nextValue() ?? value
    }
}

private struct LiveChannelSystemOverlaysHiddenKey: PreferenceKey {
    static var defaultValue: Bool { false }
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = nextValue() || value
    }
}

private struct LiveChannelSystemOverlays: ViewModifier {
    @State private var hidden = false

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(LiveChannelSystemOverlaysHiddenKey.self) { hidden = $0 }
            .statusBarHidden(hidden)
            .persistentSystemOverlays(hidden ? .hidden : .automatic)
    }
}

public extension View {
    func liveChannelSystemOverlays() -> some View {
        modifier(LiveChannelSystemOverlays())
    }
}
#endif

public struct LiveChannelPlayerView: View {
    @Environment(PlaybackSettingsModel.self) private var playbackSettingsModel: PlaybackSettingsModel?
    private let channelID: String
    @Environment(\.liveTVIsCornerPreview) private var isCornerPreview
    @Environment(\.liveTVShowsActivityInHeader) private var showsActivityInHeader
    private let title: String // l10n:content — provider-supplied channel name
    private let input: LiveChannelInput
    private let logoURL: URL?
    private let plozzChannelMood: LibraryChannelArtworkMood?
    private let makeEngine: @MainActor () throws -> any LiveChannelEngine
    private let onPreviousChannel: () -> Void
    private let onNextChannel: () -> Void
    private let isFavorite: Bool
    private let canToggleFavorite: Bool
    private let onToggleFavorite: () -> Void
    private let isExpanded: Bool
    private let isPreviewVisible: Bool
    private let onExpandPreview: (() -> Void)?
    private let previewReflectionHeight: CGFloat
    private let previewTopReflectionHeight: CGFloat
    private let previewLeadingReflectionWidth: CGFloat
    private let previewTrailingReflectionWidth: CGFloat
    private let usesNativeFullscreen: Bool
    private let isActive: Bool
    private let onReturnToGuide: (() -> Void)?
    private let playPauseRequest: Int
    private let onPlaybackStarted: () -> Void
    private let reportingID: UUID?
    private let onPlaybackUpdate: @MainActor (LiveTVPlaybackUpdate) -> Void
    private let onPlaybackFailed: @MainActor (LiveChannelFailureReport) -> Void
    private let onVideoAspectRatioChange: @MainActor (Double?) -> Void
    private let onPresentedFrameChange: @MainActor (Bool) -> Void
    private let onMeasuredResolution: @MainActor (String, Int) -> Void
    private let onMultiview: (() -> Bool)?
    private let outputGroup: LiveChannelOutputGroup?
    private let outputID: UUID?
    private let isAudible: Bool
    private let countsAsWatching: Bool
    private let isMultiview: Bool
    private let bufferAdaptation: LiveBufferAdaptationScope?
    private let trackPreferences: LiveChannelTrackPreferences?
    private let displayTransitionSettings: @MainActor () -> PlaybackSettings
    private let touchSkipIntervals: @MainActor () -> (backward: SkipInterval, forward: SkipInterval)
    private let touchLevelsEnabled: @MainActor () -> Bool
    private let networkBlock: LiveTVNetworkBlock?
    private let presentationControls: (@MainActor (LiveChannelPresentationContext) -> AnyView)?
    private let onExternalContinuationChanged: @MainActor (Bool) -> Void
    private let onRestoreUI: @MainActor () async -> Bool
    private let isAuthorized: Bool
    private let onStopPlayback: @MainActor () -> Void
    private let onOpenLibraryItem: ((LibraryChannelItem) -> Void)?
    private let program: LiveChannelProgramInfo?
    private let earlierPrograms: [LiveChannelProgramInfo]
    private let loadOnNow: @MainActor () -> [LiveChannelOnNowItem]
    private let onTuneChannel: ((String) -> Void)?
    private let guideOverlay: ((LiveChannelGuideEmbedding) -> AnyView)?

    @Environment(\.dismiss) private var dismiss
    #if os(tvOS)
    @Environment(\.retainedFullscreenWorkspace) private var workspace
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var autoHideVoiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(GlassPerformanceModel.self) private var glassPerformance: GlassPerformanceModel?
    @State private var model: LiveChannelPlayerModel?
    @State private var sourceTask: Task<Void, Never>?
    @State private var startWatchdog: Task<Void, Never>?
    @State private var fullscreenPresented = false
    @State private var fullscreenOwnsSurface = false
    @State private var returnsToGuideAfterFullscreen = false
    @State private var opensMultiviewAfterFullscreen = false
    @State private var videoHandoff: VideoPresentationHandoff?
    #if os(tvOS)
    @State private var audioGlow = VideoAudioGlowState()
    #endif
    @Environment(\.videoCardFocus) private var videoCardFocus
    @State private var engineInitializationFailed = false
    @State private var controlsVisible: Bool
    @State private var touchGestures = PlayerTouchGestureState()
    @State private var touchScrubbing = false
    @State private var touchBackgroundTapRevision = 0
    @State private var liveSubtitleViewport = VideoSubtitleViewport()
    @State private var tracksArePresented = false
    @State private var autoHideRevision = 0
    @State private var hudInactivity = PlaybackControlsInactivity()
    @State private var focusRevision = 0
    @State private var playbackStartPolicy = LiveChannelPlaybackStartPolicy<LiveChannelSource>()
    @State private var guidePresented = false
    @State private var pendingGuideOpen = false
    @State private var diagnosticsEnabled = false
    @State private var diagnosticsSampler = PlaybackDiagnosticsSampler()
    @State private var suspendedGlass = false
    @State private var suspendedGlassWasHDR = false
    @State private var displayTransition = LiveChannelDisplayTransition(
        displayCanSwitchMode: LiveDisplayModeMatching.isEnabled
    )
    @State private var displayTask: Task<Void, Never>?
    @State private var pendingDisplayMode: LiveTVDisplayMode?
    @State private var sourceLoadNeeded = false
    @State private var exitTask: Task<Void, Never>?
    @Environment(DisplayVeilModel.self) private var displayVeil: DisplayVeilModel?
    @FocusState private var focusedControl: LiveChannelControl?

    private var plozzChannelID: String? {
        if case .libraryChannel = input { return channelID }
        return nil
    }

    private var allowsDisplayMatching: Bool {
        LiveChannelDisplayPolicy.matchesDisplay(isExpanded: isExpanded, isMultiview: isMultiview)
    }

    private var hasInlineControls: Bool {
        #if os(iOS)
        !isExpanded && !isMultiview && onExpandPreview != nil
        #else
        false
        #endif
    }

    private var hasInteractiveControls: Bool { isExpanded || hasInlineControls }

    #if os(iOS)
    private var rotationTarget: LiveChannelRotationTarget? {
        guard isActive, isAuthorized, scenePhase == .active, !isMultiview,
              let model, sourceMatchesCurrentModel, model.hasPresentedFrame, !model.phase.isInterrupted,
              model.interruption == nil, model.networkBlock == nil, !model.continuesExternally,
              let reportingID, let onExpandPreview, let onReturnToGuide else { return nil }
        return LiveChannelRotationTarget(
            id: reportingID, canExpand: hasInlineControls && isPreviewVisible,
            expand: onExpandPreview, returnToGuide: onReturnToGuide
        )
    }
    #endif

    public init(
        channelID: String,
        title: String, // l10n:content — provider-supplied channel name
        input: LiveChannelInput,
        logoURL: URL?,
        plozzChannelMood: LibraryChannelArtworkMood? = nil,
        makeEngine: @escaping @MainActor () throws -> any LiveChannelEngine,
        onPreviousChannel: @escaping () -> Void,
        onNextChannel: @escaping () -> Void,
        isFavorite: Bool,
        canToggleFavorite: Bool,
        onToggleFavorite: @escaping () -> Void,
        isExpanded: Bool = true,
        isPreviewVisible: Bool = true,
        onExpandPreview: (() -> Void)? = nil,
        previewReflectionHeight: CGFloat = 0,
        previewTopReflectionHeight: CGFloat = 0,
        previewLeadingReflectionWidth: CGFloat = 0,
        previewTrailingReflectionWidth: CGFloat = 0,
        usesNativeFullscreen: Bool = false,
        isActive: Bool = true,
        onReturnToGuide: (() -> Void)? = nil,
        playPauseRequest: Int = 0,
        onPlaybackStarted: @escaping () -> Void = {},
        reportingID: UUID? = nil,
        onPlaybackUpdate: @escaping @MainActor (LiveTVPlaybackUpdate) -> Void = { _ in },
        onPlaybackFailed: @escaping @MainActor (LiveChannelFailureReport) -> Void = { _ in },
        onVideoAspectRatioChange: @escaping @MainActor (Double?) -> Void = { _ in },
        onPresentedFrameChange: @escaping @MainActor (Bool) -> Void = { _ in },
        onMeasuredResolution: @escaping @MainActor (String, Int) -> Void = { _, _ in },
        onMultiview: (() -> Bool)? = nil,
        outputGroup: LiveChannelOutputGroup? = nil,
        outputID: UUID? = nil,
        isAudible: Bool = true,
        countsAsWatching: Bool = false,
        isMultiview: Bool = false,
        bufferAdaptation: LiveBufferAdaptationScope? = nil,
        trackPreferences: LiveChannelTrackPreferences? = nil,
        displayTransitionSettings: @escaping @MainActor () -> PlaybackSettings = { .default },
        touchSkipIntervals: @escaping @MainActor () -> (backward: SkipInterval, forward: SkipInterval) = {
            (PlaybackSettings.default.skipBackwardInterval, PlaybackSettings.default.skipForwardInterval)
        },
        touchLevelsEnabled: @escaping @MainActor () -> Bool = { PlaybackSettings.default.volumeBrightnessGestures },
        networkBlock: LiveTVNetworkBlock? = nil,
        isAuthorized: Bool = true,
        presentationControls: (@MainActor (LiveChannelPresentationContext) -> AnyView)? = nil,
        onExternalContinuationChanged: @escaping @MainActor (Bool) -> Void = { _ in },
        onRestoreUI: @escaping @MainActor () async -> Bool = { false },
        onStopPlayback: @escaping @MainActor () -> Void = {},
        onOpenLibraryItem: ((LibraryChannelItem) -> Void)? = nil,
        program: LiveChannelProgramInfo? = nil,
        earlierPrograms: [LiveChannelProgramInfo] = [],
        loadOnNow: @escaping @MainActor () -> [LiveChannelOnNowItem] = { [] },
        onTuneChannel: ((String) -> Void)? = nil,
        guideOverlay: ((LiveChannelGuideEmbedding) -> AnyView)? = nil
    ) {
        self.channelID = channelID
        self.title = title
        self.input = input
        self.logoURL = logoURL
        self.plozzChannelMood = plozzChannelMood
        self.makeEngine = makeEngine
        self.onPreviousChannel = onPreviousChannel
        self.onNextChannel = onNextChannel
        self.isFavorite = isFavorite
        self.canToggleFavorite = canToggleFavorite
        self.onToggleFavorite = onToggleFavorite
        self.isExpanded = isExpanded
        self.isPreviewVisible = isPreviewVisible
        self.onExpandPreview = onExpandPreview
        self.previewReflectionHeight = previewReflectionHeight
        self.previewTopReflectionHeight = previewTopReflectionHeight
        self.previewLeadingReflectionWidth = previewLeadingReflectionWidth
        self.previewTrailingReflectionWidth = previewTrailingReflectionWidth
        self.usesNativeFullscreen = usesNativeFullscreen
        self.isActive = isActive
        self.onReturnToGuide = onReturnToGuide
        self.playPauseRequest = playPauseRequest
        self.onPlaybackStarted = onPlaybackStarted
        self.reportingID = reportingID
        self.onPlaybackUpdate = onPlaybackUpdate
        self.onPlaybackFailed = onPlaybackFailed
        self.onVideoAspectRatioChange = onVideoAspectRatioChange
        self.onPresentedFrameChange = onPresentedFrameChange
        self.onMeasuredResolution = onMeasuredResolution
        self.onMultiview = onMultiview
        self.outputGroup = outputGroup
        self.outputID = outputID
        self.isAudible = isAudible
        self.countsAsWatching = countsAsWatching
        self.isMultiview = isMultiview
        _controlsVisible = State(initialValue: isMultiview)
        self.bufferAdaptation = bufferAdaptation
        self.trackPreferences = trackPreferences
        self.displayTransitionSettings = displayTransitionSettings
        self.touchSkipIntervals = touchSkipIntervals
        self.touchLevelsEnabled = touchLevelsEnabled
        self.networkBlock = networkBlock
        self.isAuthorized = isAuthorized
        self.presentationControls = presentationControls
        self.onExternalContinuationChanged = onExternalContinuationChanged
        self.onRestoreUI = onRestoreUI
        self.onStopPlayback = onStopPlayback
        self.onOpenLibraryItem = onOpenLibraryItem
        self.program = program
        self.earlierPrograms = earlierPrograms
        self.loadOnNow = loadOnNow
        self.onTuneChannel = onTuneChannel
        self.guideOverlay = guideOverlay
    }

    public init(
        channelID: String,
        title: String, // l10n:content — provider-supplied channel name
        streamURL: URL,
        logoURL: URL?,
        httpHeaders: [String: String] = [:],
        makeEngine: @escaping @MainActor () throws -> any LiveChannelEngine,
        onPreviousChannel: @escaping () -> Void,
        onNextChannel: @escaping () -> Void,
        isFavorite: Bool,
        canToggleFavorite: Bool,
        onToggleFavorite: @escaping () -> Void,
        isExpanded: Bool = true,
        usesNativeFullscreen: Bool = false,
        isActive: Bool = true,
        onReturnToGuide: (() -> Void)? = nil,
        playPauseRequest: Int = 0,
        onPlaybackStarted: @escaping () -> Void = {},
        reportingID: UUID? = nil,
        onPlaybackUpdate: @escaping @MainActor (LiveTVPlaybackUpdate) -> Void = { _ in },
        onPlaybackFailed: @escaping @MainActor (LiveChannelFailureReport) -> Void = { _ in },
        onVideoAspectRatioChange: @escaping @MainActor (Double?) -> Void = { _ in },
        onMeasuredResolution: @escaping @MainActor (String, Int) -> Void = { _, _ in },
        onMultiview: (() -> Bool)? = nil,
        outputGroup: LiveChannelOutputGroup? = nil,
        outputID: UUID? = nil,
        isAudible: Bool = true,
        countsAsWatching: Bool = false,
        isMultiview: Bool = false,
        bufferAdaptation: LiveBufferAdaptationScope? = nil,
        trackPreferences: LiveChannelTrackPreferences? = nil,
        displayTransitionSettings: @escaping @MainActor () -> PlaybackSettings = { .default },
        touchSkipIntervals: @escaping @MainActor () -> (backward: SkipInterval, forward: SkipInterval) = {
            (PlaybackSettings.default.skipBackwardInterval, PlaybackSettings.default.skipForwardInterval)
        },
        touchLevelsEnabled: @escaping @MainActor () -> Bool = { PlaybackSettings.default.volumeBrightnessGestures },
        networkBlock: LiveTVNetworkBlock? = nil,
        isAuthorized: Bool = true,
        presentationControls: (@MainActor (LiveChannelPresentationContext) -> AnyView)? = nil,
        onExternalContinuationChanged: @escaping @MainActor (Bool) -> Void = { _ in },
        onRestoreUI: @escaping @MainActor () async -> Bool = { false },
        onStopPlayback: @escaping @MainActor () -> Void = {},
        onOpenLibraryItem: ((LibraryChannelItem) -> Void)? = nil,
        program: LiveChannelProgramInfo? = nil,
        loadOnNow: @escaping @MainActor () -> [LiveChannelOnNowItem] = { [] },
        onTuneChannel: ((String) -> Void)? = nil,
        guideOverlay: ((LiveChannelGuideEmbedding) -> AnyView)? = nil
    ) {
        self.init(
            channelID: channelID, title: title,
            input: .stream(url: streamURL, httpHeaders: httpHeaders), logoURL: logoURL,
            makeEngine: makeEngine, onPreviousChannel: onPreviousChannel, onNextChannel: onNextChannel,
            isFavorite: isFavorite, canToggleFavorite: canToggleFavorite, onToggleFavorite: onToggleFavorite,
            isExpanded: isExpanded, usesNativeFullscreen: usesNativeFullscreen, isActive: isActive,
            onReturnToGuide: onReturnToGuide, playPauseRequest: playPauseRequest,
            onPlaybackStarted: onPlaybackStarted, reportingID: reportingID,
            onPlaybackUpdate: onPlaybackUpdate, onPlaybackFailed: onPlaybackFailed,
            onVideoAspectRatioChange: onVideoAspectRatioChange, onMeasuredResolution: onMeasuredResolution,
            onMultiview: onMultiview,
            outputGroup: outputGroup, outputID: outputID, isAudible: isAudible,
            countsAsWatching: countsAsWatching, isMultiview: isMultiview, bufferAdaptation: bufferAdaptation,
            trackPreferences: trackPreferences,
            displayTransitionSettings: displayTransitionSettings,
            touchSkipIntervals: touchSkipIntervals,
            touchLevelsEnabled: touchLevelsEnabled,
            networkBlock: networkBlock, isAuthorized: isAuthorized, presentationControls: presentationControls,
            onExternalContinuationChanged: onExternalContinuationChanged,
            onRestoreUI: onRestoreUI, onStopPlayback: onStopPlayback,
            onOpenLibraryItem: onOpenLibraryItem, program: program, loadOnNow: loadOnNow,
            onTuneChannel: onTuneChannel, guideOverlay: guideOverlay
        )
    }

    #if os(iOS)
    @State private var tabletop = PlayerTabletop()
    @State private var tabletopRoutesWidth: CGFloat = 0

    private var playerLayout: PlayerTabletop {
        guard isExpanded, !isMultiview, !isCornerPreview, let model,
              !model.continuesExternally, !model.externalDisplayActive, !model.isPlayingAudioOnly
        else { return PlayerTabletop() }
        return tabletop
    }
    #endif

    private var showsPresentationControls: Bool {
        #if os(iOS)
        controlsVisible && isExpanded && (!touchScrubbing || playerLayout.isActive)
        #else
        controlsVisible && isExpanded && !touchScrubbing
        #endif
    }

    private var radioSurface: some View {
        LiveChannelRadioSurface(
            station: title, program: program, logoURL: logoURL,
            showsCaption: !hasInteractiveControls || !controlsVisible, expanded: isExpanded && !isMultiview
        )
        .id(channelID)
        .allowsHitTesting(false)
    }

    private var playerSurface: some View {
        let corner = isCornerPreview && !isExpanded && !isMultiview
        let ignoredEdges: Edge.Set = hasInlineControls || isMultiview || corner ? [] : .all
        return ZStack {
            (hasInlineControls || isMultiview ? Color.clear : Color.black)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.all, edges: ignoredEdges)

            if let model {
                let sourceMatches = model.matchesSource(
                    channelID: channelID,
                    input: input
                )
                let surfaceZoom = corner ? PlayerVideoZoom(mode: .fit) : model.videoZoom.settings
                let showsRadio = sourceMatches && model.isPlayingAudioOnly && isActive && isAuthorized
                    && networkBlock == nil && model.networkBlock == nil && model.interruption == nil
                    && !model.continuesExternally
                let showsReflection = hasInlineControls && !reduceTransparency && isActive
                    && scenePhase == .active && !model.continuesExternally
                #if os(tvOS)
                let showsAudioGlow = videoCardFocus?.audible == true && sourceMatches && model.hasStartedPlayback
                    && isActive && isAuthorized && scenePhase == .active && !reduceTransparency
                    && (videoCardFocus?.cornerRadius ?? 0) > 0 && !model.continuesExternally
                    && model.interruption == nil && model.networkBlock == nil
                #endif
                ZStack {
                    VideoSurfaceContainer(
                        engine: model.engine, zoom: surfaceZoom,
                        aspectRatio: model.videoAspectRatio,
                        subtitleViewport: liveSubtitleViewport,
                        needsPictureSubtitles: model.selectedSubtitleID != nil && model.subtitles.style.positionReference == .picture,
                        reflectionHeight: showsReflection ? previewReflectionHeight : 0,
                        topReflectionHeight: showsReflection ? previewTopReflectionHeight : 0,
                        leadingReflectionWidth: showsReflection ? previewLeadingReflectionWidth : 0,
                        trailingReflectionWidth: showsReflection ? previewTrailingReflectionWidth : 0,
                        previewCornerRadius: hasInlineControls ? PlozzTheme.Metrics.Radius.content : 0,
                        reflectionIsActive: sourceMatches && model.hasPresentedFrame
                            && model.interruption == nil && model.networkBlock == nil,
                        ambientMode: isExpanded && !isMultiview && !isCornerPreview && sourceMatches
                            && isActive && isAuthorized && !showsRadio && !model.continuesExternally
                            && model.interruption == nil && networkBlock == nil && model.networkBlock == nil
                            && model.hasPresentedFrame && model.videoZoom.profileSettings?.settings.ambientMode == true
                    )
                    #if os(tvOS)
                    .preference(key: LiveTVPreviewVideoKey.self, value:
                        showsActivityInHeader && isActive && isAuthorized && sourceMatches
                            && model.sessionReportingID == reportingID && model.hasPresentedFrame
                            && model.interruption == nil && model.networkBlock == nil && networkBlock == nil
                            && !model.continuesExternally ? reportingID : nil)
                    #endif

                    if sourceMatches, model.networkBlock == nil, !model.continuesExternally {
                        LiveChannelSubtitleSurface(model: model, viewport: liveSubtitleViewport, zoom: surfaceZoom)
                            .allowsHitTesting(false)
                    }

                    if isMultiview, showsRadio { radioSurface }
                    if isMultiview,
                       !sourceMatches || !model.hasStartedPlayback || model.interruption != nil {
                        VideoLoadingPlaceholder(isLoading: !sourceMatches || (
                            model.interruption == nil && model.networkBlock == nil && model.phase != .paused
                        ))
                    }
                }
                #if os(iOS)
                .tabletopPicture(playerLayout)
                .externalVideoDisplay(
                    eligible: isExpanded && isActive && isAuthorized && permitsExternalPresentation && !isCornerPreview
                        && sourceMatches && model.hasPresentedFrame && !model.continuesExternally
                        && model.interruption == nil && networkBlock == nil && model.networkBlock == nil,
                    deviceSceneIsActive: scenePhase == .active,
                    changed: model.setExternalDisplayActive
                )
                #endif
                .videoCardFocusSurface { focused in
                    #if os(tvOS)
                    VideoAudioGlow(state: audioGlow, isActive: showsAudioGlow,
                                   cornerRadius: videoCardFocus?.cornerRadius ?? 0, isFocused: focused)
                    #endif
                }
                .modifier(SpatialBoostAlert(
                    prompt: isExpanded && isActive && isAuthorized && !isMultiview && sourceMatches
                        && model.networkBlock == nil && !model.continuesExternally ? model.audioEffects.spatialBoostPrompt : nil,
                    resolve: model.resolveSpatialBoost
                ))
                #if os(tvOS)
                .onChange(of: showsAudioGlow, initial: true) { _, enabled in
                    audioGlow.update(engine: model.engine, enabled: enabled)
                }
                .onChange(of: ObjectIdentifier(model.engine)) { _, _ in
                    audioGlow.update(engine: model.engine, enabled: showsAudioGlow)
                }
                .onDisappear { audioGlow.stop() }
                .transition(isMultiview && !reduceMotion ? .opacity : .identity)
                #else
                .transition(isMultiview && !reduceMotion
                    ? .scale(scale: 0.94).combined(with: .opacity) : .identity)
                #endif
                .ignoresSafeArea(.all, edges: ignoredEdges)

                #if os(iOS)
                if hasInlineControls {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if controlsVisible { dismissControls() }
                            else { revealControls() }
                        }
                        .accessibilityRepresentation {
                            if !controlsVisible { Button("Show controls", action: revealControls) }
                        }
                } else if isExpanded {
                    mobileGestureSurface(model: model)
                }
                #endif

                if !isMultiview, showsRadio {
                    radioSurface
                        .ignoresSafeArea(.all, edges: ignoredEdges)
                } else if !isMultiview,
                   !sourceMatches || !model.hasPresentedFrame || (!isExpanded && model.interruption != nil) {
                    Rectangle()
                        .fill(.black)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea(.all, edges: ignoredEdges)
                        .allowsHitTesting(false)
                }

                #if os(tvOS)
                if isExpanded, diagnosticsEnabled, sourceMatches, model.hasStartedPlayback {
                    PlaybackDiagnosticsOverlay(
                        diagnostics: diagnosticsSampler.latest,
                        televisionControlsLayout: model.subtitles.controlsLayout
                    )
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .allowsHitTesting(false)
                        .ignoresSafeArea()
                        .transition(.opacity)
                }
                #endif

                if let networkBlock = model.networkBlock {
                    LiveChannelNetworkStatus(block: networkBlock)
                } else if hasInteractiveControls {
                    #if os(tvOS)
                    if !controlsVisible, !sourceMatches || model.interruption == nil {
                        LiveChannelRevealSurface(onReveal: revealControls)
                            .accessibilityLabel("Show controls")
                            .focused($focusedControl, equals: .surface)
                            .transition(.identity)
                    }
                    #endif

                    if controlsVisible || touchGestures.skip != nil,
                       hasInlineControls || !sourceMatches || model.interruption == nil {
                        LiveChannelOverlay(
                            title: title,
                            logoURL: logoURL,
                            plozzChannelID: plozzChannelID,
                            plozzChannelMood: plozzChannelMood,
                            channelID: channelID,
                            input: input,
                            program: program,
                            earlierPrograms: earlierPrograms,
                            libraryItem: sourceMatches ? model.engine.currentLibraryItem : nil,
                            openLibraryItem: onOpenLibraryItem,
                            phase: sourceMatches ? model.phase : .loading,
                            isAtLiveEdge: sourceMatches ? model.isAtLiveEdge : true,
                            behindLiveSeconds: sourceMatches ? model.behindLiveSeconds : 0,
                            canPause: sourceMatches && model.canPause,
                            canGoLive: sourceMatches && model.canGoLive,
                            seekWindowSeconds: sourceMatches
                                ? model.archiveSeekRange?.upperBound ?? model.seekWindowSeconds : nil,
                            seekWithoutPausing: playbackSettingsModel?.settings.seekWithoutPausing
                                ?? displayTransitionSettings().seekWithoutPausing,
                            onSeekBy: seek(by:),
                            onSeekBehindLive: seek(behindLive:),
                            focus: $focusedControl,
                            onClose: dismissPlayer,
                            onPrevious: channelPrevious,
                            onPlayPause: togglePlayPause,
                            onGoLive: goLive,
                            onNext: channelNext,
                            onMultiview: model.engine.supportsConcurrentPlayback && onMultiview != nil
                                ? openMultiview : nil,
                            guideContent: guideOverlay,
                            pendingGuideOpen: pendingGuideOpen,
                            consumeGuideOpen: { pendingGuideOpen = false },
                            onGuideCardChange: { guidePresented = $0 },
                            loadOnNow: loadOnNow,
                            onTuneChannel: onTuneChannel.map { tune in { (id: String) in noteInteraction(); tune(id) } },
                            tracks: model,
                            diagnosticsEnabled: diagnosticsEnabled,
                            toggleDiagnostics: { diagnosticsEnabled.toggle() },
                            onTracksPresentationChange: { tracksArePresented = $0 },
                            onControlActivity: noteControlNavigation,
                            onDismissControls: dismissControls,
                            archiveSkipIntervals: touchSkipIntervals,
                            onBack: backFromControls,
                            hasTouchGestureSurface: !hasInlineControls,
                            touchBackgroundTapRevision: touchBackgroundTapRevision,
                            touchTimelineOnly: !controlsVisible,
                            onTouchScrubbingChanged: {
                                touchScrubbing = $0
                                if $0 { touchGestures.cancel() }
                            },
                            onExpandPreview: hasInlineControls ? onExpandPreview : nil,
                            onCollapsePreview: isExpanded && !isMultiview && onExpandPreview != nil
                                ? dismissPlayer : nil,
                            previewStatus: sourceMatches ? model.interruption?.title : nil
                        )
                        #if os(iOS)
                        .tabletopControls(playerLayout)
                        .environment(\.tabletopRoutesWidth, tabletopRoutesWidth)
                        .environment(\.tabletopLevelsEnabled, playerLayout.isActive && levelsAvailable(model))
                        #endif
                        .opacity(displayTransition.hidesControls ? 0 : 1)
                        .onAppear(perform: focusPlaybackControlIfNeeded)
                        .transition(.opacity)
                    }

                    if isExpanded, sourceMatches, let interruption = model.interruption {
                        LiveChannelInterruptionView(
                            interruption: interruption,
                            report: model.failureReport,
                            canRetry: model.canRetry,
                            focus: $focusedControl,
                            onRetry: retry,
                            onClose: dismissPlayer
                        )
                    } else if !sourceMatches || model.showsActivityIndicator, !overlayShowsActivity {
                        LiveChannelActivityView(phase: sourceMatches ? model.phase : .loading)
                            .allowsHitTesting(false)
                    }
                } else if sourceMatches, let interruption = model.interruption {
                    LiveChannelCompactStatusView(
                        icon: interruption.icon,
                        title: interruption.title
                    )
                } else if !model.hasStartedPlayback, model.phase == .paused {
                    LiveChannelCompactStatusView(icon: "pause.fill", title: "Paused")
                } else if (!sourceMatches || model.showsActivityIndicator),
                          !isMultiview || (sourceMatches && model.hasStartedPlayback) {
                    previewActivity((sourceMatches ? model.phase : .loading).activityLabel)
                }
                if let presentationControls {
                    presentationControls(.init(
                        engine: model.engine,
                        sessionID: reportingID,
                        permitsExternalPresentation: permitsExternalPresentation
                            && networkBlock == nil && (isExpanded || model.continuesExternally),
                        isVisible: isActive && scenePhase == .active,
                        showsControls: showsPresentationControls,
                        intendsPlayback: model.intendsPlayback,
                        isAudioOnly: model.isPlayingAudioOnly,
                        automaticPictureInPictureEnabled: !model.externalDisplayActive
                            && (playbackSettingsModel?.settings.automaticPictureInPicture
                                ?? displayTransitionSettings().automaticPictureInPicture),
                        automaticPiP: model.automaticPiP,
                        hasSelectedSubtitle: model.selectedSubtitleID != nil,
                        continuationChanged: { [weak model] in model?.setExternalContinuation($0) },
                        restoreUI: onRestoreUI,
                        registerInvalidation: { [weak model] in model?.onPresentationInvalidated = $0 },
                        stopPlayback: {
                            stopPlayback()
                            onStopPlayback()
                        }
                    ))
                    #if os(iOS)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabletopRoutesWidth = $0 }
                    .reportSubtitleControlsFrame(
                        in: model.subtitles.controlsLayout, region: .topControls,
                        isVisible: showsPresentationControls
                    )
                    .padding(.top, LiveChannelOverlay.touchTopBarInset)
                    .padding(.leading, playerLayout.isActive ? 72 : LiveChannelOverlay.touchPresentationLeadingInset)
                    .playerCameraSafeRow(minimumHitHeight: 44)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .modifier(PlayerTouchChromePadding(isEnabled: isExpanded, clearsCameraByRow: true))
                    .tabletopControls(playerLayout)
                    #else
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, 112)
                    .padding(.horizontal, 16)
                    #endif
                }
            } else if engineInitializationFailed {
                if isExpanded {
                    LiveChannelInterruptionView(
                        interruption: .failure(
                            .initializationFailed
                        ),
                        report: .init(failure: .initializationFailed),
                        canRetry: false,
                        focus: $focusedControl,
                        onRetry: {},
                        onClose: dismissPlayer
                    )
                } else {
                    LiveChannelCompactStatusView(
                        icon: "exclamationmark.triangle.fill",
                        title: "Preview unavailable"
                    )
                }
            } else if isMultiview {
                VideoLoadingPlaceholder()
                    .videoCardFocusSurface()
            } else {
                if isExpanded {
                    LiveChannelStartupView(
                        focus: $focusedControl,
                        onClose: dismissPlayer
                    )
                    .onAppear { focusAfterPresentation(.close) }
                } else {
                    previewActivity("Connecting")
                }
            }
        }
        .overlay {
            Color.black
                .opacity(displayTransition.veil.veilOpacity)
                .ignoresSafeArea()
                .allowsHitTesting(displayTransition.veil.isVeiled)
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: displayTransition.veil.configuration.veilFade),
                    value: displayTransition.veil.veilOpacity
                )
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: controlsVisible)
        .animation(isMultiview && !reduceMotion ? MultiviewMotion.animation : nil, value: model == nil)
        #if os(iOS)
        .observePlayerTabletop($tabletop)
        .onPreferenceChange(PlayerTabletopLevelActive.self) { active in
            touchGestures.isAdjustingTabletopLevel = active
            if !active { noteControlNavigation() }
        }
        .preference(
            key: LiveChannelSystemOverlaysHiddenKey.self,
            value: isActive && isAuthorized && isExpanded && !isMultiview && !controlsVisible
        )
        #endif
        #if os(tvOS)
        .onReceive(NotificationCenter.default.publisher(for: LiveTVGuideButton.pressed)) { _ in
            guard isExpanded, isActive, guideOverlay != nil else { return }
            openGuide()
        }
        .background(LiveChannelRemotePresses(
            isEnabled: isExpanded && isActive,
            channelUp: channelNext,
            channelDown: channelPrevious
        ))
        .onExitCommand {
            guard isExpanded else { return }
            BackLatencyProbe.shared.pressed(.playerToGuide)
            dismissPlayer()
        }
        .onPlayPauseCommand {
            guard isExpanded else { return }
            togglePlayPause()
        }
        #endif
        .task(id: autoHideRevision) {
            guard controlsVisible else { return }
            let startedAt = ProcessInfo.processInfo.systemUptime
            let trigger: PlaybackControlsDelay.Trigger = hudInactivity.lastInteractionAt == nil ? .playPause : .interaction
            let grace = isMultiview ? PlaybackControlsInactivity.defaultGrace : PlaybackControlsDelay.seconds(after: trigger)
            while !Task.isCancelled {
                guard hasInteractiveControls, controlsVisible, allowsAutoHide else { return }
                let remaining = hudInactivity.remainingDelay(
                    startedAt: startedAt,
                    now: ProcessInfo.processInfo.systemUptime,
                    grace: grace
                )
                if remaining == 0 {
                    hideControls()
                    return
                }
                do {
                    try await LiveTVTimer.sleep(for: .seconds(remaining))
                } catch {
                    return
                }
            }
        }
    }

    @ViewBuilder private func previewActivity(_ label: LocalizedStringResource) -> some View {
        if showsActivityInHeader {
            Color.clear.frame(width: 0, height: 0)
                .preference(key: LiveTVPreviewActivityKey.self, value: .init(channelID: channelID, label: label))
        } else {
            LiveChannelCompactStatusView(icon: nil, title: label, showsProgress: true)
        }
    }

    public var body: some View {
        presentationObservedRoot
            #if os(iOS)
            .preference(key: LiveChannelRotationTargetKey.self, value: rotationTarget)
            .playerTouchLevelSession(
                isActive: isActive && isAuthorized && isExpanded && !isMultiview
                    && model?.continuesExternally != true
            )
            #endif
            .onChange(of: isExpanded) { _, expanded in
                expansionChanged(expanded)
                updateLiveDisplayMode()
            }
            .onChange(of: isMultiview) { _, multiview in
                model?.setBufferAdaptation(multiview ? nil : bufferAdaptation)
                updateLiveDisplayMode()
            }
            .onChange(of: isActive) { _, _ in updateLiveDisplayMode() }
            .onChange(of: isAuthorized) { _, _ in updateLiveDisplayMode() }
            .onChange(of: model?.sourceFrameRate) { _, _ in updateLiveDisplayMode() }
            .onChange(of: playPauseRequest) { _, _ in
                guard !isExpanded else { return }
                model?.togglePlayPause()
            }
            .onReceive(NotificationCenter.default.publisher(for: LiveVoiceCommand.requested)) { note in
                guard let command = note.object as? LiveVoiceCommand, isActive, isAudible, countsAsWatching,
                      isAuthorized, sourceMatchesCurrentModel, let model else { return }
                command.handle { try handleVoice($0, model: model) }
            }
            .onChange(of: playbackRequest, initial: true) { _, _ in updateSource() }
            .onChange(of: source) { _, _ in
                touchGestures.cancel()
                if !isMultiview, model?.userPaused != true { dismissControls() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { touchGestures.cancel() }
            }
            .onChange(of: isExpanded) { _, _ in touchGestures.cancel() }
            .onDisappear { touchGestures.cancel() }
            .onChange(of: isAudible) { _, audible in model?.setAudible(audible) }
            .onChange(of: countsAsWatching) { _, watching in
                model?.setWatching(watching)
                reportPlaybackStartedIfNeeded()
            }
            .onChange(of: permitsExternalPresentation) { _, allowed in
                model?.setPermitsExternalPresentation(allowed)
            }
    }

    private var presentationObservedRoot: some View {
        ZStack {
            (hasInlineControls || isMultiview ? Color.clear : Color.black)
            if !fullscreenOwnsSurface {
                playerSurface
                    .transition(.identity)
            }
        }
        .plozzFullScreenCover(isPresented: $fullscreenPresented, onDismiss: fullscreenDidDismiss) {
            playerSurface
                .ignoresSafeArea()
                #if os(iOS)
                .liveChannelSystemOverlays()
                #endif
        }
        .onChange(of: wantsNativeFullscreen, initial: true) { _, presented in
            if presented { updateSource() }
            returnsToGuideAfterFullscreen = presented
            updateFullscreenPresentation(presented)
        }
        .modifier(LiveChannelActivityObserver(
            isActive: isActive,
            isAuthorized: isAuthorized,
            scenePhase: scenePhase,
            networkBlock: networkBlock,
            currentModel: { model },
            fullscreenOwnsSurface: { fullscreenOwnsSurface },
            updateSource: updateSource,
            stopPlayback: stopPlayback
        ))
        .onChange(of: focusedControl) { oldValue, newValue in
            guard let newValue, newValue != .surface else { return }
            guard isMultiview || oldValue != nil || hudInactivity.lastInteractionAt != nil else { return }
            noteInteraction()
        }
        .onChange(of: playbackFocusAvailability) { _, _ in
            focusPlaybackControlIfNeeded()
        }
        .onChange(of: playbackStartedSource) { _, _ in
            reportPlaybackStartedIfNeeded()
        }
        .onChange(of: model?.phase) { previous, phase in
            if phase == .paused || previous == .paused { hudInactivity = .init() }
            playbackPhaseChanged(phase)
            updateDisplayTransition()
        }
        .onChange(of: model?.isPlayingAudioOnly) { _, audioOnly in
            if audioOnly == true { controlsVisible = true }
            updateLiveDisplayMode()
        }
        .onChange(of: model?.sourceDynamicRange) { _, _ in
            updateLiveDisplayMode()
            updateDisplayTransition()
        }
        .onChange(of: model?.hasPresentedFrame) { _, _ in
            updateLiveDisplayMode()
            updateDisplayTransition()
        }
        .modifier(DisplaySettleObserver {
            updateDisplayTransition()
            displayTransition.displayDidSettle()
        })
        .onChange(of: model?.videoAspectRatio, initial: true) { _, ratio in
            onVideoAspectRatioChange(ratio)
        }
        .onChange(of: sourceMatchesCurrentModel && model?.hasPresentedFrame == true, initial: true) { _, shown in
            onPresentedFrameChange(shown)
        }
        .task(id: ResolutionSamplingKey(channelID: channelID, isPresenting: sourceMatchesCurrentModel && (model?.hasPresentedFrame ?? false))) {
            await sampleDecodedResolution()
        }
        .onChange(of: allowsAutoHide) { autoHideRevision &+= 1 }
        .onChange(of: diagnosticsEnabled) { _, enabled in updateDiagnosticsSampling(enabled) }
        .onChange(of: GlassDemandKey(
            expanded: isExpanded, presentedFrame: model?.hasPresentedFrame ?? false, reportingID: reportingID
        )) { _, _ in updateGlassSuspension() }
        .onDisappear(perform: releaseGlassSuspension)
        .onChange(of: reportingID) { _, _ in
            updateDiagnosticsSampling(diagnosticsEnabled)
            onVideoAspectRatioChange(model?.videoAspectRatio)
        }
        #if os(iOS)
        .plozzSheet(isPresented: $diagnosticsEnabled) {
            NavigationStack {
                PlaybackDiagnosticsOverlay(diagnostics: diagnosticsSampler.latest, presentation: .mobile)
                    .navigationTitle("Playback Diagnostics")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { diagnosticsEnabled = false }
                        }
                    }
            }
        }
        #endif
    }

    private func playbackPhaseChanged(_ phase: LiveChannelPlaybackPhase?) {
        autoHideRevision &+= 1
        guard let phase else { return }
        if phase == .completed {
            if isActive, isAuthorized, sourceMatchesCurrentModel, model?.sessionReportingID == reportingID {
                dismissPlayer()
            }
            return
        }
        if phase.isInterrupted { touchGestures.cancel() }
        if isMultiview, phase != .playing, !touchGestures.isActive { controlsVisible = true }
        if isExpanded, phase.isInterrupted { focusInterruptionAction() }
    }

    private func expansionChanged(_ expanded: Bool) {
        autoHideRevision &+= 1
        focusRevision &+= 1
        let open = LiveChannelOpenPanels(controls: controlsVisible, diagnostics: diagnosticsEnabled).changingFullScreen(
            to: expanded, isMultiview: isMultiview, hasInlineControls: hasInlineControls,
            isAudioOnly: model?.isPlayingAudioOnly == true)
        controlsVisible = open.controls
        diagnosticsEnabled = open.diagnostics
        if expanded {
            reportPlaybackStartedIfNeeded()
            if model == nil {
                focusAfterPresentation(.close)
            } else if sourceMatchesCurrentModel, model?.phase.isInterrupted == true {
                focusInterruptionAction()
            } else if controlsVisible {
                focusPlaybackControlIfNeeded()
            }
        } else {
            displayTask?.cancel()
            displayTask = nil
            pendingDisplayMode = nil
            #if os(tvOS)
            outputGroup?.displayMode.reset()
            #endif
            if displayTransition.isExiting {
                displayTransition.reset()
                updateSource()
            } else {
                displayTransition.reset()
            }
            playbackStartPolicy.resetViewing()
            guidePresented = false
            pendingGuideOpen = false
            focusedControl = nil
        }
    }

    struct LiveChannelActivityObserver: ViewModifier {
        #if os(tvOS)
        @Environment(\.retainedFullscreenWorkspace) private var workspace
        #endif
        let isActive: Bool
        let isAuthorized: Bool
        let scenePhase: ScenePhase
        let networkBlock: LiveTVNetworkBlock?
        let currentModel: () -> LiveChannelPlayerModel?
        let fullscreenOwnsSurface: () -> Bool
        let updateSource: () -> Void
        let stopPlayback: () -> Void

        func body(content: Content) -> some View {
            content
                .onChange(of: isActive) { _, active in
                    if active {
                        updateSource()
                        currentModel()?.setVisible(true)
                    } else {
                        currentModel()?.setVisible(false)
                        if currentModel()?.continuesExternally != true { stopPlayback() }
                    }
                }
                #if os(iOS)
                .background {
                    PlayerSceneLifecycleReader { phase in currentModel()?.handleScenePhase(phase) }
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
                #else
                .onChange(of: scenePhase) { _, phase in currentModel()?.handleScenePhase(phase) }
                #endif
                .onChange(of: networkBlock) { _, block in currentModel()?.setNetworkBlock(block) }
                .onChange(of: isAuthorized) { _, authorized in
                    if !authorized { stopPlayback() }
                }
                .onDisappear {
                    #if os(tvOS)
                    if isActive, isAuthorized, workspace?.isTransferring == true { return }
                    #endif
                    guard !isActive || !fullscreenOwnsSurface() else { return }
                    currentModel()?.setVisible(false)
                    if currentModel()?.continuesExternally != true { stopPlayback() }
                }
        }
    }

    private var wantsNativeFullscreen: Bool {
        #if os(tvOS)
        usesNativeFullscreen && isExpanded && isActive && isAuthorized
            && workspace?.isPresented != true && workspace?.isHostingFullscreen != true
        #else
        false
        #endif
    }

    private func updateFullscreenPresentation(_ presented: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if presented { fullscreenOwnsSurface = true }
            fullscreenPresented = presented
        }
    }

    private func openMultiview() {
        guard isActive, isAuthorized, onMultiview != nil else { return }
        if fullscreenOwnsSurface {
            opensMultiviewAfterFullscreen = true
            returnsToGuideAfterFullscreen = false
            if let model {
                videoHandoff = VideoPresentationHandoff(
                    engine: model.engine, completion: finishOpeningMultiview)
            }
            updateFullscreenPresentation(false)
        } else {
            beginMultiview()
        }
    }

    private func finishOpeningMultiview() {
        guard opensMultiviewAfterFullscreen, !fullscreenOwnsSurface else { return }
        opensMultiviewAfterFullscreen = false
        videoHandoff = nil
        guard isActive, isAuthorized else { return }
        beginMultiview()
    }

    private func beginMultiview() {
        _ = onMultiview?()
    }

    private func fullscreenDidDismiss() {
        fullscreenOwnsSurface = false
        if videoHandoff == nil { finishOpeningMultiview() }
        // SwiftUI can retain the dismissal closure from presentation time, so captured
        // activity and expansion flags may be stale.
        if returnsToGuideAfterFullscreen {
            returnsToGuideAfterFullscreen = false
            returnFromPlayer()
        }
    }

    private func updateSource() {
        guard isActive, isAuthorized else { return }
        let request = playbackRequest
        model?.preparesRewind = request.preparesRewind
        model?.setFastJoinAllowed(request.allowsFastJoin)
        model?.onExternalContinuationChanged = onExternalContinuationChanged
        model?.setPermitsExternalPresentation(permitsExternalPresentation)
        if sourceMatchesCurrentModel, model?.sessionReportingID == reportingID {
            model?.setSessionReporting(sessionReporting)
            model?.setBufferAdaptation(isMultiview ? nil : bufferAdaptation)
            if !sourceLoadNeeded { model?.adoptRewindRole(request.localRewind) }
            if displayTransition.isExiting
                || (!sourceLoadNeeded && model?.allowsDisplayMatching == allowsDisplayMatching
                    && model?.needsReload(forRewind: request.localRewind) != true) { return }
        }
        let changesSource = !sourceMatchesCurrentModel || model?.sessionReportingID != reportingID
        armStartWatchdog()
        if changesSource {
            hudInactivity = .init()
            playbackStartPolicy.resetViewing()
        }
        if changesSource || model?.needsReload(forRewind: request.localRewind) == true {
            sourceTask?.cancel()
            sourceLoadNeeded = true
        }
        displayTask?.cancel()
        displayTask = nil
        pendingDisplayMode = nil
        let token = displayTransition.beginPlayback(
            isFullscreen: isExpanded && !isMultiview && liveDisplayFadesEnabled,
            changesSource: changesSource || sourceLoadNeeded, range: model?.sourceDynamicRange,
            settings: displayTransitionSettings()
        )
        if let model {
            let runSourceUpdate: @MainActor () -> Void = {
                model.setDisplayMatchingAllowed(allowsDisplayMatching)
                if sourceLoadNeeded {
                    sourceLoadNeeded = false
                    sourceTask = Task {
                        guard !Task.isCancelled else { return }
                        if sourceMatchesCurrentModel, model.sessionReportingID == reportingID,
                           !model.needsReload(forRewind: request.localRewind) {
                            await model.start()
                        } else {
                            await model.changeSource(
                                channelID: channelID, input: input, reporting: sessionReporting,
                                localRewind: request.localRewind,
                                bufferAdaptation: .some(isMultiview ? nil : bufferAdaptation)
                            )
                        }
                        if !Task.isCancelled { updateDisplayTransition() }
                    }
                }
            }
            if displayTransition.preparePlaybackImmediatelyIfUnveiled(token) {
                runSourceUpdate()
            } else {
                displayTask = Task {
                    guard await displayTransition.preparePlayback(token) else { return }
                    runSourceUpdate()
                }
            }
            return
        }

        engineInitializationFailed = false
        let engine: any LiveChannelEngine
        do {
            engine = try makeEngine()
        } catch {
            startWatchdog?.cancel()
            startWatchdog = nil
            displayTransition.reset()
            LiveChannelDiagnostics().event(.initializationFailure, attempt: 0)
            engineInitializationFailed = true
            focusAfterPresentation(.close)
            if reportingID != nil {
                onPlaybackFailed(.init(failure: (error as? AppError).map(LiveChannelPlaybackFailure.engine)
                    ?? .initializationFailed))
            }
            return
        }
        let playerModel = LiveChannelPlayerModel(
            engine: engine, channelID: channelID, input: input,
            localRewind: request.localRewind, preparesRewind: request.preparesRewind,
            outputGroup: outputGroup, outputID: outputID ?? UUID(), isAudible: isAudible,
            allowsDisplayMatching: allowsDisplayMatching,
            allowsFastJoin: request.allowsFastJoin,
            trackPreferences: trackPreferences,
            defaultVideoZoom: { displayTransitionSettings().videoZoom[.current] },
            bufferAdaptation: isMultiview ? nil : bufferAdaptation
        )
        if let playbackSettingsModel {
            playerModel.videoZoom.bindAutoCropFraming(to: playbackSettingsModel, platform: .current)
        }
        model = playerModel
        playerModel.onExternalContinuationChanged = onExternalContinuationChanged
        playerModel.setPermitsExternalPresentation(permitsExternalPresentation)
        playerModel.setNetworkBlock(networkBlock)
        playerModel.setWatching(countsAsWatching)
        playerModel.setSessionReporting(sessionReporting)
        playerModel.handleScenePhase(scenePhase)
        if displayTransition.preparePlaybackImmediatelyIfUnveiled(token) {
            sourceLoadNeeded = false
            sourceTask = Task {
                guard !Task.isCancelled else { return }
                await playerModel.start()
                if !Task.isCancelled { updateDisplayTransition() }
            }
        } else {
            displayTask = Task {
                guard await displayTransition.preparePlayback(token) else { return }
                sourceLoadNeeded = false
                sourceTask = Task {
                    guard !Task.isCancelled else { return }
                    await playerModel.start()
                    if !Task.isCancelled { updateDisplayTransition() }
                }
            }
        }
    }

    private func armStartWatchdog() {
        startWatchdog?.cancel()
        guard !sourceMatchesCurrentModel || model?.hasStartedPlayback == false else { return }
        let expected = source
        startWatchdog = Task { @MainActor in
            try? await LiveTVTimer.sleep(for: .seconds(LiveChannelPlayerModel.startWatchdogSeconds))
            guard !Task.isCancelled, expected == source, !sourceMatchesCurrentModel else { return }
            sourceTask?.cancel()
            displayTask?.cancel()
            displayTask = nil
            pendingDisplayMode = nil
            displayTransition.reset()
            onPlaybackFailed(.init(failure: .startupTimedOut))
        }
    }

    private func stopPlayback() {
        startWatchdog?.cancel()
        startWatchdog = nil
        opensMultiviewAfterFullscreen = false
        videoHandoff?.cancel()
        videoHandoff = nil
        exitTask?.cancel()
        exitTask = nil
        displayTask?.cancel()
        displayTask = nil
        pendingDisplayMode = nil
        sourceLoadNeeded = false
        displayTransition.reset()
        sourceTask?.cancel()
        sourceTask = nil
        diagnosticsEnabled = false
        diagnosticsSampler.stop()
        releaseGlassSuspension()
        model?.stop()
        model = nil
    }

    private var source: LiveChannelSource {
        LiveChannelSource(
            channelID: channelID,
            input: input
        )
    }

    private var playbackRequest: LiveChannelPresentationRequest {
        let enabled = playbackSettingsModel?.settings.localLiveRewind ?? displayTransitionSettings().localLiveRewind
        return .init(
            source: source, reportingID: reportingID, allowsDisplayMatching: allowsDisplayMatching,
            allowsFastJoin: !isMultiview,
            localRewind: LiveChannelRewindPolicy.usesLocalRewind(
                for: input, expanded: isExpanded, multiview: isMultiview, preference: enabled
            ),
            preparesRewind: enabled && !isExpanded && !isMultiview
        )
    }

    private var liveDisplayFadesEnabled: Bool { LiveChannelDisplayPolicy.fadesDisplayChanges }

    private func updateDisplayTransition() {
        guard let model, sourceMatchesCurrentModel else { return }
        if model.isPlayingAudioOnly {
            if !displayTransition.isExiting { displayTransition.reset() }
            return
        }
        displayTransition.update(
            range: model.sourceDynamicRange,
            hasPresentedFrame: model.hasPresentedFrame && model.engine.hasPresentedVideoFrame
                && model.engine.status == .ready,
            failed: model.interruption != nil || model.networkBlock != nil
        )
    }

    private var permitsExternalPresentation: Bool { !isMultiview && isAuthorized }

    private var sessionReporting: LiveChannelSessionReporting? {
        reportingID.map {
            LiveChannelSessionReporting(id: $0, update: onPlaybackUpdate, failed: onPlaybackFailed)
        }
    }

    private func updateLiveDisplayMode() {
        #if os(tvOS)
        guard isExpanded, isActive, isAuthorized, !isMultiview else {
            cancelPendingDisplayModeSwitch()
            outputGroup?.displayMode.reset()
            return
        }
        guard sourceMatchesCurrentModel, let model, let outputGroup else { return }
        let display = outputGroup.displayMode
        guard let next = display.reconcile(
            isExpanded: isExpanded, isActive: isActive, isAuthorized: isAuthorized, isMultiview: isMultiview,
            range: model.sourceDynamicRange, frameRate: model.sourceFrameRate,
            hasPicture: model.hasPresentedFrame, isAudioOnly: model.isPlayingAudioOnly
        ) else {
            if pendingDisplayMode != nil { cancelPendingDisplayModeSwitch() }
            return
        }
        if displayTask != nil, pendingDisplayMode == next { return }
        displayTask?.cancel()
        displayTask = nil
        pendingDisplayMode = nil
        guard let token = displayTransition.beginModeSwitch(
            from: display.mode.dynamicRange, to: next.dynamicRange, settings: displayTransitionSettings()
        ) else { return display.apply(next) }
        pendingDisplayMode = next
        displayTask = Task {
            guard await displayTransition.preparePlayback(token) else {
                if !Task.isCancelled, pendingDisplayMode == next {
                    pendingDisplayMode = nil
                    displayTask = nil
                }
                return
            }
            guard !Task.isCancelled else { return }
            pendingDisplayMode = nil
            displayTask = nil
            display.apply(next)
        }
        #endif
    }

    #if os(tvOS)
    private func cancelPendingDisplayModeSwitch() {
        displayTask?.cancel()
        displayTask = nil
        pendingDisplayMode = nil
        if !displayTransition.isExiting { displayTransition.reset() }
    }
    #endif

    private var sourceMatchesCurrentModel: Bool {
        model?.matchesSource(
            channelID: channelID,
            input: input
        ) == true
    }

    private var playbackFocusAvailability: LiveChannelPlaybackFocusPolicy.Availability {
        guard isExpanded, controlsVisible, !guidePresented, let model else {
            return .hidden
        }
        let sourceMatches = sourceMatchesCurrentModel
        guard !sourceMatches || model.interruption == nil else {
            return .hidden
        }
        return .init(
            isPresented: true,
            canPlayPause: sourceMatches && model.canPause,
            canGoLive: sourceMatches && model.canGoLive,
            canToggleFavorite: canToggleFavorite,
            canMultiview: onMultiview != nil && model.engine.supportsConcurrentPlayback,
            canOpenLibraryTitle: sourceMatches && onOpenLibraryItem != nil && model.engine.currentLibraryItem != nil
        )
    }

    private var playbackStartedSource: LiveChannelSource? {
        guard let model else { return nil }
        return LiveChannelPlaybackStartPolicy<LiveChannelSource>.eligibleSource(
            source,
            sourceMatches: sourceMatchesCurrentModel,
            isExpanded: countsAsWatching,
            phase: model.phase,
            hasPresentedFrame: model.hasPresentedFrame,
            isPlayingAudioOnly: model.isPlayingAudioOnly
        )
    }

    private func noteInteraction() {
        guard hasInteractiveControls else { return }
        hudInactivity.recordInteraction(at: ProcessInfo.processInfo.systemUptime)
        controlsVisible = true
        autoHideRevision &+= 1
    }

    private func noteControlNavigation() {
        guard controlsVisible else { return }
        noteInteraction()
    }

    private func revealControls() {
        noteInteraction()
        focusPlaybackControlIfNeeded()
    }

    private var overlayShowsActivity: Bool {
        #if os(iOS)
        controlsVisible && !tracksArePresented
        #else
        false
        #endif
    }

    private func dismissControls() {
        guard hasInteractiveControls else { return }
        focusedControl = nil
        controlsVisible = false
    }

    private func backFromControls() {
        switch LiveChannelBackPolicy.resolve(
            controlsVisible: controlsVisible, hasInteractiveControls: hasInteractiveControls,
            phase: sourceMatchesCurrentModel ? model?.phase : nil
        ) {
        case .hideControls:
            focusedControl = nil
            controlsVisible = false
            focusAfterPresentation(.surface)
        case .leave:
            dismissPlayer()
        }
    }

    private var allowsAutoHide: Bool {
        guard !autoHideVoiceOver, !switchControl, !tracksArePresented, !guidePresented,
              !touchScrubbing, !touchGestures.isActive, !diagnosticsEnabled,
              let phase = model?.phase, phase == .playing || phase == .paused else { return false }
        let mode = playbackSettingsModel?.settings.controlsAutoHide ?? displayTransitionSettings().controlsAutoHide
        return mode.allowsHiding(paused: phase == .paused)
    }

    private func hideControls() {
        guard hasInteractiveControls, allowsAutoHide else { return }
        dismissControls()
    }

    private func focusAfterPresentation(_ control: LiveChannelControl) {
        #if os(tvOS)
        guard isExpanded else { return }
        focusRevision &+= 1
        let revision = focusRevision
        Task { @MainActor in
            await Task.yield()
            guard isExpanded, revision == focusRevision else { return }
            focusedControl = control
        }
        #endif
    }

    private func focusPlaybackControlIfNeeded() {
        #if os(tvOS)
        let availability = playbackFocusAvailability
        guard availability.isPresented,
              !availability.contains(focusedControl) else {
            return
        }
        focusRevision &+= 1
        let revision = focusRevision
        Task { @MainActor in
            await Task.yield()
            let latestAvailability = playbackFocusAvailability
            guard isExpanded,
                  revision == focusRevision,
                  latestAvailability.isPresented,
                  !latestAvailability.contains(focusedControl) else {
                return
            }
            focusedControl = latestAvailability.preferredControl
        }
        #endif
    }

    private func focusInterruptionAction() {
        focusAfterPresentation(
            LiveChannelPlaybackFocusPolicy.interruptionControl(
                canRetry: model?.canRetry == true
            )
        )
    }

    private func reportPlaybackStartedIfNeeded() {
        guard playbackStartPolicy.consume(playbackStartedSource) else { return }
        onPlaybackStarted()
    }

    private func updateGlassSuspension() {
        guard isExpanded, let model, model.hasPresentedFrame else {
            releaseGlassSuspension()
            return
        }
        let facts = model.engine.probedSourceFacts
        let demand = GlassPerformanceBudget.demand(
            for: nil, resolvedRange: facts?.range, probedWidth: facts?.videoWidth
        )
        guard demand.isDemanding != suspendedGlass else { return }
        if demand.isDemanding {
            glassPerformance?.beginDemandingPlayback(isHDR: demand.isHDR)
            suspendedGlassWasHDR = demand.isHDR
        } else {
            glassPerformance?.endDemandingPlayback(isHDR: suspendedGlassWasHDR)
            suspendedGlassWasHDR = false
        }
        suspendedGlass = demand.isDemanding
    }

    private func releaseGlassSuspension() {
        guard suspendedGlass else { return }
        suspendedGlass = false
        glassPerformance?.endDemandingPlayback(isHDR: suspendedGlassWasHDR)
        suspendedGlassWasHDR = false
    }

    private func sampleDecodedResolution() async {
        guard let model, sourceMatchesCurrentModel, model.hasPresentedFrame else { return }
        let sampledChannelID = channelID
        var recorder = LiveChannelResolutionRecorder()
        var consecutive4KSamples = 0
        var certified4KReported = false
        while !Task.isCancelled {
            if let lines = model.engine.decodedVideoHeight {
                recorder.record(height: lines, at: Date())
                if !certified4KReported {
                    if LiveChannelResolutionLabel(height: lines).isUltraHD {
                        consecutive4KSamples += 1
                        if consecutive4KSamples >= 2 {
                            certified4KReported = true
                            onMeasuredResolution(sampledChannelID, lines)
                        }
                    } else {
                        consecutive4KSamples = 0
                    }
                }
            }
            do { try await LiveTVTimer.sleep(for: .seconds(2)) } catch { break }
        }
        if let lines = recorder.steadyHeight(endingAt: Date()) {
            if !(certified4KReported && LiveChannelResolutionLabel(height: lines).isUltraHD) {
                onMeasuredResolution(sampledChannelID, lines)
            }
        }
    }
    private func updateDiagnosticsSampling(_ enabled: Bool) {
        guard enabled, let model else {
            diagnosticsSampler.stop()
            return
        }
        let engine = model.engine
        if input.isArchive {
            diagnosticsSampler.start(
                player: engine.nowPlayingPlayer, playerProvider: { engine.nowPlayingPlayer },
                mode: .plozzigen, engineName: engine.displayName,
                engineTelemetry: { engine.liveTelemetry }, probedFacts: { engine.probedSourceFacts }
            )
            return
        }
        let streamURL: URL? = if case .stream(let url, _) = input { url } else { nil }
        diagnosticsSampler.start(
            player: engine.nowPlayingPlayer,
            playerProvider: { engine.nowPlayingPlayer },
            mode: engine.liveSnapshot.route.diagnosticsMode,
            engineName: engine.displayName,
            streamURL: streamURL,
            engineTelemetry: { engine.liveTelemetry },
            probedFacts: { engine.probedSourceFacts },
            liveRoute: { engine.liveSnapshot.route },
            liveStream: { [weak model] in
                let snapshot = engine.liveSnapshot
                return PlaybackDiagnostics.LiveStreamFacts(
                    route: snapshot.route.diagnosticName,
                    behindLiveSeconds: snapshot.behindLiveSeconds,
                    windowSeconds: snapshot.seekableRange.map { $0.upperBound - $0.lowerBound },
                    tuneToFirstFrameSeconds: model?.tuneToFirstFrameSeconds
                )
            }
        )
    }

    private func handleVoice(_ action: LiveVoiceCommand.Action, model: LiveChannelPlayerModel) throws {
        switch action {
        case .control(.stop): onStopPlayback()
        case .control(.pause), .control(.resume):
            guard model.canPause else { throw AppError.accessRestricted }
            let wantsPause = if case .control(.pause) = action { true } else { false }
            if (model.userPaused || model.phase == .paused) != wantsPause { togglePlayPause() }
        case .control(.next): onNextChannel()
        case .control(.previous): onPreviousChannel()
        case .control(.skipBack), .control(.skipForward):
            guard model.transportSeekRange != nil else { throw AppError.accessRestricted }
            let intervals = touchSkipIntervals()
            if case .control(.skipBack) = action { seek(by: -intervals.backward.seconds) }
            else { seek(by: intervals.forward.seconds) }
        case .seek(let seconds):
            guard let range = model.transportSeekRange else { throw AppError.accessRestricted }
            model.seek(to: range.lowerBound + seconds)
        case .control(.restart):
            guard let range = model.transportSeekRange else { throw AppError.accessRestricted }
            model.seek(to: range.lowerBound)
        case .volume(let percent):
            guard let player = model.engine.nowPlayingPlayer else { throw AppError.accessRestricted }
            player.volume = Float(percent) / 100
        default: throw AppError.accessRestricted
        }
    }

    private func togglePlayPause() {
        guard let model else { return }
        noteInteraction()
        model.togglePlayPause()
    }

    private func goLive() {
        guard let model else { return }
        noteInteraction()
        Task { await model.goLive() }
    }

    private func seek(by delta: TimeInterval) {
        guard let model else { return }
        noteInteraction()
        model.seek(by: delta)
    }

    private func seek(behindLive seconds: TimeInterval) {
        guard let model else { return }
        noteInteraction()
        if input.isArchive { model.seek(to: model.archiveDuration - seconds, coalescing: false) }
        else { model.seek(behindLive: seconds, coalescing: false) }
    }

    #if os(iOS)
    private func levelsAvailable(_ model: LiveChannelPlayerModel) -> Bool {
        touchLevelsEnabled() && isExpanded && !isMultiview
            && isActive && isAuthorized && sourceMatchesCurrentModel
            && model.networkBlock == nil && model.hasPresentedFrame && !model.continuesExternally
            && !guidePresented && !diagnosticsEnabled && !touchScrubbing
    }

    private func mobileGestureSurface(model: LiveChannelPlayerModel) -> some View {
        ZStack {
            PlayerTouchGestureSurface(
                state: touchGestures,
                shortcutsEnabled: isActive && isAuthorized && sourceMatchesCurrentModel
                    && model.networkBlock == nil && model.hasPresentedFrame && !model.continuesExternally
                    && !tracksArePresented && !guidePresented && !diagnosticsEnabled && !touchScrubbing
                    && scenePhase == .active,
                levelsEnabled: levelsAvailable(model) && !tracksArePresented,
                isActive: isActive && isAuthorized && isExpanded && !isMultiview
                    && !model.continuesExternally && scenePhase == .active,
                dimsDevice: model.externalDisplayActive && model.phase == .playing && !model.userPaused
                    && !controlsVisible && !touchGestures.isActive && !touchScrubbing
                    && !tracksArePresented && !guidePresented && !diagnosticsEnabled
                    && !autoHideVoiceOver && !switchControl,
                canSeek: model.transportSeekRange != nil,
                canBoost: false,
                canZoom: model.engine.capabilities.contains(.videoZoom),
                onTap: {
                    touchGestures.clearSkip()
                    if controlsVisible { touchBackgroundTapRevision &+= 1 }
                    else { revealControls() }
                },
                onSkip: { direction in
                    guard let range = model.transportSeekRange else { return }
                    let intervals = touchSkipIntervals()
                    let interval = direction == .forward ? intervals.forward.seconds : -intervals.backward.seconds
                    guard let target = touchGestures.seek(
                        by: interval, from: model.seekPosition, within: range
                    ) else { return }
                    dismissControls()
                    model.seek(to: target)
                    TouchFeedback.shared.emit(.selection)
                },
                onBoostChanged: { _ in },
                onZoom: { model.videoZoom.setPinchZoom(fillsScreen: $0) },
                onGestureStarted: dismissControls
            )
            .accessibilityRepresentation {
                if !controlsVisible { Button("Show controls", action: revealControls) }
            }
            .ignoresSafeArea()
            if !touchScrubbing {
                PlayerTouchGestureFeedbackView(state: touchGestures)
            }
        }
    }
    #endif

    private func retry() {
        guard let model, model.canRetry else { return }
        noteInteraction()
        Task { await model.retry() }
    }

    private func channelPrevious() {
        noteInteraction()
        onPreviousChannel()
    }

    private func channelNext() {
        noteInteraction()
        onNextChannel()
    }

    private func openGuide() {
        noteInteraction()
        pendingGuideOpen = true
    }

    private func dismissPlayer() {
        guard onReturnToGuide == nil, liveDisplayFadesEnabled, !isMultiview, let model else {
            dismissImmediately()
            return
        }
        let kind = model.allowsDisplayMatching && !model.isPlayingAudioOnly
            ? LiveChannelDisplayTransition.exitKind(
                range: model.sourceDynamicRange, settings: displayTransitionSettings())
            : nil
        guard let token = displayTransition.beginExit(kind: kind) else { return }
        displayTask?.cancel()
        displayTask = nil
        pendingDisplayMode = nil
        exitTask = Task {
            await displayTransition.finishExit(
                token, kind: kind, windowVeil: displayVeil,
                restoreOutput: { model.setDisplayMatchingAllowed(false) },
                dismiss: dismissImmediately
            )
        }
    }

    private func dismissImmediately() {
        if fullscreenOwnsSurface {
            updateFullscreenPresentation(false)
        } else {
            returnFromPlayer()
        }
    }

    private func returnFromPlayer() {
        if let onReturnToGuide {
            playbackStartPolicy.resetViewing()
            onReturnToGuide()
            return
        }
        stopPlayback()
        dismiss()
    }
}

private struct LiveChannelSource: Equatable {
    let channelID: String
    let input: LiveChannelInput
}

private struct LiveChannelPresentationRequest: Equatable {
    let source: LiveChannelSource
    let reportingID: UUID?
    let allowsDisplayMatching: Bool
    let allowsFastJoin: Bool
    let localRewind: Bool
    let preparesRewind: Bool
}

struct LiveChannelPlaybackStartPolicy<Source: Equatable> {
    private var reportedSource: Source?

    static func eligibleSource(
        _ source: Source,
        sourceMatches: Bool,
        isExpanded: Bool,
        phase: LiveChannelPlaybackPhase,
        hasPresentedFrame: Bool,
        isPlayingAudioOnly: Bool = false
    ) -> Source? {
        guard sourceMatches,
              isExpanded,
              phase == .playing,
              hasPresentedFrame || isPlayingAudioOnly else {
            return nil
        }
        return source
    }

    mutating func consume(_ eligibleSource: Source?) -> Bool {
        guard let eligibleSource, eligibleSource != reportedSource else {
            return false
        }
        reportedSource = eligibleSource
        return true
    }

    mutating func resetViewing() {
        reportedSource = nil
    }
}

private struct ResolutionSamplingKey: Hashable {
    let channelID: String
    let isPresenting: Bool
}

private struct GlassDemandKey: Equatable {
    let expanded: Bool
    let presentedFrame: Bool
    let reportingID: UUID?
}

enum LiveChannelControl: Hashable {
    case surface
    case close
    case previous
    case playPause
    case goLive
    case next
    case favorite
    case retry
    case multiview
    case openLibraryTitle
    case timeline
    case playback
    case audio
    case subtitles
    case cardTab(LiveChannelCardTab)
    case cardExit
    case onNowItem(String)
    case playbackInfo
}

struct LiveChannelFavoriteControlState: Equatable {
    let isFavorite: Bool
    let canToggle: Bool

    var title: LocalizedStringResource {
        isFavorite ? "Remove from Favorites" : "Add to Favorites"
    }

    var systemImage: String {
        isFavorite ? "star.fill" : "star"
    }
}

struct LiveChannelOpenPanels: Equatable {
    var controls: Bool
    var diagnostics: Bool

    func changingFullScreen(to expanded: Bool, isMultiview: Bool, hasInlineControls: Bool, isAudioOnly: Bool) -> Self {
        if expanded { return .init(controls: controls || isMultiview || isAudioOnly, diagnostics: diagnostics) }
        return .init(controls: controls && (isMultiview || hasInlineControls), diagnostics: false)
    }
}

enum LiveChannelBackPolicy: Equatable {
    case hideControls
    case leave

    static func resolve(controlsVisible: Bool, hasInteractiveControls: Bool, phase: LiveChannelPlaybackPhase?) -> Self {
        guard controlsVisible, hasInteractiveControls, phase == .playing || phase == .paused else { return .leave }
        return .hideControls
    }
}

enum LiveChannelPlaybackFocusPolicy {
    struct Availability: Equatable {
        let isPresented: Bool
        let canPlayPause: Bool
        let canGoLive: Bool
        let canToggleFavorite: Bool
        var canMultiview = false
        var canOpenLibraryTitle = false

        static let hidden = Availability(
            isPresented: false,
            canPlayPause: false,
            canGoLive: false,
            canToggleFavorite: false
        )

        var preferredControl: LiveChannelControl { .timeline }

        func contains(_ control: LiveChannelControl?) -> Bool {
            guard isPresented, let control else { return false }
            switch control {
            case .previous, .next, .timeline, .playback, .audio, .subtitles, .cardTab, .cardExit,
                 .onNowItem, .playbackInfo:
                return true
            case .playPause:
                return canPlayPause
            case .goLive:
                return canGoLive
            case .favorite:
                return canToggleFavorite
            case .multiview:
                return canMultiview
            case .openLibraryTitle:
                return canOpenLibraryTitle
            case .surface, .close, .retry:
                return false
            }
        }
    }

    static func interruptionControl(canRetry: Bool) -> LiveChannelControl {
        canRetry ? .retry : .close
    }
}

#if os(tvOS)
private struct LiveChannelRevealSurface: UIViewRepresentable {
    let onReveal: () -> Void

    func makeUIView(context: Context) -> UIButton {
        let view = UIButton(type: .custom)
        view.accessibilityIdentifier = "live-channel-reveal-surface"
        view.addTarget(context.coordinator, action: #selector(Coordinator.activate), for: .primaryActionTriggered)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.reveal))
        tap.allowedPressTypes = [UIPress.PressType.upArrow, .downArrow, .leftArrow, .rightArrow]
            .map { NSNumber(value: $0.rawValue) }
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        view.addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.reveal))
        pan.allowedPressTypes = []
        pan.allowedTouchTypes = tap.allowedTouchTypes
        view.addGestureRecognizer(pan)
        return view
    }

    func makeCoordinator() -> Coordinator { Coordinator(onReveal) }
    func updateUIView(_ uiView: UIButton, context: Context) { context.coordinator.onReveal = onReveal }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    @MainActor final class Coordinator: NSObject {
        var onReveal: () -> Void
        init(_ onReveal: @escaping () -> Void) { self.onReveal = onReveal }

        @objc func activate() { onReveal() }

        @objc func reveal(_ recognizer: UIGestureRecognizer) {
            if recognizer.state == .ended { onReveal() }
        }
    }
}
#endif

private struct LiveChannelActivityView: View {
    let phase: LiveChannelPlaybackPhase

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(.white)
            Text(phase.activityLabel)
                .font(.headline)
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .modifier(PanelGlassBackground(cornerRadius: PlozzTheme.Metrics.playerPanelCornerRadius))
        .accessibilityElement(children: .combine)
    }
}

private struct LiveChannelCompactStatusView: View {
    let icon: String?
    let title: LocalizedStringResource
    var showsProgress = false

    var body: some View {
        HStack(spacing: 10) {
            if showsProgress {
                ProgressView()
                    .tint(.white)
            } else if let icon {
                Image(systemName: icon)
            }
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .modifier(PanelGlassBackground(cornerRadius: 999))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

private struct LiveChannelStartupView: View {
    @FocusState.Binding var focus: LiveChannelControl?
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            ProgressView()
                .controlSize(.large)
                .tint(.white)
            Text(LiveChannelPlaybackPhase.loading.activityLabel)
                .font(.headline)
                .foregroundStyle(.white)
            Button("Close", action: onClose)
                .focused($focus, equals: .close)
                .buttonStyle(InfoActionButtonStyle(prominent: false))
        }
        .padding(36)
        .modifier(PanelGlassBackground(cornerRadius: PlozzTheme.Metrics.playerPanelCornerRadius))
    }
}

private struct LiveChannelInterruptionView: View {
    let interruption: LiveChannelInterruption
    let report: LiveChannelFailureReport?
    let canRetry: Bool
    @FocusState.Binding var focus: LiveChannelControl?
    let onRetry: () -> Void
    let onClose: () -> Void

    var body: some View {
        PlaybackFailureView(
            title: interruption.title, message: report?.message ?? interruption.message,
            systemImage: interruption.icon, report: report.map(PlaybackDiagnosticReport.playback),
            onRetry: canRetry ? onRetry : nil
        ) {
            if canRetry {
                Button("Retry", action: onRetry)
                    .focused($focus, equals: .retry)
                    .plozzActionButton(role: .primary)
                    .accessibilityIdentifier("playback-failure-retry")
            }
            Button("Close", action: onClose)
                .focused($focus, equals: .close)
                .plozzActionButton(role: .secondary)
        }
    }
}

@MainActor
@Observable
private final class LiveChannelPlayerPlaybackState {
    var phase: LiveChannelPlaybackPhase = .loading
    enum Output { case none, audioOnly, video }
    var output: Output = .none
    var videoAspectRatio: Double?
    var seekableWindow: LiveSeekableWindow?
    var seekablePicturePosition: TimeInterval = 0
    var isAtLiveEdge = true
    var behindLiveSeconds: TimeInterval = 0
    var localRewind = false
    var archiveDuration: TimeInterval = 0
    var canSeekArchive = false
    var archiveElapsed: TimeInterval = 0
    var timeShifted = false
    var pendingSeekRequest: LiveChannelSeekRequest?
    var settlingSeek: (request: LiveChannelSeekRequest, startedAt: TimeInterval, sawTarget: Bool)?
    var manualRetryCount = 0
    var isLoading = false
    var userPaused = false
    var isRecoveringProgramme = false
}

@MainActor
@Observable
private final class LiveChannelPlayerTrackState {
    private(set) var capabilities: PlayerEngineCapabilities?
    private(set) var audioTracks: [MediaTrack] = []
    private(set) var subtitleTracks: [MediaTrack] = []
    private(set) var selectedAudioID: Int?
    private(set) var selectedSubtitleID: Int?
    let subtitles = LiveSubtitleModel()
    private let preferences: LiveChannelTrackPreferences
    private var selectedAudioForSource: Int?
    private var selectedSubtitleForSource: Int?
    private var didApplySubtitlePreference = false
    private var appliedStyle: SubtitleStyle?
    /// The engine can drop a subtitle selection during loading, so choosing a preference does
    /// not mean the engine received it.
    private var hasSentSubtitlePreference = false

    init(preferences: LiveChannelTrackPreferences) {
        self.preferences = preferences
        subtitles.style = preferences.subtitleStyle
    }

    func setSubtitleStyle(_ style: SubtitleStyle, engine: any LiveChannelEngine) {
        preferences.setSubtitleStyle(style)
        refreshStyle(engine: engine)
    }

    func selectAudio(_ track: MediaTrack, engine: any LiveChannelEngine) {
        guard audioTracks.contains(track) else { return }
        selectedAudioForSource = track.id
        selectedAudioID = track.id
        if let language = AudioLanguagePolicy.trackLanguage(track) { preferences.audioLanguage = language }
        engine.selectAudioTrack(track)
    }

    func selectSubtitle(_ track: MediaTrack?, engine: any LiveChannelEngine) {
        if let track, !subtitleTracks.contains(track) { return }
        selectedSubtitleForSource = track?.id
        selectedSubtitleID = track?.id
        didApplySubtitlePreference = true
        hasSentSubtitlePreference = true
        if let track {
            preferences.subtitleMode = .all
            if let language = track.language { preferences.subtitleLanguage = language }
            subtitles.beginLiveFeed(permitsTimingOffsets: engine.supportsSubtitleTimingAdjustments(for: track))
        } else {
            preferences.subtitleMode = .off
            subtitles.clear()
        }
        engine.selectSubtitleTrack(track)
    }

    func refresh(engine: any LiveChannelEngine, isReady: Bool = true) {
        refreshStyle(engine: engine)
        capabilities = engine.capabilities
        let audio = engine.audioTracks
        let captions = engine.subtitleTracks
        if audio != audioTracks { audioTracks = audio }
        if captions != subtitleTracks { subtitleTracks = captions }
        let wanted = selectedAudioForSource.flatMap { id in audio.first { $0.id == id } }
            ?? preferences.audioLanguage.flatMap { AudioLanguagePolicy.matchingTrack($0, in: audio) }
        if let wanted, selectedAudioForSource != wanted.id {
            selectedAudioForSource = wanted.id
            if engine.currentAudioTrackID != wanted.id { engine.selectAudioTrack(wanted) }
        }
        selectedAudioID = engine.currentAudioTrackID ?? selectedAudioForSource
            ?? audio.first(where: \.isDefault)?.id
        guard !captions.isEmpty else { return }
        if !didApplySubtitlePreference {
            let chosen = captions.defaultSubtitleSelection(
                mode: preferences.subtitleMode,
                preferredLanguage: preferences.subtitleLanguage
            )
            didApplySubtitlePreference = true
            selectedSubtitleForSource = chosen?.id
            selectedSubtitleID = chosen?.id
        }
        guard isReady, !hasSentSubtitlePreference else { return }
        hasSentSubtitlePreference = true
        let chosen = selectedSubtitleForSource.flatMap { id in captions.first { $0.id == id } }
        if let chosen {
            subtitles.beginLiveFeed(permitsTimingOffsets: engine.supportsSubtitleTimingAdjustments(for: chosen))
        } else {
            subtitles.clear()
        }
        engine.selectSubtitleTrack(chosen)
    }

    func refreshStyle(engine: any LiveChannelEngine) {
        let style = preferences.subtitleStyle
        guard appliedStyle != style else { return }
        appliedStyle = style
        subtitles.style = style
        engine.updateSubtitleStyle(style)
    }

    func resetProgramme() {
        appliedStyle = nil
        capabilities = nil
        audioTracks = []
        subtitleTracks = []
        selectedAudioForSource = nil
        selectedAudioID = nil
        selectedSubtitleForSource = nil
        selectedSubtitleID = nil
        didApplySubtitlePreference = false
        hasSentSubtitlePreference = false
        subtitles.clear()
    }
}

enum LiveChannelSeekRequest: Equatable {
    case position(TimeInterval)
    case liveEdge
}

@MainActor
@Observable
final class LiveChannelPlayerModel {
    let engine: any LiveChannelEngine
    private(set) var sourceVideo: (range: SourceDynamicRange, frameRate: Double?)?
    var sourceDynamicRange: SourceDynamicRange? { sourceVideo?.range }
    var sourceFrameRate: Double? { sourceVideo?.frameRate }
    private(set) var failureReport: LiveChannelFailureReport?
    let videoZoom = PlayerVideoZoomModel()
    private let outputGroup: LiveChannelOutputGroup?
    private var outputPolicy: LiveChannelOutputPolicy
    private let outputID: UUID
    private let playbackState = LiveChannelPlayerPlaybackState()
    private let trackState: LiveChannelPlayerTrackState

    private(set) var phase: LiveChannelPlaybackPhase {
        get { playbackState.phase }
        set { playbackState.phase = newValue }
    }
    var hasPresentedFrame: Bool { playbackState.output == .video }
    var isPlayingAudioOnly: Bool { playbackState.output == .audioOnly }
    var hasStartedPlayback: Bool { playbackState.output != .none }
    private(set) var videoAspectRatio: Double? {
        get { playbackState.videoAspectRatio }
        set { playbackState.videoAspectRatio = newValue }
    }
    private(set) var seekableWindow: LiveSeekableWindow? {
        get { playbackState.seekableWindow }
        set {
            playbackState.seekableWindow = newValue
            if newValue == nil { playbackState.behindLiveSeconds = 0 }
        }
    }
    private(set) var behindLiveSeconds: TimeInterval {
        get { playbackState.behindLiveSeconds }
        set { playbackState.behindLiveSeconds = newValue }
    }
    private(set) var isAtLiveEdge: Bool {
        get { playbackState.isAtLiveEdge }
        set { playbackState.isAtLiveEdge = newValue }
    }
    private(set) var manualRetryCount: Int {
        get { playbackState.manualRetryCount }
        set { playbackState.manualRetryCount = newValue }
    }
    private var isLoading: Bool {
        get { playbackState.isLoading }
        set { playbackState.isLoading = newValue }
    }
    fileprivate private(set) var userPaused: Bool {
        get { playbackState.userPaused }
        set { playbackState.userPaused = newValue }
    }

    private var timeShifted: Bool {
        get { playbackState.timeShifted }
        set { playbackState.timeShifted = newValue }
    }
    private var isRecoveringProgramme: Bool {
        get { playbackState.isRecoveringProgramme }
        set { playbackState.isRecoveringProgramme = newValue }
    }
    private var pendingSeekRequest: LiveChannelSeekRequest? {
        get { playbackState.pendingSeekRequest }
        set { playbackState.pendingSeekRequest = newValue }
    }
    private var pendingSeekTarget: TimeInterval? {
        switch pendingSeekRequest ?? playbackState.settlingSeek?.request {
        case .position(let target): target
        case .liveEdge: seekableWindow?.upperBound
        case nil: nil
        }
    }
    @ObservationIgnored private var lastPosition: TimeInterval = 0
    @ObservationIgnored private var rewindClock: (edge: TimeInterval, playlistEdge: TimeInterval, uptime: TimeInterval)?
    var seekPosition: TimeInterval { pendingSeekTarget ?? lastPosition }
    var archiveDuration: TimeInterval { playbackState.archiveDuration }
    var archiveDisplayTime: TimeInterval { pendingSeekTarget ?? playbackState.archiveElapsed }
    @ObservationIgnored private var seekCommitTask: Task<Void, Never>?
    /// Keep one seek in flight because each superseding seek cancels AVPlayer's segment loads
    /// and repeated cancellations can stop the stream.
    @ObservationIgnored private var activeSeekID: UUID?
    @ObservationIgnored private(set) var tuneToFirstFrameSeconds: TimeInterval?
    var audioTracks: [MediaTrack] { trackState.audioTracks }
    var trackCapabilities: PlayerEngineCapabilities { trackState.capabilities ?? engine.capabilities }
    let audioEffects = PlayerAudioEffects()
    var volumeBoost: PlayerVolumeBoost { audioEffects.volumeBoost }
    var subtitleTracks: [MediaTrack] { trackState.subtitleTracks }
    var selectedAudioID: Int? { trackState.selectedAudioID }
    var selectedSubtitleID: Int? { trackState.selectedSubtitleID }
    var subtitles: LiveSubtitleModel { trackState.subtitles }

    private(set) var networkBlock: LiveTVNetworkBlock?
    private let presentation = PlayerPresentationState()
    var continuesExternally: Bool { presentation.systemPresentationActive }
    var externalDisplayActive: Bool { presentation.externalDisplayActive }
    private var hasExternalPresentation = false
    private var retainsExternalPlayback = false
    private var isVisible = true
    private var sceneIsActive = true
    let automaticPiP = AutomaticPictureInPictureHandoff()
    private var presentationRequestedContinuation = false
    private var permitsExternalPresentation = true
    @ObservationIgnored var onExternalContinuationChanged: (@MainActor (Bool) -> Void)?
    @ObservationIgnored var onPresentationInvalidated: (@MainActor () -> Void)?

    private struct Source: Equatable {
        let channelID: String
        let input: LiveChannelInput
    }

    private var source: Source
    var localRewind: Bool { playbackState.localRewind }
    @ObservationIgnored var preparesRewind: Bool
    private let defaultVideoZoom: @MainActor () -> VideoZoomPreference
    private let uptime: @MainActor () -> TimeInterval
    private let idleSleepGuard = DisplayWakeLease()
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    private var attemptStartedAt: TimeInterval = 0
    private var firstFrameTimingStartedAt: TimeInterval = 0
    @ObservationIgnored private var startTiming: LiveStartTiming
    @ObservationIgnored private(set) var bufferAdaptation: LiveBufferAdaptationScope?
    @ObservationIgnored private var adaptationSignals = LiveBufferAdaptationSignals()
    private var bufferingStartedAt: TimeInterval?
    @ObservationIgnored private var diagnostics = LiveChannelDiagnostics()
    @ObservationIgnored private var retuneBudget = LiveChannelRetuneBudget()
    @ObservationIgnored private var videoStall = LiveVideoStallEvidence()
    @ObservationIgnored private var softwareDecodeRetried = false
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    @ObservationIgnored private var foregroundTask: Task<Void, Never>?
    private var recoveryGeneration = 0
    private var attemptGeneration = 0
    private var attemptCount = 0
    private var isSuspended = false
    private var needsForegroundLoad = false
    private var pendingSourceReset = false
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var sessionReporting: LiveChannelSessionReporting?
    @ObservationIgnored private var reportedSessionStart = false
    @ObservationIgnored private var reportedSessionFailure = false
    @ObservationIgnored private let playbackJournal: PlaybackDiagnosticJournal
    @ObservationIgnored private let diagnosticSession = UUID()
    @ObservationIgnored private var diagnosticAttempt = UUID()
    @ObservationIgnored private var recordedAttemptFailure = false
    @ObservationIgnored private var lastSessionReport: TimeInterval?
    @ObservationIgnored private var lastSessionState: LiveTVPlaybackUpdate.State?

    private static let startupTimeout: TimeInterval = 30
    static let startWatchdogSeconds: TimeInterval = startupTimeout + 5
    private static let bufferingTimeout: TimeInterval = 60
    private static let maximumManualRetries = 2

    var sessionReportingID: UUID? { sessionReporting?.id }
    var intendsPlayback: Bool { !userPaused && hasStartedPlayback && !phase.isTerminal }

    init(
        engine: any LiveChannelEngine,
        channelID: String = "",
        input: LiveChannelInput,
        localRewind: Bool = false,
        preparesRewind: Bool = false,
        reloadsForRewind: Bool = LiveChannelRewindPolicy.reloadsToRecord,
        uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        outputGroup: LiveChannelOutputGroup? = nil,
        outputID: UUID = UUID(),
        isAudible: Bool = true,
        allowsDisplayMatching: Bool = true,
        allowsFastJoin: Bool = true,
        trackPreferences: LiveChannelTrackPreferences? = nil,
        defaultVideoZoom: @escaping @MainActor () -> VideoZoomPreference = { .onDemandDefault },
        bufferAdaptation: LiveBufferAdaptationScope? = nil,
        playbackJournal: PlaybackDiagnosticJournal = .shared
    ) {
        self.engine = engine
        self.preparesRewind = preparesRewind
        self.reloadsForRewind = reloadsForRewind
        self.defaultVideoZoom = defaultVideoZoom
        self.bufferAdaptation = bufferAdaptation
        videoZoom.restoreForPlayback(nil, defaultPreference: defaultVideoZoom(),
                                     supportsActivePicture: engine.supportsActivePictureAnalysis)
        self.playbackJournal = playbackJournal
        self.outputGroup = outputGroup
        self.outputID = outputID
        outputPolicy = LiveChannelOutputPolicy(
            isAudible: isAudible, suppressesDisplayMatching: !allowsDisplayMatching,
            allowsFastJoin: allowsFastJoin
        )
        self.trackState = LiveChannelPlayerTrackState(preferences: trackPreferences ?? LiveChannelTrackPreferences())
        source = Source(
            channelID: channelID,
            input: input
        )
        self.uptime = uptime
        startTiming = LiveStartTiming(selectedAt: uptime())
        playbackState.localRewind = localRewind
        if let outputGroup {
            outputGroup.register(
                engine, id: outputID, audible: isAudible,
                allowsDisplayMatching: allowsDisplayMatching, allowsFastJoin: allowsFastJoin
            )
            outputGroup.setBufferAdaptation(bufferAdaptation, id: outputID)
        } else {
            engine.configureLiveOutput(outputPolicy)
        }
    }

    convenience init(
        engine: any LiveChannelEngine,
        channelID: String = "",
        streamURL: URL,
        httpHeaders: [String: String] = [:],
        uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        outputGroup: LiveChannelOutputGroup? = nil,
        outputID: UUID = UUID(),
        isAudible: Bool = true,
        allowsDisplayMatching: Bool = true,
        allowsFastJoin: Bool = true,
        trackPreferences: LiveChannelTrackPreferences? = nil,
        bufferAdaptation: LiveBufferAdaptationScope? = nil
    ) {
        self.init(
            engine: engine, channelID: channelID, input: .stream(url: streamURL, httpHeaders: httpHeaders),
            uptime: uptime, outputGroup: outputGroup, outputID: outputID, isAudible: isAudible,
            allowsDisplayMatching: allowsDisplayMatching, allowsFastJoin: allowsFastJoin,
            trackPreferences: trackPreferences, bufferAdaptation: bufferAdaptation
        )
    }

    deinit {
        monitorTask?.cancel()
        recoveryTask?.cancel()
        foregroundTask?.cancel()
        seekCommitTask?.cancel()
        guard !stopped else { return }
        let engine = engine
        let group = outputGroup
        let id = outputID
        let invalidatePresentation = onPresentationInvalidated
        Task { @MainActor in
            invalidatePresentation?()
            group?.unregister(id, engine: engine)
            engine.setWatching(false)
            engine.stop()
        }
    }

    func setAudible(_ audible: Bool) {
        guard !stopped else { return }
        outputPolicy.isAudible = audible
        if let outputGroup { outputGroup.setAudible(audible, id: outputID, engine: engine) }
        else { engine.configureLiveOutput(outputPolicy) }
    }

    func setDisplayMatchingAllowed(_ allowed: Bool) {
        guard !stopped else { return }
        outputPolicy.suppressesDisplayMatching = !allowed
        if let outputGroup {
            outputGroup.setDisplayMatchingAllowed(allowed, id: outputID, engine: engine)
        } else {
            engine.configureLiveOutput(outputPolicy)
        }
    }

    var allowsDisplayMatching: Bool { !outputPolicy.suppressesDisplayMatching }

    func setFastJoinAllowed(_ allowed: Bool) {
        guard !stopped, outputPolicy.allowsFastJoin != allowed else { return }
        outputPolicy.allowsFastJoin = allowed
        if let outputGroup {
            outputGroup.setFastJoinAllowed(allowed, id: outputID, engine: engine)
        } else {
            engine.configureLiveOutput(outputPolicy)
        }
    }

    func setWatching(_ watching: Bool) {
        engine.setWatching(watching && !stopped)
    }

    func setPermitsExternalPresentation(_ allowed: Bool) {
        permitsExternalPresentation = allowed
        if !allowed { presentationRequestedContinuation = false }
        refreshExternalContinuation()
    }

    var canPause: Bool {
        // A replacement paused before startup needs playback to produce its first frame and
        // seekable range. Waiting for either would block resume.
        networkBlock == nil && !phase.isTerminal && (userPaused || phase == .paused
            || (hasPresentedFrame && (source.input.isArchive || supportsTimeShift)))
    }

    static let liveEdgeTolerance: TimeInterval = 3
    private static let maximumNormalLiveDelay: TimeInterval = 30

    /// Normal HLS delay varies by a segment as the playlist refreshes. Using the time-shift
    /// tolerance for untouched streams makes Go Live flicker.
    static func isBehindLive(_ behind: TimeInterval, timeShifted: Bool) -> Bool {
        timeShifted ? behind > liveEdgeTolerance : behind >= maximumNormalLiveDelay
    }

    var canGoLive: Bool {
        !source.input.isArchive && canPause && hasPresentedFrame && supportsTimeShift && !isAtLiveEdge
    }

    private var supportsTimeShift: Bool {
        if case .libraryChannel = source.input { return true }
        return seekableWindow?.supportsTimeShift == true
    }

    var canSeekWindow: Bool {
        guard !source.input.isArchive, !isScheduledSource, networkBlock == nil, !phase.isTerminal, !isLoading,
              !isSuspended, hasPresentedFrame, let seekableWindow else { return false }
        return seekableWindow.upperBound - Self.windowSeekTarget(seekableWindow.lowerBound, window: seekableWindow)
            > Self.liveEdgeTolerance
    }

    var seekWindowSeconds: TimeInterval? {
        guard !source.input.isArchive, let window = seekableWindow, let range = transportSeekRange else { return nil }
        let available = timelineEdge(in: window) - range.lowerBound
        return available > 0 ? available : nil
    }

    @ObservationIgnored private var retainedPreviewForProviderRewind = false
    private let reloadsForRewind: Bool
    @ObservationIgnored private var recordsRewind = false
    @ObservationIgnored private var rewindRequestsLeft = 0
    private static let maximumRewindRequests = 20

    func needsReload(forRewind enabled: Bool) -> Bool { reloadsForRewind && enabled != localRewind }

    private func recordRewindIfReady() {
        guard !reloadsForRewind, localRewind, !recordsRewind, rewindRequestsLeft > 0, phase == .playing,
              hasPresentedFrame, activeSeekID == nil, case .stream = source.input else { return }
        rewindRequestsLeft -= 1
        recordsRewind = engine.promoteLocalRewind()
    }

    @discardableResult
    func adoptRewindRole(_ enabled: Bool) -> Bool {
        if !reloadsForRewind {
            guard enabled != localRewind, !stopped else { return false }
            playbackState.localRewind = enabled
            rewindRequestsLeft = Self.maximumRewindRequests
            if !enabled, recordsRewind, isAtLiveEdge, engine.demoteLocalRewind() { recordsRewind = false }
            recordRewindIfReady()
            return true
        }
        guard enabled != localRewind, !isLoading, !stopped, !isSuspended, networkBlock == nil,
              !phase.isTerminal else { return false }
        let providerOnly = enabled ? !needsLocalRewind : retainedPreviewForProviderRewind
        guard providerOnly || (hasPresentedFrame && (enabled ? engine.promoteLocalRewind() : engine.demoteLocalRewind()))
        else { return false }
        playbackState.localRewind = enabled
        retainedPreviewForProviderRewind = enabled && providerOnly
        return true
    }

    var needsLocalRewind: Bool {
        if localRewind { return true }
        if (seekableWindow?.duration ?? 0) >= LiveChannelRewindPolicy.maximumLocalSeconds { return false }
        if case .stream(let url, let headers) = source.input, headers.isEmpty,
           hasPresentedFrame, engine.liveSnapshot.route == .nativeHLS,
           PlaybackDeliveryFailure.state(for: url)?.recentLivePlaylist?.nativeOnly == true { return false }
        return true
    }

    var archiveSeekRange: ClosedRange<TimeInterval>? {
        guard source.input.isArchive, playbackState.canSeekArchive, hasPresentedFrame, archiveDuration > 0, !isLoading,
              !isSuspended, !phase.isTerminal, networkBlock == nil else { return nil }
        return 0...archiveDuration
    }

    var transportSeekRange: ClosedRange<TimeInterval>? {
        if source.input.isArchive { return archiveSeekRange }
        guard canSeekWindow, let window = seekableWindow else { return nil }
        return Self.windowSeekTarget(window.lowerBound, window: window)...window.upperBound
    }

    static let seekCommitDelay: Duration = .milliseconds(450)

    static func windowSeekTarget(_ requested: TimeInterval, window: LiveSeekableWindow) -> TimeInterval {
        let floor = window.lowerBound + min(6, window.duration / 10)
        return min(max(requested, floor), window.upperBound)
    }

    func seek(by delta: TimeInterval) {
        seek(to: seekPosition + delta)
    }

    func seek(to position: TimeInterval, coalescing: Bool = true) {
        guard position.isFinite else { return }
        if let range = archiveSeekRange {
            pendingSeekRequest = .position(min(max(range.lowerBound, position), range.upperBound))
            scheduleSeek(coalescing: coalescing)
        } else if canSeekWindow, let seekableWindow {
            stageSeek(to: position, window: seekableWindow, coalescing: coalescing)
        }
    }

    var offersScrubThumbnails: Bool {
        guard canSeekWindow else { return false }
        switch engine.liveSnapshot.route {
        case .nativeHLS: return true
        case .localHLS, .software: return localRewind
        case .none, .audio: return false
        }
    }

    func scrubThumbnail(behindLive seconds: TimeInterval, maxWidth: Int) async -> CGImage? {
        guard canSeekWindow, let seekableWindow else { return nil }
        let generation = attemptGeneration
        let offset = min(seekableWindow.upperBound, timelineEdge(in: seekableWindow) - max(0, seconds))
            - seekableWindow.lowerBound
        let image = await engine.liveScrubThumbnail(secondsIntoWindow: max(0, offset), maxWidth: maxWidth)
        guard !Task.isCancelled, generation == attemptGeneration, canSeekWindow else { return nil }
        return image
    }

    func seek(behindLive seconds: TimeInterval, coalescing: Bool = true) {
        guard seconds.isFinite, canSeekWindow, let seekableWindow else { return }
        let position: TimeInterval
        if seconds <= 0 {
            position = seekableWindow.upperBound
        } else {
            position = timelineEdge(in: seekableWindow) - seconds
        }
        stageSeek(to: position, window: seekableWindow, coalescing: coalescing,
                  goLive: seconds <= 0)
    }

    private func timelineEdge(in window: LiveSeekableWindow) -> TimeInterval {
        if timeShifted, let target = pendingSeekTarget { return target + behindLiveSeconds }
        if let rewindClock { return rewindClock.edge + (uptime() - rewindClock.uptime) }
        // HLS holdback puts the picture behind the end of the window. A short rewind from
        // that endpoint can move playback forward.
        return isAtLiveEdge ? playbackState.seekablePicturePosition : window.upperBound
    }

    private func stageSeek(to requested: TimeInterval, window: LiveSeekableWindow, coalescing: Bool, goLive: Bool? = nil) {
        retuneBudget.interruptHealthyPlayback()
        let target = Self.windowSeekTarget(requested, window: window)
        let behind = max(0, timelineEdge(in: window) - target)
        timeShifted = !(goLive ?? (window.upperBound - target <= Self.liveEdgeTolerance))
        pendingSeekRequest = timeShifted ? .position(target) : .liveEdge
        isAtLiveEdge = !timeShifted
        behindLiveSeconds = timeShifted ? behind : 0
        if !timeShifted { rewindClock = nil }
        scheduleSeek(coalescing: coalescing)
    }

    private func scheduleSeek(coalescing: Bool) {
        playbackState.settlingSeek = nil
        seekCommitTask?.cancel()
        let generation = attemptGeneration
        seekCommitTask = Task { @MainActor [weak self] in
            if coalescing { try? await LiveTVTimer.sleep(for: Self.seekCommitDelay) }
            guard let self, !Task.isCancelled, generation == self.attemptGeneration else { return }
            self.seekCommitTask = nil
            await self.commitSeek(generation: generation)
        }
    }

    private func commitSeek(generation: Int) async {
        guard generation == attemptGeneration, activeSeekID == nil else { return }
        retuneBudget.interruptHealthyPlayback()
        let owner = UUID()
        activeSeekID = owner
        defer { if activeSeekID == owner { activeSeekID = nil } }
        while let request = pendingSeekRequest {
            guard !stopped, !isSuspended, !phase.isTerminal else {
                pendingSeekRequest = nil
                return
            }
            if source.input.isArchive && !engine.liveSnapshot.canSeekArchive {
                pendingSeekRequest = nil
                refreshFromEngine()
                return
            }
            diagnostics.event(.seek, attempt: attemptCount)
            phase = .seeking
            bufferingStartedAt = uptime()
            let issued: LiveChannelSeekRequest
            switch request {
            case .liveEdge:
                issued = .liveEdge
                await engine.seekToLiveEdge()
            case .position(let target):
                guard let range = transportSeekRange else { pendingSeekRequest = nil; return }
                let reachable = min(max(range.lowerBound, target), range.upperBound)
                issued = .position(reachable)
                await engine.seek(to: reachable)
            }
            guard generation == attemptGeneration, activeSeekID == owner else { return }
            if source.input.isArchive && !engine.liveSnapshot.canSeekArchive {
                pendingSeekRequest = nil
                refreshFromEngine()
                return
            }
            diagnostics.event(.seekCompleted, attempt: attemptCount)
            guard !stopped, !isSuspended, !phase.isTerminal else { return }
            if pendingSeekRequest == request {
                playbackState.settlingSeek = (issued, uptime(), false)
                pendingSeekRequest = nil
            }
            if !userPaused { engine.play() }
            refreshFromEngine()
            if seekCommitTask != nil { return }
        }
    }

    private func cancelPendingSeek(retiringAttempt: Bool = true) {
        seekCommitTask?.cancel()
        seekCommitTask = nil
        pendingSeekRequest = nil
        playbackState.settlingSeek = nil
        rewindClock = nil
        if retiringAttempt { activeSeekID = nil }
    }

    var canRetry: Bool {
        if case .failed(.input(.unsupportedSource)) = phase { return false }
        return networkBlock == nil && phase.isInterrupted && manualRetryCount < Self.maximumManualRetries
    }

    func setVisible(_ visible: Bool) {
        isVisible = visible
        refreshExternalContinuation()
        if !visible, !continuesExternally { stop() }
    }

    func setExternalContinuation(_ continuing: Bool) {
        guard !stopped, permitsExternalPresentation || !continuing else { return }
        presentationRequestedContinuation = continuing
        refreshExternalContinuation()
    }

    private func updateExternalPlaybackLease() {
        let retain = hasExternalPresentation || automaticPiP.isPending
        guard retain != retainsExternalPlayback else { return }
        retainsExternalPlayback = retain
        #if os(iOS)
        engine.setLivePresentationContinuation(retain)
        #endif
        onExternalContinuationChanged?(retain)
    }

    private func refreshExternalContinuation() {
        #if os(iOS)
        let actual = (engine as? any PictureInPicturePresentingEngine)?
            .continuesPlaybackInBackground == true
        #else
        let actual = false
        #endif
        let permitted = !stopped && permitsExternalPresentation && networkBlock == nil
        let system = permitted && (presentationRequestedContinuation || actual)
        let next = system || (permitted && externalDisplayActive)
        if !permitted || next { automaticPiP.cancel() }
        if system != continuesExternally {
            presentation.systemPresentationActive = system
        }
        let changed = next != hasExternalPresentation
        hasExternalPresentation = next
        updateExternalPlaybackLease()
        guard changed, !stopped else { return }
        if next {
            if isSuspended, !needsForegroundLoad {
                isSuspended = false
                if intendsPlayback { engine.play() }
            }
        } else if !isVisible {
            stop()
        } else if !sceneIsActive {
            handleScenePhase(.background, allowAutomaticStart: false)
        }
    }

    func setNetworkBlock(_ block: LiveTVNetworkBlock?) {
        guard block != networkBlock else { return }
        networkBlock = block
        guard !stopped else { return }
        if block != nil {
            automaticPiP.cancel()
            onPresentationInvalidated?()
            presentationRequestedContinuation = false
            refreshExternalContinuation()
            guard !stopped else { return }
            attemptGeneration &+= 1
            cancelRecovery()
            foregroundTask?.cancel()
            foregroundTask = nil
            isLoading = false
            needsForegroundLoad = true
            engine.stop()
            playbackState.output = .none
            subtitles.clear()
            phase = .paused
            idleSleepGuard.allowSleep()
        } else if isVisible, sceneIsActive, !userPaused {
            isSuspended = false
            resumeActivePlayback()
        }
    }

    func selectAudio(_ track: MediaTrack) {
        guard networkBlock == nil else { return }
        trackState.selectAudio(track, engine: engine)
    }

    func selectSubtitle(_ track: MediaTrack?) {
        trackState.selectSubtitle(track, engine: engine)
    }

    func setSubtitleStyle(_ style: SubtitleStyle) {
        trackState.setSubtitleStyle(style, engine: engine)
    }

    func setVolumeBoost(_ boost: PlayerVolumeBoost, replacingSpatialAudio: Bool = false) {
        engine.setVolumeBoost(boost, replacingSpatialAudio: replacingSpatialAudio)
        audioEffects.refreshVolumeBoost(from: engine)
    }

    func resolveSpatialBoost(_ prompt: SpatialBoostPrompt, keepOn: Bool) {
        guard !stopped, networkBlock == nil else { return }
        engine.resolveSpatialBoost(prompt, keepOn: keepOn)
        audioEffects.refreshVolumeBoost(from: engine)
    }

    private func refreshTracks() {
        audioEffects.refreshVolumeBoost(from: engine)
        trackState.refresh(engine: engine, isReady: !isLoading && hasStartedPlayback)
    }

    func matchesSource(
        channelID: String,
        input: LiveChannelInput
    ) -> Bool {
        source == Source(
            channelID: channelID,
            input: input
        )
    }

    func matchesSource(channelID: String, streamURL: URL, httpHeaders: [String: String]) -> Bool {
        matchesSource(channelID: channelID, input: .stream(url: streamURL, httpHeaders: httpHeaders))
    }

    fileprivate var interruption: LiveChannelInterruption? {
        switch phase {
        case .failed(let failure):
            return .failure(
                failure,
                libraryItemKind: engine.currentLibraryItem?.kind
            )
        case .ended:
            return .ended
        case .loading, .buffering, .seeking, .reconnecting, .playing, .paused, .completed:
            return nil
        }
    }

    var showsActivityIndicator: Bool {
        phase == .loading || phase == .buffering || phase == .seeking || phase == .reconnecting
    }

    func start() async {
        stopped = false
        startMonitor()
        guard !isSuspended, networkBlock == nil else {
            needsForegroundLoad = true
            return
        }
        await loadAttempt()
    }

    func setBufferAdaptation(_ scope: LiveBufferAdaptationScope?) {
        let changed = bufferAdaptation?.namespace != scope?.namespace
            || bufferAdaptation?.sourceID != scope?.sourceID
            || (bufferAdaptation == nil) != (scope == nil)
        if changed { flushBufferAdaptation() }
        bufferAdaptation = scope
        outputGroup?.setBufferAdaptation(scope, id: outputID)
    }

    func changeSource(
        channelID: String,
        input: LiveChannelInput,
        reporting: LiveChannelSessionReporting? = nil,
        localRewind: Bool? = nil,
        bufferAdaptation: LiveBufferAdaptationScope?? = nil
    ) async {
        let nextSource = Source(
            channelID: channelID,
            input: input
        )
        guard !stopped else { return }
        let changed = nextSource != source || sessionReporting?.id != reporting?.id
        setSessionReporting(reporting, reset: changed)
        let rewind = localRewind ?? self.localRewind
        if !changed, adoptRewindRole(rewind) {
            if let bufferAdaptation { setBufferAdaptation(bufferAdaptation) }
            return
        }
        let changesRewind = needsReload(forRewind: rewind)
        guard changed || changesRewind else {
            if let bufferAdaptation { setBufferAdaptation(bufferAdaptation) }
            return
        }
        if !changed {
            HandoffDiagnostics.emit("LIVE_TV event=rewindRoleReload route=\(engine.liveSnapshot.route) rewind=\(rewind)")
        }
        retainedPreviewForProviderRewind = false
        playbackState.localRewind = rewind

        if nextSource != source {
            videoZoom.restoreForPlayback(nil, defaultPreference: defaultVideoZoom(),
                                         supportsActivePicture: engine.supportsActivePictureAnalysis)
        }
        source = nextSource
        sourceVideo = nil
        resetProgrammeTracks()
        isRecoveringProgramme = false
        attemptGeneration += 1
        cancelRecovery()
        foregroundTask?.cancel()
        foregroundTask = nil
        retuneBudget = LiveChannelRetuneBudget()
        softwareDecodeRetried = false
        pendingSourceReset = false
        manualRetryCount = 0
        attemptCount = 0
        isLoading = false
        phase = .loading
        playbackState.output = .none
        seekableWindow = nil
        isAtLiveEdge = true
        timeShifted = false
        cancelPendingSeek()
        attemptStartedAt = uptime()
        startTiming = LiveStartTiming(selectedAt: attemptStartedAt)
        flushBufferAdaptation()
        if let bufferAdaptation {
            self.bufferAdaptation = bufferAdaptation
            outputGroup?.setBufferAdaptation(bufferAdaptation, id: outputID)
        }
        bufferingStartedAt = nil
        needsForegroundLoad = isSuspended
        idleSleepGuard.allowSleep()

        guard !isSuspended, networkBlock == nil else {
            if changesRewind {
                needsForegroundLoad = true
                engine.stop(preserveDisplayMode: true)
            } else {
                engine.pause()
            }
            return
        }
        await loadAttempt()
    }

    func changeSource(
        channelID: String,
        streamURL: URL,
        httpHeaders: [String: String] = [:],
        reporting: LiveChannelSessionReporting? = nil
    ) async {
        await changeSource(
            channelID: channelID, input: .stream(url: streamURL, httpHeaders: httpHeaders), reporting: reporting
        )
    }

    func setSessionReporting(_ reporting: LiveChannelSessionReporting?, reset: Bool = false) {
        let changed = sessionReporting?.id != reporting?.id
        if reset || sessionReporting?.id != reporting?.id {
            reportedSessionStart = false
            reportedSessionFailure = false
            lastSessionReport = nil
            lastSessionState = nil
        }
        sessionReporting = reporting
        if changed, reporting != nil, retainsExternalPlayback {
            onExternalContinuationChanged?(true)
        }
    }

    func retry() async {
        guard canRetry else { return }
        cancelRecovery()
        manualRetryCount += 1
        diagnostics.event(.retry, attempt: attemptCount + 1)
        userPaused = false
        await loadAttempt()
    }

    func togglePlayPause() {
        guard !phase.isTerminal else { return }
        if userPaused || phase == .paused {
            userPaused = false
            diagnostics.event(.resume, attempt: attemptCount)
            guard !isSuspended else { return }
            resumeActivePlayback()
        } else {
            guard canPause else { return }
            userPaused = true
            automaticPiP.cancel()
            updateExternalPlaybackLease()
            timeShifted = true
            diagnostics.event(.pause, attempt: attemptCount)
            if !isLoading { cancelRecovery() }
            engine.pause()
            phase = .paused
            bufferingStartedAt = nil
            idleSleepGuard.allowSleep()
        }
    }

    func goLive() async {
        guard canGoLive, !isSuspended, !isLoading else { return }
        seekCommitTask?.cancel()
        seekCommitTask = nil
        pendingSeekRequest = .liveEdge
        playbackState.settlingSeek = nil
        rewindClock = nil
        userPaused = false
        timeShifted = false
        isAtLiveEdge = true
        behindLiveSeconds = 0
        await commitSeek(generation: attemptGeneration)
    }

    #if os(iOS)
    func setExternalDisplayActive(_ active: Bool) {
        guard !stopped, active != externalDisplayActive else { return }
        presentation.externalDisplayActive = active
        engine.setExternalDisplayActive(active)
        refreshExternalContinuation()
        updateDisplayWakeLease()
    }
    #endif

    private func updateDisplayWakeLease() {
        idleSleepGuard.keepAwake(!stopped && phase == .playing && isVisible && sceneIsActive
            && !continuesExternally && !presentation.externalDisplayAllowsSleep)
    }

    func handleScenePhase(_ scenePhase: ScenePhase, allowAutomaticStart: Bool = true) {
        sceneIsActive = scenePhase == .active
        refreshExternalContinuation()
        guard !stopped else { return }
        if hasExternalPresentation {
            isSuspended = false
            updateDisplayWakeLease()
            return
        }
        #if os(tvOS)
        if scenePhase == .inactive { return }
        #elseif os(iOS)
        if allowAutomaticStart, scenePhase == .inactive || scenePhase == .background,
           permitsExternalPresentation, networkBlock == nil, !isSuspended,
           intendsPlayback, hasPresentedFrame, automaticPiP.prepare(for: outputID) {
            updateExternalPlaybackLease()
            idleSleepGuard.allowSleep()
            if scenePhase == .background {
                automaticPiP.waitForStart { [weak self] in
                    guard let self, !self.stopped, !self.sceneIsActive, !self.continuesExternally else { return }
                    self.handleScenePhase(.background, allowAutomaticStart: false)
                }
            }
            return
        }
        automaticPiP.cancel()
        updateExternalPlaybackLease()
        #endif
        switch scenePhase {
        case .active:
            guard isSuspended, !stopped else { return }
            diagnostics.event(.foreground, attempt: attemptCount)
            isSuspended = false
            guard !userPaused, !phase.isTerminal || isRecoveringProgramme else { return }
            resumeActivePlayback()
        case .inactive, .background:
            guard !stopped else { return }
            if !isSuspended {
                diagnostics.event(.suspend, attempt: attemptCount)
            }
            isSuspended = true
            cancelPendingSeek(retiringAttempt: scenePhase == .background)
            if !isLoading || scenePhase == .background { cancelRecovery() }
            engine.pause()
            if scenePhase == .background {
                // Pausing native HLS does not stop manifest and segment downloads.
                needsForegroundLoad = true
                attemptGeneration += 1
                isLoading = false
                foregroundTask?.cancel()
                foregroundTask = nil
                engine.stop()
            }
            idleSleepGuard.allowSleep()
        @unknown default:
            isSuspended = true
            cancelPendingSeek(retiringAttempt: false)
            diagnostics.event(.suspend, attempt: attemptCount)
            cancelRecovery()
            engine.pause()
            idleSleepGuard.allowSleep()
        }
    }

    private func feedBufferAdaptation() {
        guard let bufferAdaptation else { return }
        let stalling = (phase == .buffering || phase == .reconnecting) && pendingSeekTarget == nil && !userPaused
        let output = adaptationSignals.observe(
            isStalling: stalling, isStablePlaying: phase == .playing, at: uptime()
        )
        if output.stalled {
            bufferAdaptation.recordStall()
            PlozzLog.playback.info("LIVE_BUFFER_ADAPT id=\(startTiming.id) event=stall")
        }
        if output.stableSeconds > 0 { bufferAdaptation.recordStablePlayback(seconds: output.stableSeconds) }
    }

    private func flushBufferAdaptation() {
        let seconds = adaptationSignals.flush()
        if seconds > 0 { bufferAdaptation?.recordStablePlayback(seconds: seconds) }
    }

    func stop() {
        guard !stopped else { return }
        flushBufferAdaptation()
        recordPlaybackDiagnostic(.stopped)
        stopped = true
        automaticPiP.cancel()
        isRecoveringProgramme = false
        onPresentationInvalidated?()
        onPresentationInvalidated = nil
        presentationRequestedContinuation = false
        presentation.systemPresentationActive = false
        #if os(iOS)
        if externalDisplayActive {
            presentation.externalDisplayActive = false
            engine.setExternalDisplayActive(false)
        }
        #endif
        hasExternalPresentation = false
        updateExternalPlaybackLease()
        onExternalContinuationChanged = nil
        setSessionReporting(nil)
        attemptGeneration += 1
        diagnostics.event(.stop, attempt: attemptCount)
        cancelRecovery()
        foregroundTask?.cancel()
        foregroundTask = nil
        monitorTask?.cancel()
        monitorTask = nil
        engine.onFailure = nil
        engine.onEnded = nil
        engine.onLiveSourceReset = nil
        engine.onProgrammeChanged = nil
        engine.onTracksChanged = nil
        engine.onSubtitleCues = nil
        engine.onLiveOutputReadinessChanged = nil
        cancelPendingSeek()
        subtitles.clear()
        outputGroup?.unregister(outputID, engine: engine)
        engine.setWatching(false)
        engine.stop()
        idleSleepGuard.allowSleep()
    }

    private func loadAttempt() async {
        retuneBudget.interruptHealthyPlayback()
        guard !stopped, !isSuspended, networkBlock == nil else {
            needsForegroundLoad = true
            return
        }
        attemptGeneration += 1
        pendingSourceReset = false
        retainedPreviewForProviderRewind = false
        recordsRewind = false
        rewindRequestsLeft = Self.maximumRewindRequests
        let generation = attemptGeneration
        let source = source
        attemptCount += 1
        playbackState.archiveElapsed = 0
        playbackState.archiveDuration = 0
        playbackState.canSeekArchive = false
        lastPosition = 0
        installEngineCallbacks(for: generation)
        diagnostics.event(.load, attempt: attemptCount)
        engine.liveDecodeHint = softwareDecodeRetried && !isScheduledSource ? .software : .automatic
        videoStall.reset()
        failureReport = nil
        isLoading = true
        phase = .loading
        playbackState.output = .none
        seekableWindow = nil
        isAtLiveEdge = true
        timeShifted = false
        cancelPendingSeek()
        attemptStartedAt = uptime()
        diagnosticAttempt = UUID()
        recordedAttemptFailure = false
        recordPlaybackDiagnostic(.loading)
        firstFrameTimingStartedAt = attemptStartedAt
        startTiming.markAddressResolved(at: attemptStartedAt)
        tuneToFirstFrameSeconds = nil
        bufferingStartedAt = nil
        needsForegroundLoad = false
        do {
            try await engine.loadChannel(
                source.input, localRewind: reloadsForRewind && localRewind,
                preparesRewind: preparesRewind || (!reloadsForRewind && localRewind)
            )
        } catch is CancellationError {
            return
        } catch {
            guard generation == attemptGeneration, !stopped, networkBlock == nil else { return }
            isLoading = false
            if showRecoverableProgrammeIssue() { return }
            if let error = error as? LiveChannelInputError {
                fail(.input(error), generation: generation)
            } else if let error = error as? LibraryChannelError {
                fail(.library(error), generation: generation)
            } else {
                fail(.engine(error as? AppError ?? .invalidResponse), generation: generation)
            }
            return
        }
        guard generation == attemptGeneration, !stopped, !phase.isTerminal else { return }
        recordPlaybackDiagnostic(.loaded)
        isLoading = false
        if isSuspended || userPaused {
            engine.pause()
        } else if recoveryTask != nil, engine.isPaused {
            engine.play()
        }
        refreshTracks()
        refreshFromEngine()
        if pendingSourceReset { requestRetune() }
    }

    private func installEngineCallbacks(for generation: Int) {
        engine.onFailure = { [weak self] error in
            self?.fail(.engine(error), generation: generation)
        }
        engine.onEnded = { [weak self] in
            self?.streamEnded(generation: generation)
        }
        engine.onLiveSourceReset = { [weak self] in
            self?.sourceNeedsRetune(generation: generation)
        }
        engine.onProgrammeChanged = { [weak self] in
            guard let self, !self.stopped, self.networkBlock == nil, self.attemptGeneration == generation else { return }
            self.resetProgrammeTracks()
            self.isRecoveringProgramme = false
            self.playbackState.output = .none
            self.seekableWindow = nil
            self.manualRetryCount = 0
            self.attemptStartedAt = self.uptime()
            self.firstFrameTimingStartedAt = self.attemptStartedAt
            self.bufferingStartedAt = nil
            self.phase = self.userPaused ? .paused : .loading
        }
        engine.onTracksChanged = { [weak self] in
            guard let self, !self.stopped, self.attemptGeneration == generation else { return }
            self.refreshTracks()
        }
        engine.onSubtitleCues = { [weak self] cues in
            guard let self, !self.stopped, self.attemptGeneration == generation else { return }
            self.subtitles.tick(self.engine.subtitlePresentationTime)
            self.subtitles.updateLiveCues(cues)
        }
        engine.onLiveOutputReadinessChanged = { [weak self] in
            guard let self, !self.stopped, !self.isLoading, !self.hasStartedPlayback,
                  self.attemptGeneration == generation,
                  self.engine.liveSnapshot.firstFrameReady || self.engine.isAudioOnlyPlaybackReady else { return }
            self.refreshFromEngine()
        }
        trackState.refreshStyle(engine: engine)
    }

    private var relayRequestFirstByteMilliseconds: Int? {
        guard case .stream(let url, _) = source.input else { return nil }
        return LiveStartTiming.requestFirstByteMilliseconds(
            of: PlaybackDeliveryFailure.state(for: url)?.evidence.root
        )
    }

    static let firstFrameMonitorInterval = Duration.milliseconds(40)
    static let steadyMonitorInterval = Duration.milliseconds(250)

    private func startMonitor() {
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                let interval = (self?.hasStartedPlayback == true && self?.phase == .playing)
                    ? Self.steadyMonitorInterval : Self.firstFrameMonitorInterval
                try? await LiveTVTimer.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                self.refreshFromEngine()
            }
        }
    }

    func refreshFromEngine() {
        if let facts = engine.probedSourceFacts, let range = facts.range {
            if sourceVideo?.range != range || sourceVideo?.frameRate != facts.videoFrameRate {
                sourceVideo = (range, facts.videoFrameRate)
            }
        }
        var healthyPosition: TimeInterval?
        defer {
            if let healthyPosition {
                retuneBudget.observeHealthyPlayback(position: healthyPosition, uptime: uptime())
            } else {
                retuneBudget.interruptHealthyPlayback()
            }
        }
        refreshExternalContinuation()
        trackState.refreshStyle(engine: engine)
        guard networkBlock == nil else { return }
        guard !stopped, !phase.isTerminal || isRecoveringProgramme else {
            idleSleepGuard.allowSleep()
            return
        }
        guard !isSuspended else {
            idleSleepGuard.allowSleep()
            return
        }
        if showRecoverableProgrammeIssue() { return }
        if isRecoveringProgramme {
            isRecoveringProgramme = false
            phase = .loading
        }

        let snapshot = engine.liveSnapshot
        let aspectRatio = engine.videoAspectRatio
        if videoAspectRatio != aspectRatio { videoAspectRatio = aspectRatio }
        subtitles.tick(engine.subtitlePresentationTime)
        diagnostics.sample(snapshot, uptime: uptime(), attempt: attemptCount)
        if isLoading {
            phase = .loading
            if !userPaused, !isScheduledSource {
                enforceStartupTimeout()
            }
            idleSleepGuard.allowSleep()
            return
        }
        if snapshot.phase == .failed {
            if engine.isCapturingLiveFailureDiagnostic {
                idleSleepGuard.allowSleep()
                return
            }
            if case .failed(let error) = engine.status {
                fail(.engine(error))
            } else {
                fail(.engine(.invalidResponse))
            }
            return
        }
        if snapshot.phase == .ended {
            streamEnded()
            return
        }
        if snapshot.position.isFinite { lastPosition = snapshot.position }
        reconcileSeekLanding(snapshot)
        if source.input.isArchive {
            playbackState.canSeekArchive = snapshot.canSeekArchive
            if !snapshot.canSeekArchive {
                pendingSeekRequest = nil
                playbackState.settlingSeek = nil
            }
            playbackState.archiveElapsed = max(0, lastPosition)
            let duration = engine.duration
            playbackState.archiveDuration = duration.isFinite ? max(0, duration) : 0
        } else {
            refreshLiveWindow(snapshot)
        }
        let audioReady = !hasPresentedFrame && engine.isAudioOnlyPlaybackReady
        if !hasPresentedFrame, snapshot.firstFrameReady {
            playbackState.output = .video
            recordPlaybackDiagnostic(.firstFrame)
            tuneToFirstFrameSeconds = max(0, uptime() - firstFrameTimingStartedAt)
            if let line = startTiming.markFirstFrame(at: uptime(), relayRequestFirstByteMilliseconds: relayRequestFirstByteMilliseconds) {
                PlozzLog.playback.info(line)
            }
            refreshTracks()
            diagnostics.tuneToFirstFrame(
                attempt: attemptCount,
                startedAt: firstFrameTimingStartedAt,
                firstFrameAt: uptime()
            )
        } else if !hasStartedPlayback, audioReady, snapshot.phase == .playing {
            playbackState.output = .audioOnly
            refreshTracks()
        }
        if !hasStartedPlayback, !userPaused, !isScheduledSource, respondToUndecodedVideo(snapshot) { return }
        if userPaused {
            phase = .paused
        } else if pendingSourceReset || recoveryTask != nil {
            phase = .reconnecting
        } else if !hasStartedPlayback {
            phase = .loading
        } else {
            switch snapshot.phase {
            case .idle, .loading: phase = .loading
            case .playing: phase = snapshot.firstFrameReady || audioReady ? .playing : .buffering
            case .paused: phase = .paused
            case .seeking: phase = .seeking
            case .rebuffering: phase = .buffering
            case .stalled(let reconnecting): phase = reconnecting ? .reconnecting : .buffering
            case .ended, .failed: break
            }
        }
        if showsActivityIndicator {
            if bufferingStartedAt == nil { bufferingStartedAt = uptime() }
        } else {
            bufferingStartedAt = nil
        }
        if hasPresentedFrame, let line = startTiming.observeBuffering(showsActivityIndicator, at: uptime()) {
            PlozzLog.playback.info(line)
        }
        if hasPresentedFrame {
            feedBufferAdaptation()
            recordRewindIfReady()
        }
        if !userPaused, phase != .paused, !isScheduledSource {
            if hasStartedPlayback {
                enforceBufferingTimeout()
            } else {
                enforceStartupTimeout()
            }
        }
        updateDisplayWakeLease()
        reportSessionActivity(position: snapshot.position)
        if phase == .playing, snapshot.firstFrameReady || audioReady,
           activeSeekID == nil, pendingSeekTarget == nil {
            healthyPosition = snapshot.position
        }
    }

    private func respondToUndecodedVideo(_ snapshot: LiveChannelEngineSnapshot) -> Bool {
        guard !pendingSourceReset, recoveryTask == nil else { return false }
        let codec = engine.liveVideoCodecName
        guard videoStall.observe(snapshot, hasVideoTrack: codec != nil) else { return false }
        videoStall.reset()
        if !source.input.isArchive, !softwareDecodeRetried, engine.supportsLiveSoftwareDecode, snapshot.route != .software {
            softwareDecodeRetried = true
            diagnostics.event(.videoNoneDecodedRetry, attempt: attemptCount)
            sourceNeedsRetune()
        } else {
            fail(.videoNotDecoded(codec: codec))
        }
        return true
    }

    private var isScheduledSource: Bool {
        if case .libraryChannel = source.input { return true }
        return false
    }

    /// Aether can report the new position before updating `behindLiveSeconds`. Wait for both
    /// readings to agree before releasing the playhead.
    private func reconcileSeekLanding(_ snapshot: LiveChannelEngineSnapshot) {
        guard let settling = playbackState.settlingSeek else { return }
        let tolerance = PlaybackClockReconciler.pendingSeekReleaseTolerance
        let elapsed = max(0, uptime() - settling.startedAt)
        let arrived: Bool
        switch settling.request {
        case .position(let target):
            let advance = snapshot.position - target
            let near = abs(advance) < tolerance
            if near && !settling.sawTarget { playbackState.settlingSeek?.sawTarget = true }
            let atTarget = near || (settling.sawTarget && !userPaused && advance >= 0 && advance < tolerance + elapsed)
            if let range = snapshot.seekableRange, let behind = snapshot.behindLiveSeconds, !source.input.isArchive {
                arrived = atTarget && abs(max(0, range.upperBound - snapshot.position) - behind) < tolerance
            } else {
                arrived = atTarget
            }
        case .liveEdge:
            if (engine.liveStartupCushionSeconds ?? 0) > 0, let atEdge = snapshot.isAtLiveEdge {
                arrived = atEdge
            } else {
                let behind = snapshot.behindLiveSeconds ?? snapshot.seekableRange.map { $0.upperBound - snapshot.position }
                let clocksAgree = snapshot.seekableRange.map { range in
                    behind.map { abs(max(0, range.upperBound - snapshot.position) - $0) < tolerance } == true
                } ?? true
                arrived = clocksAgree && behind.map { $0.isFinite && !Self.isBehindLive($0, timeShifted: false) } == true
            }
        }
        if engine.isPlaybackPositionReady && arrived {
            if case .position(let target) = settling.request, !source.input.isArchive, timeShifted,
               let range = snapshot.seekableRange {
                rewindClock = (target + behindLiveSeconds, range.upperBound, settling.startedAt)
            }
            playbackState.settlingSeek = nil
        } else if elapsed >= 8 {
            diagnostics.event(.seekNotConfirmed, attempt: attemptCount)
            playbackState.settlingSeek = nil
            rewindClock = nil
        }
    }

    private static func windowMoved(from old: LiveSeekableWindow?, to new: LiveSeekableWindow?) -> Bool {
        guard let old, let new else { return old != new }
        return abs(new.lowerBound - old.lowerBound) >= 1 || abs(new.upperBound - old.upperBound) >= 1
    }

    private func refreshLiveWindow(_ snapshot: LiveChannelEngineSnapshot) {
        let window = snapshot.seekableRange.flatMap {
            LiveSeekableWindow(ranges: [(start: $0.lowerBound, duration: $0.upperBound - $0.lowerBound)])
        }
        if Self.windowMoved(from: seekableWindow, to: window) { seekableWindow = window }
        if let window {
            let position = min(max(window.lowerBound, lastPosition), window.upperBound)
            if abs(position - playbackState.seekablePicturePosition) >= 1 {
                playbackState.seekablePicturePosition = position
            }
        }
        guard pendingSeekTarget == nil else { return }
        if let window = seekableWindow, let rewindClock, snapshot.position.isFinite {
            let edge = timelineEdge(in: window)
            let lag = max(0, edge - snapshot.position)
            let expectedFrontier = rewindClock.playlistEdge + (uptime() - rewindClock.uptime)
            if abs(expectedFrontier - window.upperBound) < Self.maximumNormalLiveDelay, lag > 0 {
                behindLiveSeconds = min(lag, max(0, edge - Self.windowSeekTarget(window.lowerBound, window: window)))
                isAtLiveEdge = false
                return
            }
        }
        rewindClock = nil
        let behind: TimeInterval? = if let behind = snapshot.behindLiveSeconds, behind.isFinite {
            behind
        } else {
            seekableWindow.map { $0.upperBound - snapshot.position }
        }
        if (engine.liveStartupCushionSeconds ?? 0) > 0,
           let atLiveEdge = snapshot.isAtLiveEdge, let behind, behind.isFinite {
            isAtLiveEdge = atLiveEdge
            if atLiveEdge, !userPaused { timeShifted = false }
            behindLiveSeconds = atLiveEdge ? 0 : max(0, behind)
        } else if let behind, behind.isFinite {
            if !userPaused, behind <= Self.liveEdgeTolerance { timeShifted = false }
            isAtLiveEdge = !Self.isBehindLive(behind, timeShifted: timeShifted)
            behindLiveSeconds = isAtLiveEdge ? 0 : max(0, behind)
        } else {
            isAtLiveEdge = true
            behindLiveSeconds = 0
        }
    }

    private func resetProgrammeTracks() {
        audioEffects.refreshVolumeBoost(from: nil)
        trackState.resetProgramme()
    }

    private func showRecoverableProgrammeIssue() -> Bool {
        guard isScheduledSource, let issue = engine.recoverableProgrammeIssue else { return false }
        if phase != .failed(.library(issue)) { subtitles.clear() }
        isRecoveringProgramme = true
        isLoading = false
        failureReport = .init(failure: .library(issue), diagnostic: engine.livePlaybackFailureDiagnostic)
        phase = .failed(.library(issue))
        playbackState.output = .none
        seekableWindow = nil
        bufferingStartedAt = nil
        idleSleepGuard.allowSleep()
        return true
    }

    private func reportSessionActivity(position: TimeInterval) {
        guard let sessionReporting, hasStartedPlayback, !phase.isTerminal, !isSuspended, !stopped else { return }
        let state: LiveTVPlaybackUpdate.State = phase == .paused ? .paused : .playing
        let now = uptime()
        if !reportedSessionStart {
            reportedSessionStart = true
            lastSessionReport = now
            lastSessionState = .playing
            sessionReporting.update(.init(state: .started, positionSeconds: position))
        } else if lastSessionState != state || now - (lastSessionReport ?? now) >= 15 {
            lastSessionReport = now
            lastSessionState = state
            sessionReporting.update(.init(state: state, positionSeconds: position))
        }
    }

    private func reportSessionFailure(_ report: LiveChannelFailureReport, pipeline: PlaybackPipelineSnapshot?) {
        if !recordedAttemptFailure {
            recordedAttemptFailure = true
            recordPlaybackDiagnostic(.failed, failure: report.diagnostic, pipeline: pipeline)
        }
        guard let sessionReporting, !reportedSessionFailure else { return }
        reportedSessionFailure = true
        sessionReporting.failed(report)
    }

    private func recordPlaybackDiagnostic(
        _ event: PlaybackDiagnosticJournal.Event, failure: PlaybackFailureDiagnostic? = nil,
        pipeline: PlaybackPipelineSnapshot? = nil
    ) {
        guard attemptCount > 0 else { return }
        let shape: PlaybackDiagnosticJournal.Source
        switch source.input {
        case .libraryChannel: shape = .libraryChannel
        case .stream(let url, _), .archive(let url, _, _):
            shape = url.pathExtension.lowercased() == "m3u8" ? .serverHLS : .serverFile
        }
        playbackJournal.record(
            event, session: diagnosticSession, attempt: diagnosticAttempt,
            facts: .init(provider: nil, engine: .plozzigen, content: source.input.isArchive ? .onDemand : .live, source: shape),
            elapsed: max(0, uptime() - attemptStartedAt), liveFailure: failure,
            pipeline: pipeline
        )
    }

    private func resumeActivePlayback() {
        attemptStartedAt = uptime()
        bufferingStartedAt = nil
        if needsForegroundLoad {
            guard foregroundTask == nil else { return }
            foregroundTask = Task { [weak self] in
                guard let self else { return }
                await self.loadAttempt()
                guard !Task.isCancelled else { return }
                self.foregroundTask = nil
            }
        } else if pendingSourceReset {
            requestRetune()
        } else {
            engine.play()
            refreshFromEngine()
        }
    }

    private func sourceNeedsRetune(generation: Int? = nil) {
        guard generation.map({ $0 == attemptGeneration }) ?? true,
              !source.input.isArchive, !stopped, !phase.isTerminal else { return }
        retuneBudget.interruptHealthyPlayback()
        if !pendingSourceReset {
            diagnostics.event(.sourceReset, attempt: attemptCount)
            pendingSourceReset = true
        }
        requestRetune()
    }

    @discardableResult
    func requestRetune() -> Task<Void, Never>? {
        guard pendingSourceReset, !stopped, !phase.isTerminal,
              !isSuspended, !userPaused, !isLoading else { return nil }
        if let recoveryTask { return recoveryTask }
        guard !retuneBudget.isExhausted else {
            fail(.recoveryExhausted)
            return nil
        }
        phase = .reconnecting
        let recovery = recoveryGeneration
        let delay = retuneBudget.delayBeforeNextAttempt(uptime: uptime())
        let task = Task { [weak self] in
            do {
                if delay > 0 { try await LiveTVTimer.sleep(for: .seconds(delay)) }
            } catch is CancellationError {
                return
            } catch {
                self?.fail(.engine(.unknown("recovery scheduling")))
                return
            }
            guard let self, !Task.isCancelled,
                  self.recoveryGeneration == recovery, !self.stopped,
                  !self.isSuspended, !self.userPaused else { return }
            self.retuneBudget.recordAttempt(uptime: self.uptime())
            self.diagnostics.event(.retune, attempt: self.attemptCount + 1)
            await self.loadAttempt()
            guard self.recoveryGeneration == recovery else { return }
            self.recoveryTask = nil
            self.refreshFromEngine()
            if self.pendingSourceReset { self.requestRetune() }
        }
        recoveryTask = task
        return task
    }

    private func cancelRecovery() {
        retuneBudget.interruptHealthyPlayback()
        recoveryGeneration += 1
        recoveryTask?.cancel()
        recoveryTask = nil
    }

    private func enforceStartupTimeout() {
        let timeout = Self.startupTimeout + (engine.liveStartupCushionSeconds ?? 0)
        guard uptime() - attemptStartedAt >= timeout else { return }
        fail(.startupTimedOut)
    }

    private func enforceBufferingTimeout() {
        guard showsActivityIndicator,
              let bufferingStartedAt,
              uptime() - bufferingStartedAt >= Self.bufferingTimeout else {
            return
        }
        fail(.bufferingTimedOut)
    }

    private func fail(
        _ failure: LiveChannelPlaybackFailure,
        generation: Int? = nil
    ) {
        guard generation.map({ $0 == attemptGeneration }) ?? true,
              !stopped, !phase.isTerminal || isRecoveringProgramme else { return }
        if showRecoverableProgrammeIssue() { return }
        if case .engine(.serverUnreachable) = failure, case .stream = source.input,
           hasStartedPlayback, let diagnostic = engine.livePlaybackFailureDiagnostic,
           diagnostic.stage == .playback, diagnostic.engineFailure == .liveSourceUnavailable,
           diagnostic.httpStatus == nil {
            cancelPendingSeek()
            sourceNeedsRetune()
            return
        }
        switch failure {
        case .input, .library, .ended, .initializationFailed:
            diagnostics.event(.failure, attempt: attemptCount)
        case .engine(let error):
            diagnostics.event(.failure, attempt: attemptCount, error: error)
        case .startupTimedOut:
            diagnostics.event(.startupTimeout, attempt: attemptCount)
        case .videoNotDecoded:
            diagnostics.event(.videoNoneDecoded, attempt: attemptCount)
        case .bufferingTimedOut:
            diagnostics.event(.stallTimeout, attempt: attemptCount)
        case .recoveryExhausted:
            diagnostics.event(.retuneExhausted, attempt: attemptCount)
        }
        phase = .failed(failure)
        cancelPendingSeek()
        isRecoveringProgramme = false
        attemptGeneration += 1
        isLoading = false
        cancelRecovery()
        foregroundTask?.cancel()
        foregroundTask = nil
        let report = LiveChannelFailureReport(
            failure: failure, diagnostic: engine.livePlaybackFailureDiagnostic, delivery: engine.liveDeliveryEvidence
        )
        let pipeline = PlaybackPipelineSnapshot(engine.liveTelemetry)
        failureReport = report
        engine.stop()
        idleSleepGuard.allowSleep()
        reportSessionFailure(report, pipeline: pipeline)
    }

    private func streamEnded(generation: Int? = nil) {
        guard generation.map({ $0 == attemptGeneration }) ?? true,
              !stopped, !phase.isTerminal || isRecoveringProgramme else { return }
        isRecoveringProgramme = false
        diagnostics.event(.ended, attempt: attemptCount)
        phase = source.input.isArchive ? .completed : .ended
        attemptGeneration += 1
        isLoading = false
        cancelRecovery()
        foregroundTask?.cancel()
        foregroundTask = nil
        cancelPendingSeek()
        if source.input.isArchive {
            recordPlaybackDiagnostic(.ended)
            engine.stop()
            onPresentationInvalidated?()
            setPermitsExternalPresentation(false)
            idleSleepGuard.allowSleep()
            return
        }
        let report = LiveChannelFailureReport(
            failure: .ended, diagnostic: engine.livePlaybackFailureDiagnostic, delivery: engine.liveDeliveryEvidence
        )
        let pipeline = PlaybackPipelineSnapshot(engine.liveTelemetry)
        failureReport = report
        engine.stop()
        idleSleepGuard.allowSleep()
        reportSessionFailure(report, pipeline: pipeline)
    }
}

enum LiveChannelPlaybackPhase: Equatable {
    case loading
    case buffering
    case seeking
    case reconnecting
    case playing
    case paused
    case failed(LiveChannelPlaybackFailure)
    case ended
    case completed

    var isTerminal: Bool { self == .completed || isInterrupted }

    var isInterrupted: Bool {
        switch self {
        case .failed, .ended:
            return true
        case .loading, .buffering, .seeking, .reconnecting, .playing, .paused, .completed:
            return false
        }
    }

    func statusLabel(isAtLiveEdge: Bool, isScheduledChannel: Bool = false) -> LocalizedStringResource {
        switch self {
        case .loading:
            return "CONNECTING"
        case .buffering:
            return "BUFFERING"
        case .seeking:
            return "SEEKING"
        case .reconnecting:
            return "RECONNECTING"
        case .playing:
            if isScheduledChannel { return isAtLiveEdge ? "ON NOW" : "DELAYED" }
            return isAtLiveEdge ? "LIVE" : "BEHIND LIVE"
        case .paused:
            return "PAUSED"
        case .failed:
            return "PLAYBACK ERROR"
        case .ended, .completed:
            return "PLAYBACK ENDED"
        }
    }

    var activityLabel: LocalizedStringResource {
        switch self {
        case .seeking: "Seeking…"
        case .reconnecting: "Reconnecting…"
        case .buffering: "Buffering…"
        default: "Loading channel…"
        }
    }
}

enum LibraryChannelPlaybackCopy {
    static func returnToCurrentTitle(isScheduledChannel: Bool) -> LocalizedStringResource {
        isScheduledChannel ? "Jump to now" : "Jump to live"
    }

    static func failureTitle(for kind: MediaItemKind?) -> LocalizedStringResource {
        switch kind {
        case .movie: "Couldn't play this movie"
        case .episode: "Couldn't play this episode"
        default: "Couldn't play this program"
        }
    }
}

private struct LiveChannelInterruption {
    let icon: String
    let title: LocalizedStringResource
    let message: LocalizedStringResource

    static func failure(
        _ failure: LiveChannelPlaybackFailure,
        libraryItemKind: MediaItemKind? = nil
    ) -> LiveChannelInterruption {
        let base: LiveChannelInterruption
        switch failure {
        case .ended:
            base = ended
        case .initializationFailed:
            base = LiveChannelInterruption(
                icon: "exclamationmark.triangle", title: "Can’t play this channel", message: failure.message
            )
        case .input(let error):
            base = LiveChannelInterruption(
                icon: "exclamationmark.triangle.fill",
                title: "Channel unavailable",
                message: error.message
            )
        case .library(let error):
            base = LiveChannelInterruption(
                icon: "exclamationmark.triangle.fill",
                title: LibraryChannelPlaybackCopy.failureTitle(for: libraryItemKind),
                message: error.message
            )
        case .startupTimedOut:
            base = LiveChannelInterruption(
                icon: "exclamationmark.triangle.fill",
                title: "Playback timed out",
                message: failure.message
            )
        case .videoNotDecoded:
            base = LiveChannelInterruption(
                icon: "exclamationmark.triangle.fill",
                title: "Can’t play this channel",
                message: failure.message
            )
        case .bufferingTimedOut:
            base = LiveChannelInterruption(
                icon: "pause.circle",
                title: "Playback stalled",
                message: failure.message
            )
        case .engine(let error):
            base = LiveChannelInterruption(
                icon: "exclamationmark.triangle.fill",
                title: "Can’t play this channel",
                message: LiveChannelPlaybackFailure.engineMessage(error)
            )
        case .recoveryExhausted:
            base = LiveChannelInterruption(
                icon: "exclamationmark.triangle",
                title: "Playback interrupted",
                message: failure.message
            )
        }
        return base
    }

    static var ended: LiveChannelInterruption {
        LiveChannelInterruption(
            icon: "stop.circle.fill",
            title: "Playback ended",
            message: LiveChannelPlaybackFailure.ended.message
        )
    }
}
#endif

enum LiveChannelDisplayPolicy {
    static func matchesDisplay(isExpanded: Bool, isMultiview: Bool) -> Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    static var fadesDisplayChanges: Bool { false }
}

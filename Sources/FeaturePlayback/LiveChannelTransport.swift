#if canImport(SwiftUI) && canImport(UIKit)
import AVFoundation
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

enum LiveChannelCardTab: Hashable, CaseIterable {
    case info, onNow, guide

    var title: LocalizedStringResource {
        switch self {
        case .info:
            LocalizedStringResource(
                "player.category.info", defaultValue: "Info",
                comment: "Tab in the in-player options panel showing playback details."
            )
        case .onNow: LocalizedStringResource(
            "live.player.tab.onNow", defaultValue: "On Now",
            comment: "Tab beneath the live TV timeline showing what other channels are airing."
        )
        case .guide: LocalizedStringResource(
            "live.player.tab.guide", defaultValue: "Guide",
            comment: "Tab beneath the live TV timeline showing the channel guide under the video."
        )
        }
    }

    var identifier: String {
        switch self {
        case .info: "live-channel-info"
        case .onNow: "live-channel-on-now"
        case .guide: "live-channel-guide"
        }
    }
}

struct LiveChannelOverlay: View {
    @Environment(\.playerTabletopControls) private var tabletop
    let title: String // l10n:content — provider-supplied channel name
    let logoURL: URL?
    let plozzChannelID: String?
    var plozzChannelMood: LibraryChannelArtworkMood? = nil
    let channelID: String
    let input: LiveChannelInput
    let program: LiveChannelProgramInfo?
    let earlierPrograms: [LiveChannelProgramInfo]
    let libraryItem: LibraryChannelItem?
    let openLibraryItem: ((LibraryChannelItem) -> Void)?
    let phase: LiveChannelPlaybackPhase
    let isAtLiveEdge: Bool
    let behindLiveSeconds: TimeInterval
    let canPause: Bool
    let canGoLive: Bool
    let seekWindowSeconds: TimeInterval?
    var seekWithoutPausing = true
    let onSeekBy: (TimeInterval) -> Void
    let onSeekBehindLive: (TimeInterval) -> Void
    @FocusState.Binding var focus: LiveChannelControl?
    let onClose: () -> Void
    let onPrevious: () -> Void
    let onPlayPause: () -> Void
    let onGoLive: () -> Void
    let onNext: () -> Void
    let onMultiview: (() -> Void)?
    let guideContent: ((LiveChannelGuideEmbedding) -> AnyView)?
    let pendingGuideOpen: Bool
    let consumeGuideOpen: () -> Void
    let onGuideCardChange: (Bool) -> Void
    let loadOnNow: @MainActor () -> [LiveChannelOnNowItem]
    let onTuneChannel: ((String) -> Void)?
    let tracks: LiveChannelPlayerModel
    let diagnosticsEnabled: Bool
    let toggleDiagnostics: () -> Void
    let onTracksPresentationChange: (Bool) -> Void
    let onControlActivity: () -> Void
    let onDismissControls: () -> Void
    var archiveSkipIntervals: @MainActor () -> (backward: SkipInterval, forward: SkipInterval) = {
        (PlaybackSettings.default.skipBackwardInterval, PlaybackSettings.default.skipForwardInterval)
    }
    var hasTouchGestureSurface = false
    var touchBackgroundTapRevision = 0
    var touchTimelineOnly = false
    var onTouchScrubbingChanged: (Bool) -> Void = { _ in }
    var onExpandPreview: (() -> Void)?
    var onCollapsePreview: (() -> Void)?
    var previewStatus: LocalizedStringResource?

    @Environment(\.playerCardMetrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @State private var openMenu: LiveChannelTrackMenuKind?
    #if os(tvOS)
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var returningMenu: LiveChannelTrackMenuKind?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    #else
    @State private var menuReturnFocus: LiveChannelControl?
    #endif
    @State private var trackOptions = PlayerControlsModel(audioDelayRange: PlayerAudioSyncAdjustment.liveRange)
    @Environment(NightShiftSettingsModel.self) private var circadian: NightShiftSettingsModel?
    @State private var subtitleScreen: PlayerControls.SubtitleScreen = .tracks
    @State private var playbackScreen: PlayerControls.PlaybackScreen = .options
    @State private var audioScreen: PlayerControls.AudioScreen = .options
    #if os(iOS)
    @Environment(\.tabletopLevelsEnabled) private var tabletopLevelsEnabled
    @Environment(\.tabletopRoutesWidth) private var tabletopRoutesWidth
    private enum MobileSheet: String, Identifiable {
        case zoom, subtitles, audioSync
        var id: Self { self }
    }
    @State private var mobileMenu = PlayerMenuPresentation()
    @State private var mobileSheet: MobileSheet?
    #endif
    @State private var panelHeights: [PlayerControls.Category: CGFloat] = [:]
    @State private var panelBackRequest = 0
    @FocusState private var panelFocus: PlayerControls.FocusSlot?
    @State private var cardOpen = false
    @State private var cardTab: LiveChannelCardTab = .info
    @State private var onNowItems: [LiveChannelOnNowItem] = []
    @State private var guideGrabsFocus = false
    @State private var tabFocusedAt: Date?
    @State private var focusedPill: LiveChannelCardTab?
    @State private var badgesTop: CGFloat = 0
    @State private var layerBottom: CGFloat = 0
    @State private var availableSize: CGSize = .zero
    @State private var scrub = LiveChannelTimelineScrub()
    @State private var scrubBehind: TimeInterval?
    @State private var scrubEndedAt: Date?
    @State private var scrubThumbnail: CGImage?
    @State private var scrubThumbnailWanted: TimeInterval?
    @State private var scrubThumbnailTask: Task<Void, Never>?
    @State private var scrubPanActive = false
    @State private var flickCommitTask: Task<Void, Never>?
    @State private var timelineFocused = false
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    @State private var touchViewportSize: CGSize = .zero
    #endif

    private var isTouchPortrait: Bool {
        #if os(iOS)
        availableSize.width > 0 && availableSize.width < availableSize.height
        #else
        false
        #endif
    }

    var body: some View {
        layout
            .onChange(of: scrubBehind) { _, behind in scrubMoved(behind) }
            #if os(iOS)
            .onChange(of: scrubBehind != nil) { _, scrubbing in
                if scrubbing { openMenu = nil }
                onTouchScrubbingChanged(scrubbing)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    resetScrub()
                    mobileMenu.reset()
                }
            }
            #endif
            .task(id: scrubBehind != nil) {
                guard scrubBehind != nil else { return }
                while !Task.isCancelled, scrubBehind != nil {
                    onControlActivity()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        .environment(\.channelLogoPreservesSourceCorners, true)
        .playerPlatformAppearance()
        .animation(.easeInOut(duration: 0.2), value: openMenu)
        .animation(.easeInOut(duration: 0.3), value: styleEditing)
        .onChange(of: trackOptionsSource, initial: true) { _, source in syncTrackOptions(source) }
        .onChange(of: tracks.audioEffects.spatialBoostPrompt) { _, _ in
            trackOptions.audioEffects.refreshVolumeBoost(from: tracks.engine)
        }
        .onChange(of: circadian.map(ObjectIdentifier.init), initial: true) { trackOptions.circadian = circadian }
        .onChange(of: locale.identifier) { syncTrackOptions(trackOptionsSource) }
        .onChange(of: focus) { _, control in focusChanged(control) }
        .onChange(of: openMenu != nil || cardOpen || mobileOptionsBusy) { _, pinned in
            onTracksPresentationChange(pinned)
        }
        .onChange(of: cardOpen && cardTab == .guide) { _, showing in onGuideCardChange(showing) }
        .onChange(of: pendingGuideOpen, initial: true) { _, pending in
            guard pending else { return }
            consumeGuideOpen()
            guideGrabsFocus = true
            if cardOpen { select(.guide) } else { openCard(.guide) }
        }
        .task {
            guard let surface = LiveChannelScreenshotHook.pendingSurface else { return }
            LiveChannelScreenshotHook.pendingSurface = nil
            try? await Task.sleep(for: .milliseconds(600))
            switch surface {
            case .info: openCard(.info)
            case .onNow: openCard(.onNow)
            case .guide: openCard(.guide)
            case .playback: toggleMenu(.playback)
            }
        }
        .onChange(of: channelID) { _, _ in
            trackOptions.audioSyncAdjustment.cancel()
            resetScrub()
            invalidateMobileMenu()
        }
        .onChange(of: input) { _, _ in
            trackOptions.audioSyncAdjustment.cancel()
            resetScrub()
            invalidateMobileMenu()
        }
        .onChange(of: seekWindowSeconds == nil) { _, unavailable in
            if unavailable { resetScrub() }
        }
        .onDisappear {
            trackOptions.audioSyncAdjustment.cancel()
            invalidateMobileMenu()
            resetScrub()
            onTracksPresentationChange(false)
            #if os(iOS)
            onTouchScrubbingChanged(false)
            #endif
        }
        #if os(iOS)
        .task(id: mobileMenu.destination) { presentMobileDestination() }
        .onChange(of: phase) { _, phase in
            if phase == .loading { invalidateMobileMenu() }
        }
        .onChange(of: PlayerMoreMenu.hasOptions(trackOptions, availability: mobileMenuAvailability)) { _, available in
            if !available { mobileMenu.reset() }
        }
        .plozzSheet(item: $mobileSheet) { sheet in
            switch sheet {
            case .zoom: PlayerZoomSettingsSheet(model: tracks.videoZoom)
            case .subtitles: LiveSubtitleSettingsSheet(tracks: tracks, controls: trackOptions)
            case .audioSync:
                LiveAudioSyncSheet(tracks: tracks, controls: trackOptions, apply: trackActions.setAudioDelay)
            }
        }
        #endif
        #if os(tvOS)
        .defaultFocus($focus, .timeline)
        .observingSystemPlaybackAudio(trackOptions.systemAudio, isVisible: true)
        .onChange(of: openMenu.map(hasTVMenu) ?? true) { _, available in
            if !available { closeMenu() }
        }
        .onChange(of: returningMenu.map(hasTVMenu) ?? true) { _, available in
            if !available { returningMenu = nil; focus = .timeline }
        }
        .onExitCommand(perform: handleExit)
        .background(TVFocusActivityObserver(onActivity: onControlActivity))
        #endif
    }

    private var mobileOptionsBusy: Bool {
        #if os(iOS)
        mobileMenu.isBusy || mobileSheet != nil
        #else
        false
        #endif
    }

    private func invalidateMobileMenu() {
        #if os(iOS)
        mobileMenu.reset()
        mobileSheet = nil
        #endif
    }

    @ViewBuilder
    private var layout: some View {
        #if os(iOS)
        if let onExpandPreview {
            inlinePreviewLayout(expand: onExpandPreview)
        } else {
            touchLayout
        }
        #else
        ZStack(alignment: .top) {
            Color.clear
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    layerBottom = $0.maxY
                    availableSize = $0.size
                }
            scrim
                .opacity(styleEditing ? 0 : 1)
            topBar
                .opacity(styleEditing ? 0 : 1)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                bottomCluster
            }
            .opacity(styleEditing ? 0 : 1)
            menuLayer
        }
        .ignoresSafeArea()
        #endif
    }

    // MARK: Layout constants (see `PlayerControls` for the parking arithmetic)

    #if os(tvOS)
    private static let horizontalMargin: CGFloat = 60
    private static let bottomMargin: CGFloat = 48
    private static let cardGap: CGFloat = 32
    #else
    private static let horizontalMargin: CGFloat = 0
    private static let bottomMargin: CGFloat = 0
    private static let cardGap: CGFloat = 18
    #endif
    private static let stackSpacing: CGFloat = 18
    private static let panelLift: CGFloat = 18
    private static var cardCatchUp: CGFloat { max(0, bottomMargin - cardGap) }
    private static var cardBottomPad: CGFloat { max(0, horizontalMargin - bottomMargin) }
    private var cardLift: CGFloat { cardHeight + Self.cardBottomPad + Self.cardGap }

    private var cardHeight: CGFloat {
        #if os(tvOS)
        cardTab == .guide ? 540 : metrics.cardHeight
        #else
        cardTab == .guide ? touchGuideHeight : touchMetrics.cardHeight
        #endif
    }

    private var availableTabs: [LiveChannelCardTab] {
        LiveChannelCardTab.allCases.filter { $0 != .guide || guideContent != nil }
    }
    private var revealClock: Animation {
        #if os(tvOS)
        reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.5)
        #else
        .easeInOut(duration: 0.24)
        #endif
    }

    private var status: LocalizedStringResource {
        if input.isArchive, phase == .playing { return "REPLAY" }
        return phase.statusLabel(isAtLiveEdge: isAtLiveEdge, isScheduledChannel: plozzChannelID != nil)
    }

    // MARK: Chrome

    private var scrim: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: min(geometry.size.height * 0.25, 220))
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                    .frame(height: max(geometry.size.height * 0.55, 420))
            }
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack(spacing: tabletop ? 8 : 18) {
            #if os(iOS)
            Button(action: onClose) {
                Label("Close", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .font(.body.weight(.semibold))
            }
            .buttonStyle(PlayerGlassCircleButtonStyle(diameter: 44))
            .accessibilityIdentifier("live-channel-close")
            .focused($focus, equals: .close)
            .reportSubtitleControlsFrame(
                in: tracks.subtitles.controlsLayout, region: .topControls, isVisible: !touchChromeHidden
            )
            if tabletop && !cardOpen {
                touchTitleBlock
                    .padding(.horizontal, 12)
                    .frame(minHeight: 54)
                    .playerPanelBackground(cornerRadius: 16)
                    .padding(.leading, tabletopRoutesWidth > 0 ? tabletopRoutesWidth + 8 : 0)
                touchBadges
            }
            #endif
            if !tabletop || cardOpen { Spacer(minLength: 0) }
            #if os(iOS)
            if !isTouchPortrait {
                libraryButton
                    .reportSubtitleControlsFrame(
                        in: tracks.subtitles.controlsLayout, region: .topControls, isVisible: !touchChromeHidden
                    )
            }
            #else
            libraryButton
            #endif
        }
        .foregroundStyle(.white)
        .padding(.horizontal, Self.horizontalMargin)
        #if os(tvOS)
        .padding(.top, 60)
        .opacity(cardOpen ? 0 : 1)
        #else
        .padding(.top, Self.touchTopBarInset)
        #endif
        .plozzFocusSection()
    }

    // MARK: Bottom cluster

    private var bottomCluster: some View {
        VStack(alignment: .leading, spacing: Self.stackSpacing) {
            VStack(alignment: .leading, spacing: Self.stackSpacing) {
                titleAndBadgesRow
                timelineRow
                    .reportSubtitleControlsFrame(
                        in: tracks.subtitles.controlsLayout, region: .timeline, isVisible: !cardOpen && !styleEditing
                    )
                    .opacity(cardOpen ? 0 : 1)
                    .allowsHitTesting(!cardOpen)
                tabRow
            }
            .reportSubtitleControlsFrame(
                in: tracks.subtitles.controlsLayout, region: .transport, isVisible: !cardOpen && !styleEditing
            )
            card
                .reportSubtitleControlsFrame(
                    in: tracks.subtitles.controlsLayout, region: .card, isVisible: cardOpen && !styleEditing
                )
                .padding(.top, Self.cardGap - Self.stackSpacing)
                .padding(.bottom, Self.cardBottomPad)
                .offset(y: cardOpen ? 0 : Self.cardCatchUp)
                .disabled(!cardOpen)
        }
        .offset(y: cardOpen ? 0 : cardLift)
        .animation(revealClock, value: cardOpen)
        .padding(.horizontal, Self.horizontalMargin)
        .padding(.bottom, Self.bottomMargin)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var titleAndBadgesRow: some View {
        HStack(alignment: .bottom, spacing: 32) {
            titleBlock
                .reportSubtitleControlsFrame(
                    in: tracks.subtitles.controlsLayout, region: .title,
                    isVisible: !cardOpen && !styleEditing
                )
                .opacity(openMenu == nil && !cardOpen ? 1 : 0)
                .animation(.easeInOut(duration: 0.28), value: openMenu == nil)
            badges
                .layoutPriority(1)
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                ChannelLogoArtwork(
                    name: title, logoURL: logoURL, size: Self.logoSize,
                    cornerRadius: 8, plozzChannelID: plozzChannelID, plozzChannelMood: plozzChannelMood
                )
                if program != nil {
                    Text(title)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
                LiveChannelStatusPill(status: status, isLive: !input.isArchive && isAtLiveEdge && phase == .playing)
                #if os(tvOS)
                if let rewindAvailability {
                    Label {
                        Text(rewindAvailability)
                    } icon: {
                        Image(systemName: "backward.end")
                    }
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .accessibilityIdentifier("live-rewind-available")
                }
                #endif
            }
            Text(program?.title ?? title)
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var libraryButton: some View {
        if let libraryItem, let openLibraryItem {
            libraryTitleButton(
                LibraryChannelNavigationButton(item: libraryItem, action: openLibraryItem)
                    .focused($focus, equals: .openLibraryTitle)
            )
            .disabled(openMenu != nil || cardOpen || menuReturnLocksOut(.openLibraryTitle))
        }
    }

    @ViewBuilder
    private func libraryTitleButton(_ button: some View) -> some View {
        #if os(iOS)
        if isCompactWidth || tabletop {
            button
                .labelStyle(.iconOnly)
                .font(.headline)
                .buttonStyle(PlayerGlassCircleButtonStyle(diameter: 44))
        } else {
            button
                .lineLimit(1)
                .buttonStyle(InfoActionButtonStyle(prominent: false))
        }
        #else
        button.buttonStyle(InfoActionButtonStyle(prominent: false))
        #endif
    }

    private static var logoSize: CGSize {
        #if os(tvOS)
        CGSize(width: 72, height: 44)
        #else
        CGSize(width: 48, height: 30)
        #endif
    }

    // MARK: Track options (the VOD player's panel)

    private struct TrackOptionsSource: Equatable {
        var volumeBoost: PlayerVolumeBoost
        var audio: [MediaTrack]
        var subtitles: [MediaTrack]
        var selectedAudio: Int?
        var selectedSubtitle: Int?
        var style: SubtitleStyle
        var isHDR: Bool
        var capabilities: PlayerEngineCapabilities
    }

    private var trackOptionsSource: TrackOptionsSource {
        TrackOptionsSource(
            volumeBoost: tracks.volumeBoost,
            audio: tracks.audioTracks, subtitles: tracks.subtitleTracks,
            selectedAudio: tracks.selectedAudioID, selectedSubtitle: tracks.selectedSubtitleID,
            style: tracks.subtitles.style, isHDR: tracks.subtitles.isHDR,
            capabilities: menuCapabilities
        )
    }

    private var menuCapabilities: PlayerEngineCapabilities {
        #if os(tvOS)
        let capabilities = tracks.trackCapabilities.subtracting(.playbackSpeed)
        return tracks.continuesExternally ? capabilities.subtracting(.videoZoom) : capabilities
        #else
        return tracks.trackCapabilities
        #endif
    }

    private func syncTrackOptions(_ source: TrackOptionsSource) {
        guard !tracks.engine.isSessionReloading else { return }
        trackOptions.audioOptions = TrackMenuBuilder.audioOptions(
            tracks: source.audio, selectedID: source.selectedAudio, preferred: [], locale: locale
        )
        trackOptions.subtitleOptions = TrackMenuBuilder.subtitleOptions(
            tracks: source.subtitles, selectedID: source.selectedSubtitle, preferred: [], detectedLanguages: [:], locale: locale
        )
        trackOptions.subtitleStyle = source.style
        trackOptions.subtitlesRenderHDR = source.isHDR
        trackOptions.engineCapabilities = source.capabilities
        trackOptions.audioDelaySeconds = tracks.engine.audioDelaySeconds
        trackOptions.volumeBoost = source.volumeBoost
        trackOptions.secondarySubtitleImagePrimaryFormat = TrackMenuBuilder.imagePrimaryFormat(
            selectedPrimaryID: source.selectedSubtitle, engineTracks: source.subtitles, providerTracks: []
        )
        #if os(iOS)
        trackOptions.subtitleDelayAdjustable = tracks.subtitles.supportsPrimaryTimingOffset
        trackOptions.subtitleDelaySeconds = tracks.subtitles.offset
        #endif
        trackOptions.subtitleDownload.canSearch = false
    }

    private var trackActions: PlayerOptionsActions {
        let tracks = tracks
        var actions = PlayerOptionsActions()
        actions.selectAudio = { id in
            if let track = tracks.audioTracks.first(where: { $0.id == id }) { tracks.selectAudio(track) }
        }
        actions.selectSubtitle = { id in
            tracks.selectSubtitle(
                id == PlayerTrackOption.offID ? nil : tracks.subtitleTracks.first { $0.id == id }
            )
        }
        actions.setSubtitleStyle = { tracks.setSubtitleStyle($0) }
        actions.setVolumeBoost = { boost, replacingSpatialAudio in
            guard tracks.matchesSource(channelID: channelID, input: input),
                  tracks.engine.capabilities.contains(.volumeBoost) else { return }
            tracks.setVolumeBoost(boost, replacingSpatialAudio: replacingSpatialAudio)
            trackOptions.volumeBoost = tracks.volumeBoost
        }
        actions.setAudioDelay = { value in
            guard tracks.matchesSource(channelID: channelID, input: input),
                  tracks.engine.capabilities.contains(.audioDelay), value.isFinite else { return }
            let range = trackOptions.audioSyncAdjustment.range
            tracks.engine.setAudioDelay(min(range.upperBound, max(range.lowerBound, value)))
            trackOptions.audioDelaySeconds = tracks.engine.audioDelaySeconds
        }
        actions.togglePlayPause = onPlayPause
        return actions
    }

    private var styleEditing: Bool {
        openMenu == .subtitles && subtitleScreen.isStyleFamily
    }

    #if os(tvOS)
    @ViewBuilder
    private func optionsPanel(_ kind: LiveChannelTrackMenuKind) -> some View {
        PlayerOptionsPanel(
            category: kind.category, model: trackOptions, palette: palette, actions: trackActions,
            subtitleScreen: $subtitleScreen, heightCache: $panelHeights, focus: $panelFocus,
            close: closeMenu, backRequest: panelBackRequest,
            maximumHeight: max(
                0,
                availableSize.height - Self.horizontalMargin
                    - (styleEditing ? Self.horizontalMargin : menuBottomInset)
            ),
            offersDualSubtitles: false,
            playbackScreen: $playbackScreen, videoZoom: tracks.videoZoom,
            audioScreen: $audioScreen, additionalPlaybackRows: multiviewRows
        )
        .reportSubtitleControlsFrame(in: tracks.subtitles.controlsLayout, region: .menu, isVisible: !styleEditing)
        .id(kind)
        .plozzFocusSection()
    }
    #endif

    private func menuReturnLocksOut(_ control: LiveChannelControl) -> Bool {
        #if os(tvOS)
        if let returningMenu { return returningMenu.control != control }
        #endif
        return false
    }

    // MARK: Badges

    private var showsAudio: Bool {
        if !trackOptions.engineCapabilities.intersection([.audioDelay, .volumeBoost]).isEmpty { return true }
        #if os(tvOS)
        return Self.showsAudio(trackCount: tracks.audioTracks.count, systemAudio: trackOptions.systemAudio)
        #else
        return !tracks.audioTracks.isEmpty
        #endif
    }

    #if os(tvOS)
    static func showsAudio(trackCount: Int, systemAudio: SystemPlaybackAudio) -> Bool {
        trackCount > 1 || !systemAudio.availableSettings.isEmpty
    }

    private func hasTVMenu(_ kind: LiveChannelTrackMenuKind) -> Bool {
        switch kind {
        case .audio: showsAudio
        case .subtitles: showsSubtitles
        case .playback: showsZoom || onMultiview != nil
        }
    }

    private var multiviewRows: [PlayerOptionsRowSpec] {
        guard let onMultiview else { return [] }
        return [.init(slot: PlaybackOptionsPane.multiviewSlot, title: "Multiview", kind: .action {
            closeMenu()
            onMultiview()
        })]
    }
    #endif

    private var showsSubtitles: Bool { !tracks.subtitleTracks.isEmpty }
    private var showsZoom: Bool {
        tracks.engine.capabilities.contains(.videoZoom) && !tracks.continuesExternally
    }

    #if os(tvOS)
    private var firstToolbarControl: LiveChannelControl {
        if canGoLive { return .goLive }
        if showsSubtitles { return .subtitles }
        return showsAudio ? .audio : .playback
    }

    private func acceptsToolbarFocus(_ control: LiveChannelControl) -> Bool {
        voiceOverEnabled || !timelineFocused || control == firstToolbarControl
    }
    #endif

    private var badges: some View {
        HStack(spacing: 20) {
            if canGoLive {
                Button(action: onGoLive) {
                    Label(LibraryChannelPlaybackCopy.returnToCurrentTitle(isScheduledChannel: plozzChannelID != nil),
                          systemImage: "forward.end.fill").labelStyle(.titleAndIcon)
                }
                .playerGlassButton(prominent: true)
                .focused($focus, equals: .goLive)
                #if os(tvOS)
                .allowsHitTesting(acceptsToolbarFocus(.goLive))
                #endif
                .disabled(openMenu != nil || cardOpen || menuReturnLocksOut(.goLive))
                .padding(.trailing, 16)
                .accessibilityIdentifier("live-channel-go-live")
            }
            if showsSubtitles {
                badge(
                    LiveChannelTrackMenuKind.subtitles.title, systemImage: LiveChannelTrackMenuKind.subtitles.icon,
                    control: .subtitles, prominent: openMenu == .subtitles
                ) { toggleMenu(.subtitles) }
                    .accessibilityIdentifier("live-channel-subtitles")
            }
            if showsAudio {
                badge(
                    LiveChannelTrackMenuKind.audio.title, systemImage: LiveChannelTrackMenuKind.audio.icon,
                    control: .audio, prominent: openMenu == .audio
                ) { toggleMenu(.audio) }
                    .accessibilityIdentifier("live-channel-audio")
            }
            if showsZoom || onMultiview != nil {
                badge("More", systemImage: "ellipsis", control: .playback, prominent: openMenu == .playback) {
                    toggleMenu(.playback)
                }
                .accessibilityIdentifier("live-channel-playback")
            }
        }
        #if os(tvOS)
        .background {
            if openMenu == nil, !cardOpen {
                TVFocusActivityObserver(onActivity: {}, observesDirectionalPresses: false,
                                        onFailedMove: recoverMoveFromToolbar)
            }
        }
        #endif
        .reportSubtitleControlsFrame(
            in: tracks.subtitles.controlsLayout, region: .trackControls, isVisible: !cardOpen && !styleEditing
        )
        .opacity(cardOpen ? 0 : 1)
        .plozzFocusSection()
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top in
            if !cardOpen { badgesTop = top }
        }
    }

    #if os(tvOS)
    private func recoverMoveFromToolbar(_ direction: MoveCommandDirection) {
        guard openMenu == nil, !cardOpen else { return }
        let destination: LiveChannelControl
        switch direction {
        case .left where layoutDirection == .leftToRight, .right where layoutDirection == .rightToLeft:
            guard focus == .playback else { return }
            if showsAudio { destination = .audio }
            else if showsSubtitles { destination = .subtitles }
            else if canGoLive { destination = .goLive }
            else { destination = .timeline }
        case .down: destination = .timeline
        default: return
        }
        returningMenu = nil
        focus = destination
    }
    #endif

    private func badge(
        _ title: LocalizedStringResource, systemImage: String, control: LiveChannelControl,
        prominent: Bool = false, action: @escaping () -> Void
    ) -> some View {
        PlayerControlButton(title, systemImage: systemImage, prominent: prominent, action: action)
        .focused($focus, equals: control)
        .disabled(openMenu != nil || cardOpen || menuReturnLocksOut(control))
        #if os(tvOS)
        .allowsHitTesting(acceptsToolbarFocus(control))
        .background {
            if returningMenu?.control == control {
                NativeFocusRegionObserver { returningMenu = nil }
            }
        }
        #endif
    }

    @ViewBuilder
    private var menuLayer: some View {
        if let openMenu {
            #if os(tvOS)
            VStack(spacing: 0) {
                if !styleEditing { Spacer(minLength: 0) }
                optionsPanel(openMenu)
                if styleEditing { Spacer(minLength: 0) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, Self.horizontalMargin)
            .padding(.top, Self.horizontalMargin)
            .padding(.bottom, styleEditing ? Self.horizontalMargin : menuBottomInset)
            .transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
            #else
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                LiveChannelTrackPanel(kind: openMenu, model: tracks, focus: $focus, onSelect: closeMenu)
                    .reportSubtitleControlsFrame(in: tracks.subtitles.controlsLayout, region: .menu)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, Self.horizontalMargin)
            .padding(.top, Self.horizontalMargin)
            .padding(.bottom, menuBottomInset)
            .transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
            #endif
        }
    }

    private var menuBottomInset: CGFloat {
        guard layerBottom > badgesTop, badgesTop > 0 else { return 320 }
        return layerBottom - badgesTop + Self.panelLift
    }

    // MARK: Timeline

    #if os(tvOS)
    private var rewindAvailability: LocalizedStringResource? {
        guard !input.isArchive, let seconds = seekWindowSeconds, seconds.isFinite, seconds >= 1 else { return nil }
        let whole = seconds < 60 ? seconds.rounded(.down) : (seconds / 60).rounded(.down) * 60
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds < 60 ? [.seconds] : [.hours, .minutes]
        let duration = Duration.seconds(whole).formatted(.units(allowed: units, width: .abbreviated).locale(locale))
        return LocalizedStringResource("Rewind up to \(duration)", locale: locale,
                                       comment: "Available live TV history; the duration is measured back from live.")
    }
    #endif

    @ViewBuilder
    private var timelineRow: some View {
        #if os(tvOS)
        Button(action: timelineSelected) { timeline }
            .buttonStyle(LiveChannelTimelineButtonStyle { focused in
                timelineFocused = focused
                if focused { leftTabRow() } else { resetScrub() }
            })
            .background(timelineScrubPan)
            .onMoveCommand { direction in
                guard seekWindowSeconds != nil, !scrubPanActive,
                      scrubEndedAt.map({ Date().timeIntervalSince($0) > 0.5 }) ?? true else { return }
                guard scrubBehind == nil else { return }
                switch direction {
                case .left: onSeekBy(-Self.seekStep)
                case .right: onSeekBy(Self.seekStep)
                default: break
                }
            }
            .focusEffectDisabled()
            .focused($focus, equals: .timeline)
            .disabled(openMenu != nil || menuReturnLocksOut(.timeline))
            .accessibilityIdentifier("live-channel-timeline")
            .accessibilityLabel(Text(status))
            .accessibilityValue(rewindAvailability.map { Text($0) } ?? Text(verbatim: ""))
        #else
        VStack(spacing: 14) {
            timeline
            HStack(spacing: 28) {
                Button(action: onPrevious) {
                    Label("Previous Channel", systemImage: "backward.end.fill").labelStyle(.iconOnly)
                }
                .buttonStyle(PlayerGlassCircleButtonStyle(diameter: 48))
                if canPause || phase == .paused {
                    Button(action: onPlayPause) {
                        if phase == .paused {
                            Label("Play", systemImage: "play.fill").labelStyle(.iconOnly)
                        } else {
                            Label("Pause", systemImage: "pause.fill").labelStyle(.iconOnly)
                        }
                    }
                    .buttonStyle(PlayerGlassCircleButtonStyle(diameter: 56))
                }
                Button(action: onNext) {
                    Label("Next Channel", systemImage: "forward.end.fill").labelStyle(.iconOnly)
                }
                .buttonStyle(PlayerGlassCircleButtonStyle(diameter: 48))
            }
            .font(.title3.weight(.semibold))
        }
        #endif
    }

    @ViewBuilder private var timeline: some View {
        if input.isArchive {
            GuideArchiveTimeline(model: tracks, scrubRemaining: $scrubBehind, canSeek: seekWindowSeconds != nil)
        } else {
            liveTimeline
        }
    }

    private var liveTimeline: some View {
        LiveChannelTimeline(
            program: program,
            earlierPrograms: earlierPrograms,
            seekWindowSeconds: seekWindowSeconds,
            behindLiveSeconds: behindLiveSeconds,
            isAtLiveEdge: isAtLiveEdge,
            isPaused: phase == .paused,
            holdsFocusedShape: cardOpen,
            followsRemotePan: scrubPanActive,
            scrubBehind: $scrubBehind,
            scrubThumbnail: scrubThumbnail,
            showsScrubThumbnail: tracks.offersScrubThumbnails,
            previewAvailableSize: timelinePreviewSize,
            seekToBehindLive: seekWindowSeconds == nil ? nil : onSeekBehindLive
        )
        .id(channelID)
    }

    private var timelinePreviewSize: CGSize {
        #if os(iOS)
        touchViewportSize
        #else
        availableSize
        #endif
    }

    #if os(tvOS)
    private var timelineScrubPan: some View {
        LiveChannelTimelineScrubPan(
            isEnabled: timelineFocused && seekWindowSeconds != nil && openMenu == nil && !cardOpen,
            began: {
                flickCommitTask?.cancel()
                flickCommitTask = nil
                scrubPanActive = true
                let remaining = input.isArchive ? max(0, tracks.archiveDuration - tracks.archiveDisplayTime) : behindLiveSeconds
                scrub.begin(behindLive: scrubBehind ?? remaining, continuingFlick: scrubBehind != nil)
            },
            changed: { translation, speed, contactDuration in
                guard scrubPanActive, let window = seekWindowSeconds else { return }
                scrub.change(
                    translationX: Double(translation.x), translationY: Double(translation.y),
                    speed: speed, windowSeconds: window, isArchive: input.isArchive,
                    seekWithoutPausing: seekWithoutPausing, isPaused: phase == .paused,
                    contactDuration: contactDuration
                )
                if let behind = scrub.behindLive {
                    onControlActivity()
                    scrubBehind = behind
                }
            },
            ended: { committed in
                guard scrubPanActive else { return }
                if scrub.handledHorizontalPan { scrubEndedAt = Date() }
                scrubPanActive = false
                let outcome = scrub.end(gestureEnded: committed)
                if !committed || outcome == .cancel {
                    resetScrub()
                } else if outcome == .bridgeCommit, scrubBehind != nil {
                    flickCommitTask = Task { @MainActor in
                        try? await Task.sleep(for: ScrubGestureInterpreter.flickBridgeWindow)
                        guard !Task.isCancelled else { return }
                        commitScrub()
                    }
                } else {
                    commitScrub()
                }
            }
        )
    }
    #endif

    static let seekStep: TimeInterval = 10

    private func timelineSelected() {
        if scrubBehind != nil {
            scrubEndedAt = Date()
            commitScrub()
        } else {
            onPlayPause()
        }
    }

    private func commitScrub() {
        if let landing = scrubBehind { onSeekBehindLive(landing) }
        resetScrub()
    }

    private func resetScrub() {
        flickCommitTask?.cancel()
        flickCommitTask = nil
        scrubThumbnailTask?.cancel()
        scrubThumbnailTask = nil
        scrubThumbnailWanted = nil
        scrubThumbnail = nil
        scrubPanActive = false
        scrub.cancel()
        scrubBehind = nil
    }

    private func scrubMoved(_ behind: TimeInterval?) {
        guard let behind else {
            scrubThumbnailTask?.cancel()
            scrubThumbnailTask = nil
            scrubThumbnail = nil
            scrubThumbnailWanted = nil
            return
        }
        scrubThumbnailWanted = behind
        guard tracks.offersScrubThumbnails, scrubThumbnailTask == nil else { return }
        scrubThumbnailTask = Task { @MainActor in
            while !Task.isCancelled, let target = scrubThumbnailWanted {
                scrubThumbnailWanted = nil
                let image = await tracks.scrubThumbnail(behindLive: target, maxWidth: Self.scrubThumbnailPixels)
                guard !Task.isCancelled else { return }
                if scrubBehind != nil { scrubThumbnail = image }
            }
            guard !Task.isCancelled else { return }
            scrubThumbnailTask = nil
        }
    }

    static let scrubThumbnailPixels = 640

    // MARK: Tabs

    private var tabRow: some View {
        HStack(spacing: 20) {
            ForEach(availableTabs, id: \.self) { tab in
                Button { toggleCard(tab) } label: {
                    FocusReporting { focused in
                        if focused {
                            tabFocused(tab)
                            focusedPill = tab
                            tabFocusedAt = .now
                        } else if focusedPill == tab {
                            focusedPill = nil
                            DispatchQueue.main.async {
                                if focusedPill == nil, focus != .cardExit { tabFocusedAt = nil }
                            }
                        }
                    } content: {
                        Text(tab.title)
                    }
                }
                    .buttonStyle(PlayerTabButtonStyle(
                        focused: focusedPill == tab, selected: cardOpen && cardTab == tab
                    ))
                    .focused($focus, equals: .cardTab(tab))
                    .disabled(!isFocusable(.cardTab(tab)))
                    .accessibilityIdentifier(tab.identifier)
                    .reportSubtitleControlsFrame(
                        in: tracks.subtitles.controlsLayout, region: .tab(tab.identifier), isVisible: !styleEditing
                    )
            }
            Spacer(minLength: 20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { cardExitGuide }
        .plozzFocusSection()
        // tvOS can deliver the Up press that moved focus onto a pill after the pill gains
        // focus. Do not treat that press as an exit.
        .plozzMoveCommand { direction in
            guard direction == .up, cardOpen, let tabFocusedAt,
                  Date.now.timeIntervalSince(tabFocusedAt) > 0.3 else { return }
            exitCard()
        }
    }

    @ViewBuilder
    private var cardExitGuide: some View {
        #if os(tvOS)
        if cardExitGuideActive {
            Button(action: exitCard) {
                // UIKit cannot focus a fully transparent view.
                Color.black.opacity(0.001)
                    .frame(height: 8)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(LiveChannelTimelineButtonStyle { focused in
                if focused { exitCard() }
            })
            .focusEffectDisabled()
            .focused($focus, equals: .cardExit)
            .offset(y: -26)
        }
        #endif
    }

    private var cardExitGuideActive: Bool {
        cardOpen && openMenu == nil && tabFocusedAt != nil
    }

    private func isFocusable(_ control: LiveChannelControl) -> Bool {
        guard openMenu == nil else { return false }
        #if os(tvOS)
        return !menuReturnLocksOut(control) && (cardOpen || control == .cardTab(cardTab))
        #else
        return true
        #endif
    }

    @ViewBuilder
    private var card: some View {
        Group {
            switch cardTab {
            case .info:
                LiveChannelInfoCard(
                    title: title, logoURL: logoURL, plozzChannelID: plozzChannelID,
                    plozzChannelMood: plozzChannelMood, program: program,
                    compact: isTouchPortrait,
                    diagnosticsEnabled: diagnosticsEnabled, toggleDiagnostics: toggleDiagnostics,
                    focus: $focus
                )
            case .onNow:
                LiveChannelOnNowPanel(
                    items: onNowItems, currentChannelID: channelID,
                    focus: $focus, isCardOpen: cardOpen, select: selectOnNow
                )
            case .guide:
                if let guideContent {
                    guideCard(guideContent)
                }
            }
        }
        .frame(height: cardHeight)
    }

    private func guideCard(_ content: (LiveChannelGuideEmbedding) -> AnyView) -> some View {
        guideGrid(content)
            .padding(metrics.contentPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipShape(RoundedRectangle(
                cornerRadius: max(0, metrics.panelCornerRadius - metrics.contentPadding), style: .continuous
            ))
            .modifier(PanelGlassBackground(cornerRadius: metrics.panelCornerRadius, mediaGlass: true))
            #if os(iOS)
            .contentShape(Rectangle())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("live-channel-guide-panel")
            #endif
    }

    @ViewBuilder
    private func guideGrid(_ content: (LiveChannelGuideEmbedding) -> AnyView) -> some View {
        let grid = content(LiveChannelGuideEmbedding(
            back: { focus = .cardTab(.guide) },
            didTune: {
                closeCard()
                focus = .timeline
            },
            focusesPlayingChannel: guideGrabsFocus
        ))
        .id(guideGrabsFocus)
        #if os(iOS)
        grid
        #else
        grid.mask {
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: 0.8),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
        #endif
    }

    // MARK: Behaviour

    private func focusChanged(_ control: LiveChannelControl?) {
        switch control {
        case .cardTab(let tab):
            tabFocused(tab)
        case .timeline, .audio, .subtitles, .goLive, .playback, .openLibraryTitle:
            if cardOpen { closeCard() }
        case .cardExit:
            exitCard()
        case .onNowItem, .trackRow, .playbackInfo:
            tabFocusedAt = nil
        default:
            break
        }
    }

    private func tabFocused(_ tab: LiveChannelCardTab) {
        if !cardOpen {
            openCard(tab)
        } else if tab != cardTab {
            withAnimation(revealClock) { select(tab) }
        }
    }

    private func leftTabRow() {
        if cardOpen { closeCard() }
    }

    private func select(_ tab: LiveChannelCardTab) {
        if tab != .guide { guideGrabsFocus = false }
        if tab == .onNow { onNowItems = loadOnNow() }
        cardTab = tab
    }

    private func openCard(_ tab: LiveChannelCardTab) {
        select(tab)
        withAnimation(revealClock) { cardOpen = true }
    }

    private func closeCard() {
        guideGrabsFocus = false
        tabFocusedAt = nil
        withAnimation(revealClock) { cardOpen = false }
    }

    private func exitCard() {
        guard cardOpen else { return }
        closeCard()
        #if os(tvOS)
        focus = .timeline
        #endif
    }

    private func toggleCard(_ tab: LiveChannelCardTab) {
        if cardOpen, cardTab == tab {
            closeCard()
            #if os(tvOS)
            focus = .timeline
            #endif
        } else if cardOpen {
            select(tab)
        } else {
            openCard(tab)
        }
    }

    private func selectOnNow(_ item: LiveChannelOnNowItem) {
        closeCard()
        #if os(tvOS)
        focus = .timeline
        #endif
        guard item.channelID != channelID else { return }
        onTuneChannel?(item.channelID)
    }

    private func toggleMenu(_ kind: LiveChannelTrackMenuKind) {
        #if os(tvOS)
        guard hasTVMenu(kind) else { return }
        #endif
        if openMenu == kind {
            closeMenu()
            return
        }
        #if !os(tvOS)
        menuReturnFocus = focus ?? kind.control
        #endif
        subtitleScreen = .tracks
        playbackScreen = .options
        audioScreen = .options
        openMenu = kind
        #if os(tvOS)
        let target = PlayerOptionsPanel.preferredFocus(
            for: kind.category, subtitleScreen: .tracks, model: trackOptions, additionalPlaybackRows: multiviewRows
        )
        DispatchQueue.main.async { panelFocus = target }
        #else
        let row = LiveChannelTrackPanel.selectedRow(kind: kind, model: tracks)
        DispatchQueue.main.async { focus = .trackRow(row) }
        #endif
    }

    private func closeMenu() {
        #if os(tvOS)
        returningMenu = openMenu.flatMap { hasTVMenu($0) ? $0 : nil }
        let returnFocus = returningMenu?.control ?? .timeline
        #else
        let returnFocus = menuReturnFocus
        menuReturnFocus = nil
        #endif
        openMenu = nil
        subtitleScreen = .tracks
        playbackScreen = .options
        audioScreen = .options
        DispatchQueue.main.async { focus = returnFocus }
    }

    private func handleExit() {
        if scrubBehind != nil {
            resetScrub()
            return
        }
        if (openMenu == .subtitles && subtitleScreen != .tracks)
            || (openMenu == .playback && playbackScreen != .options)
            || (openMenu == .audio && audioScreen != .options) {
            panelBackRequest &+= 1
        } else if openMenu != nil {
            closeMenu()
        } else if cardOpen {
            closeCard()
            focus = .timeline
        } else {
            onClose()
        }
    }
}

#if os(iOS)
// MARK: - Touch layout

extension LiveChannelOverlay {
    private var touchChromeHidden: Bool { touchTimelineOnly || (!tabletop && scrubBehind != nil) }

    static let touchTopBarInset: CGFloat = 0
    static let touchPresentationLeadingInset: CGFloat = horizontalMargin + 44 + 12

    var isCompactWidth: Bool { availableSize.width > 0 && availableSize.width < 520 }

    var touchMetrics: PlayerCardMetrics {
        .liveTouch(forWidth: availableSize.width, height: availableSize.height)
    }

    var touchGuideHeight: CGFloat {
        let chrome: CGFloat = 44 + Self.touchTopBarInset + 12 // top bar
            + 48 + Self.stackSpacing + Self.bottomMargin // tab row
        return min(max(availableSize.height - chrome - 16, 160), 520).rounded()
    }

    var touchLayout: some View {
        ZStack(alignment: .top) {
            if !hasTouchGestureSurface {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture(perform: backgroundTapped)
            }
            if !tabletop { touchScrim }
            ZStack(alignment: .top) {
                Color.clear
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        layerBottom = frame.maxY
                        availableSize = frame.size
                    }
                    .allowsHitTesting(false)
                VStack(spacing: 0) {
                    topBar
                        .playerCameraSafeRow()
                        .playerTouchChromeHidden(touchChromeHidden)
                    if tabletop && !cardOpen && openMenu == nil && !touchChromeHidden {
                        centerTransport
                            .tabletopLevels(enabled: tabletopLevelsEnabled)
                            .allowsHitTesting(!mobileOptionsBusy)
                            .padding(.horizontal, Self.horizontalMargin)
                            .reportSubtitleControlsFrame(in: tracks.subtitles.controlsLayout, region: .centerTransport)
                            .padding(.top, 8)
                    } else {
                        Spacer(minLength: 0)
                    }
                    touchBottomCluster
                }
                .tabletopTransportLayout(enabled: tabletop && !cardOpen && !touchChromeHidden,
                                         scrubbing: scrubBehind != nil, dismiss: backgroundTapped)
                menuLayer
            }
            .modifier(PlayerTouchChromePadding(clearsCameraByRow: true))
            if !tabletop, !cardOpen, openMenu == nil {
                centerTransport
                    .reportSubtitleControlsFrame(
                        in: tracks.subtitles.controlsLayout, region: .centerTransport, isVisible: !touchChromeHidden
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .playerTouchChromeHidden(touchChromeHidden)
                    .transition(.opacity)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { touchViewportSize = $0 }
        .environment(\.playerCardMetrics, touchMetrics)
        .onChange(of: touchBackgroundTapRevision) { _, _ in backgroundTapped() }
    }

    private func inlinePreviewLayout(expand: @escaping () -> Void) -> some View {
        ZStack {
            if !hasTouchGestureSurface {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: backgroundTapped)
            }
            if let previewStatus {
                Text(previewStatus)
                    .font(.subheadline)
            } else {
                centerTransport
                    .reportSubtitleControlsFrame(
                        in: tracks.subtitles.controlsLayout, region: .centerTransport, isVisible: true
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    Text(program?.title ?? title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    touchGoLiveBadge
                    touchBadge(
                        "Full Screen", systemImage: "arrow.up.left.and.arrow.down.right",
                        action: expand
                    )
                    .accessibilityIdentifier("live-channel-fullscreen")
                }
                .reportSubtitleControlsFrame(
                    in: tracks.subtitles.controlsLayout, region: .title, isVisible: true
                )
            }
            .padding(12)
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { touchViewportSize = $0 }
        .onChange(of: touchBackgroundTapRevision) { _, _ in backgroundTapped() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live-channel-preview-controls")
    }

    private var touchScrim: some View {
        LinearGradient(
            colors: [
                .black.opacity(touchTimelineOnly ? 0 : 0.65),
                .black.opacity(touchTimelineOnly ? 0 : 0.35),
                .black.opacity(touchTimelineOnly ? 0.45 : (cardOpen ? 0.9 : 0.82))
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func backgroundTapped() {
        if openMenu != nil {
            closeMenu()
        } else if cardOpen {
            closeCard()
        } else {
            onDismissControls()
        }
    }

    // MARK: Centre

    private var centerTransport: some View {
        HStack(spacing: tabletop ? 8 : compactTransport ? 20 : PlayerTouchLayout.transportSpacing(in: touchViewportSize)) {
            touchStepButton(forward: false)

            playPauseButton

            touchStepButton(forward: true)
        }
        .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
    }

    private func touchStepButton(forward: Bool) -> some View {
        Button {
            if input.isArchive {
                let intervals = archiveSkipIntervals()
                onSeekBy(forward ? intervals.forward.seconds : -intervals.backward.seconds)
            } else if forward { onNext() } else { onPrevious() }
        } label: {
            Group {
                if input.isArchive {
                    if forward { Label("Jump forward", systemImage: "goforward") }
                    else { Label("Jump back", systemImage: "gobackward") }
                } else {
                    if forward { Label("Next Channel", systemImage: "forward.end.fill") }
                    else { Label("Previous Channel", systemImage: "backward.end.fill") }
                }
            }
            .labelStyle(.iconOnly)
            .font(.system(size: compactTransport ? 24 : 34))
        }
        .disabled(input.isArchive && seekWindowSeconds == nil)
        .playerTransportButton(diameter: compactTransport ? 44 : PlayerTouchLayout.skipDiameter, tiled: tabletop)
        .accessibilityIdentifier(forward ? "live-channel-next" : "live-channel-previous")
    }

    private var compactTransport: Bool {
        onExpandPreview != nil || PlayerTouchLayout.usesCompactTransport(in: touchViewportSize)
    }

    private var playPauseDiameter: CGFloat {
        guard onExpandPreview != nil else { return compactTransport ? 44 : PlayerTouchLayout.playDiameter }
        return min(64, max(44, touchViewportSize.height - 2 * (44 + 12)))
    }

    private var playPauseButton: some View {
        Button(action: onPlayPause) {
            Group {
                if isBusy {
                    ProgressView()
                        .controlSize(.large)
                        .tint(Color.primary)
                        .accessibilityLabel(Text(phase.activityLabel))
                } else if phase == .paused {
                    Label("Play", systemImage: "play.fill")
                } else {
                    Label("Pause", systemImage: "pause.fill")
                }
            }
            .labelStyle(.iconOnly)
            .font(.system(size: onExpandPreview != nil ? playPauseDiameter / 2 : (compactTransport ? 24 : 44)))
        }
        .playerTransportButton(diameter: playPauseDiameter, tiled: tabletop)
        .disabled(isBusy || !(canPause || phase == .paused))
        .opacity(isBusy || canPause || phase == .paused ? 1 : 0.45)
        .accessibilityIdentifier("live-channel-play-pause")
    }

    private var isBusy: Bool {
        switch phase {
        case .loading, .buffering, .seeking, .reconnecting: true
        default: false
        }
    }

    // MARK: Bottom

    private var touchBottomCluster: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !cardOpen {
                Group {
                    if tabletop {
                        EmptyView()
                    } else if isTouchPortrait {
                        VStack(alignment: .leading, spacing: touchViewportSize.height < 600 ? 0 : 8) {
                            HStack(alignment: .center, spacing: 12) {
                                touchTitleBlock
                                touchGoLiveBadge
                                libraryButton
                            }
                            touchTrackBadges
                                .reportSubtitleControlsFrame(
                                    in: tracks.subtitles.controlsLayout, region: .trackControls,
                                    isVisible: !touchChromeHidden
                                )
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    } else {
                        HStack(alignment: .bottom, spacing: 16) {
                            touchTitleBlock
                            touchBadges
                                .layoutPriority(1)
                        }
                    }
                }
                .playerCameraSafeRow()
                .playerTouchChromeHidden(touchChromeHidden)
                .transition(.opacity)
                timeline
                    .playerTimelineTile(tabletop: tabletop, scrubbing: scrubBehind != nil)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("live-channel-timeline")
                    .reportSubtitleControlsFrame(in: tracks.subtitles.controlsLayout, region: .timeline)
                    .playerCameraSafeTimeline()
                    .transition(.opacity)
            }
            HStack(spacing: 12) {
                touchTabRow
                if let onCollapsePreview {
                    Spacer(minLength: 0)
                    touchBadge(
                        "Exit Full Screen", systemImage: "arrow.down.right.and.arrow.up.left",
                        action: onCollapsePreview
                    )
                    .accessibilityIdentifier("live-channel-exit-fullscreen")
                }
            }
            .playerCameraSafeRow()
            .playerTouchChromeHidden(touchChromeHidden)
            if cardOpen {
                card
                    .reportSubtitleControlsFrame(in: tracks.subtitles.controlsLayout, region: .card)
                    .playerCameraSafeRow()
                    .padding(.top, PlayerTouchLayout.cardSpacing)
                    .transition(.scale(scale: 0.94, anchor: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, Self.horizontalMargin)
        .padding(.bottom, Self.bottomMargin)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var touchTitleBlock: some View {
        let compact = PlayerTouchLayout.usesCompactTitle(in: touchViewportSize)
        return VStack(alignment: .leading, spacing: 4) {
            if program != nil, !compact {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                        .accessibilityIdentifier("live-channel-name")
                    positionBadge
                }
            }
            HStack(spacing: 8) {
                Text(program?.title ?? title)
                    .font(compact ? .headline : .title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityIdentifier("live-channel-program-title")
                if program == nil || compact {
                    positionBadge
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live-channel-title-block")
        .reportSubtitleControlsFrame(
            in: tracks.subtitles.controlsLayout, region: .title,
            isVisible: !cardOpen && !touchChromeHidden
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(openMenu == nil ? 1 : 0)
        .animation(.easeInOut(duration: 0.28), value: openMenu == nil)
    }

    @ViewBuilder private var positionBadge: some View {
        if input.isArchive {
            LiveChannelStatusPill(status: status, isLive: false, compact: true)
        } else {
            touchPositionBadge
        }
    }

    private var touchPositionBadge: some View {
        let playing = LiveChannelPlaybackPhase.playing
        let scheduled = plozzChannelID != nil
        let showsPosition = phase == .playing || (phase == .paused && !isAtLiveEdge)
        return ZStack(alignment: .leading) {
            ForEach([true, false], id: \.self) { atLiveEdge in
                LiveChannelStatusPill(
                    status: playing.statusLabel(isAtLiveEdge: atLiveEdge, isScheduledChannel: scheduled),
                    isLive: false, compact: true
                )
                .hidden()
            }
            LiveChannelStatusPill(
                status: playing.statusLabel(isAtLiveEdge: isAtLiveEdge, isScheduledChannel: scheduled),
                isLive: isAtLiveEdge, compact: true
            )
            .accessibilityIdentifier("live-channel-position")
            .playerTouchChromeHidden(!showsPosition)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var touchBadges: some View {
        HStack(spacing: 8) {
            touchGoLiveBadge
            touchTrackBadges
        }
        .reportSubtitleControlsFrame(
            in: tracks.subtitles.controlsLayout, region: .trackControls, isVisible: !touchChromeHidden
        )
    }

    @ViewBuilder
    private var touchGoLiveBadge: some View {
        if canGoLive {
            Button(action: onGoLive) {
                Label {
                    Text(LibraryChannelPlaybackCopy.returnToCurrentTitle(isScheduledChannel: plozzChannelID != nil))
                } icon: {
                    Image(systemName: "forward.end.fill")
                }
                .labelStyle(.titleAndIcon)
            }
            .playerTouchTab(selected: false)
            .accessibilityIdentifier("live-channel-go-live")
            .reportSubtitleControlsFrame(
                in: tracks.subtitles.controlsLayout, region: .trackControls, isVisible: !touchChromeHidden
            )
        }
    }

    private var touchTrackBadges: some View {
        PlayerMoreMenuButton(
            model: trackOptions, availability: mobileMenuAvailability, presentation: mobileMenu,
            layout: .init(size: touchViewportSize),
            accessibilityIdentifier: "live-channel-playback-options", actions: mobileMenuActions
        )
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top in
            badgesTop = top
        }
    }

    private var mobileMenuAvailability: PlayerMoreMenuAvailability {
        .init(video: showsZoom, videoModel: tracks.videoZoom, multiview: onMultiview != nil)
    }

    private var mobileMenuActions: PlayerMoreMenuActions {
        let generation = mobileMenu.generation
        var actions = PlayerMoreMenuActions()
        actions.isCurrent = {
            mobileMenu.generation == generation && tracks.matchesSource(channelID: channelID, input: input)
        }
        actions.selectAudio = { id in
            guard let track = tracks.audioTracks.first(where: { $0.id == id }) else {
                PlozzLog.playback.debug("Ignoring obsolete live audio menu selection.")
                return
            }
            tracks.selectAudio(track)
            onControlActivity()
        }
        actions.selectSubtitle = { id in
            if id == PlayerTrackOption.offID {
                tracks.selectSubtitle(nil)
            } else if let track = tracks.subtitleTracks.first(where: { $0.id == id }) {
                tracks.selectSubtitle(track)
            } else {
                PlozzLog.playback.debug("Ignoring obsolete live subtitle menu selection.")
                return
            }
            onControlActivity()
        }
        actions.setDialogueEnhancement = { enabled in
            tracks.engine.setDialogEnhanceEnabled(enabled)
            trackOptions.dialogEnhanceEnabled = enabled
            onControlActivity()
        }
        actions.setVolumeBoost = { boost, replacingSpatialAudio in
            trackActions.setVolumeBoost(boost, replacingSpatialAudio)
            onControlActivity()
        }
        return actions
    }

    private func presentMobileDestination() {
        guard let destination = mobileMenu.takeDestination() else { return }
        guard scenePhase == .active, tracks.matchesSource(channelID: channelID, input: input) else {
            mobileMenu.reset()
            return
        }
        switch destination {
        case .zoom: mobileSheet = .zoom
        case .subtitleAdvanced: mobileSheet = .subtitles
        case .audioSync: mobileSheet = .audioSync
        case .multiview:
            if let onMultiview { onMultiview() }
            else { PlozzLog.playback.debug("Ignoring unavailable live multiview menu selection.") }
        case .subtitleSearch, .speed, .quality, .versions, .discMenu, .discVideos, .playVideo, .discRegion, .cinemaRequest:
            PlozzLog.playback.error("Live menu requested an unavailable destination.")
        }
    }

    private func touchBadge(
        _ title: LocalizedStringResource, systemImage: String,
        selected: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label { Text(title) } icon: { Image(systemName: systemImage) }
                .labelStyle(.iconOnly)
                .font(.title3)
        }
        .buttonStyle(PlayerGlassCircleButtonStyle(diameter: 44))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var touchTabRow: some View {
        ViewThatFits(in: .horizontal) {
            touchTabs
            ScrollView(.horizontal) { touchTabs }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
        }
    }

    private var touchTabs: some View {
        HStack(spacing: 8) {
            ForEach(availableTabs, id: \.self) { tab in
                Button { toggleCard(tab) } label: { Text(tab.title) }
                    .playerTouchTab(selected: cardOpen && cardTab == tab)
                    .contentShape(Capsule(style: .continuous))
                    .disabled(openMenu != nil)
                    .accessibilityIdentifier(tab.identifier)
                    .accessibilityAddTraits(cardOpen && cardTab == tab ? .isSelected : [])
                    .reportSubtitleControlsFrame(in: tracks.subtitles.controlsLayout, region: .tab(tab.identifier))
            }
        }
    }
}

/// The frame-positioned player does not inherit the window's safe area. Measuring its own frame to
/// set padding can create a layout loop.
struct WindowSafeAreaPadding: ViewModifier {
    @Environment(\.playerTabletopControls) private var tabletop
    var isEnabled = true
    var minimumInset: CGFloat = 0
    var minimumHorizontalInset: CGFloat = 0
    var balancesLandscapeMargins = false
    var clearsCameraByRow = false
    var centeredControlHeight: CGFloat?

    @Environment(\.playerWaitsForWindowInsets) private var waitsForInsets
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var window = WindowSafeArea()

    func body(content: Content) -> some View {
        let insets = isEnabled ? window.insets(forCenteredControlHeight: centeredControlHeight) : .zero
        let minimum = isEnabled ? (tabletop ? min(10, minimumInset) : minimumInset) : 0
        let horizontal = isEnabled ? (tabletop ? min(10, minimumHorizontalInset) : minimumHorizontalInset) : 0
        let rtl = layoutDirection == .rightToLeft
        let balance = isEnabled && balancesLandscapeMargins && window.size.width > window.size.height
        let corners = balance && clearsCameraByRow ? window.cameraCorners : []
        let common = corners.isEmpty ? max(insets.left, insets.right) : min(insets.left, insets.right)
        let leading = balance ? common : (rtl ? insets.right : insets.left)
        let trailing = balance ? common : (rtl ? insets.left : insets.right)
        let bottomMargin = max(minimum, insets.bottom)
        let trailingMargin = max(horizontal, trailing)
        let cornerMargin = max(bottomMargin, trailingMargin, rtl ? insets.left : insets.right)
        content
            .opacity(waitsForInsets && isEnabled && clearsCameraByRow && window.size == .zero ? 0 : 1)
            .environment(\.playerCameraCorners, corners)
            .environment(\.playerCornerPadding, EdgeInsets(
                top: 0, leading: max(0, bottomMargin - max(horizontal, leading)),
                bottom: cornerMargin - bottomMargin, trailing: cornerMargin - trailingMargin
            ))
            .padding(EdgeInsets(
                top: tabletop ? minimum : max(minimum, insets.top), leading: max(horizontal, leading),
                bottom: bottomMargin, trailing: trailingMargin
            ))
            .ignoresSafeArea()
            .background(WindowSafeAreaReader { window = $0 }.frame(width: 0, height: 0).allowsHitTesting(false))
    }
}

struct WindowSafeArea: Equatable {
    var insets: UIEdgeInsets = .zero
    var size: CGSize = .zero
    var cameraCorners: [CGRect] = []

    func insets(forCenteredControlHeight height: CGFloat?) -> UIEdgeInsets {
        guard let height, !cameraCorners.isEmpty else { return insets }
        let midY = (size.height + insets.top - insets.bottom) / 2
        let band = CGRect(x: 0, y: midY - height / 2, width: size.width, height: height)
        guard !cameraCorners.contains(where: { $0.intersects(band) }) else { return insets }
        var result = insets
        result.left = min(insets.left, insets.right)
        result.right = result.left
        return result
    }
}

private struct WindowSafeAreaReader: UIViewRepresentable {
    let onChange: (WindowSafeArea) -> Void

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    final class ReaderView: UIView {
        var onChange: ((WindowSafeArea) -> Void)?
        private var reported: WindowSafeArea?
        private var sceneObservation: NSKeyValueObservation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            sceneObservation = window?.windowScene?.observe(\.effectiveGeometry, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.report() }
            }
            report()
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

        private func report() {
            guard let window else { return }
            let insets = window.safeAreaInsets
            let bounds = window.bounds
            var value = WindowSafeArea(insets: insets, size: bounds.size)
            #if canImport(SwiftUI, _version: 8.0.85)
            if #available(iOS 27.1, *), insets.left != insets.right {
                let occlusions = window.reservedRegions(kind: .occlusion).map(\.frame)
                value.cameraCorners = occlusions.filter { rect in
                    (rect.minY <= bounds.minY || rect.maxY >= bounds.maxY) && rect.height < bounds.height
                        && (insets.left > insets.right ? rect.minX <= bounds.minX : rect.maxX >= bounds.maxX)
                }
                let bar = window.traitCollection.verticalBarEdge
                let rtl = window.effectiveUserInterfaceLayoutDirection == .rightToLeft
                if occlusions.isEmpty, bar != .unspecified,
                   (insets.left > insets.right) == ((bar == .leading) != rtl) {
                    value.insets.left = min(insets.left, insets.right)
                    value.insets.right = value.insets.left
                }
            }
            #endif
            guard value != reported else { return }
            reported = value
            DispatchQueue.main.async { [weak self] in self?.onChange?(value) }
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }
    }
}
#endif

// MARK: - Programme artwork

struct LiveChannelProgramArtwork: View {
    let artworkURL: URL?
    let channelName: String // l10n:content — provider-supplied channel name
    let logoURL: URL?
    let plozzChannelID: String?
    var plozzChannelMood: LibraryChannelArtworkMood? = nil
    let size: CGSize
    var cornerRadius: CGFloat = 12

    var body: some View {
        ZStack {
            if let artworkURL {
                Color.white.opacity(0.08)
                FallbackAsyncImage(references: [.remote(artworkURL)]) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    logo
                }
            } else {
                logo
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }

    private var logo: some View {
        ChannelLogoArtwork(
            name: channelName, logoURL: logoURL, size: size,
            cornerRadius: cornerRadius, plozzChannelID: plozzChannelID, plozzChannelMood: plozzChannelMood
        )
    }
}

// MARK: - Info

private struct LiveChannelInfoCard: View {
    let title: String // l10n:content — provider-supplied channel name
    let logoURL: URL?
    let plozzChannelID: String?
    var plozzChannelMood: LibraryChannelArtworkMood? = nil
    let program: LiveChannelProgramInfo?
    var compact = false
    let diagnosticsEnabled: Bool
    let toggleDiagnostics: () -> Void
    @FocusState.Binding var focus: LiveChannelControl?

    @Environment(\.playerCardMetrics) private var metrics
    @Environment(\.playerControlForeground) private var foreground

    private var artHeight: CGFloat {
        (compact ? metrics.contentHeight * 0.8 : metrics.contentHeight).rounded()
    }

    var body: some View {
        HStack(alignment: .top, spacing: metrics.columnSpacing) {
            if metrics.showsThumbnail {
                LiveChannelProgramArtwork(
                    artworkURL: program?.artworkURL, channelName: title, logoURL: logoURL,
                    plozzChannelID: plozzChannelID,
                    plozzChannelMood: plozzChannelMood,
                    size: CGSize(width: (artHeight * 16 / 9).rounded(), height: artHeight),
                    cornerRadius: PlozzTheme.Metrics.mediumMediaCornerRadius
                )
            }
            VStack(alignment: .leading, spacing: compact ? 4 : 8) {
                Text(program?.title ?? title)
                    .font(metrics.titleFont)
                    .lineLimit(compact ? 2 : 1)
                if let subtitle = program?.subtitle {
                    Text(subtitle)
                        .font(metrics.captionFont)
                        .foregroundStyle(foreground.opacity(0.75))
                        .lineLimit(1)
                }
                if let program {
                    LiveChannelProgramTiming(program: program)
                        .font(metrics.captionFont)
                        .foregroundStyle(foreground.opacity(0.6))
                        .lineLimit(compact ? 2 : 1)
                    if !compact, let description = program.description {
                        Text(description)
                            .font(metrics.bodyFont)
                            .foregroundStyle(foreground.opacity(0.85))
                            .lineLimit(metrics.overviewLineLimit)
                    }
                } else {
                    Text("No guide information for this channel.")
                        .font(metrics.bodyFont)
                        .foregroundStyle(foreground.opacity(0.6))
                }
            }
            .foregroundStyle(foreground)
            .frame(maxWidth: metrics.textColumnMaxWidth, maxHeight: .infinity, alignment: .topLeading)
            Spacer(minLength: 0)
        }
        .padding(metrics.contentPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottom) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                playbackInfoButton
            }
            .padding(metrics.contentPadding)
            .plozzFocusSection()
        }
        .modifier(PanelGlassBackground(cornerRadius: metrics.panelCornerRadius, mediaGlass: true))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live-channel-info-panel")
    }
}

extension LiveChannelInfoCard {
    fileprivate var playbackInfoButton: some View {
        let isFocused = focus == .playbackInfo
        return Button(action: toggleDiagnostics) {
            HStack(spacing: 8) {
                Image(systemName: "cpu")
                if isFocused {
                    Text("Playback Info").fixedSize().transition(.identity)
                }
            }
            .font(metrics.actionFont)
            .lineLimit(1)
            .animation(.easeOut(duration: 0.2), value: isFocused)
        }
        #if os(iOS)
        .playerTouchPanelAction()
        .accessibilityAddTraits(diagnosticsEnabled ? .isSelected : [])
        #else
        .buttonStyle(InfoActionButtonStyle(
            focused: isFocused,
            prominent: diagnosticsEnabled,
            hPadding: metrics.actionHPadding,
            vPadding: metrics.actionVPadding
        ))
        #endif
        .accessibilityLabel("Playback Info")
        .focused($focus, equals: .playbackInfo)
        .accessibilityIdentifier("live-channel-playback-info")
    }
}

private struct LiveChannelProgramTiming: View {
    let program: LiveChannelProgramInfo

    @Environment(\.locale) private var locale

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            text(now: context.date)
                .monospacedDigit()
        }
    }

    private func text(now: Date) -> Text {
        let clock = Date.FormatStyle.dateTime.hour().minute().locale(locale)
        let units = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes], width: .abbreviated)
            .locale(locale)
        let remaining = program.end.timeIntervalSince(now)
        let span = Text(verbatim: "\(program.start.formatted(clock)) – \(program.end.formatted(clock)) · "
            + Duration.seconds(program.duration).formatted(units))
        guard now >= program.start, remaining > 60 else { return span }
        return span + Text(verbatim: " · ") + Text(
            "\(Duration.seconds(remaining).formatted(units)) left",
            comment: "Time remaining in the live programme. The argument is a duration such as '32 min'."
        )
    }
}

// MARK: - Timeline

private struct GuideArchiveTimeline: View {
    let model: LiveChannelPlayerModel
    @Binding var scrubRemaining: TimeInterval?
    let canSeek: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        let duration = model.archiveDuration
        let position = scrubRemaining.map { max(0, duration - $0) } ?? model.archiveDisplayTime
        let elapsed = PlayerControls.timeLabel(position)
        let total = duration > 0 ? PlayerControls.timeLabel(duration) : "--:--"
        HStack {
            Text(verbatim: elapsed)
                .accessibilityIdentifier("archive-elapsed")
            #if os(iOS)
            PlayerTouchScrubBar(
                currentSeconds: position, duration: duration,
                bufferedFraction: duration > 0 ? min(1, max(0, model.engine.bufferedPosition / duration)) : 0,
                onScrub: { scrubRemaining = max(0, duration - $0) },
                onScrubbingChanged: { active in
                    if !active, let remaining = scrubRemaining {
                        model.seek(to: duration - remaining)
                        scrubRemaining = nil
                    }
                }
            )
            .disabled(!canSeek)
            .accessibilityLabel("Playback position")
            .accessibilityValue(Text(verbatim: elapsed))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: model.seek(by: LiveChannelOverlay.seekStep)
                case .decrement: model.seek(by: -LiveChannelOverlay.seekStep)
                @unknown default: break
                }
            }
            #else
            ProgressView(value: duration > 0 ? min(1, max(0, position / duration)) : 0)
                .progressViewStyle(.linear)
                .tint(.white)
                .scaleEffect(x: 1, y: isFocused ? 2 : 1)
            #endif
            Text(verbatim: total)
                .accessibilityIdentifier("archive-duration")
        }
        .font(.subheadline.monospacedDigit())
        .foregroundStyle(.white)
        .frame(minHeight: 44)
    }
}

struct LiveChannelTimeline: View {
    let program: LiveChannelProgramInfo?
    let earlierPrograms: [LiveChannelProgramInfo]
    let seekWindowSeconds: TimeInterval?
    let behindLiveSeconds: TimeInterval
    let isAtLiveEdge: Bool
    let isPaused: Bool
    let holdsFocusedShape: Bool
    let followsRemotePan: Bool
    @Binding var scrubBehind: TimeInterval?
    var scrubThumbnail: CGImage?
    var showsScrubThumbnail = false
    var previewAvailableSize: CGSize = .zero
    var seekToBehindLive: ((TimeInterval) -> Void)?

    @Environment(\.locale) private var locale
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var currentLabelWidth: CGFloat = 0
    #if os(tvOS)
    @State private var viewport: LiveChannelTimelineLayout.Viewport?
    @State private var scrubClock: Date?
    #endif

    private var focused: Bool { isFocused || holdsFocusedShape }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            content(now: context.date)
        }
    }

    private func content(now: Date) -> some View {
        let behind = scrubBehind.map { min($0, seekWindowSeconds ?? $0) } ?? behindLiveSeconds
        #if os(iOS)
        let clockNow = now
        let viewport: LiveChannelTimelineLayout.Viewport? = nil
        let minimumViewportDuration: TimeInterval = 0
        #else
        let clockNow = scrubBehind == nil ? now : scrubClock ?? now
        let minimumViewportDuration: TimeInterval = 3 * 60
        #endif
        let onScreen = clockNow.addingTimeInterval(-behind)
        let layout = LiveChannelTimelineLayout(
            now: clockNow, program: program, earlierPrograms: earlierPrograms,
            seekWindowSeconds: seekWindowSeconds, behindLiveSeconds: behind, preserving: viewport,
            minimumViewportDuration: minimumViewportDuration
        )
        #if os(iOS)
        let samples = PlayerClockTimes.clockWidthSamples(locale: locale)
        return HStack(spacing: 4) {
            touchTime(
                clock(onScreen), samples: samples, alignment: .leading,
                label: "Current time", identifier: "live-timeline-current-time"
            )
            bar(layout)
                .frame(height: 44)
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Playback position")
                .accessibilityValue(Text(verbatim: clock(onScreen)))
                .accessibilityIdentifier("live-channel-timeline-scrubber")
                .modifier(LiveChannelTimelineDrag(
                    layout: layout, now: now, windowSeconds: seekWindowSeconds,
                    preview: $scrubBehind, seek: seekToBehindLive
                ))
            touchTime(
                program == nil ? "--:--" : clock(layout.end), samples: samples, alignment: .trailing,
                label: "Estimated end time", identifier: "live-timeline-end-time"
            )
        }
        #else
        return VStack(spacing: Self.rowSpacing) {
            bar(layout)
                .frame(height: Self.barRowHeight)
            labels(layout, onScreen: onScreen)
                .frame(height: Self.labelRowHeight)
        }
        .animation(followsRemotePan || reduceMotion ? nil : .easeOut(duration: 0.16), value: layout)
        .onChange(of: layout.viewport, initial: true) { _, next in viewport = next }
        .onChange(of: scrubBehind != nil) { _, previewing in
            scrubClock = previewing ? now : nil
        }
        .modifier(LiveChannelTimelineDrag(
            layout: layout, now: now, windowSeconds: seekWindowSeconds,
            preview: $scrubBehind, seek: seekToBehindLive
        ))
        #endif
    }

    #if os(iOS)
    private func touchTime(
        _ text: String, samples: [String], alignment: Alignment,
        label: LocalizedStringResource, identifier: String
    ) -> some View {
        ZStack {
            ForEach(samples, id: \.self) { Text(verbatim: $0).hidden() }
        }
        .overlay(alignment: alignment) {
            Text(verbatim: text)
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .font(.caption.monospacedDigit())
        .fixedSize()
        .frame(minWidth: 44, minHeight: 44, alignment: alignment)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(verbatim: text))
        .accessibilityIdentifier(identifier)
    }
    #endif

    #if os(tvOS)
    private static let rowSpacing: CGFloat = 8
    private static let barRowHeight: CGFloat = 44
    private static let labelRowHeight: CGFloat = 30
    private static let restingBarHeight: CGFloat = 12
    private static let restingKnobHeight: CGFloat = 12
    private static let scrubbingKnobWidth: CGFloat = 8
    private static let scrubbingKnobHeight: CGFloat = 40
    private static let pauseGlyphSize: CGFloat = 24
    private static let pauseGlyphOffset: CGFloat = 40
    private static let timeFont: Font = .callout.weight(.semibold)
    #else
    private static let rowSpacing: CGFloat = 2
    private static let barRowHeight: CGFloat = 18
    private static let labelRowHeight: CGFloat = 20
    private static let restingBarHeight: CGFloat = 8
    private static let pauseGlyphSize: CGFloat = 16
    private static let pauseGlyphOffset: CGFloat = 24
    private static let timeFont: Font = .caption.weight(.semibold)
    #endif

    private func bar(_ layout: LiveChannelTimelineLayout) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let knobX = width * CGFloat(layout.playing)
            let scrubbing = scrubBehind != nil
            let barHeight: CGFloat = focused || scrubbing ? 20 : Self.restingBarHeight
            #if os(tvOS)
            let fillStart = width * CGFloat(layout.seekableStart ?? 0)
            let knobWidth: CGFloat = scrubbing ? Self.scrubbingKnobWidth : focused ? 8 : 4
            let knobHeight: CGFloat = scrubbing ? Self.scrubbingKnobHeight
                : focused ? 32 : Self.restingKnobHeight
            #endif
            ZStack(alignment: .leading) {
                #if os(iOS)
                LiveChannelTouchTrack(
                    layout: layout, width: width, height: barHeight, focused: focused, scrubbing: scrubbing
                )
                #else
                ZStack(alignment: .leading) {
                    PlayerScrubTrackSurface(height: barHeight)
                    Rectangle()
                        .fill(Color.white.opacity(layout.seekableStart == nil ? 0.14 : 0.24))
                        .frame(width: max(0, width * CGFloat(layout.aired) - fillStart), height: barHeight)
                        .offset(x: fillStart)
                    if layout.seekableStart != nil {
                        Rectangle()
                            .fill(Color.white.opacity(scrubbing ? 0.9 : focused ? 0.62 : 0.32))
                            .frame(width: max(0, knobX - fillStart), height: barHeight)
                            .offset(x: fillStart)
                    }
                }
                .mask {
                    LiveChannelProgrammeTrack(
                        ranges: layout.maskRanges, height: barHeight, restingHeight: Self.restingBarHeight
                    )
                    .equatable()
                }
                if layout.showsOldestPoint {
                    Capsule()
                        .fill(.white)
                        .frame(width: 3, height: barHeight)
                        .offset(x: min(fillStart, max(0, width - 3)))
                        .shadow(radius: 1)
                        .accessibilityHidden(true)
                }
                #endif
                if scrubbing, showsScrubThumbnail {
                    LiveChannelScrubThumbnail(
                        image: scrubThumbnail, knobX: knobX, barWidth: width,
                        availableSize: previewAvailableSize
                    )
                        .transition(.opacity)
                }
                #if os(tvOS)
                RoundedRectangle(cornerRadius: focused || scrubbing ? knobWidth / 2 : 0, style: .continuous)
                    .fill(Color.white)
                    .frame(width: knobWidth, height: knobHeight)
                    .offset(x: knobX - knobWidth / 2)
                    .shadow(radius: 4)
                #endif
            }
            .frame(maxHeight: .infinity, alignment: .center)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: focused)
        }
    }

    private func labels(_ layout: LiveChannelTimelineLayout, onScreen: Date) -> some View {
        let playing = layout.playing
        let start = program == nil && seekWindowSeconds == nil ? nil : clock(layout.start)
        let end = program.map { _ in clock(layout.end) }
        let startWidth = start.map(PlayerControls.measuredTimeWidth) ?? 0
        let endWidth = end.map(PlayerControls.measuredTimeWidth) ?? 0
        return GeometryReader { geometry in
            let width = geometry.size.width
            let midY = geometry.size.height / 2
            let half = currentLabelWidth / 2
            let trailingReach = half + (isPaused ? Self.pauseGlyphOffset + Self.pauseGlyphSize * 0.6 : 0)
            let centerX = min(max(width * CGFloat(playing), half), max(half, width - trailingReach))
            let gap: CGFloat = 16
            let startHidden = centerX - half - gap <= startWidth
            let endHidden = centerX + trailingReach + gap >= width - endWidth

            if let start {
                timeText(start, opacity: 0.7)
                    .opacity(startHidden ? 0 : 1)
                    .frame(width: width, alignment: .leading)
                    .position(x: width / 2, y: midY)
            }
            if let end {
                timeText(end, opacity: 0.7)
                    .opacity(endHidden ? 0 : 1)
                    .frame(width: width, alignment: .trailing)
                    .position(x: width / 2, y: midY)
            }
            timeText(clock(onScreen), opacity: 1)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { currentLabelWidth = $0 }
                .overlay(alignment: .trailing) {
                    if isPaused {
                        Image(systemName: "pause.circle.fill")
                            .font(.system(size: Self.pauseGlyphSize))
                            .foregroundStyle(.white)
                            .offset(x: Self.pauseGlyphOffset)
                    }
                }
                .position(x: centerX, y: midY)
        }
    }

    private func clock(_ date: Date) -> String { // l10n:content — locale-formatted time
        date.formatted(.dateTime.hour().minute().locale(locale))
    }

    private func timeText(_ text: String, opacity: Double) -> some View {
        Text(verbatim: text)
            .monospacedDigit()
            .font(Self.timeFont)
            .foregroundStyle(.white.opacity(opacity))
            .fixedSize()
            .shadow(radius: 3)
    }
}

#if os(iOS)
struct LiveChannelTouchTrack: View {
    let layout: LiveChannelTimelineLayout
    let width: CGFloat
    let height: CGFloat
    let focused: Bool
    let scrubbing: Bool
    var body: some View {
        let fillStart = width * CGFloat(layout.seekableStart ?? 0)
        ZStack(alignment: .leading) {
            PlayerScrubTrackSurface(height: height)
            Rectangle()
                .fill(Color.white.opacity(layout.seekableStart == nil ? 0.14 : 0.24))
                .frame(width: max(0, width * CGFloat(layout.aired) - fillStart), height: height)
                .offset(x: fillStart)
            if layout.seekableStart != nil {
                Rectangle()
                    .fill(Color.white.opacity(scrubbing ? 0.9 : focused ? 0.62 : 0.32))
                    .frame(width: max(0, width * CGFloat(layout.playing) - fillStart), height: height)
                    .offset(x: fillStart)
            }
        }
        .mask {
            LiveChannelProgrammeTrack(ranges: layout.maskRanges, height: height, minimumSectionWidth: 20)
                .equatable()
        }
        .frame(width: width, height: height)
    }
}
#endif

private struct LiveChannelScrubThumbnail: View {
    let image: CGImage?
    let knobX: CGFloat
    let barWidth: CGFloat
    var availableSize: CGSize = .zero
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    #if os(tvOS)
    private static let width: CGFloat = 483
    private static let border: CGFloat = 12
    private static let corner: CGFloat = 18
    private static let lift: CGFloat = 34
    #else
    private static let width: CGFloat = 200
    private static let touchWidth: CGFloat = 180
    private static let border: CGFloat = 6
    private static let corner: CGFloat = 10
    private static let lift: CGFloat = 22
    #endif

    var body: some View {
        #if os(iOS)
        let size = PlayerTouchLayout.scrubPreviewSize(availableSize: availableSize, maximumWidth: Self.touchWidth)
        PlayerTouchScrubPreview(image: image, availableSize: availableSize, maximumWidth: Self.touchWidth)
            .position(
                x: min(max(knobX, size.width / 2), max(size.width / 2, barWidth - size.width / 2)),
                y: -(Self.lift + size.height / 2)
            )
        #else
        let aspect = image.map { $0.height > 0 ? CGFloat($0.width) / CGFloat($0.height) : 16.0 / 9.0 } ?? 16.0 / 9.0
        let height = Self.width / aspect
        let visualWidth = Self.width + 2 * Self.border
        let half = visualWidth / 2
        let x = min(max(knobX, half), max(half, barWidth - half))
        let content = ZStack {
            Rectangle().fill(.black.opacity(0.55))
            if let image {
                Image(decorative: image, scale: 1, orientation: .up)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fill)
            }
        }
        .frame(width: Self.width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
        Group {
            if #available(iOS 26.0, tvOS 26.0, *), !reduceTransparency {
                content
                    .padding(Self.border)
                    .background {
                        PlayerNativeGlassSurface(RoundedRectangle(
                            cornerRadius: Self.corner + Self.border, style: .continuous
                        ))
                    }
            } else {
                content.overlay(
                    RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                        .stroke(.white.opacity(0.85), lineWidth: Self.border)
                )
            }
        }
        .position(x: x, y: -(Self.lift + height / 2))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        #endif
    }
}

private struct LiveChannelTimelineDrag: ViewModifier {
    let layout: LiveChannelTimelineLayout
    let now: Date
    let windowSeconds: TimeInterval?
    @Binding var preview: TimeInterval?
    let seek: ((TimeInterval) -> Void)?
    @GestureState private var isDragging = false

    func body(content: Content) -> some View {
        #if os(iOS)
        if let seek {
            content.overlay {
                GeometryReader { geometry in
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .updating($isDragging) { _, active, _ in active = true }
                            .onChanged { value in
                                preview = behind(at: value.location.x, width: geometry.size.width)
                            }
                            .onEnded { value in
                                let landing = behind(at: value.location.x, width: geometry.size.width)
                                preview = nil
                                guard let landing else { return }
                                seek(landing)
                                TouchFeedback.shared.emit(.selection)
                            })
                }
            }
            .onChange(of: isDragging) { _, active in
                if !active { preview = nil }
            }
        } else {
            content
        }
        #else
        content
        #endif
    }

    private func behind(at x: CGFloat, width: CGFloat) -> TimeInterval? {
        guard width > 0 else { return nil }
        let fraction = min(max(x / width, 0), 1)
        let span = layout.end.timeIntervalSince(layout.start)
        let target = layout.start.addingTimeInterval(span * Double(fraction))
        let behind = max(0, now.timeIntervalSince(target))
        return windowSeconds.map { min(behind, $0) } ?? behind
    }
}

private struct LiveChannelProgrammeTrack: View, Equatable {
    let ranges: [Range<Double>]
    let height: CGFloat
    var minimumSectionWidth: CGFloat = 0
    var restingHeight: CGFloat? = nil

    var body: some View {
        Canvas { context, size in
            let mask = SkipMarkerTrackLayout.maskPath(
                ranges: ranges, size: size, minimumSectionWidth: minimumSectionWidth,
                restingHeight: restingHeight
            )
            context.fill(mask, with: .color(.white))
        }
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct LiveChannelTimelineButtonStyle: ButtonStyle {
    let focusChanged: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        FocusReporting(focusChanged: focusChanged) { configuration.label.contentShape(Rectangle()) }
    }
}

private struct FocusReporting<Content: View>: View {
    let focusChanged: (Bool) -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        content().onChange(of: isFocused, initial: true) { _, focused in focusChanged(focused) }
    }
}

private struct LiveChannelStatusPill: View {
    let status: LocalizedStringResource
    let isLive: Bool
    var compact = false

    var body: some View {
        Text(status)
            .font(.caption2.weight(.heavy))
            .tracking(0.6)
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 6 : 10)
            .padding(.vertical, compact ? 2 : 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isLive ? Color(uiColor: .systemRed) : Color.gray.opacity(0.75))
            )
            .animation(.easeInOut(duration: 0.2), value: isLive)
    }
}

// MARK: - Track menus

enum LiveChannelTrackMenuKind: Hashable {
    case audio, subtitles, playback

    var title: LocalizedStringResource {
        switch self {
        case .playback: "Playback"
        case .audio:
            LocalizedStringResource(
                "player.category.audio", defaultValue: "Audio",
                comment: "Tab in the in-player options panel listing audio tracks."
            )
        case .subtitles:
            LocalizedStringResource(
                "player.category.subtitles", defaultValue: "Subtitles",
                comment: "Tab in the in-player options panel listing subtitle tracks."
            )
        }
    }

    var icon: String {
        switch self {
        case .playback: "slider.horizontal.3"
        case .audio: "waveform"
        case .subtitles: "captions.bubble"
        }
    }

    var control: LiveChannelControl {
        switch self {
        case .playback: .playback
        case .audio: .audio
        case .subtitles: .subtitles
        }
    }

    var category: PlayerControls.Category {
        switch self {
        case .playback: .playback
        case .audio: .audio
        case .subtitles: .subtitles
        }
    }
}

private struct LiveChannelTrackPanel: View {
    let kind: LiveChannelTrackMenuKind
    let model: LiveChannelPlayerModel
    @FocusState.Binding var focus: LiveChannelControl?
    let onSelect: () -> Void

    @Environment(\.themePalette) private var palette

    private struct Row: Identifiable {
        let id: Int
        let title: Text
        let isSelected: Bool
        let select: () -> Void
    }

    static func selectedRow(kind: LiveChannelTrackMenuKind, model: LiveChannelPlayerModel) -> Int {
        switch kind {
        case .playback: model.videoZoom.settings.mode.rawValue
        case .audio:
            model.audioTracks.firstIndex { $0.id == model.selectedAudioID } ?? 0
        case .subtitles:
            model.subtitleTracks.firstIndex { $0.id == model.selectedSubtitleID }.map { $0 + 1 } ?? 0
        }
    }

    private var rows: [Row] {
        switch kind {
        case .playback:
            return model.videoZoom.availableModes.map { mode in
                Row(id: mode.rawValue, title: Text(mode.menuTitle), isSelected: model.videoZoom.settings.mode == mode) {
                    model.videoZoom.settings.mode = mode
                }
            }
        case .audio:
            guard !model.audioTracks.isEmpty else {
                return [Row(
                    id: 0,
                    title: Text("Default audio", comment: "Audio menu row shown when the live stream has one unnamed audio track."),
                    isSelected: true
                ) {}]
            }
            return model.audioTracks.enumerated().map { index, track in
                Row(id: index, title: Text(verbatim: track.displayTitle), isSelected: model.selectedAudioID == track.id) {
                    model.selectAudio(track)
                }
            }
        case .subtitles:
            let off = Row(
                id: 0, title: Text("Off", comment: "Subtitle menu row that turns subtitles off."),
                isSelected: model.selectedSubtitleID == nil
            ) { model.selectSubtitle(nil) }
            return [off] + model.subtitleTracks.enumerated().map { index, track in
                Row(id: index + 1, title: Text(verbatim: track.displayTitle), isSelected: model.selectedSubtitleID == track.id) {
                    model.selectSubtitle(track)
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(kind.title)
                .font(.headline)
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 18)
                .padding(.top, 18)
            let rows = rows
            #if os(tvOS)
            if rows.count > Self.rowsBeforeScrolling {
                ScrollView { rowStack(rows) }
                    .frame(height: Self.scrollingHeight)
            } else {
                rowStack(rows)
            }
            #else
            ViewThatFits(in: .vertical) {
                rowStack(rows)
                ScrollView { rowStack(rows) }
            }
            #endif
        }
        .padding(.bottom, 14)
        .padding(.horizontal, 14)
        .frame(width: Self.width, alignment: .leading)
        .modifier(PanelGlassBackground())
        .plozzFocusSection()
    }

    private func rowStack(_ rows: [Row]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(rows) { row in
                Button {
                    row.select()
                    onSelect()
                } label: {
                    HStack(spacing: 10) {
                        row.title
                            .font(.body)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if row.isSelected {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .playerMenuRowMark(isSelected: true, accent: palette.accent)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlayerMenuRowButtonStyle())
                .focusEffectDisabled()
                .focused($focus, equals: .trackRow(row.id))
            }
        }
    }

    #if os(tvOS)
    private static let rowsBeforeScrolling = 7
    private static let width: CGFloat = 520
    private static let scrollingHeight: CGFloat = 440
    #else
    private static let width: CGFloat = 320
    #endif
}

// MARK: - On Now

struct LiveChannelOnNowPanel: View {
    let items: [LiveChannelOnNowItem]
    let currentChannelID: String
    @FocusState.Binding var focus: LiveChannelControl?
    let isCardOpen: Bool
    let select: (LiveChannelOnNowItem) -> Void

    @Environment(\.playerCardMetrics) private var metrics
    @Environment(\.playerControlForeground) private var foreground

    var body: some View {
        if items.isEmpty {
            Text("Nothing else is on right now.")
                .font(metrics.bodyFont)
                .foregroundStyle(foreground.opacity(0.7))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { PlayerOverVideoSurface(cornerRadius: metrics.panelCornerRadius, mediaGlass: true) }
                .accessibilityIdentifier("live-channel-on-now-empty")
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                row(now: context.date)
            }
        }
    }

    private func row(now: Date) -> some View {
        let reservesDetailLine = items.contains { LiveChannelOnNowCard.detail(for: $0, now: now) != nil }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: metrics.columnSpacing) {
                ForEach(items) { item in
                    Button { select(item) } label: {
                        LiveChannelOnNowCard(
                            item: item, isCurrent: item.channelID == currentChannelID, now: now,
                            reservesDetailLine: reservesDetailLine
                        )
                    }
                    .buttonStyle(LiveChannelCardButtonStyle(cornerRadius: metrics.panelCornerRadius))
                    .disabled(!isCardOpen)
                    .focused($focus, equals: .onNowItem(item.id))
                    .accessibilityIdentifier("live-channel-on-now-\(item.channelID)")
                }
            }
            .scrollTargetLayout()
            .padding(.trailing, metrics.contentPadding)
        }
        .fittingSpecialtyMediaRail(spacing: metrics.columnSpacing)
        .scrollTargetBehavior(.viewAligned)
        .playerMediaRailClip(clearance: metrics.contentPadding)
    }
}

private struct LiveChannelCardButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        CardBody(configuration: configuration, cornerRadius: cornerRadius)
    }

    private struct CardBody: View {
        let configuration: ButtonStyle.Configuration
        let cornerRadius: CGFloat
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            PlayerOverVideoCardStyle(focused: isFocused, cornerRadius: cornerRadius, focusScale: 1.10, mediaGlass: true)
                .makeBody(configuration: configuration)
        }
    }
}

struct LiveChannelOnNowCard: View {
    let item: LiveChannelOnNowItem
    let isCurrent: Bool
    let now: Date
    let reservesDetailLine: Bool

    @Environment(\.playerCardMetrics) private var metrics
    @Environment(\.playerControlForeground) private var foreground
    @Environment(\.isFocused) private var focused
    @Environment(\.specialtyMediaRailViewport) private var viewport

    private static let spacing: CGFloat = 10
    #if os(tvOS)
    private static let progressHeight: CGFloat = 6
    #else
    private static let progressHeight: CGFloat = 4
    #endif

    private var inset: CGFloat { metrics.contentPadding }

    private var textHeight: CGFloat {
        guard reservesDetailLine else { return (metrics.castNameSize * 1.25).rounded(.up) }
        return ((metrics.castNameSize + metrics.castRoleSize) * 1.25).rounded(.up) + 3
    }

    private var maximumArtHeight: CGFloat {
        max(40, (metrics.cardHeight - inset * 2 - textHeight - Self.spacing).rounded())
    }

    private var artCornerRadius: CGFloat { max(8, metrics.panelCornerRadius - inset) }

    private var artWidth: CGFloat {
        let preferred = (maximumArtHeight * 16 / 9).rounded() + 2 * inset
        return max(1, viewport.slot(preferred: preferred, sideMargin: inset, rounding: .up) - 2 * inset)
    }
    private var artHeight: CGFloat { artWidth * 9 / 16 }

    private var headline: String { item.program?.title ?? item.channelName }

    static func detail(for item: LiveChannelOnNowItem, now: Date) -> Text? {
        guard let program = item.program else { return nil }
        if program.title.caseInsensitiveCompare(item.channelName) != .orderedSame {
            return Text(verbatim: item.channelName)
        }
        if let subtitle = program.subtitle { return Text(verbatim: subtitle) }
        let remaining = program.end.timeIntervalSince(now)
        guard now >= program.start, remaining > 60 else { return nil }
        let units = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes], width: .abbreviated)
        return Text(
            "\(Duration.seconds(remaining).formatted(units)) left",
            comment: "Time remaining in the live programme. The argument is a duration such as '32 min'."
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            artwork
                .overlay { progressOverlay }
                .overlay(alignment: .topLeading) { watchingBadge }
            VStack(alignment: .leading, spacing: 3) {
                MarqueeText(text: headline, font: metrics.castNameFont, isFocused: focused)
                    .foregroundStyle(foreground)
                if let detail = Self.detail(for: item, now: now) {
                    detail
                        .font(metrics.castRoleFont)
                        .foregroundStyle(foreground.opacity(0.6))
                        .lineLimit(1)
                }
            }
        }
        .padding(inset)
        .frame(width: artWidth + inset * 2, height: metrics.cardHeight, alignment: .topLeading)
    }

    @ViewBuilder
    private var watchingBadge: some View {
        if isCurrent {
            Label {
                Text("Watching")
            } icon: {
                Image(systemName: "play.fill")
            }
            .font(metrics.castRoleFont.weight(.semibold))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .modifier(PanelGlassBackground(cornerRadius: 999))
            .padding(max(8, artCornerRadius / 2))
        }
    }

    @ViewBuilder
    private var progressOverlay: some View {
        if let program = item.program {
            let inset = max(artCornerRadius - Self.progressHeight / 2, 8)
            let fraction = CGFloat(program.progress(at: now))
            ZStack(alignment: .bottom) {
                MediaArtworkChromeScrim(top: false, bottom: true)
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(PlozzMediaChrome.track(isFocused: focused))
                        Capsule(style: .continuous)
                            .fill(PlozzMediaChrome.foreground(isFocused: focused))
                            .frame(width: max(Self.progressHeight, geometry.size.width * fraction))
                            .shadow(color: .black.opacity(0.35), radius: Self.progressHeight * 0.25)
                    }
                }
                .frame(height: Self.progressHeight)
                .padding(.horizontal, inset)
                .padding(.bottom, inset)
            }
            .clipShape(RoundedRectangle(cornerRadius: artCornerRadius, style: .continuous))
            .allowsHitTesting(false)
        }
    }

    private var artwork: some View {
        LiveChannelProgramArtwork(
            artworkURL: item.program?.artworkURL, channelName: item.channelName, logoURL: item.logoURL,
            plozzChannelID: item.plozzChannelID, plozzChannelMood: item.plozzChannelMood,
            size: CGSize(width: artWidth, height: artHeight),
            cornerRadius: artCornerRadius
        )
    }
}
#endif

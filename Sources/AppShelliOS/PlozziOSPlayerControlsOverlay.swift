#if os(iOS)
import CoreGraphics
import CoreModels
import CoreNetworking
import FeaturePlayback
import AVKit
import SwiftUI
import CoreUI
import UIKit

private enum PlozziOSPlayerSheet: String, Identifiable {
    case speed
    case zoom
    case subtitleAdvanced
    case subtitleSearch
    case audioSync
    case quality

    var id: Self { self }
}

/// The space `PlayerTouchGestureSurface` reports its tap locations in.
private let playerTouchSurfaceSpace = "player-touch-surface"

private struct SkipButtonFramePreference: PreferenceKey {
    static var defaultValue: CGRect? { nil }
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = nextValue() ?? value
    }
}

struct PlayerCloseHiddenKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct PlozziOSPlayerControlsOverlay: View {
    let viewModel: PlayerViewModel
    let keyboardActions: PlozziOSPlayerKeyboardActions
    let hasVersions: Bool
    let versionsPresented: Bool
    let onShowVersions: () -> Void
    let onClose: (() -> Void)?
    let tabletop: PlayerTabletop
    private let usesTiles: Bool

    @State private var controlsVisible: Bool
    @State private var scrubPreviewCoordinator: ScrubPreviewCoordinator?
    @State private var presentedSheet: PlozziOSPlayerSheet?
    @State private var menuPresentation = PlayerMenuPresentation()
    /// Whether the Info / Cast card is expanded. Owned here rather than inside
    /// the strip because dismissing it is this view's job: the tap that closes
    /// it lands on the video, above the card, which the strip does not cover.
    @State private var isCardOpen = false
    /// Whole turns the skip glyphs have made — one per press, signed by
    /// direction. A running total rather than a flag, so pressing again
    /// mid-spin adds a turn instead of restarting the one in flight.
    @State private var backwardSpins = 0
    @State private var forwardSpins = 0
    @State private var autoHideTask: Task<Void, Never>?
    @State private var touchGestures = PlayerTouchGestureState()
    @State private var availableSize: CGSize = .zero
    /// The visible skip prompt's frame, so its buttons cannot trigger a video shortcut.
    @State private var skipButtonFrame: CGRect?
    @Environment(\.scenePhase) private var environmentPhase
    private var scenePhase: ScenePhase {
        // The fullscreen host's environment can freeze while its wired scene stays active.
        guard viewModel.controls.externalDisplayActive else { return environmentPhase }
        return viewModel.controls.deviceSceneIsActive ? .active : .inactive
    }
    @Environment(PlaybackSettingsModel.self) private var playbackSettings: PlaybackSettingsModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.playerControlForeground) private var controlForeground
    private var allowsAutoHide: Bool {
        let mode = playbackSettings?.settings.controlsAutoHide ?? PlaybackSettings.default.controlsAutoHide
        return mode.allowsHiding(paused: viewModel.controls.intendsPause) && !voiceOver && !switchControl
    }
    @StateObject private var pictureInPicture = PlozziOSPictureInPictureController()

    init(
        viewModel: PlayerViewModel, keyboardActions: PlozziOSPlayerKeyboardActions,
        hasVersions: Bool, versionsPresented: Bool, onShowVersions: @escaping () -> Void,
        onClose: (() -> Void)? = nil, tabletop: PlayerTabletop = PlayerTabletop(), classicTabletopControls: Bool = false
    ) {
        self.viewModel = viewModel
        self.keyboardActions = keyboardActions
        self.hasVersions = hasVersions
        self.versionsPresented = versionsPresented
        self.onShowVersions = onShowVersions
        self.onClose = onClose
        self.tabletop = tabletop
        self.usesTiles = tabletop.isActive && !classicTabletopControls
        // A paused or scrubbing handoff is already interactive. Fresh playback
        // must not mount the transport even for a single frame.
        _controlsVisible = State(initialValue: !viewModel.isDiscMenuPlayback
            && (viewModel.controls.intendsPause || viewModel.controls.isScrubbing
                || viewModel.controls.controlsVisible || PlozziOSScreenshotSeed.holdsPlayerControls))
    }

    private var isScrubbing: Bool { viewModel.controls.isScrubbing }
    private var nativeMenuPresented: Bool {
        menuPresentation.isBusy || viewModel.showsDiscVideos || viewModel.cinemaSession?.isInteracting == true
    }
    private var menuSourceID: [String?] {
        let item = viewModel.currentPlaybackItem
        return [item?.sourceAccountID, item?.id, item?.selectedVersionID]
    }
    private var scrubSeconds: TimeInterval { viewModel.controls.scrubSeconds }
    private var showsGoBack: Bool {
        viewModel.cinemaSession == nil && viewModel.controls.skipGesture.undoPosition != nil
            && !isScrubbing && !isCardOpen
            && !showsUpNext && !isPlayingElsewhere && !nativeMenuPresented
            && !versionsPresented && presentedSheet == nil
    }

    private var controlsLayer: some View {
        ZStack {
            PlayerTouchGestureSurface(
                state: touchGestures,
                shortcutsEnabled: touchShortcutsEnabled,
                levelsEnabled: keyboardShortcutsEnabled && viewModel.volumeBrightnessGesturesEnabled,
                isActive: !isPlayingElsewhere && scenePhase == .active,
                hidesPointer: acceptsPointerInput && !controlsVisible,
                dimsDevice: viewModel.controls.externalDisplayActive && viewModel.phase == .ready
                    && !viewModel.controls.intendsPause && !viewModel.controls.isPaused
                    && !controlsVisible && !touchGestures.isActive && touchShortcutsEnabled
                    && !showsSegmentSkip && !showsGoBack
                    && !viewModel.controls.diagnosticsEnabled && !voiceOver && !switchControl,
                canSeek: canSeekOnTimeline,
                canBoost: !viewModel.controls.intendsPause
                    && viewModel.controls.engineCapabilities.contains(.playbackSpeed),
                canZoom: viewModel.controls.engineCapabilities.contains(.videoZoom),
                shortcutExclusion: skipButtonFrame,
                onTap: backgroundTapped,
                onSkip: touchSkip,
                onBoostChanged: touchBoostChanged,
                onZoom: { fillsScreen in
                    viewModel.controls.videoZoom.setPinchZoom(fillsScreen: fillsScreen)
                },
                onGestureStarted: beginTouchInteraction
            )
            .accessibilityRepresentation {
                if !controlsVisible { Button("Show controls", action: backgroundTapped) }
            }
            .ignoresSafeArea()
            controlsContent.tabletopControls(tabletop)
                .onPreferenceChange(PlayerTabletopLevelActive.self) { active in
                    touchGestures.isAdjustingTabletopLevel = active
                    if active { cancelAutoHide() } else { scheduleAutoHide() }
                }
        }
        .ignoresSafeArea()
        .coordinateSpace(name: playerTouchSurfaceSpace)
        .onPreferenceChange(SkipButtonFramePreference.self) { skipButtonFrame = $0 }
    }

    private var controlsContent: some View {
        ZStack {
            if isPlayingElsewhere {
                PlozziOSExternalPlaybackPlaceholder(
                    routeName: viewModel.externalPlaybackRouteName,
                    isPictureInPicture: pictureInPicture.isActive
                )
            }

            if !tabletop.isActive && (controlsVisible || touchGestures.skip != nil || showsGoBack) {
                LinearGradient(
                    colors: [
                        .black.opacity(controlsVisible ? 0.65 : 0),
                        .black.opacity(controlsVisible ? 0.35 : 0),
                        .black.opacity(controlsVisible ? 0.82 : 0.45),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }

            let showsPrimaryControls = controlsVisible && (!isScrubbing || usesTiles) && !isCardOpen && !showsUpNext
            let tiled = usesTiles && controlsVisible && !showsUpNext
            if controlsVisible || touchGestures.skip != nil || showsUpNext || showsGoBack {
                VStack(spacing: 0) {
                    if controlsVisible && !isScrubbing && !tiled {
                        PlozziOSPlayerTopBar(
                            subtitleLayout: viewModel.controls.subtitleLayout,
                            externalDisplayActive: viewModel.controls.externalDisplayActive,
                            pictureInPictureAvailable: pictureInPicture.isAvailable,
                            onTogglePictureInPicture: {
                                pictureInPicture.toggle()
                                noteInteraction()
                            },
                            onClose: onClose
                        )
                        .playerCameraSafeRow()
                    }
                    if !tiled {
                        Spacer(minLength: 0)
                            .frame(maxWidth: .infinity)
                            .overlay {
                                if tabletop.isActive && showsPrimaryControls {
                                    centeredPlaybackControls
                                }
                            }
                    }
                    if showsUpNext && showsSegmentSkip {
                        segmentSkipButton.frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.bottom, 8)
                    }
                    PlozziOSPlayerTransport(
                        viewModel: viewModel,
                        showsTransport: controlsVisible || touchGestures.skip != nil || showsGoBack,
                        showsUpNext: showsUpNext,
                        playbackControls: primaryPlaybackControls(compact: !tiled, tiled: tiled),
                        timelineOnly: !controlsVisible || (isScrubbing && !tiled),
                        displayedSeconds: isScrubbing
                            ? scrubSeconds
                            : (touchGestures.skip?.target ?? viewModel.controls.timelineSeconds),
                        isScrubbing: isScrubbing,
                        scrubPreviewImage: scrubPreviewCoordinator?.image,
                        showsScrubPreview: scrubPreviewCoordinator?.isAvailable == true
                            && viewModel.controls.currentClipTime(at: scrubSeconds) != nil,
                        pictureInPictureAvailable: pictureInPicture.isAvailable,
                        onTogglePictureInPicture: {
                            pictureInPicture.toggle()
                            noteInteraction()
                        },
                        onScrubChanged: { value in
                            viewModel.controls.scrubSeconds = value
                            if let local = viewModel.controls.currentClipTime(at: value) {
                                scrubPreviewCoordinator?.update(for: local)
                            } else {
                                scrubPreviewCoordinator?.clear()
                            }
                            noteInteraction()
                        },
                        onScrubEditingChanged: { editing in
                            guard editing || isScrubbing else { return }
                            viewModel.controls.isScrubbing = editing
                            if editing {
                                controlsVisible = true
                                viewModel.controls.scrubSeconds = viewModel.controls.timelineSeekOrigin
                                cancelTouchInteraction()
                                cancelAutoHide()
                            } else {
                                seekOnTimeline(to: scrubSeconds, undo: .largeJump)
                                scrubPreviewCoordinator?.clear()
                                scheduleAutoHide()
                            }
                        },
                        onSkipBackward: {
                            seek(by: -viewModel.controls.skipGesture.backwardInterval.seconds)
                        },
                        onPlayPause: {
                            viewModel.togglePlayPause()
                            noteInteraction()
                        },
                        onSkipForward: {
                            seek(by: viewModel.controls.skipGesture.forwardInterval.seconds)
                        },
                        supportsVideoZoom: !isPlayingElsewhere
                            && viewModel.controls.engineCapabilities.contains(.videoZoom),
                        hasVersions: hasVersions && viewModel.cinemaSession == nil,
                        menuPresentation: menuPresentation,
                        isCardOpen: $isCardOpen,
                        onInteraction: noteInteraction,
                        availableSize: availableSize,
                        goBackPrompt: showsGoBack ? AnyView(goBackPrompt) : nil,
                        tiled: tiled, onClose: onClose,
                        showsLevels: viewModel.volumeBrightnessGesturesEnabled && !isPlayingElsewhere,
                        allowsTransportInput: keyboardShortcutsEnabled
                    )
                    .disabled(viewModel.cinemaSession?.isInteracting == true)
                }
                .environment(\.playerTabletopControls, usesTiles)
                .tabletopTransportLayout(enabled: tiled, scrubbing: isScrubbing,
                                         dismiss: backgroundTapped)
                .modifier(PlayerTouchChromePadding(clearsCameraByRow: true))
                .environment(\.playerWaitsForWindowInsets, true)
            }

            if !tabletop.isActive && showsPrimaryControls {
                centeredPlaybackControls
            }

            if !isScrubbing {
                PlayerTouchGestureFeedbackView(state: touchGestures)
            }

            if !showsUpNext && showsSegmentSkip && !showsGoBack && !(usesTiles && isCardOpen) {
                segmentSkipButton
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(24)
            }

        }
        // Opening a panel must never enlarge the viewport shared with the video.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .ignoresSafeArea()
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: {
            availableSize = $0
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: controlsVisible)
    }

    private var pointerControls: some View {
        controlsLayer
        .onContinuousHover { phase in
            guard case .active = phase, acceptsPointerInput else { return }
            noteInteraction()
        }
        .onChange(of: touchGestures.isActive) { _, active in
            if !active, controlsVisible, acceptsPointerInput {
                scheduleAutoHide()
            }
        }
        .onChange(of: controlsVisible) { _, visible in
            if !visible { viewModel.controls.timelineClock.isEnabled = false }
        }
        .onChange(of: isCardOpen) { _, _ in cardOpenChanged() }
        .onChange(of: menuSourceID) {
            menuPresentation.reset()
            presentedSheet = nil
        }
        .onChange(of: nativeMenuPresented) { _, busy in
            if busy { cancelAutoHide() } else { scheduleAutoHide() }
        }
        .task(id: menuPresentation.destination) { presentMenuDestination() }
        .onAppear {
            if controlsVisible { scheduleAutoHide(after: .initialPresentation) }
        }
        .onAppear { configureScrubPreview() }
        .onAppear { attachPictureInPicture() }
        .onAppear { updateAutomaticPictureInPicture() }
        .onChange(of: automaticPictureInPictureEligible) { updateAutomaticPictureInPicture() }
        // The presenting layer does not exist until the native path has loaded,
        // and an engine hand-off can replace it mid-session, so re-read it
        // whenever playback becomes ready rather than once at appear.
        .onChange(of: viewModel.phase) { _, phase in
            attachPictureInPicture()
            if phase != .ready {
                menuPresentation.reset()
                presentedSheet = nil
            }
        }
    }

    private var interactiveControls: some View {
        pointerControls
        // No AirPlay equivalent yet, and not for want of trying: the engine
        // declares its native subtitle renditions in the master playlist, but the
        // wireless AirPlay path serves the media playlist so AVPlayer will not
        // reject a DV/HDR master on an SDR receiver. A media playlist carries no
        // EXT-X-MEDIA tags, so there is no legible track to select and the call
        // changes nothing. Tracked upstream as AetherEngine#227.
        .onDisappear {
            pictureInPicture.allowsAutomaticStart = false
            pictureInPicture.detach()
        }
        .onDisappear {
            menuPresentation.reset()
            keyboardActions.clear()
            cancelAutoHide()
            cancelTouchInteraction()
            scrubPreviewCoordinator?.clear()
            viewModel.controls.isScrubbing = false
            viewModel.controls.timelineClock.isEnabled = false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                menuPresentation.reset()
                cancelAutoHide()
                cancelTouchInteraction()
                viewModel.controls.isScrubbing = false
                scrubPreviewCoordinator?.clear()
            } else {
                scheduleAutoHide()
            }
        }
        .onChange(of: touchShortcutsEnabled) { _, enabled in
            if !enabled { cancelTouchInteraction() }
        }
        .onChange(of: keyboardShortcutsEnabled, initial: true) { _, _ in updateKeyboardActions() }
        .onChange(of: canSeekOnTimeline) { _, _ in updateKeyboardActions() }
        .onChange(of: viewModel.temporarySpeedBoostRate) { _, rate in
            touchGestures.showBoost(rate: rate)
        }
        .onChange(of: viewModel.scrubPreview) {
            configureScrubPreview()
        }
        .onChange(of: viewModel.controls.intendsPause) { _, paused in
            if paused {
                cancelTouchInteraction()
                controlsVisible = true
            }
            scheduleAutoHide(after: .playPause)
        }
        .onChange(of: allowsAutoHide) { scheduleAutoHide(after: .playPause) }
        .onChange(of: viewModel.controls.diagnosticsEnabled) { _, enabled in
            if enabled { cancelAutoHide() } else { scheduleAutoHide() }
        }
        .onChange(of: versionsPresented) { _, presented in
            if presented { cancelAutoHide() } else { scheduleAutoHide() }
        }
        .onChange(of: viewModel.showsDiscVideos) { _, presented in
            if presented { cancelAutoHide() } else { noteInteraction() }
        }
    }

    var body: some View {
        interactiveControls
        .preference(key: PlayerCloseHiddenKey.self, value: !controlsVisible || (isScrubbing && !usesTiles))
        .plozzSheet(item: $presentedSheet, onDismiss: { scheduleAutoHide() }) { sheet in
            switch sheet {
            case .speed:
                PlozziOSPlaybackSpeedSheet(viewModel: viewModel)
            case .zoom:
                PlayerZoomSettingsSheet(model: viewModel.controls.videoZoom)
            case .subtitleAdvanced:
                PlozziOSSubtitleOptionsSheet(viewModel: viewModel, mode: .advanced)
            case .subtitleSearch:
                PlozziOSSubtitleOptionsSheet(viewModel: viewModel, mode: .search)
            case .audioSync:
                PlozziOSAudioSyncSheet(viewModel: viewModel)
            case .quality:
                PlozziOSStreamingQualitySheet(viewModel: viewModel)
            }
        }
        .alert("Couldn't change upscaling", isPresented: Binding(
            get: { viewModel.controls.upscaling.error != nil },
            set: { if !$0 { viewModel.controls.upscaling.error = nil } }
        )) {
            Button("OK", role: .cancel) { viewModel.controls.upscaling.error = nil }
        } message: {
            if let error = viewModel.controls.upscaling.error { Text(error) }
        }
        .ignoresSafeArea()
    }

    private func presentMenuDestination() {
        guard let destination = menuPresentation.takeDestination() else { return }
        guard scenePhase == .active else {
            menuPresentation.reset()
            return
        }
        cancelAutoHide()
        switch destination {
        case .subtitleAdvanced: presentedSheet = .subtitleAdvanced
        case .subtitleSearch: presentedSheet = .subtitleSearch
        case .audioSync: presentedSheet = .audioSync
        case .speed: presentedSheet = .speed
        case .zoom: presentedSheet = .zoom
        case .quality: presentedSheet = .quality
        case .versions: onShowVersions()
        case .cinemaRequest:
            guard let session = viewModel.cinemaSession, session.player === viewModel else { return }
            session.actions?.beginRequest()
        case .discMenu: viewModel.videoEngine.discMenu?.openMenu()
        case .discVideos: viewModel.showsDiscVideos = true
        case .playVideo: viewModel.playVideoWithoutMenus()
        case .discRegion:
            if let state = viewModel.videoEngine.discMenu {
                viewModel.retryDiscMenu(region: state.region == 1 ? 2 : state.region == 2 ? 4 : 1)
            }
        case .multiview:
            PlozzLog.playback.error("VOD menu requested unavailable multiview destination.")
        }
    }

    private var centeredPlaybackControls: some View {
        primaryPlaybackControls(compact: PlayerTouchLayout.usesCompactTransport(in: availableSize))
            .disabled(viewModel.cinemaSession?.isInteracting == true)
            .reportSubtitleControlsFrame(in: viewModel.controls.subtitleLayout, region: .centerTransport)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func primaryPlaybackControls(compact: Bool, tiled: Bool = false) -> some View {
        HStack(spacing: tiled ? 8 : compact ? 20 : PlayerTouchLayout.transportSpacing(in: availableSize)) {
            Button {
                seek(by: -viewModel.controls.skipGesture.backwardInterval.seconds)
                backwardSpins -= 1
            } label: {
                PlozziOSSkipGlyph(
                    seconds: viewModel.controls.skipGesture.backwardInterval.rawValue,
                    direction: .backward, size: compact ? 24 : tiled ? 38 : 34, turns: backwardSpins
                )
            }
            .playerTransportButton(diameter: compact ? 44 : PlayerTouchLayout.skipDiameter, tiled: tiled)
            .accessibilityLabel("Jump back")

            Button {
                viewModel.togglePlayPause()
                noteInteraction()
            } label: {
                Image(systemName: viewModel.controls.intendsPause ? "play.fill" : "pause.fill")
                    .font(.system(size: compact ? 24 : 44))
            }
            .playerTransportButton(diameter: compact ? 44 : PlayerTouchLayout.playDiameter, tiled: tiled)
            .accessibilityLabel(viewModel.controls.intendsPause ? "Play" : "Pause")

            Button {
                seek(by: viewModel.controls.skipGesture.forwardInterval.seconds)
                forwardSpins += 1
            } label: {
                PlozziOSSkipGlyph(
                    seconds: viewModel.controls.skipGesture.forwardInterval.rawValue,
                    direction: .forward, size: compact ? 24 : tiled ? 38 : 34, turns: forwardSpins
                )
            }
            .playerTransportButton(diameter: compact ? 44 : PlayerTouchLayout.skipDiameter, tiled: tiled)
            .accessibilityLabel("Jump forward")
        }
        .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
    }

    private var showsSegmentSkip: Bool {
        viewModel.controls.skipButtonVisible && !touchGestures.isActive && !isScrubbing
    }

    private var segmentSkipButton: some View {
        Button {
            let canSkip = viewModel.controls.activeSkipSegment != nil
            viewModel.skipActiveSegment()
            if canSkip { TouchFeedback.shared.emit(.impact) }
            noteInteraction()
        } label: {
            Text(viewModel.controls.activeSkipSegment?.kind.skipActionLabel ?? "Skip")
                .font(.headline)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: SkipButtonFramePreference.self,
                                               value: proxy.frame(in: .named(playerTouchSurfaceSpace)))
                    }
                }
        }
        .buttonStyle(.borderedProminent)
        .tint(.white)
        .foregroundStyle(.black)
    }

    private var showsUpNext: Bool {
        viewModel.controls.upNextCard.isPresenting && viewModel.controls.upNextCard.info != nil
            && !isCardOpen && !nativeMenuPresented && presentedSheet == nil
            && !versionsPresented && !isScrubbing && !isPlayingElsewhere
    }

    private func toggleControls() {
        guard !nativeMenuPresented else { return }
        controlsVisible.toggle()
        if controlsVisible {
            scheduleAutoHide()
        } else {
            cancelAutoHide()
        }

    }

    private var keyboardShortcutsEnabled: Bool {
        !isPlayingElsewhere && presentedSheet == nil && !nativeMenuPresented
            && !versionsPresented && !isCardOpen && !isScrubbing
            && scenePhase == .active
    }

    private var acceptsPointerInput: Bool {
        ProcessInfo.processInfo.isiOSAppOnMac && touchShortcutsEnabled
            && !viewModel.showsDiscVideos && !viewModel.controls.diagnosticsEnabled
    }

    private var touchShortcutsEnabled: Bool {
        keyboardShortcutsEnabled && !viewModel.controls.upNextCard.isPresenting
    }

    private var canSeekOnTimeline: Bool {
        let duration = viewModel.controls.timelineDuration
        return duration.isFinite && duration > 0
    }

    private func updateKeyboardActions() {
        keyboardActions.isEnabled = keyboardShortcutsEnabled
        keyboardActions.canSeek = canSeekOnTimeline
        keyboardActions.skip = keyboardSkip
        keyboardActions.playPause = {
            guard keyboardShortcutsEnabled else { return }
            viewModel.togglePlayPause()
            noteInteraction()
        }
    }

    private func backgroundTapped() {
        guard !isScrubbing else { return }
        touchGestures.clearSkip()
        if isCardOpen {
            withAnimation(usesTiles && !reduceMotion ? .smooth(duration: 0.32) : nil) {
                isCardOpen = false
            }
            noteInteraction()
        } else {
            toggleControls()
        }
    }

    private func beginTouchInteraction() {
        cancelAutoHide()
        controlsVisible = false
    }

    private func touchSkip(_ direction: PlayerTouchSkipDirection) {
        guard touchShortcutsEnabled else { return }
        if skipWithFeedback(direction, origin: "touchSkip") {
            TouchFeedback.shared.emit(.selection)
        }
    }

    private func keyboardSkip(_ direction: PlayerTouchSkipDirection) {
        guard keyboardShortcutsEnabled else { return }
        skipWithFeedback(direction, origin: "keyboardSkip")
    }

    @discardableResult
    private func skipWithFeedback(_ direction: PlayerTouchSkipDirection, origin: String) -> Bool {
        let duration = viewModel.controls.timelineDuration
        guard duration.isFinite, duration > 0 else { return false }
        let interval = direction == .forward
            ? viewModel.controls.skipGesture.forwardInterval.seconds
            : -viewModel.controls.skipGesture.backwardInterval.seconds
        guard let target = touchGestures.seek(
            by: interval,
            from: viewModel.controls.timelineSeekOrigin,
            within: 0...(viewModel.cinemaSession == nil ? max(0, duration - 1) : duration)
        ) else { return false }
        beginTouchInteraction()
        seekOnTimeline(to: target, origin: origin, undo: .skip)
        return true
    }

    private func touchBoostChanged(_ held: Bool) {
        if held {
            guard touchShortcutsEnabled, let rate = viewModel.beginTemporarySpeedBoost() else { return }
            beginTouchInteraction()
            touchGestures.showBoost(rate: rate)
        } else {
            viewModel.endTemporarySpeedBoost()
            touchGestures.showBoost(rate: nil)
        }
    }

    private func cancelTouchInteraction() {
        viewModel.endTemporarySpeedBoost()
        touchGestures.cancel()
    }

    private var goBackPrompt: some View {
        PlayerGlassControlGroup {
            HStack(spacing: 0) {
                Button {
                    touchGestures.cancel()
                    viewModel.undoSkip()
                    noteInteraction()
                } label: {
                    Label("Go Back", systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.semibold))
                        .padding(.leading, 14)
                        .padding(.trailing, 10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }

                Button {
                    viewModel.dismissSkipUndo()
                } label: {
                    SkipUndoDismissLabel(model: viewModel.controls)
                        .foregroundStyle(controlForeground.opacity(0.8))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Dismiss Go Back")
            }
            .buttonStyle(.plain)
            .foregroundStyle(controlForeground)
        }
        .fixedSize(horizontal: true, vertical: false)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: SkipButtonFramePreference.self,
                    value: proxy.frame(in: .named(playerTouchSurfaceSpace))
                )
            }
        }
    }

    private func seek(by interval: TimeInterval) {
        guard canSeekOnTimeline else { return }
        let start = viewModel.controls.timelineSeekOrigin
        let target = min(
            max(start + interval, 0),
            viewModel.controls.timelineDuration
        )
        guard target != start else { return }
        seekOnTimeline(to: target, undo: .skip)
        TouchFeedback.shared.emit(.impact)
        noteInteraction()
    }

    private func seekOnTimeline(to target: TimeInterval, origin: String = "transport", undo: PlaybackSeekUndo) {
        viewModel.controls.seekOnTimeline(to: target) { viewModel.requestSeek(to: $0, origin: origin, undo: undo) }
    }

    /// Re-arms or suspends auto-hide when the card opens or closes.
    private func cardOpenChanged() {
        if isCardOpen {
            cancelAutoHide()
        } else {
            scheduleAutoHide()
        }
    }

    private func noteInteraction() {
        controlsVisible = true
        scheduleAutoHide()
    }

    private func scheduleAutoHide(after trigger: PlaybackControlsDelay.Trigger = .interaction) {
        cancelAutoHide()
        #if DEBUG
        // File-driven captures have no touch input to keep the transport open.
        if PlozziOSScreenshotSeed.holdsPlayerControls { return }
        #endif
        // An open Info / Cast card counts as being in use, like an open sheet.
        // Reading a synopsis or scrolling a cast row involves long stretches
        // with no taps, and the timer cannot tell that from abandonment — so it
        // took the card away mid-read. It resumes when the card closes.
        guard controlsVisible, allowsAutoHide, !viewModel.showsDiscVideos,
              presentedSheet == nil,
              !versionsPresented,
              !nativeMenuPresented,
              !viewModel.controls.diagnosticsEnabled,
              !isScrubbing,
              !isCardOpen,
              !touchGestures.isActive
        else {
            return
        }

        // Auto-hide exists to get the chrome out of the way of the video. With
        // the video on a TV or in a PiP window there is nothing to reveal, and
        // hiding leaves the user staring at a placeholder with no way to pause
        // without tapping first.
        guard !isPlayingElsewhere else { return }
        autoHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(PlaybackControlsDelay.seconds(after: trigger)))
            guard !Task.isCancelled, !nativeMenuPresented else { return }
            controlsVisible = false
        }
    }

    private func cancelAutoHide() {
        autoHideTask?.cancel()
        autoHideTask = nil
    }

    /// True while the frames are presenting somewhere other than this screen.
    private var isPlayingElsewhere: Bool {
        pictureInPicture.isActive || viewModel.externalPlaybackRouteName != nil
    }

    /// Leaving the app moves the video into a PiP window only while it is
    /// actually playing inline: not paused, not on a disc menu, and only when the
    /// user has not switched it off. Audio-only playback never reaches this
    /// player, and a software-decoded source has no PiP controller to start.
    private var automaticPictureInPictureEligible: Bool {
        let enabled = playbackSettings?.settings.automaticPictureInPicture
            ?? PlaybackSettings.default.automaticPictureInPicture
        return enabled && !viewModel.controls.externalDisplayActive
            && viewModel.phase == .ready && !viewModel.controls.intendsPause
            && !viewModel.isDiscMenuPlayback
    }

    private func updateAutomaticPictureInPicture() {
        pictureInPicture.allowsAutomaticStart = automaticPictureInPictureEligible
    }

    private func attachPictureInPicture() {
        guard let engine = viewModel.pictureInPictureEngine else { return }
        pictureInPicture.attach(engine: engine)
        viewModel.automaticPiP.readiness = { [weak pictureInPicture] in
            pictureInPicture?.automaticStartReadiness ?? .disabled
        }
        pictureInPicture.onContinuationChanged = { [weak viewModel] continuing in
            viewModel?.externalPlaybackChanged(
                continuing: continuing,
                whileAppInBackground: UIApplication.shared.applicationState == .background
            )
        }
        pictureInPicture.onRestoreUI = { @MainActor in
            // Nothing to rebuild today: the player stays mounted behind the PiP
            // window. The handler still has to run so AVKit completes the
            // restore rather than leaving the window half-dismissed.
        }
    }

    private func configureScrubPreview() {
        scrubPreviewCoordinator?.clear()
        scrubPreviewCoordinator = viewModel.makeScrubPreviewCoordinator()
        scrubPreviewCoordinator?.prefetch()
    }
}

/// The system AirPlay route picker.
///
/// Nothing else is needed to AirPlay a locally-remuxed stream: AetherEngine
/// watches `isExternalPlaybackActive` on its own AVPlayer and, when a wireless
/// receiver picks up, reloads at the current position with the device's LAN IP
/// swapped in for 127.0.0.1 and the MEDIA playlist forced, because the Apple TV
/// cannot fetch segments from the phone's loopback and rejects a DV/HDR master
/// playlist on an SDR receiver. That makes this true AirPlay video rather than
/// screen mirroring. A wired HDMI display is deliberately left on the loopback.
/// Shown when the video has moved off this screen.
///
/// The local surface goes black in both cases, because the frames are being
/// presented somewhere else: a Picture in Picture window, or an AirPlay
/// receiver. A black rectangle with floating subtitles over it reads as a
/// failure, so say plainly where the video went.
private struct PlozziOSExternalPlaybackPlaceholder: View {
    let routeName: String?
    let isPictureInPicture: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: isPictureInPicture ? "pip" : "airplayvideo")
                .font(.system(size: 52, weight: .light))
            Text(title)
                .font(.title3.weight(.semibold))
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .plozzForeground(.secondary)
            }
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Opaque on purpose. The shared player keeps rendering its subtitle
        // overlay against a black surface, and those cues are meaningless here
        // while the frames they belong to are on another screen, so this covers
        // them rather than letting them float over an empty rectangle.
        .background(Color.black)
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var title: LocalizedStringResource {
        if isPictureInPicture { return "Playing in Picture in Picture" }
        if let routeName { return "Playing on \(routeName)" }
        return "Playing on AirPlay"
    }

    private var detail: LocalizedStringResource? {
        isPictureInPicture ? "Tap the window to bring playback back here." : nil
    }
}

struct PlozziOSAirPlayRouteButton: View {
    @Environment(\.playerTabletopControls) private var tabletop

    var body: some View {
        PlayerRoutePicker()
            .overlay {
                if tabletop {
                    Image(systemName: "airplayvideo")
                        .font(.title3)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .playerUtilityTile()
            .accessibilityLabel(Text(verbatim: "AirPlay"))
    }
}

private struct PlayerRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        // Surfaces Apple TV class receivers ahead of audio-only routes.
        view.prioritizesVideoDevices = true
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        // Keep the full native hit target without scaling its glyph to the tile.
        uiView.tintColor = context.environment.playerTabletopControls ? .clear : context.environment.playerControlTint
        uiView.activeTintColor = uiView.tintColor
    }
}

struct PlozziOSPlayerCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.headline)
        }
        .buttonStyle(PlayerGlassCircleButtonStyle(diameter: 44))
        .accessibilityLabel("Close player")
    }
}

/// Close, AirPlay and Picture in Picture — all leading.
///
/// The title moved out of here to sit above the scrub bar, matching tvOS, where
/// the name of what you are watching belongs with the timeline rather than in a
/// corner. Route and PiP join it on the left because they are the same class of
/// thing: WHERE this is playing, not what.
private struct PlozziOSPlayerTopBar: View {
    @Environment(\.playerTabletopControls) private var tabletop
    let subtitleLayout: SubtitleControlsLayout
    let externalDisplayActive: Bool
    let pictureInPictureAvailable: Bool
    let onTogglePictureInPicture: () -> Void
    let onClose: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: tabletop ? 8 : 12) {
            Group {
                if let onClose {
                    PlozziOSPlayerCloseButton(action: onClose)
                } else {
                    // The fullscreen host keeps Close mounted across player changes.
                    Color.clear.frame(width: tabletop ? 64 : 44, height: tabletop ? 54 : 44).allowsHitTesting(false)
                }
            }
            .reportSubtitleControlsFrame(in: subtitleLayout, region: .topControls)

            PlayerGlassControlGroup {
                PlozziOSAirPlayRouteButton()

                if pictureInPictureAvailable {
                    Button(action: onTogglePictureInPicture) {
                        Image(systemName: "pip.enter")
                            .font(.headline)
                    }
                    .buttonStyle(PlayerGlassCircleButtonStyle(diameter: 44))
                    .accessibilityLabel("Picture in Picture")
                }
            }
            .reportSubtitleControlsFrame(in: subtitleLayout, region: .topControls)

            if !tabletop { Spacer(minLength: 0) }
            if externalDisplayActive {
                Label("External display", systemImage: "display")
                    .font(.headline)
                    .frame(minHeight: 44)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: tabletop ? nil : .infinity, alignment: .topLeading)
    }
}

private extension View {
    /// Gives a transport glyph a real 44pt touch target.
    ///
    /// The sizing has to live on the button's LABEL. Applied to the `Button`
    /// itself, `.frame(minWidth: 44, minHeight: 44)` only enlarges the layout
    /// slot the button is centred in; the button stays as big as its label, which
    /// for these glyphs is around 20pt. The overlay puts a full-screen tap layer
    /// behind the controls to toggle them, so every tap that landed in the gap
    /// between the glyph and its 44pt slot fell through to that layer: pressing
    /// play or skip read as tapping off the controls and dismissed them, and the
    /// buttons appeared to do nothing. `contentShape` makes the padded area part
    /// of the label rather than empty space the tap passes through.
    func playerTransportGlyph(font: Font = .title3) -> some View {
        self
            .font(font)
            .foregroundStyle(.white)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

struct PlozziOSPlayerTransport<PlaybackControls: View>: View {
    let viewModel: PlayerViewModel
    let showsTransport: Bool
    let showsUpNext: Bool
    let playbackControls: PlaybackControls
    let timelineOnly: Bool
    let displayedSeconds: TimeInterval
    let isScrubbing: Bool
    let scrubPreviewImage: CGImage?
    let showsScrubPreview: Bool
    let pictureInPictureAvailable: Bool
    let onTogglePictureInPicture: () -> Void
    let onScrubChanged: (TimeInterval) -> Void
    let onScrubEditingChanged: (Bool) -> Void
    let onSkipBackward: () -> Void
    let onPlayPause: () -> Void
    let onSkipForward: () -> Void
    let supportsVideoZoom: Bool
    let hasVersions: Bool
    let menuPresentation: PlayerMenuPresentation
    @Binding var isCardOpen: Bool
    let onInteraction: () -> Void
    /// The full player bounds, not this bottom cluster's intrinsic size.
    let availableSize: CGSize
    var goBackPrompt: AnyView? = nil
    var tiled = false
    var onClose: (() -> Void)?
    var showsLevels = false
    var allowsTransportInput = true
    @Environment(\.playerTabletopControls) private var tabletop
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tileTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        return .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.14)),
            removal: .opacity.animation(.easeOut(duration: 0.08))
        )
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 16) {
            if showsUpNext, let info = viewModel.controls.upNextCard.info {
                if showsTransport && !timelineOnly {
                    playbackControls
                        .reportSubtitleControlsFrame(in: viewModel.controls.subtitleLayout, region: .transport)
                        .frame(maxWidth: .infinity)
                }

                PlozziOSUpNextCard(
                    info: info,
                    artworkPolicy: viewModel.controls.artworkPolicy,
                    onPlay: { viewModel.selectUpNextCard() },
                    onDismiss: { viewModel.dismissUpNextCard() }
                )
                .reportSubtitleControlsFrame(in: viewModel.controls.subtitleLayout, region: .card)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .playerUpNextCorner(resting: !showsTransport)
            }

            if showsTransport {
                transportControls
            }
        }
        .frame(maxWidth: .infinity, alignment: .bottom)
    }

    private var showsHeader: Bool {
        showsTransport && !timelineOnly && (tiled || !isCardOpen)
    }

    private var placesGoBackInHeader: Bool {
        showsHeader && !tiled && availableSize.width > availableSize.height && goBackPrompt != nil
    }

    private var transportControls: some View {
        VStack(spacing: 0) {
            if !placesGoBackInHeader, let goBackPrompt {
                goBackPrompt.padding(.bottom, 8)
            }
            HStack(alignment: tiled ? .center : .bottom, spacing: tiled ? 8 : 16) {
                if tiled {
                    PlozziOSPlayerTopBar(
                        subtitleLayout: viewModel.controls.subtitleLayout,
                        externalDisplayActive: false, pictureInPictureAvailable: pictureInPictureAvailable,
                        onTogglePictureInPicture: onTogglePictureInPicture, onClose: onClose
                    )
                }
                // Episode line ABOVE the title, matching `titleBlock` on tvOS:
                // "S1, E2 · Episode Title" reads as a qualifier of the series
                // name, so it belongs above the thing it qualifies. This had the
                // two the other way round.
                VStack(alignment: .leading, spacing: 1) {
                    if let session = viewModel.cinemaSession, !PlayerTouchLayout.usesCompactTitle(in: availableSize) {
                        Text(session.transportCaption)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                            .accessibilityIdentifier("player-cinema-position")
                    } else if !viewModel.controls.subtitle.isEmpty, !PlayerTouchLayout.usesCompactTitle(in: availableSize) {
                        Text(viewModel.controls.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                    title
                        .font(PlayerTouchLayout.usesCompactTitle(in: availableSize) ? .headline : .title3.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .padding(.horizontal, tiled ? 16 : 0)
                .frame(maxWidth: tiled ? .infinity : nil, minHeight: tiled ? 54 : nil, alignment: .leading)
                .background {
                    if tiled { Color.clear.playerPanelBackground(cornerRadius: 16) }
                }
                .reportSubtitleControlsFrame(
                    in: viewModel.controls.subtitleLayout, region: .title,
                    isVisible: showsHeader
                )
                .frame(maxWidth: placesGoBackInHeader ? .infinity : nil, alignment: .leading)

                if placesGoBackInHeader, let goBackPrompt {
                    goBackPrompt
                } else if !tiled {
                    Spacer(minLength: 12)
                }

                trackControls
                    .reportSubtitleControlsFrame(
                        in: viewModel.controls.subtitleLayout, region: .trackControls,
                        isVisible: showsHeader
                    )
                    .frame(maxWidth: placesGoBackInHeader ? .infinity : nil, alignment: .trailing)
            }
            .foregroundStyle(.white)
            .playerCameraSafeRow()
            .playerTouchChromeHidden(!showsHeader)

            if !tiled || !isCardOpen {
                if tiled {
                    playbackControls
                        .tabletopLevels(enabled: showsLevels)
                        .allowsHitTesting(allowsTransportInput)
                        .reportSubtitleControlsFrame(in: viewModel.controls.subtitleLayout, region: .centerTransport)
                        .padding(.top, 8)
                        .transition(tileTransition)
                }
                timeline.transition(tiled ? tileTransition : .opacity)
            }

            PlayerTouchCardStrip(
                model: viewModel.controls,
                availableSize: availableSize,
                isCardOpen: $isCardOpen,
                player: viewModel,
                onRestart: { viewModel.requestSeek(to: 0, origin: "restart", undo: .largeJump) },
                onNextEpisode: { viewModel.playNextEpisode() },
                onPreviousEpisode: {
                    if let previous = viewModel.previousEpisode {
                        viewModel.playEpisode(previous)
                    }
                }
            )
            .playerTouchChromeHidden(timelineOnly)
        }
        .reportSubtitleControlsFrame(
            in: viewModel.controls.subtitleLayout, region: .transport, isVisible: showsHeader
        )
    }

    private var timeline: some View {
        let visible = showsTransport && !isCardOpen
        return PlozziOSPlayerTimeline(
            model: viewModel.controls, displayedSeconds: displayedSeconds, isScrubbing: isScrubbing,
            onScrubChanged: onScrubChanged, onScrubEditingChanged: onScrubEditingChanged,
            onInteraction: onInteraction
        )
            .playerTimelineTile(tabletop: tabletop, scrubbing: tiled && isScrubbing)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("player-timeline")
            .reportSubtitleControlsFrame(
                in: viewModel.controls.subtitleLayout, region: .timeline,
                isVisible: visible
            )
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            .overlay(alignment: .bottom) {
                if isScrubbing, showsScrubPreview {
                    PlayerTouchScrubPreview(image: scrubPreviewImage, availableSize: availableSize)
                        .padding(.bottom, tiled ? 88 : PlayerTouchLayout.timelineRowHeight + 12)
                }
            }
            .playerCameraSafeTimeline()
    }

    @ViewBuilder private var title: some View {
        if let session = viewModel.cinemaSession, PlayerTouchLayout.usesCompactTitle(in: availableSize) {
            (Text(session.transportCaption) + Text(verbatim: " · ") + Text(verbatim: viewModel.controls.title))
                .accessibilityIdentifier("player-cinema-position")
        } else {
            Text(viewModel.controls.title)
        }
    }

    /// One named-options menu leaves the title room in portrait.
    @ViewBuilder
    private var trackControls: some View {
        // Opacity alone leaves native glass children exposed to accessibility.
        if !showsHeader {
            trackControlGroup.hidden()
        } else {
            trackControlGroup
        }
    }

    private var trackControlGroup: some View {
        let item = viewModel.currentPlaybackItem
        return PlayerMoreMenuButton(
            model: viewModel.controls,
            availability: .init(
                maximumSpeed: viewModel.maximumPlaybackSpeed, video: supportsVideoZoom,
                quality: viewModel.streamingQualityAvailable ? viewModel.streamingOptions?.quality : nil,
                qualitySupport: viewModel.streamingQualitySupport,
                versions: hasVersions, disc: .init(player: viewModel)
            ),
            presentation: menuPresentation,
            layout: .init(size: availableSize),
            actions: menuActions(for: item)
        )
        .accessibilityIdentifier("player-track-controls")
    }

    private func menuActions(for item: MediaItem?) -> PlayerMoreMenuActions {
        var actions = PlayerMoreMenuActions()
        let cinema = viewModel.cinemaSession?.actions
        actions.cinema = cinema
        actions.isCurrent = {
            viewModel.cinemaSession?.actions === cinema
                && (viewModel.cinemaSession == nil || viewModel.cinemaSession?.player === viewModel)
                && viewModel.currentPlaybackItem?.id == item?.id
                && viewModel.currentPlaybackItem?.sourceAccountID == item?.sourceAccountID
                && viewModel.currentPlaybackItem?.selectedVersionID == item?.selectedVersionID
        }
        actions.selectAudio = { viewModel.selectAudioOption(id: $0); onInteraction() }
        actions.selectSubtitle = { viewModel.selectSubtitleOption(id: $0); onInteraction() }
        actions.setDialogueEnhancement = { viewModel.setDialogEnhanceEnabled($0); onInteraction() }
        actions.setVolumeBoost = { viewModel.setVolumeBoost($0, replacingSpatialAudio: $1); onInteraction() }
        actions.setSpeed = { viewModel.setPlaybackSpeed($0); onInteraction() }
        actions.setQuality = { quality in
            guard viewModel.streamingQualityAvailable, var options = viewModel.streamingOptions,
                  viewModel.streamingQualitySupport.validationMessage(for: quality) == nil else { return }
            options.quality = quality
            viewModel.changeStreamingOptions(options)
            onInteraction()
        }
        actions.setDolbyVisionFELConversion = { viewModel.setDolbyVisionFELConversion($0); onInteraction() }
        actions.setVideoUpscaling = { viewModel.setVideoUpscaling($0); onInteraction() }
        return actions
    }

}

struct PlozziOSPlayerTimeline: View {
    let model: PlayerControlsModel
    let displayedSeconds: TimeInterval
    let isScrubbing: Bool
    let onScrubChanged: (TimeInterval) -> Void
    let onScrubEditingChanged: (Bool) -> Void
    let onInteraction: () -> Void

    var body: some View {
        PlayerClockTimeline(model: model, enabled: model.timelineClock.isEnabled) { clock in
            let visibleClock = isScrubbing ? nil : clock
            let durationTime = playbackTime(model.timelineDuration)
            HStack(spacing: 4) {
                timeButton(
                    Text(verbatim: visibleClock?.current ?? playbackTime(displayedSeconds)),
                    layoutText: Text(verbatim: durationTime),
                    samples: (clock?.currentWidthSamples ?? []).map { Text(verbatim: $0) },
                    label: visibleClock != nil ? "Current time" : "Elapsed time",
                    identifier: "player-timeline-current-time", alignment: .leading
                )
                PlayerTouchScrubBar(
                    currentSeconds: displayedSeconds, duration: model.timelineDuration,
                    bufferedFraction: model.bufferedFraction, segments: model.skipSegments.segments,
                    clipDurations: model.timelineClipDurations,
                    onScrub: onScrubChanged, onScrubbingChanged: onScrubEditingChanged
                )
                .accessibilityLabel("Playback position")
                .accessibilityIdentifier("player-timeline-scrubber")
                timeButton(
                    visibleClock.map { $0.end.map { Text($0) } ?? Text(verbatim: "--:--") }
                        ?? Text(verbatim: "-\(playbackTime(max(model.timelineDuration - displayedSeconds, 0)))"),
                    layoutText: Text(verbatim: "-\(durationTime)"),
                    samples: (clock?.endWidthSamples ?? []).map { Text($0) },
                    label: visibleClock != nil ? "Estimated end time" : "Remaining time",
                    identifier: "player-timeline-end-time", alignment: .trailing
                )
            }
        }
    }

    private func timeButton(
        _ text: Text, layoutText: Text, samples: [Text], label: LocalizedStringResource, identifier: String,
        alignment: Alignment
    ) -> some View {
        Button {
            guard !isScrubbing else { return }
            model.timelineClock.isEnabled.toggle()
            onInteraction()
        } label: {
            ZStack {
                layoutText.hidden()
                ForEach(samples.indices, id: \.self) { index in
                    samples[index].hidden()
                }
            }
            .accessibilityHidden(true)
            .overlay(alignment: alignment) {
                text
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .font(.caption.monospacedDigit())
            .fixedSize()
            .frame(minWidth: 44, minHeight: 44, alignment: alignment)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!isScrubbing)
        .accessibilityRespondsToUserInteraction(!isScrubbing)
        .accessibilityLabel(Text(label))
        .accessibilityValue(text)
        .accessibilityHint("Switch between playback and clock times")
        .accessibilityIdentifier(identifier)
    }

    func playbackTime(_ seconds: TimeInterval) -> String {
        let rounded = seconds.rounded()
        let duration = model.timelineDuration.rounded()
        guard seconds.isFinite, seconds >= 0, rounded < Double(Int.max),
              duration.isFinite, duration >= 0, duration < Double(Int.max) else { return "--:--" }
        let total = Int(rounded)
        let hours = total / 3_600
        let durationHours = Int(duration) / 3_600
        let minutes = (total % 3_600) / 60
        let remainder = total % 60
        if durationHours > 0 || hours > 0 {
            return String(format: "%0*ld:%02ld:%02ld", String(durationHours).count, hours, minutes, remainder)
        }
        return String(format: "%02ld:%02ld", minutes, remainder)
    }
}


/// The skip-back / skip-forward glyph: a ring that spins one full turn per
/// press, with the interval stationary inside it.
///
/// Composed rather than using `gobackward.10` and friends, for two reasons. The
/// composite symbols bake the number into the artwork, so rotating one rotates
/// the number with it — and Apple only ships numbered variants for 5, 10, 15,
/// 30, 45, 60, 75 and 90. Interpolating the raw value into a symbol name, which
/// is what this used to do, produced `gobackward.1` for a one-second interval:
/// not a symbol, so the button rendered as nothing at all. Drawing the ring and
/// the number separately supports every interval by construction.
private struct PlozziOSSkipGlyph: View {
    enum Direction { case backward, forward }

    let seconds: Int
    let direction: Direction
    let size: CGFloat
    /// Signed whole turns. The rotation follows the skip: back winds
    /// anticlockwise, forward clockwise.
    let turns: Int

    /// Where the circle's centre sits inside the glyph's bounding box.
    ///
    /// Not the box's centre, and that is the whole difficulty: the arrowhead
    /// protrudes above the circle, so the box is taller than the circle by that
    /// protrusion and its top edge is the arrowhead's tip. The circle's centre
    /// therefore sits half the protrusion BELOW the box's centre — and rotating
    /// about the box's centre swung the ring through a small arc rather than
    /// turning it in place, which is the bob. Fitting the glyph to a square frame
    /// fixed the text-metrics half of this; the asymmetry is the other half, and
    /// no amount of framing removes it.
    private static let ringCentre = UnitPoint(x: 0.5, y: 0.54)

    var body: some View {
        ZStack {
            // Sized as an IMAGE, not as text.
            //
            // A symbol laid out with `.font` gets text metrics — the box it
            // occupies includes descender space the glyph does not use, so its
            // centre sits below the ring's. Rotating about that point swung the
            // ring through a small arc instead of spinning it in place, which
            // read as the arrow bobbing up and down. Resizing to a square frame
            // makes the glyph's own bounds the frame, so its centre and the
            // rotation anchor are the same point.
            Image(systemName: direction == .backward ? "gobackward" : "goforward")
                .resizable()
                .scaledToFit()
                .fontWeight(.regular)
                .frame(width: size, height: size)
                .rotationEffect(.degrees(Double(turns) * 360), anchor: Self.ringCentre)
                // Keyed to the running total, so a press mid-spin extends the
                // turn rather than snapping back and starting over.
                .animation(.easeInOut(duration: 0.45), value: turns)

            // Deliberately outside the rotation. The ring is the thing that
            // moves; a number that spun with it would be unreadable at exactly
            // the moment it is being checked.
            Text(verbatim: "\(seconds)")
                // Proportional to the ring, matching how Apple's own composite
                // glyphs scale their numerals.
                .font(.system(size: size * 0.42, weight: .semibold))
                // The ring is not vertically symmetric — its opening and
                // arrowhead sit at the top — so the space the numeral occupies
                // is centred a little below the circle's own centre.
                .offset(y: size * 0.06)
        }
    }
}

private struct PlozziOSSubtitleOptionsSheet: View {
    enum Mode { case advanced, search }
    @Environment(\.dismiss) private var dismiss
    let viewModel: PlayerViewModel
    let mode: Mode

    var body: some View {
        NavigationStack {
            Form {
                if mode == .advanced {
                    secondaryTracks
                    PlozziOSPlaybackSyncControls(viewModel: viewModel, includesAudio: false)
                    appearance
                } else {
                    remoteSearch
                }
            }
            .navigationTitle(Text(mode == .search ? LocalizedStringResource("Search for Subtitles") : "Subtitles"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .accessibilityIdentifier(mode == .search ? "player-subtitle-search-sheet" : "player-subtitle-advanced-sheet")
        .task {
            if mode == .search, viewModel.controls.subtitleDownload.canSearch,
               case .idle = viewModel.controls.subtitleDownload.state {
                viewModel.searchRemoteSubtitles()
            }
        }
    }

    @ViewBuilder
    private var secondaryTracks: some View {
        if let format = viewModel.controls.secondarySubtitleImagePrimaryFormat {
            Section("Second Track") {
                Text("Unavailable with \(format) image subtitles.")
                    .plozzForeground(.secondary)
            }
        } else if !viewModel.controls.secondarySubtitleOptions.isEmpty {
            Section("Second Track") {
                ForEach(viewModel.controls.secondarySubtitleOptions) { option in
                    Button {
                        viewModel.selectSecondarySubtitleOption(id: option.id)
                    } label: {
                        HStack {
                            option.title
                            Spacer()
                            if option.isSelected {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }

                if let statusText = secondaryStatusText {
                    Text(statusText)
                        .font(.caption)
                        .plozzForeground(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var appearance: some View {
        if viewModel.controls.subtitleStyleAdjustable {
            Section("Appearance") {
                NavigationLink {
                    MobileSubtitleStyleEditor(viewModel: .init(player: viewModel))
                } label: {
                    if viewModel.controls.secondarySubtitleImagePrimaryFormat != nil {
                        Text("Position")
                    } else {
                        LabeledContent {
                            viewModel.controls.subtitleStyle.fontDisplayName
                        } label: {
                            Text("Style")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var remoteSearch: some View {
        if viewModel.controls.subtitleDownload.canSearch {
            Section("Find More") {
                switch viewModel.controls.subtitleDownload.state {
                case .idle:
                    searchButton
                case .searching:
                    HStack {
                        ProgressView()
                        Text("Searching…")
                    }
                case let .results(results):
                    ForEach(results) { subtitle in
                        Button {
                            viewModel.downloadAndLoadRemoteSubtitle(subtitle)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(subtitle.name)
                                HStack(spacing: 8) {
                                    Text(remoteSubtitleDetails(subtitle))
                                        .font(.caption)
                                        .plozzForeground(.secondary)
                                    SubtitleFileMatchBadge(isHashMatch: subtitle.isHashMatch)
                                }
                            }
                        }
                    }
                    searchButton
                case .empty:
                    Text("No matching subtitles were found.")
                        .plozzForeground(.secondary)
                    searchButton
                case .downloading:
                    HStack {
                        ProgressView()
                        Text("Adding subtitle…")
                    }
                case .added:
                    Label("Subtitle added", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    searchButton
                case .failed:
                    Text("Subtitle search failed.")
                        .foregroundStyle(.red)
                    searchButton
                case .unavailable(let message):
                    Text(message).foregroundStyle(.red)
                    searchButton
                }
            }
        }
    }

    private var searchButton: some View {
        Button("Search for Subtitles", systemImage: "magnifyingglass") {
            viewModel.searchRemoteSubtitles()
        }
    }

    private var secondaryStatusText: LocalizedStringResource? {
        switch viewModel.controls.secondarySubtitleStatus {
        case .idle:
            return nil
        case .loading:
            return LocalizedStringResource("Loading second subtitle…")
        case let .loaded(cueCount):
            guard cueCount == 0 else { return nil }
            return LocalizedStringResource("The selected track contains no cues.")
        case .unavailable:
            return LocalizedStringResource("The selected second subtitle could not be loaded.")
        }
    }

    private func remoteSubtitleDetails(_ subtitle: RemoteSubtitle) -> String {
        [
            subtitle.language?.uppercased(),
            subtitle.format?.uppercased(),
            subtitle.providerName,
            subtitle.isForced ? "Forced" : nil,
            subtitle.isHearingImpaired ? "SDH" : nil
        ]
        .compactMap { $0 }
        .joined(separator: " • ")
    }
}

private struct PlozziOSPlaybackSpeedSheet: View {
    @Environment(\.dismiss) private var dismiss
    let viewModel: PlayerViewModel

    var body: some View {
        NavigationStack {
            Form {
                Section("Fine Control") {
                    Slider(
                        value: Binding(
                            get: { viewModel.controls.playbackSpeed },
                            set: { viewModel.setPlaybackSpeed($0) }
                        ),
                        in: 0.25...max(0.25, viewModel.maximumPlaybackSpeed),
                        step: 0.05
                    )
                    Text(
                        viewModel.controls.playbackSpeed,
                        format: .number.precision(.fractionLength(2))
                    )
                    .monospacedDigit()
                    .frame(maxWidth: .infinity)
                }

                Section("Presets") {
                    ForEach(PlayerMoreMenu.speedPresets.filter { $0 <= viewModel.maximumPlaybackSpeed }, id: \.self) { rate in
                        Button {
                            viewModel.setPlaybackSpeed(rate)
                        } label: {
                            HStack {
                                Text(verbatim: "\(rate.formatted(.number))×")
                                Spacer()
                                if abs(viewModel.controls.playbackSpeed - rate) < 0.01 {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Playback Speed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct PlozziOSPlaybackSyncControls: View {
    let viewModel: PlayerViewModel
    var includesAudio = true
    var includesSubtitles = true
    private var audioAdjustment: PlayerAudioSyncEditor { viewModel.controls.audioSyncAdjustment }

    private var audioDelay: TimeInterval { audioAdjustment.value ?? viewModel.controls.audioDelaySeconds }

    var body: some View {
        Group {
            if includesAudio, viewModel.controls.engineCapabilities.contains(.audioDelay) {
                Section("Audio Delay") {
                    Stepper(
                        value: Binding(
                            get: { audioDelay },
                            set: changeAudioDelay
                        ),
                        in: PlayerControlsModel.audioDelayRange,
                        step: PlayerAudioSyncAdjustment.step,
                        onEditingChanged: { editing in
                            if editing { audioAdjustment.beginEditing() }
                            else { audioAdjustment.endEditing(commit: viewModel.setAudioDelay) }
                        }
                    ) {
                        Text(audioDelay,
                             format: .number.precision(.fractionLength(2)))
                            + Text(" s")
                    }
                    .accessibilityLabel("Audio Delay")
                    .accessibilityIdentifier("player-audio-delay")
                    Text(PlayerControlsModel.audioSyncHint(for: audioDelay)).plozzForeground(.secondary)
                    Button("Reset") {
                        audioAdjustment.cancel()
                        changeAudioDelay(0)
                    }
                        .disabled(audioDelay == 0)
                }
                .onDisappear { audioAdjustment.cancel() }
            }

            if includesSubtitles, viewModel.controls.subtitleDelayAdjustable {
                Section("Subtitle Delay") {
                    Slider(
                        value: Binding(
                            get: { viewModel.controls.subtitleDelaySeconds },
                            set: { viewModel.setSubtitleDelay($0) }
                        ),
                        in: -2...2,
                        step: 0.05
                    )
                    .accessibilityLabel("Subtitle Delay")
                    .accessibilityIdentifier("player-subtitle-delay")
                    Text(
                        viewModel.controls.subtitleDelaySeconds,
                        format: .number.precision(.fractionLength(2))
                    )
                    .plozzForeground(.secondary)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            audioAdjustment.cancel()
        }
        .onChange(of: viewModel.controls.infoCard.sourceItemID) { _, _ in audioAdjustment.cancel() }
        .onChange(of: viewModel.controls.infoCard.sourceAccountID) { _, _ in audioAdjustment.cancel() }
    }

    private func changeAudioDelay(_ value: TimeInterval) {
        audioAdjustment.change(to: value, current: viewModel.controls.audioDelaySeconds,
                               applyLive: viewModel.setAudioDelayLive, commit: viewModel.setAudioDelay)
    }
}

private struct PlozziOSAudioSyncSheet: View {
    let viewModel: PlayerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                PlozziOSPlaybackSyncControls(viewModel: viewModel, includesSubtitles: false)
            }
            .navigationTitle("Audio Sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct PlozziOSUpNextCard: View {
    let info: UpNextInfo
    let artworkPolicy: ArtworkPresentationPolicy
    let onPlay: () -> Void
    let onDismiss: () -> Void
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var artworkHeight = 60.0

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onPlay) {
                HStack(spacing: 12) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        thumbnail
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        info.eyebrow
                            .font(.caption.weight(.heavy))
                            .tracking(1)
                            .textCase(.uppercase)
                            .foregroundStyle(Color.primary.opacity(0.65))
                        info.showName
                            .font(.headline)
                            .lineLimit(2)
                        if let metaLine = info.metaLine {
                            Text(metaLine)
                                .font(.caption)
                                .foregroundStyle(Color.primary.opacity(0.75))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding([.leading, .vertical], metrics.cardInset)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player-up-next")

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss Up Next")
            .padding(.trailing, metrics.cardInset)
        }
        .frame(maxWidth: 460)
        .foregroundStyle(Color.primary)
        .playerPanelBackground(cornerRadius: metrics.landscapeCardCornerRadius)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player-up-next-card")
    }

    private var thumbnail: some View {
        Color.clear
            .frame(width: artworkHeight * 16 / 9)
            .frame(minHeight: artworkHeight, maxHeight: .infinity)
            .overlay {
                info.thumbnail(policy: artworkPolicy) {
                    ZStack {
                        Rectangle().fill(Color.primary.opacity(0.08))
                        Image(systemName: "play.rectangle.fill")
                            .foregroundStyle(Color.primary.opacity(0.35))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: metrics.landscapeArtworkCornerRadius))
            .blur(radius: info.blurThumbnail ? 18 : 0)
            .clipShape(RoundedRectangle(cornerRadius: metrics.landscapeArtworkCornerRadius))
            .accessibilityHidden(true)
    }
}
#endif

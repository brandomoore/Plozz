#if os(tvOS) && canImport(SwiftUI) && canImport(AVFoundation)
import SwiftUI
import CoreModels
import CoreUI
#if canImport(UIKit)
import UIKit
#endif

public struct NowPlayingView: View {
    @Environment(\.transientStatusPresenter) private var statusPresenter
    @Bindable var controller: AudioPlaybackController
    var appTheme: AppTheme = .system
    let musicPlayer: MusicPlayerSettingsModel

    public init(
        controller: AudioPlaybackController,
        appTheme: AppTheme = .system,
        musicPlayer: MusicPlayerSettingsModel
    ) {
        self.controller = controller
        self.appTheme = appTheme
        self.musicPlayer = musicPlayer
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var scrubModel = MusicScrubModel()
    #if canImport(UIKit)
    @State private var wakeLease = DisplayWakeLease()
    #endif

    @State private var artworkPalette: [Color] = []

    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var focusTask: Task<Void, Never>?

    @State private var scrubFocusable = false

    @State private var transportFocusable = true

    @State private var revealCatcherMounted = false

    @State private var controlsSliding = false

    @State private var bottomBarHeight: CGFloat = 0

    @State private var titleIndicatorInset: CGFloat = 0

    private enum Focus: Hashable {
        case playPause, shuffle, previous, next, repeatMode, lyrics, revealCatcher
    }
    @FocusState private var focus: Focus?

    /// Removing the focused catcher can make tvOS choose the first available control despite a
    /// default focus or explicit assignment. Reset the scope to apply the default.
    @Namespace private var controlsFocusScope
    @Environment(\.resetFocus) private var resetFocus

    private static let controlsAutoHideDelay: TimeInterval = 5

    @AppStorage(MusicLyricsPreference.storageKey) private var lyricsEnabled = MusicLyricsPreference.defaultEnabled

    private var showTrackDetails: Bool { musicPlayer.showTrackDetails }

    private var playerAppearance: MusicPlayerAppearance { musicPlayer.appearance }
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled

    @State private var latchedShowsLyricsPanel: Bool?

    @State private var pendingCollapse: Task<Void, Never>?

    private static let noLyricsDwell: Duration = .milliseconds(1500)

    private var showsLyricsPanel: Bool {
        latchedShowsLyricsPanel ?? (lyricsEnabled && controller.lyricsState.hasLyrics)
    }

    private func updateLyricsPanelLatch() {
        pendingCollapse?.cancel()
        pendingCollapse = nil
        guard lyricsEnabled else {
            latchedShowsLyricsPanel = false
            return
        }
        switch controller.lyricsState {
        case .loaded:
            latchedShowsLyricsPanel = true
        case .unavailable:
            if latchedShowsLyricsPanel == true {
                pendingCollapse = Task { @MainActor in
                    try? await Task.sleep(for: Self.noLyricsDwell)
                    guard !Task.isCancelled else { return }
                    if case .unavailable = controller.lyricsState, lyricsEnabled {
                        latchedShowsLyricsPanel = false
                    }
                    pendingCollapse = nil
                }
            } else {
                latchedShowsLyricsPanel = false
            }
        case .idle, .silent:
            latchedShowsLyricsPanel = false
        case .loading:
            break
        }
    }

    public var body: some View {
        ZStack {
            background

            PlaybackClock(controller: controller, model: scrubModel)

            mainContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 80)
                .padding(.top, 60)
                .padding(.bottom, controlsVisible ? bottomBarHeight : 0)

            bottomControls
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(controlsVisible)
                .disabled(!transportFocusable)
                .defaultFocus($focus, .playPause)
                .focusScope(controlsFocusScope)

            if revealCatcherMounted {
                NowPlayingRevealSurface { reveal in
                    switch reveal {
                    case .horizontal: showControls(preferScrubber: true)
                    case .vertical: showControls(preferScrubber: false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .focused($focus, equals: .revealCatcher)
            }

            if let statusPresenter {
                TransientStatusView(
                    presenter: statusPresenter,
                    placement: .musicTransport,
                    palette: isLightPlayer ? .light : .dark
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, bottomBarHeight + 20)
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.86), value: controlsVisible)
        .onChange(of: controlsVisible) { _, _ in
            controlsSliding = true
            Task {
                try? await Task.sleep(nanoseconds: 650_000_000)
                controlsSliding = false
            }
        }
        .onPreferenceChange(BottomBarHeightKey.self) { height in
            bottomBarHeight = height
        }
        .onAppear {
            syncScrubModel()
            setIdleTimerDisabled(true)
            showControls()
            updateLyricsPanelLatch()
        }
        .onDisappear {
            setIdleTimerDisabled(false)
            hideTask?.cancel()
            focusTask?.cancel()
        }
        .onChange(of: scrubModel.isScrubbing) { _, _ in scheduleHide() }
        .onChange(of: focus) { _, _ in
            if controlsVisible { scheduleHide() }
        }
        .task(id: "\(controller.currentTrack?.id ?? "")|\(artworkPolicy.forArea(.music).identity)") {
            await loadArtworkPalette()
        }
        .onChange(of: controller.lyricsState) { _, _ in updateLyricsPanelLatch() }
        .onChange(of: lyricsEnabled) { wasEnabled, isEnabled in
            updateLyricsPanelLatch()
            if isEnabled && !wasEnabled {
                controller.reloadCurrentTrackLyrics()
            }
        }
        .onExitCommand { dismiss() }
        .onPlayPauseCommand {
            controller.togglePlayPause()
            showControls()
        }
        .environment(\.colorScheme, isLightPlayer ? .light : .dark)
    }

    private var playerStyle: MusicPlayerAppearance {
        playerAppearance.resolved(
            palette: ThemePalette.palette(for: appTheme, systemColorScheme: systemColorScheme),
            gradientEnabled: gradientEnabled
        )
    }

    private var isLightPlayer: Bool { playerStyle == .light }

    private var mainContent: some View {
        HStack(alignment: .center, spacing: 56) {
            metaColumn
                .frame(maxWidth: showsLyricsPanel ? 620 : 760)
            if showsLyricsPanel {
                LyricsPanel(controller: controller, showTrackDetails: showTrackDetails)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.25), value: showsLyricsPanel)
    }

    /// Unlike a swipe, a directional press queues a focus move in the reveal pass. Keep the
    /// catcher as the sole candidate until that move resolves.
    private func showControls(preferScrubber: Bool = false) {
        controlsVisible = true
        transportFocusable = false
        scrubFocusable = false
        revealCatcherMounted = true
        focus = .revealCatcher
        focusTask?.cancel()
        focusTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard !Task.isCancelled, controlsVisible else { return }
            if preferScrubber {
                scrubFocusable = true
                revealCatcherMounted = false
                focus = nil
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard !Task.isCancelled, controlsVisible else { return }
                transportFocusable = true
            } else {
                transportFocusable = true
                revealCatcherMounted = false
                focus = .playPause
                resetFocus(in: controlsFocusScope)
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard !Task.isCancelled, controlsVisible else { return }
                focus = .playPause
                resetFocus(in: controlsFocusScope)
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, controlsVisible else { return }
                scrubFocusable = true
            }
        }
        scheduleHide()
    }

    private func collapseControls() {
        focusTask?.cancel()
        transportFocusable = false
        scrubFocusable = false
        revealCatcherMounted = true
        controlsVisible = false
        focus = .revealCatcher
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.controlsAutoHideDelay))
            guard !Task.isCancelled else { return }
            if scrubModel.isScrubbing {
                scheduleHide()
                return
            }
            collapseControls()
        }
    }

    private func setIdleTimerDisabled(_ disabled: Bool) {
        #if canImport(UIKit)
        wakeLease.keepAwake(disabled)
        #endif
    }

    private var metaColumn: some View {
        VStack(spacing: 32) {
            MusicArtworkImage(
                url: controller.currentTrack?.artworkURL,
                systemPlaceholder: "music.note",
                cornerRadius: 16,
                showsMediaEdge: false,
                asyncFallbackURL: trackFallback(controller.currentTrack),
                pinIdentity: controller.currentTrack.map(MusicArtworkFallback.trackIdentity)
            )
                .frame(width: 420, height: 420)
                .shadow(radius: 30)

            trackTextBlock
                .frame(height: showTrackDetails ? 236 : 156, alignment: .top)
                .frame(maxWidth: .infinity)
        }
    }

    private let nowPlayingIndicatorScale: CGFloat = 1.53
    private var nowPlayingIndicatorWidth: CGFloat { 26 * nowPlayingIndicatorScale }
    private var nowPlayingIndicatorHeight: CGFloat { 24 * nowPlayingIndicatorScale }

    private var nowPlayingTitleIndicator: some View {
        NowPlayingEqualizer(isAnimating: controller.isPlaying && !reduceMotion,
                            scale: nowPlayingIndicatorScale)
            .frame(width: nowPlayingIndicatorWidth)
            .offset(
                x: layoutDirection == .rightToLeft
                    ? -titleIndicatorInset
                    : titleIndicatorInset,
                y: 1
            )
            .opacity(controller.isPlaying ? 1 : 0)
            .animation(.easeInOut(duration: 0.3), value: controller.isPlaying)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var trackTextBlock: some View {
        let title = controller.currentTrack?.title ?? "Not Playing"
        return VStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                nowPlayingTitleIndicator
                Text(title)
                    .font(.system(size: 46, weight: .bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .shadow(color: .black.opacity(isLightPlayer ? 0 : 0.4), radius: 8, y: 2)
                    .modifier(MeasureFirstLineInset { inset in
                        if abs(inset - titleIndicatorInset) > 0.5 { titleIndicatorInset = inset }
                    })
                Color.clear
                    .frame(width: nowPlayingIndicatorWidth, height: nowPlayingIndicatorHeight)
                    .accessibilityHidden(true)
            }
            if let artist = controller.currentTrack?.artistName, !artist.isEmpty {
                Text(artist)
                    .font(.system(size: 26, weight: .medium))
                    .plozzForeground(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .shadow(color: .black.opacity(isLightPlayer ? 0 : 0.35), radius: 6, y: 2)
            }
            if showTrackDetails {
                let album = controller.currentTrack?.albumTitle ?? ""
                Text(album.isEmpty ? " " : album)
                    .font(.system(size: 18))
                    .plozzForeground(.tertiary)
                    .lineLimit(1)
                    .opacity(album.isEmpty ? 0 : 1)
                    .shadow(color: .black.opacity(isLightPlayer ? 0 : 0.3), radius: 5, y: 2)
                qualityBadge
            }
        }
    }

    private var bottomControls: some View {
        let slide = bottomBarHeight + 60
        let reveal = Animation.spring(response: 0.5, dampingFraction: 0.86)
        let buttonStagger = 0.07
        return VStack(spacing: 24) {
            scrubRow
                .offset(y: controlsVisible ? 0 : slide)
                .opacity(controlsVisible ? 1 : 0)
                .animation(reveal, value: controlsVisible)
            transportRow
                .offset(y: controlsVisible ? 0 : slide)
                .opacity(controlsVisible ? 1 : 0)
                .animation(reveal.delay(controlsVisible ? buttonStagger : 0), value: controlsVisible)
        }
        .padding(.horizontal, 80)
        .padding(.top, 48)
        .padding(.bottom, 56)
        .frame(maxWidth: .infinity)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: BottomBarHeightKey.self, value: proxy.size.height)
            }
        )
        .background(
            LinearGradient(
                colors: [.clear, (isLightPlayer ? Color.white : Color.black).opacity(0.55)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .offset(y: controlsVisible ? 0 : slide)
            .opacity(controlsVisible ? 1 : 0)
            .animation(reveal, value: controlsVisible)
        )
    }

    private func syncScrubModel() {
        scrubModel.duration = controller.duration
        if !scrubModel.isScrubbing { scrubModel.currentSeconds = controller.currentTime }
        scrubModel.onCommit = { target in
            Task { await controller.seek(to: target) }
        }
    }

    @ViewBuilder
    private var background: some View {
        if playerStyle == .artwork {
            LiquidArtworkBackground(palette: artworkPalette, animate: !reduceMotion, style: .dark)
        } else {
            playerStyle.neutralBackground.ignoresSafeArea()
        }
    }

    private func loadArtworkPalette() async {
        #if canImport(UIKit)
        guard let track = controller.currentTrack else {
            artworkPalette = []
            return
        }
        guard let selected = await MusicArtworkFallback.resolveTrack(
            track, policy: artworkPolicy.forArea(.music)
        ), !Task.isCancelled else {
            if !Task.isCancelled { artworkPalette = [] }
            return
        }
        let image = selected.image
        let colors = await Task.detached(priority: .utility) {
            ArtworkColorExtractor.palette(from: image, maxColors: 5)
        }.value
        guard !Task.isCancelled, controller.currentTrack?.id == track.id,
              controller.currentTrack?.sourceAccountID == track.sourceAccountID else { return }
        artworkPalette = colors
        #endif
    }

    @ViewBuilder
    private var qualityBadge: some View {
        Group {
            if let quality = controller.currentQuality {
                HStack(spacing: 5) {
                    if !quality.isDirectPlay || quality.detail == nil {
                        Text(quality.headline)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    if let detail = quality.detail {
                        Text(verbatim: detail)
                            .font(.system(size: 11))
                            .plozzForeground(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(qualityTint.opacity(0.6), lineWidth: 1))
                .foregroundStyle(qualityTint)
            }
        }
        .frame(height: 26)
        .padding(.top, 4)
    }

    private var qualityTint: Color {
        guard let quality = controller.currentQuality else { return .secondary }
        if !quality.isDirectPlay { return .orange }
        return quality.isLossless ? .green : .primary
    }

    private var scrubRow: some View {
        VStack(spacing: 10) {
            MusicScrubBar(model: scrubModel, suppressProgressAnimation: controlsSliding, isFocusable: scrubFocusable)
                .frame(height: 44)
            HStack {
                Text(MusicFormat.duration(scrubModel.displaySeconds))
                Spacer()
                Text(MusicFormat.duration(controller.duration))
            }
            .font(.caption.monospacedDigit())
            .plozzForeground(.secondary)
            .overlay {
                if let quality = controller.currentQuality {
                    MusicFormatBadge(quality: quality)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var transportRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: 28) {
                transportButton(
                    icon: "shuffle",
                    active: controller.isShuffled
                ) {
                    controller.toggleShuffle()
                    flashStatus(
                        icon: "shuffle",
                        text: shuffleStatusLabel(controller.isShuffled)
                    )
                }
                    .focused($focus, equals: .shuffle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 28) {
                transportButton(icon: "backward.end.fill") {
                    controller.previous()
                    if controller.hasActivePlayback { TouchFeedback.shared.emit(.impact) }
                }
                    .disabled(controller.step(.previous) == nil)
                    .focused($focus, equals: .previous)

                playPauseButton

                transportButton(icon: "forward.end.fill") {
                    controller.next()
                    if controller.hasActivePlayback { TouchFeedback.shared.emit(.impact) }
                }
                    .disabled(controller.step(.next) == nil)
                    .focused($focus, equals: .next)
            }

            HStack(spacing: 28) {
                transportButton(
                    icon: controller.repeatMode.symbol,
                    active: controller.repeatMode != .off
                ) {
                    controller.cycleRepeatMode()
                    let label = repeatStatusLabel(controller.repeatMode)
                    flashStatus(icon: label.icon, text: label.text)
                }
                    .focused($focus, equals: .repeatMode)

                lyricsToggleButton
                    .focused($focus, equals: .lyrics)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var playPauseButton: some View {
        Button {
            controller.togglePlayPause()
            scheduleHide()
        } label: {
            Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 46, weight: .semibold))
                .frame(width: 104, height: 104)
                .contentShape(Circle())
        }
        .musicGlassButton(prominent: true)
        .clipShape(Circle())
        .focused($focus, equals: .playPause)
    }

    /// A lookup while lyrics are disabled skips LRCLIB, so its negative result must not prevent
    /// the user from turning lyrics back on.
    private var lyricsToggleButton: some View {
        let hasLyrics = controller.lyricsState.hasLyrics
        let blocked = lyricsEnabled && !hasLyrics
        return transportButton(
            icon: "quote.bubble",
            active: lyricsEnabled && hasLyrics
        ) {
            lyricsEnabled.toggle()
        }
        .disabled(blocked)
        .opacity(blocked ? 0.4 : 1)
    }

    /// Switching button styles changes view identity and can drop tvOS focus, so change the
    /// tint instead.
    private func transportButton(
        icon: String,
        tint: Color = .primary,
        active: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            scheduleHide()
            action()
        } label: {
            Image(systemName: icon)
                .foregroundStyle(tint)
        }
        .musicGlassButton(prominent: false)
        .overlay(alignment: .bottom) { activeUnderline(active) }
    }

    @ViewBuilder
    private func activeUnderline(_ active: Bool) -> some View {
        Capsule(style: .continuous)
            .fill(Color.accentColor)
            .frame(width: 24, height: 4)
            .offset(y: 13)
            .opacity(active ? 1 : 0)
            .animation(.easeInOut(duration: 0.2), value: active)
    }

    private func repeatStatusLabel(_ mode: AudioPlaybackController.RepeatMode) -> (icon: String, text: LocalizedStringResource) {
        switch mode {
        case .off:
            return (
                "repeat",
                LocalizedStringResource(
                    "music.transport.repeatOff",
                    defaultValue: "Repeat Off",
                    comment: "Transient confirmation after turning music repeat off."
                )
            )
        case .all:
            return (
                "repeat",
                LocalizedStringResource(
                    "music.transport.repeatAll",
                    defaultValue: "Repeat All",
                    comment: "Transient confirmation after setting music to repeat the full queue."
                )
            )
        case .one:
            return (
                "repeat.1",
                LocalizedStringResource(
                    "music.transport.repeatOne",
                    defaultValue: "Repeat One",
                    comment: "Transient confirmation after setting music to repeat the current track."
                )
            )
        }
    }

    private func shuffleStatusLabel(_ enabled: Bool) -> LocalizedStringResource {
        enabled
            ? LocalizedStringResource(
                "music.transport.shuffleOn",
                defaultValue: "Shuffle On",
                comment: "Transient confirmation after turning music shuffle on."
            )
            : LocalizedStringResource(
                "music.transport.shuffleOff",
                defaultValue: "Shuffle Off",
                comment: "Transient confirmation after turning music shuffle off."
            )
    }

    private func flashStatus(icon: String, text: LocalizedStringResource) {
        statusPresenter?.present(
            icon: icon,
            text: text,
            placement: .musicTransport
        )
    }

    private func trackFallback(_ track: MusicTrack?) -> (@Sendable () async -> URL?)? {
        guard let track else { return nil }
        return MusicArtworkFallback.trackCover(
            title: track.title,
            album: track.albumTitle,
            artist: track.artistName
        )
    }
}

// MARK: - Lyrics panel

private struct LyricsPanel: View {
    let controller: AudioPlaybackController
    let showTrackDetails: Bool

    var body: some View {
        NowPlayingLyricsView(
            state: controller.lyricsState,
            currentTime: controller.currentTime,
            showTrackDetails: showTrackDetails
        )
    }
}

private struct PlaybackClock: View {
    let controller: AudioPlaybackController
    let model: MusicScrubModel

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onChange(of: controller.currentTime, initial: true) { _, time in
                model.duration = controller.duration
                if !model.isScrubbing { model.currentSeconds = time }
            }
            .onChange(of: controller.duration) { _, duration in
                model.duration = duration
            }
    }
}

struct NowPlayingLyricsView: View {
    let state: AudioPlaybackController.LyricsState
    let currentTime: TimeInterval
    let showTrackDetails: Bool
    @State private var appeared = false
    @State private var showLoadingChrome = false
    private static let loadingChromeDelay: Duration = .milliseconds(500)

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottomTrailing) {
                if showTrackDetails,
                   case let .loaded(lyrics) = state, let source = lyrics.source {
                    LyricsSourceBadge(source: source)
                        .padding(.trailing, 4)
                        .padding(.bottom, 4)
                }
            }
            .task(id: isLoadingState) {
                guard isLoadingState else {
                    showLoadingChrome = false
                    return
                }
                showLoadingChrome = false
                try? await Task.sleep(for: Self.loadingChromeDelay)
                guard !Task.isCancelled else { return }
                showLoadingChrome = true
            }
    }

    private var isLoadingState: Bool {
        switch state {
        case .idle, .loading: return true
        case .loaded, .unavailable, .silent: return false
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .idle, .loading, .silent:
            VStack(spacing: 18) {
                Spacer()
                if showLoadingChrome {
                    ProgressView()
                    Text("Searching for lyrics…")
                        .font(.system(size: 28, weight: .medium))
                        .plozzForeground(.secondary)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.2), value: showLoadingChrome)

        case .unavailable:
            VStack {
                Spacer()
                Text("No lyrics found")
                    .font(.system(size: 34, weight: .semibold))
                    .plozzForeground(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case let .loaded(lyrics):
            lyricsScroll(lyrics)
        }
    }

    private func lyricsScroll(_ lyrics: Lyrics) -> some View {
        let active = activeIndex(in: lyrics)
        let focus = focusIndex(in: lyrics)
        let highlight = Animation.spring(response: 0.55, dampingFraction: 0.85)
        return GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 52) {
                        Color.clear.frame(height: geo.size.height * 0.45)
                        ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                            Text(line.text.isEmpty ? " " : line.text)
                                .font(.system(size: 46, weight: .bold))
                                .foregroundStyle(.primary)
                                .opacity(opacity(forIndex: index, active: active))
                                .scaleEffect(index == active ? 1.06 : 1.0, anchor: .leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                                .animation(highlight, value: active)
                        }
                        Color.clear.frame(height: geo.size.height * 0.45)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, max(40, geo.size.width * 0.08))
                }
                .scrollDisabled(true)
                .mask(edgeFade)
                .opacity(appeared ? 1 : 0)
                .onChange(of: focus) { _, newIndex in
                    withAnimation(highlight) {
                        proxy.scrollTo(newIndex, anchor: .center)
                    }
                }
                .onAppear {
                    proxy.scrollTo(focus, anchor: .center)
                    withAnimation(.easeOut(duration: 0.5)) { appeared = true }
                }
                .onChange(of: geo.size.height) { _, _ in
                    proxy.scrollTo(focus, anchor: .center)
                }
            }
        }
    }

    private func focusIndex(in lyrics: Lyrics) -> Int {
        if let active = activeIndex(in: lyrics) { return active }
        if lyrics.isSynced,
           let upcoming = lyrics.lines.firstIndex(where: { ($0.start ?? .infinity) > currentTime }) {
            return upcoming
        }
        return 0
    }

    private var edgeFade: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0.0),
                .init(color: .black, location: 0.24),
                .init(color: .black, location: 0.76),
                .init(color: .clear, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func opacity(forIndex index: Int, active: Int?) -> Double {
        guard let active else { return 0.25 }
        return index == active ? 1.0 : 0.25
    }

    private static let lyricsLeadTime: TimeInterval = 0.3

    private func activeIndex(in lyrics: Lyrics) -> Int? {
        guard lyrics.isSynced else { return nil }
        let cue = currentTime + Self.lyricsLeadTime
        var match: Int?
        for (index, line) in lyrics.lines.enumerated() {
            guard let start = line.start else { continue }
            if start <= cue { match = index } else { break }
        }
        return match
    }
}

struct LyricsSourceBadge: View {
    let source: LyricsSource

    var body: some View {
        HStack(spacing: 6) {
            logo
            Text(source.displayName)
                .font(.caption.weight(.semibold))
        }
        .plozzForeground(.tertiary)
    }

    @ViewBuilder
    private var logo: some View {
        switch source {
        case .jellyfin:
            ProviderBrandMark(
                provider: .jellyfin,
                size: 16,
                showsBackground: false
            )
        case .emby:
            ProviderBrandMark(
                provider: .emby,
                size: 16,
                showsBackground: false
            )
        case .plex:
            ProviderBrandMark(
                provider: .plex,
                size: 16,
                showsBackground: false
            )
        case .lrclib:
            Image(systemName: "quote.bubble.fill")
                .font(.system(size: 13))
                .frame(width: 16, height: 16)
        }
    }
}

private extension View {
    @ViewBuilder
    func musicGlassButton(prominent: Bool) -> some View {
        if #available(tvOS 26.0, *) {
            if prominent {
                buttonStyle(.glassProminent)
            } else {
                buttonStyle(.glass)
            }
        } else {
            if prominent {
                buttonStyle(.borderedProminent)
            } else {
                buttonStyle(.bordered)
            }
        }
    }
}

private struct BottomBarHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct MeasureFirstLineInset: ViewModifier {
    let onMeasure: (CGFloat) -> Void

    func body(content: Content) -> some View {
        if #available(tvOS 18.0, *) {
            content.textRenderer(FirstLineInsetRenderer(onMeasure: onMeasure))
        } else {
            content
        }
    }
}

@available(tvOS 18.0, *)
private struct FirstLineInsetRenderer: TextRenderer {
    let onMeasure: (CGFloat) -> Void

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        if let firstLine = layout.first {
            let inset = firstLine.typographicBounds.rect.minX
            DispatchQueue.main.async { onMeasure(max(0, inset)) }
        }
        for line in layout {
            context.draw(line)
        }
    }
}
#endif

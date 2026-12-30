#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit
import CoreUI
import CoreModels

public extension CinemaPreviewSession {
    var transportCaption: LocalizedStringResource {
        if current?.isTrailer == true {
            return LocalizedStringResource(
                "Trailer \(index + 1, format: .number) of \(count, format: .number)",
                comment: "Player position: the current trailer number followed by the total number of clips."
            )
        }
        return "\(index + 1) of \(count)"
    }

    var advertisedTitle: MediaItem? {
        guard let current, current.isTrailer else { return nil }
        return current.advertised
    }

    internal var cinemaActionTitle: LocalizedStringResource {
        if let next { return next.isTrailer && current?.isTrailer == true ? "Next Trailer" : "Next" }
        return current?.isTrailer == true ? "Skip Trailer" : "Skip"
    }
}

struct PlayerCinemaButtons: View {
    let session: CinemaPreviewSession
    let focus: FocusState<PlayerControls.FocusSlot?>.Binding
    var entryTarget: PlayerControls.FocusSlot?

    var body: some View {
        #if os(iOS)
        PlayerGlassControlGroup {
            ViewThatFits(in: .horizontal) {
                buttons(compact: false).labelStyle(.titleAndIcon)
                buttons(compact: true).labelStyle(.titleAndIcon)
                buttons(compact: true).labelStyle(.titleOnly)
                buttons(compact: false).labelStyle(.iconOnly)
            }
            .buttonStyle(CinemaTransportButtonStyle())
        }
        #else
        buttons(compact: false)
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .playerGlassButton(prominent: false)
        #endif
    }

    private func buttons(compact: Bool) -> some View {
        HStack(spacing: 12) {
            Button(action: session.skip) {
                Label {
                    if compact && session.next != nil {
                        Text("Next")
                    } else {
                        Text(session.cinemaActionTitle)
                    }
                } icon: {
                    Image(systemName: "forward.end.fill")
                }
            }
            .accessibilityLabel(Text(session.cinemaActionTitle))
            .accessibilityIdentifier("player-cinema-skip")
            .focused(focus, equals: .skipPreview)
            .disabled(entryTarget != nil && entryTarget != .skipPreview)
            if session.next != nil {
                Button(action: session.playFeature) {
                    Label("Skip All", systemImage: "forward.fill")
                }
                .accessibilityHint(session.isEpisode ? Text("Starts your episode.") : Text("Starts your movie."))
                .accessibilityIdentifier("player-cinema-play-feature")
                .focused(focus, equals: .playFeature)
                .disabled(entryTarget != nil && entryTarget != .playFeature)
            }
        }
    }
}

#if os(iOS)
private struct CinemaTransportButtonStyle: ButtonStyle {
    @Environment(\.playerControlForeground) private var foreground

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(foreground)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
#endif

@MainActor
struct PlayerOptionsActions {
    var togglePlayPause: () -> Void = {}
    var selectAudio: (Int) -> Void = { _ in }
    var selectSubtitle: (Int) -> Void = { _ in }
    var selectSecondarySubtitle: (Int) -> Void = { _ in }
    var setPlaybackSpeed: (Double) -> Void = { _ in }
    var setDolbyVisionProfile7: (DolbyVisionProfile7Mode) -> Void = { _ in }
    var setVideoUpscaling: (VideoUpscaling) -> Void = { _ in }
    var setAudioDelay: (TimeInterval) -> Void = { _ in }
    var setVolumeBoost: (PlayerVolumeBoost, Bool) -> Void = { _, _ in }
    var setAudioDelayLive: (TimeInterval) -> Bool = { _ in false }
    var setSubtitleDelay: (TimeInterval) -> Void = { _ in }
    var setDialogEnhance: (Bool) -> Void = { _ in }
    var setSubtitleStyle: (SubtitleStyle) -> Void = { _ in }
    var searchRemoteSubtitles: (String?) -> Void = { _ in }
    var refreshRemoteSubtitleSearch: () -> Void = {}
    var downloadRemoteSubtitle: (RemoteSubtitle) -> Void = { _ in }
    var playNextEpisode: () -> Void = {}
    var playPreviousEpisode: () -> Void = {}
    var restart: () -> Void = {}
    var restoreInfoFocus: () -> Void = {}
}

struct PlayerControls: View {
    let model: PlayerControlsModel
    var player: PlayerViewModel? = nil
    let palette: ThemePalette
    let actions: PlayerOptionsActions
    let onExitToSurface: () -> Void
    /// The Sonos session for this player. Handed in explicitly because the controls live in a
    /// `UIHostingController`, which does not inherit the player's SwiftUI environment.
    var sonos: SonosPlaybackHolder? = nil

    enum Category: Hashable {
        case subtitles, audio, playback, info, cast, chapters, episodes, playlist, version
        case continueWatching

        var title: LocalizedStringResource {
            switch self {
            case .version:
                return "Version"
            case .subtitles:
                return LocalizedStringResource(
                    "player.category.subtitles",
                    defaultValue: "Subtitles",
                    comment: "Tab in the in-player options panel listing subtitle tracks."
                )
            case .audio:
                return LocalizedStringResource(
                    "player.category.audio",
                    defaultValue: "Audio",
                    comment: "Tab in the in-player options panel listing audio tracks."
                )
            case .playback: return "More"
            case .info:
                return LocalizedStringResource(
                    "player.category.info",
                    defaultValue: "Info",
                    comment: "Tab in the in-player options panel showing playback details."
                )
            case .cast: return PlayerOptionalTab.cast.title
            case .episodes: return PlayerOptionalTab.episodes.title
            case .playlist: return PlayerOptionalTab.playlist.title
            case .continueWatching: return PlayerOptionalTab.continueWatching.title
            case .chapters: return PlayerOptionalTab.chapters.title
            }
        }

        init(_ tab: PlayerOptionalTab) {
            switch tab {
            case .chapters: self = .chapters
            case .cast: self = .cast
            case .episodes: self = .episodes
            case .playlist: self = .playlist
            case .continueWatching: self = .continueWatching
            }
        }

        var tabAccessibilityID: String {
            self == .continueWatching ? "player-tab-continue-watching" : "player-tab-\(self)"
        }

        @MainActor static func visibleCardTabs(
            model: PlayerControlsModel, player: PlayerViewModel?
        ) -> [Self] {
            if let session = model.cinemaSession {
                guard session.advertisedTitle != nil else { return [] }
                let info = model.infoCard
                var tabs: [Self] = []
                if !info.overview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !info.releaseLabel.isEmpty || !info.runtimeLabel.isEmpty || !info.artworkURLs.isEmpty {
                    tabs.append(.info)
                }
                if !info.cast.isEmpty,
                   player?.isTabEnabled(.cast) ?? PlaybackSettings.default[keyPath: PlayerOptionalTab.cast.visibilityKeyPath] {
                    tabs.append(.cast)
                }
                return tabs
            }
            return [.info] + PlayerOptionalTab.allCases.filter { tab in
                guard player?.isTabEnabled(tab)
                    ?? PlaybackSettings.default[keyPath: tab.visibilityKeyPath] else { return false }
                switch tab {
                case .cast: return !model.infoCard.cast.isEmpty
                case .chapters: return player != nil && !model.infoCard.chapters.isEmpty
                case .episodes: return player?.episodeBrowser != nil
                case .playlist: return player?.playlistContext != nil
                case .continueWatching: return !(player?.continueWatchingItems.isEmpty ?? true)
                }
            }.map(Self.init)
        }

        var icon: String {
            switch self {
            case .version: return "rectangle.stack"
            case .subtitles: return "captions.bubble"
            case .audio: return "waveform"
            case .playback:
                #if os(tvOS)
                return "ellipsis"
                #else
                return "slider.horizontal.3"
                #endif
            case .info: return "info.circle"
            case .cast: return "person.2"
            case .episodes: return "rectangle.stack"
            case .playlist: return "text.line.first.and.arrowtriangle.forward"
            case .continueWatching: return "play.rectangle.on.rectangle"
            case .chapters: return "list.number"
            }
        }
    }

    enum FocusSlot: Hashable {
        case button(Category)
        /// The Sonos Night moon beside Audio.
        case sonosNight
        case skipPreview, playFeature
        case infoExit
        case infoNext       // Info panel: Next Episode
        case infoPrev       // Info panel: Previous Episode
        case infoRestart    // Info panel: Restart
        case infoStats      // Info panel: Playback Info (diagnostics) toggle
        case infoSong       // Info panel: the playing song
        case castMember(Int)
        case sequenceItem(Int)
        case continueWatching(String)
        case episodeItem(PlayerEpisodeEntry.ID)
        case chapter(MediaChapter.ID)
        case castBack
        case castCredit(Int)
        case castMore
        case row(Int)
        case edit       // Subtitles header ✎ Edit (appearance) button
        case download   // Trailing "Search for subtitles…" row
        case subBack    // Back control inside an options sub-screen
        case subSync    // Subtitles header Sync (timing) button
    }

    enum AudioScreen: Equatable {
        case options, dialogue, sync
    }

    enum SubtitleScreen: Equatable {
        case tracks, download, sync, style, styleFont, styleSystemFont, styleOutline, styleBackground, styleDual, styleFileFormatting

        var parent: SubtitleScreen {
            switch self {
            case .tracks, .download, .sync, .style: return .tracks
            case .styleFont, .styleOutline, .styleBackground, .styleDual, .styleFileFormatting: return .style
            case .styleSystemFont: return .styleFont
            }
        }

        var isStyleFamily: Bool {
            switch self {
            case .style, .styleFont, .styleSystemFont, .styleOutline, .styleBackground, .styleDual, .styleFileFormatting: return true
            case .tracks, .download, .sync: return false
            }
        }
    }

    enum PlaybackScreen: Equatable {
        case options, zoom, circadian, circadianLocation, upscaling, version

        var parent: Self { self == .circadianLocation ? .circadian : .options }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.plozzHDRDisplayActive) private var hdrDisplayActive
    @Environment(\.plozzPrefersFlatCompositing) private var flatCompositing

    @State private var openPanel: Category?
    @State private var subtitleScreen: SubtitleScreen = .tracks
    @State private var playbackScreen: PlaybackScreen = .options
    @State private var audioScreen: AudioScreen = .options
    @FocusState private var focus: FocusSlot?

    private static let horizontalMargin: CGFloat = 60

    private static let panelLift: CGFloat = 18

    @State private var trackControlsTop: CGFloat = 0

    @State private var controlsBottom: CGFloat = 0

    @State private var panelReturnFocus: FocusSlot?

    @State private var titleVisible = true

    @State private var availableHeight: CGFloat = 0

    @State private var panelBackRequest = 0

    /// Switching to a ScrollView after measurement recreates the rows and lets tvOS reset focus
    /// to the first one. Seed the height on reopen to preserve the selected row.
    @State private var cachedPanelHeight: [Category: CGFloat] = [:]
    @State private var castDetailPerson: MediaPerson?
    @State private var isRestoringCastRow = false
    @State private var castCloseRequest = 0
    @State private var parkedCardTab: Category = .info

    var body: some View {
        controlsSurface
            #if os(tvOS)
            .transformEnvironment(\.plozzReducePanelGlass) { reduced in
                if flatCompositing { reduced = true }
            }
            #endif
            .environment(sonos?.session)
            .overlay {
                if let session = sonos?.session {
                    SonosToastHost(session: session, transportVisible: model.controlsVisible)
                }
            }
            .onChange(of: player?.hasDiscVideos == true || player?.isDiscMenuPlayback == true, initial: true) {
                model.controlBar.hasDiscActions = $1
            }
            .onChange(of: model.trackControlCategories) { _, available in
                if let panel = optionsPanel, panel != .version, !available.contains(panel) {
                    openPanel = nil
                }
            }
            .onChange(of: model.cinemaSession?.isInteracting) { model.controlBarActivity &+= 1 }
    }

    private var controlsSurface: some View {
        ZStack {
            Color.clear
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: ControlsBottomKey.self,
                            value: proxy.frame(in: .global).maxY
                        )
                    }
                )
            dimScrim
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                bottomCluster
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: model.controlsVisible)
            .animation(.easeInOut(duration: 0.3), value: styleEditing)
            // On tvOS an overlay attached after `ignoresSafeArea()` can still inherit
            // system insets, adding a second margin to the editor.
            optionsPanelLayer
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.3), value: styleEditing)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: ControlsHeightKey.self, value: proxy.size.height)
            }
        )
        .onPreferenceChange(ControlsHeightKey.self) { availableHeight = $0 }
        .onPreferenceChange(ControlsBottomKey.self) { controlsBottom = $0 }
        .animation(.easeInOut(duration: 0.2), value: optionsPanel)
        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: model.skipGesture.hintVisible)
        #if os(tvOS)
        .observingSystemPlaybackAudio(model.systemAudio, isVisible: model.controlsVisible)
        #endif
        .task {
            guard let panel = PlayerScreenshotHook.pendingPanel else { return }
            PlayerScreenshotHook.pendingPanel = nil
            switch panel {
            case .info:
                model.controlsVisible = true
                model.controlBar.entry = .info
                model.controlBarVisible = true
                openPanel = .info
            case .playback:
                try? await Task.sleep(for: .milliseconds(600))
                model.controlsVisible = true
                model.isPanelOpen = true
                openPanel = .playback
            case .versions:
                guard model.versions.isAvailable else { return }
                model.controlsVisible = true
                model.isPanelOpen = true
                openPanel = .version
            case .subtitleStyle, .subtitleTracks:
                model.controlsVisible = true
                model.isPanelOpen = true
                openPanel = .subtitles
                guard panel == .subtitleStyle else { return }
                try? await Task.sleep(for: .milliseconds(400))
                subtitleScreen = .style
                try? await Task.sleep(for: .milliseconds(600))
                focus = .row(0)
            }
        }
        .environment(\.plozzArtworkSettings, model.artworkPolicy.settings)
        .environment(\.plozzArtworkProviders, model.artworkPolicy.providers)
        .environment(\.plozzArtworkArea, .playback)
        .playerPlatformAppearance()
        .onChange(of: model.controlBarVisible, initial: model.cinemaSession != nil && model.controlBarVisible) { _, focused in
            titleVisible = true
            guard focused else {
                withAnimation(revealClock) { openPanel = nil }
                focus = nil
                model.isPanelOpen = false
                return
            }
            switch model.controlBar.entry {
            case .info:
                if let tab = entryCardTab {
                    panelReturnFocus = .button(tab)
                    revealInfoCard(tab)
                    focus = .button(tab)
                } else {
                    openPanel = nil
                    focus = initialFocus
                }
            case .trackControls:
                openPanel = nil
                focus = initialFocus
            }
            model.controlBar.focusArmed = true
        }
        .onChange(of: focus) { _, slot in
            #if os(tvOS)
            if model.cinemaSession != nil {
                switch slot {
                case .skipPreview: model.controlBar.cinemaFocus = .primary
                case .playFeature: model.controlBar.cinemaFocus = .skipAll
                default: model.controlBar.cinemaFocus = nil
                }
            }
            #endif
            model.controlBarActivity &+= 1
            if case let .button(tab)? = slot, Self.usesBottomCard(tab),
               openPanel != tab, !isRestoringCastRow, entryFocusTarget == nil {
                if Self.usesBottomCard(openPanel) {
                    selectCardTab(focusedTo: slot)
                } else {
                    revealInfoCard(tab)
                }
            }
            if slot == .infoExit { closeInfoCard() }
            if case .button? = slot, castDetailPerson != nil, !isRestoringCastRow {
                castCloseRequest &+= 1
            }
        }
        .onChange(of: openPanel) { _, panel in
            if panel != .cast { castDetailPerson = nil }
            model.isPanelOpen = panel != nil && panel != .info
                && panel != .episodes && panel != .playlist && panel != .continueWatching
            model.controlBar.episodeBrowserOpen = panel == .episodes
            if let panel {
                model.controlBar.infoCardOpen = Self.usesBottomCard(panel)
            } else {
                model.controlBar.infoCardOpen = false
            }
            model.controlBarActivity &+= 1
            subtitleScreen = .tracks
            playbackScreen = .options
            audioScreen = .options
            guard let panel else {
                if model.controlBarVisible {
                    if case let .button(category) = panelReturnFocus, !Self.usesBottomCard(category),
                       !model.trackControlCategories.contains(category) {
                        if model.trackControlCategories.isEmpty { onExitToSurface() }
                        else { restoreFocus(initialFocus) }
                    } else {
                        restoreFocus(panelReturnFocus)
                    }
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(500))
                    if openPanel == nil { titleVisible = true }
                }
                return
            }
            if !Self.usesBottomCard(panel) { titleVisible = false }
            guard !Self.usesBottomCard(panel) else { return }
            restoreFocus(preferredPanelFocus)
        }
        .onChange(of: visibleCardTabs) { _, tabs in
            if let panel = openPanel, Self.usesBottomCard(panel), !tabs.contains(panel) {
                closeInfoCard()
            }
        }
        .plozzRemoteCommands(
            onExit: handleExit,
            onPlayPause: actions.togglePlayPause,
            onMove: handleMove
        )
    }

    private func handleMove(_ direction: PlozzMoveCommandDirection) {
        switch direction {
        case .up:
            break
        case .down:
            guard openPanel == nil else { return }
            if model.cinemaSession == nil {
                guard case .button(let category) = focus, category != .info else { return }
            }
            onExitToSurface()
        case .left, .right:
            break
        }
    }

    private func revealInfoCard(_ category: Category = .info) {
        parkedCardTab = category
        model.controlBar.infoCardOpen = true
        model.controlBar.episodeBrowserOpen = category == .episodes
        withAnimation(revealClock) { openPanel = category }
    }

    private var revealClock: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: flatCompositing ? 0.32 : 0.5)
    }

    private func closeInfoCard() {
        withAnimation(revealClock) { openPanel = nil }
        onExitToSurface()
    }

    // MARK: Bottom cluster (title / options panel + scrubber + tab row + Info card)

    private var bottomCluster: some View {
        let timelineVisible = model.controlsVisible || model.showsJumpTimeline
        return VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 18) {
                titleAndControlsRow
                    .opacity(model.controlsVisible ? 1 : 0)
                scrubberRow
                    .reportSubtitleControlsFrame(
                        in: model.subtitleLayout, region: .timeline,
                        isVisible: timelineVisible && !chromeHidden && !infoMode
                    )
                    .opacity(timelineVisible && !infoMode ? 1 : 0)
                    .allowsHitTesting(!infoMode)
                    .opacity(chromeHidden ? 0 : 1)
                    .animation(.easeInOut(duration: 0.3), value: chromeHidden)
                if !visibleCardTabs.isEmpty {
                    tabRow
                        .opacity(model.controlsVisible && !chromeHidden ? 1 : 0)
                        .animation(.easeInOut(duration: 0.3), value: chromeHidden)
                }
            }
            .reportSubtitleControlsFrame(
                in: model.subtitleLayout, region: .transport,
                isVisible: model.controlsVisible && !chromeHidden && !infoMode
            )
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: TransportHeightKey.self, value: proxy.size.height)
                }
            )
            infoCard
                .opacity(model.controlsVisible ? 1 : 0)
                .reportSubtitleControlsFrame(
                    in: model.subtitleLayout, region: .card,
                    isVisible: model.controlsVisible && !chromeHidden && infoMode
                )
                .plozzFocusSection()
                .padding(.top, Self.infoCardGap - 18)
                .padding(.bottom, Self.infoCardBottomPad)
                .offset(y: infoMode ? 0 : Self.infoCardCatchUp)
                .disabled(!infoMode || entryFocusTarget != nil)
        }
        .offset(y: infoMode ? 0 : Self.infoCardLift)
        .onPreferenceChange(TransportHeightKey.self) { model.controlBar.transportHeight = $0 }
        .animation(revealClock, value: infoMode)
        .animation(.easeInOut(duration: 0.3), value: styleEditing)
        .animation(Self.transportFadeAnimation(scrubbing: model.isScrubbing), value: model.isScrubbing)
        .padding(.horizontal, Self.horizontalMargin)
        .padding(.top, 90)
        .padding(.bottom, Self.bottomMargin)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dimScrim: some View {
        let height = max(availableHeight * 0.55, 420)
        return LinearGradient(
            colors: [.clear, .black.opacity(0.7)],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .opacity((model.controlsVisible && !styleEditing) ? 1 : 0)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: model.controlsVisible)
        .animation(.easeInOut(duration: 0.3), value: styleEditing)
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    // MARK: Title (episode line above the series title, bottom-left)

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let session = model.cinemaSession {
                Text(session.transportCaption)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .accessibilityIdentifier("player-cinema-position")
            } else if !model.subtitle.isEmpty {
                Text(model.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            Text(model.title)
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(model.isScrubbing ? 0 : 1)
        .offset(y: model.isScrubbing ? 8 : 0)
        .allowsHitTesting(!model.isScrubbing)
    }

    private var scrubberRow: some View {
        PlayerTimeline(model: model, palette: palette, leadingInset: 60, trailingInset: 60)
    }

    // MARK: Control rows

    private var titleAndControlsRow: some View {
        let layout = model.cinemaSession == nil
            ? AnyLayout(HStackLayout(alignment: .bottom, spacing: 32))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
        return layout {
            titleBlock
                .reportSubtitleControlsFrame(
                    in: model.subtitleLayout, region: .title,
                    isVisible: model.controlsVisible && !chromeHidden && !infoMode
                )
                .opacity(titleVisible && !chromeHidden && !infoMode ? 1 : 0)
                .animation(.easeInOut(duration: 0.28), value: titleVisible)
                .animation(revealClock, value: infoMode)
            trackControlButtons
                .layoutPriority(1)
        }
    }

    private var trackControlButtons: some View {
        HStack(spacing: 20) {
            if let session = model.cinemaSession {
                PlayerCinemaButtons(session: session, focus: $focus, entryTarget: entryFocusTarget)
                if let actions = session.actions {
                    actions.controls(showButtons: true)
                        .disabled(entryFocusTarget != nil)
                }
                Spacer(minLength: 0)
            }
            ForEach(model.trackControlCategories, id: \.self) { category in
                if category == .audio, let session = sonos?.session {
                    sonosNightButton(session)
                }
                PlayerControlButton(category.title, systemImage: category.icon, prominent: openPanel == category) {
                    toggle(category)
                }
                .accessibilityIdentifier("player-control-\(category.icon)")
                .focused($focus, equals: .button(category))
                .disabled(entryLocksOut(.button(category)))
            }
        }
        .reportSubtitleControlsFrame(
            in: model.subtitleLayout, region: .trackControls,
            isVisible: model.controlsVisible && !model.isScrubbing && !chromeHidden && !infoMode
        )
        .opacity(model.isScrubbing ? 0 : 1)
        .offset(y: model.isScrubbing ? 8 : 0)
        .animation(Self.transportFadeAnimation(scrubbing: model.isScrubbing), value: model.isScrubbing)
        .opacity(chromeHidden ? 0 : 1)
        .animation(.easeInOut(duration: 0.3), value: chromeHidden)
        .opacity(infoMode ? 0 : 1)
        .allowsHitTesting(!infoMode)
        .disabled(openPanel != nil)
        .plozzFocusSection()
        .background(
            GeometryReader { proxy in
                Color.clear
                    // The named coordinate space omits the cluster's offset.
                    // Use the global frame for menu placement and freeze it
                    // during the reveal to avoid publishing every frame.
                    .preference(
                        key: TrackControlsTopKey.self,
                        value: infoMode ? trackControlsTop : proxy.frame(in: .global).minY
                    )
            }
        )
        .onPreferenceChange(TrackControlsTopKey.self) { trackControlsTop = $0 }
    }

    private func sonosNightButton(_ session: SonosPlaybackSession) -> some View {
        SonosNightButton(isOn: session.isNightOn, identifier: "player-sonos-night") {
            Task { await session.toggleNight() }
        }
        .focused($focus, equals: .sonosNight)
        .disabled(entryLocksOut(.sonosNight))
        .overlay(alignment: .top) {
            if focus == .sonosNight {
                SonosNightTip(isOn: session.isNightOn, until: session.nightEnds)
                    .fixedSize()
                    .alignmentGuide(.top) { $0[.bottom] + 14 }
            }
        }
    }

    private var infoMode: Bool {
        Self.usesBottomCard(openPanel)
    }

    static func usesBottomCard(_ category: Category?) -> Bool {
        category == .info || category == .cast || category == .chapters
            || category == .episodes || category == .playlist || category == .continueWatching
    }

    private var optionsPanel: Category? {
        Self.usesBottomCard(openPanel) ? nil : openPanel
    }

    private static let bottomMargin: CGFloat = 48

    private static let infoCardGap: CGFloat = 32

    private static var infoCardCatchUp: CGFloat { max(0, bottomMargin - infoCardGap) }

    private static var infoCardInset: CGFloat { horizontalMargin }

    private static var infoCardBottomPad: CGFloat { max(0, infoCardInset - bottomMargin) }

    private static let infoCardLift: CGFloat =
        InfoPanelView.cardHeight + infoCardBottomPad + infoCardGap

    private var tabRow: some View {
        HStack(spacing: 20) {
            ForEach(visibleCardTabs, id: \.self) { category in
                Button { toggle(category) } label: {
                    Text(category.title)
                }
                .buttonStyle(PlayerTabButtonStyle(
                    focused: focus == .button(category), selected: openPanel == category
                ))
                .reportSubtitleControlsFrame(
                    in: model.subtitleLayout, region: .tab(String(describing: category)),
                    isVisible: model.controlsVisible && !model.isScrubbing && !chromeHidden
                )
                .focused($focus, equals: .button(category))
                .accessibilityIdentifier(category.tabAccessibilityID)
                .disabled(!tabFocusable(category))
            }

            Spacer(minLength: 20)
        }
        .opacity(model.isScrubbing ? 0 : 1)
        .offset(y: model.isScrubbing ? 8 : 0)
        .allowsHitTesting(!model.isScrubbing)
        .overlay(alignment: .top) { infoExitGuide }
        .frame(maxWidth: .infinity, alignment: .leading)
        .plozzFocusSection()
    }

    /// When the controls first become focusable, tvOS can override an existing FocusState
    /// value. Only the intended entry target may compete for focus.
    private var entryFocusTarget: FocusSlot? {
        guard model.controlBarVisible, !model.controlBar.settled else { return nil }
        guard model.controlBar.entry == .info, let tab = entryCardTab else { return initialFocus }
        return .button(tab)
    }

    private var entryCardTab: Category? {
        let tabs = visibleCardTabs
        return tabs.contains(parkedCardTab) ? parkedCardTab : tabs.first
    }

    private func entryLocksOut(_ slot: FocusSlot) -> Bool {
        guard let target = entryFocusTarget else { return false }
        return slot != target
    }

    private func tabFocusable(_ tab: Category) -> Bool {
        if isRestoringCastRow { return false }
        if let entryFocusTarget { return entryFocusTarget == .button(tab) }
        if Self.usesBottomCard(openPanel) {
            if case .button? = focus { return true }
            return tab == openPanel
        }
        return false
    }

    private var visibleCardTabs: [Category] {
        Category.visibleCardTabs(model: model, player: player)
    }

    @ViewBuilder
    private var optionsPanelLayer: some View {
        if let panel = optionsPanel {
            VStack(spacing: 0) {
                if !styleEditing { Spacer(minLength: 0) }
                PlayerOptionsPanel(
                    category: panel, model: model, palette: palette, actions: actions,
                    subtitleScreen: $subtitleScreen, heightCache: $cachedPanelHeight, focus: $focus,
                    close: { openPanel = nil }, backRequest: panelBackRequest,
                    maximumHeight: max(0, availableHeight - Self.horizontalMargin
                        - (styleEditing ? Self.horizontalMargin : menuBottomInset)),
                    playbackScreen: $playbackScreen, audioScreen: $audioScreen,
                    additionalPlaybackRows: discRows
                )
                .reportSubtitleControlsFrame(
                    in: model.subtitleLayout, region: .menu, isVisible: model.controlsVisible && !styleEditing
                )
                .id(panel)
                    .plozzFocusSection()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                if styleEditing { Spacer(minLength: 0) }
            }
            .padding(.horizontal, Self.horizontalMargin)
            .padding(.top, Self.horizontalMargin)
            .padding(.bottom, styleEditing ? Self.horizontalMargin : menuBottomInset)
            .transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
        }
    }

    private var menuBottomInset: CGFloat {
        guard controlsBottom > 0, trackControlsTop > 0, controlsBottom > trackControlsTop else {
            return Self.overlayBottomInset(above: model.controlBar)
        }
        return controlsBottom - trackControlsTop + Self.panelLift
    }

    static func overlayBottomInset(above bar: ControlBarEntryModel) -> CGFloat {
        bar.transportHeight + bottomMargin + panelLift
    }

    /// tvOS does not guarantee the order of Up and the resulting focus change. Use a landing
    /// target to distinguish leaving the tab from moving onto it.
    @ViewBuilder
    private var infoExitGuide: some View {
        if infoExitGuideActive {
            // UIKit cannot focus a fully transparent view.
            Color.black.opacity(0.001)
                .frame(height: 8)
                .frame(maxWidth: .infinity)
                .focusable()
                .focused($focus, equals: .infoExit)
                .offset(y: -26)
        }
    }

    private var infoExitGuideActive: Bool {
        guard Self.usesBottomCard(openPanel), model.controlBar.settled else { return false }
        if castDetailPerson != nil { return false }
        switch focus {
        case .button(let tab):
            return Self.usesBottomCard(tab)
        case .infoNext, .infoPrev, .infoRestart, .infoStats, .infoSong:
            return true
        default:
            return false
        }
    }

    @ViewBuilder
    private var cardContent: some View {
        #if os(tvOS)
        if parkedCardTab == .cast || parkedCardTab == .chapters {
            PlayerRailFocus(model: model) { cardContent(focus: $0) }
        } else {
            cardContent(focus: $focus)
        }
        #else
        cardContent(focus: $focus)
        #endif
    }

    @ViewBuilder
    private func cardContent(focus: FocusState<FocusSlot?>.Binding) -> some View {
        if parkedCardTab == .chapters, let player {
            PlayerChapterPanel(model: model, spoilerSettings: player.spoilerSettings, focus: focus) {
                player.seekToChapter($0)
                closeInfoCard()
            }
        } else if (parkedCardTab == .playlist || parkedCardTab == .episodes), let player {
            PlayerSequencePanel(
                player: player,
                source: parkedCardTab == .playlist ? .playlist : .episodes,
                focus: focus
            )
        } else if parkedCardTab == .continueWatching, let player {
            PlayerSequencePanel(player: player, source: .continueWatching, focus: focus)
        } else if parkedCardTab == .cast {
            CastPanelView(
                model: model,
                focus: focus,
                detailPerson: $castDetailPerson,
                closeRequest: $castCloseRequest,
                isCardOpen: infoMode,
                revealClock: revealClock
            )
                .onChange(of: castDetailPerson) { _, _ in
                    isRestoringCastRow = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(220))
                        isRestoringCastRow = false
                    }
                }
        } else {
            InfoPanelView(model: model, actions: actions, focus: focus, onClose: closeInfoCard)
                .clipShape(RoundedRectangle(
                    cornerRadius: PlozzTheme.Metrics.playerPanelCornerRadius,
                    style: .continuous
                ).inset(by: infoMode ? -InfoPanelView.cardHeight : 0))
        }
    }

    private var infoCard: some View {
        Group {
            #if os(tvOS)
            PlayerControlsCardStage(isPresented: infoMode) {
                cardContent
            }
            #else
            cardContent
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func selectCardTab(focusedTo slot: FocusSlot?) {
        guard !isRestoringCastRow,
              Self.usesBottomCard(openPanel),
              case let .button(tab)? = slot,
              Self.usesBottomCard(tab),
              tab != openPanel
        else { return }
        parkedCardTab = tab
        openPanel = tab
    }

    private func toggle(_ category: Category) {
        // Removing Back mid-press can send the same Select release to a nearby tab. Ignore
        // tab activations until the cast row regains focus.
        if isRestoringCastRow, Self.usesBottomCard(category) {
            return
        }
        if openPanel == category {
            if Self.usesBottomCard(category) {
                closeInfoCard()
            } else {
                openPanel = nil   // focus restoration handled centrally in onChange(of: openPanel)
            }
        } else if Self.usesBottomCard(category) {
            if Self.usesBottomCard(openPanel) {
                parkedCardTab = category
                openPanel = category
                focus = .button(category)
            } else {
                panelReturnFocus = focus ?? .button(category)
                revealInfoCard(category)
            }
        } else {
            panelReturnFocus = focus ?? .button(category)
            openPanel = category
        }
    }

    /// Opening or closing a panel triggers a tvOS focus pass that can overwrite a synchronous
    /// assignment. Write once on the next run loop turn.
    private func restoreFocus(_ slot: FocusSlot?) {
        guard let slot else { return }
        DispatchQueue.main.async { focus = slot }
    }

    private var preferredPanelFocus: FocusSlot? {
        guard let panel = openPanel else { return nil }
        return PlayerOptionsPanel.preferredFocus(
            for: panel, subtitleScreen: subtitleScreen, model: model, playbackScreen: playbackScreen,
            additionalPlaybackRows: discRows
        )
    }

    private var discRows: [PlayerOptionsRowSpec] {
        guard let player, player.hasDiscVideos || player.isDiscMenuPlayback else { return [] }
        func action(_ slot: Int, _ title: LocalizedStringResource, _ perform: @escaping () -> Void) -> PlayerOptionsRowSpec {
            .init(slot: slot, title: title, kind: .action {
                openPanel = nil
                perform()
            })
        }
        var rows: [PlayerOptionsRowSpec] = []
        if player.isDiscMenuPlayback, let state = player.videoEngine.discMenu {
            rows.append(action(20, "Disc menu") { state.openMenu() })
            rows.append(action(21, "Try another region") {
                player.retryDiscMenu(region: state.region == 1 ? 2 : state.region == 2 ? 4 : 1)
            })
        }
        rows.append(action(22, "Disc videos") { player.showsDiscVideos = true })
        if player.isDiscMenuPlayback || player.isSelectedDiscVideo {
            rows.append(action(23, "Play video") { player.playVideoWithoutMenus() })
        }
        return rows
    }

    // MARK: Panels

    private var chromeHidden: Bool { styleEditing }

    private var styleEditing: Bool {
        openPanel == .subtitles && subtitleScreen.isStyleFamily
    }

    // MARK: Model helpers

    private var initialFocus: FocusSlot {
        if model.cinemaSession != nil {
            #if os(tvOS)
            if model.controlBar.cinemaFocus == .skipAll { return .playFeature }
            #endif
            return .skipPreview
        }
        guard let first = model.trackControlCategories.first else { return .button(.info) }
        return .button(first)
    }

    struct TrackRow: Identifiable {
        let id: Int
        let header: Text?
        let title: Text
        let subtitle: Text?
        let isSelected: Bool
        let isToggle: Bool
        var isUpdating: Bool = false
        var startsSection: Bool = false
        var marqueeTitle: Bool = false
        var submenu: PlayerOptionsRowSpec?
        var isExternal: Bool = false
        var facts: Text?
        var titleLineLimit: Int? = 1
        var versionPresentation: MediaVersion.PickerPresentation?
        let action: () -> Void
    }

    private func handleExit() {
        if (openPanel == .subtitles && subtitleScreen != .tracks)
            || (openPanel == .playback && playbackScreen != .options)
            || (openPanel == .audio && audioScreen != .options) {
            panelBackRequest &+= 1
            return
        }
        if openPanel == .cast, castDetailPerson != nil {
            castCloseRequest &+= 1
            return
        }
        if Self.usesBottomCard(openPanel) {
            closeInfoCard()
        } else if openPanel != nil {
            openPanel = nil   // onChange(of: openPanel) restores the transport focus
        } else {
            onExitToSurface()
        }
    }

    // MARK: Formatting

    static let speedStepMin = 0.25
    static let speedStepMax = 2.0
    static let speedStep = 0.05
    static var speedGridCount: Int {
        Int(((speedStepMax - speedStepMin) / speedStep).rounded()) + 1
    }
    static func speedGridValue(_ index: Int) -> Double {
        ((speedStepMin + Double(index) * speedStep) * 100).rounded() / 100
    }
    static func nearestSpeedIndex(_ speed: Double) -> Int {
        let raw = ((speed - speedStepMin) / speedStep).rounded()
        return Int(min(max(raw, 0), Double(speedGridCount - 1)))
    }

    static func speedLabel(_ speed: Double) -> String {
        if abs(speed - speed.rounded()) < 0.001 {
            return String(format: "%.0f×", speed)
        }
        return String(format: "%.2f×", speed).replacingOccurrences(of: "0×", with: "×")
    }

    static func delayLabel(_ seconds: TimeInterval) -> String {
        let rounded = (seconds * 100).rounded() / 100
        if rounded == 0 { return "0.00s" }
        return String(format: rounded > 0 ? "+%.2fs" : "%.2fs", rounded)
    }

    static func subtitleSyncHint(_ seconds: TimeInterval) -> LocalizedStringResource {
        let rounded = (seconds * 100).rounded() / 100
        if rounded == 0 {
            return "− shows subtitles earlier\n+ shows them later"
        }
        let magnitude = String(format: "%.2f", abs(rounded))
        return rounded > 0
            ? "Subtitles show \(magnitude)s later than the audio"
            : "Subtitles show \(magnitude)s earlier than the audio"
    }

    static func timeLabel(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    /// On tvOS a hidden label does not propagate its background sizing preference, so measure
    /// with the matching UIKit font.
    static func measuredTimeWidth(_ string: String) -> CGFloat {
        let pointSize = UIFont.preferredFont(forTextStyle: .callout).pointSize
        let font = UIFont.monospacedDigitSystemFont(ofSize: pointSize, weight: .semibold)
        let bounds = (string as NSString).size(withAttributes: [.font: font])
        return ceil(bounds.width)
    }

    static func transportFadeAnimation(scrubbing: Bool) -> Animation {
        scrubbing
            ? .easeOut(duration: 0.1)
            : .easeOut(duration: 0.2).delay(0.45)
    }
}

#if os(tvOS)
private struct PlayerRailFocus<Content: View>: View {
    let model: PlayerControlsModel
    @ViewBuilder var content: (FocusState<PlayerControls.FocusSlot?>.Binding) -> Content
    @FocusState private var focus: PlayerControls.FocusSlot?
    @Namespace private var scope

    var body: some View {
        RailContent(owner: Owner(id: scope, focus: $focus), content: content)
            .onChange(of: focus) { _, slot in
                if slot != nil { model.controlBarActivity &+= 1 }
            }
    }

    private struct Owner: Equatable {
        let id: Namespace.ID
        let focus: FocusState<PlayerControls.FocusSlot?>.Binding
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    }

    private struct RailContent: View {
        let owner: Owner
        @ViewBuilder var content: (FocusState<PlayerControls.FocusSlot?>.Binding) -> Content

        var body: some View { content(owner.focus) }
    }
}

struct PlayerControlsCardStage<Content: View>: View {
    let isPresented: Bool
    @ViewBuilder var content: () -> Content
    @State private var hasPresented = false

    var body: some View {
        ZStack(alignment: .leading) {
            if hasPresented || isPresented {
                content().transition(.identity)
            } else {
                Color.clear
                    .frame(height: InfoPanelView.cardHeight)
                    .accessibilityHidden(true)
                    .transition(.identity)
            }
        }
        .geometryGroup()
        .onChange(of: isPresented, initial: true) { _, presented in
            if presented { hasPresented = true }
        }
    }
}
#endif

extension PlayerControlsModel {
    var subtitleTrackListFocus: PlayerControls.FocusSlot {
        guard hasSelectableSubtitles else {
            if subtitleDownload.canSearch { return .download }
            return subtitleStyleAdjustable || !secondarySubtitleOptions.isEmpty ? .edit : .button(.subtitles)
        }
        return .row(subtitleOptions.firstIndex(where: \.isSelected) ?? 0)
    }

    var trackControlCategories: [PlayerControls.Category] {
        var result: [PlayerControls.Category] = []
        if hasSelectableSubtitles || subtitleDownload.canSearch {
            result.append(.subtitles)
        }
        if hasAudioControls {
            result.append(.audio)
        }
        if !engineCapabilities.intersection([.videoZoom, .playbackSpeed]).isEmpty || upscaling.isAvailable || profile7.isAvailable
            || versions.isAvailable || controlBar.hasDiscActions { result.append(.playback) }
        return result
    }
}

#endif

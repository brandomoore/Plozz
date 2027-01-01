#if canImport(SwiftUI) && canImport(UIKit)
import CoreModels
import CoreUI
import SwiftUI

struct PlayerOptionsPanel: View {
    typealias Category = PlayerControls.Category
    typealias FocusSlot = PlayerControls.FocusSlot
    typealias SubtitleScreen = PlayerControls.SubtitleScreen
    typealias TrackRow = PlayerControls.TrackRow
    typealias PlaybackScreen = PlayerControls.PlaybackScreen
    typealias AudioScreen = PlayerControls.AudioScreen
    static let standardWidth: CGFloat = 520

    let category: Category
    let model: PlayerControlsModel
    let palette: ThemePalette
    let actions: PlayerOptionsActions
    @Binding var subtitleScreen: SubtitleScreen
    @Binding var playbackScreen: PlaybackScreen
    @Binding var audioScreen: AudioScreen
    let videoZoom: PlayerVideoZoomModel
    let additionalPlaybackRows: [PlayerOptionsRowSpec]
    @Binding var heightCache: [Category: CGFloat]
    @FocusState.Binding var focus: FocusSlot?
    let close: () -> Void
    let backRequest: Int
    let offersDualSubtitles: Bool
    let maximumHeight: CGFloat

    @Environment(\.locale) private var locale

    @State private var bodyHeight: CGFloat
    @State private var headerHeight: CGFloat = 0
    @State private var measuredFor: Category?
    @State private var syncControlHasReceivedFocus = false
    @Environment(SonosPlaybackSession.self) private var sonos: SonosPlaybackSession?
    @State private var circadianEntrySlot: Int?

    init(
        category: Category, model: PlayerControlsModel, palette: ThemePalette,
        actions: PlayerOptionsActions, subtitleScreen: Binding<SubtitleScreen>,
        heightCache: Binding<[Category: CGFloat]>, focus: FocusState<FocusSlot?>.Binding,
        close: @escaping () -> Void, backRequest: Int, maximumHeight: CGFloat,
        offersDualSubtitles: Bool = true,
        playbackScreen: Binding<PlaybackScreen> = .constant(.options),
        videoZoom: PlayerVideoZoomModel? = nil,
        audioScreen: Binding<AudioScreen> = .constant(.options),
        additionalPlaybackRows: [PlayerOptionsRowSpec] = []
    ) {
        self.category = category
        self.model = model
        self.palette = palette
        self.actions = actions
        _subtitleScreen = subtitleScreen
        _playbackScreen = playbackScreen
        _audioScreen = audioScreen
        self.videoZoom = videoZoom ?? model.videoZoom
        self.additionalPlaybackRows = additionalPlaybackRows
        _heightCache = heightCache
        _focus = focus
        self.close = close
        self.backRequest = backRequest
        self.offersDualSubtitles = offersDualSubtitles
        self.maximumHeight = maximumHeight
        let seeded = heightCache.wrappedValue[category] ?? 0
        _bodyHeight = State(initialValue: seeded)
        _measuredFor = State(initialValue: seeded > 0 ? category : nil)
    }

    var body: some View {
        morphingPanel(for: category)
            .alert("Couldn't change upscaling", isPresented: Binding(
                get: { model.upscaling.error != nil },
                set: { if !$0 { model.upscaling.error = nil } }
            )) {
                Button("OK", role: .cancel) { model.upscaling.error = nil }
            } message: {
                if let error = model.upscaling.error { Text(error) }
            }
            .onAppear { reconcileSubtitleScreen() }
            #if os(tvOS)
            .onAppear {
                if category == .audio { model.systemAudio.refresh() }
            }
            .onChange(of: model.systemAudio.availableSettings) { _, _ in
                guard category == .audio, audioScreen == .options else { return }
                let rows = Self.audioRows(model: model, actions: actions, hasSonos: sonos != nil)
                let fallback: FocusSlot = sonos != nil ? .row(AudioPaneView.sonosSlot) : .subBack
                if case let .row(id) = focus, id != AudioPaneView.sonosSlot, !rows.contains(where: { $0.id == id }) {
                    restoreFocus(rows.first.map { .row($0.id) } ?? fallback)
                } else if focus == .subBack, let first = rows.first {
                    restoreFocus(.row(first.id))
                }
            }
            .onChange(of: model.systemAudio.dialogueLevel != nil) { _, available in
                if category == .audio, audioScreen == .dialogue, !available { openAudioScreen(.options) }
            }
            .alert("Couldn't change audio setting", isPresented: Binding(
                get: { category == .audio && model.systemAudio.failure != nil },
                set: { if !$0 { model.systemAudio.failure = nil } }
            )) {
                Button("OK", role: .cancel) { model.systemAudio.failure = nil }
            } message: {
                Text("Try changing this setting in Apple TV Settings.")
            }
            #endif
            .onChange(of: model.subtitleStyleAdjustable) { _, _ in reconcileSubtitleScreen() }
            .onChange(of: focus) { _, slot in
                if let circadianEntrySlot, slot == .row(circadianEntrySlot) {
                    self.circadianEntrySlot = nil
                }
            }
            .onChange(of: enabledCircadianSchedule) { _, mode in
                guard category == .playback, mode != .solar else { return }
                circadianEntrySlot = nil
                if playbackScreen == .circadianLocation {
                    openPlaybackScreen(.circadian)
                } else if playbackScreen == .circadian, mode == nil {
                    restoreFocus(.row(PlaybackOptionsPane.circadianOffSlot))
                }
            }
            .onChange(of: backRequest) { _, _ in
                if category == .subtitles, subtitleScreen != .tracks {
                    openSubtitleScreen(subtitleScreen.parent)
                } else if category == .playback, playbackScreen != .options {
                    openPlaybackScreen(playbackScreen.parent)
                } else if category == .audio, audioScreen != .options {
                    openAudioScreen(.options)
                }
            }
            .onChange(of: model.subtitleDownload.state) { _, state in
                guard category == .subtitles, subtitleScreen == .download else { return }
                if case .results = state { restoreFocus(.row(0)) }
            }
    }

    private var styleEditing: Bool {
        category == .subtitles && subtitleScreen.isStyleFamily
    }

    private var awaitingSyncControlFocus: Bool {
        ((category == .audio && audioScreen == .sync)
            || (category == .subtitles && subtitleScreen == .sync))
            && !syncControlHasReceivedFocus
    }

    var preferredFocus: FocusSlot? {
        Self.preferredFocus(
            for: category, subtitleScreen: subtitleScreen, model: model,
            offersDualSubtitles: offersDualSubtitles, playbackScreen: playbackScreen,
            zoomMode: videoZoom.settings.mode, audioScreen: audioScreen,
            additionalPlaybackRows: additionalPlaybackRows, hasSonos: sonos != nil
        )
    }

    static func preferredFocus(
        for panel: Category, subtitleScreen: SubtitleScreen, model: PlayerControlsModel,
        offersDualSubtitles: Bool = true,
        playbackScreen: PlaybackScreen = .options,
        zoomMode: PlayerVideoZoom.Mode? = nil,
        audioScreen: AudioScreen = .options,
        additionalPlaybackRows: [PlayerOptionsRowSpec] = [],
        hasSonos: Bool = false
    ) -> FocusSlot? {
        let subtitleScreen = model.subtitleStyleAdjustable ? subtitleScreen : availableSubtitleScreen(
            subtitleScreen, model: model, offersDualSubtitles: offersDualSubtitles
        )
        switch panel {
        case .info, .cast, .chapters, .episodes, .playlist, .continueWatching:
            return .button(panel)
        case .subtitles:
            switch subtitleScreen {
            case .tracks:
                return model.subtitleTrackListFocus
            case .download:
                if case .results = model.subtitleDownload.state { return .row(0) }
                return .subBack
            case .sync:
                return .row(0)
            case .style:
                return .row(0)
            case .styleFont:
                let style = SystemCaptionStyle.shared.resolved(model.subtitleStyle)
                return .row(style.systemFont == nil && style.fontDescriptor == nil
                    ? SubtitleFontFamily.allCases.firstIndex(of: style.fontFamily) ?? 0
                    : SubtitleFontFamily.allCases.count)
            case .styleSystemFont:
                let style = SystemCaptionStyle.shared.resolved(model.subtitleStyle)
                return .row(SubtitleSystemFonts.all.firstIndex { $0.id == style.systemFont } ?? 0)
            case .styleDual:
                return offersDualSubtitles ? .row(0) : .subBack
            case .styleOutline, .styleBackground, .styleFileFormatting:
                return .row(0)
            }
        case .playback:
            if playbackScreen == .circadian {
                return .row(model.circadian?.settings.isEnabled == true ? PlaybackOptionsPane.circadianOnSlot : PlaybackOptionsPane.circadianOffSlot)
            }
            if playbackScreen == .circadianLocation {
                return NightShiftRegion.sortedCatalog.firstIndex { $0.id == model.circadian?.region.id }.map { .row($0) }
            }
            if playbackScreen == .version {
                return .row(selectedRowIndex(for: .version, model: model))
            }
            if playbackScreen == .upscaling {
                return .row(VideoUpscaling.allCases.firstIndex(of: model.upscaling.selection) ?? 0)
            }
            if playbackScreen == .zoom {
                let mode = zoomMode ?? model.videoZoom.settings.mode
                return .row(PlaybackOptionsPane.modeSlot(mode))
            }
            return PlaybackOptionsPane.rows(
                model: model, zoom: model.videoZoom, actions: .init(),
                additionalRows: additionalPlaybackRows, openScreen: { _ in }
            ).first.map { .row($0.slot) }
        case .audio:
            if audioScreen == .sync { return .row(0) }
            #if os(tvOS)
            if audioScreen == .dialogue {
                return dialogueRows(model: model).first(where: \.isSelected).map { .row($0.id) } ?? .subBack
            }
            let rows = audioRows(model: model, actions: PlayerOptionsActions(), hasSonos: hasSonos)
            if rows.isEmpty {
                return hasSonos ? .row(AudioPaneView.sonosSlot) : .subBack
            }
            return .row(selectedRowIndex(for: panel, model: model, hasSonos: hasSonos))
            #else
            return .row(selectedRowIndex(for: panel, model: model, hasSonos: hasSonos))
            #endif
        case .version:
            return .row(selectedRowIndex(for: panel, model: model))
        }
    }

    private func restoreFocus(_ slot: FocusSlot?) {
        guard let slot else { return }
        DispatchQueue.main.async { focus = slot }
    }

    func panelWidth(for category: Category) -> CGFloat {
        Self.width(for: category == .playback && playbackScreen == .version ? .version : category, subtitleScreen: subtitleScreen)
    }

    static func width(for category: Category, subtitleScreen: SubtitleScreen) -> CGFloat {
        switch category {
        case .version: return 860
        case .subtitles where subtitleScreen == .download: return 860
        case .subtitles: return SubtitleStylePanel.panelWidth
        #if os(tvOS)
        case .audio: return 580
        #endif
        default: return standardWidth
        }
    }

    private static let panelBodyMaxHeight: CGFloat = 440

    static func bodyHeightLimit(maximumHeight: CGFloat, headerHeight: CGFloat, styleFamily: Bool) -> CGFloat {
        guard maximumHeight.isFinite, headerHeight.isFinite else { return 0 }
        let available = max(0, maximumHeight - max(0, headerHeight) - PlozzFrostedSurface.dividerHeight)
        return styleFamily ? available : min(panelBodyMaxHeight, available)
    }

    private var maximumBodyHeight: CGFloat {
        Self.bodyHeightLimit(maximumHeight: maximumHeight, headerHeight: headerHeight, styleFamily: styleEditing)
    }

    private var frostAwareDivider: some View {
        PlayerOptionsDivider()
    }

    @ViewBuilder
    private func morphingPanel(for category: Category) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            panelHeader(for: category)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            frostAwareDivider
            morphingBody(category: category) { panelBodyContent(for: category) }
        }
        .animation(nil, value: styleEditing)
        .animation(nil, value: subtitleScreen)
        .animation(nil, value: playbackScreen)
        .animation(nil, value: audioScreen)
        .frame(width: panelWidth(for: category), alignment: .leading)
        .frame(maxHeight: max(0, maximumHeight), alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(PanelGlassBackground())
        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .onPreferenceChange(PanelBodyHeightKey.self) { heights in
            let panel = category
            guard let newHeight = heights[panel],
                  newHeight > 0,
                  newHeight != bodyHeight
            else { return }
            if (panel != .subtitles || subtitleScreen == .tracks)
                && (panel != .playback || playbackScreen == .options)
                && (panel != .audio || audioScreen == .options) {
                heightCache[panel] = newHeight
            }
            if measuredFor != panel {
                measuredFor = panel
                var snap = Transaction()
                snap.disablesAnimations = true
                withTransaction(snap) { bodyHeight = newHeight }
            } else {
                withAnimation(.easeInOut(duration: 0.28)) { bodyHeight = newHeight }
            }
        }
    }

    @ViewBuilder
    private func morphingBody<Content: View>(
        category: Category,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let maximumBodyHeight = self.maximumBodyHeight
        let body = VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: PanelBodyHeightKey.self,
                    value: [category: proxy.size.height]
                )
            }
        )

        if bodyHeight > 0 {
            ScrollView {
                body
            }
            .scrollIndicators(.hidden)
            .scrollDisabled(bodyHeight <= maximumBodyHeight)
            .frame(
                height: min(bodyHeight, maximumBodyHeight),
                alignment: .top
            )
            .id(category == .playback && (playbackScreen == .circadian || playbackScreen == .circadianLocation)
                ? playbackScreen : nil)
        } else {
            body
                .frame(maxHeight: maximumBodyHeight, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
                .clipped()
        }
    }

    @ViewBuilder
    private func panelBodyContent(for category: Category) -> some View {
        switch category == .playback && playbackScreen == .version ? .version : category {
        case .version:
            VStack(alignment: .leading, spacing: 12) {
                PlayerMenuRowStack(rows: Self.versionRows(model: model, locale: locale, close: close), palette: palette, focus: $focus)
                Text("Resumes at the current position. Different cuts may have different timing.")
                    .font(.caption)
                    .plozzForeground(.secondary)
                    .padding(.horizontal, 16)
            }
            .padding(.horizontal, 14)
        case .subtitles: subtitleBody
        case .audio:
            audioBody
        case .playback:
            PlaybackOptionsPane(
                model: model, zoom: videoZoom, palette: palette, actions: actions,
                screen: playbackScreen, focus: $focus,
                additionalRows: additionalPlaybackRows,
                entrySlot: circadianEntrySlot,
                openScreen: openPlaybackScreen
            )
        case .info, .cast, .chapters, .episodes, .playlist, .continueWatching: EmptyView()
        }
    }

    @ViewBuilder
    private func panelHeader(for category: Category) -> some View {
        HStack(spacing: 14) {
            if (category == .subtitles && subtitleScreen != .tracks)
                || (category == .playback && playbackScreen != .options)
                || (category == .audio && audioScreen != .options) {
                Button {
                    if category == .playback {
                        openPlaybackScreen(playbackScreen.parent)
                    } else if category == .audio {
                        openAudioScreen(.options)
                    } else {
                        openSubtitleScreen(subtitleScreen.parent)
                    }
                } label: {
                    Image(systemName: "chevron.backward")
                }
                .buttonStyle(PlozzPanelHeaderButtonStyle())
                .focusEffectDisabled()
                .focused($focus, equals: .subBack)
                .accessibilityIdentifier("player-options-back")
                .disabled(awaitingSyncControlFocus || circadianEntrySlot != nil)
                .padding(.leading, -10)
            }
            Text(Self.headerTitle(
                for: category, subtitleScreen: subtitleScreen, playbackScreen: playbackScreen, audioScreen: audioScreen
            ))
                .font(.headline.weight(.semibold))
                .foregroundStyle(Color.primary)
            Spacer(minLength: 12)
            if category == .audio, audioScreen == .options, model.engineCapabilities.contains(.audioDelay) {
                Button { openAudioScreen(.sync) } label: {
                    Image(systemName: "clock")
                        .accessibilityLabel("Audio Sync")
                }
                .buttonStyle(PlozzPanelHeaderButtonStyle())
                .focusEffectDisabled()
                .focused($focus, equals: .subSync)
            }
            if category == .subtitles && subtitleScreen == .tracks {
                if model.subtitleDelayAdjustable {
                    Button {
                        openSubtitleScreen(.sync)
                    } label: {
                        Image(systemName: "clock")
                            .accessibilityLabel("Subtitle Sync")
                    }
                    .buttonStyle(PlozzPanelHeaderButtonStyle())
                    .focusEffectDisabled()
                    .focused($focus, equals: .subSync)
                }
                if model.subtitleStyleAdjustable {
                    Button {
                        openSubtitleScreen(.style)
                    } label: {
                        Label("Style", systemImage: "paintpalette")
                    }
                    .buttonStyle(PlozzPanelHeaderButtonStyle())
                    .focusEffectDisabled()
                    .focused($focus, equals: .edit)
                    .padding(.trailing, -10)
                } else if offersDualSubtitles && !model.secondarySubtitleOptions.isEmpty {
                    Button {
                        openSubtitleScreen(.styleDual)
                    } label: {
                        Label("Dual Subtitles", systemImage: "captions.bubble")
                    }
                    .buttonStyle(PlozzPanelHeaderButtonStyle())
                    .focusEffectDisabled()
                    .focused($focus, equals: .edit)
                    .padding(.trailing, -10)
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 18)
        .padding(.bottom, 18)
        .plozzFocusSection()
    }

    static func headerTitle(
        for category: Category, subtitleScreen: SubtitleScreen,
        playbackScreen: PlaybackScreen = .options,
        audioScreen: AudioScreen = .options
    ) -> LocalizedStringResource {
        if category == .audio, audioScreen == .dialogue { return "Enhance Dialogue" }
        if category == .audio, audioScreen == .sync { return "Audio Sync" }
        if category == .playback {
            switch playbackScreen {
            case .options: return category.title
            case .zoom: return "Zoom Mode"
            case .circadian: return "Circadian Mode"
            case .circadianLocation: return "Location"
            case .upscaling: return "Upscaling"
            case .version: return Category.version.title
            }
        }
        guard category == .subtitles else { return category.title }
        switch subtitleScreen {
        case .tracks: return category.title
        case .download: return LocalizedStringResource(
            "player.subtitles.download",
            defaultValue: "Download Subtitles",
            comment: "Header of the in-player screen for downloading subtitle files."
        )
        case .sync: return LocalizedStringResource(
            "player.subtitles.sync",
            defaultValue: "Subtitle Sync",
            comment: "Header of the in-player screen for adjusting subtitle timing."
        )
        case .style: return "Subtitle Style"
        case .styleFont: return "Font"
        case .styleSystemFont: return "System Fonts"
        case .styleOutline: return "Shadow & Outline"
        case .styleBackground: return "Background"
        case .styleDual: return "Dual Subtitles"
        case .styleFileFormatting: return "File Formatting"
        }
    }

    @ViewBuilder
    private var subtitleBody: some View {
        switch subtitleScreen {
        case .tracks: subtitlePane
        case .download:
            SubtitleDownloadScreen(model: model, actions: actions, focus: $focus)
                .frame(minHeight: maximumBodyHeight, alignment: .top)
        case .sync:
            SubtitleSyncScreen(
                model: model, actions: actions, focus: $focus,
                allowsResetFocus: !awaitingSyncControlFocus,
                onControlFocus: { syncControlHasReceivedFocus = true }
            )
        case .style, .styleFont, .styleSystemFont, .styleOutline, .styleBackground, .styleDual, .styleFileFormatting:
            SubtitleStylePanel(
                screen: subtitleScreen,
                model: model,
                palette: palette,
                actions: actions,
                focus: $focus,
                openScreen: { openSubtitleScreen($0) },
                offersDualSubtitles: offersDualSubtitles
            )
        }
    }

    @ViewBuilder
    private var subtitlePane: some View {
        VStack(alignment: .leading, spacing: 2) {
            let rows = Self.subtitleRows(model: model, actions: actions)
            if rows.isEmpty {
                emptyRow("No subtitles")
            } else {
                #if os(tvOS)
                PlayerMenuRowStack(rows: rows, palette: palette, focus: $focus, subtitleTracks: true)
                #else
                PlayerMenuRowStack(rows: rows, palette: palette, focus: $focus)
                #endif
            }
            if model.subtitleDownload.canSearch {
                frostAwareDivider
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                downloadEntryRow
            }
        }
        .padding(.horizontal, 14)
    }

    private var downloadEntryRow: some View {
        Button {
            openSubtitleScreen(.download)
            if case .results = model.subtitleDownload.state {} else {
                actions.searchRemoteSubtitles(nil)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down").font(.body)
                Text("Download subtitles…").font(.body).lineLimit(1)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlayerMenuRowButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: .download)
    }

    private var enabledCircadianSchedule: NightShiftScheduleMode? {
        guard let settings = model.circadian?.settings, settings.isEnabled else { return nil }
        return settings.scheduleMode
    }

    private func openPlaybackScreen(_ screen: PlaybackScreen) {
        let previous = playbackScreen
        withAnimation(.easeInOut(duration: 0.28)) {
            playbackScreen = screen
        }
        let destination: FocusSlot? = switch (screen, previous) {
        case (.options, .zoom): .row(PlaybackOptionsPane.zoomSlot)
        case (.options, .circadian), (.options, .circadianLocation): .row(PlaybackOptionsPane.circadianSlot)
        case (.options, .upscaling): .row(PlaybackOptionsPane.upscalingSlot)
        case (.options, .version): .row(PlaybackOptionsPane.versionSlot)
        case (.circadian, .circadianLocation) where enabledCircadianSchedule == .solar:
            .row(PlaybackOptionsPane.circadianLocationSlot)
        default: preferredFocus
        }
        // The outgoing scroll host can clear FocusState before its replacement registers the destination.
        if case let .row(slot) = destination, model.circadian != nil, model.engineCapabilities.contains(.videoZoom),
           screen == .circadian || (screen == .options && slot == PlaybackOptionsPane.circadianSlot) {
            circadianEntrySlot = slot
        } else {
            circadianEntrySlot = nil
        }
        restoreFocus(destination)
    }

    private func openAudioScreen(_ screen: AudioScreen) {
        syncControlHasReceivedFocus = false
        withAnimation(.easeInOut(duration: 0.28)) { audioScreen = screen }
        if screen == .sync { return }
        #if os(tvOS)
        if screen == .options, model.systemAudio.values[.enhanceDialogue] != nil {
            restoreFocus(.row(SystemPlaybackAudioSetting.enhanceDialogue.rawValue))
        } else {
            restoreFocus(preferredFocus)
        }
        #endif
    }

    @ViewBuilder
    private var audioBody: some View {
        if audioScreen == .sync {
            AudioSyncScreen(
                model: model, actions: actions, focus: $focus,
                allowsResetFocus: !awaitingSyncControlFocus,
                onControlFocus: { syncControlHasReceivedFocus = true }
            )
        } else {
            #if os(tvOS)
            if audioScreen == .dialogue {
                PlayerMenuRowStack(
                    rows: Self.dialogueRows(model: model, selected: {
                        if audioScreen == .dialogue { openAudioScreen(.options) }
                    }),
                    palette: palette, focus: $focus
                )
                .padding(.horizontal, 14)
            } else {
                let rows = Self.audioRows(model: model, actions: actions, hasSonos: sonos != nil, openDialogue: { openAudioScreen(.dialogue) })
                PlayerOptionsInputScope(
                    screen: audioScreen, rows: rows.compactMap(\.submenu), focus: $focus,
                    content: AudioPaneView(rows: rows, palette: palette, focus: $focus, close: close)
                )
            }
            #else
            AudioPaneView(rows: Self.audioRows(model: model, actions: actions, hasSonos: sonos != nil), palette: palette, focus: $focus, close: close)
            #endif
        }
    }

    #if os(tvOS)
    static func dialogueRows(model: PlayerControlsModel, selected: @escaping () -> Void = {}) -> [TrackRow] {
        let audio = model.systemAudio
        guard audio.dialogueLevel != nil else { return [] }
        return SystemDialogueLevel.choices.map { level in
            TrackRow(
                id: -200 - level.rawValue, header: nil, title: Text(level.title), subtitle: nil,
                isSelected: audio.dialogueLevel == level, isToggle: false,
                action: {
                    Task {
                        await audio.setDialogueLevel(level)
                        if !Task.isCancelled, audio.pending.isEmpty,
                           audio.failure == nil, audio.dialogueLevel == level { selected() }
                    }
                }
            )
        }
    }
    #endif

    static func availableSubtitleScreen(
        _ screen: SubtitleScreen, model: PlayerControlsModel, offersDualSubtitles: Bool
    ) -> SubtitleScreen {
        let screen = screen == .styleDual && !offersDualSubtitles ? .style : screen
        if screen.isStyleFamily && screen != .styleDual && !model.subtitleStyleAdjustable {
            return .tracks
        }
        return screen
    }

    private func reconcileSubtitleScreen() {
        guard category == .subtitles else { return }
        let available = Self.availableSubtitleScreen(
            subtitleScreen, model: model, offersDualSubtitles: offersDualSubtitles
        )
        if available != subtitleScreen { openSubtitleScreen(available) }
    }

    private func openSubtitleScreen(_ screen: SubtitleScreen) {
        let screen = Self.availableSubtitleScreen(
            screen, model: model, offersDualSubtitles: offersDualSubtitles
        )
        syncControlHasReceivedFocus = false
        if !subtitleScreen.isStyleFamily && screen.isStyleFamily {
            var snap = Transaction()
            snap.disablesAnimations = true
            withTransaction(snap) {
                bodyHeight = min(bodyHeight, maximumBodyHeight)
            }
        }
        withAnimation(.easeInOut(duration: 0.28)) {
            subtitleScreen = screen
        }
        if screen == .sync { return }
        restoreFocus(preferredFocus)
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(.title3)
            .plozzForeground(.secondary)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
    }

    static func subtitleRows(model: PlayerControlsModel, actions: PlayerOptionsActions) -> [TrackRow] {
        guard model.hasSelectableSubtitles else { return [] }
        return model.subtitleOptions.enumerated().map { index, option in
            TrackRow(
                id: index,
                header: nil,
                title: option.title,
                subtitle: nil,
                isSelected: option.isSelected,
                isToggle: false,
                isExternal: option.isExternal,
                action: { actions.selectSubtitle(option.id) }
            )
        }
    }

    static func audioRows(
        model: PlayerControlsModel, actions: PlayerOptionsActions,
        hasSonos: Bool = false,
        openDialogue: @escaping () -> Void = {}
    ) -> [TrackRow] {
        var rows: [TrackRow] = []
        var index = 0
        for option in model.audioOptions where model.hasSelectableAudio {
            rows.append(TrackRow(
                id: index,
                header: nil,
                title: option.title,
                subtitle: nil,
                isSelected: option.isSelected,
                isToggle: false,
                marqueeTitle: true,
                action: { actions.selectAudio(option.id) }
            ))
            index += 1
        }
        if model.engineCapabilities.contains(.dialogEnhance) {
            rows.append(TrackRow(
                id: index,
                header: nil,
                title: Text("Dialog Enhance"),
                subtitle: Text("Boost speech clarity in loud mixes"),
                isSelected: model.dialogEnhanceEnabled,
                isToggle: true,
                action: { actions.setDialogEnhance(!model.dialogEnhanceEnabled) }
            ))
            index += 1
        }
        #if os(tvOS)
        let audio = model.systemAudio
        var adjustments: [TrackRow] = []
        for setting in audio.availableSettings {
            if hasSonos, setting == .reduceLoudSounds { continue }
            let enabled = audio.values[setting] == true
            let submenu: PlayerOptionsRowSpec? = setting == .enhanceDialogue
                ? audio.dialogueLevel.map { level in
                    .init(slot: setting.rawValue, title: setting.title,
                          kind: .submenu(summary: Text(level.title), open: openDialogue))
                } : nil
            adjustments.append(TrackRow(
                id: setting.rawValue,
                header: nil,
                title: Text(setting.title),
                subtitle: nil,
                isSelected: submenu == nil && enabled,
                isToggle: submenu == nil,
                isUpdating: audio.pending.contains(setting),
                submenu: submenu,
                action: {
                    if submenu != nil {
                        openDialogue()
                    } else {
                        Task { await audio.setEnabled(!enabled, for: setting) }
                    }
                }
            ))
        }
        if model.engineCapabilities.contains(.volumeBoost) {
            let slot = -102
            let boost = model.volumeBoost
            let surround = model.engineCapabilities.contains(.surroundVolumeBoost)
            let track = model.audioOptions.first(where: \.isSelected)?.id
            let step: (Int) -> Void = { direction in
                guard model.engineCapabilities.contains(.volumeBoost),
                      model.engineCapabilities.contains(.surroundVolumeBoost) == surround,
                      model.audioOptions.first(where: \.isSelected)?.id == track else { return }
                actions.setVolumeBoost(model.volumeBoost.stepped(direction), surround)
            }
            let value = boost == .off ? Text("Off")
                : Text(Double(boost.rawValue) / 100, format: .percent)
            let option = PlayerOptionsRowSpec(slot: slot, title: "Volume Boost",
                                              kind: .number(value: value, step: step))
            adjustments.append(TrackRow(
                id: slot, header: nil, title: Text(option.title), subtitle: nil,
                isSelected: false, isToggle: false, submenu: option,
                action: { step(1) }
            ))
        }
        if !adjustments.isEmpty, !rows.isEmpty { rows[0].startsSection = true }
        rows = adjustments + rows
        #endif
        return rows
    }

    static func versionRows(
        model: PlayerControlsModel, locale: Locale = .current, close: @escaping () -> Void
    ) -> [TrackRow] {
        model.versions.options.enumerated().map { index, option in
            let presentation = MediaVersion.PickerPresentation(option.version, locale: locale)
            return TrackRow(
                id: index, header: nil,
                title: presentation.title.map { Text(verbatim: $0) } ?? Text("Original"),
                subtitle: presentation.releaseName.map { Text(verbatim: $0) },
                isSelected: option.isSelected, isToggle: false,
                facts: presentation.supplementalFacts.isEmpty ? nil
                    : Text(verbatim: presentation.supplementalFacts.joined(separator: " · ")),
                titleLineLimit: nil,
                versionPresentation: presentation,
                action: {
                    withAnimation { close() }
                    model.versions.select(option.id)
                }
            )
        }
    }

    static func selectedRowIndex(for category: Category, model: PlayerControlsModel, hasSonos: Bool = false) -> Int {
        let actions = PlayerOptionsActions()
        switch category {
        case .version:
            return model.versions.options.firstIndex(where: \.isSelected) ?? 0
        case .subtitles:
            return subtitleRows(model: model, actions: actions).first(where: { $0.isSelected })?.id ?? 0
        case .audio:
            let rows = audioRows(model: model, actions: actions, hasSonos: hasSonos)
            return rows.first(where: { !$0.isToggle && $0.isSelected })?.id ?? rows.first?.id ?? 0
        case .playback:
            return PlaybackOptionsPane.rows(model: model, zoom: model.videoZoom, actions: actions, openScreen: { _ in }).first?.slot ?? 0
        case .info, .cast, .chapters, .episodes, .playlist, .continueWatching:
            return 0
        }
    }
}
#endif

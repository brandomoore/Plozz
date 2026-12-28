#if canImport(SwiftUI) && canImport(UIKit)
import CoreModels
import CoreUI
import SwiftUI

/// The transport's floating options panel — Audio, Subtitles (with its Style,
/// Sync and Download screens), Playback, A/V Sync and Version — as one component
/// every player hosts, so a live channel's menus are the VOD player's menus.
///
/// The host decides which menu is open, where the panel sits and where focus
/// returns when it closes; the panel owns everything inside it: its header, its
/// measured height morph, its Subtitles sub-screens and the focus they take.
/// Hosts give each opened menu its own identity (`.id(category)`), so a fresh
/// open starts from the menu's remembered height rather than the last one's.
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
    /// Which Subtitles screen shows. The host owns it: it resets it on open and
    /// reads it to know when the Style editor is up.
    @Binding var subtitleScreen: SubtitleScreen
    @Binding var playbackScreen: PlaybackScreen
    @Binding var audioScreen: AudioScreen
    let videoZoom: PlayerVideoZoomModel
    let additionalPlaybackRows: [PlayerOptionsRowSpec]
    /// Each menu's last measured height, remembered across opens so a reopen
    /// lays out at its settled size from the first frame (see `bodyHeight`).
    @Binding var heightCache: [Category: CGFloat]
    @FocusState.Binding var focus: FocusSlot?
    /// Closes the panel: a picked version plays straight away.
    let close: () -> Void
    /// Bumped by the host's Menu handling to return from a submenu.
    let backRequest: Int
    /// Whether the host can show a second subtitle line (a live channel can't).
    let offersDualSubtitles: Bool
    /// Space for the entire panel, after the host removes its top/bottom insets.
    /// Measured from that player's viewport, never the device's screen bounds.
    let maximumHeight: CGFloat

    @Environment(\.locale) private var locale

    /// The panel body's measured natural height, driving the glass box's height.
    @State private var bodyHeight: CGFloat
    @State private var headerHeight: CGFloat = 0
    /// Which menu `bodyHeight` was last measured for: a first measurement snaps,
    /// a later one within the same menu (tracks ↔ Style) animates.
    @State private var measuredFor: Category?
    @State private var syncControlHasReceivedFocus = false
    @State private var returningToCircadianLocationRow = false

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
        // Seed the box height from the last time this menu was open so it renders
        // in the measured (ScrollView) branch immediately — no pre-measure→measured
        // structural swap that would rebuild the rows and knock initial focus to
        // the top. A miss (first open) falls back to 0 → pre-measure branch, and
        // leaves it unmeasured so the first measurement snaps.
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
                let rows = Self.audioRows(model: model, actions: actions)
                if case let .row(id) = focus, !rows.contains(where: { $0.id == id }) {
                    restoreFocus(rows.first.map { .row($0.id) } ?? .subBack)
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
                if returningToCircadianLocationRow, playbackScreen == .circadian,
                   slot == .row(PlaybackOptionsPane.circadianLocationSlot) {
                    returningToCircadianLocationRow = false
                }
            }
            .onChange(of: enabledCircadianSchedule) { _, mode in
                guard category == .playback, mode != .solar else { return }
                returningToCircadianLocationRow = false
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
                // When search results land (async) while the Download screen is open,
                // move focus onto the first result so it's immediately actionable —
                // instead of leaving it parked on Back. Deferred for the same reason
                // as panel-open focus: let tvOS's own pass run first, then land ours.
                guard category == .subtitles, subtitleScreen == .download else { return }
                if case .results = state { restoreFocus(.row(0)) }
            }
    }

    /// True while the Style editor (or one of its detail screens) is up.
    private var styleEditing: Bool {
        category == .subtitles && subtitleScreen.isStyleFamily
    }

    private var awaitingSyncControlFocus: Bool {
        ((category == .audio && audioScreen == .sync)
            || (category == .subtitles && subtitleScreen == .sync))
            && !syncControlHasReceivedFocus
    }

    /// Where focus lands in this menu as it opens or changes screen.
    var preferredFocus: FocusSlot? {
        Self.preferredFocus(
            for: category, subtitleScreen: subtitleScreen, model: model,
            offersDualSubtitles: offersDualSubtitles, playbackScreen: playbackScreen,
            zoomMode: videoZoom.settings.mode, audioScreen: audioScreen, additionalPlaybackRows: additionalPlaybackRows
        )
    }

    /// The focus target a freshly-opened menu should land on: the active/selected
    /// row for the track lists, the first available delay row for Sync, and the
    /// right control for each Subtitles screen. Card tabs land on their tab.
    static func preferredFocus(
        for panel: Category, subtitleScreen: SubtitleScreen, model: PlayerControlsModel,
        offersDualSubtitles: Bool = true,
        playbackScreen: PlaybackScreen = .options,
        zoomMode: PlayerVideoZoom.Mode? = nil,
        audioScreen: AudioScreen = .options,
        additionalPlaybackRows: [PlayerOptionsRowSpec] = []
    ) -> FocusSlot? {
        let subtitleScreen = model.subtitleStyleAdjustable ? subtitleScreen : availableSubtitleScreen(
            subtitleScreen, model: model, offersDualSubtitles: offersDualSubtitles
        )
        switch panel {
        case .info, .cast, .chapters, .episodes, .playlist, .continueWatching:
            // The tab, not the card: the row above the card behaves like a
            // segmented control, so opening lands there and a further Down press
            // steps into the card's actions.
            return .button(panel)
        case .subtitles:
            switch subtitleScreen {
            case .tracks:
                return model.subtitleTrackListFocus
            case .download:
                // Land on the first result when we have them; while still searching
                // (no rows yet) rest on Back. An async results arrival is handled by
                // an onChange that moves focus onto the first row.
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
            return audioRows(model: model, actions: PlayerOptionsActions()).isEmpty
                ? .subBack : .row(selectedRowIndex(for: panel, model: model))
            #else
            return .row(selectedRowIndex(for: panel, model: model))
            #endif
        case .version:
            return .row(selectedRowIndex(for: panel, model: model))
        case .sync:
            if model.engineCapabilities.contains(.audioDelay) { return .row(0) }
            if model.engineCapabilities.contains(.subtitleDelay) { return .row(10) }
            return nil
        }
    }

    /// Move focus after the current view update settles. Opening a menu or
    /// swapping its screen makes tvOS run its own default focus pass in the same
    /// update; a single deferred write lands after it rather than racing it.
    private func restoreFocus(_ slot: FocusSlot?) {
        guard let slot else { return }
        DispatchQueue.main.async { focus = slot }
    }

    /// Playback keeps its parent width in submenus so the Back control and localized
    /// title fit without wrapping or moving the menu's horizontal anchor.
    func panelWidth(for category: Category) -> CGFloat {
        Self.width(for: category == .playback && playbackScreen == .version ? .version : category, subtitleScreen: subtitleScreen)
    }

    static func width(for category: Category, subtitleScreen: SubtitleScreen) -> CGFloat {
        switch category {
        case .version: return 860
        // The Download screen lists scene-release filenames; it's wider than the
        // other menus, and the title marquee-scrolls the rest on focus, so it needs
        // room to be readable without being absurdly wide.
        case .subtitles where subtitleScreen == .download: return 860
        case .subtitles: return SubtitleStylePanel.panelWidth
        #if os(tvOS)
        case .audio: return 580
        #endif
        default: return standardWidth
        }
    }

    /// The tallest a scrollable list (track list / Audio / Speed / Sync) may grow
    /// before it clamps + scrolls. Style screens use the remaining host viewport.
    private static let panelBodyMaxHeight: CGFloat = 440

    static func bodyHeightLimit(maximumHeight: CGFloat, headerHeight: CGFloat, styleFamily: Bool) -> CGFloat {
        guard maximumHeight.isFinite, headerHeight.isFinite else { return 0 }
        let available = max(0, maximumHeight - max(0, headerHeight) - PlozzFrostedSurface.dividerHeight)
        return styleFamily ? available : min(panelBodyMaxHeight, available)
    }

    private var maximumBodyHeight: CGFloat {
        Self.bodyHeightLimit(maximumHeight: maximumHeight, headerHeight: headerHeight, styleFamily: styleEditing)
    }

    /// The floating options panel for every non-info category. A *single*
    /// measured-height container (no per-screen swap), so navigating between screens
    /// — the track list, the Style editor, and its sub-screens — animates ONLY the
    /// glass box's height while the rows stay put:
    ///
    /// - The body is laid out inside a `ScrollView` and its natural height measured
    ///   via `PanelBodyHeightKey`; that value drives the box height, animated in
    ///   `onPreferenceChange` (a plain `.animation(_, value:)` doesn't reliably fire
    ///   for preference-driven state — it settles a frame after layout).
    /// - Style screens are top-pinned and scroll at the host's viewport limit. The
    ///   track / Audio / Speed / Sync lists clamp to `panelBodyMaxHeight` and scroll.
    /// - Because the track list and the Style editor share this one container, tapping
    ///   Edit *morphs* the box height from the track-list height up to the Style
    ///   height instead of swapping one panel for another (which read as a jump).
    /// A separator matched to the surface it is drawn on.
    ///
    /// Replaces `Divider().background(...)`, which draws TWO things: the
    /// system divider and a white wash behind it. Over glass the refraction hid
    /// the doubling; over frost, which is lighter and flat, it read as a
    /// brighter, thicker line than the panel's own edge — the same idea at two
    /// different weights on one surface.
    private var frostAwareDivider: some View {
        // HDR-compensated like the borders, and for the same reason: this sits
        // inside the panel whose edge it has to match, and both are drawn into a
        // signal that maps SDR white brighter than SDR mode does.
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
        // Hard-swap the panel chrome + content on the tracks↔Style flip instead of
        // cross-fading it. `styleEditing` toggles ONLY on tracks→Style, and the
        // ambient `.animation(.easeInOut, value: styleEditing)` up in `body` would
        // otherwise capture this content-identity change and dissolve the track list
        // into the Style editor: the header title ("Subtitles"→"Subtitle Style") and
        // the rows ghost over each other, and the taller editor spills past the
        // still-growing box. Nil-ing animation for styleEditing-driven changes on the
        // whole panel makes header + rows swap instantly — exactly how the Style
        // *sub-screen* morphs already behave (they don't flip styleEditing, so they
        // never cross-fade). Only the box height then animates, via the explicit
        // `withAnimation` in `onPreferenceChange`: "animate the container, not what's
        // inside." The Spacer/transport layout flip keeps its animation (that modifier
        // lives on `body`, above this override).
        .animation(nil, value: styleEditing)
        // Content swaps INSTANTLY on a subtitle sub-screen change (track list ↔
        // Download ↔ Style): only the glass container should animate, never the rows
        // ghosting into each other. The container's width/height animate via the
        // explicit `withAnimation` in `openSubtitleScreen` + the height morph in
        // `onPreferenceChange` — both of which sit OUTSIDE this nil scope.
        .animation(nil, value: subtitleScreen)
        .animation(nil, value: playbackScreen)
        .animation(nil, value: audioScreen)
        .frame(width: panelWidth(for: category), alignment: .leading)
        // Stay inside the host even before the header's first measurement. Keep
        // short menus content-sized instead of stretching them to this ceiling.
        .frame(maxHeight: max(0, maximumHeight), alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(PanelGlassBackground())
        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        // Drive the height change explicitly (see note above). The first
        // measurement for a given panel snaps in (no grow-from-zero / no
        // shrink-from-stale); later changes *within the same panel* (the
        // tracks↔Style morph) animate.
        .onPreferenceChange(PanelBodyHeightKey.self) { heights in
            // Only ever read the currently-open panel's own height. A closing panel
            // keeps reporting its (tall) height through its 0.2s exit transition; by
            // keying on category we ignore it entirely instead of letting it size the
            // panel that's replacing it.
            let panel = category
            guard let newHeight = heights[panel],
                  newHeight > 0,
                  newHeight != bodyHeight
            else { return }
            // Remember this panel's natural height so the next open can seed it and skip
            // the pre-measure→measured swap (see heightCache). For Subtitles only
            // cache the tracks-list height — a fresh open always starts on the track list,
            // so we must not seed it with the taller Style-editor height.
            if (panel != .subtitles || subtitleScreen == .tracks)
                && (panel != .playback || playbackScreen == .options)
                && (panel != .audio || audioScreen == .options) {
                heightCache[panel] = newHeight
            }
            if measuredFor != panel {
                // First measurement for THIS panel → snap to its natural size.
                // This write runs *inside* the ambient `.animation(value: openPanel)` of
                // the host
                // transaction that opening the panel started, so without explicitly
                // disabling animations the height correction would be interpolated and
                // the box would visibly resize on open. Disable animation for the snap
                // only; the tracks↔Style morph below keeps its explicit animation.
                measuredFor = panel
                var snap = Transaction()
                snap.disablesAnimations = true
                withTransaction(snap) { bodyHeight = newHeight }
            } else {
                // Same panel, content morphed (tracks↔Style) → animate the box.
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
        // Equal top/bottom gutter so the first/last row's focus card sits the same
        // distance from the panel edge as its left/right gutter (18) — see the row
        // style's concentric card inset.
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
            // A scrolled city list or schedule must not carry its offset into
            // the shorter parent menu when Back restores the entry row.
            .id(category == .playback && (playbackScreen == .circadian || playbackScreen == .circadianLocation)
                ? playbackScreen : nil)
        } else {
            // Pre-measurement (first frame of a fresh open — always the track list,
            // as the Style editor is only reached from it). Render the body as a plain
            // VStack clamped to the cap.
            //
            // CRITICAL: a flexible `.frame(maxHeight:)` is GREEDY — given a tall
            // proposal (the bottom cluster proposes far more than the cap) it fills to
            // the cap regardless of content, so a 2-row Audio menu would paint at 440
            // and then shrink to its real ~166 once measured. Wrapping it in an outer
            // `.fixedSize(vertical:)` feeds the frame a nil proposal, so it falls back
            // to the child's ideal height clamped to the cap = min(content, cap). Now
            // the first painted frame equals the settled measured height for BOTH a
            // short list (→ its natural height) and a long 30-track list (→ the cap),
            // leaving zero height delta to animate on open.
            // The GeometryReader still reports the true content height for the handoff
            // to the scrolling branch, which enables scrolling for over-cap lists.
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
                returningToLocation: returningToCircadianLocationRow,
                openScreen: openPlaybackScreen
            )
        case .sync: SyncPaneView(model: model, actions: actions, focus: $focus)
        // Card tabs render in the bottom card, never in the floating menu.
        case .info, .cast, .chapters, .episodes, .playlist, .continueWatching: EmptyView()
        }
    }

    /// Header of the floating panel: the screen title, plus — on the Subtitles
    /// track list — a trailing ✎ Edit (appearance) button, and — on a Subtitles
    /// sub-screen — a leading Back chevron.
    @ViewBuilder
    private func panelHeader(for category: Category) -> some View {
        HStack(spacing: 14) {
            // On a Subtitles sub-screen (Style / Download), the Back control lives
            // in the header — leading the title — so it mirrors the other menus
            // rather than floating inside the scrollable content.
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
                .disabled(awaitingSyncControlFocus || returningToCircadianLocationRow)
                // Pull the chip past the header gutter so it hugs the panel's
                // leading edge, concentric with the rounded corner.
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
                // Timing (Sync) chip — only when the app's overlay owns the active
                // subtitle, so the app-side offset can actually shift it. Sits left
                // of Style; opens a compact delay screen. Icon-only (clock) so the
                // header fits the title plus both chips.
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
        // Group the header as a focus section so directional focus can reach it
        // from anywhere below — e.g. pressing Up from the right (+) chip of the
        // sync stepper lands on Back even though nothing is geometrically above it.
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

    /// The Subtitles panel is a small master flow: the track list (default), a
    /// Download screen (from the trailing row) and a Style screen (from ✎ Edit).
    @ViewBuilder
    private var subtitleBody: some View {
        switch subtitleScreen {
        case .tracks: subtitlePane
        case .download:
            // Pin the Download screen to the panel's max body height so it opens to a
            // stable size and stays put across its states (searching → results →
            // downloading → added). Without this floor the short "searching"/"added"
            // states would collapse the box and the results list would then grow it
            // back — a visible shrink-then-expand. A tall results list still scrolls
            // (the enclosing morphingBody caps + scrolls at this same height).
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

    /// The Subtitles track list: one full-width column of selectable tracks
    /// (incl. "Off"), then a trailing "Search for subtitles…" row. Full width so
    /// a rich label ("Spanish (SDH, PGS)") never truncates.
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
            // The divider sets the download row apart; with nothing to download
            // it would only be a line under the last track.
            if model.subtitleDownload.canSearch {
                frostAwareDivider
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                downloadEntryRow
            }
        }
        .padding(.horizontal, 14)
    }

    /// "Looked through them all, found nothing → get more." Kept at the END of
    /// the list so it surfaces exactly when it's needed (few / no tracks) and
    /// stays out of the way when there are many.
    private var downloadEntryRow: some View {
        Button {
            openSubtitleScreen(.download)
            // Kick off a search on entry (idempotent: while results already show,
            // re-opening won't wipe them — the VM only re-searches on demand).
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
        // The city list has its own scroll host. Keep competing rows out of
        // the return handoff until native focus lands on Location in the new host.
        returningToCircadianLocationRow = screen == .circadian && previous == .circadianLocation
            && enabledCircadianSchedule == .solar
        withAnimation(.easeInOut(duration: 0.28)) {
            playbackScreen = screen
        }
        if screen == .options {
            switch previous {
            case .zoom: restoreFocus(.row(PlaybackOptionsPane.zoomSlot))
            case .circadian, .circadianLocation: restoreFocus(.row(PlaybackOptionsPane.circadianSlot))
            case .upscaling: restoreFocus(.row(PlaybackOptionsPane.upscalingSlot))
            case .version: restoreFocus(.row(PlaybackOptionsPane.versionSlot))
            case .options: restoreFocus(preferredFocus)
            }
        } else if returningToCircadianLocationRow {
            restoreFocus(.row(PlaybackOptionsPane.circadianLocationSlot))
        } else {
            restoreFocus(preferredFocus)
        }
    }

    private func openAudioScreen(_ screen: AudioScreen) {
        syncControlHasReceivedFocus = false
        withAnimation(.easeInOut(duration: 0.28)) { audioScreen = screen }
        // The stepper owns a native hosting boundary, not the panel's FocusState.
        // Keep competing controls ineligible until it reports actual entry.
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
                let rows = Self.audioRows(model: model, actions: actions, openDialogue: { openAudioScreen(.dialogue) })
                PlayerOptionsInputScope(
                    screen: audioScreen, rows: rows.compactMap(\.submenu), focus: $focus,
                    content: AudioPaneView(rows: rows, palette: palette, focus: $focus, close: close)
                )
            }
            #else
            AudioPaneView(rows: Self.audioRows(model: model, actions: actions), palette: palette, focus: $focus, close: close)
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
        // Entering the Style editor from the (non-style) track list flips the body
        // from the compact list cap to the larger Style viewport. At this point
        // `bodyHeight` still holds the track list's full measured content height,
        // which for a film with ~60 language tracks is ~2000pt — far past the cap it
        // was actually displayed at. Changing limits without clamping would snap the box to
        // that stale height and then shrink it down to the ~700pt editor: a violent
        // overshoot (invisible on short lists, where the stale height already ≈ the
        // editor height). Clamp the morph baseline to the height the list was really
        // showing so the box grows cleanly from the cap up to the editor instead of
        // collapsing into it from far above. The snap is un-animated; the subsequent
        // grow to the editor's true height animates via `onPreferenceChange`.
        if !subtitleScreen.isStyleFamily && screen.isStyleFamily {
            var snap = Transaction()
            snap.disablesAnimations = true
            withTransaction(snap) {
                bodyHeight = min(bodyHeight, maximumBodyHeight)
            }
        }
        // Animate the CONTAINER as the screen changes: setting `subtitleScreen`
        // inside an explicit animation animates the frame width (e.g. 520→720 for
        // the wider Download screen) and, via onPreferenceChange, the height. The
        // content is held instant by `.animation(nil, value: subtitleScreen)` on the
        // panel, so only the glass box glides; the rows swap without ghosting.
        withAnimation(.easeInOut(duration: 0.28)) {
            subtitleScreen = screen
        }
        if screen == .sync { return }
        // Defer the focus write to the next runloop tick (same mechanism as
        // panel-open, via `restoreFocus`). Swapping the header chips + rows for the
        // new sub-screen makes tvOS's focus engine run its own default pass in this
        // same update; a synchronous @FocusState write races it and the engine wins —
        // landing on the header Back chip instead of the intended row (e.g. Font at
        // the top of the Style editor). `preferredFocus` already encodes the
        // correct target for every sub-screen, so reuse it.
        restoreFocus(preferredFocus)
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(.title3)
            .plozzForeground(.secondary)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
    }

    /// Subtitle menu rows (one full-width column, including "Off"). Indexed from
    /// 0 in their own focus-slot space — safe because only one panel is open at a
    /// time, so audio and subtitle `.row` ids never coexist.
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

    /// A single track is metadata, not an action. System controls remain separate
    /// from any engine-local effect and use stable IDs across track-list changes.
    static func audioRows(
        model: PlayerControlsModel, actions: PlayerOptionsActions, openDialogue: @escaping () -> Void = {}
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

    static func selectedRowIndex(for category: Category, model: PlayerControlsModel) -> Int {
        let actions = PlayerOptionsActions()
        switch category {
        case .version:
            return model.versions.options.firstIndex(where: \.isSelected) ?? 0
        case .subtitles:
            // Open focused on the active subtitle (incl. "Off"), else the top row.
            return subtitleRows(model: model, actions: actions).first(where: { $0.isSelected })?.id ?? 0
        case .audio:
            let rows = audioRows(model: model, actions: actions)
            return rows.first(where: { !$0.isToggle && $0.isSelected })?.id ?? rows.first?.id ?? 0
        case .playback:
            return PlaybackOptionsPane.rows(model: model, zoom: model.videoZoom, actions: actions, openScreen: { _ in }).first?.slot ?? 0
        case .sync:
            return 0
        case .info, .cast, .chapters, .episodes, .playlist, .continueWatching:
            return 0
        }
    }
}
#endif

#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

/// The Info / Cast tab strip and the card it expands, as one drop-in view.
///
/// Exists so iPad gets the tvOS card rather than an imitation of it. The panels
/// themselves — `InfoPanelView`, `CastPanelView` — are shared verbatim; only the
/// thing that opens them differs, because a remote and a finger are not the same
/// instrument. tvOS keeps its own copy inside `PlayerControls`, where the strip
/// is entangled with the transport's focus choreography (entry targets, exit
/// guides, tab memory) in ways a touch surface has no use for.
///
/// The panels being reusable at all is the whole point: they were written
/// against `PlayerControlsModel` and a `@FocusState.Binding`, and `@FocusState`
/// compiles on iOS where it simply never engages. That is exactly right for
/// touch — the focused treatment never appears, the resting one always does, and
/// taps drive everything.
@available(tvOS, unavailable, message: "tvOS drives this from PlayerControls, which owns the focus choreography")
public struct PlayerTouchCardStrip: View {
    @Environment(\.playerTabletopControls) private var tabletop
    private let model: PlayerControlsModel
    private let player: PlayerViewModel?
    private let onRestart: () -> Void
    private let onNextEpisode: () -> Void
    private let onPreviousEpisode: () -> Void

    /// Whether a card is open, owned by the HOST.
    ///
    /// The host has to know, because dismissing by tapping above the card is its
    /// job: the tap lands on the video, which this view does not own and must
    /// not cover. Setting it false from out there closes whichever tab was open.
    @Binding private var isCardOpen: Bool
    /// Which tab is open. Private because `PlayerControls.Category` is internal
    /// to this module, and exposing it would drag the transport's whole
    /// vocabulary into the app shells for no benefit.
    @State private var openPanel: PlayerControls.Category?
    @State private var pendingTabRise: UUID?
    /// Required by the shared panels and deliberately inert here: nothing on a
    /// touch surface takes focus, so every control renders in its resting state.
    @FocusState private var focus: PlayerControls.FocusSlot?
    @State private var castDetailPerson: MediaPerson?
    @State private var castCloseRequest = 0
    /// The width the strip has actually been given, which decides the card's
    /// layout. Measured rather than inferred from idiom or size class: an iPad
    /// window can be dragged to any width, and the card has to answer for the
    /// one it got.
    @State private var stripWidth: CGFloat = 0
    /// The space the player has, which the HOST measures: this view is only as
    /// tall as its own content, so its height says nothing about how much of the
    /// screen a card may take.
    private let availableSize: CGSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var cardCurve: Animation? {
        tabletop && reduceMotion ? nil : .easeInOut(duration: 0.24)
    }

    private var panelTransition: AnyTransition {
        .scale(scale: 0.94, anchor: .bottom).combined(with: .opacity)
    }

    private func setPanel(_ panel: PlayerControls.Category?) {
        if tabletop, !reduceMotion, !isCardOpen, let panel {
            let rise = UUID()
            pendingTabRise = rise
            withAnimation(cardCurve) {
                openPanel = panel
                isCardOpen = true
            } completion: {
                // A dismissal or a new opening can interrupt the rise.
                guard pendingTabRise == rise else { return }
                withAnimation(.easeOut(duration: 0.14)) {
                    pendingTabRise = nil
                }
            }
            return
        }
        // Move the transport and the tab row in the same transaction.
        withAnimation(cardCurve) {
            if panel == nil { pendingTabRise = nil }
            openPanel = panel
            if tabletop { isCardOpen = panel != nil }
        }
    }

    private var metrics: PlayerCardMetrics {
        // A possible song match sets the height for the whole strip, not just Info.
        let pairWidth = model.songRecognition.isAvailable ? stripWidth : nil
        return .resolved(forWidth: availableSize.width, height: availableSize.height,
                         infoPairWidth: pairWidth, tabletop: tabletop)
    }

    public init(
        model: PlayerControlsModel,
        availableSize: CGSize,
        isCardOpen: Binding<Bool>,
        player: PlayerViewModel? = nil,
        onRestart: @escaping () -> Void,
        onNextEpisode: @escaping () -> Void,
        onPreviousEpisode: @escaping () -> Void
    ) {
        self.model = model
        self.player = player
        self.availableSize = availableSize
        self._isCardOpen = isCardOpen
        self.onRestart = onRestart
        self.onNextEpisode = onNextEpisode
        self.onPreviousEpisode = onPreviousEpisode
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: tabletop ? 0 : PlayerTouchLayout.cardSpacing) {
            tabRow
                #if os(iOS)
                .playerCameraSafeRow()
                #endif
            if tabletop {
                // Reserve the space during the rise so inserting the card cannot move the tabs.
                Color.clear
                    .frame(height: isCardOpen ? metrics.cardHeight + PlayerTouchLayout.cardSpacing : 0)
                    .overlay(alignment: .top) {
                        if let openPanel, isCardOpen, pendingTabRise == nil {
                            panel(openPanel).padding(.top, PlayerTouchLayout.cardSpacing)
                                .transition(reduceMotion ? .identity : panelTransition)
                        }
                    }
                    .mask(Rectangle().padding(.horizontal, -PlayerTouchLayout.horizontalInset))
            } else if let openPanel {
                panel(openPanel)
                    .transition(panelTransition)
            }
        }
        .frame(maxHeight: tabletop && isCardOpen ? .infinity : nil, alignment: .bottom)
        // NO `.animation(_:value: openPanel)` here, and that is the fix rather
        // than an omission.
        //
        // The tab row does not move because anything inside this VStack moves. It
        // moves because the VStack gets TALLER and its parent is bottom-anchored,
        // so the parent re-lays it out higher up. A child's `.animation` modifier
        // scopes to that child's own attributes and cannot reach a repositioning
        // performed by its parent — so the row's travel was not animated at all.
        //
        // Both tabs therefore jumped... except the one just tapped, which had a
        // live animation scope of its own (`value: isPressed`) that caught the
        // geometry change and eased it. That is the whole "one tab animates
        // slowly, the other snaps into place" — not two rates, but one animated
        // tab and one unanimated one.
        //
        // `withAnimation` at each mutation opens a GLOBAL transaction instead,
        // which every dependent layout inherits — including the parent's.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { stripWidth = $0 }
        .environment(\.playerCardMetrics, metrics)
        .environment(\.mediaBadgeScale, metrics.badgeScale)
        .task {
            if PlayerScreenshotHook.pendingPanel == .info {
                PlayerScreenshotHook.pendingPanel = nil
                setPanel(.info)
            }
        }
        // Kept in step both ways: this view decides WHICH tab is open, the host
        // only ever needs to know THAT one is, and to be able to close it.
        .onChange(of: openPanel) { _, panel in
            if !tabletop { isCardOpen = panel != nil }
            // Leaving the Cast tab by ANY route drops the person it was showing.
            //
            // `castDetailPerson` is owned out here so the panel can be rebuilt
            // without losing it, but the panel's own `isExpanded` is not — it is
            // internal state that dies with the view. So a card dismissed from
            // outside (tapping the video, switching to Info, hiding the controls)
            // came back holding a person with the drill collapsed: the pane
            // renders, its contents are hidden because the drill never "opened",
            // and every face stays disabled behind it because a detail is
            // notionally still up. Hence a dead list and a nameless pane until
            // the player was closed and reopened.
            //
            // Only Back cleared it before, being the one exit that runs the
            // panel's own close.
            if panel != .cast { castDetailPerson = nil }
        }
        .onChange(of: isCardOpen) { _, open in
            // Dismissed from outside — a tap on the video. Same curve as opening,
            // and the same reason for the global transaction.
            if !open, openPanel != nil {
                setPanel(nil)
            }
        }
        .onChange(of: visibleTabs) { _, tabs in
            if let panel = openPanel, !tabs.contains(panel) {
                setPanel(nil)
            }
        }
    }

    private var visibleTabs: [PlayerControls.Category] {
        PlayerControls.Category.visibleCardTabs(model: model, player: player)
    }

    @ViewBuilder
    private var tabRow: some View {
        if let session = model.cinemaSession {
            HStack(spacing: 8) {
                if !visibleTabs.isEmpty {
                    tabs.frame(minWidth: visibleTabs.count == 1 ? 64 : 128)
                } else {
                    Spacer(minLength: 0)
                }
                if !isCardOpen {
                    PlayerCinemaButtons(session: session, focus: $focus)
                        .layoutPriority(1)
                        .reportSubtitleControlsFrame(in: model.subtitleLayout, region: .tab("cinema"))
                }
            }
        } else {
            tabs
        }
    }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(visibleTabs, id: \.self) { category in
                    tab(category, title: Text(category.title))
                        .accessibilityIdentifier(category.tabAccessibilityID)
                }
                if !tabletop { Spacer(minLength: 20) }
            }
            .frame(minWidth: tabletop ? tabWidth : nil)
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabWidth = $0 }
        .scrollClipDisabled(model.cinemaSession == nil || isCardOpen)
    }

    @State private var tabWidth: CGFloat = 0

    private func tab(_ category: PlayerControls.Category, title: Text) -> some View {
        Button {
            // Tapping the open tab closes it, so the same control both opens and
            // dismisses — there is no Menu button to fall back on here.
            setPanel(openPanel == category ? nil : category)
        } label: {
            if tabletop {
                title.fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 10)
            } else {
                title
            }
        }
        .playerTouchTab(selected: openPanel == category)
        .reportSubtitleControlsFrame(in: model.subtitleLayout, region: .tab(String(describing: category)))
        // Makes the whole pill tappable, including its padding.
        //
        // Without it only the glyph-sized label takes the tap and everything
        // around it falls through to the overlay's full-screen dismiss layer —
        // so pressing a tab read as tapping OFF the controls and hid them. The
        // same failure is documented on `playerTransportGlyph` in the iOS
        // overlay; a capsule here because that is the shape the style draws.
        .contentShape(Capsule(style: .continuous))
    }

    private func panel(_ category: PlayerControls.Category) -> some View {
        card(for: category)
            .reportSubtitleControlsFrame(in: model.subtitleLayout, region: .card)
            #if os(iOS)
            .playerCameraSafeRow()
            #endif
    }

    @ViewBuilder
    private func card(for category: PlayerControls.Category) -> some View {
        Group {
            switch category {
            case .chapters:
                if let player {
                    PlayerChapterPanel(model: model, spoilerSettings: player.spoilerSettings, focus: $focus) {
                        player.seekToChapter($0)
                        setPanel(nil)
                    }
                }
            case .cast:
                CastPanelView(
                    model: model,
                    focus: $focus,
                    detailPerson: $castDetailPerson,
                    closeRequest: $castCloseRequest,
                    isCardOpen: true,
                    revealClock: .easeInOut(duration: 0.24)
                )
            case .episodes, .playlist:
                if let player {
                    PlayerSequencePanel(
                        player: player,
                        source: category == .playlist ? .playlist : .episodes,
                        focus: $focus
                    )
                }
            case .continueWatching:
                if let player {
                    PlayerSequencePanel(player: player, source: .continueWatching, focus: $focus)
                }
            default:
                InfoPanelView(
                    model: model,
                    actions: touchActions,
                    focus: $focus,
                    onClose: { setPanel(nil) }
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("player-info-panel")
            }
        }
        .modifier(PlayerCardHeight(metrics: metrics))
        // Deliberately NOT clipped to the panel's rounded rectangle.
        //
        // Both panels already draw their own rounded glass, so a clip here buys
        // no corners — but it does re-clip the cast row, which spends effort
        // (`scrollClipDisabled`) escaping exactly this. That row is meant to run
        // past the card's edges so the first and last faces scroll in whole
        // rather than sliced, which is how it behaves on tvOS. Clipping to the
        // card put the slice back and bound the row to the card's width.
    }

    /// Only the three the Info panel actually calls. The rest of
    /// `PlayerOptionsActions` defaults to no-ops, and the touch player reaches
    /// tracks and speed through its own options menu rather than this card.
    private var touchActions: PlayerOptionsActions {
        var actions = PlayerOptionsActions()
        actions.restart = onRestart
        actions.playNextEpisode = onNextEpisode
        actions.playPreviousEpisode = onPreviousEpisode
        return actions
    }
}
#endif

/// The scrub bar for touch, drawn like the tvOS one.
///
/// A hand-built bar rather than a `Slider`, because the stock control brings a
/// grab handle and a fixed track that read as a form field rather than as a
/// timeline. Like `ScrubBar`, it is a thin capsule at rest and a thicker one
/// while touched, with a dimmer buffered fill behind the played portion.
/// Touch progress uses only the advancing fill, without a separate playhead.
///
/// It grows on touch-down and STAYS grown for the whole drag, which is the tvOS
/// behaviour and also the useful one — a bar that shrinks back the instant you
/// start moving gives up precision exactly when you asked for it.
@available(tvOS, unavailable, message: "tvOS has ScrubBar, which this deliberately mirrors")
public struct PlayerTouchScrubBar: View {
    private let currentSeconds: TimeInterval
    private let duration: TimeInterval
    private let bufferedFraction: Double
    private let segments: [MediaSegment]
    private let clipDurations: [TimeInterval]
    private let onScrub: (TimeInterval) -> Void
    private let onScrubbingChanged: (Bool) -> Void
    private let feedback: TouchFeedback

    @State private var isTouching = false
    @GestureState private var isDragging = false
    @State private var scrubStartSeconds: TimeInterval = 0

    /// Generous enough to hit without aiming, independent of the bar's own
    /// height — an 8pt target would be unusable, and thickening the bar to
    /// reach 44 would make it a slab.
    private static let touchTargetHeight: CGFloat = 44

    public init(
        currentSeconds: TimeInterval,
        duration: TimeInterval,
        bufferedFraction: Double,
        segments: [MediaSegment] = [],
        clipDurations: [TimeInterval] = [],
        onScrub: @escaping (TimeInterval) -> Void,
        onScrubbingChanged: @escaping (Bool) -> Void,
        feedback: TouchFeedback = .shared
    ) {
        self.currentSeconds = currentSeconds
        self.duration = duration
        self.bufferedFraction = bufferedFraction
        self.segments = segments
        self.clipDurations = clipDurations
        self.onScrub = onScrub
        self.onScrubbingChanged = onScrubbingChanged
        self.feedback = feedback
    }

    public var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let fraction = duration > 0 ? min(max(currentSeconds / duration, 0), 1) : 0

            PlayerTouchScrubTrack(
                width: width, progressFraction: fraction, bufferedFraction: bufferedFraction,
                segments: segments, duration: duration, isTouching: isTouching,
                clipDurations: clipDurations
            )
            .frame(maxHeight: .infinity, alignment: .center)
            .animation(.easeOut(duration: 0.12), value: isTouching)
            .contentShape(Rectangle())
            .gesture(
                // `minimumDistance: 0` so a tap anywhere on the bar seeks there
                // rather than needing a drag to register at all.
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, dragging, _ in dragging = true }
                    .onChanged { value in
                        if !isTouching {
                            scrubStartSeconds = currentSeconds
                            isTouching = true
                            onScrubbingChanged(true)
                        }
                        let x = min(max(value.location.x, 0), width)
                        onScrub(duration * Double(x / width))
                    }
                    .onEnded { value in
                        let x = min(max(value.location.x, 0), width)
                        onScrub(duration * Double(x / width))
                        isTouching = false
                        onScrubbingChanged(false)
                        if duration.isFinite, duration > 0, duration * Double(x / width) != scrubStartSeconds {
                            feedback.emit(.selection)
                        }
                    }
            )
        }
        .frame(height: Self.touchTargetHeight)
        .onChange(of: isDragging) { _, dragging in
            if !dragging, isTouching {
                isTouching = false
                onScrubbingChanged(false)
            }
        }
    }
}

@available(tvOS, unavailable)
struct PlayerTouchScrubTrack: View {
    let width: CGFloat
    let progressFraction: Double
    let bufferedFraction: Double
    let segments: [MediaSegment]
    let duration: TimeInterval
    let isTouching: Bool
    var clipDurations: [TimeInterval] = []
    private static let restingHeight: CGFloat = 8
    private static let touchedHeight: CGFloat = 20

    var body: some View {
        let height = isTouching ? Self.touchedHeight : Self.restingHeight
        ZStack(alignment: .leading) {
            PlayerScrubTrackSurface(height: height)
            Capsule().fill(Color.white.opacity(0.14))
                .frame(width: width * CGFloat(min(max(bufferedFraction, 0), 1)), height: height)
            PlayerTouchProgressFill(isActive: isTouching)
                .frame(width: width * CGFloat(progressFraction), height: height)
        }
        .mask {
            // The threshold stays fixed while the track expands on touch.
            PlayerSkipMarkerTrack(
                segments: segments, duration: duration, height: height, clipDurations: clipDurations,
                minimumSectionWidth: Self.touchedHeight
            )
            .equatable()
        }
        .frame(width: width, height: height)
    }
}

@available(tvOS, unavailable)
struct PlayerTouchProgressFill: View {
    let isActive: Bool

    var body: some View {
        Rectangle().fill(Color.white.opacity(isActive ? 0.9 : 0.62))
    }
}

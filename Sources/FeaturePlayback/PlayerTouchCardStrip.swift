#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

@available(tvOS, unavailable, message: "tvOS drives this from PlayerControls, which owns the focus choreography")
public struct PlayerTouchCardStrip: View {
    @Environment(\.playerTabletopControls) private var tabletop
    private let model: PlayerControlsModel
    private let player: PlayerViewModel?
    private let onRestart: () -> Void
    private let onNextEpisode: () -> Void
    private let onPreviousEpisode: () -> Void

    @Binding private var isCardOpen: Bool
    @State private var openPanel: PlayerControls.Category?
    @State private var pendingTabRise: UUID?
    @FocusState private var focus: PlayerControls.FocusSlot?
    @State private var castDetailPerson: MediaPerson?
    @State private var castCloseRequest = 0
    @State private var stripWidth: CGFloat = 0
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
                guard pendingTabRise == rise else { return }
                withAnimation(.easeOut(duration: 0.14)) {
                    pendingTabRise = nil
                }
            }
            return
        }
        withAnimation(cardCurve) {
            if panel == nil { pendingTabRise = nil }
            openPanel = panel
            if tabletop { isCardOpen = panel != nil }
        }
    }

    private var metrics: PlayerCardMetrics {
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
        .onChange(of: openPanel) { _, panel in
            if !tabletop { isCardOpen = panel != nil }
            // The selected person outlives the panel's expansion state. Keeping that
            // selection on exit can reopen a collapsed detail pane with every face
            // disabled.
            if panel != .cast { castDetailPerson = nil }
        }
        .onChange(of: isCardOpen) { _, open in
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
    }

    private var touchActions: PlayerOptionsActions {
        var actions = PlayerOptionsActions()
        actions.restart = onRestart
        actions.playNextEpisode = onNextEpisode
        actions.playPreviousEpisode = onPreviousEpisode
        return actions
    }
}
#endif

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

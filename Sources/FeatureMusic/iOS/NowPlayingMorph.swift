// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
#if os(iOS)
import SwiftUI
import CoreModels
import CoreUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Morph container (Candidate B: pure custom Liquid Glass)
enum PlayerPanel: Equatable, Hashable, CaseIterable {
    case queue
    case lyrics
}

struct NowPlayingMorphContainer: View {
    var playback: MusicPlayerAdapter
    @ObservedObject var ui: PlayerUIModel
    var minimize: CGFloat = 0
    var contentLeft: CGFloat = 0
    var hasBottomBar: Bool = true
    var wide: Bool = false
    let surfaceColorScheme: ColorScheme

    init(playback: MusicPlayerAdapter, ui: PlayerUIModel, minimize: CGFloat = 0,
         contentLeft: CGFloat = 0, hasBottomBar: Bool = true, wide: Bool = false,
         surfaceColorScheme: ColorScheme) {
        self.playback = playback
        self.ui = ui
        self.minimize = minimize
        self.contentLeft = contentLeft
        self.hasBottomBar = hasBottomBar
        self.wide = wide
        self.surfaceColorScheme = surfaceColorScheme
        _lyrics = State(initialValue: LyricsController(playback: playback))
    }

    @Environment(\.displayScale) private var displayScale
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy

    @State private var p: CGFloat = 0
    @State private var dragY: CGFloat = 0
    /// Overscroll callbacks can arrive during teardown and move the drawer again, so keep the
    /// latch set through collapse.
    @State private var dismissingViaPull = false
    @State private var receiving = false
    @State private var press = IslandPressState()

    @EnvironmentObject private var env: MusicPlayerEnvironment
    @EnvironmentObject private var toasts: ToastCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Rating writes don't propagate back through the playback engine, so the player must
    /// retain the optimistic value until the track changes.
    @State private var playerRating: Double?
    @State private var ratingPickerOpen = false
    @State private var ratingRevealActive = false
    @State private var ratingRevealPreview: Double?
    @State private var openPanel: PlayerPanel?
    @State private var panelP: CGFloat = 0
    @State private var panelBodyP: CGFloat = 0
    @State private var panelHeroP: CGFloat = 0
    @State private var panelSettled = false
    @State private var panelOpenNonce = 0
    @State private var panelTransition = 0
    @State private var panelWantsOpen: PlayerPanel?
    /// A fresh panel needs its first layout at zero progress, but reopening during a close
    /// doesn't trigger onAppear again.
    @State private var panelWasMounted = false
    @State private var panelDefaulted = false
    @State private var artSlotRect: CGRect?
    @State private var panelSwapFrom: PlayerPanel?
    @State private var panelSwapP: CGFloat = 1
    @State private var panelSwapGeneration = 0
    @State private var lyricsImmersive = false
    @State private var immersiveCountdown: Task<Void, Never>?
    @State private var reorderChromeHidden = false
    @State private var chromeRegionH: CGFloat = 0
    @State private var lyrics: LyricsController
    @State private var settled = false
    #if canImport(UIKit)
    @StateObject private var routeMonitor = AudioRouteMonitor()
    #endif
    @StateObject private var power = LowPowerModeObserver()

    @Environment(\.musicPlayerBackground) private var bgStyle
    @Environment(\.plozzReduceTransparency) private var plozzReduceTransparency
    @Environment(\.musicPlayerBlackout) private var blackout
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var artGrid: ArtworkColorGrid?

    private var chromeHidden: Bool { reorderChromeHidden || lyricsImmersive }

    private var artworkToken: String {
        guard let track = playback.currentTrack else { return "none" }
        return "\(track.id)|artwork:\(track.artwork?.url.absoluteString ?? "pending")"
    }
    private var prefetchToken: String {
        ([playback.currentTrack?.id] + playback.upNext.prefix(3).map { $0.id })
            .compactMap { $0 }.joined(separator: "|")
    }

    private static let pressScale: CGFloat = 1.04
    private static let pressSpring = Animation.spring(response: 0.28, dampingFraction: 0.62)
    private static let glowReleaseSpread: CGFloat = 4.5

    var body: some View {
        GeometryReader { safeGeo in
            let safeTop = safeGeo.safeAreaInsets.top
            let safeBottom = safeGeo.safeAreaInsets.bottom
            GeometryReader { geo in
                let short = geo.size.height - safeTop - safeBottom < Morph.shortHeight
                let columns = wide || short
                let presentation = playerPresentation(wide: columns, panel: openPanel)
                let m = Morph(width: geo.size.width, height: geo.size.height,
                              safeTop: safeTop, safeBottom: safeBottom,
                              safeLeading: safeGeo.safeAreaInsets.leading,
                              safeTrailing: safeGeo.safeAreaInsets.trailing,
                              pRaw: p, receiving: receiving,
                              isExpanded: ui.isFullPresented, minimize: minimize,
                              queue: columns ? 0 : panelP,
                              contentLeft: contentLeft,
                              hasBottomBar: hasBottomBar,
                              wide: wide,
                              presentation: presentation,
                              measuredArtRect: artSlotRect,
                              panelShift: (wide && !short) ? panelP : 0)
                ZStack(alignment: .topLeading) {
                    surface(m)
                    if m.p < 0.5 {
                        Color.clear
                            .frame(width: m.islandTapW, height: m.islandTapH)
                            .contentShape(Rectangle())
                            .onTapGesture { ui.isFullPresented = true }
                            .accessibilityElement()
                            .accessibilityIdentifier("mini-player")
                            .accessibilityLabel("Now Playing")
                            .accessibilityHint("Opens the full player")
                            .accessibilityAddTraits(.isButton)
                            .position(x: m.surfaceCenterX, y: m.islandTapCenterY)
                    }
                    // Interactive Liquid Glass adds its own press scale, which
                    // conflicts with the scale applied to the whole island.
                    if m.p < 0.5 {
                        IslandGlow(press: press, width: m.islandDropW,
                                   height: m.islandDropH, radius: m.radius)
                            .frame(width: m.islandDropW, height: m.islandDropH)
                            .position(x: m.surfaceCenterX, y: m.miniCenterY)
                            .allowsHitTesting(false)
                    }
                    IslandContent(playback: playback, onExpand: { ui.isFullPresented = true },
                                  collapse: m.dropT, pillWidth: m.islandDropW,
                                  maxPillWidth: m.islandW, wide: wide)
                        .frame(width: m.islandDropW, height: m.islandDropH)
                        .clipShape(Capsule())
                        .position(x: m.surfaceCenterX, y: m.miniCenterY)
                        .opacity(m.miniOpacity)
                        .allowsHitTesting(m.p < 0.5)
                    travelingArtwork(m)
                    Color.clear
                        .frame(width: m.islandDropW, height: m.islandTapH)
                        .onTouchChanged { active, loc in
                            guard m.p < 0.5 else { return }
                            press.location = loc      // instant, tracks the finger
                            withAnimation(Self.pressSpring) { press.pressed = active }
                            if active {
                                press.spread = 1      // snap back to natural width
                                withAnimation(.easeOut(duration: 0.16)) { press.glow = 1 }
                            } else {
                                withAnimation(.easeOut(duration: 0.45)) {
                                    press.glow = 0
                                    press.spread = Self.glowReleaseSpread
                                }
                            }
                        }
                        .position(x: m.surfaceCenterX, y: m.islandTapCenterY)
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .scaleEffect(press.pressed ? Self.pressScale : 1,
                             anchor: UnitPoint(x: m.surfaceCenterX / max(geo.size.width, 1),
                                               y: m.miniCenterY / max(geo.size.height, 1)))
                .onChange(of: ui.isFullPresented, initial: true) { _, want in
                    animate(to: want)
                }
                .onChange(of: playback.controller.presentationRequest?.id, initial: true) { _, id in
                    guard let id, let command = playback.controller.consumePresentation(id) else { return }
                    ui.isFullPresented = command != .minimize
                    if command == .queue { setPanel(.queue) }
                    if command == .lyrics { setPanel(.lyrics) }
                    if command == .nowPlaying { setPanel(nil) }
                }
                .overlayPreferenceValue(PlayerRatingAnchorKey.self) { anchor in
                    ZStack {
                        ratingPickerOverlay(anchor: anchor, geo: geo)
                        ratingRevealOverlay(anchor: anchor, geo: geo)
                    }
                }
                .onPreferenceChange(RatingRevealKey.self) { reveal in
                    if let reveal { ratingRevealPreview = reveal.preview }
                    ratingRevealActive = (reveal != nil)
                }
                .onChange(of: playback.currentTrack?.id) { _, _ in
                    playerRating = playback.currentTrack?.rating
                    ratingPickerOpen = false
                    lyrics.load(track: playback.currentTrack)
                }
                .onChange(of: playback.currentTrack?.rating) { _, value in
                    playerRating = value
                }
                .onChange(of: playback.snapshot.status) { _, status in
                    syncImmersiveToPlayback(status)
                }
                .onChange(of: ui.isFullPresented) { _, open in
                    if !open {
                        ratingPickerOpen = false
                    }
                }
                .onAppear {
                    playerRating = playback.currentTrack?.rating
                    lyrics.load(track: playback.currentTrack)
                }
                .onChange(of: wide, initial: true) { _, isWide in
                    guard isWide, !panelDefaulted else { return }
                    panelDefaulted = true
                    Task { @MainActor in setPanel(.queue) }
                }
                .task(id: artworkToken) {
                    if let cached = ArtworkPalette.cachedGrid(
                        for: playback.currentTrack?.artwork, backend: env.active?.backend, seed: artworkToken) {
                        artGrid = cached
                    } else {
                        let g = await ArtworkPalette.grid(
                            for: playback.currentTrack?.artwork, backend: env.active?.backend, seed: artworkToken)
                        guard !Task.isCancelled else { return }
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.5)) { artGrid = g }
                    }
                }
                .task(id: "\(prefetchToken)|\(artworkPolicy.forArea(.music).identity)") {
                    await prefetchNearbyArtwork(side: m.expArtSide)
                }
                .modifier(DragTranslate(dragY: $dragY))
            }
            .ignoresSafeArea()
        }
    }

    /// The artwork size is part of the URL, so a prefetch at any size other than the expanded
    /// cover's warms the wrong cache entry.
    private func prefetchNearbyArtwork(side: CGFloat) async {
        guard let backend = env.active?.backend else { return }
        let pixels = ArtworkResolution.rung(forPoints: side, scale: displayScale)
        let tracks = [playback.currentTrack].compactMap { $0 } + playback.upNext.prefix(3)
        for track in tracks {
            await env.loadArtwork(for: track, policy: artworkPolicy.forArea(.music))
            guard !Task.isCancelled else { return }
            if let artwork = playback.track(track.source).artwork,
               let url = backend.artworkURL(for: artwork, size: pixels) {
                ArtworkImageLoader.shared.prefetch(url)
            }
        }
    }

    @ViewBuilder
    private func ratingPickerOverlay(anchor: Anchor<CGRect>?, geo: GeometryProxy) -> some View {
        if ratingPickerOpen, let anchor, let track = playback.currentTrack {
            RatingBubbleContainer(rect: geo[anchor], geo: geo, reduceMotion: reduceMotion,
                                  dismiss: { closeRatingPicker() }) {
                RatingBubbleContent(rating: playerRating) { setPlayerRating($0, track: track) }
            }
            .environment(\.colorScheme, .dark)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { closeRatingPicker() }
        }
    }

    @ViewBuilder
    private func ratingRevealOverlay(anchor: Anchor<CGRect>?, geo: GeometryProxy) -> some View {
        Group {
            if ratingRevealActive, let anchor {
                RatingBubbleContainer(rect: geo[anchor], geo: geo, reduceMotion: reduceMotion,
                                      dismiss: nil) {
                    VStack(spacing: 14) {
                        RatingStripView(value: ratingRevealPreview)
                        Text((ratingRevealPreview ?? 0) > 0 ? LikeControl.format(ratingRevealPreview!) + " stars" : "No rating")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .padding(.top, 26)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 16)
                }
                .environment(\.colorScheme, .dark)
                .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: ratingRevealActive)
    }

    private func setPlayerRating(_ value: Double?, track: Track) {
        playerRating = value
        Task { await env.setRating(value, track: track) }
    }

    private func closeRatingPicker() {
        withAnimation(reduceMotion ? .none : .easeOut(duration: 0.16)) { ratingPickerOpen = false }
    }

    // MARK: Surface (Liquid Glass background + fading drawer body)

    private var useGlassSurface: Bool {
        !plozzReduceTransparency && !power.isLowPower && !reduceTransparency && !blackout
    }

    private var cheapSurfaceFill: Color { .mozzChrome }

    private func surface(_ m: Morph) -> some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: m.radius, style: .continuous)
                .fill(useGlassSurface ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(cheapSurfaceFill))
                .overlay {
                    PlayerBackdrop(style: bgStyle, grid: artGrid, animated: settled && useGlassSurface)
                }
                .clipShape(RoundedRectangle(cornerRadius: m.radius, style: .continuous))
                .environment(\.colorScheme, surfaceColorScheme)
                .opacity(m.solidBgOpacity)

            drawerBody(m)
                .frame(width: m.width, height: m.surfaceHExpanded, alignment: .top)
                .coordinateSpace(name: Self.artSlotSpace)
                .modifier(PlayerArtworkSlotObserver(
                    rect: $artSlotRect,
                    animation: wide && ui.isFullPresented && !reduceMotion ? Self.panelSpring : nil
                ))
                .background(
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(dragGesture)
                        .allowsHitTesting(m.p > 0.5)
                )
                .opacity(m.bodyOpacity)
                .allowsHitTesting(m.p > 0.5)
                .environment(\.colorScheme, surfaceColorScheme)
        }
        .frame(width: m.surfaceW, height: m.surfaceH, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: m.radius, style: .continuous))
        .liquidGlass(radius: m.radius, enabled: useGlassSurface, fallbackFill: cheapSurfaceFill)
        .overlay {
            if blackout {
                RoundedRectangle(cornerRadius: m.radius, style: .continuous)
                    .strokeBorder(Color.mozzHairline, lineWidth: 1)
                    .opacity(1 - Double(m.p))
                    .allowsHitTesting(false)
            }
        }
        .position(x: m.surfaceCenterX, y: m.surfaceCenterY)
    }

    // MARK: Traveling artwork (single image, big-center ⇄ small-left)

    private func travelingArtwork(_ m: Morph) -> some View {
        let isPlaying = playback.snapshot.status == .playing || playback.snapshot.status == .buffering
        let pausedScale = 1 - Self.pausedArtShrink * m.p * (1 - m.q) * (isPlaying ? 0 : 1)
        let handsOverToCard = !usesColumns(m)
        let showShadow = settled && (openPanel == nil || !handsOverToCard)
        return MorphArtwork(track: playback.currentTrack, side: m.artSide,
                            cornerRadius: m.artRadius, resolveSide: m.expArtSide)
            .scaleEffect(pausedScale)
            .shadow(color: .black.opacity(showShadow ? 0.35 : 0), radius: 16, y: 8)
            .position(x: m.artCenterX, y: m.artCenterY)
            .opacity(panelSettled && handsOverToCard ? 0 : 1)
            .allowsHitTesting(false)
            .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.72),
                       value: isPlaying)
            .animation(.easeOut(duration: 0.3), value: showShadow)
    }

    // MARK: Star + overflow cluster (rating/like + per-track menu)

    @ViewBuilder
    private func starOverflowCluster(interactive: Bool, emitsAnchor: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if let track = playback.currentTrack {
                if env.usesRatings {
                    FluidRatingControl(
                        rating: $playerRating,
                        onSet: { setPlayerRating($0, track: track) },
                        onRequestPicker: {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.76)) { ratingPickerOpen = true }
                        },
                        emitsAnchor: emitsAnchor,
                        hostReveal: true
                    )
                } else if env.supportsFeedback {
                    PlayerLikeControl(track: track)
                }
            }
            if let track = playback.currentTrack {
                Menu {
                    TrackActionButtons(track: track)
                } label: {
                    AppIcon.overflow.styled(size: PlayerControlMetrics.utilityGlyph)
                        .foregroundStyle(.primary)
                        .playerHitTarget()
                }
                .accessibilityLabel("More actions")
            }
        }
        .allowsHitTesting(interactive)
    }

    private static let pausedArtShrink: CGFloat = 0.25

    // MARK: Drawer body (everything below the top edge; fades + clips on collapse)

    @ViewBuilder
    private func drawerBody(_ m: Morph) -> some View {
        if m.presentation == .panelBeside || m.isShort || wide {
            besideBody(m)
        } else {
            stackedBody(m)
        }
    }

    private func besideBody(_ m: Morph) -> some View {
        VStack(spacing: 0) {
            grabber(m)
            if m.isShort {
                shortPlayer(m)
            } else {
                HStack(spacing: 0) {
                    playerColumn(m)
                        .frame(maxWidth: Morph.singleColumnMax)
                        .frame(width: m.playerSlotW)

                    panelColumn(m).frame(maxWidth: .infinity)
                }

                wideButtonRow(m)
            }
        }
        .onChange(of: panelWantsOpen) { _, wantsOpen in
            if wantsOpen != nil && !panelWasMounted { return }
            drivePanel()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onPreferenceChange(ChromeRegionHeightKey.self) { chromeRegionH = $0 }
    }

    private func playerColumn(_ m: Morph) -> some View {
        let portrait = m.height > m.width
        let lift: CGFloat = portrait ? 0 : 8
        return PlayerColumnLayout {
            artSlot(m, flexible: true)
                .contentShape(Rectangle())
                .gesture(dragGesture)
            VStack(spacing: 0) {
                titleRow(m)
                    .padding(.top, 22)
                    .contentShape(Rectangle())
                    .gesture(dragGesture)
                scrubber.padding(.top, portrait ? 22 : 16)
                transport(m)
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .padding(.top, portrait ? 54 : 20)
            }
        }
        .padding(.horizontal, Self.heroSideInset)
        .padding(.top, PlayerControlMetrics.playHit / 2 - lift)
        .padding(.bottom, lift)
    }

    private func shortPlayer(_ m: Morph) -> some View {
        HStack(spacing: 0) {
            artSlot(m, flexible: true)
            VStack(spacing: 0) {
                titleRow(m)
                    .padding(.trailing, Self.shortColumnInset)
                ZStack(alignment: .top) {
                    bottomChrome(m, showsButtons: false, sideInset: 0)
                        .padding(.trailing, Self.shortColumnInset)
                        .opacity(1 - Double(min(max(panelP, 0), 1)))
                        .allowsHitTesting(panelP < 0.5)
                    panelColumn(m)
                        .padding(.leading, -Self.shortColumnInset)
                }
                bottomButtonRow
                    .padding(.trailing, Self.shortColumnInset)
                    .padding(.top, 10)
                    .opacity(chromeHidden ? 0 : 1)
                    .allowsHitTesting(!chromeHidden)
            }
            .padding(.leading, Self.shortColumnInset)
            .frame(maxWidth: .infinity)
        }
        .padding(.leading, max(Self.heroSideInset, m.safeLeading))
        .padding(.trailing, max(Self.heroSideInset, m.safeTrailing))
        .padding(.top, 20)
        .padding(.bottom, Morph.bottomOverhang + m.safeBottom + 20)
        .contentShape(Rectangle())
        .gesture(dragGesture)
    }

    @ViewBuilder
    private func panelColumn(_ m: Morph) -> some View {
        ZStack(alignment: .top) {
            ForEach(PlayerPanel.allCases, id: \.self) { panel in
                if panel == openPanel || panel == panelSwapFrom {
                    panelBody(panel, m, beside: true)
                        .zIndex(panel == openPanel ? 1 : 0)
                }
            }
        }
    }

    private func stackedBody(_ m: Morph) -> some View {
        VStack(spacing: 0) {
            header(m)
                .allowsHitTesting(openPanel == nil)
                .overlay(alignment: .top) {
                    // Keep each panel in a stable slot. Moving a panel to an
                    // outgoing slot changes its SwiftUI identity and restarts
                    // its entrance during the dissolve.
                    ZStack(alignment: .top) {
                        ForEach(PlayerPanel.allCases, id: \.self) { panel in
                            if panel == openPanel || panel == panelSwapFrom {
                                panelBody(panel, m, beside: false)
                                    .zIndex(panel == openPanel ? 1 : 0)
                            }
                        }
                    }
                }
                .onChange(of: panelWantsOpen) { _, wantsOpen in
                    if wantsOpen != nil && !panelWasMounted { return }  // fresh open → onAppear
                    drivePanel()
                }

            bottomChrome(m)
                .opacity(chromeHidden ? 0 : 1)
                .offset(y: chromeHidden ? Self.reorderChromeDrop : 0)
                .allowsHitTesting(!chromeHidden)
                .onTouchChanged { active, _ in
                    guard active, panelWantsOpen == .lyrics else { return }
                    armImmersiveCountdown()
                }
                .background(
                    GeometryReader { g in
                        Color.clear.preference(key: ChromeRegionHeightKey.self,
                                               value: g.size.height)
                    }
                )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onPreferenceChange(ChromeRegionHeightKey.self) { chromeRegionH = $0 }
    }

    @ViewBuilder
    private func bottomChrome(_ m: Morph, showsButtons: Bool = true, sideInset: CGFloat = 32) -> some View {
        VStack(spacing: 0) {
            scrubber
                .padding(.horizontal, sideInset)
                .padding(.top, 22)
            Spacer(minLength: 54)
            transport(m)
                .padding(.horizontal, sideInset)
            Spacer(minLength: 20)
            if showsButtons {
                VStack(spacing: 10) {
                    bottomButtonRow
                    #if canImport(UIKit)
                    routeLabel
                    #endif
                }
                .padding(.bottom, Morph.bottomOverhang + m.safeBottom + 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func header(_ m: Morph) -> some View {
        VStack(spacing: 0) {
            grabber(m)

            artSlot(m)
                .padding(.top, 26)

            titleRow(m)
                .padding(.top, 22)
                .padding(.horizontal, Self.heroSideInset)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .gesture(dragGesture)
    }

    @ViewBuilder
    private func artSlot(_ m: Morph, flexible: Bool = false) -> some View {
        let reporter = GeometryReader { g in
            Color.clear.preference(key: ArtSlotKey.self,
                                   value: g.frame(in: .named(Self.artSlotSpace)))
        }
        if flexible {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .background(reporter)
        } else {
            Color.clear
                .frame(width: m.expArtSide, height: m.expArtSide)
                .background(reporter)
        }
    }

    static let artSlotSpace = "mozz.player.body"

    private func grabber(_ m: Morph) -> some View {
        Capsule().fill(.white.opacity(0.5)).frame(width: 40, height: 5)
            .padding(.top, m.safeTop + 8)
            .opacity(m.grabberOpacity)
    }

    private static let shortColumnInset: CGFloat = 24

    private static let heroSideInset: CGFloat = 32

    private static let titleClusterGap: CGFloat = 8

    private func titleRow(_ m: Morph) -> some View {
        HStack(alignment: .center, spacing: Self.titleClusterGap) {
            titleArtistBlock
            starOverflowCluster(interactive: usesColumns(m) || openPanel == nil,
                                emitsAnchor: usesColumns(m) || openPanel == nil)
        }
        .font(.title3)
        .modifier(HeroLift(progress: usesColumns(m) ? 0 : panelHeroP,
                           start: Self.heroLiftStart,
                           end: Self.heroLiftEnd,
                           distance: Self.heroRowLift))
        .modifier(RangeFadeOut(progress: usesColumns(m) ? 0 : panelHeroP,
                               start: Self.heroFadeStart,
                               end: Self.heroFadeEnd))
    }

    @ViewBuilder
    private var titleArtistBlock: some View {
        let lines = VStack(alignment: .leading, spacing: -1) {
            MarqueeLine(text: playback.currentTrack?.title ?? "",
                        leadBleed: Self.heroSideInset, trailBleed: Self.titleClusterGap)
                .font(.title2.bold())
                .foregroundStyle(.primary)
            MarqueeLine(text: playback.currentTrack?.artistName ?? "",
                        leadBleed: Self.heroSideInset, trailBleed: Self.titleClusterGap)
                .font(.title3)
                .foregroundStyle(.secondary)
        }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)

        if let track = playback.currentTrack,
           TrackNavigationButtons.canNavigate(track) {
            Menu {
                TrackNavigationButtons(track: track)
            } label: {
                lines.contentShape(Rectangle())
            }
            .accessibilityLabel(Text(verbatim: "\(track.title), \(track.artistName)"))
            .accessibilityHint("Opens artist and album")
        } else {
            lines
        }
    }

    private static let heroLiftEnd: CGFloat = 0.9

    private static let heroLiftStart: CGFloat = 0

    private static let heroRowLift: CGFloat = 360

    private static let heroFadeStart: CGFloat = 0.2
    private static let heroFadeEnd: CGFloat = 0.68

    private static let cardRowRise: CGFloat = 80

    private static let cardFadeStart: CGFloat = 0.7

    private func queueTop(_ m: Morph, bodyOpacity: Double = 1, showsCard: Bool = true,
                          beside: Bool = false) -> some View {
        VStack(spacing: 0) {
            if !beside {
                Capsule().fill(.white.opacity(0.5)).frame(width: 40, height: 5)
                    .padding(.top, m.safeTop + 8)
                    .contentShape(Rectangle())
                    .gesture(dragGesture)
            }

            PlayerQueuePanel(
                playback: playback,
                queueP: panelOpenProgress(m),
                bodyP: panelBodyP,
                bodyRise: panelBodyRise(m),
                bodyOpacity: bodyOpacity,
                resetToken: panelOpenNonce,
                onSelect: { orderPosition in
                    playback.jump(toOrderPosition: orderPosition)
                    panelOpenNonce &+= 1
                },
                onClearHistory: { withAnimation(.easeInOut(duration: 0.25)) { playback.clearHistory() } },
                onClearQueue: { withAnimation(.easeInOut(duration: 0.25)) { playback.clearUpNext() } },
                onReorderActive: { active in
                    withAnimation(Self.reorderChromeSpring) { reorderChromeHidden = active }
                },
                onCommitReorder: { from, to in playback.moveUpNext(fromOffset: from, toOffset: to) },
                reorderExtraHeight: reclaimableChromeHeight(m),
                onPull: { raw in handleQueuePull(raw) },
                onPullEnd: { raw, velocity in handleQueuePullEnd(raw, velocity) },
                card: {
                    Group {
                        if beside { EmptyView() }
                        else { nowPlayingCard(m).opacity(showsCard ? 1 : 0) }
                    }
                },
                queueControls: {
                    Group {
                        if showsPlayModes(m) { EmptyView() } else { shuffleRepeatPills }
                    }
                },
                showsNowPlayingCard: !beside
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { drivePanel() }
    }

    /// Only the outgoing panel should draw the card during a swap. The incoming card hasn't
    /// laid out yet, and stacking both brightens translucent text.
    @ViewBuilder
    private func panelBody(_ panel: PlayerPanel, _ m: Morph, beside: Bool) -> some View {
        let isOutgoing = panelSwapFrom != nil && panel == panelSwapFrom
        let swapping = panelSwapFrom != nil
        let bodyOpacity: Double = {
            guard swapping else { return 1 }
            return isOutgoing ? Double(1 - panelSwapP) : Double(panelSwapP)
        }()
        let showsCard = swapping ? isOutgoing : true
        switch panel {
        case .queue: queueTop(m, bodyOpacity: bodyOpacity, showsCard: showsCard, beside: beside)
        case .lyrics: lyricsTop(m, bodyOpacity: bodyOpacity, showsCard: showsCard, beside: beside)
        }
    }

    private func lyricsTop(_ m: Morph, bodyOpacity: Double = 1, showsCard: Bool = true,
                           beside: Bool = false) -> some View {
        VStack(spacing: 0) {
            if !beside {
                Capsule().fill(.white.opacity(0.5)).frame(width: 40, height: 5)
                    .padding(.top, m.safeTop + 8)
                    .contentShape(Rectangle())
                    .gesture(dragGesture)
            }

            PlayerLyricsPanel(
                controller: lyrics,
                lyricsP: panelOpenProgress(m),
                bodyP: panelBodyP,
                bodyRise: panelBodyRise(m),
                chromeReclaim: reclaimableChromeHeight(m),
                cardReserve: beside ? 0 : Morph.queueArtSide + 26,
                cardInset: Morph.queueArtLeading,
                bodyOpacity: bodyOpacity,
                immersive: lyricsImmersive,
                onInteract: { handleLyricsInteraction() },
                onSeekToLine: { index in
                    lyrics.seek(toLine: index)
                    handleLyricsInteraction()
                },
                card: {
                    Group {
                        if beside { EmptyView() }
                        else { nowPlayingCard(m).opacity(showsCard ? 1 : 0) }
                    }
                }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { drivePanel() }
    }

    private func usesColumns(_ m: Morph) -> Bool { wide || m.isShort }

    private func panelOpenProgress(_ m: Morph) -> CGFloat {
        usesColumns(m) ? min(max(panelP, 0), 1) : m.q
    }

    private func reclaimableChromeHeight(_ m: Morph) -> CGFloat {
        max(0, chromeRegionH - (Morph.bottomOverhang + m.safeBottom))
    }

    /// The panel's GeometryReader initially reports zero on each mount, too late to supply the
    /// starting distance for the entrance.
    private func panelBodyRise(_ m: Morph) -> CGFloat {
        m.safeTop + 45 + m.expArtSide
    }

    private func nowPlayingCard(_ m: Morph) -> some View {
        HStack(spacing: 12) {
            MorphArtwork(track: playback.currentTrack,
                         side: Morph.queueArtSide, cornerRadius: Morph.queueArtRadius)
                .opacity(panelSettled ? 1 : 0)
                .contentShape(Rectangle())
                .onTapGesture { if panelSettled { setPanel(nil) } }
                .allowsHitTesting(panelSettled)
            VStack(alignment: .leading, spacing: 2) {
                MarqueeLine(text: playback.currentTrack?.title ?? "",
                            leadBleed: 0, trailBleed: 8)
                    .font(.headline)
                Text(playback.currentTrack?.artistName ?? "")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            .modifier(GatedRise(progress: m.q, start: Self.cardFadeStart, distance: Self.cardRowRise))
            .modifier(LateFade(progress: m.q, start: Self.cardFadeStart))
            Spacer(minLength: 8)
            starOverflowCluster(interactive: panelSettled, emitsAnchor: panelSettled)
                .modifier(GatedRise(progress: m.q, start: Self.cardFadeStart, distance: Self.cardRowRise))
                .modifier(LateFade(progress: m.q, start: Self.cardFadeStart))
        }
        .padding(.top, 8)
    }

    private var shuffleRepeatPills: some View {
        let snapshot = playback.snapshot
        return HStack(spacing: 12) {
            QueuePill(glyph: AppIcon.shuffle, label: "Shuffle",
                      active: snapshot.isShuffled) {
                playback.toggleShuffle()
                panelOpenNonce &+= 1
            }
            QueuePill(glyph: AppIcon.repeatTracks,
                      label: snapshot.repeatMode == .one ? "Repeat One" : "Repeat",
                      active: snapshot.repeatMode != .off,
                      badge: snapshot.repeatMode == .one ? "1" : nil) {
                playback.cycleRepeatMode()
            }
        }
    }

    // MARK: Gestures / animation

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                guard p > 0.5 else { return }
                dragY = max(0, value.translation.height)
            }
            .onEnded { value in
                guard p > 0.5 else { return }
                let far = value.translation.height > 140
                let flung = value.predictedEndTranslation.height > 340
                if far || flung {
                    ui.isFullPresented = false
                } else {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { dragY = 0 }
                }
            }
    }

    private func handleQueuePull(_ pull: CGFloat) {
        guard p > 0.5, !dismissingViaPull else { return }
        dragY = pull
    }

    private func handleQueuePullEnd(_ pull: CGFloat, _ velocity: CGFloat) {
        guard p > 0.5, !dismissingViaPull else { return }
        if pull > 120 || velocity > 800 {
            dismissingViaPull = true
            ui.isFullPresented = false
        } else {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { dragY = 0 }
        }
    }

    private func animate(to open: Bool) {
        if open {
            dismissingViaPull = false
            receiving = false
            settled = false
            withAnimation(MusicPlayerMorph.expand) {
                p = 1; dragY = 0
            } completion: {
                settled = true
            }
        } else {
            receiving = true
            settled = false
            // A panel spring can finish after the drawer collapses and set panelSettled
            // without a mounted panel, hiding the artwork on the next open.
            panelTransition &+= 1
            // Clear panelWantsOpen only after collapse finishes. Its onChange handler
            // can unmount the panel while the drawer is still visible.
            withAnimation(MusicPlayerMorph.collapse) {
                p = 0; dragY = 0
            } completion: {
                receiving = false
                openPanel = nil
                panelSettled = false
                panelWantsOpen = nil
                panelP = 0
                panelBodyP = 0
                panelHeroP = 0
                endImmersive()
            }
        }
    }

    private func setPanel(_ panel: PlayerPanel?) {
        guard panel != panelWantsOpen else { return }
        let isSwap = panel != nil && panelWantsOpen != nil && panelP > 0
        if panel == .lyrics {
            armImmersiveCountdown()
        } else if isSwap {
            withAnimation(Self.immersiveSpring) { endImmersive() }
        } else {
            endImmersive()
        }
        if let panel, isSwap {
            let outgoing = openPanel
            panelSwapGeneration &+= 1
            let generation = panelSwapGeneration
            panelWantsOpen = panel
            panelOpenNonce &+= 1
            panelSwapFrom = outgoing
            panelSwapP = 0
            openPanel = panel
            guard !reduceMotion else {
                panelSwapFrom = nil
                panelSwapP = 1
                return
            }
            // SwiftUI coalesces the reset to zero and animation back to one in a single
            // update, so the dissolve needs a separate turn.
            Task { @MainActor in
                guard generation == panelSwapGeneration else { return }
                withAnimation(MusicPlayerMorph.panelSwap) {
                    panelSwapP = 1
                } completion: {
                    guard generation == panelSwapGeneration else { return }
                    panelSwapFrom = nil
                }
            }
            return
        }
        panelSwapFrom = nil
        panelSwapP = 1
        panelTransition &+= 1
        if let panel {
            panelWasMounted = openPanel != nil
            openPanel = panel
            panelSettled = false
            panelOpenNonce &+= 1
        } else {
            panelSettled = false
        }
        panelWantsOpen = panel
        if reduceMotion {
            let open = panel != nil
            panelP = open ? 1 : 0
            panelBodyP = open ? 1 : 0
            panelHeroP = open ? 1 : 0
            panelSettled = open
            if !open { openPanel = nil }
        }
    }

    private func drivePanel() {
        guard !reduceMotion else { return }
        let token = panelTransition
        if panelWantsOpen != nil {
            guard panelP < 1 else { return }
            withAnimation(Self.panelSpring) {
                panelP = 1
            } completion: {
                guard token == panelTransition else { return }
                panelSettled = true
            }
            withAnimation(Self.panelBodySpring) {
                panelBodyP = 1
            }
            withAnimation(Self.panelHeroSpring) {
                panelHeroP = 1
            }
        } else {
            guard panelP > 0 else { openPanel = nil; panelBodyP = 0; panelHeroP = 0; return }
            withAnimation(Self.panelSpring) {
                panelP = 0
            } completion: {
                guard token == panelTransition else { return }
                openPanel = nil
            }
            withAnimation(Self.panelSpring) {
                panelBodyP = 0
            }
            withAnimation(Self.panelSpring) {
                panelHeroP = 0
            }
        }
    }

    // MARK: Lyrics immersive takeover

    private static let immersiveDelay: Duration = .seconds(5)

    private static let immersiveSpring = Animation.spring(response: 0.55, dampingFraction: 0.9)

    private var isPlayingOrBuffering: Bool {
        let status = playback.snapshot.status
        return status == .playing || status == .buffering
    }

    private func armImmersiveCountdown() {
        immersiveCountdown?.cancel()
        immersiveCountdown = nil
        guard !reduceMotion, !wide, isPlayingOrBuffering else { return }
        immersiveCountdown = Task { @MainActor in
            try? await Task.sleep(for: Self.immersiveDelay)
            guard !Task.isCancelled,
                  panelWantsOpen == .lyrics,
                  isPlayingOrBuffering else { return }
            withAnimation(Self.immersiveSpring) { lyricsImmersive = true }
        }
    }

    private func syncImmersiveToPlayback(_ status: PlaybackStatus) {
        guard panelWantsOpen == .lyrics else { return }
        switch status {
        case .playing:
            guard !lyricsImmersive else { return }
            armImmersiveCountdown()
        case .paused, .idle:
            immersiveCountdown?.cancel()
            immersiveCountdown = nil
            guard lyricsImmersive else { return }
            withAnimation(Self.immersiveSpring) { lyricsImmersive = false }
        case .buffering:
            break
        }
    }

    private func handleLyricsInteraction() {
        if lyricsImmersive {
            withAnimation(Self.immersiveSpring) { lyricsImmersive = false }
        }
        armImmersiveCountdown()
    }

    private func endImmersive() {
        immersiveCountdown?.cancel()
        immersiveCountdown = nil
        lyricsImmersive = false
    }

    // MARK: Drag-to-reorder (up-next)

    private static let reorderChromeSpring = Animation.spring(response: 0.34,
                                                              dampingFraction: 0.86)

    private static let reorderChromeDrop: CGFloat = 360


    private static let panelTimeScale: CGFloat = 1.4

    static let panelSpring = Animation.spring(response: 0.48 * panelTimeScale,
                                             dampingFraction: 0.86)

    private static let panelBodySpring = Animation.spring(response: 0.72 * panelTimeScale,
                                                          dampingFraction: 0.92)

    private static let panelHeroSpring = Animation.spring(response: 0.64 * panelTimeScale,
                                                          dampingFraction: 0.88)

    // MARK: Drawer controls

    private var scrubber: some View {
        let snapshot = playback.snapshot
        return SeekBar(
            elapsed: snapshot.elapsed,
            duration: snapshot.duration,
            trackID: snapshot.currentTrackID,
            quality: playback.currentTrack?.quality
        ) { target in
            playback.seek(to: target)
        }
    }

    private static let transportGap: CGFloat = 52

    private static let transportColumns: [CGFloat] = [
        PlayerControlMetrics.minHit,   // shuffle
        PlayerControlMetrics.skipHit,  // previous
        PlayerControlMetrics.playHit,  // play / pause
        PlayerControlMetrics.skipHit,  // next
        PlayerControlMetrics.minHit,   // repeat
    ]

    private func showsPlayModes(_ m: Morph) -> Bool { wide && !m.isShort }

    private func transport(_ m: Morph) -> some View {
        let snapshot = playback.snapshot
        let playing = snapshot.status == .playing
        let mode = snapshot.repeatMode
        let modes = showsPlayModes(m)
        return HStack(spacing: modes ? 0 : Self.transportGap) {
            if modes {
                PlayerIconButton(glyph: .shuffle,
                                 glyphSize: 22,
                                 tint: snapshot.isShuffled ? .primary : .secondary,
                                 haptics: false,
                                 label: snapshot.isShuffled ? "Shuffle on" : "Shuffle off") {
                    playback.toggleShuffle()
                }
                .frame(width: Self.transportColumns[0])
                Spacer(minLength: 0)
            }
            TransportSkipButton(travel: .backward,
                                direction: snapshot.transportDirection,
                                generation: snapshot.transportGeneration,
                                isEnabled: snapshot.hasPrevious,
                                label: "Previous") { playback.previous() }
                .frame(width: Self.transportColumns[1])
            if modes { Spacer(minLength: 0) }
            PlayPauseButton(playing: playing,
                            buffering: snapshot.status == .buffering) { playback.togglePlayPause() }
                .frame(width: Self.transportColumns[2])
            if modes { Spacer(minLength: 0) }
            TransportSkipButton(travel: .forward,
                                direction: snapshot.transportDirection,
                                generation: snapshot.transportGeneration,
                                isEnabled: snapshot.hasNext,
                                label: "Next") { playback.next() }
                .frame(width: Self.transportColumns[3])
            if modes {
                Spacer(minLength: 0)
                PlayerIconButton(glyph: .repeatTracks,
                                 glyphSize: 22,
                                 tint: mode != .off ? .primary : .secondary,
                                 haptics: false,
                                 label: mode.title) {
                    playback.cycleRepeatMode()
                }
                .frame(width: Self.transportColumns[4])
            }
        }
    }

    private var bottomButtonRow: some View {
        HStack(spacing: Self.transportGap) {
            lyricsToggle.frame(width: Self.transportColumns[1])
            #if canImport(UIKit)
            routeControl.frame(width: Self.transportColumns[2])
            #endif
            queueToggle.frame(width: Self.transportColumns[3])
        }
    }

    private func wideButtonRow(_ m: Morph) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                #if canImport(UIKit)
                routeControl
                #endif
                Spacer(minLength: 12)
                HStack(spacing: 18) {
                    lyricsToggle
                    queueToggle
                }
            }
            .padding(.horizontal, 32)
            #if canImport(UIKit)
            routeLabel
            #endif
        }
        .padding(.bottom, Morph.bottomOverhang + m.safeBottom + 12)
        .opacity(chromeHidden ? 0 : 1)
        .offset(y: chromeHidden ? Self.reorderChromeDrop : 0)
        .allowsHitTesting(!chromeHidden)
    }

    private var lyricsMissing: Bool {
        switch lyrics.state {
        case .unavailable, .silent: return true
        case .idle, .loading, .loaded: return false
        }
    }

    private var lyricsToggle: some View {
        let missing = lyricsMissing && panelWantsOpen != .lyrics
        return PlayerIconButton(glyph: .lyrics,
                                tint: panelWantsOpen == .lyrics ? .primary : .secondary,
                                haptics: false,
                                isActive: panelWantsOpen == .lyrics,
                                label: "Lyrics") {
            guard !missing else {
                toasts.confirm("No lyrics for this song", icon: "text.quote")
                return
            }
            setPanel(panelWantsOpen == .lyrics ? nil : .lyrics)
        }
        .opacity(missing ? 0.35 : 1)
        .accessibilityHint(missing ? Text("No lyrics for this song") : Text(verbatim: ""))
    }

    private var queueToggle: some View {
        PlayerIconButton(glyph: .queue,
                         tint: panelWantsOpen == .queue ? .primary : .secondary,
                         haptics: false,
                         isActive: panelWantsOpen == .queue,
                         label: "Queue") {
            setPanel(panelWantsOpen == .queue ? nil : .queue)
        }
    }

    #if canImport(UIKit)
    private var routeControl: some View {
        AirPlayRoutePicker(tint: .clear)
            .frame(width: PlayerControlMetrics.minHit, height: PlayerControlMetrics.minHit)
            .overlay {
                Image(systemName: routeMonitor.output.icon)
                    .font(.system(size: PlayerControlMetrics.routeGlyph))
                    .foregroundStyle(routeMonitor.output.showsLabel ? Color.primary : Color.secondary)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    @ViewBuilder private var routeLabel: some View {
        let out = routeMonitor.output
        if out.showsLabel {
            HStack(spacing: 5) {
                if out.showsSourcePrefix {
                    Text("iPhone").foregroundStyle(.secondary)
                    Image(mozz: "arrow.forward").font(.caption2).foregroundStyle(.secondary)
                }
                Text(out.name).foregroundStyle(.primary)
            }
            .font(.footnote)
            .lineLimit(1)
        }
    }
    #endif
}

// MARK: - Island content (self-contained: swipe + title/artist slide)

private let islandTextSpring = MusicPlayerMorph.songChange
private let islandExitAnimation = Animation.easeOut(duration: 0.20)
private let islandExitOvershoot: CGFloat = 1.9
private let islandEnterOvershoot: CGFloat = 1.9

// MARK: - Marquee (classic music-player horizontal scroll for overflowing text)

private let marqueeSpeed: CGFloat = 26
private let marqueeMinOverflow: CGFloat = 8
private let marqueeStartDwell: Duration = .milliseconds(2600)
private let marqueeEndDwell: Duration = .milliseconds(1100)
private let marqueeLoopGap: Duration = .milliseconds(250)
private let marqueeReturn = Animation.spring(response: 0.45, dampingFraction: 0.9)

private struct MarqueeWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct MarqueeZoneWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct MarqueeLine: View {
    let text: String
    var fade: CGFloat = 14
    var leadBleed: CGFloat = 0
    var trailBleed: CGFloat = 0

    @State private var naturalW: CGFloat = 0
    @State private var zoneW: CGFloat = 0
    @State private var marqueeX: CGFloat = 0
    @State private var gliding = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Only the overlay can take the title's full intrinsic width. A fixed-size layout
        // label pushes the rating and overflow controls offscreen.
        Text(text)
            .lineLimit(1)
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                GeometryReader { g in
                    Color.clear.preference(key: MarqueeZoneWidthKey.self, value: g.size.width)
                }
            }
            .overlay(alignment: .leading) {
                Text(text)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .background(alignment: .leading) {
                        GeometryReader { g in
                            Color.clear.preference(key: MarqueeWidthKey.self, value: g.size.width)
                        }
                    }
                    .offset(x: marqueeX)
            }
            .padding(.leading, leadBleed)
            .padding(.trailing, trailBleed)
            .mask(fadeMask)
            .padding(.leading, -leadBleed)
            .padding(.trailing, -trailBleed)
            .onPreferenceChange(MarqueeWidthKey.self) { naturalW = $0 }
            .onPreferenceChange(MarqueeZoneWidthKey.self) { zoneW = $0 }
            .task(id: marqueeKey) { await drive() }
            .onChange(of: text) { _, _ in
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { marqueeX = 0; gliding = false }
            }
    }

    @MainActor
    private func drive() async {
        guard active else {
            if marqueeX != 0 { withAnimation(marqueeReturn) { marqueeX = 0 } }
            gliding = false
            return
        }
        let dist = overflow + max(0, fade - trailBleed)
        let dur = Double(dist / marqueeSpeed)
        if marqueeX != 0 { withAnimation(marqueeReturn) { marqueeX = 0 } }
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: marqueeStartDwell)
                gliding = true
                withAnimation(.linear(duration: dur)) { marqueeX = -dist }
                try await Task.sleep(for: .seconds(dur))
                try await Task.sleep(for: marqueeEndDwell)
                withAnimation(.linear(duration: dur)) { marqueeX = 0 }
                try await Task.sleep(for: .seconds(dur))
                gliding = false
                try await Task.sleep(for: marqueeLoopGap)
            } catch {
                return
            }
        }
    }

    private var overflow: CGFloat { max(0, naturalW - zoneW) }

    private var active: Bool {
        !reduceMotion && !text.isEmpty && overflow > marqueeMinOverflow && zoneW > 0
    }

    private var marqueeKey: String {
        "\(text)|\(Int((zoneW / 3).rounded()))|\(Int(naturalW.rounded()))|\(active ? 1 : 0)"
    }

    private var fadeMask: some View {
        let total = max(zoneW + leadBleed + trailBleed, 1)
        let leadWidth = max(leadBleed, fade)
        let lead = gliding ? min(leadWidth / total, 0.5) : 0
        let trail = overflow > 0 ? min(fade / total, 0.4) : 0
        return LinearGradient(
            stops: [
                .init(color: lead > 0 ? .clear : .black, location: 0),
                .init(color: .black, location: lead),
                .init(color: .black, location: 1 - trail),
                .init(color: trail > 0 ? .clear : .black, location: 1),
            ],
            startPoint: .leading, endPoint: .trailing)
    }
}

private struct PlayerColumnLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let controls = subviews[1]
        let height = controls.sizeThatFits(.init(width: bounds.width, height: nil)).height
        let side = min(bounds.width, max(0, bounds.height - height))
        let top = bounds.midY - (height + side) / 2
        subviews[0].place(at: CGPoint(x: bounds.midX, y: top), anchor: .top,
                          proposal: .init(width: side, height: side))
        controls.place(at: CGPoint(x: bounds.midX, y: top + side), anchor: .top,
                       proposal: .init(width: side, height: height))
    }
}

struct ArtSlotKey: PreferenceKey {
    static var defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let next = nextValue() { value = next }
    }
}

struct PlayerArtworkSlotObserver: ViewModifier {
    @Binding var rect: CGRect?
    let animation: Animation?

    func body(content: Content) -> some View {
        content.onPreferenceChange(ArtSlotKey.self) { target in
            withAnimation(rect == nil ? nil : animation) { rect = target }
        }
    }
}

private struct ChromeRegionHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

@Observable @MainActor final class IslandPressState {
    var pressed = false
    var glow: Double = 0
    var spread: CGFloat = 1
    var location: CGPoint = .zero
}

private struct IslandGlow: View {
    var press: IslandPressState
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat

    var body: some View {
        let nx = min(max(press.location.x / max(width, 1), 0), 1)
        return RadialGradient(
            stops: [
                .init(color: .white.opacity(0.15),  location: 0.0),
                .init(color: .white.opacity(0.12),  location: 0.12),
                .init(color: .white.opacity(0.075), location: 0.28),
                .init(color: .white.opacity(0.038), location: 0.50),
                .init(color: .white.opacity(0.014), location: 0.74),
                .init(color: .white.opacity(0.0),   location: 1.0),
            ],
            center: UnitPoint(x: nx, y: 0.5),
            startRadius: 0, endRadius: 280)
        .frame(width: width, height: height)
        .scaleEffect(x: press.spread, y: 1, anchor: UnitPoint(x: nx, y: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .blendMode(.plusLighter)
        .opacity(press.glow)
        .allowsHitTesting(false)
    }
}

private struct IslandContent: View {
    var playback: MusicPlayerAdapter
    var onExpand: () -> Void
    var collapse: CGFloat = 0
    var pillWidth: CGFloat = 0
    var maxPillWidth: CGFloat = 0
    var wide: Bool = false

    @State private var dragX: CGFloat = 0        // live thumb-follow (0 at rest)
    @State private var navDir = 1                // +1 next, -1 previous
    @State private var animateSwipe = false      // true only for a swipe commit
    @State private var commitStart: CGFloat = 0  // finger offset at commit
    @State private var commitTick = 0            // bumped to fire a haptic pop
    @State private var armedDir = 0              // side currently past the threshold

    private func zoneWidth(pill: CGFloat, collapse: CGFloat) -> CGFloat {
        let skip = (30 + 10) * (1 - collapse)     // skip button + its HStack gap
        let extras = wide ? 3 * (30 + 10) * (1 - collapse) : 0
        let fixed = Morph.islandArtLeading        // 20 leading inset
                  + Morph.islandArtSide           // 34 artwork
                  + 10                            // artwork → text gap
                  + 10                            // text → play gap
                  + 30                            // play button
                  + skip
                  + extras
                  + Morph.islandContentPad        // 12 trailing inset
        return max(pill - fixed, 1)
    }
    private var zoneW: CGFloat { zoneWidth(pill: pillWidth, collapse: collapse) }
    private var stableZoneW: CGFloat {
        zoneWidth(pill: max(maxPillWidth, pillWidth), collapse: 0)
    }
    // Capture which lines match during the drag, since the current track has already changed by
    // the time the swipe settles.
    @State private var lockTitle = false
    @State private var lockArtist = false

    @ScaledMetric(relativeTo: .subheadline) private var typeUnit: CGFloat = 10
    private var titleArtistSpacing: CGFloat { max(-8, 1 - (typeUnit - 10)) }
    @ScaledMetric(relativeTo: .subheadline) private var textVerticalNudge: CGFloat = 0.5

    private static let textEdgeFade: CGFloat = 10
    private static let textLeftFadeInset: CGFloat = 1
    private static var textLeftFade: CGFloat { textEdgeFade - textLeftFadeInset }
    private static let textRightFade: CGFloat = textEdgeFade + 12

    private var edgeFadeMask: some View {
        let padded = zoneW + Self.textLeftFade + Self.textRightFade
        let leftFrac = min(Self.textLeftFade / max(padded, 1), 0.5)
        let rightFrac = min(Self.textRightFade / max(padded, 1), 0.5)
        return LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: leftFrac),
                .init(color: .black, location: 1 - rightFrac),
                .init(color: .clear, location: 1),
            ],
            startPoint: .leading, endPoint: .trailing)
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Color.clear.frame(width: Morph.islandArtSide, height: Morph.islandArtSide)

                VStack(alignment: .leading, spacing: titleArtistSpacing) {
                    IslandSlideText(text: playback.currentTrack?.title ?? "",
                                    dir: navDir, zoneW: zoneW, renderW: stableZoneW, animate: animateSwipe,
                                    liveDrag: lockTitle ? 0 : dragX, commitStart: commitStart,
                                    font: .subheadline.weight(.semibold), secondary: false, marquees: true)
                    IslandSlideText(text: playback.currentTrack?.artistName ?? "",
                                    dir: navDir, zoneW: zoneW, renderW: stableZoneW, animate: animateSwipe,
                                    liveDrag: lockArtist ? 0 : dragX, commitStart: commitStart,
                                    font: .caption2, secondary: true, marquees: false)
                }
                .frame(width: zoneW, alignment: .leading)
                .padding(.leading, Self.textLeftFade)
                .padding(.trailing, Self.textRightFade)
                .mask(edgeFadeMask)
                .padding(.leading, -Self.textLeftFade)
                .padding(.trailing, -Self.textRightFade)
                .offset(y: -textVerticalNudge)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .highPriorityGesture(islandGesture)

            if wide {
                islandExtra(AppIcon.shuffle,
                            active: playback.snapshot.isShuffled,
                            label: playback.snapshot.isShuffled ? "Shuffle on" : "Shuffle off") {
                    playback.toggleShuffle()
                }
            }

            if wide {
                Button {
                    commitTick &+= 1
                    changeTrack(goNext: false, from: 0)
                } label: {
                    AppIcon.skipBack.styled(size: 22)
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!playback.snapshot.hasPrevious)
                .accessibilityLabel("Previous")
                .opacity((playback.snapshot.hasPrevious ? 1 : 0.4) * Double(1 - collapse))
                .frame(width: 30 * (1 - collapse))
                .allowsHitTesting(collapse < 0.5)
            }

            PlayPauseButton(
                playing: playback.snapshot.status == .playing,
                buffering: playback.snapshot.status == .buffering,
                glyphSize: 30,
                hitSize: 30
            ) { playback.togglePlayPause() }

            Button {
                commitTick &+= 1
                changeTrack(goNext: true, from: 0)
            } label: {
                AppIcon.skipForward.styled(size: wide ? 22 : 24)
                    .frame(width: 30, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!playback.snapshot.hasNext)
            .opacity((playback.snapshot.hasNext ? 1 : 0.4) * Double(1 - collapse))
            .frame(width: 30 * (1 - collapse))
            .allowsHitTesting(collapse < 0.5)

            if wide {
                let mode = playback.snapshot.repeatMode
                islandExtra(AppIcon.repeatTracks,
                            active: mode != .off,
                            label: mode.title) {
                    playback.cycleRepeatMode()
                }
            }
        }
        .padding(.leading, Morph.islandArtLeading)
        .padding(.trailing, Morph.islandContentPad)
        .sensoryFeedback(.impact(weight: .medium, intensity: 0.9), trigger: commitTick)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func islandExtra(_ icon: AppIcon, active: Bool, label: LocalizedStringResource,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            icon.styled(size: 18)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .foregroundStyle(active ? AnyShapeStyle(Color.musicPlayerAccent)
                                : AnyShapeStyle(Color.secondary))
        .opacity(Double(1 - collapse))
        .frame(width: 30 * (1 - collapse))
        .allowsHitTesting(collapse < 0.5)
    }

    private func updateLineLocks(goNext: Bool) {
        let target = playback.preview(goNext ? .next : .previous)
        guard let target else { lockTitle = false; lockArtist = false; return }
        let cur = playback.currentTrack
        lockTitle = (target.title) == (cur?.title ?? "")
        lockArtist = (target.artistName) == (cur?.artistName ?? "")
    }

    private func changeTrack(goNext: Bool, from startX: CGFloat) {
        commitStart = startX
        animateSwipe = true
        navDir = goNext ? 1 : -1
        if goNext { playback.next() } else { playback.previous() }
        withAnimation(islandTextSpring) { dragX = 0 }
        DispatchQueue.main.async { animateSwipe = false }
    }

    private static let commitDist: CGFloat = 55   // drag distance that arms a commit
    private static let tapSlop: CGFloat = 8         // movement under this = a tap
    private static let openDist: CGFloat = 40       // upward drag that opens the player

    private var islandGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let w = value.translation.width, h = value.translation.height
                guard abs(w) > abs(h), abs(w) > Self.tapSlop else {
                    if dragX != 0 { dragX = 0 }    // vertical / tap: don't follow
                    armedDir = 0
                    lockTitle = false; lockArtist = false
                    return
                }
                let canGo = w < 0 ? playback.snapshot.hasNext : playback.snapshot.hasPrevious
                dragX = canGo ? w : w * 0.3
                updateLineLocks(goNext: w < 0)
                var qual = 0
                if w <= -Self.commitDist, playback.snapshot.hasNext { qual = 1 }
                else if w >= Self.commitDist, playback.snapshot.hasPrevious { qual = -1 }
                if qual != 0, qual != armedDir { commitTick &+= 1 }
                armedDir = qual
            }
            .onEnded { value in
                let w = value.translation.width, h = value.translation.height
                let pw = value.predictedEndTranslation.width
                let ph = value.predictedEndTranslation.height
                armedDir = 0
                if abs(w) < Self.tapSlop, abs(h) < Self.tapSlop { onExpand(); return }
                if abs(w) > abs(h) {
                    let goNext = (w < -Self.commitDist || pw < -140) && playback.snapshot.hasNext
                    let goPrev = (w > Self.commitDist || pw > 140)
                        && playback.snapshot.hasPrevious
                    if goNext || goPrev {
                        commitTick &+= 1
                        changeTrack(goNext: goNext, from: dragX)
                    } else {
                        withAnimation(islandTextSpring) { dragX = 0 }
                    }
                } else {
                    if h < -Self.openDist || ph < -120 { onExpand() }
                    withAnimation(islandTextSpring) { dragX = 0 }
                }
            }
    }
}

private struct IslandSlideText: View {
    let text: String
    let dir: Int
    let zoneW: CGFloat
    let renderW: CGFloat
    let animate: Bool
    let liveDrag: CGFloat
    let commitStart: CGFloat
    let font: Font
    let secondary: Bool
    let marquees: Bool

    @State private var current: String
    @State private var outgoing: String?
    @State private var currentX: CGFloat = 0
    @State private var outgoingX: CGFloat = 0
    @State private var transitioning = false
    @State private var gen = 0
    @State private var naturalW: CGFloat = 0
    @State private var marqueeX: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(text: String, dir: Int, zoneW: CGFloat, renderW: CGFloat, animate: Bool,
         liveDrag: CGFloat, commitStart: CGFloat, font: Font, secondary: Bool,
         marquees: Bool) {
        self.text = text; self.dir = dir; self.zoneW = zoneW; self.renderW = renderW
        self.animate = animate
        self.liveDrag = liveDrag; self.commitStart = commitStart
        self.font = font; self.secondary = secondary; self.marquees = marquees
        _current = State(initialValue: text)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if let outgoing {
                label(outgoing).offset(x: outgoingX)
            }
            label(current)
                .offset(x: transitioning ? currentX : (liveDrag != 0 ? liveDrag : marqueeX))
        }
        .background(alignment: .leading) { measuringLabel }
        .onPreferenceChange(MarqueeWidthKey.self) { naturalW = $0 }
        .task(id: marqueeKey) {
            guard marqueeActive, overflow > marqueeMinOverflow else {
                if marqueeX != 0 { withAnimation(marqueeReturn) { marqueeX = 0 } }
                return
            }
            let dist = overflow
            let dur = Double(dist / marqueeSpeed)
            if marqueeX != 0 { withAnimation(marqueeReturn) { marqueeX = 0 } }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: marqueeStartDwell)
                    withAnimation(.linear(duration: dur)) { marqueeX = -dist }
                    try await Task.sleep(for: .seconds(dur))
                    try await Task.sleep(for: marqueeEndDwell)
                    withAnimation(.linear(duration: dur)) { marqueeX = 0 }
                    try await Task.sleep(for: .seconds(dur))
                    try await Task.sleep(for: marqueeLoopGap)
                } catch {
                    // A replacement marquee task may already own the offset
                    // when cancellation arrives.
                    return
                }
            }
        }
        .onChange(of: text) { _, new in
            guard new != current else { return }
            guard animate else {                 // instant swap for non-swipe changes
                transitioning = false
                outgoing = nil
                current = new
                if marqueeX != 0 {
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { marqueeX = 0 }
                }
                return
            }
            let enter = dir > 0 ? zoneW * islandEnterOvershoot : -zoneW * islandEnterOvershoot  // incoming from the correct side, beyond the fade
            let exit  = dir > 0 ? -zoneW * islandExitOvershoot : zoneW * islandExitOvershoot
            outgoing = current
            outgoingX = commitStart               // continue from the finger
            current = new
            currentX = enter
            transitioning = true
            gen += 1
            let token = gen
            DispatchQueue.main.async {
                withAnimation(islandExitAnimation) {
                    outgoingX = exit
                }
                withAnimation(islandTextSpring) {
                    currentX = 0
                } completion: {
                    if gen == token { outgoing = nil; transitioning = false }
                }
            }
        }
    }

    /// Keep the label at a stable width during collapse because SwiftUI animates changes in
    /// truncation as a snapshot crossfade.
    private func label(_ s: String) -> some View {
        Text(s)
            .font(font)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .frame(width: renderW, alignment: .leading)
    }

    private var measuringLabel: some View {
        Text(current)
            .font(font)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .background(GeometryReader { g in
                Color.clear.preference(key: MarqueeWidthKey.self, value: g.size.width)
            })
            .hidden()
            .allowsHitTesting(false)
    }

    private var overflow: CGFloat { max(0, naturalW - zoneW) }
    private var marqueeActive: Bool {
        marquees && !transitioning && liveDrag == 0 && !reduceMotion
            && overflow > marqueeMinOverflow && !current.isEmpty
    }
    private var marqueeKey: String {
        "\(current)|\(Self.widthBucket(zoneW))|\(Int(naturalW.rounded()))|\(marqueeActive ? 1 : 0)"
    }

    private static func widthBucket(_ w: CGFloat) -> Int { Int((w / 3).rounded()) }
}

// MARK: - Geometry

private struct DragTranslate: ViewModifier {
    @Binding var dragY: CGFloat
    func body(content: Content) -> some View {
        content.offset(y: max(0, dragY))
    }
}

/// SwiftUI interpolates only the endpoints of a computed opacity. Animate progress instead so the
/// fade window applies on every frame.
private struct RangeFadeOut: ViewModifier, Animatable {
    var progress: CGFloat
    var start: CGFloat
    var end: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        let span = max(0.0001, end - start)
        let t = min(1, max(0, (progress - start) / span))
        return content.opacity(Double(1 - t))
    }
}

private struct HeroLift: ViewModifier, Animatable {
    var progress: CGFloat
    var start: CGFloat
    var end: CGFloat
    var distance: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        let span = max(0.0001, end - start)
        let t = min(1, max(0, (progress - start) / span))
        return content.offset(y: -distance * t)
    }
}

private struct GatedRise: ViewModifier, Animatable {
    var progress: CGFloat
    var start: CGFloat
    var distance: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        let span = max(0.0001, 1 - start)
        let t = min(1, max(0, (progress - start) / span))
        return content.offset(y: (1 - t) * distance)
    }
}

private struct LateFade: ViewModifier, Animatable {
    var progress: CGFloat
    var start: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        let span = max(0.0001, 1 - start)
        let o = min(1, max(0, (progress - start) / span))
        return content.opacity(Double(o))
    }
}

private struct Morph {
    let width: CGFloat
    let height: CGFloat
    let safeTop: CGFloat
    let safeBottom: CGFloat
    let safeLeading: CGFloat
    let safeTrailing: CGFloat
    let pRaw: CGFloat
    let receiving: Bool
    let isExpanded: Bool
    let minimize: CGFloat
    let queue: CGFloat
    let contentLeft: CGFloat
    let hasBottomBar: Bool
    let wide: Bool
    let presentation: PlayerPresentation
    let measuredArtRect: CGRect?
    let panelShift: CGFloat

    private var motion: MusicPlayerMorph { MusicPlayerMorph(pRaw) }
    var p: CGFloat { motion.progress }
    var q: CGFloat { min(max(queue, 0), 1) }

    // MARK: tunables
    static let islandHeight: CGFloat = BottomBar.islandHeight
    static let islandHMargin: CGFloat = BottomBar.hMargin       // pill inset from the screen edges
    static let islandContentPad: CGFloat = 12   // trailing inset (play/next side)
    static let islandArtLeading: CGFloat = 20   // leading inset — shifts art+titles right
    static let islandArtSide: CGFloat = 34      // was 42 (−8, smaller island artwork)
    static let islandArtRadius: CGFloat = 8
    static let islandBottomGap: CGFloat = BottomBar.islandGap    // gap between island and tab bar
    static let tabBarHeight: CGFloat = BottomBar.tabHeight       // floating tab-bar height
    static let expandedRadius: CGFloat = 24
    static let expandedArtRadius: CGFloat = 18
    static let bottomOverhang: CGFloat = 120    // surface runs off-screen at p=1
    static let expArtTopGap: CGFloat = 39       // grabber + gap above big artwork

    // Keep bottom hit slop smaller than the gap above the tab bar or the island intercepts tab
    // taps.
    static let islandTapSlopTop: CGFloat = BottomBar.islandTapSlopTop
    static let islandTapSlopBottom: CGFloat = 6
    static let islandTapSlopH: CGFloat = 8

    var contentW: CGFloat { width - contentLeft }
    var islandW: CGFloat {
        min(contentW - 2 * Self.islandHMargin, BottomBar.dockMaxWidth)
    }
    var islandBottom: CGFloat {
        hasBottomBar
            ? height - BottomBar.edgeMargin - Self.tabBarHeight - Self.islandBottomGap
            : height - BottomBar.edgeMargin
    }
    var islandTop: CGFloat { islandBottom - Self.islandHeight }
    var islandCenterY: CGFloat { islandBottom - Self.islandHeight / 2 }
    var islandLeft: CGFloat { contentLeft + (contentW - islandW) / 2 }
    var islandCenterX: CGFloat { islandLeft + islandW / 2 }
    var islandArtCenterX: CGFloat { islandLeft + Self.islandArtLeading + Self.islandArtSide / 2 }
    var islandRadius: CGFloat { Self.islandHeight / 2 }

    var islandTapW: CGFloat { islandDropW + 2 * Self.islandTapSlopH }
    var islandTapH: CGFloat { islandDropH + Self.islandTapSlopTop + Self.islandTapSlopBottom }
    var islandTapCenterY: CGFloat { miniCenterY + (Self.islandTapSlopBottom - Self.islandTapSlopTop) / 2 }

    var playerSlotW: CGFloat { lerp(width, width / 2, min(max(panelShift, 0), 1)) }

    static let singleColumnMax: CGFloat = 616
    var playerColumnW: CGFloat {
        isShort ? playerSlotW : min(playerSlotW, Self.singleColumnMax)
    }

    var isShort: Bool { height - safeTop - safeBottom < Self.shortHeight }
    static let shortHeight: CGFloat = 560

    var shortArtReserve: CGFloat { 13 + 20 + safeBottom + 20 }

    var expArtSide: CGFloat {
        if wide || isShort, let side = measuredArtRect?.width, side > 0 { return side }
        let byHeight = isShort
            ? height - safeTop - safeBottom - shortArtReserve
            : (height - safeTop - safeBottom) * 0.52
        let byWidth = isShort ? width * 0.45 : playerColumnW - 64
        return max(0, min(byWidth, byHeight))
    }
    var expArtCenterX: CGFloat { measuredArtRect?.midX ?? (playerSlotW / 2) }
    var expArtCenterY: CGFloat {
        measuredArtRect?.midY ?? (safeTop + Self.expArtTopGap + expArtSide / 2)
    }

    var mz: CGFloat { min(max(minimize, 0), 1) }
    var dropT: CGFloat { mz * (1 - p) }
    var barCenterY: CGFloat { BottomBar.barCenterY(inHeight: height) }
    var centerPillW: CGFloat { BottomBar.centerGap(inWidth: width).width }
    var centerPillCenterX: CGFloat { BottomBar.centerGap(inWidth: width).centerX }

    var surfaceHExpanded: CGFloat { height + Self.bottomOverhang }
    var receiveGrow: CGFloat {
        receiving ? motion.receiveGrow : 0
    }

    private var baseH_p: CGFloat { lerp(Self.islandHeight, surfaceHExpanded, p) }
    private var surfaceH_p: CGFloat { baseH_p + receiveGrow }
    private var bottomEdge_p: CGFloat { lerp(islandTop, 0, p) + baseH_p }
    private var centerY_p: CGFloat { bottomEdge_p - surfaceH_p / 2 }

    var surfaceW: CGFloat { lerp(lerp(islandW, width, p), centerPillW, dropT) }
    var surfaceH: CGFloat { lerp(surfaceH_p, BottomBar.minElementH, dropT) }
    var surfaceCenterX: CGFloat { lerp(lerp(islandCenterX, width / 2, p), centerPillCenterX, dropT) }
    var surfaceCenterY: CGFloat { lerp(centerY_p, barCenterY, dropT) }
    var bottomEdge: CGFloat { surfaceCenterY + surfaceH / 2 }
    var radius: CGFloat { lerp(lerp(islandRadius, Self.expandedRadius, p), BottomBar.minElementH / 2, dropT) }
    var baseTop: CGFloat { lerp(islandTop, 0, p) }
    var miniCenterY: CGFloat { lerp(baseTop + Self.islandHeight / 2, barCenterY, dropT) }
    var islandDropW: CGFloat { lerp(islandW, centerPillW, dropT) }
    var islandDropH: CGFloat { lerp(Self.islandHeight, BottomBar.minElementH, dropT) }

    static let queueArtSide: CGFloat = 72
    static let queueArtRadius: CGFloat = 11
    static let queueArtLeading: CGFloat = 24
    static let queueArtTopGap: CGFloat = 8 + 5 + 8
    var queueArtCenterX: CGFloat { Self.queueArtLeading + Self.queueArtSide / 2 }
    var queueArtCenterY: CGFloat { safeTop + Self.queueArtTopGap + Self.queueArtSide / 2 }

    var artSide: CGFloat { lerp(lerp(Self.islandArtSide, expArtSide, p), Self.queueArtSide, q) }
    var artRadius: CGFloat { lerp(lerp(Self.islandArtRadius, Self.expandedArtRadius, p), Self.queueArtRadius, q) }
    private var dropArtCenterX: CGFloat {
        (centerPillCenterX - centerPillW / 2) + Self.islandArtLeading + Self.islandArtSide / 2
    }
    var artCenterX: CGFloat { lerp(lerp(lerp(islandArtCenterX, expArtCenterX, p), dropArtCenterX, dropT), queueArtCenterX, q) }
    var artCenterY: CGFloat { lerp(lerp(lerp(islandCenterY, expArtCenterY, p), barCenterY, dropT), queueArtCenterY, q) }

    var miniOpacity: CGFloat {
        guard !isExpanded else { return 0 }
        return motion.miniOpacity
    }
    var bodyOpacity: CGFloat { motion.bodyOpacity }
    var solidBgOpacity: CGFloat { motion.solidBackground }
    var grabberOpacity: CGFloat { bodyOpacity }
}

private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
private func clamp(_ x: CGFloat, _ lo: CGFloat = 0, _ hi: CGFloat = 1) -> CGFloat { min(max(x, lo), hi) }

// MARK: - Liquid Glass background

private extension View {
    @ViewBuilder
    func liquidGlass(radius: CGFloat, enabled: Bool = true, fallbackFill: Color = .black) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if !enabled {
            self.background(shape.fill(fallbackFill))
        } else if #available(iOS 26.0, macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(shape.fill(.ultraThinMaterial))
        }
    }
}

// MARK: - Instant touch-down reporting (UIKit)

extension View {
    @ViewBuilder
    func onTouchChanged(_ action: @escaping (Bool, CGPoint) -> Void) -> some View {
        #if canImport(UIKit)
        self.background(TouchDownReader(onChange: action))
        #else
        self
        #endif
    }
}

#if canImport(UIKit)
/// SwiftUI can draw the touch target in a shared backing view outside the representable's
/// superview. Attach the recognizer to the window and filter by bounds.
struct TouchDownReader: UIViewRepresentable {
    var onChange: (Bool, CGPoint) -> Void

    func makeUIView(context: Context) -> PassthroughView {
        let view = PassthroughView()
        context.coordinator.onChange = onChange
        context.coordinator.view = view
        view.onEnterHierarchy = { [weak view] in
            guard let view, let window = view.window,
                  context.coordinator.recognizer == nil else { return }
            let press = UILongPressGestureRecognizer(
                target: context.coordinator, action: #selector(Coordinator.handle(_:)))
            press.minimumPressDuration = 0
            press.allowableMovement = .greatestFiniteMagnitude
            press.cancelsTouchesInView = false
            press.delaysTouchesBegan = false
            press.delaysTouchesEnded = false
            press.delegate = context.coordinator
            window.addGestureRecognizer(press)
            context.coordinator.recognizer = press
            context.coordinator.host = window
        }
        return view
    }

    func updateUIView(_ uiView: PassthroughView, context: Context) {
        context.coordinator.onChange = onChange
    }

    static func dismantleUIView(_ uiView: PassthroughView, coordinator: Coordinator) {
        if let r = coordinator.recognizer { coordinator.host?.removeGestureRecognizer(r) }
        coordinator.recognizer = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onChange: ((Bool, CGPoint) -> Void)?
        weak var view: PassthroughView?
        weak var recognizer: UIGestureRecognizer?
        weak var host: UIView?

        @objc func handle(_ g: UILongPressGestureRecognizer) {
            guard let view else { return }
            let loc = g.location(in: view)
            switch g.state {
            case .began, .changed: onChange?(true, loc)
            case .ended, .cancelled, .failed: onChange?(false, loc)
            default: break
            }
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let view, view.window != nil else { return false }
            return view.bounds.contains(touch.location(in: view))
        }
    }

    final class PassthroughView: UIView {
        var onEnterHierarchy: (() -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onEnterHierarchy?() }
        }
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
    }
}
#endif

// MARK: - Artwork

private struct MorphArtwork: View {
    let track: Track?
    let side: CGFloat
    var cornerRadius: CGFloat = 10
    /// Resolve the URL at the largest display size so the animated side doesn't start new
    /// artwork requests mid-transition.
    var resolveSide: CGFloat?

    @EnvironmentObject private var env: MusicPlayerEnvironment
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Group {
            if let url = resolvedURL {
                CachedArtworkImage(url: url, retainWhileLoading: true) { placeholder }
            } else {
                placeholder
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var resolvedURL: URL? {
        guard let artwork = track?.artwork, let backend = env.active?.backend else { return nil }
        let pixels = ArtworkResolution.rung(forPoints: resolveSide ?? side, scale: displayScale)
        return backend.artworkURL(for: artwork, size: pixels)
    }

    private var placeholder: some View { ArtworkPlaceholder(cornerRadius: cornerRadius) }
}

private struct RatingBubbleContainer<Content: View>: View {
    let rect: CGRect
    let geo: GeometryProxy
    let reduceMotion: Bool
    let dismiss: (() -> Void)?
    let content: Content

    init(rect: CGRect, geo: GeometryProxy, reduceMotion: Bool,
         dismiss: (() -> Void)?, @ViewBuilder content: () -> Content) {
        self.rect = rect
        self.geo = geo
        self.reduceMotion = reduceMotion
        self.dismiss = dismiss
        self.content = content()
    }

    @State private var shown = false

    private let gap: CGFloat = 6
    private let margin: CGFloat = 12
    private let flipHeight: CGFloat = 210

    var body: some View {
        let topInset = geo.safeAreaInsets.top > 0 ? geo.safeAreaInsets.top : 59
        let bubbleWidth = RatingMath.stripWidth() + 48
        let half = bubbleWidth / 2
        let minCenter = half + margin
        let maxCenter = geo.size.width - half - margin
        let center = maxCenter >= minCenter
            ? min(max(rect.midX, minCenter), maxCenter)
            : geo.size.width / 2
        let tailX = rect.midX - (center - half)
        let placeBelow = (rect.minY - gap - flipHeight) < (topInset + margin)

        ZStack {
            if let dismiss {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { dismiss() }
                    .accessibilityHidden(true)
            }
            VStack(spacing: 0) {
                if placeBelow {
                    Color.clear.frame(height: max(0, rect.maxY + gap)).allowsHitTesting(false)
                } else {
                    Spacer(minLength: 0)
                }
                content
                    .padding(placeBelow ? .top : .bottom, RatingTuning.revealTailHeight)
                    .glassBackground(TailedBubble(tailX: tailX, tailUp: placeBelow))
                    .frame(width: bubbleWidth)
                    .offset(x: center - geo.size.width / 2,
                            y: shown ? 0 : (placeBelow ? -12 : 12))
                    .opacity(shown ? 1 : 0)
                if placeBelow {
                    Spacer(minLength: 0)
                } else {
                    Color.clear.frame(height: max(0, geo.size.height - (rect.minY - gap)))
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .transition(.asymmetric(insertion: .identity, removal: .opacity))
        .ignoresSafeArea()
        .onAppear {
            if reduceMotion { shown = true }
            else { withAnimation(.snappy(duration: 0.26)) { shown = true } }
        }
    }
}

#endif

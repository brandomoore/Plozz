#if canImport(SwiftUI)
import CoreNetworking
import SwiftUI
import CoreModels
import CoreUI
import MetadataKit
#if canImport(UIKit)
import UIKit
#endif

/// TEMPORARY. Falsifies (or confirms) the leading explanation for the detail-page
/// hang: a focus ping-pong between the receded hero and the episode browser.
///
/// The hero is deliberately hidden with a MASK rather than `.opacity`, because
/// UIKit will not focus a zero-alpha view and the hero must stay reachable with
/// UP from the season bar (see `DetailHeroView`'s mask). That means invisible
/// hero controls remain valid focus candidates the whole time the browser is up.
/// If the focus engine lands on one, `handleHeroFocus` restores the hero, the
/// browser reclaims focus, `revealBrowser` recedes it again — a cycle with no
/// latch, since `suppressesDuplicateHeroFocus` is cleared on the next runloop
/// turn and so only ever suppresses a same-turn duplicate.
///
/// This records the TRANSITIONS that theory predicts. If a hang shows these
/// counters climbing into the thousands in a strict alternation, it is confirmed.
/// If focus is stable while the app is wedged, the theory is dead and the driver
/// is elsewhere — which is just as useful.
///
/// Rate-limited to one line a second on purpose. Logging every transition during
/// a storm is itself enough to saturate the main thread; that mistake already
/// turned one capture into a jetsam kill earlier in this investigation.
@MainActor
enum SeriesFocusTrace {
    private static var counts: [String: Int] = [:]
    private static var lastEmit = ContinuousClock.now
    private static var recent: [String] = []
    private static var warned = false

    static func record(_ event: String) {  // l10n:content — developer-facing diagnostic
        counts[event, default: 0] += 1
        recent.append(event)
        if recent.count > 8 { recent.removeFirst() }

        let total = counts.values.reduce(0, +)
        // No real interaction produces this many focus/recede transitions. The
        // first crossing is worth a line on its own, before any rate limit.
        if total > 60, !warned {
            warned = true
            PlozzLog.boot("SeriesFocus RUNAWAY total=\(total) \(summary())")
        }
        let now = ContinuousClock.now
        guard lastEmit.duration(to: now) >= .seconds(1) else { return }
        lastEmit = now
        PlozzLog.boot("SeriesFocus \(summary()) last=\(recent.joined(separator: ">"))")
    }

    private static func summary() -> String {  // l10n:content — developer-facing diagnostic
        counts.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: " ")
    }
}

enum SeriesHeroRevealTransition {
    /// The single clock the whole hero/browser transition runs on. Every call
    /// site wraps its state change in `withAnimation(ambient)` and every moving
    /// part inherits it — a per-view `.animation` overrides the transaction and
    /// desyncs that part from the rest.
    // A spring's logical completion leaves a visible tail on this 588pt travel.
    // Slow earlier for a gentle landing, while still ending at the declared time.
    static let duration: TimeInterval = 0.9
    static let pageScrollDuration: TimeInterval = 0.6
    static let arrival = Timing(x1: 0.4, x2: 0.2, duration: duration)
    static var ambient: Animation { arrival.animation }
    // Peak early and leave the last third of the return for settling.
    static let departure = Timing(x1: 0.35, x2: 0.32, duration: 0.6)
    static var movieReturn: Animation { departure.animation }

    struct Timing {
        let x1: Double
        let x2: Double
        let duration: TimeInterval

        var animation: Animation { .timingCurve(x1, 0, x2, 1, duration: duration) }
    }

    /// The one deliberate exception: the receded logo leaves faster than it
    /// arrives, so it is out of the way before the hero lands rather than
    /// cross-dissolving through it for the full travel.
    ///
    /// `easeInOut`, and neither `easeIn` nor `easeOut`. Ease-IN holds the logo at
    /// full strength and dumps the whole fade at the end, which reads as leaving
    /// far too late. Ease-OUT does the opposite — over half the fade lands in the
    /// first sliver of the duration — which reads as blinking out no matter how
    /// long you make it. Only a symmetric curve is actually watchable.
    ///
    /// It covers the logo's travel as well as its opacity, on one clock, so the
    /// two can't diverge.
    static var logoExit: Animation { .easeInOut(duration: 0.45) }

    /// The season chips' OPACITY leaves early, while the bar itself keeps
    /// travelling with the episode row on the ambient clock. Scoping this to the
    /// opacity is the whole trick: an earlier attempt animated the bar's
    /// position too, and it read as the chips drifting off on their own.
    ///
    /// `easeInOut`, for the same reason as `logoExit`: `easeOut` front-loads a
    /// fade so hard that most of it lands in the first fraction of the duration,
    /// and no amount of lengthening stops that reading as an instant cut. A
    /// symmetric curve is what makes it legible as an animation at all — so
    /// "sooner" has to come from a shorter duration, not a sharper curve.
    static var seasonBarFadeExit: Animation { .easeInOut(duration: 0.36) }

    /// The hero's own copy clears earlier than it travels, so it is out of the
    /// way while the browser is still arriving rather than dissolving across the
    /// whole 0.9s. Same symmetric curve as the others — see `logoExit` for why a
    /// front-loaded one reads as an instant cut.
    static var heroContentFadeExit: Animation { .easeInOut(duration: 0.4) }
    static var movieContentReturn: Animation { heroContentFadeExit.delay(0.12) }

}

enum SeriesEpisodeBrowserLayout {
    // MARK: The fixed stage
    //
    // Everything below follows one rule: **the layout is permanently in the
    // browsing arrangement, and the resting look is produced entirely by
    // render-only `.offset` transforms.**
    //
    // tvOS's focus engine scrolls a ScrollView to "reveal" whichever view just
    // took focus, using that view's LAYOUT frame. It is not optional and
    // `.scrollDisabled` does not suppress it (verified on device). Any design
    // where a focusable control's layout frame starts below the fold therefore
    // hands the page position to the focus engine — which is where the
    // overshoot on a fast UP, the half-receded hero, and the show-to-show
    // inconsistency all came from.
    //
    // So we never let that happen: the hero action row, the season bar and the
    // episode rail all have layout frames permanently inside the viewport, in
    // that vertical order. The engine has nothing to reveal, so it never
    // scrolls, so the transition is entirely ours to animate.

    /// The tvOS canvas height every constant here is derived from. Fixed rather
    /// than read from `UIScreen` so the arithmetic is inspectable in tests.
    static let screenHeightReference: CGFloat = 1080

    /// Distance the browser is pulled up into the hero, as a negative top
    /// padding. The column does not bottom out on the screen edge — that made
    /// the episode row sit uncomfortably low, with the focused card's captions
    /// jammed against the bottom. The receded stage is:
    ///
    ///     0    …  155    dead space (hero backdrop only)
    ///     155  …  229    hero action row (parked, masked out — never covered)
    ///      72  …  272    receded logo        ← RENDER ONLY, not in layout
    ///     272  …  360    season bar          ← the column starts here
    ///     360  …  880    episode rail
    ///     880  …  1080   slack for the focused card's scale + halo
    ///
    /// That slack is not decoration. Sizing the rail flush to 1080 let a focused
    /// card's expanded frame cross the bottom edge, and tvOS scrolled the page up
    /// to reveal it — which dragged the whole browser up with it.
    ///
    /// Two hard rules keep tvOS's focus engine out of this:
    /// 1. Every focusable frame stays *inside* the viewport (ending short of the
    ///    bottom edge is fine; overflowing it is not, and so is sitting above the
    ///    top edge — an off-screen item simply cannot be focused).
    /// 2. No focusable frame may be covered by another view's layout frame, or
    ///    the engine treats it as unreachable. That is why the logo is an
    ///    overlay: as a column row it sat squarely on the hero action row.
    static let browserColumnTopInset: CGFloat = 272
    static let heroOverlap: CGFloat = screenHeightReference - browserColumnTopInset
    static let movieGap: CGFloat = 32
    static let movieTravel = heroOverlap + movieGap

    /// Render-only (drawn as an overlay above the column, see `SeriesEpisodeBrowser`).
    static let recededLogoHeight: CGFloat = 200
    /// A real, fixed viewport for the horizontal tab rail. Constraining the
    /// ScrollView itself removes its excess vertical proposal while keeping its
    /// rendered frame and tvOS focus-section geometry identical.
    static let seasonBarHeight: CGFloat = 88
    /// Softens the clipped boundary before the fixed season-request accessory.
    static let seasonRequestFadeWidth: CGFloat = 72
    /// How far a focused season chip may render outside the bar's scroll
    /// viewport — enough for its focus scale and halo. The gutter to the left of
    /// the first chip is much wider than this, so the overflow never reaches the
    /// screen edge.
    static let seasonBarFocusOverflow: CGFloat = 80
    /// Default stage height. When enlarged captions need more space the rail
    /// grows down, away from the hero, without moving its focus anchor.
    static let episodeRailHeight: CGFloat = 520

    /// Distance from the bottom of the episode rail to Cast/Related. A single
    /// constant now: the whole column shares one resting drop, so the extras
    /// ride down off the bottom of the screen with the episode row rather than
    /// needing their own resting position.
    static let extrasBrowsingGap: CGFloat = 64

    /// Parallax. The column moves as one body, and these two travel a little
    /// further on top of that so they trail the episode row in and out rather
    /// than arriving locked to it.
    ///
    /// The logo's share is deliberately small. It is already being carried
    /// `browserRestDrop` (≈588pt) by the column; stacking a large parallax on
    /// top meant it crossed ~250pt in the first 150ms and no fade duration could
    /// stop that reading as a blink.
    static let logoParallaxDrop: CGFloat = 100
    static let extrasParallaxDrop: CGFloat = 160

    /// How far the browser column is pushed back DOWN for the resting page, so
    /// only the top of the episode artwork peeks below the full-screen hero.
    /// Render-only, so the rail's focus frame stays on screen the whole time.
    /// Tracks `browserColumnTopInset`: the column's layout moved up, so the
    /// resting drop grows by the same amount to leave the peek identical.
    static let browserRestDrop: CGFloat = 588

    /// The hero action row's layout must sit above the season bar (or DOWN from
    /// Play could never reach it, and UP from a season chip could never reach
    /// the hero) — with real clearance, on screen, and uncovered. It parks at
    /// 112…186 and `heroContentRestDrop` pushes it visually back down to the
    /// lower third for the resting page.
    static let heroContentBottomLift: CGFloat = 860
    static let heroContentRestDrop: CGFloat = 683
    /// Extra rise for the hero content as the browser takes over, on top of
    /// giving back `heroContentRestDrop`.
    ///
    /// This was pinned at 0 for a long time on the theory that tvOS refuses to
    /// focus an item rendered off-screen — a lift used to make UP from a season
    /// chip dead. The real culprit turned out to be the `.opacity(0)` that hid
    /// the hero at the time: a zero-alpha view is genuinely unfocusable, whereas
    /// a masked one is not. With the mask in place the content can travel again.
    ///
    /// Still worth treating as load-bearing: if UP from the season bar ever goes
    /// dead again, this is the first constant to put back to 0.
    static let heroContentRecedeLift: CGFloat = 250
    static let heroBackdropRecedeLift: CGFloat = 1000

    /// Align the episode column's visible content—not the taller rail viewport—
    /// with screen center.
    static let focusedContentShift: CGFloat = 110
    static let focusAnchorY = episodeRailHeight / 2 - focusedContentShift

    static var screenHeight: CGFloat {
        #if canImport(UIKit)
        UIScreen.main.bounds.height
        #else
        1080
        #endif
    }

    /// No scroll runway is needed any more.
    ///
    /// It existed to give tvOS's focus reveal room to centre the episode row on
    /// a page that ended at the browser. The reveal no longer runs at all — the
    /// rail's layout frame is permanently on screen — so padding the page would
    /// only add dead space below the last row.
    static let trailingRunwayHeight: CGFloat = 0
}

/// One fixed-geometry stage for the receded series logo, Seasons, and Episodes.
/// Its static overlap makes the episode row peek below the resting full-screen
/// hero; one shared rail-center anchor moves this whole composition to its final
/// position when either Seasons or Episodes first receives focus.
struct SeriesEpisodeBrowser<SeasonContent: View, EpisodeContent: View>: View {
    let series: MediaItem
    @Binding var isReceded: Bool
    let showsSeasons: Bool
    let focusAnchorID: String
    @ViewBuilder let seasonContent: () -> SeasonContent
    @ViewBuilder let episodeContent: () -> EpisodeContent

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsSeasons {
                seasonContent()
            }

            ZStack(alignment: .top) {
                episodeContent()
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(
                        minHeight: SeriesEpisodeBrowserLayout.episodeRailHeight
                    )

                VStack(spacing: 0) {
                    Color.clear.frame(height: SeriesEpisodeBrowserLayout.focusAnchorY)
                    Color.clear
                        .frame(width: 1, height: 1)
                        .id(focusAnchorID)
                    Spacer(minLength: 0)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .frame(
                maxWidth: .infinity,
                minHeight: SeriesEpisodeBrowserLayout.episodeRailHeight,
                alignment: .topLeading
            )
            .padding(.top, showsSeasons ? 0 : SeriesEpisodeBrowserLayout.seasonBarHeight)

        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // A BACKGROUND, so the logo draws *behind* the column and slides away
        // under the episode row rather than across it.
        //
        // Render-only either way, and that is the point: the receded logo used
        // to be the first row of this column, which put its LAYOUT frame
        // directly on top of the hero action row's. tvOS's focus engine treats a
        // candidate covered by another view as unreachable, so UP from a season
        // chip found nothing. Here it draws in exactly the same place while
        // contributing no layout and no focus geometry at all.
        .background(alignment: .top) {
            DetailRecededLogo(item: series, isReceded: $isReceded)
        }
        // NOTE: the resting drop is applied by the page, to the browser AND
        // everything below it together (see `SeriesDetailView`), so Cast and
        // Related travel with the episode row instead of staying put while it
        // slides away.
        .environment(\.plozzMetrics, .standard)
    }
}

struct SeriesRecedeReveal<Content: View>: View {
    @Binding var isReceded: Bool
    /// Reveals the content regardless of the recede state. Used by the season bar,
    /// whose chips must never be invisible while they hold focus.
    var forceVisible: Bool = false
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The bar travels with the episode rail — it is carried by the column, like
    /// every other row — and the ONLY thing that happens here is its opacity.
    ///
    /// Deliberately no offset of its own: a private one makes the chips drift
    /// independently of the rail, which is exactly what they must not do. The
    /// animation below therefore only ever reaches the opacity, never a
    /// position. Arriving it restates the ambient animation so the fade lands
    /// with the column's motion; leaving it runs short and front-loaded, so the
    /// chips are gone early while the bar is still travelling.
    var body: some View {
        let revealed = isReceded || forceVisible
        content()
            // Alpha-zero controls leave tvOS's focus tree. Mask the drawing,
            // like the hero, so DOWN can reach the resting season bar. Preserve
            // the focused pill's overflow through this outer reveal mask too.
            .mask {
                Rectangle()
                    .padding(-SeriesEpisodeBrowserLayout.seasonBarFocusOverflow)
                    .opacity(revealed ? 1 : 0)
            }
            .animation(
                reduceMotion
                    ? nil
                    : (revealed
                        ? SeriesHeroRevealTransition.ambient
                        : SeriesHeroRevealTransition.seasonBarFadeExit),
                value: revealed
            )
    }
}

#if os(tvOS)
/// While the browser moves into place, native focus must not reveal its moving
/// cards by scrolling the page as well. Only the outer scroll view is gated;
/// horizontal episode navigation and the page's explicit scrollTo remain live.
/// Attach to the browser itself so returns from lower rows restore its stage.
struct SeriesBrowserRevealScrollGuard: UIViewRepresentable {
    enum MovieRow { case leading, lower }
    let isActive: Bool
    var movieRow: MovieRow?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> GuardView {
        let view = GuardView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: GuardView, context: Context) {
        view.isActive = isActive
        view.movieRow = movieRow
        view.reduceMotion = reduceMotion
        view.apply()
    }

    static func dismantleUIView(_ view: GuardView, coordinator: ()) {
        view.stop()
    }

    final class GuardView: UIView {
        var isActive = false
        var movieRow: MovieRow?
        private var landingHold: NSKeyValueObservation?
        private var restoringLanding = false
        var reduceMotion = false
        private weak var scrollView: UIScrollView?
        private var focusLeftBrowser = false
        private var pageReturnInFlight = false
        private var pageReturnGeneration: UInt = 0

        override func didMoveToWindow() {
            super.didMoveToWindow()
            landingHold = nil
            NotificationCenter.default.removeObserver(self)
            if window != nil {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(focusDidUpdate(_:)),
                    name: UIFocusSystem.didUpdateNotification, object: nil
                )
            }
            apply()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            apply()
        }

        func apply() {
            guard window != nil, isActive || pageReturnInFlight, !focusLeftBrowser else {
                restore()
                return
            }
            if let scroll = enclosingScrollView {
                if scrollView !== scroll {
                    restore()
                    // The resting movie hero already owns the scroll lock.
                    // Do not save that temporary state and reapply it over Cast.
                    guard scroll.isScrollEnabled else { return }
                    scrollView = scroll
                }
                scroll.isScrollEnabled = false
            }
        }

        private var enclosingScrollView: UIScrollView? {
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView { return scroll }
                ancestor = view.superview
            }
            return nil
        }

        @objc private func focusDidUpdate(_ notification: Notification) {
            guard let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey]
                    as? UIFocusUpdateContext else { return }
            if movieRow != nil {
                let horizontal = !context.focusHeading.intersection([.left, .right]).isEmpty
                // A lazy card can start outside the viewport horizontally.
                // Its row, not the size of its caption, owns the vertical landing.
                if horizontal || (landingHold != nil && context.focusHeading.isEmpty),
                   let frame = NativeFocusRegion.frame(of: context.nextFocusedItem, in: self),
                   (bounds.minY...bounds.maxY).contains(frame.midY) {
                    holdVerticalLanding()
                    return
                }
                landingHold = nil
                if movieRow == .lower { return }
            }
            let isInside = NativeFocusRegion.contains(context.nextFocusedItem, in: self)
            if context.nextFocusedItem != nil {
                focusLeftBrowser = !isInside
                if !isInside {
                    pageReturnGeneration &+= 1
                    pageReturnInFlight = false
                }
            }
            // Release synchronously, before UIKit schedules the next row's scroll.
            // SwiftUI's previous reveal state can survive several rapid moves.
            apply()
            // Replacing the focused loading card can trigger another native
            // reveal even though both targets are in the same leading row.
            let replacesLeadingCard = movieRow == .leading && context.focusHeading.isEmpty
            guard isInside, replacesLeadingCard || !NativeFocusRegion.contains(context.previouslyFocusedItem, in: self),
                  let coordinator = notification.userInfo?[UIFocusSystem.animationCoordinatorUserInfoKey]
                    as? UIFocusAnimationCoordinator,
                  let scroll = enclosingScrollView else { return }
            if movieRow == .leading {
                // The column travels into place independently. A native focus reveal
                // of its offscreen starting frame would move the page a second time.
                holdVerticalLanding(at: -scroll.adjustedContentInset.top)
            }
            let reveal = { [weak self, weak scroll] in
                guard let self, window != nil, let scroll,
                      NativeFocusRegion.contains(
                        UIFocusSystem.focusSystem(for: self)?.focusedItem, in: self
                      ) else { return }
                scroll.setContentOffset(
                    CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top),
                    animated: false
                )
            }
            if reduceMotion {
                coordinator.addCoordinatedAnimations { UIView.performWithoutAnimation(reveal) }
            } else {
                // Native focus can defer its animation block until the outgoing
                // effect ends. Start the page clock now and prevent a competing reveal.
                pageReturnGeneration &+= 1
                let generation = pageReturnGeneration
                pageReturnInFlight = true
                apply()
                UIView.animate(
                    withDuration: SeriesHeroRevealTransition.pageScrollDuration,
                    delay: 0,
                    options: [.beginFromCurrentState, .allowUserInteraction,
                              .overrideInheritedDuration, .overrideInheritedCurve, .curveEaseInOut],
                    animations: reveal
                ) { [weak self] _ in
                    guard let self, pageReturnGeneration == generation else { return }
                    pageReturnInFlight = false
                    apply()
                }
            }
        }

        private func holdVerticalLanding(at offset: CGFloat? = nil) {
            guard landingHold == nil, !UIAccessibility.isVoiceOverRunning,
                  !UIAccessibility.isSwitchControlRunning, let page = enclosingScrollView else { return }
            let landing = offset ?? page.contentOffset.y
            // tvOS can reveal each focus target vertically even when scrolling
            // is disabled. Constrain only the page, never the nested rail.
            landingHold = page.observe(\.contentOffset) { [weak self] page, _ in
                MainActor.assumeIsolated {
                    guard let self, !self.restoringLanding else { return }
                    let top = -page.adjustedContentInset.top
                    let bottom = page.contentSize.height - page.bounds.height + page.adjustedContentInset.bottom
                    let target = max(top, min(landing, bottom))
                    guard page.contentOffset.y != target else { return }
                    self.restoringLanding = true
                    page.contentOffset.y = target
                    self.restoringLanding = false
                }
            }
        }

        func restore() {
            scrollView?.isScrollEnabled = true
            scrollView = nil
        }

        func stop() {
            NotificationCenter.default.removeObserver(self)
            landingHold = nil
            pageReturnGeneration &+= 1
            pageReturnInFlight = false
            restore()
        }
    }
}
#endif

struct DetailRecededLogo: View {
    let item: MediaItem
    @Binding var isReceded: Bool

    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let revealed = isReceded
        let pageMoves = legacyTV && item.kind == .movie
        let exit = item.kind == .movie ? SeriesHeroRevealTransition.movieReturn : SeriesHeroRevealTransition.logoExit
        let logo = HeroLogoArtwork(
            references: item.artworkReferences(for: .logo),
            asyncFallbackURL: logoFallback,
            displayedArtworkID: "detail:\(item.id)",
            maxWidth: 620,
            maxHeight: SeriesEpisodeBrowserLayout.recededLogoHeight,
            constrainsToBounds: true,
            alignment: .center
        ) {
            Text(item.title)
                .font(.system(size: 64, weight: .bold))
                .lineLimit(2)
                .minimumScaleFactor(0.5)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 1200, alignment: .center)
        }
        .frame(width: 620, height: SeriesEpisodeBrowserLayout.recededLogoHeight, alignment: .center)
        .opacity(revealed ? 1 : 0)
        .offset(y: revealed || reduceMotion || pageMoves ? 0 : SeriesEpisodeBrowserLayout.logoParallaxDrop)
        // Arriving restates the ambient animation exactly, so the logo still
        // lands with the hero's departure. `.animation(nil, …)` can't serve as
        // the "inherit" side — nil means "don't animate", not "use the
        // transaction".
        .animation(
            reduceMotion ? nil : (revealed ? SeriesHeroRevealTransition.ambient : exit),
            value: revealed
        )
        .frame(maxWidth: .infinity)
        .offset(y: -SeriesEpisodeBrowserLayout.recededLogoHeight)
        .allowsHitTesting(false)
        .accessibilityHidden(!revealed)

        if pageMoves {
            // Keep the logo fade local so it doesn't animate the page offset
            // a second time and cross the cast as it travels.
            logo.geometryGroup()
        } else {
            logo
        }
    }

    private var logoFallback: HeroLogoFallback? {
        let source = item
        return HeroLogoFallback(for: source, localizedResolve: { language in
            await ArtworkRouter.shared.artworkURL(.logo, for: source, language: language)
        })
    }

}
#endif

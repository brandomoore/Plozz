#if canImport(SwiftUI)
import CoreNetworking
import SwiftUI
import CoreModels
import CoreUI
import MetadataKit
#if canImport(UIKit)
import UIKit
#endif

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
    static let duration: TimeInterval = 0.9
    static let pageScrollDuration: TimeInterval = 0.6
    static let arrival = Timing(x1: 0.4, x2: 0.2, duration: duration)
    static var ambient: Animation { arrival.animation }
    static let departure = Timing(x1: 0.35, x2: 0.32, duration: 0.6)
    static var movieReturn: Animation { departure.animation }

    struct Timing {
        let x1: Double
        let x2: Double
        let duration: TimeInterval

        var animation: Animation { .timingCurve(x1, 0, x2, 1, duration: duration) }
    }

    static var logoExit: Animation { .easeInOut(duration: 0.45) }

    static var seasonBarFadeExit: Animation { .easeInOut(duration: 0.36) }

    static var heroContentFadeExit: Animation { .easeInOut(duration: 0.4) }
    static var movieContentReturn: Animation { heroContentFadeExit.delay(0.12) }

}

enum SeriesEpisodeBrowserLayout {
    // MARK: The fixed stage
    // tvOS scrolls to reveal focused layout frames even with scrolling disabled. Keep those
    // frames inside the viewport and animate only render offsets.

    static let screenHeightReference: CGFloat = 1080

    static let browserColumnTopInset: CGFloat = 272
    static let heroOverlap: CGFloat = screenHeightReference - browserColumnTopInset
    static let movieGap: CGFloat = 32
    static let movieTravel = heroOverlap + movieGap

    static let recededLogoHeight: CGFloat = 200
    static let seasonBarHeight: CGFloat = 88
    static let seasonRequestFadeWidth: CGFloat = 72
    static let seasonBarFocusOverflow: CGFloat = 80
    static let episodeRailHeight: CGFloat = 520

    static let extrasBrowsingGap: CGFloat = 64

    static let logoParallaxDrop: CGFloat = 100
    static let extrasParallaxDrop: CGFloat = 160

    static let browserRestDrop: CGFloat = 588

    static let heroContentBottomLift: CGFloat = 860
    static let heroContentRestDrop: CGFloat = 683
    static let heroContentRecedeLift: CGFloat = 250
    static let heroBackdropRecedeLift: CGFloat = 1000

    static let focusedContentShift: CGFloat = 110
    static let focusAnchorY = episodeRailHeight / 2 - focusedContentShift

    static var screenHeight: CGFloat {
        #if canImport(UIKit)
        UIScreen.main.bounds.height
        #else
        1080
        #endif
    }

}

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
        // A logo in the column can cover the hero action row's layout frame, making it
        // unreachable from the season bar. A background adds no focus geometry.
        .background(alignment: .top) {
            DetailRecededLogo(item: series, isReceded: $isReceded)
        }
        .environment(\.plozzMetrics, .standard)
    }
}

struct SeriesRecedeReveal<Content: View>: View {
    @Binding var isReceded: Bool
    var forceVisible: Bool = false
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let revealed = isReceded || forceVisible
        content()
            // tvOS excludes zero-alpha controls from focus. Mask the resting season bar
            // so Down can still reach it.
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
                    // The resting movie hero temporarily disables scrolling.
                    // Saving that state would leave scrolling disabled over
                    // Cast.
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
            apply()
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

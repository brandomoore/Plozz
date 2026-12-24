#if canImport(SwiftUI)
import SwiftUI
import CoreUI
import CoreModels
import FeatureHomeCore
import MetadataKit
#if canImport(UIKit)
import UIKit
#endif

private enum HomeBackdropCompositing {
    #if os(tvOS)
    static let usesCachedScrim =
        ProcessInfo.processInfo.environment["PLZHOME_CACHED_SCRIM"] != "0"
    #else
    static let usesCachedScrim =
        ProcessInfo.processInfo.environment["PLZHOME_CACHED_SCRIM"] == "1"
    #endif
}

/// Shared Home **hero** backdrop, designed around the Apple TV app's "parallax
/// wipe" page transition.
///
/// ### Why this shape
/// Every SwiftUI-driven attempt at the wipe (two opacity layers, `.transition`,
/// a `.offset` filmstrip, `zIndex`) suffered the same intermittent wrong-order
/// artifact: SwiftUI is free to decompose one logical transition into two
/// independently-scheduled, wrongly-ordered animations — especially under rapid
/// paging or an interrupted animation. A UIKit cross-dissolve fixed the ordering
/// but is motionless and, per Brandon, "ugly."
///
/// This version keeps the winning idea — **the transition lives entirely in UIKit
/// / Core Animation; SwiftUI only hands it a target** — but replaces the dissolve
/// with the real Apple TV effect: a **wipe with content parallax**. See
/// ``HeroWipeContainerView``:
/// - a transient page stack with **explicit `zPosition`** (each incoming page on
///   top) so rapid wipes overlap without interrupting one another;
/// - the incoming page is *revealed by a clip window that grows from the entering
///   edge* — the old image stays in place and is progressively covered, rather than
///   both sliding the full width;
/// - within that window the incoming art is shifted toward the entering edge and
///   *settles* to center (and the outgoing art drifts a little, slowly) — the depth
///   cue that makes it read as parallax. You never see the incoming image's true
///   left edge until it lands.
/// - it rides an **ease-out** curve (fast in, gently decelerating to the settle).
///
/// SwiftUI owns only the STATIC treatment (legibility scrim, bottom dissolve mask,
/// overscan breakout, vertical scroll parallax) — none of which changes between
/// slides, so none of it animates.
public struct HomeHeroBackdrop: View {
    /// How the art changes when `slideID` does.
    public enum Transition: Sendable {
        /// The carousel's parallax wipe from the entering edge.
        case wipe
        /// A dissolve, for a hero that changes with every focus move: a wipe per
        /// card reads as motion the viewer did not ask for.
        case crossfade
    }

    /// Where the legibility shading sits.
    public enum ScrimStyle: Sendable {
        /// The carousel's text sits low on the left over art that melts into rows.
        case carousel
        /// The art is drawn at its own shape and anchored to the trailing edge,
        /// fading out to the left, where the text sits on the page, and out at the
        /// bottom, behind the rows. More of the picture shows than when it is
        /// cropped to fill the screen.
        case browse
    }

    /// Ordered candidate backdrop references for the **currently fronted** slide.
    let references: [ArtworkReference]
    /// Last-resort async art lookup (e.g. TMDb) when none of `urls` load.
    let asyncFallbackURL: (@Sendable () async -> URL?)?
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    let artworkPlacement: ArtworkPlacement?
    let sharedResolutionIdentity: String?
    /// Stable identity of the fronted slide (the item id). A *change* in this is
    /// what triggers a wipe — never a mere `urls` array rebuild for the same slide.
    let slideID: String
    /// Direction of the page that fronted `slideID`: `true` = forward (incoming
    /// enters from the trailing edge), `false` = backward (from the leading edge).
    let forward: Bool
    let width: CGFloat
    let height: CGFloat
    /// Extra image above the resting viewport for an incoming vertical transition.
    let topOverscan: CGFloat
    /// Legibility scrim tone — dark in dark mode, light in light mode.
    let scrimTone: Color
    /// How far UP (points) to translate the backdrop when the hero recedes: 0 at
    /// rest, `recedeLift` when receded. Animated internally on a slow 1.6s smooth
    /// curve so the artwork keeps gliding up for ~1s after the content lift settles
    /// (the Apple TV feel).
    var recedeLift: CGFloat = 0
    /// Whether the hero is receded (focus moved down to Continue Watching). At rest
    /// the right side keeps its vivid image (the hero looks its best); when receded
    /// the right side melts into the app background much more — like the left — so
    /// the whole backdrop blends together as you browse the rows below, instead of
    /// leaving a hard image edge on the right.
    var receded: Bool = false
    /// Shared trailer player rendered above the still image. The still remains
    /// underneath, so opacity can crossfade without a blank frame.
    var trailerController: HeroTrailerController? = nil
    var showsTrailer: Bool = false
    /// tvOS owns the full screen and breaks out horizontally. iPad embeds this
    /// renderer in an already-measured usable region and disables that breakout
    /// so the explicit width stays anchored through the physical trailing edge.
    var ignoresHorizontalSafeArea: Bool = true
    /// Custom-rail-only alignment. Its content inset gives this fixed-width
    /// artwork a slot wider than the panel; leading alignment prevents that extra
    /// width being split into a black strip on the left. Native tab styles keep
    /// the historical centered alignment.
    var alignsArtworkToLeadingEdge: Bool = false
    /// Home relinquishes its scrim during a navigation push while preserving the
    /// shared video underneath. The incoming detail hero supplies the one visible
    /// scrim, preventing the two dark overlays from stacking during handoff.
    var scrimOpacity: Double = 1
    var transition: Transition = .wipe
    var scrimStyle: ScrimStyle = .carousel

    public init(
        references: [ArtworkReference],
        asyncFallbackURL: (@Sendable () async -> URL?)?,
        slideID: String,
        forward: Bool,
        width: CGFloat,
        height: CGFloat,
        topOverscan: CGFloat = 0,
        scrimTone: Color,
        recedeLift: CGFloat = 0,
        receded: Bool = false,
        trailerController: HeroTrailerController? = nil,
        showsTrailer: Bool = false,
        ignoresHorizontalSafeArea: Bool = true,
        alignsArtworkToLeadingEdge: Bool = false,
        scrimOpacity: Double = 1,
        sharedResolutionIdentity: String? = nil,
        transition: Transition = .wipe,
        scrimStyle: ScrimStyle = .carousel,
        artworkPlacement: ArtworkPlacement? = nil
    ) {
        self.references = references
        self.artworkPlacement = artworkPlacement
        self.asyncFallbackURL = asyncFallbackURL
        self.sharedResolutionIdentity = sharedResolutionIdentity
        self.slideID = slideID
        self.forward = forward
        self.width = width
        self.height = height
        self.topOverscan = topOverscan
        self.scrimTone = scrimTone
        self.recedeLift = recedeLift
        self.receded = receded
        self.trailerController = trailerController
        self.showsTrailer = showsTrailer
        self.ignoresHorizontalSafeArea = ignoresHorizontalSafeArea
        self.alignsArtworkToLeadingEdge = alignsArtworkToLeadingEdge
        self.scrimOpacity = scrimOpacity
        self.transition = transition
        self.scrimStyle = scrimStyle
    }

    public init(
        urls: [URL],
        asyncFallbackURL: (@Sendable () async -> URL?)?,
        slideID: String,
        forward: Bool,
        width: CGFloat,
        height: CGFloat,
        topOverscan: CGFloat = 0,
        scrimTone: Color,
        recedeLift: CGFloat = 0,
        receded: Bool = false,
        trailerController: HeroTrailerController? = nil,
        showsTrailer: Bool = false,
        ignoresHorizontalSafeArea: Bool = true,
        alignsArtworkToLeadingEdge: Bool = false,
        scrimOpacity: Double = 1,
        sharedResolutionIdentity: String? = nil,
        transition: Transition = .wipe,
        scrimStyle: ScrimStyle = .carousel
    ) {
        self.init(
            references: urls.map(ArtworkReference.remote),
            asyncFallbackURL: asyncFallbackURL,
            slideID: slideID,
            forward: forward,
            width: width,
            height: height,
            topOverscan: topOverscan,
            scrimTone: scrimTone,
            recedeLift: recedeLift,
            receded: receded,
            trailerController: trailerController,
            showsTrailer: showsTrailer,
            ignoresHorizontalSafeArea: ignoresHorizontalSafeArea,
            alignsArtworkToLeadingEdge: alignsArtworkToLeadingEdge,
            scrimOpacity: scrimOpacity,
            sharedResolutionIdentity: sharedResolutionIdentity,
            transition: transition,
            scrimStyle: scrimStyle
        )
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.plozzPinnedSidebarActive) private var pinnedSidebarActive
    #if os(tvOS)
    @Environment(\.plozzPrefersFlatCompositing) private var flatCompositing
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.displayScale) private var displayScale
    #endif
    private var isLight: Bool { colorScheme == .light }

    /// Height fraction at which the bottom melt BEGINS. Theme-aware: light mode
    /// starts much higher (a taller, gentler fade) because the revealed **white**
    /// background contrasts hard with the artwork and needs a long runway to hide
    /// the edge; dark mode reveals **black**, which blends with dark image edges,
    /// so it can start lower and stay compact. Applied uniformly across the whole
    /// width (see `dissolveMask`).
    private var meltStart: CGFloat { isLight ? 0.38 : 0.62 }

    /// Where the artwork sits in its slot.
    ///
    /// On tvOS the slot begins at the physical leading edge of the panel but is
    /// slightly WIDER than the screen, so centring the fixed-width artwork split
    /// the difference and left a black strip down the left with the same amount
    /// spilling off-screen to the right. Leading-aligned, the artwork starts at the
    /// panel edge — which is what full-bleed means here.
    private var artworkAlignment: Alignment {
        if scrimStyle == .browse { return .trailing }
        return alignsArtworkToLeadingEdge ? .leading : .center
    }

    public var body: some View {
        dissolvedSurface
            .frame(maxWidth: .infinity, alignment: artworkAlignment)
            // Keep the translation inside the safe-area breakout.
            .modifier(HomeVerticalMotion(y: -recedeLift - topOverscan))
            .animation(reduceMotion ? nil : .smooth(duration: 0.96), value: recedeLift)
            .animation(reduceMotion ? nil : .smooth(duration: 0.96), value: receded)
            .ignoresSafeArea(
                edges: ignoresHorizontalSafeArea
                    ? [.top, .horizontal]
                    : .top
            )
    }

    @ViewBuilder private var dissolvedSurface: some View {
        #if os(tvOS)
        if flatCompositing, scrimStyle == .browse, transition == .crossfade,
           !showsTrailer, layoutDirection == .leftToRight,
           let treatment = browseTreatment {
            wipeImage(treatment: treatment)
                .frame(width: width, height: height + topOverscan)
                .clipped()
        } else {
            backdropSurface.mask(dissolveMask)
        }
        #else
        backdropSurface.mask(dissolveMask)
        #endif
    }

    private var backdropSurface: some View {
        backdropImage
            .opacity(showsTrailer ? 0 : 1)
            .frame(width: width, height: height + topOverscan)
            .clipped()
            .overlay {
                if showsTrailer, let trailerController {
                    HeroTrailerVideoLayer(
                        controller: trailerController,
                        role: .home
                    )
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.45), value: showsTrailer)
            .overlay(scrim.opacity(scrimOpacity))
            .animation(.easeOut(duration: 0.18), value: scrimOpacity)
    }

    @ViewBuilder
    private var backdropImage: some View {
        #if canImport(UIKit)
        wipeImage(treatment: nil)
        #else
        Rectangle().fill(.tertiary)
        #endif
    }

    #if canImport(UIKit)
    private func wipeImage(treatment: BrowseTreatment?) -> some View {
        let policy = artworkPolicy.forPlacement(artworkPlacement ?? artworkPolicy.placement)
        return WipeImageView(
            references: references,
            asyncFallbackURL: asyncFallbackURL,
            prefersOnlineArtwork: policy.prefersOnlineArtwork,
            sharedResolutionIdentity: sharedResolutionIdentity.map { "\($0)|\(policy.identity)" },
            slideID: slideID,
            forward: forward,
            transition: transition,
            width: width,
            height: height + topOverscan,
            browseTopOverscan: scrimStyle == .browse ? topOverscan : nil,
            treatment: treatment
        )
        .id(policy.identity)
    }
    #endif

    /// Static across slides and under the dissolve, so shading never tints the
    /// revealed background or moves with individual artwork wipes.
    @ViewBuilder
    private var scrim: some View {
        switch scrimStyle {
        case .carousel: carouselScrim
        case .browse: Self.browseScrim(scrimTone)
        }
    }

    /// The title, description and badges stack from near the top down to the
    /// pinned row, and the row itself sits over the lower half, so the leading
    /// edge darkens for the whole height and the top edge joins it.
    /// The art already fades to the page on the left and at the bottom, so only
    /// a light wash is left to do: where a long title runs into the picture.
    private static func browseScrim(_ tone: Color) -> some View {
        HeroLegibilityScrim(
            tone: tone,
            edgePeak: 0.4,
            edges: [.leading]
        )
    }

    @ViewBuilder
    private var carouselScrim: some View {
        let shading = HeroLegibilityScrim(
            tone: scrimTone,
            edgePeak: 0.55,
            edges: [.leading, .bottom],
            sideDarkeningStart: pinnedSidebarActive ? 0 : 0.34
        )
        if HomeBackdropCompositing.usesCachedScrim {
            HeroLegibilityTexture(tone: scrimTone, extendsLeadingFade: pinnedSidebarActive)
        } else {
            shading
        }
    }

    /// A smooth, EASED vertical fade from opaque (`white × peak`) down to `clear`,
    /// holding solid until `start` then easing out to the very bottom. The extra
    /// intermediate stops give an ease-out shape so the melt reads as a gentle,
    /// gradual dissolve rather than a hard linear band. Both dissolve layers use
    /// this same curve shape, so they never produce a mismatched-curve seam.
    private func easedVerticalFade(start: CGFloat) -> LinearGradient {
        HeroArtworkFade.gradient(isLight: false, start: start)
    }

    /// Bottom dissolve mask (alpha: white keeps the image, clear lets the app
    /// background show through). **Left-weighted 2D melt**: the melt is strong on
    /// the LEFT (under the title / description / paging dots) and gentle on the
    /// right so the hero subject isn't eaten there. Both layers share
    /// `easedVerticalFade` (matching multi-stop curves) and the horizontal hand-off
    /// is gradual, so the two fades blend into one smooth field with no seam — and
    /// with NO blur, so the top / left / right image edges stay crisp (a blurred
    /// mask bled transparency in from those edges). Static per appearance; only
    /// `rightKeep` (recede) and the theme change it.
    /// Dissolves the backdrop into the page along the bottom. A single, SYMMETRIC
    /// vertical melt across the entire width, so the artwork fades gradually into
    /// the background along the whole bottom edge — not higher on the left than the
    /// right (the old left-weighted melt). When receded the melt begins higher so
    /// more of the backdrop blends into the rows below. Static per appearance; only
    /// `receded` and the theme change it.
    @ViewBuilder
    private var dissolveMask: some View {
        switch scrimStyle {
        case .carousel:
            easedVerticalFade(start: receded ? recededMeltStart : meltStart)
        case .browse:
            Self.browseMask
        }
    }

    #if os(tvOS)
    private static let browseMaskImage = ImageRenderer(content: browseMask.frame(width: 640, height: 360)).uiImage
    private static let darkScrim = ImageRenderer(content: browseScrim(.black).frame(width: 640, height: 360)).uiImage
    private static let lightScrim = ImageRenderer(content: browseScrim(.white).frame(width: 640, height: 360)).uiImage

    private var browseTreatment: BrowseTreatment? {
        guard width > 0, height > 0, scrimTone == .black || scrimTone == .white,
              let mask = Self.browseMaskImage,
              let scrim = scrimTone == .black ? Self.darkScrim : Self.lightScrim else { return nil }
        return BrowseTreatment(
            size: CGSize(width: width, height: height + topOverscan), topOverscan: topOverscan,
            scale: displayScale, mask: mask, scrim: scrim, opacity: scrimOpacity
        )
    }
    #endif

    private static var browseMask: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .white.opacity(0.18), location: 0.12),
                .init(color: .white.opacity(0.6), location: 0.25),
                .init(color: .white.opacity(0.92), location: 0.36),
                .init(color: .white, location: 0.42),
                .init(color: .white, location: 1),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .mask(HeroArtworkFade.gradient(isLight: false, start: 0.55))
    }

    /// Where the uniform melt begins when receded — higher up than at rest, so the
    /// whole backdrop blends further into the page as you browse the rows below.
    private var recededMeltStart: CGFloat { max(0.1, meltStart - 0.2) }
}

#if canImport(UIKit)
private func browseFrame(for image: UIImage, in slot: CGRect) -> CGRect {
    let scale = min(slot.width / image.size.width, slot.height / image.size.height)
    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    return CGRect(x: slot.maxX - size.width, y: slot.minY, width: size.width, height: size.height)
}

/// Aspect fit can put one image edge inside the slot's partially opaque mask.
/// Feather that edge on the artwork itself, including its overscan, before the slot treatment.
private struct BrowseEdgeFade {
    private static let locations: [CGFloat] = [0, 0.25, 0.50, 0.75, 1]
    private static let colors = [0.0, 0.14, 0.50, 0.86, 1].map { CGColor(gray: 1, alpha: $0) }
    private static let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: locations)!

    let start: CGPoint
    let end: CGPoint

    init?(frame: CGRect, in slot: CGRect) {
        guard !frame.isEmpty else { return nil }
        if frame.minX - slot.minX > 0.5 {
            start = CGPoint(x: frame.minX, y: 0)
            end = CGPoint(x: frame.minX + frame.width * 0.28, y: 0)
        } else if slot.maxY - frame.maxY > 0.5 {
            start = CGPoint(x: 0, y: frame.maxY)
            end = CGPoint(x: 0, y: frame.maxY - frame.height * 0.24)
        } else {
            return nil
        }
    }

    func apply(to context: CGContext) {
        context.saveGState()
        context.setBlendMode(.destinationIn)
        context.drawLinearGradient(Self.gradient, start: start, end: end,
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }

    @MainActor static func makeLayer() -> CAGradientLayer {
        let layer = CAGradientLayer()
        layer.colors = colors
        layer.locations = locations.map { NSNumber(value: Double($0)) }
        return layer
    }

    @MainActor func position(_ layer: CAGradientLayer, in bounds: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = bounds
        layer.startPoint = CGPoint(x: start.x / bounds.width, y: start.y / bounds.height)
        layer.endPoint = CGPoint(x: end.x / bounds.width, y: end.y / bounds.height)
        CATransaction.commit()
    }
}

/// The legacy TV otherwise masks the entire moving Showcase surface on every
/// frame. Apply the same scrim and dissolve once, in the same order, per image.
private struct BrowseTreatment: Equatable, Sendable {
    static let queue = DispatchQueue(
        label: "com.plozz.showcase-artwork", qos: .userInitiated, autoreleaseFrequency: .workItem
    )
    let size: CGSize
    let topOverscan: CGFloat
    let scale: CGFloat
    let mask: UIImage
    let scrim: UIImage
    let opacity: CGFloat

    func render(_ image: UIImage?) -> UIImage {
        let slot = CGRect(x: 0, y: topOverscan, width: size.width, height: size.height - topOverscan)
        let format = UIGraphicsImageRendererFormat()
        let frame = image.map { browseFrame(for: $0, in: slot) }
        if let image, let frame {
            format.scale = min(scale, image.size.width * image.scale / frame.width)
        } else {
            format.scale = mask.size.width / size.width
        }
        format.preferredRange = .standard
        let bounds = CGRect(
            x: 0, y: 0, width: (size.width * format.scale).rounded(.up) / format.scale,
            height: (size.height * format.scale).rounded(.up) / format.scale
        )
        return UIGraphicsImageRenderer(size: bounds.size, format: format).image { context in
            context.cgContext.interpolationQuality = .low
            if let image, let frame {
                if topOverscan > 0, let source = image.cgImage,
                   let edge = source.cropping(to: CGRect(x: 0, y: 0, width: source.width, height: 1)) {
                    UIImage(cgImage: edge).draw(in: CGRect(x: frame.minX, y: 0, width: frame.width, height: topOverscan))
                }
                image.draw(in: frame, blendMode: .copy, alpha: 1)
                BrowseEdgeFade(frame: frame, in: slot)?.apply(to: context.cgContext)
            }
            if opacity > 0 { scrim.draw(in: bounds, blendMode: .normal, alpha: opacity) }
            mask.draw(in: bounds, blendMode: .destinationIn, alpha: 1)
        }
    }
}

/// Shared hero-art acceptance policy. Some providers expose ultra-wide logo/banner
/// assets through backdrop fields; treating those as full-bleed art both looks wrong
/// and can suppress warming of a valid fallback.
public enum HeroBackdropArtworkPolicy {
    public static let maxAspectRatio: CGFloat = 3.0

    static func isUsable(_ image: UIImage) -> Bool {
        let size = image.size
        guard size.height > 0 else { return false }
        return size.width / size.height <= maxAspectRatio
    }

    @MainActor
    static func firstPaint(
        references: [ArtworkReference],
        allowsCachedLibraryArtwork: Bool,
        cachedImage: (ArtworkReference, ArtworkImageVariant) -> UIImage? = {
            ArtworkImageCache.shared.cachedImage(for: $0, variant: $1)
        },
        resolve: () async -> FirstPaintArtwork?
    ) async -> FirstPaintArtwork? {
        guard !Task.isCancelled else { return nil }
        if allowsCachedLibraryArtwork, let reference = references.first {
            for variant in [ArtworkImageVariant.heroBackdrop, .landscapeCard, .heroPreview] {
                if let image = cachedImage(reference, variant), isUsable(image),
                   image.size.width > image.size.height {
                    return FirstPaintArtwork(image: image, reference: reference, variant: variant)
                }
            }
        }
        return await resolve()
    }

    public static func hasUsableCachedArtwork(
        for references: [ArtworkReference]
    ) -> Bool {
        let cache = ArtworkImageCache.shared
        return references.contains { reference in
            [.heroBackdrop, .landscapeCard, .heroPreview].contains { variant in
                cache.cachedImage(for: reference, variant: variant).map(isUsable) == true
            }
        }
    }

    /// Warms candidates in display order until one yields a usable instant frame.
    /// A malformed primary must not prevent a valid fallback from becoming cache-hot.
    public static func warmFirstUsablePreview(
        for references: [ArtworkReference]
    ) async -> Bool {
        if hasUsableCachedArtwork(for: references) { return true }
        for reference in references {
            guard !Task.isCancelled else { return false }
            if let image = await ArtworkImageCache.shared.image(
                for: reference,
                variant: .heroPreview,
                background: true
            ), !Task.isCancelled, isUsable(image) {
                return true
            }
        }
        return false
    }

    static func hasUsableCachedArtwork(for urls: [URL]) -> Bool {
        hasUsableCachedArtwork(for: urls.map(ArtworkReference.remote))
    }

    static func warmFirstUsablePreview(for urls: [URL]) async -> Bool {
        await warmFirstUsablePreview(for: urls.map(ArtworkReference.remote))
    }
}

/// SwiftUI bridge for the parallax-wipe backdrop. The representable is *inert*:
/// it only forwards the fronted slide's identity/URLs/direction to the coordinator,
/// which owns the entire Core Animation transition. Because SwiftUI never animates
/// the image layers, it can never decompose the wipe into wrong-order pieces.
private struct WipeImageView: UIViewRepresentable {
    @Environment(\.heroArtworkDisplayReporter) private var artworkReporter
    let references: [ArtworkReference]
    let asyncFallbackURL: (@Sendable () async -> URL?)?
    let prefersOnlineArtwork: Bool
    let sharedResolutionIdentity: String?
    let slideID: String
    let forward: Bool
    let transition: HomeHeroBackdrop.Transition
    let width: CGFloat
    let height: CGFloat
    let browseTopOverscan: CGFloat?
    let treatment: BrowseTreatment?

    /// Slightly longer than a push so the easeOut "settle" tail reads clearly.
    /// Tuned by feel: 0.85 → 0.95 → 1.20 → 1.05. Both the wipe and the (slightly
    /// slower) leaving-image drift scale with this, so changing it speeds/slows the
    /// whole transition uniformly and preserves their relative trail.
    private static let duration: TimeInterval = 1.05
    /// Tiny horizontal overscan, purely to avoid a sub-pixel seam shimmer during the
    /// wipe. It is intentionally small: in the wipe model the incoming content is
    /// shifted *into* the revealed area and the outgoing only drifts a little, so
    /// full coverage holds without a large overscan (which would otherwise zoom /
    /// vertically-crop the resting image).
    private static let parallaxBleed: CGFloat = 8
    /// How far the incoming art is shifted toward the entering edge at the start,
    /// then settles to center — the parallax "glide." Independent of `bleed`; only
    /// needs to be ≤ the slide width.
    private static let parallaxIn: CGFloat = 1200
    /// How far the outgoing art drifts as it is covered by the wipe, as a FRACTION
    /// of the slide width (so the distance is robust to the actual size). At 0.625
    /// the leaving art travels ~1200pt (of the 1920 tvOS width) while the reveal
    /// sweeps the full width on the same curve — a strong parallax that reads as
    /// moving *with* the wipe. Seam-safe for any fraction ≤ 1 with the shared curve
    /// (the reveal covers the full width, always outpacing the blank strip the drift
    /// opens).
    private static let driftFraction: CGFloat = 0.625

    func makeCoordinator() -> Coordinator {
        Coordinator(duration: Self.duration)
    }

    func makeUIView(context: Context) -> HeroWipeContainerView {
        let view = HeroWipeContainerView(
            bleed: Self.parallaxBleed,
            parallaxIn: Self.parallaxIn,
            driftFraction: Self.driftFraction
        )
        view.browseTopOverscan = browseTopOverscan
        view.treatment = treatment
        context.coordinator.container = view
        context.coordinator.configure(
            width: width, height: height, reduceMotion: context.environment.accessibilityReduceMotion
        )
        context.coordinator.setArtworkReporter(artworkReporter)
        context.coordinator.update(
            references: references,
            slideID: slideID,
            forward: forward,
            transition: transition,
            asyncFallbackURL: asyncFallbackURL,
            prefersOnlineArtwork: prefersOnlineArtwork,
            sharedResolutionIdentity: sharedResolutionIdentity
        )
        return view
    }

    func updateUIView(_ uiView: HeroWipeContainerView, context: Context) {
        uiView.browseTopOverscan = browseTopOverscan
        uiView.treatment = treatment
        context.coordinator.container = uiView
        context.coordinator.configure(
            width: width, height: height, reduceMotion: context.environment.accessibilityReduceMotion
        )
        context.coordinator.setArtworkReporter(artworkReporter)
        context.coordinator.update(
            references: references,
            slideID: slideID,
            forward: forward,
            transition: transition,
            asyncFallbackURL: asyncFallbackURL,
            prefersOnlineArtwork: prefersOnlineArtwork,
            sharedResolutionIdentity: sharedResolutionIdentity
        )
    }

    static func dismantleUIView(_ uiView: HeroWipeContainerView, coordinator: Coordinator) {
        coordinator.cancelPendingLoad()
        uiView.cancelBrowseComposition()
    }

    // MARK: - Coordinator

    /// Owns transition scheduling: which slide is displayed, cache-first art loading
    /// (with a monotonic token so only the newest unresolved target can apply), and a
    /// stack of independent animators so every rapid cached page keeps playing while
    /// the next wipe opens directly above it.
    @MainActor
    final class Coordinator {
        weak var container: HeroWipeContainerView?
        private let duration: TimeInterval
        private var reduceMotion = false

        /// Identity of the slide currently settled on screen.
        private var displayedID: String?
        /// URL and resolution tier of the art currently fronted (for same-slide
        /// progressive upgrades).
        private var displayedReference: ArtworkReference?
        private var displayedQuality: ArtworkQuality?
        /// Identity of the latest requested slide (may still be loading).
        private var targetID: String?
        /// Latest candidate URLs for `targetID`, retained so a same-slide artwork
        /// upgrade arriving mid-wipe can be applied when the wipe lands.
        private var targetReferences: [ArtworkReference] = []
        private var targetForward = true
        private var transition: HomeHeroBackdrop.Transition = .wipe
        /// Monotonic load token; only the newest requested art may apply.
        private var loadToken = 0
        /// The one foreground artwork load that can still become visible. Paging
        /// cancels the previous task so skipped cold slides release their cache
        /// waiter, download, and decode instead of competing with the latest press.
        private var loadTask: Task<Void, Never>?
        private var artworkReporter: HeroArtworkDisplayReporter?
        private var reportTask: Task<Void, Never>?
        private enum ArtworkQuality: Int {
            case preview
            case full
        }
        /// Retains every active pair until its incoming reveal finishes. Each press
        /// gets its own pair; no animator is stopped to make room for another.
        private struct ActiveAnimations {
            let incoming: UIViewPropertyAnimator
            let outgoing: UIViewPropertyAnimator?
        }
        private var activeAnimations: [UUID: ActiveAnimations] = [:]

        init(duration: TimeInterval) {
            self.duration = duration
        }

        func configure(width: CGFloat, height: CGFloat, reduceMotion: Bool) {
            container?.slideSize = CGSize(width: width, height: height)
            let shouldFinish = reduceMotion && !self.reduceMotion
            self.reduceMotion = reduceMotion
            if shouldFinish { finishAnimations() }
        }

        private func finishAnimations() {
            let animations = Array(activeAnimations.values)
            activeAnimations.removeAll()
            for pair in animations {
                for animator in [pair.outgoing, pair.incoming].compactMap({ $0 })
                    where animator.state == .active {
                    animator.stopAnimation(false)
                    animator.finishAnimation(at: .end)
                }
            }
        }

        func cancelPendingLoad() {
            loadToken += 1
            loadTask?.cancel()
            loadTask = nil
            reportTask?.cancel()
            reportTask = nil
            artworkReporter = nil
            finishAnimations()
        }

        func setArtworkReporter(_ reporter: HeroArtworkDisplayReporter?) {
            guard artworkReporter?.identity != reporter?.identity else { return }
            artworkReporter = reporter
            reportDisplayedArtwork()
        }

        private func reportDisplayedArtwork() {
            reportTask?.cancel()
            reportTask = Task { @MainActor [weak self] in
                guard !Task.isCancelled, let self, let id = self.displayedID else { return }
                let artwork = self.container?.frontImage.flatMap { image in
                    self.displayedReference.map {
                        FirstPaintArtwork(image: image, reference: $0,
                                          variant: self.displayedQuality == .full ? .heroBackdrop : .heroPreview)
                    }
                }
                self.artworkReporter?.publish(artwork, itemID: id)
                self.reportTask = nil
            }
        }

        func update(
            references: [ArtworkReference],
            slideID: String,
            forward: Bool,
            transition: HomeHeroBackdrop.Transition,
            asyncFallbackURL: (@Sendable () async -> URL?)?,
            prefersOnlineArtwork: Bool,
            sharedResolutionIdentity: String?
        ) {
            targetForward = forward
            self.transition = transition
            // Same slide already shown/targeted: this is one of the countless
            // non-paging SwiftUI updates (scroll, focus, parallax). Free — except
            // we opportunistically upgrade the *displayed* slide's art if a better
            // (higher-res / router-resolved) candidate has since been cached.
            if slideID == targetID {
                if references != targetReferences {
                    // Reference trace (PLZXFAN-gated; hash only). The carried and
                    // filtered SETS are stable on device (HEROFRAME/HOMECAROUSEL), so
                    // an image that still swaps after first paint must come from the
                    // same slide's artwork references changing — enrichment adding or
                    // reordering selections. This line proves or rules that out.
                    if FanoutDiagnostics.isEnabled {
                        let joined: String = references.map { String(describing: $0) }.joined(separator: "|")
                        let stamp: Int = Int(ProcessInfo.processInfo.systemUptime * 1000)
                        FanoutDiagnostics.emit(
                            "HEROARTREF t=\(stamp) id=\(slideID.prefix(8)) "
                            + "count=\(references.count) sig=\(joined.hashValue) "
                            + "displayed=\(displayedID?.prefix(8) ?? "none")"
                        )
                    }
                    targetReferences = references
                    resolveSameSlideUpgrade(
                        references: references,
                        slideID: slideID,
                        asyncFallbackURL: asyncFallbackURL,
                        prefersOnlineArtwork: prefersOnlineArtwork,
                        sharedResolutionIdentity: sharedResolutionIdentity
                    )
                } else {
                    maybeUpgradeDisplayedArt(references: references)
                }
                return
            }
            targetID = slideID
            targetReferences = references
            // Paint an already-decoded image for this slide SYNCHRONOUSLY, before
            // any async resolution. On a relaunch the artwork is usually in the
            // decoded cache already, but the progressive path still resolves it on a
            // later turn — which is the "hero shows the no-image cover for a moment,
            // then the image appears" flash (rows, incl. Continue Watching, are
            // already painted from cache at that instant). Placing the cached image
            // here costs a dictionary lookup; progressive resolution still runs to
            // upgrade the preview to full size.
            if container?.hasPages == false, let cached = firstUsableCached(references, variant: .heroBackdrop) {
                applyResolved(
                    cached.0, reference: cached.1, quality: .full,
                    id: slideID, forward: forward
                )
            } else if container?.hasPages == false, let cached = firstUsableCached(references, variant: .heroPreview) {
                applyResolved(
                    cached.0, reference: cached.1, quality: .preview,
                    id: slideID, forward: forward
                )
            }
            beginProgressiveResolution(
                references: references,
                slideID: slideID,
                forward: forward,
                asyncFallbackURL: asyncFallbackURL,
                prefersOnlineArtwork: prefersOnlineArtwork,
                sharedResolutionIdentity: sharedResolutionIdentity
            )
        }

        /// Fronts the best synchronously cached image immediately, then keeps one
        /// cancellable task alive to progressively upgrade a preview to full hero
        /// resolution. The preview tier first reuses a decoded landscape card (free
        /// when Home already showed it), then the dedicated 768px hero preview.
        private func beginProgressiveResolution(
            references: [ArtworkReference],
            slideID: String,
            forward: Bool,
            asyncFallbackURL: (@Sendable () async -> URL?)?,
            prefersOnlineArtwork: Bool,
            sharedResolutionIdentity: String?
        ) {
            loadTask?.cancel()
            loadTask = nil
            loadToken += 1
            let token = loadToken

            loadTask = Task { [weak self] in
                guard let self else { return }
                let firstPaint = await HeroBackdropArtworkPolicy.firstPaint(
                    references: references,
                    // Shared consumers must retain their identical pinned first paint.
                    allowsCachedLibraryArtwork: sharedResolutionIdentity == nil
                        && (!prefersOnlineArtwork || asyncFallbackURL == nil)
                ) {
                    await ArtworkFirstPaintResolver.resolve(
                        references: references,
                        variant: .heroPreview,
                        maxAspectRatio: HeroBackdropArtworkPolicy.maxAspectRatio,
                        prefersLandscape: true,
                        asyncOnlineURL: asyncFallbackURL,
                        prefersOnlineArtwork: prefersOnlineArtwork,
                        sharedKey: sharedResolutionIdentity
                    )
                }
                guard let firstPaint else {
                    guard !Task.isCancelled, token == self.loadToken else { return }
                    self.loadTask = nil
                    // A refresh replaces a slide with a fresh copy whose artwork URLs
                    // are re-signed, so the new references can miss the cache for a
                    // moment. Clearing here was the visible "hero shows its image,
                    // flips to the no-image cover, then loads the image again" flash.
                    // This slide still has usable art on screen: keep it and let the
                    // upgrade path replace it when the new art is ready.
                    if self.displayedID == slideID, self.displayedReference != nil { return }
                    self.noArtResolved(for: slideID)
                    return
                }
                guard !Task.isCancelled, token == self.loadToken else { return }
                self.applyResolved(
                    firstPaint.image,
                    reference: firstPaint.reference,
                    quality: firstPaint.variant == .heroBackdrop ? .full : .preview,
                    id: slideID,
                    forward: forward
                )
                if firstPaint.variant == .heroBackdrop {
                    self.loadTask = nil
                    return
                }

                let full = await ArtworkImageCache.shared.image(
                    for: firstPaint.reference,
                    variant: .heroBackdrop,
                )
                guard !Task.isCancelled, token == self.loadToken else { return }
                self.loadTask = nil
                if let full, HeroBackdropArtworkPolicy.isUsable(full) {
                    self.applyResolved(
                        full,
                        reference: firstPaint.reference,
                        quality: .full,
                        id: slideID,
                        forward: forward
                    )
                }
            }
        }

        private func applyResolved(
            _ image: UIImage,
            reference: ArtworkReference,
            quality: ArtworkQuality,
            id: String,
            forward: Bool
        ) {
            guard id == targetID else { return } // superseded mid-load
            guard let container else { return }

            // First real paint: place with no animation.
            if !container.hasPages {
                container.setInitialImage(image)
                displayedID = id
                displayedReference = reference
                displayedQuality = quality
                reportDisplayedArtwork()
                ArtworkPaletteDiagnostics.displayed(image, reference: reference, id: id, event: "initial-\(quality)")
                return
            }
            // Same target: replace only when the URL changes at an equal tier, or
            // resolution improves. Swapping the top page's UIImage leaves its reveal
            // geometry and animator untouched, so preview → full never restarts the
            // wipe and a late preview can never downgrade a full frame.
            if id == displayedID {
                let currentQuality = displayedQuality ?? .preview
                guard quality.rawValue >= currentQuality.rawValue else { return }
                guard reference == displayedReference else { return }
                guard quality != displayedQuality else { return }
                container.frontImage = image
                displayedQuality = quality
                reportDisplayedArtwork()
                ArtworkPaletteDiagnostics.displayed(image, reference: reference, id: id, event: "upgrade-\(quality)")
                return
            }
            startWipe(to: image, reference: reference, id: id, forward: forward)
            displayedID = id
            displayedReference = reference
            displayedQuality = quality
            reportDisplayedArtwork()
            ArtworkPaletteDiagnostics.displayed(image, reference: reference, id: id, event: "transition-\(quality)")
        }

        /// Couldn't resolve any art for the slide. Clear stale art rather than
        /// displaying the previous title's backdrop under the new title's metadata.
        private func noArtResolved(for id: String) {
            guard id == targetID else { return }
            container?.clear()
            displayedID = id
            displayedReference = nil
            displayedQuality = nil
            reportDisplayedArtwork()
            HeroArtDiagnostics.emit("palette hero event=no-art item=\(HandoffDiagnostics.correlationID(id))")
        }

        /// Upgrade the *currently displayed* slide's art in place (no wipe) if a
        /// better candidate is now cached. Guarded to the displayed slide so a
        /// still-loading target can never swap the visible art without its wipe.
        private func maybeUpgradeDisplayedArt(references: [ArtworkReference]) {
            guard targetID == displayedID, let container else { return }
            guard displayedQuality != .full,
                  let displayedReference,
                  let image = ArtworkImageCache.shared.cachedImage(
                      for: displayedReference,
                      variant: .heroBackdrop
                  ),
                  HeroBackdropArtworkPolicy.isUsable(image) else { return }
            if container.hasPages {
                container.frontImage = image
            } else {
                container.setInitialImage(image)
            }
            displayedQuality = .full
            reportDisplayedArtwork()
            if let displayedID {
                ArtworkPaletteDiagnostics.displayed(image, reference: displayedReference, id: displayedID, event: "cached-upgrade-full")
            }
        }

        private func startWipe(to image: UIImage, reference: ArtworkReference, id: String, forward: Bool) {
            guard let container else { return }
            if reduceMotion || transition == .crossfade {
                startCrossfade(to: image, id: id, in: container)
                return
            }
            let prepared = container.prepareWipe(incomingImage: image, forward: forward)
            let animationID = UUID()

            // The two pages ride DIFFERENT curves on purpose: the wipe keeps its
            // original snappy speed, and the leaving art trails it a little (a parallax
            // lag), rather than matching it.
            //
            // Incoming reveal — the original expo-out: near-instant off the mark,
            // easing softly into the landing. This is "the wipe," unchanged in speed.
            let incomingCurve = UICubicTimingParameters(
                controlPoint1: CGPoint(x: 0.16, y: 1.0),
                controlPoint2: CGPoint(x: 0.3, y: 1.0)
            )
            // Outgoing drift — the SAME front-loaded character (prompt start, no linger,
            // settles) but a notch gentler, so the leaving art is a little slower than
            // the wipe and visibly trails it. Its control-point x's are pushed right so
            // it reaches the landing slightly later than the reveal. Seam-safe: it is
            // strictly slower than the reveal at every instant, so the reveal (covering
            // the full width) always stays ahead of the fractional drift.
            let outgoingCurve = UICubicTimingParameters(
                controlPoint1: CGPoint(x: 0.22, y: 1.0),
                controlPoint2: CGPoint(x: 0.44, y: 1.0)
            )

            // Incoming page: the reveal. Owns completion.
            let incomingAnimator = UIViewPropertyAnimator(
                duration: duration,
                timingParameters: incomingCurve
            )
            incomingAnimator.addAnimations {
                container.animateIncoming(prepared.incoming)
            }
            incomingAnimator.addCompletion { [weak self, weak container] _ in
                guard let self, let container else { return }
                container.finishWipe(prepared.incoming)
                self.activeAnimations[animationID] = nil
                if self.targetID == id {
                    self.maybeUpgradeDisplayedArt(references: self.targetReferences)
                }
            }

            // Outgoing page: the leaving art drifts on its own slightly-slower curve, so
            // it trails the wipe. It animates a nested content wrapper, so the drift
            // never interrupts that page's own reveal.
            let outgoingAnimator = prepared.outgoing.map { outgoing in
                let animator = UIViewPropertyAnimator(
                    duration: duration,
                    timingParameters: outgoingCurve
                )
                animator.addAnimations {
                    container.animateOutgoing(outgoing, forward: forward)
                }
                return animator
            }

            activeAnimations[animationID] = ActiveAnimations(
                incoming: incomingAnimator,
                outgoing: outgoingAnimator
            )
            incomingAnimator.startAnimation()
            outgoingAnimator?.startAnimation()
        }

        /// Dissolves the new art in over whatever is showing, including a dissolve
        /// still under way, so moving quickly across cards never snaps.
        private func startCrossfade(to image: UIImage, id: String, in container: HeroWipeContainerView) {
            if container.treatment != nil {
                container.showBrowseImage(image, duration: Self.crossfadeDuration)
                return
            }
            let incoming = container.prepareCrossfade(incomingImage: image)
            let animationID = UUID()
            let animator = UIViewPropertyAnimator(
                duration: Self.crossfadeDuration,
                curve: .easeInOut
            )
            animator.addAnimations {
                container.animateCrossfade(incoming)
            }
            animator.addCompletion { [weak self, weak container] _ in
                guard let self, let container else { return }
                container.finishWipe(incoming)
                self.activeAnimations[animationID] = nil
                if self.targetID == id {
                    self.maybeUpgradeDisplayedArt(references: self.targetReferences)
                }
            }
            activeAnimations[animationID] = ActiveAnimations(incoming: animator, outgoing: nil)
            animator.startAnimation()
        }

        /// Long enough to read as a dissolve rather than a cut, short enough that
        /// the art keeps up with a viewer moving card to card.
        private static let crossfadeDuration: TimeInterval = 0.5

        private func resolveSameSlideUpgrade(
            references: [ArtworkReference],
            slideID: String,
            asyncFallbackURL: (@Sendable () async -> URL?)?,
            prefersOnlineArtwork: Bool,
            sharedResolutionIdentity: String?
        ) {
            if displayedID == slideID, displayedReference != nil {
                maybeUpgradeDisplayedArt(references: references)
                return
            }
            beginProgressiveResolution(
                references: references,
                slideID: slideID,
                forward: targetForward,
                asyncFallbackURL: asyncFallbackURL,
                prefersOnlineArtwork: prefersOnlineArtwork,
                sharedResolutionIdentity: sharedResolutionIdentity
            )
        }

        // MARK: - Loading

        private func firstUsableCached(
            _ references: [ArtworkReference],
            variant: ArtworkImageVariant
        ) -> (UIImage, ArtworkReference)? {
            for reference in references {
                guard let cached = ArtworkImageCache.shared.cachedImage(
                    for: reference,
                    variant: variant
                ) else { continue }
                if HeroBackdropArtworkPolicy.isUsable(cached) { return (cached, reference) }
            }
            return nil
        }

        private func firstUsableLoaded(
            _ references: [ArtworkReference],
            variant: ArtworkImageVariant,
            asyncFallbackURL: (@Sendable () async -> URL?)?
        ) async -> (UIImage, ArtworkReference)? {
            for reference in references {
                guard !Task.isCancelled else { return nil }
                guard let loaded = await ArtworkImageCache.shared.image(
                    for: reference,
                    variant: variant
                ) else { continue }
                guard !Task.isCancelled else { return nil }
                if HeroBackdropArtworkPolicy.isUsable(loaded) { return (loaded, reference) }
            }
            guard !Task.isCancelled else { return nil }
            if let asyncFallbackURL, let url = await asyncFallbackURL() {
                guard !Task.isCancelled else { return nil }
                if let loaded = await ArtworkImageCache.shared.image(for: url, variant: variant),
                   !Task.isCancelled,
                   HeroBackdropArtworkPolicy.isUsable(loaded) {
                    return (loaded, .remote(url))
                }
            }
            return nil
        }
    }
}

/// The UIKit view that owns the Apple TV **parallax wipe**. Hosts a transient stack
/// of pages: each new press adds an incoming page above every active wipe, so older
/// reveals continue underneath instead of being completed or cancelled.
///
/// The transition is a *wipe*, not a push:
/// - The **incoming** page is on top and is *revealed by a clip window that grows
///   from the entering edge* (right→left when paging forward; mirrored backward).
///   Its content is also shifted toward that edge at the start and *settles* to
///   center — so the art glides in (parallax) and you never see its true left edge
///   until it lands.
/// - The **outgoing** page sits underneath, essentially in place, drifting only a
///   little (and slowly) as it is progressively *covered* by the wipe.
///
/// Each page isolates its reveal geometry from its outgoing drift: the clip window
/// and content center animate on separate views, so a page can keep revealing while
/// the next page starts drifting it underneath. Completed pages prune only layers
/// they fully cover; active layers above them remain untouched.
final class HeroWipeContainerView: UIView {
    struct WipeHandle {
        fileprivate let page: SlidePage
    }

    struct PreparedWipe {
        let incoming: WipeHandle
        let outgoing: WipeHandle?
    }

    /// Tiny horizontal overscan on each inner image view, purely to avoid a
    /// sub-pixel seam shimmer during the wipe. Coverage does *not* depend on it in
    /// the wipe model, so it stays small to avoid zooming the resting image.
    private let bleed: CGFloat
    /// How far the *incoming* content is shifted toward the entering edge at the
    /// start of a wipe, settling to 0 — the parallax "glide."
    private let parallaxIn: CGFloat
    /// How far the *outgoing* content drifts away as it is covered, as a fraction of
    /// the slide width (multiplied by `effectiveSize.width` at animate time).
    private let driftFraction: CGFloat

    private var pages: [SlidePage] = []
    private var revealingPages = Set<ObjectIdentifier>()

    var browseTopOverscan: CGFloat? {
        didSet {
            guard browseTopOverscan != oldValue else { return }
            for page in pages { page.browseTopOverscan = browseTopOverscan }
        }
    }

    // Artwork reporting and progressive upgrades need the source, not the tinted bitmap.
    private var browseImage: UIImage?
    private var composition: DispatchWorkItem?
    private var renderingID = 0
    private var pendingFade: TimeInterval = 0
    fileprivate var treatment: BrowseTreatment? {
        didSet {
            guard treatment != oldValue else { return }
            let changesOpacity = oldValue != nil && oldValue?.opacity != treatment?.opacity
            showBrowseImage(browseImage, duration: changesOpacity ? 0.18 : 0)
        }
    }

    fileprivate func cancelBrowseComposition() {
        composition?.cancel()
        composition = nil
        renderingID &+= 1
        pendingFade = 0
    }

    fileprivate func showBrowseImage(_ image: UIImage?, duration: TimeInterval) {
        guard let treatment else { return }
        composition?.cancel()
        browseImage = image
        renderingID &+= 1
        let id = renderingID
        if duration > 0 || image == nil { pendingFade = duration }
        guard let image else {
            composition = nil
            presentBrowseImage(treatment.render(nil))
            return
        }
        let work = DispatchWorkItem { [weak self] in
            let output = treatment.render(image)
            DispatchQueue.main.async {
                guard let self, self.renderingID == id else { return }
                self.composition = nil
                self.presentBrowseImage(output)
            }
        }
        composition = work
        BrowseTreatment.queue.async(execute: work)
    }

    private func presentBrowseImage(_ output: UIImage) {
        let duration = pendingFade
        pendingFade = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if duration > 0, let prior = layer.presentation()?.contents ?? layer.contents {
            let fade = CABasicAnimation(keyPath: "contents")
            fade.fromValue = prior
            fade.toValue = output.cgImage
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(fade, forKey: "contents")
        } else if browseImage == nil {
            layer.removeAnimation(forKey: "contents")
        }
        layer.contents = output.cgImage
        CATransaction.commit()
    }

    var hasPages: Bool { !pages.isEmpty || browseImage != nil }
    var pageCount: Int { pages.count }
    var activeWipeCount: Int { revealingPages.count }

    /// Authoritative slide size (from SwiftUI's frame). Preferred over `bounds` so
    /// offset math is correct even before the first layout pass.
    var slideSize: CGSize = .zero {
        didSet {
            guard revealingPages.isEmpty, slideSize != oldValue else { return }
            layoutAtRest()
        }
    }

    init(bleed: CGFloat, parallaxIn: CGFloat, driftFraction: CGFloat) {
        self.bleed = bleed
        self.parallaxIn = parallaxIn
        self.driftFraction = driftFraction
        super.init(frame: .zero)
        clipsToBounds = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard revealingPages.isEmpty else { return }
        layoutAtRest()
    }

    private var effectiveSize: CGSize {
        slideSize == .zero ? bounds.size : slideSize
    }

    /// Rest state: only the top page remains and fills the container.
    private func layoutAtRest() {
        guard let front = pages.last else { return }
        for obsolete in pages.dropLast() {
            obsolete.removeFromSuperview()
        }
        pages = [front]
        let size = effectiveSize
        let full = CGRect(origin: .zero, size: size)
        front.resetOutgoingDrift()
        front.setWindow(full, contentX: 0, size: size)
        front.layer.zPosition = 0
    }

    // MARK: - Front image accessor (no animation)

    var frontImage: UIImage? {
        get { browseImage ?? pages.last?.image }
        set {
            if treatment != nil { showBrowseImage(newValue, duration: 0) }
            else { pages.last?.image = newValue }
        }
    }

    func setInitialImage(_ image: UIImage?) {
        if treatment != nil {
            showBrowseImage(image, duration: 0)
            return
        }
        clear()
        let page = makePage(image: image)
        addSubview(page)
        pages = [page]
        layoutAtRest()
    }

    func clear() {
        if browseImage != nil { showBrowseImage(nil, duration: 0) }
        for page in pages {
            page.removeFromSuperview()
        }
        revealingPages.removeAll()
        pages.removeAll()
    }

    // MARK: - Wipe lifecycle

    /// Stage the incoming page as a *zero-width window* pinned to the entering edge,
    /// on top, with its content pre-shifted toward that edge for the parallax glide.
    /// Called synchronously, before the animation, so z-order is deterministic.
    func prepareWipe(incomingImage: UIImage, forward: Bool) -> PreparedWipe {
        if pages.isEmpty {
            setInitialImage(nil)
        }
        let size = effectiveSize
        let outgoing = pages.last
        let incoming = makePage(image: incomingImage)

        // Incoming: zero-width window on the entering edge (forward → right edge,
        // opening leftward; backward → left edge, opening rightward). Content is
        // shifted toward the entering edge so it glides in as the window opens.
        let startWindow = forward
            ? CGRect(x: size.width, y: 0, width: 0, height: size.height)
            : CGRect(x: 0, y: 0, width: 0, height: size.height)
        incoming.setWindow(startWindow, contentX: forward ? parallaxIn : -parallaxIn, size: size)
        incoming.layer.zPosition = CGFloat(pages.count)
        addSubview(incoming)
        pages.append(incoming)
        revealingPages.insert(ObjectIdentifier(incoming))

        return PreparedWipe(
            incoming: WipeHandle(page: incoming),
            outgoing: outgoing.map { WipeHandle(page: $0) }
        )
    }

    /// Stages the incoming page over the current art at full size and clear, for a
    /// dissolve. Shares ``finishWipe(_:)``, which prunes what it now covers.
    func prepareCrossfade(incomingImage: UIImage) -> WipeHandle {
        if pages.isEmpty {
            setInitialImage(nil)
        }
        let size = effectiveSize
        let incoming = makePage(image: incomingImage)
        incoming.setWindow(CGRect(origin: .zero, size: size), contentX: 0, size: size)
        incoming.alpha = 0
        incoming.layer.zPosition = CGFloat(pages.count)
        addSubview(incoming)
        pages.append(incoming)
        revealingPages.insert(ObjectIdentifier(incoming))
        return WipeHandle(page: incoming)
    }

    func animateCrossfade(_ handle: WipeHandle) {
        handle.page.alpha = 1
    }

    /// The animatable step, split so each page can ride its own timing curve.
    /// `animateIncoming` opens the reveal window to full-screen while the incoming
    /// content settles to center (driven ease-out); `animateOutgoing` translates a
    /// nested content wrapper slowly the other way (driven ease-in).
    func animateIncoming(_ handle: WipeHandle) {
        let size = effectiveSize
        handle.page.setWindow(CGRect(origin: .zero, size: size), contentX: 0, size: size)
    }

    func animateOutgoing(_ handle: WipeHandle, forward: Bool) {
        let drift = effectiveSize.width * driftFraction
        handle.page.setOutgoingDrift(forward ? -drift : drift)
    }

    /// Settle this incoming page and remove only pages below it. Any later pages
    /// remain above it with their independent animations untouched.
    func finishWipe(_ handle: WipeHandle) {
        let incoming = handle.page
        guard let incomingIndex = pages.firstIndex(where: { $0 === incoming }) else { return }
        let size = effectiveSize
        let full = CGRect(origin: .zero, size: size)
        incoming.setWindow(full, contentX: 0, size: size)
        incoming.alpha = 1
        revealingPages.remove(ObjectIdentifier(incoming))

        for obsolete in pages[..<incomingIndex] {
            revealingPages.remove(ObjectIdentifier(obsolete))
            obsolete.removeFromSuperview()
        }
        pages.removeFirst(incomingIndex)
        for (index, page) in pages.enumerated() {
            page.layer.zPosition = CGFloat(index)
        }
    }

    private func makePage(image: UIImage?) -> SlidePage {
        let page = SlidePage()
        page.bleed = bleed
        page.browseTopOverscan = browseTopOverscan
        page.image = image
        return page
    }
}

/// A single hero "page": a clipping window containing an inner image view. The
/// page's own `frame` is the visible clip window (which the wipe grows); the inner
/// image is positioned so its content maps to a fixed spot in *container* space
/// regardless of the window. It carries a tiny `bleed` overscan on each side only
/// to avoid a sub-pixel seam shimmer while the window animates.
fileprivate final class SlidePage: UIView {
    private let contentView = UIView()
    private let imageView = UIImageView()
    private let overscanImage = UIImageView()
    private lazy var browseEdgeMask = BrowseEdgeFade.makeLayer()
    var bleed: CGFloat = 0
    var browseTopOverscan: CGFloat? {
        didSet { layoutImage() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.backgroundColor = .clear
        overscanImage.clipsToBounds = true
        contentView.addSubview(overscanImage)
        contentView.addSubview(imageView)
        addSubview(contentView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var image: UIImage? {
        get { imageView.image }
        set {
            imageView.image = newValue
            overscanImage.image = browseTopOverscan == nil ? nil : newValue
            layoutImage()
        }
    }

    /// Set this page's clip `window` (container coords) and position the image so
    /// its logical left edge lands at `contentX` in *container* coords. Both the
    /// page frame and the content wrapper's center are set here; animating a
    /// `setWindow` call interpolates both together, so the content stays correctly
    /// anchored at every frame.
    ///
    /// Outgoing drift uses the wrapper's transform while this uses center/bounds,
    /// avoiding concurrent writes to the same animatable property.
    func setWindow(_ window: CGRect, contentX: CGFloat, size: CGSize) {
        frame = window
        // The image spans [contentX - bleed, contentX + size.width + bleed] in
        // container coords; convert to this page's local coords (subtract origin).
        let contentSize = CGSize(width: size.width + 2 * bleed, height: size.height)
        contentView.bounds = CGRect(origin: .zero, size: contentSize)
        contentView.center = CGPoint(
            x: contentX - bleed - window.origin.x + contentSize.width / 2,
            y: contentSize.height / 2
        )
        layoutImage()
    }

    private func layoutImage() {
        guard let topOverscan = browseTopOverscan, let image = imageView.image,
              image.size.width > 0, image.size.height > 0 else {
            imageView.frame = contentView.bounds
            overscanImage.isHidden = true
            contentView.layer.mask = nil
            return
        }
        let slot = CGRect(
            x: bleed, y: topOverscan,
            width: max(0, contentView.bounds.width - 2 * bleed),
            height: max(0, contentView.bounds.height - topOverscan)
        )
        let frame = browseFrame(for: image, in: slot)
        imageView.frame = frame
        if let fade = BrowseEdgeFade(frame: frame, in: slot) {
            fade.position(browseEdgeMask, in: contentView.bounds)
            contentView.layer.mask = browseEdgeMask
        } else {
            contentView.layer.mask = nil
        }
        // Transition coverage extends the image's top edge without enlarging
        // or lifting the resting artwork. It is above the screen after settling.
        overscanImage.isHidden = topOverscan <= 0
        overscanImage.image = image
        overscanImage.layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1 / (image.size.height * image.scale))
        overscanImage.frame = CGRect(x: imageView.frame.minX, y: 0, width: imageView.frame.width, height: topOverscan)
    }

    func setOutgoingDrift(_ x: CGFloat) {
        contentView.transform = CGAffineTransform(translationX: x, y: 0)
    }

    func resetOutgoingDrift() {
        contentView.transform = .identity
    }
}
#endif
#endif

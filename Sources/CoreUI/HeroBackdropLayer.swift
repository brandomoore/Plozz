#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreNetworking
import MetadataKit

#if os(tvOS)
@MainActor
struct DetailBackdropArtworkSource {
    let references: [ArtworkReference]
    let settings: MetadataProviderSettings
    let fallback: (@Sendable () async -> URL?)?
    let key: String
    let previewKey: String

    init(item: MediaItem, policy: ArtworkPresentationPolicy) {
        let policy = policy.forArea(.details).forPlacement(.detailBackdrop)
        self.init(
            references: policy.references(for: item, placement: .detailBackdrop),
            pinIdentity: "detail:\(item.stablePresentationID)",
            policy: policy,
            fallback: MediaArtworkSource.heroFallback(for: item, placement: .detailBackdrop, language: policy.artworkLanguage),
            lookupIdentity: MetadataQuery(item).seriesScoped.enrichmentCacheKey
        )
    }

    init(
        references: [ArtworkReference], pinIdentity: String,
        policy: ArtworkPresentationPolicy, fallback: (@Sendable () async -> URL?)?,
        lookupIdentity: String? = nil
    ) {
        self.references = references
        self.settings = policy.metadataSettings
        self.fallback = fallback
        key = ArtworkResolveKey.make(
            references: references, variant: .heroBackdrop, maxAspectRatio: 3,
            pinIdentity: pinIdentity,
            providerPolicyIdentity: policy.identity,
            prefersLandscape: true, lookupIdentity: lookupIdentity
        )
        previewKey = ArtworkResolveKey.make(
            references: references, variant: .heroPreview, maxAspectRatio: 3,
            pinIdentity: pinIdentity,
            providerPolicyIdentity: policy.identity,
            prefersLandscape: true, lookupIdentity: lookupIdentity
        )
    }
}

@MainActor
final class DetailBackdropArtworkRequest {
    let key: String
    let task: Task<FirstPaintArtwork?, Never>
    private let warmup: DetailBackdropWarmup?

    init?(item: MediaItem, policy: ArtworkPresentationPolicy) {
        let source = DetailBackdropArtworkSource(item: item, policy: policy)
        guard !source.references.isEmpty else { return nil }
        key = source.key
        let warmup = DetailBackdropFocusPrewarmer.claim(matching: key)
        self.warmup = warmup
        let fallback = warmup?.fallback ?? source.fallback
        task = Task {
            await ArtworkFirstPaintResolver.resolve(
                references: source.references, variant: .heroPreview, maxAspectRatio: 3,
                prefersLandscape: true,
                asyncOnlineURL: fallback,
                prefersOnlineArtwork: source.settings.preferOnlineArtwork
            )
        }
    }

    func cancel() {
        task.cancel()
        warmup?.cancel()
    }

    deinit { task.cancel() }
}

@MainActor
private final class DetailBackdropURLLookup {
    private let resolve: @Sendable () async -> URL?
    private var task: Task<URL?, Never>?

    init(resolve: @escaping @Sendable () async -> URL?) { self.resolve = resolve }

    func value() async -> URL? {
        if let task { return await task.value }
        let resolve = resolve
        let task = Task(priority: .utility) { await resolve() }
        self.task = task
        return await task.value
    }

    func cancel() { task?.cancel() }
}

@MainActor
fileprivate final class DetailBackdropWarmup {
    let source: DetailBackdropArtworkSource
    let task: Task<FirstPaintArtwork?, Never>
    let fallback: (@Sendable () async -> URL?)?
    private let lookup: DetailBackdropURLLookup?
    var isClaimed = false

    init(source: DetailBackdropArtworkSource) {
        self.source = source
        let lookup = source.fallback.map { DetailBackdropURLLookup(resolve: $0) }
        self.lookup = lookup
        let fallback: (@Sendable () async -> URL?)? = lookup.map { lookup in
            { await lookup.value() }
        }
        self.fallback = fallback
        task = Task(priority: .utility) {
            await ArtworkFirstPaintResolver.resolve(
                references: source.references, variant: .heroPreview, maxAspectRatio: 3,
                prefersLandscape: true,
                asyncOnlineURL: fallback,
                prefersOnlineArtwork: source.settings.preferOnlineArtwork,
                background: true
            )
        }
    }

    func cancel() {
        task.cancel()
        lookup?.cancel()
    }
}

@MainActor
enum DetailBackdropFocusPrewarmer {
    private static var current: DetailBackdropWarmup?

    static func warm(_ source: DetailBackdropArtworkSource) async {
        guard !source.references.isEmpty,
              ArtworkSeedMemo.prepared(for: source.key, variant: .heroBackdrop) == nil,
              ArtworkSeedMemo.prepared(for: source.previewKey, variant: .heroPreview) == nil else { return }
        current?.cancel()
        let warmup = DetailBackdropWarmup(source: source)
        current = warmup
        await withTaskCancellationHandler {
            let result = await warmup.task.value
            if !Task.isCancelled, !warmup.isClaimed, let result {
                ArtworkSeedMemo.store(result, for: source.previewKey)
            }
            if current === warmup { current = nil }
        } onCancel: {
            Task { @MainActor in
                if !warmup.isClaimed { warmup.cancel() }
                if current === warmup { current = nil }
            }
        }
    }

    fileprivate static func claim(matching key: String) -> DetailBackdropWarmup? {
        guard let current, current.source.key == key else { return nil }
        current.isClaimed = true
        self.current = nil
        return current
    }
}

private struct DetailBackdropFocusWarmup: ViewModifier {
    let item: MediaItem?
    let isFocused: Bool
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.plozzCardCaptionIsShowcase) private var isShowcase
    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV

    private struct Selection: Equatable {
        let item: MediaItem
        let policy: ArtworkPresentationPolicy
    }

    func body(content: Content) -> some View {
        let selection = isFocused ? item.flatMap { item in
            item.kind == .movie || item.kind == .series
                ? Selection(item: item, policy: artworkPolicy) : nil
        } : nil
        content.task(id: selection) {
            guard let selection else { return }
            do {
                let delay = MediaRowView.focusReportMilliseconds(legacyShowcase: isShowcase && legacyTV)
                try await Task.sleep(for: .milliseconds(delay))
                // Resolving references and building metadata keys is itself
                // speculative work; don't do it for cards passed on the way.
                await DetailBackdropFocusPrewarmer.warm(
                    DetailBackdropArtworkSource(item: selection.item, policy: selection.policy)
                )
            } catch is CancellationError {
                // Moving past a title must not start an artwork lookup.
            } catch {
                PlozzLog.app.error("Detail artwork focus warmup failed: \(String(describing: error))")
            }
        }
    }
}

private enum DetailBackdropCompositing {
    static let usesCachedScrim =
        ProcessInfo.processInfo.environment["PLZDETAIL_CACHED_SCRIM"] != "0"
}
#endif

public extension View {
    @ViewBuilder
    func preloadDetailBackdropOnFocus(for item: MediaItem?, isFocused: Bool) -> some View {
        #if os(tvOS)
        modifier(DetailBackdropFocusWarmup(item: item, isFocused: isFocused))
        #else
        self
        #endif
    }
}

/// The shared, full-bleed hero **backdrop** treatment: a wide landscape image
/// with a mode-appropriate legibility scrim and a bottom dissolve that melts the
/// artwork into the app background. Detail pages share Home's fixed legibility
/// shading while retaining their own dissolve geometry.
///
/// It is deliberately *purely visual and layout-neutral*: it renders as the host
/// view's `.background`, ignores the tvOS overscan safe area, and never reports a
/// size that would inflate its parent's layout width — matching how the detail
/// hero hosts its backdrop.
///
/// ### Background-video slot (phased trailer support)
/// The optional `backgroundVideo` view builder overlays the static image and
/// receives the exact same scrim + dissolve + clip treatment, so a muted looping
/// trailer can later be faded in on top of the still without any rework. It is an
/// `EmptyView` by default (today), so the image-only path is byte-for-byte the
/// same as the detail hero's original backdrop.
public struct HeroBackdropLayer<Video: View>: View {
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    #if os(tvOS)
    @Environment(\.detailEntranceSession) private var detailEntrance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var artworkResolution = ArtworkResolutionState()
    #endif
    /// Ordered candidate backdrop URLs (first that loads and is wide enough wins).
    private let references: [ArtworkReference]
    /// Last-resort async art lookup (e.g. TMDb fanart) when none of `urls` load.
    private let asyncFallbackURL: (@Sendable () async -> URL?)?
    /// The backdrop's rendered height (the caller scales this by any hero-height
    /// fraction / bottom extension before passing it in).
    private let height: CGFloat
    /// Legibility scrim tone — dark in dark mode (for light content), light in
    /// light mode (for dark content). Geometry is identical; only the tone flips.
    private let scrimTone: Color
    /// Layout-neutral vertical translation used by a receding hero. Applied before
    /// overscan breakout so the full artwork layer moves as one screen-pinned image.
    private let verticalOffset: CGFloat
    /// Fraction of the height at which the bottom dissolve *begins* (the image is
    /// fully opaque above it and fades to transparent by the bottom edge). The
    /// item **detail** hero melts into the page early (`0.33`) because content
    /// scrolls up over it; the **Home** hero fills the screen, so it keeps the
    /// artwork opaque far lower and only feathers the very bottom into the
    /// Continue Watching panel.
    private let dissolveStart: CGFloat
    /// Whether this layer breaks out of the tvOS overscan safe area itself. `true`
    /// (the detail hero + the single-image case) makes it span the physical screen
    /// edge to edge. `false` is used when the caller lays several backdrops side by
    /// side (the Home hero filmstrip): each cell must stay at its exact frame width
    /// so the strip tiles correctly, and the *container* applies the overscan
    /// breakout once for the whole strip.
    private let ignoresOverscan: Bool
    /// Opacity of the still image beneath the video slot. Detail handoff sets
    /// this to zero while the shared trailer is already playing, letting the
    /// existing Home video remain visible through the navigation transition
    /// until the newly-mounted AVPlayerLayer presents its first frame.
    private let stillImageOpacity: Double
    private let pinIdentity: String?
    private let lookupIdentity: String?
    /// Overrides the platform default for embedding and controlled comparisons.
    /// Unsupported tones/directions still retain the original analytic shading.
    private let prefersCachedScrim: Bool?
    /// Overlaid on the still image; empty today, hosts a faded-in trailer later.
    private let backgroundVideo: () -> Video

    public init(
        urls: [URL],
        asyncFallbackURL: (@Sendable () async -> URL?)? = nil,
        height: CGFloat,
        scrimTone: Color,
        verticalOffset: CGFloat = 0,
        dissolveStart: CGFloat = 0.33,
        ignoresOverscan: Bool = true,
        stillImageOpacity: Double = 1,
        pinIdentity: String? = nil,
        lookupIdentity: String? = nil,
        prefersCachedScrim: Bool? = nil,
        @ViewBuilder backgroundVideo: @escaping () -> Video
    ) {
        self.references = urls.map(ArtworkReference.remote)
        self.asyncFallbackURL = asyncFallbackURL
        self.height = height
        self.scrimTone = scrimTone
        self.verticalOffset = verticalOffset
        self.dissolveStart = dissolveStart
        self.ignoresOverscan = ignoresOverscan
        self.stillImageOpacity = stillImageOpacity
        self.pinIdentity = pinIdentity
        self.lookupIdentity = lookupIdentity
        self.prefersCachedScrim = prefersCachedScrim
        self.backgroundVideo = backgroundVideo
    }

    public init(
        references: [ArtworkReference],
        asyncFallbackURL: (@Sendable () async -> URL?)? = nil,
        height: CGFloat,
        scrimTone: Color,
        verticalOffset: CGFloat = 0,
        dissolveStart: CGFloat = 0.33,
        ignoresOverscan: Bool = true,
        stillImageOpacity: Double = 1,
        pinIdentity: String? = nil,
        lookupIdentity: String? = nil,
        prefersCachedScrim: Bool? = nil,
        @ViewBuilder backgroundVideo: @escaping () -> Video
    ) {
        self.references = references
        self.asyncFallbackURL = asyncFallbackURL
        self.height = height
        self.scrimTone = scrimTone
        self.verticalOffset = verticalOffset
        self.dissolveStart = dissolveStart
        self.ignoresOverscan = ignoresOverscan
        self.stillImageOpacity = stillImageOpacity
        self.pinIdentity = pinIdentity
        self.lookupIdentity = lookupIdentity
        self.prefersCachedScrim = prefersCachedScrim
        self.backgroundVideo = backgroundVideo
    }

    public var body: some View {
        FallbackAsyncImage(
            references: references,
            prefersLandscape: true,
            maxAspectRatio: 3.0,
            variant: .heroBackdrop,
            // Put a real image up while the 2000px pass decodes. Home's hero has
            // always done this; the detail hero opened onto a scrim instead.
            previewVariant: .heroPreview,
            artworkPolicy: artworkPolicy.forArea(.details).forPlacement(.detailBackdrop),
            asyncFallbackURL: asyncFallbackURL,
            pinIdentity: pinIdentity,
            lookupIdentity: lookupIdentity,
            content: ArtworkFillImage.init,
            placeholder: { ambientPlaceholder }
        )
        .reportingHeroArtwork(id: pinIdentity)
        #if os(tvOS)
        .environment(\.artworkResolutionState, artworkResolution)
        .onChange(of: artworkResolution.image, initial: true) { _, image in
            if stillImageOpacity > 0, let image { detailEntrance?.resolvedDestinationArtwork(image) }
        }
        .onChange(of: artworkResolution.isResolved, initial: true) { _, resolved in
            if stillImageOpacity > 0, resolved, artworkResolution.image == nil {
                detailEntrance?.destinationArtworkUnavailable()
            }
        }
        #endif
        .opacity(stillImageOpacity)
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipped()
        // Trailer slot: overlays the still (and so inherits the scrim + dissolve
        // below). Empty today — no layout or visual effect on the image-only path.
        .overlay { backgroundVideo() }
        .overlay(scrim)
        .mask(dissolveMask)
        .offset(y: verticalOffset)
        // Break out of the tvOS overscan safe area so the backdrop spans the full
        // screen edge to edge — across the top too, otherwise the top overscan
        // inset shows through as a black bar above the artwork. Skipped when the
        // caller tiles several cells (the Home hero filmstrip) and applies the
        // breakout once at the container instead.
        .modifier(OverscanBreakout(enabled: ignoresOverscan))
    }

    /// Details have no rail: retain the softer upper corner for every navigation
    /// style, and reveal the shading before the foreground without moving it.
    private var scrim: some View {
        scrimContent
            #if os(tvOS)
            .opacity(isScrimVisible ? 1 : 0)
            .animation(
                reduceMotion ? nil : detailEntrance.map {
                    DetailEntranceMotion.reveal(duration: $0.timing.reveal)
                },
                value: isScrimVisible
            )
            #endif
    }

    #if os(tvOS)
    private var isScrimVisible: Bool {
        reduceMotion || (detailEntrance?.isBackdropShadingVisible ?? true)
    }
    #endif

    @ViewBuilder
    private var scrimContent: some View {
        if usesCachedScrim {
            HeroLegibilityTexture(tone: scrimTone)
        } else {
            analyticScrim
        }
    }

    private var usesCachedScrim: Bool {
        if let prefersCachedScrim { return prefersCachedScrim }
        #if os(tvOS)
        return DetailBackdropCompositing.usesCachedScrim
        #else
        return false
        #endif
    }

    private var analyticScrim: some View {
        HeroLegibilityScrim(
            tone: scrimTone,
            edgePeak: 0.55,
            edges: [.leading, .bottom],
            sideDarkeningStart: 0.34
        )
    }

    /// Dissolves the backdrop's own alpha to transparent over the lower portion
    /// (top third stays a clean image) so the real app background shows straight
    /// through — a perfectly seamless transition with no second colour to mismatch.
    private var dissolveMask: some View {
        LinearGradient(
            stops: [
                .init(color: .white, location: 0.0),
                .init(color: .white, location: dissolveStart),
                .init(color: .clear, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Never put the outgoing thumbnail back under the incoming detail artwork.
    private var ambientPlaceholder: some View {
        LinearGradient(
            colors: [
                scrimTone.opacity(0.28),
                scrimTone.opacity(0.10)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// Applies the tvOS overscan breakout only when `enabled`, so the same backdrop
/// view can either span the physical screen (detail hero / single image) or stay
/// within its given frame (a cell in the Home hero filmstrip).
private struct OverscanBreakout: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content.ignoresSafeArea(edges: [.top, .horizontal])
        } else {
            content
        }
    }
}

public extension HeroBackdropLayer where Video == EmptyView {
    /// Image-only backdrop (no trailer slot) — the default today.
    init(
        urls: [URL],
        asyncFallbackURL: (@Sendable () async -> URL?)? = nil,
        height: CGFloat,
        scrimTone: Color,
        verticalOffset: CGFloat = 0,
        dissolveStart: CGFloat = 0.33,
        ignoresOverscan: Bool = true,
        stillImageOpacity: Double = 1,
        prefersCachedScrim: Bool? = nil
    ) {
        self.init(
            urls: urls,
            asyncFallbackURL: asyncFallbackURL,
            height: height,
            scrimTone: scrimTone,
            verticalOffset: verticalOffset,
            dissolveStart: dissolveStart,
            ignoresOverscan: ignoresOverscan,
            stillImageOpacity: stillImageOpacity,
            prefersCachedScrim: prefersCachedScrim,
            backgroundVideo: { EmptyView() }
        )
    }

    init(
        references: [ArtworkReference],
        asyncFallbackURL: (@Sendable () async -> URL?)? = nil,
        height: CGFloat,
        scrimTone: Color,
        verticalOffset: CGFloat = 0,
        dissolveStart: CGFloat = 0.33,
        ignoresOverscan: Bool = true,
        stillImageOpacity: Double = 1,
        prefersCachedScrim: Bool? = nil
    ) {
        self.init(
            references: references,
            asyncFallbackURL: asyncFallbackURL,
            height: height,
            scrimTone: scrimTone,
            verticalOffset: verticalOffset,
            dissolveStart: dissolveStart,
            ignoresOverscan: ignoresOverscan,
            stillImageOpacity: stillImageOpacity,
            prefersCachedScrim: prefersCachedScrim,
            backgroundVideo: { EmptyView() }
        )
    }
}
#endif

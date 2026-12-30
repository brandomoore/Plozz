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
                await DetailBackdropFocusPrewarmer.warm(
                    DetailBackdropArtworkSource(item: selection.item, policy: selection.policy)
                )
            } catch is CancellationError {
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

public struct HeroBackdropLayer<Video: View>: View {
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    #if os(tvOS)
    @Environment(\.detailEntranceSession) private var detailEntrance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var artworkResolution = ArtworkResolutionState()
    #endif
    private let references: [ArtworkReference]
    private let asyncFallbackURL: (@Sendable () async -> URL?)?
    private let height: CGFloat
    private let scrimTone: Color
    private let verticalOffset: CGFloat
    private let dissolveStart: CGFloat
    private let ignoresOverscan: Bool
    private let stillImageOpacity: Double
    private let pinIdentity: String?
    private let lookupIdentity: String?
    private let prefersCachedScrim: Bool?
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
        .overlay { backgroundVideo() }
        .overlay(scrim)
        .mask(dissolveMask)
        .offset(y: verticalOffset)
        .modifier(OverscanBreakout(enabled: ignoresOverscan))
    }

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

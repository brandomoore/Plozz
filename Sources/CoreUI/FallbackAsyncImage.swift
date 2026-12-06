#if canImport(SwiftUI)
import SwiftUI
import CoreModels
#if canImport(UIKit)
import Observation
import UIKit
#endif

#if os(tvOS)
@MainActor @Observable
final class ArtworkResolutionState {
    var image: UIImage?
    var isResolved = false
}

private struct ArtworkResolutionStateKey: EnvironmentKey {
    static let defaultValue: ArtworkResolutionState? = nil
}

extension EnvironmentValues {
    var artworkResolutionState: ArtworkResolutionState? {
        get { self[ArtworkResolutionStateKey.self] }
        set { self[ArtworkResolutionStateKey.self] = newValue }
    }
}
#endif

/// Loads the first artwork URL that succeeds from an ordered list of candidates,
/// advancing to the next whenever one fails (or is missing). When every
/// candidate is exhausted it renders the supplied placeholder.
///
/// Used by cards so an episode with no thumbnail can transparently fall back to
/// its series artwork, then to a neutral placeholder, with a single declaration.
///
/// When `maxAspectRatio` is set (width ÷ height), a candidate that loads but is
/// wider than that ratio is treated as unusable and skipped — this is how the
/// poster grid rejects "junk" provider art (a 16:9 episode still, or a
/// stills-grid composite Plex grabbed for an unmatched movie) and falls back to
/// the clean title placeholder instead of showing a wrong, wide image.
///
/// `content` decides how the resolved image is laid out, and defaults to the
/// crop-to-fill every card wants. A caller supplies its own when one image has
/// to be drawn more than once — Continue Watching draws the picture *and* a
/// mirrored continuation of it (see ``ExtendedArtworkFill``) — because taking
/// the resolved `Image` here keeps that to a single decode and a single resolve
/// task, where two `FallbackAsyncImage`s over the same URL would run two.
public struct FallbackAsyncImage<Content: View, Placeholder: View>: View {
    private let references: [ArtworkReference]
    private let prefersPrimaryReference: Bool
    private let prefersLandscape: Bool
    private let maxAspectRatio: CGFloat?
    private let variant: ArtworkImageVariant
    private let previewVariant: ArtworkImageVariant?
    private let asyncFallbackURL: (@Sendable () async -> URL?)?
    private let artworkPolicy: ArtworkPresentationPolicy?
    private let onResolveReference: ((ArtworkReference?) -> Void)?
    private let pinIdentity: String?
    private let sharedResolutionIdentity: String?
    private let lookupIdentity: String?
    private let content: (Image) -> Content
    private let placeholder: () -> Placeholder
    private var showsPlaceholderWhileLoading = false
    private var revealsColdPoster = false

    public init(
        references: [ArtworkReference],
        prefersPrimaryReference: Bool = false,
        prefersLandscape: Bool = false,
        maxAspectRatio: CGFloat? = nil,
        variant: ArtworkImageVariant = .original,
        previewVariant: ArtworkImageVariant? = nil,
        artworkPolicy: ArtworkPresentationPolicy? = nil,
        asyncFallbackURL: (@Sendable () async -> URL?)? = nil,
        onResolveReference: ((ArtworkReference?) -> Void)? = nil,
        pinIdentity: String? = nil,
        sharedResolutionIdentity: String? = nil,
        lookupIdentity: String? = nil,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.references = references
        self.prefersPrimaryReference = prefersPrimaryReference
        self.prefersLandscape = prefersLandscape
        self.maxAspectRatio = maxAspectRatio
        self.variant = variant
        self.previewVariant = previewVariant
        self.asyncFallbackURL = asyncFallbackURL
        self.artworkPolicy = artworkPolicy
        self.onResolveReference = onResolveReference
        self.pinIdentity = pinIdentity
        self.sharedResolutionIdentity = sharedResolutionIdentity
        self.lookupIdentity = lookupIdentity
        self.content = content
        self.placeholder = placeholder
    }

    public var body: some View {
        #if canImport(UIKit)
        ArtworkPolicyReader(policy: artworkPolicy) { policy, sourceReady in
            if sourceReady {
                FilteredArtworkImage(
                    references: references,
                    prefersPrimaryReference: prefersPrimaryReference,
                    prefersLandscape: prefersLandscape,
                    maxAspectRatio: maxAspectRatio,
                    variant: variant,
                    previewVariant: previewVariant,
                    asyncFallbackURL: asyncFallbackURL,
                    prefersOnlineArtwork: policy.prefersOnlineArtwork,
                    providerPolicyIdentity: policy.identity,
                    onResolveReference: onResolveReference,
                    pinIdentity: pinIdentity,
                    sharedResolutionIdentity: sharedResolutionIdentity,
                    lookupIdentity: lookupIdentity,
                    showsPlaceholderWhileLoading: showsPlaceholderWhileLoading,
                    revealsColdPoster: revealsColdPoster,
                    content: .image(content),
                    placeholder: placeholder
                )
                .id(displayIdentity(policy))
            } else {
                placeholder()
            }
        }
        #else
        SequentialAsyncImage(
            urls: references.compactMap {
                if case let .remote(url) = $0 { return url }
                return nil
            },
            showsPlaceholderWhileLoading: showsPlaceholderWhileLoading,
            content: content,
            placeholder: placeholder
        )
        #endif
    }

    /// Keeps identifying placeholders visible while artwork resolves, without
    /// changing resolver identity or the behavior of other artwork surfaces.
    public func showingPlaceholderWhileLoading(_ isVisible: Bool) -> Self {
        var copy = self
        copy.showsPlaceholderWhileLoading = isVisible
        return copy
    }

    func revealingVisiblePoster() -> Self {
        var copy = self
        copy.revealsColdPoster = true
        return copy
    }

    #if canImport(UIKit)
    /// Reports the bitmap actually painted, including cached seeds and upgrades.
    public func reportingHeroArtwork(id: String?) -> some View {
        ArtworkPolicyReader(policy: artworkPolicy) { policy, sourceReady in
            if sourceReady {
                FilteredArtworkImage(
                    references: references,
                    prefersPrimaryReference: prefersPrimaryReference,
                    prefersLandscape: prefersLandscape,
                    maxAspectRatio: maxAspectRatio,
                    variant: variant,
                    previewVariant: previewVariant,
                    asyncFallbackURL: asyncFallbackURL,
                    prefersOnlineArtwork: policy.prefersOnlineArtwork,
                    providerPolicyIdentity: policy.identity,
                    onResolveReference: onResolveReference,
                    pinIdentity: pinIdentity,
                    sharedResolutionIdentity: sharedResolutionIdentity,
                    lookupIdentity: lookupIdentity,
                    reportedHeroID: id,
                    showsPlaceholderWhileLoading: showsPlaceholderWhileLoading,
                    content: .image(content),
                    placeholder: placeholder
                )
                .id(displayIdentity(policy))
            } else {
                placeholder()
            }
        }
    }

    /// Supplies the resolver's initial cached bitmap directly to native artwork,
    /// retaining one content identity while an uncached image arrives. The key
    /// identifies the displayed resolution, including its source/policy boundary.
    /// Without a bitmap, a nil key means pending; a key means this request finished without art.
    public func resolvedBitmap<ResolvedContent: View>(
        reportingHeroArtwork id: String? = nil,
        replay: ArtworkBitmapReplay? = nil,
        @ViewBuilder content: @escaping (UIImage?, String?) -> ResolvedContent
    ) -> some View {
        ArtworkPolicyReader(policy: artworkPolicy) { policy, sourceReady in
            let identity = displayIdentity(policy)
            let previous = replay?.image(for: identity)
            if sourceReady {
                FilteredArtworkImage(
                    references: references,
                    prefersPrimaryReference: prefersPrimaryReference,
                    prefersLandscape: prefersLandscape,
                    maxAspectRatio: maxAspectRatio,
                    variant: variant,
                    previewVariant: previewVariant,
                    asyncFallbackURL: asyncFallbackURL,
                    prefersOnlineArtwork: policy.prefersOnlineArtwork,
                    providerPolicyIdentity: policy.identity,
                    onResolveReference: onResolveReference,
                    pinIdentity: pinIdentity,
                    sharedResolutionIdentity: sharedResolutionIdentity,
                    lookupIdentity: lookupIdentity,
                    reportedHeroID: id,
                    showsPlaceholderWhileLoading: showsPlaceholderWhileLoading,
                    content: .bitmap { image, key in
                        content(image ?? previous, key)
                            .onChange(of: image.map(ObjectIdentifier.init), initial: true) { _, _ in
                                if let image { replay?.remember(image, for: identity) }
                            }
                    },
                    placeholder: { EmptyView() }
                )
                .id(replay.map(ObjectIdentifier.init))
            } else {
                content(previous, nil)
            }
        }
    }

    private func displayIdentity(_ policy: ArtworkPresentationPolicy) -> ArtworkDisplayIdentity {
        ArtworkDisplayIdentity(
            subject: pinIdentity, policy: policy.identity, references: references,
            variant: variant, maxAspectRatio: maxAspectRatio,
            prefersPrimaryReference: prefersPrimaryReference, prefersLandscape: prefersLandscape
        )
    }
    #endif
}

/// The layout every card wants for its artwork: resized to **fill** its slot,
/// cropping whatever overflows.
///
/// A named type rather than an inline closure because it is the default
/// `Content` of ``FallbackAsyncImage``, and a generic parameter can only be
/// defaulted by constraining it to something nameable.
public struct ArtworkFillImage: View {
    private let image: Image

    public init(_ image: Image) {
        self.image = image
    }

    public var body: some View {
        image
            .resizable()
            .aspectRatio(contentMode: .fill)
    }
}

extension FallbackAsyncImage where Content == ArtworkFillImage {
    public init(
        urls: [URL],
        prefersPrimaryReference: Bool = false,
        maxAspectRatio: CGFloat? = nil,
        variant: ArtworkImageVariant = .original,
        previewVariant: ArtworkImageVariant? = nil,
        artworkPolicy: ArtworkPresentationPolicy? = nil,
        asyncFallbackURL: (@Sendable () async -> URL?)? = nil,
        pinIdentity: String? = nil,
        sharedResolutionIdentity: String? = nil,
        lookupIdentity: String? = nil,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.init(
            references: urls.map(ArtworkReference.remote),
            prefersPrimaryReference: prefersPrimaryReference,
            maxAspectRatio: maxAspectRatio,
            variant: variant,
            previewVariant: previewVariant,
            artworkPolicy: artworkPolicy,
            asyncFallbackURL: asyncFallbackURL,
            onResolveReference: nil,
            pinIdentity: pinIdentity,
            sharedResolutionIdentity: sharedResolutionIdentity,
            lookupIdentity: lookupIdentity,
            content: ArtworkFillImage.init,
            placeholder: placeholder
        )
    }

    public init(
        references: [ArtworkReference],
        prefersPrimaryReference: Bool = false,
        maxAspectRatio: CGFloat? = nil,
        variant: ArtworkImageVariant = .original,
        previewVariant: ArtworkImageVariant? = nil,
        artworkPolicy: ArtworkPresentationPolicy? = nil,
        asyncFallbackURL: (@Sendable () async -> URL?)? = nil,
        pinIdentity: String? = nil,
        sharedResolutionIdentity: String? = nil,
        lookupIdentity: String? = nil,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.init(
            references: references,
            prefersPrimaryReference: prefersPrimaryReference,
            maxAspectRatio: maxAspectRatio,
            variant: variant,
            previewVariant: previewVariant,
            artworkPolicy: artworkPolicy,
            asyncFallbackURL: asyncFallbackURL,
            onResolveReference: nil,
            pinIdentity: pinIdentity,
            sharedResolutionIdentity: sharedResolutionIdentity,
            lookupIdentity: lookupIdentity,
            content: ArtworkFillImage.init,
            placeholder: placeholder
        )
    }
}

/// AsyncImage-based ordered fallback with no aspect filtering. Used wherever no
/// aspect guard is required (e.g. landscape/backdrop art).
private struct SequentialAsyncImage<Content: View, Placeholder: View>: View {
    let urls: [URL]
    let showsPlaceholderWhileLoading: Bool
    let content: (Image) -> Content
    let placeholder: () -> Placeholder

    @State private var index = 0
    @Environment(\.themePalette) private var palette

    var body: some View {
        if index < urls.count {
            AsyncImage(url: urls[index]) { phase in
                switch phase {
                case let .success(image):
                    content(image)
                case .empty:
                    if showsPlaceholderWhileLoading {
                        placeholder()
                    } else {
                        palette.fill
                    }
                case .failure:
                    Color.clear.onAppear(perform: advance)
                @unknown default:
                    Color.clear.onAppear(perform: advance)
                }
            }
            .id(index)
        } else {
            placeholder()
        }
    }

    private func advance() {
        if index < urls.count { index += 1 }
    }
}

#if canImport(UIKit)
/// Identity of one artwork-resolution session.
///
/// The URL candidates alone are not enough. A card with no direct candidates can
/// still resolve through `asyncFallbackURL`, and that closure is title-specific:
/// "DOTA: Dragon's Blood" and "A Series of Unfortunate Events" both start with an
/// empty `references` array, but they are absolutely not the same request.
///
/// Before `pinIdentity` entered this key, every posterless card shared:
///
/// ```
/// posterCard
/// <max aspect ratio>
/// <no references>
/// ```
///
/// The first fallback to finish was memoized under that key, then synchronously
/// seeded into every other posterless card. In the Plex Watchlist that happened
/// to be "A Series of Unfortunate Events", so dozens of unrelated titles wore its
/// poster. The provider, alias and presentation layers all had distinct identities
/// and correct URLs; the collision existed only here, at the final image state.
enum ArtworkResolveKey {
    static func make(
        references: [ArtworkReference],
        variant: ArtworkImageVariant,
        maxAspectRatio: CGFloat?,
        pinIdentity: String?,
        providerPolicyIdentity: String = "default",
        prefersPrimaryReference: Bool = false,
        prefersLandscape: Bool = false,
        lookupIdentity: String? = nil
    ) -> String {
        (
            [
                variant.rawValue,
                maxAspectRatio.map { "\($0)" } ?? "nil",
                pinIdentity.map { "pin:\($0)" } ?? "pin:nil",
                "policy:\(providerPolicyIdentity)"
            ]
            + (prefersPrimaryReference ? ["primary-reference-first"] : [])
            + (prefersLandscape ? ["landscape-first"] : [])
            + (lookupIdentity.map { ["lookup:\($0)"] } ?? [])
            + references.map(\.privacySafeIdentity)
        )
        .joined(separator: "\n")
    }
}

/// Loads candidates in order, decoding each to inspect its true pixel aspect
/// ratio, and shows the first one that is poster-shaped enough (≤ `maxAspectRatio`).
/// Anything wider is skipped. Falls back to the placeholder when none qualify.
///
/// Decoded results live in `ArtworkImageCache`, so a card scrolled back into view
/// (or one whose art was prefetched ahead of scroll) seeds its image
/// synchronously and renders with no gray placeholder frame.
/// The image last adopted for a given reference set, held for synchronous reuse.
///
/// SwiftUI re-creates a view — with fresh `@State` — whenever its identity churns,
/// and each rebuild re-seeds from the decoded cache. That seed deliberately only
/// accepts the PRIMARY candidate, so a view whose primary is not resident seeds
/// blank and paints its placeholder. Once per rebuild is a flash; during a
/// continuous gesture, which rebuilds every frame, it is a strobe.
///
/// Keyed by the same identity `taskKey` uses, so what comes back is the image
/// already resolved for exactly these references — a repaint of what was on
/// screen, never a lesser candidate, so it cannot cause the fallback-then-swap
/// this seed's `stopAtPrimary` rule exists to prevent.
///
/// Main-actor isolated, so it needs no lock and can be read from `init`.
@MainActor
enum ArtworkSeedMemo {
    private struct Entry {
        let image: UIImage
        let reference: ArtworkReference?
        var cost: Int { image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0 }
    }
    private static var entries: [String: Entry] = [:]
    private static var order: [String] = []
    /// Bound both count and decoded pixels: preparing unseen episodes must not
    /// pin an entire catalog outside the ordinary image cache's memory budget.
    private static let capacity = 120
    static let maximumCostBytes = 96 * 1024 * 1024
    private(set) static var residentCostBytes = 0

    static func value(for key: String) -> UIImage? { entries[key]?.image }

    static func prepared(for key: String, variant: ArtworkImageVariant) -> FirstPaintArtwork? {
        guard let entry = entries[key], let reference = entry.reference else { return nil }
        return FirstPaintArtwork(image: entry.image, reference: reference, variant: variant)
    }

    static func store(_ artwork: FirstPaintArtwork, for key: String) {
        store(artwork.image, reference: artwork.reference, for: key)
    }

    static func store(_ image: UIImage, reference: ArtworkReference? = nil, for key: String) {
        let entry = Entry(image: image, reference: reference)
        guard entry.cost <= maximumCostBytes else { return }
        residentCostBytes -= entries[key]?.cost ?? 0
        if entries[key] == nil {
            order.append(key)
        }
        entries[key] = entry
        residentCostBytes += entry.cost
        while order.count > capacity || residentCostBytes > maximumCostBytes {
            let oldest = order.removeFirst()
            residentCostBytes -= entries.removeValue(forKey: oldest)?.cost ?? 0
        }
    }

    static func removeAll() {
        entries.removeAll()
        order.removeAll()
        residentCostBytes = 0
    }
}

/// Remembers what a destination actually displayed, not what a card prefetched.
/// The decoded cache owns the pixels; a replay entry cannot extend their lifetime.
@MainActor
public final class ArtworkBitmapReplay {
    private struct Entry { weak var image: UIImage? }
    private var entries: [ArtworkDisplayIdentity: Entry] = [:]
    private var order: [ArtworkDisplayIdentity] = []

    public init() {}

    /// Restore the detail preview under the same identity the source gate reads.
    /// A visible page that finishes first always keeps its own selection.
    public func preparePreview(
        pinIdentity: String, references: [ArtworkReference], policy: ArtworkPresentationPolicy,
        prefersLandscape: Bool, maxAspectRatio: CGFloat, asyncFallbackURL: @escaping @Sendable () async -> URL?
    ) async {
        let identity = ArtworkDisplayIdentity(
            subject: pinIdentity, policy: policy.identity, references: references,
            variant: .heroBackdrop, maxAspectRatio: maxAspectRatio, prefersLandscape: prefersLandscape
        )
        guard image(for: identity) == nil,
              let preview = await ArtworkFirstPaintResolver.resolve(
                references: references, variant: .heroPreview, maxAspectRatio: maxAspectRatio,
                prefersLandscape: prefersLandscape, asyncOnlineURL: asyncFallbackURL,
                prefersOnlineArtwork: policy.prefersOnlineArtwork, background: true
              ), !Task.isCancelled, !prefersLandscape || preview.isLandscape,
              image(for: identity) == nil else { return }
        remember(preview.image, for: identity)
    }

    fileprivate func image(for identity: ArtworkDisplayIdentity) -> UIImage? {
        entries[identity]?.image
    }

    fileprivate func remember(_ image: UIImage, for identity: ArtworkDisplayIdentity) {
        if entries[identity] == nil {
            if order.count == 120 { entries.removeValue(forKey: order.removeFirst()) }
            order.append(identity)
        }
        entries[identity] = Entry(image: image)
    }
}

private enum ResolvedArtworkContent<Content: View> {
    case image((Image) -> Content)
    case bitmap((UIImage?, String?) -> Content)
}

private struct FilteredArtworkImage<Content: View, Placeholder: View>: View {
    let references: [ArtworkReference]
    let prefersPrimaryReference: Bool
    let prefersLandscape: Bool
    let maxAspectRatio: CGFloat?
    let variant: ArtworkImageVariant
    /// A cheaper variant to show FIRST while `variant` is still decoding.
    ///
    /// A detail hero asks for a 2000px backdrop; nothing has warmed it, because
    /// the row that was just scrolled warms each card's own poster at a different
    /// size entirely. So the page opened onto a scrim and waited on a cold fetch
    /// plus a full-size decode. Loading a 768px pass first puts a real image up
    /// roughly seven times sooner (by pixel count) and the full one replaces it in
    /// place — the same progressive ladder Home's hero already uses, which is why
    /// that one feels instant.
    ///
    /// `nil` keeps the single-pass behaviour every card uses: a poster is already
    /// small, and a second decode there would cost more than it saves.
    let previewVariant: ArtworkImageVariant?
    let asyncFallbackURL: (@Sendable () async -> URL?)?
    let prefersOnlineArtwork: Bool
    let providerPolicyIdentity: String
    /// Reports which candidate actually won, so a caller can react to WHICH art it
    /// got and not merely that it got some. `nil` when the async fallback supplied
    /// it, which is outside the ordered list.
    let onResolveReference: ((ArtworkReference?) -> Void)?
    /// Identity this view's picture belongs to (a show, a track).
    ///
    /// Compatible enrichment retains the selected asset. A different subject or
    /// policy receives a fresh display identity before its first frame.
    let pinIdentity: String?
    let sharedResolutionIdentity: String?
    let lookupIdentity: String?
    let reportedHeroID: String?
    let showsPlaceholderWhileLoading: Bool
    let content: ResolvedArtworkContent<Content>
    let placeholder: () -> Placeholder

    @State private var image: UIImage?
    @State private var posterAnchor: PendingPosterAnchor.Reference?
    @State private var posterRevealFinished = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(tvOS)
    @Environment(\.artworkResolutionState) private var artworkResolution
    @Environment(\.detailEntranceSession) private var detailEntrance
    #endif
    @State private var resolved: Bool
    /// Whether `image` is the cheap pass, and so still owes a full-quality swap.
    @State private var isPreviewQuality = false
    @Environment(\.themePalette) private var palette
    /// The identity `image` was produced for, so the pin above can tell "new
    /// candidates for the show already on screen" from "a different show".
    @State private var pinnedIdentity: String?
    /// The `.task` id the current `image`/`resolved` state was produced for. Lets
    /// `resolve()` tell "same inputs, keep the result" apart from "the urls
    /// changed (e.g. the player advanced to a new track), re-resolve" — the view
    /// keeps a stable identity in the full-screen player, so its `@State` survives
    /// across track changes and must be refreshed when the artwork url changes.
    @State private var loadedKey: String?
    @State private var displayedReference: ArtworkReference?
    @State private var selectedPrimaryPriority: Bool
    @State private var selectedDisplayIdentity: ArtworkDisplayIdentity
    /// Whether the painted image came from the async fallback lookup rather than
    /// the item's own candidates. A hydrated candidate set supersedes a fallback
    /// poster, but never a painted candidate: library cells keep the artwork the
    /// viewer is already looking at while new candidates settle.
    @State private var paintedFromFallback = false
    @Environment(\.heroArtworkDisplayReporter) private var heroArtworkReporter

    private struct ReportIdentity: Equatable {
        let image: ObjectIdentifier?
        let reference: ArtworkReference?
        let preview: Bool
        let itemID: String?
        let reporter: HeroArtworkDisplayReporter.Identity?
    }

    init(
        references: [ArtworkReference],
        prefersPrimaryReference: Bool = false,
        prefersLandscape: Bool = false,
        maxAspectRatio: CGFloat?,
        variant: ArtworkImageVariant,
        previewVariant: ArtworkImageVariant? = nil,
        asyncFallbackURL: (@Sendable () async -> URL?)?,
        prefersOnlineArtwork: Bool,
        providerPolicyIdentity: String,
        onResolveReference: ((ArtworkReference?) -> Void)? = nil,
        pinIdentity: String? = nil,
        sharedResolutionIdentity: String? = nil,
        lookupIdentity: String? = nil,
        reportedHeroID: String? = nil,
        showsPlaceholderWhileLoading: Bool = false,
        revealsColdPoster: Bool = false,
        content: ResolvedArtworkContent<Content>,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.references = references
        self.prefersPrimaryReference = prefersPrimaryReference
        self.prefersLandscape = prefersLandscape
        self.maxAspectRatio = maxAspectRatio
        self.variant = variant
        self.previewVariant = previewVariant
        self.asyncFallbackURL = asyncFallbackURL
        self.prefersOnlineArtwork = prefersOnlineArtwork
        self.providerPolicyIdentity = providerPolicyIdentity
        self.onResolveReference = onResolveReference
        self.pinIdentity = pinIdentity
        self.sharedResolutionIdentity = sharedResolutionIdentity
        self.lookupIdentity = lookupIdentity
        self.reportedHeroID = reportedHeroID
        self.showsPlaceholderWhileLoading = showsPlaceholderWhileLoading
        self.content = content
        self.placeholder = placeholder
        _selectedPrimaryPriority = State(initialValue: prefersPrimaryReference)
        _selectedDisplayIdentity = State(initialValue: ArtworkDisplayIdentity(
            subject: pinIdentity, policy: providerPolicyIdentity, references: references,
            variant: variant, maxAspectRatio: maxAspectRatio,
            prefersPrimaryReference: prefersPrimaryReference, prefersLandscape: prefersLandscape
        ))
        // Seed synchronously from the decoded-image cache so an already-warmed card
        // renders its art on the very first frame — no async hop, no gray flash.
        //
        // A view whose identity churns is re-created with fresh `@State`, so it
        // re-seeds from scratch every time. When the primary is not decoded that
        // seeds BLANK, and under a continuous gesture that is one blank per frame,
        // which reads as a strobe. `ArtworkSeedMemo` holds the image last adopted
        // for these exact references, so a rebuild repaints precisely what was
        // already on screen: no blank, and no swap either, because it is the same
        // image rather than a lesser candidate.
        let memoKey = ArtworkResolveKey.make(
            references: references,
            variant: variant,
            maxAspectRatio: maxAspectRatio,
            pinIdentity: pinIdentity,
            providerPolicyIdentity: providerPolicyIdentity,
            prefersPrimaryReference: prefersPrimaryReference,
            prefersLandscape: prefersLandscape,
            lookupIdentity: lookupIdentity
        )
        let prepared = ArtworkSeedMemo.prepared(for: memoKey, variant: variant)
        let preparedPreview = previewVariant.flatMap { preview in
            ArtworkSeedMemo.prepared(
                for: ArtworkResolveKey.make(
                    references: references, variant: preview, maxAspectRatio: maxAspectRatio,
                    pinIdentity: pinIdentity, providerPolicyIdentity: providerPolicyIdentity,
                    prefersPrimaryReference: prefersPrimaryReference,
                    prefersLandscape: prefersLandscape,
                    lookupIdentity: lookupIdentity
                ),
                variant: preview
            )
        }
        let seeded = prefersOnlineArtwork && asyncFallbackURL != nil && !prefersPrimaryReference
            ? nil
            : Self.cachedUsableImage(
                references: references,
                maxAspectRatio: maxAspectRatio,
                variant: variant,
                prefersLandscape: prefersLandscape,
                stopAtPrimary: true
            ) ?? ArtworkSeedMemo.value(for: memoKey).map { (image: $0, index: references.startIndex) }
        let previewReferences: [ArtworkReference]
        if let first = references.first, case .remote = first {
            previewReferences = [first]
        } else {
            previewReferences = []
        }
        let maySeedPreview = prefersPrimaryReference || !prefersOnlineArtwork || asyncFallbackURL == nil
        let seededPreview = seeded == nil && maySeedPreview ? previewVariant.flatMap {
            Self.cachedUsableImage(
                references: previewReferences,
                maxAspectRatio: maxAspectRatio,
                variant: $0,
                prefersLandscape: prefersLandscape
            )
        } : nil
        let firstImage = prepared?.image ?? seeded?.image ?? preparedPreview?.image ?? seededPreview?.image
        _image = State(initialValue: firstImage)
        _posterAnchor = State(initialValue: revealsColdPoster && firstImage == nil ? .init() : nil)
        _resolved = State(initialValue: prepared != nil || seeded != nil || preparedPreview != nil || seededPreview != nil)
        _isPreviewQuality = State(initialValue: prepared == nil && seeded == nil
            && (preparedPreview != nil || seededPreview != nil))
        _loadedKey = State(initialValue: prepared != nil || seeded?.index == references.startIndex
            || preparedPreview != nil || seededPreview != nil ? memoKey : nil)
        _pinnedIdentity = State(initialValue: prepared != nil || seeded != nil
            || preparedPreview != nil || seededPreview != nil ? pinIdentity : nil)
        _displayedReference = State(
            initialValue: prepared?.reference ?? seeded.flatMap {
                references.indices.contains($0.index) ? references[$0.index] : nil
            } ?? preparedPreview?.reference ?? seededPreview.flatMap {
                references.indices.contains($0.index) ? references[$0.index] : nil
            }
        )
    }

    private var taskKey: String {
        ArtworkResolveKey.make(
            references: references,
            variant: variant,
            maxAspectRatio: maxAspectRatio,
            pinIdentity: pinIdentity,
            providerPolicyIdentity: providerPolicyIdentity,
            prefersPrimaryReference: prefersPrimaryReference,
            prefersLandscape: prefersLandscape,
            lookupIdentity: lookupIdentity
        )
    }

    private var displayIdentity: ArtworkDisplayIdentity {
        ArtworkDisplayIdentity(
            subject: pinIdentity, policy: providerPolicyIdentity, references: references,
            variant: variant, maxAspectRatio: maxAspectRatio,
            prefersPrimaryReference: prefersPrimaryReference, prefersLandscape: prefersLandscape
        )
    }

    var body: some View {
        Group {
            switch content {
            case .bitmap(let render):
                let current = selectedDisplayIdentity == displayIdentity
                render(current ? image : nil, current && (image != nil || artworkUnavailable) ? loadedKey : nil)
            case .image(let render):
                if let posterAnchor {
                    let shouldFade = !reduceMotion && image != nil && posterAnchor.view.map {
                        PosterArtworkReveal.isVisible($0, withinScrollViewports: true)
                    } == true
                    ZStack {
                        if image == nil || !posterRevealFinished {
                            pendingArtwork
                                .accessibilityHidden(image != nil)
                                .background { if !resolved { PendingPosterAnchor(reference: posterAnchor) } }
                                .transition(.identity)
                        }
                        if let image {
                            render(Image(uiImage: image))
                                .transition(.asymmetric(insertion: .opacity, removal: .identity))
                        }
                    }
                    .transaction(value: image != nil) { transaction in
                        transaction.animation = shouldFade ? .easeInOut(duration: PosterArtworkReveal.duration) : nil
                        guard image != nil else { return }
                        transaction.addAnimationCompletion(criteria: .removed) { posterRevealFinished = true }
                    }
                } else if let image {
                    render(Image(uiImage: image))
                } else {
                    pendingArtwork
                }
            }
        }
        #if os(tvOS)
        .onChange(of: image, initial: true) { _, value in
            guard case .image = content else { return }
            artworkResolution?.image = value
        }
        .onChange(of: resolved, initial: true) { _, value in
            guard case .image = content else { return }
            artworkResolution?.isResolved = value
        }
        #endif
        .onChange(of: ReportIdentity(
            image: image.map(ObjectIdentifier.init), reference: displayedReference,
            preview: isPreviewQuality, itemID: reportedHeroID, reporter: heroArtworkReporter?.identity
        ), initial: true) { _, _ in
            guard let reportedHeroID else { return }
            let artwork = image.flatMap { image in
                displayedReference.map {
                    FirstPaintArtwork(image: image, reference: $0, variant: isPreviewQuality ? previewVariant ?? variant : variant)
                }
            }
            heroArtworkReporter?.publish(artwork, itemID: reportedHeroID)
            if let artwork {
                ArtworkPaletteDiagnostics.displayed(
                    artwork.image, reference: artwork.reference, id: reportedHeroID,
                    event: "swiftui-\(artwork.variant)"
                )
            }
        }
        .task(id: taskKey) {
            await resolve()
        }
    }

    @ViewBuilder private var pendingArtwork: some View {
        if showsPlaceholderWhileLoading || artworkUnavailable {
            placeholder()
        } else {
            palette.fill
        }
    }

    private var artworkUnavailable: Bool { image == nil && resolved && loadedKey == taskKey }

    private func resolve() async {
        guard !Task.isCancelled else { return }
        if selectedDisplayIdentity != displayIdentity {
            image = nil
            resolved = false
            isPreviewQuality = false
            loadedKey = nil
            pinnedIdentity = nil
            displayedReference = nil
            paintedFromFallback = false
            selectedDisplayIdentity = displayIdentity
        }
        let key = taskKey
        let hasSamePriority = selectedPrimaryPriority == prefersPrimaryReference
        selectedPrimaryPriority = prefersPrimaryReference
        // Same inputs we already resolved for — keep the current result rather
        // than wiping it back to gray and re-resolving.
        if loadedKey == key, image != nil, !isPreviewQuality {
            onResolveReference?(displayedReference)
            return
        }
        // Retain the pinned asset only for the inputs it was resolved for. A new
        // candidate set (detail hydration replacing a poster fallback) must run
        // the selection below, or the poster pins forever.
        let isSameSubject = pinIdentity != nil && pinnedIdentity == pinIdentity && hasSamePriority
        // Keep a painted candidate while it is still one of the candidates (a
        // late arrival must not replace it), but re-resolve when it is no longer
        // offered or when it was only the async fallback standing in for the
        // page's own artwork.
        if isSameSubject, image != nil, !isPreviewQuality, !paintedFromFallback,
           let displayedReference, references.contains(displayedReference) {
            onResolveReference?(displayedReference)
            return
        }
        if loadedKey == key, isSameSubject, image != nil, isPreviewQuality, let displayedReference {
            onResolveReference?(displayedReference)
            let loaded = await ArtworkImageCache.shared.image(for: displayedReference, variant: variant)
            guard !Task.isCancelled else { return }
            if let loaded, Self.usableSize(loaded, maxAspectRatio: maxAspectRatio) != nil {
                image = loaded
                isPreviewQuality = false
                ArtworkSeedMemo.store(loaded, reference: displayedReference, for: key)
            }
            return
        }
        if let prepared = ArtworkSeedMemo.prepared(for: key, variant: variant) {
            image = prepared.image
            resolved = true
            isPreviewQuality = false
            loadedKey = key
            pinnedIdentity = pinIdentity
            paintedFromFallback = false
            displayedReference = prepared.reference
            onResolveReference?(prepared.reference)
            return
        }
        // No selection has painted for this display identity. Cache hits remain
        // subordinate to the configured source order.
        let seeded = prefersOnlineArtwork && asyncFallbackURL != nil && !prefersPrimaryReference
            ? nil
            : Self.cachedUsableImage(
                references: references,
                maxAspectRatio: maxAspectRatio,
                variant: variant,
                prefersLandscape: prefersLandscape,
                stopAtPrimary: true
            )
        if let seeded {
            image = seeded.image
            resolved = true
            isPreviewQuality = false
            pinnedIdentity = pinIdentity
            paintedFromFallback = false
            displayedReference = references.indices.contains(seeded.index)
                ? references[seeded.index]
                : nil
            onResolveReference?(references.indices.contains(seeded.index) ? references[seeded.index] : nil)
            if seeded.index == references.startIndex {
                loadedKey = key
                return
            }
        }
        if seeded == nil, !isPreviewQuality, !isSameSubject {
            // This is the visible flash: whatever was painted is dropped and the
            // layer goes flat until a reload lands. Trace the clear itself — the
            // key that changed is what identifies the churn causing it. Only fires
            // on an actual blanking, so it cannot flood.
            HeroArtDiagnostics.emit(
                "image CLEAR variant=\(variant) had=\(image != nil) "
                + "pin=\(pinIdentity ?? "nil") pinned=\(pinnedIdentity ?? "nil") "
                + "wasKey=\(loadedKey ?? "nil") "
                + "newKey=\(key)"
            )
            image = nil
            resolved = false
        }
        #if os(tvOS)
        if image == nil, variant == .heroBackdrop,
           let task = detailEntrance?.backdropTask(matching: key),
           let firstPaint = await task.value {
            await adoptFirstPaint(firstPaint, for: key)
            return
        }
        #endif
        guard !Task.isCancelled else { return }
        if prefersLandscape {
            for attempt in 0..<ArtworkResolveRetry.maxAttempts {
                if let firstPaint = await ArtworkFirstPaintResolver.resolve(
                    references: references,
                    prefersPrimaryReference: prefersPrimaryReference,
                    variant: image == nil ? previewVariant ?? variant : variant,
                    maxAspectRatio: maxAspectRatio,
                    prefersLandscape: true,
                    asyncOnlineURL: asyncFallbackURL,
                    prefersOnlineArtwork: prefersOnlineArtwork,
                    sharedKey: sharedResolutionIdentity.map { "\($0)|\(key)" }
                ) {
                    await adoptFirstPaint(firstPaint, for: key)
                    return
                }
                guard !Task.isCancelled else { return }
                if attempt < ArtworkResolveRetry.maxAttempts - 1 {
                    try? await Task.sleep(nanoseconds: ArtworkResolveRetry.delayNanoseconds)
                }
            }
            guard !Task.isCancelled else { return }
            resolved = true
            loadedKey = key
            return
        }
        if prefersOnlineArtwork, asyncFallbackURL != nil {
            let firstVariant = image == nil ? previewVariant ?? variant : variant
            if let firstPaint = await ArtworkFirstPaintResolver.resolve(
                references: references,
                prefersPrimaryReference: prefersPrimaryReference,
                variant: firstVariant,
                maxAspectRatio: maxAspectRatio,
                asyncOnlineURL: asyncFallbackURL,
                prefersOnlineArtwork: true,
                sharedKey: sharedResolutionIdentity.map { "\($0)|\(key)" }
            ) {
                await adoptFirstPaint(firstPaint, for: key)
                return
            }
        }
        guard !Task.isCancelled else { return }
        // Progressive first pass. Deliberately before the full loop below, and
        // deliberately only when there is nothing on screen: an image already up is
        // never replaced by a cheaper one, so this can only ever fill a gap.
        if image == nil, let previewVariant,
           let first = references.first,
           case .remote = first,
           let loaded = await ArtworkImageCache.shared.image(
               for: first,
               variant: previewVariant
           ),
           Self.usableSize(loaded, maxAspectRatio: maxAspectRatio) != nil {
            guard !Task.isCancelled else { return }
            image = loaded
            resolved = true
            isPreviewQuality = true
            loadedKey = key
            pinnedIdentity = pinIdentity
            paintedFromFallback = false
            displayedReference = first
            rememberPreview(loaded, reference: first)
        }
        // Attempt the network passes more than once. A `nil` from the cache means
        // only "no image came back" — it does NOT distinguish "this title has no
        // artwork" from a transient miss (the load was cancelled while the list
        // settled, the account's artwork was momentarily not admitted during a
        // credential purge, or the request simply failed). Recording a transient
        // miss as final is what left visible cards blank until they were scrolled
        // off and back, which recycled the cell and retried by accident.
        for attempt in 0..<ArtworkResolveRetry.maxAttempts {
            // 1) Try provider candidates in order, skipping any that are too wide.
            for reference in references {
                guard !Task.isCancelled else { return }
                guard let loaded = await ArtworkImageCache.shared.image(for: reference, variant: variant) else { continue }
                guard !Task.isCancelled else { return }
                guard Self.usableSize(loaded, maxAspectRatio: maxAspectRatio) != nil else { continue }
                image = loaded
                resolved = true
                isPreviewQuality = false
                loadedKey = key
                ArtworkSeedMemo.store(loaded, reference: reference, for: key)
                pinnedIdentity = pinIdentity
                paintedFromFallback = false
                displayedReference = reference
                onResolveReference?(reference)
                return
            }
            // 2) Nothing usable from the provider — try the async fallback (TMDb).
            if let asyncFallbackURL,
               let url = await asyncFallbackURL() {
                guard !Task.isCancelled else { return }
                // Posterless cards have no direct `references`, so the progressive
                // pass above has nothing to inspect. Once the fallback URL itself
                // is known, give it the same cheap first frame as an ordinary
                // poster instead of waiting blank for the full 960px decode.
                if image == nil, let previewVariant,
                   let preview = await ArtworkImageCache.shared.image(
                       for: url,
                       variant: previewVariant
                   ) {
                    guard !Task.isCancelled else { return }
                    image = preview
                    resolved = true
                    isPreviewQuality = true
                    loadedKey = key
                    pinnedIdentity = pinIdentity
                    paintedFromFallback = true
                    displayedReference = .remote(url)
                    rememberPreview(preview, reference: .remote(url))
                }
                if let loaded = await ArtworkImageCache.shared.image(
                    for: url,
                    variant: variant
                ) {
                    guard !Task.isCancelled else { return }
                    image = loaded
                    resolved = true
                    isPreviewQuality = false
                    loadedKey = key
                    ArtworkSeedMemo.store(loaded, reference: .remote(url), for: key)
                    pinnedIdentity = pinIdentity
                    paintedFromFallback = true
                    displayedReference = .remote(url)
                    onResolveReference?(.remote(url))
                    return
                }
            }
            // Cancelled (the cell scrolled away, or the inputs changed): leave
            // `loadedKey` unset so the next run re-resolves from scratch instead
            // of inheriting this incomplete attempt as a final answer.
            if Task.isCancelled { return }
            if attempt < ArtworkResolveRetry.maxAttempts - 1 {
                try? await Task.sleep(nanoseconds: ArtworkResolveRetry.delayNanoseconds)
                if Task.isCancelled { return }
            }
        }
        // Genuinely nothing to show after retrying: record it so we stop asking.
        resolved = true
        loadedKey = key
    }

    private func adoptFirstPaint(_ firstPaint: FirstPaintArtwork, for key: String) async {
        guard !Task.isCancelled else { return }
        image = firstPaint.image
        resolved = true
        isPreviewQuality = firstPaint.variant != variant
        loadedKey = key
        pinnedIdentity = pinIdentity
        paintedFromFallback = !references.contains(firstPaint.reference)
        displayedReference = firstPaint.reference
        if isPreviewQuality {
            rememberPreview(firstPaint.image, reference: firstPaint.reference)
        }
        onResolveReference?(firstPaint.reference)
        if isPreviewQuality,
           let loaded = await ArtworkImageCache.shared.image(for: firstPaint.reference, variant: variant),
           Self.usableSize(loaded, maxAspectRatio: maxAspectRatio) != nil {
            guard !Task.isCancelled else { return }
            image = loaded
            isPreviewQuality = false
        }
        guard !Task.isCancelled else { return }
        if !isPreviewQuality, let image {
            ArtworkSeedMemo.store(image, reference: firstPaint.reference, for: key)
        }
        loadedKey = key
    }



    private func rememberPreview(_ image: UIImage, reference: ArtworkReference) {
        guard let previewVariant else { return }
        // A carousel can replace this view before its full-size await finishes.
        // Retain the painted preview under its own quality key for that first frame.
        let key = ArtworkResolveKey.make(
            references: references, variant: previewVariant, maxAspectRatio: maxAspectRatio,
            pinIdentity: pinIdentity, providerPolicyIdentity: providerPolicyIdentity,
            prefersPrimaryReference: prefersPrimaryReference, prefersLandscape: prefersLandscape
        )
        ArtworkSeedMemo.store(image, reference: reference, for: key)
    }

    /// Stable key for a given set of inputs, used both as the `.task` id and to
    /// remember which inputs the current `image` was resolved for.
    /// First already-decoded candidate (in priority order) that is acceptable for
    /// this context, read synchronously from `ArtworkImageCache`.
    /// The best already-decoded image for these references.
    ///
    /// `stopAtPrimary` restricts the scan to the FIRST candidate, which is what
    /// synchronous seeding wants. Seeding used to scan the whole list and take
    /// whichever image happened to be resident, so a card whose primary poster
    /// wasn't cached yet — but whose local fallback art was — painted the fallback
    /// and then visibly swapped to the real poster a moment later. Measured while
    /// scrolling an NFS library: 742 cards in one pass, every one of them seeding
    /// from candidate 1 of 2.
    ///
    /// A lower-priority image is a reasonable thing to show on a BLANK card, and
    /// still is — the resolve loop below reaches it. It is not a reasonable thing
    /// to show when the right image is one decode away, because the viewer sees
    /// the correction rather than the answer.
    private static func cachedUsableImage(
        references: [ArtworkReference],
        maxAspectRatio: CGFloat?,
        variant: ArtworkImageVariant,
        prefersLandscape: Bool = false,
        stopAtPrimary: Bool = false
    ) -> (image: UIImage, index: Int)? {
        for (index, reference) in references.enumerated() {
            if stopAtPrimary, index > references.startIndex { return nil }
            guard let cached = ArtworkImageCache.shared.cachedImage(for: reference, variant: variant) else {
                if stopAtPrimary { return nil }
                continue
            }
            if usableSize(cached, maxAspectRatio: maxAspectRatio) != nil,
               !prefersLandscape || cached.size.width > cached.size.height {
                return (cached, index)
            }
            if stopAtPrimary { return nil }
        }
        return nil
    }

    /// Returns the image's size when it is acceptable for this context, or `nil`
    /// when it should be skipped (wider than `maxAspectRatio`).
    private static func usableSize(_ image: UIImage, maxAspectRatio: CGFloat?) -> CGSize? {
        let size = image.size
        guard size.height > 0 else { return nil }
        if let maxAspectRatio, size.width / size.height > maxAspectRatio { return nil }
        return size
    }
}
#endif
#endif

/// Retry budget for ``FallbackAsyncImage``'s network passes. A file-level enum
/// because `FallbackAsyncImage` is generic, and generic types can't hold static
/// stored properties.
private enum ArtworkResolveRetry {
    /// One immediate pass plus two retries. Bounded on purpose: the retries only
    /// cost anything for artwork that is actually missing, and the task is
    /// cancelled the moment the cell leaves the screen.
    static let maxAttempts = 3
    /// Long enough for a warming session / in-flight purge to settle, short
    /// enough that a card fills in without the viewer noticing a second pass.
    static let delayNanoseconds: UInt64 = 400_000_000
}

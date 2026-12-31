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

public struct FallbackAsyncImage<Content: View, Placeholder: View>: View {
    private let originalReferences: [ArtworkReference]
    private var references: [ArtworkReference] { RefreshedArtwork.shared.resolve(originalReferences) }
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
        self.originalReferences = references
        self.prefersPrimaryReference = prefersPrimaryReference
        self.prefersLandscape = prefersLandscape
        self.maxAspectRatio = maxAspectRatio
        self.variant = variant
        self.previewVariant = previewVariant
        self.asyncFallbackURL = asyncFallbackURL
        self.artworkPolicy = artworkPolicy
        self.onResolveReference = onResolveReference.map { callback in
            { request in callback(request.map { RefreshedArtwork.shared.original(for: $0) }) }
        }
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

    /// With no bitmap, a nil key means resolution is pending and a non-nil key means it
    /// finished without artwork.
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
/// Posterless titles share an empty reference list but have different fallback lookups. Include the
/// subject identity or one title's poster can appear on another.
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

@MainActor
enum ArtworkSeedMemo {
    private struct Entry {
        let image: UIImage
        let reference: ArtworkReference?
        var cost: Int { image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0 }
    }
    private static var entries: [String: Entry] = [:]
    private static var order: [String] = []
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

@MainActor
public final class ArtworkBitmapReplay {
    private struct Entry { weak var image: UIImage? }
    private var entries: [ArtworkDisplayIdentity: Entry] = [:]
    private var order: [ArtworkDisplayIdentity] = []

    public init() {}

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
    let previewVariant: ArtworkImageVariant?
    let asyncFallbackURL: (@Sendable () async -> URL?)?
    let prefersOnlineArtwork: Bool
    #if os(tvOS)
    @Environment(\.plozzStagedPosterShelf) private var stagedShelf
    #endif
    private let displayIdentity: ArtworkDisplayIdentity
    private let taskKey: String
    private let previewKey: String?
    let onResolveReference: ((ArtworkReference?) -> Void)?
    let pinIdentity: String?
    let sharedResolutionIdentity: String?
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
    @State private var isPreviewQuality = false
    @Environment(\.themePalette) private var palette
    @State private var pinnedIdentity: String?
    @State private var loadedKey: String?
    @State private var displayedReference: ArtworkReference?
    @State private var selectedPrimaryPriority: Bool
    @State private var selectedDisplayIdentity: ArtworkDisplayIdentity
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
        self.onResolveReference = onResolveReference
        self.pinIdentity = pinIdentity
        self.sharedResolutionIdentity = sharedResolutionIdentity
        self.reportedHeroID = reportedHeroID
        self.showsPlaceholderWhileLoading = showsPlaceholderWhileLoading
        self.content = content
        self.placeholder = placeholder
        _selectedPrimaryPriority = State(initialValue: prefersPrimaryReference)
        displayIdentity = ArtworkDisplayIdentity(
            subject: pinIdentity, policy: providerPolicyIdentity, references: references,
            variant: variant, maxAspectRatio: maxAspectRatio,
            prefersPrimaryReference: prefersPrimaryReference, prefersLandscape: prefersLandscape
        )
        _selectedDisplayIdentity = State(initialValue: displayIdentity)
        func key(for variant: ArtworkImageVariant) -> String {
            ArtworkResolveKey.make(
                references: references, variant: variant, maxAspectRatio: maxAspectRatio,
                pinIdentity: pinIdentity, providerPolicyIdentity: providerPolicyIdentity,
                prefersPrimaryReference: prefersPrimaryReference, prefersLandscape: prefersLandscape,
                lookupIdentity: lookupIdentity
            )
        }
        taskKey = key(for: variant)
        previewKey = previewVariant.map(key(for:))
        let prepared = ArtworkSeedMemo.prepared(for: taskKey, variant: variant)
        let preparedPreview: FirstPaintArtwork?
        if prepared == nil, let previewKey, let previewVariant {
            preparedPreview = ArtworkSeedMemo.prepared(for: previewKey, variant: previewVariant)
        } else {
            preparedPreview = nil
        }
        let seeded = prefersOnlineArtwork && asyncFallbackURL != nil && !prefersPrimaryReference
            ? nil
            : Self.cachedUsableImage(
                references: references,
                maxAspectRatio: maxAspectRatio,
                variant: variant,
                prefersLandscape: prefersLandscape,
                stopAtPrimary: true
            ) ?? ArtworkSeedMemo.value(for: taskKey).map { (image: $0, index: references.startIndex) }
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
            || preparedPreview != nil || seededPreview != nil ? taskKey : nil)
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

    @ViewBuilder
    var body: some View {
        if case .bitmap(let render) = content, reportedHeroID == nil {
            let current = selectedDisplayIdentity == displayIdentity
            render(current ? image : nil, current && (image != nil || artworkUnavailable) ? loadedKey : nil)
                .task(id: taskKey) { await resolve() }
        } else {
            reportingArtwork
        }
    }

    private var reportingArtwork: some View {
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
        #if os(tvOS)
        if image == nil, let stagedShelf {
            do { try await stagedShelf.waitUntilNearby() } catch { return }
        }
        #endif
        let hasSamePriority = selectedPrimaryPriority == prefersPrimaryReference
        selectedPrimaryPriority = prefersPrimaryReference
        if loadedKey == key, image != nil, !isPreviewQuality {
            onResolveReference?(displayedReference)
            return
        }
        let isSameSubject = pinIdentity != nil && pinnedIdentity == pinIdentity && hasSamePriority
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
        for attempt in 0..<ArtworkResolveRetry.maxAttempts {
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
            if let asyncFallbackURL,
               let url = await asyncFallbackURL() {
                guard !Task.isCancelled else { return }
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
            if Task.isCancelled { return }
            if attempt < ArtworkResolveRetry.maxAttempts - 1 {
                try? await Task.sleep(nanoseconds: ArtworkResolveRetry.delayNanoseconds)
                if Task.isCancelled { return }
            }
        }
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
        guard let previewKey else { return }
        ArtworkSeedMemo.store(image, reference: reference, for: previewKey)
    }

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

    private static func usableSize(_ image: UIImage, maxAspectRatio: CGFloat?) -> CGSize? {
        let size = image.size
        guard size.height > 0 else { return nil }
        if let maxAspectRatio, size.width / size.height > maxAspectRatio { return nil }
        return size
    }
}
#endif
#endif

enum ArtworkResolveRetry {
    static let maxAttempts = 3
    static let delayNanoseconds: UInt64 = 400_000_000
}

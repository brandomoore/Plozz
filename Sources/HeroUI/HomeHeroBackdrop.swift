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

public struct HomeHeroBackdrop: View {
    public enum Transition: Sendable {
        case wipe
        case crossfade
    }

    public enum ScrimStyle: Sendable {
        case carousel
        case browse
    }

    let references: [ArtworkReference]
    let asyncFallbackURL: (@Sendable () async -> URL?)?
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    let artworkPlacement: ArtworkPlacement?
    let sharedResolutionIdentity: String?
    let slideID: String
    let forward: Bool
    let width: CGFloat
    let height: CGFloat
    let topOverscan: CGFloat
    let scrimTone: Color
    var recedeLift: CGFloat = 0
    var receded: Bool = false
    var trailerController: HeroTrailerController? = nil
    var showsTrailer: Bool = false
    var ignoresHorizontalSafeArea: Bool = true
    /// The custom rail inset makes the artwork slot wider than the panel. Centering fixed-width
    /// artwork leaves a black strip on the leading edge.
    var alignsArtworkToLeadingEdge: Bool = false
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

    private var meltStart: CGFloat { isLight ? 0.38 : 0.62 }

    private var artworkAlignment: Alignment {
        if scrimStyle == .browse { return .trailing }
        return alignsArtworkToLeadingEdge ? .leading : .center
    }

    public var body: some View {
        dissolvedSurface
            .frame(maxWidth: .infinity, alignment: artworkAlignment)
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

    @ViewBuilder
    private var scrim: some View {
        switch scrimStyle {
        case .carousel: carouselScrim
        case .browse: Self.browseScrim(scrimTone)
        }
    }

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

    private func easedVerticalFade(start: CGFloat) -> LinearGradient {
        HeroArtworkFade.gradient(isLight: false, start: start)
    }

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

    private var recededMeltStart: CGFloat { max(0.1, meltStart - 0.2) }
}

#if canImport(UIKit)
private func browseFrame(for image: UIImage, in slot: CGRect) -> CGRect {
    let scale = min(slot.width / image.size.width, slot.height / image.size.height)
    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    return CGRect(x: slot.maxX - size.width, y: slot.minY, width: size.width, height: size.height)
}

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

    private static let duration: TimeInterval = 1.05
    private static let parallaxBleed: CGFloat = 8
    private static let parallaxIn: CGFloat = 1200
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

    @MainActor
    final class Coordinator {
        weak var container: HeroWipeContainerView?
        private let duration: TimeInterval
        private var reduceMotion = false

        private var displayedID: String?
        private var displayedReference: ArtworkReference?
        private var displayedQuality: ArtworkQuality?
        private var targetID: String?
        private var targetReferences: [ArtworkReference] = []
        private var targetForward = true
        private var transition: HomeHeroBackdrop.Transition = .wipe
        private var loadToken = 0
        private var loadTask: Task<Void, Never>?
        private var artworkReporter: HeroArtworkDisplayReporter?
        private var reportTask: Task<Void, Never>?
        private enum ArtworkQuality: Int {
            case preview
            case full
        }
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
            if slideID == targetID {
                if references != targetReferences {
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

            if !container.hasPages {
                container.setInitialImage(image)
                displayedID = id
                displayedReference = reference
                displayedQuality = quality
                reportDisplayedArtwork()
                ArtworkPaletteDiagnostics.displayed(image, reference: reference, id: id, event: "initial-\(quality)")
                return
            }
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

        private func noArtResolved(for id: String) {
            guard id == targetID else { return }
            container?.clear()
            displayedID = id
            displayedReference = nil
            displayedQuality = nil
            reportDisplayedArtwork()
            HeroArtDiagnostics.emit("palette hero event=no-art item=\(HandoffDiagnostics.correlationID(id))")
        }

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

            let incomingCurve = UICubicTimingParameters(
                controlPoint1: CGPoint(x: 0.16, y: 1.0),
                controlPoint2: CGPoint(x: 0.3, y: 1.0)
            )
            let outgoingCurve = UICubicTimingParameters(
                controlPoint1: CGPoint(x: 0.22, y: 1.0),
                controlPoint2: CGPoint(x: 0.44, y: 1.0)
            )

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

    }
}

/// Rapid paging can start a page's outgoing drift before its reveal finishes. Animate them on
/// separate views so neither interrupts the other.
final class HeroWipeContainerView: UIView {
    struct WipeHandle {
        fileprivate let page: SlidePage
    }

    struct PreparedWipe {
        let incoming: WipeHandle
        let outgoing: WipeHandle?
    }

    private let bleed: CGFloat
    private let parallaxIn: CGFloat
    private let driftFraction: CGFloat

    private var pages: [SlidePage] = []
    private var revealingPages = Set<ObjectIdentifier>()

    var browseTopOverscan: CGFloat? {
        didSet {
            guard browseTopOverscan != oldValue else { return }
            for page in pages { page.browseTopOverscan = browseTopOverscan }
        }
    }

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

    func prepareWipe(incomingImage: UIImage, forward: Bool) -> PreparedWipe {
        if pages.isEmpty {
            setInitialImage(nil)
        }
        let size = effectiveSize
        let outgoing = pages.last
        let incoming = makePage(image: incomingImage)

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

    func animateIncoming(_ handle: WipeHandle) {
        let size = effectiveSize
        handle.page.setWindow(CGRect(origin: .zero, size: size), contentX: 0, size: size)
    }

    func animateOutgoing(_ handle: WipeHandle, forward: Bool) {
        let drift = effectiveSize.width * driftFraction
        handle.page.setOutgoingDrift(forward ? -drift : drift)
    }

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

    func setWindow(_ window: CGRect, contentX: CGFloat, size: CGSize) {
        frame = window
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

#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreNetworking
import MetadataKit
import SharedRendering
#if canImport(UIKit)
import UIKit
#endif

/// Controls when a logo or its text fallback becomes visible.
public enum HeroLogoPresentationPolicy: Sendable, Equatable {
    /// Show the logo whenever it finishes. Best for a detail page that does not
    /// transition between many titles in place.
    case whenReady
    /// Keep the title area empty during resolution; show text only when no usable
    /// logo is available.
    case whenResolved
    /// Paint a ready logo or confirmed text fallback immediately. Fade only a
    /// logo that arrives after the slot is already on screen.
    case detailEntrance
    /// Adopt the logo only if it is ready within the arrival window. A later result
    /// still warms the shared cache, but the current title remains visually stable.
    case onArrival(maximumWait: TimeInterval)

    func shouldAdopt(elapsed: TimeInterval) -> Bool {
        switch self {
        case .whenReady, .whenResolved, .detailEntrance:
            return true
        case .onArrival(let maximumWait):
            return elapsed <= max(0, maximumWait)
        }
    }

    var animatesResolvedLogo: Bool {
        self == .whenReady || self == .whenResolved
    }

    var showsTextWhileLoading: Bool {
        self != .whenResolved && self != .detailEntrance
    }
}

/// Which contrast halo a logo gets.
public enum HeroLogoHaloStyle: Sendable {
    /// A dark shadow at hero strength.
    ///
    /// Never a light one. A white glow behind a dark logo was the old behaviour
    /// here, and it was the most conspicuous thing on the screen whenever it fired
    /// — it reads as an effect stuck on the artwork rather than as the logo
    /// sitting on it. A shadow reads as depth, which is what the logo is actually
    /// doing: sitting in front of a picture.
    ///
    /// Drawn only when the artwork behind has been sampled and found too close in
    /// tone to the ink (see ``HeroLogoAnalysis``); a surface that never samples
    /// cannot prove a logo is safe and so draws it always.
    case standard
    /// The same dark shadow, much softer.
    ///
    /// For a surface that lays an even dim over its own artwork
    /// (``ContinueWatchingCardShape/artworkDim``), so the halo is not carrying
    /// legibility on its own — it only has to keep the letterforms from touching
    /// the picture. At full strength it instead read as a hard outline, worst on
    /// pale artwork where a tight black edge has the most to contrast against.
    case gentle
    /// Showcase's leading title column can select a cached, highlight-preserving
    /// lift for dark coloured ink. Other hero and card treatments are unchanged.
    case showcase
}

/// Keeps an asynchronous lookup attached to the title it resolves, even when
/// there are no server artwork references to distinguish it from another title.
public struct HeroLogoFallback: Sendable {
    struct Identity: Hashable, Sendable {
        let itemID: String
        let sourceAccountID: String?
        let query: MetadataQuery
        let watchlistLibraryLogo: URL?
    }

    let identity: Identity
    public let resolve: @Sendable () async -> URL?
    private let localizedResolve: @Sendable (String) async -> URL?

    static func card(for item: MediaItem, router: ArtworkRouter = .shared, background: Bool = false) -> Self {
        let target = item.kind == .episode ? ArtworkRouter.seriesArtworkItem(for: item) : item
        return Self(for: target, localizedResolve: { language in
            await ArtworkSession.resolveArtwork(background: background) {
                await router.artworkURL(.logo, for: target, language: language)
            }
        })
    }

    public init(for item: MediaItem, resolve: @escaping @Sendable () async -> URL?) {
        self.init(for: item, localizedResolve: { _ in await resolve() })
    }

    public init(for item: MediaItem, localizedResolve: @escaping @Sendable (String) async -> URL?) {
        let libraryLogo: URL?
        if item.watchlistAliasID != nil, case .remote(let url) = item.artworkReferences(for: .logo).first,
           item.artworkMetadataSource(for: url) == .server {
            libraryLogo = SyncURLSanitizer.sanitize(url)
        } else {
            libraryLogo = nil
        }
        identity = Identity(
            itemID: item.id, sourceAccountID: item.sourceAccountID, query: MetadataQuery(item),
            watchlistLibraryLogo: libraryLogo
        )
        self.localizedResolve = localizedResolve
        let language = identity.query.artworkLanguage
        resolve = { await localizedResolve(language) }
    }

    private init(identity: Identity, localizedResolve: @escaping @Sendable (String) async -> URL?) {
        self.identity = identity
        self.localizedResolve = localizedResolve
        let language = identity.query.artworkLanguage
        resolve = { await localizedResolve(language) }
    }

    public func localized(to language: String) -> Self {
        Self(
            identity: Identity(
                itemID: identity.itemID, sourceAccountID: identity.sourceAccountID,
                query: identity.query.forArtworkLanguage(MetadataQuery.normalizedArtworkLanguage(language)),
                watchlistLibraryLogo: identity.watchlistLibraryLogo
            ),
            localizedResolve: localizedResolve
        )
    }
}

/// Renders a show's stylized title/logo art for the detail hero, falling back to
/// a plain text title when no logo can be found.
///
/// Resolution order:
///   1. `primaryURL` — the provider's own `Logo` image (e.g. Jellyfin).
///   2. `asyncFallbackURL` — a TMDb logo lookup, used only when the provider has
///      no usable logo.
///   3. `textFallback` — the caller's styled title `Text`, retained when no logo
///      can be found. `.whenResolved` keeps it invisible while artwork resolves.
///
/// The logo is fit (never cropped) inside a `maxWidth` × `maxHeight` box and
/// defaults to leading alignment, while callers presenting a centered logo can
/// opt into `.center`. By default it crossfades over the readable title once
/// decoded; arrival-sensitive callers can suppress a late replacement.
/// Unlike poster art there is no aspect-ratio guard — logos are legitimately wide.
/// Fixed-height surfaces can set `constrainsToBounds` to contain the whole logo;
/// existing hero callers retain their flexible area-based sizing.
public struct HeroLogoArtwork<TextFallback: View>: View {
    @Environment(\.openingHeroLogo) private var openingLogo
    private let references: [ArtworkReference]
    private let asyncFallbackURL: HeroLogoFallback?
    private let backgroundSample: (@Sendable () async -> HeroBackgroundSample?)?
    private let displayedArtworkID: String?
    private let maxWidth: CGFloat
    private let maxHeight: CGFloat
    private let constrainsToBounds: Bool
    private let presentationPolicy: HeroLogoPresentationPolicy
    private let alignment: Alignment
    private let haloStyle: HeroLogoHaloStyle
    private let logoNeedsHelp: Double?
    private let onResolve: ((ResolvedLogoTone) -> Void)?
    private let textFallback: () -> TextFallback

    public init(
        primaryURL: URL?,
        asyncFallbackURL: HeroLogoFallback? = nil,
        backgroundSample: (@Sendable () async -> HeroBackgroundSample?)? = nil,
        displayedArtworkID: String? = nil,
        maxWidth: CGFloat = 620,
        maxHeight: CGFloat = 200,
        constrainsToBounds: Bool = false,
        presentationPolicy: HeroLogoPresentationPolicy = .whenReady,
        alignment: Alignment = .leading,
        haloStyle: HeroLogoHaloStyle = .standard,
        logoNeedsHelp: Double? = nil,
        onResolve: ((ResolvedLogoTone) -> Void)? = nil,
        @ViewBuilder textFallback: @escaping () -> TextFallback
    ) {
        self.references = primaryURL.map { [.remote($0)] } ?? []
        self.asyncFallbackURL = asyncFallbackURL
        self.backgroundSample = backgroundSample
        self.displayedArtworkID = displayedArtworkID
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.constrainsToBounds = constrainsToBounds
        self.presentationPolicy = presentationPolicy
        self.alignment = alignment
        self.haloStyle = haloStyle
        self.logoNeedsHelp = logoNeedsHelp
        self.onResolve = onResolve
        self.textFallback = textFallback
    }

    /// Reference-aware logo entry point. URL-only callers keep using the original
    /// initializer; direct-share logos use the shared decoded cache and ordered
    /// fallback loader without exposing a transport dependency to SwiftUI.
    public init(
        references: [ArtworkReference],
        asyncFallbackURL: HeroLogoFallback? = nil,
        backgroundSample: (@Sendable () async -> HeroBackgroundSample?)? = nil,
        displayedArtworkID: String? = nil,
        maxWidth: CGFloat = 620,
        maxHeight: CGFloat = 200,
        constrainsToBounds: Bool = false,
        presentationPolicy: HeroLogoPresentationPolicy = .whenReady,
        alignment: Alignment = .leading,
        haloStyle: HeroLogoHaloStyle = .standard,
        logoNeedsHelp: Double? = nil,
        onResolve: ((ResolvedLogoTone) -> Void)? = nil,
        @ViewBuilder textFallback: @escaping () -> TextFallback
    ) {
        self.references = references
        self.asyncFallbackURL = asyncFallbackURL
        self.backgroundSample = backgroundSample
        self.displayedArtworkID = displayedArtworkID
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.constrainsToBounds = constrainsToBounds
        self.presentationPolicy = presentationPolicy
        self.alignment = alignment
        self.haloStyle = haloStyle
        self.logoNeedsHelp = logoNeedsHelp
        self.onResolve = onResolve
        self.textFallback = textFallback
    }

    public var body: some View {
        #if canImport(UIKit)
        ArtworkPolicyReader(policy: nil) { policy, sourceReady in
            let logoPolicy = policy.forPlacement(.logo)
            let fallback = asyncFallbackURL?.localized(to: logoPolicy.logoLanguage)
            let seed = openingLogo.flatMap {
                $0.value(
                    for: HeroLogoMemo.key(
                        for: references, fallback: fallback,
                        prefersOnlineArtwork: logoPolicy.prefersOnlineArtwork,
                        providerPolicyIdentity: logoPolicy.identity
                    ),
                    itemID: displayedArtworkID
                )
            }
            if sourceReady || seed != nil || presentationPolicy == .detailEntrance {
                LoadedLogo(
                    references: references,
                    asyncFallbackURL: fallback,
                    prefersOnlineArtwork: logoPolicy.prefersOnlineArtwork,
                    providerPolicyIdentity: logoPolicy.identity,
                    openingLogo: seed,
                    sourceReady: sourceReady,
                    backgroundSample: backgroundSample,
                    displayedArtworkID: displayedArtworkID,
                    maxWidth: maxWidth,
                    maxHeight: maxHeight,
                    constrainsToBounds: constrainsToBounds,
                    presentationPolicy: presentationPolicy,
                    alignment: alignment,
                    haloStyle: haloStyle,
                    logoNeedsHelp: logoNeedsHelp,
                    onResolve: onResolve,
                    textFallback: textFallback
                )
                .id(logoPolicy.identity)
            } else {
                textFallback().opacity(presentationPolicy.showsTextWhileLoading ? 1 : 0)
            }
        }
        #else
        textFallback()
        #endif
    }
}

/// A presentation's processed wordmark, reusable only for the same subject and
/// compatible lookup. It is not permission to resolve new artwork before entry.
public struct DisplayedHeroLogo {
    public let itemID: String
    let key: HeroLogoMemo.Key
    let logo: ProcessedLogo

    @MainActor
    func value(for key: HeroLogoMemo.Key, itemID: String?) -> ProcessedLogo? {
        guard self.itemID == itemID, key.canRetainImage(from: self.key) else { return nil }
        return logo
    }
}

struct DetailLogoVisit: Hashable {
    let scope: String
    let subject: String
}

extension EnvironmentValues {
    @Entry var detailLogoVisit: DetailLogoVisit? = nil
}

public extension View {
    func detailHeroLogoVisit(scope: String, subject: String) -> some View {
        environment(\.detailLogoVisit, DetailLogoVisit(scope: scope, subject: subject))
    }
}

/// Published by the detail title once a logo or its text fallback is fully visible.
public struct SettledDetailTitleID: PreferenceKey {
    public static let defaultValue: String? = nil
    public static func reduce(value: inout String?, nextValue: () -> String?) {
        value = nextValue() ?? value
    }
}

/// Processed logos held for synchronous reuse, so a rebuilt view paints a warmed
/// logo on its FIRST frame.
///
/// `HeroLogoPipeline` is an actor, so reading it always costs a suspension — even
/// on a hit. That is one frame with no logo, which draws the styled title: the
/// text appearing *after* a logo had already loaded. The pipeline stays the
/// source of truth and does all the work; this only makes an already-resolved
/// answer readable without awaiting.
///
/// Main-actor isolated, so it needs no lock and can be read during `body`.
@MainActor
enum HeroLogoMemo {
    struct Key: Hashable {
        let references: [String]
        let fallback: HeroLogoFallback.Identity?
        let prefersOnlineArtwork: Bool
        let providerPolicyIdentity: String
        let displayIdentity: ArtworkDisplayIdentity

        /// Compatible enrichment must not replace a painted logo.
        func canRetainImage(from previous: Self) -> Bool {
            if self == previous { return true }
            // A verified library wordmark supersedes a painted catalog logo,
            // even when the Watchlist slide and its metadata are unchanged.
            if !prefersOnlineArtwork, let logo = fallback?.watchlistLibraryLogo,
               logo != previous.fallback?.watchlistLibraryLogo, references.first != previous.references.first {
                return false
            }
            return isCompatibleEnrichment(of: previous)
        }

        private func isCompatibleEnrichment(of previous: Self) -> Bool {
            guard prefersOnlineArtwork == previous.prefersOnlineArtwork,
                  providerPolicyIdentity == previous.providerPolicyIdentity,
                  displayIdentity == previous.displayIdentity,
                  let next = fallback, let old = previous.fallback,
                  next.itemID == old.itemID, next.sourceAccountID == old.sourceAccountID else {
                return false
            }
            let query = next.query
            let prior = old.query
            // Genres can change metadata routing without changing the subject.
            guard query.artworkLanguage == prior.artworkLanguage,
                  query.kind == prior.kind,
                  query.title == prior.title, query.alternateTitle == prior.alternateTitle,
                  prior.year == nil || query.year == prior.year,
                  query.seasonNumber == prior.seasonNumber,
                  query.episodeNumber == prior.episodeNumber else { return false }
            let ids = query.logoSubjectIDs
            return prior.logoSubjectIDs.allSatisfy { ids[$0.key] == $0.value }
        }

        func canPreview(from richer: Self, awaitingSource: Bool) -> Bool {
            guard let fallback, references.isEmpty || references == richer.references,
                  richer.isCompatibleEnrichment(of: self) else { return false }
            if awaitingSource, fallback.sourceAccountID != nil { return true }
            // Discovery records need not have a server account. Only bridge a
            // thinner record when it still confirms a catalogue identity.
            return [.tmdb, .imdb, .tvdb, .aniList, .myAnimeList].contains { (id: ProviderIDNamespace) in
                fallback.query.providerIDs.providerID(id) != nil
            }
        }
    }

    private struct Entry {
        let logo: ProcessedLogo
        let visit: DetailLogoVisit?
    }
    private static var entries: [Key: Entry] = [:]
    private static var order: [Key] = []
    /// Enough for a hero carousel plus the pages reached from it. Evicting
    /// oldest-first costs one await on the next look, not a re-decode.
    private static let capacity = 60

    static func key(
        for references: [ArtworkReference],
        fallback: HeroLogoFallback? = nil,
        prefersOnlineArtwork: Bool = false,
        providerPolicyIdentity: String = "default"
    ) -> Key {
        Key(
            references: references.map(\.privacySafeIdentity),
            fallback: fallback?.identity,
            prefersOnlineArtwork: fallback != nil && prefersOnlineArtwork,
            providerPolicyIdentity: providerPolicyIdentity,
            displayIdentity: ArtworkDisplayIdentity(
                subject: "logo", policy: providerPolicyIdentity, references: references, variant: .original
            )
        )
    }

    static func value(for key: Key) -> ProcessedLogo? { entries[key]?.logo }

    fileprivate static func replay(for key: Key, visit: DetailLogoVisit?) -> ProcessedLogo? {
        guard let visit else { return nil }
        if let entry = entries[key], entry.visit == visit { return entry.logo }
        for previous in order.reversed() where entries[previous]?.visit == visit && key.canRetainImage(from: previous) {
            return entries[previous]?.logo
        }
        return nil
    }

    fileprivate static func preview(for key: Key, visit: DetailLogoVisit?, awaitingSource: Bool) -> (key: Key, logo: ProcessedLogo)? {
        guard let visit, let previous = order.last(where: { entries[$0]?.visit == visit }),
              key.canPreview(from: previous, awaitingSource: awaitingSource),
              let entry = entries[previous] else { return nil }
        return (previous, entry.logo)
    }

    static func store(_ value: ProcessedLogo, for key: Key, visit: DetailLogoVisit? = nil) {
        if entries[key] == nil {
            order.append(key)
            if order.count > capacity, let oldest = order.first {
                order.removeFirst()
                entries[oldest] = nil
            }
        }
        let previous = entries[key]
        let sameBitmap = previous?.logo.image === value.image
        entries[key] = Entry(logo: value, visit: visit ?? (sameBitmap ? previous?.visit : nil))
    }
}

#if canImport(UIKit)
private struct LoadedLogo<TextFallback: View>: View {
    let references: [ArtworkReference]
    let asyncFallbackURL: HeroLogoFallback?
    let prefersOnlineArtwork: Bool
    let providerPolicyIdentity: String
    let openingLogo: ProcessedLogo?
    let sourceReady: Bool
    let backgroundSample: (@Sendable () async -> HeroBackgroundSample?)?
    let displayedArtworkID: String?
    let maxWidth: CGFloat
    let maxHeight: CGFloat
    let constrainsToBounds: Bool
    let presentationPolicy: HeroLogoPresentationPolicy
    let alignment: Alignment
    let haloStyle: HeroLogoHaloStyle
    let logoNeedsHelp: Double?
    let onResolve: ((ResolvedLogoTone) -> Void)?
    let textFallback: () -> TextFallback

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.heroArtworkDisplayState) private var displayedArtwork
    @Environment(\.heroArtworkDisplayReporter) private var artworkReporter
    @Environment(\.detailLogoVisit) private var detailVisit
    #if os(tvOS)
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled
    @Environment(\.artworkGradientTintSaturation) private var tintSaturation
    @Environment(\.ambientBackdropModel) private var ambient
    #endif

    @State private var image: ProcessedLogo?
    /// The completed request, including a confirmed miss. A different subject
    /// must neither show its image nor inherit its text-fallback readiness.
    @State private var resolvedKey: HeroLogoMemo.Key?
    @State private var pendingFade: UUID?

    var body: some View {
        // Falls back to the synchronous memo, so a logo this view has already
        // resolved once paints on the FIRST frame of a rebuild. Without it every
        // rebuild drew the styled title for at least one frame, because the
        // pipeline is an actor and even a cache hit costs a suspension.
        let key = taskKey
        let retained = resolvedKey.map { key.canRetainImage(from: $0) } == true ? image : nil
        let verified = sourceReady ? (retained ?? openingLogo ?? HeroLogoMemo.value(for: key)) : openingLogo
        let reusable = verified ?? HeroLogoMemo.replay(for: key, visit: detailVisit)
        let preview = reusable == nil ? HeroLogoMemo.preview(for: key, visit: detailVisit, awaitingSource: !sourceReady) : nil
        let cached = reusable ?? preview?.logo
        let shown = cached.map { processed in
            guard let displayedArtworkID else { return processed }
            return HeroLogoAnalysis.refine(processed, backgroundSample: displayedArtwork?.sample(for: displayedArtworkID))
        }
        let content = Group {
            if let processed = shown {
                logo(processed)
                    .transition(.opacity)
            } else {
                textFallback()
                    .opacity(
                        presentationPolicy.showsTextWhileLoading || resolvedKey == taskKey
                            || (references.isEmpty && asyncFallbackURL == nil) ? 1 : 0
                    )
                    .transition(.opacity)
            }
        }
        Group {
            if presentationPolicy == .detailEntrance {
                let noSources = references.isEmpty && asyncFallbackURL == nil
                let ready = shown != nil || noSources || (sourceReady && resolvedKey == taskKey)
                // Animate the opacity of a persistent slot, not the insertion
                // of a newly decoded Image into the conditional Group.
                ZStack(alignment: alignment) {
                    content.transaction { $0.animation = nil }
                }
                .opacity(ready ? 1 : 0)
                .preference(key: SettledDetailTitleID.self, value: ready && (pendingFade == nil || reduceMotion) ? displayedArtworkID : nil)
            } else {
                content.animation(
                    reduceMotion || resolvedKey != taskKey || !presentationPolicy.animatesResolvedLogo
                        ? nil : .easeIn(duration: 0.25),
                    value: shown != nil
                )
            }
        }
        .onChange(of: shown?.image, initial: true) { _, _ in
            report(shown, key: preview?.key ?? (retained != nil ? resolvedKey ?? key : key))
        }
        .onChange(of: artworkReporter?.identity) { _, _ in
            report(shown, key: preview?.key ?? (retained != nil ? resolvedKey ?? key : key))
        }
        .task(id: sourceReady ? taskKey : nil) {
            guard sourceReady else { return }
            await resolve()
        }
    }

    private func report(_ logo: ProcessedLogo?, key: HeroLogoMemo.Key) {
        guard let displayedArtworkID else { return }
        artworkReporter?.publishLogo(
            logo.map { DisplayedHeroLogo(itemID: displayedArtworkID, key: key, logo: $0) },
            itemID: displayedArtworkID
        )
    }

    /// The exact size a logo renders at inside the `maxWidth` × `maxHeight` box.
    ///
    /// `.resizable().aspectRatio(contentMode: .fit).frame(maxWidth:maxHeight:)` does
    /// **not** shrink the frame to the fitted artwork: a resizable image has no
    /// intrinsic size, so it accepts the full proposal and the frame stays the full
    /// max height with the artwork centred inside it. Measured on device: a
    /// 784 × 141 wordmark rendered ~111pt tall inside a frame reporting 200pt, so
    /// ~89pt of empty frame sat around it — and because the leftover depends on each
    /// logo's aspect ratio, the gap above and below the logo changed from title to
    /// title. Sizing the frame from the image's own ratio removes the slack.
    private func fittedSize(for processed: ProcessedLogo) -> CGSize {
        HeroLogoFit.fittedSize(
            for: processed.image.size,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
            coverage: processed.coverage,
            constrainsToBounds: constrainsToBounds
        )
    }

    /// Renders the resolved logo. Most logos draw as-is with a contrast halo,
    /// applied *only* to logos that need it (`needsHalo`). Under
    /// ``HeroLogoHaloStyle/adaptive`` that's a soft light glow behind dark logos
    /// and a soft dark shadow behind light ones, used only when the measured
    /// logo/background contrast is low, so logos that already stand out stay
    /// clean; under ``HeroLogoHaloStyle/alwaysDark`` it is always the dark
    /// shadow.
    ///
    /// A *monochrome* logo (a single near-grayscale tone, e.g. an all-black or
    /// all-white wordmark) is instead recoloured to the foreground tone of the
    /// current colour scheme — white in dark mode, black in light mode — so a
    /// black wordmark on a dark hero flips to white and stays legible, matching how
    /// the rest of the UI adapts. Its alpha (the letter shapes) is preserved as a
    /// template mask, so only single-tone logos qualify (guarded in `finalize`),
    /// never multi-colour brand art. It needs no halo: it is recoloured to the
    /// scheme's foreground tone and the hero scrim is the scheme's background tone,
    /// so it is guaranteed to contrast with what sits behind it.
    @ViewBuilder
    private func logo(_ processed: ProcessedLogo) -> some View {
        let fitted = fittedSize(for: processed)
        if processed.isMonochrome {
            let tintLight = colorScheme == .dark   // dark mode → light (white) logo
            Image(uiImage: processed.image)
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: fitted.width, height: fitted.height)
                .frame(maxWidth: maxWidth, alignment: alignment)
                .foregroundStyle(tintLight ? Color.white : Color.black)
        } else {
            Image(uiImage: coloredImage(for: processed))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: fitted.width, height: fitted.height)
                .frame(maxWidth: maxWidth, alignment: alignment)
                .modifier(LogoToneLift(
                    needsHelp: logoNeedsHelp,
                    luminance: processed.luminance,
                    active: haloStyle == .gentle
                ))
                .modifier(LogoLegibilityHalo(
                    active: processed.needsHalo,
                    scale: LogoLegibilityHalo.scale(forLogoHeight: fitted.height),
                    isGentle: haloStyle == .gentle
                ))
        }
    }

    private func coloredImage(for logo: ProcessedLogo) -> UIImage {
        #if os(tvOS)
        guard haloStyle == .showcase, colorScheme == .dark,
              let contrast = logo.showcaseContrast else { return logo.image }
        // The Showcase logo sits to the left of the backdrop, on the page's
        // leading colour, not on the uncomposited artwork sample.
        let background = gradientEnabled
            ? AmbientGradientBackground.meshColors(
                tint: ambient?.colors, palette: palette, tintSaturation: tintSaturation
            )[0]
            : palette.backgroundBase
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(background).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return logo.image
        }
        if contrast.improvesContrast(on: SIMD3(Double(red), Double(green), Double(blue))) {
            return contrast.image
        }
        #endif
        return logo.image
    }

    /// Re-run resolution whenever the candidate sources change.
    private var taskKey: HeroLogoMemo.Key {
        HeroLogoMemo.key(
            for: references, fallback: asyncFallbackURL,
            prefersOnlineArtwork: prefersOnlineArtwork,
            providerPolicyIdentity: providerPolicyIdentity
        )
    }

    private func resolve() async {
        let startedAt = ProcessInfo.processInfo.systemUptime
        // Keep a visible logo during compatible enrichment, but never carry it
        // into another subject or artwork policy while the new request resolves.
        let key = taskKey
        if image != nil, resolvedKey.map({ key.canRetainImage(from: $0) }) == true {
            return
        }
        if resolvedKey.map({ key.canRetainImage(from: $0) }) != true { image = nil }
        if let cached = openingLogo ?? HeroLogoMemo.value(for: key) ?? HeroLogoMemo.replay(for: key, visit: detailVisit) {
            resolvedKey = key
            adopt(cached, for: key)
            if displayedArtworkID == nil, let backgroundSample {
                let sample = await backgroundSample()
                guard !Task.isCancelled else { return }
                adopt(HeroLogoAnalysis.refine(cached, backgroundSample: sample), for: key)
            }
            return
        }
        // Keep the original lookup identity. Caching this bitmap under the
        // thinner record would let a later conflicting ID appear compatible.
        if HeroLogoMemo.preview(for: key, visit: detailVisit, awaitingSource: false) != nil { return }
        // `HeroLogoPipeline` caches the processed result by URL and runs the heavy
        // pixel work off the main actor, so re-appears / scheme changes / fast
        // scrolling reuse the prepared logo instead of reprocessing it.
        let prepared = await loadPreparedHeroLogo(
            references: references,
            asyncFallbackURL: asyncFallbackURL?.resolve,
            priority: .userInitiated,
            prefersOnlineArtwork: prefersOnlineArtwork
        )
        guard !Task.isCancelled else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        guard let prepared, presentationPolicy.shouldAdopt(elapsed: elapsed) else {
            image = nil
            resolvedKey = key
            return
        }
        // Draw the logo the moment it is decoded, BEFORE the backdrop is sampled.
        //
        // The sample is a second image fetched and analysed, and waiting on it
        // held a logo that was already in hand — so the styled title sat on screen
        // for the duration and was then replaced, which reads as a flash rather
        // than as loading. Nothing about the halo decision is worth that: the
        // logo is the content, the halo is a refinement to it.
        //
        // Unmeasured means no halo *when a measurement is actually coming*. A
        // caller with no sampler at all (a rail of cards, where per-card analysis
        // would be one image pass per card while scrolling) keeps the conservative
        // always-on halo, because for that caller "unmeasured" is permanent rather
        // than momentary.
        let awaitsSample = displayedArtworkID == nil && backgroundSample != nil
        let processed = HeroLogoAnalysis.analyze(
            prepared,
            backgroundSample: nil,
            halosWhenUnmeasured: !awaitsSample
        )
        if presentationPolicy == .detailEntrance && !reduceMotion {
            let ticket = UUID()
            pendingFade = ticket
            withAnimation(DetailEntranceMotion.reveal(duration: DetailEntranceTiming().reveal), completionCriteria: .removed) {
                resolvedKey = key
                adopt(processed, for: key)
            } completion: {
                if pendingFade == ticket { pendingFade = nil }
            }
        } else {
            resolvedKey = key
            adopt(processed, for: key)
        }
        guard awaitsSample else { return }

        // Then refine in place. A halo appearing a beat late is a soft shadow
        // fading in under artwork the viewer is already reading; a logo appearing
        // a beat late is the title of the show changing shape. A sample that fails
        // to resolve falls back to the halo, since an unmeasured logo still cannot
        // be proven safe.
        let sample = await backgroundSample?()
        guard !Task.isCancelled else { return }
        adopt(HeroLogoAnalysis.analyze(prepared, backgroundSample: sample), for: key)
    }

    private func adopt(_ processed: ProcessedLogo, for key: HeroLogoMemo.Key) {
        image = processed
        HeroLogoMemo.store(processed, for: key, visit: detailVisit)
        onResolve?(processed.tone)
    }
}

/// Shared logo legibility analysis, so the SwiftUI ``HeroLogoArtwork`` and the
/// imperative UIKit hero foreground (`HeroForegroundUIView`) treat logos
/// identically: the same single-tone-wordmark detection (recoloured to the
/// scheme foreground) and the same adaptive contrast-halo decision. Before this
/// was shared, the UIKit hero drew the *raw* cached logo — so a monochrome
/// wordmark never flipped colour in light mode and low-contrast logos got no
/// halo, unlike the detail hero.
enum HeroLogoAnalysis {
    static func refine(_ logo: ProcessedLogo, backgroundSample: HeroBackgroundSample?) -> ProcessedLogo {
        analyze(
            PreparedLogo(image: logo.image, luminance: logo.luminance,
                         red: logo.red, green: logo.green, blue: logo.blue,
                         coverage: logo.coverage, brightInk: logo.brightInk, backgroundPlate: logo.backgroundPlate,
                         showcaseContrast: logo.showcaseContrast),
            backgroundSample: backgroundSample
        )
    }

    /// Logo/background luminance gap (0…1) below which the logo no longer
    /// separates by brightness alone. Tuned for a "clean" lean.
    static let haloLuminanceThreshold = 0.26

    /// Perceptual logo/background colour distance (0…~3, see `perceptualDistance`)
    /// below which the logo no longer separates by colour either. Above it a
    /// vibrant logo reads clearly against the backdrop and needs no halo.
    static let haloColorThreshold = 0.40

    /// Combines the prepared logo with an optional colour sample of the background
    /// to decide the monochrome recolour + halo. With no sample we keep the halo
    /// on, since we can't prove the logo is safe without it.
    ///
    /// A logo is legible when it separates from the artwork behind it by *either*
    /// brightness or colour, so the halo is reserved for the cases where it does
    /// neither. A logo is "monochrome" when its visible pixels are a single
    /// near-grayscale tone at one luminance extreme — an all-black or all-white
    /// wordmark that can be safely recoloured to the scheme foreground via its
    /// alpha mask (the coverage guard excludes never-stripped solid rectangles).
    static func analyze(
        _ prepared: PreparedLogo,
        backgroundSample: HeroBackgroundSample?,
        halosWhenUnmeasured: Bool = true
    ) -> ProcessedLogo {
        let isDark = prepared.luminance < 0.5
        let tone = ResolvedLogoTone(luminance: prepared.luminance, coverage: prepared.coverage,
                                    red: prepared.red, green: prepared.green, blue: prepared.blue)

        var needsHalo = halosWhenUnmeasured
        if let bg = backgroundSample {
            let lumaGap = abs(prepared.luminance - bg.luminance)
            let colorGap = tone.perceptualDistance(to: bg)
            needsHalo = lumaGap < haloLuminanceThreshold && colorGap < haloColorThreshold
        }
        return ProcessedLogo(
            image: prepared.image,
            isDark: isDark,
            needsHalo: needsHalo,
            isMonochrome: tone.isMonochrome,
            coverage: prepared.coverage,
            luminance: prepared.luminance,
            red: prepared.red,
            green: prepared.green,
            blue: prepared.blue,
            brightInk: prepared.brightInk,
            backgroundPlate: prepared.backgroundPlate,
            showcaseContrast: prepared.showcaseContrast
        )
    }

}

#if canImport(UIKit)
/// A hero logo rendered for the imperative UIKit foreground (`HeroForegroundUIView`):
/// the prepared (background-stripped, trimmed) image plus the same legibility
/// decisions the SwiftUI hero makes. The caller applies them with UIKit
/// primitives — a monochrome logo as a `.alwaysTemplate` image tinted to the
/// scheme foreground, and a layer-shadow halo when `needsHalo` — so both hero
/// surfaces render logos identically.
///
/// `@unchecked Sendable`: an immutable value whose only reference type is a
/// `UIImage` created once and thereafter read-only.
public struct HeroUIKitLogo: @unchecked Sendable {
    public let image: UIImage
    /// Single-tone wordmark: draw as a template image tinted to the scheme
    /// foreground (white in dark mode, black in light mode).
    public let isMonochrome: Bool
    /// Whether a legibility halo is needed (ignored for monochrome logos, which
    /// contrast against the scheme-tone scrim by construction).
    public let needsHalo: Bool
    /// Whether the logo reads dark (picks the halo colour: light glow for a dark
    /// logo, dark glow for a light one).
    public let isDark: Bool
    /// Measured ink coverage, so this hero sizes the logo through the same
    /// ink-corrected fit the SwiftUI one uses and a show's wordmark carries the
    /// same weight on both screens — see ``HeroLogoFit/inkScale(coverage:)``.
    public let coverage: Double
    var measuredTone: ResolvedLogoTone?

    public func matchingBackground(_ sample: HeroBackgroundSample?) -> HeroUIKitLogo {
        guard let tone = measuredTone else { return self }
        let processed = HeroLogoAnalysis.analyze(
            PreparedLogo(image: image, luminance: tone.luminance, red: tone.red, green: tone.green,
                         blue: tone.blue, coverage: tone.coverage, brightInk: tone.brightInk,
                         backgroundPlate: tone.backgroundPlate),
            backgroundSample: sample
        )
        return HeroUIKitLogo(image: image, isMonochrome: processed.isMonochrome,
                             needsHalo: processed.needsHalo, isDark: processed.isDark,
                             coverage: coverage, measuredTone: tone)
    }
}

/// Loads and analyses a hero logo through the exact same shared pipeline the
/// SwiftUI ``HeroLogoArtwork`` uses (`HeroLogoPipeline` prepare + cache, then
/// ``HeroLogoAnalysis``), so the imperative UIKit hero can recolour/halo logos
/// identically instead of drawing the raw cached image.
public enum HeroUIKitLogoRenderer {
    public static func render(
        references: [ArtworkReference],
        asyncFallbackURL: (@Sendable () async -> URL?)? = nil,
        backgroundSample: (@Sendable () async -> HeroBackgroundSample?)? = nil,
        priority: TaskPriority = .userInitiated,
        prefersOnlineArtwork: Bool = true
    ) async -> HeroUIKitLogo? {
        guard let prepared = await loadPreparedHeroLogo(
            references: references,
            asyncFallbackURL: asyncFallbackURL,
            priority: priority,
            prefersOnlineArtwork: prefersOnlineArtwork
        ) else { return nil }
        let processed = HeroLogoAnalysis.analyze(prepared, backgroundSample: await backgroundSample?())
        return HeroUIKitLogo(
            image: processed.image,
            isMonochrome: processed.isMonochrome,
            needsHalo: processed.needsHalo,
            isDark: processed.isDark,
            coverage: processed.coverage,
            measuredTone: processed.tone
        )
    }

    public static func render(
        primaryURL: URL?,
        asyncFallbackURL: (@Sendable () async -> URL?)? = nil,
        backgroundSample: (@Sendable () async -> HeroBackgroundSample?)? = nil,
        priority: TaskPriority = .userInitiated,
        prefersOnlineArtwork: Bool = true
    ) async -> HeroUIKitLogo? {
        await render(
            references: primaryURL.map { [.remote($0)] } ?? [],
            asyncFallbackURL: asyncFallbackURL,
            backgroundSample: backgroundSample,
            priority: priority,
            prefersOnlineArtwork: prefersOnlineArtwork
        )
    }
}
#endif

/// Opportunistically prepares logo artwork before a hero slide becomes visible.
/// The shared pipeline de-duplicates this work with any foreground request.
public enum HeroLogoPreloader {
    /// External cards reuse Home's prepared art. A cache miss must not start a logo request.
    public static func cachedCardWordmark(for item: MediaItem, over background: ArtworkReference) async -> UIImage? {
        guard !item.isPersonalVideo, !PosterCardPresentation.titleBearingArtwork(for: item).contains(background),
              let prepared = await HeroLogoPipeline.shared.cachedLogo(for: item.artworkReferences(for: .logo))
        else { return nil }
        let logo = HeroLogoAnalysis.analyze(prepared, backgroundSample: nil)
        return logo.isMonochrome ? logo.image.withTintColor(.white, renderingMode: .alwaysOriginal) : logo.image
    }

    /// Downloads retain the same prepared wordmark that a live hero would use, including its alpha.
    public static func imageForDownload(
        references: [ArtworkReference], fallback: @escaping @Sendable () async -> URL?,
        prefersOnlineArtwork: Bool
    ) async -> UIImage? {
        await loadPreparedHeroLogo(
            references: references, asyncFallbackURL: fallback, priority: .background,
            prefersOnlineArtwork: prefersOnlineArtwork, background: true
        )?.image
    }

    public static func warm(primaryURL: URL?) async {
        guard let primaryURL else { return }
        _ = await loadPreparedHeroLogo(
           references: [.remote(primaryURL)],
            asyncFallbackURL: nil,
            priority: .utility
        )
    }

    public static func warm(references: [ArtworkReference]) async {
       _ = await loadPreparedHeroLogo(
           references: references,
           asyncFallbackURL: nil,
           priority: .utility
       )
    }

    @MainActor
    public static func prepare(
        references: [ArtworkReference], fallback: HeroLogoFallback?,
        policy: ArtworkPresentationPolicy
    ) async {
        await prepare(references: references, fallback: fallback, policy: policy, visit: nil)
    }

    @MainActor
    public static func prepare(
        references: [ArtworkReference], fallback: HeroLogoFallback?,
        policy: ArtworkPresentationPolicy, scope: String, subject: String
    ) async {
        await prepare(references: references, fallback: fallback, policy: policy,
                      visit: DetailLogoVisit(scope: scope, subject: subject))
    }

    @MainActor
    static func prepare(
        references: [ArtworkReference], fallback: HeroLogoFallback?,
        policy: ArtworkPresentationPolicy, visit: DetailLogoVisit?
    ) async {
        let policy = policy.forPlacement(.logo)
        let fallback = fallback?.localized(to: policy.logoLanguage)
        let key = HeroLogoMemo.key(
            for: references, fallback: fallback,
            prefersOnlineArtwork: policy.prefersOnlineArtwork,
            providerPolicyIdentity: policy.identity
        )
        guard !Task.isCancelled else { return }
        if let existing = HeroLogoMemo.value(for: key) {
            if let visit { HeroLogoMemo.store(existing, for: key, visit: visit) }
            return
        }
        guard let prepared = await loadPreparedHeroLogo(
            references: references, asyncFallbackURL: fallback?.resolve,
            priority: .background, prefersOnlineArtwork: policy.prefersOnlineArtwork,
            background: true
        ), !Task.isCancelled else { return }
        HeroLogoMemo.store(HeroLogoAnalysis.analyze(prepared, backgroundSample: nil), for: key, visit: visit)
    }
}

private func loadPreparedHeroLogo(
    references: [ArtworkReference],
    asyncFallbackURL: (@Sendable () async -> URL?)?,
    priority: TaskPriority,
    prefersOnlineArtwork: Bool = false,
    background: Bool = false
) async -> PreparedLogo? {
    guard !Task.isCancelled else { return nil }
    guard let firstPaint = await ArtworkFirstPaintResolver.resolve(
        references: references,
        variant: .original,
        maxAspectRatio: nil,
        asyncOnlineURL: asyncFallbackURL,
        prefersOnlineArtwork: prefersOnlineArtwork,
        background: background,
        imageLoader: { reference in
            await HeroLogoPipeline.shared.preparedLogo(for: reference, priority: priority)?.image
        }
    ), !Task.isCancelled else { return nil }
    return await HeroLogoPipeline.shared.preparedLogo(
        for: firstPaint.reference,
        priority: priority
    )
}

/// A logo after background removal/trim, carrying the mean luminance *and* mean
/// colour of its visible pixels (plus how much of the frame it covers) so the
/// caller can decide whether a contrast halo is needed and whether the logo is a
/// single-tone wordmark safe to recolour.
///
/// Marked `@unchecked Sendable`: it is an immutable value whose only reference
/// type is a `UIImage` that is created once and thereafter read-only, so it is
/// safe to cache and hand across the actor boundary in `HeroLogoPipeline`.
struct PreparedLogo: @unchecked Sendable {
    let image: UIImage
    let luminance: Double
    let red: Double
    let green: Double
    let blue: Double
    /// Alpha-weighted fraction of the whole frame that is opaque (0…1). Low for a
    /// normal wordmark surrounded by transparency; ~1 for a logo whose background
    /// was never removed (a near-solid rectangle), which must not be recoloured.
    let coverage: Double
    /// Share of the logo's ink that is bright enough to read against almost
    /// anything (0…1) — a white keyline, a pale highlight. Distinct from
    /// ``luminance``, which is the mean and so misses exactly this.
    let brightInk: Double
    let backgroundPlate: HeroBackgroundSample?
    let showcaseContrast: ShowcaseLogoContrast?

    init(
        image: UIImage,
        luminance: Double,
        red: Double = 0,
        green: Double = 0,
        blue: Double = 0,
        coverage: Double = 1.0,
        brightInk: Double = 0,
        backgroundPlate: HeroBackgroundSample? = nil,
        showcaseContrast: ShowcaseLogoContrast? = nil
    ) {
        self.image = image
        self.luminance = luminance
        self.red = red
        self.green = green
        self.blue = blue
        self.coverage = coverage
        self.brightInk = brightInk
        self.backgroundPlate = backgroundPlate
        self.showcaseContrast = showcaseContrast
    }
}

/// A fully-resolved hero logo ready to render: the processed image, whether it
/// reads as dark (halo colour), whether the halo should be shown at all, and
/// whether it is a single-tone wordmark (recoloured to the scheme's foreground,
/// in which case it needs no halo).
struct ProcessedLogo {
    let image: UIImage
    let isDark: Bool
    let needsHalo: Bool
    let isMonochrome: Bool
    /// Carried through from ``PreparedLogo/coverage`` so the fit can correct a
    /// logo's drawn size for how much ink it actually carries — see
    /// ``HeroLogoFit/inkScale(coverage:)``.
    let coverage: Double
    /// The logo's own mean tone, reported to hosts that adapt their backdrop to
    /// it — see ``HeroLogoArtwork``'s `onResolve`.
    let luminance: Double
    let red: Double
    let green: Double
    let blue: Double
    let brightInk: Double
    let backgroundPlate: HeroBackgroundSample?
    let showcaseContrast: ShowcaseLogoContrast?

    var tone: ResolvedLogoTone {
        ResolvedLogoTone(
            luminance: luminance, coverage: coverage, red: red, green: green,
            blue: blue, brightInk: brightInk, backgroundPlate: backgroundPlate
        )
    }
}

/// Decodes, background-strips, trims, and measures hero logos, caching the
/// finished `PreparedLogo` by source URL.
///
/// Why this exists: the per-pixel work in `preparedAsHeroLogo()` is O(width ×
/// height) and a detail hero can appear, re-render on a colour-scheme change, or
/// scroll past many times. Without a cache the same logo is reprocessed on every
/// appearance. This actor:
///   * returns a cached `PreparedLogo` immediately on a hit (no pixel work),
///   * coalesces concurrent requests for the same URL onto one in-flight task
///     (fast scrolling can't kick off duplicate work), and
///   * runs the decode + pixel passes on a detached task so the main actor is
///     never blocked.
/// A small LRU bound keeps memory flat across a large library.
actor HeroLogoPipeline {
    static let shared = HeroLogoPipeline()

    private struct CacheEntry {
        let logo: PreparedLogo
        let reference: ArtworkReference
    }

    private struct NetworkToken: Equatable {
        let accountGeneration: UInt64
        let revisionGeneration: UInt64
    }

    private struct Running {
        let id: UUID
        let task: Task<PreparedLogo?, Never>
        let reference: ArtworkReference
        let token: NetworkToken?
        var consumers: Set<UUID>
    }

    private var cache: [String: CacheEntry] = [:]
    private var order: [String] = []
    private var inFlight: [String: Running] = [:]
    private var accountGenerations: [String: UInt64] = [:]
    private var revisionGenerations: [String: UInt64] = [:]
    private let capacity = 48
    private static let backgroundLimiter = ConcurrencyLimiter(limit: 2)

    func cachedLogo(for references: [ArtworkReference]) -> PreparedLogo? {
        for reference in references {
            if let hit = cache[reference.privacySafeIdentity] { return hit.logo }
        }
        return nil
    }

    func preparedLogo(
        for reference: ArtworkReference,
        priority: TaskPriority = .userInitiated
    ) async -> PreparedLogo? {
        let key = reference.privacySafeIdentity
        if let hit = cache[key] {
            promote(key)
            return hit.logo
        }
        guard !Task.isCancelled else { return nil }
        let consumer = UUID()
        let token = networkToken(for: reference)
        let work: Running
        if var running = inFlight[key], !running.task.isCancelled {
            running.consumers.insert(consumer)
            inFlight[key] = running
            work = running
        } else {
            let task = Task.detached(priority: priority) {
                if priority == .background {
                    // Keep the permit until the actual I/O and pixel work drain,
                    // not merely until a cancelled view stops awaiting them.
                    return try? await Self.backgroundLimiter.runUnlessCancelled {
                        await Self.fetchAndPrepare(reference, background: true)
                    }
                }
                return await Self.fetchAndPrepare(reference, background: false)
            }
            work = Running(id: UUID(), task: task, reference: reference, token: token, consumers: [consumer])
            inFlight[key] = work
        }
        let result = await withTaskCancellationHandler {
            await work.task.value
        } onCancel: {
            Task { await self.cancelConsumer(consumer, key: key, id: work.id) }
        }
        if inFlight[key]?.id == work.id {
            inFlight.removeValue(forKey: key)
        }
        guard !Task.isCancelled, !work.task.isCancelled, token == networkToken(for: reference) else { return nil }
        if let result {
            store(result, reference: reference, key: key)
        }
        return result
    }

    private func cancelConsumer(_ consumer: UUID, key: String, id: UUID) {
        guard inFlight[key]?.id == id else { return }
        inFlight[key]?.consumers.remove(consumer)
        if inFlight[key]?.consumers.isEmpty == true {
            inFlight[key]?.task.cancel()
        }
    }

    func purgeNetworkArtwork(
        accountID: String,
        credentialRevision: CredentialRevision?
    ) async {
        if let credentialRevision {
            revisionGenerations[revisionKey(accountID, credentialRevision), default: 0] &+= 1
        } else {
            accountGenerations[accountID, default: 0] &+= 1
        }
        let cachedKeys = cache.compactMap { key, entry in
            matches(
                entry.reference,
                accountID: accountID,
                credentialRevision: credentialRevision
            ) ? key : nil
        }
        for key in cachedKeys {
            cache.removeValue(forKey: key)
            order.removeAll { $0 == key }
        }
        let running = inFlight.compactMap { key, running in
            matches(
                running.reference,
                accountID: accountID,
                credentialRevision: credentialRevision
            ) ? (key, running) : nil
        }
        for (key, running) in running {
            inFlight.removeValue(forKey: key)
            running.task.cancel()
        }
        for (_, running) in running {
            _ = await running.task.value
        }
    }

    private func store(_ value: PreparedLogo, reference: ArtworkReference, key: String) {
        if cache[key] == nil { order.append(key) }
        cache[key] = CacheEntry(logo: value, reference: reference)
        while order.count > capacity {
            let evicted = order.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    private func promote(_ key: String) {
        guard let idx = order.firstIndex(of: key) else { return }
        order.remove(at: idx)
        order.append(key)
    }

    private func networkToken(for reference: ArtworkReference) -> NetworkToken? {
        guard case let .networkFile(network) = reference else { return nil }
        return NetworkToken(
            accountGeneration: accountGenerations[network.accountID, default: 0],
            revisionGeneration: revisionGenerations[
                revisionKey(network.accountID, network.credentialRevision),
                default: 0
            ]
        )
    }

    private func matches(
        _ reference: ArtworkReference,
        accountID: String,
        credentialRevision: CredentialRevision?
    ) -> Bool {
        guard case let .networkFile(network) = reference,
              network.accountID == accountID else { return false }
        return credentialRevision == nil || network.credentialRevision == credentialRevision
    }

    private func revisionKey(
        _ accountID: String,
        _ credentialRevision: CredentialRevision
    ) -> String {
        "\(accountID)|\(credentialRevision.rawValue.uuidString)"
    }

    private static func fetchAndPrepare(_ reference: ArtworkReference, background: Bool) async -> PreparedLogo? {
        switch reference {
        case .remote(let url):
            if url.isFileURL {
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                return decodeAndPrepare(data)
            }
            guard let (data, response) = try? await ArtworkSession.data(from: url) else {
                return nil
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            return decodeAndPrepare(data)
        case .networkFile:
            guard let image = await ArtworkImageCache.shared.image(
                for: reference,
                variant: .heroPreview,
                background: background
            ) else {
                return nil
            }
            return image.preparedAsHeroLogo()
        }
    }

    /// Downsample the logo to a hero-appropriate size before the halo/contrast
    /// analysis, so a large source PNG (some providers ship 1000px+ wordmarks)
    /// never inflates a full-size bitmap for a logo drawn at ~300–500pt. 900px is
    /// crisp at hero size on a 4K panel while a fraction of the memory. Alpha is
    /// preserved by the ImageIO thumbnail path; a decode failure falls back to a
    /// full decode so a logo never silently vanishes.
    static func decodeAndPrepare(_ data: Data) -> PreparedLogo? {
        let image = ArtworkImageCache.downsample(data, maxPixelSize: 900) ?? UIImage(data: data)
        return image?.preparedAsHeroLogo()
    }
}

private extension UIImage {
    /// Prepares a raw logo image for the hero: strips a baked-in solid-colour
    /// background when present, trims transparent margins so logos align by their
    /// visible content, and measures the logo's luminance (used to pick and gate
    /// the contrast halo). Returns `nil` when nothing usable remains (no decodable
    /// image, or removal erased essentially everything).
    func preparedAsHeroLogo() -> PreparedLogo? {
        guard let cg = cgImage, cg.width > 0, cg.height > 0 else {
            return PreparedLogo(image: self, luminance: 0.0)
        }
        let width = cg.width
        let height = cg.height
        // Guard against pathologically large logos — the per-pixel passes below
        // are O(width*height); skip the heavy work and use the image as-is.
        if width * height > 8_000_000 {
            return PreparedLogo(image: self, luminance: 0.0)
        }

        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var data = [UInt8](repeating: 0, count: width * height * bytesPerPixel)
        let success = data.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard success else { return PreparedLogo(image: self, luminance: 0.0) }

        // Identify an opaque background plate (a deliberate solid title-card box)
        // from the border ring; `nil` means the logo is genuinely transparent and
        // nothing is stripped.
        let plate = Self.detectBackgroundPlate(data, width: width, height: height, bytesPerRow: bytesPerRow)
        // Single fused pass: strip the plate (when present) *and* measure the
        // content bounds + tone of what survives, so the full image is touched
        // exactly once instead of in two separate O(width*height) passes.
        let stats = Self.stripPlateAndMeasure(
            &data, width: width, height: height, bytesPerRow: bytesPerRow, plate: plate
        )

        // If background removal (or a fully transparent source) left essentially
        // nothing visible — e.g. a logo whose colour matched its own plate — the
        // logo is unusable. Return nil so the caller falls through to the next
        // source and ultimately the clean styled title, never a blank or boxed logo.
        let ink = stats.ink
        guard let tone = ink.tone else { return nil }
        let weight = ink.weight
        let luminance = tone.luminance, coverage = tone.coverage, brightInk = tone.brightInk
        let meanR = tone.red, meanG = tone.green, meanB = tone.blue
        let colorVariance = max(0, ink.squaredColorSum / weight - meanR * meanR - meanG * meanG - meanB * meanB)
        var originalPlate = plate
        if originalPlate == nil,
           colorVariance > 0.001,
           let insetPlate = Self.detectBackgroundPlate(
               data, width: width, height: height, bytesPerRow: bytesPerRow,
               bounds: (ink.minX, ink.minY, ink.maxX, ink.maxY)
           ) {
            // A boxed logo can have transparent padding. Retain its pixels, but
            // expose the box colour so channel plates can extend it seamlessly.
            originalPlate = insetPlate
        }
        let backgroundPlate = originalPlate.map {
            let r = $0.red / 255, g = $0.green / 255, b = $0.blue / 255
            return HeroBackgroundSample(
                red: r, green: g, blue: b, luminance: 0.2126 * r + 0.7152 * g + 0.0722 * b
            )
        }
        guard let processedFull = Self.makeImage(&data, width: width, height: height, bytesPerRow: bytesPerRow) else {
            return nil
        }
        let cropRect = CGRect(x: ink.minX, y: ink.minY, width: ink.maxX - ink.minX + 1, height: ink.maxY - ink.minY + 1)
        var showcaseContrast: ShowcaseLogoContrast?
        #if os(tvOS)
        if backgroundPlate == nil, coverage < 0.98, !tone.isMonochrome,
           brightInk < 0.35, stats.darkWeight >= weight * 0.20 {
            var liftedDarkSum = SIMD3<Double>(repeating: 0)
            for y in ink.minY...ink.maxY {
                guard !Task.isCancelled else { return nil }
                for x in ink.minX...ink.maxX {
                    let i = y * bytesPerRow + x * 4
                    let alpha = Double(data[i + 3])
                    guard alpha > 0 else { continue }
                    let original = SIMD3(Double(data[i]), Double(data[i + 1]), Double(data[i + 2])) / alpha
                    let lifted = ShowcaseLogoContrast.lifted(original)
                    if alpha > 10, ShowcaseLogoContrast.isDarkInk(original) {
                        liftedDarkSum += lifted * (alpha / 255)
                    }
                    for channel in 0..<3 {
                        data[i + channel] = UInt8(clamping: Int((lifted[channel] * alpha).rounded()))
                    }
                }
            }
            if let full = Self.makeImage(&data, width: width, height: height, bytesPerRow: bytesPerRow),
               let lifted = full.cropping(to: cropRect) {
                showcaseContrast = ShowcaseLogoContrast(
                    image: UIImage(cgImage: lifted, scale: scale, orientation: imageOrientation),
                    originalDarkInk: stats.darkColorSum / stats.darkWeight,
                    liftedDarkInk: liftedDarkSum / stats.darkWeight
                )
            } else {
                PlozzLog.networking.error("Could not prepare Showcase logo contrast variant")
            }
        }
        #endif
        guard let cropped = processedFull.cropping(to: cropRect) else {
            return PreparedLogo(
                image: UIImage(cgImage: processedFull, scale: scale, orientation: imageOrientation),
                luminance: luminance, red: meanR, green: meanG, blue: meanB,
                coverage: coverage, brightInk: brightInk, backgroundPlate: backgroundPlate
            )
        }
        return PreparedLogo(
            image: UIImage(cgImage: cropped, scale: scale, orientation: imageOrientation),
            luminance: luminance,
            red: meanR, green: meanG, blue: meanB,
            coverage: coverage,
            brightInk: brightInk,
            backgroundPlate: backgroundPlate,
            showcaseContrast: showcaseContrast
        )
    }

    /// Builds a CGImage from a premultiplied-RGBA byte buffer. Takes the buffer
    /// `inout` so it can be read in place — `CGContext.makeImage()` copies the
    /// pixels into the returned image, so no defensive copy of `data` is needed.
    private static func makeImage(_ data: inout [UInt8], width: Int, height: Int, bytesPerRow: Int) -> CGImage? {
        return data.withUnsafeMutableBytes { raw -> CGImage? in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            return ctx.makeImage()
        }
    }

    /// Detects a logo shipped on a solid opaque plate (e.g. a black "title card"
    /// box behind the title) and returns its straight (un-premultiplied) RGB, or
    /// `nil` when there is no plate to strip.
    ///
    /// The colour is identified from the border ring; a plate is only reported
    /// when that ring is opaque and near-uniform, the signature of a deliberate
    /// box rather than real artwork — a genuinely transparent logo has a
    /// transparent border, so this returns `nil` for it. Reads the buffer without
    /// mutating it; the actual removal happens in `stripPlateAndMeasure`.
    private static func detectBackgroundPlate(
        _ data: [UInt8], width: Int, height: Int, bytesPerRow: Int,
        bounds: (minX: Int, minY: Int, maxX: Int, maxY: Int)? = nil
    ) -> PlateColor? {
        let bpp = 4
        let minX = bounds?.minX ?? 0, minY = bounds?.minY ?? 0
        let maxX = bounds?.maxX ?? (width - 1), maxY = bounds?.maxY ?? (height - 1)
        let sampleWidth = maxX - minX + 1, sampleHeight = maxY - minY + 1
        guard sampleWidth > 2, sampleHeight > 2 else { return nil }

        // Sample the border ring to estimate the background colour and confirm it
        // is opaque + uniform enough to be a deliberate plate rather than artwork.
        var rSum = 0, gSum = 0, bSum = 0, aSum = 0, count = 0
        func sample(_ x: Int, _ y: Int) {
            let i = y * bytesPerRow + x * bpp
            rSum += Int(data[i]); gSum += Int(data[i + 1]); bSum += Int(data[i + 2]); aSum += Int(data[i + 3])
            count += 1
        }
        for x in stride(from: minX, through: maxX, by: max(1, sampleWidth / 64)) {
            sample(x, minY)
            sample(x, maxY)
        }
        for y in stride(from: minY, through: maxY, by: max(1, sampleHeight / 64)) {
            sample(minX, y)
            sample(maxX, y)
        }
        guard count > 0 else { return nil }

        let avgA = aSum / count
        // A transparent or semi-transparent border means there is no solid plate.
        guard avgA > 250 else { return nil }
        let avgAf = Double(avgA) / 255.0
        // Un-premultiply the averaged border colour to its true RGB.
        let bgR = Double(rSum) / Double(count) / avgAf
        let bgG = Double(gSum) / Double(count) / avgAf
        let bgB = Double(bSum) / Double(count) / avgAf

        // Reject non-uniform borders (real artwork) by checking spread against the
        // mean: if any sampled border pixel is far from the average, bail out.
        var maxDev = 0.0
        var outliers = 0
        func dev(_ x: Int, _ y: Int) {
            let i = y * bytesPerRow + x * bpp
            let a = Double(data[i + 3]) / 255.0
            guard a > 0 else { maxDev = .greatestFiniteMagnitude; return }
            let r = Double(data[i]) / 255.0 / a * 255.0
            let g = Double(data[i + 1]) / 255.0 / a * 255.0
            let b = Double(data[i + 2]) / 255.0 / a * 255.0
            let d = max(abs(r - bgR), max(abs(g - bgG), abs(b - bgB)))
            if d > 26 { outliers += 1 }
            if d > maxDev { maxDev = d }
        }
        for x in stride(from: minX, through: maxX, by: max(1, sampleWidth / 64)) {
            dev(x, minY); dev(x, maxY)
        }
        for y in stride(from: minY, through: maxY, by: max(1, sampleHeight / 64)) {
            dev(minX, y); dev(maxX, y)
        }
        // Tolerance for "the border is one flat colour". Loose enough to absorb
        // JPEG noise, tight enough to spare gradient/photographic backgrounds.
        // A few compression artifacts on an otherwise flat brand-colour edge
        // should not leave a smaller coloured box inside the channel plate.
        let chromatic = max(bgR, bgG, bgB) - min(bgR, bgG, bgB) > 48
        guard maxDev <= 26 || (maxDev.isFinite && maxDev < 100 && chromatic && outliers * 50 <= count) else { return nil }

        return PlateColor(red: bgR, green: bgG, blue: bgB)
    }

    /// Single fused full-image pass that both strips an opaque background `plate`
    /// (when one was detected) *and* measures the surviving content's bounding
    /// box, alpha-weighted luminance and mean colour. Folding removal and
    /// measurement into one loop halves the per-pixel work versus running them
    /// separately, while producing byte-for-byte identical output.
    ///
    /// Removal is a *global* soft chroma-key, not a border flood-fill: every pixel
    /// near the plate colour is cleared, with a graded edge so anti-aliased
    /// borders feather cleanly. Going global is what clears the colour trapped
    /// *inside* enclosed letter shapes (the counters of B, O, D, P, R…), which a
    /// border-connected flood-fill leaves behind as ugly solid blobs. It is safe
    /// because the plate colour and the logo's bright/coloured letters are far
    /// apart in colour space, so the letters survive intact. Measurement reads the
    /// post-removal alpha so stripped pixels and transparent margins are excluded
    /// from the tone. Operates in place on a premultiplied RGBA buffer.
    private static func stripPlateAndMeasure(
        _ data: inout [UInt8], width: Int, height: Int, bytesPerRow: Int, plate: PlateColor?
    ) -> LogoStats {
        let bpp = 4
        // `innerTol` is the squared colour distance from the plate colour treated
        // as pure background (fully transparent); `outerTol` is where a pixel
        // becomes fully opaque logo. Between them the alpha is graded.
        let innerTol = 45.0 * 45.0
        let outerTol = 120.0 * 120.0

        var stats = LogoStats()
        for y in 0..<height {
            let rowStart = y * bytesPerRow
            for x in 0..<width {
                let i = rowStart + x * bpp

                // Strip the plate first (if any) so the measurement below reads the
                // post-removal alpha.
                if let plate {
                    let oldA = Double(data[i + 3]) / 255.0
                    if oldA > 0 {
                        // Un-premultiply to straight RGB to compare against the plate.
                        let r = Double(data[i]) / 255.0 / oldA * 255.0
                        let g = Double(data[i + 1]) / 255.0 / oldA * 255.0
                        let b = Double(data[i + 2]) / 255.0 / oldA * 255.0
                        let dr = r - plate.red, dg = g - plate.green, db = b - plate.blue
                        let distSq = dr * dr + dg * dg + db * db
                        if distSq <= innerTol {
                            // Pure background: fully transparent.
                            data[i] = 0; data[i + 1] = 0; data[i + 2] = 0; data[i + 3] = 0
                        } else if distSq <= outerTol {
                            // Anti-aliased edge: feather alpha toward 0.
                            let t = (distSq - innerTol) / (outerTol - innerTol)
                            let outA = max(0.0, min(1.0, t)) * oldA
                            // Re-premultiply the original straight RGB by the new alpha.
                            data[i] = UInt8(max(0, min(255, r / 255.0 * outA * 255.0)))
                            data[i + 1] = UInt8(max(0, min(255, g / 255.0 * outA * 255.0)))
                            data[i + 2] = UInt8(max(0, min(255, b / 255.0 * outA * 255.0)))
                            data[i + 3] = UInt8(max(0, min(255, outA * 255.0)))
                        }
                        // else: logo body, leave untouched.
                    }
                }

                #if os(tvOS)
                if let rgb = stats.ink.measure(data, at: i, x: x, y: y), ShowcaseLogoContrast.isDarkInk(rgb) {
                    let af = Double(data[i + 3]) / 255.0
                    stats.darkWeight += af
                    stats.darkColorSum += rgb * af
                }
                #else
                stats.ink.measure(data, at: i, x: x, y: y)
                #endif
            }
        }
        return stats
    }
}

/// Straight (un-premultiplied) RGB of a detected solid background plate, 0…255
/// per channel.
private struct PlateColor {
    let red: Double
    let green: Double
    let blue: Double
}

/// Accumulated content bounds + alpha-weighted tone produced by the fused
/// strip/measure pass. `weight` is the summed alpha of measured pixels (the
/// alpha-weighted opaque area).
private struct LogoStats {
    var ink = LogoInk()
    #if os(tvOS)
    var darkWeight = 0.0
    var darkColorSum = SIMD3<Double>(repeating: 0)
    #endif
}

/// Samples the effective colour of the hero artwork behind the logo, so the
/// caller can decide whether the logo needs a contrast halo. Fully keyless and
/// on-device: it just downsamples the same backdrop image and averages the
/// left-of-centre band where the logo sits. Returns `nil` when no candidate URL
/// yields a decodable image (the caller then keeps the halo on, to be safe).
public enum HeroBackgroundSampler {
    /// Uses an already-displayed bitmap; never requests another image or resolution.
    public static func sample(
        artwork: FirstPaintArtwork,
        region: CGRect = CGRect(x: 0.0, y: 0.28, width: 0.5, height: 0.40)
    ) async -> HeroBackgroundSample? {
        await Cache.shared.sample(artwork.reference, region: region, variant: artwork.variant, image: artwork.image)
    }

    /// Mean colour + luminance of `region` (normalized, origin top-left) across
    /// the first decodable URL in `urls`. `region` defaults to the left-of-centre
    /// vertical mid-band, which is where the hero's leading-aligned logo renders.
    public static func sample(
        urls: [URL],
        region: CGRect = CGRect(x: 0.0, y: 0.28, width: 0.5, height: 0.40)
    ) async -> HeroBackgroundSample? {
        await sample(
            references: urls.map(ArtworkReference.remote),
            region: region
        )
    }

    /// Samples ordered references through the same decoded-art cache used by the
    /// hero. Network reference keys remain path-free.
    /// - Parameter variant: which decoded size to sample. Defaults to the hero
    ///   backdrop. A **card** should pass the variant it is already displaying, so
    ///   the sample reads an image that is by definition already decoded and
    ///   resident rather than commissioning a larger one.
    public static func sample(
        references: [ArtworkReference],
        region: CGRect = CGRect(x: 0.0, y: 0.28, width: 0.5, height: 0.40),
        variant: ArtworkImageVariant = .heroBackdrop
    ) async -> HeroBackgroundSample? {
        for reference in references {
            if let sample = await Cache.shared.sample(reference, region: region, variant: variant) {
                return sample
            }
        }
        return nil
    }

    /// Memoizes backdrop samples by URL + region. The downsample is cheap per
    /// call but a hero can re-resolve its sample on every appearance / scheme
    /// change, and several detail views can request the same backdrop while
    /// scrolling. Caching the (small, value-type) result — and coalescing
    /// concurrent requests onto one in-flight task that runs off the main actor —
    /// removes that repeated decode/downsample work. A small LRU bound keeps
    /// memory flat across a large library.
    private actor Cache {
        static let shared = Cache()

        private var entries: [String: HeroBackgroundSample] = [:]
        private var order: [String] = []
        private var inFlight: [String: Task<HeroBackgroundSample?, Never>] = [:]
        private let capacity = 32

        func sample(
            _ reference: ArtworkReference,
            region: CGRect,
            variant: ArtworkImageVariant,
            image: UIImage? = nil
        ) async -> HeroBackgroundSample? {
            let source = image.map { "displayed:\(ObjectIdentifier($0))" } ?? "requested"
            let key = "\(source)|\(reference.privacySafeIdentity)|\(region.minX),\(region.minY),\(region.width),\(region.height)|\(variant.rawValue)"
            if let hit = entries[key] {
                promote(key)
                return hit
            }
            if let running = inFlight[key] {
                return await running.value
            }
            let task = Task.detached(priority: .utility) {
                if let image { return HeroBackgroundSampler.sampleImage(image, region: region) }
                return await HeroBackgroundSampler.sampleOne(reference, region: region, variant: variant)
            }
            inFlight[key] = task
            let result = await task.value
            inFlight.removeValue(forKey: key)
            if let result {
                store(result, key: key)
            }
            return result
        }

        private func store(_ value: HeroBackgroundSample, key: String) {
            if entries[key] == nil { order.append(key) }
            entries[key] = value
            while order.count > capacity {
                let evicted = order.removeFirst()
                entries.removeValue(forKey: evicted)
            }
        }

        private func promote(_ key: String) {
            guard let idx = order.firstIndex(of: key) else { return }
            order.remove(at: idx)
            order.append(key)
        }
    }

    private static func sampleOne(
        _ reference: ArtworkReference,
        region: CGRect,
        variant: ArtworkImageVariant
    ) async -> HeroBackgroundSample? {
        guard let image = await ArtworkImageCache.shared.image(for: reference, variant: variant) else { return nil }
        return sampleImage(image, region: region)
    }

    private static func sampleImage(_ image: UIImage, region: CGRect) -> HeroBackgroundSample? {
        image.cgImage.flatMap { ArtworkToneSampler.background($0, region: region) }
    }
}
#endif
#endif

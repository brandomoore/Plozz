#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreNetworking
import MetadataKit
import SharedRendering
#if canImport(UIKit)
import UIKit
#endif

public enum HeroLogoPresentationPolicy: Sendable, Equatable {
    case whenReady
    case whenResolved
    case detailEntrance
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

public enum HeroLogoHaloStyle: Sendable {
    case standard
    case gentle
    case showcase
}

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

public struct HeroLogoArtwork<TextFallback: View>: View {
    @Environment(\.openingHeroLogo) private var openingLogo
    @Environment(\.plozzArtworkSettings) private var artworkSettings
    #if canImport(UIKit)
    @Environment(\.heroArtworkDisplayReporter) private var artworkReporter
    #endif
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
        if artworkSettings.usesPlainTextTitles {
            textFallback()
                .preference(key: SettledDetailTitleID.self, value: presentationPolicy == .detailEntrance ? displayedArtworkID : nil)
                .onChange(of: artworkReporter?.identity, initial: true) { _, _ in
                    if let displayedArtworkID { artworkReporter?.publishLogo(nil, itemID: displayedArtworkID) }
                }
        } else {
            wordmark
        }
        #else
        textFallback()
        #endif
    }

    #if canImport(UIKit)
    private var wordmark: some View {
        ArtworkPolicyReader(policy: nil) { policy, sourceReady in
            let references = RefreshedArtwork.shared.resolve(self.references)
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
    }
    #endif
}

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

public struct SettledDetailTitleID: PreferenceKey {
    public static let defaultValue: String? = nil
    public static func reduce(value: inout String?, nextValue: () -> String?) {
        value = nextValue() ?? value
    }
}

@MainActor
enum HeroLogoMemo {
    struct Key: Hashable {
        let references: [String]
        let fallback: HeroLogoFallback.Identity?
        let prefersOnlineArtwork: Bool
        let providerPolicyIdentity: String
        let displayIdentity: ArtworkDisplayIdentity

        func canRetainImage(from previous: Self) -> Bool {
            if self == previous { return true }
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
    @State private var resolvedKey: HeroLogoMemo.Key?
    @State private var pendingFade: UUID?

    var body: some View {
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

    /// A resizable image with aspect fit still accepts the full proposed frame. Compute the
    /// fitted size to avoid variable empty space around wordmarks.
    private func fittedSize(for processed: ProcessedLogo) -> CGSize {
        HeroLogoFit.fittedSize(
            for: processed.image.size,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
            coverage: processed.coverage,
            constrainsToBounds: constrainsToBounds
        )
    }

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

    private var taskKey: HeroLogoMemo.Key {
        HeroLogoMemo.key(
            for: references, fallback: asyncFallbackURL,
            prefersOnlineArtwork: prefersOnlineArtwork,
            providerPolicyIdentity: providerPolicyIdentity
        )
    }

    private func resolve() async {
        let startedAt = ProcessInfo.processInfo.systemUptime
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
        if HeroLogoMemo.preview(for: key, visit: detailVisit, awaitingSource: false) != nil { return }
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

    static func analyze(
        _ prepared: PreparedLogo,
        backgroundSample: HeroBackgroundSample?,
        halosWhenUnmeasured: Bool = true
    ) -> ProcessedLogo {
        let isDark = prepared.luminance < 0.5
        let tone = ResolvedLogoTone(luminance: prepared.luminance, coverage: prepared.coverage,
                                    red: prepared.red, green: prepared.green, blue: prepared.blue)

        let needsHalo = backgroundSample.map { tone.needsHeroHalo(on: $0) } ?? halosWhenUnmeasured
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
/// `@unchecked Sendable`: an immutable value whose only reference type is a
public struct HeroUIKitLogo: @unchecked Sendable {
    public let image: UIImage
    public let isMonochrome: Bool
    public let needsHalo: Bool
    public let isDark: Bool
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

public enum HeroLogoPreloader {
    public static func cachedCardWordmark(for item: MediaItem, over background: ArtworkReference) async -> UIImage? {
        guard !item.isPersonalVideo, !PosterCardPresentation.titleBearingArtwork(for: item).contains(background),
              let prepared = await HeroLogoPipeline.shared.cachedLogo(for: item.artworkReferences(for: .logo))
        else { return nil }
        let logo = HeroLogoAnalysis.analyze(prepared, backgroundSample: nil)
        return logo.isMonochrome ? logo.image.withTintColor(.white, renderingMode: .alwaysOriginal) : logo.image
    }

    public static func imageForDownload(
        references: [ArtworkReference], fallback: @escaping @Sendable () async -> URL?,
        prefersOnlineArtwork: Bool
    ) async -> UIImage? {
        await loadPreparedHeroLogo(
            references: references, asyncFallbackURL: fallback, priority: .background,
            prefersOnlineArtwork: prefersOnlineArtwork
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
        guard !policy.settings.usesPlainTextTitles else { return }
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
            priority: .background, prefersOnlineArtwork: policy.prefersOnlineArtwork
        ), !Task.isCancelled else { return }
        HeroLogoMemo.store(HeroLogoAnalysis.analyze(prepared, backgroundSample: nil), for: key, visit: visit)
    }
}

private func loadPreparedHeroLogo(
    references: [ArtworkReference],
    asyncFallbackURL: (@Sendable () async -> URL?)?,
    priority: TaskPriority,
    prefersOnlineArtwork: Bool = false
) async -> PreparedLogo? {
    let selected: LogoResolver.Selection<PreparedLogo>? = await LogoResolver.resolve(
        library: references, prefersOnline: prefersOnlineArtwork, online: asyncFallbackURL
    ) { reference in
        guard let logo = await HeroLogoPipeline.shared.preparedLogo(for: reference, priority: priority),
              logo.image.size.height > 0 else { return .unavailable }
        return .ready(logo)
    }
    return selected?.logo
}

/// Marked `@unchecked Sendable`: it is an immutable value whose only reference
struct PreparedLogo: @unchecked Sendable {
    let image: UIImage
    let luminance: Double
    let red: Double
    let green: Double
    let blue: Double
    /// Coverage is the alpha-weighted opaque fraction from 0 to 1. Near 1 can mean a solid
    /// background remains, so recoloring would tint the entire rectangle.
    let coverage: Double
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

struct ProcessedLogo {
    let image: UIImage
    let isDark: Bool
    let needsHalo: Bool
    let isMonochrome: Bool
    let coverage: Double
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

    static func decodeAndPrepare(_ data: Data) -> PreparedLogo? {
        let image = ArtworkImageCache.downsample(data, maxPixelSize: 900) ?? UIImage(data: data)
        return image?.preparedAsHeroLogo()
    }
}

private extension UIImage {
    internal func preparedAsHeroLogo() -> PreparedLogo? {
        guard let cg = cgImage, cg.width > 0, cg.height > 0 else {
            return PreparedLogo(image: self, luminance: 0.0)
        }
        guard cg.width <= 8_000_000 / cg.height else { return PreparedLogo(image: self, luminance: 0) }
        guard let prepared = HeroLogoBitmap.prepare(cg) else { return nil }
        let tone = prepared.tone
        var variant: ShowcaseLogoContrast?
        #if os(tvOS)
        if let contrast = prepared.showcaseContrast {
            variant = ShowcaseLogoContrast(
                image: UIImage(cgImage: contrast.image, scale: scale, orientation: imageOrientation),
                originalDarkInk: contrast.originalDarkInk, liftedDarkInk: contrast.liftedDarkInk
            )
        }
        #endif
        return PreparedLogo(
            image: UIImage(cgImage: prepared.image, scale: scale, orientation: imageOrientation),
            luminance: tone.luminance, red: tone.red, green: tone.green, blue: tone.blue,
            coverage: tone.coverage, brightInk: tone.brightInk, backgroundPlate: tone.backgroundPlate,
            showcaseContrast: variant
        )
    }
}

public enum HeroBackgroundSampler {
    public static func sample(
        artwork: FirstPaintArtwork,
        region: CGRect = CGRect(x: 0.0, y: 0.28, width: 0.5, height: 0.40)
    ) async -> HeroBackgroundSample? {
        await Cache.shared.sample(artwork.reference, region: region, variant: artwork.variant, image: artwork.image)
    }

    /// Supply the sampling region in normalized coordinates with the origin at the top left.
    public static func sample(
        urls: [URL],
        region: CGRect = CGRect(x: 0.0, y: 0.28, width: 0.5, height: 0.40)
    ) async -> HeroBackgroundSample? {
        await sample(
            references: urls.map(ArtworkReference.remote),
            region: region
        )
    }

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

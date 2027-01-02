#if os(macOS)
import CoreModels
import CoreNetworking
import HomeBrowseKit
import MetadataKit
import RatingsService
import SharedRendering
import SwiftUI
import TrackerRuntime

extension Array where Element == ArtworkReference {
    var uniqueArtwork: [ArtworkReference] {
        guard count > 1 else { return self }
        var seen = Set<ArtworkReference>()
        return filter { seen.insert($0).inserted }
    }
}

struct MacArtworkPreferences: View {
    @Bindable var cards: CardStyleSettingsModel
    @State var expanded: Bool

    static let areas = ArtworkArea.tabletAndDesktop

    var body: some View {
        MacSettingsSection(title: "Artwork", systemImage: "photo") {
            Picker("Artwork sources", selection: Binding(
                get: { cards.artwork.selectedPreset },
                set: { if let value = $0 { cards.artwork.applyPreset(value) } }
            )) {
                if cards.artwork.selectedPreset == nil { Text("Custom").tag(nil as ArtworkPreference?) }
                ForEach(ArtworkPreference.allCases) { Text($0.displayName).tag(Optional($0)) }
            }.macSetting("artwork-preset")
            Toggle("Replace logos with plain text titles", isOn: $cards.artwork.usesPlainTextTitles)
                .macSetting("plain-text-titles")
            Toggle("Generate thumbnails for Personal Videos", isOn: $cards.artwork.generatesVideoPreviews)
                .macSetting("personal-video-previews")
            DisclosureGroup("Customize artwork", isExpanded: $expanded) {
                ForEach(Self.areas) { area in
                    Picker(area.displayName, selection: Binding(
                        get: { cards.artwork.override(for: area) },
                        set: { cards.artwork.setOverride($0, for: area) }
                    )) {
                        ForEach([ArtworkOverride.automatic] + area.customizationChoices) { Text($0.displayName).tag($0) }
                    }.macSetting("artwork-view-\(area.rawValue)")
                }
            }
        }
    }
}

extension MacMetadataRuntime {
    func mayEnrich(_ item: MediaItem, in session: MacSession) -> Bool {
        item.locallyValidatedPlayableSource && !item.providerIDs.isEmpty && mayResolveArtwork(item, in: session)
    }

    fileprivate func mayResolveArtwork(_ item: MediaItem, in session: MacSession) -> Bool {
        guard acceptsOnlineLookups, !OfflineMode.shared.isEnabled, !session.switchingProfile,
              session.activeProfile?.isKids == false, let root = session.library, root.active,
              !item.isPersonalVideo, !item.isExtra, !item.isTrailer, item.allowsTitleBasedMetadataMatching,
              !item.opensExternalSource else { return false }
        if let account = item.sourceAccountID {
            guard root.source(account)?.active == true,
                  root.discoveryScope.allows(accountID: account, libraryID: item.libraryID) else { return false }
        }
        if item.locallyValidatedPlayableSource { return item.sourceAccountID != nil }

        guard item.watchlistAliasID != nil, item.isNotInLibraryDiscovery, root.universal != nil,
              item.kind == .movie || item.kind == .series else { return false }
        return !item.providerIDs.isEmpty || MediaAliasWeakEvidence(kind: item.kind, title: item.title, year: item.productionYear) != nil
    }

    func onlineArtwork(for item: MediaItem, placements: [ArtworkPlacement], language: String,
                       session: MacSession, area: ArtworkArea? = nil, prefersPortraitHero: Bool = false) async -> URL? {
        guard item.supportsExternalArtworkLookup, let root = session.library,
              let owner = root.source(item.sourceAccountID) else { return nil }
        let revision = lookupRevision
        func authorized() -> Bool {
            guard !Task.isCancelled, revision == lookupRevision, session.library === root,
                  root.source(item.sourceAccountID) === owner, mayResolveArtwork(item, in: session),
                  owner.authorized else { return false }
            if item.locallyValidatedPlayableSource { return true }
            guard let tracker = root.universal, tracker.authorized,
                  tracker.universalWatchlist.activeProfileID == session.profileID else { return false }
            return tracker.universalWatchlistMembership(item)
        }
        guard authorized() else { return nil }
        let policy = providers.settings.artworkPolicyIdentity
        let url: URL?
        if prefersPortraitHero {
            url = await artwork.portraitHeroArtworkURL(for: item, language: language)
        } else if let placement = placements.first, placements.count == 1,
           (area == .home && placement == .homeHero) || (area == .details && placement == .detailBackdrop) {
            url = await artwork.heroArtworkURL(for: item, placement: placement, language: language)
        } else {
            url = await artwork.artworkURL(for: item, placements: placements, language: language)
        }
        return authorized() && providers.settings.artworkPolicyIdentity == policy ? url : nil
    }

    func schedule(for series: MediaItem, in session: MacSession) async -> SeriesScheduleRecord? {
        guard series.kind == .series, mayEnrich(series, in: session) else { return nil }
        let record = await schedules.refresh(MetadataQuery(series).seriesScoped, tier: .foregroundFill)
        return !Task.isCancelled && mayEnrich(series, in: session) ? record : nil
    }

    func enrich(_ item: MediaItem, owner: MacLibrary, session: MacSession, language: String,
                onText: @escaping (MediaItem) -> Void = { _ in },
                onCredits: @escaping (MediaItem) -> Void = { _ in }) async -> MediaItem {
        guard owner.authorized, session.library?.source(owner.account.id) === owner, owner.viewer === session.viewer,
              !session.switchingProfile, !OfflineMode.shared.isEnabled, !item.isPersonalVideo,
              item.locallyValidatedPlayableSource, owner.account.id == item.sourceAccountID else { return item }
        var result = item
        let policy = providers.settings
        let revision = lookupRevision
        let isCurrent = {
            !Task.isCancelled && session.library?.source(owner.account.id) === owner
                && revision == self.lookupRevision && self.providers.settings == policy
                && self.mayEnrich(item, in: session) && owner.authorized
        }
        async let credits = credits(for: item, language: language, isCurrent: isCurrent, show: onCredits)
        async let facts = facts(for: item, language: language, isCurrent: isCurrent, show: onText)
        if !item.usesProviderRatings, let server = owner.provider as? any ServerRatingsProviding {
            do {
                if let scores = try await server.serverRatings(for: item) {
                    result.usesProviderRatings = true
                    result.ratings = scores
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError),
                      (error as? AppError)?.interruptsAccountReads != true else { return item }
                PlozzLog.networking.error("Unable to read server-provided rating metadata.")
            }
        }
        guard !Task.isCancelled, mayEnrich(item, in: session), owner.authorized,
              session.library?.source(owner.account.id) === owner else { return result }
        if !result.usesProviderRatings {
            let external = await ratingProvider(for: owner).ratings(for: item)
            result.ratings = item.ratings.mergedWithAuthoritative(external)
        }
        let people = await credits, metadata = await facts
        guard isCurrent() else { return item }
        result = DetailMetadataResolver.applying(people, to: result)
        return DetailMetadataResolver.applying(metadata, to: result, refreshExternalText: true)
    }

    private func credits(for item: MediaItem, language: String, isCurrent: () -> Bool,
                         show: (MediaItem) -> Void) async -> MetadataEnrichment {
        guard isCurrent() else { show(item); return MetadataEnrichment() }
        let credits = await details.credits(for: item, language: language)
        if isCurrent() { show(DetailMetadataResolver.applying(credits, to: item)) }
        return credits
    }

    private func facts(for item: MediaItem, language: String, isCurrent: () -> Bool,
                       show: (MediaItem) -> Void) async -> MetadataEnrichment {
        guard isCurrent() else { return MetadataEnrichment() }
        let facts = await details.facts(for: item, language: language)
        if isCurrent() { show(DetailMetadataResolver.applying(facts, to: item, refreshExternalText: true)) }
        return facts
    }

}

extension EnvironmentValues {
    @Entry var macArtworkSelectionPending = false
    @Entry var macOpenHomeHero: (@MainActor (MediaItem, MacHeroOpening) -> Void)?
    @Entry var macOpeningHero: MacHeroOpening?
}

struct MacHeroPicture {
    let bitmap: CGImage
    let reference: ArtworkReference
    var image: Image { Image(decorative: bitmap, scale: 1) }

    init?(_ bitmap: CGImage?, _ reference: ArtworkReference?) {
        guard let bitmap, let reference else { return nil }
        self.bitmap = bitmap
        self.reference = reference
    }
}

struct MacHeroOpening {
    let seed: MacHeroSeed?

    @MainActor init(_ picture: MacHeroPicture?, item: MediaItem, session: MacSession, locale: Locale) {
        seed = MacHeroSeed(picture, slide: item, session: session, locale: locale)
    }
}

struct MacHeroSeed {
    private let picture: MacHeroPicture
    private let subject: String
    private let itemID: String
    private let kind: MediaItemKind
    private let account: String?
    private let libraryID: String?
    private let profile: String
    private let owner: UUID
    private let preference: ArtworkPreference
    private let policy: String
    private let revision: Int
    private let artworkRevision: UUID?
    private let locale: Locale

    @MainActor fileprivate init?(_ picture: MacHeroPicture?, slide: MediaItem, session: MacSession, locale: Locale) {
        guard let picture, picture.bitmap.width > picture.bitmap.height,
              let root = session.library, let source = root.source(slide.sourceAccountID) else { return nil }
        let item: MediaItem
        switch slide.kind {
        case .movie, .series, .season:
            item = slide
        case .episode:
            guard slide.locallyValidatedPlayableSource, !session.spoilers.shouldHideThumbnail(for: slide),
                  slide.protectedSeriesArtworkReferences().contains(picture.reference),
                  let parent = SeriesEpisodeEntry.parent(for: slide, originAccountID: source.account.id) else { return nil }
            item = parent.taggingLibrary(slide.libraryID)
        default:
            return nil
        }
        self.picture = picture
        subject = item.stablePresentationID
        itemID = item.id
        kind = item.kind
        account = item.sourceAccountID
        libraryID = item.libraryID
        profile = session.profileID
        owner = source.artwork.id
        preference = root.cards.artwork.preference(in: .home)
        policy = session.metadata.providers.settings.artworkPolicyIdentity
        revision = session.metadata.lookupRevision
        artworkRevision = root.artwork.refreshed.revision(for: subject)
        self.locale = locale
        guard image(for: item, session: session, locale: locale) != nil else { return nil }
    }

    @MainActor func image(for item: MediaItem, session: MacSession, locale: Locale) -> MacHeroPicture? {
        guard subject == item.stablePresentationID, itemID == item.id, kind == item.kind, account == item.sourceAccountID,
              !session.switchingProfile, profile == session.profileID, self.locale == locale,
              let root = session.library, root.viewer === session.viewer,
              root.artwork.refreshed.revision(for: subject) == artworkRevision,
              let source = root.source(account), source.artwork.id == owner, source.authorized,
              root.cards.artwork.preference(in: .details) == preference,
              root.cards.artwork.preference(in: .home) == preference,
              session.metadata.providers.settings.artworkPolicyIdentity == policy,
              session.metadata.lookupRevision == revision, !session.spoilers.shouldHideThumbnail(for: item)
        else { return nil }
        if item.locallyValidatedPlayableSource {
            guard libraryID == nil || item.libraryID == nil || libraryID == item.libraryID,
                  root.discoveryScope.allows(accountID: account, libraryID: item.libraryID ?? libraryID) else { return nil }
        } else if !root.permitsCatalogDetail(item) { return nil }
        switch picture.reference {
        case .networkFile(let file):
            guard root.shares?.artwork.owner(for: file, in: root) != nil else { return nil }
        case .remote(let url):
            if let lender = item.artworkSourceAccountID(for: url), lender != account { return nil }
            if let managed = AuthenticatedArtworkReference(url: url) {
                guard managed.accountID == source.account.id,
                      managed.credentialRevision == source.account.credentialRevision else { return nil }
            }
        }
        return picture
    }
}

struct MacArtworkLookup: Equatable {
    let item: String
    let account: String?
    let owner: String?
    let placements: [ArtworkPlacement]
    let prefersPortraitHero: Bool
    let policy: MetadataProviderSettings
    let revision: Int
    let locale: String
    let area: ArtworkArea
    let identifiers: [String: String]
    let title: String // l10n:content — provider title used for artwork matching
    let year: Int?
    let kind: MediaItemKind
    let seriesID: String?
    let parentTitle: String?

    @MainActor static func lookup(_ item: MediaItem, area: ArtworkArea, placements: [ArtworkPlacement],
                                  local: [ArtworkReference], session: MacSession, locale: Locale,
                                  prefersPortraitHero: Bool = false) -> Self? {
        let runtime = session.metadata
        let preferences = session.viewer?.cards.artwork ?? .default
        let seriesLogo = placements == [.logo] && MacResumeSource.usesSeriesLogo(item, in: area)
        guard placements == [.logo] || preferences.prefersOnlineArtwork(in: area, placement: placements.first) || local.isEmpty,
              seriesLogo || !session.spoilers.shouldHideThumbnail(for: item), item.supportsExternalArtworkLookup,
              runtime.mayResolveArtwork(item, in: session) else { return nil }
        return Self(item: item.stablePresentationID, account: item.sourceAccountID, owner: session.library?.contextID,
                    placements: placements, prefersPortraitHero: prefersPortraitHero, policy: runtime.providers.settings,
                    revision: runtime.lookupRevision, locale: locale.identifier, area: area,
                    identifiers: item.providerIDs, title: item.title, year: item.productionYear, kind: item.kind,
                    seriesID: item.seriesID, parentTitle: item.parentTitle)
    }
}

enum MacPreferredArtworkLoading {
    case showLibraryWhilePending
    case waitForSelection
    case skipLookup
}

struct MacPreferredArtwork<Content: View>: View {
    let item: MediaItem
    let area: ArtworkArea
    let placements: [ArtworkPlacement]
    let local: [ArtworkReference]
    var prefersPortraitHero = false
    var loading: MacPreferredArtworkLoading = .showLibraryWhilePending
    @ViewBuilder let content: ([ArtworkReference]) -> Content
    @Environment(MacSession.self) private var session
    @Environment(\.locale) private var locale
    @State private var resolved: (MacArtworkLookup, URL?)?

    var body: some View {
        let runtime = session.metadata
        let scope = loading == .skipLookup ? nil : MacArtworkLookup.lookup(
            item, area: area, placements: placements, local: local, session: session, locale: locale,
            prefersPortraitHero: prefersPortraitHero
        )
        let supplemental = resolved.flatMap { $0.0 == scope ? $0.1 : nil }
        let pending = scope != nil && resolved?.0 != scope
        let candidates = supplemental.map { url in [.remote(url)] + local.filter { $0 != .remote(url) } } ?? local
        content(loading == .skipLookup || (loading == .waitForSelection && pending) ? [] : candidates)
            .environment(\.macArtworkSelectionPending, pending)
            .task(id: scope) {
                guard let scope else { resolved = nil; return }
                let url = await runtime.onlineArtwork(for: item, placements: placements,
                                                      language: scope.locale, session: session, area: area,
                                                      prefersPortraitHero: scope.prefersPortraitHero)
                guard !Task.isCancelled else { return }
                resolved = (scope, url)
            }
    }
}
#endif

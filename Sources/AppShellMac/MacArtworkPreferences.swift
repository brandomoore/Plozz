#if os(macOS)
import CoreModels
import CoreNetworking
import MetadataKit
import RatingsService
import SharedRendering
import SwiftUI

struct MacArtworkPreferences: View {
    @Bindable var cards: CardStyleSettingsModel
    @State var expanded: Bool

    static let areas: [ArtworkArea] = [.home, .homeRows, .continueWatching, .browse, .search, .watchlist, .details]

    var body: some View {
        MacSettingsSection(title: "Artwork", systemImage: "photo") {
            Picker("Artwork sources", selection: Binding(
                get: { cards.artwork.selectedPreset },
                set: { if let value = $0 { cards.artwork.applyPreset(value) } }
            )) {
                if cards.artwork.selectedPreset == nil { Text("Custom").tag(nil as ArtworkPreference?) }
                ForEach(ArtworkPreference.allCases) { Text($0.displayName).tag(Optional($0)) }
            }.macSetting("artwork-preset")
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
        guard acceptsOnlineLookups, !OfflineMode.shared.isEnabled, !session.switchingProfile,
              session.activeProfile?.isKids == false, let root = session.library,
              !item.isPersonalVideo, !item.isExtra, !item.isTrailer, item.allowsTitleBasedMetadataMatching,
              !item.opensExternalSource, item.locallyValidatedPlayableSource,
              let account = item.sourceAccountID, root.source(account)?.active == true,
              root.discoveryScope.allows(accountID: account, libraryID: item.libraryID) else { return false }
        return !item.providerIDs.isEmpty
    }

    func enrich(_ item: MediaItem, owner: MacLibrary, session: MacSession, language: String) async -> MediaItem {
        guard owner.authorized, session.library?.source(owner.account.id) === owner, owner.viewer === session.viewer,
              !session.switchingProfile, !OfflineMode.shared.isEnabled, !item.isPersonalVideo,
              item.locallyValidatedPlayableSource, owner.account.id == item.sourceAccountID else { return item }
        var result = item
        if !item.usesProviderRatings, let scores = await serverRatings(for: item, owner: owner) {
            result.usesProviderRatings = true
            result.ratings = scores
        }
        guard !Task.isCancelled, mayEnrich(item, in: session), owner.authorized,
              session.library?.source(owner.account.id) === owner else { return result }
        async let enrichment = details.resolve(item, language: language)
        if !result.usesProviderRatings {
            let external = await ratingProvider.ratings(for: item)
            result.ratings = item.ratings.mergedWithAuthoritative(external.filter {
                switch $0.source {
                case .anilist: enrichmentConfig.isEnabled(.anilist)
                case .tmdb: enrichmentConfig.isEnabled(.tmdb)
                default: true
                }
            })
        }
        let metadata = await enrichment
        guard !Task.isCancelled, session.library?.source(owner.account.id) === owner,
              mayEnrich(item, in: session), owner.authorized else { return item }
        return DetailMetadataResolver.applying(metadata, to: result, refreshExternalText: true)
    }

    private func serverRatings(for item: MediaItem, owner: MacLibrary) async -> [ExternalRating]? {
        if let server = owner.provider as? any ServerRatingsProviding {
            do {
                if let values = try await server.serverRatings(for: item) { return values }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError),
                      (error as? AppError)?.interruptsAccountReads != true else { return nil }
                PlozzLog.networking.error("Unable to read server-provided rating metadata.")
            }
        }
        return nil
    }
}

/// Identity and policy changes must withdraw old artwork immediately, while
/// a pending online lookup always leaves the library image in place.
struct MacPreferredArtwork<Content: View>: View {
    let item: MediaItem
    let area: ArtworkArea
    let placements: [ArtworkPlacement]
    let local: [URL]
    @ViewBuilder let content: ([URL]) -> Content
    @Environment(MacSession.self) private var session
    @Environment(\.locale) private var locale
    private struct Scope: Equatable {
        let item: String
        let owner: String?
        let placements: [ArtworkPlacement]
        let policy: MetadataProviderSettings
        let revision: Int
        let locale: String
        let area: ArtworkArea
        let identifiers: [String: String]
    }
    @State private var resolved: (Scope, URL)?

    var body: some View {
        let runtime = session.metadata
        let preferences = session.viewer?.cards.artwork ?? .default
        let preferred = preferences.prefersOnlineArtwork(in: area, placement: placements.first)
        let eligible = (preferred || local.isEmpty) && !session.spoilers.shouldHideThumbnail(for: item)
            && item.supportsExternalArtworkLookup && runtime.mayEnrich(item, in: session)
        let scope = eligible ? Scope(item: item.stablePresentationID, owner: session.library?.contextID,
                                     placements: placements, policy: runtime.providers.settings,
                                     revision: runtime.credentialRevision, locale: locale.identifier, area: area,
                                     identifiers: item.providerIDs) : nil
        let supplemental = resolved.flatMap { $0.0 == scope ? $0.1 : nil }
        content(supplemental.map { url in [url] + local.filter { $0 != url } } ?? local)
            .task(id: scope) {
                guard let scope, let root = session.library, let owner = root.source(item.sourceAccountID),
                      owner.authorized else { resolved = nil; return }
                guard let url = await runtime.artwork.artworkURL(for: item, placements: placements, language: scope.locale),
                      !Task.isCancelled, session.library === root, owner.authorized,
                      runtime.mayEnrich(item, in: session) else { return }
                resolved = (scope, url)
            }
    }
}
#endif

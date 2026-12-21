#if os(macOS)
import CoreModels
import CoreNetworking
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
        item.locallyValidatedPlayableSource && mayResolveArtwork(item, in: session)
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
        if item.locallyValidatedPlayableSource { return item.sourceAccountID != nil && !item.providerIDs.isEmpty }

        // Saved catalog titles have an alias, not necessarily a library account or playback ID.
        guard item.watchlistAliasID != nil, item.isNotInLibraryDiscovery, root.universal != nil,
              item.kind == .movie || item.kind == .series else { return false }
        return !item.providerIDs.isEmpty || MediaAliasWeakEvidence(kind: item.kind, title: item.title, year: item.productionYear) != nil
    }

    func onlineArtwork(for item: MediaItem, placements: [ArtworkPlacement], language: String,
                       session: MacSession) async -> URL? {
        guard item.supportsExternalArtworkLookup, let root = session.library,
              let owner = root.source(item.sourceAccountID) else { return nil }
        let revision = credentialRevision
        func authorized() -> Bool {
            guard !Task.isCancelled, revision == credentialRevision, session.library === root,
                  root.source(item.sourceAccountID) === owner, mayResolveArtwork(item, in: session),
                  owner.authorized else { return false }
            if item.locallyValidatedPlayableSource { return true }
            guard let tracker = root.universal, tracker.authorized,
                  tracker.universalWatchlist.activeProfileID == session.profileID else { return false }
            return tracker.universalWatchlistMembership(item)
        }
        guard authorized() else { return nil }
        let url = await artwork.artworkURL(for: item, placements: placements, language: language)
        return authorized() ? url : nil
    }

    func enrich(_ item: MediaItem, owner: MacLibrary, session: MacSession, language: String) async -> MediaItem {
        guard owner.authorized, session.library?.source(owner.account.id) === owner, owner.viewer === session.viewer,
              !session.switchingProfile, !OfflineMode.shared.isEnabled, !item.isPersonalVideo,
              item.locallyValidatedPlayableSource, owner.account.id == item.sourceAccountID else { return item }
        var result = item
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
        let policy = providers.settings
        let revision = credentialRevision
        async let enrichment = details.resolve(item, language: language)
        if !result.usesProviderRatings {
            let external = await ratingProvider(for: owner).ratings(for: item)
            result.ratings = item.ratings.mergedWithAuthoritative(external)
        }
        let metadata = await enrichment
        guard !Task.isCancelled, session.library?.source(owner.account.id) === owner,
              revision == credentialRevision, providers.settings == policy,
              mayEnrich(item, in: session), owner.authorized else { return item }
        return DetailMetadataResolver.applying(metadata, to: result, refreshExternalText: true)
    }

}

extension EnvironmentValues {
    @Entry var macArtworkSelectionPending = false
}

struct MacArtworkLookup: Equatable {
    let item: String
    let account: String?
    let owner: String?
    let placements: [ArtworkPlacement]
    let policy: MetadataProviderSettings
    let revision: Int
    let locale: String
    let area: ArtworkArea
    let identifiers: [String: String]
    let title: String // l10n:content — provider title used for artwork matching
    let year: Int?
    let kind: MediaItemKind

    @MainActor static func lookup(_ item: MediaItem, area: ArtworkArea, placements: [ArtworkPlacement],
                                  local: [ArtworkReference], session: MacSession, locale: Locale) -> Self? {
        let runtime = session.metadata
        let preferences = session.viewer?.cards.artwork ?? .default
        guard preferences.prefersOnlineArtwork(in: area, placement: placements.first) || local.isEmpty,
              !session.spoilers.shouldHideThumbnail(for: item), item.supportsExternalArtworkLookup,
              runtime.mayResolveArtwork(item, in: session) else { return nil }
        return Self(item: item.stablePresentationID, account: item.sourceAccountID, owner: session.library?.contextID,
                    placements: placements, policy: runtime.providers.settings,
                    revision: runtime.credentialRevision, locale: locale.identifier, area: area,
                    identifiers: item.providerIDs, title: item.title, year: item.productionYear, kind: item.kind)
    }
}

struct MacPreferredArtwork<Content: View>: View {
    enum Loading {
        case showLibraryWhilePending
        case waitForSelection
        case alreadyPrepared
    }

    let item: MediaItem
    let area: ArtworkArea
    let placements: [ArtworkPlacement]
    let local: [ArtworkReference]
    var loading: Loading = .showLibraryWhilePending
    @ViewBuilder let content: ([ArtworkReference]) -> Content
    @Environment(MacSession.self) private var session
    @Environment(\.locale) private var locale
    @State private var resolved: (MacArtworkLookup, URL?)?

    var body: some View {
        let runtime = session.metadata
        let scope = loading == .alreadyPrepared ? nil : MacArtworkLookup.lookup(
            item, area: area, placements: placements, local: local, session: session, locale: locale
        )
        let supplemental = resolved.flatMap { $0.0 == scope ? $0.1 : nil }
        let pending = scope != nil && resolved?.0 != scope
        let candidates = supplemental.map { url in [.remote(url)] + local.filter { $0 != .remote(url) } } ?? local
        content(loading == .alreadyPrepared || (loading == .waitForSelection && pending) ? [] : candidates)
            .environment(\.macArtworkSelectionPending, pending)
            .task(id: scope) {
                guard let scope else { resolved = nil; return }
                let url = await runtime.onlineArtwork(for: item, placements: placements,
                                                      language: scope.locale, session: session)
                guard !Task.isCancelled else { return }
                resolved = (scope, url)
            }
    }
}
#endif

import CoreModels
import Foundation

public enum RecentSearchResult: Identifiable {
    case item(MediaItem)
    case person(SearchPerson)

    public var id: String {
        switch self {
        case .item(let item): "item:" + item.stablePresentationID
        case .person(let person): "person:" + person.id
        }
    }
}

/// Save opened destinations locally, never keystrokes, playback requests or signed artwork.
public struct RecentSearchStore {
    public struct Audience: Codable, Equatable {
        private struct Viewer: Codable, Equatable {
            let account: String
            let user: String
            let plexUser: String?
            let revision: CredentialRevision
        }
        private let viewers: [Viewer]
        private let hiddenLibraries: Set<String>
        private let kids: Bool
        private let offline: Bool
        private let discover: Bool
        private let server: SeerServerIdentity?
        private let user: Int?

        public init(accounts: [ResolvedAccount], hiddenLibraries: Set<String>, kids: Bool, offline: Bool,
                    discover: Bool, server: SeerServerIdentity?, user: Int?) {
            viewers = accounts.map {
                Viewer(account: $0.account.id, user: $0.provider.session.userID,
                       plexUser: $0.plexHomeUserID, revision: $0.account.credentialRevision)
            }.sorted { $0.account < $1.account }
            self.hiddenLibraries = hiddenLibraries
            self.kids = kids
            self.offline = offline
            self.discover = discover
            self.server = discover ? server : nil
            self.user = discover ? user : nil
        }
    }

    private struct Entry: Codable {
        let audience: Audience
        let id: String
        let destination: Destination

        var isLibraryItem: Bool {
            guard case .item(let item) = destination else { return false }
            return item.hasPlayableLibraryTarget()
        }

        func matches(_ other: Entry) -> Bool {
            guard audience == other.audience else { return false }
            if id == other.id { return true }
            guard case .item(let lhs) = destination, case .item(let rhs) = other.destination,
                  lhs.kind == rhs.kind, lhs.kind == .movie || lhs.kind == .series,
                  isLibraryItem != other.isLibraryItem,
                  MediaItemIdentity.hasStrongRetargetIdentity(lhs) else { return false }
            return MediaItemIdentity.overlaps(lhs, rhs) && !MediaItemMerger.plausiblyContradicts(lhs, rhs)
        }
    }

    private enum Destination: Codable {
        case item(MediaItem)
        case person(MediaPerson, String?, SearchPersonSources, String?)
    }

    private let defaults: UserDefaults
    private let key: String
    private let audience: Audience
    private let accounts: [ResolvedAccount]

    public init(namespace: String?, audience: Audience, accounts: [ResolvedAccount], defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = SettingsKey.scoped("com.plozz.search.recentSelections", namespace: namespace)
        self.audience = audience
        self.accounts = accounts
    }

    public func results() throws -> [RecentSearchResult] {
        try entries().filter { $0.audience == audience }.map {
            switch $0.destination {
            case .item(var item):
                func restored(_ url: URL?) -> URL? {
                    artwork(url, owner: url.flatMap(item.artworkSourceAccountID(for:)) ?? item.sourceAccountID)
                }
                item.posterURL = restored(item.posterURL)
                item.seriesPosterURL = restored(item.seriesPosterURL)
                item.artworkSelections = item.artworkSelections.map {
                    ArtworkSelection(placement: $0.placement, references: $0.references.compactMap {
                        if case let .remote(url) = $0 { return restored(url).map(ArtworkReference.remote) }
                        return $0
                    })
                }
                return .item(item)
            case let .person(saved, account, sources, credit):
                var person = saved
                person.imageURL = artwork(person.imageURL, owner: account)
                return .person(SearchPerson(restoring: person, accountID: account, sources: sources, credit: credit))
            }
        }
    }

    public func record(_ result: RecentSearchResult) throws {
        let destination: Destination
        switch result {
        case .item(let item): destination = .item(Self.seed(item))
        case .person(let hit):
            var person = hit.person
            person.imageURL = SyncURLSanitizer.sanitize(person.imageURL)
            var sources = hit.sources
            sources.knownFor = sources.knownFor.map(Self.seed)
            destination = .person(person, hit.accountID, sources, hit.distinguishingCredit)
        }
        let saved = try entries(adding: Entry(audience: audience, id: result.id, destination: destination))
        defaults.set(try JSONEncoder().encode(Array(saved.prefix(20))), forKey: key)
    }

    public func clear() { defaults.removeObject(forKey: key) }

    private func entries(adding selection: Entry? = nil) throws -> [Entry] {
        var recent = selection.map { [$0] } ?? []
        guard let data = defaults.data(forKey: key) else { return recent }
        // Older histories can already contain both routes. Keep the most recent
        // position but use the library destination instead of a stale request.
        for entry in try JSONDecoder().decode([Entry].self, from: data) {
            if entry.audience == audience, let index = recent.firstIndex(where: { $0.matches(entry) }) {
                if entry.isLibraryItem && !recent[index].isLibraryItem { recent[index] = entry }
            } else {
                recent.append(entry)
            }
        }
        return recent
    }

    private func artwork(_ url: URL?, owner: String?) -> URL? {
        guard let url, let provider = accounts.first(where: { $0.account.id == owner })?.provider,
              provider.ownsPersistedImageURL(url) else { return url }
        return provider.reauthenticatedImageURL(url, maxWidth: nil)
    }

    /// Whitelist presentation and route fields; do not archive the provider's full detail response.
    private static func seed(_ item: MediaItem) -> MediaItem {
        let safe = item.sanitizingArtworkCredentials()
        return MediaItem(id: safe.id, title: safe.title, kind: safe.kind, isPersonalVideo: safe.isPersonalVideo,
                         watchlistAliasID: safe.watchlistAliasID, parentTitle: safe.parentTitle,
                         seasonNumber: safe.seasonNumber, episodeNumber: safe.episodeNumber,
                         productionYear: safe.productionYear, seriesID: safe.seriesID, seasonID: safe.seasonID,
                         isPlayed: safe.isPlayed, hasBeenPlayed: safe.hasBeenPlayed,
                         posterURL: safe.posterURL, seriesPosterURL: safe.seriesPosterURL,
                         providerIDs: safe.providerIDs, allowsTitleBasedMetadataMatching: safe.allowsTitleBasedMetadataMatching,
                         artworkSelections: safe.artworkSelections, availability: safe.availability,
                         locallyValidatedPlayableSource: safe.locallyValidatedPlayableSource,
                         sourceAccountID: safe.sourceAccountID, artworkSourceAccountIDsByURL: safe.artworkSourceAccountIDsByURL,
                         libraryID: safe.libraryID, edition: safe.edition, isMergedTitle: safe.isMergedTitle,
                         sources: safe.sources.map { .init(accountID: $0.accountID, itemID: $0.itemID,
                                                           libraryID: $0.libraryID, kind: $0.kind, edition: $0.edition) })
    }
}

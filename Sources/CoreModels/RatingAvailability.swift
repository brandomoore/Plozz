import Foundation

public enum RatingCategory: String, CaseIterable, Sendable {
    case movies, shows, anime

    public init(kind: MediaItemKind, isAnime: Bool) {
        if isAnime { self = .anime }
        else if [.series, .season, .episode].contains(kind) { self = .shows }
        else { self = .movies }
    }
}

public extension MediaItem {
    // Artwork routing accepts weaker hints than hero credits and rating selection.
    var isAnimeForPresentation: Bool {
        if genres.contains(where: {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare("Anime") == .orderedSame
        }) { return true }
        let ids = [providerID(.aniList), providerID(.myAnimeList), providerID(.aniDB)]
        return ids.compactMap { $0 }.count >= (kind == .movie || kind == .video ? 2 : 1)
    }
}

public struct RatingProviderID: Hashable, Sendable {
    public static let myAnimeList = RatingProviderID(.provider, service: "myanimelist")
    public let source: RatingSource
    public let key: String
    var isAnimeOnly: Bool { source.isAnimeOnly || self == .myAnimeList }

    public init(_ source: RatingSource, service: String? = nil) {
        self.source = source
        if source == .provider, let service {
            key = "provider:" + service
        } else {
            key = source.rawValue
        }
    }

    public init(_ rating: ExternalRating) {
        if rating.source == .provider, let service = rating.providerDisplay?.sourceID,
           RatingServiceSource(service).family == "myanimelist" {
            self = .myAnimeList
        } else {
            self.init(rating.source, service: rating.providerDisplay?.sourceID)
        }
    }
}

/// Positive observations only. Neither a sparse title nor a failed request proves absence.
public struct RatingAvailability: Sendable {
    public private(set) var names: [RatingProviderID: String] = [.myAnimeList: RatingServiceSource("myanimelist").name]
    public private(set) var servers: [RatingCategory: Set<String>] = [:]
    public private(set) var coverage: [RatingCategory: [RatingProviderID: Set<String>]] = [:]
    public private(set) var incomplete = false
    public private(set) var onlineProviders: Set<RatingProviderID> = []

    public init() {}

    public func providers(for category: RatingCategory, settings: DetailPageSettings) -> [RatingProviderID] {
        let known = settings.orderedSources.filter { $0 != .provider }.map { RatingProviderID($0) }
        let providers = known + names.keys.filter { $0.source == .provider }
        return settings.orderedProviders(providers.filter { !$0.isAnimeOnly || category == .anime })
    }

    public func includingOnline(_ providers: [RatingProviderID: String]) -> Self {
        var result = self
        result.names.merge(providers) { existing, _ in existing }
        result.onlineProviders.formUnion(providers.keys)
        return result
    }

    public func found(_ id: RatingProviderID, category: RatingCategory, online: Set<RatingSource>) -> Bool {
        online.contains(id.source) || onlineProviders.contains(id) || coverage[category]?[id] != nil
    }

    package static var unavailableExplanation: LocalizedStringResource {
        "To see these ratings, connect a server or tracker that provides them."
    }

    public static func preview(_ ids: [RatingProviderID], names: [RatingProviderID: String]) -> [ExternalRating] {
        ids.map { id in
            var rating = ExternalRating(source: id.source, value: 8, scale: .outOfTen)
            switch id.source {
            case .rottenTomatoes, .rottenTomatoesAudience, .critic, .anilist:
                rating = .init(source: id.source, value: 80, scale: .percent)
            case .metacritic:
                rating = .init(source: id.source, value: 80, scale: .outOfHundred)
            case .letterboxd:
                rating = .init(source: id.source, value: 4, scale: .outOfFive)
            case .provider:
                rating = .init(source: id.source, value: 80, scale: .outOfHundred)
                rating.providerDisplay = .init(sourceID: String(id.key.dropFirst("provider:".count)),
                                               name: names[id] ?? id.source.displayName, value: rating.displayValue)
            default: break
            }
            return rating
        }
    }

    mutating func record(_ ratings: [ExternalRating], category: RatingCategory, server: String) {
        servers[category, default: []].insert(server)
        for rating in ratings {
            let id = RatingProviderID(rating)
            names[id] = rating.displayName
            coverage[category, default: [:]][id, default: []].insert(server)
        }
    }

    /// Cancellation discards the whole sample rather than publishing partial coverage.
    public static func sample(accounts: [ResolvedAccount], disabledLibraries: Set<String>) async -> Self? {
        var result = Self()
        let scope = LibraryMatchScope(accountIDs: nil, disabledKeys: disabledLibraries)
        for account in accounts {
            guard !Task.isCancelled else { return nil }
            let provider = account.provider
            guard provider.kind != .iptv, provider.kind != .subsonic else { continue }
            let server = provider.kind.rawValue + ":" + provider.session.server.id
            do {
                let accountID = account.account.id
                let items: [MediaItem]
                if scope.disabledLibraryIDs(for: accountID).isEmpty {
                    items = try await provider.latest(limit: 40)
                } else {
                    let enabled = try await provider.libraries().map(\.id).filter {
                        scope.allows(accountID: accountID, libraryID: $0)
                    }
                    guard !enabled.isEmpty else { continue }
                    items = try await provider.latest(limit: 40, inLibraries: enabled)
                }
                var probed = Set<RatingCategory>()
                for item in items.prefix(40) {
                    guard !Task.isCancelled else { return nil }
                    guard [.movie, .video, .series, .season, .episode].contains(item.kind),
                          item.sourceAccountID == nil || item.sourceAccountID == account.account.id,
                          scope.allows(accountID: account.account.id, libraryID: item.libraryID) else { continue }
                    let category = RatingCategory(kind: item.kind, isAnime: item.isAnimeForPresentation)
                    var ratings = item.ratings
                    if !item.usesProviderRatings, let reader = provider as? any ServerRatingsProviding {
                        if let cached = await reader.cachedServerRatings(for: item) {
                            ratings = cached
                        } else if probed.insert(category).inserted {
                            do {
                                ratings = try await reader.serverRatings(for: item) ?? ratings
                            } catch {
                                guard !Task.isCancelled, !(error is CancellationError) else { return nil }
                                result.incomplete = true
                            }
                        }
                    }
                    result.record(ratings, category: category, server: server)
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return nil }
                result.incomplete = true
            }
        }
        return Task.isCancelled ? nil : result
    }
}

import CoreModels
import CoreNetworking
import Foundation

package struct MDBListRatingVisibility {
    private let settings: DetailPageSettings
    private let kind: MediaItemKind
    private let isAnime: Bool
    private let hidden: Bool

    package init(item: MediaItem, settings: DetailPageSettings, spoilers: SpoilerSettings) {
        self.settings = settings
        kind = item.kind
        isAnime = item.isAnimeForPresentation
        hidden = spoilers.shouldHideRatings(for: item)
    }

    package var allowsScores: Bool {
        guard settings.showsHeaderRatings, !hidden else { return false }
        let category = RatingCategory(kind: kind, isAnime: isAnime)
        let sources = kind == .episode ? ["imdb", "tmdb", "mdblist"] : MDBListRating.services
        return sources.contains { settings.isEnabled(MDBListRating.provider($0), for: category) }
            || (kind != .episode && settings.hasEnabledNamedProvider(for: category))
    }

    package func visibleScores(_ ratings: [ExternalRating]) -> [ExternalRating] {
        // The header applies the limit after merging these scores with the title's own ratings.
        var sources = settings
        sources.headerRatingLimit = .unlimited
        return sources.headerRatings(from: ratings, kind: kind, isAnime: isAnime, hidesRatings: hidden)
    }

    package func informationScores(_ ratings: [ExternalRating], existing: [ExternalRating]) -> [ExternalRating]? {
        guard settings.showsHeaderRatings, !hidden else { return nil }
        return settings.orderedRatings(ratings.mergedWithAuthoritative(existing))
    }
}

extension MDBListService {
    public var detailRatingProviders: [RatingProviderID: String] {
        guard validatedConnectionRevision != nil, permitsTracking() else { return [:] }
        var providers = observedRatingProviders
        for key in MDBListRating.services {
            providers[MDBListRating.provider(key)] = RatingServiceSource(key).name
        }
        return providers
    }

    package func detailScores(for item: MediaItem, client: MDBListClient) async throws -> [ExternalRating] {
        if item.kind != .episode {
            guard let title = MDBListTitleIdentity(item) else { throw MDBListCatalogError.missingTitle }
            return try await client.sourceRatings(for: title)
        }
        // The show matrix is indexed by TMDb coordinates, not the library's display order.
        guard client.isSupporter != false, let target = MDBListHistoryExportTarget(item: item),
              let series = target.ids.tmdb, let season = target.season, let episode = target.number,
              try await target.canScrobble(resolve: resolveTrackingEpisode) else { return [] }
        return try await client.episodeRatings(series: series, season: season, episode: episode)
    }
}

public struct MDBListTitleState: Decodable, Sendable {
    let id: Int
    let rating: Double?
    let rating_precise: Double?
    public let watchlist: Bool?

    public var personalRating: Double? { rating_precise ?? rating }
}

public extension MDBListClient {
    func titleState(for title: MDBListTitleIdentity) async throws -> MDBListTitleState {
        try await stateCache.read(.init(viewer: viewer, kind: title.kind, id: title.tmdbID), client: self) {
            try await fetchState(for: title)
        }
    }

    private func fetchState(for title: MDBListTitleIdentity) async throws -> MDBListTitleState {
        struct Response: Decodable, Sendable {
            let type: String
            let provider: String
            let items: [MDBListTitleState]
        }
        let response: Response = try await post(
            "/sync/state/\(title.mediaType)/tmdb", body: ["ids": [title.tmdbID]]
        )
        guard response.type == title.mediaType, response.provider == "tmdb",
              response.items.count == 1, let state = response.items.first, state.id == title.tmdbID
        else { throw MDBListCatalogError.missingTitle }
        return state
    }

    func setRating(_ rating: Double?, for title: MDBListTitleIdentity) async throws {
        struct Change: Encodable, Sendable {
            let ids: [String: Int]
            let rating: Double?
        }
        struct Result: Decodable, Sendable {
            struct Problem: Decodable, Sendable {}
            let updated: [String: Int]?
            let removed: [String: Int]?
            let errors: [Problem]?
            let warnings: [Problem]?
        }
        if let rating, !(1...10).contains(rating) || (rating * 2).rounded() != rating * 2 {
            throw MDBListCatalogError.invalidRating
        }
        let result: Result
        do {
            result = try await post(
                rating == nil ? "/sync/ratings/remove" : "/sync/ratings",
                body: [title.bucket: [Change(ids: title.ids, rating: rating)]]
            )
        } catch {
            // A lost response doesn't mean the write failed. Refresh must read back the server state.
            await stateCache.update(kind: title.kind, tmdbID: title.tmdbID) { _ in nil }
            throw error
        }
        let count = rating == nil ? result.removed?[title.bucket] : result.updated?[title.bucket]
        let confirmed = count == 1 && result.errors?.isEmpty != false && result.warnings?.isEmpty != false
        await stateCache.update(kind: title.kind, tmdbID: title.tmdbID) { state in
            confirmed ? .init(id: state.id, rating: rating, rating_precise: nil, watchlist: state.watchlist) : nil
        }
        guard confirmed else { throw MDBListCatalogError.unconfirmedWrite }
        try await validateConnection()
    }

    func sourceRatings(for title: MDBListTitleIdentity) async throws -> [ExternalRating] {
        guard title.kind != .episode else { throw MDBListCatalogError.missingTitle }
        let response = try await mediaInfo(
            id: title.tmdbID, kind: title.kind, episodes: title.kind == .series && isSupporter == true
        )
        var ratings = (response.ratings ?? []).compactMap(\.external)
        if let score = MDBListRating.blend(response.score) { ratings.append(score) }
        if response.score_average != response.score,
           let average = MDBListRating(source: "score_average", value: nil, score: response.score_average, votes: nil).external {
            ratings.append(average)
        }
        var seen = Set<RatingProviderID>()
        return ratings.filter { seen.insert(RatingProviderID($0)).inserted }
    }

    private func mediaInfo(id: Int, kind: MediaItemKind, episodes: Bool) async throws -> MDBListMediaInfo {
        let key = MDBListRatingCache<MDBListMediaInfo>.Key(viewer: viewer, kind: kind, id: id, includesEpisodes: episodes)
        return try await mediaCache.read(key, client: self) {
            let type = kind == .series ? "show" : "movie"
            let response: MDBListMediaInfo = try await get("/tmdb/\(type)/\(id)", query: episodes
                ? [.init(name: "append_to_response", value: "episode_ratings")] : [])
            try response.requireMatch(id: id, type: type)
            guard response.ratings != nil || response.score != nil || response.score_average != nil
                    || (episodes && response.episode_ratings != nil) else { throw AppError.decoding }
            return response
        }
    }

    internal func episodeRatings(series: Int, season: Int, episode: Int) async throws -> [ExternalRating] {
        guard isSupporter != false else { return [] }
        let response = try await mediaInfo(id: series, kind: .series, episodes: true)
        guard let row = response.episode_ratings?.seasons.first(where: { $0.season_number == season })?
            .episodes.first(where: { $0.episode_number == episode }) else { return [] }
        func score(_ source: RatingSource, _ value: Double?, _ votes: Int?) -> ExternalRating? {
            guard let value, (0...100).contains(value) else { return nil }
            return ExternalRating(source: source, value: value / 10, scale: .outOfTen, ratingCount: votes)
        }
        return [
            score(.imdb, row.imdb_rating, row.imdb_votes),
            score(.tmdb, row.tmdb_rating, row.tmdb_votes),
            MDBListRating.blend(row.rating, votes: row.votes)
        ].compactMap { $0 }
    }
}

struct MDBListMediaInfo: Decodable, Sendable {
    struct IDs: Decodable { let tmdb: Int? }
    struct Matrix: Decodable {
        struct Season: Decodable {
            struct Episode: Decodable {
                let episode_number: Int
                let rating, imdb_rating, tmdb_rating: Double?
                let votes, imdb_votes, tmdb_votes: Int?
            }
            let season_number: Int
            let episodes: [Episode]
        }
        let seasons: [Season]
    }
    let id: Int?
    let ids: IDs?
    let type: String?
    let score, score_average: Double?
    let ratings: [MDBListRating]?
    let episode_ratings: Matrix?

    private enum CodingKeys: CodingKey { case id, ids, type, score, score_average, ratings, episode_ratings }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decodeIfPresent(Int.self, forKey: .id)
        ids = try fields.decodeIfPresent(IDs.self, forKey: .ids)
        type = try fields.decodeIfPresent(String.self, forKey: .type)
        score = try fields.decodeIfPresent(Double.self, forKey: .score)
        score_average = try fields.decodeIfPresent(Double.self, forKey: .score_average)
        episode_ratings = try fields.decodeIfPresent(Matrix.self, forKey: .episode_ratings)
        guard fields.contains(.ratings), try !fields.decodeNil(forKey: .ratings) else { ratings = nil; return }
        var rows = try fields.nestedUnkeyedContainer(forKey: .ratings)
        var decoded: [MDBListRating] = []
        while !rows.isAtEnd {
            let row = try rows.superDecoder()
            do {
                decoded.append(try MDBListRating(from: row))
            } catch is DecodingError {
                PlozzLog.networking.error("MDBList returned a malformed rating.")
            }
        }
        ratings = decoded.isEmpty && rows.currentIndex > 0 ? nil : decoded
    }

    func requireMatch(id expected: Int, type expectedType: String) throws {
        guard (ids?.tmdb ?? id) == expected, id == nil || id == expected,
              type == nil || type == expectedType else { throw MDBListCatalogError.missingTitle }
    }
}

struct MDBListRating: Decodable, Sendable {
    static let services = [
        "imdb", "tmdb", "tomatoes", "popcorn", "metacritic", "letterboxd", "trakt",
        "mdblist", "score_average", "rogerebert", "myanimelist"
    ]

    static func provider(_ key: String) -> RatingProviderID {
        let service = RatingServiceSource(key)
        return RatingProviderID(service.source, service: service.family)
    }

    static func blend(_ score: Double?, votes: Int? = nil) -> ExternalRating? {
        MDBListRating(source: "mdblist", value: nil, score: score, votes: votes).external
    }

    let source: String
    let value: Double?
    let score: Double?
    let votes: Int?

    var external: ExternalRating? {
        let key = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty, key.count <= 64 else { return nil }
        let service = RatingServiceSource(key)
        let scale = service.scale
        // Media Info and the Jellyfin plugin use different native units.
        let display: Double
        if let score {
            display = score / (100 / scale.maximum)
        } else if let value {
            let maximum: Double
            switch service.family {
            case "imdb", "letterboxd", "myanimelist", "metacriticuser", "tvmaze", "senscritique", "betaseries": maximum = 10
            case "tmdb", "tomatoes", "popcorn", "trakt", "metacritic", "anilist", "mdblist", "score_average", "simkl": maximum = 100
            case "rogerebert": maximum = 4
            case "allocine_critics", "allocine_users": maximum = 5
            default: return nil
            }
            display = value / maximum * scale.maximum
        } else { return nil }
        guard (0...scale.maximum).contains(display) else { return nil }
        var rating = ExternalRating(source: service.source, value: display, scale: scale,
                                    ratingCount: votes.flatMap { $0 > 0 ? $0 : nil })
        if service.source == .provider {
            rating.providerDisplay = .init(sourceID: service.family, name: service.name, value: rating.displayValue)
        }
        return rating
    }
}

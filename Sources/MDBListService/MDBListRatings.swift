import CoreModels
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
        return MDBListRating.sources.values.contains { settings.isEnabled(.init($0.0), for: category) }
    }

    package func visibleScores(_ ratings: [ExternalRating]) -> [ExternalRating] {
        settings.headerRatings(from: ratings, kind: kind, isAnime: isAnime, hidesRatings: hidden)
    }
}

public struct MDBListTitleState: Decodable, Sendable {
    let id: Int
    private let rating: Double?
    private let rating_precise: Double?
    public let watchlist: Bool?

    public var personalRating: Double? { rating_precise ?? rating }
}

public extension MDBListClient {
    func titleState(for title: MDBListTitleIdentity) async throws -> MDBListTitleState {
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
        let result: Result = try await post(
            rating == nil ? "/sync/ratings/remove" : "/sync/ratings",
            body: [title.bucket: [Change(ids: title.ids, rating: rating)]]
        )
        let count = rating == nil ? result.removed?[title.bucket] : result.updated?[title.bucket]
        guard count == 1, result.errors?.isEmpty != false, result.warnings?.isEmpty != false else {
            throw MDBListCatalogError.unconfirmedWrite
        }
    }

    func sourceRatings(for title: MDBListTitleIdentity) async throws -> [ExternalRating] {
        struct Response: Decodable, Sendable {
            let id: Int
            let ratings: [MDBListRating]
        }
        guard title.kind != .episode else { throw MDBListCatalogError.missingTitle }
        let response: Response = try await get("/tmdb/\(title.mediaType)/\(title.tmdbID)")
        guard response.id == title.tmdbID else { throw MDBListCatalogError.missingTitle }
        var seen = Set<RatingSource>()
        return response.ratings.compactMap(\.external).filter { seen.insert($0.source).inserted }
    }
}

private struct MDBListRating: Decodable, Sendable {
    static let sources: [String: (RatingSource, RatingScale)] = [
        "imdb": (.imdb, .outOfTen),
        "tmdb": (.tmdb, .outOfTen),
        "tomatoes": (.rottenTomatoes, .percent),
        "popcorn": (.rottenTomatoesAudience, .percent),
        "metacritic": (.metacritic, .outOfHundred),
        "letterboxd": (.letterboxd, .outOfFive)
    ]

    let source: String
    let value: Double?
    let votes: Int?

    var external: ExternalRating? {
        guard let (origin, scale) = Self.sources[source], let value, (0...scale.maximum).contains(value) else { return nil }
        return ExternalRating(source: origin, value: value, scale: scale, ratingCount: votes)
    }
}

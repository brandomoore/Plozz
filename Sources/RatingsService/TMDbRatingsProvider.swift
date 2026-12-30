import Foundation
import CoreModels
import CoreNetworking

public struct TMDbRatingsProvider: ExternalRatingsProviding {
    private let bearerToken: String
    private let baseURL: URL
    private let http: HTTPClient

    public init(
        bearerToken: String,
        baseURL: URL = URL(string: "https://api.themoviedb.org")!,
        http: HTTPClient = URLSessionHTTPClient()
    ) {
        self.bearerToken = bearerToken
        self.baseURL = baseURL
        self.http = http
    }

    public func ratings(for item: MediaItem) async -> [ExternalRating] {
        guard let lookup = Self.lookup(for: item) else { return [] }
        let score: Score?
        switch lookup {
        case let .id(tmdbID, kind):
            score = await fetchByID(tmdbID, kind: kind)
        case let .search(title, year, kind):
            score = await search(title: title, year: year, kind: kind)
        }
        guard let score, score.average > 0, score.votes > 0 else { return [] }
        return [
            ExternalRating(
                source: .tmdb,
                value: score.average,
                scale: .outOfTen,
                ratingCount: score.votes
            )
        ]
    }

    private func fetchByID(_ id: String, kind: Kind) async -> Score? {
        try? await http.decode(
            Score.self,
            from: Endpoint(path: "/3/\(kind.path)/\(id)", headers: authHeaders),
            baseURL: baseURL
        )
    }

    private func search(title: String, year: Int?, kind: Kind) async -> Score? {  // l10n:content — media title used as a TMDb search query parameter
        var query = [URLQueryItem(name: "query", value: title)]
        if let year {
            query.append(URLQueryItem(name: kind.yearParameter, value: String(year)))
        }
        let endpoint = Endpoint(
            path: "/3/search/\(kind.path)",
            queryItems: query,
            headers: authHeaders
        )
        guard let response = try? await http.decode(
            SearchResponse.self, from: endpoint, baseURL: baseURL
        ) else { return nil }
        return response.results.first
    }

    private var authHeaders: [String: String] {
        ["Authorization": "Bearer \(bearerToken)", "Accept": "application/json"]
    }

    // MARK: - Lookup

    enum Kind {
        case movie
        case tv

        var path: String { self == .movie ? "movie" : "tv" }
        var yearParameter: String {
            self == .movie ? "year" : "first_air_date_year"
        }
    }

    enum Lookup {
        case id(String, Kind)
        case search(title: String, year: Int?, kind: Kind)
    }

    static func lookup(for item: MediaItem) -> Lookup? {
        guard let kind = kind(for: item) else { return nil }

        if let id = tmdbID(from: item.providerIDs) {
            return .id(id, kind)
        }

        guard item.allowsTitleBasedMetadataMatching else { return nil }
        let trimmed = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // A series item's production year can be the season year, so filtering by first air
        // year can exclude the right show.
        let year = kind == .movie ? item.productionYear : nil
        return .search(title: trimmed, year: year, kind: kind)
    }

    static func tmdbID(from providerIDs: [String: String]) -> String? {
        for (key, value) in providerIDs where key.lowercased() == "tmdb" {
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, Int(trimmed) != nil { return trimmed }
        }
        return nil
    }

    static func kind(for item: MediaItem) -> Kind? {
        switch item.kind {
        case .movie: return .movie
        case .series: return .tv
        case .season, .episode: return nil
        default: return nil
        }
    }

    // MARK: - DTOs

    struct SearchResponse: Decodable {
        let results: [Score]
    }

    struct Score: Decodable {
        let average: Double
        let votes: Int

        private enum CodingKeys: String, CodingKey {
            case vote_average
            case vote_count
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            average = try container.decodeIfPresent(Double.self, forKey: .vote_average) ?? 0
            votes = try container.decodeIfPresent(Int.self, forKey: .vote_count) ?? 0
        }
    }
}

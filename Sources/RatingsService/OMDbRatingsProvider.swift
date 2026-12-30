import Foundation
import CoreModels
import CoreNetworking

// MARK: - OMDb DTOs

struct OMDbResponse: Decodable {
    let Response: String?
    let Ratings: [OMDbRating]?
    let imdbRating: String?
    let imdbVotes: String?
}

struct OMDbRating: Decodable {
    let Source: String
    let Value: String
}

/// licensed to redistribute** them (it's why post-2017 OMDb keys lost Rotten
public struct OMDbRatingsProvider: ExternalRatingsProviding {
    private let apiKey: String
    private let baseURL: URL
    private let http: HTTPClient

    public init(apiKey: String, baseURL: URL, http: HTTPClient = URLSessionHTTPClient()) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.http = http
    }

    public func ratings(for item: MediaItem) async -> [ExternalRating] {
        guard let imdbID = Self.imdbID(from: item) else { return [] }

        let endpoint = Endpoint(
            path: "/",
            queryItems: [
                URLQueryItem(name: "i", value: imdbID),
                URLQueryItem(name: "apikey", value: apiKey)
            ]
        )

        do {
            let response = try await http.decode(OMDbResponse.self, from: endpoint, baseURL: baseURL)
            guard response.Response?.lowercased() != "false" else { return [] }
            return Self.ratings(from: response)
        } catch {
            return []
        }
    }

    static func imdbID(from item: MediaItem) -> String? {
        for (key, value) in item.providerIDs where key.lowercased() == "imdb" {
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("tt"), trimmed.count > 2 { return trimmed }
        }
        return nil
    }

    static func ratings(from response: OMDbResponse) -> [ExternalRating] {
        var ratings: [ExternalRating] = []
        for entry in response.Ratings ?? [] {
            guard let source = source(forOMDbName: entry.Source),
                  let rating = ExternalRating.parseOMDb(source: source, value: entry.Value)
            else { continue }
            var enriched = rating
            enriched.ratingCount = parsedVoteCount(response.imdbVotes)
            ratings.append(enriched)
        }

        if !ratings.contains(where: { $0.source == .imdb }),
           let imdb = response.imdbRating,
           var rating = ExternalRating.parseOMDb(source: .imdb, value: imdb) {
            rating.ratingCount = parsedVoteCount(response.imdbVotes)
            ratings.append(rating)
        }
        return ratings
    }

    private static func source(forOMDbName name: String) -> RatingSource? {
        switch name {
        case "Internet Movie Database": return .imdb
        // not licensed to redistribute them. They reach the UI only via the
        default: return nil
        }
    }

    private static func parsedVoteCount(_ value: String?) -> Int? {
        guard let value else { return nil }
        let digits = value.filter(\.isNumber)
        return digits.isEmpty ? nil : Int(digits)
    }
}

public struct CachingRatingsProvider: CachedExternalRatingsProviding {
    private let base: any ExternalRatingsProviding
    private let cache: RatingsCache

    public init(base: any ExternalRatingsProviding, cache: RatingsCache) {
        self.base = base
        self.cache = cache
    }

    public func ratings(for item: MediaItem) async -> [ExternalRating] {
        guard !item.usesProviderRatings else { return [] }
        let key = directCacheKey(for: item)
        let resolved: [ExternalRating]
        if let cached = await cache.ratings(forKey: key) {
            resolved = cached
        } else {
            let fetched = await base.ratings(for: item)
            if !fetched.isEmpty {
                await cache.store(fetched, forKey: key)
            }
            resolved = fetched
        }
        return Self.sanitized(resolved, for: item)
    }

    public func cachedRatings(for item: MediaItem) async -> [ExternalRating]? {
        guard !item.usesProviderRatings else { return [] }
        if let seriesKey = seriesFallbackCacheKey(for: item),
           let series = await cache.ratings(forKey: seriesKey) {
            return Self.sanitized(series, for: item)
        }
        guard let direct = await cache.ratings(
            forKey: directCacheKey(for: item)
        ) else {
            return nil
        }
        return Self.sanitized(direct, for: item)
    }

    private func directCacheKey(for item: MediaItem) -> String {
        return OMDbRatingsProvider.imdbID(from: item) ?? item.id
    }

    private func seriesFallbackCacheKey(for item: MediaItem) -> String? {
        guard item.kind == .episode || item.kind == .season else { return nil }
        return item.providerID(.seriesImdb)
    }

    private static func sanitized(
        _ ratings: [ExternalRating],
        for item: MediaItem
    ) -> [ExternalRating] {
        guard ratings.contains(where: { $0.source.isAnimeOnly }),
              !AniListRatingsProvider.isAnime(item)
        else { return ratings }
        return ratings.filter { !$0.source.isAnimeOnly }
    }
}

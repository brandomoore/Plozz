import Foundation
import CoreModels

public struct RatingsServiceConfig: Sendable {
    public var availableRatingSources: Set<RatingSource> {
        var sources: Set<RatingSource> = [.anilist]
        if tmdbBearerToken != nil { sources.insert(.tmdb) }
        if omdbAPIKey != nil { sources.insert(.imdb) }
        return sources
    }

    public var omdbAPIKey: String?
    public var tmdbBearerToken: String?
    public var cacheTTL: TimeInterval
    public var omdbBaseURL: URL

    public init(
        omdbAPIKey: String? = nil,
        tmdbBearerToken: String? = nil,
        cacheTTL: TimeInterval = 60 * 60 * 24 * 7,
        omdbBaseURL: URL = URL(string: "https://www.omdbapi.com")!
    ) {
        self.omdbAPIKey = Self.sanitize(omdbAPIKey)
        self.tmdbBearerToken = Self.sanitize(tmdbBearerToken)
        self.cacheTTL = cacheTTL
        self.omdbBaseURL = omdbBaseURL
    }

    public static func resolved(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> RatingsServiceConfig {
        let plistKey = bundle.object(forInfoDictionaryKey: "OMDBAPIKey") as? String
        let envKey = environment["OMDB_API_KEY"]
        let plistTMDb = bundle.object(forInfoDictionaryKey: "TMDBBearerToken") as? String
        let envTMDb = environment["TMDB_BEARER_TOKEN"]
        return RatingsServiceConfig(
            omdbAPIKey: sanitize(plistKey) ?? sanitize(envKey),
            tmdbBearerToken: sanitize(plistTMDb) ?? sanitize(envTMDb)
        )
    }

    private static func sanitize(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.contains("$(")
        else { return nil }
        return trimmed
    }
}

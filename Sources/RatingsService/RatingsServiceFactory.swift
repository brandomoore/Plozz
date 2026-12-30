import Foundation
import CoreNetworking

public enum RatingsServiceFactory {
    public static func make(
        config: RatingsServiceConfig = .resolved(),
        http: HTTPClient = URLSessionHTTPClient(),
        cacheDirectory: URL? = defaultCacheDirectory(),
        includeAniList: Bool = true
    ) -> any ExternalRatingsProviding {
        var providers: [any ExternalRatingsProviding] = []
        if includeAniList { providers.append(AniListRatingsProvider()) }

        if let token = config.tmdbBearerToken {
            providers.append(TMDbRatingsProvider(bearerToken: token, http: http))
        }

        if let key = config.omdbAPIKey {
            providers.append(
                OMDbRatingsProvider(apiKey: key, baseURL: config.omdbBaseURL, http: http)
            )
        }

        guard !providers.isEmpty else { return DisabledRatingsProvider() }
        let base: any ExternalRatingsProviding = providers.count == 1
            ? providers[0]
            : CompositeRatingsProvider(providers)
        let diskURL = cacheDirectory?.appendingPathComponent("plozz-ratings-cache.json")
        let cache = RatingsCache(ttl: config.cacheTTL, diskURL: diskURL)
        return CachingRatingsProvider(base: base, cache: cache)
    }

    public static func defaultCacheDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    }
}

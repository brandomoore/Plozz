import Foundation
import CoreModels

public enum ProductionMetadataProviders {
    public static let defaultSources: [MetadataSource] = [
        .tvdb, .tmdb, .anilist, .tvmaze, .kitsu, .wikidata, .wikipedia,
    ]

    public static func make(
        providerConfig: MetadataProviderConfig = .resolved(),
        tvdbConfig: TVDBConfig = .resolved(),
        cache: ProviderResultCache? = nil,
        breakerPolicy: ProviderCircuitBreaker.Policy = ProviderCircuitBreaker.Policy(),
        breakerRegistry: ProviderBreakerRegistry? = nil
    ) -> [any MetadataEnrichmentProvider] {
        let providers: [any MetadataEnrichmentProvider] = [
            TVDBEnrichmentProvider(client: TVDBClient(config: tvdbConfig)),
            TMDbEnrichmentProvider(provider: TMDbMetadataProvider(access: providerConfig.tmdb)),
            AniListEnrichmentProvider(client: AniListArtworkProvider()),
            TVmazeEnrichmentProvider(client: TVmazeClient()),
            ArtworkEnrichmentAdapter(
                id: .kitsu,
                capabilities: [.poster, .backdrop],
                provider: KitsuArtworkProvider()
            ),
            ArtworkEnrichmentAdapter(
                id: .wikidata,
                capabilities: [.poster, .backdrop, .logo],
                policy: .idleBacklogFallback,
                provider: WikidataArtworkProvider()
            ),
            WikipediaEnrichmentProvider(),
        ]
        guard let cache else { return providers }
        return providers.map { provider in
            let credentialID = self.credentialID(for: provider.id, providerConfig: providerConfig)
            let breaker = breakerRegistry?.breaker(
                for: ProviderBreakerKey(source: provider.id, credentialID: credentialID)
            ) ?? ProviderCircuitBreaker(policy: breakerPolicy)
            return ResilientEnrichmentProvider(
                base: provider,
                breaker: breaker,
                cache: cache,
                credentialID: credentialID
            )
        }
    }

    static func credentialID(for source: MetadataSource, providerConfig: MetadataProviderConfig) -> String? {
        source == .tmdb ? providerConfig.tmdb.credentialID : nil
    }

    public static func makePipeline(
        providerConfig: MetadataProviderConfig = .resolved(),
        tvdbConfig: TVDBConfig = .resolved(),
        enrichmentConfig: MetadataEnrichmentConfig = .resolved(),
        cache: ProviderResultCache = ProviderResultCache(),
        runtime: MetadataProviderRuntime? = nil
    ) -> MetadataEnrichmentPipeline {
        MetadataEnrichmentPipeline(
            providers: make(
                providerConfig: providerConfig,
                tvdbConfig: tvdbConfig,
                cache: runtime?.resultCache ?? cache,
                breakerRegistry: runtime?.breakerRegistry
            ),
            config: enrichmentConfig
        )
    }
}

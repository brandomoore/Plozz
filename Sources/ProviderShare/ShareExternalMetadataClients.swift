import CoreModels
import Foundation
import MetadataKit

// MARK: - Capability seams

protocol ShareExternalIDResolving: Sendable {
    func sourcedExternalIDs(
        title: String,  // l10n:content — media title used as an external-provider lookup key
        year: Int?,
        isAnime: Bool,
        isTV: Bool
    ) async -> [String: SourcedValue<String>]
}

protocol ShareSourcedArtworkResolving: Sendable {
    func sourcedArtworkURL(_ kind: ArtworkKind, for item: MediaItem) async -> SourcedValue<URL>?
}

protocol ShareSourcedOverviewResolving: Sendable {
    func sourcedOverview(for item: MediaItem) async -> SourcedValue<String>?
}

protocol ShareTVDBMetadataResolving: Sendable {
    func resolve(byTVDBID id: String, isMovie: Bool) async -> TVDBMetadata?
    func resolve(
        titles: [String],
        year: Int?,
        isMovie: Bool,
        episodeHints: [SeriesEpisodeHint]
    ) async -> TVDBMetadata?
}

struct ShareExternalMetadataClients: Sendable {
    let ids: any ShareExternalIDResolving
    let artwork: any ShareSourcedArtworkResolving
    let overview: any ShareSourcedOverviewResolving
    let tvdbConfig: @Sendable () -> TVDBConfig
    let makeTVDBClient: @Sendable (TVDBConfig) -> any ShareTVDBMetadataResolving
    let makePipeline: @Sendable () -> MetadataEnrichmentPipeline

    init(
        ids: any ShareExternalIDResolving,
        artwork: any ShareSourcedArtworkResolving,
        overview: any ShareSourcedOverviewResolving,
        tvdbConfig: @escaping @Sendable () -> TVDBConfig,
        makeTVDBClient: @escaping @Sendable (TVDBConfig) -> any ShareTVDBMetadataResolving,
        makePipeline: @escaping @Sendable () -> MetadataEnrichmentPipeline = {
            ProductionMetadataProviders.makePipeline()
        }
    ) {
        self.ids = ids
        self.artwork = artwork
        self.overview = overview
        self.tvdbConfig = tvdbConfig
        self.makeTVDBClient = makeTVDBClient
        self.makePipeline = makePipeline
    }
}

// MARK: - Production adapters (composition boundary)

private struct KeylessIDResolverClient: ShareExternalIDResolving {
    func sourcedExternalIDs(
        title: String,  // l10n:content — media title used as an external-provider lookup key
        year: Int?,
        isAnime: Bool,
        isTV: Bool
    ) async -> [String: SourcedValue<String>] {
        await KeylessIDResolver().sourcedExternalIDs(
            title: title,
            year: year,
            isAnime: isAnime,
            isTV: isTV
        )
    }
}

private struct SharedArtworkRouterClient: ShareSourcedArtworkResolving {
    func sourcedArtworkURL(_ kind: ArtworkKind, for item: MediaItem) async -> SourcedValue<URL>? {
        await ArtworkRouter.shared.sourcedArtworkURL(kind, for: item)
    }
}

private struct SharedOverviewRouterClient: ShareSourcedOverviewResolving {
    func sourcedOverview(for item: MediaItem) async -> SourcedValue<String>? {
        await OverviewRouter.shared.sourcedOverview(for: item)
    }
}

private struct TVDBClientMetadataResolver: ShareTVDBMetadataResolving {
    let client: TVDBClient

    func resolve(byTVDBID id: String, isMovie: Bool) async -> TVDBMetadata? {
        await client.resolve(byTVDBID: id, isMovie: isMovie)
    }

    func resolve(
        titles: [String],
        year: Int?,
        isMovie: Bool,
        episodeHints: [SeriesEpisodeHint]
    ) async -> TVDBMetadata? {
        await client.resolve(
            titles: titles,
            year: year,
            isMovie: isMovie,
            episodeHints: episodeHints
        )
    }
}

extension ShareExternalMetadataClients {
    static var production: ShareExternalMetadataClients {
        ShareExternalMetadataClients(
            ids: KeylessIDResolverClient(),
            artwork: SharedArtworkRouterClient(),
            overview: SharedOverviewRouterClient(),
            tvdbConfig: { TVDBConfig.resolved() },
            makeTVDBClient: { TVDBClientMetadataResolver(client: TVDBClient(config: $0)) }
        )
    }

    static func production(
        enrichmentConfig: @escaping @Sendable () -> MetadataEnrichmentConfig,
        providerConfig: @escaping @Sendable () -> MetadataProviderConfig = { .resolved() },
        providerRuntime: MetadataProviderRuntime?
    ) -> ShareExternalMetadataClients {
        ShareExternalMetadataClients(
            ids: KeylessIDResolverClient(),
            artwork: SharedArtworkRouterClient(),
            overview: SharedOverviewRouterClient(),
            tvdbConfig: { TVDBConfig.resolved() },
            makeTVDBClient: { TVDBClientMetadataResolver(client: TVDBClient(config: $0)) },
            makePipeline: {
                ProductionMetadataProviders.makePipeline(
                    providerConfig: providerConfig(),
                    enrichmentConfig: enrichmentConfig(),
                    runtime: providerRuntime
                )
            }
        )
    }
}

public struct ShareMetadataComposition: Sendable {
    public var enrichmentConfig: @Sendable () -> MetadataEnrichmentConfig
    public var providerConfig: @Sendable () -> MetadataProviderConfig
    public var providerRuntime: MetadataProviderRuntime?

    public init(
        enrichmentConfig: @escaping @Sendable () -> MetadataEnrichmentConfig = { .resolved() },
        providerConfig: @escaping @Sendable () -> MetadataProviderConfig = { .resolved() },
        providerRuntime: MetadataProviderRuntime? = nil
    ) {
        self.enrichmentConfig = enrichmentConfig
        self.providerConfig = providerConfig
        self.providerRuntime = providerRuntime
    }
}

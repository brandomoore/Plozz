import MetadataKit

struct ShareExternalMetadataClients: Sendable {
    let makePipeline: @Sendable () -> MetadataEnrichmentPipeline

    static var production: ShareExternalMetadataClients {
        ShareExternalMetadataClients { ProductionMetadataProviders.makePipeline() }
    }

    static func production(
        enrichmentConfig: @escaping @Sendable () -> MetadataEnrichmentConfig,
        providerConfig: @escaping @Sendable () -> MetadataProviderConfig = { .resolved() },
        providerRuntime: MetadataProviderRuntime?
    ) -> ShareExternalMetadataClients {
        ShareExternalMetadataClients {
            ProductionMetadataProviders.makePipeline(
                providerConfig: providerConfig(),
                enrichmentConfig: enrichmentConfig(),
                runtime: providerRuntime
            )
        }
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

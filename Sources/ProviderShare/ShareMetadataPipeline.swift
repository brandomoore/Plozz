import CoreModels

struct ShareMetadataPipeline: Sendable {
    let external: ShareEnricher
    let local: ShareLocalMetadataEnricher
    let artwork: ShareLocalArtworkProbeWorker
}

protocol ShareMetadataPipelineFactory: Sendable {
    func makePipeline(
        store: ShareCatalogStore,
        accountKey: String,
        credentialRevision: CredentialRevision,
        reporter: ShareScanReporter,
        sessionFactory: @escaping ShareTransportSessionFactory
    ) -> ShareMetadataPipeline
}

struct DefaultShareMetadataPipelineFactory: ShareMetadataPipelineFactory {
    let clients: ShareExternalMetadataClients

    func makePipeline(
        store: ShareCatalogStore,
        accountKey: String,
        credentialRevision: CredentialRevision,
        reporter: ShareScanReporter,
        sessionFactory: @escaping ShareTransportSessionFactory
    ) -> ShareMetadataPipeline {
        let browser = ShareTransportBrowser(role: .metadata, sessionFactory: sessionFactory)
        return ShareMetadataPipeline(
            external: ShareEnricher(
                store: store,
                resolver: makeExternalResolver(),
                shareID: accountKey,
                reporter: reporter
            ),
            local: ShareLocalMetadataEnricher(store: store, browser: browser),
            artwork: ShareLocalArtworkProbeWorker(
                store: store,
                browser: browser,
                accountID: accountKey,
                credentialRevision: credentialRevision
            )
        )
    }

    func makeExternalResolver() -> any ShareMetadataResolving {
        PipelineShareResolver(makePipeline: clients.makePipeline)
    }
}

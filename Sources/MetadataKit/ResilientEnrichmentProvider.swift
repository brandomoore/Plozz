import Foundation
import CoreModels

public struct ResilientEnrichmentProvider: MetadataEnrichmentProvider {
    private let base: any MetadataEnrichmentProvider
    private let breaker: ProviderCircuitBreaker
    private let cache: ProviderResultCache?
    private let credentialID: String?

    public init(
        base: any MetadataEnrichmentProvider,
        breaker: ProviderCircuitBreaker,
        cache: ProviderResultCache? = nil,
        credentialID: String? = nil
    ) {
        self.base = base
        self.breaker = breaker
        self.cache = cache
        self.credentialID = credentialID
    }

    public var id: MetadataSource { base.id }
    public var capabilities: Set<MetadataCapability> { base.capabilities }
    public var policy: ProviderPolicy { base.policy }
    public func supports(_ field: MetadataField, at tier: MetadataWorkTier) -> Bool {
        base.supports(field, at: tier)
    }

    public func enrich(_ query: MetadataQuery, missing: Set<MetadataField>) async -> MetadataEnrichment {
        await enrichReporting(query, missing: missing).enrichment
    }

    public func enrichReporting(
        _ query: MetadataQuery,
        missing: Set<MetadataField>
    ) async -> ProviderResponse {
        let version = base.policy.version
        let requestKey = CachedEnrichmentProvider.requestKey(query: query, missing: missing, source: base.id)

        if let cache, let hit = await cache.cached(source: base.id, version: version, requestKey: requestKey, credential: credentialID) {
            let enrichment = hit ?? MetadataEnrichment()
            return ProviderResponse(enrichment: enrichment, health: enrichment.isEmpty ? .empty : .ok)
        }

        guard await breaker.allow() else {
            return ProviderResponse(enrichment: MetadataEnrichment(), health: .failure(.transient))
        }

        let response = await base.enrichReporting(query, missing: missing)
        let recovered = await breaker.record(response.health)
        guard !Task.isCancelled else { return response }
        if recovered, let cache {
            await cache.invalidateNegatives(source: base.id, version: version, credential: credentialID)
        }

        if let cache {
            let maximumAge = CachedEnrichmentProvider.maximumAge(for: query)
            switch response.health {
            case .ok:
                await cache.store(response.enrichment, source: base.id, version: version, requestKey: requestKey, credential: credentialID, maximumAge: maximumAge)
            case .empty:
                await cache.store(nil, source: base.id, version: version, requestKey: requestKey, credential: credentialID, maximumAge: maximumAge)
            case .failure:
                break
            }
        }
        return response
    }
}

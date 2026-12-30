import Foundation
import CoreModels

public enum MetadataWorkTier: String, Sendable, Codable, CaseIterable {
    case foregroundFill
    case visiblePrefetch
    case idleBacklog
}

public struct ProviderPolicy: Sendable, Equatable {
    public var timeout: Duration
    public var requestsPerSecond: Double
    public var burst: Int
    public var positiveTTL: TimeInterval
    public var negativeTTL: TimeInterval
    public var eligibleTiers: Set<MetadataWorkTier>
    public var version: Int

    public init(
        timeout: Duration = .seconds(12),
        requestsPerSecond: Double = 5,
        burst: Int = 5,
        positiveTTL: TimeInterval = 60 * 60 * 24 * 30,
        negativeTTL: TimeInterval = 60 * 60 * 24 * 3,
        eligibleTiers: Set<MetadataWorkTier> = Set(MetadataWorkTier.allCases),
        version: Int = 1
    ) {
        self.timeout = timeout
        self.requestsPerSecond = requestsPerSecond
        self.burst = burst
        self.positiveTTL = positiveTTL
        self.negativeTTL = negativeTTL
        self.eligibleTiers = eligibleTiers
        self.version = version
    }

    public static let idleBacklogFallback = ProviderPolicy(
        requestsPerSecond: 1,
        burst: 2,
        eligibleTiers: [.idleBacklog]
    )
}

public enum ProviderFailureKind: Sendable, Equatable {
    case transient
    case unauthorized
    case rateLimited(retryAfter: TimeInterval?)
}

public enum ProviderHealth: Sendable, Equatable {
    case ok
    case empty
    case failure(ProviderFailureKind)
}

public struct ProviderResponse: Sendable {
    public var enrichment: MetadataEnrichment
    public var health: ProviderHealth

    public init(enrichment: MetadataEnrichment, health: ProviderHealth) {
        self.enrichment = enrichment
        self.health = health
    }
}

public protocol MetadataEnrichmentProvider: Sendable {
    var id: MetadataSource { get }
    var capabilities: Set<MetadataCapability> { get }
    var policy: ProviderPolicy { get }
    func supports(_ field: MetadataField, at tier: MetadataWorkTier) -> Bool
    func enrich(_ query: MetadataQuery, missing: Set<MetadataField>) async -> MetadataEnrichment
    func enrichReporting(_ query: MetadataQuery, missing: Set<MetadataField>) async -> ProviderResponse
}

public extension MetadataEnrichmentProvider {
    func supports(_ field: MetadataField, at tier: MetadataWorkTier) -> Bool { true }

    func serviceableFields(from missing: Set<MetadataField>) -> Set<MetadataField> {
        missing.filter { field in
            guard let capability = MetadataCapability.covering(field) else { return false }
            return capabilities.contains(capability)
        }
    }

    func enrichReporting(_ query: MetadataQuery, missing: Set<MetadataField>) async -> ProviderResponse {
        let enrichment = await enrich(query, missing: missing)
        if enrichment.calendarScheduleAvailable == false {
            return ProviderResponse(enrichment: enrichment, health: .failure(.transient))
        }
        return ProviderResponse(enrichment: enrichment, health: enrichment.isEmpty ? .empty : .ok)
    }
}

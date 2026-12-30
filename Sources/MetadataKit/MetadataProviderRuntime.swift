import Foundation
import Synchronization
import CoreModels

public struct ProviderBreakerKey: Hashable, Sendable {
    public let source: MetadataSource
    public let credentialID: String?

    public init(source: MetadataSource, credentialID: String? = nil) {
        self.source = source
        self.credentialID = credentialID
    }
}

public final class ProviderBreakerRegistry: Sendable {
    private let breakers: Mutex<[ProviderBreakerKey: ProviderCircuitBreaker]>
    private let makeBreaker: @Sendable () -> ProviderCircuitBreaker

    public init(
        seed: [ProviderBreakerKey: ProviderCircuitBreaker] = [:],
        makeBreaker: @escaping @Sendable () -> ProviderCircuitBreaker = { ProviderCircuitBreaker() }
    ) {
        self.breakers = Mutex(seed)
        self.makeBreaker = makeBreaker
    }

    public func breaker(for key: ProviderBreakerKey) -> ProviderCircuitBreaker {
        // Run the supplied factory outside the nonrecursive mutex because it can call back
        // into this registry.
        if let existing = breakers.withLock({ $0[key] }) { return existing }
        let created = makeBreaker()
        return breakers.withLock { breakers in
            if let existing = breakers[key] { return existing }
            breakers[key] = created
            return created
        }
    }

    public func existingBreaker(for key: ProviderBreakerKey) -> ProviderCircuitBreaker? {
        breakers.withLock { $0[key] }
    }

    public func resetBreakers(credentialID: String) async {
        let matching = breakers.withLock {
            $0.filter { $0.key.credentialID == credentialID }.map(\.value)
        }
        for breaker in matching { await breaker.reset() }
    }
}

public struct MetadataProviderRuntime: Sendable {
    public let resultCache: ProviderResultCache
    public let breakers: [MetadataSource: ProviderCircuitBreaker]
    public let breakerRegistry: ProviderBreakerRegistry

    public init(
        resultCache: ProviderResultCache,
        breakers: [MetadataSource: ProviderCircuitBreaker],
        breakerPolicy: ProviderCircuitBreaker.Policy = ProviderCircuitBreaker.Policy()
    ) {
        self.resultCache = resultCache
        self.breakers = breakers
        var seed: [ProviderBreakerKey: ProviderCircuitBreaker] = [:]
        for (source, breaker) in breakers {
            seed[ProviderBreakerKey(source: source)] = breaker
        }
        self.breakerRegistry = ProviderBreakerRegistry(
            seed: seed,
            makeBreaker: { ProviderCircuitBreaker(policy: breakerPolicy) }
        )
    }

    public static func makeDefault(
        breakerPolicy: ProviderCircuitBreaker.Policy = ProviderCircuitBreaker.Policy(),
        resultCache: ProviderResultCache = ProviderResultCache()
    ) -> MetadataProviderRuntime {
        var breakers: [MetadataSource: ProviderCircuitBreaker] = [:]
        for source in ProductionMetadataProviders.defaultSources {
            breakers[source] = ProviderCircuitBreaker(policy: breakerPolicy)
        }
        return MetadataProviderRuntime(
            resultCache: resultCache,
            breakers: breakers,
            breakerPolicy: breakerPolicy
        )
    }

    public func breakerStates(
        tmdbCredentialID: String? = nil
    ) async -> [MetadataEnrichmentDiagnosticsSnapshot.ProviderBreakerState] {
        var states: [MetadataEnrichmentDiagnosticsSnapshot.ProviderBreakerState] = []
        for source in ProductionMetadataProviders.defaultSources {
            let breaker: ProviderCircuitBreaker?
            if source == .tmdb, let credentialID = tmdbCredentialID {
                breaker = breakerRegistry.existingBreaker(
                    for: ProviderBreakerKey(source: .tmdb, credentialID: credentialID)
                ) ?? breakers[source]
            } else {
                breaker = breakers[source]
            }
            guard let breaker else { continue }
            let state = await breaker.trippedState
            states.append(
                MetadataEnrichmentDiagnosticsSnapshot.ProviderBreakerState(
                    source: source,
                    isTripped: state.isTripped,
                    trippedReason: state.reason.map(Self.describe)
                )
            )
        }
        return states
    }

    public func resultCacheEntryCount() async -> Int {
        await resultCache.count
    }

    public func invalidateCredential(_ credentialID: String) async {
        await resultCache.invalidate(credential: credentialID)
        await breakerRegistry.resetBreakers(credentialID: credentialID)
    }

    private static func describe(_ kind: ProviderFailureKind) -> String {  // l10n:content — developer-facing diagnostic label, currently unused
        switch kind {
        case .transient: return "unavailable"
        case .unauthorized: return "unauthorized"
        case .rateLimited: return "rate limited"
        }
    }
}

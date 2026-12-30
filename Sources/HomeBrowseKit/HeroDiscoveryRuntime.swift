import CoreModels
import CoreNetworking
import CoreSecureStore
import Foundation
import HeroKit
import MetadataKit

/// Public discovery is cached upstream. Ownership and watch state are resolved
/// per active account/profile and never written back to that public cache.
public struct HeroDiscoveryRuntime: Sendable {
    private let library: HeroLibraryResolver
    private let discovery: HeroDiscoveryContentProviding
    private let allowsDiscovery: @Sendable () async -> Bool

    public init(
        accounts: [ResolvedAccount],
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        discovery: HeroDiscoveryContentProviding? = nil,
        allowsDiscovery: @escaping @Sendable () async -> Bool = { true }
    ) {
        library = HeroLibraryResolver(accounts: accounts, identitySources: identitySources, allowsDiscovery: allowsDiscovery)
        self.allowsDiscovery = allowsDiscovery
        self.discovery = discovery ?? { request, sources in
            await Self.discoverPublicCandidates(request, sources: sources)
        }
    }

    public func candidates(
        _ request: HeroDiscoveryRequest,
        sources: [HeroDiscoverySource],
        hideWatched: Bool,
        visibility: HomeLibraryVisibility = .default
    ) async -> [MediaItem] {
        let enabled = HeroDiscoverySource.normalized(sources)
        guard !Task.isCancelled, request.limit > 0, !enabled.isEmpty,
              await allowsDiscovery() else { return [] }
        let fetched = await discovery(request, enabled)
        guard request.pass != .publicPreload, !Task.isCancelled, await allowsDiscovery() else { return [] }
        let external = Array(fetched.lazy
            .filter { $0.kind == .movie || $0.kind == .series }
            .prefix(request.limit)
            .map(HeroLibraryResolver.publicCandidate))
        return await resolveLibrarySources(in: external, hideWatched: hideWatched, visibility: visibility)
    }

    public func resolveLibraryCopies(
        of items: [MediaItem], hideWatched: Bool, visibility: HomeLibraryVisibility = .default
    ) async -> [MediaItem] {
        guard !Task.isCancelled, await allowsDiscovery() else { return [] }
        let external = Array(items.lazy
            .filter { $0.kind == .movie || $0.kind == .series }
            .map(HeroLibraryResolver.publicCandidate))
        return await resolveLibrarySources(in: external, hideWatched: hideWatched, visibility: visibility)
    }

    public func resolveLibrarySources(
        in candidates: [MediaItem], hideWatched: Bool = false,
        visibility: HomeLibraryVisibility = .default
    ) async -> [MediaItem] {
        await library.resolveLibrarySources(in: candidates, hideWatched: hideWatched, visibility: visibility)
    }

    private static func discoverPublicCandidates(
        _ request: HeroDiscoveryRequest, sources: [HeroDiscoverySource]
    ) async -> [MediaItem] {
        await productionCandidates(request, sources: sources, configurationLoader: {
            let config = MetadataProviderConfig.resolved()
            guard sources.contains(.tmdb) else { return config }
            let store = TMDBUserKeyStore(
                secureStore: KeychainStore(service: "com.plozz.app.household")
            )
            return config.withUserToken(store.load())
        }, discover: { request, sources, config in
            await ProductionHeroDiscovery.discover(request, sources: sources, providerConfig: config)
        })
    }

    /// The small seam keeps synchronous secure-store access off MainActor and
    /// lets tests verify that boundary without touching the real Keychain.
    package static func productionCandidates(
        _ request: HeroDiscoveryRequest,
        sources: [HeroDiscoverySource],
        configurationLoader: @escaping @Sendable () -> MetadataProviderConfig,
        discover: @escaping @Sendable (HeroDiscoveryRequest, [HeroDiscoverySource], MetadataProviderConfig) async -> [MediaItem]
    ) async -> [MediaItem] {
        guard !Task.isCancelled else { return [] }
        let configTask = Task.detached(priority: .utility) { configurationLoader() }
        return await withTaskCancellationHandler {
            let config = await configTask.value
            guard !Task.isCancelled else { return [] }
            let items = await discover(request, sources, config)
            return Task.isCancelled ? [] : items
        } onCancel: {
            configTask.cancel()
        }
    }
}

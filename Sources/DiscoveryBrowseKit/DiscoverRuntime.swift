import CoreModels
import CoreNetworking
import CoreSecureStore
import HeroKit
import Foundation
import MetadataKit
import SeerService

@MainActor
public enum DiscoverRuntime {
    public static func makeModel(
        namespace: String?,
        accounts: [ResolvedAccount],
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        visibility: HomeLibraryVisibility,
        seer: SeerService,
        language: String,
        defaults: UserDefaults = .standard,
        pendingWatchMutations: @escaping @Sendable () async -> [WatchMutation],
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) -> DiscoverBrowseModel {
        let revision = seer.connectionRevision
        let configured = seer.isConfigured
        let current: @MainActor @Sendable () -> Bool = {
            isCurrent() && seer.connectionRevision == revision
        }
        let resolve: DiscoverBrowseModel.LibraryResolver = { items, lookup in
            await resolveLibrarySources(items, accounts: accounts, identitySources: identitySources,
                                        visibility: visibility, lookup: lookup, isCurrent: current)
        }
        return DiscoverBrowseModel(
            store: DiscoverFiltersStore(namespace: namespace, defaults: defaults),
            isCurrent: current,
            trackerHistory: accounts.lazy.compactMap { $0.provider.trackerWatchHistory }.first,
            prioritizesOpeningCards: accounts.contains { $0.provider.kind == .jellyfin },
            pendingWatchedStates: {
                await pendingWatchMutations()
                    .sorted { $0.capturedAt < $1.capturedAt }
                    .compactMap(MediaItemMutation.init(watchMutation:))
            },
            resolveLibrarySources: resolve
        ) { feed, page in
            guard current() else { throw CancellationError() }
            let result: DiscoverPage
            if configured {
                result = try await seer.discover(feed, page: page, language: language)
            } else {
                do {
                    result = try await publicPage(feed, page: page, language: language)
                } catch let error as MetadataDiscoveryHTTPError {
                    switch error {
                    case .status(429, let delay): throw AppError.rateLimited(retryAfter: delay)
                    case .status(401, _), .status(403, _): throw DiscoverFeedError.metadataUnavailable
                    case .status: throw AppError.serverUnreachable
                    case .invalidResponse, .responseTooLarge: throw AppError.invalidResponse
                    }
                }

            }
            try Task.checkCancellation()
            guard current() else { throw CancellationError() }
            return result
        }
    }

    package nonisolated static func resolveLibrarySources(
        _ items: [MediaItem], accounts: [ResolvedAccount],
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        visibility: HomeLibraryVisibility, lookup: DiscoverBrowseModel.LibraryLookup = .catalog,
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async -> [MediaItem] {
        guard !Task.isCancelled, await isCurrent() else { return [] }
        let accountIDs = Set(accounts.map(\.account.id))
        let resolver = HeroLibraryResolver(accounts: accounts, identitySources: { item in
            identitySources(item).filter { accountIDs.contains($0.accountID) }
        }, allowsDiscovery: { await isCurrent() })
        var result = await resolver.resolveLibrarySources(in: items, visibility: visibility)
        guard result.count == items.count, !Task.isCancelled, await isCurrent() else { return [] }
        // On an index update, revalidate the changed index, not every title search
        // on every previously loaded page. Recover a lost prior copy if necessary.
        let missing = result.indices.filter {
            !result[$0].locallyValidatedPlayableSource && (lookup != .indexUpdate || items[$0].locallyValidatedPlayableSource)
                && MediaItemIdentity.hasStrongRetargetIdentity(items[$0])
        }
        guard !missing.isEmpty else { return result }
        // This lookup belongs to this page and viewer only. Never publish search
        // suggestions to the shared identity index or cache them as ownership.
        let suggestions = IdentityIndex()
        let candidates = missing.map { items[$0] }
        let scope = LibraryMatchScope(accountIDs: accountIDs, disabledKeys: visibility.disabledKeys)
        for account in accounts {
            guard let provider = account.provider as? any LibraryCatalogCandidateProviding else { continue }
            do {
                for kind in [MediaItemKind.movie, .series] {
                    let titles = candidates.filter { $0.kind == kind }
                    for start in stride(from: 0, to: titles.count, by: 20) {
                        guard !Task.isCancelled, await isCurrent() else { return [] }
                        let batch = Array(titles[start..<min(start + 20, titles.count)])
                        let records = try await provider.libraryCandidates(
                            for: batch, kind: kind, excludingLibraries: scope.disabledLibraryIDs(for: account.account.id)
                        )
                        let eligible = records.filter { item in
                            item.kind == kind && !item.id.isEmpty && item.locallyValidatedPlayableSource
                                && (item.libraryID.map { visibility.isEnabled("\(account.account.id):\($0)") } ?? true)
                        }
                        await suggestions.ingest(eligible, accountID: account.account.id)
                    }
                }
            } catch {
                guard !Task.isCancelled, await isCurrent() else { return [] }
                PlozzLog.app.error("Discover library candidate lookup failed; continuing with verified sources.")
            }
        }
        let snapshot = await suggestions.snapshot()
        let recovery = HeroLibraryResolver(accounts: accounts, identitySources: { item in
            snapshot.sourceRefs(for: item)
        }, allowsDiscovery: { await isCurrent() })
        let recovered = await recovery.resolveLibrarySources(in: candidates, visibility: visibility)
        guard recovered.count == missing.count, !Task.isCancelled, await isCurrent() else { return [] }
        for (index, item) in zip(missing, recovered) { result[index] = item }
        return result
    }

    package static func publicPage(
        _ feed: DiscoverFeed, page: Int, language: String,
        configurationLoader: @escaping @Sendable () -> MetadataProviderConfig = {
            let keys = TMDBUserKeyStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
            return MetadataProviderConfig.resolved().withUserToken(keys.load())
        },
        browse: @escaping @Sendable (DiscoverFeed, Int, String, MetadataProviderConfig) async throws -> DiscoverPage = {
            try await TMDbDiscoveryProvider(access: $3.tmdb).browse($0, page: $1, language: $2)
        }
    ) async throws -> DiscoverPage {
        try Task.checkCancellation()
        let configuration = Task.detached(priority: .utility) { configurationLoader() }
        return try await withTaskCancellationHandler {
            let config = await configuration.value
            try Task.checkCancellation()
            return try await browse(feed, page, language, config)
        } onCancel: {
            configuration.cancel()
        }
    }
}

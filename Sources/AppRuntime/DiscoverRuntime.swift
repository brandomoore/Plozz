import CoreModels
import CoreNetworking
import CoreSecureStore
import FeatureHomeCore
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
        pendingWatchMutations: @escaping @Sendable () async -> [WatchMutation],
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) -> DiscoverBrowseModel {
        let revision = seer.connectionRevision
        let configured = seer.isConfigured
        let current: @MainActor @Sendable () -> Bool = {
            isCurrent() && seer.connectionRevision == revision
        }
        let resolve: DiscoverBrowseModel.LibraryResolver = { items in
            await resolveLibrarySources(items, accounts: accounts, identitySources: identitySources,
                                        visibility: visibility, isCurrent: current)
        }
        return DiscoverBrowseModel(
            store: DiscoverFiltersStore(namespace: namespace),
            isCurrent: current,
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
            let items = await resolve(result.items)
            try Task.checkCancellation()
            guard current() else { throw CancellationError() }
            return DiscoverPage(items: items, nextPage: result.nextPage)
        }
    }

    nonisolated static func resolveLibrarySources(
        _ items: [MediaItem], accounts: [ResolvedAccount],
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        visibility: HomeLibraryVisibility, isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async -> [MediaItem] {
        guard !Task.isCancelled, await isCurrent() else { return [] }
        let accountIDs = Set(accounts.map(\.account.id))
        let indexedSources: @Sendable (MediaItem) -> [MediaSourceRef] = { item in
            identitySources(item).filter { accountIDs.contains($0.accountID) }
        }
        // This lookup belongs to this page and viewer only. Never publish search
        // suggestions to the shared identity index or cache them as ownership.
        let suggestions = IdentityIndex()
        var libraryBySource: [String: String] = [:]
        var titlesByKind: [MediaItemKind: Set<String>] = [:]
        if accounts.contains(where: { $0.provider is any LibraryTitleBatchProviding }) {
            for item in items where item.kind == .movie || item.kind == .series {
                guard MediaItemIdentity.hasStrongRetargetIdentity(item), indexedSources(item).isEmpty else { continue }
                for title in [item.title, item.originalTitle] {
                    if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                        titlesByKind[item.kind, default: []].insert(title)
                    }
                }
            }
        }
        for account in accounts {
            guard let provider = account.provider as? any LibraryTitleBatchProviding else { continue }
            do {
                for kind in [MediaItemKind.movie, .series] {
                    guard let titles = titlesByKind[kind]?.sorted() else { continue }
                    for start in stride(from: 0, to: titles.count, by: 20) {
                        guard !Task.isCancelled, await isCurrent() else { return [] }
                        let batch = Array(titles[start..<min(start + 20, titles.count)])
                        let records = try await provider.libraryCandidates(titles: batch, kind: kind)
                        var eligible: [MediaItem] = []
                        for item in records where item.kind == kind && !item.id.isEmpty && item.locallyValidatedPlayableSource {
                            if let library = item.libraryID {
                                guard visibility.isEnabled("\(account.account.id):\(library)") else { continue }
                                libraryBySource["\(account.account.id):\(item.id)"] = library
                            }
                            eligible.append(item)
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
        let resolver = HeroDiscoveryRuntime(accounts: accounts, identitySources: { [libraryBySource] item in
            let indexed = indexedSources(item)
            guard indexed.isEmpty else { return indexed }
            return snapshot.sourceRefs(for: item).map { source in
                var ref = source
                ref.libraryID = libraryBySource[source.id]
                return ref
            }
        }, allowsDiscovery: { await isCurrent() })
        return await resolver.resolveLibrarySources(in: items, visibility: visibility)
    }

    static func publicPage(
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

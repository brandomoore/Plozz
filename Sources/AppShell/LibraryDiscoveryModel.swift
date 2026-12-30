#if canImport(SwiftUI)
import Foundation
import Observation
import CoreModels
import FeatureHome
import FeatureSettings

@MainActor
@Observable
final class LibraryDiscoveryModel {
    private(set) var state: LoadState<[AggregatedLibrary]> = .idle
    private(set) var failures: [String: AppError] = [:]
    private(set) var canSkipSelection = false

    private let aggregator = HomeAggregator()
    private var loadGeneration = UUID()
    private let navigationDiscovery = NavigationLibraryDiscovery()

    func refreshNavigationLibraries(
        from accounts: [ResolvedAccount],
        expectedAccountIDs: Set<String> = [],
        navigation: NavigationStyleSettingsModel,
        settings: DiscoveredLibrariesStore,
        changedAccountID: String? = nil,
        isCurrent: () -> Bool
    ) async -> Bool {
        guard !Task.isCancelled, isCurrent() else { return false }
        let accountIDs = Set(accounts.map(\.account.id)).union(expectedAccountIDs)
        let cached = cachedLibraries(from: accounts)
        settings.seed(libraries: cached.libraries, cachedAccountIDs: cached.accountIDs, accountIDs: accountIDs)
        let request = settings.beginRefresh(accountIDs: accountIDs.subtracting(cached.accountIDs))
        defer { settings.cancelRefresh(request) }
        guard let discovered = await navigationDiscovery.refresh(
            from: accounts, expectedAccountIDs: expectedAccountIDs, navigation: navigation, isCurrent: isCurrent
        ) else { return false }
        settings.finishRefresh(
            with: discovered.libraries,
            unreachableAccountIDs: discovered.unreachableAccountIDs,
            failures: discovered.failures,
            request: request
        )
        return !navigation.contentLibraries.isEmpty || discovered.unreachableAccountIDs.isEmpty
    }

    func libraryDiscovery(
        from accounts: [ResolvedAccount], expectedAccountIDs: Set<String> = []
    ) async -> HomeAggregator.LibraryDiscovery {
        await aggregator.libraryDiscovery(from: accounts, expectedAccountIDs: expectedAccountIDs)
    }

    func cachedLibraries(
        from accounts: [ResolvedAccount]
    ) -> (libraries: [AggregatedLibrary], accountIDs: Set<String>) {
        HomeAggregator.cachedLibraries(from: accounts)
    }

    func libraries(from accounts: [ResolvedAccount]) async -> [AggregatedLibrary] {
        await aggregator.libraries(from: accounts)
    }

    func load(
        from accounts: [ResolvedAccount], expectedAccountIDs: Set<String> = [],
        isCurrent: () -> Bool = { true }
    ) async {
        let generation = UUID()
        loadGeneration = generation
        failures = [:]
        let cached = cachedLibraries(from: accounts)
        state = cached.libraries.isEmpty
            ? (Set(accounts.map(\.account.id)).union(expectedAccountIDs).isSubset(of: cached.accountIDs) ? .empty : .loading)
            : .loaded(cached.libraries)
        canSkipSelection = false
        let discovery = await aggregator.libraryDiscovery(from: accounts, expectedAccountIDs: expectedAccountIDs)
        guard !Task.isCancelled, generation == loadGeneration, isCurrent() else { return }
        canSkipSelection = discovery.canSkipSelection(for: accounts)
        failures = discovery.failures
        if discovery.libraries.isEmpty, !discovery.unreachableAccountIDs.isEmpty {
            state = .failed(.serverUnreachable)
        } else {
            state = discovery.libraries.isEmpty ? .empty : .loaded(discovery.libraries)
        }
    }
}
#endif

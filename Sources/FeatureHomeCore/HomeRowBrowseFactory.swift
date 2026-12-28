import CoreModels
import HomeBrowseKit

extension HomeRowBrowseFactory {
    static func make(
        _ row: HomePresentationRow, accounts: [ResolvedAccount], visibility: HomeLibraryVisibility,
        libraries: [AggregatedLibrary] = [],
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        snapshotProvider: (@MainActor () -> [MediaItem]?)? = nil,
        pendingWatchMutations: @escaping @Sendable () async -> [WatchMutation],
        recommendationScope: HomeRecommendationScope? = nil,
        homeSnapshot: @escaping HomeContentPageLoader.HomeSnapshot = { _ in throw AppError.notFound },
        allowHiddenSource: Bool = false,
        isCurrent: @escaping @MainActor () -> Bool
    ) -> HomeRowBrowseModel {
        make(
            row, accounts: accounts, visibility: visibility, libraries: libraries,
            identitySources: identitySources, snapshotProvider: snapshotProvider,
            pendingHistory: {
                let pending = await pendingWatchMutations()
                guard !pending.isEmpty else { return nil }
                let history = HomeViewModel.PendingHistory(pending)
                return { history.dismisses($0) }
            },
            recommendationScope: recommendationScope, homeSnapshot: homeSnapshot,
            allowHiddenSource: allowHiddenSource, isCurrent: isCurrent
        )
    }
}

import CoreModels
import CoreUI
import SwiftUI

public extension HomeRowChoice {
    var displayName: Text {
        localizedTitle.map(Text.init) ?? Text(verbatim: title)
    }
}

public extension HomeRow {
    var displayName: Text {
        customTitle.map { Text(verbatim: $0) } ?? Text(title)
    }
}

package extension HomeViewModel {
    func refreshStatus(for row: HomeRow) -> MediaRowRefreshStatus? {
        switch row.kind {
        case .continueWatching:
            return refreshStatus(
                pending: isRefreshingContinueWatching, failure: rowFailures[.continueWatching],
                report: continueWatchingDiagnostic.map(PlaybackDiagnosticReport.library)
            )
        case .recentlyAdded where !row.items.isEmpty:
            return refreshStatus(pending: isRefreshingRecentlyAdded, failure: row.failure)
        default: return nil
        }
    }

    func refreshStatus(for row: HomeLibrarySectionGroup.Row) -> MediaRowRefreshStatus? {
        guard !row.section.items.isEmpty else { return nil }
        return refreshStatus(pending: isRefreshing && row.isPending, failure: row.refreshFailure)
    }

    private func refreshStatus(
        pending: Bool, failure: AppError?, report: PlaybackDiagnosticReport? = nil
    ) -> MediaRowRefreshStatus {
        .init(isRefreshing: pending, failure: failure, report: report,
              onRetry: { Task { await self.load(showLoadingState: false) } })
    }
}

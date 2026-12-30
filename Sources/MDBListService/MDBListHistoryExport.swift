import CoreModels
import Foundation

extension MDBListHistoryExportTarget {
    // MDBList's /sync/state accepts only TMDb IDs for individual episodes.
    var exportID: Int? { season == nil ? ids.tmdb : episodeIDs?.tmdb }
}

extension MDBListService {
    public func makeHistoryExportSession(
        source: TrackerServerHistorySource, store: DurableLocalStateStore
    ) throws -> TrackerHistoryExportSession<MDBListHistoryExportTarget> {
        try source.requireCurrent()
        guard let admission = historyActivationID, let connectionID, let client,
              source.scope.profileID == (namespace ?? ProfileStore.defaultProfileID) else {
            throw TrackerHistoryError.scopeChanged
        }
        let current: @MainActor @Sendable () throws -> Void = { [weak self] in
            try source.requireCurrent()
            guard self?.historyActivationID == admission else { throw TrackerHistoryError.scopeChanged }
        }
        let validate: @Sendable () async throws -> Void = { try await current() }
        return .init(
            trackerID: historySyncTrackerID, trackerName: "MDBList",
            connectionID: connectionID, snapshotConnectionID: admission,
            source: source, store: store, preservesWatchDates: true,
            isConnected: { [weak self] in self?.historyActivationID == admission },
            supports: { MDBListHistoryExportTarget(item: $0)?.exportID != nil },
            readAll: { [weak self] in
                try current()
                guard let self else { throw TrackerHistoryError.scopeChanged }
                return try await self.historySnapshot(expectedConnectionID: admission)
            },
            resolve: { item in
                try current()
                guard let target = MDBListHistoryExportTarget(item: item), target.exportID != nil else {
                    throw TrackerHistoryExportError.unsupported
                }
                return target
            },
            readTarget: { target in
                try await MDBListClient.$validateScope.withValue(validate) { try await client.exportState(target) }
            },
            write: { target, date, _, authorize in
                try await authorize()
                do {
                    try await MDBListClient.$validateScope.withValue(validate) {
                        try await client.setWatched(true, target: target, at: date)
                    }
                } catch AppError.rateLimited(let delay) {
                    throw TrackerHistoryExportError.notWritten(.rateLimited(retryAfter: delay))
                } catch AppError.unauthorized {
                    throw TrackerHistoryExportError.notWritten(.unauthorized)
                } catch {
                    try current()
                    throw TrackerHistoryExportError.uncertainWrite
                }
            }
        )
    }
}

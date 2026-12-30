import CoreModels
import Foundation

public extension PublicMetaDBService {
    var historyConnectionID: String? { phase == .connected ? connectionID?.uuidString : nil }

    var historySyncIdentity: TrackerHistorySyncIdentity? {
        historyConnectionID.map { .init(trackerID: "publicmetadb", connectionID: $0) }
    }

    func historySnapshot(expectedConnectionID: String) async throws -> TrackerHistorySnapshot {
        guard historyConnectionID == expectedConnectionID else { throw TrackerHistoryError.scopeChanged }
        let snapshot = try await historySnapshot()
        guard historyConnectionID == expectedConnectionID,
              snapshot.connectionID == expectedConnectionID else { throw TrackerHistoryError.scopeChanged }
        return snapshot
    }

    func historySnapshot() async throws -> TrackerHistorySnapshot {
        guard let connectionID, let historyPages else { throw PublicMetaDB.Failure.disconnected }
        let client = try confirmedTrackingClient(connectionID)
        let watches = try await historyPages.watches.read(client: client)
        let resumes = try await historyPages.resumes.read(client: client)
        try Task.checkCancellation()
        guard self.connectionID == connectionID else { throw PublicMetaDB.Failure.connectionChanged }
        var episodeIdentities: [PublicMetaDB.Content: [MediaIdentity]] = [:]
        if let resolveEpisodeIdentity {
            let episodes = Set((watches.map(\.value.content) + resumes.map(\.value.content)).filter {
                $0.mediaType == .tv && $0.isPlayable
            })
            try await withThrowingTaskGroup(of: (PublicMetaDB.Content, [MediaIdentity]?).self) { group in
                var pending = episodes.makeIterator()
                func enqueue() {
                    guard let content = pending.next() else { return }
                    group.addTask {
                        try Task.checkCancellation()
                        let item = try await resolveEpisodeIdentity(content)
                        return (content, try item.map { try PublicMetaDBEpisodeIdentity(content: content, item: $0).identities })
                    }
                }
                for _ in 0..<min(episodes.count, 4) { enqueue() }
                while let (content, ids) = try await group.next() {
                    _ = try confirmedTrackingClient(connectionID)
                    episodeIdentities[content] = ids
                    enqueue()
                }
            }
        }
        var observations: [TrackerHistoryObservation] = []
        observations.reserveCapacity(watches.count + resumes.count)
        for record in watches {
            observations.append(try record.value.content.observation(
                recordID: "watched/\(record.id)", identities: episodeIdentities[record.value.content],
                fact: .watched(at: record.value.watchedAt)
            ))
        }
        for record in resumes {
            let updated: Date?
            if let value = record.updated {
                updated = try PublicMetaDBClient.decoder().decode(Date.self, from: PublicMetaDBClient.encode(value))
            } else {
                updated = nil
            }
            observations.append(try record.value.content.observation(
                recordID: "resume/\(record.id)", identities: episodeIdentities[record.value.content],
                fact: .resume(
                    seconds: record.value.positionMilliseconds / 1_000,
                    runtime: record.value.runtimeMilliseconds / 1_000, updatedAt: updated
                )
            ))
        }
        return try TrackerHistorySnapshot(
            trackerID: "publicmetadb", connectionID: connectionID.uuidString,
            observations: observations, expectedCount: watches.count + resumes.count
        )
    }

    package func canRemoveWatches(_ records: [TrackerHistoryObservation], for item: MediaItem) -> Bool {
        (1...50).contains(records.count) && records.allSatisfy {
            guard case .watched = $0.fact else { return false }
            return $0.recordID.hasPrefix("watched/") && $0.matches(item)
        }
    }

    package func removeWatches(_ records: [TrackerHistoryObservation], for item: MediaItem,
                               validate: @escaping @MainActor @Sendable () throws -> Void) async throws {
        try validate()
        guard canRemoveWatches(records, for: item), let connectionID, let grant = historyActivationID else {
            throw TrackerHistoryError.invalidSelection
        }
        let client = try confirmedTrackingClient(connectionID)
        let current: @MainActor @Sendable () throws -> Void = { [weak self] in
            try validate()
            guard self?.historyActivationID == grant, self?.connectionID == connectionID else {
                throw TrackerHistoryError.scopeChanged
            }
        }
        try await PublicMetaDBOperationAuthorization.$current.withValue({ _ in try await current() }) {
            try await client.withMutationTransaction {
                let plays = try await client.completeHistory()
                let selected = try records.map { observation in
                    guard let play = plays.first(where: { "watched/\($0.id)" == observation.recordID }),
                          try play.value.content.observation(recordID: observation.recordID,
                                                             identities: observation.verifiedEpisodeIdentities,
                                                             fact: .watched(at: play.value.watchedAt)) == observation
                    else { throw TrackerHistoryError.stalePreview }
                    return play
                }
                for play in selected {
                    try await self.deleteHistoryPlayLocked(play, expectedConnectionID: connectionID, client: client)
                }
            }
        }
    }
}

private extension PublicMetaDB.Content {
    func observation(
        recordID: String, identities: [MediaIdentity]?, fact: TrackerHistoryObservation.Fact
    ) throws -> TrackerHistoryObservation {
        guard isPlayable else { throw PublicMetaDB.Failure.incompleteResponse }
        let source: String
        if let season, let episode {
            source = "series-tmdb:s\(season)e\(episode)"
        } else {
            source = "tmdb"
        }
        return try TrackerHistoryObservation(
            recordID: recordID, kind: mediaType == .movie ? .movie : .episode,
            identities: [.external(source: source, value: String(tmdbID))],
            season: season, episode: episode, episodeOrdering: mediaType == .tv ? .tmdb : nil,
            verifiedEpisodeIdentities: identities, fact: fact
        )
    }
}

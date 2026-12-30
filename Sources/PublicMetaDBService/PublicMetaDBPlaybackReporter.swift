import CoreModels
import CoreNetworking
import Foundation

actor PublicMetaDBPlaybackReporter {
    private let client: PublicMetaDBClient
    private let store: DurableLocalStateStore
    private let operations = ConcurrencyLimiter(limit: 1)
    private let resolveEpisodeIdentity: PublicMetaDBEpisodeIdentity.Resolving?

    init(
        client: PublicMetaDBClient, store: DurableLocalStateStore,
        resolveEpisodeIdentity: PublicMetaDBEpisodeIdentity.Resolving? = nil
    ) {
        self.client = client
        self.store = store
        self.resolveEpisodeIdentity = resolveEpisodeIdentity
    }

    private struct ObservedResume: Codable, Equatable {
        let id: String
        let position: Double
        let duration: Double
        let updatedAt: Date?
    }

    private struct ResumeAttempt: Codable {
        let sampleID: UUID
        let capturedAt: Date
        let resume: PublicMetaDB.Resume
    }

    private struct Receipt: DurableLocalStateValue {
        static let durableLocalStateSchemaID = "com.plozz.publicmetadb-playback.v1"
        let content: PublicMetaDB.Content
        var resumeAttempt: ResumeAttempt?
        var lastResume: ObservedResume?
        var resumeCapturedAt: Date?
        var watchAttemptedAt: Date?
        var baselineWatchIDs: Set<String>?
        var confirmedWatchID: String?
        var episodeIdentity: PublicMetaDBEpisodeIdentity?
    }

    func report(_ delivery: TrackerPlaybackDelivery) async throws {
        try await operations.run { [self] in
            do {
                try await client.withMutationTransaction {
                    try await self.deliver(delivery)
                }
            }
            catch let error as TrackerPlaybackDeliveryError { throw error }
            catch AppError.rateLimited(let delay) { throw TrackerPlaybackDeliveryError.retryAfter(delay) }
            catch let error as PublicMetaDB.Failure {
                switch error {
                case .invalidKey, .disconnected, .connectionChanged:
                    throw TrackerPlaybackDeliveryError.connectionChanged
                case .uncertainWrite: throw TrackerPlaybackDeliveryError.unconfirmed
                case .blocked: throw TrackerPlaybackDeliveryError.accessDenied
                case .invalidInput: throw TrackerPlaybackDeliveryError.unsupportedIdentity
                default: throw error
                }
            }
        }
    }

    func markWatched(_ edit: TrackerHistoryEdit, profileID: String) async throws {
        let intent = edit.item
        let item = MediaItem(
            id: "manual", title: "", kind: intent.kind, seasonNumber: intent.seasonNumber,
            episodeNumber: intent.episodeNumber, episodeNumberEnd: intent.episodeNumberEnd,
            episodeOrdering: intent.episodeOrdering, providerIDs: intent.providerIDs
        )
        guard let id = edit.receiptID, edit.watched,
              let content = PublicMetaDB.Content.matching(item) ?? PublicMetaDB.Content.episodeCandidate(item),
              content.isPlayable else { throw TrackerPlaybackDeliveryError.unsupportedIdentity }
        if item.kind == .episode, item.episodeOrdering != .tmdb {
            guard let reference = try await resolveEpisodeIdentity?(content),
                  try PublicMetaDBEpisodeIdentity(content: content, item: reference).matches(item) else {
                throw TrackerPlaybackDeliveryError.unsupportedIdentity
            }
        }
        let key = try DurableLocalStateKey(
            collection: .trackerDeliveryReceipt,
            scope: .source(profileID: profileID, sourceID: edit.admission), recordID: id.uuidString
        )
        try await client.withMutationTransaction {
            try await self.markWatched(content, at: edit.capturedAt, key: key)
        }
    }

    private func markWatched(_ content: PublicMetaDB.Content, at date: Date, key: DurableLocalStateKey) async throws {
        var receipt = try store.load(Receipt.self, for: key) ?? Receipt(content: content)
        guard receipt.content == content else { throw TrackerPlaybackDeliveryError.unsupportedIdentity }
        try await reportWatch(completedAt: date, startedAt: nil, receipt: &receipt, key: key)
    }

    private func deliver(_ delivery: TrackerPlaybackDelivery) async throws {
        try delivery.sample.validate()
        let content = try Self.candidateContent(delivery.sample)
        let key = try DurableLocalStateKey(
            collection: .trackerDeliveryReceipt,
            scope: .source(profileID: delivery.serverScope.profileID, sourceID: delivery.connectionID),
            recordID: delivery.id.uuidString
        )
        var receipt = try store.load(Receipt.self, for: key) ?? Receipt(content: content)
        guard receipt.content == content else { throw TrackerPlaybackDeliveryError.unsupportedIdentity }
        if delivery.sample.kind == .episode, delivery.sample.ordering != .tmdb,
           receipt.episodeIdentity == nil, let resolveEpisodeIdentity,
           let item = try await resolveEpisodeIdentity(content) {
            receipt.episodeIdentity = try PublicMetaDBEpisodeIdentity(content: content, item: item)
        }
        _ = try Self.content(delivery.sample, confirmedEpisode: receipt.episodeIdentity)
        try await reportResume(delivery.sample, receipt: &receipt, key: key)
        if let completedAt = delivery.completedAt {
            try await reportWatch(
                completedAt: completedAt, startedAt: delivery.sample.startedAt,
                receipt: &receipt, key: key
            )
        }
    }

    static func content(
        _ sample: TrackerPlaybackSample, confirmedEpisode: PublicMetaDBEpisodeIdentity? = nil
    ) throws -> PublicMetaDB.Content {
        let content = try candidateContent(sample)
        if sample.kind == .episode, sample.ordering != .tmdb {
            let item = MediaItem(
                id: sample.id.uuidString, title: "", kind: sample.kind,
                seasonNumber: sample.season, episodeNumber: sample.episode,
                episodeNumberEnd: sample.episodeEnd, episodeOrdering: sample.ordering,
                providerIDs: sample.providerIDs
            )
            guard confirmedEpisode?.content == content, confirmedEpisode?.matches(item) == true else {
                throw TrackerPlaybackDeliveryError.unsupportedIdentity
            }
        }
        return content
    }

    private static func candidateContent(_ sample: TrackerPlaybackSample) throws -> PublicMetaDB.Content {
        let namespace: ProviderIDNamespace = sample.kind == .movie ? .tmdb : .seriesTmdb
        guard let id = PublicMetaDB.Content.resolvedTMDBID(sample.providerIDs, namespace: namespace) else {
            throw TrackerPlaybackDeliveryError.unsupportedIdentity
        }
        if sample.kind == .movie { return try .init(tmdbID: id, mediaType: .movie) }
        guard sample.kind == .episode,
              sample.episodeEnd == nil || sample.episodeEnd == sample.episode,
              let season = sample.season, let episode = sample.episode else {
            throw TrackerPlaybackDeliveryError.unsupportedIdentity
        }
        return try .init(tmdbID: id, mediaType: .tv, season: season, episode: episode)
    }

    private func reportResume(
        _ sample: TrackerPlaybackSample, receipt: inout Receipt, key: DurableLocalStateKey
    ) async throws {
        guard receipt.resumeCapturedAt.map({ sample.capturedAt > $0 }) ?? true else { return }
        let desired = try PublicMetaDB.Resume(
            content: receipt.content, positionMilliseconds: sample.position * 1_000,
            runtimeMilliseconds: sample.duration * 1_000
        )
        guard desired.expectedDisposition != .ignored else { return }
        var observed = try await readResume(receipt.content)
        if let attempted = receipt.resumeAttempt {
            guard Self.matches(observed, attempted.resume) else { throw TrackerPlaybackDeliveryError.unconfirmed }
            receipt.lastResume = observed
            receipt.resumeCapturedAt = attempted.capturedAt
            receipt.resumeAttempt = nil
            try store.save(receipt, for: key)
            if sample.capturedAt <= attempted.capturedAt { return }
        }
        if Self.matches(observed, desired) {
            receipt.resumeCapturedAt = sample.capturedAt
            try store.save(receipt, for: key)
            return
        }
        if let observed, observed != receipt.lastResume,
           observed.updatedAt.map({ $0 > sample.capturedAt }) ?? true {
            throw TrackerPlaybackDeliveryError.remoteConflict
        }
        let history = try await readHistory(receipt.content)
        guard !history.contains(where: { $0.value.watchedAt.map { $0 > sample.capturedAt } ?? false }) else {
            throw TrackerPlaybackDeliveryError.remoteConflict
        }
        receipt.resumeAttempt = ResumeAttempt(sampleID: sample.id, capturedAt: sample.capturedAt, resume: desired)
        try store.save(receipt, for: key)
        do { _ = try await client.saveResume(desired) }
        catch PublicMetaDB.Failure.uncertainWrite {
            // The receipt remains attempted until an independent read proves the result.
        } catch {
            receipt.resumeAttempt = nil
            try store.save(receipt, for: key)
            throw error
        }
        do {
            observed = try await readResume(receipt.content)
            guard Self.matches(observed, desired) else { throw TrackerPlaybackDeliveryError.unconfirmed }
            receipt.lastResume = observed
            receipt.resumeCapturedAt = sample.capturedAt
            receipt.resumeAttempt = nil
            try store.save(receipt, for: key)
        } catch {
            throw TrackerPlaybackDeliveryError.unconfirmed
        }
    }

    private static func matches(_ observed: ObservedResume?, _ desired: PublicMetaDB.Resume) -> Bool {
        if desired.expectedDisposition == .completed { return observed == nil }
        guard let observed else { return false }
        return abs(observed.position - desired.positionMilliseconds) < 1
            && abs(observed.duration - desired.runtimeMilliseconds) < 1
    }

    private func readResume(_ content: PublicMetaDB.Content) async throws -> ObservedResume? {
        let rows = try await client.completePages(maximumPages: 2) {
            try await self.client.resumePoints(content: content, page: $0, perPage: 500)
        }
        guard rows.count <= 1, rows.allSatisfy({ $0.value.content == content }) else {
            throw PublicMetaDB.Failure.incompleteResponse
        }
        guard let row = rows.first else { return nil }
        let updated = try row.updated.map { try PublicMetaDBClient.date(from: $0) }
        return ObservedResume(
            id: row.id, position: row.value.positionMilliseconds,
            duration: row.value.runtimeMilliseconds, updatedAt: updated
        )
    }

    private func reportWatch(
        completedAt: Date, startedAt: Date?, receipt: inout Receipt, key: DurableLocalStateKey
    ) async throws {
        guard receipt.confirmedWatchID == nil else { return }
        let history = try await readHistory(receipt.content)
        if let attempted = receipt.watchAttemptedAt {
            try confirmWatch(history, at: attempted, receipt: &receipt, key: key)
            return
        }
        if let startedAt {
            guard !history.contains(where: { $0.value.watchedAt.map { $0 >= startedAt } ?? false }) else {
                throw TrackerPlaybackDeliveryError.remoteConflict
            }
        } else if !history.isEmpty {
            // A manual flag is not another viewing. Never create a rewatch or clear a pause.
            return
        }
        receipt.baselineWatchIDs = Set(history.map(\.id))
        receipt.watchAttemptedAt = completedAt
        try store.save(receipt, for: key)
        do {
            if startedAt == nil {
                _ = try await client.backfillWatch(receipt.content, at: .known(completedAt))
            } else {
                _ = try await client.recordWatch(receipt.content, at: .known(completedAt))
            }
        }
        catch PublicMetaDB.Failure.uncertainWrite {
            // Never replay an attempted watched POST, even after process death.
        } catch {
            receipt.watchAttemptedAt = nil
            receipt.baselineWatchIDs = nil
            try store.save(receipt, for: key)
            throw error
        }
        do {
            try confirmWatch(try await readHistory(receipt.content), at: completedAt, receipt: &receipt, key: key)
        } catch { throw TrackerPlaybackDeliveryError.unconfirmed }
    }

    private func readHistory(_ content: PublicMetaDB.Content) async throws -> [PublicMetaDB.Record<PublicMetaDB.Watch>] {
        try await client.completeHistory(content: content)
    }

    private func confirmWatch(
        _ history: [PublicMetaDB.Record<PublicMetaDB.Watch>], at date: Date,
        receipt: inout Receipt, key: DurableLocalStateKey
    ) throws {
        guard let baseline = receipt.baselineWatchIDs else { throw TrackerPlaybackDeliveryError.unconfirmed }
        let added = history.filter { !baseline.contains($0.id) }
        guard added.count == 1, let added = added.first, PublicMetaDB.WatchDate.known(date).matches(added.value.watchedAt) else {
            throw TrackerPlaybackDeliveryError.unconfirmed
        }
        receipt.confirmedWatchID = added.id
        try store.save(receipt, for: key)
    }
}

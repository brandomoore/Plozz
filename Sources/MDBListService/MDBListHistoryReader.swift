import CoreModels
import Foundation

extension MDBListService {
    public var historySyncTrackerID: String { "mdblist" }
    public var historySyncNamespace: String? { namespace }
    public var historyActivationID: String? { permitsTracking() ? trackingAdmissionID : nil }
    public var historyConnectionID: String? { historyActivationID }
    public var trackerEnabled: Bool { isTrackingEnabled }
    public func setTrackerEnabled(_ enabled: Bool) throws { setTrackingEnabled(enabled) }

    public var historySyncIdentity: TrackerHistorySyncIdentity? {
        guard historyActivationID != nil, let connectionID else { return nil }
        return .init(trackerID: historySyncTrackerID, connectionID: connectionID)
    }

    public func historySnapshot(expectedConnectionID: String) async throws -> TrackerHistorySnapshot {
        guard expectedConnectionID == historyConnectionID, let client else { throw TrackerHistoryError.scopeChanged }
        return try await MDBListClient.$validateScope.withValue(validation(for: expectedConnectionID)) {
            let snapshot = try await historyReader.snapshot(client: client, connectionID: expectedConnectionID, disk: historyBaseline)
            try await client.validateConnection()
            return snapshot
        }
    }
}

private struct HistoryActivity: Codable, Sendable {
    let server_time: String
    let watched_at: String?
    let episode_watched_at: String?
    let paused_at: String?
    let episode_paused_at: String?
    let journal_at: String?

    var revision: [String?] { [watched_at, episode_watched_at, paused_at, episode_paused_at, journal_at] }
}

private struct HistoryPage: Decodable, Sendable {
    struct Pagination: Decodable, Sendable {
        let next_cursor: String?
        let has_more: Bool?
        let total: Int?
    }
    let pagination: Pagination
    let movies: [HistoryRow]?
    let episodes: [HistoryRow]?
}

private struct JournalPage: Decodable, Sendable {
    struct Change: Decodable, Sendable {
        let category: String
        let item_type: String
        let ids: MDBListTrackingIDs
        let status: String
        let value_at: String?
        let season: Int?
        let episode: Int?
        let episode_tmdb_id: Int?
        let episode_tvdb_id: Int?
    }
    let requires_full_sync: Bool?
    let journal: [Change]?
    let pagination: HistoryPage.Pagination?
}

private struct HistoryRow: Decodable, Sendable {
    struct Title: Decodable, Sendable {
        let ids: MDBListTrackingIDs
        let title: String?
    }
    struct Episode: Decodable, Sendable {
        let ids: MDBListTrackingIDs?
        let show: Title?
        let season: Int
        let number: Int?
        let episode: Int?
    }
    let movie: Title?
    let show: Title?
    let episode: Episode?
    let last_watched_at: String?
    let watched_at: String?
    let type: String?
    let paused_at: String?
    let updated_at: String?
    let progress: Double?

    func observation(expectedType: String? = nil) throws -> TrackerHistoryObservation {
        let media = expectedType ?? type
        let fact: TrackerHistoryObservation.Fact
        let prefix: String
        if expectedType == nil {
            guard let progress, let stamp = paused_at ?? updated_at else { throw TrackerHistoryError.invalidObservation }
            let date = try parseDate(stamp)
            fact = paused_at == nil ? .resumePercentage(percent: progress, updatedAt: date)
                : .pausedProgress(progress, at: date)
            prefix = "resume"
        } else {
            fact = .watched(at: try (last_watched_at ?? watched_at).map(parseDate))
            prefix = "watch"
        }
        if media == "movie", let movie, episode == nil {
            return try Self.make(prefix, ids: movie.ids, title: movie.title, fact: fact)
        }
        guard media == "episode", movie == nil, let episode, let parent = episode.show ?? show,
              let number = episode.number ?? episode.episode else { throw TrackerHistoryError.invalidObservation }
        return try Self.make(prefix, ids: parent.ids, title: parent.title, season: episode.season,
                             number: number, episodeIDs: episode.ids, fact: fact)
    }

    static func make(
        _ prefix: String, ids: MDBListTrackingIDs, title: String? = nil, season: Int? = nil,
        number: Int? = nil, episodeIDs: MDBListTrackingIDs? = nil, fact: TrackerHistoryObservation.Fact
    ) throws -> TrackerHistoryObservation {
        guard let tmdb = ids.tmdb, tmdb > 0 else { throw TrackerHistoryError.invalidObservation }
        if let season, let number {
            let suffix = ":s\(season)e\(number)"
            return try .init(
                recordID: "\(prefix)/episode/\(tmdb)/\(season)/\(number)", kind: .episode,
                identities: ids.identities(prefix: "series-", suffix: suffix) + (episodeIDs?.identities(suffix: suffix) ?? []),
                sourceTitle: title, season: season, episode: number, episodeOrdering: .tmdb,
                requiresExactEpisodeIdentity: episodeIDs?.externalIDs.isEmpty == false, fact: fact
            )
        }
        guard season == nil, number == nil else { throw TrackerHistoryError.invalidObservation }
        return try .init(recordID: "\(prefix)/movie/\(tmdb)", kind: .movie, identities: ids.identities(),
                         sourceTitle: title, fact: fact)
    }
}

private func parseDate(_ value: String) throws -> Date {
    if let date = try? Date(value, strategy: .iso8601) { return date }
    return try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value)
}

extension MDBListClient {
    func exportState(_ target: MDBListHistoryExportTarget) async throws -> TrackerHistoryExportState {
        struct State: Decodable, Sendable {
            struct Item: Decodable, Sendable {
                let id: Int
                let watched: Bool
                let last_watched_at: String?
            }
            let items: [Item]
            let type: String
            let provider: String
        }
        guard let id = target.exportID else { throw TrackerHistoryExportError.unsupported }
        let state: State = try await post("/sync/state/\(target.mediaType)/tmdb", body: ["ids": [id]])
        guard state.provider == "tmdb", state.type == target.mediaType, state.items.count == 1,
              let row = state.items.first, row.id == id else { throw TrackerHistoryError.incompleteSnapshot }
        let playing: [HistoryRow] = try await get("/sync/now-playing")
        let playback: [HistoryRow] = try await get("/sync/playback")
        var observations = try playback.map { try $0.observation() }.filter(target.matches)
        if row.watched {
            observations.append(try HistoryRow.make(
                "watch", ids: target.ids, season: target.season, number: target.number, episodeIDs: target.episodeIDs,
                fact: .watched(at: try row.last_watched_at.map(parseDate))
            ))
        }
        return try .init(observations: observations, isPlaying: playing.contains { try target.matches($0.observation()) })
    }
}

actor MDBListHistoryReader {
    private struct Cache {
        let connectionID: String
        let disk: TrackerHistoryBaseline?
        let activity: HistoryActivity
        let watches: [String: TrackerHistoryObservation]
    }
    private var cache: Cache?
    private let operations = ConcurrencyLimiter(limit: 1)

    private var generation: UInt64 = 0

    func invalidate(_ disk: TrackerHistoryBaseline?) {
        generation &+= 1
        cache = nil
        disk?.remove()
    }

    func snapshot(client: MDBListClient, connectionID: String, disk: TrackerHistoryBaseline? = nil) async throws -> TrackerHistorySnapshot {
        try await operations.run { try await self.read(client, connectionID: connectionID, disk: disk) }
    }

    private func read(
        _ client: MDBListClient, connectionID: String, disk: TrackerHistoryBaseline?, retryChangedRevision: Bool = true
    ) async throws -> TrackerHistorySnapshot {
        let version = generation
        var baseline = cache?.connectionID == connectionID && cache?.disk == disk ? cache : nil
        let restore = baseline == nil ? disk : nil
        async let saved = restore?.load(HistoryActivity.self)
        let before: HistoryActivity = try await client.get("/sync/last_activities")
        let now = try parseDate(before.server_time)
        if let saved = await saved {
            baseline = Cache(connectionID: connectionID, disk: disk, activity: saved.activity,
                             watches: Dictionary(uniqueKeysWithValues: saved.observations.map { ($0.recordID, $0) }))
        }
        var records: [String: TrackerHistoryObservation]?
        var unchanged = false
        if let cache = baseline {
            let since = try parseDate(cache.activity.server_time)
            if now >= since, now.timeIntervalSince(since) < 30 * 86_400,
               let prior = cache.activity.journal_at, let current = before.journal_at {
                if current == prior,
                   before.watched_at == cache.activity.watched_at,
                   before.episode_watched_at == cache.activity.episode_watched_at {
                    records = cache.watches
                    unchanged = true
                } else if try parseDate(current) > parseDate(prior) {
                    records = try await increment(client, cache: cache)
                }
            }
        }
        let watches: [String: TrackerHistoryObservation]
        if let records { watches = records } else { watches = try await full(client) }
        let playback: [HistoryRow] = try await client.get("/sync/playback")
        let after: HistoryActivity = try await client.get("/sync/last_activities")
        guard generation == version else { throw TrackerHistoryError.stalePreview }
        // The activity stamp can settle during the first read after a bulk edit.
        // Discard that read; never retry the write or publish a mixed revision.
        guard before.revision == after.revision else {
            guard retryChangedRevision else { throw TrackerHistoryError.incompleteSnapshot }
            try Task.checkCancellation()
            return try await read(client, connectionID: connectionID, disk: disk, retryChangedRevision: false)
        }
        let observations = try watches.values.sorted { $0.recordID < $1.recordID } + playback.map { try $0.observation() }
        let result = try TrackerHistorySnapshot(trackerID: "mdblist", connectionID: connectionID,
                                                observations: observations, completeness: .exhaustedPagination)
        try await client.validateConnection()
        guard generation == version else { throw TrackerHistoryError.stalePreview }
        if !unchanged, let disk {
            if before.journal_at != nil { disk.save(before, observations: Array(watches.values)) }
            else { disk.remove() }
        }
        cache = .init(connectionID: connectionID, disk: disk, activity: before, watches: watches)
        return result
    }

    private func full(_ client: MDBListClient) async throws -> [String: TrackerHistoryObservation] {
        var result: [String: TrackerHistoryObservation] = [:]
        for type in ["movie", "episode"] {
            var paging = Paging()
            repeat {
                let page: HistoryPage = try await client.get("/sync/watched", query: paging.query + [
                    .init(name: "mediatype", value: type)
                ])
                guard let rows = type == "movie" ? page.movies : page.episodes else {
                    throw TrackerHistoryError.incompleteSnapshot
                }
                for row in rows {
                    let record = try row.observation(expectedType: type)
                    guard result.updateValue(record, forKey: record.recordID) == nil else {
                        throw TrackerHistoryError.incompleteSnapshot
                    }
                }
                try paging.advance(page.pagination, count: rows.count)
            } while paging.cursor != nil
        }
        return result
    }

    private func increment(_ client: MDBListClient, cache: Cache) async throws -> [String: TrackerHistoryObservation]? {
        var result = cache.watches
        var paging = Paging()
        repeat {
            var query = paging.query
            if paging.cursor == nil { query.append(.init(name: "since", value: cache.activity.server_time)) }
            let page: JournalPage = try await client.get("/sync/journal", query: query)
            if page.requires_full_sync == true { return nil }
            guard let rows = page.journal, let pagination = page.pagination else { throw TrackerHistoryError.incompleteSnapshot }
            for row in rows where row.category == "watched" && ["movie", "episode"].contains(row.item_type) {
                guard ["added", "removed"].contains(row.status),
                      (row.item_type == "episode") == (row.season != nil && row.episode != nil)
                else { throw TrackerHistoryError.invalidObservation }
                let record = try HistoryRow.make(
                    "watch", ids: row.ids, season: row.season, number: row.episode,
                    episodeIDs: .init(tmdb: row.episode_tmdb_id, tvdb: row.episode_tvdb_id),
                    fact: .watched(at: try row.value_at.map(parseDate))
                )
                // A removal retracts MDBList's evidence, never another tracker's
                // watch or a server's independent history.
                result[record.recordID] = row.status == "removed" ? nil : record
            }
            try paging.advance(pagination, count: rows.count)
        } while paging.cursor != nil
        return result
    }

    private struct Paging {
        var cursor: String?
        var cursors = Set<String>()
        var count = 0
        var total: Int?
        var query: [URLQueryItem] {
            var query = [URLQueryItem(name: "limit", value: "1000")]
            if let cursor { query.append(.init(name: "cursor", value: cursor)) }
            return query
        }
        mutating func advance(_ page: HistoryPage.Pagination, count added: Int) throws {
            count += added
            guard count <= 100_000, total == nil || page.total == nil || total == page.total else {
                throw TrackerHistoryError.incompleteSnapshot
            }
            total = total ?? page.total
            cursor = page.next_cursor
            if let cursor {
                guard added > 0, !cursor.isEmpty, cursor.utf8.count <= 2_048, cursors.count < 1_000,
                      cursors.insert(cursor).inserted else { throw TrackerHistoryError.incompleteSnapshot }
            } else if page.has_more == true || total.map({ $0 != count }) == true {
                throw TrackerHistoryError.incompleteSnapshot
            }
        }
    }
}

import CoreModels
import CoreNetworking
import Foundation

package enum TraktHistoryReadPolicy: Sendable {
    case complete, automatic, retry, reconcilePauses

    func decodePage(_ data: Data) throws -> [TraktHistoryRecord] {
        do { return try JSONDecoder.plozz.decode([TraktHistoryRecord].self, from: data) }
        catch is DecodingError where self != .complete {
            return try JSONDecoder.plozz.decode([DisplayRow].self, from: data).map(\.record)
        }
    }

    private struct DisplayRow: Decodable {
        let record: TraktHistoryRecord

        init(from decoder: Decoder) throws {
            if let valid = try? TraktHistoryRecord(from: decoder) {
                record = valid
                return
            }
            let row = try decoder.container(keyedBy: TraktHistoryRecord.CodingKeys.self)
            func absent(_ key: TraktHistoryRecord.CodingKeys) throws -> Bool {
                try !row.contains(key) || row.decodeNil(forKey: key)
            }
            let movie = try? row.decode(DisplayMedia.self, forKey: .movie)
            let show = try? row.decode(DisplayMedia.self, forKey: .show)
            let episode = try? row.decode(DisplayMedia.self, forKey: .episode)
            record = TraktHistoryRecord(
                id: try row.decode(Int.self, forKey: .id),
                type: (try? row.decode(String.self, forKey: .type)) ?? "unsupported",
                movie: try absent(.episode) && absent(.show) ? movie.map { .init(ids: $0.ids) } : nil,
                show: try absent(.movie) ? show.map { .init(ids: $0.ids) } : nil,
                episode: episode.map { .init(season: $0.season, number: $0.number, ids: $0.ids) },
                watchedAt: try? row.decode(String.self, forKey: .watchedAt),
                action: try? row.decode(String.self, forKey: .action),
                pausedAt: try? row.decode(String.self, forKey: .pausedAt),
                progress: try? row.decode(Double.self, forKey: .progress), recovered: true
            )
        }
    }

    private struct DisplayMedia: Decodable {
        let ids: TraktIDs
        let season: Int?
        let number: Int?
        private enum Key: CodingKey { case ids, season, number, trakt, imdb, tmdb, tvdb }

        init(from decoder: Decoder) throws {
            let media = try decoder.container(keyedBy: Key.self)
            let values = try media.nestedContainer(keyedBy: Key.self, forKey: .ids)
            ids = TraktIDs(trakt: try? values.decode(Int.self, forKey: .trakt),
                           imdb: try? values.decode(String.self, forKey: .imdb),
                           tmdb: try? values.decode(Int.self, forKey: .tmdb),
                           tvdb: try? values.decode(Int.self, forKey: .tvdb))
            season = try? media.decode(Int.self, forKey: .season)
            number = try? media.decode(Int.self, forKey: .number)
        }
    }
}

enum TraktHistoryDiagnostics {
    static func incomplete(_ source: StaticString, _ reason: StaticString) -> TrackerHistoryError {
        LibraryDiagnosticJournal.shared.recordHistory(.traktValidation(.init(source, reason)))
        HandoffDiagnostics.emit("TRAKT_HISTORY incomplete source=\(source) reason=\(reason)")
        return .incompleteSnapshot
    }
}

struct TraktCorrectedWatchTotal: Error {
    let ids: Set<Int>
    let count: Int
    let disputedIDs: Set<Int>
    var truncatedTotal: Int?
}

@MainActor
final class TraktHistoryReadCooldown {
    private var until = Date.distantPast
    func requireReady() throws {
        let remaining = until.timeIntervalSinceNow
        if remaining > 0 { throw AppError.rateLimited(retryAfter: remaining) }
    }
    func block(seconds: TimeInterval?) -> Date {
        until = max(until, Date().addingTimeInterval(max(1, seconds ?? 60)))
        return until
    }
}

@MainActor
final class TraktHistoryReadAttempt {
    private let cooldown: TraktHistoryReadCooldown
    private var retriedRateLimit = false
    private var retriedTransient = false
    private var activity = 0, history = 0, playback = 0, summaries = 0
    init(cooldown: TraktHistoryReadCooldown) { self.cooldown = cooldown }
    func retryTransient() async throws -> Bool {
        guard !retriedTransient else { return false }
        retriedTransient = true
        HandoffDiagnostics.emit("TRAKT_HISTORY retry=transient")
        try await waitForRetry(.milliseconds(250))
        return true
    }
    func beginGET(_ path: String) throws {
        try cooldown.requireReady()
        try Task.checkCancellation()
        if path == "/sync/last_activities" { activity += 1 }
        else if path.hasPrefix("/users/me/history") { history += 1 }
        else if path.hasPrefix("/sync/playback") { playback += 1 }
        else if path.hasPrefix("/users/me/watched/") { summaries += 1 }
        else { return }
        let count = activity + history + playback + summaries
        if count.nonzeroBitCount == 1 { reportSnapshotRequests(finished: false) }
    }
    func reportSnapshotRequests(finished: Bool = true) {
        LibraryDiagnosticJournal.shared.recordHistory(.traktRequests(
            activity: activity, watches: history, playback: playback, summaries: summaries, finished: finished
        ))
        guard finished else { return }
        HandoffDiagnostics.emit("TRAKT_HISTORY requests activity=\(activity) watchPages=\(history) playbackPages=\(playback) summaries=\(summaries)")
    }
    func pause(after delay: TimeInterval?) async throws {
        let until = cooldown.block(seconds: delay)
        let remaining = until.timeIntervalSinceNow
        guard !retriedRateLimit, delay != nil, remaining <= 15 else { throw AppError.rateLimited(retryAfter: remaining) }
        retriedRateLimit = true
        TrackerHistoryReadDetail.report?(.waiting(until: until))
        defer { TrackerHistoryReadDetail.report?(nil) }
        try await waitForRetry(.seconds(max(0, remaining)))
    }
    private func waitForRetry(_ delay: Duration) async throws {
        try await Task.sleep(for: delay)
        try cooldown.requireReady()
    }
}

extension TraktClient {
    func readPage(_ endpoint: Endpoint, validate: @Sendable () async throws -> Void) async throws -> (Data, HTTPURLResponse) {
        guard let historyRead, endpoint.method == .get else {
            try await validate()
            return try await http.sendRaw(endpoint, baseURL: config.apiBaseURL)
        }
        while true {
            try await validate()
            try await historyRead.beginGET(endpoint.path)
            let result: (Data, HTTPURLResponse)
            do {
                result = try await http.sendRaw(endpoint, baseURL: config.apiBaseURL)
            } catch AppError.serverUnreachable {
                try await validate()
                guard try await historyRead.retryTransient() else { throw AppError.serverUnreachable }
                continue
            }
            if [500, 502, 503, 504].contains(result.1.statusCode),
               result.1.value(forHTTPHeaderField: "Retry-After") == nil {
                try await validate()
                guard try await historyRead.retryTransient() else { return result }
                continue
            }
            guard result.1.statusCode == 429,
                  case .rateLimited(let delay) = oauthError(data: result.0, response: result.1) else { return result }
            HandoffDiagnostics.emit("TRAKT_HISTORY rate-limited")
            try await validate()
            try await historyRead.pause(after: delay)
        }
    }

    func verifyWatchRanges(
        _ correction: TraktCorrectedWatchTotal, boundary: Date? = nil, accessToken: String, policy: TraktHistoryReadPolicy,
        validateScope: @escaping @Sendable () async throws -> Void
    ) async throws -> (records: [TraktHistoryRecord], complete: Bool) {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        guard let boundary = boundary ?? calendar.dateInterval(of: .year, for: Date())?.start else {
            throw TrackerHistoryError.incompleteSnapshot
        }
        // Overlap by one second so an exclusive boundary cannot drop a play, and accept
        // duplicates only when both copies agree.
        let start = boundary.addingTimeInterval(-1)
        var verified: [Int: TraktHistoryRecord] = [:]
        for (field, cutoff) in [("end_at", boundary), ("start_at", start)] {
            let records: [TraktHistoryRecord] = try await paginatedGET(
                path: "/users/me/history", accessToken: accessToken, requiresCompleteEvidence: true,
                query: [URLQueryItem(name: field, value: cutoff.formatted(.iso8601))],
                decodePage: policy.decodePage, validateScope: validateScope
            )
            for record in records {
                guard let date = record.watchedAt.flatMap(Self.parseTimestamp),
                      field == "end_at" ? date <= cutoff : date >= cutoff else {
                    throw TraktHistoryDiagnostics.incomplete("watches", "date-range")
                }
                if let previous = verified.updateValue(record, forKey: record.id) {
                    guard (start...boundary).contains(date), previous == record else {
                        throw TraktHistoryDiagnostics.incomplete("watches", "range-overlap")
                    }
                }
            }
        }
        let coversKnown = correction.ids.isSubset(of: verified.keys)
        if verified.count == correction.count, coversKnown {
            return (verified.values.sorted { $0.id < $1.id }, true)
        }
        LibraryDiagnosticJournal.shared.recordHistory(.watchRangeMismatch(
            expected: correction.count, known: correction.ids.count, ranged: verified.count,
            missingKnown: correction.ids.subtracting(verified.keys).count
        ))

        do {
            if let confirmed = try await verifyWatchCategories(
                correction, verified: verified, accessToken: accessToken, policy: policy, validateScope: validateScope
            ) {
                return (confirmed, true)
            }
        } catch is TraktFilteredPaginationChanged {
            LibraryDiagnosticJournal.shared.recordHistory(.traktValidation(.init("watch-categories", "pagination-changed")))
        }
        guard coversKnown, verified.count >= (correction.truncatedTotal ?? 1), verified.count <= 100_000 else {
            throw TraktHistoryDiagnostics.incomplete("watches", "range-membership")
        }
        return (verified.values.sorted { $0.id < $1.id }, false)
    }

    private func verifyWatchCategories(
        _ correction: TraktCorrectedWatchTotal, verified: [Int: TraktHistoryRecord], accessToken: String,
        policy: TraktHistoryReadPolicy,
        validateScope: @escaping @Sendable () async throws -> Void
    ) async throws -> [TraktHistoryRecord]? {
        var partition: [Int: TraktHistoryRecord] = [:]
        var movieCount = 0
        for group in [TraktHistoryGroup.movieWatches, .episodeWatches] {
            let records: [TraktHistoryRecord] = try await paginatedGET(
                path: "/users/me/history/\(group.movies ? "movies" : "episodes")",
                accessToken: accessToken, requiresCompleteEvidence: true,
                reportFilteredPaginationChange: true, decodePage: policy.decodePage, validateScope: validateScope
            )
            guard partition.count + records.count <= 100_000 else {
                throw TraktHistoryDiagnostics.incomplete("watches", "category-limit")
            }
            for record in records {
                guard record.type == group.type, partition.updateValue(record, forKey: record.id) == nil else {
                    throw TraktHistoryDiagnostics.incomplete("watches", "category-membership")
                }
            }
            if group.movies { movieCount = records.count }
        }
        let requiredIDs = correction.ids.union(correction.disputedIDs.intersection(verified.keys))
        let includesKnown = requiredIDs.isSubset(of: partition.keys)
        let matchesOriginal = partition.count == correction.count && includesKnown
        let matchesRanges = partition == verified
        LibraryDiagnosticJournal.shared.recordHistory(.watchVerification(
            movies: movieCount, episodes: partition.count - movieCount,
            matchesOriginal: matchesOriginal, matchesRanges: matchesRanges
        ))
        guard matchesOriginal || (matchesRanges && includesKnown && partition.count >= (correction.truncatedTotal ?? 0)) else { return nil }
        return partition.values.sorted { $0.id < $1.id }
    }
}

struct TraktHistoryRecord: Codable, Equatable, Sendable {
    let id: Int
    let type: String
    let movie: TraktMovieRef?
    let show: TraktShowRef?
    let episode: TraktEpisodeRef?
    let watchedAt: String?
    let action: String?
    let pausedAt: String?
    let progress: Double?
    var recovered = false

    enum CodingKeys: String, CodingKey {
        case id, type, movie, show, episode, action, progress
        case watchedAt = "watched_at"
        case pausedAt = "paused_at"
    }

    func observation(playback: Bool, ignoringInvalidIDs: Bool = false) throws -> TrackerHistoryObservation {
        guard id > 0, !recovered || ignoringInvalidIDs else { throw TrackerHistoryError.invalidObservation }
        let fact: TrackerHistoryObservation.Fact
        if playback {
            guard let progress, let pausedAt, let date = TraktClient.parseTimestamp(pausedAt) else {
                throw TrackerHistoryError.invalidObservation
            }
            fact = .pausedProgress(progress, at: date)
        } else {
            guard let action, ["watch", "scrobble", "checkin"].contains(action),
                  let watchedAt, let date = TraktClient.parseTimestamp(watchedAt) else {
                throw TrackerHistoryError.invalidObservation
            }
            fact = .watched(at: date)
        }
        let recordID = "\(playback ? "resume" : "watched")/\(id)"
        return try observation(fact: fact, recordID: recordID, ignoringInvalidIDs: ignoringInvalidIDs)
    }

    func exportProtection() throws -> TrackerHistoryObservation {
        guard let action, ["watch", "scrobble", "checkin"].contains(action) else {
            throw TrackerHistoryError.invalidObservation
        }
        let date = watchedAt.flatMap(TraktClient.parseTimestamp)
        if date == nil {
            PlozzLog.networking.info("Trakt watch date unavailable; retaining only existing-watch protection")
        }
        return try observation(fact: .watched(at: date), recordID: "watched/\(id)")
    }

    func observation(
        fact: TrackerHistoryObservation.Fact, recordID: String, ignoringInvalidIDs: Bool = false
    ) throws -> TrackerHistoryObservation {
        guard id > 0 else { throw TrackerHistoryError.invalidObservation }
        switch type {
        case "movie":
            guard let movie, show == nil, episode == nil else { throw TrackerHistoryError.invalidObservation }
            return try .init(
                recordID: recordID, kind: .movie, identities: movie.ids.historyIdentities(ignoringInvalid: ignoringInvalidIDs), fact: fact
            )
        case "episode":
            guard movie == nil, let show, let episode, let season = episode.season, let number = episode.number else {
                throw TrackerHistoryError.invalidObservation
            }
            let suffix = ":s\(season)e\(number)"
            return try .init(
                recordID: recordID, kind: .episode,
                identities: episode.ids.historyIdentities(suffix: suffix, ignoringInvalid: ignoringInvalidIDs)
                    + show.ids.historyIdentities(prefix: "series-", suffix: suffix, ignoringInvalid: ignoringInvalidIDs),
                season: season, episode: number, requiresExactEpisodeIdentity: true, fact: fact
            )
        default:
            throw TrackerHistoryError.invalidObservation
        }
    }
}

extension TraktIDs {
    func historyIdentities(prefix: String = "", suffix: String = "", ignoringInvalid: Bool = false) throws -> [MediaIdentity] {
        var result: [MediaIdentity] = []
        for (source, id) in [("tmdb", tmdb), ("tvdb", tvdb), ("trakt", trakt)] {
            guard let id else { continue }
            guard id > 0 else {
                if ignoringInvalid { continue }
                throw TrackerHistoryError.invalidObservation
            }
            result.append(.external(source: prefix + source + suffix, value: String(id)))
        }
        if let imdb {
            if imdb.range(of: #"\Att[0-9]{1,16}\z"#, options: .regularExpression) != nil {
                result.append(.external(source: prefix + "imdb" + suffix, value: imdb))
            } else if !ignoringInvalid {
                throw TrackerHistoryError.invalidObservation
            }
        }
        return result
    }
}

struct TraktHistoryActivity: Codable, Equatable, Sendable {
    struct MediaActivity: Codable, Equatable, Sendable {
        let watchedAt: String
        let pausedAt: String
        enum CodingKeys: String, CodingKey {
            case watchedAt = "watched_at"
            case pausedAt = "paused_at"
        }
    }
    let all: String
    let movies: MediaActivity
    let episodes: MediaActivity

    func sameHistory(as other: Self) -> Bool {
        movies == other.movies && episodes == other.episodes
    }

    func sameWatches(as other: Self) -> Bool {
        movies.watchedAt == other.movies.watchedAt && episodes.watchedAt == other.episodes.watchedAt
    }

    func validate() throws {
        guard [all, movies.watchedAt, movies.pausedAt, episodes.watchedAt, episodes.pausedAt]
            .allSatisfy({ TraktClient.parseTimestamp($0) != nil }) else {
            throw TraktHistoryDiagnostics.incomplete("activity", "invalid-timestamp")
        }
    }
}

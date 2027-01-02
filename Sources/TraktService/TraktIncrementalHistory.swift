import CoreModels
import CoreNetworking
import Foundation

struct TraktFilteredPaginationChanged: Error {}

extension TraktClient {
    func refreshedRecords(
        _ group: TraktHistoryGroup, prior: TraktHistoryCache.Entry?, revision: String, token: String,
        policy: TraktHistoryReadPolicy, validate: @escaping @Sendable () async throws -> Void
    ) async throws -> [TraktHistoryRecord] {
        let type = group.movies ? "movies" : "episodes"
        let path = group.playback ? "/sync/playback/\(type)" : "/users/me/history/\(type)"
        func category() async throws -> [TraktHistoryRecord] {
            try await paginatedGET(path: path, accessToken: token, requiresCompleteEvidence: true,
                                   reportFilteredPaginationChange: true, decodePage: policy.decodePage, validateScope: validate)
        }
        // Trakt exposes no playback deletion cursor, so a watch-date window cannot
        // establish removals or capture backdated plays.
        if !group.playback, let prior, let delta = try await watchDelta(
            group, previous: prior.records, stamp: prior.stamp, revision: revision, token: token,
            policy: policy, validate: validate, titleID: { group.movies ? $0.movie?.ids.trakt : $0.show?.ids.trakt }
        ) {
            return delta.retained + delta.replacements
        }
        return try await category()
    }

    private func watchDelta<Row: Sendable>(
        _ group: TraktHistoryGroup, previous: [Row], stamp: String, revision: String, token: String,
        policy: TraktHistoryReadPolicy, validate: @escaping @Sendable () async throws -> Void,
        titleID: (Row) -> Int?
    ) async throws -> (retained: [Row], replacements: [TraktHistoryRecord])? {
        guard !previous.isEmpty, let watermark = Self.parseTimestamp(stamp),
              let now = Self.parseTimestamp(revision), now > watermark else { return nil }
        let byTitle = Dictionary(grouping: previous, by: titleID)
        guard byTitle[nil] == nil,
              let rows = try await watchedTitles(movies: group.movies, token: token, validate: validate) else { return nil }
        var retained: [Row] = []
        var changed: [(Int, Int)] = []
        var seen = Set<Int>()
        var total = 0
        for row in rows {
            guard let id = row.titleID(movies: group.movies), id > 0, seen.insert(id).inserted,
                  (1...100_000).contains(row.plays), total <= 100_000 - row.plays,
                  let updated = Self.parseTimestamp(row.lastUpdatedAt) else {
                throw TraktHistoryDiagnostics.incomplete("watches", "title-summary")
            }
            total += row.plays
            if let previous = byTitle[id], previous.count == row.plays, updated < watermark {
                retained.append(contentsOf: previous)
            } else {
                changed.append((id, row.plays))
            }
        }
        let limit = historyRead == nil ? 100 : 250
        if changed.reduce(0, { $0 + ($1.1 + limit - 1) / limit }) > (total + limit - 1) / limit {
            return nil
        }
        var replacements: [TraktHistoryRecord] = []
        for (id, plays) in changed {
            let records: [TraktHistoryRecord] = try await paginatedGET(
                path: "/users/me/history/\(group.movies ? "movies" : "shows")/\(id)", accessToken: token,
                requiresCompleteEvidence: true, reportFilteredPaginationChange: true,
                decodePage: policy.decodePage, validateScope: validate
            )
            guard records.count == plays, records.allSatisfy({
                $0.type == group.type && (group.movies ? $0.movie?.ids.trakt : $0.show?.ids.trakt) == id
            }) else { throw TraktHistoryDiagnostics.incomplete("watches", "title-membership") }
            replacements.append(contentsOf: records)
        }
        return (retained, replacements)
    }

    func displayDelta(
        _ groups: [TraktHistoryGroup: [TrackerHistoryObservation]],
        from activity: TraktHistoryActivity, to current: TraktHistoryActivity,
        token: String, validate: @escaping @Sendable () async throws -> Void
    ) async throws -> (retained: [TraktHistoryGroup: [TrackerHistoryObservation]], updates: [TraktHistoryGroup: TraktHistoryCache.Entry])? {
        var retained = groups
        var updates: [TraktHistoryGroup: TraktHistoryCache.Entry] = [:]
        for group in TraktHistoryGroup.allCases {
            let prior = groups[group] ?? []
            let stamp = group.stamp(current)
            guard stamp != group.stamp(activity) else { continue }
            let records: [TraktHistoryRecord]
            if group.playback {
                retained[group] = nil
                records = try await refreshedRecords(group, prior: nil, revision: stamp, token: token,
                                                     policy: .automatic, validate: validate)
            } else {
                let delta = try await watchDelta(group, previous: prior, stamp: group.stamp(activity), revision: stamp,
                                                 token: token, policy: .automatic, validate: validate) { row in
                    for case let .external("trakt", value) in group.movies ? row.identities : row.seriesIdentities {
                        return Int(value)
                    }
                    return nil
                }
                guard let delta else { return nil }
                retained[group] = delta.retained
                records = delta.replacements
            }
            updates[group] = try .init(group, stamp: stamp, records: records, allowPartial: true)
        }
        return (retained, updates)
    }

    private func watchedTitles(
        movies: Bool, token: String, validate: @escaping @Sendable () async throws -> Void
    ) async throws -> [TraktWatchedTitle]? {
        let query = movies ? [] : [
            URLQueryItem(name: "extended", value: "noseasons"), URLQueryItem(name: "hidden", value: "true"),
            URLQueryItem(name: "specials", value: "true"), URLQueryItem(name: "count_specials", value: "true")
        ]
        var endpoint = Endpoint(method: .get, path: "/users/me/watched/\(movies ? "movies" : "shows")",
                                queryItems: query, headers: headers(accessToken: token))
        endpoint.maximumResponseBytes = 32 * 1024 * 1024
        endpoint.redirectPolicy = .sameOrigin
        endpoint.redactsURLForLogging = true
        try Task.checkCancellation()
        try await validate()
        let (data, response) = try await readPage(endpoint, validate: validate)
        try Task.checkCancellation()
        try await validate()
        guard response.statusCode == 200 else { throw oauthError(data: data, response: response) }
        guard data.count <= 32 * 1024 * 1024 else { throw TrackerHistoryError.incompleteSnapshot }
        func header(_ key: String) -> String? {
            response.value(forHTTPHeaderField: "X-Pagination-" + key)
        }
        guard ["Page", "Limit", "Page-Count", "Item-Count"].contains(where: { header($0) != nil }) else {
            return try JSONDecoder().decode([TraktWatchedTitle].self, from: data)
        }
        guard header("Page") == "1", header("Page-Count") == "1",
              let count = header("Item-Count").flatMap(Int.init),
              let limit = header("Limit").flatMap(Int.init), limit > 0, count <= limit else { return nil }
        let titles = try JSONDecoder().decode([TraktWatchedTitle].self, from: data)
        return titles.count == count ? titles : nil
    }
}

private struct TraktWatchedTitle: Decodable {
    let movie: TraktMovieRef?
    let show: TraktShowRef?
    let lastUpdatedAt: String
    let plays: Int
    enum CodingKeys: String, CodingKey {
        case movie, show, plays
        case lastUpdatedAt = "last_updated_at"
    }

    func titleID(movies: Bool) -> Int? {
        guard movies ? show == nil : movie == nil else { return nil }
        return movies ? movie?.ids.trakt : show?.ids.trakt
    }
}

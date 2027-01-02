import Foundation
import CoreModels
import CoreNetworking

struct TraktClient: Sendable {
    let config: TraktConfig
    let http: HTTPClient
    let historyRead: TraktHistoryReadAttempt?

    init(config: TraktConfig, http: HTTPClient, historyRead: TraktHistoryReadAttempt? = nil) {
        self.config = config
        self.http = http
        self.historyRead = historyRead
    }

    private var baseURL: URL { config.apiBaseURL }

    /// OAuth endpoints use client headers without a bearer token.
    func headers(accessToken: String? = nil) -> [String: String] {
        var headers = [
            "Content-Type": "application/json",
            "trakt-api-version": "2",
            "trakt-api-key": config.clientID ?? ""
        ]
        if let accessToken {
            headers["Authorization"] = "Bearer \(accessToken)"
        }
        return headers
    }

    // MARK: - OAuth (device code)

    func requestDeviceCode() async throws -> TraktDeviceCode {
        let endpoint = try Endpoint(method: .post, path: "/oauth/device/code", headers: headers())
            .jsonBody(["client_id": config.clientID ?? ""])
        return try await http.decode(TraktDeviceCode.self, from: endpoint, baseURL: config.authBaseURL)
    }

    /// Pending approval can return a client-error status. Poll until approval or expiry.
    func requestToken(deviceCode: String) async throws -> TraktTokenResponse {
        let body = [
            "code": deviceCode,
            "client_id": config.clientID ?? ""
        ]
        let endpoint = try Endpoint(method: .post, path: "/oauth/device/token", headers: headers())
            .jsonBody(body)
        let (data, response) = try await http.sendRaw(endpoint, baseURL: config.authBaseURL)
        switch response.statusCode {
        case 200:
            return try decodeToken(data)
        case 400:
            throw TraktDeviceAuthorizationError.pending
        case 404, 409:
            throw AppError.invalidResponse
        case 410:
            throw AppError.quickConnectExpired
        case 418:
            throw AppError.cancelled
        default:
            throw oauthError(data: data, response: response)
        }
    }

    func exchangeCode(_ code: String, verifier: String) async throws -> TraktTokenResponse {
        try await tokenRequest([
            "client_id": config.clientID ?? "",
            "redirect_uri": config.redirectURI.absoluteString,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
        ])
    }

    func refreshToken(_ refreshToken: String) async throws -> TraktTokenResponse {
        let body = [
            "refresh_token": refreshToken,
            "client_id": config.clientID ?? "",
            "redirect_uri": config.redirectURI.absoluteString,
            "grant_type": "refresh_token"
        ]
        return try await tokenRequest(body)
    }

    func revoke(accessToken: String) async throws {
        let body = [
            "token": accessToken,
            "client_id": config.clientID ?? ""
        ]
        let endpoint = try Endpoint(method: .post, path: "/oauth/revoke", headers: headers())
            .jsonBody(body)
        _ = try await http.send(endpoint, baseURL: config.authBaseURL)
    }

    private func tokenRequest(_ body: [String: String]) async throws -> TraktTokenResponse {
        var endpoint = try Endpoint(method: .post, path: "/oauth/token", headers: headers())
            .jsonBody(body)
        endpoint.reportsUndeliveredRequests = body["grant_type"] == "refresh_token"
        let (data, response) = try await http.sendRaw(endpoint, baseURL: config.authBaseURL)
        guard response.statusCode == 200 else {
            throw oauthError(data: data, response: response)
        }
        return try decodeToken(data)
    }

    private func decodeToken(_ data: Data) throws -> TraktTokenResponse {
        guard let response = try? JSONDecoder.plozz.decode(TraktTokenResponse.self, from: data),
              !response.accessToken.isEmpty, !response.refreshToken.isEmpty,
              response.expiresIn.isFinite, response.expiresIn > 0,
              response.createdAt.isFinite else { throw AppError.decoding }
        return response
    }

    func oauthError(data: Data, response: HTTPURLResponse) -> AppError {
        struct OAuthError: Decodable { let error: String }
        if response.statusCode == 400,
           (try? JSONDecoder().decode(OAuthError.self, from: data).error) == "invalid_grant" {
            return .unauthorized
        }
        switch response.statusCode {
        case 401, 403: return .unauthorized
        case 429:
            let header = response.value(forHTTPHeaderField: "Retry-After")
            let seconds = header.flatMap(TimeInterval.init)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
            let dateSeconds = header.flatMap { formatter.date(from: $0)?.timeIntervalSinceNow }
            return .rateLimited(retryAfter: (seconds ?? dateSeconds).flatMap {
                $0.isFinite ? max(0, $0) : nil
            })
        default: return .invalidResponse
        }
    }

    func removePause(
        _ pause: TrackerHistoryObservation, token: String, validate: @escaping @Sendable () async throws -> Void
    ) async throws {
        guard case .pausedPercentage = pause.fact else { throw TrackerHistoryError.invalidSelection }
        // Another device can advance a pause without changing its playback ID. Verify
        // freshness and never substitute catalog or history IDs.
        let records: [TraktHistoryRecord] = try await paginatedGET(
            path: "/sync/playback", accessToken: token, requiresCompleteEvidence: true, validateScope: validate
        )
        guard let record = records.first(where: { "resume/\($0.id)" == pause.recordID }),
              try record.observation(playback: true) == pause else { throw TrackerHistoryError.stalePreview }
        var endpoint = Endpoint(method: .delete, path: "/sync/playback/\(record.id)",
                                headers: headers(accessToken: token), redirectPolicy: .sameOrigin)
        endpoint.redactsURLForLogging = true
        try await validate()
        let (data, response) = try await http.sendRaw(endpoint, baseURL: baseURL)
        guard response.statusCode == 204 else { throw oauthError(data: data, response: response) }
    }

    // MARK: - User

    func userSettings(accessToken: String) async throws -> TraktUserSettings {
        let endpoint = Endpoint(method: .get, path: "/users/settings", headers: headers(accessToken: accessToken))
        return try await http.decode(TraktUserSettings.self, from: endpoint, baseURL: baseURL)
    }

    // MARK: - Scrobble

    /// A stop at Trakt's 80% threshold records a watch. A 409 means the account already
    /// scrobbled within the cooldown, even from another client.
    func scrobble(action: String, body: TraktScrobbleBody, accessToken: String) async throws {
        let endpoint = try Endpoint(method: .post, path: "/scrobble/\(action)", headers: headers(accessToken: accessToken))
            .jsonBody(body)
        do {
            let (data, _) = try await http.send(endpoint, baseURL: baseURL)
            recordScrobbleResponse(action: action, body: body, data: data)
        } catch AppError.conflict {
        }
    }

    private func recordScrobbleResponse(action: String, body: TraktScrobbleBody, data: Data) {
        guard HandoffDiagnostics.isEnabled else { return }
        let safeAction = ["start", "pause", "stop"].contains(action) ? action : "unknown"
        let request = "TRAKT_SCROBBLE requestedAction=\(safeAction) requested={\(body.diagnosticDescription)}"
        do {
            let receipt = try JSONDecoder().decode(ScrobbleReceipt.self, from: data)
            let acknowledged = TraktScrobbleBody(
                movie: receipt.movie,
                show: receipt.show,
                episode: receipt.episode,
                progress: receipt.progress
            )
            let message = "\(request) responseAction=\(receipt.action.rawValue) response={\(acknowledged.diagnosticDescription)}"
            PlozzLog.playback.info(message)
            HandoffDiagnostics.emit(message)
        } catch {
            // An unreadable diagnostic receipt must not trigger a retry of an accepted
            // write.
            let message = "\(request) response=unreadable"
            PlozzLog.playback.error(message)
            HandoffDiagnostics.emit(message)
        }
    }

    private struct ScrobbleReceipt: Decodable {
        enum Action: String, Decodable {
            case start, pause, scrobble
        }

        let action: Action
        let progress: Double
        let movie: TraktMovieRef?
        let show: TraktShowRef?
        let episode: TraktEpisodeRef?
    }

    // MARK: - Watchlist

    func watchlist(
        accessToken: String
    ) async throws -> [TraktWatchlistItem] {
        async let movieEntries: [TraktWatchlistMovieEntry] = watchlistGET(
            path: "/sync/watchlist/movies/added/desc",
            accessToken: accessToken
        )
        async let showEntries: [TraktWatchlistShowEntry] = watchlistGET(
            path: "/sync/watchlist/shows/added/desc",
            accessToken: accessToken
        )
        let (movies, shows) = try await (movieEntries, showEntries)
        var items: [TraktWatchlistItem] = []
        for (providerOrder, entry) in movies.enumerated() {
            guard let listedAt = Self.parseTimestamp(entry.listedAt) else {
                throw WatchlistDestinationError.transient
            }
            items.append(TraktWatchlistItem(
                id: entry.id,
                listedAt: listedAt,
                kind: .movie,
                title: entry.movie,
                providerOrder: providerOrder
            ))
        }
        for (providerOrder, entry) in shows.enumerated() {
            guard let listedAt = Self.parseTimestamp(entry.listedAt) else {
                throw WatchlistDestinationError.transient
            }
            items.append(TraktWatchlistItem(
                id: entry.id,
                listedAt: listedAt,
                kind: .series,
                title: entry.show,
                providerOrder: providerOrder
            ))
        }
        return items.sorted {
            if $0.listedAt != $1.listedAt {
                return $0.listedAt > $1.listedAt
            }
            if $0.kind == $1.kind {
                return $0.providerOrder < $1.providerOrder
            }
            return $0.kind.rawValue < $1.kind.rawValue
        }
    }

    func setWatchlisted(
        _ present: Bool,
        kind: MediaItemKind,
        ids: TraktWatchlistIDs,
        accessToken: String
    ) async throws {
        guard !ids.isEmpty, kind == .movie || kind == .series else {
            throw WatchlistDestinationError.unsupportedIdentity
        }
        let title = TraktWatchlistTitle(ids: ids)
        let body = TraktWatchlistMutationBody(
            movies: kind == .movie ? [title] : nil,
            shows: kind == .series ? [title] : nil
        )
        let endpoint = try Endpoint(
            method: .post,
            path: present ? "/sync/watchlist" : "/sync/watchlist/remove",
            headers: headers(accessToken: accessToken)
        ).jsonBody(body)
        let (_, response) = try await http.sendRaw(endpoint, baseURL: baseURL)
        try validateWatchlistStatus(response, idempotentMutation: true)
    }

    /// Trakt stores dropped shows in the hidden dropped section.
    func droppedShows(accessToken: String) async throws -> [(title: TraktWatchlistTitle, droppedAt: Date)] {
        let entries: [TraktDroppedShowEntry] = try await paginatedGET(
            path: "/users/hidden/dropped", accessToken: accessToken, requiresCompleteEvidence: false,
            query: [URLQueryItem(name: "type", value: "show")], validateScope: {}
        )
        return try entries.map { entry in
            guard let droppedAt = Self.parseTimestamp(entry.hiddenAt) else { throw WatchlistDestinationError.transient }
            return (entry.show, droppedAt)
        }
    }

    func setDropped(_ dropped: Bool, ids: TraktWatchlistIDs, accessToken: String) async throws {
        guard !ids.isEmpty else { throw WatchlistDestinationError.unsupportedIdentity }
        let body = TraktWatchlistMutationBody(movies: nil, shows: [TraktWatchlistTitle(ids: ids)])
        let endpoint = try Endpoint(
            method: .post,
            path: dropped ? "/users/hidden/dropped" : "/users/hidden/dropped/remove",
            headers: headers(accessToken: accessToken)
        ).jsonBody(body)
        let (_, response) = try await http.sendRaw(endpoint, baseURL: baseURL)
        try validateWatchlistStatus(response, idempotentMutation: true)
    }

    func historySnapshot(
        accessToken: String, connectionID: String,
        cache: TraktHistoryCache? = nil, cacheScope: String? = nil,
        validateScope: @escaping @Sendable () async throws -> Void
    ) async throws -> TrackerHistorySnapshot {
        let read = try await readHistory(accessToken: accessToken, connectionID: connectionID, cache: cache,
                                         cacheScope: cacheScope, policy: .complete, validateScope: validateScope)
        guard let snapshot = read.snapshot else { throw TrackerHistoryError.incompleteSnapshot }
        return snapshot
    }

    func readHistory(
        accessToken: String, connectionID: String,
        cache: TraktHistoryCache?, cacheScope: String?, policy: TraktHistoryReadPolicy, admission: String? = nil,
        onRecent: (@Sendable (TrackerWatchHistory.Read, Date) async -> Void)? = nil,
        upcoming: TrackerWatchHistory.UpcomingPreview? = nil,
        validateScope: @escaping @Sendable () async throws -> Void
    ) async throws -> TrackerWatchHistory.Read {
        let start = ContinuousClock.now
        let allowPartial = policy != .complete
        let reusePartial = policy == .automatic || policy == .reconcilePauses
        var displayOnly = false
        let generation = await cache?.generation
        async let activity = historyActivity(accessToken: accessToken, validateScope: validateScope)
        var entries: [TraktHistoryGroup: TraktHistoryCache.Entry] = [:]
        if let cache, let cacheScope, let generation {
            entries = await cache.load(scope: cacheScope)
            if reusePartial {
                try await cache.prepareDisplay(scope: cacheScope, connection: connectionID, admission: admission, generation: generation)
            }
        }
        let before = try await activity
        let checkCurrency: @Sendable () async throws -> Bool = {
            try await self.historyActivity(accessToken: accessToken, validateScope: validateScope).sameHistory(as: before)
        }
        var retained: [TraktHistoryGroup: [TrackerHistoryObservation]]?
        var unchangedWatches: ArraySlice<TrackerHistoryObservation> = []
        var watchPrefix: TrackerWatchHistory.WatchPrefix?
        var priorPauseIDs = Set<String>()
        var updates: [TraktHistoryGroup: TraktHistoryCache.Entry] = [:]
        var unsupported = 0
        func report(_ mode: LibraryDiagnosticJournal.TraktRead) {
            LibraryDiagnosticJournal.shared.recordHistory(.traktRead(
                mode: mode, watchGroupsRead: updates.keys.filter { !$0.playback }.count,
                pauseGroupsRead: updates.keys.filter(\.playback).count, bypassPartial: !reusePartial
            ), since: start)
        }
        if let cache, let cacheScope, let generation {
            try await validateScope()
            if !entries.isEmpty, let snapshot = try await cache.completeSnapshot(
                scope: cacheScope, connection: connectionID, activity: before, generation: generation
            ) {
                report(.cachedComplete)
                return .complete(snapshot.checkingCurrency(checkCurrency))
            }
        }
        if reusePartial, let cache, let cacheScope, let generation,
           let previous = try await cache.displayObservations(
               scope: cacheScope, connection: connectionID, admission: admission, generation: generation
           ) {
            try await validateScope()
            if previous.activity.sameHistory(as: before), policy == .automatic {
                report(.cachedPartial)
                return .partialTrakt(connectionID: connectionID, observations: previous.observations, watches: previous.watches)
            }
            let sameWatches = previous.activity.sameWatches(as: before)
            let start = sameWatches ? previous.watches.count : 0
            let groups = Dictionary(grouping: previous.observations.dropFirst(start), by: TraktHistoryGroup.init)
            if policy == .automatic {
                do {
                    if let delta = try await displayDelta(groups, from: previous.activity, to: before,
                                                          token: accessToken, validate: validateScope),
                       start > 0 || delta.retained.values.contains(where: { !$0.isEmpty })
                           || delta.updates.values.contains(where: { !$0.observations.isEmpty }) {
                        unchangedWatches = previous.observations.prefix(start)
                        retained = delta.retained
                        updates = delta.updates
                    }
                } catch is TraktFilteredPaginationChanged {
                    HandoffDiagnostics.emit("TRAKT_HISTORY retry=unfiltered display")
                }
            } else if sameWatches {
                unchangedWatches = previous.observations.prefix(start)
                retained = [:]
                priorPauseIDs = Set(previous.observations.dropFirst(start).map(\.recordID))
            }
            if retained != nil {
                if sameWatches { watchPrefix = previous.watches }
                entries.removeAll()
            }
        }
        let preview = policy == .automatic && entries.isEmpty && retained == nil ? onRecent : nil
        async let firstHistoryPage = preview == nil ? nil : readPage(
            pageRequest("/users/me/history", accessToken: accessToken, page: 1), validate: validateScope
        )
        let readOrder = priorPauseIDs.isEmpty && preview == nil ? [false, true] : [true, false]
        for playback in readOrder where retained == nil || (policy == .reconcilePauses && playback) {
            let groups = TraktHistoryGroup.allCases.filter { $0.playback == playback }
            let changed = groups.filter { entries[$0]?.stamp != $0.stamp(before) }
            if changed.isEmpty { continue }
            if groups.contains(where: { entries[$0] != nil }) {
                do {
                    for group in changed {
                        let records = try await refreshedRecords(
                            group, prior: entries[group], revision: group.stamp(before), token: accessToken,
                            policy: policy, validate: validateScope
                        )
                        updates[group] = try .init(group, stamp: group.stamp(before), records: records, allowPartial: allowPartial)
                    }
                    continue
                } catch is TraktFilteredPaginationChanged {
                    HandoffDiagnostics.emit("TRAKT_HISTORY retry=unfiltered playback=\(playback)")
                }
            }
            let first = playback ? nil : try await firstHistoryPage
            let all: [TraktHistoryRecord] = try await withThrowingTaskGroup(of: Void.self) { previews in
                let records: [TraktHistoryRecord]
                do {
                    records = try await paginatedGET(
                        path: playback ? "/sync/playback" : "/users/me/history", accessToken: accessToken,
                        requiresCompleteEvidence: true, reportCorrectedWatchTotal: !playback,
                        probeDisplayTail: policy == .automatic && entries.isEmpty && !playback,
                        firstPage: first, decodePage: policy.decodePage, onLongHistory: { page in
                            guard let preview, unsupported == 0, updates.values.allSatisfy({ $0.invalidCount == 0 }) else { return false }
                            let pauses = TraktHistoryGroup.allCases.filter(\.playback).flatMap { updates[$0]?.observations ?? [] }
                            previews.addTask {
                                do {
                                    if let upcoming, let seed = upcomingPage(page, pauses: pauses, token: accessToken,
                                                                           checkCurrency: checkCurrency, validate: validateScope) {
                                        try await validateScope()
                                        await upcoming.publish(seed)
                                    }
                                    try await publishRecent(page, pauses: pauses, token: accessToken, checkCurrency: checkCurrency,
                                                            validate: validateScope, publish: preview, connectionID: connectionID)
                                } catch is CancellationError where Task.isCancelled {}
                                catch let error as URLError where error.code == .cancelled && Task.isCancelled {}
                                catch AppError.cancelled where Task.isCancelled {}
                            }
                            return true
                        }, validateScope: validateScope
                    )
                } catch let correction as TraktCorrectedWatchTotal {
                    let boundary = correction.ids.count < correction.count
                        ? Self.parseTimestamp(before.all).map { Date(timeIntervalSince1970: floor($0.timeIntervalSince1970)) } : nil
                    let ranges = try await verifyWatchRanges(correction, boundary: boundary, accessToken: accessToken,
                                                             policy: policy, validateScope: validateScope)
                    guard ranges.complete || allowPartial else {
                        throw TraktHistoryDiagnostics.incomplete("watches", "range-membership")
                    }
                    displayOnly = !ranges.complete || correction.truncatedTotal != nil
                    records = ranges.records
                }
                previews.cancelAll()
                try await previews.waitForAll()
                try Task.checkCancellation()
                return records
            }
            var unclassified = all.count
            for group in groups {
                let records = all.filter { $0.type == group.type }
                unclassified -= records.count
                let entry = try TraktHistoryCache.Entry(group, stamp: group.stamp(before), records: records, allowPartial: allowPartial)
                if !playback, !changed.contains(group), let cached = entries[group] {
                    let recovered = Dictionary(entry.observations.map { ($0.recordID, $0) }, uniquingKeysWith: { first, _ in first })
                    guard cached.observations.allSatisfy({ recovered[$0.recordID] == $0 }) else {
                        throw TraktHistoryDiagnostics.incomplete("watches", "missing-cached-watch")
                    }
                }
                updates[group] = entry
            }
            guard unclassified == 0 || allowPartial else { throw TrackerHistoryError.invalidObservation }
            unsupported += unclassified
            if playback, !priorPauseIDs.isEmpty {
                for entry in updates.values { priorPauseIDs.subtract(entry.observations.map(\.recordID)) }
                if !priorPauseIDs.isEmpty { retained = nil }
            }
        }
        if !updates.isEmpty {
            let after = try await historyActivity(accessToken: accessToken, validateScope: validateScope)
            guard before.sameHistory(as: after) else { throw TraktHistoryDiagnostics.incomplete("activity", "changed-during-read") }
            entries.merge(updates) { _, new in new }
        }
        var observations: [TrackerHistoryObservation] = []
        let retainedCount = retained?.values.reduce(0) { $0 + $1.count } ?? 0
        if retained == nil {
            unchangedWatches = []
            watchPrefix = nil
        }
        observations.reserveCapacity(unchangedWatches.count + retainedCount + entries.values.reduce(0) { $0 + $1.observations.count })
        observations.append(contentsOf: unchangedWatches)
        var watches = 0
        for group in TraktHistoryGroup.allCases {
            if let prior = retained?[group] { observations.append(contentsOf: prior) }
            if let entry = entries[group] { observations.append(contentsOf: entry.observations) }
            if !group.playback { watches = observations.count }
        }
        let invalid = updates.mapValues(\.invalidCount)
        if unsupported > 0 || invalid.values.contains(where: { $0 > 0 }) {
            LibraryDiagnosticJournal.shared.recordHistory(.traktInvalidRecords(
                movieWatches: invalid[.movieWatches] ?? 0, episodeWatches: invalid[.episodeWatches] ?? 0,
                moviePauses: invalid[.moviePauses] ?? 0, episodePauses: invalid[.episodePauses] ?? 0, unsupported: unsupported
            ))
            displayOnly = true
        }
        if displayOnly || retained != nil {
            guard !observations.isEmpty else { throw TrackerHistoryError.invalidObservation }
            let changed = observations.dropFirst(unchangedWatches.count)
            guard Set(changed.map(\.recordID)).count == changed.count else {
                throw TraktHistoryDiagnostics.incomplete("watches", "duplicate-record")
            }
            try await validateScope()
            let prefix = watchPrefix ?? .init(count: watches)
            if let cache, let cacheScope, let generation {
                try await cache.rememberDisplay(
                    observations, watches: prefix, scope: cacheScope, connection: connectionID,
                    admission: admission, activity: before, generation: generation, reusedWatches: retained != nil
                )
            }
            LibraryDiagnosticJournal.shared.recordHistory(.traktDisplayOnly(watches: watches, pauses: observations.count - watches))
            if retained == nil { report(.partial) }
            else { report(updates.keys.allSatisfy(\.playback) ? .refreshedPauses : .refreshedTitles) }
            return .partialTrakt(connectionID: connectionID, observations: observations, watches: prefix)
        }
        let snapshot = try TrackerHistorySnapshot(
            trackerID: "trakt", connectionID: connectionID, observations: observations,
            completeness: .apiCount(entries.values.reduce(0) { $0 + $1.records.count })
        )
        try await validateScope()
        if let cache, let cacheScope, let generation {
            try await cache.save(updates, snapshot: snapshot, activity: before, scope: cacheScope, generation: generation)
        }
        report(updates.isEmpty ? .cachedComplete : .complete)
        return .complete(snapshot.checkingCurrency(checkCurrency))
    }

    private func historyActivity(
        accessToken: String, validateScope: @Sendable () async throws -> Void
    ) async throws -> TraktHistoryActivity {
        try Task.checkCancellation()
        let endpoint = Endpoint(method: .get, path: "/sync/last_activities", headers: headers(accessToken: accessToken))
        let (data, response) = try await readPage(endpoint, validate: validateScope)
        try Task.checkCancellation()
        try await validateScope()
        guard response.statusCode == 200 else { throw oauthError(data: data, response: response) }
        let activity: TraktHistoryActivity
        do { activity = try JSONDecoder().decode(TraktHistoryActivity.self, from: data) }
        catch { throw AppError.decoding }
        try activity.validate()
        return activity
    }

    private func watchlistGET<T: Decodable & TraktPageIdentifiable>(
        path: String,
        accessToken: String
    ) async throws -> [T] {
        try await paginatedGET(path: path, accessToken: accessToken, requiresCompleteEvidence: false, validateScope: {})
    }

    private func pageSize(_ path: String) -> Int {
        historyRead != nil && (path == "/users/me/history" || path.hasPrefix("/users/me/history/")) ? 250 : 100
    }

    private func pageRequest(
        _ path: String, accessToken: String?, page: Int, query: [URLQueryItem] = [], maximumResponseBytes: Int? = nil
    ) -> Endpoint {
        var endpoint = Endpoint(method: .get, path: path, queryItems: query + [
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "limit", value: String(pageSize(path)))
        ], headers: headers(accessToken: accessToken))
        if let maximumResponseBytes { endpoint.maximumResponseBytes = maximumResponseBytes }
        if maximumResponseBytes != nil || path.hasPrefix("/users/me/history/") {
            endpoint.redirectPolicy = .sameOrigin
            endpoint.redactsURLForLogging = true
        }
        return endpoint
    }

    func paginatedGET<T: Decodable & TraktPageIdentifiable>(
        path: String, accessToken: String?, requiresCompleteEvidence: Bool,
        query: [URLQueryItem] = [], maximumResponseBytes: Int? = nil,
        reportCorrectedWatchTotal: Bool = false,
        probeDisplayTail: Bool = false,
        reportFilteredPaginationChange: Bool = false,
        firstPage: (Data, HTTPURLResponse)? = nil,
        singlePageOnly: Bool = false,
        decodePage: @escaping @Sendable (Data) throws -> [T] = { try JSONDecoder.plozz.decode([T].self, from: $0) },
        onLongHistory: ([T]) -> Bool = { _ in false },
        validateScope: @escaping @Sendable () async throws -> Void
    ) async throws -> [T] {
        let limit = pageSize(path)
        let maximumPages = 100_000 / limit
        var page = 1
        var result: [T] = []
        var seenIDs: Set<Int> = []
        var expectedItemCount: Int?
        var expectedPageCount: Int?
        let combined = path == "/users/me/history"
        let parallelHistory = historyRead != nil && requiresCompleteEvidence
            && (combined || path == "/users/me/history/movies" || path == "/users/me/history/episodes")
        let canRebuildFromRanges = reportCorrectedWatchTotal && parallelHistory && combined && query.isEmpty
        func request(_ page: Int) -> Endpoint {
            pageRequest(path, accessToken: accessToken, page: page, query: query, maximumResponseBytes: maximumResponseBytes)
        }
        typealias Page = Result<([T], HTTPURLResponse), Error>
        @Sendable func decode(_ data: Data) throws -> [T] {
            if let maximumResponseBytes, data.count > maximumResponseBytes {
                throw TrackerHistoryError.incompleteSnapshot
            }
            do { return try decodePage(data) }
            catch { throw AppError.decoding }
        }
        var pending: [Int: Page] = [:]
        var truncatedTotal: Int?
        while page <= maximumPages {
            try Task.checkCancellation()
            if let truncatedTotal, let original = expectedItemCount, pending[page] == nil {
                try await validateScope()
                throw TraktCorrectedWatchTotal(ids: seenIDs, count: original, disputedIDs: [], truncatedTotal: truncatedTotal)
            }
            // Consume in order so corrections and duplicate checks see the exact prefix.
            if parallelHistory, pending[page] == nil, let last = expectedPageCount, page < last {
                let width = combined && !query.isEmpty && page > 5 ? 8 : 4
                var numbers = Array(page...min(page + width - 1, last)).filter { pending[$0] == nil }
                let checkTail = (reportFilteredPaginationChange || (probeDisplayTail && canRebuildFromRanges))
                    && page == 2 && last > page + 3
                if checkTail && probeDisplayTail && canRebuildFromRanges && onLongHistory(result) { numbers.removeLast() }
                if checkTail { numbers[numbers.count - 1] = last }
                let batch = try await withThrowingTaskGroup(of: (Int, Page).self) { group in
                    for number in numbers {
                        let endpoint = request(number)
                        group.addTask {
                            let data: Data, response: HTTPURLResponse
                            do { (data, response) = try await readPage(endpoint, validate: validateScope) }
                            catch let error as URLError where error.code != .cancelled { return (number, .failure(error)) }
                            catch let error as AppError where error == .serverUnreachable || error == .invalidResponse {
                                return (number, .failure(error))
                            }
                            try Task.checkCancellation()
                            if response.statusCode != 200 {
                                let error = oauthError(data: data, response: response)
                                if error.interruptsAccountReads { throw error }
                                return (number, .failure(error))
                            }
                            return (number, Result { (try decode(data), response) })
                        }
                    }
                    var batch: [Int: Page] = [:]
                    for try await (number, result) in group { batch[number] = result }
                    return batch
                }
                try Task.checkCancellation()
                try await validateScope()
                if checkTail, case let .success((entries, tail)) = batch[last],
                   tail.value(forHTTPHeaderField: "X-Pagination-Page").flatMap(Int.init) == last,
                   tail.value(forHTTPHeaderField: "X-Pagination-Limit").flatMap(Int.init) == limit,
                   let count = tail.value(forHTTPHeaderField: "X-Pagination-Item-Count").flatMap(Int.init),
                   (0...(limit * maximumPages)).contains(count), count != expectedItemCount,
                   let pages = tail.value(forHTTPHeaderField: "X-Pagination-Page-Count").flatMap(Int.init) {
                    if reportFilteredPaginationChange { throw TraktFilteredPaginationChanged() }
                    // An empty page beyond the corrected end makes the original walk unusable.
                    // Validate the rest of this batch before switching to independent ranges.
                    if entries.isEmpty, pages == last - 1, count == pages * limit {
                        truncatedTotal = count
                    }
                }
                pending.merge(batch) { _, new in new }
            }
            let (entries, response): ([T], HTTPURLResponse)
            if let buffered = pending.removeValue(forKey: page) {
                (entries, response) = try buffered.get()
            } else {
                let data: Data
                if page == 1, let firstPage { (data, response) = firstPage }
                else { (data, response) = try await readPage(request(page), validate: validateScope) }
                try Task.checkCancellation()
                try await validateScope()
                if requiresCompleteEvidence {
                    guard response.statusCode == 200 else { throw oauthError(data: data, response: response) }
                } else {
                    try validateWatchlistStatus(response, idempotentMutation: false)
                }
                entries = try decode(data)
            }
            if requiresCompleteEvidence {
                // Log only fixed labels, never paths, accounts, headers or media
                // records.
                let source: StaticString = path == "/users/me/history" ? "watches" : path == "/sync/playback" ? "playback" : "other"
                guard response.value(forHTTPHeaderField: "X-Pagination-Page").flatMap(Int.init) == page,
                      response.value(forHTTPHeaderField: "X-Pagination-Limit").flatMap(Int.init) == limit,
                      let count = response.value(forHTTPHeaderField: "X-Pagination-Item-Count").flatMap(Int.init),
                      let pages = response.value(forHTTPHeaderField: "X-Pagination-Page-Count").flatMap(Int.init) else {
                    throw TraktHistoryDiagnostics.incomplete(source, "pagination-headers")
                }
                // Watch totals can shrink on the final page. Use only the IDs for
                // independent verification; never publish that read.
                if reportCorrectedWatchTotal, let original = expectedItemCount, count < original,
                   expectedPageCount == pages, page == pages, page > 1,
                   !entries.isEmpty, entries.count <= limit, seenIDs.count + entries.count == count {
                    let ids = seenIDs.union(entries.map(\.id))
                    guard ids.count == count else { throw TraktHistoryDiagnostics.incomplete(source, "duplicate-record") }
                    throw TraktCorrectedWatchTotal(ids: ids, count: count, disputedIDs: [])
                }
                guard (0...(limit * maximumPages)).contains(count) else {
                    throw TraktHistoryDiagnostics.incomplete(source, "pagination-totals")
                }
                if singlePageOnly, pages > 1 { throw TrackerHistoryError.incompleteSnapshot }
                if page == 1 {
                    result.reserveCapacity(count)
                    seenIDs.reserveCapacity(count)
                }
                guard (expectedItemCount == nil || expectedItemCount == count),
                      (expectedPageCount == nil || expectedPageCount == pages) else {
                    if reportFilteredPaginationChange { throw TraktFilteredPaginationChanged() }
                    if canRebuildFromRanges, let original = expectedItemCount, count != original {
                        throw TraktCorrectedWatchTotal(ids: seenIDs, count: original, disputedIDs: Set(entries.map(\.id)),
                                                       truncatedTotal: truncatedTotal)
                    }
                    throw TraktHistoryDiagnostics.incomplete(source, "pagination-totals")
                }
                guard (count == 0 && page == 1 && (pages == 0 || pages == 1))
                        || (count > 0 && pages == (count + limit - 1) / limit && page <= pages),
                      entries.count == min(limit, max(0, count - (page - 1) * limit)) else {
                    throw TraktHistoryDiagnostics.incomplete(source, "page-size")
                }
                guard Set(entries.map(\.id)).count == entries.count else {
                    throw TraktHistoryDiagnostics.incomplete(source, "duplicate-record")
                }
                guard entries.allSatisfy({ !seenIDs.contains($0.id) }) else {
                    if reportFilteredPaginationChange { throw TraktFilteredPaginationChanged() }
                    if canRebuildFromRanges {
                        throw TraktCorrectedWatchTotal(ids: seenIDs, count: count, disputedIDs: Set(entries.map(\.id)),
                                                       truncatedTotal: truncatedTotal)
                    }
                    throw TraktHistoryDiagnostics.incomplete(source, "duplicate-record")
                }
                if path == "/users/me/history", pages > 0 {
                    await TrackerHistoryReadDetail.report?(query.isEmpty ? .watches(page: page, total: pages)
                        : .verifyingRange(page: page, total: pages))
                } else { await TrackerHistoryReadDetail.report?(nil) }
            }
            for entry in entries {
                guard seenIDs.insert(entry.id).inserted else {
                    throw WatchlistDestinationError.transient
                }
                result.append(entry)
            }
            let itemCount = response.value(
                forHTTPHeaderField: "X-Pagination-Item-Count"
            ).flatMap(Int.init)
            if expectedItemCount != nil, itemCount == nil {
                throw WatchlistDestinationError.transient
            }

            if let itemCount {
                guard expectedItemCount == nil || expectedItemCount == itemCount else {
                    throw WatchlistDestinationError.transient
                }
                expectedItemCount = itemCount
            }
            let pageCount = response.value(
                forHTTPHeaderField: "X-Pagination-Page-Count"
            ).flatMap(Int.init)
            if expectedPageCount != nil, pageCount == nil {
                throw WatchlistDestinationError.transient
            }
            if let pageCount {
                guard expectedPageCount == nil || expectedPageCount == pageCount else {
                    throw WatchlistDestinationError.transient
                }
                expectedPageCount = pageCount
                if pageCount == 0, entries.isEmpty {
                    guard expectedItemCount == nil || expectedItemCount == 0 else {
                        throw WatchlistDestinationError.transient
                    }
                    return result
                }
                guard pageCount >= page else {
                    throw WatchlistDestinationError.transient
                }
                if page >= pageCount {
                    guard expectedItemCount == nil
                            || expectedItemCount == result.count else {
                        throw WatchlistDestinationError.transient
                    }
                    return result
                }
            } else {
                if entries.count < limit { return result }
                throw WatchlistDestinationError.transient
            }
            page += 1
        }
        if requiresCompleteEvidence { throw TrackerHistoryError.incompleteSnapshot }
        throw WatchlistDestinationError.transient
    }

    static func parseTimestamp(_ value: String) -> Date? {
        try? Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value)
    }

    private func validateWatchlistStatus(
        _ response: HTTPURLResponse,
        idempotentMutation: Bool
    ) throws {
        switch response.statusCode {
        case 200...299:
            return
        case 401, 403:
            throw WatchlistDestinationError.authenticationRequired
        case 404:
            throw WatchlistDestinationError.unsupportedIdentity
        case 409 where idempotentMutation:
            return
        case 429:
            throw WatchlistDestinationError.rateLimited(
                retryAfter: response.value(
                    forHTTPHeaderField: "Retry-After"
                ).flatMap(TimeInterval.init)
            )
        case 500...599:
            throw WatchlistDestinationError.transient
        default:
            throw WatchlistDestinationError.permanent
        }
    }

}

protocol TraktPageIdentifiable: Sendable {
    var id: Int { get }
}

extension TraktWatchlistMovieEntry: TraktPageIdentifiable {}
extension TraktWatchlistShowEntry: TraktPageIdentifiable {}
extension TraktDroppedShowEntry: TraktPageIdentifiable {
    var id: Int { show.ids.trakt ?? 0 }
}
extension TraktHistoryRecord: TraktPageIdentifiable {}

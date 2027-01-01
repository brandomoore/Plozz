import CoreModels
import CoreNetworking
import Foundation
import MetadataKit

public enum UpcomingFeedLoader {
    @MainActor public static func scopeKey(
        profileID: String, accounts: [ResolvedAccount],
        requestIdentity: SeerRequestIdentity, connectionRevision: UUID?,
        language: String, regionCode: String?, requestServerURL: String? = nil,
        observesHistoryInPlace: Bool = false
    ) -> String {
        let sources = accounts.map { account in
            var fields = [
                account.account.id, account.account.server.id, account.account.server.baseURL.absoluteString,
                account.account.userID, account.plexHomeUserID ?? "",
                account.credentialRevision.rawValue.uuidString,
            ]
            if let history = account.provider.trackerWatchHistory,
               let scope = observesHistoryInPlace ? history.viewerScope : history.exportScope {
                fields.append(scope)
            }
            return fields.map { "\($0.utf8.count):\($0)" }.joined()
        }.sorted().joined(separator: "|")
        return [
            "interested-titles-v3", profileID, sources, String(describing: requestIdentity),
            connectionRevision?.uuidString ?? "", language, regionCode ?? "", requestServerURL ?? "",
        ].map { "\($0.utf8.count):\($0)" }.joined()
    }

    public static func window(now: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        return DateInterval(
            start: calendar.date(byAdding: .day, value: -30, to: today)!,
            end: calendar.date(byAdding: .day, value: 91, to: today)!
        )
    }

    public static func load(
        accounts: [ResolvedAccount], watchlist: [MediaItem], aliases: MediaAliasSnapshot = .empty,
        regionCode: String?,
        interval: DateInterval, now: Date = Date(),
        requestedTitles: @escaping @Sendable () async throws -> [MediaItem],
        isCurrent: @escaping @MainActor @Sendable () -> Bool,
        onProgress: @escaping @MainActor @Sendable ([UpcomingRelease]) -> Void = { _ in },
        schedule: @escaping @Sendable (MediaItem, DateInterval) async throws -> [UpcomingEpisode] = {
            try await SeriesScheduleResolver.shared.calendarEpisodes(for: MetadataQuery($0), in: $1)
        },
        movieAvailability: @escaping @Sendable (MediaItem, String) async -> ExternalTitleAvailability = {
            await ExternalTitleMetadataResolver.shared.availability(for: $0, regionCode: $1)
        }
    ) async throws -> UpcomingFeedSnapshot {
        let start = ContinuousClock.now
        try await checkScope(isCurrent)
        let savedTitles = watchlist.filter { $0.kind == .movie || $0.kind == .series }
        let journal = LibraryDiagnosticJournal.shared
        journal.recordUpcoming(.discovering(accounts: accounts.count, saved: savedTitles.count))
        let limiter = ConcurrencyLimiter(limit: 4)
        @Sendable func resolve(
            _ titles: [MediaItem], watching: Bool = false, requested: [MediaItem] = [],
            continuing: [MediaItemSourceIdentity: [MediaItem]] = [:],
            trackerFeeds: [String: TrackerHistoryFeed] = [:]
        ) async throws -> UpcomingFeedSnapshot
        {
            let schedulingStart = ContinuousClock.now
            @Sendable func interests(for item: MediaItem) -> Set<UpcomingInterest> {
                var interests = Set<UpcomingInterest>()
                if watching { interests.insert(.watching) }
                if savedTitles.contains(where: { sameTitle($0, item) }) { interests.insert(.watchlist) }
                if requested.contains(where: { sameTitle($0, item) }) { interests.insert(.requested) }
                return interests
            }
            journal.recordUpcoming(.scheduling(watching: watching, titles: titles.count))
            let lookups: [Int: ScheduleLookup] = watching ? [:] : try await scheduleLookups(
                for: titles, saved: savedTitles, accounts: accounts, aliases: aliases, isCurrent: isCurrent
            )
            let batches = await map(Array(titles.indices)) { index -> (
                releases: [UpcomingRelease], failed: Bool, cancelled: Bool, reason: LibraryDiagnosticJournal.Reason?
            ) in
                let item = titles[index]
                do {
                    let batch: (releases: [UpcomingRelease], failed: Bool) = try await limiter.runUnlessCancelled {
                        try await checkScope(isCurrent)
                        let interests = interests(for: item)
                        if item.kind == .series {
                            var query = item
                            var lookupFailed = false
                            if let lookup = lookups[index] {
                                do {
                                    query = try await lookup.enrich(item)
                                } catch is CancellationError {
                                    throw CancellationError()
                                } catch {
                                    lookupFailed = true
                                    PlozzLog.networking.error("Upcoming series metadata could not be refreshed")
                                }
                                try await checkScope(isCurrent)
                            }
                            let episodes = try await schedule(query, interval)
                            var releases = UpcomingReleaseBuilder.episodes(episodes, for: item, interests: interests)
                            guard watching, !releases.isEmpty else { return (releases, lookupFailed) }
                            let evidence = try await homeEpisodeEvidence(
                                for: item, episodes: episodes, now: now,
                                accounts: accounts, continuing: continuing, trackerFeeds: trackerFeeds, isCurrent: isCurrent
                            )
                            for index in releases.indices { releases[index].excludeFromHome(evidence.presence) }
                            return (releases, evidence.failed)
                        }
                        guard let regionCode else { return ([], false) }
                        let availability = await movieAvailability(item, regionCode)
                        guard availability.releaseDatesAvailable != false else { throw AppError.notFound }
                        let releases = UpcomingReleaseBuilder.movies(
                            availability.releaseEvents,
                            for: item, interests: interests, regionCode: regionCode
                        ).filter { $0.date >= interval.start && $0.date < interval.end }
                        return (releases, false)
                    }
                    try await checkScope(isCurrent)
                    if trackerFeeds.isEmpty, !batch.releases.isEmpty { await onProgress(batch.releases) }
                    return (batch.releases, batch.failed, false, nil)
                } catch is CancellationError {
                    return ([], false, true, nil)
                } catch {
                    PlozzLog.networking.error("Upcoming release dates could not be refreshed")
                    return ([], true, false, .init(error))
                }
            }
            try await checkScope(isCurrent)
            if !trackerFeeds.isEmpty, batches.contains(where: \.cancelled) { throw CancellationError() }
            let releases = batches.flatMap(\.releases)
            let failures = batches.count(where: \.failed)
            journal.recordUpcoming(.scheduleResult(
                watching: watching, releases: releases.count,
                noDates: batches.count { !$0.failed && !$0.cancelled && $0.releases.isEmpty },
                cancelled: batches.count(where: \.cancelled), failures: failures, firstError: batches.lazy.compactMap(\.reason).first
            ), since: schedulingStart)
            return UpcomingFeedSnapshot(
                releases: releases, failedSourceCount: failures,
                failedTitleInterests: zip(titles, batches).reduce(into: [:]) { result, pair in
                    if pair.1.failed && pair.1.releases.isEmpty {
                        result[UpcomingRelease.titleKey(for: pair.0), default: []]
                            .formUnion(interests(for: pair.0))
                    }
                },
                failedEpisodeStateTitles: Set(batches.filter(\.failed).compactMap { $0.releases.first?.titleKey })
            )
        }

        return try await withThrowingTaskGroup(of: UpcomingFeedSnapshot.self) { group in
            group.addTask {
                let watched = await map(accounts) { account -> WatchingHistory in
                    do {
                        return try await watchingTitles(account: account, isCurrent: isCurrent)
                    } catch is CancellationError {
                        journal.recordUpcoming(.cancelled, account: account.account.id)
                        return WatchingHistory()
                    } catch {
                        journal.recordUpcoming(.interrupted(reason: .init(error)), account: account.account.id)
                        PlozzLog.networking.error("Upcoming viewing history could not be refreshed")
                        return WatchingHistory(failed: true, denied: (error as? AppError)?.deniesLibraryAccess == true)
                    }
                }
                try await checkScope(isCurrent)
                var continuing: [MediaItemSourceIdentity: [MediaItem]] = [:]
                var trackerFeeds: [String: TrackerHistoryFeed] = [:]
                var denied = Set<String>()
                var failed = Set<String>()
                for (account, history) in zip(accounts, watched) {
                    if history.failed { failed.insert(account.account.id) }
                    if history.denied { denied.insert(account.account.id) }
                    trackerFeeds[account.account.id] = history.trackerFeed
                    for episode in history.continuingEpisodes {
                        guard let seriesID = episode.seriesID else { continue }
                        continuing[.init(accountID: account.account.id, itemID: seriesID), default: []].append(episode)
                    }
                }
                // A deferred roster can revoke a source. Rebuild merged titles from
                // the surviving copies before publishing any tracker results.
                var snapshot: UpcomingFeedSnapshot
                var previousCount: Int
                repeat {
                    previousCount = trackerFeeds.count
                    let items = zip(accounts, watched).flatMap { account, history in
                        denied.contains(account.account.id) ? [] : history.items
                    }
                    let titles = MediaItemMerger.merge(items).sorted {
                        let lhs = schedulePriority($0)
                        let rhs = schedulePriority($1)
                        if lhs != rhs { return lhs < rhs }
                        if $0.lastPlayedAt != $1.lastPlayedAt {
                            return ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast)
                        }
                        return $0.stablePresentationID < $1.stablePresentationID
                    }
                    snapshot = try await resolve(titles, watching: true, continuing: continuing, trackerFeeds: trackerFeeds)
                    for (id, feed) in trackerFeeds {
                        if try await !feed.validateUpcomingAccess() {
                            denied.insert(id)
                            trackerFeeds[id] = nil
                        }
                    }
                } while trackerFeeds.count < previousCount
                if !trackerFeeds.isEmpty, !snapshot.releases.isEmpty {
                    try await checkScope(isCurrent)
                    await onProgress(snapshot.releases)
                }
                snapshot.deniedAccountIDs = denied
                snapshot.failedAccountIDs = failed.union(denied)
                snapshot.failedSourceCount += snapshot.failedAccountIDs.count
                return snapshot
            }
            group.addTask {
                var requests: [MediaItem] = []
                var requestsFailed = false
                do {
                    requests = try await requestedTitles().filter { $0.kind == .movie || $0.kind == .series }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    PlozzLog.networking.error("Upcoming personal requests could not be refreshed")
                    requestsFailed = true
                }
                try await checkScope(isCurrent)
                var snapshot = try await resolve(MediaItemMerger.merge(savedTitles + requests), requested: requests)
                snapshot.requestsFailed = requestsFailed
                if requestsFailed { snapshot.failedSourceCount += 1 }
                return snapshot
            }
            var combined = UpcomingFeedSnapshot()
            for try await snapshot in group {
                combined.releases += snapshot.releases
                combined.failedSourceCount += snapshot.failedSourceCount
                combined.failedAccountIDs.formUnion(snapshot.failedAccountIDs)
                combined.deniedAccountIDs.formUnion(snapshot.deniedAccountIDs)
                combined.failedEpisodeStateTitles.formUnion(snapshot.failedEpisodeStateTitles)
                for (key, interests) in snapshot.failedTitleInterests {
                    combined.failedTitleInterests[key, default: []].formUnion(interests)
                }
                combined.requestsFailed = combined.requestsFailed || snapshot.requestsFailed
            }
            try await checkScope(isCurrent)
            combined.releases = UpcomingReleaseBuilder.merging(combined.releases)
            journal.recordUpcoming(.refreshed(
                releases: combined.releases.count, failedSources: combined.failedSourceCount, requestsFailed: combined.requestsFailed
            ), since: start)
            return combined
        }
    }

    private enum ScheduleLookup: Sendable {
        case metadata(MediaItem)
        case omitted(any MediaProvider, String)
        case failed(any Error)

        func enrich(_ item: MediaItem) async throws -> MediaItem {
            let detail: MediaItem
            switch self {
            case .metadata(let value): detail = value
            case .omitted(let provider, let id):
                detail = try await provider.item(id: id)
                guard detail.id == id else { throw AppError.invalidResponse }
            case .failed(let error): throw error
            }
            guard detail.kind == .series, detail.providerID(.tmdb) == item.providerID(.tmdb),
                  !MediaItemIdentity.externalIdentitiesConflict(
                    MediaItemIdentity.identities(for: item), MediaItemIdentity.identities(for: detail)
                  ) else { return item }
            var query = item
            for (namespace, _) in MediaItemIdentity.strongExternalNamespaces where query.providerID(namespace) == nil {
                query.providerIDs[namespace.canonicalKey] = detail.providerID(namespace)
            }
            if query.genres.isEmpty { query.genres = detail.genres }
            if query.tags.isEmpty { query.tags = detail.tags }
            return query
        }
    }

    private static func scheduleLookups(
        for titles: [MediaItem], saved: [MediaItem], accounts: [ResolvedAccount], aliases: MediaAliasSnapshot,
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async throws -> [Int: ScheduleLookup] {
        let savedIDs = Set(saved.map(\.stablePresentationID))
        var result: [Int: ScheduleLookup] = [:]
        for account in accounts {
            guard let provider = account.provider as? any SeriesScheduleMetadataProviding else { continue }
            let accountID = account.account.id
            var requests: [Int: String] = [:]
            for (index, item) in titles.enumerated() where item.kind == .series && result[index] == nil {
                guard savedIDs.contains(item.stablePresentationID), item.providerID(.tmdb) != nil,
                      item.providerID(.tvdb) == nil || (item.genres.isEmpty && item.tags.isEmpty) else { continue }
                if item.hasLibraryPrimary {
                    if item.sourceAccountID == accountID { requests[index] = item.id }
                } else if let alias = item.watchlistAliasID, let record = aliases.record(for: alias), record.kind == .series {
                    let matches = record.localSources.filter { $0.accountDescriptorID == accountID }
                    if matches.count == 1, let key = matches.first, aliases.aliases(for: key) == [record.id] {
                        requests[index] = key.providerItemID
                    }
                }
            }
            guard !requests.isEmpty else { continue }
            try await checkScope(isCurrent)
            do {
                let items = try await provider.seriesScheduleItems(for: Array(Set(requests.values)).sorted())
                for (index, id) in requests {
                    if let item = items[id], item.id == id {
                        result[index] = .metadata(item)
                    } else {
                        result[index] = .omitted(provider, id)
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                for index in requests.keys { result[index] = .failed(error) }
            }
            try await checkScope(isCurrent)
        }
        return result
    }

    static func sameTitle(_ lhs: MediaItem, _ rhs: MediaItem) -> Bool {
        guard lhs.kind == rhs.kind else { return false }
        let left = MediaItemIdentity.identities(for: lhs)
        let right = MediaItemIdentity.identities(for: rhs)
        guard !MediaItemIdentity.externalIdentitiesConflict(left, right) else { return false }
        return lhs.stablePresentationID == rhs.stablePresentationID || !Set(left).isDisjoint(with: right)
    }

    private static func schedulePriority(_ item: MediaItem) -> Int {
        switch item.seriesStatus {
        case .returning: 0
        case nil: 1
        case .ended, .canceled: 2
        }
    }

    private struct WatchingHistory: Sendable {
        var items: [MediaItem] = []
        var continuingEpisodes: [MediaItem] = []
        var trackerFeed: TrackerHistoryFeed?
        var failed = false
        var denied = false
    }

    private static func homeEpisodeEvidence(
        for series: MediaItem, episodes: [UpcomingEpisode], now: Date,
        accounts: [ResolvedAccount], continuing: [MediaItemSourceIdentity: [MediaItem]],
        trackerFeeds: [String: TrackerHistoryFeed],
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async throws -> (presence: EpisodePresenceIndex, failed: Bool) {
        let today = Calendar.current.startOfDay(for: now)
        let candidates = episodes.filter {
            $0.datePrecision == .dateOnly ? $0.airDate >= today : $0.airDate > now
        }
        var evidence: [MediaItem] = []
        var failed = false
        for account in accounts {
            let accountID = account.account.id
            guard let seriesID = accountID == series.sourceAccountID ? series.id : series.source(forAccountID: accountID)?.itemID
            else { continue }
            var onDeck = continuing[.init(accountID: accountID, itemID: seriesID)] ?? []
            if !candidates.isEmpty, let feed = trackerFeeds[accountID] {
                try await checkScope(isCurrent)
                do {
                    if let entry = try await feed.continuingEpisode(for: seriesID) { onDeck.append(entry) }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as AppError where error.deniesLibraryAccess {
                    throw error
                } catch let error as AppError where error.interruptsAccountReads {
                    failed = true
                    continue
                } catch {
                    failed = true
                    PlozzLog.networking.error("Upcoming continuing episode could not be refreshed")
                }
            }
            evidence += onDeck
            let known = EpisodePresenceIndex(ownedEpisodes: onDeck)
            let unchecked = candidates.filter { known.presentItem(for: $0) == nil }
            let seasons = Set(unchecked.compactMap(\.seasonNumber))
            let flat = unchecked.contains { $0.absoluteEpisodeNumber != nil }
            guard !seasons.isEmpty || flat else { continue }
            func watched(_ item: MediaItem) -> MediaItem? {
                guard item.kind == .episode, item.seriesID == nil || item.seriesID == seriesID else { return nil }
                var item = item
                if let history = account.provider.trackerWatchHistory, history.enabled {
                    guard item.seriesID == seriesID else { return nil }
                    item.providerIDs.mergeSeriesProviderIDs(from: series.providerIDs)
                    if item.episodeOrdering == nil { item.episodeOrdering = series.episodeOrdering }
                    item = history.project(item)
                }
                return item.isPlayed || item.hasBeenPlayed ? item : nil
            }
            do {
                try await checkScope(isCurrent)
                let children = try await account.provider.children(of: seriesID)
                evidence += children.compactMap(watched)
                for season in children where season.kind == .season {
                    guard season.seasonNumber.map(seasons.contains) == true
                        || (flat && (season.seasonNumber == nil || season.seasonNumber == 1)) else { continue }
                    try await checkScope(isCurrent)
                    let items = try await account.provider.episodes(inSeason: season.id, ofSeries: seriesID)
                    evidence += items.compactMap(watched)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch AppError.cancelled where trackerFeeds[accountID] != nil {
                throw CancellationError()
            } catch let error as AppError where error.deniesLibraryAccess && trackerFeeds[accountID] != nil {
                await trackerFeeds[accountID]?.denyUpcomingAccess()
                throw error
            } catch {
                failed = true
                PlozzLog.networking.error("Upcoming episode watch state could not be refreshed")
            }
        }
        return (EpisodePresenceIndex(ownedEpisodes: evidence), failed)
    }

    private static func watchingTitles(
        account: ResolvedAccount,
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async throws -> WatchingHistory {
        let start = ContinuousClock.now
        try await checkScope(isCurrent)
        let history = account.provider.trackerWatchHistory
        let records = history?.enabled == true ? history?.observations.count : nil
        LibraryDiagnosticJournal.shared.recordUpcoming(
            .catalog(provider: account.provider.kind, trackerRecords: records), account: account.account.id
        )
        if records == 0 { return WatchingHistory() }
        let libraries = try await account.provider.libraries().filter(\.supportsUpcomingReleases)
        try await checkScope(isCurrent)
        guard !libraries.isEmpty else { return WatchingHistory() }
        let feed = records == nil ? nil : TrackerHistoryFeed(account: account, upcomingLibraries: libraries)
        let keys = try await feed?.upcomingSeriesKeys()
        var series: [MediaItem] = []
        var continuingEpisodes: [MediaItem] = []
        var failure: LibraryDiagnosticJournal.Reason?
        var pages = 0
        var scanned = 0
        var reusedLibraries = 0
        for library in libraries where [.series, .mixedLibrary, .folder, .unknown].contains(library.kind) {
            do {
                var offset = 0
                var total: Int?
                var prefetched: [Int: Result<MediaPage, Error>] = [:]
                var seen = Set<String>()
                var matching: [String: [MediaIdentity]] = [:]
                var verified: [MediaItem] = []
                func collect(_ candidates: [MediaItem]) throws {
                    for candidate in candidates {
                        guard seen.insert(candidate.id).inserted else { throw AppError.invalidResponse }
                        guard candidate.kind == .series else { continue }
                        if let keys {
                            let ids = MediaItemIdentity.identities(for: candidate)
                            guard !keys.isDisjoint(with: ids) else { continue }
                            matching[candidate.id] = ids
                        }
                        var item = history?.project(candidate) ?? candidate
                        if feed != nil { verified.append(item) }
                        guard item.hasViewingProgress else { continue }
                        item.sourceAccountID = account.account.id
                        item.libraryID = library.id
                        series.append(item)
                    }
                }
                if keys?.isEmpty == true { continue }
                if let candidates = try await feed?.upcomingSeries(in: library) {
                    try await checkScope(isCurrent)
                    try collect(candidates)
                    try await feed?.useUpcomingCatalog(verified, in: library)
                    reusedLibraries += 1
                    continue
                }
                while true {
                    try await checkScope(isCurrent)
                    let request = PageRequest(startIndex: offset, limit: 200)
                    let page: MediaPage
                    if let buffered = prefetched.removeValue(forKey: offset) {
                        page = try buffered.get()
                    } else {
                        page = try await account.provider.items(in: library.id, kind: .series, page: request)
                    }
                    try await checkScope(isCurrent)
                    guard page.startIndex == offset,
                        feed == nil || (page.endIndex <= page.totalCount && (total == nil || total == page.totalCount)),
                        !page.items.isEmpty || !page.hasMore
                    else { throw AppError.invalidResponse }
                    total = page.totalCount
                    pages += 1
                    scanned += page.items.count
                    try collect(page.items)
                    if pages.nonzeroBitCount == 1 {
                        LibraryDiagnosticJournal.shared.recordUpcoming(
                            .scanning(pages: pages, series: scanned, watching: series.count), account: account.account.id
                        )
                    }
                    if !page.hasMore { break }
                    guard page.endIndex > offset else { throw AppError.invalidResponse }
                    offset = page.endIndex
                    if page.items.count != request.limit { prefetched.removeAll() }
                    if let feed, prefetched.isEmpty {
                        prefetched = try await feed.upcomingPages(after: page, in: library, limit: request.limit)
                    }
                }
                try await feed?.useUpcomingCatalog(verified, in: library)
                if matching.count * 4 < seen.count {
                    try await feed?.rememberUpcomingSeries(matching, in: library)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as AppError where error.deniesLibraryAccess {
                throw error
            } catch {
                failure = .init(error)
                PlozzLog.networking.error("Upcoming library history could not be refreshed")
            }
        }
        try await checkScope(isCurrent)
        do {
            let continuing: [MediaItem]
            if let feed {
                continuing = try await feed.items(.combined)
            } else {
                continuing = try await account.provider.continueWatching(limit: .max, includeSeriesRecency: false)
            }
            for var movie in continuing where movie.kind == .movie {
                movie.sourceAccountID = account.account.id
                series.append(movie)
            }
            var known = Set(series.map(\.id))
            continuingEpisodes = continuing.filter { $0.kind == .episode }
            for episode in continuingEpisodes {
                guard let id = episode.seriesID, known.insert(id).inserted else { continue }
                try await checkScope(isCurrent)
                var item = try await account.provider.item(id: id)
                guard item.kind == .series else { continue }
                if episode.hasViewingProgress { item.hasBeenPlayed = true }
                item.sourceAccountID = account.account.id
                series.append(item)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AppError where error.deniesLibraryAccess {
            throw error
        } catch {
            failure = .init(error)
            PlozzLog.networking.error("Upcoming in-progress history could not be refreshed")
        }
        try await checkScope(isCurrent)
        LibraryDiagnosticJournal.shared.recordUpcoming(
            .catalogRead(pages: pages, series: scanned, watching: series.count, reusedLibraries: reusedLibraries, failure: failure),
            account: account.account.id, since: start
        )
        return WatchingHistory(items: series, continuingEpisodes: continuingEpisodes, trackerFeed: feed, failed: failure != nil)
    }

    private static func checkScope(_ isCurrent: @MainActor @Sendable () -> Bool) async throws {
        try Task.checkCancellation()
        guard await isCurrent() else { throw CancellationError() }
    }

    private static func map<Input: Sendable, Output: Sendable>(
        _ inputs: [Input], operation: @escaping @Sendable (Input) async -> Output
    ) async -> [Output] {
        await withTaskGroup(of: (Int, Output).self) { group in
            var next = 0
            var results: [(Int, Output)] = []
            for index in inputs.indices.prefix(4) {
                group.addTask { (index, await operation(inputs[index])) }
                next += 1
            }
            while let result = await group.next() {
                results.append(result)
                if next < inputs.count, !Task.isCancelled {
                    let index = next
                    group.addTask { (index, await operation(inputs[index])) }
                    next += 1
                }
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
}

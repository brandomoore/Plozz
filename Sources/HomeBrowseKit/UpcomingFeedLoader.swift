import CoreModels
import CoreNetworking
import Foundation
import MetadataKit

public enum UpcomingFeedLoader {
    @MainActor public static func scopeKey(
        profileID: String, accounts: [ResolvedAccount],
        requestIdentity: SeerRequestIdentity, connectionRevision: UUID?,
        language: String, regionCode: String?, requestServerURL: String? = nil,
        observesHistoryInPlace: Bool = false, forCache: Bool = false
    ) -> String {
        let sources = accounts.map { account in
            var fields = [
                account.account.id, account.account.server.id, account.account.server.baseURL.absoluteString,
                account.account.userID, account.plexHomeUserID ?? "",
                account.credentialRevision.rawValue.uuidString,
            ]
            if let history = account.provider.trackerWatchHistory,
               let scope = forCache ? history.upcomingCacheScope : (observesHistoryInPlace ? history.viewerScope : history.upcomingReadScope) {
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
        let sourceIDs = Set(accounts.map(\.account.id))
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
            typealias Batch = (releases: [UpcomingRelease], failed: Bool, cancelled: Bool, reason: LibraryDiagnosticJournal.Reason?)
            typealias Schedule = (releases: [UpcomingRelease], failed: Bool, episodes: [UpcomingEpisode])
            enum Stage: Sendable {
                case check(Schedule)
                case finished(Batch)
            }
            @Sendable func resolveTitle(_ index: Int, checking: Schedule?) async -> Stage {
                let item = titles[index]
                do {
                    var batch: Schedule
                    if let checking {
                        batch = checking
                        try await checkScope(isCurrent)
                        let evidence = try await homeEpisodeEvidence(
                            for: item, episodes: batch.episodes, now: now,
                            accounts: accounts, continuing: continuing, trackerFeeds: trackerFeeds, isCurrent: isCurrent
                        )
                        for i in batch.releases.indices { batch.releases[i].excludeFromHome(evidence.presence) }
                        batch.failed = batch.failed || evidence.failed
                    } else {
                        batch = try await dates()
                        if watching, !batch.releases.isEmpty, !batch.episodes.isEmpty { return .check(batch) }
                    }
                    try await checkScope(isCurrent)
                    if trackerFeeds.isEmpty, !batch.releases.isEmpty,
                       watching || sourceIDs.isDisjoint(with: item.allSourceAccountIDs) {
                        await onProgress(batch.releases)
                    }
                    return .finished((batch.releases, batch.failed, false, nil))
                } catch is CancellationError {
                    return .finished(([], false, true, nil))
                } catch {
                    PlozzLog.networking.error("Upcoming release dates could not be refreshed")
                    return .finished(([], true, false, .init(error)))
                }

                func dates() async throws -> Schedule {
                    try await limiter.runUnlessCancelled {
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
                            return (UpcomingReleaseBuilder.episodes(episodes, for: item, interests: interests), lookupFailed, episodes)
                        }
                        guard let regionCode else { return ([], false, []) }
                        let availability = await movieAvailability(item, regionCode)
                        guard availability.releaseDatesAvailable != false else { throw AppError.notFound }
                        let releases = UpcomingReleaseBuilder.movies(
                            availability.releaseEvents,
                            for: item, interests: interests, regionCode: regionCode
                        ).filter { $0.date >= interval.start && $0.date < interval.end }
                        return (releases, false, [])
                    }
                }
            }
            let batches = await withTaskGroup(of: (Int, Bool, Stage).self) { group in
                var pending = titles.indices.makeIterator()
                var checks: ArraySlice<(Int, Schedule)> = []
                var activeChecks = 0
                var results: [Int: Batch] = [:]
                func enqueue(_ index: Int, checking: Schedule? = nil) {
                    group.addTask { (index, checking != nil, await resolveTitle(index, checking: checking)) }
                }
                for _ in 0..<4 {
                    if let index = pending.next() { enqueue(index) }
                }
                for await (index, checked, stage) in group {
                    if Task.isCancelled { break }
                    if checked { activeChecks -= 1 }
                    else if let next = pending.next() { enqueue(next) }
                    switch stage {
                    case .check(let batch): checks.append((index, batch))
                    case .finished(let result): results[index] = result
                    }
                    if activeChecks < 4, let (id, batch) = checks.popFirst() {
                        activeChecks += 1
                        enqueue(id, checking: batch)
                    }
                }
                return titles.indices.compactMap { results[$0] }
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
                if let history = accounts.first?.provider.trackerWatchHistory,
                   accounts.allSatisfy({ $0.provider.trackerWatchHistory === history }),
                   let preview = await history.upcomingPreview {
                    guard let account = accounts.first(where: { $0.provider is any TrackerSeriesRosterProviding }),
                          let roster = account.provider as? any TrackerSeriesRosterProviding else { return UpcomingFeedSnapshot() }
                    do {
                        try await previewFirstReleases(
                            accountID: account.account.id, roster: roster, history: history, preview: preview, interval: interval, now: now,
                            isCurrent: isCurrent, schedule: schedule, limiter: limiter, onProgress: onProgress
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let error as AppError where error.deniesLibraryAccess {
                        journal.recordUpcoming(.interrupted(reason: .init(error)), account: account.account.id)
                        var snapshot = UpcomingFeedSnapshot(failedSourceCount: 1, failedAccountIDs: [account.account.id])
                        snapshot.deniedAccountIDs = [account.account.id]
                        return snapshot
                    } catch {
                        PlozzLog.networking.info("Upcoming preview unavailable; waiting for full history")
                    }
                    return UpcomingFeedSnapshot()
                }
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
                // Rebuild merged titles from surviving copies after a deferred roster denial.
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
                    let resolved: UpcomingFeedSnapshot?
                    do {
                        resolved = try await resolve(titles, watching: true, continuing: continuing, trackerFeeds: trackerFeeds)
                    } catch is CancellationError {
                        resolved = nil
                    }
                    for (id, feed) in trackerFeeds where try await !feed.validateUpcomingAccess() {
                        denied.insert(id)
                        trackerFeeds[id] = nil
                    }
                    guard let resolved else {
                        if !denied.isEmpty { throw UpcomingAccessLoss.accounts(denied) }
                        throw CancellationError()
                    }
                    snapshot = resolved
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
            if !combined.deniedAccountIDs.isEmpty {
                combined.releases = UpcomingAccessLoss.accounts(combined.deniedAccountIDs).retaining(combined.releases)
            }
            combined.releases = UpcomingReleaseBuilder.merging(combined.releases)
            journal.recordUpcoming(.refreshed(
                releases: combined.releases.count, failedSources: combined.failedSourceCount, requestsFailed: combined.requestsFailed
            ), since: start)
            return combined
        }
    }

    private static func previewFirstReleases(
        accountID: String, roster: any TrackerSeriesRosterProviding,
        history: TrackerWatchHistory, preview: TrackerWatchHistory.UpcomingPreview,
        interval: DateInterval, now: Date,
        isCurrent: @escaping @MainActor @Sendable () -> Bool,
        schedule: @escaping @Sendable (MediaItem, DateInterval) async throws -> [UpcomingEpisode],
        limiter: ConcurrencyLimiter, onProgress: @escaping @MainActor @Sendable ([UpcomingRelease]) -> Void
    ) async throws {
        async let seed = preview.firstPage()
        let libraries = try await roster.historyLibraries().filter {
            $0.supportsUpcomingReleases && $0.synthesizedName != .browseFiles && !$0.id.isEmpty
                && ($0.sourceAccountID == nil || $0.sourceAccountID == accountID)
        }
        guard let library = libraries.first(where: { $0.kind == .series })
            ?? libraries.first(where: { [.mixedLibrary, .folder, .unknown].contains($0.kind) }) else { return }
        try await checkScope(isCurrent)
        let page = try await roster.items(in: library.id, kind: .series, page: .init(startIndex: 0, limit: roster.historyTitlePageSize))
        guard page.startIndex == 0, page.endIndex <= page.totalCount,
              Set(page.items.map(\.id)).count == page.items.count, let seed = await seed else { return }
        try await checkScope(isCurrent)
        var byID: [MediaIdentity: [Int]] = [:]
        for (index, ids) in seed.shows.enumerated() {
            for id in ids { byID[id, default: []].append(index) }
        }
        var candidates: [(Int, MediaItem)] = []
        for var item in page.items where item.kind == .series && item.locallyValidatedPlayableSource && !item.id.isEmpty {
            guard item.libraryID == nil || item.libraryID == library.id,
                  item.sourceAccountID == nil || item.sourceAccountID == accountID else { continue }
            let ids = MediaItemIdentity.identities(for: item)
            let matches = Set(ids.flatMap { byID[$0] ?? [] })
            guard matches.count == 1, let index = matches.first,
                  !MediaItemIdentity.externalIdentitiesConflict(ids, seed.shows[index]) else { continue }
            item.sourceAccountID = accountID
            item.libraryID = library.id
            candidates.append((index, item))
        }
        candidates.sort {
            let left = schedulePriority($0.1), right = schedulePriority($1.1)
            return left == right ? $0.0 < $1.0 : left < right
        }
        let width = 4
        let recent = Array(candidates.prefix(3 * width))
        enum PreviewStage: Sendable {
            case scheduled(Int, [UpcomingEpisode])
            case verified(Int, [UpcomingEpisode], [TrackerHistoryObservation])
        }
        try await withThrowingTaskGroup(of: PreviewStage.self) { group in
            var pending = recent.indices.makeIterator()
            func enqueue() {
                guard let index = pending.next() else { return }
                group.addTask {
                    try await limiter.runUnlessCancelled {
                        try await checkScope(isCurrent)
                        do {
                            return .scheduled(index, try await schedule(recent[index].1, interval))
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            PlozzLog.networking.info("Skipping unavailable preview schedule")
                            return .scheduled(index, [])
                        }
                    }
                }
            }
            for _ in 0..<width { enqueue() }
            var checks = 0
            for try await stage in group {
                try await checkScope(isCurrent)
                if case let .scheduled(index, episodes) = stage {
                    guard checks < width else { continue }
                    let (show, item) = recent[index]
                    let future = episodes.filter {
                        $0.airDate > now && $0.absoluteEpisodeNumber == nil && $0.seasonNumber != nil && $0.episodeNumber != nil
                            && !MediaItemIdentity.externalIdentitiesConflict(seed.shows[show], [$0.seriesIdentity])
                            && !MediaItemIdentity.externalIdentitiesConflict(MediaItemIdentity.identities(for: item), [$0.seriesIdentity])
                    }
                    if !future.isEmpty {
                        checks += 1
                        group.addTask {
                            do {
                                return .verified(index, future, try await seed.verifiedWatches(seed.shows[show]))
                            } catch let error as AppError where error.deniesLibraryAccess {
                                PlozzLog.networking.info("Tracker access denied during Upcoming preview")
                                throw CancellationError()
                            }
                        }
                    }
                    if checks < width { enqueue() }
                    continue
                }
                guard case let .verified(index, future, verified) = stage, !verified.isEmpty else { continue }
                let item = recent[index].1
                let inventory = try await roster.trackerEpisodes(seriesID: item.id, page: .init(startIndex: 0, limit: 250))
                guard inventory.startIndex == 0, inventory.endIndex == inventory.totalCount,
                      Set(inventory.items.map(\.id)).count == inventory.items.count,
                      inventory.items.allSatisfy({ episode in
                    guard !episode.id.isEmpty, episode.kind == .episode, episode.seriesID == item.id,
                          episode.libraryID == nil || episode.libraryID == library.id,
                          episode.sourceAccountID == nil || episode.sourceAccountID == accountID else { return false }
                    var episode = episode
                    episode.providerIDs.mergeSeriesProviderIDs(from: item.providerIDs)
                    if episode.episodeOrdering == nil { episode.episodeOrdering = item.episodeOrdering }
                    return verified.contains { $0.matches(episode) }
                }) else { continue }
                let unseen = future.filter { episode in
                    !verified.contains { $0.season == episode.seasonNumber && $0.episode == episode.episodeNumber }
                }
                guard !unseen.isEmpty else { continue }
                group.cancelAll()
                let releases = UpcomingReleaseBuilder.episodes(unseen, for: item, interests: [.watching])
                try await MainActor.run {
                    try Task.checkCancellation()
                    guard isCurrent(), history.upcomingPreview === preview else { throw CancellationError() }
                    onProgress(releases)
                }
                return
            }
            group.cancelAll()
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
        if records == 0 { return WatchingHistory(failed: await history?.refreshFailed == true) }
        if let history, await history.isRecentPreview { return WatchingHistory() }
        let libraries = try await account.provider.historyLibraries().filter(\.supportsUpcomingReleases)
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
                    let request = PageRequest(startIndex: offset, limit: feed == nil ? 200 : account.provider.historyTitlePageSize)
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
        _ inputs: [Input], width: Int = 4, operation: @escaping @Sendable (Input) async -> Output
    ) async -> [Output] {
        await withTaskGroup(of: (Int, Output).self) { group in
            var next = 0
            var results: [(Int, Output)] = []
            for index in inputs.indices.prefix(width) {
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

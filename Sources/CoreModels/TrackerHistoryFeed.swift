import Foundation

/// A library's episode inventory and one show's roster are different endpoints
/// (e.g. Plex section/all vs metadata/allLeaves).
package protocol TrackerSeriesRosterProviding: MediaProvider {
    var trackerRosterConcurrency: Int { get }
    func trackerEpisodes(seriesID: String, page: PageRequest) async throws -> MediaPage
}

extension TrackerSeriesRosterProviding {
    package var trackerRosterConcurrency: Int { 1 }
}

package protocol TrackerEpisodeWindowProviding: LibraryItemBatchProviding {
    /// Nil when the connected server does not support targeted episode reads.
    var trackerWindowConcurrency: Int? { get }
    var trackerWindowHints: TrackerWindowHints { get }
    /// The requested episode and its immediate neighbors, or empty if the anchor is absent.
    func trackerWindow(seriesID: String, at position: EpisodePresenceIndex.SeasonEpisode) async throws -> [MediaItem]
    func trackerWindow(seriesID: String, startingAt episodeID: String, extended: Bool) async throws -> [MediaItem]
}

/// One authenticated provider's lookup hints. Never cache a missing successor:
/// a gap or season boundary might have filled since the previous visit.
package actor TrackerWindowHints {
    typealias Position = EpisodePresenceIndex.SeasonEpisode
    private var anchors: [String: (position: Position, id: String, adjacent: String?)] = [:]

    package init() {}

    func remember(series: String, at position: Position, items: [MediaItem]) {
        guard let first = items.first else { return }
        let adjacent = items.count >= 2 && items[1].seasonNumber == position.season &&
            position.episode < Int.max && items[1].episodeNumber == position.episode + 1
        if anchors.count >= 512, anchors[series] == nil, let key = anchors.keys.first { anchors.removeValue(forKey: key) }
        anchors[series] = (position, first.id, adjacent ? items[1].id : nil)
    }

    func boundaryAnchor(series: String, at position: Position) -> String? {
        guard let anchor = anchors[series], anchor.position == position, anchor.adjacent == nil else { return nil }
        return anchor.id
    }

    func matches(_ ids: ArraySlice<String>, progress: [String: TrackerWatchHistory.EpisodeProgress]) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for id in ids {
            guard let anchor = anchors[id], let target = progress[id] else { continue }
            if anchor.position == target.pauses.first { result[id] = [anchor.id] }
            else if target.pauses.isEmpty, anchor.position == target.watched, let adjacent = anchor.adjacent {
                result[id] = [anchor.id, adjacent]
            }
        }
        return result
    }
}

package protocol TrackerLibraryTitlesProviding: MediaProvider {
    /// Returns only titles proven to be in this viewer's requested library.
    func trackerTitles(ids: [String], in libraryID: String) async throws -> [MediaItem]
}

/// Only matching hints survive across Home refreshes. Live library permissions,
/// episode matches and playable rows are verified again each time.
actor TrackerFeedIndexHints {
    typealias Hints = [MediaItemKind: [String: Set<String>]]
    private weak var store: IdentityIndexSnapshotStore?
    private var version: (history: UInt64, index: Int)?
    private var accounts = Set<String>()
    private var matches: [String: Hints] = [:]

    func ids(account: String, facts: [TrackerHistoryObservation], historyRevision: UInt64,
             in store: IdentityIndexSnapshotStore) throws -> Hints? {
        let revision = store.revision
        if self.store !== store || version?.history != historyRevision || version?.index != revision {
            let snapshot = store.current
            let accounts = snapshot.indexedAccountIDs
            var matches: [String: Hints] = [:]
            var lookedUp: [MediaItemKind: Set<[MediaIdentity]>] = [:]
            for fact in facts {
                try Task.checkCancellation()
                let kind: MediaItemKind = fact.kind == .movie ? .movie : .series
                let identities = fact.kind == .episode ? fact.seriesIdentities : fact.identities
                guard !identities.isEmpty, lookedUp[kind, default: []].insert(identities).inserted else { continue }
                for source in snapshot.sources(forIdentities: identities, kind: kind) {
                    matches[source.accountID, default: [:]][kind, default: [:]][source.libraryID ?? "", default: []]
                        .insert(source.itemID)
                }
            }
            self.store = store
            version = (historyRevision, revision)
            self.accounts = accounts
            self.matches = matches
        }
        return accounts.contains(account) ? matches[account] ?? [:] : nil
    }
}

/// One traversal of one authenticated catalog. Cache only verified rows, in memory, for
/// this viewer and tracker revision. No tracker identifier is ever used as a playback ID.
public actor TrackerHistoryFeed {
    public enum Shelf: Sendable {
        case resume, nextUp, combined

        fileprivate func includes(_ item: MediaItem) -> Bool {
            switch self {
            case .combined: true
            case .resume: (item.resumePosition ?? 0) > 0
            case .nextUp: (item.resumePosition ?? 0) == 0
            }
        }
    }

    private let provider: any MediaProvider
    private let accountID: String?
    private let gate = ConcurrencyLimiter(limit: 1)
    private let history: TrackerWatchHistory?
    private var revision: UInt64?
    private var libraries: [MediaLibrary]?
    private var rows: [String: LibraryRows] = [:]
    private var rateLimit: (error: AppError, until: Date)?
    private var indexedIDs: [MediaItemKind: [String: Set<String>]]?
    private var preparedIndex = false
    private enum InventoryLimit: Error { case tooLarge }

    private struct LibraryRows {
        let items: [MediaItem]
        let failure: AppError?
    }

    private struct Rosters {
        let library: MediaLibrary
        let parents: [String: MediaItem]
        let progress: [String: TrackerWatchHistory.EpisodeProgress]
        let width: Int
    }

    private struct RemainingShows {
        let rosters: Rosters
        let ids: ArraySlice<String>
        let latestActivity: Date
    }

    /// Allow an isolated lookup to fail, but don't walk a whole catalogue of failing endpoints.
    private struct ReadFailures {
        private var hadFailure = false
        var libraryFailure: AppError?
        var stopped: AppError?

        mutating func record(_ error: AppError) throws {
            switch error {
            case .invalidResponse, .decoding, .serverUnreachable:
                if hadFailure { stopped = error }
            case .rateLimited:
                stopped = error
            default:
                throw error
            }
            libraryFailure = error
            hadFailure = true
        }
    }

    public init(provider: any MediaProvider, accountID: String?) {
        self.provider = provider
        self.accountID = accountID
        history = provider.trackerWatchHistory
    }

    public func items(
        _ shelf: Shelf, inLibraries libraryIDs: [String]? = nil,
        excluding excluded: Set<String> = [], limit: Int = .max,
        onLeadingItems: (@Sendable ([MediaItem]) async -> Void)? = nil
    ) async throws -> [MediaItem] {
        try await gate.runUnlessCancelled {
            try await self.load(shelf, inLibraries: libraryIDs, excluding: excluded, limit: limit,
                                onLeadingItems: onLeadingItems)
        }
    }

    /// Resolve a detail suggestion for just the opened series. Even an old cached
    /// detail card has to prove it is still in this viewer's active catalogue.
    public func seriesEntry(for series: MediaItem) async throws -> MediaItem? {
        guard series.kind == .series, !series.id.isEmpty,
              series.sourceAccountID == nil || series.sourceAccountID == accountID else { return nil }
        if revision == nil { revision = await history?.revision }
        try await check()
        guard let history, history.observations.contains(where: { $0.kind != .movie && Self.canContribute($0) })
        else { return nil }
        let fresh = try await provider.libraries()
        try await check()
        for library in fresh where library.supportsUpcomingReleases && library.kind != .movie
            && library.synthesizedName != .browseFiles && !library.id.isEmpty
            && (accountID == nil || library.sourceAccountID == nil || library.sourceAccountID == accountID)
            && (series.libraryID == nil || series.libraryID == library.id) {
            var parent: MediaItem?
            try await exactTitles(.series, ids: [series.id], in: library) { parent = $0 }
            if let parent {
                let ids = Set(MediaItemIdentity.identities(for: parent))
                guard history.feedEvidence.contains(where: {
                    Self.canContribute($0) && ($0.kind == .episode
                        ? $0.seriesIdentities.isEmpty || !ids.isDisjoint(with: $0.seriesIdentities)
                        : $0.kind == .series && !ids.isDisjoint(with: $0.identities))
                }) else { continue }
                let entry = try await rosterEntry(for: parent.id, parent: parent, in: library, history: history)
                try await check()
                return entry
            }
        }
        return nil
    }

    private static func canContribute(_ record: TrackerHistoryObservation) -> Bool {
        switch record.fact {
        case .watched: record.kind == .episode
        case .resume, .pausedPercentage, .resumePercentage: record.kind != .series
        case .animeList(let progress): record.kind == .series && (progress.episodesWatched ?? 0) > 0
        default: false
        }
    }

    private func check() async throws {
        try Task.checkCancellation()
        guard let history, history.enabled, await history.revision == revision,
              provider.trackerWatchHistory === history else { throw CancellationError() }
    }

    private func load(
        _ shelf: Shelf, inLibraries libraryIDs: [String]?, excluding excluded: Set<String>, limit: Int,
        onLeadingItems: (@Sendable ([MediaItem]) async -> Void)?
    ) async throws -> [MediaItem] {
        if revision == nil { revision = await history?.revision }
        try await check()
        guard let history, limit > 0, libraryIDs?.isEmpty != true else { return [] }
        let facts = history.feedEvidence.filter(Self.canContribute)
        guard !facts.isEmpty else { return [] }
        if !preparedIndex {
            if let accountID, let revision, let index = await history.libraryIndex {
                indexedIDs = try await history.feedIndexHints.ids(account: accountID, facts: facts,
                                                                  historyRevision: revision, in: index)
                try await check()
            }
            preparedIndex = true
        }
        var collected: [String: LibraryRows] = [:]
        var failures = ReadFailures()
        if let rateLimit, rateLimit.until > Date() { failures.stopped = rateLimit.error }
        if libraries == nil {
            if let stopped = failures.stopped { throw stopped }
            do {
                let fresh = try await provider.libraries()
                try await check()
                libraries = fresh
            } catch let error as AppError {
                noteRateLimit(error)
                throw error
            }
        }
        var failure: AppError?
        var eligible = (libraries ?? []).filter { library in
            library.supportsUpcomingReleases
            && library.synthesizedName != .browseFiles && !library.id.isEmpty
            && (accountID == nil || library.sourceAccountID == nil || library.sourceAccountID == accountID)
            && !excluded.contains(library.id) && libraryIDs?.contains(library.id) != false
        }
        var remaining: [RemainingShows] = []
        if onLeadingItems != nil, let indexedIDs, (provider as? any TrackerEpisodeWindowProviding)?.trackerWindowConcurrency != nil,
           !facts.contains(where: { $0.kind == .episode && $0.seriesIdentities.isEmpty }) {
            eligible.removeAll { library in
                !indexedIDs.values.contains { $0[library.id] != nil || $0[""] != nil }
            }
        }
        func entries() -> [MediaItem] {
            eligible.flatMap { collected[$0.id]?.items.filter(shelf.includes) ?? [] }
        }
        for library in eligible {
            let matches: LibraryRows
            // Keep paging stable, but allow a retry when a partial library has no
            // usable matches for this shelf (e.g. only Next Up finished).
            if let cached = rows[library.id], cached.failure == nil || failures.stopped != nil
                || cached.items.contains(where: shelf.includes) {
                matches = cached
            } else if let stopped = failures.stopped {
                failure = stopped
                continue
            } else {
                failures.libraryFailure = nil
                var items: [MediaItem] = []
                var pending: RemainingShows?
                do {
                    pending = try await inventory(library, facts: facts, history: history, into: &items,
                                                  failures: &failures, preview: onLeadingItems != nil)
                } catch let error as AppError {
                    try recordLibraryError(error, failures: &failures)
                }
                try await check()
                if let error = failures.libraryFailure { noteRateLimit(error) }
                matches = LibraryRows(items: items, failure: failures.libraryFailure)
                if let pending { remaining.append(pending) }
                else if matches.failure == nil || !items.isEmpty { rows[library.id] = matches }
            }
            failure = matches.failure ?? failure
            collected[library.id] = matches
        }
        try await check()
        // Every library has now contributed its movie pauses and unranked shows.
        // Withhold ties and any card a pending show in *any* library could displace.
        if let onLeadingItems, failure == nil, let bound = remaining.map(\.latestActivity).max() {
            let visible = await history.visibleEntries(entries().filter { ($0.lastPlayedAt ?? .distantPast) > bound })
            try await check()
            if !visible.isEmpty {
                await onLeadingItems(Self.ranked(visible, limit: limit))
                try await check()
            }
        }
        for pending in remaining {
            if failures.stopped != nil { break }
            let id = pending.rosters.library.id
            guard let leading = collected[id] else { throw AppError.invalidResponse }
            failures.libraryFailure = leading.failure
            var tail: [MediaItem] = []
            do {
                try await resolve(pending.ids, in: pending.rosters, history: history, into: &tail, failures: &failures)
            } catch let error as AppError {
                try recordLibraryError(error, failures: &failures)
            }
            try await check()
            if let error = failures.libraryFailure {
                noteRateLimit(error)
                failure = error
            }
            let matches = LibraryRows(items: leading.items + tail, failure: failures.libraryFailure)
            collected[id] = matches
            if matches.failure == nil || !matches.items.isEmpty { rows[id] = matches }
        }
        let result = entries()
        if let failure {
            guard !result.isEmpty else { throw failure }
            LibraryDiagnosticJournal.shared.record(.init(
                provider: provider.kind, operation: .homeContinueWatching,
                failures: [.init(section: .continueWatching, error: failure)]
            ))
        }
        let visible = await history.visibleEntries(result)
        try await check()
        return Self.ranked(visible, limit: limit)
    }

    private func recordLibraryError(_ error: AppError, failures: inout ReadFailures) throws {
        if error.deniesLibraryAccess {
            rows.removeAll()
            libraries = nil
        }
        try failures.record(error)
    }

    private func noteRateLimit(_ error: AppError) {
        guard case let .rateLimited(delay) = error else { return }
        let seconds = delay.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 60
        rateLimit = (error, Date().addingTimeInterval(seconds))
    }

    private func inventory(
        _ library: MediaLibrary, facts: [TrackerHistoryObservation], history: TrackerWatchHistory,
        into result: inout [MediaItem], failures: inout ReadFailures, preview: Bool
    ) async throws -> RemainingShows? {
        if library.kind != .series, facts.contains(where: { $0.kind == .movie }) {
            try await titles(.movie, in: library, failures: &failures) { item in
                let projected = history.project(item)
                if Self.resumes(projected) { result.append(projected) }
            }
            if failures.stopped != nil { return nil }
        }
        guard library.kind != .movie, facts.contains(where: { $0.kind != .movie }) else { return nil }
        let parentIDs = Set(facts.flatMap { $0.kind == .series ? $0.identities : $0.seriesIdentities })
        let hasEpisodeOnly = facts.contains { $0.kind == .episode && $0.seriesIdentities.isEmpty }
        var parents: [String: MediaItem] = [:]
        if !parentIDs.isEmpty {
            try await titles(.series, in: library, failures: &failures) { series in
                if !parentIDs.isDisjoint(with: MediaItemIdentity.identities(for: series)) {
                    parents[series.id] = series
                }
            }
            if failures.stopped != nil { return nil }
        }
        var candidates = Set(parents.keys)
        if hasEpisodeOnly {
            // An episode-only ID has no indexed series key. A small catalogue discovery
            // pass may find its actual parent; never rank successors from a partial roster.
            do {
                try await walk(.episode, in: library, maxPages: 5) { item in
                    guard let id = item.seriesID, !id.isEmpty else { return }
                    let projected = history.project(item)
                    if Self.resumes(projected) || projected.isPlayed { candidates.insert(id) }
                }
            } catch AppError.notFound { /* This catalogue does not expose a library-wide episode inventory. */ }
            catch let error as AppError {
                try failures.record(error)
                if failures.stopped != nil { return nil }
            }
        }
        let windows = provider as? any TrackerEpisodeWindowProviding
        let windowWidth = windows?.trackerWindowConcurrency
        let progress = windowWidth != nil && !hasEpisodeOnly
            ? parents.compactMapValues { history.episodeProgress(for: $0) } : [:]
        if candidates.count > 24, provider is any MediaLibraryQueryProviding, progress.isEmpty {
            // In a small library a few pages replace dozens of show requests. Never
            // download a large library's complete episode inventory to save requests.
            do {
                var episodes: [String: [MediaItem]] = [:]
                try await walk(.episode, in: library, maxTotal: 2_000) { item in
                    guard let series = item.seriesID, candidates.contains(series) else { return }
                    episodes[series, default: []].append(Self.enriched(item, parent: parents[series], history: history))
                }
                result.append(contentsOf: episodes.values.compactMap(Self.seriesEntry(in:)))
                return nil
            } catch InventoryLimit.tooLarge {}
            catch AppError.notFound {}
            catch let error as AppError {
                // Discard partial bulk pages and try the verified shows individually.
                try failures.record(error)
                if failures.stopped != nil { return nil }
                // Count the failed optimization against the read budget, but a complete
                // fallback can still prove that a shelf is empty.
                failures.libraryFailure = nil
                LibraryDiagnosticJournal.shared.record(.init(
                    provider: provider.kind, operation: .homeContinueWatching,
                    failures: [.init(section: .continueWatching, error: error)]
                ))
            }
        }
        // A mixed traversal can still fetch full 200-item pages.
        let rosterWidth = (provider as? any TrackerSeriesRosterProviding)?.trackerRosterConcurrency ?? 1
        let width = max(1, progress.count == candidates.count ? windowWidth ?? rosterWidth : rosterWidth)
        let leadingCount = candidates.count - progress.count + width * 2
        let split = preview && candidates.count > leadingCount
        let ordered = candidates.sorted { lhs, rhs in
            if split {
                let a = progress[lhs]?.latestActivity
                let b = progress[rhs]?.latestActivity
                if let a, let b, a != b { return a > b }
                if (a == nil) != (b == nil) { return a == nil }
            }
            return lhs < rhs
        }
        let rosters = Rosters(library: library, parents: parents, progress: progress, width: width)
        let first = split ? leadingCount : ordered.count
        try await resolve(ordered[..<first], in: rosters, history: history, into: &result, failures: &failures)
        guard split else { return nil }
        guard let bound = progress[ordered[first]]?.latestActivity else { throw AppError.invalidResponse }
        return RemainingShows(rosters: rosters, ids: ordered[first...], latestActivity: bound)
    }

    private func resolve(
        _ shows: ArraySlice<String>, in rosters: Rosters, history: TrackerWatchHistory,
        into result: inout [MediaItem], failures: inout ReadFailures
    ) async throws {
        let library = rosters.library
        var refreshed: [String: [MediaItem]] = [:]
        if let windows = provider as? any TrackerEpisodeWindowProviding, !rosters.progress.isEmpty {
            let hints = await windows.trackerWindowHints.matches(shows, progress: rosters.progress)
            let ids = hints.keys.sorted()
            let batches = stride(from: 0, to: ids.count, by: 25).map { ids[$0..<min($0 + 25, ids.count)] }
            try await readBatches(batches) { shows in
                try await windows.libraryItems(ids: shows.flatMap { hints[$0] ?? [] })
            } consume: { shows, response in
                do {
                    let groups = Dictionary(grouping: try response.get(), by: \.seriesID)
                    for id in shows {
                        guard let group = groups[id] else { continue }
                        let ordered = EpisodeSequence.sorted(group)
                        guard ordered.map(\.id) == hints[id],
                              ordered.allSatisfy({ $0.kind == .episode && belongs($0, to: library) }) else { continue }
                        if ordered.count == 2 {
                            guard let first = ordered[0].episodeNumber, first < Int.max,
                                  ordered[1].episodeNumber == first + 1,
                                  ordered[1].seasonNumber == ordered[0].seasonNumber else { continue }
                        }
                        refreshed[id] = ordered
                    }
                } catch AppError.notFound { return true }
                catch let error as AppError {
                    try failures.record(error)
                    return false
                }
                return true
            }
            if failures.stopped != nil { return }
        }
        var pending = shows.makeIterator()
        try await withThrowingTaskGroup(of: MediaItem?.self) { group in
            func enqueue() {
                guard let id = pending.next() else { return }
                let pair = refreshed[id]
                let parent = rosters.parents[id]
                let progress = rosters.progress[id]
                group.addTask {
                    do {
                        return try await self.rosterEntry(for: id, parent: parent, in: library, history: history,
                                                          progress: progress, refreshed: pair)
                    } catch AppError.notFound {
                        return nil
                    }
                }
            }
            for _ in 0..<min(rosters.width, shows.count) { enqueue() }
            while let outcome = await group.nextResult() {
                try await check()
                // A concurrent denial still invalidates the whole shelf after a rate limit.
                if failures.stopped != nil {
                    if case .failure(let error as AppError) = outcome, error.deniesLibraryAccess { throw error }
                    continue
                }
                do {
                    if let entry = try outcome.get() { result.append(entry) }
                } catch let error as AppError {
                    try failures.record(error)
                    if failures.stopped != nil {
                        group.cancelAll()
                        continue
                    }
                }
                enqueue()
            }
        }
    }

    private func rosterEntry(
        for id: String, parent: MediaItem?, in library: MediaLibrary, history: TrackerWatchHistory,
        progress: TrackerWatchHistory.EpisodeProgress? = nil, refreshed: [MediaItem]? = nil
    ) async throws -> MediaItem? {
        if let windows = provider as? any TrackerEpisodeWindowProviding, let parent, let progress {
            do {
                return try await progressEntry(progress, parent: parent, in: library, history: history,
                                               using: windows, refreshed: refreshed)
            } catch AppError.invalidResponse, AppError.notFound, WindowFallback.needsRoster {
                // A server may ignore a season or continuation cursor. Discard
                // the window and resolve this show from its scoped roster.
                try await check()
            }
        }
        // A later page can change the successor. Never rank an incomplete roster.
        var projected: [MediaItem] = []
        try await roster(for: id, in: library) { item in
            projected.append(Self.enriched(item, parent: parent, history: history))
        }
        return Self.seriesEntry(in: projected)
    }

    private enum WindowFallback: Error { case needsRoster }

    private func progressEntry(
        _ progress: TrackerWatchHistory.EpisodeProgress, parent: MediaItem, in library: MediaLibrary,
        history: TrackerWatchHistory, using windows: any TrackerEpisodeWindowProviding, refreshed: [MediaItem]?
    ) async throws -> MediaItem? {
        func project(_ item: MediaItem) -> MediaItem? {
            guard item.kind == .episode, item.seriesID == parent.id, belongs(item, to: library) else { return nil }
            return Self.enriched(item.taggingLibrary(library.id), parent: parent, history: history)
        }
        func window(at position: EpisodePresenceIndex.SeasonEpisode, pause: Bool = false) async throws -> [MediaItem]? {
            try await check()
            if let refreshed, pause || refreshed.count == 2, let first = refreshed.first, first.seasonNumber == position.season,
               first.episodeNumber == position.episode { return refreshed }
            if !pause, let id = await windows.trackerWindowHints.boundaryAnchor(series: parent.id, at: position) {
                do {
                    let page = try await windows.trackerWindow(seriesID: parent.id, startingAt: id, extended: false)
                    try await check()
                    if let first = page.first, first.seasonNumber == position.season, first.episodeNumber == position.episode {
                        // A verified finale is not a missing anchor. Never backtrack from it.
                        if page.count == 1, project(first)?.isPlayed == true { return nil }
                        return page
                    }
                } catch AppError.notFound { /* Resolve the replacement by number. */ }
                try await check()
            }
            let items = try await windows.trackerWindow(seriesID: parent.id, at: position)
            try await check()
            await windows.trackerWindowHints.remember(series: parent.id, at: position, items: items)
            return items
        }
        // A stale pause and a newer watch can point to the same episode. Use
        // one live window for both, including a confirmed end of series.
        let targets = progress.watches.prefix(2)
        var resolved: [EpisodePresenceIndex.SeasonEpisode: [MediaItem]?] = [:]
        for position in progress.pauses {
            let shared = targets.contains(position)
            let items = try await window(at: position, pause: !shared)
            if shared { resolved.updateValue(items, forKey: position) }
            if let item = items?.first, item.seasonNumber == position.season, item.episodeNumber == position.episode,
               let resume = project(item), Self.resumes(resume) { return resume }
        }
        // A newer watch on another server may not exist in this library.
        var anchor: MediaItem?
        var items: [MediaItem] = []
        for position in targets {
            let candidate: [MediaItem]?
            if let existing = resolved[position] { candidate = existing }
            else { candidate = try await window(at: position) }
            guard let page = candidate else { return nil }
            guard let first = page.first, first.seasonNumber == position.season, first.episodeNumber == position.episode,
                  let watched = project(first), watched.isPlayed else {
                if progress.hasRanges { throw WindowFallback.needsRoster }
                continue
            }
            anchor = watched
            items = Array(page.dropFirst())
            break
        }
        guard let watched = anchor else {
            // Bound sparse-library misses instead of issuing one request per watch.
            guard progress.watches.count > 2 else { return nil }
            throw WindowFallback.needsRoster
        }
        guard let watchedSeason = watched.seasonNumber, let watchedEnd = watched.episodeNumberEnd ?? watched.episodeNumber
        else { throw AppError.invalidResponse }
        var cursor = watched
        while true {
            for item in items {
                guard item.seriesID == parent.id, item.kind == .episode, !item.id.isEmpty,
                      let season = item.seasonNumber, let episode = item.episodeNumber,
                      (season, episode) > (cursor.seasonNumber ?? -1, cursor.episodeNumber ?? -1)
                else { throw AppError.invalidResponse }
                cursor = item
                guard (season, episode) > (watchedSeason, watchedEnd),
                      var next = project(item), !next.isPlayed else { continue }
                next.lastPlayedAt = watched.lastPlayedAt
                return next
            }
            try await check()
            // A rewatch can put many completed episodes after the latest play.
            let page = try await windows.trackerWindow(seriesID: parent.id, startingAt: cursor.id,
                                                       extended: cursor.id != watched.id)
            try await check()
            guard let anchor = page.first, anchor.id == cursor.id, anchor.seasonNumber == cursor.seasonNumber,
                  anchor.episodeNumber == cursor.episodeNumber else { throw AppError.invalidResponse }
            items = Array(page.dropFirst())
            if items.isEmpty { return nil }
        }
    }

    private static func enriched(_ item: MediaItem, parent: MediaItem?, history: TrackerWatchHistory) -> MediaItem {
        var item = item
        if let parent {
            item.fillMissingSeriesArtwork(from: parent)
            item.providerIDs.mergeSeriesProviderIDs(from: parent.providerIDs)
            if item.episodeOrdering == nil { item.episodeOrdering = parent.episodeOrdering }
        }
        return history.project(item)
    }

    private func roster(for show: String, in library: MediaLibrary, visit: (MediaItem) -> Void) async throws {
        if let native = provider as? any TrackerSeriesRosterProviding {
            return try await walk(.episode, in: library, series: show, using: native, visit: visit)
        }
        try await check()
        let children = try await provider.children(of: show)
        try await check()
        let seasons = children.filter { $0.kind == .season && belongs($0, to: library)
            && ($0.seriesID == nil || $0.seriesID == show) }
        for child in children where child.kind == .episode && child.seriesID == show && belongs(child, to: library) {
            visit(child.taggingLibrary(library.id))
        }
        for season in seasons {
            try await check()
            let children = try await provider.episodes(inSeason: season.id, ofSeries: show)
            try await check()
            for child in children where child.kind == .episode && child.seriesID == show
                && (child.seasonID == nil || child.seasonID == season.id) && belongs(child, to: library) {
                var episode = child.taggingLibrary(library.id)
                if season.seriesID == show {
                    // A season can carry fuller series IDs than the catalog card.
                    episode.providerIDs.mergeSeriesProviderIDs(from: season.providerIDs, promotingBaseIDs: false)
                }
                visit(episode)
            }
        }
    }

    private func titles(
        _ kind: MediaItemKind, in library: MediaLibrary, failures: inout ReadFailures, visit: (MediaItem) -> Void
    ) async throws {
        // Cold Home is a preview, not a second background indexer. A newly
        // published identity index triggers a fresh scoped read for later matches.
        do {
            guard let indexedIDs else { return try await walk(kind, in: library, maxPages: 5, visit: visit) }
            let hints = (indexedIDs[kind]?[library.id] ?? []).union(indexedIDs[kind]?[""] ?? [])
            try await exactTitles(kind, ids: hints, in: library, skipFailedBatch: { error in
                try failures.record(error)
                return failures.stopped == nil
            }, visit: visit)
        } catch let error as AppError {
            try failures.record(error)
        }
    }

    private func exactTitles(
        _ kind: MediaItemKind, ids hints: Set<String>, in library: MediaLibrary,
        skipFailedBatch: (AppError) throws -> Bool = { throw $0 }, visit: (MediaItem) -> Void
    ) async throws {
        guard !hints.isEmpty else { return }
        var unresolved = hints
        let scoped = provider as? any TrackerLibraryTitlesProviding
        let batch = provider as? any LibraryItemBatchProviding
        if scoped != nil || batch != nil {
            let ids = hints.sorted()
            let batches = stride(from: 0, to: ids.count, by: 50).map { Array(ids[$0..<min($0 + 50, ids.count)]) }
            let completed = try await readBatches(batches) { ids in
                if let scoped { return try await scoped.trackerTitles(ids: ids, in: library.id) }
                guard let batch else { throw AppError.invalidResponse }
                return try await batch.libraryItems(ids: ids)
            } consume: { ids, response in
                let requested = Set(ids)
                let found: [MediaItem]
                unresolved.subtract(requested)
                do { found = try response.get() }
                catch AppError.notFound { return true }
                catch let error as AppError { return try skipFailedBatch(error) }
                guard found.allSatisfy({ requested.contains($0.id) }) else { throw AppError.invalidResponse }
                for item in found where item.kind == kind && belongs(item, to: library) {
                    if scoped != nil || item.libraryID == library.id { visit(item.taggingLibrary(library.id)) }
                    else { unresolved.insert(item.id) }
                }
                return true
            }
            if !completed { return }
        }
        // A nil library in a detail card cannot establish the index hint is still accurate.
        // Verify against the scoped title listing, not against an account-wide history feed.
        if !unresolved.isEmpty {
            try await walk(kind, in: library, until: { unresolved.isEmpty }) { item in
                if unresolved.remove(item.id) != nil { visit(item) }
            }
        }
    }

    // Consume concurrent reads in catalog order. A denial in any in-flight
    // batch must win over a partial result or a rate limit.
    @discardableResult
    private func readBatches<Input: Sendable, Output: Sendable>(
        _ inputs: [Input], fetch: @escaping @Sendable (Input) async throws -> Output,
        consume: (Input, Result<Output, Error>) throws -> Bool
    ) async throws -> Bool {
        let width = min(4, max(1, (provider as? any TrackerEpisodeWindowProviding)?.trackerWindowConcurrency ?? 1))
        for start in stride(from: 0, to: inputs.count, by: width) {
            try await check()
            let slice = inputs[start..<min(start + width, inputs.count)]
            let results = try await withThrowingTaskGroup(of: (Int, Result<Output, Error>).self) { group in
                for i in slice.indices {
                    let input = slice[i]
                    group.addTask {
                        do { return (i, .success(try await fetch(input))) }
                        catch let error as AppError where !error.deniesLibraryAccess && error != .cancelled {
                            return (i, .failure(error))
                        }
                    }
                }
                var results: [(Int, Result<Output, Error>)] = []
                for try await result in group { results.append(result) }
                return results.sorted { $0.0 < $1.0 }
            }
            try await check()
            for (i, result) in results {
                if try !consume(inputs[i], result) { return false }
            }
        }
        return true
    }

    private func belongs(_ item: MediaItem, to library: MediaLibrary) -> Bool {
        !item.id.isEmpty && item.locallyValidatedPlayableSource && !item.isUpcomingUnaired
            && !item.isExtra && !item.isTrailer && !item.isYouTubeTrailer
            && (accountID == nil || item.sourceAccountID == nil || item.sourceAccountID == accountID)
            && (item.libraryID == nil || item.libraryID == library.id)
    }

    private func walk(
        _ kind: MediaItemKind, in library: MediaLibrary, series: String? = nil,
        using roster: (any TrackerSeriesRosterProviding)? = nil, maxPages: Int = .max, maxTotal: Int = .max,
        until done: () -> Bool = { false }, visit: (MediaItem) -> Void
    ) async throws {
        var start = 0
        var seen = Set<String>()
        var total: Int?
        var pageCount = 0
        var prefetched: [Int: Result<MediaPage, Error>] = [:]
        repeat {
            try await check()
            let request = PageRequest(startIndex: start, limit: 200)
            let page: MediaPage
            if let roster, let series {
                page = try await roster.trackerEpisodes(seriesID: series, page: request)
            } else if let catalog = provider as? any MediaLibraryQueryProviding {
                if kind == .episode {
                    page = try await catalog.libraryQueryEpisodeInventory(in: library.id, page: request)
                } else if let result = prefetched.removeValue(forKey: start) {
                    page = try result.get()
                } else {
                    page = try await catalog.libraryQueryInventory(in: library.id, kind: kind, page: request)
                }
            } else {
                page = try await provider.items(in: library.id, kind: kind, page: request)
            }
            try await check()
            guard page.startIndex == start, page.items.count <= request.limit,
                  page.totalCount >= 0, total == nil || total == page.totalCount,
                  page.endIndex <= page.totalCount, !page.hasMore || !page.items.isEmpty
            else { throw AppError.invalidResponse }
            total = page.totalCount
            guard page.totalCount <= maxTotal else { throw InventoryLimit.tooLarge }
            for item in page.items {
                guard !item.id.isEmpty, seen.insert(item.id).inserted else { throw AppError.invalidResponse }
                guard item.kind == kind, belongs(item, to: library), series == nil || item.seriesID == series else { continue }
                visit(item.taggingLibrary(library.id))
            }
            start = page.endIndex
            pageCount += 1
            if !page.hasMore || done() || pageCount == maxPages { return }
            // Only speculate within the five-page cold title scan, and only
            // once the server has confirmed both the page size and total.
            if pageCount == 1, maxPages == 5, kind != .episode, page.items.count == request.limit,
               let catalog = provider as? any MediaLibraryQueryProviding,
               (provider as? any TrackerEpisodeWindowProviding)?.trackerWindowConcurrency != nil {
                let offsets = Array(stride(from: start, to: min(page.totalCount, maxPages * request.limit), by: request.limit))
                try await readBatches(offsets) { offset in
                    try await catalog.libraryQueryInventory(in: library.id, kind: kind,
                                                            page: .init(startIndex: offset, limit: request.limit))
                } consume: { offset, result in
                    prefetched[offset] = result
                    return true
                }
            }
        } while true
    }

    private static func ranked(_ items: [MediaItem], limit: Int) -> [MediaItem] {
        // Overlapping libraries can list the same playable item in this account.
        var seen = Set<String>()
        var result: [MediaItem] = []
        for item in items.sorted(by: recentFirst) where seen.insert(item.id).inserted {
            result.append(item)
            if result.count == limit { break }
        }
        return result
    }

    private static func recentFirst(_ a: MediaItem, _ b: MediaItem) -> Bool {
        let lhs = a.lastPlayedAt ?? .distantPast, rhs = b.lastPlayedAt ?? .distantPast
        return lhs != rhs ? lhs > rhs : a.id < b.id
    }

    private static func resumes(_ item: MediaItem) -> Bool {
        (item.resumePosition ?? 0) > 0 && ContinueWatchingPolicy.admits(item)
    }

    package static func seriesEntry(in projectedRoster: [MediaItem]) -> MediaItem? {
        if let resume = projectedRoster.filter(resumes).sorted(by: recentFirst).first { return resume }
        let order = EpisodeSequence.sorted(projectedRoster.filter {
            ($0.seasonNumber ?? -1) >= 0 && ($0.episodeNumber ?? 0) > 0
        })
        // With no event dates, advance from the furthest watched ordinal. Never wrap
        // a completed series back to its beginning or suggest another version of it.
        guard let watched = order.filter(\.isPlayed).max(by: {
            ($0.lastPlayedAt ?? .distantPast, $0.seasonNumber!, $0.episodeNumber!)
                < ($1.lastPlayedAt ?? .distantPast, $1.seasonNumber!, $1.episodeNumber!)
        }), var next = order.first(where: {
            !$0.isPlayed && ($0.seasonNumber!, $0.episodeNumber!)
                > (watched.seasonNumber!, watched.episodeNumberEnd ?? watched.episodeNumber!)
        }) else { return nil }
        next.lastPlayedAt = watched.lastPlayedAt
        return next
    }
}

public extension MediaProvider {
    /// Keep server mode's native endpoint. Tracker mode has no history fallback, including
    /// when signed out of all trackers or the catalog cannot be verified.
    func viewerContinueWatching(
        accountID: String?, limit: Int, inLibraries libraryIDs: [String]?, separateNextUp: Bool,
        excluding excluded: Set<String> = [], traversal: TrackerHistoryFeed? = nil
    ) async throws -> [MediaItem] {
        let history = trackerWatchHistory
        let revision = await history?.revision
        if history?.enabled == true {
            let traversal = traversal ?? TrackerHistoryFeed(provider: self, accountID: accountID)
            let rows = try await traversal.items(separateNextUp ? .resume : .combined, inLibraries: libraryIDs,
                                                 excluding: excluded, limit: limit)
            guard await history?.revision == revision else { throw CancellationError() }
            return rows
        }
        let items = try await homeContinueWatching(limit: limit, inLibraries: libraryIDs, separateNextUp: separateNextUp)
        guard await history?.revision == revision else { throw CancellationError() }
        return items
    }

    package func viewerHomeRowPage(
        _ feed: HomeRowFeed, accountID: String, startIndex: Int, limit: Int,
        trackerExclusions: Set<String>, traversal: TrackerHistoryFeed
    ) async throws -> HomeRowPage {
        let history = trackerWatchHistory
        let revision = await history?.revision
        if history?.enabled == true {
            let shelf: TrackerHistoryFeed.Shelf
            let library: String?
            switch feed {
            case .nextUp(let id): (shelf, library) = (.nextUp, id)
            case .server(let section, _, _, _) where section.kind.isWatchHistory:
                (shelf, library) = (section.trackerShelf, section.libraryID)
            default:
                return try await homeRowPage(feed, startIndex: startIndex, limit: limit)
            }
            guard startIndex >= 0, limit > 0, startIndex < Int.max - limit else { throw AppError.invalidResponse }
            let items = try await traversal.items(shelf, inLibraries: library.map { [$0] }, excluding: trackerExclusions)
            return .prefix(items, startIndex: startIndex, limit: limit)
        }
        let page = try await homeRowPage(feed, startIndex: startIndex, limit: limit)
        guard await history?.revision == revision else { throw CancellationError() }
        return page
    }

    package func viewerServerHomeContent(
        sections: [ServerHomeSection], limit: Int, excludingLibraryIDs excluded: Set<String>,
        trackerExclusions: Set<String>, traversal: TrackerHistoryFeed
    ) async -> [String: Result<ServerHomeRowContent, AppError>] {
        let history = trackerWatchHistory
        let revision = await history?.revision
        let native = history?.enabled == true ? sections.filter { !$0.kind.isWatchHistory } : sections
        var result = native.isEmpty ? [:] : await serverHomeContent(
            sections: native, limit: limit, excludingLibraryIDs: excluded
        )
        for section in sections where section.kind.isWatchHistory && history?.enabled == true {
            do {
                let items = try await traversal.items(section.trackerShelf, inLibraries: section.libraryID.map { [$0] },
                                                      excluding: trackerExclusions, limit: limit)
                result[section.id] = .success(.init(items: items))
            } catch {
                result[section.id] = .failure(error is CancellationError ? .cancelled : (error as? AppError ?? .invalidResponse))
            }
        }
        guard await history?.revision == revision else { return result.mapValues { _ in .failure(.cancelled) } }
        return result
    }
}

package extension ServerHomeSection {
    var trackerShelf: TrackerHistoryFeed.Shelf {
        kind == .nextUp ? .nextUp : includesNextUp ? .combined : .resume
    }

}

package extension HomeLibraryVisibility {
    func trackerContinueWatchingShelf(for account: ResolvedAccount) -> TrackerHistoryFeed.Shelf {
        if mergesNextUpRows { return .combined }
        if let native = rowCustomization?.availableServerRows.first(where: {
            $0.accountID == account.account.id && $0.section.kind == .continueWatching && $0.section.isAccountWideHistory
        }) { return native.section.trackerShelf }
        return account.provider.kind == .mediaShare || separatesNextUp
            || rowCustomization?.resolvedDefaults?.fallbackAccountIDs.contains(account.account.id) == true ? .resume : .combined
    }

    func excludedLibraryIDs(for accountID: String) -> Set<String> {
        let prefix = accountID + ":"
        return Set(disabledKeys.compactMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil })
    }
}

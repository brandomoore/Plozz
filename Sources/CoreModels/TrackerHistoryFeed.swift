import Foundation

/// A library's full episode inventory and a single show's roster can use distinct endpoints, such
/// as Plex section listings and allLeaves.
package protocol TrackerSeriesRosterProviding: MediaProvider {
    var trackerRosterConcurrency: Int { get }
    func trackerEpisodes(seriesID: String, page: PageRequest) async throws -> MediaPage
}

extension TrackerSeriesRosterProviding {
    package var trackerRosterConcurrency: Int { 1 }
}

package protocol TrackerEpisodeWindowProviding: LibraryItemBatchProviding {
    /// Nil means the server cannot perform targeted episode reads.
    var trackerWindowConcurrency: Int? { get }
    var trackerWindowHints: TrackerWindowHints { get }
    func trackerWindow(seriesID: String, at position: EpisodePresenceIndex.SeasonEpisode) async throws -> [MediaItem]
    func trackerWindow(seriesID: String, startingAt episodeID: String, extended: Bool) async throws -> [MediaItem]
}

/// Never cache a missing successor. A library gap or season boundary can fill between visits.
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
    func trackerLibraries() async throws -> [MediaLibrary]
    func trackerTitles(ids: [String], in libraryID: String) async throws -> [MediaItem]
}

extension MediaProvider {
    package var historyTitlePageSize: Int {
        self is any TrackerLibraryTitlesProviding ? 500 : 200
    }

    package func historyLibraries() async throws -> [MediaLibrary] {
        if let scoped = self as? any TrackerLibraryTitlesProviding {
            return try await scoped.trackerLibraries()
        }
        return try await libraries()
    }
}

struct TrackerFeedEvidence: Sendable {
    var count = 0
    var movies = Set<[MediaIdentity]>()
    var shows = Set<[MediaIdentity]>()
    var pausedEpisodes = Set<EpisodePresenceIndex.SeasonEpisode>()
    var parentIDs = Set<MediaIdentity>()
    var upcomingIDs = Set<MediaIdentity>()
    private var upcomingShows = Set<[MediaIdentity]>()
    var episodesWithoutSeriesID = 0
    var hasEpisodeOnly: Bool { episodesWithoutSeriesID > 0 }

    func coversAllShows(_ matches: [String: [MediaIdentity]]) -> Bool {
        var byID: [MediaIdentity: [[MediaIdentity]]] = [:]
        for ids in matches.values {
            for id in ids { byID[id, default: []].append(ids) }
        }
        return upcomingShows.allSatisfy { show in
            show.contains { id in
                byID[id]?.contains { !MediaItemIdentity.externalIdentitiesConflict(show, $0) } == true
            }
        }
    }

    mutating func add(_ record: TrackerHistoryObservation) -> [MediaIdentity] {
        var ids = record.kind == .episode ? record.seriesIdentities : record.identities
        if record.kind != .movie, !ids.isEmpty {
            let show = upcomingShows.insert(ids)
            if show.inserted { upcomingIDs.formUnion(ids) }
            ids = show.memberAfterInsert
        }
        let parents = record.kind == .episode ? ids : []
        switch record.fact {
        case .watched:
            guard record.kind == .episode else { return parents }
        case .resume, .pausedPercentage, .resumePercentage:
            guard record.kind != .series else { return parents }
            if let season = record.season, let episode = record.episode {
                pausedEpisodes.insert(.init(season: season, episode: episode))
            }
        case .animeList(let progress):
            guard record.kind == .series, (progress.episodesWatched ?? 0) > 0 else { return parents }
        default: return parents
        }
        count += 1
        if record.kind == .movie {
            movies.insert(ids)
        } else if ids.isEmpty {
            if record.kind == .episode { episodesWithoutSeriesID += 1 }
        } else if shows.insert(ids).inserted {
            parentIDs.formUnion(ids)
        }
        return parents
    }
}

actor TrackerFeedIndexHints {
    struct Scope: Hashable {
        let account: String
        let server: MediaServer
        let user: String
        let homeUser: String?
        let credential: CredentialRevision
        let library: MediaLibrary
        let store: ObjectIdentifier?
        let index: Int?
        let authority: UInt64
    }

    private struct Catalog {
        let keys: Set<MediaIdentity>
        let ids: Set<String>
        let expires: ContinuousClock.Instant
    }

    private struct HomeChecks {
        let revision: UInt64
        let caughtUp: Set<String>
        let expires: ContinuousClock.Instant
    }

    private var catalogs: [Scope: Catalog] = [:]
    private var home: [Scope: HomeChecks] = [:]

    func rememberSeries(_ ids: Set<String>, keys: Set<MediaIdentity>, scope: Scope) {
        catalogs = catalogs.filter { $0.value.expires > .now && $0.key.authority == scope.authority }
        guard !ids.isEmpty, ids.count <= 4096, catalogs.count < 32 else { return }
        catalogs[scope] = Catalog(keys: keys, ids: ids, expires: .now + .seconds(300))
    }

    func seriesIDs(keys: Set<MediaIdentity>, scope: Scope) -> Set<String>? {
        guard let catalog = catalogs[scope], catalog.expires > .now, keys.isSubset(of: catalog.keys) else { return nil }
        return catalog.ids
    }

    func publish(_ caughtUp: Set<String>, revision: UInt64, scope: Scope) {
        home = home.filter { $0.value.expires > .now && $0.value.revision == revision }
        guard !caughtUp.isEmpty, home.count < 32, caughtUp.count <= 4096 else { return }
        home[scope] = HomeChecks(revision: revision, caughtUp: caughtUp, expires: .now + .seconds(30))
    }

    func takeHomeChecks(revision: UInt64, scope: Scope) -> Set<String> {
        guard let checks = home.removeValue(forKey: scope), checks.revision == revision, checks.expires > .now else { return [] }
        return checks.caughtUp
    }

    typealias Hints = [MediaItemKind: [String: Set<String>]]
    private weak var store: IdentityIndexSnapshotStore?
    private var version: (history: UInt64, index: Int)?
    private var matches: [String: Hints] = [:]
    private var indexedLibraries: [String: Hints] = [:]

    func ids(account: String, facts: TrackerFeedEvidence, historyRevision: UInt64,
             in store: IdentityIndexSnapshotStore) throws -> Hints? {
        let revision = store.revision
        if self.store !== store || version?.history != historyRevision || version?.index != revision {
            let snapshot = store.current
            // An empty set means this library indexed titles of this kind but none matched.
            // Missing libraries still need the bounded cold scan.
            let libraries: [String: Hints]
            if self.store === store, version?.index == revision {
                libraries = indexedLibraries
            } else {
                libraries = snapshot.indexedLibrariesByKind().mapValues { kinds in
                    kinds.mapValues { Dictionary(uniqueKeysWithValues: $0.map { ($0, Set<String>()) }) }
                }
            }
            var matches = libraries
            for (kind, keys) in [(MediaItemKind.movie, facts.movies), (.series, facts.shows)] {
                for identities in keys where !identities.isEmpty {
                    try Task.checkCancellation()
                    for source in snapshot.sources(forIdentities: identities, kind: kind) {
                        matches[source.accountID, default: [:]][kind, default: [:]][source.libraryID ?? "", default: []]
                            .insert(source.itemID)
                    }
                }
            }
            self.store = store
            indexedLibraries = libraries
            version = (historyRevision, revision)
            self.matches = matches
        }
        return matches[account]
    }
}

/// Tracker IDs identify evidence, not playable files. Verified rows belong to one authenticated
/// catalog and tracker revision.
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
    private let account: ResolvedAccount?
    private let forUpcoming: Bool
    private let gate = ConcurrencyLimiter(limit: 1)
    private let history: TrackerWatchHistory?
    private var revision: UInt64?
    private var refresh: UUID?
    private var libraries: [MediaLibrary]?
    private var rows: [String: LibraryRows] = [:]
    private var rateLimit: (error: AppError, until: Date)?
    private var indexedIDs: [MediaItemKind: [String: Set<String>]]?
    private var preparedIndex = false
    private var preparedStore: ObjectIdentifier?
    private var preparedRevision: Int?
    private var scanScopes: [String: TrackerFeedIndexHints.Scope] = [:]
    private var verifiedSeries: [String: [MediaItem]] = [:]
    private var scheduledChecks: [String: (parent: MediaItem, library: MediaLibrary)] = [:]
    private var scheduledFailures = ReadFailures()
    private var upcomingAccessDenied = false
    private enum InventoryLimit: Error { case tooLarge }

    private struct LibraryRows {
        let items: [MediaItem]
        let failure: AppError?
    }

    private struct Rosters {
        let library: MediaLibrary
        let parents: [String: MediaItem]
        let progress: [String: TrackerWatchHistory.EpisodeProgress]
        var width: Int
    }

    private struct RemainingShows {
        let rosters: Rosters
        let ids: ArraySlice<String>
        let latestActivity: Date
    }

    private struct ReadFailures {
        var series = LibraryDiagnosticJournal.SeriesCounts()
        var checked: [TrackerFeedIndexHints.Scope: Set<String>] = [:]
        var indexedLookups = 0
        var scans = 0
        var matchedShows = 0
        var cached = 0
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
        account = nil
        forUpcoming = false
        history = provider.trackerWatchHistory
    }

    package init(account: ResolvedAccount, upcomingLibraries: [MediaLibrary]? = nil) {
        self.account = account
        provider = account.provider
        accountID = account.account.id
        history = account.provider.trackerWatchHistory
        libraries = upcomingLibraries
        forUpcoming = upcomingLibraries != nil
    }

    private func scope(_ library: MediaLibrary) async -> TrackerFeedIndexHints.Scope? {
        guard let account, let history else { return nil }
        return await MainActor.run {
            let session = account.provider.session
            return .init(account: account.account.id, server: session.server, user: session.userID,
                         homeUser: account.plexHomeUserID, credential: account.credentialRevision, library: library,
                         store: history.libraryIndex.map(ObjectIdentifier.init), index: history.libraryIndex?.revision,
                         authority: history.authorityRevision)
        }
    }

    package func upcomingSeriesKeys() async throws -> Set<MediaIdentity> {
        await captureRevision()
        let keys = history?.feedEvidence.upcomingIDs ?? []
        try await check()
        return keys
    }

    package func upcomingPages(after page: MediaPage, in library: MediaLibrary, limit: Int) async throws -> [Int: Result<MediaPage, Error>] {
        guard page.items.count == limit, page.hasMore, batchWidth > 1 else { return [:] }
        let offsets = Array(stride(from: page.endIndex, to: page.totalCount, by: limit).prefix(batchWidth))
        var pages: [Int: Result<MediaPage, Error>] = [:]
        try await readBatches(offsets) { [provider] offset in
            try await provider.items(in: library.id, kind: .series, page: .init(startIndex: offset, limit: limit))
        } consume: { offset, result in
            pages[offset] = result
            return true
        }
        return pages
    }

    package func upcomingSeries(in library: MediaLibrary) async throws -> [MediaItem]? {
        guard let history, provider is any LibraryItemBatchProviding, let scope = await scope(library) else { return nil }
        try await check()
        scanScopes[library.id] = scope
        let facts = history.feedEvidence
        let keys = facts.upcomingIDs
        guard let ids = await history.feedIndexHints.seriesIDs(keys: keys, scope: scope) else { return nil }
        var items: [MediaItem] = []
        var matches: [String: [MediaIdentity]] = [:]
        do {
            try await exactTitles(.series, ids: ids, in: library) { item in
                let identities = MediaItemIdentity.identities(for: item)
                if !keys.isDisjoint(with: identities) {
                    matches[item.id] = identities
                    items.append(item)
                }
            }
        } catch AppError.invalidResponse, AppError.decoding {
            return nil
        }
        try await check()
        guard items.count == ids.count, matches.count == ids.count, facts.coversAllShows(matches),
              await self.scope(library) == scope else { return nil }
        return items
    }

    package func useUpcomingCatalog(_ matches: [MediaItem], in library: MediaLibrary) async throws {
        try await check()
        verifiedSeries[library.id] = matches.filter { belongs($0, to: library) }.map { $0.taggingLibrary(library.id) }
    }

    package func validateUpcomingAccess() async throws -> Bool {
        try await check()
        return !upcomingAccessDenied
    }

    package func denyUpcomingAccess() {
        upcomingAccessDenied = true
    }

    package func continuingEpisode(for seriesID: String) async throws -> MediaItem? {
        try await check()
        if upcomingAccessDenied { throw AppError.accessRestricted }
        guard let history, let (parent, library) = scheduledChecks[seriesID] else { return nil }
        if let stopped = scheduledFailures.stopped { throw stopped }
        if let rateLimit, rateLimit.until > Date() { throw rateLimit.error }
        do {
            let entry = try await rosterEntry(for: seriesID, parent: parent, in: library, history: history,
                                              progress: history.episodeProgress(for: parent))
            try await check()
            guard let item = entry.item else { return nil }
            let visible = await history.visibleEntries([item])
            try await check()
            return visible.first
        } catch AppError.notFound {
            return nil
        } catch AppError.cancelled {
            throw CancellationError()
        } catch let error as AppError {
            if error.deniesLibraryAccess { denyUpcomingAccess() }
            try scheduledFailures.record(error)
            throw error
        }
    }

    package func rememberUpcomingSeries(_ matches: [String: [MediaIdentity]], in library: MediaLibrary) async throws {
        guard let history, let scope = scanScopes.removeValue(forKey: library.id),
              await self.scope(library) == scope else { return }
        try await check()
        let facts = history.feedEvidence
        guard facts.coversAllShows(matches) else { return }
        await history.feedIndexHints.rememberSeries(Set(matches.keys), keys: facts.upcomingIDs, scope: scope)
    }

    public func items(
        _ shelf: Shelf, inLibraries libraryIDs: [String]? = nil,
        excluding excluded: Set<String> = [], limit: Int = .max,
        onLeadingItems: (@Sendable ([MediaItem]) async -> Void)? = nil
    ) async throws -> [MediaItem] {
        guard let onLeadingItems else {
            return try await rankedItems(shelf, inLibraries: libraryIDs, excluding: excluded, limit: limit, preview: nil)
        }
        return try await rankedItems(shelf, inLibraries: libraryIDs, excluding: excluded, limit: limit) { items, _ in
            if !items.isEmpty { await onLeadingItems(items) }
        }
    }

    package func rankedItems(
        _ shelf: Shelf, inLibraries libraryIDs: [String]? = nil,
        excluding excluded: Set<String>, limit: Int,
        preview: (@Sendable ([MediaItem], Date) async -> Void)?
    ) async throws -> [MediaItem] {
        let start = ContinuousClock.now
        do {
            return try await gate.runUnlessCancelled {
                try await self.load(shelf, inLibraries: libraryIDs, excluding: excluded, limit: limit,
                                    onLeadingItems: preview)
            }
        } catch {
            let current = await history?.revision
            let superseded = revision != nil && current != revision
            LibraryDiagnosticJournal.shared.recordContinuing(
                superseded ? .superseded : .interrupted(reason: .init(error)), account: accountID, refresh: refresh, since: start
            )
            throw error
        }
    }

    public func seriesEntry(for series: MediaItem) async throws -> MediaItem? {
        guard series.kind == .series, !series.id.isEmpty,
              series.sourceAccountID == nil || series.sourceAccountID == accountID else { return nil }
        await captureRevision()
        try await check()
        guard let history else { return nil }
        let facts = history.feedEvidence
        guard facts.hasEpisodeOnly || !facts.parentIDs.isEmpty else { return nil }
        let fresh = try await provider.historyLibraries()
        try await check()
        for library in fresh where library.supportsUpcomingReleases && library.kind != .movie
            && library.synthesizedName != .browseFiles && !library.id.isEmpty
            && (accountID == nil || library.sourceAccountID == nil || library.sourceAccountID == accountID)
            && (series.libraryID == nil || series.libraryID == library.id) {
            var parent: MediaItem?
            try await exactTitles(.series, ids: [series.id], in: library) { parent = $0 }
            if let parent {
                guard facts.hasEpisodeOnly || !facts.parentIDs.isDisjoint(with: MediaItemIdentity.identities(for: parent))
                else { continue }
                let entry = try await rosterEntry(for: parent.id, parent: parent, in: library, history: history)
                try await check()
                return entry.item
            }
        }
        return nil
    }

    private func captureRevision() async {
        guard revision == nil, let history else { return }
        (revision, refresh) = await MainActor.run { (history.revision, history.diagnosticRefresh) }
    }

    private func check() async throws {
        try Task.checkCancellation()
        guard let history, history.enabled, await history.revision == revision,
              provider.trackerWatchHistory === history else { throw CancellationError() }
    }

    private func load(
        _ shelf: Shelf, inLibraries libraryIDs: [String]?, excluding excluded: Set<String>, limit: Int,
        onLeadingItems: (@Sendable ([MediaItem], Date) async -> Void)?
    ) async throws -> [MediaItem] {
        let start = ContinuousClock.now
        await captureRevision()
        try await check()
        guard let history, limit > 0, libraryIDs?.isEmpty != true else { return [] }
        let facts = history.feedEvidence
        LibraryDiagnosticJournal.shared.recordContinuing(.matching(
            provider: provider.kind, revision: revision ?? 0, evidence: facts.count
        ), account: accountID, refresh: refresh)
        guard facts.count > 0 else { return [] }
        if !preparedIndex {
            if let accountID, let revision, let index = await history.libraryIndex {
                preparedStore = ObjectIdentifier(index)
                preparedRevision = index.revision
                indexedIDs = try await history.feedIndexHints.ids(account: accountID, facts: facts,
                                                                  historyRevision: revision, in: index)
                try await check()
            }
            preparedIndex = true
        }
        var collected: [String: LibraryRows] = [:]
        var failures = ReadFailures()
        failures.series.forUpcoming = forUpcoming
        failures.series.trackedGroups = facts.shows.count
        failures.series.episodesWithoutSeriesID = facts.episodesWithoutSeriesID
        if let rateLimit, rateLimit.until > Date() { failures.stopped = rateLimit.error }
        if libraries == nil {
            if let stopped = failures.stopped { throw stopped }
            do {
                let fresh = try await provider.historyLibraries()
                try await check()
                libraries = fresh
            } catch let error as AppError {
                noteRateLimit(error)
                throw error
            }
        }
        var failure: AppError?
        let eligible = (libraries ?? []).filter { library in
            library.supportsUpcomingReleases
            && library.synthesizedName != .browseFiles && !library.id.isEmpty
            && (accountID == nil || library.sourceAccountID == nil || library.sourceAccountID == accountID)
            && !excluded.contains(library.id) && libraryIDs?.contains(library.id) != false
        }
        var remaining: [RemainingShows] = []
        defer {
            LibraryDiagnosticJournal.shared.recordContinuing(.inventory(
                eligible: eligible.count, excluded: excluded.count, indexedLookups: failures.indexedLookups,
                scans: failures.scans, matchedShows: failures.matchedShows, cached: failures.cached
            ), account: accountID, refresh: refresh, since: start)
            if !facts.shows.isEmpty || facts.hasEpisodeOnly {
                LibraryDiagnosticJournal.shared.recordContinuing(.series(counts: failures.series), account: accountID, refresh: refresh)
            }
        }
        func entries() -> [MediaItem] {
            eligible.flatMap { collected[$0.id]?.items.filter(shelf.includes) ?? [] }
        }
        for library in eligible {
            let matches: LibraryRows
            // Preserve pagination once this shelf has usable rows. A partial read that
            // completed only another shelf still needs a retry.
            if let cached = rows[library.id], cached.failure == nil || failures.stopped != nil
                || cached.items.contains(where: shelf.includes) {
                matches = cached
                failures.cached += 1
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
        if let onLeadingItems, failure == nil, let bound = remaining.map(\.latestActivity).max() {
            let visible = await history.visibleEntries(entries().filter { ($0.lastPlayedAt ?? .distantPast) > bound })
            try await check()
            await onLeadingItems(Self.ranked(visible, limit: limit), bound)
            try await check()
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
        if let revision, failure == nil {
            for (scope, checked) in failures.checked {
                if let matches = collected[scope.library.id], matches.failure == nil, await self.scope(scope.library) == scope {
                    let caughtUp = checked.subtracting(matches.items.compactMap(\.seriesID))
                    await history.feedIndexHints.publish(caughtUp, revision: revision, scope: scope)
                }
            }
            try await check()
        }
        let ranked = Self.ranked(visible, limit: limit)
        LibraryDiagnosticJournal.shared.recordContinuing(.matched(
            candidates: result.count, visible: visible.count, returned: ranked.count, failure: failure.map { .init($0) }
        ), account: accountID, refresh: refresh, since: start)
        return ranked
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
        _ library: MediaLibrary, facts: TrackerFeedEvidence, history: TrackerWatchHistory,
        into result: inout [MediaItem], failures: inout ReadFailures, preview: Bool
    ) async throws -> RemainingShows? {
        if library.kind != .series, !facts.movies.isEmpty {
            try await titles(.movie, in: library, failures: &failures) { item in
                let projected = history.project(item)
                if Self.resumes(projected) { result.append(projected) }
            }
            if failures.stopped != nil { return nil }
        }
        guard library.kind != .movie, !facts.parentIDs.isEmpty || facts.hasEpisodeOnly else { return nil }
        let parentIDs = facts.parentIDs
        let hasEpisodeOnly = facts.hasEpisodeOnly
        var parents: [String: MediaItem] = [:]
        if !parentIDs.isEmpty {
            var withoutIDs = 0, unrelated = 0
            try await titles(.series, in: library, failures: &failures) { series in
                let ids = MediaItemIdentity.identities(for: series)
                if ids.isEmpty { withoutIDs += 1 }
                else if parentIDs.isDisjoint(with: ids) { unrelated += 1 }
                else {
                    parents[series.id] = series
                }
            }
            failures.series.titlesWithoutIDs += withoutIDs
            failures.series.unrelatedTitles += unrelated
            if failures.stopped != nil { return nil }
        }
        var candidates = Set(parents.keys)
        if hasEpisodeOnly {
            // Episode-only IDs lack indexed series keys. A bounded scan can find the
            // parent but cannot prove which episode comes next.
            do {
                try await walk(.episode, in: library, coldScan: true) { item in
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
        failures.series.matched += candidates.count
        if !hasEpisodeOnly, let revision, let scope = await scope(library),
           scope.store == preparedStore, scope.index == preparedRevision {
            let checked = await history.feedIndexHints.takeHomeChecks(revision: revision, scope: scope)
            if forUpcoming {
                candidates.subtract(checked)
                failures.series.reusedHomeChecks += parents.count - candidates.count
                for id in checked { parents[id] = nil }
            } else {
                failures.checked[scope] = candidates
            }
        }
        // A pause without a completed episode can still add a show.
        if forUpcoming, !hasEpisodeOnly, verifiedSeries[library.id] != nil {
            for (id, parent) in parents where parent.hasViewingProgress {
                scheduledChecks[id] = (parent, library)
                candidates.remove(id)
            }
            parents = parents.filter { candidates.contains($0.key) }
        }
        failures.matchedShows += candidates.count
        let windows = provider as? any TrackerEpisodeWindowProviding
        let windowWidth = windows?.trackerWindowConcurrency
        let progress = windowWidth != nil && !hasEpisodeOnly
            ? parents.compactMapValues { history.episodeProgress(for: $0) } : [:]
        if candidates.count > 24, provider is any MediaLibraryQueryProviding, progress.isEmpty {
            do {
                var episodes: [String: [MediaItem]] = [:]
                try await walk(.episode, in: library, maxTotal: 2_000) { item in
                    guard let series = item.seriesID, candidates.contains(series) else { return }
                    episodes[series, default: []].append(Self.enriched(item, parent: parents[series], history: history))
                }
                failures.series.missingEpisodes += candidates.count - episodes.count
                for roster in episodes.values {
                    Self.resolveSeries(roster).collect(into: &result, counts: &failures.series)
                }
                return nil
            } catch InventoryLimit.tooLarge {}
            catch AppError.notFound {}
            catch let error as AppError {
                try failures.record(error)
                if failures.stopped != nil { return nil }
                failures.libraryFailure = nil
                LibraryDiagnosticJournal.shared.record(.init(
                    provider: provider.kind, operation: .homeContinueWatching,
                    failures: [.init(section: .continueWatching, error: error)]
                ))
            }
        }
        let rosterWidth = (provider as? any TrackerSeriesRosterProviding)?.trackerRosterConcurrency ?? 1
        let width = max(1, progress.count == candidates.count ? windowWidth ?? rosterWidth : rosterWidth)
        let unranked = candidates.count - progress.count
        let leadingCount = unranked + (preview ? width * 2 : 0)
        let split = (preview || (windowWidth ?? rosterWidth) > width) && progress.count > width * 2
        let ordered = candidates.sorted { lhs, rhs in
            if split {
                let a = progress[lhs]?.latestActivity
                let b = progress[rhs]?.latestActivity
                if let a, let b, a != b { return a > b }
                if (a == nil) != (b == nil) { return a == nil }
            }
            return lhs < rhs
        }
        var rosters = Rosters(library: library, parents: parents, progress: progress, width: width)
        var first = split ? leadingCount : ordered.count
        if split, let bound = progress[ordered[first]]?.latestActivity {
            while first > unranked, progress[ordered[first - 1]]?.latestActivity == bound {
                first -= 1
            }
        }
        try await resolve(ordered[..<first], in: rosters, history: history, into: &result, failures: &failures)
        guard split else { return nil }
        guard let bound = progress[ordered[first]]?.latestActivity else { throw AppError.invalidResponse }
        rosters.width = max(1, windowWidth ?? rosterWidth)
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
        failures.series.reusedWindows += refreshed.count
        var pending = shows.makeIterator()
        try await withThrowingTaskGroup(of: SeriesResolution.self) { group in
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
                        return .missingEpisodes
                    }
                }
            }
            for _ in 0..<min(rosters.width, shows.count) { enqueue() }
            while let outcome = await group.nextResult() {
                try await check()
                if failures.stopped != nil {
                    if case .failure(let error as AppError) = outcome, error.deniesLibraryAccess { throw error }
                    continue
                }
                do {
                    try outcome.get().collect(into: &result, counts: &failures.series)
                } catch let error as AppError {
                    failures.series.failed += 1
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

    private enum SeriesResolution: Sendable {
        case playable(MediaItem), caughtUp, missingEpisodes, noMatchingProgress

        var item: MediaItem? {
            if case .playable(let item) = self { return item }
            return nil
        }

        func collect(into items: inout [MediaItem], counts: inout LibraryDiagnosticJournal.SeriesCounts) {
            switch self {
            case .playable(let item):
                items.append(item)
                if (item.resumePosition ?? 0) > 0 { counts.resumes += 1 }
                else { counts.successors += 1 }
            case .caughtUp: counts.caughtUp += 1
            case .missingEpisodes: counts.missingEpisodes += 1
            case .noMatchingProgress: counts.noMatchingProgress += 1
            }
        }
    }

    private func rosterEntry(
        for id: String, parent: MediaItem?, in library: MediaLibrary, history: TrackerWatchHistory,
        progress: TrackerWatchHistory.EpisodeProgress? = nil, refreshed: [MediaItem]? = nil
    ) async throws -> SeriesResolution {
        if let windows = provider as? any TrackerEpisodeWindowProviding, let parent, let progress {
            do {
                return try await progressEntry(progress, parent: parent, in: library, history: history,
                                               using: windows, refreshed: refreshed)
            } catch AppError.invalidResponse, AppError.notFound, WindowFallback.needsRoster {
                try await check()
            }
        }
        // A later roster page can change the successor. Rank only after reading the
        // complete roster.
        var projected: [MediaItem] = []
        try await roster(for: id, in: library) { item in
            projected.append(Self.enriched(item, parent: parent, history: history))
        }
        return Self.resolveSeries(projected)
    }

    private enum WindowFallback: Error { case needsRoster }

    private func progressEntry(
        _ progress: TrackerWatchHistory.EpisodeProgress, parent: MediaItem, in library: MediaLibrary,
        history: TrackerWatchHistory, using windows: any TrackerEpisodeWindowProviding, refreshed: [MediaItem]?
    ) async throws -> SeriesResolution {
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
                        // A verified finale ends the series. Treating it as
                        // a missing anchor would backtrack to an earlier
                        // episode.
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
        let targets = progress.watches.prefix(2)
        var foundEpisode = false
        var resolved: [EpisodePresenceIndex.SeasonEpisode: [MediaItem]?] = [:]
        for position in progress.pauses {
            let shared = targets.contains(position)
            let items = try await window(at: position, pause: !shared)
            if items?.isEmpty == false { foundEpisode = true }
            if shared { resolved.updateValue(items, forKey: position) }
            if let item = items?.first, item.seasonNumber == position.season, item.episodeNumber == position.episode,
               let resume = project(item), Self.resumes(resume) { return .playable(resume) }
        }
        var anchor: MediaItem?
        var items: [MediaItem] = []
        for position in targets {
            let candidate: [MediaItem]?
            if let existing = resolved[position] { candidate = existing }
            else { candidate = try await window(at: position) }
            guard let page = candidate else { return .caughtUp }
            if !page.isEmpty { foundEpisode = true }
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
            guard progress.watches.count > 2 else { return foundEpisode ? .noMatchingProgress : .missingEpisodes }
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
                return .playable(next)
            }
            try await check()
            let page = try await windows.trackerWindow(seriesID: parent.id, startingAt: cursor.id,
                                                       extended: cursor.id != watched.id)
            try await check()
            guard let anchor = page.first, anchor.id == cursor.id, anchor.seasonNumber == cursor.seasonNumber,
                  anchor.episodeNumber == cursor.episodeNumber else { throw AppError.invalidResponse }
            items = Array(page.dropFirst())
            if items.isEmpty { return .caughtUp }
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
                    episode.providerIDs.mergeSeriesProviderIDs(from: season.providerIDs, promotingBaseIDs: false)
                }
                visit(episode)
            }
        }
    }

    private func titles(
        _ kind: MediaItemKind, in library: MediaLibrary, failures: inout ReadFailures, visit: (MediaItem) -> Void
    ) async throws {
        if kind == .series, let verified = verifiedSeries[library.id] {
            for item in verified { visit(item) }
            return
        }
        do {
            guard let indexed = indexedIDs?[kind], indexed[library.id] != nil || indexed[""] != nil else {
                failures.scans += 1
                return try await walk(kind, in: library, coldScan: true, visit: visit)
            }
            failures.indexedLookups += 1
            let hints = (indexed[library.id] ?? []).union(indexed[""] ?? [])
            if kind == .series { failures.series.indexedTitles += hints.count }
            try await exactTitles(kind, ids: hints, in: library, skipFailedBatch: { error in
                try failures.record(error)
                return failures.stopped == nil
            }) { item in
                if kind == .series { failures.series.verifiedIndexedTitles += 1 }
                visit(item)
            }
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
        // Missing library metadata on a detail card cannot confirm membership. Verify
        // against the scoped listing, not account-wide history.
        if !unresolved.isEmpty {
            try await walk(kind, in: library, until: { unresolved.isEmpty }) { item in
                if unresolved.remove(item.id) != nil { visit(item) }
            }
        }
    }

    private var batchWidth: Int {
        min(4, max(1, (provider as? any TrackerEpisodeWindowProviding)?.trackerWindowConcurrency ?? 1))
    }

    // Consume results in catalog order. Any in-flight denial takes precedence over partial
    // success or rate limiting.
    @discardableResult
    private func readBatches<Input: Sendable, Output: Sendable>(
        _ inputs: [Input], fetch: @escaping @Sendable (Input) async throws -> Output,
        consume: (Input, Result<Output, Error>) throws -> Bool
    ) async throws -> Bool {
        let width = batchWidth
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
        using roster: (any TrackerSeriesRosterProviding)? = nil, coldScan: Bool = false, maxTotal: Int = .max,
        until done: () -> Bool = { false }, visit: (MediaItem) -> Void
    ) async throws {
        var start = 0
        var seen = Set<String>()
        var total: Int?
        var pageCount = 0
        var prefetched: [Int: Result<MediaPage, Error>] = [:]
        let coldTitles = coldScan && kind != .episode
        let pageSize = coldTitles ? provider.historyTitlePageSize : 200
        let budget = coldScan ? 1_000 : Int.max
        repeat {
            try await check()
            let request = PageRequest(startIndex: start, limit: min(pageSize, budget - start))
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
            let exhausted = coldScan && (pageCount == 5 || start == budget)
            if page.hasMore, exhausted {
                LibraryDiagnosticJournal.shared.recordContinuing(.scanLimit(read: start, total: page.totalCount),
                                                                 account: accountID, refresh: refresh)
            }
            if !page.hasMore || done() || exhausted { return }
            if pageCount == 1, coldTitles, page.items.count == request.limit,
               let catalog = provider as? any MediaLibraryQueryProviding,
               (provider as? any TrackerEpisodeWindowProviding)?.trackerWindowConcurrency != nil {
                let offsets = Array(stride(from: start, to: min(page.totalCount, budget), by: request.limit))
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
        resolveSeries(projectedRoster).item
    }

    private static func resolveSeries(_ projectedRoster: [MediaItem]) -> SeriesResolution {
        if let resume = projectedRoster.filter(resumes).sorted(by: recentFirst).first { return .playable(resume) }
        let order = EpisodeSequence.sorted(projectedRoster.filter {
            ($0.seasonNumber ?? -1) >= 0 && ($0.episodeNumber ?? 0) > 0
        })
        // Without play dates, advance from the furthest watched ordinal. Never wrap a
        // completed show to the start or another version.
        guard let watched = order.filter(\.isPlayed).max(by: {
            ($0.lastPlayedAt ?? .distantPast, $0.seasonNumber!, $0.episodeNumber!)
                < ($1.lastPlayedAt ?? .distantPast, $1.seasonNumber!, $1.episodeNumber!)
        }) else { return order.isEmpty ? .missingEpisodes : .noMatchingProgress }
        guard var next = order.first(where: {
            !$0.isPlayed && ($0.seasonNumber!, $0.episodeNumber!)
                > (watched.seasonNumber!, watched.episodeNumberEnd ?? watched.episodeNumber!)
        }) else { return .caughtUp }
        next.lastPlayedAt = watched.lastPlayedAt
        return .playable(next)
    }
}

public extension MediaProvider {
    /// Tracker mode must not fall back to server history, even when signed out or unable to
    /// verify the catalog.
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

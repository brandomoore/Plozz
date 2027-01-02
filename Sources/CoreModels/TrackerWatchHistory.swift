import Foundation
import Observation

/// Off-main provider mapping must read one immutable snapshot for one profile, never consult a
/// different viewer mid-read.
@Observable
public final class TrackerWatchHistory: @unchecked Sendable {
    package final class WatchPrefix: Sendable {
        package let count: Int
        package init(count: Int) { self.count = count }
    }

    package enum Read: Sendable {
        case complete(TrackerHistorySnapshot)
        case partialTrakt(connectionID: String, observations: [TrackerHistoryObservation], watches: WatchPrefix? = nil)

        package var snapshot: TrackerHistorySnapshot? {
            if case .complete(let snapshot) = self { return snapshot }
            return nil
        }

        package var trackerID: String { snapshot?.trackerID ?? "trakt" }
        package var connectionID: String {
            switch self {
            case .complete(let snapshot): snapshot.connectionID
            case .partialTrakt(let connectionID, _, _): connectionID
            }
        }
        package var observations: [TrackerHistoryObservation] {
            switch self {
            case .complete(let snapshot): snapshot.observations
            case .partialTrakt(_, let observations, _): observations
            }
        }

        var watches: WatchPrefix? {
            if case .partialTrakt(_, _, let watches) = self { return watches }
            return nil
        }

        package func hasSameContent(as previous: Read) -> Bool {
            guard (snapshot == nil) == (previous.snapshot == nil) else { return false }
            if let watches, watches === previous.watches {
                return observations.dropFirst(watches.count).elementsEqual(previous.observations.dropFirst(watches.count))
            }
            return observations == previous.observations
        }
    }

    package struct SeriesSelection: Sendable {
        package static let notification = Notification.Name("PlozzTrackerSeriesSelected")
        package let history: TrackerWatchHistory
        package let source: MediaItemSourceIdentity
        package let episodes: [MediaItem]

        @MainActor package func post() {
            NotificationCenter.default.post(name: Self.notification, object: self)
        }

        package init(history: TrackerWatchHistory, source: MediaItemSourceIdentity, episodes: [MediaItem]) {
            self.history = history
            self.source = source
            self.episodes = episodes
        }
    }

    private let lock = NSLock()
    private let sessionID = UUID()
    @ObservationIgnored private var index: Index?
    @ObservationIgnored @MainActor public weak var libraryIndex: IdentityIndexSnapshotStore?
    @ObservationIgnored let feedIndexHints = TrackerFeedIndexHints()
    @ObservationIgnored @MainActor package var diagnosticRefresh: UUID?
    @MainActor public private(set) var revision: UInt64 = 0
    @MainActor package private(set) var authorityRevision: UInt64 = 0
    @MainActor public private(set) var refreshGeneration: UInt64 = 0
    @MainActor package var pendingTraktWrite = false
    @MainActor package var retryIncomplete = false
    @MainActor public var refreshFailed = false
    @MainActor package var accessDenied = false
    @MainActor package var preparingSnapshot = false
    @MainActor package var upcomingPreview: UpcomingPreview? {
        didSet { oldValue?.finish() }
    }
    @MainActor package var upcomingReadScope: String? {
        if let upcomingPreview { return upcomingPreview.id.uuidString }
        guard let scope = exportScope else { return nil }
        if accessDenied { return "denied:\(scope)" }
        return preparingSnapshot ? "preparing:\(scope)" : scope
    }

    @MainActor package final class UpcomingPreview {
        package struct Page: Sendable {
            package let shows: [[MediaIdentity]]
            package let verifiedWatches: @Sendable ([MediaIdentity]) async throws -> [TrackerHistoryObservation]

            package init(shows: [[MediaIdentity]],
                         verifiedWatches: @escaping @Sendable ([MediaIdentity]) async throws -> [TrackerHistoryObservation]) {
                self.shows = shows
                self.verifiedWatches = verifiedWatches
            }
        }

        package let id = UUID()
        private var page: Page?
        private var readers: [AsyncStream<Page>.Continuation] = []
        private var finished = false

        package init() {}

        package func firstPage() async -> Page? {
            if finished || Task.isCancelled { return nil }
            if let page { return page }
            let (stream, reader) = AsyncStream<Page>.makeStream()
            readers.append(reader)
            return await stream.first { _ in true }
        }

        package func publish(_ value: Page) {
            guard !finished, page == nil else { return }
            page = value
            for reader in readers { reader.yield(value); reader.finish() }
            readers.removeAll()
        }

        fileprivate func finish() {
            finished = true
            page = nil
            for reader in readers { reader.finish() }
            readers.removeAll()
        }
    }
    @MainActor private var recentPreviewAfter: Date?
    @MainActor package var isRecentPreview: Bool { recentPreviewAfter != nil }
    @MainActor private var dismissalKey: String?
    @MainActor private var dismissed: [String: Date] = [:]
    @MainActor private var removePause: ((TrackerHistoryObservation?) async throws -> Void)?
    package typealias Watches = [String: [TrackerHistoryObservation]]
    package struct WatchSelection: Sendable {
        package let item: MediaItem
        package let watches: Watches
    }
    package typealias Unwatch = @MainActor () async throws -> Void
    package typealias ValidateSource = @MainActor @Sendable () throws -> Void
    @MainActor package var prepareUnwatch: (([WatchSelection], @escaping ValidateSource) -> Unwatch?)?
    @MainActor private var removingWatches = false

    @MainActor package func unwatchAction(
        for item: MediaItem, seasonEpisodes: [MediaItem] = [], validate: @escaping ValidateSource = {}
    ) -> Unwatch? {
        _ = revision
        guard !preparingSnapshot, !refreshFailed, !removingWatches, let prepareUnwatch,
              let index = lock.withLock({ index }) else { return nil }
        let items: [MediaItem]
        if item.kind == .season {
            guard !item.id.isEmpty, let series = item.seriesID, !series.isEmpty,
                  let account = item.sourceAccountID, !account.isEmpty,
                  seasonEpisodes.allSatisfy({ episode in
                      episode.kind == .episode && episode.seriesID == series && episode.seasonID == item.id
                          && episode.sourceAccountID == account && !episode.id.isEmpty
                          && (item.seasonNumber == nil || episode.seasonNumber == item.seasonNumber)
                          && (item.libraryID == nil || episode.libraryID == nil || item.libraryID == episode.libraryID)
                  }) else { return nil }
            items = seasonEpisodes
        } else {
            guard item.isPlayed, item.kind == .movie || item.kind == .episode else { return nil }
            items = [item]
        }
        var selection: [WatchSelection] = []
        for candidate in items {
            guard !candidate.isExtra, !candidate.isTrailer, !candidate.isYouTubeTrailer, !candidate.isPersonalVideo,
                  !candidate.isMetadataOnlyEpisode, !candidate.isUpcomingUnaired, candidate.locallyValidatedPlayableSource,
                  !candidate.opensExternalSource, TrackerHistoryObservation.hasUnambiguousEpisodeIDs(candidate) else { return nil }
            guard let watches = index.removableWatches(for: candidate) else { return nil }
            selection.append(.init(item: candidate, watches: watches))
        }
        guard selection.contains(where: { !$0.watches.isEmpty }),
              let remove = prepareUnwatch(selection, validate) else { return nil }
        let version = revision
        return { [weak self] in
            guard let self, self.revision == version, !self.removingWatches else { throw TrackerHistoryError.stalePreview }
            self.removingWatches = true
            var changed: Set<String> = []
            defer {
                self.removingWatches = false
                // Services cannot commit atomically. Refresh after partial or
                // uncertain writes rather than replaying a deletion.
                self.requestRefresh(afterWriting: changed)
            }
            try await remove()
            changed = Set(selection.flatMap { $0.watches.keys })
        }
    }

    @MainActor package func configureDismissal(
        key: String?, remove: @escaping (TrackerHistoryObservation?) async throws -> Void
    ) {
        removePause = remove
        guard key != dismissalKey else { return }
        let replacingConnection = dismissalKey != nil
        dismissalKey = key
        let restored = key.flatMap { UserDefaults.standard.dictionary(forKey: $0) as? [String: Date] } ?? [:]
        guard replacingConnection || restored != dismissed else { return }
        dismissed = restored
        if replacingConnection { authorityRevision &+= 1 }
        revision &+= 1
    }

    private static func dismissalID(_ item: MediaItem) -> String? {
        let ids = item.kind == .episode ? MediaItemIdentity.seriesIdentities(for: item)
            : MediaItemIdentity.identities(for: item)
        let keys = ids.compactMap { id -> String? in
            guard case let .external(source, value) = id else { return nil }
            return "\(item.kind.rawValue):\(source):\(value)"
        }
        return keys.sorted().first
    }

    @MainActor package func canDismiss(_ item: MediaItem) -> Bool {
        guard !isRecentPreview, dismissalKey != nil, item.kind == .movie || item.kind == .episode,
              Self.dismissalID(item) != nil, let current = lock.withLock({ index }) else { return false }
        guard current.partialTrakt else { return true }
        do { return try current.traktPause(for: item) == nil }
        catch { return false }
    }

    @MainActor package func dismiss(_ item: MediaItem) async throws {
        guard canDismiss(item), let key = dismissalKey, let id = Self.dismissalID(item), let removePause,
              let current = lock.withLock({ index }) else { throw TrackerHistoryError.scopeChanged }
        let pause = try current.traktPause(for: item)
        let date = max(Date(), item.lastPlayedAt ?? .distantPast)
        try await removePause(pause)
        guard enabled, dismissalKey == key else { throw TrackerHistoryError.scopeChanged }
        dismissed[id] = date
        UserDefaults.standard.set(dismissed, forKey: key)
        revision &+= 1
        if pause != nil { requestRefresh(afterWriting: ["trakt"]) }
    }

    @MainActor package func visibleEntries(_ items: [MediaItem]) -> [MediaItem] {
        guard !dismissed.isEmpty || isRecentPreview else { return items }
        return items.filter { item in
            if let recentPreviewAfter, (item.lastPlayedAt ?? .distantPast) <= recentPreviewAfter { return false }
            if dismissed.isEmpty { return true }
            guard let id = Self.dismissalID(item), let date = dismissed[id] else { return true }
            return (item.lastPlayedAt ?? .distantPast) > date
        }
    }

    public init(enabled: Bool = false) { index = enabled ? Index([]) : nil }

    public var enabled: Bool { lock.withLock { index != nil } }
    public var observations: [TrackerHistoryObservation] { lock.withLock { index?.observations ?? [] } }
    var feedEvidence: TrackerFeedEvidence { lock.withLock { index?.feedEvidence ?? .init() } }

    struct EpisodeProgress {
        typealias Position = EpisodePresenceIndex.SeasonEpisode
        let pauses: [Position]
        let watches: [Position]
        var watched: Position? { watches.first }
        let latestActivity: Date
        let hasRanges: Bool
    }

    func episodeProgress(for series: MediaItem) -> EpisodeProgress? {
        lock.withLock { index }?.episodeProgress(for: series)
    }

    /// Withhold external display data until fresh tracker evidence rules out cards from the
    /// previous connection.
    @MainActor public var exportScope: String? {
        let version = revision
        return enabled ? "\(sessionID.uuidString):\(version)" : nil
    }

    @MainActor package var viewerScope: String? {
        let authority = authorityRevision
        return enabled ? "\(sessionID.uuidString):\(authority)" : nil
    }

    @MainActor package var upcomingCacheScope: String? {
        guard enabled, let dismissalKey else { return exportScope }
        return "admission:\(dismissalKey)"
    }

    @MainActor public func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        lock.withLock { index = enabled ? Index([]) : nil }
        diagnosticRefresh = nil
        upcomingPreview = nil
        preparingSnapshot = false
        recentPreviewAfter = nil
        refreshFailed = false
        accessDenied = false
        pendingTraktWrite = false
        retryIncomplete = false
        refreshGeneration &+= 1
        authorityRevision &+= 1
        revision &+= 1
    }

    @MainActor public func requestRefresh(afterWriting trackers: Set<String> = [], retryIncomplete: Bool = false) {
        guard enabled else { return }
        if trackers.contains("trakt") { pendingTraktWrite = true }
        if retryIncomplete { self.retryIncomplete = true }
        refreshGeneration &+= 1
    }

    @MainActor public func replace(snapshots: [TrackerHistorySnapshot]) {
        diagnosticRefresh = nil
        install(Index(snapshots), replacingAuthority: true)
    }

    @MainActor package func install(_ replacement: Index, replacingAuthority: Bool = false, recentPreviewAfter: Date? = nil) {
        guard enabled else { return }
        let previous = lock.withLock { index }
        guard self.recentPreviewAfter != recentPreviewAfter || previous?.numberedEpisodeRecords != replacement.numberedEpisodeRecords
                || previous?.partialTrakt != replacement.partialTrakt
                || previous?.traktRecords != replacement.traktRecords
                || previous?.trackerRanges != replacement.trackerRanges
                || previous?.hasSameDisplay(as: replacement) != true
                || previous?.observations.count != replacement.observations.count
                || previous?.animeRanges != replacement.animeRanges else { return }
        lock.withLock { index = replacement }
        self.recentPreviewAfter = recentPreviewAfter
        if replacingAuthority { authorityRevision &+= 1 }
        revision &+= 1
    }

    public func project(_ item: MediaItem) -> MediaItem {
        guard let index = lock.withLock({ index }) else { return item }
        return index.project(item)
    }

    package func updatingResumes(in cards: [MediaItem], policy: ContinueWatchingPolicy) -> [MediaItem] {
        guard let index = lock.withLock({ index }) else { return cards }
        var updated = cards
        for i in cards.indices {
            let card = cards[i]
            if card.kind == .episode {
                guard let season = card.seasonNumber, let episode = card.episodeNumber,
                      index.feedEvidence.pausedEpisodes.contains(.init(season: season, episode: episode)) else { continue }
            }
            let projected = index.project(card)
            guard let date = projected.lastPlayedAt, date >= (card.lastPlayedAt ?? .distantPast),
                  (projected.resumePosition ?? 0) > 0, policy.keeps(projected) else { continue }
            updated[i] = projected
        }
        return updated
    }

    package struct AnimeAlias: Sendable {
        package let relative: TrackerHistoryObservation
        package let absolute: TrackerHistoryObservation?

        package init(relative: TrackerHistoryObservation, absolute: TrackerHistoryObservation?) {
            self.relative = relative
            self.absolute = absolute
        }
    }

    package struct AnimeRange: Equatable, Sendable {
        let trackerID: String
        let tmdb: String
        let season: Int
        let episodes: ClosedRange<Int>
        let airedEpisodes: ClosedRange<Int>?
        let hint: TrackerHistoryObservation

        package init(trackerID: String, tmdb: String, season: Int, episodes: ClosedRange<Int>,
                     airedEpisodes: ClosedRange<Int>? = nil, hint: TrackerHistoryObservation) {
            self.trackerID = trackerID
            self.tmdb = tmdb
            self.season = season
            self.episodes = episodes
            self.airedEpisodes = airedEpisodes
            self.hint = hint
        }
    }

    package struct Index: Sendable {
        private(set) var observations: [TrackerHistoryObservation]
        private(set) var displayRecords: [TrackerHistoryObservation]
        let feedEvidence: TrackerFeedEvidence
        private let byIdentity: [MediaIdentity: [Int]]
        private let episodeParents: [[MediaIdentity]]
        private let seriesCounts: [MediaIdentity: [Int]]
        private let mappedOriginals: IndexSet
        let numberedEpisodeRecords: IndexSet
        let traktRecords: IndexSet
        let partialTrakt: Bool
        private let watches: WatchPrefix?
        let trackerRanges: [String: Range<Int>]
        let animeRanges: [String: [AnimeRange]]

        package init(_ snapshots: [TrackerHistorySnapshot], animeAliases: [AnimeAlias] = [],
                     animeRanges: [AnimeRange] = []) {
            self.init(reads: snapshots.map(Read.complete), animeAliases: animeAliases, animeRanges: animeRanges)
        }

        package init(reads: [Read], animeAliases: [AnimeAlias] = [], animeRanges: [AnimeRange] = [],
                     reusing history: TrackerWatchHistory? = nil) {
            if reads.count == 1, let read = reads.first, read.trackerID == "trakt",
               animeAliases.isEmpty, animeRanges.isEmpty, let history,
               let prior = history.lock.withLock({ history.index }), prior.canReuseForTraktPauses(read) {
                self = prior
                observations = read.observations
                displayRecords = observations
                return
            }
            partialTrakt = reads.contains { $0.snapshot == nil }
            watches = reads.count == 1 && animeAliases.isEmpty && animeRanges.isEmpty ? reads.first?.watches : nil
            var records: [TrackerHistoryObservation] = []
            var numbered = IndexSet()
            var trakt = IndexSet()
            var mapped = IndexSet()
            var ranges: [String: Range<Int>] = [:]
            var remappedIDs = Dictionary(grouping: animeRanges, by: \.trackerID).mapValues { Set($0.map(\.hint.recordID)) }
            if !animeAliases.isEmpty { remappedIDs["simkl"] = Set(animeAliases.map(\.relative.recordID)) }
            for snapshot in reads.sorted(by: { $0.trackerID < $1.trackerID }) {
                let start = records.count
                records.append(contentsOf: snapshot.observations)
                if start < records.count { ranges[snapshot.trackerID] = start..<records.count }
                if snapshot.trackerID == "trakt" {
                    trakt.insert(integersIn: start..<records.count)
                    numbered.insert(integersIn: start..<records.count)
                } else if snapshot.trackerID == "simkl" {
                    for i in start..<records.count {
                        if case .watched = records[i].fact { numbered.insert(i) }
                    }
                }
                if let ids = remappedIDs[snapshot.trackerID] {
                    for i in start..<records.count where ids.contains(records[i].recordID) {
                        mapped.insert(i)
                    }
                }
            }
            mappedOriginals = mapped
            observations = records
            let absoluteStart = records.count + animeAliases.count
            if !animeAliases.isEmpty {
                records.append(contentsOf: animeAliases.map(\.relative))
                records.append(contentsOf: animeAliases.compactMap(\.absolute))
                for i in observations.count..<records.count {
                    if case .watched = records[i].fact { numbered.insert(i) }
                }
            }
            self.animeRanges = Dictionary(grouping: animeRanges, by: \.tmdb)
            // Parent IDs help find a series, but completing one anime cour does not
            // complete the entire TMDb series.
            displayRecords = animeRanges.isEmpty ? records : records + animeRanges.map(\.hint)
            numberedEpisodeRecords = numbered
            traktRecords = trakt
            trackerRanges = ranges
            var lookup: [MediaIdentity: [Int]] = [:]
            var counts: [MediaIdentity: [Int]] = [:]
            var evidence = TrackerFeedEvidence()
            var episodeParents: [[MediaIdentity]] = []
            episodeParents.reserveCapacity(displayRecords.count)
            for (i, record) in records.enumerated() {
                if record.kind == .series, case .animeList = record.fact {
                    for id in record.identities { counts[id, default: []].append(i) }
                }
                let series = evidence.add(record)
                episodeParents.append(series)
                let parents = i < absoluteStart ? series : []
                for id in Set((record.verifiedEpisodeIdentities ?? record.identities) + parents) {
                    lookup[id, default: []].append(i)
                }
            }
            for range in animeRanges { episodeParents.append(evidence.add(range.hint)) }
            self.episodeParents = episodeParents
            feedEvidence = evidence
            byIdentity = lookup
            seriesCounts = counts
        }

        fileprivate func hasSameDisplay(as other: Index) -> Bool {
            if let watches, watches === other.watches {
                return displayRecords.dropFirst(watches.count).elementsEqual(other.displayRecords.dropFirst(watches.count))
            }
            return displayRecords == other.displayRecords
        }

        private func canReuseForTraktPauses(_ read: Read) -> Bool {
            let rows = read.observations
            guard partialTrakt == (read.snapshot == nil), rows.count == observations.count,
                  trackerRanges["trakt"] == rows.indices, animeRanges.isEmpty else { return false }
            // Progress and timestamps don't participate in the lookup or feed membership.
            let start = watches === read.watches ? watches?.count ?? 0 : 0
            for i in start..<rows.count where observations[i] != rows[i] {
                let old = observations[i], new = rows[i]
                guard case .pausedPercentage = old.fact, case .pausedPercentage = new.fact,
                      old.kind == new.kind, old.season == new.season, old.episode == new.episode,
                      old.identities == new.identities,
                      old.verifiedEpisodeIdentities == new.verifiedEpisodeIdentities else { return false }
            }
            return true
        }

        func episodeProgress(for series: MediaItem) -> EpisodeProgress? {
            let ids = MediaItemIdentity.identities(for: series)
            let indices = Set(ids.flatMap { byIdentity[$0] ?? [] }).filter { displayRecords[$0].kind != .movie }
            guard series.episodeOrdering == nil || series.episodeOrdering == .aired || series.episodeOrdering == .tmdb,
                  TrackerHistoryObservation.hasUnambiguousEpisodeIDs(series) else { return nil }
            typealias Position = EpisodeProgress.Position
            var pauses: [Position: Date] = [:]
            var watches: [Position: Date] = [:]
            var hasRanges = false
            let tmdb = series.providerIDs.providerID(.tmdb)
            if let tmdb, let ranges = animeRanges[tmdb] {
                guard series.episodeOrdering != .aired else { return nil }
                for range in ranges where !MediaItemIdentity.externalIdentitiesConflict(ids, range.hint.identities) {
                    watches[Position(season: range.season, episode: range.episodes.upperBound)] = .distantPast
                    hasRanges = true
                }
            }
            var matches = SeriesMatches(ids: ids)
            for i in indices {
                // Simkl aliases can number the same play differently. Only the full
                // roster establishes which order applies.
                guard i < observations.count else { return nil }
                let record = observations[i]
                if case .animeList(let list) = record.fact, record.kind == .series {
                    if tmdb != nil, mappedOriginals.contains(i) { continue }
                    guard series.episodeOrdering != .tmdb, let count = list.episodesWatched, count > 0,
                          !MediaItemIdentity.externalIdentitiesConflict(ids, record.identities) else { continue }
                    let key = Position(season: 1, episode: count)
                    watches[key] = max(watches[key] ?? .distantPast, list.updatedAt ?? .distantPast)
                    hasRanges = true
                    continue
                }
                guard record.kind == .episode, let season = record.season, let episode = record.episode,
                      matches.accepts(episodeParents[i]) else { continue }
                guard !mappedOriginals.contains(i), !record.recordID.hasPrefix("anime/") else { return nil }
                let key = Position(season: season, episode: episode)
                switch record.fact {
                case .watched(let date):
                    watches[key] = max(watches[key] ?? .distantPast, date ?? .distantPast)
                case .resumePercentage(let percent, _) where percent == 0:
                    continue
                case .pausedPercentage(_, let date), .resumePercentage(_, let date), .resume(_, _, let date):
                    pauses[key] = max(pauses[key] ?? .distantPast, date ?? .distantPast)
                default: break
                }
            }
            func earlier(_ lhs: (Position, Date), _ rhs: (Position, Date)) -> Bool {
                (lhs.1, lhs.0.season, lhs.0.episode) < (rhs.1, rhs.0.season, rhs.0.episode)
            }
            // Positions are hints. Project the actual episode before deciding whether a
            // competing watch supersedes its pause.
            guard !pauses.isEmpty || !watches.isEmpty else { return nil }
            return EpisodeProgress(pauses: pauses.sorted(by: earlier).reversed().map(\.key),
                                   watches: watches.sorted(by: earlier).reversed().map(\.key),
                                   latestActivity: max(pauses.values.max() ?? .distantPast, watches.values.max() ?? .distantPast),
                                   hasRanges: hasRanges)
        }

        func traktPause(for item: MediaItem) throws -> TrackerHistoryObservation? {
            guard let fraction = item.playedPercentage, fraction > 0, fraction < 1 else { return nil }
            let ids = MediaItemIdentity.identities(for: item)
            let matches = Set(ids.flatMap { byIdentity[$0] ?? [] }).compactMap { i -> TrackerHistoryObservation? in
                guard traktRecords.contains(i) else { return nil }
                let record = observations[i]
                guard case let .pausedPercentage(percent, date) = record.fact, date == item.lastPlayedAt,
                      percent / 100 == fraction,
                      record.matches(item) || Self.matchesNumberedEpisode(record, item: item, ids: ids)
                else { return nil }
                return record
            }
            guard matches.count <= 1 else { throw TrackerHistoryError.invalidSelection }
            return matches.first
        }

        // A checkmark can come from a synthetic range, alias or display-only match. None
        // authorizes deleting a play.
        package func removableWatches(for item: MediaItem) -> Watches? {
            var matches = IndexSet()
            var unsupported = false
            let projected = project(item) { index in
                guard let index, index < observations.count, observations[index].matches(item) else {
                    unsupported = true
                    return
                }
                matches.insert(index)
            }
            guard !unsupported else { return nil }
            guard projected.isPlayed else { return [:] }
            guard !matches.isEmpty else { return nil }
            var result: Watches = [:]
            for index in matches {
                guard let tracker = trackerRanges.first(where: { $0.value.contains(index) })?.key else { return nil }
                result[tracker, default: []].append(observations[index])
            }
            return result
        }

        private struct SeriesMatches {
            let ids: [MediaIdentity]
            var results: [[MediaIdentity]: Bool] = [:]

            mutating func accepts(_ parents: [MediaIdentity]) -> Bool {
                if let result = results[parents] { return result }
                let result = !Set(ids).isDisjoint(with: parents)
                    && !MediaItemIdentity.externalIdentitiesConflict(ids, parents)
                results[parents] = result
                return result
            }
        }

        func project(_ original: MediaItem, onWatch: ((Int?) -> Void)? = nil) -> MediaItem {
            var item = original
            item.isServerWatchHistoryMember = false
            item.usesPlaybackOriginForHistory = false
            item.isPlayed = false
            item.hasBeenPlayed = false
            item.resumePosition = nil
            item.playedPercentage = nil
            item.lastPlayedAt = nil
            item.unwatchedEpisodeCount = nil

            let ids = MediaItemIdentity.identities(for: item)
            let parentIDs = MediaItemIdentity.seriesIdentities(for: item)
            let candidates = Set(ids.flatMap { byIdentity[$0] ?? [] })
            var completed: Date?
            var resume: (fraction: Double, at: Date)?
            var watchedEpisodes: [Int: IndexSet] = [:]
            var count = 0
            let parents = item.kind == .series ? ids : parentIDs
            let usesTVDBOrder = item.episodeOrdering == .aired || item.episodeOrdering == .tvdbDefault
            let parentTMDB: String? = {
                guard !animeRanges.isEmpty || !mappedOriginals.isEmpty,
                      item.episodeOrdering == nil || item.episodeOrdering == .tmdb || usesTVDBOrder else { return nil }
                for case let .external("tmdb", value) in parents { return value }
                return nil
            }()
            let tmdb = usesTVDBOrder ? nil : parentTMDB
            if let parentTMDB, !item.isPersonalVideo, item.kind == .episode || item.kind == .series,
               let ranges = animeRanges[parentTMDB], TrackerHistoryObservation.hasUnambiguousEpisodeIDs(item) {
                for range in ranges {
                    // Aired order can appear only on detail. Carry across only
                    // the range independently confirmed by TVDB.
                    let episodes: ClosedRange<Int>
                    if usesTVDBOrder {
                        guard let aired = range.airedEpisodes,
                              let tvdb = item.providerIDs.providerID(item.kind == .series ? .tvdb : .seriesTvdb),
                              range.hint.identities.contains(.external(source: "tvdb", value: tvdb)) else { continue }
                        episodes = aired
                    } else {
                        episodes = range.episodes
                    }
                    if item.kind == .episode {
                        guard !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer,
                              item.seasonNumber == range.season, let number = item.episodeNumber,
                              item.episodeNumberEnd == nil || item.episodeNumberEnd == number,
                              episodes.contains(number) else { continue }
                    }
                    guard !MediaItemIdentity.externalIdentitiesConflict(parents, range.hint.identities) else { continue }
                    if item.kind == .series {
                        watchedEpisodes[range.season, default: []].insert(integersIn: episodes)
                    } else {
                        onWatch?(nil)
                        completed = .distantPast
                        break
                    }
                }
            }
            if case let .episode(number) = AnimeListPlay(item) {
                for id in parentIDs {
                    for i in seriesCounts[id] ?? [] {
                        if tmdb != nil, mappedOriginals.contains(i) { continue }
                        let record = observations[i]
                        guard case let .animeList(progress) = record.fact,
                              let watched = progress.episodesWatched, number <= watched,
                              !MediaItemIdentity.externalIdentitiesConflict(parentIDs, record.identities) else { continue }
                        onWatch?(nil)
                        completed = max(completed ?? .distantPast, progress.updatedAt ?? .distantPast)
                    }
                }
            }
            var matches = SeriesMatches(ids: ids)
            for i in candidates {
                let record = displayRecords[i]
                if mappedOriginals.contains(i), tmdb != nil {
                    guard item.kind == .episode, record.matches(item) else { continue }
                }
                if i >= observations.count {
                    // A TMDb season map cannot establish another provider's
                    // episode order.
                    guard item.episodeOrdering == nil || item.episodeOrdering == .tmdb,
                          let tmdb = item.providerIDs.providerID(item.kind == .series ? .tmdb : .seriesTmdb),
                          episodeParents[i].contains(.external(source: "tmdb", value: tmdb)) else { continue }
                }
                if item.kind == .series, record.kind == .episode {
                    guard case let .watched(date) = record.fact, matches.accepts(episodeParents[i]), let s = record.season,
                          let e = record.episode else { continue }
                    if e < Int.max { watchedEpisodes[s, default: []].insert(e) }
                    if let date { item.lastPlayedAt = max(item.lastPlayedAt ?? .distantPast, date) }
                    continue
                }
                guard record.matches(item) || Self.matchesTitledPause(record, item: item, parentIDs: parentIDs)
                        || (numberedEpisodeRecords.contains(i) && Self.matchesNumberedEpisode(record, item: item, ids: ids)) else {
                    // Trackers can identify one episode in different
                    // namespaces. Do not reset only the matching half of its
                    // history.
                    if let onWatch, item.kind == .episode, record.kind == .episode, case .watched = record.fact,
                       record.season == item.seasonNumber, record.episode == item.episodeNumber,
                       !Set(parentIDs).isDisjoint(with: record.seriesIdentities),
                       !MediaItemIdentity.externalIdentitiesConflict(parentIDs, record.seriesIdentities) {
                        onWatch(nil)
                    }
                    continue
                }
                switch record.fact {
                case .watched(let date):
                    onWatch?(i)
                    completed = max(completed ?? .distantPast, date ?? .distantPast)
                case .animeList(let progress):
                    if progress.status == .completed {
                        onWatch?(nil)
                        completed = max(completed ?? .distantPast, progress.updatedAt ?? .distantPast)
                    }
                    count = max(count, progress.episodesWatched ?? 0)
                case .episodeCount(let watched, _):
                    count = max(count, watched)
                case .resume(let seconds, let runtime, let date):
                    if let duration = item.runtime, abs(duration - runtime) <= 1, seconds < duration {
                        Self.consider(seconds / duration, at: date, for: &resume)
                    }
                case .pausedPercentage(let percent, let date), .resumePercentage(let percent, let date):
                    if percent > 0, percent < 100 { Self.consider(percent / 100, at: date, for: &resume) }
                case .explicitlyClearedResume, .explicitlyUnwatched, .listState:
                    break
                }
            }

            let regularCount = watchedEpisodes.reduce(0) { $0 + ($1.key > 0 ? $1.value.count : 0) }
            count = max(count, regularCount)
            item.hasBeenPlayed = completed != nil || count > 0 || !watchedEpisodes.isEmpty
            item.isPlayed = completed != nil
            if let completed, completed != .distantPast {
                item.lastPlayedAt = max(item.lastPlayedAt ?? .distantPast, completed)
            }
            if let resume, completed == nil || resume.at > (completed ?? .distantPast) {
                item.isPlayed = false
                item.playedPercentage = resume.fraction
                if let duration = item.runtime, duration.isFinite, duration > 0 {
                    item.resumePosition = resume.fraction * duration
                }
                if resume.at != .distantPast { item.lastPlayedAt = resume.at }
            }
            if item.kind == .series {
                if item.isPlayed { item.playedPercentage = 1 }
                else if count > 0, let total = item.catalogEpisodeCount, total > count {
                    item.playedPercentage = Double(count) / Double(total)
                }
                // A catalog total does not prove which episodes this library has.
                // Only explicit completion establishes zero unwatched episodes.
                item.unwatchedEpisodeCount = item.isPlayed ? 0 : nil
            }
            if item.kind == .series, item.hasBeenPlayed, item.librarySortValues == nil {
                item.librarySortValues = LibrarySortValues()
            }
            item.librarySortValues?.watched = item.isPlayed
            item.librarySortValues?.playCount = item.hasBeenPlayed ? 1 : 0
            item.librarySortValues?.episodeWatchRollup = item.kind == .series && count > 0
            for i in item.sources.indices {
                item.sources[i].isPlayed = item.isPlayed
                item.sources[i].hasBeenPlayed = item.hasBeenPlayed
                item.sources[i].resumePosition = item.resumePosition
                item.sources[i].playedPercentage = item.playedPercentage
                item.sources[i].lastPlayedAt = item.lastPlayedAt
                item.sources[i].unwatchedEpisodeCount = item.unwatchedEpisodeCount
            }
            return item
        }

        // Trakt pauses and numbered watches are display evidence only. A Simkl pause still
        // needs a matching title or exact episode identity.
        private static func matchesNumberedEpisode(
            _ record: TrackerHistoryObservation, item: MediaItem, ids: [MediaIdentity]
        ) -> Bool {
            switch record.fact {
            case .watched: break
            case .pausedPercentage:
                guard record.verifiedEpisodeIdentities == nil, record.requiresExactEpisodeIdentity else { return false }
            default: return false
            }
            guard record.kind == .episode, item.kind == .episode,
                  record.season == item.seasonNumber, record.episode == item.episodeNumber,
                  item.episodeNumberEnd == nil || item.episodeNumberEnd == item.episodeNumber,
                  item.episodeOrdering == nil || item.episodeOrdering == .aired || item.episodeOrdering == .tmdb,
                  TrackerHistoryObservation.hasUnambiguousEpisodeIDs(item),
                  ids.allSatisfy({ id in
                      guard case .external(let source, _) = id else { return false }
                      return source.hasPrefix("series-")
                  }) else { return false }
            return !Set(ids).isDisjoint(with: record.identities)
                && !MediaItemIdentity.externalIdentitiesConflict(ids, record.identities)
        }

        /// Simkl can supply an episode title with only show IDs. This may restore a
        /// displayed resume point, never authorize a history transfer.
        private static func matchesTitledPause(
            _ record: TrackerHistoryObservation, item: MediaItem, parentIDs: [MediaIdentity]
        ) -> Bool {
            guard case .pausedPercentage = record.fact, record.kind == .episode, item.kind == .episode,
                  record.verifiedEpisodeIdentities == nil, record.requiresExactEpisodeIdentity,
                  record.season == item.seasonNumber, record.episode == item.episodeNumber,
                  item.episodeNumberEnd == nil || item.episodeNumberEnd == item.episodeNumber,
                  let sourceTitle = record.sourceTitle else { return false }
            let parents = record.seriesIdentities
            guard parents.count == record.identities.count, !Set(parents).isDisjoint(with: parentIDs),
                  !MediaItemIdentity.externalIdentitiesConflict(parents, parentIDs),
                  TrackerHistoryObservation.hasUnambiguousEpisodeIDs(item) else { return false }
            let title = MediaItemIdentity.normalizedTitle(sourceTitle)
            return title == MediaItemIdentity.normalizedTitle(item.title) && title.contains(where: \.isLetter)
                && title.range(of: #"^(episode|ep|special|part|chapter|e) *[0-9]*$|^s[0-9]+ *e[0-9]+$|^(untitled|unknown|tba|tbd)$"#,
                               options: .regularExpression) == nil
        }

        private static func consider(_ fraction: Double, at date: Date?, for current: inout (fraction: Double, at: Date)?) {
            let time = date ?? .distantPast
            if let current, (time, fraction) <= (current.at, current.fraction) { return }
            current = (fraction, time)
        }
    }
}

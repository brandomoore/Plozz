import Foundation
import Observation

/// One profile's read-only tracker history. Provider mapping can happen off the
/// main actor; readers take one immutable index and never consult another profile.
@Observable
public final class TrackerWatchHistory: @unchecked Sendable {
    /// A selection identifies the library episodes to check, not a successful write.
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
    /// Hints only: the history reader checks fresh viewer/library membership before using them.
    @ObservationIgnored @MainActor public weak var libraryIndex: IdentityIndexSnapshotStore?
    @ObservationIgnored let feedIndexHints = TrackerFeedIndexHints()
    @MainActor public private(set) var revision: UInt64 = 0
    @MainActor public private(set) var refreshGeneration: UInt64 = 0
    @MainActor package private(set) var writeGeneration: UInt64?
    @MainActor public var refreshFailed = false

    public init(enabled: Bool = false) { index = enabled ? Index([]) : nil }

    public var enabled: Bool { lock.withLock { index != nil } }
    public var observations: [TrackerHistoryObservation] { lock.withLock { index?.observations ?? [] } }
    var feedEvidence: [TrackerHistoryObservation] { lock.withLock { index?.displayRecords ?? [] } }

    /// External displays must not restore a previous connection's cards before
    /// this profile's tracker evidence has been refreshed.
    @MainActor public var exportScope: String? {
        let version = revision
        return enabled ? "\(sessionID.uuidString):\(version)" : nil
    }

    /// Live rows observe revisions in place; only a viewer or mode change replaces them.
    @MainActor package var viewerScope: String? {
        _ = revision
        return enabled ? sessionID.uuidString : nil
    }

    @MainActor public func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        lock.withLock { index = enabled ? Index([]) : nil }
        refreshFailed = false
        refreshGeneration &+= 1
        revision &+= 1
    }

    @MainActor public func requestRefresh(afterWrite: Bool = false) {
        guard enabled else { return }
        refreshGeneration &+= 1
        writeGeneration = afterWrite ? refreshGeneration : nil
    }

    @MainActor public func replace(snapshots: [TrackerHistorySnapshot]) {
        install(Index(snapshots))
    }

    @MainActor package func install(_ replacement: Index) {
        guard enabled else { return }
        let previous = lock.withLock { index }
        guard previous?.numberedEpisodeRecords != replacement.numberedEpisodeRecords
                || previous?.displayRecords != replacement.displayRecords
                || previous?.observations.count != replacement.observations.count
                || previous?.animeRanges != replacement.animeRanges else { return }
        lock.withLock { index = replacement }
        revision &+= 1
    }

    public func project(_ item: MediaItem) -> MediaItem {
        guard let index = lock.withLock({ index }) else { return item }
        return index.project(item)
    }

    package struct AnimeAlias: Sendable {
        package let relative: TrackerHistoryObservation
        package let absolute: TrackerHistoryObservation?

        package init(relative: TrackerHistoryObservation, absolute: TrackerHistoryObservation?) {
            self.relative = relative
            self.absolute = absolute
        }
    }

    /// One watched portion of a cour, not a play event for every preceding episode.
    package struct AnimeRange: Equatable, Sendable {
        let trackerID: String
        let tmdb: String
        let season: Int
        let episodes: ClosedRange<Int>
        let hint: TrackerHistoryObservation

        package init(trackerID: String, tmdb: String, season: Int, episodes: ClosedRange<Int>, hint: TrackerHistoryObservation) {
            self.trackerID = trackerID
            self.tmdb = tmdb
            self.season = season
            self.episodes = episodes
            self.hint = hint
        }
    }

    package struct Index: Sendable {
        let observations: [TrackerHistoryObservation]
        let displayRecords: [TrackerHistoryObservation]
        private let byIdentity: [MediaIdentity: [Int]]
        private let seriesCounts: [MediaIdentity: [Int]]
        private let mappedOriginals: IndexSet
        let numberedEpisodeRecords: IndexSet
        let animeRanges: [String: [AnimeRange]]

        package init(_ snapshots: [TrackerHistorySnapshot], animeAliases: [AnimeAlias] = [],
                     animeRanges: [AnimeRange] = []) {
            var records: [TrackerHistoryObservation] = []
            var numbered = IndexSet()
            var mapped = IndexSet()
            var remappedIDs = Dictionary(grouping: animeRanges, by: \.trackerID).mapValues { Set($0.map(\.hint.recordID)) }
            if !animeAliases.isEmpty { remappedIDs["simkl"] = Set(animeAliases.map(\.relative.recordID)) }
            for snapshot in snapshots.sorted(by: { $0.trackerID < $1.trackerID }) {
                let start = records.count
                records.append(contentsOf: snapshot.observations)
                if snapshot.trackerID == "trakt" {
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
            // Feed discovery needs the parent IDs. Never index a cour's completed
            // list status as completion of the entire TMDb series.
            displayRecords = animeRanges.isEmpty ? records : records + animeRanges.map(\.hint)
            numberedEpisodeRecords = numbered
            var lookup: [MediaIdentity: [Int]] = [:]
            var counts: [MediaIdentity: [Int]] = [:]
            for (i, record) in records.enumerated() {
                if record.kind == .series, case .animeList = record.fact {
                    for id in record.identities { counts[id, default: []].append(i) }
                }
                let parents = i < absoluteStart ? record.seriesIdentities : []
                for id in Set((record.verifiedEpisodeIdentities ?? record.identities) + parents) {
                    lookup[id, default: []].append(i)
                }
            }
            byIdentity = lookup
            seriesCounts = counts
        }

        func project(_ original: MediaItem) -> MediaItem {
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
            let tmdb: String? = {
                guard !animeRanges.isEmpty || !mappedOriginals.isEmpty,
                      item.episodeOrdering == nil || item.episodeOrdering == .tmdb else { return nil }
                for case let .external("tmdb", value) in parents { return value }
                return nil
            }()
            if let tmdb, !item.isPersonalVideo,
               let ranges = animeRanges[tmdb], TrackerHistoryObservation.hasUnambiguousEpisodeIDs(item) {
                for range in ranges {
                    if item.kind == .episode {
                        guard !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer,
                              item.seasonNumber == range.season, let number = item.episodeNumber,
                              item.episodeNumberEnd == nil || item.episodeNumberEnd == number,
                              range.episodes.contains(number) else { continue }
                    }
                    guard !MediaItemIdentity.externalIdentitiesConflict(parents, range.hint.identities) else { continue }
                    if item.kind == .series {
                        watchedEpisodes[range.season, default: []].insert(integersIn: range.episodes)
                    } else {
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
                        completed = max(completed ?? .distantPast, progress.updatedAt ?? .distantPast)
                    }
                }
            }
            for i in candidates {
                let record = displayRecords[i]
                if mappedOriginals.contains(i), tmdb != nil {
                    // Count the mapped episode once, not also at its absolute number.
                    guard item.kind == .episode, record.matches(item) else { continue }
                }
                if i >= observations.count {
                    // A TMDb season map is not evidence of another provider's order.
                    guard item.episodeOrdering == nil || item.episodeOrdering == .tmdb,
                          let tmdb = item.providerIDs.providerID(item.kind == .series ? .tmdb : .seriesTmdb),
                          record.seriesIdentities.contains(.external(source: "tmdb", value: tmdb)) else { continue }
                }
                if item.kind == .series, record.kind == .episode {
                    guard !Set(ids).isDisjoint(with: record.seriesIdentities),
                          !MediaItemIdentity.externalIdentitiesConflict(ids, record.seriesIdentities),
                          case let .watched(date) = record.fact, let s = record.season, let e = record.episode else { continue }
                    if e < Int.max { watchedEpisodes[s, default: []].insert(e) }
                    if let date { item.lastPlayedAt = max(item.lastPlayedAt ?? .distantPast, date) }
                    continue
                }
                guard record.matches(item) || Self.matchesTitledPause(record, item: item, parentIDs: parentIDs)
                        || (numberedEpisodeRecords.contains(i) && Self.matchesNumberedEpisode(record, item: item, ids: ids)) else { continue }
                switch record.fact {
                case .watched(let date):
                    completed = max(completed ?? .distantPast, date ?? .distantPast)
                case .animeList(let progress):
                    if progress.status == .completed {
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

            count = max(count, watchedEpisodes.values.reduce(0) { $0 + $1.count })
            item.hasBeenPlayed = completed != nil || count > 0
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
                // A catalogue total doesn't identify this library's available episodes.
                // Only an explicit completion establishes that none are left unwatched.
                item.unwatchedEpisodeCount = item.isPlayed ? 0 : nil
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

        // Trakt pauses and numbered watches are display evidence only. Simkl
        // pauses still require a matching title or an exact episode identity.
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

        /// Simkl playback names the episode but supplies only show IDs. This is
        /// read-only resume evidence, never authority for a history import or export.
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

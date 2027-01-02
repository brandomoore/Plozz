import CoreModels
import CryptoKit
import Foundation

enum TraktHistoryGroup: String, CaseIterable, Codable, Sendable {
    case movieWatches, episodeWatches, moviePauses, episodePauses

    var playback: Bool { self == .moviePauses || self == .episodePauses }
    var movies: Bool { self == .movieWatches || self == .moviePauses }
    var type: String { movies ? "movie" : "episode" }

    init(_ observation: TrackerHistoryObservation) {
        if case .watched = observation.fact {
            self = observation.kind == .movie ? .movieWatches : .episodeWatches
        } else {
            self = observation.kind == .movie ? .moviePauses : .episodePauses
        }
    }

    func stamp(_ activity: TraktHistoryActivity) -> String {
        let media = movies ? activity.movies : activity.episodes
        return playback ? media.pausedAt : media.watchedAt
    }
}

/// Separate files keep a pause from rewriting years of watches. Never persist credentials,
/// usernames or prior sync closures.
actor TraktHistoryCache {
    struct Entry: Sendable {
        let stamp: String
        let records: [TraktHistoryRecord]
        let observations: [TrackerHistoryObservation]
        let invalidCount: Int

        init(_ group: TraktHistoryGroup, stamp: String, records: [TraktHistoryRecord], allowPartial: Bool = false) throws {
            guard records.count <= 100_000, records.allSatisfy({ $0.type == group.type }) else {
                throw TrackerHistoryError.invalidObservation
            }
            self.stamp = stamp
            self.records = records
            var invalid = 0
            observations = try records.compactMap { record in
                do { return try record.observation(playback: group.playback) }
                catch TrackerHistoryError.invalidObservation where allowPartial {
                    invalid += 1
                    do { return try record.observation(playback: group.playback, ignoringInvalidIDs: true) }
                    catch TrackerHistoryError.invalidObservation { return nil }
                }
            }
            invalidCount = invalid
        }
    }

    private struct FileEntry: Codable {
        let scope: String
        let group: TraktHistoryGroup
        let stamp: String
        let records: [TraktHistoryRecord]
    }

    private let directory: URL?
    private let now: @Sendable () -> Date
    private var memoryScope: String?
    private var memory: [TraktHistoryGroup: Entry] = [:]
    private var complete: (activity: TraktHistoryActivity, snapshot: TrackerHistorySnapshot)?
    private struct Display {
        let connection: String
        let admission: String?
        let activity: TraktHistoryActivity
        let observations: [TrackerHistoryObservation]
        let watches: TrackerWatchHistory.WatchPrefix
        let savedAt: Date
        let expires: ContinuousClock.Instant
    }
    private struct DisplayRevision: Codable {
        let stamps: TraktHistoryActivity
        let savedAt: Date
    }
    private static let displayLifetime: TimeInterval = 15 * 60
    private var display: Display?
    private(set) var generation: UInt64 = 0

    init(directory: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.now = now
    }

    static var appDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TraktHistory-v1", isDirectory: true)
    }

    func load(scope: String) -> [TraktHistoryGroup: Entry] {
        if memoryScope == scope { return memory }
        memoryScope = scope
        complete = nil
        display = nil
        memory = [:]
        guard let directory else { return memory }
        for group in TraktHistoryGroup.allCases {
            let url = directory.appendingPathComponent(scope).appendingPathComponent(group.rawValue)
            do {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                guard data.count >= 32, data.count <= 64 * 1024 * 1024 else { throw TrackerHistoryError.incompleteSnapshot }
                let body = data.dropFirst(32)
                guard data.prefix(32).elementsEqual(SHA256.hash(data: body)) else { throw TrackerHistoryError.incompleteSnapshot }
                let file = try JSONDecoder().decode(FileEntry.self, from: body)
                guard file.scope == scope, file.group == group, TraktClient.parseTimestamp(file.stamp) != nil else {
                    throw TrackerHistoryError.incompleteSnapshot
                }
                memory[group] = try Entry(group, stamp: file.stamp, records: file.records)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                continue
            } catch {
                HandoffDiagnostics.emit("TRAKT_HISTORY cache-unusable")
            }
        }
        return memory
    }

    func completeSnapshot(
        scope: String, connection: String, activity: TraktHistoryActivity, generation: UInt64
    ) throws -> TrackerHistorySnapshot? {
        guard generation == self.generation else { throw TrackerHistoryError.stalePreview }
        guard memoryScope == scope else { throw TrackerHistoryError.scopeChanged }
        guard let complete, complete.snapshot.connectionID == connection,
              complete.activity.sameHistory(as: activity) else { return nil }
        return complete.snapshot
    }

    private func baselines(_ scope: String, admission: String?) -> (watches: TrackerHistoryBaseline, pauses: TrackerHistoryBaseline)? {
        let folder = directory?.appendingPathComponent(scope).appendingPathComponent("display")
        guard let watches = TrackerHistoryBaseline(directory: folder, tracker: "trakt", namespace: "watches",
                                                  grant: scope, admission: admission),
              let pauses = TrackerHistoryBaseline(directory: folder, tracker: "trakt", namespace: "pauses",
                                                 grant: scope, admission: admission) else { return nil }
        return (watches, pauses)
    }

    private func removeDisplay(_ scope: String) {
        guard let url = directory?.appendingPathComponent(scope).appendingPathComponent("display") else { return }
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile {}
        catch { HandoffDiagnostics.emit("TRAKT_HISTORY cache-removal-failed") }
    }

    func prepareDisplay(
        scope: String, connection: String, admission: String?, generation: UInt64
    ) async throws {
        guard generation == self.generation else { throw TrackerHistoryError.stalePreview }
        guard memoryScope == scope else { throw TrackerHistoryError.scopeChanged }
        if display == nil, complete == nil, let baselines = baselines(scope, admission: admission) {
            async let watchRead = baselines.watches.load(DisplayRevision.self)
            async let pauseRead = baselines.pauses.load(DisplayRevision.self)
            let (watches, pauses) = await (watchRead, pauseRead)
            try Task.checkCancellation()
            guard generation == self.generation, memoryScope == scope else { throw TrackerHistoryError.stalePreview }
            if display == nil, let watches, let pauses, watches.activity.savedAt == pauses.activity.savedAt,
               watches.activity.stamps.sameWatches(as: pauses.activity.stamps),
               !watches.observations.isEmpty || !pauses.observations.isEmpty {
                let age = now().timeIntervalSince(watches.activity.savedAt)
                guard (0..<Self.displayLifetime).contains(age) else { return }
                display = Display(connection: connection, admission: admission, activity: pauses.activity.stamps,
                                  observations: watches.observations + pauses.observations, watches: .init(count: watches.observations.count),
                                  savedAt: watches.activity.savedAt,
                                  expires: .now + .seconds(Self.displayLifetime - age))
            }
        }
    }

    func displayObservations(
        scope: String, connection: String, admission: String?, generation: UInt64
    ) throws -> (observations: [TrackerHistoryObservation], watches: TrackerWatchHistory.WatchPrefix, activity: TraktHistoryActivity)? {
        guard generation == self.generation else { throw TrackerHistoryError.stalePreview }
        guard memoryScope == scope else { throw TrackerHistoryError.scopeChanged }
        guard let display, display.connection == connection, display.admission == admission, display.expires > .now else { return nil }
        return (display.observations, display.watches, display.activity)
    }

    func rememberDisplay(
        _ observations: [TrackerHistoryObservation], watches: TrackerWatchHistory.WatchPrefix, scope: String, connection: String, admission: String?,
        activity: TraktHistoryActivity, generation: UInt64, reusedWatches: Bool
    ) throws {
        guard generation == self.generation else { throw TrackerHistoryError.stalePreview }
        guard memoryScope == scope else { return }
        let previous = reusedWatches ? display : nil
        if reusedWatches {
            guard let previous, previous.connection == connection, previous.admission == admission else { return }
            if previous.activity.sameHistory(as: activity), previous.observations == observations { return }
        }
        let savedAt = previous?.savedAt ?? now()
        display = Display(connection: connection, admission: admission, activity: activity, observations: observations,
                          watches: watches, savedAt: savedAt, expires: previous?.expires ?? .now + .seconds(Self.displayLifetime))
        if let baselines = baselines(scope, admission: admission) {
            let revision = DisplayRevision(stamps: activity, savedAt: savedAt)
            if previous?.activity.sameWatches(as: activity) != true {
                removeDisplay(scope)
                baselines.watches.save(revision, observations: Array(observations.prefix(watches.count)))
            } else {
                baselines.pauses.remove()
            }
            baselines.pauses.save(revision, observations: Array(observations.dropFirst(watches.count)))
        }
    }

    func save(_ entries: [TraktHistoryGroup: Entry], snapshot: TrackerHistorySnapshot,
              activity: TraktHistoryActivity, scope: String, generation: UInt64) throws {
        guard entries.values.allSatisfy({ $0.invalidCount == 0 }) else { throw TrackerHistoryError.incompleteSnapshot }
        // A read started before removal must not repopulate an invalidated cache.
        guard generation == self.generation else { throw TrackerHistoryError.stalePreview }
        removeDisplay(scope)
        if memoryScope == scope {
            display = nil
            memory.merge(entries) { _, new in new }
            complete = (activity, snapshot)
        }
        guard let folder = directory?.appendingPathComponent(scope, isDirectory: true), !entries.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (group, entry) in entries {
                let body = try JSONEncoder().encode(FileEntry(scope: scope, group: group, stamp: entry.stamp, records: entry.records))
                var data = Data(SHA256.hash(data: body))
                data.append(body)
                try data.write(to: folder.appendingPathComponent(group.rawValue), options: [.atomic, .completeFileProtection])
            }
        } catch {
            HandoffDiagnostics.emit("TRAKT_HISTORY cache-not-persisted")
        }
    }

    func remove(scope: String, group: TraktHistoryGroup? = nil) {
        generation &+= 1
        if memoryScope == scope {
            complete = nil
            display = nil
            if let group { memory[group] = nil }
            else { memoryScope = nil; memory = [:] }
        }
        guard var url = directory?.appendingPathComponent(scope, isDirectory: true) else { return }
        if let group {
            removeDisplay(scope)
            url.appendPathComponent(group.rawValue)
        }
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
        catch { HandoffDiagnostics.emit("TRAKT_HISTORY cache-removal-failed") }
    }
}

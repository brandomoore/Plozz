import CoreModels
import CryptoKit
import Foundation

enum TraktHistoryGroup: String, CaseIterable, Codable, Sendable {
    case movieWatches, episodeWatches, moviePauses, episodePauses

    var playback: Bool { self == .moviePauses || self == .episodePauses }
    var movies: Bool { self == .movieWatches || self == .moviePauses }
    var type: String { movies ? "movie" : "episode" }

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
                    // A valid completion with one bad alias still supersedes an older pause.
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
    private var memoryScope: String?
    private var memory: [TraktHistoryGroup: Entry] = [:]
    private var complete: (activity: TraktHistoryActivity, snapshot: TrackerHistorySnapshot)?
    private struct Display {
        let connection: String
        let activity: TraktHistoryActivity
        let observations: [TrackerHistoryObservation]
        let expires: ContinuousClock.Instant
    }
    private var display: Display?
    private(set) var generation: UInt64 = 0

    init(directory: URL? = nil) { self.directory = directory }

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

    func displayObservations(
        scope: String, connection: String, activity: TraktHistoryActivity, generation: UInt64
    ) throws -> (observations: [TrackerHistoryObservation], pausesCurrent: Bool)? {
        guard generation == self.generation else { throw TrackerHistoryError.stalePreview }
        guard memoryScope == scope, let display, display.connection == connection, display.expires > .now,
              display.activity.movies.watchedAt == activity.movies.watchedAt,
              display.activity.episodes.watchedAt == activity.episodes.watchedAt else { return nil }
        return (display.observations, display.activity.sameHistory(as: activity))
    }

    func rememberDisplay(
        _ observations: [TrackerHistoryObservation], scope: String, connection: String,
        activity: TraktHistoryActivity, generation: UInt64, reusedWatches: Bool
    ) throws {
        guard generation == self.generation else { throw TrackerHistoryError.stalePreview }
        guard memoryScope == scope else { return }
        let expires = reusedWatches ? display?.expires ?? .now : .now + .seconds(900)
        display = Display(connection: connection, activity: activity, observations: observations, expires: expires)
    }

    func save(_ entries: [TraktHistoryGroup: Entry], snapshot: TrackerHistorySnapshot,
              activity: TraktHistoryActivity, scope: String, generation: UInt64) throws {
        guard entries.values.allSatisfy({ $0.invalidCount == 0 }) else { throw TrackerHistoryError.incompleteSnapshot }
        // A read started before removal must not repopulate an invalidated cache.
        guard generation == self.generation else { throw TrackerHistoryError.stalePreview }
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
        if let group { url.appendPathComponent(group.rawValue) }
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
        catch { HandoffDiagnostics.emit("TRAKT_HISTORY cache-removal-failed") }
    }
}

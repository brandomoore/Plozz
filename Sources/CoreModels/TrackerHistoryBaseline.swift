import CryptoKit
import Foundation

/// Disposable evidence for readers with a server activity watermark. A disk hit
/// is never authorization or a substitute for checking the current activity.
package struct TrackerHistoryBaseline: Sendable, Equatable {
    private let file: URL
    private static let maximumBytes = 64 * 1_024 * 1_024

    package static var appDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TrackerHistory-v1", isDirectory: true)
    }

    package init?(directory: URL?, tracker: String, namespace: String?, grant: String?, admission: String?,
                  apiBaseURL: URL? = nil) {
        guard let directory, let grant, !grant.isEmpty, let admission, !admission.isEmpty else { return nil }
        let scope = WatchlistReconciliationIdentity.credential(
            [tracker, apiBaseURL?.absoluteString ?? "", namespace ?? "", grant, admission].joined(separator: "\u{0}")
        )
        file = directory.appendingPathComponent(scope)
    }

    private struct Saved<Activity: Codable>: Codable {
        let scope: String
        let activity: Activity
        let records: [Record]
    }

    private struct Record: Codable {
        enum Fact: Codable {
            case watch(Date?), count(Int), pause(Double, Date?), progress(Double, Date?)
        }
        let id: String
        let kind: MediaItemKind
        let identities: [MediaIdentity]
        let title: String?
        let season, episode: Int?
        let ordering: EpisodeOrdering?
        let exact: Bool
        let fact: Fact

        init(_ row: TrackerHistoryObservation) throws {
            guard row.verifiedEpisodeIdentities == nil else { throw TrackerHistoryError.invalidObservation }
            id = row.recordID
            kind = row.kind
            identities = row.identities
            title = row.sourceTitle
            season = row.season
            episode = row.episode
            ordering = row.episodeOrdering
            exact = row.requiresExactEpisodeIdentity
            switch row.fact {
            case .watched(let at): fact = .watch(at)
            case .episodeCount(let watched, nil): fact = .count(watched)
            case .pausedPercentage(let percent, let date): fact = .pause(percent, date)
            case .resumePercentage(let percent, let date): fact = .progress(percent, date)
            default: throw TrackerHistoryError.invalidObservation
            }
        }

        func observation() throws -> TrackerHistoryObservation {
            let value: TrackerHistoryObservation.Fact = switch fact {
            case .watch(let at): .watched(at: at)
            case .count(let count): .episodeCount(watched: count, repeats: nil)
            case .pause(let percent, let date): .pausedPercentage(percent: percent, updatedAt: date)
            case .progress(let percent, let date): .resumePercentage(percent: percent, updatedAt: date)
            }
            return try .init(recordID: id, kind: kind, identities: identities, sourceTitle: title,
                             season: season, episode: episode, episodeOrdering: ordering,
                             requiresExactEpisodeIdentity: exact, fact: value)
        }
    }

    @concurrent
    package func load<Activity: Codable & Sendable>(
        _ type: Activity.Type
    ) async -> (activity: Activity, observations: [TrackerHistoryObservation])? {
        do {
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            guard (32...Self.maximumBytes).contains(data.count),
                  data.prefix(32).elementsEqual(SHA256.hash(data: data.dropFirst(32))) else {
                throw TrackerHistoryError.incompleteSnapshot
            }
            let saved = try JSONDecoder().decode(Saved<Activity>.self, from: data.dropFirst(32))
            guard saved.scope == file.lastPathComponent,
                  Set(saved.records.map(\.id)).count == saved.records.count else {
                throw TrackerHistoryError.incompleteSnapshot
            }
            return (saved.activity, try saved.records.map { row in
                try Task.checkCancellation()
                return try row.observation()
            })
        } catch is CancellationError {
            return nil
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            HandoffDiagnostics.emit("TRACKER_HISTORY cache-unusable")
            return nil
        }
    }

    package func save<Activity: Codable>(_ activity: Activity, observations: [TrackerHistoryObservation]) {
        do {
            let saved = Saved(scope: file.lastPathComponent, activity: activity, records: try observations.map(Record.init))
            let body = try JSONEncoder().encode(saved)
            guard body.count <= Self.maximumBytes - 32 else { throw TrackerHistoryError.incompleteSnapshot }
            var data = Data(SHA256.hash(data: body))
            data.append(body)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
        } catch {
            HandoffDiagnostics.emit("TRACKER_HISTORY cache-not-persisted")
        }
    }

    package func remove() {
        do { try FileManager.default.removeItem(at: file) }
        catch let error as CocoaError where error.code == .fileNoSuchFile {}
        catch { HandoffDiagnostics.emit("TRACKER_HISTORY cache-removal-failed") }
    }
}

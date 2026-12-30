import CoreModels
import Foundation

struct MDBListTrackingIDs: Codable, Hashable, Sendable {
    var tmdb: Int?
    var imdb: String?
    var tvdb: Int?

    var externalIDs: [WatchlistExternalID] {
        var result: [WatchlistExternalID] = []
        if let tmdb, tmdb > 0, let id = WatchlistExternalID(namespace: .tmdb, value: String(tmdb)) {
            result.append(id)
        }
        if let imdb, imdb.range(of: #"\Att[0-9]{1,16}\z"#, options: .regularExpression) != nil,
           let id = WatchlistExternalID(namespace: .imdb, value: imdb) {
            result.append(id)
        }
        if let tvdb, tvdb > 0, let id = WatchlistExternalID(namespace: .tvdb, value: String(tvdb)) {
            result.append(id)
        }
        return result
    }

    func identities(prefix: String = "", suffix: String = "") -> [MediaIdentity] {
        externalIDs.map { .external(source: prefix + $0.namespace.rawValue + suffix, value: $0.value) }
    }

    static func from(_ providers: [String: String], parent: Bool = false) -> Self? {
        let keys: [ProviderIDNamespace] = parent ? [.seriesTmdb, .seriesImdb, .seriesTvdb] : [.tmdb, .imdb, .tvdb]
        guard keys.allSatisfy({ key in
            Set(providers.compactMap { [$0.key: $0.value].providerID(key)?.lowercased() }).count <= 1
        }) else { return nil }
        let values = keys.map { providers.providerID($0)?.lowercased() }
        let ids = Self(tmdb: values[0].flatMap(Int.init), imdb: values[1], tvdb: values[2].flatMap(Int.init))
        guard !ids.externalIDs.isEmpty, ids.externalIDs.count == values.compactMap({ $0 }).count else { return nil }
        return ids
    }
}

/// A show-scoped scrobble uses TMDb numbering. Completed watches can instead
/// address a specific episode by ID, even when the server uses a different order.
public struct MDBListHistoryExportTarget: Codable, Hashable, Sendable {
    let ids: MDBListTrackingIDs
    package var hasTMDbSeries: Bool { season != nil && ids.tmdb != nil }
    let season: Int?
    let number: Int?
    let episodeIDs: MDBListTrackingIDs?
    let usesTMDbOrder: Bool

    package init?(item: MediaItem) {
        guard !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer, !item.isPersonalVideo else { return nil }
        self.init(kind: item.kind, providers: item.providerIDs, season: item.seasonNumber,
                  number: item.episodeNumber, end: item.episodeNumberEnd, ordering: item.episodeOrdering)
    }

    init?(kind: MediaItemKind, providers: [String: String], season: Int?, number: Int?,
          end: Int?, ordering: EpisodeOrdering?) {
        guard kind == .movie || kind == .episode,
              let ids = MDBListTrackingIDs.from(providers, parent: kind == .episode) else { return nil }
        self.ids = ids
        if kind == .movie {
            self.season = nil
            self.number = nil
            episodeIDs = nil
            usesTMDbOrder = true
            return
        }
        guard let season, season >= 0, let number, number > 0, end == nil || end == number else { return nil }
        self.season = season
        self.number = number
        usesTMDbOrder = ordering == .tmdb
        let episode = MDBListTrackingIDs.from(providers)
        guard episode != nil || [ProviderIDNamespace.tmdb, .tvdb, .imdb].allSatisfy({ providers.providerID($0) == nil }) else {
            return nil
        }
        if let tmdb = episode?.tmdb, let parent = ids.tmdb, parent != tmdb {
            episodeIDs = .init(tmdb: tmdb)
        } else if let tvdb = episode?.tvdb, let parent = ids.tvdb, parent != tvdb {
            episodeIDs = .init(tvdb: tvdb)
        } else {
            guard ordering == .tmdb else { return nil }
            episodeIDs = nil
        }
    }

    var mediaType: String { season == nil ? "movie" : "episode" }

    func matches(_ observation: TrackerHistoryObservation) -> Bool {
        guard observation.kind == (season == nil ? .movie : .episode) else { return false }
        if let episodeIDs {
            if observation.identities.contains(where: { identity in
                guard case let .external(source, value) = identity else { return false }
                return episodeIDs.externalIDs.contains { source.hasPrefix($0.namespace.rawValue + ":s") && value == $0.value }
            }) { return true }
        }
        guard observation.season == season, observation.episode == number else { return false }
        let remote = season == nil ? observation.identities : observation.seriesIdentities
        return !Set(ids.identities()).isDisjoint(with: remote)
    }
}

extension MDBListService {
    package func canRemoveWatches(_ records: [TrackerHistoryObservation], for item: MediaItem) -> Bool {
        guard records.count == 1, let watch = records.first, case .watched(.some) = watch.fact,
              let target = MDBListHistoryExportTarget(item: item) else { return false }
        return watch.matches(item) && target.matches(watch)
    }

    package func removeWatches(_ records: [TrackerHistoryObservation], for item: MediaItem,
                               validate: @escaping @MainActor @Sendable () throws -> Void) async throws {
        try validate()
        guard canRemoveWatches(records, for: item), let grant = historyActivationID, let client,
              let target = MDBListHistoryExportTarget(item: item) else { throw TrackerHistoryError.invalidSelection }
        let check = validation(for: grant)
        let baseline = historyBaseline
        do {
            try await MDBListClient.$validateScope.withValue({
                try await check()
                try await validate()
            }) {
                try await client.setWatched(false, target: target, at: nil, requireDeletion: true)
            }
        } catch {
            await historyReader.invalidate(baseline)
            throw error
        }
        await historyReader.invalidate(baseline)
        try validate()
    }

    public func historyEdit(item: MediaItem, watched: Bool, at date: Date) -> TrackerHistoryEdit? {
        guard let admission = TrackerActivationStore.$eventDate.withValue(date, operation: { historyActivationID }),
              MDBListHistoryExportTarget(item: item) != nil else { return nil }
        let intent = TraktScrobbleIntent(
            kind: item.kind, title: nil, year: nil, seasonNumber: item.seasonNumber, episodeNumber: item.episodeNumber,
            episodeNumberEnd: item.episodeNumberEnd, episodeOrdering: item.episodeOrdering,
            providerIDs: item.providerIDs, progress: watched ? 100 : 0
        )
        return TrackerHistoryEdit(trackerID: historySyncTrackerID, admission: admission, watched: watched,
                                  capturedAt: date, item: intent)
    }

    public func applyHistoryEdit(_ edit: TrackerHistoryEdit) async throws {
        guard permitsTracking() else { throw WatchMutationServerScopeError.unavailable }
        if case .disconnected = phase { throw TrackerPlaybackDeliveryError.connectionChanged }
        guard let client else { throw WatchMutationServerScopeError.unavailable }
        guard edit.trackerID == historySyncTrackerID, edit.admission == historyActivationID,
              let target = MDBListHistoryExportTarget(
                kind: edit.item.kind, providers: edit.item.providerIDs, season: edit.item.seasonNumber,
                number: edit.item.episodeNumber, end: edit.item.episodeNumberEnd, ordering: edit.item.episodeOrdering
              ) else { throw TrackerPlaybackDeliveryError.connectionChanged }
        try await MDBListClient.$validateScope.withValue(validation(for: edit.admission)) {
            // Do not issue a destructive unwatch against a more recent remote
            // play. Missing or unreadable history is not permission to erase.
            if !edit.watched {
                let snapshot = try await historySnapshot(expectedConnectionID: edit.admission)
                let matches = snapshot.observations.filter(target.matches)
                guard matches.contains(where: { if case .watched = $0.fact { true } else { false } }) else { return }
                for row in matches {
                    if case .watched(let date) = row.fact, date.map({ $0 > edit.capturedAt }) ?? true {
                        throw TrackerPlaybackDeliveryError.remoteConflict
                    }
                }
            }
            try await client.setWatched(edit.watched, target: target, at: edit.capturedAt)
        }
    }
}

struct MDBListWatchBody: Encodable, Sendable {
    struct Item: Encodable, Sendable {
        let ids: MDBListTrackingIDs
        let watched_at: String?
        var seasons: [Season]?
    }
    struct Season: Encodable, Sendable {
        let number: Int
        let episodes: [[String: Int]]
    }
    var movies: [Item]?
    var shows: [Item]?
    var episodes: [Item]?

    init(_ target: MDBListHistoryExportTarget, date: Date?) {
        let stamp = date?.ISO8601Format(.init(includingFractionalSeconds: true))
        if let episode = target.episodeIDs {
            episodes = [.init(ids: episode, watched_at: stamp)]
        } else if let season = target.season, let number = target.number {
            shows = [.init(ids: target.ids, watched_at: stamp, seasons: [
                .init(number: season, episodes: [["number": number]])
            ])]
        } else {
            movies = [.init(ids: target.ids, watched_at: stamp)]
        }
    }
}

extension MDBListClient {
    func setWatched(_ watched: Bool, target: MDBListHistoryExportTarget, at date: Date?, requireDeletion: Bool = false) async throws {
        struct Result: Decodable, Sendable {
            struct Play: Decodable, Sendable { let type: String; let added: Bool }
            struct Failure: Decodable, Sendable {}
            let plays: [Play]?
            let deleted: [String: Int]?
            let removed: [String: Int]?
            let skipped_no_date: [String: Int]?
            let errors: [Failure]?
            let not_found: [String: [Failure]]?
        }
        let result: Result = try await post(
            watched ? "/sync/watched" : "/sync/watched/remove",
            query: watched ? [.init(name: "report_added", value: "true")] : [],
            body: MDBListWatchBody(target, date: watched ? date : nil)
        )
        guard result.errors?.isEmpty != false,
              result.not_found?.values.allSatisfy(\.isEmpty) != false else { throw AppError.invalidResponse }
        let bucket = target.mediaType + "s"
        if watched {
            // added=false is positive confirmation of an already recorded play.
            guard (result.plays?.count == 1 && result.plays?.first?.type == target.mediaType)
                    || (date == nil && result.skipped_no_date?[bucket] == 1) else { throw AppError.invalidResponse }
        } else {
            // Live responses use "removed"; the published schema uses "deleted".
            guard let deleted = result.removed ?? result.deleted,
                  result.deleted == nil || result.deleted == deleted,
                  let count = deleted[bucket], (0...1).contains(count),
                  !requireDeletion || (count == 1 && deleted.allSatisfy({ $0.key == bucket || $0.value == 0 }))
            else { throw AppError.invalidResponse }
        }
    }
}

import CoreModels
import CoreNetworking
import Foundation

extension TraktService {
    package static func canRemoveWatches(_ records: [TrackerHistoryObservation]) -> Bool {
        (try? TraktWatchSelection(records)) != nil
    }
}

private struct TraktWatchSelection {
    let group: TraktHistoryGroup
    let mediaID: Int
    let expected: [String: TrackerHistoryObservation]

    init(_ records: [TrackerHistoryObservation]) throws {
        guard let first = records.first, first.kind == .movie || first.kind == .episode else {
            throw TrackerHistoryError.invalidSelection
        }
        group = first.kind == .movie ? .movieWatches : .episodeWatches
        let source: String
        if group.movies {
            source = "trakt"
        } else {
            guard let season = first.season, let episode = first.episode, !first.seriesIdentities.isEmpty else {
                throw TrackerHistoryError.invalidSelection
            }
            source = "trakt:s\(season)e\(episode)"
        }
        let mediaID = first.identities.lazy.compactMap { identity -> Int? in
            guard case .external(let namespace, let value) = identity, namespace == source else { return nil }
            return Int(value)
        }.first
        guard let mediaID, mediaID > 0 else { throw TrackerHistoryError.invalidSelection }
        var expected: [String: TrackerHistoryObservation] = [:]
        for record in records {
            guard case .watched(.some) = record.fact, record.kind == first.kind,
                  record.recordID.hasPrefix("watched/"), let id = Int(record.recordID.dropFirst(8)), id > 0,
                  record.season == first.season, record.episode == first.episode, record.identities == first.identities,
                  expected.updateValue(record, forKey: record.recordID) == nil else {
                throw TrackerHistoryError.invalidSelection
            }
        }
        self.mediaID = mediaID
        self.expected = expected
    }
}

extension TraktClient {
    func removeWatches(
        _ records: [TrackerHistoryObservation], token: String, cache: TraktHistoryCache, scope: String,
        validate: @escaping @Sendable () async throws -> Void
    ) async throws {
        let selection = try TraktWatchSelection(records)
        let group = selection.group, mediaID = selection.mediaID
        var expected = selection.expected
        // Both full and summary-assisted snapshots contain individual plays. Never
        // expand the selection to a catalog ID: that would also delete later plays.
        let kind = group.movies ? "movies" : "episodes"
        let plays: [TraktHistoryRecord] = try await paginatedGET(
            path: "/users/me/history/\(kind)/\(mediaID)", accessToken: token, requiresCompleteEvidence: true,
            maximumResponseBytes: 8 * 1_024 * 1_024, validateScope: validate
        )
        guard plays.count == expected.count else { throw TrackerHistoryError.stalePreview }
        for play in plays {
            let observation = try play.observation(playback: false)
            guard expected.removeValue(forKey: observation.recordID) == observation else {
                throw TrackerHistoryError.stalePreview
            }
        }

        var request = try Endpoint(
            method: .post, path: "/sync/history/remove", headers: headers(accessToken: token),
            redirectPolicy: .doNotFollow, allowsAutomaticAddressRetry: false
        ).jsonBody(["ids": plays.map(\.id)])
        request.maximumResponseBytes = 1_024 * 1_024
        request.redactsURLForLogging = true
        try await validate()
        try Task.checkCancellation()
        let result: (Data, HTTPURLResponse)
        do {
            result = try await http.sendRaw(request, baseURL: config.apiBaseURL)
        } catch {
            // A lost acknowledgement does not prove that the write failed.
            await cache.remove(scope: scope, group: group)
            throw error
        }
        await cache.remove(scope: scope, group: group)
        try await validate()
        let (data, response) = result
        guard response.statusCode == 200 else { throw oauthError(data: data, response: response) }
        struct Receipt: Decodable {
            let deleted: [String: Int]
            let notFound: [String: [Int]]
            enum CodingKeys: String, CodingKey { case deleted, notFound = "not_found" }
        }
        guard data.count <= 1_024 * 1_024, let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              receipt.deleted == ["movies": group.movies ? plays.count : 0, "episodes": group.movies ? 0 : plays.count],
              receipt.notFound.values.allSatisfy(\.isEmpty) else { throw AppError.invalidResponse }
    }
}

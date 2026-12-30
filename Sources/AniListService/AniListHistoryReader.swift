import CoreModels
import CoreNetworking
import Foundation

extension AniListClient {
    func historySnapshot(
        accessToken: String, connectionID: String, viewerID: Int? = nil,
        validateScope: @escaping @Sendable () async throws -> Void
    ) async throws -> TrackerHistorySnapshot {
        let ownerID: Int
        if let viewerID {
            ownerID = viewerID
        } else {
            let owner: HistoryOwnerResponse = try await historyQuery(
                "query { Viewer { id } }", variables: [:], accessToken: accessToken, validateScope: validateScope
            )
            ownerID = owner.Viewer.id
        }
        guard ownerID > 0 else { throw TrackerHistoryError.invalidObservation }
        var observations: [TrackerHistoryObservation] = []
        var entries = Set<Int>()
        var previousMediaID: Int?
        let size = 500
        // At an exact page multiple AniList can advertise one more empty chunk.
        for chunk in 1...101 {
            let response: HistoryCollectionResponse = try await historyQuery(
                """
                query ($userId: Int!, $chunk: Int!) {
                  Viewer { id }
                  MediaListCollection(userId: $userId, type: ANIME, sort: [MEDIA_ID_DESC],
                                      chunk: $chunk, perChunk: \(size), forceSingleCompletedList: true) {
                    user { id }
                    hasNextChunk
                    lists { entries {
                      id userId mediaId status progress repeat score(format: POINT_10_DECIMAL) updatedAt
                      media { id idMal type format title { romaji english } }
                    } }
                  }
                }
                """,
                variables: ["userId": .int(ownerID), "chunk": .int(chunk)],
                accessToken: accessToken, validateScope: validateScope
            )
            let collection = response.MediaListCollection
            guard response.Viewer.id == ownerID, collection.user.id == ownerID else {
                throw TrackerHistoryError.scopeChanged
            }
            // A title can belong to both a status group and a custom list. Only
            // identical evidence across distinct groups counts as one entry.
            var byMedia: [Int: TrackerHistoryObservation] = [:]
            for list in collection.lists {
                var seen = Set<Int>()
                for entry in list.entries {
                    guard entry.userId == ownerID, seen.insert(entry.mediaId).inserted else {
                        throw TrackerHistoryError.incompleteSnapshot
                    }
                    let observation = try entry.observation()
                    if let previous = byMedia[entry.mediaId] {
                        guard previous == observation else { throw TrackerHistoryError.incompleteSnapshot }
                    } else {
                        guard entries.insert(entry.id).inserted else { throw TrackerHistoryError.incompleteSnapshot }
                        byMedia[entry.mediaId] = observation
                    }
                }
            }
            guard byMedia.count <= size, !collection.hasNextChunk || byMedia.count == size,
                  observations.count + byMedia.count <= 50_000,
                  previousMediaID.map({ boundary in byMedia.keys.allSatisfy { $0 < boundary } }) ?? true else {
                throw TrackerHistoryError.incompleteSnapshot
            }
            observations.append(contentsOf: byMedia.sorted { $0.key > $1.key }.map(\.value))
            previousMediaID = byMedia.keys.min()
            if !collection.hasNextChunk {
                try await validateScope()
                try Task.checkCancellation()
                return try .init(
                    trackerID: "anilist", connectionID: connectionID,
                    observations: observations, completeness: .exhaustedPagination
                )
            }
        }
        throw TrackerHistoryError.incompleteSnapshot
    }

    func historyQuery<Value: Decodable>(
        _ query: String, variables: [String: AniListVariable], accessToken: String,
        validateScope: @escaping @Sendable () async throws -> Void
    ) async throws -> Value {
        try Task.checkCancellation()
        try await validateScope()
        var endpoint = try Endpoint(
            method: .post, path: "",
            headers: ["Authorization": "Bearer \(accessToken)", "Content-Type": "application/json", "Accept": "application/json"]
        ).jsonBody(AniListGraphQLBodyWithVars(query: query, variables: variables))
        endpoint.redirectPolicy = .sameOrigin
        endpoint.maximumResponseBytes = 8 * 1_024 * 1_024
        endpoint.redactsURLForLogging = true
        let (data, response) = try await http.send(endpoint, baseURL: config.apiBaseURL)
        try Task.checkCancellation()
        try await validateScope()
        guard response.statusCode == 200, data.count <= 8 * 1_024 * 1_024 else {
            throw TrackerHistoryError.incompleteSnapshot
        }
        let envelope: HistoryErrors
        do { envelope = try JSONDecoder().decode(HistoryErrors.self, from: data) }
        catch {
            PlozzLog.networking.error("AniList history response could not be interpreted safely")
            throw TrackerHistoryError.invalidObservation
        }
        if let errors = envelope.errors, !errors.isEmpty {
            PlozzLog.networking.error("AniList history query was rejected")
            if errors.contains(where: { $0.status == 401 }) { throw AppError.unauthorized }
            if errors.contains(where: { $0.status == 429 }) { throw AppError.rateLimited(retryAfter: nil) }
            throw AppError.invalidResponse
        }
        let result: AniListGraphQLResponse<Value>
        do { result = try JSONDecoder().decode(AniListGraphQLResponse<Value>.self, from: data) }
        catch {
            PlozzLog.networking.error("AniList history data could not be interpreted safely")
            throw TrackerHistoryError.invalidObservation
        }
        guard let value = result.data else { throw TrackerHistoryError.incompleteSnapshot }
        return value
    }
}

private struct HistoryErrors: Decodable { let errors: [AniListGraphQLError]? }

private struct HistoryOwnerResponse: Decodable {
    struct Owner: Decodable { let id: Int }
    let Viewer: Owner
}

private struct HistoryCollectionResponse: Decodable {
    struct Collection: Decodable {
        struct Group: Decodable { let entries: [AniListHistoryEntry] }
        let user: HistoryOwnerResponse.Owner
        let hasNextChunk: Bool
        let lists: [Group]
    }
    let Viewer: HistoryOwnerResponse.Owner
    let MediaListCollection: Collection
}

struct AniListHistoryEntry: Decodable {
    struct Media: Decodable {
        let id: Int
        let idMal: Int?
        let type: String
        let format: String?
        let title: AniListTitle?
    }
    let id: Int
    let userId: Int
    let mediaId: Int
    let status: String?
    let progress: Int?
    let `repeat`: Int?
    let score: Double?
    let updatedAt: Int?
    let media: Media

    func observation() throws -> TrackerHistoryObservation {
        guard id > 0, userId > 0, mediaId > 0, media.id == mediaId, media.type == "ANIME",
              media.idMal.map({ $0 > 0 }) ?? true, updatedAt.map({ $0 >= 0 }) ?? true else {
            throw TrackerHistoryError.invalidObservation
        }
        let state: TrackerAnimeListProgress.Status?
        switch status {
        case "CURRENT": state = .watching
        case "PLANNING": state = .planning
        case "COMPLETED": state = .completed
        case "DROPPED": state = .dropped
        case "PAUSED": state = .paused
        case "REPEATING": state = .rewatching
        case nil: state = nil
        default: throw TrackerHistoryError.invalidObservation
        }
        var identities: [MediaIdentity] = [.external(source: "anilist", value: String(mediaId))]
        if let mal = media.idMal { identities.append(.external(source: "myanimelist", value: String(mal))) }
        return try .init(
            recordID: "list/\(id)", kind: media.format == "MOVIE" ? .movie : .series,
            identities: identities, sourceTitle: media.title?.english ?? media.title?.romaji,
            fact: .animeList(try .init(
                status: state, episodesWatched: progress, repeats: `repeat`, score: score,
                updatedAt: updatedAt.map { Date(timeIntervalSince1970: Double($0)) }
            ))
        )
    }
}

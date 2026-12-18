import CoreModels
import Foundation

/// A title action must target the item itself, never the parent show or a title search result.
public struct MDBListTitleIdentity: Sendable, Hashable {
    public let tmdbID: Int
    public let kind: MediaItemKind

    public init?(_ item: MediaItem) {
        guard !item.isTrailer, !item.isYouTubeTrailer, !item.isExtra, !item.isPersonalVideo,
              let id = MDBListTrackingIDs.from(item.providerIDs)?.tmdb else { return nil }
        switch item.kind {
        case .movie, .series: break
        case .episode:
            guard item.episodeNumberEnd == nil || item.episodeNumberEnd == item.episodeNumber,
                  item.providerID(.seriesTmdb).flatMap(Int.init) != id else { return nil }
        default: return nil
        }
        tmdbID = id
        kind = item.kind
    }

    var mediaType: String {
        switch kind {
        case .movie: "movie"
        case .series: "show"
        default: "episode"
        }
    }

    var bucket: String { mediaType + "s" }
    var ids: [String: Int] { ["tmdb": tmdbID] }
}

public extension MDBListClient {
    func membership(for title: MDBListTitleIdentity) async throws -> Set<Int> {
        struct Result: Decodable, Sendable {
            let contains: Set<Int>
        }
        let response: Result = try await get("/lists/user/membership", query: [
            URLQueryItem(name: "mediatype", value: title.mediaType),
            URLQueryItem(name: "tmdb", value: String(title.tmdbID))
        ])
        return response.contains
    }

    func setMembership(_ included: Bool, for title: MDBListTitleIdentity, in list: MDBListCatalogEntry) async throws {
        struct Result: Decodable, Sendable {
            let added: [String: Int]?
            let removed: [String: Int]?
            let existing: [String: Int]?
        }
        guard list.isStatic else { throw MDBListCatalogError.invalidList }
        let path = "/lists/\(list.id)/items/\(included ? "add" : "remove")"
        let result: Result = try await post(path, body: [title.bucket: [title.ids]])
        let count = included ? result.added?[title.bucket] : result.removed?[title.bucket]
        guard count == 1 || (included && result.existing?[title.bucket] == 1) else {
            throw MDBListCatalogError.unconfirmedWrite
        }
        await listCache.invalidate(id: list.id)
    }
}

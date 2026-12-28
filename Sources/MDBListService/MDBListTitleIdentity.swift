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

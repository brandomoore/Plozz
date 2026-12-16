import CoreModels
import Foundation

extension PlexProvider {
    public func cinemaPreviews(for item: MediaItem, trailerCount: Int, requiresLibraryID _: Bool) async throws -> [CinemaPreview] {
        try Task.checkCancellation()
        guard item.kind == .movie, !item.isExtra, !item.isTrailer,
              item.locallyValidatedPlayableSource, item.sourceAccountID == nil || item.sourceAccountID == accountID,
              item.selectedSourceAccountID == nil || item.selectedSourceAccountID == accountID,
              PlexMetadata.isLibraryKey(item.id) else { return [] }

        let queue = try await client.cinemaQueue(ratingKey: item.id, trailerCount: trailerCount)
        try Task.checkCancellation()
        // The selected item can itself be a preview. Anchor on the actual
        // feature in the returned window, not an offset, count or playQueueItemID.
        guard let end = queue.firstIndex(where: { $0.type == "movie" || $0.type == "episode" }),
              queue[end].type == "movie",
              queue[end].ratingKey == item.id, queue[end].hasLibraryKey else { return [] }

        var clips: [(clip: MediaItem, parentID: String?)] = []
        for entry in queue[..<end] {
            guard entry.ratingKey != item.id, entry.isPlayableCinemaClip else { continue }
            var clip = map(metadata: entry).taggingSource(accountID)
            guard !clip.isTrailer || trailerCount > 0 else { continue }
            clip.isExtra = true
            clip.allowsTitleBasedMetadataMatching = false
            clips.append((await stampExtra(clip), clip.isTrailer ? entry.cinemaParentID : nil))
        }

        let parentIDs = clips.compactMap(\.parentID).prefix(50)
        let movies: [MediaItem]
        do {
            movies = try await libraryItems(ids: Array(parentIDs))
        } catch AppError.notFound, AppError.invalidResponse, AppError.decoding {
            movies = []
        }
        try Task.checkCancellation()
        return clips.map { clip, parentID in
            let advertised = movies.first {
                $0.id == parentID && $0.kind == .movie && !$0.isExtra && $0.locallyValidatedPlayableSource
            }
            return CinemaPreview(clip: clip, advertised: advertised?.taggingSource(accountID), isTrailer: clip.isTrailer)
        }
    }
}

extension PlexMetadata {
    static func isLibraryKey(_ id: String) -> Bool {
        guard let number = Int(id) else { return false }
        return number > 0 && String(number) == id
    }

    var hasLibraryKey: Bool {
        guard let ratingKey, Self.isLibraryKey(ratingKey) else { return false }
        return key == nil || key == "/library/metadata/\(ratingKey)"
    }

    var cinemaParentID: String? {
        let pathID = parentKey?.split(separator: "/").last.map(String.init)
        guard let id = parentRatingKey ?? pathID, Self.isLibraryKey(id), id != ratingKey,
              parentKey == nil || parentKey == "/library/metadata/\(id)" else { return nil }
        return id
    }

    var isPlayableCinemaClip: Bool {
        guard isServerClip, hasLibraryKey, let media = Media, !media.isEmpty else { return false }
        // Playback selects a rendition, then its first part. Finding a local
        // file somewhere else in the response is not enough.
        return media.allSatisfy { rendition in
            guard let part = rendition.Part?.first, part.exists != false, part.accessible != false,
                  part.file?.contains("://") != true, part.file?.lowercased().hasSuffix(".strm") != true,
                  let path = part.key?.wholeMatch(of: #//library/parts/([0-9]+)/(?:[0-9]+/)?file(?:\.[a-zA-Z0-9]+)?/#),
                  part.id == nil || part.id == Int(path.1) else { return false }
            return rendition.videoCodec != nil || part.Stream?.isEmpty != false
                || part.Stream?.contains(where: { $0.streamType == 1 }) == true
        }
    }
}

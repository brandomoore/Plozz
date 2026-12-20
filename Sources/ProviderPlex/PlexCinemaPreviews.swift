import CoreModels
import Foundation

extension PlexProvider {
    public func cinemaTrailers(for itemID: String) async throws -> [MediaItem] {
        guard PlexMetadata.isLibraryKey(itemID) else { return [] }
        let entries = try await client.extras(ratingKey: itemID)
        var local: [MediaItem] = []
        var hosted: [MediaItem] = []
        for entry in entries {
            guard entry.ratingKey != itemID, entry.isPlayableCinemaClip, entry.promotion == nil,
                  (entry.parentRatingKey == nil && entry.parentKey == nil) || entry.cinemaParentID == itemID
            else { continue }
            let clip = map(metadata: entry)
            guard clip.isTrailer else { continue }
            if entry.isServerClip {
                local.append(await stampExtra(clip))
            } else {
                hosted.append(await stampExtra(clip))
            }
        }
        return local + hosted
    }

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

        var clips: [(clip: MediaItem, parentID: String?, promotion: String?)] = []
        for entry in queue[..<end] {
            guard entry.ratingKey != item.id, entry.isPlayableCinemaClip else { continue }
            var clip = map(metadata: entry).taggingSource(accountID)
            guard !clip.isTrailer || trailerCount > 0 else { continue }
            clip.isExtra = true
            clip.allowsTitleBasedMetadataMatching = false
            let promotion = entry.promotion.map { "iva:\($0.asset)" }
            clips.append((await stampExtra(clip), clip.isTrailer ? entry.cinemaParentID : nil, promotion))
        }

        let parentIDs = clips.compactMap(\.parentID).prefix(50)
        let movies: [MediaItem]
        do {
            movies = try await libraryItems(ids: Array(parentIDs))
        } catch AppError.notFound, AppError.invalidResponse, AppError.decoding {
            movies = []
        }
        try Task.checkCancellation()
        return clips.map { clip, parentID, promotion in
            let advertised = movies.first {
                $0.id == parentID && $0.kind == .movie && !$0.isExtra && $0.locallyValidatedPlayableSource
            }
            return CinemaPreview(clip: clip, advertised: advertised?.taggingSource(accountID),
                                 isTrailer: clip.isTrailer, promotionalAssetID: promotion)
        }
    }
}

extension PlexMetadata {
    /// PMS returns signed video URLs as GUIDs for theatrical and Blu-ray
    /// promotions. Never forward the server's headers or persist that GUID.
    var promotion: (asset: String, url: URL, bitrate: Int)? {
        guard type == "clip", subtype == "trailer", extraType == 1, hasLibraryKey, key != nil,
              parentKey == nil, parentRatingKey == nil,
              let guid, guid.hasPrefix("https://video.internetvideoarchive.net/video.mp4?"),
              let components = URLComponents(string: guid), components.fragment == nil,
              let url = components.url, let fields = components.queryItems,
              Set(fields.map(\.name)) == ["cmd", "publishedid", "customerid", "fmt", "videokbrate", "e", "h"],
              fields.count == 7, fields.allSatisfy({ $0.value?.isEmpty == false }),
              let asset = fields.first(where: { $0.name == "publishedid" })?.value, Self.isLibraryKey(asset),
              let rate = fields.first(where: { $0.name == "videokbrate" })?.value,
              let bitrate = Int(rate), (1...100_000).contains(bitrate),
              let media = Media, !media.isEmpty,
              media.allSatisfy({ rendition in
                  guard let parts = rendition.Part, parts.count == 1, let part = parts.first,
                        part.file == nil, part.exists != false, part.accessible != false,
                        let path = part.key?.split(separator: "?").first else { return false }
                  return path == "/services/iva/assets/\(asset)/video.mp4" && rendition.videoCodec != nil
              }) else { return nil }
        return (asset, url, bitrate)
    }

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
        guard hasLibraryKey, let media = Media, !media.isEmpty else { return false }
        if !isServerClip {
            if promotion != nil { return true }
            // A Plex Pass trailer is a PMS metadata item, not a playable file.
            // Its IVA path identifies the asset but must never be requested directly.
            guard type == "clip", subtype == "trailer", extraType == 1,
                  guid?.hasPrefix("iva://") == true, key != nil else { return false }
            return media.allSatisfy { rendition in
                guard let parts = rendition.Part, parts.count == 1, let part = parts.first,
                      part.file == nil, part.exists != false, part.accessible != false,
                      let path = part.key.flatMap({ URLComponents(string: $0) }),
                      path.scheme == nil, path.host == nil, path.fragment == nil,
                      path.percentEncodedPath.wholeMatch(of: #//services/iva/assets/[0-9]+/video\.mp4/#) != nil
                else { return false }
                return rendition.videoCodec != nil
            }
        }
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

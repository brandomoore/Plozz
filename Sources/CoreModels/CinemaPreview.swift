import Foundation

extension PlaybackRequest {
    package mutating func configureCinemaPreview(isTrailer: Bool, startPosition: TimeInterval) {
        self.startPosition = startPosition
        suppressOrdinaryWatchReporting = true
        item.isExtra = true
        item.isTrailer = isTrailer
        chapters = []
    }
}

/// The playable file and the title it advertises have different identities.
/// A server bumper may have neither a trailer classification nor a parent.
public struct CinemaPreview: Sendable {
    public var clip: MediaItem
    public var advertised: MediaItem?
    public var isTrailer: Bool
    /// A provider-verified promotion, not a library extra. Queue item IDs can
    /// change on every play, so history uses the stable asset instead.
    public var promotionalAssetID: String?
    public var historyID: String { promotionalAssetID ?? clip.id }

    /// Only a deliberate trailing movie tag opts a standalone clip into metadata lookup.
    public static func folderMovieID(in title: String) -> Int? {
        let name = title.hasSuffix("]") ? title : (title as NSString).deletingPathExtension
        let parts = name.lowercased().components(separatedBy: "[tmdb-")
        guard parts.count == 2, parts[1].last == "]" else { return nil }
        let digits = parts[1].dropLast()
        guard let id = Int(digits), id > 0, String(id) == digits else { return nil }
        return id
    }

    public init(clip: MediaItem, advertised: MediaItem? = nil, isTrailer: Bool = false, promotionalAssetID: String? = nil) {
        self.clip = clip
        self.advertised = advertised
        self.isTrailer = isTrailer
        self.promotionalAssetID = promotionalAssetID
    }
}

import Foundation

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

    public init(clip: MediaItem, advertised: MediaItem? = nil, isTrailer: Bool = false, promotionalAssetID: String? = nil) {
        self.clip = clip
        self.advertised = advertised
        self.isTrailer = isTrailer
        self.promotionalAssetID = promotionalAssetID
    }
}

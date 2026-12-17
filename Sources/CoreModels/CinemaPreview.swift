import Foundation

/// The playable file and the title it advertises have different identities.
/// A server bumper may have neither a trailer classification nor a parent.
public struct CinemaPreview: Sendable {
    public var clip: MediaItem
    public var advertised: MediaItem?
    public var isTrailer: Bool

    public init(clip: MediaItem, advertised: MediaItem? = nil, isTrailer: Bool = false) {
        self.clip = clip
        self.advertised = advertised
        self.isTrailer = isTrailer
    }
}

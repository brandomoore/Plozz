import Foundation

public struct OfflinePlaybackAsset: Sendable {
    public let fileURL: URL
    public let subtitleTracks: [MediaTrack]
    public let metadata: MediaSourceMetadata?
    public let duration: TimeInterval?

    public init(fileURL: URL, subtitleTracks: [MediaTrack] = [], metadata: MediaSourceMetadata? = nil, duration: TimeInterval? = nil) {
        self.fileURL = fileURL
        self.subtitleTracks = subtitleTracks
        self.metadata = metadata
        self.duration = duration
    }
}

public protocol OfflinePlaybackResolving: Sendable {
    /// A manual server choice permits only the original file for that account, item and version
    /// in the active profile, not a reduced or cross-server download.
    func localPlaybackURL(for item: MediaItem, versionID: String?) async -> URL?
    /// Resolve sidecars with the file so a download finishing between lookups cannot substitute
    /// another version's metadata.
    func localPlaybackAsset(for item: MediaItem, versionID: String?) async -> OfflinePlaybackAsset?
    func localSubtitleTracks(for item: MediaItem, versionID: String?) async -> [MediaTrack]
    func localPlaybackMetadata(for item: MediaItem, versionID: String?) async -> MediaSourceMetadata?
}

public extension OfflinePlaybackResolving {
    func localPlaybackAsset(for item: MediaItem, versionID: String?) async -> OfflinePlaybackAsset? {
        guard let url = await localPlaybackURL(for: item, versionID: versionID) else { return nil }
        return await OfflinePlaybackAsset(
            fileURL: url,
            subtitleTracks: localSubtitleTracks(for: item, versionID: versionID),
            metadata: localPlaybackMetadata(for: item, versionID: versionID)
        )
    }

    func localSubtitleTracks(for item: MediaItem, versionID: String?) async -> [MediaTrack] { [] }
    func localPlaybackMetadata(for item: MediaItem, versionID: String?) async -> MediaSourceMetadata? { nil }

    func localPlaybackURL(for item: MediaItem) async -> URL? {
        await localPlaybackURL(for: item, versionID: nil)
    }
}

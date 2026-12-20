import Foundation

package enum MusicCopy {
    package static let songs: LocalizedStringResource = "Songs"
    package static let playbackFailed: LocalizedStringResource = "Couldn’t play this song."

    package static func songCount(_ count: Int) -> LocalizedStringResource {
        "^[\(count) song](inflect: true)"
    }
}

// MARK: - Music domain models (additive, non-breaking)
//
// These value types model a music library's Artist → Album → Track hierarchy
// (plus flat Playlists and Genres). They are intentionally *separate* from
// `MediaItem`/`MediaItemKind`, which stay video-shaped (movie/series/episode):
// overloading those would force every existing `switch item.kind` in the video
// features to grow audio cases. Keeping music in its own types means video-only
// code paths are untouched.
//
// See `docs/music-library-proposal.md` and `MusicProvider.swift`.

/// A reference to one backend's copy of a music item: which account hosts it and
/// that backend's own item id. The unified library groups duplicate releases
/// across servers (Plex + Jellyfin, up to many libraries) and keeps **every**
/// contributing source here, so a future "play the best of N servers" selection
/// is a value read off this set — not a re-architecture.
public struct MusicSourceRef: Codable, Hashable, Sendable {
    public var accountID: String
    public var itemID: String

    public init(accountID: String, itemID: String) {
        self.accountID = accountID
        self.itemID = itemID
    }
}

/// The kind of a music-library node. Deliberately distinct from `MediaItemKind`
/// so the video model never has to learn about audio.
public enum MusicItemKind: String, Codable, Sendable, CaseIterable {
    case artist
    case album
    case track
    case playlist
    case genre
}

/// Retain the native music identity and action instead of routing audio through video results.
public enum MusicSearchHit: Hashable, Identifiable, Sendable {
    case artist(MusicArtist)
    case album(MusicAlbum)
    case track(MusicTrack)
    case playlist(MusicPlaylist)

    public var id: String {
        switch self {
        case .artist(let artist): MusicIdentity.key(for: artist)
        case .album(let album): MusicIdentity.key(for: album)
        case .track(let track): MusicIdentity.key(for: track)
        case .playlist(let playlist): MusicIdentity.key(for: playlist)
        }
    }

    public var title: String {  // l10n:content — provider-supplied music title or artist name
        switch self {
        case .artist(let artist): artist.name
        case .album(let album): album.title
        case .track(let track): track.title
        case .playlist(let playlist): playlist.title
        }
    }

    public var accountID: String? {
        switch self {
        case .artist(let artist): artist.sourceAccountID
        case .album(let album): album.sourceAccountID
        case .track(let track): track.sourceAccountID
        case .playlist(let playlist): playlist.sourceAccountID
        }
    }
}

/// A recording artist (Jellyfin `MusicArtist`, Plex grandparent `artist`).
public struct MusicArtist: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var artworkURL: URL?
    /// Number of albums by this artist, if the backend reports it.
    public var albumCount: Int?
    public var genres: [String]
    /// The owning `Account.id`, stamped by the aggregator when music from several
    /// providers is merged. `nil` for items returned directly by one provider.
    public var sourceAccountID: String?
    /// Every backend copy of this artist after a cross-server de-dup merge.
    /// Empty until merged; the merge fills it with one ref per contributing
    /// library so the combined library knows where else this artist lives.
    public var sources: [MusicSourceRef]

    public init(
        id: String,
        name: String,
        artworkURL: URL? = nil,
        albumCount: Int? = nil,
        genres: [String] = [],
        sourceAccountID: String? = nil,
        sources: [MusicSourceRef] = []
    ) {
        self.id = id
        self.name = name
        self.artworkURL = artworkURL
        self.albumCount = albumCount
        self.genres = genres
        self.sourceAccountID = sourceAccountID
        self.sources = sources
    }

    /// Returns a copy tagged as belonging to `accountID`.
    public func taggingSource(_ accountID: String) -> MusicArtist {
        var copy = self
        copy.sourceAccountID = accountID
        return copy
    }
}

/// An album (Jellyfin `MusicAlbum`, Plex parent `album`).
public struct MusicAlbum: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String  // l10n:content — album title from the server
    public var artistName: String?
    public var artistID: String?
    public var year: Int?
    public var artworkURL: URL?
    public var trackCount: Int?
    /// Total runtime of the album in seconds, if known.
    public var totalDuration: TimeInterval?
    public var genres: [String]
    public var sourceAccountID: String?
    /// When the user last played this album, if the backend reports it. Powers a
    /// provider-agnostic "Recently Played" ordering that merge-sorts correctly
    /// across many libraries instead of trusting any one server's local order.
    public var lastPlayedAt: Date?
    /// Every backend copy of this album after a cross-server de-dup merge.
    public var sources: [MusicSourceRef]

    public init(
        id: String,
        title: String,  // l10n:content — album title from the server
        artistName: String? = nil,
        artistID: String? = nil,
        year: Int? = nil,
        artworkURL: URL? = nil,
        trackCount: Int? = nil,
        totalDuration: TimeInterval? = nil,
        genres: [String] = [],
        sourceAccountID: String? = nil,
        lastPlayedAt: Date? = nil,
        sources: [MusicSourceRef] = []
    ) {
        self.id = id
        self.title = title
        self.artistName = artistName
        self.artistID = artistID
        self.year = year
        self.artworkURL = artworkURL
        self.trackCount = trackCount
        self.totalDuration = totalDuration
        self.genres = genres
        self.sourceAccountID = sourceAccountID
        self.lastPlayedAt = lastPlayedAt
        self.sources = sources
    }

    public func taggingSource(_ accountID: String) -> MusicAlbum {
        var copy = self
        copy.sourceAccountID = accountID
        return copy
    }
}

/// A single playable audio track (Jellyfin `Audio`, Plex leaf `track`).
public struct MusicTrack: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    /// Playlist occurrence identity, separate from the provider's playable `id`.
    /// Assigned when a playlist is loaded so repeated songs remain distinct.
    public var playlistEntryID: String?
    public var title: String  // l10n:content — track title from the server
    public var albumTitle: String?
    public var albumID: String?
    public var artistName: String?
    public var artistID: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    /// Track runtime in seconds, if known.
    public var duration: TimeInterval?
    public var artworkURL: URL?
    public var sourceAccountID: String?
    /// When the user last played this track, if the backend reports it. Powers
    /// the unified "Recently Played" rail that merge-sorts songs and albums by
    /// real play recency across every library, instead of any one server's order.
    public var lastPlayedAt: Date?

    public init(
        id: String,
        title: String,  // l10n:content — track title from the server
        albumTitle: String? = nil,
        albumID: String? = nil,
        artistName: String? = nil,
        artistID: String? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        duration: TimeInterval? = nil,
        artworkURL: URL? = nil,
        sourceAccountID: String? = nil,
        lastPlayedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.albumTitle = albumTitle
        self.albumID = albumID
        self.artistName = artistName
        self.artistID = artistID
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.duration = duration
        self.artworkURL = artworkURL
        self.sourceAccountID = sourceAccountID
        self.lastPlayedAt = lastPlayedAt
    }

    public func taggingSource(_ accountID: String) -> MusicTrack {
        var copy = self
        copy.sourceAccountID = accountID
        return copy
    }

    public func isSameQueueEntry(as other: MusicTrack) -> Bool {
        id == other.id && sourceAccountID == other.sourceAccountID
            && playlistEntryID == other.playlistEntryID
    }

    public var linkedAlbum: MusicAlbum? {
        guard let albumID, !albumID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return MusicAlbum(id: albumID, title: albumTitle ?? title, artistName: artistName, artistID: artistID,
                          artworkURL: artworkURL, sourceAccountID: sourceAccountID)
    }

    public var linkedArtist: MusicArtist? {
        guard let artistID, !artistID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return MusicArtist(id: artistID, name: artistName ?? "", sourceAccountID: sourceAccountID)
    }

    /// A human-friendly subtitle line, e.g. `Artist · Album`.
    public var subtitle: String? {  // l10n:content — composed from artist/album content, not copy
        switch (artistName, albumTitle) {
        case let (artist?, album?): return "\(artist) · \(album)"
        case let (artist?, nil): return artist
        case let (nil, album?): return album
        default: return nil
        }
    }
}

/// One entry in the unified "Recently Played" rail: either a whole album or a
/// single song. Lets the rail interleave songs and albums ordered by real play
/// recency. Codable so it persists in the landing cache snapshot.
public enum RecentlyPlayedItem: Codable, Hashable, Identifiable, Sendable {
    case album(MusicAlbum)
    case track(MusicTrack)
    case playlist(MusicPlaylist)

    /// Stable, type-prefixed identity for `ForEach` (an album, a track and a
    /// playlist can never collide even if their backend ids coincide).
    public var id: String {
        switch self {
        case let .album(album): return "album:\(album.id)"
        case let .track(track): return "track:\(track.id)"
        case let .playlist(playlist): return "playlist:\(playlist.id)"
        }
    }

    /// Real last-played timestamp used to merge-sort the mixed rail.
    public var lastPlayedAt: Date? {
        switch self {
        case let .album(album): return album.lastPlayedAt
        case let .track(track): return track.lastPlayedAt
        case let .playlist(playlist): return playlist.lastPlayedAt
        }
    }
}

/// A user playlist of tracks.
public struct MusicPlaylist: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String  // l10n:content — playlist title (user- or server-named)
    public var artworkURL: URL?
    public var trackCount: Int?
    public var totalDuration: TimeInterval?
    public var sourceAccountID: String?
    /// Real last-played timestamp (backend `DatePlayed`/`lastViewedAt`), used to
    /// place the playlist in the unified "Recently Played" rail. `nil` for
    /// never-played playlists (which are excluded from that rail).
    public var lastPlayedAt: Date?
    /// Every backend copy of this playlist after a cross-server de-dup merge.
    public var sources: [MusicSourceRef]

    public init(
        id: String,
        title: String,  // l10n:content — playlist title (user- or server-named)
        artworkURL: URL? = nil,
        trackCount: Int? = nil,
        totalDuration: TimeInterval? = nil,
        sourceAccountID: String? = nil,
        lastPlayedAt: Date? = nil,
        sources: [MusicSourceRef] = []
    ) {
        self.id = id
        self.title = title
        self.artworkURL = artworkURL
        self.trackCount = trackCount
        self.totalDuration = totalDuration
        self.sourceAccountID = sourceAccountID
        self.lastPlayedAt = lastPlayedAt
        self.sources = sources
    }

    public func taggingSource(_ accountID: String) -> MusicPlaylist {
        var copy = self
        copy.sourceAccountID = accountID
        return copy
    }
}

/// A music genre used to filter artists/albums.
public struct MusicGenre: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var sourceAccountID: String?
    /// Every backend copy of this genre after a cross-server de-dup merge.
    public var sources: [MusicSourceRef]

    public init(id: String, name: String, sourceAccountID: String? = nil, sources: [MusicSourceRef] = []) {
        self.id = id
        self.name = name
        self.sourceAccountID = sourceAccountID
        self.sources = sources
    }

    public func taggingSource(_ accountID: String) -> MusicGenre {
        var copy = self
        copy.sourceAccountID = accountID
        return copy
    }
}

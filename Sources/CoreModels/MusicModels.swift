import Foundation

package enum MusicCopy {
    package static let songs: LocalizedStringResource = "Songs"
    package static let playbackFailed: LocalizedStringResource = "Couldn’t play this song."

    package static func songCount(_ count: Int) -> LocalizedStringResource {
        "^[\(count) song](inflect: true)"
    }
}

// MARK: - Music domain models (additive, non-breaking)

public struct MusicSourceRef: Codable, Hashable, Sendable {
    public var accountID: String
    public var itemID: String

    public init(accountID: String, itemID: String) {
        self.accountID = accountID
        self.itemID = itemID
    }
}

public enum MusicItemKind: String, Codable, Sendable, CaseIterable {
    case artist
    case album
    case track
    case playlist
    case genre
}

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

public struct MusicArtist: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var artworkURL: URL?
    public var albumCount: Int?
    public var genres: [String]
    public var sourceAccountID: String?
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

    public func taggingSource(_ accountID: String) -> MusicArtist {
        var copy = self
        copy.sourceAccountID = accountID
        return copy
    }
}

public struct MusicAlbum: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String  // l10n:content — album title from the server
    public var artistName: String?
    public var artistID: String?
    public var year: Int?
    public var artworkURL: URL?
    public var trackCount: Int?
    public var totalDuration: TimeInterval?
    public var genres: [String]
    public var sourceAccountID: String?
    public var lastPlayedAt: Date?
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

public struct MusicTrack: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var playlistEntryID: String?
    public var title: String  // l10n:content — track title from the server
    public var albumTitle: String?
    public var albumID: String?
    public var artistName: String?
    public var artistID: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var duration: TimeInterval?
    public var artworkURL: URL?
    public var sourceAccountID: String?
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

    public var subtitle: String? {  // l10n:content — composed from artist/album content, not copy
        switch (artistName, albumTitle) {
        case let (artist?, album?): return "\(artist) · \(album)"
        case let (artist?, nil): return artist
        case let (nil, album?): return album
        default: return nil
        }
    }
}

public enum RecentlyPlayedItem: Codable, Hashable, Identifiable, Sendable {
    case album(MusicAlbum)
    case track(MusicTrack)
    case playlist(MusicPlaylist)

    public var id: String {
        switch self {
        case let .album(album): return "album:\(album.id)"
        case let .track(track): return "track:\(track.id)"
        case let .playlist(playlist): return "playlist:\(playlist.id)"
        }
    }

    public var lastPlayedAt: Date? {
        switch self {
        case let .album(album): return album.lastPlayedAt
        case let .track(track): return track.lastPlayedAt
        case let .playlist(playlist): return playlist.lastPlayedAt
        }
    }
}

public struct MusicPlaylist: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String  // l10n:content — playlist title (user- or server-named)
    public var artworkURL: URL?
    public var trackCount: Int?
    public var totalDuration: TimeInterval?
    public var sourceAccountID: String?
    public var lastPlayedAt: Date?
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

public struct MusicGenre: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var sourceAccountID: String?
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

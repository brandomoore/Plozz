import Foundation
import os

// MARK: - Optional music capability (additive, non-breaking)

/// A nil library selection includes all music libraries; an empty selection includes none.
public protocol MusicSearchProvider: MusicProvider {
    func searchMusic(query: String, limit: Int, libraryIDs: [String]?) async throws -> MusicPage
}

public protocol MusicProvider: Sendable {
    // MARK: Music library browsing

    func musicLibraries() async throws -> [MediaLibrary]

    func musicItems(in containerID: String, kind: MusicItemKind, page: PageRequest) async throws -> MusicPage

    func musicItems(in containerID: String, kind: MusicItemKind, page: PageRequest, libraryIDs: [String]?) async throws -> MusicPage

    func recentlyPlayed(limit: Int) async throws -> [MusicAlbum]

    func recentlyPlayed(limit: Int, libraryIDs: [String]?) async throws -> [MusicAlbum]

    func recentlyPlayedTracks(limit: Int) async throws -> [MusicTrack]

    func recentlyPlayedTracks(limit: Int, libraryIDs: [String]?) async throws -> [MusicTrack]

    func recentlyPlayedPlaylists(limit: Int) async throws -> [MusicPlaylist]

    func recentlyPlayedPlaylists(limit: Int, libraryIDs: [String]?) async throws -> [MusicPlaylist]

    func searchMusic(_ term: String, in libraryID: String, kind: MusicItemKind, page: PageRequest) async throws -> MusicPage
    func tracks(by artistID: String, in libraryID: String) async throws -> [MusicTrack]

    func artist(id: String) async throws -> MusicArtist

    func album(id: String) async throws -> MusicAlbum

    func tracks(in containerID: String) async throws -> [MusicTrack]

    // MARK: Music playback

    func audioPlaybackInfo(for trackID: String, queueContext: [String]?) async throws -> AudioPlaybackRequest

    // MARK: Lyrics

    func lyrics(for trackID: String) async throws -> Lyrics?

    // MARK: Images

    func musicImageURL(id: String, maxWidth: Int?) -> URL?
}

package extension MusicProvider {
    func musicHistory<Item>(in libraries: [String], fetch: (String) async throws -> [Item]) async throws -> [Item] {
        var items: [Item] = []
        var failure: AppError?
        for library in libraries {
            try Task.checkCancellation()
            do {
                items += try await fetch(library)
            } catch let error as AppError where !error.interruptsAccountReads && !error.deniesLibraryAccess {
                failure = failure ?? error
            }
        }
        if let failure {
            if items.isEmpty { throw failure }
            Logger(subsystem: "com.plozz.app", category: "discovery")
                .error("Music history unavailable for part of the library selection")
        }
        return items
    }
}

// MARK: - Optional capability defaults
public extension MediaProvider {
    /// Plex timeline updates alone do not record a listen. Other servers count playback
    /// reports, so an extra submission counts twice.
    func recordCompletedMusicPlay(_ progress: PlaybackProgress, event: PlaybackEvent) async throws -> Bool {
        guard kind == .plex, event == .stop, let writer = self as? any WatchStateProviding,
              let duration = progress.durationSeconds, duration.isFinite, duration > 0,
              progress.positionSeconds.isFinite, progress.positionSeconds >= duration * 0.8 else { return false }
        try await writer.setPlayed(true, itemID: progress.itemID)
        return true
    }
}

public extension MusicProvider {
    func searchMusic(_ term: String, in libraryID: String, kind: MusicItemKind, page: PageRequest) async throws -> MusicPage {
        throw AppError.notFound
    }

    func tracks(by artistID: String, in libraryID: String) async throws -> [MusicTrack] {
        guard !artistID.isEmpty, !libraryID.isEmpty else { throw AppError.accessRestricted }
        var songs: [MusicTrack] = []
        var seen = Set<String>()
        while true {
            try Task.checkCancellation()
            let albums = try await musicItems(in: artistID, kind: .album,
                                              page: .init(startIndex: seen.count, limit: 100), libraryIDs: [libraryID])
            for album in albums.albums {
                try Task.checkCancellation()
                guard !album.id.isEmpty, seen.insert(album.id).inserted else { throw AppError.invalidResponse }
                songs += try await tracks(in: album.id)
            }
            if !albums.hasMore { return songs }
            guard !albums.albums.isEmpty else { throw AppError.invalidResponse }
        }
    }

    func artist(id: String) async throws -> MusicArtist {
        MusicArtist(id: id, name: "")
    }

    func album(id: String) async throws -> MusicAlbum {
        MusicAlbum(id: id, title: "")
    }

    func tracks(in containerID: String) async throws -> [MusicTrack] { [] }

    func lyrics(for trackID: String) async throws -> Lyrics? { nil }

    func recentlyPlayed(limit: Int) async throws -> [MusicAlbum] { [] }

    func musicItems(in containerID: String, kind: MusicItemKind, page: PageRequest, libraryIDs: [String]?) async throws -> MusicPage {
        try await musicItems(in: containerID, kind: kind, page: page)
    }

    func recentlyPlayed(limit: Int, libraryIDs: [String]?) async throws -> [MusicAlbum] {
        try await recentlyPlayed(limit: limit)
    }

    func recentlyPlayedTracks(limit: Int) async throws -> [MusicTrack] { [] }

    func recentlyPlayedTracks(limit: Int, libraryIDs: [String]?) async throws -> [MusicTrack] {
        try await recentlyPlayedTracks(limit: limit)
    }

    func recentlyPlayedPlaylists(limit: Int) async throws -> [MusicPlaylist] { [] }

    func recentlyPlayedPlaylists(limit: Int, libraryIDs: [String]?) async throws -> [MusicPlaylist] {
        try await recentlyPlayedPlaylists(limit: limit)
    }

    func musicImageURL(id: String, maxWidth: Int?) -> URL? { nil }
}

public struct MusicPage: Equatable, Sendable {
    public var artists: [MusicArtist]
    public var albums: [MusicAlbum]
    public var tracks: [MusicTrack]
    public var playlists: [MusicPlaylist]
    public var genres: [MusicGenre]
    public var startIndex: Int
    public var totalCount: Int

    public init(
        artists: [MusicArtist] = [],
        albums: [MusicAlbum] = [],
        tracks: [MusicTrack] = [],
        playlists: [MusicPlaylist] = [],
        genres: [MusicGenre] = [],
        startIndex: Int = 0,
        totalCount: Int = 0
    ) {
        self.artists = artists
        self.albums = albums
        self.tracks = tracks
        self.playlists = playlists
        self.genres = genres
        self.startIndex = startIndex
        self.totalCount = totalCount
    }

    public var count: Int {
        artists.count + albums.count + tracks.count + playlists.count + genres.count
    }

    public var endIndex: Int { startIndex + count }

    public var hasMore: Bool { endIndex < totalCount }
}

package enum NativeMusicFormat {
    package static let enhancedAC3Codecs = ["eac3", "ec3", "ec-3", "e-ac-3"]
    package static let enhancedAC3Containers = ["eac3", "ec3"]
    package static let mp4Containers = ["m4a", "m4b", "mp4"]

    package static func codec(_ value: String?, container: String?) -> String? {
        if let token = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !token.isEmpty {
            return enhancedAC3Codecs.contains(token) ? "eac3" : token
        }
        guard let container else { return nil }
        if enhancedAC3Containers.contains(container) { return "eac3" }
        return container == "flac" ? "flac" : nil
    }
}

public struct PlaybackQuality: Hashable, Sendable {
    public enum DetectedFormat: Hashable, Sendable {
        case atmos
        case lossless
        case codec(String)
    }

    public package(set) var detectedFormat: DetectedFormat?

    public var isDirectPlay: Bool
    public var codec: String?
    public var container: String?
    public var bitrate: Int?
    public var sampleRate: Int?
    public var bitDepth: Int?
    public var channels: Int?
    public var transcodeCodec: String?

    public init(
        isDirectPlay: Bool,
        codec: String? = nil,
        container: String? = nil,
        bitrate: Int? = nil,
        sampleRate: Int? = nil,
        bitDepth: Int? = nil,
        channels: Int? = nil,
        transcodeCodec: String? = nil
    ) {
        self.isDirectPlay = isDirectPlay
        self.codec = codec
        self.container = container
        self.bitrate = bitrate
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.channels = channels
        self.transcodeCodec = transcodeCodec
    }

    private static let losslessCodecs: Set<String> = [
        "flac", "alac", "wav", "pcm", "lpcm", "aiff", "aif", "ape", "wavpack", "tak", "tta"
    ]

    public var isLossless: Bool {
        guard isDirectPlay, let codec else { return false }
        return Self.losslessCodecs.contains(codec.lowercased())
    }

    public var headline: LocalizedStringResource {
        if !isDirectPlay {
            return LocalizedStringResource(
                "playbackQuality.transcoding",
                defaultValue: "Transcoding",
                comment: "Audio quality badge: the stream is being re-encoded/reduced."
            )
        }
        return isLossless
            ? LocalizedStringResource(
                "playbackQuality.lossless",
                defaultValue: "Lossless",
                comment: "Audio quality badge: direct-play, no quality lost."
            )
            : LocalizedStringResource(
                "playbackQuality.original",
                defaultValue: "Original",
                comment: "Audio quality badge: direct-play lossy source, not further degraded."
            )
    }

    public var detail: String? {  // l10n:content — codec/technical facts + hand-built unit formatting, not copy
        let label = (isDirectPlay ? codec : transcodeCodec)?.uppercased()
        var parts: [String] = []

        if let bitDepth, isDirectPlay {
            if let sampleRate {
                parts.append("\(bitDepth)-bit/\(Self.sampleRateString(sampleRate))")
            } else {
                parts.append("\(bitDepth)-bit")
            }
        } else if let sampleRate, isDirectPlay {
            parts.append(Self.sampleRateString(sampleRate))
        }

        if let bitrate, bitrate > 0 {
            if !isLossless || parts.isEmpty {
                parts.append("\(bitrate / 1000) kbps")
            }
        }

        let suffix = parts.joined(separator: " · ")
        switch (label, suffix.isEmpty) {
        case let (label?, false): return "\(label) · \(suffix)"
        case let (label?, true): return label
        case (nil, false): return suffix
        case (nil, true): return nil
        }
    }

    private static func sampleRateString(_ hz: Int) -> String {
        let khz = Double(hz) / 1000
        if khz == khz.rounded() {
            return "\(Int(khz))kHz"
        }
        return String(format: "%.1fkHz", khz)
    }
}

public struct AudioPlaybackRequest: Hashable, Sendable {
    public var track: MusicTrack
    /// Keep credentials out of the audio request and resolve them only when AVPlayer needs the
    /// source.
    public var playbackSource: PlaybackSource
    public var streamURL: URL? { playbackSource.publicURL }
    public var playSessionID: String?
    public var queue: [MusicTrack]
    public var queueIndex: Int
    public var startPosition: TimeInterval
    public var isTranscoding: Bool
    public var quality: PlaybackQuality?

    public init(
        track: MusicTrack,
        playbackSource: PlaybackSource,
        playSessionID: String? = nil,
        queue: [MusicTrack]? = nil,
        queueIndex: Int = 0,
        startPosition: TimeInterval = 0,
        isTranscoding: Bool = false,
        quality: PlaybackQuality? = nil
    ) {
        self.track = track
        self.playbackSource = playbackSource
        self.playSessionID = playSessionID
        self.queue = queue ?? [track]
        self.queueIndex = queueIndex
        self.startPosition = startPosition
        self.isTranscoding = isTranscoding
        self.quality = quality
    }
}

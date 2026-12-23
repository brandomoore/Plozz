import Foundation
import CoreModels
import CoreNetworking

// MARK: - Plex music support (additive, opt-in capability)
//
// `PlexProvider` already conforms to `MediaProvider` (video). This file adds the
// *optional* `MusicProvider` capability as a pure extension — nothing in the
// video path changes. Feature code detects support via `provider as? MusicProvider`
// and the conditional Music tab only appears when `musicLibraries()` is non-empty,
// so video-only Plex users see no change.
//
// ## Plex music model
// A Plex music library is a section of `type == "artist"`. Within it the
// hierarchy is artist (type 8) → album (type 9) → track (type 10). Albums of an
// artist and tracks of an album are the node's `/children`. Audio playlists are
// account-level (`/playlists?playlistType=audio`).
//
// ## Container convention for `musicItems(in:kind:page:)`
// An **empty** `containerID` performs a global, paged query across *all* of the
// user's music sections (what the landing/grids want). A non-empty `containerID`
// scopes the query: for `.album` it is an **artist** ratingKey (the artist
// detail's "albums by this artist"); for `.track` it is the **album** ratingKey.
extension PlexProvider: MusicSearchProvider {

    /// Plex content-`type` codes for the music hierarchy.
    private enum PlexMusicType {
        static let artist = 8
        static let album = 9
        static let track = 10
    }

    private static let artworkWidth = 500

    // MARK: Libraries

    public func musicLibraries() async throws -> [MediaLibrary] {
        try await musicSectionDirectories().map { dir in
            MediaLibrary(
                id: dir.key ?? "",
                title: dir.title ?? "Music",
                kind: .folder,
                imageURL: client.imageURL(path: dir.thumb ?? dir.composite ?? dir.art, maxWidth: 400)
            )
        }
    }

    // MARK: Search

    public func searchMusic(query: String, limit: Int, libraryIDs: [String]?) async throws -> MusicPage {
        try Task.checkCancellation()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let budget = min(limit, 100)
        let allowed = libraryIDs.map { Set($0.filter { !$0.isEmpty }) }
        guard !term.isEmpty, budget > 0, allowed?.isEmpty != true else { return MusicPage() }

        func hubRows(_ hubs: [PlexHub]) -> [PlexMetadata] {
            hubs.flatMap { hub in
                (hub.Metadata ?? []) + (hub.Directory ?? []).compactMap(\.music)
            }
        }
        let rows: [PlexMetadata]
        if let hubs = try await client.searchHubs(query: term, limitPerHub: budget) {
            rows = hubRows(hubs)
        } else {
            let flat = try await client.search(query: term, limit: budget * 4)
            // PMS can reject punctuation in an indexed title and return an empty legacy page.
            let words = term.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
            if flat.isEmpty, !words.isEmpty, words != term {
                try Task.checkCancellation()
                let retry = try await client.searchHubs(query: words, limitPerHub: budget) ?? []
                let original = LibrarySearchQuery(term)
                rows = hubRows(retry).filter { original.matchesSpokenName($0.title ?? "") }
            } else {
                rows = flat
            }
        }
        try Task.checkCancellation()

        // sectionId only influences PMS ranking. Under a selection, require each
        // hit to prove its library, except for the user's account-wide audio lists.
        let visible = rows.filter { row in
            guard row.ratingKey?.isEmpty == false else { return false }
            if row.type == "playlist" { return row.playlistType == "audio" }
            guard let allowed else { return true }
            guard let section = row.librarySectionID, section > 0 else { return false }
            return allowed.contains(String(section))
        }
        func hits<T>(_ type: String, _ map: (PlexMetadata) -> T, artwork: WritableKeyPath<T, URL?>) -> [T] {
            visible.filter { $0.type == type }.prefix(budget).map { row in
                var item = map(row)
                item[keyPath: artwork] = SyncURLSanitizer.sanitize(item[keyPath: artwork])
                return item
            }
        }
        var page = MusicPage(
            artists: hits("artist", mapArtist, artwork: \.artworkURL),
            albums: hits("album", { row in
                var album = mapAlbum(row)
                // A sparse hub can omit the cover even when the album has one.
                if row.thumb?.isEmpty != false {
                    album.artworkURL = imageURL(itemID: album.id, kind: .primary, maxWidth: Self.artworkWidth)
                }
                return album
            }, artwork: \.artworkURL),
            tracks: hits("track", mapTrack, artwork: \.artworkURL),
            playlists: hits("playlist", mapPlaylist, artwork: \.artworkURL)
        )
        page.totalCount = page.count
        return page
    }

    // MARK: Paged browse

    public func searchMusic(_ term: String, in libraryID: String, kind: MusicItemKind, page: PageRequest) async throws -> MusicPage {
        guard !term.isEmpty, !libraryID.isEmpty, page.startIndex >= 0, page.limit > 0 else { throw AppError.invalidResponse }
        let type: Int
        switch kind {
        case .track: type = PlexMusicType.track
        case .album: type = PlexMusicType.album
        case .artist: type = PlexMusicType.artist
        case .playlist: return try await globalMusicItems(kind: kind, page: page, sectionFilter: [libraryID])
        case .genre: throw AppError.notFound
        }
        let container = try await client.musicSectionItems(sectionID: libraryID, type: type, start: page.startIndex,
                                                           size: page.limit, sort: page.sort, title: term)
        let items = container.Metadata ?? []
        guard container.librarySectionID.map({ String($0) == libraryID }) != false,
              items.allSatisfy({ item in
                  item.type == kind.rawValue && item.librarySectionID.map { String($0) == libraryID } != false
              }) else { throw AppError.invalidResponse }
        let total = container.totalSize ?? (page.startIndex + items.count)
        switch kind {
        case .track: return MusicPage(tracks: items.map(mapTrack), startIndex: page.startIndex, totalCount: total)
        case .album: return MusicPage(albums: items.map(mapAlbum), startIndex: page.startIndex, totalCount: total)
        case .artist: return MusicPage(artists: items.map(mapArtist), startIndex: page.startIndex, totalCount: total)
        default: throw AppError.invalidResponse
        }
    }

    public func musicItems(in containerID: String, kind: MusicItemKind, page: PageRequest) async throws -> MusicPage {
        if containerID.isEmpty {
            return try await globalMusicItems(kind: kind, page: page, sectionFilter: nil)
        }
        return try await scopedMusicItems(containerID: containerID, kind: kind)
    }

    public func musicItems(in containerID: String, kind: MusicItemKind, page: PageRequest, libraryIDs: [String]?) async throws -> MusicPage {
        // Library scope only applies to the whole-library (empty container) query;
        // a non-empty container is already an artist/album scope.
        guard containerID.isEmpty else {
            return try await scopedMusicItems(containerID: containerID, kind: kind)
        }
        return try await globalMusicItems(kind: kind, page: page, sectionFilter: libraryIDs)
    }

    private func globalMusicItems(kind: MusicItemKind, page: PageRequest, sectionFilter: [String]?) async throws -> MusicPage {
        switch kind {
        case .artist:
            let result = try await pagedMusic(type: PlexMusicType.artist, page: page, sectionFilter: sectionFilter)
            return MusicPage(
                artists: result.items.map(mapArtist(_:)),
                startIndex: page.startIndex,
                totalCount: result.total
            )
        case .album:
            let result = try await pagedMusic(type: PlexMusicType.album, page: page, sectionFilter: sectionFilter)
            return MusicPage(
                albums: result.items.map(mapAlbum(_:)),
                startIndex: page.startIndex,
                totalCount: result.total
            )
        case .track:
            let result = try await pagedMusic(type: PlexMusicType.track, page: page, sectionFilter: sectionFilter)
            return MusicPage(
                tracks: result.items.map(mapTrack(_:)),
                startIndex: page.startIndex,
                totalCount: result.total
            )
        case .playlist:
            // Playlists are account-level and small; return the whole set on the
            // first page and treat it as complete thereafter.
            guard page.startIndex == 0 else { return MusicPage(startIndex: page.startIndex, totalCount: 0) }
            let playlists = try await client.audioPlaylists().map(mapPlaylist(_:))
            return MusicPage(playlists: playlists, startIndex: 0, totalCount: playlists.count)
        case .genre:
            guard page.startIndex == 0 else { return MusicPage(startIndex: page.startIndex, totalCount: 0) }
            var genres: [MusicGenre] = []
            for section in try await musicSectionDirectories(sectionFilter: sectionFilter) {
                guard let sectionID = section.key else { continue }
                let dirs = (try? await client.musicGenres(sectionID: sectionID)) ?? []
                genres += dirs.compactMap { dir in
                    guard let key = dir.key, let title = dir.title else { return nil }
                    return MusicGenre(id: key, name: title)
                }
            }
            return MusicPage(genres: genres, startIndex: 0, totalCount: genres.count)
        }
    }

    private func scopedMusicItems(containerID: String, kind: MusicItemKind) async throws -> MusicPage {
        switch kind {
        case .album:
            // `containerID` is an artist ratingKey: its children are albums.
            let albums = try await client.children(ratingKey: containerID)
                .filter { $0.type == "album" }
                .map(mapAlbum(_:))
            return MusicPage(albums: albums, startIndex: 0, totalCount: albums.count)
        case .track:
            // `containerID` is an album ratingKey: its children are tracks.
            let tracks = try await client.children(ratingKey: containerID)
                .filter { $0.type == "track" }
                .map(mapTrack(_:))
            return MusicPage(tracks: tracks, startIndex: 0, totalCount: tracks.count)
        default:
            return MusicPage()
        }
    }

    // MARK: Recently played

    public func recentlyPlayed(limit: Int) async throws -> [MusicAlbum] {
        try await recentlyPlayed(limit: limit, sectionFilter: nil)
    }

    public func recentlyPlayed(limit: Int, libraryIDs: [String]?) async throws -> [MusicAlbum] {
        try await recentlyPlayed(limit: limit, sectionFilter: libraryIDs)
    }

    private func recentlyPlayed(limit: Int, sectionFilter: [String]?) async throws -> [MusicAlbum] {
        guard limit > 0 else { return [] }
        let sections = try await musicSectionDirectories(sectionFilter: sectionFilter).compactMap(\.key)
        guard !sections.isEmpty else { return [] }

        // Pull each section's most-recent albums, then merge-sort by real play
        // recency and take the head. Never-played albums (no `lastViewedAt`) are
        // dropped — Plex sorts them last but still returns them.
        let albums = try await musicHistory(in: sections) { sectionID in
            try await client.recentlyViewedAlbums(
                sectionID: sectionID,
                type: PlexMusicType.album,
                limit: limit
            )
                .filter { ($0.viewCount ?? 0) >= 1 && ($0.lastViewedAt ?? 0) > 0 }
                .map(mapAlbum(_:))
        }
        return Array(
            albums
                .sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
                .prefix(limit)
        )
    }

    public func recentlyPlayedTracks(limit: Int) async throws -> [MusicTrack] {
        try await recentlyPlayedTracks(limit: limit, sectionFilter: nil)
    }

    public func recentlyPlayedTracks(limit: Int, libraryIDs: [String]?) async throws -> [MusicTrack] {
        try await recentlyPlayedTracks(limit: limit, sectionFilter: libraryIDs)
    }

    private func recentlyPlayedTracks(limit: Int, sectionFilter: [String]?) async throws -> [MusicTrack] {
        guard limit > 0 else { return [] }
        let sections = try await musicSectionDirectories(sectionFilter: sectionFilter).compactMap(\.key)
        guard !sections.isEmpty else { return [] }

        let tracks = try await musicHistory(in: sections) { sectionID in
            try await client.recentlyViewedAlbums(
                sectionID: sectionID,
                type: PlexMusicType.track,
                limit: limit
            )
                .filter { ($0.viewCount ?? 0) >= 1 && ($0.lastViewedAt ?? 0) > 0 }
                .map(mapTrack(_:))
        }
        return Array(
            tracks
                .sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
                .prefix(limit)
        )
    }

    public func recentlyPlayedPlaylists(limit: Int) async throws -> [MusicPlaylist] {
        try await recentlyPlayedPlaylists(limit: limit, sectionFilter: nil)
    }

    public func recentlyPlayedPlaylists(limit: Int, libraryIDs: [String]?) async throws -> [MusicPlaylist] {
        try await recentlyPlayedPlaylists(limit: limit, sectionFilter: libraryIDs)
    }

    private func recentlyPlayedPlaylists(limit: Int, sectionFilter: [String]?) async throws -> [MusicPlaylist] {
        guard limit > 0 else { return [] }

        // Playlists are account-global in Plex (not under a music section), so the
        // library scope doesn't apply. Plex stamps a playlist's `lastViewedAt` /
        // `viewCount` when it's played, so keep only played playlists and sort by
        // real recency — the same rule the album/track rails use.
        let playlists = try await client.audioPlaylists()
        return Array(
            playlists
                .filter { ($0.viewCount ?? 0) >= 1 && ($0.lastViewedAt ?? 0) > 0 }
                .map(mapPlaylist(_:))
                .sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
                .prefix(limit)
        )
    }

    public func album(id: String) async throws -> MusicAlbum {
        mapAlbum(try await client.metadata(ratingKey: id))
    }

    public func tracks(in containerID: String) async throws -> [MusicTrack] {
        // Albums: tracks are the album's direct children, already in disc/track
        // order from the server.
        let children = (try? await client.children(ratingKey: containerID)) ?? []
        let albumTracks = children.filter { $0.type == "track" }
        if !albumTracks.isEmpty {
            return albumTracks.map(mapTrack(_:))
        }
        // Playlists: fall back to the playlist-items endpoint, which preserves
        // playlist order.
        let playlistTracks = (try? await client.playlistItems(ratingKey: containerID)) ?? []
        return playlistTracks.filter { $0.type == "track" }.map(mapTrack(_:))
    }

    // MARK: Playback

    public func audioPlaybackInfo(for trackID: String, queueContext: [String]?) async throws -> AudioPlaybackRequest {
        let detail = try await client.metadata(ratingKey: trackID)
        guard let media = detail.Media?.first, let part = media.Part?.first else {
            throw AppError.notFound
        }
        // A stable per-(device,item) session id ties a transcode stream to its
        // owner, deterministic so it's traceable and testable.
        let sessionID = "plozz-audio-\(session.deviceID)-\(trackID)"
        guard let resolved = client.audioPlaybackURL(
            ratingKey: trackID,
            media: media,
            part: part,
            sessionID: sessionID
        ) else {
            throw AppError.notFound
        }
        let track = mapTrack(detail)
        let quality = Self.playbackQuality(media: media, part: part, isTranscoding: resolved.isTranscoding)
        let locator = try authenticatedPlaybackLocator(
            itemID: trackID,
            mediaSourceID: media.id.map(String.init),
            url: resolved.url,
            deliveryMode: resolved.isTranscoding ? .serverTranscode : .directFile,
            purpose: .audioStream,
            playSessionID: resolved.isTranscoding ? sessionID : nil,
            formatHint: resolved.isTranscoding
                ? "mp3"
                : quality.container
        )
        return AudioPlaybackRequest(
            track: track,
            playbackSource: .authenticatedHTTP(locator),
            playSessionID: trackID,
            queue: [track],
            queueIndex: 0,
            startPosition: 0,
            isTranscoding: resolved.isTranscoding,
            quality: quality
        )
    }

    // MARK: Lyrics

    public func lyrics(for trackID: String) async throws -> Lyrics? {
        // A Plex track exposes lyrics as a `streamType == 4` stream on its media
        // part; its `key` fetches the (usually `.lrc`) file. We re-throw
        // transport-level failures (offline / DNS / timeout / expired session) so
        // the caller can retry later, and only return `nil` for a genuine
        // "this track has no lyrics" outcome from a reachable server.
        let detail: PlexMetadata
        do {
            detail = try await client.metadata(ratingKey: trackID)
        } catch let error as AppError where error.isTransportFailure {
            throw error
        } catch {
            return nil
        }
        guard let streams = detail.Media?.first?.Part?.first?.Stream,
              let lyricStream = streams.first(where: { $0.streamType == 4 }),
              let key = lyricStream.key else {
            return nil
        }
        let text: String?
        do {
            text = try await client.lyricsText(forStreamKey: key)
        } catch let error as AppError where error.isTransportFailure {
            throw error
        } catch {
            return nil
        }
        guard let text else { return nil }
        // Plex serves lyrics as either its own timed-JSON payload or an `.lrc`/
        // plain-text sidecar. `Lyrics(plexLyricsText:)` tries each parser in turn
        // — it must NOT sniff a leading `[` as JSON, because every real `.lrc`
        // file starts with `[` and that misrouting silently dropped LRC sidecars.
        guard let lyrics = Lyrics(plexLyricsText: text), !lyrics.isEmpty else { return nil }
        return lyrics.taggingSource(.plex)
    }

    /// Builds a `PlaybackQuality` from Plex media facts. Direct play reflects the
    /// source audio stream; a transcode is always Plex's progressive MP3 320 kbps
    /// music target (see `audioTranscodeURL`).
    private static func playbackQuality(media: PlexMedia, part: PlexPart, isTranscoding: Bool) -> PlaybackQuality {
        if isTranscoding {
            return PlaybackQuality(isDirectPlay: false, bitrate: 320_000, transcodeCodec: "mp3")
        }
        let audio = part.Stream?.first { $0.streamType == 2 }
        let container = PlexClient.musicContainer(media: media, part: part)
        let codec = NativeMusicFormat.codec(audio?.codec ?? media.audioCodec, container: container)
        let bitrate = (audio?.bitrate ?? media.bitrate).flatMap {
            (1...Int.max / 1000).contains($0) ? $0 * 1000 : nil
        }
        return PlaybackQuality(
            isDirectPlay: true,
            codec: codec,
            container: container,
            bitrate: bitrate,
            sampleRate: audio?.samplingRate,
            bitDepth: codec == "flac" ? audio?.bitDepth : nil,
            channels: audio?.channels ?? media.audioChannels
        )
    }

    // MARK: - Multi-section paging

    /// The directory entries for every music (`type == "artist"`) section,
    /// optionally restricted to a set of visible section IDs.
    private func musicSectionDirectories(sectionFilter: [String]? = nil) async throws -> [PlexDirectory] {
        let all = try await client.sections().filter { $0.type == "artist" && $0.key != nil }
        guard let sectionFilter, !sectionFilter.isEmpty else { return all }
        let allowed = Set(sectionFilter)
        return all.filter { $0.key.map(allowed.contains) ?? false }
    }

    /// Pages a music content `type` across the in-scope music sections as one
    /// virtual list. The overwhelmingly common single-section case is a single
    /// request; multiple music libraries are paged with a cumulative offset walk
    /// so the grid's pager sees a correct combined `totalCount`.
    private func pagedMusic(type: Int, page: PageRequest, sectionFilter: [String]?) async throws -> (items: [PlexMetadata], total: Int) {
        let sections = try await musicSectionDirectories(sectionFilter: sectionFilter).compactMap(\.key)
        guard !sections.isEmpty else { return ([], 0) }

        if sections.count == 1 {
            let container = try await client.musicSectionItems(
                sectionID: sections[0],
                type: type,
                start: page.startIndex,
                size: page.limit,
                sort: page.sort
            )
            let items = container.Metadata ?? []
            let total = container.totalSize ?? container.size ?? (page.startIndex + items.count)
            return (items, total)
        }

        // Multiple music libraries: probe each section's total (size=0 returns
        // `totalSize` with no payload), then fetch only the slice that overlaps
        // the requested window.
        var totals: [Int] = []
        for sectionID in sections {
            let probe = try await client.musicSectionItems(sectionID: sectionID, type: type, start: 0, size: 0, sort: page.sort)
            totals.append(probe.totalSize ?? probe.size ?? 0)
        }
        let grandTotal = totals.reduce(0, +)

        var collected: [PlexMetadata] = []
        var remaining = page.limit
        var globalStart = page.startIndex
        var offset = 0
        for (i, sectionID) in sections.enumerated() {
            if remaining <= 0 { break }
            let count = totals[i]
            if globalStart >= offset + count { offset += count; continue }
            let localStart = max(0, globalStart - offset)
            let take = min(remaining, count - localStart)
            if take > 0 {
                let container = try await client.musicSectionItems(sectionID: sectionID, type: type, start: localStart, size: take, sort: page.sort)
                collected += container.Metadata ?? []
                remaining -= take
                globalStart += take
            }
            offset += count
        }
        return (collected, grandTotal)
    }

    // MARK: - Mapping

    private func artwork(_ path: String?) -> URL? {
        client.imageURL(path: path, maxWidth: Self.artworkWidth)
    }

    private func mapArtist(_ dto: PlexMetadata) -> MusicArtist {
        MusicArtist(
            id: dto.ratingKey ?? "",
            name: dto.title ?? "Unknown Artist",
            artworkURL: artwork(dto.thumb),
            albumCount: dto.childCount,
            genres: (dto.Genre ?? []).compactMap(\.tag)
        )
    }

    private func mapAlbum(_ dto: PlexMetadata) -> MusicAlbum {
        MusicAlbum(
            id: dto.ratingKey ?? "",
            title: dto.title ?? "Unknown Album",
            artistName: dto.parentTitle ?? dto.grandparentTitle,
            artistID: dto.parentRatingKey,
            year: dto.year ?? dto.parentYear,
            artworkURL: artwork(dto.thumb ?? dto.parentThumb),
            trackCount: dto.leafCount,
            totalDuration: PlexTime.seconds(fromMilliseconds: dto.duration),
            genres: (dto.Genre ?? []).compactMap(\.tag),
            lastPlayedAt: dto.lastViewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        )
    }

    private func mapTrack(_ dto: PlexMetadata) -> MusicTrack {
        MusicTrack(
            id: dto.ratingKey ?? "",
            title: dto.title ?? "Unknown Track",
            albumTitle: dto.parentTitle,
            albumID: dto.parentRatingKey,
            artistName: dto.grandparentTitle ?? dto.originalTitle,
            artistID: dto.grandparentRatingKey,
            trackNumber: dto.index,
            discNumber: dto.parentIndex,
            duration: PlexTime.seconds(fromMilliseconds: dto.duration),
            artworkURL: artwork(dto.thumb ?? dto.parentThumb ?? dto.grandparentThumb),
            lastPlayedAt: dto.lastViewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        )
    }

    private func mapPlaylist(_ dto: PlexMetadata) -> MusicPlaylist {
        MusicPlaylist(
            id: dto.ratingKey ?? "",
            title: dto.title ?? "Playlist",
            artworkURL: artwork(dto.composite ?? dto.thumb),
            trackCount: dto.leafCount,
            totalDuration: PlexTime.seconds(fromMilliseconds: dto.duration),
            lastPlayedAt: dto.lastViewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        )
    }
}

extension PlexProvider: MusicFeedbackProviding {
    public var musicFeedbackKind: MusicFeedbackKind { .rating }

    public func musicFeedback(for trackID: String) async throws -> MusicFeedback {
        let detail = try await client.metadata(ratingKey: trackID)
        return .rating(detail.userRating.map { $0 / 2 })
    }

    public func setMusicFeedback(_ feedback: MusicFeedback, for trackID: String) async throws {
        guard case let .rating(stars) = feedback,
              stars.map({ $0.isFinite && (0...5).contains($0) }) ?? true else {
            throw AppError.invalidResponse
        }
        try await client.setMusicRating(stars.map { $0 * 2 }, ratingKey: trackID)
    }
}

// MARK: - Capability advertisement

extension PlexProvider: CapabilityReporting {
    /// Plex can serve both video and music libraries. The *presence* of a music
    /// library is still detected at runtime via `musicLibraries()`, so the Music
    /// tab stays hidden for accounts without one. `.remoteSubtitles` advertises
    /// the server-proxied on-demand subtitle search/download (OpenSubtitles.com).
    public var capabilities: ProviderCapability { [.video, .music, .remoteSubtitles, .libraryCollections, .videoPlaylists] }
}

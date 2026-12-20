import Foundation
import CoreModels
import CoreNetworking

extension JellyfinProvider: MusicFeedbackProviding {
    public var musicFeedbackKind: MusicFeedbackKind { .favorite }

    public func musicFeedback(for trackID: String) async throws -> MusicFeedback {
        let item = try await client.item(userID: session.userID, id: trackID)
        return .favorite(item.UserData?.IsFavorite ?? false)
    }

    public func setMusicFeedback(_ feedback: MusicFeedback, for trackID: String) async throws {
        guard case let .favorite(value) = feedback else { throw AppError.invalidResponse }
        try await client.setFavorite(value, userID: session.userID, itemID: trackID)
    }
}
// MARK: - Jellyfin music support (additive, opt-in capability)
//
// `JellyfinProvider` already conforms to `MediaProvider` (video). This file adds
// the *optional* `MusicProvider` capability as a pure extension — nothing in the
// video path changes. Feature code detects support via `provider as? MusicProvider`
// and the conditional Music tab only appears when `musicLibraries()` is non-empty,
// so video-only Jellyfin users see no change.
//
// ## Container convention for `musicItems(in:kind:page:)`
// To page artists/albums/playlists/genres across *all* of the user's music
// libraries (which is what the grids want), callers pass an **empty**
// `containerID` for a global, recursive query. A non-empty `containerID` scopes
// the query: for `.album` it is treated as a **performing-artist id** (the artist
// detail screen's "albums by this artist"); for `.track` it is the **album id**.
extension JellyfinProvider: MusicSearchProvider {

    // MARK: Libraries

    public func musicLibraries() async throws -> [MediaLibrary] {
        try await client.userViews(userID: session.userID)
            .filter { $0.CollectionType == "music" }
            .map { dto in
                MediaLibrary(
                    id: dto.Id,
                    title: dto.Name ?? "Music",
                    kind: .folder,
                    imageURL: client.imageURL(itemID: dto.Id, kind: .primary, maxWidth: 400)
                )
            }
    }

    // MARK: Search

    public func searchMusic(query: String, limit: Int, libraryIDs: [String]?) async throws -> MusicPage {
        try Task.checkCancellation()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let budget = min(limit, 100)
        let parents: [String?]
        if let libraryIDs {
            var seen = Set<String>()
            parents = libraryIDs.filter { !$0.isEmpty && seen.insert($0).inserted }
        } else {
            parents = [nil]
        }
        guard !term.isEmpty, budget > 0, !parents.isEmpty else { return MusicPage() }

        @Sendable func items(_ type: String, parent: String?) async throws -> [BaseItemDto] {
            let response = try await client.musicItems(
                userID: session.userID, parentID: parent, includeItemTypes: [type], recursive: true,
                startIndex: 0, limit: budget, sortBy: "SortName", sortOrder: "Ascending", searchTerm: term, includeTotal: false
            )
            return response.Items.filter { !$0.Id.isEmpty && $0.Type == type }
        }

        var artists: [[BaseItemDto]] = []
        var albums: [[BaseItemDto]] = []
        var tracks: [[BaseItemDto]] = []
        var audioLists: [BaseItemDto] = []
        for (index, parent) in parents.enumerated() {
            try Task.checkCancellation()
            try await withThrowingTaskGroup(of: (MusicItemKind, [BaseItemDto]).self) { group in
                group.addTask {
                    let page = try await client.artists(
                        userID: session.userID, parentID: parent, startIndex: 0, limit: budget, searchTerm: term, includeTotal: false
                    )
                    return (.artist, page.Items.filter { !$0.Id.isEmpty && $0.Type == "MusicArtist" })
                }
                group.addTask { (.album, try await items("MusicAlbum", parent: parent)) }
                group.addTask { (.track, try await items("Audio", parent: parent)) }
                if index == 0 {
                    // Playlists belong to the user, not to a music view.
                    group.addTask { (.playlist, try await items("Playlist", parent: nil)) }
                }
                // A failing lane must not hide a simultaneous access denial from global Search.
                var failure: Error?
                while let result = await group.nextResult() {
                    switch result {
                    case .success((.artist, let rows)): artists.append(rows)
                    case .success((.album, let rows)): albums.append(rows)
                    case .success((.track, let rows)): tracks.append(rows)
                    case .success((.playlist, let rows)):
                        audioLists = rows.filter { $0.MediaType?.caseInsensitiveCompare("Audio") == .orderedSame }
                    case .success((.genre, _)): throw AppError.invalidResponse
                    case .failure(let error):
                        if (error as? AppError)?.deniesLibraryAccess == true { throw error }
                        if failure == nil || (error as? AppError)?.interruptsAccountReads == true { failure = error }
                    }
                }
                try Task.checkCancellation()
                if let failure { throw failure }
            }
        }
        try Task.checkCancellation()
        var page = MusicPage(
            artists: HomeContentPager.interleave(artists).prefix(budget).map(mapArtist),
            albums: HomeContentPager.interleave(albums).prefix(budget).map(mapAlbum),
            tracks: HomeContentPager.interleave(tracks).prefix(budget).map(mapTrack),
            playlists: audioLists.prefix(budget).map(mapPlaylist)
        )
        page.totalCount = page.count
        return page
    }

    // MARK: Paged browse

    public func searchMusic(_ term: String, in libraryID: String, kind: MusicItemKind, page: PageRequest) async throws -> MusicPage {
        guard !libraryID.isEmpty, !term.isEmpty, page.startIndex >= 0, page.limit > 0 else { throw AppError.invalidResponse }
        let start = page.startIndex
        let type: String
        switch kind {
        case .artist:
            let response = try await client.artists(userID: session.userID, parentID: libraryID,
                                                    startIndex: start, limit: page.limit, searchTerm: term)
            return MusicPage(artists: response.Items.map(mapArtist), startIndex: start,
                             totalCount: response.TotalRecordCount ?? (start + response.Items.count))
        case .album: type = "MusicAlbum"
        case .track: type = "Audio"
        case .playlist: type = "Playlist"
        case .genre: throw AppError.notFound
        }
        let response = try await client.musicItems(userID: session.userID, parentID: kind == .playlist ? nil : libraryID,
                                                   includeItemTypes: [type], recursive: true, startIndex: start, limit: page.limit,
                                                   sortBy: "SortName", sortOrder: "Ascending", searchTerm: term)
        let items = response.Items
        guard items.allSatisfy({ $0.Type == type }) else { throw AppError.invalidResponse }
        let total = response.TotalRecordCount ?? (start + items.count)
        switch kind {
        case .album: return MusicPage(albums: items.map(mapAlbum), startIndex: start, totalCount: total)
        case .track: return MusicPage(tracks: items.map(mapTrack), startIndex: start, totalCount: total)
        case .playlist: return MusicPage(playlists: items.map(mapPlaylist), startIndex: start, totalCount: total)
        default: throw AppError.invalidResponse
        }
    }

    // An artist can span multiple libraries. Keep ParentId on every page.
    public func tracks(by artistID: String, in libraryID: String) async throws -> [MusicTrack] {
        guard !artistID.isEmpty, !libraryID.isEmpty else { throw AppError.accessRestricted }
        var songs: [MusicTrack] = []
        var seen = Set<String>()
        while true {
            try Task.checkCancellation()
            let page = try await client.musicItems(userID: session.userID, parentID: libraryID,
                                                   includeItemTypes: ["Audio"], recursive: true,
                                                   startIndex: songs.count, limit: 500,
                                                   sortBy: "Album,ParentIndexNumber,IndexNumber,SortName",
                                                   sortOrder: "Ascending", artistID: artistID)
            for item in page.Items {
                guard item.Type == "Audio", seen.insert(item.Id).inserted else { throw AppError.invalidResponse }
                songs.append(mapTrack(item))
            }
            if let total = page.TotalRecordCount {
                if songs.count >= total { return songs }
            } else if page.Items.count < 500 { return songs }
            guard !page.Items.isEmpty else { throw AppError.invalidResponse }
        }
    }

    public func musicItems(in containerID: String, kind: MusicItemKind, page: PageRequest) async throws -> MusicPage {
        let sortOrder = JellyfinClient.sortOrder(for: page.sort.direction)
        let parent = containerID.isEmpty ? nil : containerID

        switch kind {
        case .artist:
            let response = try await client.artists(
                userID: session.userID,
                parentID: parent,
                startIndex: page.startIndex,
                limit: page.limit,
                sortOrder: sortOrder
            )
            return MusicPage(
                artists: response.Items.map(mapArtist(_:)),
                startIndex: page.startIndex,
                totalCount: response.TotalRecordCount ?? (page.startIndex + response.Items.count)
            )

        case .album:
            // Match the performing artists returned by /Artists, including compilations.
            // empty means "all albums in the library".
            let response: ItemsResponse
            if let parent {
                response = try await client.musicItems(
                    userID: session.userID,
                    parentID: nil,
                    includeItemTypes: ["MusicAlbum"],
                    recursive: true,
                    startIndex: page.startIndex,
                    limit: page.limit,
                    sortBy: "ProductionYear,SortName",
                    sortOrder: "Descending",
                    artistID: parent
                )
            } else {
                response = try await client.musicItems(
                    userID: session.userID,
                    parentID: nil,
                    includeItemTypes: ["MusicAlbum"],
                    recursive: true,
                    startIndex: page.startIndex,
                    limit: page.limit,
                    sortBy: "SortName",
                    sortOrder: sortOrder
                )
            }
            return MusicPage(
                albums: response.Items.map(mapAlbum(_:)),
                startIndex: page.startIndex,
                totalCount: response.TotalRecordCount ?? (page.startIndex + response.Items.count)
            )

        case .track:
            let response = try await client.musicItems(
                userID: session.userID,
                parentID: parent,
                includeItemTypes: ["Audio"],
                recursive: parent == nil,
                startIndex: page.startIndex,
                limit: page.limit,
                sortBy: "ParentIndexNumber,IndexNumber,SortName",
                sortOrder: sortOrder
            )
            return MusicPage(
                tracks: response.Items.map(mapTrack(_:)),
                startIndex: page.startIndex,
                totalCount: response.TotalRecordCount ?? (page.startIndex + response.Items.count)
            )

        case .playlist:
            let response = try await client.musicItems(
                userID: session.userID,
                parentID: parent,
                includeItemTypes: ["Playlist"],
                recursive: true,
                startIndex: page.startIndex,
                limit: page.limit,
                sortBy: "SortName",
                sortOrder: sortOrder
            )
            return MusicPage(
                playlists: response.Items.map(mapPlaylist(_:)),
                startIndex: page.startIndex,
                totalCount: response.TotalRecordCount ?? (page.startIndex + response.Items.count)
            )

        case .genre:
            let response = try await client.musicGenres(
                userID: session.userID,
                parentID: parent,
                startIndex: page.startIndex,
                limit: page.limit
            )
            return MusicPage(
                genres: response.Items.map { MusicGenre(id: $0.Id, name: $0.Name ?? "Genre") },
                startIndex: page.startIndex,
                totalCount: response.TotalRecordCount ?? (page.startIndex + response.Items.count)
            )
        }
    }

    // MARK: Recently played

    public func recentlyPlayed(limit: Int) async throws -> [MusicAlbum] {
        try await recentlyPlayed(limit: limit, parentIDs: nil)
    }

    public func recentlyPlayed(limit: Int, libraryIDs: [String]?) async throws -> [MusicAlbum] {
        try await recentlyPlayed(limit: limit, parentIDs: libraryIDs)
    }

    private func recentlyPlayed(limit: Int, parentIDs: [String]?) async throws -> [MusicAlbum] {
        guard limit > 0 else { return [] }

        func query(parentID: String?) async throws -> [MusicAlbum] {
            let response = try await client.musicItems(
                userID: session.userID,
                parentID: parentID,
                includeItemTypes: ["MusicAlbum"],
                recursive: true,
                startIndex: 0,
                limit: limit,
                sortBy: "DatePlayed",
                sortOrder: "Descending",
                filters: ["IsPlayed"]
            )
            return response.Items.map(mapAlbum(_:))
        }

        // Unscoped: one recursive query across every library. Scoped: query each
        // visible view, then merge-sort by real recency across them.
        guard let parentIDs, !parentIDs.isEmpty else {
            return try await query(parentID: nil)
        }
        let albums = try await musicHistory(in: parentIDs) { try await query(parentID: $0) }
        return Array(
            albums
                .sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
                .prefix(limit)
        )
    }

    public func recentlyPlayedTracks(limit: Int) async throws -> [MusicTrack] {
        try await recentlyPlayedTracks(limit: limit, parentIDs: nil)
    }

    public func recentlyPlayedTracks(limit: Int, libraryIDs: [String]?) async throws -> [MusicTrack] {
        try await recentlyPlayedTracks(limit: limit, parentIDs: libraryIDs)
    }

    private func recentlyPlayedTracks(limit: Int, parentIDs: [String]?) async throws -> [MusicTrack] {
        guard limit > 0 else { return [] }

        func query(parentID: String?) async throws -> [MusicTrack] {
            let response = try await client.musicItems(
                userID: session.userID,
                parentID: parentID,
                includeItemTypes: ["Audio"],
                recursive: true,
                startIndex: 0,
                limit: limit,
                sortBy: "DatePlayed",
                sortOrder: "Descending",
                filters: ["IsPlayed"]
            )
            return response.Items.map(mapTrack(_:))
        }

        guard let parentIDs, !parentIDs.isEmpty else {
            return try await query(parentID: nil)
        }
        let tracks = try await musicHistory(in: parentIDs) { try await query(parentID: $0) }
        return Array(
            tracks
                .sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
                .prefix(limit)
        )
    }

    public func recentlyPlayedPlaylists(limit: Int) async throws -> [MusicPlaylist] {
        try await recentlyPlayedPlaylists(limit: limit, parentIDs: nil)
    }

    public func recentlyPlayedPlaylists(limit: Int, libraryIDs: [String]?) async throws -> [MusicPlaylist] {
        try await recentlyPlayedPlaylists(limit: limit, parentIDs: libraryIDs)
    }

    private func recentlyPlayedPlaylists(limit: Int, parentIDs: [String]?) async throws -> [MusicPlaylist] {
        guard limit > 0 else { return [] }

        // Playlists are account-global in Jellyfin (not under a music view), so
        // the library scope doesn't apply — one recursive query returns them all.
        // `filters: ["IsPlayed"]` keeps only playlists the backend has stamped
        // with a `DatePlayed`; some Jellyfin versions don't stamp playlists when
        // their member tracks play, in which case this returns empty (handled
        // upstream — the rail simply omits playlists).
        let response = try await client.musicItems(
            userID: session.userID,
            parentID: nil,
            includeItemTypes: ["Playlist"],
            recursive: true,
            startIndex: 0,
            limit: limit,
            sortBy: "DatePlayed",
            sortOrder: "Descending",
            filters: ["IsPlayed"]
        )
        return Array(
            response.Items
                .map(mapPlaylist(_:))
                .filter { $0.lastPlayedAt != nil }
                .sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
                .prefix(limit)
        )
    }

    public func musicItems(in containerID: String, kind: MusicItemKind, page: PageRequest, libraryIDs: [String]?) async throws -> MusicPage {
        // Scope only applies to the whole-library (empty container) query; a
        // non-empty container is already an artist/album scope. Playlists are
        // account-global in Jellyfin (not under a music view), so they ignore the
        // library scope too.
        guard containerID.isEmpty, kind != .playlist, let libraryIDs, !libraryIDs.isEmpty else {
            return try await musicItems(in: containerID, kind: kind, page: page)
        }
        if libraryIDs.count == 1 {
            return try await libraryPage(kind: kind, parentID: libraryIDs[0], startIndex: page.startIndex, limit: page.limit, sort: page.sort)
        }
        return try await pagedAcrossLibraries(kind: kind, page: page, parentIDs: libraryIDs)
    }

    /// One page of a single music *view* (library), scoped via `ParentId`.
    private func libraryPage(kind: MusicItemKind, parentID: String, startIndex: Int, limit: Int, sort: CoreModels.SortDescriptor) async throws -> MusicPage {
        let sortOrder = JellyfinClient.sortOrder(for: sort.direction)
        switch kind {
        case .artist:
            let response = try await client.artists(userID: session.userID, parentID: parentID, startIndex: startIndex, limit: limit, sortOrder: sortOrder)
            return MusicPage(artists: response.Items.map(mapArtist(_:)), startIndex: startIndex, totalCount: response.TotalRecordCount ?? (startIndex + response.Items.count))
        case .album:
            let response = try await client.musicItems(userID: session.userID, parentID: parentID, includeItemTypes: ["MusicAlbum"], recursive: true, startIndex: startIndex, limit: limit, sortBy: "SortName", sortOrder: sortOrder)
            return MusicPage(albums: response.Items.map(mapAlbum(_:)), startIndex: startIndex, totalCount: response.TotalRecordCount ?? (startIndex + response.Items.count))
        case .track:
            let response = try await client.musicItems(userID: session.userID, parentID: parentID, includeItemTypes: ["Audio"], recursive: true, startIndex: startIndex, limit: limit, sortBy: "ParentIndexNumber,IndexNumber,SortName", sortOrder: sortOrder)
            return MusicPage(tracks: response.Items.map(mapTrack(_:)), startIndex: startIndex, totalCount: response.TotalRecordCount ?? (startIndex + response.Items.count))
        case .genre:
            let response = try await client.musicGenres(userID: session.userID, parentID: parentID, startIndex: startIndex, limit: limit)
            return MusicPage(genres: response.Items.map { MusicGenre(id: $0.Id, name: $0.Name ?? "Genre") }, startIndex: startIndex, totalCount: response.TotalRecordCount ?? (startIndex + response.Items.count))
        case .playlist:
            return MusicPage(startIndex: startIndex, totalCount: 0)
        }
    }

    /// Pages a music kind across several visible views as one virtual list,
    /// probing each view's total then fetching only the overlapping slice — the
    /// Jellyfin analogue of the Plex multi-section walk. Rare (most Jellyfin
    /// servers have a single music view), so correctness over micro-optimisation.
    private func pagedAcrossLibraries(kind: MusicItemKind, page: PageRequest, parentIDs: [String]) async throws -> MusicPage {
        var totals: [Int] = []
        for parentID in parentIDs {
            let probe = try await libraryPage(kind: kind, parentID: parentID, startIndex: 0, limit: 0, sort: page.sort)
            totals.append(probe.totalCount)
        }
        let grandTotal = totals.reduce(0, +)

        var result = MusicPage(startIndex: page.startIndex, totalCount: grandTotal)
        var remaining = page.limit
        var globalStart = page.startIndex
        var offset = 0
        for (i, parentID) in parentIDs.enumerated() {
            if remaining <= 0 { break }
            let count = totals[i]
            if globalStart >= offset + count { offset += count; continue }
            let localStart = max(0, globalStart - offset)
            let take = min(remaining, count - localStart)
            if take > 0 {
                let slice = try await libraryPage(kind: kind, parentID: parentID, startIndex: localStart, limit: take, sort: page.sort)
                result.artists += slice.artists
                result.albums += slice.albums
                result.tracks += slice.tracks
                result.playlists += slice.playlists
                result.genres += slice.genres
                remaining -= take
                globalStart += take
            }
            offset += count
        }
        return result
    }

    // MARK: Detail

    public func artist(id: String) async throws -> MusicArtist {
        mapArtist(try await client.item(userID: session.userID, id: id))
    }

    public func album(id: String) async throws -> MusicAlbum {
        mapAlbum(try await client.item(userID: session.userID, id: id))
    }

    public func tracks(in containerID: String) async throws -> [MusicTrack] {
        let container = try await client.item(userID: session.userID, id: containerID)
        let isPlaylist = container.Type == "Playlist"
        var tracks: [MusicTrack] = []
        var expectedTotal: Int?
        let pageSize = 500
        while true {
            try Task.checkCancellation()
            let page: ItemsResponse
            if isPlaylist {
                page = try await client.playlistItems(
                    userID: session.userID, playlistID: containerID,
                    start: tracks.count, limit: pageSize
                )
            } else {
                page = try await client.musicItems(
                    userID: session.userID, parentID: containerID,
                    includeItemTypes: ["Audio"], recursive: false,
                    startIndex: tracks.count, limit: pageSize,
                    sortBy: "ParentIndexNumber,IndexNumber,SortName", sortOrder: "Ascending"
                )
            }
            expectedTotal = page.TotalRecordCount ?? expectedTotal
            if page.Items.isEmpty {
                if let expectedTotal, tracks.count < expectedTotal { throw AppError.invalidResponse }
                break
            }
            tracks.append(contentsOf: page.Items.map(mapTrack(_:)))
            if let total = expectedTotal {
                if tracks.count >= total { break }
            } else if page.Items.count < pageSize {
                break
            }
        }
        return tracks
    }

    // MARK: Playback

    public func audioPlaybackInfo(for trackID: String, queueContext: [String]?) async throws -> AudioPlaybackRequest {
        let playSessionID = UUID().uuidString
        let resource = try client.audioStreamResource(itemID: trackID, profile: .standalone)
        // Best-effort metadata for the request's own track (the queue itself is
        // supplied by the caller, which already holds the loaded track list).
        let track: MusicTrack
        var quality: PlaybackQuality?
        if let dto = try? await client.item(userID: session.userID, id: trackID) {
            track = mapTrack(dto)
            quality = Self.playbackQuality(from: dto, maxBitrate: client.musicMaxStreamingBitrate)
        } else {
            track = MusicTrack(id: trackID, title: "")
        }
        let locator = try AuthenticatedHTTPPlaybackLocator(
            provider: kind,
            accountID: accountID,
            credentialRevision: credentialRevision,
            itemID: trackID,
            deliveryMode: quality?.isDirectPlay == false
                ? .serverTranscode
                : .directFile,
            formatHint: MediaFormatHint(
                container: quality?.isDirectPlay == false
                    ? "ts"
                    : quality?.container
            ),
            purpose: .audioStream,
            resource: resource,
            playSessionID: playSessionID
        )
        return AudioPlaybackRequest(
            track: track,
            playbackSource: .authenticatedHTTP(locator),
            playSessionID: playSessionID,
            queue: [track],
            queueIndex: 0,
            isTranscoding: quality.map { !$0.isDirectPlay } ?? false,
            quality: quality
        )
    }

    // MARK: Lyrics

    public func lyrics(for trackID: String) async throws -> Lyrics? {
        // The server answers 404 when a track has no lyrics. We must distinguish
        // that authoritative "no lyrics" from a transport failure (offline / DNS /
        // timeout / expired session): the former is a real verdict the caller may
        // cache, the latter must be retried later. So we re-throw transport-level
        // `AppError`s and only return `nil` for a genuine empty/absent result.
        let dto: LyricDto
        do {
            dto = try await client.lyrics(itemID: trackID)
        } catch let error as AppError where error.isTransportFailure {
            throw error
        } catch {
            return nil
        }
        guard let rawLines = dto.Lyrics, !rawLines.isEmpty else {
            return nil
        }
        var lines = rawLines.map { line in
            LyricLine(
                text: line.Text ?? "",
                start: JellyfinTicks.seconds(fromTicks: line.Start)
            )
        }
        // Sort synced lines by timestamp (parity with the LRC and Plex-JSON
        // parsers). The active-line scan in the player relies on ascending order,
        // so guard against a server that returns timed lines out of order. Only
        // sort when there are timestamps — reordering plain (unsynced) lines
        // would scramble their intended reading order.
        if lines.contains(where: { $0.start != nil }) {
            lines.sort { ($0.start ?? 0) < ($1.start ?? 0) }
        }
        let lyrics = Lyrics(lines: lines)
        let source: LyricsSource = kind == .emby ? .emby : .jellyfin
        return lyrics.isEmpty ? nil : lyrics.taggingSource(source)
    }

    /// Derives `PlaybackQuality` from a track's `MediaSources`/`MediaStreams`,
    /// reproducing the same direct-play decision `audioStreamURL` relies on so we
    /// don't need a `PlaybackInfo` round-trip.
    private static func playbackQuality(from dto: BaseItemDto, maxBitrate: Int) -> PlaybackQuality? {
        let source = dto.MediaSources?.first
        let container = MediaFormatHint(container: source?.Container ?? dto.Container).container
        let audio = source?.MediaStreams?.first { $0.`Type` == "Audio" }
            ?? dto.MediaStreams?.first { $0.`Type` == "Audio" }
        guard container != nil || audio != nil else { return nil }

        let codec = NativeMusicFormat.codec(audio?.Codec, container: container)
        let isDirectPlay = JellyfinMusicDirectPlayProfile.standalone.supports(container: container, codec: codec)
            && (source?.Bitrate ?? audio?.BitRate ?? 0) <= maxBitrate

        if !isDirectPlay {
            return PlaybackQuality(isDirectPlay: false, transcodeCodec: "aac")
        }

        return PlaybackQuality(
            isDirectPlay: true,
            codec: codec,
            container: container,
            bitrate: audio?.BitRate ?? source?.Bitrate,
            sampleRate: audio?.SampleRate,
            bitDepth: codec == "eac3" ? nil : audio?.BitDepth,
            channels: audio?.Channels
        )
    }

    // MARK: Images

    public func musicImageURL(id: String, maxWidth: Int?) -> URL? {
        client.imageURL(itemID: id, kind: .primary, maxWidth: maxWidth)
    }

    // MARK: - Mapping

    private func mapArtist(_ dto: BaseItemDto) -> MusicArtist {
        MusicArtist(
            id: dto.Id,
            name: dto.Name ?? "Unknown Artist",
            artworkURL: client.imageURL(itemID: dto.Id, kind: .primary, maxWidth: 500),
            albumCount: dto.ChildCount,
            genres: dto.Genres ?? []
        )
    }

    private func mapAlbum(_ dto: BaseItemDto) -> MusicAlbum {
        let artistID = dto.AlbumArtists?.first?.Id ?? dto.ArtistItems?.first?.Id
        return MusicAlbum(
            id: dto.Id,
            title: dto.Name ?? "Unknown Album",
            artistName: dto.AlbumArtist ?? dto.Artists?.first ?? dto.AlbumArtists?.first?.Name,
            artistID: artistID,
            year: dto.ProductionYear,
            artworkURL: client.imageURL(itemID: dto.Id, kind: .primary, maxWidth: 500),
            trackCount: dto.ChildCount,
            totalDuration: JellyfinTicks.seconds(fromTicks: dto.RunTimeTicks),
            genres: dto.Genres ?? [],
            lastPlayedAt: JellyfinProvider.parseDate(dto.UserData?.LastPlayedDate)
        )
    }

    private func mapTrack(_ dto: BaseItemDto) -> MusicTrack {
        // Prefer the track's own Primary image; fall back to its album's artwork.
        let artwork = client.imageURL(itemID: dto.Id, kind: .primary, maxWidth: 500)
            ?? dto.AlbumId.flatMap { client.imageURL(itemID: $0, kind: .primary, maxWidth: 500) }
        return MusicTrack(
            id: dto.Id,
            title: dto.Name ?? "Unknown Track",
            albumTitle: dto.Album,
            albumID: dto.AlbumId,
            artistName: dto.Artists?.first ?? dto.AlbumArtist,
            artistID: dto.ArtistItems?.first?.Id ?? dto.AlbumArtists?.first?.Id,
            trackNumber: dto.IndexNumber,
            discNumber: dto.ParentIndexNumber,
            duration: JellyfinTicks.seconds(fromTicks: dto.RunTimeTicks),
            artworkURL: artwork,
            lastPlayedAt: JellyfinProvider.parseDate(dto.UserData?.LastPlayedDate)
        )
    }

    private func mapPlaylist(_ dto: BaseItemDto) -> MusicPlaylist {
        MusicPlaylist(
            id: dto.Id,
            title: dto.Name ?? "Playlist",
            artworkURL: client.imageURL(itemID: dto.Id, kind: .primary, maxWidth: 500),
            trackCount: dto.ChildCount,
            totalDuration: JellyfinTicks.seconds(fromTicks: dto.RunTimeTicks),
            lastPlayedAt: JellyfinProvider.parseDate(dto.UserData?.LastPlayedDate)
        )
    }
}

// MARK: - Capability advertisement

extension JellyfinProvider: CapabilityReporting {
    /// Jellyfin can serve both video and music libraries. The *presence* of a
    /// music library is still detected at runtime via `musicLibraries()`, so the
    /// Music tab stays hidden for accounts without one.
    public var capabilities: ProviderCapability { [.video, .music, .remoteSubtitles, .libraryCollections, .videoPlaylists] }
}

/// Universal audio uses comma-separated container profiles with pipe-separated codecs.
enum JellyfinMusicDirectPlayProfile {
    case theme, standalone

    private typealias Profile = (container: String, codecs: [String])
    private static let common: [Profile] = [
        ("mp3", ["mp3"]),
        ("aac", ["aac"]),
        ("flac", ["flac"]), ("alac", ["alac"]),
        ("wav", ["pcm_s16le", "pcm_s24le", "pcm_s32le", "pcm_f32le", "pcm_f64le", "pcm_u8"])
    ]

    private var profiles: [Profile] {
        switch self {
        case .theme:
            Self.common + [("m4a", ["aac", "alac"]), ("m4b", ["aac", "alac"])]
        case .standalone:
            Self.common + NativeMusicFormat.mp4Containers.map {
                ($0, ["aac", "alac", "flac"] + NativeMusicFormat.enhancedAC3Codecs)
            } + NativeMusicFormat.enhancedAC3Containers.map {
                ($0, NativeMusicFormat.enhancedAC3Codecs)
            }
        }
    }

    var universalContainers: String {
        profiles.map { ([$0.container] + $0.codecs).joined(separator: "|") }.joined(separator: ",")
    }

    func supports(container: String?, codec: String?) -> Bool {
        guard let container, let codec else { return false }
        let containers = container.lowercased().split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return profiles.contains {
            containers.contains($0.container) && $0.codecs.contains(codec.lowercased())
        }
    }
}

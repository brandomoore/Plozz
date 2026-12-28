import Foundation
import Observation
import CoreModels
import CoreNetworking

// MARK: - Landing

/// Loads the Music tab landing content — a sample of albums, artists and
/// playlists merged across every music-capable account — plus drives navigation
/// to the full paged grids.
@MainActor
@Observable
public final class MusicLandingViewModel {
    public struct Content: Equatable, Sendable {
        public var recentlyPlayed: [RecentlyPlayedItem]
        public var albums: [MusicAlbum]
        public var artists: [MusicArtist]
        public var playlists: [MusicPlaylist]

        public init(
            recentlyPlayed: [RecentlyPlayedItem] = [],
            albums: [MusicAlbum] = [],
            artists: [MusicArtist] = [],
            playlists: [MusicPlaylist] = []
        ) {
            self.recentlyPlayed = recentlyPlayed
            self.albums = albums
            self.artists = artists
            self.playlists = playlists
        }

        public var isEmpty: Bool {
            recentlyPlayed.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty
        }

        init(snapshot: MusicLandingCache.Snapshot) {
            self.recentlyPlayed = snapshot.recentlyPlayed
            self.albums = snapshot.albums
            self.artists = snapshot.artists
            self.playlists = snapshot.playlists
        }

        var snapshot: MusicLandingCache.Snapshot {
            MusicLandingCache.Snapshot(
                recentlyPlayed: recentlyPlayed,
                albums: albums,
                artists: artists,
                playlists: playlists
            )
        }
    }

    public private(set) var state: LoadState<Content> = .idle

    private let context: MusicContext
    private let sampleSize: Int
    private let cache: MusicLandingCache
    @ObservationIgnored private var loadRevision = 0

    public init(context: MusicContext, sampleSize: Int = 18, cache: MusicLandingCache = .ephemeral) {
        self.context = context
        self.sampleSize = sampleSize
        self.cache = cache
    }

    public var hasPlaylists: Bool {
        if case let .loaded(content) = state { return !content.playlists.isEmpty }
        return false
    }

    private var isLoaded: Bool {
        if case .loaded = state { return true }
        return false
    }

    public func load() async {
        await load(retryDelays: [.seconds(2), .seconds(8)])
    }

    /// Let the server index the listen. A newer report cancels the pending refresh.
    package func refreshAfterPlay() async {
        do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
        await load()
    }

    public func load(retryDelays: [Duration]) async {
        guard !Task.isCancelled else { return }
        loadRevision += 1
        let revision = loadRevision
        defer {
            if revision == loadRevision, state.isLoading { state = .idle }
        }
        let key = context.landingCacheKey
        // Stale-while-revalidate: paint the last merged snapshot instantly (no
        // spinner) if we have one, otherwise show the loading state, then refresh
        // from the network below.
        if !isLoaded {
            let snapshot = await cache.snapshot(for: key)
            guard !Task.isCancelled, revision == loadRevision else { return }
            if let snapshot, !snapshot.isEmpty {
                state = .loaded(Content(snapshot: snapshot))
            } else {
                state = .loading
            }
        }

        var retries = retryDelays.makeIterator()
        while !Task.isCancelled, revision == loadRevision {
            let result = await fetchContent()
            guard !Task.isCancelled, revision == loadRevision else { return }
            if !result.content.isEmpty {
                state = .loaded(result.content)
                await cache.store(result.content.snapshot, for: key)
                return
            }
            // A partial/failed fetch cannot prove that the user's library is empty.
            // Keep useful cached content, but surface failure on a cold landing.
            if let error = result.errors.first(where: { !Self.canRetry($0) }) ?? result.errors.first {
                if Self.canRetry(error), let delay = retries.next() {
                    do { try await Task.sleep(for: delay) } catch { return }
                    continue
                }
                if !isLoaded { state = .failed(error) }
            } else if canConfirmEmpty {
                state = .empty
                await cache.remove(for: key)
            } else if !isLoaded {
                state = .empty
            }
            return
        }
    }

    /// Warms the disk cache in the background (no `state` mutation) so the page is
    /// ready before the user ever opens the tab. Called as soon as music is
    /// detected.
    public func prefetch() async {
        let revision = loadRevision
        let result = await fetchContent()
        guard !Task.isCancelled, revision == loadRevision else { return }
        if !result.content.isEmpty {
            await cache.store(result.content.snapshot, for: context.landingCacheKey)
        } else if result.errors.isEmpty, canConfirmEmpty {
            await cache.remove(for: context.landingCacheKey)
        }
    }

    // A cache-only presentation with no provider requests cannot confirm deletion.
    private var canConfirmEmpty: Bool { sampleSize > 0 && !context.musicAccounts.isEmpty }

    /// Fetches every (account × kind) request — plus each account's recently
    /// played albums — concurrently, then collapses cross-server duplicates
    /// through the single identity/merge seam. Previously these ran strictly
    /// serially, so the landing screen waited on the sum of every request. One
    /// task group collapses that to roughly a single round-trip and scales to
    /// ~10 libraries without summing latencies.
    private func fetchContent() async -> (content: Content, errors: [AppError]) {
        let accounts = context.musicAccounts
        let sampleSize = self.sampleSize

        let fetched = await withTaskGroup(of: Partial.self) { group -> [Partial] in
            for (index, account) in accounts.enumerated() {
                for kind in [MusicItemKind.album, .artist, .playlist] {
                    group.addTask {
                        await Self.request {
                            let page = PageRequest(startIndex: 0, limit: sampleSize)
                            let result = try await account.provider.musicItems(in: "", kind: kind, page: page, libraryIDs: account.libraryIDs)
                            return .items(account: index, kind: kind, page: result)
                        }
                    }
                }
                group.addTask {
                    await Self.request {
                        let albums = try await account.provider.recentlyPlayed(limit: sampleSize, libraryIDs: account.libraryIDs)
                        return .recent(account: index, albums: albums)
                    }
                }
                group.addTask {
                    await Self.request {
                        let tracks = try await account.provider.recentlyPlayedTracks(limit: sampleSize, libraryIDs: account.libraryIDs)
                        return .recentTracks(account: index, tracks: tracks)
                    }
                }
                group.addTask {
                    await Self.request {
                        let playlists = try await account.provider.recentlyPlayedPlaylists(limit: sampleSize, libraryIDs: account.libraryIDs)
                        return .recentPlaylists(account: index, playlists: playlists)
                    }
                }
            }
            var results: [Partial] = []
            for await result in group { results.append(result) }
            return results
        }

        // Reassemble in stable account order so the merged rails stay deterministic
        // regardless of which network response landed first, tagging each item with
        // its source account before the de-dup merge so provenance is preserved.
        var albums: [MusicAlbum] = []
        var artists: [MusicArtist] = []
        var playlists: [MusicPlaylist] = []
        var recents: [MusicAlbum] = []
        var recentTracks: [MusicTrack] = []
        var recentPlaylists: [MusicPlaylist] = []
        for (index, account) in accounts.enumerated() {
            for entry in fetched {
                switch entry {
                case let .items(acc, kind, result) where acc == index:
                    switch kind {
                    case .album: albums += result.albums.map { $0.taggingSource(account.accountID) }
                    case .artist: artists += result.artists.map { $0.taggingSource(account.accountID) }
                    case .playlist: playlists += result.playlists.map { $0.taggingSource(account.accountID) }
                    default: break
                    }
                case let .recent(acc, recentAlbums) where acc == index:
                    recents += recentAlbums.map { $0.taggingSource(account.accountID) }
                case let .recentTracks(acc, tracks) where acc == index:
                    recentTracks += tracks.map { $0.taggingSource(account.accountID) }
                case let .recentPlaylists(acc, recentPls) where acc == index:
                    recentPlaylists += recentPls.map { $0.taggingSource(account.accountID) }
                default:
                    break
                }
            }
        }

        // Collapse cross-server duplicates through the single identity/merge seam.
        // The Recently Played rail interleaves recently-played songs, albums *and*
        // playlists ordered by real play recency, so Plex + Jellyfin read as one
        // combined, de-duplicated library.
        let content = Content(
            recentlyPlayed: MusicMerge.recentlyPlayedItems(albums: recents, tracks: recentTracks, playlists: recentPlaylists, limit: sampleSize),
            albums: Array(MusicMerge.albums(albums).prefix(sampleSize)),
            artists: Array(MusicMerge.artists(artists).prefix(sampleSize)),
            playlists: Array(MusicMerge.playlists(playlists).prefix(sampleSize))
        )
        let errors = fetched.compactMap { entry -> AppError? in
            if case let .failure(error) = entry { return error }
            return nil
        }
        if !Task.isCancelled, !errors.isEmpty {
            PlozzLog.discovery.error("Music landing fetch: \(errors.count) requests failed")
        }
        return (content, errors)
    }

    private nonisolated static func request(_ body: @Sendable () async throws -> Partial) async -> Partial {
        do {
            try Task.checkCancellation()
            let result = try await body()
            try Task.checkCancellation()
            return result
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                return .failure(.cancelled)
            }
            return .failure((error as? AppError) ?? (error is URLError ? .serverUnreachable : .invalidResponse))
        }
    }

    private nonisolated static func canRetry(_ error: AppError) -> Bool {
        switch error {
        case .serverUnreachable, .invalidResponse, .cancelled: return true
        default: return false
        }
    }

    /// One account's partial landing result, carried out of the parallel fetch.
    private enum Partial: Sendable {
        case items(account: Int, kind: MusicItemKind, page: MusicPage)
        case recent(account: Int, albums: [MusicAlbum])
        case recentTracks(account: Int, tracks: [MusicTrack])
        case recentPlaylists(account: Int, playlists: [MusicPlaylist])
        case failure(AppError)
    }
}

/// Warms the persistent landing cache in the background the moment music is
/// detected, so the page paints instantly the first time the user opens the tab
/// (not just on a revisit). Fire-and-forget; failures are harmless (the tab just
/// falls back to a normal fetch).
@MainActor
public enum MusicLandingPrefetch {
    /// Warms the persistent landing cache. Runs the fetch **inline** (awaited) so
    /// it inherits the caller's task priority — callers invoke this from a
    /// deferred, low-priority launch task so the heavy multi-account landing
    /// fetch never competes with the Home page's movies/TV loads.
    public static func warm(accounts: [ResolvedAccount], visibleLibraryIDs: [String: [String]], profileID: String) async {
        guard !accounts.isEmpty else { return }
        let context = MusicContext(
            accounts: accounts,
            visibleLibraryIDs: visibleLibraryIDs.isEmpty ? nil : visibleLibraryIDs,
            profileID: profileID
        )
        let viewModel = MusicLandingViewModel(context: context, cache: .shared)
        await viewModel.prefetch()
    }
}

// MARK: - Paged grid

/// A paged, multi-account grid of one music kind (artists / albums / playlists /
/// genres). Pages each account independently and merges the results, sorted by
/// display name, so large libraries don't over-fetch.
@MainActor
@Observable
public final class MusicGridViewModel {
    public let kind: MusicItemKind

    public private(set) var artists: [MusicArtist] = []
    public private(set) var albums: [MusicAlbum] = []
    public private(set) var playlists: [MusicPlaylist] = []
    public private(set) var genres: [MusicGenre] = []
    public private(set) var state: LoadState<Void> = .idle
    public private(set) var isLoadingMore = false
    package private(set) var pageRevision = 0

    private struct Pager {
        let account: ResolvedMusicAccount
        var nextIndex = 0
        var finished = false
        var error: AppError?
    }

    private var pagers: [Pager]
    private let containerID: String
    private let pageLimit: Int

    public init(context: MusicContext, kind: MusicItemKind, containerID: String = "", pageLimit: Int = 60) {
        self.kind = kind
        self.containerID = containerID
        self.pageLimit = pageLimit
        self.pagers = context.musicAccounts.map { Pager(account: $0) }
    }

    public var hasMore: Bool { pagers.contains { !$0.finished } }
    package var canLoadMore: Bool { pagers.contains { !$0.finished && $0.error == nil } }
    package var pageError: AppError? { pagers.lazy.compactMap(\.error).first }

    public var isEmpty: Bool {
        artists.isEmpty && albums.isEmpty && playlists.isEmpty && genres.isEmpty
    }

    public func loadFirstPageIfNeeded() async {
        guard case .idle = state else { return }
        await loadMore()
    }

    public func loadMore() async {
        await loadPage(retry: false)
    }

    package func retry() async {
        if !hasMore {
            pagers = pagers.map { Pager(account: $0.account) }
        }
        await loadPage(retry: pageError != nil)
    }

    private func loadPage(retry: Bool) async {
        guard !isLoadingMore, !Task.isCancelled else { return }
        guard hasMore else {
            if isEmpty { state = .empty }
            return
        }
        isLoadingMore = true
        if isEmpty { state = .loading }
        defer { isLoadingMore = false }

        // Commit the cursors and content together, even when a source ignores cancellation.
        var next = pagers
        var pages: [(MusicPage, String)] = []
        for i in pagers.indices where !pagers[i].finished && (pagers[i].error != nil) == retry {
            let pager = pagers[i]
            let page = PageRequest(startIndex: pager.nextIndex, limit: pageLimit)
            do {
                try Task.checkCancellation()
                let result = try await pager.account.provider.musicItems(
                    in: containerID, kind: kind, page: page, libraryIDs: pager.account.libraryIDs
                )
                guard result.startIndex == page.startIndex, result.count > 0 || !result.hasMore else {
                    throw AppError.invalidResponse
                }
                pages.append((result, pager.account.accountID))
                next[i].nextIndex = result.endIndex
                next[i].finished = !result.hasMore
                next[i].error = nil
            } catch {
                if Task.isCancelled { break }
                next[i].error = (error as? AppError) ?? (error is URLError ? .serverUnreachable : .invalidResponse)
                PlozzLog.discovery.error("Music grid page request failed")
            }
        }
        guard !Task.isCancelled else {
            if isEmpty { state = .idle }
            return
        }
        pagers = next
        for (page, accountID) in pages { merge(page, accountID: accountID) }
        sortAll()
        pageRevision += 1
        if isEmpty, let pageError { state = .failed(pageError) }
        else { state = isEmpty ? .empty : .loaded(()) }
    }

    private func merge(_ page: MusicPage, accountID: String) {
        artists += page.artists.map { $0.taggingSource(accountID) }
        albums += page.albums.map { $0.taggingSource(accountID) }
        playlists += page.playlists.map { $0.taggingSource(accountID) }
        genres += page.genres.map { $0.taggingSource(accountID) }
    }

    private func sortAll() {
        // De-duplicate the accumulated pages through the one shared identity/merge
        // seam (idempotent across page loads), then sort by display name, so the
        // grid reads as one combined library across servers.
        artists = MusicMerge.artists(artists)
        // Preserve a single library's sort keys (e.g. “The” filed under the next word).
        // Re-sorting by display name can insert the next page above the focused artist.
        if pagers.count > 1 || (pagers.first?.account.libraryIDs?.count ?? 0) > 1 {
            artists.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        albums = MusicMerge.albums(albums)
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        playlists = MusicMerge.playlists(playlists)
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        genres = MusicMerge.genres(genres)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

// MARK: - Artist detail

@MainActor
@Observable
public final class ArtistDetailViewModel {
    public private(set) var artist: MusicArtist
    public private(set) var albums: [MusicAlbum] = []
    public private(set) var state: LoadState<Void> = .idle

    private let provider: (any MusicProvider)?
    private let accountID: String?

    public init(artist: MusicArtist, context: MusicContext) {
        self.artist = artist
        self.accountID = artist.sourceAccountID
        self.provider = context.provider(for: artist.sourceAccountID)
    }

    public func load() async {
        guard let provider else { state = .empty; return }
        state = .loading
        let artistID = artist.id
        let tag = accountID ?? ""
        // Fetch the artist's refreshed metadata and album list concurrently —
        // they're independent, so there's no reason to wait for one before the
        // other.
        async let detailTask = try? await provider.artist(id: artistID)
        async let albumsTask = try? await provider.musicItems(
            in: artistID, kind: .album, page: PageRequest(startIndex: 0, limit: 100)
        )
        let detail = await detailTask
        let result = await albumsTask
        if let detail, !detail.name.isEmpty {
            artist = detail.taggingSource(tag)
        }
        if let result {
            albums = result.albums.map { $0.taggingSource(tag) }
        }
        state = albums.isEmpty ? .empty : .loaded(())
    }
}

// MARK: - Album detail

@MainActor
@Observable
public final class AlbumDetailViewModel {
    public private(set) var album: MusicAlbum
    public private(set) var tracks: [MusicTrack] = []
    public private(set) var state: LoadState<Void> = .idle

    private let accountID: String?
    public let provider: (any MusicProvider)?

    public init(album: MusicAlbum, context: MusicContext) {
        self.album = album
        self.accountID = album.sourceAccountID
        self.provider = context.provider(for: album.sourceAccountID)
    }

    public func load() async {
        guard let provider else { state = .empty; return }
        state = .loading
        let albumID = album.id
        let tag = accountID ?? ""
        // The album's refreshed metadata and its track list are independent —
        // fetch them concurrently so the screen fills in as fast as the slower
        // of the two, not their sum.
        async let detailTask = try? await provider.album(id: albumID)
        async let tracksTask = try? await provider.tracks(in: albumID)
        let detail = await detailTask
        let loaded = await tracksTask
        if let detail, !detail.title.isEmpty {
            album = detail.taggingSource(tag)
        }
        if let loaded {
            tracks = loaded.map { $0.taggingSource(tag) }
        }
        state = tracks.isEmpty ? .empty : .loaded(())
    }
}

// MARK: - Playlist detail

@MainActor
@Observable
public final class PlaylistDetailViewModel {
    public private(set) var playlist: MusicPlaylist
    public private(set) var tracks: [MusicTrack] = []
    public private(set) var state: LoadState<Void> = .idle

    private let accountID: String?
    public let provider: (any MusicProvider)?

    public init(playlist: MusicPlaylist, context: MusicContext) {
        self.playlist = playlist
        self.accountID = playlist.sourceAccountID
        self.provider = context.provider(for: playlist.sourceAccountID)
    }

    public func load() async {
        guard let provider else { state = .empty; return }
        state = .loading
        if let loaded = try? await provider.tracks(in: playlist.id) {
            tracks = loaded.enumerated().map { index, track in
                var entry = track.taggingSource(accountID ?? "")
                entry.playlistEntryID = "\(playlist.id):\(index)"
                return entry
            }
        }
        state = tracks.isEmpty ? .empty : .loaded(())
    }
}

// MARK: - Formatting helpers

public enum MusicFormat {
    /// Formats a duration like `3:07` or `1:02:33`.
    public static func duration(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

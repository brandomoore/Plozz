#if canImport(SwiftUI) && canImport(AVFoundation)
import SwiftUI
import CoreModels
import CoreUI
import MetadataKit
import CoreNetworking

/// Navigation routes inside the Music tab's stack.
public enum MusicRoute: Hashable {
    case grid(MusicItemKind)
    case artist(MusicArtist)
    case album(MusicAlbum)
    case playlist(MusicPlaylist)
}

@MainActor
@Observable
public final class MusicNavigation {
    public var path: [MusicRoute] = []
    public private(set) var requestGeneration = 0

    public init() {}

    public func open(_ route: MusicRoute) {
        path.append(route)
        requestGeneration &+= 1
    }

    public func reset() { path = [] }
}

/// The Music tab: a `NavigationStack` over the landing screen, with a persistent
/// mini-player pinned to the bottom that is visible **only** while audio is
/// loaded and never auto-grabs focus. Tapping it opens the full Now Playing
/// screen.
///
/// Injected with the app-scoped `AudioPlaybackController` so the mini-player and
/// Now Playing observe the same engine that keeps playing in the background.
public struct MusicTabView<LandingActions: View>: View {
    private let context: MusicContext
    private let controller: AudioPlaybackController
    private let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
    private let appTheme: AppTheme
    private let musicPlayer: MusicPlayerSettingsModel
    private let onNavigateBack: (() -> Void)?
    private let landingActions: LandingActions
    private let keepsNavigationBar: Bool
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.themePalette) private var palette
    #endif

    @State private var navigation: MusicNavigation
    /// The shell's chrome model, present only under the custom navigation rail.
    @Environment(NavigationChromeModel.self) private var navigationChrome: NavigationChromeModel?
    /// Owned by the app shell (`MainTabView`) and bound in, so the full-screen
    /// Now Playing player is hosted as a `fullScreenCover` on the root `TabView`.
    /// Under the sidebar tab style a cover attached inside this tab's navigation
    /// stack presents unreliably (it only appears after a stray Back press); the
    /// root host presents it on the first trigger in both tab styles.
    @Binding var showNowPlaying: Bool
    @State private var layoutModel: MusicLandingLayoutModel

    public init(accounts: [ResolvedAccount], profileID: String, visibleLibraryIDs: [String: [String]] = [:], controller: AudioPlaybackController, authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving, appTheme: AppTheme = .system, musicPlayer: MusicPlayerSettingsModel, showNowPlaying: Binding<Bool>, navigation: MusicNavigation? = nil, namespace: String? = nil, onNavigateBack: (() -> Void)? = nil, keepsNavigationBar: Bool = false, @ViewBuilder landingActions: () -> LandingActions = { EmptyView() }) {
        self.context = MusicContext(
            accounts: accounts,
            visibleLibraryIDs: visibleLibraryIDs.isEmpty ? nil : visibleLibraryIDs,
            profileID: profileID
        )
        self.controller = controller
        self.authenticatedHTTPResolver = authenticatedHTTPResolver
        self.appTheme = appTheme
        self.musicPlayer = musicPlayer
        self.onNavigateBack = onNavigateBack
        self.landingActions = landingActions()
        self.keepsNavigationBar = keepsNavigationBar
        self._showNowPlaying = showNowPlaying
        self._navigation = State(initialValue: navigation ?? MusicNavigation())
        self._layoutModel = State(initialValue: MusicLandingLayoutModel(store: MusicLandingLayoutStore(namespace: namespace)))
    }

    public var body: some View {
        @Bindable var navigation = navigation
        NavigationStack(path: $navigation.path) {
            MusicLandingView(
                viewModel: MusicLandingViewModel(context: context, cache: .shared),
                controller: controller,
                onSelectRoute: { navigation.path.append($0) },
                onPlayTrack: { playTrack($0) },
                layout: layoutModel.layout,
                landingActions: { landingActions }
            )
            .id(context.landingCacheKey)
            .navigationDestination(for: MusicRoute.self) { route in
                MusicDestination(route: route, context: context, controller: controller,
                                 authenticatedHTTPResolver: authenticatedHTTPResolver,
                                 showNowPlaying: $showNowPlaying) { navigation.path.append($0) }
            }
            #if os(iOS)
            .background { AppBackground(palette: palette) }
            .navigationTitle(Text(verbatim: ""))
            .toolbarTitleDisplayMode(.inline)
            .toolbar(sizeClass == .compact && onNavigateBack == nil && !keepsNavigationBar ? .hidden : .visible,
                     for: .navigationBar)
            .toolbar {
                if let onNavigateBack, navigation.path.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back", systemImage: "chevron.backward", action: onNavigateBack)
                            .labelStyle(.iconOnly)
                    }
                }
            }
            #endif
        }
        // The Now Playing control is no longer a fixed overlay — it lives inside
        // each page's header and scrolls with the content. We plumb the "open the
        // full player" action down via the environment so any header's
        // `NowPlayingCard` can trigger it without threading a closure through
        // every screen.
        .environment(\.openNowPlaying) { showNowPlaying = true }
        // The full-screen player itself is hosted by `MainTabView` on the root
        // TabView (see `showNowPlaying` above). We only trigger it here.
        // Starting a song jumps straight into the full-screen player, like
        // Apple Music. The card remains for re-opening it after dismissal.
        .onChange(of: controller.playbackStartToken) { _, _ in
            showNowPlaying = true
        }
        // Under the custom navigation rail, an album/artist/playlist page is a
        // detail page like any other: report the depth so the rail steps aside
        // instead of overlaying it (and stealing a Left press). A no-op under the
        // two native tab styles, which install no chrome model.
        //
        // On the STACK, never inside `navigationDestination` — a modifier attached
        // to a pushed destination is torn down with it, so popping the last page
        // would remove the only thing that could report depth 0 and the rail would
        // stay hidden on the music landing screen.
        .reportsNavigationDepth(navigation.path.count, to: navigationChrome)
    }

    /// Plays a single recently-played song from the landing rail. Resolves the
    /// owning provider from the track's source account so the same engine (stream
    /// + lyrics resolvers) used by album/playlist playback drives it, then starts
    /// a one-track queue — which also flips into the full-screen player via the
    /// playbackStartToken observer above.
    private func playTrack(_ track: MusicTrack) {
        guard let provider = context.provider(for: track.sourceAccountID) else { return }
        controller.play(
            tracks: [track],
            startIndex: 0,
            resolveStreamURL: streamURLResolver(
                for: provider,
                authenticatedHTTPResolver: authenticatedHTTPResolver
            ),
            resolveLyrics: lyricsResolver(for: provider),
            refreshLyrics: lyricsRefresher(for: provider),
            reportPlayback: playbackReporter(for: provider)
        )
    }

}

/// Search keeps details on its own stack so Back returns to the query.
public struct MusicSearchSelection: Hashable {
    let route: MusicRoute
    let scope: String

    @MainActor
    public static func open(
        _ hit: MusicSearchHit, context: MusicContext, controller: AudioPlaybackController,
        authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving,
        isAuthorized: @escaping @MainActor () -> Bool, showNowPlaying: () -> Void,
        push: (Self) -> Void
    ) {
        guard isAuthorized(), let source = context.musicAccounts.first(where: { $0.accountID == hit.accountID }) else { return }
        let route: MusicRoute
        switch hit {
        case .artist(let artist): route = .artist(artist)
        case .album(let album): route = .album(album)
        case .playlist(let playlist): route = .playlist(playlist)
        case .track(let track):
            playMusicQueue([track], startingAt: 0, from: source, using: controller,
                           authenticatedHTTPResolver: authenticatedHTTPResolver, isAuthorized: isAuthorized)
            showNowPlaying()
            return
        }
        push(Self(route: route, scope: context.landingCacheKey))
    }
}

public struct MusicSearchDestination: View {
    let selection: MusicSearchSelection
    let context: MusicContext
    let controller: AudioPlaybackController
    let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
    @Binding var showNowPlaying: Bool
    @State private var album: MusicRoute?
    @Environment(\.dismiss) private var dismiss

    public init(selection: MusicSearchSelection, context: MusicContext, controller: AudioPlaybackController,
                authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving, showNowPlaying: Binding<Bool>) {
        self.selection = selection
        self.context = context
        self.controller = controller
        self.authenticatedHTTPResolver = authenticatedHTTPResolver
        _showNowPlaying = showNowPlaying
    }

    public var body: some View {
        if selection.scope == context.landingCacheKey {
            page(selection.route)
                .navigationDestination(item: $album) { page($0) }
                .onChange(of: controller.playbackStartToken) { showNowPlaying = true }
        } else {
            Color.clear.onAppear { dismiss() }
        }
    }

    private func page(_ route: MusicRoute) -> some View {
        MusicDestination(route: route, context: context, controller: controller,
                         authenticatedHTTPResolver: authenticatedHTTPResolver,
                         showNowPlaying: $showNowPlaying) { album = $0 }
    }
}

private struct MusicDestination: View {
    let route: MusicRoute
    let context: MusicContext
    let controller: AudioPlaybackController
    let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
    @Binding var showNowPlaying: Bool
    let push: (MusicRoute) -> Void
    #if os(iOS)
    @Environment(\.themePalette) private var palette
    #endif

    var body: some View {
        // Hide the top tab bar once the user drills one level in (grid, artist,
        // album, playlist, etc.) so detail screens get the full height; it
        // reappears automatically when they pop back to the landing screen.
        Group {
            switch route {
            case let .grid(kind):
                MusicGridView(
                    viewModel: MusicGridViewModel(context: context, kind: kind),
                    controller: controller,
                    onSelectRoute: push
                )
                #if os(iOS)
                .background { AppBackground(palette: palette) }
                #endif
            case let .artist(artist):
                ArtistDetailView(
                    viewModel: ArtistDetailViewModel(artist: artist, context: context),
                    controller: controller,
                    onSelectAlbum: { push(.album($0)) }
                )
            case let .album(album):
                AlbumDetailView(
                    viewModel: AlbumDetailViewModel(album: album, context: context),
                    controller: controller,
                    authenticatedHTTPResolver: authenticatedHTTPResolver
                )
            case let .playlist(playlist):
                PlaylistDetailView(
                    viewModel: PlaylistDetailViewModel(playlist: playlist, context: context),
                    controller: controller,
                    authenticatedHTTPResolver: authenticatedHTTPResolver
                )
            }
        }
        #if os(tvOS)
        .toolbar(.hidden, for: .tabBar)
        #endif
        // Re-inject the "open full player" action here too. Custom environment
        // values set on the NavigationStack (line ~68) are inherited by the root
        // content but NOT reliably by `navigationDestination`-pushed views, so
        // without this the NowPlayingCard on album/artist/playlist detail pages
        // would fall back to its default no-op and silently do nothing.
        .environment(\.openNowPlaying) { showNowPlaying = true }
    }
}

// MARK: - Playback starting helper

/// External browsers use the same stream, lyrics and reporting pipeline as the
/// Music tab, but must revalidate their source even after a browse page closes.
@MainActor
public func playMusicQueue(
    _ tracks: [MusicTrack], startingAt index: Int, from source: ResolvedMusicAccount,
    using controller: AudioPlaybackController, authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving,
    shuffled: Bool = false,
    isAuthorized: @escaping @MainActor () -> Bool
) {
    guard isAuthorized(), tracks.indices.contains(index),
          tracks.allSatisfy({ $0.sourceAccountID == source.accountID }) else { return }
    // The controller treats the current song as a resume. Selecting its album
    // after playing it from Recents still needs to install the full album queue.
    if controller.currentTrack?.isSameQueueEntry(as: tracks[index]) == true,
       !controller.queue.elementsEqual(tracks, by: { $0.isSameQueueEntry(as: $1) }) {
        controller.stop()
    }
    let stream = streamURLResolver(
        for: source.provider, authenticatedHTTPResolver: authenticatedHTTPResolver,
        expectedAccountID: source.accountID, isAuthorized: isAuthorized
    )
    let lyrics = lyricsResolver(for: source.provider, isAuthorized: isAuthorized)
    let refresh = lyricsRefresher(for: source.provider, isAuthorized: isAuthorized)
    let report = playbackReporter(for: source.provider, isAuthorized: isAuthorized)
    if shuffled {
        controller.playShuffled(tracks: tracks, resolveStreamURL: stream, resolveLyrics: lyrics,
                                refreshLyrics: refresh, reportPlayback: report)
    } else {
        controller.play(tracks: tracks, startIndex: index, resolveStreamURL: stream, resolveLyrics: lyrics,
                        refreshLyrics: refresh, reportPlayback: report)
    }
}

/// Builds a stream resolver bound to a music provider, so the engine can
/// advance through a queue without coupling to any concrete provider.
@MainActor
func streamURLResolver(
    for provider: any MusicProvider,
    authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving,
    expectedAccountID: String? = nil, isAuthorized: @escaping @MainActor () -> Bool = { true }
) -> AudioPlaybackController.StreamURLResolver {
    { track in
        guard isAuthorized(), let info = try? await provider.audioPlaybackInfo(for: track.id, queueContext: nil),
              isAuthorized() else {
            return nil
        }
        let url: URL
        switch info.playbackSource {
        case .publicURL(let source):
            url = source.url
        case .authenticatedHTTP(let locator):
            guard expectedAccountID == nil || locator.accountID == expectedAccountID,
                  let resolved = try? await authenticatedHTTPResolver.resolve(locator), isAuthorized() else {
                return nil
            }
            url = resolved
        case .networkFile, .networkDisc, .dlnaResource:
            return nil
        }
        return AudioPlaybackController.ResolvedStream(url: url, quality: info.quality)
    }
}

/// Builds a playback reporter bound to a music provider, mirroring
/// `streamURLResolver`, so the audio engine can report play lifecycle events
/// (start / periodic progress / pause / unpause / stop) to the server that owns
/// the track. This is what stamps the user's server-side play history — which in
/// turn feeds the "Recently Played" rail. (Plozz's video player already reports;
/// the music engine historically never did, so listening in Plozz was invisible
/// to both Jellyfin and Plex.)
///
/// The music providers are the *same* concrete types as the video providers —
/// `JellyfinProvider` and `PlexProvider` conform to both `MusicProvider` and
/// `MediaProvider` — so we reach the existing `reportPlayback(_:event:)` by
/// casting. Returns `nil` for a provider that isn't a `MediaProvider` (reporting
/// simply stays off for that session).
///
/// Reporting is best-effort: a failure is logged and swallowed so it can never
/// surface as a playback error (matching the video player's tolerance).
@MainActor
func playbackReporter(for provider: any MusicProvider, isAuthorized: @escaping @MainActor () -> Bool = { true })
    -> AudioPlaybackController.PlaybackReporter? {
    guard let media = provider as? MediaProvider else {
        // Every real provider (Jellyfin/Plex) is also a MediaProvider, so this
        // should never happen — log it if it ever does, so a silent absence of
        // "Music report …" lines has an explanation.
        PlozzLog.playback.debug("Music playback reporting disabled — provider is not a MediaProvider")
        return nil
    }
    return { track, event, positionSeconds, durationSeconds in
        guard isAuthorized() else { return }
        let progress = PlaybackProgress(
            itemID: track.id,
            playSessionID: nil,
            positionSeconds: positionSeconds,
            isPaused: event == .pause,
            durationSeconds: durationSeconds
        )
        do {
            try await media.reportPlayback(progress, event: event)
            MusicReportDiagnostics.emit(
                "sent OK \(event.rawValue) pos=\(Int(positionSeconds))s id=\(track.id)"
            )
        } catch {
            MusicReportDiagnostics.emit(
                "send THREW \(event.rawValue) id=\(track.id): \(error)"
            )
        }
        if event == .stop, isAuthorized() {
            do {
                guard try await media.recordCompletedMusicPlay(progress, event: event) else { return }
                MusicReportDiagnostics.emit(
                    "scrobble OK id=\(track.id) pos=\(Int(positionSeconds))s/\(Int(durationSeconds))s"
                )
            } catch {
                MusicReportDiagnostics.emit("scrobble THREW id=\(track.id): \(error)")
            }
        }
    }
}

/// Builds the cache key for a track's lyrics. Scoping by `sourceAccountID`
/// keeps the key unique across accounts and providers — server track IDs are
/// only locally unique, so two different Jellyfin/Plex servers (or a Jellyfin
/// and a Plex item) can collide on raw `id` alone and leak one library's
/// lyrics/negatives into another. Falls back to the bare id when no account is
/// attached (e.g. ad-hoc tracks) so behaviour is unchanged for the single-
/// account case.
private func lyricsCacheKey(for track: MusicTrack) -> String {
    if let account = track.sourceAccountID, !account.isEmpty {
        return "\(account)::\(track.id)"
    }
    return track.id
}

/// Builds a lyrics resolver bound to a music provider, mirroring
/// `streamURLResolver`, so the Now Playing lyrics panel works for whichever
/// backend owns the track.
///
/// Resolves a track's lyrics, returning **only a synced (scrollable/karaoke)
/// version**. On a TV there's no way to manually scroll plain lyrics, so an
/// unsynced result is treated as "no lyrics": we just show the centered song.
/// `MusicLyricsLookup` races the server and LRCLIB, preferring server timing.
/// Three layers of caching collapse the visible wait
/// to ~instant on a repeat play of the same track:
///
///  1. `LyricsMemoCache` (in-memory, this session) — covers track ↔ track
///     hand-offs and the next-track prefetch.
///  2. `LyricsDiskCache` (persistent, across launches) — covers re-playing a
///     track you've ever played, including remembering that an instrumental
///     piece like Escala's *Palladio* has no lyrics so we don't search for it
///     again (a debounced background re-check still catches a later upload).
///  3. Title heuristic (`isExplicitlyInstrumental`) — short-circuits tracks
///     whose own title says they're instrumental/karaoke without touching the
///     network at all.
///
/// Each result carries its own source tag (Jellyfin/Plex/LRCLIB) for the
/// attribution badge.
@MainActor
func lyricsResolver(for provider: any MusicProvider, isAuthorized: @escaping @MainActor () -> Bool = { true })
    -> AudioPlaybackController.LyricsResolver {
    { track, context in
        let unavailable = AudioPlaybackController.LyricsResolution(lyrics: nil, staySilent: true)
        guard !Task.isCancelled, isAuthorized() else { return unavailable }
        let key = lyricsCacheKey(for: track)
        // L1: in-memory memo for this session.
        if let cached = await LyricsMemoCache.shared.value(for: key) {
            guard !Task.isCancelled, isAuthorized() else { return unavailable }
            return AudioPlaybackController.LyricsResolution(
                lyrics: cached,
                staySilent: cached == nil
            )
        }
        // L2: on-disk cache from previous sessions. A negative hit here is the
        // big saving for instrumental tracks — once we've ever asked and found
        // nothing, we skip the network round-trip and stay silent on the UI.
        // `AudioPlaybackController` re-checks remembered negatives in the
        // background (debounced) so a song that *later* gains an LRCLIB upload
        // still surfaces without the user doing anything.
        if let cached = await LyricsDiskCache.shared.cached(key) {
            guard !Task.isCancelled, isAuthorized() else { return unavailable }
            await LyricsMemoCache.shared.set(cached, for: key)
            guard !Task.isCancelled, isAuthorized() else { return unavailable }
            return AudioPlaybackController.LyricsResolution(
                lyrics: cached,
                staySilent: cached == nil
            )
        }
        // L3: title heuristic for explicitly-marked instrumental/karaoke
        // tracks. We still persist this through the cache layers so we don't
        // re-evaluate it on every play.
        guard !Task.isCancelled, isAuthorized() else { return unavailable }
        if isExplicitlyInstrumental(title: track.title) {
            await LyricsMemoCache.shared.set(nil, for: key)
            guard !Task.isCancelled, isAuthorized() else { return unavailable }
            await LyricsDiskCache.shared.store(nil, for: key)
            return AudioPlaybackController.LyricsResolution(
                lyrics: nil,
                staySilent: true
            )
        }
        // Background prefetch (next track + bulk sweep) skips the expensive
        // LRCLIB title-only fallback to keep the shared rate limiter clear for
        // the visible track; the visible resolve still runs it on-demand.
        guard let resolution = await resolveSyncedLyrics(
            for: track,
            provider: provider,
            isAuthorized: isAuthorized,
            allowTitleOnlyFallback: context == .visible
        ), !Task.isCancelled, isAuthorized(), resolution.isAuthoritative else { return unavailable }
        // Only a positive or a complete, reachable negative may update either cache.
        await LyricsMemoCache.shared.set(resolution.lyrics, for: key)
        guard !Task.isCancelled, isAuthorized() else { return unavailable }
        await LyricsDiskCache.shared.store(resolution.lyrics, for: key)
        guard !Task.isCancelled, isAuthorized() else { return unavailable }
        return AudioPlaybackController.LyricsResolution(lyrics: resolution.lyrics)
    }
}

/// Background re-check for a track whose visible state is `.silent`. Honours
/// a per-track debounce (`refreshDebounce`) so playing the same instrumental
/// repeatedly costs at most one network round-trip per debounce window, and
/// returns lyrics only when the fresh lookup actually found something the
/// cache didn't have — never re-flashes "No lyrics found".
///
/// On a successful find, updates both cache layers so future plays resolve
/// from L1/L2 with the new lyrics, no extra refresh needed. On a still-empty
/// result, `touch`es the disk entry so the debounce clock resets and we
/// don't re-check this track again until the next window.
@MainActor
func lyricsRefresher(for provider: any MusicProvider, isAuthorized: @escaping @MainActor () -> Bool = { true })
    -> AudioPlaybackController.LyricsRefresher {
    { track in
        guard !Task.isCancelled, isAuthorized() else { return nil }
        let key = lyricsCacheKey(for: track)
        // Skip if we recently re-checked. 7 days is long enough that an
        // instrumental track on heavy rotation costs effectively zero network
        // traffic, short enough that a newly-uploaded LRCLIB record surfaces
        // within a week of any future play of the song.
        let refreshDebounce: TimeInterval = 60 * 60 * 24 * 7
        if let age = await LyricsDiskCache.shared.entryAge(key), age < refreshDebounce {
            return nil
        }
        guard !Task.isCancelled, isAuthorized() else { return nil }
        // This re-checks the track the user is currently looking at (it went
        // `.silent`), so it earns the full title-only fallback like a visible
        // resolve.
        guard let resolution = await resolveSyncedLyrics(
            for: track,
            provider: provider,
            isAuthorized: isAuthorized,
            allowTitleOnlyFallback: true
        ), !Task.isCancelled, isAuthorized(), resolution.isAuthoritative else { return nil }
        if let lyrics = resolution.lyrics {
            // Found new lyrics — promote into both caches so the next play
            // resolves them instantly from L2 with no refresh needed.
            await LyricsMemoCache.shared.set(lyrics, for: key)
            guard !Task.isCancelled, isAuthorized() else { return nil }
            await LyricsDiskCache.shared.store(lyrics, for: key)
            return !Task.isCancelled && isAuthorized() ? lyrics : nil
        } else {
            // Still nothing — reset the debounce clock without changing the
            // stored answer so we don't re-check again for another week.
            await LyricsDiskCache.shared.touch(key)
            return nil
        }
    }
}

@MainActor
private func resolveSyncedLyrics(
    for track: MusicTrack,
    provider: any MusicProvider,
    isAuthorized: @escaping @MainActor () -> Bool,
    allowTitleOnlyFallback: Bool
) async -> MusicLyricsLookup.Resolution? {
    do {
        return try await MusicLyricsLookup.resolve(
            track: track, policy: .parallelSynced(allowTitleOnlyFallback: allowTitleOnlyFallback),
            isCurrent: isAuthorized,
            allowsFallback: {
                UserDefaults.standard.object(forKey: MusicLyricsPreference.storageKey) as? Bool
                    ?? MusicLyricsPreference.defaultEnabled
            },
            server: { try await provider.lyrics(for: track.id) }
        ) { artist, allowTitleOnlyFallback in
            await LRCLIBLyricsProvider().lyricsWithStatus(
                title: track.title, artist: artist, album: track.albumTitle, duration: track.duration,
                allowTitleOnlyFallback: allowTitleOnlyFallback
            )
        }
    } catch {
        // Never cache or announce a failed, cancelled or unauthorized lookup as missing.
        return nil
    }
}
#endif

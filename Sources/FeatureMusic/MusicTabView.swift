#if canImport(SwiftUI) && canImport(AVFoundation)
import SwiftUI
import CoreModels
import CoreUI
import MetadataKit
import CoreNetworking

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
    @Environment(NavigationChromeModel.self) private var navigationChrome: NavigationChromeModel?
    /// With sidebar tabs, a cover inside the Music stack can wait for a Back press before
    /// presenting. Host it on the root tab view.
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
        .environment(\.openNowPlaying) { showNowPlaying = true }
        #if !os(tvOS)
        .onChange(of: controller.playbackStartToken) { _, _ in
            showNowPlaying = true
        }
        #endif
        .reportsNavigationDepth(navigation.path.count, to: navigationChrome)
    }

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
        #if os(tvOS)
        showNowPlaying = true
        #endif
    }

}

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
                #if !os(tvOS)
                .onChange(of: controller.playbackStartToken) { showNowPlaying = true }
                #endif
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
        // Pushed destinations do not reliably inherit the stack's custom environment action
        // and can silently fall back to the no-op.
        .environment(\.openNowPlaying) { showNowPlaying = true }
    }
}

// MARK: - Playback starting helper

@MainActor
public func playMusicQueue(
    _ tracks: [MusicTrack], startingAt index: Int, from source: ResolvedMusicAccount,
    using controller: AudioPlaybackController, authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving,
    shuffled: Bool = false,
    isAuthorized: @escaping @MainActor () -> Bool
) {
    guard isAuthorized(), tracks.indices.contains(index),
          tracks.allSatisfy({ $0.sourceAccountID == source.accountID }) else { return }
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

@MainActor
func playbackReporter(for provider: any MusicProvider, isAuthorized: @escaping @MainActor () -> Bool = { true })
    -> AudioPlaybackController.PlaybackReporter? {
    guard let media = provider as? MediaProvider else {
        PlozzLog.playback.debug("Music playback reporting disabled — provider is not a MediaProvider")
        return nil
    }
    return { track, event, positionSeconds, durationSeconds in
        guard isAuthorized() else { return }
        if event == .start { CommunityInsights.shared.source(provider: media) }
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

/// Track IDs are unique only within a server, so a bare ID can return another account's lyrics or
/// cached miss.
private func lyricsCacheKey(for track: MusicTrack) -> String {
    if let account = track.sourceAccountID, !account.isEmpty {
        return "\(account)::\(track.id)"
    }
    return track.id
}

@MainActor
func lyricsResolver(for provider: any MusicProvider, isAuthorized: @escaping @MainActor () -> Bool = { true })
    -> AudioPlaybackController.LyricsResolver {
    { track, context in
        let unavailable = AudioPlaybackController.LyricsResolution(lyrics: nil, staySilent: true)
        guard !Task.isCancelled, isAuthorized() else { return unavailable }
        let key = lyricsCacheKey(for: track)
        if let cached = await LyricsMemoCache.shared.value(for: key) {
            guard !Task.isCancelled, isAuthorized() else { return unavailable }
            return AudioPlaybackController.LyricsResolution(
                lyrics: cached,
                staySilent: cached == nil
            )
        }
        if let cached = await LyricsDiskCache.shared.cached(key) {
            guard !Task.isCancelled, isAuthorized() else { return unavailable }
            await LyricsMemoCache.shared.set(cached, for: key)
            guard !Task.isCancelled, isAuthorized() else { return unavailable }
            return AudioPlaybackController.LyricsResolution(
                lyrics: cached,
                staySilent: cached == nil
            )
        }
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
        guard let resolution = await resolveSyncedLyrics(
            for: track,
            provider: provider,
            isAuthorized: isAuthorized,
            allowTitleOnlyFallback: context == .visible
        ), !Task.isCancelled, isAuthorized(), resolution.isAuthoritative else { return unavailable }
        await LyricsMemoCache.shared.set(resolution.lyrics, for: key)
        guard !Task.isCancelled, isAuthorized() else { return unavailable }
        await LyricsDiskCache.shared.store(resolution.lyrics, for: key)
        guard !Task.isCancelled, isAuthorized() else { return unavailable }
        return AudioPlaybackController.LyricsResolution(lyrics: resolution.lyrics)
    }
}

@MainActor
func lyricsRefresher(for provider: any MusicProvider, isAuthorized: @escaping @MainActor () -> Bool = { true })
    -> AudioPlaybackController.LyricsRefresher {
    { track in
        guard !Task.isCancelled, isAuthorized() else { return nil }
        let key = lyricsCacheKey(for: track)
        let refreshDebounce: TimeInterval = 60 * 60 * 24 * 7
        if let age = await LyricsDiskCache.shared.entryAge(key), age < refreshDebounce {
            return nil
        }
        guard !Task.isCancelled, isAuthorized() else { return nil }
        guard let resolution = await resolveSyncedLyrics(
            for: track,
            provider: provider,
            isAuthorized: isAuthorized,
            allowTitleOnlyFallback: true
        ), !Task.isCancelled, isAuthorized(), resolution.isAuthoritative else { return nil }
        if let lyrics = resolution.lyrics {
            await LyricsMemoCache.shared.set(lyrics, for: key)
            guard !Task.isCancelled, isAuthorized() else { return nil }
            await LyricsDiskCache.shared.store(lyrics, for: key)
            return !Task.isCancelled && isAuthorized() ? lyrics : nil
        } else {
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
        return nil
    }
}
#endif

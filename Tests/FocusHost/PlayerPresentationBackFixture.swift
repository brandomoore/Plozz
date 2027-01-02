import CoreModels
import CoreUI
import FeatureHomeCore
import Foundation
import Observation
import SwiftUI
import UIKit
@testable import AppShell
@testable import FeaturePlayback

@MainActor
struct PlayerPresentationBackFixture: View {
    @State private var state = PlayerPresentationBackState()
    @State private var presented = false
    @State private var started = false
    @State private var dismissed = false
    @State private var sawTimelineOnlyJump = false

    var body: some View {
        VStack {
            if dismissed {
                Text(verbatim: "Player dismissed")
                    .accessibilityIdentifier("player-back-dismissed")
                if ProcessInfo.processInfo.arguments.contains("--player-info-reopen") {
                    Button("Reopen same video") {
                        dismissed = false
                        presented = true
                    }
                    .accessibilityIdentifier("player-info-reopen")
                }
                evidence
            } else {
                Text(verbatim: "Preparing player")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .fullScreenCover(isPresented: $presented, onDismiss: { dismissed = true }) {
            PlayerPresentation(
                request: PlayRequest(
                    item: state.playlist?.items[0] ?? state.provider.movie,
                    startPosition: state.provider.nextEpisode == nil ? max(0, (state.provider.marker?.start ?? 0) - 4) : 7195,
                    versionPreferences: state.preferences, playlist: state.playlist
                ),
                make: { request, _, _ in state.makePlayer(request) },
                makeFailover: { _, _ in nil },
                showDiagnostics: false,
                themePalette: .dark,
                versionPreferences: state.preferences,
                prepareVersion: { choice, item in
                    state.choice = choice
                    if state.rateLimitNextPreparation {
                        state.rateLimitNextPreparation = false
                        throw AppError.rateLimited(retryAfter: nil)
                    }
                    do {
                        return try await choice.prepare(
                            item,
                            provider: state.provider,
                            settings: state.settings,
                            preferences: state.preferences
                        )
                    } catch is CancellationError {
                        state.preparationCancelled = true
                        throw CancellationError()
                    }
                },
                versionAuthorizationScope: ["player-back-fixture"]
            )
            .overlay(alignment: .topLeading) {
                evidence.allowsHitTesting(false)
            }
        }
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.colorScheme, .dark)
        .environment(\.themePalette, .dark)
        .onReceive(
            NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)
        ) { notification in
            guard let context = notification.userInfo?[
                UIFocusSystem.focusUpdateContextUserInfoKey
            ] as? UIFocusUpdateContext else { return }
            state.surfaceFocused = context.nextFocusedItem is PlayerInputView
        }
        .task {
            guard ProcessInfo.processInfo.environment["PLOZZ_UP_NEXT_END_NOTIFICATION"] != nil else { return }
            await state.endGate.wait()
            if !Task.isCancelled { state.engine.onEnded?() }
        }
        .task {
            guard !started else { return }
            started = true
            presented = true
        }
    }

    private var evidence: some View {
        VStack(alignment: .leading) {
            marker("player-back-phase", state.player?.phase == .ready ? "ready" : "pending")
            marker("player-back-make-count", String(state.makeCount))
            marker("player-back-load-count", String(state.engine.loadCount))
            marker("player-back-paused", String(state.engine.isPaused))
            if let decision = state.engine.spatialDecision {
                marker("player-spatial-boost-decision", String(decision))
            }
            marker("player-back-stop-count", String(state.engine.stopCount))
            marker("player-back-preparing", String(state.choice?.isPreparing == true))
            marker("player-back-cancelled", String(state.preparationCancelled))
            marker("player-back-surface-focus", String(state.surfaceFocused))
            marker("player-back-controls", String(state.player?.controls.controlsVisible == true))
            marker("player-back-panel", String(state.player?.controls.isPanelOpen == true))
            if ProcessInfo.processInfo.arguments.contains("--observe-jump-timeline"), let controls = state.player?.controls {
                let timelineVisible = controls.subtitleLayout.frame(for: .timeline) != nil
                marker("player-jump-timeline-finished", String(sawTimelineOnlyJump && !timelineVisible))
                    .onChange(of: timelineVisible) { _, visible in
                        if visible && controls.skipGesture.hintVisible && !controls.controlsVisible
                            && controls.subtitleLayout.frame(for: .transport) == nil {
                            sawTimelineOnlyJump = true
                        }
                    }
            }
            if state.provider.nextEpisode != nil {
                marker("player-back-selected-version", state.selectedVersion ?? "none")
            }
            if let player = state.player, state.provider.marker != nil || state.provider.nextEpisode != nil {
                marker("player-marker-playhead", String(Int(player.controls.currentSeconds)))
                marker("player-marker-focus", NSCoder.string(for: nativeFocusFrame))
                marker("player-marker-deadline", player.controls.autoSkipAtSeconds.map { String(Int(ceil($0))) } ?? "none")
            }
        }
        .font(.caption2)
    }

    private func marker(_ identifier: String, _ value: String) -> some View {
        Text(verbatim: value).accessibilityIdentifier(identifier)
    }

    private var nativeFocusFrame: CGRect {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows).first(where: \.isKeyWindow),
              let item = UIFocusSystem(for: window)?.focusedItem else { return .zero }
        if let view = item as? UIView { return view.convert(view.bounds, to: window) }
        var parent = item.parentFocusEnvironment
        while let current = parent {
            if let container = current.focusItemContainer {
                return container.coordinateSpace.convert(item.frame, to: window)
            }
            parent = current.parentFocusEnvironment
        }
        return .zero
    }
}

@MainActor
@Observable
private final class PlayerPresentationBackState {
    let defaults: UserDefaults
    let settings: PlaybackSettingsModel
    let preferences: VersionPreferenceStore
    let provider: PlayerPresentationBackProvider
    var playlist: VideoPlaylistPlaybackContext?
    let engine = PlayerPresentationBackEngine()
    let endGate = FixtureLoadGate(notificationKey: "PLOZZ_UP_NEXT_END_NOTIFICATION")
    let neighborGate = FixtureLoadGate(notificationKey: "PLOZZ_UP_NEXT_NEIGHBOR_NOTIFICATION")
    var player: PlayerViewModel?
    var choice: PlaybackVersionChoiceModel?
    var makeCount = 0
    var preparationCancelled = false
    var rateLimitNextPreparation = ProcessInfo.processInfo.arguments.contains("--player-rate-limited")
    var surfaceFocused = false
    var selectedVersion: String?

    init() {
        let suite = "com.thatcube.Plozz.FocusHost.PlayerPresentationBack"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        self.defaults = defaults
        let settings = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults))
        let arguments = ProcessInfo.processInfo.arguments
        settings.settings.versionSelectionMode = arguments.contains("--first-version-choice") ? nil : .askEveryTime
        settings.settings.useCommunityMarkers = false
        settings.settings.fadeOnDynamicRangeChange = false
        settings.settings.fadeOnFrameRateChange = false
        self.settings = settings
        preferences = VersionPreferenceStore(defaults: defaults)
        if arguments.contains("--player-up-next-versions") {
            settings.settings.setSkipMarkersEnabled(true)
            settings.settings.resumeRewindInterval = .off
            let endsUnderCard = arguments.contains("--player-up-next-ends")
            settings.settings.setConfiguredSkipMode(endsUnderCard ? .on : .autoDelay, for: .credits, category: .tvShow)
        }
        let markerKind = arguments.first { $0.hasPrefix("--player-marker=") }
            .flatMap { MediaSegment.Kind(rawValue: String($0.dropFirst("--player-marker=".count))) }
        if let markerKind {
            settings.settings.setSkipMarkersEnabled(true)
            let delayed = arguments.contains("--delayed-skip")
            settings.settings.setConfiguredSkipMode(delayed ? .autoDelay : .on, for: markerKind, category: .movie)
            if delayed {
                settings.settings.setSkipAutomaticDelay(10, for: markerKind, category: .movie)
            }
        }
        provider = PlayerPresentationBackProvider(
            holdDetails: arguments.contains("--player-back-hold-details"),
            offerVersions: arguments.contains("--player-back-versions"),
            offersNextEpisode: arguments.contains("--player-up-next-versions"),
            playlistMovies: arguments.contains("--playlist-up-next"),
            marker: markerKind.map {
                MediaSegment(kind: $0, start: $0 == .credits ? 350 : 5, end: $0 == .credits ? 420 : 65)
            }
        )
        if provider.playlistMovies {
            playlist = VideoPlaylistPlaybackContext(origin: .init(
                playlistID: "playlist", accountID: "fixture", index: 0, totalCount: 2,
                item: provider.movie.taggingSource("fixture")
            ), provider: provider)
            settings.settings.autoPlayNextPlaylistItem = false
        }
        if arguments.contains("--remember-720p"), let next = provider.nextEpisode,
           let version = next.versions.first(where: { $0.id == "low" }) {
            preferences.rememberVersion(version, forTitle: DetailPlaybackSelection.versionPreferenceKey(for: next))
        }
    }

    func makePlayer(_ request: PlayRequest) -> PlayerViewModel {
        makeCount += 1
        selectedVersion = request.item.selectedVersionID
        let next = request.item.id == provider.movie.id ? provider.nextEpisode : nil
        let engine = self.engine
        let player = PlayerViewModel(
            provider: provider,
            itemID: request.item.id,
            mediaSourceID: request.item.selectedVersionID,
            behavior: SubtitleBehavior(
                preferredSubtitleLanguage: "eng",
                autoDownloadSubtitles: false
            ),
            playbackSettings: settings.settings,
            startPosition: request.startPosition,
            engineFactory: provider.marker == nil
                ? EngineFactory(makeNative: { _ in engine })
                : EngineFactory(makeNative: { NativeVideoEngine(style: $0, startsMuted: true) }),
            preferencesStore: PlaybackPreferencesStore(defaults: defaults),
            neighborResolver: { [neighborGate] in
                await neighborGate.wait()
                return (nil, next)
            }, playlistContext: request.playlist
        )
        self.player = player
        return player
    }
}

private struct PlayerPresentationBackProvider: MediaProvider, CapabilityReporting {
    private let preparationGate = FixtureLoadGate(notificationKey: "PLOZZ_PLAYER_PREPARATION_NOTIFICATION")
    let holdDetails: Bool
    let offerVersions: Bool
    var offersNextEpisode = false
    var playlistMovies = false
    var marker: MediaSegment? = nil
    let kind: ProviderKind = .jellyfin
    let capabilities: ProviderCapability = [.video, .remoteSubtitles]
    let session = UserSession(
        server: MediaServer(
            id: "player-back-server", name: "Back fixture",
            baseURL: URL(string: "https://example.test")!, provider: .jellyfin
        ),
        userID: "fixture", userName: "Fixture",
        deviceID: "fixture", accessToken: "fixture"
    )

    var movie: MediaItem {
        MediaItem(
            id: "player-back-movie", title: offerVersions ? "Northern Lights · S1 E1" : "Back regression",
            kind: offersNextEpisode && !playlistMovies ? .episode : .movie,
            people: marker == nil ? [] : [MediaPerson(id: "actor", name: "Fixture actor", kind: "Actor")],
            runtime: marker == nil ? nil : 420,
            versions: offerVersions ? [
                MediaVersion(id: "low", fileName: "Northern.Lights.S01E01.720p.WEB-DL.mkv",
                             height: 720, videoCodec: "h264", videoRange: "SDR", audioCodec: "aac"),
                MediaVersion(id: "high", fileName: "Northern.Lights.S01E01.1080p.BluRay.mkv",
                             height: 1080, videoCodec: "h264", videoRange: "SDR", audioCodec: "dts")
            ] + (1...12).map { index in
                MediaVersion(id: "extra-\(index)", fileName: "Northern.Lights.S01E01.1080p.WEB.\(index).mkv",
                             height: 1080, videoCodec: "hevc", audioCodec: "eac3", audioChannels: 6)
            } : []
        )
    }

    var nextEpisode: MediaItem? {
        guard offersNextEpisode else { return nil }
        return MediaItem(id: "next", title: playlistMovies ? "Playlist movie" : "Next episode",
                         kind: playlistMovies ? .movie : .episode, versions: [
            MediaVersion(id: "high", height: 1080, videoRange: "SDR"),
            MediaVersion(id: "low", height: 720, videoRange: "SDR")
        ])
    }

    func item(id: String) async throws -> MediaItem {
        await preparationGate.wait()
        try Task.checkCancellation()
        if holdDetails { try await Task.sleep(for: .seconds(60)) }
        if let nextEpisode, id == nextEpisode.id { return nextEpisode }
        return movie
    }

    func playbackInfo(for itemID: String) async throws -> PlaybackRequest {
        if marker != nil {
            guard let video = Bundle.main.url(forResource: "live-continuity", withExtension: "mp4") else {
                throw AppError.notFound
            }
            return PlaybackRequest(item: movie, streamURL: video)
        }
        return PlaybackRequest(
            item: try await item(id: itemID), streamURL: URL(string: "https://example.test/unused.mp4")!
        )
    }

    func mediaSegments(for itemID: String) async throws -> [MediaSegment] {
        if offersNextEpisode, itemID == movie.id,
           ProcessInfo.processInfo.arguments.contains("--up-next-with-preview") {
            return [.init(kind: .credits, start: 7195, end: 7198)]
        }
        return marker.map { [$0] } ?? []
    }

    func remoteSubtitleSearch(
        itemID: String, language: String, preference: SubtitleSearchPreference
    ) async throws -> [RemoteSubtitle] {
        [RemoteSubtitle(id: "back-result", name: "Back regression subtitle", language: "eng")]
    }

    func downloadRemoteSubtitle(itemID: String, subtitleID: String) async throws {
        throw AppError.notFound
    }

    func libraries() async throws -> [MediaLibrary] { [] }
    func videoPlaylistMembers(of playlistID: String, page: PageRequest) async throws -> MediaPage {
        let members = [movie] + [nextEpisode].compactMap { $0 }
        return MediaPage(items: Array(members.dropFirst(page.startIndex).prefix(page.limit)),
                         startIndex: page.startIndex, totalCount: members.count)
    }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func items(
        in containerID: String, kind: MediaItemKind, page: PageRequest
    ) async throws -> MediaPage {
        MediaPage(items: [], startIndex: page.startIndex, totalCount: 0)
    }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

@MainActor
@Observable
private final class PlayerPresentationBackEngine: VideoEngine {
    var status: VideoEngineStatus = .idle
    var isPaused = true
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 7200
    var furthestObservedPosition: TimeInterval = 0
    var audioTracks: [MediaTrack] = []
    var subtitleTracks: [MediaTrack] = []
    var onProgress: (@MainActor () -> Void)?
    var onFailure: (@MainActor (AppError) -> Void)?
    var onEnded: (@MainActor () -> Void)?
    var onTracksChanged: (@MainActor () -> Void)?
    var onSubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var onSecondarySubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var onProbedSourceFactsChanged: (@MainActor (EngineProbedSourceFacts) -> Void)?
    var loadCount = 0
    var spatialBoostPrompt: SpatialBoostPrompt?
    var spatialDecision: Bool?
    var stopCount = 0
    var preventsDisplaySleep: Bool { false }
    var hasPresentedVideoFrame: Bool { status == .ready }
    private let output = UIView()
    private let frameGate = FixtureLoadGate(notificationKey: "PLOZZ_PLAYER_FRAME_NOTIFICATION")

    func load(request: PlaybackRequest, startPosition: TimeInterval) async {
        loadCount += 1
        await frameGate.wait()
        guard !Task.isCancelled else { return }
        if ProcessInfo.processInfo.arguments.contains("--player-spatial-boost") {
            spatialBoostPrompt = SpatialBoostPrompt(trackID: 1, level: .half)
        }
        currentTime = startPosition
        status = .ready
    }
    func resolveSpatialBoost(_ prompt: SpatialBoostPrompt, keepOn: Bool) {
        guard prompt == spatialBoostPrompt else { return }
        spatialDecision = keepOn
        spatialBoostPrompt = nil
    }
    func play() { isPaused = false }
    func pause() { isPaused = true }
    func seek(to seconds: TimeInterval) async { currentTime = seconds }
    func stop() {
        stopCount += 1
        status = .idle
    }
    func selectAudioTrack(_ track: MediaTrack?) {}
    func selectSubtitleTrack(_ track: MediaTrack?) {}
    func makeVideoOutputView() -> UIView { output }
}

@MainActor
struct DiscMenuInputFixture: View {
    @State private var fixture = DiscMenuInputFixtureState()

    var body: some View {
        DiscMenuPlayerContent(
            model: fixture.player, state: fixture.menu,
            dismiss: {}, showVideos: {}
        )
        .overlay(alignment: .topLeading) {
            Text(verbatim: fixture.keys.map(String.init).joined(separator: ","))
                .accessibilityIdentifier("disc-input-keys")
                .allowsHitTesting(false)
        }
    }
}

@MainActor
@Observable
private final class DiscMenuInputFixtureState {
    let player: PlayerViewModel
    let menu = DiscMenuPlaybackState()
    var keys: [UInt32] = []

    init() {
        let engine = PlayerPresentationBackEngine()
        player = PlayerViewModel(
            provider: PlayerPresentationBackProvider(holdDetails: false, offerVersions: false),
            itemID: "disc-input-fixture", engineFactory: .init(makeNative: { _ in engine })
        )
        menu.isActive = true
        menu.isOpening = false
        menu.isMenuVisible = true
        menu.sendKey = { [weak self] key in self?.keys.append(key) }
    }
}

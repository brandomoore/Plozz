import CoreModels
import CoreUI
import FeatureLiveTV
import FeatureLiveTVCore
import FeatureProfiles
import SwiftUI
import AVFoundation
#if os(iOS)
@testable import AppShelliOS
#endif
import FeaturePlayback
import Observation
import UIKit

struct LiveTVCategorySearchFixture: View {
    struct LabPreview {
        let url: URL
        let engine: LibraryLiveChannelEngine
    }

    let lab: LabPreview?
    let isActive: Bool
    @State private var profiles: ProfilesModel
    @State private var showsProfile = false
    @State private var isExpanded = false
    @State private var sourceSetup = ManagedProviderSetupRouter()
    private let namespace = "CategorySearch.\(UUID().uuidString)"
    private var palette: ThemePalette {
        ProcessInfo.processInfo.arguments.contains("--category-preview-light") ? .light : .dark
    }

    init(isActive: Bool = true, lab: LabPreview? = nil) {
        self.isActive = isActive
        self.lab = lab
        let defaults = UserDefaults(suiteName: "CategorySearchProfiles.\(UUID().uuidString)")!
        _profiles = State(initialValue: ProfilesModel(store: ProfileStore(defaults: defaults)))
    }

    var body: some View {
        NavigationStack {
            LiveTVView(
                isActive: isActive,
                preferencesStore: CategorySearchPreferences(),
                viewSettingsStore: CategorySearchSettings(lab: lab != nil),
                sourceStore: CategorySearchSources(),
                onExpandedChange: { isExpanded = $0 },
                allowsPlayback: !ProcessInfo.processInfo.arguments.contains("--category-playback-unavailable"),
                sourceLoader: CategorySearchLoader(guideTravel: lab != nil || ProcessInfo.processInfo.arguments.contains("--guide-travel")),
                preferencesNamespace: namespace,
                sourceApprovalContext: { [profiles] in LiveTVSourceApprovalContext(profiles: profiles) },
                onShowSettings: { showsProfile = true }
            ) { playback in
                #if os(iOS)
                CategoryPreviewPlayer(playback: playback)
                #else
                if let lab {
                    LiveChannelPlayerView(
                        channelID: playback.channel.id, title: playback.channel.name,
                        input: .stream(url: lab.url, httpHeaders: [:]), logoURL: nil, makeEngine: { lab.engine },
                        onPreviousChannel: playback.previousChannel, onNextChannel: playback.nextChannel,
                        isFavorite: false, canToggleFavorite: false, onToggleFavorite: {},
                        isExpanded: playback.isExpanded, isPreviewVisible: playback.isPreviewVisible,
                        isActive: playback.isPlaybackActive, onReturnToGuide: playback.returnToGuide,
                        onPlaybackStarted: playback.playbackStarted, reportingID: playback.reportingID,
                        onPlaybackUpdate: playback.playbackUpdate, onPlaybackFailed: playback.playbackFailed,
                        isAudible: false
                    )
                } else if ProcessInfo.processInfo.arguments.contains("--category-live-preview") {
                    CategoryPreviewPlayer(playback: playback)
                } else {
                    Color.black
                        .accessibilityIdentifier("category-search-playback")
                        .accessibilityLabel(Text(playback.channel.name))
                        .accessibilityValue(Text(verbatim: playback.input.isArchive ? "Replay" : (playback.isExpanded ? "Fullscreen" : "Preview")))
                }
                #endif
            }
        }
        .environment(profiles)
        .environment(\.managedProviderSetupRouter,
                     ProcessInfo.processInfo.arguments.contains("--category-managed-source-setup") ? sourceSetup : nil)
        .overlay(alignment: .bottomLeading) {
            if let request = sourceSetup.request {
                Text(verbatim: request.mode.rawValue)
                    .accessibilityIdentifier("category-source-setup-request")
                    .allowsHitTesting(false)
            }
        }
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.themePalette, palette)
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        .preferredColorScheme(palette.isLight ? .light : .dark)
        .background { AppBackground(palette: palette) }
        #if os(iOS)
        .liveChannelSystemOverlays()
        .plozziOSLivePlayerOrientation(
            isPresented: isExpanded,
            orientation: ProcessInfo.processInfo.arguments.contains("--category-preview-landscape") ? .landscape
                : (ProcessInfo.processInfo.arguments.contains("--category-preview-portrait") ? .portrait : .auto)
        )
        .environment(\.plozzMetrics, .touch(density: .standard))
        .sheet(isPresented: $showsProfile) {
            Text("Profile settings").accessibilityIdentifier("category-search-profile-settings")
        }
        #endif
    }
}

private struct CategoryPreviewPlayer: View {
    let playback: LiveTVPlayback
    @State private var engine: CategoryPreviewEngine
    @State private var playbackEngine: LibraryLiveChannelEngine
    @State private var expansions = 0

    init(playback: LiveTVPlayback) {
        self.playback = playback
        let engine = CategoryPreviewEngine()
        _engine = State(initialValue: engine)
        _playbackEngine = State(initialValue: LibraryLiveChannelEngine(engine: engine))
    }

    var body: some View {
        LiveChannelPlayerView(
            channelID: playback.channel.id, title: playback.channel.name,
            input: playback.input, logoURL: nil, makeEngine: { playbackEngine },
            onPreviousChannel: playback.previousChannel, onNextChannel: playback.nextChannel,
            isFavorite: false, canToggleFavorite: false, onToggleFavorite: {},
            isExpanded: playback.isExpanded, isPreviewVisible: playback.isPreviewVisible, onExpandPreview: {
                expansions += 1
                playback.expandPreview()
            },
            previewReflectionHeight: playback.previewReflectionHeight,
            previewTopReflectionHeight: playback.previewTopReflectionHeight,
            previewLeadingReflectionWidth: playback.previewLeadingReflectionWidth,
            previewTrailingReflectionWidth: playback.previewTrailingReflectionWidth,
            isActive: playback.isPlaybackActive, onReturnToGuide: playback.returnToGuide,
            onPlaybackStarted: playback.playbackStarted, reportingID: playback.reportingID,
            countsAsWatching: playback.countsAsWatching, program: playback.program
        )
        .background {
            Color.clear
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Video bounds")
                .accessibilityIdentifier("category-preview-video-bounds")
        }
        .overlay(alignment: .topLeading) {
            VStack {
                Text("Loads: \(engine.loads)")
                    .accessibilityIdentifier("category-preview-loads")
                Text("Expands: \(expansions)")
                    .accessibilityIdentifier("category-preview-expands")
                Text(engine.identity.uuidString)
                    .accessibilityIdentifier("category-preview-engine")
                if playback.input.isArchive, let program = playback.program {
                    Text(verbatim: program.title)
                        .accessibilityIdentifier("category-archive-title")
                }
                Text(engine.liveSnapshot.firstFrameReady && playbackEngine.hasPresentedVideoFrame
                    ? "Frame: ready" : "Frame: waiting")
                    .accessibilityIdentifier("category-preview-frame")
            }
            .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("category-search-playback")
        .accessibilityLabel(Text(playback.channel.name))
        .accessibilityValue(Text(verbatim: playback.input.isArchive ? "Replay" : (playback.isExpanded ? "Fullscreen" : "Preview")))
    }
}

@MainActor @Observable
private final class CategoryPreviewEngine: LiveChannelEngine {
    let identity = UUID()
    @ObservationIgnored private let native = NativeVideoEngine(startsMuted: true)
    var videoAspectRatio: Double? { native.videoAspectRatio }
    var nowPlayingPlayer: AVPlayer? { native.nowPlayingPlayer }
    var hasPresentedVideoFrame: Bool { native.hasPresentedVideoFrame }
    var loads = 0
    var liveSnapshot = LiveChannelEngineSnapshot(
        phase: .idle, firstFrameReady: false, position: 100, bufferedPosition: 120,
        seekableRange: 0...1800, behindLiveSeconds: 0, route: .localHLS
    )
    var status = VideoEngineStatus.idle
    var isPaused = false
    var currentTime: TimeInterval { 100 }
    var duration: TimeInterval { 1800 }
    var furthestObservedPosition: TimeInterval { 100 }
    var audioTracks: [MediaTrack] { [] }
    var subtitleTracks: [MediaTrack] { [] }
    var currentAudioTrackID: Int? { nil }
    @ObservationIgnored var onProgress: (@MainActor () -> Void)?
    @ObservationIgnored var onFailure: (@MainActor (AppError) -> Void)?
    @ObservationIgnored var onEnded: (@MainActor () -> Void)?
    @ObservationIgnored var onTracksChanged: (@MainActor () -> Void)?
    @ObservationIgnored var onProbedSourceFactsChanged: (@MainActor (EngineProbedSourceFacts) -> Void)?
    @ObservationIgnored var onSubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    @ObservationIgnored var onSecondarySubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    @ObservationIgnored var onLiveSourceReset: (@MainActor () -> Void)?

    init() {
        native.onProgress = { [weak self] in
            guard let self else { return }
            liveSnapshot.firstFrameReady = native.hasPresentedVideoFrame
            onProgress?()
        }
        native.onFailure = { [weak self] error in
            guard let self else { return }
            status = .failed(error)
            liveSnapshot.phase = .failed
            onFailure?(error)
        }
    }

    func loadLive(url: URL, httpHeaders: [String: String]) async {
        loads += 1
        status = .loading
        liveSnapshot.phase = .loading
        liveSnapshot.firstFrameReady = false
        let name = ProcessInfo.processInfo.arguments.contains("--category-preview-dim")
            ? "live-continuity-dim" : "live-continuity"
        guard let fixture = Bundle.main.url(forResource: name, withExtension: "mp4") else {
            preconditionFailure("The category preview fixture video is missing.")
        }
        await native.load(request: PlaybackRequest(
            item: MediaItem(id: "preview", title: "Synthetic video", kind: .movie), streamURL: fixture
        ), startPosition: 0)
        guard !Task.isCancelled else { return }
        status = native.status
        isPaused = false
        liveSnapshot.phase = native.status == .ready ? .playing : .failed
    }
    func load(request: PlaybackRequest, startPosition: TimeInterval) async {}
    func play() { native.play(); isPaused = false; liveSnapshot.phase = .playing }
    func pause() { native.pause(); isPaused = true; liveSnapshot.phase = .paused }
    func stop() {
        native.stop()
        status = .idle
        liveSnapshot.phase = .idle
        liveSnapshot.firstFrameReady = false
    }
    func seek(to seconds: TimeInterval) async {}
    func seekToLiveEdge() async {}
    func selectAudioTrack(_ track: MediaTrack?) {}
    func selectSubtitleTrack(_ track: MediaTrack?) {}
    func makeVideoOutputView() -> UIView {
        native.makeVideoOutputView()
    }
}

private final class CategorySearchPreferences: LiveTVPreferencesStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var preferences = LiveTVPreferences()

    func load() throws -> LiveTVPreferences { lock.withLock { preferences } }
    func save(_ preferences: LiveTVPreferences) throws { lock.withLock { self.preferences = preferences } }
}

private struct CategorySearchSettings: LiveTVViewSettingsStoring {
    let lab: Bool

    func load() -> LiveTVViewSettings {
        .init(autoPreview: lab || ProcessInfo.processInfo.arguments.contains("--category-live-preview"),
              hasChosenAutoPreview: true,
              startsWithCategories: !lab && !ProcessInfo.processInfo.arguments.contains("--category-search-guide-first"))
    }
    func save(_ settings: LiveTVViewSettings) {}
}

private struct CategorySearchSources: LiveTVSourcesStoring {
    func load() throws -> LiveTVSourcesConfiguration {
        var sources = LiveTVSourcesConfiguration(playlists: [
            .init(id: "category-search",
                  name: ProcessInfo.processInfo.arguments.contains("--category-long-source-name")
                    ? "Sample Television International Network" : "Sample TV",
                  playlistURL: URL(string: "https://fixture.invalid/channels.m3u")!,
                  guideURLs: ProcessInfo.processInfo.arguments.contains("--category-no-guide")
                    ? [] : [URL(string: "https://fixture.invalid/guide.xml")!])
        ])
        if ProcessInfo.processInfo.arguments.contains("--category-multiple-sources") {
            sources.playlists += [
                .init(id: "local", name: "Local TV",
                      playlistURL: URL(string: "https://fixture.invalid/local.m3u")!),
                .init(id: "paused", name: "Paused TV",
                      playlistURL: URL(string: "https://fixture.invalid/paused.m3u")!, isEnabled: false)
            ]
        }
        if ProcessInfo.processInfo.arguments.contains("--category-disabled-source") {
            sources.playlists.append(
                .init(id: "paused", name: "Paused TV",
                      playlistURL: URL(string: "https://fixture.invalid/paused.m3u")!, isEnabled: false)
            )
        }
        return sources
    }

    func save(_ configuration: LiveTVSourcesConfiguration) throws {}
}

private struct CategorySearchLoader: LiveTVSourceLoading {
    let guideTravel: Bool

    func loadPlaylist(from url: URL) async throws -> LiveTVPlaylistImport {
        if ProcessInfo.processInfo.arguments.contains("--category-search-failure") {
            throw URLError(.cannotConnectToHost)
        }
        if url.lastPathComponent == "local.m3u" {
            return try LiveTVPlaylistParser(baseURL: url).parse("""
            #EXTM3U
            #EXTINF:-1 tvg-id="local-sport" group-title="Sports",Local Sport
            https://fixture.invalid/local-sport.m3u8
            #EXTINF:-1 tvg-id="local-music" group-title="Music",Local Music
            https://fixture.invalid/local-music.m3u8
            """)
        }
        if guideTravel {
            let entries = (1...240).map { index in
                """
                #EXTINF:-1 tvg-id="travel-\(index)" group-title="Channels",Channel \(String(format: "%03d", index))
                https://fixture.invalid/travel-\(index).m3u8
                """
            }
            return try LiveTVPlaylistParser(baseURL: url).parse("#EXTM3U\n" + entries.joined(separator: "\n"))
        }
        if ProcessInfo.processInfo.arguments.contains("--category-scroll-content") {
            let entries = (1...80).map { index in
                """
                #EXTINF:-1 tvg-id="scroll-\(index)" group-title="Category \(String(format: "%02d", index))",Channel \(String(format: "%02d", index))
                https://fixture.invalid/scroll-\(index).m3u8
                """
            }
            return try LiveTVPlaylistParser(baseURL: url).parse("#EXTM3U\n" + entries.joined(separator: "\n"))
        }
        return try LiveTVPlaylistParser(baseURL: url).parse("""
        #EXTM3U
        #EXTINF:-1 tvg-id="arena" group-title="Sports" catchup="append" catchup-days="2" catchup-source="?utc={utc}&duration={duration}",Arena One
        https://fixture.invalid/arena.m3u8
        #EXTINF:-1 tvg-id="stadium" group-title="Sports",Stadium Live
        https://fixture.invalid/stadium.m3u8
        #EXTINF:-1 tvg-id="world" group-title="International Sports",World Arena
        https://fixture.invalid/world.m3u8
        #EXTINF:-1 tvg-id="report" group-title="Entertainment",Sports Report
        https://fixture.invalid/report.m3u8
        #EXTINF:-1 tvg-id="news" group-title="News",Daily News
        https://fixture.invalid/news.m3u8
        """)
    }

    func loadGuide(
        from url: URL, channels: [LiveTVChannel], now: Date
    ) async throws -> LiveTVGuideImport {
        let start = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 1_800) * 1_800)
        let historyStart = start.addingTimeInterval(-7_200)
        let titles = ["Matchday Live", "Championship Highlights", "World Sports", "The Sports Review", "News Today"]
        let slots = guideTravel ? 48 : 4
        let scheduled = channels.enumerated().filter {
            !ProcessInfo.processInfo.arguments.contains("--guide-remote-arrival") || $0.offset.isMultiple(of: 2)
        }
        let probesProgress = ProcessInfo.processInfo.arguments.contains("--guide-progress-edges")
        let programs = scheduled.flatMap { index, channel in
            var listings = (0..<slots).map { slot in
                LiveTVProgram(
                    id: "\(channel.id)-\(slot)", channelID: channel.id,
                    title: slot.isMultiple(of: 2) ? titles[index % titles.count] : "Weekend Highlights",
                    subtitle: "", start: start.addingTimeInterval(Double(slot) * 1_800),
                    end: start.addingTimeInterval(Double(slot + 1) * 1_800)
                )
            }
            if channel.replayAvailability != nil {
                listings.insert(LiveTVProgram(
                    id: "\(channel.id)-earlier", channelID: channel.id, title: "Morning Warmup",
                    subtitle: "", start: historyStart, end: historyStart.addingTimeInterval(1_800)
                ), at: 0)
            }
            if probesProgress, index == 2 || index == 4 {
                let split = start.addingTimeInterval(now.timeIntervalSince(start) / 2)
                listings.removeFirst()
                let previous = LiveTVProgram(
                    id: "\(channel.id)-previous", channelID: channel.id, title: "Previous", subtitle: "",
                    start: start, end: split
                )
                listings.insert(previous, at: 0)
                if index == 2 {
                    listings.insert(LiveTVProgram(
                        id: "\(channel.id)-current", channelID: channel.id, title: "Current", subtitle: "",
                        start: split, end: start.addingTimeInterval(1_800)
                    ), at: 1)
                }
            }
            return listings
        }
        return .init(
            programs: programs, matchedChannelCount: scheduled.count,
            guideChannelCount: scheduled.count, programCount: programs.count,
            coverageStart: programs.map(\.start).min() ?? start,
            coverageEnd: start.addingTimeInterval(Double(slots) * 1_800)
        )
    }
}

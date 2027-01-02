#if os(macOS)
import AetherEngine
import AppKit
import AVKit
import Combine
import CoreModels
import struct CoreModels.MusicTrack
import CoreNetworking
import EngineTransport
import MediaTransportCore
import MediaPlayer
import SharedRendering
import SwiftUI
import UniformTypeIdentifiers

package enum MacPlaybackRequest {
    case video(PlaybackRequest)
    case audio(AudioPlaybackRequest)
    case live(any LiveTVStreamLease)

    package var playbackSource: PlaybackSource? {
        switch self {
        case .video(let video): video.playbackSource
        case .audio(let audio): audio.playbackSource
        case .live(let lease): lease.playbackSource
        }
    }

    package var streamURL: URL? {
        switch self {
        case .video(let video): video.streamURL
        case .audio(let audio): audio.streamURL
        case .live: nil
        }
    }

    var startPosition: Double {
        switch self {
        case .video(let video): video.startPosition
        case .audio(let audio): audio.startPosition
        case .live: 0
        }
    }

    var reportingIdentity: (String, String?)? {
        switch self {
        case .video(let video): video.suppressOrdinaryWatchReporting ? nil : (video.item.id, video.playSessionID)
        case .audio(let audio): (audio.track.id, audio.playSessionID)
        case .live: nil
        }
    }

    package func release(on provider: any MediaProvider, reportedStop: Bool = false) async {
        switch self {
        case .live(let lease): await lease.close()
        case .video(let video):
            if let sessionID = video.playSessionID, let source = provider as? any VideoPlaybackSessionReleasing {
                if !reportedStop {
                    do { try await source.releaseVideoPlaybackSession(itemID: video.item.id, sessionID: sessionID) }
                    catch { PlozzLog.playback.error("Couldn’t release the Mac video session.") }
                }
                if sessionID == video.streamingSessionID { return }
            }
            if let source = provider as? any StreamingQualityProviding, video.streamingSessionID != nil {
                await source.releaseStreamingSession(video)
            }
        case .audio: break
        }
    }
}

@MainActor @Observable
package final class MacPlayer {
    let engine: AetherEngine
    let pip = MacPictureInPicture()
    let songs = MacPlayerSongs()
    private let originalTitle: String
    package var episodeTitle: (@MainActor () -> String)?
    package var title: String { episodeTitle?() ?? originalTitle } // l10n:content — current media title
    package var panelContent: (any MacPlayerPanelContent)?
    package var preferences: PlaybackSettingsModel?
    @ObservationIgnored private var trackMemory: SeriesTrackMemory?
    @ObservationIgnored private var initialSubtitles: AnyCancellable?
    @ObservationIgnored package var onVideoStart: (@MainActor (MediaItem) -> Void)?
    @ObservationIgnored package var onMusicStopReport: (@MainActor (PlaybackProgress) async -> Void)?
    package typealias PlaybackReport = @MainActor (MacPlaybackRequest, PlaybackProgress, PlaybackEvent) -> Void
    @ObservationIgnored package var onPlaybackReport: PlaybackReport?
    @ObservationIgnored package var permitsPlaybackReport: @MainActor () -> Bool = { true }
    @ObservationIgnored package var onRemoteCommand: (@MainActor (RemotePlaybackCommand) -> Bool)?
    @ObservationIgnored private let remotePlayback = RemotePlaybackListener()
    @ObservationIgnored private var lastSent: (at: ContinuousClock.Instant, progress: PlaybackProgress)?
    @ObservationIgnored private var audioDiscovery: AnyCancellable?
    var panelSettings: PlaybackSettings { preferences?.settings ?? settings }
    enum Panel { case title, song, volume }
    @ObservationIgnored var drawerTabsFocused = false
    var panel: Panel? {
        didSet { if oldValue != panel { reveal() } }
    }

    @discardableResult
    func dismissPanel() -> Bool {
        guard panel != nil else { return false }
        panel = nil
        return true
    }

    package struct StreamMenu {
        package enum Change {
            case version(String)
            case quality(StreamingQuality)
        }

        let versions: [MediaVersion]
        let selectedID: String?
        package let support: StreamingQualitySupport?
        let quality: StreamingQuality
        let hideText: @MainActor () -> Bool
        package let select: @MainActor (Change) -> Void

        package init(versions: [MediaVersion], selectedID: String?, support: StreamingQualitySupport?, quality: StreamingQuality,
                     hideText: @escaping @MainActor () -> Bool, select: @escaping @MainActor (Change) -> Void) {
            self.versions = versions
            self.selectedID = selectedID
            self.support = support
            self.quality = quality
            self.hideText = hideText
            self.select = select
        }
    }
    package var streamMenu: StreamMenu?
    package var editingQuality: StreamingQuality?

    package struct StreamContinuation {
        package let position: Double
        fileprivate let autoplay: Bool
        fileprivate let speed: Float
        fileprivate let delay: Double
        fileprivate let tracks: PlaybackTrackSnapshot
        package var audio: RememberedSeriesAudio? { tracks.audio.flatMap(RememberedSeriesAudio.init(track:)) }
        package func configureSubtitles(in options: inout StreamingPlaybackOptions) {
            tracks.configureSubtitles(in: &options)
        }
    }

    package var canChangeStream: Bool {
        !stopped && streamContinuation == nil && !isLive && !isMusic && !pip.active && !pip.transitioning
            && (state == .playing || state == .paused || state == .seeking)
    }

    package func continuationForStreamChange() -> StreamContinuation? {
        let position = pendingPosition ?? engine.currentTime
        guard canChangeStream, position.isFinite else { return nil }
        let audio = menuTracks(engine.audioTracks, route: engine.videoRoute, audio: true)
        // Pending sidecars use provider IDs that can collide with decoder indices. Only
        // registered server files survive replacement, not session-local imports.
        let subtitles = menuTracks(engine.subtitleTracks, route: engine.videoRoute, audio: false).compactMap { track -> MediaTrack? in
            guard track.deliverySource == nil else { return nil }
            guard track.isExternal else { return track }
            guard case .video(let video) = request,
                  var source = video.subtitleTracks.first(where: { $0.isExternal && registered[$0.id] == track.id })
            else { return nil }
            source.id = track.id
            return source
        }
        var snapshot = PlaybackTrackSnapshot(
            audio: audio.first { $0.id == engine.activeAudioTrackIndex }, selectableSubtitles: subtitles,
            primaryID: engine.activeSubtitleTrackIndex, secondaryID: engine.activeSecondarySubtitleTrackIndex
        )
        snapshot.primary = pendingSubtitles[false] ?? subtitleTasks[false]?.track ?? snapshot.primary
        snapshot.secondary = pendingSubtitles[true] ?? subtitleTasks[true]?.track ?? snapshot.secondary
        return StreamContinuation(
            position: max(0, position), autoplay: playing, speed: speed, delay: subtitleDelay,
            tracks: snapshot
        )
    }

    package var streamContinuation: StreamContinuation?

    static func matchingSubtitle(_ track: MediaTrack?, in tracks: [MediaTrack]) -> Int? {
        guard let track else { return nil }
        func language(_ track: MediaTrack) -> String? {
            let code = LanguageMatch.normalized(track.language)
            return code == "und" ? nil : code
        }
        let originalLanguage = language(track)
        let candidates = tracks.filter {
            $0.isForced == track.isForced && $0.isSDHSubtitle == track.isSDHSubtitle
                && $0.isCommentary == track.isCommentary
                && language($0) == originalLanguage
                && (originalLanguage != nil || ($0.sourceTitle != nil && $0.sourceTitle == track.sourceTitle))
        }
        if candidates.count == 1 { return candidates[0].id }
        let named = candidates.filter { $0.sourceTitle != nil && $0.sourceTitle == track.sourceTitle }
        return named.count == 1 ? named[0].id : nil
    }

    private func restoreTracks(_ previous: StreamContinuation) {
        subtitleDelay = previous.delay
        speed = min(previous.speed, engine.maxSupportedRate)
        chooseSubtitle(nil)
        chooseSubtitle(nil, secondary: true)
        pendingSubtitles[false] = previous.tracks.primary
        pendingSubtitles[true] = previous.tracks.secondary
        restorePendingSubtitles()
        guard !pendingSubtitles.isEmpty else { return }
        subtitleDiscovery = engine.$subtitleTracks.combineLatest(engine.$videoRoute, engine.$state)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.restorePendingSubtitles() }
    }

    private func restorePendingSubtitles() {
        guard !stopped, !pendingSubtitles.isEmpty, case .video(let video) = request,
              engine.state == .playing || engine.state == .paused, engine.videoRoute != .none else { return }
        let current = menuTracks(engine.subtitleTracks, route: engine.videoRoute, audio: false)
        for secondary in [false, true] {
            guard let saved = pendingSubtitles[secondary] else { continue }
            let resolution = PlaybackTrackSnapshot.restoreSubtitle(saved, in: current, confirmedInventory: video.subtitleTracks) {
                track, embedded in
                guard let id = Self.matchingSubtitle(track, in: embedded) else { return nil }
                return embedded.first { $0.id == id }
            }
            guard resolution != .pending else { continue }
            pendingSubtitles[secondary] = nil
            if case .select(let track) = resolution {
                applySubtitle(track, in: current, secondary: secondary, manual: false)
            }
        }
        if pendingSubtitles.isEmpty { subtitleDiscovery = nil }
    }

    private enum Input {
        case url(URL)
        case share(NetworkFileLocator, any MediaTransportNetworkFileResolving)
    }
    private let input: Input
    @ObservationIgnored private var transportReader: TransportIOReader?
    @ObservationIgnored private var discReader: TransportDiscDirectoryReader?
    @ObservationIgnored private var discAdmission: MediaTransportResolvedSource?
    let request: MacPlaybackRequest?
    private let settings: PlaybackSettings
    let subtitles: SubtitleStyleModel?
    private let resolveSubtitle: (@MainActor (AuthenticatedHTTPPlaybackLocator) async throws -> URL)?
    @ObservationIgnored private var subtitleTasks: [Bool: (track: MediaTrack, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var pendingSubtitles: [Bool: MediaTrack] = [:]
    @ObservationIgnored private var subtitleDiscovery: AnyCancellable?
    @ObservationIgnored private var sidecarLoad: AnyCancellable?
    @ObservationIgnored private var scopedFiles: Set<URL> = []
    private var registered: [Int: Int] = [:]
    enum SubtitlePresentation: Hashable { case file, style(bitmap: Bool) }
    var subtitlePresentation: SubtitlePresentation?
    var editingSubtitleStyle: Bool {
        if case .style = subtitlePresentation { return true }
        return false
    }
    subscript(presenting presentation: SubtitlePresentation) -> Bool {
        get { subtitlePresentation == presentation }
        set {
            if newValue { subtitlePresentation = presentation }
            else if subtitlePresentation == presentation { subtitlePresentation = nil }
        }
    }
    var subtitleFailed = false
    var subtitleDelay = 0.0 {
        didSet { engine.setSoftwareSubtitleDelay(subtitleDelay) }
    }
    var sidecars: [MediaTrack] {
        guard case .video(let video) = request else { return [] }
        return video.subtitleTracks.filter { track in
            guard track.isExternal, track.deliverySource != nil, registered[track.id] == nil else { return false }
            guard let clip = track.discClipID else { return true }
            return engine.selectedDiscTitle?.clips.contains { $0.clipID == clip } == true
        }
    }

    fileprivate func captionCues(_ cues: [CoreModels.SubtitleCue], trackID: Int?) -> [CoreModels.SubtitleCue] {
        guard let trackID, case .video(let video) = request,
              let clip = video.subtitleTracks.first(where: { $0.isExternal && registered[$0.id] == trackID })?.discClipID
        else { return cues }
        return cues.placedInPlaylist(engine.selectedDiscTitle?.subtitleClipRanges[clip] ?? [])
    }

    var backward: SkipInterval { settings.skipBackwardInterval }
    var forward: SkipInterval { settings.skipForwardInterval }
    package var isLive: Bool {
        if case .live = request { return true }
        return false
    }
    var captionStyle: SubtitleStyle {
        guard let subtitles else { return .default }
        return isLive ? subtitles.resolvedLiveTVStyle : subtitles.style
    }
    var burnedInSubtitles: Bool {
        if case .video(let video) = request { return video.burnedInSubtitleTrackID != nil }
        return false
    }
    var serverChapters: [MediaChapter] {
        if case .video(let video) = request { return video.chapters }
        return []
    }
    var speed: Float = 1 {
        didSet { engine.setRate(speed) }
    }
    package var isMusic: Bool {
        if case .audio = request { return true }
        return false
    }
    package static func videoSize(for version: MediaVersion?, metadata: MediaSourceMetadata? = nil) -> CGSize? {
        let streams = [metadata?.video, version?.sourceMetadata?.video].compactMap { $0 }
        for stream in streams {
            if let ratio = stream.displayAspectRatio, ratio.isFinite, ratio > 0 {
                return CGSize(width: ratio, height: 1)
            }
        }
        for stream in streams {
            if let width = stream.width, let height = stream.height, width > 0, height > 0 {
                return CGSize(width: width, height: height)
            }
        }
        guard let width = version?.width, let height = version?.height, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    package var initialVideoSize: CGSize? {
        guard case .video(let video) = request, !video.usesUnidentifiedDiscTimeline else { return nil }
        let selected = streamMenu?.versions.first { $0.id == streamMenu?.selectedID } ?? video.item.selectedVersion
        return Self.videoSize(for: selected, metadata: video.sourceMetadata)
    }

    package var awaitingWindowFit: Bool {
        get { timeline.awaitingWindowFit }
        set { timeline.awaitingWindowFit = newValue }
    }

    package var videoPresentationSizes: AnyPublisher<(display: CGSize, probe: CGSize, ready: Bool), Never> {
        let native = engine.$currentAVPlayerItem.map { item -> AnyPublisher<CGSize, Never> in
            guard let item else { return Just(.zero).eraseToAnyPublisher() }
            return item.publisher(for: \.presentationSize).eraseToAnyPublisher()
        }.switchToLatest()
        return engine.$softwareDisplaySize.combineLatest(native, engine.$sourceVideoHeight, engine.$hasFirstFrameReadyForDisplay)
            .receive(on: DispatchQueue.main)
            .compactMap { [weak engine] software, native, _, ready in
                guard let engine else { return nil }
                let probe = CGSize(width: Double(engine.sourceVideoWidth) * engine.sourceVideoPixelAspectRatio,
                                   height: Double(engine.sourceVideoHeight))
                return (display: software ?? native, probe: probe, ready: ready)
            }
            .eraseToAnyPublisher()
    }
    package var musicPaused: Bool { isMusic && state == .paused }
    package var previewPosition: TimeInterval { engine.currentTime }
    package var previewIsPaused: Bool { state == .paused || pendingPosition != nil }
    package var previewControlsVisible: Bool { showsVideoControls && !scrubbing }
    @ObservationIgnored private var previewTimeline: PreviewTimeline?

    private struct PreviewTimeline {
        let offset: TimeInterval
        var durations: [TimeInterval]
        let index: Int
        let jump: @MainActor (CinemaPreviewQueue.Position?) -> Void
        var paused: Bool
        var interacting = false
        var hovering = false
    }

    package func configurePreview(at position: CinemaPreviewQueue.Position, durations: [TimeInterval],
                                  jump: @escaping @MainActor (CinemaPreviewQueue.Position?) -> Void) {
        previewTimeline = PreviewTimeline(offset: durations.prefix(position.index).reduce(0, +), durations: durations,
                                          index: position.index, jump: jump, paused: position.paused)
    }

    package func setPreviewInteraction(_ active: Bool) {
        guard !stopped, let previewTimeline, previewTimeline.interacting != active else { return }
        self.previewTimeline?.interacting = active
        if active { engine.pause() }
        else if !previewTimeline.paused { engine.play() }
        reveal()
    }

    package func hoverPreviewActions(_ inside: Bool) {
        guard !stopped, previewTimeline != nil else { return }
        previewTimeline?.hovering = inside
        reveal()
    }

    fileprivate var previewOffset: TimeInterval { previewTimeline?.offset ?? 0 }
    package var previewDurations: [TimeInterval]? {
        guard var previewTimeline else { return nil }
        let measured = engine.duration
        if measured.isFinite, measured > 0 { previewTimeline.durations[previewTimeline.index] = measured }
        return previewTimeline.durations
    }

    fileprivate func timelineDuration(_ measured: TimeInterval) -> TimeInterval {
        guard let index = previewTimeline?.index else { return measured }
        if measured > 0 { previewTimeline?.durations[index] = measured }
        return previewTimeline?.durations.reduce(0, +) ?? measured
    }

    package func enableSystemPlayback(acceptsCommands: @escaping @MainActor () -> Bool) {
        // Mac uses the engine's surface without AVPlayerViewController. Keep one system Now
        // Playing publisher across all routes.
        engine.ownsAudioNowPlaying = true
        engine.ownsVideoNowPlayingSession = true
        engine.ownsVideoNowPlayingCommands = true
        engine.ownsSoftwareNowPlaying = true
        engine.remoteSkipInterval = forward.seconds
        engine.nowPlayingCommandInterceptor = { [weak self] command in
            guard let self, !stopped, acceptsCommands() else { return true }
            switch command {
            case .skip(let seconds):
                if seconds < 0 { skipBackward() } else { skipForward() }
            case .changePosition(let time):
                seek(time)
            default:
                return false
            }
            return true
        }
    }

    package func resignSystemPlayback() {
        engine.nowPlayingCommandInterceptor = nil
        engine.ownsAudioNowPlaying = false
        engine.ownsVideoNowPlayingSession = false
        engine.ownsVideoNowPlayingCommands = false
        engine.ownsSoftwareNowPlaying = false
    }

    package func setSystemTrackCommands(next: (@MainActor @Sendable () -> Void)?,
                                        previous: (@MainActor @Sendable () -> Void)?) {
        guard !stopped else { return }
        engine.setNowPlayingTrackCommands(next: next, previous: previous)
    }

    private var systemMediaType: MPNowPlayingInfoMediaType {
        if isMusic { return .audio }
        if case .url(let url) = input, url.isFileURL,
           UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) == true { return .audio }
        return .video
    }

    package func setSystemMedia(track: MusicTrack?, artwork: CGImage? = nil) {
        guard !stopped else { return }
        let video = panelContent?.info
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track?.title ?? video?.title ?? title,
            MPNowPlayingInfoPropertyMediaType: systemMediaType.rawValue
        ]
        if let artist = track?.artistName ?? video?.subtitle { info[MPMediaItemPropertyArtist] = artist }
        if let album = track?.albumTitle { info[MPMediaItemPropertyAlbumTitle] = album }
        if let artwork {
            let size = CGSize(width: artwork.width, height: artwork.height)
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: size) { @Sendable _ in
                NSImage(cgImage: artwork, size: size)
            }
        }
        engine.setNowPlayingInfo(info)
    }

    package func activeLyricLine(in lyrics: Lyrics) -> AnyPublisher<Int?, Never> {
        guard lyrics.isSynced else { return Just(nil).eraseToAnyPublisher() }
        return seekPosition.combineLatest(engine.clock.$currentTime)
            .map { target, time in lyrics.activeLineIndex(at: target ?? time) }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }
    package var musicResumePosition: TimeInterval? {
        guard isMusic, !stopped, state != .ended else { return nil }
        let time = pendingPosition ?? (started ? engine.currentTime : request?.startPosition ?? 0)
        return time.isFinite ? max(0, time) : nil
    }
    private let provider: (any MediaProvider)?
    private let scopedURL: URL?
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var inactivity = PlaybackControlsInactivity()
    @ObservationIgnored private var hideTrigger = PlaybackControlsDelay.Trigger.initialPresentation
    @ObservationIgnored package var deviceDefaults: UserDefaults = .standard
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    @ObservationIgnored private var seekReveal: AnyCancellable?
    @ObservationIgnored private(set) var lastSeekTarget: TimeInterval?
    fileprivate let seekPosition = CurrentValueSubject<Double?, Never>(nil)
    private(set) var pendingPosition: Double? {
        get { seekPosition.value }
        set { seekPosition.send(newValue) }
    }
    @ObservationIgnored private var lastReport: Task<Void, Never>?
    @ObservationIgnored private var reportDuration = WatchProgressDuration()
    @ObservationIgnored private var lastReportPosition: TimeInterval?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var started = false
    package var hasStartedPlayback: Bool { started }
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var displayActivity: DisplayActivity?
    package private(set) var playing = false
    @ObservationIgnored package var category: ContentCategory = .other
    @ObservationIgnored package var upNext: (@MainActor () async throws -> MacNextVideo?)?
    private(set) var segments: [MediaSegment] = []

    private final class DisplayActivity {
        private let token = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Video playback")
        deinit { ProcessInfo.processInfo.endActivity(token) }
    }

    func loadSegments() async {
        guard settings.skipMarkerModes(for: category).fetchesMarkers || settings.showUpNextCard, case .video(let video) = request,
              !video.suppressOrdinaryWatchReporting, let provider else { return }
        do {
            let markers = try await provider.mediaSegments(for: video.item.id)
            guard !Task.isCancelled, !stopped else { return }
            segments = markers.normalizedSkipMarkers(duration: video.item.runtime)
        } catch {
            if !Task.isCancelled { PlozzLog.playback.error("Couldn’t load skip markers.") }
        }
    }
    private var controlsVisibility: Bool?
    fileprivate var hasPresentedControls: Bool { controlsVisibility != nil }
    package var showsVideoControls: Bool {
        failed || (controlsVisibility ?? (isMusic || panelSettings.controlsAutoHide == .never))
    }
    var controls: Bool { showsVideoControls || seekReveal != nil }
    package private(set) var failed = false
    private(set) var state = PlaybackState.idle
    var preparingDiscResume: Bool { timeline.playAfterDiscResume != nil }
    fileprivate var intendsPlayback: Bool { timeline.playAfterDiscResume ?? playing }
    package enum MusicOutput {
        case native(AVPlayer)
        case system
    }

    private struct TimelineInteraction {
        var awaitingWindowFit = false
        var playAfterDiscResume: Bool?
        var scrubbing = false
        var expanded = false
        var restartsSong = false
        var output: MusicOutput?
    }
    private var timeline = TimelineInteraction()
    @ObservationIgnored private var musicRestartObserver: AnyCancellable?
    package var restartsSongOnPrevious: Bool { timeline.restartsSong }
    var scrubbing: Bool {
        get { timeline.scrubbing }
        set {
            guard timeline.scrubbing != newValue else { return }
            timeline.scrubbing = newValue
            if newValue, !isMusic, !isLive, !panelSettings.seekWithoutPausing, state == .playing {
                resumeAfterScrub = true
                engine.pause()
            } else if !newValue, resumeAfterScrub {
                resumeAfterScrub = false
                if !stopped { engine.play() }
            }
        }
    }
    @ObservationIgnored private var resumeAfterScrub = false
    package fileprivate(set) var musicTimelineExpanded: Bool {
        get { timeline.expanded }
        set { timeline.expanded = newValue }
    }
    package var musicOutput: MusicOutput? { timeline.output }
    package var pointerOverControls = false
    package var volume: Double = 1 {
        didSet { engine.volume = Float(volume) }
    }
    package var liveBuffer: LivePlaybackBuffer = .default
    @ObservationIgnored private var livePresentation: AnyCancellable?

    package func onLivePresentation(_ action: @escaping @MainActor () -> Void) {
        guard isLive, !stopped else { return }
        var firstTime: Double?
        livePresentation = engine.clock.$currentTime
            .combineLatest(engine.$hasFirstFrameReadyForDisplay, engine.$playbackPhase)
            .first { time, ready, phase in
                guard ready, phase == .playing, time.isFinite else { return false }
                guard let firstTime else { firstTime = time; return false }
                return time > firstTime
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, !stopped else { return }
                action()
            }
    }

    package convenience init(
        url: URL, title: String, request: MacPlaybackRequest? = nil, provider: (any MediaProvider)? = nil, // l10n:content — media title
        settings: PlaybackSettings = .default, subtitles: SubtitleStyleModel? = nil,
        previousMusicReports: Task<Void, Never>? = nil,
        resolveSubtitle: (@MainActor (AuthenticatedHTTPPlaybackLocator) async throws -> URL)? = nil
    ) throws {
        try self.init(input: .url(url), title: title, request: request, provider: provider,
                      settings: settings, subtitles: subtitles, resolveSubtitle: resolveSubtitle)
        if isMusic { lastReport = previousMusicReports }
    }

    package convenience init(
        share: PlaybackRequest, resolver: any MediaTransportNetworkFileResolving,
        title: String, provider: any MediaProvider, // l10n:content — network file name
        settings: PlaybackSettings = .default, subtitles: SubtitleStyleModel? = nil
    ) throws {
        guard let anchor = share.playbackSource?.networkFileAnchor, share.discPlayback == .playVideo else {
            throw AppError.invalidResponse
        }
        try self.init(input: .share(anchor, resolver), title: title, request: .video(share),
                      provider: provider, settings: settings, subtitles: subtitles, resolveSubtitle: nil)
    }

    private init(
        input: Input, title: String, request: MacPlaybackRequest?, provider: (any MediaProvider)?, // l10n:content — media title
        settings: PlaybackSettings, subtitles: SubtitleStyleModel?,
        resolveSubtitle: (@MainActor (AuthenticatedHTTPPlaybackLocator) async throws -> URL)?
    ) throws {
        engine = try AetherEngine()
        self.settings = settings
        self.subtitles = subtitles
        self.resolveSubtitle = resolveSubtitle
        self.input = input
        self.originalTitle = title
        self.request = request
        self.provider = provider
        if case .url(let url) = input, url.isFileURL, url.startAccessingSecurityScopedResource() {
            scopedURL = url
        } else {
            scopedURL = nil
        }
    }

    package func configureTrackMemory(_ memory: SeriesTrackMemory, subtitles: (MediaItem) -> SubtitleStartupSelection?) {
        guard case .video(let video) = request, !video.usesUnidentifiedDiscTimeline,
              !video.item.isExtra, !video.item.isTrailer else { return }
        trackMemory = memory
        guard streamContinuation == nil, video.burnedInSubtitleTrackID == nil,
              let selection = subtitles(video.item) else { return }
        initialSubtitles = engine.$subtitleTracks.combineLatest(engine.$state)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.restoreSubtitlesIfReady(selection) }
    }

    private func rememberSubtitle(_ selection: RememberedSubtitleSelection?) {
        guard !stopped, case .video(let video) = request else { return }
        trackMemory?.recordSubtitleSelection(selection, for: video.item)
    }

    private func cancelSubtitleWork(secondary: Bool) {
        pendingSubtitles[secondary] = nil
        if pendingSubtitles.isEmpty { subtitleDiscovery = nil }
        subtitleTasks.removeValue(forKey: secondary)?.task.cancel()
    }

    func chooseSubtitle(_ id: Int?, secondary: Bool = false) {
        cancelSubtitleWork(secondary: secondary)
        guard !stopped else { return }
        if !secondary {
            initialSubtitles = nil
            sidecarLoad = nil
        }
        if secondary {
            if let id {
                engine.selectSecondarySubtitleTrack(index: id)
                if engine.activeSecondarySubtitleTrackIndex == id { CommunityInsights.shared.record(.dual) }
            }
            else { engine.clearSecondarySubtitle() }
        } else if let id { engine.selectSubtitleTrack(index: id) }
        else { engine.clearSubtitle() }
    }

    private func chooseSidecar(_ track: MediaTrack, secondary: Bool, manual: Bool) {
        cancelSubtitleWork(secondary: secondary)
        let task = Task {
            defer { if !Task.isCancelled { subtitleTasks[secondary] = nil } }
            do {
                let file: URL
                switch track.deliverySource {
                case .authenticatedHTTP(let locator):
                    guard let resolveSubtitle else { throw AppError.unauthorized }
                    file = try await resolveSubtitle(locator)
                case .localFile(let url) where url.isFileURL: file = url
                default: throw AppError.invalidResponse
                }
                try Task.checkCancellation()
                guard !stopped else { return }
                guard registered[track.id] == nil else { return }
                let info = engine.addExternalSubtitleTrack(.init(
                    url: file, name: track.displayTitle, language: track.language, isForced: track.isForced,
                    isHearingImpaired: track.isHearingImpaired, formatHint: track.codec == "subrip" ? "srt" : track.codec
                ))
                registered[track.id] = info.id
                subtitleTasks[secondary] = nil
                chooseSubtitle(info.id, secondary: secondary)
                if !secondary { confirmSidecar(info.id, track: track, manual: manual) }
            } catch { if !Task.isCancelled { subtitleFailed = true } }
        }
        subtitleTasks[secondary] = (track, task)
    }

    private func confirmSidecar(_ id: Int, track: MediaTrack, manual: Bool) {
        // Aether publishes the external subtitle ID before decoding finishes. Wait for
        // loading to settle before treating the file as ready.
        sidecarLoad = engine.$isLoadingSubtitles.first { !$0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, !stopped, engine.activeSubtitleTrackIndex == id else { return }
                sidecarLoad = nil
                guard !engine.subtitleCues.isEmpty else {
                    engine.clearSubtitle()
                    subtitleFailed = true
                    return
                }
                if manual { rememberSubtitle(RememberedSubtitleSelection(track: track)) }
            }
    }

    func importSubtitle(_ file: URL) {
        guard !stopped, file.isFileURL else { return }
        if !scopedFiles.contains(file), file.startAccessingSecurityScopedResource() { scopedFiles.insert(file) }
        let info = engine.addExternalSubtitleTrack(.init(url: file, name: file.lastPathComponent))
        chooseSubtitle(info.id)
    }

    func startPlayback() {
        guard playbackTask == nil, !stopped else { return }
        if isMusic {
            musicRestartObserver = seekPosition.combineLatest(engine.clock.$currentTime)
                .map { target, time in MusicTransportCommand.restartsCurrentSong(at: target ?? time) }
                .removeDuplicates()
                .sink { [weak self] in self?.timeline.restartsSong = $0 }
        }
        pip.attach(to: self)
        let start: @MainActor @Sendable () async -> Void = { [weak self] in
            await self?.load()
            while !Task.isCancelled, self?.provider != nil, self?.stopped == false {
                do { try await Task.sleep(for: .seconds(10)) }
                catch { return }
                await self?.maintainPlayback()
            }
        }
        if #available(macOS 26, *) {
            playbackTask = Task.immediate(priority: .userInitiated) { await start() }
        } else {
            playbackTask = Task(priority: .userInitiated) { await start() }
        }
    }

    private func maintainPlayback() async {
        guard !stopped, !Task.isCancelled else { return }
        if case .video(let video) = request, video.streamingSessionID != nil,
           let source = provider as? any StreamingSessionMaintaining {
            do { try await source.maintainStreamingSession(video) }
            catch { if !Task.isCancelled { PlozzLog.playback.error("Mac streaming session update failed.") } }
        }
        if state == .playing && started && !stopped { report(.progress) }
        checkInWhilePaused()
    }

    private func checkInWhilePaused() {
        guard state == .paused, started, !stopped, !isMusic, permitsPlaybackReport(),
              preferences?.settings.trackerOnlyWatchHistory != true, let provider, let lastSent,
              lastSent.at.duration(to: .now) >= .seconds(60) else { return }
        var progress = lastSent.progress
        if engine.currentTime.isFinite { progress.positionSeconds = engine.currentTime }
        progress.isPaused = true
        self.lastSent?.at = .now
        let previous = lastReport
        lastReport = Task { [weak self] in
            await previous?.value
            guard self?.state == .paused, self?.stopped == false else { return }
            do {
                if try await provider.checkInWhilePaused(
                    progress, lastReported: lastSent.progress.positionSeconds) == .delivered {
                    self?.lastSent?.progress = progress
                }
            } catch {
                PlozzLog.playback.debug("Paused Mac check-in failed.")
            }
        }
    }

    private func listenForRemoteCommands() {
        guard case .video(let video) = request, !video.suppressOrdinaryWatchReporting,
              !panelSettings.trackerOnlyWatchHistory, let provider else { return }
        remotePlayback.start(RemotePlayback(sessionID: video.playSessionID) { [weak self] in
            guard let self, !stopped else { return false }
            return onRemoteCommand?($0) ?? false
        }, provider: provider)
    }

    func onDemandLoadOptions() -> LoadOptions {
        let lossless = LosslessAudioSettingsStore(defaults: deviceDefaults).load()
        var options = LoadOptions(audioBridgeMode: lossless ? .lossless : .surroundCompat)
        let eligible = if case .video(let video) = request { video.supportsDolbyVisionConversion } else { request == nil }
        options.applyDolbyVision(
            eligible ? settings.dolbyVisionProfile7 : nil,
            convertHDR10Plus: eligible && deviceDefaults.bool(forKey: HDR10PlusConversion.storageKey)
        )
        guard case .video(let video) = request else {
            options.applyUpscaling(PlaybackVideoUpscaling(settings.videoUpscaling))
            return options
        }
        if video.discPlayback != .openMenu, video.externalAudioURL == nil {
            options.applyUpscaling(video.videoUpscaling ?? PlaybackVideoUpscaling(settings.videoUpscaling))
        }
        if case .url(let url) = input, !url.isFileURL, !video.suppressOrdinaryWatchReporting {
            options.applyReadAhead(PlaybackReadAheadStore(defaults: deviceDefaults).load())
            options.applyRemoteMatroskaStartup(for: video, url: url)
        }
        return options
    }

    private func load() async {
        do {
            try Task.checkCancellation()
            guard !stopped else { return }
            var options: LoadOptions
            if isLive, case .url(let url) = input {
                let format: PlozzigenLiveSourceProbe.Format
                if PlozzigenLiveSourceProbe.isRequired(for: url) {
                    let probe = PlozzigenLiveSourceProbe()
                    defer { probe.cancel() }
                    format = try await probe.format(url: url, headers: [:])
                    try Task.checkCancellation()
                    guard !stopped else { return }
                } else {
                    format = .inferred(from: url)
                }
                options = format.liveOptions(headers: [:], buffer: liveBuffer,
                                             losslessAudio: LosslessAudioSettingsStore().load())
            } else if isMusic {
                options = LoadOptions(audioOnly: true)
            } else {
                options = onDemandLoadOptions()
            }
            var audioIndex: Int32?
            if case .video(let video) = request {
                options.preferredAudioLanguages = video.preferredAudioLanguages
                if !video.isTranscoding, !video.independentAudioIDs(engine: .plozzigen) {
                    audioIndex = video.preferredAudioTrackID.flatMap { Int32(exactly: $0) }
                }
                if video.needsDiscoveredAudio { observeAudioInventory(for: video) }
            } else if request == nil {
                options.preferredAudioLanguages = AudioLanguagePolicy.preferredAudioLanguages(
                    remembered: nil, preference: settings.audioLanguagePreference, originalLanguage: nil,
                    deviceLanguage: LanguageMatch.deviceLanguageCode)
            }
            if let streamContinuation { options.autoplay = streamContinuation.autoplay }
            if let previewTimeline { options.autoplay = !previewTimeline.paused && !previewTimeline.interacting }
            options.prepareNativeSubtitles = !isMusic && AVPictureInPictureController.isPictureInPictureSupported()
            options.generatesBackgroundScrubPreviews = false
            switch input {
            case .url(let url):
                try await engine.load(url: url, startPosition: isLive ? nil : request?.startPosition,
                                      options: options, audioSourceStreamIndex: audioIndex)
            case .share(let locator, let resolver):
                let resolved = try await resolver.resolve(locator)
                guard !stopped, !Task.isCancelled else {
                    await resolved.waitForFinalShutdown()
                    return
                }
                let source: MediaSource
                if case .video(let video) = request, case .networkDisc(let disc) = video.playbackSource {
                    discAdmission = resolved
                    let reader = try TransportDiscDirectoryReader.playbackReader(for: disc, resolver: resolver, request: video)
                    discReader = reader
                    source = .custom(reader)
                } else {
                    let file = TransportIOReader.playbackSource(for: locator, resolvedSource: resolved)
                    transportReader = file.reader
                    source = file.source
                }
                let position = request?.startPosition ?? 0
                if discReader != nil, position > 0 {
                    timeline.playAfterDiscResume = options.autoplay
                    defer { timeline.playAfterDiscResume = nil }
                    try await engine.prepareDiscResume(
                        source: source, position: position, options: options, audioSourceStreamIndex: audioIndex
                    ) { !stopped && lastSeekTarget == nil }
                    guard !stopped, !Task.isCancelled, lastSeekTarget == nil else { return }
                    if intendsPlayback { engine.play() }
                } else {
                    try await engine.load(source: source, startPosition: position > 0 ? position : nil,
                                          options: options, audioSourceStreamIndex: audioIndex)
                }
            }
            if isMusic, !stopped, !Task.isCancelled {
                timeline.output = engine.nativeAudioOnlyPlayer.map(MusicOutput.native) ?? .system
            }
        } catch {
            guard !stopped, !Task.isCancelled else { return }
            failed = true
            stop()
            PlozzLog.playback.error("Mac playback load failed.")
        }
    }

    private func observeAudioInventory(for video: PlaybackRequest) {
        audioDiscovery = engine.$audioTracks.combineLatest(engine.$activeAudioTrackIndex, engine.$state, engine.$videoRoute)
            .compactMap { tracks, active, state, route -> [MediaTrack]? in
                guard active != nil, state == .playing || state == .paused else { return nil }
                return DecoderTracks.audio(tracks, route: route)
            }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tracks in
                guard let self, !stopped, audioDiscovery != nil,
                      tracks == DecoderTracks.audio(engine.audioTracks, route: engine.videoRoute),
                      let match = video.discoveredAudioTrack(in: tracks) else { return }
                if video.rememberedSeriesAudio?.hasMix != true { audioDiscovery = nil }
                if match.id != engine.activeAudioTrackIndex { engine.selectAudioTrack(index: match.id) }
            }
    }

    private func restoreSubtitlesIfReady(_ selection: SubtitleStartupSelection) {
        guard !stopped, initialSubtitles != nil,
              engine.state == .playing || engine.state == .paused else { return }
        let tracks = menuTracks(engine.subtitleTracks, route: engine.videoRoute, audio: false)
        guard !tracks.isEmpty else { return }
        initialSubtitles = nil
        guard let track = selection.preferredTrack(in: tracks) else {
            chooseSubtitle(nil)
            return
        }
        applySubtitle(track, in: tracks, secondary: false, manual: false)
    }

    func update(_ next: PlaybackState) {
        guard !stopped else { return }
        guard state != next else { return }
        let wasSeeking = state == .seeking || pendingPosition != nil
        let firstPresentation = !started
        state = next
        let wasPlaying = playing
        switch next {
        case .playing:
            pip.refresh()
            playing = true
            if !isMusic && displayActivity == nil { displayActivity = DisplayActivity() }
            if !started {
                started = true
                switch request {
                case .video(let video): CommunityInsights.shared.playback(video, provider: provider)
                case .audio:
                    CommunityInsights.shared.record(.music)
                    CommunityInsights.shared.source(provider: provider)
                case .live:
                    CommunityInsights.shared.record(.live)
                    CommunityInsights.shared.source(provider?.kind)
                case nil: break
                }
                if case .video(let video) = request, !video.suppressOrdinaryWatchReporting,
                   !panelSettings.trackerOnlyWatchHistory { onVideoStart?(video.item) }
                onVideoStart = nil
                report(.start)
                listenForRemoteCommands()
            } else if !wasPlaying { report(.unpause) }
        case .paused:
            endActivity()
            if started && wasPlaying { report(.pause) }
        case .ended, .idle: endActivity()
        case .error:
            failed = true
            stop()
            return
        default: break
        }
        if streamContinuation != nil, next == .playing || next == .paused {
            Task { @MainActor [weak self] in
                guard let self, !stopped, let previous = streamContinuation,
                      engine.state == .paused || engine.state == .playing else { return }
                streamContinuation = nil
                restoreTracks(previous)
            }
        }
        updateSongs()
        guard next != .seeking else { return }
        if firstPresentation, next != .paused, !controls { return }
        reveal(after: wasSeeking || (firstPresentation && controlsVisibility == true) ? .interaction : .playPause)
    }

    func updateSongs() {
        guard !stopped, pendingPosition == nil else { return }
        if case .url(let url) = input, url.isFileURL { return }
        songs.update(state, engine: engine, request: request, settings: panelSettings)
    }

    private func endActivity() {
        playing = false
        displayActivity = nil
    }

    private func report(_ event: PlaybackEvent) {
        if case .live(let lease) = request {
            guard event != .stop else { return }
            let previous = lastReport
            let update = LiveTVPlaybackUpdate(state: event == .start ? .started : event == .pause ? .paused : .playing,
                                              positionSeconds: engine.currentTime)
            lastReport = Task {
                await previous?.value
                await lease.report(update)
            }
            return
        }
        guard let provider, let request, let (itemID, sessionID) = request.reportingIdentity else { return }
        let video: PlaybackRequest? = if case .video(let video) = request { video } else { nil }
        reportDuration.capture(engineDuration: engine.duration, request: video)
        if engine.currentTime.isFinite, engine.currentTime > 0 || engine.currentTime == 0 && state != .ended {
            lastReportPosition = engine.currentTime
        }
        let position = (state == .ended ? reportDuration.measured : nil) ?? lastReportPosition ?? request.startPosition
        let measured = PlaybackProgress(itemID: itemID, playSessionID: sessionID, positionSeconds: position,
                                        isPaused: state == .paused, durationSeconds: reportDuration.measured,
                                        measuredFileRevision: reportDuration.measuredFile?.revision)
        var sourceProgress = measured
        sourceProgress.durationSeconds = reportDuration.knownDuration(itemRuntime: video?.item.runtime)
        let progress = sourceProgress
        lastSent = (.now, progress)
        let previous = lastReport
        let music = isMusic
        let refreshHistory = event == .stop ? onMusicStopReport : nil
        let permitsHistory = !panelSettings.trackerOnlyWatchHistory
        onPlaybackReport?(request, measured, event)
        lastReport = Task { [permitsPlaybackReport, preferences] in
            await previous?.value
            do {
                if music {
                    guard permitsPlaybackReport() else { return }
                    try await provider.reportPlayback(progress, event: event)
                    if permitsPlaybackReport() { await refreshHistory?(progress) }
                } else {
                    let allowed = permitsHistory && preferences?.settings.trackerOnlyWatchHistory != true && permitsPlaybackReport()
                    try await provider.reportVideoPlayback(progress, event: event, permitsSourceHistory: allowed)
                }
            }
            catch {
                PlozzLog.playback.error("Couldn’t report Mac playback progress.")
                if !music, event == .stop, let sessionID, let source = provider as? any VideoPlaybackSessionReleasing {
                    do { try await source.releaseVideoPlaybackSession(itemID: itemID, sessionID: sessionID) }
                    catch { PlozzLog.playback.error("Couldn’t release the Mac video session.") }
                }
            }
        }
    }

    @discardableResult
    package func stop() -> Task<Void, Never>? {
        guard !stopped else { return lastReport }
        stopped = true
        timeline.output = nil
        songs.stop()
        panel = nil
        panelContent = nil
        upNext = nil
        editingQuality = nil
        subtitlePresentation = nil
        streamMenu = nil
        streamContinuation = nil
        previewTimeline = nil
        pendingSubtitles.removeAll()
        subtitleDiscovery = nil
        audioDiscovery = nil
        trackMemory = nil
        onVideoStart = nil
        livePresentation = nil
        musicRestartObserver = nil
        pip.detach()
        endActivity()
        let playback = playbackTask
        playback?.cancel()
        playbackTask = nil
        initialSubtitles = nil
        sidecarLoad = nil
        for selection in subtitleTasks.values { selection.task.cancel() }
        subtitleTasks.removeAll()
        hideTask?.cancel()
        seekTask?.cancel()
        seekReveal = nil
        pendingPosition = nil
        if started { report(.stop) }
        preferences = nil
        let reader = transportReader
        transportReader = nil
        reader?.closeAllReaders()
        let disc = discReader
        let admission = discAdmission
        discReader = nil
        discAdmission = nil
        disc?.closeAllReaders()
        engine.stop()
        if engine.ownsAudioNowPlaying {
            engine.setNowPlayingTrackCommands(next: nil, previous: nil)
            engine.nowPlayingCommandInterceptor = nil
            engine.setNowPlayingInfo([:])
        }
        scopedFiles.forEach { $0.stopAccessingSecurityScopedResource() }
        scopedFiles.removeAll()
        if let provider, let request {
            let previous = lastReport
            let reportedStop = started && request.reportingIdentity != nil
            lastReport = Task { [remotePlayback] in
                await previous?.value
                remotePlayback.stop()
                await request.release(on: provider, reportedStop: reportedStop)
            }
        }
        if case .share = input {
            let previous = lastReport
            lastReport = Task {
                if let reader {
                    await reader.waitForFinalShutdown()
                } else if let admission {
                    await disc?.waitForFinalShutdown()
                    await admission.waitForFinalShutdown()
                } else {
                    await playback?.value
                }
                await previous?.value
            }
        }
        scopedURL?.stopAccessingSecurityScopedResource()
        return lastReport
    }

    package func reveal(after trigger: PlaybackControlsDelay.Trigger = .interaction) {
        seekReveal = nil
        if controlsVisibility != true { controlsVisibility = true }
        guard canHideControls else {
            hideTask?.cancel()
            hideTask = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        inactivity.recordInteraction(at: now)
        guard hideTask == nil || hideTrigger != trigger else { return }
        hideTask?.cancel()
        hideTrigger = trigger
        let grace = PlaybackControlsDelay.seconds(after: trigger, in: deviceDefaults)
        hideTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let remaining = self?.inactivity.remainingDelay(
                    startedAt: now, now: ProcessInfo.processInfo.systemUptime, grace: grace
                ) else { return }
                if remaining <= 0 {
                    self?.hideTask = nil
                    if self?.canHideControls == true { self?.controlsVisibility = false }
                    return
                }
                do { try await Task.sleep(for: .seconds(remaining)) }
                catch { return }
            }
        }
    }

    private var canHideControls: Bool {
        !stopped && !isMusic && !scrubbing && !pointerOverControls && panel == nil &&
            previewTimeline?.hovering != true && previewTimeline?.interacting != true &&
            subtitlePresentation == nil && editingQuality == nil &&
            (state == .playing || state == .paused) && panelSettings.controlsAutoHide.allowsHiding(paused: state == .paused)
    }

    package var canToggle: Bool {
        !stopped && previewTimeline?.interacting != true && (preparingDiscResume || state == .playing || state == .paused)
    }

    package func setPlaying(_ play: Bool) throws {
        guard canToggle else { throw AppError.accessRestricted }
        if preparingDiscResume {
            timeline.playAfterDiscResume = play
            return
        }
        guard (state == .playing) != play else { return }
        previewTimeline?.paused = !play
        if play { engine.play() } else { engine.pause() }
        reveal(after: .playPause)
    }

    package func toggle() {
        guard canToggle else { return }
        if preparingDiscResume {
            timeline.playAfterDiscResume = !intendsPlayback
            return
        }
        previewTimeline?.paused = state == .playing
        engine.togglePlayPause()
        reveal(after: .playPause)
    }

    @discardableResult
    package func skip(_ offset: Double) -> Bool {
        seek(previewOffset + (pendingPosition ?? engine.currentTime) + offset) != nil
    }
    @discardableResult package func skipBackward() -> Bool { skip(-backward.seconds) }
    @discardableResult package func skipForward() -> Bool { skip(forward.seconds) }

    @discardableResult
    package func seek(_ time: Double) -> Task<Void, Never>? {
        guard !stopped, !isLive, time.isFinite else { return nil }
        let target: TimeInterval
        if let previewTimeline {
            guard !previewTimeline.interacting else { return nil }
            let position = CinemaPreviewQueue.destination(for: time, durations: previewDurations ?? previewTimeline.durations,
                                                          paused: previewTimeline.paused)
            guard let position, position.index == previewTimeline.index else {
                previewTimeline.jump(position)
                return nil
            }
            target = position.offset
        } else {
            guard engine.duration > 0 else { return nil }
            target = min(max(time, 0), engine.duration)
        }
        lastSeekTarget = target
        songs.stop()
        pendingPosition = target
        if !controls, engine.currentAVPlayer != nil, !isMusic {
            // Native seeks publish the target clock before AVPlayer lands. First-use
            // layout must not block that handoff.
            seekReveal = engine.clock.$currentTime.dropFirst().first().sink { [weak self] _ in
                self?.reveal()
            }
        } else if seekReveal == nil {
            reveal()
        }
        if let seekTask { return seekTask }
        // Repeated keys can move the thumb immediately, but only one decoder seek may be in
        // flight.
        let drain: @MainActor @Sendable () async -> Void = { [weak self, engine] in
            while !Task.isCancelled, let next = self?.pendingPosition {
                await engine.seek(to: next)
                if self?.pendingPosition == next { self?.pendingPosition = nil }
            }
            self?.seekTask = nil
            if self?.seekReveal != nil { self?.reveal() }
            self?.updateSongs()
        }
        let operation: Task<Void, Never>
        if #available(macOS 26, *), !isMusic {
            operation = Task.immediate(priority: .userInitiated) { await drain() }
        } else {
            operation = Task(priority: .userInitiated) { await drain() }
        }
        if pendingPosition != nil { seekTask = operation }
        return operation
    }

    package func toggleFullscreen() {
        guard let window, window.attachedSheet == nil else { return }
        window.toggleFullScreen(nil)
        reveal()
    }
}

extension MacPlayer {
    package var canShowDiagnostics: Bool {
        !isLive && !isMusic && !failed && !stopped && !pip.active && !pip.transitioning
            && panel == nil && subtitlePresentation == nil && editingQuality == nil
    }

    package var diagnosticSnapshots: AnyPublisher<PlaybackDiagnostics, Never> {
        engine.diagnostics.$liveTelemetry.compactMap { [weak self] telemetry -> PlaybackDiagnostics? in
            guard let self, !stopped, !isLive, !isMusic else { return nil }
            var sample = PlaybackDiagnostics(mode: .directPlay)
            if case .video(let video) = request {
                sample.mode = video.deliveryMode
                sample.sourceProvider = video.sourceProvider
            }
            guard engine.isSessionReady else { return sample }

            // Diagnostics describe the playing rendition, not the original file.
            // Exclude titles, server names and authenticated URLs.
            sample.videoCodec = PlaybackDiagnostics.friendlyCodecName(engine.sourceVideoCodecName)
            sample.frameRate = engine.sourceVideoFrameRate
            if engine.sourceVideoWidth > 0, engine.sourceVideoHeight > 0 {
                sample.resolution = .init(width: Int(engine.sourceVideoWidth), height: Int(engine.sourceVideoHeight))
                sample.hdr = switch engine.sourceVideoFormat {
                case .sdr: .sdr
                case .hdr10: .hdr10
                case .hdr10Plus: .hdr10Plus
                case .hlg: .hlg
                case .dolbyVision: .dolbyVision
                }
            }
            if let audio = engine.audioTracks.first(where: { $0.id == self.engine.activeAudioTrackIndex }) {
                sample.audioCodec = PlaybackDiagnostics.friendlyCodecName(audio.codec)
                sample.audioChannels = audio.channels > 0 ? audio.channels : nil
            }
            let time = engine.clock.currentTime
            let frontier = engine.clock.bufferedPosition
            sample.positionSeconds = time
            sample.durationSeconds = engine.duration
            sample.bufferedSecondsAhead = telemetry?.forwardBufferSeconds
            if time.isFinite, frontier.isFinite {
                sample.engineBufferedSecondsAhead = max(0, frontier - time)
            }
            sample.droppedVideoFrames = telemetry?.droppedFrameCount
            sample.observedFps = telemetry?.observedFps
            let bitrate = telemetry?.instantBitrateMbps.map { $0 * 1_000_000 }
            if engine.videoRoute == .remoteBypass {
                sample.indicatedBitrate = bitrate
            } else if engine.videoRoute == .loopback || engine.videoRoute == .software {
                sample.engineStatistics = .init(recentBitrate: bitrate, cachedBytes: telemetry?.cachedBytes)
            }
            return sample
        }.eraseToAnyPublisher()
    }
}

package struct MacPlayerView: View {
    @Bindable var player: MacPlayer
    let close: () -> Void
    let ended: () -> Void
    let tiled: Bool
    let acceptsKeys: Bool
    let multiview: (() -> Void)?

    package init(player: MacPlayer, close: @escaping () -> Void, ended: (() -> Void)? = nil,
                 tiled: Bool = false, acceptsKeys: Bool = true, multiview: (() -> Void)? = nil) {
        self.player = player
        self.close = close
        self.ended = ended ?? close
        self.tiled = tiled
        self.acceptsKeys = acceptsKeys
        self.multiview = multiview
    }

    package var body: some View {
        Group {
            if player.isMusic {
                MacMusicTimeline(player: player, fullPlayer: false)
            } else {
                video
            }
        }
        .onReceive(player.engine.$state) { state in
            player.update(state)
            if state == .ended { ended() }
        }
        .onAppear { player.startPlayback() }
    }

    private var video: some View {
        @Bindable var pip = player.pip
        return ZStack {
            Color.black
            AetherPlayerSurface(engine: player.engine)
                .allowsHitTesting(false)
            if player.preparingDiscResume || (!tiled && player.awaitingWindowFit) {
                Color.black.allowsHitTesting(false)
            }
            if !tiled {
                VideoWindowSurface(player: player)
                MacVideoChrome(player: player, visible: player.showsVideoControls, close: close, multiview: multiview)
            } else {
                MacCaptions(player: player, style: player.captionStyle, delay: player.subtitleDelay, controlsInset: 0)
                    .allowsHitTesting(false)
                MacPlaybackStatus(engine: player.engine).frame(width: 32, height: 32).allowsHitTesting(false)
            }
        }
        .frame(idealWidth: 760, idealHeight: 480)
        .background {
            if acceptsKeys {
                PlayerWindow(player: player, controlsVisible: player.showsVideoControls, close: close).id(tiled)
            }
        }
        .task { await player.loadSegments() }
        .fileImporter(isPresented: $player[presenting: .file],
                      allowedContentTypes: ["srt", "vtt", "ssa", "ass"].compactMap { UTType(filenameExtension: $0) }) { result in
            switch result {
            case .success(let url): player.importSubtitle(url)
            case .failure: player.subtitleFailed = true
            }
        }
        .alert("Couldn’t open subtitles.", isPresented: $player.subtitleFailed) { Button("OK") {} }
        .alert("Couldn’t start Picture in Picture.", isPresented: $pip.failed) { Button("OK") {} }
        .onChange(of: player.subtitlePresentation != nil || player.editingQuality != nil) { player.reveal() }
        .onChange(of: player.panelSettings.controlsAutoHide) { player.reveal(after: .playPause) }
        .onChange(of: player.panelSettings.identifySongs) { player.updateSongs() }
        .onReceive(player.engine.$videoRoute.removeDuplicates().receive(on: DispatchQueue.main)) { [weak player] _ in
            player?.updateSongs()
        }
    }
}

private struct VideoWindowSurface: NSViewRepresentable {
    let player: MacPlayer

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        if view.player !== player {
            view.cancelPress()
            view.player = player
        }
    }

    final class Surface: NSView {
        weak var player: MacPlayer?
        private var press: CGPoint?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            cancelPress()
            super.viewWillMove(toWindow: newWindow)
        }

        func cancelPress() {
            press = nil
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(toggle), object: nil)
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { cancelPress() }
            press = event.locationInWindow
        }

        override func mouseDragged(with event: NSEvent) {
            guard let press else { return }
            let point = event.locationInWindow
            guard hypot(point.x - press.x, point.y - press.y) >= 4 else { return }
            self.press = nil
            guard let window, window.isMovable, !window.styleMask.contains(.fullScreen) else { return }
            window.performDrag(with: event)
        }

        override func mouseUp(with event: NSEvent) {
            guard press != nil else { return }
            press = nil
            if event.clickCount == 2 {
                player?.toggleFullscreen()
            } else if event.clickCount == 1 {
                perform(#selector(toggle), with: nil, afterDelay: NSEvent.doubleClickInterval)
            }
        }

        @objc private func toggle() { player?.toggle() }
    }
}

enum MacVideoLayout {
    static let inset: CGFloat = 16
    static let barWidth: CGFloat = 624
    static let button: CGFloat = 28
    static let sliderTarget: CGFloat = 28
    static let dockTargetExtension: CGFloat = 4
    static let captionInset: CGFloat = 68

    static func editorWidth(in width: CGFloat) -> CGFloat {
        min(480, width * 0.46)
    }
}

package struct MacPlayerGlass<Surface: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    let shape: Surface

    package init(_ shape: Surface) { self.shape = shape }
    package init() where Surface == Capsule { shape = Capsule() }

    @ViewBuilder package func body(content: Content) -> some View {
        if opaque {
            content.background(Color(nsColor: .windowBackgroundColor), in: shape)
        } else if #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

struct MacVideoChrome: View {
    let player: MacPlayer
    let visible: Bool
    let close: () -> Void
    var multiview: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.macSubtitleEditor) private var subtitleEditor
    @State private var previewPage: SettingsSearchSubtitlePage?
    @FocusState private var focused: Bool
    @State private var hovered: Region?
    @State private var trackingMenu: ObjectIdentifier?
    @State private var upNextHeight: CGFloat = 0

    private enum Region { case window, transport }

    var body: some View {
        let editing = player.editingSubtitleStyle
        let showTransport = visible && !editing
        let actionsBottom = visible ? MacVideoLayout.captionInset : 40
        let captionInset = !editing && upNextHeight > 0
            ? actionsBottom + upNextHeight : (showTransport ? MacVideoLayout.captionInset : 0)
        ZStack {
            if !player.pip.active {
                MacCaptions(player: player, style: player.captionStyle, delay: player.subtitleDelay,
                            controlsInset: captionInset,
                            editing: editing, samplePage: editing ? previewPage : nil, paused: editing && player.state == .paused)
                    .allowsHitTesting(false)
            }
            if !editing, !player.isLive, !player.segments.isEmpty || player.upNext != nil {
                MacPlaybackActions(player: player, upNextHeight: $upNextHeight)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, MacVideoLayout.inset)
                    .padding(.bottom, actionsBottom)
            }
            if player.failed {
                ContentUnavailableView("Couldn’t play this video", systemImage: "exclamationmark.triangle")
                    .environment(\.colorScheme, .dark)
            } else {
                MacPlaybackStatus(engine: player.engine)
                    .frame(width: 32, height: 32)
                    .allowsHitTesting(false)
            }
            if editing || (visible && player.panel != nil) {
                Button {
                    if editing { player.subtitlePresentation = nil }
                    else { player.dismissPanel() }
                } label: {
                    Color.clear.contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityHidden(true)
            }
            if visible || player.hasPresentedControls {
                VStack(spacing: 0) {
                    MacPlayerHeader(player: player, interactive: showTransport && !player.scrubbing,
                                    close: close, hover: hover(.window))
                        .padding(.top, 8)
                        .opacity(player.scrubbing ? 0 : 1)
                        .allowsHitTesting(!player.scrubbing)
                        .accessibilityHidden(player.scrubbing)
                        .zIndex(1)
                    Spacer(minLength: 0)
                    if !player.failed {
                        MacVideoTransport(player: player, visible: showTransport, multiview: multiview)
                            .onHover(perform: hover(.transport))
                            .padding(MacVideoLayout.inset)
                    }
                }
                .focused($focused)
                .opacity(showTransport ? 1 : 0)
                .allowsHitTesting(showTransport)
                .disabled(editing)
                .accessibilityHidden(!showTransport)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: visible)
        .tint(.primary)
        .overlay {
            if case .style(let bitmap) = player.subtitlePresentation, let model = player.subtitles, let subtitleEditor {
                GeometryReader { proxy in
                    subtitleEditor.editor(model: model, live: player.isLive, bitmap: bitmap) {
                        player.subtitlePresentation = nil
                    }
                    .frame(width: MacVideoLayout.editorWidth(in: proxy.size.width))
                    .contentShape(.rect)
                    .padding(MacVideoLayout.inset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
        }
        .onPreferenceChange(MacSubtitlePreviewPage.self) { previewPage = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { note in
            guard trackingMenu == nil, let menu = note.object as? NSMenu,
                  let window = player.window, NSApp.currentEvent?.window === window else { return }
            trackingMenu = ObjectIdentifier(menu)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { note in
            guard let menu = note.object as? NSMenu, trackingMenu == ObjectIdentifier(menu) else { return }
            trackingMenu = nil
        }
        .onChange(of: hovered != nil || trackingMenu != nil || focused || voiceOver || switchControl, initial: true) { [weak player] _, pinned in
            guard let player, player.pointerOverControls != pinned else { return }
            player.pointerOverControls = pinned
            player.reveal()
        }
    }

    // AppKit can retain the final hover callback after player teardown.
    private func hover(_ region: Region) -> (Bool) -> Void {
        { [hovered = $hovered] inside in
            if inside { hovered.wrappedValue = region }
            else if hovered.wrappedValue == region { hovered.wrappedValue = nil }
        }
    }
}

struct MacPlayerTrackingArea: NSViewRepresentable {
    @Binding var hovered: Bool
    var identifier: String?

    final class Surface: NSView {
        var changed: ((Bool) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { changed?(true) }
        override func mouseExited(with event: NSEvent) { changed?(false) }
    }

    func makeNSView(context: Context) -> Surface {
        let surface = Surface()
        surface.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                               owner: surface, userInfo: nil))
        return surface
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.identifier = identifier.map(NSUserInterfaceItemIdentifier.init(rawValue:))
        view.changed = { [hovered = $hovered] inside in hovered.wrappedValue = inside }
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        view.changed = nil
    }
}

package struct MacPlayerArtworkBounds: PreferenceKey {
    package static let defaultValue: Anchor<CGRect>? = nil
    package static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct MacPlayerRollover: ViewModifier {
    var pressed = false
    var artwork = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func body(content: Content) -> some View {
        let intensity = enabled ? (pressed ? 0.28 : hovered ? 0.16 : 0) : 0
        Group {
            if artwork {
                content.overlayPreferenceValue(MacPlayerArtworkBounds.self) { bounds in
                    let shape = CardGeometry.card
                    let highlight = shape.fill(.primary.opacity(intensity))
                        .overlay { shape.strokeBorder(.primary.opacity(intensity * 4), lineWidth: 1.5) }
                        .allowsHitTesting(false)
                    if let bounds {
                        GeometryReader { proxy in
                            let frame = proxy[bounds]
                            highlight.frame(width: frame.width, height: frame.height)
                                .position(x: frame.midX, y: frame.midY)
                        }
                        .allowsHitTesting(false)
                    } else {
                        highlight.aspectRatio(16 / 9, contentMode: .fit)
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
            } else {
                content.overlay {
                    Capsule().fill(.primary.opacity(intensity)).allowsHitTesting(false)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .background { MacPlayerTrackingArea(hovered: $hovered).accessibilityHidden(true) }
    }
}

package struct MacVideoButtonStyle: ButtonStyle {
    package enum Face: Equatable { case icon, pill, artwork, circle(CGFloat), musicDock(DockControl) }

    package enum DockControl {
        case mode, previous, playPause, next

        var diameter: CGFloat {
            switch self {
            case .mode: 24
            case .previous, .next: 31
            case .playPause: 40
            }
        }

        var scale: CGSize {
            switch self {
            case .mode: .init(width: 0.9, height: 0.9)
            case .previous, .next: .init(width: 0.90, height: 0.93)
            case .playPause: .init(width: 0.82, height: 0.87)
            }
        }

        var anchor: UnitPoint {
            switch self {
            case .mode: .center
            case .previous: .init(x: 0.25, y: 0.5)
            case .next: .init(x: 0.75, y: 0.5)
            case .playPause: .init(x: 0.5, y: 0.55)
            }
        }
    }

    private let face: Face
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    package init(_ face: Face = .icon) {
        self.face = face
    }

    package func makeBody(configuration: Configuration) -> some View {
        feedback(configuration)
            .contentShape(face == .artwork ? AnyShape(Rectangle()) : AnyShape(Capsule()))
            .opacity(enabled ? 1 : 0.6)
    }

    @ViewBuilder private func feedback(_ configuration: Configuration) -> some View {
        switch face {
        case .musicDock(let control):
            configuration.label
                .foregroundStyle(scheme == .dark ? Color.white : Color.black)
                .modifier(MusicButtonPress(pressed: configuration.isPressed, scale: control.scale,
                                           anchor: control.anchor, wash: (scheme == .dark ? Color.black : .white).opacity(0.5),
                                           diameter: control.diameter))
        case .circle(let diameter):
            configuration.label
                .modifier(MusicButtonPress(pressed: configuration.isPressed, wash: .primary.opacity(0.28),
                                           diameter: diameter))
        case .icon, .pill, .artwork:
            let size = face == .icon ? MacVideoLayout.button : nil
            configuration.label
                .frame(width: size, height: size)
                .modifier(MacPlayerRollover(pressed: configuration.isPressed, artwork: face == .artwork))
        }
    }
}

private struct MacJumpButton: View {
    let player: MacPlayer
    let forward: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        let interval = forward ? player.forward : player.backward
        let action = forward ? Text("Jump forward") : Text("Jump back")
        let title = action + Text(verbatim: " · \(interval.title(locale: locale))")
        Button {
            if forward { player.skipForward() } else { player.skipBackward() }
        } label: {
            Label { title } icon: { Image(systemName: forward ? interval.forwardSymbol : interval.backwardSymbol) }
        }
        .help(title)
    }
}

private struct MacVideoTransport: View {
    let player: MacPlayer
    let visible: Bool
    let multiview: (() -> Void)?

    var body: some View {
        HStack(spacing: player.isLive ? 4 : 8) {
            if !player.isLive {
                MacJumpButton(player: player, forward: false)
            }
            Button(player.intendsPlayback ? "Pause" : "Play", systemImage: player.intendsPlayback ? "pause.fill" : "play.fill", action: player.toggle)
                .help(player.intendsPlayback ? "Pause" : "Play")
            if !player.isLive {
                MacJumpButton(player: player, forward: true)
                if visible {
                    MacTimeline(player: player)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                } else {
                    Spacer()
                }
            } else {
                Label("Live", systemImage: "antenna.radiowaves.left.and.right")
                    .labelStyle(.titleAndIcon).font(.headline).padding(.horizontal, 8)
                if let multiview {
                    Button("Multiview", systemImage: "rectangle.split.2x2", action: multiview)
                        .help("Multiview")
                        .disabled(player.pip.active || player.pip.transitioning)
                }
            }
            MacTracks(player: player, kind: .subtitles)
            MacTracks(player: player, kind: .audio)
            MacTracks(player: player)
        }
        .font(.title3.weight(.medium))
        .labelStyle(.iconOnly)
        .buttonStyle(MacVideoButtonStyle())
        .padding(.horizontal, player.isLive ? 10 : 12).padding(.vertical, 4)
        .frame(maxWidth: player.isLive ? nil : MacVideoLayout.barWidth)
        .modifier(MacPlayerGlass())
    }
}

private struct MacPlaybackStatus: NSViewRepresentable {
    let engine: AetherEngine

    final class Coordinator {
        weak var engine: AetherEngine?
        var phase: AnyCancellable?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSProgressIndicator {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false
        return spinner
    }

    func updateNSView(_ spinner: NSProgressIndicator, context: Context) {
        guard context.coordinator.engine !== engine else { return }
        context.coordinator.engine = engine
        context.coordinator.phase = engine.$playbackPhase.map { phase in
            switch phase {
            case .loading, .seeking, .rebuffering, .stalled: true
            default: false
            }
        }.removeDuplicates().sink { [weak spinner] waiting in
            if waiting { spinner?.startAnimation(nil) }
            else { spinner?.stopAnimation(nil) }
        }
    }
}

@Animatable
package struct MacMusicTimeline: View {
    let player: MacPlayer
    let fullPlayer: Bool
    var expansion: CGFloat

    package init(player: MacPlayer, fullPlayer: Bool) {
        self.player = player
        self.fullPlayer = fullPlayer
        expansion = fullPlayer || player.musicTimelineExpanded ? 1 : 0
    }

    package var body: some View {
        MacTimeline(player: player, expansion: expansion, fullPlayer: fullPlayer)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, fullPlayer ? 0 : -MacVideoLayout.dockTargetExtension)
    }
}

private class MacPlayerSlider: NSSlider {
    weak var player: MacPlayer?
    var adjustmentStep: Double { 1 }

    override func keyDown(with event: NSEvent) {
        guard isEnabled, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              event.specialKey == .leftArrow || event.specialKey == .rightArrow else {
            super.keyDown(with: event)
            return
        }
        let forward = (event.specialKey == .rightArrow) == (userInterfaceLayoutDirection == .leftToRight)
        _ = adjust(by: forward ? adjustmentStep : -adjustmentStep)
    }

    override func accessibilityPerformIncrement() -> Bool { adjust(by: adjustmentStep) }
    override func accessibilityPerformDecrement() -> Bool { adjust(by: -adjustmentStep) }

    private func adjust(by amount: Double) -> Bool {
        guard isEnabled, let player, !player.scrubbing else { return false }
        let next = min(maxValue, max(minValue, doubleValue + amount))
        guard next != doubleValue else { return false }
        doubleValue = next
        return sendAction(action, to: target)
    }
}

private struct MacTimeline: NSViewRepresentable {
    let player: MacPlayer
    var expansion: CGFloat = 0
    var fullPlayer = false

    class Position: MacPlayerSlider {
        let elapsed = NSTextField(labelWithString: "")
        let total = NSTextField(labelWithString: "")
        var labelLocale: Locale?
        var subscriptions: Set<AnyCancellable> = []
        private var displayedSecond: Double?
        private var duration: Double = 0
        private var timePattern: Duration.TimeFormatStyle.Pattern {
            if duration.rounded() >= 3_600 { return .hourMinuteSecond }
            return player?.isMusic == true && duration.rounded() < 600 ? .minuteSecond : .minuteSecond(padMinuteToLength: 2)
        }

        override func mouseDown(with event: NSEvent) {
            guard let player, isEnabled else { return }
            let before = doubleValue
            player.scrubbing = true
            player.reveal()
            super.mouseDown(with: event)
            player.scrubbing = false
            if doubleValue != before { player.seek(doubleValue) }
            player.reveal()
        }

        @objc func changed() {
            display(doubleValue)
            if player?.scrubbing == false { player?.seek(doubleValue) }
        }

        func updateDuration(_ seconds: Double) {
            duration = seconds
            maxValue = max(1, seconds)
            isEnabled = seconds > 0
            displayedSecond = nil
        }

        func display(_ value: Double) {
            guard value.isFinite else { return }
            let time = max(0, value)
            if doubleValue != time { doubleValue = time }
            let second = time.rounded(.down)
            if displayedSecond != second {
                displayedSecond = second
                elapsed.stringValue = Duration.seconds(second).formatted(.time(pattern: timePattern))
                let remaining = max(0, duration.rounded() - second)
                total.stringValue = isEnabled ? "−" + Duration.seconds(remaining).formatted(.time(pattern: timePattern)) : "–:––"
                setAccessibilityValueDescription(elapsed.stringValue)
            }
        }
    }

    final class MusicStack: NSStackView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            super.hitTest(point) as? MusicPosition
        }
    }

    final class MusicPosition: Position {
        static let hoverHeight: CGFloat = 20
        var fullPlayer = false
        private var hoverTask: Task<Void, Never>?
        private var hovered = false
        private var focused = false
        private var pressed: Bool { player?.scrubbing == true }
        var expansion: CGFloat = 0 {
            didSet {
                elapsed.alphaValue = max(0, expansion * 3 - 2)
                total.alphaValue = elapsed.alphaValue
                needsDisplay = true
            }
        }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

        override func mouseMoved(with event: NSEvent) {
            guard isEnabled, !hovered else { return }
            let y = convert(event.locationInWindow, from: nil).y
            guard (isFlipped ? bounds.maxY - y : y - bounds.minY) <= Self.hoverHeight else {
                cancelHover()
                return
            }
            guard hoverTask == nil else { return }
            hoverTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
                guard let self, !Task.isCancelled, window != nil, isEnabled else { return }
                hovered = true
                refresh()
            }
        }

        private func cancelHover() {
            hoverTask?.cancel()
            hoverTask = nil
        }

        override func mouseExited(with event: NSEvent) {
            cancelHover()
            hovered = false
            refresh()
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            focused = true
            refresh()
            return true
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            focused = false
            refresh()
            return true
        }

        private func refresh() {
            player?.musicTimelineExpanded = pressed || hovered || focused
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            let progress = pressed ? 1 : expansion
            let height: CGFloat = pressed ? 10 : fullPlayer ? 6 : 2 + 6 * progress
            let inset = 6 + 8 * progress + (fullPlayer ? 0 : MacVideoLayout.dockTargetExtension)
            let y = isFlipped ? bounds.maxY - inset : bounds.minY + inset
            let track = CGRect(x: bounds.minX, y: y - height / 2, width: bounds.width, height: height)
            let path = NSBezierPath(roundedRect: track, xRadius: height / 2, yRadius: height / 2)
            NSColor.labelColor.withAlphaComponent(0.18 + 0.12 * progress).setFill()
            path.fill()
            guard isEnabled, maxValue > 0 else { return }
            let width = track.width * CGFloat(doubleValue / maxValue)
            let x = userInterfaceLayoutDirection == .rightToLeft ? track.maxX - width : track.minX
            path.addClip()
            NSColor.labelColor.withAlphaComponent(0.76 + 0.24 * progress).setFill()
            CGRect(x: x, y: track.minY, width: width, height: height).fill()
        }

        private func preview(_ event: NSEvent) {
            guard bounds.width > 0 else { return }
            let x = convert(event.locationInWindow, from: nil).x
            let fraction = min(1, max(0, (x - bounds.minX) / bounds.width))
            display(maxValue * (userInterfaceLayoutDirection == .rightToLeft ? 1 - fraction : fraction))
            needsDisplay = true
        }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled, let player else { return }
            cancelHover()
            hovered = true
            player.scrubbing = true
            preview(event)
            refresh()
        }

        override func mouseDragged(with event: NSEvent) {
            if pressed { preview(event) }
        }

        override func mouseUp(with event: NSEvent) {
            guard pressed else { return }
            preview(event)
            hovered = bounds.contains(convert(event.locationInWindow, from: nil))
            player?.scrubbing = false
            player?.seek(doubleValue)
            refresh()
        }

        func detach() {
            cancelHover()
            if pressed { player?.scrubbing = false }
            player?.musicTimelineExpanded = false
        }
    }

    func makeCoordinator() -> Position { player.isMusic ? MusicPosition() : Position() }

    func makeNSView(context: Context) -> NSStackView {
        let slider = context.coordinator
        slider.isContinuous = true
        slider.target = slider
        slider.action = #selector(Position.changed)
        slider.setAccessibilityIdentifier("playback-position")
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.controlSize = .small
        let extensionHeight = player.isMusic && !fullPlayer ? MacVideoLayout.dockTargetExtension : 0
        slider.heightAnchor.constraint(equalToConstant: MacVideoLayout.sliderTarget + extensionHeight).isActive = true
        slider.trackFillColor = .labelColor
        for label in [slider.elapsed, slider.total] {
            let style: NSFont.TextStyle = fullPlayer ? .caption1 : player.isMusic ? .body : .callout
            label.font = .monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: style).pointSize,
                                                    weight: .medium)
            label.textColor = fullPlayer ? .secondaryLabelColor : .labelColor
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        if let music = slider as? MusicPosition {
            music.fullPlayer = fullPlayer
            slider.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
                .mouseEnteredAndExited, .mouseMoved, .enabledDuringMouseDrag], owner: slider, userInfo: nil))
            slider.elapsed.alphaValue = 0
            slider.total.alphaValue = 0
            let times = NSStackView(views: [slider.elapsed, NSView(), slider.total])
            let stack = MusicStack(views: fullPlayer ? [slider, times] : [times, slider])
            stack.orientation = .vertical
            stack.alignment = .width
            stack.spacing = -6
            stack.setHuggingPriority(.defaultLow, for: .horizontal)
            return stack
        }
        let stack = NSStackView(views: [slider.elapsed, slider, slider.total])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.setHuggingPriority(.defaultLow, for: .horizontal)
        return stack
    }

    func updateNSView(_ view: NSStackView, context: Context) {
        let slider = context.coordinator
        let locale = context.environment.locale
        if slider.labelLocale != locale || slider.player !== player {
            slider.labelLocale = locale
            let position = LocalizedStringResource("Playback position").macString(locale: locale)
            slider.toolTip = player.isMusic ? nil : position
            slider.setAccessibilityLabel(position)
            slider.elapsed.setAccessibilityLabel(LocalizedStringResource("Elapsed time").macString(locale: locale))
            slider.total.setAccessibilityLabel(LocalizedStringResource("Remaining time").macString(locale: locale))
        }
        if let music = slider as? MusicPosition { music.expansion = expansion }
        guard slider.player !== player else { return }
        slider.subscriptions.removeAll()
        slider.player = player
        player.engine.$duration.removeDuplicates().sink { [weak slider, weak player] duration in
            guard let slider, let player else { return }
            let seconds = duration.isFinite ? max(0, duration) : 0
            slider.updateDuration(player.timelineDuration(seconds))
            if !player.scrubbing { slider.display(player.previewOffset + (player.pendingPosition ?? player.engine.currentTime)) }
        }.store(in: &slider.subscriptions)
        player.seekPosition.combineLatest(player.engine.clock.$currentTime).sink { [weak slider, weak player] target, time in
            guard let slider, let player, !player.scrubbing else { return }
            slider.display(player.previewOffset + (target ?? time))
        }.store(in: &slider.subscriptions)
    }

    static func dismantleNSView(_ view: NSStackView, coordinator: Position) {
        (coordinator as? MusicPosition)?.detach()
        coordinator.subscriptions.removeAll()
        coordinator.player = nil
    }
}

package struct MacPlayerVolume: NSViewRepresentable {
    let width: CGFloat
    let player: MacPlayer
    let leading: CGFloat
    let trailing: CGFloat

    package init(width: CGFloat, player: MacPlayer, leading: CGFloat = 0, trailing: CGFloat = 0) {
        self.width = width
        self.player = player
        self.leading = leading
        self.trailing = trailing
    }

    package final class Surface: NSStackView {
        fileprivate let slider = Control()
        let speaker = NSImageView()
        let audible = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: nil)
        let muted = NSImage(systemSymbolName: "speaker.slash.fill", accessibilityDescription: nil)

        package override func hitTest(_ point: NSPoint) -> NSView? {
            super.hitTest(point) == nil ? nil : slider
        }
    }

    fileprivate final class Control: MacPlayerSlider {
        override var adjustmentStep: Double { 0.05 }
        override var mouseDownCanMoveWindow: Bool { false }

        private var grabOffset: CGFloat?

        override func mouseDown(with event: NSEvent) {
            grabOffset = nil
            track(event)
        }

        override func mouseDragged(with event: NSEvent) { track(event) }

        override func mouseUp(with event: NSEvent) {
            guard grabOffset != nil else { return }
            track(event)
            grabOffset = nil
            player?.reveal()
        }

        private func track(_ event: NSEvent) {
            guard isEnabled, let cell = cell as? NSSliderCell else { return }
            let point = convert(event.locationInWindow, from: nil)
            let knob = cell.knobRect(flipped: isFlipped)
            if grabOffset == nil {
                guard bounds.contains(point) else { return }
                grabOffset = event.type == .leftMouseDown && knob.contains(point) ? point.x - knob.midX : 0
            }
            let rail = cell.barRect(flipped: isFlipped).insetBy(dx: knob.width / 2, dy: 0)
            guard let grabOffset, rail.width > 0 else { return }
            let fraction = min(1, max(0, (point.x - grabOffset - rail.minX) / rail.width))
            let value = userInterfaceLayoutDirection == .rightToLeft ? 1 - fraction : fraction
            guard doubleValue != value else { return }
            doubleValue = value
            sendAction(action, to: target)
        }

        @objc func changed() { player?.volume = doubleValue }
    }

    package func makeNSView(context: Context) -> Surface {
        let surface = Surface()
        let slider = surface.slider
        slider.maxValue = 1
        slider.controlSize = .small
        slider.trackFillColor = .labelColor
        slider.isContinuous = true
        slider.target = slider
        slider.action = #selector(Control.changed)
        slider.setAccessibilityIdentifier("playback-volume")
        slider.widthAnchor.constraint(equalToConstant: width).isActive = true
        slider.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let speaker = surface.speaker
        speaker.symbolConfiguration = .init(textStyle: player.isMusic ? .title2 : .headline)
        speaker.image = surface.audible
        speaker.widthAnchor.constraint(equalToConstant: speaker.intrinsicContentSize.width).isActive = true
        speaker.contentTintColor = .labelColor
        speaker.setAccessibilityElement(false)
        surface.orientation = .horizontal
        surface.alignment = .centerY
        surface.spacing = 8
        surface.addArrangedSubview(player.isMusic ? slider : speaker)
        surface.addArrangedSubview(player.isMusic ? speaker : slider)
        return surface
    }

    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: Surface, context: Context) -> CGSize? {
        nsView.fittingSize
    }

    package func updateNSView(_ surface: Surface, context: Context) {
        let rtl = context.environment.layoutDirection == .rightToLeft
        surface.edgeInsets = .init(top: 0, left: rtl ? trailing : leading, bottom: 0, right: rtl ? leading : trailing)
        surface.speaker.image = player.volume == 0 ? surface.muted : surface.audible
        let slider = surface.slider
        slider.player = player
        slider.isEnabled = context.environment.isEnabled
        if slider.doubleValue != player.volume { slider.doubleValue = player.volume }
        let locale = context.environment.locale
        let label = LocalizedStringResource("Volume").macString(locale: locale)
        slider.setAccessibilityLabel(label)
        slider.setAccessibilityValueDescription(player.volume.formatted(.percent.precision(.fractionLength(0)).locale(locale)))
        slider.toolTip = label
    }
}

package struct MacQualityChoices: View {
    let support: StreamingQualitySupport
    @Binding var selection: StreamingQuality
    @Binding var editing: StreamingQuality?

    package init(support: StreamingQualitySupport, selection: Binding<StreamingQuality>, editing: Binding<StreamingQuality?>) {
        self.support = support
        _selection = selection
        _editing = editing
    }

    package var body: some View {
        MacMenuChoices(choices, selection: $selection) { Text($0.title) }
        Divider()
        Button("Custom…") { editing = selection }
    }

    private var choices: [StreamingQuality] {
        var presets = support.supportedPresets
        if case .custom = selection, support.validationMessage(for: selection) == nil {
            presets.append(selection)
        }
        return presets
    }
}

private struct MacTracks: View {
    enum Kind { case audio, subtitles, more }

    let player: MacPlayer
    var kind: Kind = .more

    var body: some View {
        switch kind {
        case .audio, .subtitles:
            MacTrackSelectionMenu(player: player, audio: kind == .audio)
        case .more:
            MacPlaybackOptions(player: player)
        }
    }
}

struct MacPlayerMenuButton<Content: View>: View {
    let title: LocalizedStringKey
    let symbol: String
    let identifier: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu(content: content) { Image(systemName: symbol) }
            .labelStyle(.titleAndIcon)
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(MacVideoButtonStyle())
            .help(Text(title))
            .accessibilityLabel(Text(title))
            .accessibilityIdentifier(identifier)
    }
}

private struct MacPlaybackOptions: View {
    @Bindable var player: MacPlayer
    private var engine: AetherEngine { player.engine }
    @State private var chapters: [MediaChapter] = []
    @State private var titles: [TitleInfo] = []

    var body: some View {
        MacPlayerMenuButton(title: "Playback options", symbol: "ellipsis", identifier: "player-playback-options") {
            if let menu = player.streamMenu, menu.versions.count > 1 {
                Section {
                    Picker("Version", selection: Binding(get: { menu.selectedID }, set: { id in
                        if let id { menu.select(.version(id)) }
                    })) {
                        ForEach(Array(menu.versions.enumerated()), id: \.element.id) { index, version in
                            if !menu.hideText(), let label = version.displayLabel {
                                Text(verbatim: label).tag(Optional(version.id))
                            } else if let resolution = version.resolutionLabel {
                                Text("Version \(index + 1) · \(resolution)").tag(Optional(version.id))
                            } else {
                                Text("Version \(index + 1)").tag(Optional(version.id))
                            }
                        }
                    }
                    .pickerStyle(.inline)
                    .disabled(!player.canChangeStream)
                }
            }
            if let menu = player.streamMenu, let support = menu.support {
                Menu("Quality") {
                    MacQualityChoices(support: support, selection: Binding(
                        get: { menu.quality }, set: { menu.select(.quality($0)) }
                    ), editing: $player.editingQuality)
                }
                .disabled(!player.canChangeStream)
            }
            Picker("Playback Speed", selection: $player.speed) {
                ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 1.75, 2].filter { $0 <= engine.maxSupportedRate }, id: \.self) { rate in
                    Text(verbatim: rate.formatted() + "×").tag(rate)
                }
            }
            .disabled(player.isLive)
            MacPlayerChapterMenu(player: player, chapters: chapters, hideSpoilers: player.panelContent?.hideSpoilers == true)
            if titles.count > 1 {
                Menu("Titles") {
                    ForEach(titles) { title in Button(title.name) { engine.selectTitle(id: title.id) } }
                }
            }
        }
        .onReceive(player.drawerChapterUpdates) { chapters = $0 }
        .onReceive(engine.$discTitles) { titles = $0 }
    }
}

@MainActor
package protocol MacSubtitleEditorProvider {
    func editor(model: SubtitleStyleModel, live: Bool, bitmap: Bool, dismiss: @escaping () -> Void) -> AnyView
}

extension EnvironmentValues {
    @Entry package var macSubtitleEditor: (any MacSubtitleEditorProvider)?
}

private struct MacTrackSelectionMenu: View {
    @Bindable var player: MacPlayer
    let audio: Bool
    private var engine: AetherEngine { player.engine }
    @Environment(\.locale) private var locale
    @Environment(\.macSubtitleEditor) private var subtitleEditor
    @State private var tracks: [TrackInfo] = []
    @State private var route: VideoRoute = .none
    @State private var selectedID: Int?
    @State private var secondaryID: Int?

    var body: some View {
        let inventory = player.menuTracks(tracks, route: route, audio: audio)
        let options = MacTrackOption.rows(inventory, locale: locale)
        Group {
            if audio {
                if options.isEmpty {
                    Color.clear.frame(width: 0, height: 0)
                } else {
                    MacPlayerMenuButton(title: "Audio", symbol: "waveform", identifier: "player-audio") {
                        picker(options).disabled(options.count == 1)
                    }
                }
            } else {
                let primary = options.first { $0.id == selectedID.map(MacTrackOption.ID.decoder) }?.track
                let nativeOnly = route == .remoteBypass && primary?.isExternal == false
                MacPlayerMenuButton(title: "Subtitles", symbol: "captions.bubble", identifier: "player-subtitles") {
                    if !options.isEmpty || selectedID != nil {
                        picker(options)
                        Divider()
                    }
                    if secondaryID != nil || (options.count > 1 && (route != .remoteBypass || inventory.contains(where: \.isExternal))) {
                        Menu("Secondary Subtitles") {
                            picker(options, secondary: true)
                        }
                    }
                    Button("Open Subtitle File…") { player.subtitlePresentation = .file }
                    Menu("Subtitle Timing") {
                        Button("Earlier") { player.subtitleDelay = max(-60, player.subtitleDelay - 0.25) }
                        Button("Later") { player.subtitleDelay = min(60, player.subtitleDelay + 0.25) }
                        Button("Reset (\(player.subtitleDelay.formatted()) s)") { player.subtitleDelay = 0 }
                    }
                    if player.subtitles != nil, subtitleEditor != nil,
                       secondaryID != nil || (!nativeOnly && (!player.burnedInSubtitles || primary != nil)) {
                        Divider()
                        Button("Customize subtitle style", systemImage: "paintpalette") {
                            player.subtitlePresentation = .style(bitmap: primary?.isBitmapSubtitle == true)
                        }
                    }
                }
                .onReceive(engine.$activeSecondarySubtitleTrackIndex) { secondaryID = $0 }
            }
        }
        .onReceive(audio ? engine.$audioTracks : engine.$subtitleTracks) { tracks = $0 }
        .onReceive(audio ? engine.$activeAudioTrackIndex : engine.$activeSubtitleTrackIndex) { selectedID = $0 }
        .onReceive(engine.$videoRoute) { route = $0 }
    }

    private func picker(_ options: [MacTrackOption], secondary: Bool = false) -> some View {
        let current = (secondary ? secondaryID : selectedID).map(MacTrackOption.ID.decoder)
        let selected = options.first { $0.id == current }
            ?? (audio ? options.first { $0.track.isDefault } ?? options.first : nil)
        let other = secondary ? selectedID : secondaryID
        let bitmapPrimary = secondary && options.contains {
            $0.id == other.map(MacTrackOption.ID.decoder) && $0.track.isBitmapSubtitle
        }
        return Picker("Track", selection: Binding(get: { selected?.id }, set: { id in
            if let id, let option = options.first(where: { $0.id == id }) {
                player.selectMenuTrack(option, secondary: secondary)
            } else if id == nil && !audio {
                player.selectSubtitleOff(secondary: secondary)
            }
        })) {
            if !audio {
                Text(MacTrackOption.off).tag(MacTrackOption.ID?.none)
            }
            ForEach(options) { option in
                Text(verbatim: option.title).tag(Optional(option.id))
                    .disabled(!option.isAvailable(secondary: secondary, other: other, bitmapPrimary: bitmapPrimary,
                                                  remoteBypass: route == .remoteBypass))
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

extension MacPlayer {
    fileprivate func menuTracks(_ tracks: [TrackInfo], route: VideoRoute, audio: Bool) -> [MediaTrack] {
        let video: PlaybackRequest? = if case .video(let video) = request { video } else { nil }
        if audio {
            let decoded = DecoderTracks.audio(tracks, route: route)
            let enriched = video?.isTranscoding == false ? video?.enrichedAudioTracks(decoded, engine: .plozzigen) ?? decoded : decoded
            return enriched.sortedByPreferredLanguage((video?.preferredAudioLanguages ?? []).map(Optional.some))
        }

        let provider = video?.subtitleTracks ?? []
        let decoded = DecoderTracks.subtitles(tracks, route: route)
        let subtitles = zip(tracks, decoded).map { info, track in
            var source = provider.first { candidate in
                if info.isExternal {
                    return candidate.isExternal && registered[candidate.id] == track.id
                }
                guard !candidate.isExternal, video?.isTranscoding != true else { return false }
                return (candidate.originalSubtitleStreamIndex ?? candidate.id) == track.id
                    && (candidate.language == nil || track.language == nil || LanguageMatch.matches(candidate.language, track.language))
            }
            source?.id = track.id
            var result = track.enriched(withProvider: source)
            result.isExternal = info.isExternal
            result.providerSubtitleID = source?.providerSubtitleID
            return result
        }
        let preferred = (video?.preferredSubtitleLanguages ?? []).map(Optional.some)
        return (subtitles + sidecars).sortedByPreferredLanguage(preferred + [LanguageMatch.deviceLanguageCode])
    }

    func selectSubtitleOff(secondary: Bool) {
        chooseSubtitle(nil, secondary: secondary)
        if !secondary { rememberSubtitle(.off) }
    }

    func selectMenuTrack(_ option: MacTrackOption, secondary: Bool) {
        // Revalidate a menu choice at activation because the decoder can replace its track
        // inventory while the native menu remains open.
        guard !stopped else { return }
        let audio = option.track.kind == .audio
        let current = menuTracks(audio ? engine.audioTracks : engine.subtitleTracks, route: engine.videoRoute, audio: audio)
        guard current.contains(option.track) else { return }
        if audio {
            if current.count > 1 && option.track.id != engine.activeAudioTrackIndex {
                audioDiscovery = nil
                if case .video(let video) = request, !video.usesUnidentifiedDiscTimeline {
                    let tracks = DecoderTracks.audio(engine.audioTracks, route: engine.videoRoute)
                    if let track = tracks.first(where: { $0.id == option.track.id }) {
                        let source = video.isTranscoding ? nil : video.providerAudioTrack(for: track, in: tracks, engine: .plozzigen)
                        trackMemory?.recordAudioSelection(track, for: video, providerTrack: source,
                            decoderLocal: source == nil && (video.isTranscoding || video.independentAudioIDs(engine: .plozzigen)))
                    }
                }
                engine.selectAudioTrack(index: option.track.id)
            }
            return
        }
        applySubtitle(option.track, in: current, secondary: secondary, manual: true)
    }

    private func applySubtitle(_ track: MediaTrack, in current: [MediaTrack], secondary: Bool, manual: Bool) {
        let option = MacTrackOption(track: track, title: track.displayTitle)
        let primary = engine.activeSubtitleTrackIndex
        let bitmap = current.contains { $0.deliverySource == nil && $0.id == primary && $0.isBitmapSubtitle }
        guard option.isAvailable(secondary: secondary, other: secondary ? primary : engine.activeSecondarySubtitleTrackIndex,
                                 bitmapPrimary: bitmap, remoteBypass: engine.videoRoute == .remoteBypass) else { return }
        if !secondary {
            initialSubtitles = nil
            sidecarLoad = nil
        }
        if option.track.isBitmapSubtitle {
            chooseSubtitle(nil, secondary: true)
        }
        switch option.id {
        case .decoder(let id):
            chooseSubtitle(id, secondary: secondary)
            if !secondary, registered.values.contains(id) {
                confirmSidecar(id, track: track, manual: manual)
            } else if manual && !secondary && engine.activeSubtitleTrackIndex == id {
                rememberSubtitle(RememberedSubtitleSelection(track: track))
            }
        case .sidecar: chooseSidecar(track, secondary: secondary, manual: manual)
        }
    }
}

struct MacTrackOption: Identifiable {
    enum ID: Hashable { case decoder(Int), sidecar(Int) }
    var id: ID { track.deliverySource == nil ? .decoder(track.id) : .sidecar(track.id) }
    let track: MediaTrack
    let title: String // l10n:content — provider name and locale-formatted track attributes
    static let off = LocalizedStringResource("subtitlePicker.option.off", defaultValue: "Off")

    func isAvailable(secondary: Bool, other: Int?, bitmapPrimary: Bool, remoteBypass: Bool = false) -> Bool {
        id != other.map(ID.decoder) && !(secondary && (bitmapPrimary || track.isBitmapSubtitle || (remoteBypass && !track.isExternal)))
    }

    static func rows(_ tracks: [MediaTrack], locale: Locale) -> [Self] {
        func localized(_ resource: LocalizedStringResource) -> String { resource.macString(locale: locale) }
        func title(_ label: TrackLabel) -> String { // l10n:content — combines provider text and localized qualifiers
            let base: String = switch label.base {
            case .content(let value): value
            case .trackNumber(let number): localized("Track \(number)")
            }
            let details = label.qualifiers.map { qualifier in
                switch qualifier {
                case .forced: localized("Forced")
                case .hearingImpaired: localized("SDH")
                case .commentary: localized("Commentary")
                case .audioDescription: localized("Audio Description")
                case .autoDetected: localized("auto")
                case .format(let value), .version(let value), .title(let value): value
                case .channelCount(let count): localized("\(count) channels")
                }
            }
            return details.isEmpty ? base : "\(base) (\(details.joined(separator: ", ")))"
        }

        var labels = tracks.map { track in
            switch track.kind {
            case .audio:
                TrackLabeling.audioLabel(
                    displayTitle: track.displayTitle, sourceTitle: track.sourceTitle, language: track.language,
                    codec: track.codec, profile: track.profile, channels: track.channels,
                    isAtmos: track.isAtmos, isDTSX: track.isDTSX, isCommentary: track.isCommentary,
                    isVisualImpaired: track.isVisualImpaired, trackID: track.id, locale: locale
                )
            case .subtitle:
                TrackLabeling.subtitleLabel(
                    displayTitle: track.displayTitle, sourceTitle: track.sourceTitle, language: track.language,
                    codec: track.codec, isForced: track.isForced, isImageBased: track.isImageBasedSubtitle,
                    isHearingImpaired: track.isHearingImpaired, isCommentary: track.isCommentary,
                    trackID: track.id, locale: locale
                )
            }
        }
        let subtitles = tracks.first?.kind == .subtitle
        if subtitles {
            let groups = Dictionary(grouping: labels.indices, by: { title(labels[$0]) })
            for indices in groups.values where indices.count > 1 {
                let formats = indices.map {
                    TrackLabeling.subtitleFormatHint(codec: tracks[$0].codec, isImageBased: tracks[$0].isImageBasedSubtitle,
                                                     includesTextFormats: true)
                }
                guard Set(formats).count > 1 else { continue }
                for (index, format) in zip(indices, formats) {
                    if let format, !labels[index].qualifiers.contains(.format(format)) {
                        labels[index].qualifiers.append(.format(format))
                    }
                }
            }
        }
        let titles = labels.map(title)
        let reserved = titles + (subtitles ? [localized(off)] : [])
        let counts = Dictionary(grouping: reserved, by: { $0 }).mapValues(\.count)
        var used = Set(reserved)
        return zip(tracks, titles).map { track, name in
            var unique = name
            if counts[name, default: 0] > 1 {
                let suffix = localized("Track \(track.id)")
                repeat { unique += " (\(suffix))" } while !used.insert(unique).inserted
            }
            return Self(track: track, title: unique)
        }
    }
}

private struct MacCaptions: View {
    let player: MacPlayer
    private var engine: AetherEngine { player.engine }
    let style: SubtitleStyle
    let delay: Double
    let controlsInset: CGFloat
    var editing = false
    var samplePage: SettingsSearchSubtitlePage?
    var paused = false
    @State private var cues: [CoreModels.SubtitleCue] = []
    @State private var secondary: [CoreModels.SubtitleCue] = []
    @State private var dual = false
    @State private var primaryTime: Double = 0
    @State private var secondaryTime: Double = 0
    @State private var videoSize = CGSize.zero

    private func captionTime(_ id: Int?, source: Double, elapsed: Double) -> Double {
        engine.subtitleTracks.contains { $0.id == id && $0.isExternal } ? elapsed : source
    }

    private func updateTimes(source: Double, elapsed: Double) {
        func changed(_ cues: [CoreModels.SubtitleCue], from old: Double, to new: Double) -> Bool {
            let before = CoreModels.SubtitleCue.lookupTime(old, offset: delay)
            let after = CoreModels.SubtitleCue.lookupTime(new, offset: delay)
            return cues.contains { cue in
                (cue.start <= before && before < cue.end) != (cue.start <= after && after < cue.end)
            }
        }
        let first = captionTime(engine.activeSubtitleTrackIndex, source: source, elapsed: elapsed)
        let second = captionTime(engine.activeSecondarySubtitleTrackIndex, source: source, elapsed: elapsed)
        if changed(cues, from: primaryTime, to: first) { primaryTime = first }
        if changed(secondary, from: secondaryTime, to: second) { secondaryTime = second }
    }

    var body: some View {
        ZStack {
            if samplePage != nil || !cues.isEmpty || !secondary.isEmpty {
                let canSample = paused || (engine.activeSubtitleTrackIndex == nil && !dual)
                MacCaptionStack(style: style, size: 28, dual: dual || !secondary.isEmpty,
                                primary: cues.active(at: primaryTime, offset: delay),
                                secondary: secondary.active(at: secondaryTime, offset: delay),
                                videoSize: videoSize, controlsInset: controlsInset,
                                editing: editing, samplePage: canSample ? samplePage : nil)
                    .onReceive(engine.clock.$sourceTime.combineLatest(engine.clock.$currentTime)) { source, elapsed in
                        updateTimes(source: source, elapsed: elapsed)
                    }
            }
        }
        .onReceive(engine.$softwareDisplaySize.combineLatest(engine.$sourceVideoWidth, engine.$sourceVideoHeight)) { size, width, height in
            videoSize = size ?? CGSize(width: Double(width) * engine.sourceVideoPixelAspectRatio, height: Double(height))
        }
        .onReceive(engine.$isSecondarySubtitleActive) { dual = $0 }
        .onReceive(engine.$subtitleCues) {
            cues = player.captionCues($0.map(CoreModels.SubtitleCue.init(decoding:)), trackID: engine.activeSubtitleTrackIndex)
            primaryTime = captionTime(engine.activeSubtitleTrackIndex, source: engine.sourceTime, elapsed: engine.currentTime)
        }
        .onReceive(engine.$secondarySubtitleCues) {
            let id = engine.activeSecondarySubtitleTrackIndex
            secondary = player.captionCues($0.map(CoreModels.SubtitleCue.init(decoding:)), trackID: id)
            secondaryTime = captionTime(id, source: engine.sourceTime, elapsed: engine.currentTime)
        }
        .onChange(of: delay) { updateTimes(source: engine.sourceTime, elapsed: engine.currentTime) }
    }
}

struct PlayerWindow: NSViewRepresentable {
    let player: MacPlayer
    let controlsVisible: Bool
    let close: () -> Void

    func makeNSView(context: Context) -> KeyMonitor {
        KeyMonitor(player: player, close: close)
    }

    func updateNSView(_ nsView: KeyMonitor, context: Context) {
        nsView.updateCursor(controlsVisible: controlsVisible, overVideo: nsView.pointerOverVideo)
    }

    static func dismantleNSView(_ view: KeyMonitor, coordinator: ()) {
        view.restoreCursor()
    }

    final class KeyMonitor: NSView {
        private weak var player: MacPlayer?
        private let close: () -> Void
        private var monitor: Any?
        private let setCursorHidden: (Bool) -> Void
        private var cursorHidden = false
        private var controlsVisible = true

        init(player: MacPlayer, close: @escaping () -> Void,
             setCursorHidden: @escaping (Bool) -> Void = NSCursor.setHiddenUntilMouseMoves) {
            self.player = player
            self.close = close
            self.setCursorHidden = setCursorHidden
            super.init(frame: .zero)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
                                                                  .mouseEnteredAndExited, .mouseMoved, .enabledDuringMouseDrag],
                                           owner: self, userInfo: nil))
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        var pointerOverVideo: Bool {
            guard let window, window.isKeyWindow, window.attachedSheet == nil, NSApp.modalWindow == nil,
                  !isHiddenOrHasHiddenAncestor else { return false }
            let location = NSEvent.mouseLocation
            return visibleRect.contains(convert(window.convertPoint(fromScreen: location), from: nil))
                && NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0) == window.windowNumber
        }

        func updateCursor(controlsVisible: Bool, overVideo: @autoclosure () -> Bool) {
            guard self.controlsVisible != controlsVisible else { return }
            self.controlsVisible = controlsVisible
            guard !controlsVisible, overVideo() else { restoreCursor(); return }
            // AppKit restores the cursor on the first movement, before SwiftUI
            // necessarily redraws.
            setCursorHidden(true)
            cursorHidden = true
        }

        func restoreCursor() {
            guard cursorHidden else { return }
            setCursorHidden(false)
            cursorHidden = false
        }

        @objc private func windowResignedKey(_ notification: Notification) { restoreCursor() }

        override func mouseMoved(with event: NSEvent) {
            restoreCursor()
            player?.reveal()
        }
        override func mouseExited(with event: NSEvent) { restoreCursor() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            restoreCursor()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            player?.window = window
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey(_:)),
                                                   name: NSWindow.didResignKeyNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, window === event.window,
                      window.attachedSheet == nil, NSApp.modalWindow == nil,
                      !(window.firstResponder is NSTextView),
                      event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                      let player else { return event }
                if player.editingSubtitleStyle {
                    guard event.keyCode == 53 else { return event }
                    player.subtitlePresentation = nil
                    return nil
                }
                if event.keyCode == 48 {
                    player.reveal()
                    return event
                }
                guard !event.modifierFlags.contains(.shift) else { return event }
                let choosingTab = (player.panel == .title && player.drawerTabsFocused) || window.firstResponder is NSPopUpButton
                switch event.specialKey {
                case .leftArrow, .rightArrow:
                    if choosingTab || player.isLive || window.firstResponder is NSSlider { return event }
                    if event.specialKey == .leftArrow { player.skipBackward() }
                    else { player.skipForward() }
                default:
                    switch event.charactersIgnoringModifiers?.lowercased() {
                    case "f": if !event.isARepeat { player.toggleFullscreen() }
                    case " ":
                        if choosingTab { return event }
                        if !event.isARepeat { player.toggle() }
                    case "\u{1b}":
                        if !event.isARepeat {
                            if player.dismissPanel() { return nil }
                            if window.styleMask.contains(.fullScreen) { player.toggleFullscreen() }
                            else { close() }
                        }
                    default: return event
                    }
                }
                return nil
            }
        }
    }
}
#endif

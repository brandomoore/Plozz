#if os(macOS)
import AetherEngine
import struct AetherEngine.SubtitleCue
import AppKit
import AVKit
import CoreModels
import CoreNetworking
import EngineTransport
import MediaTransportCore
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
            if !reportedStop, let sessionID = video.playSessionID, let source = provider as? any VideoPlaybackSessionReleasing {
                do { try await source.releaseVideoPlaybackSession(itemID: video.item.id, sessionID: sessionID) }
                catch { PlozzLog.playback.error("Couldn’t release the Mac video session.") }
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
    package let title: String
    private enum Input {
        case url(URL)
        case networkFile(NetworkFileLocator, any MediaTransportNetworkFileResolving)
    }
    private let input: Input
    @ObservationIgnored private var transportReader: TransportIOReader?
    let request: MacPlaybackRequest?
    private let settings: PlaybackSettings
    let subtitles: SubtitleStyleModel?
    private let resolveSubtitle: (@MainActor (AuthenticatedHTTPPlaybackLocator) async throws -> URL)?
    @ObservationIgnored private var subtitleTask: Task<Void, Never>?
    @ObservationIgnored private var scopedFiles: Set<URL> = []
    private var registered: [Int: Int] = [:]
    var importingSubtitle = false
    var subtitleFailed = false
    var subtitleDelay = 0.0 {
        didSet { engine.setSoftwareSubtitleDelay(subtitleDelay) }
    }
    var sidecars: [MediaTrack] {
        guard case .video(let video) = request else { return [] }
        return video.subtitleTracks.filter { $0.isExternal && $0.deliverySource != nil && registered[$0.id] == nil }
    }
    var backward: SkipInterval { settings.skipBackwardInterval }
    var forward: SkipInterval { settings.skipForwardInterval }
    package var isLive: Bool {
        if case .live = request { return true }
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
    private let provider: (any MediaProvider)?
    private let scopedURL: URL?
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var inactivity = PlaybackControlsInactivity()
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    private(set) var pendingPosition: Double?
    @ObservationIgnored private var lastReport: Task<Void, Never>?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var displayActivity: DisplayActivity?
    private(set) var playing = false
    private(set) var segments: [MediaSegment] = []

    private final class DisplayActivity {
        private let token = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Video playback")
        deinit { ProcessInfo.processInfo.endActivity(token) }
    }

    func loadSegments() async {
        guard settings.skipMarkersEnabled, case .video(let video) = request,
              !video.suppressOrdinaryWatchReporting, let provider else { return }
        do {
            let markers = try await provider.mediaSegments(for: video.item.id)
            guard !Task.isCancelled, !stopped else { return }
            segments = markers.normalizedSkipMarkers(duration: video.item.runtime)
        } catch {
            if !Task.isCancelled { PlozzLog.playback.error("Couldn’t load skip markers.") }
        }
    }
    private(set) var controls = true
    package private(set) var failed = false
    private(set) var state = PlaybackState.idle
    var scrubbing = false
    var pointerOverControls = false
    package var volume: Double = 1 {
        didSet { engine.volume = Float(volume) }
    }

    package convenience init(
        url: URL, title: String, request: MacPlaybackRequest? = nil, provider: (any MediaProvider)? = nil,
        settings: PlaybackSettings = .default, subtitles: SubtitleStyleModel? = nil,
        resolveSubtitle: (@MainActor (AuthenticatedHTTPPlaybackLocator) async throws -> URL)? = nil
    ) throws {
        try self.init(input: .url(url), title: title, request: request, provider: provider,
                      settings: settings, subtitles: subtitles, resolveSubtitle: resolveSubtitle)
    }

    package convenience init(
        networkFile: NetworkFileLocator, resolver: any MediaTransportNetworkFileResolving,
        title: String, request: MacPlaybackRequest? = nil, provider: (any MediaProvider)? = nil,
        settings: PlaybackSettings = .default, subtitles: SubtitleStyleModel? = nil
    ) throws {
        try self.init(input: .networkFile(networkFile, resolver), title: title, request: request,
                      provider: provider, settings: settings, subtitles: subtitles, resolveSubtitle: nil)
    }

    private init(
        input: Input, title: String, request: MacPlaybackRequest?, provider: (any MediaProvider)?,
        settings: PlaybackSettings, subtitles: SubtitleStyleModel?,
        resolveSubtitle: (@MainActor (AuthenticatedHTTPPlaybackLocator) async throws -> URL)?
    ) throws {
        engine = try AetherEngine()
        self.settings = settings
        self.subtitles = subtitles
        self.resolveSubtitle = resolveSubtitle
        self.input = input
        self.title = title
        self.request = request
        self.provider = provider
        if case .url(let url) = input, url.isFileURL, url.startAccessingSecurityScopedResource() {
            scopedURL = url
        } else {
            scopedURL = nil
        }
    }

    func chooseSubtitle(_ id: Int?, secondary: Bool = false) {
        subtitleTask?.cancel()
        guard !stopped else { return }
        if secondary {
            if let id { engine.selectSecondarySubtitleTrack(index: id) }
            else { engine.clearSecondarySubtitle() }
        } else if let id { engine.selectSubtitleTrack(index: id) }
        else { engine.clearSubtitle() }
    }

    func chooseSidecar(_ track: MediaTrack, secondary: Bool = false) {
        subtitleTask?.cancel()
        subtitleTask = Task {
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
                let info = engine.addExternalSubtitleTrack(.init(
                    url: file, name: track.displayTitle, language: track.language, isForced: track.isForced,
                    isHearingImpaired: track.isHearingImpaired, formatHint: track.codec == "subrip" ? "srt" : track.codec
                ))
                registered[track.id] = info.id
                subtitleTask = nil
                chooseSubtitle(info.id, secondary: secondary)
            } catch { if !Task.isCancelled { subtitleFailed = true } }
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
    }

    private func load() async {
        do {
            try Task.checkCancellation()
            guard !stopped else { return }
            var options = LoadOptions(isLive: isLive, audioOnly: isMusic)
            options.prepareNativeSubtitles = !isMusic && AVPictureInPictureController.isPictureInPictureSupported()
            options.generatesBackgroundScrubPreviews = false
            switch input {
            case .url(let url):
                try await engine.load(url: url, startPosition: isLive ? nil : request?.startPosition, options: options)
            case .networkFile(let locator, let resolver):
                let resolved = try await resolver.resolve(locator)
                guard !stopped, !Task.isCancelled else {
                    await resolved.waitForFinalShutdown()
                    return
                }
                let (reader, source) = TransportIOReader.playbackSource(for: locator, resolvedSource: resolved)
                transportReader = reader
                let audioIndex: Int32?
                if case .video(let video) = request, !video.isTranscoding {
                    audioIndex = video.preferredAudioTrackID.flatMap { Int32(exactly: $0) }
                } else {
                    audioIndex = nil
                }
                let position = request?.startPosition ?? 0
                try await engine.load(source: source, startPosition: position > 0 ? position : nil,
                                      options: options, audioSourceStreamIndex: audioIndex)
            }
        } catch {
            guard !stopped, !Task.isCancelled else { return }
            failed = true
            stop()
            PlozzLog.playback.error("Mac playback load failed.")
        }
    }

    func update(_ next: PlaybackState) {
        guard !stopped else { return }
        guard state != next else { return }
        state = next
        let wasPlaying = playing
        switch next {
        case .playing:
            pip.refresh()
            playing = true
            if !isMusic && displayActivity == nil { displayActivity = DisplayActivity() }
            if !started {
                started = true
                report(.start)
            } else if !wasPlaying { report(.unpause) }
        case .paused:
            endActivity()
            if started && wasPlaying { report(.pause) }
        case .ended, .idle: endActivity()
        case .error:
            failed = true
            controls = true
            stop()
            return
        default: break
        }
        if next != .seeking { reveal() }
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
        guard let provider, let (itemID, sessionID) = request?.reportingIdentity else { return }
        let progress = PlaybackProgress(itemID: itemID, playSessionID: sessionID,
                                        positionSeconds: state == .ended ? engine.duration : engine.currentTime,
                                        isPaused: state == .paused, durationSeconds: engine.duration)
        let previous = lastReport
        let music = isMusic
        let permitsHistory = !settings.trackerOnlyWatchHistory
        lastReport = Task {
            await previous?.value
            do {
                if music { try await provider.reportPlayback(progress, event: event) }
                else { try await provider.reportVideoPlayback(progress, event: event, permitsSourceHistory: permitsHistory) }
            }
            catch { PlozzLog.playback.error("Couldn’t report Mac playback progress.") }
        }
    }

    @discardableResult
    package func stop() -> Task<Void, Never>? {
        guard !stopped else { return lastReport }
        stopped = true
        pip.detach()
        endActivity()
        let playback = playbackTask
        playback?.cancel()
        playbackTask = nil
        subtitleTask?.cancel()
        hideTask?.cancel()
        seekTask?.cancel()
        pendingPosition = nil
        if started { report(.stop) }
        let reader = transportReader
        transportReader = nil
        reader?.closeAllReaders()
        engine.stop()
        scopedFiles.forEach { $0.stopAccessingSecurityScopedResource() }
        scopedFiles.removeAll()
        if let provider, let request {
            let previous = lastReport
            let reportedStop = started && request.reportingIdentity != nil
            lastReport = Task {
                await previous?.value
                await request.release(on: provider, reportedStop: reportedStop)
            }
        }
        if case .networkFile = input {
            let previous = lastReport
            lastReport = Task {
                // A resolver may finish after cancellation, before a reader exists.
                if let reader { await reader.waitForFinalShutdown() }
                else { await playback?.value }
                await previous?.value
            }
        }
        scopedURL?.stopAccessingSecurityScopedResource()
        return lastReport
    }

    func reveal() {
        if !controls { controls = true }
        guard canHideControls else {
            hideTask?.cancel()
            hideTask = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        inactivity.recordInteraction(at: now)
        guard hideTask == nil else { return }
        hideTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let remaining = self?.inactivity.remainingDelay(
                    startedAt: now, now: ProcessInfo.processInfo.systemUptime, grace: PlaybackControlsDelay.seconds()
                ) else { return }
                if remaining <= 0 {
                    self?.hideTask = nil
                    if self?.canHideControls == true { self?.controls = false }
                    return
                }
                do { try await Task.sleep(for: .seconds(remaining)) }
                catch { return }
            }
        }
    }

    private var canHideControls: Bool {
        !stopped && !isMusic && !scrubbing && !pointerOverControls &&
            (state == .playing || state == .paused) && settings.controlsAutoHide.allowsHiding(paused: state == .paused)
    }

    package func toggle() {
        guard !stopped, state == .playing || state == .paused else { return }
        engine.togglePlayPause()
        reveal()
    }

    package func skip(_ offset: Double) { seek((pendingPosition ?? engine.currentTime) + offset) }
    package func skipBackward() { skip(-backward.seconds) }
    package func skipForward() { skip(forward.seconds) }

    @discardableResult
    func seek(_ time: Double) -> Task<Void, Never>? {
        guard !stopped, !isLive, engine.duration > 0, time.isFinite else { return nil }
        let target = min(max(time, 0), engine.duration)
        pendingPosition = target
        reveal()
        if let seekTask { return seekTask }
        // Repeated keys move the thumb immediately, but only one decoder seek may be in flight.
        let operation = Task(priority: .userInitiated) { [weak self, engine] in
            while !Task.isCancelled, let next = self?.pendingPosition {
                await engine.seek(to: next)
                if self?.pendingPosition == next { self?.pendingPosition = nil }
            }
            self?.seekTask = nil
        }
        seekTask = operation
        return operation
    }

    package func toggleFullscreen() {
        guard let window, window.attachedSheet == nil else { return }
        window.toggleFullScreen(nil)
        reveal()
    }
}

package struct MacPlayerView: View {
    @Bindable var player: MacPlayer
    let close: () -> Void
    let ended: () -> Void
    @Environment(\.appearsActive) private var active
    @State private var inside = false

    package init(player: MacPlayer, close: @escaping () -> Void, ended: (() -> Void)? = nil) {
        self.player = player
        self.close = close
        self.ended = ended ?? close
    }

    package var body: some View {
        Group {
            if player.isMusic {
                MacTransport(player: player)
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
            Color.clear.contentShape(.rect)
                .onTapGesture(count: 2, perform: player.toggleFullscreen)
                .onTapGesture(perform: player.toggle)
                .pointerVisibility(inside && active && !player.controls ? .hidden : .automatic)
            if !player.pip.active {
                MacCaptions(engine: player.engine, style: player.subtitles?.style ?? .default, delay: player.subtitleDelay)
                    .padding(.bottom, player.controls ? 115 : 36)
                    .allowsHitTesting(false)
            }
            if !player.segments.isEmpty {
                MacSkipAction(player: player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 32).padding(.bottom, player.controls ? 150 : 40)
            }
            if player.failed {
                ContentUnavailableView("Couldn’t play this video", systemImage: "exclamationmark.triangle")
            } else {
                MacPlaybackStatus(engine: player.engine)
            }
            if player.controls {
                VStack {
                    HStack {
                        Button("Close Player", systemImage: "xmark", action: close)
                            .labelStyle(.iconOnly)
                        Text(player.title).font(.headline).lineLimit(1)
                        Spacer()
                    }.padding(.top, 32).padding(.horizontal, 24)
                    Spacer()
                    MacTransport(player: player)
                        .onHover { [weak player] over in
                            player?.pointerOverControls = over
                            player?.reveal()
                        }
                        .padding(24)
                }
            }
        }
        .background(PlayerWindow(player: player, close: close))
        .task { await player.loadSegments() }
        .fileImporter(isPresented: $player.importingSubtitle,
                      allowedContentTypes: ["srt", "vtt", "ssa", "ass"].compactMap { UTType(filenameExtension: $0) }) { result in
            switch result {
            case .success(let url): player.importSubtitle(url)
            case .failure: player.subtitleFailed = true
            }
        }
        .alert("Couldn’t open subtitles.", isPresented: $player.subtitleFailed) { Button("OK") {} }
        .alert("Couldn’t start Picture in Picture.", isPresented: $pip.failed) { Button("OK") {} }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        // AppKit may keep the last hover responder until the next pointer event.
        .onContinuousHover { [weak player, inside = $inside] phase in
            switch phase {
            case .active: inside.wrappedValue = true; player?.reveal()
            case .ended: inside.wrappedValue = false
            }
        }
    }
}

private struct MacPlaybackStatus: View {
    let engine: AetherEngine
    @State private var waiting = false

    var body: some View {
        ZStack {
            if waiting { ProgressView() }
        }
        .allowsHitTesting(false)
        .onReceive(engine.$playbackPhase) { phase in
            switch phase {
            case .loading, .seeking, .rebuffering, .stalled: waiting = true
            default: waiting = false
            }
        }
    }
}

private struct MacSkipAction: View {
    let player: MacPlayer
    @State private var marker: MediaSegment?

    var body: some View {
        Group {
            if let marker {
                Button { player.seek(marker.end) } label: { Text(marker.kind.skipActionLabel) }
                    .controlSize(.large)
            } else { Color.clear.frame(width: 0, height: 0) }
        }
        .onReceive(player.engine.clock.$sourceTime) { position in
            let current = player.segments.activeSkippable(at: position)
            if current != marker { marker = current }
        }
    }
}

private struct MacTimeline: View {
    let player: MacPlayer
    @State private var time: Double = 0
    @State private var duration: Double = 0

    var body: some View {
        HStack {
            Text(Duration.seconds(time), format: .time(pattern: .hourMinuteSecond))
            Slider(value: $time, in: 0...max(1, duration)) { [weak player, position = $time] editing in
                guard let player else { return }
                player.scrubbing = editing
                if !editing { player.seek(position.wrappedValue) }
                player.reveal()
            }
            .accessibilityLabel("Playback position").disabled(duration <= 0 || player.isLive)
            if player.isLive { Text("Live") }
            else { Text(Duration.seconds(duration), format: .time(pattern: .hourMinuteSecond)) }
        }.monospacedDigit()
        .onChange(of: player.pendingPosition, initial: true) { _, target in
            guard !player.scrubbing else { return }
            let position = target ?? player.engine.currentTime
            if position.isFinite { time = max(0, position) }
        }
        .onReceive(player.engine.clock.$currentTime) { value in
            guard !player.scrubbing, player.pendingPosition == nil, value.isFinite else { return }
            if value.rounded(.down) != time.rounded(.down) || abs(value - time) >= 0.1 {
                time = max(0, value)
            }
        }
        .onReceive(player.engine.$duration) { duration = $0.isFinite ? max(0, $0) : 0 }
    }
}

private struct MacTransport: View {
    let player: MacPlayer

    var body: some View {
        VStack(spacing: 12) {
            MacTimeline(player: player)
            HStack(spacing: 20) {
                Button("Play/Pause", systemImage: player.playing ? "pause.fill" : "play.fill", action: player.toggle)
                if !player.isLive {
                    Button("Skip Back \(player.backward.title)", systemImage: "gobackward", action: player.skipBackward)
                    Button("Skip Forward \(player.forward.title)", systemImage: "goforward", action: player.skipForward)
                }
                Spacer()
                Image(systemName: player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                // A focused slider's key handler can outlive its presentation.
                Slider(value: Binding(get: { [weak player] in player?.volume ?? 0 },
                                      set: { [weak player] in player?.volume = $0 }))
                    .frame(width: 95).accessibilityLabel("Volume")
                if !player.isMusic {
                    MacTracks(player: player)
                    if player.pip.active || player.pip.possible {
                        Button(player.pip.active ? "Stop Picture in Picture" : "Picture in Picture",
                               systemImage: player.pip.active ? "pip.exit" : "pip.enter", action: player.pip.toggle)
                            .disabled(player.pip.transitioning)
                    }
                    Button("Toggle Full Screen", systemImage: "arrow.up.left.and.arrow.down.right", action: player.toggleFullscreen)
                }
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).font(.title2)
        }
        .padding(player.isMusic ? 8 : 20).background(.regularMaterial, in: .rect(cornerRadius: 22))
    }
}

private struct MacTracks: View {
    @Bindable var player: MacPlayer
    private var engine: AetherEngine { player.engine }
    @State private var chapters: [ChapterInfo] = []
    @State private var discChapters: [ChapterInfo] = []
    @State private var titles: [TitleInfo] = []
    @State private var audio: [TrackInfo] = []
    @State private var subtitles: [TrackInfo] = []

    var body: some View {
        Menu("Playback Options", systemImage: "ellipsis.circle") {
            Picker("Playback Speed", selection: $player.speed) {
                ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 1.75, 2].filter { $0 <= engine.maxSupportedRate }, id: \.self) { rate in
                    Text(verbatim: rate.formatted() + "×").tag(rate)
                }
            }
            .disabled(player.isLive)
            if !chapters.isEmpty || !discChapters.isEmpty || !player.serverChapters.isEmpty {
                Menu("Chapters") {
                    if chapters.isEmpty && discChapters.isEmpty {
                        ForEach(player.serverChapters) { chapter in
                            Button(chapter.title ?? Duration.seconds(chapter.start).formatted(.time(pattern: .hourMinuteSecond))) {
                                player.seek(chapter.start)
                            }
                        }
                    }
                    ForEach(chapters) { chapter in
                        Button(chapter.name) { player.seek(chapter.startSeconds) }
                    }
                    ForEach(discChapters) { chapter in
                        Button(chapter.name) { engine.selectChapter(id: chapter.id) }
                    }
                }
            }
            if titles.count > 1 {
                Menu("Titles") {
                    ForEach(titles) { title in Button(title.name) { engine.selectTitle(id: title.id) } }
                }
            }
            Section("Audio") {
                ForEach(audio) { track in Button(track.name) { engine.selectAudioTrack(index: track.id) } }
            }
            Section("Subtitles") {
                Button("Off") { player.chooseSubtitle(nil) }
                ForEach(subtitles) { track in Button(track.name) { player.chooseSubtitle(track.id) } }
                ForEach(player.sidecars) { track in Button(track.displayTitle) { player.chooseSidecar(track) } }
                Button("Open Subtitle File…") { player.importingSubtitle = true }
                Menu("Subtitle Timing") {
                    Button("Earlier") { player.subtitleDelay = max(-60, player.subtitleDelay - 0.25) }
                    Button("Later") { player.subtitleDelay = min(60, player.subtitleDelay + 0.25) }
                    Button("Reset (\(player.subtitleDelay.formatted()) s)") { player.subtitleDelay = 0 }
                }
            }
            if subtitles.count + player.sidecars.count > 1 {
                Menu("Secondary Subtitles") {
                    Button("Off") { player.chooseSubtitle(nil, secondary: true) }
                    ForEach(subtitles) { track in Button(track.name) { player.chooseSubtitle(track.id, secondary: true) } }
                    ForEach(player.sidecars) { track in Button(track.displayTitle) { player.chooseSidecar(track, secondary: true) } }
                }
            }
        }
        .menuStyle(.borderlessButton).fixedSize()
        .onReceive(engine.$mediaChapters) { chapters = $0 }
        .onReceive(engine.$discChapters) { discChapters = $0 }
        .onReceive(engine.$discTitles) { titles = $0 }
        .onReceive(engine.$audioTracks) { audio = $0 }
        .onReceive(engine.$subtitleTracks) { subtitles = $0 }
    }
}

extension SubtitleStyle {
    package func macCaptionFont(size: CGFloat) -> Font {
        let points = size * fontScale
        for name in fontFamily.postScriptNameCandidates(weight: fontWeight) {
            if let font = NSFont(name: name, size: points) { return Font(font) }
        }
        let weight: Font.Weight = switch fontWeight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
        return .system(size: points, weight: weight, design: fontFamily.usesRoundedDesign ? .rounded : .default)
    }
}

private struct MacCaptions: View {
    let engine: AetherEngine
    let style: SubtitleStyle
    let delay: Double
    @State private var cues: [SubtitleCue] = []
    @State private var secondary: [SubtitleCue] = []
    @State private var time: Double = 0

    var body: some View {
        VStack {
            lines(secondary)
            Spacer()
            lines(cues)
        }
        .padding(.top, 48)
        .font(style.macCaptionFont(size: 28)).multilineTextAlignment(.center).shadow(radius: 3)
        .foregroundStyle(Color(red: style.textColor.red, green: style.textColor.green, blue: style.textColor.blue,
                               opacity: style.textColor.alpha * style.opacity))
        .onReceive(engine.$subtitleCues) { cues = $0; time = engine.clock.sourceTime }
        .onReceive(engine.$secondarySubtitleCues) { secondary = $0; time = engine.clock.sourceTime }
        .onReceive(engine.clock.$sourceTime) { now in
            let changed: (SubtitleCue) -> Bool = { cue in
                let wasVisible = cue.startTime <= time - delay && time - delay < cue.endTime
                let visible = cue.startTime <= now - delay && now - delay < cue.endTime
                return wasVisible != visible
            }
            if cues.contains(where: changed) || secondary.contains(where: changed) { time = now }
        }
        .onChange(of: delay) { time = engine.clock.sourceTime }
    }

    private func lines(_ track: [SubtitleCue]) -> some View {
        ForEach(track.filter { $0.startTime <= time - delay && time - delay < $0.endTime }) { cue in
            switch cue.body {
            case .text(let text): caption(text)
            case .richText(let runs): caption(runs.map(\.text).joined())
            case .image(let image): Image(decorative: image.cgImage, scale: 1).resizable().scaledToFit()
            }
        }

    }

    private func caption(_ text: String) -> some View {
        let background = style.background
        let color = background.color
        return Text(text)
            .padding(.horizontal, background.isEnabled ? background.horizontalPadding : 0)
            .padding(.vertical, background.isEnabled ? background.verticalPadding : 0)
            .background(Color(red: color.red, green: color.green, blue: color.blue, opacity: background.isEnabled ? color.alpha : 0),
                        in: .rect(cornerRadius: background.cornerRadius))
    }
}

struct PlayerWindow: NSViewRepresentable {
    let player: MacPlayer
    let close: () -> Void

    func makeNSView(context: Context) -> KeyMonitor {
        KeyMonitor(player: player, close: close)
    }

    func updateNSView(_ nsView: KeyMonitor, context: Context) {}

    final class KeyMonitor: NSView {
        private weak var player: MacPlayer?
        private let close: () -> Void
        private var monitor: Any?

        init(player: MacPlayer, close: @escaping () -> Void) {
            self.player = player
            self.close = close
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            player?.window = window
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window, window === event.window,
                      window.attachedSheet == nil, NSApp.modalWindow == nil,
                      !(window.firstResponder is NSTextView),
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                      let player else { return event }
                switch event.specialKey {
                case .leftArrow: player.skipBackward()
                case .rightArrow: player.skipForward()
                default:
                    switch event.charactersIgnoringModifiers?.lowercased() {
                    case "f": if !event.isARepeat { player.toggleFullscreen() }
                    case " ": if !event.isARepeat { player.toggle() }
                    case "\u{1b}":
                        if !event.isARepeat {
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

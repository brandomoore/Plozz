#if os(macOS)
import AetherEngine
import struct AetherEngine.SubtitleCue
import AppKit
import CoreModels
import CoreNetworking
import SwiftUI

package enum MacPlaybackRequest {
    case video(PlaybackRequest)
    case audio(AudioPlaybackRequest)

    package var playbackSource: PlaybackSource? {
        switch self {
        case .video(let video): video.playbackSource
        case .audio(let audio): audio.playbackSource
        }
    }

    package var streamURL: URL? {
        switch self {
        case .video(let video): video.streamURL
        case .audio(let audio): audio.streamURL
        }
    }

    var startPosition: Double {
        switch self {
        case .video(let video): video.startPosition
        case .audio(let audio): audio.startPosition
        }
    }

    var reportingIdentity: (String, String?)? {
        switch self {
        case .video(let video): video.suppressOrdinaryWatchReporting ? nil : (video.item.id, video.playSessionID)
        case .audio(let audio): (audio.track.id, audio.playSessionID)
        }
    }
}

@MainActor @Observable
package final class MacPlayer {
    let engine: AetherEngine
    let title: String
    private let url: URL
    private let request: MacPlaybackRequest?
    var isMusic: Bool {
        if case .audio = request { return true }
        return false
    }
    private let provider: (any MediaProvider)?
    private let scoped: Bool
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    @ObservationIgnored private var lastReport: Task<Void, Never>?
    private var stopped = false
    private var started = false
    private(set) var controls = true
    private(set) var failed = false
    private(set) var state = PlaybackState.idle
    var scrubbing = false
    var pointerOverControls = false
    var volume: Double = 1 {
        didSet { engine.volume = Float(volume) }
    }

    package init(url: URL, title: String, request: MacPlaybackRequest? = nil, provider: (any MediaProvider)? = nil) throws {
        engine = try AetherEngine()
        self.url = url
        self.title = title
        self.request = request
        self.provider = provider
        scoped = url.isFileURL && url.startAccessingSecurityScopedResource()
    }

    func load() async {
        do {
            try Task.checkCancellation()
            guard !stopped else { return }
            try await engine.load(url: url, startPosition: request?.startPosition, options: .init(audioOnly: isMusic))
            try Task.checkCancellation()
            guard !stopped, provider != nil else { return }
            while !Task.isCancelled && !stopped {
                try await Task.sleep(for: .seconds(10))
                if state == .playing && started && !stopped { report(.progress) }
            }
        } catch {
            guard !stopped, !Task.isCancelled else { return }
            failed = true
            PlozzLog.playback.error("Mac playback load failed.")
        }
    }

    func update(_ next: PlaybackState) {
        guard !stopped else { return }
        let old = state
        state = next
        switch next {
        case .playing:
            if !started {
                started = true
                report(.start)
            } else if old == .paused { report(.unpause) }
        case .paused where started: report(.pause)
        case .error: failed = true
        default: break
        }
        reveal()
    }

    private func report(_ event: PlaybackEvent) {
        guard let provider, let (itemID, sessionID) = request?.reportingIdentity else { return }
        let progress = PlaybackProgress(itemID: itemID, playSessionID: sessionID,
                                        positionSeconds: state == .ended ? engine.duration : engine.currentTime,
                                        isPaused: state == .paused, durationSeconds: engine.duration)
        let previous = lastReport
        lastReport = Task {
            await previous?.value
            do { try await provider.reportPlayback(progress, event: event) }
            catch { PlozzLog.playback.error("Couldn’t report Mac playback progress.") }
        }
    }

    @discardableResult
    package func stop() -> Task<Void, Never>? {
        guard !stopped else { return lastReport }
        stopped = true
        hideTask?.cancel()
        seekTask?.cancel()
        if started { report(.stop) }
        engine.stop()
        if scoped { url.stopAccessingSecurityScopedResource() }
        return lastReport
    }

    func reveal() {
        hideTask?.cancel()
        controls = true
        guard !stopped, !isMusic, state == .playing, !scrubbing, !pointerOverControls else { return }
        hideTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(PlaybackControlsDelay.seconds())) }
            catch { return }
            guard !Task.isCancelled, let self, !stopped else { return }
            controls = false
        }
    }

    package func toggle() {
        guard !stopped, state == .playing || state == .paused else { return }
        engine.togglePlayPause()
        reveal()
    }

    package func skip(_ offset: Double) { seek(engine.currentTime + offset) }

    func seek(_ time: Double) {
        guard !stopped, engine.duration > 0, time.isFinite else { return }
        seekTask?.cancel()
        seekTask = Task { [engine] in
            guard !Task.isCancelled else { return }
            await engine.seek(to: min(max(time, 0), engine.duration))
        }
        reveal()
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
    @Environment(\.appearsActive) private var active
    @State private var inside = false

    package init(player: MacPlayer, close: @escaping () -> Void) {
        self.player = player
        self.close = close
    }

    package var body: some View {
        ZStack {
            Color.black
            AetherPlayerSurface(engine: player.engine)
                .allowsHitTesting(false)
            if player.isMusic {
                Label(player.title, systemImage: "music.note")
                    .font(.largeTitle.bold()).padding(48)
            }
            Color.clear.contentShape(.rect)
                .onTapGesture(count: 2, perform: player.toggleFullscreen)
                .onTapGesture(perform: player.toggle)
                .pointerVisibility(inside && active && !player.controls ? .hidden : .automatic)
            MacCaptions(engine: player.engine)
                .padding(.bottom, player.controls ? 115 : 36)
                .allowsHitTesting(false)
            if player.failed {
                ContentUnavailableView("Couldn’t play this video", systemImage: "exclamationmark.triangle")
            } else if player.state == .loading || player.state == .seeking {
                ProgressView()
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
                        .onHover { over in
                            player.pointerOverControls = over
                            player.reveal()
                        }
                        .padding(24)
                }
            }
        }
        .background(PlayerWindow(player: player, close: close))
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .onContinuousHover { phase in
            switch phase {
            case .active: inside = true; player.reveal()
            case .ended: inside = false
            }
        }
        .onReceive(player.engine.$state) { state in
            player.update(state)
            if state == .ended { close() }
        }
        .task { await player.load() }
    }
}

private struct MacTransport: View {
    @Bindable var player: MacPlayer
    @State private var time: Double = 0
    @State private var duration: Double = 0

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(Duration.seconds(time), format: .time(pattern: .hourMinuteSecond))
                Slider(value: $time, in: 0...max(1, duration)) { editing in
                    player.scrubbing = editing
                    if !editing { player.seek(time) }
                    player.reveal()
                }
                .accessibilityLabel("Playback position").disabled(duration <= 0)
                Text(Duration.seconds(duration), format: .time(pattern: .hourMinuteSecond))
            }.monospacedDigit()
            HStack(spacing: 20) {
                Button("Play/Pause", systemImage: player.state == .playing ? "pause.fill" : "play.fill", action: player.toggle)
                Button("Skip Back 10 Seconds", systemImage: "gobackward.10") { player.skip(-10) }
                Button("Skip Forward 10 Seconds", systemImage: "goforward.10") { player.skip(10) }
                Spacer()
                Image(systemName: player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                Slider(value: $player.volume).frame(width: 95).accessibilityLabel("Volume")
                if !player.isMusic { MacTracks(engine: player.engine) }
                Button("Toggle Full Screen", systemImage: "arrow.up.left.and.arrow.down.right", action: player.toggleFullscreen)
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).font(.title2)
        }
        .padding(20).background(.regularMaterial, in: .rect(cornerRadius: 22))
        .onReceive(player.engine.clock.$currentTime) { value in
            if !player.scrubbing && value.isFinite { time = max(0, value) }
        }
        .onReceive(player.engine.$duration) { duration = $0.isFinite ? max(0, $0) : 0 }
    }
}

private struct MacTracks: View {
    let engine: AetherEngine
    @State private var audio: [TrackInfo] = []
    @State private var subtitles: [TrackInfo] = []

    var body: some View {
        Menu("Audio and Subtitles", systemImage: "captions.bubble") {
            Section("Audio") {
                ForEach(audio) { track in Button(track.name) { engine.selectAudioTrack(index: track.id) } }
            }
            Section("Subtitles") {
                Button("Off") { engine.clearSubtitle() }
                ForEach(subtitles) { track in Button(track.name) { engine.selectSubtitleTrack(index: track.id) } }
            }
        }
        .menuStyle(.borderlessButton).fixedSize()
        .onReceive(engine.$audioTracks) { audio = $0 }
        .onReceive(engine.$subtitleTracks) { subtitles = $0 }
    }
}

private struct MacCaptions: View {
    let engine: AetherEngine
    @State private var cues: [SubtitleCue] = []

    var body: some View {
        VStack {
            Spacer()
            ForEach(cues) { cue in
                switch cue.body {
                case .text(let text): Text(text)
                case .richText(let runs): Text(runs.map(\.text).joined())
                case .image(let image): Image(decorative: image.cgImage, scale: 1).resizable().scaledToFit()
                }
            }
        }
        .font(.title.bold()).multilineTextAlignment(.center).shadow(radius: 3)
        .onReceive(engine.$subtitleCues) { cues = $0 }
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
                case .leftArrow: player.skip(-10)
                case .rightArrow: player.skip(10)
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

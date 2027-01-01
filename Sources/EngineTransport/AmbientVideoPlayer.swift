import AetherEngine
import AVFoundation
import Combine
import CoreModels
import MediaTransportCore
import SharedRendering
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

extension AetherEngine {
    package var isDrivingSoftwarePlayback: Bool {
        guard videoRoute == .software else { return false }
        switch playbackPhase {
        case .playing, .seeking, .rebuffering, .loading, .stalled: return true
        case .idle, .paused, .ended, .error: return false
        }
    }
}

extension HeroTrailerSource {
    public init(ownerItemID: String, trailerItemID: String, url: URL, duration: TimeInterval) {
        self.init(ownerItemID: ownerItemID, trailerItemID: trailerItemID, url: url, duration: duration, session: nil)
    }

    package init(ownerItemID: String, trailerItemID: String, url: URL, duration: TimeInterval, session: HeroTrailerSession?) {
        self.init(ownerItemID: ownerItemID, trailerItemID: trailerItemID, duration: duration, session: session) {
            AmbientVideoPlayer(source: .url(url))
        }
    }
}

@MainActor
final class AmbientVideoPlayer: HeroTrailerPlayback {
    enum Source: Sendable {
        case url(URL)
        case share(NetworkFileLocator, any MediaTransportNetworkFileResolving)
    }

    private let source: Source
    private let engine: AetherEngine
    private let view = AetherPlayerView(frame: .zero)
    private var reader: TransportIOReader?
    private var observation: AnyCancellable?
    private var replay: Task<Void, Never>?
    private var playAfterReplay = false
    private var stopped = false
    var onChange: (@MainActor () -> Void)?
    var onFailure: (@MainActor () -> Void)?

    init(source: Source) {
        self.source = source
        engine = AetherEngine()
        engine.backgroundPlaybackEnabled = false
        engine.rendererAudioSessionActivationEnabled = false
        engine.videoGravity = .resizeAspectFill
        #if canImport(UIKit)
        view.isUserInteractionEnabled = false
        #endif
        engine.bind(view: view)
        observation = engine.$state.combineLatest(engine.$hasFirstFrameReadyForDisplay, engine.$duration, engine.$currentAVPlayerItem)
            .combineLatest(engine.$softwarePiPSource)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, !stopped else { return }
                if case .error = engine.state { onFailure?(); return }
                updateDisplaySleep()
                onChange?()
            }
    }

    #if canImport(UIKit)
    var surface: UIView { view }
    func softwareFrame() -> CVPixelBuffer? { engine.latestSoftwareVideoFrame() }
    func captureFrame() async -> CGImage? { await engine.captureDisplayedFrame()?.image }
    #else
    var surface: NSView { view }
    #endif

    var nativePlayer: AVPlayer? { engine.currentAVPlayer }
    var currentTime: TimeInterval { replay == nil && engine.currentTime.isFinite ? max(0, engine.currentTime) : 0 }
    var duration: TimeInterval { engine.duration }
    var bufferedPosition: TimeInterval { engine.bufferedPosition }
    var videoAspectRatio: Double? {
        if let size = engine.softwareDisplaySize ?? nativePlayer?.currentItem?.presentationSize,
           size.width > 0, size.height > 0 { return size.width / size.height }
        return nil
    }
    var maximumSpeed: Double { Double(engine.maxSupportedRate) }
    var volume: Float {
        get { engine.volume }
        set { engine.volume = newValue }
    }
    var isFullScreen = false {
        didSet {
            engine.videoGravity = isFullScreen ? .resizeAspect : .resizeAspectFill
            updateDisplaySleep()
        }
    }
    private func updateDisplaySleep() {
        nativePlayer?.preventsDisplaySleepDuringVideoPlayback = isFullScreen
        engine.softwarePiPSource?.layer.preventsDisplaySleepDuringVideoPlayback = isFullScreen
    }
    var isPaused: Bool { engine.state == .paused || ended || stopped || !engine.isSessionReady }
    var isDrivingPostSeekPlayback: Bool { engine.isDrivingSoftwarePlayback }
    var hasFrame: Bool { engine.hasFirstFrameReadyForDisplay }
    var ended: Bool { replay == nil && engine.state == .ended }

    func prepare() async throws {
        try await load(at: 0)
    }

    private func load(at position: TimeInterval) async throws {
        guard !stopped else { throw CancellationError() }
        var options = LoadOptions()
        options.autoplay = false
        options.suppressDisplayCriteria = true
        options.matchContentEnabled = false
        let media: MediaSource
        switch source {
        case .url(let url):
            media = .url(url)
        case .share(let file, let resolver):
            if let reader {
                reader.closeAllReaders()
                await reader.waitForFinalShutdown()
                try Task.checkCancellation()
            }
            let resolved = try await resolver.resolve(file)
            guard !Task.isCancelled, !stopped else {
                await resolved.waitForFinalShutdown()
                throw CancellationError()
            }
            let transport = TransportIOReader.playbackSource(for: file, resolvedSource: resolved)
            reader = transport.reader
            media = transport.source
        }
        try await engine.load(source: media, startPosition: position > 0 ? position : nil, options: options)
        let ready = engine.$isSessionReady.combineLatest(engine.$state)
            .first { ready, state in
                switch state {
                case .error, .ended, .idle: true
                default: ready
                }
            }
            .timeout(.seconds(8), scheduler: DispatchQueue.main)
        var events = ready.values.makeAsyncIterator()
        let result = await events.next()
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        guard result?.0 == true, engine.state == .paused, engine.videoRoute != .audio else {
            throw AppError.invalidResponse
        }
        updateDisplaySleep()
    }

    func play() {
        guard !stopped else { return }
        if replay != nil { playAfterReplay = true } else { engine.play() }
    }
    func pause() {
        playAfterReplay = false
        engine.pause()
    }
    func setSpeed(_ speed: Double) { engine.setRate(Float(speed)) }

    func seek(to seconds: TimeInterval) async {
        guard !stopped, !Task.isCancelled else { return }
        if ended {
            // Back cancels the borrowed controls' seek, not the shared session's reload.
            playAfterReplay = false
            let task = Task {
                do {
                    try await load(at: seconds)
                    replay = nil
                    if playAfterReplay { play() }
                } catch {
                    replay = nil
                    if !stopped { onFailure?() }
                }
            }
            replay = task
            await task.value
        } else {
            await engine.seek(to: seconds, exact: true)
        }
    }

    func stop() {
        stopped = true
        replay?.cancel()
        replay = nil
        observation = nil
        isFullScreen = false
        reader?.closeAllReaders()
        engine.stop(resetDisplayCriteria: false)
        if let reader {
            self.reader = nil
            Task { await reader.waitForFinalShutdown() }
        }
    }
}

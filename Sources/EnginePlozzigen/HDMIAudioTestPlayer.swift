#if os(tvOS)
import AVFoundation
import CoreModels
@preconcurrency import AetherEngine

extension HDMIAudioFormat {
    var bitstreamCodec: BitstreamCodec {
        switch self {
        case .ac3: .ac3
        case .eac3: .eac3
        case .dts: .dts
        case .dtsHD: .dtsHD
        case .trueHD: .trueHD
        }
    }
}

extension LoadOptions {
    nonisolated mutating func configureHDMI(_ selection: HDMIAudioPassthrough) {
        audioBitstreamPassthroughCodecs = Set(selection.formats.map(\.bitstreamCodec))
        audioBitstreamDTSHDHighBitRate = selection.usesEightChannelDTSHD
        audioBitstreamMediaClock = selection.usesEightChannelDTSHD || selection.formats.contains(.trueHD)
        audioBitstreamDecodesDTSX = selection.formats.contains(.dtsHD)
        audioBitstreamIgnoresDialnorm = selection.ignoresDialnorm
    }
}

extension HDMIAudioSample {
    func acceptsCarrier(_ channels: Int?) -> Bool {
        switch self {
        case .dtsHDHighBitRate, .encoded(.trueHD): channels == 8
        case .encoded: channels == 2
        case .height: channels == 2 || channels == 8
        case .lpcm: false
        }
    }
}

@MainActor
public final class HDMIAudioTestPlayer: HDMIAudioTestPlaying {
    private var engine: AetherEngine?
    private var reference: AVAudioPlayer?

    public init() {}

    private var hdmiOnly: Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return !outputs.isEmpty && outputs.allSatisfy { $0.portType == .HDMI }
    }

    public func play(_ sample: HDMIAudioSample, progress: @escaping @MainActor (TimeInterval) -> Void) async throws {
        guard let url = sample.url(in: .main) else { throw HDMIAudioTestError.noSample }
        try Task.checkCancellation()
        guard hdmiOnly else { throw HDMIAudioTestError.noHDMI }
        guard let format = sample.passthroughFormat else {
            try await playReference(url, progress: progress)
            return
        }
        let player = try AetherEngine()
        engine = player
        defer { if engine === player { stop() } }
        player.deactivatesAudioSessionOnStop = true
        // A successful load may have silently fallen back to decoding. Never audition that path.
        player.volume = 0
        var options = LoadOptions(autoplay: false)
        options.audioOnly = true
        options.objectAudioRendering = .off
        options.suppressDisplayCriteria = true
        options.matchContentEnabled = false
        var selection = HDMIAudioPassthrough(formats: [format])
        selection.setEightChannelDTSHD(sample == .dtsHDHighBitRate ||
            (sample == .height && HDMIAudioPassthrough.load().usesEightChannelDTSHD))
        options.configureHDMI(selection)
        try await player.load(url: url, options: options)
        try Task.checkCancellation()
        guard engine === player, hdmiOnly, sample.acceptsCarrier(player.hdmiPassthroughCarrierChannels) else {
            throw HDMIAudioTestError.unavailable
        }
        player.volume = 1
        player.play()
        var lastTime = 0.0
        let limit = ContinuousClock.now + .seconds(sample.duration + 10)
        while ContinuousClock.now < limit {
            try Task.checkCancellation()
            guard engine === player, hdmiOnly else { throw HDMIAudioTestError.interrupted }
            if player.playbackPhase == .ended, lastTime >= sample.duration - 1 { return }
            guard sample.acceptsCarrier(player.hdmiPassthroughCarrierChannels) else { throw HDMIAudioTestError.interrupted }
            switch player.playbackPhase {
            case .error, .ended, .stalled: throw HDMIAudioTestError.interrupted
            case .playing:
                let time = player.currentTime
                if time.isFinite, time > lastTime {
                    lastTime = time
                    progress(time)
                }
            default: break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw HDMIAudioTestError.interrupted
    }

    private func playReference(_ url: URL, progress: @MainActor (TimeInterval) -> Void) async throws {
        let player = try AVAudioPlayer(contentsOf: url)
        guard player.numberOfChannels == HDMIAudioSample.lpcm.layout.speakers.count else { throw HDMIAudioTestError.noSample }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setSupportsMultichannelContent(true)
        try session.setActive(true)
        reference = player
        defer { if reference === player { stop() } }
        try Task.checkCancellation()
        guard hdmiOnly, player.play() else { throw HDMIAudioTestError.unavailable }
        while player.isPlaying {
            try Task.checkCancellation()
            guard hdmiOnly else { throw HDMIAudioTestError.interrupted }
            progress(player.currentTime)
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    public func stop() {
        reference?.stop()
        reference = nil
        engine?.volume = 0
        engine?.stop()
        engine = nil
    }
}
#endif

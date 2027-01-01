import Foundation

public struct EngineProbedSourceFacts: Equatable, Sendable {
    /// Single-layer engines can detect Dolby Vision without reliably distinguishing profile 5
    /// from 8.1.
    public var range: SourceDynamicRange?
    public var videoWidth: Int?
    public var videoHeight: Int?
    public var videoDecoder: String?
    public var audioCodec: String?
    public var audioChannels: Int?
    public var audioIsAtmos: Bool
    public var audioDecoder: String?
    public var activeAudioTrack: MediaSourceMetadata.AudioStream?
    public var videoFrameRate: Double?

    public init(
        range: SourceDynamicRange? = nil,
        videoWidth: Int? = nil,
        videoHeight: Int? = nil,
        videoDecoder: String? = nil,
        audioCodec: String? = nil,
        audioChannels: Int? = nil,
        audioIsAtmos: Bool = false,
        audioDecoder: String? = nil,
        activeAudioTrack: MediaSourceMetadata.AudioStream? = nil,
        videoFrameRate: Double? = nil
    ) {
        self.range = range
        self.videoWidth = videoWidth
        self.videoHeight = videoHeight
        self.videoDecoder = videoDecoder
        self.audioCodec = audioCodec
        self.audioChannels = audioChannels
        self.audioIsAtmos = audioIsAtmos
        self.audioDecoder = audioDecoder
        self.activeAudioTrack = activeAudioTrack
        self.videoFrameRate = videoFrameRate
    }
}

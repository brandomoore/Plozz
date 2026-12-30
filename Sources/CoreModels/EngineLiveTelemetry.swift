import Foundation

public struct EngineLiveTelemetry: Equatable, Sendable {
    public var droppedFrameCount: Int?
    public var observedFps: Double?
    /// Report stream bitrate in bits per second, not Mbps or network throughput.
    public var observedBitrate: Double?
    public var bufferedSecondsAhead: Double?
    public var audioPipelineDescription: String?
    public var audioDelivery: EngineAudioDelivery?
    public var hdmiPassthroughActive: Bool?
    public var sessionCache: EngineSessionCache?
    public var statistics: EnginePlaybackStatistics?

    public init(droppedFrameCount: Int? = nil, observedFps: Double? = nil, observedBitrate: Double? = nil,
                bufferedSecondsAhead: Double? = nil, audioPipelineDescription: String? = nil,
                sessionCache: EngineSessionCache? = nil, statistics: EnginePlaybackStatistics? = nil,
                audioDelivery: EngineAudioDelivery? = nil, hdmiPassthroughActive: Bool? = nil) {
        self.droppedFrameCount = droppedFrameCount
        self.observedFps = observedFps
        self.observedBitrate = observedBitrate
        self.bufferedSecondsAhead = bufferedSecondsAhead
        self.audioPipelineDescription = audioPipelineDescription
        self.audioDelivery = audioDelivery
        self.hdmiPassthroughActive = hdmiPassthroughActive
        self.sessionCache = sessionCache
        self.statistics = statistics
    }
}

public enum EngineAudioDelivery: Equatable, Sendable, CaseIterable {
    case noAudioInSource, streamCopy, bridged, decoded, droppedNoPipeline, playerManaged
}

public struct EnginePlaybackStatistics: Equatable, Sendable {
    public enum Delivery: Equatable, Sendable {
        case source, local
    }

    public var decoder: String?
    public var recentBitrate: Double?
    public var averageBitrate: Double?
    public var audioBridgeBitrate: Double?
    public var delivery: Delivery
    public var deliveryBitrate: Double?
    public var deliveredBytes: Int64?
    public var muxAVGapMilliseconds: Double?
    public var cachedBytes: Int64?
    public var sourceBytes: Int64?
    public var producerRestarts: Int?
    public var muxedBytes: Int64?
    public var servedBytes: Int64?
    public var serverRequests: Int?
    public var audioBridgeBytes: Int64?
    public var residentMemoryBytes: Int64?

    public init(
        decoder: String? = nil, recentBitrate: Double? = nil, averageBitrate: Double? = nil,
        audioBridgeBitrate: Double? = nil, delivery: Delivery = .source,
        deliveryBitrate: Double? = nil, deliveredBytes: Int64? = nil,
        muxAVGapMilliseconds: Double? = nil, cachedBytes: Int64? = nil, sourceBytes: Int64? = nil,
        producerRestarts: Int? = nil, muxedBytes: Int64? = nil, servedBytes: Int64? = nil,
        serverRequests: Int? = nil, audioBridgeBytes: Int64? = nil, residentMemoryBytes: Int64? = nil
    ) {
        self.decoder = decoder
        self.recentBitrate = recentBitrate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.averageBitrate = averageBitrate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.audioBridgeBitrate = audioBridgeBitrate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.delivery = delivery
        self.deliveryBitrate = deliveryBitrate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.deliveredBytes = deliveredBytes.flatMap { $0 >= 0 ? $0 : nil }
        self.muxAVGapMilliseconds = muxAVGapMilliseconds.flatMap { $0.isFinite ? $0 : nil }
        self.cachedBytes = cachedBytes.flatMap { $0 >= 0 ? $0 : nil }
        self.sourceBytes = sourceBytes.flatMap { $0 >= 0 ? $0 : nil }
        self.producerRestarts = producerRestarts.flatMap { $0 >= 0 ? $0 : nil }
        self.muxedBytes = muxedBytes.flatMap { $0 >= 0 ? $0 : nil }
        self.servedBytes = servedBytes.flatMap { $0 >= 0 ? $0 : nil }
        self.serverRequests = serverRequests.flatMap { $0 >= 0 ? $0 : nil }
        self.audioBridgeBytes = audioBridgeBytes.flatMap { $0 >= 0 ? $0 : nil }
        self.residentMemoryBytes = residentMemoryBytes.flatMap { $0 >= 0 ? $0 : nil }
    }
}

public struct EngineSessionCache: Equatable, Sendable {
    public enum Storage: Equatable, Sendable {
        case memory, disk
    }
    public let residentBytes: Int64
    public let effectiveBudgetBytes: Int64
    public let storage: Storage
    public let targetSeconds: Double?
    public let byteLimitReached: Bool

    public init(residentBytes: Int64, effectiveBudgetBytes: Int64,
                storage: Storage = .disk, targetSeconds: Double? = nil, byteLimitReached: Bool = false) {
        self.residentBytes = residentBytes
        self.effectiveBudgetBytes = effectiveBudgetBytes
        self.storage = storage
        self.targetSeconds = targetSeconds
        self.byteLimitReached = byteLimitReached
    }
}

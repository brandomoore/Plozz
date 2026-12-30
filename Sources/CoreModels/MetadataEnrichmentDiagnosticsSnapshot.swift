import Foundation

public struct MetadataEnrichmentDiagnosticsSnapshot: Sendable, Equatable {
    public var capturedAt: Date

    public var metadataCountPerSource: [MetadataSource: Int]

    public var artworkCacheBytes: Int?

    public var metadataCacheBytes: Int?

    public var resultCacheEntryCount: Int?

    public var providerBreakers: [ProviderBreakerState]

    public var work: WorkStatus

    public init(
        capturedAt: Date = Date(),
        metadataCountPerSource: [MetadataSource: Int] = [:],
        artworkCacheBytes: Int? = nil,
        metadataCacheBytes: Int? = nil,
        resultCacheEntryCount: Int? = nil,
        providerBreakers: [ProviderBreakerState] = [],
        work: WorkStatus = WorkStatus()
    ) {
        self.capturedAt = capturedAt
        self.metadataCountPerSource = metadataCountPerSource
        self.artworkCacheBytes = artworkCacheBytes
        self.metadataCacheBytes = metadataCacheBytes
        self.resultCacheEntryCount = resultCacheEntryCount
        self.providerBreakers = providerBreakers
        self.work = work
    }

    public struct ProviderBreakerState: Sendable, Equatable, Identifiable {
        public var source: MetadataSource
        public var isTripped: Bool
        public var trippedReason: String?

        public var id: String { source.rawValue }

        public init(source: MetadataSource, isTripped: Bool, trippedReason: String? = nil) {
            self.source = source
            self.isTripped = isTripped
            self.trippedReason = trippedReason
        }
    }

    public struct WorkStatus: Sendable, Equatable {
        public var queuedBacklogs: Int
        public var queuedItems: Int
        public var isRunning: Bool

        public init(queuedBacklogs: Int = 0, queuedItems: Int = 0, isRunning: Bool = false) {
            self.queuedBacklogs = queuedBacklogs
            self.queuedItems = queuedItems
            self.isRunning = isRunning
        }
    }
}

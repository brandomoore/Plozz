import Foundation

public typealias ServerLiveTVGuidePreview = @Sendable ([ServerLiveTVProgramme]) async throws -> Void

public struct LiveTVChannelClosures: Sendable, Equatable {
    public let closed: Set<String>
    public let open: Set<String>

    public init(closed: Set<String> = [], open: Set<String> = []) {
        self.closed = closed
        self.open = open
    }
}

public protocol ServerLiveTVProviding: Sendable {
    var usesPerChannelLiveTVGuide: Bool { get }
    func cachedLiveTVCatalog() async throws -> ServerLiveTVCatalogSnapshot?
    func liveTVAvailability() async throws -> ServerLiveTVAvailability
    func discoverLiveTV(forceRefresh: Bool) async throws -> ServerLiveTVDiscovery
    func refreshLiveTVAvailability() async throws -> ServerLiveTVAvailability
    func completeLiveTVGuideDiscovery() async throws -> Bool?
    func liveTVChannels() async throws -> [ServerLiveTVChannel]
    func liveTVLineupRevision() async throws -> String?
    func liveTVGuide(
        channelIDs: [String],
        from: Date,
        to: Date
    ) async throws -> [ServerLiveTVProgramme]
    func liveTVGuide(
        channelIDs: [String], from: Date, to: Date, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme]
    func cachedLiveTVGuide(
        channelIDs: [String],
        from: Date,
        to: Date
    ) async throws -> [ServerLiveTVProgramme]?
    func cachedDiscontinuedLiveTVChannelIDs(at now: Date) async throws -> Set<String>
    func cachedLiveTVChannelClosures(at now: Date) async throws -> LiveTVChannelClosures
    func searchSavedLiveTVGuide(
        query: String, channelIDs: [String]?, from: Date, to: Date, limit: Int
    ) async throws -> [ServerLiveTVProgramme]
    func invalidateLiveTVGuideCache() async
    func updateSavedLiveTVGuide() async throws -> Date?
    func refreshSavedLiveTVGuide(trigger: SavedGuideRefreshTrigger) async throws -> SavedGuideRefreshReport?
    func liveTVGuideSnapshotRecords(from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]?
    func liveTVExtraGuideSnapshotRecords(from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]?
    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease
    func openLiveTVReplay(id: String, start: Date, end: Date) async throws -> any LiveTVStreamLease
    func warmLiveTVConnection() async
    func liveTVEPGProbe(channelID: String, limit: Int) async -> LiveTVEPGProbeResult
    var supportsLiveTVChannelScanning: Bool { get }
    var maxConcurrentLiveTVChannelProbes: Int { get }
    func probeLiveTVChannel(id: String) async throws -> ServerLiveTVChannelProbeResult
}

public struct ServerLiveTVChannelProbeResult: Equatable, Sendable {
    public let status: LiveTVChannelHealthStatus
    public let reason: LiveTVChannelHealthReason
    public let measuredWidth: Int?
    public let measuredHeight: Int?
    public let measuredBitrateKbps: Int?

    public init(
        status: LiveTVChannelHealthStatus,
        reason: LiveTVChannelHealthReason,
        measuredWidth: Int? = nil,
        measuredHeight: Int? = nil,
        measuredBitrateKbps: Int? = nil
    ) {
        self.status = status
        self.reason = reason
        self.measuredWidth = measuredWidth
        self.measuredHeight = measuredHeight
        self.measuredBitrateKbps = measuredBitrateKbps
    }
}

public struct LiveTVEPGProbeResult: Sendable, Equatable {
    public enum Outcome: String, Sendable { case answered, failed, unsupported }
    public let channelID: String
    public let outcome: Outcome
    public let listingCount: Int
    public let epgID: String?
    public let statusClass: Int?
    public let elapsedMilliseconds: Int
    public init(
        channelID: String, outcome: Outcome = .answered, listingCount: Int = 0, epgID: String? = nil,
        statusClass: Int? = nil, elapsedMilliseconds: Int = 0
    ) {
        self.channelID = channelID
        self.outcome = outcome
        self.listingCount = listingCount
        self.epgID = epgID
        self.statusClass = statusClass
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

public extension ServerLiveTVProviding {
    func discoverLiveTV(forceRefresh: Bool) async throws -> ServerLiveTVDiscovery {
        let availability = try await forceRefresh ? refreshLiveTVAvailability() : liveTVAvailability()
        return ServerLiveTVDiscovery(availability)
    }

    func liveTVGuide(
        channelIDs: [String], from: Date, to: Date, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme] {
        try await liveTVGuide(channelIDs: channelIDs, from: from, to: to)
    }

    var usesPerChannelLiveTVGuide: Bool { false }
    func cachedLiveTVCatalog() async throws -> ServerLiveTVCatalogSnapshot? { nil }
    func liveTVLineupRevision() async throws -> String? { nil }
    func cachedLiveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme]? { nil }
    func cachedDiscontinuedLiveTVChannelIDs(at now: Date) async throws -> Set<String> { [] }
    func cachedLiveTVChannelClosures(at now: Date) async throws -> LiveTVChannelClosures {
        .init(closed: try await cachedDiscontinuedLiveTVChannelIDs(at: now))
    }
    func searchSavedLiveTVGuide(
        query: String, channelIDs: [String]?, from: Date, to: Date, limit: Int
    ) async throws -> [ServerLiveTVProgramme] { [] }
    func completeLiveTVGuideDiscovery() async throws -> Bool? { nil }
    func invalidateLiveTVGuideCache() async {}
    func updateSavedLiveTVGuide() async throws -> Date? { nil }
    func refreshSavedLiveTVGuide(trigger: SavedGuideRefreshTrigger) async throws -> SavedGuideRefreshReport? {
        switch trigger {
        case .scheduled: SavedGuideRefreshReport(nextDue: try await updateSavedLiveTVGuide(), transferredGuides: 0)
        case .manual: nil
        }
    }
    func liveTVGuideSnapshotRecords(from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]? { nil }
    func liveTVEPGProbe(channelID: String, limit: Int) async -> LiveTVEPGProbeResult {
        LiveTVEPGProbeResult(channelID: channelID, outcome: .unsupported)
    }
    func liveTVExtraGuideSnapshotRecords(from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]? { nil }

    func refreshLiveTVAvailability() async throws -> ServerLiveTVAvailability {
        try await liveTVAvailability()
    }

    func warmLiveTVConnection() async {}

    func openLiveTVReplay(id: String, start: Date, end: Date) async throws -> any LiveTVStreamLease {
        throw ServerLiveTVError.unsupportedPlaybackMode
    }

    var supportsLiveTVChannelScanning: Bool { false }
    var maxConcurrentLiveTVChannelProbes: Int { 1 }
    func probeLiveTVChannel(id: String) async throws -> ServerLiveTVChannelProbeResult {
        ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
    }
}

public final class ServerLiveTVGuideRefreshScope: Sendable {
    @TaskLocal public static var current: ServerLiveTVGuideRefreshScope?

    public init() {}
}

public struct ServerLiveTVGuideProgress: Equatable, Sendable {
    public enum Stage: Sendable {
        case downloading, readingGuide, preparingListings, saving, matching
    }

    public typealias Handler = @Sendable (ServerLiveTVGuideProgress) -> Void
    @TaskLocal public static var report: Handler?

    public let stage: Stage
    public let completed: Int
    public let total: Int?

    public init(stage: Stage, completed: Int = 0, total: Int? = nil) {
        self.stage = stage
        self.completed = max(0, completed)
        self.total = total.flatMap { $0 > 0 && $0 >= completed ? $0 : nil }
    }

    public var fractionCompleted: Double? {
        total.map { Double(completed) / Double($0) }
    }
}

public struct ServerLiveTVPartialGuideError: Error, Sendable {
    public let programmes: [ServerLiveTVProgramme]
    public let failure: any Error

    public init(programmes: [ServerLiveTVProgramme], failure: any Error) {
        self.programmes = programmes
        self.failure = failure
    }
}

public struct ServerLiveTVCatalogSnapshot: Sendable {
    public let channels: [ServerLiveTVChannel]
    public let supportsGuide: Bool

    public init(channels: [ServerLiveTVChannel], supportsGuide: Bool) {
        self.channels = channels
        self.supportsGuide = supportsGuide
    }
}

public struct ServerLiveTVDiscovery: Sendable {
    public let availability: ServerLiveTVAvailability
    public let channels: [ServerLiveTVChannel]?

    public init(_ availability: ServerLiveTVAvailability, channels: [ServerLiveTVChannel]? = nil) {
        self.availability = availability
        self.channels = channels
    }

    public func lineup(from provider: any ServerLiveTVProviding) async throws -> [ServerLiveTVChannel] {
        if let channels { return channels }
        return try await provider.liveTVChannels()
    }
}

public struct ServerLiveTVAvailability: Equatable, Sendable {
    public enum Status: String, Sendable {
        case available
        case notConfigured
        case noChannels
        case permissionDenied
        case subscriptionRequired
        case serviceUnavailable
        case unsupportedAPI
        case unsupportedPlaybackMode
    }

    public let status: Status
    public let channelCount: Int
    public let supportsGuide: Bool

    public var hasChannels: Bool { channelCount > 0 }
    public var supportsPlayback: Bool { status == .available && hasChannels }

    public init(status: Status, channelCount: Int = 0, supportsGuide: Bool = true) {
        self.status = status
        self.channelCount = max(0, channelCount)
        self.supportsGuide = supportsGuide
    }
}

public struct ServerLiveTVChannel: Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let number: String?
    public let imageURL: URL?
    public let isRadio: Bool
    public var isAdult: Bool
    public let groups: [String]
    public let currentProgramme: ServerLiveTVProgramme?
    public let replayAvailability: LiveTVReplayAvailability?
    public let guideID: String?
    public let guideName: String?
    public let guideCountry: String?
    public let guideLanguage: String?
    public let guideLogoURL: URL?

    public init(
        id: String,
        name: String,
        number: String? = nil,
        imageURL: URL? = nil,
        isRadio: Bool = false,
        isAdult: Bool = false,
        groups: [String] = [],
        currentProgramme: ServerLiveTVProgramme? = nil,
        replayAvailability: LiveTVReplayAvailability? = nil,
        guideID: String? = nil,
        guideName: String? = nil,
        guideCountry: String? = nil,
        guideLanguage: String? = nil,
        guideLogoURL: URL? = nil
    ) {
        self.guideID = guideID
        self.guideName = guideName
        self.guideCountry = guideCountry
        self.guideLanguage = guideLanguage
        self.guideLogoURL = guideLogoURL
        self.id = id
        self.name = name
        self.number = number
        self.imageURL = imageURL
        self.isRadio = isRadio
        self.isAdult = isAdult
        self.groups = groups
        self.currentProgramme = currentProgramme
        self.replayAvailability = replayAvailability
    }
}

public struct ServerLiveTVProgramme: Hashable, Identifiable, Sendable {
    public let id: String
    public let channelID: String
    public let title: String
    public let subtitle: String?
    public let overview: String?
    public let startDate: Date
    public let endDate: Date
    public let imageURL: URL?
    public let categories: [String]

    public init(
        id: String,
        channelID: String,
        title: String,
        subtitle: String? = nil,
        overview: String? = nil,
        startDate: Date,
        endDate: Date,
        imageURL: URL? = nil,
        categories: [String] = []
    ) {
        self.id = id
        self.channelID = channelID
        self.title = title
        self.subtitle = subtitle
        self.overview = overview
        self.startDate = startDate
        self.endDate = endDate
        self.imageURL = imageURL
        self.categories = categories
    }
}

public struct LiveTVPlaybackUpdate: Equatable, Sendable {
    public enum State: String, Sendable {
        case started
        case playing
        case paused
    }

    public let state: State
    public let positionSeconds: TimeInterval

    public init(state: State, positionSeconds: TimeInterval = 0) {
        self.state = state
        self.positionSeconds = positionSeconds.isFinite
            ? max(0, min(positionSeconds, 31_536_000))
            : 0
    }
}

/// Close even a lease returned after cancellation. Other streams can share the same device and
/// account, so release only this lease's server handles.
public protocol LiveTVStreamLease: Sendable {
    var playbackSource: PlaybackSource { get }
    func report(_ update: LiveTVPlaybackUpdate) async
    func close() async
    func preconnectIfSupported() async
}

public extension LiveTVStreamLease {
    func preconnectIfSupported() async {}
}

public enum ServerLiveTVError: Error, Equatable, Sendable {
    case permissionDenied
    case subscriptionRequired
    case guideRequired
    case unsupportedAPI
    case unsupportedPlaybackMode
    case tunerUnavailable
    case noCompatibleStream
    case invalidChannel
    case invalidGuideWindow
}

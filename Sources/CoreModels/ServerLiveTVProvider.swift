import Foundation

public typealias ServerLiveTVGuidePreview = @Sendable ([ServerLiveTVProgramme]) async throws -> Void

public protocol ServerLiveTVProviding: Sendable {
    var usesPerChannelLiveTVGuide: Bool { get }
    func cachedLiveTVCatalog() async throws -> ServerLiveTVCatalogSnapshot?
    func liveTVAvailability() async throws -> ServerLiveTVAvailability
    func discoverLiveTV(forceRefresh: Bool) async throws -> ServerLiveTVDiscovery
    func refreshLiveTVAvailability() async throws -> ServerLiveTVAvailability
    func completeLiveTVGuideDiscovery() async throws -> Bool?
    func liveTVChannels() async throws -> [ServerLiveTVChannel]
    /// Limit requests to 48 hours and 2,000 provider-local channel IDs. Some servers need a
    /// separate request per channel per day.
    func liveTVGuide(
        channelIDs: [String],
        from: Date,
        to: Date
    ) async throws -> [ServerLiveTVProgramme]
    func liveTVGuide(
        channelIDs: [String], from: Date, to: Date, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme]
    func invalidateLiveTVGuideCache() async
    func updateSavedLiveTVGuide() async throws -> Date?
    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease
    func openLiveTVReplay(id: String, start: Date, end: Date) async throws -> any LiveTVStreamLease
    func warmLiveTVConnection() async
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
    func completeLiveTVGuideDiscovery() async throws -> Bool? { nil }
    func invalidateLiveTVGuideCache() async {}
    func updateSavedLiveTVGuide() async throws -> Date? { nil }

    func refreshLiveTVAvailability() async throws -> ServerLiveTVAvailability {
        try await liveTVAvailability()
    }

    func warmLiveTVConnection() async {}

    func openLiveTVReplay(id: String, start: Date, end: Date) async throws -> any LiveTVStreamLease {
        throw ServerLiveTVError.unsupportedPlaybackMode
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
    public let groups: [String]
    public let currentProgramme: ServerLiveTVProgramme?
    public let replayAvailability: LiveTVReplayAvailability?

    public init(
        id: String,
        name: String,
        number: String? = nil,
        imageURL: URL? = nil,
        isRadio: Bool = false,
        groups: [String] = [],
        currentProgramme: ServerLiveTVProgramme? = nil,
        replayAvailability: LiveTVReplayAvailability? = nil
    ) {
        self.id = id
        self.name = name
        self.number = number
        self.imageURL = imageURL
        self.isRadio = isRadio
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

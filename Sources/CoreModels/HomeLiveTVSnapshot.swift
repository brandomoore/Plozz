import Foundation
import Observation

/// A Home card is an entry into Live TV, never a resumable movie or episode.
public struct HomeLiveTVRoute: Codable, Hashable, Sendable {
    public let profileID: String
    public let channelID: String
    public let sourceID: String
    public let accountID: String?
    public let sourceAuthorizationID: String
    public let serverAuthorizationID: String

    public init(
        profileID: String, channelID: String, sourceID: String, accountID: String? = nil,
        sourceAuthorizationID: String, serverAuthorizationID: String
    ) {
        self.profileID = profileID
        self.channelID = channelID
        self.sourceID = sourceID
        self.accountID = accountID
        self.sourceAuthorizationID = sourceAuthorizationID
        self.serverAuthorizationID = serverAuthorizationID
    }
}

/// No stream URL, provider item, progress, or playback input. Artwork URLs may
/// contain credentials and require encrypted persistence in the local Home cache.
public struct HomeLiveTVChannel: Codable, Identifiable, Equatable, Sendable {
    public let route: HomeLiveTVRoute
    public let name: String
    public let sourceName: String
    public let number: Int
    public let providerNumber: String?
    public var displayNumber: String { providerNumber ?? String(number) }
    public let logoURL: URL?
    public let organizationMetadata: LiveTVChannelOrganizationMetadata?
    public var id: HomeLiveTVRoute { route }

    public init(
        route: HomeLiveTVRoute, name: String, sourceName: String, number: Int, logoURL: URL? = nil,
        organizationMetadata: LiveTVChannelOrganizationMetadata? = nil, providerNumber: String? = nil
    ) {
        self.route = route
        self.name = String(name.prefix(160))
        self.sourceName = String(sourceName.prefix(160))
        self.number = number
        self.providerNumber = providerNumber.map { String($0.prefix(32)) }
        self.logoURL = logoURL
        self.organizationMetadata = organizationMetadata
    }
}

public struct HomeLiveTVSnapshot: Equatable, Sendable {
    public static let maximumRecentCount = 3
    public static let maximumRowCount = 8
    /// Bounds even unsuccessful/missing favorite lookups, not just output size.
    public static let maximumCandidateCount = 24
    public static let empty = HomeLiveTVSnapshot()
    public let recentChannels: [HomeLiveTVChannel]
    public let channels: [HomeLiveTVChannel]
    public var isEmpty: Bool { recentChannels.isEmpty && channels.isEmpty }

    public init(recentChannels: [HomeLiveTVChannel] = [], channels: [HomeLiveTVChannel] = []) {
        func unique(_ cards: [HomeLiveTVChannel], limit: Int) -> [HomeLiveTVChannel] {
            var seen = Set<HomeLiveTVRoute>()
            return Array(cards.prefix(Self.maximumCandidateCount).filter {
                seen.insert($0.id).inserted
            }.prefix(limit))
        }
        self.recentChannels = unique(recentChannels, limit: Self.maximumRecentCount)
        self.channels = unique(channels, limit: Self.maximumRowCount)
    }

    /// Only the Live TV catalog owner supplies this lookup; Home never loads a
    /// catalog. Recent IDs, favorites and the fallback prefix all have hard caps.
    public static func build(
        recentIDs: [String], favoriteIDs: [String], fallbackIDs: [String],
        channel: (String) -> HomeLiveTVChannel?
    ) -> Self {
        var resolved: [String: HomeLiveTVChannel] = [:]
        var visited = Set<String>()
        let recent = Array(recentIDs.prefix(maximumRecentCount))
        let favorites = Array(favoriteIDs.prefix(maximumCandidateCount))
        let fallback = Array(fallbackIDs.prefix(maximumCandidateCount))
        for id in recent + favorites + fallback {
            guard visited.count < maximumCandidateCount else { break }
            guard visited.insert(id).inserted else { continue }
            resolved[id] = channel(id)
        }
        return Self(
            recentChannels: recent.compactMap { resolved[$0] },
            channels: (favorites + recent + fallback).compactMap { resolved[$0] }
        )
    }

    public func filtering(_ allowed: (HomeLiveTVChannel) -> Bool) -> Self {
        Self(recentChannels: recentChannels.filter(allowed), channels: channels.filter(allowed))
    }
}

/// One profile's bounded metadata cache and one-shot explicit selection. Loaded
/// cards are candidates only: the runtime revalidates authority before display.
/// The mounted guide owns the catalog and tuner; spoken requests expire if it never becomes ready.
@MainActor @Observable
public final class HomeLiveTVModel {
    public struct SpokenRequest: Identifiable {
        public let id = UUID()
        public let name: String
        public let source: String?
        public let authorization: String
        public let choose: @MainActor ([String]) async throws -> String
        package let beforeTune: @MainActor () throws -> Void
        fileprivate let completion: AsyncThrowingStream<Void, Error>.Continuation
    }

    public private(set) var spokenRequest: SpokenRequest?

    /// Only the mounted guide has the complete authorized lineup. Do not resolve
    /// a spoken name against the bounded Home snapshot or keep a late tune alive.
    package func requestChannel(_ name: String, source: String?, authorization: String,
                                choose: @escaping @MainActor ([String]) async throws -> String,
                                beforeTune: @escaping @MainActor () throws -> Void) async throws {
        let term = try SpokenMedia.term(name)
        let source = try source.map(SpokenMedia.term)
        try Task.checkCancellation()
        cancelRequest()
        let (stream, completion) = AsyncThrowingStream<Void, Error>.makeStream()
        let request = SpokenRequest(name: term, source: source, authorization: authorization,
                                    choose: choose, beforeTune: beforeTune, completion: completion)
        spokenRequest = request
        let deadline = Task {
            try await Task.sleep(for: .seconds(25))
            finishChannel(request.id, error: AppError.serverUnreachable)
        }
        defer {
            deadline.cancel()
            finishChannel(request.id, error: AppError.cancelled)
        }
        for try await _ in stream { return }
        throw CancellationError()
    }

    public func finishChannel(_ id: UUID, error: Error? = nil) {
        guard let request = spokenRequest, request.id == id else { return }
        spokenRequest = nil
        if let error { request.completion.finish(throwing: error) }
        else {
            request.completion.yield(())
            request.completion.finish()
        }
    }

    public struct Request: Equatable, Sendable {
        public let id: UUID
        public let route: HomeLiveTVRoute
    }

    public let profileID: String
    public private(set) var snapshot: HomeLiveTVSnapshot = .empty
    public private(set) var pendingRequest: Request?
    @ObservationIgnored private let store: (any HomeLiveTVSnapshotStoring)?

    public init(profileID: String, store: (any HomeLiveTVSnapshotStoring)? = nil) {
        self.profileID = profileID
        self.store = store
        self.snapshot = (store?.load() ?? .empty).filtering { $0.route.profileID == profileID }
    }

    public func publish(_ snapshot: HomeLiveTVSnapshot) {
        let scoped = snapshot.filtering { $0.route.profileID == profileID }
        if self.snapshot != scoped {
            self.snapshot = scoped
            store?.save(scoped)
        }
    }

    @discardableResult
    public func request(_ route: HomeLiveTVRoute, in visible: HomeLiveTVSnapshot) -> Bool {
        guard route.profileID == profileID,
              (visible.recentChannels + visible.channels).contains(where: { $0.route == route }) else {
            return false
        }
        cancelRequest()
        pendingRequest = Request(id: UUID(), route: route)
        return true
    }

    /// Returns once only. A delayed destination cannot consume a newer press.
    @discardableResult
    public func consume(_ request: Request) -> Bool {
        guard pendingRequest == request else { return false }
        pendingRequest = nil
        return true
    }

    public func cancelRequest() {
        pendingRequest = nil
        if let spokenRequest { finishChannel(spokenRequest.id, error: AppError.cancelled) }
    }
}

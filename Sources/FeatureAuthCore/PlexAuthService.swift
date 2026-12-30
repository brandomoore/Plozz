import Foundation
import CoreModels
import CoreNetworking
import ProviderPlex

public struct PlexAuthService: Sendable {
    public struct Configuration: Sendable {
        public var pollInterval: TimeInterval
        public var timeout: TimeInterval
        public init(pollInterval: TimeInterval = 5, timeout: TimeInterval = 300) {
            self.pollInterval = pollInterval
            self.timeout = timeout
        }
    }

    private let deviceID: String
    private let http: HTTPClient
    private let probeHTTP: HTTPClient
    private let config: Configuration
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        deviceID: String,
        http: HTTPClient = URLSessionHTTPClient(),
        probeHTTP: HTTPClient = URLSessionHTTPClient(session: .plozzDiscovery),
        config: Configuration = Configuration(),
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    ) {
        self.deviceID = deviceID
        self.http = http
        self.probeHTTP = probeHTTP
        self.config = config
        self.now = now
        self.sleep = sleep
    }

    public var timeout: TimeInterval { config.timeout }
    public var pollInterval: TimeInterval { config.pollInterval }

    private var client: PlexAuthClient {
        PlexAuthClient(
            deviceProfile: PlexDeviceProfile(clientIdentifier: deviceID),
            http: http, probeHTTP: probeHTTP
        )
    }

    /// Plex's hosted authorization page requires a strong challenge rather than the short
    /// manual PIN.
    public func begin(strong: Bool = false) async throws -> PlexPinChallenge {
        try await client.createPin(strong: strong)
    }

    public func authorizationURL(for pin: PlexPinChallenge) -> URL {
        client.authorizationURL(for: pin)
    }

    public func awaitLink(
        for pin: PlexPinChallenge,
        initialDelay: TimeInterval = 0
    ) async throws -> String {
        let deadline = now().addingTimeInterval(config.timeout)
        let client = self.client
        var nextDelay = config.pollInterval
        var consecutiveTransientFailures = 0
        if initialDelay > 0 {
            try await sleep(initialDelay)
        }
        while now() < deadline {
            try Task.checkCancellation()
            do {
                if case let .claimed(token) = try await client.pollPin(id: pin.id) {
                    return token
                }
                nextDelay = config.pollInterval
                consecutiveTransientFailures = 0
            } catch let error as PlexPinError {
                switch error {
                case let .rateLimited(retryAfter):
                    if let retryAfter {
                        nextDelay = max(retryAfter, config.pollInterval)
                    } else {
                        nextDelay = min(max(nextDelay * 2, config.pollInterval), 30)
                    }
                }
            } catch let error as AppError
                where error == .invalidResponse
                    || error == .serverUnreachable
                    || error == .decoding {
                consecutiveTransientFailures += 1
                guard consecutiveTransientFailures < 3 else { throw error }
                nextDelay = min(max(nextDelay * 2, config.pollInterval), 30)
            }
            let remaining = deadline.timeIntervalSince(now())
            guard remaining > 0 else { break }
            try await sleep(min(nextDelay, remaining))
        }
        throw AppError.quickConnectExpired
    }

    public func servers(authToken: String) async throws -> [PlexServerCandidate] {
        try await client.servers(authToken: authToken)
    }

    public func makeSession(for candidate: PlexServerCandidate, authToken: String) async throws -> UserSession {
        let user = try await client.user(authToken: authToken)
        var session = UserSession(
            server: MediaServer(
                id: candidate.id,
                name: candidate.name,
                baseURL: candidate.baseURL,
                provider: .plex,
                connectionURLs: candidate.connectionURLs
            ),
            userID: user.id,
            userName: user.userName,
            avatarURL: user.avatarURL,
            deviceID: deviceID,
            accessToken: candidate.accessToken
        )
        session.plexAccountToken = authToken
        return session
    }
}

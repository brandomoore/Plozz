import Foundation
import CoreModels
import CoreNetworking
import ProviderJellyfin

public struct QuickConnectService: Sendable {
    public struct Configuration: Sendable {
        public var pollInterval: TimeInterval
        public var timeout: TimeInterval
        public init(pollInterval: TimeInterval = 3, timeout: TimeInterval = 120) {
            self.pollInterval = pollInterval
            self.timeout = timeout
        }
    }

    private let server: MediaServer
    private let deviceID: String
    private let http: HTTPClient
    private let diagnostics: ServerConnectionDiagnostics
    private let config: Configuration
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        server: MediaServer,
        deviceID: String,
        http: HTTPClient = URLSessionHTTPClient(),
        config: Configuration = Configuration(),
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        diagnostics: ServerConnectionDiagnostics = .shared
    ) {
        self.server = server
        self.deviceID = deviceID
        self.http = http
        self.diagnostics = diagnostics
        self.config = config
        self.now = now
        self.sleep = sleep
    }

    public var timeout: TimeInterval { config.timeout }

    private var client: JellyfinClient {
        JellyfinClient(baseURL: server.baseURL, deviceProfile: JellyfinDeviceProfile(deviceID: deviceID), http: http)
    }

    public func begin() async throws -> QuickConnectChallenge {
        try await diagnostics.capture(provider: server.provider, stage: .quickConnectBegin, baseURL: server.baseURL) {
            guard try await client.quickConnectEnabled() else {
                throw AppError.quickConnectUnavailable
            }
            return try await client.quickConnectInitiate()
        }
    }

    public func awaitApproval(for challenge: QuickConnectChallenge) async throws -> UserSession {
        try await diagnostics.capture(provider: server.provider, stage: .quickConnectApproval, baseURL: server.baseURL) {
            try await pollForApproval(for: challenge)
        }
    }

    private func pollForApproval(for challenge: QuickConnectChallenge) async throws -> UserSession {
        let deadline = now().addingTimeInterval(config.timeout)
        let client = self.client

        while now() < deadline {
            try Task.checkCancellation()
            let state = try await client.quickConnectState(secret: challenge.secret)
            if state.isAuthenticated {
                let auth = try await client.authenticate(withSecret: challenge.secret)
                let info: MediaServer?
                do {
                    info = try await client.publicSystemInfo()
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError || (error as? AppError) == .cancelled { throw error }
                    PlozzLog.auth.info("Public server metadata unavailable after Quick Connect")
                    info = nil
                }
                try Task.checkCancellation()
                if let info, info.baseURL != server.baseURL,
                   let authenticatedServerID = auth.serverID, info.id != authenticatedServerID {
                    PlozzLog.auth.error("Redirected public metadata did not match the authenticated server")
                    throw AppError.invalidResponse
                }
                let resolvedServer = MediaServer(
                    id: auth.serverID ?? info?.id ?? server.id,
                    name: info?.name ?? server.name,
                    baseURL: info?.baseURL ?? server.baseURL,
                    provider: .jellyfin,
                    version: info?.version ?? server.version
                )
                let resolvedClient = JellyfinClient(
                    baseURL: resolvedServer.baseURL,
                    deviceProfile: JellyfinDeviceProfile(deviceID: deviceID),
                    http: http
                )
                return UserSession(
                    server: resolvedServer,
                    userID: auth.userID,
                    userName: auth.userName,
                    avatarURL: resolvedClient.userAvatarURL(userID: auth.userID, maxWidth: 120, token: nil),
                    deviceID: deviceID,
                    accessToken: auth.token
                )
            }
            try await sleep(config.pollInterval)
        }
        throw AppError.quickConnectExpired
    }
}

import Foundation
import CoreModels
import CoreNetworking

public struct SimklAuthService: Sendable {
    private let client: SimklClient
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        config: SimklConfig,
        http: HTTPClient = URLSessionHTTPClient(),
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
        }
    ) {
        self.client = SimklClient(config: config, http: http)
        self.sleep = sleep
    }

    public func beginDeviceCode() async throws -> SimklDeviceCode {
        try await client.requestDeviceCode()
    }

    public func awaitToken(for code: SimklDeviceCode) async throws -> SimklTokens {
        let deadline = Date().addingTimeInterval(code.expiresIn)
        let pollInterval = max(code.interval, 5)
        while Date() < deadline {
            try Task.checkCancellation()
            do {
                if let accessToken = try await client.pollForToken(userCode: code.userCode) {
                    return SimklTokens(accessToken: accessToken)
                }
            } catch is SimklPINExpiredError {
                throw AppError.quickConnectExpired
            } catch is CancellationError {
                throw AppError.cancelled
            }
            try await sleep(pollInterval)
        }
        throw AppError.quickConnectExpired
    }

    public func userSettings(accessToken: String) async throws -> SimklUserSettings {
        try await client.userSettings(accessToken: accessToken)
    }
}

import Foundation
import CoreModels
import CoreNetworking

public struct LastFmAuthService: Sendable {
    private let client: LastFmClient
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    static let tokenLifetime: TimeInterval = 3600
    static let pollInterval: TimeInterval = 5

    public init(
        config: LastFmConfig,
        http: HTTPClient = URLSessionHTTPClient(),
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
        }
    ) {
        self.client = LastFmClient(config: config, http: http)
        self.sleep = sleep
    }

    public func beginToken() async throws -> String {
        try await client.getToken()
    }

    public func authURL(token: String, apiKey: String, base: URL) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "token", value: token)
        ]
        return components?.url ?? base
    }

    public func awaitSession(token: String) async throws -> LastFmTokens {
        let deadline = Date().addingTimeInterval(Self.tokenLifetime)
        while Date() < deadline {
            try Task.checkCancellation()
            do {
                return try await client.getSession(token: token)
            } catch let error as LastFmAPIError where error.isPendingAuthorization {
            } catch let error as LastFmAPIError where error.isTokenExpired {
                throw AppError.quickConnectExpired
            } catch is CancellationError {
                throw AppError.cancelled
            }
            try await sleep(Self.pollInterval)
        }
        throw AppError.quickConnectExpired
    }
}

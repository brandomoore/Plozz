import Foundation
import CoreModels
import CoreNetworking

public struct MALAuthService: Sendable {
    private let client: MALClient

    public init(config: MALConfig, http: HTTPClient = URLSessionHTTPClient()) {
        self.client = MALClient(config: config, http: http)
    }

    public func refresh(_ refreshToken: String) async throws -> MALTokens {
        try await client.refreshToken(refreshToken).tokens
    }

    public func userInfo(accessToken: String) async throws -> MALUserInfo {
        try await client.userInfo(accessToken: accessToken)
    }

}

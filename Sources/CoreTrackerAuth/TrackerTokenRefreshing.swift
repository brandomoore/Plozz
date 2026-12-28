public protocol TrackerTokenRefreshing: Sendable {
    func refresh(_ refreshToken: String) async throws -> TrackerTokens
    func refreshGrant(_ tokens: TrackerTokens) async throws -> TrackerTokens
}

public extension TrackerTokenRefreshing {
    func refreshGrant(_ tokens: TrackerTokens) async throws -> TrackerTokens {
        try await refresh(tokens.refreshToken)
    }
}

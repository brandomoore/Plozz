import CoreModels
import Foundation

// MARK: - Stored tokens

public struct TrackerTokens: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String
    public var accountIdentity: String?
    public var clientID: String?
    public var expiresAt: Date

    public init(
        accessToken: String,
        refreshToken: String,
        expiresAt: Date,
        accountIdentity: String? = nil,
        clientID: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.accountIdentity = accountIdentity
        self.clientID = clientID
    }

    public var isExpired: Bool {
        Date() >= expiresAt.addingTimeInterval(-300)
    }

    public var stableAccountIdentity: String {
        accountIdentity ?? WatchlistReconciliationIdentity.credential(
            refreshToken.isEmpty ? accessToken : refreshToken
        )
    }

    public func inheritingAccountIdentity(from previous: Self) -> Self {
        var value = self
        value.accountIdentity = previous.stableAccountIdentity
        value.clientID = previous.clientID ?? clientID
        return value
    }
}

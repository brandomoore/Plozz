import CoreModels
import Foundation

// MARK: - Stored session

public struct LastFmTokens: Codable, Sendable, Equatable {
    public var sessionKey: String
    public var username: String
    var accountIdentity: String?

    var stableAccountIdentity: String {
        accountIdentity ?? WatchlistReconciliationIdentity.credential(sessionKey)
    }

    public init(sessionKey: String, username: String) {
        self.sessionKey = sessionKey
        self.username = username
    }
}

// MARK: - Auth DTOs

// MARK: - Errors

public struct LastFmAPIError: Error, Equatable {
    public let code: Int
    public let message: String  // l10n:content — Last.fm API error text; never read by callers (only `.isPendingAuthorization`/`.isTokenExpired` via `code` are checked)

    public var isPendingAuthorization: Bool { code == 14 }
    public var isTokenExpired: Bool { code == 4 || code == 15 }
}

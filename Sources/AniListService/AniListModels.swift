import CoreModels
import Foundation

// MARK: - Stored tokens

/// AniList access token (no refresh; implicit grant tokens are long-lived ~1 year).
public struct AniListTokens: Codable, Sendable, Equatable {
    public var accessToken: String
    public var accountIdentity: String?

    public init(accessToken: String, accountIdentity: String? = nil) {
        self.accessToken = accessToken
        self.accountIdentity = accountIdentity
    }

    public var stableAccountIdentity: String {
        accountIdentity ?? WatchlistReconciliationIdentity.credential(accessToken)
    }
}

// MARK: - User

/// The authenticated AniList user's profile.
public struct AniListUser: Sendable, Equatable {
    public let id: Int
    public let name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }
}

// MARK: - GraphQL response wrappers

struct AniListGraphQLResponse<T: Decodable>: Decodable {
    let data: T?
    let errors: [AniListGraphQLError]?
}

struct AniListGraphQLError: Decodable {
    let message: String  // l10n:content — server-supplied GraphQL error text; only reaches AppError.unknown(...), which discards it
    let status: Int?
}

struct AniListViewerData: Decodable {
    let Viewer: AniListViewerUser?
}

struct AniListViewerUser: Decodable {
    let id: Int
    let name: String
}

struct AniListSaveMediaListData: Decodable {
    let SaveMediaListEntry: AniListMediaListEntry?
}

struct AniListMediaListEntry: Decodable {
    let id: Int
    let userId: Int
    let mediaId: Int
    let status: String?
    let progress: Int?
}

struct AniListTitle: Decodable {
    let romaji: String?
    let english: String?
}

// MARK: - Media list status

/// AniList media list status values.
public enum AniListMediaListStatus: String, Sendable {
    case current = "CURRENT"
    case completed = "COMPLETED"
    case paused = "PAUSED"
    case dropped = "DROPPED"
    case planning = "PLANNING"
    case repeating = "REPEATING"
}

// MARK: - Planning list (watchlist) DTOs

struct AniListPlanningTitle: Decodable, Equatable {
    var romaji: String?
    var english: String?
}

struct AniListPlanningMedia: Decodable, Equatable {
    var id: Int
    var title: AniListPlanningTitle?
    var seasonYear: Int?
    var idMal: Int?
}

struct AniListPlanningEntry: Decodable, Equatable {
    /// Unix seconds of the entry's last change.
    var updatedAt: Int?
    var media: AniListPlanningMedia
}

struct AniListPlanningPageInfo: Decodable, Equatable {
    var hasNextPage: Bool
}

struct AniListPlanningPage: Decodable, Equatable {
    var pageInfo: AniListPlanningPageInfo
    var mediaList: [AniListPlanningEntry]
}

struct AniListPlanningData: Decodable, Equatable {
    var Page: AniListPlanningPage?
}

struct AniListDeleteData: Decodable {
    struct Result: Decodable { let deleted: Bool }
    let DeleteMediaListEntry: Result
}

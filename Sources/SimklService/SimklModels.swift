import CoreModels
import Foundation

// MARK: - Stored tokens

public struct SimklTokens: Codable, Sendable, Equatable {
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

// MARK: - OAuth device-code DTOs

public struct SimklDeviceCode: Decodable, Sendable, Equatable {
    public let userCode: String
    public let verificationURL: String
    public let expiresIn: TimeInterval
    public let interval: TimeInterval

    enum CodingKeys: String, CodingKey {
        case userCode = "user_code"
        case verificationURL = "verification_url"
        case expiresIn = "expires_in"
        case interval
    }
}

// MARK: - User

public struct SimklUserSettings: Decodable, Sendable, Equatable {
    public let account: Account

    public struct Account: Decodable, Sendable, Equatable {
        public let id: Int?
    }

    public let user: User

    public struct User: Decodable, Sendable, Equatable {
        public let name: String
    }

    public var displayName: String { user.name }
}

// MARK: - Scrobble DTOs

struct SimklIDs: Encodable, Equatable {
    var simkl: Int?
    var imdb: String?
    var tmdb: Int?
    var tvdb: Int?
    var mal: Int?
    var anilist: Int?
    var anidb: Int?

    var isEmpty: Bool { simkl == nil && imdb == nil && tmdb == nil && tvdb == nil && mal == nil && anilist == nil && anidb == nil }
}

struct SimklHistoryBody: Encodable, Equatable {
    var movies: [SimklHistoryMovieEntry]?
    var shows: [SimklHistoryShowEntry]?
}

struct SimklHistoryMovieEntry: Encodable, Equatable {
    var title: String?  // l10n:content — media title sent to Simkl, sourced from our own item metadata
    var year: Int?
    var ids: SimklIDs
    var watchedAt: String?
    var isRewatch: Bool?

    enum CodingKeys: String, CodingKey {
        case title, year, ids
        case watchedAt = "watched_at"
        case isRewatch = "is_rewatch"
    }
}

struct SimklHistoryShowEntry: Encodable, Equatable {
    var title: String?  // l10n:content — media title sent to Simkl, sourced from our own item metadata
    var year: Int?
    var ids: SimklIDs
    var seasons: [SimklSeasonEntry]

    enum CodingKeys: String, CodingKey {
        case title, year, ids, seasons
    }
}

struct SimklSeasonEntry: Encodable, Equatable {
    var number: Int
    var episodes: [SimklEpisodeEntry]
}

struct SimklEpisodeEntry: Encodable, Equatable {
    var number: Int
    var watchedAt: String?

    enum CodingKeys: String, CodingKey {
        case number
        case watchedAt = "watched_at"
    }
}

// MARK: - Real-time scrobble DTOs (POST /scrobble/{start,pause,stop})

struct SimklScrobbleBody: Encodable, Equatable {
    var movie: SimklScrobbleMovieRef?
    var show: SimklScrobbleShowRef?
    var episode: SimklScrobbleEpisodeRef?
    var progress: Double
}

struct SimklScrobbleMovieRef: Encodable, Equatable {
    var title: String?  // l10n:content — media title sent to Simkl, sourced from our own item metadata
    var year: Int?
    var ids: SimklIDs
}

struct SimklScrobbleShowRef: Encodable, Equatable {
    var title: String?  // l10n:content — media title sent to Simkl, sourced from our own item metadata
    var year: Int?
    var ids: SimklIDs
}

struct SimklScrobbleEpisodeRef: Encodable, Equatable {
    var season: Int?
    var number: Int?
}

// MARK: - Watchlist ("plan to watch") DTOs

struct SimklListEntry: Decodable, Equatable {
    struct Title: Decodable, Equatable, Sendable {
        var title: String?   // l10n:content — provider-supplied media title
        var year: Int?
        var ids: SimklResponseIDs?
    }

    var movie: Title?
    var show: Title?
    var addedToWatchlistAt: String?
    var animeType: String?

    var title: Title? { movie ?? show }

    enum CodingKeys: String, CodingKey {
        case movie, show
        case animeType = "anime_type"
        case addedToWatchlistAt = "added_to_watchlist_at"
    }
}

struct SimklResponseIDs: Decodable, Equatable, Sendable {
    var simkl: Int?
    var imdb: String?
    var tmdb: StringOrInt?
    var tvdb: StringOrInt?
    var mal: StringOrInt?
    var anilist: StringOrInt?
    var anidb: StringOrInt?
}

struct StringOrInt: Decodable, Equatable, Sendable {
    let value: String

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let int = try? container.decode(Int.self) {
            value = String(int)
        } else {
            value = try container.decode(String.self)
        }
    }
}

struct SimklListResponse: Decodable, Equatable {
    var movies: [SimklListEntry]?
    var shows: [SimklListEntry]?
    var anime: [SimklListEntry]?
}

struct SimklListMutationEntry: Encodable, Equatable {
    var ids: SimklIDs
    var to: String?
}

struct SimklMutationResult: Decodable {
    private struct Item: Decodable {}
    private struct Unmatched: Decodable {
        let movies: [Item]?
        let shows: [Item]?
    }

    private let unmatched: Unmatched?
    var unmatchedCount: Int { (unmatched?.movies?.count ?? 0) + (unmatched?.shows?.count ?? 0) }

    private enum CodingKeys: String, CodingKey { case unmatched = "not_found" }
}

struct SimklStatusLookup: Encodable, Equatable {
    var ids: SimklIDs
    /// TMDB reuses IDs across movies and shows.
    var type: String
}

struct SimklWatchlistStatus: Decodable, Equatable {
    static let planToWatch = "plantowatch"

    let isKnown: Bool
    let list: String?
    let lastWatchedAt: String?

    private enum CodingKeys: String, CodingKey {
        case result, list
        case lastWatchedAt = "last_watched_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Simkl returns a boolean, or "not_found" when it doesn't know the title.
        if (try? container.decode(Bool.self, forKey: .result)) != nil {
            isKnown = true
            for key in [CodingKeys.list, .lastWatchedAt] where !container.contains(key) {
                throw DecodingError.keyNotFound(key, .init(
                    codingPath: container.codingPath, debugDescription: "Incomplete Simkl status"
                ))
            }
        } else {
            guard try container.decode(String.self, forKey: .result) == "not_found" else {
                throw DecodingError.dataCorruptedError(
                    forKey: .result, in: container, debugDescription: "Unknown Simkl lookup result"
                )
            }
            isKnown = false
        }
        list = try container.decodeIfPresent(String.self, forKey: .list)
        lastWatchedAt = try container.decodeIfPresent(String.self, forKey: .lastWatchedAt)
    }
}

struct SimklListMutationBody: Encodable, Equatable {
    var movies: [SimklListMutationEntry]?
    var shows: [SimklListMutationEntry]?
}

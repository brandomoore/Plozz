import Foundation
import CoreModels
import CoreNetworking

/// AniList GraphQL API client.
struct AniListClient: Sendable {
    static let mutationGate = ConcurrencyLimiter(limit: 1)
    let config: AniListConfig
    let http: HTTPClient

    init(config: AniListConfig, http: HTTPClient) {
        self.config = config
        self.http = http
    }

    private var baseURL: URL { config.apiBaseURL }

    private func headers(accessToken: String) -> [String: String] {
        [
            "Content-Type": "application/json",
            "Accept": "application/json",
            "Authorization": "Bearer \(accessToken)"
        ]
    }

    // MARK: - User

    /// Fetches the authenticated user's profile.
    func viewer(accessToken: String) async throws -> AniListUser {
        let query = """
        query { Viewer { id name } }
        """
        let body = AniListGraphQLBody(query: query)
        let endpoint = try Endpoint(method: .post, path: "", headers: headers(accessToken: accessToken))
            .jsonBody(body)
        let response: AniListGraphQLResponse<AniListViewerData> =
            try await http.decode(AniListGraphQLResponse<AniListViewerData>.self, from: endpoint, baseURL: baseURL)
        guard let viewer = response.data?.Viewer else {
            throw AppError.unknown("AniList: failed to fetch user")
        }
        return AniListUser(id: viewer.id, name: viewer.name)
    }

    // MARK: - OAuth token exchange

    /// Exchanges an authorization code for an access token (code grant flow).
    func exchangeCode(_ code: String) async throws -> String {  // l10n:content — returns an OAuth token; the AppError.unknown(...) diagnostic text inside is never surfaced (see AppError.userMessage)
        guard let clientID = config.clientID, let clientSecret = config.clientSecret else {
            throw AppError.unknown("AniList: missing client credentials")
        }
        let tokenURL = URL(string: "https://anilist.co/api/v2/oauth/token")!
        let requestBody = AniListTokenExchangeBody(
            grantType: "authorization_code",
            clientId: clientID,
            clientSecret: clientSecret,
            redirectUri: "https://anilist.co/api/v2/oauth/pin",
            code: code
        )
        let endpoint = try Endpoint(method: .post, path: "", headers: [
            "Content-Type": "application/json",
            "Accept": "application/json"
        ]).jsonBody(requestBody)
        let (data, _) = try await http.send(endpoint, baseURL: tokenURL)
        let tokenResponse = try JSONDecoder().decode(AniListTokenExchangeResponse.self, from: data)
        return tokenResponse.accessToken
    }

    // MARK: - Planning list

    /// The viewer's PLANNING entries, which is what a watchlist means here.
    func planningEntries(
        userID: Int,
        accessToken: String
    ) async throws -> [AniListPlanningEntry] {
        try await listEntries(status: .planning, userID: userID, accessToken: accessToken)
    }

    /// Every anime entry the viewer has with one list status, newest first.
    func listEntries(
        status: AniListMediaListStatus,
        userID: Int,
        accessToken: String
    ) async throws -> [AniListPlanningEntry] {
        let query = """
        query ($userId: Int, $page: Int, $perPage: Int) {
          Page(page: $page, perPage: $perPage) {
            pageInfo { hasNextPage }
            mediaList(
              userId: $userId
              type: ANIME
              status: \(status.rawValue)
              sort: [ADDED_TIME_DESC, MEDIA_ID_DESC]
            ) {
              updatedAt
              media { id title { romaji english } seasonYear idMal }
            }
          }
        }
        """
        let perPage = 50
        let maximumPages = 1_000
        var pageNumber = 1
        var entries: [AniListPlanningEntry] = []
        var seenMediaIDs: Set<Int> = []

        while pageNumber <= maximumPages {
            let body = AniListGraphQLBodyWithVars(
                query: query,
                variables: [
                    "userId": .int(userID),
                    "page": .int(pageNumber),
                    "perPage": .int(perPage),
                ]
            )
            let endpoint = try Endpoint(
                method: .post,
                path: "",
                headers: headers(accessToken: accessToken)
            ).jsonBody(body)
            let response: AniListGraphQLResponse<AniListPlanningData> =
                try await http.decode(
                    AniListGraphQLResponse<AniListPlanningData>.self,
                    from: endpoint,
                    baseURL: baseURL
                )
            if let errors = response.errors, !errors.isEmpty {
                throw AppError.unknown(
                    "AniList: \(errors.first?.message ?? "unknown error")"
                )
            }
            guard let page = response.data?.Page else {
                throw AppError.decoding
            }
            for entry in page.mediaList {
                guard seenMediaIDs.insert(entry.media.id).inserted else {
                    throw WatchlistDestinationError.transient
                }
                entries.append(entry)
            }
            guard page.pageInfo.hasNextPage else { return entries }
            pageNumber += 1
        }
        throw WatchlistDestinationError.transient
    }

    /// Delete only the entry ID from the validated planning observation.
    func deleteMediaListEntry(
        entryID: Int,
        accessToken: String
    ) async throws {
        let mutation = """
        mutation ($id: Int) { DeleteMediaListEntry (id: $id) { deleted } }
        """
        let body = AniListGraphQLBodyWithVars(
            query: mutation,
            variables: ["id": .int(entryID)]
        )
        let endpoint = try Endpoint(
            method: .post,
            path: "",
            headers: headers(accessToken: accessToken), redirectPolicy: .doNotFollow
        ).jsonBody(body)
        let response = try await http.decode(AniListGraphQLResponse<AniListDeleteData>.self, from: endpoint, baseURL: baseURL)
        guard response.errors?.isEmpty ?? true, response.data?.DeleteMediaListEntry.deleted == true else {
            throw AppError.invalidResponse
        }
    }

    // MARK: - Update list

    /// Updates or creates a media list entry (marks progress / status).
    func saveMediaListEntry(
        mediaId: Int,
        userID: Int,
        status: AniListMediaListStatus?,
        progress: Int?,
        accessToken: String
    ) async throws {
        var variableParts: [String] = ["$mediaId: Int"]
        var assignParts: [String] = ["mediaId: $mediaId"]
        var variables: [String: AniListVariable] = ["mediaId": .int(mediaId)]

        if let status {
            variableParts.append("$status: MediaListStatus")
            assignParts.append("status: $status")
            variables["status"] = .string(status.rawValue)
        }
        if let progress {
            variableParts.append("$progress: Int")
            assignParts.append("progress: $progress")
            variables["progress"] = .int(progress)
        }

        let query = """
        mutation (\(variableParts.joined(separator: ", "))) {
          SaveMediaListEntry (\(assignParts.joined(separator: ", "))) { id userId mediaId status progress }
        }
        """
        let body = AniListGraphQLBodyWithVars(query: query, variables: variables)
        let endpoint = try Endpoint(
            method: .post, path: "", headers: headers(accessToken: accessToken), redirectPolicy: .doNotFollow
        ).jsonBody(body)
        let response: AniListGraphQLResponse<AniListSaveMediaListData> =
            try await http.decode(AniListGraphQLResponse<AniListSaveMediaListData>.self, from: endpoint, baseURL: baseURL)
        guard response.errors?.isEmpty ?? true, let entry = response.data?.SaveMediaListEntry, entry.id > 0,
              entry.userId == userID, entry.mediaId == mediaId, entry.status != nil,
              status.map({ $0.rawValue == entry.status }) ?? true,
              progress.map({ $0 == entry.progress }) ?? true else {
            throw AppError.invalidResponse
        }
    }
}

// MARK: - GraphQL request bodies

struct AniListGraphQLBody: Encodable {
    let query: String
}

enum AniListVariable: Encodable {
    case int(Int)
    case string(String)

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let v): try container.encode(v)
        case .string(let v): try container.encode(v)
        }
    }
}

struct AniListGraphQLBodyWithVars: Encodable {
    let query: String
    let variables: [String: AniListVariable]
}

// MARK: - OAuth token exchange bodies

struct AniListTokenExchangeBody: Encodable {
    let grantType: String
    let clientId: String
    let clientSecret: String
    let redirectUri: String
    let code: String

    enum CodingKeys: String, CodingKey {
        case grantType = "grant_type"
        case clientId = "client_id"
        case clientSecret = "client_secret"
        case redirectUri = "redirect_uri"
        case code
    }
}

struct AniListTokenExchangeResponse: Decodable {
    let accessToken: String

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
    }
}

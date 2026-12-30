import Foundation
import CoreModels
import CoreNetworking

struct SimklClient: Sendable {
    let config: SimklConfig
    let http: HTTPClient
    let gate: SimklRequestGate

    init(config: SimklConfig, http: HTTPClient, gate: SimklRequestGate = .shared) {
        self.config = config
        self.http = http
        self.gate = gate
    }

    private var baseURL: URL { config.apiBaseURL }

    func headers(accessToken: String? = nil) -> [String: String] {
        var headers = [
            "Content-Type": "application/json",
            "simkl-api-key": config.clientID ?? ""
        ]
        if let accessToken {
            headers["Authorization"] = "Bearer \(accessToken)"
        }
        return headers
    }

    func send(
        _ endpoint: Endpoint, raw: Bool = false,
        validate: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> (Data, HTTPURLResponse) {
        guard let clientID = config.clientID else { throw AppError.unauthorized }
        var request = endpoint
        for item in [
            URLQueryItem(name: "client_id", value: clientID),
            .init(name: "app-name", value: "Plozz"), .init(name: "app-version", value: "1.0")
        ] where !request.queryItems.contains(where: { $0.name == item.name }) {
            request.queryItems.append(item)
        }
        request.headers["simkl-api-key"] = clientID
        request.headers["User-Agent"] = "Plozz/1.0"
        if request.redirectPolicy == .follow { request.redirectPolicy = .sameOrigin }
        request.redactsURLForLogging = true
        if request.maximumResponseBytes == nil { request.maximumResponseBytes = 64 * 1_024 * 1_024 }
        let prepared = request
        return try await gate.run(clientID: clientID, method: request.method, validate: validate) { [http, baseURL] in
            do {
                if raw { return try await http.sendRaw(prepared, baseURL: baseURL) }
                return try await http.send(prepared, baseURL: baseURL)
            } catch is CancellationError {
                if prepared.reportsUndeliveredRequests { throw AppError.cancelled }
                throw CancellationError()
            }
        }
    }

    private func decode<Value: Decodable>(
        _ type: Value.Type, endpoint: Endpoint,
        validate: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> Value {
        let (data, _) = try await send(endpoint, validate: validate)
        do { return try JSONDecoder.plozz.decode(type, from: data) }
        catch {
            PlozzLog.networking.error("Simkl response could not be decoded")
            throw AppError.decoding
        }
    }

    // MARK: - OAuth (PIN flow)

    func requestDeviceCode() async throws -> SimklDeviceCode {
        let endpoint = Endpoint(
            method: .get,
            path: "/oauth/pin",
            queryItems: [URLQueryItem(name: "client_id", value: config.clientID ?? "")],
            headers: headers(),
            allowsRequestCoalescing: false
        )
        return try await decode(SimklDeviceCode.self, endpoint: endpoint)
    }

    func pollForToken(userCode: String) async throws -> String? {
        let endpoint = Endpoint(
            method: .get,
            path: "/oauth/pin/\(userCode)",
            queryItems: [URLQueryItem(name: "client_id", value: config.clientID ?? "")],
            headers: headers(),
            allowsRequestCoalescing: false
        )
        let (data, _) = try await send(endpoint)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]

        if let token = json["access_token"] as? String {
            return token
        }
        if json["device_code"] != nil {
            throw SimklPINExpiredError()
        }
        return nil
    }

    // MARK: - User

    func userSettings(accessToken: String) async throws -> SimklUserSettings {
        let endpoint = Endpoint(method: .get, path: "/users/settings", headers: headers(accessToken: accessToken))
        return try await decode(SimklUserSettings.self, endpoint: endpoint)
    }

    // MARK: - History (scrobble)

    func historyResponse(
        path: String, query: [URLQueryItem] = [], accessToken: String,
        validate: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> Data {
        guard let clientID = config.clientID, !clientID.isEmpty else { throw AppError.unauthorized }
        var requestHeaders = headers(accessToken: accessToken)
        requestHeaders["User-Agent"] = "Plozz/1.0"
        var endpoint = Endpoint(
            method: .get, path: path,
            queryItems: query + [
                .init(name: "client_id", value: clientID),
                .init(name: "app-name", value: "Plozz"),
                .init(name: "app-version", value: "1.0")
            ],
            headers: requestHeaders
        )
        endpoint.maximumResponseBytes = 64 * 1_024 * 1_024
        let (data, response) = try await send(endpoint, raw: true, validate: validate)
        switch response.statusCode {
        case 200:
            guard data.count <= 64 * 1_024 * 1_024 else { throw TrackerHistoryError.incompleteSnapshot }
            return data
        case 401, 403: throw AppError.unauthorized
        case 429:
            throw AppError.rateLimited(retryAfter: SimklRequestGate.retryAfter(response))
        case 400:
            struct Failure: Decodable { let error: String }
            if let failure = try? JSONDecoder().decode(Failure.self, from: data), failure.error == "max_items" {
                throw SimklHistoryReadError.maxItems
            }
            throw AppError.invalidResponse
        default: throw AppError.invalidResponse
        }
    }

    func addToHistory(
        body: SimklHistoryBody, accessToken: String,
        validate: @escaping @Sendable () async throws -> Void = {}
    ) async throws {
        let endpoint = try Endpoint(method: .post, path: "/sync/history", headers: headers(accessToken: accessToken))
            .jsonBody(body)
        _ = try await gate.mutations.runUnlessCancelled { try await send(endpoint, validate: validate) }
    }

    // MARK: - Watchlist ("plan to watch")

    func planToWatch(
        type: String,
        accessToken: String,
        validate: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> SimklListResponse {
        try await allItems(type: type, status: "plantowatch", accessToken: accessToken, validate: validate)
    }

    func allItems(
        type: String,
        status: String,
        accessToken: String,
        validate: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> SimklListResponse {
        let endpoint = Endpoint(
            method: .get,
            path: "/sync/all-items/\(type)/\(status)",
            queryItems: [
                URLQueryItem(name: "client_id", value: config.clientID ?? "")
            ],
            headers: headers(accessToken: accessToken)
        )
        return try await decode(SimklListResponse.self, endpoint: endpoint, validate: validate)
    }

    func addToList(
        body: SimklListMutationBody,
        accessToken: String,
        validate: @escaping @Sendable () async throws -> Void = {}
    ) async throws {
        let endpoint = try Endpoint(
            method: .post,
            path: "/sync/add-to-list",
            headers: headers(accessToken: accessToken)
        ).jsonBody(body)
        try rejectUnmatched(try await send(endpoint, validate: validate).0)
    }

    func watchlistStatus(
        ids: SimklIDs, type: String, accessToken: String,
        validate: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> SimklWatchlistStatus {
        let endpoint = try Endpoint(
            method: .post,
            path: "/sync/watched",
            headers: headers(accessToken: accessToken)
        ).jsonBody([SimklStatusLookup(ids: ids, type: type)])
        let statuses = try await decode([SimklWatchlistStatus].self, endpoint: endpoint, validate: validate)
        guard statuses.count == 1 else { throw AppError.invalidResponse }
        return statuses[0]
    }

    /// Deletes the title's watch history as well as its list entry.
    func removeFromLibrary(
        body: SimklListMutationBody,
        accessToken: String,
        validate: @escaping @Sendable () async throws -> Void = {}
    ) async throws {
        let endpoint = try Endpoint(
            method: .post,
            path: "/sync/history/remove",
            headers: headers(accessToken: accessToken)
        ).jsonBody(body)
        try rejectUnmatched(try await send(endpoint, validate: validate).0)
    }

    /// Simkl answers 201 even when it matched nothing and changed nothing.
    private func rejectUnmatched(_ data: Data) throws {
        guard let result = try? JSONDecoder().decode(SimklMutationResult.self, from: data) else { return }
        if result.unmatchedCount > 0 { throw AppError.notFound }
    }

    // MARK: - Real-time scrobble

    /// Simkl automatically marks a title watched on stop at 80% progress or higher.
    @discardableResult
    func scrobble(
        action: String, body: SimklScrobbleBody, accessToken: String,
        validate: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> String {
        let endpoint = try Endpoint(
            method: .post,
            path: "/scrobble/\(action)",
            queryItems: [
                URLQueryItem(name: "client_id", value: config.clientID ?? ""),
                URLQueryItem(name: "app-name", value: "Plozz"),
                URLQueryItem(name: "app-version", value: "1.0")
            ],
            headers: headers(accessToken: accessToken)
        ).jsonBody(body)
        let (data, _) = try await gate.mutations.runUnlessCancelled { try await send(endpoint, validate: validate) }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

struct SimklPINExpiredError: Error {}

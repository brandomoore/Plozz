import CoreModels
import CoreNetworking
import CoreTrackerAuth
import Foundation

/// A client is bound to one profile activation and grant, not to a particular access token.
public struct MDBListClient: Sendable {
    @TaskLocal static var validateScope: (@Sendable () async throws -> Void)?

    let listCache = MDBListListCache()
    let mediaCache = MDBListRatingCache<MDBListMediaInfo>(lifetime: 12 * 3600, capacity: 64)
    let stateCache = MDBListRatingCache<MDBListTitleState>(lifetime: 300, capacity: 128)
    private let quota: MDBListQuota
    private let quotaID: String
    let now: @Sendable () -> Date
    var viewer: WatchMutationServerScope?
    var isSupporter: Bool?
    private let http: any HTTPClient
    private let resolveToken: @Sendable () async throws -> String
    private let validateGrant: @Sendable () throws -> Void
    private let didReject: @Sendable (String) async -> Void

    init(
        auth: MDBListAuthService, store: any TrackerTokenStoring,
        coordinator: TrackerTokenCoordinator, identity: String,
        generation: TrackerProfileGeneration, version: UInt64, quota: MDBListQuota, quotaID: String,
        didReject: @escaping @Sendable (String) async -> Void
    ) {
        http = auth.http
        self.quota = quota
        self.quotaID = quotaID
        now = auth.now
        self.didReject = didReject
        validateGrant = {
            guard generation.current == version, store.load()?.stableAccountIdentity == identity
            else { throw CancellationError() }
        }
        resolveToken = {
            do {
                guard let token = try await coordinator.accessToken(store: store, auth: auth),
                      let current = store.load(), current.stableAccountIdentity == identity,
                      token == current.accessToken else { throw CancellationError() }
                return token
            } catch AppError.unauthorized {
                if let current = store.load(), current.stableAccountIdentity == identity, current.isExpired {
                    await didReject(current.accessToken)
                }
                throw AppError.unauthorized
            }
        }
    }

    /// For a single status lookup with an already resolved token, or a fixture.
    init(
        http: any HTTPClient, accessToken: String, quota: MDBListQuota = MDBListQuota(), quotaID: String = UUID().uuidString,
        now: @escaping @Sendable () -> Date = { Date() },
        validateGrant: @escaping @Sendable () throws -> Void = {}
    ) {
        self.http = http
        self.quota = quota
        self.quotaID = quotaID
        self.now = now
        resolveToken = { accessToken }
        self.validateGrant = validateGrant
        didReject = { _ in }
    }

    public func validateConnection() async throws {
        try Task.checkCancellation()
        try validateGrant()
        if let validateScope = Self.validateScope {
            try await validateScope()
            try Task.checkCancellation()
            try validateGrant()
        }
    }

    public func get<T: Decodable & Sendable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        try await decode(Endpoint(path: path, queryItems: query))
    }

    func getPage<T: Decodable & Sendable>(
        _ path: String, query: [URLQueryItem]
    ) async throws -> (value: T, hasMore: Bool?, total: Int?) {
        let (value, response) = try await decodeResponse(T.self, from: Endpoint(path: path, queryItems: query))
        let hasMore: Bool?
        switch response.value(forHTTPHeaderField: "X-Has-More")?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "true", "1": hasMore = true
        case "false", "0": hasMore = false
        case nil: hasMore = nil
        default: throw AppError.invalidResponse
        }
        let total = try response.value(forHTTPHeaderField: "X-Total-Items").map { raw in
            guard let count = Int(raw.trimmingCharacters(in: .whitespaces)), count >= 0
            else { throw AppError.invalidResponse }
            return count
        }
        return (value, hasMore, total)
    }

    public func post<T: Decodable & Sendable>(
        _ path: String, query: [URLQueryItem] = [], body: some Encodable & Sendable
    ) async throws -> T {
        try await decode(Endpoint(method: .post, path: path, queryItems: query).jsonBody(body))
    }

    public func post(_ path: String, query: [URLQueryItem] = [], body: some Encodable & Sendable) async throws {
        _ = try await send(Endpoint(method: .post, path: path, queryItems: query).jsonBody(body))
    }

    private func decode<T: Decodable & Sendable>(_ endpoint: Endpoint) async throws -> T {
        try await decodeResponse(T.self, from: endpoint).value
    }

    private func decodeResponse<T: Decodable & Sendable>(
        _ type: T.Type, from endpoint: Endpoint
    ) async throws -> (value: T, response: HTTPURLResponse) {
        let (data, response) = try await send(endpoint)
        let value: T
        do { value = try JSONDecoder().decode(type, from: data) }
        catch let error as DecodingError {
            HTTPResponseDiagnostics.recordDecodeFailure(error, data: data, response: response)
            throw AppError.decoding
        }
        try await validateConnection()
        return (value, response)
    }

    private func send(_ endpoint: Endpoint) async throws -> (Data, HTTPURLResponse) {
        guard endpoint.path.hasPrefix("/"), !endpoint.path.hasPrefix("//"),
              !endpoint.path.contains("?"), !endpoint.path.contains("#"),
              !endpoint.queryItems.contains(where: { $0.name.lowercased() == "apikey" })
        else { throw AppError.invalidResponse }
        try await validateConnection()
        try await quota.check(quotaID, now: now())
        let token = try await resolveToken()
        var request = endpoint
        request.headers["Authorization"] = "Bearer \(token)"
        request.headers["Accept"] = "application/json"
        request.redirectPolicy = .doNotFollow
        request.allowsAutomaticAddressRetry = false
        request.redactsURLForLogging = true
        request.maximumResponseBytes = 16 * 1024 * 1024
        try await quota.check(quotaID, now: now())
        try await WatchMutationDeliveryAuthorization.check()
        try await validateConnection()
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await http.sendRaw(request, baseURL: MDBListConfig.apiBaseURL)
        } catch {
            if case AppError.rateLimited(let delay) = error { await quota.pause(quotaID, delay: delay, now: now()) }
            try await validateConnection()
            throw error
        }
        await quota.record(response, grant: quotaID, now: now())
        try await validateConnection()
        if response.statusCode == 401 { await didReject(token) }
        if response.statusCode == 403 { throw AppError.accessRestricted }
        try response.validateSuccessStatus()
        return (data, response)
    }
}

/// Grants can share an account's cooldown, but never its cached data.
actor MDBListQuota {
    private var accounts: [String: Int] = [:]
    private var resumeAt: [String: Date] = [:]

    private func key(_ grant: String) -> String {
        accounts[grant].map { "account:\($0)" } ?? grant
    }

    func identify(_ grant: String, account: Int) {
        guard account > 0, accounts[grant] != account else { return }
        accounts[grant] = account
        if let until = resumeAt.removeValue(forKey: grant) {
            resumeAt[key(grant)] = max(until, resumeAt[key(grant)] ?? .distantPast)
        }
    }

    func check(_ grant: String, now: Date) throws {
        if let until = resumeAt[key(grant)], until > now {
            throw AppError.rateLimited(retryAfter: until.timeIntervalSince(now))
        }
    }

    func pause(_ grant: String, delay: TimeInterval?, now: Date) {
        let seconds = delay.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 60
        resumeAt = resumeAt.filter { $0.value > now }
        resumeAt[key(grant)] = max(resumeAt[key(grant)] ?? .distantPast, now.addingTimeInterval(seconds))
    }

    func record(_ response: HTTPURLResponse, grant: String, now: Date) {
        if response.value(forHTTPHeaderField: "X-RateLimit-Remaining").flatMap(Int.init) == 0 {
            let reset = response.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(Double.init)
            pause(grant, delay: reset.map { $0 - now.timeIntervalSince1970 }, now: now)
        }
        if response.statusCode == 429 {
            pause(grant, delay: HTTPDate.retryAfter(response.value(forHTTPHeaderField: "Retry-After"), now: now), now: now)
        }
    }
}

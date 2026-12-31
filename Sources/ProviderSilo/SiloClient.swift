import Foundation
import CoreModels
import CoreNetworking
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

actor SiloClient {
    nonisolated let addressResolver: ServerAddressResolver
    nonisolated var baseURL: URL { addressResolver.current }
    let accountID: String
    let revision: CredentialRevision
    let profileID: String
    private let deviceID: String
    private let loginID: UUID
    private let store: any RotatingCredentialStoring
    private let transport: any HTTPClient
    private var http: ServerAddressHTTPClient {
        ServerAddressHTTPClient(wrapped: transport, resolver: addressResolver)
    }
    private var refresh: Task<SiloCredential, Error>?
    private let now: @Sendable () -> Date
    private let uptime: @Sendable () -> TimeInterval
    private var browseRetryAfter: TimeInterval?
    private let backgroundReadInterval: Duration
    private var lastBackgroundRead: ContinuousClock.Instant?
    static let channelDetailConcurrency = 4
    private var nextChannelDetail = ContinuousClock.now
    private var requestsSent = 0
    private var backgroundRequestsSent = 0
    private var detailRequestsSent = 0
    private var requestSecond: TimeInterval?
    private var requestsInSecond = 0
    private var peakRequestsInSecond = 0

    init(
        context: ProviderResolutionContext, store: any RotatingCredentialStoring, http: any HTTPClient,
        addressProbe: any HTTPClient = URLSessionHTTPClient(session: .plozzDiscovery),
        now: @escaping @Sendable () -> Date = { Date() },
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        backgroundReadInterval: Duration = .milliseconds(200)
    ) throws {
        let credential = try SiloCredential.decode(context.session.accessToken)
        guard context.session.server.provider == .silo,
              context.session.userID == "\(credential.accountID):\(credential.profileID)" else {
            throw AppError.unauthorized
        }
        let resolver = ServerAddressResolver(
            baseURL: context.session.server.baseURL,
            alternatives: context.session.server.alternateConnectionURLs ?? []
        ) { url in
            struct Info: Decodable { let api_major: Int }
            let info = try await addressProbe.decode(
                Info.self, from: SiloAPI.endpoint("/system/info"), baseURL: url
            )
            guard info.api_major == 2 else { throw AppError.invalidResponse }
        }
        addressResolver = resolver
        transport = http
        accountID = context.accountID
        revision = context.credentialRevision
        profileID = credential.profileID
        deviceID = context.session.deviceID
        loginID = credential.loginID
        self.store = store
        self.now = now
        self.backgroundReadInterval = backgroundReadInterval
        self.uptime = uptime
    }

    private nonisolated func currentCredential() throws -> (String, SiloCredential) {
        let raw = try store.credential(accountID: accountID, revision: revision)
        let credential = try SiloCredential.decode(raw)
        guard credential.loginID == loginID, credential.profileID == profileID else {
            throw AppError.unauthorized
        }
        return (raw, credential)
    }

    func validateLogin() throws { _ = try currentCredential() }

    private func profilePINCredential() throws -> (String, SiloCredential) {
        do { return try currentCredential() }
        catch AppError.unauthorized { throw AppError.conflict }
    }

    func verifyProfilePIN(_ pin: String) async throws -> @Sendable () throws -> Void {
        do { _ = try await authorizedCredential() }
        catch AppError.unauthorized {
            // Only a non-replayable refresh for this same login needs pairing.
            guard try profilePINCredential().1.refreshPending == true else { throw AppError.conflict }
            throw AppError.unauthorized
        }
        try Task.checkCancellation()
        let (raw, credential) = try profilePINCredential()
        guard credential.refreshPending != true else { throw AppError.conflict }
        let service = SiloAuthentication(baseURL: baseURL, http: http)
        let proof = try await service.verifyPIN(pin, profileID: profileID, token: credential.accessToken)
        var updated = credential
        updated.profileToken = proof
        let replacement = try updated.encoded()
        return { [store, accountID, revision] in
            do {
                try store.rotateCredential(accountID: accountID, revision: revision, expected: raw, replacement: replacement)
            } catch AppError.unauthorized {
                throw AppError.conflict
            }
        }
    }

    func validateExternalMediaLifetime(_ url: URL, duration: TimeInterval) async throws {
        guard MediaProviderURLIdentity.matchingBaseURL(for: url, among: addressResolver.addresses) != nil else {
            return
        }
        let credential = try await authorizedCredential()
        _ = try currentCredential()
        // External players cannot refresh the native media-element account token.
        // Reserve startup time as well as the entire source timeline.
        guard duration.isFinite, duration > 0,
              credential.expiresAt.timeIntervalSinceNow > duration + 5 * 60 else {
            throw ExternalPlayerError.unsupportedSource
        }
    }

    func authorizedMediaURL(_ url: URL, sessionID: String) async throws -> URL {
        let credential = try await authorizedCredential()
        _ = try currentCredential()
        guard url.user == nil, url.password == nil else { throw AppError.unauthorized }
        guard let base = MediaProviderURLIdentity.matchingBaseURL(for: url, among: addressResolver.addresses),
              let path = MediaProviderURLIdentity.relativeResourcePath(of: url, under: base) else {
            // Distributed nodes retain their issued signed transport. Never
            // send this server's account bearer to another origin.
            return url
        }
        let stream = "/api/v2/stream/\(try SiloAPI.pathComponent(sessionID))"
        let hls = "/api/v2/playback/transcode/\(sessionID)/"
        guard path == stream || path.hasPrefix(stream + "/") || path.hasPrefix(hls),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.fragment == nil else { throw AppError.unauthorized }
        let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard let token = credential.accessToken.addingPercentEncoding(withAllowedCharacters: unreserved) else {
            throw AppError.unauthorized
        }
        // Preserve the exact signed query bytes; only the account-token slot is
        // replaced. The immutable issued session keeps the chosen Silo profile.
        var fields = (components.percentEncodedQuery ?? "").split(separator: "&").map(String.init)
        fields.removeAll {
            guard let name = $0.split(separator: "=", maxSplits: 1).first else { return false }
            return String(name).removingPercentEncoding?.lowercased() == "token"
        }
        fields.append("token=" + token)
        components.percentEncodedQuery = fields.joined(separator: "&")
        guard let authorized = components.url else { throw AppError.invalidResponse }
        return authorized
    }

    func downloadHeaders(deviceID: String) async throws -> [String: String] {
        let credential = try await authorizedCredential()
        _ = try currentCredential()
        var headers = [
            "Authorization": "Bearer \(credential.accessToken)",
            "X-Profile-Id": credential.profileID
        ]
        SiloAPI.identifyDevice(in: &headers, deviceID: deviceID)
        if let proof = credential.profileToken { headers["X-Profile-Token"] = proof }
        return headers
    }

    private func authorizedCredential(rejectedToken: String? = nil) async throws -> SiloCredential {
        if let refresh { return try await refresh.value }
        let (raw, credential) = try currentCredential()
        guard credential.refreshPending != true else { throw AppError.unauthorized }
        if let retryAt = credential.refreshRetryAt {
            let remaining = retryAt.timeIntervalSince(now())
            if remaining > 0 { throw AppError.rateLimited(retryAfter: remaining) }
        }
        if let rejectedToken, credential.accessToken != rejectedToken { return credential }
        guard rejectedToken != nil || credential.expiresAt.timeIntervalSinceNow < 60 else { return credential }
        var pending = credential
        pending.refreshPending = true
        let pendingRaw = try pending.encoded()
        try store.rotateCredential(accountID: accountID, revision: revision, expected: raw, replacement: pendingRaw)
        let task = Task { [http, baseURL, store, accountID, revision, now] in
            struct Body: Encodable { let refresh_token: String }
            struct Refreshed: Decodable {
                let access_token: String
                let refresh_token: String
                let expires_in: Int
            }
            var endpoint = try SiloAPI.endpoint("/auth/refresh", method: .post)
                .jsonBody(Body(refresh_token: credential.refreshToken))
            endpoint.reportsUndeliveredRequests = true
            // A refresh rotates credentials; never replay an uncertain exchange.
            let result: Refreshed
            do {
                let route: ResponseDecodingDiagnostic.Route = SearchDiagnosticJournal.currentSource == nil
                    ? HTTPResponseDiagnostics.route : .searchAuthentication
                result = try await HTTPResponseDiagnostics.$route.withValue(route) {
                    let (data, response) = try await http.sendRaw(endpoint, baseURL: baseURL)
                    if let delay = Self.refreshRefusalDelay(response, data: data, now: now()) {
                        HTTPResponseDiagnostics.recordHTTPFailure(status: response.statusCode)
                        var retained = credential
                        retained.refreshRetryAt = now().addingTimeInterval(delay)
                        try store.rotateCredential(accountID: accountID, revision: revision,
                                                   expected: pendingRaw, replacement: retained.encoded())
                        throw AppError.rateLimited(retryAfter: delay)
                    }
                    try response.validateSuccessStatus()
                    do { return try JSONDecoder().decode(Refreshed.self, from: data) }
                    catch {
                        HTTPResponseDiagnostics.recordDecodeFailure(error, data: data, response: response)
                        throw AppError.decoding
                    }
                }
            } catch let failure as HTTPRequestNotSentError {
                try store.rotateCredential(
                    accountID: accountID, revision: revision, expected: pendingRaw, replacement: raw
                )
                PlozzLog.auth.info("Silo refresh was not transmitted; retained the login for a later retry.")
                throw failure.underlying
            }
            guard !result.access_token.isEmpty, !result.refresh_token.isEmpty, result.expires_in > 0 else {
                throw AppError.invalidResponse
            }
            var updated = credential
            updated.accessToken = result.access_token
            updated.refreshToken = result.refresh_token
            updated.expiresAt = Date().addingTimeInterval(TimeInterval(result.expires_in))
            updated.refreshPending = false
            updated.refreshRetryAt = nil
            try store.rotateCredential(accountID: accountID, revision: revision,
                                       expected: pendingRaw, replacement: updated.encoded())
            return updated
        }
        refresh = task
        defer { refresh = nil }
        return try await task.value
    }

    private static func refreshRefusalDelay(_ response: HTTPURLResponse, data: Data, now: Date) -> TimeInterval? {
        // Only these Silo refusals guarantee the login remains valid. A generic proxy 503 does not.
        struct Problem: Decodable { let type: String }
        guard response.statusCode == 503, let problem = try? JSONDecoder().decode(Problem.self, from: data),
              problem.type == "https://siloserver.org/docs/api/v2/problems/provider_unavailable" ||
                problem.type == "https://siloserver.org/docs/api/v2/problems/dependency_unavailable" else { return nil }
        let serverDate = response.value(forHTTPHeaderField: "Date").flatMap(HTTPDate.parse) ?? now
        return max(1, HTTPDate.retryAfter(response.value(forHTTPHeaderField: "Retry-After"), now: serverDate) ?? 60)
    }

    func request<T: Decodable & Sendable>(
        _ path: String, method: HTTPMethod = .get, query: [URLQueryItem] = [], body: Data? = nil,
        deviceID: String? = nil
    ) async throws -> T {
        let route: ResponseDecodingDiagnostic.Route
        if SearchDiagnosticJournal.currentSource != nil {
            switch path {
            case "/user/libraries": route = .searchLibraries
            case "/catalog": route = .searchCatalog
            default: route = .search
            }
        } else {
            route = HTTPResponseDiagnostics.route
        }
        return try await HTTPResponseDiagnostics.$route.withValue(route) {
            let (data, response) = try await send(path, method: method, query: query, body: body, deviceID: deviceID)
            do { return try JSONDecoder().decode(T.self, from: data) }
            catch {
                HTTPResponseDiagnostics.recordDecodeFailure(error, data: data, response: response)
                PlozzLog.networking.error("Silo response did not match \(String(describing: T.self))")
                throw AppError.decoding
            }
        }
    }

    @discardableResult
    func send(
        _ path: String, method: HTTPMethod = .get, query: [URLQueryItem] = [], body: Data? = nil,
        deviceID: String? = nil, isCurrent: (@MainActor @Sendable () -> Bool)? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        _ = try currentCredential()
        try checkBrowseCooldown(path)
        let credential = try await authorizedCredential()
        _ = try currentCredential()
        var endpoint = SiloAPI.endpoint(path, method: method, query: query, token: credential.accessToken,
                                        profileID: credential.profileID, profileToken: credential.profileToken)
        endpoint.body = body
        if path.hasPrefix("/requests/") {
            endpoint.headers["Cache-Control"] = "no-cache"
            endpoint.redactsURLForLogging = true
        }
        if path == "/playback/start" {
            let version = AppVersionIdentity.current
            SiloAPI.identifyDevice(in: &endpoint.headers, deviceID: self.deviceID)
            endpoint.headers["X-Silo-Client"] = "Plozz"
            endpoint.headers["X-Silo-Client-Version"] = version.marketingVersion
            endpoint.headers["X-Silo-Client-Build"] = version.build
        } else if let deviceID {
            SiloAPI.identifyDevice(in: &endpoint.headers, deviceID: deviceID)
        }
        if body != nil { endpoint.headers["Content-Type"] = "application/json" }
        var result = try await transmit(endpoint, path: path, allowsTokenRefresh: method == .get, isCurrent: isCurrent)
        if method == .get, result.1.statusCode == 401 {
            try Task.checkCancellation()
            _ = try currentCredential()
            try checkBrowseCooldown(path)
            let refreshed = try await authorizedCredential(rejectedToken: credential.accessToken)
            endpoint.headers["Authorization"] = "Bearer \(refreshed.accessToken)"
            result = try await transmit(endpoint, path: path)
        }
        try Task.checkCancellation()
        _ = try currentCredential()
        return result
    }

    /// Check scope after address resolution. Even a same-origin redirect could
    /// otherwise replay Silo's non-retryable create operation.
    private struct SiloRequestDelivery: HTTPClient {
        let client: SiloClient
        let isCurrent: @MainActor @Sendable () -> Bool

        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            guard await isCurrent() else { throw CancellationError() }
            try Task.checkCancellation()
            _ = try client.currentCredential()
            var request = endpoint
            request.redirectPolicy = .doNotFollow
            request.allowsAutomaticAddressRetry = false
            return try await client.transport.sendRaw(request, baseURL: baseURL)
        }
    }

    private func transmit(
        _ endpoint: Endpoint, path: String, allowsTokenRefresh: Bool = false,
        isCurrent: (@MainActor @Sendable () -> Bool)? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        try checkBrowseCooldown(path)
        try await admitBackgroundRead(method: endpoint.method)
        if endpoint.method != .get { try await WatchMutationDeliveryAuthorization.check() }
        try Task.checkCancellation()
        _ = try currentCredential()
        try checkBrowseCooldown(path)
        recordRequest(path)
        let result: (Data, HTTPURLResponse)
        do {
            if let isCurrent {
                let delivery = SiloRequestDelivery(client: self, isCurrent: isCurrent)
                result = try await ServerAddressHTTPClient(wrapped: delivery, resolver: addressResolver)
                    .sendRaw(endpoint, baseURL: baseURL)
            } else {
                result = try await http.sendRaw(endpoint, baseURL: baseURL)
            }
        } catch AppError.rateLimited(let delay) {
            recordBrowseCooldown(delay, path: path)
            throw AppError.rateLimited(retryAfter: delay)
        }

        if result.1.statusCode == 401, allowsTokenRefresh { return result }
        if !(200...299).contains(result.1.statusCode) {
            HTTPResponseDiagnostics.recordHTTPFailure(status: result.1.statusCode)
            let operation = path.hasPrefix("/requests/detail/") ? "requests/detail"
                : path.hasPrefix("/catalog/items/") ? "catalog/item"
                : path.hasPrefix("/playback/") && path != "/playback/start" && path != "/playback/capabilities"
                    ? "playback/session" : path
            struct Problem: Decodable {
                struct Field: Decodable { let location: String; let code: String }
                let type: String?
                let errors: [Field]?
            }
            let problem = try? JSONDecoder().decode(Problem.self, from: result.0)
            let code = problem?.type.flatMap { URL(string: $0)?.lastPathComponent }
            let safeCode = code.flatMap { value -> String? in
                guard value.count <= 80, value.utf8.allSatisfy({
                    (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
                }) else { return nil }
                return value
            } ?? "unclassified"
            let fields = (problem?.errors ?? []).prefix(6).compactMap { field -> String? in
                let value = field.location + ":" + field.code
                guard value.count <= 180, value.utf8.allSatisfy({
                    (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                        || [UInt8(45), 46, 58, 91, 93, 95].contains($0)
                }) else { return nil }
                return value
            }.joined(separator: ",")
            HandoffDiagnostics.emit("silo api rejected operation=\(operation) status=\(result.1.statusCode) problem=\(safeCode) fields=\(fields)")
            if (path == "/catalog/filters/search" || path == "/catalog/query"),
               result.1.statusCode == 405 || result.1.statusCode == 501 {
                throw AppError.notFound
            }
            // A server can lack just this facet rather than the whole route.
            if path == "/catalog/filters/search", result.1.statusCode == 422,
               problem?.errors?.count == 1, problem?.errors?.first?.location == "query.facet",
               problem?.errors?.first?.code == "invalid_enum" {
                throw AppError.notFound
            }
            if result.1.statusCode == 403,
               problem?.type == "https://siloserver.org/docs/api/v2/problems/profile_verification_required" {
                throw AppError.profilePINRequired(accountID: accountID, revision: revision)
            }
            if result.1.statusCode == 429 {
                let limit = result.1.value(forHTTPHeaderField: "X-RateLimit-Limit").flatMap(Int.init).map(String.init) ?? "unknown"
                HandoffDiagnostics.emit("silo api pressure sent=\(requestsSent) background=\(backgroundRequestsSent) details=\(detailRequestsSent) peakSecond=\(peakRequestsInSecond) advertisedLimit=\(limit)")
            }
        }
        switch result.1.statusCode {
        case 200...299: break
        case 401, 403: throw AppError.unauthorized
        case 404: throw AppError.notFound
        case 409, 412: throw AppError.conflict
        case 429:
            let serverDate = result.1.value(forHTTPHeaderField: "Date").flatMap(HTTPDate.parse) ?? now()
            let delay = HTTPDate.retryAfter(result.1.value(forHTTPHeaderField: "Retry-After"), now: serverDate)
            recordBrowseCooldown(delay, path: path)
            throw AppError.rateLimited(retryAfter: delay)
        default: throw AppError.invalidResponse
        }
        return result
    }

    func channelDetail(id: String, libraryID: String) async throws -> SiloChannelDetail {
        // A full LAN scan can exceed 100 reads/s. Allow one worker window of burst credit
        // so scheduler jitter doesn't add a delay to every file in a large library.
        let interval = Duration.microseconds(10_500)
        while nextChannelDetail > .now {
            try await Task.sleep(until: nextChannelDetail, clock: .continuous)
        }
        try Task.checkCancellation()
        let earliest = ContinuousClock.now - interval * (Self.channelDetailConcurrency - 1)
        nextChannelDetail = max(earliest, nextChannelDetail) + interval
        return try await request(
            "/catalog/items/\(try SiloAPI.pathComponent(id))", query: [.init(name: "library_id", value: libraryID)]
        )
    }

    private func admitBackgroundRead(method: HTTPMethod) async throws {
        guard method == .get, IdentityEnrichment.isBackgroundScan else { return }
        // Recheck after each suspension: queued readers must not wake as a burst.
        // Interactive requests never join this background-only gate.
        while let lastBackgroundRead {
            let deadline = lastBackgroundRead.advanced(by: backgroundReadInterval)
            guard deadline > .now else { break }
            try await Task.sleep(until: deadline, clock: .continuous)
        }
        try Task.checkCancellation()
        lastBackgroundRead = .now
    }

    private func recordRequest(_ path: String) {
        requestsSent = min(requestsSent + 1, 1_000_000_000)
        if IdentityEnrichment.isBackgroundScan {
            backgroundRequestsSent = min(backgroundRequestsSent + 1, 1_000_000_000)
        }
        if path.hasPrefix("/catalog/items/") {
            detailRequestsSent = min(detailRequestsSent + 1, 1_000_000_000)
        }
        let second = floor(uptime())
        if requestSecond != second {
            requestSecond = second
            requestsInSecond = 0
        }
        requestsInSecond = min(requestsInSecond + 1, 1_000_000_000)
        peakRequestsInSecond = max(peakRequestsInSecond, requestsInSecond)
    }

    private func checkBrowseCooldown(_ path: String) throws {
        // A catalog quota must not prevent an active player from reporting or stopping.
        guard !path.hasPrefix("/playback/"), let deadline = browseRetryAfter else { return }
        let remaining = deadline - uptime()
        guard remaining > 0 else {
            browseRetryAfter = nil
            return
        }
        throw AppError.rateLimited(retryAfter: remaining)
    }

    private func recordBrowseCooldown(_ delay: TimeInterval?, path: String) {
        // POST /requests also returns 429 for the viewer's request quota,
        // which is independent of the library's browsing budget.
        guard path != "/requests", !path.hasPrefix("/playback/") else { return }
        let delay = delay.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 60
        browseRetryAfter = max(browseRetryAfter ?? 0, uptime() + max(1, delay))
        PlozzLog.networking.info("Silo browsing paused after a rate limit.")
    }
}

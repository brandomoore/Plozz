import Foundation
import CoreModels
import CoreNetworking

public struct PlexPinChallenge: Hashable, Sendable {
    public var id: Int
    public var code: String

    public init(id: Int, code: String) {
        self.id = id
        self.code = code
    }
}

public enum PlexPinError: Error, Equatable, Sendable {
    case rateLimited(retryAfter: TimeInterval?)

    public var userMessage: LocalizedStringResource {
        switch self {
        case .rateLimited:
            LocalizedStringResource(
                "error.plex.rateLimited",
                defaultValue: "Plex is temporarily limiting sign-in attempts. Wait a minute and try again.",
                comment: "Shown when plex.tv throttles repeated sign-in attempts."
            )
        }
    }
}

public struct PlexAuthClient: Sendable {
    public static let plexTVBaseURL = URL(string: "https://plex.tv")!

    private let deviceProfile: PlexDeviceProfile
    private let http: HTTPClient
    private let probeHTTP: HTTPClient
    private let baseURL: URL

    public init(
        deviceProfile: PlexDeviceProfile,
        http: HTTPClient = URLSessionHTTPClient(),
        probeHTTP: HTTPClient = URLSessionHTTPClient(session: .plozzDiscovery),
        baseURL: URL = PlexAuthClient.plexTVBaseURL
    ) {
        self.deviceProfile = deviceProfile
        self.http = http
        self.probeHTTP = probeHTTP
        self.baseURL = baseURL
    }

    public func authorizationURL(for pin: PlexPinChallenge) -> URL {
        var fragmentQuery = URLComponents()
        fragmentQuery.queryItems = [
            URLQueryItem(name: "clientID", value: deviceProfile.clientIdentifier),
            URLQueryItem(name: "code", value: pin.code),
            URLQueryItem(name: "context[device][product]", value: deviceProfile.product)
        ]

        var components = URLComponents()
        components.scheme = "https"
        components.host = "app.plex.tv"
        components.path = "/auth"
        components.percentEncodedFragment = "?\(fragmentQuery.percentEncodedQuery!)"
        return components.url!
    }

    // MARK: PIN flow

    /// Plex's hosted authorization page requires a strong challenge; plex.tv/link uses the
    /// short code from a weak challenge.
    public func createPin(strong: Bool = false) async throws -> PlexPinChallenge {
        let endpoint = Endpoint(
            method: .post,
            path: "/api/v2/pins",
            queryItems: strong ? [URLQueryItem(name: "strong", value: "true")] : [],
            headers: deviceProfile.headers()
        )
        let dto = try await pinDTO(from: endpoint)
        return PlexPinChallenge(id: dto.id, code: dto.code)
    }

    public func pollPin(id: Int) async throws -> PlexPinFlow.Outcome {
        let endpoint = Endpoint(path: "/api/v2/pins/\(id)", headers: deviceProfile.headers())
        let dto = try await pinDTO(from: endpoint)
        return PlexPinFlow.evaluate(pin: dto)
    }

    private func pinDTO(from endpoint: Endpoint) async throws -> PlexPinDTO {
        let (data, response) = try await http.sendRaw(endpoint, baseURL: baseURL)
        switch response.statusCode {
        case 200...299:
            do {
                return try JSONDecoder.plozz.decode(PlexPinDTO.self, from: data)
            } catch {
                throw AppError.decoding
            }
        case 401, 403:
            throw AppError.unauthorized
        case 404:
            throw AppError.notFound
        case 409:
            throw AppError.conflict
        case 429:
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After")
                .flatMap(TimeInterval.init)
            throw PlexPinError.rateLimited(retryAfter: retryAfter)
        default:
            throw AppError.invalidResponse
        }
    }

    // MARK: Account + servers

    public func user(authToken: String) async throws -> (id: String, userName: String, avatarURL: URL?) {
        let endpoint = Endpoint(path: "/api/v2/user", headers: deviceProfile.headers(token: authToken))
        let dto = try await http.decode(PlexUserDTO.self, from: endpoint, baseURL: baseURL)
        let id = dto.uuid ?? dto.id.map(String.init) ?? "plex-user"
        let name = dto.title ?? dto.username ?? "Plex"
        let avatarURL = dto.thumb.flatMap { thumb in
            URL(string: thumb, relativeTo: baseURL)?.absoluteURL
        }
        return (id, name, avatarURL)
    }

    public func servers(authToken: String) async throws -> [PlexServerCandidate] {
        let resources = try await serverResources(authToken: authToken)
        let servers = resources.filter { $0.provides?.contains("server") == true }

        return await withTaskGroup(of: PlexServerCandidate?.self) { group in
            for resource in servers {
                group.addTask {
                    await self.resolveServer(resource, authToken: authToken)
                }
            }
            var candidates: [PlexServerCandidate] = []
            for await candidate in group {
                if let candidate { candidates.append(candidate) }
            }
            return candidates
        }
    }

    public func serverAccessToken(forServerID serverID: String, authToken: String) async throws -> String? {
        guard !serverID.isEmpty, !authToken.isEmpty else { throw AppError.unauthorized }
        try Task.checkCancellation()
        let resources = try await serverResources(authToken: authToken)
        try Task.checkCancellation()
        guard let resource = resources.first(where: { $0.clientIdentifier == serverID }) else { return nil }
        guard resource.provides?.contains("server") == true else { throw AppError.invalidResponse }
        let token = resource.accessToken ?? authToken
        guard !token.isEmpty else { throw AppError.invalidResponse }
        return token
    }

    private func serverResources(authToken: String) async throws -> [PlexResourceDTO] {
        let endpoint = Endpoint(
            path: "/api/v2/resources",
            queryItems: [
                URLQueryItem(name: "includeHttps", value: "1"),
                URLQueryItem(name: "includeRelay", value: "1")
            ],
            headers: deviceProfile.headers(token: authToken)
        )
        return try await http.decode([PlexResourceDTO].self, from: endpoint, baseURL: baseURL)
    }

    public func connectionURLs(forServerID serverID: String, authToken: String) async throws -> [URL] {
        try await servers(authToken: authToken)
            .first { $0.id == serverID }?
            .connectionURLs ?? []
    }

    private func resolveServer(_ resource: PlexResourceDTO, authToken: String) async -> PlexServerCandidate? {
        guard let id = resource.clientIdentifier else { return nil }
        let ranked = PlexConnectionSelector.ranked(from: resource.connections ?? [])
        guard !ranked.isEmpty else { return nil }
        let token = resource.accessToken ?? authToken
        let reachable = await firstReachable(among: ranked, token: token)
        let ordered: [URL]
        if let reachable {
            ordered = [reachable] + ranked.filter { $0 != reachable }
        } else {
            ordered = ranked
        }
        return PlexServerCandidate(
            id: id,
            name: resource.name ?? ordered.first?.host ?? "Plex Server",
            connectionURLs: ordered,
            accessToken: token,
            isOwned: resource.owned ?? false
        )
    }

    private func firstReachable(among urls: [URL], token: String) async -> URL? {
        await withTaskGroup(of: (Int, Bool).self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask {
                    let endpoint = Endpoint(path: "/identity", headers: self.deviceProfile.headers(token: token))
                    do {
                        _ = try await self.probeHTTP.send(endpoint, baseURL: url)
                        return (index, true)
                    } catch {
                        return (index, false)
                    }
                }
            }
            var bestReachable: Int?
            for await (index, reachable) in group where reachable {
                bestReachable = min(bestReachable ?? index, index)
            }
            return bestReachable.map { urls[$0] }
        }
    }

    // MARK: Home users ("Who's watching?")

    public func homeUsers(authToken: String) async throws -> [PlexHomeUser] {
        var endpoint = Endpoint(
            path: "/api/v2/home/users",
            headers: deviceProfile.headers(token: authToken)
        )
        endpoint.reportsServerTrustFailures = true
        let dto = try await http.decode(PlexHomeUsersDTO.self, from: endpoint, baseURL: baseURL)
        return try dto.users.map { user -> PlexHomeUser in
            // Dropping malformed Home users can make the roster look empty and
            // authorize an owner-only sign-in.
            guard let id = user.uuid ?? user.id.map(String.init), !id.isEmpty else { throw AppError.invalidResponse }
            if user.protected == nil {
                PlozzLog.auth.error("Plex Home-user metadata omitted PIN protection; leaving its requirement unknown")
            }
            return PlexHomeUser(
                id: id,
                name: user.title ?? user.username ?? "Plex User",
                requiresPIN: user.protected ?? false,
                isAdmin: user.admin ?? false,
                isRestricted: user.restricted ?? false,
                avatarURL: user.thumb.flatMap { URL(string: $0, relativeTo: baseURL)?.absoluteURL },
                pinRequirementVerified: user.protected != nil
            )
        }
    }

    /// A PIN-less switch can succeed under owner authorization even when the user's PIN remains
    /// set.
    public func switchHomeUser(uuid: String, pin: String?, authToken: String) async throws -> String {
        var queryItems: [URLQueryItem] = []
        if let pin, !pin.isEmpty {
            queryItems.append(URLQueryItem(name: "pin", value: pin))
        }
        var endpoint = Endpoint(
            method: .post,
            path: "/api/v2/home/users/\(uuid)/switch",
            queryItems: queryItems,
            headers: deviceProfile.headers(token: authToken)
        )
        endpoint.redactsURLForLogging = true
        endpoint.reportsServerTrustFailures = true
        let dto = try await http.decode(PlexHomeSwitchDTO.self, from: endpoint, baseURL: baseURL)
        guard let token = dto.authToken ?? dto.authenticationToken, !token.isEmpty else {
            throw AppError.unauthorized
        }
        return token
    }
}

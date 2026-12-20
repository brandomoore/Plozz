import CoreModels
import CoreNetworking
import CoreTrackerAuth
import Foundation

struct MDBListDeviceCode: Decodable, Sendable {
    let deviceCode: String
    let userCode: String
    let verificationURL: String
    let expiresIn: TimeInterval
    let interval: TimeInterval

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code", userCode = "user_code", verificationURL = "verification_uri"
        case expiresIn = "expires_in", interval
    }

    var verificationURLComplete: URL? {
        var parts = URLComponents(string: verificationURL)
        parts?.queryItems = [URLQueryItem(name: "user_code", value: userCode)]
        return parts?.url
    }
}

enum MDBListAuthorizationError: Error {
    case pending, slowDown, denied, invalidClient, insufficientScope
}

struct MDBListAuthService: TrackerTokenRefreshing {
    let config: MDBListConfig
    let http: any HTTPClient
    var now: @Sendable () -> Date = { Date() }
    var sleep: @Sendable (TimeInterval) async throws -> Void = {
        try await Task.sleep(for: .seconds($0))
    }

    func beginDeviceCode() async throws -> MDBListDeviceCode {
        guard let clientID = config.deviceClientID else { throw MDBListAuthorizationError.invalidClient }
        let data = try await form("/oauth/device-authorization/", ["client_id": clientID, "scope": "write"])
        let code = try JSONDecoder().decode(MDBListDeviceCode.self, from: data)
        guard !code.deviceCode.isEmpty, !code.userCode.isEmpty,
              code.verificationURL == "https://mdblist.com/oauth/device/",
              code.expiresIn.isFinite, code.expiresIn > 0, code.expiresIn <= 86_400,
              code.interval.isFinite, code.interval > 0 else { throw AppError.invalidResponse }
        return code
    }

    func awaitToken(for code: MDBListDeviceCode, expiresAt: Date) async throws -> TrackerTokens {
        guard let clientID = config.deviceClientID else { throw MDBListAuthorizationError.invalidClient }
        var delay = max(1, code.interval)
        while now() < expiresAt {
            try Task.checkCancellation()
            try await sleep(min(delay, max(0, expiresAt.timeIntervalSince(now()))))
            try Task.checkCancellation()
            guard now() < expiresAt else { break }
            do {
                return try await token(clientID, [
                    "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                    "device_code": code.deviceCode,
                ])
            } catch MDBListAuthorizationError.pending {
                continue
            } catch MDBListAuthorizationError.slowDown {
                delay += 5
            } catch AppError.serverUnreachable, AppError.cancelled {
                // A suspended browser handoff can cancel just the HTTP request.
                // Explicit cancellation and profile retirement cancel the owning task.
                try Task.checkCancellation()
                delay = max(delay, min(30, delay * 2))
            } catch AppError.rateLimited(let retryAfter) {
                delay = max(delay + 5, retryAfter ?? 0)
            }
        }
        throw AppError.quickConnectExpired
    }

    func exchange(code: String, verifier: String) async throws -> TrackerTokens {
        guard let clientID = config.pkceClientID else { throw MDBListAuthorizationError.invalidClient }
        return try await token(clientID, [
            "grant_type": "authorization_code", "code": code, "code_verifier": verifier,
            "redirect_uri": MDBListConfig.redirectURI.absoluteString,
        ])
    }

    func refreshGrant(_ tokens: TrackerTokens) async throws -> TrackerTokens {
        guard let clientID = tokens.clientID else { return try await refresh(tokens.refreshToken) }
        return try await refresh(tokens.refreshToken, clientID: clientID)
    }

    func refresh(_ refreshToken: String) async throws -> TrackerTokens {
        // A bare token is usable only if the issuing registration is unambiguous.
        let clients = Set([config.deviceClientID, config.pkceClientID].compactMap { $0 })
        guard clients.count == 1, let clientID = clients.first else { throw MDBListAuthorizationError.invalidClient }
        return try await refresh(refreshToken, clientID: clientID)
    }

    private func refresh(_ refreshToken: String, clientID: String) async throws -> TrackerTokens {
        try await token(clientID, ["grant_type": "refresh_token", "refresh_token": refreshToken])
    }

    func revoke(_ tokens: TrackerTokens) async throws {
        guard let clientID = tokens.clientID else { throw MDBListAuthorizationError.invalidClient }
        _ = try await form("/oauth/revoke_token/", [
            "token": tokens.refreshToken, "token_type_hint": "refresh_token", "client_id": clientID,
        ])
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let refreshToken: String
        let tokenType: String
        let expiresIn: TimeInterval
        let scope: String?
    }

    private func token(_ clientID: String, _ fields: [String: String]) async throws -> TrackerTokens {
        var fields = fields
        fields["client_id"] = clientID
        let data = try await form("/oauth/token/", fields)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let reply = try decoder.decode(TokenResponse.self, from: data)
        guard !reply.accessToken.isEmpty, !reply.refreshToken.isEmpty,
              reply.accessToken.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              reply.expiresIn.isFinite, reply.expiresIn > 0, reply.tokenType.lowercased() == "bearer"
        else { throw AppError.invalidResponse }
        if let scope = reply.scope, !scope.split(separator: " ").contains("write") {
            throw MDBListAuthorizationError.insufficientScope
        }
        return TrackerTokens(
            accessToken: reply.accessToken, refreshToken: reply.refreshToken,
            expiresAt: now().addingTimeInterval(reply.expiresIn), clientID: clientID
        )
    }

    private func form(_ path: String, _ fields: [String: String]) async throws -> Data {
        // URLQueryItem leaves literal "+" untouched, but HTML forms interpret it as a space.
        let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let body = try fields.sorted(by: { $0.key < $1.key }).map { key, value in
            guard let encoded = value.addingPercentEncoding(withAllowedCharacters: unreserved)
            else { throw AppError.invalidResponse }
            return "\(key)=\(encoded)"
        }.joined(separator: "&")
        var endpoint = Endpoint(
            method: .post, path: path,
            headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
            body: Data(body.utf8), redirectPolicy: .doNotFollow, allowsAutomaticAddressRetry: false
        )
        endpoint.redactsURLForLogging = true
        endpoint.maximumResponseBytes = 64 * 1024
        endpoint.reportsUndeliveredRequests = fields["grant_type"] == "refresh_token"
        try Task.checkCancellation()
        let (data, response) = try await http.sendRaw(endpoint, baseURL: MDBListConfig.apiBaseURL)
        try Task.checkCancellation()
        if response.statusCode == 400 || response.statusCode == 401 {
            struct Failure: Decodable { let error: String }
            switch try? JSONDecoder().decode(Failure.self, from: data).error {
            case "authorization_pending": throw MDBListAuthorizationError.pending
            case "slow_down": throw MDBListAuthorizationError.slowDown
            case "access_denied": throw MDBListAuthorizationError.denied
            case "expired_token": throw AppError.quickConnectExpired
            case "invalid_client": throw MDBListAuthorizationError.invalidClient
            case "invalid_grant": throw AppError.unauthorized
            default: break
            }
        }
        try response.validateSuccessStatus()
        return data
    }
}

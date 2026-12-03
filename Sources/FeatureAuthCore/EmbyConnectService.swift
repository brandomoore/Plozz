import CoreModels
import CoreNetworking
import Foundation
import ProviderJellyfin

/// Connect credentials are used only for discovery. The rest of Plozz signs
/// in as the linked local user, with that server's own access token.
public struct EmbyConnectService: Sendable {
    public static let approvalURL = URL(string: "https://emby.media/pin")!
    private static let connectURL = URL(string: "https://connect.emby.media/service")!
    private let http: any HTTPClient
    private let profile: JellyfinDeviceProfile

    public init(deviceID: String, http: (any HTTPClient)? = nil) {
        self.http = http ?? URLSessionHTTPClient(session: .plozzSignIn)
        #if os(tvOS)
        let device = "Apple TV"
        #else
        let device = "Plozz"
        #endif
        profile = JellyfinDeviceProfile(device: device, deviceID: deviceID, version: AppVersionIdentity.current.marketingVersion)
    }

    struct PIN: Decodable, Sendable {
        let Pin: String
        let DeviceId: String
        let IsConfirmed: Bool
        let IsExpired: Bool
    }

    private struct Login: Decodable { let UserId, AccessToken: String }
    private struct Listing: Decodable {
        let SystemId, Name, AccessKey: String
        let Url, LocalAddress, LocalAddres: String?
    }

    struct Server: Identifiable, Sendable {
        let id, name, connectUserID, accessKey: String
        let addresses: [URL]
    }

    enum Failure: Error { case noUsableAddress }

    func begin() async throws -> PIN {
        // Scope approval to this attempt, not another window or a cancelled PIN.
        let id = UUID().uuidString
        let pin: PIN = try await request("pin", form: ["deviceId": id])
        guard pin.DeviceId == id, !pin.Pin.isEmpty, !pin.IsExpired else { throw AppError.invalidResponse }
        return pin
    }

    func linkedServers(ifApproved pin: PIN) async throws -> [Server]? {
        let fields = ["deviceId": pin.DeviceId, "pin": pin.Pin]
        let state: PIN = try await request("pin", query: fields)
        guard state.DeviceId == pin.DeviceId, state.Pin == pin.Pin else { throw AppError.invalidResponse }
        guard !state.IsExpired else { throw AppError.quickConnectExpired }
        guard state.IsConfirmed else { return nil }
        try Task.checkCancellation()
        let login: Login = try await request("pin/authenticate", form: fields)
        guard !login.UserId.isEmpty, !login.AccessToken.isEmpty else { throw AppError.invalidResponse }
        let listings: [Listing] = try await request("servers", query: ["userId": login.UserId],
                                                    headers: ["X-Connect-UserToken": login.AccessToken])
        var seen = Set<String>()
        return try listings.compactMap { server in
            guard !server.SystemId.isEmpty, !server.AccessKey.isEmpty else { throw AppError.invalidResponse }
            guard seen.insert(server.SystemId).inserted else { return nil }
            let addresses = [server.LocalAddress ?? server.LocalAddres, server.Url].compactMap { raw -> URL? in
                guard let raw, let url = URL(string: raw), JellyfinClient.permitsEmbyConnectCredentials(at: url) else { return nil }
                return url.lastPathComponent.lowercased() == "emby" ? url : url.appendingPathComponent("emby")
            }
            return Server(id: server.SystemId, name: server.Name, connectUserID: login.UserId,
                          accessKey: server.AccessKey, addresses: addresses)
        }
    }

    func signIn(to server: Server, alternateAddresses: [URL] = []) async throws -> UserSession {
        var failure: Error = AppError.serverUnreachable
        var mismatched = Set<URL>()
        let candidates = (server.addresses + alternateAddresses.filter { !server.addresses.contains($0) })
            .filter { JellyfinClient.permitsEmbyConnectCredentials(at: $0) }
        guard !candidates.isEmpty else { throw Failure.noUsableAddress }
        for address in candidates {
            try Task.checkCancellation()
            do {
                try await JellyfinClient.verifyAddress(address, serverID: server.id, http: http)
            } catch {
                try Task.checkCancellation()
                failure = error
                if error as? AppError == .conflict { mismatched.insert(address) }
                continue
            }
            // Never replay the exchange against another address or follow a redirect with the key.
            struct Exchange: Decodable { let LocalUserId, AccessToken: String }
            struct User: Decodable { let Id, Name: String }
            let headers = ["X-Emby-Authorization": profile.authorizationHeaderValue(), "X-Emby-Token": server.accessKey]
            var exchange = Endpoint(path: "/Connect/Exchange",
                                    queryItems: [.init(name: "ConnectUserId", value: server.connectUserID),
                                                 .init(name: "format", value: "json")], headers: headers,
                                    redirectPolicy: .doNotFollow, allowsAutomaticAddressRetry: false)
            exchange.redactsURLForLogging = true
            try Task.checkCancellation()
            let local: Exchange
            do { local = try await http.decode(Exchange.self, from: exchange, baseURL: address) }
            catch AppError.unauthorized { throw AppError.invalidCredentials }
            guard !local.AccessToken.isEmpty, !local.LocalUserId.isEmpty,
                  local.LocalUserId.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                      || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { throw AppError.invalidResponse }
            let user = try await http.decode(User.self, from: Endpoint(
                path: "/Users/\(local.LocalUserId)", headers: ["X-Emby-Token": local.AccessToken,
                                            "X-Emby-Authorization": profile.authorizationHeaderValue()],
                redirectPolicy: .doNotFollow, allowsAutomaticAddressRetry: false), baseURL: address)
            guard user.Id == local.LocalUserId else { throw AppError.conflict }
            try Task.checkCancellation()
            // A manual alias can carry this exchange without becoming a permanent discovered route.
            let discovered = server.addresses.filter { !mismatched.contains($0) }
            let addresses = discovered.contains(address) ? [address] + discovered.filter { $0 != address }
                : discovered
            let baseURL = addresses.first ?? address
            let client = JellyfinClient(baseURL: baseURL, deviceProfile: profile, providerKind: .emby, http: http)
            let mediaServer = MediaServer(id: server.id, name: server.name, baseURL: baseURL, provider: .emby,
                                         connectionURLs: addresses, alternateConnectionURLs: alternateAddresses.isEmpty ? nil : alternateAddresses)
            var session = UserSession(server: mediaServer, userID: user.Id, userName: user.Name,
                                      avatarURL: client.userAvatarURL(userID: user.Id, maxWidth: 120, token: nil),
                                      deviceID: profile.deviceID, accessToken: local.AccessToken)
            session.embyConnectGrant = .init(serverID: server.id, localUserID: user.Id, addresses: addresses,
                                             connectUserID: server.connectUserID, accessKey: server.accessKey)
            return session
        }
        throw failure
    }

    public func reconnect(_ grant: EmbyConnectGrant, account: Account) async throws -> UserSession {
        guard account.server.provider == .emby, account.server.id == grant.serverID,
              account.userID == grant.localUserID else { throw AppError.conflict }
        let session = try await signIn(to: Server(id: grant.serverID, name: account.server.name,
                                                  connectUserID: grant.connectUserID, accessKey: grant.accessKey,
                                                  addresses: grant.addresses),
                                       alternateAddresses: account.server.alternateConnectionURLs ?? [])
        guard session.userID == account.userID else { throw AppError.conflict }
        return session
    }

    private func request<T: Decodable>(_ path: String, form: [String: String]? = nil,
                                       query: [String: String] = [:], headers: [String: String] = [:]) async throws -> T {
        var endpoint = Endpoint(method: form == nil ? .get : .post, path: "/" + path,
                                queryItems: query.map { .init(name: $0.key, value: $0.value) },
                                headers: headers, redirectPolicy: .doNotFollow, allowsAutomaticAddressRetry: false)
        endpoint.headers["X-Application"] = "\(profile.client)/\(profile.version)"
        endpoint.redactsURLForLogging = true
        if let form {
            var body = URLComponents()
            body.queryItems = form.map { .init(name: $0.key, value: $0.value) }
            guard let encoded = body.percentEncodedQuery else { throw AppError.invalidResponse }
            endpoint.body = Data(encoded.replacingOccurrences(of: "+", with: "%2B").utf8)
            endpoint.headers["Content-Type"] = "application/x-www-form-urlencoded"
        }
        return try await http.decode(T.self, from: endpoint, baseURL: Self.connectURL)
    }
}

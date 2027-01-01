import CoreModels
import CoreNetworking
@testable import FeatureAuthCore
import XCTest

final class EmbyConnectTests: XCTestCase {
    private let pin = EmbyConnectService.PIN(Pin: "example", DeviceId: "attempt", IsConfirmed: false, IsExpired: false)

    func testUnconfirmedPINNeverExchangesAndExpiredPINStops() async throws {
        let http = StubHTTPClient()
        http.stubSequence(pathSuffix: "/pin", jsons: [
            #"{"Pin":"example","DeviceId":"attempt","IsConfirmed":false,"IsExpired":false,"AccessToken":"not-approval"}"#,
            #"{"Pin":"example","DeviceId":"attempt","IsConfirmed":true,"IsExpired":true}"#
        ])
        let service = EmbyConnectService(deviceID: "device", http: http)
        let waiting = try await service.linkedServers(ifApproved: pin)
        XCTAssertNil(waiting)
        do {
            _ = try await service.linkedServers(ifApproved: pin)
            XCTFail("An expired code cannot authenticate.")
        } catch { XCTAssertEqual(error as? AppError, .quickConnectExpired) }
        XCTAssertEqual(http.callCount, 2)
    }

    func testSelectedServerExchangesOnlyItsKeyAndPersistsOnlyLocalCredentials() async throws {
        let http = ConnectTransport()
        let service = EmbyConnectService(deviceID: "device", http: http)
        let linked = try await service.linkedServers(ifApproved: pin)
        let servers = try XCTUnwrap(linked)
        XCTAssertEqual(servers.map(\.name), ["Other", "Home"])
        let session = try await service.signIn(to: servers[1])
        XCTAssertEqual(session.server.baseURL.absoluteString, "https://home.example.test/media/emby")
        XCTAssertEqual(session.userID, "local")
        let store = AccountStore(secureStore: InMemorySecureStore())
        let account = try store.registerAuthenticatedSession(session).account
        XCTAssertEqual(store.token(for: account.id), "local-token")
        let grant = try XCTUnwrap(store.embyConnectGrant(for: account))
        let renewed = try await service.reconnect(grant, account: account)
        XCTAssertEqual(renewed.userName, "Viewer")
        let exported = try JSONEncoder().encode(session)
        XCTAssertFalse(String(decoding: exported, as: UTF8.self).contains("selected-key"))
        try store.replaceAuthenticatedSession(account.session(token: "password-token"), expected: account)
        XCTAssertThrowsError(try store.embyConnectGrant(for: account))
        XCTAssertNil(try store.embyConnectGrant(for: XCTUnwrap(store.loadAccounts().first)))
    }

    @MainActor
    func testTemporaryFailureRetriesSavedGrantUsingManualAliasWithoutPromotingIt() async throws {
        let original = URL(string: "https://old.example.test/emby")!
        let alias = URL(string: "https://home.example.test/media/emby")!
        var session = UserSession(server: .init(id: "selected", name: "Home", baseURL: original, provider: .emby),
                                  userID: "local", userName: "Viewer", deviceID: "device", accessToken: "old")
        session.embyConnectGrant = .init(serverID: "selected", localUserID: "local", addresses: [original],
                                        connectUserID: "cloud-user", accessKey: "selected-key")
        let store = AccountStore(secureStore: InMemorySecureStore())
        let saved = try store.registerAuthenticatedSession(session).account
        try store.updateServerAddresses(expected: saved, alternatives: [alias])
        let expected = try XCTUnwrap(store.loadAccounts().first)
        let model = AccountReauthenticationModel(account: expected, deviceID: "device", store: store,
                                                  isAuthorized: { true }, onComplete: {})
        let unavailable = StubHTTPClient()
        unavailable.stubSequence(pathSuffix: "/System/Info/Public", responses: Array(repeating: .init(status: 503, json: ""), count: 2))
        await model.recoverEmbyIfLinked(service: .init(deviceID: "device", http: unavailable))
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.checkedEmbyGrant)
        model.retry()
        await model.recoverEmbyIfLinked(service: .init(deviceID: "device", http: ConnectTransport()))
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.embyRequiresNewCode)
        let restored = try XCTUnwrap(store.loadAccounts().first)
        XCTAssertEqual(store.token(for: restored.id), "local-token")
        XCTAssertEqual(restored.server.baseURL, alias)
        XCTAssertNil(restored.server.originalConnectionURL)
        XCTAssertEqual(restored.server.connectionURLs, [])
        XCTAssertEqual(restored.server.alternateConnectionURLs, [alias])
        let grant = try XCTUnwrap(store.embyConnectGrant(for: restored))
        XCTAssertEqual(grant.addresses, [])
        let retry = try await EmbyConnectService(deviceID: "device", http: ConnectTransport()).reconnect(grant, account: restored)
        XCTAssertEqual(retry.server.baseURL, alias)
        try store.updateServerAddresses(expected: restored, alternatives: [])
        let removed = try XCTUnwrap(store.loadAccounts().first)
        do {
            _ = try await EmbyConnectService(deviceID: "device", http: ConnectTransport()).reconnect(grant, account: removed)
            XCTFail("Removing the last manual route must not reinstate either address.")
        } catch EmbyConnectService.Failure.noUsableAddress {}
    }

    private actor ConnectTransport: HTTPClient {
        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            let json: String
            if baseURL.host == "connect.emby.media" {
                XCTAssertEqual(endpoint.redirectPolicy, .doNotFollow)
                XCTAssertTrue(endpoint.redactsURLForLogging)
                switch endpoint.path {
                case "/pin":
                    json = #"{"Pin":"example","DeviceId":"attempt","IsConfirmed":true,"IsExpired":false}"#
                case "/pin/authenticate":
                    XCTAssertEqual(endpoint.method, .post)
                    json = #"{"UserId":"cloud-user","AccessToken":"cloud-token"}"#
                case "/servers":
                    XCTAssertEqual(endpoint.headers["X-Connect-UserToken"], "cloud-token")
                    json = """
                    [{"SystemId":"other","Name":"Other","AccessKey":"other-key","Url":"https://other.example.test"},
                     {"SystemId":"selected","Name":"Home","AccessKey":"selected-key","LocalAddres":"http://192.168.1.1",
                      "Url":"https://home.example.test/media"}]
                    """
                default: throw AppError.notFound
                }
            } else {
                XCTAssertNil(endpoint.headers["X-Connect-UserToken"])
                switch endpoint.path {
                case "/System/Info/Public":
                    XCTAssertNil(endpoint.headers["X-Emby-Token"])
                    json = baseURL.host == "home.example.test" ? #"{"Id":"selected"}"# : #"{"Id":"wrong"}"#
                case "/Connect/Exchange":
                    XCTAssertEqual(baseURL.host, "home.example.test")
                    let identity = try XCTUnwrap(endpoint.headers["X-Emby-Authorization"])
                    XCTAssertTrue(identity.contains("Client=\"\(ClientDevice.current.sessionProduct)\""))
                    XCTAssertTrue(identity.removingPercentEncoding?.contains(ClientDevice.modelName) == true)
                    XCTAssertTrue(identity.contains("Version=\"\(AppVersionIdentity.current.marketingVersion)\""))
                    XCTAssertEqual(endpoint.redirectPolicy, .doNotFollow)
                    XCTAssertFalse(endpoint.allowsAutomaticAddressRetry)
                    XCTAssertEqual(endpoint.headers["X-Emby-Token"], "selected-key")
                    json = #"{"LocalUserId":"local","AccessToken":"local-token"}"#
                case "/Users/local":
                    XCTAssertEqual(endpoint.headers["X-Emby-Token"], "local-token")
                    json = #"{"Id":"local","Name":"Viewer"}"#
                default: throw AppError.notFound
                }
            }
            return (Data(json.utf8), HTTPURLResponse(url: baseURL.appendingPathComponent(endpoint.path), statusCode: 200,
                                                     httpVersion: nil, headerFields: nil)!)
        }
    }
}

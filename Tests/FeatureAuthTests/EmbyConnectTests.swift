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

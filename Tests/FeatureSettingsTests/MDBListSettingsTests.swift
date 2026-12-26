#if canImport(SwiftUI)
import CoreModels
import CoreTrackerAuth
@testable import FeatureSettings
import MDBListService
@testable import TestSupportNetworking
import XCTest

@MainActor
final class MDBListSettingsTests: XCTestCase {
    func testOnlyAnAuthorizedAdultWithTheCurrentNamespaceGetsTheRegisteredService() async {
        let profile = Profile(name: "Viewer")
        let service = MDBListService(
            config: .init(deviceClientID: "test-app"), tokenStore: InMemoryTrackerTokenStore(), coordinator: .init()
        )
        XCTAssertTrue(service.availableForPresentation(isAuthorized: true, profile: profile, activeNamespace: nil) === service)
        XCTAssertNil(service.availableForPresentation(isAuthorized: false, profile: profile, activeNamespace: nil))
        var kids = profile
        kids.isKids = true
        XCTAssertNil(service.availableForPresentation(isAuthorized: true, profile: kids, activeNamespace: nil))
        XCTAssertNil(service.availableForPresentation(isAuthorized: true, profile: profile, activeNamespace: "other"))
        await service.setActiveProfile(namespace: "other")
        XCTAssertNil(service.availableForPresentation(isAuthorized: true, profile: profile, activeNamespace: nil))
        let unconfigured = MDBListService(config: .init(), tokenStore: InMemoryTrackerTokenStore())
        XCTAssertNil(unconfigured.availableForPresentation(isAuthorized: true, profile: profile, activeNamespace: nil))
    }

    func testPublicAndConnectedHomeReadersInvalidateOnGrantAndProfileChanges() async throws {
        let http = RecordingHTTPClient()
        let tokens = InMemoryTrackerTokenStore()
        let service = MDBListService(
            config: .init(deviceClientID: "test-app"), http: http, tokenStore: tokens, coordinator: .init()
        )
        let scope = "viewer:server"
        let publicKey = service.homeModelKey(scope: scope)
        XCTAssertTrue(service.detailRatingProviders.isEmpty)
        XCTAssertNotEqual(publicKey, scope)
        var keys: Set<String> = [publicKey]
        for identity in ["first", "second"] {
            try tokens.save(.init(
                accessToken: "fixture", refreshToken: "fixture", expiresAt: .distantFuture,
                accountIdentity: identity, clientID: "test-app"
            ))
            http.stub(pathSuffix: "/user", json: #"{"username":"viewer"}"#)
            await service.refreshStatus()
            XCTAssertEqual(service.detailRatingProviders[.init(.provider, service: "trakt")], "Trakt")
            XCTAssertEqual(service.detailRatingProviders[.init(.provider, service: "mdblist")], "MDBList")
            XCTAssertNil(service.detailRatingProviders[.init(.provider, service: "score_average")])
            XCTAssertNil(service.detailRatingProviders[.init(.provider, service: "additional")])
            service.observedRatingProviders[.init(.provider, service: "additional")] = "Additional"
            let key = service.homeModelKey(scope: scope)
            XCTAssertNotEqual(key, scope)
            XCTAssertTrue(keys.insert(key).inserted)
            await service.refreshStatus()
            XCTAssertEqual(service.homeModelKey(scope: scope), key)
        }
        await service.setActiveProfile(namespace: "other")
        XCTAssertTrue(keys.insert(service.homeModelKey(scope: scope)).inserted)
        XCTAssertNil(service.connectionID)
        XCTAssertTrue(service.detailRatingProviders.isEmpty)
    }
}
#endif

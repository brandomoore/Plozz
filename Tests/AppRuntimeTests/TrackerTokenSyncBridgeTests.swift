import XCTest
import CoreModels
import CoreSecureStore
@testable import CloudSyncRuntime

final class TrackerTokenSyncBridgeTests: XCTestCase {
    func testRecordNameRoundTripsServiceAndAccount() {
        let account = SyncedTokenRegistry.Account(
            service: "com.plozz.app.tokens",
            account: "simkl.oauth.594FF694-6097-4793-9BF7-4F5900DD0C25"
        )
        let name = TrackerTokenSyncBridge.recordName(for: account)
        XCTAssertEqual(TrackerTokenSyncBridge.account(fromRecordName: name), account)
    }

    func testRecordNameCarriesNoTokenMaterial() {
        let account = SyncedTokenRegistry.Account(
            service: "com.plozz.app.tokens",
            account: "trakt.oauth.profile"
        )
        let name = TrackerTokenSyncBridge.recordName(for: account)
        XCTAssertTrue(name.contains("trakt.oauth.profile"))
        XCTAssertTrue(name.hasPrefix("trackerToken:"))
    }

    func testForeignRecordNamesAreIgnored() {
        for name in [
            "mediaState:something",
            "trackerToken:",
            "trackerToken:onlyservice",
            "trackerToken:|account",
            "trackerToken:service|"
        ] {
            XCTAssertNil(
                TrackerTokenSyncBridge.account(fromRecordName: name),
                "\(name) must not decode as a tracker account"
            )
        }
    }

    func testCaptureKeepsRecordsItKnowsNothingAbout() {
        let known = TrackerTokenSyncBridge.recordName(
            for: .init(service: "com.plozz.app.tokens", account: "simkl.oauth.p")
        )
        let payload = Data("{}".utf8)
        let captured = TrackerTokenSyncBridge.capture(fallback: [known: payload])
        XCTAssertEqual(
            captured[known],
            payload,
            "an unknown account must be preserved, not treated as removed"
        )
    }

    func testCaptureDropsUnrelatedFallbackRecords() {
        let foreign: SyncRecordID = "mediaState:abc"
        let captured = TrackerTokenSyncBridge.capture(
            fallback: [foreign: Data("x".utf8)]
        )
        XCTAssertNil(
            captured[foreign],
            "this channel must only ever publish tracker records"
        )
    }

    func testApplyIgnoresForeignRecords() {
        let touched = TrackerTokenSyncBridge.apply([
            "mediaState:abc": Data("x".utf8),
            "trackerToken:bad": nil
        ])
        XCTAssertTrue(touched.isEmpty)
    }
}

final class CredentialRejectionTests: XCTestCase {
    func testOnlyAServerRejectionDiscardsTheCredential() {
        XCTAssertTrue(CredentialRejection.discardsStoredCredential(AppError.unauthorized))
        XCTAssertTrue(
            CredentialRejection.discardsStoredCredential(AppError.invalidCredentials)
        )
    }

    func testTransportAndServerFaultsKeepTheCredential() {
        let survivable: [Error] = [
            AppError.serverUnreachable,
            AppError.invalidResponse,
            AppError.notFound,
            AppError.conflict,
            AppError.decoding,
            AppError.cancelled,
            AppError.unknown("boom"),
            CancellationError(),
            URLError(.timedOut),
            URLError(.notConnectedToInternet)
        ]
        for error in survivable {
            XCTAssertFalse(
                CredentialRejection.discardsStoredCredential(error),
                "\(error) must not sign the user out"
            )
        }
    }
}

import CloudKit
import CoreModels
import Foundation
import XCTest
import TraktService
@testable import FeatureSyncCloud

final class CloudTraktRefreshTransportTests: XCTestCase {
    func testCanonicalDistributionDoesNotRequireAnAppStoreReceipt() throws {
        let bundle = try fixtureBundle(identifier: "com.thatcube.Plozz")
        XCTAssertNil(bundle.url(forResource: "embedded", withExtension: "mobileprovision"))
        XCTAssertFalse(bundle.appStoreReceiptURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
        XCTAssertTrue(CloudTraktRefreshTransport.permitsCloudKit(
            containerIdentifier: "iCloud.com.thatcube.Plozz", bundle: bundle, isSimulator: false
        ))
    }

    func testProfilelessFallbackRejectsSimulatorsBrandedAppsAndOtherContainers() throws {
        let cases: [(String, String?, Bool)] = [
            ("iCloud.com.thatcube.Plozz", "com.thatcube.Plozz", true),
            ("iCloud.com.thatcube.Plozz", "com.thatcube.Plozz.branch", false),
            ("iCloud.com.thatcube.Plozz", nil, false),
            ("iCloud.not.entitled", "com.thatcube.Plozz", false)
        ]
        for (container, identifier, simulator) in cases {
            let bundle = try fixtureBundle(identifier: identifier)
            XCTAssertFalse(CloudTraktRefreshTransport.permitsCloudKit(
                containerIdentifier: container, bundle: bundle, isSimulator: simulator
            ))
        }
    }

    func testCanonicalIdentityCannotOverrideAMissingOrUnreadableEntitlement() throws {
        let profiles = [
            Data("unreadable provisioning profile".utf8),
            try provisioningProfile(containers: nil),
            try provisioningProfile(containers: []),
            try provisioningProfile(containers: ["iCloud.not.entitled"])
        ]
        for profile in profiles {
            let bundle = try fixtureBundle(identifier: "com.thatcube.Plozz", profile: profile)
            XCTAssertFalse(CloudTraktRefreshTransport.permitsCloudKit(
                containerIdentifier: "iCloud.com.thatcube.Plozz", bundle: bundle, isSimulator: false
            ))
        }
    }

    func testExplicitProvisioningStillAllowsItsContainer() throws {
        let bundle = try fixtureBundle(
            identifier: "com.thatcube.Plozz",
            profile: provisioningProfile(containers: ["iCloud.com.thatcube.Plozz"])
        )
        XCTAssertTrue(CloudTraktRefreshTransport.permitsCloudKit(
            containerIdentifier: "iCloud.com.thatcube.Plozz", bundle: bundle, isSimulator: false
        ))
    }

    private func fixtureBundle(identifier: String?, profile: Data? = nil) throws -> Bundle {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("bundle")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        var info = ["CFBundlePackageType": "BNDL"]
        info["CFBundleIdentifier"] = identifier
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: directory.appendingPathComponent("Info.plist"))
        if let profile {
            try profile.write(to: directory.appendingPathComponent("embedded.mobileprovision"))
        }
        return try XCTUnwrap(Bundle(url: directory))
    }

    private func provisioningProfile(containers: [String]?) throws -> Data {
        var entitlements: [String: Any] = [:]
        entitlements["com.apple.developer.icloud-container-identifiers"] = containers
        return try PropertyListSerialization.data(
            fromPropertyList: ["Entitlements": entitlements], format: .xml, options: 0
        )
    }

    func testCloudRejectionPreservesErrorCodeInsteadOfClaimingICloudIsUnavailable() {
        for code in [CKError.Code.invalidArguments, .permissionFailure, .serverRejectedRequest, .quotaExceeded] {
            let error = CKError(code, userInfo: [NSLocalizedDescriptionKey: "private-record-and-token"])
            let mapped = CloudTraktRefreshTransport.mapError(error, operation: "read")
            XCTAssertEqual(mapped as? TraktSharedRefreshError, .cloudFailure(code: code.rawValue))
            let message = String(localized: TraktSharedRefreshError.cloudFailure(code: code.rawValue).userMessage)
            XCTAssertFalse(message.contains("private-record-and-token"))
            XCTAssertTrue(message.contains(String(code.rawValue)))
        }
    }

    func testTemporaryCloudOutageRetainsExistingSafeOfflineRecoveryBehavior() {
        for code in [CKError.Code.networkFailure, .networkUnavailable, .notAuthenticated,
                     .serviceUnavailable, .requestRateLimited, .accountTemporarilyUnavailable] {
            XCTAssertEqual(
                CloudTraktRefreshTransport.mapError(CKError(code), operation: "read") as? TraktSharedRefreshError,
                .unavailable
            )
        }
    }

    func testCancellationAndSharedAccountFencesAreNotReclassified() {
        XCTAssertTrue(CloudTraktRefreshTransport.mapError(CancellationError(), operation: "read") is CancellationError)
        for error in [TraktSharedRefreshError.accountChanged, .conflict, .invalidRecord] {
            XCTAssertEqual(CloudTraktRefreshTransport.mapError(error, operation: "read") as? TraktSharedRefreshError, error)
        }
    }

    func testSharedGrantUsesExistingEncryptedSchemaAndStableProfileScope() {
        let schema = CloudSyncSchemaDescriptor.trackerTokensV1
        let scope = "com.plozz.app.tokens\0trakt.oauth.profile-a"
        let name = CloudTraktRefreshTransport.recordName(scope: scope)
        XCTAssertEqual(CloudTraktRefreshTransport.scope(recordName: name), scope)
        XCTAssertNotEqual(
            name, CloudTraktRefreshTransport.recordName(scope: "com.plozz.app.tokens\0trakt.oauth.profile-b")
        )
        XCTAssertEqual(schema.recordType, "PlozzTrackerTokensV1Record")
        XCTAssertEqual(schema.zoneName, "PlozzTrackerTokensV1Zone")
        XCTAssertTrue(schema.encryptsValue)
        // Legacy capture understands this grammar and retains the opaque value.
        XCTAssertTrue(name.hasPrefix("trackerToken:"))
        XCTAssertEqual(schema.kind(forRecordName: name), "trackerToken")
    }

    func testBothCASAndLegacyTraktRecordsAreExcludedFromLastWriterWins() {
        XCTAssertTrue(CloudTraktRefreshTransport.manages(
            recordName: CloudTraktRefreshTransport.recordName(scope: "service\0trakt.oauth")
        ))
        XCTAssertTrue(CloudTraktRefreshTransport.manages(recordName: "trackerToken:service|trakt.oauth"))
        XCTAssertTrue(CloudTraktRefreshTransport.manages(recordName: "trackerToken:service|trakt.oauth.profile"))
        XCTAssertFalse(CloudTraktRefreshTransport.manages(recordName: "trackerToken:service|simkl.oauth"))
        XCTAssertFalse(CloudTraktRefreshTransport.manages(recordName: "trackerToken:service|trakt.oauthOther"))
        XCTAssertNil(CloudTraktRefreshTransport.scope(recordName: "trackerToken:service|trakt.oauth"))
    }

    func testWetrakrSharesCoordinationButNotTraktRecordIdentity() {
        let scope = "service\0wetrakr.oauth.profile"
        let name = CloudTraktRefreshTransport.recordName(scope: scope)
        XCTAssertTrue(name.hasPrefix(CloudTraktRefreshTransport.wetrakrRecordPrefix))
        XCTAssertEqual(CloudTraktRefreshTransport.scope(recordName: name), scope)
        XCTAssertTrue(CloudTraktRefreshTransport.manages(recordName: name))
        XCTAssertTrue(CloudTraktRefreshTransport.manages(recordName: "trackerToken:service|wetrakr.oauth"))
        XCTAssertTrue(CloudTraktRefreshTransport.manages(recordName: "trackerToken:service|wetrakr.oauth.profile"))
        XCTAssertFalse(CloudTraktRefreshTransport.manages(recordName: "trackerToken:service|wetrakr.oauthOther"))
        XCTAssertNotEqual(name, CloudTraktRefreshTransport.recordName(scope: "service\0trakt.oauth.profile"))
        XCTAssertTrue(CloudTraktRefreshTransport.recordName(scope: "service\0trakt.oauth.profile")
            .hasPrefix(CloudTraktRefreshTransport.recordPrefix))
        XCTAssertNil(CloudTraktRefreshTransport.scope(recordName: name.replacingOccurrences(
            of: CloudTraktRefreshTransport.wetrakrRecordPrefix,
            with: CloudTraktRefreshTransport.recordPrefix
        )))
    }

    func testMDBListGrantsAreIsolatedAndExcludedFromGenericSync() {
        let scope = "service\0mdblist.oauth.profile"
        let name = CloudTraktRefreshTransport.recordName(scope: scope)
        XCTAssertTrue(name.hasPrefix(CloudTraktRefreshTransport.mdbListRecordPrefix))
        XCTAssertEqual(CloudTraktRefreshTransport.scope(recordName: name), scope)
        XCTAssertTrue(CloudTraktRefreshTransport.manages(recordName: name))
        XCTAssertTrue(CloudTraktRefreshTransport.manages(recordName: "trackerToken:service|mdblist.oauth"))
        XCTAssertTrue(CloudTraktRefreshTransport.manages(recordName: "trackerToken:service|mdblist.oauth.profile"))
        XCTAssertFalse(CloudTraktRefreshTransport.manages(recordName: "trackerToken:service|mdblist.oauthOther"))
        XCTAssertNil(CloudTraktRefreshTransport.scope(recordName: name.replacingOccurrences(
            of: CloudTraktRefreshTransport.mdbListRecordPrefix,
            with: CloudTraktRefreshTransport.recordPrefix
        )))
    }

    func testExistingMappingNeverPlacesCredentialPayloadInPlaintextFields() {
        let schema = CloudSyncSchemaDescriptor.trackerTokensV1
        let name = CloudTraktRefreshTransport.recordName(scope: "service\0trakt.oauth")
        let payload = Data("fake encrypted credential envelope".utf8)
        let record = CKRecord(recordType: schema.recordType, recordID: schema.recordID(forRecordName: name))
        SyncUpload(recordName: name, value: payload, editedAt: 1, systemFields: nil)
            .populate(record, schema: schema)
        XCTAssertNil(record[schema.fieldValue])
        XCTAssertEqual(record.encryptedValues[schema.fieldValue] as? Data, payload)
        XCTAssertEqual(SyncRemoteRecord(ckRecord: record, schema: schema)?.value, payload)
    }

    func testUnitTestHostDoesNotConstructCloudKitContainer() {
        XCTAssertFalse(CloudTraktRefreshTransport.isAvailable(containerIdentifier: "iCloud.com.thatcube.Plozz"))
        XCTAssertFalse(CloudTraktRefreshTransport.requiresCoordination(containerIdentifier: "iCloud.com.thatcube.Plozz"))
        // Construction stays lazy even when an unentitled caller bypasses bootstrap.
        _ = CloudTraktRefreshTransport(containerIdentifier: "iCloud.not.entitled")
    }
}

import XCTest
@testable import CoreModels

final class AppVersionIdentityTests: XCTestCase {
    func testServerModelsFallBackToFamilyWithoutExposingHardwareIdentifiers() {
        XCTAssertEqual(ClientDevice.iPhone.modelName(for: "iPhone19,4"), "iPhone Duo")
        XCTAssertEqual(ClientDevice.iPad.modelName(for: "iPad17,2"), "iPad Pro 11-inch (M5)")
        XCTAssertEqual(ClientDevice.appleTV.modelName(for: "AppleTV6,2"), "Apple TV 4K")
        XCTAssertEqual(ClientDevice.mac.modelName(for: "Mac16,1"), "MacBook Pro")
        XCTAssertEqual(ClientDevice.iPhone.modelName(for: "iPhone99,1"), "iPhone")
        XCTAssertEqual(ClientDevice.mac.modelName(for: "arm64"), "Mac")
    }

    func testServerNameUsesThisDeviceOrItsModelWithoutDNS() {
        XCTAssertEqual(DeviceDisplayName.serverName(host: "Living-Room.local", model: "Apple TV 4K"), "Living Room")
        for host in [nil, "localhost", "iPhone", "Apple-TV", "private.corp.example", "iPhone19,4"] {
            XCTAssertEqual(DeviceDisplayName.serverName(host: host, model: "iPhone Duo"), "iPhone Duo")
        }
    }

    func testServerDeviceFamiliesDoNotAdvertiseHardwareIdentifiers() {
        XCTAssertEqual(ClientDevice.family(modelIdentifier: "iPhone18,4"), .iPhone)
        XCTAssertEqual(ClientDevice.family(modelIdentifier: "iPad16,6"), .iPad)
        XCTAssertEqual(ClientDevice.family(modelIdentifier: "AppleTV14,1"), .appleTV)
        XCTAssertEqual(ClientDevice.family(modelIdentifier: "Mac16,1"), .mac)
        XCTAssertEqual(ClientDevice.family(modelIdentifier: "FutureDevice1,1"), .unknown)
        XCTAssertEqual(ClientDevice.family(modelIdentifier: ""), .unknown)
    }

    func testDevelopmentFeatureIsDisplayOnly() {
        let identity = AppVersionIdentity(infoDictionary: [
            "CFBundleShortVersionString": "2026.9.25",
            "CFBundleVersion": "4776.4",
            "PlozzDevelopmentFeature": "wetrakr"
        ])
        XCTAssertEqual(identity.displayBuild, "4776.4 wetrakr")
        XCTAssertEqual(identity.build, "4776.4")
        XCTAssertEqual(identity.displayVersion, "2026.9.25")
    }

    func testReleaseIdentityOrChannelSuppressesStaleDevelopmentLabel() {
        for marker in [
            ["PlozzReleaseID": "release/045"],
            ["PlozzReleaseChannel": "testflight"],
            ["PlozzReleaseChannel": "production"]
        ] {
            let identity = AppVersionIdentity(infoDictionary: marker.merging([
                "CFBundleVersion": "45", "PlozzDevelopmentFeature": "wetrakr"
            ]) { first, _ in first })
            XCTAssertNil(identity.developmentFeature)
            XCTAssertEqual(identity.displayBuild, "45")
        }
    }

    func testEmptyOrUnexpandedDevelopmentLabelsDoNotChangeBuildDisplay() {
        for feature in ["", " \n", "$(PLOZZ_DEV_FEATURE)"] {
            let identity = AppVersionIdentity(infoDictionary: [
                "CFBundleVersion": "4776.4", "PlozzDevelopmentFeature": feature
            ])
            XCTAssertNil(identity.developmentFeature)
            XCTAssertEqual(identity.displayBuild, "4776.4")
        }
    }

    func testDistributedReleaseUsesPublicLabelAndRetainsAppleIdentity() {
        let identity = AppVersionIdentity(infoDictionary: [
            "CFBundleShortVersionString": "2026.9.25",
            "CFBundleVersion": "45",
            "PlozzReleaseID": "release/045",
            "PlozzReleaseVersion": "2026.9.29"
        ])

        XCTAssertEqual(identity.displayVersion, "2026.9.29")
        XCTAssertEqual(identity.marketingVersion, "2026.9.25")
        XCTAssertEqual(identity.build, "45")
    }

    func testSameDayReleasesDifferByBuildNotDateSuffix() {
        for build in ["45", "46"] {
            let identity = AppVersionIdentity(infoDictionary: [
                "CFBundleShortVersionString": "2026.9.25",
                "CFBundleVersion": build,
                "PlozzReleaseID": "release/0\(build)",
                "PlozzReleaseVersion": "2026.9.29"
            ])
            XCTAssertEqual("\(identity.displayVersion) (\(identity.build))", "2026.9.29 (\(build))")
            XCTAssertEqual(identity.marketingVersion, "2026.9.25")
        }
    }

    func testLocalAndLegacyBundlesFallBackWithoutClaimingANewRelease() {
        for releaseID in ["", "$(PLOZZ_RELEASE_ID)"] {
            let identity = AppVersionIdentity(infoDictionary: [
                "CFBundleShortVersionString": "2026.9.25",
                "CFBundleVersion": "4056.1",
                "PlozzReleaseID": releaseID,
                "PlozzReleaseVersion": "2026.9.29"
            ])
            XCTAssertEqual(identity.displayVersion, "2026.9.25")
            XCTAssertNil(identity.releaseVersion)
        }
        for releaseVersion in ["", " \n", "$(PLOZZ_RELEASE_VERSION)"] {
            let identity = AppVersionIdentity(infoDictionary: [
                "CFBundleShortVersionString": "2026.9.25",
                "PlozzReleaseID": "release/044",
                "PlozzReleaseVersion": releaseVersion
            ])
            XCTAssertEqual(identity.displayVersion, "2026.9.25")
            XCTAssertNil(identity.releaseVersion)
        }
    }

    func testLegacyDistributedBundleHasNoCustomVersionRequirement() {
        let identity = AppVersionIdentity(infoDictionary: [
            "CFBundleShortVersionString": "2026.9.25",
            "CFBundleVersion": "44",
            "PlozzReleaseID": "release/044"
        ])
        XCTAssertEqual(identity.displayVersion, "2026.9.25")
        XCTAssertEqual(identity.build, "44")
        XCTAssertNil(identity.releaseVersion)
    }
}

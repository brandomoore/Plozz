import XCTest
@testable import CoreModels

final class HardwarePerformanceTierTests: XCTestCase {
    func testLegacyModelsAreTheA8AndA10XAppleTVs() {
        XCTAssertEqual(
            HardwarePerformanceTier.legacyModels,
            ["AppleTV5,3", "AppleTV6,2"]
        )
    }

    func testResolveMatchesLegacyAndStandardAppleTVModels() {
        XCTAssertEqual(
            HardwarePerformanceTier.resolve(modelIdentifier: "AppleTV5,3", override: nil),
            .legacy
        )
        XCTAssertTrue(
            HardwarePerformanceTier.resolve(modelIdentifier: "AppleTV5,3", override: nil).isLegacy
        )
        XCTAssertEqual(
            HardwarePerformanceTier.resolve(modelIdentifier: "AppleTV6,2", override: nil),
            .legacy
        )
        XCTAssertEqual(
            HardwarePerformanceTier.resolve(modelIdentifier: "AppleTV11,1", override: nil),
            .standard
        )
        XCTAssertFalse(
            HardwarePerformanceTier.resolve(modelIdentifier: "AppleTV11,1", override: nil).isLegacy
        )
        XCTAssertEqual(
            HardwarePerformanceTier.resolve(modelIdentifier: "AppleTV14,1", override: nil),
            .standard
        )
        XCTAssertEqual(
            HardwarePerformanceTier.resolve(modelIdentifier: "", override: nil),
            .standard
        )
        XCTAssertEqual(
            HardwarePerformanceTier.resolve(modelIdentifier: "arm64", override: nil),
            .standard
        )
    }

    func testExplicitOverrideTakesPrecedenceOverModelIdentifier() {
        XCTAssertEqual(
            HardwarePerformanceTier.resolve(modelIdentifier: "AppleTV14,1", override: .legacy),
            .legacy
        )
        XCTAssertEqual(
            HardwarePerformanceTier.resolve(modelIdentifier: "AppleTV6,2", override: .standard),
            .standard
        )
    }

    func testParseOverrideSupportsLaunchArgumentsAndEnvironment() {
        XCTAssertEqual(
            HardwarePerformanceTier.parseOverride(
                arguments: ["Plozz", "-PlozzHardwareTier", "legacy"],
                environment: [:]
            ),
            .legacy
        )
        XCTAssertEqual(
            HardwarePerformanceTier.parseOverride(
                arguments: ["Plozz", "-PlozzHardwareTier=STANDARD"],
                environment: ["PLOZZ_HARDWARE_TIER": "legacy"]
            ),
            .standard
        )
        XCTAssertEqual(
            HardwarePerformanceTier.parseOverride(
                arguments: ["Plozz"],
                environment: ["PLOZZ_HARDWARE_TIER": " legacy "]
            ),
            .legacy
        )
        XCTAssertNil(
            HardwarePerformanceTier.parseOverride(
                arguments: ["Plozz", "-PlozzHardwareTier", "unknown"],
                environment: ["PLOZZ_HARDWARE_TIER": ""]
            )
        )
    }

    func testTransparencyPreferenceSemanticsRemainIndependentOfHardwareTier() {
        XCTAssertFalse(
            TransparencyPreference.system.reducesTransparency(systemReduceTransparency: false)
        )
        XCTAssertTrue(
            TransparencyPreference.system.reducesTransparency(systemReduceTransparency: true)
        )
        XCTAssertTrue(
            TransparencyPreference.off.reducesTransparency(systemReduceTransparency: false)
        )
    }
}

import XCTest
@testable import CoreModels

final class LosslessAudioSettingsTests: XCTestCase {
    #if os(tvOS)
    func testDialnormRequiresConsentAndClearsWithLastEligibleFormat() throws {
        for preset in ["standard", "includeLossless", "AC-3,DTS-HD-HBR"] {
            var choice = try XCTUnwrap(HDMIAudioPassthrough(rawValue: preset))
            XCTAssertFalse(choice.ignoresDialnorm)
            choice.setIgnoresDialnorm(true)
            XCTAssertTrue(choice.ignoresDialnorm)
            XCTAssertEqual(HDMIAudioPassthrough(rawValue: choice.rawValue), choice)
            choice.formats.remove(.ac3)
            XCTAssertEqual(choice.ignoresDialnorm, choice.formats.contains(.eac3))
            choice.formats.remove(.eac3)
            choice.setIgnoresDialnorm(true)
            choice.formats.insert(.ac3)
            XCTAssertFalse(choice.ignoresDialnorm)
        }
        XCTAssertNil(HDMIAudioPassthrough(rawValue: "TrueHD,ignore-dialnorm"))
    }

    func testDTSHDTestReviewChangesOnlyTheChosenMode() {
        var choice = HDMIAudioPassthrough.standard
        choice.applyTestChoice(.dtsHDHighBitRate, enabled: true)
        XCTAssertTrue(choice.isSelected(.dtsHDHighBitRate))
        choice.applyTestChoice(.encoded(.dtsHD), enabled: false)
        XCTAssertTrue(choice.isSelected(.dtsHDHighBitRate))
        choice.applyTestChoice(.encoded(.dtsHD), enabled: true)
        XCTAssertFalse(choice.isSelected(.dtsHDHighBitRate))
        choice.applyTestChoice(.dtsHDHighBitRate, enabled: false)
        XCTAssertTrue(choice.isSelected(.encoded(.dtsHD)))
        choice.applyTestChoice(.encoded(.dtsHD), enabled: false)
        XCTAssertEqual(choice, .standard)
    }

    func testEightChannelDTSHDRequiresSeparateConsentAndClearsWhenDisabled() throws {
        var choice = try XCTUnwrap(HDMIAudioPassthrough(rawValue: "includeLossless"))
        XCTAssertFalse(choice.usesEightChannelDTSHD)
        choice.setEightChannelDTSHD(true)
        XCTAssertEqual(HDMIAudioPassthrough(rawValue: choice.rawValue), choice)
        choice.formats.remove(.dtsHD)
        choice.formats.insert(.dtsHD)
        XCTAssertEqual(choice, .includeLossless)
        XCTAssertNil(HDMIAudioPassthrough(rawValue: "DTS-HD,DTS-HD-HBR"))
    }

    func testLegacyPresetsAndSelectiveReceiverFormats() throws {
        try withDefaults { defaults in
            let key = HDMIAudioPassthrough.storageKey
            defaults.set("standard", forKey: key)
            var choice = HDMIAudioPassthrough.load(defaults: defaults)
            XCTAssertEqual(choice.formats, [.ac3, .eac3, .dts])
            choice.formats.remove(.eac3)
            choice.formats.insert(.trueHD)
            defaults.set(choice.rawValue, forKey: key)
            XCTAssertEqual(HDMIAudioPassthrough.load(defaults: defaults).formats, [.ac3, .dts, .trueHD])
            defaults.set("includeLossless", forKey: key)
            XCTAssertEqual(HDMIAudioPassthrough.load(defaults: defaults).formats, [.ac3, .eac3, .dts, .dtsHD, .trueHD])
            defaults.set("AC-3,unknown", forKey: key)
            XCTAssertEqual(HDMIAudioPassthrough.load(defaults: defaults), .off)
        }
    }

    func testPassthroughRequiresAnExplicitDeviceChoiceAndNeverTransfers() throws {
        try withDefaults { source in
            try withDefaults { target in
                let key = HDMIAudioPassthrough.storageKey
                XCTAssertEqual(HDMIAudioPassthrough.load(defaults: source), .off)
                source.set("unknown", forKey: key)
                XCTAssertEqual(HDMIAudioPassthrough.load(defaults: source), .off)
                source.set(HDMIAudioPassthrough.includeLossless.rawValue, forKey: key)
                LosslessAudioSettingsStore(defaults: source).save(false)
                XCTAssertEqual(HDMIAudioPassthrough.load(defaults: source), .includeLossless)
                let snapshot = ProfileSettingsTransfer.capture(namespace: nil, defaults: source)
                XCTAssertNil(snapshot[key])
                ProfileSettingsTransfer.apply(snapshot, namespace: nil, defaults: target)
                XCTAssertEqual(HDMIAudioPassthrough.load(defaults: target), .off)
            }
        }
    }
    #endif

    func testNewAndUpgradingDevicesDefaultToLosslessWithoutPersistingAnImplicitChoice() throws {
        try withDefaults { defaults in
            for namespace: String? in [nil, "guest"] {
                let profile = PlaybackSettingsStore(defaults: defaults, namespace: namespace)
                profile.save(.default)
                XCTAssertTrue(LosslessAudioSettingsStore(defaults: defaults).load())
                XCTAssertEqual(profile.load(), .default)
                XCTAssertNil(defaults.object(forKey: LosslessAudioSettingsStore.storageKey))
            }
        }
    }

    func testExplicitOffAndOnPersistAcrossStoreRecreation() throws {
        try withDefaults { defaults in
            let store = LosslessAudioSettingsStore(defaults: defaults)
            for enabled in [false, true, false] {
                store.save(enabled)
                XCTAssertEqual(LosslessAudioSettingsStore(defaults: defaults).load(), enabled)
            }
        }
    }

    func testInvalidStoredValuesUseTheDefaultWithoutDestroyingTheStoredValue() throws {
        try withDefaults { defaults in
            for value: Any in ["futureValue", Data([1, 2])] {
                defaults.set(value, forKey: LosslessAudioSettingsStore.storageKey)
                XCTAssertTrue(LosslessAudioSettingsStore(defaults: defaults).load())
                XCTAssertNotNil(defaults.object(forKey: LosslessAudioSettingsStore.storageKey))
            }
        }
    }

    func testDeviceAudioChoiceDoesNotTransferOrChangeWithProfiles() throws {
        try withDefaults { source in
            try withDefaults { target in
                let sourceStore = LosslessAudioSettingsStore(defaults: source)
                let targetStore = LosslessAudioSettingsStore(defaults: target)
                sourceStore.save(false)
                targetStore.save(true)
                for namespace: String? in [nil, "adult", "kids"] {
                    let snapshot = ProfileSettingsTransfer.capture(namespace: namespace, defaults: source)
                    XCTAssertNil(snapshot[LosslessAudioSettingsStore.storageKey])
                    ProfileSettingsTransfer.apply(snapshot, namespace: namespace, defaults: target)
                    XCTAssertFalse(sourceStore.load())
                    XCTAssertTrue(targetStore.load())
                }
                XCTAssertFalse(ProfileSettingsTransfer.transferableBaseKeys.contains(
                    LosslessAudioSettingsStore.storageKey
                ))
            }
        }
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "LosslessAudioSettingsTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }
}

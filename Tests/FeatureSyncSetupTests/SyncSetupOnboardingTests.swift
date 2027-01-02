import CoreModels
import XCTest
@testable import FeatureSyncSetup

@MainActor
final class SyncSetupOnboardingTests: XCTestCase {
    func testPendingAndDeclinedChoicesDoNotPublishOrClearAnotherDevicesPresence() throws {
        for enabled in [false, true] {
            let suite = "SyncSetupOnboarding.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let flag = SyncSetupFeatureFlag(defaults: defaults)
            flag.prepareForLaunch(hasExistingInstallation: false)
            let original = SyncPresenceBeacon(
                setupExists: true, deviceName: "Other device", serverCount: 1, profileCount: 2
            )
            let beacons = InMemoryPresenceBeaconStore(original)
            let offers = InMemoryPairingRendezvousStore()
            var captures = 0
            let service = SyncSetupService(
                flag: flag, beaconStore: beacons, rendezvousStore: offers,
                deviceID: { "new-device" }, deviceName: { "New device" }, isConfigured: { true },
                configProvider: {
                    captures += 1
                    return .init(accounts: [], profiles: [Profile(id: "profile", name: "Me")])
                }
            )
            XCTAssertTrue(service.needsOnboardingChoice)
            XCTAssertTrue(service.preferredSyncEnabled)
            XCTAssertFalse(service.isEnabled)
            service.publishPresence()
            XCTAssertNil(service.continueOffer())
            XCTAssertEqual(captures, 0)
            XCTAssertEqual(beacons.read(), original)
            service.setFirstRunPreference(false)
            XCTAssertFalse(service.preferredSyncEnabled)
            if enabled { service.setFirstRunPreference(true) }
            service.publishRendezvous(for: service.makeHostPairing())
            XCTAssertTrue(offers.all().isEmpty)
            XCTAssertFalse(flag.allowsAutomaticSync)
            XCTAssertEqual(captures, 0)
            XCTAssertEqual(service.finishFirstSetup(), enabled)
            XCTAssertFalse(service.finishFirstSetup())
            XCTAssertEqual(service.preferredSyncEnabled, enabled)
            XCTAssertFalse(service.needsOnboardingChoice)
            XCTAssertEqual(flag.isEnabled, enabled)
            XCTAssertEqual(captures, enabled ? 1 : 0)
            XCTAssertEqual(beacons.read()?.deviceName, enabled ? "New device" : "Other device")
        }
    }

    func testReturningDeviceRestoresWithoutPublishingTheEmptySetup() throws {
        let suite = "SyncSetupReturning.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let flag = SyncSetupFeatureFlag(defaults: defaults)
        flag.prepareForLaunch(hasExistingInstallation: false)
        let service = SyncSetupService(
            flag: flag, beaconStore: InMemoryPresenceBeaconStore(), rendezvousStore: InMemoryPairingRendezvousStore(),
            deviceID: { "new-device" }, deviceName: { "New device" }, isConfigured: { false },
            configProvider: { XCTFail("Published before restoring"); return .init(accounts: [], profiles: []) }
        )
        XCTAssertTrue(service.beginInitialRestore())
        XCTAssertTrue(flag.isInitialRestorationPending)
        XCTAssertTrue(flag.allowsAutomaticSync)
        XCTAssertFalse(service.finishFirstSetup())
        XCTAssertFalse(service.beginInitialRestore())
    }
}

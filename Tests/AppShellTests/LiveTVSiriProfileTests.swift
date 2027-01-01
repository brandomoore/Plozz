#if os(tvOS)
import CoreModels
import Foundation
import XCTest
@testable import AppShell

@MainActor
final class LiveTVSiriProfileTests: XCTestCase {
    func testALockedProfilesNamesWaitForItsPIN() throws {
        let suite = "LiveTVSiriProfileTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        XCTAssertEqual(profiles.siriLiveTVProfileID(isAuthorized: false), profiles.activeProfileID, "no PIN: known before the screen is")
        var active = profiles.activeProfile
        active.replaceLock(with: ProfileLock.make(pin: "2468", iterations: 1))
        profiles.update(active)
        XCTAssertNil(profiles.siriLiveTVProfileID(isAuthorized: false))
        XCTAssertEqual(profiles.siriLiveTVProfileID(isAuthorized: true), profiles.activeProfileID)
    }
}
#endif

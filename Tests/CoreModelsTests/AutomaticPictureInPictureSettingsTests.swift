import XCTest
@testable import CoreModels

final class AutomaticPictureInPictureSettingsTests: XCTestCase {
    func testDefaultIsOn() {
        XCTAssertTrue(PlaybackSettings.default.automaticPictureInPicture)
    }

    func testOlderPayloadDecodesToOn() throws {
        let legacy = try JSONDecoder().decode(PlaybackSettings.self, from: Data(#"{"backgroundAudio":true}"#.utf8))
        XCTAssertTrue(legacy.automaticPictureInPicture)
    }

    @MainActor
    func testOffRoundTripsThroughTheStore() throws {
        let suite = "AutomaticPictureInPictureSettingsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PlaybackSettingsStore(defaults: defaults)
        let guest = PlaybackSettingsStore(defaults: defaults, namespace: "guest")
        let model = PlaybackSettingsModel(store: store)
        model.settings.automaticPictureInPicture = false
        XCTAssertFalse(store.load().automaticPictureInPicture)
        XCTAssertTrue(guest.load().automaticPictureInPicture)
    }
}

import XCTest
@testable import CoreModels

final class SpatialAudioLayoutTests: XCTestCase {
    private let legacyKey = "com.plozz.spatialAudioLayout"

    func testDefaultAndSupportedLayouts() {
        XCTAssertEqual(SpatialAudioLayout.default, .nineOneSix)
        XCTAssertEqual(SpatialAudioLayout.allCases.map(\.rawValue),
                       ["5.1.2", "5.1.4", "7.1.2", "7.1.4", "9.1.6"])
        XCTAssertEqual(SpatialAudioLayout.allCases.filter(\.supportsDTSXHeights),
                       [.sevenOneFour, .nineOneSix])
    }

    func testLegacyLayoutDoesNotChangePlaybackSettings() throws {
        try withDefaults { defaults in
            defaults.set("5.1.4", forKey: legacyKey)
            for namespace: String? in [nil, "guest"] {
                let playback = PlaybackSettingsStore(defaults: defaults, namespace: namespace)
                playback.save(.default)
                XCTAssertEqual(playback.load(), .default)
                XCTAssertEqual(defaults.string(forKey: legacyKey), "5.1.4")
            }
        }
    }

    func testLayoutStaysDeviceLocalAcrossProfileTransfer() throws {
        try withDefaults { source in
            try withDefaults { target in
                source.set("5.1.4", forKey: legacyKey)
                target.set("7.1.4", forKey: legacyKey)
                for namespace: String? in [nil, "adult", "kids"] {
                    let snapshot = ProfileSettingsTransfer.capture(namespace: namespace, defaults: source)
                    XCTAssertNil(snapshot[legacyKey])
                    ProfileSettingsTransfer.apply(snapshot, namespace: namespace, defaults: target)
                    XCTAssertEqual(source.string(forKey: legacyKey), "5.1.4")
                    XCTAssertEqual(target.string(forKey: legacyKey), "7.1.4")
                }
                XCTAssertFalse(ProfileSettingsTransfer.transferableBaseKeys.contains(legacyKey))
            }
        }
    }

    func testPCMEncodingLabelsUseKnownRenderedLayoutsRatherThanSourceMetadata() {
        for layout in SpatialAudioLayout.allCases {
            for source in ["TRUEHD Atmos", "DTS:X"] {
                let diagnostics = PlaybackDiagnostics(
                    audioCodec: "AAC", audioChannels: 2,
                    audioPipelineDescription: "\(source) → PCM \(layout.rawValue)", mode: .plozzigen
                )
                XCTAssertEqual(diagnostics.audioEncodingDescription, "Rendered to PCM")
            }
        }
        for pipeline in ["TRUEHD Atmos → PCM", "DTS:X → PCM unknown", "PCM 9.1.6"] {
            XCTAssertNil(PlaybackDiagnostics(
                audioPipelineDescription: pipeline, mode: .plozzigen
            ).audioEncodingDescription)
        }
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "SpatialAudioLayoutTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }
}

import XCTest
@testable import CoreModels

final class VideoZoomDefaultSettingsTests: XCTestCase {
    func testTransferredTitleZoomOnlyAppliesToTheDeviceTypeThatChoseIt() throws {
        let suite = "TitleZoom-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = SeriesTrackPreferenceStore(defaults: defaults)
        func memory(_ store: SeriesTrackPreferenceStore, _ platform: VideoZoomDefaults.Platform) -> SeriesTrackMemory {
            .init(store: store, accountFallbackID: "account", rememberAudio: true,
                  rememberSubtitle: true, zoomPlatform: platform)
        }
        let tablet = memory(source, .tablet)
        let movie = MediaItem(id: "film", title: "Film", kind: .movie)
        let episode = MediaItem(id: "first", title: "First", kind: .episode, seriesID: "show")
        let next = MediaItem(id: "next", title: "Next", kind: .episode, seriesID: "show")
        source.setVideoZoom(.init(mode: .fill), forKey: try XCTUnwrap(tablet.localKey(for: movie)))
        XCTAssertNil(tablet.rememberedVideoZoom(for: movie))
        tablet.recordAudioSelection(language: "fr", for: movie)
        let custom = VideoZoomPreference(mode: .custom, customPercent: 125)
        tablet.recordVideoZoom(custom, for: movie)
        tablet.recordVideoZoom(custom, for: episode)
        let snapshot = ProfileSettingsTransfer.capture(namespace: nil, defaults: defaults)
        ProfileSettingsTransfer.apply(snapshot, namespace: "restored", defaults: defaults)
        let restored = SeriesTrackPreferenceStore(defaults: defaults, namespace: "restored")
        let tv = memory(restored, .television)
        XCTAssertEqual(tv.rememberedAudioLanguage(for: movie), "fr")
        XCTAssertNil(tv.rememberedVideoZoom(for: movie))
        XCTAssertNil(tv.rememberedVideoZoom(for: next))
        tv.recordVideoZoom(.init(mode: .fit), for: movie)
        XCTAssertEqual(tv.rememberedVideoZoom(for: movie)?.mode, .fit)
        XCTAssertNil(memory(restored, .phone).rememberedVideoZoom(for: movie))
        XCTAssertEqual(memory(restored, .tablet).rememberedVideoZoom(for: movie), custom)
        XCTAssertEqual(memory(restored, .tablet).rememberedVideoZoom(for: next), custom)
    }

    func testNewOlderAndPartialSettingsUseNormalDefaults() throws {
        for platform in VideoZoomDefaults.Platform.allCases {
            XCTAssertEqual(PlaybackSettings.default.videoZoom[platform].mode, .fit)
        }
        let old = try JSONDecoder().decode(PlaybackSettings.self, from: Data(#"{"backgroundAudio":true}"#.utf8))
        XCTAssertTrue(old.backgroundAudio)
        for platform in VideoZoomDefaults.Platform.allCases {
            XCTAssertEqual(old.videoZoom[platform].mode, .fit)
        }
        let partial = try JSONDecoder().decode(
            PlaybackSettings.self,
            from: Data(#"{"videoZoom":{"phone":{"mode":0}},"backgroundAudio":true}"#.utf8)
        )
        XCTAssertEqual(partial.videoZoom.phone.mode, .fit)
        XCTAssertEqual(partial.videoZoom.tablet.mode, .fit)
        XCTAssertEqual(partial.videoZoom.television.mode, .fit)
        XCTAssertTrue(partial.backgroundAudio)
    }

    func testLegacyAutoCropDefaultsResetPerProfileButNewOptInsSurviveReloadAndTransfer() throws {
        let suite = "VideoZoomMigration-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = Data(#"""
        {"backgroundAudio":true,"videoZoom":{
          "phone":{"mode":4,"pictureFitsInsideSafeArea":true},
          "tablet":{"mode":4},"television":{"mode":4}}}
        """#.utf8)
        defaults.set(legacy, forKey: "com.plozz.playbackSettings")
        defaults.set(legacy, forKey: "com.plozz.playbackSettings.guest")
        let primary = PlaybackSettingsStore(defaults: defaults)
        var settings = primary.load()
        for platform in VideoZoomDefaults.Platform.allCases {
            XCTAssertEqual(settings.videoZoom[platform].mode, .fit)
        }
        XCTAssertTrue(settings.backgroundAudio)
        XCTAssertTrue(settings.videoZoom.phone.pictureFitsInsideSafeArea)
        settings.videoZoom.phone.mode = .picture
        primary.save(settings)
        XCTAssertEqual(primary.load().videoZoom.phone.mode, .picture)
        XCTAssertEqual(PlaybackSettingsStore(defaults: defaults, namespace: "guest").load().videoZoom.phone.mode, .fit)

        for namespace in [nil, "guest"] as [String?] {
            let snapshot = ProfileSettingsTransfer.capture(namespace: namespace, defaults: defaults)
            ProfileSettingsTransfer.apply(snapshot, namespace: "restored", defaults: defaults)
            let restored = PlaybackSettingsStore(defaults: defaults, namespace: "restored").load()
            XCTAssertEqual(restored.videoZoom.phone.mode, namespace == nil ? .picture : .fit)
            XCTAssertTrue(restored.videoZoom.phone.pictureFitsInsideSafeArea)
            XCTAssertTrue(restored.backgroundAudio)
        }
    }

    @MainActor
    func testPlatformChoicesPersistAndTransferWithoutChangingOtherProfiles() throws {
        let suite = "VideoZoomDefaults-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let primary = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults))
        let guestStore = PlaybackSettingsStore(defaults: defaults, namespace: "guest")
        let guest = PlaybackSettingsModel(store: guestStore)
        guest.settings.videoZoom[.phone] = .init(mode: .fit, pictureFitsInsideSafeArea: true)
        guest.settings.videoZoom[.tablet] = .init(mode: .custom, customPercent: 117)
        guest.settings.videoZoom[.television] = .init(mode: .fill)
        primary.settings.videoZoom[.phone] = .init(mode: .stretch)
        XCTAssertEqual(PlaybackSettingsModel(store: guestStore).settings.videoZoom, guest.settings.videoZoom)
        let snapshot = ProfileSettingsTransfer.capture(namespace: "guest", defaults: defaults)
        ProfileSettingsTransfer.apply(snapshot, namespace: "restored", defaults: defaults)
        let restored = PlaybackSettingsStore(defaults: defaults, namespace: "restored").load()
        XCTAssertEqual(restored.videoZoom, guest.settings.videoZoom)
        XCTAssertEqual(PlaybackSettingsStore(defaults: defaults).load().videoZoom.phone.mode, .stretch)
        XCTAssertEqual(restored.videoZoom.phone.mode, .fit)
        XCTAssertTrue(restored.videoZoom.phone.pictureFitsInsideSafeArea)
        XCTAssertFalse(restored.videoZoom.tablet.pictureFitsInsideSafeArea)
        XCTAssertEqual(restored.videoZoom.tablet.customPercent, 117)
        XCTAssertEqual(restored.videoZoom.television.mode, .fill)
    }
}

import XCTest
@testable import CoreModels

final class HeroBackgroundSettingsTests: XCTestCase {
    func testSavedTrailerSettingsKeepFullGainAndIndependentMuteDefaults() throws {
        let data = Data(#"{"homeTrailerMuted":true,"detailTrailerMuted":false}"#.utf8)
        let saved = try JSONDecoder().decode(HeroBackgroundSettings.self, from: data)
        XCTAssertEqual(saved.trailerVolume.gain, 1)
        XCTAssertTrue(saved.homeTrailerMuted)
        XCTAssertFalse(saved.detailTrailerMuted)
        let legacy = try JSONDecoder().decode(
            HeroBackgroundSettings.self, from: Data(#"{"mode":"trailer","trailerMuted":false}"#.utf8)
        )
        XCTAssertEqual(legacy.trailerVolume.gain, 1)
        XCTAssertFalse(legacy.homeTrailerMuted)
        XCTAssertFalse(legacy.detailTrailerMuted)
    }

    func testTrailerPolicyPreservesIndependentSurfacePreferences() throws {
        for policy in TrailerSourcePolicy.allCases {
            for mode in HeroBackgroundMode.allCases {
                for homeEnabled in [false, true] {
                    let settings = HeroBackgroundSettings(
                        homeTrailerEnabled: homeEnabled, detailMode: mode, trailerSources: policy
                    )
                    XCTAssertEqual(settings.homeTrailerPlaybackEnabled, homeEnabled && policy != .off)
                    XCTAssertEqual(settings.detailTrailerEnabled, mode == .trailer && policy != .off)
                    XCTAssertEqual(settings.showsTrailerVolume, policy != .off && (homeEnabled || mode == .trailer))
                    XCTAssertEqual(settings.themeMusicEnabled, mode == .themeMusic)
                    XCTAssertEqual(settings.effectiveDetailMode, mode == .trailer && policy == .off ? .off : mode)
                    XCTAssertTrue(settings.availableDetailModes.contains(settings.effectiveDetailMode))
                    XCTAssertEqual(try JSONDecoder().decode(
                        HeroBackgroundSettings.self, from: JSONEncoder().encode(settings)
                    ), settings)
                }
            }
        }
        var settings = HeroBackgroundSettings()
        settings.trailerSources = .off
        XCTAssertTrue(settings.homeTrailerEnabled)
        XCTAssertEqual(settings.detailMode, .trailer)
        settings.trailerSources = .serverOnly
        XCTAssertTrue(settings.homeTrailerPlaybackEnabled)
        XCTAssertTrue(settings.detailTrailerEnabled)
    }

    func testTrailerPolicyMigrationRetainsPreviouslyAvailableSources() throws {
        for json in [
            #"{}"#, #"{"homeTrailerEnabled":false,"detailMode":"themeMusic"}"#,
            #"{"trailerSources":"future-value"}"#, #"{"trailerSources":42}"#
        ] {
            let settings = try JSONDecoder().decode(HeroBackgroundSettings.self, from: Data(json.utf8))
            XCTAssertEqual(settings.trailerSources, .serverAndYouTube)
        }
    }

    func testTrailerSourcesAreProfileScoped() throws {
        let suite = "TrailerPolicy.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = HeroBackgroundSettingsStore(defaults: defaults)
        let second = HeroBackgroundSettingsStore(defaults: defaults, namespace: "second")
        XCTAssertEqual(first.load().trailerVolume.level, 0.25)
        first.save(HeroBackgroundSettings(trailerSources: .off, trailerVolume: .off))
        second.save(HeroBackgroundSettings(trailerSources: .serverOnly, trailerVolume: .init(0.73)))
        XCTAssertEqual(first.load().trailerSources, .off)
        XCTAssertEqual(second.load().trailerSources, .serverOnly)
        XCTAssertEqual(first.load().trailerVolume.level, 0)
        XCTAssertEqual(second.load().trailerVolume.level, 0.73)
    }

    func testTrailerSearchUsesSharedDestinationOutsideHomePrerequisites() {
        for id in ["cinema-previews", "trailer-sources", "hero-trailers", "hero-trailers-muted",
                   "detail-background", "detail-trailer-muted", "trailer-volume", "theme-music-volume"] {
            XCTAssertEqual(SettingsSearchCatalog.entries.first { $0.id == id }?.page, .heroTrailers)
            XCTAssertFalse(SettingsSearchCatalog.carouselHeroTargets.contains(id))
        }
    }

    func testDefaultsAreMutedTrailerOnBothSurfaces() {
        let d = HeroBackgroundSettings.default
        XCTAssertTrue(d.homeTrailerEnabled)
        XCTAssertTrue(d.homeTrailerMuted)
        XCTAssertEqual(d.detailMode, .trailer)
        XCTAssertTrue(d.detailTrailerMuted)
        XCTAssertTrue(d.detailTrailerEnabled)
        XCTAssertFalse(d.themeMusicEnabled)
    }

    func testDetailModesAreMutuallyExclusive() {
        for mode in HeroBackgroundMode.allCases {
            let s = HeroBackgroundSettings(detailMode: mode)
            XCTAssertFalse(
                s.detailTrailerEnabled && s.themeMusicEnabled,
                "Trailer and theme music may never be enabled together on the detail page"
            )
        }
    }

    func testNewFormatRoundTrips() throws {
        let s = HeroBackgroundSettings(
            homeTrailerEnabled: false, homeTrailerMuted: false,
            detailMode: .themeMusic, detailTrailerMuted: false
        )
        let back = try JSONDecoder().decode(
            HeroBackgroundSettings.self, from: JSONEncoder().encode(s)
        )
        XCTAssertEqual(back, s)
    }

    // MARK: Migration from the legacy single-mode shape

    func testLegacyThemeMusicMigratesToDetailOnlyHomeTrailerOff() throws {
        // Old blob: theme music was always a detail-page thing, and the single mode
        // wasn't `.trailer`, so the home trailer should end up OFF.
        let data = Data(#"{"mode":"themeMusic","trailerMuted":false}"#.utf8)
        let s = try JSONDecoder().decode(HeroBackgroundSettings.self, from: data)
        XCTAssertEqual(s.detailMode, .themeMusic)
        XCTAssertFalse(s.homeTrailerEnabled)
        XCTAssertFalse(s.homeTrailerMuted)
        XCTAssertFalse(s.detailTrailerMuted)
    }

    func testLegacyTrailerMigratesToBothSurfaces() throws {
        let data = Data(#"{"mode":"trailer","trailerMuted":true}"#.utf8)
        let s = try JSONDecoder().decode(HeroBackgroundSettings.self, from: data)
        XCTAssertEqual(s.detailMode, .trailer)
        XCTAssertTrue(s.homeTrailerEnabled)     // old mode was .trailer
        XCTAssertTrue(s.homeTrailerMuted)
        XCTAssertTrue(s.detailTrailerMuted)
    }

    func testLenientDecodeFallsBackForUnknownMode() throws {
        let data = Data(#"{"mode":"future-mode"}"#.utf8)
        let s = try JSONDecoder().decode(HeroBackgroundSettings.self, from: data)
        XCTAssertEqual(s, .default)
    }

    func testStoreMigratesExistingThemeMusicOptIn() {
        let suite = "HeroBackgroundSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = ThemeMusicSettings(isEnabled: true, volume: .low)
        defaults.set(
            try! JSONEncoder().encode(legacy),
            forKey: "com.plozz.themeMusicSettings"
        )
        XCTAssertEqual(
            HeroBackgroundSettingsStore(defaults: defaults).load().detailMode,
            .themeMusic
        )
    }

    func testSilentThemeMusicMigrationPreservesModesInEitherLoadOrder() throws {
        for mode in HeroBackgroundMode.allCases {
            for themeLoadsFirst in [false, true] {
                let suite = "HeroBackgroundSettingsTests.\(UUID().uuidString)"
                let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                let backgroundStore = HeroBackgroundSettingsStore(defaults: defaults)
                let musicStore = ThemeMusicSettingsStore(defaults: defaults)
                var expected = HeroBackgroundSettings(
                    homeTrailerEnabled: false, homeTrailerMuted: false,
                    detailMode: mode, detailTrailerMuted: false
                )
                backgroundStore.save(expected)
                defaults.set(Data(#"{"isEnabled":true,"volume":"off"}"#.utf8), forKey: "com.plozz.themeMusicSettings")

                if themeLoadsFirst {
                    XCTAssertEqual(musicStore.load(), .default)
                } else {
                    _ = backgroundStore.load()
                }
                if mode == .themeMusic { expected.detailMode = .off }
                XCTAssertEqual(backgroundStore.load(), expected)
                XCTAssertEqual(musicStore.load(), .default)
                XCTAssertEqual(
                    try JSONDecoder().decode(
                        HeroBackgroundSettings.self,
                        from: XCTUnwrap(defaults.data(forKey: "com.plozz.heroBackgroundSettings"))
                    ),
                    expected
                )

                expected.detailMode = .themeMusic
                backgroundStore.save(expected)
                XCTAssertEqual(backgroundStore.load(), expected, "A later explicit opt-in must persist.")
                XCTAssertEqual(musicStore.load().volume, .default)
            }
        }
    }

    func testLegacySilentOptInMigratesOnlyItsOwnProfile() throws {
        let suite = "HeroBackgroundSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let music = ThemeMusicSettingsStore(defaults: defaults)
        let otherMusic = ThemeMusicSettingsStore(defaults: defaults, namespace: "other")
        let background = HeroBackgroundSettingsStore(defaults: defaults)
        let otherBackground = HeroBackgroundSettingsStore(defaults: defaults, namespace: "other")
        defaults.set(Data(#"{"isEnabled":true,"volume":"off"}"#.utf8), forKey: "com.plozz.themeMusicSettings")
        otherMusic.save(ThemeMusicSettings(isEnabled: true, volume: .high))

        XCTAssertEqual(music.load(), .default)
        XCTAssertEqual(background.load().detailMode, .off)
        XCTAssertEqual(otherMusic.load(), ThemeMusicSettings(isEnabled: true, volume: .high))
        XCTAssertEqual(otherBackground.load().detailMode, .themeMusic)

        defaults.set(Data(#"{"isEnabled":true,"volume":"off"}"#.utf8), forKey: "com.plozz.themeMusicSettings.other")
        XCTAssertEqual(otherBackground.load().detailMode, .off)
        XCTAssertEqual(otherMusic.load(), .default)
        XCTAssertEqual(background.load().detailMode, .off)
        XCTAssertEqual(music.load(), .default)
    }

    func testSliderSilenceDoesNotMigrateOrResetBackgroundMode() throws {
        let suite = "ThemeMusicSliderSilence.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let music = ThemeMusicSettingsStore(defaults: defaults)
        let background = HeroBackgroundSettingsStore(defaults: defaults)
        background.save(HeroBackgroundSettings(detailMode: .themeMusic))
        music.save(ThemeMusicSettings(isEnabled: true, volume: ThemeMusicVolume(0)))
        XCTAssertEqual(background.load().detailMode, .themeMusic)
        XCTAssertEqual(music.load().volume.level, 0)
        XCTAssertTrue(music.load().isEnabled)
    }
}

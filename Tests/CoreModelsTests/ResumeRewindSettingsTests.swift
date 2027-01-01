import XCTest
@testable import CoreModels

final class ResumeRewindSettingsTests: XCTestCase {

    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "ResumeRewindSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    // MARK: - ResumeRewindInterval enum

    func testResumeConfirmationDefaultsOffForNewAndExistingProfiles() throws {
        XCTAssertFalse(PlaybackSettings.default.askBeforeResuming)
        let legacy = try JSONSerialization.data(withJSONObject: [
            "resumeRewindInterval": 10,
            "autoPlayNextEpisode": false
        ])
        let settings = try JSONDecoder().decode(PlaybackSettings.self, from: legacy)
        XCTAssertFalse(settings.askBeforeResuming)
        XCTAssertFalse(settings.autoPlayNextEpisode)
        XCTAssertEqual(settings.resumeRewindInterval, .ten)
    }

    func testResumeConfirmationRequiresOptInAndProgressWithoutExplicitRestart() {
        for enabled in [false, true] {
            let settings = PlaybackSettings(askBeforeResuming: enabled)
            let positions: [TimeInterval?] = [nil, -1, 0, 1, 1.01, 120]
            for position in positions {
                XCTAssertEqual(
                    settings.shouldAskBeforeResuming(at: position),
                    enabled && (position ?? 0) > 1
                )
                XCTAssertFalse(settings.shouldAskBeforeResuming(at: position, fromBeginning: true))
            }
        }
    }

    func testResumeConfirmationRoundTripsWithoutChangingRewind() throws {
        let settings = PlaybackSettings(resumeRewindInterval: .thirty, askBeforeResuming: true)
        let decoded = try JSONDecoder().decode(PlaybackSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)
        XCTAssertTrue(decoded.askBeforeResuming)
        XCTAssertEqual(decoded.resumeRewindInterval, .thirty)
    }

    @MainActor
    func testResumeConfirmationPersistsAndRemainsProfileScoped() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let primary = PlaybackSettingsStore(defaults: defaults)
        let guest = PlaybackSettingsStore(defaults: defaults, namespace: "guest")
        let model = PlaybackSettingsModel(store: guest)
        model.settings.askBeforeResuming = true
        XCTAssertTrue(PlaybackSettingsModel(store: guest).settings.askBeforeResuming)
        XCTAssertFalse(PlaybackSettingsModel(store: primary).settings.askBeforeResuming)
        model.settings.askBeforeResuming = false
        XCTAssertFalse(PlaybackSettingsModel(store: guest).settings.askBeforeResuming)
    }

    func testAllCasesHaveDistinctRawValues() {
        let raws = ResumeRewindInterval.allCases.map(\.rawValue)
        XCTAssertEqual(raws.count, Set(raws).count, "Every case must have a unique raw value")
    }

    func testSecondsMatchesRawValue() {
        for interval in ResumeRewindInterval.allCases {
            XCTAssertEqual(interval.seconds, TimeInterval(interval.rawValue))
        }
    }

    /// Titles are read in a pinned locale: the runner's region changes the abbreviation (`en_CA` writes "0 secs.").
    private static let english = Locale(identifier: "en_US")

    func testOffIsZeroSeconds() {
        XCTAssertEqual(ResumeRewindInterval.off.seconds, 0)
        XCTAssertEqual(ResumeRewindInterval.off.title(locale: Self.english), "0 sec",
                       "Off reads as 0 sec so the range shows as 0–60 seconds")
    }

    func testSixtySecondMaximum() {
        XCTAssertEqual(ResumeRewindInterval.sixty.seconds, 60)
        XCTAssertEqual(ResumeRewindInterval.sixty.title(locale: Self.english), "60 sec")
        XCTAssertEqual(ResumeRewindInterval.allCases.map(\.rawValue).max(), 60,
                       "60s is the largest preset")
    }

    func testPresetLadderProgression() {
        XCTAssertEqual(
            ResumeRewindInterval.allCases.map(\.rawValue),
            [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 15, 20, 25, 30, 45, 60],
            "Ladder must be 1s steps through 10, then 5s to 30, then 15s to 60"
        )
    }

    func testTitleFormatsEveryPresetAsSecondsInCurrentLocale() {
        for interval in ResumeRewindInterval.allCases {
            let expected = Duration.seconds(interval.rawValue).formatted(
                .units(allowed: [.seconds], width: .abbreviated).locale(.current)
            )
            XCTAssertEqual(interval.title, expected)
        }
    }

    func testTitleReadsAsSeconds() {
        XCTAssertEqual(ResumeRewindInterval.off.title(locale: Self.english), "0 sec")
        XCTAssertEqual(ResumeRewindInterval.one.title(locale: Self.english), "1 sec")
        XCTAssertEqual(ResumeRewindInterval.twentyFive.title(locale: Self.english), "25 sec")
    }

    func testFormattedIntervalTitlesUseExplicitAppLocale() {
        let german = Locale(identifier: "de_DE")
        XCTAssertEqual(SkipInterval.ten.title(locale: german), "10 Sek.")
        XCTAssertEqual(ResumeRewindInterval.sixty.title(locale: german), "60 Sek.")
    }

    // MARK: - effectDescription helper text

    func testEffectDescriptionOff() {
        XCTAssertEqual(ResumeRewindInterval.off.effectDescription, "Rewind on resume is off.")
    }

    /// The test host has no plural catalog, so rendering the resource always selects the other
    /// form, even for one.
    func testEffectDescriptionForEachRewind() {
        XCTAssertEqual(ResumeRewindInterval.one.effectDescription,
                       "Media will resume \(1) seconds earlier.")
        XCTAssertEqual(ResumeRewindInterval.five.effectDescription,
                       "Media will resume \(5) seconds earlier.")
        XCTAssertEqual(ResumeRewindInterval.thirty.effectDescription,
                       "Media will resume \(30) seconds earlier.")
        XCTAssertEqual(ResumeRewindInterval.sixty.effectDescription,
                       "Media will resume \(60) seconds earlier.")
    }

    // MARK: - applied(to:) maths

    func testAppliedRewindsFromResumePoint() {
        XCTAssertEqual(ResumeRewindInterval.five.applied(to: 100), 95)
        XCTAssertEqual(ResumeRewindInterval.ten.applied(to: 100), 90)
        XCTAssertEqual(ResumeRewindInterval.thirty.applied(to: 100), 70)
        XCTAssertEqual(ResumeRewindInterval.sixty.applied(to: 100), 40)
    }

    func testOffNeverRewinds() {
        XCTAssertEqual(ResumeRewindInterval.off.applied(to: 100), 100)
        XCTAssertEqual(ResumeRewindInterval.off.applied(to: 0), 0)
    }

    func testStartOverPositionIsNeverRewound() {
        XCTAssertEqual(ResumeRewindInterval.five.applied(to: 0), 0)
        XCTAssertEqual(ResumeRewindInterval.ten.applied(to: -5), -5)
    }

    func testResumeSmallerThanRewindClampsToZero() {
        XCTAssertEqual(ResumeRewindInterval.ten.applied(to: 3), 0)
        XCTAssertEqual(ResumeRewindInterval.five.applied(to: 5), 0)
    }

    // MARK: - PlaybackSettings defaults

    func testDefaultResumeRewindIsFive() {
        XCTAssertEqual(PlaybackSettings.default.resumeRewindInterval, .five)
    }

    // MARK: - Round-trip persistence

    func testRoundTripsResumeRewind() {
        let (defaults, _) = makeDefaults()
        let store = PlaybackSettingsStore(defaults: defaults)
        var settings = store.load()
        settings.resumeRewindInterval = .thirty
        store.save(settings)

        let loaded = store.load()
        XCTAssertEqual(loaded.resumeRewindInterval, .thirty)
        XCTAssertEqual(loaded.skipForwardInterval, .ten)
        XCTAssertTrue(loaded.syncWatchAcrossServers)
    }

    func testCanBeTurnedOff() {
        let (defaults, _) = makeDefaults()
        let store = PlaybackSettingsStore(defaults: defaults)
        var settings = store.load()
        settings.resumeRewindInterval = .off
        store.save(settings)

        XCTAssertEqual(store.load().resumeRewindInterval, .off)
    }

    // MARK: - Upgrade-safe decoding

    func testLegacyPayloadWithoutResumeRewindDefaultsToFive() throws {
        let (defaults, _) = makeDefaults()
        let key = SettingsKey.scoped("com.plozz.playbackSettings", namespace: nil)
        let legacy = try JSONSerialization.data(
            withJSONObject: ["skipIntros": "on", "syncWatchAcrossServers": true]
        )
        defaults.set(legacy, forKey: key)

        let store = PlaybackSettingsStore(defaults: defaults)
        let loaded = store.load()
        XCTAssertEqual(loaded.skipIntros, .on, "Existing field preserved")
        XCTAssertEqual(loaded.resumeRewindInterval, .five,
                       "Missing field must default to 5s — resume rewind is on for upgrades too")
    }

    // MARK: - Per-profile independence

    func testPerProfileResumeRewindIsIndependent() {
        let (defaults, _) = makeDefaults()
        let primary = PlaybackSettingsStore(defaults: defaults, namespace: nil)
        let guest = PlaybackSettingsStore(defaults: defaults, namespace: "guest-profile")

        var guestSettings = PlaybackSettings.default
        guestSettings.resumeRewindInterval = .off
        guest.save(guestSettings)

        XCTAssertEqual(guest.load().resumeRewindInterval, .off)
        XCTAssertEqual(primary.load().resumeRewindInterval, .five)
    }

    // MARK: - Codable round-trip (direct)

    func testCodableRoundTrip() throws {
        var original = PlaybackSettings.default
        original.resumeRewindInterval = .fifteen

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(PlaybackSettings.self, from: data)
        XCTAssertEqual(decoded, original)
    }
}

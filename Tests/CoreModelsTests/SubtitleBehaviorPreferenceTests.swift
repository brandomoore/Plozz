import XCTest
@testable import CoreModels

final class SubtitleBehaviorPreferenceTests: XCTestCase {
    func testDefaultsAreNonSDHNonForced() {
        let d = SubtitleBehavior.default
        XCTAssertEqual(d.hearingImpairedPreference, .preferNonSDH)
        XCTAssertEqual(d.forcedSearchPreference, .preferNonForced)
        XCTAssertEqual(d.searchPreference, .default)
    }

    func testCodableRoundTripPreservesPreferences() throws {
        let behavior = SubtitleBehavior(
            subtitleMode: .all,
            preferredSubtitleLanguage: "de",
            autoDownloadSubtitles: true,
            useOpenSubtitles: true,
            hearingImpairedPreference: .onlySDH,
            forcedSearchPreference: .preferForced
        )
        let data = try JSONEncoder().encode(behavior)
        let decoded = try JSONDecoder().decode(SubtitleBehavior.self, from: data)
        XCTAssertEqual(decoded, behavior)
        XCTAssertEqual(decoded.searchPreference.hearingImpaired, .onlySDH)
        XCTAssertEqual(decoded.searchPreference.forced, .preferForced)
    }

    func testDecodesLegacyBlobWithoutNewKeys() throws {
        let legacy = #"{"subtitleMode":"all","autoDownloadSubtitles":true}"#
        let decoded = try JSONDecoder().decode(SubtitleBehavior.self, from: Data(legacy.utf8))
        XCTAssertTrue(decoded.autoDownloadSubtitles)
        XCTAssertFalse(decoded.useOpenSubtitles, "Server download consent is not third-party search consent")
        XCTAssertEqual(decoded.hearingImpairedPreference, .preferNonSDH)
        XCTAssertEqual(decoded.forcedSearchPreference, .preferNonForced)
    }

    func testPlexParameterValuesMirrorPlexLevels() {
        XCTAssertEqual(HearingImpairedPreference.preferNonSDH.plexParameterValue, 0)
        XCTAssertEqual(HearingImpairedPreference.preferSDH.plexParameterValue, 1)
        XCTAssertEqual(HearingImpairedPreference.onlySDH.plexParameterValue, 2)
        XCTAssertEqual(HearingImpairedPreference.onlyNonSDH.plexParameterValue, 3)
        XCTAssertEqual(ForcedSubtitlePreference.preferNonForced.plexParameterValue, 0)
        XCTAssertEqual(ForcedSubtitlePreference.onlyForced.plexParameterValue, 2)
    }

    func testResolvedForcedOnlyForcesOnlyForced() {
        let pref = SubtitleSearchPreference(hearingImpaired: .preferSDH, forced: .preferNonForced)
        XCTAssertEqual(pref.resolvedForcedOnly(mode: .forcedOnly).forced, .onlyForced)
        XCTAssertEqual(pref.resolvedForcedOnly(mode: .forcedOnly).hearingImpaired, .preferSDH)
        XCTAssertEqual(pref.resolvedForcedOnly(mode: .all).forced, .preferNonForced)
    }
}

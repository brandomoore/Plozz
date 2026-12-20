import CoreUI
import XCTest

final class ProfileSettingsCategoryTests: XCTestCase {
    func testProfileCategoriesHaveOneCrossPlatformOrder() {
        var expected: [ProfileSettingsCategory] = [.playback, .subtitles, .trailersAndMusic, .liveTV]
        #if os(iOS) || os(macOS)
        expected += [.downloads, .appearance, .editHome, .navigation, .detail, .ratingsAndSpoilers]
        #else
        expected.append(.appearance)
        #if os(tvOS)
        expected.append(.customizeHome)
        #endif
        expected.append(.screensNavigation)
        #endif
        expected += [.language, .libraries, .trackers, .seerr]
        let grouped = ProfileSettingsCategory.Section.allCases.flatMap {
            $0.categories(isKids: false, showsParentalControls: false)
        }
        XCTAssertEqual(grouped, expected)
        XCTAssertEqual(ProfileSettingsCategory.allCases, expected)
        XCTAssertEqual(Set(ProfileSettingsCategory.allCases.map(\.id)).count, expected.count)
    }

    func testKidsKeepLanguageButOnlySeeUnrestrictedConnections() {
        let personal = ProfileSettingsCategory.Section.personalization
        XCTAssertEqual(personal.categories(isKids: true, showsParentalControls: true).last, .language)
        let connections = ProfileSettingsCategory.Section.connections
        XCTAssertEqual(connections.categories(isKids: true, showsParentalControls: true), [.trackers])
        XCTAssertEqual(connections.categories(isKids: true, showsParentalControls: false), [.libraries, .trackers])
    }

    func testSummariesDescribeTheirGroupsRatherThanAnUnrelatedScope() {
        XCTAssertNotNil(ProfileSettingsCategory.appearance.summary)
        #if os(iOS) || os(macOS)
        XCTAssertNotNil(ProfileSettingsCategory.navigation.summary)
        XCTAssertNotNil(ProfileSettingsCategory.libraries.summary)
        #else
        XCTAssertNotNil(ProfileSettingsCategory.screensNavigation.summary)
        XCTAssertEqual(
            ProfileSettingsCategory.trackers.summary,
            "Trakt, Simkl, WeTrakr, AniList, MyAnimeList, Last.fm"
        )
        XCTAssertNil(ProfileSettingsCategory.libraries.summary, "Libraries uses the actual included sources.")
        #endif
        XCTAssertTrue(ProfileSettingsCategory.allCases.allSatisfy { !$0.symbol.isEmpty })
    }
}

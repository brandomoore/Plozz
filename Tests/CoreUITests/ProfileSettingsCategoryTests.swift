import CoreUI
import XCTest

final class ProfileSettingsCategoryTests: XCTestCase {
    func testProfileCategoriesHaveOneCrossPlatformOrder() {
        var expected: [ProfileSettingsCategory] = [.playback, .subtitles, .trailersAndMusic, .liveTV]
        #if os(iOS)
        expected += [.downloads, .appearance, .editHome, .navigation, .detail, .ratingsAndSpoilers, .libraries]
        #else
        expected += [.libraries, .appearance]
        #if os(tvOS)
        expected.append(.customizeHome)
        #endif
        expected.append(.screensNavigation)
        #endif
        expected += [.trackers, .seerr, .language]
        XCTAssertEqual(ProfileSettingsCategory.allCases, expected)
        XCTAssertEqual(Set(ProfileSettingsCategory.allCases.map(\.id)).count, expected.count)
    }

    func testSummariesDescribeTheirGroupsRatherThanAnUnrelatedScope() {
        XCTAssertNotNil(ProfileSettingsCategory.appearance.summary)
        #if os(iOS)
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

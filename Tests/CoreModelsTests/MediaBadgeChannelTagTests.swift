import CoreModels
import XCTest

/// Live TV's provider tags use the detail pages' badges: a picture size filled, anything else outlined.
final class MediaBadgeChannelTagTests: XCTestCase {
    func testPictureSizesAreResolutionBadgesAndOtherTagsAreSpecs() {
        for size in ["4K", "UHD", "1080p", "720p", "HD", "FHD", "SD"] {
            XCTAssertEqual(MediaBadge.channelTag(size).style, .prominent, size)
        }
        for tag in ["EN", "CA", "MC", "60fps", "HEVC"] {
            XCTAssertEqual(MediaBadge.channelTag(tag).style, .spec, tag)
        }
        XCTAssertEqual(MediaBadge.channelTag("1080p").label, "1080p", "the provider's spelling is kept")
        XCTAssertEqual(MediaBadge.channelTag("EN", isLanguage: true).style, .audio, "a language is an audio badge")
    }
}

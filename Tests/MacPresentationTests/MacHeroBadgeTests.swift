import CoreModels
import XCTest
@testable import AppShellMac

final class MacHeroBadgeTests: XCTestCase {
    func testSelectedFileReplacesAllFormatsIncludingWhenItsMetadataIsEmpty() {
        let original = MediaVersion(id: "original", width: 3840, videoRange: "HDR10", audioChannels: 8)
        let alternate = MediaVersion(id: "alternate", height: 720, videoRange: "SDR")
        let unknown = MediaVersion(id: "unknown", fileName: "Title.4K.HDR.mkv")
        var item = MediaItem(id: "movie", title: "River", kind: .movie,
                             mediaInfo: .init(video: .init(width: 3840, videoRangeType: "HDR10")),
                             versions: [original, alternate, unknown], selectedVersionID: alternate.id)

        XCTAssertEqual(MacHeroCopy.formats(for: item, version: nil).map(\.label), ["720p", "SDR"])
        XCTAssertEqual(MacHeroCopy.formats(for: item, version: original).map(\.label), ["4K", "HDR10", "7.1"])
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: unknown).isEmpty)
        item.selectedVersionID = "removed"
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: nil).isEmpty)
    }

    func testSingleFilePrefersRichStreamFactsWithoutRepeatingThemInCopy() {
        let metadata = MediaSourceMetadata(video: .init(width: 3840, videoRangeType: "DOVIWithHDR10"),
                                           audio: .init(codec: "eac3", channels: 6))
        var item = MediaItem(id: "episode", title: "The crossing", kind: .episode, seasonNumber: 1,
                             episodeNumber: 3, officialRating: "TV-G", genres: ["Adventure"], mediaInfo: metadata,
                             versions: [.init(id: "only", width: 3840)])
        XCTAssertEqual(MacHeroCopy.formats(for: item, version: nil).map(\.accessibilityText),
                       ["4K", "Dolby Vision HDR10", "Dolby Digital+ 5.1"])
        let copy = MacHeroCopy(item: item, detail: true, spoilers: .init(isEnabled: true))
        XCTAssertEqual(copy.facts, "S1 E3")
        item.mediaInfo = nil
        XCTAssertEqual(MacHeroCopy.formats(for: item, version: nil).map(\.label), ["4K"])
    }

    func testForeignExternalAndUnplayableFilesSupplyNoFormats() {
        let foreign = MediaVersion(id: "file", height: 720, sourceAccountID: "other")
        var item = MediaItem(id: "movie", title: "River", kind: .movie,
                             mediaInfo: .init(video: .init(width: 3840)), sourceAccountID: "current",
                             versions: [foreign])
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: foreign).isEmpty)
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: nil).isEmpty)
        item.versions = [.init(id: "link", height: 1080, container: "strmlnk")]
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: nil).isEmpty)
        item.versions = []
        XCTAssertEqual(MacHeroCopy.formats(for: item, version: nil).map(\.label), ["4K"])
        item.locallyValidatedPlayableSource = false
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: nil).isEmpty)
    }

    @MainActor
    func testScoresKeepServerOrderAndDistinctLabelsButOmitDuplicatesAndInvalidNumbers() {
        let server = ExternalRating(source: .provider, value: 8, scale: .outOfTen,
                                    providerDisplay: .init(sourceID: "club", name: "Film Club", value: "A", order: 1))
        let other = ExternalRating(source: .provider, value: 9, scale: .outOfTen,
                                   providerDisplay: .init(sourceID: "festival", name: "Festival", value: "9", order: 2))
        let invalid = ExternalRating(source: .critic, value: .infinity, scale: .percent)
        let badges = MacHeroBadges(ratings: [server, invalid, other, server], familyGuidanceAge: nil, formats: [])
        XCTAssertEqual(badges.ratings, [server, other])
    }
}

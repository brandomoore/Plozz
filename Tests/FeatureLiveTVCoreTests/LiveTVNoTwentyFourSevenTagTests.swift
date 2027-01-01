import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// "No 24/7" leaves the single-show loops (`US| 24/7: CLOUD BABIES`) out of a Smart Guide; other tags match as before.
@MainActor
final class LiveTVNoTwentyFourSevenTagTests: XCTestCase {
    private let us = "united-states", news = "news"
    private let loop = LiveTVFilterTagCatalog.twentyFourSevenID, noLoop = LiveTVFilterTagCatalog.noTwentyFourSevenID

    private func model() -> LiveTVModel {
        LiveTVModel(channels: [
            channel("1", "US: CNN HD", "US| NEWS"), channel("2", "US: FOX NEWS", "US| NEWS"),
            channel("3", "24/7: CLOUD BABIES", "US| 24/7 KIDS"), channel("4", "24/7: SPIN CITY", "US| 24/7 COMEDY"),
            channel("5", "UK: BBC One", "UK| NEWS"), channel("6", "UK: 24/7 PEPPA PIG", "UK| 24/7 KIDS")
        ])
    }

    private func channel(_ id: String, _ name: String, _ group: String) -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: Int(id) ?? 1, name: name, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "",
            groups: [group])
    }

    func testCatalogOffersNoTwentyFourSevenAfterTwentyFourSeven() throws {
        XCTAssertEqual(noLoop, "no-24-7")
        let channels = LiveTVFilterTagCatalog.tags(in: .channels).map(\.id)
        let index = try XCTUnwrap(channels.firstIndex(of: loop))
        XCTAssertEqual(channels[index + 1], noLoop)
        XCTAssertEqual(LiveTVFilterTagCatalog.opposite(of: noLoop), loop)
        XCTAssertEqual(LiveTVFilterTagCatalog.opposite(of: loop), noLoop)
        XCTAssertNil(LiveTVFilterTagCatalog.opposite(of: us))
    }

    func testExclusionIsItsOwnGroupAndNamed() {
        XCTAssertEqual(LiveTVFilterTagCatalog.groups(of: ["4k", noLoop, us]), [["4k"], [noLoop], [us]],
                       "No 24/7 never widens 4K")
        XCTAssertEqual(LiveTVFilterTagCatalog.name(for: [us, noLoop]), "US · No 24/7")
    }

    func testNoTwentyFourSevenDropsLoopsFromACountry() {
        let model = model()
        XCTAssertEqual(model.matchingChannelIDs(tagIDs: [us]), ["1", "2", "3", "4"], "unchanged without the exclusion")
        XCTAssertEqual(model.matchingChannelIDs(tagIDs: [us, noLoop]), ["1", "2"])
        XCTAssertEqual(model.matchingChannelCount(tagIDs: [us, noLoop]), 2)
        XCTAssertEqual(model.matchingChannelIDs(tagIDs: [noLoop]), ["1", "2", "5"], "alone: every channel but the loops")
        XCTAssertEqual(model.matchingChannelIDs(tagIDs: [loop, us]), ["3", "4"])
    }

    func testPickerCountsBothSidesWhileOneIsPicked() throws {
        let model = model()
        func count(_ id: String, selected: [String]) -> Int? {
            model.filterTagSections(region: nil, selectedTagIDs: selected)
                .first { $0.id == LiveTVFilterTag.Section.channels.rawValue }?.tags.first { $0.tag.id == id }?.count
        }
        XCTAssertEqual(count(noLoop, selected: []), 3)
        XCTAssertEqual(count(noLoop, selected: [us]), 2)
        XCTAssertEqual(count(loop, selected: [us, noLoop]), 2, "24/7 stays offered, counted as if No 24/7 were not picked")
        XCTAssertEqual(count(noLoop, selected: [us, loop]), 2)
    }
}

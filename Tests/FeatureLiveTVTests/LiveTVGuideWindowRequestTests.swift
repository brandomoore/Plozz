#if DEBUG && canImport(SwiftUI)
import FeatureLiveTVCore
import Foundation
import XCTest
@testable import FeatureLiveTV

@MainActor
final class LiveTVGuideWindowRequestTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testLargeCatalogOnlyRequestsTheCurrentNeighborhood() throws {
        let rows = (0..<5_000).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        for (anchor, expected) in [(0, 0..<48), (2_500, 2_497..<2_545), (4_999, 4_952..<5_000)] {
            let value = try XCTUnwrap(request(rows: rows, anchorIndex: anchor))
            XCTAssertEqual(value.channelIDs, expected.map { "channel-\($0)" })
            XCTAssertEqual(value.range.duration, 21_600)
        }
    }

    func testRepeatedSectionsDoNotDuplicateChannelRequests() throws {
        let rows = [
            LiveTVGuideRowID(channelID: "one", section: .recent),
            LiveTVGuideRowID(channelID: "one", section: .favorites),
            LiveTVGuideRowID(channelID: "one"),
            LiveTVGuideRowID(channelID: "two"),
        ]
        let value = try XCTUnwrap(
            request(
                rows: rows, anchorIndex: 3
            ))
        XCTAssertEqual(value.channelIDs, ["one", "two"])
    }

    func testCombinedChannelsAskForEverySourcesListings() throws {
        let rows = [LiveTVGuideRowID(channelID: "one"), LiveTVGuideRowID(channelID: "two")]
        let feeds: (String) -> [String] = { $0 == "one" ? ["one", "one-b", "one-c"] : [$0] }
        let sources = try XCTUnwrap(request(rows: rows, feeds: feeds))
        XCTAssertEqual(sources.channelIDs, ["one", "one-b", "one-c", "two"])
        XCTAssertNotEqual(sources, request(rows: rows), "Combining channels must load the listings they now share")
    }

    func testDisabledSourcesEmptyRowsAndInvalidTimesDoNotRequestData() {
        let rows = [LiveTVGuideRowID(channelID: "one")]
        XCTAssertNil(request(rows: []))
        XCTAssertNil(request(rows: rows, enabledSourceIDs: []))
        XCTAssertNil(request(rows: rows, end: start))
        XCTAssertNil(request(rows: rows, end: start.addingTimeInterval(-1)))
    }

    func testTimeAndRelevantMappingChangesInvalidateRequest() throws {
        let rows = [LiveTVGuideRowID(channelID: "one")]
        let first = try XCTUnwrap(request(rows: rows))
        let mapping = LiveTVGuideMappingOverride(guideSourceID: "guide", guideChannelID: "schedule")
        XCTAssertNotEqual(first, request(rows: rows, end: start.addingTimeInterval(43_200)))
        XCTAssertNotEqual(first, request(rows: rows, mappings: ["one": mapping]))
        XCTAssertEqual(first, request(rows: rows, mappings: ["outside-viewport": mapping]))
        XCTAssertEqual(first, request(rows: rows))
    }

    private func request(
        rows: [LiveTVGuideRowID], anchorIndex: Int? = nil,
        enabledSourceIDs: Set<String> = ["guide"], end: Date? = nil,
        mappings: [String: LiveTVGuideMappingOverride] = [:],
        feeds: (String) -> [String] = { [$0] }
    ) -> LiveTVGuideWindowRequest? {
        let imports = LiveTVImportModel(
            playlistURL: URL(string: "https://example.invalid/channels.m3u")!,
            guideURL: URL(string: "https://example.invalid/guide.xml")!
        )
        return LiveTVGuideWindowRequest(
            rows: rows, anchorIndex: anchorIndex, from: start, to: end ?? start.addingTimeInterval(21_600),
            sources: imports.guideSources, enabledSourceIDs: enabledSourceIDs, mappings: mappings,
            feeds: feeds
        )
    }
}
#endif

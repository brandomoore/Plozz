@testable import FeatureLiveTVCore
import XCTest

/// A server guide batch merges into the saved guide in order, replacing only its own channels' window.
final class LiveTVGuideMergeTests: XCTestCase {
    private func airing(_ id: String, _ channel: String, _ startMinute: Double) -> LiveTVProgram {
        let start = Date(timeIntervalSince1970: startMinute * 60)
        return LiveTVProgram(id: id, channelID: channel, title: id, subtitle: "", start: start,
                                      end: start.addingTimeInterval(30 * 60))
    }

    func testBatchReplacesItsChannelsInsideTheWindowAndKeepsGuideOrder() throws {
        let saved = [airing("a0", "a", 0), airing("b0", "b", 0), airing("a30", "a", 30), airing("b30", "b", 30),
                     airing("a90", "a", 90)].sorted(by: LiveTVProgram.guideOrder)
        let incoming = [airing("a30x", "a", 30), airing("a0", "a", 0)]
        let merged = try XCTUnwrap(LiveTVProgram.mergingGuide(
            saved, incoming: incoming, replacing: ["a"],
            from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 60 * 60)
        ))
        XCTAssertEqual(merged.map(\.id), ["a0", "b0", "a30x", "b30", "a90"])
        XCTAssertEqual(merged, merged.sorted(by: LiveTVProgram.guideOrder))
    }

    func testBatchThatBringsNothingNewChangesNothing() {
        let saved = [airing("a0", "a", 0), airing("b0", "b", 0)]
        XCTAssertNil(LiveTVProgram.mergingGuide(
            saved, incoming: [airing("a0", "a", 0)], replacing: ["a"],
            from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 60 * 60)
        ))
    }

    func testUnorderedSavedGuideIsSorted() throws {
        let saved = [airing("b30", "b", 30), airing("b0", "b", 0)]
        let merged = try XCTUnwrap(LiveTVProgram.mergingGuide(
            saved, incoming: [airing("a0", "a", 0)], replacing: ["a"],
            from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 60 * 60)
        ))
        XCTAssertEqual(merged.map(\.id), ["a0", "b0", "b30"])
    }
}

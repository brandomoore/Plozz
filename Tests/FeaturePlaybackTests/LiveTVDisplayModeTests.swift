@testable import FeaturePlayback
import CoreModels
import XCTest

@MainActor
final class LiveTVDisplayModeTests: XCTestCase {
    func testOnlyFiftyHertzAndHDRChannelsLeaveTheMenuFormat() {
        for rate in [59.94, 60, 29.97, 30, 23.976, 24] {
            XCTAssertEqual(LiveTVDisplayModePolicy.mode(range: .sdr, frameRate: rate), .menu, "\(rate) fps plays at 60 Hz")
        }
        for rate in [25, 50, 49.95] {
            XCTAssertEqual(LiveTVDisplayModePolicy.mode(range: .sdr, frameRate: rate), .sdr50, "\(rate) fps")
        }
        XCTAssertEqual(LiveTVDisplayModePolicy.mode(range: .hdr10, frameRate: 59.94), .hdr(.hdr10, refreshRate: 60))
        XCTAssertEqual(LiveTVDisplayModePolicy.mode(range: .hlg, frameRate: 50), .hdr(.hlg, refreshRate: 50))
    }

    func testUnknownFactsKeepTheCurrentMode() {
        XCTAssertNil(LiveTVDisplayModePolicy.mode(range: nil, frameRate: 50))
        XCTAssertNil(LiveTVDisplayModePolicy.mode(range: .sdr, frameRate: nil))
        XCTAssertNil(LiveTVDisplayModePolicy.mode(range: .sdr, frameRate: 0))
    }

    func testTheTVSwitchesOnlyWhenTheModeChanges() {
        var writes: [LiveTVDisplayMode] = []
        let controller = LiveTVDisplayModeController { writes.append($0) }

        controller.fullScreenChannel(range: .sdr, frameRate: 59.94)
        XCTAssertEqual(writes, [], "a 60 Hz channel never switches the TV")

        controller.fullScreenChannel(range: .sdr, frameRate: 25)
        controller.fullScreenChannel(range: .sdr, frameRate: 50)
        XCTAssertEqual(writes, [.sdr50], "one switch for the 50 Hz family")

        controller.fullScreenChannel(range: nil, frameRate: nil)
        XCTAssertEqual(controller.mode, .sdr50, "a channel still loading keeps the mode")

        controller.fullScreenChannel(range: .sdr, frameRate: 59.94)
        XCTAssertEqual(writes, [.sdr50, .menu], "a 60 Hz channel full screen goes back to the menu format")

        controller.reset()
        XCTAssertEqual(writes, [.sdr50, .menu], "already in the menu format")
    }

    #if DEBUG && canImport(UIKit)
    func testLeavingLiveTVReturnsToTheMenuFormatOnceAndAChannelChangeKeepsTheMode() async throws {
        var writes: [LiveTVDisplayMode] = []
        let group = LiveChannelOutputGroup(displayMode: LiveTVDisplayModeController { writes.append($0) })
        let first = LiveEngineSpy(), second = LiveEngineSpy()
        let id = UUID()
        group.register(first, id: id, audible: true, allowsDisplayMatching: false)
        group.displayMode.fullScreenChannel(range: .sdr, frameRate: 50)

        // Back to the guide, then another channel's preview replaces the player.
        group.unregister(id, engine: first)
        group.register(second, id: id, audible: true, allowsDisplayMatching: false)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(writes, [.sdr50], "the TV stays at 50 Hz while Live TV is open")

        // Live TV is left.
        group.unregister(id, engine: second)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(writes, [.sdr50, .menu])
    }
    #endif

    #if os(tvOS)
    func testCriteriaMatchTheModes() {
        XCTAssertNil(LiveTVDisplayModeController.criteria(for: .menu))
        XCTAssertNotNil(LiveTVDisplayModeController.criteria(for: .sdr50))
        XCTAssertNotNil(LiveTVDisplayModeController.criteria(for: .hdr(.hdr10, refreshRate: 60)))
    }
    #endif
}

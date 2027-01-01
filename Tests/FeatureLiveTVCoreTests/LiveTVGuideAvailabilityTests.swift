import CoreModels
@testable import FeatureLiveTVCore
import XCTest

final class LiveTVGuideAvailabilityTests: XCTestCase {
    private func inputs(
        library: Bool = false, server: Bool = false, settled: Bool = true, source: Bool = false,
        loaded: Bool = false, matched: Int = 0
    ) -> LiveTVGuideAvailability.Inputs {
        .init(includesLibraryChannels: library, serverOffersGuide: server, isSettled: settled, hasGuideSource: source,
              guideSourcesLoaded: loaded, guideChannelCount: matched)
    }

    func testAPlaylistWithNoGuideSourceHasNoGuideOnceSettled() {
        XCTAssertEqual(LiveTVGuideAvailability.resolve(inputs()), .none)
        XCTAssertEqual(LiveTVGuideAvailability.resolve(inputs(settled: false)), .unknown,
                       "Still loading: a guide may yet be discovered, so nothing switches")
    }

    func testAGuideThatLoadedButMatchesNoChannelIsNoGuide() {
        XCTAssertEqual(LiveTVGuideAvailability.resolve(inputs(source: true, loaded: true, matched: 0)), .none)
        XCTAssertEqual(LiveTVGuideAvailability.resolve(inputs(source: true, loaded: true, matched: 12)), .available)
    }

    func testAFailedGuideStaysAGuideSoItsFailureIsReported() {
        XCTAssertEqual(LiveTVGuideAvailability.resolve(inputs(source: true, loaded: false, matched: 0)), .available)
    }

    func testServerGuidesAndLibraryChannelsAreGuidesEvenWhileLoading() {
        XCTAssertEqual(LiveTVGuideAvailability.resolve(inputs(server: true, settled: false)), .available)
        XCTAssertEqual(LiveTVGuideAvailability.resolve(inputs(library: true, settled: false)), .available)
    }

    func testARefreshKeepsTheLastAnswerUntilTheSourcesSettle() {
        XCTAssertEqual(LiveTVGuideAvailability.none.updated(to: .unknown, hasChannels: true), .none)
        XCTAssertEqual(LiveTVGuideAvailability.available.updated(to: .unknown, hasChannels: true), .available)
        XCTAssertEqual(LiveTVGuideAvailability.none.updated(to: .available, hasChannels: true), .available)
        XCTAssertEqual(LiveTVGuideAvailability.available.updated(to: .none, hasChannels: true), .none)
        XCTAssertEqual(LiveTVGuideAvailability.none.updated(to: .unknown, hasChannels: false), .unknown,
                       "With no channels left the guide explains why it is empty; the channel list would be blank")
    }

    func testTheChannelListShowsWhenChosenOrWhenThereIsNoGuide() {
        XCTAssertEqual(LiveTVGuideDisplay.shown(preferred: .guide, hasNoGuide: false), .guide)
        XCTAssertEqual(LiveTVGuideDisplay.shown(preferred: .guide, hasNoGuide: true), .channelList)
        XCTAssertEqual(LiveTVGuideDisplay.shown(preferred: .channelList, hasNoGuide: false), .channelList)
    }
}

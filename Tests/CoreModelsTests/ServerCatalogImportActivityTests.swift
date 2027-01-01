@testable import CoreModels
import XCTest

@MainActor
final class ServerCatalogImportActivityTests: XCTestCase {
    func testLiveChannelsLeadAndAStartTimeSurvivesStageChanges() {
        let activity = ServerCatalogImportActivity()
        let movies = UUID(), live = UUID()
        let start = Date(timeIntervalSince1970: 1_000)
        activity.apply(source: movies, order: 1, update: (.movies, 500), now: start)
        activity.apply(source: live, order: 2, update: (.channels, 0), now: start.addingTimeInterval(5))
        XCTAssertEqual(activity.current?.stage, .channels)
        activity.apply(source: live, order: 3, update: (.saving, 12_000), now: start.addingTimeInterval(60))
        XCTAssertEqual(activity.current, .init(stage: .saving, entries: 12_000, startedAt: start.addingTimeInterval(5)))
    }

    func testAReportThatArrivesAfterItsImportFinishedIsIgnored() {
        let activity = ServerCatalogImportActivity()
        let source = UUID()
        activity.apply(source: source, order: 1, update: (.channels, 1_000), now: Date())
        activity.apply(source: source, order: 3, update: nil, now: Date())
        activity.apply(source: source, order: 2, update: (.channels, 2_000), now: Date())
        XCTAssertNil(activity.current)
        // The next import of the same source shows again.
        activity.apply(source: source, order: 4, update: (.channels, 0), now: Date())
        XCTAssertEqual(activity.current?.stage, .channels)
    }
}

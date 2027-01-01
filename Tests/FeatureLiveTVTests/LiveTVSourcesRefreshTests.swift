import CoreModels
@testable import FeatureLiveTV
import XCTest

@MainActor
final class LiveTVSourcesRefreshTests: XCTestCase {
    private final class Guides: SavedGuideRefreshControlling {
        var isAvailable = true
        var isRefreshing = false
        var requests = 0
        func requestManualRefresh() { requests += 1 }
    }

    /// Refresh sources replaced Sync Now: it reloads the sources and refreshes the saved guides now.
    func testRefreshSourcesAlsoRefreshesTheSavedGuides() {
        let guides = Guides()
        var sourceReloads = 0
        LiveTVSourcesRefresh.run(sources: { sourceReloads += 1 }, guides: guides)
        XCTAssertEqual(sourceReloads, 1)
        XCTAssertEqual(guides.requests, 1)
    }

    func testUnavailableOrMissingGuideRefreshStillReloadsTheSources() {
        let guides = Guides()
        guides.isAvailable = false
        var sourceReloads = 0
        LiveTVSourcesRefresh.run(sources: { sourceReloads += 1 }, guides: guides)
        LiveTVSourcesRefresh.run(sources: { sourceReloads += 1 }, guides: nil)
        XCTAssertEqual(sourceReloads, 2)
        XCTAssertEqual(guides.requests, 0)
    }
}

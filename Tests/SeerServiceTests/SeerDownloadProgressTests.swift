import XCTest
import CoreModels
@testable import SeerService

/// Download-progress aggregation from Seerr's `mediaInfo.downloadStatus` and its
/// propagation onto the mapped `MediaItem`, so the hero can draw a live bar for a
/// requested title that's still being fetched by Radarr/Sonarr.
final class SeerDownloadProgressTests: XCTestCase {
    private func availability(_ queue: [SeerDownloadingItem]?) -> MediaRequestAvailability {
        SeerMapper.requestAvailability(from: .init(mediaInfo: .init(status: 3, downloadStatus: queue)))
    }

    func testFutureMovieUsesReleaseStatusUnlessTheQueueAlreadyHasMedia() throws {
        let queues: [[SeerDownloadingItem]] = [
            [],
            [.init(size: nil, sizeLeft: nil)],
            [.init(size: 100, sizeLeft: 100)]
        ]
        for queue in queues {
            let result = SeerDiscoverResult(
                id: 42, mediaType: "movie", title: "Future Movie",
                releaseDate: "2099-10-20",
                mediaInfo: .init(status: 3, downloadStatus: queue)
            )
            let movie = try XCTUnwrap(SeerMapper.mediaItem(from: result))
            XCTAssertNil(movie.downloadProgress)
            XCTAssertEqual(movie.hasRequestDownloadActivity, !queue.isEmpty)
            XCTAssertEqual(movie.heroCTA(seerConnected: true), queue.isEmpty ? .awaitingRelease : .requested)
            let details = SeerMapper.requestAvailability(from: .init(
                mediaInfo: .init(status: 3, downloadStatus: queue)
            ))
            XCTAssertEqual(details.hasDownloadActivity, !queue.isEmpty)
            XCTAssertNil(details.downloadProgress)
        }
    }

    func testNilWhenNoDownloadStatus() {
        XCTAssertNil(availability(nil).downloadProgress)
        XCTAssertNil(availability([]).downloadProgress)
    }

    func testNilWhenSizesUnknown() {
        // Queued but Radarr/Sonarr hasn't reported a size yet → plain "Downloading".
        XCTAssertNil(availability([.init(size: nil, sizeLeft: nil)]).downloadProgress)
        XCTAssertNil(availability([.init(size: 0, sizeLeft: 0)]).downloadProgress)
    }

    func testNilWhenGrabbedButNoBytesYet() {
        // A just-grabbed item reports sizeLeft ≈ size (≈0%): reads as "Requested",
        // not a stuck "Downloading 0%".
        XCTAssertNil(availability([.init(size: 100, sizeLeft: 100)]).downloadProgress)
        XCTAssertNil(availability([.init(size: 1000, sizeLeft: 999)]).downloadProgress)
    }

    func testSingleItemFraction() {
        let p = availability([.init(size: 100, sizeLeft: 25)]).downloadProgress
        XCTAssertEqual(p ?? -1, 0.75, accuracy: 0.0001)
    }

    func testAggregatesAcrossItems() {
        // total 300 bytes, 150 left → 0.5 fetched.
        let p = availability([
            SeerDownloadingItem(size: 100, sizeLeft: 100),
            SeerDownloadingItem(size: 200, sizeLeft: 50)
        ]).downloadProgress
        XCTAssertEqual(p ?? -1, 0.5, accuracy: 0.0001)
    }

    func testCompletedQueueDoesNotImplyDownloadActivityOrLibraryImport() throws {
        let info = SeerMediaInfo(status: 3, downloadStatus: [
            .init(size: 100, sizeLeft: 0), .init(status: "Completed")
        ], seasons: [.init(seasonNumber: 1, status: 3)])
        let details = SeerMapper.requestAvailability(from: .init(mediaInfo: info))
        XCTAssertNil(details.downloadProgress)
        XCTAssertFalse(details.hasDownloadActivity)
        let season = try XCTUnwrap(details.seasons.first)
        XCTAssertFalse(season.hasDownloadActivity)
        XCTAssertTrue(season.isInFlight)
        XCTAssertEqual(details.status, .processing)

        let item = try XCTUnwrap(SeerMapper.mediaItem(from: .init(
            id: 42, mediaType: "tv", name: "Series", mediaInfo: info
        )))
        XCTAssertEqual(item.hasRequestDownloadActivity, false)
        XCTAssertNil(item.downloadProgress)
    }

    func testOnlyActiveMeasuredTransfersContributeToTheRing() {
        let otherRows: [SeerDownloadingItem] = [
            .init(size: 500, sizeLeft: 0, status: "completed"),
            .init(size: 100, sizeLeft: 20, status: "paused"),
            .init(size: 100, status: "downloading")
        ]
        XCTAssertNil(availability(otherRows).downloadProgress)
        let active = SeerDownloadingItem(size: 100, sizeLeft: 40, status: "downloading")
        XCTAssertEqual(availability(otherRows + [active]).downloadProgress ?? -1, 0.6, accuracy: 0.0001)
        XCTAssertEqual(availability([.init(size: 10_000, sizeLeft: 1)]).downloadProgress, 0.99)
    }

    func testMappedItemCarriesProgress() {
        let result = SeerDiscoverResult(
            id: 42,
            mediaType: "movie",
            title: "Downloading Movie",
            mediaInfo: SeerMediaInfo(status: 3, downloadStatus: [SeerDownloadingItem(size: 100, sizeLeft: 40)])
        )
        let item = SeerMapper.mediaItem(from: result)
        XCTAssertEqual(item?.availability, .processing)
        XCTAssertEqual(item?.downloadProgress ?? -1, 0.6, accuracy: 0.0001)
    }
}

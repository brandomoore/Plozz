import XCTest
import CoreModels
@testable import TopShelfKit

final class TopShelfResumeChipTests: XCTestCase {

    private func episode(season: Int?, number: Int?, runtime: TimeInterval?, resume: TimeInterval?) -> MediaItem {
        MediaItem(
            id: "1",
            title: "An Episode",
            kind: .episode,
            parentTitle: "A Show",
            seasonNumber: season,
            episodeNumber: number,
            runtime: runtime,
            resumePosition: resume
        )
    }

    func testAnEpisodeNamesItsPlaceAndWhatIsLeft() {
        let chip = TopShelfPublisher.resumeChipText(
            for: episode(season: 1, number: 1, runtime: 3_600, resume: 2_340)
        )
        XCTAssertEqual(chip, "S1 · E1 · 21m")
    }

    func testAMovieSaysOnlyWhatIsLeft() {
        var movie = MediaItem(id: "2", title: "A Film", kind: .movie, runtime: 7_200, resumePosition: 3_600)
        movie.productionYear = 1999
        XCTAssertEqual(TopShelfPublisher.resumeChipText(for: movie), "1h")
    }

    func testAnEpisodeWithNoRuntimeStillNamesItsPlace() {
        let chip = TopShelfPublisher.resumeChipText(
            for: episode(season: 2, number: 5, runtime: nil, resume: 600)
        )
        XCTAssertEqual(chip, "S2 · E5")
    }

    func testNothingToSayProducesNoChip() {
        let bare = MediaItem(id: "3", title: "Unknown", kind: .movie)
        XCTAssertNil(TopShelfPublisher.resumeChipText(for: bare))
    }

    func testAnUnstartedEpisodeReportsNoRemainingTime() {
        let chip = TopShelfPublisher.resumeChipText(
            for: episode(season: 1, number: 3, runtime: 3_600, resume: nil)
        )
        XCTAssertEqual(chip, "S1 · E3", "No position means nothing is left to say about one")
    }
}

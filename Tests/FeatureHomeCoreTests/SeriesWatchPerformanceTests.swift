import CoreModels
@testable import FeatureHomeCore
@testable import TestSupportPerformance
import XCTest

@MainActor
final class SeriesWatchPerformanceTests: XCTestCase {
    func testWatchChangesAcrossCachedSeasons() async throws {
        try PerformanceProbe.requireEnabled()
        let show = MediaItem(id: "show", title: "Series", kind: .series)
        let model = ItemDetailViewModel(provider: nil, itemID: show.id, initialItem: show)
        let seasons = (1...24).map { "s\($0)" }
        for season in seasons {
            model.seasonState(for: season).setEpisodes((1...12).map {
                MediaItem(id: "\(season)-\($0)", title: "Episode \($0)", kind: .episode,
                          episodeNumber: $0, seriesID: show.id, seasonID: season)
            })
        }
        try await PerformanceProbe.measure(self, scenario: "series-cached-watch-update") {
            for played in [true, false] {
                model.applyWatchedState(.init(itemIDs: [show.id], played: played))
                let episodes = seasons.flatMap { model.liveEpisodes(for: $0) ?? [] }
                XCTAssertEqual(episodes.count, 288)
                XCTAssertTrue(episodes.allSatisfy { $0.isPlayed == played })
            }
            return ["cachedSeasons": model.seasonEpisodes.count,
                    "cachedEpisodes": model.seasonEpisodes.values.reduce(0) { $0 + $1.count }]
        }
    }
}

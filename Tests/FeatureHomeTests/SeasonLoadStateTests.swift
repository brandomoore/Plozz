import XCTest
import CoreModels
import FeatureHomeCore
@testable import FeatureHome

@MainActor
final class SeasonLoadStateTests: XCTestCase {
    private func series(_ id: String) -> MediaItem {
        MediaItem(id: id, title: "Show", kind: .series)
    }

    private func season(_ id: String) -> MediaItem {
        MediaItem(id: id, title: "Season 1", kind: .season, parentTitle: "Show", seasonNumber: 1)
    }

    private func episode(_ id: String, number: Int) -> MediaItem {
        MediaItem(id: id, title: "Episode \(number)", kind: .episode, episodeNumber: number)
    }

    private func makeViewModel(_ provider: FakeMediaProvider) async -> ItemDetailViewModel {
        provider.allItems = [series("show")]
        let vm = ItemDetailViewModel(
            provider: provider, itemID: "show", prefetchesOpeningSeason: false
        )
        await vm.load()
        return vm
    }

    func testLoadedSeasonIsAuthoritative() async {
        let provider = FakeMediaProvider(allItems: [])
        provider.childrenByParent = [
            "show": [season("s1")],
            "s1": [episode("e1", number: 1), episode("e2", number: 2)]
        ]
        let vm = await makeViewModel(provider)

        await vm.loadEpisodes(for: "s1")

        let expected = [episode("e1", number: 1), episode("e2", number: 2)].map { item in
            var tagged = item
            tagged.seasonID = "s1"
            return tagged
        }
        XCTAssertEqual(vm.seasonLoadState(for: "s1"), .loaded(expected))
        XCTAssertEqual(vm.seasonLoadState(for: "s1").authoritativeEpisodes?.count, 2)
        XCTAssertNil(provider.childrenByParent?["s1"]?.first?.seasonID)
    }

    func testGenuinelyEmptySeasonIsAuthoritative() async {
        let provider = FakeMediaProvider(allItems: [])
        provider.childrenByParent = ["show": [season("s1")], "s1": []]
        let vm = await makeViewModel(provider)

        await vm.loadEpisodes(for: "s1")

        XCTAssertEqual(vm.seasonLoadState(for: "s1"), .loaded([]))
        XCTAssertEqual(vm.seasonLoadState(for: "s1").authoritativeEpisodes, [])
    }

    func testFailedSeasonIsNotAuthoritative() async {
        let provider = FakeMediaProvider(allItems: [])
        provider.childrenByParent = ["show": [season("s1")], "s1": [episode("e1", number: 1)]]
        provider.childrenFailuresByParent = ["s1": [1]]
        let vm = await makeViewModel(provider)

        await vm.loadEpisodes(for: "s1")

        XCTAssertEqual(vm.seasonLoadState(for: "s1"), .failed)
        XCTAssertNil(
            vm.seasonLoadState(for: "s1").authoritativeEpisodes,
            "a dropped request must not read as an empty season"
        )
        XCTAssertEqual(vm.episodes(for: "s1"), [])
    }

    func testFailedSeasonRetriesAndRecovers() async {
        let provider = FakeMediaProvider(allItems: [])
        provider.childrenByParent = ["show": [season("s1")], "s1": [episode("e1", number: 1)]]
        provider.childrenFailuresByParent = ["s1": [1]]
        let vm = await makeViewModel(provider)

        await vm.loadEpisodes(for: "s1")
        XCTAssertEqual(vm.seasonLoadState(for: "s1"), .failed)

        await vm.loadEpisodes(for: "s1")

        XCTAssertEqual(vm.seasonLoadState(for: "s1").authoritativeEpisodes?.map(\.id), ["e1"])
        XCTAssertEqual(provider.childrenCallCount["s1"], 2, "the failed season is retried exactly once more")
    }

    func testSuccessfullyLoadedSeasonDoesNotRefetch() async {
        let provider = FakeMediaProvider(allItems: [])
        provider.childrenByParent = ["show": [season("s1")], "s1": [episode("e1", number: 1)]]
        let vm = await makeViewModel(provider)

        await vm.loadEpisodes(for: "s1")
        await vm.loadEpisodes(for: "s1")
        await vm.loadEpisodes(for: "s1")

        XCTAssertEqual(provider.childrenCallCount["s1"], 1)
    }

    func testNeverRequestedSeasonIsNotLoaded() async {
        let provider = FakeMediaProvider(allItems: [])
        provider.childrenByParent = ["show": [season("s1")]]
        let vm = await makeViewModel(provider)

        XCTAssertEqual(vm.seasonLoadState(for: "s1"), .notLoaded)
        XCTAssertNil(vm.seasonLoadState(for: "s1").authoritativeEpisodes)
    }
}

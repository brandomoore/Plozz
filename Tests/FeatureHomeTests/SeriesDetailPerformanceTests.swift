import CoreModels
@testable import FeatureHomeCore
import MetadataKit
import Observation
import os
import XCTest

@MainActor
final class SeriesDetailPerformanceTests: XCTestCase {
    private actor TestLatch {
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if opened { return }
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }

        func open() {
            guard !opened else { return }
            opened = true
            let pending = waiters
            waiters.removeAll()
            pending.forEach { $0.resume() }
        }
    }

    private func makeSeries(_ id: String = "show", title: String = "Show") -> MediaItem {
        MediaItem(id: id, title: title, kind: .series)
    }

    private func makeSeason(_ id: String, number: Int, seriesID: String = "show") -> MediaItem {
        MediaItem(
            id: id,
            title: "Season \(number)",
            kind: .season,
            seasonNumber: number,
            seriesID: seriesID
        )
    }

    private func makeEpisode(_ id: String, number: Int, seasonID: String, seriesID: String = "show") -> MediaItem {
        MediaItem(
            id: id,
            title: "Episode \(number)",
            kind: .episode,
            episodeNumber: number,
            seriesID: seriesID,
            seasonID: seasonID
        )
    }

    func testOpeningSeasonWithKnownSeriesIDSkipsSerialSeasonItemFetch() async {
        let show = makeSeries("show")
        let s1 = makeSeason("s1", number: 1, seriesID: "show")
        let s2 = makeSeason("s2", number: 2, seriesID: "show")
        let provider = FakeMediaProvider(allItems: [show, s1, s2])
        provider.childrenByParent = ["show": [s1, s2]]

        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "s2",
            initialItem: s2,
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        await vm.load()

        XCTAssertEqual(vm.state.value?.item.id, "show")
        XCTAssertEqual(vm.preselectedSeasonID, "s2")
        XCTAssertEqual(provider.itemCallCount(for: "s2"), 0, "Known parent seriesID must skip serial season fetch")
        XCTAssertEqual(provider.itemCallCount(for: "show"), 1)
    }

    func testRestoredSnapshotEpisodesPaintButStayNonLiveUntilTheSeasonIsFetched() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SeriesDetailPerf-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = DetailSnapshotCache(directory: dir)

        let show = makeSeries("show")
        let s1 = makeSeason("s1", number: 1)
        let episodes = (1...3).map { makeEpisode("e\($0)", number: $0, seasonID: "s1") }
        await cache.store(
            .init(item: show, children: [s1], seasonEpisodes: ["s1": episodes], sources: []),
            for: ItemDetailViewModel.snapshotKey(itemID: "show", accountID: "acct-1", language: "en")
        )

        let liveGate = TestLatch()
        let provider = FakeMediaProvider(allItems: [show, s1])
        provider.childrenByParent = ["show": [s1], "s1": episodes]
        provider.itemGate = ["show": { await liveGate.wait() }]
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "show",
            sourceAccountID: "acct-1",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            snapshotCache: cache
        )
        let loadTask = Task { @MainActor in await vm.load() }
        for _ in 0..<200 where vm.episodes(for: "s1") == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }

        // The snapshot paints the rail but must not drive automatic Play.
        XCTAssertEqual(vm.episodes(for: "s1")?.map(\.id), ["e1", "e2", "e3"])
        XCTAssertNil(vm.liveEpisodes(for: "s1"), "A bounded snapshot is never treated as live")

        let state = vm.seasonState(for: "s1")
        let changes = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = state.liveEpisodes
        } onChange: {
            changes.withLock { $0 += 1 }
        }

        await liveGate.open()
        await loadTask.value
        await vm.loadEpisodes(for: "s1")

        // The live list equals the snapshot, yet a view gating on live episodes
        // must still be told the answer is now live.
        XCTAssertEqual(vm.liveEpisodes(for: "s1")?.map(\.id), ["e1", "e2", "e3"])
        XCTAssertEqual(changes.withLock { $0 }, 1)
    }

    func testSeasonPrewarmDoesNotInvalidateActiveSeasonObserver() async {
        let show = makeSeries("show")
        let s1 = makeSeason("s1", number: 1)
        let s2 = makeSeason("s2", number: 2)
        let provider = FakeMediaProvider(allItems: [show, s1, s2])
        provider.childrenByParent = [
            "show": [s1, s2],
            "s1": [makeEpisode("e1", number: 1, seasonID: "s1")],
            "s2": [makeEpisode("e2", number: 1, seasonID: "s2")]
        ]

        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "show",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        await vm.load()
        vm.setActiveSeason("s1")

        let s1State = vm.seasonState(for: "s1")
        // Verify stable instance identity across repeated lookups.
        XCTAssertTrue(s1State === vm.seasonState(for: "s1"))

        let s1ObservedChanges = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = s1State.loadState
            _ = s1State.episodes
            _ = s1State.isFromSnapshot
        } onChange: {
            s1ObservedChanges.withLock { $0 += 1 }
        }

        // Background prewarm of s2 must NOT invalidate observers of s1.
        await vm.loadEpisodes(for: "s2")
        XCTAssertEqual(s1ObservedChanges.withLock { $0 }, 0, "Prewarming s2 must not invalidate active season s1 observation")
        XCTAssertEqual(vm.seasonState(for: "s2").episodes?.map(\.id), ["e2"])

        // Loading s1 itself MUST notify its own observer.
        await vm.loadEpisodes(for: "s1")
        XCTAssertEqual(s1ObservedChanges.withLock { $0 }, 1, "Loading s1 must notify s1's isolated observer")
        XCTAssertEqual(s1State.episodes?.map(\.id), ["e1"])
    }

    func testSeriesExtrasAreDeferredUntilActiveSeasonSettles() async {
        let show = makeSeries("show")
        let s1 = makeSeason("s1", number: 1)
        let s2 = makeSeason("s2", number: 2)
        let provider = FakeMediaProvider(allItems: [show, s1, s2])
        provider.childrenByParent = [
            "show": [s1, s2],
            "s1": [makeEpisode("e1", number: 1, seasonID: "s1")],
            "s2": [makeEpisode("e2", number: 1, seasonID: "s2")]
        ]
        provider.extrasByItem = [
            "show": [
                MediaExtra(item: MediaItem(id: "extra-1", title: "Behind the Scenes", kind: .video), kind: .behindTheScenes)
            ]
        ]

        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "show",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        await vm.load()

        XCTAssertTrue(vm.extrasDeferred)
        XCTAssertEqual(vm.extrasState, .idle, "Deferred extras must stay .idle (no premature spinner)")
        XCTAssertTrue(provider.extrasCallCount.isEmpty, "Extras requests must not fire before active season settles")

        vm.setActiveSeason("s1")
        // Prewarming non-active season s2 must not release deferred extras early.
        await vm.loadEpisodes(for: "s2")
        XCTAssertTrue(vm.extrasDeferred)
        XCTAssertTrue(provider.extrasCallCount.isEmpty)

        // Settling active season s1 releases deferred extras.
        await vm.loadEpisodes(for: "s1")
        await vm.waitForDeferredExtras()
        XCTAssertFalse(vm.extrasDeferred)
        XCTAssertEqual(vm.extrasState.value?.map(\.item.id), ["extra-1"])
    }
}

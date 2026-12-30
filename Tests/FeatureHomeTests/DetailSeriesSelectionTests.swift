import XCTest
import CoreModels
@testable import FeatureHomeCore
import MetadataKit
@testable import FeatureHome

@MainActor
final class DetailSeriesSelectionTests: XCTestCase {
    private func show(_ id: String = "show", account: String = "s") -> MediaItem {
        MediaItem(id: id, title: "Show", kind: .series, sourceAccountID: account)
    }

    private func season(
        _ id: String, number: Int, seriesID: String = "show",
        isPlayed: Bool = false, hasBeenPlayed: Bool = false,
        account: String = "s"
    ) -> MediaItem {
        MediaItem(
            id: id, title: "Season \(number)", kind: .season,
            parentTitle: "Show", seasonNumber: number,
            seriesID: seriesID,
            isPlayed: isPlayed, hasBeenPlayed: hasBeenPlayed,
            sourceAccountID: account
        )
    }

    private func episode(
        _ id: String, season seasonNumber: Int, number: Int,
        seasonID: String? = nil, seriesID: String = "show",
        isPlayed: Bool = false, resumePosition: TimeInterval? = nil,
        is4K: Bool = false, account: String = "s"
    ) -> MediaItem {
        MediaItem(
            id: id, title: "S\(seasonNumber)E\(number)", kind: .episode,
            parentTitle: "Show", seasonNumber: seasonNumber, episodeNumber: number,
            seriesID: seriesID, seasonID: seasonID,
            runtime: 2_700, resumePosition: resumePosition, isPlayed: isPlayed,
            mediaInfo: is4K ? MediaSourceMetadata(video: .init(width: 3840, height: 2160)) : nil,
            sourceAccountID: account
        )
    }

    private func waitUntil(
        _ message: @autoclosure () -> String = "Timed out waiting for DetailSeriesSelection state",
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), message(), file: file, line: line)
    }

    func testUnwatchedSeriesResolvesSeasonOneWithoutMountingBrowser() async {
        let provider = FakeMediaProvider(allItems: [show()])
        let ep1 = episode("e1", season: 1, number: 1, seasonID: "s1", is4K: true)
        let ep2 = episode("e2", season: 1, number: 2, seasonID: "s1")
        provider.childrenByParent = [
            "show": [season("s1", number: 1), season("s2", number: 2)],
            "s1": [ep1, ep2]
        ]

        let vm = ItemDetailViewModel(
            provider: provider, itemID: "show", prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection()
        await vm.load()
        await waitUntil { vm.seriesSelection.playTarget?.id == "e1" }

        XCTAssertEqual(vm.seriesSelection.selectedSeasonID, "s1")
        XCTAssertEqual(vm.seriesSelection.railTargetID, "e1")
        XCTAssertEqual(vm.seriesSelection.playTarget?.mediaInfo?.resolutionBadge?.label, "4K")
        XCTAssertEqual(provider.childrenCallCount["s1"], 1)
        XCTAssertNil(provider.childrenCallCount["s2"], "Must not speculatively fetch other seasons.")
    }

    func testSlowResumeGatesOpeningSeasonSoSeasonOneIsNotSpeculativelyFetched() async {
        let provider = FakeMediaProvider(allItems: [show()])
        let resume = episode("e302", season: 3, number: 2, seasonID: "s3", resumePosition: 600)
        provider.continueWatchingItems = [resume]
        provider.childrenByParent = [
            "show": [season("s1", number: 1), season("s3", number: 3)],
            "s1": [episode("e101", season: 1, number: 1, seasonID: "s1")],
            "s3": [episode("e301", season: 3, number: 1, seasonID: "s3", isPlayed: true), resume]
        ]

        let resumeGate = AsyncGate()
        provider.continueWatchingGate = { await resumeGate.wait() }

        let vm = ItemDetailViewModel(
            provider: provider, itemID: "show", prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection()

        let loadTask = Task { await vm.load() }
        await waitUntil { vm.state.value?.childrenLoaded == true }

        XCTAssertEqual(vm.seriesSelection.playResolution, .pending)
        XCTAssertNil(provider.childrenCallCount["s1"])

        await resumeGate.open()
        await loadTask.value
        await waitUntil { vm.seriesSelection.playTarget?.id == "e302" }

        XCTAssertEqual(vm.seriesSelection.selectedSeasonID, "s3")
        XCTAssertNil(provider.childrenCallCount["s1"], "Must never fetch Season 1 when resume points to Season 3.")
        XCTAssertEqual(provider.childrenCallCount["s3"], 1)
    }

    func testBrowsingAnotherSeasonPreservesHeroPlayTarget() async {
        let provider = FakeMediaProvider(allItems: [show()])
        provider.childrenByParent = [
            "show": [season("s1", number: 1), season("s2", number: 2)],
            "s1": [episode("e1", season: 1, number: 1, seasonID: "s1")],
            "s2": [episode("e21", season: 2, number: 1, seasonID: "s2")]
        ]

        let vm = ItemDetailViewModel(
            provider: provider, itemID: "show", prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection()
        await vm.load()
        await waitUntil { vm.seriesSelection.playTarget?.id == "e1" }

        vm.selectSeriesSeason("s2")
        await waitUntil { vm.seriesSelection.railTargetID == "e21" }

        XCTAssertEqual(vm.seriesSelection.selectedSeasonID, "s2")
        XCTAssertTrue(vm.seriesSelection.hasExplicitSeasonSelection)
        XCTAssertEqual(vm.seriesSelection.playTarget?.id, "e1", "Browsing Season 2 must not move the resting hero Play target.")
        XCTAssertEqual(provider.childrenCallCount["s2"], 1)
    }

    func testInitialEpisodeSeedsPlayImmediatelyAndReplacesWithAuthoritativeEpisode() async {
        let provider = FakeMediaProvider(allItems: [show()])
        let seed = episode("e22", season: 2, number: 2, seasonID: "s2")
        let rich = episode("e22", season: 2, number: 2, seasonID: "s2", is4K: true)
        provider.childrenByParent = [
            "show": [season("s1", number: 1), season("s2", number: 2)],
            "s2": [episode("e21", season: 2, number: 1, seasonID: "s2"), rich]
        ]

        let seasonGate = AsyncGate()
        provider.childrenGate = ["s2": { _ in await seasonGate.wait() }]

        let vm = ItemDetailViewModel(
            provider: provider, itemID: "show", prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection(initialSeasonID: "s2", initialEpisode: seed)
        await vm.load()

        await waitUntil { vm.seriesSelection.playTarget?.id == "e22" }
        XCTAssertNil(vm.seriesSelection.playTarget?.mediaInfo, "Seed appears before season episodes finish loading.")

        await seasonGate.open()
        await waitUntil { vm.seriesSelection.playTarget?.mediaInfo?.resolutionBadge?.label == "4K" }
        XCTAssertEqual(vm.seriesSelection.selectedSeasonID, "s2")
    }

    func testLooseEpisodesAndStandaloneSeasonAndEmptySeries() async {
        let looseProvider = FakeMediaProvider(allItems: [show()])
        looseProvider.childrenByParent = [
            "show": [episode("e1", season: 1, number: 1), episode("e2", season: 1, number: 2)]
        ]
        let looseVM = ItemDetailViewModel(
            provider: looseProvider, itemID: "show", prefetchesOpeningSeason: false
        )
        looseVM.configureSeriesSelection()
        await looseVM.load()
        XCTAssertEqual(looseVM.seriesSelection.playTarget?.id, "e1")

        let standaloneSeason = season("s-alone", number: 1, seriesID: "show")
        let seasonProvider = FakeMediaProvider(allItems: [standaloneSeason])
        seasonProvider.childrenByParent = [
            "s-alone": [episode("se1", season: 1, number: 1, seasonID: "s-alone")]
        ]
        let seasonVM = ItemDetailViewModel(
            provider: seasonProvider, itemID: "s-alone", prefetchesOpeningSeason: false
        )
        seasonVM.configureSeriesSelection()
        await seasonVM.load()
        XCTAssertEqual(seasonVM.seriesSelection.playTarget?.id, "se1")

        let emptyProvider = FakeMediaProvider(allItems: [show()])
        emptyProvider.childrenByParent = ["show": []]
        let emptyVM = ItemDetailViewModel(
            provider: emptyProvider, itemID: "show", prefetchesOpeningSeason: false
        )
        emptyVM.configureSeriesSelection()
        await emptyVM.load()
        XCTAssertEqual(emptyVM.seriesSelection.playResolution, .empty)
    }

    func testWatchedMutationAdvancesPlayTargetWithoutBrowser() async {
        let provider = FakeMediaProvider(allItems: [show()])
        let ep1 = episode("e1", season: 1, number: 1, seasonID: "s1")
        let ep2 = episode("e2", season: 1, number: 2, seasonID: "s1")
        provider.childrenByParent = ["show": [season("s1", number: 1)], "s1": [ep1, ep2]]

        let vm = ItemDetailViewModel(
            provider: provider, itemID: "show", prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection()
        await vm.load()
        await waitUntil { vm.seriesSelection.playTarget?.id == "e1" }

        vm.applyWatchedState(MediaItemMutation(
            itemIDs: ["e1"], scopedItemIDs: ["s:e1"], played: true
        ))

        XCTAssertEqual(vm.seriesSelection.playTarget?.id, "e2")
        XCTAssertEqual(vm.seriesSelection.railTargetID, "e2")
    }

    func testReturnRefreshUpdatesPlayTargetWhenResumeMovesToNewSeason() async {
        let provider = FakeMediaProvider(allItems: [show()])
        let ep1 = episode("e1", season: 1, number: 1, seasonID: "s1")
        let ep2 = episode("e2", season: 2, number: 1, seasonID: "s2", resumePosition: 90)
        provider.childrenByParent = [
            "show": [season("s1", number: 1), season("s2", number: 2)],
            "s1": [ep1],
            "s2": [ep2]
        ]

        let vm = ItemDetailViewModel(
            provider: provider, itemID: "show", sourceAccountID: "s",
            prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection()
        await vm.load()
        await waitUntil { vm.seriesSelection.playTarget?.id == "e1" }

        provider.continueWatchingItems = [ep2]
        await vm.refreshSeriesContextAfterReturn()
        await waitUntil { vm.seriesSelection.playTarget?.id == "e2" }

        XCTAssertEqual(vm.seriesSelection.selectedSeasonID, "s2")
        XCTAssertEqual(vm.seriesSelection.railTargetID, "e2")
    }

    func testFailedOpeningSeasonRetriesOnceAndSurfacesFailureNotEmpty() async {
        let provider = FakeMediaProvider(allItems: [show()])
        let ep1 = episode("e1", season: 1, number: 1, seasonID: "s1")
        provider.childrenByParent = ["show": [season("s1", number: 1)], "s1": [ep1]]
        provider.childrenFailuresByParent = ["s1": [1, 2]]

        let vm = ItemDetailViewModel(
            provider: provider, itemID: "show", prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection()
        await vm.load()
        await waitUntil { vm.seriesSelection.playResolution == .failed(seasonID: "s1") }

        XCTAssertEqual(provider.childrenCallCount["s1"], 2, "Automatic retry runs at most once.")
        XCTAssertNotEqual(vm.seriesSelection.playResolution, .empty)

        vm.retrySeriesSeason("s1")
        await waitUntil { vm.seriesSelection.playTarget?.id == "e1" }
        XCTAssertEqual(provider.childrenCallCount["s1"], 3)
    }

    func testFailedForceRefreshPreservesAlreadyLoadedEpisodesAndPlayTarget() async {
        let provider = FakeMediaProvider(allItems: [show()])
        let ep1 = episode("e1", season: 1, number: 1, seasonID: "s1")
        provider.childrenByParent = ["show": [season("s1", number: 1)], "s1": [ep1]]
        provider.childrenFailuresByParent = ["s1": [2]]

        let vm = ItemDetailViewModel(
            provider: provider, itemID: "show", prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection()
        await vm.load()
        await waitUntil { vm.seriesSelection.playTarget?.id == "e1" }

        await vm.loadEpisodes(for: "s1", forceRefresh: true)

        XCTAssertEqual(vm.seasonLoadState(for: "s1").authoritativeEpisodes?.map(\.id), ["e1"])
        XCTAssertEqual(vm.seriesSelection.playTarget?.id, "e1")
    }

    func testCrossServerSourceSwitchPreservesEpisodeOrdinalAcrossCollidingIDs() async {
        let providerA = FakeMediaProvider(allItems: [show("show-a", account: "acct-a")], accountID: "acct-a")
        providerA.childrenByParent = [
            "show-a": [season("s1", number: 1, seriesID: "show-a", account: "acct-a"),
                       season("s2", number: 2, seriesID: "show-a", account: "acct-a")],
            "s2": [
                episode("e-a-1", season: 2, number: 1, seasonID: "s2", seriesID: "show-a", account: "acct-a"),
                episode("e-a-2", season: 2, number: 2, seasonID: "s2", seriesID: "show-a", account: "acct-a")
            ]
        ]
        providerA.continueWatchingItems = [
            episode("e-a-2", season: 2, number: 2, seasonID: "s2", seriesID: "show-a",
                    resumePosition: 300, account: "acct-a")
        ]

        let providerB = FakeMediaProvider(allItems: [show("show-b", account: "acct-b")], accountID: "acct-b")
        providerB.childrenByParent = [
            "show-b": [season("b-s1", number: 1, seriesID: "show-b", account: "acct-b"),
                       season("s2", number: 2, seriesID: "show-b", account: "acct-b")],
            "s2": [
                episode("e-b-1", season: 2, number: 1, seasonID: "s2", seriesID: "show-b", account: "acct-b"),
                episode("e-b-2", season: 2, number: 2, seasonID: "s2", seriesID: "show-b", account: "acct-b")
            ]
        ]

        let sources = [
            MediaSourceRef(accountID: "acct-a", itemID: "show-a", kind: .series, serverName: "A"),
            MediaSourceRef(accountID: "acct-b", itemID: "show-b", kind: .series, serverName: "B")
        ]
        let vm = ItemDetailViewModel(
            provider: providerA, itemID: "show-a",
            sourceAccountID: "acct-a",
            initialSources: sources,
            alternateProviderResolver: { accountID in
                if accountID == "acct-b" { return providerB }
                if accountID == "acct-a" { return providerA }
                return nil
            },
            prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection()
        await vm.load()
        await waitUntil { vm.seriesSelection.playTarget?.id == "e-a-2" }

        await vm.switchToSource(accountID: "acct-b")
        await waitUntil {
            vm.seriesSelection.playTarget?.id == "e-b-2"
                && vm.seriesSelection.playTarget?.sourceAccountID == "acct-b"
        }

        await vm.switchToSource(accountID: "acct-a")
        await waitUntil {
            vm.seriesSelection.playTarget?.id == "e-a-2"
                && vm.seriesSelection.playTarget?.sourceAccountID == "acct-a"
        }
    }

    func testSuspendAndResumeResolvesOpeningSeasonAfterReturning() async {
        let provider = FakeMediaProvider(allItems: [show()])
        provider.childrenByParent = [
            "show": [season("s1", number: 1)],
            "s1": [episode("e1", season: 1, number: 1, seasonID: "s1")]
        ]
        let showChildrenGate = AsyncGate()
        let showChildrenStarted = AsyncGate()
        provider.childrenGate = [
            "show": { _ in
                await showChildrenStarted.open()
                await showChildrenGate.wait()
            }
        ]
        let vm = ItemDetailViewModel(
            provider: provider, itemID: "show", sourceAccountID: "s",
            prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection()

        let loadTask = Task { await vm.load() }
        await showChildrenStarted.wait()
        vm.suspendEnrichment()
        await showChildrenGate.open()
        await loadTask.value

        XCTAssertEqual(vm.seriesSelection.playResolution, SeriesPlayResolution.pending)
        XCTAssertNil(provider.childrenCallCount["s1"])

        vm.resumeEnrichmentIfNeeded()
        await waitUntil { vm.seriesSelection.playTarget?.id == "e1" }
        XCTAssertEqual(provider.childrenCallCount["s1"], 1)
    }

    func testSnapshotEpisodesAreProvisionalAndRevalidateLive() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("detail-series-selection-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = DetailSnapshotCache(directory: dir)

        let showItem = show()
        let season1 = season("s1", number: 1)
        let liveEp = episode("e1", season: 1, number: 1, seasonID: "s1", is4K: true)

        let snapshot = DetailSnapshotCache.Snapshot(
            item: showItem,
            children: [season1],
            seasonEpisodes: ["s1": []],
            sources: [],
            savedAt: Date()
        )
        let key = ItemDetailViewModel.snapshotKey(itemID: "show", accountID: "s", language: "en")
        await cache.store(snapshot, for: key)

        let seasonGate = AsyncGate()
        let provider = FakeMediaProvider(allItems: [showItem])
        provider.childrenByParent = ["show": [season1], "s1": [liveEp]]
        provider.childrenGate = ["s1": { _ in await seasonGate.wait() }]

        let vm = ItemDetailViewModel(
            provider: provider, itemID: "show",
            sourceAccountID: "s",
            snapshotCache: cache,
            prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection()

        let loadTask = Task { await vm.load() }
        await waitUntil { provider.childrenCallCount["s1"] == 1 }

        XCTAssertEqual(vm.seriesSelection.playResolution, SeriesPlayResolution.pending)

        await seasonGate.open()
        await loadTask.value
        await waitUntil { vm.seriesSelection.playTarget?.mediaInfo?.resolutionBadge?.label == "4K" }
        XCTAssertEqual(vm.seriesSelection.playTarget?.id, "e1")
    }

    func testSameSourceOpeningResolverAndLanguageChangePreserveInitialSeasonHint() async {
        let showItem = show()
        let s1 = season("s1", number: 1)
        let s2 = season("s2", number: 2)
        let e1 = episode("e1", season: 1, number: 1, seasonID: "s1")
        let e2 = episode("e2", season: 2, number: 1, seasonID: "s2", is4K: true)

        let provider = FakeMediaProvider(allItems: [showItem])
        provider.childrenByParent = ["show": [s1, s2], "s1": [e1], "s2": [e2]]

        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "show",
            initialItem: showItem,
            sourceAccountID: "s",
            openingResolver: {
                DetailOpeningResolution(
                    provider: provider,
                    item: showItem,
                    sources: [],
                    resumeEpisode: nil
                )
            },
            prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection(initialSeasonID: "s2")

        await vm.load()
        await waitUntil { vm.seriesSelection.playTarget?.id == "e2" }

        XCTAssertEqual(vm.seriesSelection.selectedSeasonID, "s2")
        XCTAssertEqual(vm.seriesSelection.playTarget?.id, "e2")
        XCTAssertNil(provider.childrenCallCount["s1"])

        vm.updateMetadataLanguage("fr")
        await vm.load()
        await waitUntil { vm.seriesSelection.playTarget?.id == "e2" }
        XCTAssertEqual(vm.seriesSelection.selectedSeasonID, "s2")
        XCTAssertEqual(vm.seriesSelection.playTarget?.id, "e2")
    }

    func testKnownResumeSeedPublishesPlayImmediatelyBeforeChildrenLoad() async {
        let showItem = show()
        let s1 = season("s1", number: 1)
        let resumeEp = episode("e3", season: 1, number: 3, seasonID: "s1", resumePosition: 420, is4K: true)

        let childrenGate = AsyncGate()
        let provider = FakeMediaProvider(allItems: [showItem])
        provider.childrenByParent = ["show": [s1], "s1": [resumeEp]]
        provider.childrenGate = ["show": { _ in await childrenGate.wait() }]

        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "show",
            initialItem: showItem,
            initialResumeEpisode: resumeEp,
            sourceAccountID: "s",
            prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection()

        XCTAssertFalse(vm.state.value?.childrenLoaded ?? true)
        XCTAssertEqual(vm.seriesSelection.playTarget?.id, "e3")
        XCTAssertEqual(vm.seriesSelection.playTarget?.mediaInfo?.resolutionBadge?.label, "4K")

        let loadTask = Task { await vm.load() }
        await childrenGate.open()
        await loadTask.value
        await waitUntil { vm.state.value?.childrenLoaded == true && provider.childrenCallCount["s1"] == 1 }
        XCTAssertEqual(vm.seriesSelection.playTarget?.id, "e3")
    }

    func testEmptyOpeningSeasonFallsBackBoundedlyAndAllowsBrowsedPromotion() async {
        let showItem = show()
        let s1 = season("s1", number: 1)
        let s2 = season("s2", number: 2)
        let e2 = episode("e2", season: 2, number: 1, seasonID: "s2")

        let providerA = FakeMediaProvider(allItems: [showItem])
        providerA.childrenByParent = ["show": [s1, s2], "s1": [], "s2": [e2]]

        let vmA = ItemDetailViewModel(
            provider: providerA, itemID: "show", sourceAccountID: "s",
            prefetchesOpeningSeason: false
        )
        vmA.configureSeriesSelection()
        await vmA.load()
        await waitUntil { vmA.seriesSelection.playTarget?.id == "e2" }
        XCTAssertEqual(vmA.seriesSelection.selectedSeasonID, "s2")
        XCTAssertEqual(vmA.seriesSelection.railTargetID, "e2")

        let seasons = (1...6).map { season("s\($0)", number: $0) }
        let e5 = episode("e5", season: 5, number: 1, seasonID: "s5")
        let e6 = episode("e6", season: 6, number: 1, seasonID: "s6")
        let providerB = FakeMediaProvider(allItems: [showItem])
        providerB.childrenByParent = [
            "show": seasons,
            "s1": [], "s2": [], "s3": [], "s4": [], "s5": [e5], "s6": [e6]
        ]

        let vmB = ItemDetailViewModel(
            provider: providerB, itemID: "show", sourceAccountID: "s",
            prefetchesOpeningSeason: false
        )
        vmB.configureSeriesSelection()
        await vmB.load()
        await waitUntil { vmB.seriesSelection.playResolution == .empty }
        XCTAssertNil(providerB.childrenCallCount["s5"], "Bounded probe must not storm past 4 empty seasons.")

        vmB.selectSeriesSeason("s5")
        await waitUntil { vmB.seriesSelection.playTarget?.id == "e5" }
        XCTAssertEqual(vmB.seriesSelection.selectedSeasonID, "s5")
        XCTAssertEqual(vmB.seriesSelection.railTargetID, "e5")

        vmB.selectSeriesSeason("s6")
        await waitUntil { vmB.seriesSelection.railTargetID == "e6" }
        XCTAssertEqual(vmB.seriesSelection.playTarget?.id, "e5")

        vmB.selectSeriesSeason("s1")
        await waitUntil { vmB.seriesSelection.selectedSeasonID == "s1" }
        XCTAssertEqual(vmB.seriesSelection.playTarget?.id, "e5")
    }

    func testBrowsingSeasonDuringPendingResumeDoesNotFetchUnrelatedDefaultSeason() async {
        let showItem = show()
        let s1 = season("s1", number: 1)
        let s2 = season("s2", number: 2)
        let s3 = season("s3", number: 3)
        let e1 = episode("e1", season: 1, number: 1, seasonID: "s1")
        let e2 = episode("e2", season: 2, number: 4, seasonID: "s2", resumePosition: 500)
        let e3 = episode("e3", season: 3, number: 1, seasonID: "s3")

        let resumeGate = AsyncGate()
        let provider = FakeMediaProvider(allItems: [showItem])
        provider.childrenByParent = ["show": [s1, s2, s3], "s1": [e1], "s2": [e2], "s3": [e3]]
        provider.continueWatchingItems = [e2]
        provider.continueWatchingGate = { await resumeGate.wait() }

        let vm = ItemDetailViewModel(
            provider: provider, itemID: "show", sourceAccountID: "s",
            prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection()

        let loadTask = Task { await vm.load() }
        await waitUntil { vm.state.value?.childrenLoaded == true && vm.isResolvingServerResume }

        vm.selectSeriesSeason("s3")
        await waitUntil { vm.seriesSelection.railTargetID == "e3" }

        XCTAssertEqual(provider.childrenCallCount["s3"], 1)
        XCTAssertNil(provider.childrenCallCount["s1"])
        XCTAssertEqual(vm.seriesSelection.playResolution, .pending)

        await resumeGate.open()
        await loadTask.value
        await waitUntil { vm.seriesSelection.playTarget?.id == "e2" }
        XCTAssertEqual(vm.seriesSelection.selectedSeasonID, "s3")
        XCTAssertEqual(vm.seriesSelection.railTargetID, "e3")
        XCTAssertNil(provider.childrenCallCount["s1"])
    }

    func testSnapshotRestoreDuringOpeningResolverRespectsResumeGate() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("detail-opening-gate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = DetailSnapshotCache(directory: dir)

        let showItem = show()
        let s1 = season("s1", number: 1)
        let s2 = season("s2", number: 2)
        let e1 = episode("e1", season: 1, number: 1, seasonID: "s1")
        let e2 = episode("e2", season: 2, number: 3, seasonID: "s2", resumePosition: 300)

        let snapshot = DetailSnapshotCache.Snapshot(
            item: showItem,
            children: [s1, s2],
            seasonEpisodes: ["s1": [e1]],
            sources: [],
            savedAt: Date()
        )
        let key = ItemDetailViewModel.snapshotKey(itemID: "show", accountID: "s", language: "en")
        await cache.store(snapshot, for: key)

        let openingGate = AsyncGate()
        let openingStarted = AsyncGate()
        let provider = FakeMediaProvider(allItems: [showItem])
        provider.childrenByParent = ["show": [s1, s2], "s1": [e1], "s2": [e2]]
        provider.continueWatchingItems = [e2]

        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "show",
            initialItem: showItem,
            sourceAccountID: "s",
            snapshotCache: cache,
            openingResolver: {
                await openingStarted.open()
                await openingGate.wait()
                return DetailOpeningResolution(
                    provider: provider,
                    item: showItem,
                    sources: [],
                    resumeEpisode: nil
                )
            },
            prefetchesOpeningSeason: false
        )
        vm.configureSeriesSelection()

        let loadTask = Task { await vm.load() }
        await openingStarted.wait()
        await waitUntil { vm.state.value?.childrenLoaded == true }

        XCTAssertEqual(vm.seriesSelection.playResolution, .pending)
        XCTAssertNil(provider.childrenCallCount["s1"])

        await openingGate.open()
        await loadTask.value
        await waitUntil { vm.seriesSelection.playTarget?.id == "e2" }
        XCTAssertEqual(vm.seriesSelection.selectedSeasonID, "s2")
        XCTAssertNil(provider.childrenCallCount["s1"])
    }
}

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }
}

import XCTest
import CoreModels
@testable import FeatureHome

@MainActor
final class LibraryBrowseViewModelTests: XCTestCase {
    func testLibraryCaptionScopesDistinguishContainersFromTheirContents() {
        let expected: [(LibraryContentMode, CardCaptionView)] = [
            (.recommended, .recommended), (.titles, .browse),
            (.collections, .collections), (.playlists, .playlists)
        ]
        for (mode, view) in expected {
            XCTAssertEqual(LibraryBrowseScope.library.cardCaptionView(for: mode), view)
            XCTAssertEqual(LibraryBrowseScope.collectionMembers.cardCaptionView(for: mode), .browse)
            XCTAssertEqual(LibraryBrowseScope.playlistMembers.cardCaptionView(for: mode), .browse)
        }
    }

    private func makeVM(itemCount: Int, pageSize: Int = 10) -> (LibraryBrowseViewModel, FakeMediaProvider) {
        let provider = FakeMediaProvider(allItems: makeItems(itemCount))
        let vm = LibraryBrowseViewModel(
            provider: provider, containerID: "lib1", containerKind: .movie,
            pageSize: pageSize, initialContentMode: .titles
        )
        return (vm, provider)
    }

    private func waitUntil(
        _ message: String = "Condition not met before timeout",
        timeout: TimeInterval = 1.0,
        _ condition: @escaping () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail(message)
    }

    func testLoadFirstPageSizesGridToTotalAndLoadsOnlyFirstPage() async {
        let (vm, provider) = makeVM(itemCount: 100, pageSize: 10)
        await vm.loadFirstPage()

        XCTAssertEqual(vm.totalCount, 100)
        XCTAssertEqual(vm.allocatedSlotCount, 10, "Only the fetched page needs slots")
        XCTAssertEqual(vm.loadedCount, 10, "Only the first page is populated")
        XCTAssertEqual(vm.state.value, 100)
        XCTAssertNotNil(vm.item(at: 0))
        XCTAssertNil(vm.item(at: 10), "Later items are placeholders until their page loads")
        XCTAssertEqual(provider.requestedPages.count, 1)
        XCTAssertEqual(provider.requestedPages.first?.startIndex, 0)
        XCTAssertEqual(provider.interactiveBrowseActivityCount, 1)
    }

    func testLargeAllLibrariesGridAllocatesOnlyTheFirstPageAndObservedPlaceholders() async throws {
        final class PagedCatalog: FakeMediaProvider, @unchecked Sendable {
            static let sectionSize = 25_000
            override func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
                let start = min(page.startIndex, Self.sectionSize)
                let end = min(start + page.limit, Self.sectionSize)
                let items = (start..<end).map { index in
                    let title = "\(containerID)-\(index)"
                    return MediaItem(id: title, title: title, kind: kind)
                }
                return MediaPage(items: items, startIndex: page.startIndex, totalCount: Self.sectionSize)
            }
        }
        let backend = PagedCatalog(allItems: [], kind: .plex)
        let aggregate = AggregatedLibraryProvider(sources: [
            .init(accountID: "plex", containerID: "movies", provider: backend, kind: .movie),
            .init(accountID: "plex", containerID: "series", provider: backend, kind: .series)
        ])
        let pageSize = 10
        let model = LibraryBrowseViewModel(
            provider: aggregate, containerID: AllLibrariesBrowse.containerID, containerKind: .unknown,
            pageSize: pageSize, initialContentMode: .titles
        )
        await model.loadFirstPage()
        XCTAssertEqual(model.totalCount, 2 * PagedCatalog.sectionSize)
        let last = model.totalCount - 1
        XCTAssertNil(model.item(at: last))
        XCTAssertEqual(model.allocatedSlotCount, pageSize, "Only fetched titles should require storage at startup.")
        let placeholder = try XCTUnwrap(model.slot(at: pageSize))
        XCTAssertNil(placeholder.item)
        XCTAssertTrue(placeholder === model.slot(at: pageSize))
        XCTAssertEqual(model.allocatedSlotCount, pageSize + 1)
        await model.itemAppeared(at: pageSize)
        XCTAssertNotNil(placeholder.item, "A visible placeholder must update in place when its page arrives.")
    }

    func testCatalogRefreshReplacesStaleSparsePagesWithoutLoadingState() async {
        let (vm, provider) = makeVM(itemCount: 30, pageSize: 10)
        await vm.loadFirstPage()
        await vm.itemAppeared(at: 10)
        XCTAssertEqual(vm.item(at: 10)?.id, "i10")

        provider.allItems = (0..<30).map {
            MediaItem(id: "fresh\($0)", title: "Fresh \($0)", kind: .movie)
        }
        await vm.refreshAfterCatalogChange()

        XCTAssertEqual(vm.state.value, 30)
        XCTAssertEqual(vm.totalCount, 30)
        XCTAssertEqual(vm.item(at: 0)?.id, "fresh0")
        XCTAssertEqual(vm.item(at: 10)?.id, "fresh10",
                       "currently-visible deeper pages must be refreshed atomically")
        XCTAssertFalse(vm.state.isLoading)
    }

    func testCatalogRefreshPopulatesLibraryThatWasEmptyBeforeFirstScan() async {
        let (vm, provider) = makeVM(itemCount: 0, pageSize: 10)
        await vm.loadFirstPage()
        XCTAssertEqual(vm.state, .empty)

        provider.allItems = (0..<5).map {
            MediaItem(id: "scanned\($0)", title: "Scanned \($0)", kind: .movie)
        }
        await vm.refreshAfterCatalogChange()

        XCTAssertEqual(vm.state.value, 5)
        XCTAssertEqual(vm.totalCount, 5)
        XCTAssertEqual(vm.item(at: 0)?.id, "scanned0")
    }

    func testRetryRepeatsFailedBackgroundRefreshWithoutReplacingSlots() async throws {
        let (vm, provider) = makeVM(itemCount: 10)
        await vm.loadFirstPageIfNeeded()
        let slot = try XCTUnwrap(vm.slot(at: 0))
        let generation = vm.contentGeneration
        provider.alwaysFail = true
        await vm.refreshAfterCatalogChange()
        XCTAssertNotNil(vm.pageError)
        XCTAssertEqual(vm.state.value, 10)
        let requests = provider.requestedPages.count
        provider.alwaysFail = false
        provider.allItems[0].title = "Refreshed"
        await vm.retryFailedPages()
        XCTAssertGreaterThan(provider.requestedPages.count, requests)
        XCTAssertNil(vm.pageError)
        XCTAssertTrue(vm.slot(at: 0) === slot)
        XCTAssertEqual(slot.item?.title, "Refreshed")
        XCTAssertEqual(vm.contentGeneration, generation)
    }

    func testCancelledRefreshRetryRemainsRetryableAndClearsQueryMessage() async {
        let (vm, provider) = makeVM(itemCount: 10)
        await vm.loadFirstPageIfNeeded()
        provider.pageHooks[0] = { throw LibraryQueryFailure.changedInventory }
        await vm.refreshAfterCatalogChange()
        XCTAssertNotNil(vm.queryMessage)
        provider.pageHooks[0] = { throw CancellationError() }
        await vm.retryFailedPages()
        XCTAssertNotNil(vm.pageError)
        let requests = provider.requestedPages.count
        provider.pageHooks[0] = nil
        await vm.retryFailedPages()
        XCTAssertGreaterThan(provider.requestedPages.count, requests)
        XCTAssertNil(vm.pageError)
        XCTAssertNil(vm.queryMessage)
    }

    func testWatchMutationUpdatesLoadedGridSlotInPlace() async {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie)
        let provider = FakeMediaProvider(allItems: [item])
        let vm = LibraryBrowseViewModel(
            provider: provider,
            containerID: "lib1",
            containerKind: .movie,
            sourceAccountID: "plex"
        )
        await vm.loadFirstPage()

        vm.applyWatchedState(
            MediaItemMutation(
                itemIDs: ["movie"],
                scopedItemIDs: ["plex:movie"],
                resumePosition: 600,
                playedPercentage: 0.25
            )
        )

        XCTAssertEqual(vm.item(at: 0)?.resumePosition, 600)
        XCTAssertEqual(vm.item(at: 0)?.playedPercentage, 0.25)
    }

    func testWatchMutationDoesNotCrossAccountBoundary() async {
        let item = MediaItem(id: "42", title: "Server A Movie", kind: .movie)
        let provider = FakeMediaProvider(allItems: [item])
        let vm = LibraryBrowseViewModel(
            provider: provider,
            containerID: "lib1",
            containerKind: .movie,
            sourceAccountID: "server-a"
        )
        await vm.loadFirstPage()

        vm.applyWatchedState(
            MediaItemMutation(
                itemIDs: ["42"],
                scopedItemIDs: ["server-b:42"],
                played: true
            )
        )

        XCTAssertFalse(vm.item(at: 0)?.isPlayed ?? false)
    }

    func testCountRefreshWaitsForConfirmedContainerWrite() async throws {
        for kind in [MediaItemKind.series, .season] {
            for played in [false, true] {
                let item = MediaItem(
                    id: "show", title: "Show", kind: kind,
                    unwatchedEpisodeCount: played ? 8 : 0, isPlayed: !played,
                    sourceAccountID: "a")
                let provider = FakeMediaProvider(allItems: [item])
                let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
                let vm = LibraryBrowseViewModel(
                    provider: provider, containerID: "library", containerKind: kind,
                    defaults: defaults, sourceAccountID: "a", initialContentMode: .titles)
                await vm.loadFirstPageIfNeeded()
                let slot = try XCTUnwrap(vm.slot(at: 0))
                let requests = provider.requestedPages.count
                let optimistic = MediaItemMutation(
                    itemIDs: ["show"], scopedItemIDs: ["a:show"], played: played, item: item)
                vm.applyWatchedState(optimistic)
                // Negative observation window: the server deliberately still has
                // pre-write state, so no count-only refresh may run yet.
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertEqual(provider.requestedPages.count, requests)
                XCTAssertEqual(slot.item?.isPlayed, played)
                XCTAssertEqual(slot.item?.unwatchedEpisodeCount, played ? 0 : nil)

                var authoritative = optimistic.applied(to: item)
                authoritative.unwatchedEpisodeCount = played ? 0 : 8
                provider.allItems = [authoritative]
                let confirmed = try XCTUnwrap(MediaItemMutation(confirmedWatchMutation: WatchMutation(
                    capturedAt: Date(), canonicalMediaID: "show", played: played,
                    targets: [.init(accountID: "a", itemID: "show")], kind: kind)))
                vm.applyWatchedState(confirmed)
                await waitUntil {
                    provider.requestedPages.count > requests
                        && slot.item?.unwatchedEpisodeCount == authoritative.unwatchedEpisodeCount
                }
                XCTAssertEqual(slot.item?.isPlayed, played)
                XCTAssertTrue(vm.slot(at: 0) === slot)
                vm.cancelPendingQuery()
            }
        }
    }

    func testOtherAccountConfirmationDoesNotRefreshContainerCounts() async throws {
        let item = MediaItem(id: "show", title: "Show", kind: .series, unwatchedEpisodeCount: 8)
        let provider = FakeMediaProvider(allItems: [item])
        let vm = LibraryBrowseViewModel(
            provider: provider, containerID: "library", containerKind: .series,
            sourceAccountID: "a", initialContentMode: .titles)
        await vm.loadFirstPageIfNeeded()
        let requests = provider.requestedPages.count
        vm.applyWatchedState(try XCTUnwrap(MediaItemMutation(confirmedWatchMutation: WatchMutation(
            capturedAt: Date(), canonicalMediaID: "show", played: true,
            targets: [.init(accountID: "b", itemID: "show")], kind: .series))))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(provider.requestedPages.count, requests)
        XCTAssertEqual(vm.item(at: 0)?.unwatchedEpisodeCount, 8)
        vm.cancelPendingQuery()
    }

    func testConfirmedMovieRefreshesHistorySortDuringFirstPageLoad() async throws {
        final class HistoryProvider: FakeMediaProvider, MediaSortFieldProviding, @unchecked Sendable {
            func supportedSortFields(in containerID: String, kind: MediaItemKind) -> [SortField] { [.lastPlayed] }
        }
        let provider = HistoryProvider(allItems: makeItems(2))
        let vm = LibraryBrowseViewModel(
            provider: provider, containerID: "lib", containerKind: .movie,
            sourceAccountID: "a", initialContentMode: .titles)
        let started = expectation(description: "First page in flight")
        let gate = AsyncStream<Void>.makeStream()
        provider.pageHooks[0] = {
            started.fulfill()
            for await _ in gate.stream { break }
        }
        let first = Task { await vm.loadFirstPageIfNeeded() }
        await fulfillment(of: [started], timeout: 2)
        provider.pageHooks[0] = nil
        provider.allItems.reverse()
        let write = WatchMutation(capturedAt: Date(), canonicalMediaID: "movie", played: true,
                                  targets: [.init(accountID: "a", itemID: "i1")], kind: .movie)
        vm.watchWriteDidCommit(try XCTUnwrap(LibraryTitleWatchCommit(confirmed: write)))
        await waitUntil("A pre-write first page must not swallow a committed write") {
            vm.state == .loaded(2) && vm.item(at: 0)?.id == "i1"
        }
        gate.continuation.finish()
        await first.value
        XCTAssertEqual(provider.requestedPages.count, 2)
        XCTAssertEqual(vm.item(at: 0)?.id, "i1")
    }

    func testItemAppearedLoadsOwningPage() async {
        let (vm, provider) = makeVM(itemCount: 100, pageSize: 10)
        await vm.loadFirstPage()

        // A cell in the third page (indices 20..29) appears.
        await vm.itemAppeared(at: 20)

        XCTAssertNotNil(vm.item(at: 20))
        XCTAssertNotNil(vm.item(at: 29))
        XCTAssertEqual(vm.item(at: 20)?.id, "i20")
        XCTAssertTrue(provider.requestedPages.contains { $0.startIndex == 20 })
        XCTAssertGreaterThanOrEqual(provider.interactiveBrowseActivityCount, 2)
    }

    func testBackHalfOfPagePrefetchesNextPage() async {
        let (vm, provider) = makeVM(itemCount: 100, pageSize: 10)
        await vm.loadFirstPage()

        // Index 5 is in the back half of page 0, so page 1 is prefetched.
        await vm.itemAppeared(at: 5)

        await waitUntil("Expected prefetch of page 1") {
            provider.requestedPages.contains { $0.startIndex == 10 }
        }
        await waitUntil("Expected prefetched items to be filled") {
            vm.item(at: 12) != nil
        }
        XCTAssertNotNil(vm.item(at: 12))
    }

    func testFrontHalfOfPageDoesNotPrefetch() async {
        let (vm, provider) = makeVM(itemCount: 100, pageSize: 10)
        await vm.loadFirstPage()

        // Index 1 is in the front half of page 0; nothing new is fetched
        // (page 0 already loaded).
        await vm.itemAppeared(at: 1)

        XCTAssertEqual(provider.requestedPages.count, 1)
    }

    func testRepeatedAppearLoadsEachPageOnce() async {
        let (vm, provider) = makeVM(itemCount: 100, pageSize: 10)
        await vm.loadFirstPage()

        await vm.itemAppeared(at: 20)
        await vm.itemAppeared(at: 21)
        await vm.itemAppeared(at: 22)

        let page2Requests = provider.requestedPages.filter { $0.startIndex == 20 }
        XCTAssertEqual(page2Requests.count, 1, "A loaded page is never re-requested")
    }

    func testDuplicateInFlightPageRequestsAreCoalesced() async {
        let (vm, provider) = makeVM(itemCount: 100, pageSize: 10)
        provider.pageHooks[20] = { try await Task.sleep(nanoseconds: 300_000_000) }
        await vm.loadFirstPage()

        async let first: Void = vm.itemAppeared(at: 20)
        async let second: Void = vm.itemAppeared(at: 21)
        _ = await (first, second)

        let page2Requests = provider.requestedPages.filter { $0.startIndex == 20 }
        XCTAssertEqual(page2Requests.count, 1, "Concurrent visible cells coalesce onto one in-flight page request")
    }

    func testFastScrollJumpPrefetchesFurtherAhead() async {
        let (vm, provider) = makeVM(itemCount: 200, pageSize: 10)
        await vm.loadFirstPage()
        await vm.itemAppeared(at: 5)
        await vm.itemAppeared(at: 26) // jump > 2 pages, should widen look-ahead prefetch

        await waitUntil("Expected widened prefetch window after fast jump") {
            let starts = Set(provider.requestedPages.map(\.startIndex))
            return starts.contains(30) && starts.contains(40)
        }
        let starts = Set(provider.requestedPages.map(\.startIndex))
        XCTAssertTrue(starts.contains(30))
        XCTAssertTrue(starts.contains(40))
    }

    func testPrepareJumpLoadsTargetAndNextPageAhead() async {
        let (vm, provider) = makeVM(itemCount: 200, pageSize: 10)
        await vm.loadFirstPage()

        // A rail jump to a deep letter should proactively load the landing page
        // (index 100 -> startIndex 100) plus the following page (110), which
        // covers the rest of the viewport, without waiting for cells to appear.
        vm.prepareJump(toIndex: 100)

        await waitUntil("Expected jump target + next page to load ahead of cell appearance") {
            let starts = Set(provider.requestedPages.map(\.startIndex))
            return starts.contains(100) && starts.contains(110)
        }
        XCTAssertNotNil(vm.item(at: 100))
        XCTAssertNotNil(vm.item(at: 110))
    }

    func testPrepareJumpOutOfBoundsIsIgnored() async {
        let (vm, provider) = makeVM(itemCount: 100, pageSize: 10)
        await vm.loadFirstPage()
        let before = provider.requestedPages.count

        vm.prepareJump(toIndex: -1)
        vm.prepareJump(toIndex: 1_000)

        XCTAssertEqual(provider.requestedPages.count, before, "Out-of-range jumps request nothing")
    }

    func testScrolledAwayPageCancelsInFlightLoad() async {
        let (vm, provider) = makeVM(itemCount: 100, pageSize: 10)
        provider.pageHooks[20] = { try await Task.sleep(nanoseconds: 5_000_000_000) }
        await vm.loadFirstPage()

        let appearTask = Task { await vm.itemAppeared(at: 20) }
        await waitUntil("Expected page 20 request to start") {
            provider.requestedPages.contains { $0.startIndex == 20 }
        }

        vm.itemDisappeared(at: 20)
        appearTask.cancel()

        await waitUntil("Expected page 20 request to cancel") {
            provider.cancelledPageStartIndices.contains(20)
        }
        XCTAssertNil(vm.item(at: 20))
    }

    func testDefaultPageSizeUsesFastFirstPageThenSteadyStatePageSize() async {
        let provider = FakeMediaProvider(allItems: makeItems(300))
        let vm = LibraryBrowseViewModel(provider: provider, containerID: "lib1", containerKind: .movie)
        await vm.loadFirstPage()

        XCTAssertEqual(provider.requestedPages.first?.startIndex, 0)
        XCTAssertEqual(provider.requestedPages.first?.limit, 28, "Default browse should use a smaller first page for fast first paint")

        await vm.itemAppeared(at: 20) // back half of first page -> prefetch next
        await waitUntil("Expected steady-state page request") {
            provider.requestedPages.contains { $0.startIndex == 28 }
        }
        let steady = provider.requestedPages.first { $0.startIndex == 28 }
        XCTAssertEqual(steady?.limit, 42, "After first paint, browse should use larger steady-state page size")
    }

    func testCustomPageSizeRemainsUntuned() async {
        let provider = FakeMediaProvider(allItems: makeItems(100))
        let vm = LibraryBrowseViewModel(provider: provider, containerID: "lib1", containerKind: .movie, pageSize: 15)
        await vm.loadFirstPage()

        XCTAssertEqual(provider.requestedPages.first?.limit, 15)
        await vm.itemAppeared(at: 10)
        await waitUntil("Expected second custom-sized page request") {
            provider.requestedPages.contains { $0.startIndex == 15 }
        }
        let second = provider.requestedPages.first { $0.startIndex == 15 }
        XCTAssertEqual(second?.limit, 15)
    }

    func testAppearingOutOfRangeIsIgnored() async {
        let (vm, provider) = makeVM(itemCount: 25, pageSize: 10)
        await vm.loadFirstPage()

        await vm.itemAppeared(at: 999)

        XCTAssertEqual(provider.requestedPages.count, 1)
    }

    func testEmptyLibraryReportsEmptyState() async {
        let (vm, _) = makeVM(itemCount: 0, pageSize: 10)
        await vm.loadFirstPage()

        if case .empty = vm.state {} else {
            XCTFail("Expected empty state, got \(vm.state)")
        }
        XCTAssertEqual(vm.totalCount, 0)
        XCTAssertEqual(vm.allocatedSlotCount, 0)
    }

    func testFirstPageFailureSetsFailedState() async {
        let provider = FakeMediaProvider(allItems: makeItems(100))
        provider.failAtStartIndex = 0
        let vm = LibraryBrowseViewModel(provider: provider, containerID: "lib1", containerKind: .movie, pageSize: 10)

        await vm.loadFirstPage()

        if case .failed(.serverUnreachable) = vm.state {} else {
            XCTFail("Expected failed state, got \(vm.state)")
        }
        XCTAssertEqual(vm.allocatedSlotCount, 0)
    }

    func testPageFailureKeepsLoadedItemsAndRetriesOnReappear() async {
        let provider = FakeMediaProvider(allItems: makeItems(100))
        let vm = LibraryBrowseViewModel(provider: provider, containerID: "lib1", containerKind: .movie, pageSize: 10)
        await vm.loadFirstPage()

        provider.failAtStartIndex = 20
        await vm.itemAppeared(at: 20)

        // First page survives; the failure is surfaced separately.
        XCTAssertNotNil(vm.item(at: 0))
        XCTAssertNil(vm.item(at: 20))
        XCTAssertEqual(vm.pageError, .serverUnreachable)
        XCTAssertEqual(vm.state.value, 100)

        // The failed page is not marked loaded, so a reappear retries it.
        await vm.itemAppeared(at: 20)
        XCTAssertNotNil(vm.item(at: 20))
        XCTAssertNil(vm.pageError)
    }

    // MARK: Sorting

    private func isolatedDefaults() -> UserDefaults {
        let defaults = UserDefaults(suiteName: "LibraryBrowseSortTests-\(UUID().uuidString)")!
        return defaults
    }

    func testDefaultSortIsNameAscending() {
        let provider = FakeMediaProvider(allItems: makeItems(10))
        let vm = LibraryBrowseViewModel(provider: provider, containerID: "lib1", containerKind: .movie, defaults: isolatedDefaults())
        XCTAssertEqual(vm.sort, .default)
    }

    func testSetSortReloadsFirstPageWithNewSortAndResetsPaging() async {
        let provider = FakeMediaProvider(allItems: makeItems(100))
        let vm = LibraryBrowseViewModel(provider: provider, containerID: "lib1", containerKind: .movie, pageSize: 10, defaults: isolatedDefaults(), initialContentMode: .titles)
        await vm.loadFirstPage()
        await vm.itemAppeared(at: 20) // load a later page so paging state is non-trivial

        let newSort = CoreModels.SortDescriptor(field: .dateAdded, direction: .descending)
        await vm.setSort(newSort)

        XCTAssertEqual(vm.sort, newSort)
        // Paging restarts: only the first page is loaded again under the new sort.
        XCTAssertEqual(vm.loadedCount, 10)
        XCTAssertNil(vm.item(at: 20), "Previously loaded later pages are cleared on re-sort")
        let lastRequest = provider.requestedPages.last
        XCTAssertEqual(lastRequest?.startIndex, 0, "Re-sort reloads from the first page, not the whole library")
        XCTAssertEqual(lastRequest?.sort, newSort)
    }

    func testSetSortToCurrentValueIsNoOp() async {
        let provider = FakeMediaProvider(allItems: makeItems(50))
        let vm = LibraryBrowseViewModel(provider: provider, containerID: "lib1", containerKind: .movie, pageSize: 10, defaults: isolatedDefaults(), initialContentMode: .titles)
        await vm.loadFirstPage()
        let requestsBefore = provider.requestedPages.count

        await vm.setSort(.default)

        XCTAssertEqual(provider.requestedPages.count, requestsBefore, "Re-applying the same sort does not reload")
    }

    func testSortPersistsAndIsRestoredPerLibrary() async {
        let defaults = isolatedDefaults()
        let chosen = CoreModels.SortDescriptor(field: .communityRating, direction: .descending)

        let provider = FakeMediaProvider(allItems: makeItems(10))
        let vm = LibraryBrowseViewModel(provider: provider, containerID: "lib1", containerKind: .movie, defaults: defaults, initialContentMode: .titles)
        await vm.setSort(chosen)

        // A fresh Browse model for the same library restores its choice.
        let restored = LibraryBrowseViewModel(provider: provider, containerID: "lib1", containerKind: .movie, defaults: defaults, initialContentMode: .titles)
        XCTAssertEqual(restored.sort, chosen)

        let otherLibrary = LibraryBrowseViewModel(provider: provider, containerID: "lib2", containerKind: .movie, defaults: defaults, initialContentMode: .titles)
        XCTAssertEqual(otherLibrary.sort, .default)
        let otherKind = LibraryBrowseViewModel(provider: provider, containerID: "lib2", containerKind: .series, defaults: defaults, initialContentMode: .titles)
        XCTAssertEqual(otherKind.sort, .default)
    }

    // MARK: - reappearing must not reload

    /// SwiftUI cancels a `.task` when its view is covered by a push and runs it
    /// again on reappear, so a grid's load task fires every time the user returns
    /// from a detail page. Reloading there re-entered `.loading` and cleared the
    /// slots, which swapped the grid for a spinner, destroyed the `ScrollView`,
    /// and dropped the user back at the top of a library they had scrolled deep
    /// into. tvOS guarded this inline; iOS did not.
    func testReappearingDoesNotRefetchAnAlreadyLoadedLibrary() async {
        let (vm, provider) = makeVM(itemCount: 100, pageSize: 10)
        await vm.loadFirstPage()
        await vm.itemAppeared(at: 50)
        let pagesAfterBrowsing = provider.requestedPages.count

        await vm.loadFirstPageIfNeeded()

        XCTAssertEqual(provider.requestedPages.count, pagesAfterBrowsing,
                       "coming back from a detail page must not refetch")
        XCTAssertEqual(vm.state.value, 100, "the grid must stay loaded, never flash a spinner")
        XCTAssertNotNil(vm.item(at: 50), "already-loaded pages survive the reappear")
    }

    /// The guard must not stop the FIRST load, or a grid would never populate.
    func testFirstAppearanceStillLoads() async {
        let (vm, provider) = makeVM(itemCount: 20, pageSize: 10)

        await vm.loadFirstPageIfNeeded()

        XCTAssertEqual(vm.state.value, 20)
        XCTAssertEqual(provider.requestedPages.count, 1)
    }

    /// A failed load is worth retrying when the user comes back — bouncing out and
    /// in is a reasonable way to ask again, and there is no content to lose.
    func testAFailedLibraryRetriesOnReappear() async {
        let (vm, provider) = makeVM(itemCount: 10, pageSize: 10)
        provider.failAtStartIndex = 0
        await vm.loadFirstPage()
        XCTAssertNil(vm.state.value, "precondition: the first load failed")

        await vm.loadFirstPageIfNeeded()

        XCTAssertEqual(vm.state.value, 10, "a retry after a failure must load")
    }
}

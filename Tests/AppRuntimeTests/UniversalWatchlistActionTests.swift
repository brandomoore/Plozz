@testable import AppRuntime
@testable import TrackerRuntime
import CoreModels
import XCTest

@MainActor
final class UniversalWatchlistActionTests: XCTestCase {
    func testSpokenWatchlistRemovalOnlyDispatchesForSavedTitles() async throws {
        var mutations: [String] = []
        let saved = expectation(description: "saved title removed")
        let coordinator = MediaItemActionCoordinator(
            providerResolver: { _ in nil }, primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false }, enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true }, watchlistMembership: { $0.id == "saved" },
            performUniversalWatchlist: { adding, item in
                XCTAssertFalse(adding)
                mutations.append(item.id)
                saved.fulfill()
                return true
            }
        )
        try VideoIntentAction.setWatchlist(false, item: .init(id: "absent", title: "Absent", kind: .movie), handler: coordinator)
        try VideoIntentAction.setWatchlist(false, item: .init(id: "saved", title: "Saved", kind: .movie), handler: coordinator)
        await fulfillment(of: [saved], timeout: 3)
        XCTAssertEqual(mutations, ["saved"])
    }

    func testPersistedArtworkRehydratesEvenWhenUniversalWatchlistIsOff() {
        let signed = URL(
            string: "https://plex.example/poster?token=current"
        )!
        let coordinator = MediaItemActionCoordinator(
            providerResolver: { _ in nil },
            primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { false },
            rehydratePersistedArtworkItems: { items in
                items.map { item in
                    var item = item
                    item.posterURL = signed
                    return item
                }
            }
        )
        let item = MediaItem(
            id: "item",
            title: "Item",
            kind: .movie
        )

        XCTAssertEqual(
            coordinator.rehydratePersistedArtwork([item])
                .first?.posterURL,
            signed
        )
    }

    func testExternalDiscoveryGetsLocalWatchlistWithoutProviderActions() {
        var providerResolutions = 0
        let coordinator = MediaItemActionCoordinator(
            providerResolver: { _ in
                providerResolutions += 1
                return nil
            },
            primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true },
            watchlistMembership: { _ in false }
        )
        let external = MediaItem(
            id: "seer:10",
            title: "External",
            kind: .movie,
            availability: .unknown
        )

        let actions = coordinator.actions(for: external, context: .none)

        XCTAssertTrue(actions.contains(.addToWatchlist))
        XCTAssertFalse(actions.contains(.markWatched))
        XCTAssertFalse(actions.contains(.refreshMetadata))
        XCTAssertFalse(actions.contains(.startDownload))
        XCTAssertEqual(providerResolutions, 0)
    }

    func testMembershipIsIndependentOfProviderFavorite() {
        let favoriteButNotSaved = MediaItem(
            id: "m",
            title: "Movie",
            kind: .movie,
            isFavorite: true
        )
        let coordinator = MediaItemActionCoordinator(
            providerResolver: { _ in nil },
            primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true },
            watchlistMembership: { _ in false }
        )

        XCTAssertTrue(
            coordinator.actions(
                for: favoriteButNotSaved,
                context: .none
            ).contains(.addToWatchlist)
        )
    }

    func testOwnedMenuUsesPreparedCapabilitiesWithoutProviderResolution() {
        var providerResolutions = 0
        let coordinator = MediaItemActionCoordinator(
            providerResolver: { _ in
                providerResolutions += 1
                return nil
            },
            providerCapabilityResolver: { _ in
                (
                    supportsWatchState: true,
                    supportsWatchlist: true,
                    supportsMetadataRefresh: true
                )
            },
            primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true },
            watchlistMembership: { _ in false }
        )
        let item = MediaItem(id: "m", title: "Movie", kind: .movie)

        _ = coordinator.actions(for: item, context: .none)
        _ = coordinator.actions(for: item, context: .none)

        XCTAssertEqual(providerResolutions, 0)
    }

    func testUniversalPerformNeverCallsProviderOrSeerrPath() async {
        var providerResolutions = 0
        var localCalls: [(Bool, String)] = []
        var feedback: [String] = []
        let coordinator = MediaItemActionCoordinator(
            providerResolver: { _ in
                providerResolutions += 1
                return nil
            },
            primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true },
            performUniversalWatchlist: { adding, item in
                localCalls.append((adding, item.id))
                return true
            },
            presentUniversalWatchlistFeedback: { _, text in
                feedback.append(String(localized: text))
            }
        )
        let item = MediaItem(
            id: "seer:20",
            title: "External",
            kind: .series,
            availability: .unknown
        )

        coordinator.perform(.addToWatchlist, on: item, context: .none)
        await waitUntil { localCalls.count == 1 }

        XCTAssertEqual(localCalls.map(\.0), [true])
        XCTAssertEqual(localCalls.map(\.1), ["seer:20"])
        XCTAssertEqual(feedback, ["Added to Watchlist"])
        XCTAssertEqual(providerResolutions, 0)
    }

    func testFeedbackPrecedesPersistenceSoAPressIsAcknowledgedImmediately() async {
        var feedback: [String] = []
        var events: [String] = []
        let coordinator = MediaItemActionCoordinator(
            providerResolver: { _ in nil },
            primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true },
            performUniversalWatchlist: { _, _ in
                events.append("persisted")
                return true
            },
            presentUniversalWatchlistFeedback: { _, text in
                feedback.append(String(localized: text))
                events.append("feedback")
            },
            beginUniversalWatchlistFanOut: { _, _ in
                events.append("fanout")
            }
        )
        let item = MediaItem(id: "m", title: "Movie", kind: .movie)

        coordinator.perform(.addToWatchlist, on: item, context: .none)
        await waitUntil { events.filter { $0 == "fanout" }.count == 1 }
        coordinator.perform(.removeFromWatchlist, on: item, context: .none)
        XCTAssertEqual(feedback.last, "Removed from Watchlist")
        await waitUntil { events.filter { $0 == "fanout" }.count == 2 }

        XCTAssertEqual(
            feedback,
            ["Added to Watchlist", "Removed from Watchlist"]
        )
        XCTAssertEqual(
            events,
            [
                "feedback", "persisted", "fanout",
                "feedback", "persisted", "fanout"
            ]
        )
    }

    func testPressIsAcknowledgedImmediatelyAndAFailureSaysSo() async {
        let gate = WatchlistPersistenceGate()
        var feedback: [String] = []
        var acknowledgements = 0
        var failures = 0
        var confirmations = 0
        var saved = false
        let successful = MediaItemActionCoordinator(
            providerResolver: { _ in nil },
            primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true },
            performUniversalWatchlist: { _, _ in await gate.wait() },
            presentUniversalWatchlistFeedback: { _, text in
                feedback.append(String(localized: text))
            },
            beginUniversalWatchlistFanOut: { _, _ in saved = true },
            makeActionConfirmation: { { confirmations += 1 } },
            makeWatchlistFailureFeedback: {
                acknowledgements += 1
                return { failures += 1 }
            }
        )
        let item = MediaItem(id: "m", title: "Movie", kind: .movie)
        successful.perform(.addToWatchlist, on: item, context: .none)
        await gate.waitUntilStarted()
        XCTAssertEqual(feedback, ["Added to Watchlist"])
        XCTAssertEqual(acknowledgements, 1)
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(confirmations, 0)
        await gate.complete(success: true)
        await waitUntil { saved }
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(confirmations, 0, "Watchlist success must not invoke watched-state confirmation")

        var failureCalled = false
        let failed = MediaItemActionCoordinator(
            providerResolver: { _ in nil },
            primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true },
            performUniversalWatchlist: { _, _ in
                failureCalled = true
                return false
            },
            presentUniversalWatchlistFeedback: { _, text in
                feedback.append(String(localized: text))
            },
            makeActionConfirmation: { { confirmations += 1 } },
            makeWatchlistFailureFeedback: {
                acknowledgements += 1
                return { failures += 1 }
            }
        )
        failed.perform(.removeFromWatchlist, on: item, context: .none)
        XCTAssertEqual(acknowledgements, 2)
        await waitUntil { feedback.count == 3 }
        XCTAssertTrue(failureCalled)
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(confirmations, 0)
        XCTAssertEqual(
            feedback,
            [
                "Added to Watchlist",
                "Removed from Watchlist",
                "Couldn't update Watchlist",
            ]
        )
    }

    func testOnlyLatestCoalescedIntentReceivesFailureFeedback() async {
        let first = WatchlistPersistenceGate()
        let second = WatchlistPersistenceGate()
        var writes = 0
        var token = 0
        var failed: [Int] = []
        let coordinator = MediaItemActionCoordinator(
            providerResolver: { _ in nil },
            primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true },
            performUniversalWatchlist: { _, _ in
                writes += 1
                return writes == 1 ? await first.wait() : await second.wait()
            },
            makeWatchlistFailureFeedback: {
                token += 1
                let current = token
                return { failed.append(current) }
            }
        )
        let item = MediaItem(id: "m", title: "Movie", kind: .movie)
        coordinator.perform(.addToWatchlist, on: item, context: .none)
        await first.waitUntilStarted()
        coordinator.perform(.removeFromWatchlist, on: item, context: .none)
        await first.complete(success: true)
        await second.waitUntilStarted()
        XCTAssertTrue(failed.isEmpty, "Successful writes must stay silent")
        await second.complete(success: false)
        await waitUntil { !failed.isEmpty }
        XCTAssertEqual(failed, [2])
    }

    func testOnlyMovieAndSeriesReceiveUniversalAction() {
        let coordinator = MediaItemActionCoordinator(
            providerResolver: { _ in nil },
            primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true }
        )

        for kind in [
            MediaItemKind.video, .season, .episode, .folder, .collection,
            .unknown
        ] {
            let item = MediaItem(id: "x", title: "X", kind: kind)
            let actions = coordinator.actions(for: item, context: .none)
            XCTAssertFalse(actions.contains(.addToWatchlist))
            XCTAssertFalse(actions.contains(.removeFromWatchlist))
        }
    }

    func testAccountTaggedGlobalItemGetsOnlyWatchlistUntilLocalCopyValidates() {
        var downloadQueries = 0
        let item = MediaItem(
            id: "global-discover-id",
            title: "The Legend of Hei",
            kind: .movie,
            providerIDs: ["PlexGuid": "plex://movie/global-discover-id"],
            locallyValidatedPlayableSource: false,
            sourceAccountID: "plex-account"
        )
        let capabilities: (String?) -> (
            supportsWatchState: Bool,
            supportsWatchlist: Bool,
            supportsMetadataRefresh: Bool
        )? = { _ in (true, true, true) }
        let external = MediaItemActionCoordinator(
            providerResolver: { _ in nil },
            providerCapabilityResolver: capabilities,
            primaryAccountID: { "plex-account" },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true },
            watchlistMembership: { _ in true },
            downloadState: { _ in
                downloadQueries += 1
                return .some(nil)
            }
        )

        let externalActions = external.actions(for: item, context: .none)
        XCTAssertTrue(externalActions.contains(.removeFromWatchlist))
        XCTAssertFalse(externalActions.contains(.markWatched))
        XCTAssertFalse(externalActions.contains(.refreshMetadata))
        XCTAssertFalse(externalActions.contains(.startDownload))
        XCTAssertEqual(downloadQueries, 0)

        let localSource = MediaSourceRef(
            accountID: "plex-account",
            itemID: "local-rating-key",
            kind: .movie,
            providerKind: .plex
        )
        let validated = MediaItemActionCoordinator(
            providerResolver: { _ in nil },
            providerCapabilityResolver: capabilities,
            additionalSources: { _ in [localSource] },
            primaryAccountID: { "plex-account" },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true },
            watchlistMembership: { _ in true },
            downloadState: { _ in
                downloadQueries += 1
                return .some(nil)
            }
        )
        let validatedActions = validated.actions(for: item, context: .none)
        XCTAssertTrue(validatedActions.contains(.markWatched))
        XCTAssertTrue(validatedActions.contains(.removeFromWatchlist))
        XCTAssertTrue(validatedActions.contains(.refreshMetadata))
        XCTAssertTrue(validatedActions.contains(.startDownload))
        XCTAssertEqual(downloadQueries, 1)
    }

    private func waitUntil(_ predicate: @escaping () -> Bool) async {
        for _ in 0..<200 {
            if predicate() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Timed out waiting for watchlist feedback")
    }

    private actor WatchlistPersistenceGate {
        private var started = false
        private var continuation: CheckedContinuation<Bool, Never>?

        func wait() async -> Bool {
            started = true
            return await withCheckedContinuation { continuation = $0 }
        }

        func waitUntilStarted() async {
            while !started { await Task.yield() }
        }

        func complete(success: Bool) {
            continuation?.resume(returning: success)
            continuation = nil
        }
    }

    func testMembershipIsResolvedOncePerWorldNotPerCardBody() {
        var resolutions = 0
        var revision: UInt64 = 1
        let coordinator = MediaItemActionCoordinator(
            providerResolver: { _ in nil },
            primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true },
            watchlistMembership: { _ in
                resolutions += 1
                return true
            },
            watchlistMembershipRevision: { revision }
        )
        let a = MediaItem(id: "1", title: "A", kind: .movie, sourceAccountID: "acct")
        let b = MediaItem(id: "2", title: "B", kind: .movie, sourceAccountID: "acct")

        for _ in 0..<50 {
            _ = coordinator.isWatchlisted(a)
            _ = coordinator.isWatchlisted(b)
        }
        XCTAssertEqual(resolutions, 2, "one resolution per distinct item, not per call")

        revision = 2
        XCTAssertTrue(coordinator.isWatchlisted(a))
        XCTAssertEqual(resolutions, 3)

        let aAgain = MediaItem(id: "1", title: "A", kind: .movie, sourceAccountID: "acct")
        _ = coordinator.isWatchlisted(aAgain)
        XCTAssertEqual(resolutions, 3)
    }

    func testMembershipCacheIsScopedByAccount() {
        var asked: [String] = []
        let coordinator = MediaItemActionCoordinator(
            providerResolver: { _ in nil },
            primaryAccountID: { nil },
            crossServerWatchSyncEnabled: { false },
            enqueueWatchMutation: { _ in },
            universalWatchlistEnabled: { true },
            watchlistMembership: { item in
                asked.append(item.sourceAccountID ?? "-")
                return false
            },
            watchlistMembershipRevision: { 7 }
        )
        _ = coordinator.isWatchlisted(
            MediaItem(id: "9", title: "T", kind: .movie, sourceAccountID: "plex")
        )
        _ = coordinator.isWatchlisted(
            MediaItem(id: "9", title: "T", kind: .movie, sourceAccountID: "jellyfin")
        )
        XCTAssertEqual(asked, ["plex", "jellyfin"])
    }

    func testMembershipMemoCanBeDroppedUnderAnUnchangedRevision() {
        let cache = UniversalWatchlistMembershipCache.shared
        let series = MediaAliasID()
        let revision: UInt64 = 4_242
        let generation = cache.generation

        cache.store([series], revision: revision)
        XCTAssertEqual(cache.ids(for: revision), [series])

        cache.invalidate()

        XCTAssertNil(cache.ids(for: revision))
        XCTAssertEqual(cache.generation, generation &+ 1)
    }
}

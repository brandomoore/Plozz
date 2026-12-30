import XCTest
import AppRuntime
import CoreModels
@testable import AppShell

final class WatchIdentityExpansionTests: XCTestCase {
    private func applier(
        allAccounts: @escaping @Sendable () async -> [String],
        indexedSources: @escaping @Sendable ([MediaIdentity], MediaItemKind?, String?, Int?, Set<String>) -> [IndexedSource],
        indexedAccountIDs: @escaping @Sendable () -> Set<String>,
        maxAttempts: Int = 6,
        isActive: @escaping @Sendable () async -> Bool = { true }
    ) -> AppShellWatchMutationApplier {
        AppShellWatchMutationApplier(
            isActive: isActive,
            resolveProvider: { _ in nil },
            applyTrakt: { _ in },
            applySimkl: { _ in },
            applyAniList: { _ in },
            applyMAL: { _ in },
            allAccountIDs: allAccounts,
            indexedSeriesSources: { _ in [] },
            indexedSources: indexedSources,
            indexedAccountIDs: indexedAccountIDs,
            maxIdentityExpansionAttempts: maxAttempts
        )
    }

    func testInactiveProfileKeepsExpansionInconclusive() async {
        let applier = applier(
            allAccounts: { ["a"] },
            indexedSources: { _, _, _, _, _ in [] },
            indexedAccountIDs: { [] },
            isActive: { false }
        )

        let expansion = await applier.expandTargets(
            for: movieMutation()
        )

        XCTAssertFalse(expansion.isConclusive)
        XCTAssertTrue(expansion.targets.isEmpty)
    }

    private func movieMutation(attempts: Int = 0) -> WatchMutation {
        WatchMutation(
            capturedAt: Date(),
            canonicalMediaID: "imdb:tt6718170",
            resumePosition: 1647,
            targets: [WatchMutationTarget(accountID: "a", itemID: "420")],
            attempts: attempts,
            expansionPending: true,
            identities: [.external(source: "imdb", value: "tt6718170")]
        )
    }

    func testExpansionGrowsWithIndexAndConcludesWhenAllWarm() async {
        var indexed: Set<String> = ["a"]
        var union: [IndexedSource] = [IndexedSource(accountID: "a", itemID: "420", providerKind: .plex, kind: .movie)]
        let applier = applier(
            allAccounts: { ["a", "b", "c", "d"] },
            indexedSources: { _, _, _, _, _ in union },
            indexedAccountIDs: { indexed }
        )
        let mutation = movieMutation()

        let cold = await applier.expandTargets(for: mutation)
        XCTAssertFalse(cold.isConclusive, "A partially-warm index must keep expansion pending")
        XCTAssertEqual(Set(cold.inconclusiveAccountIDs), ["b", "c", "d"])
        XCTAssertEqual(Set(cold.targets.map(\.id)), ["a:420"])

        indexed = ["a", "b", "c", "d"]
        union = [
            IndexedSource(accountID: "a", itemID: "420", providerKind: .plex, kind: .movie),
            IndexedSource(accountID: "b", itemID: "6950", providerKind: .plex, kind: .movie),
            IndexedSource(accountID: "c", itemID: "j-1", providerKind: .jellyfin, kind: .movie),
            IndexedSource(accountID: "d", itemID: "j-2", providerKind: .jellyfin, kind: .movie)
        ]
        let warm = await applier.expandTargets(for: mutation)
        XCTAssertTrue(warm.isConclusive, "Once every active account is indexed the union is complete")
        XCTAssertEqual(Set(warm.targets.map(\.id)), ["a:420", "b:6950", "c:j-1", "d:j-2"])
    }

    func testAttemptBudgetForcesConclusionSoOutboxCantLeak() async {
        let applier = applier(
            allAccounts: { ["a", "ghost"] },
            indexedSources: { _, _, _, _, _ in [IndexedSource(accountID: "a", itemID: "420", kind: .movie)] },
            indexedAccountIDs: { ["a"] }, // "ghost" never indexes
            maxAttempts: 3
        )
        let young = await applier.expandTargets(for: movieMutation(attempts: 2))
        XCTAssertFalse(young.isConclusive, "Below the budget it keeps retrying the missing account")

        let exhausted = await applier.expandTargets(for: movieMutation(attempts: 3))
        XCTAssertTrue(exhausted.isConclusive, "At the budget it concludes so the mutation can prune")
        XCTAssertEqual(Set(exhausted.targets.map(\.id)), ["a:420"])
    }

    func testIdentitylessMutationIsConclusiveNoOp() async {
        let applier = applier(
            allAccounts: { ["a", "b"] },
            indexedSources: { _, _, _, _, _ in [] },
            indexedAccountIDs: { ["a"] }
        )
        var mutation = movieMutation()
        mutation.identities = []
        let expansion = await applier.expandTargets(for: mutation)
        XCTAssertEqual(expansion, .none)
        XCTAssertTrue(expansion.isConclusive)
    }

    // MARK: - Split-guard: a bad shared external id must not cross-mark

    func testMovieFanOutSplitsBadSharedExternalID() async {
        let sharedID = MediaIdentity.external(source: "tmdb", value: "934433")
        let snapshot = IdentityIndexSnapshot(byIdentity: [
            sharedID: [
                IndexedSource(accountID: "plex", itemID: "s7", providerKind: .plex, kind: .movie,
                              normalizedTitle: MediaItemIdentity.normalizedTitle("Scream 7"), year: 2026),
                IndexedSource(accountID: "jf", itemID: "s6", providerKind: .jellyfin, kind: .movie,
                              normalizedTitle: MediaItemIdentity.normalizedTitle("Scream 6"), year: 2023)
            ]
        ])
        let applier = applier(
            allAccounts: { ["plex", "jf"] },
            indexedSources: { identities, kind, anchorTitle, anchorYear, rejectedSourceIDs in
                snapshot.sources(forIdentities: identities, kind: kind, anchorTitle: anchorTitle,
                                 anchorYear: anchorYear, rejectedSourceIDs: rejectedSourceIDs)
            },
            indexedAccountIDs: { ["plex", "jf"] }
        )

        var scream7 = MediaItem(id: "s7", title: "Scream 7", kind: .movie, productionYear: 2026, providerIDs: ["Tmdb": "934433"])
        scream7.sourceAccountID = "plex"
        let mutation = WatchMutationFactory.playedToggle(item: scream7, played: true, primaryAccountID: "plex")
        let unwrapped = try! XCTUnwrap(mutation)

        XCTAssertEqual(unwrapped.anchorTitle, "scream 7")
        XCTAssertEqual(unwrapped.anchorYear, 2026)

        let expansion = await applier.expandTargets(for: unwrapped)
        XCTAssertEqual(Set(expansion.targets.map(\.id)), ["plex:s7"], "Scream 6 must not be marked watched")
    }
}

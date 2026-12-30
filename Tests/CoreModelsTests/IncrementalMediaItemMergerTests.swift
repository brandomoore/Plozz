import XCTest
@testable import CoreModels

final class IncrementalMediaItemMergerTests: XCTestCase {
    func testInlineCollectionsStayAccountScopedEvenOnTheSameServer() {
        let collections = ["first", "second"].map {
            MediaItem(id: "42", title: "Cuts", kind: .collection,
                      providerIDs: ["Tmdb": "123"], sourceAccountID: $0)
        }
        let info: (String) -> SourceServerInfo? = {
            SourceServerInfo(providerKind: .plex, serverName: "Server", accountName: $0, serverID: "same-server")
        }
        for expose in [false, true] {
            var revision = 0
            var merger = IncrementalMediaItemMerger(
                serverInfo: info,
                identitySources: { item in
                    XCTAssertNotEqual(item.kind, .collection, "Curated membership must not consult the title index.")
                    return []
                },
                identityRevision: { revision }
            )
            merger.append([collections[0]])
            if expose { _ = merger.mergedItems() }
            merger.append([collections[1]])
            revision += 1
            let result = merger.mergedItems()
            XCTAssertEqual(result.map(\.sourceAccountID), ["first", "second"])
            XCTAssertEqual(result, MediaItemMerger.merge(collections, serverInfo: info))
            merger.append([collections[0]])
            XCTAssertEqual(merger.mergedItems().count, 2, "Same-account duplicate collections still collapse.")
        }
    }

    func testSparseMemberStaysWithItsRefinedGroup() async throws {
        let a = item("a", title: "Movie", account: "server", ids: ["Imdb": "tt111", "Tmdb": "123"])
        let b = item("b", title: "Movie", account: "server", ids: ["Tmdb": "123"])
        let c = item("c", title: "Movie", account: "server", ids: ["Imdb": "tt222", "Tmdb": "123"])
        let index = IdentityIndex()
        await index.ingest([a, b, c].map {
            item($0.id, title: "Movie", account: "server", ids: ["Tmdb": "123"])
        }, accountID: "server")
        let snapshot = await index.snapshot()
        for expose in [false, true] {
            var merger = IncrementalMediaItemMerger(identitySources: { snapshot.sourceRefs(for: $0) })
            merger.append([a, b])
            if expose { _ = merger.mergedItems() }
            merger.append([c])
            let cards = merger.mergedItems()
            XCTAssertEqual(cards.count, 2)
            let conflicting = try XCTUnwrap(cards.first { $0.id == "c" })
            XCTAssertEqual(conflicting.sources.map(\.id), ["server:c"])
            XCTAssertTrue(conflicting.rejectedSourceIDs.contains("server:b"))
        }
    }

    func testCarriedSourcesRejectLoadedContradictionsWithoutSharedMergeKeys() throws {
        var a = item("a", title: "Movie", account: "server", ids: ["Imdb": "tt111"])
        let b = item("b", title: "Movie", account: "server", ids: ["Imdb": "tt222"])
        a.sources = ["a", "b"].map { MediaSourceRef(accountID: "server", itemID: $0, kind: .movie) }
        for inputs in [[a, b], [b, a]] {
            var results = [MediaItemMerger.merge(inputs)]
            for expose in [false, true] {
                var merger = IncrementalMediaItemMerger()
                merger.append([inputs[0]])
                if expose { _ = merger.mergedItems() }
                merger.append([inputs[1]])
                results.append(merger.mergedItems())
            }
            for cards in results {
                XCTAssertEqual(cards.count, 2)
                let owned = try XCTUnwrap(cards.first { $0.id == "a" })
                XCTAssertEqual(owned.sources.map(\.id), ["server:a"])
                XCTAssertTrue(owned.rejectedSourceIDs.contains("server:b"))
            }
        }
    }

    func testExposedCompatibleClustersAreNotRejectedWhenIndexWarms() {
        let a = item("a", title: "Movie", account: "server", ids: ["Imdb": "tt111"])
        let b = item("b", title: "Movie", account: "server", ids: ["Tmdb": "123"])
        let c = item("c", title: "Movie", account: "server", ids: ["Imdb": "tt111", "Tmdb": "123"])
        var refs: [MediaSourceRef] = []
        var merger = IncrementalMediaItemMerger(identitySources: { _ in refs })
        merger.append([a, b])
        XCTAssertEqual(merger.mergedItems().count, 2)
        refs = ["a", "b", "c"].map { MediaSourceRef(accountID: "server", itemID: $0, kind: .movie) }
        merger.append([c])
        let cards = merger.mergedItems()
        XCTAssertEqual(cards.count, 2, "Keep exposed positions stable")
        XCTAssertTrue(cards.allSatisfy { $0.rejectedSourceIDs.isEmpty })
        XCTAssertTrue(cards[0].sources.contains { $0.itemID == "b" })
    }

    func testColdIndexRecordsRejectionsBeforeAndAfterExposingPages() {
        let a = item("a", title: "Movie", account: "server", ids: ["Imdb": "tt111", "Tmdb": "123"])
        let b = item("b", title: "Movie", account: "server", ids: ["Imdb": "tt222", "Tmdb": "123"])
        for expose in [true, false] {
            var merger = IncrementalMediaItemMerger()
            merger.append([a])
            if expose { _ = merger.mergedItems() }
            merger.append([b])
            let cards = merger.mergedItems()
            XCTAssertEqual(cards.count, 2)
            XCTAssertTrue(cards[0].rejectedSourceIDs.contains("server:b"))
            XCTAssertTrue(cards[1].rejectedSourceIDs.contains("server:a"))
        }
    }

    func testSparseReloadCannotClearPersistedPeerRejection() throws {
        let a = MediaItem(id: "a", title: "Movie", kind: .movie,
                          providerIDs: ["Imdb": "tt111", "Tmdb": "123"], sourceAccountID: "server",
                          rejectedSourceIDs: ["server:b"])
        let b = MediaItem(id: "b", title: "Movie", kind: .movie,
                          providerIDs: ["Tmdb": "123"], sourceAccountID: "server")
        let restored = try JSONDecoder().decode(MediaItem.self, from: JSONEncoder().encode(a))
        let refs = [MediaSourceRef(accountID: "server", itemID: "a", kind: .movie),
                    MediaSourceRef(accountID: "server", itemID: "b", kind: .movie)]
        for cards in [
            MediaItemMerger.merge([restored, b], identitySources: { _ in refs }),
            merged([[restored], [b]], identitySources: { _ in refs })
        ] {
            XCTAssertEqual(cards.count, 2)
            XCTAssertTrue(cards.first?.rejectedSourceIDs.contains("server:b") == true)
            XCTAssertFalse(cards.first?.sources.contains { $0.itemID == "b" } == true)
        }
    }

    private func item(
        _ id: String,
        title: String,
        kind: MediaItemKind = .movie,
        year: Int? = nil,
        account: String,
        ids: [String: String] = [:]
    ) -> MediaItem {
        MediaItem(
            id: id,
            title: title,
            kind: kind,
            productionYear: year,
            providerIDs: ids,
            sourceAccountID: account
        )
    }

    private func merged(
        _ batches: [[MediaItem]],
        serverInfo: @escaping (String) -> SourceServerInfo? = { _ in nil },
        identitySources: @escaping (MediaItem) -> [MediaSourceRef] = { _ in [] }
    ) -> [MediaItem] {
        var merger = IncrementalMediaItemMerger(
            serverInfo: serverInfo,
            identitySources: identitySources
        )
        for batch in batches { merger.append(batch) }
        return merger.mergedItems()
    }

    private func assertMatchesBatch(
        _ batches: [[MediaItem]],
        serverInfo: @escaping (String) -> SourceServerInfo? = { _ in nil },
        identitySources: @escaping (MediaItem) -> [MediaSourceRef] = { _ in [] },
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let incremental = merged(batches, serverInfo: serverInfo, identitySources: identitySources)
        let batch = MediaItemMerger.merge(
            batches.flatMap { $0 },
            serverInfo: serverInfo,
            identitySources: identitySources
        )
        XCTAssertEqual(
            incremental.map(\.id),
            batch.map(\.id),
            "merged card order/identity diverged from the batch merger",
            file: file,
            line: line
        )
        XCTAssertEqual(
            incremental.map { Set($0.sources.map(\.id)) },
            batch.map { Set($0.sources.map(\.id)) },
            "per-card source fan-out diverged from the batch merger",
            file: file,
            line: line
        )
    }

    // MARK: Equivalence with the batch merger

    func testConflictingSourcesStayIsolatedAcrossPageBoundaries() async {
        for kind in [MediaItemKind.movie, .series] {
            for carried in [false, true] {
                var first = item(
                    "first", title: "Same Title", kind: kind, account: "server",
                    ids: ["Imdb": "tt111", "Tmdb": "123"]
                )
                var second = item(
                    "second", title: "Same Title", kind: kind, account: "server",
                    ids: ["Imdb": "tt222", "Tmdb": "123"]
                )
                if carried {
                    let refs = [first, second].map {
                        MediaSourceRef(accountID: "server", itemID: $0.id, kind: kind)
                    }
                    first.sources = refs
                    second.sources = refs
                }
                let index = IdentityIndex()
                var sparseFirst = first
                sparseFirst.providerIDs = ["Tmdb": "123"]
                var sparseSecond = second
                sparseSecond.providerIDs = ["Tmdb": "123"]
                await index.ingest([sparseFirst, sparseSecond], accountID: "server")
                let snapshot = await index.snapshot()
                for exposeFirstPage in [false, true] {
                    var merger = IncrementalMediaItemMerger(
                        identitySources: { snapshot.sourceRefs(for: $0) }
                    )
                    merger.append([first])
                    if exposeFirstPage {
                        XCTAssertEqual(merger.slice(from: 0, limit: 1).map(\.id), [first.id])
                    }
                    merger.append([second])
                    let result = merger.mergedItems()
                    XCTAssertEqual(result.map(\.id), [first.id, second.id])
                    for card in result {
                        XCTAssertEqual(card.sources.map(\.itemID), [card.id])
                    }
                }
                assertMatchesBatch([[first], [second]], identitySources: { snapshot.sourceRefs(for: $0) })
            }
        }
    }

    func testEmptyInputProducesNothing() {
        XCTAssertTrue(merged([]).isEmpty)
        XCTAssertTrue(merged([[]]).isEmpty)
    }

    func testDistinctTitlesArePreservedInFirstAppearanceOrder() {
        let batches = [
            [item("1", title: "Arrival", year: 2016, account: "plex")],
            [item("2", title: "Dune", year: 2021, account: "plex")],
            [item("3", title: "Sicario", year: 2015, account: "plex")]
        ]
        XCTAssertEqual(merged(batches).map(\.title), ["Arrival", "Dune", "Sicario"])
        assertMatchesBatch(batches)
    }

    func testDuplicateArrivingInALaterBatchStillCollapses() {
        let batches = [
            [
                item("p1", title: "Dune", year: 2021, account: "plex", ids: ["tmdb": "438631"]),
                item("p2", title: "Arrival", year: 2016, account: "plex")
            ],
            [item("j1", title: "Dune", year: 2021, account: "jelly", ids: ["tmdb": "438631"])]
        ]
        let result = merged(batches)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.map(\.id), ["p1", "p2"])
        XCTAssertEqual(Set(result[0].sources.map(\.accountID)), ["plex", "jelly"])
        assertMatchesBatch(batches)
    }

    func testLaterItemBridgingTwoExistingClustersKeepsTheEarlierPosition() {
        let batches = [
            [
                item("a", title: "Dune", year: 2021, account: "plex", ids: ["tmdb": "438631"]),
                item("filler", title: "Arrival", year: 2016, account: "plex"),
                item("b", title: "Dune", year: 2021, account: "jelly", ids: ["imdb": "tt1160419"])
            ],
            [
                item(
                    "c",
                    title: "Dune",
                    year: 2021,
                    account: "share",
                    ids: ["tmdb": "438631", "imdb": "tt1160419"]
                )
            ]
        ]
        let result = merged(batches)
        XCTAssertEqual(result.map(\.id), ["a", "filler"])
        XCTAssertEqual(Set(result[0].sources.map(\.accountID)), ["plex", "jelly", "share"])
        assertMatchesBatch(batches)
    }

    func testSameServerTwoAccountsCollapseByServerScopedItemID() {
        let info: (String) -> SourceServerInfo? = { accountID in
            SourceServerInfo(
                providerKind: .jellyfin,
                serverName: "Home",
                accountName: accountID,
                serverID: "server-1"
            )
        }
        let batches = [
            [item("42", title: "Sicario", year: 2015, account: "user-a")],
            [item("42", title: "Sicario", year: 2015, account: "user-b")]
        ]
        let result = merged(batches, serverInfo: info)
        XCTAssertEqual(result.count, 1)
        assertMatchesBatch(batches, serverInfo: info)
    }

    func testIdentityIndexMembershipMergesRowsWithNoSharedExternalID() {
        let sources: (MediaItem) -> [MediaSourceRef] = { item in
            guard item.sourceAccountID == "plex" else { return [] }
            return [MediaSourceRef(accountID: "jelly", itemID: "j1", kind: .movie)]
        }
        let batches = [
            [item("p1", title: "Dune", year: 2021, account: "plex")],
            [item("j1", title: "Dune 2021", year: 2021, account: "jelly")]
        ]
        let result = merged(batches, identitySources: sources)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].id, "p1")
        assertMatchesBatch(batches, identitySources: sources)
    }

    func testSplitGuardStillEjectsAContradictingMember() {
        let batches = [
            [
                item("a", title: "Scream 6", year: 2023, account: "plex", ids: ["tmdb": "934433"]),
                item("b", title: "Scream 7", year: 2026, account: "jelly", ids: ["tmdb": "934433"])
            ]
        ]
        XCTAssertEqual(merged(batches).count, 2)
        assertMatchesBatch(batches)
    }

    func testBatchBoundariesDoNotChangeTheResult() {
        let items = [
            item("a", title: "Dune", year: 2021, account: "plex", ids: ["tmdb": "438631"]),
            item("b", title: "Arrival", year: 2016, account: "plex"),
            item("c", title: "Dune", year: 2021, account: "jelly", ids: ["tmdb": "438631"]),
            item("d", title: "Sicario", year: 2015, account: "jelly"),
            item("e", title: "Arrival", year: 2016, account: "jelly", ids: ["tmdb": "329865"])
        ]
        let oneAtATime = merged(items.map { [$0] }).map(\.id)
        let inPairs = merged([Array(items[0..<2]), Array(items[2..<4]), [items[4]]]).map(\.id)
        let allAtOnce = merged([items]).map(\.id)
        XCTAssertEqual(oneAtATime, allAtOnce)
        XCTAssertEqual(inPairs, allAtOnce)
    }

    func testUnionKeepsMembersInGlobalArrivalOrderNotClusterOrder() {
        let batches = [
            [
                item("a", title: "Dune", year: 2021, account: "acct-a", ids: ["tmdb": "438631"]),
                item("b", title: "Dune", year: 2021, account: "acct-b", ids: ["imdb": "tt1160419"]),
                item("d", title: "Dune", year: 2021, account: "acct-d", ids: ["tmdb": "438631"])
            ],
            [
                item(
                    "e",
                    title: "Dune",
                    year: 2021,
                    account: "acct-e",
                    ids: ["tmdb": "438631", "imdb": "tt1160419"]
                )
            ]
        ]
        let result = merged(batches)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(
            result[0].sources.map(\.accountID),
            ["acct-a", "acct-b", "acct-d", "acct-e"],
            "sources follow global arrival order, not the order clusters happened to fuse"
        )
        assertMatchesBatch(batches)
    }

    // MARK: Identity-index growth

    func testIndexGrowthRelinksCardsThatWereFoldedBeforeItWarmed() {
        final class Index: @unchecked Sendable {
            var revision = 0
            var linked = false
            func sources(_ item: MediaItem) -> [MediaSourceRef] {
                guard linked, item.sourceAccountID == "plex" else { return [] }
                return [MediaSourceRef(accountID: "jelly", itemID: "j1", kind: .movie)]
            }
        }
        let index = Index()
        var merger = IncrementalMediaItemMerger(
            identitySources: { index.sources($0) },
            identityRevision: { index.revision }
        )
        merger.append([item("p1", title: "Dune", year: 2021, account: "plex")])
        merger.append([item("j1", title: "Dune 2021", year: 2021, account: "jelly")])
        XCTAssertEqual(merger.count, 2, "unlinked to begin with")

        index.linked = true
        index.revision += 1
        merger.append([item("x1", title: "Arrival", year: 2016, account: "plex")])

        let result = merger.mergedItems()
        XCTAssertEqual(result.count, 2, "Dune collapsed to one card; Arrival is its own")
        XCTAssertEqual(
            result.first { $0.title.hasPrefix("Dune") }?.id,
            "p1",
            "the earlier row still fronts the merged card"
        )
        XCTAssertEqual(result.map(\.id), ["p1", "x1"], "arrival order survives the re-fold")
    }

    func testIndexGrowthIsNotFoldedInOnceItemsHaveBeenHandedOut() {
        final class Index: @unchecked Sendable {
            var revision = 0
            var linked = false
            func sources(_ item: MediaItem) -> [MediaSourceRef] {
                guard linked, item.sourceAccountID == "plex" else { return [] }
                return [MediaSourceRef(accountID: "jelly", itemID: "j1", kind: .movie)]
            }
        }
        let index = Index()
        var merger = IncrementalMediaItemMerger(
            identitySources: { index.sources($0) },
            identityRevision: { index.revision }
        )
        merger.append([
            item("p1", title: "Dune", year: 2021, account: "plex"),
            item("j1", title: "Dune 2021", year: 2021, account: "jelly")
        ])
        XCTAssertEqual(merger.slice(from: 0, limit: 20).count, 2)

        index.linked = true
        index.revision += 1
        merger.append([item("x1", title: "Arrival", year: 2016, account: "plex")])
        XCTAssertEqual(
            merger.mergedItems().map(\.id), ["p1", "j1", "x1"],
            "indices already handed out stay put"
        )
    }

    func testUnchangedIndexRevisionDoesNotRefold() {
        var reads = 0
        var merger = IncrementalMediaItemMerger(
            identitySources: { _ in
                reads += 1
                return []
            },
            identityRevision: { 7 }
        )
        merger.append([item("a", title: "A", account: "x")])
        merger.append([item("b", title: "B", account: "x")])
        merger.append([item("c", title: "C", account: "x")])
        XCTAssertEqual(reads, 3, "one identity lookup per inserted item, never a re-fold")
    }

    func testExposedPrefixNeverMovesWhenTheSplitGuardWouldInsertACard() {
        var merger = IncrementalMediaItemMerger()
        merger.append([
            item("s6", title: "Scream 6", year: 2023, account: "plex", ids: ["tmdb": "934433"]),
            item("ar", title: "Arrival", year: 2016, account: "plex")
        ])
        let exposed = merger.slice(from: 0, limit: 20).map(\.id)
        XCTAssertEqual(exposed, ["s6", "ar"])

        merger.append([
            item("s7", title: "Scream 7", year: 2026, account: "jelly", ids: ["tmdb": "934433"])
        ])
        let after = merger.mergedItems().map(\.id)
        XCTAssertEqual(
            Array(after.prefix(exposed.count)), exposed,
            "the exposed prefix is untouched"
        )
        XCTAssertEqual(after, ["s6", "ar", "s7"], "the contradicting title lands at the tail, still reachable")
    }

    func testLaterCopiesJoinTheTailCardTheSplitCreatedRatherThanMultiplying() {
        var merger = IncrementalMediaItemMerger()
        merger.append([
            item("s6", title: "Scream 6", year: 2023, account: "plex", ids: ["tmdb": "934433"])
        ])
        XCTAssertEqual(merger.slice(from: 0, limit: 20).map(\.id), ["s6"])

        merger.append([
            item("s7a", title: "Scream 7", year: 2026, account: "jelly", ids: ["tmdb": "934433"])
        ])
        merger.append([
            item("s7b", title: "Scream 7", year: 2026, account: "share", ids: ["tmdb": "934433"])
        ])

        let result = merger.mergedItems()
        XCTAssertEqual(result.map(\.id), ["s6", "s7a"], "the third copy folded into the tail card")
        XCTAssertEqual(
            Set(result[1].sources.map(\.accountID)), ["jelly", "share"],
            "and contributed its server to it"
        )
    }

    func testBeforeExposureTheSplitGuardStillPartitionsExactlyLikeBatch() {
        let batches = [
            [item("s6", title: "Scream 6", year: 2023, account: "plex", ids: ["tmdb": "934433"])],
            [item("s7", title: "Scream 7", year: 2026, account: "jelly", ids: ["tmdb": "934433"])]
        ]
        assertMatchesBatch(batches)
    }

    // MARK: Differential fuzz against the batch merger

    private struct SeededRandom: RandomNumberGenerator {
        private var state: UInt64
        init(seed: UInt64) { self.state = seed &* 6364136223846793005 &+ 1442695040888963407 }
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    func testIncrementalFoldMatchesBatchMergeAcrossRandomBatchSplits() {
        let titles = ["Dune", "Arrival", "Sicario", "Scream 6", "Scream 7", "Heat"]
        let accounts = ["plex", "jelly", "share"]

        for seed in UInt64(1)...200 {
            var rng = SeededRandom(seed: seed)
            var corpus: [MediaItem] = []
            for index in 0..<12 {
                let title = titles.randomElement(using: &rng)!
                let account = accounts.randomElement(using: &rng)!
                let sharesBadID = title.hasPrefix("Scream")
                var ids: [String: String] = [:]
                if Bool.random(using: &rng) {
                    ids["tmdb"] = sharesBadID ? "934433" : "id-\(title)"
                }
                if Bool.random(using: &rng) {
                    ids["imdb"] = "tt-\(title)"
                }
                corpus.append(
                    item(
                        "i\(index)",
                        title: title,
                        kind: Bool.random(using: &rng) ? .movie : .series,
                        year: sharesBadID ? (title == "Scream 6" ? 2023 : 2026) : 2000 + index,
                        account: account,
                        ids: ids
                    )
                )
            }

            var batches: [[MediaItem]] = []
            var remaining = corpus[...]
            while !remaining.isEmpty {
                let size = Int.random(in: 1...4, using: &rng)
                batches.append(Array(remaining.prefix(size)))
                remaining = remaining.dropFirst(size)
            }

            let incremental = merged(batches)
            let batch = MediaItemMerger.merge(corpus)
            XCTAssertEqual(
                incremental.map(\.id), batch.map(\.id),
                "card order/identity diverged (seed \(seed), batch sizes \(batches.map(\.count)))"
            )
            XCTAssertEqual(
                incremental.map { Set($0.sources.map(\.accountID)) },
                batch.map { Set($0.sources.map(\.accountID)) },
                "per-card source fan-out diverged (seed \(seed))"
            )
        }
    }

    // MARK: Slicing

    func testSliceReturnsTheRequestedWindowAndClamps() {
        var merger = IncrementalMediaItemMerger()
        merger.append((0..<10).map { item("\($0)", title: "T\($0)", account: "plex") })
        XCTAssertEqual(merger.count, 10)
        XCTAssertEqual(merger.slice(from: 3, limit: 4).map(\.id), ["3", "4", "5", "6"])
        XCTAssertEqual(merger.slice(from: 8, limit: 10).map(\.id), ["8", "9"])
        XCTAssertTrue(merger.slice(from: 20, limit: 5).isEmpty)
        XCTAssertTrue(merger.slice(from: -5, limit: 0).isEmpty)
    }
}

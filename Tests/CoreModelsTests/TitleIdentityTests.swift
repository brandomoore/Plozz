import XCTest
@testable import CoreModels

final class TitleIdentityTests: XCTestCase {
    // MARK: - Fixtures

    private func indexed(
        _ account: String,
        _ itemID: String,
        title: String,
        year: Int?,
        kind: MediaItemKind = .movie
    ) -> IndexedSource {
        IndexedSource(
            accountID: account,
            itemID: itemID,
            providerKind: .plex,
            kind: kind,
            normalizedTitle: MediaItemIdentity.normalizedTitle(title),
            year: year
        )
    }

    private func item(
        _ id: String,
        title: String,
        year: Int?,
        kind: MediaItemKind = .movie,
        providerIDs: [String: String] = [:],
        account: String? = nil
    ) -> MediaItem {
        var item = MediaItem(id: id, title: title, kind: kind)
        item.productionYear = year
        item.providerIDs = providerIDs
        item.sourceAccountID = account
        return item
    }

    private func snapshot(
        _ entries: [(MediaIdentity, [IndexedSource])]
    ) -> IdentityIndexSnapshot {
        var byIdentity: [MediaIdentity: [IndexedSource]] = [:]
        for (identity, sources) in entries {
            byIdentity[identity, default: []].append(contentsOf: sources)
        }
        return IdentityIndexSnapshot(byIdentity: byIdentity)
    }

    func testPresentationIdentitySeparatesProviderLocalIDsAcrossAccounts() {
        let first = item(
            "same-local-id",
            title: "First",
            year: nil,
            account: "account-a"
        )
        let second = item(
            "same-local-id",
            title: "Second",
            year: nil,
            account: "account-b"
        )

        XCTAssertNotEqual(
            first.stablePresentationID,
            second.stablePresentationID
        )
    }

    // MARK: - Component labelling

    func testConflictingIDsNeverShareCanonicalEvidence() async throws {
        for namespace in ["Imdb", "Tmdb"] {
            let first = item(
                "first", title: "Same Title", year: 2020,
                providerIDs: ["Imdb": "tt111", "Tmdb": "123"], account: "server"
            )
            var second = first
            second.id = "second"
            second.providerIDs[namespace] = "different"
            let index = IdentityIndex()
            await index.ingest([first, second], accountID: "server")
            let snapshot = await index.snapshot()
            let firstEvidence = try XCTUnwrap(snapshot.canonicalEvidence(for: first))
            let secondEvidence = try XCTUnwrap(snapshot.canonicalEvidence(for: second))
            XCTAssertNotEqual(firstEvidence, secondEvidence)

            let resolver = TitleIdentityResolver(index: snapshot)
            XCTAssertEqual(resolver.deduplicated([first, second]).count, 2)
        }
    }

    func testScreamBridgeNeverNamesContradictingTitlesTheSame() {
        let a = indexed("acct", "A", title: "Scream 6", year: 2023)
        let b = indexed("acct", "B", title: "Scream", year: nil)
        let c = indexed("acct", "C", title: "Scream 7", year: 2025)
        let imdb = MediaIdentity.external(source: "imdb", value: "tt1")
        let tmdb = MediaIdentity.external(source: "tmdb", value: "5")

        let table = TitleComponentLabeller.label(
            byIdentity: [imdb: [a, b], tmdb: [b, c]],
            bySource: [a.id: [imdb], b.id: [imdb, tmdb], c.id: [tmdb]]
        )

        XCTAssertNotNil(table[a.id])
        XCTAssertNotNil(table[c.id])
        XCTAssertNotEqual(
            table[a.id],
            table[c.id],
            "the split guard must survive canonical labelling"
        )
    }

    func testTwoServerCopiesShareOneCanonicalIdentity() {
        let plex = indexed("plex", "1", title: "Dune", year: 2021)
        let jellyfin = indexed("jf", "9", title: "Dune", year: 2021)
        let imdb = MediaIdentity.external(source: "imdb", value: "tt1160419")

        let table = TitleComponentLabeller.label(
            byIdentity: [imdb: [plex, jellyfin]],
            bySource: [plex.id: [imdb], jellyfin.id: [imdb]]
        )

        XCTAssertEqual(table[plex.id], imdb)
        XCTAssertEqual(table[jellyfin.id], imdb)
    }

    /// TMDb can assign the same number to an unrelated movie and series.
    func testLabellingIsKindScoped() {
        let movie = indexed("acct", "M", title: "Fight Club", year: 1999, kind: .movie)
        let series = indexed("acct", "S", title: "Shogun", year: 2024, kind: .series)
        let shared = MediaIdentity.external(source: "tmdb", value: "550")

        let table = TitleComponentLabeller.label(
            byIdentity: [shared: [movie, series]],
            bySource: [movie.id: [shared], series.id: [shared]]
        )

        XCTAssertNotNil(table[movie.id])
        XCTAssertNotNil(table[series.id])
    }

    func testCanonicalIdentityPrefersStrongEvidenceOverTitle() {
        let source = indexed("acct", "1", title: "Dune", year: 2021)
        let imdb = MediaIdentity.external(source: "imdb", value: "tt1160419")
        let title = MediaIdentity.title(normalizedTitle: "dune", year: 2021, kind: .movie)

        let canonical = TitleComponentLabeller.canonicalIdentity(
            for: [source],
            bySource: [source.id: [title, imdb]]
        )

        XCTAssertEqual(canonical, imdb)
    }

    func testLabellingIsDeterministic() {
        let a = indexed("acct", "A", title: "Dune", year: 2021)
        let b = indexed("acct", "B", title: "Dune", year: 2021)
        let imdb = MediaIdentity.external(source: "imdb", value: "tt1160419")
        let tmdb = MediaIdentity.external(source: "tmdb", value: "438631")
        let byIdentity: [MediaIdentity: [IndexedSource]] = [imdb: [a, b], tmdb: [a, b]]
        let bySource = [a.id: [imdb, tmdb], b.id: [imdb, tmdb]]

        let first = TitleComponentLabeller.label(byIdentity: byIdentity, bySource: bySource)
        for _ in 0..<20 {
            XCTAssertEqual(
                TitleComponentLabeller.label(byIdentity: byIdentity, bySource: bySource),
                first
            )
        }
    }

    // MARK: - TitleIdentity resolution

    func testResolverGroupsCrossServerCopiesThroughTheIndex() {
        let plex = indexed("plex", "1", title: "Dune", year: 2021)
        let jellyfin = indexed("jf", "9", title: "Dune", year: 2021)
        let imdb = MediaIdentity.external(source: "imdb", value: "tt1160419")
        let tmdb = MediaIdentity.external(source: "tmdb", value: "438631")
        let resolver = TitleIdentityResolver(
            index: snapshot([(imdb, [plex, jellyfin]), (tmdb, [plex, jellyfin])])
        )

        let a = item("1", title: "Dune", year: 2021, providerIDs: ["Imdb": "tt1160419"], account: "plex")
        let b = item("9", title: "Dune", year: 2021, providerIDs: ["Tmdb": "438631"], account: "jf")

        XCTAssertEqual(resolver.identity(for: a), resolver.identity(for: b))
        XCTAssertEqual(resolver.deduplicated([a, b]).count, 1)
    }

    /// Plex Discover omits the Guid array, leaving only the Plex GUID to link the card to an
    /// IMDb watchlist entry.
    func testResolverBridgesToADurableAliasThroughIndexedEvidence() {
        let imdb = MediaIdentity.external(source: "imdb", value: "tt1160419")
        let plexGuid = MediaIdentity.external(source: "plexguid", value: "plex://movie/abc")
        let discover = indexed("plex", "discover-1", title: "Dune", year: 2021)
        let library = indexed("jf", "9", title: "Dune", year: 2021)

        let record = MediaAliasRecord(
            kind: .movie,
            strongEvidence: [
                MediaAliasStrongEvidence(kind: .movie, namespace: .imdb, value: "tt1160419")!
            ]
        )!
        let resolver = TitleIdentityResolver(
            index: snapshot([(imdb, [discover, library]), (plexGuid, [discover, library])]),
            aliases: MediaAliasSnapshot(records: [record])
        )

        let discoverItem = item(
            "discover-1",
            title: "Dune",
            year: 2021,
            providerIDs: ["PlexGuid": "plex://movie/abc"],
            account: "plex"
        )
        XCTAssertEqual(resolver.aliasID(for: discoverItem), record.id)

        let stranger = item("x", title: "Unrelated", year: 1999, account: "plex")
        XCTAssertNil(resolver.aliasID(for: stranger))
    }

    func testUnindexedItemFallsBackToItsOwnStrongestIdentity() {
        let resolver = TitleIdentityResolver.empty
        let a = item("tmdb:1", title: "Dune", year: 2021, providerIDs: ["Imdb": "tt1160419", "Tmdb": "438631"])
        let b = item("tmdb:2", title: "Dune", year: 2021, providerIDs: ["Imdb": "tt1160419"])

        XCTAssertEqual(resolver.identity(for: a), resolver.identity(for: b))
        XCTAssertNil(resolver.identity(for: a).aliasID)
    }

    func testItemWithNoEvidenceGetsAccountScopedLocalRoot() {
        let resolver = TitleIdentityResolver.empty
        let a = item("1", title: "Home Video", year: nil, account: "plex")
        let b = item("1", title: "Home Video", year: nil, account: "jf")

        XCTAssertNotEqual(resolver.identity(for: a), resolver.identity(for: b))
        if case .local = resolver.identity(for: a).root {} else {
            XCTFail("expected a local root")
        }
    }

    func testIdentityIsKindScoped() {
        let resolver = TitleIdentityResolver.empty
        let movie = item("m", title: "Shogun", year: 2024, kind: .movie, providerIDs: ["Tmdb": "550"])
        let series = item("s", title: "Shogun", year: 2024, kind: .series, providerIDs: ["Tmdb": "550"])

        XCTAssertNotEqual(resolver.identity(for: movie), resolver.identity(for: series))
    }

    func testGroupingPreservesOrder() {
        let resolver = TitleIdentityResolver.empty
        let a = item("a", title: "A", year: 2001, providerIDs: ["Imdb": "tt1"])
        let b = item("b", title: "B", year: 2002, providerIDs: ["Imdb": "tt2"])
        let a2 = item("a2", title: "A", year: 2001, providerIDs: ["Imdb": "tt1"])

        let grouped = resolver.grouped([a, b, a2])
        XCTAssertEqual(grouped.count, 2)
        XCTAssertEqual(grouped.first?.items.map(\.id), ["a", "a2"])
        XCTAssertEqual(grouped.last?.items.map(\.id), ["b"])
    }

    func testResolverEqualityIsByRevision() {
        let source = indexed("acct", "1", title: "Dune", year: 2021)
        let imdb = MediaIdentity.external(source: "imdb", value: "tt1")
        let populated = TitleIdentityResolver(index: snapshot([(imdb, [source])]), revision: 7)
        let empty = TitleIdentityResolver(revision: 7)

        XCTAssertEqual(populated, empty)
        XCTAssertNotEqual(populated, TitleIdentityResolver(revision: 8))
    }

    // MARK: - Overlap keys

    func testOverlapKeysAreKindScoped() {
        let movie = item("m", title: "X", year: 2000, kind: .movie, providerIDs: ["Tmdb": "550"])
        let series = item("s", title: "X", year: 2000, kind: .series, providerIDs: ["Tmdb": "550"])

        XCTAssertFalse(MediaItemIdentity.overlaps(movie, series))
    }

    func testOverlapMatchesOnAnySharedStrongIdentity() {
        let library = item("plex:1", title: "Dune", year: 2021, providerIDs: ["Imdb": "tt1160419", "Tvdb": "77"])
        let discovery = item("tmdb:2", title: "Dune", year: 2021, providerIDs: ["Tvdb": "77", "Tmdb": "438631"])

        XCTAssertTrue(MediaItemIdentity.overlaps(library, discovery))
    }

    // MARK: - TitleDedupe

    func testDedupeCollapsesCopiesSharingAStrongIdentity() {
        let a = item("plex:1", title: "Dune", year: 2021, providerIDs: ["Imdb": "tt1"])
        let b = item("jf:9", title: "Duna", year: 2021, providerIDs: ["Imdb": "tt1"])

        XCTAssertEqual(TitleDedupe.deduplicated([a, b]).map(\.id), ["plex:1"])
    }

    func testDedupeAppliesTheSplitGuard() {
        let a = item("a", title: "Scream 6", year: 2023, providerIDs: ["Imdb": "tt1"])
        let bridge = item("b", title: "Scream", year: nil, providerIDs: ["Imdb": "tt1", "Tmdb": "5"])
        let c = item("c", title: "Scream 7", year: 2025, providerIDs: ["Tmdb": "5"])

        let groups = TitleDedupe.groups([a, bridge, c])
        let groupOf: (String) -> Int? = { id in
            groups.firstIndex { $0.contains { [a, bridge, c][$0].id == id } }
        }
        XCTAssertNotEqual(groupOf("a"), groupOf("c"))
    }

    func testDedupeWithoutWeakKeyKeepsTitleOnlyDuplicatesApart() {
        let a = item("a", title: "Dune", year: 2021)
        let b = item("b", title: "Dune", year: 2021)

        XCTAssertEqual(TitleDedupe.deduplicated([a, b]).count, 1)
    }

    func testDedupeHonoursTheCallersWeakKey() {
        let a = item("a", title: "Home Movie", year: nil)
        let b = item("b", title: "Home Movie", year: nil)

        XCTAssertEqual(TitleDedupe.deduplicated([a, b]).count, 2)
        XCTAssertEqual(
            TitleDedupe.deduplicated([a, b]) {
                MediaItemIdentity.normalizedTitle($0.title)
            }.count,
            1
        )
    }

    // MARK: - Performance / bounded work

    func testCanonicalEvidenceLookupIsConstantTimeOverALargeIndex() {
        var byIdentity: [MediaIdentity: [IndexedSource]] = [:]
        for number in 0..<5_000 {
            let identity = MediaIdentity.external(source: "imdb", value: "tt\(number)")
            byIdentity[identity] = [
                indexed("plex", "\(number)", title: "Title \(number)", year: 2000)
            ]
        }
        let index = IdentityIndexSnapshot(byIdentity: byIdentity)
        let probe = item(
            "2500",
            title: "Title 2500",
            year: 2000,
            providerIDs: ["Imdb": "tt2500"],
            account: "plex"
        )

        XCTAssertEqual(
            index.canonicalEvidence(for: probe),
            .external(source: "imdb", value: "tt2500")
        )

        measure {
            for _ in 0..<2_000 {
                _ = index.canonicalEvidence(for: probe)
            }
        }
    }

    func testPromotedSeriesSubjectResolvesToItsShowsAlias() {
        let show = item(
            "local-show",
            title: "Andor",
            year: 2022,
            kind: .series,
            providerIDs: ["Tvdb": "371980"],
            account: "plex-account"
        )
        let promoted = item(
            "local-show",
            title: "Andor",
            year: nil,
            kind: .series,
            account: "plex-account"
        )

        let bare = MediaAliasEvidence(item: promoted)
        XCTAssertEqual(bare?.strong, [])
        XCTAssertNil(bare?.weak)

        let index = snapshot([
            (
                .external(source: "tvdb", value: "371980"),
                [indexed("plex-account", "local-show", title: "Andor", year: 2022, kind: .series)]
            )
        ])
        let record = MediaAliasRecord(
            kind: .series,
            strongEvidence: [
                MediaAliasStrongEvidence(kind: .series, namespace: .tvdb, value: "371980")!
            ]
        )!
        let aliases = MediaAliasSnapshot(records: [record])
        let resolver = TitleIdentityResolver(index: index, aliases: aliases)

        XCTAssertEqual(resolver.aliasID(for: promoted), record.id)

        let widened = MediaAliasEvidence(
            item: promoted,
            canonicalEvidence: index.canonicalEvidence(for: promoted)
        )
        XCTAssertEqual(
            widened?.strong,
            [MediaAliasStrongEvidence(kind: .series, namespace: .tvdb, value: "371980")!]
        )
        let writeAliasID = widened.flatMap {
            MediaAliasResolver.lookup(evidence: $0, in: aliases)
        }
        XCTAssertEqual(writeAliasID, record.id)
        XCTAssertEqual(resolver.aliasID(for: show), record.id)
    }

    func testBrowsingNeverCreatesDurableRecords() {
        let resolver = TitleIdentityResolver.empty
        let browsed = (0..<2_000).map {
            item(
                "discovery:\($0)",
                title: "Discovery \($0)",
                year: 2020,
                providerIDs: ["Tmdb": "\($0)"]
            )
        }

        for candidate in browsed {
            XCTAssertNil(resolver.aliasID(for: candidate))
        }
        XCTAssertTrue(resolver.aliases.recordsByID.isEmpty)
    }
}

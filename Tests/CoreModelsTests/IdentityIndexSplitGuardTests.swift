import XCTest
@testable import CoreModels

final class IdentityIndexSplitGuardTests: XCTestCase {
    func testFreshIDsRejectContradictoryExactSourceRecovery() async {
        for kind in [MediaItemKind.movie, .series] {
            let stale = MediaItem(
                id: "retagged", title: "Same Title", kind: kind,
                providerIDs: ["Imdb": "tt222", "Tmdb": "123"],
                sourceAccountID: "server"
            )
            var wrongPeer = stale
            wrongPeer.id = "wrong-peer"
            var fresh = stale
            fresh.providerIDs["Imdb"] = "tt111"
            let index = IdentityIndex()
            await index.ingest([stale, wrongPeer], accountID: "server")
            let snapshot = await index.snapshot()

            XCTAssertTrue(snapshot.sourceRefs(for: fresh).isEmpty)
            XCTAssertTrue(snapshot.targets(for: fresh).isEmpty)
            XCTAssertNil(snapshot.canonicalEvidence(for: fresh))

            var correctPeer = fresh
            correctPeer.id = "correct-peer"
            await index.ingest([correctPeer], accountID: "server")
            let updated = await index.snapshot()
            XCTAssertEqual(updated.sourceRefs(for: fresh).map(\.itemID), [correctPeer.id])
            XCTAssertEqual(updated.targets(for: fresh).map(\.itemID), [correctPeer.id])
            XCTAssertEqual(updated.canonicalEvidence(for: fresh), .external(source: "imdb", value: "tt111"))
        }
    }

    func testSparseSeedDoesNotResolveConflictingSourceGroups() async {
        for kind in [MediaItemKind.movie, .series] {
            let seed = MediaItem(
                id: "discovery", title: "Same Title", kind: kind,
                providerIDs: ["Tmdb": "123"],
                availability: .unknown, locallyValidatedPlayableSource: false
            )
            var first = seed
            first.id = "first"
            first.providerIDs["Imdb"] = "tt111"
            var second = first
            second.id = "second"
            second.providerIDs["Imdb"] = "tt222"
            let index = IdentityIndex()
            await index.ingest([first, second], accountID: "server")
            let snapshot = await index.snapshot()
            let identities = MediaItemIdentity.identities(for: seed)

            XCTAssertTrue(snapshot.sourceRefs(for: seed).isEmpty)
            XCTAssertTrue(snapshot.targets(for: seed).isEmpty)
            XCTAssertTrue(snapshot.sources(forIdentities: identities, kind: kind).isEmpty)
            XCTAssertTrue(snapshot.sources(forIdentities: identities).isEmpty)
            XCTAssertNil(snapshot.canonicalEvidence(for: seed))
        }
    }

    func testMergeChecksIndexAgainstAllAcceptedMemberIDs() async {
        let identified = MediaItem(
            id: "identified", title: "Same Title", kind: .movie,
            providerIDs: ["Imdb": "tt111", "Tmdb": "123"], sourceAccountID: "server"
        )
        let richer = MediaItem(
            id: "richer", title: identified.title, kind: .movie,
            people: [MediaPerson(id: "actor", name: "Actor", kind: "Actor")],
            providerIDs: ["Tmdb": "123"], sourceAccountID: "server"
        )
        let wrong = MediaItem(
            id: "wrong", title: identified.title, kind: .movie,
            providerIDs: ["Imdb": "tt222", "Tmdb": "123"], sourceAccountID: "server"
        )
        let index = IdentityIndex()
        await index.ingest([wrong], accountID: "server")
        let snapshot = await index.snapshot()
        let merged = MediaItemMerger.merge(
            [identified, richer], identitySources: { snapshot.sourceRefs(for: $0) }
        )

        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.id, richer.id)
        XCTAssertEqual(Set(merged.first?.sources.map(\.itemID) ?? []), [identified.id, richer.id])
    }

    func testMergeDoesNotRestoreRejectedLoadedMemberFromSparseIndex() async {
        let first = MediaItem(
            id: "first", title: "Same Title", kind: .movie,
            providerIDs: ["Imdb": "tt111", "Tmdb": "123"], sourceAccountID: "server"
        )
        var second = first
        second.id = "second"
        second.providerIDs["Imdb"] = "tt222"
        var sparseFirst = first
        sparseFirst.providerIDs = ["Tmdb": "123"]
        var sparseSecond = second
        sparseSecond.providerIDs = ["Tmdb": "123"]
        let index = IdentityIndex()
        await index.ingest([sparseFirst, sparseSecond], accountID: "server")
        let snapshot = await index.snapshot()
        let merged = MediaItemMerger.merge(
            [first, second], identitySources: { snapshot.sourceRefs(for: $0) }
        )

        XCTAssertEqual(merged.count, 2)
        for item in merged {
            XCTAssertEqual(item.sources.map(\.itemID), [item.id])
        }
    }

    func testConflictingExternalIDRejectsSourceAndItsTransitivePeers() async {
        let seed = MediaItem(
            id: "discovery", title: "Same Title", kind: .movie,
            providerIDs: ["Imdb": "tt111", "Tmdb": "123"],
            availability: .unknown, locallyValidatedPlayableSource: false
        )
        let wrong = MediaItem(
            id: "wrong", title: seed.title, kind: .movie,
            providerIDs: ["Imdb": "tt222", "Tmdb": "123", "Tvdb": "456"]
        )
        let peer = MediaItem(
            id: "wrong-peer", title: seed.title, kind: .movie,
            providerIDs: ["Tvdb": "456"]
        )
        let index = IdentityIndex()
        await index.ingest([wrong, peer], accountID: "only-server")
        let snapshot = await index.snapshot()

        XCTAssertTrue(snapshot.sourceRefs(for: seed).isEmpty)
        XCTAssertTrue(snapshot.targets(for: seed).isEmpty)
        XCTAssertNil(snapshot.canonicalEvidence(for: seed))
    }

    func testMergerDoesNotCombineSharedIDWithContradictoryStrongID() {
        let first = MediaItem(
            id: "first", title: "Same Title", kind: .movie,
            providerIDs: ["Imdb": "tt111", "Tmdb": "123"], sourceAccountID: "server"
        )
        let second = MediaItem(
            id: "second", title: first.title, kind: .movie,
            people: [MediaPerson(id: "actor", name: "Actor", kind: "Actor")],
            providerIDs: ["Imdb": "tt222", "Tmdb": "123"], sourceAccountID: "server"
        )

        XCTAssertEqual(MediaItemMerger.merge([first, second]).map(\.id), [first.id, second.id])
    }

    private func indexedMovie(
        _ account: String,
        _ itemID: String,
        title: String,
        year: Int?,
        provider: ProviderKind = .plex
    ) -> IndexedSource {
        IndexedSource(
            accountID: account,
            itemID: itemID,
            providerKind: provider,
            kind: .movie,
            normalizedTitle: MediaItemIdentity.normalizedTitle(title),
            year: year
        )
    }

    private func probe(_ account: String, _ itemID: String, title: String, year: Int?, tmdb: String) -> MediaItem {
        var item = MediaItem(id: itemID, title: title, kind: .movie, productionYear: year, providerIDs: ["Tmdb": tmdb])
        item.sourceAccountID = account
        return item
    }

    // MARK: - Recovered external id suppresses the title fallback (rule #1)

    func testRecoveredExternalIDSuppressesTitleFallbackBridge() {
        let realID = MediaIdentity.external(source: "tmdb", value: "1640") // real Crash (2004)
        let rowIndexed = indexedMovie("plexA", "crashA", title: "Crash", year: 2004, provider: .plex)
        let realTwin = indexedMovie("jf", "crashJF", title: "Crash", year: 2004, provider: .jellyfin)
        let impostor = indexedMovie("plexB", "crashB", title: "Crash", year: 2004, provider: .plex)
        let snapshot = IdentityIndexSnapshot(byIdentity: [
            realID: [rowIndexed, realTwin],
            .title(normalizedTitle: MediaItemIdentity.normalizedTitle("Crash"), year: 2004, kind: .movie): [impostor]
        ])

        var idlessRow = MediaItem(id: "crashA", title: "Crash", kind: .movie, productionYear: 2004)
        idlessRow.sourceAccountID = "plexA"

        let refs = Set(snapshot.sourceRefs(for: idlessRow).map(\.id))
        XCTAssertTrue(refs.contains("jf:crashJF"), "The recovered external id must still merge the legit twin")
        XCTAssertFalse(refs.contains("plexB:crashB"), "The title fallback must not bridge in a different same-title/year film once a strong id is recovered")
        XCTAssertEqual(refs, ["plexA:crashA", "jf:crashJF"])
    }

    // MARK: - The Scream 6 / Scream 7 false-merge

    func testDifferentMoviesSharingBadExternalIDAreSplitAtIndex() {
        let sharedID = MediaIdentity.external(source: "tmdb", value: "934433")
        let scream7 = indexedMovie("plex", "s7", title: "Scream 7", year: 2026, provider: .plex)
        let scream6 = indexedMovie("jf", "s6", title: "Scream 6", year: 2023, provider: .jellyfin)
        let snapshot = IdentityIndexSnapshot(byIdentity: [sharedID: [scream7, scream6]])

        let s7Refs = snapshot.sourceRefs(for: probe("plex", "s7", title: "Scream 7", year: 2026, tmdb: "934433"))
        XCTAssertEqual(Set(s7Refs.map(\.id)), ["plex:s7"], "Scream 6 must not appear as a source of Scream 7")

        let s6Refs = snapshot.sourceRefs(for: probe("jf", "s6", title: "Scream 6", year: 2023, tmdb: "934433"))
        XCTAssertEqual(Set(s6Refs.map(\.id)), ["jf:s6"], "Scream 7 must not appear as a source of Scream 6")
    }

    func testImpostorReachableOnlyThroughBadIDDoesNotLeakTransitively() {
        let badTmdb = MediaIdentity.external(source: "tmdb", value: "934433")
        let scream6Imdb = MediaIdentity.external(source: "imdb", value: "tt17663992")
        let s7 = indexedMovie("plex", "s7", title: "Scream 7", year: 2026)
        let s6a = indexedMovie("jf", "s6a", title: "Scream 6", year: 2023, provider: .jellyfin)
        let s6b = indexedMovie("emby", "s6b", title: "Scream 6", year: 2023, provider: .jellyfin)
        let snapshot = IdentityIndexSnapshot(byIdentity: [
            badTmdb: [s7, s6a],
            scream6Imdb: [s6a, s6b]
        ])
        let refs = snapshot.sourceRefs(for: probe("plex", "s7", title: "Scream 7", year: 2026, tmdb: "934433"))
        XCTAssertEqual(Set(refs.map(\.id)), ["plex:s7"], "Neither Scream 6 copy may leak into Scream 7")
    }

    // MARK: - Legit merges the guard must NOT break

    func testLocalizedTitleTwinWithMatchingYearStaysMerged() {
        let sharedID = MediaIdentity.external(source: "tmdb", value: "603")
        let english = indexedMovie("plex", "m-en", title: "The Matrix", year: 1999)
        let german = indexedMovie("jf", "m-de", title: "Matrix", year: 1999, provider: .jellyfin)
        let snapshot = IdentityIndexSnapshot(byIdentity: [sharedID: [english, german]])
        let refs = snapshot.sourceRefs(for: probe("plex", "m-en", title: "The Matrix", year: 1999, tmdb: "603"))
        XCTAssertEqual(Set(refs.map(\.id)), ["jf:m-de", "plex:m-en"], "A same-year localized twin must stay merged")
    }

    func testEditionSuffixTwinStaysMerged() {
        let sharedID = MediaIdentity.external(source: "tmdb", value: "438631")
        let bare = indexedMovie("plex", "d1", title: "Dune", year: 2021)
        let annotated = indexedMovie("jf", "d2", title: "Dune 2021", year: nil, provider: .jellyfin)
        let snapshot = IdentityIndexSnapshot(byIdentity: [sharedID: [bare, annotated]])
        let refs = snapshot.sourceRefs(for: probe("plex", "d1", title: "Dune", year: 2021, tmdb: "438631"))
        XCTAssertEqual(Set(refs.map(\.id)), ["jf:d2", "plex:d1"])
    }

    func testSparseTwinWithNoStoredTitleIsNotSplit() {
        let sharedID = MediaIdentity.external(source: "tmdb", value: "550")
        let anchor = indexedMovie("plex", "f1", title: "Fight Club", year: 1999)
        let sparse = IndexedSource(accountID: "jf", itemID: "f2", providerKind: .jellyfin, kind: .movie)
        let snapshot = IdentityIndexSnapshot(byIdentity: [sharedID: [anchor, sparse]])
        let refs = snapshot.sourceRefs(for: probe("plex", "f1", title: "Fight Club", year: 1999, tmdb: "550"))
        XCTAssertEqual(Set(refs.map(\.id)), ["jf:f2", "plex:f1"], "A title-less legacy source must not be split")
    }

    func testTitlelessAnchorLeavesUnionUnguarded() {
        let sharedID = MediaIdentity.external(source: "tmdb", value: "934433")
        let s7 = indexedMovie("plex", "s7", title: "Scream 7", year: 2026)
        let s6 = indexedMovie("jf", "s6", title: "Scream 6", year: 2023, provider: .jellyfin)
        let snapshot = IdentityIndexSnapshot(byIdentity: [sharedID: [s7, s6]])
        var titleless = MediaItem(id: "s7", title: "", kind: .movie, productionYear: nil, providerIDs: ["Tmdb": "934433"])
        titleless.sourceAccountID = "plex"
        let refs = snapshot.sourceRefs(for: titleless)
        XCTAssertEqual(Set(refs.map(\.id)), ["jf:s6", "plex:s7"], "No anchor title ⇒ unguarded union")
    }

    // MARK: - Reconciler's raw-identity fan-out path

    func testSourcesForIdentitiesWithAnchorSplitsBadID() {
        let sharedID = MediaIdentity.external(source: "tmdb", value: "934433")
        let s7 = indexedMovie("plex", "s7", title: "Scream 7", year: 2026)
        let s6 = indexedMovie("jf", "s6", title: "Scream 6", year: 2023, provider: .jellyfin)
        let snapshot = IdentityIndexSnapshot(byIdentity: [sharedID: [s7, s6]])

        let guarded = snapshot.sources(
            forIdentities: [sharedID],
            kind: .movie,
            anchorTitle: MediaItemIdentity.normalizedTitle("Scream 7"),
            anchorYear: 2026
        )
        XCTAssertEqual(Set(guarded.map(\.id)), ["plex:s7"], "Watch fan-out must not target Scream 6")

        // Legacy queued writes have no title or year anchor, so requiring one would narrow
        // their targets.
        let unguarded = snapshot.sources(forIdentities: [sharedID], kind: .movie, anchorTitle: nil, anchorYear: nil)
        XCTAssertEqual(Set(unguarded.map(\.id)), ["jf:s6", "plex:s7"])
    }

    // MARK: - ingest populates the guard fields

    func testIngestStoresNormalizedTitleAndYear() async {
        let index = IdentityIndex()
        var s7 = MediaItem(id: "s7", title: "Scream 7", kind: .movie, productionYear: 2026, providerIDs: ["Tmdb": "934433"])
        s7.sourceAccountID = "plex"
        var s6 = MediaItem(id: "s6", title: "Scream 6", kind: .movie, productionYear: 2023, providerIDs: ["Tmdb": "934433"])
        s6.sourceAccountID = "jf"
        await index.ingest([s7], accountID: "plex")
        await index.ingest([s6], accountID: "jf")
        let snapshot = await index.snapshot()

        var probe7 = MediaItem(id: "s7", title: "Scream 7", kind: .movie, productionYear: 2026, providerIDs: ["Tmdb": "934433"])
        probe7.sourceAccountID = "plex"
        XCTAssertEqual(Set(snapshot.sourceRefs(for: probe7).map(\.id)), ["plex:s7"])
    }

    // MARK: - Series split-guard (One Piece anime vs live-action)

    private func indexedSeries(
        _ account: String,
        _ itemID: String,
        title: String,
        year: Int?,
        provider: ProviderKind = .plex
    ) -> IndexedSource {
        IndexedSource(
            accountID: account,
            itemID: itemID,
            providerKind: provider,
            kind: .series,
            normalizedTitle: MediaItemIdentity.normalizedTitle(title),
            year: year
        )
    }

    private func seriesProbe(_ account: String, _ itemID: String, title: String, year: Int?, tvdb: String) -> MediaItem {
        var item = MediaItem(id: itemID, title: title, kind: .series, productionYear: year, providerIDs: ["Tvdb": tvdb])
        item.sourceAccountID = account
        return item
    }

    func testSeriesSharingBadExternalIDWithLargeYearGapAreSplitAtIndex() {
        let sharedID = MediaIdentity.external(source: "tvdb", value: "81797")
        let anime = indexedSeries("plex", "op-anime", title: "One Piece", year: 1999, provider: .plex)
        let live = indexedSeries("jf", "op-live", title: "One Piece", year: 2023, provider: .jellyfin)
        let snapshot = IdentityIndexSnapshot(byIdentity: [sharedID: [anime, live]])

        let animeRefs = snapshot.sourceRefs(for: seriesProbe("plex", "op-anime", title: "One Piece", year: 1999, tvdb: "81797"))
        XCTAssertEqual(Set(animeRefs.map(\.id)), ["plex:op-anime"], "Live-action must not appear as a source of the anime")

        let liveRefs = snapshot.sourceRefs(for: seriesProbe("jf", "op-live", title: "One Piece", year: 2023, tvdb: "81797"))
        XCTAssertEqual(Set(liveRefs.map(\.id)), ["jf:op-live"], "Anime must not appear as a source of the live-action")
    }

    func testSameYearSeriesTwinStaysMergedAtIndex() {
        let sharedID = MediaIdentity.external(source: "tvdb", value: "81797")
        let a = indexedSeries("plex", "op-a", title: "One Piece", year: 1999)
        let b = indexedSeries("jf", "op-b", title: "ONE PIECE (Subtitled)", year: 1999, provider: .jellyfin)
        let snapshot = IdentityIndexSnapshot(byIdentity: [sharedID: [a, b]])
        let refs = snapshot.sourceRefs(for: seriesProbe("plex", "op-a", title: "One Piece", year: 1999, tvdb: "81797"))
        XCTAssertEqual(Set(refs.map(\.id)), ["jf:op-b", "plex:op-a"], "A same-year series twin must stay merged")
    }

    func testYearlessSeriesAnchorLeavesUnionUnguardedAtIndex() {
        let sharedID = MediaIdentity.external(source: "tvdb", value: "81797")
        let anime = indexedSeries("plex", "op-anime", title: "One Piece", year: 1999)
        let live = indexedSeries("jf", "op-live", title: "One Piece", year: 2023, provider: .jellyfin)
        let snapshot = IdentityIndexSnapshot(byIdentity: [sharedID: [anime, live]])
        let refs = snapshot.sourceRefs(for: seriesProbe("plex", "op-anime", title: "One Piece", year: nil, tvdb: "81797"))
        XCTAssertEqual(Set(refs.map(\.id)), ["jf:op-live", "plex:op-anime"], "No anchor year ⇒ unguarded union")
    }

    func testSeriesWatchFanoutSplitsBadIDViaAnchor() {
        let sharedID = MediaIdentity.external(source: "tvdb", value: "81797")
        let anime = indexedSeries("plex", "op-anime", title: "One Piece", year: 1999)
        let live = indexedSeries("jf", "op-live", title: "One Piece", year: 2023, provider: .jellyfin)
        let snapshot = IdentityIndexSnapshot(byIdentity: [sharedID: [anime, live]])

        let guarded = snapshot.sources(
            forIdentities: [sharedID],
            kind: .series,
            anchorTitle: MediaItemIdentity.normalizedTitle("One Piece"),
            anchorYear: 1999
        )
        XCTAssertEqual(Set(guarded.map(\.id)), ["plex:op-anime"], "Watch fan-out must not target the live-action")
    }
}

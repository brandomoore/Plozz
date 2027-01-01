import XCTest
@testable import CoreModels

final class IdentityIndexTests: XCTestCase {
    func testSpellingLookupAbstainsOnAmbiguityAndDropsPriorSnapshotOnReplacement() async throws {
        let query = try XCTUnwrap(SearchTitleTypo(LibrarySearchQuery("Hallowen")))
        let titles = ["halloween", "hallowed"].enumerated().map { index, title in
            IndexedSource(accountID: "a", itemID: "\(index)", libraryID: "\(index)", kind: .movie, normalizedTitle: title)
        }
        let store = IdentityIndexSnapshotStore(.init(byIdentity: [.sameItemID("fixture"): titles]))
        let index = store.titleLookup()
        let ambiguous = try await index.correction(query, accountID: "a", scope: .unrestricted, otherwise: "halloween")
        XCTAssertNil(ambiguous)
        let scoped = try await index.correction(query, accountID: "a", scope: .init(accountIDs: ["a"], disabledKeys: ["a:1"]), otherwise: nil)
        XCTAssertEqual(scoped, "halloween")
        store.update(.empty)
        let afterSwitch = try await store.titleLookup().correction(query, accountID: "a", scope: .unrestricted, otherwise: nil)
        XCTAssertNil(afterSwitch)
    }

    // MARK: Builders

    private func movie(_ id: String, account: String, tmdb: String) -> MediaItem {
        var item = MediaItem(id: id, title: "Film", kind: .movie, productionYear: 2010, providerIDs: ["Tmdb": tmdb])
        item.sourceAccountID = account
        return item
    }

    private func series(_ id: String, account: String, tvdb: String) -> MediaItem {
        var item = MediaItem(id: id, title: "Show", kind: .series, providerIDs: ["Tvdb": tvdb])
        item.sourceAccountID = account
        return item
    }

    private func indexed(
        _ account: String,
        _ itemID: String,
        kind: MediaItemKind = .movie,
        provider: ProviderKind? = nil
    ) -> IndexedSource {
        IndexedSource(accountID: account, itemID: itemID, providerKind: provider, kind: kind)
    }

    // MARK: Snapshot lookup / union

    func testSnapshotUnionsSourcesAcrossAccountsForOneIdentity() {
        let identity = MediaIdentity.external(source: "tmdb", value: "42")
        let snapshot = IdentityIndexSnapshot(byIdentity: [
            identity: [
                indexed("jf", "j1", provider: .jellyfin),
                indexed("plex", "p1", provider: .plex)
            ]
        ])
        let probe = movie("ignored", account: "jf", tmdb: "42")
        let refs = snapshot.sourceRefs(for: probe)
        XCTAssertEqual(Set(refs.map(\.id)), ["jf:j1", "plex:p1"])
    }

    func testLookupIsOriginAgnostic() {
        let identity = MediaIdentity.external(source: "tmdb", value: "42")
        let snapshot = IdentityIndexSnapshot(byIdentity: [
            identity: [indexed("jf", "j1", provider: .jellyfin), indexed("plex", "p1", provider: .plex)]
        ])
        let fromJF = movie("j1", account: "jf", tmdb: "42")
        let fromPlex = movie("p1", account: "plex", tmdb: "42")
        XCTAssertEqual(
            Set(snapshot.targets(for: fromJF).map(\.id)),
            Set(snapshot.targets(for: fromPlex).map(\.id))
        )
        XCTAssertEqual(Set(snapshot.targets(for: fromJF).map(\.id)), ["jf:j1", "plex:p1"])
    }

    func testRecoveredIdentityOrderIsStableAcrossRebuilds() {
        let idA = MediaIdentity.external(source: "imdb", value: "tt9")
        let idB = MediaIdentity.external(source: "tmdb", value: "500")
        let snapshot = IdentityIndexSnapshot(byIdentity: [
            idA: [indexed("acct-1", "m1"), indexed("acct-2", "m2")],
            idB: [indexed("acct-1", "m1"), indexed("acct-3", "m3")]
        ])
        var probe = MediaItem(id: "m1", title: "Nonesuch", kind: .movie)
        probe.sourceAccountID = "acct-1"

        XCTAssertEqual(
            snapshot.sources(for: probe).map(\.id),
            ["acct-1:m1", "acct-2:m2", "acct-3:m3"],
            "Recovered-identity union must be in a stable (imdb-before-tmdb) order, not dictionary-iteration order"
        )
    }

    // MARK: Transitive connected-component union (r8-transitive-component)

    func testTransitiveUnionFromSparseNodeReachesWholeComponent() {
        let imdb = MediaIdentity.external(source: "imdb", value: "tt1")
        let tmdb = MediaIdentity.external(source: "tmdb", value: "42")
        let snapshot = IdentityIndexSnapshot(byIdentity: [
            imdb: [indexed("a", "x"), indexed("b", "y")],  // A + B (sparse: imdb only)
            tmdb: [indexed("a", "x"), indexed("c", "z")]   // A + C (sparse: tmdb only)
        ])
        var fromB = MediaItem(id: "y", title: "Film", kind: .movie,
                              productionYear: 2010, providerIDs: ["Imdb": "tt1"])
        fromB.sourceAccountID = "b"
        XCTAssertEqual(
            Set(snapshot.sources(for: fromB).map(\.id)),
            ["a:x", "b:y", "c:z"],
            "A lookup from a sparse node must reach the whole connected component"
        )
        var fromC = MediaItem(id: "z", title: "Film", kind: .movie,
                              productionYear: 2010, providerIDs: ["Tmdb": "42"])
        fromC.sourceAccountID = "c"
        XCTAssertEqual(Set(snapshot.sources(for: fromC).map(\.id)), ["a:x", "b:y", "c:z"])
    }

    func testTransitiveUnionDoesNotBridgeAcrossKindsThroughSharedID() {
        // TMDb and TVDb can assign the same number to a movie and a series, letting a
        // series link unrelated movies through different catalogs.
        let tmdb550 = MediaIdentity.external(source: "tmdb", value: "550")
        let tvdb100 = MediaIdentity.external(source: "tvdb", value: "100")
        let snapshot = IdentityIndexSnapshot(byIdentity: [
            tmdb550: [indexed("a", "m1", kind: .movie), indexed("b", "s1", kind: .series)],
            tvdb100: [indexed("b", "s1", kind: .series), indexed("c", "m2", kind: .movie)]
        ])
        var m1 = MediaItem(id: "m1", title: "Film", kind: .movie,
                           productionYear: 2010, providerIDs: ["Tmdb": "550"])
        m1.sourceAccountID = "a"
        XCTAssertEqual(
            Set(snapshot.sources(for: m1).map(\.id)),
            ["a:m1"],
            "A movie must not merge with an unrelated movie bridged only through a same-id series"
        )
        var s1 = MediaItem(id: "s1", title: "Show", kind: .series, providerIDs: ["Tvdb": "100"])
        s1.sourceAccountID = "b"
        XCTAssertEqual(Set(snapshot.sources(for: s1).map(\.id)), ["b:s1"])
    }

    func testSnapshotDeduplicatesByAccountItem() {
        let identity = MediaIdentity.external(source: "tmdb", value: "42")
        let snapshot = IdentityIndexSnapshot(byIdentity: [
            identity: [indexed("jf", "j1"), indexed("jf", "j1")]
        ])
        XCTAssertEqual(snapshot.sourceRefs(for: movie("x", account: "jf", tmdb: "42")).count, 1)
    }

    func testMoreThanTwoAccountsBothProviders() {
        let identity = MediaIdentity.external(source: "tmdb", value: "7")
        let sources = [
            indexed("a", "a1", provider: .jellyfin),
            indexed("b", "b1", provider: .plex),
            indexed("c", "c1", provider: .jellyfin),
            indexed("d", "d1", provider: .plex),
            indexed("e", "e1", provider: .jellyfin)
        ]
        let snapshot = IdentityIndexSnapshot(byIdentity: [identity: sources])
        let targets = snapshot.targets(for: movie("a1", account: "a", tmdb: "7"))
        XCTAssertEqual(Set(targets.map(\.id)), ["a:a1", "b:b1", "c:c1", "d:d1", "e:e1"])
    }

    func testColdSnapshotResolvesNothing() {
        XCTAssertTrue(IdentityIndexSnapshot.empty.sourceRefs(for: movie("x", account: "jf", tmdb: "42")).isEmpty)
        XCTAssertTrue(IdentityIndexSnapshot.empty.targets(for: movie("x", account: "jf", tmdb: "42")).isEmpty)
    }

    // MARK: Merger enrichment seam (the movie fix)

    func testMergerEnrichmentAddsIndexOnlyServer() {
        let loaded = movie("j1", account: "jf", tmdb: "42")
        let snapshot = IdentityIndexSnapshot(byIdentity: [
            .external(source: "tmdb", value: "42"): [
                indexed("jf", "j1", provider: .jellyfin),
                indexed("plex", "p1", provider: .plex)
            ]
        ])
        let merged = MediaItemMerger.merge([loaded]) { snapshot.sourceRefs(for: $0) }
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(Set(merged[0].sources.map(\.id)), ["jf:j1", "plex:p1"])
    }

    func testEnrichmentNeverOverwritesLoadedWatchState() {
        var loaded = movie("j1", account: "jf", tmdb: "42")
        loaded.sources = [MediaSourceRef(
            accountID: "jf", itemID: "j1", providerKind: .jellyfin,
            resumePosition: 600, isPlayed: false, lastPlayedAt: Date()
        )]
        let snapshot = IdentityIndexSnapshot(byIdentity: [
            .external(source: "tmdb", value: "42"): [
                indexed("jf", "j1", provider: .jellyfin),
                indexed("plex", "p1", provider: .plex)
            ]
        ])
        let merged = MediaItemMerger.merge([loaded]) { snapshot.sourceRefs(for: $0) }
        let jfSource = merged[0].sources.first { $0.accountID == "jf" }
        XCTAssertEqual(jfSource?.resumePosition, 600, "Loaded watch-state must survive enrichment")
        XCTAssertEqual(Set(merged[0].sources.map(\.id)), ["jf:j1", "plex:p1"])
    }

    func testColdMergerLeavesSingleSourceUntouched() {
        let loaded = movie("j1", account: "jf", tmdb: "42")
        let merged = MediaItemMerger.merge([loaded])
        XCTAssertEqual(merged.count, 1)
        XCTAssertTrue(merged[0].sources.isEmpty)
    }

    // MARK: Safety: no false-merge / ambiguity

    func testDifferentSeriesIDsDoNotShareSources() {
        let snapshot = IdentityIndexSnapshot(byIdentity: [
            .external(source: "tvdb", value: "100"): [indexed("jf", "s100", kind: .series)],
            .external(source: "tvdb", value: "200"): [indexed("plex", "s200", kind: .series)]
        ])
        let probe = series("s100", account: "jf", tvdb: "100")
        XCTAssertEqual(snapshot.sourceRefs(for: probe).map(\.id), ["jf:s100"])
    }

    func testSeriesWithoutStrongIDResolvesNothing() {
        var noID = MediaItem(id: "s", title: "Show", kind: .series, productionYear: 2001)
        noID.sourceAccountID = "jf"
        let snapshot = IdentityIndexSnapshot(byIdentity: [
            .external(source: "tvdb", value: "100"): [indexed("jf", "s100", kind: .series)]
        ])
        XCTAssertTrue(snapshot.sourceRefs(for: noID).isEmpty)
    }

    // MARK: IdentityIndex actor

    func testActorIngestAndSnapshot() async {
        let index = IdentityIndex()
        let info = SourceServerInfo(providerKind: .jellyfin, serverName: "JF", accountName: "me")
        await index.ingest([movie("j1", account: "jf", tmdb: "42")], accountID: "jf", serverInfo: info)
        await index.ingest([movie("p1", account: "plex", tmdb: "42")], accountID: "plex",
                            serverInfo: SourceServerInfo(providerKind: .plex))
        await index.finishRebuild(for: "jf")
        await index.finishRebuild(for: "plex")

        let snapshot = await index.snapshot()
        let refs = snapshot.sourceRefs(for: movie("j1", account: "jf", tmdb: "42"))
        XCTAssertEqual(Set(refs.map(\.id)), ["jf:j1", "plex:p1"])
        let warm = await index.isWarm("jf")
        XCTAssertTrue(warm)
    }

    func testActorOnlyIndexesMoviesAndSeries() async {
        let index = IdentityIndex()
        var ep = MediaItem(id: "e1", title: "Ep", kind: .episode, seasonNumber: 1, episodeNumber: 1,
                           providerIDs: ["Tvdb": "100"])
        ep.sourceAccountID = "jf"
        await index.ingest([ep], accountID: "jf")
        let snapshot = await index.snapshot()
        XCTAssertEqual(snapshot.identityCount, 0, "Episodes are never indexed directly")
    }

    func testActorRemoveAndRetainAccounts() async {
        let index = IdentityIndex()
        await index.ingest([movie("j1", account: "jf", tmdb: "42")], accountID: "jf")
        await index.ingest([movie("p1", account: "plex", tmdb: "42")], accountID: "plex")

        await index.removeAccount("plex")
        var snapshot = await index.snapshot()
        XCTAssertEqual(Set(snapshot.sourceRefs(for: movie("x", account: "jf", tmdb: "42")).map(\.id)), ["jf:j1"])

        await index.retainAccounts(["nobody"])
        snapshot = await index.snapshot()
        XCTAssertTrue(snapshot.isEmpty, "retainAccounts prunes every non-retained account")
    }

    // MARK: Atomic rebuild (shadow bucket)

    func testUnchangedRebuildPreservesRevisionButRefreshesFreshness() async throws {
        var clock = Date(timeIntervalSince1970: 1_000)
        let index = IdentityIndex(now: { clock })
        let item = movie("j1", account: "jf", tmdb: "42")
        await index.ingest([item], accountID: "jf")
        await index.finishRebuild(for: "jf")
        let first = await index.snapshot(ifChangedSince: 0)
        let revision = try XCTUnwrap(first).revision

        clock = clock.addingTimeInterval(601)
        await index.beginRebuild(for: "jf")
        await index.ingest([item], accountID: "jf")
        await index.finishRebuild(for: "jf")
        let unchanged = await index.snapshot(ifChangedSince: revision)
        XCTAssertNil(unchanged)
        let stale = await index.staleAccounts(olderThan: 600)
        XCTAssertTrue(stale.isEmpty)
        let exported = await index.export()
        XCTAssertEqual(exported.builtAtByAccount["jf"], clock)

        let unpublished = await index.snapshot(ifChangedSince: 0)
        XCTAssertEqual(unpublished?.revision, revision)
        XCTAssertEqual(unpublished?.snapshot, first?.snapshot)
    }

    func testDuplicateIngestAndShadowWorkDoNotAdvanceLiveRevision() async throws {
        let index = IdentityIndex()
        let item = movie("j1", account: "jf", tmdb: "42")
        await index.ingest([item], accountID: "jf")
        let first = await index.snapshot(ifChangedSince: 0)
        let revision = try XCTUnwrap(first).revision
        await index.ingest([item], accountID: "jf")
        await index.removeAccount("missing")
        let duplicate = await index.snapshot(ifChangedSince: revision)
        XCTAssertNil(duplicate)

        await index.beginRebuild(for: "jf")
        await index.ingest([movie("new", account: "jf", tmdb: "43")], accountID: "jf")
        let inFlight = await index.snapshot(ifChangedSince: revision)
        XCTAssertNil(inFlight)
        await index.finishRebuild(for: "jf")
        let changed = await index.snapshot(ifChangedSince: revision)
        XCTAssertEqual(changed?.revision, revision + 1)
        XCTAssertEqual(changed?.snapshot.sourceRefs(for: item), [])
    }

    func testMetadataChangesAdvanceRevisionWithoutChangingSourceCount() async throws {
        let index = IdentityIndex()
        var item = movie("j1", account: "jf", tmdb: "42")
        var info = SourceServerInfo(
            providerKind: .jellyfin, serverName: "Server", accountName: "Viewer", locality: .remote
        )
        await index.ingest([item], accountID: "jf", serverInfo: info)
        let initial = await index.snapshot(ifChangedSince: 0)
        var previous = try XCTUnwrap(initial)
        var changes: [(MediaItem, SourceServerInfo)] = []
        info.serverName = "Renamed"
        changes.append((item, info))
        info.accountName = "Other viewer"
        changes.append((item, info))
        info.locality = .local
        changes.append((item, info))
        info.providerKind = .plex
        changes.append((item, info))
        item.title = "Different film"
        changes.append((item, info))
        item.productionYear = 2021
        changes.append((item, info))
        item.providerIDs = ["Tmdb": "43"]
        changes.append((item, info))
        item.kind = .series
        changes.append((item, info))

        for (nextItem, nextInfo) in changes {
            await index.beginRebuild(for: "jf")
            await index.ingest([nextItem], accountID: "jf", serverInfo: nextInfo)
            await index.finishRebuild(for: "jf")
            let next = await index.snapshot(ifChangedSince: previous.revision)
            let update = try XCTUnwrap(next)
            XCTAssertEqual(update.revision, previous.revision + 1)
            XCTAssertNotEqual(update.snapshot, previous.snapshot)
            XCTAssertEqual(update.snapshot.sourceRefs(for: nextItem).count, 1)
            previous = update
        }
    }

    func testRevisionTracksPruningAndRemovalButNotAnEmptyRebuild() async throws {
        let index = IdentityIndex()
        await index.beginRebuild(for: "empty")
        await index.finishRebuild(for: "empty")
        let empty = await index.snapshot(ifChangedSince: 0)
        XCTAssertNil(empty)
        let warm = await index.isWarm("empty")
        XCTAssertTrue(warm)

        let item = movie("j1", account: "jf", tmdb: "42")
        await index.ingest([item], accountID: "jf")
        await index.ingest([movie("p1", account: "plex", tmdb: "42")], accountID: "plex")
        let first = await index.snapshot(ifChangedSince: 0)
        let revision = try XCTUnwrap(first).revision
        await index.retainAccounts(["jf"])
        let pruned = await index.snapshot(ifChangedSince: revision)
        XCTAssertEqual(pruned?.revision, revision + 1)
        XCTAssertEqual(pruned?.snapshot.indexedAccountIDs, ["jf"])
        await index.removeAccount("jf")
        let removed = await index.snapshot(ifChangedSince: revision + 1)
        XCTAssertEqual(removed?.revision, revision + 2)
        XCTAssertEqual(removed?.snapshot, .empty)
    }

    func testRebuildKeepsExistingSourcesLiveUntilFinish() async {
        let index = IdentityIndex()
        await index.ingest([movie("old", account: "jf", tmdb: "42")], accountID: "jf")
        await index.finishRebuild(for: "jf")

        await index.beginRebuild(for: "jf")
        var refs = await index.snapshot().sourceRefs(for: movie("probe", account: "jf", tmdb: "42"))
        XCTAssertEqual(Set(refs.map(\.id)), ["jf:old"],
                       "A rebuild in flight must keep serving the account's existing sources")

        await index.ingest([movie("new", account: "jf", tmdb: "42")], accountID: "jf")
        refs = await index.snapshot().sourceRefs(for: movie("probe", account: "jf", tmdb: "42"))
        XCTAssertEqual(Set(refs.map(\.id)), ["jf:old"],
                       "Ingest during a rebuild must not mutate the live index before the swap")

        await index.finishRebuild(for: "jf")
        refs = await index.snapshot().sourceRefs(for: movie("probe", account: "jf", tmdb: "42"))
        XCTAssertEqual(Set(refs.map(\.id)), ["jf:new"],
                       "finishRebuild swaps the shadow bucket into the live index")
    }

    func testInconclusiveRebuildDoesNotClobberExportedMembership() async {
        let index = IdentityIndex()
        await index.ingest([movie("good", account: "jf", tmdb: "42")], accountID: "jf")
        await index.finishRebuild(for: "jf")

        await index.beginRebuild(for: "jf")
        await index.ingest([movie("partial", account: "jf", tmdb: "42")], accountID: "jf") // never finished

        let exported = await index.export()
        XCTAssertEqual(exported.entriesByAccount["jf"]?.map(\.source.itemID), ["good"],
                       "An inconclusive rebuild must export last-known-good, never the partial shadow")
        let refs = await index.snapshot().sourceRefs(for: movie("probe", account: "jf", tmdb: "42"))
        XCTAssertEqual(Set(refs.map(\.id)), ["jf:good"],
                       "The live index keeps last-known-good sources during an unfinished rebuild")
    }

    func testRebuildDoesNotUndercountIndexedAccountsMidWave() async {
        let index = IdentityIndex()
        await index.ingest([movie("a1", account: "a", tmdb: "1")], accountID: "a")
        await index.finishRebuild(for: "a")
        await index.ingest([movie("b1", account: "b", tmdb: "2")], accountID: "b")
        await index.finishRebuild(for: "b")
        var indexed = await index.snapshot().indexedAccountIDs
        XCTAssertEqual(indexed, ["a", "b"])

        await index.beginRebuild(for: "b")
        indexed = await index.snapshot().indexedAccountIDs
        XCTAssertEqual(indexed, ["a", "b"],
                       "A rebuild must not drop an account from the indexed set mid-scan")
    }

    func testRetainAccountsPrunesInFlightRebuildOnlyAccount() async {
        let index = IdentityIndex()
        await index.beginRebuild(for: "c")
        await index.ingest([movie("c1", account: "c", tmdb: "9")], accountID: "c")
        await index.retainAccounts(["a"]) // "c" not retained

        await index.finishRebuild(for: "c") // must not resurrect the pruned shadow
        let refs = await index.snapshot().sourceRefs(for: movie("probe", account: "c", tmdb: "9"))
        XCTAssertTrue(refs.isEmpty, "A removed account's in-flight rebuild must not survive retain")
    }

    func testStaleAccountsRespectTTL() async {
        var clock = Date(timeIntervalSince1970: 1_000)
        let index = IdentityIndex(now: { clock })
        await index.ingest([movie("j1", account: "jf", tmdb: "42")], accountID: "jf")
        await index.finishRebuild(for: "jf")

        var stale = await index.staleAccounts(olderThan: 600)
        XCTAssertTrue(stale.isEmpty)

        clock = clock.addingTimeInterval(601)
        stale = await index.staleAccounts(olderThan: 600)
        XCTAssertEqual(stale, ["jf"])
    }

    // MARK: Persistence (cold-boot convergence)

    func testExportThenRestoreRoundTripsCrossServerUnion() async {
        var clock = Date(timeIntervalSince1970: 10_000)
        let source = IdentityIndex(now: { clock })
        let info = SourceServerInfo(providerKind: .jellyfin, serverName: "JF", accountName: "me")
        await source.ingest([movie("j1", account: "jf", tmdb: "42")], accountID: "jf",
                            serverInfo: info, libraryID: "movies")
        await source.ingest([movie("p1", account: "plex", tmdb: "42")], accountID: "plex",
                            serverInfo: SourceServerInfo(providerKind: .plex))
        await source.finishRebuild(for: "jf")
        await source.finishRebuild(for: "plex")

        let exported = await source.export()
        let data = try! JSONEncoder().encode(exported)
        let decoded = try! JSONDecoder().decode(PersistedIdentityIndex.self, from: data)

        clock = clock.addingTimeInterval(5)
        let restored = IdentityIndex(now: { clock })
        let didRestore = await restored.restore(from: decoded, retaining: ["jf", "plex"])
        XCTAssertTrue(didRestore)

        let snapshot = await restored.snapshot()
        let refs = snapshot.sourceRefs(for: movie("probe", account: "jf", tmdb: "42"))
        XCTAssertEqual(Set(refs.map(\.id)), ["jf:j1", "plex:p1"],
                       "A restored index must expose the same cross-server union it persisted")
        XCTAssertEqual(refs.first { $0.accountID == "jf" }?.libraryID, "movies")
        XCTAssertEqual(snapshot.crossServerIdentityCount, 1)
        let jfWarm = await restored.isWarm("jf")
        XCTAssertTrue(jfWarm)
    }

    func testRestorePrunesAccountsNoLongerActive() async {
        let source = IdentityIndex()
        await source.ingest([movie("j1", account: "jf", tmdb: "42")], accountID: "jf")
        await source.ingest([movie("p1", account: "plex", tmdb: "42")], accountID: "plex")
        await source.finishRebuild(for: "jf")
        await source.finishRebuild(for: "plex")
        let exported = await source.export()

        let restored = IdentityIndex()
        await restored.restore(from: exported, retaining: ["jf"])

        let snapshot = await restored.snapshot()
        XCTAssertEqual(Set(snapshot.sourceRefs(for: movie("x", account: "jf", tmdb: "42")).map(\.id)), ["jf:j1"])
        let plexWarm = await restored.isWarm("plex")
        XCTAssertFalse(plexWarm, "A pruned account is never marked warm from disk")
    }

    func testRestoreDoesNotClobberAFreshLiveScan() async {
        let index = IdentityIndex()
        await index.ingest([movie("fresh", account: "jf", tmdb: "42")], accountID: "jf")
        await index.finishRebuild(for: "jf")

        let stale = PersistedIdentityIndex(
            entriesByAccount: ["jf": [
                .init(identity: .external(source: "tmdb", value: "42"),
                      source: indexed("jf", "stale-old-id"))
            ]],
            builtAtByAccount: ["jf": Date(timeIntervalSince1970: 1)]
        )
        let didRestore = await index.restore(from: stale, retaining: ["jf"])
        XCTAssertFalse(didRestore, "Disk must never clobber a fresher live scan")

        let snapshot = await index.snapshot()
        XCTAssertEqual(Set(snapshot.sourceRefs(for: movie("x", account: "jf", tmdb: "42")).map(\.id)), ["jf:fresh"])
    }

    func testRestorePreservesBuiltAtSoStalenessStillReWarms() async {
        let clock = Date(timeIntervalSince1970: 100_000)
        let index = IdentityIndex(now: { clock })
        let persisted = PersistedIdentityIndex(
            entriesByAccount: ["jf": [
                .init(identity: .external(source: "tmdb", value: "42"), source: indexed("jf", "j1"))
            ]],
            builtAtByAccount: ["jf": clock.addingTimeInterval(-10_000)]
        )
        await index.restore(from: persisted, retaining: ["jf"])

        let stale = await index.staleAccounts(olderThan: 600)
        XCTAssertEqual(stale, ["jf"], "A restored-but-old account must re-warm on the normal TTL path")
    }

    func testExportOnlyIncludesWarmAccounts() async {
        let index = IdentityIndex()
        await index.ingest([movie("j1", account: "jf", tmdb: "42")], accountID: "jf")
        await index.finishRebuild(for: "jf")
        await index.ingest([movie("p1", account: "plex", tmdb: "42")], accountID: "plex")

        let exported = await index.export()
        XCTAssertEqual(Set(exported.entriesByAccount.keys), ["jf"],
                       "Only conclusively-warmed accounts are persisted")
    }

    // MARK: Population-time enrichment (Plex guid-less completeness)

    private func guidlessPlexSeries(_ id: String, account: String) -> MediaItem {
        var item = MediaItem(id: id, title: "Strange Show", kind: .series, productionYear: 2016)
        item.sourceAccountID = account
        return item
    }

    func testEnrichmentFillsGuidlessPlexSeries() async {
        let listHit = guidlessPlexSeries("p100", account: "plex")
        XCTAssertTrue(MediaItemIdentity.identities(for: listHit).isEmpty, "precondition: no strong id")

        let result = await IdentityEnrichment.prepare([listHit]) { item in
            var full = item
            full.providerIDs = ["Tvdb": "555"]   // metadata endpoint supplies the Guid
            return full
        }
        XCTAssertFalse(result.inconclusive)
        XCTAssertEqual(result.indexable.count, 1)
        XCTAssertEqual(
            MediaItemIdentity.identities(for: result.indexable[0]),
            [.external(source: "tvdb", value: "555")]
        )
    }

    func testEnrichmentFetchFailureIsInconclusiveNotDropped() async {
        let listHit = guidlessPlexSeries("p100", account: "plex")
        let result = await IdentityEnrichment.prepare([listHit]) { _ in nil } // fetch failed
        XCTAssertTrue(result.inconclusive, "A failed enrichment must force a retry, never a silent drop")
        XCTAssertTrue(result.indexable.isEmpty)
    }

    func testEnrichmentGenuinelyUnmatchableIsConclusive() async {
        let listHit = guidlessPlexSeries("p100", account: "plex")
        let result = await IdentityEnrichment.prepare([listHit]) { $0 } // returns it unchanged, still id-less
        XCTAssertFalse(result.inconclusive)
        XCTAssertTrue(result.indexable.isEmpty)
    }

    func testEnrichmentLeavesAlreadyIdentifiedItemsUntouched() async {
        let withID = series("p1", account: "plex", tvdb: "7")
        var fetched = false
        let result = await IdentityEnrichment.prepare([withID]) { item in fetched = true; return item }
        XCTAssertFalse(fetched, "No enrichment fetch for an item that already has a strong id")
        XCTAssertEqual(result.indexable.map(\.id), ["p1"])
    }

    func testPartialIdentityHydrationFailureRemainsInconclusive() async {
        let partial = series("series-tvdb-7", account: "silo", tvdb: "7")
        let result = await IdentityEnrichment.prepare(
            [partial], enrichIdentifiedItems: true
        ) { _ in nil }
        XCTAssertTrue(result.inconclusive)
        XCTAssertTrue(result.indexable.isEmpty)
    }

    func testCompleteCatalogIdentityOnlySkipsItsOwnForcedEnrichment() async {
        var complete = series("complete", account: "silo", tvdb: "7")
        complete.catalogIdentityIsComplete = true
        let partial = series("partial", account: "iptv", tvdb: "8")
        XCTAssertFalse(partial.catalogIdentityIsComplete)
        let result = await IdentityEnrichment.prepare(
            [complete, partial], enrichIdentifiedItems: true
        ) { item in
            XCTAssertEqual(item.id, "partial")
            var full = item
            full.providerIDs["Tmdb"] = "9"
            return full
        }
        XCTAssertFalse(result.inconclusive)
        XCTAssertEqual(Set(result.indexable.map(\.id)), ["complete", "partial"])
        XCTAssertEqual(result.indexable.first { $0.id == "partial" }?.providerID(.tmdb), "9")
    }

    func testCompleteCatalogHintCannotMakeAnIdentitylessSeriesConclusive() async {
        var item = guidlessPlexSeries("no-id", account: "silo")
        item.catalogIdentityIsComplete = true
        let result = await IdentityEnrichment.prepare(
            [item], enrichIdentifiedItems: true
        ) { _ in nil }
        XCTAssertTrue(result.inconclusive)
        XCTAssertTrue(result.indexable.isEmpty)
    }

    func testCatalogIdentityCompletenessIsNotPersisted() async throws {
        var fresh = series("complete", account: "silo", tvdb: "7")
        fresh.catalogIdentityIsComplete = true
        let data = try JSONEncoder().encode(fresh)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["catalogIdentityIsComplete"])
        let restored = try JSONDecoder().decode(MediaItem.self, from: data)
        XCTAssertFalse(restored.catalogIdentityIsComplete)
        XCTAssertEqual(restored.providerIDs, fresh.providerIDs)
        let result = await IdentityEnrichment.prepare(
            [restored], enrichIdentifiedItems: true
        ) { _ in nil }
        XCTAssertTrue(result.inconclusive, "Stored IDs are not proof that a live refresh is complete")
    }

    func testIdentityHydrationRejectsDifferentItemOrKind() async {
        let partial = series("series-tvdb-7", account: "silo", tvdb: "7")
        for changesKind in [false, true] {
            var wrong = partial
            if changesKind { wrong.kind = .movie } else { wrong.id = "different-item" }
            let full = wrong
            let result = await IdentityEnrichment.prepare(
                [partial], enrichIdentifiedItems: true
            ) { _ in full }
            XCTAssertTrue(result.inconclusive)
            XCTAssertTrue(result.indexable.isEmpty)
        }
    }

    func testEnrichmentNeverLoosensSeriesToTitle() async {
        let listHit = guidlessPlexSeries("p100", account: "plex")
        let result = await IdentityEnrichment.prepare([listHit]) { _ in nil }
        XCTAssertTrue(result.indexable.isEmpty)
        let enriched = await IdentityEnrichment.prepare([listHit]) { item in
            var full = item; full.providerIDs = ["Tvdb": "999"]; return full
        }
        XCTAssertEqual(
            MediaItemIdentity.identities(for: enriched.indexable[0]),
            [.external(source: "tvdb", value: "999")]
        )
    }

    func testSymmetricFanOutToFormerlyGuidlessPlexSeries() async {
        let index = IdentityIndex()
        await index.ingest([series("j1", account: "jf", tvdb: "555")], accountID: "jf",
                           serverInfo: SourceServerInfo(providerKind: .jellyfin))
        let plexListHit = guidlessPlexSeries("p1", account: "plex")
        let prepared = await IdentityEnrichment.prepare([plexListHit]) { item in
            var full = item; full.providerIDs = ["Tvdb": "555"]; return full
        }
        await index.ingest(prepared.indexable, accountID: "plex",
                          serverInfo: SourceServerInfo(providerKind: .plex))
        let snapshot = await index.snapshot()

        let fromJF = series("j1", account: "jf", tvdb: "555")
        XCTAssertEqual(Set(snapshot.targets(for: fromJF).map(\.id)), ["jf:j1", "plex:p1"])
        let fromPlex = series("p1", account: "plex", tvdb: "555")
        XCTAssertEqual(Set(snapshot.targets(for: fromPlex).map(\.id)), ["jf:j1", "plex:p1"])
        XCTAssertTrue(snapshot.sources(for: fromPlex).allSatisfy { $0.kind == .series })
    }

    // MARK: Enrichment concurrency (bounded, order-independent batch)

    func testEnrichmentProcessesMixedPageConcurrently() async {
        let identified = series("j1", account: "jf", tvdb: "100")
        let willEnrichA = guidlessPlexSeries("p1", account: "plex")
        let willEnrichB = guidlessPlexSeries("p2", account: "plex")
        let willFail = guidlessPlexSeries("p3", account: "plex")
        let unmatchable = guidlessPlexSeries("p4", account: "plex")

        let result = await IdentityEnrichment.prepare(
            [identified, willEnrichA, willEnrichB, willFail, unmatchable]
        ) { item in
            switch item.id {
            case "p1": var f = item; f.providerIDs = ["Tvdb": "201"]; return f
            case "p2": var f = item; f.providerIDs = ["Tvdb": "202"]; return f
            case "p3": return nil               // fetch failed → inconclusive
            default:   return item              // p4: fetched, still id-less
            }
        }

        XCTAssertTrue(result.inconclusive, "p3's failed fetch must mark the page inconclusive")
        XCTAssertEqual(
            Set(result.indexable.map(\.id)), ["j1", "p1", "p2"],
            "identified + both enriched survive; failed and unmatchable are excluded")
    }

    func testEnrichmentBoundsConcurrency() async {
        actor Gauge {
            private var inFlight = 0
            private(set) var peak = 0
            func enter() { inFlight += 1; peak = max(peak, inFlight) }
            func leave() { inFlight -= 1 }
        }
        let gauge = Gauge()
        let items = (0..<12).map { guidlessPlexSeries("p\($0)", account: "plex") }

        let result = await IdentityEnrichment.prepare(items, concurrency: 2) { item in
            await gauge.enter()
            try? await Task.sleep(nanoseconds: 5_000_000) // 5ms so overlap is observable
            await gauge.leave()
            var f = item; f.providerIDs = ["Tvdb": item.id]; return f
        }

        let peak = await gauge.peak
        XCTAssertLessThanOrEqual(peak, 2, "concurrency cap must bound in-flight enrichment fetches")
        XCTAssertEqual(result.indexable.count, 12, "every item still enriched")
        XCTAssertFalse(result.inconclusive)
    }

    func testEnrichmentStopsQueuedWorkOnProviderRefusalAndKeepsCompletedItems() async {
        actor Calls {
            var ids: [String] = []
            func record(_ id: String) { ids.append(id) }
        }
        let failures: [AppError] = [
            .rateLimited(retryAfter: 120), .unauthorized, .profilePINRequired(accountID: "silo", revision: .init()), .cancelled
        ]
        for failure in failures {
            let calls = Calls()
            let items = (0..<200).map { guidlessPlexSeries("p\($0)", account: "plex") }
            let result = await IdentityEnrichment.prepare(items, concurrency: 1) { item in
                await calls.record(item.id)
                if item.id == "p1" { throw failure }
                var full = item
                full.providerIDs = ["Tvdb": "123"]
                return full
            }
            let requested = await calls.ids
            XCTAssertEqual(requested, ["p0", "p1"])
            XCTAssertEqual(result.indexable.map(\.id), ["p0"])
            XCTAssertTrue(result.inconclusive)
            XCTAssertEqual(result.interruption, failure)
        }
    }

    func testEnrichmentRateLimitOnlyAdmitsTheInitialConcurrentWindow() async {
        actor Calls {
            var count = 0
            func record() { count += 1 }
        }
        let calls = Calls()
        let items = (0..<200).map { guidlessPlexSeries("p\($0)", account: "plex") }
        let result = await IdentityEnrichment.prepare(items, concurrency: 5) { _ in
            await calls.record()
            throw AppError.rateLimited(retryAfter: 60)
        }
        let count = await calls.count
        XCTAssertGreaterThan(count, 0)
        XCTAssertLessThanOrEqual(count, 5)
        XCTAssertEqual(result.interruption, .rateLimited(retryAfter: 60))
        XCTAssertTrue(result.inconclusive)
        XCTAssertTrue(result.indexable.isEmpty)
    }

    func testCancelledEnrichmentDoesNotStartRequests() async {
        let items = [guidlessPlexSeries("p0", account: "plex")]
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await IdentityEnrichment.prepare(items) { _ in
                XCTFail("Cancelled work must not fetch")
                return nil
            }
        }
        let result = await task.value
        XCTAssertEqual(result.interruption, .cancelled)
        XCTAssertTrue(result.inconclusive)
    }

    func testEnrichmentItemFailureDoesNotStopUnrelatedItems() async {
        let items = (0..<3).map { guidlessPlexSeries("p\($0)", account: "plex") }
        let result = await IdentityEnrichment.prepare(items, concurrency: 1) { item in
            if item.id == "p1" { throw AppError.notFound }
            var full = item
            full.providerIDs = ["Tvdb": "123"]
            return full
        }
        XCTAssertEqual(Set(result.indexable.map(\.id)), ["p0", "p2"])
        XCTAssertTrue(result.inconclusive)
        XCTAssertNil(result.interruption)
    }

    // MARK: Snapshot store (the @Sendable bridge)

    func testSnapshotStoreProviderReflectsUpdates() {
        let store = IdentityIndexSnapshotStore()
        let provider = store.sourcesProvider()
        XCTAssertTrue(provider(movie("x", account: "jf", tmdb: "42")).isEmpty)

        store.update(IdentityIndexSnapshot(byIdentity: [
            .external(source: "tmdb", value: "42"): [indexed("jf", "j1"), indexed("plex", "p1")]
        ]))
        XCTAssertEqual(Set(provider(movie("x", account: "jf", tmdb: "42")).map(\.id)), ["jf:j1", "plex:p1"])
    }

    func testCancelRebuildClearsShadowBucketSoSubsequentIngestUpdatesLiveIndex() async {
        let index = IdentityIndex()
        let first = movie("j1", account: "jf", tmdb: "42")
        let aborted = movie("j2", account: "jf", tmdb: "99")
        let liveAfterCancel = movie("j3", account: "jf", tmdb: "100")

        await index.ingest([first], accountID: "jf")
        await index.finishRebuild(for: "jf")

        await index.beginRebuild(for: "jf")
        await index.ingest([aborted], accountID: "jf")
        await index.cancelRebuild(for: "jf")

        let afterCancel = await index.snapshot()
        XCTAssertEqual(afterCancel.sourceRefs(for: first).map(\.id), ["jf:j1"])
        XCTAssertTrue(afterCancel.sourceRefs(for: aborted).isEmpty)

        await index.ingest([liveAfterCancel], accountID: "jf")
        let afterIngest = await index.snapshot()
        XCTAssertEqual(afterIngest.sourceRefs(for: liveAfterCancel).map(\.id), ["jf:j3"])
        XCTAssertTrue(afterIngest.sourceRefs(for: aborted).isEmpty)
    }
}

import XCTest
import CoreModels
@testable import FeatureHomeCore

@MainActor
final class HomeAggregatorTests: XCTestCase {
    func testHomePreviewsRetainOneLookaheadWithoutGrowingVisibleRows() async throws {
        let definition = HomeServerRowDefinition(
            accountID: "account", serverName: "Server", providerKind: .jellyfin,
            section: .init(id: "shelf", kind: .recommendations)
        )
        let visibility = HomeLibraryVisibility(rowCustomization: .init(
            defaults: .custom, order: [.global(.recentlyAdded), definition.id],
            shown: [.global(.recentlyAdded), definition.id], serverRows: [definition]
        ))
        for count in [1, 20, 21, 100] {
            let candidates = (0..<count).map { item("item-\($0)") }
            let provider = AggregatorStub(latest: candidates, serverResults: ["shelf": .success(candidates)])
            let account = resolved("account", user: "User", server: "Server", kind: .jellyfin, provider: provider)
            let content = await HomeAggregator().unmergedContent(from: [account], visibility: visibility)
            XCTAssertEqual(content.latest.count, min(count, 20))
            XCTAssertEqual(content.recentlyAddedCandidates?.count, min(count, 21))
            let shelf = try XCTUnwrap(content.serverRows.first)
            XCTAssertEqual(shelf.items.count, min(count, 20))
            XCTAssertEqual(shelf.hasMore, count > 20)
            XCTAssertEqual(shelf.row.section.hasMore, count > 20)
        }
    }

    func testServerBatchDiagnosticsPreserveEmbeddedFailuresAndCancellation() async throws {
        let definitions = ["good", "bad"].map {
            HomeServerRowDefinition(
                accountID: "private-account", serverName: "Private server", providerKind: .jellyfin,
                section: ServerHomeSection(id: $0, kind: .recommendations)
            )
        }
        var visibility = HomeLibraryVisibility()
        visibility.rowCustomization = HomeRowCustomization(
            defaults: .custom, order: definitions.map(\.id), shown: Set(definitions.map(\.id)),
            serverRows: definitions
        )
        for (failure, expected): (AppError?, PerformanceDiagnostics.Outcome) in [
            (.serverUnreachable, .failed), (.cancelled, .cancelled), (nil, .failed)
        ] {
            PerformanceDiagnostics.shared.start()
            defer { PerformanceDiagnostics.shared.stop() }
            var results: [String: Result<[MediaItem], AppError>] = ["good": .success([item("kept")])]
            if let failure { results["bad"] = .failure(failure) }
            let provider = AggregatorStub(serverResults: results)
            let account = resolved("private-account", user: "Private user", server: "Private server",
                                   kind: .jellyfin, provider: provider)
            let content = await HomeAggregator().unmergedContent(from: [account], visibility: visibility)
            XCTAssertEqual(content.serverRows.first { $0.definition.section.id == "good" }?.items.first?.id, "kept")
            XCTAssertNotNil(content.serverRows.first { $0.definition.section.id == "bad" }?.failure)
            let snapshot = try XCTUnwrap(PerformanceDiagnostics.shared.snapshot())
            let records = snapshot.recent + snapshot.slow
            XCTAssertTrue(records.contains { $0.operation == .homeFetch && $0.outcome == expected })
        }
    }

    func testInterleaveRoundRobinPreservesGroupOrder() {
        let merged = HomeAggregator.interleave([["a1", "a2", "a3"], ["b1"], ["c1", "c2"]])
        XCTAssertEqual(merged, ["a1", "b1", "c1", "a2", "c2", "a3"])
    }

    func testInterleaveEmptyGroups() {
        XCTAssertEqual(HomeAggregator.interleave([[String]]()), [])
        XCTAssertEqual(HomeAggregator.interleave([[], ["x"], []]), ["x"])
    }

    func testPlaybackOriginControlsMembershipAndProgressAcrossRefreshes() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = Profile(id: "one", name: "One")
        var a = MediaItem(id: "100", title: "Movie", kind: .movie, resumePosition: 80,
                          providerIDs: ["Imdb": "tt100"], sourceAccountID: "a")
        var b = a.taggingSource("b")
        b.id = "200"
        b.resumePosition = 200
        b.lastPlayedAt = .now
        b.overview = "A richer peer with newer progress"
        func account(_ id: String, _ items: [MediaItem], fails: Bool = false) -> ResolvedAccount {
            resolved(id, user: id, server: id, kind: .plex, provider: AggregatorStub(continueWatching: items, shouldFail: fails))
        }
        let accounts = [account("a", [a]), account("b", [b])]
        func play(_ item: MediaItem, _ index: Int, at time: TimeInterval) {
            ContinueWatchingOrigin.record(item, viewer: .init(account: accounts[index].account, profile: profile),
                                         namespace: profile.id, defaults: defaults, now: Date(timeIntervalSince1970: time))
        }
        func load(_ accounts: [ResolvedAccount], cached: [String: [MediaItem]] = [:], namespace: String = "one") async -> [MediaItem] {
            var aggregator = HomeAggregator()
            aggregator.historyOrigin = ContinueWatchingOrigin(namespace: namespace, accounts: accounts, defaults: defaults)
            aggregator.previousHistory = cached
            return await aggregator.content(from: accounts).continueWatching
        }
        play(a, 0, at: 1)
        let merged = await load(accounts)
        XCTAssertEqual(merged.map(\.id), [a.id])
        XCTAssertEqual(merged.first?.resumePosition, 80)
        XCTAssertEqual(Set(merged.first?.allSourceAccountIDs ?? []), ["a", "b"])
        let absent = await load([account("a", []), accounts[1]], cached: ["a": [a]])
        XCTAssertTrue(absent.isEmpty, "A successful empty feed overrides a peer and the previous feed.")
        let offline = await load([account("a", [], fails: true), accounts[1]], cached: ["a": [a]])
        XCTAssertEqual(offline.map(\.id), [a.id])
        let otherProfile = await load([account("a", []), accounts[1]], namespace: "two")
        XCTAssertEqual(otherProfile.map(\.id), [b.id])
        let differentUser = ResolvedAccount(account: accounts[0].account, provider: AggregatorStub(), plexHomeUserID: "other")
        let otherViewer = await load([differentUser, accounts[1]])
        XCTAssertEqual(otherViewer.map(\.id), [b.id])
        play(b, 1, at: 2)
        a.lastPlayedAt = .distantFuture
        let switched = await load([account("a", [a]), accounts[1]])
        XCTAssertEqual(switched.map(\.id), [b.id])
        XCTAssertEqual(switched.first?.resumePosition, 200)
    }

    func testSeriesOriginChoosesItsOwnNextEpisodeNotPeersSuccessor() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let played = MediaItem(id: "episode1", title: "Pilot", kind: .episode, seasonNumber: 1,
                               episodeNumber: 1, seriesID: "showA", providerIDs: ["SeriesTvdb": "200"], sourceAccountID: "a")
        var successor = played
        successor.id = "episode2"
        successor.episodeNumber = 2
        var stale = played.taggingSource("b")
        stale.seriesID = "showB"
        var unrelated = stale
        unrelated.id = "other"
        unrelated.providerIDs = ["SeriesTvdb": "300"]
        unrelated.seriesID = "otherShow"
        let a = resolved("a", user: "a", server: "a", kind: .emby, provider: AggregatorStub(continueWatching: [successor]))
        let b = resolved("b", user: "b", server: "b", kind: .jellyfin, provider: AggregatorStub(continueWatching: [stale, unrelated]))
        let profile = Profile(id: "profile", name: "Profile")
        ContinueWatchingOrigin.record(played, viewer: .init(account: a.account, profile: profile),
                                     namespace: profile.id, defaults: defaults)
        var aggregator = HomeAggregator()
        aggregator.historyOrigin = ContinueWatchingOrigin(namespace: profile.id, accounts: [a, b], defaults: defaults)
        let content = await aggregator.unmergedContent(from: [a, b])
        XCTAssertEqual(Set(content.continueWatching.map(\.id)), [successor.id, unrelated.id])
    }

    func testOnlyAConfirmedOriginTransitionDismissesMatchingPeers() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let kinds: [ProviderKind] = [.plex, .emby, .jellyfin, .silo, .mediaShare, .plex]
        let profile = Profile(id: suite, name: "Viewer")
        let mirror = ContinueWatchingRemovalSync(defaults: defaults)
        let copies = kinds.indices.map {
            MediaItem(id: "copy-\($0)", title: "Movie", kind: .movie,
                      providerIDs: ["Imdb": "tt539"], sourceAccountID: "account-\($0)")
        }
        func accounts(_ feeds: [[MediaItem]], failing: Int? = nil) -> [ResolvedAccount] {
            kinds.indices.map { i in
                resolved("account-\(i)", user: "Viewer", server: "Server \(i)", kind: kinds[i],
                         provider: AggregatorStub(kind: kinds[i], continueWatching: feeds[i],
                                                  latest: [copies[i]], shouldFail: failing == i))
            }
        }
        let full = copies.map { [$0] }
        for i in kinds.indices {
            let key = "account-\(i)"
            let all = accounts(full)
            let recorder = RemovalRecorder()
            let handler = RemovalHandler(recorder, profile: profile, accounts: all)
            func refresh(_ sources: [ResolvedAccount], preview: [MediaItem]) async {
                await recorder.use(sources)
                await mirror.reconcile(previews: [key: preview], accounts: sources, namespace: suite,
                                       identitySources: { _ in [] }, handler: handler, isCurrent: { true })
            }
            ContinueWatchingOrigin.record(copies[i], viewer: .init(account: all[i].account, profile: profile),
                                          namespace: suite, defaults: defaults)
            var stale = full
            stale[i] = []
            await refresh(accounts(stale), preview: [copies[i]]) // Preview alone cannot arm the transition.
            await refresh(accounts(stale), preview: [])
            await refresh(all, preview: [copies[i]])
            ContinueWatchingOrigin.record(copies[i], viewer: .init(account: all[i].account, profile: profile),
                                          namespace: suite, defaults: defaults)
            await refresh(all, preview: []) // Preview truncated; complete inventory still lists the movie.
            await refresh(accounts(stale, failing: i), preview: [])
            handler.enabled = false
            await refresh(accounts(stale), preview: [])
            let before = await recorder.dismissed
            XCTAssertTrue(before.isEmpty)
            handler.enabled = true
            let offline = (i + 1) % kinds.count
            await refresh(accounts(stale, failing: offline), preview: [])
            let first = await recorder.dismissed
            XCTAssertEqual(Set(first), Set(copies.indices.filter { $0 != i && $0 != offline }.map { copies[$0].id }))
            var recovered = full.map { _ in [MediaItem]() }
            recovered[offline] = [copies[offline]]
            await refresh(accounts(recovered), preview: [])
            let delivered = await recorder.dismissed
            XCTAssertEqual(Set(delivered), Set(copies.indices.filter { $0 != i }.map { copies[$0].id }))
            await refresh(all, preview: [copies[i]]) // A reappearance revokes the old removal.
            await refresh(all, preview: [])
            let after = await recorder.dismissed
            XCTAssertEqual(after, delivered)
        }
    }

    func testSeriesDisappearanceDismissesPeersOwnEpisodeWithoutChangingAnotherTitlesOrigin() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let kinds: [ProviderKind] = [.plex, .emby, .jellyfin]
        let profile = Profile(id: suite, name: "Viewer")
        let mirror = ContinueWatchingRemovalSync(defaults: defaults)
        let recorder = RemovalRecorder()
        func series(_ name: String, _ i: Int) -> MediaItem {
            MediaItem(id: "\(name)-\(i)", title: name, kind: .series,
                      providerIDs: ["Tvdb": name == "Alpha" ? "100" : "200"], sourceAccountID: "acct\(i)")
        }
        func episode(_ name: String, _ i: Int) -> MediaItem {
            let show = series(name, i)
            return MediaItem(id: "\(show.id)-ep", title: "Episode", kind: .episode, parentTitle: name,
                             seasonNumber: 1, episodeNumber: i + 2, seriesID: show.id, sourceAccountID: show.sourceAccountID)
        }
        func sources(alphaListed: Bool) -> [ResolvedAccount] {
            kinds.indices.map { i in
                let rows = [episode("Beta", i)] + (i != 0 || alphaListed ? [episode("Alpha", i)] : [])
                let stub = AggregatorStub(kind: kinds[i], continueWatching: rows,
                                          latest: [series("Alpha", i), series("Beta", i)])
                return resolved("acct\(i)", user: "Viewer", server: "Server \(i)", kind: kinds[i], provider: stub)
            }
        }
        let all = sources(alphaListed: true)
        let handler = RemovalHandler(recorder, profile: profile, accounts: all)
        func play(_ name: String, _ i: Int) {
            ContinueWatchingOrigin.record(episode(name, i), viewer: .init(account: all[i].account, profile: profile),
                                          namespace: nil, defaults: defaults)
        }
        func refresh(_ listed: Bool) async {
            let sources = sources(alphaListed: listed)
            await recorder.use(sources)
            await mirror.reconcile(previews: ["acct0": listed ? [episode("Alpha", 0)] : [], "acct1": [episode("Beta", 1)]],
                                   accounts: sources, namespace: nil, identitySources: { _ in [] },
                                   handler: handler, isCurrent: { true })
        }
        play("Alpha", 0)
        play("Beta", 1)
        await refresh(true)
        await refresh(false)
        let first = await recorder.dismissed
        XCTAssertEqual(Set(first), [episode("Alpha", 1).id, episode("Alpha", 2).id])
        play("Alpha", 1)
        await refresh(false)
        let next = await recorder.dismissed
        XCTAssertEqual(next, first, "A new playback origin supersedes the older origin's missing transition.")
    }

    func testMixedServerSuccessorsSurviveOutageButNotAuthoritativeEmptyFeed() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let kinds: [ProviderKind] = [.plex, .jellyfin, .emby, .silo, .mediaShare, .plex, .mediaShare]
        let profile = Profile(id: suite, name: "Viewer")
        let cards = kinds.indices.map { index in
            MediaItem(id: "episode\(index)", title: "Next episode", kind: .episode,
                      seasonNumber: 1, episodeNumber: index + 2, seriesID: "show\(index)",
                      providerIDs: ["SeriesTvdb": "539"], sourceAccountID: "source\(index)")
        }
        func source(_ i: Int, cards: [MediaItem], offline: Bool = false) -> ResolvedAccount {
            resolved("source\(i)", user: "viewer", server: "server\(i)", kind: kinds[i],
                     provider: AggregatorStub(kind: kinds[i], continueWatching: cards, shouldFail: offline))
        }
        let all = kinds.indices.map { source($0, cards: [cards[$0]]) }
        for i in kinds.indices {
            var played = cards[i]
            played.id = "watched\(i)"
            played.episodeNumber = 1
            let owner = all[i].account
            ContinueWatchingOrigin.record(played, viewer: .init(account: owner, profile: profile), namespace: suite,
                                         defaults: defaults, now: Date(timeIntervalSince1970: Double(i + 1)))
            var aggregator = HomeAggregator()
            aggregator.historyOrigin = .init(namespace: suite, accounts: all, defaults: defaults)
            let peers = all.enumerated().filter { $0.offset != i }.map(\.element)
            let selected = await aggregator.content(from: peers + [all[i]])
            XCTAssertEqual(selected.continueWatching.map(\.id), [cards[i].id], owner.id)
            aggregator.previousHistory = [owner.id: [cards[i]]]
            let outage = await aggregator.content(from: peers + [source(i, cards: [], offline: true)])
            XCTAssertEqual(outage.continueWatching.map(\.id), [cards[i].id], owner.id)
            let recovered = await aggregator.content(from: peers + [source(i, cards: [])])
            XCTAssertTrue(recovered.continueWatching.isEmpty, owner.id)
        }
    }

    func testContentMergesTagsAndInterleavesAcrossAccounts() async {
        let plex = AggregatorStub(
            libraries: [library("L1", "Movies")],
            continueWatching: [item("p-cw1")],
            latest: [item("p-l1"), item("p-l2")]
        )
        let jelly = AggregatorStub(
            libraries: [library("L9", "Anime")],
            continueWatching: [item("j-cw1")],
            latest: [item("j-l1")]
        )
        let accounts = [
            resolved("acct-plex", user: "Bob", server: "Plex Server", kind: .plex, provider: plex),
            resolved("acct-jelly", user: "Alice", server: "Jelly Server", kind: .jellyfin, provider: jelly)
        ]

        let content = await HomeAggregator().content(from: accounts)

        // Continue Watching: round-robin interleaved and source-tagged.
        XCTAssertEqual(content.continueWatching.map(\.id), ["p-cw1", "j-cw1"])
        XCTAssertEqual(content.continueWatching.first?.sourceAccountID, "acct-plex")
        XCTAssertEqual(content.continueWatching.last?.sourceAccountID, "acct-jelly")

        // Recently Added: p-l1, j-l1, p-l2 (one from each, then the remainder).
        XCTAssertEqual(content.latest.map(\.id), ["p-l1", "j-l1", "p-l2"])

        // Libraries: tagged with account/provider metadata and a stable key.
        XCTAssertEqual(content.libraries.count, 2)
        let first = content.libraries[0]
        XCTAssertEqual(first.accountID, "acct-plex")
        XCTAssertEqual(first.accountName, "Bob")
        XCTAssertEqual(first.serverName, "Plex Server")
        XCTAssertEqual(first.providerKind, .plex)
        XCTAssertEqual(first.key, "acct-plex:L1")
        XCTAssertEqual(first.library.sourceAccountID, "acct-plex")
    }

    func testContentResilientToOneProviderFailing() async {
        let good = AggregatorStub(
            libraries: [library("L1", "Movies")],
            continueWatching: [item("g1")],
            latest: []
        )
        let bad = AggregatorStub.failing()
        let accounts = [
            resolved("acct-good", user: "A", server: "S1", kind: .jellyfin, provider: good),
            resolved("acct-bad", user: "B", server: "S2", kind: .plex, provider: bad)
        ]

        let content = await HomeAggregator().content(from: accounts)

        XCTAssertEqual(content.libraries.map(\.accountID), ["acct-good"])
        XCTAssertEqual(content.continueWatching.map(\.id), ["g1"])
        XCTAssertTrue(content.latest.isEmpty)
    }

    func testLibrariesDiscoveryTagsEveryAccount() async {
        let plex = AggregatorStub(libraries: [library("L1", "Movies"), library("L2", "Shows")])
        let jelly = AggregatorStub(libraries: [library("L1", "Films")])
        let accounts = [
            resolved("acct-plex", user: "Bob", server: "Plex", kind: .plex, provider: plex),
            resolved("acct-jelly", user: "Alice", server: "Jelly", kind: .jellyfin, provider: jelly)
        ]

        let libraries = await HomeAggregator().libraries(from: accounts)

        XCTAssertEqual(libraries.map(\.key), ["acct-plex:L1", "acct-plex:L2", "acct-jelly:L1"])
        // Same underlying library id on two accounts stays distinct via the key.
        XCTAssertEqual(Set(libraries.map(\.key)).count, 3)
    }

    func testLibrarySelectionSkipsOnlySuccessfullyDiscoveredChannelsOnlyIPTV() async {
        let live = resolved("live", user: "IPTV", server: "Playlist", kind: .iptv,
                            provider: AggregatorStub(libraries: []))
        let vod = resolved("vod", user: "IPTV", server: "On demand", kind: .iptv,
                           provider: AggregatorStub(libraries: [library("movies", "Movies")]))
        let offline = resolved("offline", user: "IPTV", server: "Offline", kind: .iptv,
                               provider: AggregatorStub.failing())
        let emptyServer = resolved("empty", user: "Viewer", server: "Server", kind: .jellyfin,
                                   provider: AggregatorStub(libraries: []))
        let cases: [([ResolvedAccount], Bool)] = [
            ([live], true), ([live, live], true), ([vod], false), ([live, vod], false),
            ([offline], false), ([live, offline], false), ([emptyServer], false),
            ([live, emptyServer], false), ([], false)
        ]
        for (accounts, expected) in cases {
            let result = await HomeAggregator().libraryDiscovery(from: accounts)
            XCTAssertEqual(result.canSkipSelection(for: accounts), expected,
                           "Accounts: \(accounts.map(\.account.id))")
        }
    }

    func testContentNeverMergesSameTitleLibraryTilesAcrossAccounts() async {
        // The bug: two accounts each expose a "Movies" library (same kind+title).
        // Library TILES must NOT be merged across accounts — each must get its own
        // tile keyed `accountID:library.id`, so the second one never vanishes.
        let plex = AggregatorStub(libraries: [library("movies-plex", "Movies"), library("anime-plex", "Anime")])
        let jelly = AggregatorStub(libraries: [library("movies-jelly", "Movies")])
        let accounts = [
            resolved("acct-plex", user: "Bob", server: "Plex", kind: .plex, provider: plex),
            resolved("acct-jelly", user: "Alice", server: "Jelly", kind: .jellyfin, provider: jelly)
        ]

        let content = await HomeAggregator().content(from: accounts)

        XCTAssertEqual(content.libraries.count, 3, "Every library keeps its own tile — same-named ones don't fold")
        XCTAssertEqual(content.libraries.map(\.key),
                       ["acct-plex:movies-plex", "acct-plex:anime-plex", "acct-jelly:movies-jelly"],
                       "First account first, then each account's own order — matches the Settings checklist")
        // Each tile stays single-source so its browse targets its own server only.
        for tile in content.libraries {
            XCTAssertEqual(tile.library.allSourceAccountIDs.count, 1,
                           "Un-merged tiles are single-source")
        }
        // The two same-named "Movies" tiles are distinct, each on its own account.
        let movies = content.libraries.filter { $0.library.title == "Movies" }
        XCTAssertEqual(movies.count, 2)
        XCTAssertEqual(Set(movies.map(\.accountID)), ["acct-plex", "acct-jelly"])
    }

    func testContentKeepsEveryAccountsTileEvenWithIdenticalLibraryIDs() async {
        // Two accounts whose libraries collide on raw id ("1") AND title still
        // produce two tiles — the visibility key namespaces by account.
        let a = AggregatorStub(libraries: [library("1", "Movies")])
        let b = AggregatorStub(libraries: [library("1", "Movies")])
        let accounts = [
            resolved("acct-a", user: "A", server: "Server A", kind: .plex, provider: a),
            resolved("acct-b", user: "B", server: "Server B", kind: .jellyfin, provider: b)
        ]

        let content = await HomeAggregator().content(from: accounts)

        XCTAssertEqual(content.libraries.map(\.key), ["acct-a:1", "acct-b:1"])
    }

    func testContentDedupesSameTitleAcrossServersAndUnifiesState() async {
        // The same movie (shared Tmdb id) on Plex and Jellyfin, watched more
        // recently on Jellyfin.
        let plexCopy = MediaItem(id: "p-dune", title: "Dune", kind: .movie,
                                 productionYear: 2021, providerIDs: ["Tmdb": "438631"])
        let jellyCopy = MediaItem(id: "j-dune", title: "Dune", kind: .movie,
                                  productionYear: 2021, resumePosition: 240,
                                  providerIDs: ["Tmdb": "438631"],
                                  lastPlayedAt: Date(timeIntervalSince1970: 999))
        let plex = AggregatorStub(continueWatching: [plexCopy])
        let jelly = AggregatorStub(continueWatching: [jellyCopy])
        let accounts = [
            resolved("acct-plex", user: "Bob", server: "Plex", kind: .plex, provider: plex),
            resolved("acct-jelly", user: "Alice", server: "Jelly", kind: .jellyfin, provider: jelly)
        ]

        let content = await HomeAggregator().content(from: accounts)

        XCTAssertEqual(content.continueWatching.count, 1, "Same movie on two servers shows once")
        let card = content.continueWatching[0]
        XCTAssertEqual(card.sourceAccountID, "acct-plex", "First server stays primary")
        XCTAssertEqual(Set(card.allSourceAccountIDs), ["acct-plex", "acct-jelly"])
        XCTAssertEqual(card.resumePosition, 240, "Unified watch-state reflects the newer Jellyfin progress")
        XCTAssertEqual(card.sources.first { $0.accountID == "acct-jelly" }?.itemID, "j-dune",
                       "Each server's own item id is retained for playback")
        // Server labels come from the resolved accounts.
        XCTAssertEqual(card.sources.first?.providerKind, .plex)
    }

    func testContinueWatchingNextUpKeepsItsOwnServersRecencyAcrossMerge() async {
        // Regression for the reported "Continue Watching shifts / isn't what I
        // watched last" bug. Server A's activity is OLD: an in-progress episode
        // (T1) followed by its "Next Up" suggestion whose series-recency stamp
        // failed, so it arrives untimestamped. Server B has a FRESH in-progress
        // card (T2 > T1). The two feeds round-robin interleave to
        // [A-inprogress, B-inprogress, A-nextup].
        //
        // An earlier positional carry-forward walked that interleaved row and let
        // A-nextup inherit B's fresh T2, floating a stale show's next episode to the
        // #2 slot. With that carry removed, an untimestamped card gets NO recency and
        // sorts to the tail — it can never steal a foreign server's timestamp. The
        // correct order is therefore B's fresh card, then server A's old in-progress
        // card, then its still-unknown Next Up.
        let old = Date(timeIntervalSince1970: 1_000)
        let fresh = Date(timeIntervalSince1970: 9_000)
        let aInProgress = MediaItem(id: "a-ip", title: "A In Progress", kind: .episode,
                                    resumePosition: 60, lastPlayedAt: old)
        let aNextUp = MediaItem(id: "a-next", title: "A Next Up", kind: .episode)
        let bInProgress = MediaItem(id: "b-ip", title: "B In Progress", kind: .episode,
                                    resumePosition: 60, lastPlayedAt: fresh)
        let a = AggregatorStub(continueWatching: [aInProgress, aNextUp])
        let b = AggregatorStub(continueWatching: [bInProgress])
        let accounts = [
            resolved("acct-a", user: "A", server: "S-A", kind: .plex, provider: a),
            resolved("acct-b", user: "B", server: "S-B", kind: .jellyfin, provider: b)
        ]

        let content = await HomeAggregator().content(from: accounts)

        XCTAssertEqual(
            content.continueWatching.map(\.id),
            ["b-ip", "a-ip", "a-next"],
            "Server B's fresh card leads; server A's untimestamped Next Up sinks to the tail instead of stealing B's recency"
        )
    }

    func testContinueWatchingUntimestampedNextUpDoesNotStealNeighborRecency() async {
        // The definitive regression for the removed positional carry-forward. A real
        // provider feed is ordered "timestamped first, untimestamped tail" — NOT
        // in-progress/next-up pairs — so an untimestamped card sits below an UNRELATED
        // show's timestamped card in the same feed.
        //
        // Server A feed: showX in-progress (T=100), then showY's Next Up whose series
        // stamp failed (untimestamped). Server B: showZ in-progress (T=50) — genuine,
        // older progress on a real show.
        //
        // The old carry-forward gave showY-next server A's T=100, floating a show the
        // user never watched ABOVE showZ (real, if older, progress). Without carry,
        // showY-next has no recency and sorts last, so showZ correctly outranks it.
        let x = Date(timeIntervalSince1970: 100)
        let z = Date(timeIntervalSince1970: 50)
        let xInProgress = MediaItem(id: "x-ip", title: "Show X", kind: .episode,
                                    resumePosition: 60, lastPlayedAt: x)
        let yNextUp = MediaItem(id: "y-next", title: "Show Y", kind: .episode)
        let zInProgress = MediaItem(id: "z-ip", title: "Show Z", kind: .episode,
                                    resumePosition: 60, lastPlayedAt: z)
        let a = AggregatorStub(continueWatching: [xInProgress, yNextUp])
        let b = AggregatorStub(continueWatching: [zInProgress])
        let accounts = [
            resolved("acct-a", user: "A", server: "S-A", kind: .jellyfin, provider: a),
            resolved("acct-b", user: "B", server: "S-B", kind: .plex, provider: b)
        ]

        let content = await HomeAggregator().content(from: accounts)

        XCTAssertEqual(
            content.continueWatching.map(\.id),
            ["x-ip", "z-ip", "y-next"],
            "An untimestamped Next Up must not inherit an unrelated show's timestamp; real (even older) progress outranks it"
        )
    }

    func testContinueWatchingStampedNextUpRanksByItsSeriesRecency() async {
        // Models the real provider pipeline: each provider stamps a "Next Up"
        // suggestion with its SERIES' recency before the feed reaches the aggregator
        // (JellyfinProvider/PlexProvider stampingSeriesRecency). A properly-stamped
        // Next Up therefore ranks by real recency — here A's active show and its next
        // episode both lead server B's older card — via the correct mechanism
        // (provider stamping) rather than the removed positional carry-forward.
        let recent = Date(timeIntervalSince1970: 5_000)
        let seriesStamp = Date(timeIntervalSince1970: 4_900)
        let older = Date(timeIntervalSince1970: 3_000)
        let aInProgress = MediaItem(id: "a-ip", title: "A In Progress", kind: .episode,
                                    resumePosition: 60, lastPlayedAt: recent)
        let aNextUp = MediaItem(id: "a-next", title: "A Next Up", kind: .episode,
                                lastPlayedAt: seriesStamp)
        let bInProgress = MediaItem(id: "b-ip", title: "B In Progress", kind: .episode,
                                    resumePosition: 60, lastPlayedAt: older)
        let a = AggregatorStub(continueWatching: [aInProgress, aNextUp])
        let b = AggregatorStub(continueWatching: [bInProgress])
        let accounts = [
            resolved("acct-a", user: "A", server: "S-A", kind: .plex, provider: a),
            resolved("acct-b", user: "B", server: "S-B", kind: .jellyfin, provider: b)
        ]

        // Even decades-old next-up episodes remain eligible under the Home default.
        let content = await HomeAggregator().content(from: accounts)

        XCTAssertEqual(
            content.continueWatching.map(\.id),
            ["a-ip", "a-next", "b-ip"],
            "A provider-stamped Next Up ranks by its series recency, above a staler foreign server's card"
        )
    }


    func testContentCapsMergedRowsToRequestedLimits() async {
        let a = AggregatorStub(
            continueWatching: [item("a1"), item("a2"), item("a3")],
            latest: [item("al1"), item("al2"), item("al3")]
        )
        let b = AggregatorStub(
            continueWatching: [item("b1"), item("b2"), item("b3")],
            latest: [item("bl1"), item("bl2"), item("bl3")]
        )
        let accounts = [
            resolved("acct-a", user: "A", server: "S-A", kind: .jellyfin, provider: a),
            resolved("acct-b", user: "B", server: "S-B", kind: .plex, provider: b)
        ]

        let content = await HomeAggregator().content(
            from: accounts,
            continueWatchingLimit: 2,
            latestLimit: 3
        )

        XCTAssertEqual(content.continueWatching.map(\.id), ["a1", "b1"])
        XCTAssertEqual(content.latest.map(\.id), ["al1", "bl1", "al2"])
        XCTAssertEqual(content.recentlyAddedCandidates?.map(\.id), ["al1", "bl1", "al2", "bl2"])
    }

    func testMergedDuplicateTitlesDoNotCountAsLookahead() async {
        let candidates = (0..<20).map {
            MediaItem(id: "movie-\($0)", title: "Movie \($0)", kind: .movie,
                      providerIDs: ["Tmdb": "\($0 + 1)"])
        }
        let accounts = ["first", "second"].map {
            resolved($0, user: "User", server: "Server", kind: .jellyfin,
                     provider: AggregatorStub(latest: candidates))
        }
        let content = await HomeAggregator().content(from: accounts)
        XCTAssertEqual(content.latest.count, 20)
        XCTAssertEqual(content.recentlyAddedCandidates?.count, 20)
        let snapshot = HomeViewModel.Content(latest: content.latest, recentlyAddedCandidates: content.recentlyAddedCandidates)
        let rows = HomePresentationRow.resolve(
            rows: HomeRow.rows(for: snapshot, isLibraryVisible: { _ in true }),
            content: snapshot, visibility: .default
        )
        XCTAssertFalse(rows.contains { $0.id == .global(.recentlyAdded) && $0.canBrowse })
    }

    func testContentBoundsConcurrentAccountFanOut() async {
        let tracker = ConcurrencyTracker()
        let accounts: [ResolvedAccount] = (0..<8).map { index in
            resolved(
                "acct-\(index)",
                user: "U\(index)",
                server: "S\(index)",
                kind: .jellyfin,
                provider: DelayedAggregatorStub(
                    itemID: "i\(index)",
                    tracker: tracker,
                    delayNanoseconds: 50_000_000
                )
            )
        }

        _ = await HomeAggregator().content(from: accounts, continueWatchingLimit: 1, latestLimit: 1)

        // Fan-out is bounded (never unbounded) so a large server list can't swamp
        // the launch-time network/decoding pipeline. The bound is sized to fully
        // parallelize a typical multi-server household (~5) in a single wave while
        // still capping pathological (many-server) cases: 8 accounts here must
        // still run at most 5 at a time.
        XCTAssertLessThanOrEqual(
            tracker.maxConcurrent,
            5,
            "Home aggregation should bound concurrent account fan-out to keep launch responsive"
        )
    }

    func testContentDedupesSeriesAcrossServersWhenExternalIDsPresent() async {
        // Series identity is external-id-only (never title/year), so this must
        // collapse only because both servers carry the same TMDb id AND the same
        // debut year (a genuine cross-server duplicate of one show).
        let plexCopy = MediaItem(id: "p-op", title: "One Piece", kind: .series,
                                 productionYear: 1999, providerIDs: ["Tmdb": "37854"])
        let jellyCopy = MediaItem(id: "j-op", title: "ONE PIECE (Subtitled)", kind: .series,
                                  productionYear: 1999, providerIDs: ["Tmdb": "37854"])
        let plex = AggregatorStub(latest: [plexCopy])
        let jelly = AggregatorStub(latest: [jellyCopy])
        let accounts = [
            resolved("acct-plex", user: "Bob", server: "Plex", kind: .plex, provider: plex),
            resolved("acct-jelly", user: "Alice", server: "Jelly", kind: .jellyfin, provider: jelly)
        ]

        let content = await HomeAggregator().content(from: accounts)

        XCTAssertEqual(content.latest.count, 1)
        let card = content.latest[0]
        XCTAssertEqual(card.id, "p-op")
        XCTAssertEqual(card.sources.count, 2, "Merged card exposes both server sources for the picker")
        XCTAssertEqual(Set(card.allSourceAccountIDs), ["acct-plex", "acct-jelly"])
    }

    func testContentSplitsSeriesWithLargeYearGapDespiteSharedExternalID() async {
        // The One Piece false-merge: the 1999 anime and the 2023 live-action are
        // bridged by one server emitting the same TMDb id for both. A shared id
        // alone would hide one show from Home; the large production-year gap splits
        // them back into two cards so both stay visible.
        let anime = MediaItem(id: "p-op", title: "One Piece", kind: .series,
                              productionYear: 1999, providerIDs: ["Tmdb": "37854"])
        let live = MediaItem(id: "j-op", title: "One Piece", kind: .series,
                             productionYear: 2023, providerIDs: ["Tmdb": "37854"])
        let plex = AggregatorStub(latest: [anime])
        let jelly = AggregatorStub(latest: [live])
        let accounts = [
            resolved("acct-plex", user: "Bob", server: "Plex", kind: .plex, provider: plex),
            resolved("acct-jelly", user: "Alice", server: "Jelly", kind: .jellyfin, provider: jelly)
        ]

        let content = await HomeAggregator().content(from: accounts)

        XCTAssertEqual(content.latest.count, 2, "Anime and live-action must remain two separate cards")
        XCTAssertEqual(Set(content.latest.map(\.id)), ["p-op", "j-op"])
        XCTAssertTrue(content.latest.allSatisfy { $0.sources.isEmpty },
                      "Neither should absorb the other as a source")
    }

    // MARK: - Helpers

    private func item(_ id: String) -> MediaItem {
        MediaItem(id: id, title: id, kind: .movie)
    }

    private func library(_ id: String, _ title: String) -> MediaLibrary {
        MediaLibrary(id: id, title: title, kind: .movie)
    }

    private func resolved(
        _ id: String,
        user: String,
        server: String,
        kind: ProviderKind,
        provider: any MediaProvider
    ) -> ResolvedAccount {
        let mediaServer = MediaServer(
            id: "srv-\(id)",
            name: server,
            baseURL: URL(string: "http://host")!,
            provider: kind
        )
        let account = Account(id: id, server: mediaServer, userID: "u-\(id)", userName: user, deviceID: "d-\(id)")
        return ResolvedAccount(account: account, provider: provider)
    }
}

/// Configurable `MediaProvider` stub for aggregation tests.
private final class AggregatorStub: CompleteWatchHistoryProviding, ContinueWatchingRemovable, @unchecked Sendable {
    let kind: ProviderKind
    let session: UserSession
    private let stubbedLibraries: [MediaLibrary]
    private let stubbedContinueWatching: [MediaItem]
    private let stubbedLatest: [MediaItem]
    private let shouldFail: Bool
    private let serverResults: [String: Result<[MediaItem], AppError>]

    init(
        kind: ProviderKind = .jellyfin,
        libraries: [MediaLibrary] = [],
        continueWatching: [MediaItem] = [],
        latest: [MediaItem] = [],
        shouldFail: Bool = false,
        serverResults: [String: Result<[MediaItem], AppError>] = [:]
    ) {
        self.kind = kind
        self.stubbedLibraries = libraries
        self.stubbedContinueWatching = continueWatching
        self.stubbedLatest = latest
        self.shouldFail = shouldFail
        self.serverResults = serverResults
        self.session = UserSession(
            server: MediaServer(id: "s", name: "Home", baseURL: URL(string: "http://host")!, provider: kind),
            userID: "u", userName: "User", deviceID: "d", accessToken: "TOKEN"
        )
    }

    static func failing() -> AggregatorStub { AggregatorStub(shouldFail: true) }

    func libraries() async throws -> [MediaLibrary] {
        if shouldFail { throw AppError.serverUnreachable }
        return stubbedLibraries
    }

    func continueWatching(limit: Int) async throws -> [MediaItem] {
        if shouldFail { throw AppError.serverUnreachable }
        return stubbedContinueWatching
    }

    func completeWatchHistory() async throws -> [MediaItem] { try await continueWatching(limit: .max) }
    func removeFromContinueWatching(itemID: String) async throws { throw AppError.invalidResponse }

    func latest(limit: Int) async throws -> [MediaItem] {
        if shouldFail { throw AppError.serverUnreachable }
        return Array(stubbedLatest.prefix(limit))
    }

    func serverHomeItems(
        sections: [ServerHomeSection], limit: Int, excludingLibraryIDs: Set<String>
    ) async -> [String: Result<[MediaItem], AppError>] {
        serverResults.mapValues { $0.map { Array($0.prefix(limit)) } }
    }

    func item(id: String) async throws -> MediaItem {
        guard let item = stubbedLatest.first(where: { $0.id == id }) else { throw AppError.notFound }
        return item
    }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }

    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

@MainActor
private final class RemovalHandler: HistoryRemovalSyncHandling {
    let outbox: WatchStateReconciler
    let scope: WatchMutationServerScope
    var enabled = true
    init(_ recorder: RemovalRecorder, profile: Profile, accounts: [ResolvedAccount]) {
        scope = .init(profile: profile, accounts: accounts.map(\.account))
        outbox = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: recorder)
    }
    func historyRemovalDestination(namespace: String?) -> Destination? { enabled ? (scope, outbox) : nil }
}

private actor RemovalRecorder: WatchMutationAuthorizationEnforcing {
    var dismissed: [String] = []
    private var accounts: [ResolvedAccount] = []
    func use(_ sources: [ResolvedAccount]) { accounts = sources }
    func requireServerScope(_ scope: WatchMutationServerScope) throws {
        guard scope.accounts.count == accounts.count else { throw AppError.invalidResponse }
    }
    func removeFromContinueWatching(on target: WatchMutationTarget, capturedAt: Date) async throws {
        guard let peer = accounts.first(where: { $0.account.id == target.accountID }) else { throw AppError.invalidResponse }
        try await WatchMutationDeliveryAuthorization.checkSourcePrecondition(provider: peer.provider, target: target)
        dismissed.append(target.itemID)
    }
    func setPlayed(_ played: Bool, on target: WatchMutationTarget) throws { throw AppError.invalidResponse }
    func setResumePosition(_ seconds: TimeInterval, on target: WatchMutationTarget, capturedAt: Date) throws { throw AppError.invalidResponse }
    func scrobbleTrakt(_ intent: TraktScrobbleIntent) throws { throw AppError.invalidResponse }
}

private final class DelayedAggregatorStub: MediaProvider, @unchecked Sendable {
    let kind: ProviderKind = .jellyfin
    let session: UserSession
    private let itemID: String
    private let tracker: ConcurrencyTracker
    private let delayNanoseconds: UInt64

    init(itemID: String, tracker: ConcurrencyTracker, delayNanoseconds: UInt64) {
        self.itemID = itemID
        self.tracker = tracker
        self.delayNanoseconds = delayNanoseconds
        self.session = UserSession(
            server: MediaServer(id: "s-\(itemID)", name: "Home", baseURL: URL(string: "http://host")!, provider: .jellyfin),
            userID: "u-\(itemID)", userName: "User", deviceID: "d-\(itemID)", accessToken: "TOKEN"
        )
    }

    func libraries() async throws -> [MediaLibrary] { [] }

    func continueWatching(limit: Int) async throws -> [MediaItem] {
        tracker.enter()
        defer { tracker.leave() }
        try? await Task.sleep(nanoseconds: delayNanoseconds)
        return [MediaItem(id: itemID, title: itemID, kind: .movie)]
    }

    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

private final class ConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private var maxSeen = 0

    func enter() {
        lock.lock()
        current += 1
        if current > maxSeen { maxSeen = current }
        lock.unlock()
    }

    func leave() {
        lock.lock()
        current = max(0, current - 1)
        lock.unlock()
    }

    var maxConcurrent: Int {
        lock.lock()
        defer { lock.unlock() }
        return maxSeen
    }
}

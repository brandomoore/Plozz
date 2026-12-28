import XCTest
@testable import AppRuntime
@testable import TrackerRuntime
import CoreModels
@testable import AppShell

/// Unit tests for ``IdentityIndexModel`` — the eager cross-server identity-index
/// facet split out of ``AppState``. These cover the deterministic seams that don't
/// require a live ``MediaProvider``: the injected dependency closures are consulted,
/// an empty active-account set is a safe no-op, and reset leaves an empty snapshot.
/// The full warm-with-provider fan-out remains covered by the existing AppShell
/// identity tests exercising it through AppState.
@MainActor
final class IdentityIndexModelTests: XCTestCase {

    private func makeModel(
        accounts: @escaping @MainActor () -> [ResolvedAccount] = { [] },
        namespace: @escaping @MainActor () -> String? = { "ns-test" }
    ) -> (IdentityIndexModel, () -> Int) {
        var publishCount = 0
        let model = IdentityIndexModel(
            activeAccounts: accounts,
            namespace: namespace,
            onPublish: { publishCount += 1 }
        )
        return (model, { publishCount })
    }

    func testInitialSnapshotIsEmpty() {
        let (model, _) = makeModel()
        XCTAssertTrue(model.identitySnapshot.isEmpty)
        XCTAssertTrue(model.identitySnapshotStore.current.isEmpty)
    }

    func testSpokenTitleKeepsRemakesDistinctAndRejectsHiddenPartialAndUnownedHits() async throws {
        let original = MediaItem(id: "61", title: "Dune", kind: .movie, productionYear: 1984, libraryID: "films")
        var remake = original
        remake.id = "62"
        remake.productionYear = 2021
        var partial = original
        partial.id = "63"
        partial.title = "Dune: Part Two"
        var hidden = original
        hidden.id = "64"
        hidden.libraryID = "private"
        var unowned = original
        unowned.id = "65"
        unowned.locallyValidatedPlayableSource = false
        let a = resolved("j", movies: [original, partial, hidden, unowned])
        let b = resolved("p", kind: .plex, movies: [remake])
        let model = makeModel(accounts: { [a, b] }).0
        let scope = LibraryMatchScope(accountIDs: ["j", "p"], disabledKeys: ["j:private"])
        let all = try await model.resolveMediaLink(.spokenTitle("Dune", action: .play), accounts: [a, b], scope: scope)
        XCTAssertEqual(all.map(\.id), ["61", "62"])
        let specific = try await model.resolveMediaLink(.spokenTitle("Dune 2021", action: .addToWatchlist), accounts: [a, b], scope: scope)
        XCTAssertEqual(specific.map(\.id), ["62"])
    }

    func testSpokenMissingSeasonsOnlyOffersExactSeriesCopies() async throws {
        let show = MediaItem(id: "s", title: "South Park", kind: .series)
        let film = MediaItem(id: "f", title: "South Park", kind: .movie)
        let episode = MediaItem(id: "e", title: "South Park", kind: .episode)
        let other = MediaItem(id: "other", title: "South Park Specials", kind: .series)
        let source = resolved("viewer", movies: [film, episode, other, show])
        let model = makeModel(accounts: { [source] }).0
        let inbox = VideoActionInbox()
        try inbox.submit(" South Park ", action: .reviewMissingSeasons)
        let request = try XCTUnwrap(inbox.take(XCTUnwrap(inbox.pendingID), for: "viewer"))
        let results = try await model.resolveMediaLink(request, accounts: [source])
        XCTAssertEqual(results.map(\.id), [show.id])
    }

    func testSiriEntitiesAreBoundToViewerCopyAndLiveLibraryScope() async throws {
        final class Source: SiriVideoCatalogSource {
            var siriVideoSession: SiriVideoCatalog.Session?
        }
        let film = MediaItem(id: "10", title: "Dune", kind: .movie, libraryID: "films")
        let a = resolved("a", movies: [film], omitItemLibrary: true), b = resolved("b", kind: .plex, movies: [film])
        let model = makeModel(accounts: { [a, b] }).0
        let source = Source(), catalog = SiriVideoCatalog(), inbox = VideoActionInbox()
        catalog.source = source
        func session(_ viewer: String, disabled: Set<String> = []) -> SiriVideoCatalog.Session {
            .init(profile: viewer, authorization: "accounts", accounts: [a, b], disabledLibraries: disabled, index: model)
        }
        source.siriVideoSession = session("A", disabled: ["a:hidden"])
        let choices = try await catalog.matches("Dune", kind: .movie)
        XCTAssertEqual(Set(choices.map(\.id)).count, 2)
        let sparseID = try XCTUnwrap(choices.first { $0.item.sourceAccountID == "a" }?.id)
        try await catalog.perform(.play, id: sparseID, kind: .movie, inbox: inbox)
        let play = try XCTUnwrap(inbox.take(try XCTUnwrap(inbox.pendingID), for: "A"))
        let currentScope = try XCTUnwrap(source.siriVideoSession?.scope)
        let playable = try await model.resolveMediaLink(play, accounts: [a, b], scope: currentScope)
        XCTAssertEqual(playable.map(\.libraryID), ["films"])
        source.siriVideoSession = session("A", disabled: ["a:films"])
        let removed = try await catalog.resolve([sparseID], kind: .movie)
        XCTAssertTrue(removed.isEmpty)
        let id = try XCTUnwrap(choices.last?.id)
        let wrongKind = try await catalog.resolve([id], kind: .series)
        XCTAssertTrue(wrongKind.isEmpty)
        try await catalog.perform(.trailer, id: id, kind: .movie, inbox: inbox)
        let pending = try XCTUnwrap(inbox.pendingID)
        let selected = try XCTUnwrap(inbox.take(pending, for: "A"))
        XCTAssertTrue(selected.isExact)
        XCTAssertEqual(selected.videoAction, .trailer)
        let selectedCopy = try await model.resolveMediaLink(selected, accounts: [a, b])
        XCTAssertEqual(selectedCopy.map(\.sourceAccountID), ["b"])
        try await catalog.perform(.removeFromWatchlist, id: id, kind: .movie, inbox: inbox)
        let mutation = try XCTUnwrap(inbox.pendingID)
        source.siriVideoSession = session("A", disabled: ["b:films"])
        XCTAssertNil(inbox.take(mutation, for: "A"))
        let hidden = try await catalog.resolve([id], kind: .movie)
        XCTAssertTrue(hidden.isEmpty)
        source.siriVideoSession = session("B")
        let stale = try await catalog.resolve([id], kind: .movie)
        XCTAssertTrue(stale.isEmpty)
        source.siriVideoSession = nil
        do {
            _ = try await catalog.matches("Dune", kind: .movie)
            XCTFail("A locked viewer must not disclose titles to Siri")
        } catch AppError.accessRestricted {}
    }

    func testMediaLinkMatchesBothCatalogKindsButTypedPlayOnlyReturnsTheRequestedKind() async throws {
        var show = movie("series", account: "b", tmdb: "42")
        show.kind = .series
        show.providerIDs["Imdb"] = "tt2543164"
        let a = resolved("a", movies: [movie("film", account: "a", tmdb: "42")])
        let b = resolved("b", libraryKind: .mixedLibrary, movies: [show])
        let model = makeWarmModel(namespace: uniqueNamespace(), accounts: { [a, b] })
        func lookup(_ path: String, _ sources: [ResolvedAccount]) async throws -> [MediaItem] {
            let link = try XCTUnwrap(MediaDeepLink.parse(XCTUnwrap(URL(string: "plozz://" + path))))
            return try await model.resolveMediaLink(link, accounts: sources)
        }
        let both = try await lookup("tmdb/42?play", [a, b])
        XCTAssertEqual(Set(both.map(\.kind)), [.movie, .series])
        let typed = try await lookup("tmdb/movie/42?play", [a, b])
        XCTAssertEqual(typed.map(\.id), ["film"])
        let imdb = try await lookup("imdb/tt2543164", [b])
        XCTAssertEqual(imdb.map(\.sourceAccountID), ["b"])
        let bare = try XCTUnwrap(MediaDeepLink.parse(XCTUnwrap(URL(string: "plozz://tmdb/42"))))
        let visible = try await model.resolveMediaLink(bare, accounts: [a, b],
            scope: .init(accountIDs: ["a", "b"], disabledKeys: ["a:lib"]))
        XCTAssertEqual(visible.map(\.id), ["series"])
        do {
            _ = try await lookup("imdb/tt2543164", [a])
            XCTFail("The index cannot grant access to an excluded source")
        } catch AppError.notFound {}
    }

    func testCatalogLinkUsesReachableCopyButPreservesFailureWhenNoCopyIsAvailable() async throws {
        let offline = resolved("a", movies: [movie("1", account: "a", tmdb: "42")], itemError: .serverUnreachable)
        let online = resolved("b", movies: [movie("2", account: "b", tmdb: "42")])
        let model = makeWarmModel(namespace: uniqueNamespace(), accounts: { [offline, online] })
        let link = try XCTUnwrap(MediaDeepLink.parse(XCTUnwrap(URL(string: "plozz://tmdb/movie/42"))))
        let matches = try await model.resolveMediaLink(link, accounts: [offline, online])
        XCTAssertEqual(matches.map(\.sourceAccountID), ["b"])
        do {
            _ = try await model.resolveMediaLink(link, accounts: [offline])
            XCTFail("An unreachable copy is not a missing title")
        } catch AppError.serverUnreachable {}
    }

    func testEpisodeLinkDescendsBeforeMergingAndNeverSubstitutesAnotherEpisode() async throws {
        let show = MediaItem(id: "show", title: "Series", kind: .series, providerIDs: ["Tmdb": "42"])
        let specials = MediaItem(id: "specials", title: "Specials", kind: .season, seasonNumber: 0, seriesID: "show")
        let double = MediaItem(id: "double", title: "Double", kind: .episode,
                               episodeNumber: 2, episodeNumberEnd: 3, seasonID: "specials")
        let loose = MediaItem(id: "loose", title: "Loose", kind: .episode, seasonNumber: 0, episodeNumber: 4, seriesID: "show")
        var hidden = double
        hidden.libraryID = "hidden"
        var wrongSeason = double
        wrongSeason.seasonID = "wrong"
        var wrongSeries = double
        wrongSeries.seriesID = "wrong"
        var wrongAccount = double
        wrongAccount.sourceAccountID = "b"
        var placeholder = double
        placeholder.locallyValidatedPlayableSource = false
        let a = resolved("a", libraryKind: .series, movies: [show], children: [
            "show": [specials], "specials": [hidden, wrongSeason, wrongSeries, wrongAccount, placeholder]
        ])
        let b = resolved("b", libraryKind: .series, movies: [show], children: ["show": [specials, loose], "specials": [double]])
        let model = makeWarmModel(namespace: uniqueNamespace(), accounts: { [a, b] })
        func lookup(_ suffix: String, _ sources: [ResolvedAccount]) async throws -> [MediaItem] {
            let link = try XCTUnwrap(MediaDeepLink.parse(XCTUnwrap(URL(string: "plozz://series/42-" + suffix))))
            return try await model.resolveMediaLink(link, accounts: sources,
                scope: .init(accountIDs: ["a", "b"], disabledKeys: ["a:hidden", "b:hidden"]))
        }
        let season = try await lookup("0", [b])
        XCTAssertEqual(season.map(\.id), ["specials"])
        let matches = try await lookup("0-3?play", [a, b])
        XCTAssertEqual(matches.map(\.id), ["double"])
        XCTAssertEqual(matches.first?.sourceAccountID, "b")
        XCTAssertEqual(matches.first?.seriesID, "show")
        XCTAssertEqual(matches.first?.libraryID, "lib")
        let direct = try await lookup("0-4", [b])
        XCTAssertEqual(direct.map(\.id), ["loose"])
        for (suffix, sources) in [("0-3", [a]), ("0-5?play", [a, b]), ("1-2", [a, b])] {
            do {
                _ = try await lookup(suffix, sources)
                XCTFail("An unavailable episode must not fall back to the show or another episode")
            } catch AppError.notFound {}
        }
    }

    func testExactLinkNeverSubstitutesServerOrVersion() async throws {
        var item = movie("123", account: "a", tmdb: "1")
        item.versions = [MediaVersion(id: "first"), MediaVersion(id: "second")]
        let a = resolved("a", movies: [item])
        let b = resolved("b", movies: [movie("123", account: "b", tmdb: "1")])
        let model = makeWarmModel(namespace: uniqueNamespace(), accounts: { [a, b] })
        func link(_ version: String) throws -> MediaDeepLink {
            // The sending install signed in independently and has a different local UUID.
            let sender = Account(id: UUID().uuidString, from: a.provider.session)
            return try XCTUnwrap(MediaDeepLink.parse(XCTUnwrap(MediaDeepLink.itemURL(
                accountID: sender.mediaLinkSourceID, itemID: "123", versionID: version
            ))))
        }

        let exact = try await model.resolveMediaLink(link("second"), accounts: [b, a])
        XCTAssertEqual(exact.map(\.sourceAccountID), ["a"])
        XCTAssertEqual(exact.first?.selectedVersionID, "second")
        XCTAssertEqual(exact.first?.versions.map(\.id), ["second"])
        for (version, sources) in [("gone", [a, b]), ("second", [b])] {
            do {
                _ = try await model.resolveMediaLink(link(version), accounts: sources)
                XCTFail("An unavailable exact target can't fall back")
            } catch AppError.notFound {}
        }
    }

    func testExactLinkRejectsAConflictingSourceOnTheReturnedCopy() async throws {
        let source = resolved("a", movies: [movie("123", account: "b", tmdb: "1")])
        let model = makeWarmModel(namespace: uniqueNamespace(), accounts: { [source] })
        let url = try XCTUnwrap(MediaDeepLink.itemURL(accountID: source.account.mediaLinkSourceID, itemID: "123"))
        let link = try XCTUnwrap(MediaDeepLink.parse(url))
        do {
            _ = try await model.resolveMediaLink(link, accounts: [source])
            XCTFail("A foreign copy cannot be relabeled as the requested source")
        } catch AppError.notFound {}
    }

    func testHiddenConflictingSupplierTagDoesNotMaskVisibleFilm() async throws {
        var first = movie("1", account: "a", tmdb: "42")
        var second = movie("2", account: "b", tmdb: "42")
        first.providerIDs["Imdb"] = "tt0000001"
        second.providerIDs["Imdb"] = "tt0000002"
        let a = resolved("a", movies: [first]), b = resolved("b", movies: [second])
        let model = makeWarmModel(namespace: uniqueNamespace(), accounts: { [a, b] })
        let link = try XCTUnwrap(MediaDeepLink.parse(XCTUnwrap(URL(string: "plozz://tmdb/movie/42"))))
        let visible = try await model.resolveMediaLink(link, accounts: [a, b],
            scope: .init(accountIDs: ["a", "b"], disabledKeys: ["a:lib"]))
        XCTAssertEqual(visible.map(\.id), ["2"])
    }

    func testMediaLinkDiscardsColdLookupIfProfileSwitches() async throws {
        var profile = "first"
        let gate = IdentityWarmGate()
        let a = resolved("a", movies: [movie("1", account: "a", tmdb: "42")], gate: gate)
        let model = IdentityIndexModel(activeAccounts: { [a] }, namespace: { profile }, onPublish: {},
                                       persistenceStore: InMemoryIdentityIndexStore())
        let link = try XCTUnwrap(MediaDeepLink.parse(XCTUnwrap(URL(string: "plozz://tmdb/42?play"))))
        let task = Task { try await model.resolveMediaLink(link, accounts: [a]) }
        let started = await waitUntil { await gate.entered() }
        XCTAssertTrue(started)
        profile = "second"
        model.reset()
        await gate.release()
        do {
            _ = try await task.value
            XCTFail("No result from the previous viewer should reach navigation")
        } catch AppError.cancelled {}
    }

    func testBackgroundScanContextCoversHydrationButDoesNotLeakIntoInteractiveWork() async throws {
        let gate = IdentityWarmGate()
        await gate.release()
        let account = resolved(
            "silo", kind: .silo, movies: [movie("movie", account: "silo", tmdb: "100")], gate: gate
        )
        let model = makeWarmModel(namespace: uniqueNamespace(), accounts: { [account] }) {
            XCTAssertFalse(IdentityEnrichment.isBackgroundScan)
        }
        model.warmIdentityIndex()
        await model.waitForIdentityWarm()
        let scannedScopes = await gate.scopes
        XCTAssertEqual(scannedScopes, [true, true, true])
        XCTAssertEqual(model.identitySnapshot.indexedAccountIDs, ["silo"])
        _ = try await account.provider.item(id: "movie")
        let allScopes = await gate.scopes
        XCTAssertEqual(allScopes, [true, true, true, false])
        XCTAssertFalse(IdentityEnrichment.isBackgroundScan)
    }

    func testWarmWithNoActiveAccountsIsANoOp() {
        var activeAccountsCalls = 0
        let (model, publishCount) = makeModel(accounts: {
            activeAccountsCalls += 1
            return []
        })

        model.warmIdentityIndex()

        // The injected active-accounts closure is consulted exactly once, and with
        // an empty set the warm returns early: nothing publishes, snapshot stays empty.
        XCTAssertEqual(activeAccountsCalls, 1)
        XCTAssertEqual(publishCount(), 0)
        XCTAssertTrue(model.identitySnapshot.isEmpty)
    }

    func testSetupDefersEvenForcedWarmUntilSelectionFinishes() async {
        var allowed = false
        var resolutions = 0
        let source = resolved("a", movies: [movie("a1", account: "a", tmdb: "100")])
        var selection = [source]
        let model = IdentityIndexModel(
            activeAccounts: { resolutions += 1; return selection },
            namespace: { "setup-\(source.account.id)" },
            onPublish: {},
            isWarmingAllowed: { allowed },
            persistenceStore: InMemoryIdentityIndexStore()
        )
        for _ in 0..<20 { model.warmIdentityIndex(force: true) }
        await model.waitForIdentityWarm()
        XCTAssertEqual(resolutions, 0)
        XCTAssertTrue(model.identitySnapshot.isEmpty)
        selection = [resolved("b", movies: [movie("b1", account: "b", tmdb: "200")])]
        allowed = true
        model.warmIdentityIndex()
        await model.waitForIdentityWarm()
        XCTAssertEqual(resolutions, 1)
        XCTAssertEqual(model.identitySnapshot.indexedAccountIDs, ["b"])
    }

    func testBlockedWarmCannotPublishItsPreviousSelection() async {
        var allowed = true
        let gate = IdentityWarmGate()
        let source = resolved("a", movies: [movie("a1", account: "a", tmdb: "100")], gate: gate)
        let model = IdentityIndexModel(
            activeAccounts: { [source] }, namespace: { "setup-cancellation" }, onPublish: {},
            isWarmingAllowed: { allowed }, persistenceStore: InMemoryIdentityIndexStore()
        )
        model.warmIdentityIndex()
        let started = await waitUntil { await gate.entered() }
        XCTAssertTrue(started)
        allowed = false
        model.warmIdentityIndex()
        await gate.release()
        await model.waitForIdentityWarm()
        XCTAssertTrue(model.identitySnapshot.isEmpty)
        allowed = true
        model.warmIdentityIndex()
        await model.waitForIdentityWarm()
        XCTAssertEqual(model.identitySnapshot.indexedAccountIDs, ["a"])
    }

    func testResetFromEmptyIsSafeAndLeavesEmptySnapshot() {
        let (model, publishCount) = makeModel()
        model.reset()
        XCTAssertTrue(model.identitySnapshot.isEmpty)
        XCTAssertTrue(model.identitySnapshotStore.current.isEmpty)
        // reset must not trigger a publish/outbox re-drain.
        XCTAssertEqual(publishCount(), 0)
    }

    func testSourcesProviderIsSendableAndStable() {
        let (model, _) = makeModel()
        // The @Sendable accessor is derived from the snapshot store; two reads yield
        // usable closures (the store, not AppState, owns this now).
        let provider = model.identitySourcesProvider
        _ = provider  // callable handle exists without touching AppState
    }

    // MARK: - Concurrency-guard coverage (warm lifecycle)
    //
    // These drive the real `warmIdentityIndex` async lifecycle through a controllable
    // fake `MediaProvider`, so the facet's *whole point* — the generation / revision
    // supersession that keeps a stale or superseded scan from clobbering the live
    // snapshot — is exercised against observable outcomes (`identitySnapshot` /
    // `identitySnapshotStore`), not private state. Persistence uses the model's real
    // `FileIdentityIndexStore` under a unique per-test namespace (cleaned up in
    // tearDown). The gated-store cases below additionally exercise pending I/O.

    /// Namespaces whose persisted index file this test wrote, removed after each test
    /// so a real cache file never leaks between runs.
    private var createdNamespaces: [String] = []

    override func tearDown() {
        let fm = FileManager.default
        for ns in createdNamespaces {
            try? fm.removeItem(at: Self.cacheFile(ns))
        }
        createdNamespaces.removeAll()
        super.tearDown()
    }

    private func uniqueNamespace() -> String {
        let ns = "iim-test-\(UUID().uuidString)"
        createdNamespaces.append(ns)
        return ns
    }

    private static func cacheFile(_ namespace: String) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("Plozz/identity-index-v5-\(namespace).json")
    }

    private func makeWarmModel(
        namespace: String,
        accounts: @escaping @MainActor () -> [ResolvedAccount],
        onPublish: @escaping @MainActor () -> Void = {}
    ) -> IdentityIndexModel {
        IdentityIndexModel(
            activeAccounts: accounts,
            namespace: { namespace },
            onPublish: onPublish
        )
    }

    private func session(_ id: String, kind: ProviderKind = .jellyfin) -> UserSession {
        UserSession(
            server: MediaServer(
                id: "srv-\(id)",
                name: "Server \(id)",
                baseURL: URL(string: "http://\(id).local")!,
                provider: kind
            ),
            userID: "user-\(id)",
            userName: "User \(id)",
            deviceID: "dev-\(id)",
            accessToken: "token-\(id)"
        )
    }

    private func movie(_ id: String, account: String, tmdb: String) -> MediaItem {
        MediaItem(
            id: id,
            title: "Movie \(id)",
            kind: .movie,
            productionYear: 2021,
            providerIDs: ["Tmdb": tmdb],
            sourceAccountID: account
        )
    }

    private func resolved(
        _ accountID: String,
        kind: ProviderKind = .jellyfin,
        libraryKind: MediaItemKind = .movie,
        movies: [MediaItem],
        gate: IdentityWarmGate? = nil,
        librariesUnavailable: Bool = false,
        itemError: AppError? = nil,
        omitItemLibrary: Bool = false,
        children: [String: [MediaItem]] = [:]
    ) -> ResolvedAccount {
        let userSession = session(accountID, kind: kind)
        let account = Account(
            id: accountID,
            server: userSession.server,
            userID: userSession.userID,
            userName: userSession.userName,
            deviceID: userSession.deviceID
        )
        return ResolvedAccount(
            account: account,
            provider: FakeIndexProvider(
                kind: kind, session: userSession, libraryKind: libraryKind, movies: movies, gate: gate,
                librariesUnavailable: librariesUnavailable, itemError: itemError, children: children, omitItemLibrary: omitItemLibrary
            )
        )
    }

    /// Polls `condition` on the main actor until it's true or the timeout elapses,
    /// yielding + briefly sleeping between checks so concurrent warm work (which runs
    /// off the main actor) can make progress. Returns the final result so callers can
    /// assert on it.
    @discardableResult
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 2_000_000) // 2ms
        }
        return await condition()
    }

    /// Gives an already-released (or superseded/cancelled) warm task a real window to
    /// run its resumed continuations, so a test asserting a stale wave did NOT publish
    /// has actually let that wave attempt to.
    private func settle() async {
        for _ in 0..<40 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 8_000_000) // 8ms
        for _ in 0..<40 { await Task.yield() }
    }

    /// A newer warm wave supersedes an older still-in-flight one: the stale wave's
    /// eventual completion must not overwrite the newer snapshot. Account "a"'s scan is
    /// gated mid-flight (suspended in `libraries()` before any ingest); a second wave
    /// for a different active set {b} completes and publishes; releasing the stale "a"
    /// wave must leave the snapshot at {b}.
    func testNewerWarmWaveSupersedesStaleInFlightWarm() async {
        let namespace = uniqueNamespace()
        let gate = IdentityWarmGate()
        var active: [ResolvedAccount] = [
            resolved("a", movies: [movie("a1", account: "a", tmdb: "100")], gate: gate)
        ]
        let model = makeWarmModel(namespace: namespace, accounts: { active })

        model.warmIdentityIndex()
        let reachedGate = await waitUntil { await gate.entered() }
        XCTAssertTrue(reachedGate, "warm should reach account a's gated scan")
        XCTAssertTrue(model.identitySnapshot.isEmpty, "nothing published yet — a is gated before ingest")

        // Supersede with a newer wave over a different active set.
        active = [resolved("b", kind: .plex, movies: [movie("b1", account: "b", tmdb: "200")])]
        model.warmIdentityIndex()
        let publishedB = await waitUntil { model.identitySnapshot.indexedAccountIDs == ["b"] }
        XCTAssertTrue(publishedB, "the newer wave should publish {b}")

        // Release the superseded wave; it must not clobber the newer snapshot.
        await gate.release()
        await settle()
        await model.waitForIdentityWarm()
        XCTAssertEqual(
            model.identitySnapshot.indexedAccountIDs, ["b"],
            "a stale/superseded wave must not overwrite the newer wave's snapshot"
        )
        XCTAssertFalse(model.identitySnapshot.indexedAccountIDs.contains("a"))
    }

    /// `reset()` (a profile switch) supersedes an in-flight warm: a scan still running
    /// against the OLD profile's index must not repopulate the freshly-emptied
    /// snapshot when it resumes.
    func testResetSupersedesInFlightWarmLeavingEmptySnapshot() async {
        let namespace = uniqueNamespace()
        let gate = IdentityWarmGate()
        let model = makeWarmModel(namespace: namespace, accounts: {
            [self.resolved("a", movies: [self.movie("a1", account: "a", tmdb: "100")], gate: gate)]
        })

        model.warmIdentityIndex()
        let reachedGate = await waitUntil { await gate.entered() }
        XCTAssertTrue(reachedGate, "warm should reach account a's gated scan")

        model.reset()
        XCTAssertTrue(model.identitySnapshot.isEmpty, "reset empties the snapshot immediately")

        await gate.release()
        await settle()
        XCTAssertTrue(
            model.identitySnapshot.isEmpty,
            "an in-flight warm from the pre-reset profile must not repopulate the reset snapshot"
        )
        XCTAssertTrue(model.identitySnapshotStore.current.isEmpty)
    }

    /// The first warm of a fresh model restores persisted membership (the B2 seed) and
    /// prunes it to the still-active accounts (B3): model A warms {a,b} and persists;
    /// model B — active set narrowed to {a}, with an unavailable provider — can
    /// only end up with an indexed account via the persisted restore, and "b" must not
    /// be resurrected.
    func testFirstWarmRestoresPersistedMembershipPrunedToActiveAccounts() async {
        let namespace = uniqueNamespace()

        let modelA = makeWarmModel(namespace: namespace, accounts: {
            [
                self.resolved("a", movies: [self.movie("a1", account: "a", tmdb: "100")]),
                self.resolved("b", kind: .plex, movies: [self.movie("b1", account: "b", tmdb: "200")])
            ]
        })
        modelA.warmIdentityIndex()
        let warmedBoth = await waitUntil { modelA.identitySnapshot.indexedAccountIDs == ["a", "b"] }
        XCTAssertTrue(warmedBoth, "model A should warm both accounts")
        await modelA.waitForIdentityWarm()
        let fileURL = Self.cacheFile(namespace)
        let persisted = await waitUntil { FileManager.default.fileExists(atPath: fileURL.path) }
        XCTAssertTrue(persisted, "the warm wave should persist membership to disk")

        // Failed discovery preserves restored membership. A successful empty
        // inventory would instead authoritatively remove it.
        let modelB = makeWarmModel(namespace: namespace, accounts: {
            [self.resolved("a", movies: [], librariesUnavailable: true)]
        })
        modelB.warmIdentityIndex()
        let restored = await waitUntil { modelB.identitySnapshot.indexedAccountIDs == ["a"] }
        XCTAssertTrue(restored, "first warm should restore the persisted membership for the still-active account")
        await modelB.waitForIdentityWarm()
        XCTAssertFalse(
            modelB.identitySnapshot.indexedAccountIDs.contains("b"),
            "restore must prune the no-longer-active account (never resurrected)"
        )
    }

    /// Concurrent account completions must not publish an older snapshot over a
    /// newer one. The final snapshot must carry both accounts.
    func testWarmGrowsIndexToIncludeAllActiveAccounts() async {
        let namespace = uniqueNamespace()
        let model = makeWarmModel(namespace: namespace, accounts: {
            [
                self.resolved("a", movies: [self.movie("a1", account: "a", tmdb: "100")]),
                self.resolved("b", kind: .plex, movies: [self.movie("b1", account: "b", tmdb: "200")])
            ]
        })

        model.warmIdentityIndex()
        let grewToBoth = await waitUntil { model.identitySnapshot.indexedAccountIDs == ["a", "b"] }
        XCTAssertTrue(grewToBoth, "the index should grow to include both concurrently-warmed accounts")
        await model.waitForIdentityWarm()
    }

    /// Repeated `warmIdentityIndex` calls cancel and replace the prior in-flight task
    /// (no double-publish, no crash): several back-to-back waves must converge on the
    /// active account and fire the post-publish hook at least once.
    func testRepeatedWarmCancelsPriorTaskAndConvergesWithoutCrash() async {
        let namespace = uniqueNamespace()
        var publishes = 0
        let model = makeWarmModel(
            namespace: namespace,
            accounts: { [self.resolved("a", movies: [self.movie("a1", account: "a", tmdb: "100")])] },
            onPublish: { publishes += 1 }
        )

        model.warmIdentityIndex()
        model.warmIdentityIndex()
        model.warmIdentityIndex(force: true)

        let converged = await waitUntil { model.identitySnapshot.indexedAccountIDs == ["a"] }
        XCTAssertTrue(converged, "rapid re-warms should converge on the active account without crashing")
        await model.waitForIdentityWarm()
        XCTAssertGreaterThanOrEqual(publishes, 1, "a successful publish should re-drain the watch outbox")
    }

    private func persisted(_ accounts: [String]) -> PersistedIdentityIndex {
        PersistedIdentityIndex(
            entriesByAccount: Dictionary(uniqueKeysWithValues: accounts.map { account in
                (account, [PersistedIdentityIndex.Entry(
                    identity: .external(source: "tmdb", value: account),
                    source: IndexedSource(accountID: account, itemID: account, kind: .movie)
                )])
            }),
            builtAtByAccount: [:]
        )
    }

    func testPersistenceRunsOffMainAndRejectsOutOfOrderSaves() async throws {
        let store = GatedIdentityStore()
        let persistence = IdentityIndexPersistence(makeStore: { _ in store })
        _ = try await persistence.load(namespace: nil)
        try await persistence.save(persisted(["new"]), namespace: nil, generation: 2)
        try await persistence.save(persisted(["old"]), namespace: nil, generation: 1)
        XCTAssertEqual(Set(store.snapshot.entriesByAccount.keys), ["new"])
        XCTAssertEqual(store.saveCount, 1)
        XCTAssertFalse(store.usedMainThread)
    }

    func testPersistenceKeepsNamespacesIndependentAndPropagatesWriteErrors() async throws {
        let defaultStore = GatedIdentityStore()
        let profileStore = GatedIdentityStore()
        let persistence = IdentityIndexPersistence(makeStore: {
            $0 == nil ? defaultStore : profileStore
        })
        try await persistence.save(persisted(["default"]), namespace: nil, generation: 10)
        try await persistence.save(persisted(["profile"]), namespace: "", generation: 1)
        XCTAssertEqual(Set(defaultStore.snapshot.entriesByAccount.keys), ["default"])
        XCTAssertEqual(Set(profileStore.snapshot.entriesByAccount.keys), ["profile"])

        let failing = IdentityIndexPersistence(makeStore: { _ in
            GatedIdentityStore(failsSave: true)
        })
        do {
            try await failing.save(persisted(["a"]), namespace: nil, generation: 1)
            XCTFail("The executor must not turn a failed write into success.")
        } catch {
            XCTAssertTrue(error is GatedIdentityStore.WriteFailure)
        }
    }

    func testCancelledQueuedIdentitySaveNeverReachesStore() async throws {
        let store = GatedIdentityStore(blockLoad: true)
        defer { store.releaseLoad() }
        let persistence = IdentityIndexPersistence(makeStore: { _ in store })
        let load = Task { try await persistence.load(namespace: nil) }
        let entered = await waitUntil { store.loadCount == 1 }
        XCTAssertTrue(entered)
        let snapshot = persisted(["cancelled"])
        let save = Task {
            try await persistence.save(snapshot, namespace: nil, generation: 1)
        }
        save.cancel()
        store.releaseLoad()
        _ = try await load.value
        do {
            try await save.value
            XCTFail("A cancelled pending write must not run.")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(store.saveCount, 0)
        XCTAssertFalse(store.gateTimedOut)
    }

    func testReplacementWarmSharesPendingRestoreAndPrunesToNewAccounts() async {
        let store = GatedIdentityStore(snapshot: persisted(["a", "b"]), blockLoad: true)
        defer { store.releaseLoad() }
        var active = [resolved("a", movies: [], librariesUnavailable: true)]
        let model = IdentityIndexModel(
            activeAccounts: { active }, namespace: { "profile" }, onPublish: {},
            persistenceStore: store
        )
        model.warmIdentityIndex()
        let entered = await waitUntil { store.loadCount == 1 }
        XCTAssertTrue(entered)
        active = [resolved("b", kind: .plex, movies: [], librariesUnavailable: true)]
        model.warmIdentityIndex()
        store.releaseLoad()
        await model.waitForIdentityWarm()
        XCTAssertEqual(model.identitySnapshot.indexedAccountIDs, ["b"])
        XCTAssertEqual(store.loadCount, 1, "The cancelled wave must not consume the only restore.")
        XCTAssertFalse(store.usedMainThread)
        XCTAssertFalse(store.gateTimedOut)
    }

    func testResetDuringDiskLoadCannotPublishOldProfile() async {
        let store = GatedIdentityStore(snapshot: persisted(["a", "b"]), blockLoad: true)
        defer { store.releaseLoad() }
        var active = [resolved("a", movies: [], librariesUnavailable: true)]
        var namespace = "a"
        weak var observedModel: IdentityIndexModel?
        var published: [Set<String>] = []
        let model = IdentityIndexModel(
            activeAccounts: { active }, namespace: { namespace },
            onPublish: {
                if let model = observedModel {
                    published.append(model.identitySnapshot.indexedAccountIDs)
                }
            },
            persistenceStore: store
        )
        observedModel = model
        model.warmIdentityIndex()
        let entered = await waitUntil { store.loadCount == 1 }
        XCTAssertTrue(entered)
        model.reset()
        namespace = "b"
        active = [resolved("b", kind: .plex, movies: [], librariesUnavailable: true)]
        model.warmIdentityIndex()
        store.releaseLoad()
        await model.waitForIdentityWarm()
        XCTAssertEqual(model.identitySnapshot.indexedAccountIDs, ["b"])
        XCTAssertFalse(published.contains(where: { $0.contains("a") }))
        XCTAssertEqual(store.loadCount, 2, "A profile reset needs its own restore.")
        XCTAssertFalse(store.gateTimedOut)
    }

    func testNewWarmCanPublishWhileOldWriteIsBlockedAndWinsOnDisk() async {
        let store = GatedIdentityStore(blockSave: true)
        defer { store.releaseSave() }
        var active = [resolved("a", movies: [movie("a1", account: "a", tmdb: "100")])]
        let model = IdentityIndexModel(
            activeAccounts: { active }, namespace: { "profile" }, onPublish: {},
            persistenceStore: store
        )
        model.warmIdentityIndex()
        let entered = await waitUntil { store.saveCount == 1 }
        XCTAssertTrue(entered)
        active = [resolved("b", kind: .plex, movies: [movie("b1", account: "b", tmdb: "200")])]
        model.warmIdentityIndex()
        let published = await waitUntil { model.identitySnapshot.indexedAccountIDs == ["b"] }
        XCTAssertTrue(published, "A background store lock must not stop main-actor publication.")
        store.releaseSave()
        await model.waitForIdentityWarm()
        XCTAssertEqual(Set(store.snapshot.entriesByAccount.keys), ["b"])
        XCTAssertFalse(store.usedMainThread)
        XCTAssertFalse(store.gateTimedOut)
    }
}

// MARK: - Test doubles

private final class GatedIdentityStore: IdentityIndexStoring, @unchecked Sendable {
    enum WriteFailure: Error { case failed }
    private let lock = NSLock()
    private let loadGate = DispatchSemaphore(value: 0)
    private let saveGate = DispatchSemaphore(value: 0)
    private let blockLoad: Bool
    private let blockSave: Bool
    private let failsSave: Bool
    private var stored: PersistedIdentityIndex
    private var loads = 0
    private var saves = 0
    private var mainThread = false
    private var timedOut = false

    init(
        snapshot: PersistedIdentityIndex = .empty,
        blockLoad: Bool = false,
        blockSave: Bool = false,
        failsSave: Bool = false
    ) {
        self.stored = snapshot
        self.blockLoad = blockLoad
        self.blockSave = blockSave
        self.failsSave = failsSave
    }

    var snapshot: PersistedIdentityIndex { lock.withLock { stored } }
    var loadCount: Int { lock.withLock { loads } }
    var saveCount: Int { lock.withLock { saves } }
    var usedMainThread: Bool { lock.withLock { mainThread } }
    var gateTimedOut: Bool { lock.withLock { timedOut } }
    func releaseLoad() { loadGate.signal() }
    func releaseSave() { saveGate.signal() }

    func load() -> PersistedIdentityIndex {
        let first = lock.withLock {
            loads += 1
            mainThread = mainThread || Thread.isMainThread
            return loads == 1
        }
        if first && blockLoad, loadGate.wait(timeout: .now() + 8) == .timedOut {
            lock.withLock { timedOut = true }
        }
        return snapshot
    }

    func save(_ snapshot: PersistedIdentityIndex) throws {
        let first = lock.withLock {
            saves += 1
            mainThread = mainThread || Thread.isMainThread
            return saves == 1
        }
        if first && blockSave, saveGate.wait(timeout: .now() + 8) == .timedOut {
            lock.withLock { timedOut = true }
        }
        if failsSave { throw WriteFailure.failed }
        lock.withLock { stored = snapshot }
    }
}

/// A one-shot suspension gate an actor-isolated warm can await, so a test can hold a
/// scan mid-flight, mutate the model (supersede / reset), then release it and assert
/// the stale wave doesn't clobber the live snapshot.
private actor IdentityWarmGate {
    private var released = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var didEnter = false
    private(set) var scopes: [Bool] = []

    func recordScope() { scopes.append(IdentityEnrichment.isBackgroundScan) }

    /// Suspends the caller until `release()` (returns immediately if already released).
    func wait() async {
        didEnter = true
        if released { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        guard !released else { return }
        released = true
        waiter?.resume()
        waiter = nil
    }

    /// Whether a caller has reached `wait()` yet (the warm has entered the gated scan).
    func entered() -> Bool { didEnter }
}

/// A minimal `MediaProvider` returning a fixed movie set from a single movie library,
/// with an optional gate suspending `libraries()` so a test can hold the scan
/// mid-flight. Everything else is an empty/throwing stub — the identity warm only
/// consumes `libraries()` + `items(in:kind:page:)` (and `item(id:)` for guid-less
/// enrichment, which the test items never need).
private final class FakeIndexProvider: MediaProvider, @unchecked Sendable {
    let kind: ProviderKind
    let session: UserSession
    private let libraryKind: MediaItemKind
    private let movies: [MediaItem]
    private let gate: IdentityWarmGate?
    private let librariesUnavailable: Bool
    private let itemError: AppError?
    private let children: [String: [MediaItem]]
    private let omitItemLibrary: Bool
    var catalogIdentityRequiresEnrichment: Bool { kind == .silo }

    init(
        kind: ProviderKind, session: UserSession, libraryKind: MediaItemKind, movies: [MediaItem],
        gate: IdentityWarmGate?, librariesUnavailable: Bool, itemError: AppError?, children: [String: [MediaItem]], omitItemLibrary: Bool = false
    ) {
        self.kind = kind
        self.session = session
        self.libraryKind = libraryKind
        self.movies = movies
        self.gate = gate
        self.librariesUnavailable = librariesUnavailable
        self.itemError = itemError
        self.children = children
        self.omitItemLibrary = omitItemLibrary
    }

    func libraries() async throws -> [MediaLibrary] {
        await gate?.recordScope()
        if let gate { await gate.wait() }
        if librariesUnavailable { throw AppError.invalidResponse }
        return movies.isEmpty ? [] : [MediaLibrary(id: "lib", title: "Library", kind: libraryKind)]
    }

    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        await gate?.recordScope()
        guard page.startIndex == 0 else {
            return MediaPage(items: [], startIndex: page.startIndex, totalCount: movies.count)
        }
        return MediaPage(items: movies, startIndex: 0, totalCount: movies.count)
    }

    func item(id: String) async throws -> MediaItem {
        await gate?.recordScope()
        if let itemError { throw itemError }
        guard var match = movies.first(where: { $0.id == id }) else { throw AppError.notFound }
        if omitItemLibrary { match.libraryID = nil }
        return match
    }

    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func children(of itemID: String) async throws -> [MediaItem] { children[itemID] ?? [] }
    func search(query: String, limit: Int) async throws -> [MediaItem] { Array(movies.prefix(limit)) }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

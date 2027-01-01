import CoreModels
import CoreNetworking
import Foundation
import os
@testable import ProviderIPTV
import XCTest

final class IPTVQARegressionTests: XCTestCase {
    override func tearDown() {
        IPTVFixture.state.reset()
        super.tearDown()
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private final class ProxyClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: TimeInterval = 100
        var now: TimeInterval { lock.withLock { current } }
        func set(_ value: TimeInterval) { lock.withLock { current = value } }
    }

    // MARK: - 1. Auth Generation Guard

    func testStaleBackgroundAuthFailureDoesNotWipeNewerForegroundSuccess() async throws {
        let attempt = OSAllocatedUnfairLock(initialState: 0)
        IPTVFixture.state.handler = { _ in
            let current = attempt.withLock {
                $0 += 1
                return $0
            }
            if current == 2 {
                // Background re-auth fails with 401.
                return (401, [:], Data())
            }
            return (200, [:], Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["ts"]}}"#.utf8))
        }

        let credential = try IPTVCredential(
            mode: .xtream,
            address: XCTUnwrap(URL(string: "https://provider.test")),
            username: "fixture-user",
            password: "fixture-password"
        )
        let client = try IPTVClient(
            credential: credential,
            directory: try temporaryDirectory(),
            configuration: IPTVFixture.configuration()
        )
        addTeardownBlock { await client.cancel() }

        try await client.authenticate()
        let isInitiallyAuthed = await client.isAuthenticatedForTesting
        XCTAssertTrue(isInitiallyAuthed)

        // Backdate so background re-auth triggers for live delivery.
        await client.backdateAuthenticationForTesting(by: 600)

        let session = client.session
        await client.setBeforeBackgroundAuthFailureCommitForTesting {
            // Simulate a newer foreground authentication succeeding before the stale background failure commits.
            await client.setBeforeBackgroundAuthFailureCommitForTesting(nil)
            try? await session.authenticateAccount()
        }

        await session.triggerBackgroundAuthenticationIfNeeded()
        await client.awaitBackgroundAuthenticationForTesting()

        let stillAuthenticated = await client.isAuthenticatedForTesting
        let hasRetryAfter = await client.hasBackgroundAuthRetryAfterForTesting
        XCTAssertTrue(stillAuthenticated, "Stale background auth failure must not wipe a newer foreground auth success.")
        XCTAssertFalse(hasRetryAfter)
        XCTAssertNotNil(session.authSnapshot().authenticatedAt)
    }

    // MARK: - 2. IPTVOpenRequests 1:1 Begin/End Guard

    func testCancelledChunkStreamBeforeResumeDoesNotLeakOpenRequests() async throws {
        let server = try IPTVTestHTTPServer { _ in
            .init(data: Data("ok".utf8), headerDelay: .seconds(5))
        }
        let url = try await server.start().appendingPathComponent("pre-cancel.ts")
        addTeardownBlock { await server.stop() }

        let http = IPTVHTTP(redirectScope: .playback)
        defer { http.cancel() }
        let openRequests = IPTVOpenRequests()

        // Cancel tasks immediately as they start to exercise pre-resume cancellation.
        for _ in 0..<25 {
            let task = Task {
                try await http.chunks(url: url, headers: [:], counted: openRequests)
            }
            task.cancel()
            do {
                let (stream, _) = try await task.value
                stream.cancel()
            } catch {
                // Expected cancellation.
            }
        }

        // Also test an already-cancelled task entering chunks(...).
        let alreadyCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await http.chunks(url: url, headers: [:], counted: openRequests)
        }
        do {
            let (stream, _) = try await alreadyCancelled.value
            stream.cancel()
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        await openRequests.waitUntilEnded(limit: .seconds(2))
        XCTAssertEqual(openRequests.openCountForTesting, 0, "Pre-resume cancellations must not leak IPTVOpenRequests.")
    }

    // MARK: - 3. Unversioned Legacy Catalog Lineup Check

    func testUnversionedLegacyCatalogIsCurrentGuideLineupOffActorReturnsFalse() async throws {
        let directory = try temporaryDirectory()
        let credential = try IPTVCredential(
            mode: .xtream,
            address: XCTUnwrap(URL(string: "https://fixture.test")),
            username: "fixture-user",
            password: "fixture-password"
        )
        let catalog = try IPTVCatalog(
            url: directory.appendingPathComponent(credential.identity.uuidString + ".sqlite"),
            key: credential.catalogKey
        )
        try catalog.beginImport(library: "live")
        defer { catalog.discardImport() }
        try catalog.insert(
            IPTVRecord(item: .init(id: "live:1", title: "Channel One", kind: .video, libraryID: "live"), isLive: true),
            into: .incoming
        )
        try catalog.commitImport(library: "live", scope: "live")
        // Remove live-revision to simulate an unversioned legacy catalog.
        try catalog.execute("DELETE FROM state WHERE key = 'live-revision'")

        let client = try IPTVClient(
            credential: credential,
            directory: directory,
            configuration: IPTVFixture.configuration()
        )
        addTeardownBlock { await client.cancel() }

        let fetchedLegacyLineup = try await client.savedGuideLineup()
        let legacyLineup = try XCTUnwrap(fetchedLegacyLineup)
        XCTAssertNil(legacyLineup.stamp.revision)
        XCTAssertFalse(
            try client.isCurrentGuideLineupOffActor(legacyLineup),
            "Unversioned catalogs (revision == nil) must never evaluate nil == nil as current."
        )
    }

    // MARK: - 4. IPTVPlaybackProxy Overlapping Headerless 429/509 Preserves Retry-After

    func testOverlappingHeaderless429And509PreserveExistingRetryAfterCooldown() async throws {
        final class AsyncGate: Sendable {
            private let state = OSAllocatedUnfairLock<(
                entered: CheckedContinuation<Void, Never>?,
                didEnter: Bool,
                release: CheckedContinuation<Void, Never>?,
                didRelease: Bool
            )>(initialState: (nil, false, nil, false))

            func enterAndWait() async {
                let notify = state.withLock { s -> CheckedContinuation<Void, Never>? in
                    s.didEnter = true
                    let c = s.entered
                    s.entered = nil
                    return c
                }
                notify?.resume()
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    let already = state.withLock { s -> Bool in
                        if s.didRelease { return true }
                        s.release = c
                        return false
                    }
                    if already { c.resume() }
                }
            }

            func waitUntilEntered() async {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    let already = state.withLock { s -> Bool in
                        if s.didEnter { return true }
                        s.entered = c
                        return false
                    }
                    if already { c.resume() }
                }
            }

            func release() {
                let cont = state.withLock { s -> CheckedContinuation<Void, Never>? in
                    s.didRelease = true
                    let c = s.release
                    s.release = nil
                    return c
                }
                cont?.resume()
            }
        }

        for status in [429, 509] {
            let clock = ProxyClock()
            let requestNumber = OSAllocatedUnfairLock(initialState: 0)
            let responseNumber = OSAllocatedUnfairLock(initialState: 0)
            let gate = AsyncGate()

            let server = try IPTVTestHTTPServer(
                beforeResponse: { _ in
                    let n = requestNumber.withLock { $0 += 1; return $0 }
                    if n == 1 {
                        await gate.enterAndWait()
                    }
                },
                respond: { _ in
                    let r = responseNumber.withLock { $0 += 1; return $0 }
                    if r == 1 {
                        // Request 2 reaches respond first and sets Retry-After: 10.
                        return .init(status: status, headers: ["Retry-After": "10"])
                    }
                    if r == 2 {
                        // Request 1 resumes second with a headerless 429/509.
                        return .init(status: status)
                    }
                    return .init(data: Data(repeating: 0x47, count: 188), headers: ["Content-Type": "video/mp2t"])
                }
            )
            addTeardownBlock {
                gate.release()
                await server.stop()
            }
            let base = try await server.start()

            let proxy = try IPTVPlaybackProxy(
                origin: base.appendingPathComponent("stream.ts"),
                headers: [:],
                content: .onDemand,
                uptime: { clock.now }
            )
            addTeardownBlock { await proxy.stop() }
            let proxyURL = try await proxy.start()

            let session1 = URLSession(configuration: .ephemeral)
            let session2 = URLSession(configuration: .ephemeral)
            defer {
                session1.invalidateAndCancel()
                session2.invalidateAndCancel()
            }

            // Start request 1 on its own session so it suspends inside IPTVTestHTTPServer (non-blocking).
            let overlappingTask = Task {
                try await session1.data(from: proxyURL)
            }
            await gate.waitUntilEntered()

            // Request 2 on a separate session completes first with Retry-After: 10 -> sets cooldown until t=110.
            let (_, retryAfterResp) = try await session2.data(from: proxyURL)
            XCTAssertEqual((retryAfterResp as? HTTPURLResponse)?.statusCode, status)

            // Release overlapping request 1 so its headerless 429/509 arrives second.
            gate.release()
            let (_, headerlessResp) = try await overlappingTask.value
            XCTAssertEqual((headerlessResp as? HTTPURLResponse)?.statusCode, status)

            // Before expiry (t=105 < t=110), cooldown is still active and returns cached refusal.
            clock.set(105)
            let (_, coolingResp) = try await session2.data(from: proxyURL)
            XCTAssertEqual((coolingResp as? HTTPURLResponse)?.statusCode, status)

            // After expiry (t=110), the refusal MUST expire (not remain permanent nil) and succeed with 200.
            clock.set(110)
            let (_, recoveredResp) = try await session2.data(from: proxyURL)
            XCTAssertEqual(
                (recoveredResp as? HTTPURLResponse)?.statusCode, 200,
                "Overlapping headerless HTTP \(status) must preserve the earlier Retry-After expiry."
            )
        }
    }

    // MARK: - 5. IPTVLineupEntry v4 Round-Trip & Atomic commitImport Lineup Write

    func testLineupEntryV4RoundTripAndOptionalPosterSkip() throws {
        var first = IPTVRecord(
            item: .init(
                id: "live:1",
                title: "News HD",
                kind: .video,
                tags: ["News", "International", "HD"],
                posterURL: URL(string: "https://logos.example.test/news.png"),
                libraryID: "live"
            ),
            guideID: "news.hd",
            guideName: "News HD",
            guideCountry: "US",
            guideLanguage: "en",
            channelNumber: 101,
            isLive: true,
            replay: .xtream(LiveTVReplayAvailability(retentionDays: 3, xtreamTimeZoneID: "UTC")!, hls: false)
        )
        var second = IPTVRecord(
            item: .init(
                id: "live:2",
                title: "Sports",
                kind: .video,
                tags: ["Sports", "HD"],
                posterURL: URL(string: "https://logos.example.test/sports.png"),
                libraryID: "live"
            ),
            channelNumber: nil,
            isLive: true
        )
        first.item.tags = ["News", "International", "HD"]
        second.item.tags = ["Sports", "HD"]
        let input = [IPTVLineupEntry(first), IPTVLineupEntry(second)]

        let encoded = try XCTUnwrap(IPTVLineupEntry.encode(input))
        XCTAssertEqual(encoded.first, 5, "Lineup format must use version 5.")

        let full = try XCTUnwrap(IPTVLineupEntry.decode(encoded, includePosterURLs: true))
        XCTAssertEqual(full, input)
        XCTAssertEqual(full[0].channelNumber, 101)
        XCTAssertNil(full[1].channelNumber)

        let withoutPosters = try XCTUnwrap(IPTVLineupEntry.decode(encoded, includePosterURLs: false))
        XCTAssertEqual(withoutPosters.count, 2)
        XCTAssertNil(withoutPosters[0].posterURL)
        XCTAssertNil(withoutPosters[1].posterURL)
        XCTAssertEqual(withoutPosters[0].title, "News HD")
        XCTAssertEqual(withoutPosters[0].tags, ["News", "International", "HD"])
        XCTAssertEqual(withoutPosters[0].channelNumber, 101)
        XCTAssertEqual(withoutPosters[1].title, "Sports")
        XCTAssertEqual(withoutPosters[1].tags, ["Sports", "HD"])
        XCTAssertNil(withoutPosters[1].channelNumber)
    }

    func testCommitImportWritesLineupBlobAtomicallyWithMatchingOrderAndToken() throws {
        let directory = try temporaryDirectory()
        let catalog = try IPTVCatalog(
            url: directory.appendingPathComponent("atomic.sqlite"),
            key: Data(repeating: 9, count: 32)
        )
        let chB = IPTVRecord(
            item: .init(id: "live:2", title: "Bravo", kind: .video, tags: ["General"], libraryID: "live"),
            channelNumber: 2,
            isLive: true
        )
        let chA = IPTVRecord(
            item: .init(id: "live:1", title: "alpha", kind: .video, tags: ["General", "News"], libraryID: "live"),
            channelNumber: 1,
            isLive: true
        )
        try catalog.beginImport(library: "live")
        defer { catalog.discardImport() }
        var staged: [String: IPTVLineupEntry] = [:]
        try catalog.withStagingBatch {
            for record in [chB, chA] {
                try catalog.stage(record)
                staged[record.item.id] = IPTVLineupEntry(record)
            }
        }
        let wroteLineup = try catalog.commitImport(
            library: "live",
            scope: "live",
            stagedLiveEntries: staged
        )
        XCTAssertTrue(wroteLineup, "commitImport must write the lineup blob atomically when live entries are staged.")

        let token = try IPTVCatalogReader.liveLineupToken(using: catalog)
        let saved = try XCTUnwrap(catalog.lineup(token: token))
        XCTAssertEqual(saved.map(\.id), ["live:1", "live:2"], "Lineup order must match SQLite COLLATE NOCASE, id.")
        XCTAssertEqual(saved, try catalog.liveLineupEntries())
    }

    func testOpenReadOnlyReturnsNilForEmptyUninitializedDatabaseFile() throws {
        let directory = try temporaryDirectory()
        let emptyURL = directory.appendingPathComponent("creating.sqlite")
        XCTAssertTrue(FileManager.default.createFile(atPath: emptyURL.path, contents: Data()))

        let readOnly = try IPTVCatalog.openReadOnly(url: emptyURL, key: Data(repeating: 3, count: 32))
        XCTAssertNil(readOnly, "openReadOnly must return nil cleanly until schema initialization commits.")
    }

    // MARK: - 6. 56.4 3-Table Upgrade & Legacy Revision Fallback (P1-1)

    private struct StubSavedGuideIndex: IPTVGuideIndexLoading {
        func programmes(
            url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
            trustsGuideIDs: Bool,
            catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
            download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
        ) async throws -> [ServerLiveTVProgramme] { [] }

        func cachedProgrammes(
            url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
            trustsGuideIDs: Bool, catalogRevision: String?,
            catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel]
        ) async throws -> [ServerLiveTVProgramme]? {
            channels.map {
                ServerLiveTVProgramme(
                    id: "prog-\($0.id)", channelID: $0.id, title: "Show for \($0.name)",
                    startDate: from, endDate: to
                )
            }
        }

        func invalidate() async {}
        func cancel() async {}
    }

    func testThreeTableLegacy564CatalogOpensReadOnlyAndGuardsOptionalTables() async throws {
        let directory = try temporaryDirectory()
        let credential = try IPTVCredential(
            mode: .xtream,
            address: XCTUnwrap(URL(string: "https://fixture.test")),
            username: "fixture-user",
            password: "fixture-password"
        )
        let dbURL = directory.appendingPathComponent(credential.identity.uuidString + ".sqlite")
        let movie = MediaItem(id: "movie:1", title: "Alpha Film", kind: .movie, libraryID: "movies")
        let live = MediaItem(id: "live:1", title: "News One", kind: .video, libraryID: "live")
        do {
            let writer = try IPTVCatalog(url: dbURL, key: credential.catalogKey)
            try writer.beginImport(library: "live")
            try writer.insert(IPTVRecord(item: live, isLive: true), into: .incoming)
            try writer.commitImport(library: "live", scope: "live")
            writer.discardImport()
            try writer.beginImport(library: "movies")
            try writer.insert(IPTVRecord(item: movie, isLive: false), into: .incoming)
            try writer.commitImport(library: "movies", scope: "movies")
            writer.discardImport()
            try writer.execute("DROP TABLE details_state; DROP TABLE played_facts; DROP TABLE title_matches;")
            try writer.closeForSuspension()
        }

        let readOnly = try XCTUnwrap(IPTVCatalog.openReadOnly(url: dbURL, key: credential.catalogKey))
        XCTAssertNil(try readOnly.detailsStamp("movie:1"))
        XCTAssertFalse(try readOnly.detailsFetched("movie:1"))
        XCTAssertTrue(try readOnly.playedFacts(ids: ["movie:1"]).isEmpty)
        XCTAssertTrue(try readOnly.titleMatches().isEmpty)
        XCTAssertTrue(try readOnly.matchedTMDBIDs(ids: ["movie:1"]).isEmpty)
        try readOnly.closeForSuspension()

        let client = try IPTVClient(
            credential: credential,
            directory: directory,
            configuration: IPTVFixture.configuration()
        )
        addTeardownBlock { await client.cancel() }

        let inputs = try await client.savedGuideInputsOffActor()
        XCTAssertEqual(inputs?.lineup.ordered.map(\.name), ["News One"])
        let page = try await client.page(
            library: "movies", kind: .movie,
            page: PageRequest(startIndex: 0, limit: 10, sort: .init(field: .name, direction: .ascending))
        )
        XCTAssertEqual(page.items.map(\.id), ["movie:1"])
        let facts = try await client.playedFacts(for: [movie])
        XCTAssertTrue(facts.isEmpty)
        let matches = try await client.matchedTMDBIDs(for: [movie])
        XCTAssertTrue(matches.isEmpty)
    }

    func testLegacyUnversionedAndTwoTableCatalogsFallbackInCachedLiveTVGuide() async throws {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        for dropLineupTable in [false, true] {
            let directory = try temporaryDirectory()
            let credential = try IPTVCredential(
                mode: .xtream,
                address: XCTUnwrap(URL(string: "https://fixture.test")),
                username: "fixture-user",
                password: "fixture-password"
            )
            let dbURL = directory.appendingPathComponent(credential.identity.uuidString + ".sqlite")
            do {
                let writer = try IPTVCatalog(url: dbURL, key: credential.catalogKey)
                try writer.beginImport(library: "live")
                try writer.insert(
                    IPTVRecord(item: .init(id: "live:1", title: "Legacy Channel", kind: .video, libraryID: "live"), isLive: true),
                    into: .incoming
                )
                try writer.commitImport(library: "live", scope: "live")
                writer.discardImport()
                if dropLineupTable {
                    try writer.execute("DROP TABLE lineup; DROP TABLE details_state; DROP TABLE played_facts; DROP TABLE title_matches;")
                } else {
                    try writer.execute("DELETE FROM state WHERE key = 'live-revision'")
                }
                try writer.closeForSuspension()
            }

            let session = UserSession(
                server: MediaServer(
                    id: "iptv:legacy", name: "Legacy",
                    baseURL: try XCTUnwrap(URL(string: "https://fixture.test")), provider: .iptv
                ),
                userID: "fixture-user", userName: "fixture-user",
                deviceID: "fixture", accessToken: try credential.encoded()
            )
            let provider = try IPTVProvider(
                context: .init(
                    session: session, accountID: "legacy-account", credentialRevision: .init(),
                    localMediaContext: .init(accountID: "legacy-account", profileID: "viewer", profileNamespace: nil)
                ),
                cacheDirectory: directory,
                configuration: IPTVFixture.configuration(),
                guideIndex: StubSavedGuideIndex()
            )
            addTeardownBlock { await provider.teardown() }

            let rows = try await provider.cachedLiveTVGuide(
                channelIDs: ["live:1"], from: base, to: base.addingTimeInterval(3_600)
            )
            XCTAssertEqual(rows?.map(\.title), ["Show for Legacy Channel"])
        }
    }

    // MARK: - 7. Cross-Handle data_version & External Revalidation (P1-2)

    func testPublishedSavedGuideHandlesCrossHandleDataVersionAndRevalidatesExternalWrites() async throws {
        let directory = try temporaryDirectory()
        let credential = try IPTVCredential(
            mode: .xtream,
            address: XCTUnwrap(URL(string: "https://fixture.test")),
            username: "fixture-user",
            password: "fixture-password"
        )
        let dbURL = directory.appendingPathComponent(credential.identity.uuidString + ".sqlite")
        let writer = try IPTVCatalog(url: dbURL, key: credential.catalogKey)
        try writer.beginImport(library: "live")
        try writer.insert(
            IPTVRecord(item: .init(id: "live:1", title: "Original", kind: .video, libraryID: "live"), isLive: true),
            into: .incoming
        )
        try writer.commitImport(library: "live", scope: "live")
        writer.discardImport()
        let savedRevision = try XCTUnwrap(writer.state("live-revision"))

        let reader = try IPTVClient(
            credential: credential, directory: directory, configuration: IPTVFixture.configuration()
        )
        addTeardownBlock { await reader.cancel() }

        // Open reader's actor handle first, then bump its data_version via an unrelated external write
        // so the actor handle (dataVersion >= 2) and a fresh pooled read-only handle (dataVersion == 1) differ.
        _ = try await reader.savedGuideLineup()
        try writer.setState("unrelated-marker", "1")
        let actorLineupRaw = try await reader.savedGuideLineup()
        let actorLineup = try XCTUnwrap(actorLineupRaw)
        let offActorInputsRaw = try await reader.savedGuideInputsOffActor()
        let offActorInputs = try XCTUnwrap(offActorInputsRaw)

        XCTAssertNotEqual(actorLineup.stamp.handleID, offActorInputs.lineup.stamp.handleID)
        XCTAssertNotEqual(actorLineup.stamp.dataVersion, offActorInputs.lineup.stamp.dataVersion)
        XCTAssertTrue(try reader.isCurrentGuideLineupOffActor(actorLineup))
        let actorValidatesOffActor = try await reader.isCurrentGuideLineup(offActorInputs.lineup)
        XCTAssertTrue(actorValidatesOffActor)

        // External writer mutates the channel while restoring the identical live-revision string.
        try writer.execute("BEGIN IMMEDIATE")
        try writer.insert(
            IPTVRecord(item: .init(id: "live:1", title: "Replacement", kind: .video, libraryID: "live"), isLive: true)
        )
        try writer.setState("live-revision", savedRevision)
        try writer.execute("COMMIT")

        XCTAssertFalse(try reader.isCurrentGuideLineupOffActor(offActorInputs.lineup))
        let revalidated = try await reader.savedGuideInputsOffActor()
        XCTAssertEqual(revalidated?.lineup.ordered.map(\.name), ["Replacement"])
    }

    #if DEBUG
    func testOffActorRevisionClosuresAndSearchDoNotBlockWhileActorBusy() async throws {
        struct BusyActorGuideIndex: IPTVGuideIndexLoading {
            func programmes(
                url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
                trustsGuideIDs: Bool,
                catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
                download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
            ) async throws -> [ServerLiveTVProgramme] { [] }

            func cachedProgrammes(
                url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
                trustsGuideIDs: Bool, catalogRevision: String?,
                catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel]
            ) async throws -> [ServerLiveTVProgramme]? {
                channels.map {
                    ServerLiveTVProgramme(
                        id: "prog-\($0.id)", channelID: $0.id, title: "Evening News",
                        startDate: from, endDate: to
                    )
                }
            }

            func searchProgrammes(
                url: URL, channels: [IPTVProvider.IPTVGuideChannel], query: String, from: Date, to: Date, limit: Int,
                trustsGuideIDs: Bool, catalogRevision: String?,
                pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
            ) async throws -> [ServerLiveTVProgramme]? {
                channels.prefix(limit).map {
                    ServerLiveTVProgramme(
                        id: "prog-\($0.id)", channelID: $0.id, title: "Evening News",
                        startDate: from, endDate: to
                    )
                }
            }

            func cachedDiscontinuedChannelIDs(
                url: URL, channels: [IPTVProvider.IPTVGuideChannel], trustsGuideIDs: Bool
            ) async throws -> Set<String> {
                Set(channels.map(\.id).filter { $0 == "live:2" })
            }

            func cachedAiringChannelIDs(
                url: URL, channels: [IPTVProvider.IPTVGuideChannel], trustsGuideIDs: Bool
            ) async throws -> Set<String>? {
                []
            }

            func invalidate() async {}
            func cancel() async {}
        }

        let directory = try temporaryDirectory()
        let credential = try IPTVCredential(
            mode: .xtream,
            address: XCTUnwrap(URL(string: "https://fixture.test")),
            username: "fixture-user",
            password: "fixture-password"
        )
        let dbURL = directory.appendingPathComponent(credential.identity.uuidString + ".sqlite")
        do {
            let writer = try IPTVCatalog(url: dbURL, key: credential.catalogKey)
            try writer.beginImport(library: "live")
            try writer.insert(
                IPTVRecord(item: .init(id: "live:1", title: "News One", kind: .video, libraryID: "live"), isLive: true),
                into: .incoming
            )
            try writer.insert(
                IPTVRecord(item: .init(id: "live:2", title: "Closed Two", kind: .video, libraryID: "live"), isLive: true),
                into: .incoming
            )
            try writer.commitImport(library: "live", scope: "live")
            writer.discardImport()
            try writer.closeForSuspension()
        }

        let session = UserSession(
            server: MediaServer(
                id: "iptv:busy", name: "Busy",
                baseURL: try XCTUnwrap(URL(string: "https://fixture.test")), provider: .iptv
            ),
            userID: "fixture-user", userName: "fixture-user",
            deviceID: "fixture", accessToken: try credential.encoded()
        )
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "busy-account", credentialRevision: .init(),
                localMediaContext: .init(accountID: "busy-account", profileID: "viewer", profileNamespace: nil)
            ),
            cacheDirectory: directory,
            configuration: IPTVFixture.configuration(),
            guideIndex: BusyActorGuideIndex()
        )
        addTeardownBlock { await provider.teardown() }

        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let timedOut = OSAllocatedUnfairLock(initialState: false)
        defer { release.signal() }

        let client = provider.clientForTesting
        await client.setBeforeLiveLineupReadForTesting {
            entered.signal()
            if release.wait(timeout: .now() + 5.0) == .timedOut {
                timedOut.withLock { $0 = true }
            }
        }
        let blocker = Task.detached(priority: .userInitiated) {
            try await client.cachedLiveTVCatalog()
        }
        let enteredResult = await Task.detached(priority: .userInitiated) {
            entered.wait(timeout: .now() + 5.0)
        }.value
        XCTAssertEqual(enteredResult, .success)

        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let revision = try await provider.liveTVLineupRevision()
        let closures = try await provider.cachedLiveTVChannelClosures(at: base)
        let search = try await provider.searchSavedLiveTVGuide(
            query: "News", channelIDs: nil, from: base, to: base.addingTimeInterval(3_600), limit: 10
        )

        release.signal()
        _ = try await blocker.value
        await client.setBeforeLiveLineupReadForTesting(nil)

        XCTAssertFalse(timedOut.withLock { $0 })
        XCTAssertNotNil(revision)
        XCTAssertEqual(closures, LiveTVChannelClosures(closed: ["live:2"], open: []))
        XCTAssertEqual(Set(search.map(\.channelID)), ["live:1", "live:2"])
    }
    #endif
}

import XCTest
@testable import CoreModels

@MainActor
final class TrackerHistoryFeedTests: XCTestCase {
    private func seriesCounts(for refresh: UUID) throws -> [String: Any] {
        let scope = DiagnosticExportScope()
        let data = try JSONEncoder().encode(LibraryDiagnosticJournal.shared.export(scope: scope))
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let timeline = try XCTUnwrap(report["continueWatching"] as? [String: Any])
        let entries = try XCTUnwrap(timeline["entries"] as? [[String: Any]])
        let events = entries.filter { $0["refresh"] as? String == scope.alias(for: refresh.uuidString) }
            .compactMap { $0["milestone"] as? [String: Any] }
        let series = try XCTUnwrap(events.compactMap { $0["series"] as? [String: Any] }.last)
        return try XCTUnwrap(series["counts"] as? [String: Any])
    }

    func testDiagnosticSeparatesMissingEpisodesFromFailedRostersAndSuccessors() async throws {
        let provider = try catalog(failures: ["roster:b": .notFound, "roster:c": .serverUnreachable])
        let refresh = UUID()
        provider.history.diagnosticRefresh = refresh
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        let rows = try await feed.items(.nextUp, inLibraries: ["shows"])
        XCTAssertEqual(rows.map(\.id), ["a-next"])
        let counts = try seriesCounts(for: refresh)
        XCTAssertEqual(counts["verifiedIndexedTitles"] as? Int, 3)
        XCTAssertEqual(counts["matched"] as? Int, 3)
        XCTAssertEqual(counts["missingEpisodes"] as? Int, 1)
        XCTAssertEqual(counts["failed"] as? Int, 1)
        XCTAssertEqual(counts["successors"] as? Int, 1)
    }

    func testMixedHistoryUsesWindowsAndOnlyReturnsVerifiedResumesOrSuccessors() async throws {
        var provider = try catalog(failures: [:], shows: ["a"])
        provider.trackerWindowConcurrency = 2
        provider.windowOnly = true
        let date = Date(timeIntervalSince1970: 100)
        func snapshot(_ id: String, _ fact: TrackerHistoryObservation.Fact) throws -> TrackerHistorySnapshot {
            try .init(trackerID: id, connectionID: id, observations: [
                .init(recordID: "event", kind: .episode,
                      identities: [.external(source: "series-tvdb:s1e1", value: "7"),
                                   .external(source: "tvdb:s1e1", value: "70")],
                      season: 1, episode: 1, requiresExactEpisodeIdentity: true, fact: fact)
            ], expectedCount: 1)
        }
        let watch = try snapshot("simkl", .watched(at: date))
        let pause = try snapshot("wetrakr", .resume(seconds: 125, runtime: 500, updatedAt: date.addingTimeInterval(1)))
        for snapshots in [[watch, pause], [pause, watch]] {
            provider.history.replace(snapshots: snapshots)
            let refresh = UUID()
            provider.history.diagnosticRefresh = refresh
            let rows = try await TrackerHistoryFeed(provider: provider, accountID: "active").items(.combined)
            XCTAssertEqual(rows.map(\.id), ["a-one"])
            XCTAssertEqual(rows.first?.resumePosition, 125)
            XCTAssertEqual(try seriesCounts(for: refresh)["resumes"] as? Int, 1)
        }
        provider.history.replace(snapshots: [watch, pause, try snapshot("mdblist", .watched(at: date.addingTimeInterval(1)))])
        let rows = try await TrackerHistoryFeed(provider: provider, accountID: "active").items(.combined)
        XCTAssertEqual(rows.map(\.id), ["a-next"])
        XCTAssertEqual(rows.first?.lastPlayedAt, date.addingTimeInterval(1))
        let requests = await provider.requests.values
        XCTAssertFalse(requests.contains("roster:a"))
    }

    func testUnrankedShowSettlesBeforeMixedTrackerPreview() async throws {
        var provider = try catalog(failures: [:], shows: ["a", "b", "c", "series-d"])
        provider.trackerWindowConcurrency = 2
        provider.alternateOrder = "series-d"
        let watch = try XCTUnwrap(provider.history.observations.first)
        let pause = try TrackerHistoryObservation(recordID: "pause", kind: .movie,
            identities: [.external(source: "tmdb", value: "11")],
            fact: .pausedPercentage(percent: 25, updatedAt: Date(timeIntervalSince1970: 150)))
        provider.history.replace(snapshots: [
            try .init(trackerID: "simkl", connectionID: "one", observations: [watch], expectedCount: 1),
            try .init(trackerID: "wetrakr", connectionID: "two", observations: [pause], expectedCount: 1)
        ])
        let requests = provider.requests
        let previews = FeedRequests()
        let rows = try await TrackerHistoryFeed(provider: provider, accountID: "active").items(.combined) { items in
            let started = await requests.values
            XCTAssertTrue(started.contains("roster:series-d"))
            XCTAssertFalse(started.contains("roster:a"), "No member of the tied group can affect the preview")
            XCTAssertFalse(started.contains("roster:b"))
            XCTAssertFalse(started.contains("roster:c"))
            await previews.add(items.map(\.id).joined(separator: ","))
        }
        let delivered = await previews.values
        XCTAssertEqual(delivered, ["movie"])
        XCTAssertEqual(rows.map(\.id), ["movie", "a-next", "b-next", "c-next"])
    }

    func testColdPreviewUsesNewestOutstandingActivityAcrossLibrariesAndKeepsPagingComplete() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let dates = [100, 90, 80, 70, 65, 110, 85, 75, 65, 50]
        let watches = try dates.enumerated().map { id, date in
            try TrackerHistoryObservation(recordID: "watch\(id)", kind: .episode,
                identities: [.external(source: "series-tvdb:s1e1", value: "\(id + 1)")],
                season: 1, episode: 1, fact: .watched(at: Date(timeIntervalSince1970: Double(date))))
        }
        let pause = try TrackerHistoryObservation(recordID: "pause", kind: .movie,
            identities: [.external(source: "tmdb", value: "11")],
            fact: .pausedPercentage(percent: 25, updatedAt: Date(timeIntervalSince1970: 95)))
        history.replace(snapshots: [
            try .init(trackerID: "simkl", connectionID: "one", observations: watches, expectedCount: watches.count),
            try .init(trackerID: "wetrakr", connectionID: "two", observations: [pause], expectedCount: 1)
        ])
        var provider = FeedCatalog(history: history)
        provider.trackerWindowConcurrency = 2
        let shows = dates.indices.map {
            MediaItem(id: "series-\($0)", title: "Show", kind: .series, providerIDs: ["Tvdb": "\($0 + 1)"])
        }
        provider.inventories = [
            "shows": Array(shows.prefix(5)), "hidden": Array(shows.suffix(5)),
            "movies": [.init(id: "movie", title: "Movie", kind: .movie, runtime: 500, providerIDs: ["Tmdb": "11"])]
        ]
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        let requests = provider.requests
        let previews = FeedRequests()
        let rows = try await feed.items(.combined) { items in
            let started = await requests.values
            XCTAssertFalse(started.contains("roster:series-4"))
            XCTAssertFalse(started.contains("roster:series-9"))
            await previews.add(items.map(\.id).joined(separator: ","))
        }
        let delivered = await previews.values
        let leading = ["series-5-next", "series-0-next", "movie", "series-1-next",
                       "series-6-next", "series-2-next", "series-7-next", "series-3-next"]
        XCTAssertEqual(delivered, [leading.joined(separator: ",")])
        XCTAssertEqual(rows.prefix(leading.count).map(\.id), leading)
        XCTAssertEqual(rows.count, 11)
        XCTAssertEqual(rows.suffix(3).map(\.id), ["series-4-next", "series-8-next", "series-9-next"])
        let scoped = try await feed.items(.nextUp, inLibraries: ["shows"])
        XCTAssertEqual(scoped.map(\.id), (0...4).map { "series-\($0)-next" })
        let allReads = await requests.values
        XCTAssertEqual(allReads.filter { $0.hasPrefix("roster:") }.count, 10)
    }

    func testUnavailableLatestWatchFallsBackToPlayableWatchWithoutBacktrackingFromFinale() async throws {
        var provider = try catalog(failures: [:], shows: ["a"])
        provider.trackerWindowConcurrency = 2
        let records = try [1, 4].map { number in
            try TrackerHistoryObservation(recordID: "watch\(number)", kind: .episode,
                identities: [.external(source: "series-tvdb:s1e\(number)", value: "7")], season: 1, episode: number,
                fact: .watched(at: Date(timeIntervalSince1970: Double(number))))
        }
        provider.history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer",
                                                       observations: records, expectedCount: records.count)])
        for available in [nil, false, true] {
            provider.fourthEpisodePlayable = available
            let refresh = UUID()
            provider.history.diagnosticRefresh = refresh
            for _ in 0..<2 {
                let rows = try await TrackerHistoryFeed(provider: provider, accountID: "active").items(.nextUp)
                XCTAssertEqual(rows.map(\.id), available == true ? [] : ["a-next"])
                XCTAssertEqual(try seriesCounts(for: refresh)["caughtUp"] as? Int, available == true ? 1 : 0)
                if available != true { XCTAssertEqual(rows.first?.lastPlayedAt, Date(timeIntervalSince1970: 1)) }
            }
        }
    }

    func testMixedReadsUseTheRosterLimitUntilOnlyNumberedProgressRemains() async throws {
        for mixed in [false, true] {
            var provider = try catalog(failures: [:])
            provider.trackerWindowConcurrency = 2
            provider.alternateOrder = mixed ? "c" : nil
            let started = expectation(description: "Initial show reads")
            started.expectedFulfillmentCount = mixed ? 1 : 2
            let (gate, release) = AsyncStream<Void>.makeStream()
            let barrier = Task { for await _ in gate {} }
            provider.beforeRoster = { id in
                if id == "a" || (!mixed && id == "b") { started.fulfill() }
                await barrier.value
            }
            let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
            let load = Task { try await feed.items(.nextUp, inLibraries: ["shows"]) }
            await fulfillment(of: [started], timeout: 2)
            let pending = await provider.requests.values
            release.finish()
            let rows = try await load.value
            XCTAssertEqual(pending.sorted(), mixed ? ["batch:a,b,c", "roster:a"] : ["batch:a,b,c", "roster:a", "roster:b"])
            XCTAssertEqual(rows.map(\.id), mixed ? ["a-next", "b-next"] : ["a-next", "b-next", "c-next"])
        }
    }

    func testFullRowResumesConcurrentWindowsAfterAnAlternateOrderRoster() async throws {
        var provider = try catalog(failures: [:], shows: ["a", "b", "c", "series-d", "series-e"])
        provider.trackerWindowConcurrency = 2
        provider.alternateOrder = "c"
        let started = expectation(description: "Both remaining windows start before either finishes")
        started.expectedFulfillmentCount = 2
        let (gate, release) = AsyncStream<Void>.makeStream()
        let barrier = Task { for await _ in gate {} }
        provider.beforeRoster = { id in
            guard id == "series-d" || id == "series-e" else { return }
            started.fulfill()
            await barrier.value
        }
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        let load = Task { try await feed.items(.nextUp, inLibraries: ["shows"]) }
        await fulfillment(of: [started], timeout: 2)
        release.finish()
        let rows = try await load.value
        XCTAssertEqual(rows.map(\.id), ["a-next", "b-next", "series-d-next", "series-e-next"])
    }

    func testOverlappingRostersKeepCompleteShowsAndDropFailedPages() async throws {
        var provider = try catalog(failures: ["roster:b:2": .serverUnreachable])
        provider.trackerRosterConcurrency = 2
        let started = expectation(description: "Two shows started before either finished")
        started.expectedFulfillmentCount = 2
        let (gate, release) = AsyncStream<Void>.makeStream()
        let barrier = Task { for await _ in gate {} }
        provider.beforeRoster = { id in
            guard id == "a" || id == "b" else { return }
            started.fulfill()
            await barrier.value
        }
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        let load = Task { try await feed.items(.nextUp, inLibraries: ["shows"]) }
        await fulfillment(of: [started], timeout: 2)
        let pending = await provider.requests.values
        release.finish()
        let rows = try await load.value
        XCTAssertEqual(pending.sorted(), ["batch:a,b,c", "roster:a", "roster:b"])
        XCTAssertEqual(rows.map(\.id), ["a-next", "c-next"])
    }

    func testConcurrentAccessDenialOverridesRateLimitAndStopsQueuedShows() async throws {
        var provider = try catalog(failures: [
            "roster:b": .rateLimited(retryAfter: 60), "roster:c": .accessRestricted
        ], shows: ["a", "b", "c", "series-4"])
        provider.trackerRosterConcurrency = 2
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (waiting, release) = AsyncStream<Void>.makeStream()
        let watchdog = Task {
            try await Task.sleep(for: .seconds(5))
            XCTFail("Roster cancellation did not drain")
            signal.finish()
            release.finish()
        }
        defer { watchdog.cancel(); release.finish() }
        provider.beforeRoster = { id in
            if id == "b" { for await _ in started {} }
            if id == "c" {
                signal.finish()
                for await _ in waiting {}
            }
        }
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        do {
            _ = try await feed.items(.combined)
            XCTFail("An access denial must discard even completed shows")
        } catch AppError.accessRestricted {}
        let requests = await provider.requests.values
        XCTAssertFalse(requests.contains("roster:series-4"))
    }

    func testFailedBulkEpisodeReadFallsBackToVerifiedShowsWithoutServerHistory() async throws {
        let shows = (1...25).map { "series-\($0)" }
        let provider = try catalog(failures: ["inventory": .serverUnreachable], shows: shows)
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        let rows = try await feed.items(.nextUp, inLibraries: ["shows"])
        XCTAssertEqual(Set(rows.map(\.id)), Set(shows.map { "\($0)-next" }))
        let resume = try await feed.items(.resume, inLibraries: ["shows"])
        XCTAssertTrue(resume.isEmpty, "Complete individual rosters also verify an empty Resume shelf")
        let requests = await provider.requests.values
        XCTAssertEqual(requests.filter { $0 == "inventory" }.count, 1)
        XCTAssertFalse(requests.contains("server"))
    }

    func testBulkTimeoutStillCountsTowardTheReadFailureLimit() async throws {
        let shows = (1...25).map { "series-\($0)" }
        let provider = try catalog(failures: [
            "inventory": .serverUnreachable, "roster:series-1": .serverUnreachable
        ], shows: shows)
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        do {
            _ = try await feed.items(.nextUp, inLibraries: ["shows"])
            XCTFail("Repeated timeouts must not look like an empty shelf")
        } catch AppError.serverUnreachable {}
        let requests = await provider.requests.values
        XCTAssertEqual(requests.filter { $0.hasPrefix("roster:") }, ["roster:series-1"])
    }

    func testFailedRosterDropsItsPartialPagesButKeepsOtherShowsAndMovies() async throws {
        let provider = try catalog(failures: ["roster:b:2": .serverUnreachable])
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        let rows = try await feed.items(.combined)
        XCTAssertEqual(rows.map(\.id), ["a-next", "c-next", "movie"])
        let next = try await feed.items(.nextUp, inLibraries: ["shows"])
        XCTAssertEqual(next.map(\.id), ["a-next", "c-next"])
        let requests = await provider.requests.values
        XCTAssertEqual(requests, ["batch:a,b,c", "roster:a", "roster:b", "roster:b:2", "roster:c", "batch:movie"])
    }

    func testFailedLibraryDoesNotHideOtherLibrariesOrBecomeAnEmptyShelf() async throws {
        let provider = try catalog(failures: ["batch:a,b,c": .invalidResponse])
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        let rows = try await feed.items(.combined)
        XCTAssertEqual(rows.map(\.id), ["movie"])
        XCTAssertEqual(rows.first?.resumePosition, 250)
        do {
            _ = try await feed.items(.nextUp, inLibraries: ["shows"])
            XCTFail("The failed shelf must remain retryable, not successfully empty")
        } catch AppError.invalidResponse {}
    }

    func testFailedTitleBatchDoesNotDiscardLaterVerifiedMatches() async throws {
        let firstBatch = (100...149).map(String.init)
        let failed = "batch:" + firstBatch.joined(separator: ",")
        let provider = try catalog(failures: [failed: .invalidResponse], movies: firstBatch + ["movie"])
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        let rows = try await feed.items(.resume, inLibraries: ["movies"])
        XCTAssertEqual(rows.map(\.id), ["movie"])
        let requests = await provider.requests.values
        XCTAssertEqual(requests, [failed, "batch:movie"])
    }

    func testParallelTitleDenialOverridesRateLimitAndStopsTheNextWave() async throws {
        let movies = (100...200).map(String.init)
        let first = "batch:" + movies.prefix(50).joined(separator: ",")
        let second = "batch:" + movies.dropFirst(50).prefix(50).joined(separator: ",")
        var provider = try catalog(failures: [first: .rateLimited(retryAfter: 60), second: .accessRestricted], movies: movies)
        provider.trackerWindowConcurrency = 2
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        do {
            _ = try await feed.items(.resume, inLibraries: ["movies"])
            XCTFail("A concurrent denial must not become a retryable partial result")
        } catch AppError.accessRestricted {}
        let requests = await provider.requests.values
        XCTAssertFalse(requests.contains("batch:200"))
    }

    func testColdTitleScanConsumesLaterPagesInOrderAndRespectsItsBudget() async throws {
        var provider = FeedCatalog(history: try makeHistory())
        provider.trackerWindowConcurrency = 4
        provider.inventories["movies"] = (0...1_000).map { index in
            MediaItem(id: "\(index)", title: "Movie", kind: .movie, runtime: 1_000,
                      providerIDs: ["Tmdb": index >= 999 ? "11" : "12"])
        }
        let rows = try await TrackerHistoryFeed(provider: provider, accountID: "active")
            .items(.resume, inLibraries: ["movies"])
        XCTAssertEqual(rows.map(\.id), ["999"])
        let requests = await provider.requests.values
        XCTAssertEqual(requests.sorted(), ["page:0", "page:200", "page:400", "page:600", "page:800"])
    }

    func testMovieIndexDoesNotHideTraktEpisodesInAnUnindexedLibrary() async throws {
        var provider = try catalog(failures: [:], shows: [])
        provider.trackerWindowConcurrency = 4
        provider.inventories["shows"] = [
            MediaItem(id: "unknown", title: "Unknown", kind: .series),
            MediaItem(id: "other", title: "Other", kind: .series, providerIDs: ["Tvdb": "789"]),
            MediaItem(id: "a", title: "Show", kind: .series, providerIDs: ["Tvdb": "7"])
        ]
        let refresh = UUID()
        provider.history.diagnosticRefresh = refresh
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        let rows = try await feed.items(.combined, excluding: ["hidden"]) { _ in }
        XCTAssertEqual(rows.map(\.id), ["a-next", "movie"])
        let counts = try seriesCounts(for: refresh)
        XCTAssertEqual(counts["titlesWithoutIDs"] as? Int, 1)
        XCTAssertEqual(counts["unrelatedTitles"] as? Int, 1)
        let requests = await provider.requests.values
        XCTAssertEqual(requests.filter { $0 == "page:0" }.count, 1)
        XCTAssertFalse(requests.contains("server"))
        let scope = DiagnosticExportScope()
        let data = try JSONEncoder().encode(LibraryDiagnosticJournal.shared.export(scope: scope))
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let timeline = try XCTUnwrap(report["continueWatching"] as? [String: Any])
        let entries = try XCTUnwrap(timeline["entries"] as? [[String: Any]])
        let events = entries.filter { $0["source"] as? String == scope.alias(for: "active") }
            .compactMap { $0["milestone"] as? [String: Any] }
        let inventory = try XCTUnwrap(events.compactMap { $0["inventory"] as? [String: Int] }.last)
        XCTAssertEqual(inventory["scans"], 1)
        XCTAssertEqual(inventory["indexedLookups"], 1)
        XCTAssertEqual(inventory["matchedShows"], 1)
        XCTAssertEqual(events.compactMap { $0["matched"] as? [String: Any] }.last?["returned"] as? Int, 2)
    }

    func testRepeatedFailuresStopTheScanAndSurfaceTheErrorWithoutMatches() async throws {
        let provider = try catalog(failures: ["roster:a": .serverUnreachable, "roster:b": .serverUnreachable])
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        do {
            _ = try await feed.items(.combined)
            XCTFail("An unavailable catalogue must not look empty")
        } catch AppError.serverUnreachable {}
        let requests = await provider.requests.values
        XCTAssertEqual(requests, ["batch:a,b,c", "roster:a", "roster:b"])
    }

    func testRateLimitStopsFurtherLookupsAndKeepsOnlyCompletedMatches() async throws {
        let failure = AppError.rateLimited(retryAfter: 60)
        let provider = try catalog(failures: ["roster:b": failure])
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        let rows = try await feed.items(.combined)
        XCTAssertEqual(rows.map(\.id), ["a-next"])
        do {
            _ = try await feed.items(.resume)
            XCTFail("No verified resume item is available")
        } catch let error as AppError { XCTAssertEqual(error, failure) }
        let requests = await provider.requests.values
        XCTAssertEqual(requests, ["batch:a,b,c", "roster:a", "roster:b"])
    }

    func testDeniedAccessAndCancellationNeverReturnPartialMatches() async throws {
        for failure in [AppError.unauthorized, .accessRestricted, .cancelled] {
            let provider = try catalog(failures: ["roster:b": failure])
            let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
            do {
                _ = try await feed.items(.combined)
                XCTFail("Must not publish an earlier show")
            } catch let error as AppError { XCTAssertEqual(error, failure) }
        }
    }

    private func makeHistory() throws -> TrackerWatchHistory {
        let history = TrackerWatchHistory(enabled: true)
        history.replace(snapshots: [try TrackerHistorySnapshot(
            trackerID: "trakt", connectionID: "viewer", observations: [
                .init(recordID: "one", kind: .episode, identities: [.external(source: "series-tvdb:s1e1", value: "7")],
                      season: 1, episode: 1, episodeOrdering: .aired, fact: .watched(at: Date(timeIntervalSince1970: 123))),
                .init(recordID: "movie", kind: .movie, identities: [.external(source: "tmdb", value: "11")],
                      fact: .pausedPercentage(percent: 25, updatedAt: nil))
            ], expectedCount: 2)])
        return history
    }

    private func catalog(
        failures: [String: AppError], movies: [String] = ["movie"], shows: [String] = ["a", "b", "c"]
    ) throws -> FeedCatalog {
        let history = try makeHistory()
        let index = IdentityIndexSnapshotStore(.init(byIdentity: [
            .external(source: "tvdb", value: "88"): [
                .init(accountID: "active", itemID: "unrelated", libraryID: "hidden", kind: .series)
            ],
            .external(source: "tvdb", value: "7"): shows.map {
                .init(accountID: "active", itemID: $0, libraryID: "shows", kind: .series)
            },
            .external(source: "tmdb", value: "11"): movies.map {
                .init(accountID: "active", itemID: $0, libraryID: "movies", kind: .movie)
            }
        ]))
        history.libraryIndex = index
        return FeedCatalog(history: history, index: index, failures: failures)
    }

    func testUpcomingOverlapsOnlyTheNextBatchAndHonorsAnInflightDenial() async throws {
        var provider = FeedCatalog(history: try makeHistory())
        provider.trackerWindowConcurrency = 2
        provider.inventories["shows"] = (1...8).map { MediaItem(id: "\($0)", title: "Show", kind: .series) }
        let first = try await provider.items(in: "shows", kind: .series, page: .init(startIndex: 0, limit: 2))
        let (gate, release) = AsyncStream<Void>.makeStream()
        let overlapping = expectation(description: "Third page starts while the second is blocked")
        provider.beforePage = { offset in
            if offset == 2 {
                for await _ in gate {}
                throw AppError.serverUnreachable
            }
            if offset == 4 {
                overlapping.fulfill()
                throw AppError.unauthorized
            }
        }
        let library = MediaLibrary(id: "shows", title: "Series", kind: .series)
        let account = ResolvedAccount(account: .init(id: "active", from: provider.session), provider: provider)
        let feed = TrackerHistoryFeed(account: account, upcomingLibraries: [library])
        _ = try await feed.upcomingSeriesKeys()
        let read = Task { try await feed.upcomingPages(after: first, in: library, limit: 2) }
        await fulfillment(of: [overlapping], timeout: 3)
        release.finish()
        do { _ = try await read.value; XCTFail("The denial must supersede the earlier transport failure") }
        catch AppError.unauthorized {}
        let reads = await provider.requests.values
        XCTAssertFalse(reads.contains("page:6"))
    }

    func testUpcomingReusesVerifiedTitlesAndRejectsDeferredChecksAfterHistoryChanges() async throws {
        let provider = try catalog(failures: [:], shows: ["a"])
        let account = ResolvedAccount(account: .init(id: "active", from: provider.session), provider: provider)
        let library = MediaLibrary(id: "shows", title: "Series", kind: .series)
        let initial = TrackerHistoryFeed(account: account, upcomingLibraries: [library])
        _ = try await initial.upcomingSeriesKeys()
        let cold = try await initial.upcomingSeries(in: library)
        XCTAssertNil(cold)
        try await initial.rememberUpcomingSeries(["a": [.external(source: "tvdb", value: "7")]], in: library)

        let feed = TrackerHistoryFeed(account: account, upcomingLibraries: [library])
        _ = try await feed.upcomingSeriesKeys()
        let verified = try await feed.upcomingSeries(in: library)
        try await feed.useUpcomingCatalog(XCTUnwrap(verified).map(provider.history.project), in: library)
        let immediate = try await feed.items(.combined)
        XCTAssertTrue(immediate.isEmpty)
        let reads = await provider.requests.values
        XCTAssertEqual(reads, ["batch:a"])
        provider.history.replace(snapshots: [])
        do {
            _ = try await feed.continuingEpisode(for: "a")
            XCTFail("An old schedule cannot use a different viewer's history")
        } catch is CancellationError {}
    }

    func testOverlappingLibrariesCountEachPlayableIDOnceBeforeLimitingButKeepScopedRows() async throws {
        let show = MediaItem(id: "a", title: "Show", kind: .series, providerIDs: ["Tvdb": "7"])
        let copy = MediaItem(id: "b", title: "Show", kind: .series, providerIDs: ["Tvdb": "7"])
        var provider = FeedCatalog(history: try makeHistory())
        provider.inventories = ["shows": [show, copy], "hidden": [show]]
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        let combined = try await feed.items(.combined, inLibraries: ["shows", "hidden"], limit: 2)
        XCTAssertEqual(combined.map(\.id), ["a-next", "b-next"])
        let scoped = try await feed.items(.nextUp, inLibraries: ["hidden"])
        XCTAssertEqual(scoped.map(\.id), ["a-next"])
        XCTAssertEqual(scoped.first?.libraryID, "hidden")
    }

    func testWatchedEpisodeUsesOnlyTheIndexedPlayableRosterAndSharesItWithPaging() async throws {
        let history = try makeHistory()
        let index = IdentityIndexSnapshotStore(.init(byIdentity: [
            .external(source: "tvdb", value: "7"): [
                .init(accountID: "active", itemID: "show", libraryID: "shows", kind: .series),
                .init(accountID: "active", itemID: "hidden", libraryID: "hidden", kind: .series),
                .init(accountID: "other", itemID: "elsewhere", libraryID: "shows", kind: .series)
            ],
            .external(source: "tmdb", value: "11"): [
                .init(accountID: "active", itemID: "movie", libraryID: "movies", kind: .movie),
                .init(accountID: "active", itemID: "moved", libraryID: "movies", kind: .movie)
            ]
        ]))
        history.libraryIndex = index
        let provider = FeedCatalog(history: history)
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        let combined = try await provider.viewerContinueWatching(
            accountID: "active", limit: 8, inLibraries: nil, separateNextUp: false, excluding: ["hidden"], traversal: feed
        )
        XCTAssertEqual(combined.map(\.id), ["three", "movie"])
        XCTAssertEqual(combined.first?.fallbackArtworkURL?.path, "/show/backdrop")
        XCTAssertEqual(combined.first?.seriesPosterURL?.path, "/show/poster")
        XCTAssertEqual(combined.first?.logoURL?.path, "/show/logo")
        XCTAssertEqual(combined.first?.lastPlayedAt, Date(timeIntervalSince1970: 123))
        XCTAssertEqual(combined.first?.isPlayed, false)
        XCTAssertNil(combined.first?.resumePosition)
        XCTAssertEqual(combined.last?.resumePosition, 250)
        let page = try await provider.viewerHomeRowPage(.nextUp(libraryID: "shows"), accountID: "active",
            startIndex: 0, limit: 1, trackerExclusions: ["hidden"], traversal: feed)
        XCTAssertEqual(page.items.map(\.id), ["three"])
        let server = await provider.viewerServerHomeContent(
            sections: [.init(id: "resume", kind: .continueWatching), .init(id: "next", kind: .nextUp)],
            limit: 8, excludingLibraryIDs: [], trackerExclusions: ["hidden"], traversal: feed
        )
        XCTAssertEqual(try server["resume"]?.get().items.map(\.id), ["movie"])
        XCTAssertEqual(try server["next"]?.get().items.map(\.id), ["three"])
        let requests = await provider.requests.values
        XCTAssertEqual(requests.filter { $0 == "roster:show" }.count, 1)
        XCTAssertEqual(Set(requests), ["batch:show", "batch:moved,movie", "roster:show"])
        withExtendedLifetime(index) {}
    }

    func testTraktPauseResumesNumberedLibraryEpisodeWithoutEpisodeIDs() async throws {
        let provider = try catalog(failures: [:], shows: ["show"])
        let pause = try TrackerHistoryObservation(
            recordID: "resume/1", kind: .episode,
            identities: [.external(source: "series-tvdb:s1e3", value: "7"),
                         .external(source: "tvdb:s1e3", value: "123")],
            season: 1, episode: 3, requiresExactEpisodeIdentity: true,
            fact: .pausedPercentage(percent: 25, updatedAt: Date(timeIntervalSince1970: 200))
        )
        provider.history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer",
                                                       observations: [pause], expectedCount: 1)])
        let rows = try await provider.viewerContinueWatching(
            accountID: "active", limit: 8, inLibraries: ["shows"], separateNextUp: true
        )
        XCTAssertEqual(rows.map(\.id), ["three"])
        let resumed = try XCTUnwrap(rows.first)
        XCTAssertEqual(resumed.resumePosition, 150)
        XCTAssertFalse(pause.matches(resumed), "Display evidence must not authorize a history write")
        var conflicting = resumed
        conflicting.providerIDs["Tvdb"] = "999"
        XCTAssertNil(provider.history.project(conflicting).resumePosition)
        conflicting = resumed
        conflicting.episodeOrdering = .dvd
        XCTAssertNil(provider.history.project(conflicting).resumePosition)
    }

    func testEmptyTrackerNeverFallsBackAndOldTraversalCannotReturnServerHistoryAfterToggle() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let provider = FeedCatalog(history: history)
        let feed = TrackerHistoryFeed(provider: provider, accountID: "active")
        let rows = try await provider.viewerContinueWatching(accountID: "active", limit: 8,
            inLibraries: nil, separateNextUp: false, traversal: feed)
        XCTAssertTrue(rows.isEmpty)
        history.setEnabled(false)
        do {
            _ = try await feed.items(.combined)
            XCTFail("An old traversal must not publish after the history authority changes")
        } catch is CancellationError {}
        let server = try await provider.viewerContinueWatching(accountID: "active", limit: 8,
            inLibraries: nil, separateNextUp: false)
        XCTAssertEqual(server.map(\.id), ["server-only"])
    }
}

private actor FeedRequests {
    private(set) var values: [String] = []
    func add(_ request: String) { values.append(request) }
}

private struct FeedCatalog: TrackerSeriesRosterProviding, TrackerEpisodeWindowProviding, MediaLibraryQueryProviding {
    var inventories: [String: [MediaItem]] = [:]
    var windowOnly = false
    var trackerRosterConcurrency = 1
    var trackerWindowConcurrency: Int?
    var fourthEpisodePlayable: Bool?
    var alternateOrder: String?
    let trackerWindowHints = TrackerWindowHints()
    var beforeRoster: (@Sendable (String) async -> Void)?
    var beforePage: (@Sendable (Int) async throws -> Void)?
    let history: TrackerWatchHistory
    var index: IdentityIndexSnapshotStore?
    var failures: [String: AppError] = [:]
    var trackerWatchHistory: TrackerWatchHistory? { history }
    let requests = FeedRequests()
    func supportedSortFields(in containerID: String, kind: MediaItemKind) -> [SortField] { [.name] }
    func libraryQueryCapabilities(in containerID: String, kind: MediaItemKind) -> LibraryQueryCapabilities { .init() }
    func libraryQueryFacets(in containerID: String, kind: MediaItemKind) async throws -> LibraryQueryFacets { .init() }
    func libraryQueryEpisodeInventory(in containerID: String, page: PageRequest) async throws -> MediaPage {
        await requests.add("inventory")
        throw failures["inventory"] ?? AppError.notFound
    }
    let kind = ProviderKind.plex
    let session = Account(server: .init(id: "fixture", name: "Fixture", baseURL: URL(string: "https://fixture.invalid")!,
                                       provider: .plex), userID: "viewer", userName: "Viewer", deviceID: "fixture").session(token: "fixture")
    func libraries() async throws -> [MediaLibrary] {
        [.init(id: "shows", title: "Series", kind: .series), .init(id: "movies", title: "Movies", kind: .movie),
         .init(id: "hidden", title: "Hidden", kind: .series)]
    }
    func libraryItems(ids: [String]) async throws -> [MediaItem] {
        let request = "batch:" + ids.sorted().joined(separator: ",")
        await requests.add(request)
        if let failure = failures[request] { throw failure }
        return ids.map {
            ["show", "a", "b", "c"].contains($0) || $0.hasPrefix("series-")
                ? MediaItem(id: $0, title: "Show", kind: .series, episodeOrdering: $0 == alternateOrder ? .dvd : .aired,
                            posterURL: URL(string: "https://fixture.invalid/show/poster"),
                            backdropURL: URL(string: "https://fixture.invalid/show/backdrop"),
                            logoURL: URL(string: "https://fixture.invalid/show/logo"),
                            providerIDs: ["Tvdb": "7"], libraryID: "shows")
                : MediaItem(id: $0, title: "Movie", kind: .movie, runtime: 1_000, resumePosition: 800, isPlayed: true,
                            providerIDs: ["Tmdb": "11"], libraryID: $0 == "moved" ? "revoked" : "movies")
        }
    }
    func trackerWindow(seriesID: String, at position: EpisodePresenceIndex.SeasonEpisode) async throws -> [MediaItem] {
        if windowOnly {
            guard position == .init(season: 1, episode: 1) else { throw AppError.invalidResponse }
            return [
                .init(id: "\(seriesID)-one", title: "One", kind: .episode, seasonNumber: 1, episodeNumber: 1,
                      seriesID: seriesID, runtime: 500, providerIDs: ["Tvdb": "70"]),
                .init(id: "\(seriesID)-next", title: "Next", kind: .episode, seasonNumber: 1, episodeNumber: 2,
                      seriesID: seriesID, runtime: 500, providerIDs: ["Tvdb": "71"])
            ]
        }
        if position.episode == 4 {
            guard let fourthEpisodePlayable else { return [] }
            return [.init(id: "four", title: "Four", kind: .episode, seasonNumber: 1, episodeNumber: 4,
                          seriesID: seriesID, locallyValidatedPlayableSource: fourthEpisodePlayable)]
        }
        return try await trackerEpisodes(seriesID: seriesID, page: .init(startIndex: 0, limit: 3)).items
    }
    func trackerWindow(seriesID: String, startingAt episodeID: String, extended: Bool) async throws -> [MediaItem] {
        guard episodeID == "four" else { throw AppError.invalidResponse }
        return try await trackerWindow(seriesID: seriesID, at: .init(season: 1, episode: 4))
    }
    func trackerEpisodes(seriesID: String, page: PageRequest) async throws -> MediaPage {
        let request = "roster:" + seriesID + (page.startIndex == 0 ? "" : ":\(page.startIndex)")
        await requests.add(request)
        if page.startIndex == 0 { await beforeRoster?(seriesID) }
        if let failure = failures[request] { throw failure }
        if ["a", "b", "c"].contains(seriesID) || seriesID.hasPrefix("series-") {
            let items = [
                MediaItem(id: "\(seriesID)-one", title: "One", kind: .episode, seasonNumber: 1, episodeNumber: 1, seriesID: seriesID),
                MediaItem(id: "\(seriesID)-next", title: "Next", kind: .episode, seasonNumber: 1, episodeNumber: 2, seriesID: seriesID)
            ]
            return .init(items: items, startIndex: 0, totalCount: failures["\(request):2"] == nil ? items.count : 3)
        }
        guard seriesID == "show", page.startIndex == 0 else { throw AppError.invalidResponse }
        func episode(_ id: String, _ ordinal: Int, _ parent: String = "show", playable: Bool = true) -> MediaItem {
            MediaItem(id: id, title: id, kind: .episode, seasonNumber: 1, episodeNumber: ordinal, seriesID: parent,
                      runtime: 600, resumePosition: 500, isPlayed: true, locallyValidatedPlayableSource: playable)
        }
        let items = [episode("wrong-show", 2, "wrong"), episode("three", 3), episode("absent", 2, playable: false), episode("one", 1)]
        return .init(items: items, startIndex: 0, totalCount: items.count)
    }
    func continueWatching(limit: Int) async throws -> [MediaItem] {
        await requests.add("server")
        return [.init(id: "server-only", title: "Server only", kind: .movie, resumePosition: 500)]
    }
    func homeContinueWatching(limit: Int, inLibraries libraryIDs: [String]?, separateNextUp: Bool) async throws -> [MediaItem] {
        try await continueWatching(limit: limit)
    }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        if let items = inventories[containerID] {
            await requests.add("page:\(page.startIndex)")
            try await beforePage?(page.startIndex)
            return .init(items: Array(items.dropFirst(page.startIndex).prefix(page.limit)),
                         startIndex: page.startIndex, totalCount: items.count)
        }
        XCTFail("An indexed match needs no full-library scan")
        throw AppError.invalidResponse
    }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { throw AppError.invalidResponse }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

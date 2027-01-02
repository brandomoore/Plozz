@testable import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import TestSupportNetworking
@testable import TestSupportPerformance
@testable import TraktService

final class TraktHistorySnapshotTests: XCTestCase {
    private let date = "2026-10-24T12:00:00.000Z"

    private func lastRead() throws -> [String: Any] {
        let data = try JSONEncoder().encode(LibraryDiagnosticJournal.shared.export(scope: DiagnosticExportScope()))
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let timeline = try XCTUnwrap(report["trackerHistory"] as? [String: Any])
        let entries = try XCTUnwrap(timeline["entries"] as? [[String: Any]])
        let events = entries.compactMap { $0["milestone"] as? [String: Any] }
        return try XCTUnwrap(events.compactMap { $0["traktRead"] as? [String: Any] }.last)
    }

    private func headers(page: Int = 1, count: Int = 0, limit: Int = 100) -> [String: String] {
        [
            "X-Pagination-Page": String(page), "X-Pagination-Limit": String(limit),
            "X-Pagination-Page-Count": String((count + limit - 1) / limit),
            "X-Pagination-Item-Count": String(count)
        ]
    }

    private func activity(_ stamp: String? = nil, movieWatch: String? = nil, moviePause: String? = nil,
                          episodeWatch: String? = nil) -> String {
        let stamp = stamp ?? date
        return """
        {"all":"\(stamp)","movies":{"watched_at":"\(movieWatch ?? stamp)","paused_at":"\(moviePause ?? stamp)"},
         "episodes":{"watched_at":"\(episodeWatch ?? stamp)","paused_at":"\(stamp)"}}
        """
    }

    private func watch(_ id: Int = 1, media: String = #""type":"movie","movie":{"ids":{"tmdb":550}}"#) -> String {
        #"{"id":\#(id),"watched_at":"\#(date)","action":"watch",\#(media)}"#
    }

    private func http(history: String = "[]", historyCount: Int = 0, resume: String = "[]", resumeCount: Int = 0, watchLimit: Int = 100) -> RecordingHTTPClient {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/users/settings", json: #"{"user":{"username":"fixture"}}"#)
        http.stub(pathSuffix: "/sync/last_activities", json: activity())
        http.stub(pathSuffix: "/users/me/history", json: history, headers: headers(count: historyCount, limit: watchLimit))
        http.stub(pathSuffix: "/sync/playback", json: resume, headers: headers(count: resumeCount))
        return http
    }

    private func snapshot(_ http: any HTTPClient) async throws -> TrackerHistorySnapshot {
        try await TraktClient(config: .init(clientID: "fixture"), http: http).historySnapshot(
            accessToken: "fixture", connectionID: "connection", validateScope: {}
        )
    }

    func testCompleteReadIsGETOnlyAndRetainsIndividualPlaysAndPercentages() async throws {
        let progress = #"{"id":1,"progress":32.5,"paused_at":"\#(date)","type":"movie","movie":{"ids":{"tmdb":550}}}"#
        let http = http(history: "[\(watch()),\(watch(2))]", historyCount: 2, resume: "[\(progress)]", resumeCount: 1)
        let result = try await snapshot(ReadOnlyHistoryHTTP(http: http))
        XCTAssertEqual(result.trackerID, "trakt")
        XCTAssertEqual(result.observations.map(\.recordID), ["watched/1", "watched/2", "resume/1"])
        XCTAssertEqual(result.observations[2].fact, .pausedPercentage(
            percent: 32.5, updatedAt: TraktClient.parseTimestamp(date)
        ))
        XCTAssertEqual(http.sentPaths, ["/sync/last_activities", "/users/me/history", "/sync/playback", "/sync/last_activities"])
    }

    func testWriteBatchRevalidatesCompleteReadWithCurrentAccountActivity() async throws {
        let http = http(history: "[\(watch())]", historyCount: 1)
        let source = try await snapshot(http)
        let verify = try XCTUnwrap(source.isStillCurrent)
        let unchanged = try await verify()
        XCTAssertTrue(unchanged)
        http.stub(pathSuffix: "/sync/last_activities", json: activity("2026-10-24T12:00:01.000Z"))
        _ = try await verify() // Consume the retained first response in the recording transport.
        let changed = try await verify()
        XCTAssertFalse(changed)
        XCTAssertEqual(http.sentPaths.filter { $0 == "/users/me/history" }.count, 1)
    }

    func testAllHistoryPagesAreRequired() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/last_activities", json: activity())
        http.stub(
            pathSuffix: "/users/me/history", json: "[" + (1...100).map { watch($0) }.joined(separator: ",") + "]",
            headers: headers(count: 101)
        )
        http.stub(pathSuffix: "/users/me/history", json: "[\(watch(101))]", headers: headers(page: 2, count: 101))
        http.stub(pathSuffix: "/sync/playback", json: "[]", headers: headers())
        let result = try await snapshot(http)
        XCTAssertEqual(result.observations.count, 101)
        XCTAssertEqual(http.sent.filter { $0.path == "/users/me/history" }.map {
            $0.queryItems.first { $0.name == "page" }?.value
        }, ["1", "2"])
    }

    @MainActor
    func testFullHistoryAndVerificationRangesValidateConcurrentPagesInOrder() async throws {
        enum Scenario { case success, duplicate, revoked, rangeDuplicate }
        for scenario in [Scenario.success, .duplicate, .revoked, .rangeDuplicate] {
            let duplicate = scenario == .duplicate || scenario == .rangeDuplicate
            let pages = (1...6).map { page in
                let http = RecordingHTTPClient()
                let rows = (1...250).map { offset in
                    watch(duplicate && page == 3 && offset == 1 ? 250 : (page - 1) * 250 + offset)
                }
                http.stub(pathSuffix: "/users/me/history", json: "[" + rows.joined(separator: ",") + "]",
                          headers: headers(page: page, count: 1500, limit: 250))
                return http
            }
            let overlapping = expectation(description: "Pages three through five delivered before releasing page two")
            overlapping.expectedFulfillmentCount = 3
            let (gate, release) = AsyncStream<Void>.makeStream()
            let transport = PagedHistoryHTTP(pages: pages, gate: gate, overlapping: overlapping)
            let client = TraktClient(config: .init(clientID: "fixture"), http: transport,
                                     historyRead: .init(cooldown: .init()))
            let store = InMemoryTraktTokenStore(tokens: .init(
                accessToken: "fixture", refreshToken: "fixture-refresh", expiresAt: .distantFuture
            ))
            async let read: [TraktHistoryRecord] = client.paginatedGET(
                path: "/users/me/history", accessToken: "fixture", requiresCompleteEvidence: true,
                query: scenario == .rangeDuplicate ? [URLQueryItem(name: "end_at", value: date)] : [],
                reportCorrectedWatchTotal: scenario != .rangeDuplicate, validateScope: {
                    guard store.load() != nil else { throw TrackerHistoryError.scopeChanged }
                }
            )
            await fulfillment(of: [overlapping], timeout: 5)
            XCTAssertTrue(pages[5].sentPaths.isEmpty)
            if scenario == .revoked { try store.clear() }
            release.finish()
            do {
                let result = try await read
                XCTAssertEqual(scenario, .success)
                XCTAssertEqual(result.map(\.id), Array(1...1500))
            } catch let correction as TraktCorrectedWatchTotal {
                XCTAssertEqual(scenario, .duplicate)
                XCTAssertEqual(correction.ids, Set(1...500))
                XCTAssertEqual(correction.count, 1500)
                XCTAssertTrue(pages[5].sentPaths.isEmpty)
            } catch let error as TrackerHistoryError {
                XCTAssertTrue(scenario == .revoked || scenario == .rangeDuplicate)
                XCTAssertEqual(error, scenario == .revoked ? .scopeChanged : .incompleteSnapshot)
                XCTAssertTrue(pages[5].sentPaths.isEmpty)
            }
        }
    }

    func testMissingOrContradictoryPaginationCannotProduceAComparison() async {
        var wrongPage = headers()
        wrongPage["X-Pagination-Page"] = "2"
        var wrongLimit = headers()
        wrongLimit["X-Pagination-Limit"] = "10"
        var wrongPages = headers(count: 1)
        wrongPages["X-Pagination-Page-Count"] = "2"
        var overLimit = headers(count: 100_001)
        overLimit["X-Pagination-Page-Count"] = "1001"
        for fields in [[:], wrongPage, wrongLimit, wrongPages, overLimit, headers(count: 1)] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "/sync/last_activities", json: activity())
            http.stub(pathSuffix: "/users/me/history", json: "[]", headers: fields)
            do {
                _ = try await snapshot(http)
                XCTFail("Incomplete evidence must fail")
            } catch {
                XCTAssertEqual(error as? TrackerHistoryError, .incompleteSnapshot)
            }
            XCTAssertFalse(http.sentPaths.contains("/sync/playback"))
        }
    }

    func testDuplicateRecordsAndChangingPageTotalsAreRejected() async {
        for changedCount in [101, 102] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "/sync/last_activities", json: activity())
            http.stub(
                pathSuffix: "/users/me/history", json: "[" + (1...100).map { watch($0) }.joined(separator: ",") + "]",
                headers: headers(count: 101)
            )
            http.stub(pathSuffix: "/users/me/history", json: "[\(watch(1))]", headers: headers(page: 2, count: changedCount))
            do { _ = try await snapshot(http); XCTFail("Changed or repeated page must fail") }
            catch { XCTAssertEqual(error as? TrackerHistoryError, .incompleteSnapshot) }
        }
    }

    @MainActor
    func testLongRangeOverlapsLaterPagesButValidatesThemInOrder() async throws {
        let path = "/users/me/history"
        let pages = (1...14).map { page in
            let http = RecordingHTTPClient()
            let rows = (1...250).map { watch((page - 1) * 250 + $0) }.joined(separator: ",")
            http.stub(pathSuffix: path, json: "[\(rows)]", headers: headers(page: page, count: 3500, limit: 250))
            return http
        }
        let overlap = expectation(description: "Page thirteen arrives while page six is pending")
        let (gate, release) = AsyncStream<Void>.makeStream()
        let transport = PagedHistoryHTTP(pages: pages, gate: gate, overlapping: overlap, blockedPage: 6, observedPages: 13...13)
        let client = TraktClient(config: .init(clientID: "fixture"), http: transport, historyRead: .init(cooldown: .init()))
        async let read: [TraktHistoryRecord] = client.paginatedGET(
            path: path, accessToken: "fixture", requiresCompleteEvidence: true,
            query: [URLQueryItem(name: "end_at", value: date)], validateScope: {}
        )
        await fulfillment(of: [overlap], timeout: 5)
        XCTAssertTrue(pages[13].sentPaths.isEmpty)
        release.finish()
        let result = try await read
        XCTAssertEqual(result.map(\.id), Array(1...3500))
    }

    func testOverlappingFilteredPagesAfterRemovalRequireAnIndependentFullRead() async throws {
        let cache = TraktHistoryCache()
        func read(_ http: RecordingHTTPClient) async throws -> TrackerHistorySnapshot {
            try await TraktClient(config: .init(clientID: "fixture"), http: http).historySnapshot(
                accessToken: "fixture", connectionID: "test", cache: cache, cacheScope: "grant", validateScope: {}
            )
        }
        _ = try await read(http(history: "[\(watch())]", historyCount: 1))
        await cache.remove(scope: "grant", group: .movieWatches)
        let transport = RecordingHTTPClient()
        transport.stub(pathSuffix: "/sync/last_activities", json: activity(movieWatch: "2026-10-25T12:00:00Z"))
        let filtered = "/users/me/history/movies"
        let first = "[" + (1...100).map { watch($0) }.joined(separator: ",") + "]"
        transport.stub(pathSuffix: filtered, json: first, headers: headers(count: 101))
        transport.stub(pathSuffix: filtered, json: "[\(watch(100))]", headers: headers(page: 2, count: 101))
        transport.stub(pathSuffix: "/users/me/history", json: "[\(watch(102))]", headers: headers(count: 1))
        let refreshed = try await read(transport)
        XCTAssertEqual(refreshed.observations.map(\.recordID), ["watched/102"])
        XCTAssertEqual(transport.sentPaths, ["/sync/last_activities", filtered, filtered, "/users/me/history", "/sync/last_activities"])
    }

    func testLowerFinalWatchCountRequiresExactMembershipAcrossIndependentDateRanges() async throws {
        let old = (1...100).map { watch($0).replacingOccurrences(of: date, with: "2000-05-01T12:00:00Z") }
        let recent = watch(101).replacingOccurrences(of: date, with: "2090-05-01T12:00:00Z")
        let unexpectedID = recent.replacingOccurrences(of: #""id":101"#, with: #""id":102"#)
        for (lastRange, count, verifyByType, activityChanged) in [
            (recent, 1, false, false), ("", 0, false, false), (unexpectedID, 1, false, false),
            (recent, 1, false, true), (unexpectedID, 1, true, false), (unexpectedID, 1, true, true)
        ] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "/sync/last_activities", json: activity())
            if activityChanged {
                http.stub(pathSuffix: "/sync/last_activities", json: activity("2026-10-24T12:00:01.000Z"))
            }
            let path = "/users/me/history"
            let full = "[" + old.joined(separator: ",") + "]"
            http.stub(pathSuffix: path, json: full, headers: headers(count: 105))
            http.stub(pathSuffix: path, json: "[\(recent)]", headers: headers(page: 2, count: 101))
            http.stub(pathSuffix: path, json: full, headers: headers(count: 100))
            http.stub(pathSuffix: path, json: "[\(lastRange)]", headers: headers(count: count))
            http.stub(pathSuffix: path + "/movies", json: full, headers: headers(count: verifyByType ? 101 : 100))
            if verifyByType {
                http.stub(pathSuffix: path + "/movies", json: "[\(recent)]", headers: headers(page: 2, count: 101))
            }
            http.stub(pathSuffix: path + "/episodes", json: "[]", headers: headers())
            http.stub(pathSuffix: "/sync/playback", json: "[]", headers: headers())
            if (lastRange == recent || verifyByType) && !activityChanged {
                let result = try await snapshot(http)
                XCTAssertEqual(Set(result.observations.map(\.recordID)), Set((1...101).map { "watched/\($0)" }))
            } else {
                do { _ = try await snapshot(http); XCTFail("Missing, substituted or changing history must not authorize sync") }
                catch { XCTAssertEqual(error as? TrackerHistoryError, .incompleteSnapshot) }
                XCTAssertEqual(http.sentPaths.contains("/sync/playback"), activityChanged)
            }
            XCTAssertEqual(http.sent.filter { $0.path == path }.map { $0.queryItems.map(\.name) },
                           [["page", "limit"], ["page", "limit"], ["end_at", "page", "limit"], ["start_at", "page", "limit"]])
            XCTAssertEqual(http.sentPaths.contains(path + "/movies"), lastRange != recent)
        }
    }

    @MainActor
    func testStaleSecondPageRequiresIndependentFullCountAndFirstPageMembership() async throws {
        let path = "/users/me/history"
        let first = (1...250).map { watch($0).replacingOccurrences(of: date, with: "2000-01-01T00:00:00Z") }
        let full = "[" + first.joined(separator: ",") + "]"
        for (staleCount, replacement) in [(250, nil), (250, 999), (251, nil), (251, 999), (257, nil), (257, 999)] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "/sync/last_activities", json: activity())
            http.stub(pathSuffix: path, json: full, headers: headers(count: 251, limit: 250))
            let stale = staleCount == 251 ? watch(250) : (250..<staleCount).map { watch($0 + 1) }.joined(separator: ",")
            http.stub(pathSuffix: path, json: "[\(stale)]", headers: headers(page: 2, count: staleCount, limit: 250))
            let verified = replacement.map { full.replacingOccurrences(of: #""id":1,"#, with: "\"id\":\($0),") } ?? full
            http.stub(pathSuffix: path, json: verified, headers: headers(count: 250, limit: 250))
            http.stub(pathSuffix: path, json: "[\(watch(251))]", headers: headers(count: 1, limit: 250))
            http.stub(pathSuffix: path + "/movies", json: verified, headers: headers(count: 250, limit: 250))
            http.stub(pathSuffix: path + "/episodes", json: "[]", headers: headers(limit: 250))
            http.stub(pathSuffix: "/sync/playback", json: "[]", headers: headers())
            let client = TraktClient(config: .init(clientID: "fixture"), http: http, historyRead: .init(cooldown: .init()))
            do {
                let result = try await client.readHistory(accessToken: "fixture", connectionID: "test", cache: nil,
                                                          cacheScope: nil, policy: .automatic, validateScope: {})
                XCTAssertNil(replacement)
                XCTAssertNotNil(result.snapshot)
                XCTAssertEqual(result.observations.count, 251)
            } catch TrackerHistoryError.incompleteSnapshot {
                XCTAssertNotNil(replacement)
            }
        }
    }

    @MainActor
    func testRangeMismatchRequiresIndependentMovieAndEpisodeVerificationBeforeReadingPauses() async throws {
        let path = "/users/me/history"
        let movies = "[" + (1...250).map {
            watch($0).replacingOccurrences(of: date, with: "2000-01-01T00:00:00Z")
        }.joined(separator: ",") + "]"
        let episode = watch(251, media: #""type":"episode","episode":{"season":1,"number":2,"ids":{"trakt":8}},"show":{"ids":{"trakt":7}}"#)
        for (count, rangeEpisode, typedEpisode, succeeds) in [
            (251, false, true, true), (252, true, true, true), (251, false, false, true), (252, true, false, false)
        ] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "/sync/last_activities", json: activity())
            http.stub(pathSuffix: path, json: movies, headers: headers(count: count, limit: 250))
            http.stub(pathSuffix: path, json: "[]", headers: headers(page: 2, count: 250, limit: 250))
            http.stub(pathSuffix: path, json: movies, headers: headers(count: 250, limit: 250))
            http.stub(pathSuffix: path, json: rangeEpisode ? "[\(episode)]" : "[]",
                      headers: headers(count: rangeEpisode ? 1 : 0, limit: 250))
            http.stub(pathSuffix: path + "/movies", json: movies, headers: headers(count: 250, limit: 250))
            http.stub(pathSuffix: path + "/episodes", json: typedEpisode ? "[\(episode)]" : "[]",
                      headers: headers(count: typedEpisode ? 1 : 0, limit: 250))
            http.stub(pathSuffix: "/sync/playback", json: """
                [{"id":1,"progress":35,"paused_at":"\(date)","type":"movie","movie":{"ids":{"tmdb":42}}}]
                """, headers: headers(count: 1))
            let client = TraktClient(config: .init(clientID: "fixture"), http: http, historyRead: .init(cooldown: .init()))
            do {
                let result = try await client.historySnapshot(accessToken: "fixture", connectionID: "test", validateScope: {})
                XCTAssertTrue(succeeds)
                XCTAssertEqual(result.observations.count, typedEpisode ? 252 : 251)
                XCTAssertEqual(result.observations.contains { $0.recordID == "watched/251" }, typedEpisode)
                XCTAssertTrue(result.observations.contains { $0.recordID == "resume/1" })
            } catch TrackerHistoryError.incompleteSnapshot {
                XCTAssertFalse(succeeds)
            }
            XCTAssertEqual(http.sentPaths.contains("/sync/playback"), succeeds)
        }
    }

    @MainActor
    func testOriginalCountCannotOverrideAdditionalWatchConfirmedByRanges() async throws {
        let path = "/users/me/history"
        let movies = "[" + (1...250).map {
            watch($0).replacingOccurrences(of: date, with: "2000-01-01T00:00:00Z")
        }.joined(separator: ",") + "]"
        let recent = "[\(watch(251)),\(watch(252))]"
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/last_activities", json: activity())
        http.stub(pathSuffix: path, json: movies, headers: headers(count: 251, limit: 250))
        http.stub(pathSuffix: path, json: recent, headers: headers(page: 2, count: 252, limit: 250))
        http.stub(pathSuffix: path, json: movies, headers: headers(count: 250, limit: 250))
        http.stub(pathSuffix: path, json: recent, headers: headers(count: 2, limit: 250))
        http.stub(pathSuffix: path + "/movies", json: movies, headers: headers(count: 251, limit: 250))
        http.stub(pathSuffix: path + "/movies", json: "[\(watch(251))]", headers: headers(page: 2, count: 251, limit: 250))
        http.stub(pathSuffix: path + "/episodes", json: "[]", headers: headers(limit: 250))
        http.stub(pathSuffix: "/sync/playback", json: "[]", headers: headers())
        let client = TraktClient(config: .init(clientID: "fixture"), http: http, historyRead: .init(cooldown: .init()))
        do {
            _ = try await client.historySnapshot(accessToken: "fixture", connectionID: "test", validateScope: {})
            XCTFail("Watch 252 was corroborated by two reads")
        } catch TrackerHistoryError.incompleteSnapshot {}
        XCTAssertTrue(http.sentPaths.contains(path + "/episodes"))
        XCTAssertFalse(http.sentPaths.contains("/sync/playback"))
    }

    @MainActor
    func testMovieRemovalRecoveryCannotDropUnchangedCachedEpisode() async throws {
        let cache = TraktHistoryCache()
        func read(_ transport: RecordingHTTPClient) async throws -> TrackerHistorySnapshot {
            let client = TraktClient(config: .init(clientID: "fixture"), http: transport, historyRead: .init(cooldown: .init()))
            return try await client.historySnapshot(
                accessToken: "fixture", connectionID: "test", cache: cache, cacheScope: "grant", validateScope: {}
            )
        }
        let episode = watch(251, media: #""type":"episode","episode":{"season":1,"number":2,"ids":{"trakt":8}},"show":{"ids":{"trakt":7}}"#)
        _ = try await read(http(history: "[\(watch()),\(episode)]", historyCount: 2, watchLimit: 250))
        await cache.remove(scope: "grant", group: .movieWatches)
        let transport = RecordingHTTPClient()
        let path = "/users/me/history"
        let movies = "[" + (1...250).map {
            watch($0).replacingOccurrences(of: date, with: "2000-01-01T00:00:00Z")
        }.joined(separator: ",") + "]"
        transport.stub(pathSuffix: "/sync/last_activities", json: activity(movieWatch: "2026-10-25T12:00:00Z"))
        transport.stub(pathSuffix: path + "/movies", json: movies, headers: headers(count: 251, limit: 250))
        transport.stub(pathSuffix: path + "/movies", json: "[\(watch(250))]", headers: headers(page: 2, count: 251, limit: 250))
        transport.stub(pathSuffix: path, json: movies, headers: headers(count: 251, limit: 250))
        transport.stub(pathSuffix: path, json: "[]", headers: headers(page: 2, count: 250, limit: 250))
        transport.stub(pathSuffix: path, json: movies, headers: headers(count: 250, limit: 250))
        transport.stub(pathSuffix: path, json: "[]", headers: headers(limit: 250))
        transport.stub(pathSuffix: path + "/movies", json: movies, headers: headers(count: 250, limit: 250))
        transport.stub(pathSuffix: path + "/episodes", json: "[]", headers: headers(limit: 250))
        do {
            _ = try await read(transport)
            XCTFail("The episode activity stamp did not change")
        } catch TrackerHistoryError.incompleteSnapshot {}
        XCTAssertTrue(transport.sentPaths.contains(path + "/episodes"))
        let entries = await cache.load(scope: "grant")
        XCTAssertEqual(entries[.episodeWatches]?.records.map(\.id), [251])
        XCTAssertNil(entries[.movieWatches])
    }

    private func largeHistoryPages(invalidID: Int? = nil, delay: Duration = .zero) -> PagedHistoryHTTP {
        let path = "/users/me/history"
        let ranges = (1...41).map { _ in RecordingHTTPClient() }
        let pages = (1...41).map { number in
            let http = RecordingHTTPClient()
            let first = (number - 1) * 250 + 1
            let records = (first...min(first + 249, 10_070)).map { id in
                let record = id == invalidID ? watch(id, media: #""type":"movie","movie":{"ids":{}}"#) : watch(id)
                return record.replacingOccurrences(of: date, with: id == 1 ? "2000-01-02T00:00:00Z" : "2000-01-01T00:00:00Z")
            }
            let json = "[" + records.joined(separator: ",") + "]"
            let total = number == 41 ? 10_000 : 10_216
            http.stub(pathSuffix: path, json: number == 41 ? "[]" : json, headers: headers(page: number, count: total, limit: 250))
            ranges[number - 1].stub(pathSuffix: path, json: json, headers: headers(page: number, count: 10_070, limit: 250))
            http.stub(pathSuffix: path + "/movies", json: number == 41 ? "[]" : json, headers: headers(page: number, count: total, limit: 250))
            return http
        }
        ranges[0].stub(pathSuffix: path, json: "[]", headers: headers(limit: 250))
        pages[0].stub(pathSuffix: "/sync/last_activities", json: activity())
        pages[0].stub(pathSuffix: "/sync/playback", json: """
            [{"id":1,"progress":35,"paused_at":"\(date)","type":"movie","movie":{"ids":{"tmdb":42}}}]
            """, headers: headers(count: 1))
        return PagedHistoryHTTP(pages: pages, ranges: ranges, delay: delay)
    }

    @MainActor
    func testPerformanceUnchangedCompleteHistory() async throws {
        try PerformanceProbe.requireEnabled()
        let pages = (1...400).map { number in
            let transport = RecordingHTTPClient()
            let start = (number - 1) * 250
            let rows = (1...250).map { watch(start + $0) }
            transport.stub(pathSuffix: "/users/me/history", json: "[" + rows.joined(separator: ",") + "]",
                           headers: headers(page: number, count: 100_000, limit: 250))
            return transport
        }
        pages[0].stub(pathSuffix: "/sync/last_activities", json: activity())
        pages[0].stub(pathSuffix: "/sync/playback", json: "[]", headers: headers())
        let cache = TraktHistoryCache()
        func read() async throws -> TrackerHistorySnapshot {
            let client = TraktClient(config: .init(clientID: "fixture"), http: PagedHistoryHTTP(pages: pages),
                                     historyRead: .init(cooldown: .init()))
            return try await client.historySnapshot(accessToken: "fixture", connectionID: "test", cache: cache,
                                                    cacheScope: "grant", validateScope: {})
        }
        let initial = try await read()
        XCTAssertEqual(initial.observations.map(\.recordID), (1...100_000).map { "watched/\($0)" })
        try await PerformanceProbe.measure(self, scenario: "trakt-history-unchanged") {
            let count = pages[0].sentPaths.count
            let start = ContinuousClock.now
            let refreshed = try await read()
            let elapsed = start.duration(to: .now).components
            XCTAssertEqual(refreshed.observations, initial.observations)
            XCTAssertEqual(Array(pages[0].sentPaths.dropFirst(count)), ["/sync/last_activities"])
            return ["observations": refreshed.observations.count, "requests": pages[0].sentPaths.count - count,
                    "refreshMicros": Int(elapsed.seconds * 1_000_000 + elapsed.attoseconds / 1_000_000_000_000)]
        }
    }

    @MainActor
    func testPerformanceLargeHistoryRecovery() async throws {
        try await PerformanceProbe.measure(self, scenario: "trakt-history-recovery") {
            let transport = self.largeHistoryPages(delay: .milliseconds(12))
            let cache = TraktHistoryCache()
            let client = TraktClient(config: .init(clientID: "fixture"), http: transport,
                                     historyRead: .init(cooldown: .init()))
            func read() async throws -> TrackerWatchHistory.Read {
                try await client.readHistory(accessToken: "fixture", connectionID: "test", cache: cache,
                                             cacheScope: "grant", policy: .automatic, validateScope: {})
            }
            let start = ContinuousClock.now
            let first = try await read()
            let cold = start.duration(to: .now)
            let requests = transport.requests
            let refresh = ContinuousClock.now
            let second = try await read()
            let warm = refresh.duration(to: .now)
            XCTAssertNil(first.snapshot)
            XCTAssertNil(second.snapshot)
            XCTAssertEqual(Set(first.observations.map(\.recordID)), Set((1...10_070).map { "watched/\($0)" } + ["resume/1"]))
            XCTAssertEqual(first.observations, second.observations)
            func micros(_ time: Duration) -> Int {
                Int(time.components.seconds * 1_000_000 + time.components.attoseconds / 1_000_000_000_000)
            }
            return ["coldRequests": requests, "repeatRequests": transport.requests - requests,
                    "observations": second.observations.count, "coldMicros": micros(cold), "repeatMicros": micros(warm)]
        }
    }

    @MainActor
    func testTruncatedEpisodeHistoryStopsAtShiftingCategoryBeforeScanningMovies() async throws {
        let path = "/users/me/history"
        let http = RecordingHTTPClient()
        let episode = #""type":"episode","episode":{"season":1,"number":2,"ids":{"trakt":8}},"show":{"ids":{"trakt":7}}"#
        let rows = (1...250).map { watch($0, media: episode) }.joined(separator: ",")
        http.stub(pathSuffix: path, json: "[\(rows)]", headers: headers(count: 250, limit: 250))
        http.stub(pathSuffix: path, json: "[]", headers: headers(limit: 250))
        http.stub(pathSuffix: path + "/episodes", json: "[\(rows)]", headers: headers(count: 251, limit: 250))
        http.stub(pathSuffix: path + "/episodes", json: "[]", headers: headers(page: 2, count: 250, limit: 250))
        let client = TraktClient(config: .init(clientID: "fixture"), http: http, historyRead: .init(cooldown: .init()))
        let result = try await client.verifyWatchRanges(
            .init(ids: [1, 250], count: 252, disputedIDs: [], truncatedTotal: 250),
            boundary: try XCTUnwrap(TraktClient.parseTimestamp("2026-10-25T00:00:00Z")),
            accessToken: "fixture", policy: .automatic, validateScope: {}
        )
        XCTAssertFalse(result.complete)
        XCTAssertEqual(result.records.map(\.id), Array(1...250))
        XCTAssertFalse(http.sentPaths.contains(path + "/movies"))
    }

    @MainActor
    func testSkippedPagesRequireTheCorrectedMinimumAndNeverAuthorizeWrites() async throws {
        let path = "/users/me/history"
        for count in [1_000, 1_250] {
            let ranges = (1...5).map { _ in RecordingHTTPClient() }
            let pages = (1...6).map { page in
                let http = RecordingHTTPClient()
                let rows = (1...250).map { watch((page - 1) * 250 + $0) }.joined(separator: ",")
                http.stub(pathSuffix: path, json: page == 6 ? "[]" : "[\(rows)]",
                          headers: headers(page: page, count: page == 6 ? 1_250 : 1_500, limit: 250))
                if page <= count / 250 {
                    let pagination = headers(page: page, count: count, limit: 250)
                    ranges[page - 1].stub(pathSuffix: path, json: "[\(rows)]", headers: pagination)
                    http.stub(pathSuffix: path + "/movies", json: "[\(rows)]", headers: pagination)
                }
                return http
            }
            ranges[0].stub(pathSuffix: path, json: "[]", headers: headers(limit: 250))
            pages[0].stub(pathSuffix: path + "/episodes", json: "[]", headers: headers(limit: 250))
            pages[0].stub(pathSuffix: "/sync/last_activities", json: activity())
            pages[0].stub(pathSuffix: "/sync/playback", json: "[]", headers: headers())
            let client = TraktClient(config: .init(clientID: "fixture"), http: PagedHistoryHTTP(pages: pages, ranges: ranges),
                                     historyRead: .init(cooldown: .init()))
            do {
                let result = try await client.readHistory(accessToken: "fixture", connectionID: "test", cache: nil,
                                                          cacheScope: nil, policy: .automatic, validateScope: {})
                XCTAssertEqual(count, 1_250)
                XCTAssertEqual(result.observations.count, count)
                XCTAssertNil(result.snapshot)
            } catch TrackerHistoryError.incompleteSnapshot {
                XCTAssertEqual(count, 1_000)
                XCTAssertFalse(pages[0].sentPaths.contains("/sync/playback"))
            }
            XCTAssertFalse(pages[4].sentPaths.contains(path))
        }
    }

    @MainActor
    func testRelaunchReusesPartialHistoryOnlyAfterLiveActivityForTheSameActivation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date()
        func read(_ http: RecordingHTTPClient, policy: TraktHistoryReadPolicy = .automatic,
                  activation: String = "first", age: TimeInterval = 0) async throws -> TrackerWatchHistory.Read {
            try await TraktClient(config: .init(clientID: "fixture"), http: http).readHistory(
                accessToken: "fixture", connectionID: UUID().uuidString,
                cache: TraktHistoryCache(directory: directory, now: { start.addingTimeInterval(age) }), cacheScope: "grant",
                policy: policy, admission: activation, validateScope: {}
            )
        }
        let invalid = watch(2, media: #""type":"movie","movie":{"ids":{}}"#)
        let initial = try await read(http(history: "[\(watch()),\(invalid)]", historyCount: 2))
        XCTAssertNil(initial.snapshot)
        let live = http()
        let restored = try await read(live, age: 899)
        XCTAssertNil(restored.snapshot)
        XCTAssertEqual(restored.observations.map(\.recordID), ["watched/1"])
        XCTAssertEqual(live.sentPaths, ["/sync/last_activities"])

        let pause = #"{"id":1,"progress":35,"paused_at":"\#(date)","type":"movie","movie":{"ids":{"tmdb":42}}}"#
        let reconciled = try await read(http(resume: "[\(pause)]", resumeCount: 1), policy: .reconcilePauses, age: 899)
        let reopened = try await read(http(), age: 899)
        XCTAssertEqual(reopened.observations.map(\.recordID), ["watched/1", "resume/1"])
        XCTAssertEqual(reopened.observations, reconciled.observations)
        let expired = try await read(http(), age: 900)
        XCTAssertNotNil(expired.snapshot, "Refreshing playback must not extend the lifetime of partial watches")
        try FileManager.default.removeItem(at: directory)
        _ = try await read(http(history: "[\(watch()),\(invalid)]", historyCount: 2))

        let denied = RecordingHTTPClient()
        denied.stub(pathSuffix: "/sync/last_activities", json: "{}", status: 401)
        do { _ = try await read(denied); XCTFail("A baseline is not an offline snapshot") }
        catch AppError.unauthorized {}
        for (policy, activation, age) in [(TraktHistoryReadPolicy.retry, "first", 0.0), (.complete, "first", 0),
                                           (.automatic, "second", 0), (.automatic, "first", 900), (.automatic, "first", -1)] {
            let fresh = http(history: "[\(watch(3))]", historyCount: 1)
            let result = try await read(fresh, policy: policy, activation: activation, age: age)
            XCTAssertEqual(result.snapshot?.observations.map(\.recordID), ["watched/3"])
            XCTAssertTrue(fresh.sentPaths.contains("/users/me/history"))
            try FileManager.default.removeItem(at: directory)
            _ = try await read(http(history: "[\(watch()),\(invalid)]", historyCount: 2))
        }
        let moved = RecordingHTTPClient()
        moved.stub(pathSuffix: "/sync/last_activities", json: activity(movieWatch: "2026-10-25T12:00:00Z"))
        moved.stub(pathSuffix: "/users/me/history", json: "[]", headers: headers())
        moved.stub(pathSuffix: "/sync/playback", json: "[]", headers: headers())
        let updated = try await read(moved)
        XCTAssertTrue(updated.observations.isEmpty)
        XCTAssertNotNil(updated.snapshot)
    }

    @MainActor
    func testColdPreviewUsesOnlyRecentEvidenceAndNeverReplacesTheFullRead() async throws {
        var transport = largeHistoryPages()
        let cache = TraktHistoryCache()
        let preview = expectation(description: "Recent pause delivered before the history tail")
        let (gate, release) = AsyncStream<Void>.makeStream()
        transport.gate = gate
        let client = TraktClient(config: .init(clientID: "fixture"), http: transport, historyRead: .init(cooldown: .init()))
        async let read = client.readHistory(
            accessToken: "fixture", connectionID: "test", cache: cache, cacheScope: "grant", policy: .automatic,
            onRecent: { recent, after in
                XCTAssertNil(recent.snapshot)
                XCTAssertEqual(after, TraktClient.parseTimestamp("2000-01-01T00:00:00Z"))
                XCTAssertEqual(recent.observations.map(\.recordID), ["watched/1", "resume/1"])
                preview.fulfill()
                try? await Task.sleep(for: .seconds(5))
                XCTAssertTrue(Task.isCancelled)
            }, validateScope: {}
        )
        await fulfillment(of: [preview], timeout: 5)
        XCTAssertTrue(transport.ranges[5].sentPaths.isEmpty)
        let stored = await cache.load(scope: "grant")
        XCTAssertTrue(stored.isEmpty)
        release.finish()
        let result = try await read
        XCTAssertFalse(transport.ranges[5].sentPaths.isEmpty)
        XCTAssertEqual(result.observations.count, 10_071)
        XCTAssertEqual(transport.pages[0].sentPaths.filter { $0 == "/sync/playback" }.count, 1)
    }

    func testRecentPreviewWithholdsBoundaryTiesOlderPausesAndUnsortedHistory() throws {
        let older = "2026-10-23T12:00:00Z"
        let json = "[\(watch()),\(watch(2).replacingOccurrences(of: date, with: older))]"
        let page = try TraktHistoryReadPolicy.automatic.decodePage(Data(json.utf8))
        let pauses = try [older, "2026-10-22T12:00:00Z"].map {
            try TrackerHistoryObservation(recordID: $0, kind: .movie, identities: [.external(source: "tmdb", value: "2")],
                                          fact: .pausedProgress(40, at: TraktClient.parseTimestamp($0)))
        }
        XCTAssertNil(TraktClient.recentHistory(page, pauses: pauses))
        XCTAssertNil(TraktClient.recentHistory(Array(page.reversed()), pauses: pauses))
        let newest = try TrackerHistoryObservation(recordID: "recent", kind: .movie,
            identities: [.external(source: "tmdb", value: "2")], fact: .pausedProgress(40, at: TraktClient.parseTimestamp(date)))
        let recent = try XCTUnwrap(TraktClient.recentHistory(page, pauses: pauses + [newest]))
        XCTAssertEqual(recent.after, TraktClient.parseTimestamp(older))
        XCTAssertEqual(recent.observations.map(\.recordID), ["watched/1", "recent"])
    }

    func testUnresolvedEpisodeBlocksOlderMoviesAndNonPlayablePauses() throws {
        let episode = watch(media: #""type":"episode","episode":{"season":1,"number":1,"ids":{}},"show":{"ids":{"trakt":7}}"#)
        let boundary = watch(2).replacingOccurrences(of: date, with: "2026-10-20T12:00:00Z")
        let page = try TraktHistoryReadPolicy.automatic.decodePage(Data("[\(episode),\(boundary)]".utf8))
        let pauses = try [("2026-10-23T12:00:00Z", 40.0), (date, 30), ("2026-10-25T12:00:00Z", 100)].map { stamp, percent in
            try TrackerHistoryObservation(recordID: stamp, kind: .movie, identities: [.external(source: "tmdb", value: "2")],
                                          fact: .pausedProgress(percent, at: TraktClient.parseTimestamp(stamp)))
        }
        XCTAssertNil(TraktClient.recentHistory(page, pauses: pauses))
    }

    func testTiedShowsSkipPreviewUnlessAPauseCanLead() throws {
        let episode = watch(media: #""type":"episode","episode":{"season":1,"number":1,"ids":{}},"show":{"ids":{"trakt":7}}"#)
        let peer = watch(2, media: #""type":"episode","episode":{"season":1,"number":1,"ids":{}},"show":{"ids":{"trakt":8}}"#)
        let boundary = watch(3).replacingOccurrences(of: date, with: "2026-10-20T12:00:00Z")
        let page = try TraktHistoryReadPolicy.automatic.decodePage(Data("[\(episode),\(peer),\(boundary)]".utf8))
        let show = [page[0]]
        XCTAssertNil(TraktClient.recentHistory(page, pauses: [], show: show))
        let pause = try TrackerHistoryObservation(recordID: "resume/2", kind: .episode,
            identities: [.external(source: "series-trakt:s1e2", value: "7")],
            season: 1, episode: 2, fact: .pausedProgress(45, at: .distantFuture))
        XCTAssertNotNil(TraktClient.recentHistory(page, pauses: [pause], show: show))
    }

    @MainActor
    func testUpcomingCanCheckBoundaryTiesButRequiresCompleteCurrentShowHistory() async throws {
        let first = watch(media: #""type":"episode","episode":{"season":1,"number":1,"ids":{}},"show":{"ids":{"trakt":7}}"#)
        let peer = watch(2, media: #""type":"episode","episode":{"season":1,"number":2,"ids":{}},"show":{"ids":{"trakt":8}}"#)
        let older = watch(3, media: #""type":"episode","episode":{"season":2,"number":1,"ids":{}},"show":{"ids":{"trakt":7}}"#)
        let page = try TraktHistoryReadPolicy.automatic.decodePage(Data("[\(first),\(peer)]".utf8))
        let paused = try TrackerHistoryObservation(recordID: "resume/1", kind: .episode,
            identities: [.external(source: "series-trakt:s1e3", value: "8")],
            season: 1, episode: 3, fact: .pausedProgress(20, at: .now))
        for (count, current) in [(2, true), (251, true), (2, false)] {
            let transport = RecordingHTTPClient()
            transport.stub(pathSuffix: "/users/me/history/shows/7", json: "[\(first),\(older)]", headers: headers(count: count, limit: 250))
            let client = TraktClient(config: .init(clientID: "fixture"), http: transport, historyRead: .init(cooldown: .init()))
            let seed = try XCTUnwrap(client.upcomingPage(page, pauses: [paused], token: "fixture",
                                                        checkCurrency: { current }, validate: {}))
            XCTAssertEqual(seed.shows, [[.external(source: "trakt", value: "7")]])
            let result = try await seed.verifiedWatches(seed.shows[0])
            XCTAssertEqual(result.map(\.recordID), current && count == 2 ? ["watched/1", "watched/3"] : [])
        }
    }

    func testOptionalPreviewActivityOutageSkipsPublicationButScopeLossPropagates() async throws {
        let page = try TraktHistoryReadPolicy.automatic.decodePage(Data("[\(watch())]".utf8))
        let pause = try TrackerHistoryObservation(recordID: "resume/1", kind: .movie,
            identities: [.external(source: "tmdb", value: "2")], fact: .pausedProgress(40, at: .distantFuture))
        let client = TraktClient(config: .init(clientID: "fixture"), http: RecordingHTTPClient())
        for revoked in [false, true] {
            do {
                try await client.publishRecent(page, pauses: [pause], token: "fixture", checkCurrency: {
                    if revoked { throw TrackerHistoryError.scopeChanged }
                    throw URLError(.timedOut)
                }, validate: {}, publish: { _, _ in XCTFail("Unvalidated preview") }, connectionID: "viewer")
                XCTAssertFalse(revoked)
            } catch TrackerHistoryError.scopeChanged { XCTAssertTrue(revoked) }
        }
    }

    @MainActor
    func testRewatchCannotSuggestAnAlreadyPlayedSuccessorDuringColdLoad() async throws {
        func episode(_ number: Int) -> String {
            watch(number, media: """
                "type":"episode","episode":{"season":1,"number":\(number),"ids":{}},"show":{"ids":{"trakt":7}}
                """)
        }
        let older = "2026-10-20T12:00:00Z"
        let second = episode(2).replacingOccurrences(of: date, with: older)
        let boundary = watch(3).replacingOccurrences(of: date, with: "2026-10-23T12:00:00Z")
        let page = try TraktHistoryReadPolicy.automatic.decodePage(Data("[\(episode(1)),\(boundary)]".utf8))
        let path = "/users/me/history/shows/7"
        for count in [2, 251] {
            let transport = RecordingHTTPClient()
            transport.stub(pathSuffix: path, json: "[\(episode(1)),\(second)]", headers: headers(count: count, limit: 250))
            let client = TraktClient(config: .init(clientID: "fixture"), http: transport, historyRead: .init(cooldown: .init()))
            let show = try await client.leadingShowHistory(page, token: "fixture", validate: {})
            let pause = try TrackerHistoryObservation(recordID: "resume/3", kind: .episode,
                identities: [.external(source: "series-trakt:s1e3", value: "7")],
                season: 1, episode: 3, fact: .pausedProgress(45, at: TraktClient.parseTimestamp(older)))
            let recent = TraktClient.recentHistory(page, pauses: [pause], show: show)
            XCTAssertEqual(transport.sentPaths, [path])
            XCTAssertEqual(recent?.observations.compactMap(\.episode), count == 2 ? [1, 2, 3] : nil)
        }
    }

    @MainActor
    func testLargeHistoryReusesOnlyDisplayEvidenceUntilWatchesChange() async throws {
        let path = "/users/me/history"
        let transport = largeHistoryPages(invalidID: 10_069)
        let pages = transport.pages
        let cache = TraktHistoryCache()
        let client = TraktClient(config: .init(clientID: "fixture"), http: transport,
                                 historyRead: .init(cooldown: .init()))
        let read = try await client.readHistory(accessToken: "fixture", connectionID: "test", cache: cache,
                                                cacheScope: "grant", policy: .automatic, validateScope: {})
        XCTAssertNil(read.snapshot)
        let valid = (1...10_070).filter { $0 != 10_069 }
        XCTAssertEqual(Set(read.observations.map(\.recordID)), Set(valid.map { "watched/\($0)" } + ["resume/1"]))
        XCTAssertFalse(pages[20].sentPaths.contains(path))
        XCTAssertEqual(transport.ranges[20].sentPaths, [path])
        XCTAssertTrue(pages[40].sentPaths.contains(path + "/movies"))
        XCTAssertFalse(pages[20].sentPaths.contains(path + "/movies"), "A stale category total should stop the scan early")
        let cached = await cache.load(scope: "grant")
        XCTAssertTrue(cached.isEmpty)

        let repeatRead = RecordingHTTPClient()
        repeatRead.stub(pathSuffix: "/sync/last_activities", json: activity())
        let repeated = try await TraktClient(config: .init(clientID: "fixture"), http: repeatRead).readHistory(
            accessToken: "fixture", connectionID: "test", cache: cache, cacheScope: "grant",
            policy: .automatic, validateScope: {}
        )
        XCTAssertNil(repeated.snapshot)
        XCTAssertEqual(repeated.observations, read.observations)
        XCTAssertEqual(repeatRead.sentPaths, ["/sync/last_activities"])

        let moved = "2026-10-25T12:00:00Z"
        let paused = RecordingHTTPClient()
        paused.stub(pathSuffix: "/sync/last_activities", json: activity(moviePause: moved))
        paused.stub(pathSuffix: "/sync/playback/movies", json: "[]", headers: headers())
        let cleared = try await TraktClient(config: .init(clientID: "fixture"), http: paused).readHistory(
            accessToken: "fixture", connectionID: "test", cache: cache, cacheScope: "grant",
            policy: .automatic, validateScope: {}
        )
        XCTAssertNil(cleared.snapshot)
        XCTAssertEqual(cleared.observations.count, valid.count)
        let pauses = try lastRead()
        XCTAssertEqual(pauses["mode"] as? String, "refreshedPauses")
        XCTAssertEqual(pauses["watchGroupsRead"] as? Int, 0)
        XCTAssertEqual(pauses["pauseGroupsRead"] as? Int, 1)
        XCTAssertEqual(paused.sentPaths, ["/sync/last_activities", "/sync/playback/movies", "/sync/last_activities"])

        let updated = RecordingHTTPClient()
        updated.stub(pathSuffix: "/sync/last_activities", json: activity(movieWatch: moved))
        updated.stub(pathSuffix: path, json: "[]", headers: headers())
        updated.stub(pathSuffix: "/sync/playback", json: "[]", headers: headers())
        let complete = try await TraktClient(config: .init(clientID: "fixture"), http: updated).readHistory(
            accessToken: "fixture", connectionID: "test", cache: cache, cacheScope: "grant",
            policy: .automatic, validateScope: {}
        )
        XCTAssertNotNil(complete.snapshot)
        XCTAssertTrue(complete.observations.isEmpty)
        XCTAssertTrue(updated.sentPaths.contains(path))
    }

    @MainActor
    func testDisplayRecoveryStillRequiresStableActivityAndCompletePlayback() async throws {
        let path = "/users/me/history"
        let movies = "[" + (1...250).map {
            watch($0).replacingOccurrences(of: date, with: "2000-01-01T00:00:00Z")
        }.joined(separator: ",") + "]"
        for changed in [false, true] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "/sync/last_activities", json: activity())
            if changed { http.stub(pathSuffix: "/sync/last_activities", json: activity("2026-10-25T12:00:00Z")) }
            http.stub(pathSuffix: path, json: movies, headers: headers(count: 251, limit: 250))
            http.stub(pathSuffix: path, json: "[]", headers: headers(page: 2, count: 250, limit: 250))
            http.stub(pathSuffix: path, json: movies, headers: headers(count: 250, limit: 250))
            http.stub(pathSuffix: path, json: "[]", headers: headers(limit: 250))
            http.stub(pathSuffix: path + "/movies", json: movies, headers: headers(count: 251, limit: 250))
            http.stub(pathSuffix: path + "/movies", json: "[]", headers: headers(page: 2, count: 250, limit: 250))
            http.stub(pathSuffix: "/sync/playback", json: "[]", headers: headers(count: changed ? 0 : 1))
            let client = TraktClient(config: .init(clientID: "fixture"), http: http, historyRead: .init(cooldown: .init()))
            do {
                _ = try await client.readHistory(accessToken: "fixture", connectionID: "test", cache: nil,
                                                 cacheScope: nil, policy: .automatic, validateScope: {})
                XCTFail("Partial watches cannot bypass playback or activity validation")
            } catch TrackerHistoryError.incompleteSnapshot {}
            XCTAssertEqual(http.sentPaths.last, changed ? "/sync/last_activities" : "/sync/playback")
        }
    }

    func testActivityChangesInvalidateTheWholeSnapshot() async {
        let http = http(history: "[\(watch())]", historyCount: 1)
        http.stub(pathSuffix: "/sync/last_activities", json: activity("2026-10-24T12:00:01.000Z"))
        do { _ = try await snapshot(http); XCTFail("Concurrent tracker activity must invalidate the comparison") }
        catch { XCTAssertEqual(error as? TrackerHistoryError, .incompleteSnapshot) }
    }

    func testMalformedRecordsAreNotSilentlyDropped() async {
        let records = [
            watch(0), watch(media: #""type":"movie","movie":{"ids":{"tmdb":-1}}"#),
            watch(media: #""type":"movie","movie":{"ids":{}}"#),
            watch(media: #""type":"show","show":{"ids":{"tmdb":1}}"#),
            watch().replacingOccurrences(of: date, with: "not-a-date"),
            watch().replacingOccurrences(of: #""action":"watch""#, with: #""action":"unknown""#),
            watch(media: #""type":"episode","episode":{"season":1,"ids":{"tmdb":2}},"show":{"ids":{"tmdb":1}}"#)
        ]
        for record in records {
            do {
                _ = try await snapshot(http(history: "[\(record)]", historyCount: 1))
                XCTFail("Malformed record must not become an empty comparison")
            } catch { XCTAssertEqual(error as? TrackerHistoryError, .invalidObservation) }
        }
    }

    func testInvalidWatchesAreDisplayOnlyEvenWhenPageTotalsAgree() async throws {
        let unsupported = watch(2, media: #""type":"show","show":{"ids":{"tmdb":1}}"#)
        let invalid = watch(3, media: #""type":"episode","episode":{"season":1,"number":0,"ids":{"tmdb":2}},"show":{"ids":{"tmdb":1}}"#)
        let history = "[\(watch()),\(unsupported),\(invalid)]"
        let transport = http(history: history, historyCount: 3)
        let client = TraktClient(config: .init(clientID: "fixture"), http: transport)
        let cache = TraktHistoryCache()
        let read = try await client.readHistory(
            accessToken: "fixture", connectionID: "test", cache: cache, cacheScope: "grant",
            policy: .automatic, validateScope: {}
        )
        XCTAssertNil(read.snapshot)
        XCTAssertEqual(read.observations.map(\.recordID), ["watched/1"])
        let cached = await cache.load(scope: "grant")
        XCTAssertTrue(cached.isEmpty)
        do {
            _ = try await client.historySnapshot(accessToken: "fixture", connectionID: "test",
                                                 cache: cache, cacheScope: "grant", validateScope: {})
            XCTFail("Display-only records must not authorize sync")
        } catch TrackerHistoryError.invalidObservation {}
    }

    @MainActor
    func testStableCategoryConsumesPrefetchedTailOnceInOrder() async throws {
        let path = "/users/me/history/episodes"
        let pages = (1...9).map { page in
            let http = RecordingHTTPClient()
            let ids = ((page - 1) * 250 + 1)...min(2001, page * 250)
            let rows = ids.map { watch($0) }.joined(separator: ",")
            http.stub(pathSuffix: path, json: "[\(rows)]", headers: headers(page: page, count: 2001, limit: 250))
            return http
        }
        let client = TraktClient(config: .init(clientID: "fixture"), http: PagedHistoryHTTP(pages: pages),
                                 historyRead: .init(cooldown: .init()))
        let rows: [TraktHistoryRecord] = try await client.paginatedGET(
            path: path, accessToken: "fixture", requiresCompleteEvidence: true,
            reportFilteredPaginationChange: true, validateScope: {}
        )
        XCTAssertEqual(rows.map(\.id), Array(1...2001))
        XCTAssertTrue(pages.allSatisfy { $0.sentPaths == [path] })
    }

    @MainActor
    func testCategoryCorrectionPrecedesLaterMissingPageButNeverOverridesDenial() async throws {
        let path = "/users/me/history/movies"
        for status in [404, 401] {
            let pages = (1...9).map { page in
                let http = RecordingHTTPClient()
                let rows = page == 1 ? (1...250).map { watch($0) }.joined(separator: ",") : ""
                http.stub(pathSuffix: path, json: "[\(rows)]", status: page == 3 ? status : 200,
                          headers: headers(page: page, count: page == 1 ? 2250 : 250, limit: 250))
                return http
            }
            let client = TraktClient(config: .init(clientID: "fixture"), http: PagedHistoryHTTP(pages: pages),
                                     historyRead: .init(cooldown: .init()))
            do {
                let _: [TraktHistoryRecord] = try await client.paginatedGET(
                    path: path, accessToken: "fixture", requiresCompleteEvidence: true,
                    reportFilteredPaginationChange: true, validateScope: {}
                )
                XCTFail("The category changed during the read")
            } catch is TraktFilteredPaginationChanged {
                XCTAssertEqual(status, 404)
            } catch AppError.unauthorized {
                XCTAssertEqual(status, 401)
            }
            XCTAssertEqual(pages[2].sentPaths, [path])
        }
    }

    func testMalformedOptionalIDDoesNotResurrectAnOlderPause() async throws {
        let completion = watch(1, media: #""type":"movie","movie":{"ids":{"tmdb":42,"imdb":"bad"}}"#)
        for offset in [-1, 0, 1] {
            let pauseDate = try XCTUnwrap(TraktClient.parseTimestamp(date)).addingTimeInterval(Double(offset))
            let paused = #"{"id":2,"progress":35,"paused_at":"\#(pauseDate.formatted(.iso8601))","type":"movie","movie":{"ids":{"tmdb":42}}}"#
            let transport = http(history: "[\(completion)]", historyCount: 1, resume: "[\(paused)]", resumeCount: 1)
            let client = TraktClient(config: .init(clientID: "fixture"), http: transport)
            let read = try await client.readHistory(accessToken: "fixture", connectionID: "test", cache: nil,
                                                    cacheScope: nil, policy: .automatic, validateScope: {})
            XCTAssertNil(read.snapshot)
            let movie = MediaItem(id: "movie", title: "Movie", kind: .movie, runtime: 1000, providerIDs: ["Tmdb": "42"])
            let projected = TrackerWatchHistory.Index(reads: [read]).project(movie)
            XCTAssertEqual(projected.isPlayed, offset <= 0)
            XCTAssertEqual(projected.resumePosition, offset > 0 ? 350 : nil)
        }
    }

    func testBadRecordCannotHideOtherPausesOrBecomeAnEmptySuccess() async throws {
        let invalid = watch(1, media: #""type":"movie","movie":{"ids":{"imdb":"bad"}}"#)
        let paused = #"{"id":2,"progress":41,"paused_at":"\#(date)","type":"movie","movie":{"ids":{"tmdb":42}}}"#
        let badPause = paused.replacingOccurrences(of: #""id":2,"progress":41"#, with: #""id":3,"progress":101"#)
        for validPause in [false, true] {
            let transport = http(history: "[\(invalid)]", historyCount: 1,
                                 resume: validPause ? "[\(badPause),\(paused)]" : "[\(badPause)]",
                                 resumeCount: validPause ? 2 : 1)
            let client = TraktClient(config: .init(clientID: "fixture"), http: transport)
            do {
                let read = try await client.readHistory(accessToken: "fixture", connectionID: "test", cache: nil,
                                                        cacheScope: nil, policy: .automatic, validateScope: {})
                XCTAssertTrue(validPause)
                XCTAssertNil(read.snapshot)
                XCTAssertEqual(read.observations.map(\.recordID), ["resume/2"])
            } catch TrackerHistoryError.invalidObservation {
                XCTAssertFalse(validPause)
            }
            XCTAssertEqual(transport.sentPaths.last, "/sync/last_activities")
        }
    }

    @MainActor
    func testMalformedFieldsPreserveOtherRecordsAtEveryPagePositionForDisplayOnly() async throws {
        let pause = #"{"id":1,"progress":41,"paused_at":"\#(date)","type":"movie","movie":{"ids":{"tmdb":42}}}"#
        let watches = (1...250).map { watch($0) }
        let pauses = (1...100).map { pause.replacingOccurrences(of: #""id":1,"#, with: "\"id\":\($0),") }
        var failures = 0
        for playback in [false, true] {
            let rows = playback ? pauses : watches
            for index in rows.indices {
                var damaged = rows
                if playback {
                    damaged[index] = rows[index].replacingOccurrences(of: #""progress":41"#, with: #""progress":"bad""#)
                } else {
                    damaged[index] = watch(index + 1, media: #""type":"movie","movie":{"ids":{"tmdb":[]}}"#)
                }
                let transport = http(history: "[" + (playback ? [watch()] : damaged).joined(separator: ",") + "]",
                                     historyCount: playback ? 1 : rows.count,
                                     resume: "[" + (playback ? damaged : [pause]).joined(separator: ",") + "]",
                                     resumeCount: playback ? rows.count : 1, watchLimit: 250)
                let client = TraktClient(config: .init(clientID: "fixture"), http: transport,
                                         historyRead: .init(cooldown: .init()))
                let cache = TraktHistoryCache()
                do {
                    let result = try await client.readHistory(accessToken: "fixture", connectionID: "test", cache: cache,
                                                              cacheScope: "grant", policy: .retry, validateScope: {})
                    let other = playback ? "watched/1" : "resume/1"
                    let expected = rows.indices.filter { $0 != index }.map { "\(playback ? "resume" : "watched")/\($0 + 1)" }
                    XCTAssertNil(result.snapshot)
                    XCTAssertEqual(Set(result.observations.map(\.recordID)), Set(expected + [other]))
                    let saved = await cache.load(scope: "grant")
                    XCTAssertTrue(saved.isEmpty)
                } catch AppError.decoding { failures += 1 }
                if index == 0 {
                    do {
                        _ = try await client.historySnapshot(accessToken: "fixture", connectionID: "test", cache: cache,
                                                             cacheScope: "grant", validateScope: {})
                        XCTFail("A damaged row must not authorize writes")
                    } catch AppError.decoding {}
                }
            }
        }
        XCTAssertEqual(failures, 0, "Failed display reads across 250 watch and 100 pause positions")
    }

    @MainActor
    func testTransientPageRecoveryIsBoundedAndHonorsServerBackoff() async throws {
        for status in [500, 502, 503, 504, 401, 403] {
            for backoff in [false, true] {
                let path = "/users/me/history"
                let transport = RecordingHTTPClient()
                transport.stub(pathSuffix: "/sync/last_activities", json: activity())
                transport.stub(pathSuffix: path, json: "{}", status: status, headers: backoff ? ["Retry-After": "60"] : [:])
                transport.stub(pathSuffix: path, json: "[\(watch())]", headers: headers(count: 1, limit: 250))
                transport.stub(pathSuffix: "/sync/playback", json: "[]", headers: headers())
                let client = TraktClient(config: .init(clientID: "fixture"), http: transport, historyRead: .init(cooldown: .init()))
                let recoverable = status >= 500 && !backoff
                do {
                    let result = try await client.historySnapshot(accessToken: "fixture", connectionID: "test", validateScope: {})
                    XCTAssertTrue(recoverable)
                    XCTAssertEqual(result.observations.map(\.recordID), ["watched/1"])
                } catch let error as AppError {
                    XCTAssertFalse(recoverable)
                    XCTAssertEqual(error, status >= 500 ? .invalidResponse : .unauthorized)
                }
                XCTAssertEqual(transport.sentPaths.filter { $0 == path }.count, recoverable ? 2 : 1)
            }
        }
        let down = RecordingHTTPClient()
        down.stub(pathSuffix: "/sync/last_activities", json: "{}", status: 503)
        let client = TraktClient(config: .init(clientID: "fixture"), http: down, historyRead: .init(cooldown: .init()))
        do {
            _ = try await client.historySnapshot(accessToken: "fixture", connectionID: "test", validateScope: {})
            XCTFail("Persistent outage")
        } catch AppError.invalidResponse {}
        XCTAssertEqual(down.sentPaths.count, 2)
    }

    func testUnchangedSnapshotRevalidatesWithCurrentConnectionAndTransport() async throws {
        let cache = TraktHistoryCache()
        func read(_ transport: RecordingHTTPClient, connection: String) async throws -> TrackerHistorySnapshot {
            try await TraktClient(config: .init(clientID: "fixture"), http: transport).historySnapshot(
                accessToken: "fixture", connectionID: connection, cache: cache, cacheScope: "account", validateScope: {}
            )
        }
        let first = http(history: "[\(watch())]", historyCount: 1)
        _ = try await read(first, connection: "first")
        for connection in ["first", "second"] {
            let current = RecordingHTTPClient()
            current.stub(pathSuffix: "/sync/last_activities", json: activity())
            current.stub(pathSuffix: "/sync/last_activities", json: activity("2026-10-25T12:00:00Z"))
            let result = try await read(current, connection: connection)
            XCTAssertEqual(result.connectionID, connection)
            XCTAssertEqual(result.observations.map(\.recordID), ["watched/1"])
            let check = try XCTUnwrap(result.isStillCurrent)
            let valid = try await check()
            XCTAssertFalse(valid)
            XCTAssertEqual(current.sentPaths, ["/sync/last_activities", "/sync/last_activities"])
        }
        await cache.remove(scope: "account")
        let empty = try await read(http(), connection: "second")
        XCTAssertTrue(empty.observations.isEmpty)
    }

    func testWrongTypedAliasCannotResurrectPauseOrRelaxRecordIdentity() async throws {
        let pause = #"{"id":2,"progress":35,"paused_at":"\#(date)","type":"movie","movie":{"ids":{"tmdb":42}}}"#
        for value in ["42.5", "9223372036854775808", "[]"] {
            let completion = watch(media: #""type":"movie","show":null,"movie":{"ids":{"tmdb":42,"tvdb":\#(value)}}"#)
            let transport = http(history: "[\(completion)]", historyCount: 1, resume: "[\(pause)]", resumeCount: 1)
            let client = TraktClient(config: .init(clientID: "fixture"), http: transport)
            let read = try await client.readHistory(accessToken: "fixture", connectionID: "test", cache: nil,
                                                    cacheScope: nil, policy: .automatic, validateScope: {})
            XCTAssertNil(read.snapshot)
            let item = MediaItem(id: "movie", title: "Movie", kind: .movie, runtime: 1000, providerIDs: ["Tmdb": "42"])
            XCTAssertTrue(TrackerWatchHistory.Index(reads: [read]).project(item).isPlayed)
            let broken = completion.replacingOccurrences(of: #""id":1,"#, with: "\"id\":\(value),")
            let missingID = http(history: "[\(broken)]", historyCount: 1, resume: "[\(pause)]", resumeCount: 1)
            do {
                _ = try await TraktClient(config: .init(clientID: "fixture"), http: missingID).readHistory(
                    accessToken: "fixture", connectionID: "test", cache: nil, cacheScope: nil, policy: .retry, validateScope: {}
                )
                XCTFail("A malformed record ID cannot establish pagination membership")
            } catch AppError.decoding {}
        }
    }

    func testUnreadableTypesPreserveOtherWatchesAndPausesForDisplayOnly() async throws {
        let pause = #"{"id":1,"progress":35,"paused_at":"\#(date)","type":"movie","movie":{"ids":{"tmdb":42}}}"#
        for row in [#"{"id":2}"#, #"{"id":2,"type":null}"#, #"{"id":2,"type":[]}"#] {
            let transport = http(history: "[\(watch()),\(row)]", historyCount: 2, resume: "[\(row),\(pause)]", resumeCount: 2)
            let client = TraktClient(config: .init(clientID: "fixture"), http: transport)
            let read = try await client.readHistory(accessToken: "fixture", connectionID: "test", cache: nil,
                                                    cacheScope: nil, policy: .automatic, validateScope: {})
            XCTAssertNil(read.snapshot)
            XCTAssertEqual(read.observations.map(\.recordID), ["watched/1", "resume/1"])
            do {
                _ = try await snapshot(transport)
                XCTFail("An unreadable type cannot authorize writes")
            } catch AppError.decoding {}
        }
    }

    func testPostWritePauseRemovalRechecksWatchesBeforeActivityAdvances() async throws {
        let pause = #"{"id":1,"progress":35,"paused_at":"\#(date)","type":"movie","movie":{"ids":{"tmdb":42}}}"#
        let replacement = pause.replacingOccurrences(of: #""id":1"#, with: #""id":2"#)
            .replacingOccurrences(of: #""tmdb":42"#, with: #""tmdb":43"#)
        let invalid = watch(7, media: #""type":"unknown""#)
        let completion = watch(8, media: #""type":"movie","movie":{"ids":{"tmdb":42}}"#)
        for replaced in [false, true] {
            let cache = TraktHistoryCache()
            let first = http(history: "[\(invalid)]", historyCount: 1, resume: "[\(pause)]", resumeCount: 1)
            _ = try await TraktClient(config: .init(clientID: "fixture"), http: first).readHistory(
                accessToken: "fixture", connectionID: "test", cache: cache, cacheScope: "grant", policy: .retry, validateScope: {}
            )
            let next = http(history: "[\(invalid),\(completion)]", historyCount: 2,
                            resume: replaced ? "[\(replacement)]" : "[]", resumeCount: replaced ? 1 : 0)
            let read = try await TraktClient(config: .init(clientID: "fixture"), http: next).readHistory(
                accessToken: "fixture", connectionID: "test", cache: cache, cacheScope: "grant", policy: .reconcilePauses, validateScope: {}
            )
            XCTAssertNil(read.snapshot)
            XCTAssertEqual(read.observations.map(\.recordID), replaced ? ["watched/8", "resume/2"] : ["watched/8"])
            XCTAssertEqual(next.sentPaths, ["/sync/last_activities", "/sync/playback", "/users/me/history", "/sync/last_activities"])
        }
    }

    func testClearingOnlyPauseDoesNotTurnUnreadableWatchesIntoEmptyHistory() async throws {
        let cache = TraktHistoryCache()
        let invalid = watch(media: #""type":"movie","movie":{"ids":{"tmdb":[]}}"#)
        let pause = #"{"id":1,"progress":35,"paused_at":"\#(date)","type":"movie","movie":{"ids":{"tmdb":42}}}"#
        let first = http(history: "[\(invalid)]", historyCount: 1, resume: "[\(pause)]", resumeCount: 1)
        func read(_ transport: RecordingHTTPClient) async throws -> TrackerWatchHistory.Read {
            try await TraktClient(config: .init(clientID: "fixture"), http: transport).readHistory(
                accessToken: "fixture", connectionID: "test", cache: cache, cacheScope: "grant", policy: .automatic, validateScope: {}
            )
        }
        let initial = try await read(first)
        XCTAssertEqual(initial.observations.map(\.recordID), ["resume/1"])
        let cleared = RecordingHTTPClient()
        cleared.stub(pathSuffix: "/sync/last_activities", json: activity(moviePause: "2026-10-25T12:00:00Z"))
        cleared.stub(pathSuffix: "/sync/playback/movies", json: "[]", headers: headers())
        cleared.stub(pathSuffix: "/users/me/history", json: "[\(invalid)]", headers: headers(count: 1))
        cleared.stub(pathSuffix: "/sync/playback", json: "[]", headers: headers())
        do {
            _ = try await read(cleared)
            XCTFail("There are no remaining usable observations")
        } catch TrackerHistoryError.invalidObservation {}
        XCTAssertTrue(cleared.sentPaths.contains("/users/me/history"))
    }

    func testCombinedFallbackMustPreserveUnchangedEpisodeEvidenceNotJustItsID() async throws {
        let cache = TraktHistoryCache()
        let episode = watch(101, media: #""type":"episode","episode":{"season":1,"number":2,"ids":{"trakt":8}},"show":{"ids":{"trakt":7}}"#)
        let seed = http(history: "[\(episode)]", historyCount: 1)
        _ = try await TraktClient(config: .init(clientID: "fixture"), http: seed).historySnapshot(
            accessToken: "fixture", connectionID: "test", cache: cache, cacheScope: "grant", validateScope: {}
        )
        let path = "/users/me/history"
        let changed = RecordingHTTPClient()
        changed.stub(pathSuffix: "/sync/last_activities", json: activity(movieWatch: "2026-10-25T12:00:00Z"))
        let movies = (1...100).map { watch($0) }.joined(separator: ",")
        changed.stub(pathSuffix: path + "/movies", json: "[\(movies)]", headers: headers(count: 101))
        changed.stub(pathSuffix: path + "/movies", json: "[\(watch())]", headers: headers(page: 2, count: 101))
        let damaged = episode.replacingOccurrences(of: #""number":2"#, with: #""number":[]"#)
        changed.stub(pathSuffix: path, json: "[\(watch()),\(damaged)]", headers: headers(count: 2))
        do {
            _ = try await TraktClient(config: .init(clientID: "fixture"), http: changed).readHistory(
                accessToken: "fixture", connectionID: "test", cache: cache, cacheScope: "grant", policy: .retry, validateScope: {}
            )
            XCTFail("The unchanged completion became unreadable")
        } catch TrackerHistoryError.incompleteSnapshot {}
        XCTAssertEqual(changed.sentPaths.last, path)
        let saved = await cache.load(scope: "grant")
        XCTAssertEqual(saved[.episodeWatches]?.observations.map(\.recordID), ["watched/101"])
    }

    func testPercentageBoundsRemainObservationsNotClearOrCompletedEvents() async throws {
        for percent in [0, 100] {
            let progress = #"{"id":9,"progress":\#(percent),"paused_at":"\#(date)","type":"movie","movie":{"ids":{"tmdb":550}}}"#
            let result = try await snapshot(http(resume: "[\(progress)]", resumeCount: 1))
            XCTAssertEqual(result.observations[0].fact, .resumePercentage(
                percent: Double(percent), updatedAt: TraktClient.parseTimestamp(date)
            ))
        }
        let invalid = #"{"id":9,"progress":101,"paused_at":"\#(date)","type":"movie","movie":{"ids":{"tmdb":550}}}"#
        do { _ = try await snapshot(http(resume: "[\(invalid)]", resumeCount: 1)); XCTFail("Invalid percentage") }
        catch { XCTAssertEqual(error as? TrackerHistoryError, .invalidObservation) }
    }

    func testEpisodeMatchRequiresExactEpisodeAndParentIDsWithoutInferringOrder() async throws {
        let record = watch(media: #""type":"episode","episode":{"season":1,"number":2,"ids":{"tmdb":200}},"show":{"ids":{"tmdb":100}}"#)
        let result = try await snapshot(http(history: "[\(record)]", historyCount: 1))
        let observed = try XCTUnwrap(result.observations.first)
        XCTAssertNil(observed.episodeOrdering)
        XCTAssertTrue(observed.requiresExactEpisodeIdentity)
        var item = MediaItem(
            id: "server", title: "Episode", kind: .episode, seasonNumber: 1, episodeNumber: 2,
            providerIDs: ["Tmdb": "200", "SeriesTmdb": "100"]
        )
        XCTAssertTrue(observed.matches(item))
        item.providerIDs["Tmdb"] = "100"
        XCTAssertFalse(observed.matches(item), "Inherited show IDs cannot authorize episode writes")
    }

    func testAuthenticationAndThrottleErrorsRemainExplicitWithoutRetries() async {
        for status in [401, 403, 429, 500] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "/sync/last_activities", json: "{}", status: status, headers: ["Retry-After": "60"])
            do { _ = try await snapshot(http); XCTFail("HTTP failure must not become empty history") }
            catch {
                let expected: AppError = status == 429 ? .rateLimited(retryAfter: 60)
                    : (status == 401 || status == 403 ? .unauthorized : .invalidResponse)
                XCTAssertEqual(error as? AppError, expected)
            }
            XCTAssertEqual(http.sentPaths.count, 1)
        }
    }

    @MainActor
    func testCancellationBeforeReadSendsNothing() async {
        let http = http()
        let task = Task { try await snapshot(http) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancellation must not become an empty snapshot") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    @MainActor
    func testUnchangedRepeatDoesNotRequestAnyWatchOrPlaybackPages() async throws {
        let store = InMemoryTraktTokenStore(tokens: .init(
            accessToken: "fixture", refreshToken: "fixture-refresh", expiresAt: .distantFuture, accountIdentity: "grant"
        ))
        let http = http(history: "[\(watch())]", historyCount: 1, watchLimit: 250)
        let service = TraktService(config: .init(clientID: "fixture"), http: http, tokenStore: store)
        await service.refreshStatus()
        let connection = try XCTUnwrap(service.historyConnectionID)
        let first = try await service.historySnapshot(expectedConnectionID: connection)
        let initial = http.sentPaths.count
        let next = try await service.historySnapshot(expectedConnectionID: connection)
        XCTAssertEqual(next.observations, first.observations)
        XCTAssertEqual(Array(http.sentPaths.dropFirst(initial)), ["/sync/last_activities"])
        let cached = try lastRead()
        XCTAssertEqual(cached["mode"] as? String, "cachedComplete")
        XCTAssertEqual(cached["watchGroupsRead"] as? Int, 0)
        XCTAssertEqual(cached["pauseGroupsRead"] as? Int, 0)
    }

    func testPersistedMultiPageHistoryReopensWithOneGETAndPauseOnlyRefreshesMovies() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        func read(_ transport: RecordingHTTPClient, scope: String = "first-grant") async throws -> TrackerHistorySnapshot {
            try await TraktClient(config: .init(clientID: "fixture"), http: transport).historySnapshot(
                accessToken: "fixture", connectionID: "ephemeral", cache: .init(directory: folder),
                cacheScope: scope, validateScope: {}
            )
        }
        let source = http(history: "[" + (1...100).map { watch($0) }.joined(separator: ",") + "]", historyCount: 101)
        source.stub(pathSuffix: "/users/me/history", json: "[\(watch(101))]", headers: headers(page: 2, count: 101))
        let original = try await read(source)
        XCTAssertEqual(original.observations.count, 101)
        let control = RecordingHTTPClient()
        control.stub(pathSuffix: "/sync/last_activities", json: activity())
        let reopened = try await read(control)
        XCTAssertEqual(reopened.observations, original.observations)
        XCTAssertEqual(control.sentPaths, ["/sync/last_activities"])

        let moved = "2026-10-25T12:00:00Z"
        let pause = #"{"id":9,"progress":32.5,"paused_at":"\#(moved)","type":"movie","movie":{"ids":{"tmdb":550}}}"#
        let updated = RecordingHTTPClient()
        updated.stub(pathSuffix: "/sync/last_activities", json: activity(moviePause: moved))
        updated.stub(pathSuffix: "/sync/playback/movies", json: "[\(pause)]", headers: headers(count: 1))
        let paused = try await read(updated)
        XCTAssertEqual(paused.observations.count, 102)
        XCTAssertEqual(paused.observations.last?.fact, .pausedPercentage(percent: 32.5, updatedAt: TraktClient.parseTimestamp(moved)))
        XCTAssertEqual(updated.sentPaths, ["/sync/last_activities", "/sync/playback/movies", "/sync/last_activities"])

        let replacement = http()
        let empty = try await read(replacement, scope: "replacement-grant")
        XCTAssertTrue(empty.observations.isEmpty)
        XCTAssertTrue(replacement.sentPaths.contains("/users/me/history"))
    }

    func testChangedWatchUsesTitleRevisionNotWatchDateAndFailedReadDoesNotAdvanceCache() async throws {
        let cache = TraktHistoryCache()
        func read(_ transport: RecordingHTTPClient) async throws -> TrackerHistorySnapshot {
            try await TraktClient(config: .init(clientID: "fixture"), http: transport).historySnapshot(
                accessToken: "fixture", connectionID: "grant", cache: cache, cacheScope: "test", validateScope: {}
            )
        }
        func movie(_ id: Int, title: Int) -> String {
            watch(id, media: #""type":"movie","movie":{"ids":{"trakt":\#(title),"tmdb":550}}"#)
        }
        let initial = http(history: "[\(movie(1, title: 10)),\(movie(2, title: 20)),\(movie(3, title: 30))]", historyCount: 3)
        _ = try await read(initial)
        let old = "2000-01-01T12:00:00Z", revised = "2026-10-25T12:00:00Z"
        let summaries = """
        [{"movie":{"ids":{"trakt":10}},"plays":1,"last_updated_at":"\(old)"},
         {"movie":{"ids":{"trakt":20}},"plays":1,"last_updated_at":"\(revised)"}]
        """
        for complete in [false, true] {
            let transport = RecordingHTTPClient()
            transport.stub(pathSuffix: "/sync/last_activities", json: activity(movieWatch: revised))
            transport.stub(pathSuffix: "/users/me/watched/movies", json: summaries)
            let new = movie(4, title: 20).replacingOccurrences(of: date, with: old)
            transport.stub(pathSuffix: "/users/me/history/movies/20", json: complete ? "[\(new)]" : "[]", headers: headers(count: 1))
            if complete {
                let changed = try await read(transport)
                XCTAssertEqual(Set(changed.observations.map(\.recordID)), ["watched/1", "watched/4"])
                XCTAssertEqual(transport.sentPaths, ["/sync/last_activities", "/users/me/watched/movies",
                                                      "/users/me/history/movies/20", "/sync/last_activities"])
            } else {
                do { _ = try await read(transport); XCTFail("Incomplete changed title") }
                catch { XCTAssertEqual(error as? TrackerHistoryError, .incompleteSnapshot) }
            }
        }
    }

    func testPartialRelaunchRefreshesOnlyChangedShowAndCannotPromoteTheResult() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date()
        func read(_ http: RecordingHTTPClient, age: TimeInterval) async throws -> TrackerWatchHistory.Read {
            try await TraktClient(config: .init(clientID: "fixture"), http: http).readHistory(
                accessToken: "fixture", connectionID: "viewer",
                cache: .init(directory: directory, now: { start.addingTimeInterval(age) }), cacheScope: "grant",
                policy: .automatic, admission: "activated", validateScope: {}
            )
        }
        func episode(_ id: Int, _ show: Int) -> String {
            watch(id, media: #""type":"episode","episode":{"season":1,"number":2,"ids":{"trakt":42}},"show":{"ids":{"trakt":\#(show)}}"#)
        }
        let invalid = watch(5, media: #""type":"unknown""#)
        let pause = #"{"id":7,"progress":30,"paused_at":"\#(date)","type":"movie","movie":{"ids":{"tmdb":77}}}"#
        let seed = http(history: "[\(episode(1, 10)),\(episode(2, 20)),\(episode(3, 30)),\(invalid)]",
                        historyCount: 4, resume: "[\(pause)]", resumeCount: 1)
        let initial = try await read(seed, age: 0)
        XCTAssertNil(initial.snapshot)
        let newer = "2026-10-25T12:00:00Z"
        let changed = activity(episodeWatch: newer)
        let summary = """
        [{"show":{"ids":{"trakt":10}},"plays":1,"last_updated_at":"2026-10-01T12:00:00Z"},
         {"show":{"ids":{"trakt":20}},"plays":1,"last_updated_at":"\(newer)"}]
        """
        for stable in [false, true] {
            let transport = RecordingHTTPClient()
            transport.stub(pathSuffix: "/sync/last_activities", json: changed)
            if !stable { transport.stub(pathSuffix: "/sync/last_activities", json: activity()) }
            transport.stub(pathSuffix: "/users/me/watched/shows", json: summary)
            transport.stub(pathSuffix: "/users/me/history/shows/20", json: "[\(episode(4, 20))]", headers: headers(count: 1))
            do {
                let result = try await read(transport, age: 898)
                XCTAssertTrue(stable)
                XCTAssertNil(result.snapshot)
                XCTAssertEqual(Set(result.observations.map(\.recordID)), ["watched/1", "watched/4", "resume/7"])
            } catch TrackerHistoryError.incompleteSnapshot {
                XCTAssertFalse(stable)
            }
            XCTAssertEqual(transport.sentPaths, ["/sync/last_activities", "/users/me/watched/shows",
                                                  "/users/me/history/shows/20", "/sync/last_activities"])
        }
        let repeatRead = RecordingHTTPClient()
        repeatRead.stub(pathSuffix: "/sync/last_activities", json: changed)
        let reopened = try await read(repeatRead, age: 899)
        XCTAssertNil(reopened.snapshot)
        XCTAssertEqual(reopened.observations.map(\.recordID), ["watched/1", "watched/4", "resume/7"])
        XCTAssertEqual(repeatRead.sentPaths, ["/sync/last_activities"])
        let expired = try await read(http(), age: 900)
        XCTAssertNotNil(expired.snapshot)
    }

    func testNewEpisodeInAnotherShowDoesNotPageThroughUnchangedEpisodeHistory() async throws {
            let cache = TraktHistoryCache()
            func read(_ transport: RecordingHTTPClient) async throws -> TrackerHistorySnapshot {
                try await TraktClient(config: .init(clientID: "fixture"), http: transport).historySnapshot(
                    accessToken: "fixture", connectionID: "grant", cache: cache, cacheScope: "test", validateScope: {}
                )
            }
            func episode(_ play: Int, show: Int) -> String {
                watch(play, media: #""type":"episode","episode":{"season":0,"number":1,"ids":{"trakt":\#(show+1)}},"show":{"ids":{"trakt":\#(show)}}"#)
            }
            let path = "/users/me/history"
            let seed = http(history: "[" + (1...100).map { episode($0, show: 10) }.joined(separator: ",") + "]", historyCount: 101)
            seed.stub(pathSuffix: path, json: "[\(episode(101, show: 10))]", headers: headers(page: 2, count: 101))
            _ = try await read(seed)
            let transport = RecordingHTTPClient(), later = "2026-10-25T12:00:00Z"
            let activity = #"{"all":"\#(later)","movies":{"watched_at":"\#(date)","paused_at":"\#(date)"},"episodes":{"watched_at":"\#(later)","paused_at":"\#(date)"}}"#
            transport.stub(pathSuffix: "/sync/last_activities", json: activity)
            transport.stub(pathSuffix: "/users/me/watched/shows", json: """
                [{"show":{"ids":{"trakt":10}},"plays":101,"last_updated_at":"2026-10-10T12:00:00Z"},
                 {"show":{"ids":{"trakt":20}},"plays":1,"last_updated_at":"\(later)"}]
                """, headers: headers(count: 2))
            transport.stub(pathSuffix: path + "/shows/20", json: "[\(episode(102, show: 20))]", headers: headers(count: 1))
            let result = try await read(transport)
            XCTAssertEqual(result.observations.count, 102)
            XCTAssertEqual(result.observations.last?.recordID, "watched/102")
            XCTAssertEqual(transport.sentPaths, ["/sync/last_activities", "/users/me/watched/shows", path + "/shows/20", "/sync/last_activities"])
    }

    func testRemovingLastPartialTitleRequiresAFullReadAndClearsStaleHistory() async throws {
        let cache = TraktHistoryCache()
        func read(_ transport: RecordingHTTPClient) async throws -> TrackerWatchHistory.Read {
            try await TraktClient(config: .init(clientID: "fixture"), http: transport).readHistory(
                accessToken: "fixture", connectionID: "viewer", cache: cache, cacheScope: "grant",
                policy: .automatic, validateScope: {}
            )
        }
        let last = watch(1, media: #""type":"movie","movie":{"ids":{"trakt":10}}"#)
        let invalid = watch(2, media: #""type":"unknown""#)
        let initial = try await read(http(history: "[\(last),\(invalid)]", historyCount: 2))
        XCTAssertNil(initial.snapshot)
        let cleared = RecordingHTTPClient()
        cleared.stub(pathSuffix: "/sync/last_activities", json: activity(movieWatch: "2026-10-25T12:00:00Z"))
        cleared.stub(pathSuffix: "/users/me/watched/movies", json: "[]")
        cleared.stub(pathSuffix: "/users/me/history", json: "[]", headers: headers())
        cleared.stub(pathSuffix: "/sync/playback", json: "[]", headers: headers())
        let result = try await read(cleared)
        XCTAssertEqual(result.snapshot?.observations, [])
        XCTAssertTrue(cleared.sentPaths.contains("/users/me/history"))
    }

    func testPartialTitleSummaryRequiresVerifiedHistoryBeforeReplacingCachedWatches() async throws {
        let cache = TraktHistoryCache()
        func read(_ transport: RecordingHTTPClient) async throws -> TrackerHistorySnapshot {
            try await TraktClient(config: .init(clientID: "fixture"), http: transport).historySnapshot(
                accessToken: "fixture", connectionID: "grant", cache: cache, cacheScope: "test", validateScope: {}
            )
        }
        let old = watch(1, media: #""type":"movie","movie":{"ids":{"trakt":10}}"#)
        let new = watch(2, media: #""type":"movie","movie":{"ids":{"trakt":20}}"#)
        _ = try await read(http(history: "[\(old)]", historyCount: 1))
        for complete in [false, true] {
            let transport = RecordingHTTPClient()
            transport.stub(pathSuffix: "/sync/last_activities", json: activity(movieWatch: "2026-10-25T12:00:00Z"))
            transport.stub(pathSuffix: "/users/me/watched/movies", json: "[]", headers: headers(count: 101))
            transport.stub(pathSuffix: "/users/me/history/movies", json: complete ? "[\(old),\(new)]" : "[]",
                           headers: headers(count: 2))
            do {
                let result = try await read(transport)
                XCTAssertTrue(complete)
                XCTAssertEqual(Set(result.observations.map(\.recordID)), ["watched/1", "watched/2"])
            } catch {
                XCTAssertFalse(complete)
                XCTAssertEqual(error as? TrackerHistoryError, .incompleteSnapshot)
            }
            XCTAssertTrue(transport.sentPaths.contains("/users/me/history/movies"))
        }
    }

    @MainActor
    func testCoordinatedRefreshPreservesTheCapturedGrant() async throws {
        let store = InMemoryTraktTokenStore(tokens: .init(
            accessToken: "fixture", refreshToken: "fixture-refresh", expiresAt: .distantFuture, accountIdentity: "grant"
        ))
        let http = http(watchLimit: 250)
        let service = TraktService(config: .init(clientID: "fixture"), http: http, tokenStore: store)
        await service.refreshStatus()
        let connection = try XCTUnwrap(service.historyConnectionID)
        var expired = try XCTUnwrap(store.load())
        expired.expiresAt = .distantPast
        try store.save(expired)
        http.stub(
            pathSuffix: "/oauth/token",
            json: #"{"access_token":"rotated","refresh_token":"rotated-refresh","expires_in":7200,"created_at":\#(Int(Date().timeIntervalSince1970))}"#
        )
        let result = try await service.historySnapshot(expectedConnectionID: connection)
        XCTAssertEqual(result.connectionID, connection)
        XCTAssertEqual(service.historyConnectionID, connection)
        XCTAssertEqual(store.load()?.accessToken, "rotated")
        XCTAssertEqual(http.sentPaths.filter { $0 == "/oauth/token" }.count, 1)
    }

    @MainActor
    func testHistoryLimitRetriesOnlyTheThrottledPageAndHonorsLongCooldown() async throws {
        let path = "/users/me/history"
        let http = http(history: "[" + (1...250).map { watch($0) }.joined(separator: ",") + "]", historyCount: 251, watchLimit: 250)
        http.stub(pathSuffix: path, json: "{}", status: 429, headers: ["Retry-After": "1"])
        http.stub(pathSuffix: path, json: "[\(watch(251))]", headers: headers(page: 2, count: 251, limit: 250))
        let gate = TraktHistoryReadCooldown()
        http.stub(pathSuffix: "/sync/last_activities", json: activity())
        http.stub(pathSuffix: "/sync/last_activities", json: "{}", status: 429, headers: ["Retry-After": "120"])
        func read() async throws -> TrackerHistorySnapshot {
            try await TraktClient(config: .init(clientID: "fixture"), http: http, historyRead: .init(cooldown: gate))
                .historySnapshot(accessToken: "fixture", connectionID: "fixture", validateScope: {})
        }
        let snapshot = try await read()
        XCTAssertEqual(snapshot.observations.count, 251)
        XCTAssertEqual(http.sent.filter { $0.path == path }.compactMap { $0.queryItems.first { $0.name == "page" }?.value }, ["1", "2", "2"])
        let before = http.sentPaths.count
        for _ in 1...2 {
            do { _ = try await read(); XCTFail("Throttling must not return partial evidence") }
            catch {
                guard case .rateLimited(let delay) = error as? AppError else { return XCTFail("Expected a cooldown") }
                XCTAssertGreaterThan(delay ?? 0, 110)
            }
        }
        XCTAssertEqual(http.sentPaths.count, before + 1)
    }

    @MainActor
    func testProfileSwitchAndGrantReplacementRevokeCapturedConnection() async throws {
        let store = InMemoryTraktTokenStore(tokens: .init(
            accessToken: "fixture", refreshToken: "fixture-refresh", expiresAt: .distantFuture, accountIdentity: "grant"
        ))
        let http = http()
        let service = TraktService(config: .init(clientID: "fixture"), http: http, tokenStore: store)
        await service.refreshStatus()
        let connection = try XCTUnwrap(service.historyConnectionID)
        await service.setActiveProfile(namespace: "child")
        do { _ = try await service.historySnapshot(expectedConnectionID: connection); XCTFail("Old profile") }
        catch { XCTAssertEqual(error as? TrackerHistoryError, .scopeChanged) }
        await service.setActiveProfile(namespace: nil)
        XCTAssertNotEqual(service.historyConnectionID, connection, "Returning to the same profile does not revive a preview")
        let returned = try XCTUnwrap(service.historyConnectionID)
        try store.save(.init(
            accessToken: "replacement", refreshToken: "replacement-refresh", expiresAt: .distantFuture, accountIdentity: "new-grant"
        ))
        do { _ = try await service.historySnapshot(expectedConnectionID: returned); XCTFail("Replaced grant") }
        catch { XCTAssertEqual(error as? TrackerHistoryError, .scopeChanged) }
        XCTAssertFalse(http.sentPaths.contains("/users/me/history"))
    }

    @MainActor
    func testGrantChangeDuringNetworkReadStopsLaterRequests() async throws {
        let store = InMemoryTraktTokenStore(tokens: .init(
            accessToken: "fixture", refreshToken: "fixture-refresh", expiresAt: .distantFuture, accountIdentity: "grant"
        ))
        let http = http()
        let service = TraktService(
            config: .init(clientID: "fixture"), http: ReadOnlyHistoryHTTP(http: http, replacing: store), tokenStore: store
        )
        await service.refreshStatus()
        let connection = try XCTUnwrap(service.historyConnectionID)
        do { _ = try await service.historySnapshot(expectedConnectionID: connection); XCTFail("Stale completion") }
        catch { XCTAssertEqual(error as? TrackerHistoryError, .scopeChanged) }
        XCTAssertFalse(http.sentPaths.contains("/sync/playback"))
    }
}

private struct PagedHistoryHTTP: HTTPClient {
    let pages: [RecordingHTTPClient]
    var ranges: [RecordingHTTPClient] = []
    var delay: Duration = .zero
    var gate: AsyncStream<Void>?
    var overlapping: XCTestExpectation?
    var blockedPage = 2
    var observedPages = 3...5

    var requests: Int { (pages + ranges).reduce(0) { $0 + $1.sentPaths.count } }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let page = endpoint.queryItems.first { $0.name == "page" }?.value.flatMap(Int.init) ?? 1
        let ranged = endpoint.queryItems.contains { $0.name == "end_at" || $0.name == "start_at" }
        let pages = ranged && !ranges.isEmpty ? ranges : self.pages
        guard pages.indices.contains(page - 1) else { throw AppError.invalidResponse }
        if delay > .zero { try await Task.sleep(for: delay) }
        if page == blockedPage, let gate { for await _ in gate {} }
        let result = try await pages[page - 1].sendRaw(endpoint, baseURL: baseURL)
        if observedPages.contains(page) { overlapping?.fulfill() }
        return result
    }
}

private struct ReadOnlyHistoryHTTP: HTTPClient {
    let http: RecordingHTTPClient
    var replacing: InMemoryTraktTokenStore? = nil

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        try await sendRaw(endpoint, baseURL: baseURL)
    }

    func sendRaw(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        guard endpoint.method == .get else { throw AppError.invalidResponse }
        if endpoint.path == "/users/me/history" {
            try replacing?.save(.init(
                accessToken: "new", refreshToken: "new-refresh", expiresAt: .distantFuture, accountIdentity: "new-grant"
            ))
        }
        return try await http.sendRaw(endpoint, baseURL: baseURL)
    }
}

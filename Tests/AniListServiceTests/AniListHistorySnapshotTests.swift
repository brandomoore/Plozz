import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import AniListService
@testable import TestSupportNetworking

final class AniListHistorySnapshotTests: XCTestCase {
    private func entry(
        _ id: Int = 100, owner: Int = 7, status: String = #""COMPLETED""#,
        format: String = #""MOVIE""#, progress: String = "1", repeats: String = "2", score: String = "8.5"
    ) -> String {
        """
        {"id":\(id + 1000),"userId":\(owner),"mediaId":\(id),"status":\(status),
         "progress":\(progress),"repeat":\(repeats),"score":\(score),"updatedAt":1700000000,
         "media":{"id":\(id),"idMal":\(id + 2000),"type":"ANIME","format":\(format),
         "title":{"english":"Fixture title","romaji":"Fixture"}}}
        """
    }

    private func page(_ rows: [String], next: Bool = false, owner: Int = 7,
                      collectionOwner: Int = 7, extra: [String] = []) -> String {
        let groups = [rows, extra].map { #"{"entries":[\#($0.joined(separator: ","))]}"# }
        return """
        {"data":{"Viewer":{"id":\(owner)},"MediaListCollection":{
          "user":{"id":\(collectionOwner)},"hasNextChunk":\(next),"lists":[\(groups.joined(separator: ","))]}}}
        """
    }

    private func http(_ pages: [String]) -> RecordingHTTPClient {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: #"{"data":{"Viewer":{"id":7}}}"#)
        for page in pages { http.stub(pathSuffix: "", json: page) }
        return http
    }

    private func snapshot(
        _ http: any HTTPClient, validate: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> TrackerHistorySnapshot {
        try await AniListClient(config: .init(clientID: "fixture", clientSecret: "fixture"), http: http)
            .historySnapshot(accessToken: "fixture", connectionID: "connection", validateScope: validate)
    }

    func testQueriesExhaustPagesWithoutRelyingOnTotalAndPreserveListFacts() async throws {
        let rows = (51...550).reversed().map { entry($0) }
        let http = http([page(rows, next: true), page([entry(50)])])
        let result = try await snapshot(HistoryHTTP(http: http))
        XCTAssertEqual(result.trackerID, "anilist")
        XCTAssertEqual(result.connectionID, "connection")
        XCTAssertEqual(result.observations.count, 501)
        let first = try XCTUnwrap(result.observations.first)
        XCTAssertEqual(first.recordID, "list/1550")
        XCTAssertEqual(first.sourceTitle, "Fixture title")
        XCTAssertEqual(first.kind, .movie)
        XCTAssertEqual(first.identities, [
            .external(source: "anilist", value: "550"), .external(source: "myanimelist", value: "2550")
        ])
        XCTAssertEqual(first.fact, .animeList(try .init(
            status: .completed, episodesWatched: 1, repeats: 2, score: 8.5,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )))
        XCTAssertEqual(http.sent.count, 3)
        for (index, sent) in http.sent.dropFirst().enumerated() {
            let query = try XCTUnwrap(sent.json?["query"] as? String)
            XCTAssertTrue(query.contains("score(format: POINT_10_DECIMAL)"))
            XCTAssertTrue(query.contains("sort: [MEDIA_ID_DESC]"))
            XCTAssertFalse(query.contains("status: PLANNING"))
            XCTAssertFalse(query.contains("total"))
            let variables = try XCTUnwrap(sent.json?["variables"] as? [String: Int])
            XCTAssertEqual(variables, ["userId": 7, "chunk": index + 1])
        }
    }

    func testEmptyListIsACompleteReadNotAnUnwatch() async throws {
        let result = try await snapshot(http([page([])]))
        XCTAssertTrue(result.observations.isEmpty)
    }

    func testNullProgressRemainsUnknownAndZeroScoreIsUnrated() throws {
        let raw = entry(status: "null", format: "null", progress: "null", repeats: "null", score: "0")
            .replacingOccurrences(of: #""updatedAt":1700000000"#, with: #""updatedAt":null"#)
        let record = try JSONDecoder().decode(AniListHistoryEntry.self, from: Data(raw.utf8))
        let observation = try record.observation()
        XCTAssertEqual(observation.kind, .series)
        XCTAssertEqual(observation.fact, .animeList(try .init(
            status: nil, episodesWatched: nil, repeats: nil, score: nil, updatedAt: nil
        )))
    }

    func testEveryKnownStatusIsPreservedWithoutInventingEpisodeHistory() throws {
        let states: [(String, TrackerAnimeListProgress.Status)] = [
            ("CURRENT", .watching), ("PLANNING", .planning), ("COMPLETED", .completed),
            ("DROPPED", .dropped), ("PAUSED", .paused), ("REPEATING", .rewatching)
        ]
        for (raw, expected) in states {
            let record = try JSONDecoder().decode(
                AniListHistoryEntry.self, from: Data(entry(status: "\"\(raw)\"", format: #""TV""#).utf8)
            )
            let observation = try record.observation()
            guard case .animeList(let progress) = observation.fact else { return XCTFail("List evidence expected") }
            XCTAssertEqual(progress.status, expected)
            XCTAssertEqual(observation.kind, .series)
            XCTAssertNil(observation.season)
            XCTAssertNil(observation.episode)
        }
    }

    func testMalformedIdentityCountsAndStatesRejectTheEntireRead() async {
        let invalid = [
            entry(0), entry(owner: 8), entry(status: #""UNKNOWN""#), entry(progress: "-1"),
            entry(repeats: "-1"), entry(score: "10.1"), entry(score: "-1"),
            entry().replacingOccurrences(of: #""type":"ANIME""#, with: #""type":"MANGA""#),
            entry().replacingOccurrences(of: #""idMal":2100"#, with: #""idMal":0"#),
            entry().replacingOccurrences(of: #""id":100,"idMal""#, with: #""id":99,"idMal""#),
            entry().replacingOccurrences(of: #""updatedAt":1700000000"#, with: #""updatedAt":-1"#)
        ]
        for row in invalid {
            do { _ = try await snapshot(http([page([row])])) ; XCTFail("Invalid entry accepted") }
            catch { XCTAssertNotNil(error as? TrackerHistoryError) }
        }
    }

    func testMissingNullOrPartialDataNeverPublishesASnapshot() async {
        for response in [
            "{}", #"{"data":null}"#, #"{"data":{"Viewer":{"id":7},"MediaListCollection":null}}"#,
            page([entry()]).replacingOccurrences(of: #""hasNextChunk":false"#, with: #""hasNextChunk":null"#),
            page([entry()]).replacingOccurrences(of: #""lists":["#, with: #""lists":[null,"#),
            page([entry()]).replacingOccurrences(of: #""entries":["#, with: #""entries":[null,"#),
            #"{"data":{"Viewer":{"id":7}},"errors":[{"message":"private remote error","status":500}]}"#
        ] {
            do { _ = try await snapshot(http([response])); XCTFail("Partial response accepted") }
            catch { XCTAssertTrue(error is TrackerHistoryError || error is AppError) }
        }
    }

    func testGraphQLErrorsAreNotSuccessEvenWhenDataIsPresent() async {
        for status in [401, 429, 500] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "", json: """
            {"data":{"Viewer":{"id":7}},"errors":[{"message":"fixture error","status":\(status)}]}
            """)
            do { _ = try await snapshot(http); XCTFail("Error data accepted") }
            catch {
                switch status {
                case 401: XCTAssertEqual(error as? AppError, .unauthorized)
                case 429: XCTAssertEqual(error as? AppError, .rateLimited(retryAfter: nil))
                default: XCTAssertEqual(error as? AppError, .invalidResponse)
                }
            }
            XCTAssertEqual(http.sent.count, 1)
        }
    }

    func testOwnerChangeAndBrokenPaginationStopBeforeMoreReads() async {
        for response in [
            page([entry()], owner: 8), page([entry()], collectionOwner: 8),
            page([entry()], next: true), page([entry(), entry()]),
            page([entry()], extra: [entry(progress: "2")]), page((1...501).reversed().map { entry($0) })
        ] {
            let http = http([response])
            do { _ = try await snapshot(http); XCTFail("Broken page accepted") }
            catch { XCTAssertNotNil(error as? TrackerHistoryError) }
            XCTAssertEqual(http.sent.count, 2)
        }

        let first = page((51...550).reversed().map { entry($0) }, next: true)
        for last in [page([entry(100)]), page([entry(551)])] {
            let http = http([first, last])
            do { _ = try await snapshot(http); XCTFail("Repeated page accepted") }
            catch { XCTAssertEqual(error as? TrackerHistoryError, .incompleteSnapshot) }
            XCTAssertEqual(http.sent.count, 3)
        }
    }

    func testErrorsWithNullPartialFieldsPreserveAuthAndThrottleFailures() async {
        for status in [401, 429] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "", json: """
            {"data":{"Viewer":null},"errors":[{"message":"fixture","status":\(status)}]}
            """)
            do { _ = try await snapshot(http); XCTFail("Partial error accepted") }
            catch {
                XCTAssertEqual(error as? AppError, status == 401 ? .unauthorized : .rateLimited(retryAfter: nil))
            }
        }
    }

    func testGroupedEntriesRetainCustomOnlyTitlesAndMergeIdenticalEvidence() async throws {
        let result = try await snapshot(http([page([entry(4), entry(2)], extra: [entry(4), entry(3)])]))
        XCTAssertEqual(result.observations.map(\.recordID), ["list/1004", "list/1003", "list/1002"])
    }

    func testLargeListsExhaustBothEmptyAndPartialFinalChunks() async throws {
        for count in [5_000, 5_023] {
            let http = PagedHTTP(total: count)
            let result = try await snapshot(http)
            XCTAssertEqual(result.observations.map(\.recordID), (1...count).reversed().map { "list/\($0)" })
            let pages = await http.pages
            XCTAssertEqual(pages, 11)
        }
    }

    func testHistoryRejectsMoreThanFiftyThousandEntries() async {
        let http = PagedHTTP(total: 50_001)
        do { _ = try await snapshot(http); XCTFail("Unbounded pagination") }
        catch { XCTAssertEqual(error as? TrackerHistoryError, .incompleteSnapshot) }
        let pages = await http.pages
        XCTAssertEqual(pages, 101)
    }

    func testScopeCheckRunsBeforeDispatchAndAfterEachResponse() async {
        for failureAt in 1...5 {
            let gate = ScopeGate(failureAt: failureAt)
            let http = http([page([])])
            do {
                _ = try await snapshot(http, validate: { try await gate.check() })
                XCTFail("Changed scope accepted")
            } catch { XCTAssertEqual(error as? TrackerHistoryError, .scopeChanged) }
            XCTAssertEqual(http.sent.count, min(failureAt / 2, 2))
        }
    }

    func testCancellationAfterResponseDoesNotFetchAnotherPage() async {
        let http = http([page([])])
        let task = Task {
            try await snapshot(HistoryHTTP(http: http, afterSend: {
                withUnsafeCurrentTask { $0?.cancel() }
            }))
        }
        do { _ = try await task.value; XCTFail("Cancellation accepted") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(http.sent.count, 1)
    }

    func testResponseByteLimitIsEnforcedEvenByAnIgnoringTransport() async {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: String(repeating: " ", count: 8 * 1_024 * 1_024 + 1))
        do { _ = try await snapshot(http); XCTFail("Oversized response accepted") }
        catch { XCTAssertEqual(error as? TrackerHistoryError, .incompleteSnapshot) }
    }

    @MainActor
    func testConnectedViewerSkipsRedundantQueryButRechecksEvenAnEmptyPage() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: #"{"data":{"Viewer":{"id":7,"name":"fixture"}}}"#)
        http.stub(pathSuffix: "", json: page([entry()]))
        http.stub(pathSuffix: "", json: page([], owner: 8))
        let service = AniListService(
            config: .init(clientID: "fixture", clientSecret: "fixture"), http: http,
            tokenStore: InMemoryAniListTokenStore(tokens: .init(accessToken: "fixture"))
        )
        await service.refreshStatus()
        let connection = try XCTUnwrap(service.historyConnectionID)
        let snapshot = try await service.historySnapshot(expectedConnectionID: connection)
        XCTAssertEqual(snapshot.observations.map(\.recordID), ["list/1100"])
        XCTAssertEqual(http.sent.count, 2)
        XCTAssertEqual((http.sent.last?.json?["variables"] as? [String: Int])?["userId"], 7)
        do {
            _ = try await service.historySnapshot(expectedConnectionID: connection)
            XCTFail("The page belongs to a different viewer")
        } catch TrackerHistoryError.scopeChanged {}
    }

    @MainActor
    func testServiceFencesReplacedTokensProfileChangesAndDisconnect() async throws {
        for change in 0..<3 {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "", json: #"{"data":{"Viewer":{"id":7,"name":"fixture"}}}"#)
            let store = InMemoryAniListTokenStore(tokens: AniListTokens(accessToken: "fixture"))
            let transport = ServiceHTTP(http: http)
            let service = AniListService(
                config: .init(clientID: "fixture", clientSecret: "fixture"), http: transport, tokenStore: store
            )
            await service.refreshStatus()
            let connection = try XCTUnwrap(service.historyConnectionID)
            transport.afterSend = {
                switch change {
                case 0: try store.save(AniListTokens(accessToken: "replacement"))
                case 1: await service.setActiveProfile(namespace: "other")
                default: await service.disconnect()
                }
            }
            do { _ = try await service.historySnapshot(expectedConnectionID: connection); XCTFail("Scope changed") }
            catch { XCTAssertEqual(error as? TrackerHistoryError, .scopeChanged) }
            XCTAssertEqual(http.sent.count, 2)
        }
    }

    @MainActor
    func testDurableIdentitySurvivesLegacyReloadAndChangesOnSameTokenReconnect() async throws {
        let profile = TrackerPauseFixture()
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/api/redeem", json: #"{"service":"anilist","accessToken":"fixture"}"#)
        http.stub(pathSuffix: "", json: #"{"data":{"Viewer":{"id":7,"name":"fixture"}}}"#)
        let config = AniListConfig(clientID: "fixture", clientSecret: "fixture")
        let legacy = try JSONDecoder().decode(AniListTokens.self, from: Data(#"{"accessToken":"fixture"}"#.utf8))
        let store = InMemoryAniListTokenStore()
        store.setNamespace(profile.namespace)
        try store.save(legacy)
        let service = AniListService(config: config, http: http, tokenStore: store, namespace: profile.namespace)
        await service.refreshStatus()
        let first = try XCTUnwrap(service.historySyncIdentity)
        try await profile.pause(service, http: http) {
            await service.scrobbler.scrobble(item: profile.item, progress: 100, event: .stop)
            try await service.scrobbler.scrobbleResult(item: profile.item, progress: 100, event: .stop)
        }
        XCTAssertEqual(service.historySyncCategories, [.watched])
        let restored = AniListService(config: config, http: http, tokenStore: store, namespace: profile.namespace)
        await restored.refreshStatus()
        XCTAssertFalse(restored.trackerEnabled)
        XCTAssertEqual(restored.historySyncIdentity, first)
        var revocations = 0
        service.onHistorySyncDisconnect = { revocations += 1 }
        await service.setActiveProfile(namespace: "other")
        XCTAssertNil(service.historySyncIdentity)
        await service.setActiveProfile(namespace: profile.namespace)
        XCTAssertEqual(service.historySyncIdentity, first)
        await service.submitToken("fixture-code")
        let next = try XCTUnwrap(service.historySyncIdentity)
        XCTAssertTrue(service.trackerEnabled)
        XCTAssertNotEqual(next, first)
        let saved = try XCTUnwrap(store.load())
        XCTAssertEqual(saved.accessToken, legacy.accessToken)
        XCTAssertEqual(try JSONDecoder().decode(AniListTokens.self, from: JSONEncoder().encode(saved)), saved)
        await service.submitToken("fixture-code")
        XCTAssertNotEqual(service.historySyncIdentity, next)
        XCTAssertEqual(revocations, 2)
    }

    @MainActor
    func testPersistenceAndPermissionFailuresCannotReportConnectionSuccess() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/api/redeem", json: #"{"service":"anilist","accessToken":"fixture"}"#)
        http.stub(pathSuffix: "", json: #"{"data":{"Viewer":{"id":7,"name":"fixture"}}}"#)
        let store = FailableStore()
        let service = AniListService(
            config: .init(clientID: "fixture", clientSecret: "fixture"), http: http, tokenStore: store
        )
        store.failure = .save
        await service.submitToken("fixture-code")
        XCTAssertEqual(service.phase, .error("Could not save the connection. Try again."))
        XCTAssertNil(store.load())
        store.failure = nil
        await service.submitToken("fixture-code")
        XCTAssertNotNil(service.historySyncIdentity)
        service.onHistorySyncDisconnect = { throw TrackerHistorySyncError.revocationFailed }
        let saved = store.load()
        await service.submitToken("fixture-code")
        XCTAssertEqual(service.phase, .error("Sync is paused. Retry before closing the app."))
        XCTAssertEqual(store.load(), saved)
        await service.disconnect()
        XCTAssertNotNil(store.load())
        XCTAssertEqual(service.phase, .error("Could not disconnect. Retry before closing the app."))
        service.onHistorySyncDisconnect = nil
        store.failure = .clear
        await service.disconnect()
        XCTAssertNotNil(store.load())
        XCTAssertEqual(service.phase, .error("Could not disconnect. Retry before closing the app."))
        store.failure = nil
        await service.disconnect()
        XCTAssertEqual(service.phase, .disconnected)
        XCTAssertNil(store.load())
    }

    @MainActor
    func testLateCredentialRejectionCannotDeleteSynchronizedReplacement() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: #"{"data":{"Viewer":{"id":7,"name":"fixture"}}}"#)
        let store = InMemoryAniListTokenStore(tokens: .init(accessToken: "old"))
        let replacement = AniListTokens(accessToken: "new", accountIdentity: "new-connection")
        let transport = ServiceHTTP(http: http)
        transport.afterSend = {
            try store.save(replacement)
            throw AppError.unauthorized
        }
        let service = AniListService(
            config: .init(clientID: "fixture", clientSecret: "fixture"), http: transport, tokenStore: store
        )
        service.onHistorySyncDisconnect = { XCTFail("A stale rejection must not revoke current permission") }
        await service.refreshStatus()
        XCTAssertEqual(store.load(), replacement)
    }

    private final class FailableStore: AniListTokenStoring, @unchecked Sendable {
        enum Failure { case save, clear }
        private let lock = NSLock()
        private var storedFailure: Failure?
        private let storage = InMemoryAniListTokenStore()
        var failure: Failure? {
            get { lock.lock(); defer { lock.unlock() }; return storedFailure }
            set { lock.lock(); defer { lock.unlock() }; storedFailure = newValue }
        }
        func load() -> AniListTokens? { storage.load() }
        func save(_ tokens: AniListTokens) throws {
            if failure == .save { throw AppError.invalidResponse }
            try storage.save(tokens)
        }
        func clear() throws {
            if failure == .clear { throw AppError.invalidResponse }
            try storage.clear()
        }
        func setNamespace(_ namespace: String?) { storage.setNamespace(namespace) }
    }

    private actor ScopeGate {
        let failureAt: Int
        var count = 0
        init(failureAt: Int) { self.failureAt = failureAt }
        func check() throws {
            count += 1
            if count == failureAt { throw TrackerHistoryError.scopeChanged }
        }
    }

    private actor PagedHTTP: HTTPClient {
        let total: Int
        private(set) var pages = 0
        init(total: Int) { self.total = total }

        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            let json = try XCTUnwrap(endpoint.body)
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
            let variables = try XCTUnwrap(request["variables"] as? [String: Any])
            let query = try XCTUnwrap(request["query"] as? String)
            var fields = [#""Viewer":{"id":7}"#]
            if let chunk = variables["chunk"] as? Int {
                XCTAssertTrue(query.contains("perChunk: 500"))
                pages += 1
                XCTAssertEqual(chunk, pages)
                let remaining = max(0, total - (chunk - 1) * 500)
                let rows = (0..<min(remaining, 500)).map { index in
                    let id = remaining - index
                    return #"{"id":\#(id),"userId":7,"mediaId":\#(id),"media":{"id":\#(id),"type":"ANIME"}}"#
                }.joined(separator: ",")
                fields.append("""
                "MediaListCollection":{"user":{"id":7},"hasNextChunk":\(remaining >= 500),"lists":[{"entries":[\(rows)]}]}
                """)
            }
            let body = #"{"data":{\#(fields.joined(separator: ","))}}"#
            return (Data(body.utf8), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private struct HistoryHTTP: HTTPClient {
        let http: RecordingHTTPClient
        var afterSend: @Sendable () async -> Void = {}
        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            XCTAssertEqual(endpoint.method, .post)
            XCTAssertEqual(endpoint.redirectPolicy, .sameOrigin)
            XCTAssertEqual(endpoint.maximumResponseBytes, 8 * 1_024 * 1_024)
            XCTAssertTrue(endpoint.redactsURLForLogging)
            XCTAssertEqual(endpoint.headers["Authorization"], "Bearer fixture")
            let json = try XCTUnwrap(endpoint.body)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
            let query = try XCTUnwrap(body["query"] as? String)
            XCTAssertTrue(query.hasPrefix("query"))
            XCTAssertFalse(query.contains("mutation"))
            let result = try await http.send(endpoint, baseURL: baseURL)
            await afterSend()
            return result
        }
    }

    @MainActor
    private final class ServiceHTTP: HTTPClient {
        let http: RecordingHTTPClient
        var afterSend: (@MainActor @Sendable () async throws -> Void)?
        init(http: RecordingHTTPClient) { self.http = http }
        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            let result = try await http.send(endpoint, baseURL: baseURL)
            try await afterSend?()
            return result
        }
    }
}

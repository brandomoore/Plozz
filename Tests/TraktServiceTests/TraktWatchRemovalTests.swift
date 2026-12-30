import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import TestSupportNetworking
@testable import TraktService

@MainActor
final class TraktWatchRemovalTests: XCTestCase {
    private let date = "2026-10-24T12:00:00.000Z"
    private let later = "2026-10-25T12:00:00.000Z"
    private let moviePath = "/users/me/history/movies/42"
    private let episodePath = "/users/me/history/episodes/73"
    private let removal = "/sync/history/remove"
    private let movie = #""type":"movie","movie":{"ids":{"trakt":42,"tmdb":550}}"#
    private let episode = #""type":"episode","episode":{"season":0,"number":1,"ids":{"trakt":73,"tvdb":200}},"show":{"ids":{"trakt":60,"tvdb":100}}"#

    private func watch(_ id: Int, _ media: String, at stamp: String? = nil) -> String {
        #"{"id":\#(id),"watched_at":"\#(stamp ?? date)","action":"scrobble",\#(media)}"#
    }

    private func activity(_ movieStamp: String) -> String {
        """
        {"all":"\(movieStamp)","movies":{"watched_at":"\(movieStamp)","paused_at":"\(date)"},
         "episodes":{"watched_at":"\(date)","paused_at":"\(date)"}}
        """
    }

    private func page(_ http: RecordingHTTPClient, _ path: String, _ rows: [String], limit: Int = 250) {
        http.stub(pathSuffix: path, json: "[" + rows.joined(separator: ",") + "]", headers: [
            "X-Pagination-Page": "1", "X-Pagination-Limit": String(limit),
            "X-Pagination-Page-Count": rows.isEmpty ? "0" : "1", "X-Pagination-Item-Count": String(rows.count)
        ])
    }

    private func connected(
        _ http: RecordingHTTPClient, watches: [String], pauses: [String] = [],
        store: InMemoryTraktTokenStore = .init()
    ) async throws -> TraktService {
        try store.save(.init(
            accessToken: "fixture", refreshToken: "fixture-refresh", expiresAt: .distantFuture,
            accountIdentity: UUID().uuidString
        ))
        http.stub(pathSuffix: "/users/settings", json: #"{"user":{"username":"fixture"}}"#)
        http.stub(pathSuffix: "/sync/last_activities", json: activity(date))
        page(http, "/users/me/history", watches)
        page(http, "/sync/playback", pauses, limit: 100)
        let service = TraktService(config: .init(clientID: "fixture"), http: RemovalHTTP(http: http), tokenStore: store)
        await service.refreshStatus()
        return service
    }

    private func observations(_ service: TraktService) async throws -> [TrackerHistoryObservation] {
        try await service.historySnapshot(expectedConnectionID: XCTUnwrap(service.historyConnectionID)).observations
    }

    func testSummaryAssistedRewatchesPostOnlyIndividualHistoryIDsAndInvalidateOnlyMovies() async throws {
        let http = RecordingHTTPClient()
        let original = watch(91, movie), rewatch = watch(9_000_000_001, movie, at: later)
        let service = try await connected(http, watches: [original])
        http.stub(pathSuffix: "/sync/last_activities", json: activity(date))
        http.stub(pathSuffix: "/sync/last_activities", json: activity(later))
        http.stub(pathSuffix: "/users/me/watched/movies", json: """
            [{"movie":{"ids":{"trakt":42,"tmdb":550}},"plays":2,"last_watched_at":"\(later)","last_updated_at":"\(later)"}]
            """)
        page(http, moviePath, [rewatch, original])
        page(http, moviePath, [original, rewatch])
        http.stub(pathSuffix: removal, json: """
            {"deleted":{"movies":2,"episodes":0},"not_found":{"movies":[],"episodes":[],"shows":[],"seasons":[],"ids":[]}}
            """)
        _ = try await observations(service)
        let updated = try await observations(service)
        XCTAssertEqual(updated.map(\.recordID), ["watched/9000000001", "watched/91"])
        try await service.removeWatches(updated, validate: {})
        XCTAssertEqual(Array(http.sentPaths.suffix(2)), [moviePath, removal])
        let request = try XCTUnwrap(http.sent.last)
        XCTAssertEqual(request.json as? [String: [Int]], ["ids": [91, 9_000_000_001]])
        XCTAssertEqual(request.headers["Authorization"], "Bearer fixture")
        page(http, "/users/me/history/movies", [])
        let refreshed = try await observations(service)
        XCTAssertTrue(refreshed.isEmpty)
        XCTAssertEqual(Array(http.sentPaths.suffix(3)), [
            "/sync/last_activities", "/users/me/history/movies", "/sync/last_activities"
        ])
    }

    func testFullSnapshotEpisodeRemovalLeavesSiblingAndPauseAlone() async throws {
        let http = RecordingHTTPClient()
        let one = watch(123, episode)
        let sibling = episode.replacingOccurrences(of: #""number":1"#, with: #""number":2"#)
            .replacingOccurrences(of: "73", with: "74").replacingOccurrences(of: "200", with: "201")
        let pause = #"{"id":123,"paused_at":"\#(date)","progress":45,\#(episode)}"#
        let service = try await connected(http, watches: [one, watch(124, sibling)], pauses: [pause])
        let rows = try await observations(service)
        for invalid in [[], [rows[2]], [rows[0], rows[2]], [rows[0], rows[1]], [rows[0], rows[0]]] {
            do {
                try await service.removeWatches(invalid, validate: {})
                XCTFail("Only distinct plays of the selected episode are eligible")
            } catch TrackerHistoryError.invalidSelection {}
        }
        XCTAssertFalse(http.sentPaths.contains(episodePath))
        page(http, episodePath, [one])
        http.stub(pathSuffix: removal, json: """
            {"deleted":{"movies":0,"episodes":1},"not_found":{"movies":[],"episodes":[],"shows":[],"seasons":[]}}
            """)
        try await service.removeWatches([rows[0]], validate: {})
        XCTAssertEqual(Array(http.sentPaths.suffix(2)), [episodePath, removal])
        XCTAssertEqual(http.sent.last?.json as? [String: [Int]], ["ids": [123]])
    }

    func testNewReplacedRedatedOrConflictingPlaysAbortBeforePosting() async throws {
        let play = watch(80, episode)
        for replacement in [
            [], [play, watch(81, episode, at: later)], [watch(81, episode)], [watch(80, episode, at: later)],
            [play.replacingOccurrences(of: "200", with: "201")], [play.replacingOccurrences(of: "100", with: "101")],
            [play.replacingOccurrences(of: #""number":1"#, with: #""number":2"#)]
        ] {
            let http = RecordingHTTPClient()
            let service = try await connected(http, watches: [play])
            let rows = try await observations(service)
            page(http, episodePath, replacement)
            do {
                try await service.removeWatches(rows, validate: {})
                XCTFail("Stale selection")
            } catch TrackerHistoryError.stalePreview {}
            XCTAssertEqual(http.sentPaths.last, episodePath)
        }
    }

    func testDuplicatePreflightRecordCannotStandInForAnotherPlay() async throws {
        let http = RecordingHTTPClient()
        let play = watch(80, movie)
        let service = try await connected(http, watches: [play, watch(81, movie, at: later)])
        let rows = try await observations(service)
        page(http, moviePath, [play, play])
        do {
            try await service.removeWatches(rows, validate: {})
            XCTFail("A missing rewatch must prevent deletion")
        } catch TrackerHistoryError.incompleteSnapshot {}
        XCTAssertEqual(http.sentPaths.last, moviePath)
    }

    func testGrantOrCallerRevocationDuringRecheckPreventsWrite() async throws {
        for replaceGrant in [true, false] {
            let http = RecordingHTTPClient(), store = InMemoryTraktTokenStore()
            let play = watch(80, movie)
            let service = try await connected(http, watches: [play], store: store)
            let rows = try await observations(service)
            page(http, moviePath, [play])
            do {
                try await service.removeWatches(rows) { [moviePath] in
                    guard http.sentPaths.last == moviePath else { return }
                    guard replaceGrant else { throw TrackerHistoryError.scopeChanged }
                    try store.save(.init(
                        accessToken: "new", refreshToken: "new-refresh", expiresAt: .distantFuture, accountIdentity: "other"
                    ))
                }
                XCTFail("Revoked scope")
            } catch TrackerHistoryError.scopeChanged {}
            XCTAssertEqual(http.sentPaths.last, moviePath)
        }
    }

    func testUncertainReceiptNeverRetriesOrReusesCachedWatch() async throws {
        for receipt in [
            "{}", #"{"deleted":{"movies":0,"episodes":1},"not_found":{}}"#,
            #"{"deleted":{"movies":1,"episodes":0},"not_found":{"ids":[80]}}"#,
            #"{"deleted":{"movies":0,"episodes":0},"not_found":{}}"#
        ] {
            let http = RecordingHTTPClient()
            let play = watch(80, movie)
            let service = try await connected(http, watches: [play])
            let rows = try await observations(service)
            page(http, moviePath, [play])
            http.stub(pathSuffix: removal, json: receipt)
            do {
                try await service.removeWatches(rows, validate: {})
                XCTFail("Unconfirmed removal")
            } catch AppError.invalidResponse {}
            page(http, "/users/me/history/movies", [])
            let refreshed = try await observations(service)
            XCTAssertTrue(refreshed.isEmpty)
            XCTAssertEqual(http.sentPaths.filter { $0 == removal }.count, 1)
        }
    }
}

private struct RemovalHTTP: HTTPClient {
    let http: RecordingHTTPClient

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        try await sendRaw(endpoint, baseURL: baseURL)
    }

    func sendRaw(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        if endpoint.path == "/sync/history/remove" {
            XCTAssertEqual(endpoint.method, .post)
            XCTAssertEqual(endpoint.redirectPolicy, .doNotFollow)
            XCTAssertTrue(endpoint.redactsURLForLogging)
        } else {
            XCTAssertEqual(endpoint.method, .get)
        }
        return try await http.sendRaw(endpoint, baseURL: baseURL)
    }
}

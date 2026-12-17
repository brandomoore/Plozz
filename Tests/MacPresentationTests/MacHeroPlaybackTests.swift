import CoreModels
import CoreSecureStore
import FeatureAuthCore
import XCTest
@testable import AppShellMac

@MainActor
final class MacHeroPlaybackTests: XCTestCase {
    private func session(using listener: LoopbackHTTPServer) async throws -> MacSession {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            await listener.stop()
        }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "server", name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.viewer?.playback.settings.versionSelectionMode = .serverOrder
        return session
    }

    func testLabelUsesOnlyMatchingHistoryWithoutFetching() async throws {
        let listener = try LoopbackHTTPServer { _ in .init(status: 404) }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let account = library.account.id
        let series = MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: account).taggingLibrary("tv")
        let season = MediaItem(id: "two", title: "Season 2", kind: .season, seasonNumber: 2, seriesID: "show",
                               sourceAccountID: account).taggingLibrary("tv")
        let target = MediaItem(id: "next", title: "Next", kind: .episode, seasonNumber: 2, episodeNumber: 3,
                               seriesID: "show", seasonID: "two", resumePosition: 300, sourceAccountID: account)
        var container = target
        container.id = "show"
        var external = target
        external.versions = [MediaVersion(id: "link", container: "strmlnk")]
        var stale = target
        stale.isPlayed = true
        library.continuing = [target.taggingSource("other"), target.taggingLibrary("another"), external, container, stale]
        XCTAssertNil(MacHeroPlayback.knownTarget(for: series, session: session))
        XCTAssertNil(MacHeroPlayback.knownTarget(for: season, session: session))
        var differentSeason = target
        differentSeason.seasonID = "other"
        library.continuing.append(differentSeason)
        XCTAssertNil(MacHeroPlayback.knownTarget(for: season, session: session))
        library.continuing.append(target)
        let known = try XCTUnwrap(MacHeroPlayback.knownTarget(for: season, session: session))
        XCTAssertEqual(known.resumePosition, 300)
        XCTAssertEqual(known.libraryID, "tv")
        let requests = await listener.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testSeriesStartsNextEpisodeWithoutRequestingEverySeason() async throws {
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path == "/Users/viewer/Items", request.target.contains("ParentId=show") {
                return .json("""
                {"Items":[{"Id":"one","Type":"Season","SeriesId":"show","Name":"One","IndexNumber":1},
                          {"Id":"two","Type":"Season","SeriesId":"show","Name":"Two","IndexNumber":2}]}
                """)
            }
            if path == "/Shows/show/Episodes", request.target.contains("SeasonId=one") {
                return .json("""
                {"Items":[{"Id":"wrong","Type":"Episode","SeriesId":"different","SeasonId":"one","IndexNumber":1,"Name":"Other"},
                          {"Id":"next","Type":"Episode","SeriesId":"show","SeasonId":"one","IndexNumber":3,"Name":"Next"},
                          {"Id":"seen","Type":"Episode","SeriesId":"show","SeasonId":"one","IndexNumber":2,"Name":"Seen",
                           "UserData":{"Played":true}}]}
                """)
            }
            if path == "/Users/viewer/Items", request.target.contains("Ids=next") {
                return .json(#"{"Items":[{"Id":"next","Type":"Episode","SeriesId":"show","SeasonId":"one","Name":"Next"}]}"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); session.closePlayer(); library.deactivate() }
        let series = MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: library.account.id)
        let playback = MacHeroPlayback()
        await playback.play(series, session: session, quality: .original)
        XCTAssertFalse(playback.resolving)
        let deadline = ContinuousClock.now + .seconds(5)
        while session.busy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let requests = await listener.requests
        XCTAssertEqual(requests.filter { $0.target.hasPrefix("/Shows/show/Episodes") }.count, 1)
        XCTAssertTrue(requests.contains { $0.target.contains("Ids=next") })
        XCTAssertFalse(requests.contains { $0.target.contains("Ids=show") || $0.target.contains("Ids=one") })
    }

    func testCompletedSeriesChoosesFinaleWithOneSeasonRead() async throws {
        try await checkCompletedSeries(detail: false, expected: "finale")
    }

    func testCompletedSeriesStillRestartsFromDetail() async throws {
        try await checkCompletedSeries(detail: true, expected: "pilot")
    }

    private func checkCompletedSeries(detail: Bool, expected: String) async throws {
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path == "/Users/viewer/Items", request.target.contains("ParentId=show") {
                return .json("""
                {"Items":[{"Id":"one","Type":"Season","SeriesId":"show","Name":"One","IndexNumber":1,"UserData":{"Played":true}},
                          {"Id":"two","Type":"Season","SeriesId":"show","Name":"Two","IndexNumber":2,"UserData":{"Played":true}}]}
                """)
            }
            if path == "/Shows/show/Episodes", request.target.contains("SeasonId=one") {
                return .json("""
                {"Items":[{"Id":"pilot","Type":"Episode","SeriesId":"show","SeasonId":"one","IndexNumber":1,
                           "Name":"Pilot","UserData":{"Played":true}},
                          {"Id":"later","Type":"Episode","SeriesId":"show","SeasonId":"one","IndexNumber":2,
                           "Name":"Later","UserData":{"Played":true}}]}
                """)
            }
            if path == "/Shows/show/Episodes", request.target.contains("SeasonId=two") {
                return .json("""
                {"Items":[{"Id":"finale","Type":"Episode","SeriesId":"show","SeasonId":"two","IndexNumber":2,
                           "Name":"Finale","UserData":{"Played":true}},
                          {"Id":"earlier","Type":"Episode","SeriesId":"show","SeasonId":"two","IndexNumber":1,
                           "Name":"Earlier","UserData":{"Played":true}}]}
                """)
            }
            if path == "/Users/viewer/Items", request.target.contains("Ids=\(expected)") {
                return .json("""
                {"Items":[{"Id":"\(expected)","Type":"Episode","SeriesId":"show","Name":"Episode"}]}
                """)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); session.closePlayer(); library.deactivate() }
        let series = MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: library.account.id)
        await MacHeroPlayback().play(series, session: session, quality: .original, detail: detail)
        let deadline = ContinuousClock.now + .seconds(5)
        while session.busy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let requests = await listener.requests
        XCTAssertEqual(requests.filter { $0.target.hasPrefix("/Shows/show/Episodes") }.count, 1)
        XCTAssertTrue(requests.contains { $0.target.contains("Ids=\(expected)") })
    }

    func testSeasonWithOnlyInvalidEpisodesReportsUnavailableInsteadOfPlayingContainer() async throws {
        let listener = try LoopbackHTTPServer { _ in
            .json("""
            {"Items":[{"Id":"one","Type":"Episode","SeriesId":"show","SeasonId":"one","Name":"Container"},
                      {"Id":"next","Type":"Episode","SeriesId":"show","SeasonId":"two","Name":"Different season"}]}
            """)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); library.deactivate() }
        let season = MediaItem(id: "one", title: "One", kind: .season, seriesID: "show", sourceAccountID: library.account.id)
        await MacHeroPlayback().play(season, session: session, quality: .original)
        XCTAssertNotNil(session.failure)
        XCTAssertFalse(session.busy)
        let requests = await listener.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(requests.first?.target.contains("SeasonId=one") == true)
    }

    func testRetiredSeasonRequestCannotPlayOrPublishFailure() async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        let listener = try LoopbackHTTPServer { request in
            if request.target.hasPrefix("/Shows/show/Episodes") {
                for await _ in gate.stream { break }
            }
            return .json(#"{"Items":[{"Id":"next","Type":"Episode","SeriesId":"show","SeasonId":"one","Name":"Next"}]}"#)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        let season = MediaItem(id: "one", title: "One", kind: .season, seriesID: "show", sourceAccountID: library.account.id)
        let playback = MacHeroPlayback()
        let pending = Task { await playback.play(season, session: session, quality: .original) }
        defer { gate.continuation.finish(); pending.cancel(); session.cancelPreparation(); library.deactivate() }
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await listener.requests.contains { $0.target.contains("SeasonId=one") }) {
            guard ContinuousClock.now < deadline else { return XCTFail("Missing season request") }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(playback.resolving)
        library.revision = UUID()
        gate.continuation.finish()
        await pending.value
        XCTAssertFalse(playback.resolving)
        XCTAssertFalse(session.busy)
        XCTAssertNil(session.failure)
    }
}

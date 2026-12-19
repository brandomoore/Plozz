import XCTest
@testable import CoreModels
@testable import TestSupportPerformance

@MainActor
final class TrackerHistoryPerformanceTests: XCTestCase {
    func testLargeLibraries() async throws { try await measureHistory(.large) }
    func testSlowServer() async throws { try await measureHistory(.slow) }
    func testThrottledServer() async throws { try await measureHistory(.throttled) }
    func testPartialRecovery() async throws { try await measureHistory(.recovery) }

    private func measureHistory(_ scenario: HistoryScenario) async throws {
        try PerformanceProbe.requireEnabled()
        let accounts = ["first", "second"]
        var sources: [MediaIdentity: [IndexedSource]] = [:]
        var facts: [TrackerHistoryObservation] = []
        for number in 10_000..<20_000 {
            let id = String(number)
            let identity = MediaIdentity.external(source: "tmdb", value: id)
            sources[identity] = accounts.map { .init(accountID: $0, itemID: id, libraryID: "movies", kind: .movie) }
            if number < 11_000 {
                facts.append(try .init(recordID: id, kind: .movie, identities: [identity],
                                       fact: .pausedPercentage(percent: 25, updatedAt: nil)))
            }
        }
        for number in 1...20 {
            let id = String(number)
            sources[.external(source: "tvdb", value: id)] = accounts.map {
                .init(accountID: $0, itemID: id, libraryID: "shows", kind: .series)
            }
            facts.append(try .init(recordID: id, kind: .episode,
                                   identities: [.external(source: "series-tvdb:s1e1", value: id)],
                                   season: 1, episode: 1, episodeOrdering: .aired, fact: .watched(at: nil)))
        }
        let store = IdentityIndexSnapshotStore(.init(byIdentity: sources))
        let snapshot = try TrackerHistorySnapshot(trackerID: "simkl", connectionID: "viewer",
                                                  observations: facts, expectedCount: facts.count)
        try await PerformanceProbe.measure(self, scenario: "tracker-history-\(scenario.rawValue)") {
            let history = TrackerWatchHistory(enabled: true)
            history.libraryIndex = store
            history.replace(snapshots: [snapshot])
            let first = HistoryCatalog(account: accounts[0], history: history, scenario: scenario == .recovery ? .timeout : .normal)
            let second = HistoryCatalog(account: accounts[1], history: history, scenario: scenario.secondServer)
            async let left = first.traverse()
            async let right = second.traverse()
            let (a, b) = try await (left, right)
            return a.merging(b, uniquingKeysWith: +)
        }
    }
}

private enum HistoryScenario: String {
    case large, slow, throttled, recovery

    var secondServer: HistoryCatalog.Behavior {
        switch self {
        case .large: .normal
        case .slow: .slow
        case .throttled: .earlyLimit
        case .recovery: .lateLimit
        }
    }
}

private actor HistoryCatalog: TrackerSeriesRosterProviding, LibraryItemBatchProviding {
    enum Behavior { case normal, slow, earlyLimit, lateLimit, timeout }
    let kind = ProviderKind.plex
    let session: UserSession
    let trackerWatchHistory: TrackerWatchHistory?
    private let account: String
    private let behavior: Behavior
    private var requests = 0
    private var batches = 0
    private var rosters = 0
    private var rateLimits = 0
    private var timeouts = 0

    init(account: String, history: TrackerWatchHistory, scenario: Behavior) {
        self.account = account
        trackerWatchHistory = history
        behavior = scenario
        session = Account(server: .init(id: account, name: "Fixture", baseURL: URL(string: "https://fixture.invalid")!,
                                        provider: .plex), userID: "viewer", userName: "Viewer", deviceID: "fixture")
            .session(token: "fixture")
    }

    func traverse() async throws -> [String: Int] {
        let feed = TrackerHistoryFeed(provider: self, accountID: account)
        let items: [MediaItem]
        do {
            items = try await feed.items(.combined)
        } catch AppError.rateLimited where behavior == .earlyLimit {
            items = []
        }
        let expected: (movies: Int, shows: Int, batches: Int)
        switch behavior {
        case .normal, .slow: expected = (1_000, 20, 21)
        case .earlyLimit: expected = (0, 0, 1)
        case .lateLimit: expected = (500, 20, 12)
        case .timeout: expected = (1_000, 19, 21)
        }
        XCTAssertEqual(items.count, expected.movies + expected.shows)
        XCTAssertEqual(items.filter { $0.kind == .movie && $0.resumePosition == 250 }.count, expected.movies)
        XCTAssertEqual(items.filter { $0.kind == .episode && $0.episodeNumber == 2 && !$0.isPlayed }.count, expected.shows)
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
        let initialRequests = requests
        if behavior != .earlyLimit {
            let replay = try await feed.items(.combined)
            XCTAssertEqual(replay.map(\.id), items.map(\.id))
        }
        XCTAssertEqual(requests, initialRequests)
        XCTAssertEqual(batches, expected.batches)
        XCTAssertEqual(rosters, behavior == .earlyLimit ? 0 : 20)
        XCTAssertEqual(requests, 1 + batches + rosters)
        XCTAssertEqual(rateLimits, behavior == .earlyLimit || behavior == .lateLimit ? 1 : 0)
        XCTAssertEqual(timeouts, behavior == .timeout ? 1 : 0)
        return ["requests": requests, "titleBatches": batches, "rosters": rosters, "matches": items.count,
                "replayRequests": requests - initialRequests, "rateLimits": rateLimits, "timeouts": timeouts]
    }

    private func request() async throws {
        requests += 1
        if behavior == .slow { try await Task.sleep(for: .milliseconds(5)) }
    }

    func libraries() async throws -> [MediaLibrary] {
        try await request()
        return [.init(id: "shows", title: "Shows", kind: .series), .init(id: "movies", title: "Movies", kind: .movie)]
    }

    func libraryItems(ids: [String]) async throws -> [MediaItem] {
        try await request()
        batches += 1
        if behavior == .earlyLimit || (behavior == .lateLimit && batches == 12) {
            rateLimits += 1
            throw AppError.rateLimited(retryAfter: 60)
        }
        return ids.map { id in
            if id.count < 5 {
                return MediaItem(id: id, title: id, kind: .series, episodeOrdering: .aired,
                                 providerIDs: ["Tvdb": id], libraryID: "shows")
            }
            return MediaItem(id: id, title: id, kind: .movie, runtime: 1_000, resumePosition: 800,
                             isPlayed: true, providerIDs: ["Tmdb": id], libraryID: "movies")
        }
    }

    func trackerEpisodes(seriesID: String, page: PageRequest) async throws -> MediaPage {
        try await request()
        rosters += 1
        if behavior == .timeout && seriesID == "10" {
            timeouts += 1
            try await Task.sleep(for: .milliseconds(40))
            throw AppError.serverUnreachable
        }
        guard page.startIndex == 0 else { throw AppError.invalidResponse }
        let episodes = (1...20).map {
            MediaItem(id: "\(seriesID)-\($0)", title: "Episode", kind: .episode, seasonNumber: 1,
                      episodeNumber: $0, seriesID: seriesID, runtime: 600, resumePosition: 500, isPlayed: true)
        }
        return .init(items: episodes, startIndex: 0, totalCount: episodes.count)
    }

    func continueWatching(limit: Int) async throws -> [MediaItem] {
        XCTFail("Tracker-only history must not request server history")
        throw AppError.invalidResponse
    }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        XCTFail("Indexed titles should not require a library scan")
        throw AppError.invalidResponse
    }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { throw AppError.invalidResponse }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    nonisolated func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

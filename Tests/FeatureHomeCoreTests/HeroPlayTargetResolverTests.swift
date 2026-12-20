import CoreModels
import FeatureHomeCore
import XCTest

final class HeroPlayTargetResolverTests: XCTestCase {
    private let show = MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: "a")
    private let first = MediaItem(id: "s1", title: "One", kind: .season, seasonNumber: 1)
    private let second = MediaItem(id: "s2", title: "Two", kind: .season, seasonNumber: 2)

    func testLaterResumeBeatsEarlierGapWithoutCrossingAccounts() async {
        let foreign = MediaItem(id: "other", title: "Other", kind: .episode, resumePosition: 10, sourceAccountID: "b")
        let resume = MediaItem(id: "next", title: "Next", kind: .episode, resumePosition: 90)
        let provider = EpisodeProvider([
            show.id: [second, first, first.taggingSource("b")],
            first.id: [foreign, MediaItem(id: "gap", title: "Gap", kind: .episode)],
            second.id: [resume]
        ])
        let target = await HeroPlayTargetResolver.playbackTarget(for: show, provider: provider)
        XCTAssertEqual(target?.id, resume.id)
        XCTAssertEqual(target?.sourceAccountID, show.sourceAccountID)
        XCTAssertEqual(target?.resumePosition, 90)
        let reads = await provider.reads
        XCTAssertEqual(reads, [show.id, first.id, second.id])
    }

    func testCompletedSeriesOffersLastEpisodeOfLastSeason() async {
        let pilot = MediaItem(id: "pilot", title: "Pilot", kind: .episode, isPlayed: true)
        let finale = MediaItem(id: "finale", title: "Finale", kind: .episode, isPlayed: true)
        let provider = EpisodeProvider([
            show.id: [second, first], first.id: [pilot], second.id: [finale]
        ])
        let target = await HeroPlayTargetResolver.playbackTarget(for: show, provider: provider)
        XCTAssertEqual(target?.id, finale.id)
    }

    func testCancelledSeasonReadDoesNotReturnAnEarlierFallbackOrFetchAnotherSeason() async {
        let third = MediaItem(id: "s3", title: "Three", kind: .season, seasonNumber: 3)
        let provider = EpisodeProvider([
            show.id: [first, second, third],
            first.id: [MediaItem(id: "gap", title: "Gap", kind: .episode)]
        ], cancelled: second.id)
        let target = await HeroPlayTargetResolver.playbackTarget(for: show, provider: provider)
        XCTAssertNil(target)
        let reads = await provider.reads
        XCTAssertEqual(reads, [show.id, first.id, second.id])
    }
}

private actor EpisodeProvider: MediaProvider {
    nonisolated let kind: ProviderKind = .plex
    nonisolated let session = UserSession(
        server: MediaServer(id: "server", name: "Server", baseURL: URL(string: "https://example.com")!, provider: .plex),
        userID: "user", userName: "Viewer", deviceID: "device", accessToken: "fixture"
    )
    private let rows: [String: [MediaItem]]
    private let cancelled: String?
    private(set) var reads: [String] = []

    init(_ rows: [String: [MediaItem]], cancelled: String? = nil) {
        self.rows = rows
        self.cancelled = cancelled
    }

    func children(of itemID: String) async throws -> [MediaItem] {
        reads.append(itemID)
        if itemID == cancelled { throw AppError.cancelled }
        return rows[itemID] ?? []
    }

    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage { throw AppError.notFound }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    nonisolated func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

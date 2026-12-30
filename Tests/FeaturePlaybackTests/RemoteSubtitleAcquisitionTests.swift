#if canImport(AVFoundation)
import XCTest
import CoreModels
import CoreNetworking
import CoreSecureStore
import OpenSubtitlesService
@testable import TestSupportNetworking
@testable import FeaturePlayback

/// A subtitle-focused fake `MediaProvider` whose subtitle-search/download/track
/// surface is scriptable, so `RemoteSubtitleAcquisition` can be driven without a
/// real server. Advertises `.remoteSubtitles` unless constructed otherwise.
private actor FakeSubtitleProvider: MediaProvider, CapabilityReporting {
    nonisolated let kind: ProviderKind = .jellyfin
    nonisolated let session = UserSession(
        server: MediaServer(
            id: "server", name: "Server",
            baseURL: URL(string: "https://example.test")!, provider: .jellyfin
        ),
        userID: "user", userName: "User", deviceID: "device", accessToken: "token"
    )
    nonisolated let capabilities: ProviderCapability

    private let searchResults: [RemoteSubtitle]
    /// Tracks the server exposes only *after* a successful download.
    private var trackSnapshots: [[MediaTrack]]
    private(set) var searchCallCount = 0
    private(set) var downloadedIDs: [String] = []
    private var didDownload = false
    private let receiptTrack: MediaTrack?
    private let requiredContext: RemoteSubtitleContext?
    private let holdDownload: Bool
    private let searchFailure: RemoteSubtitleError?
    private var downloadContinuation: CheckedContinuation<Void, Never>?
    private(set) var receivedContexts: [RemoteSubtitleContext] = []
    var isDownloadHeld: Bool { downloadContinuation != nil }

    init(
        capabilities: ProviderCapability = [.video, .remoteSubtitles],
        searchResults: [RemoteSubtitle] = [],
        trackSnapshots: [[MediaTrack]] = [],
        receiptTrack: MediaTrack? = nil,
        requiredContext: RemoteSubtitleContext? = nil,
        holdDownload: Bool = false,
        searchFailure: RemoteSubtitleError? = nil
    ) {
        self.capabilities = capabilities
        self.searchResults = searchResults
        self.trackSnapshots = trackSnapshots
        self.receiptTrack = receiptTrack
        self.requiredContext = requiredContext
        self.holdDownload = holdDownload
        self.searchFailure = searchFailure
    }

    func remoteSubtitleSearch(itemID: String, language: String, preference: SubtitleSearchPreference) async throws -> [RemoteSubtitle] {
        searchCallCount += 1
        if let searchFailure { throw searchFailure }
        return searchResults
    }
    func downloadRemoteSubtitle(itemID: String, subtitleID: String) async throws {
        downloadedIDs.append(subtitleID)
        didDownload = true
    }
    func subtitleTracks(forItemID itemID: String) async throws -> [MediaTrack] {
        guard didDownload else { return [] }
        if trackSnapshots.count > 1 { return trackSnapshots.removeFirst() }
        return trackSnapshots.first ?? []
    }

    func remoteSubtitleSearch(context: RemoteSubtitleContext, language: String, preference: SubtitleSearchPreference) async throws -> [RemoteSubtitle] {
        if let requiredContext { XCTAssertEqual(context, requiredContext) }
        receivedContexts.append(context)
        return try await remoteSubtitleSearch(itemID: context.itemID, language: language, preference: preference)
    }

    func downloadRemoteSubtitle(context: RemoteSubtitleContext, subtitleID: String) async throws -> MediaTrack? {
        if let requiredContext { XCTAssertEqual(context, requiredContext) }
        receivedContexts.append(context)
        try await downloadRemoteSubtitle(itemID: context.itemID, subtitleID: subtitleID)
        if holdDownload { await withCheckedContinuation { downloadContinuation = $0 } }
        return receiptTrack
    }

    func subtitleTracks(context: RemoteSubtitleContext) async throws -> [MediaTrack] {
        if let requiredContext { XCTAssertEqual(context, requiredContext) }
        receivedContexts.append(context)
        return try await subtitleTracks(forItemID: context.itemID)
    }

    func releaseDownload() {
        downloadContinuation?.resume()
        downloadContinuation = nil
    }

    // Unused MediaProvider surface.
    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { MediaItem(id: id, title: "", kind: .movie) }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: page.startIndex, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest {
        PlaybackRequest(item: MediaItem(id: itemID, title: "", kind: .movie), streamURL: URL(string: "https://example.test/a.m3u8")!)
    }
    func playbackInfo(for itemID: String, mediaSourceID: String?, forceTranscode: Bool) async throws -> PlaybackRequest {
        try await playbackInfo(for: itemID)
    }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    nonisolated func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

@MainActor
private final class SpyAcquisitionHost: RemoteSubtitleAcquisitionHost {
    var subtitlePlaybackContext: RemoteSubtitleContext?
    var directSubtitlePlayback: OpenSubtitlesPlayback?
    var downloadStates: [SubtitleDownloadState] = []
    var hotLoaded: [(track: MediaTrack, language: String?, forced: Bool)] = []
    var selected: [(id: Int, userInitiated: Bool)] = []
    var primaryOff = true
    var viewerChangedSubtitle = false
    var hotLoadReturnID = 900_001

    func setSubtitleDownloadState(_ state: SubtitleDownloadState) { downloadStates.append(state) }
    func hotLoadDownloadedSubtitle(_ track: MediaTrack, preferredLanguage: String?, forced: Bool) -> Int {
        hotLoaded.append((track, preferredLanguage, forced))
        return hotLoadReturnID
    }
    func selectDownloadedSubtitle(id: Int, userInitiated: Bool) { selected.append((id, userInitiated)) }
    var canAutoSelectDownloadedSubtitle: Bool { primaryOff && !viewerChangedSubtitle }
}

private actor SubtitleServiceFixture {
    let http = RecordingHTTPClient()
    private(set) var fetches = 0
    init(downloadStatus: Int = 200) {
        http.stub(pathSuffix: "/subtitles", json: """
            {"data":[{"attributes":{"language":"en","release":"Show.S01E02.1080p.WEB-DL","files":[{"file_id":41}]}},
            {"attributes":{"language":"en","release":"Different release","files":[{"file_id":42}]}}]}
            """)
        http.stub(pathSuffix: "/login", json: #"{"token":"test-viewer-token","base_url":"vip-api.opensubtitles.com"}"#)
        http.stub(pathSuffix: "/download", json: #"{"link":"https://dl.opensubtitles.com/test.srt"}"#, status: downloadStatus)
    }

    func fetch(_ url: URL) throws -> Data {
        XCTAssertEqual(url.absoluteString, "https://dl.opensubtitles.com/test.srt")
        fetches += 1
        return Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8)
    }
}

@MainActor
final class RemoteSubtitleAcquisitionTests: XCTestCase {
    private func episode() -> PlaybackRequest {
        var item = MediaItem(id: "e2", title: "Second episode", kind: .episode)
        item.parentTitle = "Show"; item.seasonNumber = 1; item.episodeNumber = 2
        var request = PlaybackRequest(item: item, streamURL: URL(string: "https://example.test/stream")!)
        request.sourceFileName = "Show.S01E02.1080p.WEB-DL.mkv"
        return request
    }

    func testDirectFallbackSpendsOneTicketAndManualAlternateCanSpendAnother() async throws {
        let provider = FakeSubtitleProvider(capabilities: [.video])
        let host = SpyAcquisitionHost()
        let request = episode()
        let playback = try XCTUnwrap(OpenSubtitlesPlayback(request: request, provider: provider, profileID: "one", accountID: nil))
        host.directSubtitlePlayback = playback
        let api = SubtitleServiceFixture(), client = OpenSubtitlesClient(key: "fixture", http: api.http)
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = OpenSubtitlesFiles(root: root) { try await api.fetch($0) }
        let acq = RemoteSubtitleAcquisition(provider: provider, itemID: "e2", host: host, direct: client, files: files)

        acq.search(requestedLanguage: "eng", defaultLanguage: nil, preference: .default)
        await waitUntil { if case .results = host.downloadStates.last { return true }; return false }
        guard case let .results(manual)? = host.downloadStates.last else { return XCTFail("No manual choices") }
        let alternate = try XCTUnwrap(manual.first { $0.openSubtitlesFile?.matchesRelease == false })
        let search = api.http.sent
        XCTAssertEqual(search.map(\.path), ["/api/v1/subtitles"])
        XCTAssertEqual(search[0].queryItems, [
            .init(name: "episode_number", value: "2"), .init(name: "languages", value: "en"),
            .init(name: "query", value: "show"), .init(name: "season_number", value: "1"), .init(name: "type", value: "episode")
        ])
        for _ in 0..<2 { acq.autoDownload(language: "en", mode: .all, preference: .default) }
        await waitUntil { host.hotLoaded.count == 1 }
        let exact = try XCTUnwrap(manual.first { $0.openSubtitlesFile?.matchesRelease == true })
        _ = try await files.acquire(exact, scope: playback.scope, automatic: true, client: client)
        let fetches = await api.fetches
        XCTAssertEqual(api.http.sentPaths, ["/api/v1/subtitles", "/api/v1/subtitles", "/api/v1/download"])
        XCTAssertEqual(fetches, 1)
        XCTAssertFalse(exact.isHashMatch)

        acq.download(alternate, preference: .default)
        await waitUntil { host.hotLoaded.count == 2 }
        let tickets = api.http.sent.filter { $0.path.hasSuffix("/download") }
        XCTAssertEqual(tickets.compactMap { $0.json?["file_id"] as? Int }, [41, 42])
        let cached = try await files.cachedTracks(scope: playback.scope)
        XCTAssertEqual(cached.count, 2)
        for (profile, filename) in [("two", request.sourceFileName), ("one", "other.mkv")] {
            var other = request; other.sourceFileName = filename
            let scope = try XCTUnwrap(OpenSubtitlesPlayback(request: other, provider: provider, profileID: profile, accountID: nil))
            let otherTracks = try await files.cachedTracks(scope: scope.scope)
            XCTAssertTrue(otherTracks.isEmpty)
        }
    }

    func testTitleSearchOmitsOtherMoviesAndRemakesFromFuzzyServiceResults() async throws {
        var movie = MediaItem(id: "film", title: "Localized title", kind: .movie, productionYear: 2022)
        movie.originalTitle = "Original title"
        let query = try XCTUnwrap(OpenSubtitlesClient.Query(request: .init(item: movie, streamURL: URL(fileURLWithPath: "/movie.mp4"))))
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/subtitles", json: """
            {"data":[
            {"attributes":{"language":"en","feature_details":{"title":"Unrelated","year":2022},"files":[{"file_id":1}]}},
            {"attributes":{"language":"en","feature_details":{"title":"Localized title","year":1990},"files":[{"file_id":2}]}},
            {"attributes":{"language":"en","feature_details":{"title":"Original Title","year":2022},"files":[{"file_id":3}]}}
            ]}
            """)
        let matches = try await OpenSubtitlesClient(key: "fixture", http: http).search(query, language: "en")
        XCTAssertEqual(matches.compactMap(\.openSubtitlesFile?.id), [3])
    }

    func testAmbiguousFileFailureIsNotReticketedOnReplay() async throws {
        let api = SubtitleServiceFixture(), client = OpenSubtitlesClient(key: "fixture", http: api.http)
        let query = try XCTUnwrap(OpenSubtitlesClient.Query(request: episode()))
        let results = try await client.search(query, language: "en")
        let match = try XCTUnwrap(results.first)
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = OpenSubtitlesFiles(root: root) { _ in throw URLError(.networkConnectionLost) }
        do {
            _ = try await first.acquire(match, scope: "episode", automatic: true, client: client)
            XCTFail("Uncertain transfer must fail")
        } catch is URLError {}
        let replay = OpenSubtitlesFiles(root: root) { try await api.fetch($0) }
        do {
            _ = try await replay.acquire(match, scope: "episode", automatic: true, client: client)
            XCTFail("Replay must not repeat a potentially charged request")
        } catch let error as RemoteSubtitleError { XCTAssertEqual(error, .uncertainDownload) }
        XCTAssertEqual(api.http.sentPaths, ["/api/v1/subtitles", "/api/v1/download"])
    }

    func testServerMatchWinsAndTitleOnlyDirectMatchesRemainManual() async throws {
        let api = SubtitleServiceFixture(), client = OpenSubtitlesClient(key: "fixture", http: api.http)
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = OpenSubtitlesFiles(root: root) { _ in XCTFail("No direct file should be fetched"); return Data() }
        var request = episode()
        request.sourceFileName = "Show.S01E02.mkv"
        let host = SpyAcquisitionHost()
        let server = FakeSubtitleProvider(searchResults: [.init(id: "server-result", name: "English", language: "en")],
                                          receiptTrack: textSidecar(id: 5, language: "en"))
        host.directSubtitlePlayback = try XCTUnwrap(OpenSubtitlesPlayback(request: request, provider: server, profileID: "one", accountID: nil))
        let first = RemoteSubtitleAcquisition(provider: server, itemID: "e2", host: host, direct: client, files: files)
        first.autoDownload(language: "en", mode: .all, preference: .default)
        await waitUntil { host.hotLoaded.count == 1 }
        XCTAssertTrue(api.http.sentPaths.isEmpty)

        let unavailable = FakeSubtitleProvider(searchFailure: .unavailable)
        let fallback = RemoteSubtitleAcquisition(provider: unavailable, itemID: "e2", host: host, direct: client, files: files)
        fallback.autoDownload(language: "en", mode: .all, preference: .default)
        await waitUntil { !api.http.sentPaths.isEmpty }
        await settle()
        fallback.search(requestedLanguage: "en", defaultLanguage: nil, preference: .default)
        await waitUntil { if case .results = host.downloadStates.last { return true }; return false }
        guard case let .results(choices)? = host.downloadStates.last else { return XCTFail("Expected manual choices") }
        XCTAssertEqual(choices.count, 2)
        XCTAssertTrue(choices.allSatisfy { $0.openSubtitlesFile?.matchesRelease == false })
        XCTAssertEqual(api.http.sentPaths, ["/api/v1/subtitles", "/api/v1/subtitles"])
    }

    func testViewerTokenIsProfileScopedAndQuotaRejectionDoesNotBecomeAnUncertainTransfer() async throws {
        let api = SubtitleServiceFixture(downloadStatus: 406)
        let client = OpenSubtitlesClient(key: "fixture", http: api.http, store: InMemorySecureStore())
        let viewer = client.scoped(to: "one"), guest = client.scoped(to: "two")
        try await viewer.signIn(username: "viewer", password: "fixture")
        XCTAssertTrue(try viewer.hasViewer())
        XCTAssertFalse(try guest.hasViewer())
        let query = try XCTUnwrap(OpenSubtitlesClient.Query(request: episode()))
        let results = try await guest.search(query, language: "en")
        let match = try XCTUnwrap(results.first)
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = OpenSubtitlesFiles(root: root) { _ in XCTFail("Rejected ticket cannot fetch a file"); return Data() }
        for account in [viewer, guest] {
            do {
                _ = try await files.acquire(match, scope: "edition", automatic: true, client: account)
                XCTFail("Expected allowance error")
            } catch let error as RemoteSubtitleError { XCTAssertEqual(error, .downloadAllowance) }
        }
        let calls = api.http.sent
        let hosts = calls.filter { $0.path.hasSuffix("/download") }.map(\.baseURL.host)
        XCTAssertEqual(calls.map { $0.headers["Authorization"] }, [nil, nil, "Bearer test-viewer-token", nil])
        XCTAssertEqual(hosts, ["vip-api.opensubtitles.com", "api.opensubtitles.com"])
        try viewer.signOut()
        XCTAssertFalse(try viewer.hasViewer())
    }

    /// Builds the subject with the post-download poll delay collapsed to zero.
    /// Production waits ~0.7s between the 4 poll attempts because a real server
    /// attaches the sidecar asynchronously; paying that here cost these tests
    /// ~2.5s of pure sleeping and proved nothing the fake can't prove instantly.
    private func makeAcquisition(
        provider: any MediaProvider,
        host: RemoteSubtitleAcquisitionHost
    ) -> RemoteSubtitleAcquisition {
        RemoteSubtitleAcquisition(
            provider: provider, itemID: "i", host: host, pollRetryDelay: .zero
        )
    }

    /// Spins until `cond` holds, and FAILS if it never does — a silent return on
    /// timeout would turn a real regression into a green test that merely takes
    /// `timeout` seconds.
    private func waitUntil(
        timeout: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ cond: () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while await !cond() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        let held = await cond()
        XCTAssertTrue(held, "condition never became true within \(timeout)s", file: file, line: line)
    }

    /// Lets an already-unblocked task drain its remaining continuations, so a
    /// "this must NOT have happened" assertion has actually given the code under
    /// test the chance to do the thing. Bounded yields, not a wall-clock sleep.
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    private func textSidecar(id: Int, language: String?) -> MediaTrack {
        MediaTrack(
            id: id, kind: .subtitle, displayTitle: "Sub", language: language,
            deliverySource: .localFile(URL(string: "file:///tmp/\(id).srt")!),
            isImageBasedSubtitle: false, isExternal: true
        )
    }

    // MARK: search

    func testSearchWithUnsupportedProviderReportsEmptyImmediately() async {
        let provider = FakeSubtitleProvider(capabilities: [.video])
        let host = SpyAcquisitionHost()
        let acq = makeAcquisition(provider: provider, host: host)

        acq.search(requestedLanguage: "eng", defaultLanguage: nil, preference: .default)

        XCTAssertEqual(host.downloadStates, [.empty])
        let count = await provider.searchCallCount
        XCTAssertEqual(count, 0)
    }

    func testSearchWithNoLanguageReportsEmpty() async {
        let provider = FakeSubtitleProvider()
        let host = SpyAcquisitionHost()
        let acq = makeAcquisition(provider: provider, host: host)

        acq.search(requestedLanguage: nil, defaultLanguage: nil, preference: .default)

        XCTAssertEqual(host.downloadStates, [.empty])
    }

    func testSearchPublishesResultsAndRemembersLanguage() async {
        let results = [RemoteSubtitle(id: "s1", name: "English.srt", language: "eng")]
        let provider = FakeSubtitleProvider(searchResults: results)
        let host = SpyAcquisitionHost()
        let acq = makeAcquisition(provider: provider, host: host)

        acq.search(requestedLanguage: "eng", defaultLanguage: nil, preference: .default)

        XCTAssertEqual(host.downloadStates.first, .searching)
        await waitUntil { host.downloadStates.count >= 2 }
        if case .results(let subs)? = host.downloadStates.last {
            XCTAssertEqual(subs.map(\.id), ["s1"])
        } else {
            XCTFail("expected .results, got \(String(describing: host.downloadStates.last))")
        }
        XCTAssertEqual(acq.lastSearchLanguage, "eng")
    }

    func testUnconfiguredProviderPublishesActionableMessageThroughSharedState() async {
        let provider = FakeSubtitleProvider(searchFailure: .unavailable)
        let host = SpyAcquisitionHost()
        let acquisition = makeAcquisition(provider: provider, host: host)
        acquisition.search(requestedLanguage: "en", defaultLanguage: nil, preference: .default)
        await waitUntil { host.downloadStates.count == 2 }
        XCTAssertEqual(host.downloadStates.last, .unavailable(RemoteSubtitleError.unavailable.userMessage))
    }

    func testSearchWithEmptyResultsReportsEmpty() async {
        let provider = FakeSubtitleProvider(searchResults: [])
        let host = SpyAcquisitionHost()
        let acq = makeAcquisition(provider: provider, host: host)

        acq.search(requestedLanguage: "eng", defaultLanguage: nil, preference: .default)
        await waitUntil { host.downloadStates.count >= 2 }

        XCTAssertEqual(host.downloadStates.last, .empty)
    }

    func testRefreshSearchReusesLastLanguage() async {
        let provider = FakeSubtitleProvider(searchResults: [RemoteSubtitle(id: "s1", name: "n", language: "fra")])
        let host = SpyAcquisitionHost()
        let acq = makeAcquisition(provider: provider, host: host)

        acq.search(requestedLanguage: "fra", defaultLanguage: nil, preference: .default)
        await waitUntil { host.downloadStates.count >= 2 }
        acq.refreshSearch(defaultLanguage: nil, preference: .default)

        XCTAssertEqual(acq.lastSearchLanguage, "fra")
        await waitUntil { host.downloadStates.count >= 4 }
        let count = await provider.searchCallCount
        XCTAssertEqual(count, 2)
    }

    // MARK: download

    func testDownloadHotLoadsSelectsAndReportsAdded() async {
        let sidecar = textSidecar(id: 42, language: "eng")
        let provider = FakeSubtitleProvider(trackSnapshots: [[sidecar]])
        let host = SpyAcquisitionHost()
        let acq = makeAcquisition(provider: provider, host: host)

        acq.download(RemoteSubtitle(id: "dl1", name: "n", language: "eng"), preference: .default)

        XCTAssertEqual(host.downloadStates.first, .downloading("dl1"))
        await waitUntil { host.downloadStates.last == .added }
        XCTAssertEqual(host.hotLoaded.count, 1)
        XCTAssertEqual(host.hotLoaded.first?.track.id, 42)
        XCTAssertEqual(host.selected.map(\.id), [host.hotLoadReturnID])
        XCTAssertEqual(host.selected.first?.userInitiated, true)
        let downloaded = await provider.downloadedIDs
        XCTAssertEqual(downloaded, ["dl1"])
    }

    func testDownloadWaitsForRequestedLanguageBeforeSelecting() async {
        let spanish = textSidecar(id: 41, language: "es")
        let english = textSidecar(id: 42, language: "en")
        for first in [spanish, textSidecar(id: 43, language: nil)] {
            let provider = FakeSubtitleProvider(trackSnapshots: [[first], [first, english]])
            let host = SpyAcquisitionHost()
            let acq = makeAcquisition(provider: provider, host: host)

            acq.download(RemoteSubtitle(id: "dl1", name: "English", language: "eng"), preference: .default)
            await waitUntil { host.downloadStates.last == .added }

            XCTAssertEqual(host.hotLoaded.map(\.track.id), [english.id])
            XCTAssertEqual(host.selected.map(\.id), [host.hotLoadReturnID])
        }
    }

    func testDownloadFallsBackOnlyToUntaggedTrackWhenRequestedLanguageNeverArrives() async {
        let untagged = textSidecar(id: 40, language: nil)
        let provider = FakeSubtitleProvider(trackSnapshots: [[untagged, textSidecar(id: 41, language: "es")]])
        let host = SpyAcquisitionHost()
        let acq = makeAcquisition(provider: provider, host: host)

        acq.download(RemoteSubtitle(id: "dl1", name: "English", language: "eng"), preference: .default)
        await waitUntil { host.downloadStates.last == .added }

        XCTAssertEqual(host.hotLoaded.map(\.track.id), [untagged.id])
        XCTAssertEqual(host.selected.map(\.id), [host.hotLoadReturnID])
    }

    func testDownloadDoesNotSelectMismatchedLanguage() async {
        let provider = FakeSubtitleProvider(trackSnapshots: [[textSidecar(id: 41, language: "es")]])
        let host = SpyAcquisitionHost()
        let acq = makeAcquisition(provider: provider, host: host)

        acq.download(RemoteSubtitle(id: "dl1", name: "English", language: "eng"), preference: .default)
        await waitUntil { host.downloadStates.last == .added }

        XCTAssertTrue(host.hotLoaded.isEmpty)
        XCTAssertTrue(host.selected.isEmpty)
    }

    func testDownloadWithNoNewTrackStillReportsAddedAndDoesNotSelect() async {
        // Server never surfaces a new sidecar → poll returns nil.
        let provider = FakeSubtitleProvider()
        let host = SpyAcquisitionHost()
        let acq = makeAcquisition(provider: provider, host: host)

        acq.download(RemoteSubtitle(id: "dl1", name: "n", language: "eng"), preference: .default)
        await waitUntil { host.downloadStates.last == .added }

        XCTAssertTrue(host.hotLoaded.isEmpty)
        XCTAssertTrue(host.selected.isEmpty)
    }

    func testDownloadWithEmptyIDIsIgnored() async {
        let provider = FakeSubtitleProvider()
        let host = SpyAcquisitionHost()
        let acq = makeAcquisition(provider: provider, host: host)

        acq.download(RemoteSubtitle(id: "", name: "n", language: "eng"), preference: .default)

        XCTAssertTrue(host.downloadStates.isEmpty)
    }

    // MARK: auto-download

    func testReceiptHotLoadsExactTrackWithFileAndSessionContext() async {
        let context = RemoteSubtitleContext(itemID: "i", mediaSourceID: "edition-2", playSessionID: "session")
        let host = SpyAcquisitionHost()
        host.subtitlePlaybackContext = context
        let provider = FakeSubtitleProvider(
            searchResults: [RemoteSubtitle(id: "receipt", name: "English", language: "en")],
            receiptTrack: textSidecar(id: 90, language: "en"), requiredContext: context
        )
        let acquisition = makeAcquisition(provider: provider, host: host)
        acquisition.search(requestedLanguage: "en", defaultLanguage: nil, preference: .default)
        await waitUntil { if case .results = host.downloadStates.last { return true }; return false }
        acquisition.download(RemoteSubtitle(id: "receipt", name: "English", language: "en"), preference: .default)
        await waitUntil { host.downloadStates.last == .added }
        XCTAssertEqual(host.hotLoaded.first?.track.id, 90)
        let contexts = await provider.receivedContexts
        XCTAssertEqual(contexts, [context, context, context], "A precise receipt avoids unrelated track polling")
        XCTAssertEqual(host.selected.count, 1)
    }

    func testDuplicateDownloadClickDoesNotRepeatTheMutation() async {
        let provider = FakeSubtitleProvider(receiptTrack: textSidecar(id: 90, language: "en"), holdDownload: true)
        let host = SpyAcquisitionHost()
        let acquisition = makeAcquisition(provider: provider, host: host)
        let subtitle = RemoteSubtitle(id: "receipt", name: "English", language: "en")
        acquisition.download(subtitle, preference: .default)
        await waitUntil { await provider.isDownloadHeld }
        acquisition.download(subtitle, preference: .default)
        await provider.releaseDownload()
        await waitUntil { host.downloadStates.last == .added }
        let ids = await provider.downloadedIDs
        XCTAssertEqual(ids, ["receipt"])
        XCTAssertEqual(host.hotLoaded.count, 1)
    }

    func testReceiptFromReplacedPlaybackDoesNotSelectInNewSession() async {
        let host = SpyAcquisitionHost()
        host.subtitlePlaybackContext = .init(itemID: "i", mediaSourceID: "file", playSessionID: "old")
        let provider = FakeSubtitleProvider(receiptTrack: textSidecar(id: 90, language: "en"), holdDownload: true)
        let acquisition = makeAcquisition(provider: provider, host: host)
        acquisition.download(RemoteSubtitle(id: "receipt", name: "English", language: "en"), preference: .default)
        await waitUntil { await provider.isDownloadHeld }
        host.subtitlePlaybackContext = .init(itemID: "i", mediaSourceID: "file", playSessionID: "new")
        await provider.releaseDownload()
        await settle()
        XCTAssertTrue(host.hotLoaded.isEmpty)
        XCTAssertTrue(host.selected.isEmpty)
        XCTAssertFalse(host.downloadStates.contains(.added))
    }

    func testCancelledReceiptNeverSelectsAfterPlaybackStops() async {
        let host = SpyAcquisitionHost()
        let provider = FakeSubtitleProvider(receiptTrack: textSidecar(id: 90, language: "en"), holdDownload: true)
        let acquisition = makeAcquisition(provider: provider, host: host)
        acquisition.download(RemoteSubtitle(id: "receipt", name: "English", language: "en"), preference: .default)
        await waitUntil { await provider.isDownloadHeld }
        acquisition.cancelAll()
        await provider.releaseDownload()
        await settle()
        XCTAssertTrue(host.hotLoaded.isEmpty)
        XCTAssertFalse(host.downloadStates.contains(.added))
    }

    func testAutoDownloadHotLoadsAndSelectsWhenSubtitleOff() async {
        let sidecar = textSidecar(id: 7, language: "eng")
        let provider = FakeSubtitleProvider(
            searchResults: [RemoteSubtitle(id: "auto1", name: "English.srt", language: "eng")],
            trackSnapshots: [[sidecar]]
        )
        let host = SpyAcquisitionHost()
        host.primaryOff = true
        let acq = makeAcquisition(provider: provider, host: host)

        acq.autoDownload(language: "eng", mode: .all, preference: .default)
        await waitUntil { !host.hotLoaded.isEmpty }

        XCTAssertEqual(host.hotLoaded.first?.track.id, 7)
        XCTAssertEqual(host.selected.map(\.id), [host.hotLoadReturnID])
        XCTAssertEqual(host.selected.first?.userInitiated, false)
        // Auto path never publishes a manual download UI state.
        XCTAssertTrue(host.downloadStates.isEmpty)
    }

    func testAutoDownloadHotLoadsButDoesNotSelectWhenSubtitleAlreadyShown() async {
        let sidecar = textSidecar(id: 7, language: "eng")
        let provider = FakeSubtitleProvider(
            searchResults: [RemoteSubtitle(id: "auto1", name: "English.srt", language: "eng")],
            trackSnapshots: [[sidecar]]
        )
        let host = SpyAcquisitionHost()
        host.primaryOff = false
        let acq = makeAcquisition(provider: provider, host: host)

        acq.autoDownload(language: "eng", mode: .all, preference: .default)
        await waitUntil { !host.hotLoaded.isEmpty }

        XCTAssertEqual(host.hotLoaded.count, 1)
        XCTAssertTrue(host.selected.isEmpty)
    }

    func testForcedOnlyAutoDownloadDoesNotInventAForcedResult() async {
        let provider = FakeSubtitleProvider(
            searchResults: [RemoteSubtitle(id: "full", name: "English", language: "en")])
        let host = SpyAcquisitionHost()
        let acquisition = makeAcquisition(provider: provider, host: host)
        acquisition.autoDownload(language: "en", mode: .forcedOnly, preference: .default)
        await waitUntil { await provider.searchCallCount == 1 }
        await settle()
        let downloads = await provider.downloadedIDs
        XCTAssertTrue(downloads.isEmpty)
        XCTAssertTrue(host.hotLoaded.isEmpty)
    }

    func testAutoDownloadRequiresLanguageMatch() async {
        // Only a non-matching-language result exists → requireLanguageMatch drops it.
        let provider = FakeSubtitleProvider(
            searchResults: [RemoteSubtitle(id: "auto1", name: "Spanish.srt", language: "spa")],
            trackSnapshots: [[textSidecar(id: 7, language: "spa")]]
        )
        let host = SpyAcquisitionHost()
        let acq = makeAcquisition(provider: provider, host: host)

        acq.autoDownload(language: "eng", mode: .all, preference: .default)
        // The auto path IS observable: it consults the server, then the
        // language-match guard drops the only (Spanish) result. Waiting on that
        // real signal — instead of sleeping a fixed 0.5s and hoping the task got
        // far enough — makes this deterministic and instant.
        await waitUntil { await provider.searchCallCount == 1 }
        await settle()

        XCTAssertTrue(host.hotLoaded.isEmpty)
        let downloaded = await provider.downloadedIDs
        XCTAssertTrue(downloaded.isEmpty)
    }

    func testOnlySDHDoesNotDownloadRegularSearchResult() async {
        let provider = FakeSubtitleProvider(
            searchResults: [RemoteSubtitle(id: "plain", name: "English", language: "en")])
        let host = SpyAcquisitionHost()
        let acquisition = makeAcquisition(provider: provider, host: host)
        acquisition.autoDownload(language: "en", mode: .all, preference: .init(hearingImpaired: .onlySDH))
        await waitUntil { await provider.searchCallCount == 1 }
        await settle()
        let downloads = await provider.downloadedIDs
        XCTAssertTrue(downloads.isEmpty)
        XCTAssertTrue(host.hotLoaded.isEmpty)
    }

    func testSDHDownloadPreservesMetadataWithoutOverridingManualOff() async {
        let provider = FakeSubtitleProvider(
            searchResults: [.init(id: "sdh", name: "English SDH", language: "en", isHearingImpaired: true)],
            receiptTrack: textSidecar(id: 7, language: "eng"),
            holdDownload: true
        )
        let host = SpyAcquisitionHost()
        let acquisition = makeAcquisition(provider: provider, host: host)
        acquisition.autoDownload(language: "en", mode: .all, preference: .init(hearingImpaired: .onlySDH))
        await waitUntil { await provider.isDownloadHeld }
        host.viewerChangedSubtitle = true
        await provider.releaseDownload()
        await waitUntil { !host.hotLoaded.isEmpty }
        XCTAssertEqual(host.hotLoaded.first?.track.isHearingImpaired, true)
        XCTAssertTrue(host.selected.isEmpty)
    }
}
#endif

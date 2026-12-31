import CoreModels
import CoreNetworking
import Foundation
import SQLite3
import Synchronization
@testable import ProviderIPTV
import XCTest

final class IPTVIntegrationTests: XCTestCase {
    func testXtreamReplayUsesAdvertisedChannelRetentionAndServerTimeBehindTheLease() async throws {
        let start = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 60) * 60 - 3_600)
        let bytes = Data(repeating: 0x47, count: 188 * 4)
        IPTVFixture.state.handler = { request in
            let url = try XCTUnwrap(request.url)
            if url.path.contains("/timeshift/") { return (200, ["Content-Type": "video/mp2t"], bytes) }
            let action = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "action" }
            if url.lastPathComponent == "player_api.php", action == nil {
                return (200, [:], Data(#"{"user_info":{"auth":1},"server_info":{"timezone":"Asia/Kathmandu"}}"#.utf8))
            }
            if action?.value == "get_live_streams" {
                return (200, [:], Data("""
                [{"name":"Archive","stream_id":10,"tv_archive":"1","tv_archive_duration":"2"},
                 {"name":"Live only","stream_id":11,"tv_archive":0,"tv_archive_duration":2},
                 {"name":"No retention","stream_id":12,"tv_archive":1}]
                """.utf8))
            }
            return try Self.xtream(request)
        }
        let provider = try await makeXtreamGuideProvider { _, _, _, _, _ in [] }
        let lineup = try await provider.liveTVChannels()
        XCTAssertEqual(lineup.filter { $0.replayAvailability != nil }.map(\.id), ["live:10"])
        XCTAssertEqual(lineup.first(where: { $0.id == "live:10" })?.replayAvailability?.retentionDays, 2)
        let end = start.addingTimeInterval(121)
        for (id, time) in [("live:11", start), ("live:12", start), ("live:10", start.addingTimeInterval(-2 * 86_400))] {
            do {
                _ = try await provider.openLiveTVReplay(id: id, start: time, end: time.addingTimeInterval(120))
                XCTFail("Unadvertised or expired archive opened.")
            } catch { XCTAssertEqual(error as? ServerLiveTVError, .noCompatibleStream) }
        }
        let lease = try await provider.openLiveTVReplay(id: "live:10", start: start, end: end)
        guard case .authenticatedHTTP(let locator) = lease.playbackSource else { return XCTFail("Expected private delivery.") }
        XCTAssertEqual(locator.itemID, "live:10")
        let local = try await provider.resolveHTTPResource(locator)
        XCTAssertEqual(local.host, "127.0.0.1")
        XCTAssertFalse(local.absoluteString.contains("fixture-password"))
        let (body, _) = try await URLSession.shared.data(from: local)
        await lease.close()
        XCTAssertEqual(body, bytes)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Kathmandu")
        formatter.dateFormat = "yyyy-MM-dd:HH-mm"
        let expected = "/prefix/timeshift/fixture-user/fixture-password/2/\(formatter.string(from: start))/10.ts"
        let media = IPTVFixture.state.requests.compactMap(\.url).filter { $0.path.contains("/timeshift/") || $0.path.contains("/live/") }
        XCTAssertFalse(media.isEmpty)
        XCTAssertTrue(media.allSatisfy { $0.path == expected })
    }

    func testPlaylistAccountReplayOpensOnlyTheAdvertisedTemplateThroughTheProxy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let payload = Data(repeating: 0x47, count: 188 * 4)
        IPTVFixture.state.handler = { request in
            switch request.url?.path {
            case "/list":
                return (200, [:], Data("""
                #EXTM3U
                #EXTINF:-1 catchup="append" catchup-source="?start={utc}&length={duration}&token=archive-only" catchup-days="1",News
                https://provider.test/news.ts|X-Fixture-Key=entry-only
                """.utf8))
            case "/news.ts":
                return (200, ["Content-Type": "video/mp2t"], payload)
            default: throw URLError(.unsupportedURL)
            }
        }
        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list")))
        let session = try await IPTVProvider.signIn(credential: credential, name: "Fixture", deviceID: "fixture",
                                                    cacheDirectory: root, configuration: configuration())
        let provider = try IPTVProvider(
            context: .init(session: session, accountID: "list", credentialRevision: .init(),
                           localMediaContext: .init(accountID: "list", profileID: "viewer", profileNamespace: nil)),
            cacheDirectory: root, configuration: configuration()
        )
        addTeardownBlock { await provider.teardown() }
        let channels = try await provider.liveTVChannels()
        let channel = try XCTUnwrap(channels.first)
        XCTAssertEqual(channel.replayAvailability?.retentionDays, 1)
        let start = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 300)
        let lease = try await provider.openLiveTVReplay(id: channel.id, start: start, end: start.addingTimeInterval(90))
        guard case .authenticatedHTTP(let locator) = lease.playbackSource else { return XCTFail("Expected private delivery.") }
        XCTAssertEqual(locator.itemID, channel.id)
        let local = try await provider.resolveHTTPResource(locator)
        XCTAssertEqual(local.host, "127.0.0.1")
        XCTAssertFalse(local.absoluteString.contains("archive-only"))
        let (body, _) = try await URLSession.shared.data(from: local)
        await lease.close()
        XCTAssertEqual(body, payload)
        let media = IPTVFixture.state.requests.filter { $0.url?.path == "/news.ts" }
        XCTAssertFalse(media.isEmpty)
        XCTAssertTrue(media.allSatisfy {
            $0.url?.query == "start=\(Int(start.timeIntervalSince1970))&length=90&token=archive-only"
                && $0.value(forHTTPHeaderField: "X-Fixture-Key") == "entry-only"
        })
    }

    func testCurrentOnlyNativeGuidePreservesNonoverlappingXMLTVHistory() async throws {
        IPTVFixture.state.handler = { request in
            if request.url?.query?.contains("action=get_simple_data_table") == true {
                return (200, [:], Data(#"{"epg_listings":[{"id":"native","title":"TmV3cw==","start_timestamp":300,"stop_timestamp":500}]}"#.utf8))
            }
            return try Self.xtream(request)
        }
        let from = Date(timeIntervalSince1970: 100), middle = Date(timeIntervalSince1970: 300)
        let index = SavedGuideIndex(saved: [
            .init(id: "past", channelID: "live:10", title: "History", startDate: from, endDate: middle)
        ])
        let provider = try await makeXtreamGuideProvider(guideIndex: index) { _, _, _, _, _ in [] }
        let rows = try await provider.liveTVGuide(channelIDs: ["live:10"], from: from, to: Date(timeIntervalSince1970: 500))
        XCTAssertEqual(rows.map(\.id), ["past", "native"])
    }

    func testGuideDownloadReportsBytesWithoutInventingTotalsForDecodedOrUnknownBodies() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let url = try XCTUnwrap(URL(string: "https://provider.test/guide.xml"))
        let client = try IPTVClient(
            credential: IPTVCredential(mode: .playlist, address: url),
            directory: root, configuration: configuration()
        )
        addTeardownBlock { await client.cancel() }
        for headers in [
            ["Content-Length": "5"], [:], ["Content-Length": "5", "Content-Encoding": "gzip"]
        ] {
            IPTVFixture.state.handler = { _ in (200, headers, Data("<tv/>".utf8)) }
            let events = Mutex<[ServerLiveTVGuideProgress]>([])
            _ = try await ServerLiveTVGuideProgress.$report.withValue({ event in events.withLock { $0.append(event) } }) {
                try await client.guideDocument(from: url)
            }
            let progress = events.withLock { $0 }
            XCTAssertEqual(progress.first?.completed, 0)
            XCTAssertEqual(progress.last?.completed, 5)
            XCTAssertEqual(progress.last?.stage, .downloading)
            XCTAssertEqual(progress.last?.total, headers["Content-Length"] != nil && headers["Content-Encoding"] == nil ? 5 : nil)
        }
    }

    func testIndexedGuideDownloadExposesCachePolicyAndDoesNotReuseRawBytes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let url = try XCTUnwrap(URL(string: "https://provider.test/guide.xml"))
        let client = try IPTVClient(
            credential: IPTVCredential(mode: .playlist, address: url),
            directory: root, configuration: configuration()
        )
        addTeardownBlock { await client.cancel() }
        for (policy, persists, fresh) in [
            ("max-age=3600", true, true), ("no-cache", true, false), ("no-store", false, true)
        ] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { _ in (200, ["Cache-Control": policy], Data("<tv/>".utf8)) }
            let before = Date()
            let first = try await client.guideDocument(from: url)
            _ = try await client.guideDocument(from: url)
            XCTAssertEqual(first.permitsPersistence, persists)
            XCTAssertEqual(first.expiresAt > before.addingTimeInterval(1), fresh)
            XCTAssertLessThanOrEqual(first.expiresAt.timeIntervalSinceNow, 43_200)
            XCTAssertEqual(IPTVFixture.state.requests.count, 2)
        }
    }

    func testProviderPassesCompleteCatalogToIndexAndInvalidatesItOnManualRefresh() async throws {
        IPTVFixture.state.handler = { request in
            if request.url?.path == "/guide.xml" { return (200, [:], Data("<tv/>".utf8)) }
            return (200, [:], Data("""
            #EXTM3U x-tvg-url="https://provider.test/guide.xml"
            #EXTINF:-1 tvg-id="news" tvg-name="News Guide",News
            https://provider.test/news.ts
            #EXTINF:-1 tvg-id="sport",Sport
            https://provider.test/sport.ts
            """.utf8))
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/playlist"))
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Fixture", deviceID: "device",
            cacheDirectory: root, configuration: configuration()
        )
        let index = GuideIndexSpy()
        let concurrentClient = try IPTVClient(
            credential: credential, directory: root, configuration: configuration()
        )
        addTeardownBlock { await concurrentClient.cancel() }
        await index.beforeCatalog {
            IPTVFixture.state.handler = { request in
                if request.url?.path == "/guide.xml" { return (200, [:], Data("<tv/>".utf8)) }
                return (200, [:], Data("""
                #EXTM3U x-tvg-url="https://provider.test/guide.xml"
                #EXTINF:-1 tvg-id="changed",Changed
                https://provider.test/news.ts
                """.utf8))
            }
            try await concurrentClient.ensureCatalog("live", force: true)
        }
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "account", credentialRevision: .init(),
                localMediaContext: .init(accountID: "account", profileID: "profile", profileNamespace: nil)
            ), cacheDirectory: root, configuration: configuration(), guideIndex: index
        )
        let channels = try await provider.liveTVChannels()
        _ = try await provider.liveTVGuide(
            channelIDs: [XCTUnwrap(channels.first).id],
            from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500)
        )
        let metadata = await index.catalogChannels
        XCTAssertEqual(Set(metadata.compactMap(\.guideID)), ["news", "sport"])
        XCTAssertEqual(metadata.first(where: { $0.guideID == "news" })?.guideName, "News Guide")
        _ = try await provider.refreshLiveTVAvailability()
        await provider.teardown()
        let invalidations = await index.invalidations
        let cancellations = await index.cancellations
        XCTAssertEqual(invalidations, 1)
        XCTAssertEqual(cancellations, 1)
    }

    override func tearDown() {
        IPTVFixture.state.reset()
        super.tearDown()
    }

    private actor GuideIndexSpy: IPTVGuideIndexLoading {
        var catalogChannels: [IPTVProvider.IPTVGuideChannel] = []
        var invalidations = 0
        var cancellations = 0
        private var beforeRead: (@Sendable () async throws -> Void)?
        func beforeCatalog(_ action: @escaping @Sendable () async throws -> Void) { beforeRead = action }
        func programmes(
            url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
            trustsGuideIDs: Bool,
            catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
            download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
        ) async throws -> [ServerLiveTVProgramme] {
            try await beforeRead?()
            catalogChannels = try await catalog()
            _ = try await download(nil)
            return []
        }
        func invalidate() { invalidations += 1 }
        func cancel() { cancellations += 1 }
    }

    func testSavedXtreamCatalogueRestoresWithoutAnyProviderRequestAfterSignIn() async throws {
        IPTVFixture.state.handler = Self.xtream
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test/prefix")),
            username: "fixture-user", password: "fixture-password"
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Fixture", deviceID: "device",
            cacheDirectory: root, configuration: configuration()
        )
        IPTVFixture.state.reset()
        IPTVFixture.state.handler = { _ in
            XCTFail("Restoring Settings must not authenticate, refresh, tune, or fetch a guide.")
            throw URLError(.notConnectedToInternet)
        }
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "account", credentialRevision: .init(),
                localMediaContext: .init(accountID: "account", profileID: "profile", profileNamespace: nil)
            ), cacheDirectory: root, configuration: configuration()
        )
        addTeardownBlock { await provider.teardown() }
        let restored = try await provider.cachedLiveTVCatalog()
        XCTAssertEqual(restored?.channels.map(\.id), ["live:10"])
        XCTAssertEqual(restored?.supportsGuide, true)
        XCTAssertTrue(IPTVFixture.state.requests.isEmpty)
    }

    func testCacheOnlyPlaylistRestoreDistinguishesMissingAndCommittedEmptyCatalogues() async throws {
        for isFile in [false, true] {
            for hasChannels in [false, true] {
                IPTVFixture.state.reset()
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                addTeardownBlock { try FileManager.default.removeItem(at: root) }
                let credential = try IPTVCredential(
                    mode: isFile ? .file : .playlist,
                    address: XCTUnwrap(URL(string: "https://provider.test/playlist"))
                )
                let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
                let missing = try await client.cachedLiveTVCatalog()
                XCTAssertNil(missing)
                XCTAssertTrue(IPTVFixture.state.requests.isEmpty)
                let payload = Data(("#EXTM3U\n" + (hasChannels
                    ? "#EXTINF:-1,Channel\nhttps://provider.test/live.ts\n" : "")).utf8)
                IPTVFixture.state.handler = { _ in (200, [:], payload) }
                if isFile {
                    let file = root.appendingPathComponent("fixture.m3u")
                    try payload.write(to: file)
                    try await client.importFile(file)
                } else {
                    _ = try await client.liveChannels()
                }
                await client.cancel()
                IPTVFixture.state.reset()
                IPTVFixture.state.handler = { _ in
                    XCTFail("A saved catalogue read must not request a playlist or guide.")
                    throw URLError(.notConnectedToInternet)
                }
                let reopened = try IPTVClient(
                    credential: credential, directory: root, configuration: configuration()
                )
                let cached = try await reopened.cachedLiveTVCatalog()
                XCTAssertEqual(cached?.channels.map(\.name), hasChannels ? ["Channel"] : [])
                XCTAssertEqual(cached?.supportsGuide, false)
                XCTAssertTrue(IPTVFixture.state.requests.isEmpty)
                await reopened.cancel()
            }
        }
    }

    func testXtreamMoviesSeriesLiveGuideAndOpaquePlayback() async throws {
        IPTVFixture.state.handler = Self.xtream
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test/prefix")),
            username: "fixture-user", password: "fixture-password"
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Fixture", deviceID: "device",
            cacheDirectory: root, configuration: configuration()
        )
        XCTAssertEqual(session.server.baseURL.absoluteString, "https://provider.test")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(Account(id: "account", from: session)), as: UTF8.self)
            .contains("fixture-password"))
        let context = ProviderResolutionContext(
            session: session, accountID: "account", credentialRevision: .init(),
            localMediaContext: .init(accountID: "account", profileID: "profile", profileNamespace: nil)
        )
        let provider = try IPTVProvider(context: context, cacheDirectory: root, configuration: configuration())
        do {
            async let movies = provider.items(in: "movies", kind: .movie, page: .init(limit: 20))
            async let channels = provider.liveTVChannels()
            let page = try await movies
            let lineup = try await channels
            XCTAssertEqual(page.items.map(\.id), ["movie:20"])
            XCTAssertEqual(lineup.map(\.id), ["live:10"])
            XCTAssertEqual(lineup.first?.groups, ["News"])
            let seasons = try await provider.children(of: "series:30")
            XCTAssertEqual(seasons.map(\.seasonNumber), [1])
            let episodes = try await provider.children(of: XCTUnwrap(seasons.first).id)
            XCTAssertEqual(episodes.map(\.id), ["episode:30:31"])
            let request = try await provider.playbackInfo(for: "episode:30:31")
            guard case .authenticatedHTTP(let locator) = request.playbackSource else {
                return XCTFail("IPTV must use an opaque authenticated locator")
            }
            XCTAssertFalse(locator.resource.path.contains("fixture-password"))
            let playbackURL = try await provider.resolveHTTPResource(locator)
            XCTAssertEqual(playbackURL.host, "127.0.0.1")
            XCTAssertFalse(playbackURL.absoluteString.contains("fixture-password"))
            let programs = try await provider.liveTVGuide(
                channelIDs: ["live:10"], from: Date(timeIntervalSince1970: 100),
                to: Date(timeIntervalSince1970: 500)
            )
            XCTAssertEqual(programs.map(\.title), ["News"])
            try await provider.setResumePosition(120, itemID: "episode:30:31", capturedAt: Date())
            try await provider.reportPlayback(
                .init(itemID: "episode:30:31", playSessionID: request.playSessionID,
                      positionSeconds: 0, isPaused: true), event: .stop
            )
            let resumed = try await provider.continueWatching(limit: 20)
            XCTAssertEqual(resumed.map(\.id), ["episode:30:31"])
            XCTAssertEqual(resumed.first?.fallbackArtworkURL?.path, "/wide.jpg")
            XCTAssertEqual(resumed.first?.backdropURL?.path, "/still.jpg")
            XCTAssertEqual(resumed.first?.resumePosition, 120)
            try await provider.removeFromContinueWatching(itemID: "episode:30:31")
            let dismissed = try await provider.continueWatching(limit: 20)
            XCTAssertTrue(dismissed.isEmpty)
        } catch { await provider.teardown(); throw error }
        await provider.teardown()
        XCTAssertTrue(IPTVFixture.state.requests.allSatisfy { $0.url?.path.hasPrefix("/prefix/") == true })
    }

    func testVODSearchReservesLiteralTitlesAcrossEnabledCatalogs() async throws {
        let movies = (0..<60).map { "#EXTINF:-1,About Time \($0)\nhttps://provider.test/movie/\($0).mkv" }
        let playlist = (["#EXTM3U"] + movies + [
            "#EXTINF:-1,Time II\nhttps://provider.test/movie/next.mkv",
            "#EXTINF:-1,Time\nhttps://provider.test/movie/exact.mkv",
            "#EXTINF:-1,Time S01E01\nhttps://provider.test/series/time.mp4",
            "#EXTINF:-1,100%_Real\nhttps://provider.test/movie/literal.mkv"
        ]).joined(separator: "\n") + "\n"
        IPTVFixture.state.handler = { _ in (200, [:], Data(playlist.utf8)) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list")))
        let session = try await IPTVProvider.signIn(credential: credential, name: "Fixture", deviceID: "device",
                                                    cacheDirectory: root, configuration: configuration())
        let provider = try IPTVProvider(
            context: .init(session: session, accountID: "search", credentialRevision: .init(),
                           localMediaContext: .init(accountID: "search", profileID: "viewer", profileNamespace: nil)),
            cacheDirectory: root, configuration: configuration()
        )
        addTeardownBlock { await provider.teardown() }

        let hits = try await provider.search(query: "tiME", limit: 3)
        XCTAssertEqual(hits.count, 3)
        XCTAssertEqual(Set(hits.filter { $0.title == "Time" }.map(\.kind)), [.series, .movie])
        XCTAssertTrue(hits.contains { $0.title == "Time II" })
        let scoped = try await provider.search(query: "time", limit: 3, excludingLibraries: ["movies"])
        XCTAssertEqual(scoped.map(\.libraryID), ["series"])
        let literal = try await provider.search(query: "%_", limit: 3)
        XCTAssertEqual(literal.map(\.title), ["100%_Real"])
        let broad = try await provider.search(query: "time 42", limit: 3)
        XCTAssertEqual(broad.map(\.title), ["About Time 42"])
    }

    func testExternalXtreamVideosUseOriginWithoutOpeningALocalPlaybackSession() async throws {
        IPTVFixture.state.handler = Self.xtream
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test/prefix")),
            username: "fixture-user", password: "fixture-password"
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Fixture", deviceID: "device",
            cacheDirectory: root, configuration: configuration()
        )
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "account", credentialRevision: .init(),
                localMediaContext: .init(accountID: "account", profileID: "profile", profileNamespace: nil)
            ), cacheDirectory: root, configuration: configuration()
        )
        addTeardownBlock { await provider.teardown() }
        _ = try await provider.items(in: "movies", kind: .movie, page: .init(limit: 20))
        let seasons = try await provider.children(of: "series:30")
        _ = try await provider.children(of: XCTUnwrap(seasons.first).id)
        try await provider.setResumePosition(120, itemID: "episode:30:31", capturedAt: Date())
        for (id, path) in [
            ("movie:20", "/prefix/movie/fixture-user/fixture-password/20.mkv"),
            ("episode:30:31", "/prefix/series/fixture-user/fixture-password/31.mp4")
        ] {
            let request = try await provider.externalPlaybackInfo(for: id, mediaSourceID: nil)
            XCTAssertEqual(request.streamURL?.host, "provider.test")
            XCTAssertEqual(request.streamURL?.path, path)
            XCTAssertNil(request.playbackSource)
            XCTAssertNil(request.playSessionID)
            XCTAssertEqual(request.item.sourceAccountID, "account")
            if id == "episode:30:31" { XCTAssertEqual(request.startPosition, 120) }
        }
        XCTAssertTrue(IPTVFixture.state.requests.allSatisfy { $0.url?.path == "/prefix/player_api.php" })
        do {
            _ = try await provider.externalPlaybackInfo(for: "movie:20", mediaSourceID: "wrong-version")
            XCTFail("An explicit unknown source must not silently play the default")
        } catch { XCTAssertEqual(error as? ExternalPlayerError, .unsupportedSource) }
    }

    func testExternalPlaylistKeepsHeaderRequiredAndLiveSourcesInternal() async throws {
        for header in ["", "#EXTVLCOPT:http-user-agent=RequiredAgent\n", "#EXTVLCOPT:http-referrer=https://provider.test/\n"] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { _ in
                (200, [:], Data("""
                #EXTM3U
                #EXTINF:-1,Movie
                \(header)https://provider.test/movie/one.m3u8
                #EXTINF:-1,News
                https://provider.test/live/one.m3u8

                """.utf8))
            }
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            addTeardownBlock { try FileManager.default.removeItem(at: root) }
            let credential = try IPTVCredential(
                mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list"))
            )
            let session = try await IPTVProvider.signIn(
                credential: credential, name: "Fixture", deviceID: "device",
                cacheDirectory: root, configuration: configuration()
            )
            let provider = try IPTVProvider(
                context: .init(
                    session: session, accountID: "account", credentialRevision: .init(),
                    localMediaContext: .init(accountID: "account", profileID: "profile", profileNamespace: nil)
                ), cacheDirectory: root, configuration: configuration()
            )
            addTeardownBlock { await provider.teardown() }
            let movies = try await provider.items(in: "movies", kind: .movie, page: .init(limit: 20))
            let movie = try XCTUnwrap(movies.items.first)
            do {
                let request = try await provider.externalPlaybackInfo(for: movie.id, mediaSourceID: nil)
                XCTAssertTrue(header.isEmpty)
                XCTAssertEqual(request.streamURL?.absoluteString, "https://provider.test/movie/one.m3u8")
            } catch {
                XCTAssertFalse(header.isEmpty)
                XCTAssertEqual(error as? ExternalPlayerError, .unsupportedSource)
            }
            let channels = try await provider.liveTVChannels()
            do {
                _ = try await provider.externalPlaybackInfo(for: XCTUnwrap(channels.first).id, mediaSourceID: nil)
                XCTFail("A live source must use the live-session owner")
            } catch { XCTAssertEqual(error as? ExternalPlayerError, .unsupportedSource) }
        }
    }

    func testExternalDASHPlaylistUsesVLCWithoutProxyOrQualityBypass() async throws {
        IPTVFixture.state.handler = { _ in
            (200, [:], Data("#EXTM3U\n#EXTINF:-1,Movie\nhttps://provider.test/movie/one.mpd\n".utf8))
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list"))
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Fixture", deviceID: "device",
            cacheDirectory: root, configuration: configuration()
        )
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "account", credentialRevision: .init(),
                localMediaContext: .init(accountID: "account", profileID: "profile", profileNamespace: nil)
            ), cacheDirectory: root, configuration: configuration()
        )
        addTeardownBlock { await provider.teardown() }
        let movies = try await provider.items(in: "movies", kind: .movie, page: .init(limit: 20))
        let movie = try XCTUnwrap(movies.items.first)
        for player in [ExternalPlayer.infuse, .vlc] {
            do {
                let request = try await provider.externalPlaybackInfo(
                    for: movie.id, mediaSourceID: nil, player: player, streaming: .init(quality: .original)
                )
                XCTAssertEqual(player, .vlc)
                XCTAssertEqual(request.streamURL?.absoluteString, "https://provider.test/movie/one.mpd")
                XCTAssertNil(request.playSessionID)
            } catch {
                XCTAssertEqual(player, .infuse)
                XCTAssertEqual(error as? ExternalPlayerError, .unsupportedSource)
            }
        }
        do {
            _ = try await provider.externalPlaybackInfo(
                for: movie.id, mediaSourceID: nil, player: .vlc, streaming: .init(quality: .hd720)
            )
            XCTFail("An independent origin cannot honor a conversion policy")
        } catch { XCTAssertEqual(error as? ExternalPlayerError, .unsupportedSource) }
        XCTAssertTrue(IPTVFixture.state.requests.allSatisfy { $0.url?.path == "/list" })
    }

    func testFailedPlaylistRefreshKeepsPriorCatalog() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        IPTVFixture.state.handler = { _ in
            (200, [:], Data("#EXTM3U\n#EXTINF:-1,Movie\nhttps://provider.test/movie/one.mp4\n".utf8))
        }

        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list")))
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        try await client.ensureCatalog("movies")
        let before = try await client.page(library: "movies", kind: .movie, page: .init(limit: 20))
        PerformanceDiagnostics.shared.start()
        defer { PerformanceDiagnostics.shared.stop() }
        IPTVFixture.state.handler = { _ in (200, [:], Data("<html>Sign in</html>".utf8)) }
        do {
            try await client.ensureCatalog("movies", force: true)
            XCTFail("A login page is not a playlist")
        } catch {
            XCTAssertEqual(error as? LiveTVSourceImportError, .invalidPlaylist)
        }
        let after = try await client.page(library: "movies", kind: .movie, page: .init(limit: 20))
        XCTAssertEqual(after.items.map(\.id), before.items.map(\.id))
        XCTAssertEqual(after.totalCount, 1)
        let snapshot = try XCTUnwrap(PerformanceDiagnostics.shared.snapshot())
        let failed = try XCTUnwrap((snapshot.recent + snapshot.slow).first { $0.operation == .playlistImport })
        XCTAssertEqual(failed.outcome, .failed)
        XCTAssertEqual(failed.metrics.requests, 1)
        XCTAssertTrue(PerformanceDiagnostics.shared.snapshot()?.active.isEmpty == true)
    }

    func testPlaylistOutputHintAppliesOnlyToExtensionlessLiveChannels() async throws {
        IPTVFixture.state.handler = { _ in
            (200, [:], Data("""
            #EXTM3U
            #EXTINF:-1,Channel
            https://provider.test/channel
            #EXTINF:-1,Explicit HLS
            https://provider.test/channel.m3u8
            #EXTINF:-1,Movie
            https://provider.test/movie/one

            """.utf8))
        }
        for (query, expected) in [
            ("output=ts", "ts"), ("output=m3u8", "m3u8"), ("OUTPUT=TS", "ts"),
            ("output=unknown", ""), ("output=ts&output=m3u8", ""), ("", "")
        ] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let credential = try IPTVCredential(
                mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/get.php?" + query))
            )
            let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
            let channels = try await client.liveChannels()
            let channel = try XCTUnwrap(channels.first { $0.name == "Channel" })
            let delivery = try await client.delivery(channel.id)
            XCTAssertEqual(delivery.formatHint.container ?? "", expected)
            XCTAssertEqual(delivery.url.path, "/channel")
            let explicit = try XCTUnwrap(channels.first { $0.name == "Explicit HLS" })
            let hls = try await client.delivery(explicit.id)
            XCTAssertNil(hls.formatHint.container, "An explicit stream suffix takes precedence over the playlist default")
            let movies = try await client.page(library: "movies", kind: .movie, page: .init(limit: 20))
            let movie = try XCTUnwrap(movies.items.first)
            let onDemand = try await client.delivery(movie.id)
            XCTAssertNil(onDemand.formatHint.container, "A live-output preference must not alter on-demand playback")
        }
    }

    func testConcurrentCatalogRequestsAreSerializedAcrossLibraries() async throws {
        IPTVFixture.state.handler = Self.xtream
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test")),
            username: "fixture-user", password: "fixture-password"
        )
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        async let movies = client.page(library: "movies", kind: .movie, page: .init(limit: 20))
        async let series = client.page(library: "series", kind: .series, page: .init(limit: 20))
        async let live = client.liveChannels()
        let results = try await (movies, series, live)
        XCTAssertEqual(results.0.totalCount, 1)
        XCTAssertEqual(results.1.totalCount, 1)
        XCTAssertEqual(results.2.count, 1)
    }

    func testFreshLegacyPlaylistCacheIsReclassifiedOnceWithoutResettingItsAccount() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list")))
        let catalogURL = root.appendingPathComponent(credential.identity.uuidString + ".sqlite")
        do {
            let old = try IPTVCatalog(url: catalogURL, key: credential.catalogKey)
            try old.insert(IPTVRecord(
                item: MediaItem(id: "movie:old-misclassification", title: "Channel", kind: .movie, libraryID: "movies"),
                streamURL: XCTUnwrap(URL(string: "https://provider.test/channel.mp4"))
            ))
            try old.setState("playlist", String(Date().timeIntervalSince1970))
        }
        IPTVFixture.state.handler = { _ in
            (200, [:], Data("#EXTM3U\n#EXTINF:-1,Channel\nhttps://provider.test/channel.mp4\n".utf8))
        }
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        let movies = try await client.page(library: "movies", kind: .movie, page: .init(limit: 20))
        let channels = try await client.liveChannels()
        XCTAssertTrue(movies.items.isEmpty)
        XCTAssertEqual(channels.map(\.name), ["Channel"])
        XCTAssertEqual(IPTVFixture.state.requests.count, 1)
        let reopened = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        let restored = try await reopened.liveChannels()
        XCTAssertEqual(restored.map(\.id), channels.map(\.id))
        XCTAssertEqual(IPTVFixture.state.requests.count, 1, "Current mapping must reuse the refreshed catalogue")
    }

    func testCancellingOneImporterDoesNotCancelAnotherWaitingCaller() async throws {
        let entered = expectation(description: "Playlist download started")
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        IPTVFixture.state.handler = { _ in
            entered.fulfill()
            guard gate.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
            return (200, [:], Data("#EXTM3U\n#EXTINF:-1,News\nhttps://provider.test/live/1.ts\n".utf8))
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list")))
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        let first = Task { try await client.ensureCatalog("live") }
        await fulfillment(of: [entered], timeout: 3)
        let second = Task { try await client.ensureCatalog("live") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await client.pendingCatalogRequestCount < 2, ContinuousClock.now < deadline { await Task.yield() }
        let pending = await client.pendingCatalogRequestCount
        XCTAssertEqual(pending, 2)
        first.cancel()
        do { try await first.value; XCTFail("The cancelled caller must finish with cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        gate.signal()
        try await second.value
        XCTAssertEqual(IPTVFixture.state.requests.count, 1)
        let channels = try await client.liveChannels()
        XCTAssertEqual(channels.count, 1)
    }

    func testLibraryDiscoveryReadsCommittedCatalogWhileRefreshWaitsForProvider() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list"))
        )
        let body = Data("#EXTM3U\n#EXTINF:120,Movie\nhttps://provider.test/movie/1.mp4\n".utf8)
        IPTVFixture.state.handler = { _ in (200, [:], body) }
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        try await client.ensureCatalog("movies")
        let entered = expectation(description: "Refresh waiting on response")
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        IPTVFixture.state.handler = { _ in
            entered.fulfill()
            guard gate.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
            return (200, [:], body)
        }
        let refresh = Task { try await client.ensureCatalog("movies", force: true) }
        await fulfillment(of: [entered], timeout: 3)
        let discovered = expectation(description: "Fresh library remains immediately readable")
        let discovery = Task {
            let hasMovies = try await client.hasItems(in: "movies", kind: .movie)
            XCTAssertTrue(hasMovies)
            discovered.fulfill()
        }
        await fulfillment(of: [discovered], timeout: 2)
        gate.signal()
        try await refresh.value
        try await discovery.value
        XCTAssertEqual(IPTVFixture.state.requests.count, 2)
    }

    func testExpiredSavedPlaylistRemainsReadableWhileProviderRefreshIsSlow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list"))
        )
        do {
            let saved = try IPTVCatalog(
                url: root.appendingPathComponent(credential.identity.uuidString + ".sqlite"), key: credential.catalogKey
            )
            try saved.insert(IPTVRecord(
                item: MediaItem(id: "live:saved", title: "Saved channel", kind: .video, libraryID: "live"),
                streamURL: URL(string: "https://provider.test/live/saved.ts"), isLive: true
            ))
            try saved.insert(IPTVRecord(
                item: MediaItem(id: "movie:saved", title: "Saved movie", kind: .movie, libraryID: "movies"),
                streamURL: URL(string: "https://provider.test/movie/saved.mp4")
            ))
            try saved.setState("playlist-v5", String(Date().addingTimeInterval(-3_600).timeIntervalSince1970))
        }
        let started = expectation(description: "Expired playlist refresh started")
        let readable = expectation(description: "Saved channel and delivery remain available during refresh")
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        IPTVFixture.state.handler = { _ in
            started.fulfill()
            guard gate.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
            return (200, [:], Data("#EXTM3U\n#EXTINF:-1,Updated channel\nhttps://provider.test/live/new.ts\n".utf8))
        }
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        let read = Task {
            let channels = try await client.liveChannels()
            XCTAssertEqual(channels.map(\.name), ["Saved channel"])
            let count = try await client.liveChannelCount()
            XCTAssertEqual(count, 1)
            let hasGuide = try await client.hasGuideSource()
            XCTAssertFalse(hasGuide)
            let guideURLs = try await client.guideURLs()
            XCTAssertTrue(guideURLs.isEmpty)
            let hasMovies = try await client.hasItems(in: "movies", kind: .movie)
            XCTAssertTrue(hasMovies)
            let movies = try await client.page(library: "movies", kind: .movie, page: .init(limit: 20))
            XCTAssertEqual(movies.items.map(\.title), ["Saved movie"])
            let search = try await client.search("Saved", libraries: ["movies"], limit: 20)
            XCTAssertEqual(search.map(\.title), ["Saved movie"])
            let delivery = try await client.delivery("live:saved")
            XCTAssertEqual(delivery.url.path, "/live/saved.ts")
            let movieDelivery = try await client.delivery("movie:saved")
            XCTAssertEqual(movieDelivery.url.path, "/movie/saved.mp4")
            readable.fulfill()
        }
        await fulfillment(of: [started], timeout: 3)
        await fulfillment(of: [readable], timeout: 1)
        gate.signal()
        try await read.value
        let deadline = ContinuousClock.now + .seconds(5)
        var updated: [ServerLiveTVChannel] = []
        while ContinuousClock.now < deadline {
            updated = try await client.liveChannels()
            if updated.first?.name == "Updated channel" { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(updated.map(\.name), ["Updated channel"])
        XCTAssertEqual(IPTVFixture.state.requests.count, 1, "Readers must share the background refresh")
        await client.cancel()
    }

    func testCancellingExplicitWaiterDoesNotCancelBackgroundPlaylistRefresh() async throws {
        let client = try makeExpiredPlaylistClient()
        let started = expectation(description: "Background refresh started")
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        IPTVFixture.state.handler = { _ in
            started.fulfill()
            guard gate.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
            return (200, [:], Data("#EXTM3U\n#EXTINF:-1,Updated\nhttps://provider.test/live/new.ts\n".utf8))
        }
        let saved = try await client.liveChannels()
        XCTAssertEqual(saved.map(\.name), ["Saved"])
        await fulfillment(of: [started], timeout: 3)
        let waiter = Task { try await client.ensureCatalog("live", force: true) }
        let deadline = ContinuousClock.now + .seconds(3)
        while await client.pendingCatalogRequestCount != 1, ContinuousClock.now < deadline { await Task.yield() }
        let pending = await client.pendingCatalogRequestCount
        XCTAssertEqual(pending, 1, "Explicit refresh must await the in-flight replacement")
        waiter.cancel()
        do { try await waiter.value; XCTFail("Cancelled explicit refresh must finish with cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        gate.signal()
        let updatedDeadline = ContinuousClock.now + .seconds(3)
        var channels: [ServerLiveTVChannel] = []
        while ContinuousClock.now < updatedDeadline {
            channels = try await client.liveChannels()
            if channels.first?.name == "Updated" { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(channels.map(\.name), ["Updated"])
        XCTAssertEqual(IPTVFixture.state.requests.count, 1)
    }

    func testFailedBackgroundRefreshRetainsSavedPlaylistAndBacksOffButExplicitRetryThrows() async throws {
        let client = try makeExpiredPlaylistClient()
        let started = expectation(description: "Background refresh started")
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        IPTVFixture.state.handler = { _ in
            started.fulfill()
            guard gate.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
            return (200, [:], Data("<html>Provider unavailable</html>".utf8))
        }
        try await client.ensureCatalog("live")
        await fulfillment(of: [started], timeout: 3)
        let waiter = Task { try await client.ensureCatalog("live", force: true) }
        let deadline = ContinuousClock.now + .seconds(3)
        while await client.pendingCatalogRequestCount != 1, ContinuousClock.now < deadline { await Task.yield() }
        let pending = await client.pendingCatalogRequestCount
        XCTAssertEqual(pending, 1)
        gate.signal()
        do { try await waiter.value; XCTFail("A joined refresh must surface the provider failure") }
        catch { XCTAssertEqual(error as? LiveTVSourceImportError, .invalidPlaylist) }
        for _ in 0..<10 {
            let saved = try await client.liveChannels()
            XCTAssertEqual(saved.map(\.name), ["Saved"])
        }
        XCTAssertEqual(IPTVFixture.state.requests.count, 1, "Saved reads must not cause a retry storm")
        IPTVFixture.state.handler = { _ in (200, [:], Data("<html>Provider unavailable</html>".utf8)) }
        do { try await client.ensureCatalog("live", force: true); XCTFail("Explicit retry must surface failure") }
        catch { XCTAssertEqual(error as? LiveTVSourceImportError, .invalidPlaylist) }
        XCTAssertEqual(IPTVFixture.state.requests.count, 2, "Explicit retries must bypass automatic backoff")
    }

    func testTeardownCancelsBackgroundPlaylistRefresh() async throws {
        let client = try makeExpiredPlaylistClient()
        PerformanceDiagnostics.shared.start()
        defer { PerformanceDiagnostics.shared.stop() }
        let started = expectation(description: "Background refresh started")
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        IPTVFixture.state.handler = { _ in
            started.fulfill()
            guard gate.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
            return (200, [:], Data("#EXTM3U\n#EXTINF:-1,Updated\nhttps://provider.test/live/new.ts\n".utf8))
        }
        try await client.ensureCatalog("live")
        await fulfillment(of: [started], timeout: 3)
        let waiter = Task { try await client.ensureCatalog("live", force: true) }
        let deadline = ContinuousClock.now + .seconds(3)
        while await client.pendingCatalogRequestCount != 1, ContinuousClock.now < deadline { await Task.yield() }
        let pending = await client.pendingCatalogRequestCount
        XCTAssertEqual(pending, 1)
        await client.cancel()
        gate.signal()
        do { try await waiter.value; XCTFail("Teardown must cancel the in-flight refresh") }
        catch { XCTAssertEqual(IPTVSetupDiagnostic.Failure.sanitized(error).reason, .cancelled) }
        let saved = try await client.liveChannels()
        XCTAssertEqual(saved.map(\.name), ["Saved"])
        XCTAssertEqual(IPTVFixture.state.requests.count, 1)
        let snapshot = try XCTUnwrap(PerformanceDiagnostics.shared.snapshot())
        let cancelled = try XCTUnwrap((snapshot.recent + snapshot.slow).first { $0.operation == .playlistImport })
        XCTAssertEqual(cancelled.outcome, .cancelled)
        XCTAssertEqual(cancelled.metrics.requests, 1)
        XCTAssertTrue(PerformanceDiagnostics.shared.snapshot()?.active.isEmpty == true)
    }

    func testExplicitXtreamRefreshWaitsForItsOwnLibraryAfterAnotherLibraryRefresh() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        IPTVFixture.state.handler = Self.xtream
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test")),
            username: "fixture-user", password: "fixture-password"
        )
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        try await client.ensureCatalog("live")
        try await client.ensureCatalog("movies")
        do {
            let saved = try IPTVCatalog(
                url: root.appendingPathComponent(credential.identity.uuidString + ".sqlite"), key: credential.catalogKey
            )
            try saved.setState(IPTVClient.liveCatalogScope, String(Date().addingTimeInterval(-3_600).timeIntervalSince1970))
        }
        let started = expectation(description: "Stale live library refresh started")
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        IPTVFixture.state.handler = { request in
            let action = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "action" }?.value
            if action == "get_live_streams" {
                started.fulfill()
                guard gate.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
            }
            if action == "get_vod_streams" {
                return (200, [:], Data(#"[{"stream_id":20,"name":"Refreshed movie"}]"#.utf8))
            }
            return try Self.xtream(request)
        }
        let live = Task { try await client.refreshSavedLiveLineup(olderThan: 1_800) }
        await fulfillment(of: [started], timeout: 3)
        let movies = Task { try await client.ensureCatalog("movies", force: true) }
        let deadline = ContinuousClock.now + .seconds(3)
        while await client.pendingCatalogRequestCount != 2, ContinuousClock.now < deadline { await Task.yield() }
        let pending = await client.pendingCatalogRequestCount
        XCTAssertEqual(pending, 2, "Both the live waiter and the movies waiter registered")
        gate.signal()
        try await movies.value
        _ = try await live.value
        let refreshed = try await client.page(library: "movies", kind: .movie, page: .init(limit: 20))
        XCTAssertEqual(refreshed.items.map(\.title), ["Refreshed movie"])
        await client.cancel()
    }

    private func makeExpiredPlaylistClient() throws -> IPTVClient {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list")))
        do {
            let saved = try IPTVCatalog(
                url: root.appendingPathComponent(credential.identity.uuidString + ".sqlite"), key: credential.catalogKey
            )
            try saved.insert(IPTVRecord(
                item: MediaItem(id: "live:saved", title: "Saved", kind: .video, libraryID: "live"),
                streamURL: URL(string: "https://provider.test/live/saved.ts"), isLive: true
            ))
            try saved.setState("playlist-v5", String(Date().addingTimeInterval(-3_600).timeIntervalSince1970))
        }
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        addTeardownBlock { await client.cancel() }
        return client
    }

    func testPreviousURLCatalogRefreshesToRemovePlaceholderChannels() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list")))
        do {
            let old = try IPTVCatalog(
                url: root.appendingPathComponent(credential.identity.uuidString + ".sqlite"), key: credential.catalogKey
            )
            try old.insert(IPTVRecord(
                item: MediaItem(id: "live:placeholder", title: "Unavailable", kind: .video, libraryID: "live"),
                streamURL: XCTUnwrap(URL(string: "https://provider.test/%5BNO%20PUBLIC%20STREAM%5D")), isLive: true
            ))
            try old.setState("playlist-v2", String(Date().timeIntervalSince1970))
        }
        IPTVFixture.state.handler = { _ in
            (200, [:], Data("""
            #EXTM3U
            #EXTINF:-1,Unavailable
            [NO PUBLIC STREAM]
            #EXTINF:-1,News
            https://provider.test/live/news.m3u8

            """.utf8))
        }
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        let channels = try await client.liveChannels()
        XCTAssertEqual(channels.map(\.name), ["News"])
        XCTAssertEqual(IPTVFixture.state.requests.count, 1)
    }

    func testGuideHeadersAreOriginScopedAndSmallResponsesAreReused() async throws {
        IPTVFixture.state.handler = { _ in (200, ["Cache-Control": "max-age=300"], Data("<tv/>".utf8)) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let guide = try XCTUnwrap(URL(string: "https://cdn.test/guide"))
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list")),
            headers: ["X-Playlist-Key": "playlist-fixture"], guideURL: guide,
            guideHeaders: ["X-Guide-Key": "guide-fixture"]
        )
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        let first = try await client.guideData(from: guide)
        let second = try await client.guideData(from: guide)
        XCTAssertEqual(first, second)
        XCTAssertEqual(IPTVFixture.state.requests.count, 1)
        XCTAssertEqual(IPTVFixture.state.requests.first?.value(forHTTPHeaderField: "X-Guide-Key"), "guide-fixture")
        XCTAssertNil(IPTVFixture.state.requests.first?.value(forHTTPHeaderField: "X-Playlist-Key"))
    }

    func testDeclaredGuidesLoadFromStoredAccountAcrossOriginsWithoutForwardingPlaylistHeaders() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let guides = [
            "https://provider.test/guide.xml",
            "https://cdn.test/guide.xml?token=guide-only",
            "https://provider.test:8443/guide.xml",
            "http://cdn.test:8080/guide.xml"
        ]
        IPTVFixture.state.handler = { request in
            let body = request.url?.path == "/list" ? """
            #EXTM3U x-tvg-url="\(guides.joined(separator: ","))"
            #EXTINF:-1 tvg-id="NEWS.us" tvg-name="News" tvg-country="US",101 - News Live
            https://provider.test/live/news
            """ : "<tv/>"
            return (200, [:], Data(body.utf8))
        }
        let headers = [
            "Authorization": "Bearer playlist-fixture",
            "Cookie": "session=playlist-cookie",
            "X-Playlist-Key": "playlist-key",
            "Referer": "https://provider.test/list?token=playlist-fixture"
        ]
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list")),
            headers: headers
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Guide", deviceID: "fixture",
            cacheDirectory: root, configuration: configuration()
        )
        let provider = try IPTVProvider(
            context: .init(session: session, accountID: "guide", credentialRevision: .init(),
                           localMediaContext: .init(accountID: "guide", profileID: "viewer", profileNamespace: nil)),
            cacheDirectory: root, configuration: configuration()
        ) { _, _, channels, _, _ in
            XCTAssertEqual(channels.map(\.name), ["101 - News Live"])
            XCTAssertEqual(channels.map(\.guideID), ["NEWS.us"])
            XCTAssertEqual(channels.map(\.guideName), ["News"])
            XCTAssertEqual(channels.map(\.country), ["US"])
            return []
        }
        do {
            let channels = try await provider.liveTVChannels()
            _ = try await provider.liveTVGuide(
                channelIDs: channels.map(\.id), from: Date(timeIntervalSince1970: 100),
                to: Date(timeIntervalSince1970: 500)
            )
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/list" }.count, 1)
            let requests = IPTVFixture.state.requests.filter { $0.url?.path == "/guide.xml" }
            XCTAssertEqual(requests.compactMap { $0.url?.absoluteString }, guides)
            for request in requests {
                let sameOrigin = IPTVCredential.sameOrigin(credential.address, try XCTUnwrap(request.url))
                for (name, value) in headers {
                    XCTAssertEqual(request.value(forHTTPHeaderField: name), sameOrigin ? value : nil)
                }
            }
        } catch { await provider.teardown(); throw error }
        await provider.teardown()
    }

    func testPlainPlaylistAccountIDsSurviveReordering() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list")))
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        IPTVFixture.state.handler = { _ in
            (200, [:], Data("https://provider.test/one\nhttps://provider.test/two\n".utf8))
        }
        let first = try await client.liveChannels()
        IPTVFixture.state.handler = { _ in
            (200, [:], Data("https://provider.test/two\nhttps://provider.test/one\n".utf8))
        }
        try await client.ensureCatalog("live", force: true)
        let second = try await client.liveChannels()
        XCTAssertEqual(first.count, 2)
        XCTAssertEqual(Set(first.map(\.id)), Set(second.map(\.id)))
        XCTAssertEqual(first.first?.id, second.last?.id)
    }

    func testXtreamBatchGuidePrecedesNativeAPIRegardlessOfNativeAnswer() async throws {
        for (status, body) in [
            (200, #"{"epg_listings":[]}"#), (200, "{}"), (200, "[]"), (200, "invalid JSON"),
            (404, ""), (405, ""), (501, "")
        ] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { request in
                if request.url?.path == "/prefix/xmltv.php" { return (200, [:], Data("<tv/>".utf8)) }
                if request.url?.query?.contains("action=get_simple_data_table") == true {
                    return (status, [:], Data(body.utf8))
                }
                return try Self.xtream(request)
            }
            let provider = try await makeXtreamGuideProvider { data, url, channels, from, to in
                XCTAssertEqual(data, Data("<tv/>".utf8))
                XCTAssertEqual(url.path, "/prefix/xmltv.php")
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(query?.first { $0.name == "username" }?.value, "fixture-user")
                XCTAssertEqual(query?.first { $0.name == "password" }?.value, "fixture-password")
                XCTAssertEqual(channels.map(\.id), ["live:10"])
                XCTAssertEqual(channels.map(\.guideID), ["news"])
                return [.init(id: "xmltv", channelID: "live:10", title: "XMLTV", startDate: from, endDate: to)]
            }
            let programmes = try await provider.liveTVGuide(
                channelIDs: ["live:10"], from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500)
            )
            XCTAssertEqual(programmes.map(\.title), ["XMLTV"], "HTTP \(status): \(body)")
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 1)
            await provider.teardown()
        }
    }

    private static func twoChannelXtream(_ request: URLRequest) throws -> IPTVFixture.Response {
        let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
        if request.url?.path == "/prefix/xmltv.php" { return (200, [:], Data("<tv/>".utf8)) }
        if query?.first(where: { $0.name == "action" })?.value == "get_live_streams" {
            return (200, [:], Data(#"[{"stream_id":10,"name":"News","epg_channel_id":"news"},{"stream_id":11,"name":"Sports","epg_channel_id":"sports"}]"#.utf8))
        }
        if query?.first(where: { $0.name == "action" })?.value == "get_simple_data_table" {
            return (200, [:], Data(#"{"epg_listings":[]}"#.utf8))
        }
        return try xtream(request)
    }

    private func listingRequests() -> [String] {
        IPTVFixture.state.requests.compactMap { request in
            let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
            guard query?.first(where: { $0.name == "action" })?.value == "get_simple_data_table" else { return nil }
            return query?.first { $0.name == "stream_id" }?.value
        }
    }

    private actor SavedGuideIndex: IPTVGuideIndexLoading {
        var saved: [ServerLiveTVProgramme]?
        private var beforeAnswer: (@Sendable () async throws -> Void)?
        var loads: Int { downloadsFor.count }
        func beforeNextAnswer(_ action: @escaping @Sendable () async throws -> Void) { beforeAnswer = action }
        var cachedRequests: [[String]] = []
        var downloadsFor: [[String]] = []
        var updates: [URL] = []
        var invalidations = 0
        nonisolated let updateInterval: TimeInterval?
        init(saved: [ServerLiveTVProgramme]?, updateInterval: TimeInterval? = nil) {
            self.saved = saved
            self.updateInterval = updateInterval
        }
        func forget() { saved = nil }
        func programmes(
            url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
            trustsGuideIDs: Bool,
            catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
            download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
        ) async throws -> [ServerLiveTVProgramme] {
            downloadsFor.append(channels.map(\.id))
            _ = try await download(nil)
            return []
        }
        func cachedProgrammes(
            url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
            trustsGuideIDs: Bool, catalogRevision: String?, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel]
        ) async throws -> [ServerLiveTVProgramme]? {
            cachedRequests.append(channels.map(\.id))
            let action = beforeAnswer
            beforeAnswer = nil
            try await action?()
            let requested = Set(channels.map(\.id))
            return saved?.filter { requested.contains($0.channelID) }
        }
        func updateSaved(
            url: URL, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
            download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
        ) async throws -> Date? {
            updates.append(url)
            return Date(timeIntervalSince1970: 9_000)
        }
        func invalidate() { invalidations += 1 }
        func cancel() {}
    }

    func testXtreamReadsSavedGuideThenBatchAndRequestsOnlyMissingChannels() async throws {
        IPTVFixture.state.handler = Self.twoChannelXtream
        let from = Date(timeIntervalSince1970: 100), to = Date(timeIntervalSince1970: 500)
        let index = SavedGuideIndex(saved: [
            .init(id: "saved", channelID: "live:10", title: "Saved", startDate: from, endDate: to)
        ])
        let provider = try await makeXtreamGuideProvider(guideIndex: index) { _, _, _, _, _ in
            XCTFail("An indexed account does not use the document loader")
            return []
        }
        let previews = Mutex<[[String]]>([])
        let first = try await provider.liveTVGuide(channelIDs: ["live:10", "live:11"], from: from, to: to) { rows in
            XCTAssertTrue(Self.nativeGuideRequests().isEmpty)
            previews.withLock { $0.append(rows.map(\.title)) }
        }
        XCTAssertEqual(previews.withLock { $0 }, [["Saved"]])
        XCTAssertEqual(first.map(\.title), ["Saved"])
        XCTAssertEqual(listingRequests(), ["11"], "Only the channel absent from the saved guide needs a native request")
        var downloads = await index.downloadsFor
        XCTAssertEqual(downloads, [], "A saved guide that answered is neither re-read nor downloaded")
        XCTAssertFalse(IPTVFixture.state.requests.contains { $0.url?.path == "/prefix/xmltv.php" })

        await provider.invalidateLiveTVGuideCache()
        await index.forget()
        _ = try await provider.liveTVGuide(channelIDs: ["live:10", "live:11"], from: from, to: to)
        XCTAssertEqual(listingRequests(), ["11", "10", "11"])
        downloads = await index.downloadsFor
        XCTAssertEqual(downloads, [["live:10", "live:11"]])
    }

    func testNativeGuideDenialAfterPreviewRequiresSavedIndexRevalidation() async throws {
        IPTVFixture.state.handler = { request in
            if request.url?.query?.contains("get_simple_data_table") == true { return (403, [:], Data()) }
            return try Self.twoChannelXtream(request)
        }
        let from = Date(timeIntervalSince1970: 100), to = Date(timeIntervalSince1970: 500)
        let index = SavedGuideIndex(saved: [
            .init(id: "saved", channelID: "live:10", title: "Saved", startDate: from, endDate: to)
        ])
        let provider = try await makeXtreamGuideProvider(guideIndex: index) { _, _, _, _, _ in [] }
        do {
            _ = try await provider.liveTVGuide(channelIDs: ["live:10", "live:11"], from: from, to: to) { rows in
                XCTAssertEqual(rows.map(\.title), ["Saved"])
            }
            XCTFail("Indexed rows must not mask denied access.")
        } catch { XCTAssertEqual(error as? ServerLiveTVError, .permissionDenied) }
        let invalidations = await index.invalidations
        XCTAssertEqual(invalidations, 1)
        XCTAssertEqual(listingRequests(), ["11"])
    }

    func testSuccessfulEmptyXtreamBatchStillRequestsStreamsWithoutGuideIDs() async throws {
        IPTVFixture.state.handler = { request in
            let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
            if query?.first(where: { $0.name == "action" })?.value == "get_live_streams" {
                return (200, [:], Data(#"[{"stream_id":10,"name":"News","epg_channel_id":"news"},{"stream_id":12,"name":"Event 1","epg_channel_id":""},{"stream_id":13,"name":"Event 2"}]"#.utf8))
            }
            if query?.first(where: { $0.name == "action" })?.value == "get_simple_data_table" {
                return try Self.xtream(request)
            }
            return try Self.twoChannelXtream(request)
        }
        let from = Date(timeIntervalSince1970: 100), to = Date(timeIntervalSince1970: 500)
        let provider = try await makeXtreamGuideProvider { _, _, channels, _, _ in
            XCTAssertEqual(channels.map(\.id), ["live:10"], "Only XMLTV identities belong in the batch projection")
            XCTAssertEqual(channels.map(\.guideID), ["news"])
            return []
        }
        let rows = try await provider.liveTVGuide(channelIDs: ["live:12", "live:10", "live:13"], from: from, to: to)
        XCTAssertEqual(rows.map(\.channelID), ["live:12", "live:10", "live:13"])
        XCTAssertEqual(rows.map(\.title), ["News", "News", "News"])
        XCTAssertEqual(listingRequests(), ["12", "10", "13"])
        XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 1)
    }

    func testXtreamDoesNotRepeatAnEmptyChannelAnswerWithoutASavedGuide() async throws {
        IPTVFixture.state.handler = { request in
            if request.url?.path == "/prefix/xmltv.php" { return (404, [:], Data()) }
            return try Self.twoChannelXtream(request)
        }
        let from = Date(timeIntervalSince1970: 100), to = Date(timeIntervalSince1970: 500)
        let provider = try await makeXtreamGuideProvider { _, _, channels, from, to in
            channels.map { .init(id: $0.id, channelID: $0.id, title: $0.name, startDate: from, endDate: to) }
        }
        for _ in 0..<2 {
            let programmes = try await provider.liveTVGuide(channelIDs: ["live:10", "live:11"], from: from, to: to)
            XCTAssertEqual(programmes, [])
        }
        XCTAssertEqual(listingRequests(), ["10", "11"])
    }

    func testOverloadAnswerStopsGuideRequestsUntilItExpiresOrTheUserRefreshes() async throws {
        IPTVFixture.state.handler = { request in
            if request.url?.path == "/prefix/xmltv.php" { return (502, [:], Data()) }
            return try Self.twoChannelXtream(request)
        }
        let from = Date(timeIntervalSince1970: 100), to = Date(timeIntervalSince1970: 500)
        let provider = try await makeXtreamGuideProvider { _, _, _, _, _ in
            XCTFail("An overloaded provider is not asked for its whole guide either")
            return []
        }
        for _ in 0..<2 {
            do {
                _ = try await provider.liveTVGuide(channelIDs: ["live:10", "live:11"], from: from, to: to)
                XCTFail("An overload answer is a failure, not an empty guide")
            } catch { XCTAssertEqual(error as? IPTVError, .httpStatus(502)) }
        }
        XCTAssertEqual(listingRequests(), [])
        XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 3)

        await provider.invalidateLiveTVGuideCache()
        _ = try? await provider.liveTVGuide(channelIDs: ["live:10"], from: from, to: to)
        XCTAssertEqual(listingRequests(), [])
        XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 6)
    }

    func testGuideBackoffGrowsFromFiveMinutesToAnHourAndHonoursALongerRetryAfter() {
        let overloaded = IPTVError.httpStatus(502)
        XCTAssertEqual((1...6).map { IPTVClient.guideBackoffDelay(after: overloaded, failures: $0) },
                       [300, 600, 1_200, 2_400, 3_600, 3_600])
        for status in [502, 503, 504] {
            let error = IPTVError.httpStatus(status)
            XCTAssertEqual(IPTVClient.guideBackoffDelay(after: error, failures: 1, retryAfter: 7_200), 7_200)
            XCTAssertEqual(IPTVClient.guideBackoffDelay(after: error, failures: 1, retryAfter: 100_000), 86_400)
            XCTAssertEqual(IPTVClient.guideBackoffDelay(after: error, failures: 2, retryAfter: 30), 600)
            for invalid: TimeInterval? in [nil, 0, -1, TimeInterval.infinity, TimeInterval.nan] {
                XCTAssertEqual(IPTVClient.guideBackoffDelay(after: error, failures: 1, retryAfter: invalid), 300)
            }
        }
        XCTAssertEqual(IPTVClient.guideBackoffDelay(after: AppError.rateLimited(retryAfter: 30), failures: 1), 300)
        XCTAssertEqual(IPTVClient.guideBackoffDelay(after: AppError.rateLimited(retryAfter: 7_200), failures: 1), 7_200)
        XCTAssertEqual(IPTVClient.guideBackoffDelay(after: AppError.rateLimited(retryAfter: nil), failures: 2), 600)
        for other in [IPTVError.httpStatus(500), .httpStatus(404), .malformed, .authentication] {
            XCTAssertNil(IPTVClient.guideBackoffDelay(after: other, failures: 1))
        }
        XCTAssertNil(IPTVClient.guideBackoffDelay(after: URLError(.timedOut), failures: 1))
    }

    func testAutomaticGuideUpdateAsksOnlyTheSavedGuideAndNeverTheLineupOrChannels() async throws {
        IPTVFixture.state.handler = Self.twoChannelXtream
        let index = SavedGuideIndex(saved: nil)
        let provider = try await makeXtreamGuideProvider(guideIndex: index) { _, _, _, _, _ in [] }
        let requests = IPTVFixture.state.requests.count
        let due = try await provider.updateSavedLiveTVGuide()
        XCTAssertEqual(due, Date(timeIntervalSince1970: 9_000))
        let updates = await index.updates
        XCTAssertEqual(updates.map(\.path), ["/prefix/xmltv.php"])
        XCTAssertEqual(IPTVFixture.state.requests.count, requests)
    }

    func testAutomaticGuideUpdateIncludesCommittedPlaylistDeclarationsWithoutReloadingPlaylist() async throws {
        let guides = ["https://provider.test/guide.xml", "https://cdn.test/other.xml"]
        IPTVFixture.state.handler = { request in
            XCTAssertEqual(request.url?.path, "/list")
            return (200, [:], Data("""
            #EXTM3U x-tvg-url="\(guides.joined(separator: ","))"
            #EXTINF:-1 tvg-id="news",News
            https://provider.test/news.ts
            """.utf8))
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list"))
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Guide", deviceID: "fixture",
            cacheDirectory: root, configuration: configuration()
        )
        let index = SavedGuideIndex(saved: nil, updateInterval: 43_200)
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "guide", credentialRevision: .init(),
                localMediaContext: .init(accountID: "guide", profileID: "viewer", profileNamespace: nil)
            ),
            cacheDirectory: root, configuration: configuration(), guideIndex: index
        )
        addTeardownBlock { await provider.teardown() }
        let requests = IPTVFixture.state.requests.count

        let due = try await provider.updateSavedLiveTVGuide()

        let updates = await index.updates
        XCTAssertEqual(updates.map(\.absoluteString), guides)
        XCTAssertEqual(due, Date(timeIntervalSince1970: 9_000))
        XCTAssertEqual(IPTVFixture.state.requests.count, requests)
    }

    func testSavedLineupIsRefreshedByTheAutomaticUpdateAndNotByReadingIt() async throws {
        IPTVFixture.state.handler = Self.twoChannelXtream
        func lineupRequests() -> Int {
            IPTVFixture.state.requests.filter { $0.url?.query?.contains("action=get_live_streams") == true }.count
        }
        let due = try await makeXtreamGuideProvider(guideIndex: SavedGuideIndex(saved: nil, updateInterval: 0)) {
            _, _, _, _, _ in []
        }
        let before = lineupRequests()
        _ = try await due.liveTVChannels()
        XCTAssertEqual(lineupRequests(), before, "Reading a lineup below the ceiling does not refresh it")
        let next = try await due.updateSavedLiveTVGuide()
        XCTAssertEqual(lineupRequests(), before + 1)
        XCTAssertNotNil(next)

        let notDue = try await makeXtreamGuideProvider(guideIndex: SavedGuideIndex(saved: nil, updateInterval: 43_200)) {
            _, _, _, _, _ in []
        }
        let saved = lineupRequests()
        _ = try await notDue.updateSavedLiveTVGuide()
        XCTAssertEqual(lineupRequests(), saved)
    }

    func testXtreamBatchLoadsAllGuidedChannelsWithoutNativeListings() async throws {
        IPTVFixture.state.handler = { request in
            let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
            if request.url?.path == "/prefix/xmltv.php" { return (200, [:], Data("<tv/>".utf8)) }
            if query?.first(where: { $0.name == "action" })?.value == "get_live_streams" {
                return (200, [:], Data(#"[{"stream_id":10,"name":"News","epg_channel_id":"news"},{"stream_id":11,"name":"Sports","epg_channel_id":"sports"}]"#.utf8))
            }
            if query?.first(where: { $0.name == "action" })?.value == "get_simple_data_table",
               query?.first(where: { $0.name == "stream_id" })?.value == "11" {
                return (200, [:], Data(#"{"epg_listings":[]}"#.utf8))
            }
            return try Self.xtream(request)
        }
        let provider = try await makeXtreamGuideProvider { _, _, channels, from, to in
            XCTAssertEqual(channels.map(\.id), ["live:10", "live:11"])
            return channels.map { .init(id: $0.id, channelID: $0.id, title: $0.name, startDate: from, endDate: to) }
        }
        PerformanceDiagnostics.shared.start()
        defer { PerformanceDiagnostics.shared.stop() }
        let programmes = try await provider.liveTVGuide(
            channelIDs: ["live:10", "live:11"], from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500)
        )
        XCTAssertEqual(programmes.map(\.title), ["News", "Sports"])
        XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 1)
        let diagnostics = try XCTUnwrap(PerformanceDiagnostics.shared.snapshot())
        let batches = (diagnostics.recent + diagnostics.slow).filter { $0.operation == .guideFetch }
        XCTAssertEqual(batches.count, 1, "The complete API/XMLTV batch owns one span, not one per channel.")
        let batch = try XCTUnwrap(batches.first)
        XCTAssertEqual(batch.provider, .iptv)
        XCTAssertEqual(batch.outcome, .succeeded)
        XCTAssertEqual(batch.metrics.items, 2)
        XCTAssertEqual(batch.metrics.rows, 2)
        XCTAssertEqual(batch.metrics.requests, 1, "One batch request, no channel requests.")
        XCTAssertTrue(diagnostics.active.isEmpty)
    }

    private static let mixedLineup = #"[{"stream_id":10,"name":"News","epg_channel_id":"news"},{"stream_id":11,"name":"Sports","epg_channel_id":"sports"},{"stream_id":12,"name":"Loop"}]"#

    private static func nativeGuideRequests() -> [URLRequest] {
        IPTVFixture.state.requests.filter { $0.url?.query?.contains("action=get_simple_data_table") == true }
    }

    func testFreshSavedGuideIndexRequestsOnlyUncoveredChannelsIncludingMissingGuideIDs() async throws {
        IPTVFixture.state.handler = { request in
            if request.url?.path == "/prefix/xmltv.php" {
                XCTFail("A saved index must not be downloaded again.")
                return (200, [:], Data("<tv/>".utf8))
            }
            if request.url?.query?.contains("action=get_live_streams") == true {
                return (200, [:], Data(Self.mixedLineup.utf8))
            }
            return try Self.xtream(request)
        }
        let from = Date(timeIntervalSince1970: 100), to = Date(timeIntervalSince1970: 500)
        let index = SavedGuideIndex(saved: [
            .init(id: "saved", channelID: "live:10", title: "Saved", startDate: from, endDate: to)
        ])
        let provider = try await makeXtreamGuideProvider(guideIndex: index) { _, _, _, _, _ in
            XCTFail("The saved index replaces the XMLTV loader.")
            return []
        }
        let covered = try await provider.liveTVGuide(channelIDs: ["live:10"], from: from, to: to)
        XCTAssertEqual(covered.map(\.title), ["Saved"])
        XCTAssertTrue(Self.nativeGuideRequests().isEmpty, "Covered channels need no provider request.")

        let mixed = try await provider.liveTVGuide(channelIDs: ["live:10", "live:11", "live:12"], from: from, to: to)
        XCTAssertEqual(Set(mixed.map(\.channelID)), ["live:10", "live:11", "live:12"])
        XCTAssertEqual(listingRequests(), ["11", "12"])
        XCTAssertFalse(IPTVFixture.state.requests.contains { $0.url?.path == "/prefix/xmltv.php" })
        let loads = await index.loads
        XCTAssertEqual(loads, 0)
        let report = PlozzLog.recentEntries(limit: 500).last {
            $0.message.hasPrefix("IPTV_GUIDE ") && $0.message.contains("event=complete")
        }?.message
        XCTAssertEqual(report?.contains("channels=3 outcome=succeeded"), true)
        XCTAssertEqual(report?.contains(" indexed=1 "), true)
    }

    func testLineupReplacementDuringSavedLookupFallsBackToNativeListings() async throws {
        IPTVFixture.state.handler = Self.xtream
        let from = Date(timeIntervalSince1970: 100), to = Date(timeIntervalSince1970: 500)
        let index = SavedGuideIndex(saved: [
            .init(id: "saved", channelID: "live:10", title: "Saved", startDate: from, endDate: to)
        ])
        let provider = try await makeXtreamGuideProvider(guideIndex: index) { _, _, _, _, _ in [] }
        await index.beforeNextAnswer {
            _ = try await provider.refreshLiveTVAvailability()
        }
        let programmes = try await provider.liveTVGuide(channelIDs: ["live:10"], from: from, to: to)
        XCTAssertEqual(programmes.map(\.title), ["News"])
        XCTAssertEqual(Self.nativeGuideRequests().count, 1)
    }

    func testSavedIndexCoveringOnlyPartOfTheWindowUsesNativeListingsWithoutDuplicates() async throws {
        IPTVFixture.state.handler = { request in
            if request.url?.path == "/prefix/xmltv.php" {
                XCTFail("A saved index must not be downloaded again.")
                return (200, [:], Data("<tv/>".utf8))
            }
            if request.url?.query?.contains("action=get_live_streams") == true {
                return (200, [:], Data(Self.mixedLineup.utf8))
            }
            if request.url?.query?.contains("action=get_simple_data_table") == true {
                return (200, [:], Data(#"{"epg_listings":[{"id":"p1","title":"RWFybHk=","start_timestamp":"100","stop_timestamp":"300"},{"id":"p2","title":"TGF0ZQ==","start_timestamp":"300","stop_timestamp":"500"}]}"#.utf8))
            }
            return try Self.xtream(request)
        }
        let from = Date(timeIntervalSince1970: 100), middle = Date(timeIntervalSince1970: 300)
        let to = Date(timeIntervalSince1970: 500)
        let index = SavedGuideIndex(saved: [
            .init(id: "whole-1", channelID: "live:10", title: "Whole 1", startDate: from, endDate: middle),
            .init(id: "whole-2", channelID: "live:10", title: "Whole 2", startDate: middle, endDate: to),
            .init(id: "first-half", channelID: "live:11", title: "Saved first half", startDate: from, endDate: middle)
        ])
        let provider = try await makeXtreamGuideProvider(guideIndex: index) { _, _, _, _, _ in
            XCTFail("The saved index replaces the XMLTV loader.")
            return []
        }
        let programmes = try await provider.liveTVGuide(channelIDs: ["live:10", "live:11"], from: from, to: to)
        XCTAssertEqual(programmes.filter { $0.channelID == "live:10" }.map(\.title), ["Whole 1", "Whole 2"])
        XCTAssertEqual(programmes.filter { $0.channelID == "live:11" }.map(\.title), ["Early", "Late"])
        XCTAssertEqual(listingRequests(), ["11"])
        let loads = await index.loads
        XCTAssertEqual(loads, 0)
        let report = PlozzLog.recentEntries(limit: 500).last {
            $0.message.hasPrefix("IPTV_GUIDE ") && $0.message.contains("event=complete")
        }?.message
        XCTAssertEqual(report?.contains(" indexed=1 "), true, "Only fully covered channels count as indexed.")
    }

    func testPartlySavedListingsSurviveEmptyUnavailableAndFailedNativeRequests() async throws {
        for status in [200, 404, 405, 501, 503] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { request in
                if request.url?.query?.contains("action=get_live_streams") == true {
                    return (200, [:], Data(Self.mixedLineup.utf8))
                }
                if request.url?.query?.contains("action=get_simple_data_table") == true {
                    return (status, [:], Data(#"{"epg_listings":[]}"#.utf8))
                }
                return try Self.xtream(request)
            }
            let from = Date(timeIntervalSince1970: 100), to = Date(timeIntervalSince1970: 500)
            let index = SavedGuideIndex(saved: [
                .init(id: "first-half", channelID: "live:10", title: "Saved first half", startDate: from,
                      endDate: Date(timeIntervalSince1970: 300))
            ])
            let provider = try await makeXtreamGuideProvider(guideIndex: index) { _, _, _, _, _ in
                XCTFail("The saved index replaces the XMLTV loader.")
                return []
            }
            do {
                let programmes = try await provider.liveTVGuide(channelIDs: ["live:10"], from: from, to: to)
                XCTAssertNotEqual(status, 503, "A failed native request must remain an incomplete result")
                XCTAssertEqual(programmes.map(\.title), ["Saved first half"])
            } catch {
                let partial = try XCTUnwrap(error as? ServerLiveTVPartialGuideError, "HTTP \(status): \(error)")
                XCTAssertEqual(partial.programmes.map(\.title), ["Saved first half"])
                XCTAssertEqual(partial.failure as? IPTVError, .httpStatus(503))
            }
            XCTAssertEqual(Self.nativeGuideRequests().count, 1)
            XCTAssertFalse(IPTVFixture.state.requests.contains { $0.url?.path == "/prefix/xmltv.php" })
            await provider.teardown()
        }
    }

    func testSavedIndexRowsSurviveMissingChannelFailureAndBackoff() async throws {
        IPTVFixture.state.handler = { request in
            if request.url?.query?.contains("action=get_live_streams") == true {
                return (200, [:], Data(Self.mixedLineup.utf8))
            }
            if request.url?.query?.contains("action=get_simple_data_table") == true {
                return (502, [:], Data())
            }
            return try Self.xtream(request)
        }
        let from = Date(timeIntervalSince1970: 100), to = Date(timeIntervalSince1970: 500)
        let index = SavedGuideIndex(saved: [
            .init(id: "saved", channelID: "live:10", title: "Saved", startDate: from, endDate: to)
        ])
        let provider = try await makeXtreamGuideProvider(guideIndex: index) { _, _, _, _, _ in [] }
        for _ in 0..<2 {
            do {
                _ = try await provider.liveTVGuide(channelIDs: ["live:10", "live:11"], from: from, to: to)
                XCTFail("Missing channel failures must remain retryable")
            } catch {
                let partial = try XCTUnwrap(error as? ServerLiveTVPartialGuideError)
                XCTAssertEqual(partial.programmes.map(\.title), ["Saved"])
                XCTAssertEqual(partial.failure as? IPTVError, .httpStatus(502))
            }
        }
        XCTAssertEqual(listingRequests(), ["11"], "The second attempt honors provider backoff")
        let covered = try await provider.liveTVGuide(channelIDs: ["live:10"], from: from, to: to)
        XCTAssertEqual(covered.map(\.title), ["Saved"], "Backoff does not prevent fully cached answers")
        XCTAssertFalse(IPTVFixture.state.requests.contains { $0.url?.path == "/prefix/xmltv.php" })
        let loads = await index.loads
        XCTAssertEqual(loads, 0)
    }

    func testUnsavedGuideIndexDownloadsBatchBeforeNativeListings() async throws {
        IPTVFixture.state.handler = { request in
            if request.url?.path == "/prefix/xmltv.php" {
                return (200, [:], Data("<tv/>".utf8))
            }
            return try Self.xtream(request)
        }
        let index = SavedGuideIndex(saved: nil)
        let provider = try await makeXtreamGuideProvider(guideIndex: index) { _, _, _, _, _ in [] }
        let programmes = try await provider.liveTVGuide(
            channelIDs: ["live:10"], from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500)
        )
        XCTAssertEqual(programmes.map(\.title), ["News"])
        XCTAssertEqual(Self.nativeGuideRequests().count, 1)
        let loads = await index.loads
        XCTAssertEqual(loads, 1)
    }

    func testFreshBatchFillsInternalGapsAndMissingChannelsWithoutRefetchingCoveredOrDuplicateStreams() async throws {
        IPTVFixture.state.handler = { request in
            if request.url?.query?.contains("action=get_live_streams") == true {
                return (200, [:], Data(Self.mixedLineup.utf8))
            }
            if request.url?.query?.contains("action=get_simple_data_table") == true {
                return (200, [:], Data(#"{"epg_listings":[{"id":"native","title":"TmF0aXZl","start_timestamp":"100","stop_timestamp":"500"}]}"#.utf8))
            }
            return try Self.twoChannelXtream(request)
        }
        let from = Date(timeIntervalSince1970: 100), to = Date(timeIntervalSince1970: 500)
        let provider = try await makeXtreamGuideProvider { _, _, channels, _, _ in
            XCTAssertEqual(channels.map(\.id), ["live:10", "live:11"])
            return [
                .init(id: "covered", channelID: "live:10", title: "Covered", startDate: from, endDate: to),
                .init(id: "before", channelID: "live:11", title: "Before gap", startDate: from,
                      endDate: Date(timeIntervalSince1970: 200)),
                .init(id: "after", channelID: "live:11", title: "After gap",
                      startDate: Date(timeIntervalSince1970: 300), endDate: to)
            ]
        }
        let rows = try await provider.liveTVGuide(
            channelIDs: ["live:10", "live:11", "live:12", "live:11"], from: from, to: to
        )
        XCTAssertEqual(rows.map(\.channelID), ["live:10", "live:11", "live:12"])
        XCTAssertEqual(rows.map(\.title), ["Covered", "Native", "Native"])
        XCTAssertEqual(listingRequests(), ["11", "12"])
        XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 1)
    }

    func testMalformedNativeAnswerSkipsChannelAndUnavailableEndpointReturnsGatheredListings() async throws {
        for status in [200, 404, 405, 501] {
            for failingID in [10, 11] {
                IPTVFixture.state.reset()
                IPTVFixture.state.handler = { request in
                    if request.url?.path == "/prefix/xmltv.php" { return (404, [:], Data()) }
                    if request.url?.query?.contains("action=get_live_streams") == true {
                        return (200, [:], Data(#"[{"stream_id":10,"name":"News","epg_channel_id":"news"},{"stream_id":11,"name":"Sports","epg_channel_id":"sports"},{"stream_id":12,"name":"Films","epg_channel_id":"films"}]"#.utf8))
                    }
                    if request.url?.query?.contains("action=get_simple_data_table") == true,
                       request.url?.query?.contains("stream_id=\(failingID)") == true {
                        return (status, [:], Data("{}".utf8))
                    }
                    return try Self.xtream(request)
                }
                let provider = try await makeXtreamGuideProvider { _, _, _, _, _ in
                    XCTFail("An absent batch guide must use only native listings.")
                    return []
                }
                let rows = try await provider.liveTVGuide(
                    channelIDs: ["live:10", "live:11", "live:12"],
                    from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500)
                )
                let expected = status == 200 ? [10, 11, 12].filter { $0 != failingID } : [10, 11, 12].filter { $0 < failingID }
                XCTAssertEqual(Set(rows.map(\.channelID)), Set(expected.map { "live:\($0)" }))
                XCTAssertEqual(Self.nativeGuideRequests().count, status == 200 ? 3 : failingID - 9)
                XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 1)
                await provider.teardown()
            }
        }
    }

    func testTransientNativeFailureKeepsRetrievedListingsAndStopsAskingTheEndpoint() async throws {
        for status in [401, 403, 429, 502, 503, 0] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { request in
                if request.url?.path == "/prefix/xmltv.php" { return (404, [:], Data()) }
                if request.url?.query?.contains("action=get_live_streams") == true {
                    return (200, [:], Data(#"[{"stream_id":10,"name":"News","epg_channel_id":"news"},{"stream_id":11,"name":"Sports","epg_channel_id":"sports"},{"stream_id":12,"name":"Films","epg_channel_id":"films"}]"#.utf8))
                }
                if request.url?.query?.contains("action=get_simple_data_table") == true,
                   request.url?.query?.contains("stream_id=11") == true {
                    if status == 0 { throw URLError(.timedOut) }
                    return (status, [:], Data())
                }
                return try Self.xtream(request)
            }
            let provider = try await makeXtreamGuideProvider { _, _, _, _, _ in
                XCTFail("A failing native endpoint must not trigger a whole-guide download.")
                return []
            }
            do {
                _ = try await provider.liveTVGuide(
                    channelIDs: ["live:10", "live:11", "live:12"], from: Date(timeIntervalSince1970: 100),
                    to: Date(timeIntervalSince1970: 500)
                )
                XCTFail("An incomplete batch must retain its failure.")
            } catch where status == 401 || status == 403 {
                XCTAssertEqual(error as? ServerLiveTVError, .permissionDenied)
            } catch {
                let partial = try XCTUnwrap(error as? ServerLiveTVPartialGuideError, "HTTP \(status): \(error)")
                XCTAssertEqual(Set(partial.programmes.map(\.channelID)), ["live:10"])
                if status == 429 {
                    guard case AppError.rateLimited = partial.failure else {
                        return XCTFail("Expected the original rate limit.")
                    }
                } else if status == 0 {
                    XCTAssertEqual((partial.failure as? URLError)?.code, .timedOut)
                } else { XCTAssertEqual(partial.failure as? IPTVError, .httpStatus(status)) }
            }
            XCTAssertEqual(Self.nativeGuideRequests().count, 2, "The endpoint is not asked again after it fails.")
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 1)
            await provider.teardown()
        }
    }

    func testSavedLineupServesRelaunchWithoutOpeningRecordsAndFollowsARefresh() async throws {
        let lineup = Mutex(#"[{"stream_id":10,"num":4,"name":"News","epg_channel_id":"news","category_id":"1"}]"#)
        IPTVFixture.state.handler = { request in
            if request.url?.query?.contains("action=get_live_streams") == true {
                return (200, [:], Data(lineup.withLock { $0 }.utf8))
            }
            return try Self.xtream(request)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test/prefix")),
            username: "fixture-user", password: "fixture-password"
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Guide", deviceID: "fixture",
            cacheDirectory: root, configuration: configuration()
        )
        let from = Date(timeIntervalSince1970: 100), to = Date(timeIntervalSince1970: 500)
        let index = SavedGuideIndex(saved: [
            .init(id: "saved", channelID: "live:10", title: "Saved", startDate: from, endDate: to)
        ])
        func make() throws -> IPTVProvider {
            try IPTVProvider(
                context: .init(session: session, accountID: "guide", credentialRevision: .init(),
                               localMediaContext: .init(accountID: "guide", profileID: "viewer", profileNamespace: nil)),
                cacheDirectory: root, configuration: configuration(), guideLoader: { _, _, _, _, _ in [] }, guideIndex: index
            )
        }
        let provider = try make()
        let first = try await provider.liveTVChannels()
        XCTAssertEqual(first.map(\.name), ["News"])
        XCTAssertEqual(first.map(\.number), ["4"])
        XCTAssertEqual(first.first?.groups, ["News"])
        await provider.teardown()

        let files = try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".sqlite") }
        let path = root.appendingPathComponent(try XCTUnwrap(files.first)).path
        XCTAssertEqual(files.count, 1)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        XCTAssertEqual(
            sqlite3_exec(handle, "UPDATE entries SET payload = x'00' WHERE live = 1", nil, nil, nil), SQLITE_OK
        )
        XCTAssertEqual(sqlite3_changes(handle), 1)
        XCTAssertEqual(sqlite3_close(handle), SQLITE_OK)

        let relaunched = try make()
        let saved = try await relaunched.cachedLiveTVCatalog()
        XCTAssertEqual(saved?.channels, first)
        let beforeGuide = IPTVFixture.state.requests.count
        for _ in 0..<2 {
            let savedRows = try await relaunched.liveTVGuide(channelIDs: ["live:10"], from: from, to: to)
            XCTAssertEqual(savedRows.map(\.title), ["Saved"], "Saved guide lookup must not query live records")
        }
        XCTAssertEqual(IPTVFixture.state.requests.count, beforeGuide)

        lineup.withLock {
            $0 = #"[{"stream_id":10,"num":4,"name":"News Renamed","category_id":"1"},"#
                + #"{"stream_id":11,"name":"Sport","category_id":"1"}]"#
        }
        _ = try await relaunched.refreshLiveTVAvailability()
        let refreshed = try await relaunched.liveTVChannels()
        XCTAssertEqual(refreshed.map(\.name), ["News Renamed", "Sport"])
        XCTAssertEqual(refreshed.map(\.number), ["4", "2"])
        await relaunched.teardown()

        let again = try make()
        let afterRefresh = try await again.cachedLiveTVCatalog()
        XCTAssertEqual(afterRefresh?.channels, refreshed)
        await again.teardown()
    }

    func testAvailableBatchNeverProbesUnavailableNativeEndpoint() async throws {
        for status in [404, 405, 501] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { request in
                if request.url?.path == "/prefix/xmltv.php" { return (200, [:], Data("<tv/>".utf8)) }
                if request.url?.query?.contains("action=get_live_streams") == true {
                    return (200, [:], Data(#"[{"stream_id":10,"name":"News","epg_channel_id":"news"},{"stream_id":11,"name":"Sports","epg_channel_id":"sports"}]"#.utf8))
                }
                if request.url?.query?.contains("action=get_simple_data_table") == true {
                    return (status, [:], Data())
                }
                return try Self.xtream(request)
            }
            let provider = try await makeXtreamGuideProvider { _, _, channels, from, to in
                XCTAssertEqual(channels.map(\.id), ["live:10", "live:11"])
                return channels.map {
                    .init(id: $0.id, channelID: $0.id, title: $0.name, startDate: from, endDate: to)
                }
            }
            let programmes = try await provider.liveTVGuide(
                channelIDs: ["live:10", "live:11"], from: Date(timeIntervalSince1970: 100),
                to: Date(timeIntervalSince1970: 500)
            )
            XCTAssertEqual(programmes.count, 2)
            XCTAssertEqual(IPTVFixture.state.requests.filter {
                $0.url?.query?.contains("action=get_simple_data_table") == true
            }.count, 0)
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 1)
            await provider.teardown()
        }
    }

    func testXtreamGuideDoesNotHideAuthenticationRateLimitOrTransportFailures() async throws {
        for (status, body) in [
            (401, ""), (403, ""), (429, ""), (500, ""), (0, ""),
            (200, #"{"user_info":{"auth":0}}"#), (200, #"{"auth":0}"#)
        ] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { request in
                if request.url?.path == "/prefix/xmltv.php" { return (404, [:], Data()) }
                if request.url?.query?.contains("action=get_simple_data_table") == true {
                    if status == 0 { throw URLError(.timedOut) }
                    return (status, [:], Data(body.utf8))
                }
                return try Self.xtream(request)
            }
            let provider = try await makeXtreamGuideProvider { _, _, _, _, _ in
                XCTFail("Authentication and transient failures must not trigger XMLTV")
                return []
            }
            PerformanceDiagnostics.shared.start()
            defer { PerformanceDiagnostics.shared.stop() }
            do {
                _ = try await provider.liveTVGuide(
                    channelIDs: ["live:10"], from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500)
                )
                XCTFail("The original error must remain visible")
            } catch {
                if status == 401 || status == 403 || status == 200 {
                    XCTAssertEqual(error as? ServerLiveTVError, .permissionDenied)
                } else if status == 0 {
                    XCTAssertEqual((error as? URLError)?.code, .timedOut)
                } else if status == 429 {
                    guard case AppError.rateLimited = error else { return XCTFail("Expected rate limit, got \(error)") }
                } else {
                    XCTAssertEqual(error as? IPTVError, .httpStatus(status))
                }
            }
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 1)
            let snapshot = try XCTUnwrap(PerformanceDiagnostics.shared.snapshot())
            let batch = try XCTUnwrap((snapshot.recent + snapshot.slow).first { $0.operation == .guideFetch })
            XCTAssertEqual(batch.outcome, .failed)
            XCTAssertEqual(batch.metrics.items, 1)
            XCTAssertEqual(batch.metrics.requests, 2)
            XCTAssertTrue(PerformanceDiagnostics.shared.snapshot()?.active.isEmpty == true)
            await provider.teardown()
        }
    }

    func testBatchFailureNeverRequestsNativeListings() async throws {
        for status in [401, 429, 503] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { request in
                if request.url?.query?.contains("action=get_live_streams") == true {
                    return (200, [:], Data(#"[{"stream_id":10,"name":"News","epg_channel_id":"news"},{"stream_id":11,"name":"Sports","epg_channel_id":"sports"}]"#.utf8))
                }
                if request.url?.query?.contains("action=get_simple_data_table") == true,
                   request.url?.query?.contains("stream_id=11") == true {
                    return (200, [:], Data(#"{"epg_listings":[]}"#.utf8))
                }
                if request.url?.path == "/prefix/xmltv.php" { return (status, [:], Data()) }
                return try Self.xtream(request)
            }
            let provider = try await makeXtreamGuideProvider { _, _, _, _, _ in
                XCTFail("A failed fallback response must not be parsed or published as an empty success.")
                return []
            }
            do {
                _ = try await provider.liveTVGuide(
                    channelIDs: ["live:10", "live:11"], from: Date(timeIntervalSince1970: 100),
                    to: Date(timeIntervalSince1970: 500)
                )
                XCTFail("A successful native row does not make the whole mixed batch complete.")
            } catch {
                if status == 401 {
                    XCTAssertEqual(error as? ServerLiveTVError, .permissionDenied)
                } else if status == 429 {
                    guard case AppError.rateLimited = error else { return XCTFail("Expected rate limit") }
                } else { XCTAssertEqual(error as? IPTVError, .httpStatus(status)) }
            }
            let channels = try await provider.cachedLiveTVCatalog()
            XCTAssertEqual(channels?.channels.map(\.id), ["live:10", "live:11"])
            XCTAssertEqual(IPTVFixture.state.requests.filter {
                $0.url?.query?.contains("action=get_simple_data_table") == true
            }.count, 0)
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count,
                           [429, 503].contains(status) ? 3 : 1,
                           "Transient failures retry the same fallback endpoint, without selecting another source.")
            await provider.teardown()
        }
    }

    func testMalformedGuideDoesNotDiscardOtherConfiguredGuideListingsInEitherOrder() async throws {
        let broken = try XCTUnwrap(URL(string: "https://cdn.test/broken.xml"))
        let working = try XCTUnwrap(URL(string: "https://cdn.test/working.xml"))
        for brokenFirst in [true, false] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { request in
                if request.url == broken { return (200, [:], Data("<html/>".utf8)) }
                if request.url == working { return (200, [:], Data("<tv/>".utf8)) }
                if request.url?.query?.contains("action=get_live_streams") == true {
                    return (200, [:], Data(#"[{"stream_id":10,"name":"News"},{"stream_id":11,"name":"Sports"}]"#.utf8))
                }
                return try Self.xtream(request)
            }
            let urls = brokenFirst ? [broken, working] : [working, broken]
            let provider = try await makeXtreamGuideProvider(
                guideURL: urls[0], additionalGuideURLs: [urls[1]]
            ) { data, _, _, from, to in
                guard data == Data("<tv/>".utf8) else { throw LiveTVSourceImportError.invalidGuide }
                return [.init(id: "valid", channelID: "live:10", title: "Valid", startDate: from, endDate: to)]
            }
            do {
                _ = try await provider.liveTVGuide(
                    channelIDs: ["live:10", "live:11"], from: Date(timeIntervalSince1970: 100),
                    to: Date(timeIntervalSince1970: 500)
                )
                XCTFail("Incomplete guide coverage must retain its failure.")
            } catch {
                let partial = try XCTUnwrap(error as? ServerLiveTVPartialGuideError)
                XCTAssertEqual(partial.programmes.map(\.title), ["Valid"])
                XCTAssertEqual(partial.failure as? LiveTVSourceImportError, .invalidGuide)
            }
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url == broken || $0.url == working }.count, 2)
            XCTAssertFalse(IPTVFixture.state.requests.contains { $0.url?.path == "/prefix/xmltv.php" })
            await provider.teardown()
        }
    }

    func testExplicitXtreamGuideBypassesNativeAPIAndFailedFallbackRemainsAnError() async throws {
        let guideURL = try XCTUnwrap(URL(string: "https://cdn.test/guide.xml"))
        IPTVFixture.state.handler = { request in
            if request.url == guideURL { return (200, [:], Data("<tv/>".utf8)) }
            return try Self.xtream(request)
        }
        let configured = try await makeXtreamGuideProvider(guideURL: guideURL) { _, url, _, _, _ in
            XCTAssertEqual(url, guideURL)
            return []
        }
        XCTAssertFalse(configured.usesPerChannelLiveTVGuide)
        _ = try await configured.liveTVGuide(
            channelIDs: ["live:10"], from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500)
        )
        XCTAssertFalse(IPTVFixture.state.requests.contains { $0.url?.query?.contains("get_simple_data_table") == true })
        await configured.teardown()
        IPTVFixture.state.reset()
        IPTVFixture.state.handler = { request in
            if request.url?.path == "/prefix/xmltv.php" { return (403, [:], Data()) }
            if request.url?.query?.contains("action=get_simple_data_table") == true {
                return (200, [:], Data(#"{"epg_listings":[]}"#.utf8))
            }
            return try Self.xtream(request)
        }
        let fallback = try await makeXtreamGuideProvider { _, _, _, _, _ in
            XCTFail("Rejected XMLTV must not reach the parser")
            return []
        }
        XCTAssertTrue(fallback.usesPerChannelLiveTVGuide)
        do {
            _ = try await fallback.liveTVGuide(
                channelIDs: ["live:10"], from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500)
            )
            XCTFail("A failed fallback must not look like an empty successful guide")
        } catch { XCTAssertEqual(error as? ServerLiveTVError, .permissionDenied) }
    }

    func testMissingExplicitXtreamGuideTriesOneStandardWholeGuideWithoutPerChannelFanout() async throws {
        let guideURL = try XCTUnwrap(URL(string: "https://cdn.test/missing.xml"))
        IPTVFixture.state.handler = { request in
            if request.url == guideURL { return (404, ["Content-Type": "text/html"], Data()) }
            if request.url?.path == "/prefix/xmltv.php" { return (200, [:], Data("<tv/>".utf8)) }
            return try Self.xtream(request)
        }
        let provider = try await makeXtreamGuideProvider(guideURL: guideURL) { _, url, channels, from, to in
            XCTAssertEqual(url.path, "/prefix/xmltv.php")
            return channels.map {
                .init(id: $0.id, channelID: $0.id, title: "Recovered", startDate: from, endDate: to)
            }
        }
        let programmes = try await provider.liveTVGuide(
            channelIDs: ["live:10"], from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500)
        )
        XCTAssertEqual(programmes.map(\.title), ["Recovered"])
        XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url == guideURL }.count, 1)
        XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 1)
        XCTAssertFalse(IPTVFixture.state.requests.contains { $0.url?.query?.contains("get_simple_data_table") == true })
    }

    func testMissingExplicitGuideKeepsOtherOverridesPreferredAndHeadersOriginScoped() async throws {
        let missing = try XCTUnwrap(URL(string: "https://cdn.test/missing.xml"))
        let working = try XCTUnwrap(URL(string: "https://provider.test/working.xml"))
        IPTVFixture.state.handler = { request in
            if request.url == missing {
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Guide-Key"), "guide-fixture")
                return (404, [:], Data())
            }
            if request.url == working || request.url?.path == "/prefix/xmltv.php" {
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Guide-Key"))
                return (200, [:], Data("<tv/>".utf8))
            }
            if request.url?.query?.contains("action=get_live_streams") == true {
                return (200, [:], Data(#"[{"stream_id":10,"name":"News"},{"stream_id":11,"name":"Sports"}]"#.utf8))
            }
            return try Self.xtream(request)
        }
        let provider = try await makeXtreamGuideProvider(
            guideURL: missing, additionalGuideURLs: [working], guideHeaders: ["X-Guide-Key": "guide-fixture"]
        ) { _, url, channels, from, to in
            if url == working {
                return [.init(id: "preferred", channelID: "live:10", title: "Preferred", startDate: from, endDate: to)]
            }
            XCTAssertEqual(channels.map(\.id), ["live:11"])
            return [.init(id: "recovered", channelID: "live:11", title: "Recovered", startDate: from, endDate: to)]
        }
        let programmes = try await provider.liveTVGuide(
            channelIDs: ["live:10", "live:11"], from: Date(timeIntervalSince1970: 100),
            to: Date(timeIntervalSince1970: 500)
        )
        XCTAssertEqual(programmes.map(\.title), ["Preferred", "Recovered"])
        XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 1)
        XCTAssertFalse(IPTVFixture.state.requests.contains { $0.url?.query?.contains("get_simple_data_table") == true })
    }

    func testExplicitGuideRecoveryDoesNotBypassOtherErrorsOrRetryTheSameDefaultURL() async throws {
        for status in [401, 403, 405, 429, 500, 501, 503, -1001, -999] {
            IPTVFixture.state.reset()
            let guide = try XCTUnwrap(URL(string: "https://cdn.test/guide.xml"))
            IPTVFixture.state.handler = { request in
                if request.url == guide {
                    if status < 0 { throw NSError(domain: NSURLErrorDomain, code: status) }
                    return (status, [:], Data())
                }
                return try Self.xtream(request)
            }
            let provider = try await makeXtreamGuideProvider(guideURL: guide) { _, _, _, _, _ in
                XCTFail("Failed guide must not reach parsing")
                return []
            }
            do {
                _ = try await provider.liveTVGuide(
                    channelIDs: ["live:10"], from: Date(timeIntervalSince1970: 100),
                    to: Date(timeIntervalSince1970: 500)
                )
                XCTFail("HTTP \(status) must remain an error")
            } catch {
                if status < 0 { XCTAssertEqual((error as NSError).code, status) }
                else if status == 401 || status == 403 { XCTAssertEqual(error as? ServerLiveTVError, .permissionDenied) }
                else if status == 405 || status == 501 { XCTAssertEqual(error as? IPTVError, .unsupported) }
                else if status == 429 {
                    guard case AppError.rateLimited = error else { return XCTFail("Expected rate limiting") }
                } else { XCTAssertEqual(error as? IPTVError, .httpStatus(status)) }
            }
            XCTAssertFalse(IPTVFixture.state.requests.contains { $0.url?.path == "/prefix/xmltv.php" })
            XCTAssertFalse(IPTVFixture.state.requests.contains { $0.url?.query?.contains("get_simple_data_table") == true })
            await provider.teardown()
        }

        IPTVFixture.state.reset()
        let guide = try XCTUnwrap(
            URL(string: "https://provider.test/prefix/xmltv.php?username=fixture-user&password=fixture-password")
        )
        IPTVFixture.state.handler = { request in
            if request.url == guide { return (404, [:], Data()) }
            return try Self.xtream(request)
        }
        let provider = try await makeXtreamGuideProvider(guideURL: guide) { _, _, _, _, _ in [] }
        do {
            _ = try await provider.liveTVGuide(
                channelIDs: ["live:10"], from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500)
            )
            XCTFail("The missing default must not become empty success")
        } catch { XCTAssertEqual(error as? AppError, .notFound) }
        XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url == guide }.count, 1)
        XCTAssertFalse(IPTVFixture.state.requests.contains { $0.url?.query?.contains("get_simple_data_table") == true })
    }

    func testConfiguredStandardGuidePreservesSuccessfulPartialAndEmptyCoverageAfterAnother404() async throws {
        for hasListing in [true, false] {
            IPTVFixture.state.reset()
            let missing = try XCTUnwrap(URL(string: "https://cdn.test/missing.xml"))
            var components = try XCTUnwrap(URLComponents(string: "https://provider.test/prefix/xmltv.php"))
            components.queryItems = [
                .init(name: "username", value: "fixture-user"), .init(name: "password", value: "fixture-password")
            ]
            let standard = try XCTUnwrap(components.url)
            IPTVFixture.state.handler = { request in
                if request.url == missing { return (404, [:], Data()) }
                if request.url == standard { return (200, [:], Data("<tv/>".utf8)) }
                if request.url?.query?.contains("action=get_live_streams") == true {
                    return (200, [:], Data(#"[{"stream_id":10,"name":"News"},{"stream_id":11,"name":"Sports"}]"#.utf8))
                }
                return try Self.xtream(request)
            }
            let provider = try await makeXtreamGuideProvider(
                guideURL: missing, additionalGuideURLs: [standard]
            ) { _, url, _, from, to in
                XCTAssertEqual(url, standard)
                return hasListing
                    ? [.init(id: "recovered", channelID: "live:10", title: "Recovered", startDate: from, endDate: to)]
                    : []
            }
            let programmes = try await provider.liveTVGuide(
                channelIDs: ["live:10", "live:11"],
                from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500)
            )
            XCTAssertEqual(programmes.map(\.title), hasListing ? ["Recovered"] : [])
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url == standard }.count, 1)
            XCTAssertFalse(IPTVFixture.state.requests.contains { $0.url?.query?.contains("get_simple_data_table") == true })
            await provider.teardown()
        }
    }

    func testMissingGuideReuseIsScopedToRefreshAndClientAndNeverMasksCancellation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try XCTUnwrap(URL(string: "https://provider.test/guide.xml"))
        let credential = try IPTVCredential(mode: .playlist, address: url)
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        let other = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        IPTVFixture.state.handler = { _ in (404, [:], Data()) }
        let first = ServerLiveTVGuideRefreshScope()
        let second = ServerLiveTVGuideRefreshScope()
        for scope in [first, first, second, first] {
            await ServerLiveTVGuideRefreshScope.$current.withValue(scope) {
                do {
                    _ = try await client.guideData(from: url)
                    XCTFail("Missing guide must remain a failure")
                } catch { XCTAssertEqual(error as? AppError, .notFound) }
            }
        }
        XCTAssertEqual(IPTVFixture.state.requests.count, 2)
        await ServerLiveTVGuideRefreshScope.$current.withValue(first) {
            do {
                _ = try await other.guideData(from: url)
                XCTFail("A different client must perform its own request")
            } catch { XCTAssertEqual(error as? AppError, .notFound) }
        }
        XCTAssertEqual(IPTVFixture.state.requests.count, 3)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ServerLiveTVGuideRefreshScope.$current.withValue(first) {
                try await client.guideData(from: url)
            }
        }
        do {
            _ = try await cancelled.value
            XCTFail("Cancellation must take precedence over a remembered 404")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(IPTVFixture.state.requests.count, 3)
        IPTVFixture.state.handler = { _ in (200, [:], Data("<tv/>".utf8)) }
        let recovered = try await ServerLiveTVGuideRefreshScope.$current.withValue(.init()) {
            try await client.guideData(from: url)
        }
        XCTAssertEqual(recovered, Data("<tv/>".utf8))
        XCTAssertEqual(IPTVFixture.state.requests.count, 4)
        await client.cancel()
        await other.cancel()
    }

    func testFailedStandardGuideRecoveryPreservesItsErrorWithoutFurtherFallback() async throws {
        for status in [200, 401, 429, 503] {
            IPTVFixture.state.reset()
            let missing = try XCTUnwrap(URL(string: "https://cdn.test/missing.xml"))
            IPTVFixture.state.handler = { request in
                if request.url == missing { return (404, [:], Data()) }
                if request.url?.path == "/prefix/xmltv.php" { return (status, [:], Data("<html/>".utf8)) }
                return try Self.xtream(request)
            }
            let provider = try await makeXtreamGuideProvider(guideURL: missing) { _, _, _, _, _ in
                throw LiveTVSourceImportError.invalidGuide
            }
            do {
                _ = try await provider.liveTVGuide(
                    channelIDs: ["live:10"], from: Date(timeIntervalSince1970: 100),
                    to: Date(timeIntervalSince1970: 500)
                )
                XCTFail("A failed recovery must not become empty success")
            } catch {
                switch status {
                case 200: XCTAssertEqual(error as? LiveTVSourceImportError, .invalidGuide)
                case 401: XCTAssertEqual(error as? ServerLiveTVError, .permissionDenied)
                case 429:
                    guard case AppError.rateLimited = error else { return XCTFail("Expected rate limiting") }
                default: XCTAssertEqual(error as? IPTVError, .httpStatus(status))
                }
            }
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url == missing }.count, 1)
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count,
                           [429, 503].contains(status) ? 3 : 1,
                           "Transient failures retry the same recovery endpoint; malformed XML and auth do not.")
            XCTAssertFalse(IPTVFixture.state.requests.contains { $0.url?.query?.contains("get_simple_data_table") == true })
            await provider.teardown()
        }
    }

    private func savedXtreamClient(age: TimeInterval) async throws -> IPTVClient {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test/prefix")),
            username: "fixture-user", password: "fixture-password"
        )
        IPTVFixture.state.handler = Self.xtream
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        try await client.ensureCatalog("live")
        try await client.ensureCatalog("movies")
        do {
            let catalog = try IPTVCatalog(
                url: root.appendingPathComponent(credential.identity.uuidString + ".sqlite"), key: credential.catalogKey
            )
            try catalog.setState(IPTVClient.liveCatalogScope, String(Date().addingTimeInterval(-age).timeIntervalSince1970))
        }
        addTeardownBlock { await client.cancel() }
        return client
    }

    func testLiveLineupReadRefreshesAtTwentyFourHoursWithoutWaiting() async throws {
        for age: TimeInterval in [86_390, 86_400] {
            let client = try await savedXtreamClient(age: age)
            let started = expectation(description: "Ceiling refresh")
            started.isInverted = age < 86_400
            let gate = DispatchSemaphore(value: 0)
            defer { gate.signal() }
            IPTVFixture.state.handler = { request in
                if request.url?.query?.contains("action=get_live_streams") == true {
                    started.fulfill()
                    guard gate.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
                }
                return try Self.xtream(request)
            }
            let rows = try await client.liveChannels()
            XCTAssertEqual(rows.map(\.id), ["live:10"], "Saved rows return while the refresh is gated")
            _ = try await client.liveChannels()
            await fulfillment(of: [started], timeout: age < 86_400 ? 0.1 : 3)
            gate.signal()
            if age >= 86_400 { _ = try await client.refreshSavedLiveLineup(olderThan: 1_800) }
            await client.cancel()
        }
    }

    func testSavedLiveRefreshWaitsForOtherLibrarySuccessOrFailureThenRefreshesLive() async throws {
        for fails in [false, true] {
            let client = try await savedXtreamClient(age: 3_600)
            let started = expectation(description: "Movies refresh")
            let gate = DispatchSemaphore(value: 0)
            defer { gate.signal() }
            IPTVFixture.state.handler = { request in
                if request.url?.query?.contains("action=get_vod_streams") == true {
                    started.fulfill()
                    guard gate.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
                    if fails { return (401, [:], Data()) }
                }
                return try Self.xtream(request)
            }
            let before = IPTVFixture.state.requests.filter { $0.url?.query?.contains("action=get_live_streams") == true }.count
            let movies = Task { try await client.ensureCatalog("movies", force: true) }
            await fulfillment(of: [started], timeout: 3)
            let live = Task { try await client.refreshSavedLiveLineup(olderThan: 1_800) }
            let deadline = ContinuousClock.now + .seconds(3)
            while await client.pendingCatalogRequestCount != 2, ContinuousClock.now < deadline { await Task.yield() }
            let pending = await client.pendingCatalogRequestCount
            XCTAssertEqual(pending, 2)
            gate.signal()
            let movieResult = await movies.result
            if fails {
                guard case .failure = movieResult else { return XCTFail("Movies should fail") }
            } else { try movieResult.get() }
            let due = try await live.value
            XCTAssertNotNil(due)
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.query?.contains("action=get_live_streams") == true }.count, before + 1)
            await client.cancel()
        }
    }

    func testSavedLiveRefreshRetryWindowDoesNotThrowOrRequestAgain() async throws {
        let client = try await savedXtreamClient(age: 3_600)
        IPTVFixture.state.handler = { _ in (401, [:], Data()) }
        do {
            _ = try await client.refreshSavedLiveLineup(olderThan: 1_800)
            XCTFail("First failure must surface")
        } catch { XCTAssertEqual(error as? IPTVError, .authentication) }
        let count = IPTVFixture.state.requests.count
        let retry = try await client.refreshSavedLiveLineup(olderThan: 1_800)
        XCTAssertGreaterThan(try XCTUnwrap(retry), Date())
        XCTAssertEqual(IPTVFixture.state.requests.count, count)
    }

    func testCancelledSavedLiveWaiterLeavesBackgroundRefreshRunning() async throws {
        let client = try await savedXtreamClient(age: 3_600)
        let started = expectation(description: "Live refresh")
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        IPTVFixture.state.handler = { request in
            if request.url?.query?.contains("action=get_live_streams") == true {
                started.fulfill()
                guard gate.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
            }
            return try Self.xtream(request)
        }
        let waiter = Task { try await client.refreshSavedLiveLineup(olderThan: 1_800) }
        await fulfillment(of: [started], timeout: 3)
        waiter.cancel()
        do { _ = try await waiter.value; XCTFail("Cancellation must throw") }
        catch { XCTAssertTrue(error is CancellationError) }
        let joiner = Task { try await client.refreshSavedLiveLineup(olderThan: 1_800) }
        gate.signal()
        let due = try await joiner.value
        XCTAssertGreaterThan(try XCTUnwrap(due), Date())
    }

    func testLegacySavedXtreamLiveCatalogRefreshesOnceToPopulateChannelNumbers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test/prefix")),
            username: "fixture-user", password: "fixture-password"
        )
        let catalogURL = root.appendingPathComponent(credential.identity.uuidString + ".sqlite")
        do {
            let legacy = try IPTVCatalog(url: catalogURL, key: credential.catalogKey)
            try legacy.beginImport()
            defer { legacy.discardImport() }
            try legacy.insert(IPTVRecord(
                item: MediaItem(id: "live:10", title: "Alpha", kind: .video, libraryID: "live"),
                streamID: "10", isLive: true
            ), into: .incoming)
            try legacy.insert(IPTVRecord(
                item: MediaItem(id: "live:11", title: "Bravo", kind: .video, libraryID: "live"),
                streamID: "11", isLive: true
            ), into: .incoming)
            try legacy.commitImport(library: "live", scope: "live")
            let stamp = try XCTUnwrap(legacy.state("live"))
            try legacy.saveLineup([
                IPTVLineupEntry(IPTVRecord(
                    item: MediaItem(id: "live:10", title: "Alpha", kind: .video, libraryID: "live"),
                    streamID: "10", isLive: true
                )),
                IPTVLineupEntry(IPTVRecord(
                    item: MediaItem(id: "live:11", title: "Bravo", kind: .video, libraryID: "live"),
                    streamID: "11", isLive: true
                ))
            ], token: [stamp, "", "", "", "2"].joined(separator: "|"))
            // A pre-upgrade saved lineup must open without decoding the full catalog.
            try legacy.execute("UPDATE entries SET payload = x'00' WHERE live = 1")
        }
        let started = expectation(description: "Legacy Xtream live refresh started")
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        IPTVFixture.state.handler = { request in
            if request.url?.query?.contains("action=get_live_streams") == true {
                started.fulfill()
                guard gate.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
                return (200, [:], Data(#"[{"stream_id":10,"num":200,"name":"Alpha"},{"stream_id":11,"num":"5","name":"Bravo"}]"#.utf8))
            }
            return try Self.xtream(request)
        }
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        addTeardownBlock { await client.cancel() }
        let cached = try await client.cachedLiveTVCatalog()
        XCTAssertEqual(cached?.channels.map(\.name), ["Alpha", "Bravo"])
        XCTAssertEqual(cached?.channels.map(\.number), ["1", "2"])
        await fulfillment(of: [started], timeout: 3)
        gate.signal()
        let deadline = ContinuousClock.now + .seconds(5)
        var upgraded: [ServerLiveTVChannel] = []
        while ContinuousClock.now < deadline {
            upgraded = try await client.liveChannels()
            if upgraded.map(\.number) == ["200", "5"] { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(upgraded.map(\.name), ["Alpha", "Bravo"])
        XCTAssertEqual(upgraded.map(\.number), ["200", "5"])
        let streamRequests = IPTVFixture.state.requests.filter {
            $0.url?.query?.contains("action=get_live_streams") == true
        }.count
        XCTAssertEqual(streamRequests, 1)
        await client.cancel()

        IPTVFixture.state.reset()
        IPTVFixture.state.handler = { _ in
            XCTFail("Upgraded saved Xtream catalog must restore without refreshing again.")
            throw URLError(.notConnectedToInternet)
        }
        let reopened = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        addTeardownBlock { await reopened.cancel() }
        let restored = try await reopened.cachedLiveTVCatalog()
        XCTAssertEqual(restored?.channels.map(\.number), ["200", "5"])
        let live = try await reopened.liveChannels()
        XCTAssertEqual(live.map(\.number), ["200", "5"])
        XCTAssertTrue(IPTVFixture.state.requests.isEmpty)
    }

    func testRefreshSavedLiveLineupUpgradesRecentLegacyXtreamCatalog() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test/prefix")),
            username: "fixture-user", password: "fixture-password"
        )
        do {
            let legacy = try IPTVCatalog(
                url: root.appendingPathComponent(credential.identity.uuidString + ".sqlite"), key: credential.catalogKey
            )
            try legacy.beginImport()
            defer { legacy.discardImport() }
            try legacy.insert(IPTVRecord(
                item: MediaItem(id: "live:10", title: "News", kind: .video, libraryID: "live"),
                streamID: "10", isLive: true
            ), into: .incoming)
            try legacy.commitImport(library: "live", scope: "live")
        }
        IPTVFixture.state.handler = { request in
            if request.url?.query?.contains("action=get_live_streams") == true {
                return (200, [:], Data(#"[{"stream_id":10,"num":105,"name":"News"}]"#.utf8))
            }
            return try Self.xtream(request)
        }
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        addTeardownBlock { await client.cancel() }
        let next = try await client.refreshSavedLiveLineup(olderThan: 86_400)
        XCTAssertNotNil(next)
        let channels = try await client.liveChannels()
        XCTAssertEqual(channels.map(\.number), ["105"])
        XCTAssertEqual(
            IPTVFixture.state.requests.filter { $0.url?.query?.contains("action=get_live_streams") == true }.count,
            1
        )
    }

    func testFailedLegacyXtreamLiveUpgradePreservesSavedChannelsAndBackoff() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test/prefix")),
            username: "fixture-user", password: "fixture-password"
        )
        do {
            let legacy = try IPTVCatalog(
                url: root.appendingPathComponent(credential.identity.uuidString + ".sqlite"), key: credential.catalogKey
            )
            try legacy.beginImport()
            defer { legacy.discardImport() }
            try legacy.insert(IPTVRecord(
                item: MediaItem(id: "live:10", title: "Saved News", kind: .video, libraryID: "live"),
                streamID: "10", isLive: true
            ), into: .incoming)
            try legacy.commitImport(library: "live", scope: "live")
        }
        let started = expectation(description: "Legacy Xtream upgrade refresh started")
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        IPTVFixture.state.handler = { request in
            if request.url?.query?.contains("action=get_live_streams") == true {
                started.fulfill()
                guard gate.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
                return (503, [:], Data())
            }
            return try Self.xtream(request)
        }
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        addTeardownBlock { await client.cancel() }
        let initial = try await client.liveChannels()
        XCTAssertEqual(initial.map(\.name), ["Saved News"])
        await fulfillment(of: [started], timeout: 3)
        let waiter = Task { try await client.ensureCatalog("live", force: true) }
        let deadline = ContinuousClock.now + .seconds(3)
        while await client.pendingCatalogRequestCount != 1, ContinuousClock.now < deadline {
            await Task.yield()
        }
        gate.signal()
        do {
            try await waiter.value
            XCTFail("Failed upgrade refresh must surface to an explicit waiter.")
        } catch {
            XCTAssertEqual(error as? IPTVError, .httpStatus(503))
        }
        for _ in 0..<3 {
            let channels = try await client.liveChannels()
            XCTAssertEqual(channels.map(\.name), ["Saved News"])
        }
        XCTAssertEqual(
            IPTVFixture.state.requests.filter { $0.url?.query?.contains("action=get_live_streams") == true }.count,
            1
        )
    }

    func testOutOfWindowNativeRowsDoNotSilenceAnotherWindow() async throws {
        IPTVFixture.state.handler = Self.xtream
        let provider = try await makeXtreamGuideProvider { _, _, _, _, _ in [] }
        let before = listingRequests().count
        let outside = try await provider.liveTVGuide(
            channelIDs: ["live:10"], from: Date(timeIntervalSince1970: 500), to: Date(timeIntervalSince1970: 600)
        )
        XCTAssertTrue(outside.isEmpty)
        let inside = try await provider.liveTVGuide(
            channelIDs: ["live:10"], from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500)
        )
        XCTAssertEqual(inside.map(\.title), ["News"])
        XCTAssertEqual(listingRequests().count, before + 2)
    }

    private func backoffClients(mode: IPTVCredential.Mode = .playlist) throws -> (URL, () throws -> IPTVClient) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let url = try XCTUnwrap(URL(string: "https://provider.test/guide.xml"))
        let address = try XCTUnwrap(URL(string: mode == .xtream
            ? "https://provider.test/prefix" : "https://provider.test/guide.xml"))
        let credential = try IPTVCredential(
            mode: mode, address: address, username: "fixture-user", password: "fixture-password"
        )
        return (url, { [self] in
            let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
            addTeardownBlock { await client.cancel() }
            return client
        })
    }

    func testGuideBackoffSurvivesRelaunchWithoutRequestAndPreservesErrorKind() async throws {
        for status in [429, 502, 503, 504] {
            let (url, makeClient) = try backoffClients()
            IPTVFixture.state.handler = { _ in (status, [:], Data()) }
            let first = try makeClient()
            _ = try? await first.guideData(from: url)
            let count = IPTVFixture.state.requests.count
            let reopened = try makeClient()
            do {
                _ = try await reopened.guideData(from: url)
                XCTFail("Saved overload must throw")
            } catch {
                if status == 429 {
                    guard case AppError.rateLimited = error else { return XCTFail("Expected rate limit") }
                } else {
                    XCTAssertEqual(error as? IPTVError, .httpStatus(status))
                }
            }
            XCTAssertEqual(IPTVFixture.state.requests.count, count)
        }
    }

    func testExpiredSavedGuideBackoffDoublesAfterRelaunch() async throws {
        let (url, makeClient) = try backoffClients()
        IPTVFixture.state.handler = { _ in (502, [:], Data()) }
        let first = try makeClient()
        _ = try? await first.guideData(from: url)
        let catalog = await first.catalog
        let raw = try XCTUnwrap(catalog.state(IPTVClient.guideBackoffStateKey))
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        saved["deadline"] = Date().addingTimeInterval(-1).timeIntervalSince1970
        try catalog.setState(IPTVClient.guideBackoffStateKey,
                             String(decoding: JSONSerialization.data(withJSONObject: saved), as: UTF8.self))
        let reopened = try makeClient()
        _ = try? await reopened.guideData(from: url)
        let nextRaw = try XCTUnwrap(catalog.state(IPTVClient.guideBackoffStateKey))
        let next = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(nextRaw.utf8)) as? [String: Any])
        XCTAssertEqual(next["failures"] as? Int, 2)
        XCTAssertEqual(next["grantedDelay"] as? Double, 600)
    }

    func testSuccessfulGuideClearsSavedBackoffForLaterClient() async throws {
        let (url, makeClient) = try backoffClients()
        IPTVFixture.state.handler = { _ in (503, [:], Data()) }
        let first = try makeClient()
        _ = try? await first.guideData(from: url)
        let refreshed = try makeClient()
        await refreshed.invalidateGuideCache()
        IPTVFixture.state.handler = { _ in (200, [:], Data("<tv/>".utf8)) }
        _ = try await refreshed.guideData(from: url)
        let catalog = await refreshed.catalog
        XCTAssertNil(try catalog.state(IPTVClient.guideBackoffStateKey))
        let count = IPTVFixture.state.requests.count
        let later = try makeClient()
        _ = try await later.guideData(from: url)
        XCTAssertEqual(IPTVFixture.state.requests.count, count + 1)
    }

    func testCorruptAndClockShiftedSavedGuideBackoffAreRemoved() async throws {
        for raw in [
            "not-json",
            "{\"deadline\":\(Date().addingTimeInterval(7_200).timeIntervalSince1970),\"failures\":1,\"status\":503,\"grantedDelay\":300}",
            "{\"deadline\":0,\"failures\":1,\"status\":503,\"grantedDelay\":86401}"
        ] {
            let (url, makeClient) = try backoffClients()
            let first = try makeClient()
            let catalog = await first.catalog
            try catalog.setState(IPTVClient.guideBackoffStateKey, raw)
            IPTVFixture.state.handler = { _ in (401, [:], Data()) }
            let reopened = try makeClient()
            let count = IPTVFixture.state.requests.count
            do {
                _ = try await reopened.guideData(from: url)
                XCTFail("Authentication failure must throw")
            } catch { XCTAssertEqual(error as? IPTVError, .authentication) }
            XCTAssertEqual(IPTVFixture.state.requests.count, count + 1)
            XCTAssertNil(try catalog.state(IPTVClient.guideBackoffStateKey))
        }
    }

    private struct SavedBackoff: Decodable {
        let deadline: TimeInterval
        let failures: Int
        let status: Int
        let grantedDelay: TimeInterval
    }

    func testLongRetryAfterSurvivesRelaunch() async throws {
        for mode in [IPTVCredential.Mode.playlist, .xtream] {
            for status in [429, 503] {
                for usesHTTPDate in [false, true] {
                    IPTVFixture.state.reset()
                    let (url, makeClient) = try backoffClients(mode: mode)
                    let first = try makeClient()
                    if mode == .xtream {
                        IPTVFixture.state.handler = Self.xtream
                        try await first.ensureCatalog("live")
                    }
                    func requestGuide(_ client: IPTVClient) async throws {
                        if mode == .xtream {
                            _ = try await client.guide(
                                channelID: "live:10", from: Date(timeIntervalSince1970: 100),
                                to: Date(timeIntervalSince1970: 500)
                            )
                        } else {
                            _ = try await client.guideData(from: url)
                        }
                    }
                    let target = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) + 7_200)
                    let header = usesHTTPDate ? HTTPDate.string(from: target) : "7200"
                    IPTVFixture.state.handler = { _ in (status, ["Retry-After": header], Data()) }
                    let count = IPTVFixture.state.requests.count
                    let before = Date().timeIntervalSince1970
                    do {
                        try await requestGuide(first)
                        XCTFail("The initial refusal must remain an error")
                    } catch {
                        if status == 503 { XCTAssertEqual(error as? IPTVError, .httpStatus(503)) }
                        else {
                            guard case AppError.rateLimited(let delay) = error else { return XCTFail("Expected rate limit") }
                            XCTAssertNotNil(delay)
                        }
                    }
                    let after = Date().timeIntervalSince1970
                    XCTAssertEqual(IPTVFixture.state.requests.count, count + 1, "A long server delay forbids transport retries")
                    let catalog = await first.catalog
                    let raw = try XCTUnwrap(catalog.state(IPTVClient.guideBackoffStateKey))
                    let saved = try JSONDecoder().decode(SavedBackoff.self, from: Data(raw.utf8))
                    XCTAssertEqual(saved.status, status)
                    XCTAssertEqual(saved.failures, 1)
                    let minimumDelay = usesHTTPDate ? target.timeIntervalSince1970 - after : 7_200
                    let maximumDelay = usesHTTPDate ? target.timeIntervalSince1970 - before : 7_200
                    XCTAssertGreaterThanOrEqual(saved.grantedDelay, minimumDelay)
                    XCTAssertLessThanOrEqual(saved.grantedDelay, maximumDelay)
                    XCTAssertGreaterThanOrEqual(saved.deadline, before + minimumDelay)
                    XCTAssertLessThanOrEqual(saved.deadline, after + maximumDelay)

                    do {
                        try await requestGuide(first)
                        XCTFail("In-memory backoff must prevent an early retry")
                    } catch {
                        if status == 503 { XCTAssertEqual(error as? IPTVError, .httpStatus(503)) }
                        else {
                            guard case AppError.rateLimited = error else { return XCTFail("Expected rate limit") }
                        }
                    }
                    await first.cancel()
                    let reopened = try makeClient()
                    do {
                        try await requestGuide(reopened)
                        XCTFail("Long saved backoff must prevent an early retry after relaunch")
                    } catch {
                        if status == 503 { XCTAssertEqual(error as? IPTVError, .httpStatus(503)) }
                        else { XCTAssertEqual(error as? AppError, .rateLimited(retryAfter: nil)) }
                    }
                    XCTAssertEqual(IPTVFixture.state.requests.count, count + 1)
                    XCTAssertEqual(try catalog.state(IPTVClient.guideBackoffStateKey), raw, "Blocked reads must not shorten or renew the deadline")
                    await reopened.cancel()
                }
            }
        }
    }

    func testLongSaved503BackoffBlocksBeyondFiveMinutesThenExpires() async throws {
        let (url, makeClient) = try backoffClients()
        let first = try makeClient()
        let catalog = await first.catalog
        let raw = String(decoding: try JSONSerialization.data(withJSONObject: [
            "deadline": Date().addingTimeInterval(3_600).timeIntervalSince1970,
            "failures": 1, "status": 503, "grantedDelay": 7_200
        ]), as: UTF8.self)
        try catalog.setState(IPTVClient.guideBackoffStateKey, raw)
        await first.cancel()
        IPTVFixture.state.handler = { _ in
            XCTFail("A persisted long delay still applies after five minutes")
            return (200, [:], Data("<tv/>".utf8))
        }
        let reopened = try makeClient()
        do {
            _ = try await reopened.guideData(from: url)
            XCTFail("The saved 503 must block until its deadline")
        } catch { XCTAssertEqual(error as? IPTVError, .httpStatus(503)) }
        XCTAssertTrue(IPTVFixture.state.requests.isEmpty)
        XCTAssertEqual(try catalog.state(IPTVClient.guideBackoffStateKey), raw)
        await reopened.cancel()

        var expired = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        expired["deadline"] = Date().addingTimeInterval(-1).timeIntervalSince1970
        try catalog.setState(IPTVClient.guideBackoffStateKey,
                             String(decoding: JSONSerialization.data(withJSONObject: expired), as: UTF8.self))
        IPTVFixture.state.handler = { _ in (200, [:], Data("<tv/>".utf8)) }
        let eligible = try makeClient()
        let data = try await eligible.guideData(from: url)
        XCTAssertEqual(data, Data("<tv/>".utf8))
        XCTAssertEqual(IPTVFixture.state.requests.count, 1)
        XCTAssertNil(try catalog.state(IPTVClient.guideBackoffStateKey))
    }

    func test503MissingMalformedAndShortRetryAfterKeepRetryBudgetAndFallbackBackoff() async throws {
        let cases: [(String?, Int)] = [(nil, 3), ("invalid", 3), ("0", 3), ("30", 1)]
        for (header, expectedRequests) in cases {
            IPTVFixture.state.reset()
            let (url, makeClient) = try backoffClients()
            let headers = header.map { ["Retry-After": $0] } ?? [:]
            IPTVFixture.state.handler = { _ in (503, headers, Data()) }
            let client = try makeClient()
            do {
                _ = try await client.guideData(from: url)
                XCTFail("Exhausted retries must retain the HTTP refusal")
            } catch { XCTAssertEqual(error as? IPTVError, .httpStatus(503)) }
            XCTAssertEqual(IPTVFixture.state.requests.count, expectedRequests)
            let catalog = await client.catalog
            let raw = try XCTUnwrap(catalog.state(IPTVClient.guideBackoffStateKey))
            let saved = try JSONDecoder().decode(SavedBackoff.self, from: Data(raw.utf8))
            XCTAssertEqual(saved.grantedDelay, 300, "Unknown or shorter server delays retain the five-minute floor")
            XCTAssertEqual(saved.status, 503)
            XCTAssertEqual(saved.failures, 1, "Transport retries are one logical guide failure")
            await client.cancel()
        }
    }

    func testTerminalAuthenticationAfter503RetryDoesNotPersistOverloadMetadata() async throws {
        let (url, makeClient) = try backoffClients()
        IPTVFixture.state.handler = { _ in
            IPTVFixture.state.requests.count == 1
                ? (503, ["Retry-After": "0"], Data()) : (401, [:], Data())
        }
        let client = try makeClient()
        do {
            _ = try await client.guideData(from: url)
            XCTFail("The terminal authentication refusal must remain visible")
        } catch { XCTAssertEqual(error as? IPTVError, .authentication) }
        XCTAssertEqual(IPTVFixture.state.requests.count, 2)
        let catalog = await client.catalog
        XCTAssertNil(try catalog.state(IPTVClient.guideBackoffStateKey), "The earlier retryable 503 is not the terminal outcome")
    }

    func testGuideBackoffDoublingContinuesAfterUserRefreshAndSuccessResetsIt() async throws {
        let client = try await savedXtreamClient(age: 0)
        let since = Date()
        IPTVFixture.state.handler = { _ in (502, [:], Data()) }
        for _ in 0..<2 {
            await client.invalidateGuideCache()
            do {
                _ = try await client.guide(channelID: "live:10", from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500))
                XCTFail("Overload must throw")
            } catch { XCTAssertEqual(error as? IPTVError, .httpStatus(502)) }
        }
        let doubled = PlozzLog.recentEntries(limit: 500).filter { $0.date >= since }.map(\.message)
        XCTAssertTrue(doubled.contains { $0.contains("event=backoff failures=2 seconds=600") })
        await client.invalidateGuideCache()
        IPTVFixture.state.handler = Self.xtream
        _ = try await client.guide(channelID: "live:10", from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500))
        let resetAt = Date()
        IPTVFixture.state.handler = { _ in (502, [:], Data()) }
        _ = try? await client.guide(channelID: "live:10", from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500))
        let reset = PlozzLog.recentEntries(limit: 500).filter { $0.date >= resetAt }.map(\.message)
        XCTAssertTrue(reset.contains { $0.contains("event=backoff failures=1 seconds=300") })
    }

    func testMissingBatchIsRememberedUntilGuideInvalidation() async throws {
        for status in [404, 405, 501] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { request in
                if request.url?.path == "/prefix/xmltv.php" { return (status, [:], Data()) }
                return try Self.xtream(request)
            }
            let provider = try await makeXtreamGuideProvider { _, _, _, _, _ in [] }
            for _ in 0..<2 {
                let rows = try await provider.liveTVGuide(channelIDs: ["live:10"], from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500))
                XCTAssertEqual(rows.map(\.title), ["News"])
            }
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 1)
            await provider.invalidateLiveTVGuideCache()
            _ = try await provider.liveTVGuide(channelIDs: ["live:10"], from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500))
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 2)
            await provider.teardown()
        }
    }

    func testLineupWithoutGuideIDsUsesRequestedNativeStreamsWhenBatchUnavailable() async throws {
        for status in [404, 405, 501] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { request in
                if request.url?.path == "/prefix/xmltv.php" { return (status, [:], Data()) }
                if request.url?.query?.contains("action=get_live_streams") == true {
                    return (200, [:], Data(#"[{"stream_id":10,"name":"Missing"},{"stream_id":12,"name":"Blank","epg_channel_id":""},{"stream_id":13,"name":"Whitespace","epg_channel_id":"  "},{"stream_id":14,"name":"Unrequested"}]"#.utf8))
                }
                return try Self.xtream(request)
            }
            let index = SavedGuideIndex(saved: nil)
            let provider = try await makeXtreamGuideProvider(guideIndex: index) { _, _, _, _, _ in
                XCTFail("An unavailable batch must not reach the XMLTV parser")
                return []
            }
            for _ in 0..<2 {
                let rows = try await provider.liveTVGuide(
                    channelIDs: ["live:13", "live:10", "live:12", "live:10"],
                    from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500)
                )
                XCTAssertEqual(rows.map(\.channelID), ["live:13", "live:10", "live:12"])
                XCTAssertEqual(rows.map(\.title), ["News", "News", "News"])
                XCTAssertEqual(rows.map(\.startDate), Array(repeating: Date(timeIntervalSince1970: 100), count: 3))
                XCTAssertEqual(rows.map(\.endDate), Array(repeating: Date(timeIntervalSince1970: 400), count: 3))
            }
            XCTAssertEqual(listingRequests(), ["13", "10", "12", "13", "10", "12"], "Deduplicate requested streams without catalog-wide fan-out")
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 1)
            let cached = await index.cachedRequests
            let downloads = await index.downloadsFor
            XCTAssertEqual(cached, [[], []], "Saved XMLTV lookup excludes blank and missing guide IDs")
            XCTAssertEqual(downloads, [[]], "Even an empty XMLTV projection must discover the unavailable batch")
            await provider.teardown()
        }
    }

    func testMixedLineupNativeFallbackKeepsRequestedStreamsSeparateFromXMLTVScope() async throws {
        for unguidedOnly in [false, true] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { request in
                if request.url?.path == "/prefix/xmltv.php" { return (404, [:], Data()) }
                if request.url?.query?.contains("action=get_live_streams") == true {
                    return (200, [:], Data(Self.mixedLineup.utf8))
                }
                return try Self.xtream(request)
            }
            let index = SavedGuideIndex(saved: nil)
            let provider = try await makeXtreamGuideProvider(guideIndex: index) { _, _, _, _, _ in
                XCTFail("An unavailable batch must not reach the parser")
                return []
            }
            let requested = unguidedOnly ? ["live:12", "live:12"] : ["live:12", "live:10", "live:12"]
            let rows = try await provider.liveTVGuide(
                channelIDs: requested, from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500)
            )
            XCTAssertEqual(rows.map(\.channelID), unguidedOnly ? ["live:12"] : ["live:12", "live:10"])
            XCTAssertEqual(rows.map(\.title), unguidedOnly ? ["News"] : ["News", "News"])
            XCTAssertEqual(listingRequests(), unguidedOnly ? ["12"] : ["12", "10"], "Unrequested guided stream 11 must never be fetched")
            let cached = await index.cachedRequests
            let downloads = await index.downloadsFor
            XCTAssertEqual(cached, unguidedOnly ? [[]] : [["live:10"]])
            XCTAssertEqual(downloads, unguidedOnly ? [[]] : [["live:10"]])
            XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.path == "/prefix/xmltv.php" }.count, 1)
            await provider.teardown()
        }
    }

    func testUnguidedRequestStillLoadsBatchAndSurfacesItsFailure() async throws {
        IPTVFixture.state.handler = { request in
            if request.url?.path == "/prefix/xmltv.php" { return (401, [:], Data()) }
            if request.url?.query?.contains("action=get_live_streams") == true { return (200, [:], Data(Self.mixedLineup.utf8)) }
            return try Self.xtream(request)
        }
        let provider = try await makeXtreamGuideProvider { _, _, _, _, _ in [] }
        do {
            _ = try await provider.liveTVGuide(channelIDs: ["live:12"], from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500))
            XCTFail("Batch errors must surface even for an unguided viewport")
        } catch { XCTAssertEqual(error as? ServerLiveTVError, .permissionDenied) }
        XCTAssertTrue(listingRequests().isEmpty)
    }

    func testSavedGuideUnguidedRequestUsesNativeListingsWithoutXMLTVDownload() async throws {
        IPTVFixture.state.handler = { request in
            if request.url?.query?.contains("action=get_live_streams") == true { return (200, [:], Data(Self.mixedLineup.utf8)) }
            return try Self.xtream(request)
        }
        let index = SavedGuideIndex(saved: [])
        let provider = try await makeXtreamGuideProvider(guideIndex: index) { _, _, _, _, _ in [] }
        let before = IPTVFixture.state.requests.count
        let rows = try await provider.liveTVGuide(channelIDs: ["live:12"], from: Date(timeIntervalSince1970: 100), to: Date(timeIntervalSince1970: 500))
        XCTAssertEqual(rows.map(\.title), ["News"])
        let requests = await index.cachedRequests
        XCTAssertEqual(requests, [[]])
        XCTAssertEqual(IPTVFixture.state.requests.count, before + 1)
        XCTAssertEqual(listingRequests(), ["12"])
        XCTAssertFalse(IPTVFixture.state.requests.contains { $0.url?.path == "/prefix/xmltv.php" })
    }

    private func makeXtreamGuideProvider(
        guideURL: URL? = nil, additionalGuideURLs: [URL] = [], guideHeaders: [String: String] = [:],
        guideIndex: (any IPTVGuideIndexLoading)? = nil,
        guideLoader: @escaping IPTVProvider.IPTVGuideLoader
    ) async throws -> IPTVProvider {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
        }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test/prefix")),
            username: "fixture-user", password: "fixture-password", guideURL: guideURL,
            additionalGuideURLs: additionalGuideURLs, guideHeaders: guideHeaders
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Guide", deviceID: "fixture",
            cacheDirectory: root, configuration: configuration()
        )
        let provider = try IPTVProvider(
            context: .init(session: session, accountID: "guide", credentialRevision: .init(),
                           localMediaContext: .init(accountID: "guide", profileID: "viewer", profileNamespace: nil)),
            cacheDirectory: root, configuration: configuration(), guideLoader: guideLoader, guideIndex: guideIndex
        )
        addTeardownBlock { await provider.teardown() }
        let requests = IPTVFixture.state.requests.count
        let availability = try await provider.liveTVAvailability()
        XCTAssertTrue(availability.supportsGuide, "Xtream keeps its native API and XMLTV fallback.")
        XCTAssertEqual(IPTVFixture.state.requests.count, requests, "Capability must not prefetch guide listings.")
        return provider
    }

    func testArtworkContainingAnAccountSecretNeverEscapesThePrivateCatalog() async throws {
        IPTVFixture.state.handler = { _ in
            (200, [:], Data("""
            #EXTM3U
            #EXTINF:120 tvg-logo="https://provider.test/poster/fixture-private-key/image.jpg",Movie
            https://provider.test/movie/one.mp4
            #EXTINF:120 tvg-logo="https://provider.test/poster/fixture-query-token/image.jpg",Another Movie
            https://provider.test/movie/two.mp4

            """.utf8))
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list?token=fixture-query-token")),
            headers: ["X-Provider-Key": "fixture-private-key"]
        )
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        let page = try await client.page(library: "movies", kind: .movie, page: .init(limit: 10))
        XCTAssertEqual(page.items.count, 2)
        XCTAssertTrue(page.items.allSatisfy { $0.posterURL == nil })
        let publicItems = String(decoding: try JSONEncoder().encode(page.items), as: UTF8.self)
        XCTAssertFalse(publicItems.contains("fixture-private-key"))
        XCTAssertFalse(publicItems.contains("fixture-query-token"))
    }

    func testHTTPImportIndexesAndPagesBeyondLegacyEntryLimit() async throws {
        let total = 100_005
        var document = Data("#EXTM3U\n".utf8)
        for index in 0..<total {
            document.append(Data("#EXTINF:120,Movie \(index)\nhttps://provider.test/movie/\(index).mp4\n".utf8))
        }
        let payload = document
        IPTVFixture.state.handler = { _ in (200, [:], payload) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list")))
        let client = try IPTVClient(credential: credential, directory: root, configuration: configuration())
        let end = try await client.page(library: "movies", kind: .movie, page: .init(startIndex: total - 5, limit: 20))
        XCTAssertEqual(end.totalCount, total)
        XCTAssertEqual(end.items.count, 5)
        XCTAssertEqual(Set(end.items.map(\.id)).count, 5)
        XCTAssertFalse(end.hasMore)
        XCTAssertEqual(IPTVFixture.state.requests.count, 1)
        let file = root.appendingPathComponent("large.m3u")
        try payload.write(to: file)
        let fileCredential = try IPTVCredential(
            mode: .file, address: XCTUnwrap(URL(string: "https://imported-playlist.invalid"))
        )
        let imported = try IPTVClient(credential: fileCredential, directory: root, configuration: configuration())
        try await imported.importFile(file)
        let fileEnd = try await imported.page(
            library: "movies", kind: .movie, page: .init(startIndex: total - 5, limit: 20)
        )
        XCTAssertEqual(fileEnd.totalCount, total)
        XCTAssertEqual(fileEnd.items.map(\.id), end.items.map(\.id))
        try await imported.ensureCatalog("movies", force: true)
        XCTAssertEqual(IPTVFixture.state.requests.count, 1, "Imported files must never trigger a synthetic network request")
    }

    func testLiveOnlyPlaylistDoesNotAdvertiseEmptyMovieAndSeriesLibraries() async throws {
        IPTVFixture.state.handler = { _ in
            (200, [:], Data("#EXTM3U\n#EXTINF:-1,News\nhttps://provider.test/live/one.ts\n".utf8))
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list")))
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Live", deviceID: "device",
            cacheDirectory: root, configuration: configuration()
        )
        let provider = try IPTVProvider(
            context: .init(session: session, accountID: "live-account", credentialRevision: .init(),
                           localMediaContext: .init(accountID: "live-account", profileID: "viewer", profileNamespace: nil)),
            cacheDirectory: root, configuration: configuration()
        )
        do {
            let libraries = try await provider.libraries()
            XCTAssertTrue(libraries.isEmpty)
            let channels = try await provider.liveTVChannels()
            XCTAssertEqual(channels.count, 1)
        } catch { await provider.teardown(); throw error }
        await provider.teardown()
    }

    func testProxyRewritesHLSAndScopesHeadersToOriginalOrigin() async throws {
        IPTVFixture.state.handler = { request in
            if request.url?.path == "/master.m3u8" {
                return (200, ["Content-Type": "application/vnd.apple.mpegurl"], Data("""
                \u{FEFF}#EXTM3U
                #EXT-X-TARGETDURATION:6
                #EXT-X-KEY:METHOD=AES-128,URI="key.bin"
                #EXTINF:6,
                https://cdn.test/segment.ts
                #EXT-X-ENDLIST
                """.utf8))
            }
            return (200, ["Content-Type": "video/mp2t"], Data("segment".utf8))
        }
        let proxy = try IPTVPlaybackProxy(
            origin: XCTUnwrap(URL(string: "https://provider.test/master.m3u8")),
            headers: ["Authorization": "Bearer fixture"], configuration: configuration()
        )
        do {
            let url = try await proxy.start()
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let (manifest, _) = try await session.data(from: url)
            let text = String(decoding: manifest, as: UTF8.self)
            XCTAssertFalse(text.contains("cdn.test"))
            let segmentURL = try XCTUnwrap(text.split(separator: "\n").first { $0.hasPrefix("http") }.flatMap { URL(string: String($0)) })
            let (segment, response) = try await session.data(from: segmentURL)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertEqual(String(decoding: segment, as: UTF8.self), "segment")
            let requests = IPTVFixture.state.requests
            XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            XCTAssertNil(requests.last?.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(requests.last?.url?.host, "cdn.test")
        } catch { await proxy.stop(); throw error }
        await proxy.stop()
    }

    func testProxyKeepsSegmentAddressesStableAcrossLiveRefreshes() async throws {
        IPTVFixture.state.handler = { _ in
            (200, ["Content-Type": "application/vnd.apple.mpegurl"], Data("""
            #EXTM3U
            #EXT-X-TARGETDURATION:6
            #EXT-X-MEDIA-SEQUENCE:100
            #EXTINF:6,
            https://cdn.test/100.ts
            #EXTINF:6,
            https://cdn.test/101.ts
            """.utf8))
        }
        let proxy = try IPTVPlaybackProxy(
            origin: XCTUnwrap(URL(string: "https://provider.test/live.m3u8")),
            headers: [:], configuration: configuration()
        )
        do {
            let url = try await proxy.start()
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let (first, _) = try await session.data(from: url)
            let (second, _) = try await session.data(from: url)
            // AVPlayer can fail a live playlist if the URL for a given media sequence
            // number changes between refreshes.
            XCTAssertEqual(String(decoding: first, as: UTF8.self), String(decoding: second, as: UTF8.self))
            let lines = String(decoding: first, as: UTF8.self).split(separator: "\n").filter { $0.hasPrefix("http") }
            XCTAssertEqual(Set(lines).count, 2)
        } catch { await proxy.stop(); throw error }
        await proxy.stop()
    }

    func testProxyPreservesHeadAndByteRanges() async throws {
        IPTVFixture.state.handler = { request in
            (206, ["Content-Type": "video/mp4", "Content-Range": "bytes 10-12/100", "Content-Length": "3"],
             request.httpMethod == "HEAD" ? Data() : Data("abc".utf8))
        }
        let proxy = try IPTVPlaybackProxy(
            origin: XCTUnwrap(URL(string: "https://provider.test/movie.mp4")),
            headers: ["Cookie": "session=fixture"], configuration: configuration()
        )
        do {
            let url = try await proxy.start()
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            for method in ["HEAD", "GET"] {
                var request = URLRequest(url: url)
                request.httpMethod = method
                request.setValue("bytes=10-12", forHTTPHeaderField: "Range")
                let (data, response) = try await session.data(for: request)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 206)
                XCTAssertEqual((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range"), "bytes 10-12/100")
                XCTAssertEqual(data.count, method == "HEAD" ? 0 : 3)
            }
            XCTAssertEqual(IPTVFixture.state.requests.map(\.httpMethod), ["HEAD", "GET"])
            XCTAssertTrue(IPTVFixture.state.requests.allSatisfy { $0.value(forHTTPHeaderField: "Range") == "bytes=10-12" })
        } catch { await proxy.stop(); throw error }
        await proxy.stop()
    }

    private func configuration() -> URLSessionConfiguration {
        IPTVFixture.configuration()
    }

    private static func xtream(_ request: URLRequest) throws -> IPTVFixture.Response {
        if request.url?.path == "/prefix/xmltv.php" { return (404, [:], Data()) }
        let components = try XCTUnwrap(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        guard components.queryItems?.first(where: { $0.name == "username" })?.value == "fixture-user",
              components.queryItems?.first(where: { $0.name == "password" })?.value == "fixture-password" else {
            return (401, [:], Data())
        }
        let action = components.queryItems?.first { $0.name == "action" }?.value
        let payload: String
        switch action {
        case nil: payload = #"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["m3u8","ts"]}}"#
        case "get_live_categories", "get_vod_categories", "get_series_categories":
            payload = #"[{"category_id":"1","category_name":"News"}]"#
        case "get_live_streams": payload = #"[{"stream_id":10,"name":"News","epg_channel_id":"news","category_id":"1"}]"#
        case "get_vod_streams": payload = #"[{"stream_id":"20","name":"Movie","container_extension":"mkv","tmdb":"123"}]"#
        case "get_series": payload = #"[{"series_id":30,"name":"Series"}]"#
        case "get_vod_info": payload = #"{"info":{"plot":"Movie plot"},"movie_data":{"container_extension":"mkv"}}"#
        case "get_series_info":
            payload = """
            {"info":{"plot":"Series plot","backdrop_path":["https://provider.test/wide.jpg"]},
             "episodes":{"1":[{"id":31,"episode_num":1,"title":"Pilot","container_extension":"mp4",
             "info":{"duration_secs":1800,"backdrop_path":"https://provider.test/still.jpg"}}]}}
            """
        case "get_simple_data_table":
            payload = #"{"epg_listings":[{"id":"p1","title":"TmV3cw==","start_timestamp":"100","stop_timestamp":"400"}]}"#
        default: throw URLError(.unsupportedURL)
        }
        return (200, ["Content-Type": "application/json"], Data(payload.utf8))
    }
}

final class IPTVFixture: URLProtocol, @unchecked Sendable {
    typealias Response = (Int, [String: String], Data)
    static let state = State()

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IPTVFixture.self]
        return configuration
    }

    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var action: (@Sendable (URLRequest) throws -> Response)?
        private var received: [URLRequest] = []
        var handler: (@Sendable (URLRequest) throws -> Response)? {
            get { lock.withLock { action } }
            set { lock.withLock { action = newValue } }
        }
        var requests: [URLRequest] { lock.withLock { received } }
        func reset() { lock.withLock { received = []; action = nil } }
        func respond(_ request: URLRequest) throws -> Response {
            let callback = lock.withLock { received.append(request); return action }
            guard let callback else { throw URLError(.unsupportedURL) }
            return try callback(request)
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        ["provider.test", "cdn.test", "drive.google.com", "drive.usercontent.google.com"]
            .contains(request.url?.host ?? "")
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, headers, data) = try Self.state.respond(request)
            let response = try XCTUnwrap(HTTPURLResponse(
                url: XCTUnwrap(request.url), statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers
            ))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

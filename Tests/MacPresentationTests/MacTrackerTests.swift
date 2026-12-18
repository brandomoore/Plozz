import AniListService
import AppKit
import CoreModels
import CoreNetworking
import CoreTrackerAuth
import FeatureAuthCore
import LastFmService
import MALService
import PublicMetaDBService
import SimklService
import SwiftUI
import Synchronization
import TraktService
import Vision
import WetrakrService
import XCTest
@testable import AppShellMac
@testable import EnginePlozzigenMac
@testable import TrackerRuntime

@MainActor
final class MacTrackerTests: XCTestCase {
    private final class Keys: PublicMetaDBCredentialStoring {
        private let credentials = Mutex<[String?: PublicMetaDBCredentials]>([:])
        func load(namespace: String?) -> PublicMetaDBCredentials? { credentials.withLock { $0[namespace] } }
        func save(_ value: PublicMetaDBCredentials, namespace: String?) { credentials.withLock { $0[namespace] = value } }
        func clear(namespace: String?) { credentials.withLock { $0[namespace] = nil } }
    }

    @MainActor
    private final class Fixture {
        let suite = UUID().uuidString
        let defaults: UserDefaults
        let http = StubHTTPClient()
        let simkl = StubHTTPClient()
        let music = StubHTTPClient()
        let store = AccountStore(secureStore: InMemorySecureStore())
        let state: DurableLocalStateStore
        let login: UserSession
        let simklTokens = InMemorySimklTokenStore(tokens: .init(accessToken: UUID().uuidString))
        let musicTokens = InMemoryLastFmTokenStore(tokens: .init(sessionKey: UUID().uuidString, username: "Listener"))
        let traktTokens = InMemoryTrackerTokenStore(tokens: .init(accessToken: "fixture", refreshToken: UUID().uuidString,
                                                                  expiresAt: .distantFuture))

        init() throws {
            defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
            let server = MediaServer(id: suite, name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                     provider: .jellyfin)
            login = UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture")
            http.stub(pathSuffix: "/users/settings", json: #"{"user":{"username":"Viewer"}}"#)
            simkl.stub(pathSuffix: "/users/settings", json: #"{"account":{"id":1},"user":{"name":"Viewer"}}"#)
            for path in ["/scrobble/start", "/scrobble/pause", "/scrobble/stop", "/sync/history"] {
                http.stub(pathSuffix: path, json: "{}")
                simkl.stub(pathSuffix: path, json: "{}")
            }
            music.stub(pathSuffix: "/2.0/", json: "{}")
        }

        func services(_ namespace: String?, weTrakr: Bool = true) -> TrackerServices {
            TrackerServices(
                namespace: namespace, music: true,
                trakt: TraktServiceFactory.make(config: .init(clientID: "fixture"), http: http,
                                               tokenStore: traktTokens, namespace: namespace),
                simkl: SimklServiceFactory.make(config: .init(clientID: "fixture"), http: simkl,
                                               tokenStore: simklTokens, namespace: namespace),
                wetrakr: WetrakrServiceFactory.make(config: .init(clientID: weTrakr ? "fixture" : nil), http: http,
                                                   tokenStore: InMemoryTrackerTokenStore(), namespace: namespace),
                publicMetaDB: PublicMetaDBService(credentials: Keys(), http: http, namespace: namespace,
                                                  defaults: defaults, watchlistReceiptStore: state),
                anilist: AniListService(config: .init(clientID: "fixture"), http: http,
                                        tokenStore: InMemoryAniListTokenStore(), namespace: namespace),
                mal: MALService(config: .init(clientID: "fixture"), http: http,
                                tokenStore: InMemoryMALTokenStore(), namespace: namespace),
                lastfm: LastFmServiceFactory.make(config: .init(apiKey: "fixture", sharedSecret: "fixture"), http: music,
                                                 tokenStore: musicTokens, namespace: namespace)
            )
        }

        func session(weTrakr: Bool = true) throws -> MacSession {
            let session = MacSession(defaults: defaults, initialVolume: 0, localState: state,
                                     trackerFactory: { [self] in services($0, weTrakr: weTrakr) })
            session.restore { store }
            if session.library == nil {
                session.choosingServer = true
                try session.connect(login)
                let viewer = try XCTUnwrap(session.viewer)
                try session.moveSetup(viewer, to: .theme)
                try session.moveSetup(viewer, to: .lockOffer)
                try session.moveSetup(viewer, to: nil)
            }
            return session
        }

        func close(_ session: MacSession) {
            session.trackers?.retire()
            session.library?.deactivate()
        }
    }

    private func press(_ label: String, in host: NSView, capture name: String? = nil) async throws {
        let window = try XCTUnwrap(host.window)
        var labels: [String] = []
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let request = VNRecognizeTextRequest()
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
            let rows = request.results ?? []
            labels = rows.compactMap { $0.topCandidates(1).first?.string }
            let exact = rows.last { $0.topCandidates(1).first?.string == label }
            if let row = exact ?? rows.last(where: { $0.topCandidates(1).first?.string.localizedCaseInsensitiveContains(label) == true }) {
                if let name { try capture(bitmap, name: name) }
                let box = row.boundingBox
                try click(window, at: CGPoint(x: box.midX * host.bounds.width, y: box.midY * host.bounds.height))
                return
            }
        } while ContinuousClock.now < deadline
        XCTFail("Missing rendered control \(label): \(labels)")
    }

    private func capture(_ bitmap: NSBitmapImageRep, name: String) throws {
        let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                      uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func verifyApprovalCode(in host: NSView, expected: String, name: String) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scan = VNDetectBarcodesRequest()
            scan.symbologies = [.qr]
            try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([scan])
            if let payload = scan.results?.first?.payloadStringValue {
                XCTAssertEqual(payload, expected)
                try capture(bitmap, name: name)
                return
            }
        } while ContinuousClock.now < deadline
        XCTFail("Couldn’t decode the mounted \(name) QR code")
    }

    func testMountedLastFmApprovalDisplaysTheCurrentRequestAndAcceptsBrowserApproval() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        try fixture.musicTokens.clear()
        fixture.music.stubSequence(pathSuffix: "/2.0/", jsons: [
            #"{"token":"fixture-approval"}"#, #"{"error":14,"message":"Pending"}"#,
            #"{"session":{"key":"fixture-session","name":"Listener"}}"#
        ])
        let session = try fixture.session()
        defer { fixture.close(session) }
        let runtime = try XCTUnwrap(session.trackers)
        for page in runtime.services.pages { await runtime.services.refresh(page) }
        let service = try XCTUnwrap(runtime.services.lastfm)
        var browser: URL?
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .trackers)
            .environment(\.openURL, OpenURLAction { browser = $0; return .handled })
            .environment(\.locale, Locale(identifier: "en_US")).environment(\._accessibilityReduceMotion, true))
        let panel = offscreenWindow(size: .init(width: 560, height: 580))
        panel.contentView = host
        panel.orderFront(nil)
        defer { panel.close() }
        try await press("Last.fm", in: host, capture: "Tracker accounts")
        try await press("Connect Last.fm", in: host, capture: "Last.fm connection")
        let deadline = ContinuousClock.now + .seconds(8)
        while case .disconnected = service.phase, ContinuousClock.now < deadline { await Task.yield() }
        guard case .connecting(let approval, _) = service.phase else { return XCTFail("No active approval") }
        try await verifyApprovalCode(in: host, expected: approval, name: "Last.fm approval")
        try await press("Authorize on Last.fm", in: host)
        XCTAssertEqual(browser?.absoluteString, approval)
        while service.historyConnectionID == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(service.phase, .connected(username: "Listener"))
        XCTAssertEqual(fixture.music.sentPaths.count, 3)
        try await press("Disconnect", in: host, capture: "Last.fm connected")
        await Task.yield()
        XCTAssertNil(fixture.musicTokens.load())
    }

    func testMountedSettingsUseSharedCatalogAndPersistPauseWithoutDisconnecting() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let session = try fixture.session(weTrakr: false)
        defer { fixture.close(session) }
        let runtime = try XCTUnwrap(session.trackers)
        let catalog = MacSettingsCatalog(session: session)
        XCTAssertNil(catalog.pages["tracker-enabled-wetrakr"])
        XCTAssertEqual(catalog.pages["tracker-enabled-lastfm"], .trackers)
        XCTAssertEqual(catalog.pages["tracker-enabled-simkl"], .trackers)
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .trackers)
            .environment(\.locale, Locale(identifier: "en_US")).environment(\._accessibilityReduceMotion, true))
        let panel = offscreenWindow(size: .init(width: 560, height: 580))
        panel.contentView = host
        panel.orderFront(nil)
        defer { panel.close() }
        try await press("Simkl", in: host)
        try await press("Use Simkl", in: host)
        await Task.yield()
        XCTAssertFalse(runtime.services.simkl.trackerEnabled)
        XCTAssertNotNil(fixture.simklTokens.load())
        let relaunched = fixture.services(nil).simkl
        await relaunched.refreshStatus()
        XCTAssertFalse(relaunched.trackerEnabled)
        XCTAssertEqual(relaunched.phase, .connected(username: "Viewer"))
        try relaunched.setTrackerEnabled(true)
        try await press("Trackers", in: host)
        try await press("Use only trackers", in: host)
        await Task.yield()
        XCTAssertTrue(session.library?.provider.trackerWatchHistory?.enabled == true)
        XCTAssertNil(MacSettingsCatalog(session: session).pages["cross-server-watch-sync"])
        session.addProfile(named: "Second")
        XCTAssertFalse(runtime.authorized)
        XCTAssertFalse(try XCTUnwrap(session.viewer).playback.trackerWatchHistory.enabled)
        XCTAssertNil(session.trackers)
    }

    func testMountedDeviceCodeIsCancelledWhenViewerChanges() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        try fixture.simklTokens.clear()
        fixture.simkl.stub(pathSuffix: "/oauth/pin", json: """
            {"user_code":"FIXTURE","verification_url":"https://simkl.com/pin","expires_in":600,"interval":60}
            """)
        let session = try fixture.session()
        defer { fixture.close(session) }
        let runtime = try XCTUnwrap(session.trackers)
        let host = NSHostingView(rootView: MacTrackerSettings(runtime: runtime, target: .simkl)
            .formStyle(.grouped).environment(\.locale, Locale(identifier: "en_US")))
        let panel = offscreenWindow(size: .init(width: 560, height: 580))
        panel.contentView = host
        panel.orderFront(nil)
        defer { panel.close() }
        try await press("Connect Simkl", in: host)
        let deadline = ContinuousClock.now + .seconds(3)
        while case .disconnected = runtime.services.simkl.phase, ContinuousClock.now < deadline { await Task.yield() }
        guard case .connecting = runtime.services.simkl.phase else { return XCTFail("No pending device code") }
        try await verifyApprovalCode(in: host, expected: "https://simkl.com/pin/FIXTURE", name: "Simkl device code")
        session.addProfile(named: "Second")
        XCTAssertFalse(runtime.authorized)
        XCTAssertEqual(runtime.services.simkl.phase, .disconnected)
        XCTAssertNil(fixture.simklTokens.load())
    }

    func testMultipleTrackersRecoverIndependentlyAfterRelaunchAndRejectStaleViewer() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let session = try fixture.session()
        let runtime = try XCTUnwrap(session.trackers)
        let owner = try XCTUnwrap(session.library)
        runtime.playback.settings.trackerOnlyWatchHistory = true
        await runtime.services.refresh(.simkl)
        await runtime.services.refresh(.trakt)
        XCTAssertTrue(runtime.services.pages.contains(.wetrakr))
        XCTAssertFalse(runtime.services.historyReaders.contains { $0.historySyncTrackerID == "lastfm" })
        let destinations = Set(runtime.services.destinations.map(\.id.rawValue))
        XCTAssertTrue(destinations.isSuperset(of: ["trakt", "simkl", "wetrakr"]))
        XCTAssertFalse(destinations.contains("publicmetadb"))
        let item = MediaItem(id: "film", title: "Fixture", kind: .movie, providerIDs: ["Tmdb": "123"])
        let request = MacPlaybackRequest.video(.init(item: item, streamURL: fixture.login.server.baseURL))
        let report = runtime.reporter(for: owner)
        let progress = PlaybackProgress(itemID: item.id, playSessionID: nil, positionSeconds: 95, isPaused: false, durationSeconds: 100)
        report(request, progress, .start)
        await runtime.reports?.value
        XCTAssertTrue(fixture.http.sentPaths.contains("/scrobble/start"))
        XCTAssertTrue(fixture.simkl.sentPaths.contains("/scrobble/start"))
        fixture.simkl.error = .serverUnreachable
        report(request, progress, .stop)
        await runtime.reports?.value
        let pending = await runtime.reconciler.snapshot().pending
        XCTAssertTrue(try XCTUnwrap(pending.first).targets.isEmpty)
        XCTAssertEqual(pending.first?.simklPending, true)
        XCTAssertEqual(pending.first?.traktPending, false)
        fixture.close(session)
        fixture.simkl.error = nil
        let next = try fixture.session()
        defer { fixture.close(next) }
        let restored = try XCTUnwrap(next.trackers)
        await restored.reconciler.drainAndWait()
        let count = await restored.reconciler.pendingCount
        XCTAssertEqual(count, 0)
        XCTAssertEqual(fixture.http.sentPaths.filter { $0 == "/scrobble/stop" }.count, 1)
        XCTAssertEqual(fixture.simkl.sentPaths.filter { $0 == "/scrobble/stop" }.count, 2)
        report(request, progress, .pause)
        await runtime.reports?.value
        XCTAssertFalse(fixture.simkl.sentPaths.contains("/scrobble/pause"))
        let stale = restored.reporter(for: try XCTUnwrap(next.library))
        next.addProfile(named: "Other")
        stale(request, progress, .start)
        await restored.reports?.value
        XCTAssertEqual(fixture.http.sentPaths.filter { $0 == "/scrobble/start" }.count, 1)
    }

    func testApprovedLastFmSessionSurvivesKeychainReopenAndCanDisconnect() async throws {
        let namespace = UUID().uuidString
        let serviceID = "com.plozz.fixture.\(UUID().uuidString)"
        let http = StubHTTPClient()
        http.stubSequence(pathSuffix: "/2.0/", jsons: [
            #"{"token":"fixture-approval"}"#,
            #"{"session":{"name":"Fixture","key":"fixture-session"}}"#
        ])
        func connection() -> LastFmService {
            LastFmService(config: .init(apiKey: "fixture", sharedSecret: "fixture"), http: http,
                          tokenStore: KeychainLastFmTokenStore(service: serviceID, namespace: namespace), namespace: namespace)
        }
        let initial = connection()
        defer {
            do {
                try KeychainLastFmTokenStore(service: serviceID, namespace: namespace).clear()
                for key in UserDefaults.standard.dictionaryRepresentation().keys
                    where key.hasPrefix("com.plozz.tracker.activation.lastfm.") && key.hasSuffix(".\(namespace)") {
                    UserDefaults.standard.removeObject(forKey: key)
                }
            }
            catch { XCTFail("Fixture cleanup: \(error)") }
        }
        initial.connect()
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline {
            if case .connected = initial.phase { break }
            if case .error = initial.phase { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(initial.phase, .connected(username: "Fixture"))
        XCTAssertNil(KeychainLastFmTokenStore(service: serviceID, namespace: "other").load())
        let restored = connection()
        await restored.refreshStatus()
        XCTAssertEqual(restored.phase, .connected(username: "Fixture"))
        XCTAssertTrue(restored.trackerEnabled)
        await restored.disconnect()
        await initial.refreshStatus()
        XCTAssertEqual(initial.phase, .disconnected)
        XCTAssertEqual(http.sentPaths.count, 2)
    }

    func testMusicUsesLastFmOnlyAndStopsOnAccountChange() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let session = try fixture.session()
        defer { fixture.close(session) }
        let runtime = try XCTUnwrap(session.trackers)
        await runtime.services.refresh(.lastfm)
        let report = runtime.reporter(for: try XCTUnwrap(session.library))
        let track = MusicTrack(id: "song", title: "Song", artistName: "Artist")
        let request = MacPlaybackRequest.audio(.init(track: track, playbackSource: .publicURL(try .init(url: fixture.login.server.baseURL))))
        let progress = PlaybackProgress(itemID: track.id, playSessionID: nil, positionSeconds: 65, isPaused: false, durationSeconds: 100)
        report(request, progress, .start)
        report(request, progress, .stop)
        await runtime.reports?.value
        XCTAssertEqual(fixture.music.sentPaths, ["/2.0/", "/2.0/"])
        XCTAssertTrue(String(decoding: try XCTUnwrap(fixture.music.sentBodies["/2.0/"]), as: UTF8.self).contains("method=track.scrobble"))
        try fixture.musicTokens.save(.init(sessionKey: UUID().uuidString, username: "Replacement"))
        report(request, progress, .unpause)
        await runtime.reports?.value
        XCTAssertEqual(fixture.music.sentPaths.count, 2)
        XCTAssertTrue(fixture.http.sentPaths.isEmpty && fixture.simkl.sentPaths.isEmpty)
    }

    func testMountedMutedPlayerReportsToBothServicesWithoutSourceHistory() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let session = try fixture.session()
        defer { fixture.close(session) }
        let runtime = try XCTUnwrap(session.trackers)
        let owner = try XCTUnwrap(session.library)
        runtime.playback.settings.trackerOnlyWatchHistory = true
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let item = MediaItem(id: "feature", title: "Fixture", kind: .movie, providerIDs: ["Tmdb": "987"])
        let video = PlaybackRequest(item: item, streamURL: file)
        let server = StubHTTPClient()
        let source = try MacLibrary(account: owner.account, store: fixture.store, http: server, viewer: owner.viewer)
        defer { source.deactivate() }
        let player = try MacPlayer(url: file, title: item.title, request: .video(video), provider: source.provider,
                                   settings: runtime.playback.settings)
        player.volume = 0
        player.onPlaybackReport = runtime.reporter(for: owner)
        let panel = offscreenWindow(size: .init(width: 760, height: 480))
        panel.contentView = NSHostingView(rootView: MacPlayerView(player: player, close: {}))
        panel.orderFront(nil)
        defer { _ = player.stop(); panel.close() }
        let deadline = ContinuousClock.now + .seconds(12)
        while !player.engine.hasFirstFrameReadyForDisplay || player.engine.currentTime < 0.2 {
            guard ContinuousClock.now < deadline else { return XCTFail("Muted player did not advance") }
            try await Task.sleep(for: .milliseconds(20))
        }
        player.toggle()
        while player.playing {
            guard ContinuousClock.now < deadline else { return XCTFail("Player did not pause") }
            await Task.yield()
        }
        await player.stop()?.value
        await runtime.reports?.value
        XCTAssertFalse(server.sentPaths.contains { $0.contains("/Sessions/Playing") })
        for http in [fixture.http, fixture.simkl] {
            XCTAssertEqual(http.sentPaths.filter { $0.hasPrefix("/scrobble/") },
                           ["/scrobble/start", "/scrobble/pause", "/scrobble/stop"])
        }
    }

    func testUniversalListImportsUnownedTitleAndWithdrawsItOnDisconnect() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let store = ProfileStore(defaults: fixture.defaults)
        let profiles = ProfilesModel(store: store)
        let viewer = MacViewer(profileID: profiles.activeProfileID, defaults: fixture.defaults)
        let runtime = try MacTrackerRuntime(viewer: viewer, root: nil, profiles: profiles,
                                            services: fixture.services(viewer.namespace), store: fixture.state,
                                            directory: nil, isCurrent: { true })
        defer { runtime.retire() }
        runtime.universalWatchlistAnimeBridge = AnimeIDBridgeStore(directoryURL: nil, fetch: { _ in Data("[]".utf8) })
        fixture.http.stub(pathSuffix: "/sync/watchlist/movies/added/desc", json: "[]")
        fixture.http.stub(pathSuffix: "/sync/watchlist/shows/added/desc", json: "[]")
        fixture.simkl.stub(pathSuffix: "/sync/all-items/movies/plantowatch", json: """
            {"movies":[{"added_to_watchlist_at":"2026-02-01T00:00:00Z",
            "movie":{"title":"Fixture movie","year":2021,"ids":{"tmdb":123}}}]}
            """)
        fixture.simkl.stub(pathSuffix: "/sync/all-items/shows/plantowatch", json: #"{"shows":[]}"#)
        await runtime.start()
        let items = runtime.resolvedUniversalWatchlistItems(candidates: [])
        XCTAssertEqual(items.map(\.title), ["Fixture movie"])
        XCTAssertFalse(try XCTUnwrap(items.first).locallyValidatedPlayableSource)
        XCTAssertTrue(runtime.universalWatchlistMembership(try XCTUnwrap(items.first)))
        await runtime.services.simkl.disconnect()
        await runtime.connectionsChanged()
        XCTAssertTrue(runtime.resolvedUniversalWatchlistItems(candidates: []).isEmpty)
    }

    func testTrackingKeyCannotAuthorizeAccountToolsOrReplayAfterPause() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let session = try fixture.session()
        defer { fixture.close(session) }
        let runtime = try XCTUnwrap(session.trackers)
        let service = runtime.services.publicMetaDB
        fixture.http.stub(pathSuffix: "/lists", json: #"{"items":[],"total":0,"page":1,"perPage":1,"totalPages":0}"#)
        await service.connect(key: "pm-" + String(repeating: "B", count: 60))
        XCTAssertEqual(service.phase, .connected)
        XCTAssertThrowsError(try service.makeHistoryExportSession())
        XCTAssertFalse(service.watchlistDestination.capabilities.write.isWritable)
        let capture = runtime.services.playbackTargets(namespace: runtime.playback.namespace)
        XCTAssertFalse(capture.isEmpty)
        XCTAssertTrue(runtime.services.playbackTargets(namespace: "different").isEmpty)
        let sample = try TrackerPlaybackSample(sessionID: UUID(), startedAt: Date().addingTimeInterval(-50),
                                               item: .init(id: "movie", title: "Fixture", kind: .movie, providerIDs: ["Tmdb": "123"]),
                                               position: 50, duration: 100, isFinal: true)
        try service.setTrackerEnabled(false)
        try service.setTrackerEnabled(true)
        await capture.enqueue(sample, scope: runtime.watchMutationServerScope, on: runtime.reconciler)
        await runtime.reconciler.drainAndWait()
        let receipts = await runtime.reconciler.snapshot().trackerPlayback
        XCTAssertEqual(receipts.map(\.blocked), [true])
        XCTAssertEqual(fixture.http.sentPaths, ["/api/external/lists"])
    }
}

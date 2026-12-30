import AniListService
import AppKit
@testable import CoreModels
import CoreNetworking
import CoreTrackerAuth
import FeatureAuthCore
import LastFmService
import MALService
import MDBListService
import MediaDownloads
@testable import MetadataKit
import PublicMetaDBService
@testable import SeerService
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
@testable import TrackerSettingsUI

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
        let lists = StubHTTPClient()
        let transferHTTP: (any HTTPClient)?
        let listTokens = InMemoryTrackerTokenStore()
        var enablesLists = false
        let store = AccountStore(secureStore: InMemorySecureStore())
        let state: DurableLocalStateStore
        let login: UserSession
        let simklTokens = InMemorySimklTokenStore(tokens: .init(accessToken: UUID().uuidString))
        let musicTokens = InMemoryLastFmTokenStore(tokens: .init(sessionKey: UUID().uuidString, username: "Listener"))
        let traktTokens = InMemoryTrackerTokenStore(tokens: .init(accessToken: "fixture", refreshToken: UUID().uuidString,
                                                                  expiresAt: .distantFuture))

        init(serverURL: URL? = nil, transferHTTP: (any HTTPClient)? = nil) throws {
            self.transferHTTP = transferHTTP
            defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
            let server = MediaServer(id: suite, name: "Cinema", baseURL: try XCTUnwrap(serverURL ?? URL(string: "https://example.invalid")),
                                     provider: .jellyfin)
            login = UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture")
            http.stub(pathSuffix: "/users/settings", json: #"{"user":{"username":"Viewer"}}"#)
            http.stub(pathSuffix: "/lists", json: #"{"items":[],"total":0,"page":1,"perPage":1,"totalPages":0}"#)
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
                mdbList: MDBListService(config: .init(deviceClientID: enablesLists ? "fixture" : nil),
                                        http: transferHTTP ?? lists, tokenStore: listTokens, namespace: namespace,
                                        coordinator: .init(), defaults: defaults),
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

        func session(weTrakr: Bool = true, metadata: MacMetadataRuntime? = nil, directory: URL? = nil) throws -> MacSession {
            let session = MacSession(defaults: defaults, initialVolume: 0, localState: state,
                                     trackerDirectory: directory, trackerFactory: { [self] in services($0, weTrakr: weTrakr) },
                                     metadata: metadata)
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

        func connectedListsSession() async throws -> MacSession {
            enablesLists = true
            lists.stub(pathSuffix: "/user", json: #"{"username":"Fixture"}"#)
            let session = try session()
            let runtime = try XCTUnwrap(session.trackers)
            try listTokens.save(.init(accessToken: "fixture", refreshToken: "fixture", expiresAt: .distantFuture,
                                      accountIdentity: "fixture-viewer", clientID: "fixture"))
            await runtime.services.refresh(.mdbList)
            return session
        }

        func videoReporter(in session: MacSession) async throws -> (MacTrackerRuntime, MacPlayer.PlaybackReport) {
            let runtime = try XCTUnwrap(session.trackers)
            runtime.playback.settings.trackerOnlyWatchHistory = true
            await runtime.services.refresh(.trakt)
            let service = runtime.services.publicMetaDB
            await service.connect(key: "pm-" + String(repeating: "B", count: 60))
            _ = try XCTUnwrap(service.playbackConnectionID)
            let report = runtime.reporter(for: try XCTUnwrap(session.library))
            // Keep any clock evidence in the isolated outbox for inspection.
            try service.setTrackerEnabled(false)
            return (runtime, report)
        }

        func traktProgress(_ path: String) throws -> Double {
            struct Body: Decodable { let progress: Double }
            return try JSONDecoder().decode(Body.self, from: XCTUnwrap(http.sentBodies[path])).progress
        }
    }

    func testWatchlistPostersResolveWithoutGrantingPlaybackForCatalogOnlySeries() async throws {
        let fixture = try Fixture()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            fixture.defaults.removePersistentDomain(forName: fixture.suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let cache = MetadataDiskCache(directory: nil)
        let runtime = MacMetadataRuntime(defaults: fixture.defaults, diskCache: cache,
                                         baseline: .init(order: [.tvmaze], priority: .init(rules: [])),
                                         acceptsOnlineLookups: true)
        let session = try fixture.session(metadata: runtime, directory: directory)
        defer { fixture.close(session) }
        let tracker = try XCTUnwrap(session.trackers)
        let profile = session.profileID
        try await tracker.mediaAliasLedger.activate(profileID: profile)
        try tracker.universalWatchlist.activate(profileID: profile)
        for item in [MediaItem(id: "one", title: "First Light", kind: .series, productionYear: 2025,
                               providerIDs: ["AniList": "1234", "Tvdb": "5678"], locallyValidatedPlayableSource: false),
                     MediaItem(id: "two", title: "Golden Hour", kind: .series, productionYear: 1932,
                               locallyValidatedPlayableSource: false)] {
            let evidence = try XCTUnwrap(MediaAliasEvidence(item: item))
            let id = try await tracker.mediaAliasLedger.resolveOrCreate(profileID: profile, evidence: evidence)
            try tracker.universalWatchlist.add(profileID: profile, aliasID: id, kind: item.kind, presentation: evidence.presentation)
        }
        let items = tracker.resolvedUniversalWatchlistItems(candidates: [])
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.filter(\.providerIDs.isEmpty).count, 1)
        let bytes = try XCTUnwrap(ImageRenderer(content: Color.green.frame(width: 120, height: 180)).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { _ in .init(headers: ["Content-Type": "image/tiff"], body: bytes) }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        for item in items {
            XCTAssertFalse(item.locallyValidatedPlayableSource)
            XCTAssertNil(item.sourceAccountID)
            XCTAssertNil(item.posterURL)
            XCTAssertFalse(runtime.mayEnrich(item, in: session))
            let key = ArtworkRouter.providerCacheKey(query: MetadataQuery(item), kind: .poster, source: .tvmaze)
            await cache.store(base.appendingPathComponent(item.id), for: key)
        }
        let window = offscreenWindow(size: .init(width: 320, height: 260))
        let host = NSHostingView(rootView: HStack(spacing: 0) {
            ForEach(items, id: \.stablePresentationID) { item in
                MacPoster(item: item, captionView: .watchlist).frame(width: 160)
            }
        }.environment(session).environment(\._accessibilityReduceMotion, true))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let deadline = ContinuousClock.now + .seconds(4)
        while true {
            let bitmap = try renderedShelf(host)
            let colors = [1, 3].compactMap { bitmap.colorAt(x: bitmap.pixelsWide * $0 / 4, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB) }
            if colors.count == 2, colors.allSatisfy({ $0.greenComponent > $0.redComponent + 0.3 }) { break }
            guard ContinuousClock.now < deadline else { return XCTFail("Catalog-only Watchlist posters stayed blank") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let requests = await server.requests
        XCTAssertEqual(requests.count, 2)
        let removed = try XCTUnwrap(items.last)
        try tracker.universalWatchlist.remove(profileID: profile, aliasID: XCTUnwrap(removed.watchlistAliasID), kind: removed.kind)
        let revoked = await runtime.onlineArtwork(for: removed, placements: [.poster], language: "en", session: session)
        XCTAssertNil(revoked)
        let previous = try XCTUnwrap(items.first)
        session.addProfile(named: "Other")
        XCTAssertNotEqual(session.profileID, profile)
        let stale = await runtime.onlineArtwork(for: previous, placements: [.poster], language: "en", session: session)
        XCTAssertNil(stale)
    }

    private func press(_ label: String, in host: NSView, capture name: String? = nil) async throws {
        let window = try XCTUnwrap(host.window)
        let point = try await renderedPoint(label, in: host, capture: name)
        try click(window, at: point)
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
                try captureControl(bitmap, name: name)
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
        let panel = offscreenWindow(size: .init(width: 800, height: 840))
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

    func testTrackerListPreservesBrandColorsInBothAppearances() throws {
        let fixture = try Fixture()
        fixture.enablesLists = true
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let session = try fixture.session()
        defer { fixture.close(session) }
        let runtime = try XCTUnwrap(session.trackers)
        let panel = offscreenWindow(size: .init(width: 480, height: 650))
        defer { panel.close() }
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: MacTrackerSettings(runtime: runtime, selected: .constant(nil))
                .formStyle(.grouped).tint(.orange).environment(\.colorScheme, scheme)
                .environment(\.locale, Locale(identifier: "en_US")))
            host.sizingOptions = []
            panel.contentView = host
            panel.orderBack(nil)
            let frame = try renderedShelf(host)
            try captureControl(frame, name: "Tracker-logos-\(scheme)")
            // Allow for the display profile round trip while checking the original icon colors.
            let rgb = try XCTUnwrap(frame.converting(to: .sRGB, renderingIntent: .default))
            let scale = rgb.pixelsWide / 480
            var missing: [String: (Int, Int, Int)] = [
                "Trakt": (100, 56, 208), "WeTrakr": (86, 78, 243), "AniList": (0, 170, 255),
                "MyAnimeList": (47, 82, 162), "Last.fm": (227, 27, 35), "MDBList": (66, 132, 202)
            ]
            for y in stride(from: 0, to: rgb.pixelsHigh, by: 2 * scale) {
                for x in stride(from: 24 * scale, to: 70 * scale, by: 3 * scale) {
                    let pixel = try XCTUnwrap(rgb.colorAt(x: x, y: y))
                    let r = Int(pixel.redComponent * 255)
                    let g = Int(pixel.greenComponent * 255)
                    let b = Int(pixel.blueComponent * 255)
                    for (name, color) in missing where max(abs(r - color.0), abs(g - color.1), abs(b - color.2)) <= 8 {
                        missing[name] = nil
                    }
                }
                if missing.isEmpty { break }
            }
            XCTAssertTrue(missing.isEmpty, "Missing original colors in \(scheme): \(missing.keys)")
        }
    }

    func testTrackerTilesKeepRoundedEdgesAndInsetWordmarks() throws {
        for page in SettingsSearchPage.trackerPages(weTrakr: true, music: true, mdbList: true) {
            let renderer = ImageRenderer(content: TrackerMark(page: page, size: 34))
            renderer.scale = 2
            let tile = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            for x in [1, tile.pixelsWide - 2] {
                XCTAssertEqual(try XCTUnwrap(tile.colorAt(x: x, y: 1)).alphaComponent, 0, "\(page)")
                XCTAssertEqual(try XCTUnwrap(tile.colorAt(x: x, y: tile.pixelsHigh / 2)).alphaComponent, 1, "\(page) should use its own artwork")
            }
            if page == .myanimelist || page == .wetrakr {
                // The white letters should leave at least three points of blue on each side.
                for x in [6, tile.pixelsWide - 7] {
                    let reds = try (0..<tile.pixelsHigh).map { try XCTUnwrap(tile.colorAt(x: x, y: $0)).redComponent }
                    XCTAssertLessThan(try XCTUnwrap(reds.max()), 0.7, "\(page)")
                }
            }
        }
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
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session)
            .environment(\.locale, Locale(identifier: "en_US")).environment(\._accessibilityReduceMotion, true))
        let panel = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 480),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.animationBehavior = .none
        panel.contentView = host
        panel.makeKeyAndOrderFront(nil)
        defer { panel.close() }
        func navigate(_ key: String, code: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            XCTAssertTrue(panel.performKeyEquivalent(with: event))
        }
        func sidebar(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for child in view.subviews {
                if let table = sidebar(in: child) { return table }
            }
            return nil
        }
        host.layoutSubtreeIfNeeded()
        let list = try XCTUnwrap(sidebar(in: host))
        let groups = MacPlaybackSettings(session: session).sidebarGroups
        XCTAssertEqual(groups.map(\.title.key), ["Watching", "Personalization", "Connections", "Manage Plozz", "About"])
        XCTAssertEqual(groups.last?.pages, [.support, .about])
        let sidebarRows = groups.dropLast().flatMap { [MacPlaybackSettings.Page?.none] + $0.pages.map(Optional.some) }
        XCTAssertEqual(list.numberOfRows, sidebarRows.count)
        XCTAssertEqual(list.selectedRow, sidebarRows.firstIndex(of: .appearance))
        let trackerRow = try XCTUnwrap(sidebarRows.firstIndex(of: .trackers))
        list.selectRowIndexes(IndexSet(integer: trackerRow), byExtendingSelection: false)
        try await press("Simkl", in: host, capture: "Settings-Trackers")
        XCTAssertEqual(list.selectedRow, trackerRow)
        XCTAssertTrue(list.visibleRect.intersects(list.rect(ofRow: trackerRow)))
        try navigate("[", code: 33)
        await Task.yield()
        try navigate("]", code: 30)
        try await press("Use Simkl", in: host)
        XCTAssertEqual(list.selectedRow, trackerRow)
        await Task.yield()
        XCTAssertFalse(runtime.services.simkl.trackerEnabled)
        XCTAssertNotNil(fixture.simklTokens.load())
        let relaunched = fixture.services(nil).simkl
        await relaunched.refreshStatus()
        XCTAssertFalse(relaunched.trackerEnabled)
        XCTAssertEqual(relaunched.phase, .connected(username: "Viewer"))
        try relaunched.setTrackerEnabled(true)
        try navigate("[", code: 33)
        try await press("Use only trackers", in: host)
        await Task.yield()
        XCTAssertTrue(session.library?.provider.trackerWatchHistory?.enabled == true)
        XCTAssertNil(MacSettingsCatalog(session: session).pages["cross-server-watch-sync"])
        session.addProfile(named: "Second")
        XCTAssertFalse(runtime.authorized)
        XCTAssertFalse(try XCTUnwrap(session.viewer).playback.trackerWatchHistory.enabled)
        XCTAssertNil(session.trackers)
    }

    func testMDBListDeviceCodeStaysVisibleUntilTheViewerChanges() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        fixture.enablesLists = true
        fixture.lists.stub(pathSuffix: "/oauth/device-authorization/", json: """
            {"device_code":"fixture","user_code":"TEST-CODE","verification_uri":"https://mdblist.com/oauth/device/","expires_in":300,"interval":60}
            """)
        let session = try fixture.session()
        defer { fixture.close(session) }
        let runtime = try XCTUnwrap(session.trackers)
        XCTAssertEqual(MacSettingsCatalog(session: session).pages["mdblist-account"], .trackers)
        let host = NSHostingView(rootView: MacTrackerSettings(runtime: runtime, selected: .constant(.mdbList))
            .formStyle(.grouped).environment(\.locale, Locale(identifier: "en_US")))
        let window = offscreenWindow(size: .init(width: 600, height: 620))
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        try await press("Connect MDBList", in: host)
        try await verifyApprovalCode(in: host, expected: "https://mdblist.com/oauth/device/?user_code=TEST-CODE",
                                     name: "MDBList device approval")
        window.contentView = NSView()
        await Task.yield()
        window.contentView = host
        try await verifyApprovalCode(in: host, expected: "https://mdblist.com/oauth/device/?user_code=TEST-CODE",
                                     name: "Reopened MDBList approval")
        XCTAssertEqual(fixture.lists.sentPaths.filter { $0.hasSuffix("/oauth/device-authorization/") }.count, 1)
        session.addProfile(named: "Second")
        XCTAssertFalse(runtime.services.mdbList.permitsTracking())
        XCTAssertEqual(runtime.services.mdbList.phase, .disconnected)
        XCTAssertNil(fixture.listTokens.load())
    }

    func testUnmatchedDiscoverDetailRatesAndUpdatesOnlyTheDirectWatchlistThenRetires() async throws {
        let server = try LoopbackHTTPServer { _ in .json(#"{"Items":[],"TotalRecordCount":0}"#) }
        addTeardownBlock { await server.stop() }
        let fixture = try await Fixture(serverURL: server.start())
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let path = "/sync/state/movie/tmdb"
        fixture.lists.stub(pathSuffix: path, json: #"{"type":"movie","provider":"tmdb","items":[{"id":24,"watchlist":false}]}"#)
        fixture.lists.stub(pathSuffix: "/sync/ratings", json: #"{"updated":{"movies":1}}"#)
        fixture.lists.stub(pathSuffix: "/tmdb/movie/24", json: #"{"id":24,"ratings":[{"source":"imdb","value":7.3}]}"#)
        fixture.lists.stub(pathSuffix: "/watchlist/items/add", json: #"{"added":1}"#)
        fixture.lists.stub(pathSuffix: "/watchlist/items/remove", json: #"{"removed":1}"#)
        let session = try await fixture.connectedListsSession()
        defer { fixture.close(session) }
        let service = try XCTUnwrap(session.library?.activeMDBList)
        service.setTrackingEnabled(false)
        let library = try XCTUnwrap(session.library)
        let configuration = MacDiscovery.Configuration(connections: InMemorySeerAccountConnectionStore()) {
            SeerService(connectionStore: InMemorySeerConnectionStore(), http: SeerRecordingHTTPClient())
        }
        library.viewer.discovery = MacDiscovery(session: session, root: library, profile: try XCTUnwrap(session.activeProfile),
                                                configuration: configuration)
        let scope = try XCTUnwrap(library.searchDiscovery?.audience)
        let movie = MediaItem(id: "seer:movie:24", title: "Orbit", kind: .movie, providerIDs: ["Tmdb": "24"],
                              locallyValidatedPlayableSource: false)
        let host = NSHostingView(rootView: MacDiscoverDestination(library: library, route: .init(scope: scope, content: .title(movie)))
            .background { MacPageBackground() }.modifier(MacTitleActions()).environment(session)
            .environment(\.locale, Locale(identifier: "en_US")))
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        _ = try await renderedPoint("7.3", in: host)
        let rating = try await renderedPoint("Rate", in: host)
        try await choose("8.5 / 10") { try click(window, at: rating) }
        for action in ["Add to MDBList watchlist", "Remove from MDBList watchlist"] {
            let point = try await renderedPoint("8.5", in: host)
            let changed = expectation(forNotification: .mdbListCatalogDidChange, object: nil)
            try await choose(action) { try click(window, at: point) }
            await fulfillment(of: [changed], timeout: 3)
        }
        _ = try await renderedPoint("8.5", in: host, capture: "Mac-Discover-Ratings")
        let calls = fixture.lists.sentPaths.filter { $0 != "/user" }
        XCTAssertEqual(calls.prefix(2).sorted(), [path, "/tmdb/movie/24"])
        XCTAssertEqual(Array(calls.dropFirst(2)), ["/sync/ratings", "/watchlist/items/add", "/watchlist/items/remove"])
        XCTAssertFalse(service.isWatchlistEnabled)
        XCTAssertFalse(service.isTrackingEnabled)
        session.addProfile(named: "Second")
        _ = try await renderedPoint("Discover unavailable", in: host)
        XCTAssertFalse(service.permitsTracking())
    }

    func testSeriesDetailOffersMDBListWithoutPlaybackOptionsAndRemovesTheShowRating() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let path = "/sync/state/show/tmdb"
        fixture.lists.stub(pathSuffix: path, json: #"{"type":"show","provider":"tmdb","items":[{"id":77,"rating_precise":7.5}]}"#)
        fixture.lists.stub(pathSuffix: "/tmdb/show/77", json: #"{"id":77,"ratings":[]}"#)
        fixture.lists.stub(pathSuffix: "/sync/ratings/remove", json: #"{"removed":{"shows":1}}"#)
        let session = try await fixture.connectedListsSession()
        defer { fixture.close(session) }
        let library = try XCTUnwrap(session.library)
        library.home.setEnabled(false, for: "\(library.account.id):hidden")
        let show = MediaItem(id: "series", title: "Orbit", kind: .series, providerIDs: ["Tmdb": "77"],
                             locallyValidatedPlayableSource: false)
        let host = NSHostingView(rootView: MacDetail(library: library, item: show)
            .background { MacPageBackground() }.modifier(MacTitleActions())
            .environment(\.accessibilityEnabled, true)
            .environment(session).environment(\.locale, Locale(identifier: "en_US")))
        let window = offscreenWindow(size: .init(width: 1080, height: 720))
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        func ratingMenu(_ title: String) async throws -> CGPoint {
            let deadline = ContinuousClock.now + .seconds(4)
            repeat {
                let point = try await detailMorePoint(in: host)
                var ready = false
                try await inspectMenu(open: { try click(window, at: point) }) { menu in
                    ready = menu.item(withTitle: title)?.isEnabled == true
                }
                if ready { return point }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            XCTFail("Missing enabled rating menu: \(title)")
            throw AppError.notFound
        }
        let point = try await ratingMenu("7.5")
        try await choose("Remove rating", in: "7.5") { try click(window, at: point) }
        _ = try await ratingMenu("Rate")
        XCTAssertEqual(fixture.lists.sentPaths.filter { $0.hasPrefix("/sync/") }, [path, "/sync/ratings/remove"])
    }

    @MainActor
    private final class TransferHTTP: HTTPClient {
        private var watched: Bool
        private(set) var exports: [Data] = []
        private(set) var verifiedExport = false

        init(watched: Bool) { self.watched = watched }

        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            let json: String
            switch (endpoint.method, endpoint.path) {
            case (.get, "/user"): json = #"{"username":"Fixture"}"#
            case (.get, "/sync/last_activities"): json = #"{"server_time":"2026-12-12T00:00:00Z"}"#
            case (.get, "/sync/playback"), (.get, "/sync/now-playing"): json = "[]"
            case (.get, "/sync/watched"):
                let movies = watched ? #"[{"movie":{"ids":{"tmdb":24}},"watched_at":"2025-01-01T12:00:00Z"}]"# : "[]"
                json = #"{"movies":\#(movies),"episodes":[],"pagination":{}}"#
            case (.post, "/sync/state/movie/tmdb"):
                if !exports.isEmpty { verifiedExport = true }
                json = #"{"type":"movie","provider":"tmdb","items":[{"id":24,"watched":\#(watched),"last_watched_at":"2025-01-01T12:00:00Z"}]}"#
            case (.post, "/sync/watched"):
                exports.append(try XCTUnwrap(endpoint.body))
                watched = true
                json = #"{"plays":[{"type":"movie","added":true}]}"#
            default:
                XCTFail("Unexpected MDBList transfer request: \(endpoint.path)")
                throw AppError.invalidResponse
            }
            return (Data(json.utf8), try XCTUnwrap(HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
    }

    func testConfirmedMDBListImportWritesOnlyTheReviewedServerMovie() async throws {
        try await exerciseTransfer(.importHistory)
    }

    func testConfirmedMDBListExportPreservesTheWatchDateAndReadsBackTheMovie() async throws {
        try await exerciseTransfer(.exportHistory)
    }

    func testChangingViewerRevokesPendingMDBListImportConfirmation() async throws {
        try await exerciseTransfer(.importHistory, switchViewer: true)
    }

    func testChangingViewerRevokesPendingMDBListExportConfirmation() async throws {
        try await exerciseTransfer(.exportHistory, switchViewer: true)
    }

    private enum Transfer { case importHistory, exportHistory }

    private func mountTransfers(_ runtime: MacTrackerRuntime) -> NSWindow {
        runtime.services.mdbList.setTrackingEnabled(true)
        runtime.identityIndex.identitySnapshotStore.update(IdentityIndexSnapshot(byIdentity: [
            .external(source: "tmdb", value: "24"): runtime.accounts.map {
                .init(accountID: $0.id, itemID: "film", providerKind: $0.server.provider, kind: .movie)
            }
        ]))
        let window = offscreenWindow(size: .init(width: 640, height: 960))
        window.contentView = NSHostingView(rootView: MacTrackerSettings(runtime: runtime, selected: .constant(.mdbList))
            .formStyle(.grouped).environment(\.locale, Locale(identifier: "en_US")))
        window.orderFront(nil)
        return window
    }

    private func exerciseTransfer(_ direction: Transfer, switchViewer: Bool = false) async throws {
        let export = direction == .exportHistory
        let played = Mutex(export)
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            switch (request.method, path) {
            case ("GET", "/Users/viewer/Views"):
                return .json(#"{"Items":[{"Id":"films","Name":"Films","Type":"CollectionFolder","CollectionType":"movies"}]}"#)
            case ("GET", "/Users/viewer/Items"):
                guard request.target.contains("Ids=film") || request.target.contains("ParentId=films") else {
                    return .json(#"{"Items":[],"TotalRecordCount":0}"#)
                }
                if request.target.contains("StartIndex=1") { return .json(#"{"Items":[],"TotalRecordCount":1}"#) }
                let state = played.withLock { $0 }
                    ? #"{"Played":true,"PlayCount":1,"LastPlayedDate":"2025-01-01T12:00:00Z"}"#
                    : #"{"Played":false,"PlayCount":0}"#
                return .json(#"{"Items":[{"Id":"film","Name":"Orbit","Type":"Movie","ProviderIds":{"Tmdb":"24"},"UserData":\#(state)}],"TotalRecordCount":1}"#)
            case ("POST", "/Users/viewer/PlayedItems/film"):
                played.withLock { $0 = true }
                return .init(status: 204)
            default: return .init(status: 404)
            }
        }
        addTeardownBlock { await server.stop() }
        let tracker = TransferHTTP(watched: !export)
        let fixture = try Fixture(serverURL: await server.start(), transferHTTP: tracker)
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let session = try await fixture.connectedListsSession()
        defer { fixture.close(session) }
        let runtime = try XCTUnwrap(session.trackers)
        let window = mountTransfers(runtime)
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        try await press(export ? "Export server history" : "Compare watch history", in: host)
        try await waitForSheet(window, open: true)
        let sheet = try XCTUnwrap(window.attachedSheet)
        let content = try XCTUnwrap(sheet.contentView)
        if export {
            let account = try await renderedPoint("Choose a server user", in: content)
            try await choose("Cinema · Viewer") { try click(sheet, at: account) }
            let library = try await renderedPoint("Choose a library", in: content)
            try await choose("Films") { try click(sheet, at: library) }
            try await press("Preview export", in: content)
        }
        try await press(export ? "Export this title" : "Mark watched", in: content)
        try await press("Review 1 selected", in: content)
        try await waitForSheet(sheet, open: true)
        try XCTUnwrap(sheet.attachedSheet).cancelOperation(nil)
        try await waitForSheet(sheet, open: false)
        let previewRequests = await server.requests
        XCTAssertTrue(previewRequests.allSatisfy { $0.method == "GET" })
        XCTAssertEqual(played.withLock { $0 }, export)
        XCTAssertTrue(tracker.exports.isEmpty)
        try await press("Review 1 selected", in: content)
        try await waitForSheet(sheet, open: true)
        let confirmation = try XCTUnwrap(sheet.attachedSheet?.contentView)
        let title = export ? "Export selected titles" : "Apply selected changes"
        func findButton(in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == title { return button }
            return view.subviews.lazy.compactMap { findButton(in: $0) }.first
        }
        let button = try XCTUnwrap(findButton(in: confirmation))
        if switchViewer { session.addProfile(named: "Second") }
        button.performClick(nil)
        if switchViewer {
            try await waitForSheet(window, open: false)
            XCTAssertFalse(runtime.authorized)
            await runtime.reconciler.drainAndWait()
            let requests = await server.requests
            XCTAssertTrue(requests.allSatisfy { $0.method == "GET" })
            XCTAssertEqual(played.withLock { $0 }, export)
            XCTAssertTrue(tracker.exports.isEmpty)
            return
        }
        _ = try await renderedPoint(export ? "Confirmed on MDBList" : "Confirmed on server", in: content)
        let writes = await server.requests.filter { $0.method != "GET" }
        XCTAssertEqual(writes.map(\.target), export ? [] : ["/Users/viewer/PlayedItems/film"])
        XCTAssertTrue(played.withLock { $0 })
        XCTAssertEqual(tracker.exports.count, export ? 1 : 0)
        if export {
            XCTAssertTrue(tracker.verifiedExport)
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(tracker.exports.first)) as? [String: Any]
            let movies = try XCTUnwrap(body?["movies"] as? [[String: Any]])
            XCTAssertEqual(movies.count, 1)
            XCTAssertEqual(movies.first?["ids"] as? [String: Int], ["tmdb": 24])
            XCTAssertEqual(movies.first?["watched_at"] as? String, "2025-01-01T12:00:00.000Z")
        }
    }

    func testMDBListTransferSheetsReadOnlyUntilReviewAndCloseOnViewerChange() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        fixture.lists.stub(pathSuffix: "/sync/last_activities", json: #"{"server_time":"2026-12-12T00:00:00Z"}"#)
        fixture.lists.stub(pathSuffix: "/sync/watched", json: #"{"movies":[],"episodes":[],"pagination":{"total":0}}"#)
        fixture.lists.stub(pathSuffix: "/sync/playback", json: "[]")
        let session = try await fixture.connectedListsSession()
        defer { fixture.close(session) }
        let window = mountTransfers(try XCTUnwrap(session.trackers))
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        try await press("Compare watch history", in: host)
        try await waitForSheet(window, open: true)
        let comparison = try XCTUnwrap(window.attachedSheet?.contentView)
        _ = try await renderedPoint("No tracker records to compare", in: comparison)
        try await press("Done", in: comparison)
        try await waitForSheet(window, open: false)
        try await press("Export server history", in: host)
        try await waitForSheet(window, open: true)
        let export = try XCTUnwrap(window.attachedSheet?.contentView)
        _ = try await renderedPoint("Choose a server user", in: export)
        session.addProfile(named: "Second")
        try await waitForSheet(window, open: false)
        XCTAssertTrue(fixture.lists.sentMethods.allSatisfy { $0 == .get })
    }

    func testSignedOutMDBListPickerSavesAPublicRowAndRetiresItOnProfileSwitch() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        fixture.enablesLists = true
        let path = "/lists/viewer/weekend-films"
        fixture.lists.stub(pathSuffix: path + "/json", json: #"[{"mediatype":"movie","title":"Orbit","id":24}]"#)
        let session = try fixture.session()
        defer { fixture.close(session) }
        let root = try XCTUnwrap(session.library)
        let service = try XCTUnwrap(root.activeMDBList)
        let picked = expectation(description: "Public link selected")
        var selected = [HomeContentSource]()
        let host = NSHostingView(rootView: MacCustomRowSources(library: root, sources: Binding(
            get: { selected }, set: { selected = $0; picked.fulfill() }
        )).environment(session).environment(\.locale, Locale(identifier: "en_US")))
        let window = offscreenWindow(size: .init(width: 600, height: 720))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try await press("MDBList", in: host)
        _ = try await renderedPoint("Use link", in: host)
        func inputs(_ view: NSView) -> [NSTextField] {
            if let field = view as? NSTextField, field.isEditable { return [field] }
            return view.subviews.flatMap(inputs)
        }
        let fields = inputs(host)
        XCTAssertEqual(fields.count, 1, "No account filter or public search when disconnected")
        let field = try XCTUnwrap(fields.first)
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("https://mdblist.com" + path, replacementRange: editor.selectedRange())
        try await press("Use link", in: host)
        await fulfillment(of: [picked], timeout: 4)
        let source = try XCTUnwrap(selected.first)
        XCTAssertEqual(source.title, "Weekend Films")
        let publicPath = try XCTUnwrap(MDBListPublicPath(rawValue: "viewer/weekend-films"))
        XCTAssertEqual(source.mdbList?.id, .publicLink(publicPath, listID: nil))
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Users/viewer/Items", json: #"{"Items":[],"TotalRecordCount":0}"#)
        let library = try MacLibrary(account: root.account, store: fixture.store, http: http, viewer: root.viewer)
        defer { library.deactivate() }
        var draft = MacCustomRowDraft(library: library, section: nil)
        draft.section.sources = [.init(mdbList: .init(id: 24, title: "Private"))]
        XCTAssertFalse(draft.canSave)
        draft.section.sources = selected
        try draft.save()
        let pager = try library.customRowPager(for: draft.section)
        let page = try await pager.loadNext(limit: 6)
        XCTAssertEqual(page.items.map(\.title), ["Orbit"])
        XCTAssertFalse(try XCTUnwrap(page.items.first).locallyValidatedPlayableSource)
        XCTAssertEqual(fixture.lists.sentPaths, [path + "/json"])
        XCTAssertNil(fixture.lists.sentHeaders.first?["Authorization"])
        XCTAssertNil(service.connectionID)
        XCTAssertFalse(service.isTrackingEnabled || service.isWatchlistEnabled)
        session.addProfile(named: "Other")
        XCTAssertNil(library.activeMDBList)
        do {
            _ = try await pager.loadNext(limit: 6)
            XCTFail("A public feed must not publish into the next viewer")
        } catch is CancellationError {}
    }

    func testMountedHomeRefreshesAnOverdueMDBListOnceWhenItBecomesVisible() async throws {
        let server = try LoopbackHTTPServer { _ in .json(#"{"Items":[],"TotalRecordCount":0}"#) }
        addTeardownBlock { await server.stop() }
        let fixture = try Fixture(serverURL: await server.start())
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let path = "/lists/24/items"
        fixture.lists.stubSequence(pathSuffix: path, jsons: [
            "[]", #"[{"mediatype":"movie","title":"Orbit","id":24}]"#
        ])
        let session = try await fixture.connectedListsSession()
        defer { fixture.close(session) }
        let library = try XCTUnwrap(session.library)
        library.loaded = true
        library.hero.settings.isEnabled = false
        library.viewer.cards.captions.setOverride(.show, for: .home)
        var draft = MacCustomRowDraft(library: library, section: nil)
        draft.section.sources = [.init(mdbList: .init(id: 24, title: "Weekend"))]
        try draft.save()
        let choices = MacHome.choices(for: library)
        let row = draft.section.rowID
        library.home.applyRows(.init(enabled: [row], disabled: choices.map(\.id).filter { $0 != row }), choices: choices)
        let revision = library.revision
        let first = library.feeds.mdbListRevision
        library.feeds.noteMDBListLoad(now: .distantPast)

        func home(_ phase: ScenePhase) -> some View {
            NavigationStack {
                MacHome(library: library, openDetails: { _ in }, openLibrary: { _ in })
            }
            .environment(session).macAppearance(session.appearance)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.scenePhase, phase)
        }
        let host = NSHostingView(rootView: home(.inactive))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try await rendered("No titles in this row", in: host)
        XCTAssertEqual(library.feeds.mdbListRevision, first)
        // Expire the page without posting the manual refresh notification.
        let client = try XCTUnwrap(library.activeMDBList?.client)
        try await client.refreshLists()
        host.rootView = home(.active)
        try await rendered("Orbit", in: host)
        let refreshed = library.feeds.mdbListRevision
        XCTAssertNotEqual(refreshed, first)
        let next = try XCTUnwrap(library.feeds.nextMDBListRefresh)
        XCTAssertGreaterThan(next, Date())
        host.rootView = home(.inactive)
        try await rendered("Orbit", in: host)
        host.rootView = home(.active)
        try await rendered("Orbit", in: host)
        XCTAssertEqual(library.feeds.nextMDBListRefresh, next)
        XCTAssertEqual(library.feeds.mdbListRevision, refreshed)
        XCTAssertEqual(library.revision, revision)
        XCTAssertEqual(fixture.lists.sentPaths.filter { $0 == path }.count, 2)
    }

    func testMDBListDeadlineOnlyRetiresListRowsAndDoesNotSlideOnWarmLoads() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let session = try await fixture.connectedListsSession()
        defer { fixture.close(session) }
        let library = try XCTUnwrap(session.library)
        let list = CollectionSection(sources: [.init(mdbList: .init(id: 24, title: "Weekend"))])
        let recent = CollectionSection(sources: [.init(home: .recentlyAdded)])
        let listKey = MacCustomRowRequest(library: library, section: list)
        let recentKey = MacCustomRowRequest(library: library, section: recent)
        let pager = try library.customRowPager(for: list)
        let start = Date(timeIntervalSince1970: 100)
        let deadline = start.addingTimeInterval(43_200)
        library.feeds.noteMDBListLoad(now: start)
        library.feeds.noteMDBListLoad(now: deadline.addingTimeInterval(-1))
        library.feeds.refreshMDBListsIfDue(at: deadline, now: deadline.addingTimeInterval(-1))
        XCTAssertEqual(library.feeds.nextMDBListRefresh, deadline)
        XCTAssertEqual(MacCustomRowRequest(library: library, section: list), listKey)
        library.feeds.refreshMDBListsIfDue(at: deadline, now: deadline)
        let refreshed = MacCustomRowRequest(library: library, section: list)
        XCTAssertNotEqual(refreshed, listKey)
        XCTAssertEqual(MacCustomRowRequest(library: library, section: recent), recentKey)
        library.feeds.refreshMDBListsIfDue(at: deadline, now: deadline)
        XCTAssertEqual(MacCustomRowRequest(library: library, section: list), refreshed)
        do {
            _ = try await pager.loadNext(limit: 6)
            XCTFail("The pre-refresh traversal must not publish late results")
        } catch is CancellationError {}
    }

    func testDisconnectKeepsOnlyThePublicMDBListSourceAndRetiresTheAuthenticatedPage() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        fixture.lists.stub(pathSuffix: "/lists/24/items", json: #"[{"mediatype":"movie","title":"Account","id":1}]"#)
        fixture.lists.stub(pathSuffix: "/lists/viewer/films/json", json: #"[{"mediatype":"movie","title":"Public","id":2}]"#)
        let session = try await fixture.connectedListsSession()
        defer { fixture.close(session) }
        let owner = try XCTUnwrap(session.library)
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Users/viewer/Items", json: #"{"Items":[],"TotalRecordCount":0}"#)
        let library = try MacLibrary(account: owner.account, store: fixture.store, http: http, viewer: owner.viewer)
        defer { library.deactivate() }
        let path = try XCTUnwrap(MDBListPublicPath(rawValue: "viewer/films"))
        let link = HomeContentSource(mdbList: .init(id: .publicLink(path, listID: 24), title: "Films"))
        let section = CollectionSection(sources: [link])
        let before = MacCustomRowRequest(library: library, section: section)
        let pager = try library.customRowPager(for: section)
        let connected = try await pager.loadNext(limit: 6)
        XCTAssertEqual(connected.items.map(\.title), ["Account"])
        try fixture.listTokens.clear()
        await session.trackers?.services.refresh(.mdbList)
        XCTAssertNotEqual(before, MacCustomRowRequest(library: library, section: section))
        do {
            _ = try await pager.loadNext(limit: 6)
            XCTFail("The account page survived disconnect")
        } catch is CancellationError {}
        let disconnected = try await library.customRowPage(for: section, limit: 6)
        XCTAssertEqual(disconnected.items.map(\.title), ["Public"])
        XCTAssertNil(fixture.lists.sentHeaders.last?["Authorization"])
        let accountOnly = HomeContentSource(mdbList: .init(id: 24, title: "Films"))
        XCTAssertEqual(library.customRowSources(for: .init(sources: [link, accountOnly])), [link])
    }

    func testMountedMDBListSourcePickerAndRefreshUseTheConnectedAccountWithoutWatchlistSync() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        fixture.lists.stub(pathSuffix: "/lists/user", json: #"[{"id":24,"name":"Weekend"}]"#)
        fixture.lists.stub(pathSuffix: "/lists/liked", json: #"{"lists":[],"pagination":{"offset":0,"has_more":false}}"#)
        fixture.lists.stubSequence(pathSuffix: "/lists/24/items", jsons: [
            #"[{"mediatype":"movie","title":"Orbit","id":24}]"#,
            #"[{"mediatype":"movie","title":"Landing","id":25}]"#
        ])
        let session = try await fixture.connectedListsSession()
        defer { fixture.close(session) }
        let runtime = try XCTUnwrap(session.trackers)
        let library = try XCTUnwrap(session.library)
        let service = runtime.services.mdbList
        service.setTrackingEnabled(false)
        let client = try XCTUnwrap(service.client)
        var selected = [HomeContentSource]()
        let picker = NSHostingView(rootView: MacCustomRowSources(library: library, sources: Binding(
            get: { selected }, set: { selected = $0 }
        )).environment(session).environment(\.locale, Locale(identifier: "en_US")))
        let window = offscreenWindow(size: .init(width: 600, height: 880))
        window.contentView = picker
        window.orderFront(nil)
        defer { window.close() }
        try await press("MDBList", in: picker)
        try await press("Weekend", in: picker)
        XCTAssertEqual(selected.compactMap(\.mdbList).map(\.id), [.list(24)])
        XCTAssertTrue(try XCTUnwrap(selected.first).includesUnavailableTitles)
        let original = try await client.listItems(id: 24, offset: 0, limit: 6)
        XCTAssertEqual(original.items.map(\.title), ["Orbit"])
        let account = NSHostingView(rootView: MacTrackerSettings(runtime: runtime, selected: .constant(.mdbList))
            .formStyle(.grouped).environment(\.locale, Locale(identifier: "en_US")))
        window.contentView = account
        let refreshed = expectation(forNotification: .mdbListCatalogDidChange, object: nil)
        try await press("Refresh lists", in: account)
        await fulfillment(of: [refreshed], timeout: 4)
        let updated = try await client.listItems(id: 24, offset: 0, limit: 6)
        XCTAssertEqual(updated.items.map(\.title), ["Landing"])
        XCTAssertFalse(service.isTrackingEnabled)
        XCTAssertFalse(service.isWatchlistEnabled)
    }

    func testMDBListHistoryAndWatchlistAreIndependentAndRowsRetireWithTheViewer() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        fixture.lists.stub(pathSuffix: "/lists/24/items", json: #"[{"mediatype":"movie","title":"Orbit","id":24}]"#)
        let session = try await fixture.connectedListsSession()
        defer { fixture.close(session) }
        let runtime = try XCTUnwrap(session.trackers)
        let service = runtime.services.mdbList
        XCTAssertTrue(runtime.services.historyReaders.contains { $0.historySyncTrackerID == "mdblist" })
        service.setTrackingEnabled(true)
        XCTAssertNotNil(service.historyActivationID)
        let makeExport = try XCTUnwrap(service.makeHistoryExport)
        let export = try makeExport()
        XCTAssertEqual(export.source.accounts.map(\.id), runtime.accounts.map(\.id))
        XCTAssertFalse(export.hasCompared)
        XCTAssertTrue(export.outcomes.isEmpty)
        XCTAssertNil(service.watchlistDestination)
        XCTAssertFalse(runtime.services.playbackTargets(namespace: service.namespace).isEmpty)
        service.setWatchlistEnabled(true)
        let destination = try XCTUnwrap(service.watchlistDestination)
        XCTAssertTrue(runtime.services.destinations.contains { $0.id == destination.id })
        service.setTrackingEnabled(false)
        XCTAssertNil(service.historyActivationID)
        XCTAssertThrowsError(try makeExport())
        XCTAssertNotNil(service.watchlistDestination)
        service.setWatchlistEnabled(false)
        XCTAssertFalse(runtime.services.destinations.contains { $0.id == destination.id })

        let owner = try XCTUnwrap(session.library)
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Users/viewer/Items", json: #"{"Items":[],"TotalRecordCount":0}"#)
        let library = try MacLibrary(account: owner.account, store: fixture.store, http: http, viewer: owner.viewer)
        defer { library.deactivate() }
        let source = HomeContentSource(mdbList: .init(id: 24, title: "Weekend"))
        var draft = MacCustomRowDraft(library: library, section: nil)
        draft.section.sources = [source]
        try draft.save()
        let pager = try library.customRowPager(for: draft.section)
        let page = try await pager.loadNext(limit: 6)
        XCTAssertEqual(page.items.map(\.title), ["Orbit"])
        XCTAssertFalse(try XCTUnwrap(page.items.first).locallyValidatedPlayableSource)
        draft.section.sources[0].includesUnavailableTitles = false
        let local = try await library.customRowPage(for: draft.section, limit: 6)
        XCTAssertTrue(local.items.isEmpty)
        let originalGrant = try XCTUnwrap(fixture.listTokens.load())
        try fixture.listTokens.save(.init(accessToken: "replacement", refreshToken: "replacement", expiresAt: .distantFuture,
                                          accountIdentity: "replacement-viewer", clientID: "fixture"))
        do {
            _ = try await pager.loadNext(limit: 6)
            XCTFail("A cached page survived a change of grant before status refresh")
        } catch is CancellationError {}
        try fixture.listTokens.save(originalGrant)
        session.addProfile(named: "Second")
        XCTAssertFalse(service.permitsTracking())
        XCTAssertThrowsError(try export.source.requireCurrent())
        XCTAssertNil(library.activeMDBList)
        do {
            _ = try await pager.loadNext(limit: 6)
            XCTFail("The old viewer's list remained available")
        } catch is CancellationError {}
    }

    func testTraktQRCodePrefillsThePublicCodeThroughSignIn() async throws {
        try await verifyTrackerDeviceLink(page: .trakt, button: "Connect Trakt", address: "https://auth.trakt.tv/activate",
                                          expected: "https://auth.trakt.tv/activate?user_code=EXAMPLE1")
    }

    func testWeTrakrQRCodeUsesItsOwnCodeParameter() async throws {
        try await verifyTrackerDeviceLink(page: .wetrakr, button: "Connect WeTrakr", address: "https://wetrakr.com/activate",
                                          expected: "https://wetrakr.com/activate?code=EXAMPLE1")
    }

    private func verifyTrackerDeviceLink(page: SettingsSearchPage, button: String, address: String, expected: String) async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        try fixture.traktTokens.clear()
        fixture.http.stub(pathSuffix: "/oauth/device/code", json: """
            {"device_code":"poll-only","user_code":"EXAMPLE1","verification_url":"\(address)",
             "expires_in":600,"interval":60}
            """)
        let session = try fixture.session()
        defer { fixture.close(session) }
        let runtime = try XCTUnwrap(session.trackers)
        let host = NSHostingView(rootView: MacTrackerSettings(runtime: runtime, selected: .constant(page))
            .formStyle(.grouped).environment(\.locale, Locale(identifier: "en_US")))
        let panel = offscreenWindow(size: .init(width: 560, height: 580))
        panel.contentView = host
        panel.orderFront(nil)
        defer { panel.close() }
        try await press(button, in: host)
        try await verifyApprovalCode(in: host, expected: expected, name: "\(page.rawValue) device code")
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
        let host = NSHostingView(rootView: MacTrackerSettings(runtime: runtime, selected: .constant(.simkl))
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

    func testMovieUnwatchUsesCurrentViewerOnceAcrossMacMenus() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        PlaybackSettingsStore(defaults: fixture.defaults).save(.init(trackerOnlyWatchHistory: true))
        let session = try fixture.session()
        defer { fixture.close(session) }
        let owner = try XCTUnwrap(session.library)
        let history = owner.playback.trackerWatchHistory
        XCTAssertTrue(history.enabled)
        let watch = try TrackerHistoryObservation(recordID: "watched/42", kind: .movie,
            identities: [.external(source: "tmdb", value: "123")], fact: .watched(at: Date()))
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "fixture",
                                              observations: [watch], expectedCount: 1)])
        let item = history.project(MediaItem(id: "film", title: "Film", kind: .movie,
            providerIDs: ["Tmdb": "123"], sourceAccountID: owner.account.id))
        let menu = try XCTUnwrap(MacProviderActionTarget(item: item, root: owner, session: session) { true })
        let row = try XCTUnwrap(MacContinueWatchingTarget(item: item, root: owner) { true })
        let extra = try XCTUnwrap(MacProviderActionTarget(item: item, root: owner, context: .init(isWatchHistoryRow: true)) { true })
        XCTAssertFalse(menu.actions.contains(.markUnwatched))
        var removed: [TrackerHistoryObservation] = []
        history.prepareUnwatch = { selection, validate in
            {
                try validate()
                removed += selection.flatMap { $0.watches["trakt"] ?? [] }
            }
        }
        XCTAssertTrue(menu.actions.contains(.markUnwatched))
        XCTAssertTrue(row.actions.contains(.markUnwatched))
        XCTAssertFalse(extra.actions.contains(.markUnwatched))
        try await menu.perform(.markUnwatched) { true }
        XCTAssertEqual(removed, [watch])
        session.addProfile(named: "Other")
        XCTAssertFalse(menu.actions.contains(.markUnwatched))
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

    func testStopRetainsLastMeasuredClockAndDeliversCompletionOnce() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let session = try fixture.session()
        defer { fixture.close(session) }
        let (runtime, report) = try await fixture.videoReporter(in: session)
        let item = MediaItem(id: "film", title: "Fixture", kind: .movie, runtime: 300, providerIDs: ["Tmdb": "123"])
        let request = MacPlaybackRequest.video(.init(item: item, streamURL: fixture.login.server.baseURL))
        var progress = PlaybackProgress(itemID: item.id, playSessionID: nil, positionSeconds: 20, isPaused: false, durationSeconds: 200)
        report(request, progress, .start)
        progress.positionSeconds = 50
        progress.durationSeconds = 100
        report(request, progress, .pause)
        progress.positionSeconds = 90
        progress.durationSeconds = 0
        report(request, progress, .stop)
        report(request, progress, .stop)
        report(request, progress, .unpause)
        await runtime.reports?.value

        let receipts = await runtime.reconciler.snapshot().trackerPlayback
        XCTAssertEqual(receipts.count, 1)
        let sample = try XCTUnwrap(receipts.first?.sample)
        XCTAssertTrue(sample.isFinal && sample.isComplete)
        XCTAssertEqual(sample.duration, 100)
        XCTAssertEqual(sample.position, 90)
        XCTAssertEqual(fixture.http.sentPaths.filter { $0.hasPrefix("/scrobble/") },
                       ["/scrobble/start", "/scrobble/pause", "/scrobble/stop"])
        XCTAssertEqual(try fixture.traktProgress("/scrobble/start"), 10)
        XCTAssertEqual(try fixture.traktProgress("/scrobble/pause"), 50)
        XCTAssertEqual(try fixture.traktProgress("/scrobble/stop"), 100)
    }

    func testMetadataSupportsOrdinaryPercentButNeverSuppliesClockEvidence() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let session = try fixture.session()
        defer { fixture.close(session) }
        let (runtime, report) = try await fixture.videoReporter(in: session)
        let item = MediaItem(id: "film", title: "Fixture", kind: .movie, runtime: 200, providerIDs: ["Tmdb": "123"])
        let request = MacPlaybackRequest.video(.init(item: item, streamURL: fixture.login.server.baseURL))
        var progress = PlaybackProgress(itemID: item.id, playSessionID: nil, positionSeconds: 0, isPaused: false)
        report(request, progress, .start)
        progress.positionSeconds = 30
        progress.durationSeconds = .nan
        report(request, progress, .progress)
        progress.positionSeconds = 80
        progress.durationSeconds = nil
        report(request, progress, .stop)
        await runtime.reports?.value

        let receipts = await runtime.reconciler.snapshot().trackerPlayback
        XCTAssertTrue(receipts.isEmpty)
        XCTAssertEqual(try fixture.traktProgress("/scrobble/stop"), 40)
    }

    func testRejectsMismatchedMediaAndInvalidClocksBeforeTheyCanChangeTheViewing() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let session = try fixture.session()
        defer { fixture.close(session) }
        let (runtime, report) = try await fixture.videoReporter(in: session)
        let item = MediaItem(id: "film", title: "Fixture", kind: .movie, providerIDs: ["Tmdb": "123"])
        let video = PlaybackRequest(item: item, streamURL: fixture.login.server.baseURL, playSessionID: "viewing")
        var progress = PlaybackProgress(itemID: item.id, playSessionID: video.playSessionID, positionSeconds: 20,
                                        isPaused: false, durationSeconds: 100)
        let owner = try XCTUnwrap(session.library)
        let detached = try MacLibrary(account: owner.account, store: fixture.store, http: StubHTTPClient(), viewer: owner.viewer)
        defer { detached.deactivate() }
        XCTAssertTrue(detached.authorized)
        runtime.reporter(for: detached)(.video(video), progress, .start)
        var foreign = video
        foreign.item = item.taggingSource("another-account")
        report(.video(foreign), progress, .start)
        var suppressed = video
        suppressed.suppressOrdinaryWatchReporting = true
        report(.video(suppressed), progress, .start)
        report(.video(video), progress, .stop)
        XCTAssertNil(runtime.reports)

        report(.video(video), progress, .start)
        var wrong = progress
        wrong.durationSeconds = 10
        wrong.itemID = "other"
        report(.video(video), wrong, .stop)
        var other = video
        other.item = MediaItem(id: wrong.itemID, title: "Other", kind: .movie, providerIDs: ["Tmdb": "456"])
        report(.video(other), wrong, .start)
        report(.video(other), wrong, .stop)
        wrong.itemID = item.id
        wrong.playSessionID = "replacement"
        report(.video(video), wrong, .stop)
        other = video
        other.playSessionID = wrong.playSessionID
        report(.video(other), wrong, .stop)
        wrong.playSessionID = video.playSessionID
        other = video
        other.sourceMetadata = .init(sourceRevision: "replacement")
        report(.video(other), wrong, .stop)
        wrong.positionSeconds = .infinity
        report(.video(video), wrong, .progress)
        progress.durationSeconds = nil
        report(.video(video), progress, .stop)
        await runtime.reports?.value

        let receipts = await runtime.reconciler.snapshot().trackerPlayback
        XCTAssertEqual(receipts.map(\.sample.duration), [100])
        XCTAssertEqual(receipts.first?.sample.providerIDs, item.providerIDs)
        XCTAssertEqual(fixture.http.sentPaths.filter { $0.hasPrefix("/scrobble/") }, ["/scrobble/start", "/scrobble/stop"])
        XCTAssertEqual(try fixture.traktProgress("/scrobble/stop"), 20)
    }

    func testViewerSwitchRejectsQueuedAndLateStopWithRetainedDuration() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let session = try fixture.session()
        defer { fixture.close(session) }
        let (runtime, report) = try await fixture.videoReporter(in: session)
        let item = MediaItem(id: "film", title: "Fixture", kind: .movie, providerIDs: ["Tmdb": "123"])
        let request = MacPlaybackRequest.video(.init(item: item, streamURL: fixture.login.server.baseURL))
        var progress = PlaybackProgress(itemID: item.id, playSessionID: nil, positionSeconds: 0, isPaused: false, durationSeconds: 100)
        report(request, progress, .start)
        await runtime.reports?.value
        progress.positionSeconds = 95
        progress.durationSeconds = nil
        report(request, progress, .stop)
        session.addProfile(named: "Other")
        XCTAssertFalse(runtime.authorized)
        report(request, progress, .stop)
        await runtime.reports?.value

        let outbox = await runtime.reconciler.snapshot()
        XCTAssertTrue(outbox.trackerPlayback.isEmpty && outbox.pending.isEmpty)
        XCTAssertEqual(fixture.http.sentPaths.filter { $0.hasPrefix("/scrobble/") }, ["/scrobble/start"])
    }

    func testDownloadProgressFollowsTheServerViewerAndRejectsStaleMutations() async throws {
        let fixture = try Fixture()
        let session = try fixture.session()
        defer {
            fixture.close(session)
            fixture.defaults.removePersistentDomain(forName: fixture.suite)
        }
        let runtime = try XCTUnwrap(session.trackers)
        let owner = try XCTUnwrap(session.library)
        let downloads = try XCTUnwrap(owner.downloads)
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, runtime: 100,
                             providerIDs: ["Tmdb": "321"], sourceAccountID: owner.account.id)
        let record = DownloadedMediaRecord(
            identity: .sameItemID(item.id), sourceKind: .managedHTTP, status: .completed,
            managedHTTPSource: .init(provider: .jellyfin, accountID: owner.account.id, itemID: item.id),
            localFileName: "media.mp4", snapshot: .init(item: item, sourceUserID: owner.account.userID))
        _ = try await downloads.registry.beginDownload(record)
        let scope = runtime.watchMutationServerScope
        func mutation(_ position: Double) throws -> WatchMutation {
            try XCTUnwrap(WatchMutationFactory.playbackStop(
                item: item, position: position, watchedPercent: position, primaryAccountID: owner.account.id,
                additionalSources: [], crossServerSync: false, capturedAt: Date()
            ))
        }
        await downloads.apply(try mutation(42).bindingServerScope(scope))
        let first = await downloads.registry.record(forKey: record.identityKey)
        XCTAssertEqual(first?.snapshot.resumePosition, 42)
        var other = owner.account
        other.userID = "different"
        let otherScope = WatchMutationServerScope(profile: runtime.historyProfile, accounts: [other])
        await downloads.apply(try mutation(51).bindingServerScope(otherScope))
        runtime.playback.settings.trackerOnlyWatchHistory = true
        await downloads.apply(try mutation(62).bindingServerScope(scope))
        runtime.playback.settings.trackerOnlyWatchHistory = false
        let unchanged = await downloads.registry.record(forKey: record.identityKey)
        XCTAssertEqual(unchanged?.snapshot.resumePosition, 42)
        session.disconnect()
        await downloads.apply(try mutation(98).bindingServerScope(scope))
        let retired = await downloads.registry.record(forKey: record.identityKey)
        XCTAssertEqual(retired?.snapshot.resumePosition, 42)
        XCTAssertFalse(downloads.available)
    }

    func testDownloadedStopIsDurableOfflineAndDeliveredOnlyToTheOriginalViewer() async throws {
        let fixture = try Fixture()
        defer {
            OfflineMode.shared.setEnabled(false)
            fixture.defaults.removePersistentDomain(forName: fixture.suite)
        }
        let session = try fixture.session()
        let owner = try XCTUnwrap(session.library)
        let runtime = try XCTUnwrap(session.trackers)
        runtime.playback.settings.trackerOnlyWatchHistory = true
        await runtime.services.refresh(.simkl)
        await runtime.services.refresh(.trakt)
        session.setOfflineMode(true)
        XCTAssertTrue(OfflineMode.shared.isEnabled)
        let item = MediaItem(id: "local", title: "Local", kind: .movie, providerIDs: ["Tmdb": "321"],
                             sourceAccountID: owner.account.id)
        let request = MacPlaybackRequest.video(.init(item: item, streamURL: URL(fileURLWithPath: "/fixture.mp4")))
        let progress = PlaybackProgress(itemID: item.id, playSessionID: nil, positionSeconds: 95,
                                        isPaused: false, durationSeconds: 100)
        let report = runtime.reporter(for: owner, downloaded: true)
        report(request, progress, .start)
        report(request, progress, .stop)
        await runtime.reports?.value
        let pending = await runtime.reconciler.snapshot().pending
        XCTAssertTrue(try XCTUnwrap(pending.first).targets.isEmpty)
        XCTAssertEqual(pending.first?.serverScope?.profileID, session.profileID)
        XCTAssertFalse(fixture.http.sentPaths.contains("/scrobble/stop"))
        XCTAssertFalse(fixture.simkl.sentPaths.contains("/scrobble/stop"))
        fixture.close(session)
        let restored = try fixture.session()
        defer { fixture.close(restored) }
        XCTAssertTrue(restored.offlineMode)
        restored.setOfflineMode(false)
        let current = try XCTUnwrap(restored.trackers)
        await current.reconciler.drainAndWait()
        let remaining = await current.reconciler.pendingCount
        XCTAssertEqual(remaining, 0)
        XCTAssertEqual(fixture.http.sentPaths.filter { $0 == "/scrobble/stop" }.count, 1)
        XCTAssertEqual(fixture.simkl.sentPaths.filter { $0 == "/scrobble/stop" }.count, 1)
        report(request, progress, .stop)
        await runtime.reports?.value
        XCTAssertEqual(fixture.http.sentPaths.filter { $0 == "/scrobble/stop" }.count, 1)
    }

    func testOfflineAutoplaySkipsOtherViewersMissingFilesAndDuplicateVersions() async throws {
        let fixture = try Fixture()
        let root = DownloadTestFactory.tempDirectory()
        let session = try fixture.session()
        defer {
            session.closePlayer()
            fixture.close(session)
            fixture.defaults.removePersistentDomain(forName: fixture.suite)
            try? FileManager.default.removeItem(at: root)
        }
        let owner = try XCTUnwrap(session.library)
        let storage = MacPlaybackTests.TemporaryStorage(root: root)
        let downloads = try MacDownloads(library: owner, profileID: session.profileID, store: fixture.state,
                                         storageOverride: storage, observer: StaticDownloadNetworkObserver())
        defer { downloads.retire() }
        let fixtureURL = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        func save(_ number: Int, version: String, user: String? = nil, present: Bool = true) async throws -> DownloadedMediaRecord {
            let item = MediaItem(id: "e\(number)", title: "Episode \(number)", kind: .episode, parentTitle: "Show",
                                 seasonNumber: number == 4 ? 2 : 1, episodeNumber: number, seriesID: "show",
                                 sourceAccountID: owner.account.id)
            let record = DownloadedMediaRecord(
                identity: .sameItemID(item.id), versionID: version, sourceKind: .managedHTTP, status: .completed,
                managedHTTPSource: .init(provider: .jellyfin, accountID: owner.account.id, itemID: item.id),
                localFileName: "media.mp4", snapshot: .init(item: item, sourceUserID: user ?? owner.account.userID))
            if present {
                let file = try storage.pinnedFileURL(for: record)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: fixtureURL, to: file)
            }
            return try await downloads.registry.beginDownload(record)
        }
        let first = try await save(1, version: "first")
        _ = try await save(1, version: "second")
        _ = try await save(2, version: "first", user: "other")
        _ = try await save(3, version: "first", present: false)
        _ = try await save(4, version: "first")
        owner.playback.settings.autoPlayNextEpisode = true
        await downloads.play(first, session: session)
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)
        session.finished(player)
        let deadline = ContinuousClock.now + .seconds(6)
        while session.player == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        guard case .video(let next) = session.player?.request else { return XCTFail("No next offline episode") }
        XCTAssertEqual(next.item.id, "e4")
        XCTAssertTrue(try XCTUnwrap(next.streamURL).isFileURL)
        XCTAssertEqual(session.player?.engine.volume, 0)
        session.closePlayer()
        downloads.retire()
        let stale = await downloads.next(after: next.item)
        XCTAssertNil(stale)
    }

    func testDownloadResumeUsesCurrentViewerTrackerProgressBeforeRewind() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let session = try fixture.session()
        defer { session.closePlayer(); fixture.close(session) }
        let owner = try XCTUnwrap(session.library)
        let account = owner.account
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(fixture.suite, isDirectory: true)
        let storage = MacPlaybackTests.TemporaryStorage(root: root)
        let downloads = try MacDownloads(library: owner, profileID: session.profileID,
                                         store: fixture.state, storageOverride: storage)
        defer { downloads.retire(); try? FileManager.default.removeItem(at: root) }
        let item = MediaItem(id: "film", title: "Film", kind: .movie, runtime: 200, resumePosition: 75,
                             providerIDs: ["Tmdb": "123"], sourceAccountID: account.id)
        let record = DownloadedMediaRecord(
            identity: .external(source: "tmdb", value: "123"), sourceKind: .managedHTTP, status: .completed,
            managedHTTPSource: .init(provider: .jellyfin, accountID: account.id, itemID: item.id, mediaSourceID: nil),
            localFileName: "media.mp4", snapshot: .init(item: item, sourceUserID: account.userID)
        )
        let file = try storage.pinnedFileURL(for: record)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")), to: file)
        _ = try await downloads.registry.beginDownload(record)
        owner.playback.settings.resumeRewindInterval = .five
        func open(resume: Double?, start: Double) async throws {
            await downloads.play(record, session: session)
            let player = try XCTUnwrap(session.player)
            defer { session.closePlayer() }
            XCTAssertEqual(player.engine.volume, 0)
            guard case .video(let request) = player.request else { return XCTFail("No local video request") }
            XCTAssertEqual(request.streamURL, file)
            XCTAssertEqual(request.item.resumePosition, resume)
            XCTAssertEqual(request.startPosition, start)
        }
        try await open(resume: 75, start: 70)
        owner.playback.settings.trackerOnlyWatchHistory = true
        try await open(resume: nil, start: 0)
        let history = owner.playback.trackerWatchHistory
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "fixture", observations: [
            .init(recordID: "paused", kind: .movie, identities: [record.identity],
                  fact: .pausedPercentage(percent: 15, updatedAt: Date()))
        ], expectedCount: 1)])
        try await open(resume: 30, start: 25)
        owner.playback.settings.trackerOnlyWatchHistory = false
        try await open(resume: 75, start: 70)
        let saved = await downloads.registry.record(forKey: record.identityKey)
        XCTAssertEqual(saved?.snapshot.resumePosition, 75)

        session.addProfile(named: "Other")
        let other = try XCTUnwrap(session.library)
        XCTAssertEqual(other.account.id, account.id)
        XCTAssertNotEqual(other.profileID, owner.profileID)
        XCTAssertFalse(other.playback.trackerWatchHistory === history)
        await downloads.play(record, session: session)
        XCTAssertNil(session.player)
        XCTAssertNotNil(downloads.failure)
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
        fixture.simkl.stub(pathSuffix: "/sync/all-items/anime/plantowatch", json: #"{"anime":[]}"#)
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

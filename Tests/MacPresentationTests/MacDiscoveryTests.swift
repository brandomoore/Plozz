import AppKit
import CoreModels
import DiscoveryBrowseKit
import FeatureAuthCore
import FeatureSearchCore
import HomeBrowseKit
import MetadataKit
import SharedRendering
import SwiftUI
import Vision
import XCTest
@testable import AppShellMac
@testable import EnginePlozzigenMac
@testable import SeerService

@MainActor
final class MacDiscoveryTests: XCTestCase {
    private func fixture(_ http: SeerRecordingHTTPClient, vault: SecureStore = InMemorySecureStore(),
                         seriesArt: Data? = nil, movie: Data? = nil, provider: ProviderKind = .jellyfin,
                         holdingDetails: AsyncStream<Void>? = nil, metadata: MacMetadataRuntime? = nil) async throws -> MacSession {
        let server = try LoopbackHTTPServer { request in
            if let movie {
                let path = request.target.prefix { $0 != "?" }
                let record = #"{"Id":"copy","Name":"Breakwater","Type":"Movie","ProviderIds":{"Tmdb":"71"}}"#
                if request.target.contains("Ids=copy") ||
                    (request.target.contains("searchTerm=Breakwater") && request.target.contains("Limit=25")) {
                    return .json(#"{"Items":[\#(record)]}"#)
                }
                if path == "/Users/viewer/Items/copy" { return .json(record) }
                if path == "/Items/copy/PlaybackInfo" {
                    return .json("""
                    {"MediaSources":[{"Id":"source","Container":"mp4","SupportsDirectPlay":true,
                     "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1920,"Height":1080}]}]}
                    """)
                }
                if path == "/Videos/copy/stream.mp4" {
                    return MacPlaybackTests.mediaResponse(request, media: movie, type: "video/mp4", etag: "copy")
                }
                if path.hasPrefix("/Sessions/Playing") { return .init(status: 204) }
                if path.hasSuffix("/Latest") || path.hasSuffix("/SpecialFeatures") || path.hasSuffix("/LocalTrailers") {
                    return .json("[]")
                }
            }
            if request.target.contains("searchTerm=Harbor") {
                return .json(#"{"Items":[{"Id":"local","Name":"Harbor","Type":"Movie","ProviderIds":{"Tmdb":"10"}}]}"#)
            }
            if let seriesArt {
                if request.target.contains("/Images/") {
                    return .init(headers: ["Content-Type": "image/tiff"], body: seriesArt)
                }
                if request.target.contains("/SpecialFeatures") || request.target.contains("/LocalTrailers") {
                    return .json("[]")
                }
                if request.target.contains("/Items/Resume") || request.target.contains("/Shows/NextUp") {
                    return .json(#"{"Items":[],"TotalRecordCount":0}"#)
                }
                if request.target.prefix(while: { $0 != "?" }).hasSuffix("/Users/viewer/Items/coast") {
                    if let holdingDetails { for await _ in holdingDetails {} }
                    return .json("""
                        {"Id":"coast","Name":"Coastlines","Type":"Series","ProviderIds":{"Tmdb":"42"},
                         "Overview":"Tracing the changing edge of the sea.","ProductionYear":2025,"Genres":["Documentary"],
                         "BackdropImageTags":["wide"],"ImageTags":{"Primary":"coast"}}
                        """)
                }
                if request.target.prefix(while: { $0 != "?" }).hasSuffix("/Users/viewer/Items/bay") {
                    return .json("""
                        {"Id":"bay","Type":"Episode","SeriesId":"coast","SeasonId":"one","ParentIndexNumber":1,"IndexNumber":1,
                         "Name":"Hidden Bay","MediaSources":[{"Id":"bay-file","Container":"mkv","MediaStreams":[
                         {"Index":0,"Type":"Video","Codec":"hevc","Width":3840,"Height":2160},
                         {"Index":1,"Type":"Audio","Codec":"truehd","Channels":8}]}]}
                        """)
                }
                if request.target.contains("Ids=coast") {
                    return .json(#"{"Items":[{"Id":"coast","Name":"Coastlines","Type":"Series","ImageTags":{"Primary":"coast"}}]}"#)
                }
                if request.target.contains("ParentId=coast") {
                    return .json("""
                        {"Items":[{"Id":"one","Type":"Season","ParentId":"coast","IndexNumber":1,"Name":"Season 1","ImageTags":{"Primary":"one"}},
                                  {"Id":"two","Type":"Season","ParentId":"coast","IndexNumber":2,"Name":"Season 2","ImageTags":{"Primary":"two"}}]}
                        """)
                }
                if request.target.hasPrefix("/Shows/coast/Episodes") || request.target.contains("ParentId=one")
                    || request.target.contains("Ids=bay") {
                    return .json("""
                        {"Items":[{"Id":"bay","Type":"Episode","SeriesId":"coast","SeasonId":"one","ParentIndexNumber":1,
                        "IndexNumber":1,"Name":"Hidden Bay","Overview":"A walk along the shore.","ImageTags":{"Primary":"bay"}},
                        {"Id":"tide","Type":"Episode","SeriesId":"coast","SeasonId":"one","ParentIndexNumber":1,
                        "IndexNumber":2,"Name":"High Tide","Overview":"The coast changes with the tide.","ImageTags":{"Primary":"tide"}}]}
                        """)
                }
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let connections = InMemorySeerAccountConnectionStore()
        let config = MacDiscovery.Configuration(connections: connections) {
            SeerService(connectionStore: InMemorySeerConnectionStore(), http: http)
        }
        let session = MacSession(defaults: defaults, initialVolume: 0, metadata: metadata, discovery: config)
        session.restore { AccountStore(secureStore: vault) }
        session.choosingServer = true
        let media = MediaServer(id: "test", name: "Library", baseURL: try await server.start(), provider: provider)
        try session.connect(.init(server: media, userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture"))
        let viewer = try XCTUnwrap(session.viewer)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        let seer = try XCTUnwrap(session.library?.searchDiscovery?.seer)
        let url = try XCTUnwrap(URL(string: "https://requests.example.test/prefix"))
        let credential = SeerSessionCredential(cookie: "connect.sid=fixture", userID: 10, name: "Viewer",
                                               permissions: 32, expiresAt: .distantFuture)
        try seer.saveAccount(.init(baseURL: url, credential: .session(credential), user: .init(id: 10, name: "Viewer")),
                             expectedProfileID: session.profileID, expectedRevision: seer.connectionRevision)
        addTeardownBlock { @MainActor in
            session.library?.deactivate()
            defaults.removePersistentDomain(forName: suite)
        }
        return session
    }

    private final class CountingVault: SecureStore, @unchecked Sendable {
        private let base = InMemorySecureStore()
        private let lock = NSLock()
        private var reads = 0
        var count: Int { lock.withLock { reads } }
        func readString(for key: String) throws -> String? {
            lock.withLock { reads += 1 }
            return try base.readString(for: key)
        }
        func string(for key: String) -> String? { base.string(for: key) }
        func setString(_ value: String, for key: String) throws { try base.setString(value, for: key) }
        func insertStringIfAbsent(_ value: String, for key: String) throws -> Bool {
            try base.insertStringIfAbsent(value, for: key)
        }
        func removeValue(for key: String) throws { try base.removeValue(for: key) }
    }

    func testUpcomingChecksDoNotReadTheVaultForEveryTitle() async throws {
        let vault = CountingVault()
        let session = try await fixture(SeerRecordingHTTPClient(), vault: vault)
        let root = try XCTUnwrap(session.library)
        let accounts = [root.resolvedAccount]
        let titles = (1...64).map { MediaItem(id: "show-\($0)", title: "Series \($0)", kind: .series,
                                             providerIDs: ["Tvdb": String($0)], sourceAccountID: root.account.id) }
        let before = vault.count
        let current = root.upcomingValidity(scope: root.releaseScope, accounts: accounts)
        let result = try await UpcomingFeedLoader.load(
            accounts: accounts, watchlist: titles, regionCode: nil, interval: UpcomingFeedLoader.window(),
            requestedTitles: { [] }, isCurrent: current, schedule: { item, _ in
                [.init(seriesIdentity: .external(source: "tvdb", value: item.id), seasonNumber: 1, episodeNumber: 1,
                       airDate: .now, datePrecision: .dateOnly, source: .tvmaze, refreshedAt: .now)]
            }
        )
        XCTAssertEqual(result.releases.count, titles.count)
        XCTAssertEqual(result.failedSourceCount, 0)
        XCTAssertEqual(vault.count, before)
        session.profiles.setActiveAccountIDs([], forProfile: root.profileID)
        XCTAssertFalse(current())
        session.profiles.setActiveAccountIDs([root.account.id], forProfile: root.profileID)
        XCTAssertTrue(current())
        try AccountStore(secureStore: vault).remove(id: root.account.id)
        XCTAssertFalse(current())
    }

    func testPersonalReleaseRequestsFollowConnectionAndNeverRunForKids() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let library = try XCTUnwrap(session.library)
        let requests = try XCTUnwrap(library.releaseRequests)
        http.stub(pathSuffix: "/user/10/requests", json: "{}", status: 503)
        library.viewer.navigation.showsDiscoverInSearch = false
        library.viewer.refreshSyncedSettings()
        await library.refreshUpcoming()
        XCTAssertEqual(library.upcoming.failedSourceCount, 1)
        XCTAssertTrue(http.sentPaths.contains { $0.hasSuffix("/user/10/requests") })
        XCTAssertTrue(library.hero.effectiveSettings.isEnabled(.featured))
        library.hero.setDiscoveryPolicy { false }
        XCTAssertNotEqual(library.upcoming.scopeKey, library.releaseScope)
        XCTAssertNil(library.releaseRequests)
        let calls = http.sentPaths
        do {
            _ = try await requests.titles("en")
            XCTFail("A retired release lookup should not run")
        } catch is CancellationError {}
        await library.refreshUpcoming()
        XCTAssertEqual(http.sentPaths, calls)
        XCTAssertEqual(library.upcoming.failedSourceCount, 0)
        XCTAssertFalse(library.hero.effectiveSettings.isEnabled(.featured))
    }

    func testSearchMergesVerifiedCopiesAndRevokesDiscoveryHistoryAndPendingSearch() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let library = try XCTUnwrap(session.library)
        let discovery = try XCTUnwrap(library.searchDiscovery)
        let settings = MacSettingsCatalog(session: session)
        XCTAssertEqual(settings.pages["discover-in-search"], .navigation)
        XCTAssertEqual(settings.pages["mac-seerr"], .seerr)
        http.stub(pathSuffix: "/search", json: """
            {"page":1,"totalPages":1,"totalResults":2,"results":[
              {"mediaType":"movie","id":10,"title":"Harbor"},
              {"mediaType":"movie","id":11,"title":"Harbor Lights"}]}
            """)
        let search = MacSearchState()
        search.query = "Harbor"
        let request = search.request(in: library)
        await search.load(request, in: library)
        let result = search.results(for: request, in: library)
        XCTAssertEqual(Set(result.items.map(\.id)), ["local", "seer:movie:11"])
        let remote = try XCTUnwrap(result.sections.first { $0.kind == .notInLibrary }?.items.first)
        XCTAssertFalse(remote.hasPlayableLibraryTarget())
        XCTAssertTrue(search.record(.item(remote), for: request, in: library, session: session))
        XCTAssertEqual(try session.searchHistory(for: library)?.store.results().count, 1)
        var path = NavigationPath()
        library.openSearchItem(remote, path: .init(get: { path }, set: { path = $0 }))
        XCTAssertEqual(path.count, 1)
        http.suspend(pathSuffix: "/search", onRequestNumber: 2)
        search.query = "Harbor Lights"
        let stale = search.request(in: library)
        let pending = Task { await search.load(stale, in: library) }
        defer { http.resume(pathSuffix: "/search"); pending.cancel() }
        try await wait { http.sentPaths.filter { $0.hasSuffix("/search") }.count == 2 }
        library.viewer.navigation.showsDiscoverInSearch = false
        http.resume(pathSuffix: "/search")
        await pending.value
        XCTAssertTrue(search.results(for: stale, in: library).items.isEmpty)
        XCTAssertNil(library.searchDiscovery)
        XCTAssertTrue(discovery.authorized)
        XCTAssertEqual(try session.searchHistory(for: library)?.store.results().count, 0)
        library.viewer.refreshSyncedSettings()
        XCTAssertFalse(library.viewer.navigation.showsDiscoverInSearch)
        let local = search.request(in: library)
        await search.load(local, in: library)
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/search") }.count, 2)
        XCTAssertFalse(search.record(.item(remote), for: request, in: library, session: session))
    }

    func testSearchOutageRetainsLibraryAndRetryRestoresCatalogPeople() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let library = try XCTUnwrap(session.library)
        let search = MacSearchState()
        search.query = "Harbor"
        http.stub(pathSuffix: "/search", json: "{}", status: 503)
        let first = search.request(in: library)
        await search.load(first, in: library)
        let partial = search.results(for: first, in: library)
        XCTAssertNotNil(partial.failure)
        XCTAssertEqual(partial.items.map(\.id), ["local"])
        http.stub(pathSuffix: "/search", json: """
            {"page":1,"totalPages":1,"totalResults":1,"results":[
              {"mediaType":"person","id":88,"name":"Taylor Harbor","knownFor":[{"mediaType":"movie","id":12,"title":"Clouds"}]}]}
            """)
        search.invalidate()
        let next = search.request(in: library)
        await search.load(next, in: library)
        let recovered = search.results(for: next, in: library)
        XCTAssertNil(recovered.failure)
        let person = try XCTUnwrap(recovered.people.first)
        XCTAssertNil(person.accountID)
        XCTAssertEqual(person.sources.knownFor.first?.title, "Clouds")
        let seer = try XCTUnwrap(library.searchDiscovery?.seer)
        try seer.removeConnection(XCTUnwrap(seer.profileConnections.selected?.id))
        XCTAssertTrue(search.results(for: next, in: library).people.isEmpty)
    }

    func testOfflineAndKidsCannotBorrowActiveDiscoveryOrLateStatus() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let library = try XCTUnwrap(session.library)
        let discovery = try XCTUnwrap(library.searchDiscovery)
        let scope = try XCTUnwrap(discovery.audience)
        let search = MacSearchState()
        search.query = "Remote"
        let previous = OfflineMode.shared.isEnabled
        defer { OfflineMode.shared.setEnabled(previous) }
        OfflineMode.shared.setEnabled(true)
        XCTAssertNil(library.searchDiscovery)
        await search.load(search.request(in: library), in: library)
        XCTAssertTrue(http.sentPaths.isEmpty)
        OfflineMode.shared.setEnabled(false)
        let item = MediaItem(id: "seer:movie:12", title: "Remote", kind: .movie, locallyValidatedPlayableSource: false)
        http.stub(pathSuffix: "/movie/12", json: #"{"mediaInfo":{"status":3}}"#)
        http.suspend(pathSuffix: "/movie/12")
        let state = MacRequestState()
        let pending = Task { await state.refresh(item, discovery: discovery, scope: scope) }
        defer { http.resume(pathSuffix: "/movie/12"); pending.cancel() }
        try await wait { http.lastSent(pathSuffix: "/movie/12") != nil }
        session.addProfile(named: "Child", sourceIDs: [library.account.id], kids: true)
        http.resume(pathSuffix: "/movie/12")
        await pending.value
        XCTAssertEqual(session.activeProfile?.isKids, true)
        XCTAssertNil(state.status.availability)
        XCTAssertFalse(discovery.seer.isConfigured)
        XCTAssertNil(session.viewer?.discovery)
        XCTAssertEqual(session.viewer?.navigation.showsDiscoverInSearch, false)
        XCTAssertNil(MacSettingsCatalog(session: session).pages["mac-seerr"])
    }

    func testSeasonRequestRecoveryAndRevocationDuringPermissionCheck() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let discovery = try XCTUnwrap(session.library?.searchDiscovery)
        let scope = try XCTUnwrap(discovery.audience)
        let item = MediaItem(id: "seer:series:42", title: "Remote", kind: .series, locallyValidatedPlayableSource: false)
        let state = MacRequestState()
        http.stub(pathSuffix: "/tv/42", json: "{}", status: 500)
        await state.refresh(item, discovery: discovery, scope: scope)
        XCTAssertTrue(state.refreshFailed)
        http.stub(pathSuffix: "/tv/42", json: """
            {"seasons":[{"seasonNumber":1},{"seasonNumber":2},{"seasonNumber":3}],
             "mediaInfo":{"status":4,"seasons":[{"seasonNumber":1,"status":5}]}}
            """)
        await state.refresh(item, discovery: discovery, scope: scope)
        XCTAssertEqual(state.status.availability?.requestableSeasonNumbers, [2, 3])
        XCTAssertEqual(discovery.seer.mediaManagementURL(for: item)?.path, "/prefix/tv/42")
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":32}"#)
        http.stub(pathSuffix: "/request", json: #"{"id":9,"status":1}"#)
        let owned = MediaItem(id: "local-season", title: "Season 3", kind: .season, seasonNumber: 3)
        await state.submit(item, seasons: [2, 3], children: [owned], discovery: discovery, scope: scope)
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
        await state.submit(item, seasons: [2], discovery: discovery, scope: scope)
        XCTAssertEqual(http.lastSent(pathSuffix: "/request")?.json?["seasons"] as? [Int], [2])
        await state.refresh(item, discovery: discovery, scope: scope)
        XCTAssertEqual(state.status.availability?.requestableSeasonNumbers, [3])
        http.suspend(pathSuffix: "/auth/me", onRequestNumber: 2)
        let pending = Task { await state.submit(item, seasons: [3], discovery: discovery, scope: scope) }
        defer { http.resume(pathSuffix: "/auth/me"); pending.cancel() }
        try await wait { http.sentPaths.filter { $0.hasSuffix("/auth/me") }.count == 2 }
        session.viewer?.navigation.showsDiscoverInSearch = false
        http.resume(pathSuffix: "/auth/me")
        await pending.value
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/request") }.count, 1)
        XCTAssertFalse(state.submitting)
    }

    func testPartialSeasonRequestRejectsUnairedGapsAndRetiredRosters() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let root = try XCTUnwrap(session.library)
        let discovery = try XCTUnwrap(root.searchDiscovery)
        let scope = try XCTUnwrap(discovery.audience)
        let series = MediaItem(id: "coast", title: "Coastlines", kind: .series,
                               providerIDs: ["Tmdb": "42"], sourceAccountID: root.account.id)
        let episode = MediaItem(id: "bay", title: "Hidden Bay", kind: .episode,
                                seasonNumber: 1, episodeNumber: 1, sourceAccountID: root.account.id)
        let state = MacRequestState()
        http.stub(pathSuffix: "/tv/42", json: #"{"seasons":[{"seasonNumber":1}]}"#)
        await state.refresh(series, discovery: discovery, scope: scope)
        let rows = SeriesDownloadSeasons(librarySeasons: [], looseEpisodes: [episode], requestAvailability: state.status.availability)
        let season = try XCTUnwrap(rows.rows.first)
        let path = "/tv/42/season/1"
        http.stub(pathSuffix: path, json: """
            {"seasonNumber":1,"episodes":[
              {"id":11,"seasonNumber":1,"episodeNumber":1},
              {"id":12,"seasonNumber":1,"episodeNumber":2,"airDate":"2999-01-01"}]}
            """)
        await state.loadEpisodes(for: season, series: series, reusing: nil, discovery: discovery, scope: scope)
        XCTAssertEqual(state.episodeList?.coverage?.unaired, 1)
        await state.submit(series, seasons: [1], children: [episode], discovery: discovery, scope: scope)
        XCTAssertNil(http.lastSent(pathSuffix: "/auth/me"))

        http.stub(pathSuffix: path, json: """
            {"seasonNumber":1,"episodes":[
              {"id":11,"seasonNumber":1,"episodeNumber":1},
              {"id":12,"seasonNumber":1,"episodeNumber":2,"airDate":"2020-01-01"}]}
            """)
        http.suspend(pathSuffix: path, onRequestNumber: 2)
        let pending = Task {
            await state.loadEpisodes(for: season, series: series, reusing: nil, discovery: discovery, scope: scope)
        }
        defer { http.resume(pathSuffix: path); pending.cancel() }
        try await wait { http.sentPaths.filter { $0.hasSuffix(path) }.count == 2 }
        root.revision = UUID()
        http.resume(pathSuffix: path)
        await pending.value
        XCTAssertNil(state.episodeList)
        await state.submit(series, seasons: [1], children: [episode], discovery: discovery, scope: scope)
        XCTAssertNil(http.lastSent(pathSuffix: "/auth/me"))
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    func testCaptionlessCatalogMarksFollowPermissionsAndViewer() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let root = try XCTUnwrap(session.library)
        let seer = try XCTUnwrap(root.searchDiscovery?.seer)
        root.viewer.cards.captions.setOverride(.hide, for: .search)
        root.viewer.watchStatus.indicator = .hidden
        var missing = MediaItem(id: "missing", title: "Missing", kind: .movie, locallyValidatedPlayableSource: false)
        missing.availability = .unknown
        var movie = MediaItem(id: "seer:movie:17", title: "Movie", kind: .movie, locallyValidatedPlayableSource: false)
        movie.availability = .unknown
        var series = MediaItem(id: "seer:tv:18", title: "Series", kind: .series, locallyValidatedPlayableSource: false)
        series.availability = .pending
        let owned = MediaItem(id: "local", title: "Owned", kind: .movie, sourceAccountID: root.account.id)
        let layout = MacGridLayout(landscape: false, scale: root.viewer.density.density.scale)
        let cardWidth: CGFloat = 140
        let pitch = cardWidth + layout.spacing
        let size = CGSize(width: 2 * layout.inset + 4 * pitch - layout.spacing, height: 210)
        let host = NSHostingView(rootView: MacGrid(items: [missing, movie, series, owned], library: root,
                                                  captionView: .search, open: { _ in })
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(.white)
            .environment(session).macMediaPreferences(root.viewer)
            .environment(\.colorScheme, .light).environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        let window = offscreenWindow(size: size)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        func corners(_ marks: [MediaLibraryMark]) async throws -> [Data] {
            for (item, mark) in zip([missing, movie, series], marks) {
                let poster = MacPoster(item: item, source: "Catalog", captionView: .search, catalog: root.searchDiscovery?.seer)
                XCTAssertEqual(poster.status(spoilers: .default, showsCount: true).accessibilityValue,
                               Text(mark.accessibilityLabel))
            }
            await Task.yield()
            let image = try XCTUnwrap(renderedShelf(host).cgImage)
            let scale = CGFloat(image.width) / size.width
            return try (0..<4).map { index in
                let right = layout.inset + CGFloat(index) * pitch + cardWidth
                let rect = CGRect(x: (right - 38) * scale, y: 0, width: 38 * scale, height: 38 * scale)
                return try XCTUnwrap(NSBitmapImageRep(cgImage: XCTUnwrap(image.cropping(to: rect)))
                    .representation(using: .png, properties: [:]))
            }
        }
        let connected = try await corners([.notInLibrary, .requestable, .requested])
        XCTAssertEqual(Set(connected).count, 4)
        XCTAssertTrue(http.sentPaths.isEmpty)
        http.stub(pathSuffix: "/status", json: #"{"version":"3.5.2"}"#)
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":0}"#)
        await seer.refreshStatus()
        let restricted = try await corners([.notInLibrary, .notInLibrary, .requested])
        XCTAssertEqual(restricted, [connected[0], connected[0], connected[2], connected[3]])
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":262144}"#)
        await seer.refreshStatus()
        let restored = try await corners([.notInLibrary, .requestable, .requested])
        XCTAssertEqual(restored, connected)
        session.addProfile(named: "Child", sourceIDs: [root.account.id], kids: true)
        let retired = try await corners([.notInLibrary, .notInLibrary, .notInLibrary])
        XCTAssertEqual(retired, [connected[0], connected[0], connected[0], connected[3]])
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    private struct CatalogControls: View {
        let root: MacLibrary
        let items: [MediaItem]
        let keyboard: Bool
        let open: (MediaItem) -> Void
        @FocusState private var focus: String?

        var body: some View {
            VStack {
                MacGrid(items: items, library: root, captionView: .search, focus: keyboard ? $focus : nil, open: open)
                    .frame(width: 664, height: 210, alignment: .top)
                Button("Reference") {}.accessibilityValue("Ready")
            }
            .onAppear {
                if keyboard { focus = items.first?.stablePresentationID }
            }
        }
    }

    func testMountedCaptionlessCatalogButtonNamesValuesAndPress() async throws {
        try await checkCatalogControls(keyboard: false)
    }

    func testFocusedCaptionlessCatalogKeyboardActivation() async throws {
        try await checkCatalogControls(keyboard: true)
    }

    private func checkCatalogControls(keyboard: Bool) async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let root = try XCTUnwrap(session.library)
        let seer = try XCTUnwrap(root.searchDiscovery?.seer)
        root.viewer.cards.captions.setOverride(.hide, for: .search)
        root.viewer.watchStatus.indicator = .hidden
        let movie = MediaItem(id: "seer:movie:17", title: "Moonbeam", kind: .movie,
                              availability: .unknown, locallyValidatedPlayableSource: false)
        let series = MediaItem(id: "seer:tv:18", title: "Orbit", kind: .series,
                               availability: .pending, locallyValidatedPlayableSource: false)
        let missing = MediaItem(id: "missing", title: "First Light", kind: .movie,
                                availability: .unknown, locallyValidatedPlayableSource: false)
        let owned = MediaItem(id: "local", title: "Library Film", kind: .movie, sourceAccountID: root.account.id)
        var path = NavigationPath()
        var opened: [String] = []
        let host = NSHostingView(rootView: CatalogControls(root: root, items: [movie, series, missing, owned], keyboard: keyboard) { item in
            opened.append(item.id)
            root.openSearchItem(item, path: .init(get: { path }, set: { path = $0 }))
        }.environment(session).macMediaPreferences(root.viewer)
            .environment(\.accessibilityEnabled, true)
            .environment(\.locale, Locale(identifier: "en_US")))
        let window = NSPanel(contentRect: .init(x: 0, y: 0, width: 664, height: 260),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.setFrameOrigin(.init(x: (NSScreen.screens.map(\.frame.maxX).max() ?? 0) + 100, y: 0))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        // SwiftUI's virtual accessibility nodes implement individual AppKit selectors
        // without conforming to the full `NSAccessibilityProtocol`.
        func buttons(_ node: Any, _ depth: Int = 0) -> [AnyObject] {
            guard depth < 10 else { return [] }
            let element = node as AnyObject
            if element.accessibilityRole?() == .button { return [element] }
            return (element.accessibilityChildren?() ?? []).flatMap { buttons($0, depth + 1) }
        }
        func named(_ title: String) -> [AnyObject] {
            buttons(host).filter { ($0.accessibilityLabel?() ?? $0.accessibilityTitle?()) == title }
        }
        func status(_ element: AnyObject) -> String? {
            let value: Any? = element.accessibilityValue?()
            return value as? String ?? element.accessibilityValueDescription?()
        }
        try await wait("The host didn't expose the reference SwiftUI button's name and value") {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            return named("Reference").first.flatMap(status) == "Ready"
        }
        func check(movieMark: MediaLibraryMark, seriesMark: MediaLibraryMark, space: Bool = false,
                   opensDetail: Bool = true, line: UInt = #line) async throws {
            try await wait("Catalog buttons didn't publish the expected accessibility status", line: line) {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                return named(movie.title).first.flatMap(status) == String(localized: movieMark.accessibilityLabel)
                    && named(series.title).first.flatMap(status) == String(localized: seriesMark.accessibilityLabel)
            }
            for item in [movie, series, missing, owned] { XCTAssertEqual(named(item.title).count, 1, item.title) }
            XCTAssertEqual(named(missing.title).first.flatMap(status), String(localized: MediaLibraryMark.notInLibrary.accessibilityLabel))
            XCTAssertTrue(named(owned.title).first.flatMap(status)?.isEmpty ?? true)
            let previous = path.count
            opened = []
            if keyboard {
                try await wait("Catalog grid didn't acquire keyboard focus", line: line) {
                    window.isKeyWindow && window.firstResponder != nil && window.firstResponder !== window
                }
                let key = space ? " " : "\r"
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: space ? 49 : 36)))
                }
            } else {
                XCTAssertTrue(try XCTUnwrap(named(movie.title).first).accessibilityPerformPress?() == true)
            }
            try await wait("The mounted card didn't activate", line: line) { !opened.isEmpty }
            XCTAssertEqual(opened, [movie.id], line: line)
            XCTAssertEqual(path.count, previous + (opensDetail ? 1 : 0), line: line)
            XCTAssertNil(http.lastSent(pathSuffix: "/request"))
            XCTAssertNil(session.player)
        }
        try await check(movieMark: .requestable, seriesMark: .requested)
        XCTAssertTrue(http.sentPaths.isEmpty)
        http.stub(pathSuffix: "/status", json: #"{"version":"3.5.2"}"#)
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":0}"#)
        await seer.refreshStatus()
        try await check(movieMark: .notInLibrary, seriesMark: .requested, space: true)
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":262144}"#)
        await seer.refreshStatus()
        try await check(movieMark: .requestable, seriesMark: .requested)
        session.addProfile(named: "Child", sourceIDs: [root.account.id], kids: true)
        XCTAssertFalse(root.active)
        try await check(movieMark: .notInLibrary, seriesMark: .notInLibrary, space: true, opensDetail: false)
    }

    private struct Trending: View {
        let library: MacLibrary
        let scope: MacDiscovery.Audience
        let model: DiscoverBrowseModel

        var body: some View {
            ScrollView {
                VStack {
                    ForEach(model.visibleRows.prefix(1)) { row in
                        MacDiscoverRail(library: library, scope: scope, model: model, row: row)
                    }
                }
            }
        }
    }

    func testVisibleDiscoverEdgeBackfillsFilteredPagesAndStopsUntilRetry() async throws {
        let session = try await fixture(SeerRecordingHTTPClient())
        let library = try XCTUnwrap(session.library)
        let scope = try XCTUnwrap(library.searchDiscovery?.audience)
        var pages: [Int] = []
        let model = DiscoverBrowseModel(store: .init(defaults: library.viewer.defaults), isCurrent: { true }) { _, page in
            pages.append(page)
            if pages == [1, 2, 3] { throw AppError.serverUnreachable }
            let items = (0..<8).map { index in
                var item = MediaItem(id: "\(page)-\(index)", title: "Movie \(page)-\(index)", kind: .movie)
                item.isPlayed = page == 2 || page == 3
                return item
            }
            return .init(items: items, nextPage: page < 4 ? page + 1 : nil)
        }
        model.filters.hideWatched = true
        await model.loadMore(.trending)
        let host = NSHostingView(rootView: Trending(library: library, scope: scope, model: model)
            .environment(session).macAppearance(session.appearance))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 800, height: 490))
        defer { window.close() }
        window.contentView = host
        window.orderBack(nil)
        func horizontal(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, (scroll.documentView?.bounds.width ?? 0) > 1000 { return scroll }
            return view.subviews.lazy.compactMap { horizontal($0) }.first
        }
        try await wait { host.layoutSubtreeIfNeeded(); return horizontal(host) != nil }
        let rail = try XCTUnwrap(horizontal(host))
        XCTAssertEqual(pages, [1])
        let rect = rail.convert(rail.bounds, to: nil)
        let initialX = rail.contentView.bounds.minX
        try click(window, at: .init(x: rect.maxX - 30, y: rect.midY))
        try await wait { model.rows.first?.error != nil }
        let retry = try await rendered("Try again", in: host)
        XCTAssertEqual(pages, [1, 2, 3])
        try click(window, at: retry)
        try await wait { model.rows.first?.nextPage == nil }
        XCTAssertEqual(pages, [1, 2, 3, 3, 4])
        XCTAssertEqual(model.rows.first?.items.filter(model.filters.includes).count, 16)
        let layout = MacRailLayout(width: rect.width - MacRailLayout.inset, scale: 1)
        try await wait { abs(rail.contentView.bounds.minX - initialX - CGFloat(layout.count) * layout.pitch) < 1 }
    }

    func testDiscoverGridFillsAnEmptyFilteredPageWithoutFetchingPastTheVisibleEdge() async throws {
        let session = try await fixture(SeerRecordingHTTPClient())
        let library = try XCTUnwrap(session.library)
        let scope = try XCTUnwrap(library.searchDiscovery?.audience)
        var pages: [Int] = []
        let model = DiscoverBrowseModel(store: .init(defaults: library.viewer.defaults), isCurrent: { true }) { _, page in
            pages.append(page)
            let items = (0..<20).map { index in
                var item = MediaItem(id: "\(page)-\(index)", title: "Title \(page)-\(index)", kind: .movie)
                item.isPlayed = page == 1
                return item
            }
            return .init(items: items, nextPage: page < 3 ? page + 1 : nil)
        }
        model.filters.hideWatched = true
        await model.loadMore(.trending)
        let host = NSHostingView(rootView: MacDiscoverGrid(library: library, scope: scope, model: model, feed: .trending)
            .environment(session).macAppearance(session.appearance))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 760, height: 490))
        defer { window.close() }
        window.contentView = host
        window.orderBack(nil)
        try await rendered("Title 2-0", in: host)
        XCTAssertEqual(pages, [1, 2])
    }

    func testMountedSearchShowsVerifiedDiscoveryRailAndRequestStatus() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let root = try XCTUnwrap(session.library)
        let scope = try XCTUnwrap(root.searchDiscovery?.audience)
        for path in ["movies", "tv", "movies/upcoming", "tv/upcoming"] {
            http.stub(pathSuffix: "/discover/\(path)", json: #"{"page":1,"totalPages":1,"totalResults":0,"results":[]}"#)
        }
        http.stub(pathSuffix: "/discover/trending", json: """
            {"page":1,"totalPages":1,"totalResults":1,"results":[{"id":17,"mediaType":"movie","title":"Moonbeam"}]}
            """)
        let window = keyboardFixtureWindow(size: .init(width: 1040, height: 650))
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.alphaValue = 1
        defer { window.close() }
        let host = NSHostingView(rootView: MacBrowser(library: root).environment(session))
        host.sizingOptions = []
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = true
        }
        let point = try await renderedPoint("Search", in: host)
        var target = host.hitTest(point)
        while let view = target, !(view is NSTableView) { target = view.superview }
        let table = try XCTUnwrap(target as? NSTableView)
        let row = table.row(at: table.convert(point, from: nil))
        XCTAssertGreaterThanOrEqual(row, 0)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        try await wait { http.sentPaths.filter { $0.contains("/discover/") }.count >= 5 }
        try await rendered("Moonbeam", in: host)
        let frame = try XCTUnwrap(host.superview)
        func field(in view: NSView) -> NSSearchField? {
            if let field = view as? NSSearchField { return field }
            return view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        let search = try XCTUnwrap(field(in: frame))
        let capsule = try XCTUnwrap(sequence(first: search as NSView, next: { $0.superview })
            .first { $0.identifier?.rawValue == "browser-search-capsule" })
        let input = search.convert(search.bounds, to: nil)
        XCTAssertEqual(input.midX, host.bounds.midX, accuracy: 1)
        let editor = try XCTUnwrap(search.currentEditor() as? NSTextView, "Selecting Search should start editing")
        let cell = try XCTUnwrap(search.cell as? NSSearchFieldCell)
        let icon = cell.searchButtonRect(forBounds: search.bounds)
        let textOrigin = editor.convert(editor.textContainerOrigin, to: search).x
            + (editor.textContainer?.lineFragmentPadding ?? 0)
        XCTAssertGreaterThanOrEqual(textOrigin, icon.maxX)
        try captureControl(try await compositedFixture(window), name: "Discovery-Focused")
        let actions = try XCTUnwrap(window.toolbar?.visibleItems).filter { $0.view != nil }
        XCTAssertEqual(actions.map(\.label), ["Filter"])
        let filter = try XCTUnwrap(actions.first?.view)
        let control = filter.convert(filter.bounds, to: nil)
        XCTAssertGreaterThan(control.minX, input.maxX)
        XCTAssertEqual(control.midY, input.midY, accuracy: 2)
        XCTAssertEqual(control.height, capsule.bounds.height, accuracy: 1)
        window.setContentSize(.init(width: 760, height: 650))
        try await wait {
            host.layoutSubtreeIfNeeded()
            return abs(search.convert(search.bounds, to: nil).midX - 380) <= 1
        }
        let narrow = search.convert(search.bounds, to: nil)
        XCTAssertEqual(narrow.midY, input.midY, accuracy: 2)
        XCTAssertNotNil(search.currentEditor(), "Resizing should preserve editing")
        XCTAssertTrue(window.makeFirstResponder(table))
        try captureControl(try await compositedFixture(window), name: "Discovery-Narrow")
        let pointInField = NSPoint(x: narrow.midX, y: narrow.midY)
        let hit = try XCTUnwrap(host.superview?.hitTest(pointInField))
        XCTAssertTrue(hit === search || hit.isDescendant(of: search), "\(hit)")
        try queueClick(window, at: pointInField)
        try await wait { search.currentEditor() != nil }
        window.setContentSize(.init(width: 1040, height: 650))
        try await wait { abs(search.convert(search.bounds, to: nil).midX - 520) <= 1 }
        try await wait { abs(search.convert(search.bounds, to: nil).width - input.width) <= 1 }
        let active = try XCTUnwrap(search.currentEditor() as? NSTextView)
        active.insertText("Moonbeam", replacementRange: active.selectedRange())
        XCTAssertEqual(search.stringValue, "Moonbeam")
        try captureControl(try await compositedFixture(window), name: "Discovery-Typing")
        active.insertText("", replacementRange: NSRange(location: 0, length: active.string.utf16.count))
        XCTAssertTrue(window.makeFirstResponder(table))
        try captureControl(try await compositedFixture(window), name: "Discovery-Toolbar")
        http.stub(pathSuffix: "/movie/17", json: #"{"mediaInfo":{"status":2}}"#)
        let item = MediaItem(id: "seer:movie:17", title: "Moonbeam", kind: .movie, locallyValidatedPlayableSource: false)
        let detail = NSHostingView(rootView: MacDiscoverDestination(library: root, route: .init(scope: scope, content: .title(item)))
            .environment(session))
        window.contentView = detail
        try await rendered("Awaiting Approval", in: detail)
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    private func coastArtwork() throws -> Data {
        let artwork = LinearGradient(colors: [.teal, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay { Image(systemName: "water.waves").font(.largeTitle).foregroundStyle(.white) }
            .frame(width: 480, height: 270)
        return try XCTUnwrap(ImageRenderer(content: artwork).nsImage?.tiffRepresentation)
    }

    private func controlFrame(_ id: String, in node: Any, depth: Int = 0) -> CGRect? {
        if depth == 0, id.hasPrefix("detail-"), let host = node as? NSView, let window = host.window {
            let hero = MacHero.detailHeight(width: host.bounds.width, viewport: host.bounds.height)
            let y = window.frame.maxY - hero + 24 + MacPageLayout.headerHeight / 2
            return heroControlFrame(id, in: host, screenY: y)
        }
        guard depth < 24 else { return nil }
        let element = node as AnyObject
        if element.accessibilityIdentifier?() == id { return element.accessibilityFrame?() }
        for child in element.accessibilityChildren?() ?? [] {
            if let frame = controlFrame(id, in: child, depth: depth + 1) { return frame }
        }
        return nil
    }

    private func clickRequestControl(_ id: String, in sheet: NSWindow) async throws {
        let content = try XCTUnwrap(sheet.contentView)
        try await wait("Missing \(id)") { self.controlFrame(id, in: content)?.isEmpty == false }
        let frame = try XCTUnwrap(controlFrame(id, in: content))
        try click(sheet, at: sheet.convertPoint(fromScreen: .init(x: frame.midX, y: frame.midY)))
    }

    private func seriesWindow(_ session: MacSession, providerIDs: [String: String] = [:],
                              revealDeadline: Duration = .milliseconds(400)) throws -> NSWindow {
        let root = try XCTUnwrap(session.library)
        root.viewer.related.enabled = false
        root.viewer.heroBackground.settings.trailerSources = .off
        let show = MediaItem(id: "coast", title: "Coastlines", kind: .series, providerIDs: providerIDs,
                             sourceAccountID: root.account.id)
            .taggingLibrary("shows")
        let controller = NSHostingController(rootView: NavigationStack {
            MacDetail(library: root, item: show).background { MacPageBackground() }
        }
        .environment(session).environment(\.themePalette, .dark).environment(\.colorScheme, .dark)
        .environment(\.accessibilityEnabled, true).environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.macDetailRevealDeadline, revealDeadline)
        .transaction { $0.disablesAnimations = true })
        controller.sizingOptions = []
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(.init(width: 880, height: 820))
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private func captureRequestSheet(_ sheet: NSWindow, name: String, minimumArtworkHeight: Int,
                                     missingSeason: Bool = false) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            let image = try await compositedFixture(sheet)
            let scale = sheet.backingScaleFactor
            let painted = (0..<Int(sheet.frame.height)).filter { y in
                guard let pixel = image.colorAt(x: Int(42 * scale), y: Int(CGFloat(y) * scale))?.usingColorSpace(.sRGB)
                else { return false }
                if missingSeason {
                    guard let right = image.colorAt(x: Int(66 * scale), y: Int(CGFloat(y) * scale))?.usingColorSpace(.sRGB)
                    else { return false }
                    return pixel.brightnessComponent > right.brightnessComponent + 0.1
                        && abs(pixel.blueComponent - pixel.redComponent) < 0.05
                        && abs(right.blueComponent - right.redComponent) < 0.05
                }
                return pixel.blueComponent - pixel.redComponent > 0.28
            }
            if painted.count >= minimumArtworkHeight {
                try captureControl(image, name: name)
                return
            }
        } while ContinuousClock.now < deadline
        XCTFail("Missing loaded artwork in \(name)")
    }

    func testShowDownloadsBrowsesSeasonsBeforePreparingSelectedFiles() async throws {
        try await verifyShowDownloads(provider: .jellyfin)
    }

    func testEmbyShowDownloadsKeepTheOpeningLibraryWhenAnotherLibraryIsHidden() async throws {
        try await verifyShowDownloads(provider: .emby)
    }

    private func verifyShowDownloads(provider: ProviderKind) async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http, seriesArt: coastArtwork(), provider: provider)
        let root = try XCTUnwrap(session.library)
        if provider == .emby {
            root.home.setEnabled(false, for: "\(root.account.id):private")
            http.stub(pathSuffix: "/tv/42", json: #"{"mediaInfo":{"status":5}}"#)
        }
        try root.enableDownloads(profileID: session.profileID, store: DurableLocalStateStore(secureStore: InMemorySecureStore()))
        let downloads = try XCTUnwrap(root.downloads)
        let window = try seriesWindow(session)
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        _ = try await renderedPoint("Hidden Bay", in: host)
        try await wait("Missing Downloads beside Play") { controlFrame("detail-season-download", in: host) != nil }
        if provider == .jellyfin {
            XCTAssertNil(controlFrame("detail-season-requests", in: host), "The source has no request identity")
        }
        let button = try XCTUnwrap(controlFrame("detail-season-download", in: host))
        try queueClick(window, at: window.convertPoint(fromScreen: .init(x: button.midX, y: button.midY)))
        try await waitForSheet(window, open: true)
        let sheet = try XCTUnwrap(window.attachedSheet)
        let content = try XCTUnwrap(sheet.contentView)
        _ = try await renderedPoint("Seasons: 2", in: content)
        let heading = try await renderedPoint("Downloads", in: content)
        XCTAssertEqual(heading.x, content.bounds.midX, accuracy: 6)
        try await captureRequestSheet(sheet, name: "Mac-Series-Downloads", minimumArtworkHeight: 165)
        try click(sheet, at: await renderedPoint("Season 1", in: content))
        _ = try await renderedPoint("High Tide", in: content)
        try await captureRequestSheet(sheet, name: "Mac-Series-Download-Episodes", minimumArtworkHeight: 135)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        try await wait("Missing season navigation") { self.controlFrame("sheet-back", in: content) != nil }
        XCTAssertTrue(sheet.performKeyEquivalent(with: escape))
        _ = try await renderedPoint("Seasons: 2", in: content)
        XCTAssertTrue(window.attachedSheet === sheet)
        try click(sheet, at: await renderedPoint("Season 1", in: content))
        _ = try await renderedPoint("High Tide", in: content)
        try click(sheet, at: await renderedPoint("Download All", in: content))
        try await waitForSheet(sheet, open: true)
        let picker = try XCTUnwrap(sheet.attachedSheet)
        let choices = try XCTUnwrap(picker.contentView)
        _ = try await renderedPoint("Selected: 2", in: choices)
        try click(picker, at: await renderedPoint("Cancel", in: choices))
        try await waitForSheet(sheet, open: false)
        try await clickRequestControl("sheet-back", in: sheet)
        _ = try await renderedPoint("Seasons: 2", in: content)
        XCTAssertTrue(sheet.performKeyEquivalent(with: escape))
        try await waitForSheet(window, open: false)
        let records = await downloads.registry.all()
        XCTAssertTrue(records.isEmpty)
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    func testMountedSeriesRequestSheetOnlyOffersMissingSeasons() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http, seriesArt: coastArtwork(), provider: .emby)
        let root = try XCTUnwrap(session.library)
        root.home.setEnabled(false, for: "\(root.account.id):private")
        try root.enableDownloads(profileID: session.profileID, store: DurableLocalStateStore(secureStore: InMemorySecureStore()))
        let seer = try XCTUnwrap(root.searchDiscovery?.seer)
        http.stub(pathSuffix: "/tv/42", json: """
            {"seasons":[{"seasonNumber":1,"episodeCount":3},{"seasonNumber":2,"episodeCount":6},
                        {"seasonNumber":3,"episodeCount":8},{"seasonNumber":4,"episodeCount":6},{"seasonNumber":5}],
             "mediaInfo":{"status":4,"seasons":[{"seasonNumber":2,"status":5},{"seasonNumber":5,"status":2}]}}
            """)
        http.stub(pathSuffix: "/tv/42/season/1", json: """
            {"seasonNumber":1,"episodes":[
              {"id":11,"seasonNumber":1,"episodeNumber":1,"airDate":"2024-05-01"},
              {"id":12,"seasonNumber":1,"episodeNumber":2,"airDate":"2024-05-08"},
              {"id":13,"seasonNumber":1,"episodeNumber":3,"airDate":"2024-05-15","name":"Open Water"}]}
            """)
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":32}"#)
        http.stub(pathSuffix: "/request", json: #"{"id":9,"status":1}"#)
        let window = try seriesWindow(session)
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        let tab = try await renderedPoint("Season 1", in: host)
        _ = try await renderedPoint("Hidden Bay", in: host)
        try await wait("Missing Season Requests beside Play") { controlFrame("detail-season-requests", in: host) != nil }
        let frame = try XCTUnwrap(controlFrame("detail-season-requests", in: host))
        let download = try XCTUnwrap(controlFrame("detail-season-download", in: host))
        let play = try XCTUnwrap(controlFrame("detail-hero-play", in: host))
        XCTAssertEqual(play.midY, download.midY, accuracy: 2)
        XCTAssertLessThanOrEqual(play.maxX, download.minX + 1)
        XCTAssertEqual(frame.minX - download.maxX, download.minX - play.maxX, accuracy: 2)
        XCTAssertEqual(frame.midY, download.midY, accuracy: 2)
        let button = window.convertPoint(fromScreen: .init(x: frame.midX, y: frame.midY))
        XCTAssertGreaterThan(button.y, tab.y)
        let deadline = ContinuousClock.now + .seconds(4)
        var image = try await compositedFixture(window)
        func hasEpisodeArt(_ image: NSBitmapImageRep) throws -> Bool {
            let scale = window.backingScaleFactor
            let y = window.frame.height - tab.y + 80
            return try [90, 365].allSatisfy { x in
                let pixel = try XCTUnwrap(image.colorAt(x: Int(CGFloat(x) * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
                return pixel.blueComponent - pixel.redComponent > 0.28
            }
        }
        while try !hasEpisodeArt(image), ContinuousClock.now < deadline {
            image = try await compositedFixture(window)
        }
        XCTAssertTrue(try hasEpisodeArt(image))
        try captureControl(image, name: "Mac-Series-Hero")
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
        try queueClick(window, at: button)
        try await waitForSheet(window, open: true)
        let sheet = try XCTUnwrap(window.attachedSheet)
        let content = try XCTUnwrap(sheet.contentView)
        _ = try await renderedPoint("Request All Missing (2)", in: content)
        _ = try await renderedPoint("Partially in Library", in: content)
        let requestButton = try await renderedPoint("Request", in: content)
        let third = try await renderedPoint("Season 3", in: content)
        XCTAssertGreaterThan(requestButton.x, third.x)
        XCTAssertLessThanOrEqual(requestButton.y, third.y)
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/tv/42") }.count, 1)
        XCTAssertNil(http.lastSent(pathSuffix: "/tv/42/season/1"))
        try await captureRequestSheet(sheet, name: "Mac-Series-Requests", minimumArtworkHeight: 110)
        let poster = try await compositedFixture(sheet)
        let missing = try XCTUnwrap(poster.colorAt(x: Int(42 * sheet.backingScaleFactor),
            y: Int((sheet.frame.height - third.y) * sheet.backingScaleFactor))?.usingColorSpace(.sRGB))
        XCTAssertEqual(missing.redComponent, missing.blueComponent, accuracy: 0.05)

        try click(sheet, at: await renderedPoint("Season 1", in: content))
        _ = try await renderedPoint("2 of 3 episodes in library", in: content)
        _ = try await renderedPoint("Missing from Library", in: content)
        try await captureRequestSheet(sheet, name: "Mac-Series-Request-Episodes", minimumArtworkHeight: 80)
        let firstRevision = seer.personalRequestsRevision
        try click(sheet, at: await renderedPoint("Request Season", in: content))
        try await wait { seer.personalRequestsRevision != firstRevision }
        XCTAssertEqual(http.lastSent(pathSuffix: "/request")?.json?["seasons"] as? [Int], [1])
        _ = try await renderedPoint("Requested", in: content)
        try await clickRequestControl("sheet-back", in: sheet)
        let revision = seer.personalRequestsRevision
        try click(sheet, at: await renderedPoint("Request All Missing (2)", in: content))
        try await wait { seer.personalRequestsRevision != revision }
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/request") }.count, 2)
        XCTAssertEqual(http.lastSent(pathSuffix: "/request")?.json?["seasons"] as? [Int], [3, 4])
        http.stub(pathSuffix: "/tv/42", json: """
            {"mediaInfo":{"status":5,"seasons":[{"seasonNumber":1,"status":5},{"seasonNumber":2,"status":5},
             {"seasonNumber":3,"status":5},{"seasonNumber":4,"status":5},{"seasonNumber":5,"status":5}]}}
            """)
        try await clickRequestControl("requests-refresh", in: sheet)
        _ = try await renderedPoint("Available on Server", in: content)
        try await clickRequestControl("sheet-close", in: sheet)
        try await waitForSheet(window, open: false)
        try await wait("Complete series kept an empty request sheet trigger") { controlFrame("detail-season-requests", in: host) == nil }
        XCTAssertEqual(try XCTUnwrap(controlFrame("detail-season-download", in: host)).midX, download.midX, accuracy: 1)
        let watchlist = try XCTUnwrap(controlFrame("detail-watchlist", in: host))
        XCTAssertEqual(watchlist.minX - download.maxX, download.minX - play.maxX, accuracy: 2)
        try captureControl(await compositedFixture(window), name: "Mac-Series-Download-Only")
    }

    func testLateSeriesRequestButtonJoinsBesidePlayAndReturnsImmediately() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http, seriesArt: coastArtwork(), provider: .emby)
        let root = try XCTUnwrap(session.library)
        root.home.setEnabled(false, for: "\(root.account.id):private")
        http.stub(pathSuffix: "/tv/42", json: """
            {"seasons":[{"seasonNumber":1},{"seasonNumber":2}],
             "mediaInfo":{"status":3,"requests":[{"status":4,"seasons":[{"seasonNumber":1,"status":4}]}]}}
            """)
        http.suspend(pathSuffix: "/tv/42")
        defer { http.resume(pathSuffix: "/tv/42") }
        let window = try seriesWindow(session)
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        await http.waitUntilSuspended(pathSuffix: "/tv/42")
        _ = try await renderedPoint("Hidden Bay", in: host)
        XCTAssertNil(controlFrame("detail-season-requests", in: host))
        let play = try XCTUnwrap(controlFrame("detail-hero-play", in: host))
        let watchlist = try XCTUnwrap(controlFrame("detail-watchlist", in: host))
        http.resume(pathSuffix: "/tv/42")
        try await waitForSeasonRequestStatus("S1 Request Failed", in: host)
        let request = try XCTUnwrap(controlFrame("detail-season-requests", in: host))
        XCTAssertGreaterThan(request.minX, play.maxX)
        XCTAssertEqual(try XCTUnwrap(controlFrame("detail-hero-play", in: host)), play)
        try await wait("Watchlist did not make room") {
            (controlFrame("detail-watchlist", in: host)?.minX ?? 0) >= request.maxX
        }
        XCTAssertEqual(try XCTUnwrap(controlFrame("detail-watchlist", in: host)).width, watchlist.width, accuracy: 1)
        try captureControl(await compositedFixture(window), name: "Mac-Series-Request-Failed")
        window.close()

        http.suspend(pathSuffix: "/tv/42", onRequestNumber: 2)
        let reopened = try seriesWindow(session)
        defer { reopened.close() }
        let content = try XCTUnwrap(reopened.contentView)
        try await waitForSeasonRequestStatus("S1 Request Failed", in: content)
        await http.waitUntilSuspended(pathSuffix: "/tv/42")
    }

    func testSeriesRequestCheckStartsBeforeDetailsLoadAndHeroAppearsTogether() async throws {
        let http = SeerRecordingHTTPClient()
        let details = AsyncStream.makeStream(of: Void.self)
        defer { details.continuation.finish() }
        let session = try await fixture(http, seriesArt: coastArtwork(), provider: .emby, holdingDetails: details.stream)
        http.stub(pathSuffix: "/tv/42", json: #"{"mediaInfo":{"status":2}}"#)
        let window = try seriesWindow(session, providerIDs: ["Tmdb": "42"], revealDeadline: .seconds(60))
        defer { window.close() }
        try await wait("Season status waited for the title details") { http.lastSent(pathSuffix: "/tv/42") != nil }
        let host = try XCTUnwrap(window.contentView)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(controlFrame("detail-watchlist", in: host))
        let play = try XCTUnwrap(controlFrame("detail-hero-play", in: host))
        let early = try await playIsPainted(play, in: window)
        XCTAssertFalse(early, "Play appeared before the buttons beside it")
        let hidden = try await titleBrightness(above: play, in: window)
        details.continuation.finish()
        try await wait("The other buttons never appeared") { self.controlFrame("detail-watchlist", in: host) != nil }
        let deadline = ContinuousClock.now + .seconds(4)
        var painted = try await playIsPainted(play, in: window)
        while !painted, ContinuousClock.now < deadline { painted = try await playIsPainted(play, in: window) }
        XCTAssertTrue(painted, "Play never joined the other buttons")
        var title = hidden
        while title < hidden + 0.2, ContinuousClock.now < deadline { title = try await titleBrightness(above: play, in: window) }
        XCTAssertGreaterThan(title, hidden + 0.2, "The title was on screen before the buttons")
        let settled = try XCTUnwrap(controlFrame("detail-hero-play", in: host))
        XCTAssertEqual(settled.minX, play.minX)
        XCTAssertEqual(settled.minY, play.minY, accuracy: 10, "Play moved further than its entrance")
    }

    func testPlayAppearsAloneWhenDetailsStall() async throws {
        let details = AsyncStream.makeStream(of: Void.self)
        defer { details.continuation.finish() }
        let session = try await fixture(SeerRecordingHTTPClient(), seriesArt: coastArtwork(), provider: .emby, holdingDetails: details.stream)
        let window = try seriesWindow(session)
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        try await wait("Play has no place in the hero") { self.controlFrame("detail-hero-play", in: host) != nil }
        let play = try XCTUnwrap(controlFrame("detail-hero-play", in: host))
        let deadline = ContinuousClock.now + .seconds(4)
        var painted = false
        while !painted, ContinuousClock.now < deadline { painted = try await playIsPainted(play, in: window) }
        XCTAssertTrue(painted, "A stalled server kept Play hidden")
        XCTAssertNil(controlFrame("detail-watchlist", in: host))
        details.continuation.finish()
        try await wait("The other buttons never appeared") { self.controlFrame("detail-watchlist", in: host) != nil }
        let settled = try XCTUnwrap(controlFrame("detail-hero-play", in: host))
        XCTAssertEqual(settled.minX, play.minX)
        XCTAssertEqual(settled.minY, play.minY, accuracy: 10, "Play moved further than its entrance")
    }

    func testSeriesPageShowsNextEpisodeUpcomingSeasonAndFileFormats() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let baseline = MetadataEnrichmentConfig(disabledSources: Set(MetadataEnrichmentConfig.defaultBaseOrder))
        let store = SeriesScheduleStore(directory: nil)
        let series = MediaItem(id: "coast", title: "Coastlines", kind: .series, productionYear: 2025, providerIDs: ["Tmdb": "42"])
        let query = MetadataQuery(series).seriesScoped
        let premiere = Date().addingTimeInterval(86_400)
        await store.store(.init(
            seriesKey: query.enrichmentCacheKey,
            upcomingEpisode: .init(seriesIdentity: .external(source: "tmdb", value: "42"), seasonNumber: 3, episodeNumber: 1,
                                   airDate: premiere, datePrecision: .dateOnly, source: .tvmaze, refreshedAt: Date()),
            refreshedAt: Date(), refreshDueAt: .distantFuture
        ))
        let metadata = MacMetadataRuntime(
            defaults: defaults, baseline: baseline,
            schedules: .init(pipeline: MetadataEnrichmentPipeline(providers: []), store: store), acceptsOnlineLookups: true
        )
        let session = try await fixture(SeerRecordingHTTPClient(), seriesArt: coastArtwork(), provider: .emby, metadata: metadata)
        let window = try seriesWindow(session)
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        _ = try await renderedPoint("Hidden Bay", in: host)
        _ = try await renderedPoint("New season tomorrow", in: host)
        let label = try XCTUnwrap(MediaItem(id: "bay", title: "", kind: .episode, seasonNumber: 1, episodeNumber: 1).seasonEpisodeLabel)
        _ = try await renderedPoint(label, in: host)
        _ = try await renderedPoint("4K", in: host)
        XCTAssertTrue(session.library?.continuing.isEmpty == true)
        try captureControl(await compositedFixture(window), name: "Mac-Series-Next-Episode")
    }

    private func titleBrightness(above play: CGRect, in window: NSWindow) async throws -> CGFloat {
        let image = try await compositedFixture(window)
        let scale = window.backingScaleFactor
        var brightest: CGFloat = 0
        for y in stride(from: play.maxY + 12, to: play.maxY + 150, by: 1) {
            for x in stride(from: play.minX, to: play.minX + 180, by: 1) {
                let color = image.colorAt(x: Int((x - window.frame.minX) * scale), y: Int((window.frame.maxY - y) * scale))
                brightest = max(brightest, color?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0)
            }
        }
        return brightest
    }

    private func playIsPainted(_ play: CGRect, in window: NSWindow) async throws -> Bool {
        let image = try await compositedFixture(window)
        let scale = window.backingScaleFactor
        let shades = try [play.minX - 10, play.minX + 14].map { x in
            try XCTUnwrap(image.colorAt(x: Int((x - window.frame.minX) * scale),
                                        y: Int((window.frame.maxY - play.midY) * scale))?
                .usingColorSpace(.sRGB)).brightnessComponent
        }
        return shades[1] - shades[0] > 0.04
    }

    func testCompleteSeriesNeverShowsARequestButton() async throws {
        for json in [
            #"{"mediaInfo":{"status":5,"seasons":[{"seasonNumber":1,"status":5}]}}"#,
            #"{"mediaInfo":{"status":5}}"#
        ] {
            let http = SeerRecordingHTTPClient()
            let session = try await fixture(http, seriesArt: coastArtwork(), provider: .emby)
            let root = try XCTUnwrap(session.library)
            root.home.setEnabled(false, for: "\(root.account.id):private")
            http.stub(pathSuffix: "/tv/42", json: json)
            http.suspend(pathSuffix: "/tv/42")
            defer { http.resume(pathSuffix: "/tv/42") }
            let window = try seriesWindow(session)
            defer { window.close() }
            let host = try XCTUnwrap(window.contentView)
            await http.waitUntilSuspended(pathSuffix: "/tv/42")
            _ = try await renderedPoint("Hidden Bay", in: host)
            let watchlist = try XCTUnwrap(controlFrame("detail-watchlist", in: host))
            XCTAssertNil(controlFrame("detail-season-requests", in: host))
            http.resume(pathSuffix: "/tv/42")
            let discovery = try XCTUnwrap(root.searchDiscovery)
            try await wait("Season status never arrived") { !discovery.seasonCoverage.isEmpty }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertNil(controlFrame("detail-season-requests", in: host))
            XCTAssertEqual(try XCTUnwrap(controlFrame("detail-watchlist", in: host)), watchlist)
        }
    }

    private func waitForSeasonRequestStatus(_ status: String, in host: NSView) async throws {
        _ = try await detailActionPoint("Season Requests: \(status)", in: host) {
            guard $0.accessibilityIdentifier?() == "detail-season-requests" else { return false }
            let value: Any? = $0.accessibilityValue?()
            return (value as? String ?? $0.accessibilityValueDescription?()) == status
        }
    }

    func testSeriesRequestsWithoutDownloadsRespectTheOpeningLibrary() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http, seriesArt: coastArtwork(), provider: .emby)
        let root = try XCTUnwrap(session.library)
        root.home.setEnabled(false, for: "\(root.account.id):private")
        http.stub(pathSuffix: "/tv/42", json: #"{"mediaInfo":{"status":2}}"#)
        let window = try seriesWindow(session)
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        try await wait("Missing request status without local downloads") { controlFrame("detail-season-requests", in: host) != nil }
        XCTAssertNil(controlFrame("detail-season-download", in: host))
        root.home.setEnabled(false, for: "\(root.account.id):shows")
        try await wait("Hidden library kept its request control") { controlFrame("detail-season-requests", in: host) == nil }
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    func testAvailableDiscoveryMovieFindsPlayableCopyAfterCatalogMiss() async throws {
        let http = SeerRecordingHTTPClient()
        let movie = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let session = try await fixture(http, movie: Data(contentsOf: movie))
        let root = try XCTUnwrap(session.library)
        let scope = try XCTUnwrap(root.searchDiscovery?.audience)
        let item = MediaItem(id: "seer:movie:71", title: "Breakwater", kind: .movie, providerIDs: ["Tmdb": "71"],
                             availability: .processing, locallyValidatedPlayableSource: false)
        http.stub(pathSuffix: "/movie/71", json: #"{"id":71,"mediaInfo":{"status":5}}"#)
        let host = NSHostingView(rootView: MacDiscoverDestination(library: root, route: .init(scope: scope, content: .title(item)))
            .environment(session).macAppearance(root.viewer.appearance)
            .environment(\.accessibilityEnabled, true).environment(\._accessibilityReduceTransparency, true)
            .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = backgroundFixturePanel(size: .init(width: 760, height: 480))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close() }
        _ = try await detailMorePoint(in: host)
        let play = try await detailActionPoint("Play", in: host) { $0.accessibilityIdentifier?() == "detail-hero-play" }
        try click(window, at: play)
        try await wait("Play did not open the library movie") { session.player != nil }
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.request?.reportingIdentity?.0, "copy")
        XCTAssertEqual(player.engine.volume, 0)
        window.contentView = NSHostingView(rootView: MacRootView(session: session))
        try await wait("The library movie did not start") {
            player.state == .playing && player.engine.hasFirstFrameReadyForDisplay
        }
        XCTAssertNotNil(http.lastSent(pathSuffix: "/movie/71"))
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    func testMountedDiscoverySeriesRequestSheetRetriesWithoutSubmitting() async throws {
        let http = SeerRecordingHTTPClient()
        let poster = HStack(spacing: 0) {
            Color(.sRGB, red: 1, green: 1, blue: 0)
            Color(.sRGB, red: 0, green: 0, blue: 1)
        }.frame(width: 160, height: 240)
        let session = try await fixture(http, seriesArt: XCTUnwrap(ImageRenderer(content: poster).nsImage?.tiffRepresentation))
        let root = try XCTUnwrap(session.library)
        let scope = try XCTUnwrap(root.searchDiscovery?.audience)
        let item = MediaItem(id: "seer:series:42", title: "Coastlines", kind: .series,
                             overview: "Tracing the changing edge of the sea.", productionYear: 2025, genres: ["Documentary"],
                             posterURL: root.account.server.baseURL.appendingPathComponent("Images/Coastlines"),
                             availability: .unknown, locallyValidatedPlayableSource: false)
        http.stub(pathSuffix: "/tv/42", json: #"{"seasons":[{"seasonNumber":1,"episodeCount":6}]}"#)
        let host = NSHostingView(rootView: MacDiscoverDestination(library: root, route: .init(scope: scope, content: .title(item)))
            .background { MacPageBackground() }
            .environment(\.accessibilityEnabled, true)
            .environment(session).environment(\.locale, Locale(identifier: "en_US")).macAppearance(root.viewer.appearance))
        host.sizingOptions = []
        let window = heroActionPanel(size: .init(width: 760, height: 480))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let point = try await renderedPoint("Request Seasons", in: host)
        try captureControl(await compositedFixture(window), name: "Mac-Discover-Request-Seasons")
        try click(window, at: point)
        try await waitForSheet(window, open: true)
        let sheet = try XCTUnwrap(window.attachedSheet)
        let content = try XCTUnwrap(sheet.contentView)
        _ = try await renderedPoint("Request All Missing (1)", in: content)
        let requestButton = try await renderedPoint("Request", in: content)
        XCTAssertGreaterThan(requestButton.x, content.bounds.midX)
        try await captureRequestSheet(sheet, name: "Mac-Discover-Requests", minimumArtworkHeight: 48, missingSeason: true)
        http.stub(pathSuffix: "/tv/42", json: "{}", status: 500)
        try await clickRequestControl("requests-refresh", in: sheet)
        let retry = try await renderedPoint("Retry", in: content)
        let season = try await renderedPoint("Season 1", in: content)
        try click(sheet, at: CGPoint(x: requestButton.x, y: season.y))
        XCTAssertNil(http.lastSent(pathSuffix: "/auth/me"))
        http.stub(pathSuffix: "/tv/42", json: #"{"mediaInfo":{"status":5}}"#)
        try click(sheet, at: retry)
        _ = try await renderedPoint("Available on Server", in: content)
        try await clickRequestControl("sheet-close", in: sheet)
        try await waitForSheet(window, open: false)
        try await rendered("No matching title in your libraries.", in: host)
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    func testMountedSeerrSettingsPreparesOnlyTheSelectedAccountAndFollowsProfile() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let root = try XCTUnwrap(session.library)
        let seer = try XCTUnwrap(root.searchDiscovery?.seer)
        http.enqueueStub(pathSuffix: "/status", json: "{}", status: 503)
        http.enqueueStub(pathSuffix: "/status", json: #"{"version":"3.5.2"}"#)
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":1056}"#)
        for service in ["radarr", "sonarr"] {
            http.stub(pathSuffix: "/service/\(service)", json: """
            [{"id":1,"isDefault":true,"is4k":false},{"id":2,"isDefault":true,"is4k":true}]
            """)
        }
        let window = offscreenWindow(size: .init(width: 900, height: 640))
        defer { window.close() }
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .seerr)
            .environment(\.locale, Locale(identifier: "en_US")))
        window.contentView = host
        window.orderFront(nil)
        try await rendered("Sign in again", in: host)
        let retry = try await rendered("Try again", in: host)
        XCTAssertNil(http.lastSent(pathSuffix: "/auth/me"))
        try click(window, at: retry)
        let id = try XCTUnwrap(seer.profileConnections.selected?.id)
        try await wait { seer.preparedRequestOptions(for: id) != nil }
        try await rendered("Movie quality", in: host)
        try await rendered("TV quality", in: host)
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/auth/me") }.count, 1)
        try seer.setRequestDefaults(.init(server: .ask), connectionID: id, isTV: false,
                                    expectedRevision: seer.connectionRevision)
        let original = session.profileID
        session.addProfile(named: "Second", sourceIDs: [root.account.id])
        XCTAssertNotEqual(session.profileID, original)
        XCTAssertFalse(seer.isConfigured)
        XCTAssertEqual(session.viewer?.discovery?.seer.isConfigured, false)
        session.select(profile: original)
        let restored = try XCTUnwrap(session.viewer?.discovery?.seer)
        let connection = try XCTUnwrap(restored.profileConnections.selected)
        XCTAssertEqual(restored.profileConnections.requestDefaults(for: connection, isTV: false).server, .ask)
        XCTAssertEqual(restored.profileConnections.requestDefaults(for: connection, isTV: true).server, .seerr)
    }

    func testSeerrSetupSelectsDiscoveredServerFromRowWhitespaceWithoutSigningIn() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let discovery = try XCTUnwrap(session.viewer?.discovery)
        let seer = discovery.seer
        let connection = try XCTUnwrap(seer.profileConnections.selected)
        try seer.removeConnection(connection.id)
        let url = connection.baseURL
        seer.discoverServers = { _ in AsyncStream { $0.finish() } }
        seer.suggestedAddresses = { [url] }
        seer.discoveryMethods = { _ in .init(initialized: true, localLogin: true) }
        seer.authentication = { SeerAuthentication(baseURL: $0, http: http) }
        http.stub(pathSuffix: "/settings/public", json: #"{"initialized":true,"localLogin":true}"#)
        let host = NSHostingView(rootView: MacSeerSignIn(discovery: discovery, replacing: nil)
            .environment(\.locale, Locale(identifier: "en_US")))
        let window = offscreenWindow(size: .init(width: 520, height: 530))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let server = try await rendered("requests.example.test", in: host)
        try click(window, at: .init(x: 400, y: server.y))
        try await rendered("Change server", in: host)
        XCTAssertEqual(seer.profileConnections.setupServer, SeerServerIdentity(baseURL: url))
        XCTAssertTrue(seer.profileConnections.connections.isEmpty)
        XCTAssertEqual(http.sentPaths, ["/api/v1/settings/public"])
    }

    func testSeerrAccountRowsExpandWithoutChangingTheRequestDestination() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let discovery = try XCTUnwrap(session.viewer?.discovery)
        let seer = discovery.seer
        let first = try XCTUnwrap(seer.profileConnections.selected)
        try seer.saveAccount(.init(baseURL: first.baseURL, credential: .apiKey(key: "fixture", userID: 10, userName: "Taylor"),
                                   user: .init(id: 10, name: "Taylor")),
                             expectedProfileID: session.profileID, expectedRevision: seer.connectionRevision)
        http.stub(pathSuffix: "/status", json: #"{"version":"3.5.2"}"#)
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":32}"#)
        http.stub(pathSuffix: "/user", json: #"{"results":[{"id":10,"displayName":"Taylor"}]}"#)
        let host = NSHostingView(rootView: MacSeerSettings(discovery: discovery)
            .formStyle(.grouped).environment(\.locale, Locale(identifier: "en_US"))
            .environment(\._accessibilityReduceMotion, true)
            .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 600, height: 600))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let row = try await rendered("Taylor", in: host)
        let collapsed = try await rendered("Add account", in: host)
        XCTAssertNil(http.lastSent(pathSuffix: "/user"))
        try click(window, at: .init(x: 420, y: row.y))
        try await rendered("Request as", in: host)
        XCTAssertTrue(seer.profileConnections.offersChoice)
        XCTAssertEqual(seer.profileConnections.selected?.id, first.id)
        try click(window, at: row)
        let restored = try await rendered("Add account", in: host)
        XCTAssertEqual(restored.y, collapsed.y, accuracy: 3)
        let picker = try await rendered("Ask each time", in: host)
        try await selectMenuItem("Viewer", replacing: "Ask each time", in: window, at: picker,
                                 choices: ["Ask each time", "Viewer", "Taylor"])
        try await rendered("Sign in again", in: host)
        XCTAssertFalse(seer.profileConnections.offersChoice)
        XCTAssertEqual(seer.profileConnections.selected?.id, first.id)
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    private func mountMissingSeerrChoices() async throws -> (MacSession, SeerRecordingHTTPClient, NSWindow) {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let discovery = try XCTUnwrap(session.viewer?.discovery)
        let seer = discovery.seer
        let original = session.profileID
        let connection = try XCTUnwrap(seer.profileConnections.selected)
        let id = connection.id
        try seer.saveAccount(.init(baseURL: connection.baseURL,
                                   credential: .apiKey(key: "fixture", userID: 10, userName: "Former viewer"),
                                   user: .init(id: 10, name: "Former viewer")),
                             expectedProfileID: original, expectedRevision: seer.connectionRevision, replacing: id)
        let missingMovie = SeerRequestDefaults(server: .fixed(serverID: 99, is4k: false, profileID: nil),
                                               quality: .fixed(serverID: 99, is4k: false, profileID: 1))
        let missingTV = SeerRequestDefaults(server: .fixed(serverID: 7, is4k: false, profileID: nil),
                                            quality: .fixed(serverID: 7, is4k: false, profileID: 99))
        try seer.setRequestDefaults(missingMovie, connectionID: id, isTV: false, expectedRevision: seer.connectionRevision)
        try seer.setRequestDefaults(missingTV, connectionID: id, isTV: true, expectedRevision: seer.connectionRevision)
        http.stub(pathSuffix: "/status", json: #"{"version":"3.5.2"}"#)
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8224}"#)
        http.stub(pathSuffix: "/user", json: #"{"results":[{"id":3,"displayName":"Avery"},{"id":5,"displayName":"Jordan"}]}"#)
        http.stub(pathSuffix: "/service/radarr", json: #"[{"id":1,"name":"Home","isDefault":true},{"id":4,"name":"Archive"}]"#)
        http.stub(pathSuffix: "/service/sonarr", json: #"[{"id":7,"name":"Series","isDefault":true},{"id":8,"name":"Other"}]"#)
        for (path, server) in [("radarr", 1), ("radarr", 4), ("sonarr", 7)] {
            http.stub(pathSuffix: "/\(path)/\(server)", json: """
            {"server":{"id":\(server)},"profiles":[{"id":1,"name":"HD"},{"id":2,"name":"Remux"}]}
            """)
        }
        let host = NSHostingView(rootView: MacSeerSettings(discovery: discovery)
            .formStyle(.grouped).environment(\.locale, Locale(identifier: "en_US"))
            .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 600, height: 600))
        window.contentView = host
        window.orderBack(nil)
        addTeardownBlock { @MainActor in window.close() }
        try await wait { seer.preparedRequestOptions(for: id) != nil }
        try await rendered("TV quality", in: host)
        let current = try XCTUnwrap(seer.profileConnections.selected)
        XCTAssertEqual(current.configuredUserID, 10)
        XCTAssertEqual(seer.profileConnections.requestDefaults(for: current, isTV: false), missingMovie)
        XCTAssertEqual(seer.profileConnections.requestDefaults(for: current, isTV: true), missingTV)
        return (session, http, window)
    }

    func testSeerrMenusKeepMissingChoicesDisabledUntilReplaced() async throws {
        let (session, http, window) = try await mountMissingSeerrChoices()
        let host = try XCTUnwrap(window.contentView)
        let seer = try XCTUnwrap(session.viewer?.discovery?.seer)
        let id = try XCTUnwrap(seer.profileConnections.selected?.id)
        func defaults(tv: Bool) throws -> SeerRequestDefaults {
            let current = try XCTUnwrap(seer.profileConnections.selected)
            return seer.profileConnections.requestDefaults(for: current, isTV: tv)
        }
        let missingTV = try defaults(tv: true)
        let standard = ["Seerr default", "Ask each time"]
        let server = CGPoint(x: 554, y: try await rendered("Movie server", in: host).y)
        let quality = CGPoint(x: 554, y: try await rendered("TV quality", in: host).y)
        let requester = CGPoint(x: 554, y: try await rendered("Request as", in: host).y)
        try await selectMenuItem("Archive", replacing: "Unavailable", in: window, at: server,
                                 choices: standard + ["Home", "Archive"])
        try await wait { seer.preparedRequestOptions(for: id) != nil }
        try await rendered("Archive", in: host)
        let archive = SeerRequestSelection.fixed(serverID: 4, is4k: false, profileID: nil)
        XCTAssertEqual(try defaults(tv: false), .init(server: archive))
        XCTAssertEqual(try defaults(tv: true), missingTV)
        try await selectMenuItem("Remux", replacing: "Unavailable", in: window, at: quality,
                                 choices: standard + ["HD", "Remux"])
        try await wait { seer.preparedRequestOptions(for: id) != nil }
        try await rendered("Remux", in: host)
        let series = SeerRequestSelection.fixed(serverID: 7, is4k: false, profileID: 2)
        XCTAssertEqual(try defaults(tv: true), .init(server: missingTV.server, quality: series))
        XCTAssertEqual(try defaults(tv: false), .init(server: archive))
        http.stub(pathSuffix: "/auth/me", json: #"{"id":3,"permissions":8224}"#)
        try await selectMenuItem("Avery", replacing: "Former viewer", in: window, at: requester,
                                 choices: ["Admin", "Avery", "Jordan"])
        try await wait { seer.preparedRequestOptions(for: id) != nil }
        try await rendered("Request as", in: host)
        try await selectMenuItem("Avery", replacing: "Avery", in: window, at: requester,
                                 choices: ["Admin", "Avery", "Jordan"])
        XCTAssertEqual(seer.profileConnections.selected?.configuredUserID, 3)
        XCTAssertEqual(try defaults(tv: false), .init())
        XCTAssertEqual(try defaults(tv: true), .init())
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    func testSeerrMenusRejectSelectionsFromARetiredProfile() async throws {
        for (row, checked, replacement) in [
            ("Request as", "Former viewer", "Jordan"), ("Movie server", "Unavailable", "Archive"),
            ("TV quality", "Unavailable", "Remux")
        ] {
            let (session, http, window) = try await mountMissingSeerrChoices()
            let original = session.profileID
            let discovery = try XCTUnwrap(session.viewer?.discovery)
            let account = try XCTUnwrap(session.library?.account.id)
            let before = discovery.seer.profileConnections
            let connection = try XCTUnwrap(before.selected)
            let point = CGPoint(x: 554, y: try await rendered(row, in: XCTUnwrap(window.contentView)).y)
            try await choose(replacement, inspect: { menu in
                XCTAssertEqual(menu.items.filter { $0.state == .on }.map(\.title), [checked])
                session.addProfile(named: "Guest", sourceIDs: [account])
                XCTAssertNotEqual(session.profileID, original)
                XCTAssertFalse(discovery.authorized)
            }) { try click(window, at: point) }
            XCTAssertEqual(session.viewer?.discovery?.seer.isConfigured, false)
            session.select(profile: original)
            let restored = try XCTUnwrap(session.viewer?.discovery?.seer.profileConnections)
            let current = try XCTUnwrap(restored.selected)
            XCTAssertEqual(current.id, connection.id)
            XCTAssertEqual(current.configuredUserID, connection.configuredUserID)
            for tv in [false, true] {
                XCTAssertEqual(restored.requestDefaults(for: current, isTV: tv), before.requestDefaults(for: connection, isTV: tv))
            }
            XCTAssertNil(http.lastSent(pathSuffix: "/request"))
        }
    }

    func testMountedCinemaRequestOnlySubmitsVerifiedAdvertisedMovieAfterRetry() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let clip = try MacPlayer(url: url, title: "Trailer")
        clip.volume = 0
        defer { clip.stop() }
        let item = MediaItem(id: "seer:movie:17", title: "Moonbeam", kind: .movie,
                             providerIDs: ["Tmdb": "17"], locallyValidatedPlayableSource: false)
        http.enqueueStub(pathSuffix: "/movie/17", json: "{}", status: 503)
        http.enqueueStub(pathSuffix: "/movie/17", json: #"{"id":17}"#)
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":32}"#)
        http.stub(pathSuffix: "/request", json: #"{"id":71,"media":{"tmdbId":17,"status":2}}"#, status: 201)
        let actions = try XCTUnwrap(MacCinemaMovieActions(advertised: item, session: session, clip: clip, isCurrent: { true }))
        let host = NSHostingView(rootView: MacCinemaActionBar(actions: actions)
            .frame(width: 460, height: 100).environment(\.locale, Locale(identifier: "en_US")))
        let window = offscreenWindow(size: .init(width: 460, height: 100))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try await rendered("Refresh status", in: host)
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
        try click(window, at: .init(x: 230, y: 50))
        try await rendered("Request", in: host)
        try click(window, at: .init(x: 230, y: 50))
        try await wait { http.lastSent(pathSuffix: "/request") != nil && !actions.interacting }
        XCTAssertEqual(http.lastSent(pathSuffix: "/request")?.json?["mediaId"] as? Int, 17)
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/request") }.count, 1)
        try await rendered("Requested", in: host)
    }

    func testRetiringTheClipDuringPermissionLookupDoesNotSendARequest() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let clip = try MacPlayer(url: url, title: "Trailer")
        clip.volume = 0
        defer { clip.stop(); http.resume(pathSuffix: "/auth/me") }
        let item = MediaItem(id: "seer:movie:17", title: "Moonbeam", kind: .movie,
                             providerIDs: ["Tmdb": "17"], locallyValidatedPlayableSource: false)
        http.stub(pathSuffix: "/movie/17", json: #"{"id":17}"#)
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":32}"#)
        http.suspend(pathSuffix: "/auth/me")
        var current = true
        let actions = try XCTUnwrap(MacCinemaMovieActions(advertised: item, session: session, clip: clip) { current })
        let host = NSHostingView(rootView: MacCinemaActionBar(actions: actions)
            .frame(width: 460, height: 100).environment(\.locale, Locale(identifier: "en_US")))
        let window = offscreenWindow(size: .init(width: 460, height: 100))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try await rendered("Request", in: host)
        try click(window, at: .init(x: 230, y: 50))
        try await wait { http.lastSent(pathSuffix: "/auth/me") != nil }
        current = false
        http.resume(pathSuffix: "/auth/me")
        try await wait { !actions.interacting }
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    func testCancelledDestinationDoesNotSubmitOrLeaveContinuationForNextViewer() async throws {
        let http = SeerRecordingHTTPClient()
        let session = try await fixture(http)
        let discovery = try XCTUnwrap(session.library?.searchDiscovery)
        let service = discovery.seer
        let url = try XCTUnwrap(URL(string: "https://other.example.test/"))
        try service.saveAccount(.init(baseURL: url, credential: .apiKey(key: "fixture", userID: nil, userName: "Other"),
                                      user: .init(id: 1, name: "Other")),
                                expectedProfileID: session.profileID, expectedRevision: service.connectionRevision)
        let scope = try XCTUnwrap(discovery.audience)
        http.stub(pathSuffix: "/movie/17", json: "{}")
        let item = MediaItem(id: "seer:movie:17", title: "Moonbeam", kind: .movie, locallyValidatedPlayableSource: false)
        let state = MacRequestState()
        await state.refresh(item, discovery: discovery, scope: scope)
        let task = Task { await state.submit(item, seasons: nil, discovery: discovery, scope: scope) }
        defer { task.cancel() }
        try await wait { service.pendingDestination != nil }
        task.cancel()
        await task.value
        XCTAssertNil(service.requestPickerID)
        XCTAssertNil(service.pendingDestination)
        XCTAssertFalse(state.submitting)
        XCTAssertNil(state.failure)
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    private func wait(_ message: String = "Fixture did not reach expected state", line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { XCTFail(message, line: line); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

@MainActor
extension XCTestCase {
    @discardableResult
    func rendered(_ title: String, in host: NSView) async throws -> CGPoint {
        let deadline = ContinuousClock.now + .seconds(6)
        var labels: [String] = []
        repeat {
            try await Task.sleep(for: .milliseconds(40))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let request = VNRecognizeTextRequest()
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
            labels = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
            if let match = request.results?.first(where: {
                $0.topCandidates(1).first?.string.localizedCaseInsensitiveContains(title) == true
            }) {
                return CGPoint(x: match.boundingBox.midX * host.bounds.width, y: match.boundingBox.midY * host.bounds.height)
            }
        } while ContinuousClock.now < deadline
        XCTFail("Missing \(title) in \(labels)")
        throw CancellationError()
    }
}

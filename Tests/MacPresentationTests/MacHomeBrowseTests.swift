import CoreModels
import FeatureAuthCore
import FeatureLiveTVCore
import HomeBrowseKit
import ProviderPlex
import SwiftUI
import Vision
import XCTest
@testable import AppShellMac
@testable import EnginePlozzigenMac

@MainActor
final class MacHomeBrowseTests: XCTestCase {
    private func session(at address: URL, users: [String], widgets: HomeWidgetStore? = nil) throws -> MacSession {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore(), homeWidgetStore: widgets)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        for id in users {
            session.choosingServer = true
            let server = MediaServer(id: id, name: id, baseURL: address, provider: .jellyfin)
            try session.connect(UserSession(server: server, userID: id, userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        }
        session.choosingServer = false
        return session
    }

    func testDesktopEligibilityUsesLoadedCardsNotProviderContinuation() throws {
        let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.recentlyAdded) })
        let items = (0..<11).map { MediaItem(id: "\($0)", title: "Film \($0)", kind: .movie) }
        var row = HomeRow(kind: .recentlyAdded, items: Array(items.prefix(10)))
        row.hasMore = true
        XCTAssertFalse(MacHomeBrowseRoute.supports(.init(choice: choice, source: .home(row))))
        row.items = items
        row.hasMore = false
        XCTAssertTrue(MacHomeBrowseRoute.supports(.init(choice: choice, source: .home(row))))
        row.failure = .accessRestricted
        XCTAssertFalse(MacHomeBrowseRoute.supports(.init(choice: choice, source: .home(row))))
    }

    func testHistoryRenewalKeepsQueryOnlyForSameViewerAndAuthority() throws {
        let session = try session(at: XCTUnwrap(URL(string: "https://fixture.invalid")), users: ["viewer"])
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let history = library.playback.trackerWatchHistory
        history.setEnabled(true)
        let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.continueWatching) })
        let items = (0..<12).map {
            MediaItem(id: "\($0)", title: "Film \($0)", kind: .movie).taggingSource(library.account.id)
        }
        let row = HomePresentationRow(choice: choice, source: .home(.init(kind: .continueWatching, items: items)))
        let route = try XCTUnwrap(MacHomeBrowseRoute(row: row, title: Text("Watching"), library: library, session: session))
        let previous = route.model
        previous.query.media = .movies
        history.replace(snapshots: [try TrackerHistorySnapshot(
            trackerID: "trakt", connectionID: "viewer",
            observations: [.init(recordID: "entry", kind: .movie, identities: [.external(source: "tmdb", value: "12")],
                                 fact: .pausedPercentage(percent: 42, updatedAt: nil))], expectedCount: 1)])
        route.refreshHistory(in: library)
        XCTAssertFalse(route.model === previous)
        XCTAssertEqual(route.model.query.media, .movies)
        XCTAssertTrue(route.model.scopeIsCurrent)
        XCTAssertTrue(route.model.items.isEmpty)
        history.setEnabled(false)
        route.refreshHistory(in: library)
        XCTAssertFalse(route.model.scopeIsCurrent)
    }

    func testUpcomingHomeLayoutsKeepReleaseInformationInTheRightSurface() async throws {
        let backdrop = try XCTUnwrap(ImageRenderer(content: LinearGradient(
            colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing
        ).frame(width: 560, height: 315)).nsImage?.tiffRepresentation)
        let logo = try XCTUnwrap(ImageRenderer(content: Text(verbatim: "ORBIT")
            .font(.system(size: 56, weight: .black)).foregroundStyle(.white)).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            .init(headers: ["Content-Type": "image/tiff"], body: request.target == "/logo" ? logo : backdrop)
        }
        addTeardownBlock { await server.stop() }
        let address = try await server.start()
        let session = try session(at: address, users: ["viewer"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        root.viewer.cards.style = .borderless
        root.viewer.cards.captions.setOverride(.show, for: .home)
        let picture = address.appendingPathComponent("artwork")
        let wordmark = address.appendingPathComponent("logo")
        _ = try await root.artwork.image(url: picture, maxPixels: 560, library: root)
        let bitmap = try await root.artwork.image(url: wordmark, maxPixels: 920, library: root)
        let prepared = try XCTUnwrap(MacPreparedLogo.samples.sample(for: bitmap))
        await prepared.resolve()
        XCTAssertNotNil(prepared.value)
        let date = Date.now.addingTimeInterval(35 * 86_400)
        let release = try XCTUnwrap(UpcomingReleaseBuilder.movies(
            [.init(kind: .digital, date: date, regionCode: "US")],
            for: MediaItem(id: "film", title: "Orbit", kind: .movie, productionYear: 1997,
                           posterURL: picture, backdropURL: picture, logoURL: wordmark,
                           allowsTitleBasedMetadataMatching: false),
            interests: [.watchlist], regionCode: "US"
        ).first)
        let locale = Locale(identifier: "en_US")
        let month = date.formatted(.dateTime.locale(locale).month(.abbreviated))
        let window = offscreenWindow(size: .init(width: 300, height: 540))
        window.orderBack(nil)
        defer { window.close() }
        for style in [nil, .poster, .landscape, .featured] as [CollectionSection.CardStyle?] {
            var height: CGFloat = 0
            let host = NSHostingView(rootView: MacUpcomingCard(release: release, appearance: .init(style: style))
                .frame(width: 280)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .frame(width: 300, height: 540)
                .background(Color.black)
                .environment(\.colorScheme, .dark)
                .environment(\.locale, locale)
                .environment(session))
            host.sizingOptions = []
            window.contentView = host
            try await wait { host.layoutSubtreeIfNeeded(); return height > 0 }
            let request = VNRecognizeTextRequest()
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: XCTUnwrap(renderedShelf(host).cgImage)).perform([request])
            let text = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ") ?? ""
            try capture(host, "Upcoming-\(style?.rawValue ?? "default")")
            let overlay = style == nil || style == .featured
            XCTAssertTrue(text.contains(overlay ? "ORBIT" : "Orbit"), text)
            if overlay { XCTAssertFalse(text.contains("Orbit"), text) }
            XCTAssertTrue(text.localizedCaseInsensitiveContains(month), text)
            XCTAssertTrue(text.contains("Digital"), text)
            XCTAssertFalse(text.contains("1997"), text)
            switch style {
            case nil: XCTAssertEqual(height, 210, accuracy: 1)
            case .featured: XCTAssertEqual(height, 280 / CollectionSection.CardStyle.featured.macAspect, accuracy: 1)
            case .poster: XCTAssertGreaterThan(height, 420)
            case .landscape: XCTAssertGreaterThan(height, 157.5)
            }
            if let style, style != .featured {
                root.viewer.cards.captions.setOverride(.hide, for: .home)
                try await wait {
                    host.layoutSubtreeIfNeeded()
                    return abs(height - 280 / style.macAspect) < 1
                }
                root.viewer.cards.captions.setOverride(.show, for: .home)
            }
        }
    }

    func testWidgetReencodesSeriesArtworkWithoutProtectedStillsOrProviderURLs() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HomeWidgetStore(directory: directory)
        let image = ImageRenderer(content: Color.indigo.frame(width: 560, height: 280))
        let data = try XCTUnwrap(image.nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            guard request.target.hasPrefix("/series") else { return .init(status: 404) }
            return .init(headers: ["Content-Type": "image/tiff"], body: data)
        }
        addTeardownBlock { await server.stop() }
        let address = try await server.start()
        let session = try session(at: address, users: ["viewer"], widgets: store)
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        try session.moveSetup(root.viewer, to: .lockOffer)
        try session.moveSetup(root.viewer, to: nil)
        root.viewer.spoilers.settings = .init(isEnabled: true, mode: .blur)
        let scope = try XCTUnwrap(session.homeWidgetScope)
        session.homeWidgets.authorize(scope)
        let still = address.appendingPathComponent("series-still")
        let alias = still.appending(queryItems: [.init(name: "maxWidth", value: "400")])
        let safe = address.appendingPathComponent("series").appending(queryItems: [.init(name: "token", value: "fixture")])
        let item = MediaItem(id: "episode", title: "Secret outcome", kind: .episode, parentTitle: "Orbit",
                             seasonNumber: 2, episodeNumber: 3, posterURL: still, seriesPosterURL: alias,
                             backdropURL: still, fallbackArtworkURL: safe, sourceAccountID: root.account.id)
        _ = try await root.artwork.image(url: alias, maxPixels: 560, library: root)
        await session.publishWidgets(.init(scope: scope, watching: [item], upcoming: [], language: "en"), in: root)
        let card = try XCTUnwrap(store.loadCurrent()?.watching.first)
        XCTAssertEqual(card.title, "Orbit")
        XCTAssertEqual(card.subtitle, item.seasonEpisodeLabel)
        let bytes = try XCTUnwrap(card.artwork)
        XCTAssertEqual(Array(bytes.prefix(2)), [0xff, 0xd8])
        XCTAssertEqual(NSBitmapImageRep(data: bytes)?.pixelsWide, 320)
        XCTAssertNotNil(root.artwork.cachedBitmap(safe, maxPixels: 320, blurred: false))
        let encoded = String(decoding: try JSONEncoder().encode(card), as: UTF8.self)
        for secret in ["fixture", "series-still", "127.0.0.1", item.title] { XCTAssertFalse(encoded.contains(secret)) }
    }

    func testWideLightUpcomingCardsRejectCachedEpisodeStillsDisguisedAsSeriesArt() async throws {
        func image(_ color: Color) throws -> Data {
            try XCTUnwrap(ImageRenderer(content: color.frame(width: 560, height: 315)).nsImage?.tiffRepresentation)
        }
        let series = try image(.blue)
        let still = try image(.red)
        let server = try LoopbackHTTPServer { request in
            .init(headers: ["Content-Type": "image/tiff"], body: request.target == "/series" ? series : still)
        }
        addTeardownBlock { await server.stop() }
        let address = try await server.start()
        let session = try session(at: address, users: ["viewer"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        root.viewer.appearance.theme = .light
        root.viewer.cards.style = .borderless
        root.viewer.cards.captions.setOverride(.show, for: .home)
        root.viewer.spoilers.settings = .init(isEnabled: true, mode: .placeholder)
        let original = address.appendingPathComponent("still")
        let resized = original.appending(queryItems: [.init(name: "maxWidth", value: "400")])
        let safe = address.appendingPathComponent("series")
        for url in [resized, safe] {
            _ = try await root.artwork.image(url: url, maxPixels: 560, library: root)
        }
        let date = Date.now.addingTimeInterval(35 * 86_400)
        let episode = UpcomingEpisode(seriesIdentity: .external(source: "tvdb", value: "12"),
                                      seasonNumber: 2, episodeNumber: 3, airDate: date,
                                      datePrecision: .dateOnly, source: .tvmaze, refreshedAt: .now)
        let item = MediaItem(id: "episode", title: "Betrayal", kind: .episode, parentTitle: "Orbit",
                             seasonNumber: 2, episodeNumber: 3, posterURL: original, seriesPosterURL: safe,
                             backdropURL: original, fallbackArtworkURL: resized,
                             logoURL: address.appendingPathComponent("logo"), allowsTitleBasedMetadataMatching: false)
        let release = try XCTUnwrap(UpcomingReleaseBuilder.episodes([episode], for: item).first)
        let styles: [CollectionSection.CardStyle?] = [nil, .poster, .landscape, .featured]
        let host = NSHostingView(rootView: HStack(alignment: .top, spacing: 20) {
            ForEach(styles, id: \.self) { style in
                MacUpcomingCard(release: release, appearance: .init(style: style)).frame(width: 280)
            }
        }
        .padding(30).background(Color.white).environment(session).macAppearance(root.viewer.appearance)
        .environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 1240, height: 560))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let frame = try renderedShelf(host)
        let scale = frame.pixelsWide / 1240
        for (index, style) in styles.enumerated() {
            let pixel = try XCTUnwrap(frame.colorAt(x: (170 + index * 300) * scale, y: 100 * scale)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(pixel.blueComponent - pixel.redComponent, 0.4, style?.rawValue ?? "default")
        }
        let request = VNRecognizeTextRequest()
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: XCTUnwrap(frame.cgImage)).perform([request])
        let text = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ") ?? ""
        XCTAssertTrue(text.contains("Orbit"), text)
        XCTAssertFalse(text.localizedCaseInsensitiveContains(item.title), text)
        let paths = await server.requests.map(\.target)
        XCTAssertFalse(paths.contains("/still") || paths.contains("/logo"), "\(paths)")
        try capture(host, "Upcoming-Light-Wide-Protected")
    }

    func testUpcomingEditorUsesTheReleaseCardAtBothPreviewWidths() async throws {
        let session = try session(at: XCTUnwrap(URL(string: "https://fixture.invalid")), users: ["viewer"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        let releases = UpcomingReleaseBuilder.movies(
            [.init(kind: .digital, date: Date.now.addingTimeInterval(86_400), regionCode: "US")],
            for: MediaItem(id: "film", title: "Orbit", kind: .movie, allowsTitleBasedMetadataMatching: false),
            interests: [.watchlist], regionCode: "US"
        )
        await root.upcoming.refresh(scope: root.releaseScope, namespace: root.viewer.namespace, isCurrent: { true }) {
            .init(releases: releases)
        }
        let window = offscreenWindow(size: .init(width: 460, height: 400))
        window.orderBack(nil)
        defer { window.close() }
        for width: CGFloat in [214, 412] {
            var height: CGFloat = 0
            let host = NSHostingView(rootView: MacUpcomingPreview(library: root, categories: [.movies], appearance: .init())
                .frame(width: width)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .environment(session))
            host.sizingOptions = []
            window.contentView = host
            try await wait { host.layoutSubtreeIfNeeded(); return height > 0 }
            let count: CGFloat = width == 214 ? 1 : 2
            let poster = MacRailLayout(width: width, scale: 1, gap: 12)
            let expected = (width - poster.cardWidth / 4) / count - 12
            XCTAssertEqual(height, expected * 0.75, accuracy: 1)
        }
    }

    func testUpcomingHomeAndAgendaMountOffscreenAndRecheckAtTheAirTime() async throws {
        let session = try session(at: XCTUnwrap(URL(string: "https://fixture.invalid")), users: ["viewer"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        root.loaded = true
        root.hero.settings.isEnabled = false
        let now = try XCTUnwrap(Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()))
        let date = now.addingTimeInterval(60)
        let series = MediaItem(id: "series", title: "Series", kind: .series).taggingSource(root.account.id)
        let episode = UpcomingEpisode(seriesIdentity: .external(source: "tvdb", value: "12"),
                                      seasonNumber: 2, episodeNumber: 2, airDate: date,
                                      datePrecision: .dateAndTime, source: .tvmaze, refreshedAt: now)
        let releases = UpcomingReleaseBuilder.episodes([episode], for: series, interests: [.watching])
        await root.upcoming.refresh(scope: root.releaseScope, namespace: root.viewer.namespace, isCurrent: { true }) {
            UpcomingFeedSnapshot(releases: releases)
        }
        XCTAssertEqual(root.nextReleaseBoundary(after: now), date)
        XCTAssertTrue(root.upcoming.homeReleases(now: date).upcoming.isEmpty)
        XCTAssertEqual(root.upcoming.visibleReleases, releases)
        let window = offscreenWindow(size: .init(width: 820, height: 560))
        let host = NSHostingView(rootView: NavigationStack {
            MacUpcomingPage(library: root).background(Color.teal)
        }.environment(session).macAppearance(root.viewer.appearance))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try await wait { host.layoutSubtreeIfNeeded(); return !host.subviews.isEmpty }
        try capture(host, "Upcoming")
        let busy = releases + (1...3).flatMap { index in
            UpcomingReleaseBuilder.movies(
                [.init(kind: .digital, date: date, regionCode: "US")],
                for: MediaItem(id: "film\(index)", title: "Film \(index)", kind: .movie, allowsTitleBasedMetadataMatching: false),
                interests: [.watchlist], regionCode: "US"
            )
        }
        await root.upcoming.refresh(scope: root.releaseScope, namespace: root.viewer.namespace, force: true, isCurrent: { true }) {
            UpcomingFeedSnapshot(releases: busy)
        }
        XCTAssertEqual(root.upcoming.visibleReleases.count, 4)
        root.upcoming.layout = .month
        try await wait {
            host.layoutSubtreeIfNeeded()
            let request = VNRecognizeTextRequest()
            try VNImageRequestHandler(cgImage: XCTUnwrap(renderedShelf(host).cgImage)).perform([request])
            let text = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ") ?? ""
            return text.contains(date.formatted(.dateTime.month(.wide).year()))
                && text.contains("Film 1") && text.contains("Film 3")
        }
        let frame = try renderedShelf(host)
        var tinted = 0
        for row in 30..<80 {
            for column in 10..<55 {
                let pixel = try XCTUnwrap(frame.colorAt(x: column * frame.pixelsWide / 100,
                                                        y: row * frame.pixelsHigh / 100)?.usingColorSpace(.sRGB))
                if pixel.greenComponent - pixel.redComponent > 0.2 { tinted += 1 }
            }
        }
        XCTAssertGreaterThan(tinted, 50 * 45 * 3 / 4)
        try capture(host, "Upcoming Month")
        XCTAssertNil(session.player)
    }

    func testRecommendedLibraryUsesOnlyTheSelectedServerAndRetainsRecentTitlesWhenHubsFail() async throws {
        let server = try LoopbackHTTPServer { request in
            if request.target.hasPrefix("/Users/west/Items/Latest"), request.target.contains("ParentId=films") {
                return .json(#"[{"Id":"same","Name":"West Film","Type":"Movie"}]"#)
            }
            if request.target.hasPrefix("/Movies/Recommendations") { return .init(status: 503) }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let session = try session(at: await server.start(), users: ["west", "east"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        let owner = try XCTUnwrap(([root] + root.additional).first { $0.account.userID == "west" })
        let section = MediaLibrary(id: "films", title: "Cinema", kind: .movie, sourceAccountID: owner.account.id)
        let result = try await root.recommendations(in: section, from: owner, retaining: [])
        let recent = try XCTUnwrap(result.rows.first { $0.id == "recentlyAdded" }?.items.first)
        XCTAssertEqual(recent.sourceAccountID, owner.account.id)
        XCTAssertEqual(recent.libraryID, "films")
        XCTAssertEqual(recent.title, "West Film")
        let requests = await server.requests
        XCTAssertFalse(requests.contains { $0.target.contains("east") })
        XCTAssertNotNil(result.failure)
        root.home.setEnabled(false, for: "\(owner.account.id):films")
        do {
            _ = try await root.recommendations(in: section, from: owner, retaining: result.rows)
            XCTFail("A hidden library must withdraw its retained titles")
        } catch AppError.accessRestricted {}
        let finalCount = await server.requests.count
        XCTAssertEqual(finalCount, requests.count)
    }

    func testMatchedHomeLoadsServerOrderAndRestoresItAfterCustomAndCombinedRows() async throws {
        let server = try LoopbackHTTPServer { request in
            switch request.target.prefix(while: { $0 != "?" }) {
            case "/DisplayPreferences/usersettings":
                return .json("""
                {"CustomPrefs":{"homesection0":"latestmedia","homesection1":"resume","homesection2":"librarybuttons",
                "homesection3":"none","homesection4":"none","homesection5":"none","homesection6":"none"}}
                """)
            case "/Users/west/Views":
                return .json(#"{"Items":[{"Id":"films","Name":"Cinema","CollectionType":"movies"}]}"#)
            case "/Users/west/Items/Latest" where request.target.contains("ParentId=films"):
                let movies = (1...24).map { #"{"Id":"m\#($0)","Name":"Film \#($0)","Type":"Movie"}"# }
                return .json("[\(movies.joined(separator: ","))]")
            default: return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        addTeardownBlock { await server.stop() }
        let session = try session(at: await server.start(), users: ["west"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        root.hero.settings.isEnabled = false
        let window = offscreenWindow(size: .init(width: 960, height: 640))
        window.contentView = NSHostingView(rootView: MacRootView(session: session))
        window.orderBack(nil)
        defer { window.close() }
        let home = root.home
        let row = HomeRowID.server(accountID: root.account.id, section: "web:0:latestmedia:films")
        func enabled() -> [HomeRowID] { home.visibility.rowSections(choices: MacHome.choices(for: root)).enabled }
        try await wait { root.loaded && root.homePresentations(saved: []).contains { $0.id == row && $0.showsHomeMedia } }
        XCTAssertEqual(enabled(), [row, .global(.continueWatching), .global(.upcoming), .libraries])
        let shelf = try XCTUnwrap(root.homePresentations(saved: []).first { $0.id == row })
        XCTAssertEqual(shelf.choice.title, "Cinema")
        let route = try XCTUnwrap(MacHomeBrowseRoute(row: shelf, title: Text("Cinema"), library: root, session: session))
        await route.model.load()
        XCTAssertEqual(route.model.items.count, 24)
        XCTAssertTrue(route.model.items.allSatisfy { $0.sourceAccountID == root.account.id && $0.libraryID == "films" })
        home.setHomeRowName("Premieres", for: row)
        XCTAssertEqual(home.rowPreset, .matchServer)
        let choices = MacHome.choices(for: root)
        var sections = home.visibility.rowSections(choices: choices)
        sections.enabled.swapAt(0, 1)
        home.applyRows(sections, choices: choices)
        XCTAssertEqual(home.rowPreset, .custom)
        XCTAssertEqual(enabled(), [.global(.continueWatching), row, .global(.upcoming), .libraries])
        let restored = MacViewer(profileID: root.profileID, defaults: root.viewer.defaults)
        XCTAssertEqual(restored.home.visibility.rowCustomization?.availableServerRows.first?.id, row)
        XCTAssertEqual(MacViewer(profileID: "other", defaults: root.viewer.defaults).home.rowPreset, .matchServer)
        home.useRowDefaults(.combined)
        try await wait { root.shelves.serverRows.isEmpty && enabled().contains(.global(.recentlyAdded)) }
        XCTAssertFalse(enabled().contains(row))
        home.useRowDefaults(.matchServer)
        try await wait { enabled().first == row && root.shelves.serverRows.first?.items.first?.id == "m1" }
        XCTAssertEqual(home.visibility.homeRowName(for: row), "Premieres")
        home.setEnabled(false, for: "\(root.account.id):films")
        try await wait { !enabled().contains(row) && root.shelves.serverRows.isEmpty }
        XCTAssertFalse(route.model.scopeIsCurrent)
        XCTAssertNil(MacHomeBrowseRoute(row: shelf, title: Text("Cinema"), library: root, session: session))
    }

    func testPartialLayoutFailureKeepsHealthyRowsAndRetriesOnlyInTheActiveProfile() async throws {
        actor Layout {
            var available = false
            func recover() { available = true }
        }
        let east = Layout()
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("/DisplayPreferences/") {
                if request.target.contains("userId=east"), !(await east.available) { return .init(status: 403) }
                return .json(#"{"CustomPrefs":{"homesection5":"none"}}"#)
            }
            if request.target.contains("/Views") {
                return .json(#"{"Items":[{"Id":"films","Name":"Cinema","CollectionType":"movies"}]}"#)
            }
            if request.target.contains("/Latest") {
                return .json(#"[{"Id":"same","Name":"Title","Type":"Movie"}]"#)
            }
            return .json(#"{"Items":[]}"#)
        }
        addTeardownBlock { await server.stop() }
        let session = try session(at: await server.start(), users: ["east", "west"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        let other = try XCTUnwrap(root.additional.first)
        await root.shelves.loadServerRows(for: root)
        XCTAssertEqual(Set(root.home.serverMatchFailures.keys), [other.account.id])
        XCTAssertEqual(root.shelves.serverRows.flatMap(\.items).compactMap(\.sourceAccountID), [root.account.id])
        await east.recover()
        root.revision = UUID()
        await root.shelves.loadServerRows(for: root)
        XCTAssertFalse(root.serverRowsFailed)
        let rows = root.homePresentations(saved: []).filter { $0.choice.serverRow != nil }
        XCTAssertEqual(Set(rows.map(\.id)).count, 2)
        XCTAssertEqual(Set(rows.compactMap(\.choice.serverRow?.accountID)), [root.account.id, other.account.id])
    }

    func testServerRowRetainsItsPageOnAnOutageButNotAfterAccessIsDenied() async throws {
        actor Feed {
            var status = 200
            func set(_ value: Int) { status = value }
        }
        let feed = Feed()
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("/DisplayPreferences/") {
                return .json(#"{"CustomPrefs":{"homesection5":"none"}}"#)
            }
            if request.target.contains("/Views") {
                return .json(#"{"Items":[{"Id":"films","Name":"Cinema","CollectionType":"movies"}]}"#)
            }
            if request.target.contains("/Latest") {
                let status = await feed.status
                if status != 200 { return .init(status: status) }
                return .json(#"[{"Id":"film","Name":"Title","Type":"Movie"}]"#)
            }
            return .json(#"{"Items":[]}"#)
        }
        addTeardownBlock { await server.stop() }
        let session = try session(at: await server.start(), users: ["viewer"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        await root.shelves.loadServerRows(for: root)
        let first = try XCTUnwrap(root.shelves.serverRows.first { !$0.items.isEmpty })
        await feed.set(503)
        root.revision = UUID()
        await root.shelves.loadServerRows(for: root)
        let retained = try XCTUnwrap(root.shelves.serverRows.first { $0.definition == first.definition })
        XCTAssertNotNil(retained.failure)
        XCTAssertEqual(retained.items, first.items)
        XCTAssertEqual(retained.browseID, first.browseID)
        XCTAssertEqual(retained.hasMore, first.hasMore)
        await feed.set(401)
        root.revision = UUID()
        await root.shelves.loadServerRows(for: root)
        XCTAssertTrue(root.shelves.serverRows.flatMap(\.items).isEmpty)
    }

    func testRetiredHomeCannotAcceptLateServerLayout() async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("/DisplayPreferences/") {
                for await _ in gate.stream { break }
                return .json(#"{"CustomPrefs":{"homesection0":"latestmedia"}}"#)
            }
            return .json(#"{"Items":[{"Id":"films","Name":"Private","CollectionType":"movies"}]}"#)
        }
        addTeardownBlock { gate.continuation.finish(); await server.stop() }
        let session = try session(at: await server.start(), users: ["west"])
        let root = try XCTUnwrap(session.library)
        let load = Task { await root.shelves.loadServerRows(for: root) }
        defer { gate.continuation.finish(); load.cancel() }
        try await wait { await server.requests.contains { $0.target.contains("/DisplayPreferences/") } }
        root.deactivate()
        gate.continuation.finish()
        await load.value
        XCTAssertNil(root.home.visibility.rowCustomization?.resolvedDefaults)
        XCTAssertTrue(root.shelves.serverRows.isEmpty)
        XCTAssertFalse(root.shelves.loadingServerRows)
    }

    func testMountedLiveRowTunesReadySourceBeforeFirstLineupAndRejectsRevokedButton() async throws {
        let media = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "iptv", withExtension: "ts")))
        let gate = AsyncStream.makeStream(of: Void.self)
        let held = expectation(description: "First lineup held")
        let server = try LoopbackHTTPServer { request in
            let second = request.target.contains("UserId=second")
            switch request.target.prefix(while: { $0 != "?" }) {
            case "/LiveTv/Channels":
                if !second {
                    held.fulfill()
                    for await _ in gate.stream { break }
                }
                let name = second ? "Meadow" : "Harbor"
                return .json(#"{"Items":[{"Id":"123","Name":"\#(name)","ChannelNumber":"\#(second ? 2 : 1)"}]}"#)
            case "/Items/123/PlaybackInfo" where second:
                return .json(#"{"PlaySessionId":"watch","MediaSources":[{"Id":"station","LiveStreamId":"second-live","Container":"ts","SupportsDirectStream":true}]}"#)
            case "/Videos/123/stream.ts" where request.target.contains("LiveStreamId=second-live"):
                return .init(headers: ["Content-Type": "video/mp2t"], body: media, liveDuration: .seconds(12))
            case "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped",
                 "/LiveStreams/Close", "/Videos/ActiveEncodings": return .init(status: 204)
            default: return .init(status: 404)
            }
        }
        addTeardownBlock { gate.continuation.finish(); await server.stop() }
        let session = try session(at: await server.start(), users: ["second", "first"])
        let root = try XCTUnwrap(session.library)
        defer { gate.continuation.finish(); session.closePlayer(); root.deactivate() }
        let second = try XCTUnwrap(root.additional.first)
        root.liveTV = .init(status: .available, channelCount: 1)
        second.liveTV = .init(status: .available, channelCount: 1)
        XCTAssertEqual(root.liveTVAccounts.map(\.account.userID), ["first", "second"])
        let liveRows = try XCTUnwrap(MacNavigationPlan(library: root).shortcuts[NavigationLibraryLayout.liveTVKey]?.rows)
        XCTAssertTrue(liveRows.allSatisfy { $0.title == nil }, "Every row should say Live TV")
        XCTAssertEqual(liveRows.map(\.source), [root.sourceLabel, second.sourceLabel])
        root.loaded = true
        root.hero.settings.isEnabled = false
        session.liveBuffer = .tenSeconds
        let choices = MacHome.choices(for: root)
        root.home.applyRows(.init(enabled: [.liveTV], disabled: choices.map(\.id).filter { $0 != .liveTV }), choices: choices)
        let (window, _) = mount(root, session: session)
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        let catalog = root.liveCatalog

        func visible(_ expected: [String], line: UInt = #line) async throws -> [CGPoint] {
            var points: [CGPoint] = []
            try await wait(line: line) {
                let image = try XCTUnwrap(renderedShelf(host).cgImage)
                let request = VNRecognizeTextRequest()
                request.usesLanguageCorrection = false
                try VNImageRequestHandler(cgImage: image).perform([request])
                let labels = (request.results ?? []).compactMap { observation -> (String, CGPoint)? in
                    guard let name = observation.topCandidates(1).first?.string, ["Harbor", "Meadow"].contains(name) else { return nil }
                    let box = observation.boundingBox
                    return (name, CGPoint(x: box.midX * host.bounds.width, y: box.midY * host.bounds.height))
                }.sorted { $0.1.x < $1.1.x }
                points = labels.map(\.1)
                return labels.map(\.0) == expected
            }
            try capture(host, "Live Home - " + expected.joined(separator: ", "))
            return points
        }

        func open(_ point: CGPoint) async throws -> MacPlayer {
            try click(window, at: point)
            try await wait { session.player != nil || session.failure != nil }
            let player = try XCTUnwrap(session.player)
            XCTAssertTrue(player.isLive)
            XCTAssertEqual(player.title, "Meadow")
            XCTAssertEqual(player.engine.volume, 0)
            guard case .authenticatedHTTP(let locator) = player.request?.playbackSource else {
                throw AppError.invalidResponse
            }
            XCTAssertEqual(locator.accountID, second.account.id)
            XCTAssertEqual(locator.credentialRevision, second.account.credentialRevision)
            XCTAssertTrue(session.library === root)
            return player
        }

        await fulfillment(of: [held], timeout: 5)
        let early = try await visible(["Meadow"])
        let ready = try XCTUnwrap(catalog.snapshot.channels.first?.route)
        let preview = try await open(early[0])
        XCTAssertTrue(catalog.loading)
        session.closePlayer()
        await preview.stop()?.value
        gate.continuation.finish()
        try await wait { !catalog.loading }
        let complete = try await visible(["Harbor", "Meadow"])
        XCTAssertEqual(catalog.snapshot.channels.map(\.route.accountID), [root.account.id, second.account.id])
        XCTAssertEqual(catalog.snapshot.channels.last?.route, ready)
        let player = try await open(complete[1])
        let playback = offscreenWindow(size: .init(width: 760, height: 480))
        playback.contentView = NSHostingView(rootView: MacPlayerView(player: player, close: session.closePlayer))
        playback.orderBack(nil)
        defer { playback.close() }
        try await wait {
            player.engine.hasFirstFrameReadyForDisplay && player.state == .playing
                && catalog.snapshot.recentChannels.first?.route == ready
        }
        session.closePlayer()
        await player.stop()?.value
        let recent = try await visible(["Meadow", "Harbor"])
        XCTAssertNil(session.failure)
        try root.viewer.liveTVSuppression.setSuppressed(true, accountID: second.account.id)
        try click(window, at: recent[0])
        try await wait { session.failure != nil || session.player != nil }
        XCTAssertEqual(session.failure, AppError.accessRestricted.userMessage)
        XCTAssertNil(session.player)
        XCTAssertFalse(session.busy)
        XCTAssertThrowsError(try catalog.resolve(ready))
        session.recheckLiveTVAccess()
        _ = try await visible(["Harbor"])
        let requests = await server.requests.map(\.target)
        XCTAssertEqual(requests.filter { $0.contains("PlaybackInfo") }.count, 2)
        XCTAssertEqual(requests.filter { $0.hasPrefix("/LiveTv/Channels") }.count, 2)
        XCTAssertTrue(requests.contains { $0.hasPrefix("/Videos/123/stream.ts") })
    }

    private func playerControl(in node: Any, depth: Int = 0, matching matches: (AnyObject) -> Bool) -> AnyObject? {
        guard depth < 16 else { return nil }
        let element = node as AnyObject
        if element.accessibilityRole?() == .outline || element.accessibilityRole?() == .table { return nil }
        if matches(element) { return element }
        for child in element.accessibilityChildren?() ?? [] {
            if let found = playerControl(in: child, depth: depth + 1, matching: matches) { return found }
        }
        return nil
    }

    private func button(_ title: String, in node: Any) -> AnyObject? {
        playerControl(in: node) {
            $0.accessibilityRole?() == .button && ($0.accessibilityLabel?() ?? $0.accessibilityTitle?()) == title
        }
    }

    func testUpNextReplacesPlexCreditsUntilDismissed() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/metadata/1", json: """
        {"MediaContainer":{"Metadata":[{"ratingKey":"1","type":"episode","title":"Episode","Marker":[
          {"type":"credits","startTimeOffset":20000,"endTimeOffset":30000}]}]}}
        """)
        let server = MediaServer(id: "fixture", name: "Server", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")),
                                 provider: .plex)
        let provider = PlexProvider(session: .init(server: server, userID: "1", userName: "Viewer",
                                                   deviceID: "test", accessToken: "fixture"), http: http)
        let item = MediaItem(id: "1", title: "Episode", kind: .episode, runtime: 35)
        let player = try MacPlayer(url: url, title: item.title, request: .video(.init(item: item, streamURL: url)),
                                   provider: provider, settings: .init(skipIntros: .on, showUpNextCard: true))
        player.volume = 0
        player.category = .tvShow
        player.permitsPlaybackReport = { false }
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        player.upNext = {
            for await _ in gate.stream { break }
            return MacNextVideo(label: "Next Episode") { XCTFail("Dismiss must not advance") }
        }
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        let host = NSHostingView(rootView: MacPlayerView(player: player, close: {})
            .environment(\.accessibilityEnabled, true).environment(\.locale, Locale(identifier: "en_US")))
        window.contentView = host
        window.orderBack(nil)
        defer { player.stop(); window.close() }
        try await wait { player.state == .playing && player.engine.duration > 30 && player.segments.first?.kind == .credits }
        let seek = try XCTUnwrap(player.seek(19))
        await seek.value
        func nextButton() -> AnyObject? {
            playerControl(in: host) { $0.accessibilityIdentifier?() == "play-up-next" }
        }
        try await wait { player.engine.currentTime >= 20.5 }
        XCTAssertNil(button("Skip Credits", in: host))
        XCTAssertNil(nextButton())
        gate.continuation.yield()
        try await wait { nextButton() != nil }
        XCTAssertNil(button("Skip Credits", in: host))
        XCTAssertTrue(button("Dismiss", in: host)?.accessibilityPerformPress?() == true)
        try await wait { button("Skip Credits", in: host) != nil }
        XCTAssertNil(nextButton())
        XCTAssertTrue(button("Skip Credits", in: host)?.accessibilityPerformPress?() == true)
        try await wait { player.engine.currentTime >= 30 && button("Skip Credits", in: host) == nil }
    }

    func testSavedMultiviewRestoresBeyondHomePreviewAndReusesPlayingSideChannel() async throws {
        try await checkSavedMultiview(failMain: false)
    }

    func testSavedMultiviewFallsBackToPlayingSideWhenMainCannotTune() async throws {
        try await checkSavedMultiview(failMain: true)
    }

    private func checkSavedMultiview(failMain: Bool) async throws {
        let media = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "iptv", withExtension: "ts")))
        let count = HomeLiveTVSnapshot.maximumCandidateCount + 2
        let server = try LoopbackHTTPServer { request in
            let second = request.target.contains("UserId=second")
            let path = request.target.prefix { $0 != "?" }
            if path == "/LiveTv/Channels" {
                let items = (1...count).map { number in
                    #"{"Id":"\#(number)","Name":"\#(second ? "East" : "West") \#(number)","ChannelNumber":"\#(number)"}"#
                }
                return .json(#"{"Items":[\#(items.joined(separator: ","))]}"#)
            }
            if path.hasSuffix("/PlaybackInfo") {
                if second && failMain { return .init(status: 403) }
                let id = (second ? "east-" : "west-") + path.split(separator: "/")[1]
                return .json(#"{"PlaySessionId":"\#(id)","MediaSources":[{"Id":"station","LiveStreamId":"\#(id)","Container":"ts","SupportsDirectStream":true}]}"#)
            }
            if path.hasSuffix("/stream.ts") {
                return .init(headers: ["Content-Type": "video/mp2t"], body: media, liveDuration: .seconds(20))
            }
            return .init(status: 204)
        }
        addTeardownBlock { await server.stop() }
        let address = try await server.start()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let storage = InMemorySecureStore()
        let original = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: storage)
        original.restore { store }
        for id in ["second", "first"] {
            original.choosingServer = true
            let server = MediaServer(id: id, name: id, baseURL: address, provider: .jellyfin)
            try original.connect(.init(server: server, userID: id, userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        }
        let firstRoot = try XCTUnwrap(original.library)
        let sources = [firstRoot] + firstRoot.additional
        for source in sources { source.liveTV = .init(status: .available, channelCount: count) }
        for source in sources {
            let discovery = try await source.guideDiscovery(refresh: false)
            let channels = try await discovery.lineup(from: source.liveTVProvider())
            _ = try await firstRoot.liveCatalog.guide(channels, for: source, supportsGuide: false)
        }
        let catalog = firstRoot.liveCatalog
        let ids = try ["East \(count)", "West 1", "West \(count)"].map { name in
            try XCTUnwrap(catalog.model.channels.first { $0.name == name }?.id)
        }
        let favorite = LiveTVMultiviewFavorite(name: "Rivers", channelIDs: ids, layout: .corner,
                                              corner: .topLeading, insetSize: .small)
        XCTAssertTrue(catalog.model.saveMultiviewFavorite(favorite))
        firstRoot.deactivate()

        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: storage)
        session.restore { store }
        let root = try XCTUnwrap(session.library)
        defer { session.closePlayer(); root.deactivate() }
        for source in [root] + root.additional { source.liveTV = .init(status: .available, channelCount: count) }
        session.liveBuffer = .tenSeconds
        await root.liveCatalog.loadHome()
        let model = root.liveCatalog.model
        XCTAssertNil(model.channel(id: ids[0]))
        XCTAssertNil(model.channel(id: ids[2]))
        let saved = try XCTUnwrap(model.favoriteMultiviews.first)
        XCTAssertEqual(saved, favorite)
        session.tune(try XCTUnwrap(root.liveCatalog.route(for: ids[1])))
        try await wait { session.player != nil || session.failure != nil }
        let side = try XCTUnwrap(session.player)
        let live = try XCTUnwrap(session.livePlayback)
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        let host = NSHostingView(rootView: MacLiveWorkspace(playback: live).environment(session)
            .environment(\.accessibilityEnabled, true).environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await wait { model.recentChannelIDs.first == ids[1] }
        let coordinator = live.coordinator
        let retained = try XCTUnwrap(coordinator.audiblePane?.preparation.current?.id)
        side.reveal()
        try await wait { button("Multiview", in: host) != nil }
        XCTAssertTrue(button("Multiview", in: host)?.accessibilityPerformPress?() == true)
        try await wait { window.attachedSheet?.isVisible == true && coordinator.isEnabled }
        let sheet = try XCTUnwrap(window.attachedSheet)
        func savedMenu() -> AnyObject? {
            playerControl(in: sheet) { $0.accessibilityRole?() == .menuButton }
        }
        try await wait { savedMenu() != nil }
        let control = try XCTUnwrap(savedMenu())
        try await choose(saved.name) { XCTAssertTrue(control.accessibilityPerformPress?() == true) }
        let expected = failMain ? 2 : 3
        try await wait {
            window.attachedSheet == nil && live.players.count == expected
                && live.players.values.allSatisfy { $0.engine.hasFirstFrameReadyForDisplay }
                && (!failMain || coordinator.panes.first?.preparation.failure != nil)
        }
        XCTAssertTrue(coordinator.matches(saved))
        XCTAssertEqual(coordinator.audiblePane?.channel?.id, ids[failMain ? 1 : 0])
        XCTAssertEqual(session.player?.title, failMain ? "West 1" : "East \(count)")
        XCTAssertEqual(session.player === side, failMain)
        XCTAssertEqual(session.acceptsPlaybackCommands(for: side), failMain)
        XCTAssertTrue(live.players[retained] === side)
        XCTAssertTrue(live.players.values.allSatisfy { $0.engine.volume == 0 })
        XCTAssertEqual(coordinator.panes.map { $0.preparation.current?.accountID },
                       [failMain ? nil : root.additional.first?.account.id, root.account.id, root.account.id])
        let requests = await server.requests.map(\.target)
        XCTAssertEqual(requests.filter { $0.contains("PlaybackInfo") }.count, 3)
        XCTAssertEqual(requests.filter { $0.hasPrefix("/Items/1/PlaybackInfo") }.count, 1)
        if failMain {
            XCTAssertFalse(model.recentChannelIDs.contains(ids[0]))
            side.reveal()
            try await wait { button("Close Multiview", in: host) != nil }
            XCTAssertTrue(button("Close Multiview", in: host)?.accessibilityPerformPress?() == true)
            try await wait { !coordinator.isEnabled && live.players.count == 1 }
            XCTAssertTrue(session.player === side)
            let time = side.engine.currentTime
            try await wait { side.engine.currentTime > time }
        }
        session.suspendCloudViewer()
        await coordinator.pendingCleanup().value
        XCTAssertTrue(live.players.isEmpty)
        XCTAssertNil(session.player)
        let closed = await server.requests.filter { $0.target.hasPrefix("/LiveStreams/Close?") }
        XCTAssertEqual(closed.count, expected)
    }

    func testMountedMultiviewKeepsAudibleRendererAndDrainsReplacedAndLateTuners() async throws {
        try await checkMountedMultiview(composited: false)
    }

    func testCompositedMultiviewDisplaysEveryPictureThroughLayoutChangesAndExit() async throws {
        try await checkMountedMultiview(composited: true)
    }

    private func checkMountedMultiview(composited: Bool) async throws {
        let media = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "iptv", withExtension: "ts")))
        let gate = AsyncStream.makeStream(of: Void.self)
        let held = expectation(description: "Last tuner opening")
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            let second = request.target.contains("UserId=second")
            switch path {
            case "/LiveTv/Channels":
                if second {
                    return .json(#"{"Items":[{"Id":"123","Name":"Meadow"},{"Id":"456","Name":"Summit"},{"Id":"789","Name":"Forest"}]}"#)
                }
                return .json(#"{"Items":[{"Id":"123","Name":"Harbor"},{"Id":"321","Name":"Grove"},{"Id":"654","Name":"River"}]}"#)
            case "/Items/123/PlaybackInfo", "/Items/456/PlaybackInfo", "/Items/789/PlaybackInfo",
                 "/Items/321/PlaybackInfo", "/Items/654/PlaybackInfo":
                let id = (second ? "second" : "first") + "-" + path.split(separator: "/")[1]
                if id == "second-789" {
                    held.fulfill()
                    for await _ in gate.stream { break }
                }
                return .json(#"{"PlaySessionId":"\#(id)","MediaSources":[{"Id":"station","LiveStreamId":"\#(id)","Container":"ts","SupportsDirectStream":true}]}"#)
            case "/Videos/123/stream.ts", "/Videos/456/stream.ts", "/Videos/789/stream.ts",
                 "/Videos/321/stream.ts", "/Videos/654/stream.ts":
                return .init(headers: ["Content-Type": "video/mp2t"], body: media, liveDuration: .seconds(30))
            case "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped",
                 "/LiveStreams/Close", "/Videos/ActiveEncodings": return .init(status: 204)
            default: return .init(status: 404)
            }
        }
        addTeardownBlock { gate.continuation.finish(); await server.stop() }
        let session = try session(at: await server.start(), users: ["second", "first"])
        let root = try XCTUnwrap(session.library)
        let second = try XCTUnwrap(root.additional.first)
        defer { gate.continuation.finish(); session.closePlayer(); root.deactivate() }
        root.liveTV = .init(status: .available, channelCount: 3)
        second.liveTV = .init(status: .available, channelCount: 3)
        session.liveBuffer = .tenSeconds
        let catalog = root.liveCatalog
        await catalog.loadHome()
        func route(_ name: String) throws -> HomeLiveTVRoute {
            try XCTUnwrap(catalog.model.channels.first { $0.name == name }.flatMap { catalog.route(for: $0.id) })
        }
        let harbor = try route("Harbor")
        let meadow = try route("Meadow")
        let summit = try route("Summit")
        let forest = try route("Forest")
        let grove = try route("Grove")
        let river = try route("River")
        session.tune(harbor)
        try await wait { session.player != nil || session.failure != nil }
        let primary = try XCTUnwrap(session.player)
        let live = try XCTUnwrap(session.livePlayback)
        let coordinator = live.coordinator
        let host = NSHostingView(rootView: MacLiveWorkspace(playback: live).environment(session)
            .environment(\.accessibilityEnabled, true).environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        window.contentView = host
        if composited {
            window.center()
            window.alphaValue = 1
        }
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await wait { catalog.model.recentChannelIDs.first == harbor.channelID }
        primary.reveal()
        try capture(host, "Live controls")
        try await wait { button("Multiview", in: host) != nil }
        XCTAssertTrue(button("Multiview", in: host)?.accessibilityPerformPress?() == true)
        try await wait { window.attachedSheet?.contentView != nil && coordinator.isEnabled }
        let sheet = try XCTUnwrap(window.attachedSheet)
        try await wait { sheet.isVisible && button("Cancel", in: sheet) != nil }
        XCTAssertTrue(button("Cancel", in: sheet)?.accessibilityPerformPress?() == true)
        try await wait { window.attachedSheet == nil }
        try await wait { !coordinator.isEnabled }
        XCTAssertTrue(session.player === primary)
        XCTAssertTrue(coordinator.begin())
        live.choose(meadow, replacing: nil)
        try await wait { coordinator.panes.last?.hasPresentedFrame == true && live.players.count == 2 }
        let pane = try XCTUnwrap(coordinator.panes.last)
        let original = try XCTUnwrap(pane.preparation.current)
        let other = try XCTUnwrap(live.players[original.id])
        XCTAssertEqual(original.accountID, second.account.id)
        XCTAssertEqual(other.engine.volume, 0)
        XCTAssertTrue(session.player === primary)
        if composited {
            try await checkPictures(window, "Side by side", [(0, 270, 480), (480, 270, 480)])
        }
        try click(window, at: .init(x: 720, y: 270))
        try await wait { session.player === other }
        XCTAssertEqual(coordinator.audiblePaneID, pane.id)
        XCTAssertFalse(session.acceptsPlaybackCommands(for: primary))
        XCTAssertTrue(session.acceptsPlaybackCommands(for: other))
        XCTAssertEqual(primary.engine.volume, 0)
        coordinator.promote(pane.id)
        coordinator.layout = .mainAndStack
        if composited {
            try await checkPictures(window, "Main picture", [(0, 270, 675), (691, 270, 269)])
        }
        coordinator.layout = .corner
        if composited {
            try await checkPictures(window, "Corner", [(0, 270, 960), (637, 438, 307)])
        }
        XCTAssertTrue(live.players[original.id] === other)
        coordinator.layout = .sideBySide
        live.choose(grove, replacing: nil)
        live.choose(river, replacing: nil)
        try await wait { live.players.count == 4 && coordinator.panes.dropFirst().allSatisfy(\.hasPresentedFrame) }
        XCTAssertFalse(coordinator.canAdd)
        XCTAssertTrue(live.players.values.allSatisfy { $0.engine.volume == 0 && $0.engine.hasFirstFrameReadyForDisplay })
        let saved = try XCTUnwrap(coordinator.favoriteSnapshot())
        XCTAssertEqual(saved.channelIDs, [meadow.channelID, harbor.channelID, grove.channelID, river.channelID])
        XCTAssertTrue(catalog.model.saveMultiviewFavorite(saved))
        if composited {
            let grid = [(0, 135, 480), (480, 135, 480), (0, 405, 480), (480, 405, 480)]
            try await checkPictures(window, "Four pictures", grid)
            coordinator.expand(pane.id)
            try await checkPictures(window, "Expanded", [(0, 270, 960)])
            coordinator.collapse()
            try await checkPictures(window, "Restored grid", grid)
        }
        for extra in coordinator.panes.suffix(2) { coordinator.remove(extra.id) }
        await coordinator.pendingCleanup().value
        try await wait { live.players.count == 2 }
        live.choose(summit, replacing: pane.id)
        try await wait { pane.preparation.current?.channel.id == summit.channelID && pane.hasPresentedFrame }
        let survivor = try XCTUnwrap(session.player)
        XCTAssertFalse(survivor === other)
        XCTAssertEqual(survivor.title, "Summit")
        XCTAssertEqual(survivor.engine.volume, 0)
        XCTAssertNil(live.players[original.id])
        live.choose(forest, replacing: nil)
        await fulfillment(of: [held], timeout: 5)
        let pending = try XCTUnwrap(coordinator.panes.last)
        coordinator.remove(pending.id)
        gate.continuation.finish()
        await coordinator.pendingCleanup().value
        XCTAssertEqual(live.players.count, 2)
        XCTAssertFalse(catalog.model.recentChannelIDs.contains(forest.channelID))
        live.exit()
        await coordinator.pendingCleanup().value
        XCTAssertTrue(session.player === survivor)
        XCTAssertEqual(live.players.count, 1)
        XCTAssertFalse(coordinator.isEnabled)
        let position = survivor.engine.currentTime
        try await wait { survivor.engine.currentTime > position }
        if composited { try await checkPictures(window, "Surviving channel", [(0, 270, 960)]) }
        let before = await server.requests.map(\.target)
        XCTAssertEqual(before.filter { $0.contains("PlaybackInfo") }.count, 6)
        XCTAssertFalse(before.contains { $0.hasPrefix("/Videos/789/") })
        for id in ["first-123", "second-123", "first-321", "first-654", "second-789"] {
            XCTAssertEqual(before.filter { $0.hasPrefix("/LiveStreams/Close?") && $0.contains(id) }.count, 1, id)
        }
        XCTAssertFalse(before.contains { $0.hasPrefix("/LiveStreams/Close?") && $0.contains("second-456") })
        XCTAssertTrue(coordinator.begin())
        try root.viewer.liveTVSuppression.setSuppressed(true, accountID: root.account.id)
        await live.restore(saved)
        XCTAssertNotNil(coordinator.issue)
        XCTAssertFalse(coordinator.isEnabled)
        XCTAssertTrue(session.player === survivor)
        XCTAssertTrue(coordinator.begin())
        live.choose(harbor, replacing: nil)
        XCTAssertEqual(session.failure, AppError.accessRestricted.userMessage)
        XCTAssertEqual(coordinator.panes.count, 1)
        try root.viewer.liveTVSuppression.setSuppressed(true, accountID: second.account.id)
        session.recheckLiveTVAccess()
        XCTAssertNil(session.player)
        await survivor.stop()?.value
        let after = await server.requests.map(\.target)
        XCTAssertEqual(after.filter { $0.contains("PlaybackInfo") }.count, 6)
        XCTAssertEqual(after.filter { $0.hasPrefix("/LiveStreams/Close?") && $0.contains("second-456") }.count, 1)
    }

    private func checkPictures(_ window: NSWindow, _ name: String, _ pictures: [(Int, Int, Int)],
                               line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while true {
            let image = try await compositedFixture(window)
            let scale = CGFloat(image.pixelsWide) / 960
            let visible = pictures.map { left, y, width in
                func bar(_ x: Int, matches: (NSColor) -> Bool) -> Bool {
                    let column = Int(CGFloat(left + width * x / 160) * scale)
                    let samples = stride(from: 0, through: 27, by: 3).filter { dy in
                        let row = Int(CGFloat(y + width * dy / 160) * scale)
                        guard let color = image.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { return false }
                        return matches(color)
                    }
                    return samples.count >= 3
                }
                return bar(13) { $0.redComponent - $0.greenComponent > 0.4 }
                    && bar(40) { $0.greenComponent - $0.blueComponent > 0.4 }
                    && bar(146) { min($0.greenComponent, $0.blueComponent) - $0.redComponent > 0.3 }
            }
            let complete = visible.allSatisfy { $0 }
            if complete || ContinuousClock.now >= deadline {
                try attach(image, "Multiview - \(name)")
                guard complete else {
                    XCTFail("\(name) visible pictures: \(visible)", line: line)
                    throw AppError.invalidResponse
                }
                return
            }
        }
    }

    func testHomeReservesContinueWatchingWhileHistoryIsPending() async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("/Resume") {
                for await _ in gate.stream { break }
                return .json("""
                {"Items":[{"Id":"orbit","Name":"Orbit","Type":"Movie","RunTimeTicks":36000000000,
                "UserData":{"PlaybackPositionTicks":1200000000,"PlayedPercentage":3,"Played":false}}],"TotalRecordCount":1}
                """)
            }
            if request.target.contains("/Latest") {
                return .json(#"[{"Id":"first","Name":"First Light","Type":"Movie"}]"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { gate.continuation.finish(); await server.stop() }
        let session = try session(at: await server.start(), users: ["viewer"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        root.hero.settings.isEnabled = false
        let choices = MacHome.choices(for: root)
        let enabled: [HomeRowID] = [.global(.continueWatching), .global(.recentlyAdded)]
        root.home.applyRows(.init(enabled: enabled, disabled: choices.map(\.id).filter { !enabled.contains($0) }), choices: choices)
        let refresh = Task { await root.refresh() }
        defer { gate.continuation.finish(); refresh.cancel() }
        let (window, _) = mount(root, session: session)
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        func rails(_ view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView, scroll.bounds.height < 400 { return [scroll] }
            return view.subviews.flatMap { rails($0) }
        }
        try await wait {
            host.layoutSubtreeIfNeeded()
            return !root.recent.isEmpty && root.pendingHomeFeeds.contains(.continueWatching) && rails(host).count == 2
        }
        let pending = root.homePresentations(saved: [], loadingRows: root.pendingHomeFeeds)
        guard case let .home(row) = pending.first(where: { $0.id == enabled[0] })?.source else {
            return XCTFail("Missing history placeholder")
        }
        XCTAssertGreaterThan(row.loadingPlaceholderCount, 0)
        try capture(host, "Home-Pending")
        let before = rails(host).map { $0.convert($0.bounds, to: host).midY }.sorted()
        gate.continuation.finish()
        await refresh.value
        XCTAssertEqual(root.continuing.first?.id, "orbit")
        XCTAssertFalse(root.pendingHomeFeeds.contains(.continueWatching))
        try await wait {
            host.layoutSubtreeIfNeeded()
            return rails(host).count == 2 && rails(host).allSatisfy { ($0.documentView?.bounds.width ?? 0) <= $0.bounds.width }
        }
        try capture(host, "Home-Ready")
        let after = rails(host).map { $0.convert($0.bounds, to: host).midY }.sorted()
        XCTAssertEqual(after.count, 2)
        for (old, new) in zip(before, after) { XCTAssertEqual(old, new, accuracy: 1) }
    }

    func testMountedSeeAllOpensTheWholeNamedRowAndPopsBack() async throws {
        let artwork = LinearGradient(colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(width: 210, height: 315).overlay { Image(systemName: "moon.stars.fill").font(.system(size: 56)) }
        let poster = try XCTUnwrap(ImageRenderer(content: artwork).nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("/Images/Primary") {
                return .init(headers: ["Content-Type": "image/tiff"], body: poster)
            }
            if request.target.contains("/Latest") {
                let items = (1...28).map { #"{"Id":"\#($0)","Type":"Movie","Name":"Film \#($0)","ImageTags":{"Primary":"art"}}"# }
                return .json("[\(items.joined(separator: ","))]")
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let session = try session(at: await server.start(), users: ["viewer"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        root.hero.settings.isEnabled = false
        root.home.setGlobalRowEnabled(false, for: .watchlist)
        root.home.setHomeRowName("Orbit", for: .global(.recentlyAdded))
        root.libraries = [.init(id: "films", title: "Films", kind: .movie)]
        root.recent = try await root.provider.latest(limit: 20).prefix(20).map {
            $0.taggingSource(root.account.id).taggingLibrary("films")
        }
        let firstPoster = try XCTUnwrap(root.recent.first?.posterURL)
        _ = try await root.artwork.image(url: firstPoster, maxPixels: 560, library: root)
        root.loaded = true
        let choices = MacHome.choices(for: root)
        let row = HomeRowID.global(.recentlyAdded)
        root.home.applyRows(.init(enabled: [row], disabled: choices.map(\.id).filter { $0 != row }), choices: choices)
        let (window, path) = mount(root, session: session)
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        try await wait { host.subviews.contains { $0 is NSScrollView || !$0.subviews.isEmpty } }
        try capture(host, "Home-Row")
        for offset: CGFloat in [18, 52] {
            try click(window, at: .init(x: MacRailLayout.inset + offset, y: host.bounds.height - 36))
            try await wait { path.opened?.model.items.count == 28 }
            XCTAssertEqual(path.opened?.rowID, row)
            XCTAssertEqual(path.opened?.model.title, "Orbit")
            if offset == 18 { try capture(host, "Home-Grid") }
            path.value.removeLast()
            try await wait { path.opened == nil }
            XCTAssertTrue(path.value.isEmpty)
        }
    }

    private func mount(_ root: MacLibrary, session: MacSession) -> (NSWindow, NavigationState) {
        let path = NavigationState()
        @Bindable var navigation = path
        let binding = $navigation.value
        let host = NSHostingView(rootView: NavigationStack(path: binding) {
            MacHome(library: root, openDetails: { _ in }, openLibrary: { _ in })
                .navigationDestination(for: MacHomeBrowseRoute.self) { route in
                    MacRowGrid(library: root, model: route.model, home: route)
                        .onAppear { path.opened = route }
                        .onDisappear { path.opened = nil }
                }
                .navigationDestination(for: MacTitleRoute.self) { route in
                    if let owner = root.source(route.item.sourceAccountID) {
                        MacDetail(library: owner, item: route.item)
                            .environment(\.accessibilityEnabled, true)
                    }
                }
        }.environment(\.macBrowserPath, binding).background { MacPageBackground() }
            .environment(session).macAppearance(session.appearance).environment(\._accessibilityReduceMotion, true))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        window.contentView = host
        window.orderBack(nil)
        XCTAssertFalse(window.isKeyWindow)
        return (window, path)
    }

    private func wait(line: UInt = #line, _ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !(try await condition()) {
            guard ContinuousClock.now < deadline else {
                XCTFail("Navigation did not settle", line: line)
                throw AppError.invalidResponse
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    private func capture(_ host: NSView, _ name: String) throws {
        try attach(renderedShelf(host), name)
    }

    private func attach(_ image: NSBitmapImageRep, _ name: String) throws {
        let attachment = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                      uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @Observable fileprivate final class NavigationState {
        var value = NavigationPath()
        var opened: MacHomeBrowseRoute?
    }

    func testWatchlistSeeAllReconcilesOnlyConfirmedRemovalOnBack() async throws {
        actor Favorites {
            var removed = false
            func reply(_ request: LoopbackHTTPServer.Request) -> LoopbackHTTPServer.Response {
                let path = request.target.prefix { $0 != "?" }
                let east = path.contains("/east/")
                if path.hasSuffix("/FavoriteItems/42") {
                    guard request.method == "DELETE", east else { return .init(status: 404) }
                    removed = true
                    return .json("{}")
                }
                let film = """
                {"Id":"42","Name":"\(east ? "Alpine" : "Beacon")","Type":"Movie",
                 "ProviderIds":{"Tmdb":"\(east ? 710 : 720)"},"UserData":{"IsFavorite":\(!east || !removed)}}
                """
                if request.target.contains("Filters=IsFavorite") {
                    var items = east && removed ? [] : [film]
                    if east {
                        items += (1...12).map { #"{"Id":"\#($0)","Name":"Film \#($0)","Type":"Movie"}"# }
                    }
                    return .json(#"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(items.count)}"#)
                }
                if request.target.contains("Ids=42") { return .json(#"{"Items":[\#(film)]}"#) }
                if path.hasSuffix("/SpecialFeatures") || path.hasSuffix("/LocalTrailers") { return .json("[]") }
                return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        let favorites = Favorites()
        let server = try LoopbackHTTPServer { await favorites.reply($0) }
        addTeardownBlock { await server.stop() }
        let session = try session(at: await server.start(), users: ["east", "west"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        root.hero.settings.isEnabled = false
        root.loaded = true
        root.home.setHomeRowName("Orbit", for: .global(.watchlist))
        let choices = MacHome.choices(for: root)
        let row = HomeRowID.global(.watchlist)
        root.home.applyRows(.init(enabled: [row], disabled: choices.map(\.id).filter { $0 != row }), choices: choices)
        let (window, path) = mount(root, session: session)
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        func tap(_ x: CGFloat, _ top: CGFloat) throws {
            host.layoutSubtreeIfNeeded()
            try click(window, at: host.convert(.init(x: x, y: host.isFlipped ? top : host.bounds.height - top), to: nil))
        }
        try await wait { root.feeds.watchlist?.count == 14 }
        try tap(MacRailLayout.inset + 52, 36)
        try await wait { path.opened?.model.items.count == 14 }
        let route = try XCTUnwrap(path.opened)
        route.model.query.sort = .init(field: .name, direction: .ascending)
        try await wait { route.model.appliedQuery == route.model.query && !route.model.isLoading }
        XCTAssertEqual(route.model.items.prefix(2).map(\.title), ["Alpine", "Beacon"])
        let revision = root.revision
        for reject in [true, false] {
            let before = await server.requests.count
            try tap(reject ? 238 : 80, 114)
            try await wait {
                let requests = await server.requests.dropFirst(before)
                return path.value.count == 2 && requests.contains { $0.target.contains("SpecialFeatures") }
            }
            let hero = MacHero.detailHeight(width: host.bounds.width, viewport: host.bounds.height)
            let y = window.frame.maxY - hero + 24 + MacPageLayout.headerHeight / 2
            try await wait { heroControlFrame("detail-watchlist", in: host, screenY: y)?.isEmpty == false }
            try capture(host, reject ? "Watchlist-RejectedDetail" : "Watchlist-Detail")
            let button = try XCTUnwrap(heroControlFrame("detail-watchlist", in: host, screenY: y))
            try click(window, at: window.convertPoint(fromScreen: .init(x: button.midX, y: button.midY)))
            try await wait {
                await server.requests.dropFirst(before).contains { $0.target.contains("/FavoriteItems/42") }
            }
            if !reject { try await wait { root.revision != revision } }
            path.value.removeLast()
            try await wait { path.opened === route && !route.model.isLoading && route.model.items.count == (reject ? 14 : 13) }
            if reject { XCTAssertEqual(root.revision, revision) }
            XCTAssertEqual(route.model.items.filter { $0.id == "42" }.map(\.title), reject ? ["Alpine", "Beacon"] : ["Beacon"])
            XCTAssertEqual(route.model.appliedQuery.sort?.field, .name)
        }
        let requests = await server.requests
        XCTAssertEqual(requests.filter { $0.target.contains("/FavoriteItems/42") }.map(\.target),
                       ["/Users/west/FavoriteItems/42", "/Users/east/FavoriteItems/42"])
        XCTAssertEqual(requests.filter { $0.target.contains("Filters=IsFavorite") }.count, 4)
        XCTAssertFalse(window.isKeyWindow)
    }

    func testWatchlistSortsAndFiltersBeyondPreviewAndRetiresOnProfileChange() async throws {
        let server = try LoopbackHTTPServer { _ in
            let movies = (0..<40).map { #"{"Id":"\#($0)","Name":"Film \#($0)","Type":"Movie"}"# }
            return .json("""
            {"Items":[\(movies.joined(separator: ",")),{"Id":"z","Name":"Zenith","Type":"Series"},
             {"Id":"a","Name":"Alpine","Type":"Series","ParentId":"hidden"}],"TotalRecordCount":42}
            """)
        }
        addTeardownBlock { await server.stop() }
        let session = try session(at: await server.start(), users: ["viewer"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate(); session.library?.deactivate() }
        root.home.setGlobalRowEnabled(true, for: .watchlist)
        let account = root.account.id
        root.home.setEnabled(false, for: "\(account):hidden")
        await root.feeds.loadWatchlist(in: root)
        let saved = try XCTUnwrap(root.feeds.watchlist)
        let row = try XCTUnwrap(root.homePresentations(saved: saved).first { $0.id == .global(.watchlist) })
        let route = try XCTUnwrap(MacHomeBrowseRoute(row: row, title: Text("Watchlist"), library: root,
                                                    session: session))
        route.model.query.media = .shows
        route.model.query.sort = .init(field: .name, direction: .ascending)
        await route.model.load()
        XCTAssertEqual(route.visibleItems(route.model.items, in: root).map(\.id), ["a", "z"])
        session.addProfile(named: "Other")
        XCTAssertFalse(route.model.scopeIsCurrent)
        XCTAssertTrue(route.model.items.isEmpty)
    }

    func testLibraryBrowsePagesOnlyClickedOwnerAndRejectsHiddenRows() async throws {
        let server = try LoopbackHTTPServer { request in
            guard request.target.contains("/Items/Latest"), request.target.contains("ParentId=films") else {
                return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
            let user = request.target.contains("/west/") ? "west" : "east"
            let movies = (0..<25).map {
                #"{"Id":"\#($0)","Name":"\#(user) \#($0)","Type":"Movie"}"#
            }
            return .json("[\(movies.joined(separator: ","))]")
        }
        addTeardownBlock { await server.stop() }
        let session = try session(at: await server.start(), users: ["east", "west"])
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        let owner = try XCTUnwrap(root.additional.first)
        for source in [root, owner] {
            source.libraries = [.init(id: "films", title: "Films", kind: .movie)]
        }
        let library = try XCTUnwrap(owner.accountLibraries.first)
        let id = HomeRowID.library(library.key, kind: .recentlyAdded)
        let choices = MacHome.choices(for: root)
        root.home.applyRows(.init(enabled: [id], disabled: choices.map(\.id).filter { $0 != id }), choices: choices)
        await root.shelves.load(root.shelfRequests(discovering: false), for: root)
        let row = try XCTUnwrap(root.homePresentations(saved: []).first { $0.id == id })
        let route = try XCTUnwrap(MacHomeBrowseRoute(row: row, title: Text("Films"), library: root,
                                                    session: session))
        await route.model.load()
        XCTAssertNil(route.model.error)
        let items = route.visibleItems(route.model.items, in: root)
        XCTAssertEqual(items.count, 25)
        XCTAssertTrue(items.allSatisfy { $0.sourceAccountID == owner.account.id && $0.libraryID == "films" })
        XCTAssertEqual(items.last?.title, "\(owner.account.userID) 24")
        root.home.setEnabled(false, for: library.key)
        XCTAssertFalse(route.model.scopeIsCurrent)
        XCTAssertTrue(route.model.items.isEmpty)
        XCTAssertNil(MacHomeBrowseRoute(row: row, title: Text("Films"), library: root, session: session))
    }
}

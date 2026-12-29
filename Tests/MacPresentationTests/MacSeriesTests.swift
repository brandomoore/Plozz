import AppKit
import CoreModels
import CoreSecureStore
@testable import EnginePlozzigenMac
import FeatureAuthCore
import MediaDownloads
import SharedRendering
import SwiftUI
import Vision
import XCTest
@testable import AppShellMac

@MainActor
final class MacSeriesTests: XCTestCase {
    func testSeasonMenuShowsAHeadingUnlessThereIsAnotherChoice() async throws {
        let season = MediaItem(id: "one", title: "Season 1", kind: .season)
        func picker(loose: Bool) -> some View {
            SeriesSeasonPicker(seasons: [season], selection: season.id, hasLooseEpisodes: loose,
                               style: .menu, horizontalInset: 0, tabStyle: MacSeasonTabStyle.init(isSelected:),
                               onSelect: { _ in })
        }
        let heading = NSHostingView(rootView: Text(verbatim: season.title).macRailHeading().fixedSize())
        let single = NSHostingView(rootView: picker(loose: false).fixedSize())
        XCTAssertEqual(single.fittingSize.width, heading.fittingSize.width, accuracy: 1)
        let window = offscreenWindow(size: CGSize(width: 320, height: 88))
        defer { window.close() }
        let host = NSHostingView(rootView: picker(loose: false)
            .padding(24).frame(maxWidth: .infinity, alignment: .leading).background(.black)
            .environment(\.themePalette, .dark))
        window.contentView = host
        window.orderBack(nil)
        _ = try await renderedPoint("Season 1", in: host, capture: "Single season")
        let multiple = NSHostingView(rootView: picker(loose: true).fixedSize())
        XCTAssertGreaterThan(multiple.fittingSize.width, single.fittingSize.width)
    }

    func testContinueWatchingOpensOwningSeriesAcrossLiveThemeChanges() async throws {
        let cover = LinearGradient(colors: [.blue, .indigo], startPoint: .leading, endPoint: .trailing)
            .overlay { Image(systemName: "water.waves").font(.largeTitle).foregroundStyle(.white) }
            .frame(width: 480, height: 270)
        let art = try XCTUnwrap(ImageRenderer(content: cover).nsImage?.tiffRepresentation)
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            switch path {
            case "/Users/viewer/Items" where request.target.contains("Ids=episode-0"):
                return .json("""
                {"Items":[{"Id":"episode-0","Type":"Episode","Name":"The bay","SeriesId":"animated",
                 "ParentIndexNumber":1,"IndexNumber":1,"Overview":"Beyond the lighthouse."}]}
                """)
            case "/Users/viewer/Items" where request.target.contains("Ids=animated"):
                return .json("""
                {"Items":[{"Id":"animated","Type":"Series","Name":"Coastlines","ProductionYear":2005,
                 "Overview":"Tracing the changing edge of the sea.","BackdropImageTags":["original"],
                 "LocalTrailerCount":0,"SpecialFeatureCount":0}]}
                """)
            case "/Users/viewer/Items" where request.target.contains("ParentId=animated"):
                return .json("""
                {"Items":[{"Id":"one","Type":"Season","IndexNumber":1,"Name":"Season 1"},
                          {"Id":"two","Type":"Season","IndexNumber":2,"Name":"Season 2"},
                          {"Id":"three","Type":"Season","IndexNumber":3,"Name":"Season 3"},
                          {"Id":"four","Type":"Season","IndexNumber":4,"Name":"Season 4"},
                          {"Id":"five","Type":"Season","IndexNumber":5,"Name":"Season 5"},
                          {"Id":"extras","Type":"Season","IndexNumber":0,"Name":"Specials"}]}
                """)
            case "/Shows/animated/Episodes":
                let second = request.target.contains("SeasonId=two")
                let titles = second ? ["First light", "On the rocks", "Tide pools", "Coral gardens", "At sea",
                                       "Hidden cove", "Sunset", "After dark"] : ["The bay", "Tidal waters", "Distant shores"]
                let items = titles.enumerated().map { index, title in
                    """
                    {"Id":"\(title == "Hidden cove" ? "cove" : "episode-\(index)")","Type":"Episode","SeriesId":"animated",
                     "Name":"\(title)","ParentIndexNumber":\(second ? 2 : 1),"IndexNumber":\(index + 1),
                     "RunTimeTicks":18000000000,"ImageTags":{"Primary":"still"}}
                    """
                }
                return .json("{\"Items\":[\(items.joined(separator: ","))]}")
            case let image where image.contains("/Images/"):
                return .init(headers: ["Content-Type": "image/tiff"], body: art)
            default: return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        addTeardownBlock { await listener.stop() }
        let address = try await listener.start()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0, localState: state)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "sea", name: "Cinema", baseURL: address, provider: .jellyfin)
        try session.connect(.init(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let viewer = library.viewer
        viewer.hero.settings.isEnabled = false
        viewer.appearance.theme = .light
        viewer.appearance.gradientEnabled = false
        viewer.spoilers.settings = .init(isEnabled: false)
        library.loaded = true
        let episode = MediaItem(id: "cove", title: "Hidden cove", kind: .episode, parentTitle: "Coastlines",
                                seasonNumber: 2, episodeNumber: 6, seriesID: "animated", seasonID: "two",
                                runtime: 1800, resumePosition: 900, sourceAccountID: library.account.id)
        library.continuing = [episode]
        library.home.setContinueWatchingAction(.openDetails)
        library.home.applyRows(.init(enabled: [.global(.continueWatching)], disabled: [.global(.recentlyAdded), .global(.watchlist)]),
                               choices: MacHome.choices(for: library))
        let sidebar = MacSidebarPresentation()
        let host = NSHostingView(rootView: MacBrowser(library: library, sidebar: sidebar).environment(session)
            .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.macTransparencyPreference, .off)
            .environment(\._accessibilityReduceMotion, false).macAppearance(viewer.appearance))
        host.sizingOptions = []
        let window = keyboardFixtureWindow(size: .init(width: 1060, height: 800))
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.alphaValue = 1
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        _ = try await renderedPoint("Continue Watching", in: host, capture: "Home-Light")
        XCTAssertEqual(window.appearance?.name, .aqua)
        viewer.appearance.theme = .dark
        let heading = try await renderedPoint("Continue Watching", in: host, capture: "Home-Dark")
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        try click(window, at: CGPoint(x: heading.x, y: heading.y - 92))
        _ = try await renderedPoint("Hidden cove", in: host, capture: "Show-Dark")
        try await checkSidebarScrolling(host: host, window: window, sidebar: sidebar)
        let season = try await renderedPoint("Season 1", in: host)
        let control = try XCTUnwrap(host.hitTest(host.convert(season, from: nil)))
        XCTAssertEqual(control.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .darkAqua)
        let target = try XCTUnwrap(MacContinueWatchingTarget(item: episode, root: library) { true })
        let resume = MacHeroPlayback.knownTarget(for: try XCTUnwrap(target.show), session: session)
        XCTAssertEqual(resume?.id, episode.id)
        XCTAssertEqual(resume?.resumePosition, episode.resumePosition)
        try click(window, at: season)
        viewer.appearance.theme = .pureBlack
        _ = try await renderedPoint("The bay", in: host, capture: "Show-Black")
        XCTAssertEqual(control.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .darkAqua)
        viewer.appearance.theme = .light
        _ = try await renderedPoint("The bay", in: host, capture: "Show-Light")
        XCTAssertEqual(control.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .aqua)
        viewer.detailPage.settings.seasonPickerStyle = .menu
        try await checkSeasonPicker(host: host, window: window, viewer: viewer)
        let requests = await listener.requests
        XCTAssertTrue(requests.contains { $0.target.contains("/Items/animated/Images/Backdrop") })
        XCTAssertFalse(requests.contains { $0.target.contains("Ids=cove") || $0.target.contains("PlaybackInfo") })
        XCTAssertNil(session.player)
    }

    private func checkSidebarScrolling(host: NSView, window: NSWindow, sidebar: MacSidebarPresentation) async throws {
        func findSplit(_ view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView { return split }
            return view.subviews.lazy.compactMap { findSplit($0) }.first
        }
        let split = try XCTUnwrap(findSplit(host))
        func pageScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.bounds.height > host.bounds.height / 2 { return scroll }
            return view.superview.flatMap(pageScroll)
        }
        func detailScroll() throws -> NSScrollView {
            let hit = try XCTUnwrap(host.hitTest(host.convert(.init(x: 620, y: 450), from: nil)))
            return try XCTUnwrap(pageScroll(hit))
        }
        let scroll = try detailScroll()
        func episodeDocument(in view: NSView) -> NSView? {
            if let row = view as? NSScrollView, row.bounds.height > 100,
               let document = row.documentView, document.bounds.width > host.bounds.width {
                return document
            }
            return view.subviews.lazy.compactMap { episodeDocument(in: $0) }.first
        }
        let initial = scroll.contentView.bounds.origin
        scroll.documentView?.scroll(.init(x: 0, y: initial.y + 120))
        await Task.yield()
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, initial.y + 20)
        for pinned in [false, true] {
            var widths = Set([try XCTUnwrap(episodeDocument(in: scroll)).bounds.width])
            sidebar.toggle()
            let column = try XCTUnwrap(split.arrangedSubviews.first)
            let deadline = ContinuousClock.now + .seconds(3)
            func settled() -> Bool {
                host.layoutSubtreeIfNeeded()
                let edge = (column.layer?.presentation() ?? column.layer)?.frame.maxX ?? column.frame.maxX
                return sidebar.fittingWidth == nil && split.isSubviewCollapsed(column) != pinned && (!pinned || edge >= sidebar.width - 1) &&
                    (column.layer?.animationKeys() ?? []).isEmpty && (split.layer?.animationKeys() ?? []).isEmpty
            }
            while !settled(), ContinuousClock.now < deadline {
                if let episodes = episodeDocument(in: scroll) { widths.insert(episodes.bounds.width) }
                try await Task.sleep(for: .milliseconds(8))
            }
            XCTAssertTrue(settled())
            widths.insert(try XCTUnwrap(episodeDocument(in: scroll)).bounds.width)
            XCTAssertEqual(widths.count, 2, "Episodes should fit only the starting and landing widths: \(widths)")
            let current = try detailScroll()
            XCTAssertTrue(current === scroll)
            let offset = current.contentView.bounds.origin
            current.documentView?.scroll(.init(x: 0, y: offset.y + 40))
            XCTAssertGreaterThan(current.contentView.bounds.minY, offset.y)
            let image = try await compositedFixture(window)
            try captureControl(image, name: pinned ? "Show-pinned" : "Show-wide")
            let request = VNRecognizeTextRequest()
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
            let labels = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
            XCTAssertTrue(labels.contains { $0.contains("Coastlines") }, "\(labels)")
            XCTAssertFalse(labels.contains { $0.contains("Continue Watching") }, "\(labels)")
        }
        scroll.documentView?.scroll(initial)
    }

    private func checkSeasonPicker(host: NSView, window: NSWindow, viewer: MacViewer) async throws {
        let menu = try await renderedPoint("Season 1", in: host, capture: "Season-Menu")
        try await choose("Season 2", inspect: { menu in
            XCTAssertEqual(menu.items.map(\.title).filter { !$0.isEmpty },
                           ["Specials", "Season 1", "Season 2", "Season 3", "Season 4", "Season 5"])
            XCTAssertEqual(menu.item(withTitle: "Season 1")?.state, .on)
        }) { try click(window, at: menu) }
        _ = try await renderedPoint("Hidden cove", in: host, capture: "Season-Menu-Switched")
        viewer.detailPage.settings.seasonPickerStyle = .adaptive
        _ = try await renderedPoint("Specials", in: host, capture: "Adaptive-Wide")
        window.setContentSize(.init(width: 680, height: 800))
        _ = try await renderedPoint("Hidden cove", in: host)
        let narrow = try await renderedPoint("Season 2", in: host, capture: "Adaptive-Narrow")
        let image = try renderedShelf(host)
        let scale = CGFloat(image.pixelsWide) / host.bounds.width
        let titleY = Int((host.bounds.height - narrow.y) * scale)
        let y = titleY + Int(60 * scale)
        let artwork = try (0..<image.pixelsWide).filter { x in
            let color = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            return color.blueComponent > color.redComponent + 0.25
        }
        XCTAssertEqual(CGFloat(try XCTUnwrap(artwork.last) + 1) / scale, host.bounds.width, accuracy: 1)
        let x = Int(narrow.x * scale)
        let cardTop = try XCTUnwrap((titleY..<max(titleY, y)).first { row in
            guard let color = image.colorAt(x: x, y: row)?.usingColorSpace(.sRGB) else { return false }
            return color.blueComponent > color.redComponent + 0.25
        })
        XCTAssertEqual(CGFloat(cardTop - titleY) / scale, 24, accuracy: 2, "Match the other media row headings")
        try await choose("Season 1", inspect: { menu in
            XCTAssertEqual(menu.item(withTitle: "Season 2")?.state, .on)
        }) { try click(window, at: narrow) }
        _ = try await renderedPoint("The bay", in: host)
        let firstEdge = CGFloat(try XCTUnwrap(IndexSet(artwork).rangeView.first { $0.contains(x) }).lowerBound) / scale
        try await choose("Episode Details", inspect: { menu in
            XCTAssertEqual(menu.item(withTitle: "Download")?.isEnabled, true)
        }) {
            try click(window, at: .init(x: firstEdge + 22, y: host.bounds.height - CGFloat(cardTop) / scale - 22))
        }
        _ = try await renderedPoint("Beyond the lighthouse", in: host)
    }

    func testSwitchingEpisodeCopiesResolvesTheSelectedServersParentEvenWhenEpisodeIDsMatch() async throws {
        let listener = try LoopbackHTTPServer { request in
            if request.target.contains("/SpecialFeatures") || request.target.contains("/LocalTrailers") { return .json("[]") }
            if request.target.hasPrefix("/Users/original/Items?"), request.target.contains("Ids=foreign") {
                return .json(#"{"Items":[{"Id":"foreign","Type":"Series","Name":"Coastlines","Overview":"The opening series."}]}"#)
            }
            if request.target.hasPrefix("/Users/alternate/Items?") {
                if request.target.contains("Ids=pilot") {
                    return .json(#"{"Items":[{"Id":"pilot","Type":"Episode","Name":"Pilot","SeriesId":"local","SeriesName":"Coastlines"}]}"#)
                }
                if request.target.contains("Ids=local") {
                    return .json(#"{"Items":[{"Id":"local","Type":"Series","Name":"Coastlines","Overview":"The alternate series."}]}"#)
                }
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await listener.stop() }
        let address = try await listener.start()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        for user in ["alternate", "original"] {
            session.choosingServer = true
            let server = MediaServer(id: user, name: user, baseURL: address, provider: .jellyfin)
            try session.connect(.init(server: server, userID: user, userName: user, deviceID: "test", accessToken: "fixture"))
        }
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        let alternate = try XCTUnwrap(root.additional.first { $0.account.userID == "alternate" })
        var episode = MediaItem(id: "pilot", title: "Pilot", kind: .episode, seriesID: "foreign", sourceAccountID: root.account.id)
        episode.sources = [
            .init(accountID: root.account.id, itemID: "duplicate", kind: .episode),
            .init(accountID: root.account.id, itemID: "pilot", kind: .episode),
            .init(accountID: alternate.account.id, itemID: "pilot", kind: .episode)
        ]
        let host = NSHostingView(rootView: NavigationStack {
            MacSourceDetail(root: root, owner: root, item: episode, opensSeries: true)
                .background { MacPageBackground() }
        }.frame(width: 900, height: 760)
            .environment(session).macAppearance(root.viewer.appearance)
            .environment(\.macTransparencyPreference, .off).environment(\.appearsActive, true)
            .environment(\.accessibilityEnabled, true).environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        let window = backgroundFixturePanel(size: .init(width: 900, height: 760))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func more() async throws -> CGPoint {
            let deadline = ContinuousClock.now + .seconds(4)
            let hero = MacHero.detailHeight(width: host.bounds.width, viewport: host.bounds.height)
            let y = window.convertPoint(toScreen: .init(x: 0, y: host.bounds.height - hero + 24 + MacPageLayout.headerHeight / 2)).y
            repeat {
                if let frame = heroControlFrame("detail-more-actions", in: host, screenY: y) {
                    return window.convertPoint(fromScreen: .init(x: frame.midX, y: frame.midY))
                }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            XCTFail("Missing More actions in the series hero")
            throw AppError.invalidResponse
        }
        let button = try await more()
        try captureControl(renderedShelf(host), name: "Server-actions")
        let labels = [root.sourceLabel, alternate.sourceLabel]
        try await selectMenuItem(alternate.sourceLabel, replacing: root.sourceLabel, in: window,
                                 at: button, choices: labels, submenu: "Server")
        let deadline = ContinuousClock.now + .seconds(4)
        while await !listener.requests.contains(where: { $0.target.contains("ParentId=local") }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let requests = await listener.requests
        XCTAssertTrue(requests.contains { $0.target.contains("Ids=pilot") })
        XCTAssertTrue(requests.contains { $0.target.contains("Ids=local") })
        XCTAssertTrue(requests.contains { $0.target.contains("ParentId=local") })
        XCTAssertFalse(requests.contains { $0.target.contains("/Users/alternate/") && $0.target.contains("foreign") })
        XCTAssertTrue(session.library === root)
        let alternateButton = try await more()
        try captureControl(renderedShelf(host), name: "Server-alternate")
        try await selectMenuItem(root.sourceLabel, replacing: alternate.sourceLabel, in: window,
                                 at: alternateButton, choices: labels, submenu: "Server")
        _ = try await renderedPoint("The opening series.", in: host)
        XCTAssertTrue(session.library === root)
    }

    func testSeasonRejectsUnplayableAndConflictingChildrenWithoutReassigningTheirSource() throws {
        let series = MediaItem(id: "show", title: "Coastlines", kind: .series, sourceAccountID: "owner")
        let season = MediaItem(id: "one", title: "Season 1", kind: .season, seasonNumber: 1, seriesID: series.id)
        let episode = MediaItem(id: "pilot", title: "Pilot", kind: .episode, episodeNumber: 1)
        var external = MediaItem(id: "link", title: "Link", kind: .episode)
        external.versions = [MediaVersion(id: "version", container: "strmlnk")]
        let results = MacSeriesEpisodes.children([
            MediaItem(id: "cross", title: "Other server", kind: .episode, sourceAccountID: "another"),
            episode, episode, external, season,
            MediaItem(id: "future", title: "Future", kind: .episode, locallyValidatedPlayableSource: false),
            MediaItem(id: "another", title: "Another", kind: .episode, seriesID: "another"),
            MediaItem(id: "wrong", title: "Wrong", kind: .episode, seasonID: "two"),
            MediaItem(id: series.id, title: "Container", kind: .episode)
        ], of: series, season: season)
        XCTAssertEqual(results.count, 1)
        let resolved = try XCTUnwrap(results.first)
        XCTAssertEqual(resolved.id, episode.id)
        XCTAssertEqual(resolved.sourceAccountID, "owner")
        XCTAssertEqual(resolved.seriesID, series.id)
        XCTAssertEqual(resolved.seasonID, season.id)
        XCTAssertEqual(resolved.seasonEpisodeLabel, "S1 E1")
        XCTAssertEqual(resolved.parentTitle, series.title)
    }

    func testDirectSeasonAndRetirementDuringEpisodeRequest() async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        let listener = try LoopbackHTTPServer { request in
            if request.target.contains("ParentId=slow") {
                for await _ in gate.stream { break }
            }
            return .json("""
            {"Items":[{"Id":"second","Type":"Episode","Name":"Later","IndexNumber":2},
                      {"Id":"first","Type":"Episode","Name":"Earlier","IndexNumber":1}]}
            """)
        }
        addTeardownBlock { gate.continuation.finish(); await listener.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "server", name: "Cinema", baseURL: try await listener.start(), provider: .emby)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { if library.active { library.deactivate() } }
        func season(_ id: String) -> MediaItem {
            MediaItem(id: id, title: "Season 1", kind: .season, seasonNumber: 1, seriesID: "show",
                      sourceAccountID: library.account.id)
        }
        let direct = MacSeriesEpisodes()
        await direct.load(season("one"), library: library, session: session)
        XCTAssertEqual(direct.episodes.value?.map(\.id), ["first", "second"])
        XCTAssertEqual(direct.episodes.value?.first?.seasonID, "one")
        XCTAssertTrue(direct.seasons.isEmpty)

        let pending = MacSeriesEpisodes()
        let slow = Task { await pending.load(season("slow"), library: library, session: session) }
        defer { gate.continuation.finish(); slow.cancel() }
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await listener.requests.contains { $0.target.contains("ParentId=slow") }) {
            guard ContinuousClock.now < deadline else { return XCTFail("Missing in-flight season request") }
            try await Task.sleep(for: .milliseconds(20))
        }
        library.deactivate()
        gate.continuation.finish()
        await slow.value
        XCTAssertNil(pending.episodes.value)
        XCTAssertTrue(pending.seasons.isEmpty)
    }

    func testHostedSeriesOpensResumeSeasonSwitchesAndPlaysFromSelectedAccount() async throws {
        try await exerciseWatchedThrough(rejectResumeEpisode: false)
    }

    func testPosterDownloadMenuConfirmsOnlyTheSelectedVersionAndHonorsCancel() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0, localState: state)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: suite, name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")),
                                 provider: .plex)
        try session.connect(.init(server: server, userID: "viewer", userName: "Viewer", deviceID: suite, accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let downloads = try XCTUnwrap(library.downloads)
        let account = library.account
        let movie = MediaItem(id: "film", title: "Crossing", kind: .movie, sourceAccountID: account.id, versions: [
            .init(id: "hd", sourceItemID: "film", sourceAccountID: account.id),
            .init(id: "4k", sourceItemID: "film", sourceAccountID: account.id)
        ]).selectingVersion("4k")
        let records = movie.versions.map { version in
            DownloadedMediaRecord(identity: .sameItemID(movie.id), versionID: version.id, sourceKind: .managedHTTP,
                                  status: version.id == "4k" ? .completed : .paused,
                                  managedHTTPSource: .init(provider: .plex, accountID: account.id, itemID: movie.id,
                                                           mediaSourceID: version.id),
                                  localFileName: "saved.mp4", snapshot: .init(item: movie, sourceUserID: account.userID))
        }
        _ = try await downloads.registry.beginDownloads(records)
        await downloads.reload()
        XCTAssertEqual(downloads.detailRecord(for: movie, version: movie.selectedVersion)?.status, .completed)
        let host = NSHostingView(rootView: NavigationStack {
            ScrollView { MacPoster(item: movie).frame(width: 180) }
        }.environment(session).environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        let window = heroActionPanel(size: .init(width: 360, height: 380))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let caption = try await renderedPoint("Crossing", in: host)
        let point = CGPoint(x: caption.x, y: caption.y + 80)
        try await choose("Remove Download", inspect: { menu in
            XCTAssertNil(menu.item(withTitle: "Resume Download"))
            XCTAssertNil(menu.item(withTitle: "Download"))
        }) {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        try await waitForSheet(window, open: true)
        try XCTUnwrap(window.attachedSheet).cancelOperation(nil)
        try await waitForSheet(window, open: false)
        let remaining = await downloads.registry.all()
        XCTAssertEqual(Set(remaining.map(\.identityKey)), Set(records.map(\.identityKey)))
    }

    func testPartialWatchedThroughKeepsResumeOnlyOnTheRejectedEpisode() async throws {
        try await exerciseWatchedThrough(rejectResumeEpisode: true)
    }

    private func exerciseWatchedThrough(rejectResumeEpisode: Bool) async throws {
        actor History {
            private(set) var watched = Set<String>()
            func mark(_ id: String) { watched.insert(id) }
            private(set) var refreshing = false
            func beginRefresh() {
                watched.remove("coast")
                refreshing = true
            }
        }
        let history = History()
        let refresh = AsyncStream.makeStream(of: Void.self)
        defer { refresh.continuation.finish() }
        let media = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")))
        func cover(_ colors: [Color], symbol: String) throws -> Data {
            let image = LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                .overlay { Image(systemName: symbol).font(.largeTitle).foregroundStyle(.white.opacity(0.8)) }
                .frame(width: 480, height: 270)
            return try XCTUnwrap(ImageRenderer(content: image).nsImage?.tiffRepresentation)
        }
        let showArt = try cover([.blue, .indigo], symbol: "water.waves")
        let summer = try cover([.orange, .red], symbol: "sun.max.fill")
        let winter = try cover([.green, .teal], symbol: "mountain.2.fill")
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.contains("/Images/") {
                let art = path.contains("/coast/") ? summer : path.contains("/alpine/") ? winter : showArt
                return .init(headers: ["Content-Type": "image/tiff"], body: art)
            }
            let watched = await history.watched
            let coastPlayed = watched.contains("coast")
            let episode = """
            {"Id":"coast","Type":"Episode","SeriesId":"show","SeasonId":"one","SeriesName":"Coastlines",
             "ParentIndexNumber":1,"IndexNumber":1,"Name":"The secret cove","Overview":"A surprise on the shore.",
             "ImageTags":{"Primary":"sun"},"RunTimeTicks":350000000,
             "UserData":{"Played":\(coastPlayed),"PlaybackPositionTicks":\(coastPlayed ? 0 : 140000000)}}
            """
            let alpine = """
            {"Id":"alpine","Type":"Episode","SeriesId":"show","SeasonId":"two","SeriesName":"Coastlines",
            "ParentIndexNumber":2,"IndexNumber":1,"Name":"A northern passage","RunTimeTicks":16200000000,
            "ImageTags":{"Primary":"mountain"},"UserData":{"Played":true},
            "Overview":"A team of naturalists follows the fjords north through the islands."}
            """
            switch path {
            case "/Users/viewer/Items" where request.target.contains("Ids=show"):
                return .json("""
                {"Items":[{"Id":"show","Type":"Series","Name":"Coastlines","BackdropImageTags":["wide"],
                "Overview":"Tracing the changing edge of the sea.","LocalTrailerCount":0,"SpecialFeatureCount":0}]}
                """)
            case "/Users/viewer/Items" where request.target.contains("ParentId=show"):
                return .json("""
                {"Items":[{"Id":"one","Type":"Season","ParentId":"show","IndexNumber":1,"Name":"Season 1"},
                          {"Id":"two","Type":"Season","ParentId":"show","IndexNumber":2,"Name":"Season 2"}]}
                """)
            case "/Users/viewer/Items" where request.target.contains("ParentId=two") || request.target.contains("Ids=alpine"):
                return .json(#"{"Items":[\#(alpine)]}"#)
            case "/Shows/show/Episodes" where !request.target.contains("UserId=viewer"):
                return .init(status: 403)
            case "/Shows/show/Episodes" where request.target.contains("SeasonId=two"):
                return .json(#"{"Items":[\#(alpine)]}"#)
            case "/Shows/show/Episodes" where request.target.contains("SeasonId=one"):
                if await history.refreshing {
                    for await _ in refresh.stream { break }
                }
                return .json("""
                {"Items":[{"Id":"future","Type":"Episode","SeriesId":"show","SeasonId":"one",
                "ParentIndexNumber":1,"IndexNumber":2,"Name":"Unexpected discovery","RunTimeTicks":16200000000,
                "Overview":"A hidden ending.","ImageTags":{"Primary":"future"},
                "UserData":{"Played":\(watched.contains("future"))}},\(episode)]}
                """)
            case "/Users/viewer/Items" where request.target.contains("Ids=coast"):
                return .json(#"{"Items":[\#(episode)]}"#)
            case "/Users/viewer/Items/coast": return .json(episode)
            case "/Users/viewer/Items/alpine": return .json(alpine)
            case "/Items/coast/Refresh": return .init(status: 204)
            case "/Users/viewer/PlayedItems/coast", "/Users/viewer/PlayedItems/future":
                guard request.method == "POST", let id = path.split(separator: "/").last else { return .init(status: 405) }
                if rejectResumeEpisode && id == "coast" { return .init(status: 404) }
                await history.mark(String(id))
                return .json("{}")
            case "/Items/alpine/PlaybackInfo":
                return .json(#"{"MediaSources":[{"Id":"alpine-hd","Container":"mp4","SupportsDirectPlay":true}]}"#)
            case "/Items/coast/PlaybackInfo":
                return .json("""
                {"MediaSources":[{"Id":"coast-hd","Container":"mp4","Bitrate":500000,"SupportsDirectPlay":true,
                 "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1280,"Height":720}]}]}
                """)
            case "/Videos/coast/stream.mp4":
                return MacPlaybackTests.mediaResponse(request, media: media, type: "video/mp4", etag: "coast")
            case "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped": return .init(status: 204)
            default: return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        addTeardownBlock { await listener.stop() }
        let address = try await listener.start()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults, initialVolume: 0, localState: rejectResumeEpisode ? nil : state)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        for user in ["viewer", "other"] {
            session.choosingServer = true
            let server = MediaServer(id: user, name: "Cinema", baseURL: address, provider: .jellyfin)
            try session.connect(UserSession(server: server, userID: user, userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        }
        let root = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); session.closePlayer(); root.deactivate() }
        let owner = try XCTUnwrap(root.additional.first { $0.account.userID == "viewer" })
        let viewer = try XCTUnwrap(session.viewer)
        viewer.spoilers.settings = .init(isEnabled: true, mode: .placeholder)
        viewer.playback.settings.versionSelectionMode = .serverOrder
        viewer.playback.settings.askBeforeResuming = false
        viewer.playback.settings.resumeRewindInterval = .off
        let show = MediaItem(id: "show", title: "Coastlines", kind: .series, sourceAccountID: owner.account.id)
        root.continuing = [
            MediaItem(id: "wrong", title: "Other copy", kind: .episode, seriesID: "show", seasonID: "one",
                      sourceAccountID: root.account.id),
            MediaItem(id: "alpine", title: "A northern passage", kind: .episode, seriesID: "show", seasonID: "two",
                      sourceAccountID: owner.account.id)
        ]
        let palette = ThemePalette.palette(for: .system, systemColorScheme: .dark)
        let host = NSHostingView(rootView: NavigationStack {
            MacDetail(library: owner, item: show).background { MacPageBackground() }
        }
        .environment(session).environment(\.themePalette, palette).environment(\.colorScheme, .dark)
        .environment(\.locale, Locale(identifier: "en_US"))
        .tint(palette.accent).transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = backgroundFixturePanel(size: .init(width: 540, height: 860))
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        let sampleInset = 60
        var placeholderPoint: CGPoint?
        func rendered(_ name: String, expectsPlaceholder: Bool = false, matching: (NSColor) -> Bool) async throws -> CGPoint {
            let deadline = ContinuousClock.now + .seconds(6)
            while ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let scale = bitmap.pixelsWide / Int(host.bounds.width)
                var episodeY: Int?
                let layout = MacRailLayout(width: host.bounds.width - MacRailLayout.inset, preferredWidth: 260, scale: 1)
                let x = Int(MacRailLayout.inset) + sampleInset
                for y in 400..<Int(host.bounds.height) {
                    guard let color = bitmap.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB) else { continue }
                    if episodeY == nil, matching(color) { episodeY = y }
                    guard let episodeY else { continue }
                    if expectsPlaceholder {
                        let secondX = x + Int(layout.pitch)
                        guard let second = bitmap.colorAt(x: secondX * scale, y: (episodeY + 20) * scale)?.usingColorSpace(.sRGB),
                              second.blueComponent > second.redComponent + 0.4 else { continue }
                        placeholderPoint = CGPoint(x: CGFloat(secondX), y: host.bounds.height - CGFloat(episodeY + 20))
                    }
                    try captureControl(await compositedFixture(window), name: "\(name)-dark-\(Int(host.bounds.width))")
                    return CGPoint(x: CGFloat(x), y: host.bounds.height - CGFloat(episodeY + 20))
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTFail("Missing \(name) episode artwork")
            throw AppError.invalidResponse
        }
        _ = try await rendered("Series-Watched") { $0.greenComponent > $0.redComponent + 0.28 && $0.greenComponent > $0.blueComponent }
        try click(window, at: try await renderedPoint("Season 1", in: host))
        let orange: (NSColor) -> Bool = { $0.redComponent > $0.blueComponent + 0.45 }
        _ = try await rendered("Series-Resume", matching: orange)
        window.setContentSize(CGSize(width: 1140, height: 1000))
        let target = try await rendered("Series-Resume", expectsPlaceholder: true, matching: orange)
        let requests = await listener.requests
        XCTAssertEqual(requests.filter { $0.target.hasPrefix("/Shows/show/Episodes") }.count, 2)
        XCTAssertFalse(requests.contains { $0.target.contains("/future/Images/") || $0.target.contains("PlaybackInfo") })
        XCTAssertNil(session.player)
        func openMenu(at point: CGPoint) throws {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        if !rejectResumeEpisode {
            let downloads = try XCTUnwrap(owner.downloads)
            func cancelDownload(_ title: String, at point: CGPoint) async throws {
                try await choose(title) { try openMenu(at: point) }
                try await waitForSheet(window, open: true)
                let sheet = try XCTUnwrap(window.attachedSheet)
                _ = try await renderedPoint("Selected: 1", in: XCTUnwrap(sheet.contentView))
                sheet.cancelOperation(nil)
                try await waitForSheet(window, open: false)
                let records = await downloads.registry.all()
                XCTAssertTrue(records.isEmpty)
                XCTAssertNil(downloads.failure)
            }
            try await cancelDownload("Download", at: target)
            downloads.settings.preferences.asksBeforeDownloading = false
            let otherSeason = try await renderedPoint("Season 2", in: host)
            try await cancelDownload("Download Season", at: otherSeason)
            let selectionRequests = await listener.requests
            XCTAssertTrue(selectionRequests.contains { $0.target.hasPrefix("/Users/viewer/Items?") && $0.target.contains("ParentId=two") })
            XCTAssertFalse(selectionRequests.contains { $0.target.hasPrefix("/Users/other/Items?") && $0.target.contains("Ids=coast") })
        }
        try await choose("Refresh Metadata", inspect: { menu in
            XCTAssertNil(menu.item(withTitle: "Mark Watched Up to Here"))
            XCTAssertEqual(menu.item(withTitle: "Download") != nil, !rejectResumeEpisode)
            XCTAssertNotNil(menu.item(withTitle: "Start Over"))
            XCTAssertNotNil(menu.item(withTitle: "Episode Details"))
            XCTAssertNotNil(menu.item(withTitle: "Season Details"))
        }) { try click(window, at: CGPoint(x: MacRailLayout.inset + 22, y: target.y)) }
        let refreshDeadline = ContinuousClock.now + .seconds(4)
        while await !listener.requests.contains(where: { $0.method == "POST" && $0.target.hasPrefix("/Items/coast/Refresh?") }) {
            guard ContinuousClock.now < refreshDeadline else { return XCTFail("Missing episode refresh") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let revision = root.revision
        try await choose("Mark Watched Up to Here") {
            let second = try XCTUnwrap(placeholderPoint)
            try click(window, at: CGPoint(x: second.x - CGFloat(sampleInset) + 22, y: second.y))
        }
        let writeDeadline = ContinuousClock.now + .seconds(4)
        while root.revision == revision {
            guard ContinuousClock.now < writeDeadline else { return XCTFail("Missing episode batch refresh") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let writes = await listener.requests.filter { $0.target.contains("/PlayedItems/") }
        XCTAssertTrue(writes.allSatisfy { $0.method == "POST" })
        XCTAssertEqual(writes.map { String($0.target.prefix { $0 != "?" }) },
                       ["/Users/viewer/PlayedItems/coast", "/Users/viewer/PlayedItems/future"])
        _ = try await renderedPoint("Unexpected discovery", in: host)
        if !rejectResumeEpisode { _ = try await renderedPoint("The secret cove", in: host) }
        let image = try await compositedFixture(window)
        try captureControl(image, name: rejectResumeEpisode ? "Series-Partial" : "Series-Reloaded")
        let scan = VNRecognizeTextRequest()
        try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([scan])
        let labels = (scan.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        XCTAssertFalse(labels.contains("Start Over") || labels.contains("Resume"), labels)
        XCTAssertEqual(labels.contains("The secret cove"), !rejectResumeEpisode, labels)
        let lastSeason = await listener.requests.last { $0.target.hasPrefix("/Shows/show/Episodes") }
        XCTAssertTrue(lastSeason?.target.contains("SeasonId=one") == true)
        XCTAssertTrue(session.library === root)
        XCTAssertEqual(session.failure, rejectResumeEpisode ? AppError.notFound.userMessage : nil)
        session.failure = nil
        try click(window, at: target)
        let deadline = ContinuousClock.now + .seconds(8)
        while session.player == nil, session.failure == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)
        XCTAssertEqual(player.title == "The secret cove", !rejectResumeEpisode)
        let start: TimeInterval = rejectResumeEpisode ? 14 : 0
        XCTAssertEqual(try XCTUnwrap(player.request?.startPosition), start, accuracy: 0.05)
        guard case .authenticatedHTTP(let source) = player.request?.playbackSource else {
            return XCTFail("Missing managed episode playback")
        }
        XCTAssertEqual(source.itemID, "coast")
        XCTAssertEqual(source.accountID, owner.account.id)
        let playerWindow = offscreenWindow(size: window.frame.size)
        defer { playerWindow.close() }
        playerWindow.contentView = NSHostingView(rootView: MacPlayerView(player: player, close: session.closePlayer))
        playerWindow.orderBack(nil)
        let frameDeadline = ContinuousClock.now + .seconds(8)
        while !player.engine.hasFirstFrameReadyForDisplay || player.state != .playing || player.engine.currentTime <= start {
            guard ContinuousClock.now < frameDeadline else { return XCTFail("Episode did not advance from \(start)s") }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertLessThan(player.engine.currentTime, start + 1)
        XCTAssertEqual(player.engine.volume, 0)
        let before = await listener.requests.filter { $0.target.hasPrefix("/Shows/show/Episodes") }.count
        await history.beginRefresh()
        session.closePlayer()
        let returnDeadline = ContinuousClock.now + .seconds(5)
        while await listener.requests.filter({ $0.target.hasPrefix("/Shows/show/Episodes") }).count == before {
            guard ContinuousClock.now < returnDeadline else { return XCTFail("No post-playback refresh") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let retained = try await rendered("Series-Returning", matching: orange)
        XCTAssertEqual(retained, target)
        refresh.continuation.finish()
        if !rejectResumeEpisode {
            _ = try await renderedPoint("Episode 1", in: host)
            let updated = try await rendered("Series-Resumed", matching: orange)
            XCTAssertEqual(updated, target)
            let bitmap = try renderedShelf(host)
            let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
            let second = try XCTUnwrap(placeholderPoint)
            let layout = MacRailLayout(width: host.bounds.width - MacRailLayout.inset, preferredWidth: 260, scale: 1)
            let y = host.bounds.height - second.y - 20 + layout.cardWidth * 9 / 16 - 20
            let still = try XCTUnwrap(bitmap.colorAt(x: Int(second.x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(still.blueComponent, still.redComponent + 0.15, "Mixed spoiler states must keep equal still heights")
        }
    }

}

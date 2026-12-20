import AppKit
import CoreModels
import CoreSecureStore
@testable import EnginePlozzigenMac
import FeatureAuthCore
import SharedRendering
import SwiftUI
import Vision
import XCTest
@testable import AppShellMac

@MainActor
final class MacSeriesTests: XCTestCase {
    func testContinueWatchingOpensOwningSeriesAcrossLiveThemeChanges() async throws {
        let cover = LinearGradient(colors: [.blue, .indigo], startPoint: .leading, endPoint: .trailing)
            .overlay { Image(systemName: "water.waves").font(.largeTitle).foregroundStyle(.white) }
            .frame(width: 480, height: 270)
        let art = try XCTUnwrap(ImageRenderer(content: cover).nsImage?.tiffRepresentation)
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            switch path {
            case "/Users/viewer/Items" where request.target.contains("Ids=animated"):
                return .json("""
                {"Items":[{"Id":"animated","Type":"Series","Name":"Coastlines","ProductionYear":2005,
                 "Overview":"Tracing the changing edge of the sea.","BackdropImageTags":["original"],
                 "LocalTrailerCount":0,"SpecialFeatureCount":0}]}
                """)
            case "/Users/viewer/Items" where request.target.contains("ParentId=animated"):
                return .json("""
                {"Items":[{"Id":"one","Type":"Season","IndexNumber":1,"Name":"Season 1"},
                          {"Id":"two","Type":"Season","IndexNumber":2,"Name":"Season 2"}]}
                """)
            case "/Shows/animated/Episodes":
                let second = request.target.contains("SeasonId=two")
                return .json("""
                {"Items":[{"Id":"\(second ? "cove" : "bay")","Type":"Episode","SeriesId":"animated",
                 "Name":"\(second ? "Hidden cove" : "The bay")","ParentIndexNumber":\(second ? 2 : 1),
                 "IndexNumber":1,"RunTimeTicks":18000000000,"ImageTags":{"Primary":"still"}}]}
                """)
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
        let session = MacSession(defaults: defaults, initialVolume: 0)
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
                                seasonNumber: 2, episodeNumber: 1, seriesID: "animated", seasonID: "two",
                                runtime: 1800, resumePosition: 900, sourceAccountID: library.account.id)
        library.continuing = [episode]
        library.home.setContinueWatchingAction(.openDetails)
        library.home.applyRows(.init(enabled: [.global(.continueWatching)], disabled: [.global(.recentlyAdded), .global(.watchlist)]),
                               choices: MacHome.choices(for: library))
        let host = NSHostingView(rootView: MacBrowser(library: library).environment(session)
            .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.macTransparencyPreference, .off)
            .environment(\._accessibilityReduceMotion, true).macAppearance(viewer.appearance))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 1060, height: 800))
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
        let picker = try XCTUnwrap(firstPicker(in: host))
        XCTAssertEqual(picker.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .darkAqua)
        XCTAssertEqual(picker.selectedSegment, 1)
        let target = try XCTUnwrap(MacContinueWatchingTarget(item: episode, root: library) { true })
        let resume = MacHeroPlayback.knownTarget(for: try XCTUnwrap(target.show), session: session)
        XCTAssertEqual(resume?.id, episode.id)
        XCTAssertEqual(resume?.resumePosition, episode.resumePosition)
        picker.selectedSegment = 0
        XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
        viewer.appearance.theme = .pureBlack
        _ = try await renderedPoint("The bay", in: host, capture: "Show-Black")
        XCTAssertEqual(picker.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .darkAqua)
        viewer.appearance.theme = .light
        _ = try await renderedPoint("The bay", in: host, capture: "Show-Light")
        XCTAssertEqual(picker.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .aqua)
        XCTAssertEqual(picker.selectedSegment, 0)
        let requests = await listener.requests
        XCTAssertTrue(requests.contains { $0.target.contains("/Items/animated/Images/Backdrop") })
        XCTAssertFalse(requests.contains { $0.target.contains("Ids=cove") || $0.target.contains("PlaybackInfo") })
        XCTAssertNil(session.player)
    }

    func testSwitchingEpisodeCopiesResolvesTheSelectedServersParentEvenWhenEpisodeIDsMatch() async throws {
        let listener = try LoopbackHTTPServer { request in
            if request.target.hasPrefix("/Users/alternate/Items?") {
                if request.target.contains("Ids=pilot") {
                    return .json(#"{"Items":[{"Id":"pilot","Type":"Episode","Name":"Pilot","SeriesId":"local","SeriesName":"Coastlines"}]}"#)
                }
                if request.target.contains("Ids=local") {
                    return .json(#"{"Items":[{"Id":"local","Type":"Series","Name":"Coastlines","Overview":"The original series."}]}"#)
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
        let episode = MediaItem(id: "pilot", title: "Pilot", kind: .episode, seriesID: "foreign", sourceAccountID: root.account.id)
        let copy = episode.selectingSource(.init(accountID: alternate.account.id, itemID: "pilot", kind: .episode), explicit: true)
        let host = NSHostingView(rootView: NavigationStack {
            MacEpisodeDestination(library: alternate, original: episode, episode: copy)
                .background { MacPageBackground() }
        }.environment(session).macAppearance(root.viewer.appearance))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 900, height: 760))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let deadline = ContinuousClock.now + .seconds(4)
        while await !listener.requests.contains(where: { $0.target.contains("ParentId=local") }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let requests = await listener.requests
        XCTAssertTrue(requests.contains { $0.target.contains("Ids=pilot") })
        XCTAssertTrue(requests.contains { $0.target.contains("Ids=local") })
        XCTAssertTrue(requests.contains { $0.target.contains("ParentId=local") })
        XCTAssertFalse(requests.contains { $0.target.contains("foreign") || $0.target.contains("/Users/original/Items") })
    }

    private func firstPicker(in view: NSView) -> NSSegmentedControl? {
        if let picker = view as? NSSegmentedControl, !picker.isHiddenOrHasHiddenAncestor { return picker }
        for child in view.subviews {
            if let picker = firstPicker(in: child) { return picker }
        }
        return nil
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

    func testPartialWatchedThroughKeepsResumeOnlyOnTheRejectedEpisode() async throws {
        try await exerciseWatchedThrough(rejectResumeEpisode: true)
    }

    private func exerciseWatchedThrough(rejectResumeEpisode: Bool) async throws {
        actor History {
            private(set) var watched = Set<String>()
            func mark(_ id: String) { watched.insert(id) }
        }
        let history = History()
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
            case "/Shows/show/Episodes" where !request.target.contains("UserId=viewer"):
                return .init(status: 403)
            case "/Shows/show/Episodes" where request.target.contains("SeasonId=two"):
                return .json("""
                {"Items":[{"Id":"alpine","Type":"Episode","SeriesId":"show","SeasonId":"two","SeriesName":"Coastlines",
                "ParentIndexNumber":2,"IndexNumber":1,"Name":"A northern passage","RunTimeTicks":16200000000,
                "ImageTags":{"Primary":"mountain"},"UserData":{"Played":true},
                "Overview":"A team of naturalists follows the fjords north through the islands."}]}
                """)
            case "/Shows/show/Episodes" where request.target.contains("SeasonId=one"):
                return .json("""
                {"Items":[{"Id":"future","Type":"Episode","SeriesId":"show","SeasonId":"one",
                "ParentIndexNumber":1,"IndexNumber":2,"Name":"Unexpected discovery","RunTimeTicks":16200000000,
                "Overview":"A hidden ending.","ImageTags":{"Primary":"future"},
                "UserData":{"Played":\(watched.contains("future"))}},\(episode)]}
                """)
            case "/Users/viewer/Items" where request.target.contains("Ids=coast"):
                return .json(#"{"Items":[\#(episode)]}"#)
            case "/Users/viewer/Items/coast": return .json(episode)
            case "/Items/coast/Refresh": return .init(status: 204)
            case "/Users/viewer/PlayedItems/coast", "/Users/viewer/PlayedItems/future":
                guard request.method == "POST", let id = path.split(separator: "/").last else { return .init(status: 405) }
                if rejectResumeEpisode && id == "coast" { return .init(status: 404) }
                await history.mark(String(id))
                return .json("{}")
            case "/Items/coast/PlaybackInfo":
                return .json("""
                {"MediaSources":[{"Id":"coast-hd","Container":"mp4","SupportsDirectPlay":true,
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
        let session = MacSession(defaults: defaults, initialVolume: 0)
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
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 540, height: 860), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }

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
                for y in 470..<Int(host.bounds.height) {
                    guard let color = bitmap.colorAt(x: 55 * scale, y: y * scale)?.usingColorSpace(.sRGB) else { continue }
                    if episodeY == nil, matching(color) { episodeY = y }
                    guard let episodeY, !expectsPlaceholder || color.blueComponent > color.redComponent + 0.4 else { continue }
                    if expectsPlaceholder {
                        placeholderPoint = CGPoint(x: 55, y: host.bounds.height - CGFloat(y + 20))
                    }
                    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                    attachment.name = "\(name)-dark-\(Int(host.bounds.width))"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                    return CGPoint(x: 55, y: host.bounds.height - CGFloat(episodeY + 20))
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTFail("Missing \(name) episode artwork")
            throw AppError.invalidResponse
        }
        _ = try await rendered("Series-Watched") { $0.greenComponent > $0.redComponent + 0.28 && $0.greenComponent > $0.blueComponent }
        let control = try XCTUnwrap(firstPicker(in: host))
        XCTAssertEqual(control.selectedSegment, 1)
        control.selectedSegment = 0
        XCTAssertTrue(control.sendAction(control.action, to: control.target))
        let orange: (NSColor) -> Bool = { $0.redComponent > $0.blueComponent + 0.45 }
        _ = try await rendered("Series-Resume", expectsPlaceholder: true, matching: orange)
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
        try await choose("Refresh Metadata", inspect: { menu in
            XCTAssertNil(menu.item(withTitle: "Mark Watched Up to Here"))
            XCTAssertNotNil(menu.item(withTitle: "Start Over"))
        }) { try openMenu(at: target) }
        let refreshDeadline = ContinuousClock.now + .seconds(4)
        while await !listener.requests.contains(where: { $0.method == "POST" && $0.target.hasPrefix("/Items/coast/Refresh?") }) {
            guard ContinuousClock.now < refreshDeadline else { return XCTFail("Missing episode refresh") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let revision = root.revision
        try await choose("Mark Watched Up to Here") { try openMenu(at: XCTUnwrap(placeholderPoint)) }
        let writeDeadline = ContinuousClock.now + .seconds(4)
        while root.revision == revision {
            guard ContinuousClock.now < writeDeadline else { return XCTFail("Missing episode batch refresh") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let writes = await listener.requests.filter { $0.target.contains("/PlayedItems/") }
        XCTAssertTrue(writes.allSatisfy { $0.method == "POST" })
        XCTAssertEqual(writes.map { String($0.target.prefix { $0 != "?" }) },
                       ["/Users/viewer/PlayedItems/coast", "/Users/viewer/PlayedItems/future"])
        let second = try XCTUnwrap(placeholderPoint)
        let resume = try await verifyEpisodeRows(host, first: target, second: second, hasResume: rejectResumeEpisode)
        XCTAssertEqual(firstPicker(in: host)?.selectedSegment, 0)
        XCTAssertTrue(session.library === root)
        XCTAssertEqual(session.failure, rejectResumeEpisode ? AppError.notFound.userMessage : nil)
        session.failure = nil
        try click(window, at: resume ?? target)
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
        window.contentView = NSHostingView(rootView: MacPlayerView(player: player, close: session.closePlayer))
        let frameDeadline = ContinuousClock.now + .seconds(8)
        while !player.engine.hasFirstFrameReadyForDisplay || player.state != .playing || player.engine.currentTime <= start {
            guard ContinuousClock.now < frameDeadline else { return XCTFail("Episode did not advance from \(start)s") }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertLessThan(player.engine.currentTime, start + 1)
        XCTAssertEqual(player.engine.volume, 0)
    }

    private func verifyEpisodeRows(_ host: NSView, first: CGPoint, second: CGPoint, hasResume: Bool) async throws -> CGPoint? {
        let deadline = ContinuousClock.now + .seconds(8)
        // The two thumbnail click points are 20 points below each row's top edge.
        let rowSpacing = first.y - second.y
        let top = first.y + 20
        XCTAssertGreaterThan(rowSpacing, 0)
        var rows = ["", ""]
        repeat {
            try await Task.sleep(for: .milliseconds(40))
            let bitmap = try renderedShelf(host)
            let scan = VNRecognizeTextRequest()
            scan.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([scan])
            rows = ["", ""]
            var resume: CGPoint?
            for observation in scan.results ?? [] {
                guard let text = observation.topCandidates(1).first else { continue }
                let y = observation.boundingBox.midY * host.bounds.height
                guard y < top, y > top - 2 * rowSpacing else { continue }
                let index = y > top - rowSpacing ? 0 : 1
                rows[index] += " " + text.string
                if index == 0, let range = text.string.range(of: "Resume"),
                   let box = try text.boundingBox(for: range)?.boundingBox {
                    resume = .init(x: box.midX * host.bounds.width, y: box.midY * host.bounds.height)
                }
            }
            guard rows[1].contains("Unexpected discovery"), rows[1].contains("Watched"),
                  !rows[1].contains("Resume"), rows[0].contains("Watched") == !hasResume,
                  rows[0].contains("The secret cove") == !hasResume, rows[0].contains("Resume") == hasResume,
                  (resume != nil) == hasResume else { continue }
            let image = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                      uniformTypeIdentifier: "public.png")
            image.name = hasResume ? "Series-Partial" : "Series-Reloaded"
            image.lifetime = .keepAlways
            add(image)
            return resume
        } while ContinuousClock.now < deadline
        XCTFail("Unexpected episode badges and resume actions after reload: \(rows)")
        throw AppError.invalidResponse
    }
}

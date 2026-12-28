import AppKit
import CoreModels
import CoreSecureStore
import FeatureAuthCore
import MediaDownloads
import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacMediaPolishTests: XCTestCase {
    func testDownloadRowContextMenuUsesAvailableActions() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        let size = CGSize(width: 440, height: 140)
        let cases: [(DownloadStatus, Bool, [String])] = [
            (.downloading, false, ["Pause", "Go to Show", "Remove"]),
            (.paused, false, ["Resume", "Go to Show", "Remove"]),
            (.failed, false, ["Retry", "Go to Show", "Remove"]),
            (.completed, false, ["Play", "Go to Show", "Retry Subtitles", "Remove"]),
            (.completed, true, ["Play", "Remove"]),
            (.paused, true, ["Remove"])
        ]
        for (status, offline, actions) in cases {
            let window = backgroundFixturePanel(size: size)
            defer { window.close() }
            var record = DownloadedMediaRecord(
                identity: .sameItemID("episode"), sourceKind: .managedHTTP, status: status,
                localFileName: "episode.mp4", bytesDownloaded: 450_000_000, totalBytes: 900_000_000,
                snapshot: .init(title: "Hidden ending", kind: .episode, seriesTitle: "The Crossing",
                                seriesID: "series", seasonNumber: 1, episodeNumber: 3)
            )
            if status == .completed { record.subtitleStatus = .unavailable }
            let label = MacDownloadLabel(record, spoilers: .init(isEnabled: true))
            var invoked: [String] = []
            let row = MacDownloadRow(record: record, label: label, open: {
                invoked.append("Details")
            }, play: {
                invoked.append("Play")
            }, pause: {
                invoked.append("Pause")
            }, restart: {
                invoked.append(status == .paused ? "Resume" : "Retry")
            }, remove: {
                invoked.append("Remove")
            }, refresh: {
                invoked.append("Retry Subtitles")
            }, offline: offline, goToSource: {
                invoked.append("Go to Show")
            })
            let host = NSHostingView(rootView: NavigationStack {
                ScrollView { row.frame(width: size.width) }
            }.environment(session).environment(\.locale, Locale(identifier: "en_US")))
            host.sizingOptions = []
            window.contentView = host
            window.orderBack(nil)
            let title = try await renderedPoint("The Crossing", in: host)
            let artwork = CGPoint(x: 40, y: title.y - 22)
            let inspect: @MainActor (NSMenu) -> Void = { menu in
                XCTAssertEqual(menu.items.filter { $0.isEnabled && !$0.isHidden && !$0.title.isEmpty }.map(\.title), actions)
            }
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: .rightMouseDown, location: artwork, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            let more = CGPoint(x: size.width - 22, y: artwork.y)
            try await choose("Remove", inspect: inspect) { try click(window, at: more) }
            try await choose(actions[0], inspect: inspect) { window.sendEvent(event) }
            XCTAssertEqual(invoked, ["Remove", actions[0]])
            try click(window, at: artwork)
            let direct = offline && status != .completed ? [] : ["Details"]
            XCTAssertEqual(invoked, ["Remove", actions[0]] + direct)
        }
    }

    func testMusicBrowserOpensPlaylistAndTargetsRepeatedSong() async throws {
        try await exerciseMusicBrowser(search: false)
    }

    func testMusicSearchPagesScopedCatalogAndRestoresResultsAfterArtistAndAlbum() async throws {
        try await exerciseMusicBrowser(search: true)
    }

    func testSidebarLeavesAlbumAndRestoresItOnlyForMusic() async throws {
        let cover = try XCTUnwrap(ImageRenderer(content: HomePreviewArtwork().frame(width: 320, height: 320))
            .nsImage?.tiffRepresentation)
        let albumJSON = #"{"Id":"coast","Type":"MusicAlbum","Name":"Western Coast","AlbumArtist":"Echo Grove","UserData":{"LastPlayedDate":"2026-06-02T00:00:00Z"}}"#
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("/Images/") {
                return .init(headers: ["Content-Type": "image/tiff"], body: cover)
            }
            if request.target.prefix(while: { $0 != "?" }).hasSuffix("/Items/coast") { return .json(albumJSON) }
            if request.target.contains("MusicAlbum") {
                return .json(#"{"Items":[\#(albumJSON)]}"#)
            }
            if request.target.contains("ParentId=coast") {
                return .json(#"{"Items":[{"Id":"track","Type":"Audio","Name":"Driftwood","Artists":["Echo Grove"]}]}"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0,
                                 localState: try DurableLocalStateStore(secureStore: InMemorySecureStore()))
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let source = MediaServer(id: "records", name: "Records", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(.init(server: source, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        library.libraries = [.init(id: "shelf", title: "My Records", kind: .folder, isMusic: true)]
        library.loaded = true
        library.hero.settings.isEnabled = false
        library.viewer.appearance.theme = .dark
        MacNavigationPlan(library: library).apply(.show, to: NavigationLibraryLayout.downloadsKey)
        let host = NSHostingView(rootView: MacBrowser(library: library).environment(session)
            .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "en_US"))
            .macAppearance(library.viewer.appearance).environment(\._accessibilityReduceMotion, true)
            .environment(\._accessibilityReduceTransparency, true))
        let window = offscreenWindow(size: .init(width: 1040, height: 680))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let music = try await rendered("My Records", in: host)
        let home = try await rendered("Home", in: host)
        let watchlist = try await rendered("Watchlist", in: host)
        let downloads = try await rendered("Downloads", in: host)
        let search = try await rendered("Search", in: host)
        func titleOrigin(_ page: String, checkRail: Bool = false) throws -> CGPoint {
            let frame = try renderedShelf(host)
            try captureControl(frame, name: "Page-\(page)")
            let scale = frame.pixelsWide / Int(host.bounds.width)
            func ink(in rows: Range<Int>) throws -> CGPoint {
                var left = frame.pixelsWide
                var top = frame.pixelsHigh
                for y in (rows.lowerBound * scale)..<(rows.upperBound * scale) {
                    for x in (215 * scale)..<(400 * scale) {
                        if let color = frame.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.brightnessComponent > 0.65 {
                            left = min(left, x)
                            top = min(top, y)
                            break
                        }
                    }
                }
                XCTAssertLessThan(left, frame.pixelsWide, "Missing \(page) heading")
                return CGPoint(x: CGFloat(left) / CGFloat(scale), y: CGFloat(top) / CGFloat(scale))
            }
            let title = try ink(in: 12..<58)
            if checkRail { XCTAssertEqual(title.x, try ink(in: 70..<98).x, accuracy: 2) }
            return title
        }
        try queueClick(window, at: music)
        let album = try await rendered("Western Coast", in: host)
        let origin = try titleOrigin("Music", checkRail: true)
        try click(window, at: album)
        try await rendered("Driftwood", in: host)
        try queueClick(window, at: home)
        try await rendered("No videos to show", in: host)
        try queueClick(window, at: music)
        try await rendered("Driftwood", in: host)
        try queueClick(window, at: watchlist)
        try await rendered("No saved titles", in: host)
        let saved = try titleOrigin("Watchlist")
        try queueClick(window, at: downloads)
        try await rendered("No Downloads", in: host)
        let offline = try titleOrigin("Downloads")
        try queueClick(window, at: search)
        let searchMessage = try await rendered("Results come from", in: host)
        let searchPrompt = try await rendered("Search titles", in: host)
        XCTAssertEqual(searchPrompt.x, searchMessage.x, accuracy: 3)
        XCTAssertGreaterThan(searchPrompt.y, searchMessage.y)
        for point in [saved, offline] {
            XCTAssertEqual(point.x, origin.x, accuracy: 3)
            XCTAssertEqual(point.y, origin.y, accuracy: 2)
        }
        XCTAssertNil(session.player)
    }

    private func exerciseMusicBrowser(search: Bool) async throws {
        func cover(_ color: Color, _ symbol: String) throws -> Data {
            let artwork = Rectangle().fill(color.gradient)
                .overlay { Image(systemName: symbol).font(.largeTitle).foregroundStyle(.white) }
                .frame(width: 240, height: 240)
            return try XCTUnwrap(ImageRenderer(content: artwork).nsImage?.tiffRepresentation)
        }
        let covers = [
            "coast": try cover(.orange, "sun.max.fill"),
            "echo": try cover(.green, "wind"),
            "road": try cover(.blue, "mountain.2.fill"),
            "song": try cover(.red, "water.waves")
        ]
        let song = #"{"Id":"song","Type":"Audio","Name":"Driftwood","Artists":["Echo Grove"],"Album":"Western Coast","RunTimeTicks":1840000000}"#
        let playlist = #"{"Id":"road","Type":"Playlist","Name":"Echoes on the road","ChildCount":2,"RunTimeTicks":3680000000}"#
        let album = #"{"Id":"coast","Type":"MusicAlbum","Name":"Western Coast","AlbumArtist":"Echo Grove","ProductionYear":2025}"#
        let refresh = AsyncStream.makeStream(of: Void.self)
        refresh.continuation.yield(())
        defer { refresh.continuation.finish() }
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if request.target.contains("DatePlayed") {
                if request.target.contains("IncludeItemTypes=Audio") {
                    if !search {
                        var pass = refresh.stream.makeAsyncIterator()
                        _ = await pass.next()
                    }
                    return .json(#"{"Items":[{"Id":"song","Type":"Audio","Name":"Driftwood","Artists":["Echo Grove"],"UserData":{"LastPlayedDate":"2026-06-03T00:00:00Z"}}]}"#)
                }
                if request.target.contains("MusicAlbum") {
                    return .json(#"{"Items":[{"Id":"coast","Type":"MusicAlbum","Name":"Western Coast","AlbumArtist":"Echo Grove","UserData":{"LastPlayedDate":"2026-06-02T00:00:00Z"}}]}"#)
                }
                return .json(#"{"Items":[{"Id":"road","Type":"Playlist","Name":"Echoes on the road","UserData":{"LastPlayedDate":"2026-06-01T00:00:00Z"}}]}"#)
            }
            if path.hasPrefix("/Audio/") { return .init(status: 404) }
            if path.contains("/Images/") {
                for (id, data) in covers where path.contains("/\(id)/") {
                    return .init(headers: ["Content-Type": "image/tiff"], body: data)
                }
            }
            if path.hasSuffix("/Items/road") { return .json(playlist) }
            if path.hasSuffix("/Items/coast") { return .json(album) }
            if path.hasSuffix("/Items/song") { return .json(song) }
            if path.contains("/Playlists/road/Items") {
                return .json(#"{"Items":[\#(song),\#(song)],"TotalRecordCount":2}"#)
            }
            if path.hasSuffix("/Artists") {
                return .json(#"{"Items":[{"Id":"echo","Type":"MusicArtist","Name":"Echo Grove","ChildCount":1}]}"#)
            }
            if request.target.contains("MusicAlbum") {
                return .json(#"{"Items":[\#(album)]}"#)
            }
            if request.target.contains("Playlist") { return .json(#"{"Items":[\#(playlist)]}"#) }
            if search, request.target.contains("IncludeItemTypes=Audio"), request.target.contains("ParentId=shelf") {
                if request.target.contains("StartIndex=0") {
                    return .json(#"{"Items":[{"Id":"other","Type":"Audio","Name":"Unrelated"}],"TotalRecordCount":3}"#)
                }
                return .json(#"{"Items":[\#(song),{"Id":"second","Type":"Audio","Name":"After the Echo"}],"TotalRecordCount":3}"#)
            }
            if request.target.contains("Audio") { return .json(#"{"Items":[\#(song)]}"#) }
            return .init(status: 404)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let source = MediaServer(id: "records", name: "Records", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: source, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); session.closePlayer(); library.deactivate() }
        let provider = try XCTUnwrap(library.provider as? any MusicProvider)
        let section = MediaLibrary(id: "shelf", title: "Music", kind: .folder, isMusic: true)
        library.libraries = [section]
        let size = CGSize(width: 540, height: search ? 650 : 520)
        let palette = ThemePalette.palette(for: .system, systemColorScheme: .dark)
        let host = NSHostingView(rootView: NavigationStack {
            MacMusic(provider: provider, accountID: library.account.id, section: section)
                .navigationDestination(for: MacMusicRoute.self) { MacLinkedMusicPage(route: $0) }
        }
        .environment(session)
        .background { MacPageBackground() }
        .environment(\.themePalette, palette).environment(\.colorScheme, .dark).tint(palette.accent)
        .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = backgroundFixturePanel(size: size)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        func picker(in view: NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl, !control.isHiddenOrHasHiddenAncestor { return control }
            for child in view.subviews {
                if let control = picker(in: child) { return control }
            }
            return nil
        }

        func waitFor(_ message: String, until ready: () async -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !(await ready()) {
                guard ContinuousClock.now < deadline else {
                    XCTFail(message)
                    throw AppError.invalidResponse
                }
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        // Gate each capture on the visible cover, not the provider completing a request.
        func rendered(_ name: String, x: Int = 84, rows: Range<Int>, count: Int = 1, capture: Bool = true,
                      matches: (NSColor) -> Bool) async throws -> CGPoint {
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let scale = bitmap.pixelsWide / Int(host.bounds.width)
                var starts: [Int] = []
                var previous = -100
                for y in rows where y * scale < bitmap.pixelsHigh {
                    let pixel = try XCTUnwrap(bitmap.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB))
                    guard matches(pixel) else { continue }
                    if y - previous > 10 { starts.append(y) }
                    previous = y
                }
                if starts.count == count, let y = starts.last {
                    if capture {
                        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                        attachment.name = "\(name)-dark-540"
                        attachment.lifetime = .keepAlways
                        add(attachment)
                    }
                    let top = CGFloat(y + 12)
                    return host.convert(CGPoint(x: CGFloat(x), y: host.isFlipped ? top : host.bounds.height - top), to: nil)
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTFail("Missing \(name) cover artwork")
            throw AppError.invalidResponse
        }

        let red: (NSColor) -> Bool = { $0.redComponent > $0.greenComponent + 0.42 && $0.redComponent > $0.blueComponent + 0.42 }
        _ = try await rendered("Recent song", rows: 100..<270, capture: false, matches: red)
        _ = try await rendered("Recent album", x: 248, rows: 100..<270, capture: false) {
            $0.redComponent > $0.blueComponent + 0.45 && $0.greenComponent > 0.3
        }
        _ = try await rendered("Recently Played", x: 404, rows: 100..<270) {
            $0.blueComponent > $0.redComponent + 0.45
        }
        let recents = await server.requests.filter { $0.target.contains("DatePlayed") }
        XCTAssertEqual(recents.count, 3)
        XCTAssertTrue(recents.allSatisfy { $0.target.contains("IsPlayed") })
        XCTAssertTrue(recents.filter { !$0.target.contains("Playlist") }.allSatisfy { $0.target.contains("ParentId=shelf") })
        let homePicker = try XCTUnwrap(picker(in: host))
        XCTAssertEqual(homePicker.segmentCount, 5)
        if !search {
            window.setContentSize(.init(width: 1220, height: 780))
            _ = try await renderedPoint("Recently Played", in: host)
            try captureControl(renderedShelf(host), name: "Music-Wide")
            window.setContentSize(size)
            _ = try await renderedPoint("Recently Played", in: host)
        }
        let browse = try XCTUnwrap(picker(in: host))
        browse.selectedSegment = 1
        XCTAssertTrue(browse.sendAction(browse.action, to: browse.target))
        _ = try await rendered("Albums", rows: 95..<210) { $0.redComponent > $0.blueComponent + 0.45 }
        if search {
            func field(in view: NSView) -> NSSearchField? {
                if let field = view as? NSSearchField, !field.isHiddenOrHasHiddenAncestor { return field }
                for child in view.subviews {
                    if let field = field(in: child) { return field }
                }
                return nil
            }
            func back() throws {
                let event = try XCTUnwrap(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "[", charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33))
                if window.performKeyEquivalent(with: event) { return }
                let button = try XCTUnwrap(window.toolbar?.visibleItems?.first {
                    $0.label.contains("Back") || $0.toolTip?.contains("Back") == true
                })
                if let action = button.action {
                    XCTAssertTrue(NSApp.sendAction(action, to: button.target, from: button))
                } else {
                    let view = try XCTUnwrap(button.view)
                    let bounds = view.convert(view.bounds, to: nil)
                    try click(window, at: .init(x: bounds.midX, y: bounds.midY))
                }
            }
            let frame = try XCTUnwrap(host.superview)
            try await waitFor("Music search is missing from the toolbar") { field(in: frame) != nil }
            let input = try XCTUnwrap(field(in: frame))
            XCTAssertTrue(window.makeFirstResponder(input))
            let editor = try XCTUnwrap(input.currentEditor() as? NSTextView)
            editor.insertText("echo", replacementRange: editor.selectedRange())
            let orange: (NSColor) -> Bool = { $0.redComponent > $0.blueComponent + 0.45 && $0.greenComponent > 0.3 }
            let green: (NSColor) -> Bool = { $0.greenComponent > $0.redComponent + 0.25 }
            let coverX = Int(MacPageLayout.inset) + 8
            _ = try await rendered("Search album", x: coverX, rows: 165..<315, capture: false, matches: orange)
            _ = try await rendered("Search playlist", x: coverX, rows: 245..<410, capture: false) {
                $0.blueComponent > $0.redComponent + 0.45
            }
            let trackX = Int(MacPageLayout.inset) + 64
            _ = try await rendered("Search song", x: trackX, rows: 320..<580, capture: false, matches: red)
            editor.insertText("driftwood", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            _ = try await rendered("Song title match", x: trackX, rows: 90..<220, capture: false, matches: red)
            editor.insertText("echo", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            let artist = try await rendered("Music search", x: coverX, rows: 75..<180, matches: green)
            try click(window, at: artist)
            let record = try await rendered("Artist albums", rows: 215..<345, matches: orange)
            try click(window, at: record)
            _ = try await rendered("Album detail", rows: 65..<145, matches: orange)
            try await waitFor("Album songs did not load") {
                await server.requests.contains { $0.target.contains("ParentId=coast") }
            }
            try back()
            _ = try await rendered("Artist after Back", rows: 215..<345, capture: false, matches: orange)
            try back()
            let match = try await rendered("Music search after Back", x: trackX, rows: 320..<580, matches: red)
            try await waitFor("Back did not restore the music query") { field(in: frame)?.stringValue == "echo" }
            XCTAssertNil(session.player)
            XCTAssertTrue(session.queue.isEmpty)
            let requests = await server.requests
            let songPages = requests.filter {
                $0.target.contains("IncludeItemTypes=Audio") && $0.target.contains("ParentId=shelf") && !$0.target.contains("DatePlayed")
            }
            XCTAssertEqual(songPages.count, 2)
            XCTAssertTrue(songPages.last?.target.contains("StartIndex=1") == true)
            XCTAssertTrue(requests.contains { $0.target.hasPrefix("/Artists?") && $0.target.contains("ParentId=shelf") })
            XCTAssertTrue(requests.contains { $0.target.contains("ArtistIds=echo") })
            try click(window, at: match)
            try await waitFor("Song did not queue the matching tracks") { !session.queue.isEmpty }
            XCTAssertEqual(session.queue.map(\.id), ["song", "second"])
            XCTAssertEqual(session.queue.compactMap(\.sourceAccountID), [library.account.id, library.account.id])
            return
        }
        let albumsPicker = try XCTUnwrap(picker(in: host))
        albumsPicker.selectedSegment = 0
        XCTAssertTrue(albumsPicker.sendAction(albumsPicker.action, to: albumsPicker.target))
        try await waitFor("Returning to Music did not refresh listening history") {
            await server.requests.filter { $0.target.contains("DatePlayed") && $0.target.contains("IncludeItemTypes=Audio") }.count == 2
        }
        // The second history response is still suspended. Only the retained song can be red.
        _ = try await rendered("Reopened Music", rows: 100..<270, matches: red)
        refresh.continuation.finish()
        for index in 1...3 {
            let control = try XCTUnwrap(picker(in: host))
            control.selectedSegment = index + 1
            XCTAssertTrue(control.sendAction(control.action, to: control.target))
            switch index {
            case 1:
                _ = try await rendered("Artists", rows: 95..<210) { $0.greenComponent > $0.redComponent + 0.25 }
            case 2:
                _ = try await rendered("Songs", x: Int(MacPageLayout.inset) + 64, rows: 80..<190, matches: red)
            default:
                let point = try await rendered("Playlists", rows: 95..<210) { $0.blueComponent > $0.redComponent + 0.45 }
                try click(window, at: point)
            }
        }
        let repeated = try await rendered("Playlist", x: Int(MacPageLayout.inset) + 64, rows: 195..<480, count: 2, matches: red)
        XCTAssertNil(session.player)
        XCTAssertTrue(session.queue.isEmpty)
        try click(window, at: repeated)
        try await waitFor("Song did not queue the playlist") { !session.queue.isEmpty }
        XCTAssertEqual(session.queueIndex, 1)
        XCTAssertEqual(session.queue.map(\.id), ["song", "song"])
        XCTAssertEqual(session.queue.compactMap(\.sourceAccountID), [library.account.id, library.account.id])
        XCTAssertEqual(Set(session.queue.compactMap(\.playlistEntryID)).count, 2)
    }
}

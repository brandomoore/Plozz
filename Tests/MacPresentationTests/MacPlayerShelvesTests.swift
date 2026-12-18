import AppKit
import CoreModels
@testable import EnginePlozzigenMac
import FeatureAuthCore
import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacPlayerShelvesTests: XCTestCase {
    private let playing = MediaItem(id: "two", title: "Night", kind: .episode, seasonNumber: 1, episodeNumber: 2,
                                    seriesID: "show", seasonID: "first", sourceAccountID: "home")

    func testResumeCardsFitTheDrawerAndKeepAQuarterCardVisibleWithAndWithoutCaptions() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let viewer = try XCTUnwrap(session.viewer)
        var episode = playing
        episode.parentTitle = "A long series title that needs to truncate in the drawer"
        episode.runtime = 3600
        episode.resumePosition = 1200
        let movie = MediaItem(id: "film", title: "Coast", kind: .movie)
        func measure(_ item: MediaItem, viewport: CGFloat) throws -> CGSize {
            let card = MacPlayerResumeCard(item: item, viewer: viewer, viewport: viewport) {}.environment(session)
            var size: CGSize?
            ImageRenderer(content: card).render(rasterizationScale: 4) { rendered, _ in size = rendered }
            return try XCTUnwrap(size)
        }
        for style in ContinueWatchingArtworkStyle.allCases {
            viewer.home.continueWatchingArtworkStyle = style
            for captions in [false, true] {
                viewer.cards.captions.setOverride(captions ? .show : .hide, for: .continueWatching)
                for viewport in [CGFloat(258), 427, 674] {
                    let size = try measure(episode, viewport: viewport)
                    XCTAssertEqual(try measure(movie, viewport: viewport), size)
                    XCTAssertLessThanOrEqual(size.height, 155)
                    let captionHeight = size.height - size.width / style.macCardAspect
                    if captions { XCTAssertGreaterThan(captionHeight, 30) }
                    else { XCTAssertEqual(captionHeight, 0, accuracy: 1) }
                    let whole = ((viewport - size.width / 4) / (size.width + 10)).rounded()
                    XCTAssertGreaterThanOrEqual(whole, 1)
                    XCTAssertEqual(size.width, (viewport - whole * 10) / (whole + 0.25), accuracy: 0.5)
                }
            }
        }
    }

    func testMountedResumeCardUpdatesPlaybackDetailsButAlwaysPlaysInTheDrawer() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let viewer = try XCTUnwrap(session.viewer)
        viewer.home.continueWatchingArtworkStyle = .thumbnail
        viewer.home.setContinueWatchingAction(.openDetails)
        viewer.home.setContinueWatchingPlaybackDetails(.detailed)
        viewer.cards.captions.setOverride(.hide, for: .continueWatching)
        var item = playing
        item.runtime = 3600
        item.resumePosition = 1200
        var plays = 0
        let card = MacPlayerResumeCard(item: item, viewer: viewer, viewport: 674) { plays += 1 }
        let host = NSHostingView(rootView: card.environment(session).environment(\.colorScheme, .dark))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 220, height: 155))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func snapshot() async throws -> Data {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        }
        let detailed = try await snapshot()
        viewer.home.setContinueWatchingPlaybackDetails(.progressOnly)
        let progress = try await snapshot()
        XCTAssertNotEqual(progress, detailed)
        try click(window, at: CGPoint(x: 110, y: 78))
        XCTAssertEqual(plays, 1)
    }

    func testMountedCastOpensInlineRestoresKeyboardFocusAndOnlySwitchesOnCreditPress() async throws {
        func art(_ color: Color) throws -> Data {
            let image = try XCTUnwrap(ImageRenderer(content: color.frame(width: 240, height: 144)).cgImage)
            return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        }
        let people = [("June Vale", "Pilot"), ("Eleanor Montgomery", "Captain"), ("Maya Liu", "Engineer"),
                      ("Avery Torres", "Doctor"), ("Lauren Callahan", "Navigator"), ("Leo Finch", "Guide"),
                      ("Robin Blake", "Director")]
        let colors: [Color] = [.blue, .purple, .orange, .teal, .pink, .indigo, .green]
        let portraits = try colors.map { color in
            try XCTUnwrap(ImageRenderer(content: Rectangle().fill(color.gradient)
                .frame(width: 160, height: 160)
                .overlay(alignment: .bottom) {
                    Image(systemName: "person.fill").font(.system(size: 118)).foregroundStyle(.white.opacity(0.8))
                }).nsImage?.tiffRepresentation)
        }
        let still = try art(.orange)
        let cast = people.enumerated().map { index, person in
            let id = index == 0 ? "actor" : "actor\(index)"
            return #"{"Id":"\#(id)","Type":"Actor","Name":"\#(person.0)","Role":"\#(person.1)","PrimaryImageTag":"art"}"#
        }
        let title = #"{"Id":"orbit","Name":"Orbit","Type":"Movie","BackdropImageTags":["missing"],"ImageTags":{"Primary":"fallback"},"People":[\#(cast.joined(separator: ","))]}"#
        let credit = #"{"Id":"coast","Name":"The Coast","Type":"Movie","BackdropImageTags":["orange"]}"#
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.contains("/orbit/Images/Backdrop") { return .init(status: 404) }
            if path.contains("/Images/") {
                if let id = path.split(separator: "/").first(where: { $0.hasPrefix("actor") }) {
                    let index = Int(id.dropFirst(5)) ?? 0
                    return .init(headers: ["Content-Type": "image/tiff"], body: portraits[index])
                }
                return .init(headers: ["Content-Type": "image/png"], body: still)
            }
            if request.target.contains("PersonIds=actor") {
                return .json(#"{"Items":[\#(title),{"Id":"series","Name":"Series","Type":"Series"},\#(credit)]}"#)
            }
            if request.target.contains("Ids=actor") {
                return .json(#"{"Items":[{"Id":"actor","Name":"June Vale","Type":"Person","Overview":"A stage and screen actor."}]}"#)
            }
            if request.target.contains("Ids=orbit") { return .json(#"{"Items":[\#(title)]}"#) }
            if request.target.contains("Ids=coast") { return .json(#"{"Items":[\#(credit)]}"#) }
            if path == "/Users/u/Items/coast" { return .json(credit) }
            if path == "/Items/coast/PlaybackInfo" {
                return .json(#"{"MediaSources":[{"Id":"hd","Container":"mp4","SupportsDirectPlay":true,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1280,"Height":720}]}]}"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let media = MediaServer(id: "cinema", name: "Cinema", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: media, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.choosingServer = false
        let library = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); session.closePlayer(); library.deactivate() }
        let viewer = try XCTUnwrap(session.viewer)
        viewer.playback.settings.versionSelectionMode = .serverOrder
        viewer.spoilers.settings.isEnabled = false
        let item = try await library.provider.item(id: "orbit").taggingSource(library.account.id)
        // Mount the drawer alone: the player owns the paused session, but no decoder is started.
        session.open(URL(fileURLWithPath: "/fixture"), title: item.title)
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)
        let panel = MacPlaybackPanel(item: item, owner: library, session: session, player: player, spoilers: viewer.spoilers)
        player.panelContent = panel
        player.panel = .title
        player.update(.paused)
        let host = NSHostingView(rootView: MacTitleDrawer(player: player, info: panel.info)
            .frame(width: 706, height: 255, alignment: .top).background(.black)
            .environment(session)
            .environment(\._accessibilityReduceTransparency, true)
            .environment(\.colorScheme, .dark).transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 706, height: 255), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func waitFor(_ message: String, _ ready: () async -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !(await ready()) {
                guard ContinuousClock.now < deadline else { XCTFail(message); throw AppError.invalidResponse }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        func pixel(_ point: CGPoint) -> NSColor? {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let sample = CGRect(x: point.x, y: host.isFlipped ? host.bounds.height - point.y : point.y, width: 4, height: 4)
            guard let image = host.bitmapImageRepForCachingDisplay(in: sample) else { return nil }
            host.cacheDisplay(in: sample, to: image)
            return image.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB)
        }
        let face = CGPoint(x: 46, y: 163)
        let work = CGPoint(x: 425, y: 145)
        func showsFace() -> Bool {
            guard let color = pixel(face) else { return false }
            return color.blueComponent - color.redComponent > 0.5
        }
        func showsCredit() -> Bool {
            guard let color = pixel(work) else { return false }
            return color.redComponent - color.blueComponent > 0.5
        }
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        try await waitFor("Title drawer did not fall back from the missing backdrop to the movie poster") {
            guard let color = pixel(.init(x: 100, y: 119)) else { return false }
            return color.redComponent - color.blueComponent > 0.5
        }
        let artRequests = await server.requests
        XCTAssertTrue(artRequests.contains { $0.target.contains("/orbit/Images/Backdrop") })
        XCTAssertTrue(artRequests.contains { $0.target.contains("/orbit/Images/Primary") })
        try await selectPlayerTab("cast", in: host)
        try await waitFor("Cast did not render the portrait", showsFace)
        XCTAssertFalse(player.drawerTabsFocused, "A pointer click must not leave keyboard focus on the tab")
        try await waitFor("The visible cast did not finish loading") {
            guard let frame = try? renderedShelf(host) else { return false }
            let scale = frame.pixelsWide / 706
            return (0..<5).allSatisfy { index in
                let color = frame.colorAt(x: (46 + index * 129) * scale, y: 90 * scale)?.usingColorSpace(.sRGB)
                return (color?.saturationComponent ?? 0) > 0.45
            }
        }
        let castFrame = try renderedShelf(host)
        let castShot = XCTAttachment(data: try XCTUnwrap(castFrame.representation(using: .png, properties: [:])),
                                     uniformTypeIdentifier: "public.png")
        castShot.name = "Player-Cast-Spacing"
        castShot.lifetime = .keepAlways
        add(castShot)
        try click(window, at: face)
        try await waitFor("The owning provider didn't receive the person lookup") {
            await server.requests.contains { $0.target.contains("?Ids=actor") || $0.target.contains("&Ids=actor") }
        }
        try await waitFor("The playable credit was not first", showsCredit)
        XCTAssertTrue(player.controls && player.panel == .title && player.state == .paused)
        XCTAssertTrue(session.player === player && !session.busy)
        let requests = await server.requests
        XCTAssertFalse(requests.contains { $0.target.contains("PlaybackInfo") })
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let shot = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                 uniformTypeIdentifier: "public.png")
        shot.name = "Player-Cast-Inline"
        shot.lifetime = .keepAlways
        add(shot)
        let back = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "[", charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33))
        XCTAssertTrue(window.performKeyEquivalent(with: back))
        try await waitFor("Back didn't restore Cast") {
            showsFace() && !showsCredit() && window.firstResponder != nil && window.firstResponder !== window
        }
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        window.sendEvent(enter)
        try await waitFor("Return did not reopen the selected person", showsCredit)
        XCTAssertTrue(session.player === player && player.state == .paused)
        try click(window, at: work)
        try await waitFor("The credit did not switch videos") {
            session.player !== player && session.player?.title == "The Coast"
        }
        XCTAssertEqual(session.player?.engine.volume, 0)
    }

    func testDrawerJoinsPendingHomeHistoryButFetchesOnceWhenHomeDoesNotUseIt() async throws {
        let held = AsyncStream.makeStream(of: Void.self)
        defer { held.continuation.finish() }
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("/Items/Resume") {
                for await _ in held.stream { break }
                return .json(#"{"Items":[{"Id":"other","Name":"Other","Type":"Movie","RunTimeTicks":36000000000,"UserData":{"PlaybackPositionTicks":12000000000}}],"TotalRecordCount":1}"#)
            }
            if request.target.contains("Ids=start") {
                return .json(#"{"Items":[{"Id":"start","Name":"Opening","Type":"Movie"}]}"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await server.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let media = MediaServer(id: "library", name: "Local", baseURL: try await server.start(), provider: .jellyfin)
        session.choosingServer = true
        try session.connect(UserSession(server: media, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let root = try XCTUnwrap(session.library)
        defer { session.closePlayer(); root.deactivate() }
        root.hero.settings.isEnabled = false
        root.home.setGlobalRowEnabled(false, for: .recentlyAdded)
        root.home.setGlobalRowEnabled(true, for: .continueWatching)
        root.playback.settings.continueWatchingInPlayer = true
        let item = MediaItem(id: "start", title: "Opening", kind: .movie, sourceAccountID: root.account.id)
        session.open(URL(fileURLWithPath: "/fixture"), title: item.title)
        let player = try XCTUnwrap(session.player)
        let shelves = MacPlayerShelves(item: item, library: root, session: session, player: player)
        let refresh = Task { await root.refresh() }
        defer { refresh.cancel() }
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await server.requests.contains { $0.target.contains("/Items/Resume") }) {
            guard ContinuousClock.now < deadline else { return XCTFail("Home did not request history") }
            try await Task.sleep(for: .milliseconds(15))
        }
        var loaded = false
        let load = Task { await shelves.load(); loaded = true }
        defer { load.cancel() }
        while !loaded {
            guard ContinuousClock.now < deadline else { return XCTFail("Player repeated the pending history request") }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertFalse(shelves.hasContent(.continueWatching))
        held.continuation.finish()
        await refresh.value
        XCTAssertTrue(shelves.hasContent(.continueWatching))
        root.home.setGlobalRowEnabled(false, for: .continueWatching)
        await root.refresh()
        XCTAssertFalse(shelves.hasContent(.continueWatching))
        await shelves.load()
        XCTAssertTrue(shelves.hasContent(.continueWatching))
        await shelves.load()
        let requests = await server.requests
        XCTAssertEqual(requests.filter { $0.target.contains("/Items/Resume") }.count, 2)
    }

    func testOpenHistoryTracksProgressiveHomeResultsAndRetiresRevokedCopies() async throws {
        let held = AsyncStream.makeStream(of: Void.self)
        defer { held.continuation.finish() }
        let movie = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let opening = #"{"Id":"start","Name":"Opening","Type":"Movie"}"#
        var servers: [LoopbackHTTPServer] = []
        for slow in [false, true] {
            let name = slow ? "Sunrise" : "Deep Blue"
            let poster = LinearGradient(colors: slow ? [.orange, .red] : [.blue, .indigo],
                                        startPoint: .leading, endPoint: .trailing)
                .frame(width: 400, height: 225)
                .overlay { Image(systemName: slow ? "sunrise.fill" : "water.waves").font(.system(size: 66)).foregroundStyle(.white) }
            let art = try XCTUnwrap(ImageRenderer(content: poster).nsImage?.tiffRepresentation)
            let row = """
            {"Id":"same","Name":"\(name)","Type":"Movie","ProviderIds":{"Tmdb":"\(slow ? 102 : 101)"},
             "RunTimeTicks":350000000,"BackdropImageTags":["landscape"],"UserData":{"PlaybackPositionTicks":120000000,
             "LastPlayedDate":"2026-04-0\(slow ? 1 : 2)T00:00:00Z","PlayedPercentage":34,"Played":false}}
            """
            let server = try LoopbackHTTPServer { request in
                let path = request.target.prefix { $0 != "?" }
                if path.contains("/Images/") { return .init(headers: ["Content-Type": "image/tiff"], body: art) }
                if path.hasSuffix("/Items/Resume") {
                    if slow { for await _ in held.stream { break } }
                    return .json(#"{"Items":[\#(row)],"TotalRecordCount":1}"#)
                }
                if path.hasSuffix("/Items/Latest") { return .json("[]") }
                if path.hasSuffix("/Views") {
                    return .json(#"{"Items":[{"Id":"films","Name":"Films","CollectionType":"movies"}]}"#)
                }
                if request.target.contains("Ids=start") { return .json(#"{"Items":[\#(opening)]}"#) }
                if request.target.contains("Ids=same") { return .json(#"{"Items":[\#(row)]}"#) }
                if path.hasSuffix("/Items/same") { return .json(row) }
                if path == "/Items/same/PlaybackInfo" {
                    return .json(#"{"MediaSources":[{"Id":"hd","Container":"mp4","SupportsDirectPlay":true,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1280,"Height":720}]}]}"#)
                }
                if path == "/Videos/same/stream.mp4" {
                    return MacPlaybackTests.mediaResponse(request, media: movie, type: "video/mp4", etag: "history")
                }
                if path.hasPrefix("/Sessions/") { return .init(status: 204) }
                return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
            servers.append(server)
            addTeardownBlock { await server.stop() }
            let media = MediaServer(id: name, name: name, baseURL: try await server.start(), provider: .jellyfin)
            session.choosingServer = true
            try session.connect(UserSession(server: media, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        }
        let root = try XCTUnwrap(session.library)
        let secondary = try XCTUnwrap(root.additional.first)
        defer { session.cancelPreparation(); session.closePlayer(); root.deactivate() }
        let viewer = try XCTUnwrap(session.viewer)
        viewer.home.continueWatchingArtworkStyle = .thumbnail
        viewer.cards.captions.setOverride(.show, for: .continueWatching)
        viewer.playback.settings.versionSelectionMode = .serverOrder
        viewer.playback.settings.continueWatchingInPlayer = true
        let item = MediaItem(id: "start", title: "Opening", kind: .movie, sourceAccountID: root.account.id)
        session.open(URL(fileURLWithPath: "/fixture"), title: item.title)
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)
        let panel = MacPlaybackPanel(item: item, owner: root, session: session, player: player, spoilers: viewer.spoilers)
        player.panelContent = panel
        player.panel = .title
        player.update(.paused)
        let revision = root.revision
        let start = ContinuousClock.now
        let refresh = Task { await root.refresh() }
        defer { refresh.cancel() }
        func wait(_ message: String, until ready: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !ready() {
                guard ContinuousClock.now < deadline else { XCTFail(message); throw AppError.invalidResponse }
                try await Task.sleep(for: .milliseconds(15))
            }
        }
        try await wait("Missing progressive Home history") { root.continuing.count == 1 }
        XCTAssertEqual(root.continuing.first?.sourceAccountID, secondary.account.id)
        let host = NSHostingView(rootView: MacTitleDrawer(player: player, info: panel.info)
            .frame(width: 706, height: 255, alignment: .top).background(.black)
            .environment(\._accessibilityReduceTransparency, true).environment(\._accessibilityReduceMotion, true)
            .environment(\.colorScheme, .dark).transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 706, height: 255))
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func capture(_ name: String) throws {
            let image = try renderedShelf(host)
            let shot = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                     uniformTypeIdentifier: "public.png")
            shot.name = "History-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
        }
        func tone(_ x: CGFloat) -> CGFloat {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let rect = CGRect(x: x, y: host.isFlipped ? 83 : 168, width: 4, height: 4)
            guard let image = host.bitmapImageRepForCachingDisplay(in: rect) else { return 0 }
            host.cacheDisplay(in: rect, to: image)
            guard let color = image.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB) else { return 0 }
            return color.redComponent - color.blueComponent
        }
        try await wait("No first history tab") { panel.shelf(.continueWatching) != nil }
        host.layoutSubtreeIfNeeded()
        try await selectPlayerTab("continueWatching", in: host)
        try await wait("Early history was not visible") { tone(44) < -0.5 }
        let first = start.duration(to: .now)
        try capture("Early")
        held.continuation.finish()
        await refresh.value
        XCTAssertEqual(root.revision, revision)
        XCTAssertEqual(root.continuing.map(\.title), ["Deep Blue", "Sunrise"])
        try await wait("The open drawer missed the late server") { tone(44) < -0.5 && tone(231) > 0.5 }
        print("MAC_DRAWER_HISTORY first=\(first) complete=\(start.duration(to: .now))")
        try capture("Complete")
        XCTAssertTrue(session.player === player && player.panel == .title && player.state == .paused)
        secondary.deactivate()
        try await wait("Revoked source did not leave the open drawer") { tone(44) > 0.5 && abs(tone(231)) < 0.1 }
        try capture("Revoked")
        try click(window, at: .init(x: 90, y: 159))
        try await wait("The recovered title did not open") { session.player !== player && session.player != nil }
        let replacement = try XCTUnwrap(session.player)
        XCTAssertEqual(replacement.title, "Sunrise")
        XCTAssertEqual(replacement.engine.volume, 0)
        guard case .authenticatedHTTP(let locator) = replacement.request?.playbackSource else {
            return XCTFail("Missing server-specific playback request")
        }
        XCTAssertEqual(locator.accountID, root.account.id)
        replacement.startPlayback()
        try await wait("The late owner's video did not render and advance") {
            replacement.engine.hasFirstFrameReadyForDisplay && replacement.engine.currentTime > 0.1
        }
        replacement.update(replacement.engine.state)
        let origin = ContinueWatchingOrigin(namespace: viewer.namespace, accounts: root.customRowAccounts, defaults: defaults)
        let selected = try XCTUnwrap(root.continuing.first { $0.sourceAccountID == root.account.id })
        XCTAssertEqual(origin.account(for: selected, identitySources: { _ in [] }), root.account.id)
        XCTAssertEqual(replacement.engine.volume, 0)
        for (index, server) in servers.enumerated() {
            let requests = await server.requests
            XCTAssertEqual(requests.filter { $0.target.contains("/Items/Resume") }.count, 1)
            XCTAssertEqual(requests.contains { $0.target.contains("/Items/same/PlaybackInfo") }, index == 1)
            XCTAssertEqual(requests.contains { $0.target.contains("/Videos/same/stream.mp4") }, index == 1)
        }
    }

    func testCastOmitsCurrentAliasesForeignSourcesAndNonPlayableCredits() {
        let movie = MediaItem(id: "coast", title: "The Coast", kind: .movie, sourceAccountID: "home")
        let alias = MediaItem(id: "copy", title: "Night", kind: .episode, sourceAccountID: "home",
                              sources: [.init(accountID: "home", itemID: playing.id)])
        let episode = MediaItem(id: "three", title: "Day", kind: .episode, seriesID: "show", sourceAccountID: "home")
        let result = MacPlayerShelves.playableCredits([
            playing, alias, movie.taggingSource("away"), movie, movie, episode,
            MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: "home"),
            MediaItem(id: "show", title: "Bad episode", kind: .episode, seriesID: "show", sourceAccountID: "home"),
            MediaItem(id: "extra", title: "Extra", kind: .video, isExtra: true, sourceAccountID: "home"),
            MediaItem(id: "later", title: "Future", kind: .episode, sourceAccountID: "home", scheduledAirDate: .distantFuture),
            MediaItem(id: "virtual", title: "Missing", kind: .movie, locallyValidatedPlayableSource: false, sourceAccountID: "home")
        ], excluding: playing)
        XCTAssertEqual(result.map(\.id), ["coast", "three"])
        XCTAssertEqual(result.compactMap(\.sourceAccountID), ["home", "home"])
    }

    func testContinueWatchingKeepsSameIDsOnOtherAccountsAndRejectsUnscopedOrUnplayableRows() {
        let other = playing.taggingSource("away")
        let movie = MediaItem(id: "movie", title: "Coast", kind: .movie, resumePosition: 480, sourceAccountID: "home")
        let merged = MediaItem(id: "alias", title: "Night", kind: .episode, sourceAccountID: "away",
                               sources: [.init(accountID: "home", itemID: playing.id)])
        let rows = MacPlayerShelves.resumeItems([
            playing, other, other, merged,
            MediaItem(id: "sibling", title: "Dawn", kind: .episode, seriesID: "show", sourceAccountID: "home"),
            MediaItem(id: "unknown", title: "Missing account", kind: .movie),
            MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: "home"),
            MediaItem(id: "virtual", title: "Future", kind: .episode, locallyValidatedPlayableSource: false,
                      sourceAccountID: "home"),
            movie, movie.taggingSource("away")
        ], excluding: playing)
        XCTAssertEqual(rows.map(\.id), ["two", "movie", "movie"])
        XCTAssertEqual(rows.compactMap(\.sourceAccountID), ["away", "home", "away"])
        XCTAssertEqual(rows.last?.resumePosition, 480)
    }

    func testSeasonOrdersPlayableRowsAndNeverRetagsConflictingChildren() {
        let first = MediaItem(id: "one", title: "Morning", kind: .episode, episodeNumber: 1)
        let third = MediaItem(id: "three", title: "Evening", kind: .episode, episodeNumber: 3)
        let episodes = MacPlayerShelves.episodeItems([
            third, playing, first.taggingSource("away"), first, first,
            MediaItem(id: "wrong", title: "Another season", kind: .episode, seasonID: "second"),
            MediaItem(id: "conflict", title: "Another show", kind: .episode, seriesID: "other"),
            MediaItem(id: "bonus", title: "Bonus", kind: .episode, isExtra: true),
            MediaItem(id: "future", title: "Not aired", kind: .episode, scheduledAirDate: .distantFuture)
        ], for: playing, seasonID: playing.seasonID, number: playing.seasonNumber)
        XCTAssertEqual(episodes.map(\.id), ["one", "two", "three"])
        XCTAssertTrue(episodes.allSatisfy { $0.sourceAccountID == "home" && $0.seriesID == "show" && $0.seasonID == "first" })
        XCTAssertEqual(episodes.first?.seasonEpisodeLabel, "S1 E1")
    }
}

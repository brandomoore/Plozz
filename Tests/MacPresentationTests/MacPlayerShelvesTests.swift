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
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 220, height: 155),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.orderFront(nil)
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
        let portrait = try art(.blue)
        let still = try art(.orange)
        let title = #"{"Id":"orbit","Name":"Orbit","Type":"Movie","People":[{"Id":"actor","Type":"Actor","Name":"June Vale","Role":"Pilot","PrimaryImageTag":"blue"}]}"#
        let credit = #"{"Id":"coast","Name":"The Coast","Type":"Movie","BackdropImageTags":["orange"]}"#
        let server = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.contains("/Images/") {
                return .init(headers: ["Content-Type": "image/png"], body: path.contains("/actor/") ? portrait : still)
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
        let face = CGPoint(x: 82, y: 165)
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
        try click(window, at: .init(x: 95, y: 225))
        try await waitFor("Cast did not render the portrait", showsFace)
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

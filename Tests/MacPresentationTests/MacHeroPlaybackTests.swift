import AppKit
import AVFoundation
import CoreModels
import CoreSecureStore
import FeatureAuthCore
import PlaybackSelectionKit
@testable import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac
@testable import EnginePlozzigenMac

@MainActor
final class MacHeroPlaybackTests: XCTestCase {
    func testIncomingLinkWaitsForUnlockAndRejectsReplacedViewerAndWrongOwner() async throws {
        let listener = try LoopbackHTTPServer { request in
            if request.target.contains("/Items/local") || request.target.contains("Ids=local") {
                let movie = #"{"Id":"local","Name":"Daybreak","Type":"Movie"}"#
                return request.target.contains("Ids=local") ? .json(#"{"Items":[\#(movie)]}"#) : .json(movie)
            }
            return .json(#"{"Items":[]}"#)
        }
        let session = try await session(using: listener)
        let viewer = try XCTUnwrap(session.viewer)
        let root = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); session.closePlayer(); session.library?.deactivate() }
        let url = try XCTUnwrap(MediaDeepLink.itemURL(accountID: root.account.mediaLinkSourceID, itemID: "local"))
        let links = session.mediaLinks
        links.receive(url, in: session)
        XCTAssertNil(links.request)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        links.update(in: session)
        var opened: [MediaItem] = []
        await links.resolve(in: session) { opened.append($0) }
        XCTAssertEqual(opened.map(\.id), ["local"])
        XCTAssertEqual(opened.first?.sourceAccountID, root.account.id)
        XCTAssertNil(session.player)
        links.receive(try XCTUnwrap(MediaDeepLink.itemURL(accountID: "wrong", itemID: "local")), in: session)
        await links.resolve(in: session) { _ in XCTFail("A foreign source was selected") }
        XCTAssertNotNil(session.failure)
        session.failure = nil
        links.receive(url, in: session)
        session.select(profile: session.profileID)
        await links.resolve(in: session) { _ in XCTFail("The previous activation delivered a link") }
        XCTAssertFalse(links.active)
        try await session.setProfilePIN("4567")
        session.lockCurrentProfile()
        session.select(profile: session.profileID)
        let request = try XCTUnwrap(session.unlockRequest)
        links.receive(try XCTUnwrap(URL(string: url.absoluteString + "?play")), in: session)
        XCTAssertNil(links.request)
        try await session.unlock(request, pin: "4567")
        links.update(in: session)
        await links.resolve(in: session) { opened.append($0) }
        XCTAssertEqual(opened.map(\.id), ["local", "local"])
        XCTAssertTrue(session.busy)
        links.receive(url, in: session)
        links.cancel()
        XCTAssertFalse(links.active)
    }

    private func session(using listener: LoopbackHTTPServer) async throws -> MacSession {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            await listener.stop()
        }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: suite, name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.viewer?.playback.settings.versionSelectionMode = .serverOrder
        return session
    }

    func testMutedHomeTrailerTransfersToDetailAndReleasesWithoutWatchReports() async throws {
        let movie = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")))
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.hasSuffix("/LocalTrailers") { return .json(#"[{"Id":"clip","Name":"Clip","Type":"Trailer"}]"#) }
            if path.hasSuffix("/PlaybackInfo") {
                return .json(#"{"MediaSources":[{"Id":"cut","Container":"mp4","SupportsDirectPlay":true}]}"#)
            }
            if path.hasSuffix("/stream.mp4") {
                return MacPlaybackTests.mediaResponse(request, media: movie, type: "video/mp4", etag: "trailer")
            }
            if path.hasSuffix("/clip") { return .json(#"{"Id":"clip","Name":"Clip","Type":"Trailer"}"#) }
            return .json(#"{"Items":[{"Id":"film","Name":"Film","Type":"Movie","LocalTrailerCount":1}]}"#)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        let viewer = library.viewer
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        let item = MediaItem(id: "film", title: "Film", kind: .movie, sourceAccountID: library.account.id)
        let ambient = session.ambient
        let detail = UUID()
        defer { ambient.trailer.stop(); library.deactivate() }
        viewer.heroBackground.settings.trailerSources = .off
        await ambient.play(item, role: .home, surface: UUID(), in: session)
        let disabled = await listener.requests
        XCTAssertTrue(disabled.isEmpty)
        viewer.heroBackground.settings.trailerSources = .serverOnly
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        let host = NSHostingView(rootView: ScrollView {
            MacHomeCarousel(titles: [item], settings: .default, obscured: false, reduceMotion: false,
                            selectedID: .constant(item.stablePresentationID))
        }.environment(session).environment(\.appearsActive, true).environment(\._accessibilityReduceMotion, false))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func layer(in view: NSView) -> AVPlayerLayer? {
            if let video = view.layer as? AVPlayerLayer { return video }
            for child in view.subviews {
                if let video = layer(in: child) { return video }
            }
            return nil
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while layer(in: host)?.isReadyForDisplay != true && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(layer(in: host)?.isReadyForDisplay == true)
        let loaded = try XCTUnwrap(ambient.trailer.player.currentItem)
        XCTAssertTrue(ambient.trailer.player.isMuted)
        XCTAssertTrue(ambient.trailer.showsVideo(on: .home, itemID: item.stablePresentationID))
        await ambient.play(item, role: .detail, surface: detail, in: session)
        window.contentView = nil
        await Task.yield()
        XCTAssertTrue(ambient.trailer.player.currentItem === loaded)
        XCTAssertTrue(ambient.trailer.showsVideo(on: .detail, itemID: item.stablePresentationID))
        ambient.release(detail)
        XCTAssertNil(ambient.trailer.player.currentItem)
        let requests = await listener.requests
        XCTAssertEqual(requests.filter { $0.target.contains("/PlaybackInfo") }.count, 1)
        XCTAssertFalse(requests.contains { $0.target.contains("/Sessions/Playing") })
        session.busy = true
        XCTAssertNil(session.ambientSource(for: item))
        session.busy = false
        XCTAssertNil(session.ambientSource(for: item.taggingSource("other")))
        library.deactivate()
        XCTAssertNil(session.ambientSource(for: item))
    }

    func testDetailThemeUsesAuthorizedSourceAndStopsWhenForegroundPlaybackStarts() async throws {
        let media = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")))
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path == "/Items/film/ThemeSongs" {
                return .json(#"{"Items":[{"Id":"song","Name":"Theme","Type":"Audio"}],"TotalRecordCount":1}"#)
            }
            if path.hasPrefix("/Audio/song/") {
                return MacPlaybackTests.mediaResponse(request, media: media, type: "video/mp4", etag: "theme")
            }
            return .init(status: 404)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        let viewer = library.viewer
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        viewer.heroBackground.settings.detailMode = .themeMusic
        viewer.heroBackground.settings.trailerSources = .off
        let theme = session.ambient.theme
        theme.player.isMuted = true
        let item = MediaItem(id: "film", title: "Film", kind: .movie, sourceAccountID: library.account.id)
        let window = keyboardFixtureWindow(size: .init(width: 760, height: 480))
        window.styleMask.insert(.fullSizeContentView)
        window.toolbarStyle = .unified
        window.alphaValue = 1
        let host = NSHostingView(rootView: NavigationSplitView {
            Color.clear.toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(180)
        } detail: {
            NavigationStack(path: .constant([1])) {
                Color.clear.navigationDestination(for: Int.self) { _ in
                    ScrollView { MacHero(item: item, detail: true, ambientEnabled: true) }
                }
            }
        }.modifier(MacAmbientScope(session: session, library: library))
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(session).environment(\.appearsActive, true).environment(\.scenePhase, .active))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        defer { theme.stop(); window.close(); library.deactivate() }
        let deadline = ContinuousClock.now + .seconds(8)
        while !(theme.player.currentTime().seconds > 0) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(theme.currentPlaybackID, item.stablePresentationID)
        XCTAssertGreaterThan(theme.player.currentTime().seconds, 0)
        XCTAssertTrue(theme.player.isMuted)
        XCTAssertNil(session.ambient.trailer.player.currentItem)
        let toolbar = try XCTUnwrap(window.toolbar)
        while toolbar.visibleItems?.contains(where: { $0.label.contains("theme music") }) != true,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let items = try XCTUnwrap(toolbar.visibleItems)
        let back = try XCTUnwrap(items.first { $0.label == "Back" }?.view)
        let mute = try XCTUnwrap(items.first { $0.label.contains("theme music") }?.view, "\(items.map(\.label))")
        let backFrame = back.convert(back.bounds, to: nil)
        let muteFrame = mute.convert(mute.bounds, to: nil)
        XCTAssertEqual(backFrame.midY, muteFrame.midY, accuracy: 1)
        XCTAssertEqual(backFrame.height, muteFrame.height, accuracy: 2)
        XCTAssertGreaterThan(muteFrame.midX, window.frame.width - 44)
        try captureControl(await compositedFixture(window), name: "Detail-Audio-Toolbar")
        session.busy = true
        let teardown = ContinuousClock.now + .seconds(2)
        while theme.player.currentItem != nil && ContinuousClock.now < teardown { await Task.yield() }
        XCTAssertNil(theme.player.currentItem)
        let requests = await listener.requests
        XCTAssertTrue(requests.contains { $0.target.hasPrefix("/Audio/song/") })
        XCTAssertFalse(requests.contains { $0.target.contains("/Sessions/Playing") })
    }

    func testResumeGateCancelsBeforeNegotiationAndAppliesProfileTrackAndQualityRules() async throws {
        let listener = try LoopbackHTTPServer { request in
            if request.target.contains("/PlaybackInfo") {
                return .json("""
                {"MediaSources":[{"Id":"cut","Container":"mp4","Bitrate":500000,"SupportsDirectPlay":true,"MediaStreams":[
                {"Index":0,"Type":"Video","Codec":"h264","Width":640,"Height":360},
                {"Index":1,"Type":"Audio","Codec":"aac","Language":"eng","Channels":2},
                {"Index":2,"Type":"Audio","Codec":"aac","Language":"jpn","Channels":2},
                {"Index":3,"Type":"Subtitle","Codec":"mov_text","Language":"fra","IsForced":true}]}]}
                """)
            }
            return .json(#"{"Id":"film","Name":"Film","Type":"Movie","UserData":{"PlaybackPositionTicks":420000000}}"#)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); session.closePlayer(); library.deactivate() }
        let viewer = library.viewer
        viewer.playback.settings.askBeforeResuming = true
        viewer.playback.settings.streaming.local = .hd1080
        viewer.playback.settings.streaming.remote = .hd720
        viewer.playback.settings.streaming.codec = .preferH264
        viewer.audioPolicy.overrides[.movie] = .language("ja")
        viewer.subtitleBehavior.settings.subtitleMode = .off
        viewer.subtitlePolicy.overrides[.movie] = .init(mode: .forcedOnly, preferredLanguages: ["de"])
        viewer.subtitleBehavior.settings.preferredSubtitleLanguage = "fr"
        viewer.refreshSyncedSettings()
        let item = MediaItem(id: "film", title: "Film", originalLanguage: "en", kind: .movie, resumePosition: 42,
                             sourceAccountID: library.account.id)
        let version = MediaVersion(id: "cut")
        func ask() async throws -> MacResumeChoice.Prompt {
            session.play(item, version: version)
            let deadline = ContinuousClock.now + .seconds(3)
            while session.resumeChoice.prompt == nil && session.busy && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            return try XCTUnwrap(session.resumeChoice.prompt)
        }
        let cancelled = try await ask()
        session.cancelPreparation()
        let second = try await ask()
        session.resumeChoice.choose(false, id: cancelled.id)
        XCTAssertEqual(session.resumeChoice.prompt?.id, second.id)
        let before = await listener.requests
        XCTAssertTrue(before.isEmpty)
        session.resumeChoice.choose(true, id: second.id)
        let deadline = ContinuousClock.now + .seconds(5)
        while session.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        guard case .video(let request) = session.player?.request else { return XCTFail("No video request: \(String(describing: session.failure))") }
        let options = try XCTUnwrap(request.streamingOptions)
        XCTAssertEqual(request.startPosition, 0)
        XCTAssertEqual(options.quality, .hd720)
        XCTAssertEqual(library.streamingOptions(for: item).quality, .hd1080, "After the first response the connection is confirmed local")
        XCTAssertEqual(options.codec, .preferH264)
        XCTAssertEqual(options.subtitleTrack?.id, 3)
        XCTAssertEqual(request.preferredAudioLanguages.first, "ja")
        XCTAssertEqual(library.streamingOptions(for: item, quality: .original).quality, .original)
        viewer.playback.settings.streaming.forceTranscoding = true
        XCTAssertTrue(library.streamingOptions(for: item).forceTranscoding)
        XCTAssertFalse(library.streamingOptions(for: item.markingAsTrailer()).requiresConversionPolicy)
        let other = MacViewer(profileID: "other", defaults: viewer.defaults)
        XCTAssertTrue(other.audioPolicy.overrides.isEmpty)
        XCTAssertTrue(other.subtitlePolicy.overrides.isEmpty)
        XCTAssertEqual(other.playback.settings.streaming, .default)
    }

    private func wait(_ message: String, until ready: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(try await ready()) {
            guard ContinuousClock.now < deadline else {
                XCTFail(message)
                throw AppError.invalidResponse
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testDetailQualityMenuOverridesOnlyTheRequestedPlayback() async throws {
        let media = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")))
        let movie = #"{"Id":"film","Name":"Daybreak","Type":"Movie","RunTimeTicks":350000000}"#
        let listener = try LoopbackHTTPServer { request in
            switch request.target.prefix(while: { $0 != "?" }) {
            case "/Users/viewer/Items/film": return .json(movie)
            case "/Users/viewer/Items/film/SpecialFeatures", "/Users/viewer/Items/film/LocalTrailers": return .json("[]")
            case "/Users/viewer/Items" where request.target.contains("Ids=film"):
                return .json(#"{"Items":[\#(movie)],"TotalRecordCount":1}"#)
            case "/Items/film/PlaybackInfo":
                return .json("""
                {"MediaSources":[{"Id":"cut","Container":"mp4","SupportsDirectPlay":true,"Bitrate":5200000,
                 "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1920,"Height":1080}]}]}
                """)
            case "/Videos/film/stream.mp4":
                return MacPlaybackTests.mediaResponse(request, media: media, type: "video/mp4", etag: "daybreak")
            case "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped": return .init(status: 204)
            default: return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        let viewer = library.viewer
        viewer.heroBackground.settings.trailerSources = .off
        viewer.related.enabled = false
        viewer.playback.settings.streaming.local = .hd1080High
        viewer.playback.settings.streaming.remote = .sd480
        viewer.playback.settings.streaming.codec = .preferH264
        let saved = viewer.playback.settings.streaming
        let store = PlaybackSettingsStore(defaults: viewer.defaults, namespace: viewer.namespace)
        let item = MediaItem(id: "film", title: "Daybreak", kind: .movie, sourceAccountID: library.account.id)
        let host = NSHostingView(rootView: MacDetail(library: library, item: item)
            .environment(session).macAppearance(session.appearance)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\._accessibilityReduceTransparency, true).transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        window.contentView = host
        window.orderBack(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close(); library.deactivate() }
        try await wait("Movie details did not load") {
            await listener.requests.contains { $0.target.contains("SpecialFeatures") }
        }
        XCTAssertEqual(library.streamingOptions(for: item).quality, .hd1080High)
        let more = CGPoint(x: MacDetail.pageInset + 222, y: 480 - MacHero.detailHeight(width: 760, viewport: 480) + 42)
        func quality(_ title: String, checked: String) async throws {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await selectMenuItem(title, replacing: checked, in: window, at: more, submenu: "Quality")
        }
        try await quality("1080p · 8 Mbps", checked: "1080p · 20 Mbps")
        try await quality("Custom…", checked: "1080p · 8 Mbps")
        try await wait("Missing custom quality editor") {
            guard let field = window.attachedSheet?.firstResponder as? NSTextView else { return false }
            return field.isFieldEditor && field.string == "8000"
        }
        let sheet = try XCTUnwrap(window.attachedSheet)
        let editor = try XCTUnwrap(sheet.firstResponder as? NSTextView)
        XCTAssertEqual(editor.string, "8000")
        editor.insertText("6500", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        await Task.yield()
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await wait("Custom quality was not applied") { window.attachedSheet == nil }
        let custom = try StreamingQuality.custom(maximumHeight: 1080, bitrateKbps: 6500)
        let title = custom.title.macString(locale: Locale(identifier: "en_US"))
        try await quality(title, checked: title)
        let beforePlay = await listener.requests
        XCTAssertFalse(beforePlay.contains { $0.target.hasPrefix("/Items/film/PlaybackInfo") })
        XCTAssertEqual(viewer.playback.settings.streaming, saved)
        XCTAssertEqual(store.load().streaming, saved)
        host.layoutSubtreeIfNeeded()
        try click(window, at: .init(x: 64, y: more.y))
        try await wait("Detail Play did not prepare a stream") { !session.busy && session.player != nil }
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)
        guard case .video(let request) = player.request else { return XCTFail("Missing detail playback request") }
        XCTAssertEqual(request.streamingOptions?.quality, custom)
        XCTAssertEqual(request.streamingOptions?.codec, .preferH264)
        XCTAssertEqual(player.streamMenu?.quality, custom)
        window.contentView = NSHostingView(rootView: MacPlayerView(player: player, close: session.closePlayer))
        try await wait("The limited stream never advanced") {
            player.state == .playing && player.engine.hasFirstFrameReadyForDisplay && player.engine.currentTime > 0.25
        }
        XCTAssertEqual(player.engine.volume, 0)
        session.closePlayer()
        window.contentView = nil
        session.play(item)
        try await wait("Fresh playback did not negotiate") { !session.busy && session.player != nil }
        let fresh = try XCTUnwrap(session.player)
        XCTAssertFalse(fresh === player)
        XCTAssertEqual(fresh.engine.volume, 0)
        guard case .video(let subsequent) = fresh.request else { return XCTFail("Missing fresh playback request") }
        XCTAssertEqual(subsequent.streamingOptions?.quality, saved.local)
        XCTAssertEqual(fresh.streamMenu?.quality, saved.local)
        XCTAssertEqual(viewer.playback.settings.streaming, saved)
        XCTAssertEqual(store.load().streaming, saved)
    }

    func testLabelUsesOnlyMatchingHistoryWithoutFetching() async throws {
        let listener = try LoopbackHTTPServer { _ in .init(status: 404) }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let account = library.account.id
        let series = MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: account).taggingLibrary("tv")
        let season = MediaItem(id: "two", title: "Season 2", kind: .season, seasonNumber: 2, seriesID: "show",
                               sourceAccountID: account).taggingLibrary("tv")
        let target = MediaItem(id: "next", title: "Next", kind: .episode, seasonNumber: 2, episodeNumber: 3,
                               seriesID: "show", seasonID: "two", resumePosition: 300, sourceAccountID: account)
        var container = target
        container.id = "show"
        var external = target
        external.versions = [MediaVersion(id: "link", container: "strmlnk")]
        var stale = target
        stale.isPlayed = true
        library.continuing = [target.taggingSource("other"), target.taggingLibrary("another"), external, container, stale]
        XCTAssertNil(MacHeroPlayback.knownTarget(for: series, session: session))
        XCTAssertNil(MacHeroPlayback.knownTarget(for: season, session: session))
        var differentSeason = target
        differentSeason.seasonID = "other"
        library.continuing.append(differentSeason)
        XCTAssertNil(MacHeroPlayback.knownTarget(for: season, session: session))
        library.continuing.append(target)
        let known = try XCTUnwrap(MacHeroPlayback.knownTarget(for: season, session: session))
        XCTAssertEqual(known.resumePosition, 300)
        XCTAssertEqual(known.libraryID, "tv")
        let requests = await listener.requests
        XCTAssertTrue(requests.isEmpty)
    }

    private struct CatalogCarousel: View {
        let titles: [MediaItem]
        @State private var selectedID: String?

        var body: some View {
            ScrollView {
                MacHomeCarousel(titles: titles, settings: .default, obscured: false, reduceMotion: true, selectedID: $selectedID)
            }
            .environment(\.colorScheme, .dark)
            .environment(\.appearsActive, true)
            .environment(\._accessibilityReduceTransparency, true)
            .background(.black)
        }
    }

    private let catalogMovie = """
    {"Id":"local","Name":"Daybreak","Type":"Movie","ProviderIds":{"Tmdb":"42"},
     "RunTimeTicks":350000000,"UserData":{"PlaybackPositionTicks":160000000}}
    """

    private func mountCatalogHero(in session: MacSession, library: MacLibrary,
                                  following: [MediaItem] = []) -> (NSWindow, NSView) {
        library.viewer.heroBackground.settings.trailerSources = .off
        let seed = MediaItem(id: "catalog", title: "Daybreak", originalLanguage: "en", kind: .movie,
                             providerIDs: ["Tmdb": "42"], locallyValidatedPlayableSource: false,
                             sourceAccountID: library.account.id)
        let host = NSHostingView(rootView: CatalogCarousel(titles: [seed] + following).environment(session))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        window.contentView = host
        window.orderBack(nil)
        return (window, host)
    }

    private func resumePoint(in host: NSView) -> CGPoint {
        let top = DesktopHomeHero.height(in: host.bounds.height) - 54
        return CGPoint(x: DesktopMediaRailLayout.pageInset + 95, y: host.bounds.height - top)
    }

    private func showsResume(in host: NSView) throws -> Bool {
        let image = try renderedShelf(host)
        let point = resumePoint(in: host)
        let top = host.bounds.height - point.y
        let scale = CGFloat(image.pixelsWide) / host.bounds.width
        return (0..<40).filter { offset in
            let x = Int((point.x + CGFloat(offset) - 20) * scale)
            return (image.colorAt(x: x, y: Int((top - 9) * scale))?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0) > 0.5
        }.count > 30
    }

    func testMountedCatalogHeroPlaysOnlyTheVerifiedLocalID() async throws {
        let media = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")))
        let movie = catalogMovie
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path == "/Users/viewer/Items", request.target.contains("searchTerm=") || request.target.contains("Ids=local") {
                return .json(#"{"Items":[\#(movie)],"TotalRecordCount":1}"#)
            }
            if path == "/Users/viewer/Items/local" { return .json(movie) }
            if path == "/Items/local/PlaybackInfo" {
                return .json("""
                {"MediaSources":[{"Id":"file","Container":"mp4","SupportsDirectPlay":true,
                 "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1920,"Height":1080}]}]}
                """)
            }
            if path == "/Videos/local/stream.mp4" {
                return MacPlaybackTests.mediaResponse(request, media: media, type: "video/mp4", etag: "daybreak")
            }
            if path.hasPrefix("/Sessions/Playing") { return .init(status: 204) }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        library.playback.settings.resumeRewindInterval = .off
        let (window, host) = mountCatalogHero(in: session, library: library)
        defer { session.cancelPreparation(); session.closePlayer(); window.close(); library.deactivate() }
        try await wait("The verified movie never gained Resume") { try self.showsResume(in: host) }
        let image = try renderedShelf(host)
        let shot = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                 uniformTypeIdentifier: "public.png")
        shot.name = "Verified-Resume"
        shot.lifetime = .keepAlways
        add(shot)
        let before = await listener.requests
        XCTAssertFalse(before.contains { $0.target.contains("PlaybackInfo") || $0.target.hasPrefix("/Videos/") })
        try click(window, at: resumePoint(in: host))
        try await wait("Resume did not prepare the verified movie") { !session.busy && session.player != nil }
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.volume, 0)
        XCTAssertEqual(player.engine.volume, 0)
        guard case .video(let request) = player.request, case .authenticatedHTTP(let source) = request.playbackSource else {
            return XCTFail("Resume did not use the verified library source")
        }
        XCTAssertEqual(source.accountID, library.account.id)
        XCTAssertEqual(source.itemID, "local")
        XCTAssertEqual(request.startPosition, 16, accuracy: 0.01)
        try await assertDecodedResume(player, at: 16, in: window, session: session)
        let requests = await listener.requests
        XCTAssertTrue(requests.contains { $0.target.hasPrefix("/Items/local/PlaybackInfo") })
        XCTAssertTrue(requests.contains { $0.target.hasPrefix("/Videos/local/stream.mp4") })
        XCTAssertFalse(requests.contains { $0.target.contains("/catalog") || $0.target.contains("Ids=catalog") })
    }

    private func assertDecodedResume(_ player: MacPlayer, at position: TimeInterval, in window: NSWindow,
                                     session: MacSession) async throws {
        XCTAssertEqual(player.engine.volume, 0)
        window.contentView = NSHostingView(rootView: MacPlayerView(player: player, close: session.closePlayer))
        let engine = player.engine
        try await wait("No native video item for the resumed movie") {
            engine.nativePlayerLayer?.player?.currentItem != nil
        }
        let item = try XCTUnwrap(engine.nativePlayerLayer?.player?.currentItem)
        let output = AVPlayerItemVideoOutput(outputSettings: nil)
        item.add(output)
        defer { item.remove(output) }
        func frameTime() -> TimeInterval? {
            guard engine.hasFirstFrameReadyForDisplay, engine.nativePlayerLayer?.isReadyForDisplay == true,
                  !engine.isSeeking, player.state == .playing else { return nil }
            var displayed = CMTime.invalid
            guard output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &displayed) != nil else { return nil }
            return engine.presentationAxisMap.sourceSeconds(forItemSeconds: displayed.seconds)
        }
        var first: TimeInterval?
        try await wait("No decoded frame at resume") {
            first = frameTime()
            return first != nil
        }
        let start = try XCTUnwrap(first)
        XCTAssertEqual(start, position, accuracy: 0.5)
        XCTAssertEqual(engine.currentTime, start, accuracy: 0.5)
        var advanced = start
        try await wait("Resumed picture did not advance") {
            guard let next = frameTime() else { return false }
            advanced = next
            return next > start + 0.5 && engine.currentTime > start + 0.5
        }
        print("MAC_HERO_RESUME first=\(start) advanced=\(advanced)")
        XCTAssertTrue(engine.nativePlayerLayer?.player?.currentItem === item)
        XCTAssertEqual(engine.volume, 0)
    }

    private func mergedHome(holdLocal: AsyncStream<Void>? = nil) async throws
        -> (MacSession, MacLibrary, MacLibrary, MediaItem, LoopbackHTTPServer, LoopbackHTTPServer) {
        let media = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4")))
        func server(_ id: String, position: Int) throws -> LoopbackHTTPServer {
            let item = """
            {"Id":"\(id)","Name":"Daybreak","Type":"Movie","ProviderIds":{"Tmdb":"42"},"RunTimeTicks":350000000,
             "UserData":{"PlaybackPositionTicks":\(position * 10_000_000),"Played":false}}
            """
            return try LoopbackHTTPServer { request in
                let path = request.target.prefix { $0 != "?" }
                if path.hasSuffix("/Views") {
                    return .json(#"{"Items":[{"Id":"films","Name":"Films","CollectionType":"movies"}]}"#)
                }
                if path.hasSuffix("/Latest") { return .json("[]") }
                if path.hasSuffix("/Resume") || request.target.contains("Ids=\(id)") {
                    return .json(#"{"Items":[\#(item)],"TotalRecordCount":1}"#)
                }
                if path.hasSuffix("/Items/\(id)") { return .json(item) }
                if path == "/Items/\(id)/PlaybackInfo" {
                    if id == "local", request.method == "POST", let holdLocal {
                        for await _ in holdLocal { break }
                    }
                    return .json("""
                    {"MediaSources":[{"Id":"\(id)-file","Container":"mp4","SupportsDirectPlay":true,
                     "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1920,"Height":1080}]}]}
                    """)
                }
                if path == "/Videos/\(id)/stream.mp4" {
                    return MacPlaybackTests.mediaResponse(request, media: media, type: "video/mp4", etag: id)
                }
                if path.hasPrefix("/Sessions/Playing") { return .init(status: 204) }
                return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        let local = try server("local", position: 24)
        let remote = try server("remote", position: 16)
        addTeardownBlock { await remote.stop() }
        let session = try await session(using: local)
        let address = try await remote.start()
        // IPv4-mapped loopback reaches the same test host but ranks as remote.
        let port = try XCTUnwrap(address.port)
        let mapped = try XCTUnwrap(URL(string: "http://[::ffff:127.0.0.1]:\(port)"))
        session.choosingServer = true
        let server = MediaServer(id: "remote", name: "Remote", baseURL: mapped, provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "remote", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        if holdLocal != nil {
            let original = session.profileID
            session.addProfile(named: "Guest", sourceIDs: [try XCTUnwrap(session.library?.account.id)])
            XCTAssertNotEqual(session.profileID, original)
            session.select(profile: original)
        }
        let root = try XCTUnwrap(session.library)
        let peer = try XCTUnwrap(root.additional.first)
        addTeardownBlock { @MainActor in
            session.cancelPreparation()
            session.closePlayer()
            session.library?.deactivate()
        }
        root.playback.settings.resumeRewindInterval = .off
        root.viewer.heroBackground.settings.trailerSources = .off
        root.feeds.recordPlayback(MediaItem(id: "remote", title: "Daybreak", kind: .movie,
                                            providerIDs: ["Tmdb": "42"]), owner: root)
        await root.refresh()
        XCTAssertEqual(root.provider.connectionLocality, .remote)
        XCTAssertEqual(peer.provider.connectionLocality, .local)
        let card = try XCTUnwrap(root.continuing.first)
        XCTAssertTrue(card.usesPlaybackOriginForHistory)
        XCTAssertEqual(card.sourceAccountID, root.account.id)
        XCTAssertEqual(card.resumePosition, 16)
        XCTAssertEqual(card.sources.count, 2)
        XCTAssertEqual(card.source(forAccountID: peer.account.id)?.resumePosition, 24)
        return (session, root, peer, card, local, remote)
    }

    func testMergedHomePlaysLocalCopyAtRemoteHistoryPosition() async throws {
        let (session, root, peer, card, local, remote) = try await mergedHome()
        let expected = MediaItem.retargetedForPlayback(item: card, sources: card.sources,
                                                       activeAccountID: peer.account.id, versionID: nil)
        XCTAssertEqual(expected.id, "local")
        XCTAssertEqual(expected.resumePosition, 16)
        let best = PlaybackSourceSelection.bestPlayItem(card, accounts: root.customRowAccounts, identitySources: { _ in [] })
        XCTAssertEqual(best.id, expected.id)
        XCTAssertEqual(best.sourceAccountID, expected.sourceAccountID)
        XCTAssertEqual(best.resumePosition, expected.resumePosition)
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        let host = NSHostingView(rootView: CatalogCarousel(titles: [card]).environment(session))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try await wait("Merged hero never gained Resume") { try self.showsResume(in: host) }
        try click(window, at: resumePoint(in: host))
        try await wait("Merged playback did not prepare") { !session.busy && session.player != nil }
        let player = try XCTUnwrap(session.player)
        guard case .video(let request) = player.request, case .authenticatedHTTP(let locator) = request.playbackSource else {
            return XCTFail("Missing merged video request")
        }
        XCTAssertEqual(locator.accountID, expected.sourceAccountID)
        XCTAssertEqual(locator.itemID, expected.id)
        XCTAssertEqual(request.startPosition, expected.resumePosition)
        XCTAssertEqual(request.streamingOptions?.startPosition, expected.resumePosition)
        try await assertDecodedResume(player, at: 16, in: window, session: session)
        let played = await local.requests
        let other = await remote.requests
        XCTAssertTrue(played.contains { $0.target.hasPrefix("/Videos/local/stream.mp4") })
        XCTAssertFalse(other.contains { $0.target.contains("/PlaybackInfo") || $0.target.hasPrefix("/Videos/") })
    }

    func testMergedHomeHonorsExplicitFileAndExcludesHiddenOrRejectedPeers() async throws {
        let (session, root, peer, card, local, remote) = try await mergedHome()
        let version = MediaVersion(id: "remote-file", sourceItemID: card.id, sourceAccountID: root.account.id)
        session.play(card, version: version)
        try await wait("The explicit file did not prepare") { !session.busy && session.player != nil }
        let player = try XCTUnwrap(session.player)
        guard case .video(let request) = player.request, case .authenticatedHTTP(let locator) = request.playbackSource else {
            return XCTFail("Missing explicit video request")
        }
        XCTAssertEqual(player.engine.volume, 0)
        XCTAssertEqual(locator.accountID, root.account.id)
        XCTAssertEqual(locator.itemID, card.id)
        XCTAssertEqual(locator.mediaSourceID, version.id)
        let requests = await remote.requests
        XCTAssertTrue(requests.contains { $0.method == "POST" && $0.target.contains("MediaSourceId=remote-file") })
        let unused = await local.requests
        XCTAssertFalse(unused.contains { $0.target.contains("/PlaybackInfo") })
        session.closePlayer()

        let source = try XCTUnwrap(card.source(forAccountID: peer.account.id))
        var rejected = card
        rejected.rejectedSourceIDs.insert(source.id)
        XCTAssertEqual(root.mergedPlayItem(rejected)?.sourceAccountID, root.account.id)
        root.home.setEnabled(false, for: "\(peer.account.id):films")
        XCTAssertEqual(root.mergedPlayItem(card)?.sourceAccountID, root.account.id)
        root.home.setEnabled(true, for: "\(peer.account.id):films")
        root.playback.settings.resumeRewindInterval = .five
        session.play(card)
        try await wait("Re-enabled peer did not prepare") { !session.busy && session.player != nil }
        guard case .video(let resumed) = session.player?.request else { return XCTFail("Missing rewound request") }
        XCTAssertEqual(resumed.item.id, "local")
        XCTAssertEqual(resumed.streamingOptions?.startPosition, 11)
        XCTAssertEqual(resumed.startPosition, 11, accuracy: 0.01)
    }

    func testMergedHomeKeepsAnExplicitServerAndDoesNotBorrowProgressForARewatch() async throws {
        let (session, root, _, card, _, _) = try await mergedHome()
        let origin = try XCTUnwrap(card.source(forAccountID: root.account.id))
        session.play(card.selectingSource(origin, explicit: true))
        try await wait("The selected server did not prepare") { !session.busy && session.player != nil }
        guard case .video(let pinned) = session.player?.request else { return XCTFail("Missing pinned request") }
        XCTAssertEqual(pinned.item.id, origin.itemID)
        XCTAssertEqual(pinned.startPosition, 16)
        session.closePlayer()

        var rewatch = card
        rewatch.resumePosition = nil
        rewatch.isPlayed = true
        session.play(rewatch)
        try await wait("The rewatch did not prepare") { !session.busy && session.player != nil }
        guard case .video(let replay) = session.player?.request else { return XCTFail("Missing rewatch request") }
        XCTAssertEqual(replay.item.id, "local")
        XCTAssertEqual(replay.streamingOptions?.startPosition, 0)
        XCTAssertEqual(replay.startPosition, 0)
    }

    func testMergedHomeRejectsAStreamWhenLibraryOrViewerChangesDuringNegotiation() async throws {
        for switchViewer in [false, true] {
            let gate = AsyncStream.makeStream(of: Void.self)
            defer { gate.continuation.finish() }
            let (session, _, peer, card, local, _) = try await mergedHome(holdLocal: gate.stream)
            let original = session.profileID
            let guest = try XCTUnwrap(session.roster.first { $0.id != original })
            session.play(card)
            try await wait("Local negotiation never started") {
                await local.requests.contains { $0.method == "POST" && $0.target.hasPrefix("/Items/local/PlaybackInfo") }
            }
            if switchViewer {
                session.select(profile: guest.id)
                XCTAssertEqual(session.profileID, guest.id)
                XCTAssertNil(session.library?.source(peer.account.id))
            } else {
                peer.home.setEnabled(false, for: "\(peer.account.id):films")
            }
            gate.continuation.finish()
            try await wait("The old negotiation did not settle") { await local.isIdle && !session.busy }
            XCTAssertNil(session.player)
            let requests = await local.requests
            XCTAssertFalse(requests.contains { $0.target.hasPrefix("/Videos/") || $0.target.hasPrefix("/Sessions/Playing") })
        }
    }

    func testMountedCatalogHeroDropsLateVerificationAfterPaging() async throws {
        let movie = catalogMovie
        let gate = AsyncStream.makeStream(of: Void.self)
        let listener = try LoopbackHTTPServer { request in
            if request.target.contains("Ids=local") {
                for await _ in gate.stream { break }
            } else if !request.target.contains("searchTerm=Daybreak") {
                return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
            return .json(#"{"Items":[\#(movie)],"TotalRecordCount":1}"#)
        }
        defer { gate.continuation.finish() }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        let other = MediaItem(id: "other", title: "Nightfall", kind: .movie, providerIDs: ["Tmdb": "43"],
                              locallyValidatedPlayableSource: false, sourceAccountID: library.account.id)
        let (window, host) = mountCatalogHero(in: session, library: library, following: [other])
        defer { session.cancelPreparation(); session.closePlayer(); window.close(); library.deactivate() }
        try await wait("The first slide never requested verification of its search match") {
            await listener.requests.contains { $0.target.contains("Ids=local") }
        }
        XCTAssertFalse(try showsResume(in: host))
        let height = DesktopHomeHero.height(in: host.bounds.height)
        let next = CGPoint(x: 730, y: host.bounds.height - height / 2)
        try click(window, at: next)
        try await wait("Next did not start the second slide's lookup") {
            await listener.requests.contains { $0.target.contains("searchTerm=Nightfall") }
        }
        let idle = await listener.isIdle
        XCTAssertFalse(idle, "The first slide's lookup must span the transition")
        gate.continuation.finish()
        try await wait("The held verification did not finish") { await listener.isIdle }
        XCTAssertFalse(try showsResume(in: host))
        try click(window, at: resumePoint(in: host))
        XCTAssertFalse(session.busy)
        // Only a fresh verification on the original slide may restore the action.
        try click(window, at: next)
        try await wait("Paging back did not restore Resume") { try self.showsResume(in: host) }
        XCTAssertNil(session.player)
        XCTAssertNil(session.failure)
        let requests = await listener.requests
        XCTAssertEqual(requests.filter { $0.target.contains("Ids=local") }.count, 2)
        XCTAssertFalse(requests.contains { $0.target.contains("PlaybackInfo") || $0.target.hasPrefix("/Videos/") })
    }

    func testSeriesFindsProgressWhenSeasonSummariesOmitIt() async throws {
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path == "/Users/viewer/Items", request.target.contains("ParentId=show") {
                return .json("""
                {"Items":[{"Id":"one","Type":"Season","SeriesId":"show","Name":"One","IndexNumber":1},
                          {"Id":"two","Type":"Season","SeriesId":"show","Name":"Two","IndexNumber":2}]}
                """)
            }
            if path == "/Shows/show/Episodes", request.target.contains("SeasonId=one") {
                return .json("""
                {"Items":[{"Id":"wrong","Type":"Episode","SeriesId":"different","SeasonId":"one","IndexNumber":1,"Name":"Other"},
                          {"Id":"next","Type":"Episode","SeriesId":"show","SeasonId":"one","IndexNumber":3,"Name":"Next"},
                          {"Id":"seen","Type":"Episode","SeriesId":"show","SeasonId":"one","IndexNumber":2,"Name":"Seen",
                           "UserData":{"Played":true}}]}
                """)
            }
            if path == "/Shows/show/Episodes", request.target.contains("SeasonId=two") {
                return .json(#"{"Items":[{"Id":"resume","Type":"Episode","SeriesId":"show","SeasonId":"two","Name":"Resume","IndexNumber":2,"RunTimeTicks":24000000000,"UserData":{"PlaybackPositionTicks":6000000000}}]}"#)
            }
            if path == "/Users/viewer/Items", request.target.contains("Ids=resume") {
                return .json(#"{"Items":[{"Id":"resume","Type":"Episode","SeriesId":"show","SeasonId":"two","Name":"Resume"}]}"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); session.closePlayer(); library.deactivate() }
        let series = MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: library.account.id)
        let playback = MacHeroPlayback()
        await playback.play(series, session: session, quality: .original)
        XCTAssertFalse(playback.resolving)
        let deadline = ContinuousClock.now + .seconds(5)
        while session.busy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let requests = await listener.requests
        XCTAssertEqual(requests.filter { $0.target.hasPrefix("/Shows/show/Episodes") }.count, 2)
        XCTAssertTrue(requests.contains { $0.target.contains("Ids=resume") })
        XCTAssertFalse(requests.contains { $0.target.contains("Ids=show") || $0.target.contains("Ids=one") })
    }

    func testCompletedSeriesChoosesFinaleWithOneSeasonRead() async throws {
        try await checkCompletedSeries(detail: false, expected: "finale")
    }

    func testCompletedSeriesStillRestartsFromDetail() async throws {
        try await checkCompletedSeries(detail: true, expected: "pilot")
    }

    private func checkCompletedSeries(detail: Bool, expected: String) async throws {
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path == "/Users/viewer/Items", request.target.contains("ParentId=show") {
                return .json("""
                {"Items":[{"Id":"one","Type":"Season","SeriesId":"show","Name":"One","IndexNumber":1,"UserData":{"Played":true}},
                          {"Id":"two","Type":"Season","SeriesId":"show","Name":"Two","IndexNumber":2,"UserData":{"Played":true}}]}
                """)
            }
            if path == "/Shows/show/Episodes", request.target.contains("SeasonId=one") {
                return .json("""
                {"Items":[{"Id":"pilot","Type":"Episode","SeriesId":"show","SeasonId":"one","IndexNumber":1,
                           "Name":"Pilot","UserData":{"Played":true}},
                          {"Id":"later","Type":"Episode","SeriesId":"show","SeasonId":"one","IndexNumber":2,
                           "Name":"Later","UserData":{"Played":true}}]}
                """)
            }
            if path == "/Shows/show/Episodes", request.target.contains("SeasonId=two") {
                return .json("""
                {"Items":[{"Id":"finale","Type":"Episode","SeriesId":"show","SeasonId":"two","IndexNumber":2,
                           "Name":"Finale","UserData":{"Played":true}},
                          {"Id":"earlier","Type":"Episode","SeriesId":"show","SeasonId":"two","IndexNumber":1,
                           "Name":"Earlier","UserData":{"Played":true}}]}
                """)
            }
            if path == "/Users/viewer/Items", request.target.contains("Ids=\(expected)") {
                return .json("""
                {"Items":[{"Id":"\(expected)","Type":"Episode","SeriesId":"show","Name":"Episode"}]}
                """)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); session.closePlayer(); library.deactivate() }
        let series = MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: library.account.id)
        await MacHeroPlayback().play(series, session: session, quality: .original, detail: detail)
        let deadline = ContinuousClock.now + .seconds(5)
        while session.busy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let requests = await listener.requests
        XCTAssertEqual(requests.filter { $0.target.hasPrefix("/Shows/show/Episodes") }.count, 1)
        XCTAssertTrue(requests.contains { $0.target.contains("Ids=\(expected)") })
    }

    func testSeasonWithOnlyInvalidEpisodesReportsUnavailableInsteadOfPlayingContainer() async throws {
        let listener = try LoopbackHTTPServer { _ in
            .json("""
            {"Items":[{"Id":"one","Type":"Episode","SeriesId":"show","SeasonId":"one","Name":"Container"},
                      {"Id":"next","Type":"Episode","SeriesId":"show","SeasonId":"two","Name":"Different season"}]}
            """)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); library.deactivate() }
        let season = MediaItem(id: "one", title: "One", kind: .season, seriesID: "show", sourceAccountID: library.account.id)
        await MacHeroPlayback().play(season, session: session, quality: .original)
        XCTAssertNotNil(session.failure)
        XCTAssertFalse(session.busy)
        let requests = await listener.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(requests.first?.target.contains("SeasonId=one") == true)
    }

    func testRetiredSeasonRequestCannotPlayOrPublishFailure() async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        let listener = try LoopbackHTTPServer { request in
            if request.target.hasPrefix("/Shows/show/Episodes") {
                for await _ in gate.stream { break }
            }
            return .json(#"{"Items":[{"Id":"next","Type":"Episode","SeriesId":"show","SeasonId":"one","Name":"Next"}]}"#)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        let season = MediaItem(id: "one", title: "One", kind: .season, seriesID: "show", sourceAccountID: library.account.id)
        let playback = MacHeroPlayback()
        let pending = Task { await playback.play(season, session: session, quality: .original) }
        defer { gate.continuation.finish(); pending.cancel(); session.cancelPreparation(); library.deactivate() }
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await listener.requests.contains { $0.target.contains("SeasonId=one") }) {
            guard ContinuousClock.now < deadline else { return XCTFail("Missing season request") }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(playback.resolving)
        library.revision = UUID()
        gate.continuation.finish()
        await pending.value
        XCTAssertFalse(playback.resolving)
        XCTAssertFalse(session.busy)
        XCTAssertNil(session.failure)
    }
}

@testable import AppShell
import AVFoundation
import CoreModels
@testable import CoreUI
import FeatureMusic
import MediaPlayer
import SwiftUI
import UIKit
import XCTest

@MainActor
final class MusicDetailLayoutHostedTests: XCTestCase {
    func testPinnedAlbumLayout() async throws { try await checkAlbum(in: .rail) }
    func testTopBarAlbumLayout() async throws { try await checkAlbum(in: .tabBar) }
    func testNativeSidebarDestinationAlbumLayout() async throws { try await checkAlbum(in: .sidebar) }

    func testHidingPinnedRailKeepsMusicLandingArtworkInPlace() async throws {
        try await withMusic(in: .rail, openAlbum: false) { window, _, chrome, _ in
            func covers(in view: UIView) -> [NativePosterButton] {
                if let poster = view as? NativePosterButton { return [poster] }
                return view.subviews.flatMap { covers(in: $0) }
            }
            let deadline = ContinuousClock.now + .seconds(5)
            var previous: [CGRect] = []
            var stable = 0
            while stable < 3, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(30))
                let posters = covers(in: window)
                let frames = posters.map { $0.convert($0.bounds, to: window) }
                let loaded = posters.allSatisfy { $0.image != nil && $0.image !== NativePosterArtworkBitmap.placeholder }
                stable = loaded && frames.count >= 2 && frames == previous ? stable + 1 : 0
                previous = frames
            }
            guard stable == 3 else { return XCTFail("Music rows did not settle.") }
            let snapshots = try covers(in: window).map { poster in
                (poster, try XCTUnwrap(poster.image), poster.convert(poster.bounds, to: window))
            }
            for depth in [1, 0] {
                chrome.setStackDepth(depth)
                let end = ContinuousClock.now + .milliseconds(500)
                repeat {
                    try await Task.sleep(for: .milliseconds(16))
                    for (poster, image, frame) in snapshots {
                        guard poster.window === window, poster.image === image,
                              poster.convert(poster.bounds, to: window) == frame else {
                            return XCTFail("Hiding the sidebar moved or repainted the retained Music artwork.")
                        }
                    }
                } while ContinuousClock.now < end
            }
        }
    }

    private func checkAlbum(in style: NavigationStyle) async throws {
        try await withMusic(in: style, openAlbum: true) { window, controller, _, library in
            let before = try await measure(window, style: style, playing: false)
            controller.play(tracks: library.tracks, startIndex: 0, resolveStreamURL: { _ in nil })
            controller.pause()
            let after = try await measure(window, style: style, playing: true)
            XCTAssertLessThan(after.top, before.top)
            XCTAssertEqual(before.top - after.top, (after.height - before.height) / 2, accuracy: 2)
        }
    }

    private func withMusic(
        in style: NavigationStyle, openAlbum: Bool,
        check: (UIWindow, AudioPlaybackController, NavigationChromeModel, AlbumLibrary) async throws -> Void
    ) async throws {
        let library = AlbumLibrary(cover: try await cachedCover())
        let navigation = MusicNavigation()
        if openAlbum { navigation.open(.album(library.album)) }
        let chrome = NavigationChromeModel()
        let controller = AudioPlaybackController(nowPlayingPublisher: AlbumLayoutPublisher())
        let music = MusicTabView(
            accounts: [ResolvedAccount(account: Account(id: "music", from: library.session), provider: library)],
            profileID: "album-layout", controller: controller, authenticatedHTTPResolver: AlbumOfflineResolver(),
            musicPlayer: MusicPlayerSettingsModel(), showNowPlaying: .constant(false), navigation: navigation
        )
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView:
            MusicDetailShell(style: style, music: AnyView(music), chrome: chrome)
                .environment(\.plozzNavigationStyle, style)
                .environment(\.themePalette, .dark)
        )
        window.makeKeyAndVisible()
        defer {
            controller.stop()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }

        try await check(window, controller, chrome, library)
    }

    private func measure(
        _ window: UIWindow, style: NavigationStyle, playing: Bool
    ) async throws -> (top: CGFloat, height: CGFloat) {
        let deadline = ContinuousClock.now + .seconds(5)
        var last = [CGRect]()
        var stable = 0
        repeat {
            try await Task.sleep(for: .milliseconds(30))
            window.layoutIfNeeded()
            let frames = try DetailTintFocusProbe.nativeFocusItems(in: window).compactMap {
                NavigationRowFocusRequester.frame(of: $0, relativeTo: window)
            }
            let songs = frames.filter { $0.width > window.bounds.width / 3 && $0.midX > window.bounds.midX }
            let controls = frames.filter {
                $0.midX < window.bounds.width / 3 && $0.midY > window.bounds.midY && $0.width > 100
            }
            let current = controls + songs
            stable = current == last && controls.count == (playing ? 3 : 2) && !songs.isEmpty ? stable + 1 : 0
            last = current
            guard stable >= 3, let first = songs.min(by: { $0.minY < $1.minY }),
                  let shuffle = controls.max(by: { $0.midX < $1.midX }),
                  let lowest = controls.max(by: { $0.maxY < $1.maxY }) else { continue }
            let bottom = playing ? lowest.maxY : shuffle.maxY

            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "album-\(style.rawValue)-\(playing ? "with" : "without")-now-playing"
            attachment.lifetime = .keepAlways
            add(attachment)

            let top = try artworkTop(in: image)
            XCTAssertEqual(first.minY, top, accuracy: 2, "The first song must start level with the artwork.")
            XCTAssertEqual(top, window.bounds.maxY - bottom, accuracy: 3, "Centre the visible column, not just the artwork.")
            return (top, bottom - top)
        } while ContinuousClock.now < deadline
        XCTFail("Album controls did not settle in \(style) (playing: \(playing)): \(last)")
        throw AppError.notFound
    }

    private func artworkTop(in image: UIImage) throws -> CGFloat {
        let strip = CGRect(x: (image.size.width / 6).rounded(), y: 0, width: 1, height: image.size.height / 2)
        let source = try XCTUnwrap(image.cgImage?.cropping(to: strip))
        var pixels = [UInt8](repeating: 0, count: 4 * source.height)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: 1, height: source.height, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(source, in: CGRect(origin: .zero, size: strip.size))
        }
        let row = try XCTUnwrap((0..<source.height).first { pixels[4 * $0 + 2] > 160 && pixels[4 * $0] < 140 })
        return CGFloat(row)
    }

    private func cachedCover() async throws -> URL {
        let url = try XCTUnwrap(URL(string: "https://fixture.invalid/\(UUID())/cover.png"))
        let size = CGSize(width: 480, height: 480)
        let art = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIImage(systemName: "waveform")?.withTintColor(.white, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: 120, y: 140, width: 240, height: 200))
        }
        let request = URLRequest(url: url)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "image/png", "Cache-Control": "max-age=3600"]
        ))
        let cache = try XCTUnwrap(ArtworkSession.shared.configuration.urlCache)
        cache.storeCachedResponse(CachedURLResponse(response: response, data: try XCTUnwrap(art.pngData())), for: request)
        defer { cache.removeCachedResponse(for: request) }
        let decoded = await ArtworkImageCache.shared.image(for: url)
        _ = try XCTUnwrap(decoded)
        return url
    }
}

// Show the queued track without asking the simulator to acquire the system audio route.
private final class AlbumLayoutPublisher: NowPlayingPublishing {
    let isActive = true
    func bind(player: AVPlayer?) {}
    func activate(onCommand: @escaping @MainActor (NowPlayingCommand) -> Void,
                  onResigned: @escaping @MainActor () -> Void) {}
    func publish(_ info: [String: Any], state: MPNowPlayingPlaybackState, transport: NowPlayingTransport) {}
    func invalidate() {}
}

private struct MusicDetailShell: View {
    let style: NavigationStyle
    let music: AnyView
    let chrome: NavigationChromeModel
    @State private var handoff = NavigationDestinationFocusHandoff()
    @State private var selection = NavigationRailDestination.music
    private let destinations: [NavigationRailDestination] = [.home, .music, .search]

    var body: some View {
        switch style {
        case .rail:
            NavigationRailShell(
                profile: Profile(name: "Listener"), entries: [], destinations: destinations,
                selection: $selection, onOpenProfileSwitcher: {}, chrome: chrome,
                content: music, contentDestination: .music
            )
            .environment(chrome)
        case .tabBar:
            TopBarNavigation(
                destinations: destinations, selection: $selection, preventsAccidentalExit: true,
                content: { destination, _ in destination == .music ? music : AnyView(Color.clear) },
                label: { AnyView(Label($0.storageValue, systemImage: "square")) },
                chrome: chrome
            )
        case .sidebar:
            // A second sidebar TabView in an XCTest window can send SwiftUI into a loop
            // of scroll environment updates.
            NativeSidebarNavigation(
                selection: selection, handoff: handoff,
                content: NativeSidebarFocusDestination(
                    destination: .music, selection: selection, handoff: handoff, content: music
                ).tvNavigationExitProtectionContent()
            )
        }
    }
}

private struct AlbumOfflineResolver: AuthenticatedHTTPResourceResolving {
    func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL { throw AppError.notFound }
}

private struct AlbumLibrary: MediaProvider, MusicProvider {
    let cover: URL
    let kind = ProviderKind.jellyfin
    let session = UserSession(
        server: MediaServer(id: "music", name: "Music", baseURL: URL(string: "https://music.invalid")!, provider: .jellyfin),
        userID: "listener", userName: "Listener", deviceID: "fixture", accessToken: ""
    )
    var album: MusicAlbum {
        MusicAlbum(id: "album", title: "Daybreak", artistName: "Low Coast", year: 2025, artworkURL: cover,
                   trackCount: tracks.count, totalDuration: 2400, sourceAccountID: "music")
    }
    var tracks: [CoreModels.MusicTrack] {
        ["Sunrise", "Tide Pools", "On the Water", "Driftwood", "High Tide", "Along the Pier",
         "Undertow", "Low Light", "Lighthouse", "Westward", "Offshore", "Afterglow"].enumerated().map { index, title in
            MusicTrack(id: "track-\(index)", title: title, albumTitle: "Daybreak", artistName: "Low Coast",
                       trackNumber: index + 1, duration: 200, artworkURL: cover, sourceAccountID: "music")
        }
    }
    func tracks(in containerID: String) async throws -> [CoreModels.MusicTrack] { tracks }
    func musicLibraries() async throws -> [MediaLibrary] { [] }
    func musicItems(in containerID: String, kind: MusicItemKind, page: PageRequest) async throws -> MusicPage {
        switch kind {
        case .album: MusicPage(albums: [album])
        case .playlist: MusicPage(playlists: [MusicPlaylist(id: "list", title: "Summer", artworkURL: cover)])
        default: MusicPage()
        }
    }
    func audioPlaybackInfo(for trackID: String, queueContext: [String]?) async throws -> AudioPlaybackRequest { throw AppError.notFound }
    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage { throw AppError.notFound }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

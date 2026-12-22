#if os(iOS)
import AVFoundation
import class AVKit.AVRoutePickerView
@testable import AppShelliOS
import CoreModels
import CoreNetworking
import CoreUI
@testable import FeatureMusic
import ProviderPlex
import SwiftUI
import UIKit
import Vision
import XCTest

@MainActor
final class MusicPlayerPresentationTests: XCTestCase {
    func testMountedPlayerPaletteUpdatesWhenSelectedArtworkArrives() async throws {
        let player = MusicPlayerSession()
        let user = UserSession(
            server: MediaServer(id: "server", name: "Music", baseURL: URL(string: "https://music.invalid")!, provider: .plex),
            userID: "user", userName: "Listener", deviceID: "device", accessToken: "fixture-token"
        )
        player.configure(
            accounts: [.init(account: Account(id: "account", from: user), provider: PlexProvider(session: user, http: MusicFeedbackHTTP()))],
            authorizationID: "palette", isAuthorized: { false }
        )
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let red = directory.appendingPathComponent("red.png")
        let green = directory.appendingPathComponent("green.png")
        defer {
            player.stop()
            do { try FileManager.default.removeItem(at: directory) }
            catch { XCTFail("Could not remove owned palette fixture: \(error)") }
        }
        for (url, color) in [(red, UIColor.red), (green, UIColor.green)] {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image {
                color.setFill()
                $0.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            }
            try XCTUnwrap(image.pngData()).write(to: url)
            _ = await ArtworkImageCache.shared.image(for: url)
        }
        let track = CoreModels.MusicTrack(id: "palette-track", title: "Song", sourceAccountID: "account")
        player.controller.play(tracks: [track], startIndex: 0, resolveStreamURL: { _ in nil })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView:
            MusicPlayerOverlay(session: player, hasBottomBar: false, appearance: .artwork)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        player.isPresented = true
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(player.playback.currentTrack?.artwork)
        let id = try XCTUnwrap(player.playback.currentTrack?.id)
        for (url, channel) in [(red, 0), (green, 1)] {
            player.playback.artwork[id] = url
            let deadline = ContinuousClock.now + .seconds(5)
            var matches = false
            repeat {
                try await Task.sleep(for: .milliseconds(50))
                window.layoutIfNeeded()
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let crop = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(
                    x: 5 * image.scale, y: window.bounds.midY * image.scale, width: 1, height: 1
                )))
                var pixel = [UInt8](repeating: 0, count: 4)
                try pixel.withUnsafeMutableBytes { bytes in
                    let context = try XCTUnwrap(CGContext(
                        data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    ))
                    context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                }
                matches = Int(pixel[channel]) > Int(pixel[1 - channel]) + 15
                if matches { break }
            } while ContinuousClock.now < deadline
            XCTAssertTrue(matches, "The mounted backdrop must follow resolved artwork without a track change.")
        }
    }

    func testPlayerWaitsForSelectedArtworkAndKeepsItDuringTrackEnrichment() async throws {
        let session = MusicPlayerSession()
        defer { session.stop() }
        let user = UserSession(
            server: MediaServer(id: "server", name: "Music", baseURL: URL(string: "https://music.invalid")!, provider: .plex),
            userID: "user", userName: "Listener", deviceID: "device", accessToken: "fixture-token"
        )
        session.configure(
            accounts: [.init(account: Account(id: "account", from: user), provider: PlexProvider(session: user, http: MusicFeedbackHTTP()))],
            authorizationID: "artwork", isAuthorized: { true }
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image {
            UIColor.red.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        try XCTUnwrap(image.pngData()).write(to: url)
        defer {
            do { try FileManager.default.removeItem(at: url) }
            catch { XCTFail("Could not remove owned artwork fixture: \(error)") }
        }
        var source = CoreModels.MusicTrack(id: "song", title: "Song", artworkURL: url, sourceAccountID: "account")
        XCTAssertNil(session.playback.track(source).artwork, "The raw library cover must not flash before policy resolution.")
        let policy = ArtworkPresentationPolicy(area: .music, settings: .init(preference: .library))
        await session.environment.loadArtwork(for: session.playback.track(source), policy: policy)
        XCTAssertEqual(session.playback.track(source).artwork?.url, url)
        source.artworkURL = URL(string: "https://example.test/late-cover.png")
        await session.environment.loadArtwork(for: session.playback.track(source), policy: policy)
        XCTAssertEqual(session.playback.track(source).artwork?.url, url)
        session.configure(accounts: [], authorizationID: "removed", isAuthorized: { false })
        XCTAssertNil(session.playback.track(source).artwork)
    }

    func testPlayerAccentMatchesMozzInLightAndDarkAppearance() {
        let cases: [(UIUserInterfaceStyle, [CGFloat])] = [
            (.light, [28 / 255, 28 / 255, 30 / 255]),
            (.dark, [242 / 255, 242 / 255, 242 / 255])
        ]
        for (style, expected) in cases {
            let color = UIColor(Color.musicPlayerAccent).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            var red: CGFloat = 0
            var green: CGFloat = 0
            var blue: CGFloat = 0
            var alpha: CGFloat = 0
            XCTAssertTrue(color.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
            XCTAssertEqual(red, expected[0], accuracy: 0.001)
            XCTAssertEqual(green, expected[1], accuracy: 0.001)
            XCTAssertEqual(blue, expected[2], accuracy: 0.001)
        }
    }

    func testMobileNavigationOnlyIncludesMusicWhenEnabled() {
        let music = NavigationLibraryLayout.musicKey
        XCTAssertFalse(NavigationDestinationDefaults.iOS(visibleLibraries: []).contains(music))
        let enabled = NavigationDestinationDefaults.iOS(visibleLibraries: [], hasMusic: true)
        XCTAssertTrue(enabled.contains(music))
        XCTAssertFalse(NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys(available: enabled).contains(music))
        XCTAssertFalse(AppReleaseChannel.production.isBeta)
        XCTAssertTrue(AppReleaseChannel.testflight.isBeta)
        XCTAssertTrue(AppReleaseChannel.debug.isBeta)
    }

    func testFeedbackRollbackSerializationAndScopeInvalidation() async throws {
        let http = MusicFeedbackHTTP()
        let session = MusicPlayerSession()
        defer { session.stop() }
        let user = UserSession(
            server: MediaServer(id: "server", name: "Music", baseURL: URL(string: "https://music.invalid")!, provider: .plex),
            userID: "user", userName: "Listener", deviceID: "device", accessToken: "fixture-token"
        )
        let provider = PlexProvider(session: user, http: http)
        let account = ResolvedAccount(account: Account(id: "account", from: user), provider: provider)
        session.configure(accounts: [account], authorizationID: "first", isAuthorized: { true })
        let track = FeatureMusic.Track(source: CoreModels.MusicTrack(id: "song", title: "Song", sourceAccountID: "account"))
        session.playback.feedback[track.id] = .rating(2)
        await http.setFailure(true)
        let failed = await session.environment.setRating(4, track: track)
        XCTAssertFalse(failed)
        XCTAssertEqual(session.playback.feedback[track.id], .rating(2))
        XCTAssertNotNil(session.toasts.message)
        await http.setFailure(false)
        let first = Task { await session.environment.setRating(3, track: track) }
        let second = Task { await session.environment.setRating(4.5, track: track) }
        let firstSaved = await first.value
        let secondSaved = await second.value
        XCTAssertTrue(firstSaved)
        XCTAssertTrue(secondSaved)
        XCTAssertEqual(session.playback.feedback[track.id], .rating(4.5))
        let writes = await http.ratings
        XCTAssertEqual(writes, ["8.0", "6.0", "9.0"])
        session.configure(accounts: [], authorizationID: "second", isAuthorized: { false })
        XCTAssertTrue(session.playback.feedback.isEmpty)
        let rejected = await session.environment.setRating(5, track: track)
        XCTAssertFalse(rejected)
        let after = await http.ratings
        XCTAssertEqual(after, writes)
    }

    func testAlbumAndArtistNavigationPreservesAccountIdentity() {
        let source = CoreModels.MusicTrack(
            id: "song", title: "Song", albumTitle: "Album", albumID: "album",
            artistName: "Artist", artistID: "artist", sourceAccountID: "account"
        )
        XCTAssertTrue(TrackNavigationButtons.canNavigate(.init(source: source)))
        XCTAssertEqual(source.linkedAlbum?.sourceAccountID, "account")
        XCTAssertEqual(source.linkedArtist?.sourceAccountID, "account")
        var missingLinks = source
        missingLinks.albumID = " "
        missingLinks.artistID = ""
        XCTAssertFalse(TrackNavigationButtons.canNavigate(.init(source: missingLinks)))
        missingLinks.artistID = "artist"
        XCTAssertNil(missingLinks.linkedAlbum)
        XCTAssertTrue(TrackNavigationButtons.canNavigate(.init(source: missingLinks)))
        var noAccount = source
        noAccount.sourceAccountID = nil
        XCTAssertFalse(TrackNavigationButtons.canNavigate(.init(source: noAccount)))
        let navigation = MusicNavigation()
        navigation.open(.album(MusicAlbum(id: "album", title: "Album", sourceAccountID: "account")))
        XCTAssertEqual(navigation.path, [.album(MusicAlbum(id: "album", title: "Album", sourceAccountID: "account"))])
        navigation.reset()
        XCTAssertTrue(navigation.path.isEmpty)
    }

    func testFeedbackCompletionCannotRepopulateAnInvalidatedProfile() async {
        let http = MusicFeedbackHTTP()
        await http.holdNextWrite()
        let session = MusicPlayerSession()
        defer { session.stop() }
        let user = UserSession(
            server: MediaServer(id: "server", name: "Music", baseURL: URL(string: "https://music.invalid")!, provider: .plex),
            userID: "user", userName: "Listener", deviceID: "device", accessToken: "fixture-token"
        )
        let provider = PlexProvider(session: user, http: http)
        session.configure(
            accounts: [ResolvedAccount(account: Account(id: "account", from: user), provider: provider)],
            authorizationID: "first", isAuthorized: { true }
        )
        let track = FeatureMusic.Track(source: CoreModels.MusicTrack(id: "song", title: "Song", sourceAccountID: "account"))
        let write = Task { await session.environment.setRating(4, track: track) }
        await http.waitUntilHeld()
        session.configure(accounts: [], authorizationID: "second", isAuthorized: { false })
        await http.releaseWrite()
        let saved = await write.value
        XCTAssertFalse(saved)
        XCTAssertTrue(session.playback.feedback.isEmpty)
        XCTAssertNil(session.toasts.message)
    }

    func testMountedPlayerExpandsCollapsesAndChangesTracks() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let player = MusicPlayerSession()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer {
            player.stop()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            try? FileManager.default.removeItem(at: file)
        }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 441_000))
        buffer.frameLength = 441_000
        let samples = try XCTUnwrap(buffer.floatChannelData)
        samples[0].initialize(repeating: 0, count: Int(buffer.frameLength))
        do {
            let audio = try AVAudioFile(forWriting: file, settings: format.settings)
            try audio.write(from: buffer)
        }
        player.controller.play(
            tracks: [
                CoreModels.MusicTrack(id: "one", title: "The First Song", albumTitle: "Evening Light", albumID: "album", artistName: "Test Artist", artistID: "artist", duration: 10, sourceAccountID: "fixture"),
                CoreModels.MusicTrack(id: "two", title: "Another Song", albumTitle: "Evening Light", albumID: "album", artistName: "Test Artist", artistID: "artist", duration: 10, sourceAccountID: "fixture"),
                CoreModels.MusicTrack(id: "unavailable", title: "Unavailable", duration: 10)
            ],
            startIndex: 0,
            resolveStreamURL: { track in
                if track.id == "unavailable" {
                    return nil
                }
                return .init(url: file)
            }
        )
        let host = UIHostingController(rootView:
            ZStack {
                Color(uiColor: .systemBackground).ignoresSafeArea()
                MusicPlayerOverlay(session: player, hasBottomBar: false)
            }
            .tint(.blue)
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(500))
        attach(window, name: "Music mini player")
        player.isPresented = true
        try await Task.sleep(for: .milliseconds(900))
        let expanded = attach(window, name: "Music expanded player")
        XCTAssertLessThan(try brightBluePixelCount(in: expanded), 10, "Player menus must not inherit the host's blue tint")
        XCTAssertTrue(player.isPresented)
        player.controller.pause()
        await player.controller.seek(to: 2)
        XCTAssertEqual(player.controller.currentTime, 2, accuracy: 0.1)
        XCTAssertFalse(player.controller.isPlaying)
        player.controller.resume()
        let generation = player.controller.transportGeneration
        player.playback.next()
        XCTAssertEqual(player.controller.currentTrack?.id, "two")
        XCTAssertGreaterThan(player.controller.transportGeneration, generation)
        player.isPresented = false
        try await Task.sleep(for: .milliseconds(900))
        attach(window, name: "Music collapsed after skip")
        player.isPresented = true
        player.isPresented = false
        player.isPresented = true
        try await Task.sleep(for: .milliseconds(900))
        attach(window, name: "Music reopened player")
        XCTAssertTrue(player.isPresented)
        XCTAssertGreaterThan(host.view.bounds.width, 0)
        player.controller.next()
        let deadline = Date().addingTimeInterval(2)
        while !player.controller.playbackFailed && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(player.controller.playbackFailed)
        XCTAssertFalse(player.controller.isPlaying)
        XCTAssertFalse(player.controller.isBuffering)
    }

    func testDockClearsOnlyAnActualBottomTabBarAcrossWindowSizes() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let player = MusicPlayerSession()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer {
            player.stop()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            try? FileManager.default.removeItem(at: file)
        }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2_646_000))
        buffer.frameLength = buffer.frameCapacity
        try XCTUnwrap(buffer.floatChannelData)[0].initialize(repeating: 0, count: Int(buffer.frameLength))
        do {
            let audio = try AVAudioFile(forWriting: file, settings: format.settings)
            try audio.write(from: buffer)
        }
        player.controller.play(
            tracks: (0..<3).map {
                CoreModels.MusicTrack(id: "dock-\($0)", title: "Dock probe", artistName: "Artist", duration: 60)
            },
            startIndex: 1, resolveStreamURL: { _ in .init(url: file) }
        )
        player.controller.pause()
        var reportedBottomBar: Bool?
        let host = UIHostingController(rootView: MusicDockNavigationFixture(
            player: player, onBottomBarChange: { reportedBottomBar = $0 }
        ))
        host.overrideUserInterfaceStyle = .light
        window.rootViewController = host
        for width in [834.0, 430.0, 834.0] {
            window.frame = CGRect(x: 0, y: 0, width: width, height: 1_194)
            host.traitOverrides.horizontalSizeClass = width > 600 ? .regular : .compact
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(700))
            window.layoutIfNeeded()
            let tabs = try XCTUnwrap(tabController(in: host))
            let nativeBarFrame = tabs.tabBar.convert(tabs.tabBar.bounds, to: tabs.view)
            let expectedBottom = !tabs.isTabBarHidden && !tabs.tabBar.isHidden
                && tabs.tabBar.alpha > 0 && tabs.tabBar.window != nil
                && nativeBarFrame.height > 0 && nativeBarFrame.minY >= tabs.view.bounds.midY
                && nativeBarFrame.intersects(tabs.view.bounds)
            let deadline = Date().addingTimeInterval(3)
            while reportedBottomBar != expectedBottom && Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(reportedBottomBar, expectedBottom,
                           "Native bar \(tabs.tabBar.frame), hidden \(tabs.tabBar.isHidden), alpha \(tabs.tabBar.alpha), attached \(tabs.tabBar.window != nil), traits \(tabs.traitCollection.horizontalSizeClass.rawValue), width \(width)")
            XCTAssertEqual(host.view.bounds.width, width, accuracy: 1)
            let image = attach(window, name: "Music dock \(Int(width)) bottom bar \(expectedBottom)")
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
            let title = try XCTUnwrap(request.results?.first {
                $0.topCandidates(1).first?.string == "Dock probe"
            })
            let distanceFromBottom = title.boundingBox.minY * image.size.height
            if expectedBottom {
                XCTAssertGreaterThan(distanceFromBottom, 100, "The dock must still clear phone/compact navigation")
                XCTAssertLessThan(distanceFromBottom, 170)
            } else {
                XCTAssertGreaterThan(distanceFromBottom, 30)
                XCTAssertLessThan(distanceFromBottom, 90, "No extra tab-bar height below the iPad dock")
            }
            XCTAssertFalse(tabs.isTabBarHidden, "Measure top-vs-bottom placement, not a deliberately hidden bar")
            for playing in [false, true] {
                if playing { player.controller.resume() } else { player.controller.pause() }
                let readyDeadline = Date().addingTimeInterval(5)
                while player.playback.snapshot.status != (playing ? .playing : .paused), Date() < readyDeadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                try await Task.sleep(for: .milliseconds(600))
                XCTAssertEqual(player.playback.snapshot.status, playing ? .playing : .paused)
                let controls = attach(window, name: "Dock controls \(Int(width)) playing \(playing)")
                let wide = width > 600
                let dockWidth = min(width - 44, 640)
                let lastControlX = (width + dockWidth) / 2 - 12 - 15
                let centerY = controls.size.height - 22 - (expectedBottom ? 71 : 0) - 28
                let playX = lastControlX - (wide ? 80 : 40)
                let playHeight = try dockGlyphHeight(in: controls, center: CGPoint(x: playX, y: centerY))
                if wide {
                    for offset in [0.0, 40.0, 120.0, 160.0] {
                        let secondaryHeight = try dockGlyphHeight(
                            in: controls, center: CGPoint(x: lastControlX - offset, y: centerY)
                        )
                        XCTAssertGreaterThan(playHeight, secondaryHeight * 1.15,
                                             "Both play and pause must be visibly larger than the other wide-dock controls")
                    }
                    XCTAssertGreaterThan(playHeight, 19)
                    XCTAssertLessThan(playHeight, 25)
                } else {
                    XCTAssertEqual(playHeight, playing ? 30 * 16 / 24 : 30 * 18 / 24, accuracy: 1.5,
                                   "Compact dock play/pause must use the same prominent size as the wide dock")
                    let nextHeight = try dockGlyphHeight(
                        in: controls, center: CGPoint(x: lastControlX, y: centerY)
                    )
                    XCTAssertGreaterThan(playHeight, nextHeight * 1.15,
                                         "Both play and pause must be visibly larger than the compact dock's next control")
                }
            }
        }
    }

    func testDockGlassFollowsAppAppearanceInsteadOfPlayerPreference() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let player = MusicPlayerSession()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer {
            player.stop()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            try? FileManager.default.removeItem(at: file)
        }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 441_000))
        buffer.frameLength = buffer.frameCapacity
        try XCTUnwrap(buffer.floatChannelData)[0].initialize(repeating: 0, count: Int(buffer.frameLength))
        do {
            let audio = try AVAudioFile(forWriting: file, settings: format.settings)
            try audio.write(from: buffer)
        }
        player.controller.play(
            tracks: [CoreModels.MusicTrack(id: "glass", title: "Dock probe", artistName: "Artist", duration: 10)],
            startIndex: 0, resolveStreamURL: { _ in .init(url: file) }
        )
        player.controller.pause()
        window.frame = CGRect(x: 0, y: 0, width: 430, height: 932)
        for dark in [false, true] {
            var bottomBar = false
            let host = UIHostingController(rootView: MusicDockNavigationFixture(
                player: player, onBottomBarChange: { bottomBar = $0 }, dark: dark
            ))
            host.traitOverrides.horizontalSizeClass = .compact
            host.overrideUserInterfaceStyle = dark ? .dark : .light
            window.rootViewController = host
            window.makeKeyAndVisible()
            var reference: [UInt8]?
            for appearance: MusicPlayerAppearance in [.matchTheme, .dark, .pureBlack, .light] {
                host.rootView = MusicDockNavigationFixture(
                    player: player, onBottomBarChange: { bottomBar = $0 },
                    appearance: appearance, dark: dark
                )
                try await Task.sleep(for: .milliseconds(700))
                let image = attach(window, name: "Dock glass \(dark ? "dark" : "light") player \(appearance.rawValue)")
                let centerY = image.size.height - 22 - (bottomBar ? 71 : 0) - 28
                let background = try pixel(in: image, at: CGPoint(x: image.size.width / 2, y: centerY))
                if let reference {
                    for channel in 0..<3 {
                        XCTAssertEqual(Double(background[channel]), Double(reference[channel]), accuracy: 10,
                                       "The expanded-player preference must not recolor the collapsed native glass: dark \(dark), player \(appearance)")
                    }
                } else {
                    reference = background
                }
                if !dark {
                    XCTAssertGreaterThan(background.prefix(3).min() ?? 0, 210, "Light dock glass must not use a dark scrim")
                    let lastControlX = image.size.width - 22 - 12 - 15
                    XCTAssertEqual(try dockGlyphHeight(in: image, center: CGPoint(x: lastControlX - 40, y: centerY)),
                                   22.5, accuracy: 1.5, "Light glass needs a dark, readable play glyph")
                }
                if bottomBar {
                    let native = try pixel(in: image, at: CGPoint(x: image.size.width / 2, y: image.size.height - 53.5))
                    for channel in 0..<3 {
                        XCTAssertEqual(Double(background[channel]), Double(native[channel]), accuracy: 40,
                                       "Dock and native tab-bar glass must have comparable tone on the same plain background")
                    }
                }
            }
        }
    }

    func testWidePlayerAlignsArtworkAndControlsAcrossWindowSizes() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let player = MusicPlayerSession()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer {
            player.stop()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            try? FileManager.default.removeItem(at: file)
        }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2_646_000))
        buffer.frameLength = buffer.frameCapacity
        try XCTUnwrap(buffer.floatChannelData)[0].initialize(repeating: 0, count: Int(buffer.frameLength))
        do {
            let audio = try AVAudioFile(forWriting: file, settings: format.settings)
            try audio.write(from: buffer)
        }
        player.controller.play(
            tracks: [CoreModels.MusicTrack(id: "spacing", title: "Portrait spacing", artistName: "Test Artist", duration: 60)],
            startIndex: 0, resolveStreamURL: { _ in .init(url: file) }
        )
        let host = UIHostingController(rootView:
            MusicPlayerOverlay(session: player, hasBottomBar: false, appearance: .dark)
        )
        host.traitOverrides.horizontalSizeClass = .regular
        for size in [CGSize(width: 834, height: 1194), CGSize(width: 1024, height: 1366),
                     CGSize(width: 1194, height: 834), CGSize(width: 1376, height: 960),
                     CGSize(width: 834, height: 1194)] {
            window.frame = CGRect(origin: .zero, size: size)
            window.rootViewController = host
            window.makeKeyAndVisible()
            if !player.isPresented {
                try await Task.sleep(for: .milliseconds(500))
                player.isPresented = true
            }
            try await Task.sleep(for: .seconds(2))
            let image = attach(window, name: "Music player \(Int(size.width))x\(Int(size.height))")
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
            let title = try XCTUnwrap(request.results?.first {
                $0.topCandidates(1).first?.string == "Portrait spacing"
            })
            let titleBottom = (1 - title.boundingBox.minY) * size.height
            let centerX = size.width / 4
            func artworkRange(in frame: UIImage) throws -> ClosedRange<CGFloat> {
                try playerInkRange(
                    in: frame, x: centerX - 80, width: 1, range: 20..<titleBottom - 20,
                    matches: { red, _, blue in red >= 39 && red < 60 && blue < 65 }
                )
            }
            let artwork = try artworkRange(in: image)
            // The lossless badge sits between the timeline and pause glyph.
            let transport = try playerInkRange(
                in: image, x: centerX - 20, width: 40, range: titleBottom + 105..<size.height - 60,
                matches: { red, green, blue in red > 220 && green > 220 && blue > 220 }
            )
            let side = artwork.upperBound - artwork.lowerBound
            let leading = centerX - side / 2
            XCTAssertGreaterThan(side, 200)
            // Vision pads the recognized word differently at each window size.
            // Measure the first letter's visible stem on the artwork keyline.
            let stem = try playerInkRange(
                in: image, x: leading, width: 5, range: titleBottom - 22..<titleBottom + 3,
                matches: { red, _, _ in red > 190 }
            )
            XCTAssertGreaterThan(stem.upperBound - stem.lowerBound, 10)
            let scrubber = try playerInkRange(
                in: image, x: centerX - 80, width: 1, range: titleBottom + 35..<titleBottom + 68,
                matches: { red, _, _ in red > 39 }
            )
            let barY = (scrubber.lowerBound + scrubber.upperBound) / 2
            func checkScrubberEdges(in frame: UIImage) throws {
                for edge in [leading, leading + side] {
                    let inset: CGFloat = edge < centerX ? 3 : -3
                    XCTAssertGreaterThan(try pixel(in: frame, at: .init(x: edge + inset, y: barY))[0], 39)
                    XCTAssertLessThan(try pixel(in: frame, at: .init(x: edge - inset, y: barY))[0], 39)
                }
            }
            try checkScrubberEdges(in: image)
            XCTAssertEqual(transport.upperBound - transport.lowerBound, 40, accuracy: 3)
            let grabber = try playerInkRange(
                in: image, x: size.width / 2, width: 1, range: 8..<70,
                matches: { red, _, _ in red > 100 }
            )
            func routePicker(in view: UIView) -> AVRoutePickerView? {
                if let picker = view as? AVRoutePickerView { return picker }
                for child in view.subviews {
                    if let picker = routePicker(in: child) { return picker }
                }
                return nil
            }
            let picker = try XCTUnwrap(routePicker(in: window))
            let route = picker.convert(picker.bounds, to: window)
            XCTAssertGreaterThanOrEqual(route.width, 44)
            XCTAssertGreaterThanOrEqual(route.height, 44)
            XCTAssertEqual(route.midX, 54, accuracy: 2)
            XCTAssertGreaterThan(route.midY, size.height - 100)
            let grabberY = (grabber.lowerBound + grabber.upperBound) / 2
            let groupCenter = (artwork.lowerBound + transport.upperBound) / 2
            let availableCenter = (grabberY + route.midY) / 2
            XCTAssertEqual(availableCenter - groupCenter, size.height > size.width ? 0 : 8, accuracy: 3,
                           "Keep the group centered in portrait and slightly higher in landscape")
            if size.height > size.width {
                XCTAssertLessThan(transport.lowerBound - titleBottom, 190,
                                  "Portrait transport must stay near metadata, not split the remaining height")
            } else {
                XCTAssertGreaterThan(side, size.width > 1200 ? 530 : 420, "Use the available space above the transport")
                player.controller.pause()
                try await Task.sleep(for: .milliseconds(600))
                let paused = attach(window, name: "Music player paused in landscape")
                let pausedArt = try artworkRange(in: paused)
                XCTAssertLessThan(pausedArt.upperBound - pausedArt.lowerBound, side)
                try checkScrubberEdges(in: paused)
                player.controller.resume()
            }
        }
    }

    private func playerInkRange(
        in image: UIImage, x: CGFloat, width: CGFloat, range: Range<CGFloat>,
        matches: (UInt8, UInt8, UInt8) -> Bool
    ) throws -> ClosedRange<CGFloat> {
        let source = try XCTUnwrap(image.cgImage)
        let rect = CGRect(x: x * image.scale, y: range.lowerBound * image.scale,
                          width: width * image.scale,
                          height: (range.upperBound - range.lowerBound) * image.scale).integral
        let crop = try XCTUnwrap(source.cropping(to: rect))
        var bytes = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        try bytes.withUnsafeMutableBytes { pixels in
            let context = try XCTUnwrap(CGContext(
                data: pixels.baseAddress, width: crop.width, height: crop.height,
                bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        }
        let rows = (0..<crop.height).filter { row in
            (0..<crop.width).contains { column in
                let offset = (row * crop.width + column) * 4
                return matches(bytes[offset], bytes[offset + 1], bytes[offset + 2])
            }
        }
        let first = try XCTUnwrap(rows.first, "Expected visible player content")
        let last = try XCTUnwrap(rows.last)
        return (rect.minY + CGFloat(first)) / image.scale...(rect.minY + CGFloat(last + 1)) / image.scale
    }

    private func pixel(in image: UIImage, at point: CGPoint) throws -> [UInt8] {
        let source = try XCTUnwrap(image.cgImage)
        let crop = try XCTUnwrap(source.cropping(to: CGRect(
            x: point.x * image.scale, y: point.y * image.scale, width: 1, height: 1
        )))
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return rgba
    }

    private func dockGlyphHeight(in image: UIImage, center: CGPoint) throws -> CGFloat {
        let source = try XCTUnwrap(image.cgImage)
        let scale = image.scale
        let rect = CGRect(x: (center.x - 15) * scale, y: (center.y - 15) * scale,
                          width: 30 * scale, height: 30 * scale).integral
        let glyph = try XCTUnwrap(source.cropping(to: rect))
        var bytes = [UInt8](repeating: 0, count: glyph.width * glyph.height * 4)
        return try bytes.withUnsafeMutableBytes { pixels in
            let context = try XCTUnwrap(CGContext(
                data: pixels.baseAddress, width: glyph.width, height: glyph.height,
                bitsPerComponent: 8, bytesPerRow: glyph.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(glyph, in: CGRect(x: 0, y: 0, width: glyph.width, height: glyph.height))
            let inkRows = (0..<glyph.height).filter { row in
                (0..<glyph.width).contains { column in
                    let offset = (row * glyph.width + column) * 4
                    return max(pixels[offset], pixels[offset + 1], pixels[offset + 2]) < 190
                }
            }
            let first = try XCTUnwrap(inkRows.first, "Expected visible dock glyph at \(center)")
            let last = try XCTUnwrap(inkRows.last)
            return CGFloat(last - first + 1) / scale
        }
    }

    private func tabController(in controller: UIViewController) -> UITabBarController? {
        if let tabs = controller as? UITabBarController { return tabs }
        return controller.children.lazy.compactMap { self.tabController(in: $0) }.first
    }

    private func brightBluePixelCount(in image: UIImage) throws -> Int {
        let source = try XCTUnwrap(image.cgImage)
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = [UInt8](repeating: 0, count: source.width * source.height * 4)
        return try bytes.withUnsafeMutableBytes { pixels in
            let context = try XCTUnwrap(CGContext(
                data: pixels.baseAddress, width: source.width, height: source.height,
                bitsPerComponent: 8, bytesPerRow: source.width * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
            var count = 0
            for offset in stride(from: 0, to: pixels.count, by: 4) {
                if pixels[offset] < 80, pixels[offset + 1] > 90, pixels[offset + 2] > 210 {
                    count += 1
                }
            }
            return count
        }
    }

    @discardableResult
    private func attach(_ window: UIWindow, name: String) -> UIImage {
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        return image
    }
}

private struct MusicDockNavigationFixture: View {
    let player: MusicPlayerSession
    let onBottomBarChange: (Bool) -> Void
    var appearance: MusicPlayerAppearance = .matchTheme
    var dark = false
    @State private var hasBottomBar = false

    var body: some View {
        TabView {
            Tab("Music", systemImage: "music.note") {
                NavigationStack { Text("Library content").navigationTitle("Music") }
            }
            Tab("Library", systemImage: "square.stack") { Text("Library") }
        }
        .tabViewStyle(.sidebarAdaptable)
        .background {
            PlozziOSSettingsTabAction(
                tabIndex: nil, action: {},
                onBottomBarVisibilityChange: {
                    hasBottomBar = $0
                    onBottomBarChange($0)
                }
            )
            .frame(width: 0, height: 0)
        }
        .overlay {
            MusicPlayerOverlay(session: player, hasBottomBar: hasBottomBar, appearance: appearance)
        }
        .environment(\.themePalette, dark ? .dark : .light)
        .environment(\.colorScheme, dark ? .dark : .light)
    }
}

private actor MusicFeedbackHTTP: HTTPClient {
    var ratings: [String] = []
    private var fail = false
    private var shouldHold = false
    private var heldWrite: CheckedContinuation<Void, Never>?
    private var holdObserver: CheckedContinuation<Void, Never>?
    func setFailure(_ value: Bool) { fail = value }
    func holdNextWrite() { shouldHold = true }
    func waitUntilHeld() async {
        if heldWrite != nil { return }
        await withCheckedContinuation { holdObserver = $0 }
    }
    func releaseWrite() {
        heldWrite?.resume()
        heldWrite = nil
    }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        guard endpoint.path == "/:/rate" else { throw AppError.notFound }
        ratings.append(endpoint.queryItems.first { $0.name == "rating" }?.value ?? "")
        if shouldHold {
            shouldHold = false
            await withCheckedContinuation {
                heldWrite = $0
                holdObserver?.resume()
                holdObserver = nil
            }
        }
        if fail { throw AppError.serverUnreachable }
        return (Data(), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
#endif

import AVFoundation
import CoreModels
import CoreUI
@testable import FeatureMusic
import MediaPlayer
#if os(tvOS)
import SwiftUI
#endif
import UIKit
import XCTest

@MainActor
final class FLACMusicPlaybackHostedTests: XCTestCase {
    override func setUp() async throws {
        try await waitUntil("Playback host must be active", timeout: 30) {
            UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive }
        }
    }

    #if os(tvOS)
    func testSpeakerTestReleasesMusicTransportAndPreservesQueueForExplicitResume() async throws {
        let url = try fixture("music-flac-16-44100")
        let publisher = SilentPublisher()
        let controller = AudioPlaybackController(nowPlayingPublisher: publisher)
        defer { controller.stop() }
        let tracks = ["one", "two"].map { MusicTrack(id: $0, title: $0) }
        controller.play(tracks: tracks, startIndex: 0, resolveStreamURL: { _ in .init(url: url) })
        try await waitUntil("Music must be advancing before the test") {
            self.hasStarted(publisher, trackID: "music-flac-16-44100")
        }
        let player = try XCTUnwrap(publisher.player)
        let item = try XCTUnwrap(player.currentItem)
        XCTAssertTrue(player.isMuted)
        controller.suspendForSpeakerTest()
        XCTAssertFalse(publisher.isActive)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(player.rate, 0)
        XCTAssertEqual(controller.queue.map(\.id), ["one", "two"])
        let pausedAt = player.currentTime().seconds
        controller.resume()
        try await waitUntil("Explicit resume must reclaim the same song") {
            publisher.isActive && player.currentTime().seconds > pausedAt
        }
        XCTAssertTrue(player.currentItem === item)
    }

    func testRetainedMusicAndSearchCannotReopenNowPlayingOnAlbumReturn() async throws {
        struct OfflineResolver: AuthenticatedHTTPResourceResolving {
            func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL { throw AppError.notFound }
        }

        let url = try fixture("music-flac-16-44100")
        let publisher = SilentPublisher()
        let controller = AudioPlaybackController(nowPlayingPublisher: publisher)
        let navigation = MusicNavigation()
        let chrome = NavigationChromeModel()
        let settings = MusicPlayerSettingsModel()
        let context = MusicContext(accounts: [])
        let album = MusicRoute.album(MusicAlbum(id: "record", title: ""))
        let search = MusicSearchSelection(route: album, scope: context.landingCacheKey)
        let cover = MusicCoverProbe()
        let browserPresentation = Binding(get: { cover.isPresented }, set: { value in
            if value { XCTFail("A retained browser replayed a playback start") }
            cover.isPresented = value
        })
        // The native sidebar can retain both stacks. Neither owns an app-wide
        // start, even when one of its album pages comes back into view.
        let root = ZStack {
            NavigationStack {
                MusicSearchDestination(selection: search, context: context, controller: controller,
                                       authenticatedHTTPResolver: OfflineResolver(), showNowPlaying: browserPresentation)
                    .onAppear { cover.searchMounted = true }
            }
            MusicTabView(accounts: [], profileID: UUID().uuidString, controller: controller,
                         authenticatedHTTPResolver: OfflineResolver(), musicPlayer: settings,
                         showNowPlaying: browserPresentation, navigation: navigation)
                .environment(chrome)
        }
        .plozzFullScreenCover(isPresented: Bindable(cover).isPresented) {
            NowPlayingView(controller: controller, musicPlayer: settings)
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: root)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            controller.stop()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await waitUntil("Both music browsers must be mounted") { cover.searchMounted }
        navigation.open(album)
        try await waitUntil("Album must be pushed") { chrome.stackDepth == 1 }

        controller.play(tracks: [MusicTrack(id: "song", title: "")], startIndex: 0,
                        resolveStreamURL: { _ in .init(url: url) })
        try await waitUntil("Playback must advance without a browser requesting presentation") {
            self.hasStarted(publisher, trackID: "music-flac-16-44100")
        }
        XCTAssertFalse(cover.isPresented)
        let player = try XCTUnwrap(publisher.player)
        XCTAssertTrue(player.isMuted)
        let item = try XCTUnwrap(player.currentItem)
        cover.isPresented = true
        try await waitUntil("The player must open over the album") {
            host.presentedViewController?.isBeingPresented == false
        }
        let elapsed = player.currentTime().seconds
        cover.isPresented = false
        try await waitUntil("Closing Now Playing must reveal the album") { host.presentedViewController == nil }
        XCTAssertEqual(navigation.path, [album])
        XCTAssertEqual(navigation.path.popLast(), album)
        try await waitUntil("One pop must reveal the origin while the same song continues") {
            chrome.stackDepth == 0 && player.currentTime().seconds > elapsed
        }
        XCTAssertTrue(player.currentItem === item)
        XCTAssertFalse(cover.isPresented)
        cover.isPresented = true
        try await waitUntil("Explicitly reopening the player must still work") {
            host.presentedViewController?.isBeingPresented == false
        }
        XCTAssertTrue(player.currentItem === item)
        cover.isPresented = false
        try await waitUntil("The reopened player must close") { host.presentedViewController == nil }
    }

    @MainActor @Observable
    final class MusicCoverProbe {
        var searchMounted = false
        var isPresented = false
    }
    #endif

    func testLocalFLACStartsWithRealPlaybackProgress() async throws {
        for name in ["music-flac-16-44100", "music-flac-24-96000", "music-flac-51-24-96000"] {
            let url = try fixture(name)
            let audio = try AVAudioFile(forReading: url)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(
                pcmFormat: audio.processingFormat, frameCapacity: 4096
            ))
            try audio.read(into: buffer)
            let samples = try XCTUnwrap(buffer.floatChannelData)
            let channels: UInt32 = name.contains("-51-") ? 6 : 2
            XCTAssertEqual(buffer.format.channelCount, channels)
            for channel in 0..<Int(buffer.format.channelCount) {
                XCTAssertGreaterThan((0..<Int(buffer.frameLength)).map { abs(samples[channel][$0]) }.max() ?? 0, 0.01)
            }

            let publisher = SilentPublisher()
            let controller = AudioPlaybackController(nowPlayingPublisher: publisher)
            defer { controller.stop() }
            controller.play(
                tracks: [MusicTrack(id: name, title: name)], startIndex: 0,
                resolveStreamURL: { _ in .init(url: url) }
            )
            try await waitUntil("Local FLAC must advance: \(name)") {
                self.hasStarted(publisher, trackID: name)
            }
            try await assertFLAC(publisher, sampleRate: audio.fileFormat.sampleRate, channels: channels)
            try await waitUntil("Local FLAC duration must load") { controller.duration > 0 }
            XCTAssertEqual(controller.duration, 8, accuracy: 0.1)
            try await waitUntil("The player must identify the delivered FLAC without server hints") {
                controller.currentQuality?.isLossless == true && controller.currentQuality?.channels == Int(channels)
            }
            XCTAssertEqual(controller.currentQuality?.detectedFormat, .lossless)
        }
    }

    func testLateArrivingMultichannelEAC3IsNotAtmos() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "music-eac3-51", withExtension: "m4a", subdirectory: "Fixtures"
        ))
        let size = try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let ready = ContinuousClock.now + .seconds(6)
        let server = try IPTVTestHTTPServer { request in
            var response = IPTVTestHTTPServer.Response.rangedFile(url, size: size, type: "audio/mp4", request: request)
            response.delay = max(.zero, ContinuousClock.now.duration(to: ready))
            return response
        }
        let base = try await server.start()
        addTeardownBlock { await server.stop() }
        let publisher = SilentPublisher()
        let controller = AudioPlaybackController(nowPlayingPublisher: publisher)
        defer { controller.stop() }
        controller.play(tracks: [MusicTrack(id: "music-eac3-51", title: "Surround")], startIndex: 0,
                        resolveStreamURL: { _ in .init(url: base.appendingPathComponent(url.lastPathComponent)) })
        try await waitUntil("Plain E-AC-3 must play and identify its six channels") {
            self.hasStarted(publisher, trackID: "music-eac3-51") && controller.currentQuality?.channels == 6
        }
        XCTAssertEqual(controller.currentQuality?.detectedFormat, .codec("E-AC-3"))
    }

    func testMultichannelFLACToSpatialMusicAndServerFallback() async throws {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "live-boost-joc", withExtension: "mp4"))
        let asset = AVURLAsset(url: source)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let composition = AVMutableComposition()
        let audio = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        try audio.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(seconds: 8, preferredTimescale: 48_000)),
                                  of: XCTUnwrap(audioTracks.first), at: .zero)
        let exporter = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        let spatial = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: spatial) }
        try await exporter.export(to: spatial, as: .mp4)

        let flac = try fixture("music-flac-51-24-96000")
        let aac = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "song-performance", withExtension: "m4a", subdirectory: "Fixtures"
        ))
        let files = try [flac, spatial, aac].map { ($0, try XCTUnwrap($0.resourceValues(forKeys: [.fileSizeKey]).fileSize)) }
        let server = try IPTVTestHTTPServer { request in
            let index = request.contains("/spatial/") ? 1 : request.contains("/fallback/") ? 2 : 0
            let (file, size) = files[index]
            return .rangedFile(file, size: size, type: index == 0 ? "audio/flac" : "audio/mp4", request: request)
        }
        let base = try await server.start()
        addTeardownBlock { await server.stop() }
        let publisher = SilentPublisher()
        let controller = AudioPlaybackController(nowPlayingPublisher: publisher)
        defer { controller.stop() }
        let tracks = ["surround", "spatial", "fallback"].map { MusicTrack(id: $0, title: $0) }
        controller.play(tracks: tracks, startIndex: 0, resolveStreamURL: { track in
            .init(url: base.appendingPathComponent("Audio/\(track.id)/universal"),
                  quality: track.id == "spatial"
                    ? .init(isDirectPlay: false, transcodeCodec: "aac")
                    : .init(isDirectPlay: true, codec: "flac", channels: 2))
        })
        try await waitUntil("Multichannel FLAC must play") {
            self.hasStarted(publisher, trackID: "surround") && controller.currentQuality?.channels == 6
        }
        try await assertFLAC(publisher, sampleRate: 96_000, channels: 6)
        XCTAssertEqual(controller.currentQuality?.detectedFormat, .lossless)
        XCTAssertTrue(AVAudioSession.sharedInstance().supportsMultichannelContent)
        let player = try XCTUnwrap(publisher.player)
        XCTAssertTrue(player.isMuted)
        controller.next()
        XCTAssertNil(controller.currentQuality?.detectedFormat)
        try await waitUntil("The next item must retain its E-AC-3 carrier") {
            self.hasStarted(publisher, trackID: "spatial") && controller.currentQuality?.codec == "eac3"
        }
        let item = try XCTUnwrap(player.currentItem)
        XCTAssertTrue(item.allowedAudioSpatializationFormats.contains(.multichannel))
        let video = try await item.asset.loadTracks(withMediaType: .video)
        XCTAssertTrue(video.isEmpty)
        let tracksOnItem = try await item.asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(tracksOnItem.first)
        let descriptions = try await track.load(.formatDescriptions)
        let description = try XCTUnwrap(descriptions.first)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(description), kAudioFormatEnhancedAC3)
        XCTAssertEqual(description.audioStreamBasicDescription?.mChannelsPerFrame, 6)
        XCTAssertTrue(description.audioFormatList.contains { $0.mChannelLayoutTag == kAudioChannelLayoutTag_Atmos_7_1_4 },
                      "E-AC-3 alone does not demonstrate retained object metadata")
        XCTAssertEqual(controller.currentQuality?.sampleRate, 48_000)
        XCTAssertEqual(controller.currentQuality?.isDirectPlay, true)
        XCTAssertNil(controller.currentQuality?.transcodeCodec)
        XCTAssertEqual(controller.currentQuality?.isLossless, false)
        XCTAssertEqual(controller.currentQuality?.detectedFormat, .atmos)
        await controller.seek(to: 6.5)
        try await waitUntil("Seek must land on the spatial item") { player.currentItem === item && player.currentTime().seconds > 6 }
        try await waitUntil("A server AAC fallback must not retain a predicted lossless badge") {
            self.hasStarted(publisher, trackID: "fallback") && controller.currentQuality?.transcodeCodec == "aac"
        }
        XCTAssertEqual(controller.currentQuality?.isLossless, false)
        XCTAssertEqual(controller.currentQuality?.channels, 1)
        XCTAssertEqual(controller.currentQuality?.detectedFormat, .codec("AAC"))
        XCTAssertTrue(publisher.player === player)
    }

    func testHTTPFLACPlaysSeeksPausesAndAdvances() async throws {
        let standard = try Data(contentsOf: fixture("music-flac-16-44100"))
        let highResolution = try Data(contentsOf: fixture("music-flac-24-96000"))
        let server = try IPTVTestHTTPServer { request in
            let target = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let data = target.contains("24-96000") ? highResolution : standard
            let headers = ["Content-Type": "audio/flac", "Accept-Ranges": "bytes"]
            guard let header = request.components(separatedBy: "\r\n").first(where: {
                $0.lowercased().hasPrefix("range: bytes=")
            }) else { return .init(data: data, headers: headers) }
            let bounds = header.dropFirst("range: bytes=".count)
                .split(separator: "-", omittingEmptySubsequences: false)
            guard bounds.count == 2, let first = Int(bounds[0]), first >= 0, first < data.count else {
                return .init(status: 416)
            }
            let last = min(Int(bounds[1]) ?? data.count - 1, data.count - 1)
            guard last >= first else { return .init(status: 416) }
            return .init(
                data: data, status: 206,
                headers: headers.merging(["Content-Range": "bytes \(first)-\(last)/\(data.count)"]) { _, new in new },
                range: first..<(last + 1)
            )
        }
        let base = try await server.start()
        addTeardownBlock { await server.stop() }
        var probe = URLRequest(url: base.appendingPathComponent("16-44100.flac"))
        probe.setValue("bytes=0-3", forHTTPHeaderField: "Range")
        probe.timeoutInterval = 5
        let (signature, response) = try await URLSession.shared.data(for: probe)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(signature, Data("fLaC".utf8))
        for extensionless in [false, true] {
            let publisher = SilentPublisher()
            let controller = AudioPlaybackController(nowPlayingPublisher: publisher)
            defer { controller.stop() }
            let tracks = [
                MusicTrack(id: "16-44100", title: "Standard FLAC"),
                MusicTrack(id: "24-96000", title: "High-resolution FLAC")
            ]
            controller.play(tracks: tracks, startIndex: 0, resolveStreamURL: { track in
                let path = extensionless ? "Audio/\(track.id)/universal" : "\(track.id).flac"
                return .init(url: base.appendingPathComponent(path))
            })
            try await waitUntil("HTTP FLAC must advance; extensionless=\(extensionless)") {
                self.hasStarted(publisher, trackID: tracks[0].id)
            }
            try await assertFLAC(publisher, sampleRate: 44_100)
            try await waitUntil("HTTP FLAC duration must load") { controller.duration > 0 }
            XCTAssertEqual(controller.duration, 8, accuracy: 0.1)
            let player = try XCTUnwrap(publisher.player)
            controller.pause()
            try await Task.sleep(for: .milliseconds(300))
            let paused = player.currentTime().seconds
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(player.currentTime().seconds, paused, accuracy: 0.1)
            XCTAssertEqual(player.timeControlStatus, .paused)
            controller.resume()
            try await waitUntil("FLAC must resume") { player.currentTime().seconds > paused + 0.3 }
            await controller.seek(to: 4)
            try await waitUntil("FLAC must seek") { player.currentTime().seconds > 3.5 }
            controller.next()
            try await waitUntil("Queued high-resolution FLAC must advance") {
                controller.index == 1 && self.hasStarted(publisher, trackID: tracks[1].id)
            }
            try await assertFLAC(publisher, sampleRate: 96_000)
            try await waitUntil("Queued FLAC duration must load") { controller.duration > 0 }
            XCTAssertEqual(controller.duration, 8, accuracy: 0.1)
            controller.play(at: 0)
            try await waitUntil("FLAC must restart after a queue jump") {
                controller.index == 0 && self.hasStarted(publisher, trackID: tracks[0].id)
            }
            try await assertFLAC(publisher, sampleRate: 44_100)
            await controller.seek(to: 6.5)
            try await waitUntil("FLAC must advance naturally at the end of a track") {
                controller.index == 1 && self.hasStarted(publisher, trackID: tracks[1].id)
            }
            try await assertFLAC(publisher, sampleRate: 96_000)
        }
        let bytes = await server.bodyBytesSent
        XCTAssertGreaterThan(bytes, standard.count + highResolution.count)
    }

    #if os(tvOS)
    func testBufferedJumpPreparesOnlyTheReadySelection() async throws {
        let file = try fixture("music-flac-16-44100")
        let size = try XCTUnwrap(file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let server = try IPTVTestHTTPServer { request in
            .rangedFile(file, size: size, type: "audio/flac", request: request)
        }
        let base = try await server.start()
        addTeardownBlock { await server.stop() }
        let publisher = SilentPublisher()
        let tracks = ["first", "queued", "selected"].map { MusicTrack(id: $0, title: $0) }
        var prepared: [AVPlayerItem] = []
        let controller = AudioPlaybackController(nowPlayingPublisher: publisher) { player in
            XCTAssertEqual(player.rate, 0)
            XCTAssertEqual(player.currentItem?.status, .readyToPlay)
            if let item = player.currentItem { prepared.append(item) }
            return false
        }
        defer { controller.stop() }
        controller.play(tracks: tracks, startIndex: 0, resolveStreamURL: {
            .init(url: base.appendingPathComponent("\($0.id).flac"))
        })
        try await waitUntil("First track must advance", timeout: 30) { self.hasStarted(publisher, trackID: tracks[0].id) }
        let player = try XCTUnwrap(publisher.player)
        controller.play(at: 2)
        try await waitUntil("A buffered HTTP jump must play without waiting for the queue timeout", timeout: 5) {
            self.hasStarted(publisher, trackID: tracks[2].id)
        }
        XCTAssertEqual(prepared.count, 1)
        XCTAssertTrue(player.currentItem === prepared.first)
        XCTAssertTrue(publisher.player === player)
    }

    func testRemotePlayDoesNotRestartPlayingMusicOrReviveACancelledResume() async throws {
        let publisher = SilentPublisher()
        let entered = expectation(description: "Paused item entered route preparation")
        var preparations = 0
        var finish: CheckedContinuation<Bool, Never>?
        let controller = AudioPlaybackController(nowPlayingPublisher: publisher) { _ in
            preparations += 1
            guard !Task.isCancelled else { return false }
            return await withCheckedContinuation {
                finish = $0
                entered.fulfill()
            }
        }
        defer { controller.stop(); finish?.resume(returning: false) }
        let url = try fixture("music-flac-16-44100")
        controller.play(tracks: [MusicTrack(id: "track", title: "Track")], startIndex: 0,
                        resolveStreamURL: { _ in .init(url: url) })
        try await waitUntil("FLAC must already be playing") {
            (publisher.player?.currentTime().seconds ?? 0) > 0.3
        }
        let play = try XCTUnwrap(publisher.command)
        play(.play)
        XCTAssertNil(controller.resumeTask, "Play on the playing item must leave the session alone")

        controller.pause()
        play(.play)
        let cancelled = try XCTUnwrap(controller.resumeTask)
        controller.pause()
        await cancelled.value
        XCTAssertEqual(preparations, 0)

        play(.play)
        let inFlight = try XCTUnwrap(controller.resumeTask)
        await fulfillment(of: [entered], timeout: 3)
        play(.play)
        XCTAssertFalse(inFlight.isCancelled)
        controller.pause()
        finish?.resume(returning: true)
        finish = nil
        await inFlight.value
        XCTAssertEqual(preparations, 1)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(publisher.player?.rate, 0)
    }
    #endif

    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: name, withExtension: "flac", subdirectory: "Fixtures"
        ))
    }

    private func assertFLAC(_ publisher: SilentPublisher, sampleRate: Double, channels: UInt32 = 2) async throws {
        let player = try XCTUnwrap(publisher.player)
        let item = try XCTUnwrap(player.currentItem)
        XCTAssertEqual(item.status, .readyToPlay)
        XCTAssertGreaterThan(player.currentTime().seconds, 0.4)
        let tracks = try await item.asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(tracks.first)
        let descriptions = try await track.load(.formatDescriptions)
        let description = try XCTUnwrap(descriptions.first)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(description), kAudioFormatFLAC)
        let format = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(description))
        XCTAssertEqual(format.pointee.mSampleRate, sampleRate)
        XCTAssertEqual(format.pointee.mChannelsPerFrame, channels)
    }

    private func hasStarted(_ publisher: SilentPublisher, trackID: String) -> Bool {
        guard let player = publisher.player, let item = player.currentItem,
              let asset = item.asset as? AVURLAsset else { return false }
        return asset.url.path.contains(trackID) && item.status == .readyToPlay
            && player.timeControlStatus == .playing && player.currentTime().seconds > 0.5
    }

    private func waitUntil(
        _ message: String, timeout: TimeInterval = 15, predicate: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard predicate() else {
            for entry in AudioDiagnostics.shared.entries.suffix(12) {
                print("FLAC_FAILURE \(entry.time) \(entry.category) \(entry.message)")
            }
            XCTFail(message)
            throw URLError(.timedOut)
        }
    }

    private final class SilentPublisher: NowPlayingPublishing {
        private let session = NowPlayingSession()
        weak var player: AVPlayer?
        var command: (@MainActor (NowPlayingCommand) -> Void)?
        var isActive: Bool { session.isActive }

        func bind(player: AVPlayer?) {
            self.player = player
            player?.isMuted = true
            session.bind(player: player)
        }

        func activate(
            onCommand: @escaping @MainActor (NowPlayingCommand) -> Void,
            onResigned: @escaping @MainActor () -> Void
        ) {
            command = onCommand
            session.activate(onCommand: onCommand, onResigned: onResigned)
        }

        func publish(
            _ info: [String: Any], state: MPNowPlayingPlaybackState, transport: NowPlayingTransport
        ) {
            session.publish(info, state: state, transport: transport)
        }

        func invalidate() { session.invalidate() }
    }
}

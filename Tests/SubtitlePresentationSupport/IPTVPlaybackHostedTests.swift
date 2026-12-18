import AVFoundation
import AppRuntime
import CoreModels
import CoreUI
@testable import EnginePlozzigen
@testable import EngineTransport
import FeaturePlayback
import Foundation
import ProviderJellyfin
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import ProviderIPTV

@MainActor
final class IPTVPlaybackHostedTests: XCTestCase {
    func testColdProbeUsesTheRelayPlaylistPublishedWhileOpening() async throws {
        let playlist = "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\nmedia.ts\n"
        let server = try IPTVTestHTTPServer { _ in
            .init(data: Data("#EXTM3U\n".utf8), headers: ["Content-Type": "application/vnd.apple.mpegurl"])
        }
        addTeardownBlock { await server.stop() }
        let root = try await server.start().appendingPathComponent("live.m3u8")
        for headers in [[:], ["X-Fixture-Identity": "other"]] {
            let state = PlaybackDeliveryFailure.register(loopbackURL: root)
            defer { PlaybackDeliveryFailure.unregister(loopbackURL: root) }
            let probe = EngineTransport.PlozzigenLiveSourceProbe(requestBytes: { session, request in
                let result = try await session.bytes(for: request)
                state.rememberLivePlaylist(Data(playlist.utf8), facts: IPTVPlaybackProxy.playlistEvidence(playlist),
                                           for: .seconds(5))
                return result
            })
            defer { probe.cancel() }
            let result = try await probe.inspect(url: root, headers: headers, forLocalRewind: true)
            XCTAssertEqual(result.localHLS, headers.isEmpty, "Only the headerless relay request owns the published bytes.")
        }
    }

    func testLiveRelayForwardsFiniteSegmentRangesWithoutReframing() async throws {
        let body = Data(repeating: 0x47, count: 32_768)
        let server = try IPTVTestHTTPServer { request in
            if request.hasPrefix("GET /live.m3u8 ") {
                return .init(data: Data("#EXTM3U\n#EXTINF:2,\n#EXT-X-BYTERANGE:32768@1024\nmedia.ts\n".utf8))
            }
            guard request.hasPrefix("GET /media.ts "), request.lowercased().contains("range: bytes=1024-33791")
            else { return .init(status: 416) }
            return .init(data: body, status: 206, headers: [
                "Content-Type": "video/mp2t", "Content-Range": "bytes 1024-33791/65536"
            ], chunkSize: 1_024)
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let proxy = try IPTVPlaybackProxy(origin: base.appendingPathComponent("live.m3u8"), headers: [:])
        addTeardownBlock { await proxy.stop() }
        let root = try await proxy.start()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (manifest, _) = try await session.data(from: root)
        let address = try XCTUnwrap(String(decoding: manifest, as: UTF8.self).split(separator: "\n").last)
        var request = URLRequest(url: try XCTUnwrap(URL(string: String(address))))
        request.setValue("bytes=1024-33791", forHTTPHeaderField: "Range")
        let (bytes, response) = try await session.data(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Range"), "bytes 1024-33791/65536")
        XCTAssertEqual(http.expectedContentLength, Int64(body.count))
        XCTAssertNil(http.value(forHTTPHeaderField: "Transfer-Encoding"))
        XCTAssertEqual(bytes, body)
    }

    func testMutedAudioOnlyStationStartsWithoutAVideoFrame() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "radio", withExtension: "aac", subdirectory: "Fixtures"
        ))
        let size = try XCTUnwrap(file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let server = try IPTVTestHTTPServer { request in
            .rangedFile(file, size: size, type: "audio/aac", request: request)
        }
        addTeardownBlock { await server.stop() }
        let url = try await server.start().appendingPathComponent("station.aac")
        try await checkAudioPlayback(url, expectsRadio: true)
    }

    func testStatelessServerRedirectStartsMutedHLSRadioWithoutSendingAccountCredentialsToTheStation() async throws {
        let station = try await radioStation()
        let destination = station.appendingPathComponent("radio.m3u8")
        let account = try IPTVTestHTTPServer { request in
            guard request.contains("fixture-access") else { return .init(status: 401) }
            if request.hasPrefix("POST /Items/123/PlaybackInfo?") {
                let info = """
                {"PlaySessionId":"play","MediaSources":[{"Id":"source","IsRemote":true,"IsInfiniteStream":true,
                "Protocol":"Http","Container":"m3u8","SupportsDirectStream":true,"SupportsTranscoding":false,
                "RequiresOpening":false,"RequiresClosing":false,"DirectStreamUrl":"https://unused.invalid"}]}
                """
                return .init(data: Data(info.utf8), headers: ["Content-Type": "application/json"])
            }
            guard request.hasPrefix("GET /Videos/123/stream.m3u8?"), request.contains("MediaSourceId=source"),
                  request.contains("ApiKey=fixture-access") else { return .init(status: 404) }
            return .init(status: 302, headers: ["Location": destination.absoluteString])
        }
        addTeardownBlock { await account.stop() }
        let base = try await account.start()
        let revision = CredentialRevision()
        let provider = JellyfinProvider(session: .init(
            server: .init(id: "server", name: "Fixture", baseURL: base, provider: .jellyfin),
            userID: "user", userName: "User", deviceID: "device", accessToken: "fixture-access"
        ), accountID: "account", credentialRevision: revision)
        let lease = try await provider.openLiveTVChannel(id: "123")
        addTeardownBlock { await lease.close() }
        guard case .authenticatedHTTP(let locator) = lease.playbackSource else {
            return XCTFail("Expected a server-authorized channel")
        }
        let resolver = ManagedAuthenticatedHTTPResolver()
        resolver.configure { _ in
            .init(provider: .jellyfin, accountID: "account", credentialRevision: revision,
                  baseURL: base, token: "fixture-access")
        }
        try await checkAudioPlayback(
            resolver.resolve(locator), expectsRadio: true,
            artworkURL: station.appendingPathComponent("artwork.png")
        )
    }

    func testPlayingHLSAudioDoesNotStandInForAnAdvertisedVideoRendition() async throws {
        let station = try await radioStation()
        try await checkAudioPlayback(
            station.appendingPathComponent("video.m3u8"), expectsRadio: false,
            artworkURL: station.appendingPathComponent("artwork.png")
        )
    }

    private func radioStation() async throws -> URL {
        let folder = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Fixtures", withExtension: nil))
        let segment = folder.appendingPathComponent("radio.ts")
        let size = try XCTUnwrap(segment.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let artwork = try XCTUnwrap(radioArtwork().pngData())
        let server = try IPTVTestHTTPServer { request in
            guard !request.contains("fixture-access") else { return .init(status: 403) }
            if request.hasPrefix("GET /artwork.png ") {
                return .init(data: artwork, headers: ["Content-Type": "image/png"])
            }
            if request.hasPrefix("GET /video.m3u8 ") {
                let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=200000,CODECS=\"avc1.64001e,mp4a.40.2\",RESOLUTION=640x360\nradio.m3u8\n"
                return .init(data: Data(master.utf8), headers: ["Content-Type": "application/vnd.apple.mpegurl"])
            }
            if request.hasPrefix("GET /radio.m3u8 ") {
                return .init(file: folder.appendingPathComponent("radio.m3u8"),
                             headers: ["Content-Type": "application/vnd.apple.mpegurl"])
            }
            guard request.hasPrefix("GET /radio.ts ") else { return .init(status: 404) }
            return .rangedFile(segment, size: size, type: "video/mp2t", request: request)
        }
        addTeardownBlock { await server.stop() }
        return try await server.start()
    }

    private func checkAudioPlayback(_ url: URL, expectsRadio: Bool, artworkURL: URL? = nil) async throws {
        let engine = try LibraryLiveChannelEngine(engine: PlozzigenVideoEngine())
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        var starts = 0
        var failures: [LiveChannelFailureReport] = []
        var showsControls = true
        var revealedControls = false
        let host = UIHostingController(rootView: LiveChannelPlayerView(
            channelID: "station", title: "Night Signal Radio", input: .stream(url: url, httpHeaders: [:]), logoURL: nil,
            makeEngine: { engine }, onPreviousChannel: {}, onNextChannel: {},
            isFavorite: false, canToggleFavorite: false, onToggleFavorite: {},
            onPlaybackStarted: { starts += 1 }, onPlaybackFailed: { failures.append($0) },
            isAudible: false, countsAsWatching: true,
            presentationControls: { context in
                showsControls = context.showsControls
                if context.showsControls { revealedControls = true }
                return AnyView(EmptyView())
            },
            program: artworkURL.map {
                .init(title: "After Hours", start: .now.addingTimeInterval(-600),
                      end: .now.addingTimeInterval(3_000), artworkURL: $0)
            }
        )
        .environment(\.scenePhase, .active)
        .environment(\.gradientBackgroundsEnabled, true)
        .environment(\.locale, Locale(identifier: "en")))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            engine.stop()
            previous?.makeKeyAndVisible()
        }
        let deadline = ContinuousClock.now + .seconds(35)
        while ((expectsRadio && starts == 0) || engine.currentTime < 0.5), failures.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(starts, expectsRadio ? 1 : 0)
        XCTAssertTrue(failures.isEmpty)
        XCTAssertGreaterThan(engine.currentTime, 0.4)
        XCTAssertEqual(engine.isAudioOnlyPlaybackReady, expectsRadio)
        XCTAssertFalse(engine.hasPresentedVideoFrame)
        guard expectsRadio else {
            while engine.currentTime < 7, failures.isEmpty, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertGreaterThan(engine.currentTime, 6.9)
            XCTAssertFalse(engine.isAudioOnlyPlaybackReady)
            XCTAssertEqual(starts, 0, "The video-carriage fallback must not report successful radio playback.")
            XCTAssertFalse(revealedControls, "Waiting for video must not flash the transport.")
            XCTAssertFalse(engine.hasPresentedVideoFrame)
            XCTAssertTrue(failures.isEmpty)
            let capture = try radioCapture(window)
            retainRadioCapture(capture.image, name: "live-radio-video-waiting")
            XCTAssertNil(capture.artworkBounds, "Pending video must not display a radio cover.")
            XCTAssertFalse(try radioText(capture).contains("NIGHT SIGNAL"))
            // Sample unobstructed background above the mobile transport and away from the loading panel.
            let background = stride(from: capture.height / 5, to: capture.height / 3, by: 8).flatMap { y in
                stride(from: capture.width / 20, to: capture.width / 5, by: 8).map { x in
                    capture.pixel(x: x, y: y).max() ?? 255
                }
            }
            XCTAssertLessThan(
                Double(background.reduce(0, +)) / Double(background.count), 8,
                "Pending video must not paint the radio gradient."
            )
            return
        }
        while showsControls, failures.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(revealedControls, "Audio-only stations should still open with controls.")
        XCTAssertFalse(showsControls, "Exercise the real HUD inactivity transition.")
        var capture = try radioCapture(window)
        let caption = artworkURL == nil ? "Night Signal Radio" : "After Hours"
        var text = try radioText(capture, fullyVisibleCaption: caption)
        while (!text.contains("Night Signal Radio") || (artworkURL != nil && capture.artworkBounds == nil)),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            capture = try radioCapture(window)
            text = try radioText(capture, fullyVisibleCaption: caption)
        }
        retainRadioCapture(capture.image, name: artworkURL == nil
            ? "live-radio-no-art-hud-hidden" : "live-radio-artwork-hud-hidden")
        XCTAssertTrue(text.contains("Night Signal Radio"), "The hidden HUD must leave a readable station caption: \(text)")
        XCTAssertFalse(showsControls)
        XCTAssertTrue(failures.isEmpty)
        XCTAssertGreaterThan(engine.currentTime, 1)
        if artworkURL != nil {
            XCTAssertTrue(text.contains("After Hours"), text)
            XCTAssertTrue(text.contains("NIGHT SIGNAL"), "The actual locally served cover must render: \(text)")
            let bounds = try XCTUnwrap(capture.artworkBounds)
            XCTAssertEqual(bounds.width, bounds.height, accuracy: 3, "Radio art must remain square.")
            XCTAssertEqual(bounds.midX, CGFloat(capture.width) / 2, accuracy: 3)
            XCTAssertGreaterThan(bounds.width, CGFloat(min(capture.width, capture.height)) * 0.25)
            let reference = ImageRenderer(content: LiquidArtworkBackground(
                palette: ArtworkColorExtractor.palette(from: radioArtwork()), animate: false, paletteCrossfade: 0
            ).frame(width: capture.image.size.width, height: capture.image.size.height))
            let gradient = try RadioPixels(image: XCTUnwrap(reference.uiImage))
            // Avoid the native TV card's rounded outermost corners.
            for x in [48, capture.width - 49] {
                for y in [48, capture.height - 49] {
                    let actual = capture.pixel(x: x, y: y)
                    let expected = gradient.pixel(x: x, y: y)
                    XCTAssertGreaterThan(expected.max() ?? 0, 12)
                    for (a, b) in zip(actual, expected) {
                        XCTAssertEqual(a, b, accuracy: 14, "The radio backdrop must use the music player's artwork palette.")
                    }
                }
            }
        } else {
            XCTAssertNil(capture.artworkBounds)
            let middle = capture.pixel(x: capture.width / 2, y: capture.height / 2)
            XCTAssertGreaterThan(middle.max() ?? 0, 35, "Missing art must retain the visible fallback tile.")
            let brightGlyphPixels = stride(from: capture.height / 3, to: capture.height / 2, by: 2).reduce(0) { count, y in
                count + stride(from: capture.width * 2 / 5, to: capture.width * 3 / 5, by: 2).filter {
                    capture.pixel(x: $0, y: y).allSatisfy { $0 > 160 }
                }.count
            }
            XCTAssertGreaterThan(brightGlyphPixels, 30, "The fallback must paint its radio glyph, not an empty black surface.")
        }
    }

    private func radioCapture(_ window: UIWindow) throws -> RadioPixels {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        return try RadioPixels(image: image)
    }

    private func retainRadioCapture(_ image: UIImage, name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func radioText(_ capture: RadioPixels, fullyVisibleCaption caption: String? = nil) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(capture.image.cgImage)).perform([request])
        if let caption {
            guard let bounds = request.results?.first(where: {
                $0.topCandidates(1).first?.string == caption
            })?.boundingBox else { return "" }
            let rect = CGRect(
                x: bounds.minX * CGFloat(capture.width), y: (1 - bounds.maxY) * CGFloat(capture.height),
                width: bounds.width * CGFloat(capture.width), height: bounds.height * CGFloat(capture.height)
            ).integral.intersection(CGRect(x: 0, y: 0, width: capture.width, height: capture.height))
            // Wait for actual caption ink, not merely OCR during its opacity transition.
            let opaque = stride(from: Int(rect.minY), to: Int(rect.maxY), by: 2).contains { y in
                stride(from: Int(rect.minX), to: Int(rect.maxX), by: 2).contains { x in
                    capture.pixel(x: x, y: y).allSatisfy { $0 > 225 }
                }
            }
            guard opaque else { return "" }
        }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private func radioArtwork() -> UIImage {
        // Original test-only station artwork; the listener serves it exclusively on loopback.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600), format: format).image { context in
            UIColor(red: 0.18, green: 0.78, blue: 0.72, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
            UIColor(red: 0.06, green: 0.22, blue: 0.28, alpha: 1).setFill()
            context.fill(CGRect(x: 16, y: 16, width: 568, height: 568))
            UIColor(red: 0.97, green: 0.48, blue: 0.30, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 250, y: 94, width: 230, height: 230))
            for index in 0..<6 {
                UIColor(red: 0.15, green: 0.49 + Double(index) * 0.035, blue: 0.53, alpha: 1).setStroke()
                let wave = UIBezierPath()
                wave.move(to: CGPoint(x: 55, y: 265 + index * 22))
                wave.addCurve(to: CGPoint(x: 545, y: 285 + index * 22),
                              controlPoint1: CGPoint(x: 210, y: 160 + index * 22),
                              controlPoint2: CGPoint(x: 365, y: 410 + index * 22))
                wave.lineWidth = 7
                wave.stroke()
            }
            ("NIGHT SIGNAL" as NSString).draw(at: CGPoint(x: 52, y: 451), withAttributes: [
                .font: UIFont.systemFont(ofSize: 48, weight: .bold), .foregroundColor: UIColor.white
            ])
            ("INDEPENDENT RADIO" as NSString).draw(at: CGPoint(x: 55, y: 514), withAttributes: [
                .font: UIFont.systemFont(ofSize: 20, weight: .medium),
                .foregroundColor: UIColor(white: 0.8, alpha: 1)
            ])
        }
    }

    private struct RadioPixels {
        let image: UIImage
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init(image: UIImage) throws {
            self.image = image
            let cgImage = try XCTUnwrap(image.cgImage)
            width = cgImage.width
            height = cgImage.height
            let context = try XCTUnwrap(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            bytes = Array(UnsafeBufferPointer(
                start: try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self), count: width * height * 4
            ))
        }

        func pixel(x: Int, y: Int) -> [Int] {
            let offset = (y * width + x) * 4
            return bytes[offset..<(offset + 3)].map(Int.init)
        }

        var artworkBounds: CGRect? {
            var minX = width, minY = height, maxX = 0, maxY = 0
            for y in stride(from: 0, to: height, by: 2) {
                for x in stride(from: 0, to: width, by: 2) {
                    let color = pixel(x: x, y: y)
                    if color[0] < 100, color[1] > 175, color[2] > 130 {
                        minX = min(minX, x); maxX = max(maxX, x)
                        minY = min(minY, y); maxY = max(maxY, y)
                    }
                }
            }
            guard maxX > minX, maxY > minY else { return nil }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }

    func testMutedFiniteArchiveSeeksAndReturnsToGuideAtEOF() async throws {
        try await checkArchive(fileName: "iptv", fileExtension: "ts", supportsRanges: true, requestedDuration: 30)
    }

    func testMutedForwardOnlyArchivePlaysWithoutOfferingScrubbing() async throws {
        try await checkArchive(fileName: "live-continuity", fileExtension: "mp4", supportsRanges: false, requestedDuration: 420)
    }

    func testMutedForwardOnlyFastStartArchivePlaysWithoutOfferingScrubbing() async throws {
        try await checkArchive(fileName: "active-picture", fileExtension: "mp4", supportsRanges: false, requestedDuration: 18)
    }

    private func checkArchive(fileName: String, fileExtension: String, supportsRanges: Bool, requestedDuration: TimeInterval) async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: fileName, withExtension: fileExtension, subdirectory: "Fixtures"
        ))
        let size = try XCTUnwrap(file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let server = try IPTVTestHTTPServer { request in
            guard request.lowercased().contains("\r\nx-archive-ticket: fixture\r\n") else {
                return .init(status: 403)
            }
            if !supportsRanges {
                return .init(file: file, headers: ["Content-Type": "video/mp4", "Accept-Ranges": "none"])
            }
            return .rangedFile(file, size: size, type: "video/mp2t", request: request)
        }
        addTeardownBlock { await server.stop() }
        let url = try await server.start().appendingPathComponent("program.\(fileExtension)")
        let decoder = try PlozzigenVideoEngine()
        let engine = LibraryLiveChannelEngine(engine: decoder)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        var returns = 0
        var failures: [LiveChannelFailureReport] = []
        let programStart = Date(timeIntervalSince1970: 100)
        window.rootViewController = UIHostingController(rootView: LiveChannelPlayerView(
            channelID: "fixture", title: "Fixture",
            input: .archive(url: url, httpHeaders: ["X-Archive-Ticket": "fixture"], requestedDuration: requestedDuration), logoURL: nil,
            makeEngine: { engine }, onPreviousChannel: {}, onNextChannel: {},
            isFavorite: false, canToggleFavorite: false, onToggleFavorite: {},
            onReturnToGuide: { returns += 1 }, reportingID: UUID(),
            onPlaybackFailed: { failures.append($0) }, isAudible: false,
            program: .init(title: "Recorded program", start: programStart, end: programStart.addingTimeInterval(requestedDuration))
        ).environment(\.scenePhase, .active))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            engine.stop()
            previous?.makeKeyAndVisible()
        }
        let deadline = ContinuousClock.now + .seconds(40)
        while !(engine.hasPresentedVideoFrame && engine.currentTime > 0.1),
              failures.isEmpty, returns == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard engine.hasPresentedVideoFrame, failures.isEmpty else {
            return XCTFail("The header-protected archive must render a video frame.")
        }
        XCTAssertLessThan(engine.currentTime, 3, "Open at the start, not at programme wall time or a live edge.")
        if !supportsRanges {
            XCTAssertEqual(engine.duration, requestedDuration, accuracy: 1)
            XCTAssertFalse(engine.liveSnapshot.canSeekArchive)
            return
        }
        XCTAssertEqual(engine.duration, 12, accuracy: 1)
        XCTAssertTrue(engine.liveSnapshot.canSeekArchive)
        XCTAssertNil(engine.librarySession)
        engine.pause()
        await engine.seek(to: 7)
        XCTAssertTrue(engine.isPaused)
        XCTAssertEqual(engine.currentTime, 7, accuracy: 1)
        engine.play()
        while returns == 0, failures.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(returns, 1)
        XCTAssertTrue(failures.isEmpty)
    }

    func testRepeatedNativeMovieReopensReleaseItemsAndStillAllowIPTVPlayback() async throws {
        throw XCTSkip(
            "Repeated native playback and IPTV reopen do not settle deterministically "
                + "on the hosted simulator; the live playback suite covers both routes."
        )
        let file = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "embedded", withExtension: "mp4", subdirectory: "Fixtures"
        ))
        var retiredPlayers: [AVPlayer] = []
        for cycle in 0..<12 {
            let engine = NativeVideoEngine(startsMuted: true)
            defer { engine.stop() }
            print("Native reopen \(cycle): loading")
            await engine.load(request: .init(
                item: .init(id: "reopen", title: "Reopen fixture", kind: .movie),
                streamURL: file,
                sourceMetadata: .init(video: .init(codec: "h264")),
                sourceProvider: cycle.isMultiple(of: 2) ? .jellyfin : .plex
            ), startPosition: cycle.isMultiple(of: 2) ? 0 : 3)
            let player = try XCTUnwrap(engine.underlyingPlayer)
            let item = try XCTUnwrap(player.currentItem)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            print("Native reopen \(cycle): attaching video output")
            item.add(output)
            let deadline = ContinuousClock.now + .seconds(15)
            var decoded = false
            print("Native reopen \(cycle): waiting for a decoded frame")
            while ContinuousClock.now < deadline, item.status != .failed {
                if output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil) != nil {
                    decoded = true
                    break
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            print("Native reopen \(cycle): removing video output")
            item.remove(output)
            XCTAssertTrue(decoded, "Reopen \(cycle) must decode a frame, not merely construct a player.")
            print("Native reopen \(cycle): stopping")
            engine.stop()
            print("Native reopen \(cycle): stopped")
            retiredPlayers.append(player)
            XCTAssertTrue(retiredPlayers.allSatisfy { $0.currentItem == nil })
            XCTAssertTrue(item.outputs.isEmpty)
        }
        // Keep retired presentation references alive while the production live
        // engine opens an authenticated HLS stream in the same process.
        try await play(hls: true, fragmented: true)
        XCTAssertEqual(retiredPlayers.count, 12)
        XCTAssertTrue(retiredPlayers.allSatisfy { $0.currentItem == nil })
    }

    func testRawTransportStreamPlaysThroughAuthenticatedIPTVProxy() async throws {
        try await play(hls: false)
    }

    func testHLSPlaysThroughAuthenticatedIPTVProxy() async throws {
        try await play(hls: true)
    }

    func testDeclaredTransportStreamPlaysWithAnExtensionlessUpstream() async throws {
        try await play(hls: false, extensionless: true)
    }

    func testUndeclaredTransportStreamPlaysWithAnExtensionlessUpstream() async throws {
        try await play(hls: false, extensionless: true, declaresFormat: false)
    }

    func testUndeclaredFragmentedHLSPlaysWithAnExtensionlessUpstream() async throws {
        try await play(hls: true, fragmented: true, extensionless: true, declaresFormat: false)
    }

    func testRedirectedUndeclaredTransportStreamWithGenericMIMEUsesOneOriginStreamAtATime() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "iptv", withExtension: "ts", subdirectory: "Fixtures"
        ))
        let delivery = try IPTVTestHTTPServer { request in
            guard !request.lowercased().contains("x-fixture-account:") else { return .init(status: 403) }
            return .init(file: file, headers: ["Content-Type": "application/octet-stream"], delay: .milliseconds(10))
        }
        addTeardownBlock { await delivery.stop() }
        let destination = try await delivery.start().appendingPathComponent("opaque")
        let entrypoint = try IPTVTestHTTPServer { request in
            guard request.contains("X-Fixture-Account: private") else { return .init(status: 403) }
            return .init(status: 302, headers: ["Location": destination.absoluteString])
        }
        addTeardownBlock { await entrypoint.stop() }
        let origin = try await entrypoint.start().appendingPathComponent("channel")
        let proxy = try IPTVPlaybackProxy(origin: origin, headers: ["X-Fixture-Account": "private"])
        addTeardownBlock { await proxy.stop() }
        try await render(url: proxy.start())
        await proxy.stop()
        try await waitUntil { await delivery.activeRequestCount == 0 }
        let peak = await delivery.peakActiveRequestCount
        XCTAssertEqual(peak, 1, "Classification and playback must not occupy two provider streams.")
    }

    func testExtensionlessFormatProbeHandsOffSingleUpstreamConnection() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "iptv", withExtension: "ts", subdirectory: "Fixtures"
        ))
        let expectedTS = try Data(contentsOf: file)
        let tsServer = try IPTVTestHTTPServer { _ in
            .init(data: expectedTS, headers: ["Content-Type": "application/octet-stream"])
        }
        addTeardownBlock { await tsServer.stop() }
        let tsOrigin = try await tsServer.start().appendingPathComponent("channel")
        let tsProxy = try IPTVPlaybackProxy(origin: tsOrigin, headers: [:])
        addTeardownBlock { await tsProxy.stop() }
        let tsURL = try await tsProxy.start()

        var probeRequest = URLRequest(url: tsURL)
        probeRequest.setValue("1", forHTTPHeaderField: "X-Plozz-Format-Probe")
        let (probeData, probeResponse) = try await URLSession.shared.data(for: probeRequest)
        XCTAssertEqual((probeResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertGreaterThanOrEqual(probeData.count, 377)

        var playerRequest = URLRequest(url: tsURL)
        playerRequest.setValue("bytes=0-", forHTTPHeaderField: "Range")
        let (streamData, streamResponse) = try await URLSession.shared.data(for: playerRequest)
        XCTAssertEqual((streamResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(streamData, expectedTS, "Handed-off stream must deliver identical bytes from byte 0.")
        let tsRequests = await tsServer.requestCount
        XCTAssertEqual(tsRequests, 1, "Probe + Range: bytes=0- player load must open only 1 upstream TS stream.")

        let hlsServer = try IPTVTestHTTPServer { _ in
            .init(
                data: Data("#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2.0,\nseg0.ts\n".utf8),
                headers: ["Content-Type": "application/vnd.apple.mpegurl"]
            )
        }
        addTeardownBlock { await hlsServer.stop() }
        let hlsOrigin = try await hlsServer.start().appendingPathComponent("channel")
        let hlsProxy = try IPTVPlaybackProxy(origin: hlsOrigin, headers: [:])
        addTeardownBlock { await hlsProxy.stop() }
        let hlsURL = try await hlsProxy.start()

        var hlsProbe = URLRequest(url: hlsURL)
        hlsProbe.setValue("1", forHTTPHeaderField: "X-Plozz-Format-Probe")
        let (hlsProbeData, _) = try await URLSession.shared.data(for: hlsProbe)
        let (hlsPlayerData, _) = try await URLSession.shared.data(from: hlsURL)
        XCTAssertEqual(hlsProbeData, hlsPlayerData)
        let hlsRequests = await hlsServer.requestCount
        XCTAssertEqual(hlsRequests, 1, "Probe + player manifest load must fetch upstream HLS manifest only once.")
    }

    func testDirectUndeclaredTransportStreamAlsoUsesContentInsteadOfItsAddress() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "iptv", withExtension: "ts", subdirectory: "Fixtures"
        ))
        let server = try IPTVTestHTTPServer { _ in
            .init(file: file, headers: ["Content-Type": "application/octet-stream"], delay: .milliseconds(10))
        }
        addTeardownBlock { await server.stop() }
        let origin = try await server.start().appendingPathComponent("channel.php")
        try await render(url: origin)
        try await waitUntil { await server.activeRequestCount == 0 }
        let peak = await server.peakActiveRequestCount
        XCTAssertEqual(peak, 1)
    }

    func testStoppingUndeclaredStreamCancelsInspectionBeforeHeadersOrBody() async throws {
        for beforeHeaders in [true, false] {
            let server = try IPTVTestHTTPServer { _ in
                .init(
                    data: Data(repeating: 0x47, count: 131_072),
                    headerDelay: beforeHeaders ? .seconds(30) : .zero,
                    delay: beforeHeaders ? .zero : .seconds(30)
                )
            }
            addTeardownBlock { await server.stop() }
            let base = try await server.start()
            let proxy = try IPTVPlaybackProxy(origin: base.appendingPathComponent("channel"), headers: [:])
            addTeardownBlock { await proxy.stop() }
            let url = try await proxy.start()
            let engine = try PlozzigenVideoEngine()
            defer { engine.stop() }
            var failure: AppError?
            engine.onFailure = { failure = $0 }
            let load = Task { await engine.loadLive(url: url, httpHeaders: [:]) }
            try await waitUntil { await server.activeRequestCount == 1 }
            XCTAssertEqual(engine.liveSnapshot.phase, .loading)
            XCTAssertFalse(engine.liveSnapshot.firstFrameReady)
            engine.stop()
            await load.value
            try await waitUntil { await server.activeRequestCount == 0 }
            XCTAssertNil(failure)
            XCTAssertEqual(engine.liveSnapshot.phase, .idle)
            await proxy.stop()
        }
    }

    func testUndeclaredStreamRefusalIsTypedAndDoesNotStartAnotherRequest() async throws {
        let server = try IPTVTestHTTPServer { _ in .init(status: 451) }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let engine = try PlozzigenVideoEngine()
        defer { engine.stop() }
        var failure: AppError?
        engine.onFailure = { failure = $0 }
        await engine.loadLive(url: base.appendingPathComponent("channel"), httpHeaders: [:])
        try await waitUntil { failure != nil }
        XCTAssertEqual(failure, .accessRestricted)
        XCTAssertEqual(engine.liveSnapshot.phase, .failed)
        let requests = await server.requestCount
        XCTAssertEqual(requests, 1)
    }

    func testDeclaredFragmentedHLSPlaysWithAnExtensionlessUpstream() async throws {
        try await play(hls: true, fragmented: true, extensionless: true)
    }

    func testFragmentedMP4HLSKeepsNativePlaybackThroughAuthenticatedProxy() async throws {
        try await play(hls: true, fragmented: true)
    }

    func testProviderAccessRestrictionSurvivesNativePlaybackFailureWithoutRetryingUpstream() async throws {
        let server = try IPTVTestHTTPServer { _ in .init(data: Data("blocked".utf8), status: 451) }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let proxy = try IPTVPlaybackProxy(origin: base.appendingPathComponent("channel.m3u8"), headers: [:])
        addTeardownBlock { await proxy.stop() }
        let url = try await proxy.start()
        let engine = try PlozzigenVideoEngine()
        defer { engine.stop() }
        var failure: AppError?
        engine.onFailure = { failure = $0 }
        await engine.loadLive(url: url, httpHeaders: [:])
        let deadline = ContinuousClock.now + .seconds(25)
        while failure == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(failure, .accessRestricted)
        let requests = await server.requestCount
        XCTAssertEqual(requests, 1, "Native engine retries must not repeatedly contact the rejecting provider.")
    }

    func testNativeHLSFailureRetainsSuccessfulPlaylistAndFailedChildWithoutPrivateData() async throws {
        let server = try IPTVTestHTTPServer { request in
            if request.contains("/private-channel.m3u8") {
                return .init(data: Data("""
                #EXTM3U
                #EXT-X-TARGETDURATION:6
                #EXT-X-MEDIA-SEQUENCE:100
                #EXTINF:6,
                private-segment.ts?token=secret
                #EXT-X-ENDLIST

                """.utf8), headers: ["Content-Type": "application/vnd.apple.mpegurl"])
            }
            return .init(data: Data("private failure".utf8), status: 404, headers: ["Content-Type": "text/html"])
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let proxy = try IPTVPlaybackProxy(origin: base.appendingPathComponent("private-channel.m3u8"), headers: [:])
        addTeardownBlock { await proxy.stop() }
        let engine = try PlozzigenVideoEngine()
        defer { engine.stop() }
        var report: LiveChannelFailureReport?
        engine.onFailure = { error in
            report = .init(failure: .engine(error), diagnostic: engine.livePlaybackFailureDiagnostic)
        }
        defer { engine.onFailure = nil }
        let url = try await proxy.start()
        await engine.loadLive(url: url, httpHeaders: [:])
        let deadline = ContinuousClock.now + .seconds(25)
        while report == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let failure = try XCTUnwrap(report)
        let evidence = try XCTUnwrap(failure.diagnostic?.evidence)
        XCTAssertEqual(evidence.firstFrameReady, false)
        XCTAssertNotNil(evidence.route)
        XCTAssertEqual(evidence.nativeCapture, .captured)
        XCTAssertFalse(evidence.nativeErrors.isEmpty, "Retain the actual native failure, not only the relay status.")
        XCTAssertEqual(evidence.delivery?.root?.format, .hls)
        XCTAssertEqual(evidence.delivery?.root?.playlist?.mediaSequence, 100)
        XCTAssertEqual(evidence.delivery?.firstFailure?.status, 404)
        XCTAssertEqual(evidence.delivery?.firstFailure?.resource, .child)
        let text = PlaybackDiagnosticReport.playback(failure).supportText
        XCTAssertTrue(text.contains("upstream_first_failure.http_status=404"))
        for secret in ["private", "token", "secret", base.absoluteString] {
            XCTAssertFalse(text.contains(secret))
        }
    }

    func testOptInTrialChannelSustainsPlaybackThroughTheProductionEngine() async throws {
        let control = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/iptv-performance-source.json")
        guard FileManager.default.fileExists(atPath: control.path) else {
            throw XCTSkip("An explicitly enabled, owned local relay is required.")
        }
        struct Source: Decodable { let liveURL: String?; let allowPlayback: Bool? }
        let source = try JSONDecoder().decode(Source.self, from: Data(contentsOf: control))
        guard source.allowPlayback == true else { throw XCTSkip("Trial playback was not explicitly enabled.") }
        let origin = try XCTUnwrap(source.liveURL.flatMap(URL.init(string:)))
        XCTAssertEqual(origin.host, "127.0.0.1")
        guard origin.host == "127.0.0.1" else { return }
        let proxy = try IPTVPlaybackProxy(origin: origin, headers: [:], formatHint: .init(container: "ts"))
        addTeardownBlock { await proxy.stop() }
        try await render(url: proxy.start(), sustainedSeconds: 20)
    }

    private func play(
        hls: Bool, fragmented: Bool = false, extensionless: Bool = false, declaresFormat: Bool = true
    ) async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "iptv", withExtension: "ts", subdirectory: "Fixtures"
        ))
        let initialization = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "iptv-init", withExtension: "mp4", subdirectory: "Fixtures"
        ))
        let segment = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "iptv-segment-0", withExtension: "m4s", subdirectory: "Fixtures"
        ))
        let server = try IPTVTestHTTPServer { request in
            guard request.contains("Authorization: Bearer fixture") else { return .init(status: 403) }
            if request.contains("/master.m3u8") || (hls && extensionless && request.contains("/channel HTTP")) {
                return .init(data: Data("""
                #EXTM3U
                #EXT-X-VERSION:\(fragmented ? 7 : 3)
                #EXT-X-TARGETDURATION:12
                #EXT-X-MEDIA-SEQUENCE:0
                \(fragmented ? "#EXT-X-MAP:URI=\"iptv-init.mp4\"" : "")
                #EXTINF:12,
                \(fragmented ? "iptv-segment-0.m4s" : "channel.ts")
                #EXT-X-ENDLIST

                """.utf8), headers: ["Content-Type": "application/vnd.apple.mpegurl"])
            }
            if request.contains("/iptv-init.mp4") {
                return .init(file: initialization, headers: ["Content-Type": "video/mp4"])
            }
            if request.contains("/iptv-segment-0.m4s") {
                return .init(file: segment, headers: ["Content-Type": "video/mp4"])
            }
            return .init(file: file, headers: ["Content-Type": "video/mp2t"])
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let proxy = try IPTVPlaybackProxy(
            origin: base.appendingPathComponent(extensionless ? "channel" : hls ? "master.m3u8" : "channel.ts"),
            headers: ["Authorization": "Bearer fixture"],
            formatHint: extensionless && declaresFormat ? .init(container: hls ? "m3u8" : "ts") : .init()
        )
        addTeardownBlock { await proxy.stop() }
        let url = try await proxy.start()
        try await render(url: url)
    }

    private func render(url: URL, sustainedSeconds: TimeInterval = 0) async throws {
        let engine = try PlozzigenVideoEngine()
        engine.configureLiveOutput(.init(isAudible: false))
        defer { engine.stop() }
        let sceneDeadline = ContinuousClock.now + .seconds(5)
        while UIApplication.shared.connectedScenes.isEmpty, ContinuousClock.now < sceneDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.frame = scene.coordinateSpace.bounds
        window.makeKeyAndVisible()
        let video = engine.makeVideoOutputView()
        video.frame = controller.view.bounds
        video.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.addSubview(video)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let started = Date()
        await engine.loadLive(url: url, httpHeaders: [:])
        let deadline = ContinuousClock.now + .seconds(sustainedSeconds > 0 ? 60 : 25)
        while ContinuousClock.now < deadline, engine.liveSnapshot.phase != .failed {
            if engine.liveSnapshot.firstFrameReady, engine.liveSnapshot.position > 0.2 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNotEqual(engine.liveSnapshot.phase, .failed, "The actual production live engine must open this stream")
        XCTAssertTrue(engine.liveSnapshot.firstFrameReady, "Require a rendered frame, not just a successful URL request")
        XCTAssertGreaterThan(engine.liveSnapshot.position, 0.2)
        if sustainedSeconds > 0, engine.liveSnapshot.firstFrameReady {
            let firstFrameSeconds = Date().timeIntervalSince(started)
            let initialPosition = engine.liveSnapshot.position
            let until = Date().addingTimeInterval(sustainedSeconds)
            while Date() < until, engine.liveSnapshot.phase != .failed {
                try await Task.sleep(for: .milliseconds(200))
            }
            let advanced = engine.liveSnapshot.position - initialPosition
            XCTAssertNotEqual(engine.liveSnapshot.phase, .failed)
            XCTAssertGreaterThan(advanced, sustainedSeconds * 0.75, "Playback must keep advancing after startup.")
            print("IPTV_LIVE_PROBE first_frame_seconds=\(firstFrameSeconds) observed_seconds=\(sustainedSeconds) advanced_seconds=\(advanced)")
        }
    }

    private func waitUntil(_ condition: @escaping () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await condition()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let satisfied = await condition()
        XCTAssertTrue(satisfied, "The owned playback request did not reach its expected lifecycle state.")
    }
}

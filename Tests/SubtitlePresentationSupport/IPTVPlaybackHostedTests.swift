import AVFoundation
import AppRuntime
import CoreModels
import EnginePlozzigen
import FeaturePlayback
import Foundation
import ProviderJellyfin
import SwiftUI
import UIKit
import XCTest
@testable import ProviderIPTV

@MainActor
final class IPTVPlaybackHostedTests: XCTestCase {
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
        let destination = try await radioStation().appendingPathComponent("radio.m3u8")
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
        try await checkAudioPlayback(resolver.resolve(locator), expectsRadio: true)
    }

    func testPlayingHLSAudioDoesNotStandInForAnAdvertisedVideoRendition() async throws {
        let url = try await radioStation().appendingPathComponent("video.m3u8")
        try await checkAudioPlayback(url, expectsRadio: false)
    }

    private func radioStation() async throws -> URL {
        let folder = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Fixtures", withExtension: nil))
        let segment = folder.appendingPathComponent("radio.ts")
        let size = try XCTUnwrap(segment.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let server = try IPTVTestHTTPServer { request in
            guard !request.contains("fixture-access") else { return .init(status: 403) }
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

    private func checkAudioPlayback(_ url: URL, expectsRadio: Bool) async throws {
        let engine = try LibraryLiveChannelEngine(engine: PlozzigenVideoEngine())
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        var starts = 0
        var failures: [LiveChannelFailureReport] = []
        window.rootViewController = UIHostingController(rootView: LiveChannelPlayerView(
            channelID: "station", title: "Radio", streamURL: url, logoURL: nil,
            makeEngine: { engine }, onPreviousChannel: {}, onNextChannel: {},
            isFavorite: false, canToggleFavorite: false, onToggleFavorite: {},
            onPlaybackStarted: { starts += 1 }, onPlaybackFailed: { failures.append($0) },
            isAudible: false, countsAsWatching: true
        ).environment(\.scenePhase, .active))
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
    }

    func testMutedFiniteArchiveSeeksAndReturnsToGuideAtEOF() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "iptv", withExtension: "ts", subdirectory: "Fixtures"
        ))
        let size = try XCTUnwrap(file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let server = try IPTVTestHTTPServer { request in
            guard request.lowercased().contains("\r\nx-archive-ticket: fixture\r\n") else {
                return .init(status: 403)
            }
            return .rangedFile(file, size: size, type: "video/mp2t", request: request)
        }
        addTeardownBlock { await server.stop() }
        let url = try await server.start().appendingPathComponent("program.ts")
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
            input: .archive(url: url, httpHeaders: ["X-Archive-Ticket": "fixture"]), logoURL: nil,
            makeEngine: { engine }, onPreviousChannel: {}, onNextChannel: {},
            isFavorite: false, canToggleFavorite: false, onToggleFavorite: {},
            onReturnToGuide: { returns += 1 }, reportingID: UUID(),
            onPlaybackFailed: { failures.append($0) }, isAudible: false,
            program: .init(title: "Recorded program", start: programStart, end: programStart.addingTimeInterval(12))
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
        XCTAssertEqual(engine.duration, 12, accuracy: 1)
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

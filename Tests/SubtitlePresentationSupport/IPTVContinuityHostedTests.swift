import AVFoundation
import CoreModels
import EnginePlozzigen
import Foundation
import ProviderJellyfin
import UIKit
import XCTest
#if os(tvOS)
import SwiftUI
@testable import PlozzFocusHost
#endif
@testable import AppRuntime
@testable import FeaturePlayback
@testable import ProviderIPTV

@MainActor
final class IPTVContinuityHostedTests: XCTestCase {
    func testRollingTransportStreamHLSKeepsPresentingFrames() async throws {
        try await exercise(fragmented: false)
    }

    func testRollingFragmentedHLSKeepsPresentingFrames() async throws {
        try await exercise(fragmented: true, observationSeconds: 60, localRewind: true)
    }

    func testLocalRewindReplaysFramesAfterRollingOriginEviction() async throws {
        try await exercise(fragmented: false, fault: .evictHistory, observationSeconds: 58, localRewind: true)
    }

    func testUsefulProviderWindowStaysNativeWithLocalRewindEnabled() async throws {
        try await exercise(fragmented: false, observationSeconds: 10, localRewind: true, windowSegments: 915)
    }

    #if os(iOS)
    func testLivePiPHandoffKeepsTheNativePlayerRunningAndRestoresItsPolicy() async throws {
        try await exercise(fragmented: false, observationSeconds: 10, localRewind: true, windowSegments: 915) { model in
            let player = try XCTUnwrap(model.engine.nowPlayingPlayer)
            let item = try XCTUnwrap(player.currentItem)
            let presentation = try XCTUnwrap(model.engine as? any PictureInPicturePresentingEngine)
            for automatic in [false, true] {
                model.automaticPiP.readiness = { automatic ? .ready : .disabled }
                @MainActor func startPiP() {
                    presentation.setPictureInPictureActive(true)
                    model.setExternalContinuation(true)
                }
                if !automatic { startPiP() }
                model.handleScenePhase(.inactive)
                XCTAssertEqual(player.audiovisualBackgroundPlaybackPolicy, .continuesIfPossible)
                model.handleScenePhase(.background)
                if automatic { startPiP() }
                let position = player.currentTime().seconds
                let deadline = ContinuousClock.now + .seconds(4)
                while player.currentTime().seconds <= position + 0.25, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(25))
                }
                XCTAssertGreaterThan(player.currentTime().seconds, position + 0.25)
                model.handleScenePhase(.active)
                presentation.setPictureInPictureActive(false)
                model.setExternalContinuation(false)
                XCTAssertEqual(player.audiovisualBackgroundPlaybackPolicy, .automatic)
                XCTAssertTrue(model.engine.nowPlayingPlayer?.currentItem === item)
            }
        }
    }
    #endif

    func testShortNativeHLSWindowRewindsWhilePlayingBeforeOneMinute() async throws {
        try await exercise(fragmented: true, observationSeconds: 12, localRewind: true, windowSegments: 8)
    }

    func testExplicitLiveCushionRetainsRealMediaBehindThePublishedEdge() async throws {
        try await exercise(fragmented: true, buffer: .thirtySeconds)
    }

    func testLongRollingHLSRenewsRepeatedSessionsAndPreservesPauseAcrossBackground() async throws {
        try await exercise(fragmented: true, fault: .longSession, observationSeconds: 330)
    }

    func testRollingHLSRecoversFromADelayedSegment() async throws {
        try await exercise(fragmented: true, fault: .delayedSegment)
    }

    func testRollingHLSRenewsAnExpiredDeliverySession() async throws {
        try await exercise(fragmented: true, fault: .expiredSession)
    }

    func testGuideFailuresDoNotInterruptRollingPlayback() async throws {
        try await exercise(fragmented: true, fault: .guide)
    }

    func testRawTransportStreamRecoversFromAMidstreamDisconnect() async throws {
        try await exercise(fragmented: false, fault: .disconnect, localRewind: true, raw: true)
    }

    func testExplicitRawTransportStreamRewindsToPreviouslyDecodedFrames() async throws {
        try await exercise(fragmented: false, observationSeconds: 58, localRewind: true, raw: true)
    }

    #if os(tvOS)
    func testSDRPreviewDisplayPromotionKeepsDecodingAcrossThreeLiveTransports() async throws {
        for (raw, fragmented) in [(true, false), (false, false), (false, true)] {
            try await exercise(fragmented: fragmented, observationSeconds: 16, raw: raw, checksDisplayPromotion: true)
        }
    }

    func testPlayingRawPreviewExpandsWithoutReopeningAndReplaysPostExpansionFrames() async throws {
        try await exercise(fragmented: false, observationSeconds: 58, localRewind: true, raw: true,
                           promotesPreview: true)
    }

    func testNonTransportSoftwarePreviewChangesRewindRoleWithoutReloading() async throws {
        let media = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "active-picture", withExtension: "webm", subdirectory: "Fixtures"))
        let size = try XCTUnwrap(media.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let server = try IPTVTestHTTPServer { request in
            if request.lowercased().contains("x-plozz-format-probe: 1") {
                return .init(file: media, headers: ["Content-Type": "application/octet-stream"],
                             cutoff: 409, delay: .milliseconds(200), chunkSize: 512)
            }
            return .rangedFile(media, size: size, type: "video/webm", request: request)
        }
        addTeardownBlock { await server.stop() }
        let url = try await server.start().appendingPathComponent("channel")
        for buffer in [LivePlaybackBuffer.automatic, .tenSeconds] {
            let engine = try PlozzigenVideoEngine(liveBufferPreference: { buffer })
            let model = LiveChannelPlayerModel(engine: LibraryLiveChannelEngine(engine: engine),
                input: .stream(url: url, httpHeaders: [:]), preparesRewind: true, isAudible: false)
            defer { model.stop() }
            let started = ContinuousClock.now
            await model.start()
            let deadline = ContinuousClock.now + .seconds(20)
            while !model.hasPresentedFrame, model.failureReport == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(model.hasPresentedFrame)
            print("SOFTWARE_GUIDE buffer=\(buffer) first_picture=\(started.duration(to: .now))")
            XCTAssertEqual(engine.liveSnapshot.route, .software)
            XCTAssertNil(engine.liveSnapshot.seekableRange)
            for enabled in [true, false, true] {
                XCTAssertTrue(model.adoptRewindRole(enabled), "\(buffer): requested rewind \(enabled)")
            }
            model.stop()
            await model.engine.drainTransport()
        }
    }

    func testPlayingShortHLSPreviewExpandsAndReplaysEvictedFramesWithoutReopening() async throws {
        try await exercise(fragmented: false, fault: .evictHistory, observationSeconds: 58, localRewind: true,
                           promotesPreview: true)
    }

    func testMasterPlaylistPreviewFetchesTheSelectedRenditionOnceBeforePlayback() async throws {
        try await exercise(fragmented: false, observationSeconds: 12, localRewind: true,
                           promotesPreview: true, renditionDelay: .milliseconds(80))
    }
    #endif

    func testRawTransportStreamKeepsPresentingFramesWithoutLocalRewind() async throws {
        try await exercise(fragmented: false, raw: true)
    }

    func testConnectionLimitReachesThePlayerWithoutExtraUpstreamRequests() async throws {
        try await assertProviderFailure(
            body: #"{"error":"All active M3U profiles have reached maximum connection limits"}"#,
            status: 503, expected: .conflict
        )
    }

    func testNonVideoSuccessReachesThePlayerWithoutExtraUpstreamRequests() async throws {
        for (body, format) in [
            ("<!DOCTYPE html><html>private</html>", PlaybackFailureDiagnostic.Format.html),
            (#"{"error":"private"}"#, .json), ("<?xml version=\"1.0\"?><error/>", .xml), ("", .empty)
        ] {
            try await assertProviderFailure(body: body, status: 200, expected: .invalidResponse, format: format)
        }
    }

    private func assertProviderFailure(
        body: String, status: Int, expected: AppError, format: PlaybackFailureDiagnostic.Format? = nil
    ) async throws {
        let server = try IPTVTestHTTPServer { _ in
            .init(
                data: Data(body.utf8), status: status,
                headers: ["Content-Type": status == 503 ? "application/json" : "video/mp2t"]
            )
        }
        addTeardownBlock { await server.stop() }
        let origin = try await server.start().appendingPathComponent("live.m3u8")
        let proxy = try IPTVPlaybackProxy(origin: origin, headers: [:])
        addTeardownBlock { await proxy.stop() }
        let url = try await proxy.start()
        let engine = try PlozzigenVideoEngine()
        let model = LiveChannelPlayerModel(engine: engine, streamURL: url, isAudible: false)
        defer { model.stop() }
        await proxy.preconnectDirectLive()
        await model.start()
        let deadline = ContinuousClock.now + .seconds(25)
        while model.failureReport == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let report = try XCTUnwrap(model.failureReport)
        XCTAssertEqual(report.failure, .engine(expected))
        XCTAssertEqual(report.message, format?.nonVideoMessage ?? LiveChannelPlaybackFailure.engineMessage(expected))
        XCTAssertEqual(report.diagnostic?.httpStatus, status)
        if let format { XCTAssertEqual(report.diagnostic?.format, format) }
        let requests = await server.requestCount
        XCTAssertEqual(requests, 1)
        model.stop()
        await proxy.stop()
        await server.stop()
    }

    private func exercise(
        fragmented: Bool, fault: RollingIPTVSource.Fault = .none, observationSeconds: Int = 25,
        buffer: LivePlaybackBuffer = .automatic, localRewind: Bool = false, windowSegments: Int? = nil,
        raw: Bool = false, promotesPreview: Bool = false, checksDisplayPromotion: Bool = false,
        renditionDelay: Duration? = nil,
        whilePlaying: (@MainActor (LiveChannelPlayerModel) async throws -> Void)? = nil
    ) async throws {
        let verifiesLanding = fault == .evictHistory || (raw && localRewind && fault == .none)
        let verifiesShortNativeSeek = windowSegments.map { Double($0 * 2) < 60 } ?? false
        let source = try RollingIPTVSource(
            bundle: Bundle(for: Self.self), fragmented: fragmented, fault: fault, raw: raw,
            windowSegments: windowSegments ?? buffer.seconds.map { Int($0 / 2) + 8 }, renditionDelay: renditionDelay
        )
        XCTAssertGreaterThan(source.durationSeconds, observationSeconds + 30, "The source must not run out during observation.")
        let server = try IPTVTestHTTPServer(
            beforeBodyChunk: { try source.interruptConnectionIfNeeded() },
            respond: { source.response(to: $0) }
        )
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        source.setBase(base)
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("IPTVContinuity")
            .appendingPathComponent(UUID().uuidString)
        let credential = try IPTVCredential(
            mode: .playlist, address: base.appendingPathComponent("playlist.m3u"),
            headers: ["X-Fixture-Account": "private"],
            guideURL: base.appendingPathComponent("guide.xml"),
            guideHeaders: ["X-Fixture-Account": "private"]
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Continuity", deviceID: "fixture", cacheDirectory: cache
        )
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "fixture", credentialRevision: .init(),
                localMediaContext: .init(accountID: "fixture", profileID: "fixture", profileNamespace: nil)
            ), cacheDirectory: cache, guideLoader: ManagedProviderRegistry.iptvGuideLoader
        )
        addTeardownBlock { await provider.teardown() }
        let channels = try await provider.liveTVChannels()
        let channel = try XCTUnwrap(channels.first)
        let lease = try await provider.openLiveTVChannel(id: channel.id)
        addTeardownBlock { await lease.close() }
        guard case .authenticatedHTTP(let locator) = lease.playbackSource else {
            return XCTFail("The real IPTV lease must own an authenticated relay.")
        }
        let url = try await provider.resolveHTTPResource(locator)
        if raw { XCTAssertEqual(url.pathExtension.lowercased(), "ts", "Exercise the declared TS route, not HLS.") }
        let engine = try PlozzigenVideoEngine(liveBufferPreference: { buffer })
        let decoder: any LiveChannelEngine = localRewind ? LibraryLiveChannelEngine(engine: engine) : engine
        let model = LiveChannelPlayerModel(
            engine: decoder, channelID: channel.id,
            input: .stream(url: url, httpHeaders: [:]),
            localRewind: localRewind && !verifiesShortNativeSeek && !promotesPreview,
            preparesRewind: promotesPreview || verifiesShortNativeSeek,
            isAudible: false, allowsDisplayMatching: false
        )
        defer { model.stop() }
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

        let started = ContinuousClock.now
        await model.start()
        #if os(tvOS)
        let expectedRawRoute = LiveChannelEngineRoute.software
        #else
        let expectedRawRoute = LiveChannelEngineRoute.localHLS
        #endif
        if raw {
            XCTAssertEqual(engine.liveSnapshot.route, expectedRawRoute)
            if expectedRawRoute == .localHLS {
                XCTAssertNotNil(engine.nowPlayingPlayer, "The native player must be available before selecting AirPlay.")
            }
        }
        let directFrames = raw && expectedRawRoute == .software ? try HostedPlaybackFrameProbe(view: video) : nil
        defer { directFrames?.close() }
        var capture: (AVPlayerItem, AVPlayerItemVideoOutput)?
        defer { if let capture { capture.0.remove(capture.1) } }
        func decodedFingerprint() -> UInt64? {
            if let directFrames { return directFrames.fingerprint() }
            guard let player = engine.nowPlayingPlayer, let item = player.currentItem else { return nil }
            if capture?.0 !== item {
                if let capture { capture.0.remove(capture.1) }
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ])
                item.add(output)
                capture = (item, output)
            }
            let time = player.currentTime()
            guard let output = capture?.1, output.hasNewPixelBuffer(forItemTime: time),
                  let frame = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return nil }
            return Self.fingerprint(frame)
        }
        var firstFrame: ContinuousClock.Instant?
        var lastFrame = started
        var longestGap: Duration = .zero
        var longGaps = 0
        var changedFrames = 0
        var previewGaps: [Duration] = [], fullscreenGaps: [Duration] = []
        var promotedAt: ContinuousClock.Instant?
        var previewItem: AVPlayerItem?
        var rewindTarget: TimeInterval?
        var historicalFingerprints: Set<UInt64> = []
        var historicalUpperBound = 0
        var couldRewindBeforeOneMinute = false
        var completedGuideRoundTrip = false
        var lastFingerprint: UInt64?
        var position = engine.liveSnapshot.position
        var advancement: TimeInterval = 0
        var guideCheck: Task<Void, Error>?
        defer { guideCheck?.cancel() }
        var pausedAt: ContinuousClock.Instant?
        var resumed = false
        var liveDistances: [Double] = []
        while ContinuousClock.now < (firstFrame.map { $0 + .seconds(observationSeconds) }
            ?? started + .seconds(30 + (buffer.seconds ?? 0))) {
            let now = ContinuousClock.now
            if let fingerprint = decodedFingerprint(), fingerprint != lastFingerprint {
                if firstFrame == nil {
                    firstFrame = now
                    position = engine.liveSnapshot.position
                    source.observedFirstFrame()
                } else {
                    let gap = lastFrame.duration(to: now)
                    longestGap = max(longestGap, gap)
                    if gap >= .seconds(3) { longGaps += 1 }
                    if checksDisplayPromotion, let firstFrame {
                        if let promotedAt, now < promotedAt + .seconds(3) { fullscreenGaps.append(gap) }
                        else if promotedAt == nil, now >= firstFrame + .seconds(3) { previewGaps.append(gap) }
                    }
                }
                lastFrame = now
                lastFingerprint = fingerprint
                changedFrames += 1
                if verifiesShortNativeSeek { historicalFingerprints.insert(fingerprint) }
                let sampleStart = promotesPreview ? 22 : 12
                if verifiesLanding, let firstFrame, now > firstFrame + .seconds(sampleStart),
                   now < firstFrame + .seconds(sampleStart + 4) {
                    if rewindTarget == nil { rewindTarget = engine.liveSnapshot.position }
                    historicalFingerprints.insert(fingerprint)
                    if fault == .evictHistory { historicalUpperBound = Int(source.publishedEdgeSeconds) / 2 }
                }
            }
            let nextPosition = engine.liveSnapshot.position
            if checksDisplayPromotion, promotedAt == nil, let firstFrame, now >= firstFrame + .seconds(6) {
                XCTAssertEqual(model.sourceDynamicRange, .sdr)
                if directFrames == nil { previewItem = try XCTUnwrap(engine.nowPlayingPlayer?.currentItem) }
                promotedAt = now
                model.setDisplayMatchingAllowed(true)
            }
            if promotesPreview, !model.localRewind, let firstFrame, now >= firstFrame + .seconds(6) {
                XCTAssertNil(engine.liveSnapshot.seekableRange)
                let item = engine.nowPlayingPlayer?.currentItem
                await model.changeSource(channelID: channel.id, input: .stream(url: url, httpHeaders: [:]),
                                         localRewind: true)
                if !raw { XCTAssertTrue(engine.nowPlayingPlayer?.currentItem === (try XCTUnwrap(item))) }
                XCTAssertTrue(model.localRewind)
                XCTAssertEqual(source.counts.opens, 1)
            }
            if raw, promotesPreview, !completedGuideRoundTrip, let firstFrame, now >= firstFrame + .seconds(14) {
                completedGuideRoundTrip = true
                let position = engine.liveSnapshot.position
                XCTAssertTrue(model.adoptRewindRole(false), "Back must keep the running software decoder.")
                let deadline = ContinuousClock.now + .seconds(2)
                while engine.liveSnapshot.seekableRange != nil, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertNil(engine.liveSnapshot.seekableRange)
                XCTAssertTrue(model.adoptRewindRole(true), "Select must expand the same ring a second time.")
                XCTAssertGreaterThanOrEqual(engine.liveSnapshot.position, position)
                XCTAssertEqual(source.counts.opens, 1)
            }
            if let range = model.transportSeekRange, range.upperBound - range.lowerBound < 45,
               min(nextPosition, range.upperBound) - range.lowerBound >= 5 {
                couldRewindBeforeOneMinute = true
            }
            if firstFrame != nil { advancement += max(0, nextPosition - position) }
            if firstFrame != nil, let player = engine.nowPlayingPlayer {
                let distance = source.publishedEdgeSeconds - player.currentTime().seconds
                if distance.isFinite { liveDistances.append(distance) }
            }
            position = nextPosition
            if fault == .longSession, let firstFrame {
                if pausedAt == nil, now >= firstFrame + .seconds(75) {
                    XCTAssertTrue(model.canPause, "The fixture must advertise a usable native time-shift window.")
                    model.togglePlayPause()
                    XCTAssertEqual(model.phase, .paused)
                    model.handleScenePhase(.inactive)
                    model.handleScenePhase(.background)
                    pausedAt = now
                } else if let pausedAt, !resumed, now >= pausedAt + .seconds(3) {
                    model.handleScenePhase(.active)
                    XCTAssertFalse(model.intendsPlayback, "Foregrounding must preserve explicit pause intent.")
                    XCTAssertEqual(model.phase, .paused)
                    model.togglePlayPause()
                    resumed = true
                }
            }
            if fault == .guide, guideCheck == nil, let firstFrame, now > firstFrame + .seconds(6) {
                guideCheck = Task { @MainActor in
                    let player = engine.nowPlayingPlayer
                    let initial = try await provider.liveTVGuide(
                        channelIDs: [channel.id], from: Date(timeIntervalSince1970: 100),
                        to: Date(timeIntervalSince1970: 500)
                    )
                    XCTAssertEqual(initial.map(\.title), ["Fixture programme"])
                    for status in [503, 200] {
                        source.failGuide(status: status)
                        do {
                            _ = try await provider.liveTVGuide(
                                channelIDs: [channel.id], from: Date(timeIntervalSince1970: 100),
                                to: Date(timeIntervalSince1970: 500)
                            )
                            XCTFail("A failed or malformed guide must remain an error.")
                        } catch {
                            XCTAssertFalse(error is CancellationError)
                            if status == 503 { XCTAssertEqual(error as? IPTVError, .httpStatus(503)) }
                        }
                    }
                    XCTAssertTrue(engine.nowPlayingPlayer === player)
                }
            }
            if model.failureReport != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        longestGap = max(longestGap, lastFrame.duration(to: .now))
        try await guideCheck?.value
        XCTAssertNotNil(firstFrame, "Readiness or a progressing clock is not a decoded picture.")
        if directFrames != nil, fault == .none, let firstFrame {
            XCTAssertLessThan(started.duration(to: firstFrame), .seconds(4.5))
        }
        XCTAssertNil(model.failureReport)
        if checksDisplayPromotion {
            if let previewItem { XCTAssertTrue(engine.nowPlayingPlayer?.currentItem === previewItem) }
            let before = try XCTUnwrap(previewGaps.max()), after = try XCTUnwrap(fullscreenGaps.max())
            print("GUIDE_PROMOTION raw=\(raw) fragmented=\(fragmented) before=\(before) after=\(after)"
                  + " previewFrames=\(previewGaps.count) fullscreenFrames=\(fullscreenGaps.count)")
            XCTAssertGreaterThan(previewGaps.count, 20)
            XCTAssertGreaterThanOrEqual(fullscreenGaps.count, previewGaps.count - 5)
            XCTAssertLessThan(after, min(.milliseconds(300), before + .milliseconds(100)),
                              "A presentation-only handoff must not stall changing decoded images.")
        }
        XCTAssertTrue(model.hasPresentedFrame)
        XCTAssertEqual(model.manualRetryCount, 0)
        XCTAssertGreaterThan(changedFrames, observationSeconds * 5, "Require changing decoded images across the observation.")
        XCTAssertGreaterThan(advancement, Double(observationSeconds) * 0.72, "Playback must advance throughout observation.")
        if let requested = buffer.seconds {
            XCTAssertFalse(liveDistances.isEmpty)
            let sorted = liveDistances.sorted()
            if !sorted.isEmpty {
                let median = sorted[sorted.count / 2]
                XCTAssertGreaterThanOrEqual(median, requested - 4, "Measure real media distance, not just the option value.")
                XCTAssertLessThan(median, requested + 8)
                print("LIVE_BUFFER requested=\(requested) median_media_distance=\(median)")
            }
            XCTAssertTrue(model.isAtLiveEdge, "The intentional cushion must not appear as a user rewind.")
        }
        // AetherEngine pauses a chunked stream once, for about four seconds, to build a buffer.
        let buffersOnce = raw && expectedRawRoute == .software && fault == .none
        if buffersOnce { XCTAssertLessThanOrEqual(longGaps, 1, "Playback must not keep stopping to buffer.") }
        let gapLimit: Duration = buffersOnce ? .seconds(5)
            : fault == .none || fault == .guide || fault == .evictHistory ? .seconds(3)
            : fault == .disconnect || fault == .longSession ? .seconds(12) : .seconds(8)
        XCTAssertLessThan(longestGap, gapLimit)
        let counts = source.counts
        if renditionDelay != nil { XCTAssertEqual(source.renditionReadsAtFirstMedia, 1) }
        if !raw { XCTAssertGreaterThanOrEqual(counts.sequences, 5) }
        if fault == .longSession {
            XCTAssertEqual(counts.opens, 4, "Three expired sessions must each be renewed exactly once.")
            XCTAssertGreaterThanOrEqual(counts.expired, 3)
            XCTAssertGreaterThanOrEqual(counts.sequences, observationSeconds / 3)
            XCTAssertTrue(resumed)
        } else if fault == .expiredSession {
            XCTAssertEqual(counts.opens, 2, "Only the expired session may re-open the origin.")
            XCTAssertGreaterThan(counts.expired, 0)
        } else if fault == .disconnect {
            XCTAssertTrue(counts.disconnected, "The outage must happen after a presented frame, not during a probe.")
            XCTAssertGreaterThanOrEqual(counts.opens, 2)
            XCTAssertGreaterThan(source.rawJoinSegment, 0, "The second connection must join the stream in progress.")
        } else {
            XCTAssertEqual(counts.opens, 1, "Healthy playback must retain its original delivery session.")
        }
        if fault == .delayedSegment { XCTAssertTrue(counts.delayed) }
        if fault == .guide { XCTAssertNotNil(guideCheck) }
        if verifiesLanding {
            XCTAssertTrue(couldRewindBeforeOneMinute, "Early playable history must not wait for a minute-long window.")
            XCTAssertEqual(engine.liveSnapshot.route, raw ? expectedRawRoute : .localHLS)
            let target = try XCTUnwrap(rewindTarget)
            let upper = try XCTUnwrap(engine.liveSnapshot.seekableRange?.upperBound)
            XCTAssertLessThanOrEqual(try XCTUnwrap(engine.liveSnapshot.seekableRange?.lowerBound), target)
            XCTAssertGreaterThan(historicalFingerprints.count, 2)
            if fault == .evictHistory {
                XCTAssertGreaterThanOrEqual(source.oldestSegment, historicalUpperBound)
                var expired = URLRequest(url: base.appendingPathComponent("live-continuity.ts"))
                expired.setValue("private", forHTTPHeaderField: "X-Fixture-Account")
                let offset = try XCTUnwrap(source.segmentOffset(historicalUpperBound - 1))
                expired.setValue("bytes=\(offset)-\(offset)", forHTTPHeaderField: "Range")
                let (_, response) = try await URLSession.shared.data(for: expired)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 410)
            }

            model.togglePlayPause()
            XCTAssertEqual(model.phase, .paused)
            let paused = engine.liveSnapshot.position
            XCTAssertGreaterThan(paused - target, 10, "The target must be materially behind the departure.")
            let pauseDeadline = ContinuousClock.now + .seconds(18)
            while (!model.canSeekWindow || (engine.liveSnapshot.seekableRange?.upperBound ?? 0) < upper + 2),
                  ContinuousClock.now < pauseDeadline { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertGreaterThanOrEqual(engine.liveSnapshot.seekableRange?.upperBound ?? 0, upper + 2)
            XCTAssertEqual(engine.liveSnapshot.position, paused, accuracy: 1)

            XCTAssertTrue(model.canSeekWindow, "The on-screen rewind control must be available.")
            XCTAssertTrue(try XCTUnwrap(model.transportSeekRange).contains(target),
                          "Sample actual reachable footage, not the oldest-segment eviction margin.")
            model.seek(to: target)
            let seekDeadline = ContinuousClock.now + .seconds(8)
            while abs(engine.liveSnapshot.position - target) > 2, ContinuousClock.now < seekDeadline {
                XCTAssertEqual(model.seekPosition, target, accuracy: 2, "Do not repaint the departure during a seek.")
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(engine.liveSnapshot.position, target, accuracy: 2)
            XCTAssertTrue(engine.isPaused)
            model.togglePlayPause()
            var replayed: Set<UInt64> = []
            let replayDeadline = ContinuousClock.now + .seconds(8)
            while replayed.count < 2, ContinuousClock.now < replayDeadline {
                if abs(engine.liveSnapshot.position - target) < 5, let image = decodedFingerprint(),
                   historicalFingerprints.contains(image) {
                    replayed.insert(image)
                }
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTAssertGreaterThanOrEqual(replayed.count, 2, "Replay must decode previously seen footage, not just move the clock.")
            XCTAssertTrue(model.canGoLive)
            await model.goLive()
            let liveDeadline = ContinuousClock.now + .seconds(5)
            while engine.liveSnapshot.position < paused - 2, ContinuousClock.now < liveDeadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertGreaterThanOrEqual(engine.liveSnapshot.position, paused - 2)
            XCTAssertEqual(source.counts.opens, 1, "Rewind must use the retained session, not reopen the origin.")
        } else if localRewind, fault != .disconnect, !promotesPreview {
            XCTAssertEqual(engine.liveSnapshot.route, .nativeHLS)
            if windowSegments != nil {
                let range = try XCTUnwrap(engine.liveSnapshot.seekableRange)
                XCTAssertTrue(model.canSeekWindow)
                if !verifiesShortNativeSeek {
                    XCTAssertGreaterThanOrEqual(range.upperBound - range.lowerBound, LiveChannelRewindPolicy.maximumLocalSeconds)
                } else {
                    XCTAssertLessThan(range.upperBound - range.lowerBound, 60)
                    let player = try XCTUnwrap(engine.nowPlayingPlayer)
                    let item = try XCTUnwrap(player.currentItem)
                    await model.changeSource(channelID: channel.id, input: .stream(url: url, httpHeaders: [:]),
                                             localRewind: true)
                    XCTAssertTrue(model.localRewind)
                    XCTAssertTrue(engine.nowPlayingPlayer?.currentItem === item,
                                  "Expanding a native-only preview must keep its playing picture and history.")
                    let target = range.lowerBound + 3
                    let departure = player.currentTime().seconds
                    XCTAssertGreaterThan(departure - target, 3)
                    let oldest = try XCTUnwrap(model.transportSeekRange).lowerBound
                    let lag = try XCTUnwrap(model.seekWindowSeconds) - (target - oldest)
                    model.seek(behindLive: lag, coalescing: false)
                    let deadline = ContinuousClock.now + .seconds(5)
                    while abs(player.currentTime().seconds - target) > 1.5, ContinuousClock.now < deadline {
                        XCTAssertEqual(model.seekPosition, target, accuracy: 1.5)
                        try await Task.sleep(for: .milliseconds(30))
                    }
                    XCTAssertEqual(player.currentTime().seconds, target, accuracy: 1.5)
                    let landed = player.currentTime().seconds
                    var earlierFrames: Set<UInt64> = []
                    let resumedDeadline = ContinuousClock.now + .seconds(6)
                    while (engine.liveSnapshot.seekableRange?.upperBound ?? 0) < range.upperBound + 2
                            || player.currentTime().seconds < landed + 2 || earlierFrames.count < 2 {
                        guard ContinuousClock.now < resumedDeadline else { break }
                        XCTAssertEqual(model.behindLiveSeconds, lag, accuracy: 1.25,
                                       "Publishing another segment must not move the playing picture backward.")
                        if let image = decodedFingerprint(), historicalFingerprints.contains(image) { earlierFrames.insert(image) }
                        try await Task.sleep(for: .milliseconds(30))
                    }
                    XCTAssertGreaterThanOrEqual(player.currentTime().seconds, landed + 2)
                    XCTAssertGreaterThanOrEqual(engine.liveSnapshot.seekableRange?.upperBound ?? 0, range.upperBound + 2)
                    XCTAssertGreaterThanOrEqual(earlierFrames.count, 2)
                    XCTAssertFalse(engine.isPaused)
                }
            }
        } else if localRewind {
            XCTAssertEqual(engine.liveSnapshot.route, raw ? expectedRawRoute : .localHLS)
            XCTAssertNotNil(engine.liveSnapshot.seekableRange)
        }
        try await whilePlaying?(model)
        print("IPTV_CONTINUITY fragmented=\(fragmented) fault=\(fault.rawValue)"
            + " first_frame=\(firstFrame.map { started.duration(to: $0) } ?? .zero)"
            + " observed_seconds=\(observationSeconds)"
            + " changed_frames=\(changedFrames) advanced=\(advancement) longest_gap=\(longestGap)"
            + " opens=\(counts.opens) sequences=\(counts.sequences)")
        model.stop()
        await model.engine.drainTransport()
        XCTAssertNil(engine.liveSnapshot.seekableRange)
        await lease.close()
        let cleanupDeadline = ContinuousClock.now + .seconds(5)
        while await server.activeRequestCount != 0, ContinuousClock.now < cleanupDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let remaining = await server.activeRequestCount
        XCTAssertEqual(remaining, 0)
        XCTAssertNil(PlaybackDeliveryFailure.state(for: url))
    }

    private static func fingerprint(_ buffer: CVPixelBuffer) -> UInt64 {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return 0 }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var result: UInt64 = 14_695_981_039_346_656_037
        for row in Swift.stride(from: 0, to: CVPixelBufferGetHeight(buffer), by: 8) {
            for column in Swift.stride(from: 0, to: CVPixelBufferGetWidth(buffer) * 4, by: 32) {
                result = (result ^ UInt64(bytes[row * stride + column])) &* 1_099_511_628_211
            }
        }
        return result
    }
}

@MainActor
final class LiveTuneTimingHostedTests: XCTestCase {
    func testRawTransport() async throws { try await compare("raw-ts", raw: true, fragmented: false) }
    func testRollingTransportHLS() async throws { try await compare("hls-ts", raw: false, fragmented: false) }
    func testRollingFragmentedHLS() async throws { try await compare("hls-fmp4", raw: false, fragmented: true) }
    func testMasterTransportHLS() async throws {
        try await compare("hls-master-ts", raw: false, fragmented: false, renditionDelay: .milliseconds(80))
    }

    #if os(tvOS)
    func testIPTVLab() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["PLOZZ_IPTV_LAB_URL"] else {
            throw XCTSkip("Set PLOZZ_IPTV_LAB_URL to run the IPTV lab.")
        }
        guard let base = URL(string: address), let host = base.host, let port = base.port,
              (1...65535).contains(port), address == "http://\(host):\(port)" || address == "http://\(host):\(port)/"
        else { return XCTFail("Expected an HTTP lab root with an explicit port") }
        let octets = host.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4, octets.map(String.init).joined(separator: ".") == host,
              octets[0] == 127 || octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1]))
              || (octets[0] == 192 && octets[1] == 168)
        else { return XCTFail("Expected a private or loopback IPv4 address") }
        guard let pairs = Int(env["PLOZZ_TUNE_PAIRS"] ?? "1"), (1...30).contains(pairs),
              let seconds = Int(env["PLOZZ_IPTV_LAB_SECONDS"] ?? "12"), (12...3600).contains(seconds)
        else { return XCTFail("Expected 1...30 pairs and 12...3600 seconds per tune") }

        let usePublic = env["PLOZZ_IPTV_LAB_PUBLIC"] == "1"
        let playlist = base.appendingPathComponent(usePublic ? "public.m3u" : "playlist.m3u")
        let credential = try IPTVCredential(mode: .playlist, address: playlist)
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        addTeardownBlock {
            let deadline = ContinuousClock.now + .seconds(5)
            while true {
                let catalogs = try IPTVCatalogStorage.catalogs(in: cache)
                if catalogs.isEmpty { break }
                try IPTVCatalogStorage.removeUnreferenced(catalogs, retaining: [], removed: [credential.identity],
                                                        retryAfterClose: {})
                guard ContinuousClock.now < deadline else { return XCTFail("IPTV lab catalogue still open") }
                try await Task.sleep(for: .milliseconds(20))
            }
            try FileManager.default.removeItem(at: cache)
        }
        var stage = "sign-in"
        do {
            let session = try await IPTVProvider.signIn(credential: credential, name: "Lab", deviceID: "fixture",
                                                        cacheDirectory: cache)
            let provider = try IPTVProvider(
                context: .init(session: session, accountID: "fixture", credentialRevision: .init(),
                               localMediaContext: .init(accountID: "fixture", profileID: "fixture", profileNamespace: nil)),
                cacheDirectory: cache, guideLoader: ManagedProviderRegistry.iptvGuideLoader
            )
            do {
                try await exerciseLab(provider)
            } catch {
                await provider.teardown()
                throw error
            }
            await provider.teardown()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            XCTFail("IPTV lab failed during \(stage): \(type(of: error))")
        }

        func exerciseLab(_ provider: IPTVProvider) async throws {
            stage = "lineup"
            let lineup = try await provider.liveTVChannels()
            let channels = lineup.prefix(usePublic ? 3 : 2)
            guard lineup.count == (usePublic ? 3 : Int(env["PLOZZ_IPTV_LAB_CHANNELS"] ?? "500")),
                  channels.count == (usePublic ? 3 : 2), !channels.contains(where: \.isRadio),
                  usePublic || (channels.map(\.name) == ["Lab 00001", "Lab 00002"]
                                && channels.allSatisfy { $0.groups.contains("Lab 01") })
            else { return XCTFail("Unexpected IPTV lab lineup") }
            if !usePublic {
                stage = "guide"
                let now = Date()
                let start = ContinuousClock.now
                let ids = lineup.prefix(10).map(\.id)
                let programmes = try await provider.liveTVGuide(channelIDs: ids, from: now, to: now.addingTimeInterval(3600))
                XCTAssertEqual(Set(programmes.map(\.channelID)), Set(ids.prefix(9)))
                print("IPTV_GUIDE channels=\(lineup.count) fetch=\(start.duration(to: .now))")
            }
            for pair in 0..<pairs {
                for (index, channel) in channels.enumerated() {
                    let format = "\(usePublic ? "public" : "lab")-\(index + 1)"
                    stage = "\(format) pair \(pair)"
                    try await Self.measure(format, channelID: channel.id, pair: pair, rewind: true,
                                           observeSeconds: seconds) {
                        try await Self.openIPTV(provider, channelID: channel.id)
                    }
                }
            }
            stage = "guide travel"
            let hls = try XCTUnwrap(usePublic ? channels.first : channels.last)
            let (lease, stream) = try await Self.openIPTV(provider, channelID: hls.id)
            try await measureGuideTravel(stream)
            await lease.close()
        }
    }

    private func measureGuideTravel(_ stream: URL) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let engine = LibraryLiveChannelEngine(engine: try PlozzigenVideoEngine(liveBufferPreference: { .automatic }))
        let fixture = LargeNativeNavigationFixture(lab: .init(url: stream, engine: engine))
        window.rootViewController = UIHostingController(rootView: fixture.environment(\.scenePhase, .active))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let passed = await fixture.measureGuideTravel()
        engine.stop()
        await engine.drainTransport()
        XCTAssertTrue(passed, "Guide focus and live playback must continue together")
    }
    #endif

    private func compare(_ format: String, raw: Bool, fragmented: Bool, renditionDelay: Duration? = nil) async throws {
        let env = ProcessInfo.processInfo.environment
        guard let requested = env["PLOZZ_TUNE_PAIRS"] else {
            throw XCTSkip("Set PLOZZ_TUNE_PAIRS to run the live tune timing comparison.")
        }
        let count = Int(requested)
        let start = Int(env["PLOZZ_TUNE_FIRST_PAIR"] ?? "0")
        guard let count, (1...30).contains(count), let start, (0...100).contains(start) else {
            return XCTFail("Invalid paired tune range")
        }
        for pair in start..<(start + count) {
            for rewind in (pair.isMultiple(of: 2) ? [false, true] : [true, false]) {
                try await sample(format, raw: raw, fragmented: fragmented, pair: pair, rewind: rewind,
                                 renditionDelay: renditionDelay)
            }
        }
    }

    private func sample(_ format: String, raw: Bool, fragmented: Bool, pair: Int, rewind: Bool,
                        renditionDelay: Duration?) async throws {
        let source = try RollingIPTVSource(bundle: Bundle(for: Self.self), fragmented: fragmented,
                                           fault: .none, raw: raw, renditionDelay: renditionDelay)
        let server = try IPTVTestHTTPServer { source.response(to: $0) }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        source.setBase(base)
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let credential = try IPTVCredential(mode: .playlist, address: base.appendingPathComponent("playlist.m3u"),
                                            headers: ["X-Fixture-Account": "private"])
        let session = try await IPTVProvider.signIn(credential: credential, name: "Timing", deviceID: "fixture",
                                                    cacheDirectory: cache)
        let provider = try IPTVProvider(context: .init(session: session, accountID: "fixture", credentialRevision: .init(),
                                                      localMediaContext: .init(accountID: "fixture", profileID: "fixture",
                                                                               profileNamespace: nil)),
                                       cacheDirectory: cache, guideLoader: ManagedProviderRegistry.iptvGuideLoader)
        addTeardownBlock { await provider.teardown() }
        let channels = try await provider.liveTVChannels()
        let channel = try XCTUnwrap(channels.first)
        try await Self.measure(format, channelID: channel.id, pair: pair, rewind: rewind) {
            try await Self.openIPTV(provider, channelID: channel.id)
        }
        XCTAssertEqual(source.counts.opens, 1)
        await provider.teardown()
        await server.stop()
    }

    private static func openIPTV(_ provider: IPTVProvider, channelID: String) async throws -> (any LiveTVStreamLease, URL) {
        let lease = try await provider.openLiveTVChannel(id: channelID)
        do {
            guard case .authenticatedHTTP(let locator) = lease.playbackSource else { throw AppError.invalidResponse }
            return (lease, try await provider.resolveHTTPResource(locator))
        } catch {
            await lease.close()
            throw error
        }
    }

    fileprivate static func measure(
        _ format: String, channelID: String, pair: Int, rewind: Bool, observeSeconds: Int = 4,
        open: () async throws -> (any LiveTVStreamLease, URL)
    ) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.frame = scene.coordinateSpace.bounds
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }

        let selected = ContinuousClock.now
        let (lease, url) = try await open()
        await lease.preconnectIfSupported()
        do {
            try await observe(format, channelID: channelID, pair: pair, rewind: rewind,
                              url: url, selected: selected, observeSeconds: observeSeconds, controller: controller)
        } catch {
            await lease.close()
            throw error
        }
        await lease.close()
    }

    private static func observe(_ format: String, channelID: String, pair: Int, rewind: Bool, url: URL,
                                selected: ContinuousClock.Instant, observeSeconds: Int,
                                controller: UIViewController) async throws {
        let engine = try PlozzigenVideoEngine(liveBufferPreference: { .automatic })
        let preview = ProcessInfo.processInfo.environment["PLOZZ_TUNE_PREVIEWS"] == "1"
        let model = LiveChannelPlayerModel(engine: LibraryLiveChannelEngine(engine: engine), channelID: channelID,
                                           input: .stream(url: url, httpHeaders: [:]), localRewind: rewind && !preview,
                                           preparesRewind: rewind && preview,
                                           isAudible: false, allowsDisplayMatching: false)
        defer { model.stop() }
        let view = engine.makeVideoOutputView()
        view.frame = controller.view.bounds
        controller.view.addSubview(view)
        let engineStart = ContinuousClock.now
        await model.start()
        let probe = try HostedPlaybackFrameProbe(view: view)
        defer { probe.close() }
        var first: ContinuousClock.Instant?
        var last: ContinuousClock.Instant?
        var lastImage: UInt64?
        var motion: ContinuousClock.Instant?
        var gap = Duration.zero
        var frames = 0
        var stalls = 0
        var rebuffers = 0
        var previousPhase: PlaybackDiagnosticJournal.Phase?
        engine.onDiagnosticPhaseChanged = { phase in
            guard first != nil, phase != previousPhase else { return }
            previousPhase = phase
            if phase == .stalled { stalls += 1 }
            if phase == .rebuffering { rebuffers += 1 }
        }
        defer { engine.onDiagnosticPhaseChanged = nil }
        while ContinuousClock.now < (first.map { $0 + .seconds(observeSeconds) } ?? selected + .seconds(35)),
              model.failureReport == nil {
            if let image = probe.fingerprint(), image != lastImage {
                let now = ContinuousClock.now
                if first == nil { first = now }
                if frames == 1 { motion = now }
                if let last { gap = max(gap, last.duration(to: now)) }
                last = now
                lastImage = image
                frames += 1
            }
            try await Task.sleep(for: .milliseconds(16))
        }
        if let last { gap = max(gap, last.duration(to: .now)) }
        XCTAssertTrue(model.failureReport == nil, "Playback failed: \(format) pair \(pair), rewind \(rewind)")
        let picture = try XCTUnwrap(first, "No decoded picture: \(format) pair \(pair), rewind \(rewind)")
        XCTAssertGreaterThan(frames, 5, "Require moving video")
        let moving = try XCTUnwrap(motion)
        func milliseconds(_ d: Duration) -> Double {
            Double(d.components.seconds) * 1_000 + Double(d.components.attoseconds) / 1e15
        }
        let snapshot = engine.liveSnapshot
        let edge = snapshot.isAtLiveEdge.map { String($0) } ?? "unknown"
        let behind = snapshot.behindLiveSeconds.map { String($0) } ?? "unknown"
        print("LIVE_TUNE format=\(format) pair=\(pair) rewind=\(rewind) route=\(snapshot.route)"
              + " select_ms=\(milliseconds(selected.duration(to: picture)))"
              + " engine_ms=\(milliseconds(engineStart.duration(to: picture)))"
              + " gap_ms=\(milliseconds(gap)) frames=\(frames) preview=\(preview)"
              + " motion_ms=\(milliseconds(selected.duration(to: moving)))"
              + " stalls=\(stalls) rebuffers=\(rebuffers) at_live_edge=\(edge) behind_live_s=\(behind)")
        model.stop()
        await model.engine.drainTransport()
    }
}

@MainActor
final class InternalLiveTuneHostedTests: XCTestCase {
    func testJellyfinChannelSelectionAndReopen() async throws {
        guard let address = ProcessInfo.processInfo.environment["PLOZZ_LIVE_TV_BROKER"] else {
            throw XCTSkip("An authorized internal Live TV broker is required.")
        }
        let broker = try XCTUnwrap(URL(string: address))
        guard broker.scheme == "http", broker.host == "127.0.0.1", broker.user == nil,
              broker.password == nil, broker.query == nil else { throw AppError.invalidResponse }
        struct Access: Decodable {
            let serverID, userID, username, deviceID, token: String
            let baseURL: URL
            let itemIDs: [String]
        }
        let accessSession = URLSession(configuration: .ephemeral)
        defer { accessSession.invalidateAndCancel() }
        let (data, response) = try await accessSession.data(for: URLRequest(
            url: broker.appendingPathComponent("jellyfin"), timeoutInterval: 10
        ))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AppError.invalidResponse }
        let access = try JSONDecoder().decode(Access.self, from: data)
        guard (1...2).contains(access.itemIDs.count), Set(access.itemIDs).count == access.itemIDs.count,
              ["https", "http"].contains(access.baseURL.scheme), access.baseURL.host != nil,
              access.baseURL.user == nil, access.baseURL.password == nil, access.baseURL.query == nil,
              !access.token.isEmpty else { throw AppError.invalidResponse }
        let provider = JellyfinProvider(session: .init(
            server: .init(id: access.serverID, name: "Internal Live TV", baseURL: access.baseURL, provider: .jellyfin),
            userID: access.userID, userName: access.username, deviceID: access.deviceID, accessToken: access.token
        ))
        addTeardownBlock { await provider.teardown() }
        let resolver = ManagedAuthenticatedHTTPResolver()
        resolver.configure { _ in
            .init(provider: .jellyfin, accountID: provider.accountID, credentialRevision: provider.credentialRevision,
                  baseURL: access.baseURL, token: access.token, originProvider: provider)
        }
        let channels = try await provider.liveTVChannels()
        for id in access.itemIDs where !channels.contains(where: { $0.id == id && !$0.isRadio }) {
            XCTFail("An approved video channel is not available")
            return
        }
        for pair in 0..<4 {
            for (index, id) in access.itemIDs.enumerated() {
                for rewind in ((pair + index).isMultiple(of: 2) ? [false, true] : [true, false]) {
                    try await LiveTuneTimingHostedTests.measure("jellyfin-\(index + 1)", channelID: id,
                                                               pair: pair, rewind: rewind, observeSeconds: 12) {
                        let lease = try await provider.openLiveTVChannel(id: id)
                        do {
                            guard case .authenticatedHTTP(let locator) = lease.playbackSource else { throw AppError.invalidResponse }
                            return (lease, try await resolver.resolve(locator))
                        } catch {
                            await lease.close()
                            throw error
                        }
                    }
                }
            }
        }
    }
}

final class RollingIPTVSource: @unchecked Sendable {
    enum Fault: String { case none, delayedSegment, expiredSession, guide, disconnect, longSession, evictHistory }
    private let lock = NSLock()
    private let fault: Fault
    private let raw: Bool
    private let media: URL
    private let mediaBytes: Int
    private let map: String?
    private let segments: [[String]]
    private let rawSegmentOffsets: [Int]
    private let windowSegments: Int
    private let renditionDelay: Duration?
    private var renditionReads = 0
    private var initialRenditionReads: Int?
    var renditionReadsAtFirstMedia: Int? { lock.withLock { initialRenditionReads } }
    private var publishedEnd = 0
    private var lastRawSegment = 0
    private var base: URL?
    private var started: TimeInterval?
    private var opens = 0
    private var expired = 0
    private var delayed = false
    private var disconnected = false
    private var interruptionAt: TimeInterval?
    private var sequences: Set<Int> = []
    private var guideFailure: Int?
    var durationSeconds: Int { segments.count * 2 }
    var publishedEdgeSeconds: Double { lock.withLock { Double(publishedEnd * 2) } }
    var rawJoinSegment: Int { lock.withLock { lastRawSegment } }
    var oldestSegment: Int { lock.withLock { max(0, publishedEnd - windowSegments) } }
    func segmentOffset(_ index: Int) -> Int? {
        rawSegmentOffsets.indices.contains(index) ? rawSegmentOffsets[index] : nil
    }

    init(bundle: Bundle, fragmented: Bool, fault: Fault, raw: Bool, windowSegments: Int? = nil,
         renditionDelay: Duration? = nil) throws {
        self.fault = fault
        self.raw = raw
        self.renditionDelay = renditionDelay
        self.windowSegments = windowSegments ?? (fault == .longSession ? 8 : 4)
        media = try XCTUnwrap(bundle.url(
            forResource: "live-continuity", withExtension: fragmented ? "mp4" : "ts", subdirectory: "Fixtures"
        ))
        mediaBytes = try XCTUnwrap(media.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let playlist = try XCTUnwrap(bundle.url(
            forResource: fragmented ? "live-continuity-fmp4" : "live-continuity-ts",
            withExtension: "m3u8", subdirectory: "Fixtures"
        ))
        let lines = try String(contentsOf: playlist, encoding: .utf8).components(separatedBy: .newlines)
        map = lines.first { $0.hasPrefix("#EXT-X-MAP:") }
        segments = lines.indices.filter { lines[$0].hasPrefix("#EXTINF:") }.map { Array(lines[$0...($0 + 2)]) }
        rawSegmentOffsets = try raw || fault == .evictHistory ? segments.map { segment in
            let line = try XCTUnwrap(segment.first { $0.hasPrefix("#EXT-X-BYTERANGE:") })
            let offset = try XCTUnwrap(line.split(separator: "@").dropFirst().first)
            return try XCTUnwrap(Int(offset))
        } : []
    }

    func setBase(_ value: URL) { lock.withLock { base = value } }
    func failGuide(status: Int) { lock.withLock { guideFailure = status } }
    func observedFirstFrame() {
        lock.withLock { interruptionAt = ProcessInfo.processInfo.systemUptime + 6 }
    }
    func interruptConnectionIfNeeded() throws {
        try lock.withLock {
            if fault == .disconnect, !disconnected, let interruptionAt,
               ProcessInfo.processInfo.systemUptime >= interruptionAt {
                disconnected = true
                throw URLError(.networkConnectionLost)
            }
        }
    }
    var counts: (opens: Int, expired: Int, delayed: Bool, disconnected: Bool, sequences: Int) {
        lock.withLock { (opens, expired, delayed, disconnected, sequences.count) }
    }

    func response(to request: String) -> IPTVTestHTTPServer.Response {
        lock.withLock {
            guard request.lowercased().contains("x-fixture-account: private"), let base else {
                return .init(status: 403)
            }
            if request.contains("/playlist.m3u ") {
                return .init(data: Data("""
                #EXTM3U
                #EXTINF:-1 tvg-id="fixture",Fixture
                \(base.appendingPathComponent(raw ? "raw.ts" : "entry.m3u8").absoluteString)

                """.utf8))
            }
            if request.contains("/guide.xml ") {
                if let guideFailure {
                    return .init(data: Data("not an XMLTV document".utf8), status: guideFailure)
                }
                return .init(data: Data("""
                <tv><channel id="fixture"><display-name>Fixture</display-name></channel>
                <programme channel="fixture" start="19700101000140 +0000" stop="19700101000640 +0000">
                <title>Fixture programme</title></programme></tv>
                """.utf8), headers: ["Cache-Control": "no-store"])
            }
            if request.contains("/raw.ts ") {
                opens += 1
                let now = ProcessInfo.processInfo.systemUptime
                let start = started ?? now
                started = start
                let index = Int((now - start) / 2)
                guard rawSegmentOffsets.indices.contains(index) else { return .init(status: 410) }
                lastRawSegment = index
                return .init(
                    file: media, headers: ["Content-Type": "video/mp2t"], delay: .seconds(2),
                    range: rawSegmentOffsets[index]..<mediaBytes, chunkSize: mediaBytes / segments.count
                )
            }
            if request.contains("/entry.m3u8 ") {
                opens += 1
                return .init(status: 302, headers: ["Location": base.appendingPathComponent("session-\(opens).m3u8").absoluteString])
            }
            let now = ProcessInfo.processInfo.systemUptime
            if request.contains(".m3u8 ") {
                if renditionDelay != nil, request.contains("/session-") {
                    return .init(data: Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=400000,RESOLUTION=160x90\nrendition.m3u8\n".utf8),
                                 headers: ["Content-Type": "application/vnd.apple.mpegurl"])
                }
                if renditionDelay != nil { renditionReads += 1 }
                if started == nil { started = now }
                let elapsed = now - (started ?? now)
                if fault == .expiredSession, let interruptionAt, now >= interruptionAt,
                   request.contains("/session-1.m3u8 ") {
                    expired += 1
                    return .init(status: 403)
                }
                if fault == .longSession, let interruptionAt {
                    for (index, seconds) in [30.0, 120.0, 240.0].enumerated()
                        where now >= interruptionAt - 6 + seconds
                            && request.contains("/session-\(index + 1).m3u8 ") {
                        expired += 1
                        return .init(status: 403)
                    }
                }
                // AVPlayer holds back three live segments, so pausing needs a
                // longer window.
                let next = windowSegments + Int(elapsed / 2)
                let cyclesFixture = windowSegments > segments.count
                let end = cyclesFixture ? next : min(segments.count, next)
                publishedEnd = end
                let first = max(0, end - windowSegments)
                sequences.insert(first)
                var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:2", "#EXT-X-MEDIA-SEQUENCE:\(first)"]
                if let map { lines.append(map) }
                if cyclesFixture {
                    lines.append("#EXT-X-DISCONTINUITY-SEQUENCE:\(max(0, first - 1) / segments.count)")
                    for index in first..<end {
                        if index > 0, index.isMultiple(of: segments.count) { lines.append("#EXT-X-DISCONTINUITY") }
                        lines += segments[index % segments.count]
                    }
                } else {
                    lines += segments[first..<end].flatMap { $0 }
                }
                return .init(
                    data: Data((lines.joined(separator: "\n") + "\n").utf8),
                    headers: ["Content-Type": "application/vnd.apple.mpegurl", "Cache-Control": "no-store"],
                    headerDelay: renditionDelay ?? .zero
                )
            }
            guard request.contains("/live-continuity.") else { return .init(status: 404) }
            if initialRenditionReads == nil { initialRenditionReads = renditionReads }
            let rangeHeader = request.components(separatedBy: "\r\n")
                .first { $0.lowercased().hasPrefix("range: bytes=") }
            let numbers = rangeHeader?.split(separator: "=").last?.split(separator: "-", omittingEmptySubsequences: false)
            guard let numbers, numbers.count == 2, let lower = Int(numbers[0]), let upper = Int(numbers[1]),
                  lower >= 0, upper >= lower, upper < Int.max else { return .init(status: 416) }
            if fault == .evictHistory, lower < rawSegmentOffsets[max(0, publishedEnd - windowSegments)] {
                return .init(status: 410)
            }
            let injectDelay = fault == .delayedSegment && !delayed && interruptionAt.map { now >= $0 } == true
            if injectDelay { delayed = true }
            return .init(
                file: media, status: 206, headers: [
                    "Content-Type": map == nil ? "video/mp2t" : "video/mp4",
                    "Content-Range": "bytes \(lower)-\(upper)/\(mediaBytes)"
                ],
                headerDelay: injectDelay ? .seconds(5) : .zero, range: lower..<(upper + 1)
            )
        }
    }
}

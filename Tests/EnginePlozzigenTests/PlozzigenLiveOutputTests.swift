import AetherEngine
import CoreModels
import FeaturePlayback
import XCTest
@testable import EnginePlozzigen

final class PlozzigenLiveOutputTests: XCTestCase {
    @MainActor
    func testFirstFrameReleasesChannelAudioWithoutWaitingForProgressReporting() async throws {
        let url = try XCTUnwrap(Bundle.module.url(
            forResource: "no-chapters", withExtension: "mp4", subdirectory: "Fixtures"
        ))
        let decoder = try PlozzigenVideoEngine()
        let channel = LibraryLiveChannelEngine(engine: decoder)
        defer { channel.stop() }
        var readinessChanges = 0
        channel.onLiveOutputReadinessChanged = { readinessChanges += 1 }
        await channel.load(
            request: PlaybackRequest(item: .init(id: "channel", title: "Fixture", kind: .movie), streamURL: url),
            startPosition: 0
        )
        let deadline = ContinuousClock.now + .seconds(20)
        while !channel.hasPresentedVideoFrame, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(channel.hasPresentedVideoFrame)
        let audioDeadline = ContinuousClock.now + .seconds(1)
        while readinessChanges == 0, ContinuousClock.now < audioDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(readinessChanges, 1, "The initially muted output must become audible at first-frame readiness.")
        channel.stop()
        await channel.drainTransport()
    }

    func testEveryCushionPreservesRoutingStorageAndAudioPolicy() throws {
        for path in ["live.ts", "live.m3u8"] {
            let url = try XCTUnwrap(URL(string: "https://example.invalid/\(path)"))
            for buffer in LivePlaybackBuffer.allCases {
                let options = PlozzigenVideoEngine.liveLoadOptions(
                    httpHeaders: ["X-Fixture": "live"], url: url, buffer: buffer
                )
                XCTAssertEqual(options.liveEdgeCushionSeconds, buffer.seconds)
                XCTAssertTrue(options.isLive)
                XCTAssertEqual(options.nativeRemoteHLS, path.hasSuffix("m3u8"))
                XCTAssertEqual(options.objectAudioRendering, .off)
                XCTAssertNil(options.forwardBufferSegments)
                XCTAssertNil(options.sessionCacheByteBudget)
                XCTAssertNil(options.dvrWindowSeconds)
                XCTAssertEqual(options.softwarePacketCacheStorage, .automatic)
            }
        }
    }

    @MainActor
    func testCushionAndStartupAllowanceAreSampledTogetherForEachLoadAndResetOnStop() throws {
        var preference = LivePlaybackBuffer.automatic
        let engine = try PlozzigenVideoEngine(liveBufferPreference: { preference })
        defer { engine.stop() }
        XCTAssertEqual(engine.liveStartupBuffer, .automatic)
        XCTAssertNil(engine.liveLoadOptions(httpHeaders: [:]).liveEdgeCushionSeconds)
        preference = .fortyFiveSeconds
        let options = engine.liveLoadOptions(httpHeaders: [:])
        XCTAssertEqual(options.liveEdgeCushionSeconds, 45)
        XCTAssertEqual(engine.liveStartupBuffer, .fortyFiveSeconds)
        preference = .tenSeconds
        XCTAssertEqual(engine.liveStartupBuffer, .fortyFiveSeconds)
        XCTAssertEqual(options.liveEdgeCushionSeconds, 45)
        XCTAssertEqual(engine.liveLoadOptions(httpHeaders: [:]).liveEdgeCushionSeconds, 10)
        XCTAssertEqual(engine.liveStartupBuffer, .tenSeconds)
        engine.stop()
        XCTAssertEqual(engine.liveStartupBuffer, .automatic)
        XCTAssertNil(try PlozzigenVideoEngine().liveLoadOptions(httpHeaders: [:]).liveEdgeCushionSeconds)
    }

    func testRawTransportStreamsDoNotUseTheHLSOnlyNativeBypass() throws {
        for suffix in ["ts", "m2ts", "mts", "TS"] {
            let url = try XCTUnwrap(URL(string: "http://127.0.0.1/opaque.\(suffix)"))
            let options = PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], url: url)
            XCTAssertTrue(options.isLive)
            XCTAssertEqual(options.objectAudioRendering, .off)
            XCTAssertFalse(options.nativeRemoteHLS, suffix)
            XCTAssertEqual(options.liveJoinProfile, .fastZap, suffix)
        }
        let playlist = try XCTUnwrap(URL(string: "http://127.0.0.1/opaque.m3u8"))
        XCTAssertTrue(PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], url: playlist).nativeRemoteHLS)
        let opaque = try XCTUnwrap(URL(string: "http://127.0.0.1/extensionless"))
        XCTAssertFalse(PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], url: opaque).nativeRemoteHLS)
        let detected = PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], url: opaque, sourceFormat: .hls)
        XCTAssertTrue(detected.nativeRemoteHLS)
        XCTAssertEqual(detected.objectAudioRendering, .off)
        XCTAssertEqual(detected.liveJoinProfile, .standard)
    }

    func testSystemDisplayIngestsOwnedIPTVRelayButPreservesDirectHLSForPhoneAndReachableOrigins() throws {
        let relay = try XCTUnwrap(URL(string: "http://127.0.0.1:12345/\(UUID())/channel"))
        _ = PlaybackDeliveryFailure.register(loopbackURL: relay)
        defer { PlaybackDeliveryFailure.unregister(loopbackURL: relay) }
        let origin = try XCTUnwrap(URL(string: "https://example.invalid/live.m3u8"))
        let external = PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], url: relay, sourceFormat: .hls, usesSystemLiveVideoPresentation: true)
        XCTAssertFalse(external.nativeRemoteHLS)
        XCTAssertNil(external.dvrWindowSeconds)
        XCTAssertEqual(external.liveJoinProfile, .fastZap)
        XCTAssertTrue(external.liveFastJoin)
        XCTAssertFalse(external.upscalesLowResolutionVideo)
        let buffered = PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], url: relay, sourceFormat: .hls, usesSystemLiveVideoPresentation: true,
            buffer: .tenSeconds, videoUpscaling: .standard)
        XCTAssertEqual(buffered.liveEdgeCushionSeconds, 10)
        XCTAssertEqual(buffered.liveJoinProfile, .standard)
        XCTAssertFalse(buffered.liveFastJoin)
        XCTAssertFalse(buffered.upscalesFullHDVideo)
        XCTAssertTrue(PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], url: relay, sourceFormat: .hls).nativeRemoteHLS)
        XCTAssertTrue(PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], url: origin, usesSystemLiveVideoPresentation: true).nativeRemoteHLS)
    }

    func testOnlyAutomaticFullscreenHLSIngestWaitsForMoreStartupMedia() throws {
        let watch = PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], sourceFormat: .hls, localRewind: true, ingestHLS: true, buffer: .automatic
        )
        let grace = try XCTUnwrap(watch.liveStartupGraceSeconds)
        XCTAssertGreaterThan(grace, 0)
        XCTAssertLessThan(grace, 0.1)

        let preview = PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], sourceFormat: .hls, preparesRewind: true, ingestHLS: true, buffer: .automatic
        )
        XCTAssertFalse(preview.nativeRemoteHLS)
        XCTAssertNil(preview.liveStartupGraceSeconds)
    }

    func testOnlyOwnedLocalRewindRequestsRetentionAndShortHLSIngest() {
        for format in [PlozzigenLiveSourceProbe.Format.transportStream, .hls] {
            for local in [false, true] {
                for short in [false, true] {
                    let options = PlozzigenVideoEngine.liveLoadOptions(
                        httpHeaders: [:], sourceFormat: format, localRewind: local, ingestHLS: short,
                        buffer: .twentySeconds
                    )
                    XCTAssertEqual(options.nativeRemoteHLS, format == .hls && !(local && short))
                    XCTAssertEqual(options.dvrWindowSeconds, local ? 1_800 : nil)
                    XCTAssertEqual(options.softwareDVRRetention != nil, local)
                    XCTAssertNil(options.sessionCacheByteBudget, "Keep the engine's shared volume-limited budget.")
                    XCTAssertEqual(options.liveEdgeCushionSeconds, 20)
                    XCTAssertNil(options.liveStartupGraceSeconds)
                }
            }
        }
    }

    func testOutputPoliciesLeavePanelModeInferenceToAether() {
        for var options in [
            LoadOptions(matchContentEnabled: true),
            PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:]),
        ] {
            for suppressesDisplayMatching in [true, false] {
                PlozzigenVideoEngine.applyLiveOutputPolicy(
                    .init(isAudible: true, sharesAudioSession: false,
                          suppressesDisplayMatching: suppressesDisplayMatching),
                    to: &options)
                XCTAssertFalse(options.panelIsInHDRMode)
                XCTAssertTrue(options.attemptsHDRMasterOnUnprovenPanel)
                #if os(tvOS)
                XCTAssertEqual(options.displayCriteriaOwner, suppressesDisplayMatching ? .host : .engine)
                #else
                XCTAssertEqual(options.displayCriteriaOwner, .engine)
                #endif
                XCTAssertEqual(options.suppressDisplayCriteria, suppressesDisplayMatching)
                XCTAssertEqual(options.matchContentEnabled, !suppressesDisplayMatching)
            }
        }
    }

    func testScheduledFilesAndNetworkStreamsShareDisplaySuppression() {
        var file = LoadOptions(matchContentEnabled: true)
        var stream = PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:])
        PlozzigenVideoEngine.applyLiveOutputPolicy(
            .init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true), to: &file
        )
        PlozzigenVideoEngine.applyLiveOutputPolicy(
            .init(isAudible: true, sharesAudioSession: true, suppressesDisplayMatching: true), to: &stream
        )
        XCTAssertTrue(file.suppressDisplayCriteria)
        XCTAssertTrue(stream.suppressDisplayCriteria)
        XCTAssertFalse(file.matchContentEnabled)
        XCTAssertFalse(stream.matchContentEnabled)
        XCTAssertTrue(stream.isLive)
        XCTAssertFalse(file.isLive)
    }

    func testSinglePlayerPolicyPreservesMatchingOnSubsequentLoad() {
        var options = LoadOptions(matchContentEnabled: false)
        options.suppressDisplayCriteria = true
        PlozzigenVideoEngine.applyLiveOutputPolicy(.init(), to: &options)
        XCTAssertTrue(options.matchContentEnabled)
        XCTAssertFalse(options.suppressDisplayCriteria)
    }

    func testSingleChannelFastJoinDoesNotForceTheDecoderAndMultiviewStaysAutomatic() throws {
        let tsURL = try XCTUnwrap(URL(string: "http://127.0.0.1/live/channel.ts"))
        let hlsURL = try XCTUnwrap(URL(string: "http://127.0.0.1/live/channel.m3u8"))
        let singleChannelPolicy = LiveChannelOutputPolicy(
            isAudible: true, sharesAudioSession: false, suppressesDisplayMatching: false, allowsFastJoin: true
        )
        let multiviewPolicy = LiveChannelOutputPolicy(
            isAudible: true, sharesAudioSession: true, suppressesDisplayMatching: true, allowsFastJoin: false
        )

        let singleTS = PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], url: tsURL, outputPolicy: singleChannelPolicy
        )
        XCTAssertTrue(singleTS.liveFastJoin)
        XCTAssertEqual(singleTS.preferredDecodePath, .automatic)
        #if os(tvOS)
        XCTAssertTrue(singleTS.prefersDirectLiveH264)
        #else
        XCTAssertFalse(singleTS.prefersDirectLiveH264)
        #endif
        XCTAssertNil(singleTS.liveStartupSingleSegmentMinimumSeconds)
        XCTAssertNil(singleTS.liveStartupGraceSeconds)

        let multiviewTS = PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], url: tsURL, outputPolicy: multiviewPolicy
        )
        XCTAssertFalse(multiviewTS.liveFastJoin)
        XCTAssertFalse(multiviewTS.prefersDirectLiveH264)
        XCTAssertEqual(multiviewTS.preferredDecodePath, .automatic)

        let singleHLS = PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], url: tsURL, sourceFormat: .hls, outputPolicy: singleChannelPolicy
        )
        XCTAssertTrue(singleHLS.liveFastJoin)
        XCTAssertTrue(singleHLS.nativeRemoteHLS)
        XCTAssertNil(singleHLS.liveStartupGraceSeconds)
        XCTAssertFalse(singleHLS.prefersDirectLiveH264)
        XCTAssertEqual(singleHLS.preferredDecodePath, .automatic)
        let detectedTS = PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], url: hlsURL, sourceFormat: .transportStream, outputPolicy: singleChannelPolicy
        )
        XCTAssertEqual(detectedTS.prefersDirectLiveH264, singleTS.prefersDirectLiveH264)
        XCTAssertEqual(detectedTS.preferredDecodePath, .automatic)
    }

    @MainActor
    func testAutomaticJoinRetainsLocalHistoryAndManualCushionStillTakesPrecedence() throws {
        let tsURL = try XCTUnwrap(URL(string: "http://127.0.0.1/live/channel.ts"))
        let singleChannelPolicy = LiveChannelOutputPolicy(
            isAudible: true, sharesAudioSession: false, suppressesDisplayMatching: false, allowsFastJoin: true
        )

        let defaultEngine = try PlozzigenVideoEngine()
        defer { defaultEngine.stop() }
        let defaultTSOptions = defaultEngine.liveLoadOptions(
            httpHeaders: [:], url: tsURL, outputPolicy: singleChannelPolicy
        )
        XCTAssertNil(defaultTSOptions.dvrWindowSeconds)
        XCTAssertTrue(defaultTSOptions.liveFastJoin)
        XCTAssertEqual(defaultTSOptions.preferredDecodePath, .automatic)

        var buffer = LivePlaybackBuffer.automatic
        let engine = try PlozzigenVideoEngine(
            liveBufferPreference: { buffer }
        )
        defer { engine.stop() }
        let dvrOptions = engine.liveLoadOptions(
            httpHeaders: [:], url: tsURL, localRewind: true, outputPolicy: singleChannelPolicy
        )
        XCTAssertEqual(dvrOptions.dvrWindowSeconds, LiveChannelRewindPolicy.maximumLocalSeconds)
        XCTAssertTrue(dvrOptions.liveFastJoin)
        XCTAssertEqual(dvrOptions.preferredDecodePath, .automatic)
        XCTAssertEqual(dvrOptions.prefersDirectLiveH264, defaultTSOptions.prefersDirectLiveH264)

        buffer = .tenSeconds
        let manualBufferOptions = engine.liveLoadOptions(httpHeaders: [:], url: tsURL, outputPolicy: singleChannelPolicy)
        XCTAssertEqual(manualBufferOptions.liveEdgeCushionSeconds, 10)
        XCTAssertFalse(manualBufferOptions.liveFastJoin)
        XCTAssertEqual(manualBufferOptions.preferredDecodePath, .automatic)
    }
}

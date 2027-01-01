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
    func testAdaptiveCushionAppliesToAutomaticOnlyAndFollowsRecordedStalls() throws {
        let suite = "PlozzigenLiveOutputTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scope = LiveBufferAdaptationScope(
            namespace: nil, sourceID: "source", store: LiveBufferAdaptationStore(defaults: defaults)
        )
        var preference = LivePlaybackBuffer.automatic
        let engine = try PlozzigenVideoEngine(
            liveBufferPreference: { preference }, liveAdaptiveCushion: { scope.targetSeconds() }
        )
        defer { engine.stop() }
        XCTAssertNil(engine.liveLoadOptions(httpHeaders: [:]).liveEdgeCushionSeconds)
        XCTAssertNil(engine.liveStartupCushionSeconds)

        scope.recordStall()
        let adapted = engine.liveLoadOptions(httpHeaders: [:])
        XCTAssertEqual(adapted.liveEdgeCushionSeconds, 4, "a stall must raise the next tune's cushion")
        XCTAssertFalse(adapted.liveFastJoin, "adaptive cushion must disable fast join so the software host honors it")
        XCTAssertEqual(engine.liveStartupCushionSeconds, 4)
        XCTAssertEqual(engine.liveStartupBuffer, .automatic)

        preference = .tenSeconds
        XCTAssertEqual(engine.liveLoadOptions(httpHeaders: [:]).liveEdgeCushionSeconds, 10)
        XCTAssertEqual(engine.liveStartupCushionSeconds, 10)
        engine.stop()
        XCTAssertNil(engine.liveStartupCushionSeconds)

        let tsURL = try XCTUnwrap(URL(string: "http://127.0.0.1/live/channel.ts"))
        preference = .automatic
        let fastTS = engine.liveLoadOptions(httpHeaders: [:], url: tsURL)
        XCTAssertNil(fastTS.liveEdgeCushionSeconds, "fast-join MPEG-TS uses Aether adaptive rebuffer escalation instead of a DVR cushion ring")
        XCTAssertNil(engine.liveStartupCushionSeconds)
        XCTAssertTrue(fastTS.liveFastJoin)
        XCTAssertEqual(fastTS.preferredDecodePath, .automatic)

        preference = .tenSeconds
        let manualTS = engine.liveLoadOptions(httpHeaders: [:], url: tsURL)
        XCTAssertEqual(manualTS.liveEdgeCushionSeconds, 10)
        XCTAssertFalse(manualTS.liveFastJoin)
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

    func testLiveLoadOptionsSoftwareDecodeHintDisablesNativeRemoteHLS() throws {
        let playlist = try XCTUnwrap(URL(string: "http://127.0.0.1/opaque.m3u8"))
        let automatic = PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], url: playlist)
        XCTAssertTrue(automatic.nativeRemoteHLS)
        XCTAssertEqual(automatic.preferredDecodePath, .automatic)

        let software = PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], url: playlist, decodeHint: .software)
        XCTAssertFalse(software.nativeRemoteHLS, "the bypass demuxes nothing, so .software has nothing to act on")
        XCTAssertEqual(software.preferredDecodePath, .software)
        XCTAssertTrue(software.isLive)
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
                }
            }
        }
    }

    /// Rewind may not change how a preview joins: same route, same fast join, same decoder, no DVR window.
    func testRewindReadyPreviewJoinsExactlyLikeAPlainOne() {
        for format in [PlozzigenLiveSourceProbe.Format.transportStream, .hls, .other] {
            for buffer in [LivePlaybackBuffer.automatic, .tenSeconds] {
                let plain = PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], sourceFormat: format, buffer: buffer)
                var ready = PlozzigenVideoEngine.liveLoadOptions(
                    httpHeaders: [:], sourceFormat: format, preparesRewind: true, buffer: buffer
                )
                let arms = format == .transportStream && buffer == .automatic
                XCTAssertEqual(ready.softwareDVRRetention?.promotionWindowSeconds, arms ? 1_800 : nil)
                ready.softwareDVRRetention = nil
                XCTAssertEqual(ready, plain)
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

        var singleTS = PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], url: tsURL, outputPolicy: singleChannelPolicy
        )
        PlozzigenVideoEngine.applyLiveOutputPolicy(singleChannelPolicy, to: &singleTS)
        XCTAssertTrue(singleTS.liveFastJoin)
        XCTAssertEqual(singleTS.preferredDecodePath, .automatic)
        #if os(tvOS)
        XCTAssertTrue(singleTS.prefersDirectLiveH264)
        #else
        XCTAssertFalse(singleTS.prefersDirectLiveH264)
        #endif
        XCTAssertNil(singleTS.liveStartupSingleSegmentMinimumSeconds)

        var multiviewTS = PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], url: tsURL, outputPolicy: multiviewPolicy
        )
        PlozzigenVideoEngine.applyLiveOutputPolicy(multiviewPolicy, to: &multiviewTS)
        XCTAssertFalse(multiviewTS.liveFastJoin)
        XCTAssertFalse(multiviewTS.prefersDirectLiveH264)
        XCTAssertEqual(multiviewTS.preferredDecodePath, .automatic)

        let singleHLS = PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], url: hlsURL, outputPolicy: singleChannelPolicy
        )
        XCTAssertTrue(singleHLS.liveFastJoin)
        XCTAssertTrue(singleHLS.nativeRemoteHLS)
        XCTAssertEqual(singleHLS.preferredDecodePath, .automatic)
    }

    func testAdaptiveCushionDisablesLiveFastJoinUnderAutomaticBuffer() {
        for format in [PlozzigenLiveSourceProbe.Format.transportStream, .hls, .other] {
            let unadapted = PlozzigenVideoEngine.liveLoadOptions(
                httpHeaders: [:], sourceFormat: format, buffer: .automatic, adaptiveCushionSeconds: nil
            )
            XCTAssertTrue(unadapted.liveFastJoin)
            XCTAssertNil(unadapted.liveEdgeCushionSeconds)

            let adapted = PlozzigenVideoEngine.liveLoadOptions(
                httpHeaders: [:], sourceFormat: format, buffer: .automatic, adaptiveCushionSeconds: 6
            )
            XCTAssertEqual(adapted.liveEdgeCushionSeconds, 6)
            XCTAssertFalse(adapted.liveFastJoin)
            #if os(tvOS)
            XCTAssertFalse(adapted.prefersDirectLiveH264)
            #endif
        }
    }

    @MainActor
    func testExplicitDVRWindowPropagatesToLiveLoadOptionsWhileDefaultStaysNil() throws {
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

        var windowSeconds: TimeInterval? = 180
        let engine = try PlozzigenVideoEngine(liveDVRWindowPreference: { windowSeconds })
        defer { engine.stop() }
        let dvrOptions = engine.liveLoadOptions(httpHeaders: [:], url: tsURL, outputPolicy: singleChannelPolicy)
        XCTAssertEqual(dvrOptions.dvrWindowSeconds, 180)
        windowSeconds = nil
        let clearedTSOptions = engine.liveLoadOptions(httpHeaders: [:], url: tsURL, outputPolicy: singleChannelPolicy)
        XCTAssertNil(clearedTSOptions.dvrWindowSeconds)
        XCTAssertTrue(clearedTSOptions.liveFastJoin)
        XCTAssertEqual(clearedTSOptions.preferredDecodePath, .automatic)
        XCTAssertEqual(PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], dvrWindowSeconds: 90).dvrWindowSeconds, 90)
        XCTAssertNil(PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], dvrWindowSeconds: 0).dvrWindowSeconds)
    }
}

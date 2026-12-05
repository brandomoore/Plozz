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

    func testSingleChannelLiveTransportStreamRoutesToSoftwareHostAndMultiviewStaysAutomatic() throws {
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
        XCTAssertEqual(singleTS.preferredDecodePath, .software)
        XCTAssertNil(singleTS.liveStartupSingleSegmentMinimumSeconds)

        var multiviewTS = PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], url: tsURL, outputPolicy: multiviewPolicy
        )
        PlozzigenVideoEngine.applyLiveOutputPolicy(multiviewPolicy, to: &multiviewTS)
        XCTAssertFalse(multiviewTS.liveFastJoin)
        XCTAssertEqual(multiviewTS.preferredDecodePath, .automatic)

        // Applying a disallowed fast-join policy to options originally built for single-channel
        // MPEG-TS must clear both liveFastJoin and preferredDecodePath symmetrically.
        var downgradedTS = PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], url: tsURL, outputPolicy: singleChannelPolicy
        )
        XCTAssertTrue(downgradedTS.liveFastJoin)
        XCTAssertEqual(downgradedTS.preferredDecodePath, .software)
        PlozzigenVideoEngine.applyLiveOutputPolicy(multiviewPolicy, to: &downgradedTS)
        XCTAssertFalse(downgradedTS.liveFastJoin)
        XCTAssertEqual(downgradedTS.preferredDecodePath, .automatic)

        let singleHLS = PlozzigenVideoEngine.liveLoadOptions(
            httpHeaders: [:], url: hlsURL, outputPolicy: singleChannelPolicy
        )
        XCTAssertTrue(singleHLS.liveFastJoin)
        XCTAssertTrue(singleHLS.nativeRemoteHLS)
        XCTAssertEqual(singleHLS.preferredDecodePath, .automatic)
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
        XCTAssertEqual(defaultTSOptions.preferredDecodePath, .software)

        var buffer = LivePlaybackBuffer.automatic
        var windowSeconds: TimeInterval? = 180
        let engine = try PlozzigenVideoEngine(
            liveBufferPreference: { buffer },
            liveDVRWindowPreference: { windowSeconds }
        )
        defer { engine.stop() }
        let dvrOptions = engine.liveLoadOptions(httpHeaders: [:], url: tsURL, outputPolicy: singleChannelPolicy)
        XCTAssertEqual(dvrOptions.dvrWindowSeconds, 180)
        XCTAssertFalse(dvrOptions.liveFastJoin)

        windowSeconds = nil
        let clearedTSOptions = engine.liveLoadOptions(httpHeaders: [:], url: tsURL, outputPolicy: singleChannelPolicy)
        XCTAssertNil(clearedTSOptions.dvrWindowSeconds)
        XCTAssertTrue(clearedTSOptions.liveFastJoin)
        XCTAssertEqual(clearedTSOptions.preferredDecodePath, .software)

        buffer = .tenSeconds
        let manualBufferOptions = engine.liveLoadOptions(httpHeaders: [:], url: tsURL, outputPolicy: singleChannelPolicy)
        XCTAssertEqual(manualBufferOptions.liveEdgeCushionSeconds, 10)
        XCTAssertFalse(manualBufferOptions.liveFastJoin)
        XCTAssertFalse(
            PlozzigenVideoEngine.liveLoadOptions(
                httpHeaders: [:], url: tsURL, buffer: .tenSeconds, outputPolicy: singleChannelPolicy
            ).liveFastJoin
        )

        XCTAssertEqual(PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], dvrWindowSeconds: 90).dvrWindowSeconds, 90)
        XCTAssertNil(PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], dvrWindowSeconds: 0).dvrWindowSeconds)
    }
}

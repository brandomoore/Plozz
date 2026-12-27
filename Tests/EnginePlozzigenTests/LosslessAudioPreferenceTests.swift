import AetherEngine
import CoreModels
import FeaturePlayback
import XCTest
@testable import EnginePlozzigen

@MainActor
final class LosslessAudioPreferenceTests: XCTestCase {
    #if os(tvOS)
    func testDialnormOverrideDoesNotFollowPlaybackIntoSharedOutputOrPreviews() throws {
        let engine = try PlozzigenVideoEngine()
        defer { engine.stop() }
        var movie = request
        movie.hdmiAudioPassthrough = .standard
        XCTAssertFalse(engine.onDemandLoadOptions(for: movie).audioBitstreamIgnoresDialnorm)
        movie.hdmiAudioPassthrough.setIgnoresDialnorm(true)
        var options = engine.onDemandLoadOptions(for: movie)
        XCTAssertTrue(options.audioBitstreamIgnoresDialnorm)
        PlozzigenVideoEngine.applyLiveOutputPolicy(.init(sharesAudioSession: true), to: &options)
        XCTAssertFalse(options.audioBitstreamIgnoresDialnorm)
        movie.item.isTrailer = true
        XCTAssertFalse(engine.onDemandLoadOptions(for: movie).audioBitstreamIgnoresDialnorm)
    }

    func testDTSHDTrialsRejectTheOtherCarrierAndDecodedFallback() {
        let wide = HDMIAudioSample.dtsHDHighBitRate
        let standard = HDMIAudioSample.encoded(.dtsHD)
        XCTAssertTrue(wide.acceptsCarrier(8))
        XCTAssertFalse(wide.acceptsCarrier(2))
        XCTAssertFalse(wide.acceptsCarrier(nil))
        XCTAssertTrue(standard.acceptsCarrier(2))
        XCTAssertFalse(standard.acceptsCarrier(8))
        XCTAssertFalse(standard.acceptsCarrier(nil))
    }

    func testWideDTSHDAndTrueHDClockAreIndependentOfStereoFormats() throws {
        let engine = try PlozzigenVideoEngine()
        defer { engine.stop() }
        var movie = request
        movie.hdmiAudioPassthrough = .init(formats: [.dtsHD])
        var options = engine.onDemandLoadOptions(for: movie)
        XCTAssertTrue(options.audioBitstreamDecodesDTSX)
        XCTAssertFalse(options.audioBitstreamMediaClock)
        XCTAssertFalse(options.audioBitstreamDTSHDHighBitRate)
        movie.hdmiAudioPassthrough.setEightChannelDTSHD(true)
        options = engine.onDemandLoadOptions(for: movie)
        XCTAssertTrue(options.audioBitstreamMediaClock)
        XCTAssertTrue(options.audioBitstreamDTSHDHighBitRate)
        XCTAssertEqual(options.audioBitstreamPassthroughCodecs, [.dtsHD])
        PlozzigenVideoEngine.applyLiveOutputPolicy(.init(isAudible: false), to: &options)
        XCTAssertFalse(options.audioBitstreamMediaClock)
        XCTAssertFalse(options.audioBitstreamDTSHDHighBitRate)
        XCTAssertFalse(options.audioBitstreamDecodesDTSX)
    }

    func testHDMIOptionsAreAdditiveAndPreserveTheDecodedFallback() throws {
        let engine = try PlozzigenVideoEngine(losslessAudioPreference: { false })
        defer { engine.stop() }
        var movie = request
        XCTAssertTrue(engine.onDemandLoadOptions(for: movie).audioBitstreamPassthroughCodecs.isEmpty)
        for provider: ProviderKind in [.jellyfin, .emby, .plex, .silo, .mediaShare] {
            movie.sourceProvider = provider
            let selections: [(HDMIAudioPassthrough, Set<BitstreamCodec>)] = [
                (.off, []), (.standard, [.ac3, .eac3, .dts]),
                (.includeLossless, [.ac3, .eac3, .dts, .dtsHD, .trueHD]),
                (.init(formats: [.trueHD, .dts]), [.trueHD, .dts]),
                (.init(formats: [.dtsHD]), [.dtsHD]),
                (.init(formats: [.eac3]), [.eac3])
            ]
            for (mode, expected) in selections {
                movie.hdmiAudioPassthrough = mode
                let options = engine.onDemandLoadOptions(for: movie)
                XCTAssertEqual(options.audioBitstreamPassthroughCodecs, expected)
                XCTAssertEqual(options.audioBitstreamMediaClock, expected.contains(.trueHD))
                XCTAssertFalse(options.audioBitstreamDTSHDHighBitRate)
                XCTAssertEqual(options.audioBridgeMode, .surroundCompat)
                XCTAssertEqual(options.objectAudioRendering, .off)
            }
        }
    }

    func testReceiverOutputNeverAppliesToPreviewsSharedSessionsOrLivePlayback() throws {
        let engine = try PlozzigenVideoEngine()
        defer { engine.stop() }
        var movie = request
        movie.hdmiAudioPassthrough = .includeLossless
        func assertDecoded(_ options: LoadOptions) {
            XCTAssertTrue(options.audioBitstreamPassthroughCodecs.isEmpty)
        }
        for policy in [LiveChannelOutputPolicy(isAudible: false), .init(sharesAudioSession: true)] {
            assertDecoded(engine.onDemandLoadOptions(for: movie, outputPolicy: policy))
            var reload = engine.onDemandLoadOptions(for: movie)
            PlozzigenVideoEngine.applyLiveOutputPolicy(policy, to: &reload)
            assertDecoded(reload)
        }
        var trailer = movie
        trailer.item.isTrailer = true
        assertDecoded(engine.onDemandLoadOptions(for: trailer))
        movie.suppressOrdinaryWatchReporting = true
        assertDecoded(engine.onDemandLoadOptions(for: movie))
        assertDecoded(engine.liveLoadOptions(httpHeaders: [:]))
    }
    #endif

    func testNewAndUpgradingDevicesUseLosslessForEverySourceChannelCount() throws {
        let engine = try PlozzigenVideoEngine(losslessAudioPreference: {
            LosslessAudioSettingsStore.defaultEnabled
        })
        defer { engine.stop() }
        for channels in [0, 1, 2, 6, 7, 8] {
            var request = request
            request.sourceMetadata = .init(audio: .init(codec: "dts", channels: channels))
            XCTAssertEqual(engine.onDemandLoadOptions(for: request).audioBridgeMode, .lossless)
        }
        XCTAssertEqual(PlozzigenVideoEngine.onDemandLoadOptions().audioBridgeMode, .lossless)
        XCTAssertEqual(PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:]).audioBridgeMode, .lossless)
    }

    func testEachNewPlaybackReadsCurrentDeviceChoiceForAllProvidersAndKnownOrMissingMetadata() throws {
        let suite = "LosslessAudioPreferenceTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LosslessAudioSettingsStore(defaults: defaults)
        let engine = try PlozzigenVideoEngine(losslessAudioPreference: { store.load() })
        defer { engine.stop() }
        let earlier = engine.onDemandLoadOptions(for: request)
        for enabled in [false, true] {
            store.save(enabled)
            for provider: ProviderKind in [.jellyfin, .emby, .plex, .silo, .mediaShare] {
                for channels: Int? in [nil, 2, 6, 8] {
                    var request = request
                    request.sourceProvider = provider
                    request.sourceMetadata = .init(audio: .init(codec: "dts", channels: channels))
                    XCTAssertEqual(engine.onDemandLoadOptions(for: request).audioBridgeMode,
                                   enabled ? .lossless : .surroundCompat)
                }
            }
            XCTAssertEqual(engine.liveLoadOptions(httpHeaders: [:]).audioBridgeMode,
                           enabled ? .lossless : .surroundCompat)
        }
        XCTAssertEqual(earlier.audioBridgeMode, .lossless, "An existing session's options do not mutate.")
    }

    func testCompatibilityChoiceAlsoAppliesToDownloadsPreviewsAndSharedPlayers() throws {
        let engine = try PlozzigenVideoEngine(losslessAudioPreference: { false })
        defer { engine.stop() }
        var local = request
        local.streamURL = URL(fileURLWithPath: "/fixture/movie.mkv")
        XCTAssertEqual(engine.onDemandLoadOptions(for: local).audioBridgeMode, .surroundCompat)
        for policy in [
            LiveChannelOutputPolicy(isAudible: false),
            .init(isAudible: true, sharesAudioSession: true)
        ] {
            let options = engine.onDemandLoadOptions(for: request, outputPolicy: policy)
            XCTAssertEqual(options.audioBridgeMode, .surroundCompat)
            XCTAssertEqual(options.objectAudioRendering, .off)
        }
    }

    func testLiveStreamsRetainTheirExistingDeliveryAndBufferingPolicyWithEitherAudioChoice() {
        for enabled in [false, true] {
            for suffix in ["ts", "m3u8"] {
                let options = PlozzigenVideoEngine.liveLoadOptions(
                    httpHeaders: ["X-Fixture": "test"],
                    url: URL(string: "https://example.invalid/live.\(suffix)"),
                    buffer: .tenSeconds, losslessAudioEnabled: enabled
                )
                XCTAssertEqual(options.audioBridgeMode, enabled ? .lossless : .surroundCompat)
                XCTAssertTrue(options.isLive)
                XCTAssertEqual(options.nativeRemoteHLS, suffix == "m3u8")
                XCTAssertEqual(options.liveEdgeCushionSeconds, 10)
                XCTAssertEqual(options.httpHeaders, ["X-Fixture": "test"])
                XCTAssertEqual(options.objectAudioRendering, .off)
            }
        }
    }

    private var request: PlaybackRequest {
        PlaybackRequest(
            item: MediaItem(id: "movie", title: "Fixture", kind: .movie),
            streamURL: URL(string: "https://example.invalid/movie.mkv")!
        )
    }
}

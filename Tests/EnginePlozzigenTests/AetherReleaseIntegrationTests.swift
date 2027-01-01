@testable import AetherEngine
import Accelerate
import CoreModels
import FeaturePlayback
import AVFoundation
import os
import XCTest
@testable import EnginePlozzigen
import EngineTransport
@testable import TestSupportNetworking

final class AetherReleaseIntegrationTests: XCTestCase {
    #if DEBUG && targetEnvironment(simulator)
    // Unhosted XCTest embeds SwiftPM resources in the test bundle, not the executable or
    // dynamic engine framework.
    private static let resourcePathKey = "PACKAGE_RESOURCE_BUNDLE_PATH"
    private static let previousResourcePath = ProcessInfo.processInfo.environment[resourcePathKey]

    override class func setUp() {
        super.setUp()
        if previousResourcePath == nil, let root = Bundle(for: self).resourceURL,
           Bundle(url: root.appendingPathComponent("AetherEngine_AetherEngine.bundle")) != nil {
            setenv(resourcePathKey, root.path, 0)
        }
    }

    override class func tearDown() {
        if previousResourcePath == nil { unsetenv(resourcePathKey) }
        super.tearDown()
    }
    #endif

    @MainActor
    func testRadioBoostFollowsBothAudioOnlyHostsWithoutRestartingTheStation() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = PlaybackPreferencesStore(defaults: defaults, namespace: "radio")
        let engine = try PlozzigenVideoEngine(playbackPreferences: preferences)
        defer { engine.stop() }
        engine.configureLiveOutput(.init(isAudible: false))

        // Live MP4 requires fragments. Both containers carry the same AAC packets.
        for ext in ["m4a", "mka"] {
            let file = try XCTUnwrap(Bundle.module.url(forResource: "radio-boost", withExtension: ext, subdirectory: "Fixtures"))
            let audio = try Data(contentsOf: file)
            let server = try LoopbackHTTPServer { request in
                var headers = ["Content-Type": ext == "m4a" ? "audio/mp4" : "audio/x-matroska", "Accept-Ranges": "bytes"]
                guard let range = request.headers["range"] else { return .init(headers: headers, body: audio) }
                let bounds = range.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
                guard range.hasPrefix("bytes="), bounds.count == 2, let start = Int(bounds[0]),
                      audio.indices.contains(start) else { return .init(status: 416) }
                let end = min(Int(bounds[1]) ?? audio.count - 1, audio.count - 1)
                guard end >= start else { return .init(status: 416) }
                headers["Content-Range"] = "bytes \(start)-\(end)/\(audio.count)"
                return .init(status: 206, headers: headers, body: audio.subdata(in: start..<(end + 1)))
            }
            addTeardownBlock { await server.stop() }
            let station = try await server.start().appendingPathComponent("radio.\(ext)")
            await engine.loadLive(url: station, httpHeaders: [:])
            try await waitForAudio { engine.isAudioOnlyPlaybackReady && engine.capabilities.contains(.volumeBoost) }
            let decoder = try XCTUnwrap(engine.liveTelemetry?.audioPipelineDescription)
            XCTAssertEqual(decoder == "AVPlayer", ext == "m4a", decoder)
            if ext == "mka" {
                try await waitForAudio { engine.volumeBoost == .quarter }
            }
            let before = engine.currentTime
            engine.setVolumeBoost(.double)
            try await waitForAudio { engine.volumeBoost == .double && engine.currentTime > before + 0.3 }
            engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true))
            XCTAssertFalse(engine.capabilities.contains(.volumeBoost))
            XCTAssertEqual(engine.volumeBoost, .off)
            XCTAssertEqual(preferences.loadVolumeBoost(), .double)
            engine.configureLiveOutput(.init(isAudible: false))
            try await waitForAudio { engine.volumeBoost == .double }
            engine.setVolumeBoost(.off)
            XCTAssertEqual(engine.volumeBoost, .off)
            engine.setVolumeBoost(.quarter)
            try await waitForAudio { engine.volumeBoost == .quarter }
        }
    }

    func testUntaggedTransportMoviePrefersFirstProgramMixWithoutOverridingKnownTracks() {
        let first = TrackInfo(id: 1, name: "1", codec: "dca", language: nil, channels: 8, isDefault: false, sampleRate: 48000)
        let later = TrackInfo(id: 6, name: "6", codec: "dca", language: nil, channels: 6, isDefault: false, sampleRate: 48000)
        let tracks = [first, later]
        XCTAssertEqual(AetherEngine.selectAudioIndex(tracks: tracks, override: nil, preferredLanguages: ["ja"],
                                                    defaultIndex: 6, transportMovie: true), 1)
        XCTAssertEqual(AetherEngine.selectAudioIndex(tracks: tracks, override: 6, preferredLanguages: ["ja"],
                                                    defaultIndex: 6, transportMovie: true), 6)
        XCTAssertNil(AetherEngine.selectAudioIndex(tracks: tracks, override: nil, preferredLanguages: [], defaultIndex: 6))
        let tagged = TrackInfo(id: 3, name: "3", codec: "ac3", language: "eng", channels: 6, isDefault: true)
        XCTAssertNil(AetherEngine.selectAudioIndex(tracks: [first, tagged], override: nil, preferredLanguages: ["ja"],
                                                  defaultIndex: 3, transportMovie: true))
        XCTAssertEqual(AetherEngine.selectAudioIndex(tracks: [first, tagged], override: nil, preferredLanguages: ["en"],
                                                    defaultIndex: 3, transportMovie: true), 3)
    }

    func testMovieBoostUsesSelectedRemuxForConvertedAndMultichannelSoundtracks() {
        for spatial in [false, true] {
            XCTAssertTrue(AetherEngine.usesCachedMovieGain(route: .loopback, live: false, delivery: .bridged,
                                                          channels: 2, spatial: spatial))
            XCTAssertTrue(AetherEngine.usesCachedMovieGain(route: .loopback, live: false, delivery: .streamCopy,
                                                          channels: 6, spatial: spatial))
        }
        XCTAssertFalse(AetherEngine.usesCachedMovieGain(route: .loopback, live: true, delivery: .bridged,
                                                       channels: 6, spatial: false))
        XCTAssertFalse(AetherEngine.usesCachedMovieGain(route: .loopback, live: false, delivery: .streamCopy,
                                                       channels: 2, spatial: false))
        XCTAssertFalse(AetherEngine.usesCachedMovieGain(route: .remoteBypass, live: false, delivery: .playerManaged,
                                                       channels: 6, spatial: false))
    }

    func testStreamingBoostUsesTheSelectedTrackAndPreservesTheSpatialChoice() {
        let plain = TrackInfo(id: 1, name: "Stereo", codec: "aac", language: "en", channels: 2,
                              isDefault: true, sampleRate: 48_000, channelLayout: "stereo")
        let spatial = TrackInfo(id: 2, name: "Surround", codec: "eac3", language: "en",
                                channels: 6, isDefault: false, isAtmos: true)
        let unprobed = TrackInfo(id: 3, name: "Alternate", codec: "eac3", language: "de", channels: 2,
                                 isDefault: false, sampleRate: 48_000, channelLayout: "stereo")
        let tracks = [spatial, plain, unprobed]
        XCTAssertEqual(AetherEngine.selectedGainTrack(tracks, active: 1).flatMap(AetherEngine.requiresSurroundChoice), false)
        XCTAssertEqual(AetherEngine.selectedGainTrack(tracks, active: 3).flatMap(AetherEngine.requiresSurroundChoice), false)
        XCTAssertEqual(AetherEngine.selectedGainTrack(tracks, active: 2).flatMap(AetherEngine.requiresSurroundChoice), true)
        let unknown = TrackInfo(id: 4, name: "Dub", codec: "eac3", language: "de", channels: 6, isDefault: true)
        XCTAssertNil(AetherEngine.requiresSurroundChoice(unknown))
        XCTAssertNil(AetherEngine.selectedGainTrack(tracks, active: nil))
        XCTAssertNil(AetherEngine.selectedGainTrack(tracks, active: 99))
        XCTAssertNotEqual(AetherEngine.gainLayout(channels: 3, name: "3.0"), AetherEngine.gainLayout(channels: 3, name: "2.1"))
        XCTAssertNil(AetherEngine.gainLayout(channels: 8, name: "octagonal"))
    }

    @MainActor
    func testNativeSpatialPreferenceRestoresBoostOnlyOnTheSelectedDub() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = PlaybackPreferencesStore(defaults: defaults, namespace: "tracks")
        preferences.saveVolumeBoost(.half)
        preferences.volumeBoostForSpatialAudio = false
        let native = NativeVideoEngine(startsMuted: true, playbackPreferences: preferences, gainReader: PlozzigenNativeGain.read)
        defer { native.stop() }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "multilingual-boost", withExtension: "mp4", subdirectory: "Fixtures"))
        await native.load(request: .init(item: .init(id: "languages", title: "Movie", kind: .movie), streamURL: url),
                          startPosition: 0)
        let player = try XCTUnwrap(native.underlyingPlayer)
        let item = try XCTUnwrap(player.currentItem)
        try await waitForAudio { native.audioTracks.count == 2 }
        let english = try XCTUnwrap(native.audioTracks.first { LanguageMatch.matches($0.language, "en") })
        let german = try XCTUnwrap(native.audioTracks.first { LanguageMatch.matches($0.language, "de") })
        for (track, spatial) in [(english, true), (german, false), (english, true)] {
            native.selectAudioTrack(track)
            do {
                try await waitForAudio {
                    native.currentAudioTrackID == track.id
                        && native.capabilities.contains(.volumeBoost)
                        && native.capabilities.contains(.surroundVolumeBoost) == spatial
                        && native.volumeBoost == (spatial ? .off : .half)
                }
            } catch {
                let active = item.tracks.filter(\.isEnabled).compactMap(\.assetTrack).filter { $0.mediaType == .audio }
                XCTFail("Requested \(track.id), selected \(String(describing: native.currentAudioTrackID)), enabled \(active.map(\.trackID)), capabilities \(native.capabilities), gain \(native.volumeBoost), mix \(item.audioMix != nil)")
                throw error
            }
            XCTAssertEqual(item.audioMix == nil, spatial)
            XCTAssertNil(native.spatialBoostPrompt)
            XCTAssertTrue(player.currentItem === item && player.isMuted)
        }
        XCTAssertEqual(preferences.loadVolumeBoost(), .half)
        XCTAssertEqual(preferences.volumeBoostForSpatialAudio, false)
    }

    @MainActor
    func testNativeProgressiveBoostKeepsTheItemAndReleasesItsAudioMix() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "live-boost-51", withExtension: "mp4", subdirectory: "Fixtures"))
        let native = NativeVideoEngine(startsMuted: true, gainReader: PlozzigenNativeGain.read)
        defer { native.stop() }
        await native.load(request: .init(item: .init(id: "native-volume", title: "Native", kind: .movie), streamURL: url),
                          startPosition: 0)
        let player = try XCTUnwrap(native.underlyingPlayer)
        let item = try XCTUnwrap(player.currentItem)
        try await waitForAudio { native.capabilities.contains(.volumeBoost) }
        for level in [PlayerVolumeBoost.half, .double] {
            native.setVolumeBoost(level, replacingSpatialAudio: false)
            try await waitForAudio { native.volumeBoost == level }
            XCTAssertNotNil(item.audioMix)
            XCTAssertTrue(player.currentItem === item)
            XCTAssertTrue(player.isMuted)
        }
        native.setVolumeBoost(.off, replacingSpatialAudio: false)
        XCTAssertNil(item.audioMix)
        XCTAssertEqual(native.volumeBoost, .off)
        XCTAssertTrue(player.currentItem === item)
    }

    func testBoostClockIgnoresRateJitterButFollowsStallsSpeedChangesAndDrift() {
        var clock = StreamingGainClock()
        XCTAssertEqual(clock.anchorRate(playerRate: 1, effectiveRate: 1.00001, drift: 0), 1)
        for tick in 1...24 {
            let effective: Float = tick.isMultiple(of: 2) ? 0.99998 : 1.00002
            XCTAssertNil(clock.anchorRate(playerRate: 1, effectiveRate: effective, drift: 0.006))
        }
        XCTAssertEqual(clock.anchorRate(playerRate: 1, effectiveRate: 0, drift: 0), 0)
        XCTAssertEqual(clock.anchorRate(playerRate: 1, effectiveRate: 0.99999, drift: 0), 1)
        XCTAssertEqual(clock.anchorRate(playerRate: 1.5, effectiveRate: 1.49999, drift: 0), 1.5)
        XCTAssertEqual(clock.anchorRate(playerRate: 1.5, effectiveRate: 1.5, drift: -0.05), 1.5)
        XCTAssertEqual(clock.anchorRate(playerRate: 0, effectiveRate: 0, drift: 0), 0)
    }

    func testRemuxBoostAnchorsToThePictureWhenAudioStartsLateOnResume() throws {
        let picture = try XCTUnwrap(RemuxGainSamples.pictureStart(
            advertised: 184.184, loaded: 184.1919888888889, audioLeadIn: 0.008
        ))
        XCTAssertEqual(picture, 184.184, accuracy: 1.0 / 48_000)
        XCTAssertEqual(RemuxGainSamples.pictureStart(advertised: 4, loaded: 4, audioLeadIn: 0.012), 4)
        XCTAssertNil(RemuxGainSamples.pictureStart(advertised: 4, loaded: 4.032, audioLeadIn: 0.012),
                     "A seek target inside a segment isn't its opening picture")
    }

    @MainActor
    func testCopiedAACBoostFindsTheOpeningFragmentWhenTheItemRoundsDownOneTick() async throws {
        final class RoundedItem: AVPlayerItem, @unchecked Sendable {
            let start: CMTime
            init(url: URL, boundary: Double) {
                start = CMTime(seconds: boundary, preferredTimescale: 90_000) - CMTime(value: 1, timescale: 90_000)
                super.init(asset: AVURLAsset(url: url), automaticallyLoadedAssetKeys: nil)
            }
            override var loadedTimeRanges: [NSValue] {
                [NSValue(timeRange: .init(start: start, duration: CMTime(value: 2, timescale: 1)))]
            }
        }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "live-boost-51", withExtension: "mp4", subdirectory: "Fixtures"))
        let session = HLSVideoEngine(url: url)
        defer { session.stop() }
        let playlist = try session.start()
        XCTAssertEqual(session.audioDelivery, .streamCopy)
        try await waitForAudio { session.cache?.peekURL(index: 1) != nil }
        let first = try XCTUnwrap(session.gainSegmentSource(atSeconds: 0))
        let boundary = first.startSeconds + first.durationSeconds
        let item = RoundedItem(url: playlist, boundary: boundary)
        XCTAssertEqual(session.gainSegmentSource(atSeconds: item.start.seconds)?.segmentIndex, 0)
        let timeline = RemuxGainSamples.Timeline.onDemand(
            item, planOrigin: session.firstKeyframeSeconds, axis: AtomicPresentationAxisMap()
        )
        let reader = RemuxGainSamples(session: session, timeline: timeline, sampleRate: 48_000,
                                      layout: kAudioChannelLayoutTag_AAC_5_1)
        let playhead = boundary + 0.5
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if let packet = try reader.next(at: playhead) {
                XCTAssertLessThanOrEqual(packet.start, playhead + 1.0 / 48_000)
                XCTAssertGreaterThan(packet.start + Double(packet.count) / 48_000, playhead)
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("The previous fragment must not be treated as this run's opening picture")
    }

    @MainActor
    func testSpatialMovieBoostStaysAppliedAcrossRemuxSegments() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "movie-boost-joc", withExtension: "ts", subdirectory: "Fixtures"))
        let engine = try PlozzigenVideoEngine()
        engine.configureLiveOutput(.init(isAudible: false))
        defer { engine.stop() }
        await engine.load(request: .init(item: .init(id: "spatial", title: "Spatial", kind: .movie), streamURL: url),
                          startPosition: 0)
        let player = try XCTUnwrap(engine.nowPlayingPlayer)
        let item = try XCTUnwrap(player.currentItem)
        player.isMuted = true
        player.volume = 0.375
        try await waitForAudio { engine.currentTime >= 2 && engine.capabilities.contains(.surroundVolumeBoost) }
        XCTAssertEqual(engine.liveSnapshot.route, .localHLS)
        engine.setVolumeBoost(.double, replacingSpatialAudio: true)
        let prompt = try XCTUnwrap(engine.spatialBoostPrompt)
        XCTAssertEqual(player.volume, 0.375)
        engine.resolveSpatialBoost(prompt, keepOn: true)
        try await waitForAudio { engine.volumeBoost == .double }
        if #available(iOS 27, tvOS 27, macOS 27, *) {
            XCTAssertFalse(item.outputs.contains { $0 is AVPlayerItemSampleBufferOutput },
                           "Spatial movie boost must not depend on the device's decoded audio output")
        }
        let start = player.currentTime().seconds
        var interrupted = false
        try await waitForAudio {
            interrupted = interrupted || engine.volumeBoost != .double || player.volume != 0
            return player.currentTime().seconds >= start + 6
        }
        XCTAssertFalse(interrupted)
        await engine.seek(to: 3)
        try await waitForAudio { (3.5..<8).contains(engine.currentTime) && engine.volumeBoost == .double }
        XCTAssertEqual(player.volume, 0)
        engine.setVolumeBoost(.off, replacingSpatialAudio: true)
        XCTAssertEqual(engine.volumeBoost, .off)
        XCTAssertEqual(player.volume, 0.375)
        XCTAssertTrue(player.isMuted)
        XCTAssertTrue(player.currentItem === item)
    }

    @MainActor
    func testMovieBoostCanStartAfterOpeningSegmentIsEvicted() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "movie-boost-joc", withExtension: "ts", subdirectory: "Fixtures"))
        let engine = try AetherEngine()
        engine.volume = 0
        defer { engine.stop() }
        try await engine.load(url: url)
        let session = try XCTUnwrap(engine.nativeVideoSession)
        let cache = try XCTUnwrap(session.cache)
        let player = try XCTUnwrap(engine.currentAVPlayer)
        player.isMuted = true
        player.volume = 0.375
        let item = try XCTUnwrap(player.currentItem)
        try await waitForAudio { item.currentTime().seconds > 5 && engine.supportsSurroundVideoVolumeGain }
        let now = item.currentTime().seconds
        let range = try XCTUnwrap(item.loadedTimeRanges.map(\.timeRangeValue).first {
            $0.start.seconds <= now && $0.end.seconds > now
        })
        let opening = try XCTUnwrap(session.gainSegmentSource(atSeconds: range.start.seconds))
        let shift = try XCTUnwrap(engine.presentationAxisMap.shiftSeconds(atItemSeconds: now))
        let target = now + shift - session.firstKeyframeSeconds
        let current = try XCTUnwrap(session.gainSegmentSource(atSeconds: target))
        XCTAssertLessThan(opening.segmentIndex, current.segmentIndex)
        let timeline = RemuxGainSamples.Timeline.onDemand(
            item, planOrigin: session.firstKeyframeSeconds, axis: engine.presentationAxisMirror
        )
        func packetStart() async throws -> Double {
            let reader = RemuxGainSamples(session: session, timeline: timeline, sampleRate: 48_000,
                                          layout: kAudioChannelLayoutTag_AAC_5_1)
            let deadline = ContinuousClock.now + .seconds(2)
            while ContinuousClock.now < deadline {
                if let packet = try reader.next(at: now) { return packet.start }
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTFail("No cached audio at the moving playhead")
            throw CancellationError()
        }
        let reference = try await packetStart()
        cache.evictBelow(current.segmentIndex)
        XCTAssertNil(session.gainSegmentSource(atSeconds: range.start.seconds))
        XCTAssertEqual(session.gainSegmentSource(atSeconds: target)?.identity, current.identity)
        let recovered = try await packetStart()
        XCTAssertEqual(recovered, reference, accuracy: 1.0 / 48_000)
        XCTAssertTrue(engine.setSurroundVideoVolumeGain(4))
        try await waitForAudio { engine.appliedStreamingVideoGain == 4 || item.currentTime().seconds > now + 2 }
        XCTAssertEqual(engine.appliedStreamingVideoGain, 4)
        XCTAssertEqual(player.volume, 0)
        XCTAssertTrue(engine.setSurroundVideoVolumeGain(1))
        XCTAssertEqual(player.volume, 0.375)
        XCTAssertTrue(player.currentItem === item && player.isMuted)
    }

    @MainActor
    func testSpatialBoostReadsCompleteFragmentsBeforeTheMovieSegmentSeals() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "movie-boost-joc", withExtension: "ts", subdirectory: "Fixtures"))
        let engine = try AetherEngine()
        engine.volume = 0
        defer { engine.stop() }
        var options = LoadOptions()
        options.progressiveSegmentDelivery = true
        try await engine.load(url: url, options: options)
        let player = try XCTUnwrap(engine.currentAVPlayer)
        player.isMuted = true
        let item = try XCTUnwrap(player.currentItem)
        let session = try XCTUnwrap(engine.nativeVideoSession)
        let cache = try XCTUnwrap(session.cache)
        try await waitForAudio {
            item.status == .readyToPlay && !item.loadedTimeRanges.isEmpty && cache.peekURL(index: 1) != nil
        }
        player.pause()
        let source = try XCTUnwrap(session.scrubThumbnailSource(atSeconds: 0))
        let bytes = try XCTUnwrap(cache.peek(index: 0))
        let ends = FragmentedMP4RandomAccess.children(bytes, from: 0, to: bytes.count)
            .filter { $0.type == "mdat" }.map { $0.payload.upperBound }
        guard ends.count >= 3 else { return XCTFail("The fixture needs multiple progressive fragments") }
        let timeline = RemuxGainSamples.Timeline.onDemand(
            item, planOrigin: session.firstKeyframeSeconds, axis: engine.presentationAxisMirror
        )
        let reader = RemuxGainSamples(session: session, timeline: timeline, sampleRate: 48_000,
                                      layout: kAudioChannelLayoutTag_AAC_5_1)
        struct Output {
            let gain = VideoVolumeGain(previous: 2)
            var timestamps = [Int]()
            var samples = Data()
        }
        func read(through seconds: Double, into output: inout Output) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while Double(output.timestamps.last ?? -1) < seconds * 48_000 {
                guard ContinuousClock.now < deadline else {
                    XCTFail("Audio stopped at \(output.timestamps.last ?? -1) before \(seconds)s")
                    throw CancellationError()
                }
                if let packet = try reader.next(at: 0) {
                    let rendered = packet.render(0, 2, output.gain) { pcm in
                        guard let block = pcm.dataBuffer else { return XCTFail("Missing boosted PCM") }
                        var data = Data(count: block.dataLength)
                        let status = data.withUnsafeMutableBytes {
                            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
                        }
                        XCTAssertEqual(status, noErr)
                        output.samples.append(data)
                        output.timestamps.append(Int((pcm.presentationTimeStamp.seconds * 48_000).rounded()))
                    }
                    XCTAssertTrue(rendered)
                } else {
                    try await Task.sleep(for: .milliseconds(5))
                }
            }
        }
        var reference = Output()
        try await read(through: source.durationSeconds + 0.2, into: &reference)
        reader.reset()

        let staging = cache.sessionDir.appendingPathComponent(UUID().uuidString)
        try bytes.prefix(ends[1] - 1).write(to: staging)
        let writer = try FileHandle(forWritingTo: staging)
        defer { try? writer.close() }
        try writer.seekToEnd()
        cache.evictBelow(1)
        cache.beginInProgress(index: 0, stagingPath: staging)
        XCTAssertNil(session.scrubThumbnailSource(atSeconds: 0))
        var progressive = Output()
        try await read(through: 0.2, into: &progressive)
        try writer.write(contentsOf: bytes[(ends[1] - 1)..<ends[1]])
        try await read(through: 0.7, into: &progressive)
        XCTAssertNil(cache.peekURL(index: 0))
        try writer.write(contentsOf: bytes[ends[1]...])
        XCTAssertTrue(cache.adopt(index: 0, stagingPath: staging, byteCount: bytes.count))
        try await read(through: source.durationSeconds + 0.2, into: &progressive)
        XCTAssertFalse(reference.samples.isEmpty)
        XCTAssertEqual(progressive.timestamps, reference.timestamps)
        XCTAssertEqual(progressive.samples, reference.samples)
    }

    @MainActor
    func testMultichannelRemuxBoostKeepsRenderingAcrossSegmentsAndSeeks() async throws {
        // Annex-B stays on native remux without simulator hardware decoding. Channel-only
        // E-AC-3 requires no consent.
        let url = try XCTUnwrap(Bundle.module.url(forResource: "seekable-boost", withExtension: "ts", subdirectory: "Fixtures"))
        let engine = try PlozzigenVideoEngine()
        engine.configureLiveOutput(.init(isAudible: false))
        defer { engine.stop() }
        await engine.load(request: .init(item: .init(id: "legacy", title: "Legacy", kind: .movie), streamURL: url),
                          startPosition: 0)
        let player = try XCTUnwrap(engine.nowPlayingPlayer)
        let item = try XCTUnwrap(player.currentItem)
        player.isMuted = true
        player.volume = 0.375
        let frames = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(frames)
        defer { item.remove(frames) }
        try await waitForAudio {
            engine.currentTime >= 2 && frames.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil) != nil
        }
        XCTAssertEqual(engine.liveSnapshot.route, .localHLS)
        engine.pause()
        let position = engine.currentTime
        let selected = try XCTUnwrap(engine.currentAudioTrackID)
        XCTAssertFalse(engine.capabilities.contains(.surroundVolumeBoost))
        engine.setVolumeBoost(.half)
        XCTAssertNil(engine.spatialBoostPrompt)
        try await waitForAudio { engine.volumeBoost == .half }
        if #available(tvOS 27, iOS 27, macOS 27, *) {
            XCTAssertFalse(item.outputs.contains { $0 is AVPlayerItemSampleBufferOutput },
                           "Copied surround audio must work without AVPlayer's decoded output")
        }
        XCTAssertTrue(engine.nowPlayingPlayer === player && player.currentItem === item)
        XCTAssertEqual(player.volume, 0)
        XCTAssertTrue(engine.isPaused)
        XCTAssertEqual(engine.currentTime, position, accuracy: 0.3)
        XCTAssertEqual(engine.currentAudioTrackID, selected)
        engine.play()
        var pictures = 0
        var firstInterruption: String?
        try await waitForAudio {
            if firstInterruption == nil, player.volume != 0 || engine.status != .ready {
                firstInterruption = "item time \(player.currentTime().seconds), volume \(player.volume), status \(engine.status)"
            }
            if frames.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil) != nil { pictures += 1 }
            return engine.currentTime >= 10
        }
        XCTAssertGreaterThan(pictures, 10)
        XCTAssertNil(firstInterruption, "Boosted audio should cover the playhead across fragment boundaries")
        XCTAssertEqual(engine.volumeBoost, .half)
        engine.setVolumeBoost(.double)
        try await waitForAudio { engine.volumeBoost == .double }
        await engine.seek(to: 3)
        try await waitForAudio { (3.5..<8).contains(engine.currentTime) && engine.volumeBoost == .double }
        engine.setVolumeBoost(.off)
        XCTAssertTrue(engine.nowPlayingPlayer === player && player.currentItem === item)
        XCTAssertEqual(engine.liveSnapshot.route, .localHLS)
        XCTAssertFalse(engine.isPaused)
        XCTAssertEqual(engine.currentAudioTrackID, selected)
        XCTAssertEqual(engine.volumeBoost, .off)
        XCTAssertEqual(player.volume, 0.375)
        XCTAssertTrue(player.isMuted)
        try await waitForAudio { (4..<8).contains(engine.currentTime) }
    }

    @MainActor
    func testCachedRemuxWaveformStaysWithinOneAudioBlockOfNativeAfterSeeks() async throws {
        guard #available(tvOS 27, iOS 27, macOS 27, *) else { throw XCTSkip("Native decoded reference requires OS 27") }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "seekable-boost", withExtension: "ts", subdirectory: "Fixtures"))
        let engine = try AetherEngine()
        engine.volume = 0
        defer { engine.stop() }
        try await engine.load(url: url)
        let session = try XCTUnwrap(engine.nativeVideoSession)
        let player = try XCTUnwrap(engine.currentAVPlayer)
        player.isMuted = true
        let item = try XCTUnwrap(player.currentItem)
        let tag = kAudioChannelLayoutTag_MPEG_5_1_A
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: true,
                                   channelLayout: try XCTUnwrap(AVAudioChannelLayout(layoutTag: tag)))
        let configuration = AVPlayerItemSampleBufferOutputAudioConfiguration()
        configuration.requestedAudioFormat = format.formatDescription
        let native = AVPlayerItemSampleBufferOutput(configuration: configuration)
        item.add(native)
        defer { item.remove(native) }
        let timeline = RemuxGainSamples.Timeline.onDemand(
            item, planOrigin: session.firstKeyframeSeconds, axis: engine.presentationAxisMirror
        )
        let cached = RemuxGainSamples(session: session, timeline: timeline, sampleRate: 48_000,
                                     layout: kAudioChannelLayoutTag_AAC_5_1)

        func leftChannel(_ pcm: CMSampleBuffer) -> [Float] {
            guard let block = pcm.dataBuffer, block.dataLength == pcm.numSamples * 24 else { return [] }
            var channels = [Float](repeating: 0, count: pcm.numSamples * 6)
            let status = channels.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            return status == noErr ? stride(from: 0, to: channels.count, by: 6).map { channels[$0] } : []
        }
        try await waitForAudio { item.status == .readyToPlay && !engine.presentationAxisMap.isEmpty }
        // AVPlayer may retain or discard contiguous samples after a seek. Compare the
        // actual waveform rather than assuming eviction.
        for (target, seek) in [(2.0, true), (10.0, true), (2.0, true), (10.0, false), (3.0, true)] {
            if seek {
                await engine.seek(to: target, exact: true)
                cached.reset()
            }
            player.play()
            var reference = [Float]()
            var first = 0
            try await waitForAudio {
                while let result = native.nextAvailableSampleBuffer() {
                    result.sampleBuffer.withUnsafeSampleBuffer { pcm in
                        let time = pcm.outputPresentationTimeStamp.seconds
                        guard time >= target + 0.3, time < target + 3, pcm.numSamples >= 1024 else { return }
                        reference = Array(leftChannel(pcm).prefix(1024))
                        first = Int((time * 48_000).rounded())
                    }
                    if reference.count == 1024 { return true }
                }
                return false
            }
            let radius = 1536 // One full E-AC-3 frame in either direction.
            let window = first - radius
            let windowTime = Double(window) / 48_000
            try await waitForAudio {
                item.loadedTimeRanges.map(\.timeRangeValue).contains {
                    $0.start.seconds <= windowTime && windowTime < $0.end.seconds
                }
            }
            let length = reference.count + 2 * radius
            var actual = [Float]()
            let deadline = ContinuousClock.now + .seconds(3)
            let gain = VideoVolumeGain()
            while actual.count < length, ContinuousClock.now < deadline {
                guard let packet = try cached.next(at: windowTime) else {
                    try await Task.sleep(for: .milliseconds(5))
                    continue
                }
                let produced = packet.render(0, 1, gain) { pcm in
                    XCTAssertEqual(pcm.formatDescription.flatMap {
                        CMAudioFormatDescriptionGetChannelLayout($0, sizeOut: nil)?.pointee.mChannelLayoutTag
                    }, tag, "The label must describe the decoded channels, not the AAC wire order")
                    let start = Int((pcm.presentationTimeStamp.seconds * 48_000).rounded())
                    let skip = window + actual.count - start
                    let samples = leftChannel(pcm)
                    if samples.indices.contains(skip) {
                        actual.append(contentsOf: samples.dropFirst(skip).prefix(length - actual.count))
                    }
                }
                XCTAssertTrue(produced)
            }
            guard actual.count == length else {
                return XCTFail("Found \(actual.count) cached frames at native frame \(first); axis \(engine.presentationAxisMap.seams)")
            }
            // Decoders may differ in level. Seeded noise distinguishes soundtrack
            // positions that a periodic test tone cannot.
            let count = vDSP_Length(reference.count)
            let norm = vDSP.sumOfSquares(reference)
            let best = actual.withUnsafeBufferPointer { samples in
                (0...2 * radius).map { offset -> (score: Float, lag: Int) in
                    let start = samples.baseAddress! + offset
                    var sum: Float = 0, dot: Float = 0
                    vDSP_svesq(start, 1, &sum, count)
                    vDSP_dotpr(start, 1, reference, 1, &dot, count)
                    let energy = sqrt(norm * sum)
                    return (energy > 0 ? dot / energy : 0, offset - radius)
                }.max { $0.score < $1.score }!
            }
            XCTAssertGreaterThan(best.score, 0.9, "Waveform at native frame \(first), lag \(best.lag)")
            XCTAssertLessThanOrEqual(abs(best.lag), 256, "More than one E-AC-3 block from native at frame \(first)")
        }
    }

    @MainActor
    func testBoostOnPlayerManagedHLSKeepsItsOwnPictureAndClock() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "live-boost-51", withExtension: "mp4", subdirectory: "Fixtures"))
        let producer = try AetherEngine()
        producer.volume = 0
        defer { producer.stop() }
        try await producer.load(url: url, options: LoadOptions(isLive: true))
        let playlist = try XCTUnwrap(producer.nativeVideoSession?.masterPlaylistURL)
        let remote = try AetherEngine()
        remote.volume = 0
        defer { remote.stop() }
        var options = LoadOptions(isLive: true)
        options.nativeRemoteHLS = true
        options.preparesNativeHLSVolumeGain = true
        try await remote.load(url: playlist, options: options)
        try await waitForAudio { remote.videoRoute == .remoteBypass && remote.supportsVideoVolumeGain }
        let player = try XCTUnwrap(remote.currentAVPlayer)
        let item = try XCTUnwrap(player.currentItem)
        player.isMuted = true
        player.volume = 0.375
        let pictures = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(pictures)
        defer { item.remove(pictures) }
        XCTAssertTrue(remote.setVideoVolumeGain(2))
        try await waitForAudio { remote.appliedStreamingVideoGain == 2 }
        let start = player.currentTime().seconds
        var frames = 0, lostBoost = false
        try await waitForAudio {
            lostBoost = lostBoost || remote.appliedStreamingVideoGain != 2 || player.volume != 0
            if pictures.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) != nil { frames += 1 }
            return player.currentTime().seconds > start + 4
        }
        XCTAssertFalse(lostBoost, "Do not switch back to native audio between HLS fragments")
        XCTAssertGreaterThan(frames, 5)
        XCTAssertTrue(remote.setVideoVolumeGain(1))
        XCTAssertTrue(player.currentItem === item)
        XCTAssertNil(remote.appliedStreamingVideoGain)
        XCTAssertEqual(player.volume, 0.375)
        XCTAssertTrue(player.isMuted)

        let server = try gainHLSServer()
        addTeardownBlock { await server.stop() }
        let vod = try await server.start().appendingPathComponent("master.m3u8")
        let native = NativeVideoEngine(startsMuted: true, gainReader: PlozzigenNativeGain.read,
                                      makeGainHLSAsset: PlozzigenNativeGain.makeHLSAsset)
        defer { native.stop() }
        await native.load(request: .init(item: .init(id: "playlist", title: "Playlist", kind: .movie),
                                         streamURL: vod), startPosition: 0)
        let nativePlayer = try XCTUnwrap(native.underlyingPlayer)
        let nativeItem = try XCTUnwrap(nativePlayer.currentItem)
        try await waitForAudio { native.capabilities.contains(.volumeBoost) }
        native.setVolumeBoost(.half, replacingSpatialAudio: false)
        try await waitForAudio { native.volumeBoost == .half }
        XCTAssertTrue(nativePlayer.currentItem === nativeItem)
        XCTAssertNil(nativeItem.audioMix, "HLS must not use a progressive track tap")
        XCTAssertTrue(nativePlayer.isMuted)
        native.setVolumeBoost(.off, replacingSpatialAudio: false)
        XCTAssertEqual(native.volumeBoost, .off)
    }

    @MainActor
    func testBoostFollowsSameLanguageHLSCommentaryThroughASeek() async throws {
        let server = try gainHLSServer()
        addTeardownBlock { await server.stop() }
        let url = try await server.start().appendingPathComponent("master.m3u8")
        let native = NativeVideoEngine(startsMuted: true, gainReader: PlozzigenNativeGain.read,
                                      makeGainHLSAsset: PlozzigenNativeGain.makeHLSAsset)
        defer { native.stop() }
        await native.load(request: .init(item: .init(id: "hls", title: "Movie", kind: .movie), streamURL: url),
                          startPosition: 0)
        let player = try XCTUnwrap(native.underlyingPlayer)
        let item = try XCTUnwrap(player.currentItem)
        try await waitForAudio { native.audioTracks.count == 2 }
        let group = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let soundtracks = try XCTUnwrap(group)
        XCTAssertEqual(soundtracks.options.count, 2)
        for (track, option) in zip(native.audioTracks, soundtracks.options) {
            native.selectAudioTrack(track)
            try await waitForAudio {
                native.currentAudioTrackID == track.id && native.capabilities.contains(.volumeBoost)
                    && item.currentMediaSelection.selectedMediaOption(in: soundtracks) == option
            }
            native.setVolumeBoost(.double, replacingSpatialAudio: false)
            try await waitForAudio { player.timeControlStatus == .playing && native.volumeBoost == .double }
            let target = option == soundtracks.defaultOption ? 9.0 : 2.0
            await native.seek(to: target)
            let landed = player.currentTime().seconds
            XCTAssertEqual(landed, target, accuracy: 1, "Native HLS seeks allow one second of tolerance")
            try await waitForAudio {
                (landed + 0.3..<landed + 4).contains(player.currentTime().seconds) && native.volumeBoost == .double
            }
            XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: soundtracks), option)
            XCTAssertTrue(player.currentItem === item && player.isMuted)
            native.setVolumeBoost(.off, replacingSpatialAudio: false)
            XCTAssertEqual(native.volumeBoost, .off)
        }
    }

    @MainActor
    func testHLSBoostOutputSurvivesAnUnreadableTrackDuringASeek() async throws {
        let server = try gainHLSServer()
        addTeardownBlock { await server.stop() }
        let player = AVPlayer(url: try await server.start().appendingPathComponent("main.m3u8"))
        player.isMuted = true
        let item = try XCTUnwrap(player.currentItem)
        try await waitForAudio { item.status == .readyToPlay && !item.tracks.isEmpty }
        let trackID = try XCTUnwrap(item.tracks.compactMap(\.assetTrack).first { $0.mediaType == .audio }).trackID
        let original = GainOutputStub(trackID: Int(trackID)), replacement = GainOutputStub(trackID: Int(trackID))
        var next: GainOutputStub? = original
        var unreadable = 0
        let session = NativePlaybackGainSession()
        defer { session.stop() }
        session.bind(player: player, item: item, isHLS: true, reader: { _, _, _, _ in
            if next == nil { unreadable += 1 }
            return next
        }) {}
        try await waitForAudio { session.route == .ordinary }
        XCTAssertTrue(session.set(.double, spatial: false))

        next = nil
        NotificationCenter.default.post(name: AVPlayerItem.mediaSelectionDidChangeNotification, object: item)
        try await waitForAudio { unreadable > 0 }
        XCTAssertEqual(session.route, .unavailable)

        next = replacement
        NotificationCenter.default.post(name: AVPlayerItem.mediaSelectionDidChangeNotification, object: item)
        try await waitForAudio { session.route == .ordinary }
        XCTAssertFalse(original.stopped, "The attached output must wait for the track to come back")
        XCTAssertTrue(session.set(.double, spatial: false))
        XCTAssertEqual(original.appliedAmplitude, PlayerVolumeBoost.double.amplitude)
        XCTAssertNil(replacement.appliedAmplitude)
    }

    @MainActor
    func testNativeHLSRadioBoostKeepsTheNowPlayingItem() async throws {
        let server = try gainHLSServer()
        addTeardownBlock { await server.stop() }
        let station = try await server.start().appendingPathComponent("main.m3u8")
        let host = AudioAVPlayerHost(ownsNowPlaying: false)
        let player = host.avPlayer
        player.isMuted = true
        defer { host.stop() }
        try await host.load(url: station, startPosition: nil, httpHeaders: [:], preparesGain: true)
        host.play()
        let item = try XCTUnwrap(player.currentItem)
        let session = NativePlaybackGainSession()
        defer { session.stop() }
        XCTAssertTrue(NativeItemVolumeGain.isHLS(item))
        session.bind(player: player, item: item, isHLS: NativeItemVolumeGain.isHLS(item), reader: PlozzigenNativeGain.read) {}
        try await waitForAudio { session.route == .ordinary }
        XCTAssertTrue(session.set(.double, spatial: false))
        try await waitForAudio { session.appliedAmplitude == PlayerVolumeBoost.double.amplitude }
        host.volume = 0.375
        XCTAssertEqual(player.volume, 0, "A policy update must not re-enable the native copy of boosted audio")
        host.volume = 0
        XCTAssertTrue(session.set(.off, spatial: false))
        XCTAssertNil(session.appliedAmplitude)
        XCTAssertEqual(player.volume, 0, "Stopping gain must preserve the latest mute policy")
        XCTAssertTrue(player.currentItem === item && player.isMuted)
    }

    @MainActor
    func testHLSRelayResolvesVariablesBeforeSealingAndCapturingAudio() async throws {
        let server = try gainHLSServer()
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let url = try XCTUnwrap(URL(string: "/variables.m3u8?media=sub%2Fmain", relativeTo: base)?.absoluteURL)
        let relay = try XCTUnwrap(RemoteHLSStandIn.relayOnly(originURL: url, httpHeaders: [:],
                                                            timelineOrigin: nil, captureAudio: true, proxied: false))
        defer { relay.tearDown() }
        let client = URLSession(configuration: .ephemeral)
        defer { client.invalidateAndCancel() }
        func lines(_ url: URL) async throws -> [String] {
            let (body, response) = try await client.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return String(decoding: body, as: UTF8.self).components(separatedBy: .newlines)
        }
        let master = try await lines(relay.masterURL)
        let child = try XCTUnwrap(master.first { $0.hasPrefix("http") }.flatMap { URL(string: $0) })
        let media = try await lines(child)
        let segment = try XCTUnwrap(media.first { $0.hasPrefix("http") }.flatMap { URL(string: $0) })
        XCTAssertFalse(segment.absoluteString.contains("main.mp4"))
        var request = URLRequest(url: segment)
        request.setValue("bytes=764-21051", forHTTPHeaderField: "Range")
        let (bytes, response) = try await client.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 206)
        let original = try XCTUnwrap(Bundle.module.url(forResource: "main", withExtension: "mp4", subdirectory: "Fixtures/GainHLS"))
        XCTAssertEqual(bytes, try Data(contentsOf: original).subdata(in: 764..<21052))
    }

    @MainActor
    func testBoostKeepsRepairedAndSubtitleWrappedAssets() async throws {
        let server = try gainHLSServer()
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let engine = NativeVideoEngine(startsMuted: true, gainReader: PlozzigenNativeGain.read,
                                      makeGainHLSAsset: PlozzigenNativeGain.makeHLSAsset)
        defer { engine.stop() }
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie, runtime: 6)
        var repaired = PlaybackRequest(item: movie, streamURL: base.appendingPathComponent("repair.m3u8"),
                                       isTranscoding: true, sourceProvider: .emby)
        repaired.streamingOptions = .init(quality: .low)
        repaired.negotiatedStreamingVideoCodec = .hevc
        var cases = [(repaired, "plozz-stream")]
        #if os(iOS)
        var wrapped = PlaybackRequest(item: movie, streamURL: base.appendingPathComponent("quiet-aac.mp4"))
        wrapped.subtitleTracks = [.init(id: 1, kind: .subtitle, displayTitle: "English", language: "en",
                                        deliverySource: .localFile(base.appendingPathComponent("sub.vtt")))]
        cases.append((wrapped, SubtitleHLSComposer.scheme))
        #endif
        for (request, scheme) in cases {
            await engine.load(request: request, startPosition: 0)
            let player = try XCTUnwrap(engine.underlyingPlayer)
            let item = try XCTUnwrap(player.currentItem)
            XCTAssertEqual((item.asset as? AVURLAsset)?.url.scheme, scheme)
            try await waitForAudio { engine.capabilities.contains(.volumeBoost) }
            engine.setVolumeBoost(.double, replacingSpatialAudio: false)
            try await waitForAudio { engine.volumeBoost == .double && player.currentTime().seconds > 0.4 }
            engine.setVolumeBoost(.off, replacingSpatialAudio: false)
            XCTAssertTrue(player.currentItem === item && player.isMuted)
            XCTAssertEqual(engine.volumeBoost, .off)
            engine.stop()
        }
    }

    private func gainHLSServer() throws -> LoopbackHTTPServer {
        let directory = try XCTUnwrap(Bundle.module.url(forResource: "GainHLS", withExtension: nil, subdirectory: "Fixtures"))
        var files: [String: Data] = [:]
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            files["/" + url.lastPathComponent] = try Data(contentsOf: url)
        }
        for (name, ext, folder) in [("hevc-empty-sdtp-init", "mp4", nil), ("hevc-empty-sdtp-0", "m4s", nil),
                                    ("quiet-aac", "mp4", "Fixtures")] {
            let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: folder))
            files["/" + url.lastPathComponent] = try Data(contentsOf: url)
        }
        files["/repair.m3u8"] = Data("""
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-TARGETDURATION:6
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-MAP:URI="hevc-empty-sdtp-init.mp4"
        #EXTINF:6,
        hevc-empty-sdtp-0.m4s
        #EXT-X-ENDLIST

        """.utf8)
        files["/sub.vtt"] = Data("WEBVTT\n\n".utf8)
        files["/sub/main.mp4"] = files["/main.mp4"]
        files["/variables.m3u8?media=sub%2Fmain"] = Data("""
        #EXTM3U
        #EXT-X-VERSION:11
        #EXT-X-DEFINE:QUERYPARAM="media"
        #EXT-X-DEFINE:NAME="asset",VALUE="{$media}.mp4"
        #EXT-X-STREAM-INF:BANDWIDTH=128000
        child.m3u8
        """.utf8)
        files["/child.m3u8"] = Data("""
        #EXTM3U
        #EXT-X-DEFINE:IMPORT="asset"
        #EXT-X-TARGETDURATION:2
        #EXT-X-MAP:URI="{$asset}",BYTERANGE="764@0"
        #EXTINF:2,
        #EXT-X-BYTERANGE:20288@764
        {$asset}
        #EXT-X-ENDLIST
        """.utf8)
        return try LoopbackHTTPServer { [files] request in
            guard let body = files[request.target] else { return .init(status: 404) }
            var headers = ["Content-Type": request.target.split(separator: "?").first?.hasSuffix("m3u8") == true ? "application/vnd.apple.mpegurl" : "video/mp4",
                           "Accept-Ranges": "bytes"]
            guard let range = request.headers["range"] else { return .init(headers: headers, body: body) }
            let parts = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            guard range.hasPrefix("bytes="), parts.count == 2, let first = Int(parts[0]), body.indices.contains(first) else {
                return .init(status: 416)
            }
            let last = min(Int(parts[1]) ?? body.count - 1, body.count - 1)
            guard last >= first else { return .init(status: 416) }
            headers["Content-Range"] = "bytes \(first)-\(last)/\(body.count)"
            return .init(status: 206, headers: headers, body: body.subdata(in: first..<(last + 1)))
        }
    }

    @MainActor
    func testLegacyHLSAmplifiesNativeSelectedWaveformAtTheSameItemTime() async throws {
        guard #available(iOS 27, tvOS 27, macOS 27, *) else { throw XCTSkip("Native PCM reference requires OS 27") }
        let server = try gainHLSServer()
        addTeardownBlock { await server.stop() }
        let url = try await server.start().appendingPathComponent("master.m3u8")
        let relay = try XCTUnwrap(RemoteHLSStandIn.relayOnly(originURL: url, httpHeaders: [:],
                                                            timelineOrigin: nil, captureAudio: true, proxied: false))
        defer { relay.tearDown() }
        let media = try XCTUnwrap(relay.server.relay?.gainMedia)
        let player = AVPlayer(url: relay.masterURL)
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        let item = try XCTUnwrap(player.currentItem)
        let tag = kAudioChannelLayoutTag_Stereo
        let speakers = try XCTUnwrap(AVAudioChannelLayout(layoutTag: tag))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: true, channelLayout: speakers)
        let configuration = AVPlayerItemSampleBufferOutputAudioConfiguration()
        configuration.requestedAudioFormat = format.formatDescription
        let reference = AVPlayerItemSampleBufferOutput(configuration: configuration)
        item.add(reference)
        defer { item.remove(reference) }
        player.play()
        try await waitForAudio { item.status == .readyToPlay }
        let group = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let soundtracks = try XCTUnwrap(group)
        XCTAssertEqual(soundtracks.options.count, 2)
        func samples(_ pcm: CMSampleBuffer) -> [Float] {
            guard let block = pcm.dataBuffer, block.dataLength == pcm.numSamples * 8 else { return [] }
            var values = [Float](repeating: 0, count: pcm.numSamples * 2)
            let status = values.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            return status == noErr ? values : []
        }
        for (i, option) in soundtracks.options.enumerated() {
            item.select(option, in: soundtracks)
            let target = i == 0 ? 9.0 : 2.0
            _ = await player.seek(to: CMTime(seconds: target, preferredTimescale: 48_000),
                                  toleranceBefore: .zero, toleranceAfter: .zero)
            var expected = [Float](), frame = 0
            try await waitForAudio {
                while let result = reference.nextAvailableSampleBuffer() {
                    result.sampleBuffer.withUnsafeSampleBuffer { pcm in
                        let time = pcm.outputPresentationTimeStamp.seconds
                        guard (target + 0.4..<target + 3).contains(time), pcm.numSamples >= 512 else { return }
                        expected = Array(samples(pcm).prefix(1024))
                        frame = Int((time * 48_000).rounded())
                    }
                    if expected.count == 1024 { return true }
                }
                return false
            }
            let cursor = LegacyHLSGainCursor(media: media, item: item, rate: 48_000, layout: tag)
            cursor.audioName = await RemoteHLSMediaSelection.playlistName(of: option)
            XCTAssertNotNil(cursor.audioName)
            let gain = VideoVolumeGain(previous: 2)
            gain.set(2)
            var actual = [Float]()
            let time = Double(frame) / 48_000
            for _ in 0..<120 where actual.count < expected.count {
                for packet in try cursor.read(at: time, epoch: 0) where actual.count < expected.count {
                    let offset = frame + actual.count / 2 - Int((packet.start * 48_000).rounded())
                    guard offset >= 0, offset < packet.count else { continue }
                    XCTAssertTrue(packet.render(0, 2, gain) { pcm in
                        actual.append(contentsOf: samples(pcm).dropFirst(offset * 2).prefix(expected.count - actual.count))
                    })
                }
                if actual.count < expected.count { try await Task.sleep(for: .milliseconds(5)) }
            }
            guard actual.count == expected.count else { return XCTFail("Missing selected audio at \(time)") }
            let referenceEnergy = vDSP.sumOfSquares(expected), actualEnergy = vDSP.sumOfSquares(actual)
            XCTAssertGreaterThan(referenceEnergy, 0)
            let correlation = vDSP.dot(expected, actual) / sqrt(referenceEnergy * actualEnergy)
            XCTAssertGreaterThan(correlation, 0.95, "Wrong soundtrack or timestamp at \(time)")
            XCTAssertEqual(sqrt(actualEnergy / referenceEnergy), 2, accuracy: 0.1)
        }
    }

    func testLegacyHLSResolvesRangedClearKeyAudioAndRejectsProtectedRenditions() throws {
        let playlist = URL(string: "https://example.invalid/sound/stream.m3u8")!
        let media = LegacyHLSGainMedia()
        let text = """
        #EXTM3U
        #EXT-X-TARGETDURATION:2
        #EXT-X-MEDIA-SEQUENCE:1
        #EXT-X-KEY:METHOD=AES-128,URI="test.key"
        #EXTINF:2,
        #EXT-X-BYTERANGE:32@2
        sound.bin
        #EXT-X-ENDLIST
        """
        media.observe(playlist: text, url: playlist)
        let key = playlist.deletingLastPathComponent().appendingPathComponent("test.key")
        let body = playlist.deletingLastPathComponent().appendingPathComponent("sound.bin")
        media.store(Data(0..<16), url: key, range: nil)
        let encrypted = try XCTUnwrap(Data(base64Encoded: "U7zl0fwU4686/YwjamJ0ymZehWF8f7QIDgfyzLqjAUU="))
        media.store(Data([7, 9]) + encrypted, url: body, range: nil)
        let payload = try XCTUnwrap(media.payload(at: 0.5, date: nil, audioName: nil))
        XCTAssertEqual(String(decoding: payload.bytes, as: UTF8.self), "soundtrack-12345")
        media.observe(playlist: text.replacingOccurrences(of: "METHOD=AES-128", with: "METHOD=SAMPLE-AES"), url: playlist)
        XCTAssertFalse(media.accepts(key, length: 16))
        XCTAssertNil(try media.payload(at: 0.5, date: nil, audioName: nil))
    }

    func testLiveGainKeepsTheItemAxisAcrossSlidingWindows() throws {
        let playlist = URL(string: "https://example.invalid/live.m3u8")!
        let media = LegacyHLSGainMedia()
        func publish(_ sequence: Int, _ discontinuity: Int, _ fragments: String) {
            media.observe(playlist: """
            #EXTM3U
            #EXT-X-TARGETDURATION:2
            #EXT-X-MEDIA-SEQUENCE:\(sequence)
            #EXT-X-DISCONTINUITY-SEQUENCE:\(discontinuity)
            \(fragments)
            """, url: playlist)
        }
        for i in [0, 1, 2, 8, 9] {
            media.store(Data([UInt8(i)]), url: playlist.deletingLastPathComponent().appendingPathComponent("\(i).ts"), range: nil)
        }
        publish(0, 0, "#EXTINF:2,\n0.ts\n#EXTINF:2,\n1.ts")
        publish(1, 0, "#EXTINF:2,\n1.ts\n#EXT-X-DISCONTINUITY\n#EXTINF:2,\n2.ts")
        let overlap = try XCTUnwrap(media.payload(at: 4.5, date: nil, audioName: nil, seekableStart: 2))
        XCTAssertEqual(overlap.bytes, Data([2]))
        XCTAssertEqual(overlap.fragment.start, 4)
        XCTAssertEqual(overlap.fragment.discontinuity, 1)

        publish(8, 2, "#EXTINF:2,\n8.ts\n#EXTINF:2,\n9.ts")
        XCTAssertNil(try media.payload(at: 2.5, date: nil, audioName: nil))
        let resumed = try XCTUnwrap(media.payload(at: 72.5, date: nil, audioName: nil, seekableStart: 70))
        XCTAssertEqual(resumed.bytes, Data([9]))
        XCTAssertEqual(resumed.fragment.start, 72)
        XCTAssertEqual(resumed.fragment.discontinuity, 2)
    }

    func testAdaptiveGainDoesNotGuessAnUnavailableOrProtectedVariant() throws {
        let base = URL(string: "https://example.invalid/")!
        let media = LegacyHLSGainMedia()
        media.observe(playlist: """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=200000
        high.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=100000
        low.m3u8
        """, url: base.appendingPathComponent("master.m3u8"))
        let high = base.appendingPathComponent("high.m3u8")
        let low = base.appendingPathComponent("low.m3u8")
        let text = "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\nhigh.ts\n#EXT-X-ENDLIST"
        media.observe(playlist: text, url: high)
        media.store(Data([1]), url: base.appendingPathComponent("high.ts"), range: nil)
        media.rendition(audio: nil, video: low)
        XCTAssertNil(try media.payload(at: 0.5, date: nil, audioName: nil))
        media.observe(playlist: text.replacingOccurrences(of: "high.ts", with: "low.ts"), url: low)
        media.store(Data([2]), url: base.appendingPathComponent("low.ts"), range: nil)
        XCTAssertEqual(try media.payload(at: 0.5, date: nil, audioName: nil)?.bytes, Data([2]))
        media.rendition(audio: nil, video: nil)
        XCTAssertNil(try media.payload(at: 0.5, date: nil, audioName: nil))
        media.observe(playlist: text.replacingOccurrences(of: "#EXTINF:", with: "#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"key\"\n#EXTINF:"), url: low)
        XCTAssertNil(try media.payload(at: 0.5, date: nil, audioName: nil))
        media.rendition(audio: nil, video: high)
        XCTAssertEqual(try media.payload(at: 0.5, date: nil, audioName: nil)?.bytes, Data([1]))
    }

    func testLegacyGainRecoversEvictedBytesAfterATransientFailure() async throws {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let body = Data([1, 2, 3, 4])
        let server = try LoopbackHTTPServer { request in
            guard request.target == "/first.ts" else { return .init(status: 404) }
            let count = attempts.withLock { $0 += 1; return $0 }
            return count == 1 ? .init(status: 500) : .init(body: body)
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let media = LegacyHLSGainMedia(byteLimit: 4)
        let relay = HLSOriginRelay(gainMedia: media)
        defer { relay.stop() }
        relay.allow(base)
        media.observe(playlist: "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\nfirst.ts\n#EXTINF:2,\nsecond.ts\n#EXT-X-ENDLIST",
                      url: base.appendingPathComponent("stream.m3u8"))
        let first = base.appendingPathComponent("first.ts"), second = base.appendingPathComponent("second.ts")
        XCTAssertTrue(media.reserve(first, length: 4))
        XCTAssertFalse(media.reserve(second, length: 1))
        media.store(body, url: first, range: nil, reservation: 4)
        media.release(4)
        media.store(Data([5, 6, 7, 8]), url: second, range: nil)
        XCTAssertThrowsError(try media.payload(at: 0.5, date: nil, audioName: nil))
        XCTAssertEqual(try media.payload(at: 0.5, date: nil, audioName: nil)?.bytes, body)
        XCTAssertEqual(attempts.withLock { $0 }, 2)
    }

    @MainActor
    func testVolumeBoostSurvivesNewPlayersAndUnsupportedVideosUntilTurnedOff() async throws {
        guard #available(tvOS 27, iOS 27, macOS 27, *) else { throw XCTSkip("Decoded HLS output requires OS 27") }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = try XCTUnwrap(Bundle.module.url(
            forResource: "quiet-aac", withExtension: "mp4", subdirectory: "Fixtures"
        ))
        func play(_ id: String, sharedAudio: Bool = false,
                  _ check: (PlozzigenVideoEngine) async throws -> Void) async throws {
            let engine = try PlozzigenVideoEngine(playbackPreferences: .init(defaults: defaults, namespace: "one"))
            defer { engine.stop() }
            engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: sharedAudio))
            await engine.load(request: .init(item: .init(id: id, title: id, kind: .movie), streamURL: url),
                              startPosition: 0)
            try await waitForAudio { engine.status == .ready && engine.liveTelemetry?.audioDelivery != nil }
            engine.pause()
            try await check(engine)
        }

        try await play("first") { engine in
            engine.setVolumeBoost(.half)
            XCTAssertEqual(engine.volumeBoost, .half)
            XCTAssertTrue(engine.isPaused)
            XCTAssertEqual(PlaybackPreferencesStore(defaults: defaults, namespace: "two").loadVolumeBoost(), .off)
            engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true))
            XCTAssertFalse(engine.capabilities.contains(.volumeBoost))
            XCTAssertEqual(engine.volumeBoost, .off)
            XCTAssertEqual(PlaybackPreferencesStore(defaults: defaults, namespace: "one").loadVolumeBoost(), .half)
        }
        try await play("shared", sharedAudio: true) { engine in
            XCTAssertFalse(engine.capabilities.contains(.volumeBoost))
            engine.setVolumeBoost(.off)
            XCTAssertEqual(engine.volumeBoost, .off)
            let preferences = PlaybackPreferencesStore(defaults: defaults, namespace: "one")
            XCTAssertEqual(preferences.loadVolumeBoost(), .half)
            preferences.saveVolumeBoost(.quarter)
            engine.configureLiveOutput(.init(isAudible: false))
            try await waitForAudio { engine.volumeBoost == .quarter }
        }
        try await play("next") { engine in
            try await waitForAudio { engine.volumeBoost == .quarter }
            engine.setVolumeBoost(.off)
        }
        try await play("last") { engine in
            XCTAssertTrue(engine.capabilities.contains(.volumeBoost))
            XCTAssertEqual(engine.volumeBoost, .off)
            XCTAssertEqual(PlaybackPreferencesStore(defaults: defaults, namespace: "one").loadVolumeBoost(), .off)
        }
    }

    func testSoftwareBoostRestoresUnityForHighRateSurroundAndEvictedPreroll() throws {
        let output = AudioOutput(supportsVideoGain: true)
        output.volume = 0
        defer { output.stop() }
        let rate = 192_000, channels = 8
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_7_1_C))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate),
                                   interleaved: true, channelLayout: layout).formatDescription
        let pcm = [Float](repeating: 0.125, count: channels * rate)
        func enqueue(_ second: Int) throws {
            let sample = try XCTUnwrap(pcm.withUnsafeBytes {
                AudioSampleBuffers.make(bytes: $0, seconds: Double(second), formatDescription: format,
                                        sampleCount: rate, compressedPacket: false)
            })
            XCTAssertTrue(output.enqueue(sampleBuffer: sample))
        }
        output.seekClock(to: .zero, rate: 0)
        output.setPlaybackEnabled(false)
        XCTAssertTrue(output.setVideoGain(2))
        for second in 0..<4 { try enqueue(second) }
        let observed = OSAllocatedUnfairLock(initialState: [(Double, Float)]())
        output.didEnqueueSampleBufferForTesting = { buffer in
            guard let block = buffer.dataBuffer else { return }
            var value: Float = 0
            guard CMBlockBufferCopyDataBytes(block, atOffset: block.dataLength - 4,
                                             dataLength: 4, destination: &value) == noErr else { return }
            observed.withLock { $0.append((buffer.presentationTimeStamp.seconds, value)) }
        }
        func checkUnity(from start: Int, through end: Int) {
            observed.withLock { $0.removeAll() }
            XCTAssertTrue(output.setVideoGain(1))
            XCTAssertEqual(output.appliedVideoGain, 1)
            let replay = observed.withLock { $0 }
            XCTAssertEqual(replay.map(\.0), (start...end).map(Double.init))
            XCTAssertTrue(replay.allSatisfy { $0.1 == 0.125 })
        }
        // A normal four-second decode lead exceeds 16 MiB.
        checkUnity(from: 0, through: 3)
        XCTAssertTrue(output.setVideoGain(2))
        // A discontinuity invalidates gain history, but shared-output reset must still
        // restore unity.
        try enqueue(12)
        XCTAssertFalse(output.setVideoGain(3))
        XCTAssertEqual(output.appliedVideoGain, 2)
        checkUnity(from: 12, through: 12)
        XCTAssertEqual(output.currentTime.seconds, 0)
    }

    @MainActor
    func testLiveBoostChangesKeepPresentingVideoOnTheSameItem() async throws {
        try await checkNativeBoostContinuity(spatial: false)
    }

    @MainActor
    func testBoostedAudioCoversTheMovingPlayheadWhileTheMainActorIsBusy() async throws {
        guard #available(tvOS 27, iOS 27, macOS 27, *) else { throw XCTSkip("Decoded HLS output requires OS 27") }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "live-boost-51", withExtension: "mp4", subdirectory: "Fixtures"))
        let engine = try AetherEngine()
        engine.volume = 0
        defer { engine.stop() }
        try await engine.load(url: url, options: LoadOptions(isLive: true))
        try await waitForAudio { engine.supportsVideoVolumeGain && engine.currentAVPlayer?.rate == 1 }
        let player = try XCTUnwrap(engine.currentAVPlayer)
        player.isMuted = true
        player.volume = 0.375
        XCTAssertTrue(engine.setVideoVolumeGain(2))
        try await waitForAudio { engine.appliedStreamingVideoGain == 2 }
        let gain = try XCTUnwrap(engine.streamingGain as? StreamingVideoGain)
        let initialTail = try XCTUnwrap(gain.queuedAudioEnd)
        let deadline = ContinuousClock.now + .seconds(2)
        // Block this actor past the queued tail to expose any producer that depends on the
        // UI thread for its next buffer.
        func checkCoverage() throws {
            repeat {
                let now = player.currentTime().seconds
                XCTAssertGreaterThan(try XCTUnwrap(gain.queuedAudioEnd), now)
                XCTAssertEqual(player.volume, 0)
                XCTAssertTrue(player.isMuted)
                if now > initialTail + 0.15 { return }
                Thread.sleep(forTimeInterval: 0.01)
            } while ContinuousClock.now < deadline
            XCTFail("The video clock must advance past the original buffered audio")
        }
        try checkCoverage()
    }

    @MainActor
    func testSpatialTrackRequiresExplicitSurroundBoostAndRestoresNativeOnTheSameItem() async throws {
        try await checkNativeBoostContinuity(spatial: true)
    }

    @MainActor
    func testStreamingRendererBoostsEverySpeakerAndPreservesPresentationTime() async throws {
        guard #available(tvOS 27, iOS 27, macOS 27, *) else { throw XCTSkip("Decoded HLS output requires OS 27") }
        for layout in [kAudioChannelLayoutTag_MPEG_5_1_A, kAudioChannelLayoutTag_MPEG_7_1_C] {
            let speakers = try XCTUnwrap(AVAudioChannelLayout(layoutTag: layout))
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                       interleaved: true, channelLayout: speakers).formatDescription
            let channels = Int(speakers.channelCount), frames = 512
            let signal = (0..<channels).map { Float($0 + 1) * 0.01 }
            let pcm = (0..<frames).flatMap { _ in signal }
            let input = CMReadySampleBuffer(audioDataBuffer: CMReadOnlyDataBlockBuffer(pcm.withUnsafeBytes { Data($0) }),
                                            formatDescription: format, sampleCount: frames,
                                            presentationTimeStamp: CMTime(value: 48_000, timescale: 48_000))
            let gain = VideoVolumeGain()
            gain.set(2)
            let result = StreamingVideoGain.copyBoosted(.init(input), format: format, gain: gain, skip: 24)
            let output = try XCTUnwrap(result)
            XCTAssertEqual(output.outputPresentationTimeStamp.seconds, 1.0005, accuracy: 0.000001)
            XCTAssertEqual(output.sampleCount, frames - 24)
            let frameBytes = channels * MemoryLayout<Float>.size
            var copied = [Float](repeating: 0, count: channels)
            let status = copied.withUnsafeMutableBytes { dest in
                output.content.withUnsafeBlockBuffer { block in
                    CMBlockBufferCopyDataBytes(block, atOffset: (output.sampleCount - 1) * frameBytes,
                                               dataLength: frameBytes, destination: dest.baseAddress!)
                }
            }
            XCTAssertEqual(status, noErr)
            for channel in 0..<channels {
                XCTAssertEqual(copied[channel], signal[channel] * 2, accuracy: 0.00001)
            }
        }
    }

    @MainActor
    private func checkNativeBoostContinuity(spatial: Bool) async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = PlaybackPreferencesStore(defaults: defaults, namespace: "native")
        if spatial { preferences.saveVolumeBoost(.half) }
        let url = try XCTUnwrap(Bundle.module.url(
            forResource: spatial ? "live-boost-joc" : "live-boost-51", withExtension: "mp4", subdirectory: "Fixtures"
        ))
        let engine = try PlozzigenVideoEngine(playbackPreferences: preferences)
        engine.configureLiveOutput(.init(isAudible: false))
        defer { engine.stop() }
        // Live H.264 uses native remux despite simulator VOD routing. The bundled JOC flag
        // is synthetic over silent 5.1; a local reference can exercise real objects.
        let source = spatial ? ProcessInfo.processInfo.environment["PLOZZ_TEST_JOC_VIDEO"].map {
            URL(fileURLWithPath: $0)
        } ?? url : url
        await engine.loadLive(url: source, httpHeaders: [:])
        try await waitForAudio { engine.capabilities.contains(.volumeBoost) }
        let player = try XCTUnwrap(engine.nowPlayingPlayer)
        let item = try XCTUnwrap(player.currentItem)
        player.isMuted = true
        player.volume = 0.375
        XCTAssertEqual(engine.capabilities.contains(.surroundVolumeBoost), spatial)
        if spatial {
            try await waitForAudio { engine.spatialBoostPrompt != nil }
            let initial = try XCTUnwrap(engine.spatialBoostPrompt)
            XCTAssertEqual(initial.level, .half)
            engine.setVolumeBoost(.extra300)
            XCTAssertEqual(engine.volumeBoost, .off)
            XCTAssertNil(item.audioMix, "Neither restored gain nor an ordinary boost action can replace spatial audio")
            engine.resolveSpatialBoost(initial, keepOn: false)
            XCTAssertNil(engine.spatialBoostPrompt)
            XCTAssertEqual(preferences.loadVolumeBoost(), .half)
            XCTAssertEqual(preferences.volumeBoostForSpatialAudio, false)
            XCTAssertNil(PlaybackPreferencesStore(defaults: defaults, namespace: "other").volumeBoostForSpatialAudio)
            engine.resolveSpatialBoost(initial, keepOn: true)
            XCTAssertEqual(preferences.volumeBoostForSpatialAudio, false)
        }
        func audioOutputs() -> [AVPlayerItemOutput] {
            if #available(tvOS 27, iOS 27, macOS 27, *) {
                return item.outputs.filter { $0 is AVPlayerItemSampleBufferOutput }
            }
            return []
        }
        XCTAssertTrue(audioOutputs().isEmpty)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        defer { item.remove(output) }
        engine.play()
        var previous = -1.0
        func awaitFrame(line: UInt = #line) async throws {
            try await waitForAudio(line: line) {
                let time = output.itemTime(forHostTime: CACurrentMediaTime())
                guard time.seconds > previous, output.hasNewPixelBuffer(forItemTime: time),
                      let frame = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return false }
                guard CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { return false }
                defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
                guard let pixels = CVPixelBufferGetBaseAddress(frame) else { return false }
                let center = CVPixelBufferGetBytesPerRow(frame) * (CVPixelBufferGetHeight(frame) / 2)
                    + 4 * (CVPixelBufferGetWidth(frame) / 2)
                XCTAssertGreaterThan(pixels.load(fromByteOffset: center, as: UInt8.self), 32, line: line)
                previous = time.seconds
                return true
            }
        }
        try await awaitFrame()
        for level in [PlayerVolumeBoost.quarter, .double, .extra300, .off] {
            engine.setVolumeBoost(level, replacingSpatialAudio: spatial)
            if spatial, level == .quarter {
                let reconsider = try XCTUnwrap(engine.spatialBoostPrompt)
                XCTAssertTrue(audioOutputs().isEmpty)
                XCTAssertEqual(preferences.loadVolumeBoost(), .half)
                engine.resolveSpatialBoost(reconsider, keepOn: true)
                XCTAssertNil(engine.spatialBoostPrompt)
                XCTAssertEqual(preferences.volumeBoostForSpatialAudio, true)
            }
            if level == .quarter {
                XCTAssertEqual(engine.volumeBoost, .off, "Attaching a decoder is not evidence of applied gain")
            }
            try await waitForAudio { engine.volumeBoost == level }
            try await awaitFrame()
            XCTAssertTrue(player.currentItem === item)
            XCTAssertTrue(engine.nowPlayingPlayer === player)
            if #available(tvOS 27, iOS 27, macOS 27, *) {
                XCTAssertEqual(audioOutputs().count, level == .off ? 0 : 1)
            }
            XCTAssertEqual(player.volume, level == .off ? 0.375 : 0)
            XCTAssertTrue(player.isMuted)
            if level == .double {
                engine.pause()
                XCTAssertEqual(engine.volumeBoost, level)
                engine.play()
                let start = previous
                while previous < start + 1 { try await awaitFrame() }
                XCTAssertEqual(engine.volumeBoost, level, "Gain must outlive the initial preroll buffer")
                if spatial {
                    let range = try XCTUnwrap(item.seekableTimeRanges.first?.timeRangeValue)
                    let target = CMTimeAdd(range.start, CMTime(seconds: 1, preferredTimescale: 600))
                    let sought = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                    XCTAssertTrue(sought)
                    previous = -1
                    try await awaitFrame()
                    try await waitForAudio { engine.volumeBoost == level }
                }
            }
        }
        if spatial {
            XCTAssertEqual(preferences.volumeBoostForSpatialAudio, false)
            XCTAssertEqual(preferences.loadVolumeBoost(), .extra300)
            engine.setVolumeBoost(.double, replacingSpatialAudio: true)
            let stale = try XCTUnwrap(engine.spatialBoostPrompt)
            engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true))
            engine.resolveSpatialBoost(stale, keepOn: true)
            XCTAssertTrue(audioOutputs().isEmpty)
            engine.configureLiveOutput(.init(isAudible: false))
            XCTAssertEqual(engine.volumeBoost, .off)
            XCTAssertNil(engine.spatialBoostPrompt)
            XCTAssertEqual(preferences.volumeBoostForSpatialAudio, false)
            engine.stop()
            for keepOn in [false, true] {
                let next = try PlozzigenVideoEngine(playbackPreferences: .init(defaults: defaults, namespace: "native"))
                defer { next.stop() }
                next.configureLiveOutput(.init(isAudible: false))
                await next.loadLive(url: source, httpHeaders: [:])
                try await waitForAudio { next.capabilities.contains(.surroundVolumeBoost) }
                XCTAssertNil(next.spatialBoostPrompt)
                if keepOn {
                    next.play()
                    try await waitForAudio { next.volumeBoost == .half }
                } else {
                    XCTAssertEqual(next.volumeBoost, .off)
                    next.setVolumeBoost(.half, replacingSpatialAudio: true)
                    next.resolveSpatialBoost(try XCTUnwrap(next.spatialBoostPrompt), keepOn: true)
                }
            }
        }
    }

    @MainActor
    func testSoftwareBoostKeepsTheClockAndDecoderAcrossRapidChanges() async throws {
        let url = try XCTUnwrap(Bundle.module.url(
            forResource: "quiet-aac", withExtension: "mp4", subdirectory: "Fixtures"
        ))
        let engine = try AetherEngine()
        engine.volume = 0
        defer { engine.stop() }
        try await engine.load(url: url, options: LoadOptions(autoplay: true, preferredDecodePath: .software))
        try await waitForAudio { engine.supportsVideoVolumeGain && engine.clock.currentTime > 0 }
        let generation = engine.loadGeneration
        let host = try XCTUnwrap(engine.softwareHost)
        let start = engine.clock.currentTime
        for gain: Float in [1.25, 4, 2, 1] {
            XCTAssertTrue(engine.setVideoVolumeGain(gain))
        }
        try await waitForAudio { engine.clock.currentTime > start + 0.5 }
        XCTAssertEqual(engine.loadGeneration, generation)
        XCTAssertTrue(engine.softwareHost === host)
        XCTAssertEqual(engine.audioDelivery, .decoded)
    }

    func testSoftwareBoostChangesAlreadyQueuedAudioIncludingThePausedTail() throws {
        let output = AudioOutput(supportsVideoGain: true)
        output.volume = 0
        defer { output.stop() }
        let rate = 48_000
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32,
            sampleRate: Double(rate), channels: 2, interleaved: true)).formatDescription
        let pcm = [Float](repeating: 0.125, count: rate * 2)
        output.seekClock(to: CMTime(value: 3, timescale: 2), rate: 0)
        output.setPlaybackEnabled(false)
        for second in 0..<5 {
            let sample = try XCTUnwrap(pcm.withUnsafeBytes {
                AudioSampleBuffers.make(bytes: $0, seconds: Double(second), formatDescription: format,
                                        sampleCount: rate, compressedPacket: false)
            })
            XCTAssertTrue(output.enqueue(sampleBuffer: sample))
        }
        let epoch = output.epoch, revision = output.clockCommandRevision
        let observed = OSAllocatedUnfairLock(initialState: [(Double, Float)]())
        output.didEnqueueSampleBufferForTesting = { buffer in
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { return }
            var value: Float = 0
            guard CMBlockBufferCopyDataBytes(block, atOffset: CMBlockBufferGetDataLength(block) - 4,
                                             dataLength: 4, destination: &value) == noErr else { return }
            observed.withLock { $0.append((buffer.presentationTimeStamp.seconds, value)) }
        }
        // No new decoded samples arrive. Both gain changes must affect the existing queue
        // tail.
        for amplitude: Float in [2, 1] {
            XCTAssertTrue(output.setVideoGain(amplitude))
            let replay = observed.withLock { rows in defer { rows.removeAll() }; return rows }
            XCTAssertEqual(replay.map(\.0), [1.5, 2, 3, 4])
            for (_, sample) in replay { XCTAssertEqual(sample, 0.125 * amplitude, accuracy: 0.00001) }
            XCTAssertEqual(output.epoch, epoch)
            XCTAssertEqual(output.clockCommandRevision, revision)
            XCTAssertEqual(output.currentTime.seconds, 1.5, accuracy: 0.0001)
            XCTAssertEqual(output.rate, 0)
        }
    }

    func testSoftwareBoostStaysAvailableWhenAudioIsQueuedFarAheadOfThePlayhead() throws {
        let output = AudioOutput(supportsVideoGain: true)
        output.volume = 0
        defer { output.stop() }
        let rate = 48_000
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32,
            sampleRate: Double(rate), channels: 1, interleaved: true)).formatDescription
        let pcm = [Float](repeating: 0.125, count: rate)
        output.seekClock(to: CMTime(value: 1, timescale: 2), rate: 0)
        output.setPlaybackEnabled(false)
        for second in 0..<12 {
            let sample = try XCTUnwrap(pcm.withUnsafeBytes {
                AudioSampleBuffers.make(bytes: $0, seconds: Double(second), formatDescription: format,
                                        sampleCount: rate, compressedPacket: false)
            })
            XCTAssertTrue(output.enqueue(sampleBuffer: sample))
        }
        let replayed = OSAllocatedUnfairLock(initialState: [Double]())
        output.didEnqueueSampleBufferForTesting = { buffer in
            replayed.withLock { $0.append(buffer.presentationTimeStamp.seconds) }
        }
        for amplitude: Float in [2, 1, 1.25] {
            XCTAssertTrue(output.setVideoGain(amplitude))
            XCTAssertEqual(output.appliedVideoGain, amplitude)
            let times = replayed.withLock { rows in defer { rows.removeAll() }; return rows }
            XCTAssertEqual(times, [0.5] + (1..<12).map(Double.init), "No unplayed audio may be dropped")
        }
    }

    @MainActor
    private func waitForAudio(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for playback.", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    func testMP4SubtitleNamesDoNotCollideWithGeneratedNativeRenditionSuffixes() throws {
        let demuxer = Demuxer()
        defer { demuxer.close() }
        try demuxer.open(url: XCTUnwrap(Bundle.module.url(
            forResource: "track-name-collisions", withExtension: "mp4", subdirectory: "Fixtures"
        )))
        let tracks = demuxer.subtitleTrackInfos()
        XCTAssertEqual(tracks.map(\.sourceTitle), ["English", "English", "English 2"])
        let entries = tracks.map { track in
            AetherEngine.NativeSubtitleTrackEntry(
                sourceStreamIndex: track.id, language: track.language, isForced: track.isForced,
                title: track.sourceTitle, isHearingImpaired: track.isHearingImpaired
            )
        }
        let infos = AetherEngine.nativeSubtitleRenditionInfos(for: entries)
        XCTAssertEqual(infos.count, 3)
        XCTAssertEqual(Set(infos.map(\.name)).count, 3)
        XCTAssertEqual(infos.map(\.language), tracks.map(\.language))
        XCTAssertEqual(infos.map(\.isForced), tracks.map(\.isForced))
        XCTAssertEqual(infos.map(\.isHearingImpaired), tracks.map(\.isHearingImpaired))
        let last = try XCTUnwrap(tracks.last)
        XCTAssertEqual(infos.last?.name, AetherEngine.nativeSubtitleRenditionBaseName(
            language: last.language, title: last.sourceTitle
        ))

        let untagged = ["English", "English", "English 2", "English 3", "English"].map {
            AetherEngine.NativeSubtitleTrackEntry(sourceStreamIndex: 0, language: nil, title: $0)
        }
        XCTAssertEqual(
            AetherEngine.nativeSubtitleRenditionInfos(for: untagged).map(\.name),
            ["English", "English 4", "English 2", "English 3", "English 5"]
        )
    }

    func testMP4AuthoredHandlerNamesReachTheEngine() throws {
        for name in ["track-names", "track-metadata-name"] {
            let demuxer = Demuxer()
            defer { demuxer.close() }
            try demuxer.open(url: XCTUnwrap(Bundle.module.url(
                forResource: name, withExtension: "mp4", subdirectory: "Fixtures"
            )))
            XCTAssertEqual(demuxer.audioTrackInfos().map(\.name), ["Audio Description"])
            XCTAssertEqual(demuxer.subtitleTrackInfos().map(\.name), ["Signs & Songs"])
            let tracks = PlozzigenVideoEngine.selectableAudioTracks(from: demuxer.audioTrackInfos(), route: .loopback)
            XCTAssertEqual(tracks.first?.sourceTitle, "Audio Description")
            XCTAssertFalse(try XCTUnwrap(tracks.first).isVisualImpaired, "A title must not invent a disposition.")
        }
    }

    func testMP4MuxerDefaultsStayGeneratedAndMatroskaRetainsAuthoredNamesAndFlags() throws {
        let demuxer = Demuxer()
        defer { demuxer.close() }
        try demuxer.open(url: XCTUnwrap(Bundle.module.url(
            forResource: "track-defaults", withExtension: "mp4", subdirectory: "Fixtures"
        )))
        XCTAssertEqual(demuxer.audioTrackInfos().map(\.name), ["ENG (aac)"])
        XCTAssertEqual(demuxer.subtitleTrackInfos().map(\.name), ["ENG (mov_text)"])
        let matroska = Demuxer()
        defer { matroska.close() }
        try matroska.open(url: XCTUnwrap(Bundle.module.url(
            forResource: "track-names", withExtension: "mkv", subdirectory: "Fixtures"
        )))
        let audio = try XCTUnwrap(PlozzigenVideoEngine.selectableAudioTracks(
            from: matroska.audioTrackInfos(), route: .loopback
        ).first)
        let subtitle = try XCTUnwrap(PlozzigenVideoEngine.selectableSubtitleTracks(
            from: matroska.subtitleTrackInfos(), route: .loopback
        ).first)
        XCTAssertEqual(audio.sourceTitle, "Narration [Fixture]")
        XCTAssertTrue(audio.isVisualImpaired)
        XCTAssertFalse(audio.isCommentary)
        XCTAssertEqual(subtitle.sourceTitle, "Signs & Songs [Fixture]")
        XCTAssertTrue(subtitle.isForced)
        XCTAssertTrue(subtitle.isHearingImpaired)
    }

    func testEngineTrackTitleMetadataPrecedence() {
        XCTAssertEqual(Demuxer.resolvedTrackTitle(title: "Full", name: "Signs", handlerName: "Other"), "Full")
        XCTAssertEqual(Demuxer.resolvedTrackTitle(title: " \n", name: "Signs & Songs", handlerName: "Other"), "Signs & Songs")
        XCTAssertEqual(Demuxer.resolvedTrackTitle(title: "SoundHandler", name: nil, handlerName: nil), "SoundHandler")
        for value in [nil, "", " \n", "SoundHandler", "SubtitleHandler", "VideoHandler",
                      "TextHandler", "Core Media Audio", "GPAC ISO Subtitle Handler"] {
            XCTAssertNil(Demuxer.resolvedTrackTitle(title: nil, name: nil, handlerName: value))
        }
    }

    func testContainerTrackNamesReachLabelsWithoutProviderMetadata() throws {
        let subtitleName = "Signs & Songs [MangaUK (Lyrics by Kiyoshi)]"
        let subtitle = try XCTUnwrap(PlozzigenVideoEngine.selectableSubtitleTracks(from: [
            TrackInfo(id: 3, name: subtitleName, codec: "ass", language: "en", isDefault: true)
        ], route: .loopback).first)
        XCTAssertEqual(
            TrackLabeling.subtitleLabel(
                displayTitle: subtitle.displayTitle, sourceTitle: subtitle.sourceTitle,
                language: subtitle.language, codec: subtitle.codec,
                isForced: subtitle.isForced, isImageBased: subtitle.isImageBasedSubtitle,
                trackID: subtitle.id, locale: Locale(identifier: "en")
            ),
            TrackLabel(base: .content("English"), qualifiers: [.title(subtitleName)])
        )
        let audioName = "Commentary by Director Ridley Scott"
        let audio = try XCTUnwrap(PlozzigenVideoEngine.selectableAudioTracks(from: [
            TrackInfo(id: 2, name: audioName, codec: "ac3", language: "en", channels: 2, isDefault: false)
        ], route: .loopback).first)
        XCTAssertEqual(
            TrackLabeling.audioLabel(
                displayTitle: audio.displayTitle, sourceTitle: audio.sourceTitle, language: audio.language,
                codec: audio.codec, channels: audio.channels, trackID: audio.id, locale: Locale(identifier: "en")
            ),
            TrackLabel(base: .content("English"), qualifiers: [.title(audioName), .format("Dolby Digital Stereo")])
        )
        let provider = MediaTrack(id: 3, kind: .subtitle, displayTitle: "English", sourceTitle: "Full subs", language: "en")
        XCTAssertEqual(subtitle.enriched(withProvider: provider).sourceTitle, subtitleName)
        let native = try XCTUnwrap(PlozzigenVideoEngine.selectableSubtitleTracks(from: [
            TrackInfo(id: 3, name: "English", codec: "ass", language: "en", isDefault: true)
        ], route: .remoteBypass).first)
        XCTAssertNil(native.sourceTitle, "AVFoundation display names are not original container names.")
        XCTAssertEqual(native.enriched(withProvider: provider).sourceTitle, "Full subs")
    }

    func testGeneratedEngineNamesDoNotBecomeContainerTitlesOrChangeBitmapRouting() throws {
        for name in ["ENG (aac)", "Track 3 (aac)"] {
            let track = try XCTUnwrap(PlozzigenVideoEngine.selectableAudioTracks(from: [
                TrackInfo(id: 3, name: name, codec: "aac", language: "eng", channels: 2, isDefault: false)
            ], route: .loopback).first)
            XCTAssertNil(track.sourceTitle)
            XCTAssertEqual(track.id, 3)
            XCTAssertEqual(
                TrackLabeling.audioLabel(
                    displayTitle: track.displayTitle, sourceTitle: track.sourceTitle, language: track.language,
                    codec: track.codec, channels: track.channels, trackID: track.id, locale: Locale(identifier: "en")
                ),
                TrackLabel(base: .content("English"), qualifiers: [.format("AAC Stereo")])
            )
        }
        let track = try XCTUnwrap(PlozzigenVideoEngine.selectableSubtitleTracks(from: [
            TrackInfo(id: 5, name: "ENG (pgssub)", codec: "pgssub", language: "eng",
                      isDefault: true, isForced: true, isHearingImpaired: true)
        ], route: .loopback).first)
        XCTAssertNil(track.sourceTitle)
        XCTAssertTrue(track.isDefault)
        XCTAssertTrue(track.isForced)
        XCTAssertTrue(track.isHearingImpaired)
        XCTAssertFalse(track.isImageBasedSubtitle)
        XCTAssertTrue(track.isBitmapSubtitle)
    }

    func testAudioSyncOnlyAdvertisesRoutesThatCanApplyTheOffset() {
        for route in [VideoRoute.software, .loopback, .remoteBypass, .audio, .none] {
            XCTAssertEqual(
                PlozzigenVideoEngine.supportsAudioDelay(route: route, hasAudio: true, canReanchor: true, canReload: true),
                route == .software || route == .loopback
            )
            XCTAssertFalse(PlozzigenVideoEngine.supportsAudioDelay(
                route: route, hasAudio: false, canReanchor: true, canReload: true
            ))
            XCTAssertFalse(PlozzigenVideoEngine.supportsAudioDelay(
                route: route, hasAudio: true, canReanchor: false, canReload: true
            ))
        }
        XCTAssertFalse(PlozzigenVideoEngine.supportsAudioDelay(
            route: .loopback, hasAudio: true, canReanchor: true, canReload: false
        ))
        XCTAssertTrue(PlozzigenVideoEngine.supportsAudioDelay(
            route: .software, hasAudio: true, canReanchor: true, canReload: false
        ))
    }

    func testInPlayerUpscalingExcludesPreviewDiscMenusAndSeparateAudio() {
        var request = PlaybackRequest(
            item: MediaItem(id: "fixture", title: "Fixture", kind: .movie),
            streamURL: URL(string: "https://fixture.invalid/movie.mkv")!
        )
        XCTAssertTrue(PlozzigenVideoEngine.supportsVideoUpscalingChanges(for: request))
        request.suppressOrdinaryWatchReporting = true
        XCTAssertFalse(PlozzigenVideoEngine.supportsVideoUpscalingChanges(for: request))
        request.suppressOrdinaryWatchReporting = false
        request.discPlayback = .openMenu
        XCTAssertFalse(PlozzigenVideoEngine.supportsVideoUpscalingChanges(for: request))
        request.discPlayback = .playVideo
        request.externalAudioURL = URL(string: "https://fixture.invalid/audio.m4a")!
        XCTAssertFalse(PlozzigenVideoEngine.supportsVideoUpscalingChanges(for: request))
    }

    func testUpscalingSelectionReachesOnDemandAndLiveOptionsWithoutChangingOtherPolicies() {
        for mode in VideoUpscaling.allCases {
            let options = [
                PlozzigenVideoEngine.onDemandLoadOptions(videoUpscaling: PlaybackVideoUpscaling(mode)),
                PlozzigenVideoEngine.liveLoadOptions(
                    httpHeaders: [:], url: URL(string: "https://media.example/live.ts")!,
                    videoUpscaling: mode
                ),
                PlozzigenVideoEngine.liveLoadOptions(
                    httpHeaders: [:], url: URL(string: "https://media.example/live.m3u8")!,
                    videoUpscaling: mode
                )
            ]
            for value in options {
                XCTAssertEqual(value.upscalesLowResolutionVideo, mode != .off)
                XCTAssertEqual(value.upscalesFullHDVideo, mode == .standard || mode == .animation)
                XCTAssertEqual(value.limitsUpscalingTo720p, mode == .automatic)
                XCTAssertEqual(value.upscaleScaler, mode == .animation ? .lineArt : .automatic)
                XCTAssertEqual(value.objectAudioRendering, .off)
                XCTAssertEqual(value.dolbyVisionHandling, .profile7MELOnly)
            }
        }
    }

    @MainActor
    func testRequestChoiceOverridesLiveContextAndStandalonePreviewsRemainOff() throws {
        var liveChoice = VideoUpscaling.automatic
        let liveEngine = try PlozzigenVideoEngine(videoUpscalingPreference: { liveChoice })
        let previewEngine = try PlozzigenVideoEngine()
        defer {
            liveEngine.stop()
            previewEngine.stop()
        }
        for provider in [ProviderKind.jellyfin, .plex, .emby, .mediaShare, .silo] {
            for url in [
                URL(string: "https://media.example/movie.mkv")!,
                URL(fileURLWithPath: "/fixture/movie.mkv")
            ] {
                var request = PlaybackRequest(
                    item: MediaItem(
                        id: "upscale", title: "Upscaling fixture", kind: .movie, genres: ["Animation"]
                    ), streamURL: url
                )
                request.sourceProvider = provider
                request.suppressOrdinaryWatchReporting = true
                XCTAssertFalse(previewEngine.onDemandLoadOptions(for: request).upscalesLowResolutionVideo)
                for mode in VideoUpscaling.allCases {
                    liveChoice = mode
                    let options = liveEngine.onDemandLoadOptions(for: request)
                    XCTAssertEqual(options.upscalesLowResolutionVideo, mode != .off)
                    XCTAssertEqual(options.limitsUpscalingTo720p, mode == .automatic)
                    XCTAssertEqual(
                        options.upscaleScaler,
                        mode == .animation || mode == .automatic ? .lineArt : .automatic
                    )
                }
                request.videoUpscaling = .off
                XCTAssertFalse(liveEngine.onDemandLoadOptions(for: request).upscalesLowResolutionVideo)
                request.videoUpscaling = .automatic(isAnimation: true)
                XCTAssertTrue(previewEngine.onDemandLoadOptions(for: request).upscalesLowResolutionVideo)
                request.videoUpscaling = .animation
                XCTAssertEqual(previewEngine.onDemandLoadOptions(for: request).upscaleScaler, .lineArt)
                request.discPlayback = .openMenu
                XCTAssertFalse(liveEngine.onDemandLoadOptions(for: request).upscalesLowResolutionVideo)
                request.discPlayback = .playVideo
                request.externalAudioURL = URL(string: "https://media.example/audio.m4a")!
                XCTAssertFalse(liveEngine.onDemandLoadOptions(for: request).upscalesLowResolutionVideo)
            }
        }
    }

    func testUpscalingModesRetainDecodedResolutionAndHDRLimits() {
        let cases: [(PlaybackVideoUpscaling, Int, Int, Bool, Bool, UpscaleScaler?)] = [
            (.off, 1280, 720, true, false, nil),
            (.off, 1920, 1080, true, false, nil),
            (.standard, 1280, 720, true, false, .lanczos),
            (.standard, 1920, 800, true, false, .lanczos),
            (.standard, 1920, 1080, true, false, .lanczos),
            (.automatic(isAnimation: false), 720, 480, true, false, .automatic),
            (.automatic(isAnimation: false), 1280, 720, true, false, .lanczos),
            (.automatic(isAnimation: true), 1280, 720, true, true, .lineArt),
            (.automatic(isAnimation: false), 1282, 720, true, false, nil),
            (.automatic(isAnimation: true), 1280, 722, true, false, nil),
            (.automatic(isAnimation: false), 1916, 800, true, false, nil),
            (.automatic(isAnimation: true), 1920, 800, true, false, nil),
            (.automatic(isAnimation: false), 1920, 1080, true, true, nil),
            (.automatic(isAnimation: true), 1920, 1080, true, true, nil),
            (.animation, 1920, 1080, true, false, .lineArt),
            (.animation, 1920, 1080, true, true, .lineArt),
            (.standard, 1280, 720, true, true, .lanczos),
            (.animation, 3840, 2160, true, false, nil),
            (.standard, 3840, 2160, true, false, nil),
            (.animation, 1280, 720, false, true, nil),
            (.standard, 1280, 720, false, false, nil),
            (.automatic(isAnimation: true), 1280, 720, false, true, nil)
        ]
        for (mode, width, height, sdr, tenBit, expected) in cases {
            let options = PlozzigenVideoEngine.onDemandLoadOptions(videoUpscaling: mode)
            let decision = UpscaleRouteDecision.decide(
                preference: options.upscalesLowResolutionVideo,
                osSupportsStage: true, buildsAutomaticStage: true,
                source: SourceGeometry(width: width, height: height, sarNum: 1, sarDen: 1),
                isSDR: sdr, isDolbyVision: false, isEightBit420: !tenBit,
                display: CGSize(width: 3840, height: 2160),
                wirelessAirPlayRoute: false, demuxedAudioLive: false,
                mlScaleFactors: { _, _ in [2] },
                scaler: options.upscaleScaler, isTenBit420: tenBit, fullHD: options.upscalesFullHDVideo,
                limitsTo720p: options.limitsUpscalingTo720p
            )
            XCTAssertEqual(decision.plan?.scaler, expected, "\(mode) \(width)x\(height), SDR: \(sdr), 10-bit: \(tenBit)")
        }
        for mode in [PlaybackVideoUpscaling.standard, .animation] {
            let options = PlozzigenVideoEngine.onDemandLoadOptions(videoUpscaling: mode)
            XCTAssertEqual(
                UpscaleRouteDecision.decide(
                    preference: options.upscalesLowResolutionVideo,
                    osSupportsStage: true, buildsAutomaticStage: true,
                    source: SourceGeometry(width: 1280, height: 720, sarNum: 1, sarDen: 1),
                    isSDR: true, isDolbyVision: false, isEightBit420: true,
                    display: CGSize(width: 1280, height: 720),
                    wirelessAirPlayRoute: false, demuxedAudioLive: false,
                    mlScaleFactors: { _, _ in [2] }, scaler: options.upscaleScaler, fullHD: options.upscalesFullHDVideo
                ),
                .notTaken(.displayNotLarger)
            )
        }
    }

    func testProfile7ModesAreIndependentOfHDR10PlusConversion() {
        XCTAssertTrue(AetherEngine.OptionalComponent.dolbyVisionFelCurves.isBuiltIn)
        XCTAssertFalse(AetherEngine.OptionalComponent.dualLayerDolbyVision.isBuiltIn)
        var options = PlozzigenVideoEngine.onDemandLoadOptions()
        for convert in [true, false] {
            for mode in DolbyVisionProfile7Mode.allCases {
                options.applyDolbyVision(mode, convertHDR10Plus: convert)
                XCTAssertEqual(options.convertsHDR10PlusToDolbyVision, convert)
                XCTAssertEqual(options.foldsDolbyVisionFEL, mode == .felCurves)
                XCTAssertFalse(options.preferDualLayerDolbyVision)
                switch mode {
                case .felCurves: XCTAssertEqual(options.dolbyVisionHandling, .profile7KnownLayers)
                case .standard: XCTAssertEqual(options.dolbyVisionHandling, .automatic)
                case .hdr10: XCTAssertEqual(options.dolbyVisionHandling, .baseLayerOnlyForProfile7)
                }
            }
        }
        options.audioBitstreamPassthroughCodecs = [.ac3]
        options.applyDolbyVision(.standard, convertHDR10Plus: true)
        XCTAssertFalse(options.convertsHDR10PlusToDolbyVision)
    }

    @MainActor
    func testFELConversionExcludesPreviewSeparateAudioAndDiscMenus() throws {
        let engine = try PlozzigenVideoEngine()
        defer { engine.stop() }
        var request = PlaybackRequest(
            item: MediaItem(id: "fel", title: "FEL fixture", kind: .movie),
            streamURL: URL(string: "https://media.example/movie.mkv")!
        )
        request.dolbyVisionProfile7 = .felCurves
        XCTAssertTrue(engine.onDemandLoadOptions(for: request).foldsDolbyVisionFEL)
        request.externalAudioURL = URL(string: "https://media.example/audio.m4a")!
        XCTAssertFalse(request.supportsDolbyVisionConversion)
        XCTAssertFalse(engine.onDemandLoadOptions(for: request).foldsDolbyVisionFEL)
        request.externalAudioURL = nil
        request.suppressOrdinaryWatchReporting = true
        XCTAssertFalse(engine.onDemandLoadOptions(for: request).foldsDolbyVisionFEL)
        request.suppressOrdinaryWatchReporting = false
        request.discPlayback = .openMenu
        XCTAssertFalse(engine.onDemandLoadOptions(for: request).foldsDolbyVisionFEL)
    }

    @MainActor
    func testLinkedEngineSelectivePolicyRejectsUnknownAndHonorsFoldSwitch() throws {
        let engine = try AetherEngine()
        defer { engine.stop() }
        for type in ["MEL", "FEL", "unknown"] {
            engine.sourceDolbyVisionEnhancementLayerType = type
            XCTAssertEqual(engine.resolvedDolbyVisionHandling(.profile7KnownLayers, foldsFEL: true),
                           type == "unknown" ? .profile7BaseLayer : .automatic)
            XCTAssertEqual(engine.resolvedDolbyVisionHandling(.profile7KnownLayers, foldsFEL: false),
                           type == "MEL" ? .automatic : .profile7BaseLayer)
        }
        engine.sourceDolbyVisionEnhancementLayerType = nil
        XCTAssertEqual(engine.resolvedDolbyVisionHandling(.profile7KnownLayers), .profile7BaseLayer)
    }
    func testNativeAudioMenuTrackKeepsObservedCodecChannelsAndSelectionIdentity() {
        let id = PlozzigenVideoEngine.bypassAudioIDBase + 2
        let track = PlozzigenVideoEngine.bypassAudioTrack(
            id: id, title: "English", language: "en", isDefault: true, codec: "opus", channels: 6
        )
        XCTAssertEqual(track.id, id)
        XCTAssertEqual(track.codec, "opus")
        XCTAssertEqual(track.channels, 6)
        XCTAssertTrue(track.isDefault)
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: track.displayTitle, language: track.language, codec: track.codec,
                                    channels: track.channels, trackID: track.id, locale: Locale(identifier: "en")),
            TrackLabel(base: .content("English"), qualifiers: [.format("Opus 5.1")])
        )
    }

    func testResolvedEngineAndSourceCreditIdentifyPinnedReleaseIntegration() throws {
        XCTAssertEqual(AetherEngine.version, "8.0.0")
        XCTAssertTrue(PlozzigenVideoEngine.onDemandLoadOptions().readsContainerAttachmentsAtOpen)
        XCTAssertTrue(PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:]).readsContainerAttachmentsAtOpen)
        let credit = try XCTUnwrap(PlozzAttributions.entries.first { $0.title == "AetherEngine" })
        XCTAssertNotNil(credit.detail.range(
            of: #"https://github\.com/brandomoore/AetherEngine/tree/[0-9a-f]{40}"#,
            options: .regularExpression
        ))
    }

    @MainActor
    func testPlaybackLabelUsesTheLinkedEngineVersion() throws {
        let engine = try PlozzigenVideoEngine()
        defer { engine.stop() }
        XCTAssertEqual(engine.displayName, "AetherEngine v\(AetherEngine.version)")
    }

    func testEngineLivesInItsOwnDynamicFramework() {
        let engineBundle = Bundle(for: AetherEngine.self)
        XCTAssertEqual(engineBundle.bundleURL.lastPathComponent, "AetherEngine.framework")
        XCTAssertNotEqual(engineBundle.bundleURL, Bundle.main.bundleURL)
    }

    func testPlozzKeepsProgressiveDeliveryRouteSpecificDespiteUpstreamDefault() {
        let options = LoadOptions()
        XCTAssertEqual(options.stereoPresentation, .automatic)
        XCTAssertEqual(options.objectAudioRendering, .off)
        XCTAssertTrue(options.progressiveSegmentDelivery)
        XCTAssertFalse(PlozzigenVideoEngine.onDemandLoadOptions().progressiveSegmentDelivery)
        XCTAssertFalse(PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:]).progressiveSegmentDelivery)
        XCTAssertFalse(options.preferDualLayerDolbyVision)
        XCTAssertFalse(options.upscalesLowResolutionVideo)
        XCTAssertFalse(options.audioShaping.isActive)
        XCTAssertFalse(PlozzigenVideoEngine.onDemandLoadOptions().preferDualLayerDolbyVision)
    }

    @MainActor
    func testReleasedHostControlsPreserveExistingDefaults() throws {
        let engine = try AetherEngine()
        defer { engine.stop() }
        XCTAssertTrue(engine.rendererAudioSessionActivationEnabled)
        XCTAssertFalse(engine.retainsVideoPipelineWhenBackgrounded)
        XCTAssertFalse(engine.ownsSoftwareNowPlaying)
        XCTAssertFalse(engine.ownsVideoNowPlayingSession)
        XCTAssertFalse(engine.ownsVideoNowPlayingCommands)
        XCTAssertFalse(engine.ownsAudioNowPlaying)
    }

    func testRetainedSubtitleCorrectionDoesNotInventAnASSCueDuration() {
        XCTAssertNil(SubtitleCueEndOffset.resolve(
            decodedMilliseconds: 0, packetDuration: nil, timeBaseSeconds: 0.001,
            isASS: true, fallback: 5
        ))
        XCTAssertEqual(SubtitleCueEndOffset.resolve(
            decodedMilliseconds: 0, packetDuration: nil, timeBaseSeconds: 0.001,
            isASS: false, fallback: 5
        ), 5)
    }

    func testSoftwareSpatialStreamCopyUsesTheReleasedEncodingLabel() {
        let track = TrackInfo(
            id: 0, name: "English", codec: "eac3", language: "en",
            channels: 6, isDefault: true
        )
        let pipeline = AetherEngine.softwareAudioDecoderLabel(
            audioTracks: [track], activeIndex: 0, route: .compressedEAC3JOC
        )
        let diagnostics = PlaybackDiagnostics(audioPipelineDescription: pipeline, mode: .plozzigen)
        XCTAssertEqual(diagnostics.audioEncodingDescription, "No re-encoding")
    }

    func testOnDemandOptionsConvertOnlyProfile7MELWithoutChangingAudio() {
        let options = PlozzigenVideoEngine.onDemandLoadOptions()
        XCTAssertFalse(options.preferDualLayerDolbyVision)
        XCTAssertFalse(options.foldsDolbyVisionFEL)
        XCTAssertEqual(options.dolbyVisionHandling, .profile7MELOnly)
        XCTAssertFalse(options.isLive)
        XCTAssertTrue(options.matchContentEnabled)
        XCTAssertEqual(options.audioBridgeMode, .lossless)
        XCTAssertEqual(options.objectAudioRendering, .off)
    }

    @MainActor
    func testResolvedRequestsNeverEnableFELOrHeightConversionAcrossProviders() throws {
        let engine = try PlozzigenVideoEngine()
        defer { engine.stop() }
        for provider in [ProviderKind.plex, .jellyfin, .emby, .mediaShare, .silo] {
            for url in [
                URL(string: "https://media.example/movie.mkv")!,
                URL(fileURLWithPath: "/fixture/download.mkv")
            ] {
                var request = PlaybackRequest(
                    item: MediaItem(id: "fel", title: "FEL fixture", kind: .movie), streamURL: url
                )
                request.sourceProvider = provider
                let options = engine.onDemandLoadOptions(for: request)
                XCTAssertFalse(options.preferDualLayerDolbyVision)
                XCTAssertFalse(options.foldsDolbyVisionFEL)
                XCTAssertEqual(options.dolbyVisionHandling, .profile7MELOnly)
                XCTAssertEqual(options.objectAudioRendering, .off)
            }
        }
    }

    func testLivePlaybackNeverRequestsFEL() {
        for suffix in ["ts", "m3u8", ""] {
            let options = PlozzigenVideoEngine.liveLoadOptions(
                httpHeaders: [:], url: URL(string: "https://media.example/live.\(suffix)")!
            )
            XCTAssertTrue(options.isLive)
            XCTAssertFalse(options.preferDualLayerDolbyVision)
            XCTAssertFalse(options.foldsDolbyVisionFEL)
            XCTAssertEqual(options.dolbyVisionHandling, .profile7MELOnly)
            XCTAssertEqual(options.objectAudioRendering, .off)
        }
    }

    func testOnDemandPlaybackPreservesChannelBridgeAndBufferingWithoutHeightConversion() {
        for lossless in [false, true] {
            for buffer in PlaybackReadAhead.allCases {
                let options = PlozzigenVideoEngine.onDemandLoadOptions(
                    losslessAudioEnabled: lossless, readAhead: buffer
                )
                XCTAssertEqual(options.objectAudioRendering, .off)
                XCTAssertEqual(options.audioBridgeMode, lossless ? .lossless : .surroundCompat)
                XCTAssertEqual(options.sessionCacheByteBudget, buffer == .automatic ? nil : Int.max)
                XCTAssertTrue(options.matchContentEnabled)
                XCTAssertFalse(options.isLive)
                XCTAssertFalse(options.progressiveSegmentDelivery)
            }
        }
    }

    func testSharedLivePlayersAndMutedPreviewsKeepTheOrdinaryAudioBridge() {
        for policy in [
            LiveChannelOutputPolicy(isAudible: false),
            .init(isAudible: true, sharesAudioSession: true),
            .init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true)
        ] {
            let options = PlozzigenVideoEngine.onDemandLoadOptions(
                outputPolicy: policy
            )
            XCTAssertEqual(options.objectAudioRendering, .off)
            XCTAssertFalse(options.preferDualLayerDolbyVision)
            XCTAssertEqual(options.dolbyVisionHandling, .profile7MELOnly)
            XCTAssertEqual(options.audioBridgeMode, .lossless)
            XCTAssertEqual(options.suppressDisplayCriteria, policy.suppressesDisplayMatching)
            XCTAssertEqual(options.matchContentEnabled, !policy.suppressesDisplayMatching)
        }
    }

    func testDisplaySuppressedPreviewDoesNotRequestFEL() {
        let options = PlozzigenVideoEngine.onDemandLoadOptions(
            outputPolicy: .init(isAudible: true, suppressesDisplayMatching: true)
        )
        XCTAssertFalse(options.preferDualLayerDolbyVision)
        XCTAssertEqual(options.dolbyVisionHandling, .profile7MELOnly)
    }

    @MainActor
    func testProfile7PolicyDoesNotTrustMissingOrMislabeledProviderMetadata() throws {
        let engine = try PlozzigenVideoEngine()
        defer { engine.stop() }
        for profile in [nil, 5, 7, 8] as [Int?] {
            var request = PlaybackRequest(
                item: MediaItem(id: "profile", title: "Profile fixture", kind: .movie),
                streamURL: URL(string: "https://media.example/movie.mkv")!
            )
            if let profile {
                request.sourceMetadata = .init(
                    video: .init(codec: "hevc", dolbyVisionProfile: profile))
            }
            XCTAssertEqual(engine.onDemandLoadOptions(for: request).dolbyVisionHandling, .profile7MELOnly)
        }
    }

    func testTrueHDLegalCreditIncludesSourceAndBothLicenses() throws {
        let credit = try XCTUnwrap(PlozzAttributions.entries.first { $0.title == "LibTrueHD" })
        XCTAssertTrue(credit.detail.contains("not linked in this build"))
        XCTAssertTrue(credit.detail.contains(
            "https://github.com/superuser404notfound/LibTrueHD/tree/3.1.0"
        ))
        XCTAssertTrue(credit.detail.contains("Quick104"))
        XCTAssertTrue(credit.detail.contains("Rainbaby"))
        XCTAssertTrue(credit.detail.contains("LibTrueHDNotices.txt"))
        XCTAssertEqual(Set(credit.licenses.map(\.label)), ["MIT", "Apache-2.0"])
    }

    func testFFmpegCreditRemainsWithoutTheRetiredLibDTSXCredit() {
        XCTAssertFalse(PlozzAttributions.entries.contains { $0.title == "LibDTSX" })
        XCTAssertTrue(PlozzAttributions.entries.contains { $0.title == "FFmpeg" })
    }

    func testReleasedProbeCancellationAPIIsAvailable() {
        let cancellation = ProbeCancellation()
        XCTAssertFalse(cancellation.isCancelled)
        cancellation.cancel()
        XCTAssertTrue(cancellation.isCancelled)
    }

    func testInformationalRemoteHLSTracksDoNotBecomeNonworkingMenuActions() {
        let tracks = [
            TrackInfo(id: 400_000, name: "English", codec: "aac", language: "en", channels: 2, isDefault: true),
            TrackInfo(id: 400_001, name: "French", codec: "aac", language: "fr", channels: 2, isDefault: false)
        ]
        XCTAssertTrue(PlozzigenVideoEngine.selectableAudioTracks(from: tracks, route: .remoteBypass).isEmpty)
    }

    func testSelectableRoutesKeepAudioTrackIdentityAndFlags() {
        let tracks = [
            TrackInfo(
                id: 3, name: "English", codec: "eac3", language: "en",
                channels: 6, isDefault: true, isCommentary: true, isAtmos: true
            )
        ]
        for route in [VideoRoute.loopback, .software, .audio] {
            let mapped = PlozzigenVideoEngine.selectableAudioTracks(from: tracks, route: route)
            XCTAssertEqual(mapped.map(\.id), [3])
            XCTAssertEqual(mapped.first?.language, "en")
            XCTAssertEqual(mapped.first?.channels, 6)
            XCTAssertEqual(mapped.first?.isAtmos, true)
            XCTAssertEqual(mapped.first?.isCommentary, true)
            XCTAssertEqual(mapped.first?.isDefault, true)
        }
    }

    func testSourceAudioUsesConfirmedTrackAndCarriesAllAvailableFacts() throws {
        let tracks = [
            TrackInfo(id: 3, name: "English", codec: "truehd", language: "en", channels: 8,
                      bitrate: 4_000_000, isDefault: true, sampleRate: 48_000,
                      channelLayout: "7.1", profile: "Dolby TrueHD + Dolby Atmos"),
            TrackInfo(id: 9, name: "French", codec: "ac3", language: "fr", channels: 2, isDefault: false),
            TrackInfo(id: 12, name: "Japanese", codec: "dca", language: "ja", channels: 8,
                      isDefault: false, profile: "MA + DTS:X IMAX"),
            TrackInfo(id: 15, name: "English", codec: "dca", language: "en", channels: 8,
                      isDefault: false, profile: "DTS-HD MA", isDTSX: true)
        ]
        XCTAssertNil(PlozzigenVideoEngine.activeSourceAudio(from: tracks, selectedID: nil))
        XCTAssertNil(PlozzigenVideoEngine.activeSourceAudio(from: tracks, selectedID: 1))
        let first = try XCTUnwrap(PlozzigenVideoEngine.activeSourceAudio(from: tracks, selectedID: 3))
        XCTAssertEqual(first.profile, "Dolby TrueHD + Dolby Atmos")
        XCTAssertEqual(first.channels, 8)
        XCTAssertEqual(first.channelLayout, "7.1")
        XCTAssertEqual(first.sampleRate, 48_000)
        XCTAssertEqual(first.bitrate, 4_000_000)
        let switched = try XCTUnwrap(PlozzigenVideoEngine.activeSourceAudio(from: tracks, selectedID: 9))
        XCTAssertEqual(switched.codec, "ac3")
        XCTAssertEqual(switched.channels, 2)
        XCTAssertNil(switched.profile)
        XCTAssertNil(switched.channelLayout)
        XCTAssertNil(switched.sampleRate)
        XCTAssertNil(switched.bitrate)
        XCTAssertEqual(PlozzigenVideoEngine.activeSourceAudio(from: tracks, selectedID: 15)?.profile,
                       "DTS-HD MA DTS:X")
        let menu = PlozzigenVideoEngine.selectableAudioTracks(from: tracks, route: .loopback)
        XCTAssertEqual(menu[0].profile, first.profile)
        XCTAssertEqual(menu[2].profile, "MA + DTS:X IMAX")
        XCTAssertTrue(menu[2].isDTSX)
        XCTAssertTrue(menu[3].isDTSX)
    }
}

@MainActor
private final class GainOutputStub: NativePlaybackGainOutput {
    let trackID: Int
    let requiresSpatialChoice = false
    let refused = false
    private(set) var appliedAmplitude: Float?
    private(set) var stopped = false
    var onChange: (@MainActor () -> Void)?

    init(trackID: Int) { self.trackID = trackID }
    func set(_ level: Float, replacingSpatialAudio: Bool) -> Bool { appliedAmplitude = level; return true }
    func suspendForSelection() -> Bool { true }
    func adoptSelection(from next: any NativePlaybackGainOutput) -> Bool { !stopped }
    func stop() { stopped = true; appliedAmplitude = nil }
}

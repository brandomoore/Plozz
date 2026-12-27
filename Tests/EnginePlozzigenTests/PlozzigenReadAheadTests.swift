import CoreModels
import EngineTransport
import XCTest
@testable import EnginePlozzigen

@MainActor
final class PlozzigenReadAheadTests: XCTestCase {
    func testPresetsRequestTheExistingEngineWindowsWithoutChangingOtherOptions() {
        let expected: [Int?] = [nil, 15, 75, 150, 2_700]
        for (choice, segments) in zip(PlaybackReadAhead.allCases, expected) {
            let options = PlozzigenVideoEngine.onDemandLoadOptions(readAhead: choice)
            XCTAssertEqual(options.forwardBufferSegments, segments)
            XCTAssertEqual(options.sessionCacheByteBudget, choice == .automatic ? nil : Int.max)
            XCTAssertFalse(options.generatesBackgroundScrubPreviews)
            XCTAssertEqual(options.softwarePacketCacheStorage, .automatic)
            XCTAssertNil(options.liveEdgeCushionSeconds)
            XCTAssertFalse(options.isLive)
            XCTAssertNil(options.dvrWindowSeconds)
            XCTAssertFalse(options.progressiveSegmentDelivery)
            XCTAssertTrue(options.matchContentEnabled)
            XCTAssertEqual(options.audioBridgeMode, .lossless)
        }
        XCTAssertNil(PlozzigenVideoEngine.onDemandLoadOptions().forwardBufferSegments)
    }

    func testEachNewLoadReadsCurrentDevicePreferenceAndKeepsPriorOptionsUnchanged() throws {
        let suite = "PlozzigenReadAheadTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PlaybackReadAheadStore(defaults: defaults)
        let engine = try PlozzigenVideoEngine(readAheadPreference: { store.load() })
        let request = PlaybackRequest(item: item, streamURL: remoteURL)
        XCTAssertNil(engine.onDemandLoadOptions(for: request).forwardBufferSegments)
        store.save(.fiveMinutes)
        let loaded = engine.onDemandLoadOptions(for: request)
        XCTAssertEqual(loaded.forwardBufferSegments, 75)
        store.save(.maximumAvailable)
        XCTAssertEqual(loaded.forwardBufferSegments, 75)
        XCTAssertEqual(engine.onDemandLoadOptions(for: request).forwardBufferSegments, 2_700)
        store.save(.automatic)
        XCTAssertNil(engine.onDemandLoadOptions(for: request).forwardBufferSegments)
    }

    func testRemoteSourcesUseTheSamePreferenceRegardlessOfProviderOrTransport() throws {
        let engine = try PlozzigenVideoEngine(readAheadPreference: { .tenMinutes })
        for provider: ProviderKind in [.jellyfin, .emby, .plex, .silo] {
            let locator = try AuthenticatedHTTPPlaybackLocator(
                provider: provider, accountID: "account", credentialRevision: .init(),
                itemID: item.id, deliveryMode: .directFile,
                resource: AuthenticatedHTTPResource(pathBase: .serverRoot, path: "/movie.mkv")
            )
            let request = PlaybackRequest(item: item, playbackSource: .authenticatedHTTP(locator))
            XCTAssertEqual(engine.onDemandLoadOptions(for: request).forwardBufferSegments, 150)
            XCTAssertEqual(engine.onDemandLoadOptions(for: request).sessionCacheByteBudget, Int.max)
        }
        let locator = try NetworkFileLocator(
            accountID: "account", sourceID: "share", credentialRevision: .init(),
            relativePath: "movie.mkv",
            representation: RemoteFileRepresentation(
                size: 100,
                identity: RemoteFileIdentity(kind: .strongETag, value: "\"fixture\""),
                consistency: .stronglyBound
            ),
            formatHint: MediaFormatHint(container: "mkv")
        )
        let network = PlaybackRequest(item: item, playbackSource: .networkFile(locator))
        XCTAssertEqual(engine.onDemandLoadOptions(for: network).forwardBufferSegments, 150)
        XCTAssertEqual(engine.onDemandLoadOptions(for: network).sessionCacheByteBudget, Int.max)
        XCTAssertEqual(engine.onDemandLoadOptions(
            for: PlaybackRequest(item: item, streamURL: remoteURL)
        ).forwardBufferSegments, 150)
    }

    func testLocalDownloadsScheduledChannelsAndDirectPreviewConstructorsKeepDefaults() throws {
        let engine = try PlozzigenVideoEngine(readAheadPreference: { .maximumAvailable })
        let localURL = URL(fileURLWithPath: "/fixture/movie.mkv")
        let local = PlaybackRequest(item: item, streamURL: localURL)
        XCTAssertNil(engine.onDemandLoadOptions(for: local).forwardBufferSegments)
        XCTAssertNil(engine.onDemandLoadOptions(for: local).sessionCacheByteBudget)
        var scheduled = PlaybackRequest(item: item, streamURL: remoteURL)
        scheduled.suppressOrdinaryWatchReporting = true
        XCTAssertNil(engine.onDemandLoadOptions(for: scheduled).forwardBufferSegments)
        XCTAssertNil(engine.onDemandLoadOptions(for: scheduled).sessionCacheByteBudget)
        let preview = try PlozzigenVideoEngine()
        XCTAssertNil(preview.onDemandLoadOptions(
            for: PlaybackRequest(item: item, streamURL: remoteURL)
        ).forwardBufferSegments)
        for path in ["live.ts", "live.m3u8"] {
            let options = PlozzigenVideoEngine.liveLoadOptions(
                httpHeaders: [:], url: remoteURL.deletingLastPathComponent().appendingPathComponent(path)
            )
            XCTAssertTrue(options.isLive)
            XCTAssertNil(options.forwardBufferSegments)
            XCTAssertNil(options.sessionCacheByteBudget)
            XCTAssertNil(options.dvrWindowSeconds)
        }
    }

    private var item: MediaItem { MediaItem(id: "movie", title: "Fixture", kind: .movie) }

    func testRemoteMatroskaKeepsProgressiveHEVCAndExplicitBufferDurations() {
        let resolved = URL(string: "https://example.invalid/videos/42/stream")!
        for (codec, progressive) in [("h264", false), ("avc1", false), ("HEVC", true), ("hvc1", true)] {
            let movie = PlaybackRequest(item: item, streamURL: resolved, sourceMetadata: .init(
                container: "Matroska", video: .init(codec: codec, bitrate: 18_000_000)
            ))
            for buffer in PlaybackReadAhead.allCases {
                var options = PlozzigenVideoEngine.onDemandLoadOptions(readAhead: buffer)
                let count = options.forwardBufferSegments
                options.applyRemoteMatroskaStartup(for: movie, url: resolved)
                XCTAssertEqual(options.progressiveSegmentDelivery, progressive)
                XCTAssertTrue(options.boundsResumedHeadFetch)
                XCTAssertEqual(options.forwardBufferSegments, count)
                XCTAssertEqual(options.vodSegmentDuration, buffer == .automatic ? 1 : nil)
            }
        }
    }

    func testRemoteMatroskaDoesNotTuneLocalOrServerRenditions() {
        var movie = PlaybackRequest(item: item, streamURL: remoteURL, sourceMetadata: .init(
            container: "mkv", video: .init(codec: "hevc", bitrate: 35_000_000)
        ))
        let resolved = URL(string: "https://example.invalid/videos/42/stream")!
        func checkUntuned(_ url: URL, line: UInt = #line) {
            var options = PlozzigenVideoEngine.onDemandLoadOptions()
            options.applyRemoteMatroskaStartup(for: movie, url: url)
            XCTAssertFalse(options.progressiveSegmentDelivery, line: line)
            XCTAssertFalse(options.boundsResumedHeadFetch, line: line)
            XCTAssertNil(options.vodSegmentDuration, line: line)
        }
        checkUntuned(URL(fileURLWithPath: "/movie.mkv"))
        movie.deliveryMode = .remux
        checkUntuned(resolved)
        movie.deliveryMode = .plozzigen
        movie.isManifestStream = true
        checkUntuned(resolved)
        movie.isManifestStream = false
        movie.isTranscoding = true
        checkUntuned(resolved)
        movie.isTranscoding = false
        movie.suppressOrdinaryWatchReporting = true
        checkUntuned(resolved)
        movie.suppressOrdinaryWatchReporting = false
        movie.externalAudioURL = remoteURL
        checkUntuned(resolved)
        movie.externalAudioURL = nil
        movie.sourceMetadata?.video?.codec = "av1"
        checkUntuned(resolved)
        movie.sourceMetadata = .init(container: "mp4", video: .init(codec: "hevc"))
        checkUntuned(resolved)
    }

    func testRemoteHEVCKeepsProgressiveDeliveryBelowTheShortCutThreshold() {
        for bitrate: Int? in [nil, 15_999_999, 16_000_000] {
            let request = PlaybackRequest(item: item, streamURL: remoteURL, deliveryMode: .plozzigen,
                sourceMetadata: .init(container: "mkv", video: .init(codec: "hevc", bitrate: bitrate)))
            var options = PlozzigenVideoEngine.onDemandLoadOptions()
            options.applyRemoteMatroskaStartup(for: request, url: remoteURL)
            XCTAssertTrue(options.progressiveSegmentDelivery)
            XCTAssertEqual(options.vodSegmentDuration, bitrate == 16_000_000 ? 1 : nil)
        }
    }

    func testFileAverageStandsInOnlyForAMissingVideoBitrate() {
        let gigabyte: Int64 = 1_000_000_000
        let cases: [(bitrate: Int?, bytes: Int64?, runtime: TimeInterval?, shortens: Bool)] = [
            (nil, 5 * gigabyte, 1_000, true),
            (nil, 5 * gigabyte - 1, 1_000, false),
            (15_999_999, 50 * gigabyte, 1_000, false),
            (nil, .max, 1, true),
            (nil, 50 * gigabyte, nil, false),
            (nil, 50 * gigabyte, 0, false),
            (nil, 50 * gigabyte, .nan, false),
            (nil, nil, 1_000, false),
        ]
        for (index, test) in cases.enumerated() {
            var movie = item
            movie.runtime = test.runtime
            let request = PlaybackRequest(item: movie, streamURL: remoteURL, sourceMetadata: .init(
                container: "mkv", fileSizeBytes: test.bytes, video: .init(codec: "hevc", bitrate: test.bitrate)
            ))
            var options = PlozzigenVideoEngine.onDemandLoadOptions()
            options.applyRemoteMatroskaStartup(for: request, url: remoteURL)
            XCTAssertEqual(options.vodSegmentDuration, test.shortens ? 1 : nil, "case \(index)")
        }
    }

    func testLiveSequentialAndPreviewLoadsKeepOrdinaryRangeAndSegmentSizes() {
        var movie = PlaybackRequest(item: item, streamURL: remoteURL, sourceMetadata: .init(
            container: "mkv", video: .init(codec: "h264", bitrate: 35_000_000)
        ))
        func checkUntuned(live: Bool = false, sequential: Bool = false, line: UInt = #line) {
            var options = PlozzigenVideoEngine.onDemandLoadOptions()
            options.isLive = live
            options.sequentialOrigin = sequential
            options.applyRemoteMatroskaStartup(for: movie, url: remoteURL)
            XCTAssertFalse(options.boundsResumedHeadFetch, line: line)
            XCTAssertNil(options.vodSegmentDuration, line: line)
        }
        checkUntuned(live: true)
        checkUntuned(sequential: true)
        movie.sourceProvider = .iptv
        checkUntuned()
        movie.sourceProvider = .plex
        movie.discPlaylistOverride = 1
        checkUntuned()
        movie.discPlaylistOverride = nil
        movie.item.isTrailer = true
        checkUntuned()
    }

    func testVODHLSLeavesCarriageClassificationToAether() throws {
        let engine = try PlozzigenVideoEngine()
        let request = PlaybackRequest(item: item, streamURL: URL(string: "https://example.test/master.m3u8")!)
        let options = engine.onDemandLoadOptions(for: request)
        XCTAssertFalse(options.nativeRemoteHLS, "An explicit bypass skips finite HEVC-in-TS classification.")
        XCTAssertFalse(options.isLive)
    }

    private var remoteURL: URL { URL(string: "https://example.invalid/movie.mkv")! }
}

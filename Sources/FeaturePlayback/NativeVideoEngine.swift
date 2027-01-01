#if canImport(AVFoundation)
import Foundation
import AVFoundation
import Observation
import CoreModels
import CoreNetworking
#if canImport(UIKit)
import UIKit
#endif
#if os(tvOS)
import AVKit
#endif

@MainActor
@Observable
public final class NativeVideoEngine: VideoEngine {
    // MARK: Observable state

    public private(set) var status: VideoEngineStatus = .idle
    public private(set) var isPaused: Bool = false

    public var preventsDisplaySleep: Bool {
        player?.timeControlStatus == .playing
    }

    public var hasPresentedVideoFrame: Bool {
        #if canImport(UIKit)
        status == .ready && videoOutputView?.playerLayer.isReadyForDisplay == true
        #else
        false
        #endif
    }

    public var currentTime: TimeInterval {
        guard let seconds = player?.currentTime().seconds, seconds.isFinite else { return 0 }
        return max(0, seconds)
    }

    public var duration: TimeInterval {
        guard let seconds = player?.currentItem?.duration.seconds, seconds.isFinite else { return 0 }
        return max(0, seconds)
    }

    public private(set) var furthestObservedPosition: TimeInterval = 0

    public var bufferedPosition: TimeInterval {
        guard let ranges = player?.currentItem?.loadedTimeRanges else { return 0 }
        var end: TimeInterval = 0
        for value in ranges {
            let range = value.timeRangeValue
            let rangeEnd = (range.start + range.duration).seconds
            if rangeEnd.isFinite { end = max(end, rangeEnd) }
        }
        return end
    }

    public var audioTracks: [MediaTrack] { audioSelection?.choices.map(\.track) ?? request?.audioTracks ?? [] }
    public private(set) var currentAudioTrackID: Int?
    public private(set) var probedSourceFacts: EngineProbedSourceFacts?
    public var subtitleTracks: [MediaTrack] { request?.subtitleTracks ?? [] }
    public private(set) var chapters: [MediaChapter] = []

    // MARK: Orchestration callbacks

    public var onProgress: (@MainActor () -> Void)?
    public var onFailure: (@MainActor (AppError) -> Void)?
    public var onEnded: (@MainActor () -> Void)?
    public var onTracksChanged: (@MainActor () -> Void)?
    public var onChaptersChanged: (@MainActor () -> Void)?
    public var onProbedSourceFactsChanged: (@MainActor (EngineProbedSourceFacts) -> Void)?
    public var onSubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    public var onSecondarySubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?

    // MARK: Configuration

    private var style: SubtitleStyle
    private let boostState: PlaybackVolumeBoost
    @ObservationIgnored private let gainReader: NativePlaybackGainReader?
    @ObservationIgnored private let makeGainHLSAsset: (@MainActor (NativeGainAssetSource) -> AVURLAsset?)?
    private let nativeGain = NativePlaybackGainSession()

    // MARK: Private playback state

    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var backgroundAudioEnabled = false
    @ObservationIgnored private var externalDisplayActive = false
    #if os(iOS)
    @ObservationIgnored private var pictureInPictureActive = false
    @ObservationIgnored private var wantsNativeSubtitles = false
    @ObservationIgnored public var onPresentationLayerChanged: (() -> Void)?
    #endif
    @ObservationIgnored private var request: PlaybackRequest?
    @ObservationIgnored private let authenticatedHTTPResolver:
        (any AuthenticatedHTTPResourceResolving)?
    @ObservationIgnored private let streamingPlaylistClient: (any HTTPClient)?
    @ObservationIgnored private let startsMuted: Bool
    @ObservationIgnored private let usesSystemVideoPresentation: Bool
    @ObservationIgnored private var timeObserver: (owner: AVPlayer, token: Any)?
    /// A newer load or stop invalidates suspended work before it can publish or start a stale
    /// player.
    @ObservationIgnored private var loadGeneration: UInt = 0
    @ObservationIgnored private let reportInterval: TimeInterval = 10
    @ObservationIgnored private var lastReportedSecond: Int = -1
    @ObservationIgnored private var fallbackMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var lifecycleDiagnostics: NativePlaybackLifecycleDiagnostics?
    @ObservationIgnored private var startupResume: NativeStartupResume?
    @ObservationIgnored private var missingVideoProbeTask: Task<Void, Never>?
    @ObservationIgnored private var missingVideoProbe: (item: AVPlayerItem, output: AVPlayerItemVideoOutput)?
    @ObservationIgnored private var formatInspectTask: Task<Void, Never>?
    @ObservationIgnored private var chapterMetadataTask: Task<Void, Never>?
    private var convertedVideoFormat: NativePlaybackFailure.VideoFormat?
    @ObservationIgnored private let activePictureAnalyzer: (any NativeVideoActivePictureAnalyzing)?
    @ObservationIgnored private var activePictureGeneration: UInt64 = 0
    @ObservationIgnored private var activePictureSeeks = 0
    /// AVAssetResourceLoader retains its delegate weakly.
    @ObservationIgnored private var subtitleLoader: SubtitleInjectingResourceLoader?
    @ObservationIgnored private var streamingInitializationLoader: StreamingInitializationLoader?
    @ObservationIgnored private var nativeSubtitleOutput: NativeSubtitleCueOutput?
    /// Resolve the selection group off the startup path and cancel on teardown so a late choice
    /// cannot affect a replacement item.
    @ObservationIgnored private(set) var defaultSubtitleSelectionTask: Task<Void, Never>?
    /// Preserve a legible selection across rebuilds only if the track survives. Off and
    /// sidecars use nil.
    @ObservationIgnored private var requestedLegibleTrack: MediaTrack?
    @ObservationIgnored private var audioDiscoveryTask: Task<Void, Never>?
    private enum AudioIntent { case preferred, manual(MediaTrack?) }
    @ObservationIgnored private var audioIntent: AudioIntent = .preferred
    @ObservationIgnored private var audibleGroup: AVMediaSelectionGroup?
    private var audioSelection: NativeAudioSelection?
    @ObservationIgnored private var audioConfirmationTask: Task<Void, Never>?
    @ObservationIgnored private var audioSelectionObserver: NSObjectProtocol?
    #if !os(macOS)
    @ObservationIgnored private var routeChangeObserver: NSObjectProtocol?
    @ObservationIgnored private var endOfPlaybackObserver: NSObjectProtocol?
    #endif
    #if canImport(UIKit)
    /// Rebind the same layer across player replacements so fallback does not rebuild the
    /// SwiftUI surface.
    @ObservationIgnored private var videoOutputView: PlayerLayerView?
    #endif
    #if os(tvOS)
    @ObservationIgnored private let displayCriteria = NativeDisplayCriteriaController()
    #endif

    public init(
        style: SubtitleStyle = .default,
        authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)? = nil,
        streamingPlaylistClient: (any HTTPClient)? = nil,
        startsMuted: Bool = false,
        usesSystemVideoPresentation: Bool = false,
        activePictureAnalyzer: (any NativeVideoActivePictureAnalyzing)? = nil,
        playbackPreferences: PlaybackPreferencesStore? = nil,
        gainReader: NativePlaybackGainReader? = nil,
        makeGainHLSAsset: (@MainActor (NativeGainAssetSource) -> AVURLAsset?)? = nil
    ) {
        self.style = style
        self.authenticatedHTTPResolver = authenticatedHTTPResolver
        self.streamingPlaylistClient = streamingPlaylistClient
        self.startsMuted = startsMuted
        self.usesSystemVideoPresentation = usesSystemVideoPresentation
        self.activePictureAnalyzer = activePictureAnalyzer
        self.boostState = PlaybackVolumeBoost(preferences: playbackPreferences)
        self.gainReader = gainReader
        self.makeGainHLSAsset = makeGainHLSAsset
        PlaybackInstrumentation.increment(.nativeEngine)
    }

    deinit {
        PlaybackInstrumentation.decrement(.nativeEngine)
    }

    public let displayName = "AVPlayer"

    /// For AVFoundation diagnostics only. Playback callers use VideoEngine.
    public var underlyingPlayer: AVPlayer? { player }
    public var nowPlayingPlayer: AVPlayer? { player }
    public var needsBackgroundReload: Bool { false }

    public func setBackgroundAudioEnabled(_ enabled: Bool) {
        #if os(iOS)
        backgroundAudioEnabled = enabled
        updateBackgroundPlaybackPolicy()
        #endif
    }

    public var decodedVideoHeight: Int? {
        guard let size = player?.currentItem?.presentationSize,
              size.width.isFinite, size.height.isFinite, size.height > 0 else { return nil }
        return PlaybackDiagnostics.effectiveResolutionLines(
            width: size.width > 0 ? Int(size.width.rounded()) : nil,
            height: Int(size.height.rounded())
        )
    }

    public var videoAspectRatio: Double? {
        if let size = player?.currentItem?.presentationSize,
           size.width > 0,
           size.height > 0 {
            return Double(abs(size.width / size.height))
        }
        guard let video = request?.sourceMetadata?.video,
              let width = video.width,
              let height = video.height,
              width > 0,
              height > 0 else {
            return nil
        }
        return Double(width) / Double(height)
    }

    // MARK: - Lifecycle

    public func load(request: PlaybackRequest, startPosition: TimeInterval) async {
        guard !Task.isCancelled else { return }
        activePictureSourceID = UUID()
        loadGeneration &+= 1
        let generation = loadGeneration
        defer {
            if generation == loadGeneration, Task.isCancelled {
                stop()
            }
        }
        #if os(iOS)
        defer {
            if generation == loadGeneration, player == nil {
                videoOutputView?.player = nil
                onPresentationLayerChanged?()
            }
        }
        #endif
        status = .loading
        loadFailure = nil
        // Replacing a player during fallback does not end the viewing session.
        teardownPlayer()
        #if os(tvOS)
        displayCriteria.invalidatePendingLoad()
        #endif

        self.request = request
        do {
            try await configureAudioSession()
        } catch {
            guard generation == loadGeneration, !Task.isCancelled else { return }
            loadFailure = NativePlaybackFailure.audioSessionFailure(error)
            HandoffDiagnostics.emit("native AUDIO_SESSION_FAILED code=\(loadFailure?.diagnosticCode ?? "unreported")")
            status = .failed(.invalidResponse)
            onFailure?(.invalidResponse)
            return
        }
        guard generation == loadGeneration, !Task.isCancelled else { return }
        #if !os(macOS)
        observeAudioRouteChanges(AVAudioSession.sharedInstance())
        #endif
        let streamURL: URL?
        if case .some(.authenticatedHTTP(let locator)) = request.playbackSource {
            do {
                streamURL = try await authenticatedHTTPResolver?.resolve(locator)
            } catch {
                guard generation == loadGeneration, !Task.isCancelled else { return }
                let appError = (error as? AppError) ?? .unknown("")
                status = .failed(appError)
                onFailure?(appError)
                return
            }
        } else {
            streamURL = request.streamURL ?? request.playbackSource?.publicURL
        }
        guard generation == loadGeneration, !Task.isCancelled else { return }
        guard var streamURL else {
            let error = AppError.unknown("Native playback requires a URL source")
            status = .failed(error)
            onFailure?(error)
            return
        }

        if request.streamingOptions != nil, request.isTranscoding, request.isManifestStream {
            do {
                let mediaURL = try await StreamingMediaPlaylist.resolve(streamURL, using: streamingPlaylistClient)
                guard generation == loadGeneration, !Task.isCancelled else { return }
                if let mediaURL {
                    streamURL = mediaURL
                    HandoffDiagnostics.emit("native STREAM_PLAYLIST single-rendition-media=true")
                } else {
                    HandoffDiagnostics.emit("native STREAM_PLAYLIST original-manifest=true")
                }
            } catch {
                guard generation == loadGeneration, !Task.isCancelled else { return }
                // Inspection is optional. Let AVPlayer report any failure of the
                // original manifest.
                PlozzLog.playback.error("Could not inspect the converted HLS playlist; retaining the original manifest.")
            }
            guard generation == loadGeneration, !Task.isCancelled else { return }
        }

        var initializationRepair: StreamingInitializationRepair?
        if request.streamingOptions != nil, request.isTranscoding, request.isManifestStream,
           request.negotiatedStreamingVideoCodec == .hevc, request.externalAudioURL == nil {
            do {
                initializationRepair = try await StreamingInitializationRepair.prepare(
                    mediaURL: streamURL, using: streamingPlaylistClient
                )
            } catch {
                guard generation == loadGeneration, !Task.isCancelled else { return }
                PlozzLog.playback.error("Could not inspect the HEVC initialization; retaining the provider stream.")
            }
            guard generation == loadGeneration, !Task.isCancelled else { return }
        }

        let injectableSubtitles = await resolveInjectableSubtitles(for: request)
        guard generation == loadGeneration, !Task.isCancelled else { return }
        let asset: AVURLAsset
        var item: AVPlayerItem
        if let initializationRepair {
            let loader = StreamingInitializationLoader(repair: initializationRepair)
            streamingInitializationLoader = loader
            let repaired = loader.makeAsset()
            asset = makeGainHLSAsset?(.repairedPlaylist(repaired, origin: streamURL,
                playlist: initializationRepair.playlist, initializationURL: initializationRepair.initializationURL,
                initialization: initializationRepair.initialization)) ?? repaired
            item = AVPlayerItem(asset: asset)
            HandoffDiagnostics.emit("native ASSET route=provider-initialization-repair empty-sdtp-removed=true")
        } else if let audioURL = request.externalAudioURL {
            PlaybackTrace.note("trailer mux: extAudio present video=\(Self.itagOf(streamURL)) audio=\(Self.itagOf(audioURL))")
            // Adaptive trailers can supply separate picture and sound URLs. A failed
            // composition leaves the normal playback fallback available.
            let muxItem = await makeTrailerMuxItem(videoURL: streamURL, audioURL: audioURL)
            guard generation == loadGeneration, !Task.isCancelled else { return }
            if let muxItem {
                item = muxItem
                asset = AVURLAsset(url: streamURL)
                HandoffDiagnostics.emit("native ASSET route=trailer-composition")
            } else {
                asset = makeAsset(for: request, streamURL: streamURL, injectableSubtitles: injectableSubtitles)
                item = AVPlayerItem(asset: asset)
            }
        } else {
            PlaybackTrace.note("trailer/native load: no extAudio (progressive) url=\(Self.itagOf(streamURL))")
            asset = makeAsset(
                for: request,
                streamURL: streamURL,
                injectableSubtitles: injectableSubtitles
            )
            item = AVPlayerItem(asset: asset)
        }
        item.textStyleRules = style.textStyleRules() ?? []
        configureDynamicRange(for: request, item: item)

        let player = AVPlayer(playerItem: item)
        player.isMuted = startsMuted
        player.appliesMediaSelectionCriteriaAutomatically = false
        player.allowsExternalPlayback = true
        self.player = player
        if let gainReader {
            let hls = !(item.asset is AVComposition)
                && (subtitleLoader != nil || request.isManifestStream || EngineSelection.isDownloadedHLSPackage(streamURL))
            nativeGain.bind(player: player, item: item, isHLS: hls, reader: gainReader) { [weak self] in self?.refreshBoost() }
        }
        #if os(iOS)
        updateBackgroundPlaybackPolicy()
        #endif
        nativeSubtitleOutput = NativeSubtitleCueOutput(player: player, item: item, style: style) { [weak self, weak player] cues in
            guard let self, let player, self.loadGeneration == generation, self.player === player else { return }
            self.onSubtitleCues?(cues)
        }
        if HandoffDiagnostics.isEnabled {
            lifecycleDiagnostics = NativePlaybackLifecycleDiagnostics(player: player, request: request)
        }
        #if canImport(UIKit)
        videoOutputView?.player = player
        #endif
        #if os(iOS)
        nativeSubtitleOutput?.setSystemPresentation(wantsNativeSubtitles)
        onPresentationLayerChanged?()
        #endif
        guard generation == loadGeneration, !Task.isCancelled else { return }

        let inspectsConvertedFormat = request.isTranscoding && request.streamingOptions != nil
        if inspectsConvertedFormat { inspectVideoFormat(asset: asset, item: item, request: request) }
        furthestObservedPosition = max(furthestObservedPosition, startPosition)
        if startPosition > 1 {
            let result = await resumePlayback(
                player: player, item: item, to: startPosition, generation: generation
            )
            guard generation == loadGeneration, !Task.isCancelled else { return }
            switch result {
            case .ready: break
            case .cancelled:
                status = .failed(.cancelled)
                return
            case .failed:
                PlozzLog.playback.error("Native startup seek did not reach the requested position.")
                let error = currentPlayerError()
                status = .failed(error)
                onFailure?(error)
                return
            }
            guard generation == loadGeneration, !Task.isCancelled else {
                player.pause()
                return
            }
        }
        guard generation == loadGeneration, !Task.isCancelled else { return }
        if item.status == .failed {
            let error = currentPlayerError()
            status = .failed(error)
            onFailure?(error)
            return
        }

        monitorForTranscodeFallback(item: item)

        // System presentation can render on HomeView without making decoded pixels
        // available on the phone.
        if !usesSystemVideoPresentation { monitorForMissingVideo(item: item, request: request) }

        observeEndOfPlayback(item: item)

        if !inspectsConvertedFormat && !usesSystemVideoPresentation {
            inspectVideoFormat(asset: asset, item: item, request: request)
        }

        installTimeObserver(on: player)
        status = .ready
        isPaused = false
        startPlayback(player)
        if MediaChapter.normalized(request.chapters, duration: request.item.runtime).isEmpty {
            loadChapters(asset: item.asset, item: item, generation: generation)
        }

        // The model owns selection. Native output supplies cues without drawing them.
        if let requested = requestedLegibleTrack,
           !request.subtitleTracks.contains(where: { $0.id == requested.id }) {
            requestedLegibleTrack = nil
        }
        applyLegibleSelection(for: item)

        if !request.isTranscoding || !request.preferredAudioLanguages.isEmpty {
            discoverAudioSelection(item: item, request: request)
        }
    }

    private func loadChapters(asset: AVAsset, item: AVPlayerItem, generation: UInt) {
        chapterMetadataTask = Task { @MainActor [weak self] in
            do {
                var groups = try await asset.loadChapterMetadataGroups(
                    bestMatchingPreferredLanguages: Locale.preferredLanguages
                )
                if groups.isEmpty, let locale = try await asset.load(.availableChapterLocales).first {
                    groups = try await asset.loadChapterMetadataGroups(
                        withTitleLocale: locale, containingItemsWithCommonKeys: []
                    )
                }
                var chapters: [MediaChapter] = []
                for group in groups {
                    try Task.checkCancellation()
                    let titleItem = group.items.first { $0.commonKey == .commonKeyTitle }
                    var title: String? // l10n:content - embedded chapter title from the playing asset
                    do {
                        title = try await titleItem?.load(.stringValue)
                    } catch {
                        guard !Task.isCancelled else { return }
                        PlozzLog.playback.error("Could not read an embedded chapter title.")
                    }
                    chapters.append(MediaChapter(start: group.timeRange.start.seconds, title: title))
                }
                guard let self, !Task.isCancelled,
                      self.loadGeneration == generation,
                      self.player?.currentItem === item else { return }
                self.chapters = MediaChapter.normalized(chapters, duration: self.duration)
                self.onChaptersChanged?()
            } catch {
                guard let self, !Task.isCancelled,
                      self.loadGeneration == generation,
                      self.player?.currentItem === item else { return }
                PlozzLog.playback.error("Could not read embedded chapters from the playing asset.")
            }
        }
    }

    // MARK: - Dynamic range / Dolby Vision display switch

    /// Keep per-frame HDR metadata enabled even when provider classification is missing or
    /// wrong. AVFoundation uses only stream metadata.
    private func configureDynamicRange(for request: PlaybackRequest, item: AVPlayerItem) {
        item.appliesPerFrameHDRDisplayMetadata = true
        #if os(tvOS)
        displayCriteria.configure(
            asset: item.asset,
            fallback: nativeBootstrapDisplayCriteria(metadata: request.sourceMetadata))
        #endif
    }

    #if os(tvOS)
    /// Only the attached surface identifies the display. A detached engine must not clear
    /// another engine's request.
    private func applyDisplayCriteria() {
        let window = videoOutputView?.window
        displayCriteria.attach(to: window.flatMap { Self.windowHasDisplayManager($0) ? $0 : nil })
    }

    private func clearDisplayCriteria() {
        displayCriteria.stop()
    }

    /// AVKit supplies this UIWindow selector via a category. Calling it without that category
    /// would crash.
    private static func windowHasDisplayManager(_ window: UIWindow) -> Bool {
        window.responds(to: Selector(("avDisplayManager")))
    }
    #endif

    // MARK: - Asset construction

    /// tvOS renders sidecars in the overlay. Preserve provider HLS and local assets; the
    /// injection wrapper cannot serve file segments.
    private func makeAsset(
        for request: PlaybackRequest,
        streamURL: URL,
        injectableSubtitles: [InjectableSubtitle]
    ) -> AVURLAsset {
        subtitleLoader = nil
        guard !request.isManifestStream else {
            HandoffDiagnostics.emit("native ASSET route=provider-manifest")
            return makeGainHLSAsset?(.playlist(streamURL)) ?? AVURLAsset(url: streamURL)
        }
        guard !streamURL.isFileURL,
              !injectableSubtitles.isEmpty,
              let duration = request.item.runtime,
              duration > 0 else {
            HandoffDiagnostics.emit("native ASSET route=original-url")
            return AVURLAsset(url: streamURL)
        }
        let composer = SubtitleHLSComposer(
            videoURL: streamURL,
            durationSeconds: duration,
            subtitles: injectableSubtitles
        )
        let loader = SubtitleInjectingResourceLoader(composer: composer)
        subtitleLoader = loader
        HandoffDiagnostics.emit("native ASSET route=subtitle-wrapper")
        let asset = loader.makeAsset()
        return makeGainHLSAsset?(.subtitleWrapper(asset, progressive: streamURL)) ?? asset
    }

    /// AVPlayer reads adaptive fragmented MP4 as separate assets, but can stall on a single HLS
    /// segment without an initialization map. Compose the tracks instead.
    private func makeTrailerMuxItem(videoURL: URL, audioURL: URL) async -> AVPlayerItem? {
        subtitleLoader = nil

        let start = Date()
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)
        do {
            async let videoTracksLoad = videoAsset.loadTracks(withMediaType: .video)
            async let audioTracksLoad = audioAsset.loadTracks(withMediaType: .audio)
            let (videoTracks, audioTracks) = try await (videoTracksLoad, audioTracksLoad)

            guard let videoTrack = videoTracks.first else {
                PlaybackTrace.note("trailer mux: no video track after \(Self.ms(since: start))ms")
                return nil
            }

            let vTrackRange = try await videoTrack.load(.timeRange)
            let aTrackRange = try await audioTracks.first?.load(.timeRange)

            let trueDuration = Self.googleVideoDurationSeconds(videoURL)
            let cap: CMTime = trueDuration.map { CMTime(seconds: $0, preferredTimescale: 600) }
                ?? .positiveInfinity
            let videoSpan = CMTimeMinimum(vTrackRange.duration, cap)
            PlaybackTrace.note("trailer mux durations: vTrack=\(String(format: "%.1f", vTrackRange.duration.seconds)) aTrack=\(String(format: "%.1f", (aTrackRange?.duration.seconds ?? -1))) urlDur=\(trueDuration.map { String(format: "%.1f", $0) } ?? "?") -> span=\(String(format: "%.1f", videoSpan.seconds))")

            let composition = AVMutableComposition()
            let compVideo = composition.addMutableTrack(
                withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid
            )
            try compVideo?.insertTimeRange(
                CMTimeRange(start: .zero, duration: videoSpan),
                of: videoTrack,
                at: .zero
            )

            if let audioTrack = audioTracks.first, let aTrackRange {
                let compAudio = composition.addMutableTrack(
                    withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid
                )
                // A slightly longer audio track must not extend playback past the
                // picture.
                let audioSpan = CMTimeMinimum(CMTimeMinimum(aTrackRange.duration, cap), videoSpan)
                try compAudio?.insertTimeRange(
                    CMTimeRange(start: .zero, duration: audioSpan),
                    of: audioTrack,
                    at: .zero
                )
            } else {
                PlaybackTrace.note("trailer mux: no audio track (silent) after \(Self.ms(since: start))ms")
            }

            PlaybackTrace.note("trailer mux: composed in \(Self.ms(since: start))ms dur=\(String(format: "%.1f", composition.duration.seconds))s")
            return AVPlayerItem(asset: composition)
        } catch {
            PlaybackTrace.note("trailer mux: compose FAILED after \(Self.ms(since: start))ms err=\(error)")
            PlozzLog.playback.debug("Trailer mux composition failed; falling back to plain asset")
            return nil
        }
    }

    private static func ms(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start) * 1000)
    }

    private static func itagOf(_ url: URL) -> String {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "itag" })?.value ?? "?"
    }

    /// The googlevideo dur parameter is in seconds. Use it to cap the composition because DASH
    /// movie headers can report twice the actual length.
    private static func googleVideoDurationSeconds(_ url: URL) -> Double? {
        guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "dur" })?.value,
              let seconds = Double(value), seconds > 0 else {
            return nil
        }
        return seconds
    }

    private func resolveInjectableSubtitles(
        for request: PlaybackRequest
    ) async -> [InjectableSubtitle] {
        #if os(tvOS)
        // The provider already supplies the menu. Load sidecars on selection without
        // repackaging the video.
        return []
        #else
        guard !request.isManifestStream else { return [] }
        var result: [InjectableSubtitle] = []
        for track in request.subtitleTracks where track.kind == .subtitle {
            guard let source = track.deliverySource else { continue }
            let url: URL?
            switch source {
            case .localFile(let localURL):
                url = localURL
            case .authenticatedHTTP(let locator):
                url = try? await authenticatedHTTPResolver?.resolve(locator)
            }
            guard let url else { continue }
            result.append(
                InjectableSubtitle(
                    index: track.id,
                    name: track.displayTitle,
                    languageTag: track.language,
                    isDefault: track.isDefault,
                    isForced: track.isForced,
                    sourceURL: url
                )
            )
        }
        return result
        #endif
    }

    public func play() {
        guard let player else { return }
        startPlayback(player)
        isPaused = false
    }

    private func startPlayback(_ player: AVPlayer) {
        if request?.isTranscoding == true, request?.isManifestStream == true {
            // A cold encoder may still be producing the next segment. Setting rate
            // normally lets AVPlayer buffer.
            player.rate = Float(currentPlaybackRate)
        } else {
            player.playImmediately(atRate: Float(currentPlaybackRate))
        }
    }

    public func pause() {
        guard let player else { return }
        player.pause()
        isPaused = true
    }

    // MARK: - Tunables

    public var capabilities: PlayerEngineCapabilities { nativeGain.route.capabilities.union([.playbackSpeed, .videoZoom]) }
    public var volumeBoost: PlayerVolumeBoost { boostState.applied }
    public var spatialBoostPrompt: SpatialBoostPrompt? { boostState.prompt }

    private func refreshBoost() {
        if boostState.refresh(route: nativeGain.route, apply: nativeGain.set, amplitude: { nativeGain.appliedAmplitude }) {
            onTracksChanged?()
        }
    }

    public func setVolumeBoost(_ boost: PlayerVolumeBoost, replacingSpatialAudio: Bool) {
        boostState.select(boost, replacingSpatial: replacingSpatialAudio, route: nativeGain.route, apply: nativeGain.set)
        refreshBoost()
    }

    public func resolveSpatialBoost(_ prompt: SpatialBoostPrompt, keepOn: Bool) {
        boostState.resolve(prompt, keepOn: keepOn, route: nativeGain.route)
        refreshBoost()
    }

    public var supportsActivePictureAnalysis: Bool { activePictureAnalyzer != nil }
    @ObservationIgnored public private(set) var activePictureSourceID: UUID? = UUID()

    public func sampleActivePicture() async -> VideoActivePictureState {
        guard let activePictureAnalyzer else { return .unsupported }
        #if os(iOS)
        guard !pictureInPictureActive else {
            stopActivePictureAnalysis()
            return .unavailable
        }
        #endif
        guard activePictureSeeks == 0, let player, hasPresentedVideoFrame else { return .unavailable }
        let generation = activePictureGeneration
        let result = await activePictureAnalyzer.sample(
            player: player, generation: generation,
            dynamicRange: streamingOutputDynamicRange ?? SourceDynamicRange.providerHint(from: request?.sourceMetadata)
        )
        guard generation == activePictureGeneration, self.player === player, !Task.isCancelled else {
            return .unavailable
        }
        return result
    }

    public func stopActivePictureAnalysis() {
        activePictureGeneration &+= 1
        activePictureAnalyzer?.stop()
    }

    /// Remember the requested speed across pauses and item changes that reset AVPlayer's rate.
    @ObservationIgnored private var currentPlaybackRate: Double = 1.0

    public func setPlaybackSpeed(_ rate: Double) {
        let clamped = max(0.25, min(4.0, rate))
        currentPlaybackRate = clamped
        // Writing a nonzero rate while paused would resume playback.
        if let player, !isPaused {
            player.rate = Float(clamped)
        }
    }

    public func stop() {
        activePictureSourceID = UUID()
        loadGeneration &+= 1
        fallbackMonitorTask?.cancel()
        fallbackMonitorTask = nil
        #if !os(macOS)
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
        routeChangeObserver = nil
        #endif
        teardownPlayer()
        #if os(tvOS)
        clearDisplayCriteria()
        #endif
        #if canImport(UIKit)
        videoOutputView?.player = nil
        videoOutputView = nil
        #endif
        #if os(iOS)
        pictureInPictureActive = false
        wantsNativeSubtitles = false
        onPresentationLayerChanged?()
        #endif
        status = .idle
    }

    // MARK: - Audio session

    private func configureAudioSession() async throws {
        #if !os(macOS)
        try await Task.detached { [usesSystemVideoPresentation] in
            let session = AVAudioSession.sharedInstance()
            #if os(iOS)
            if usesSystemVideoPresentation {
                try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
            } else {
                try session.setCategory(.playback, mode: .moviePlayback, options: [])
            }
            #elseif os(tvOS)
            try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormAudio, options: [])
            #else
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
            #endif
            try session.setSupportsMultichannelContent(true)
            try session.setActive(true)
        }.value
        try Task.checkCancellation()
        #endif
    }

    #if !os(macOS)
    /// Do not reactivate the session on route changes. On AirPlay 2 this can race tvOS
    /// renegotiation and silence playback.
    private func observeAudioRouteChanges(_ session: AVAudioSession) {
        guard routeChangeObserver == nil else { return }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self else { return }
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                    .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
                PlozzLog.playback.debug("Audio route changed (reason=\(reason.map { String($0.rawValue) } ?? "unknown"))")
                #if os(iOS)
                self.traceSystemVideoRoute()
                #endif
            }
        }
    }
    #endif

    #if os(iOS)
    private func traceSystemVideoRoute() {
        guard usesSystemVideoPresentation, let player else { return }
        let session = AVAudioSession.sharedInstance()
        let ports = session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
        HandoffDiagnostics.emit("native SYSTEM_VIDEO external=\(player.isExternalPlaybackActive) policy=\(session.routeSharingPolicy.rawValue) ports=\(ports)")
    }
    #endif

    // MARK: - Transcode fallback detection

    private func monitorForTranscodeFallback(item: AVPlayerItem) {
        fallbackMonitorTask?.cancel()
        let monitorStart = Date()
        fallbackMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                switch item.status {
                case .failed:
                    PlaybackTrace.note("native item FAILED after \(Self.ms(since: monitorStart))ms chain=\(NativePlaybackLifecycleDiagnostics.errorChain(item.error as NSError?))")
                    self.onFailure?(self.currentPlayerError())
                    return
                case .readyToPlay:
                    #if os(iOS)
                    self.traceSystemVideoRoute()
                    #endif
                    PlaybackTrace.note("native item readyToPlay in \(Self.ms(since: monitorStart))ms dur=\(String(format: "%.1f", item.duration.seconds))s")
                    return
                default:
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
            }
        }
    }

    public var streamingOutputDynamicRange: SourceDynamicRange? { convertedVideoFormat?.dynamicRange }
    public var streamingOutputVideoCodec: DirectPlayVideoCodec? { convertedVideoFormat?.videoCodec }
    public var diagnosticRoute: PlaybackFailureEvidence.Route? {
        guard let request else { return nil }
        return request.isManifestStream ? .nativeHLS : .nativeFile
    }

    @ObservationIgnored private var loadFailure: StreamingPlaybackFailure?
    public var streamingFailure: StreamingPlaybackFailure? {
        if let loadFailure { return loadFailure }
        guard let item = player?.currentItem else { return nil }
        let lastError = item.errorLog()?.events.last
        guard item.error != nil || lastError != nil else { return nil }
        let http = lastError.flatMap { (400...599).contains($0.errorStatusCode) ? $0.errorStatusCode : nil }
        let error = (item.error as NSError?) ?? lastError.map {
            NSError(domain: $0.errorDomain, code: $0.errorStatusCode)
        }
        let failure = NativePlaybackFailure.classify(
            error, httpStatus: http, convertedFormat: convertedVideoFormat,
            provider: request?.sourceProvider,
            convertingHDRSource: request?.isTranscoding == true && request?.streamingOptions != nil
                && SourceDynamicRange.providerHint(from: request?.sourceMetadata)?.isHDR == true
        )
        return failure
    }

    private func currentPlayerError() -> AppError {
        if let failure = streamingFailure {
            HandoffDiagnostics.emit(
                "native STREAM_FAILURE kind=\(failure.kind) code=\(failure.diagnosticCode ?? "unreported")"
                    + " chain=\(NativePlaybackLifecycleDiagnostics.errorChain(player?.currentItem?.error as NSError?))"
            )
        }
        if player?.currentItem?.error != nil {
            return .invalidResponse
        }
        return .unknown("")
    }

    /// Inspect actual track formats alongside startup. Managed conversions use this evidence
    /// for diagnostics; original-file codec fallback is SDR-only.
    private func inspectVideoFormat(asset: AVAsset, item: AVPlayerItem, request: PlaybackRequest) {
        formatInspectTask?.cancel()
        if request.isTranscoding, request.streamingOptions != nil {
            let generation = loadGeneration
            formatInspectTask = Task { [weak self] in
                do {
                    let format = try await NativePlaybackFailure.probeConvertedFormat(
                        read: {
                            let loadedTrack = item.tracks.compactMap(\.assetTrack).first { $0.mediaType == .video }
                            let track: AVAssetTrack?
                            if let loadedTrack { track = loadedTrack }
                            else { track = try await asset.loadTracks(withMediaType: .video).first }
                            guard let track, let description = try await track.load(.formatDescriptions).first else { return nil }
                            return NativePlaybackFailure.VideoFormat(description)
                        },
                        isCurrent: { [weak self] in
                            self?.loadGeneration == generation && item.status != .failed
                        },
                        isReady: { item.status == .readyToPlay }
                    )
                    guard let format else { return }
                    guard let self, !Task.isCancelled, generation == self.loadGeneration else { return }
                    self.convertedVideoFormat = format
                    HandoffDiagnostics.emit("native STREAM_FORMAT codec=\(format.codec) range=\(format.dynamicRange?.rawValue ?? "unknown")")
                    if format.isHDRH264 {
                        HandoffDiagnostics.emit("native STREAM_FORMAT hdr-h264=true")
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    PlozzLog.playback.debug("Converted stream format could not be inspected; retaining generic failure classification.")
                }
            }
            return
        }
        guard HDRDisplayMode(request.sourceMetadata) == .sdr else { return }
        let expectsVideo = request.sourceMetadata?.video != nil

        formatInspectTask = Task { [weak self] in
            if expectsVideo, let videoFourCC = await Self.firstCodecFourCC(of: asset, mediaType: .video) {
                guard let self, !Task.isCancelled else { return }
                PlozzLog.playback.info("Direct-play video codec FourCC: \(videoFourCC)")
                if Self.isAVPlayerHostileVideoFourCC(videoFourCC) {
                    PlozzLog.playback.info("Video FourCC \(videoFourCC) is not reliably rendered by AVPlayer; swapping to the on-device engine")
                    self.onFailure?(.invalidResponse)
                    return
                }
            }

            // Silent audio failures leave video intact, so the missing-frame probe
            // cannot detect them.
            if let audioFourCC = await Self.firstCodecFourCC(of: asset, mediaType: .audio) {
                guard let self, !Task.isCancelled else { return }
                PlozzLog.playback.info("Direct-play audio codec FourCC: \(audioFourCC)")
                if Self.isAVPlayerHostileAudioFourCC(audioFourCC) {
                    PlozzLog.playback.info("Audio FourCC \(audioFourCC) is not decodable by AVPlayer; swapping to the on-device engine")
                    self.onFailure?(.invalidResponse)
                }
            }
        }
    }

    private static func firstCodecFourCC(of asset: AVAsset, mediaType: AVMediaType) async -> String? {
        do {
            let tracks = try await asset.loadTracks(withMediaType: mediaType)
            guard let track = tracks.first else { return nil }
            let formats = try await track.load(.formatDescriptions)
            guard let format = formats.first else { return nil }
            return fourCCString(CMFormatDescriptionGetMediaSubType(format))
        } catch {
            return nil
        }
    }

    /// HEVC with in-band parameter sets (hev1) can play audio over black video on AVPlayer. Do
    /// not reject hvc1.
    private static func isAVPlayerHostileVideoFourCC(_ fourCC: String) -> Bool {
        fourCC.lowercased() == "hev1"
    }

    private static func isAVPlayerHostileAudioFourCC(_ fourCC: String) -> Bool {
        let lowered = fourCC.lowercased()
        return lowered == "opus" || lowered.contains("vorbis")
    }

    private static func fourCCString(_ code: FourCharCode) -> String {
        let bytes = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        let scalars = bytes.map { Character(UnicodeScalar($0)) }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }


    /// AVPlayer can advance audio without decoding video or reporting an error. Probe only
    /// expected SDR video to avoid disturbing HDR playback.
    private func monitorForMissingVideo(item: AVPlayerItem, request: PlaybackRequest) {
        removeMissingVideoProbe()
        guard request.sourceMetadata?.video != nil else { return }
        guard HDRDisplayMode(request.sourceMetadata) == .sdr else { return }

        let output = AVPlayerItemVideoOutput(outputSettings: nil)
        item.add(output)
        missingVideoProbe = (item, output)

        missingVideoProbeTask = Task { [weak self] in
            // Count seconds of playback advance, not startup, buffering, pauses or seek
            // jumps.
            let requiredAdvance: Double = 4
            var advanced: Double = 0
            var lastSeconds = Double.nan

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled, let self, let player = self.player,
                      player.currentItem === item else { return }

                if output.hasNewPixelBuffer(forItemTime: player.currentTime()) {
                    self.removeMissingVideoProbe()
                    return
                }

                guard player.timeControlStatus == .playing else { continue }
                let now = player.currentTime().seconds
                if now.isFinite, lastSeconds.isFinite, now > lastSeconds {
                    advanced += now - lastSeconds
                }
                if now.isFinite { lastSeconds = now }

                if advanced >= requiredAdvance {
                    self.removeMissingVideoProbe()
                    PlozzLog.playback.info("AVPlayer rendered no video after \(Int(requiredAdvance))s of audio; swapping to the on-device engine")
                    self.onFailure?(.invalidResponse)
                    return
                }
            }
        }
    }

    private func removeMissingVideoProbe() {
        missingVideoProbeTask?.cancel()
        missingVideoProbeTask = nil
        if let missingVideoProbe {
            missingVideoProbe.item.remove(missingVideoProbe.output)
        }
        missingVideoProbe = nil
    }

    /// Observe this item's natural end only. A stop or failure must not trigger automatic
    /// dismissal.
    private func observeEndOfPlayback(item: AVPlayerItem) {
        if let endOfPlaybackObserver {
            NotificationCenter.default.removeObserver(endOfPlaybackObserver)
        }
        endOfPlaybackObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                PlaybackTrace.note("didPlayToEnd fired curr=\(String(format: "%.1f", item.currentTime().seconds)) dur=\(String(format: "%.1f", item.duration.seconds))")
                self?.onEnded?()
            }
        }
    }

    private func teardownPlayer() {
        nativeGain.stop()
        boostState.reset()
        stopActivePictureAnalysis()
        activePictureSeeks = 0
        chapterMetadataTask?.cancel()
        chapterMetadataTask = nil
        chapters = []
        startupResume?.cancel()
        startupResume = nil
        lifecycleDiagnostics = nil
        fallbackMonitorTask?.cancel()
        fallbackMonitorTask = nil
        removeMissingVideoProbe()
        formatInspectTask?.cancel()
        formatInspectTask = nil
        convertedVideoFormat = nil
        defaultSubtitleSelectionTask?.cancel()
        defaultSubtitleSelectionTask = nil
        audioDiscoveryTask?.cancel()
        audioDiscoveryTask = nil
        audioConfirmationTask?.cancel()
        audioConfirmationTask = nil
        if let audioSelectionObserver { NotificationCenter.default.removeObserver(audioSelectionObserver) }
        audioSelectionObserver = nil
        audioIntent = .preferred
        audibleGroup = nil
        audioSelection = nil
        currentAudioTrackID = nil
        probedSourceFacts = nil
        subtitleLoader = nil
        streamingInitializationLoader = nil
        // On iOS 27, removing subtitle output before detaching the layer can leave the next
        // player black.
        #if canImport(UIKit)
        videoOutputView?.player = nil
        #endif
        nativeSubtitleOutput?.detach()
        nativeSubtitleOutput = nil
        if let endOfPlaybackObserver {
            NotificationCenter.default.removeObserver(endOfPlaybackObserver)
        }
        endOfPlaybackObserver = nil
        removeTimeObserver()
        player?.pause()
        player?.currentItem?.cancelPendingSeeks()
        player?.currentItem?.asset.cancelLoading()
        player?.replaceCurrentItem(with: nil)
        player = nil
        lastReportedSecond = -1
    }

    // MARK: - Seeking

    public func seek(to seconds: TimeInterval) async {
        await seek(to: seconds, kind: .exact)
    }

    public func seek(to seconds: TimeInterval, kind: VideoSeekKind) async {
        guard let player else { return }
        if let resume = startupResume, let item = player.currentItem,
           resume.replaceSeek(with: { [weak self] completion in
               guard let self else { completion(false); return }
               self.beginManagedSeek(player: player, item: item, to: seconds, kind: kind, completion: completion)
           }) {
            _ = await resume.waitForCompletion()
            return
        }
        await seek(player: player, to: seconds, kind: kind)
    }

    private func beginManagedSeek(
        player: AVPlayer, item: AVPlayerItem, to seconds: TimeInterval, kind: VideoSeekKind,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        stopActivePictureAnalysis()
        activePictureSeeks += 1
        let target = seekTarget(seconds, item: item)
        let time = CMTime(seconds: target, preferredTimescale: 600)
        let toleranceSeconds: TimeInterval = kind == .fast ? 5 : 1
        let tolerance = CMTime(seconds: toleranceSeconds, preferredTimescale: 600)
        let generation = loadGeneration
        HandoffDiagnostics.emit(
            "native RESUME_SEEK_BEGIN generation=\(loadGeneration) target=\(String(format: "%.2f", target)) status=\(item.status.rawValue)"
        )
        player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self, weak player] finished in
            Task { @MainActor in
                if let self, let player, self.loadGeneration == generation, self.player === player {
                    self.activePictureSeeks -= 1
                }
                let position = player?.currentTime().seconds ?? .nan
                let landed = NativeStartupResume.didLand(
                    finished: finished, position: position,
                    target: target, tolerance: toleranceSeconds
                )
                HandoffDiagnostics.emit(
                    "native RESUME_SEEK_END generation=\(generation) finished=\(finished)"
                        + " target=\(String(format: "%.2f", target)) position=\(String(format: "%.2f", position)) landed=\(landed)"
                )
                completion(landed)
            }
        }
    }

    private func resumePlayback(
        player: AVPlayer, item: AVPlayerItem, to seconds: TimeInterval, generation: UInt
    ) async -> NativeStartupResume.Result {
        let resume = NativeStartupResume(
            itemStatus: { item.status },
            isCurrent: { [weak self] in
                self?.loadGeneration == generation && self?.player === player && player.currentItem === item
            },
            beginSeek: { [weak self] completion in
                guard let self else { completion(false); return }
                self.beginManagedSeek(player: player, item: item, to: seconds, kind: .exact, completion: completion)
            },
            cancelSeek: { item.cancelPendingSeeks() }
        )
        startupResume = resume
        HandoffDiagnostics.emit("native RESUME_WAIT generation=\(generation) status=\(item.status.rawValue)")
        let result = await resume.run()
        if startupResume === resume { startupResume = nil }
        HandoffDiagnostics.emit("native RESUME_RESULT generation=\(generation) result=\(result)")
        return result
    }

    private func seek(player: AVPlayer, to seconds: TimeInterval) async {
        await seek(player: player, to: seconds, kind: .exact)
    }

    private func seek(player: AVPlayer, to seconds: TimeInterval, kind: VideoSeekKind) async {
        stopActivePictureAnalysis()
        activePictureSeeks += 1
        let generation = loadGeneration
        defer {
            if loadGeneration == generation, self.player === player { activePictureSeeks -= 1 }
        }
        let target = seekTarget(seconds, item: player.currentItem)
        let time = CMTime(seconds: target, preferredTimescale: 600)
        // Fast seeks may snap to a nearby keyframe. Even final seeks allow one second
        // because zero tolerance can stall transcoded HLS.
        let toleranceSeconds: Double = kind == .fast ? 5 : 1
        let tolerance = CMTime(seconds: toleranceSeconds, preferredTimescale: 600)
        if PlaybackTrace.enabled {
            let (lo, hi) = seekableBounds(item: player.currentItem)
            let clamped = abs(target - max(0, seconds)) > 0.5
            PlaybackTrace.note("NATIVE seek BEGIN req=\(String(format: "%.2f", seconds)) target=\(String(format: "%.2f", target))\(clamped ? " CLAMPED" : "") kind=\(kind) seekable=[\(String(format: "%.2f", lo)),\(String(format: "%.2f", hi))] status=\(player.currentItem?.status.rawValue ?? -9) tcs=\(player.timeControlStatus.rawValue)")
        }
        await player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance)
        PlaybackTrace.note("NATIVE seek END   target=\(String(format: "%.2f", target)) curr=\(String(format: "%.2f", player.currentTime().seconds)) tcs=\(player.timeControlStatus.rawValue)")
    }

    private func seekTarget(_ seconds: TimeInterval, item: AVPlayerItem?) -> TimeInterval {
        return clampToSeekableRange(seconds, item: item)
    }

    private func clampToSeekableRange(_ seconds: TimeInterval, item: AVPlayerItem?) -> TimeInterval {
        guard let ranges = item?.seekableTimeRanges, !ranges.isEmpty else { return max(0, seconds) }
        var lower = TimeInterval.greatestFiniteMagnitude
        var upper = 0.0
        for value in ranges {
            let range = value.timeRangeValue
            lower = min(lower, range.start.seconds)
            upper = max(upper, (range.start + range.duration).seconds)
        }
        guard upper > 0 else { return max(0, seconds) }
        return min(max(seconds, lower), upper)
    }

    /// Diagnostic envelope of all seekable ranges, not a guarantee that every point between
    /// them is seekable.
    private func seekableBounds(item: AVPlayerItem?) -> (Double, Double) {
        guard let ranges = item?.seekableTimeRanges, !ranges.isEmpty else { return (0, 0) }
        var lower = TimeInterval.greatestFiniteMagnitude
        var upper = 0.0
        for value in ranges {
            let range = value.timeRangeValue
            lower = min(lower, range.start.seconds)
            upper = max(upper, (range.start + range.duration).seconds)
        }
        return (lower == .greatestFiniteMagnitude ? 0 : lower, upper)
    }

    // MARK: - Progress cadence

    private func installTimeObserver(on player: AVPlayer) {
        removeTimeObserver()
        let interval = CMTime(seconds: 1, preferredTimescale: 1)
        let token = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            if time.seconds.isFinite { self.furthestObservedPosition = max(0, time.seconds) }
            let seconds = Int(time.seconds)
            guard seconds != self.lastReportedSecond, seconds % Int(self.reportInterval) == 0 else { return }
            self.lastReportedSecond = seconds
            self.onProgress?()
        }
        timeObserver = (owner: player, token: token)
    }

    private func removeTimeObserver() {
        guard let timeObserver else { return }
        self.timeObserver = nil
        timeObserver.owner.removeTimeObserver(timeObserver.token)
    }

    // MARK: - Subtitle / audio track selection

    private func applyLegibleSelection(for item: AVPlayerItem) {
        let track = requestedLegibleTrack
        defaultSubtitleSelectionTask?.cancel()
        defaultSubtitleSelectionTask = Task { @MainActor [weak self] in
            guard let self, let group = await self.legibleGroup(for: item.asset),
                  !Task.isCancelled, self.player?.currentItem === item else { return }
            let option: AVMediaSelectionOption?
            if let track { option = await Self.legibleOption(for: track, in: group) }
            else { option = nil }
            guard !Task.isCancelled, self.player?.currentItem === item else { return }
            guard let reading = await NativeMediaSelectionReader.shared.read(item: item, group: group),
                  !Task.isCancelled, self.player?.currentItem === item else { return }
            let current = reading.option
            if let option, self.nativeSubtitleOutput?.isSelecting(option) == true, current == option {
                return
            }
            if current?.mediaSubTypes.contains(NSNumber(value: kCMSubtitleFormatType_3GText)) == true {
                // tvOS 27's tx3g decoder can retain a removed output. Switch HLS
                // directly instead: passing through Off can lose paused cues.
                item.select(nil, in: group)
                await Task.yield()
                guard !Task.isCancelled, self.player?.currentItem === item else { return }
            }
            self.nativeSubtitleOutput?.select(enabled: option != nil, option: option)
            item.select(option, in: group)
            if track != nil, option == nil {
                PlozzLog.playback.error("The selected native subtitle track is unavailable in the current stream.")
            }
        }
    }

    /// Prefer rendition identity. Language fallback must normalize codes and preserve forced
    /// and SDH distinctions.
    private static func legibleOption(
        for track: MediaTrack, in group: AVMediaSelectionGroup
    ) async -> AVMediaSelectionOption? {
        // HLS displayName localizes LANGUAGE, not NAME. Read NAME to distinguish
        // same-language renditions.
        let nameIdentifier = AVMetadataIdentifier(rawValue: "m3u8/NAME")
        var namedOptions: [AVMediaSelectionOption] = []
        for option in group.options {
            for metadata in option.commonMetadata where metadata.identifier == nameIdentifier {
                do {
                    if try await metadata.load(.stringValue) == track.displayTitle {
                        namedOptions.append(option)
                        break
                    }
                } catch {
                    if Task.isCancelled { return nil }
                    PlozzLog.playback.debug("Native subtitle rendition name could not be read.")
                }
            }
        }
        if namedOptions.count == 1 { return namedOptions[0] }
        func sameKind(_ option: AVMediaSelectionOption) -> Bool {
            option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) == track.isForced
                && Self.isSDHOption(option) == track.isSDHSubtitle
        }
        if let named = namedOptions.first(where: sameKind) { return named }
        if let named = group.options.first(where: {
            $0.displayName == track.displayTitle && sameKind($0)
        }) {
            return named
        }
        if group.options.count == 1 { return group.options[0] }
        guard let language = track.language else { return nil }
        let candidates = AVMediaSelectionGroup.mediaSelectionOptions(
            from: group.options, filteredAndSortedAccordingToPreferredLanguages: [language]
        )
        return candidates.first(where: sameKind)
    }

    private static func isSDHOption(_ option: AVMediaSelectionOption) -> Bool {
        option.hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility)
            || option.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility)
            || TrackLabeling.isHearingImpaired(option.displayName)
    }

    private func discoverAudioSelection(item: AVPlayerItem, request: PlaybackRequest) {
        guard audibleGroup == nil, audioDiscoveryTask == nil else { return }
        audioDiscoveryTask = Task { @MainActor [weak self] in
            defer {
                if self?.player?.currentItem === item { self?.audioDiscoveryTask = nil }
            }
            do {
                guard let group = try await item.asset.loadMediaSelectionGroup(for: .audible),
                      !Task.isCancelled else { return }
                let selection = request.isTranscoding ? nil : await NativeAudioSelection.read(
                    group: group, asset: item.asset, provider: request.audioTracks
                )
                guard let self, !Task.isCancelled, self.player?.currentItem === item else { return }
                self.audibleGroup = group
                if let selection, !selection.choices.isEmpty {
                    self.audioSelection = selection
                    self.observeAudioSelection(item: item, group: group)
                }
                switch self.audioIntent {
                case .preferred:
                    if let choice = selection?.preferredChoice(for: request) {
                        item.select(choice.option, in: group)
                    } else if !request.preferredAudioLanguages.isEmpty {
                        let ranked = AVMediaSelectionGroup.mediaSelectionOptions(
                            from: group.options.filter(\.isPlayable),
                            filteredAndSortedAccordingToPreferredLanguages: request.preferredAudioLanguages
                        )
                        if let best = ranked.first { item.select(best, in: group) }
                    }
                case .manual(let track):
                    self.select(track: track, in: group, on: item)
                }
                if self.audioSelection != nil {
                    self.confirmAudioSelection(item: item, group: group)
                    self.onTracksChanged?()
                }
            } catch {
                guard !Task.isCancelled else { return }
                PlozzLog.playback.error("Native audio choices could not be read.")
            }
        }
    }

    private func observeAudioSelection(item: AVPlayerItem, group: AVMediaSelectionGroup) {
        audioSelectionObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: .main
        ) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let self, let item, self.player?.currentItem === item else { return }
                self.confirmAudioSelection(item: item, group: group)
            }
        }
    }

    private func confirmAudioSelection(item: AVPlayerItem, group: AVMediaSelectionGroup) {
        audioConfirmationTask?.cancel()
        audioConfirmationTask = Task { [weak self] in
            let reading = await NativeMediaSelectionReader.shared.read(item: item, group: group)
            guard let self, !Task.isCancelled, self.player?.currentItem === item,
                  let reading, let selection = self.audioSelection else { return }
            let choice = selection.choices.first { $0.option == reading.option }
            let idChanged = self.currentAudioTrackID != choice?.track.id
            self.currentAudioTrackID = choice?.track.id
            if selection.choices.count > 1 {
                let facts = EngineProbedSourceFacts(activeAudioTrack: choice?.facts ?? .init())
                if self.probedSourceFacts != facts {
                    self.probedSourceFacts = facts
                    self.onProbedSourceFactsChanged?(facts)
                }
            }
            if idChanged { self.onTracksChanged?() }
        }
    }

    private func legibleGroup(for asset: AVAsset) async -> AVMediaSelectionGroup? {
        try? await asset.loadMediaSelectionGroup(for: .legible)
    }

    public func selectSubtitleTrack(_ track: MediaTrack?) {
        requestedLegibleTrack = track
        guard let item = player?.currentItem else { return }
        applyLegibleSelection(for: item)
    }

    public func supportsSubtitleTimingAdjustments(for track: MediaTrack) -> Bool {
        track.deliverySource != nil
    }

    public func updateSubtitleStyle(_ style: SubtitleStyle) {
        self.style = style
        nativeSubtitleOutput?.updateStyle(style)
    }

    /// Preserve a manual choice made before AVFoundation finishes discovering tracks.
    public func selectAudioTrack(_ track: MediaTrack?) {
        guard let item = player?.currentItem else { return }
        audioIntent = .manual(track)
        guard let group = audibleGroup else {
            if let request { discoverAudioSelection(item: item, request: request) }
            return
        }
        select(track: track, in: group, on: item)
        if audioSelection != nil { confirmAudioSelection(item: item, group: group) }
    }

    private func select(track: MediaTrack?, in group: AVMediaSelectionGroup, on item: AVPlayerItem) {
        guard let track else {
            item.select(nil, in: group)
            return
        }
        if let audioSelection {
            guard let choice = audioSelection.choices.first(where: { $0.track.id == track.id }) else {
                PlozzLog.playback.error("The selected audio track is unavailable in the current stream.")
                return
            }
            item.select(choice.option, in: group)
        } else if let language = track.language {
            let matches = group.options.filter {
                $0.isPlayable && LanguageMatch.matches(language, $0.extendedLanguageTag ?? $0.locale?.identifier)
            }
            if matches.count == 1 { item.select(matches[0], in: group) }
        }
    }

    // MARK: - View

    #if canImport(UIKit)
    public func makeVideoOutputView() -> UIView {
        if let existing = videoOutputView { return existing }
        let view = PlayerLayerView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = .resizeAspect
        view.player = player
        #if os(tvOS)
        view.onWindowChange = { [weak self] _ in
            self?.applyDisplayCriteria()
        }
        #endif
        videoOutputView = view
        #if os(iOS)
        Task { @MainActor [weak self, weak view] in
            guard let self, let view, self.videoOutputView === view else { return }
            self.onPresentationLayerChanged?()
        }
        #endif
        return view
    }
    #endif
}

#if os(iOS)
extension NativeVideoEngine: PictureInPicturePresentingEngine {
    public func pictureInPicturePlayerLayer() -> AVPlayerLayer? {
        guard player != nil else { return nil }
        return videoOutputView?.playerLayer
    }

    public func setPictureInPictureActive(_ active: Bool) {
        if active { stopActivePictureAnalysis() }
        pictureInPictureActive = active
        updateBackgroundPlaybackPolicy()
    }

    public func setExternalDisplayActive(_ active: Bool) {
        externalDisplayActive = active
        updateBackgroundPlaybackPolicy()
    }

    private func updateBackgroundPlaybackPolicy() {
        player?.preventsDisplaySleepDuringVideoPlayback = !externalDisplayActive
        player?.audiovisualBackgroundPlaybackPolicy =
            backgroundAudioEnabled || pictureInPictureActive || externalDisplayActive ? .continuesIfPossible : .automatic
    }

    public var continuesPlaybackInBackground: Bool {
        pictureInPictureActive || player?.isExternalPlaybackActive == true
    }

    public var externalPlaybackRouteName: String? {
        guard player?.isExternalPlaybackActive == true else { return nil }
        return AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName
    }

    public func setNativeSubtitlesActive(_ active: Bool) {
        wantsNativeSubtitles = active
        nativeSubtitleOutput?.setSystemPresentation(active)
    }
}
#endif

/// Keep continuations and seek ownership on the main actor. The startup watchdog bounds the wait;
/// never time a seek into an unready HLS item.
@MainActor
final class NativeStartupResume {
    enum Result: Equatable, Sendable {
        case ready, failed, cancelled
    }

    static func didLand(
        finished: Bool, position: TimeInterval, target: TimeInterval, tolerance: TimeInterval
    ) -> Bool {
        finished && position.isFinite && target.isFinite
            && abs(position - target) <= tolerance + 0.1
    }

    private let itemStatus: @MainActor () -> AVPlayerItem.Status
    private let isCurrent: @MainActor () -> Bool
    private var beginSeek: @MainActor (@escaping @Sendable (Bool) -> Void) -> Void
    private let cancelSeek: @MainActor () -> Void
    private let pause: @MainActor () async throws -> Void
    private var cancelled = false
    private var seekContinuation: CheckedContinuation<Bool, Never>?
    private var seekRevision: UInt = 0
    private var pendingSeekRevision: UInt?
    private var completedResult: Result?

    init(
        itemStatus: @escaping @MainActor () -> AVPlayerItem.Status,
        isCurrent: @escaping @MainActor () -> Bool,
        beginSeek: @escaping @MainActor (@escaping @Sendable (Bool) -> Void) -> Void,
        cancelSeek: @escaping @MainActor () -> Void,
        pause: @escaping @MainActor () async throws -> Void = {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    ) {
        self.itemStatus = itemStatus
        self.isCurrent = isCurrent
        self.beginSeek = beginSeek
        self.cancelSeek = cancelSeek
        self.pause = pause
    }

    func run() async -> Result {
        let result: Result = await withTaskCancellationHandler {
            while !cancelled, !Task.isCancelled, isCurrent() {
                switch itemStatus() {
                case .failed: return .failed
                case .readyToPlay:
                    let revision = seekRevision
                    let finished = await withCheckedContinuation { continuation in
                        guard !cancelled, !Task.isCancelled, isCurrent() else {
                            continuation.resume(returning: false)
                            return
                        }
                        seekContinuation = continuation
                        pendingSeekRevision = revision
                        beginSeek { [weak self] finished in
                            Task { @MainActor in self?.completeSeek(finished, revision: revision) }
                        }
                    }
                    guard !cancelled, !Task.isCancelled, isCurrent() else { return .cancelled }
                    if revision != seekRevision { continue }
                    return finished && itemStatus() == .readyToPlay ? .ready : .failed
                default:
                    do { try await pause() }
                    catch { return .cancelled }
                }
            }
            return .cancelled
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
        completedResult = result
        return result
    }

    func replaceSeek(
        with action: @escaping @MainActor (@escaping @Sendable (Bool) -> Void) -> Void
    ) -> Bool {
        guard !cancelled, completedResult == nil, isCurrent() else { return false }
        beginSeek = action
        seekRevision &+= 1
        if let revision = pendingSeekRevision {
            cancelSeek()
            completeSeek(false, revision: revision)
        }
        return true
    }

    func waitForCompletion() async -> Result {
        while !Task.isCancelled {
            if let completedResult { return completedResult }
            do { try await Task.sleep(nanoseconds: 20_000_000) }
            catch { return .cancelled }
        }
        return .cancelled
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        guard let revision = pendingSeekRevision else { return }
        // Cancel the captured item's seek, never a replacement item's.
        cancelSeek()
        completeSeek(false, revision: revision)
    }

    private func completeSeek(_ finished: Bool, revision: UInt) {
        guard pendingSeekRevision == revision else { return }
        let continuation = seekContinuation
        seekContinuation = nil
        pendingSeekRevision = nil
        continuation?.resume(returning: finished)
    }
}

/// Observe failures even after readyToPlay. These notifications supply evidence only and must not
/// drive recovery.
final class NativePlaybackLifecycleDiagnostics {
    private let observations: [NSKeyValueObservation]
    private let notificationObservers: [NSObjectProtocol]

    init(
        player: AVPlayer,
        request: PlaybackRequest,
        emit: @escaping @Sendable (String) -> Void = { HandoffDiagnostics.emit($0) }
    ) {
        guard let item = player.currentItem else {
            observations = []
            notificationObservers = []
            return
        }
        let context = "load=\(UUID().uuidString) provider=\(request.sourceProvider?.rawValue ?? "unknown")"
            + " item=\(HandoffDiagnostics.correlationID(request.item.id))"
            + " session=\(HandoffDiagnostics.correlationID(request.playSessionID))"
        observations = [
            item.observe(\.status, options: [.initial, .new]) { [weak player] item, _ in
                emit(Self.line(event: "ITEM_STATUS", context: context, item: item, player: player))
            },
            player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak item] player, _ in
                guard let item else { return }
                emit(Self.line(event: "TIME_CONTROL", context: context, item: item, player: player))
            }
        ]
        notificationObservers = [
            (AVPlayerItem.playbackStalledNotification, "STALLED"),
            (AVPlayerItem.failedToPlayToEndTimeNotification, "FAILED_TO_END"),
            (AVPlayerItem.newErrorLogEntryNotification, "ERROR_LOG")
        ].map { name, event in
            NotificationCenter.default.addObserver(
                forName: name, object: item, queue: nil
            ) { [weak item, weak player] notification in
                guard let item else { return }
                let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                emit(Self.line(event: event, context: context, item: item, player: player, error: error))
            }
        }
    }

    deinit {
        observations.forEach { $0.invalidate() }
        notificationObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private static func line( // l10n:content - structured diagnostic event, never presented as UI copy.
        event: String, context: String, item: AVPlayerItem, player: AVPlayer?, error: NSError? = nil
    ) -> String {
        let lastError = item.errorLog()?.events.last
        let observedError = error ?? (item.error as NSError?) ?? lastError.map {
            NSError(domain: $0.errorDomain, code: $0.errorStatusCode)
        }
        let failure = NativePlaybackFailure.classify(
            observedError,
            httpStatus: lastError?.errorStatusCode
        )
        let bufferedThrough = item.loadedTimeRanges.map {
            CMTimeRangeGetEnd($0.timeRangeValue).seconds
        }.filter(\.isFinite).max() ?? 0
        return "native LIFECYCLE event=\(event) \(context)"
            + " status=\(item.status.rawValue) timeControl=\(player?.timeControlStatus.rawValue ?? -1)"
            + " position=\(String(format: "%.2f", item.currentTime().seconds))"
            + " bufferEmpty=\(item.isPlaybackBufferEmpty) likelyToKeepUp=\(item.isPlaybackLikelyToKeepUp)"
            + " bufferedThrough=\(String(format: "%.2f", bufferedThrough))"
            + " waiting=\(player?.reasonForWaitingToPlay?.rawValue ?? "none")"
            + " kind=\(failure.kind) code=\(failure.diagnosticCode ?? "none") chain=\(errorChain(observedError))"
    }

    static func errorChain(_ error: NSError?) -> String {
        var current = error
        var visited = Set<ObjectIdentifier>()
        var codes: [String] = []
        while let value = current, visited.count < 8, visited.insert(ObjectIdentifier(value)).inserted {
            let domain: String?
            switch value.domain {
            case AVFoundationErrorDomain: domain = "AV"
            case "CoreMediaErrorDomain": domain = "CoreMedia"
            case NSURLErrorDomain: domain = "URL"
            case NSOSStatusErrorDomain: domain = "OSStatus"
            default: domain = nil
            }
            if let domain { codes.append("\(domain):\(value.code)") }
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return codes.isEmpty ? "none" : codes.joined(separator: ">")
    }
}

#if canImport(UIKit)
final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    var player: AVPlayer? {
        get { playerLayer.player }
        set { playerLayer.player = newValue }
    }
    #if os(tvOS)
    /// The window hosting the layer determines which display manager receives HDR criteria.
    var onWindowChange: ((UIWindow?) -> Void)?
    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?(window)
    }
    #endif
}
#endif
#endif

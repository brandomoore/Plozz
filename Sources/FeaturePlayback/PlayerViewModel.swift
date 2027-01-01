#if canImport(AVFoundation)
import Foundation
import OpenSubtitlesService
import AVFoundation
import Observation
import SongRecognitionKit
import CoreModels
import CoreNetworking
import CoreUI
import TraktService
import MetadataKit
import PlaybackSelectionKit
#if canImport(UIKit)
import UIKit
#endif

/// The engine reports playback events. The view model owns provider resolution, progress reporting
/// and recovery decisions.
@MainActor
@Observable
public final class PlayerViewModel {
    @ObservationIgnored public private(set) weak var cinemaSession: CinemaPreviewSession?
    // Preview isolation must survive the presentation disappearing during negotiation.
    let isCinemaPreview: Bool
    /// The view supplies its locale to non-view track code. Menu labels are rebuilt explicitly
    /// rather than through observation.
    @ObservationIgnored public var appLocale: Locale = .current

    public enum Phase: Equatable {
        case loading
        case ready
        case failed(AppError)
    }

    public private(set) var phase: Phase = .loading {
        willSet {
            if newValue != .ready { endTemporarySpeedBoost() }
        }
        didSet {
            if case .failed = phase {
                nowPlaying?.end()
                cinemaSession?.failed(self)
            }
            else { nowPlaying?.refresh() }
        }
    }

    /// Engine load can finish before any picture appears. Keep one startup indicator through
    /// first presentation.
    public var awaitingFirstFrame: Bool { nextEpisodeCoordinator.awaitingFirstFrame }

    public var showBringUpSpinner: Bool {
        #if canImport(UIKit)
        if isDiscMenuPlayback, let state = engine.discMenu {
            if case .failed = phase { return false }
            return state.showsLoadingIndicator
        }
        #endif
        switch phase {
        case .loading: return !engine.hasPresentedVideoFrame
        case .ready:
            // A paused cross-clip seek may need Play to render a frame. Keep the
            // preview transport accessible.
            if isCinemaPreview && controls.intendsPause { return false }
            return (pendingNextEpisode != nil || awaitingFirstFrame || isRecoveringAfterForeground)
                && !engine.hasPresentedVideoFrame
        case .failed: return false
        }
    }

    var wantsForegroundDisplayAwake: Bool {
        #if os(iOS)
        if controls.presentation.externalDisplayAllowsSleep { return false }
        #endif
        guard intendsPlayback, !didStop, !didReachNaturalEnd else { return false }
        switch phase {
        case .loading, .ready: return true
        case .failed: return false
        }
    }

    public private(set) var shouldDismiss = false

    /// Plozzigen's demux probe supersedes provider hints. Native playback uses metadata or
    /// defaults to SDR.
    public private(set) var effectiveDynamicRange: EffectiveDynamicRange =
        .native(metadata: nil)

    public private(set) var inheritedPreservedDynamicRange: SourceDynamicRange?
    public var inheritsPreservedDisplayMode: Bool {
        inheritedPreservedDynamicRange != nil
    }

    public private(set) var dynamicRangeTransitionToken = UUID()

    /// With both tvOS matching settings off, fade without waiting for a display handshake.
    @ObservationIgnored var displayMatchesContent = true
    @ObservationIgnored var onDemandVeil: HDRTransitionModel?

    public func enableOnDemandDisplayTransitions() {
        #if os(tvOS)
        displayMatchesContent = DisplayContentMatching.isEnabled
        let veil = HDRTransitionModel()
        veil.isDynamicRangeFadeEnabled = fadesOnDynamicRangeChange
        veil.isFrameRateFadeEnabled = fadesOnFrameRateChange
        onDemandVeil = veil
        #endif
    }

    public func fadeBeforeEpisodeHandoff(keepingRange: Bool) async {
        guard let onDemandVeil, !isDismissingForDisplayTransition else { return }
        let kind: DisplayTransitionKind? = keepingRange
            ? (fadesOnFrameRateChange ? .frameRate : nil) : exitVeilKind
        onDemandVeil.beginOnDemandExit(kind: kind, destination: .episodeHandoff)
        await onDemandVeil.awaitVeilOpaque()
    }

    public func cancelEpisodeHandoffFade() {
        if onDemandVeil?.exitDestination == .episodeHandoff { onDemandVeil?.cancelTransition() }
    }

    public var isDismissingForDisplayTransition: Bool { onDemandVeil?.exitDestination == .dismissal }

    /// Only tvOS reports HDMI settling. An unresolved probe may already have triggered HDR;
    /// otherwise cover possible frame-rate changes with the shorter hold.
    var exitVeilKind: DisplayTransitionKind? {
        #if os(tvOS)
        let isDynamicRangeExit = effectiveDynamicRange.bestAvailable?.isHDR
            ?? effectiveDynamicRange.isAwaitingEngineProbe
        if isDynamicRangeExit, fadesOnDynamicRangeChange { return .dynamicRange }
        if fadesOnFrameRateChange { return .frameRate }
        return nil
        #else
        return nil
        #endif
    }

    var fadesOnDynamicRangeChange: Bool {
        #if os(tvOS)
        displayMatchesContent && playbackSettings.fadeOnDynamicRangeChange
        #else
        false
        #endif
    }

    var fadesOnFrameRateChange: Bool {
        #if os(tvOS)
        displayMatchesContent && playbackSettings.fadeOnFrameRateChange
        #else
        false
        #endif
    }

    public let controls = PlayerControlsModel()

    public func updateArtworkPolicy(_ policy: ArtworkPresentationPolicy) {
        let policy = policy.forArea(.playback)
        guard controls.artworkPolicy != policy else { return }
        controls.artworkPolicy = policy
        nowPlaying?.artworkPolicyChanged()
    }

    /// Suppress duplicate engine drawing when the overlay owns the cues so style, HDR
    /// brightness and timing share one renderer.
    public let liveSubtitles = LiveSubtitleModel()

    public var onSubtitleStyleChanged: (SubtitleStyle) -> Void = { _ in }
    @ObservationIgnored private var subtitleOverlay: SubtitleOverlayLoader!

    private let provider: any MediaProvider
    private let offlinePlaybackResolver: (any OfflinePlaybackResolving)?
    private let itemID: String
    private let playbackSourceAccountID: String?
    /// A completed local copy of the UI selection can start without contacting the provider.
    private let offlineItem: MediaItem?
    private let initialPlaybackItem: MediaItem?
    @ObservationIgnored private var discEntryOverride: DiscPlaybackBehavior?
    @ObservationIgnored private var discRegionOverride: UInt32?
    @ObservationIgnored private var discVideoSelection: (source: PlaybackSource, playlist: Int, featureResume: TimeInterval)?
    @ObservationIgnored private var loadedDiscVideos: (source: PlaybackSource, attempt: UUID, videos: [DiscVideo])?
    public var isDiscMenuPlayback: Bool { request?.discPlayback == .openMenu }
    public var isSelectedDiscVideo: Bool { request?.discPlaylistOverride != nil }
    public var showsDiscVideos: Bool {
        get { controls.controlBar.discVideosOpen }
        set { controls.controlBar.discVideosOpen = newValue }
    }
    public var currentItemKind: MediaItemKind? { request?.item.kind ?? initialPlaybackItem?.kind }
    public var hasDiscVideos: Bool {
        if case .networkDisc = request?.playbackSource { return true }
        return false
    }

    #if canImport(UIKit)
    public func loadDiscVideos() async throws -> [DiscVideo] {
        guard !didStop, let source = request?.playbackSource, case .networkDisc = source else {
            throw AppError.unknown("This source does not expose disc videos.")
        }
        let attempt = diagnosticAttempt
        let videos = try await engine.discVideos()
        try Task.checkCancellation()
        guard !didStop, diagnosticAttempt == attempt, request?.playbackSource == source else {
            throw AppError.unknown("Playback changed. Open disc videos again.")
        }
        loadedDiscVideos = (source, attempt, videos)
        return videos
    }
    #endif

    public func playDiscVideo(_ video: DiscVideo) throws {
        guard !didStop, let catalog = loadedDiscVideos,
              catalog.attempt == diagnosticAttempt, catalog.source == request?.playbackSource,
              catalog.videos.contains(video), (0...99999).contains(video.playlist) else {
            throw AppError.unknown("Playback changed. Open disc videos again.")
        }
        let featureResume = request?.usesUnidentifiedDiscTimeline == true
            ? discVideoSelection?.featureResume ?? startPositionOverride ?? request?.startPosition ?? 0
            : currentResumePosition()
        discVideoSelection = (catalog.source, video.playlist, featureResume)
        discEntryOverride = .playVideo
        restartStreamingRendition(resumeOverride: 0, replacesTimeline: true)
    }

    public func playVideoWithoutMenus() {
        guard !didStop, isDiscMenuPlayback || isSelectedDiscVideo else { return }
        let resume = discVideoSelection?.featureResume ?? startPositionOverride ?? request?.startPosition ?? 0
        discVideoSelection = nil
        discEntryOverride = .playVideo
        restartStreamingRendition(resumeOverride: resume, replacesTimeline: true)
    }

    public func retryDiscMenu(region: UInt32? = nil) {
        guard !didStop, isDiscMenuPlayback else { return }
        discVideoSelection = nil
        discRegionOverride = region
        restartStreamingRendition(resumeOverride: 0)
    }
    private let instanceID = String(UUID().uuidString.prefix(4))
    @ObservationIgnored let diagnosticSession = UUID()
    @ObservationIgnored private var diagnosticAttempt = UUID()
    @ObservationIgnored private var diagnosticStartedAt = ProcessInfo.processInfo.systemUptime
    @ObservationIgnored private var diagnosticFacts: PlaybackDiagnosticJournal.Facts
    @ObservationIgnored private var diagnosticFailure: PlaybackDiagnosticJournal.Failure?
    @ObservationIgnored private var diagnosticPhase: PlaybackDiagnosticJournal.Phase?
    @ObservationIgnored private var diagnosticFirstFrameAttempt: UUID?
    @ObservationIgnored package private(set) var presentedMainFeature = false
    @ObservationIgnored private var diagnosticServerAttempts: [String: UUID] = [:]
    @ObservationIgnored private let diagnosticJournal: PlaybackDiagnosticJournal
    /// Selected version ID (Jellyfin MediaSourceId or Plex Media ID), not the title ID. Nil
    /// requests the default.
    private let mediaSourceID: String?
    private let behavior: SubtitleBehavior
    private let subtitleProfileID: String?
    private var style: SubtitleStyle
    /// Snapshot per-category subtitle overrides for this playback. Unspecified categories
    /// inherit the profile's caption settings.
    private let subtitlePolicy: SubtitlePolicy
    /// Snapshot per-category audio overrides for this playback. Unspecified categories inherit
    /// the profile's language preference.
    private let audioPolicy: AudioPolicy
    private let playbackSettings: PlaybackSettings
    public var volumeBrightnessGesturesEnabled: Bool { playbackSettings.volumeBrightnessGestures }
    @ObservationIgnored private var dolbyVisionProfile7Override: DolbyVisionProfile7Mode?
    @ObservationIgnored private var videoUpscalingOverride: VideoUpscaling?
    @ObservationIgnored private(set) var videoUpscalingTask: Task<Void, Never>?

    public func setVideoUpscaling(_ selection: VideoUpscaling) {
        guard !didStop, phase == .ready, videoUpscalingTask == nil,
              engine.canChangeVideoUpscaling, let request,
              controls.upscaling.selection != selection else { return }
        let token = engineToken
        let generation = dynamicRangeLoadGeneration
        let currentEngine = engine
        controls.upscaling.isChanging = true
        controls.upscaling.error = nil
        videoUpscalingTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if engineToken == token, dynamicRangeLoadGeneration == generation {
                    controls.upscaling.isChanging = false
                    videoUpscalingTask = nil
                }
            }
            do {
                guard let resolved = await resolvedVideoUpscaling(for: request, preference: selection) else { return }
                try Task.checkCancellation()
                guard !didStop, engineToken == token, dynamicRangeLoadGeneration == generation else { return }
                try await currentEngine.setVideoUpscaling(resolved)
                try Task.checkCancellation()
                guard !didStop, engineToken == token, dynamicRangeLoadGeneration == generation else { return }
                videoUpscalingOverride = selection
                controls.upscaling.selection = selection
                controls.engineCapabilities = currentEngine.capabilities
            } catch is CancellationError {
            } catch {
                guard !didStop, !Task.isCancelled, engineToken == token,
                      dynamicRangeLoadGeneration == generation else { return }
                PlozzLog.playback.error("Could not change video upscaling during playback.")
                controls.upscaling.error = "Couldn't change upscaling. Try again."
            }
        }
    }

    private func cancelVideoUpscalingChange() {
        videoUpscalingTask?.cancel()
        videoUpscalingTask = nil
        controls.upscaling.isChanging = false
        controls.upscaling.isAvailable = false
        controls.upscaling.error = nil
    }

    public func setDolbyVisionProfile7(_ selection: DolbyVisionProfile7Mode) {
        guard !didStop, phase == .ready, controls.profile7.isAvailable,
              controls.profile7.selection != selection else { return }
        dolbyVisionProfile7Override = selection
        controls.profile7.selection = selection
        restartStreamingRendition()
    }

    func isTabEnabled(_ tab: PlayerOptionalTab) -> Bool {
        playbackSettings[keyPath: tab.visibilityKeyPath]
    }
    private let streamingQuality = StreamingPlaybackState()
    public var streamingOptions: StreamingPlaybackOptions? { streamingQuality.effectiveOptions }
    public var streamingQualitySupport: StreamingQualitySupport {
        (provider as? any StreamingQualityProviding)?.streamingQualitySupport ?? .standard
    }
    public var currentPlaybackItem: MediaItem? { request?.item ?? offlineItem }
    public var maximumPlaybackSpeed: Double { engine.maximumPlaybackSpeed }
    public var currentMediaSourceID: String? {
        if case .authenticatedHTTP(let locator) = request?.playbackSource { return locator.mediaSourceID }
        return streamingMediaSourceID ?? mediaSourceID
    }

    public func continuationForVersionChange() -> PlaybackContinuation {
        endTemporarySpeedBoost()
        let position = controls.pendingSeekTarget ?? (phase == .ready
            ? currentResumePosition()
            : streamingResumePosition ?? startPositionOverride ?? controls.currentSeconds)
        return PlaybackContinuation(
            position: max(0, position), streamingOptions: streamingQuality.options,
            intendsPlayback: intendsPlayback, speed: controls.playbackSpeed,
            tracks: phase == .ready ? subtitleController.streamSnapshot()
                : streamingTrackSnapshot ?? subtitleController.streamSnapshot()
        )
    }
    public var streamingQualityError: StreamingQualityError? { streamingQuality.error }
    public var playbackFailureReport: PlaybackDiagnosticReport? { streamingQuality.failureReport }
    private var recoverableOriginalSource: String? {
        guard !didStop, case .failed = phase, streamingQualityAvailable,
              streamingOptions?.requiresConversionPolicy == true,
              case .conversionUnavailable(let sourceID) = streamingQuality.error else { return nil }
        return sourceID
    }
    var canRetryOriginalQuality: Bool { recoverableOriginalSource != nil }

    func retryOriginalQuality() {
        guard let sourceID = recoverableOriginalSource else { return }
        streamingMediaSourceID = sourceID
        streamingQuality.recoveringOriginal = true
        streamingQuality.fallbackCodec = nil
        engineHandoff.resetFallbackState()
        restartStreamingRendition()
    }
    public var showsForcedTranscodingFailureHint: Bool {
        guard case .failed = phase, streamingQuality.forceTranscodingSelected,
              streamingOptions?.forceTranscoding == true else { return false }
        if let request { return request.isTranscoding }
        switch streamingQuality.error {
        case .unavailable, .unsupported, .noCompatibleStream, .conversionUnavailable, .codecUnavailable, .plexDecision:
            return true
        case .serverRefusal(_, let reason):
            return reason == .transcodingDisabled || reason == .conversionToolUnavailable
                || reason == .hdrTranscodeUnsupported
        default:
            return false
        }
    }
    public var streamingPreparation: StreamingPreparationPhase { streamingQuality.preparation }
    public var streamingUsedH264Fallback: Bool { streamingQuality.fallbackCodec == .preferH264 }
    public var streamingUsedHEVCFallback: Bool { streamingQuality.fallbackCodec == .preferHEVC }
    public var streamingCodecRetryMessage: LocalizedStringResource? {
        switch streamingQuality.fallbackCodec {
        case .preferHEVC: "Retried requesting HEVC at the same quality limit."
        case .preferH264: "Retried requesting H.264 at the same quality limit."
        default: nil
        }
    }
    public var streamingNegotiatedVideoCodec: DirectPlayVideoCodec? { request?.negotiatedStreamingVideoCodec }
    public var streamingIsTranscoding: Bool { request?.isTranscoding == true }
    public var currentStreamDetails: PlaybackStreamDetails { streamingQuality.currentStream }

    func updateCurrentStreamDetails(_ details: PlaybackStreamDetails, token: UUID, playerID: ObjectIdentifier?) {
        guard !didStop, request != nil, deliveryMode == .transcode,
              diagnosticsToken == token, playerInstanceID == playerID else { return }
        streamingQuality.currentStream = details
        controls.infoCard.badges = details.technicalBadges
    }
    public var streamingOutputVideoCodec: DirectPlayVideoCodec? {
        guard request?.isTranscoding == true, streamingOptions != nil else { return nil }
        return engine.streamingOutputVideoCodec
    }
    public var streamingUsesSDRConversion: Bool {
        request?.isTranscoding == true && streamingOptions != nil
            && SourceDynamicRange.providerHint(from: request?.sourceMetadata)?.isHDR == true
            && engine.streamingOutputDynamicRange == .sdr
    }
    public var streamingHasHDRConversionError: Bool {
        if case .codecUnavailable = streamingQuality.error {
            return streamingQuality.sourceWasHDR
        }
        guard case .playback(let failure) = streamingQuality.error else { return false }
        return failure.kind == .hdrConversion || failure.kind == .hdrConversionUnconfirmed
    }
    public var streamingProviderName: String { provider.kind.displayName }
    public var streamingQualityAvailable: Bool {
        streamingOptions != nil && provider is any StreamingQualityProviding
            && request?.streamURL?.isFileURL != true
    }
    @ObservationIgnored private var streamingSwitchTask: Task<Void, Never>?
    @ObservationIgnored private var streamingInitialLoad: Task<Void, Never>?
    @ObservationIgnored private var streamingLoadGeneration = 0
    @ObservationIgnored private var streamingResumePosition: TimeInterval?
    @ObservationIgnored private var streamingTrackSnapshot: SubtitleTrackController.StreamSnapshot?
    @ObservationIgnored private var streamingSessionCleanups: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var streamingMediaSourceID: String?
    let spoilerSettings: SpoilerSettings
    /// Track memory is profile- and series-scoped, with account fallback until cross-server
    /// identity is known. A nil store disables it.
    private let seriesMemory: SeriesTrackMemory
    #if canImport(UIKit)
    @ObservationIgnored private var manuallySelectedVideoZoom: PlayerVideoZoom?
    #endif
    private var segmentsTask: Task<Void, Never>?
    private var autoSkipNoticeTask: Task<Void, Never>?
    private let scrobbler: any TraktScrobbling
    private let communitySkipMarkers: any CommunitySkipMarkerFetching
    /// Start in seconds. Nil uses provider resume, zero restarts and a positive value overrides
    /// resume.
    private let requestedStartPosition: TimeInterval?
    private var startPositionOverride: TimeInterval? {
        if isCinemaPreview { return requestedStartPosition ?? 0 }
        guard let requestedStartPosition, requestedStartPosition > 0,
              let initialPlaybackItem, initialPlaybackItem.resumePosition == requestedStartPosition,
              let history = provider.trackerWatchHistory, history.enabled else { return requestedStartPosition }
        return history.project(request?.item ?? initialPlaybackItem).resumePosition
    }

    private let engineFactory: EngineFactory
    let authenticatedHTTPResolver:
        (any AuthenticatedHTTPResourceResolving)?
    private let capabilities: MediaCapabilities

    @ObservationIgnored private var engineHandoff: EngineHandoffCoordinator!

    private var engine: any VideoEngine { engineHandoff.engine }
    private var currentEngineKind: PlaybackEngineKind { engineHandoff.currentEngineKind }
    /// SwiftUI uses this identity to rehost the video surface when the engine changes.
    public var engineToken: UUID { engineHandoff.engineToken }
    private var dynamicRangeLoadGeneration: UInt = 0
    @ObservationIgnored private var readySpeedBoostLoadGeneration: UInt?
    /// Let SwiftUI paint the veil before replacing the engine. Tests can suspend precisely at
    /// this handoff.
    @ObservationIgnored var preEngineCommitYield:
        @MainActor @Sendable () async -> Void = {
            await PlayerViewModel.yieldToRunLoop()
        }

    public private(set) var diagnosticsToken = UUID()

    private var request: PlaybackRequest? {
        didSet {
            guard oldValue.map({ RemoteSubtitleContext(request: $0) })
                != request.map({ RemoteSubtitleContext(request: $0) }) else { return }
            subtitleAcquisition?.cancelAll()
            controls.subtitleDownload.state = .idle
            controls.subtitleDownload.canSearch = request != nil && !OfflineMode.shared.isEnabled && subtitleAcquisition?.canSearch == true
        }
    }
    @ObservationIgnored private var nowPlaying: VideoNowPlayingCoordinator?
    private let systemVideoAdmission: (@MainActor (MediaItem) -> Bool)?
    @ObservationIgnored private var recordedPlayedStreamFacts: (itemID: String, facts: PlayedStreamFacts)?
    @ObservationIgnored var streamingSessionMaintenance = StreamingSessionMaintenance()
    @ObservationIgnored private var systemResumeTask: Task<Void, Never>?
    @ObservationIgnored private var isInBackground = false
    #if os(iOS)
    public let automaticPiP = AutomaticPictureInPictureHandoff()
    #endif
    private var subtitleAcquisition: RemoteSubtitleAcquisition!
    @ObservationIgnored private var subtitleController: SubtitleTrackController!

    private var seekCoordinator: SeekScrubCoordinator!

    /// Transport commands and suspension own intent. Never infer it from transient rate zero
    /// while a seek settles.
    private var intendsPlayback = true

    private struct TemporarySpeedBoost {
        let engineToken: UUID
        let loadGeneration: UInt
        let rate: Double
    }
    private var temporarySpeedBoost: TemporarySpeedBoost?

    /// Effective hold speed only. Do not change the selected or persisted rate.
    public var temporarySpeedBoostRate: Double? {
        guard let boost = temporarySpeedBoost,
              boost.engineToken == engineToken,
              boost.loadGeneration == dynamicRangeLoadGeneration else { return nil }
        return boost.rate
    }

    public var isRecoveringAfterForeground: Bool { foregroundReload.isRecovering }

    private let preferencesStore: PlaybackPreferencesStoring

    private let autoDismissOnEnd: Bool

    public private(set) var nextEpisode: MediaItem?
    public private(set) var previousEpisode: MediaItem?

    public var prefetchedNext: PrefetchedPlayback? { nextEpisodeCoordinator.prefetchedNext }

    private var adoptedResolved: PrefetchedPlayback?
    private var pendingPreservedDynamicRange: SourceDynamicRange?
    @ObservationIgnored private var pendingKeptDisplayRange: SourceDynamicRange?

    /// Resolve neighbors off the main actor without holding up playback.
    private let neighborResolver: (@Sendable () async -> (previous: MediaItem?, next: MediaItem?))?

    private let seriesIDResolver: (@Sendable () async -> [String: String]?)?

    /// Presentation swaps the player in place for manual and automatic transitions, keeping the
    /// full-screen cover mounted.
    public var pendingNextEpisode: MediaItem? {
        willSet {
            if newValue != nil { endTemporarySpeedBoost() }
        }
    }
    public let playlistContext: VideoPlaylistPlaybackContext?
    public let episodeBrowser: PlayerEpisodeBrowser?

    // MARK: Continue Watching tab (#388)

    @ObservationIgnored public var continueWatchingSnapshot: @MainActor () -> [MediaItem] = { [] } {
        didSet { observeContinueWatching() }
    }
    private let continueWatching = PlayerContinueWatchingModel()

    /// Exclude the playing item and other episodes of the same series from the player's
    /// Continue Watching row.
    public var continueWatchingItems: [MediaItem] { continueWatching.items }

    private func observeContinueWatching() {
        continueWatching.observe { [weak self] in
            guard let self, !self.didStop, self.playbackSettings.continueWatchingInPlayer else { return [] }
            return Self.continueWatchingItems(
                in: self.continueWatchingSnapshot(), excluding: self.request?.item,
                accountFallbackID: self.playbackSourceAccountID
            )
        }
    }

    static func continueWatchingItems(
        in items: [MediaItem], excluding current: MediaItem?, accountFallbackID: String? = nil
    ) -> [MediaItem] {
        let currentAccountID = current?.sourceAccountID ?? accountFallbackID
        var seen = Set<String>()
        return items.filter { item in
            guard seen.insert(item.stablePresentationID).inserted else { return false }
            guard let current, item.sourceAccountID == currentAccountID else { return true }
            if item.id == current.id { return false }
            if let series = item.seriesID, series == current.seriesID { return false }
            return true
        }
    }

    public private(set) var pendingContinueWatching: MediaItem? {
        willSet {
            if newValue != nil { endTemporarySpeedBoost() }
        }
    }

    public func playFromContinueWatching(_ item: MediaItem) {
        guard !didStop, pendingNextEpisode == nil, pendingContinueWatching == nil,
              pendingPlaylistSelection == nil else { return }
        pendingContinueWatching = item
    }

    public func cancelContinueWatchingSelection() {
        pendingContinueWatching = nil
    }
    public struct PlaylistSelection: Equatable {
        public let index: Int
        public let item: MediaItem
    }
    public private(set) var pendingPlaylistSelection: PlaylistSelection? {
        willSet {
            if newValue != nil { endTemporarySpeedBoost() }
        }
    }
    @ObservationIgnored private var playlistAdvanceTask: Task<Void, Never>?
    @ObservationIgnored private var playlistCardTask: Task<Void, Never>?

    /// On stop, enqueue final seconds and watched percentage once for durable cross-server
    /// sync. Live reports target only the launch server.
    private let onPlaybackStopped: @Sendable (_ position: TimeInterval, _ watchedPercent: Double) -> Void
    private let onPlaybackStoppedWithoutProgress: @Sendable () -> Void
    @ObservationIgnored private var suppressesShellProgress = false

    /// Register the live session after the first start report so background reconciliation
    /// defers writes to the streaming server.
    private let onPlaybackStarted: @Sendable (MediaItem) -> Void
    private let scrobblesLibraryItem: Bool

    /// Checkpoints enqueue progress locally for other servers without awaiting network I/O or
    /// disturbing the active server.
    private let onPlaybackCheckpoint: @Sendable (_ position: TimeInterval, _ watchedPercent: Double) -> Void

    /// Seconds of continuous playback between checkpoints. A nonpositive interval disables the
    /// loop.
    private let checkpointInterval: TimeInterval

    private var progressReporter: WatchProgressReporter!

    private var nextEpisodeCoordinator: NextEpisodeCoordinator!

    private var foregroundReload: ForegroundReloadCoordinator!

    /// Overlap startup with presentation. Load adopts this task rather than opening a second
    /// session, and Back cancels it.
    private var prefetchTask: Task<Void, Never>?
    private var bringUpStartedAt: Date?
    private var enrichTask: Task<Void, Never>?

    public init(
        provider: any MediaProvider,
        itemID: String,
        mediaSourceID: String? = nil,
        offlineItem: MediaItem? = nil,
        episodeItem: MediaItem? = nil,
        continuation: PlaybackContinuation? = nil,
        offlinePlaybackResolver: (any OfflinePlaybackResolving)? = nil,
        behavior: SubtitleBehavior = .default,
        style: SubtitleStyle = .default,
        subtitlePolicy: SubtitlePolicy? = nil,
        audioPolicy: AudioPolicy? = nil,
        playbackSettings: PlaybackSettings = .default,
        streamingOptions: StreamingPlaybackOptions? = nil,
        spoilerSettings: SpoilerSettings = .default,
        seriesTrackStore: (any SeriesTrackPreferenceStoring)? = nil,
        seriesAccountFallbackID: String? = nil,
        subtitleProfileID: String? = nil,
        startPosition: TimeInterval? = nil,
        scrobbler: any TraktScrobbling = DisabledTraktScrobbler(),
        communitySkipMarkers: any CommunitySkipMarkerFetching = CommunitySkipMarkerService(),
        engineFactory: EngineFactory = .native,
        authenticatedHTTPResolver:
            (any AuthenticatedHTTPResourceResolving)? = nil,
        capabilities: MediaCapabilities = .detected(),
        preferencesStore: PlaybackPreferencesStoring = PlaybackPreferencesStore(),
        autoDismissOnEnd: Bool = false,
        neighborResolver: (@Sendable () async -> (previous: MediaItem?, next: MediaItem?))? = nil,
        playlistContext: VideoPlaylistPlaybackContext? = nil,
        seriesIDResolver: (@Sendable () async -> [String: String]?)? = nil,
        onPlaybackStopped: @escaping @Sendable (_ position: TimeInterval, _ watchedPercent: Double) -> Void = { _, _ in },
        onPlaybackStoppedWithoutProgress: @escaping @Sendable () -> Void = {},
        onPlaybackStarted: @escaping @Sendable (MediaItem) -> Void = { _ in },
        onPlaybackCheckpoint: @escaping @Sendable (_ position: TimeInterval, _ watchedPercent: Double) -> Void = { _, _ in },
        onTrackerPlayback: @escaping @Sendable (TrackerPlaybackSample) -> Void = { _ in },
        checkpointInterval: TimeInterval = 60,
        adoptedResolved: PrefetchedPlayback? = nil,
        systemVideoAdmission: (@MainActor (MediaItem) -> Bool)? = nil,
        nowPlayingPublisher: (any NowPlayingPublishing)? = nil,
        diagnosticJournal: PlaybackDiagnosticJournal = .shared,
        cinemaSession: CinemaPreviewSession? = nil
    ) {
        self.cinemaSession = cinemaSession
        self.isCinemaPreview = cinemaSession != nil
        self.provider = provider
        self.systemVideoAdmission = systemVideoAdmission
        self.diagnosticJournal = diagnosticJournal
        self.diagnosticFacts = .init(provider: provider.kind)
        self.offlinePlaybackResolver = offlinePlaybackResolver
        self.itemID = itemID
        self.playbackSourceAccountID =
            episodeItem?.sourceAccountID ?? offlineItem?.sourceAccountID ?? seriesAccountFallbackID
        self.offlineItem = offlineItem
        self.initialPlaybackItem = episodeItem ?? offlineItem
        self.discEntryOverride = offlineItem?.discPlaybackOverride ?? episodeItem?.discPlaybackOverride
            ?? ((offlineItem ?? episodeItem)?.discMenuAvailability?.canAttempt == false ? .playVideo : nil)
        self.mediaSourceID = mediaSourceID
        self.behavior = behavior
        self.subtitleProfileID = subtitleProfileID
        self.style = style
        self.subtitlePolicy = subtitlePolicy ?? .inheriting(from: behavior)
        self.audioPolicy = audioPolicy ?? .inheriting(from: playbackSettings)
        self.playbackSettings = playbackSettings
        let options = cinemaSession == nil ? streamingOptions : streamingOptions ?? .init(quality: .original)
        self.streamingQuality.options = provider is any StreamingQualityProviding ? options : nil
        self.spoilerSettings = spoilerSettings
        #if canImport(UIKit)
        let zoomPlatform = VideoZoomDefaults.Platform.current
        #else
        let zoomPlatform: VideoZoomDefaults.Platform? = nil
        #endif
        self.seriesMemory = SeriesTrackMemory(
            store: cinemaSession == nil ? seriesTrackStore : nil,
            accountFallbackID: self.playbackSourceAccountID,
            rememberAudio: playbackSettings.rememberAudioTrackPerSeries,
            rememberSubtitle: playbackSettings.rememberSubtitleTrackPerSeries,
            zoomPlatform: zoomPlatform
        )
        self.requestedStartPosition = startPosition
        self.scrobbler = scrobbler
        self.communitySkipMarkers = communitySkipMarkers
        self.engineFactory = engineFactory
        self.authenticatedHTTPResolver = authenticatedHTTPResolver
        self.capabilities = capabilities
        self.preferencesStore = preferencesStore
        self.autoDismissOnEnd = autoDismissOnEnd
        self.neighborResolver = neighborResolver
        self.playlistContext = playlistContext
        let browserItem = episodeItem ?? offlineItem
        if cinemaSession == nil, let browserItem, browserItem.kind == .episode {
            self.episodeBrowser = PlayerEpisodeBrowser(item: browserItem, provider: provider)
        } else {
            self.episodeBrowser = nil
        }
        self.seriesIDResolver = seriesIDResolver
        self.onPlaybackStopped = onPlaybackStopped
        self.onPlaybackStoppedWithoutProgress = onPlaybackStoppedWithoutProgress
        self.onPlaybackStarted = onPlaybackStarted
        self.scrobblesLibraryItem = (offlineItem ?? episodeItem).map {
            !$0.isExtra && !$0.isTrailer && !$0.isYouTubeTrailer
        } ?? true
        self.onPlaybackCheckpoint = onPlaybackCheckpoint
        self.checkpointInterval = checkpointInterval
        self.adoptedResolved = adoptedResolved
        self.pendingPreservedDynamicRange =
            adoptedResolved?.inheritedPreservedDynamicRange
        self.pendingKeptDisplayRange = adoptedResolved?.keptDisplayRange
        PlaybackInstrumentation.increment(.viewModel)
        HandoffDiagnostics.emit(
            "vm LIFECYCLE init id=\(instanceID) live=\(PlaybackInstrumentation.count(.viewModel))"
        )
        self.controls.cinemaSession = cinemaSession
        self.controls.playbackSpeed = cinemaSession == nil ? preferencesStore.loadPlaybackSpeed() : 1
        self.controls.skipGesture.backwardInterval = playbackSettings.skipBackwardInterval
        self.controls.skipGesture.forwardInterval = playbackSettings.skipForwardInterval
        self.controls.skipGesture.seekWithoutPausing = playbackSettings.seekWithoutPausing
        self.controls.skipGesture.showsControlsOnTap = playbackSettings.showsControlsOnTap
        self.controls.skipGesture.jumpWithoutShowingControls = playbackSettings.jumpWithoutShowingControls
        self.controls.upNextCard.leadSeconds = TimeInterval(playbackSettings.upNextLeadSeconds)
        self.liveSubtitles.style = style
        self.controls.subtitleStyle = style
        self.subtitleAcquisition = RemoteSubtitleAcquisition(
            provider: provider, itemID: itemID, host: self,
            direct: behavior.useOpenSubtitles ? subtitleProfileID.flatMap { OpenSubtitlesClient.configured?.scoped(to: $0) } : nil
        )
        self.subtitleOverlay = SubtitleOverlayLoader(host: self)
        self.subtitleController = SubtitleTrackController(host: self)
        self.seekCoordinator = SeekScrubCoordinator(host: self, controls: controls)
        self.progressReporter = WatchProgressReporter(
            host: self,
            provider: provider,
            itemID: itemID,
            scrobbler: scrobbler,
            checkpointInterval: checkpointInterval,
            scrobblesLibraryItem: scrobblesLibraryItem,
            onCheckpoint: onPlaybackCheckpoint,
            onTrackerPlayback: onTrackerPlayback
        )
        self.nextEpisodeCoordinator = NextEpisodeCoordinator(
            host: self,
            controls: controls,
            playbackSettings: playbackSettings,
            spoilerSettings: spoilerSettings,
            engineFactory: engineFactory
        )
        self.foregroundReload = ForegroundReloadCoordinator(host: self)
        self.engineHandoff = EngineHandoffCoordinator(
            host: self,
            engineFactory: engineFactory,
            adopted: adoptedResolved,
            initialStyle: style
        )
        self.nowPlaying = VideoNowPlayingCoordinator(
            host: self, publisher: nowPlayingPublisher ?? NowPlayingSession()
        )
        configureEngineCallbacks()
        #if canImport(UIKit)
        controls.videoZoom.onUserChange = { [weak self] zoom in
            guard let self, !self.didStop, let request = self.request,
                  !request.usesUnidentifiedDiscTimeline else { return }
            self.manuallySelectedVideoZoom = zoom
            self.seriesMemory.recordVideoZoom(zoom, for: request.item)
        }
        #endif
        if let continuation {
            intendsPlayback = continuation.intendsPlayback
            controls.intendsPause = !continuation.intendsPlayback
            controls.isPaused = !continuation.intendsPlayback
            controls.playbackSpeed = continuation.speed
            streamingQuality.options = continuation.streamingOptions
            streamingTrackSnapshot = continuation.tracks
        }
        streamingQuality.forceTranscodingSelected = streamingOptions != nil
            && streamingQuality.options?.forceTranscoding == true

        HandoffDiagnostics.emit(
            "viewModel INIT item=\(itemID) provider=\(provider.kind.rawValue) "
                + "itemKind=\(offlineItem?.kind.rawValue ?? "unknown")"
        )
        prefetchTask = Task { @MainActor [weak self] in
            await self?.startPlayback(forceTranscode: false, resumeOverride: continuation?.position)
        }
        if streamingOptions != nil || isCinemaPreview { streamingInitialLoad = prefetchTask }
        if neighborResolver != nil {
            Task { @MainActor [weak self] in await self?.resolveNeighbors() }
        }
    }

    deinit {
        PlaybackInstrumentation.decrement(.viewModel)
        HandoffDiagnostics.emit(
            "vm LIFECYCLE deinit id=\(instanceID) live=\(PlaybackInstrumentation.count(.viewModel))"
        )
    }

    private func configureEngineCallbacks() {
        let callbackEngineToken = engineToken
        let callbackAttempt = diagnosticAttempt
        engine.onDiagnosticPhaseChanged = { [weak self] phase in
            guard let self, !self.didStop, self.engineToken == callbackEngineToken,
                  self.diagnosticAttempt == callbackAttempt, self.request != nil,
                  self.diagnosticPhase != phase else { return }
            self.diagnosticPhase = phase
            self.diagnosticJournal.record(
                .phaseChanged, session: self.diagnosticSession, attempt: self.diagnosticAttempt,
                facts: self.diagnosticFacts,
                elapsed: ProcessInfo.processInfo.systemUptime - self.diagnosticStartedAt,
                route: self.engine.diagnosticRoute, phase: phase,
                pipeline: phase == .stalled || phase == .rebuffering ? PlaybackPipelineSnapshot(self.engine.liveTelemetry) : nil
            )
        }
        engine.onProgress = { [weak self] in
            guard let self, self.engineToken == callbackEngineToken else { return }
            if self.engine.status == .ready, !self.engine.isSessionReloading,
               !self.controls.upscaling.isChanging {
                self.controls.engineCapabilities = self.engine.capabilities
                self.controls.audioEffects.refreshVolumeBoost(from: self.engine)
                self.controls.upscaling.isAvailable = self.engine.canChangeVideoUpscaling
            }
            self.engineHandoff.notePresentedFrame()
            if self.isCinemaPreview {
                self.cinemaSession?.updateDuration(self.engine.duration, from: self)
                return
            }
            guard self.request?.usesUnidentifiedDiscTimeline != true else { return }
            self.nextEpisodeCoordinator.maybeStartWindowedNextPrefetch()
            self.nextEpisodeCoordinator.logUpNextStateIfNearEnd()
            self.progressReporter.reportProgress()
        }
        engine.onFailure = { [weak self] error in
            guard let self, !self.didStop, self.engineToken == callbackEngineToken,
                  self.diagnosticAttempt == callbackAttempt else { return }
            self.endTemporarySpeedBoost()
            self.stopSongWatch()
            let failureGeneration = self.streamingLoadGeneration
            let failureEvidence = self.engine.streamingFailure
            self.recordPlaybackFailure(
                Self.streamingFailure(error, evidence: failureEvidence) ?? .playback(.init(kind: .unknown))
            )
            // The outer guard strengthened self. Capture weakly again so a queued
            // failure cannot retain a dismissed player.
            Task { [weak self] in
                guard let self, self.engineToken == callbackEngineToken,
                      self.streamingLoadGeneration == failureGeneration else { return }
                if self.retryRefusedPlexPartIfNeeded(failureEvidence) { return }
                let canRetry = failureEvidence?.allowsCodecFallback ?? (error == .invalidResponse)
                if !self.engineHandoff.isAwaitingMediaServicesRecovery,
                   (canRetry || failureEvidence?.kind == .hdrConversion),
                   self.retryStreamingCodecIfNeeded(failure: failureEvidence) { return }
                self.streamingQuality.error = Self.streamingFailure(error, evidence: failureEvidence)
                await self.engineHandoff.handleEngineFailure(
                    error,
                    sourceEngineToken: callbackEngineToken
                )
            }
        }
        engine.onEnded = { [weak self] in
            guard let self, self.engineToken == callbackEngineToken else { return }
            self.stopSongWatch()
            self.recordPlayback(.ended)
            self.handlePlaybackEnded()
        }
        // Late track discovery must refresh menus and retry initial subtitle selection once
        // the engine's inventory is known.
        engine.onTracksChanged = { [weak self] in
            guard let self, !self.didStop, self.engineToken == callbackEngineToken,
                  !self.engine.isSessionReloading else { return }
            self.controls.engineCapabilities = self.engine.capabilities
            self.controls.audioEffects.refreshVolumeBoost(from: self.engine)
            self.subtitleController.loadTrackOptions()
            self.restoreDiscoveredAudio()
            self.subtitleController.applyImportedAudioIfPossible()
            if let request = self.request {
                self.subtitleController.applyInitialSubtitleSelectionIfReady(for: request)
            }
            self.restoreStreamingTracks()
        }
        engine.onSubtitleCues = { [weak self] cues in
            guard let self, self.engineToken == callbackEngineToken else { return }
            self.liveSubtitles.tick(engine: self.engine)
            self.liveSubtitles.updateLiveCues(cues)
            #if DEBUG
            if self.subtitleController.selectedSubtitleTrackID != nil {
                self.subtitleController.setPrimarySubtitleDiagnostic(route: "live-feed", cues: cues.count)
            }
            #endif
        }
        // Embedded second tracks may lack sidecar URLs. Accept decoded cues only while the
        // secondary live feed is active.
        engine.onSecondarySubtitleCues = { [weak self] cues in
            guard let self, self.engineToken == callbackEngineToken else { return }
            self.liveSubtitles.tick(engine: self.engine)
            self.liveSubtitles.updateSecondaryLiveCues(cues)
            if self.subtitleController.selectedSecondarySubtitleTrackID != nil {
                self.controls.secondarySubtitleStatus = .loaded(cueCount: cues.count)
            }
        }
    }

    private func configureSourceFactsCallback(loadGeneration: UInt) {
        let callbackEngineToken = engineToken
        engine.onProbedSourceFactsChanged = { [weak self] facts in
            guard let self,
                  self.engineToken == callbackEngineToken,
                  self.dynamicRangeLoadGeneration == loadGeneration,
                  !self.didStop else { return }
            self.applyEngineProbedSourceFacts(facts)
        }
    }

    private func configureChaptersCallback(for request: PlaybackRequest, loadGeneration: UInt) {
        let callbackEngineToken = engineToken
        engine.onChaptersChanged = { [weak self] in
            guard let self, !self.didStop,
                  self.engineToken == callbackEngineToken,
                  self.dynamicRangeLoadGeneration == loadGeneration else { return }
            self.updateChapters(for: request)
        }
    }

    private func updateChapters(for request: PlaybackRequest) {
        guard !isCinemaPreview else { return }
        let provided = MediaChapter.normalized(request.chapters, duration: request.item.runtime)
        controls.infoCard.chapters = provided.isEmpty
            ? MediaChapter.normalized(engine.chapters, duration: engine.duration)
            : provided
    }

    private func applyEngineProbedSourceFacts(_ facts: EngineProbedSourceFacts) {
        recordPlayedStreamFacts(facts)
        let previous = effectiveDynamicRange
        effectiveDynamicRange = effectiveDynamicRange.applyingEngineProbe(facts)
        if previous != effectiveDynamicRange, let onDemandVeil, !onDemandVeil.isExiting {
            onDemandVeil.reconcile(from: previous, to: effectiveDynamicRange,
                                   inheritedPreservedRange: inheritedPreservedDynamicRange)
        }
        let isHDR = effectiveDynamicRange.bestAvailable?.isHDR ?? false
        liveSubtitles.isHDR = isHDR
        controls.subtitlesRenderHDR = isHDR
        HandoffDiagnostics.emit(
            "range AUTHORITATIVE value=\(effectiveDynamicRange.authoritativeRange?.rawValue ?? "unknown") "
                + "generation=\(dynamicRangeLoadGeneration) subtitlesHDR=\(isHDR)"
        )
        diagnosticsToken = UUID()
    }

    private func recordPlayedStreamFacts(_ facts: EngineProbedSourceFacts) {
        guard let recorder = provider as? any PlayedStreamFactsRecording,
              let request, !request.isTranscoding,
              !request.item.isTrailer, !request.item.isExtra, !request.suppressOrdinaryWatchReporting,
              request.item.kind == .movie || request.item.kind == .episode,
              let played = PlayedStreamFacts(engine: facts, audioTracks: engine.audioTracks),
              recordedPlayedStreamFacts?.itemID != request.item.id
                || recordedPlayedStreamFacts?.facts != played else { return }
        let itemID = request.item.id
        recordedPlayedStreamFacts = (itemID, played)
        Task(priority: .utility) { await recorder.recordPlayedStreamFacts(played, itemID: itemID) }
    }

    /// Natural completion consults autoplay independently of Up Next card visibility.
    private func handlePlaybackEnded() {
        PlaybackTrace.note("handlePlaybackEnded curr=\(String(format: "%.2f", engine.currentTime)) furthest=\(String(format: "%.2f", engine.furthestObservedPosition)) dur=\(String(format: "%.2f", engine.duration)) hasNext=\(nextEpisode != nil) autoPlay=\(playbackSettings.autoPlayNextEpisode) isSeeking=\(controls.isSeeking) isScrubbing=\(controls.isScrubbing) intendsPlayback=\(intendsPlayback)")
        didReachNaturalEnd = true
        endTemporarySpeedBoost()
        nowPlaying?.end()
        if isCinemaPreview {
            cinemaSession?.ended(self)
            return
        }
        guard pendingNextEpisode == nil, pendingContinueWatching == nil, pendingPlaylistSelection == nil else { return }
        if request?.usesUnidentifiedDiscTimeline == true {
            shouldDismiss = true
            return
        }
        if let playlistContext {
            guard playbackSettings.autoPlayNextPlaylistItem,
                  playlistContext.currentIndex + 1 < playlistContext.totalCount else {
                shouldDismiss = true
                return
            }
            playlistAdvanceTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.playPlaylistItem(at: playlistContext.currentIndex + 1)
            }
            return
        }
        if let next = nextEpisode, playbackSettings.autoPlayNextEpisode {
            pendingNextEpisode = next
        } else {
            shouldDismiss = true
        }
    }

    public func playPlaylistItem(at index: Int) async {
        guard let playlistContext, !didStop else { return }
        do {
            guard let item = try await playlistContext.item(at: index) else {
                if didReachNaturalEnd { shouldDismiss = true }
                return
            }
            guard !Task.isCancelled, !didStop, pendingPlaylistSelection == nil, pendingNextEpisode == nil,
                  pendingContinueWatching == nil else { return }
            pendingPlaylistSelection = PlaylistSelection(index: index, item: item)
        } catch is CancellationError {
            return
        } catch {
            PlozzLog.playback.error("Unable to load a playlist item.")
            if didReachNaturalEnd { shouldDismiss = true }
        }
    }

    public func playEpisode(_ episode: MediaItem) {
        guard !didStop, pendingNextEpisode == nil, pendingContinueWatching == nil, pendingPlaylistSelection == nil else { return }
        pendingNextEpisode = episode
    }

    private func resolveNeighbors() async {
        guard let neighborResolver else { return }
        let (prev, next) = await neighborResolver()
        guard !didStop else { return }
        previousEpisode = prev?.opensExternalSource == true ? nil : prev
        nextEpisode = next?.opensExternalSource == true ? nil : next
        controls.infoCard.hasPreviousEpisode = previousEpisode != nil
        controls.infoCard.hasNextEpisode = nextEpisode != nil
        nowPlaying?.refresh()
        if request?.usesUnidentifiedDiscTimeline == true {
            controls.infoCard.hasPreviousEpisode = false
            controls.infoCard.hasNextEpisode = false
            return
        }
        if playlistContext == nil { nextEpisodeCoordinator.updateUpNextCard(for: nextEpisode) }
        if nextEpisode != nil, playlistContext == nil {
            if provider.kind.playbackInfoIsIdempotent {
                nextEpisodeCoordinator.startNextEpisodePrefetch(trigger: "eager")
            } else {
                // A seek or progress tick may have opened the window before
                // neighbor resolution finished.
                nextEpisodeCoordinator.maybeStartWindowedNextPrefetch(
                    trigger: "neighbor-windowed")
            }
        }
    }

    // MARK: - Next-episode hand-off (forwarders to NextEpisodeCoordinator)

    /// Consume synchronously before stop can release the session. A missing or mismatched item
    /// requires normal resolution.
    public func consumePrefetchedNext(matching itemID: String) -> PrefetchedPlayback? {
        nextEpisodeCoordinator.consumePrefetchedNext(matching: itemID)
    }

    public func prepareEpisodeHandoff(to episode: MediaItem) async -> PrefetchedPlayback? {
        guard !didStop, !Task.isCancelled else { return nil }
        let prepared = await nextEpisodeCoordinator.prepareHandoff(to: episode)
        guard !didStop, !Task.isCancelled else {
            if let prepared { await nextEpisodeCoordinator.releaseSession(prepared.request) }
            return nil
        }
        return prepared
    }

    /// A dismissed handoff must release the unadopted session and clear any display mode
    /// retained by the outgoing player.
    public func discardEpisodeHandoff(_ prepared: PrefetchedPlayback?) async {
        if didStop { engine.stop() }
        if let prepared { await nextEpisodeCoordinator.releaseSession(prepared.request) }
    }

    public func shouldPreserveDisplayMode(forNext next: PrefetchedPlayback?) -> Bool {
        nextEpisodeCoordinator.shouldPreserveDisplayMode(forNext: next)
    }

    public func expectsUnchangedDisplayMode(forNext next: PrefetchedPlayback?) -> Bool {
        nextEpisodeCoordinator.expectsUnchangedDisplayMode(forNext: next)
    }

    public func playNextEpisode() {
        guard let next = nextEpisode else { return }
        playEpisode(next)
    }

    public func selectUpNextCard() {
        guard let info = controls.upNextCard.info, !controls.upNextCard.dismissed,
              !didStop, !shouldDismiss, pendingNextEpisode == nil, pendingContinueWatching == nil,
              pendingPlaylistSelection == nil else { return }
        if let playlistContext {
            guard let index = info.playlistIndex, index == playlistContext.currentIndex + 1,
                  playlistContext.items[index] == info.item else { return }
            pendingPlaylistSelection = .init(index: index, item: info.item)
        } else {
            playEpisode(info.item)
        }
        controls.upNextCard.disposition = .advancing
    }

    public func dismissUpNextCard() {
        controls.upNextCard.dismissed = true
    }

    /// Cancelling version choice can restore the offer only while the outgoing video is still
    /// playing or paused.
    public func restoreUpNextAfterCancelledChoice() -> Bool {
        guard !didStop, !didReachNaturalEnd, pendingNextEpisode != nil || pendingPlaylistSelection != nil,
              controls.upNextCard.disposition == .advancing else { return false }
        pendingNextEpisode = nil
        pendingPlaylistSelection = nil
        controls.upNextCard.disposition = .manualRetry
        return true
    }

    /// Keep show IDs in the Series namespace. Trackers such as Simkl need them to match
    /// episodes without confusing episode and series IDs.
    private func enrichSeriesIDs() async {
        if let seriesIDResolver, var current = request,
           let raw = await seriesIDResolver(), !raw.isEmpty {
            guard !didStop, let latest = request,
                  latest.item.id == current.item.id,
                  latest.item.sourceAccountID == current.item.sourceAccountID,
                  latest.playSessionID == current.playSessionID else { return }
            current = latest
            let map: [(ProviderIDNamespace, String)] = [
                (.imdb, "SeriesImdb"), (.tmdb, "SeriesTmdb"), (.tvdb, "SeriesTvdb"),
                (.myAnimeList, "SeriesMal"), (.aniList, "SeriesAniList"),
                (.aniDB, "SeriesAniDB")
            ]
            var merged = current.item.providerIDs
            for (namespace, key) in map {
                guard let value = raw.providerID(namespace) else { continue }
                if merged[key] == nil { merged[key] = value }
            }
            current.item.providerIDs = merged
            request = current
        }
        reconcileSeriesMemoryAcrossServers()
    }

    // MARK: - Engine selection / swapping

    /// Give SwiftUI one main-loop turn to attach the replacement surface before engine load.
    private static func yieldToRunLoop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    public func load() async {
        if let task = prefetchTask {
            prefetchTask = nil
            await task.value
            return
        }
        await startPlayback(forceTranscode: false, resumeOverride: nil)
    }

    /// A transcode retry bypasses direct play and resumes at the failure position rather than a
    /// stale provider checkpoint.
    private func startPlayback(forceTranscode: Bool, resumeOverride: TimeInterval?) async {
        controls.audioSyncAdjustment.cancel()
        beginDiagnosticAttempt()
        let attempt = diagnosticAttempt
        diagnosticFacts = .init(
            provider: provider.kind, streamingOptions: streamingOptions ?? .init(quality: .original)
        )
        recordPlayback(.requested)
        let streamingGeneration = streamingLoadGeneration
        streamingQuality.error = nil
        streamingQuality.failureReport = nil
        streamingQuality.preparation = .requesting
        phase = .loading
        controls.infoCard.chapters = []
        stopSongWatch()  // a new item starts without the last song
        let bringUpStart = Date()
        bringUpStartedAt = bringUpStart
        HandoffDiagnostics.emit(
            "bringup START item=\(itemID) provider=\(provider.kind.rawValue) "
                + "transcode=\(forceTranscode)"
        )
        do {
            let resolved: PrefetchedPlayback
            if let adopted = adoptedResolved,
               adopted.request.streamURL?.isFileURL != true,
               let offlineItem,
               await offlinePlaybackResolver?.localPlaybackURL(
                   for: offlineItem, versionID: mediaSourceID
               ) != nil {
                adoptedResolved = nil
                await nextEpisodeCoordinator.releaseSession(adopted.request)
            }
            if let adopted = adoptedResolved {
                let negotiated = adopted.request.streamingOptions
                let changedAudio = negotiated != nil && adopted.request.item.kind == .episode
                    && negotiated?.rememberedSeriesAudio != seriesMemory.rememberedSeriesAudio(for: adopted.request.item)
                if changedAudio || !Self.streamingSelectionMatches(streamingOptions, negotiated) {
                    adoptedResolved = nil
                    await nextEpisodeCoordinator.releaseSession(adopted.request)
                }
            }
            let reusedPrefetch: Bool
            if !forceTranscode, let adopted = adoptedResolved, adopted.itemID == itemID {
                adoptedResolved = nil
                resolved = adopted
                reusedPrefetch = true
                HandoffDiagnostics.emit("bringup ADOPTED prefetch item=\(itemID) engine=\(resolved.engineKind.rawValue) (skipped network resolve)")
                PlozzLog.playback.info("Adopted prefetched playback; skipping playbackInfo resolve")
            } else {
                reusedPrefetch = false
                let resolveStart = Date()
                resolved = try await resolveAndRoute(
                    itemID: itemID, mediaSourceID: mediaSourceID, forceTranscode: forceTranscode,
                    startPosition: resumeOverride ?? startPositionOverride.map {
                        isCinemaPreview ? $0 : playbackSettings.resumeRewindInterval.applied(to: $0)
                    }, attempt: attempt)
                HandoffDiagnostics.emit("bringup RESOLVED on-demand item=\(itemID) engine=\(resolved.engineKind.rawValue) playbackInfo=\(HandoffDiagnostics.ms(resolveStart)) provider=\(provider.kind.rawValue) transcode=\(forceTranscode)")
            }
            // A cancelled or superseded resolution may already own a session. Do not
            // start its engine or treat dismissal as failure.
            if let sessionID = resolved.request.streamingSessionID { diagnosticServerAttempts[sessionID] = attempt }
            if Task.isCancelled || didStop || streamingGeneration != streamingLoadGeneration {
                await releaseStreamingSession(resolved.request, reason: .superseded)
                throw CancellationError()
            }

            var request = resolved.request
            if isCinemaPreview {
                request.configureCinemaPreview(isTrailer: cinemaSession?.current?.isTrailer == true,
                                               startPosition: resumeOverride ?? startPositionOverride ?? 0)
            }
            if let history = provider.trackerWatchHistory, history.enabled, !request.suppressOrdinaryWatchReporting {
                request.item = history.project(request.item)
                request.startPosition = request.item.resumePosition ?? 0
            }
            if reusedPrefetch, request.item.kind == .episode,
               request.rememberedSeriesAudio != seriesMemory.rememberedSeriesAudio(for: request.item) {
                let originalLanguage = request.streamURL?.isFileURL == true
                    ? ContentClassifier.originalAudioLanguage(for: request.item)
                    : await resolvedOriginalAudioLanguage(for: request.item)
                request.preferredAudioLanguages = preferredAudioLanguages(
                    for: request.item, originalLanguage: originalLanguage)
                resolveAudioTrack(in: &request)
            }
            if case .networkDisc = request.playbackSource {
                request.discPlayback = discEntryOverride ?? playbackSettings.discPlayback
            } else {
                request.discPlayback = discEntryOverride ?? .playVideo
            }
            request.discRegionOverride = discRegionOverride
            if let selection = discVideoSelection {
                guard request.playbackSource == selection.source else {
                    await releaseStreamingSession(request, reason: .superseded)
                    throw AppError.unknown("The disc source changed. Open disc videos again.")
                }
                request.discPlayback = .playVideo
                request.discPlaylistOverride = selection.playlist
                request.startPosition = 0
                request.chapters = []
                request.scrubPreview = nil
                request.scrubStillSource = nil
                request.audioTracks = []
                request.subtitleTracks = []
                request.preferredAudioTrackID = nil
                request.burnedInSubtitleTrackID = nil
                request.sourceMetadata = nil
                request.item.runtime = nil
            }
            if request.usesUnidentifiedDiscTimeline { request.suppressOrdinaryWatchReporting = true }
            if request.suppressOrdinaryWatchReporting { suppressesShellProgress = true }
            if let playback = directSubtitlePlayback(for: request) {
                do {
                    let tracks = try await OpenSubtitlesFiles.shared.cachedTracks(scope: playback.scope)
                    var used = Set(request.subtitleTracks.map(\.id))
                    var id = 1_000_000
                    for var track in tracks {
                        while used.contains(id) { id += 1 }
                        track.id = id
                        used.insert(id)
                        request.subtitleTracks.append(track)
                    }
                } catch {
                    PlozzLog.playback.error("Could not read the local subtitle cache")
                }
                guard !Task.isCancelled, !didStop, streamingGeneration == streamingLoadGeneration else {
                    await releaseStreamingSession(request, reason: .superseded)
                    return
                }
            }
            self.request = request
            if request.usesUnidentifiedDiscTimeline {
                nextEpisodeCoordinator.cancelPrefetch()
                controls.upNextCard.dismissed = true
                controls.infoCard.hasPreviousEpisode = false
                controls.infoCard.hasNextEpisode = false
                guard case .networkDisc = request.playbackSource else {
                    await releaseStreamingSession(request, reason: .superseded)
                    throw AppError.unknown("This source does not provide access to disc menus.")
                }
            }
            diagnosticFacts = .init(
                provider: provider.kind, engine: resolved.engineKind, request: request,
                streamingOptions: streamingOptions ?? .init(quality: .original)
            )
            recordPlayback(.resolved)
            progressReporter.beginSession()
            HandoffDiagnostics.emit(
                "session OWNED vm=\(instanceID) provider=\(provider.kind.rawValue)"
                    + " item=\(HandoffDiagnostics.correlationID(request.item.id))"
                    + " session=\(HandoffDiagnostics.correlationID(request.playSessionID))"
                    + " encoding=\(HandoffDiagnostics.correlationID(request.streamingSessionID)) generation=\(streamingGeneration)"
            )
            streamingQuality.sourceWasHDR = SourceDynamicRange.providerHint(from: request.sourceMetadata)?.isHDR == true
            if let options = request.streamingOptions {
                HandoffDiagnostics.emit(
                    "streaming RESOLVED preference=\(streamingOptions?.codec.rawValue ?? "none") "
                        + "attempt=\(options.codec.rawValue) negotiated=\(request.negotiatedStreamingVideoCodec?.rawValue ?? "unknown") "
                        + "quality=\(options.quality.diagnosticName)"
                )
            }
            streamingQuality.preparation = .opening
            if streamingOptions != nil, case let .authenticatedHTTP(locator) = request.playbackSource {
                streamingMediaSourceID = locator.mediaSourceID
            }
            configureControls(for: request)

            // Reconcile series memory even without a resolver: the item may already
            // contain the required series IDs.
            if !isCinemaPreview, request.item.kind == .episode && !request.usesUnidentifiedDiscTimeline {
                enrichTask = Task { @MainActor [weak self] in await self?.enrichSeriesIDs() }
            }

            // Apply resume rewind once to a genuine resume, never to Start Over or a
            // retry. Retries must keep the failure position.
            let startPosition: TimeInterval
            if request.discPlayback == .openMenu {
                startPosition = 0
            } else if request.discPlaylistOverride != nil {
                startPosition = resumeOverride ?? 0
            } else if let resumeOverride {
                startPosition = resumeOverride
            } else {
                let base = startPositionOverride ?? request.startPosition
                startPosition = isCinemaPreview ? base : playbackSettings.resumeRewindInterval.applied(to: base)
            }

            try Task.checkCancellation()
            await playResolved(request, engineKind: resolved.engineKind, startPosition: startPosition)
        } catch is CancellationError {
            return
        } catch let error as StreamingQualityError {
            guard !didStop, streamingGeneration == streamingLoadGeneration else { return }
            PlozzLog.playback.error("Playback negotiation failed: \(error.diagnosticCode ?? "serverRefusal")")
            streamingQuality.error = error
            capturePlaybackFailure(stage: .preparation)
            nextEpisodeCoordinator.clearFirstFrameWait()
            phase = .failed(.invalidResponse)
        } catch let error as AppError {
            guard !Task.isCancelled, !didStop, streamingGeneration == streamingLoadGeneration else { return }
            streamingQuality.error = Self.streamingFailure(error, streamWasSupplied: false)
            capturePlaybackFailure(stage: .preparation)
            HandoffDiagnostics.emit(
                "bringup FAILED item=\(itemID) provider=\(provider.kind.rawValue) "
                    + "error=\(HandoffDiagnostics.errorCode(error))"
            )
            nextEpisodeCoordinator.clearFirstFrameWait()
            phase = .failed(error)
        } catch {
            guard !Task.isCancelled, !didStop, streamingGeneration == streamingLoadGeneration else { return }
            HandoffDiagnostics.emit(
                "bringup FAILED item=\(itemID) provider=\(provider.kind.rawValue) "
                    + "error=nonAppError"
            )
            nextEpisodeCoordinator.clearFirstFrameWait()
            streamingQuality.error = .negotiationFailed
            capturePlaybackFailure(stage: .preparation)
            phase = .failed(.unknown(""))
        }
    }

    private func resolveAndRoute(
        itemID: String,
        mediaSourceID: String?,
        forceTranscode: Bool,
        startPosition: TimeInterval? = nil,
        offlineCandidate: MediaItem? = nil,
        attempt: UUID = UUID()
    ) async throws -> PrefetchedPlayback {
        let streamingGeneration = streamingLoadGeneration
        let opened = (offlineCandidate ?? self.offlineItem).flatMap {
            Self.shouldUseOfflineFastPath(offlineItem: $0, requestedItemID: itemID) ? $0 : nil
        }
        if let opened,
           let local = await offlinePlaybackResolver?
               .localPlaybackAsset(for: opened, versionID: mediaSourceID) {
            var offlineItem = opened
            if let history = provider.trackerWatchHistory, history.enabled {
                offlineItem.runtime = local.duration
                offlineItem = history.project(offlineItem)
            }
            var request = PlaybackRequest(
                item: offlineItem,
                streamURL: local.fileURL,
                startPosition: offlineItem.resumePosition ?? 0,
                sourceProvider: provider.kind,
                sourceFileName: local.fileURL.lastPathComponent
            )
            request.subtitleTracks = local.subtitleTracks
            request.audioSourceID = "download:" + local.fileURL.path
            if let metadata = local.metadata {
                request.sourceMetadata = metadata
                request.item.mediaInfo = metadata
            }
            // Keep downloaded playback network-free. Use locally inferred original
            // language or fall back to the other track preferences.
            let originalLanguage =
                ContentClassifier.originalAudioLanguage(for: offlineItem)
            request.preferredAudioLanguages =
                preferredAudioLanguages(
                    for: offlineItem,
                    originalLanguage: originalLanguage
                )
            resolveAudioTrack(in: &request)
            let kind = routeEngine(for: request)
            return PrefetchedPlayback(
                itemID: itemID,
                request: request,
                engineKind: kind
            )
        }
        let source = itemID == self.itemID
            ? (streamingMediaSourceID ?? request?.item.selectedVersionID ?? mediaSourceID) : mediaSourceID
        let candidate = offlineCandidate ?? initialPlaybackItem
        let automatic = !forceTranscode && !isCinemaPreview && candidate?.id == itemID
            && (itemID != self.itemID || (streamingMediaSourceID == nil && request == nil))
        let request = try await AutomaticPlaybackRecovery.resolve(
            item: automatic ? candidate : nil, sourceID: source, mode: playbackSettings.versionSelectionMode,
            provider: provider, profileID: subtitleProfileID, capabilities: capabilities,
            isCurrent: { !self.didStop && self.streamingLoadGeneration == streamingGeneration }
        ) { source in
            try await self.negotiatePlayback(
                itemID: itemID, source: source, forceTranscode: forceTranscode,
                startPosition: startPosition, offlineCandidate: offlineCandidate, streamingGeneration: streamingGeneration
            )
        }
        return try await finishResolution(
            request, itemID: itemID, mediaSourceID: request.item.selectedVersionID ?? mediaSourceID,
            opened: opened, attempt: attempt
        )
    }

    private func negotiatePlayback(
        itemID: String, source: String?, forceTranscode: Bool, startPosition: TimeInterval?,
        offlineCandidate: MediaItem?, streamingGeneration: Int
    ) async throws -> PlaybackRequest {
        let request: PlaybackRequest
        if var options = itemID == self.itemID ? streamingOptions : streamingQuality.options,
           let provider = provider as? any StreamingQualityProviding {
            try options.quality.validate()
            options.hearingImpairedPreference = behavior.hearingImpairedPreference
            options.subtitleMode = behavior.subtitleMode
            options.subtitleLanguage = behavior.resolvedPreferredLanguage
            options.startPosition = itemID == self.itemID ? startPosition : 0
            options.isCinemaPreview = isCinemaPreview
            options.promotionalAssetID = cinemaSession?.current?.promotionalAssetID
            if itemID == self.itemID, let retry = streamingQuality.fallbackCodec { options.codec = retry }
            let preferenceItem: MediaItem?
            if let known = offlineCandidate ?? initialPlaybackItem, known.id == itemID {
                preferenceItem = known
            } else if seriesMemory.store != nil {
                preferenceItem = try await provider.item(id: itemID)
            } else {
                preferenceItem = nil
            }
            if let item = preferenceItem {
                let languages = preferredAudioLanguages(
                    for: item, originalLanguage: await resolvedOriginalAudioLanguage(for: item)
                )
                seriesMemory.configureAudio(in: &options, for: item, languages: languages)
                SubtitleStartupSelection(remembered: rememberedSubtitle(for: item),
                                         rule: effectiveSubtitleRule(for: item), behavior: behavior).configure(&options)
            }
            if let snapshot = streamingTrackSnapshot, itemID == self.itemID {
                options.audioTrack = snapshot.audio
                snapshot.configureSubtitles(in: &options)
            }
            do {
                request = try await provider.playbackInfo(
                    for: itemID, mediaSourceID: source, forceTranscode: forceTranscode, streaming: options
                )
            } catch {
                let supportsHEVC = capabilities.supportsHEVC && streamingQualitySupport.codecs.contains(.preferHEVC)
                let declinedHEVCAttempt: Bool
                switch error as? StreamingQualityError {
                case .serverHTTP(400) where provider.kind == .plex && options.codec == .automatic:
                    // Some Plex servers reject the combined codec offer but
                    // accept H.264 alone.
                    declinedHEVCAttempt = supportsHEVC
                case .plexDecision, .serverHTTP(400), .serverHTTP(415), .serverHTTP(422):
                    declinedHEVCAttempt = options.codec == .preferHEVC
                default:
                    declinedHEVCAttempt = false
                }
                let canRetry = (error as? StreamingQualityError)?.allowsCodecFallback == true
                    || (error as? AppError) == .invalidResponse || declinedHEVCAttempt
                guard canRetry, !Task.isCancelled,
                      let retry = StreamingCodecRetryPolicy.next(
                        preference: options.codec, selectedCodec: nil,
                        supportsHEVC: supportsHEVC,
                        alreadyRetried: itemID == self.itemID && streamingQuality.fallbackCodec != nil
                      ) else { throw error }
                options.codec = retry
                if itemID == self.itemID, streamingGeneration == streamingLoadGeneration {
                    streamingQuality.fallbackCodec = retry
                }
                PlozzLog.playback.info("Server rejected the preferred rendition; retrying H.264 within the same quality limit.")
                request = try await provider.playbackInfo(
                    for: itemID, mediaSourceID: source, forceTranscode: forceTranscode, streaming: options
                )
            }
        } else {
            request = try await provider.playbackInfo(
                for: itemID, mediaSourceID: source, forceTranscode: forceTranscode)
        }
        return request
    }

    private func finishResolution(
        _ resolved: PlaybackRequest, itemID: String, mediaSourceID: String?, opened: MediaItem?, attempt: UUID
    ) async throws -> PrefetchedPlayback {
        var request = resolved
        if let sessionID = request.streamingSessionID { diagnosticServerAttempts[sessionID] = attempt }
        if Task.isCancelled {
            if isCinemaPreview || (request.streamingSessionID != nil && provider is any StreamingQualityProviding) {
                await releaseStreamingSession(request, reason: .superseded)
            } else {
                await nextEpisodeCoordinator.releaseSession(request)
            }
            throw CancellationError()
        }
        // Match downloads using the viewer's explicit file selection. Provider catalog
        // metadata may omit that transient choice.
        let lookupItem = opened.flatMap { $0.explicitVersionSelection ? $0 : nil } ?? request.item
        let local = await offlinePlaybackResolver?
            .localPlaybackAsset(for: lookupItem, versionID: mediaSourceID)
        if local != nil {
            await releaseStreamingSession(request, reason: .offlineSelection)
        }
        request = Self.applyingOfflineRewrite(to: request, localURL: local?.fileURL)
        if let local {
            if let history = provider.trackerWatchHistory, history.enabled {
                request.item.runtime = local.duration
                request.item = history.project(request.item)
                request.startPosition = request.item.resumePosition ?? 0
            }
            request.subtitleTracks = local.subtitleTracks
            if let metadata = local.metadata {
                request.sourceMetadata = metadata
                request.item.mediaInfo = metadata
            }
        }
        // Set audio preferences before engine load so adopted requests and retries inherit
        // them. Leave subtitle selection to the overlay.
        let originalLanguage = await resolvedOriginalAudioLanguage(
            for: request.item
        )
        request.preferredAudioLanguages = preferredAudioLanguages(
            for: request.item,
            originalLanguage: originalLanguage
        )
        resolveAudioTrack(in: &request)
        traceAudioLanguageDecision(
            request,
            originalLanguage: originalLanguage
        )
        let kind = routeEngine(for: request)
        return PrefetchedPlayback(itemID: itemID, request: request, engineKind: kind)
    }

    static func shouldUseOfflineFastPath(
        offlineItem: MediaItem,
        requestedItemID: String
    ) -> Bool {
        offlineItem.id == requestedItemID
    }

    /// A completed download replaces network sources with direct file playback. Preserve item,
    /// tracks, start position and engine-routing metadata.
    nonisolated static func applyingOfflineRewrite(
        to request: PlaybackRequest,
        localURL: URL?
    ) -> PlaybackRequest {
        guard let localURL else { return request }
        var rewritten = request
        rewritten.streamURL = localURL
        rewritten.audioSourceID = "download:" + localURL.path
        rewritten.playbackSource = nil
        rewritten.originalFileSource = nil
        rewritten.scrubStillSource = nil
        rewritten.externalAudioURL = nil
        rewritten.localRemuxSource = nil
        rewritten.streamingOptions = nil
        rewritten.streamingSessionID = nil
        rewritten.negotiatedStreamingVideoCodec = nil
        rewritten.burnedInSubtitleTrackID = nil
        rewritten.serverDecision = nil
        rewritten.isManifestStream = false
        rewritten.isTranscoding = false
        rewritten.deliveryMode = .directPlay
        return rewritten
    }

    static func streamingSelectionMatches(_ requested: StreamingPlaybackOptions?, _ resolved: StreamingPlaybackOptions?) -> Bool {
        switch (requested, resolved) {
        case (nil, nil): true
        case let (requested?, resolved?): requested.matchesSelection(resolved)
        default: false
        }
    }

    /// Replace only the rendition, preserving title, account, selected file and playback
    /// intent.
    public func changeStreamingOptions(_ options: StreamingPlaybackOptions) {
        guard streamingQualityAvailable, !didStop else { return }
        let failed: Bool
        if case .failed = phase { failed = true } else { failed = false }
        streamingQuality.forceTranscodingSelected = options.forceTranscoding
        guard streamingQuality.recoveringOriginal || streamingOptions?.matchesSelection(options) != true || failed else { return }
        streamingQuality.recoveringOriginal = false
        streamingQuality.options = options
        streamingQuality.fallbackCodec = nil
        restartStreamingRendition()
    }

    public func retryPlayback() {
        guard !didStop, case .failed = phase else { return }
        streamingQuality.fallbackCodec = nil
        engineHandoff.resetFallbackState()
        restartStreamingRendition()
    }

    private func restartStreamingRendition(
        tracks: SubtitleTrackController.StreamSnapshot? = nil,
        forceTranscode: Bool = false,
        resumeOverride: TimeInterval? = nil,
        replacesTimeline: Bool = false,
        origin: String = #function
    ) {
        endTemporarySpeedBoost()
        recordPlayback(.renditionRestart)
        HandoffDiagnostics.emit(
            "session RESTART vm=\(instanceID) origin=\(origin)"
                + " session=\(HandoffDiagnostics.correlationID(request?.playSessionID)) generation=\(streamingLoadGeneration)"
        )
        streamingLoadGeneration += 1
        dynamicRangeLoadGeneration &+= 1
        let generation = streamingLoadGeneration
        let maintenance = streamingSessionMaintenance.cancel()
        let previous = streamingSwitchTask
        previous?.cancel()
        let initialLoad = streamingInitialLoad
        initialLoad?.cancel()
        if phase == .ready {
            streamingResumePosition = max(0, controls.pendingSeekTarget ?? currentResumePosition())
            streamingTrackSnapshot = replacesTimeline ? nil : tracks ?? subtitleController.streamSnapshot()
        }
        let position = resumeOverride ?? streamingResumePosition ?? (request == nil ? nil : startPositionOverride ?? controls.currentSeconds)
        streamingResumePosition = position
        let outgoing = request
        let outgoingReport = progressReporter.finishSession(
            position: replacesTimeline ? currentResumePosition() : position ?? controls.currentSeconds,
            duration: progressReporter.knownPlaybackDuration(), scrobble: false
        )
        request = nil
        streamingQuality.currentStream = .init()
        controls.infoCard.badges = []
        phase = .loading
        engineHandoff.cancelWatchdogAndRecovery()
        nextEpisodeCoordinator.cancelPrefetch()
        progressReporter.cancel()
        seekCoordinator.cancelAll()
        subtitleOverlay.cancelAll()
        stopSongWatch()
        engine.stop()
        streamingSwitchTask = Task { @MainActor [self] in
            await maintenance?.value
            await previous?.value
            await initialLoad?.value
            await self.engine.drainTransport()
            if let outgoing {
                HandoffDiagnostics.emit(
                    "session STOP_INTENT origin=rendition-restart vm=\(self.instanceID)"
                        + " session=\(HandoffDiagnostics.correlationID(outgoing.playSessionID)) generation=\(generation)"
                )
                await outgoingReport?.value
                await self.releaseStreamingSession(outgoing, reason: .replacement)
            }
            await self.nextEpisodeCoordinator.releaseOrphanedPrefetchIfNeeded()
            guard !Task.isCancelled, !self.didStop, generation == self.streamingLoadGeneration else { return }
            // A codec retry must re-encode rather than copy the same bitstream that
            // just failed.
            await self.startPlayback(
                forceTranscode: forceTranscode || self.streamingQuality.fallbackCodec != nil, resumeOverride: position
            )
        }
    }

    private func retryRefusedPlexPartIfNeeded(_ failure: StreamingPlaybackFailure?) -> Bool {
        guard !didStop, !Task.isCancelled, !engineHandoff.isAwaitingMediaServicesRecovery,
              failure?.kind == .server, failure?.httpStatus == 500,
              failure?.engineFailure == .sourceRefused, failure?.providerReason == nil,
              diagnosticFirstFrameAttempt != diagnosticAttempt, !engine.hasPresentedVideoFrame,
              provider is any StreamingQualityProviding, provider.kind == .plex, provider.connectionLocality != .local,
              let request, !request.isTranscoding, request.externalAudioURL == nil,
              [.movie, .episode].contains(request.item.kind), !request.usesUnidentifiedDiscTimeline,
              case .authenticatedHTTP(let locator) = request.playbackSource,
              locator.provider == .plex, locator.deliveryMode == .directFile, locator.purpose == .mediaStream,
              let sourceID = locator.mediaSourceID, engineHandoff.takeServerTranscodeFallback() else { return false }
        // Plex relay can deny original bytes but serve HLS for the same part. A decoder
        // swap would just reopen the denied file.
        streamingMediaSourceID = sourceID
        if streamingQuality.options == nil { streamingQuality.options = .init(quality: .original) }
        recordPlayback(.compatibilityRetry)
        let resume = max(engine.currentTime, engine.furthestObservedPosition)
        restartStreamingRendition(forceTranscode: true, resumeOverride: resume)
        return true
    }

    private func retryStreamingCodecIfNeeded(failure: StreamingPlaybackFailure? = nil) -> Bool {
        guard let request, request.isTranscoding, !didStop else { return false }
        let options: StreamingPlaybackOptions
        if let selected = streamingOptions {
            options = selected
        } else {
            // TV can receive server HLS without a quality selection. Enter managed
            // conversion for recovery, not the initial resolve.
            guard provider is any StreamingQualityProviding, request.isManifestStream,
                  [.movie, .episode].contains(request.item.kind) else { return false }
            options = .init(quality: .original)
        }
        guard let retry = StreamingCodecRetryPolicy.next(
                preference: options.codec,
                selectedCodec: engine.streamingOutputVideoCodec ?? request.negotiatedStreamingVideoCodec
                    ?? (failure?.kind == .hdrConversion ? .h264 : nil),
                supportsHEVC: capabilities.supportsHEVC && streamingQualitySupport.codecs.contains(.preferHEVC),
                alreadyRetried: streamingQuality.fallbackCodec != nil
              ) else { return false }
        streamingMediaSourceID = currentMediaSourceID
        if streamingQuality.options == nil { streamingQuality.options = options }
        streamingQuality.fallbackCodec = retry
        recordPlayback(.codecRetry)
        HandoffDiagnostics.emit("streaming CODEC_RETRY requested=\(retry.rawValue) quality=\(options.quality.diagnosticName)")
        restartStreamingRendition()
        return true
    }

    private func releaseStreamingSession(
        _ request: PlaybackRequest, reason: PlaybackDiagnosticJournal.StopReason, origin: String = #function
    ) async {
        guard let sessionID = request.streamingSessionID,
              let provider = provider as? any StreamingQualityProviding else { return }
        await streamingSessionMaintenance.cancel(sessionID: sessionID)?.value
        if let cleanup = streamingSessionCleanups[sessionID] {
            HandoffDiagnostics.emit("session RELEASE_JOIN vm=\(instanceID) origin=\(origin) session=\(HandoffDiagnostics.correlationID(sessionID))")
            await cleanup.value
            return
        }
        let attempt = diagnosticServerAttempts.removeValue(forKey: sessionID) ?? diagnosticAttempt
        let facts = PlaybackDiagnosticJournal.Facts(provider: provider.kind, request: request)
        diagnosticJournal.record(
            .releaseStarted, session: diagnosticSession, attempt: attempt, facts: facts, stopReason: reason
        )
        HandoffDiagnostics.emit("session RELEASE_INTENT vm=\(instanceID) origin=\(origin) session=\(HandoffDiagnostics.correlationID(sessionID))")
        let cleanup = Task { await provider.releaseStreamingSession(request) }
        streamingSessionCleanups[sessionID] = cleanup
        await cleanup.value
        diagnosticJournal.record(
            .releaseFinished, session: diagnosticSession, attempt: attempt, facts: facts, stopReason: reason
        )
    }

    private func restoreStreamingTracks() {
        guard let snapshot = streamingTrackSnapshot, phase == .ready else { return }
        if subtitleController.restoreStreamSnapshot(snapshot) { streamingTrackSnapshot = nil }
    }

    private func routeEngine(for request: PlaybackRequest) -> PlaybackEngineKind {
        EngineSelection.route(
            request: request,
            plozzigenAvailable: engineFactory.plozzigenAvailable
        )
    }

    private func preferredAudioLanguages(
        for item: MediaItem,
        originalLanguage: String?
    ) -> [String] {
        seriesMemory.preferredAudioLanguages(for: item, policy: audioPolicy, originalLanguage: originalLanguage)
    }

    /// Avoid fetching original language when remembered, explicit or device preferences already
    /// outrank it.
    private func resolvedOriginalAudioLanguage(
        for item: MediaItem
    ) async -> String? {
        await seriesMemory.resolvedOriginalAudioLanguage(for: item, policy: audioPolicy)
    }

    private func traceAudioLanguageDecision(
        _ request: PlaybackRequest,
        originalLanguage: String?
    ) {
        let item = request.item
        let preference = effectiveAudioPreference(for: item)
        let remembered = rememberedAudioLanguage(for: item) ?? "-"
        let original = originalLanguage ?? "-"
        let preferred = request.preferredAudioLanguages.isEmpty
            ? "-"
            : request.preferredAudioLanguages.joined(separator: ",")
        let tracks = request.audioTracks.map { track in
            let language = track.language ?? "-"
            let marker = track.isDefault ? "default" : "other"
            return "\(track.id):\(language):\(marker):\(track.displayTitle)"
        }.joined(separator: " | ")
        if HandoffDiagnostics.isEnabled {
            let inventory = request.audioTracks.prefix(32).map { track in
                "\(track.id):\(HandoffDiagnostics.redactedDetail(track.language ?? "unknown"))"
                    + ":\(HandoffDiagnostics.redactedDetail(track.codec ?? "unknown"))"
                    + ":\(track.channels.map(String.init) ?? "unknown"):\(track.isDefault ? "default" : "other")"
            }.joined(separator: ",")
            HandoffDiagnostics.emit(
                "audio POLICY vm=\(instanceID) provider=\(provider.kind.rawValue) item=\(HandoffDiagnostics.correlationID(item.id))"
                    + " preference=\(HandoffDiagnostics.redactedDetail(preference.token)) preferred=\(HandoffDiagnostics.redactedDetail(preferred))"
                    + " fallback=\(request.preferredAudioTrackID.map(String.init) ?? "none")"
                    + " trackCount=\(request.audioTracks.count) inventory=[\(inventory)]"
            )
        }
        PlozzLog.boot(
            "AudioLanguage title=\(item.title) item=\(item.id) "
                + "pref=\(preference.token) remembered=\(remembered) "
                + "original=\(original) preferred=\(preferred) "
                + "fallbackTrack=\(request.preferredAudioTrackID.map(String.init) ?? "-") "
                + "tracks=[\(tracks)]"
        )
    }

    private func effectiveAudioPreference(for item: MediaItem) -> AudioLanguagePreference {
        audioPolicy.effectivePreference(for: ContentClassifier.audioCategory(for: item))
    }

    private func effectiveSubtitleRule(for item: MediaItem) -> SubtitlePolicy.Rule {
        subtitlePolicy.effectiveRule(for: ContentClassifier.subtitleCategory(for: item))
    }

    // MARK: - Remembered title preferences

    /// Downloads and shares may have no track inventory until the decoder opens the file.
    @ObservationIgnored private var awaitsDiscoveredAudio = false
    @ObservationIgnored private var lastDiscoveredAudioInventory: [MediaTrack]?

    private func restoreDiscoveredAudio() {
        guard awaitsDiscoveredAudio, phase == .ready, !didStop,
              !subtitleController.viewerChangedAudioThisSession,
              let request, let active = engine.currentAudioTrackID else { return }
        let tracks = engine.audioTracks
        guard tracks != lastDiscoveredAudioInventory else { return }
        lastDiscoveredAudioInventory = tracks
        guard let track = request.discoveredAudioTrack(in: tracks) else { return }
        awaitsDiscoveredAudio = request.rememberedSeriesAudio?.hasMix == true
        if track.id != active { engine.selectAudioTrack(track) }
    }

    private func resolveAudioTrack(in request: inout PlaybackRequest) {
        seriesMemory.resolveAudioTrack(in: &request)
    }

    /// The series-memory toggle does not disable remembered movie language.
    private func rememberedAudioLanguage(for item: MediaItem) -> String? {
        seriesMemory.rememberedAudioLanguage(for: item)
    }

    private func rememberedSubtitle(for item: MediaItem) -> RememberedSubtitleSelection? {
        seriesMemory.rememberedSubtitle(for: item)
    }

    private func recordSeriesSubtitleSelection(_ selection: RememberedSubtitleSelection?) {
        guard let request, !request.usesUnidentifiedDiscTimeline else { return }
        let item = request.item
        seriesMemory.recordSubtitleSelection(selection, for: item)
    }

    /// Reconcile only after series IDs are available, then apply imported choices to live
    /// playback.
    private func reconcileSeriesMemoryAcrossServers() {
        guard !didStop, let request, !request.usesUnidentifiedDiscTimeline else { return }
        let item = request.item
        #if canImport(UIKit)
        let changedZoom = manuallySelectedVideoZoom != nil
        #else
        let changedZoom = false
        #endif
        let outcome = seriesMemory.reconcile(
            item: item,
            viewerChangedAudio: subtitleController.viewerChangedAudioThisSession,
            viewerChangedSubtitle: subtitleController.viewerChangedSubtitleThisSession,
            viewerChangedVideoZoom: changedZoom
        )
        if let choice = outcome.importedAudio {
            var updated = request
            if choice.language != request.rememberedSeriesAudio?.language {
                updated.preferredAudioLanguages = preferredAudioLanguages(
                    for: item, originalLanguage: ContentClassifier.originalAudioLanguage(for: item))
            }
            resolveAudioTrack(in: &updated)
            self.request = updated
            awaitsDiscoveredAudio = false
            subtitleController.queueImportedAudio(choice)
        }
        if outcome.shouldReapplyInitialSubtitle {
            subtitleController.applyInitialSubtitleForNewLoad(for: request)
        }
        #if canImport(UIKit)
        if let zoom = outcome.importedVideoZoom {
            controls.videoZoom.restoreForPlayback(
                zoom, defaultPreference: playbackSettings.videoZoom[.current],
                supportsActivePicture: engine.supportsActivePictureAnalysis
            )
        }
        #endif
    }

    #if canImport(UIKit)
    private func restoreTitleVideoZoom(for request: PlaybackRequest) {
        let eligible = !request.usesUnidentifiedDiscTimeline
            && seriesMemory.supportsTitlePreferences(for: request.item)
        let remembered = eligible
            ? manuallySelectedVideoZoom ?? seriesMemory.rememberedVideoZoom(for: request.item) : nil
        controls.videoZoom.restoreForPlayback(
            remembered, defaultPreference: request.usesUnidentifiedDiscTimeline
                ? PlayerVideoZoom() : playbackSettings.videoZoom[.current],
            supportsActivePicture: engine.supportsActivePictureAnalysis
        )
    }
    #endif

    /// Nil on cancellation prevents a stale metadata lookup from starting another load.
    private func resolvedVideoUpscaling(
        for request: PlaybackRequest, preference: VideoUpscaling? = nil
    ) async -> PlaybackVideoUpscaling? {
        let preference = preference ?? videoUpscalingOverride ?? playbackSettings.videoUpscaling
        let selection = ContentClassifier.videoUpscaling(preference, for: request.item)
        guard selection == .automatic(isAnimation: false),
              request.discPlayback != .openMenu, request.externalAudioURL == nil,
              request.item.kind == .episode, let seriesID = request.item.seriesID,
              !seriesID.isEmpty else { return selection }
        let provider = provider
        do {
            let series = try await withThrowingTaskGroup(of: MediaItem.self) { group in
                group.addTask { try await provider.item(id: seriesID) }
                group.addTask {
                    try await Task.sleep(for: .seconds(2))
                    throw URLError(.timedOut)
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw CancellationError() }
                return first
            }
            try Task.checkCancellation()
            guard series.kind == .series, series.id == seriesID,
                  series.sourceAccountID == request.item.sourceAccountID else {
                PlozzLog.playback.error("Upscaling received unrelated series metadata; using the general-purpose scaler in Automatic.")
                return selection
            }
            return ContentClassifier.videoUpscaling(preference, for: request.item, series: series)
        } catch {
            if Task.isCancelled || error is CancellationError
                || (error as? AppError) == .cancelled
                || (error as? URLError)?.code == .cancelled {
                return nil
            }
            PlozzLog.playback.error("Upscaling series metadata unavailable; using the general-purpose scaler in Automatic.")
            return selection
        }
    }

    private func playResolved(
        _ request: PlaybackRequest,
        engineKind: PlaybackEngineKind,
        startPosition: TimeInterval
    ) async {
        endTemporarySpeedBoost()
        stopSongWatch()
        awaitsDiscoveredAudio = false
        var request = request
        lastDiscoveredAudioInventory = nil
        #if os(tvOS)
        request.hdmiAudioPassthrough = engineKind == .plozzigen && !isCinemaPreview
            ? HDMIAudioPassthrough.load() : .off
        #endif
        let profile7 = dolbyVisionProfile7Override ?? playbackSettings.dolbyVisionProfile7
        request.dolbyVisionProfile7 = profile7
        cancelVideoUpscalingChange()
        request.videoUpscaling = PlaybackVideoUpscaling(videoUpscalingOverride ?? playbackSettings.videoUpscaling)
        controls.profile7.selection = profile7
        controls.profile7.isAvailable = false
        dynamicRangeLoadGeneration &+= 1
        let rangeLoadGeneration = dynamicRangeLoadGeneration
        resumeRewindTarget = nil
        if engineKind == .plozzigen {
            guard let selection = await resolvedVideoUpscaling(for: request) else { return }
            guard !Task.isCancelled, !didStop,
                  dynamicRangeLoadGeneration == rangeLoadGeneration else { return }
            request.videoUpscaling = selection
        }
        controls.infoCard.chapters = MediaChapter.normalized(request.chapters, duration: request.item.runtime)
        let previousDisplayMode = effectiveDynamicRange.bestAvailable.map(HDRDisplayMode.init) ?? .sdr
        let canKeepCriteria = engineKind == .plozzigen && currentEngineKind == .plozzigen
        let keptRange = canKeepCriteria ? pendingKeptDisplayRange ?? pendingPreservedDynamicRange : nil
        pendingKeptDisplayRange = nil
        inheritedPreservedDynamicRange =
            canKeepCriteria ? pendingPreservedDynamicRange : nil
        pendingPreservedDynamicRange = nil
        effectiveDynamicRange = engineKind == .native
            ? .native(metadata: request.streamingOptions != nil && request.isTranscoding ? nil : request.sourceMetadata)
            : .awaitingEngineProbe(metadata: request.sourceMetadata)
        dynamicRangeTransitionToken = UUID()
        let hintedHDR = effectiveDynamicRange.bestAvailable?.isHDR ?? false
        liveSubtitles.isHDR = hintedHDR
        controls.subtitlesRenderHDR = hintedHDR
        HandoffDiagnostics.emit(
            "range AWAITING engine=\(engineKind.rawValue) "
                + "hint=\(effectiveDynamicRange.bestAvailable?.rawValue ?? "unknown") "
                + "generation=\(rangeLoadGeneration) subtitlesHDR=\(hintedHDR)"
        )
        // Raise the veil before either engine changes display criteria. Recheck ownership
        // after yielding to SwiftUI.
        await preEngineCommitYield()
        guard !Task.isCancelled, !didStop, dynamicRangeLoadGeneration == rangeLoadGeneration else { return }
        if let onDemandVeil {
            await onDemandVeil.prepareOnDemandEntry(from: previousDisplayMode, to: effectiveDynamicRange,
                                                    keptRange: keptRange, unchanged: inheritedPreservedDynamicRange != nil)
        }
        guard !Task.isCancelled, !didStop, onDemandVeil?.isExiting != true,
              dynamicRangeLoadGeneration == rangeLoadGeneration else {
            return
        }
        let actualEngineKind = engineHandoff.commitEngineForPlayback(engineKind)
        #if canImport(UIKit)
        restoreTitleVideoZoom(for: self.request ?? request)
        #endif
        if request.usesUnidentifiedDiscTimeline && actualEngineKind != .plozzigen {
            phase = .failed(.unknown("This disc's menu format is not supported."))
            return
        }
        streamingResumePosition = startPosition
        configureEngineCallbacks()
        diagnosticFacts = .init(
            provider: provider.kind, engine: actualEngineKind, request: request,
            streamingOptions: streamingOptions ?? .init(quality: .original)
        )
        if let sessionID = request.streamingSessionID { diagnosticServerAttempts[sessionID] = diagnosticAttempt }
        recordPlayback(.loading, position: startPosition)
        if actualEngineKind != engineKind {
            recordPlayback(.engineUnavailable)
            inheritedPreservedDynamicRange = nil
            let pending = effectiveDynamicRange
            effectiveDynamicRange = .native(metadata: request.sourceMetadata)
            onDemandVeil?.reconcile(from: pending, to: effectiveDynamicRange)
            dynamicRangeTransitionToken = UUID()
        }
        onDemandVeil?.didPrepareOnDemandEntry()
        configureSourceFactsCallback(loadGeneration: rangeLoadGeneration)
        configureChaptersCallback(for: request, loadGeneration: rangeLoadGeneration)
        // Arm before awaiting load: an engine that hangs without an error still needs
        // recovery.
        if request.discPlayback != .openMenu {
            engineHandoff.armPlaybackWatchdog(startPosition: startPosition)
        }
        let loadStart = Date()
        #if os(tvOS)
        engine.setFrameSubtitleSelection { [weak self] tracks in
            self?.subtitleController.frameSubtitleCandidate(tracks, request: request)
        }
        #endif
        engine.setBackgroundAudioEnabled(playbackSettings.backgroundAudio)
        #if os(iOS)
        if controls.externalDisplayActive { engine.setExternalDisplayActive(true) }
        #endif
        let titles = Self.titleLines(for: request.item)
        if let systemVideoAdmission, !systemVideoAdmission(request.item) {
            phase = .failed(.accessRestricted)
            return
        }
        nowPlaying?.begin(
            item: request.item, title: titles.primary, subtitle: titles.secondary,
            position: startPosition
        )
        await engine.load(request: request, startPosition: startPosition)
        guard !Task.isCancelled, dynamicRangeLoadGeneration == rangeLoadGeneration, !didStop else {
            return
        }
        if case .failed = engine.status { return }
        if case .failed = phase { return }
        if let systemVideoAdmission, !systemVideoAdmission(request.item) || engine.nowPlayingPlayer == nil {
            engine.pause()
            phase = .failed(.accessRestricted)
            return
        }
        #if canImport(UIKit)
        if request.discPlayback == .openMenu, engine.discMenu?.failure != nil { return }
        #endif
        recordPlayback(.loaded)
        suppressesShellProgress = request.suppressOrdinaryWatchReporting
        updateChapters(for: request)
        if engineKind != .native, let facts = engine.probedSourceFacts {
            applyEngineProbedSourceFacts(facts)
        }
        HandoffDiagnostics.emit("engine.load returned engine=\(engineKind.rawValue) took=\(HandoffDiagnostics.ms(loadStart))")
        controls.engineCapabilities = engine.capabilities
        controls.upscaling.isAvailable = engine.canChangeVideoUpscaling
        controls.upscaling.selection = videoUpscalingOverride ?? playbackSettings.videoUpscaling
        controls.profile7.isAvailable = engine.canChangeDolbyVisionProfile7
        if engine.capabilities.contains(.playbackSpeed) {
            controls.playbackSpeed = min(controls.playbackSpeed, engine.maximumPlaybackSpeed)
            engine.setPlaybackSpeed(controls.playbackSpeed)
        } else {
            controls.playbackSpeed = 1.0
        }
        if intendsPlayback {
            engine.play()
        } else {
            engine.pause()
        }
        controls.isPaused = !intendsPlayback
        controls.intendsPause = !intendsPlayback
        configureTracksAfterLoad(for: request)
        readySpeedBoostLoadGeneration = rangeLoadGeneration
        phase = .ready
        awaitsDiscoveredAudio = actualEngineKind == .plozzigen
            && request.rememberedSeriesAudio == self.request?.rememberedSeriesAudio
            && request.needsDiscoveredAudio
        restoreDiscoveredAudio()
        startSongWatch()
        streamingQuality.preparation = .waitingForVideo
        nextEpisodeCoordinator.beginAwaitingFirstFrame(resumeClock: startPosition)
        restoreStreamingTracks()
        subtitleController.applyImportedAudioIfPossible()
        guard !didStop, dynamicRangeLoadGeneration == rangeLoadGeneration, !Task.isCancelled else { return }
        // Delay diagnostics refresh until load returns to avoid SwiftUI layout churn during
        // engine initialization.
        diagnosticsToken = UUID()
        let startWasPaused = !intendsPlayback
        streamingSessionMaintenance.start(request: request, provider: provider)
        if isCinemaPreview {
            cinemaSession?.updateDuration(engine.duration, from: self)
            return
        }
        await progressReporter.reportStart(
            isPaused: startWasPaused,
            positionOverride: startPosition > 0 ? startPosition : nil
        )
        guard !didStop, dynamicRangeLoadGeneration == rangeLoadGeneration, !Task.isCancelled else { return }
        if !request.usesUnidentifiedDiscTimeline { onPlaybackStarted(self.request?.item ?? request.item) }
        // Seed checkpoints at the resume position so only new forward progress triggers a
        // write.
        progressReporter.startCheckpointLoop(seedPosition: startPosition)

        if !request.usesUnidentifiedDiscTimeline {
            loadSkipSegmentsIfEnabled()
            loadPlaylistCardIfEnabled()
        }
    }

    private func loadPlaylistCardIfEnabled() {
        guard playbackSettings.showUpNextCard, let playlistContext else { return }
        let index = playlistContext.currentIndex + 1
        playlistCardTask?.cancel()
        playlistCardTask = Task { @MainActor [weak self] in
            do {
                let next = try await playlistContext.item(at: index)
                guard let self, !Task.isCancelled, !didStop, request?.usesUnidentifiedDiscTimeline == false,
                      index == playlistContext.currentIndex + 1 else { return }
                nextEpisodeCoordinator.updateUpNextCard(for: next, playlistIndex: index)
            } catch is CancellationError {
                return
            } catch {
                PlozzLog.playback.error("Unable to load the next playlist item for Up Next.")
            }
        }
    }

    private func configureTracksAfterLoad(for request: PlaybackRequest) {
        subtitleController.loadTrackOptions()

        controls.audioDelaySeconds = 0
        controls.audioEffects.refreshVolumeBoost(from: engine)
        controls.subtitleDelaySeconds = 0
        controls.dialogEnhanceEnabled = false
        engine.setAudioDelay(0)
        engine.setSubtitleDelay(0)
        engine.setDialogEnhanceEnabled(false)
        subtitleOverlay.cancelAll()
        subtitleController.resetForNewLoad()
        liveSubtitles.offset = 0
        liveSubtitles.clear()
        refreshSubtitleDelayAvailability()

        // Route defaults through the same overlay as manual picks, once per load. Late
        // inventory retries selection; preserve any preselected bitmap track ID.
        subtitleController.applyInitialSubtitleForNewLoad(for: request)

        // Retry imported audio after load in case reconciliation ran before the engine had
        // tracks.
        subtitleController.applyImportedAudioIfPossible()
    }

    // MARK: - Skip markers

    /// Up Next needs credits even with Skip off. Publish server markers first; community
    /// lookups only fill missing kinds when skipping is enabled.
    private func loadSkipSegmentsIfEnabled() {
        let category = request.map { ContentClassifier.classify($0.item).subtitleCategory } ?? .other
        let modes = playbackSettings.skipMarkerModes(for: category)
        controls.skipModes = modes
        segmentsTask?.cancel()
        segmentsTask = nil
        controls.skipSegments.segments = []
        controls.skipSegments.dismissedSegmentID = nil
        controls.skipSegments.dismissedWindow = nil
        controls.skipSegments.skippedLanding = nil
        let wantsMarkers = modes.fetchesMarkers || playbackSettings.showUpNextCard
        guard wantsMarkers else { return }
        let provider = provider
        let itemID = itemID
        let looksUpCommunity = modes.fetchesMarkers && playbackSettings.useCommunityMarkers
        let item = request?.item
        let duration = controls.duration > 0 ? controls.duration : item?.runtime
        let seriesIDResolver = seriesIDResolver
        let community = communitySkipMarkers
        segmentsTask = Task { @MainActor [weak self] in
            let server = ((try? await provider.mediaSegments(for: itemID)) ?? [])
                .normalizedSkipMarkers(duration: duration)
            guard !Task.isCancelled else { return }
            self?.controls.skipSegments.segments = server.filter(\.isSkippable)
            guard looksUpCommunity, !server.coversIntroAndCredits else { return }
            let fallback = await Self.communitySegments(
                for: item, sources: [.introDB, .theIntroDB], duration: duration,
                provider: provider, seriesIDResolver: seriesIDResolver, service: community
            )
            guard !Task.isCancelled, !fallback.isEmpty else { return }
            self?.controls.skipSegments.segments = server.filling(from: fallback)
                .normalizedSkipMarkers(duration: duration)
        }
    }

    /// Use the owning provider's series to fill missing IDs and numbering without replacing the
    /// playable item.
    static func communitySegments(
        for item: MediaItem?,
        sources: CommunitySkipMarkerSources,
        duration: TimeInterval?,
        provider: any MediaProvider,
        seriesIDResolver: (@Sendable () async -> [String: String]?)?,
        service: any CommunitySkipMarkerFetching
    ) async -> [MediaSegment] {
        guard !sources.isEmpty, !Task.isCancelled, var item else { return [] }
        if item.kind == .episode, let end = item.episodeNumberEnd, end != item.episodeNumber {
            PlozzLog.playback.debug("Community markers omitted for a combined or invalid episode range")
            return []
        }
        var series: MediaItem?
        let needsOrder = item.kind == .episode && sources.contains(.theIntroDB)
            && item.episodeOrdering == nil
        let needsTVDB = item.kind == .episode && sources.contains(.theIntroDB)
            && item.providerID(.seriesTvdb) == nil
        if CommunitySkipMarkerQuery.needsSeriesIDs(item) || needsOrder || needsTVDB {
            if let seriesID = item.seriesID {
                do {
                    let candidate = try await provider.item(id: seriesID)
                    guard !Task.isCancelled else { return [] }
                    if candidate.kind == .series, candidate.id == seriesID {
                        series = candidate
                    } else {
                        PlozzLog.playback.error("Community marker lookup received unrelated series metadata")
                    }
                } catch {
                    guard !Task.isCancelled else { return [] }
                    PlozzLog.playback.debug("Community marker series lookup failed; retaining known identity")
                }
            } else if let resolved = await seriesIDResolver?() {
                guard !Task.isCancelled else { return [] }
                item.providerIDs.mergeSeriesProviderIDs(from: resolved)
            }
        }
        guard !Task.isCancelled,
              let query = CommunitySkipMarkerQuery(item: item, series: series, duration: duration) else { return [] }
        return await service.segments(for: query, sources: sources)
    }

    public func skipActiveSegment() {
        guard let segment = controls.activeSkipSegment else { return }
        controls.skipSegments.dismissedSegmentID = segment.id
        controls.skipSegments.dismissedWindow = .init(segment)
        controls.skipSegments.skippedLanding = segment.end
        requestSeek(to: segment.end, origin: "skip-segment")
    }

    public func dismissActiveSkipSegment() {
        if let segment = controls.activeSkipSegment {
            controls.skipSegments.dismissedSegmentID = segment.id
            controls.skipSegments.dismissedWindow = .init(segment)
        }
    }

    public func autoSkipActiveSegment() {
        guard let segment = controls.activeSkipSegment else { return }
        controls.skipSegments.dismissedSegmentID = segment.id
        controls.skipSegments.dismissedWindow = .init(segment)
        controls.skipSegments.skippedLanding = segment.end
        controls.autoSkipNotice = AutoSkipNotice(label: segment.kind.autoSkippedLabel)
        requestSeek(to: segment.end, origin: "auto-skip-segment")
        autoSkipNoticeTask?.cancel()
        autoSkipNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard let self, !Task.isCancelled else { return }
            self.controls.autoSkipNotice = nil
        }
    }

    // MARK: - Stall watchdog / cross-engine fallback

    // MARK: - Progress reporting / convergence checkpoints

    /// TV Home and sleep can suspend without disappearance or stop. Persist the latest position
    /// before suspension.
    public func checkpointNow() {
        progressReporter.checkpointNow()
    }

    enum SceneInactivityAction: Equatable {
        case hold
        case suspend
    }

    /// Siri can briefly deactivate tvOS. iOS auto-PiP needs playback until backgrounding; an
    /// inactive iPad window on Mac may never background.
    nonisolated static func sceneInactivityAction(
        isTV: Bool, automaticPictureInPictureArmed: Bool, isiOSAppOnMac: Bool
    ) -> SceneInactivityAction {
        if isTV { return .hold }
        return automaticPictureInPictureArmed && !isiOSAppOnMac ? .hold : .suspend
    }

    public func didBecomeInactive() {
        #if os(tvOS)
        let isTV = true
        let armed = false
        #elseif os(iOS)
        let isTV = false
        let armed = prepareAutomaticPictureInPicture()
        #else
        let isTV = false
        let armed = false
        #endif
        switch Self.sceneInactivityAction(
            isTV: isTV, automaticPictureInPictureArmed: armed,
            isiOSAppOnMac: ProcessInfo.processInfo.isiOSAppOnMac
        ) {
        case .hold:
            if !isTV, intendsPlayback {
                endTemporarySpeedBoost()
                HandoffDiagnostics.emit("session SUSPEND_DEFERRED vm=\(instanceID) reason=automatic-pip")
            }
            progressReporter.emitCheckpoint(includingPaused: true)
            // Capture clock reset only on tvOS. Inactivity alone on iOS does not imply
            // engine teardown.
            if isTV { foregroundReload.captureBeforeInactivity() }
        case .suspend:
            suspendForBackground()
        }
    }

    #if os(iOS)
    func setExternalDisplayActive(_ active: Bool) {
        guard controls.externalDisplayActive != active, !didStop || !active else { return }
        controls.presentation.externalDisplayActive = active
        automaticPiP.cancel()
        engine.setExternalDisplayActive(active)
        guard !didStop else { return }
        if !active && isInBackground { suspendForBackground() }
        nowPlaying?.refresh()
    }

    private func prepareAutomaticPictureInPicture() -> Bool {
        !controls.externalDisplayActive && phase == .ready && intendsPlayback && !isDiscMenuPlayback && !didStop
            && automaticPiP.prepare(for: engineToken)
    }
    #endif

    /// Checkpoint even when background playback can continue. Otherwise pause until the viewer
    /// explicitly resumes.
    public func suspendForBackground() {
        #if os(iOS)
        automaticPiP.cancel()
        #endif
        endTemporarySpeedBoost()
        progressReporter.emitCheckpoint(includingPaused: true)
        #if os(iOS)
        if (playbackSettings.backgroundAudio && phase == .ready)
            || controls.externalDisplayActive
            || pictureInPictureEngine?.continuesPlaybackInBackground == true {
            HandoffDiagnostics.emit(
                "session SUSPEND_CONTINUING vm=\(instanceID) pausedIntent=\(!intendsPlayback)"
                    + " backgroundAudio=\(playbackSettings.backgroundAudio)"
                    + " wired=\(controls.externalDisplayActive)"
                    + " external=\(pictureInPictureEngine?.continuesPlaybackInBackground == true)"
            )
            return
        }
        #endif
        foregroundReload.captureBeforeSuspension()
        // Pause by intent even at transient rate zero so post-seek recovery cannot wake
        // playback during suspension.
        if intendsPlayback {
            applyPaused(true, origin: .sceneSuspension)
        }
    }

    /// A real tvOS background transition tears down AetherEngine's media pipeline. Returning
    /// requires a rebuild, not just Play.
    public func didEnterBackground() {
        isInBackground = true
        #if os(iOS)
        handleMobileBackgroundEntry()
        #else
        suspendForBackground()
        #endif
        foregroundReload.markEnteredBackground()
        nowPlaying?.refresh()
    }

    #if os(iOS)
    private func handleMobileBackgroundEntry() {
        guard !playbackSettings.backgroundAudio,
              pictureInPictureEngine?.continuesPlaybackInBackground != true,
              prepareAutomaticPictureInPicture() else {
            suspendForBackground()
            return
        }
        endTemporarySpeedBoost()
        progressReporter.emitCheckpoint(includingPaused: true)
        automaticPiP.waitForStart { [weak self] in
            guard let self, self.isInBackground, !self.didStop else { return }
            self.suspendForBackground()
        }
    }

    public func externalPlaybackChanged(continuing: Bool, whileAppInBackground: Bool) {
        controls.presentation.systemPresentationActive = continuing
        automaticPiP.cancel()
        // Restoring the app also ends the PiP window but must not pause the returning
        // player.
        guard !continuing, whileAppInBackground, isInBackground, !didStop else { return }
        suspendForBackground()
    }
    #endif

    /// Negotiates a new session only when the existing one can't be reopened.
    public func resumeAfterBackground() async {
        #if os(iOS)
        automaticPiP.cancel()
        #endif
        if foregroundReload.captureCoalescedBackground() {
            suspendForBackground()
        }
        isInBackground = false
        HandoffDiagnostics.emit(
            "session FOREGROUND vm=\(instanceID) pausedIntent=\(!intendsPlayback) loading=\(phase == .loading)"
        )
        await foregroundReload.resume()
        nowPlaying?.refresh()
    }

    // MARK: - Transport

    public func seekToChapter(_ chapter: MediaChapter) {
        guard !didStop, controls.infoCard.chapters.contains(chapter),
              chapter.start.isFinite, chapter.start >= 0,
              controls.duration <= 0 || chapter.start < controls.duration else {
            PlozzLog.playback.error("Ignoring a chapter selection outside the active playback timeline.")
            return
        }
        requestSeek(to: chapter.start, origin: "chapter")
    }

    /// Use decoded playback audio, never the microphone. Restart after seeks and replace taps
    /// that end on reload.
    @ObservationIgnored private lazy var songWatch = SongRecognitionLifecycle(model: controls.songRecognition)

    private func startSongWatch() {
        guard !isCinemaPreview, !OfflineMode.shared.isEnabled, playbackSettings.identifySongs, intendsPlayback, phase == .ready,
              !didStop, !controls.isSeeking else { return }
        let engine = engine
        songWatch.start(
            install: { engine.installSongTap() },
            remove: { engine.removeSongTap() },
            playbackTime: { engine.audioTapPresentationTime }
        )
    }

    private func stopSongWatch(clear: Bool = true, preserveAvailability: Bool = false) {
        songWatch.stop(clear: clear, preserveAvailability: preserveAvailability)
    }

    public func requestSeek(to seconds: TimeInterval, origin: String = "transport") {
        requestSeek(to: seconds, origin: origin, immediately: false)
    }

    private func requestSeek(to seconds: TimeInterval, origin: String, immediately: Bool) {
        resumeRewindTarget = nil
        endTemporarySpeedBoost()
        HandoffDiagnostics.emit(
            "session SEEK_INTENT vm=\(instanceID) origin=\(origin)"
                + " from=\(String(format: "%.1f", controls.currentSeconds))"
                + " to=\(String(format: "%.1f", seconds))"
                + " engineLoading=\(engine.status == .loading)"
                + " recovering=\(isRecoveringAfterForeground)"
        )
        seekCoordinator.requestSeek(to: seconds, immediately: immediately)
        foregroundReload.noteUserSeek(to: controls.pendingSeekTarget ?? seconds)
        stopSongWatch(preserveAvailability: true)
        nowPlaying?.refresh()
    }

    /// Await a single seek here. Transport input uses requestSeek to coalesce repeated
    /// commands.
    public func seek(to seconds: TimeInterval) async {
        resumeRewindTarget = nil
        endTemporarySpeedBoost()
        stopSongWatch(preserveAvailability: true)
        foregroundReload.noteUserSeek(to: seconds)
        await seekCoordinator.seek(to: seconds)
        startSongWatch()
        nowPlaying?.refresh()
    }

    // MARK: Live tunables (engine fan-out)

    /// Hold temporarily speeds up moving playback to at most 2×. Return the actual rate or nil
    /// if no boost is possible.
    @discardableResult
    public func beginTemporarySpeedBoost() -> Double? {
        guard phase == .ready, intendsPlayback, !didStop, !didReachNaturalEnd,
              readySpeedBoostLoadGeneration == dynamicRangeLoadGeneration,
              !isInBackground, !isRecoveringAfterForeground,
              pendingNextEpisode == nil, pendingPlaylistSelection == nil, pendingContinueWatching == nil,
              !controls.isSeeking, !controls.isScrubbing,
              engine.status == .ready, !engine.isPaused, engine.preventsDisplaySleep,
              engine.capabilities.contains(.playbackSpeed) else { return nil }
        if let rate = temporarySpeedBoostRate { return rate }
        let maximum = engine.maximumPlaybackSpeed
        let selected = controls.playbackSpeed
        guard maximum.isFinite, selected.isFinite, selected >= 0.25 else { return nil }
        let rate = min(2, maximum)
        guard rate > selected else { return nil }
        temporarySpeedBoost = TemporarySpeedBoost(
            engineToken: engineToken, loadGeneration: dynamicRangeLoadGeneration, rate: rate
        )
        engine.setPlaybackSpeed(rate)
        nowPlaying?.refresh()
        return rate
    }

    /// Never restore the old rate onto a replacement load.
    public func endTemporarySpeedBoost() {
        guard let boost = temporarySpeedBoost else { return }
        temporarySpeedBoost = nil
        defer { nowPlaying?.refresh() }
        guard boost.engineToken == engineToken,
              boost.loadGeneration == dynamicRangeLoadGeneration,
              !didStop, !didReachNaturalEnd,
              engine.capabilities.contains(.playbackSpeed) else { return }
        switch engine.status {
        case .idle, .failed: return
        case .loading, .ready: break
        }
        engine.setPlaybackSpeed(max(0.25, min(engine.maximumPlaybackSpeed, controls.playbackSpeed)))
    }

    public func setPlaybackSpeed(_ rate: Double) {
        temporarySpeedBoost = nil
        let clamped = max(0.25, min(engine.maximumPlaybackSpeed, rate))
        controls.playbackSpeed = clamped
        engine.setPlaybackSpeed(clamped)
        if !isCinemaPreview { preferencesStore.savePlaybackSpeed(clamped) }
        nowPlaying?.refresh()
    }

    public func setVolumeBoost(_ boost: PlayerVolumeBoost, replacingSpatialAudio: Bool = false) {
        guard !didStop, engine.capabilities.contains(.volumeBoost) else { return }
        engine.setVolumeBoost(boost, replacingSpatialAudio: replacingSpatialAudio)
        controls.audioEffects.refreshVolumeBoost(from: engine)
    }

    func resolveSpatialBoost(_ prompt: SpatialBoostPrompt, keepOn: Bool) {
        guard !didStop else { return }
        engine.resolveSpatialBoost(prompt, keepOn: keepOn)
        controls.audioEffects.refreshVolumeBoost(from: engine)
    }

    public func setAudioDelay(_ seconds: TimeInterval) {
        guard !didStop, engine.capabilities.contains(.audioDelay) else { return }
        guard seconds.isFinite else {
            PlozzLog.playback.error("Ignoring non-finite audio sync offset.")
            return
        }
        let range = PlayerControlsModel.audioDelayRange
        let clamped = max(range.lowerBound, min(range.upperBound, seconds))
        engine.setAudioDelay(clamped)
        controls.audioDelaySeconds = engine.audioDelaySeconds
    }

    public func setAudioDelayLive(_ seconds: TimeInterval) -> Bool {
        guard !didStop, engine.capabilities.contains(.audioDelay) else { return false }
        guard seconds.isFinite else {
            PlozzLog.playback.error("Ignoring non-finite live audio sync offset.")
            return false
        }
        let range = PlayerControlsModel.audioDelayRange
        guard engine.setAudioDelayLive(max(range.lowerBound, min(range.upperBound, seconds))) else { return false }
        controls.audioDelaySeconds = engine.audioDelaySeconds
        return true
    }

    public func setSubtitleDelay(_ seconds: TimeInterval) {
        let clamped = max(-10, min(10, seconds))
        controls.subtitleDelaySeconds = clamped
        engine.setSubtitleDelay(clamped)
        // AVPlayer cannot shift an injected sidecar. Apply the offset to the overlay's cue
        // timeline.
        liveSubtitles.offset = clamped
    }

    /// Recheck Sync availability whenever the primary overlay stream changes.
    private func refreshSubtitleDelayAvailability() {
        controls.subtitleDelayAdjustable = liveSubtitles.supportsPrimaryTimingOffset
    }

    public func setDialogEnhanceEnabled(_ enabled: Bool) {
        controls.dialogEnhanceEnabled = enabled
        engine.setDialogEnhanceEnabled(enabled)
    }

    /// Route edits through one path so live overlay, native style, editor and saved profile
    /// stay in sync.
    public func applySubtitleStyle(_ newStyle: SubtitleStyle) {
        style = newStyle
        liveSubtitles.style = newStyle
        controls.subtitleStyle = newStyle
        engine.updateSubtitleStyle(newStyle)
        onSubtitleStyleChanged(newStyle)
    }

    public func togglePlayPause() {
        // Toggle intent, not engine state. During seek recovery a transient pause would
        // invert the viewer's command.
        applyPaused(intendsPlayback, origin: .transport)
    }

    public func setPaused(_ paused: Bool) {
        applyPaused(paused, origin: .presentation)
    }

    public func yieldToHomeView() {
        nowPlaying?.deferInitialActivation()
        applyPaused(true, origin: .homeView)
    }

    private enum PauseOrigin: String {
        case transport, presentation, homeView, seek
        case sceneSuspension = "scene-suspension"
        case systemCommand = "system-command"
        case systemResign = "system-resign"
        case systemStop = "system-stop"
    }

    @ObservationIgnored private var resumeRewindTarget: TimeInterval?
    #if os(tvOS)
    @ObservationIgnored private var pausedByViewer = false
    #endif

    private var canRewindOnResume: Bool {
        nowPlayingReady && !isCinemaPreview && !isDiscMenuPlayback && !isSelectedDiscVideo
            && !controls.isScrubbing && !controls.isSeeking && !engine.isSessionReloading
            && engine.status == .ready && engine.duration.isFinite && engine.duration > 0
    }

    @discardableResult
    private func applyPaused(_ paused: Bool, origin: PauseOrigin) -> Bool {
        guard !didStop, !didReachNaturalEnd else { return false }
        HandoffDiagnostics.emit(
            "session PLAYBACK_INTENT vm=\(instanceID) origin=\(origin.rawValue)"
                + " fromPaused=\(!intendsPlayback) paused=\(paused) loading=\(phase == .loading)"
                + " engineReady=\(engine.status == .ready) enginePaused=\(engine.isPaused)"
        )
        let viewerCommand = origin == .transport || origin == .systemCommand
        if !viewerCommand || !canRewindOnResume {
            resumeRewindTarget = nil
        } else if paused && intendsPlayback {
            let position = engine.currentTime
            let target = playbackSettings.resumeRewindInterval.applied(to: position)
            resumeRewindTarget = position.isFinite && target < position ? target : nil
        }
        intendsPlayback = !paused
        controls.intendsPause = paused
        #if os(tvOS)
        pausedByViewer = paused && viewerCommand
        #endif
        #if os(iOS)
        if paused { automaticPiP.cancel() }
        #endif
        if paused { endTemporarySpeedBoost() }
        if paused {
            engine.pause()
            stopSongWatch(clear: false)
        } else if let target = resumeRewindTarget {
            // Stay paused through the rewind. Resume only if Play is still the latest
            // intent when the seek lands.
            requestSeek(to: target, origin: "resume-rewind", immediately: true)
        } else {
            engine.play()
            startSongWatch()
        }
        // An intentional pause is neither a stall nor a reason to retry resume.
        if paused {
            engineHandoff.cancelWatchdog()
            seekCoordinator.cancelResumeConfirm()
        }
        controls.isPaused = paused
        progressReporter.reportStateChange(paused: paused)
        if !paused { nowPlaying?.activate() }
        nowPlaying?.refresh()
        #if os(iOS)
        if paused, isInBackground {
            foregroundReload.markEnteredBackground()
        }
        #endif
        return true
    }

    /// HDR dismissal and disappearance can both call stop. They must share teardown and send
    /// only one server stop report.
    private var didStop = false
    private var stopTask: Task<Void, Never>?
    /// Natural EOF can reset the clock to zero. Only then use the furthest position; manual
    /// exits must preserve intentional rewinds.
    private var didReachNaturalEnd = false

    private func currentResumePosition() -> TimeInterval {
        if let position = foregroundReload.preservedPosition { return position }
        if case .failed = phase, let position = streamingResumePosition { return position }
        let current = engine.currentTime
        if current.isFinite, current >= 0 {
            return current
        }
        return max(0, engine.furthestObservedPosition)
    }

    public func stop(preserveDisplayMode: Bool = false, advancingTo episode: MediaItem? = nil) async {
        controls.audioSyncAdjustment.cancel()
        if let stopTask {
            await stopTask.value
            return
        }
        guard !didStop else { return }
        let finishedAtCredits = playlistContext == nil && episode != nil && episode?.id == nextEpisode?.id
            && episode?.sourceAccountID == nextEpisode?.sourceAccountID && controls.isInTerminalCredits
        stopSongWatch()
        endTemporarySpeedBoost()
        let suspendedPosition = foregroundReload.preservedPosition
        recordPlayback(.stopped, stopReason: .requested,
                       position: engine.isPlaybackPositionReady ? engine.currentTime : nil,
                       pipeline: request == nil ? nil : PlaybackPipelineSnapshot(engine.liveTelemetry))
        HandoffDiagnostics.emit(
            "session STOP_INTENT origin=player-stop vm=\(instanceID)"
                + " session=\(HandoffDiagnostics.correlationID(request?.playSessionID))"
                + " naturalEnd=\(didReachNaturalEnd) shouldDismiss=\(shouldDismiss) pendingNext=\(pendingNextEpisode != nil)"
        )
        PlaybackTrace.note("stop() teardown curr=\(String(format: "%.2f", engine.currentTime)) shouldDismiss=\(shouldDismiss) pendingNext=\(pendingNextEpisode != nil) isSeeking=\(controls.isSeeking)")
        didStop = true
        #if os(iOS)
        automaticPiP.cancel()
        #endif
        controls.audioEffects.refreshVolumeBoost(from: nil)
        cancelVideoUpscalingChange()
        continueWatchingSnapshot = { [] }
        controls.infoCard.chapters = []
        let maintenance = streamingSessionMaintenance.cancel()
        episodeBrowser?.stop()
        playlistAdvanceTask?.cancel()
        playlistCardTask?.cancel()
        playlistAdvanceTask = nil
        streamingLoadGeneration += 1
        streamingSwitchTask?.cancel()
        streamingInitialLoad?.cancel()
        nowPlaying?.end()
        systemResumeTask?.cancel()
        systemResumeTask = nil
        dynamicRangeLoadGeneration &+= 1
        engine.onProbedSourceFactsChanged = nil
        engine.onChaptersChanged = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        // Cancel prefetch now, but release its session only after the engine is silent.
        nextEpisodeCoordinator.cancelPrefetch()
        nextEpisodeCoordinator.clearFirstFrameWait()
        progressReporter.cancel()
        segmentsTask?.cancel()
        segmentsTask = nil
        autoSkipNoticeTask?.cancel()
        autoSkipNoticeTask = nil
        engineHandoff.cancelWatchdogAndRecovery()
        seekCoordinator.cancelAll()
        subtitleAcquisition.cancelAll()
        subtitleOverlay.cancelAll()
        // Capture the position before teardown and silence the engine before awaiting the
        // final server report.
        let finalPosition = didReachNaturalEnd
            ? max(engine.furthestObservedPosition, engine.currentTime)
            : suspendedPosition ?? currentResumePosition()
        let finalDuration = progressReporter.knownPlaybackDuration()
        let percent = WatchProgressMath.watchedPercent(
            position: finalPosition, engineDuration: finalDuration ?? 0, itemRuntime: nil
        )
        engine.stop(preserveDisplayMode: preserveDisplayMode)
        // The player owns teardown across presentation cancellation. Join repeated stops
        // and await SMB cursor and session closure before another playback can race
        // cleanup.
        let task = Task { @MainActor [self] in
            await engine.drainTransport()
            await maintenance?.value
            await streamingSwitchTask?.value
            await nextEpisodeCoordinator.releaseOrphanedPrefetchIfNeeded()
            if let unadopted = adoptedResolved {
                adoptedResolved = nil
                await nextEpisodeCoordinator.releaseSession(unadopted.request)
            }
            if let enrichTask {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await enrichTask.value }
                    group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000) }
                    _ = await group.next()
                    group.cancelAll()
                }
            }
            await progressReporter.report(
                event: .stop,
                isPaused: true,
                positionOverride: finalPosition,
                durationOverride: finalDuration
            )
            if let request { await releaseStreamingSession(request, reason: .requested) }
            guard !isCinemaPreview else { return }
            if suppressesShellProgress || progressReporter.wasPlayedElsewhere {
                onPlaybackStoppedWithoutProgress()
            } else {
                onPlaybackStopped(finalPosition, finishedAtCredits ? 100 : percent)
            }
        }
        stopTask = task
        await task.value
        stopTask = nil
    }

    // MARK: - View / diagnostics access

    public var player: AVPlayer? { (engine as? NativeVideoEngine)?.underlyingPlayer }
    public var diagnosticsPlayer: AVPlayer? { player ?? engine.nowPlayingPlayer }

    #if os(iOS)
    /// Rebind PiP after an engine swap. A controller attached to the old engine presents
    /// nothing.
    public var pictureInPictureEngine: (any PictureInPicturePresentingEngine)? {
        engine as? any PictureInPicturePresentingEngine
    }

    public var externalPlaybackRouteName: String? {
        pictureInPictureEngine?.externalPlaybackRouteName
    }
    #endif

    /// Native playback supplies telemetry through AVPlayer's access log rather than this engine
    /// feed.
    public var engineLiveTelemetry: EngineLiveTelemetry? { engine.liveTelemetry }

    /// Engine probes supply facts missing from provider metadata on shares. Native playback can
    /// confirm the audible option independently.
    public var engineProbedFacts: EngineProbedSourceFacts? { engine.probedSourceFacts }

    public var playerInstanceID: ObjectIdentifier? {
        player.map(ObjectIdentifier.init)
    }

    public var availableSubtitleTracks: [MediaTrack] {
        subtitleController.availableProviderSubtitles
    }
    public var availableAudioTracks: [MediaTrack] { request?.audioTracks ?? [] }

    public var isTranscoding: Bool { request?.isTranscoding ?? false }

    public var deliveryMode: PlaybackDiagnostics.PlaybackMode {
        if currentEngineKind == .plozzigen { return .plozzigen }
        return request?.deliveryMode ?? .unknown
    }

    public var sourceMetadata: MediaSourceMetadata? { request?.sourceMetadata }

    public var sourceProvider: ProviderKind? { request?.sourceProvider }
    public var serverName: String? { request?.serverName }

    public var diagnosticsStreamURL: URL? { request?.streamURL }
    public var diagnosticsSourceFileName: String? { request?.sourceFileName }

    public var mediaCapabilities: MediaCapabilities { capabilities }

    public var scrubPreview: ScrubPreviewSource? { request?.scrubPreview }

    public func makeScrubPreviewCoordinator() -> ScrubPreviewCoordinator? {
        ScrubPreviewCoordinator(
            source: scrubPreview,
            authenticatedHTTPResolver: authenticatedHTTPResolver,
            generatedStills: makeGeneratedScrubStills()
        )
    }

    /// Prefer server previews. Fall back to original-file stills if unavailable, but avoid
    /// competing range reads on reduced-quality streams or local downloads.
    public func makeGeneratedScrubStills() -> (any ScrubStillExtracting)? {
        guard let request,
              request.streamingOptions.map({ $0.quality == .original }) ?? true,
              request.streamURL?.isFileURL != true,
              let source = request.scrubStillSource ?? request.downloadableOriginalSource,
              let makeExtractor = engineFactory.makeScrubStillExtractor
        else {
            return nil
        }
        return makeExtractor(source) { [weak self] in self?.engine }
    }

    public var videoEngine: any VideoEngine { engine }

    public var engineDisplayName: String { engine.displayName }

    // MARK: - Custom transport configuration

    private func configureControls(for request: PlaybackRequest) {
        let subject = cinemaSession?.current?.advertised ?? request.item
        let lines = Self.titleLines(for: subject)
        controls.title = lines.primary
        controls.subtitle = lines.secondary
        controls.infoCard.overview = subject.overview ?? ""
        controls.infoCard.headline = subject.title
        controls.infoCard.cast = subject.people.filter(\.isCast)
        controls.infoCard.chapters = MediaChapter.normalized(request.chapters, duration: request.item.runtime)
        controls.infoCard.sourceAccountID = subject.sourceAccountID
        controls.infoCard.sourceItemID = subject.id
        controls.infoCard.episodeTag = Self.episodeTag(for: subject)
        controls.infoCard.releaseLabel = subject.releaseDateLabel ?? ""
        streamingQuality.currentStream = .init()
        controls.infoCard.isTranscoding = request.deliveryMode == .transcode
        controls.infoCard.badges = controls.infoCard.isTranscoding ? [] : request.item.technicalBadges
        controls.infoCard.artworkURLs = [subject.backdropURL, subject.heroBackdropURL, subject.fallbackArtworkURL, subject.posterURL].compactMap { $0 }
        controls.infoCard.artworkItem = subject
        controls.infoCard.runtimeLabel = subject.runtime?.runtimeBadgeText ?? ""
        controls.hasTrickplay = request.scrubPreview?.isUsable ?? false
        controls.duration = request.item.runtime ?? 0
        controls.currentSeconds = 0
        controls.bufferedSeconds = 0
        controls.isScrubbing = false
        controls.previewImage = nil
        controls.isPaused = false
        controls.intendsPause = false
    }

    private static func titleLines(for item: MediaItem) -> (primary: String, secondary: String) {
        guard let series = item.parentTitle, !series.isEmpty else {
            return (item.title, "")
        }
        var prefix = ""
        if let season = item.seasonNumber, let episode = item.episodeNumber {
            prefix = "S\(season) · E\(episode)"
        } else if let episode = item.episodeNumber {
            prefix = "E\(episode)"
        }
        let episodeTitle = item.title
        let secondary: String
        if prefix.isEmpty {
            secondary = episodeTitle
        } else if episodeTitle.isEmpty {
            secondary = prefix
        } else {
            secondary = "\(prefix) • \(episodeTitle)"
        }
        return (series, secondary)
    }

    private static func episodeTag(for item: MediaItem) -> String {
        if let season = item.seasonNumber, let episode = item.episodeNumber {
            return "S\(season) · E\(episode)"
        }
        if let episode = item.episodeNumber {
            return "E\(episode)"
        }
        return ""
    }

    // MARK: - Track selection (custom player menu)

    public func selectAudioOption(id: Int) {
        if streamingOptions != nil, let request, request.serverRenditionAudioOptions != nil,
           let track = request.audioTracks.first(where: { $0.id == id }) {
            guard trackSelectAudioTrack(track) else { return }
            subtitleController.recordManualAudioSelection(track, request: request)
            return
        }
        subtitleController.selectAudioOption(id: id)
    }

    public func selectSubtitleOption(id: Int, userInitiated: Bool = true) {
        let burned = request?.burnedInSubtitleTrackID
        if request?.isTranscoding == true, burned != id,
           streamingOptions != nil || burned != nil {
            var snapshot = subtitleController.streamSnapshot()
            let chosen = subtitleController.subtitleTrack(id: id)
            guard id == PlayerTrackOption.offID || chosen != nil else { return }
            // Plex prepares embedded text at session start. Sidecars and an
            // already-prepared rendition can switch locally.
            let needsPlexTextRendition = request?.sourceProvider == .plex
                && chosen != nil && chosen?.deliverySource == nil
                && request?.streamingOptions?.subtitleTrack?.id != chosen?.id
            if burned != nil || snapshot.primary?.isBitmapSubtitle == true || chosen?.isBitmapSubtitle == true
                || needsPlexTextRendition {
                // A server fallback may have no quality policy yet. Preserve
                // transcoding rather than retrying the failed original.
                if streamingOptions == nil {
                    streamingQuality.options = .init(quality: .original, forceTranscoding: true)
                }
                streamingMediaSourceID = currentMediaSourceID
                snapshot.primary = chosen
                if userInitiated {
                    recordSeriesSubtitleSelection(id == PlayerTrackOption.offID
                        ? .off : chosen.flatMap(RememberedSubtitleSelection.init(track:)))
                }
                restartStreamingRendition(tracks: snapshot)
                return
            }
        }
        subtitleController.selectSubtitleOption(id: id, userInitiated: userInitiated)
        if userInitiated, phase == .loading, streamingTrackSnapshot != nil {
            if id == PlayerTrackOption.offID {
                streamingTrackSnapshot?.primary = nil
            } else if let chosen = subtitleController.subtitleTrack(id: id) {
                streamingTrackSnapshot?.primary = chosen
            }
        }
    }

    // MARK: - Dual (secondary) subtitle

    public func selectSecondarySubtitleOption(id: Int) {
        subtitleController.selectSecondarySubtitleOption(id: id)
    }

    // MARK: - Subtitle search & download (manual + auto)

    /// Nil uses the profile's preferred language. Manual search honors SDH and forced
    /// preferences.
    public func searchRemoteSubtitles(language: String? = nil) {
        guard !didStop, phase == .ready, request != nil, !OfflineMode.shared.isEnabled else { return }
        subtitleAcquisition.search(
            requestedLanguage: language,
            defaultLanguage: behavior.resolvedPreferredLanguage,
            preference: behavior.searchPreference
        )
    }

    public func refreshRemoteSubtitleSearch() {
        guard !didStop, phase == .ready, request != nil, !OfflineMode.shared.isEnabled else { return }
        subtitleAcquisition.refreshSearch(
            defaultLanguage: behavior.resolvedPreferredLanguage,
            preference: behavior.searchPreference
        )
    }

    public func downloadAndLoadRemoteSubtitle(_ subtitle: RemoteSubtitle) {
        guard !didStop, phase == .ready, request != nil, !OfflineMode.shared.isEnabled else { return }
        subtitleAcquisition.download(subtitle, preference: behavior.searchPreference)
    }

    /// Missing-subtitle lookup must not delay playback. Apply a late result only to the active
    /// session.
    private func startAutoSubtitleDownloadIfNeeded(request: PlaybackRequest) {
        guard !didStop, phase == .ready, !request.usesUnidentifiedDiscTimeline,
              !request.suppressOrdinaryWatchReporting, !OfflineMode.shared.isEnabled,
              subtitleAcquisition.canSearch else { return }
        // The resolved category rule already includes profile defaults. Reapplying the
        // global toggle would defeat explicit opt-outs.
        let rule = effectiveSubtitleRule(for: request.item)
        guard rule.mode != .off, rule.autoDownloadIfMissing else { return }
        let language = rule.preferredLanguage ?? behavior.resolvedPreferredLanguage
        guard let language, !language.isEmpty else { return }
        guard stillNeedsSubtitle(language: language, mode: rule.mode, preference: behavior.searchPreference) else { return }
        // Apply the SDH preference to auto-download while leaving forced-only eligibility
        // to the category mode.
        subtitleAcquisition.autoDownload(
            language: language, mode: rule.mode, preference: behavior.searchPreference
        )
    }
}

// MARK: - RemoteSubtitleAcquisitionHost

extension PlayerViewModel: SeekScrubCoordinatorHost {
    var seekEngine: any VideoEngine { engine }
    var seekIntendsPlayback: Bool { intendsPlayback }
    var seekDidStop: Bool { didStop }
    func seekApplyPaused(_ paused: Bool) { applyPaused(paused, origin: .seek) }
    func seekDidSettle() { startSongWatch() }
}

extension PlayerViewModel: WatchProgressReporterHost {
    var reporterEngineCurrentTime: TimeInterval { foregroundReload.preservedPosition ?? engine.currentTime }
    var reporterEngineDuration: TimeInterval { engine.duration }
    var reporterEngineIsPaused: Bool { !intendsPlayback || isRecoveringAfterForeground || engine.isPaused }
    var reporterControlsDuration: TimeInterval { controls.duration }
    var reporterRequest: PlaybackRequest? { request }
    var reporterResumePosition: TimeInterval { currentResumePosition() }
}

extension PlayerViewModel: NextEpisodeCoordinatorHost {
    var nextEpisodeCandidate: MediaItem? {
        playlistContext == nil ? nextEpisode : nil
    }
    var upNextEngine: any VideoEngine { engine }
    var upNextProvider: any MediaProvider { provider }
    var upNextAuthoritativeRange: SourceDynamicRange? {
        effectiveDynamicRange.authoritativeRange
    }
    var upNextCurrentEngineKind: PlaybackEngineKind { currentEngineKind }
    var upNextSourceFrameRate: Double? { request?.sourceMetadata?.video?.frameRate }
    var upNextBringUpStartedAt: Date? { bringUpStartedAt }
    func upNextResolveAndRoute(
        item: MediaItem, forceTranscode: Bool
    ) async throws -> PrefetchedPlayback {
        guard !didStop else { throw CancellationError() }
        return try await resolveAndRoute(
            itemID: item.id, mediaSourceID: item.selectedVersionID,
            forceTranscode: forceTranscode, offlineCandidate: item)
    }
}

extension PlayerViewModel: RemoteSubtitleAcquisitionHost {
    private func directSubtitlePlayback(for request: PlaybackRequest) -> OpenSubtitlesPlayback? {
        guard behavior.useOpenSubtitles, let subtitleProfileID, OpenSubtitlesClient.configured != nil else { return nil }
        return OpenSubtitlesPlayback(request: request, provider: provider, profileID: subtitleProfileID,
                                     accountID: playbackSourceAccountID)
    }

    var directSubtitlePlayback: OpenSubtitlesPlayback? { request.flatMap { directSubtitlePlayback(for: $0) } }

    func stillNeedsSubtitle(language: String, mode: SubtitleMode, preference: SubtitleSearchPreference) -> Bool {
        guard let request, !didStop, phase == .ready, !OfflineMode.shared.isEnabled,
              request.burnedInSubtitleTrackID == nil, !subtitleController.viewerChangedSubtitleThisSession,
              rememberedSubtitle(for: request.item) != .off else { return false }
        return !(availableSubtitleTracks + engine.subtitleTracks).hasSuitableSubtitle(
            forLanguage: language, mode: mode, hearingImpairedPreference: preference.hearingImpaired
        )
    }

    var subtitlePlaybackContext: RemoteSubtitleContext? {
        request.map { RemoteSubtitleContext(request: $0) }
    }

    func setSubtitleDownloadState(_ state: SubtitleDownloadState) {
        controls.subtitleDownload.state = state
    }

    func hotLoadDownloadedSubtitle(_ track: MediaTrack, preferredLanguage: String?, forced: Bool) -> Int {
        subtitleController.hotLoadSubtitleTrack(track, preferredLanguage: preferredLanguage, forced: forced)
    }

    func selectDownloadedSubtitle(id: Int, userInitiated: Bool) {
        subtitleController.selectSubtitleOption(id: id, userInitiated: userInitiated)
    }

    var canAutoSelectDownloadedSubtitle: Bool {
        subtitleController.selectedSubtitleTrackID == nil
            && !subtitleController.viewerChangedSubtitleThisSession
            && request.map { rememberedSubtitle(for: $0.item) != .off } == true
    }
}

// MARK: - SubtitleOverlayLoaderHost

extension PlayerViewModel: SubtitleOverlayLoaderHost {
    var primarySubtitleSelectionID: Int? { subtitleController.selectedSubtitleTrackID }
    var secondarySubtitleSelectionID: Int? { subtitleController.selectedSecondarySubtitleTrackID }

    func overlayResolveDeliveryURL(_ track: MediaTrack) async throws -> URL? {
        try await subtitleController.resolveSubtitleDeliveryURL(track)
    }

    func overlayApplyPrimaryCues(_ stream: SubtitleCueStream?) {
        liveSubtitles.loadPrimary(stream)
        refreshSubtitleDelayAvailability()
    }

    func overlayApplySecondaryCues(_ stream: SubtitleCueStream?) {
        liveSubtitles.loadSecondary(stream)
    }

    func overlayDetectedLanguage(for id: Int) -> String? {
        subtitleController.detectedLanguage(for: id)
    }

    func overlayRecordDetectedLanguage(_ language: String, for id: Int) {
        subtitleController.recordDetectedLanguage(language, for: id)
    }

    func overlayReloadTrackOptions() {
        subtitleController.loadTrackOptions()
    }

    /// Track language names are resolved when menus are built. SwiftUI cannot relocalize them
    /// on its own.
    public func refreshTrackMenusForLanguageChange() {
        subtitleController.loadTrackOptions()
    }

    func overlaySetSecondaryStatus(_ status: SecondarySubtitleStatus) {
        controls.secondarySubtitleStatus = status
    }

    #if DEBUG
    func overlaySetPrimaryDiagnostic(route: String, cues: Int?) {
        subtitleController.setPrimarySubtitleDiagnostic(route: route, cues: cues)
    }
    #endif
}

// MARK: - SubtitleTrackControllerHost

extension PlayerViewModel: SubtitleTrackControllerHost {
    var trackAppLocale: Locale { appLocale }

    var trackEngine: any VideoEngine { engine }
    var trackEngineKind: PlaybackEngineKind { currentEngineKind }
    var trackRequest: PlaybackRequest? { request }
    var trackBehavior: SubtitleBehavior { behavior }
    var trackControls: PlayerControlsModel { controls }
    var trackLiveSubtitles: LiveSubtitleModel { liveSubtitles }
    var trackSubtitleOverlay: SubtitleOverlayLoader { subtitleOverlay }
    var trackStyle: SubtitleStyle { style }
    var trackPlozzigenAvailable: Bool { engineFactory.plozzigenAvailable }
    var trackAuthenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)? {
        authenticatedHTTPResolver
    }

    func trackApplySubtitleStyle(_ style: SubtitleStyle) {
        applySubtitleStyle(style)
    }

    func trackRememberedSubtitle(for item: MediaItem) -> RememberedSubtitleSelection? {
        request?.usesUnidentifiedDiscTimeline == true ? nil : rememberedSubtitle(for: item)
    }

    func trackEffectiveSubtitleRule(for item: MediaItem) -> SubtitlePolicy.Rule {
        effectiveSubtitleRule(for: item)
    }

    func trackRecordAudioSelection(_ track: MediaTrack, request: PlaybackRequest?) {
        guard !didStop, let request, !request.usesUnidentifiedDiscTimeline else { return }
        let providerTrack = request.providerAudioTrack(for: track, in: engine.audioTracks, engine: currentEngineKind)
        seriesMemory.recordAudioSelection(track, for: request, providerTrack: providerTrack,
                                          decoderLocal: providerTrack == nil && request.independentAudioIDs(engine: currentEngineKind))
    }

    @discardableResult
    func trackSelectAudioTrack(_ track: MediaTrack) -> Bool {
        guard phase == .ready, !didStop else { return false }
        awaitsDiscoveredAudio = false
        if streamingOptions != nil, let request, let streaming = request.serverRenditionAudioOptions {
            if streaming.selectedAudio(in: request.audioTracks)?.id == track.id { return true }
            var snapshot = subtitleController.streamSnapshot()
            snapshot.audio = track
            restartStreamingRendition(
                tracks: snapshot,
                resumeOverride: nextEpisodeCoordinator.awaitingFirstFrame && currentResumePosition() == 0
                    ? streamingResumePosition : nil
            )
        } else {
            engine.selectAudioTrack(track)
        }
        return true
    }

    func trackRecordSubtitleSelection(_ selection: RememberedSubtitleSelection?) {
        recordSeriesSubtitleSelection(selection)
    }

    func trackRefreshSubtitleDelayAvailability() {
        refreshSubtitleDelayAvailability()
    }

    func trackPlayResolvedForImageSubtitleSwap(
        _ request: PlaybackRequest, startPosition: TimeInterval
    ) async {
        await playResolved(request, engineKind: .plozzigen, startPosition: startPosition)
    }
}

// MARK: - EngineHandoffCoordinatorHost

extension PlayerViewModel: EngineHandoffCoordinatorHost {
    var handoffStyle: SubtitleStyle { style }
    var handoffRequest: PlaybackRequest? { request }
    var handoffItemID: String { itemID }
    var handoffStartPositionOverride: TimeInterval? { startPositionOverride }
    /// Preserve only confirmed HDR criteria across a retry to prevent the panel switching to
    /// SDR and back.
    var handoffPreservedRetryRange: SourceDynamicRange? {
        effectiveDynamicRange.authoritativeRange?.isHDR == true
            ? effectiveDynamicRange.authoritativeRange
            : nil
    }
    var handoffDidStop: Bool { didStop }
    var handoffDynamicRangeLoadGeneration: UInt { dynamicRangeLoadGeneration }
    var handoffMediaServicesResumePosition: TimeInterval {
        controls.pendingSeekTarget ?? (phase == .ready
            ? currentResumePosition()
            : streamingResumePosition ?? startPositionOverride ?? request?.startPosition ?? 0)
    }

    func handoffPrepareMediaServicesRecovery() {
        stopSongWatch()
        streamingResumePosition = handoffMediaServicesResumePosition
        if phase == .ready { streamingTrackSnapshot = subtitleController.streamSnapshot() }
        streamingLoadGeneration += 1
        dynamicRangeLoadGeneration &+= 1
        streamingQuality.error = nil
        streamingQuality.failureReport = nil
        engineHandoff.cancelWatchdog()
        progressReporter.cancel()
        seekCoordinator.cancelAll()
        subtitleOverlay.cancelAll()
        phase = .loading
    }

    func handoffSetPendingPreservedDynamicRange(_ range: SourceDynamicRange?) {
        pendingPreservedDynamicRange = range
    }

    func handoffConfigureEngineCallbacks() {
        configureEngineCallbacks()
    }

    func handoffPlayResolved(
        _ request: PlaybackRequest,
        engineKind: PlaybackEngineKind,
        startPosition: TimeInterval,
        recoveryEvent: PlaybackDiagnosticJournal.Event = .compatibilityRetry
    ) async {
        recordPlayback(recoveryEvent)
        beginDiagnosticAttempt()
        await playResolved(request, engineKind: engineKind, startPosition: startPosition)
    }

    func handoffStartPlayback(forceTranscode: Bool, resumeOverride: TimeInterval?) async {
        guard !Task.isCancelled, !didStop else { return }
        recordPlayback(.compatibilityRetry)
        if forceTranscode, request != nil {
            restartStreamingRendition(forceTranscode: true, resumeOverride: resumeOverride)
            return
        }
        await startPlayback(forceTranscode: forceTranscode, resumeOverride: resumeOverride)
    }

    func handoffSetPhase(_ phase: PlayerViewModel.Phase) {
        if case .failed = phase {
            dynamicRangeLoadGeneration &+= 1
            streamingSessionMaintenance.cancel()
            if let request, request.streamingSessionID != nil {
                Task { @MainActor [self] in await releaseStreamingSession(request, reason: .failure) }
            }
        }
        if case .failed(let error) = phase {
            stopSongWatch()
            if streamingQuality.error == nil {
                streamingQuality.error = Self.streamingFailure(error, evidence: engine.streamingFailure)
            }
            capturePlaybackFailure(stage: request == nil ? .preparation
                : engine.hasPresentedVideoFrame ? .playback : .opening)
            if self.phase == .ready {
                streamingResumePosition = controls.pendingSeekTarget ?? currentResumePosition()
                streamingTrackSnapshot = subtitleController.streamSnapshot()
            } else if streamingResumePosition == nil {
                streamingResumePosition = startPositionOverride ?? request?.startPosition ?? 0
            }
            engineHandoff.cancelWatchdog()
            progressReporter.cancel()
            seekCoordinator.cancelAll()
            subtitleOverlay.cancelAll()
            engine.stop()
        }
        self.phase = phase
    }

    private func capturePlaybackFailure(stage: PlaybackDiagnosticReport.Stage) {
        recordPlaybackFailure(streamingQuality.error ?? .playback(.init(kind: .unknown)))
        let retryCodec: DirectPlayVideoCodec?
        switch streamingQuality.fallbackCodec {
        case .preferHEVC: retryCodec = .hevc
        case .preferH264: retryCodec = .h264
        default: retryCodec = nil
        }
        streamingQuality.failureReport = .onDemand(
            error: streamingQuality.error ?? .playback(.init(kind: .unknown)),
            provider: provider.kind, engine: stage == .preparation ? nil : currentEngineKind,
            stage: stage, negotiatedCodec: streamingNegotiatedVideoCodec, retryCodec: retryCodec,
            networkFile: diagnosticFailure?.networkFile
        )
    }

    func handoffHandleStartupTimeout() -> Bool {
        guard !didStop else { return false }
        HandoffDiagnostics.emit("streaming STARTUP_TIMEOUT provider=\(provider.kind.rawValue) suppliedStream=\(request != nil)")
        let evidence = engine.streamingFailure
        recordPlayback(.startupTimedOut)
        recordPlaybackFailure(evidence.map(StreamingQualityError.playback) ?? .startupTimedOut)
        if !engineHandoff.isAwaitingMediaServicesRecovery,
           (evidence?.allowsCodecFallback != false || evidence?.kind == .hdrConversion),
           retryStreamingCodecIfNeeded(failure: evidence) { return true }
        streamingQuality.error = evidence.map(StreamingQualityError.playback) ?? .startupTimedOut
        return false
    }

    private func beginDiagnosticAttempt() {
        diagnosticAttempt = UUID()
        diagnosticStartedAt = ProcessInfo.processInfo.systemUptime
        diagnosticFailure = nil
        diagnosticPhase = nil
    }

    private func recordPlayback(
        _ event: PlaybackDiagnosticJournal.Event, stopReason: PlaybackDiagnosticJournal.StopReason? = nil,
        position: TimeInterval? = nil, pipeline: PlaybackPipelineSnapshot? = nil
    ) {
        diagnosticJournal.record(
            event, session: diagnosticSession, attempt: diagnosticAttempt, facts: diagnosticFacts,
            elapsed: ProcessInfo.processInfo.systemUptime - diagnosticStartedAt, route: engine.diagnosticRoute,
            stopReason: stopReason, pipeline: pipeline, position: position
        )
    }

    private func recordPlaybackFailure(_ error: StreamingQualityError) {
        let networkFile: NetworkFilePlaybackEvidence?
        if case .networkFile = request?.playbackSource {
            networkFile = engine.networkFilePlaybackEvidence
        } else {
            networkFile = nil
        }
        let failure = PlaybackDiagnosticJournal.Failure(error, networkFile: networkFile)
        guard diagnosticFailure != failure else { return }
        diagnosticFailure = failure
        refreshDiagnosticOutputFacts()
        let journal = diagnosticJournal, session = diagnosticSession, attempt = diagnosticAttempt
        let facts = diagnosticFacts
        let elapsed = ProcessInfo.processInfo.systemUptime - diagnosticStartedAt
        let stage: PlaybackDiagnosticReport.Stage = request == nil ? .preparation
            : engine.hasPresentedVideoFrame ? .playback : .opening
        let route = stage == .preparation ? nil : engine.diagnosticRoute
        let pipeline = stage == .preparation ? nil : PlaybackPipelineSnapshot(engine.liveTelemetry)
        // Capture the failed item and attempt before retry or teardown replaces either.
        let item = stage == .preparation ? nil : engine.nowPlayingPlayer?.currentItem
        let initialEvidence = PlaybackFailureEvidence(
            route: route, firstFrameReady: stage == .playback,
            nativeCapture: item == nil ? .noItem : .pending, nativeErrors: failure.underlyingErrors
        )
        journal.record(
            .failed, session: diagnosticSession, attempt: diagnosticAttempt, facts: diagnosticFacts,
            elapsed: elapsed, route: route, failure: failure, stage: stage, evidence: initialEvidence,
            pipeline: pipeline
        )
        guard let item else { return }
        Task {
            var evidence = await NativePlaybackFailureCapture.shared.capture(item: item, fallbackError: nil)
            evidence.route = route
            evidence.firstFrameReady = initialEvidence.firstFrameReady
            if evidence.nativeErrors.isEmpty { evidence.nativeErrors = initialEvidence.nativeErrors }
            journal.record(
                .failureEvidence, session: session, attempt: attempt, facts: facts, elapsed: elapsed,
                route: route, failure: failure, stage: stage, evidence: evidence, pipeline: pipeline
            )
        }
    }

    func upNextDidPresentFirstFrame() {
        guard !didStop, let request else { return }
        // Demux may report no embedded tracks before readiness. A sidecar-only title may
        // never send another track event.
        if currentEngineKind == .plozzigen {
            subtitleController.applyInitialSubtitleSelectionIfReady(for: request)
        }
        if !isCinemaPreview { startAutoSubtitleDownloadIfNeeded(request: request) }
        guard diagnosticFirstFrameAttempt != diagnosticAttempt else { return }
        diagnosticFirstFrameAttempt = diagnosticAttempt
        if !isCinemaPreview && !presentedMainFeature {
            presentedMainFeature = true
            CommunityInsights.shared.playback(request, provider: provider)
        }
        refreshDiagnosticOutputFacts()
        recordPlayback(.firstFrame, position: engine.isPlaybackPositionReady ? engine.currentTime : nil)
    }

    private func refreshDiagnosticOutputFacts() {
        diagnosticFacts = .init(
            provider: provider.kind, engine: request == nil ? nil : currentEngineKind, request: request,
            outputCodec: engine.streamingOutputVideoCodec, outputRange: engine.streamingOutputDynamicRange,
            streamingOptions: streamingOptions ?? .init(quality: .original)
        )
    }

    static func streamingFailure(
        _ error: AppError, evidence: StreamingPlaybackFailure? = nil, streamWasSupplied: Bool = true
    ) -> StreamingQualityError? {
        if let evidence { return .playback(evidence) }
        switch error {
        case .serverUnreachable: return .playback(.init(kind: .network))
        case .unauthorized, .invalidCredentials: return .authenticationRequired
        case .accessRestricted: return .playback(.init(kind: .accessRestricted))
        case .rateLimited: return .playback(.init(kind: .rateLimited))
        case .notFound:
            return streamWasSupplied ? .playback(.init(kind: .unavailable)) : .sourceUnavailable
        case .conflict:
            return .serverRefusal("The playback request conflicts with the server’s current state.", reason: .conflictingState)
        case .invalidResponse, .unknown:
            return streamWasSupplied ? .playback(.init(kind: .unknown)) : .negotiationFailed
        case .decoding:
            return streamWasSupplied ? .playback(.init(kind: .unsupportedFormat)) : .malformedResponse
        default: return nil
        }
    }
    func handoffClearFirstFrameWait() {
        nextEpisodeCoordinator.clearFirstFrameWait()
    }
}

// MARK: - ForegroundReloadCoordinatorHost

extension PlayerViewModel: ForegroundReloadCoordinatorHost {
    var reloadPhase: PlayerViewModel.Phase { phase }
    var reloadDidStop: Bool { didStop }
    var reloadEngine: any VideoEngine { engine }
    var reloadEngineToken: UUID { engineToken }
    var reloadIsPlozzigenEngine: Bool { currentEngineKind == .plozzigen }
    var reloadIntendsPlayback: Bool { intendsPlayback }
    var reloadPlaybackSpeed: Double { controls.playbackSpeed }
    var reloadPlaybackIdentity: UInt { dynamicRangeLoadGeneration }
    var reloadPosition: TimeInterval {
        controls.pendingSeekTarget ?? (engine.isPlaybackPositionReady ? currentResumePosition() : controls.currentSeconds)
    }
    func reloadRestorePosition(_ position: TimeInterval) async throws {
        try await seekCoordinator.restoreAfterReload(to: position)
    }

    func reloadReapplyTrackSelections(to engine: any VideoEngine) {
        subtitleController.reapplyTrackSelections(to: engine)
    }

    func reloadLoadTrackOptions() {
        subtitleController.loadTrackOptions()
    }

    func reloadReconcilePaused(_ paused: Bool) {
        controls.isPaused = paused
        controls.intendsPause = paused
        nowPlaying?.refresh()
    }

    func reloadFail(_ error: AppError) {
        let position = foregroundReload.preservedPosition ?? reloadPosition
        let forceTranscode = request?.isTranscoding == true && engineHandoff.hasUsedServerTranscodeFallback
        streamingMediaSourceID = currentMediaSourceID
        engineHandoff.resetFallbackState()
        restartStreamingRendition(forceTranscode: forceTranscode, resumeOverride: position)
    }
}

// MARK: - VideoNowPlayingHost

extension PlayerViewModel: VideoNowPlayingHost {
    var nowPlayingPlayer: AVPlayer? { engine.nowPlayingPlayer }
    var nowPlayingTime: TimeInterval { engine.currentTime }
    var nowPlayingDuration: TimeInterval { engine.duration }
    var nowPlayingSpeed: Double { temporarySpeedBoostRate ?? controls.playbackSpeed }
    var nowPlayingPaused: Bool { !intendsPlayback }
    #if os(tvOS)
    var canResumeFromRepeatedPause: Bool { pausedByViewer && !controls.isPanelOpen }
    #endif
    var nowPlayingAdvancing: Bool { engine.preventsDisplaySleep }
    var nowPlayingReady: Bool {
        phase == .ready && !didStop && !isRecoveringAfterForeground
            && (!isInBackground || !engine.needsBackgroundReload)
    }
    var nowPlayingSeeking: Bool { controls.isSeeking || controls.isScrubbing }
    var nowPlayingPendingSeek: TimeInterval? { controls.pendingSeekTarget }
    var nowPlayingPrevious: MediaItem? { previousEpisode }
    var nowPlayingNext: MediaItem? { nextEpisode }
    var nowPlayingBackwardInterval: TimeInterval { playbackSettings.skipBackwardInterval.seconds }
    var nowPlayingForwardInterval: TimeInterval { playbackSettings.skipForwardInterval.seconds }
    var nowPlayingCanPlay: Bool {
        #if os(iOS)
        return !isInBackground || playbackSettings.backgroundAudio || controls.externalDisplayActive
            || pictureInPictureEngine?.continuesPlaybackInBackground == true
        #else
        return !isInBackground
        #endif
    }

    func nowPlayingSetPaused(_ paused: Bool) {
        // A tvOS remote press can also arrive as a system command. Apply it once and reveal
        // the transport only after intent changes.
        guard controls.remotePlayPause.admit(.systemCommand) else { return }
        if applyPaused(paused, origin: .systemCommand) {
            controls.remotePlayPause.onSystemCommand?()
        }
        #if os(iOS)
        if !paused, isInBackground, systemResumeTask == nil {
            systemResumeTask = Task { [weak self] in
                guard let self else { return }
                await foregroundReload.resume()
                systemResumeTask = nil
                nowPlaying?.refresh()
            }
        }
        #endif
    }

    /// Losing Now Playing to another session is not viewer input. Do not reveal controls or
    /// count it as a duplicate press.
    func nowPlayingResigned() { applyPaused(true, origin: .systemResign) }

    func nowPlayingSeek(to seconds: TimeInterval) { requestSeek(to: seconds, origin: "now-playing") }
    func nowPlayingPlayEpisode(_ item: MediaItem) { playEpisode(item) }
    func nowPlayingStop() {
        nowPlaying?.end()
        applyPaused(true, origin: .systemStop)
        shouldDismiss = true
    }
}

#endif

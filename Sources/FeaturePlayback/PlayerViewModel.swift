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

/// Orchestrates a single playback session over a `VideoEngine`.
///
/// The view model owns the provider-facing concerns — resolving a
/// `PlaybackRequest`, reporting progress so resume points stay in sync, the
/// automatic transcode fallback policy, and auto subtitle download — and drives a
/// `VideoEngine` (a `NativeVideoEngine` by default) for the actual playback
/// mechanics. The engine knows nothing about the provider; it reports *when*
/// something happens (a report-cadence tick, a playback failure) and the view
/// model decides what to do about it.
///
/// Responsibilities:
///  * resolve a `PlaybackRequest` via the provider;
///  * seek to the saved resume position on start (delegated to the engine);
///  * report progress to the server periodically + on pause/stop so resume
///    points stay in sync (Phase 1 requirement);
///  * surface a graceful error state instead of a blank screen.
@MainActor
@Observable
public final class PlayerViewModel {
    @ObservationIgnored public private(set) weak var cinemaSession: CinemaPreviewSession?
    // Stay isolated even if the presentation goes away before negotiation returns.
    let isCinemaPreview: Bool
    /// The app's effective language, pushed in from the view layer's
    /// `@Environment(\.locale)`. Kept here because the track controller is not a
    /// View and so cannot read the environment itself.
    ///
    /// Deliberately not observed: nothing should re-render merely because this
    /// changed. The language change is handled explicitly by rebuilding the
    /// track menus, and making it tracked would add a redraw dependency to every
    /// view reading this model for no benefit.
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

    /// A fully-resolved, engine-routed playback ready to be adopted verbatim —
    /// no `playbackInfo` re-resolve needed. Produced by the next-episode prefetch
    /// (``prefetchedNext``) on the outgoing player and injected into the incoming
    /// player (``adoptedResolved``) so an episode hand-off skips the network
    /// resolve, commits the right engine immediately, and reuses the already-open
    /// server session (Jellyfin) rather than minting a second one.
    public struct PrefetchedPlayback: Sendable {
        public let itemID: String
        public let request: PlaybackRequest
        public let engineKind: PlaybackEngineKind
        /// Authoritative header-probed range for an upcoming direct file. Used
        /// only to decide whether identical criteria can survive the handoff.
        public let prefetchedDynamicRange: SourceDynamicRange?
        public let inheritedPreservedDynamicRange: SourceDynamicRange?
        public let keptDisplayRange: SourceDynamicRange?
        public init(
            itemID: String,
            request: PlaybackRequest,
            engineKind: PlaybackEngineKind,
            prefetchedDynamicRange: SourceDynamicRange? = nil,
            inheritedPreservedDynamicRange: SourceDynamicRange? = nil,
            keptDisplayRange: SourceDynamicRange? = nil
        ) {
            self.itemID = itemID
            self.request = request
            self.engineKind = engineKind
            self.prefetchedDynamicRange = prefetchedDynamicRange
            self.inheritedPreservedDynamicRange = inheritedPreservedDynamicRange
            self.keptDisplayRange = keptDisplayRange
        }

        public func withPrefetchedDynamicRange(
            _ range: SourceDynamicRange?
        ) -> Self {
            Self(
                itemID: itemID,
                request: request,
                engineKind: engineKind,
                prefetchedDynamicRange: range,
                inheritedPreservedDynamicRange: inheritedPreservedDynamicRange,
                keptDisplayRange: keptDisplayRange
            )
        }

        public func inheritingPreservedDisplayMode(_ inherits: Bool, keepingRange: Bool = false) -> Self {
            Self(
                itemID: itemID,
                request: request,
                engineKind: engineKind,
                prefetchedDynamicRange: prefetchedDynamicRange,
                inheritedPreservedDynamicRange: inherits ? handoffRange : nil,
                keptDisplayRange: keepingRange || inherits ? handoffRange : nil
            )
        }

        public var handoffRange: SourceDynamicRange? {
            prefetchedDynamicRange
                ?? SourceDynamicRange.providerHint(from: request.sourceMetadata)
        }
    }

    /// True from bring-up until the engine is genuinely presenting moving frames.
    /// While it's set (and we're not in `.failed`), the bring-up spinner stays up,
    /// so the viewer sees ONE continuous loading indicator from tap → first frame
    /// instead of a spinner that vanishes the instant `engine.load()` returns and
    /// then a black gap / second in-player spinner while the picture actually
    /// Driven by ``NextEpisodeCoordinator/beginAwaitingFirstFrame(resumeClock:)``.
    public var awaitingFirstFrame: Bool { nextEpisodeCoordinator.awaitingFirstFrame }

    /// Whether the full-screen bring-up spinner should be shown: while resolving/
    /// loading, and while `.ready` but the first frame hasn't been presented yet.
    /// Off once frames advance (or on failure). Lets the view keep a single
    /// spinner across the `.loading` → `.ready` boundary.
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
            // A paused cross-clip seek may need Play before the decoder can
            // present a frame. Keep the preview transport available meanwhile.
            if isCinemaPreview && controls.intendsPause { return false }
            return (pendingNextEpisode != nil || awaitingFirstFrame || isRecoveringAfterForeground)
                && !engine.hasPresentedVideoFrame
        case .failed: return false
        }
    }

    /// Mobile presentation keeps the screen awake while playback is requested,
    /// including startup and buffering when the engine is not advancing frames.
    /// Visibility and scene activity are separate gates owned by the view.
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

    /// Set to `true` when playback reaches its natural end *and* this player was
    /// configured to auto-dismiss on completion (currently trailers). The view
    /// observes this and dismisses itself. Ignored for regular library playback,
    /// which keeps the finished frame on screen as before.
    public private(set) var shouldDismiss = false

    /// Best available source range for this playback. Provider metadata is only
    /// an early hint for Plozzigen; its demux probe replaces it authoritatively.
    /// Native AVPlayer keeps its historical metadata-or-SDR behavior.
    public private(set) var effectiveDynamicRange: EffectiveDynamicRange =
        .native(metadata: nil)

    /// Range whose Plozzigen criteria intentionally remain applied across this
    /// probe (same-range handoff or fresh-engine retry). A matching probe needs no
    /// settle callback; a correction still waits behind black for the real switch.
    public private(set) var inheritedPreservedDynamicRange: SourceDynamicRange?
    public var inheritsPreservedDisplayMode: Bool {
        inheritedPreservedDynamicRange != nil
    }

    /// Changes for every load even when two consecutive loads have the same
    /// pending-range value, allowing the view to restart its pre-probe veil.
    public private(set) var dynamicRangeTransitionToken = UUID()

    /// With both tvOS matching settings off, fade without waiting for a handshake.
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

    /// Which display handshake leaving this playback has to hide, or `nil` for
    /// none (a quick on-demand fade without a display-settle wait).
    ///
    /// tvOS only. The veil exists to cover an HDMI mode switch, and only tvOS
    /// drives one — `makeDisplayCriteria` is `#if os(tvOS)`, and the
    /// mode-switch-end notification the veil waits on doesn't exist elsewhere. On
    /// iOS a veil would be black held over nothing, and since nothing would ever
    /// report a settle it would run to its full timeout on every single exit.
    ///
    /// An unknown/HDR Plozzigen probe counts as a dynamic-range exit because the
    /// engine may already have begun a display switch before publishing facts. Everything
    /// else falls through to the frame-rate case: tvOS exposes no way to ask
    /// whether *Match Frame Rate* is on, so when the viewer leaves that fade
    /// enabled we cover the exit unconditionally — with the tighter frame-rate
    /// hold, so an SDR title still returns to Home promptly.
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

    /// Whether the enter-path dynamic-range veil is allowed for this profile.
    /// tvOS only, for the same reason as ``exitVeilKind``.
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

    /// Shared, observable transport state for the custom player overlay. The
    /// view model writes live playback facts here; the input controller writes
    /// scrub state; the SwiftUI overlay reads.
    public let controls = PlayerControlsModel()

    public func updateArtworkPolicy(_ policy: ArtworkPresentationPolicy) {
        let policy = policy.forArea(.playback)
        guard controls.artworkPolicy != policy else { return }
        controls.artworkPolicy = policy
        nowPlaying?.artworkPolicyChanged()
    }

    /// Drives Plozz's **owned** subtitle overlay during playback. The view model
    /// parses a selected text sidecar into cues, loads them here, and suppresses
    /// the engine's own subtitle draw — so our renderer (full styling, HDR
    /// luminance, live offset) owns every text-subtitle pixel. Image-based
    /// subtitles still route to the hybrid engine.
    public let liveSubtitles = LiveSubtitleModel()

    /// Invoked when the viewer edits the subtitle **appearance** in the in-player
    /// Style screen, so the host (AppShell) can persist the new look to the
    /// profile's appearance store. Set by whoever constructs the view model;
    /// defaults to a no-op (e.g. previews / tests). See ``applySubtitleStyle(_:)``.
    public var onSubtitleStyleChanged: (SubtitleStyle) -> Void = { _ in }
    /// Owns the subtitle-overlay cue-load pipeline (primary + secondary sidecar
    /// fetch/parse/apply and their one-at-a-time task lifecycle). Set at the end of
    /// `init`; the view model keeps ownership of subtitle *selection* and drives
    /// this collaborator to (re)load or clear the overlay streams.
    @ObservationIgnored private var subtitleOverlay: SubtitleOverlayLoader!

    private let provider: any MediaProvider
    /// Optional offline-download seam. When it reports a completed local copy for
    /// the item, `resolveAndRoute` rewrites the request to play that `file://`
    /// asset. `nil` (the default) makes offline resolution a strict no-op.
    private let offlinePlaybackResolver: (any OfflinePlaybackResolving)?
    private let itemID: String
    private let playbackSourceAccountID: String?
    /// The item already selected by the UI. When it has a completed local copy,
    /// playback can start without first contacting the provider.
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
    /// Short id used only to pair a construction with its deallocation in the
    /// lifecycle log.
    private let instanceID = String(UUID().uuidString.prefix(4))
    @ObservationIgnored let diagnosticSession = UUID()
    @ObservationIgnored private var diagnosticAttempt = UUID()
    @ObservationIgnored private var diagnosticStartedAt = ProcessInfo.processInfo.systemUptime
    @ObservationIgnored private var diagnosticFacts: PlaybackDiagnosticJournal.Facts
    @ObservationIgnored private var diagnosticFailure: PlaybackDiagnosticJournal.Failure?
    @ObservationIgnored private var diagnosticPhase: PlaybackDiagnosticJournal.Phase?
    @ObservationIgnored private var diagnosticFirstFrameAttempt: UUID?
    @ObservationIgnored private var diagnosticServerAttempts: [String: UUID] = [:]
    @ObservationIgnored private let diagnosticJournal: PlaybackDiagnosticJournal
    /// The chosen `MediaVersion.id` (Jellyfin `MediaSourceId` / Plex `Media` id)
    /// to play when the title has multiple versions; `nil` plays the default.
    private let mediaSourceID: String?
    private let behavior: SubtitleBehavior
    private let subtitleProfileID: String?
    private var style: SubtitleStyle
    /// The resolved per-content-type subtitle policy for this profile (design
    /// §5.0/§5.3): base mirrors `behavior`, with optional per-category
    /// overrides ("forced-only on movies, full subs on anime"). Read-only here —
    /// the Settings UI owns edits — and resolved once per playback, so it's a
    /// value, not a live store. Defaults to inheriting the caption settings, so a
    /// profile that set no overrides behaves exactly as before.
    private let subtitlePolicy: SubtitlePolicy
    /// The resolved per-content-type audio-language policy for this profile: base
    /// preference mirrors `playbackSettings.audioLanguagePreference`, with optional
    /// per-category overrides ("original audio for anime, device language for
    /// everything else"). Read-only here — the Settings UI owns edits — and
    /// resolved once per playback. Defaults to inheriting the playback settings, so
    /// a profile that set no overrides behaves exactly as before.
    private let audioPolicy: AudioPolicy
    /// Per-profile playback prefs, including the per-kind skip modes and which
    /// community marker sources to consult.
    private let playbackSettings: PlaybackSettings
    public var volumeBrightnessGesturesEnabled: Bool { playbackSettings.volumeBrightnessGestures }
    @ObservationIgnored private var dolbyVisionFELOverride: Bool?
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
                // A new load or player teardown owns the session.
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

    public func setDolbyVisionFELConversion(_ enabled: Bool) {
        guard !didStop, phase == .ready, controls.felConversion.isAvailable,
              controls.felConversion.isEnabled != enabled else { return }
        dolbyVisionFELOverride = enabled
        controls.felConversion.isEnabled = enabled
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
        // A conversion can be refused before the server supplies a stream.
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
    /// Per-profile spoiler protection, used to mask the Up Next card's thumbnail
    /// and title for an unwatched next episode (the common case). Pure value type.
    let spoilerSettings: SpoilerSettings
    /// Owns per-profile per-series audio/subtitle memory (key derivation, gated
    /// reads/writes, cross-server reconciliation). Constructed from the injected
    /// store, fallback account id, and the profile toggles; a `nil` store disables
    /// the feature (tests, previews).
    private let seriesMemory: SeriesTrackMemory
    #if canImport(UIKit)
    @ObservationIgnored private var manuallySelectedVideoZoom: PlayerVideoZoom?
    #endif
    /// Loads server-detected skip segments once playback is ready; cancelled on
    /// stop. Best-effort — a failure leaves the skip button simply unavailable.
    private var segmentsTask: Task<Void, Never>?
    /// Clears the transient "Skipping…" auto-skip notice after a short delay.
    private var autoSkipNoticeTask: Task<Void, Never>?
    /// Best-effort Trakt scrobbler. Receives the same start/pause/stop lifecycle
    /// as the in-app progress report so watches sync to Trakt. A no-op when Trakt
    /// is unconfigured or disconnected.
    private let scrobbler: any TraktScrobbling
    /// Community skip-marker databases (IntroDB / TheIntroDB), consulted as a
    /// backup to the server's own markers when enabled in settings.
    private let communitySkipMarkers: any CommunitySkipMarkerFetching
    /// Explicit start position (seconds) that overrides the provider's resume
    /// point when set. `nil` keeps the default behaviour (derive from the
    /// `PlaybackRequest`); `0` forces "start over"; a positive value resumes.
    private let requestedStartPosition: TimeInterval?
    private var startPositionOverride: TimeInterval? {
        if isCinemaPreview { return requestedStartPosition ?? 0 }
        guard let requestedStartPosition, requestedStartPosition > 0,
              let initialPlaybackItem, initialPlaybackItem.resumePosition == requestedStartPosition,
              let history = provider.trackerWatchHistory, history.enabled else { return requestedStartPosition }
        // A cached card's resume is not a user-selected seek or a continuation.
        return history.project(request?.item ?? initialPlaybackItem).resumePosition
    }

    /// Builds the engine for a routed ``PlaybackEngineKind``. Injected by the
    /// composition root so this module never depends on the VLCKit engine.
    private let engineFactory: EngineFactory
    let authenticatedHTTPResolver:
        (any AuthenticatedHTTPResourceResolving)?
    /// Device/display/audio policy the router uses to pick an engine.
    private let capabilities: MediaCapabilities

    /// Owns the active engine instance and everything about swapping it:
    /// construction, the re-host token, the stall watchdog, and the cross-engine
    /// failure fallback chain. Built at the end of `init` (needs `self` as host).
    @ObservationIgnored private var engineHandoff: EngineHandoffCoordinator!

    /// The active engine. Owned by ``engineHandoff``; read here through a thin
    /// forwarder so the rest of the view model is unchanged.
    private var engine: any VideoEngine { engineHandoff.engine }
    /// Which engine ``engine`` currently is, so swaps know the alternate. Owned by
    /// ``engineHandoff``; read here through a thin forwarder.
    private var currentEngineKind: PlaybackEngineKind { engineHandoff.currentEngineKind }
    /// Bumped whenever ``engine`` is swapped, so the SwiftUI player re-hosts the
    /// new engine's bare video surface (`.id(engineToken)`). Owned by
    /// ``engineHandoff``; read here through a thin forwarder.
    public var engineToken: UUID { engineHandoff.engineToken }
    /// Fences probe updates when the same engine instance is asked to load a new
    /// request. Engine swaps are additionally fenced by `engineToken`.
    private var dynamicRangeLoadGeneration: UInt = 0
    // A subtitle-triggered reload can leave phase/engine ready through the pre-commit yield.
    @ObservationIgnored private var readySpeedBoostLoadGeneration: UInt?
    /// Run-loop yield that lets SwiftUI paint the pre-probe veil before an engine
    /// swap. Internal so lifecycle tests can suspend this exact race window.
    @ObservationIgnored var preEngineCommitYield:
        @MainActor @Sendable () async -> Void = {
            await PlayerViewModel.yieldToRunLoop()
        }

    /// Bumped the moment a request resolves and the engine is committed (before
    /// the engine's `load()` is even awaited), so the diagnostics overlay can
    /// populate its Engine / Source / codec rows during loading and on failure —
    /// not just once playback reaches `.ready`. Lets the user see *why* a file is
    /// stuck instead of an opaque spinner.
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
    @ObservationIgnored var streamingSessionMaintenance = StreamingSessionMaintenance()
    @ObservationIgnored private var systemResumeTask: Task<Void, Never>?
    @ObservationIgnored private var isInBackground = false
    #if os(iOS)
    public let automaticPiP = AutomaticPictureInPictureHandoff()
    #endif
    /// Owns manual + automatic remote-subtitle acquisition (search / download /
    /// post-download poll). Set at the end of `init` (needs `self` as its host).
    private var subtitleAcquisition: RemoteSubtitleAcquisition!
    /// Owns the in-player audio/subtitle **track selection** state machine (menu
    /// building, per-pick routing across engines/id-spaces, load-time default,
    /// dual line, hot-loaded downloads). Built at the end of `init`.
    @ObservationIgnored private var subtitleController: SubtitleTrackController!

    /// Seek pipeline (request coalescing, deferred commit debounce, drain loop,
    /// post-seek resume confirmation). Owned by a dedicated collaborator so the
    /// fragile `isSeeking` clear-on-return and `intendsPause` phantom-`.playing`
    /// gate live in one testable place. The view model forwards `requestSeek` /
    /// `seek(to:)` to it and drives its teardown from `stop()`.
    private var seekCoordinator: SeekScrubCoordinator!

    /// The single source of truth for "should the video be playing right now",
    /// driven by transport commands and scene suspension through `applyPaused`. Unlike
    /// `engine.isPaused` / `controls.isPaused`, it is never written by the engine
    /// state mirror, so it stays correct even while the engine transiently
    /// settles to rate-0 after a seek. All post-seek resume and transport
    /// decisions key off this, not the (mirror-polluted) paused flags. Defaults
    /// true because load auto-plays.
    private var intendsPlayback = true

    private struct TemporarySpeedBoost {
        let engineToken: UUID
        let loadGeneration: UInt
        let rate: Double
    }
    private var temporarySpeedBoost: TemporarySpeedBoost?

    /// The effective hold speed, never the selected or persisted preference.
    public var temporarySpeedBoostRate: Double? {
        guard let boost = temporarySpeedBoost,
              boost.engineToken == engineToken,
              boost.loadGeneration == dynamicRangeLoadGeneration else { return nil }
        return boost.rate
    }

    /// Keeps the existing full-screen loading indicator visible while a suspended
    /// engine rebuilds its media pipeline at the preserved position. Owned by
    /// ``ForegroundReloadCoordinator``; forwarded so `showBringUpSpinner` reads it.
    public var isRecoveringAfterForeground: Bool { foregroundReload.isRecovering }

    /// Persisted player preferences (e.g. last-used playback speed).
    private let preferencesStore: PlaybackPreferencesStoring

    /// When `true`, the player dismisses itself once playback reaches the natural
    /// end of the stream. Used for trailers, which should close when finished;
    /// regular library playback leaves this `false`.
    private let autoDismissOnEnd: Bool

    /// Episode the player will advance to when this one ends, and the neighbor
    /// behind it — both `nil` for movies/trailers/last episode. Resolved once via
    /// ``neighborResolver`` after load so the controls can offer next/previous
    /// mid-playback and so a clean playthrough auto-advances instead of dismissing.
    public private(set) var nextEpisode: MediaItem?
    public private(set) var previousEpisode: MediaItem?

    /// A resolved, engine-routed playback for the NEXT episode, prefetched during
    /// this episode so the hand-off is near-instant. Owned by
    /// ``nextEpisodeCoordinator``; surfaced here for the hand-off callers.
    public var prefetchedNext: PrefetchedPlayback? { nextEpisodeCoordinator.prefetchedNext }

    /// A prefetched playback injected at init by the OUTGOING episode's player, to
    /// be adopted by ``startPlayback`` instead of re-resolving over the network.
    private var adoptedResolved: PrefetchedPlayback?
    private var pendingPreservedDynamicRange: SourceDynamicRange?
    @ObservationIgnored private var pendingKeptDisplayRange: SourceDynamicRange?

    /// Resolves the surrounding episodes (previous, next) for the playing item,
    /// off the main actor. `nil` for non-episode playback.
    private let neighborResolver: (@Sendable () async -> (previous: MediaItem?, next: MediaItem?))?

    /// Resolves the playing episode's *series-level* external IDs (off the main
    /// actor) and merges them into the scrobble item so trackers that need the
    /// show's ids — Simkl — can match an episode whose metadata only carries
    /// episode-level ids. `nil` for non-episode playback.
    private let seriesIDResolver: (@Sendable () async -> [String: String]?)?

    /// Set when the player wants to advance to a different episode — either at
    /// natural end (auto-advance) or from a manual next/previous jump. The
    /// ``PlayerPresentation`` observes this and swaps the VM in-place so the
    /// full-screen cover never dismisses (no series-page flash).
    public var pendingNextEpisode: MediaItem? {
        willSet {
            if newValue != nil { endTemporarySpeedBoost() }
        }
    }
    public let playlistContext: VideoPlaylistPlaybackContext?
    public let episodeBrowser: PlayerEpisodeBrowser?

    // MARK: Continue Watching tab (#388)

    /// Home's Continue Watching row, supplied by the shell that presents the player.
    @ObservationIgnored public var continueWatchingSnapshot: @MainActor () -> [MediaItem] = { [] } {
        didSet { observeContinueWatching() }
    }
    private let continueWatching = PlayerContinueWatchingModel()

    /// The row as the player shows it: without what is playing now, nor other
    /// episodes of the same show (Apple's TV app leaves those out too).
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

    /// A title picked in the Continue Watching tab. ``PlayerPresentation``
    /// observes it and swaps the player in place, at that title's resume point.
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
    /// The member requested for an in-place playlist handoff. Index, not ID,
    /// distinguishes repeated entries in a saved playlist.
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

    /// Durable cross-server convergence hook, called once on `stop()` with the final
    /// position and watched percentage. The AppShell wires this to enqueue a
    /// ``WatchMutation`` so the watch fans out (resume / played+Trakt) to **every**
    /// server holding the title and survives relaunch — independent of the live
    /// per-report path, which only touches the launch server. Defaults to a no-op so
    /// the player is usable standalone / in tests.
    private let onPlaybackStopped: @Sendable (_ position: TimeInterval, _ watchedPercent: Double) -> Void
    private let onPlaybackStoppedWithoutProgress: @Sendable () -> Void
    @ObservationIgnored private var suppressesShellProgress = false

    /// Called once the live playback session has actually begun (right after the
    /// first `.start` report). The AppShell wires this to register the streaming
    /// server as a live session so the convergence reconciler defers out-of-band
    /// writes against it until playback ends — a mid-play drain can never disturb
    /// the now-playing session. Idempotent on the receiver. Defaults to a no-op.
    private let onPlaybackStarted: @Sendable (MediaItem) -> Void
    private let scrobblesLibraryItem: Bool

    /// Periodic mid-playback convergence hook, called roughly every
    /// ``checkpointInterval`` seconds of continuous play with the current position
    /// and watched percentage. The AppShell wires this to enqueue a ``WatchMutation``
    /// into the durable outbox so progress fans out to **other** servers within a
    /// minute *without* the user pressing Back (a "walk away" mid-movie still
    /// converges). The launch server stays deferred by the live-session guard until
    /// `stop()`, so its now-playing session is never disturbed. Enqueue is a local
    /// actor + small disk write — never a network round-trip on this path. Defaults
    /// to a no-op so the player is usable standalone / in tests.
    private let onPlaybackCheckpoint: @Sendable (_ position: TimeInterval, _ watchedPercent: Double) -> Void

    /// How often (seconds) the periodic convergence checkpoint fires during
    /// continuous play. ~60s is the agreed compromise: a casual "walk away"
    /// propagates to other servers within a minute, while servers and their Trakt
    /// plugins aren't spammed. Tunable; `0` (or non-positive) disables the loop.
    private let checkpointInterval: TimeInterval

    /// Owns progress reporting (provider + Trakt lifecycle fan-out) and the
    /// periodic convergence-checkpoint loop. Set at the end of `init` (needs
    /// `self` as its host). Driven from playback start / setPaused / stop / the
    /// engine progress callback / background lifecycle.
    private var progressReporter: WatchProgressReporter!

    /// Owns the fast-hand-off next-episode machinery: the one-shot next-episode
    /// prefetch (eager for idempotent providers, windowed for Jellyfin), the
    /// spoiler-aware Up Next card, and the single bring-up first-frame gate. Set
    /// at the end of `init` (needs `self` as its host).
    private var nextEpisodeCoordinator: NextEpisodeCoordinator!

    /// Owns the background → foreground lifecycle reconciliation (generation
    /// bookkeeping + engine rebuild + paused-state restore). Set at the end of
    /// `init` (needs `self` as its host). Not `@ObservationIgnored` so
    /// `isRecoveringAfterForeground` observes its `isRecovering` for the spinner.
    private var foregroundReload: ForegroundReloadCoordinator!

    /// Optional playback bring-up started eagerly in `init` so the (network-bound)
    /// `playbackInfo` resolution and engine warm-up overlap the SwiftUI fullscreen
    /// navigation transition instead of starting only once the view appears. The
    /// view's `load()` adopts (awaits) this task rather than starting a second
    /// bring-up; `stop()` cancels it so a Back during the transition tears down
    /// cleanly via the cancellation checks in `startPlayback`.
    private var prefetchTask: Task<Void, Never>?
    /// When the current bring-up began, for hand-off latency telemetry
    /// (``HandoffDiagnostics``). `nil` until ``startPlayback`` runs.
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
        // The adopted-prefetch engine boot (skip the native→Plozzigen swap) lives
        // in ``EngineHandoffCoordinator``'s init, built at the end of this init.
        PlaybackInstrumentation.increment(.viewModel)
        // Pair every construction with its deinit in the log. The live-instance
        // counter tells us models are leaking but not which construction never
        // died; matching INIT/DEINIT ids does.
        HandoffDiagnostics.emit(
            "vm LIFECYCLE init id=\(instanceID) live=\(PlaybackInstrumentation.count(.viewModel))"
        )
        self.controls.cinemaSession = cinemaSession
        // A preview always starts at normal speed, independent of the feature.
        self.controls.playbackSpeed = cinemaSession == nil ? preferencesStore.loadPlaybackSpeed() : 1
        self.controls.skipGesture.backwardInterval = playbackSettings.skipBackwardInterval
        self.controls.skipGesture.forwardInterval = playbackSettings.skipForwardInterval
        self.controls.skipGesture.seekWithoutPausing = playbackSettings.seekWithoutPausing
        self.controls.skipGesture.showsControlsOnTap = playbackSettings.showsControlsOnTap
        self.controls.skipGesture.jumpWithoutShowingControls = playbackSettings.jumpWithoutShowingControls
        self.controls.upNextCard.leadSeconds = TimeInterval(playbackSettings.upNextLeadSeconds)
        // Seed the overlay with the profile's persisted subtitle appearance so a
        // selected subtitle renders in the user's style from the first cue.
        self.liveSubtitles.style = style
        // Seed the controls mirror so the in-player appearance editor opens on the
        // viewer's current style rather than the bare default.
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
        // Boot the engine the hand-off already resolved (adopted prefetch) or a
        // fresh native engine. Owning this in the coordinator keeps the "know the
        // engine before it even starts" path — no mid-bring-up native→Plozzigen
        // swap, one loading indicator — alongside the swap/watchdog/fallback it
        // drives later.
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

        // Kick off bring-up now so playbackInfo + engine warm-up run *during* the
        // navigation transition. `load()` (from the view's `.task`) adopts this
        // task; `stop()` cancels it on an early Back.
        // `itemKind` is worth its width: a mismatch between it and `item` (an
        // "episode" carrying a series id) is unplayable, and is invisible from
        // the id alone.
        HandoffDiagnostics.emit(
            "viewModel INIT item=\(itemID) provider=\(provider.kind.rawValue) "
                + "itemKind=\(offlineItem?.kind.rawValue ?? "unknown")"
        )
        prefetchTask = Task { @MainActor [weak self] in
            await self?.startPlayback(forceTranscode: false, resumeOverride: continuation?.position)
        }
        if streamingOptions != nil || isCinemaPreview { streamingInitialLoad = prefetchTask }
        // Resolve next/previous episodes in the background so a clean playthrough
        // auto-advances and controls can offer a mid-play jump. Never blocks bring-up.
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
            // Jellyfin (non-idempotent) next-episode prefetch fires once the
            // hand-off window opens; idempotent providers prefetch eagerly instead.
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
            // Re-weaken for the Task. The enclosing closure is [weak self], but
            // `guard let self` makes it strong again, and a bare `Task { self }`
            // then keeps the whole player alive for as long as the task lives —
            // which, if the failure handling awaits something that never
            // completes, is forever. This is the only strongly-captured task in
            // the model, and engine failures are routine (a codec the engine
            // can't read, a cancelled connection), so it fires on ordinary
            // playback rather than only in exotic cases.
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
        // Engines that discover tracks asynchronously (Plozzigen) tell us to
        // rebuild the options menu once their lists arrive — otherwise the menu,
        // built once at playResolved, stays empty for the whole session. This is
        // also the moment Plozzigen's tracks first become known, so it's where we
        // route its load-time default subtitle through the overlay.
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
        // Engines that decode subtitles themselves (Plozzigen) push their active
        // cues here; the live overlay model draws them on the same SDR renderer as
        // native. Guarded by live-feed mode inside the model, so it's inert unless
        // a Plozzigen subtitle is actually selected.
        engine.onSubtitleCues = { [weak self] cues in
            guard let self, self.engineToken == callbackEngineToken else { return }
            self.liveSubtitles.tick(self.engine.subtitlePresentationTime)
            self.liveSubtitles.updateLiveCues(cues)
            #if DEBUG
            if self.subtitleController.selectedSubtitleTrackID != nil {
                self.subtitleController.setPrimarySubtitleDiagnostic(route: "live-feed", cues: cues.count)
            }
            #endif
        }
        // Same as above but for the engine's SECONDARY (dual) subtitle stream. This
        // is the dual-subtitle path for embedded tracks that have no fetchable
        // sidecar URL (e.g. Plex direct-play MKV): AetherEngine/Plozzigen decodes
        // the second track itself and pushes its cues here. Inert unless
        // `beginSecondaryLiveFeed()` has been called (guarded inside the model).
        engine.onSecondarySubtitleCues = { [weak self] cues in
            guard let self, self.engineToken == callbackEngineToken else { return }
            self.liveSubtitles.tick(self.engine.subtitlePresentationTime)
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

    /// Called when the active engine reports a clean playthrough to the end of the
    /// stream. Auto-advances to the next episode when one is queued and the
    /// profile allows it, otherwise dismisses so the player never freezes on the
    /// final frame — closing the full-screen cover back onto whatever presented
    /// it (a detail page, Home, search), which is where "returns to detail" in the
    /// older note here actually came from.
    ///
    /// This path used to advance unconditionally, which is what made "turn the Up
    /// Next card off and the next episode still plays" (#22) — the card was the
    /// only thing that looked like it governed advancing, and it never reached
    /// here. Autoplay is its own setting now, and this is the path it governs.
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

    /// Requests a swap to another episode mid-playback (or at end). The
    /// ``PlayerPresentation`` observes ``pendingNextEpisode`` and handles the
    /// actual VM swap so the full-screen cover stays up.
    public func playEpisode(_ episode: MediaItem) {
        guard !didStop, pendingNextEpisode == nil, pendingContinueWatching == nil, pendingPlaylistSelection == nil else { return }
        pendingNextEpisode = episode
    }

    /// Loads the surrounding episodes so controls can offer next/previous and a
    /// clean end auto-advances. Best-effort; silent on failure.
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
        // Eagerly prefetch the next episode's resolved stream when the provider's
        // `playbackInfo` is idempotent (Plex, SMB share) — safe to resolve the
        // moment it's known, for a near-instant hand-off. Jellyfin (a
        // session-minting POST) defers to the hand-off window instead; see
        // ``NextEpisodeCoordinator/maybeStartWindowedNextPrefetch(trigger:)``.
        if nextEpisode != nil, playlistContext == nil {
            if provider.kind.playbackInfoIsIdempotent {
                nextEpisodeCoordinator.startNextEpisodePrefetch(trigger: "eager")
            } else {
                // Playback may already be inside the hand-off window if neighbor
                // resolution completed after a seek/progress tick. Re-evaluate
                // here so that ordering cannot strand the prefetch until EOF.
                nextEpisodeCoordinator.maybeStartWindowedNextPrefetch(
                    trigger: "neighbor-windowed")
            }
        }
    }

    // MARK: - Next-episode hand-off (forwarders to NextEpisodeCoordinator)

    /// Hands the prefetched next-episode resolution to the incoming player.
    /// Returns `nil` when there's no prefetch or it doesn't match `itemID` (the
    /// hand-off then resolves normally). Call this synchronously BEFORE `stop()`.
    /// Public: the ``PlayerPresentation`` advance path (AppShell) drives it.
    public func consumePrefetchedNext(matching itemID: String) -> PrefetchedPlayback? {
        nextEpisodeCoordinator.consumePrefetchedNext(matching: itemID)
    }

    /// Keeps the current display criteria alive while preparing any episode,
    /// not just the eagerly prefetched next one. The caller owns the returned
    /// session until an incoming player adopts it or `discardEpisodeHandoff` runs.
    public func prepareEpisodeHandoff(to episode: MediaItem) async -> PrefetchedPlayback? {
        guard !didStop, !Task.isCancelled else { return nil }
        let prepared = await nextEpisodeCoordinator.prepareHandoff(to: episode)
        guard !didStop, !Task.isCancelled else {
            if let prepared { await nextEpisodeCoordinator.releaseSession(prepared.request) }
            return nil
        }
        return prepared
    }

    /// A dismissed presentation must release its unadopted server session and
    /// clear any display criteria intentionally retained by the outgoing stop.
    public func discardEpisodeHandoff(_ prepared: PrefetchedPlayback?) async {
        if didStop { engine.stop() }
        if let prepared { await nextEpisodeCoordinator.releaseSession(prepared.request) }
    }

    /// Whether the panel's display mode should be kept across this hand-off.
    /// Public: the advance path (AppShell) reads it to decide whether to preserve
    /// the display mode across the VM swap.
    public func shouldPreserveDisplayMode(forNext next: PrefetchedPlayback?) -> Bool {
        nextEpisodeCoordinator.shouldPreserveDisplayMode(forNext: next)
    }

    /// Whether a kept display mode needs no further switch for `next`, so the
    /// incoming player can inherit it instead of waiting out a frame-rate change.
    public func expectsUnchangedDisplayMode(forNext next: PrefetchedPlayback?) -> Bool {
        nextEpisodeCoordinator.expectsUnchangedDisplayMode(forNext: next)
    }

    /// Advances to the resolved next episode from the player's episode controls.
    /// Routes through ``playEpisode`` so the full-screen cover stays up (no flash).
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

    /// Dismisses the Up Next card for the current video without advancing
    /// (card Menu / swipe-up), so it won't keep grabbing focus during credits.
    public func dismissUpNextCard() {
        controls.upNextCard.dismissed = true
    }

    /// Back from a version choice can return to the card until the outgoing video ends.
    public func restoreUpNextAfterCancelledChoice() -> Bool {
        guard !didStop, !didReachNaturalEnd, pendingNextEpisode != nil || pendingPlaylistSelection != nil,
              controls.upNextCard.disposition == .advancing else { return false }
        pendingNextEpisode = nil
        pendingPlaylistSelection = nil
        controls.upNextCard.disposition = .manualRetry
        return true
    }

    /// Fetches the playing episode's series-level ids and folds them into the
    /// item's `providerIDs` under the `Series*` namespace, so scrobblers that
    /// need the show's id (Simkl) can match an episode that only carried
    /// episode-level ids. Best-effort: a miss leaves scrobble behavior unchanged.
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
        // Now that the series' cross-server ids are resolved (or were already
        // present), reconcile per-series memory so a choice made on another
        // server transfers to this episode.
        reconcileSeriesMemoryAcrossServers()
    }

    // MARK: - Engine selection / swapping
    //
    // Engine construction, swapping, the re-host token, the stall watchdog, and
    // the cross-engine failure fallback chain all live in `EngineHandoffCoordinator`
    // (`engineHandoff`). The view model keeps the bring-up orchestration
    // (`playResolved` / `startPlayback`) and hands the mechanics there.

    /// Yields one main-runloop turn so SwiftUI can reconcile engine-swap state
    /// (including the loading-phase video surface host) before `engine.load()`.
    private static func yieldToRunLoop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    /// Loads stream info, configures the player, and seeks to resume.
    public func load() async {
        // Adopt the eager bring-up started in `init` (so we never resolve/bring up
        // twice). If it already ran (or was cancelled), fall through to a normal
        // load on a later, explicit call.
        if let task = prefetchTask {
            prefetchTask = nil
            await task.value
            return
        }
        await startPlayback(forceTranscode: false, resumeOverride: nil)
    }

    /// Resolves a stream and brings up the player. `forceTranscode` asks the
    /// provider to bypass direct play (used by the automatic fallback); when set,
    /// `resumeOverride` carries the position the failed attempt reached so the
    /// retry resumes there instead of the provider's stale resume point.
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
                // Adopt the request the previous episode prefetched for us. Skips
                // the network `playbackInfo` resolve entirely (near-instant
                // hand-off) and REUSES its already-open session (Jellyfin) so
                // exactly one server session ever exists. The engine is already
                // routed, so it commits correctly on the first commit — no
                // native→Plozzigen swap, one continuous loading spinner.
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
            // A user-initiated Back during playbackInfo resolution should NOT
            // proceed to bring up an engine that will immediately be torn down —
            // short-circuit cleanly without going through the failure path.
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
            // A direct next episode may have been prefetched before the viewer changed mixes.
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

            // Enrich the episode with its series-level ids in the background so the
            // first scrobble can identify the show on trackers that require it, then
            // reconcile cross-server per-series memory. Runs for any episode: even
            // without a resolver the item may already carry series ids to reconcile.
            if !isCinemaPreview, request.item.kind == .episode && !request.usesUnidentifiedDiscTimeline {
                enrichTask = Task { @MainActor [weak self] in await self?.enrichSeriesIDs() }
            }

            // An explicit override wins over the provider's resume point so the
            // caller can force "start over" (0) or resume from a chosen second.
            // Apply the profile's "resume rewind" nudge so returning to a
            // partially-watched title starts a few seconds earlier — but only for
            // a genuine resume (base > 0; "start over" stays 0) and never on the
            // engine/transcode fallback retry (`resumeOverride`), which must land
            // exactly where the failed attempt was so the nudge can't compound
            // across retries.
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
            // Leave `phase` as `.loading`; the view is dismissing.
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

    /// Resolves a stream via the provider and picks its engine — the pure,
    /// network half of bring-up, with NO engine mutation or side effects on
    /// `self`. Shared by the current-item load (``startPlayback``) and the
    /// next-episode prefetch (``startNextEpisodePrefetch``) so both route
    /// identically. The returned ``PrefetchedPlayback`` carries everything the
    /// engine commit needs, so a prefetched result can be adopted verbatim.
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
            // The entire point of this path is zero-network local playback. Anime
            // has a trustworthy local answer; other content defers to remembered,
            // explicit, device, or embedded/default track policy rather than waiting
            // for TMDb while offline.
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
                    // Some Plex servers reject the combined offer but accept H.264 alone.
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
        // Offline choke point: if a completed download exists for this item,
        // rewrite the request to play the local `file://` asset so BOTH engines
        // play it with zero engine changes. Strictly additive — a no-op when no
        // resolver is injected or no local copy exists (proven byte-identical by
        // `OfflineRequestRewriteTests`).
        // The provider returns catalog metadata, not the viewer's transient file choice.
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
        // Steer the engine's INITIAL active audio track by language (no reload)
        // from the prefer-original-language policy. Computed here so every
        // playResolved entry (initial, adopted prefetch, and cross-engine
        // fallback, which reuse self.request) inherits it. Subtitle language
        // steering is intentionally left empty — Plozz owns subtitle selection
        // via the SDR overlay, so the engine must not activate its own track.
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

    /// Rewrites a resolved request to play a local `file://` asset when a completed
    /// offline download exists (`localURL != nil`), otherwise returns the request
    /// UNCHANGED (byte-identical) so default behavior is preserved.
    ///
    /// The rewrite swaps only the *source*: it moves the local file into the legacy
    /// `streamURL` field — the direct-play field BOTH engines already consume —
    /// clears every network/managed source (`playbackSource`, `originalFileSource`,
    /// `externalAudioURL`, `localRemuxSource`), and marks it a non-manifest direct
    /// play. All other
    /// resolved facts (item, tracks, start position, source metadata used for
    /// engine routing) are preserved, so engine selection stays consistent with a
    /// direct-played copy of the same media.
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

    /// Replaces only the rendition, not the title, account, file, or playback intent.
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
        // No player clock exists after an initial negotiation refusal. Leave the resume
        // intent unset so the next successful decision can supply the server's position.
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
        // Stop the old byte stream immediately, especially when leaving Wi-Fi.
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
            // A codec retry must encode the replacement, not stream-copy the
            // same compatible-looking bitstream that just failed.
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
        // A Plex relay can refuse original-file bytes while serving authorized HLS for the same part.
        // Switching decoders would just open that file again. Ask Plex for a fresh streaming decision.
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
            // Ordinary TV playback can receive server HLS without a quality selection.
            // Enter managed conversion only for recovery, never for the initial resolve.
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

    /// Picks the engine for a resolved request — the pure routing decision, no
    /// engine mutation or network. Extracted so the current-item load and the
    /// next-episode prefetch pick the engine the same way.
    private func routeEngine(for request: PlaybackRequest) -> PlaybackEngineKind {
        EngineSelection.route(
            request: request,
            plozzigenAvailable: engineFactory.plozzigenAvailable
        )
    }

    /// Resolves the ordered audio-language preference for a load from per-series
    /// memory (when enabled) and the per-content-type audio policy. A remembered
    /// per-series language takes precedence ahead of the policy preference.
    private func preferredAudioLanguages(
        for item: MediaItem,
        originalLanguage: String?
    ) -> [String] {
        seriesMemory.preferredAudioLanguages(for: item, policy: audioPolicy, originalLanguage: originalLanguage)
    }

    /// Resolves original language only when it can affect the decision.
    ///
    /// A remembered per-series language and an explicit/device preference both
    /// outrank original language, so a metadata request there would add latency
    /// for information we throw away. Original-language lookups are cached by
    /// `ArtworkRouter` at show/movie scope, so only the first episode pays.
    private func resolvedOriginalAudioLanguage(
        for item: MediaItem
    ) async -> String? {
        await seriesMemory.resolvedOriginalAudioLanguage(for: item, policy: audioPolicy)
    }

    /// TEMPORARY playback-language trace. One line per resolved load, never per
    /// frame, and intentionally free of URLs/tokens.
    ///
    /// "Original" currently has no original-language metadata for ordinary TV:
    /// `ContentClassifier` only knows anime → Japanese, so every other title
    /// emits no preference and lets the container's default track win. Futurama
    /// selecting Portuguese could therefore be correct execution of a bad proxy
    /// (Portuguese marked default), or a downstream language-selection bug. The
    /// available tracks and their default flags distinguish those cases.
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

    /// The audio-language preference that applies to `item`: the profile's
    /// per-content-type override for the item's category if set, else the profile
    /// base preference.
    private func effectiveAudioPreference(for item: MediaItem) -> AudioLanguagePreference {
        audioPolicy.effectivePreference(for: ContentClassifier.audioCategory(for: item))
    }

    /// The subtitle rule that applies to `item` (design §5.0): the profile's
    /// per-content-type override for the item's category if set, else the profile
    /// base. Feeds the on-load default selection, the image-sub engine-routing
    /// prediction, and the auto-download decision so all three agree.
    private func effectiveSubtitleRule(for item: MediaItem) -> SubtitlePolicy.Rule {
        subtitlePolicy.effectiveRule(for: ContentClassifier.subtitleCategory(for: item))
    }

    // MARK: - Remembered title preferences

    /// Downloads and shares may have no provider inventory until the decoder opens the file.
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

    /// Remembered movie/series language; only series memory is gated by its toggle.
    private func rememberedAudioLanguage(for item: MediaItem) -> String? {
        seriesMemory.rememberedAudioLanguage(for: item)
    }

    /// The remembered subtitle decision for this item's series (gated on the toggle).
    private func rememberedSubtitle(for item: MediaItem) -> RememberedSubtitleSelection? {
        seriesMemory.rememberedSubtitle(for: item)
    }

    /// Records the viewer's manual subtitle pick (a language, or Off) for the series.
    private func recordSeriesSubtitleSelection(_ selection: RememberedSubtitleSelection?) {
        guard let request, !request.usesUnidentifiedDiscTimeline else { return }
        let item = request.item
        seriesMemory.recordSubtitleSelection(selection, for: item)
    }

    /// Reconciles per-series memory across servers once `enrichSeriesIDs` has folded
    /// the series' external ids onto the item, then applies any imported choice to
    /// live playback (the engine/subtitle side effects the memory can't do itself).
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
            // Re-route the load-time subtitle now that the remembered value
            // resolves. Works for native (tracks present → applies now) and
            // Plozzigen (tracks arrive later → onTracksChanged re-applies).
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

    /// A cancelled metadata lookup returns nil rather than admitting another load.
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

    /// Loads an already-resolved request on the routed engine and finishes the
    /// bring-up (ready state, start report, track menu). Shared by the initial
    /// load and the cross-engine fallback (which re-uses the same request on the
    /// other engine without re-resolving).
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
        request.dolbyVisionFELConversion = dolbyVisionFELOverride ?? playbackSettings.dolbyVisionFELConversion
        cancelVideoUpscalingChange()
        request.videoUpscaling = PlaybackVideoUpscaling(videoUpscalingOverride ?? playbackSettings.videoUpscaling)
        controls.felConversion.isEnabled = request.dolbyVisionFELConversion
        controls.felConversion.isAvailable = false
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
        // Publish the transition state before replacing/stopping the old engine.
        // SwiftUI gets one run-loop turn to raise black before either criteria
        // owner clears or applies its display mode.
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
        // Arm the stall watchdog around load() so a hang that never reports an
        // error still triggers the fallback chain instead of spinning forever.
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
        // The engine's failure callback is reconciled asynchronously; its status
        // can already be failed before that task updates the view-model phase.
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
        // Apply the actual supported speed before reporting ready/Now Playing,
        // not after an awaited provider report. System elapsed time extrapolates
        // from this rate, so advertising a rate the engine clamps would drift.
        controls.engineCapabilities = engine.capabilities
        controls.upscaling.isAvailable = engine.canChangeVideoUpscaling
        controls.upscaling.selection = videoUpscalingOverride ?? playbackSettings.videoUpscaling
        controls.felConversion.isAvailable = engine.canChangeDolbyVisionFELConversion
        if engine.capabilities.contains(.playbackSpeed) {
            controls.playbackSpeed = min(controls.playbackSpeed, engine.maximumPlaybackSpeed)
            engine.setPlaybackSpeed(controls.playbackSpeed)
        } else {
            controls.playbackSpeed = 1.0
        }
        // A background transition or user transport command can arrive while
        // load() is suspended. Reconcile that current intent before publishing
        // ready or reporting start so the engine and provider agree.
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
            // A cross-server import during load now owns track selection.
            && request.rememberedSeriesAudio == self.request?.rememberedSeriesAudio
            && request.needsDiscoveredAudio
        restoreDiscoveredAudio()
        startSongWatch()
        streamingQuality.preparation = .waitingForVideo
        // Hold the bring-up spinner until the engine actually presents its first
        // frame, so `.loading` → `.ready` is one continuous indicator rather than
        // a spinner that vanishes here (before the picture is up) and then a black
        // gap / second in-player spinner while frames arrive.
        nextEpisodeCoordinator.beginAwaitingFirstFrame(resumeClock: startPosition)
        restoreStreamingTracks()
        subtitleController.applyImportedAudioIfPossible()
        guard !didStop, dynamicRangeLoadGeneration == rangeLoadGeneration, !Task.isCancelled else { return }
        // Publish diagnostics after the engine load attempt returns, so the
        // diagnostics sampler doesn't churn SwiftUI layout during Plozzigen init.
        diagnosticsToken = UUID()
        // Report the *resolved* start position explicitly (not engine.currentTime,
        // which can still read 0 before the seek settles). When best-source routing
        // resumed a position learned from another server, this converges the chosen
        // server to that unified furthest-progress point on entry.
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
        // Register the live session (idempotent) now that the server has a real
        // now-playing session, so convergence writes against this server defer
        // until stop() ends it.
        if !request.usesUnidentifiedDiscTimeline { onPlaybackStarted(self.request?.item ?? request.item) }
        // Begin periodic mid-play convergence checkpoints from the resumed point so
        // progress fans out to other servers without waiting for Back. Seeded so the
        // first checkpoint only fires after real forward progress past the resume.
        progressReporter.startCheckpointLoop(seedPosition: startPosition)

        // Load skip markers once playback is live (opt-in, best-effort).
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
        // Seed the in-player track menu from the engine's track lists (the
        // engine has already applied the user's default subtitle selection).
        subtitleController.loadTrackOptions()

        // Delays + dialog enhance reset on every load: they're per-stream and
        // carrying a previous file's −500ms offset onto a fresh one is awful.
        controls.audioDelaySeconds = 0
        controls.audioEffects.refreshVolumeBoost(from: engine)
        controls.subtitleDelaySeconds = 0
        controls.dialogEnhanceEnabled = false
        engine.setAudioDelay(0)
        engine.setSubtitleDelay(0)
        engine.setDialogEnhanceEnabled(false)
        // Drop any overlay cues from a previous stream/engine and reset the sync
        // offset; a fresh selection re-seeds them. This is a full reset (new media
        // or engine), so the dual-subtitle selection is dropped too.
        subtitleOverlay.cancelAll()
        subtitleController.resetForNewLoad()
        liveSubtitles.offset = 0
        liveSubtitles.clear()
        refreshSubtitleDelayAvailability()

        // Route the load-time DEFAULT subtitle through Plozz's own overlay (same
        // as a manual pick) instead of letting AVPlayer / the engine draw it, so
        // the default lane gets identical HDR-safe styling + live offset. Native
        // tracks are ready now; Plozzigen's arrive later via `onTracksChanged`,
        // which calls this again. The per-load flag makes it fire exactly once.
        // (the primary selection id is intentionally NOT reset in the controller:
        // the image-sub resolve path seeds it before playResolved so the menu
        // reflects the bitmap track Plozzigen draws; routing sets it otherwise.)
        subtitleController.applyInitialSubtitleForNewLoad(for: request)

        // Apply any cross-server audio import that reconcile queued before the
        // engine's audio tracks were known. Native populates `audioTracks` only
        // after `engine.load` (here) and never fires `onTracksChanged`, so this is
        // its retry point; a no-op when nothing is pending or already correct.
        subtitleController.applyImportedAudioIfPossible()
    }

    // MARK: - Skip markers

    /// Fetches skip segments when any kind's skip mode is on, **or** when the Up
    /// Next card is enabled (the card triggers off the closing-credits marker, so
    /// we need the markers even with skip off). Publishes the server's markers as
    /// soon as they arrive. Then, only when skipping is on, community markers are
    /// enabled and the server has no intro or credits marker, looks those up and
    /// publishes again with the kinds the server lacks filled in; the server's own
    /// markers always win. Failures degrade silently to fewer markers. Runs once
    /// per load.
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

    /// Community markers for `item`, or none when no source is enabled or the item
    /// lacks the ids the databases key on. The owning provider's series supplies
    /// missing identity and numbering context without changing the playable item.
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

    /// Seeks past the currently-active skip segment (intro/credits) to its end,
    /// then clears it so the button dismisses. Invoked by the in-player Skip
    /// button. No-op when no segment is active.
    public func skipActiveSegment() {
        guard let segment = controls.activeSkipSegment else { return }
        controls.skipSegments.dismissedSegmentID = segment.id
        controls.skipSegments.dismissedWindow = .init(segment)
        controls.skipSegments.skippedLanding = segment.end
        requestSeek(to: segment.end, origin: "skip-segment")
    }

    /// Dismisses the skip button for the active segment without seeking (Menu /
    /// swipe-away), so it won't keep stealing focus for the rest of the window.
    public func dismissActiveSkipSegment() {
        if let segment = controls.activeSkipSegment {
            controls.skipSegments.dismissedSegmentID = segment.id
            controls.skipSegments.dismissedWindow = .init(segment)
        }
    }

    /// Auto-skips the active segment when the per-profile Auto-skip setting is on:
    /// seeks past it (like the Skip button) and flashes a brief "Skipping…"
    /// notice so the jump isn't jarring. Marks the segment dismissed first so the
    /// per-tick evaluation fires this exactly once per segment.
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
    //
    // The stall watchdog and the cross-engine failure fallback chain live in
    // `EngineHandoffCoordinator` (`engineHandoff`), with the fallback *decision*
    // pinned by `EngineFailurePolicy`. `playResolved` arms the watchdog via
    // `engineHandoff.armPlaybackWatchdog`; `stop()`/pause cancel it via
    // `engineHandoff.cancelWatchdog()`.

    // MARK: - Progress reporting / convergence checkpoints
    //
    // Progress reporting (provider + Trakt lifecycle) and the periodic
    // convergence-checkpoint loop live in `WatchProgressReporter`. The view model
    // keeps only the public `checkpointNow()` entry point (used by the background
    // lifecycle path below) as a thin forwarder.

    /// Forces an immediate convergence checkpoint regardless of the timer — used
    /// when the app is about to be backgrounded/suspended (the TV Home button or
    /// sleep path, which never fires the view's `onDisappear`/`stop()`), so the
    /// latest position is durably captured before the process can be killed.
    public func checkpointNow() {
        progressReporter.checkpointNow()
    }

    /// What the scene going inactive does to playback.
    enum SceneInactivityAction: Equatable {
        /// Checkpoint and keep playing; `didEnterBackground` decides if the app
        /// really leaves.
        case hold
        /// Checkpoint and pause now (`suspendForBackground`).
        case suspend
    }

    /// tvOS: Control Center and Siri make the scene inactive without the viewer
    /// pausing or leaving, so it holds.
    ///
    /// iOS pauses at once, except while automatic Picture in Picture is armed.
    /// Swiping to the Home Screen makes the scene inactive first, and AVKit opens
    /// the window only for a player still playing as the app leaves the
    /// foreground; pausing here left it nothing to carry. Holding is safe because
    /// the background step still pauses unless a window (or AirPlay) took over.
    ///
    /// The iPad app on a Mac never holds: its window goes inactive whenever
    /// another app is in front and reaches the background only when hidden, so
    /// a hold there would keep playing behind other apps with no background step
    /// to stop it.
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
            // No pause, so the engine's audio-interruption resume stays armed.
            progressReporter.emitCheckpoint(includingPaused: true)
            // The clock-reset snapshot is a tvOS engine-teardown recovery; on iOS
            // an inactive-only round trip must not be mistaken for one.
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

    /// Handles the app leaving the foreground (TV Home button, sleep, or app
    /// switcher) — a path that never fires the view's `onDisappear`/`stop()`. It
    /// first takes a durable checkpoint at the **live** position (while still
    /// playing, so the checkpoint guard passes), then **pauses** the engine so audio
    /// doesn't keep decoding/playing in the background until the OS suspends the
    /// process. Deliberately one-way: returning to the foreground leaves playback
    /// paused so the user resumes intentionally, rather than audio springing back
    /// to life on its own.
    public func suspendForBackground() {
        #if os(iOS)
        automaticPiP.cancel()
        #endif
        endTemporarySpeedBoost()
        progressReporter.emitCheckpoint(includingPaused: true)
        #if os(iOS)
        // A PiP window or an AirPlay receiver is still showing this video, so
        // leaving the foreground is not a reason to stop. Pausing here froze the
        // PiP window the instant it became useful and stopped an AirPlay stream
        // the moment the phone was put down. The checkpoint above still runs, so
        // resume position stays correct either way.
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
        // Key off intent, not `engine.isPaused`: if we mean to be playing (even
        // while the engine is mid post-seek settle), pause for real — this also
        // routes through `cancelResumeConfirm()` so a recovery loop can't wake the
        // engine back up as the app suspends.
        if intendsPlayback {
            applyPaused(true, origin: .sceneSuspension)
        }
    }

    /// Marks a genuine tvOS background entry. AetherEngine intentionally tears
    /// down its AVPlayer item, loopback HLS server, demuxer, and decode session on
    /// this transition, so a later `.active` phase must rebuild rather than call
    /// `play()` on the empty player shell.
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
        // The deadline belongs to the scene, even if the playing rendition changes.
        automaticPiP.waitForStart { [weak self] in
            guard let self, self.isInBackground, !self.didStop else { return }
            self.suspendForBackground()
        }
    }

    public func externalPlaybackChanged(continuing: Bool, whileAppInBackground: Bool) {
        controls.presentation.systemPresentationActive = continuing
        automaticPiP.cancel()
        // Restoration also ends the window, but must not pause the returning player.
        guard !continuing, whileAppInBackground, isInBackground, !didStop else { return }
        suspendForBackground()
    }
    #endif

    /// Restores an engine after a real background round-trip while preserving the
    /// user's paused state. No provider re-resolve or playback lifecycle report is
    /// emitted: Plex, Jellyfin, and file-share sources all recover through the same
    /// engine seam at their existing position and session URL. Driven by
    /// ``ForegroundReloadCoordinator``.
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

    /// Listens to the playing audio (the engine's decoded-audio tap, not
    /// the microphone) and keeps the song card on the song Shazam hears, so
    /// the Info card can show it. Restarts its tap when a reload ends the old one,
    /// and starts over on every seek (see `requestSeek`).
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

    /// Requests a committed seek. Coalesces rapid presses and defers the engine
    /// commit; owned by ``SeekScrubCoordinator``. See that type for the full
    /// coalescing / resume-confirm semantics. `origin` names the caller in the
    /// persistent playback trace, so an unexpected jump (issue #61) is traceable.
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
        // What was heard before the jump belongs to another part of the film.
        stopSongWatch(preserveAvailability: true)
        nowPlaying?.refresh()
    }

    /// Legacy direct-seek path retained for callers (e.g. resume on load) that
    /// want a one-shot await. New transport input goes through `requestSeek`.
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

    /// Starts a nonpersisting, at-most-2× hold override only on moving playback.
    /// Returns the supported effective rate, or nil when no speedup is possible.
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

    /// Idempotent cancellation. Never restores a rate onto a replacement load.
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
        // An explicit selection supersedes the hold; its later release is inert.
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
        // The overlay applies the same offset to its cue timeline. AVPlayer can't
        // shift an injected sidecar, so when our overlay owns the track this is
        // what actually makes "Subtitle delay" work for text subtitles.
        liveSubtitles.offset = clamped
    }

    /// Mirrors whether the overlay owns the active *primary* subtitle into the
    /// controls model. The in-player "Sync" control is gated on this: app-side
    /// ``LiveSubtitleModel/offset`` only shifts the on-screen track when the
    /// overlay drives it (sidecar timeline or engine live-feed), so the chip is
    /// hidden for subtitles-off and player-drawn embedded text. Call after any
    /// change to the primary overlay stream.
    private func refreshSubtitleDelayAvailability() {
        controls.subtitleDelayAdjustable = liveSubtitles.supportsPrimaryTimingOffset
    }

    public func setDialogEnhanceEnabled(_ enabled: Bool) {
        controls.dialogEnhanceEnabled = enabled
        engine.setDialogEnhanceEnabled(enabled)
    }

    /// Applies a subtitle **appearance** edit from the in-player Style screen.
    /// Updates the live overlay for instant preview, keeps the controls mirror
    /// (which the editor binds) in sync, pushes the look to the engine so a
    /// natively-drawn embedded track (AVPlayer `textStyleRules`) restyles live too,
    /// and notifies the host so the new look is persisted to the profile's
    /// appearance store. Kept as the single funnel so live preview and persistence
    /// can never drift apart.
    public func applySubtitleStyle(_ newStyle: SubtitleStyle) {
        style = newStyle
        liveSubtitles.style = newStyle
        controls.subtitleStyle = newStyle
        engine.updateSubtitleStyle(newStyle)
        onSubtitleStyleChanged(newStyle)
    }

    /// Toggles play/pause from the custom transport, keeping `controls` and the
    /// server report in sync.
    public func togglePlayPause() {
        // Toggle from our own intent, NOT `engine.isPaused`: during the post-seek
        // recovery window the engine can transiently report paused while we're
        // actively driving it back to playing. Reading the engine here would make
        // a user's "pause" press compute `setPaused(false)` and re-play instead.
        applyPaused(intendsPlayback, origin: .transport)
    }

    /// Presentation-driven pauses (for example, the version chooser) aren't viewer pauses.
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
        // This is the one funnel for genuine play/pause intent — record it before
        // anything else so every resume/transport decision has a truthful signal
        // that the engine's transient post-seek pause can't corrupt.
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
            // Keep the engine paused until the seek lands. The coordinator resumes
            // only if Play is still the latest intent.
            requestSeek(to: target, origin: "resume-rewind", immediately: true)
        } else {
            engine.play()
            startSongWatch()
        }
        // A user pause means "no progress" is expected — don't let the stall
        // watchdog misfire, and stop any post-seek resume nudging so we don't
        // race the pause back to playing.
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

    /// Guards against a double teardown: `PlayerView` may call `stop()` itself on
    /// an HDR-aware dismiss (to start the SDR switch behind the veil) and then the
    /// view's `onDisappear` fires a second `stop()` once it's torn down. Without
    /// this the server would get two `.stop` reports for one playback.
    private var didStop = false
    private var stopTask: Task<Void, Never>?
    /// Natural EOF can zero an engine's current time before dismissal. Only that
    /// path falls back to the furthest observed point; manual exits save the actual
    /// current position so rewinding intentionally moves the resume point backward.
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

    /// Call when leaving playback: report a final stop so the server records the
    /// resume point, then tear the engine down.
    public func stop(preserveDisplayMode: Bool = false, advancingTo episode: MediaItem? = nil) async {
        controls.audioSyncAdjustment.cancel()
        if let stopTask {
            await stopTask.value
            return
        }
        guard !didStop else { return }
        // A committed handoff during the final credits finishes the outgoing
        // episode even when long credits begin before the percentage cutoff.
        // The provider stop and tracker samples still carry the real clock.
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
        // How many references are outstanding as the player shuts down. 1 means
        // only the caller holds it (it will deallocate); a higher number counts
        // the extra owners keeping it alive, which is what the lifecycle log
        // shows happening on iOS.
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
        // Cancel the next-episode prefetch; its session (if any) is released
        // below, after the current engine is silenced, so cleanup never delays
        // stopping playback.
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
        // Silence the engine *before* the final server report. The report is a
        // network round-trip that can take a second or two; stopping first means
        // leaving the player never keeps playing audio while it completes. Grab
        // the resume position up front since the engine is torn down here.
        let finalPosition = didReachNaturalEnd
            ? max(engine.furthestObservedPosition, engine.currentTime)
            : suspendedPosition ?? currentResumePosition()
        let finalDuration = progressReporter.knownPlaybackDuration()
        let percent = WatchProgressMath.watchedPercent(
            position: finalPosition, engineDuration: finalDuration ?? 0, itemRuntime: nil
        )
        engine.stop(preserveDisplayMode: preserveDisplayMode)
        // Network-file engines retain their resolved source so teardown can await
        // every SMB cursor/session close. Without this, leaving playback releases
        // the source only when the engine deinitializes; a quick second playback
        // can race that asynchronous cleanup and fail until the app restarts.
        // Teardown is owned by the player, not the presentation task that may be
        // cancelled during an episode handoff. Repeated callers join this task.
        let task = Task { @MainActor [self] in
            await engine.drainTransport()
            await maintenance?.value
            await streamingSwitchTask?.value
            // Drain orphaned prefetches after silencing the outgoing engine.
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
            if suppressesShellProgress {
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

    /// The live `AVPlayer` backing the active (native) engine, exposed for the
    /// AVFoundation-specific diagnostics sampler and the system player view.
    /// Returns `nil` for a non-AVFoundation engine (diagnostics is best-effort).
    public var player: AVPlayer? { (engine as? NativeVideoEngine)?.underlyingPlayer }
    public var diagnosticsPlayer: AVPlayer? { player ?? engine.nowPlayingPlayer }

    #if os(iOS)
    /// The active engine when it can present Picture in Picture, else nil.
    /// Re-read after an engine hand-off: routing can swap engines mid-session,
    /// and a PiP controller bound to the previous one presents nothing.
    public var pictureInPictureEngine: (any PictureInPicturePresentingEngine)? {
        engine as? any PictureInPicturePresentingEngine
    }

    /// The AirPlay receiver showing this video, when one is.
    public var externalPlaybackRouteName: String? {
        pictureInPictureEngine?.externalPlaybackRouteName
    }
    #endif

    /// Live engine telemetry (dropped frames / FPS / bitrate) for diagnostics.
    /// `nil` on the native engine (the sampler uses the AVPlayer access log); the
    /// Plozzigen engines vend it so those fields aren't blank.
    public var engineLiveTelemetry: EngineLiveTelemetry? { engine.liveTelemetry }

    /// Engine-probed source facts (real dynamic range / audio / dimensions),
    /// authoritative for sources with no provider metadata (SMB). Native
    /// playback can supply the confirmed audible option's facts independently.
    public var engineProbedFacts: EngineProbedSourceFacts? { engine.probedSourceFacts }

    /// A stable identity for the active player instance, so views can restart
    /// player-bound work (e.g. the diagnostics sampler) when the transcode
    /// fallback swaps in a new player.
    public var playerInstanceID: ObjectIdentifier? {
        player.map(ObjectIdentifier.init)
    }

    public var availableSubtitleTracks: [MediaTrack] { request?.subtitleTracks ?? [] }
    public var availableAudioTracks: [MediaTrack] { request?.audioTracks ?? [] }

    /// Whether the active stream is being transcoded by the server (vs direct
    /// play). Read by the playback diagnostics overlay.
    public var isTranscoding: Bool { request?.isTranscoding ?? false }

    /// How the server is delivering the active stream (direct play / remux /
    /// transcode). When Plozzigen is the active engine, it overrides the provider's
    /// mode since Plozzigen reads original bytes directly (not a server transcode).
    public var deliveryMode: PlaybackDiagnostics.PlaybackMode {
        if currentEngineKind == .plozzigen { return .plozzigen }
        return request?.deliveryMode ?? .unknown
    }

    /// Provider source facts (codec/HDR/channels/…) for the playing item, used
    /// to populate the playback diagnostics overlay.
    public var sourceMetadata: MediaSourceMetadata? { request?.sourceMetadata }

    /// Which backend (Plex / Jellyfin) resolved the active playback.
    public var sourceProvider: ProviderKind? { request?.sourceProvider }
    public var serverName: String? { request?.serverName }

    /// The URL AVPlayer is actually playing, used for the diagnostics "Stream"
    /// transport row.
    public var diagnosticsStreamURL: URL? { request?.streamURL }
    /// Provider-supplied basename of the selected source media file.
    public var diagnosticsSourceFileName: String? { request?.sourceFileName }

    /// Device/display/audio capabilities used for routing and diagnostics.
    public var mediaCapabilities: MediaCapabilities { capabilities }

    /// Scrubbing-preview source for the playing item, if the server has previews.
    public var scrubPreview: ScrubPreviewSource? { request?.scrubPreview }

    public func makeScrubPreviewCoordinator() -> ScrubPreviewCoordinator? {
        ScrubPreviewCoordinator(
            source: scrubPreview,
            authenticatedHTTPResolver: authenticatedHTTPResolver,
            generatedStills: makeGeneratedScrubStills()
        )
    }

    /// On-device scrub stills for an item whose server supplied no usable
    /// previews (e.g. Plex with "Generate video preview thumbnails" off), decoded
    /// from the original file the way Infuse does. The server's own previews
    /// still win; these are also the fallback when an advertised Plex BIF turns
    /// out to be missing. `nil` when the stream is a reduced-quality rendition
    /// (extra ranged reads would compete with it) or the item is playing from a
    /// local download with no remote original to read.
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

    /// The active engine, exposed so the shared transport overlay can drive
    /// playback (play/pause/seek/state/tracks) and host the engine's bare video
    /// surface — without knowing the concrete engine type.
    public var videoEngine: any VideoEngine { engine }

    /// A short, human-readable name for the active engine (e.g. `AVPlayer`,
    /// `VLCKit`), surfaced in the diagnostics overlay.
    public var engineDisplayName: String { engine.displayName }

    // MARK: - Custom transport configuration

    /// Seeds the transport overlay with title/subtitle/duration facts when a
    /// stream resolves, so the controls are correct from the first frame.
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

    /// The transport's two title lines, Apple-TV style. For episodes the SERIES
    /// is the prominent (primary) line and the episode rides above it as the
    /// secondary line "S1, E2 • Episode Title". For movies (and anything without
    /// a parent series) the item's own title is primary with no secondary line.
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

    /// Compact season/episode tag for the Info card metadata row (e.g. "S2 · E7").
    /// Empty for movies and anything without episode numbering.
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

    /// Selects an audio track from the menu. Owned by ``SubtitleTrackController``.
    public func selectAudioOption(id: Int) {
        if streamingOptions != nil, let request, request.serverRenditionAudioOptions != nil,
           let track = request.audioTracks.first(where: { $0.id == id }) {
            guard trackSelectAudioTrack(track) else { return }
            subtitleController.recordManualAudioSelection(track, request: request)
            return
        }
        subtitleController.selectAudioOption(id: id)
    }

    /// Selects a subtitle track, or turns subtitles off (`PlayerTrackOption.offID`).
    /// `userInitiated` is `true` for a real menu pick (remembered for the series)
    /// and `false` for the programmatic load-time default. Owned by
    /// ``SubtitleTrackController``.
    public func selectSubtitleOption(id: Int, userInitiated: Bool = true) {
        let burned = request?.burnedInSubtitleTrackID
        if request?.isTranscoding == true, burned != id,
           streamingOptions != nil || burned != nil {
            var snapshot = subtitleController.streamSnapshot()
            let chosen = subtitleController.subtitleTrack(id: id)
            guard id == PlayerTrackOption.offID || chosen != nil else { return }
            // Plex prepares the selected embedded text rendition at session start.
            // Sidecars and an already-prepared rendition can still switch locally.
            let needsPlexTextRendition = request?.sourceProvider == .plex
                && chosen != nil && chosen?.deliverySource == nil
                && request?.streamingOptions?.subtitleTrack?.id != chosen?.id
            if burned != nil || snapshot.primary?.isBitmapSubtitle == true || chosen?.isBitmapSubtitle == true
                || needsPlexTextRendition {
                // A legacy server fallback has no quality policy yet. Keep it
                // transcoding rather than retrying the original that just failed.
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
    }

    // MARK: - Dual (secondary) subtitle

    /// Selects the second (dual) subtitle track, or turns the second line off
    /// (`PlayerTrackOption.offID`). Owned by ``SubtitleTrackController``.
    public func selectSecondarySubtitleOption(id: Int) {
        subtitleController.selectSecondarySubtitleOption(id: id)
    }

    // MARK: - Subtitle search & download (manual + auto)

    /// Manually search the server's subtitle source for the given language (or the
    /// profile's preferred language when `nil`), honouring the SDH/Forced
    /// preference. Publishes results to `controls.subtitleDownload.state`.
    public func searchRemoteSubtitles(language: String? = nil) {
        guard !didStop, phase == .ready, request != nil, !OfflineMode.shared.isEnabled else { return }
        subtitleAcquisition.search(
            requestedLanguage: language,
            defaultLanguage: behavior.resolvedPreferredLanguage,
            preference: behavior.searchPreference
        )
    }

    /// Re-runs the last manual search (used after the viewer flips the per-search
    /// SDH/Forced toggle so the results reflect the new preference).
    public func refreshRemoteSubtitleSearch() {
        guard !didStop, phase == .ready, request != nil, !OfflineMode.shared.isEnabled else { return }
        subtitleAcquisition.refreshSearch(
            defaultLanguage: behavior.resolvedPreferredLanguage,
            preference: behavior.searchPreference
        )
    }

    /// Downloads the chosen remote subtitle onto the server, then hot-loads it into
    /// the running player so it appears immediately (no replay needed).
    public func downloadAndLoadRemoteSubtitle(_ subtitle: RemoteSubtitle) {
        guard !didStop, phase == .ready, request != nil, !OfflineMode.shared.isEnabled else { return }
        subtitleAcquisition.download(subtitle, preference: behavior.searchPreference)
    }

    /// If auto-download is enabled and the item lacks a suitable subtitle in the
    /// preferred language, kicks off a detached background search+download so the
    /// server fetches one — then hot-loads it into the running session if it
    /// arrives in time. Best-effort; never blocks play.
    private func startAutoSubtitleDownloadIfNeeded(request: PlaybackRequest) {
        guard !didStop, phase == .ready, !request.usesUnidentifiedDiscTimeline,
              !request.suppressOrdinaryWatchReporting, !OfflineMode.shared.isEnabled,
              subtitleAcquisition.canSearch else { return }
        // Per-content-type rule decides whether to auto-download, the language to
        // fetch, and forced-vs-full preference — so "auto-download a missing match
        // for anime only" works. For un-overridden categories the rule already
        // mirrors the caption base (`autoDownloadSubtitles`), so gate solely on the
        // resolved rule: ORing the global flag back in would make a category
        // override that sets `autoDownloadIfMissing: false` (e.g. movies) unable to
        // turn the behaviour off while the profile-wide toggle is on.
        let rule = effectiveSubtitleRule(for: request.item)
        // No point fetching a subtitle the viewer won't see: "Off" suppresses the
        // background download just as it suppresses the on-load selection.
        guard rule.mode != .off, rule.autoDownloadIfMissing else { return }
        let language = rule.preferredLanguage ?? behavior.resolvedPreferredLanguage
        guard let language, !language.isEmpty else { return }
        guard stillNeedsSubtitle(language: language, mode: rule.mode, preference: behavior.searchPreference) else { return }
        // The SDH/Forced accessibility preference applies to auto-download too, with
        // the content-type mode as the source of truth for the forced-only gate.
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
        return !(request.subtitleTracks + engine.subtitleTracks).hasSuitableSubtitle(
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

    /// Rebuilds the track menus after an in-app language change. Their rows name
    /// languages ("Japanese", "Japonés"), and those names are baked in when the
    /// menu is built — so unlike ordinary SwiftUI copy they do not re-resolve on
    /// their own.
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
    /// The HDR range whose Plozzigen criteria a fresh-engine retry should keep
    /// applied across the swap (only when the authoritative range is HDR), so the
    /// panel doesn't flap out of HDR/DV between the failed attempt and its retry.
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
        // Pin the failing item and attempt before a retry or teardown replaces either.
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
        // Demux can report zero embedded tracks before Plozzigen is ready. No
        // further track-change event is guaranteed for a sidecar-only title.
        if currentEngineKind == .plozzigen {
            subtitleController.applyInitialSubtitleSelectionIfReady(for: request)
        }
        if !isCinemaPreview { startAutoSubtitleDownloadIfNeeded(request: request) }
        guard diagnosticFirstFrameAttempt != diagnosticAttempt else { return }
        diagnosticFirstFrameAttempt = diagnosticAttempt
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
        handoffSetPhase(.failed(error))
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
        // On tvOS this is where the Siri Remote's Play/Pause lands while video
        // plays, so it is viewer input like a press: drop it if it echoes a press
        // already applied, and let the transport reveal and restart its countdown
        // once the intent is in place (see `RemotePlayPauseInput`).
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

    /// Another session took Now Playing. Not viewer input, so it never reveals
    /// the transport or counts as a press's echo.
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

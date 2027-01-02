#if canImport(UIKit)
import Foundation
import CoreGraphics
import Observation
import SwiftUI
import UIKit
import CoreModels
import CoreUI

@MainActor @Observable
final class PlayerPresentationState {
    var externalDisplayActive = false
    var deviceSceneIsActive = true
    var systemPresentationActive = false

    var externalDisplayAllowsSleep: Bool {
        externalDisplayActive && UIDevice.current.userInterfaceIdiom != .pad
    }
}

@MainActor @Observable
final class PlayerAudioEffects {
    var volumeBoost: PlayerVolumeBoost = .off
    private(set) var spatialBoostPrompt: SpatialBoostPrompt?
    var dialogEnhanceEnabled = false

    func refreshVolumeBoost(from engine: (any VideoEngine)?) {
        volumeBoost = engine?.volumeBoost ?? .off
        spatialBoostPrompt = engine?.spatialBoostPrompt
    }
}

@MainActor
@Observable
public final class PlayerUpscalingModel {
    public var selection: VideoUpscaling = .default
    public var isAvailable = false
    public var isChanging = false
    public var error: LocalizedStringResource?

    public init() {}
}

@MainActor
@Observable
public final class SubtitleAppearanceModel {
    public var style: SubtitleStyle = .default
    public var rendersHDR = false
    public var primaryIsBurnedIn = false

    public init() {}
}

/// Off uses a reserved subtitle ID. Keep mixed provider content and localized qualifiers as Text;
/// display copy must not drive track identity.
public struct PlayerTrackOption: Identifiable, Hashable, Sendable {
    public static let offID = -1
    public var id: Int
    public var title: Text
    /// Localized plain text for native UIKit menus.
    public var nativeTitle: String
    public var isSelected: Bool
    public var isExternal: Bool

    public init(id: Int, title: Text, isSelected: Bool, isExternal: Bool = false, nativeTitle: String? = nil) {
        self.id = id
        self.title = title
        self.nativeTitle = nativeTitle ?? String(localized: "Track \(id)") // l10n:content - legacy UIKit fallback; track builders supply locale-refreshed titles.
        self.isSelected = isSelected
        self.isExternal = isExternal
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.nativeTitle == rhs.nativeTitle
            && lhs.isSelected == rhs.isSelected
            && lhs.isExternal == rhs.isExternal
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(nativeTitle)
        hasher.combine(isSelected)
        hasher.combine(isExternal)
    }
}

public enum SecondarySubtitleStatus: Equatable, Sendable {
    case idle
    case loading
    case loaded(cueCount: Int)
    /// The sidecar could not be fetched or decoded.
    case unavailable
}

public enum SubtitleDownloadState: Equatable, Sendable {
    case idle
    case searching
    case results([RemoteSubtitle])
    case empty
    case downloading(String)
    case added
    case failed
    case unavailable(LocalizedStringResource)
}

/// Clear both flags before revealing controls. SwiftUI arms the entry target, UIKit runs its focus
/// pass, then normal navigation resumes.
@MainActor
@Observable
public final class ControlBarEntryModel {
    public enum Entry: Equatable, Sendable {
        case trackControls
        case info
    }

    public var entry: Entry = .trackControls

    #if os(tvOS)
    enum CinemaFocus { case primary, skipAll }
    @ObservationIgnored var cinemaFocus: CinemaFocus?
    #endif

    public var focusArmed: Bool = false

    /// Until UIKit settles, expose only the entry target to focus. The engine can override a
    /// SwiftUI FocusState write.
    public var settled: Bool = false

    public var infoCardOpen: Bool = false
    public var episodeBrowserOpen: Bool = false
    public var discVideosOpen: Bool = false
    var hasDiscActions = false
    var transportHeight: CGFloat = 0

    public init() {}
}

@MainActor
@Observable
public final class SubtitleDownloadModel {
    /// Requires provider support for server-proxied subtitle search and download.
    public var canSearch: Bool = false

    public var state: SubtitleDownloadState = .idle

    #if DEBUG
    public var primaryDiagnostic: String = ""
    #endif

    public init() {}
}

@MainActor
@Observable
public final class InfoCardModel {
    public var headline: String = ""   // l10n:content — media metadata from the server
    public var overview: String = ""   // l10n:content — media metadata from the server
    public var badges: [MediaBadge] = []
    public var isTranscoding = false
    public var cast: [MediaPerson] = []   // l10n:content — media metadata from the server
    public var chapters: [MediaChapter] = []
    /// Person IDs are server-local. Resolve credits through the item's source account.
    public var sourceAccountID: String?
    public var sourceItemID: String?
    /// The app supplies authenticated sessions. Without a loader, Cast can still show faces and
    /// names.
    public var castDetailLoader: PlayerCastDetailLoading?
    /// Only an explicit navigation action may end playback and save resume position. Browsing
    /// cast must not.
    public var openPersonPage: ((MediaPerson) -> Void)?
    /// Opening a credit also saves resume position and ends playback. The destination handles
    /// titles outside the library.
    public var openTitlePage: ((MediaItem) -> Void)?
    public var artworkURLs: [URL] = []
    public var artworkItem: MediaItem?
    public var runtimeLabel: String = ""   // l10n:content — formatted upstream
    public var episodeTag: String = ""   // l10n:content — media metadata from the server
    public var releaseLabel: String = ""   // l10n:content — date-format output, already locale-aware
    public var hasNextEpisode: Bool = false
    public var hasPreviousEpisode: Bool = false

    public init() {}
}

enum PlaybackOverlayPresentation {
    case hidden, passive, focused
}

@MainActor
@Observable
public final class UpNextModel {
    var lookup: UpNextLookup<UpNextInfo> = .resolved(nil)
    public var info: UpNextInfo? {
        get { lookup.item }
        set { lookup = .resolved(newValue) }
    }

    enum Disposition {
        case available, dismissed, advancing, manualRetry
    }
    var disposition: Disposition = .available

    public var dismissed: Bool {
        get { disposition == .dismissed || disposition == .advancing }
        set { disposition = newValue ? .dismissed : .available }
    }

    /// Render from actual presentation, not eligibility. A passive card is visible, but an open
    /// menu must suppress it.
    public var isPresenting: Bool { presentation != .hidden }
    var presentation: PlaybackOverlayPresentation = .hidden

    /// Seconds before the end, unless terminal credits begin earlier.
    public var leadSeconds: TimeInterval = 30

    public init() {}
}

@MainActor
@Observable
public final class SkipGestureModel {
    public var backwardInterval: SkipInterval = .ten
    public var forwardInterval: SkipInterval = .ten

    /// When disabled, swiping during playback must neither pause nor seek. The viewer must
    /// pause first.
    public var seekWithoutPausing: Bool = true
    public var showsControlsOnTap = true
    public var jumpWithoutShowingControls = PlaybackSettings.default.jumpWithoutShowingControls

    public var hintForward: Bool = true
    public var hintVisible: Bool = false
    public var scanLevel: Int = 0
    public var hintToken: Int = 0

    /// Keep the loading indicator on the same side as the skip hint. Plain scrubs use the right
    /// side.
    public var indicatorOnLeft: Bool = false

    public init() {}
}

@MainActor
@Observable
public final class SkipSegmentsModel {
    /// Timeline annotations reuse markers loaded for Skip and Up Next; they must not trigger
    /// additional fetches.
    public var segments: [MediaSegment] = []

    public var dismissedSegmentID: String?

    /// Match dismissals by window, not ID. Community markers can replace a server marker with a
    /// different ID for the same intro.
    public struct DismissedWindow: Equatable, Sendable {
        let kind: String
        let start: TimeInterval
        let end: TimeInterval

        init(_ segment: MediaSegment) {
            kind = segment.kind.rawValue
            start = segment.start
            end = segment.end
        }

        func overlaps(_ segment: MediaSegment) -> Bool {
            kind == segment.kind.rawValue && start < segment.end && end > segment.start
        }
    }
    public var dismissedWindow: DismissedWindow?

    /// Suppress offers just after a skip so an adjacent marker cannot prompt a second press in
    /// the same gesture.
    public var skippedLanding: TimeInterval?

    /// Render only when the container grants the button a slot, not merely when the segment is
    /// eligible.
    public var isPresentingButton: Bool { presentation != .hidden }
    var presentation: PlaybackOverlayPresentation = .hidden

    /// Deep seek landings suppress Skip. Near the start, offer manual Skip without countdown or
    /// focus transfer until the playhead leaves.
    public var seekLanding: SkipSeekLanding?

    public init() {}
}

@MainActor
@Observable
public final class PlayerControlsModel {
    public struct Profile7State {
        public var isAvailable = false
        public var selection = PlaybackSettings.default.dolbyVisionProfile7
    }
    public var profile7 = Profile7State()
    public var artworkPolicy = ArtworkPresentationPolicy(area: .playback)
    @ObservationIgnored weak var cinemaSession: CinemaPreviewSession?
    // MARK: Live playback (written by the view model)
    public var duration: TimeInterval = 0
    public var currentSeconds: TimeInterval = 0
    public var bufferedSeconds: TimeInterval = 0
    public var isPaused: Bool = false
    /// A seek can briefly pause the engine. Show the pause glyph only when both engine state
    /// and viewer intent indicate pause.
    public var intendsPause: Bool = false
    public var isSeeking: Bool = false

    /// Do not mirror transient rate zero into isPaused while confirming resume. Recovery would
    /// mistake it for a user pause.
    public var isResumeConfirming: Bool = false

    /// Hold the latest committed target until the engine catches up. Polling stale engine time
    /// would snap the scrub head backward.
    public var pendingSeekTarget: TimeInterval?

    // MARK: Presentation
    public var title: String = ""   // l10n:content — media/track metadata from the server
    public var subtitle: String = ""   // l10n:content — media/track metadata from the server
    public var hasTrickplay: Bool = false

    // MARK: Info panel
    public let infoCard = InfoCardModel()

    // MARK: Track menus
    public let versions = PlayerVersionMenuModel()
    public let videoZoom = PlayerVideoZoomModel()
    let presentation = PlayerPresentationState()
    public var externalDisplayActive: Bool { presentation.externalDisplayActive }
    public var systemPresentationActive: Bool { presentation.systemPresentationActive }
    public var deviceSceneIsActive: Bool { presentation.deviceSceneIsActive }
    public var circadian: NightShiftSettingsModel?
    public var audioOptions: [PlayerTrackOption] = []
    public var subtitleOptions: [PlayerTrackOption] = []
    public var secondarySubtitleOptions: [PlayerTrackOption] = []
    /// Off is idle. Distinguish a loading second track from an empty or unavailable sidecar.
    public var secondarySubtitleStatus: SecondarySubtitleStatus = .idle
    /// A bitmap primary has fixed authored positioning and cannot stack with a second line. Nil
    /// means no such restriction, not that another track exists.
    public var secondarySubtitleImagePrimaryFormat: String? = nil

    // MARK: Subtitle search / download
    public let subtitleDownload = SubtitleDownloadModel()

    public let subtitleAppearance = SubtitleAppearanceModel()
    public var subtitleStyle: SubtitleStyle {
        get { subtitleAppearance.style }
        set { subtitleAppearance.style = newValue }
    }
    public var primarySubtitleIsBurnedIn: Bool {
        get { subtitleAppearance.primaryIsBurnedIn }
        set { subtitleAppearance.primaryIsBurnedIn = newValue }
    }
    public var subtitleStyleAdjustable: Bool {
        !primarySubtitleIsBurnedIn || secondarySubtitleOptions.contains {
            $0.isSelected && $0.id != PlayerTrackOption.offID
        }
    }

    /// HDR brightness affects only overlays drawn over HDR video, not SDR.
    public var subtitlesRenderHDR: Bool {
        get { subtitleAppearance.rendersHDR }
        set { subtitleAppearance.rendersHDR = newValue }
    }

    // MARK: Live tunables (mirrors of engine state)
    public var engineCapabilities: PlayerEngineCapabilities = []
    public var playbackSpeed: Double = 1.0
    /// Offset in seconds. Positive values delay audio relative to video.
    public var audioDelaySeconds: TimeInterval = 0
    let audioEffects = PlayerAudioEffects()
    public var volumeBoost: PlayerVolumeBoost {
        get { audioEffects.volumeBoost }
        set { audioEffects.volumeBoost = newValue }
    }
    public let audioSyncAdjustment: PlayerAudioSyncEditor
    public static let audioDelayRange = PlayerAudioSyncAdjustment.range
    public var audioSyncHint: LocalizedStringResource {
        Self.audioSyncHint(for: audioDelaySeconds)
    }
    public static func audioSyncHint(for seconds: TimeInterval) -> LocalizedStringResource {
        if seconds < 0 { return "Audio plays earlier than the video." }
        if seconds > 0 { return "Audio plays later than the video." }
        return "Adjust audio earlier or later to match the video."
    }
    public let upscaling = PlayerUpscalingModel()
    /// Offset in seconds. Positive values delay subtitles relative to video.
    public var subtitleDelaySeconds: TimeInterval = 0
    /// Offer Sync only when the overlay can shift the primary cues. Player-drawn tracks ignore
    /// its offset.
    public var subtitleDelayAdjustable: Bool = false
    public var dialogEnhanceEnabled: Bool {
        get { audioEffects.dialogEnhanceEnabled }
        set { audioEffects.dialogEnhanceEnabled = newValue }
    }

    // MARK: Transport UI state (written by the input controller)
    public var controlsVisible: Bool = false {
        didSet {
            if oldValue && !controlsVisible { skipGesture.hintVisible = false }
            #if os(tvOS)
            if controlsVisible && !oldValue { timelineClock.isEnabled = false }
            #else
            if !controlsVisible { timelineClock.isEnabled = false }
            #endif
        }
    }
    public let timelineClock = PlayerTimelineClock()
    var showsJumpTimeline: Bool {
        !controlsVisible && skipGesture.jumpWithoutShowingControls && skipGesture.hintVisible
    }
    public let subtitleLayout = SubtitleControlsLayout()
    public var isScrubbing: Bool = false
    public var scrubSeconds: TimeInterval = 0
    public var previewImage: CGImage?
    public var hasPreviewFrame: Bool { previewImage != nil }
    public var controlBarVisible: Bool = false
    public let controlBar = ControlBarEntryModel()
    /// An open panel pins the transport. Focus in the bar alone still allows idle timeout.
    public var isPanelOpen: Bool = false
    /// Increment on focus and menu activity so the input controller restarts auto-hide even
    /// without a transport command.
    public var controlBarActivity: Int = 0
    let remotePlayPause = RemotePlayPauseInput()


    // MARK: Skipping
    public let skipGesture = SkipGestureModel()
    public let skipSegments = SkipSegmentsModel()

    public var diagnosticsEnabled: Bool = false
    public let songRecognition = SongRecognitionModel()

    // MARK: Up Next (closing-credits next-episode card)
    public let upNextCard = UpNextModel()

    #if os(tvOS)
    let systemAudio: SystemPlaybackAudio

    init(systemAudio: SystemPlaybackAudio) {
        self.systemAudio = systemAudio
        audioSyncAdjustment = PlayerAudioSyncEditor()
    }
    #endif

    public init(audioDelayRange: ClosedRange<TimeInterval> = PlayerAudioSyncAdjustment.range) {
        audioSyncAdjustment = PlayerAudioSyncEditor(range: audioDelayRange)
        #if os(tvOS)
        systemAudio = .shared
        #endif
    }

    // Only the transport spans the pre-show. Reconciliation, captions, progress and seeks must
    // use clip time.
    public var timelineDuration: TimeInterval { cinemaSession?.duration ?? duration }
    public var timelineClipDurations: [TimeInterval] { cinemaSession?.durations ?? [] }
    public var timelineSeconds: TimeInterval { timelinePosition(currentSeconds) }
    public var timelineSeekOrigin: TimeInterval { timelinePosition(pendingSeekTarget ?? currentSeconds) }
    public var displaySeconds: TimeInterval { isScrubbing ? scrubSeconds : timelineSeconds }

    private func timelinePosition(_ local: TimeInterval) -> TimeInterval {
        guard let session = cinemaSession, session.durations.indices.contains(session.index) else { return local }
        return session.offset + min(max(0, local), session.durations[session.index])
    }

    /// Neighboring clips return nil because only the active clip has a trickplay source.
    public func currentClipTime(at seconds: TimeInterval) -> TimeInterval? {
        guard let session = cinemaSession else { return seconds }
        let local = seconds - session.offset
        guard session.durations.indices.contains(session.index),
              local >= 0, local < session.durations[session.index] else { return nil }
        return local
    }

    public func seekOnTimeline(to target: TimeInterval, localSeek: (TimeInterval) -> Void) {
        if let session = cinemaSession {
            guard session.player?.controls === self else { return }
            session.seek(to: target)
        } else {
            localSeek(target)
        }
    }

    public var progressFraction: Double {
        let total = timelineDuration
        guard total > 0 else { return 0 }
        return min(1, max(0, displaySeconds / total))
    }

    public var bufferedFraction: Double {
        let total = timelineDuration
        guard total > 0 else { return 0 }
        return min(1, max(0, timelinePosition(bufferedSeconds) / total))
    }

    public var hasSelectableAudio: Bool { audioOptions.count > 1 }
    public var hasAudioControls: Bool {
        #if os(tvOS)
        if !systemAudio.availableSettings.isEmpty { return true }
        #endif
        return hasSelectableAudio || !engineCapabilities.intersection([.dialogEnhance, .audioDelay, .volumeBoost]).isEmpty
    }
    public var hasSelectableSubtitles: Bool { !subtitleOptions.isEmpty }

    public var activeSkipSegment: MediaSegment? {
        guard let segment = seekEligibleSegment,
              segment.id != skipSegments.dismissedSegmentID,
              skipSegments.dismissedWindow?.overlaps(segment) != true else { return nil }
        return segment
    }

    private var seekEligibleSegment: MediaSegment? {
        guard cinemaSession == nil else { return nil }
        if let landing = skipSegments.skippedLanding,
           currentSeconds >= landing - 0.25,
           currentSeconds < landing + MediaSegment.seekGraceWindow {
            return nil
        }
        guard let segment = skipSegments.segments.activeSkippable(at: currentSeconds) else { return nil }
        if let landing = skipSegments.seekLanding, landing.segmentID == segment.id, !landing.isWithinGrace {
            return nil
        }
        return segment
    }

    public var activeSkipWasSeekEntered: Bool {
        guard let landing = skipSegments.seekLanding, let segment = activeSkipSegment else { return false }
        return landing.segmentID == segment.id && landing.isWithinGrace
    }

    public var skipButtonVisible: Bool {
        guard !upNextCard.isPresenting, upNextCard.disposition != .advancing,
              activeSkipSegment != nil, !upNextHasPriority else { return false }
        // Up Next or other skip modes may have loaded these markers. Even a grace-window
        // seek must respect Off for this kind.
        guard skipMode != .off else { return false }
        if activeSkipWasSeekEntered { return true }
        return skipMode == .on || skipMode == .autoDelay
    }

    // MARK: Up Next presentation

    public var activeCreditsSegment: MediaSegment? {
        guard let segment = seekEligibleSegment, segment.kind == .credits else { return nil }
        return segment
    }

    public var isInTerminalCredits: Bool {
        guard upNextCard.info != nil, let credits = activeCreditsSegment,
              duration.isFinite, duration > 0 else { return false }
        guard credits.followingSceneStart == nil else { return false }
        if credits.end >= duration { return true }
        // Whole-second markers can describe a fractional EOF. Never round across a known
        // following chapter or marker.
        return credits.end == duration.rounded(.down)
            && !infoCard.chapters.contains { $0.start >= credits.end && $0.start < duration }
            && !skipSegments.segments.contains { $0.start >= credits.end && $0.start < duration }
    }

    public var isNearEndByTime: Bool {
        guard duration > 0, currentSeconds > 0 else { return false }
        let remaining = duration - currentSeconds
        return remaining > 0 && remaining <= upNextCard.leadSeconds
    }

    public var hasCreditsMarker: Bool {
        skipSegments.segments.contains { $0.kind == .credits }
    }

    var upNextHasPriority: Bool {
        guard cinemaSession == nil, !upNextCard.dismissed, upNextCard.lookup.reservesPrompt else { return false }
        let lastCredits = skipSegments.segments.last { $0.kind == .credits }
        if let landing = skipSegments.seekLanding, !landing.isWithinGrace,
           landing.segmentID == lastCredits?.id { return false }
        return UpNextWindow(position: currentSeconds, duration: duration, creditsStart: lastCredits?.start,
                            lead: upNextCard.leadSeconds) == .offering
    }

    /// This is an offer, not permission to advance. A post-credits preview does not cancel the offer.
    public var upNextActive: Bool {
        upNextHasPriority && upNextCard.info != nil
    }

    var shouldPresentUpNextPassively: Bool {
        activeSkipWasSeekEntered && upNextCard.disposition != .manualRetry
    }

    public var skipModes: SkipMarkerModes = .allOff

    public var skipMode: SkipIntrosMode {
        skipModes.mode(for: activeSkipSegment?.kind ?? .credits)
    }

    public var automaticSkipDelay: TimeInterval {
        skipModes.delay(for: activeSkipSegment?.kind ?? .credits)
    }

    /// Playback position in seconds at which the countdown ends; nil when not counting down.
    public var autoSkipAtSeconds: TimeInterval?

    public var autoSkipNotice: AutoSkipNotice?
}

public struct SkipSeekLanding: Equatable, Sendable {
    public let segmentID: String
    public let isWithinGrace: Bool

    public init(segmentID: String, isWithinGrace: Bool) {
        self.segmentID = segmentID
        self.isWithinGrace = isWithinGrace
    }
}

public struct AutoSkipNotice: Equatable, Identifiable, Sendable {
    public let id: UUID
    /// `l10n:content` marker here was simply wrong and kept it out of the catalog.
    public let label: LocalizedStringResource

    public init(label: LocalizedStringResource) {
        self.id = UUID()
        self.label = label
    }
}

public struct UpNextInfo: Equatable, Sendable {
    public let item: MediaItem
    public let playlistIndex: Int?
    public let eyebrow: Text
    /// Text preserves both provider titles and the localized fallback for a masked episode.
    public let showName: Text
    public let metaLine: String?
    /// In placeholder mode, supply only spoiler-safe series artwork, never an episode still.
    public let thumbnailURLs: [URL]
    public let blurThumbnail: Bool
    public let spoilerSettings: SpoilerSettings

    public init(
        item: MediaItem,
        playlistIndex: Int? = nil,
        eyebrow: Text = Text("Up Next", comment: "Eyebrow label above the episode name on the in-player Up Next card."),
        showName: Text,
        metaLine: String?,
        thumbnailURLs: [URL],
        blurThumbnail: Bool,
        spoilerSettings: SpoilerSettings = .default
    ) {
        self.item = item
        self.playlistIndex = playlistIndex
        self.eyebrow = eyebrow
        self.showName = showName
        self.metaLine = metaLine
        self.thumbnailURLs = thumbnailURLs
        self.blurThumbnail = blurThumbnail
        self.spoilerSettings = spoilerSettings
    }
}
#endif

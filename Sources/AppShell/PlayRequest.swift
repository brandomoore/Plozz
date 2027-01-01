#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureHomeCore
import FeaturePlayback
import FeatureHome
import FeatureMusic
import FeaturePlayback
import MediaTransportCore
import MetadataKit
import FeatureSearch
import FeatureSettings
import FeatureProfiles
import RatingsService
import TraktService
import SeerService
import SimklService
import AniListService
import MALService
import LastFmService

struct PlaybackResumeIntent: Identifiable {
    let id = UUID()
    let item: MediaItem
    let linkAuthorization: (@MainActor () -> Bool)?

    init(_ item: MediaItem, linkAuthorization: (@MainActor () -> Bool)? = nil) {
        self.item = item
        self.linkAuthorization = linkAuthorization
    }

    @MainActor var isAuthorized: Bool { linkAuthorization?() != false }

    @MainActor func present(
        settings: PlaybackSettings, playRequest: Binding<PlayRequest?>,
        resumePrompt: Binding<PlaybackResumeIntent?>, playlist: () -> VideoPlaylistPlaybackContext? = { nil }
    ) {
        guard isAuthorized else { return }
        if item.effectiveDiscPlayback(default: settings.discPlayback) != .openMenu,
           settings.shouldAskBeforeResuming(at: item.resumePosition) {
            playRequest.wrappedValue = nil
            resumePrompt.wrappedValue = self
        } else {
            resumePrompt.wrappedValue = nil
            playRequest.wrappedValue = request(at: item.resumePosition ?? 0, playlist: playlist())
        }
    }

    @MainActor func request(at position: TimeInterval, playlist: VideoPlaylistPlaybackContext? = nil) -> PlayRequest? {
        guard isAuthorized else { return nil }
        return PlayRequest(item: item, startPosition: position, playlist: playlist, linkAuthorization: linkAuthorization)
    }
}

struct PlayRequest: Identifiable, Equatable {
    let item: MediaItem
    private(set) var startPosition: TimeInterval
    let traceID: UUID
    let requestedAt: Date
    let playlist: VideoPlaylistPlaybackContext?
    let linkAuthorization: (@MainActor () -> Bool)?

    init(
        item: MediaItem,
        startPosition: TimeInterval,
        traceID: UUID = UUID(),
        requestedAt: Date = Date(),
        versionPreferences: any VersionPreferenceStoring = VersionPreferenceStore(),
        capabilities: MediaCapabilities = .detected(),
        playlist: VideoPlaylistPlaybackContext? = nil,
        linkAuthorization: (@MainActor () -> Bool)? = nil
    ) {
        self.linkAuthorization = linkAuthorization
        self.item = linkAuthorization != nil ? item : DetailPlaybackSelection.playbackReady(
            item,
            preferences: versionPreferences,
            capabilities: capabilities
        )
        self.startPosition = startPosition
        self.traceID = traceID
        self.requestedAt = requestedAt
        self.playlist = playlist
    }

    var id: String { item.id }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.traceID == rhs.traceID && lhs.item == rhs.item
            && lhs.startPosition == rhs.startPosition
    }
}
#endif

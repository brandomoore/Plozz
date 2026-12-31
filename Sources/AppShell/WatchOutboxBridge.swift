#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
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

struct WatchOutboxBridge: Sendable {
    let beginLiveSession: @MainActor @Sendable (_ accountID: String, _ item: MediaItem) -> Void
    /// Enqueue the final mutation before ending the live session and draining, or older
    /// progress can overwrite it. watchedPercent ranges from 0 to 100.
    let finishPlayback: @MainActor @Sendable (_ accountID: String?, _ itemID: String, _ watchedPercent: Double, _ mutation: WatchMutation?, _ item: MediaItem?) -> Void
    let checkpoint: @MainActor @Sendable (_ mutation: WatchMutation) -> Void
    let crossServerSync: @Sendable () -> Bool
    var identitySources: (@MainActor @Sendable (MediaItem) -> [MediaSourceRef])? = nil
    var trackerPlayback: @MainActor @Sendable (TrackerPlaybackSample) -> Void = { _ in }
    var endWithoutProgress: @MainActor @Sendable (_ accountID: String?, _ itemID: String, _ kind: MediaItemKind) -> Void = { _, _, _ in }
}
#endif

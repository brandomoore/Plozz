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

/// Bundles the watch-outbox interactions the full-screen player needs: live-
/// session registration (so the convergence reconciler defers writes against the
/// server currently streaming) plus the durable final convergence enqueue. Passed
/// down the tab hierarchy in place of a bare enqueue closure so the player can
/// both guard and converge through one value.
struct WatchOutboxBridge: Sendable {
    /// Register `(accountID, itemID)` as the live in-app session (idempotent).
    let beginLiveSession: @MainActor @Sendable (_ accountID: String, _ item: MediaItem) -> Void
    /// Queue the final convergence mutation, then end the live session and drain
    /// so old progress cannot overwrite the final state. `watchedPercent`
    /// (0...100) is the fraction watched at stop, used to drive the optimistic
    /// in-UI progress update (the resume bar on the surface the user returns to).
    let finishPlayback: @MainActor @Sendable (_ accountID: String?, _ itemID: String, _ watchedPercent: Double, _ mutation: WatchMutation?, _ item: MediaItem?) -> Void
    /// Durably enqueue a mid-play convergence `mutation` without ending the live
    /// session, so progress fans out to the **other** servers (the launch server
    /// stays deferred while it plays). Pure local enqueue + drain — no network on
    /// the caller's path.
    let checkpoint: @MainActor @Sendable (_ mutation: WatchMutation) -> Void
    /// Live read of the launch profile's "sync watch state across
    /// servers" preference, evaluated at stop/checkpoint time (not captured at
    /// player start) so flipping the toggle mid-playback takes effect on the next
    /// convergence. Backed by a thread-safe UserDefaults read.
    let crossServerSync: @Sendable () -> Bool
    /// The shell fences this lookup to the launch profile/server identity. The
    /// main-actor read keeps validation and snapshot selection atomic with a switch.
    var identitySources: (@MainActor @Sendable (MediaItem) -> [MediaSourceRef])? = nil
    var trackerPlayback: @MainActor @Sendable (TrackerPlaybackSample) -> Void = { _ in }
    var endWithoutProgress: @MainActor @Sendable (_ accountID: String?, _ itemID: String) -> Void = { _, _ in }
}
#endif

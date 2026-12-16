#if canImport(SwiftUI) && canImport(UIKit)
import CoreModels
import SwiftUI

/// Shell-owned native presentation controls for an already-retained engine.
@MainActor
public struct LiveChannelPresentationContext {
    public let engine: any LiveChannelEngine
    public let sessionID: UUID?
    public let permitsExternalPresentation: Bool
    public let isVisible: Bool
    public let showsControls: Bool
    public let intendsPlayback: Bool
    /// True while the channel is playing sound only (radio). There is no video
    /// to show in a Picture in Picture window, so it must never start one.
    public let isAudioOnly: Bool
    /// The profile's "Start Picture in Picture automatically" setting.
    public let automaticPictureInPictureEnabled: Bool
    public let automaticPiP: AutomaticPictureInPictureHandoff
    public let hasSelectedSubtitle: Bool
    public let continuationChanged: @MainActor (Bool) -> Void
    public let restoreUI: @MainActor () async -> Bool
    public let registerInvalidation: @MainActor (@escaping @MainActor () -> Void) -> Void
    public let stopPlayback: @MainActor () -> Void
}
#endif

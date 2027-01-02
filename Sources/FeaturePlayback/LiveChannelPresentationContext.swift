#if canImport(SwiftUI) && canImport(UIKit)
import CoreModels
import SwiftUI

#if os(iOS)
package struct PlayerRoutePickerPresented: PreferenceKey {
    package static let defaultValue = false
    package static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = nextValue() || value
    }
}
#endif

@MainActor
public struct LiveChannelPresentationContext {
    public let engine: any LiveChannelEngine
    public let sessionID: UUID?
    public let permitsExternalPresentation: Bool
    public let isVisible: Bool
    public let showsControls: Bool
    public let intendsPlayback: Bool
    public let isAudioOnly: Bool
    public let automaticPictureInPictureEnabled: Bool
    public let automaticPiP: AutomaticPictureInPictureHandoff
    public let hasSelectedSubtitle: Bool
    public let continuationChanged: @MainActor (Bool) -> Void
    public let restoreUI: @MainActor () async -> Bool
    public let registerInvalidation: @MainActor (@escaping @MainActor () -> Void) -> Void
    public let stopPlayback: @MainActor () -> Void
}
#endif

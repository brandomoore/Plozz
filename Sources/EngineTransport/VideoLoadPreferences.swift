import AetherEngine
import CoreModels

package extension LoadOptions {
    mutating func applyReadAhead(_ preference: PlaybackReadAhead) {
        // Segments are roughly four seconds. The engine enforces its free-space budget.
        switch preference {
        case .automatic: forwardBufferSegments = nil
        case .oneMinute: forwardBufferSegments = 15
        case .fiveMinutes: forwardBufferSegments = 75
        case .tenMinutes: forwardBufferSegments = 150
        case .maximumAvailable: forwardBufferSegments = 2_700
        }
        sessionCacheByteBudget = preference == .automatic ? nil : Int.max
    }

    mutating func applyUpscaling(_ selection: PlaybackVideoUpscaling) {
        upscalesLowResolutionVideo = selection != .off
        upscalesFullHDVideo = selection == .standard || selection == .animation
        switch selection {
        case .automatic(let isAnimation):
            limitsUpscalingTo720p = true
            upscaleScaler = isAnimation ? .lineArt : .automatic
        case .off, .standard, .animation:
            limitsUpscalingTo720p = false
            upscaleScaler = selection == .animation ? .lineArt : .automatic
        }
    }
}

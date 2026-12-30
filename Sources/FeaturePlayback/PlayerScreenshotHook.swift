import Foundation

public enum PlayerScreenshotHook {
    public enum Panel: String, Sendable {
        case info
        case subtitleStyle
        case subtitleTracks
        case versions
        case playback
    }

    @MainActor
    public static var pendingPanel: Panel?
}

public enum LiveChannelScreenshotHook {
    public enum Surface: String, Sendable {
        case info, onNow, guide, playback
    }

    @MainActor
    public static var pendingSurface: Surface?
}

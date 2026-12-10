#if canImport(SwiftUI)
import SwiftUI

public extension EnvironmentValues {
    @Entry var liveTVChannelNamePreviewSamples: [String] = []
    @Entry var liveTVShowsActivityInHeader = false
    @Entry var liveTVIsCornerPreview = false
    @Entry var liveTVPreviewHandoff: LiveTVPreviewHandoff = .none
}

public enum LiveTVPreviewHandoff {
    case none, dismissingGuide, readyForCover
}

public struct LiveTVPreviewActivity: Equatable {
    public let channelID: String
    public let label: LocalizedStringResource

    public init(channelID: String, label: LocalizedStringResource) {
        self.channelID = channelID
        self.label = label
    }
}

public struct LiveTVPreviewActivityKey: PreferenceKey {
    public static var defaultValue: LiveTVPreviewActivity? { nil }
    public static func reduce(value: inout LiveTVPreviewActivity?, nextValue: () -> LiveTVPreviewActivity?) {
        value = nextValue() ?? value
    }
}

#if os(tvOS)
/// Identifies the prepared stream whose guide preview is actually displaying video.
public struct LiveTVPreviewVideoKey: PreferenceKey {
    public static var defaultValue: UUID? { nil }
    public static func reduce(value: inout UUID?, nextValue: () -> UUID?) {
        value = nextValue() ?? value
    }
}
#endif
#endif

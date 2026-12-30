#if canImport(SwiftUI)
import SwiftUI
import CoreModels

private struct PlozzWatchStatusIndicatorKey: EnvironmentKey {
    static let defaultValue: WatchStatusIndicator = .default
}

private struct PlozzUnwatchedEpisodeCountKey: EnvironmentKey {
    static let defaultValue = WatchStatusIndicatorSettingsStore.defaultShowsUnwatchedEpisodeCount
}

private struct PlozzProgressBarsKey: EnvironmentKey {
    static let defaultValue = WatchStatusIndicatorSettingsStore.defaultShowsProgressBars
}

private struct ContentRatingVisibilityKey: EnvironmentKey {
    static let defaultValue = ContentRatingSettingsStore.defaultShowsRatings
}

private struct PlozzWatchIndicatorColorKey: EnvironmentKey {
    static let defaultValue: WatchIndicatorColor = .default
}

private struct PlozzEpisodeCountBadgeStyleKey: EnvironmentKey {
    static let defaultValue = EpisodeCountBadgeStyle.default
}

public extension EnvironmentValues {
    var plozzShowsContentRatings: Bool {
        get { self[ContentRatingVisibilityKey.self] }
        set { self[ContentRatingVisibilityKey.self] = newValue }
    }

    var plozzShowsProgressBars: Bool {
        get { self[PlozzProgressBarsKey.self] }
        set { self[PlozzProgressBarsKey.self] = newValue }
    }

    var plozzEpisodeCountBadgeStyle: EpisodeCountBadgeStyle {
        get { self[PlozzEpisodeCountBadgeStyleKey.self] }
        set { self[PlozzEpisodeCountBadgeStyleKey.self] = newValue }
    }

    var plozzWatchIndicatorColor: WatchIndicatorColor {
        get { self[PlozzWatchIndicatorColorKey.self] }
        set { self[PlozzWatchIndicatorColorKey.self] = newValue }
    }

    var plozzShowsUnwatchedEpisodeCount: Bool {
        get { self[PlozzUnwatchedEpisodeCountKey.self] }
        set { self[PlozzUnwatchedEpisodeCountKey.self] = newValue }
    }

    var plozzWatchStatusIndicator: WatchStatusIndicator {
        get { self[PlozzWatchStatusIndicatorKey.self] }
        set { self[PlozzWatchStatusIndicatorKey.self] = newValue }
    }
}
#endif

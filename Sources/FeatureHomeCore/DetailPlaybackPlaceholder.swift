import CoreModels
@_exported import PlaybackSelectionKit

extension DetailPlaybackSelection {
    public static func showsPlayPlaceholder(
        for item: MediaItem,
        hasPlayTarget: Bool,
        childrenLoaded: Bool,
        seasonLoadState: SeasonLoadState?
    ) -> Bool {
        guard !hasPlayTarget,
              item.kind == .series || item.kind == .season,
              item.hasPlayableLibraryTarget() else { return false }
        if !childrenLoaded { return true }
        if case .notLoaded? = seasonLoadState { return true }
        return false
    }

    public static func showsPlayPlaceholder(
        for item: MediaItem,
        hasPlayTarget: Bool,
        childrenLoaded: Bool,
        seriesResolution: SeriesPlayResolution
    ) -> Bool {
        guard !hasPlayTarget,
              item.kind == .series || item.kind == .season,
              item.hasPlayableLibraryTarget() else { return false }
        if !childrenLoaded { return true }
        return seriesResolution.isPending
    }
}

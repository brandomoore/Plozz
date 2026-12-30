import CoreModels
import Foundation

public enum HeroEmptyCuration {
    public static func isAuthoritative(
        settings: HeroSettings,
        continueWatching: [MediaItem],
        watchlist: [MediaItem],
        recentlyAdded: [MediaItem],
        randomLibraries: [HeroRandomLibrary],
        seerConnected: Bool,
        featuredDiscoveryEnabled: Bool? = nil,
        collectionState: LoadState<[MediaItem]> = .idle
    ) -> Bool {
        guard settings.isActive else { return true }
        for source in settings.sources {
            switch source {
            case .continueWatching:
                if !continueWatching.isEmpty { return false }
            case .watchlist:
                if !watchlist.isEmpty { return false }
            case .recentlyAdded:
                if !recentlyAdded.isEmpty { return false }
            case .randomFromLibrary:
                if !randomLibraries.isEmpty { return false }
            case .collection:
                if !settings.collections.isEmpty, collectionState != .empty { return false }
            case .featured:
                if featuredDiscoveryEnabled ?? seerConnected { return false }
            }
        }
        return true
    }
}

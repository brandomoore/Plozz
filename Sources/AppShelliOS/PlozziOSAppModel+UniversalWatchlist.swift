#if os(iOS)
import AppRuntime
import CoreModels
import ProviderPlex
import FeatureWatchlistCore
import Foundation
import MDBListService

extension PlozziOSAppModel: UniversalWatchlistHost {
    var activeProfileAwaitsUnlock: Bool { activeProfileNeedsUnlock }

    static func universalWatchlistStorageDirectory() -> URL? {
        writableStateDirectory()?
            .appendingPathComponent("PlozzMediaState", isDirectory: true)
            .appendingPathComponent("Watchlist", isDirectory: true)
    }

    var universalWatchlistStorageDirectory: URL? {
        Self.universalWatchlistStorageDirectory()
    }

    var plexWatchlistIdentityGeneration: Int { plexHomeUsers?.plexIdentityGeneration ?? 0 }

    var plexDiscoverTokens: PlexDiscoverTokenBox { plexHomeUsers.plexDiscoverTokens }


    var trackerWatchlistDestinations: [any WatchlistDestination] {
        trackers.destinations
    }

    var droppedShowDestinations: [any DroppedShowDestination] { trackers.droppedShowDestinations }
}
#endif

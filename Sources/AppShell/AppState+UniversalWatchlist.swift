import AppRuntime
import CoreModels
import ProviderPlex
import FeatureWatchlistCore
import Foundation
import MDBListService
import Observation

@MainActor
@Observable
final class TrackerViewerScope {
    var namespace: String??
    var identityGeneration: Int?
}

extension AppState: UniversalWatchlistHost {
    public var activeProfileAwaitsUnlock: Bool { profileFlow.activeProfileAwaitsUnlock }

    static func universalWatchlistStorageDirectory() -> URL? {
        writableStateDirectory()?
            .appendingPathComponent("PlozzMediaState", isDirectory: true)
            .appendingPathComponent("Watchlist", isDirectory: true)
    }

    public var universalWatchlistStorageDirectory: URL? {
        Self.universalWatchlistStorageDirectory()
    }

    public var profiles: ProfilesModel { profilesModel }

    public var plexWatchlistIdentityGeneration: Int { plexHomeUsers.plexIdentityGeneration }

    public var plexDiscoverTokens: PlexDiscoverTokenBox { plexHomeUsers.plexDiscoverTokens }


    public var trackerWatchlistDestinations: [any WatchlistDestination] {
        trackers.destinations
    }

    public var droppedShowDestinations: [any DroppedShowDestination] { trackers.droppedShowDestinations }
}

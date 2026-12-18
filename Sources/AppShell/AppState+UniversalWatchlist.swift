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

/// tvOS adapter onto the shared ``UniversalWatchlistHost`` runtime. Everything the
/// watchlist actually *does* — alias resolution, fan-out, native import, identity
/// reconciliation — lives once in `AppRuntime`; this file only says where the tvOS
/// shell keeps its pieces.
extension AppState: UniversalWatchlistHost {
    /// See `UniversalWatchlistHost.activeProfileAwaitsUnlock`.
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
        // Peers, not a fallback chain: a viewer may sync to both, and
        // one service being unconfigured or unusable must not affect the
        // other.
        let candidates: [(any WatchlistDestination)?] = [
            traktService.watchlistDestination,
            simklService.watchlistDestination,
            wetrakrService.watchlistDestination,
            !profiles.activeProfile.isKids && profiles.activeNamespace == mdbListService.namespace
                ? mdbListService.watchlistDestination : nil,
            anilistService.watchlistDestination,
            malService.watchlistDestination,
        ]
        return candidates.compactMap { $0 }
    }
}

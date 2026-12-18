import CoreModels
import HomeBrowseKit

public typealias UpcomingFeedLoader = HomeBrowseKit.UpcomingFeedLoader
public typealias HeroDiscoveryRuntime = HomeBrowseKit.HeroDiscoveryRuntime

@MainActor
extension UniversalWatchlistHost {
    public var upcomingAccounts: [ResolvedAccount] {
        let resolved = accountsProviders.resolvedActiveAccounts
        guard let chosen = profiles.storedActiveAccountIDs(for: profiles.activeProfileID) else {
            return resolved
        }
        let selected = Set(chosen)
        return resolved.filter { selected.contains($0.account.id) }
    }
}

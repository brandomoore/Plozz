import Foundation

public struct NavigationContentAvailability: Equatable, Sendable {
    public let hasHomeContent: Bool
    public let hasSearchContent: Bool
    public let hasWatchlistItems: Bool
    public let hasUpcomingContent: Bool
    public let prefersLiveTV: Bool
    public let hasLiveTVSource: Bool
    private let hasMusicOnlyAccount: Bool

    public init(
        accounts: [Account],
        libraries: [AggregatedLibrary],
        discoveredAccountIDs: Set<String>,
        disabledLibraryKeys: Set<String>,
        hasDiscoverySearch: Bool,
        hasWatchlistItems: Bool,
        hasWatchlistTitles: Bool = false
    ) {
        let accountIDs = Set(accounts.map(\.id))
        hasLiveTVSource = accounts.contains { $0.server.provider == .iptv }
        hasMusicOnlyAccount = !accounts.isEmpty && accounts.allSatisfy { $0.server.provider == .subsonic }
        let hasLibraries = libraries.contains {
            accountIDs.contains($0.accountID)
                && !disabledLibraryKeys.contains($0.key)
                && !$0.library.isMusic
        }
        let hasUnresolvedMediaServer = accounts.contains {
            $0.server.provider != .iptv && $0.server.provider != .subsonic
                && !discoveredAccountIDs.contains($0.id)
        }
        hasSearchContent = hasLibraries || hasUnresolvedMediaServer || hasDiscoverySearch
        hasHomeContent = hasSearchContent || accounts.contains { $0.server.provider == .plex }
        self.hasWatchlistItems = hasWatchlistItems
        let hasReleaseLibrary = libraries.contains {
            accountIDs.contains($0.accountID)
                && !disabledLibraryKeys.contains($0.key)
                && $0.library.supportsUpcomingReleases
        }
        hasUpcomingContent = hasReleaseLibrary || hasUnresolvedMediaServer
            || hasWatchlistTitles || hasDiscoverySearch
        prefersLiveTV = (!hasHomeContent && !hasMusicOnlyAccount)
            || (!accounts.isEmpty && accounts.allSatisfy { $0.server.provider == .iptv } && !hasLibraries)
    }

    public var automaticallyHiddenKeys: Set<String> {
        var hidden: Set<String> = []
        if !hasHomeContent { hidden.insert(NavigationLibraryLayout.homeKey) }
        if !hasSearchContent { hidden.insert(NavigationLibraryLayout.searchKey) }
        if !hasWatchlistItems { hidden.insert(NavigationLibraryLayout.watchlistKey) }
        if !hasUpcomingContent { hidden.insert(NavigationLibraryLayout.upcomingKey) }
        return hidden
    }

    public var prefersMusic: Bool { !hasHomeContent && hasMusicOnlyAccount }

    public static func reconcileLibraries(
        discovered: [AggregatedLibrary],
        unreachableAccountIDs: Set<String>,
        remembered: [AggregatedLibrary]
    ) -> [AggregatedLibrary] {
        let carriedOver = remembered.filter { unreachableAccountIDs.contains($0.accountID) }
        var seen: Set<String> = []
        return (discovered + carriedOver).filter { seen.insert($0.key).inserted }
    }
}

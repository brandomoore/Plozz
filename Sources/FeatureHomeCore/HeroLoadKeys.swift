import CoreModels
import Foundation

/// Playback/root hydration follows routing changes even when a pinned catalog
/// presentation keeps its display id. Status, artwork and copy are not inputs.
public struct HeroPlaybackResolutionKey: Equatable, Sendable {
    private let id: String
    private let kind: MediaItemKind
    private let providerIDs: [String: String]
    private let sourceAccountID: String?
    private let selectedSourceAccountID: String?
    private let explicitSourceSelection: Bool
    private let selectedVersionID: String?
    private let versions: [MediaVersion]
    private let sources: [MediaSourceRef]
    private let seriesID: String?
    private let resumePosition: TimeInterval?
    private let isPlayed: Bool
    private let hasBeenPlayed: Bool
    private let lastPlayedAt: Date?
    private let isDiscovery: Bool
    private let hasValidatedSource: Bool
    private let scopeID: ObjectIdentifier?
    private let identityIndexRevision: Int

    public init(item: MediaItem, scopeID: ObjectIdentifier?, identityIndexRevision: Int) {
        id = item.id
        kind = item.kind
        providerIDs = item.providerIDs
        sourceAccountID = item.sourceAccountID
        selectedSourceAccountID = item.selectedSourceAccountID
        explicitSourceSelection = item.explicitSourceSelection
        selectedVersionID = item.selectedVersionID
        versions = item.versions
        sources = item.sources
        seriesID = item.seriesID
        resumePosition = item.resumePosition
        isPlayed = item.isPlayed
        hasBeenPlayed = item.hasBeenPlayed
        lastPlayedAt = item.lastPlayedAt
        isDiscovery = !item.discoverySources.isEmpty
        hasValidatedSource = item.locallyValidatedPlayableSource
        self.scopeID = scopeID
        self.identityIndexRevision = identityIndexRevision
    }
}

public struct HeroResolutionCacheEntry: Sendable {
    private let key: HeroPlaybackResolutionKey
    private let item: MediaItem

    public init(key: HeroPlaybackResolutionKey, item: MediaItem) {
        self.key = key
        self.item = item
    }

    public func value(for key: HeroPlaybackResolutionKey) -> MediaItem? {
        self.key == key ? item : nil
    }
}

/// Content-loading identity, independent of carousel presentation preferences.
/// Keyed on account/item MEMBERSHIP, not full item values: re-aggregation folds
/// (`ContentRefresh` reloads Home ~every 15 s while foreground) re-fetch the
/// same titles with volatile status fields (resume position, availability,
/// artwork/copy). Those must NOT restart hero curation — otherwise the
/// `.task(id: heroLoadKey)` chain tears the settled hero, re-resolves it over
/// the network, and re-warms artwork on every fold (the visible "hero leaves,
/// art re-renders" flicker and the slow hero paint). Status-only changes have
/// their own lane, like `HeroStatusRefreshKey` documents below.
public struct HeroCurationLoadKey: Equatable, Sendable {
    public let isAwaitingSources: Bool
    public let openingSource: HeroSourceKind?
    private let continueWatchingIDs: [Member]
    private let watchlistIDs: [Member]
    private let recentlyAddedIDs: [Member]
    private let libraries: [AggregatedLibrary]
    private let configuration: HeroConfigurationKey
    private let visibility: HomeLibraryVisibility
    private let freshnessRevision: Int
    private let identityIndexRevision: Int
    private let watchlistMembershipRevision: Int
    private let scopeID: ObjectIdentifier
    private let seerRevision: UUID
    private let discoverySeeds: [HeroDiscoveryRequest.SeedIdentity]

    private struct Member: Equatable, Sendable {
        let accountID: String?
        let id: String
        let watchlistHasLibraryCopy: Bool

        init(_ item: MediaItem) {
            accountID = item.sourceAccountID
            id = item.id
            watchlistHasLibraryCopy = item.watchlistAliasID != nil && item.locallyValidatedPlayableSource
        }
    }

    public func canRetainOpening(from previous: Self) -> Bool {
        guard scopeID == previous.scopeID, configuration == previous.configuration,
              visibility.disabledKeys == previous.visibility.disabledKeys,
              let openingSource, openingSource == previous.openingSource else { return false }
        switch openingSource {
        case .continueWatching: return continueWatchingIDs.starts(with: previous.continueWatchingIDs)
        case .recentlyAdded: return recentlyAddedIDs == previous.recentlyAddedIDs
        case .watchlist:
            return watchlistIDs == previous.watchlistIDs && watchlistMembershipRevision == previous.watchlistMembershipRevision
        case .featured, .randomFromLibrary, .collection: return false
        }
    }

    public init(
        content: HomeViewModel.Content,
        settings: HeroSettings,
        visibility: HomeLibraryVisibility,
        freshnessRevision: Int,
        identityIndexRevision: Int,
        watchlistMembershipRevision: Int = 0,
        scopeID: ObjectIdentifier,
        seerRevision: UUID,
        isPreparingHome: Bool = false,
        isShowingTrackerPreview: Bool = false,
        loadingRows: Set<HomeRowKind> = [],
        pendingHeroFeeds: Set<HomeRowKind> = [],
        language: String = "en"
    ) {
        continueWatchingIDs = settings.isEnabled(.continueWatching) ? content.continueWatching.map(Member.init) : []
        watchlistIDs = settings.isEnabled(.watchlist) ? content.watchlist.map(Member.init) : []
        recentlyAddedIDs = settings.isEnabled(.recentlyAdded) ? content.latest.map(Member.init) : []
        libraries = settings.isEnabled(.randomFromLibrary) || settings.isEnabled(.collection)
            ? content.libraries : []
        configuration = HeroConfigurationKey(settings: settings, language: language)
        self.visibility = visibility
        self.freshnessRevision = freshnessRevision
        isAwaitingSources = isPreparingHome || HomeHeroLaunchPolicy.isAwaitingSources(
            settings: settings, loadingRows: loadingRows, isShowingTrackerPreview: isShowingTrackerPreview
        )
        openingSource = isPreparingHome ? nil : HomeHeroLaunchPolicy.openingSource(
            for: settings, content: content, pending: pendingHeroFeeds.union(loadingRows)
        )
        let enrichesCollectionHistory = settings.isEnabled(.collection) && settings.hideWatched
        self.identityIndexRevision = settings.requiresDiscoveryVerification
            || (settings.isActive && enrichesCollectionHistory)
            ? identityIndexRevision : 0
        self.watchlistMembershipRevision = settings.isActive && settings.isEnabled(.watchlist)
            ? watchlistMembershipRevision : 0
        self.scopeID = scopeID
        self.seerRevision = seerRevision
        discoverySeeds = settings.usesDiscoveryWatchlistSeeds
            ? HeroDiscoveryRequest(seeds: content.watchlist).seedIdentities : []
    }
}

/// Restarts optional status work when published titles or request scope change,
/// never when a response merely changes availability or download progress.
public struct HeroStatusRefreshKey: Equatable, Sendable {
    public let isActive: Bool
    private let configuration: HeroConfigurationKey
    private let contextID: String
    private let scopeID: ObjectIdentifier
    private let candidates: [Candidate]

    private struct Candidate: Equatable, Sendable {
        let id: String
        let kind: MediaItemKind
        let tmdbID: String?
    }

    public init(
        requestableItems: [MediaItem],
        settings: HeroSettings?,
        isConfigured: Bool,
        contextID: String,
        scopeID: ObjectIdentifier
    ) {
        configuration = HeroConfigurationKey(settings: settings)
        self.contextID = contextID
        self.scopeID = scopeID
        let enabled = isConfigured && settings?.isActive == true && settings?.isEnabled(.featured) == true
        candidates = enabled ? requestableItems.prefix(HeroSettings.maxItemsRange.upperBound).map {
            Candidate(id: $0.id, kind: $0.kind, tmdbID: $0.providerIDs.providerID(.tmdb))
        } : []
        isActive = enabled && !candidates.isEmpty
    }
}

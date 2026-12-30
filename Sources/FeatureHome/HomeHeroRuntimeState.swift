#if canImport(SwiftUI)
import Observation
import SwiftUI
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import HeroUI
import MetadataKit

/// tvOS can recreate a tab subtree. Keep the curated hero above it for this profile only.
@MainActor
@Observable
public final class HomeHeroRuntimeState {
    var items: [MediaItem] = []
    var completedKey: HeroRecomputeKey? {
        didSet {
            if completedKey?.lineup != completedLineup { completedLineup = completedKey?.lineup }
        }
    }
    private(set) var completedLineup: HeroRecomputeKey.Lineup?
    var cachedItems: [MediaItem] = []
    var cachedKey: HeroConfigurationKey?
    var cachedDisabledLibraryKeys: Set<String> = []
    var hasHydratedCache = false
    var externalRefreshRevision = 0
    var identityIndexRevision = 0
    var requestStatusContext: String?
    @ObservationIgnored let randomRolls = HeroRandomRollStore()
    @ObservationIgnored var freshnessRefresh = HeroFreshnessRefreshDriver()
    @ObservationIgnored private(set) var scopeRevision = 0
    /// A committed swipe needs both slides to survive an intervening refresh.
    @ObservationIgnored var pinnedItemIDs: Set<String> = []
    @ObservationIgnored public internal(set) var trailerReturnItemID: String?
    @ObservationIgnored var retainedMisses: [String: Int] = [:]
    @ObservationIgnored var candidatePool: HeroFreshnessCandidatePool = .empty
    @ObservationIgnored var sourceEligibility: HeroSourceEligibility = .unrestricted
    @ObservationIgnored let supportingSourceIndex = HeroSupportingSourceIndex()
    var watchMutations: [MediaItemMutation] = []
    var durableWatchMutations: [MediaItemMutation] = []
    var hasHydratedDurableMutations = false

    static let maxSessionWatchMutations = 128

    public init() {}

    func hydrateLaunchHero(
        from model: HomeViewModel, settings: HeroSettings?, disabledKeys: Set<String>, language: String
    ) {
        guard !hasHydratedCache, completedKey == nil, items.isEmpty else { return }
        if let settings, let cached = model.cachedHeroItems(for: settings, language: language) {
            cachedKey = HeroConfigurationKey(settings: settings, language: language)
            cachedDisabledLibraryKeys = disabledKeys
            cachedItems = cached
            hasHydratedCache = true
        } else {
            hasHydratedCache = !model.needsLaunchPreparation
        }
    }

    func synchronizeRequestContext(_ context: String) {
        guard requestStatusContext != context else { return }
        items = HeroDiscoveryStatus.clearingRequestStatus(in: items)
        cachedItems = HeroDiscoveryStatus.clearingRequestStatus(in: cachedItems)
        requestStatusContext = context
    }

    func resetForLibraryVisibility(
        disabledKeys: Set<String>, cached: [MediaItem], settings: HeroSettings?, requestContext: String,
        language: String = "en"
    ) {
        let previous = items
        let sameRequestContext = requestStatusContext == requestContext
        resetForSourceScopeChange()
        hasHydratedCache = !cached.isEmpty
        cachedDisabledLibraryKeys = disabledKeys
        cachedItems = HeroDiscoveryStatus.retainingRequestStatus(
            in: cached, from: previous, sameRequestContext: sameRequestContext
        )
        cachedKey = HeroConfigurationKey(settings: settings, language: language)
        requestStatusContext = requestContext
    }

    public func resetForSourceScopeChange() {
        items = []
        completedKey = nil
        cachedItems = []
        cachedKey = nil
        cachedDisabledLibraryKeys = []
        hasHydratedCache = false
        freshnessRefresh = HeroFreshnessRefreshDriver()
        pinnedItemIDs = []
        trailerReturnItemID = nil
        retainedMisses = [:]
        candidatePool = .empty
        sourceEligibility = .unrestricted
        supportingSourceIndex.reset()
        externalRefreshRevision &+= 1
        identityIndexRevision = 0
        requestStatusContext = nil
        scopeRevision &+= 1
    }

    /// Collapse earlier intents for the same target before replaying them over provider data.
    func registerWatchMutation(_ mutation: MediaItemMutation) {
        let key = Self.targetKey(for: mutation)
        watchMutations.removeAll { Self.targetKey(for: $0) == key }
        watchMutations.append(mutation)
        if watchMutations.count > Self.maxSessionWatchMutations {
            watchMutations.removeFirst(watchMutations.count - Self.maxSessionWatchMutations)
        }
    }

    private static func targetKey(for mutation: MediaItemMutation) -> String {
        let scoped = mutation.scopedItemIDs.sorted().joined(separator: ",")
        let bare = mutation.itemIDs.sorted().joined(separator: ",")
        return "\(scoped)|\(bare)"
    }
}

@MainActor
@Observable
final class HomeHeroRecedeModel {
    static let animationDuration: TimeInterval = 0.9
    var isReceded = false
}

/// Only an unseeded public feed can run ahead of live history.
struct HomeDiscoveryPreload: Equatable {
    let sources: [HeroDiscoverySource]
    let locale: Locale

    init?(settings: HeroSettings, pending: Set<HomeRowKind>, locale: Locale) {
        guard settings.allowsDiscovery, settings.requiresDiscoveryVerification,
              settings.sources.first == .featured, settings.hideWatched,
              settings.isEnabled(.continueWatching), pending.contains(.continueWatching),
              !settings.usesDiscoveryWatchlistSeeds else { return nil }
        sources = settings.discoverySources
        self.locale = locale
    }

    @MainActor
    func prepare(in runtime: HomeHeroRuntimeState, provider: HeroDiscoveryContentProviding) async {
        guard !Task.isCancelled, runtime.items.isEmpty, runtime.cachedItems.isEmpty else { return }
        var request = HeroDiscoveryRequest(
            limit: HeroFreshnessSnapshot.rawDiscoveryLimit,
            language: Locale.canonicalLanguageIdentifier(from: locale.identifier),
            region: locale.region?.identifier ?? "US"
        )
        request.pass = .publicPreload
        _ = await provider(request, sources)
    }
}

struct HeroRecomputeKey: Equatable {
    let continueWatching: [HeroCandidateSignature]
    let watchlist: [HeroCandidateSignature]
    let recentlyAdded: [HeroCandidateSignature]
    let randomLibraries: [HeroRandomLibrary]
    let collectionLibraries: [AggregatedLibrary]
    let sources: [HeroSourceKind]
    let maxItems: Int
    let hideWatched: Bool
    let configuration: HeroConfigurationKey
    let externalRefreshRevision: Int
    let identityIndexRevision: Int
    let requestContextID: String
    private(set) var freshnessRevision: Int
    let watchlistMembershipRevision: Int
    let disabledLibraryKeys: Set<String>
    let discoverySeeds: [HeroDiscoveryRequest.SeedIdentity]
    let awaitingLiveHome: Bool
    let availableOpener: HeroSourceKind?
    private(set) var openingSource: HeroSourceKind?

    func withFreshness(_ revision: Int) -> Self {
        var key = self
        key.freshnessRevision = sources.isEmpty ? 0 : revision
        return key
    }

    func openingKey(for source: HeroSourceKind) -> Self {
        var key = self
        key.openingSource = source
        return key
    }

    init(
        content: HomeViewModel.Content,
        settings: HeroSettings?,
        randomLibraries: [HeroRandomLibrary],
        externalRefreshRevision: Int = 0,
        identityIndexRevision: Int = 0,
        requestContextID: String = "",
        freshnessRevision: Int = 0,
        watchlistMembershipRevision: Int = 0,
        disabledLibraryKeys: Set<String> = [],
        discoveryUsesWatchlist: Bool = false,
        awaitingLiveHome: Bool = false,
        pendingHeroFeeds: Set<HomeRowKind> = [],
        language: String = "en"
    ) {
        let activeSources = settings?.isActive == true ? settings?.sources ?? [] : []
        self.availableOpener = settings.flatMap {
            HomeHeroLaunchPolicy.openingSource(for: $0, content: content, pending: pendingHeroFeeds,
                                               supportsDiscoveryOpener: discoveryUsesWatchlist)
        }
        self.sources = activeSources
        self.maxItems = activeSources.isEmpty ? 0 : settings?.maxItems ?? 0
        self.hideWatched = activeSources.isEmpty ? false : settings?.hideWatched ?? false
        self.configuration = HeroConfigurationKey(settings: settings, language: language)
        let includeSourceIDs = settings?.hideWatched == true
        self.continueWatching = activeSources.contains(.continueWatching)
            ? content.continueWatching.map {
                HeroCandidateSignature($0, includeSourceIDs: includeSourceIDs)
            }
            : []
        self.watchlist = activeSources.contains(.watchlist)
            ? content.watchlist.map {
                HeroCandidateSignature($0, includeSourceIDs: includeSourceIDs)
            }
            : []
        self.recentlyAdded = activeSources.contains(.recentlyAdded)
            ? content.latest.map {
                HeroCandidateSignature($0, includeSourceIDs: includeSourceIDs)
            }
            : []
        self.randomLibraries = activeSources.contains(.randomFromLibrary)
            ? randomLibraries
            : []
        self.collectionLibraries = activeSources.contains(.collection)
            ? content.libraries.filter { library in
                settings?.collections.contains { collection in
                    library.accountID == collection.accountID
                        && (collection.libraryID == nil || library.library.id == collection.libraryID)
                } == true
            } : []
        self.externalRefreshRevision = settings?.requiresExternalWatchHistory == true
            ? externalRefreshRevision : 0
        self.identityIndexRevision = settings?.requiresDiscoveryVerification == true
            ? identityIndexRevision : 0
        self.requestContextID = settings?.requiresDiscoveryVerification == true ? requestContextID : ""
        self.freshnessRevision = activeSources.isEmpty ? 0 : freshnessRevision
        self.watchlistMembershipRevision = activeSources.contains(.watchlist) ? watchlistMembershipRevision : 0
        self.disabledLibraryKeys = activeSources.isEmpty ? [] : disabledLibraryKeys
        discoverySeeds = discoveryUsesWatchlist && settings?.usesDiscoveryWatchlistSeeds == true
            ? HeroDiscoveryRequest(seeds: content.watchlist).seedIdentities : []
        self.awaitingLiveHome = activeSources == [.featured]
            ? false
            : awaitingLiveHome
    }

    // An unrelated shelf finishing must not cancel work on the opening slide.
    struct DiscoveryOpening: Equatable {
        let configuration: HeroConfigurationKey
        let disabledLibraryKeys: Set<String>
        let seeds: [HeroDiscoveryRequest.SeedIdentity]
        let identityIndexRevision: Int
        let externalRefreshRevision: Int
        let requestContextID: String
    }

    var discoveryOpening: DiscoveryOpening? {
        guard availableOpener == .featured else { return nil }
        return DiscoveryOpening(configuration: configuration, disabledLibraryKeys: disabledLibraryKeys,
                                seeds: discoverySeeds, identityIndexRevision: identityIndexRevision,
                                externalRefreshRevision: externalRefreshRevision, requestContextID: requestContextID)
    }

    func matchesIgnoringExternalRefresh(_ other: HeroRecomputeKey) -> Bool {
        continueWatching == other.continueWatching
            && watchlist == other.watchlist
            && recentlyAdded == other.recentlyAdded
            && randomLibraries == other.randomLibraries
            && collectionLibraries == other.collectionLibraries
            && sources == other.sources
            && maxItems == other.maxItems
            && hideWatched == other.hideWatched
            && configuration == other.configuration
            && identityIndexRevision == other.identityIndexRevision
            && requestContextID == other.requestContextID
            && freshnessRevision == other.freshnessRevision
            && watchlistMembershipRevision == other.watchlistMembershipRevision
            && disabledLibraryKeys == other.disabledLibraryKeys
            && discoverySeeds == other.discoverySeeds
            && awaitingLiveHome == other.awaitingLiveHome
            && availableOpener == other.availableOpener
            && openingSource == other.openingSource
    }

    func matchesConfiguration(_ other: HeroRecomputeKey) -> Bool {
        configuration == other.configuration && disabledLibraryKeys == other.disabledLibraryKeys
    }

    struct Lineup: Equatable {
        let configuration: HeroConfigurationKey
        let disabledLibraryKeys: Set<String>
        let opener: HeroSourceKind?
        let candidates: [HeroCandidateSignature]
        let watchlistMembershipRevision: Int

        func canRetain(for key: HeroRecomputeKey) -> Bool {
            if let opener, opener != key.availableOpener { return false }
            if opener == .continueWatching {
                return configuration == key.configuration && disabledLibraryKeys == key.disabledLibraryKeys
                    && key.continueWatching.starts(with: candidates)
            }
            return self == key.lineup(for: opener)
        }
    }

    var lineup: Lineup { lineup(for: openingSource) }

    private func lineup(for opener: HeroSourceKind?) -> Lineup {
        let candidates: [HeroCandidateSignature] = switch opener {
        case .continueWatching: continueWatching
        case .recentlyAdded: recentlyAdded
        case .watchlist: watchlist
        case .featured, .randomFromLibrary, .collection, nil: []
        }
        return Lineup(
            configuration: configuration, disabledLibraryKeys: disabledLibraryKeys,
            opener: opener, candidates: candidates,
            watchlistMembershipRevision: opener == .watchlist ? watchlistMembershipRevision : 0
        )
    }

    func canRetainLineup(for other: HeroRecomputeKey) -> Bool {
        lineup.canRetain(for: other)
    }
}

struct HeroCandidateSignature: Equatable {
    let accountID: String?
    let id: String
    let isPlayed: Bool
    let hasBeenPlayed: Bool
    let resumePosition: TimeInterval?
    let playedPercentage: Double?
    let sourceIDs: [String]

    init(_ item: MediaItem, includeSourceIDs: Bool = true) {
        accountID = item.sourceAccountID
        id = item.id
        isPlayed = item.isPlayed
        hasBeenPlayed = item.hasBeenPlayed
        resumePosition = item.resumePosition
        playedPercentage = item.playedPercentage
        sourceIDs = includeSourceIDs ? item.sources.map(\.id).sorted() : []
    }
}

/// SwiftUI can restart an unchanged task on reappearance.
enum HeroRecomputePolicy {
    static func shouldRun(
        key: HeroRecomputeKey,
        completedKey: HeroRecomputeKey?
    ) -> Bool {
        completedKey != key
    }
}

enum HomeHeroDisplayResolver {
    @MainActor
    static func resolve(
        runtime: HomeHeroRuntimeState,
        key: HeroRecomputeKey,
        settings: HeroSettings?,
        continueWatching: [MediaItem],
        watchlist: [MediaItem],
        recentlyAdded: [MediaItem] = [],
        curator: HeroCurator,
        sourceEligibility: HeroSourceEligibility = .unrestricted
    ) -> [MediaItem] {
        let watchMutations = runtime.durableWatchMutations + runtime.watchMutations
        let canReuseLoadedItems = runtime.completedLineup?.canRetain(for: key) == true
            && !runtime.items.isEmpty
        if canReuseLoadedItems {
            let reconciled = curator.reconcile(
                runtime.items,
                settings: settings,
                watchMutations: watchMutations,
                preservesLineup: settings?.style == .followsFocus,
                sourceEligibility: sourceEligibility
            )
            if !reconciled.isEmpty { return reconciled }
        }
        guard let settings,
              runtime.cachedKey == key.configuration,
              runtime.cachedDisabledLibraryKeys == key.disabledLibraryKeys,
              !runtime.cachedItems.isEmpty else {
            return []
        }
        return curator.reconcile(
            runtime.cachedItems,
            settings: settings,
            watchMutations: watchMutations,
            preservesLineup: settings.style == .followsFocus,
            sourceEligibility: sourceEligibility
        )
    }
}
#endif

import Foundation
import CoreModels
import CoreNetworking

public typealias HeroArtworkProviding = @Sendable (MediaItem) async -> URL?
public typealias HeroFeaturedStatusProviding = @Sendable ([MediaItem]) async -> [MediaItem]

public enum HeroArtworkProvider {
    public static let none: HeroArtworkProviding = { _ in nil }
}

/// Admit a slide only if its ordered artwork candidates can supply a usable full-bleed image.
public typealias HeroArtworkValidating = @Sendable ([URL]) async -> Bool

public enum HeroArtworkValidator {
    /// Presence checks only for candidate URLs. The app injects image validation to reject
    /// broken artwork.
    public static let presence: HeroArtworkValidating = { !$0.isEmpty }
}

public struct HeroCurationResult: Sendable, Equatable {
    public var items: [MediaItem]
    public var featuredItems: [MediaItem]
    /// Excluding Continue Watching is not enough. Recheck the final snapshot after enrichment
    /// adds other servers' resume positions.
    public var durableItems: [MediaItem]
    public var candidatePool: HeroFreshnessCandidatePool
    public var collectionState: LoadState<[MediaItem]>
    fileprivate var preparedOpening: [MediaItem]?

    public init(
        items: [MediaItem],
        featuredItems: [MediaItem],
        durableItems: [MediaItem] = [],
        candidatePool: HeroFreshnessCandidatePool = .empty,
        collectionState: LoadState<[MediaItem]> = .idle
    ) {
        self.items = items
        self.featuredItems = featuredItems
        self.durableItems = durableItems
        self.candidatePool = candidatePool
        self.collectionState = collectionState
    }

    public static let empty = HeroCurationResult(
        items: [],
        featuredItems: [],
        durableItems: []
    )
}

public struct HeroCurator: Sendable {
    private let strategy: HeroRankingStrategy

    public init(strategy: HeroRankingStrategy = InterleaveHeroStrategy()) {
        self.strategy = strategy
    }

    /// Reuse aggregated Home rows and fetch enabled asynchronous sources concurrently so a slow
    /// feed cannot serialize the others.
    public func curate(
        settings: HeroSettings,
        continueWatching: [MediaItem],
        watchlist: [MediaItem],
        recentlyAdded: [MediaItem] = [],
        randomLibraries: [HeroRandomLibrary] = [],
        watchMutations: [MediaItemMutation] = [],
        freshness: HeroFreshnessSnapshot = .disabled,
        sourceEligibility: HeroSourceEligibility = .unrestricted,
        featuredProvider: FeaturedContentProviding = HeroFeaturedProvider.none,
        randomProvider: RandomLibraryContentProviding = HeroRandomProvider.none,
        collectionProvider: HeroCollectionContentProviding = HeroCollectionProvider.none,
        artworkProvider: @escaping HeroArtworkProviding = HeroArtworkProvider.none,
        artworkValidator: @escaping HeroArtworkValidating = HeroArtworkValidator.presence
    ) async -> [MediaItem] {
        await curateResult(
            settings: settings,
            continueWatching: continueWatching,
            watchlist: watchlist,
            recentlyAdded: recentlyAdded,
            randomLibraries: randomLibraries,
            watchMutations: watchMutations,
            freshness: freshness,
            sourceEligibility: sourceEligibility,
            featuredProvider: featuredProvider,
            randomProvider: randomProvider,
            collectionProvider: collectionProvider,
            artworkProvider: artworkProvider,
            artworkValidator: artworkValidator
        ).items
    }

    public func curateResult(
        settings: HeroSettings,
        continueWatching: [MediaItem],
        watchlist: [MediaItem],
        recentlyAdded: [MediaItem] = [],
        randomLibraries: [HeroRandomLibrary] = [],
        watchMutations: [MediaItemMutation] = [],
        freshness: HeroFreshnessSnapshot = .disabled,
        preparesCandidatePool: Bool = true,
        prepareOpening: (@Sendable ([MediaItem]) async -> [MediaItem])? = nil,
        sourceEligibility: HeroSourceEligibility = .unrestricted,
        featuredProvider: FeaturedContentProviding = HeroFeaturedProvider.none,
        randomProvider: RandomLibraryContentProviding = HeroRandomProvider.none,
        collectionProvider: HeroCollectionContentProviding = HeroCollectionProvider.none,
        artworkProvider: @escaping HeroArtworkProviding = HeroArtworkProvider.none,
        artworkValidator: @escaping HeroArtworkValidating = HeroArtworkValidator.presence
    ) async -> HeroCurationResult {
        guard settings.isActive else { return .empty }
        let limit = settings.maxItems
        let discoveryLimit = freshness.isEnabled
            ? HeroFreshnessSnapshot.rawDiscoveryLimit : limit

        async let featuredItems: [MediaItem] = HomeRecommendationScope.$isPreparingHero.withValue(true) {
            settings.allowsDiscovery && settings.isEnabled(.featured) ? await featuredProvider(discoveryLimit) : []
        }
        async let randomItems: [MediaItem] = HomeRecommendationScope.$isPreparingHero.withValue(true) {
            settings.isEnabled(.randomFromLibrary) ? await randomProvider(randomLibraries, discoveryLimit) : []
        }
        async let collectionResult = Self.loadCollection(
            settings: settings, limit: discoveryLimit, provider: collectionProvider
        )

        let fetchedFeatured = await featuredItems
        let fetchedRandom = await randomItems
        let collectionState = await collectionResult
        let featured = freshness.isEnabled
            ? Array(fetchedFeatured.prefix(discoveryLimit)) : fetchedFeatured
        let random = freshness.isEnabled
            ? Array(fetchedRandom.prefix(discoveryLimit)) : fetchedRandom

        // Exclude watched titles before spending network or cache work on their backdrops.
        let perSource: [[MediaItem]] = settings.sources.map { source in
            switch source {
            case .featured: return settings.allowsDiscovery ? featured : []
            case .continueWatching: return continueWatching
            case .recentlyAdded: return recentlyAdded
            case .randomFromLibrary: return random
            case .watchlist: return watchlist
            case .collection: return collectionState.value ?? []
            }
        }.enumerated().map { index, items in
            let filtered = HeroWatchEligibility.filter(
                items.filter { sourceEligibility.allows($0, from: settings.sources[index]) },
                settings: settings,
                mutations: watchMutations,
                combinesDuplicateWatchState: settings.sources[index] == .collection
            )
            let ranked = freshness.ranked(filtered, source: settings.sources[index], settings: settings)
            if settings.sources[index] == .collection {
                return HeroDedupe.groups(ranked).prefix(discoveryLimit).flatMap { $0 }
            }
            return ranked
        }

        func resolveArtwork() async -> [[MediaItem]] {
            await HeroArtworkEligibility.resolve(
                perSource,
                limitPerSource: limit,
                limitsPerSource: settings.sources.map {
                    preparesCandidatePool && freshness.ranksDiscovery($0, settings: settings)
                        ? HeroFreshnessSnapshot.candidateLimit(for: limit) : limit
                },
                groupAlternatesForSources: Set(settings.sources.indices.filter { settings.sources[$0] == .collection }),
                artworkProvider: artworkProvider,
                validate: artworkValidator
            )
        }
        let eligible: [[MediaItem]]
        var preparedOpening: [MediaItem]?
        if !preparesCandidatePool, limit == 1, settings.sources == [.featured],
           let prepareOpening, let first = perSource.first?.first,
           HeroArtworkEligibility.hasDirectHeroArtwork(first) {
            // Speculate only on the first watch-eligible title. If its art fails,
            // enrich the actual winner instead.
            async let metadata = prepareOpening([first])
            eligible = await resolveArtwork()
            if eligible.first?.first == first { preparedOpening = await metadata }
        } else {
            eligible = await resolveArtwork()
        }
        let featuredBuckets = zip(settings.sources, eligible).compactMap {
            $0.0 == .featured ? $0.1 : nil
        }
        let items = strategy.compose(eligible, limit: limit)
        let continueWatchingIDs = Set(
            zip(settings.sources, eligible)
                .filter { $0.0 == .continueWatching }
                .flatMap { $0.1 }
                .map(\.id)
        )
        var result = HeroCurationResult(
            items: items,
            featuredItems: strategy.compose(featuredBuckets, limit: limit),
            durableItems: HeroDurableSnapshot.filter(
                items.filter { !continueWatchingIDs.contains($0.id) }
            ),
            candidatePool: HeroFreshnessCandidatePool(buckets: zip(settings.sources, eligible).map {
                HeroFreshnessCandidatePool.Bucket(source: $0.0, items: $0.1)
            }),
            collectionState: collectionState
        )
        if let preparedOpening, items == eligible.first { result.preparedOpening = preparedOpening }
        return result
    }

    private static func loadCollection(
        settings: HeroSettings, limit: Int, provider: HeroCollectionContentProviding
    ) async -> LoadState<[MediaItem]> {
        guard settings.isEnabled(.collection), !settings.collections.isEmpty else { return .empty }
        do {
            var buckets: [[MediaItem]] = []
            var hasMembers = false
            for collection in HeroCollectionSelection.normalized(settings.collections) {
                try Task.checkCancellation()
                let page = try await HomeRecommendationScope.$isPreparingHero.withValue(true) {
                    try await provider(collection, min(limit, HeroFreshnessSnapshot.rawDiscoveryLimit))
                }
                try Task.checkCancellation()
                hasMembers = hasMembers || page.totalCount > 0
                buckets.append(page.items.filter { $0.kind == .movie || $0.kind == .series })
            }
            // Retain alternate copies until both watch evidence and usable artwork have
            // been considered.
            let items = (0..<(buckets.map(\.count).max() ?? 0)).flatMap { offset in
                buckets.compactMap { offset < $0.count ? $0[offset] : nil }
            }
            return hasMembers ? .loaded(items) : .empty
        } catch is CancellationError {
            return .idle
        } catch {
            guard !Task.isCancelled, (error as? AppError) != .cancelled else { return .idle }
            PlozzLog.app.error("Hero collection could not be loaded")
            return .failed((error as? AppError) ?? .unknown(""))
        }
    }

    /// Seed synchronously from loaded rows and optional saved Featured items. Random and
    /// collection candidates require an asynchronous refresh.
    public func curateSync(
        settings: HeroSettings,
        featured: [MediaItem] = [],
        continueWatching: [MediaItem],
        watchlist: [MediaItem],
        recentlyAdded: [MediaItem] = [],
        watchMutations: [MediaItemMutation] = [],
        freshness: HeroFreshnessSnapshot = .disabled,
        sourceEligibility: HeroSourceEligibility = .unrestricted
    ) -> [MediaItem] {
        guard settings.isActive else { return [] }
        let perSource: [[MediaItem]] = settings.sources.map { source in
            switch source {
            case .featured: return settings.allowsDiscovery ? featured : []
            case .randomFromLibrary, .collection: return []
            case .continueWatching: return continueWatching
            case .recentlyAdded: return recentlyAdded
            case .watchlist: return watchlist
            }

        }.enumerated().map { index, items in
            let filtered = HeroWatchEligibility.filter(
                items.filter { sourceEligibility.allows($0, from: settings.sources[index]) },
                settings: settings,
                mutations: watchMutations
            )
            return freshness.ranked(filtered, source: settings.sources[index], settings: settings)
        }

        return strategy.compose(
            HeroArtworkEligibility.filterDirect(perSource),
            limit: settings.maxItems
        )
    }

    public func reconcile(
        _ items: [MediaItem],
        settings: HeroSettings?,
        watchMutations: [MediaItemMutation],
        preservesLineup: Bool = false,
        sourceEligibility: HeroSourceEligibility = .unrestricted,
        verifiedWatchItems: [MediaItem] = []
    ) -> [MediaItem] {
        guard var settings, settings.isActive else { return [] }
        if preservesLineup { settings.hideWatched = false }
        let eligible = sourceEligibility.filtering(items)
        guard settings.hideWatched, !verifiedWatchItems.isEmpty else {
            return HeroWatchEligibility.filter(eligible, settings: settings, mutations: watchMutations)
        }
        let watchedRoots = verifiedWatchItems.filter {
            $0.locallyValidatedPlayableSource && $0.hasBeenPlayed
                && ($0.kind == .movie || $0.kind == .series)
        }.map { (item: $0, tokens: HeroDedupe.tokens(for: $0).filter { !$0.hasPrefix("title:") }) }
        let items = eligible.map { original in
            var item = original
            let tokens = HeroDedupe.tokens(for: item)
            if watchedRoots.contains(where: {
                !tokens.isDisjoint(with: $0.tokens)
                    && !HeroDiscoveryIdentityVerification.hasConflictingStrongIdentity(item, $0.item)
            }) {
                // Apply watch exclusions across episode and series presentations
                // without changing the pinned slide's playback route.
                item.hasBeenPlayed = true
            }
            return item
        }
        return HeroWatchEligibility.filter(
            items,
            settings: settings,
            mutations: watchMutations
        )
    }

    public func deduplicating(_ items: [MediaItem]) -> [MediaItem] {
        HeroDedupe.groups(items).map { group in
            var merged = MediaItemMerger.mergeGroup(group)
            for donor in group {
                merged.fillingMissingPresentation(from: donor)
            }
            return merged
        }
    }

    /// Enrichment can reveal duplicate titles. Fill vacancies from the validated pool before
    /// publishing.
    public func enrichingLineup(
        _ result: HeroCurationResult,
        enrich: ([MediaItem]) async -> [MediaItem]
    ) async -> [MediaItem] {
        let limit = result.items.count
        guard limit > 0 else { return [] }
        if let prepared = result.preparedOpening { return prepared }
        var enriched = await enrich(result.items)
        var vacancy = limit - deduplicating(enriched).count
        guard vacancy > 0, !Task.isCancelled else { return enriched }
        let buckets = result.candidatePool.buckets.map(\.items)
        let alternatives = strategy.compose(buckets, limit: buckets.reduce(0) { $0 + $1.count })
        var tried = Set(result.items.flatMap(HeroDedupe.tokens))
        var index = alternatives.startIndex
        while vacancy > 0, index < alternatives.endIndex, !Task.isCancelled {
            for item in enriched { tried.formUnion(HeroDedupe.tokens(for: item)) }
            var next: [MediaItem] = []
            while next.count < vacancy, index < alternatives.endIndex {
                let candidate = alternatives[index]
                index += 1
                let tokens = HeroDedupe.tokens(for: candidate)
                guard tokens.isDisjoint(with: tried) else { continue }
                tried.formUnion(tokens)
                next.append(candidate)
            }
            guard !next.isEmpty else { break }
            enriched += await enrich(next)
            vacancy = limit - deduplicating(enriched).count
        }
        return enriched
    }

    private enum HeroWatchEligibility {
        static func filter(
            _ items: [MediaItem],
            settings: HeroSettings,
            mutations: [MediaItemMutation],
            combinesDuplicateWatchState: Bool = false
        ) -> [MediaItem] {
            // Apply mutations in one pass to avoid reallocating the row for each
            // pending change during view updates.
            let permitted = settings.allowsDiscovery ? items : items.filter { $0.discoverySources.isEmpty }
            let reconciled = mutations.isEmpty ? permitted : permitted.map { item in
                mutations.reduce(item) { current, mutation in mutation.applied(to: current) }
            }

            if combinesDuplicateWatchState {
                return HeroDedupe.groups(reconciled).flatMap { copies -> [MediaItem] in
                    let hasBeenPlayed = copies.contains(where: \.hasBeenPlayed)
                    guard !settings.hideWatched || !hasBeenPlayed else { return [] }
                    return copies
                }
            }
            guard settings.hideWatched else { return reconciled }
            return reconciled.filter { item in
                switch item.kind {
                case .movie, .series, .episode:
                    return !item.hasBeenPlayed
                default:
                    return true
                }
            }
        }
    }
}


/// A poster alone cannot fill the hero. Episodes may use their series backdrop.
enum HeroArtworkEligibility {
    /// Bound concurrent checks per source so validation does not crowd the visible backdrop out
    /// of the shared image loader.
    static let maxConcurrentValidations = 4

    static func filterDirect(_ perSource: [[MediaItem]]) -> [[MediaItem]] {
        perSource.map { items in
            items.filter(hasDirectHeroArtwork)
        }
    }

    static func resolve(
        _ perSource: [[MediaItem]],
        limitPerSource: Int,
        limitsPerSource: [Int]? = nil,
        groupAlternatesForSources: Set<Int> = [],
        artworkProvider: @escaping HeroArtworkProviding,
        validate: @escaping HeroArtworkValidating = HeroArtworkValidator.presence
    ) async -> [[MediaItem]] {
        guard limitPerSource > 0 else {
            return Array(repeating: [], count: perSource.count)
        }
        return await withTaskGroup(of: (Int, [MediaItem]).self) { group in
            for (sourceIndex, items) in perSource.enumerated() {
                group.addTask {
                    let eligible = await eligible(
                        in: groupAlternatesForSources.contains(sourceIndex)
                            ? HeroDedupe.groups(items) : items.map { [$0] },
                        limitPerSource: limitsPerSource?[sourceIndex] ?? limitPerSource,
                        artworkProvider: artworkProvider,
                        validate: validate
                    )
                    return (sourceIndex, eligible)
                }
            }

            var resolved = Array(repeating: [MediaItem](), count: perSource.count)
            for await (sourceIndex, items) in group {
                resolved[sourceIndex] = items
            }
            return resolved
        }
    }

    /// Validate concurrently but consume in source order. Only accepted titles count toward
    /// deduplication and the cap.
    private static func eligible(
        in groups: [[MediaItem]],
        limitPerSource: Int,
        artworkProvider: @escaping HeroArtworkProviding,
        validate: @escaping HeroArtworkValidating
    ) async -> [MediaItem] {
        guard !groups.isEmpty else { return [] }

        @Sendable func determine(_ index: Int) async -> (Int, MediaItem?) {
            for var candidate in groups[index] {
                guard !Task.isCancelled else { return (index, nil) }
                var usable = await validate(heroArtworkURLs(for: candidate))
                if !usable, let resolvedURL = await HomeRecommendationScope.$isPreparingHero.withValue(true, operation: {
                    await artworkProvider(candidate)
                }) {
                    candidate.heroBackdropURL = resolvedURL
                    usable = await validate(heroArtworkURLs(for: candidate))
                }
                if usable {
                    if groups[index].count > 1 {
                        let evidence = MediaItemMerger.mergeGroup(groups[index])
                        candidate.providerIDs = evidence.providerIDs
                        let primaryID = candidate.sourceAccountID.map { "\($0):\(candidate.id)" }
                        candidate.sources = evidence.sources.filter { $0.id == primaryID }
                            + evidence.sources.filter { $0.id != primaryID }
                        candidate.additionalSourceAccountIDs = Set(candidate.sources.map(\.accountID))
                            .filter { $0 != candidate.sourceAccountID }.sorted()
                        candidate.hasBeenPlayed = evidence.hasBeenPlayed
                        candidate.isMergedTitle = true
                        candidate.editionOpeningSource = nil
                    }
                    return (index, candidate)
                }
            }
            return (index, nil)
        }

        var eligible: [MediaItem] = []
        eligible.reserveCapacity(min(groups.count, limitPerSource))
        var accepted = Set<String>()

        var index = 0
        while index < groups.count, eligible.count < limitPerSource, !Task.isCancelled {
            // Do not make a single opening slide wait for a full window of checks.
            // Resume look-ahead if its art fails.
            let window = limitPerSource == 1 && index == 0 ? 1 : maxConcurrentValidations
            let end = min(index + window, groups.count)
            let chunk = await withTaskGroup(
                of: (Int, MediaItem?).self,
                returning: [(Int, MediaItem?)].self
            ) { group in
                for candidateIndex in index..<end {
                    group.addTask { await determine(candidateIndex) }
                }
                var results: [(Int, MediaItem?)] = []
                for await result in group { results.append(result) }
                return results.sorted { $0.0 < $1.0 }
            }

            for (groupIndex, candidate) in chunk {
                guard let candidate else { continue }
                let tokens = HeroDedupe.tokens(for: candidate)
                guard !tokens.contains(where: accepted.contains) else { continue }
                for copy in groups[groupIndex] {
                    accepted.formUnion(HeroDedupe.tokens(for: copy))
                }
                eligible.append(candidate)
                if eligible.count == limitPerSource { break }
            }
            index = end
        }
        return eligible
    }

    private static func heroArtworkURLs(for item: MediaItem) -> [URL] {
        [item.heroBackdropURL, item.backdropURL, item.fallbackArtworkURL].compactMap { $0 }
    }

    fileprivate static func hasDirectHeroArtwork(_ item: MediaItem) -> Bool {
        item.heroBackdropURL != nil ||
            item.backdropURL != nil ||
            item.fallbackArtworkURL != nil
    }
}

public protocol HeroRankingStrategy: Sendable {
    func compose(_ perSource: [[MediaItem]], limit: Int) -> [MediaItem]
}

/// Interleave sources round-robin so each can appear near the front before the lineup is capped.
public struct InterleaveHeroStrategy: HeroRankingStrategy {
    public init() {}

    public func compose(_ perSource: [[MediaItem]], limit: Int) -> [MediaItem] {
        guard limit > 0 else { return [] }
        var result: [MediaItem] = []
        var seen = Set<String>()
        let maxLen = perSource.map(\.count).max() ?? 0
        for offset in 0..<maxLen {
            for source in perSource where offset < source.count {
                let item = source[offset]
                let tokens = HeroDedupe.tokens(for: item)
                if tokens.contains(where: seen.contains) { continue }
                seen.formUnion(tokens)
                result.append(item)
                if result.count == limit { return result }
            }
        }
        return result
    }
}

package enum HeroDedupe {
    static func groups(_ items: [MediaItem]) -> [[MediaItem]] {
        var groups: [(tokens: Set<String>, items: [MediaItem])] = []
        for item in items {
            let tokens = tokens(for: item)
            let matches = groups.indices.filter {
                !tokens.isDisjoint(with: groups[$0].tokens)
            }
            guard let destination = matches.first else {
                groups.append((tokens, [item]))
                continue
            }
            var mergedTokens = tokens
            var mergedItems: [MediaItem] = []
            for index in matches {
                mergedTokens.formUnion(groups[index].tokens)
                mergedItems.append(contentsOf: groups[index].items)
            }
            mergedItems.append(item)
            for index in matches.dropFirst().reversed() {
                groups.remove(at: index)
            }
            groups[destination] = (mergedTokens, mergedItems)
        }
        return groups.map(\.items)
    }

    /// Any overlapping identity can match. Scope server item IDs by account because servers can
    /// reuse them.
    package static func tokens(for item: MediaItem) -> Set<String> {
        // A series and its seasons and episodes share one slide. A same-named movie must
        // remain distinct.
        let scope = showScope(for: item)
        let accountScope = item.sourceAccountID ?? "unscoped"
        var tokens: Set<String> = ["id:\(scope):\(accountScope):\(item.id)"]
        for source in item.sources where showScope(for: source.kind ?? item.kind) == scope {
            tokens.insert("id:\(scope):\(source.accountID):\(source.itemID)")
        }
        for identity in MediaItemIdentity.identities(for: item) {
            switch identity {
            case let .external(source, value):
                tokens.insert("ext:\(scope):\(source):\(value)")
            case let .title(normalizedTitle, year, kind):
                tokens.insert("title:\(normalizedTitle):\(year.map(String.init) ?? "?"):\(showScope(for: kind))")
            case let .sameItemID(value):
                tokens.insert("id:\(scope):\(value)")
            }
        }
        // Include parent identity because a resumable episode's own external IDs may not
        // match the series on Watchlist.
        if item.kind == .season || item.kind == .episode {
            if let seriesID = item.seriesID?.nonEmptyToken {
                tokens.insert("id:\(seriesScope):\(accountScope):\(seriesID)")
                tokens.insert("id:\(seriesScope):\(seriesID)")
            }
            if let showTitle = item.parentTitle?.nonEmptyToken {
                tokens.insert("title:\(MediaItemIdentity.normalizedTitle(showTitle)):?:\(seriesScope)")
            }
        }
        return tokens
    }

    private static func showScope(for kind: MediaItemKind) -> String {
        switch kind {
        case .series, .season, .episode: return seriesScope
        default: return kind.rawValue
        }
    }

    private static func showScope(for item: MediaItem) -> String {
        showScope(for: item.kind)
    }

    private static let seriesScope = "show"
}

private extension String {
    var nonEmptyToken: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

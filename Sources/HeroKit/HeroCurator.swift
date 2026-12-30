import Foundation
import CoreModels
import CoreNetworking

public typealias HeroArtworkProviding = @Sendable (MediaItem) async -> URL?
public typealias HeroFeaturedStatusProviding = @Sendable ([MediaItem]) async -> [MediaItem]

public enum HeroArtworkProvider {
    public static let none: HeroArtworkProviding = { _ in nil }
}

/// Confirms a candidate's ordered hero artwork URLs can actually produce a usable
/// full-bleed image before the curator admits its slide. The hero is built
/// entirely around full-screen artwork, so a title whose only "art" is a broken or
/// missing URL must be dropped rather than shown over the bare app background.
public typealias HeroArtworkValidating = @Sendable ([URL]) async -> Bool

public enum HeroArtworkValidator {
    /// Presence-only eligibility: any candidate URL counts. This preserves the
    /// pure curator's original behavior (and keeps tests deterministic); the app
    /// injects a real image-load check so unrenderable art is filtered out.
    public static let presence: HeroArtworkValidating = { !$0.isEmpty }
}

public struct HeroCurationResult: Sendable, Equatable {
    public var items: [MediaItem]
    public var featuredItems: [MediaItem]
    /// The curated set with the volatile Continue Watching slides removed, in the
    /// order they were composed.
    ///
    /// This is the candidate for a launch snapshot; ``HeroDurableSnapshot`` states
    /// the rule and must be applied again to the FINAL payload, since a title
    /// gains per-server detail — including other servers' resume positions — on
    /// its way to being persisted.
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

/// Builds the ordered list of items the Home **hero** carousel rotates through,
/// mixing the user's enabled sources (Featured/Seerr, Continue Watching, Random,
/// Watchlist) per their per-profile ``HeroSettings``.
///
/// The *ranking/composition* step is deliberately isolated behind
/// ``HeroRankingStrategy`` so a future "smart"/personalized strategy is a
/// drop-in replacement — the curator's job is only to gather each source's
/// candidates (fetching the async ones concurrently) and hand them to a
/// strategy that interleaves + de-duplicates + caps them. Pure and testable: no
/// SwiftUI, no provider types beyond the injected closures.
public struct HeroCurator: Sendable {
    private let strategy: HeroRankingStrategy

    public init(strategy: HeroRankingStrategy = InterleaveHeroStrategy()) {
        self.strategy = strategy
    }

    /// Produces the ordered hero items.
    ///
    /// - `continueWatching` / `watchlist` / `recentlyAdded`: already-aggregated Home
    ///   content (active sources, cross-source merged) — passed in, not fetched.
    /// - `featuredProvider`: the Seerr seam — returns `[]` until Seerr exists.
    /// - `randomLibraries`: the already-loaded, settings-filtered library containers
    ///   available to the Random source.
    /// - `randomProvider`: random-from-library fetch across eligible sources.
    ///
    /// The featured and random sources are fetched **concurrently** (and only
    /// when their source is enabled) so an offline Seerr or a slow random query
    /// never serializes the other.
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

    /// Full curation plus the validated Featured bucket that is safe to persist
    /// across launches. Volatile library-backed sources—especially Continue
    /// Watching—are deliberately excluded from that snapshot.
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

        // Fetch the async sources up front (concurrently), guarded on being
        // enabled so we never pay for a source the user turned off.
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

        // Filter before artwork resolution so rejected watched titles never spend
        // router/cache/network work finding a full-bleed backdrop.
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
            // Only speculate on the first ranked, watch-eligible title. If the
            // artwork fails or changes, cancel and enrich the actual winner below.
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
        // Attribute by which bucket actually WON each slot, not by which buckets
        // contained the title. A show offered by both Continue Watching and the
        // watchlist collapses to one slide; if the watchlist's copy won it, that
        // copy is a title rather than a position and is safe to persist. The
        // resume check then catches the rest: any slide that claims a playback
        // position at all is excluded, whichever source supplied it.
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
            // Keep every copy until watch evidence and usable artwork have been
            // considered. Interleaving here must not discard alternate records.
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

    /// A **synchronous** seed built from already-loaded Home rows plus an optional
    /// persisted Featured bucket. Random has no row-backed synchronous candidates;
    /// its draw is owned by the caller's asynchronous refresh policy.
    ///
    /// Home renders this instantly the moment its content is available so the
    /// hero appears in the *same frame* as the rest of the page (no pop-in), then
    /// ``curate(settings:continueWatching:watchlist:featuredProvider:randomProvider:)``
    /// refines it with the async sources. When no async sources are enabled the
    /// seed already equals the final result, so nothing visibly changes.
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
            // Already aggregated for the Recently Added rail, so unlike Featured and
            // Random this source needs no fetch and can join the instant seed —
            // the hero shows it in the first frame rather than popping in later.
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

    /// Reapplies watch-state and authoritative source eligibility while a refresh
    /// is in flight. Other candidates retain their order and artwork.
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
                // Watch exclusions apply across series/episode presentation
                // changes without altering a pinned slide's playback routing.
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

    /// Final identity pass after provider detail hydration. Sparse list records can
    /// lack the external id that their full records later reveal; two candidates
    /// that were distinct during initial curation may therefore become the same
    /// title after enrichment.
    public func deduplicating(_ items: [MediaItem]) -> [MediaItem] {
        HeroDedupe.groups(items).map { group in
            var merged = MediaItemMerger.mergeGroup(group)
            for donor in group {
                merged.fillingMissingPresentation(from: donor)
            }
            return merged
        }
    }

    /// Two sparse records can become one title only after metadata arrives. Fill
    /// those vacancies from the already validated pool before publishing a lineup.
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
            // Apply every mutation to each item in a single pass. (A reduce that
            // `map`ped per mutation reallocated the whole array once per mutation;
            // this folds them in one allocation so a growing session overlay can't
            // inflate the cost of a reconcile that runs during view updates.)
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


/// Keeps poster-only or artwork-free items out of the full-bleed hero. Parent
/// backdrops remain eligible so episodes can use their series artwork.
enum HeroArtworkEligibility {
    /// How many candidate art checks overlap within a single source. The check is
    /// cache-first and only reaches the network for un-warmed art, so a small window
    /// hides that latency without flooding the shared image loader (which is also
    /// serving the visible slide's full-resolution backdrop).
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

    /// The usable, deduped, capped hero candidates for one source. Art checks run
    /// with a bounded look-ahead window, but results are reassembled in the source's
    /// original order — so dedup (only across *accepted* items) and the `limit` cap
    /// match a purely serial pass exactly; concurrency only hides the check latency.
    private static func eligible(
        in groups: [[MediaItem]],
        limitPerSource: Int,
        artworkProvider: @escaping HeroArtworkProviding,
        validate: @escaping HeroArtworkValidating
    ) async -> [MediaItem] {
        guard !groups.isEmpty else { return [] }

        // Try each copy's artwork before retiring the title. Keep the usable
        // copy's provider identity rather than grafting another server's URLs.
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

        // Walk the source in bounded, index-ordered chunks: each chunk's art checks
        // run concurrently, then are consumed in order so dedup (across accepted
        // items only) and the cap match a serial pass. Stopping at the first chunk
        // that fills the hero bounds the over-check to at most one window.
        var index = 0
        while index < groups.count, eligible.count < limitPerSource, !Task.isCancelled {
            // A single opening slide must not wait for the other previews in a
            // look-ahead window. Resume bounded look-ahead if the first art fails.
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

    /// The candidate's ordered hero backdrop URLs, mirroring the view's
    /// `primaryBackdropURLs`: server hero art, then wide backdrop, then the
    /// parent/fallback backdrop an episode borrows from its series.
    private static func heroArtworkURLs(for item: MediaItem) -> [URL] {
        [item.heroBackdropURL, item.backdropURL, item.fallbackArtworkURL].compactMap { $0 }
    }

    fileprivate static func hasDirectHeroArtwork(_ item: MediaItem) -> Bool {
        item.heroBackdropURL != nil ||
            item.backdropURL != nil ||
            item.fallbackArtworkURL != nil
    }
}

/// The composition/ranking step of hero curation. Swappable so a future
/// "smart"/personalized ordering can replace the default without touching the
/// curator or its call sites.
public protocol HeroRankingStrategy: Sendable {
    /// Composes the final ordered hero list from per-source candidate lists
    /// (already in the user's configured source order), de-duplicating across
    /// sources and capping at `limit`.
    func compose(_ perSource: [[MediaItem]], limit: Int) -> [MediaItem]
}

/// Default strategy: **round-robin interleave** across sources so every enabled
/// source gets fair, near-the-top representation (source 0's first item, then
/// source 1's first, …, then source 0's second, …), de-duplicated across
/// sources and capped at `limit`. When only one source has content (e.g. only
/// Seerr `.featured` is populated) the result is simply that source's items.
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

/// Cross-source de-duplication for the hero, reusing the app's one shared
/// identity definition (``MediaItemIdentity``) so the same title appearing in,
/// say, both Continue Watching and Watchlist collapses to a single hero slide.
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

    /// Identity tokens for `item`: its strong external / title identities plus a
    /// raw-id fallback (so items with no resolvable identity still de-dupe with
    /// an exact same-server twin). Two items are "the same" when any token
    /// overlaps.
    package static func tokens(for item: MediaItem) -> Set<String> {
        // Every token is scoped by kind so a film and a series of the same name stay
        // apart. A show's own parts must NOT be separated that way, though: the hero
        // shows one slide per *show*, and Continue Watching offers an episode where
        // Watchlist offers the series, so scoping by kind let the same show appear
        // twice — once with "Play S3, E1", once with a bookmark.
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
        // An episode or season also answers for the show it belongs to, so it
        // collides with a series slide even when neither carries a shared external
        // id — the common case, since a resumable episode is identified by its own
        // ids, not its series'.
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

    /// The token scope for a kind: every part of a show shares one scope, so a
    /// series, its seasons and its episodes all collapse to a single hero slide.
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
    /// The trimmed value, or `nil` when it carries nothing to match on.
    var nonEmptyToken: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

import CoreModels
import CoreNetworking
import Foundation
import RatingsService

/// Hydrates sparse hero list records before they are published to a carousel.
///
/// List endpoints omit fields such as taglines and overviews. Waiting until a
/// slide becomes selected to fetch those fields makes its visible description
/// change after arrival, so both platform shells run this bounded enrichment
/// before merging a fresh curation into the live set.
public struct HeroMetadataEnricher: Sendable {
    public typealias PinnedSeriesProvider = @MainActor @Sendable () -> [MediaItem]
    private enum Pins: Sendable {
        case carousel(PinnedSeriesProvider)
        case showcase([MediaItem])
    }
    @TaskLocal private static var pins: Pins?

    private struct Enrichment: Sendable {
        let root: MediaItem
        let playTarget: MediaItem?
    }

    private let providersByAccount: [String: any MediaProvider]
    private let targetSelector: @Sendable (MediaItem) -> MediaItem
    private let ratingsProvider: any ExternalRatingsProviding
    private let requestIdentityResolver: (@Sendable (MediaItem) async -> String?)?
    private let libraryTargetResolver: (@Sendable (MediaItem) async -> MediaItem?)?
    private let hideWatched: Bool

    public init(
        accounts: [ResolvedAccount],
        targetSelector: @escaping @Sendable (MediaItem) -> MediaItem,
        ratingsProvider: any ExternalRatingsProviding = DisabledRatingsProvider(),
        requestIdentityResolver: (@Sendable (MediaItem) async -> String?)? = nil,
        libraryTargetResolver: (@Sendable (MediaItem) async -> MediaItem?)? = nil,
        hideWatched: Bool = false
    ) {
        providersByAccount = Dictionary(
            accounts.map { ($0.account.id, $0.provider) },
            uniquingKeysWith: { first, _ in first }
        )
        self.targetSelector = targetSelector
        self.ratingsProvider = ratingsProvider
        self.requestIdentityResolver = requestIdentityResolver
        self.libraryTargetResolver = libraryTargetResolver
        self.hideWatched = hideWatched
    }

    /// Scoped adapter for callers whose injected enrichment closure predates the
    /// pinned-presentation argument. Task-local scope cannot leak between profiles
    /// or concurrent curations, and the ordinary default remains next-up episodes.
    public static func withPinnedSeries(
        _ presentations: @escaping PinnedSeriesProvider,
        operation: @Sendable () async -> [MediaItem]
    ) async -> [MediaItem] {
        await $pins.withValue(.carousel(presentations), operation: operation)
    }

    /// Showcase's row identities are fixed for the duration of a batch. Unlike
    /// a carousel slide, a preserved row series never adopts the resolved episode.
    public static func withShowcasePresentations(
        _ items: [MediaItem], operation: @Sendable () async -> [MediaItem]
    ) async -> [MediaItem] {
        await $pins.withValue(.showcase(items), operation: operation)
    }

    public func enrich(
        _ originalItems: [MediaItem],
        preservingPinnedSeries: PinnedSeriesProvider? = nil
    ) async -> [MediaItem] {
        let identified = await resolvingRequestIdentities(in: originalItems)
        let items = await resolvingLibraryTargets(in: identified)
        guard !Task.isCancelled else { return originalItems }
        let targets = Dictionary(
            uniqueKeysWithValues: items.indices.compactMap { index -> (Int, MediaItem)? in
                let item = items[index]
                guard item.discoverySources.isEmpty || item.locallyValidatedPlayableSource else {
                    return nil
                }
                // Keep recovered root watch evidence for the live set and launch
                // cache; resolving an unwatched episode here would erase it.
                guard !hideWatched || !item.hasBeenPlayed else { return nil }
                let target = targetSelector(item)
                guard let accountID = target.sourceAccountID,
                      let provider = providersByAccount[accountID] else {
                    return nil
                }
                let needsFamilyGuidance = item.kind == .movie && item.familyGuidance == nil
                    && provider is any FamilyGuidanceProviding
                guard item.kind == .series
                        || item.kind == .episode
                        || needsFamilyGuidance
                        || item.officialRating?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .isEmpty != false
                        || item.productionYear == nil
                        || item.overview?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .isEmpty != false
                        || item.taglines.isEmpty
                        || needsWatchlistArtwork(item, target: target, accountID: accountID, provider: provider) else {
                    return nil
                }
                return (index, target)
            }
        )
        let candidates = targets.keys.sorted()
        guard !candidates.isEmpty else {
            return await applyingCachedRatings(to: items)
        }

        let fixedPins: [MediaItem]?
        if preservingPinnedSeries == nil, case let .showcase(batch) = Self.pins {
            fixedPins = batch
        } else {
            fixedPins = nil
        }
        let concurrency = min(4, candidates.count)
        let details = await withTaskGroup(
            of: (Int, Enrichment?).self,
            returning: [Int: Enrichment].self
        ) { group in
            var next = 0
            for _ in 0..<concurrency {
                let index = candidates[next]
                next += 1
                guard let target = targets[index],
                      let accountID = target.sourceAccountID,
                      let provider = providersByAccount[accountID] else {
                    continue
                }
                group.addTask {
                    (
                        index,
                        await resolve(
                            target: target, original: items[index], fixedPins: fixedPins,
                            provider: provider,
                            accountID: accountID
                        )
                    )
                }
            }

            var result: [Int: Enrichment] = [:]
            while let (index, detail) = await group.next() {
                if let detail {
                    result[index] = detail
                }
                if next < candidates.count, !Task.isCancelled {
                    let queuedIndex = candidates[next]
                    next += 1
                    guard let target = targets[queuedIndex],
                          let accountID = target.sourceAccountID,
                          let provider = providersByAccount[accountID] else {
                        continue
                    }
                    group.addTask {
                        (
                            queuedIndex,
                            await resolve(
                                target: target, original: items[queuedIndex], fixedPins: fixedPins,
                                provider: provider,
                                accountID: accountID
                            )
                        )
                    }
                }
            }
            return result
        }
        guard !Task.isCancelled else {
            return items
        }

        // Focus/auto-advance can change while metadata loads. Preserve the series
        // being viewed now, not the slide that was pinned when the request began.
        let pinnedSeries: [MediaItem]
        if let preservingPinnedSeries {
            pinnedSeries = await preservingPinnedSeries()
        } else if case let .carousel(current) = Self.pins {
            pinnedSeries = await current()
        } else {
            pinnedSeries = fixedPins ?? []
        }
        guard !Task.isCancelled else { return items }
        var enriched = items
        for (index, detail) in details {
            let originalProviderIDs = enriched[index].providerIDs
            let discoverySources = enriched[index].discoverySources
            let discoveryURLs = enriched[index].discoveryURLs
            let originalCarriesSeriesIDs = enriched[index].kind == .series
            let preservesSeries = Self.preservesVerifiedSeries(
                enriched[index], root: detail.root, whilePinned: pinnedSeries
            )
            if !preservesSeries, var playTarget = detail.playTarget {
                playTarget.discoverySources = HeroDiscoverySource.normalized(
                    playTarget.discoverySources + discoverySources
                )
                playTarget.discoveryURLs = HeroDiscoverySource.validatedURLs(
                    playTarget.discoveryURLs.merging(discoveryURLs) { existing, _ in existing }
                )
                if playTarget.sourceAccountID == nil,
                   let sourceAccountID = detail.root.sourceAccountID {
                    playTarget = playTarget.taggingSource(sourceAccountID)
                }
                enriched[index] = playTarget
            }
            let root = detail.root
            if enriched[index].watchlistAliasID != nil, enriched[index].kind != .episode {
                if let target = targets[index], root.id == target.id, root.sourceAccountID == target.sourceAccountID,
                   root.locallyValidatedPlayableSource, let accountID = root.sourceAccountID,
                   enriched[index].canAdoptWatchlistArtwork(from: accountID, itemID: root.id, kind: root.kind) {
                    enriched[index].preferWatchlistArtwork(from: root)
                }
            } else if enriched[index].artworkReferences(for: .squareHero).isEmpty,
               let square = root.artworkSelections.first(where: { $0.placement == .squareHero }) {
                enriched[index].artworkSelections.removeAll { $0.placement == .squareHero }
                enriched[index].artworkSelections.append(square)
                for case .remote(let url) in square.references {
                    if let accountID = root.artworkSourceAccountID(for: url) ?? root.sourceAccountID {
                        enriched[index].recordArtworkSource(accountID: accountID, for: [url])
                    }
                }
            }
            if enriched[index].kind == .episode {
                enriched[index].providerIDs.mergeSeriesProviderIDs(
                    from: root.providerIDs
                )
                enriched[index].providerIDs.mergeSeriesProviderIDs(
                    from: originalProviderIDs,
                    promotingBaseIDs: originalCarriesSeriesIDs
                )
                enriched[index].parentTitle = root.title
                enriched[index].seriesID = root.id
                enriched[index].officialRating = root.officialRating
                enriched[index].genres = root.genres
                enriched[index].seriesSynopsis = MediaSeriesSynopsis(series: root)
                enriched[index].ratings = root.ratings
                enriched[index].usesProviderRatings = root.usesProviderRatings
                enriched[index].familyGuidance = root.familyGuidance
                enriched[index].people = root.people
                enriched[index].studios = root.studios
                enriched[index].logoURL = root.logoURL
                enriched[index].heroBackdropURL = root.heroBackdropURL
                enriched[index].backdropURL = root.backdropURL
                enriched[index].fallbackArtworkURL = root.fallbackArtworkURL
                enriched[index].artworkSelections = root.artworkSelections
                continue
            }
            if enriched[index].officialRating?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty != false {
                enriched[index].officialRating = root.officialRating
            }
            if enriched[index].productionYear == nil {
                enriched[index].productionYear = root.productionYear
            }
            if enriched[index].releaseDate == nil {
                enriched[index].releaseDate = root.releaseDate
            }
            if enriched[index].genres.isEmpty {
                enriched[index].genres = root.genres
            }
            if enriched[index].overview?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty != false {
                enriched[index].overview = root.overview
            }
            if enriched[index].taglines.isEmpty {
                enriched[index].taglines = root.taglines
            }
            enriched[index].mergeHydratedRatings(from: root)
            if enriched[index].familyGuidance == nil {
                enriched[index].familyGuidance = root.familyGuidance
            }
            if enriched[index].people.isEmpty {
                enriched[index].people = root.people
            }
            if enriched[index].studios.isEmpty {
                enriched[index].studios = root.studios
            }
        }
        return await applyingCachedRatings(to: enriched)
    }

    private func resolvingRequestIdentities(in items: [MediaItem]) async -> [MediaItem] {
        guard let resolver = requestIdentityResolver, !Task.isCancelled else { return items }
        let candidates = items.indices.filter { index in
            let item = items[index]
            return !item.locallyValidatedPlayableSource
                && (item.availability != nil || !item.discoverySources.isEmpty)
                && (item.kind == .movie || item.kind == .series)
                && item.allowsTitleBasedMetadataMatching
                && item.providerID(.tmdb) == nil
        }
        guard !candidates.isEmpty, !Task.isCancelled else { return items }
        return await withTaskGroup(of: (Int, String?).self) { group in
            var next = 0
            func enqueue(_ index: Int) {
                group.addTask { (index, await resolver(items[index])) }
            }
            while next < min(4, candidates.count) {
                enqueue(candidates[next])
                next += 1
            }
            var enriched = items
            while let (index, resolvedID) = await group.next() {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    return items
                }
                if let resolvedID, let numericID = Int(resolvedID), numericID > 0 {
                    enriched[index].providerIDs[ProviderIDNamespace.tmdb.canonicalKey] = resolvedID
                } else {
                    PlozzLog.app.debug("Hero discovery: request identity could not be resolved.")
                }
                if next < candidates.count {
                    enqueue(candidates[next])
                    next += 1
                }
            }
            return enriched
        }
    }

    private func resolvingLibraryTargets(in items: [MediaItem]) async -> [MediaItem] {
        guard let resolver = libraryTargetResolver, !Task.isCancelled else { return items }
        let candidates = items.indices.filter {
            !items[$0].locallyValidatedPlayableSource
                && (items[$0].kind == .movie || items[$0].kind == .series)
                && MediaItemIdentity.hasStrongRetargetIdentity(items[$0])
        }
        return await withTaskGroup(of: (Int, MediaItem?).self) { group in
            var next = 0
            func enqueue(_ index: Int) {
                group.addTask { (index, await resolver(items[index])) }
            }
            while next < min(4, candidates.count) {
                enqueue(candidates[next])
                next += 1
            }
            var enriched = items
            while let (index, target) = await group.next() {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    return items
                }
                if let target, target.locallyValidatedPlayableSource,
                   let accountID = target.sourceAccountID,
                   providersByAccount[accountID] != nil,
                   HeroDiscoveryIdentityVerification.matches(items[index], target) {
                    enriched[index] = target
                }
                if next < candidates.count {
                    enqueue(candidates[next])
                    next += 1
                }
            }
            return enriched
        }
    }

    private static func preservesVerifiedSeries(
        _ item: MediaItem,
        root: MediaItem,
        whilePinned presentations: [MediaItem]
    ) -> Bool {
        guard item.kind == .series, root.kind == .series,
              item.locallyValidatedPlayableSource else { return false }
        // Keep the input's verified series proof, never manufacture a series ref
        // from a resolved episode id. A retargeted root must be one of its copies.
        let rootMatchesVerifiedCopy =
            (item.sourceAccountID != nil && item.sourceAccountID == root.sourceAccountID && item.id == root.id)
            || item.sources.contains {
                $0.accountID == root.sourceAccountID && $0.itemID == root.id
                    && ($0.kind == nil || $0.kind == .series)
            }
        guard rootMatchesVerifiedCopy else { return false }
        return presentations.contains { presentation in
            guard presentation.kind == .series else { return false }
            if let accountID = presentation.sourceAccountID,
               item.sourceAccountID == accountID, item.id == presentation.id {
                return true
            }
            return HeroDiscoveryIdentityVerification.matches(presentation, item)
        }
    }

    private func needsWatchlistArtwork(
        _ item: MediaItem, target: MediaItem, accountID: String, provider: any MediaProvider
    ) -> Bool {
        guard item.watchlistAliasID != nil,
              item.canAdoptWatchlistArtwork(from: accountID, itemID: target.id, kind: target.kind) else { return false }
        guard item.hasLibraryPrimary else { return true }
        func verified(_ url: URL?) -> Bool {
            guard let url, item.artworkSourceAccountID(for: url) == accountID else { return false }
            if let source = item.artworkMetadataSource(for: url) { return source == .server }
            return provider.ownsPersistedImageURL(url)
        }
        guard verified(item.heroBackdropURL), verified(item.logoURL) else { return true }
        return item.artworkSelections.contains { selection in
            switch selection.placement {
            case .homeHero, .squareHero, .logo:
                if case .remote(let url) = selection.references.first { return !verified(url) }
                return false
            default: return false
            }
        }
    }

    private func resolve(
        target: MediaItem, original: MediaItem, fixedPins: [MediaItem]?,
        provider: any MediaProvider,
        accountID: String
    ) async -> Enrichment? {
        func metadata(_ id: String) async throws -> MediaItem {
            try await HomeRecommendationScope.$isPreparingHero.withValue(true) {
                try await provider.item(id: id)
            }
        }
        guard var hydratedTarget = try? await metadata(target.id) else {
            return nil
        }
        if hydratedTarget.sourceAccountID == nil {
            hydratedTarget = hydratedTarget.taggingSource(accountID)
        }

        if hydratedTarget.kind == .season {
            guard let seriesID = hydratedTarget.seriesID,
                  var root = try? await metadata(seriesID) else {
                return nil
            }
            if root.sourceAccountID == nil {
                root = root.taggingSource(accountID)
            }
            root = await provider.applyingCachedServerRatings(to: root)
            var playTarget = await HeroPlayTargetResolver.resolve(
                item: hydratedTarget,
                provider: provider
            )
            if playTarget?.sourceAccountID == nil {
                playTarget = playTarget?.taggingSource(accountID)
            }
            return Enrichment(root: root, playTarget: playTarget)
        }

        if hydratedTarget.kind == .episode {
            guard let seriesID = hydratedTarget.seriesID,
                  var root = try? await metadata(seriesID) else {
                return nil
            }
            if root.sourceAccountID == nil {
                root = root.taggingSource(accountID)
            }
            root = await provider.applyingCachedServerRatings(to: root)
            return Enrichment(root: root, playTarget: hydratedTarget)
        }

        hydratedTarget = await provider.applyingCachedServerRatings(to: hydratedTarget)
        if let fixedPins, Self.preservesVerifiedSeries(original, root: hydratedTarget, whilePinned: fixedPins) {
            return Enrichment(root: hydratedTarget, playTarget: nil)
        }
        if hydratedTarget.kind.needsPlaybackTargetResolution {
            var playTarget = await HeroPlayTargetResolver.resolve(
                item: hydratedTarget,
                provider: provider
            )
            if playTarget?.sourceAccountID == nil {
                playTarget = playTarget?.taggingSource(accountID)
            }
            return Enrichment(root: hydratedTarget, playTarget: playTarget)
        }

        return Enrichment(root: hydratedTarget, playTarget: nil)
    }

    private func applyingCachedRatings(to items: [MediaItem]) async -> [MediaItem] {
        var enriched = items
        for index in enriched.indices {
            guard !enriched[index].usesProviderRatings,
                  enriched[index].discoverySources.isEmpty || enriched[index].locallyValidatedPlayableSource
            else { continue }
            let target = targetSelector(enriched[index])
            guard let accountID = target.sourceAccountID,
                  let provider = providersByAccount[accountID] else { continue }
            let cached = await provider.applyingCachedServerRatings(to: target)
            if cached.usesProviderRatings {
                enriched[index].ratings = cached.ratings
                enriched[index].usesProviderRatings = true
            }
        }
        guard let cachedProvider =
            ratingsProvider as? any CachedExternalRatingsProviding else {
            return enriched
        }
        for index in enriched.indices {
            guard !enriched[index].usesProviderRatings else { continue }
            guard let cached = await cachedProvider.cachedRatings(for: enriched[index]),
                  !cached.isEmpty else {
                continue
            }
            enriched[index].ratings =
                enriched[index].ratings.mergedWithAuthoritative(cached)
        }
        return enriched
    }
}

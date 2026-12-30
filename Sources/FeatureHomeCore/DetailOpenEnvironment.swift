import Foundation
import CoreModels
import CoreNetworking
import MetadataKit
import RatingsService

public struct DetailOpeningResolution {
    let provider: any MediaProvider
    let item: MediaItem
    let sources: [MediaSourceRef]
    let resumeEpisode: MediaItem?
}

@MainActor
public struct DetailOpenEnvironment {
    /// Only untagged items may use the primary provider. If a named account is unavailable,
    /// fail rather than substituting another server.
    public let resolveProvider: (_ accountID: String?) throws -> any MediaProvider
    public let resolveOptionalProvider: @Sendable (_ accountID: String) -> (any MediaProvider)?
    public let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    public let continueWatchingSnapshot: @MainActor () -> [MediaItem]
    public let crossServerSourceResolver: (@Sendable (MediaItem) async -> CrossServerSourceResolution)?
    public let ratingsProvider: any ExternalRatingsProviding
    public let detailMetadataResolver: @Sendable (MediaItem) async -> MetadataEnrichment
    public let metadataLanguage: String
    public let localizedDetailMetadataResolver: (@Sendable (MediaItem, String) async -> MetadataEnrichment)?
    public let seasonOverviewLoader: SeasonOverviewLoader?
    public let onlineTrailerResolver: OnlineTrailerResolving
    public let trailerSettings: HeroBackgroundSettingsModel?
    public let discoveryStatusRefresh: (@Sendable (MediaItem) async -> MediaRequestAvailability?)?
    public let loadSeasonEpisodeRoster:
        (@Sendable (MediaItem, Int) async -> SeasonEpisodeRosterResult)?
    public let makeRelatedTitlesLoader:
        (@MainActor (RelatedTitlesLoader.DisplayMode) -> RelatedTitlesLoader?)?
    public let snapshotCache: DetailSnapshotCache

    public init(
        resolveProvider: @escaping (_ accountID: String?) throws -> any MediaProvider,
        resolveOptionalProvider: @escaping @Sendable (_ accountID: String) -> (any MediaProvider)?,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        crossServerSourceResolver: (@Sendable (MediaItem) async -> CrossServerSourceResolution)?,
        continueWatchingSnapshot: @escaping @MainActor () -> [MediaItem] = { [] },
        ratingsProvider: any ExternalRatingsProviding = DisabledRatingsProvider(),
        detailMetadataResolver: @escaping @Sendable (MediaItem) async -> MetadataEnrichment = { _ in MetadataEnrichment() },
        metadataLanguage: String = "en",
        localizedDetailMetadataResolver: (@Sendable (MediaItem, String) async -> MetadataEnrichment)? = nil,
        seasonOverviewLoader: SeasonOverviewLoader? = nil,
        onlineTrailerResolver: @escaping OnlineTrailerResolving = ItemDetailViewModel.defaultOnlineTrailerResolver,
        trailerSettings: HeroBackgroundSettingsModel? = nil,
        discoveryStatusRefresh: (@Sendable (MediaItem) async -> MediaRequestAvailability?)? = nil,
        loadSeasonEpisodeRoster:
            (@Sendable (MediaItem, Int) async -> SeasonEpisodeRosterResult)? = nil,
        makeRelatedTitlesLoader:
            (@MainActor (RelatedTitlesLoader.DisplayMode) -> RelatedTitlesLoader?)? = nil,
        snapshotCache: DetailSnapshotCache = .ephemeral
    ) {
        self.resolveProvider = resolveProvider
        self.resolveOptionalProvider = resolveOptionalProvider
        self.identitySources = identitySources
        self.continueWatchingSnapshot = continueWatchingSnapshot
        self.crossServerSourceResolver = crossServerSourceResolver
        self.ratingsProvider = ratingsProvider
        self.detailMetadataResolver = detailMetadataResolver
        self.metadataLanguage = metadataLanguage
        self.localizedDetailMetadataResolver = localizedDetailMetadataResolver
        self.seasonOverviewLoader = seasonOverviewLoader
        self.onlineTrailerResolver = onlineTrailerResolver
        self.trailerSettings = trailerSettings
        self.discoveryStatusRefresh = discoveryStatusRefresh
        self.loadSeasonEpisodeRoster = loadSeasonEpisodeRoster
        self.makeRelatedTitlesLoader = makeRelatedTitlesLoader
        self.snapshotCache = snapshotCache
    }

    public static func initialSources(
        for item: MediaItem,
        isDiscovery: Bool,
        identitySources: (MediaItem) -> [MediaSourceRef]
    ) -> [MediaSourceRef] {
        let indexed = isDiscovery ? [] : identitySources(item)
        var own: [MediaSourceRef] = []
        if !isDiscovery, let opening = openingSource(for: item) ?? contextSource(for: item) {
            var source = (item.sources + indexed).first {
                $0.accountID == opening.accountID && $0.itemID == opening.itemID
            } ?? MediaSourceRef(
                accountID: opening.accountID,
                itemID: opening.itemID,
                kind: item.kind
            )
            source.kind = item.kind
            source.libraryID = item.libraryID ?? source.libraryID
            source.edition = item.edition ?? source.edition
            if !item.versions.isEmpty {
                source.versions = item.versions
            } else if source.versions.isEmpty {
                source.versions = [MediaVersion.synthesized(from: item)]
            }
            source.resumePosition = item.resumePosition
            source.playedPercentage = item.playedPercentage
            source.unwatchedEpisodeCount = item.unwatchedEpisodeCount
            source.isPlayed = item.isPlayed
            source.hasBeenPlayed = item.hasBeenPlayed
            source.isFavorite = item.isFavorite
            source.lastPlayedAt = item.lastPlayedAt
            own = [source]
        }
        var seen = Set<String>()
        return (own + item.sources + indexed).filter { source in
            (!item.rejectedSourceIDs.contains(source.id) || own.contains { $0.id == source.id })
                && seen.insert(source.id).inserted
        }
    }

    public static func openingSource(for item: MediaItem) -> MediaItemSourceIdentity? {
        if let opening = item.editionOpeningSource { return opening }
        guard !item.isMergedTitle, item.locallyValidatedPlayableSource,
              item.kind == .movie,
              let edition = item.edition,
              !edition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let account = item.sourceAccountID else { return nil }
        return MediaItemSourceIdentity(accountID: account, itemID: item.id)
    }

    private static func contextSource(for item: MediaItem) -> MediaItemSourceIdentity? {
        guard item.kind == .episode || item.kind == .season
                || (item.kind == .series && item.seasonID != nil),
              let account = item.sourceAccountID else { return nil }
        return MediaItemSourceIdentity(accountID: account, itemID: item.id)
    }

    public static func relatedTitlesDisplayMode(
        isDiscoveryItem: Bool
    ) -> RelatedTitlesLoader.DisplayMode {
        isDiscoveryItem ? .includeExternal : .libraryOnly
    }

    public func initialSources(for item: MediaItem, isDiscovery: Bool) -> [MediaSourceRef] {
        Self.initialSources(
            for: item,
            isDiscovery: isDiscovery,
            identitySources: identitySources
        )
    }

    /// Membership-only index references omit progress, so selecting the same physical item must
    /// preserve the tapped card's resume state.
    public static func initialItem(
        for item: MediaItem,
        selectedSource: MediaSourceRef?
    ) -> MediaItem {
        var item = item
        item.editionOpeningSource = openingSource(for: item)
        guard let selectedSource else { return item }
        if item.locallyValidatedPlayableSource,
           item.id == selectedSource.itemID,
           item.sourceAccountID == selectedSource.accountID {
            return item
        }
        return item.selectingSource(selectedSource)
    }

    public static func initialSourceSelection(
        for item: MediaItem,
        isDiscovery: Bool,
        libraryOrigin: String?,
        identitySources: (MediaItem) -> [MediaSourceRef],
        sourceLocality: (String) -> SourceLocality?,
        sourceIsAvailable: (String) -> Bool = { _ in true }
    ) -> (sources: [MediaSourceRef], selected: MediaSourceRef?) {
        let sources = initialSources(
            for: item,
            isDiscovery: isDiscovery,
            identitySources: identitySources
        ).filter { sourceIsAvailable($0.accountID) }.map { source in
            guard let locality = sourceLocality(source.accountID) else { return source }
            var liveSource = source
            liveSource.locality = locality
            return liveSource
        }.sorted { $0.id < $1.id }
        let opening = openingSource(for: item) ?? contextSource(for: item)
        let selected = isDiscovery
            ? nil
            : sources.first(where: {
                $0.accountID == opening?.accountID && $0.itemID == opening?.itemID
            }) ?? CrossSourceSelector.bestSelection(
                from: sources,
                capabilities: .detected()
            )?.source
        return (sources, selected)
    }

    public func isDiscovery(_ item: MediaItem) -> Bool {
        Self.isDiscovery(item, identitySources: identitySources)
    }

    public static func isDiscovery(
        _ item: MediaItem,
        identitySources: (MediaItem) -> [MediaSourceRef]
    ) -> Bool {
        TitleClassifier.isDiscoveryRouting(item, identitySources: identitySources(item))
    }

    public func makeViewModel(for item: MediaItem, libraryOrigin: String?) throws -> ItemDetailViewModel {
        var item = item
        if item.sourceAccountID == nil { item.sourceAccountID = libraryOrigin }
        if let opening = Self.openingSource(for: item) ?? Self.contextSource(for: item) {
            _ = try resolveProvider(opening.accountID)
        }
        let identitySources = self.identitySources
        let resolveOptionalProvider = self.resolveOptionalProvider
        let liveIdentitySources: @Sendable (MediaItem) -> [MediaSourceRef] = { item in
            identitySources(item).filter { resolveOptionalProvider($0.accountID) != nil }
        }
        let indexedSources = liveIdentitySources(item)
        var routingItem = item
        routingItem.sources.removeAll { resolveOptionalProvider($0.accountID) == nil }
        let isDiscovery = Self.isDiscovery(routingItem, identitySources: { _ in indexedSources })
        let selection = Self.initialSourceSelection(
            for: routingItem,
            isDiscovery: isDiscovery,
            libraryOrigin: libraryOrigin,
            identitySources: { _ in indexedSources },
            sourceLocality: {
                resolveOptionalProvider($0)?.connectionLocality
            },
            sourceIsAvailable: {
                resolveOptionalProvider($0) != nil
            }
        )
        let sources = selection.sources
        let selectedSource = selection.selected
        Self.logDetailOpen(item: item, isDiscovery: isDiscovery, resolvedSources: sources)
        var selectedItem = Self.initialItem(for: routingItem, selectedSource: selectedSource)
        selectedItem.sources = sources
        let resume = DetailPlaybackSelection.resumeItem(for: selectedItem, in: continueWatchingSnapshot())
        let openingResolver: (@MainActor () async throws -> DetailOpeningResolution)?
        if isDiscovery {
            openingResolver = nil
        } else {
            let seed = selectedItem
            let retargeted = seed.id != routingItem.id || seed.sourceAccountID != routingItem.sourceAccountID
            let expectedIdentity = retargeted ? routingItem : nil
            openingResolver = { try await self.resolveOpening(for: seed, expectedIdentity: expectedIdentity) }
        }
        return ItemDetailViewModel(
            provider: isDiscovery ? nil : try resolveProvider(
                selectedSource?.accountID ?? item.sourceAccountID ?? libraryOrigin
            ),
            itemID: selectedSource?.itemID ?? item.id,
            initialItem: DetailPlaybackSelection.applyingResumeItem(resume, to: selectedItem),
            initialResumeEpisode: selectedItem.kind == .series ? resume : nil,
            isDiscoveryItem: isDiscovery,
            discoveryStatusRefresh: discoveryStatusRefresh,
            loadSeasonEpisodeRoster: loadSeasonEpisodeRoster,
            ratingsProvider: ratingsProvider,
            detailMetadataResolver: detailMetadataResolver,
            metadataLanguage: metadataLanguage,
            sourceAccountID: isDiscovery ? nil : selectedSource?.accountID ?? item.sourceAccountID ?? libraryOrigin,
            originSourceAccountID: Self.contextSource(for: selectedItem)?.accountID,
            onlineTrailerResolver: onlineTrailerResolver,
            trailerSettings: trailerSettings,
            initialSources: sources,
            alternateProviderResolver: resolveOptionalProvider,
            crossServerSourceResolver: crossServerSourceResolver,
            identitySources: liveIdentitySources,
            relatedTitlesLoader: makeRelatedTitlesLoader?(
                Self.relatedTitlesDisplayMode(isDiscoveryItem: isDiscovery)
            ),
            snapshotCache: snapshotCache,
            openingResolver: openingResolver,
            localizedDetailMetadataResolver: localizedDetailMetadataResolver,
            seasonOverviewLoader: seasonOverviewLoader,
            prefetchesOpeningSeason: false
        )
    }

    /// Episode-derived parent seeds lack the series catalog IDs required to check library
    /// membership.
    private func resolveOpening(
        for seed: MediaItem, expectedIdentity: MediaItem?
    ) async throws -> DetailOpeningResolution {
        var provider = try resolveProvider(seed.sourceAccountID)
        var seed = seed
        var item: MediaItem
        do {
            item = try await provider.item(id: seed.id)
        } catch AppError.notFound {
            // A rescan can change a movie's ID before the index catches up. Retry only
            // the tapped record on its original account.
            try Task.checkCancellation()
            guard var native = expectedIdentity, native.kind == .movie,
                  native.locallyValidatedPlayableSource, !native.explicitSourceSelection,
                  Self.openingSource(for: native) == nil,
                  let account = native.sourceAccountID, account == seed.sourceAccountID,
                  native.id != seed.id, !native.rejectedSourceIDs.contains("\(account):\(native.id)") else {
                throw AppError.notFound
            }
            native.rejectedSourceIDs.insert("\(account):\(seed.id)")
            seed = native
            provider = try resolveProvider(account)
            item = try await provider.item(id: seed.id)
        }
        try Task.checkCancellation()
        guard item.id == seed.id, item.kind == seed.kind,
              seed.sourceAccountID == nil || item.sourceAccountID == nil
                || item.sourceAccountID == seed.sourceAccountID,
              !MediaItemIdentity.externalIdentitiesConflict(
                  expectedIdentity.map(MediaItemIdentity.identities(for:)) ?? [],
                  MediaItemIdentity.identities(for: item)
              ) else {
            throw AppError.invalidResponse
        }
        item.sourceAccountID = seed.sourceAccountID ?? item.sourceAccountID
        item.editionOpeningSource = seed.editionOpeningSource
        if item.kind == .series { item.seasonID = seed.seasonID }
        item.rejectedSourceIDs.formUnion(seed.rejectedSourceIDs)
        item.sources = (seed.sources + item.sources + identitySources(item)).map { source in
            var source = source
            source.providerKind = resolveOptionalProvider(source.accountID)?.kind ?? source.providerKind
            return source
        }
        if let account = item.sourceAccountID {
            var own = item.sources.first { $0.accountID == account && $0.itemID == item.id }
                ?? MediaSourceRef(accountID: account, itemID: item.id)
            own.kind = item.kind
            own.providerKind = provider.kind
            if !item.versions.isEmpty {
                own.versions = item.versions
            } else if [.movie, .episode, .video].contains(item.kind), item.mediaInfo != nil {
                own.versions = [MediaVersion.synthesized(from: item)]
            }
            own.edition = item.edition ?? own.edition
            item.sources = [own] + item.sources.filter { $0.id != own.id }
        }
        let selection = Self.initialSourceSelection(
            for: item, isDiscovery: false, libraryOrigin: nil,
            identitySources: identitySources,
            sourceLocality: { resolveOptionalProvider($0)?.connectionLocality },
            sourceIsAvailable: { resolveOptionalProvider($0) != nil }
        )
        if let selected = selection.selected,
           selected.itemID != item.id || selected.accountID != item.sourceAccountID {
            provider = try resolveProvider(selected.accountID)
            let fetched = try await provider.item(id: selected.itemID)
            try Task.checkCancellation()
            guard fetched.id == selected.itemID, fetched.kind == item.kind,
                  fetched.sourceAccountID == nil || fetched.sourceAccountID == selected.accountID,
                  !MediaItemIdentity.externalIdentitiesConflict(
                      MediaItemIdentity.identities(for: item),
                      MediaItemIdentity.identities(for: fetched)
                  ) else {
                throw AppError.invalidResponse
            }
            item = fetched.taggingSource(selected.accountID)
        }
        item.sources = selection.sources
        return DetailOpeningResolution(
            provider: provider, item: item, sources: selection.sources,
            resumeEpisode: DetailPlaybackSelection.resumeItem(for: item, in: continueWatchingSnapshot())
        )
    }

    /// Diagnostics can be mirrored to stdout, so omit media titles from detail-open logs.
    static func logDetailOpen(
        item: MediaItem,
        isDiscovery: Bool,
        resolvedSources: [MediaSourceRef]
    ) {
        guard isDiscovery else { return }
        let idKeys = item.providerIDs.keys.sorted().joined(separator: ",")
        let availability = item.availability.map { String(describing: $0) } ?? "none"
        PlozzLog.app.info(
            "Detail open: rendering discovery layout"
                + " id=\(item.id)"
                + " kind=\(item.kind)"
                + " validated=\(item.locallyValidatedPlayableSource)"
                + " availability=\(availability)"
                + " itemSources=\(item.sources.count)"
                + " resolvedSources=\(resolvedSources.count)"
                + " watchlistAlias=\(item.watchlistAliasID != nil)"
                + " ids=[\(idKeys)]"
        )
    }

    public func makeSeriesContextViewModel(
        seriesID: String,
        seed: MediaItem,
        sourceAccountID: String?,
        originAccountID: String?
    ) throws -> ItemDetailViewModel {
        let series = SeriesEpisodeEntry.seriesSeed(
            from: seed, seriesID: seriesID, sourceAccountID: sourceAccountID ?? originAccountID
        )
        return try makeViewModel(for: series, libraryOrigin: originAccountID)
    }
}

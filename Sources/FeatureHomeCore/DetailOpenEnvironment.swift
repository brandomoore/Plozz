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

/// The single place both platform shells (tvOS `AppShell`, iOS `AppShelliOS`)
/// turn a tapped `MediaItem` into a fully-configured ``ItemDetailViewModel``.
///
/// Historically each navigation destination hand-rolled `ItemDetailViewModel(...)`
/// — ~7 near-identical call sites across two shells. When one platform gained a
/// reconciliation step (e.g. enriching `initialSources` from the identity index so
/// a Plex *watchlist* / Discover title resolves to its real library copies) and
/// the other didn't, the two silently diverged — which is how "open from
/// watchlist" worked on iOS but not tvOS. Routing every shell through this one
/// factory makes that class of divergence impossible: the item→viewModel glue
/// lives in exactly one place.
///
/// Each shell builds a `DetailOpenEnvironment` **once** from its own app model
/// (the closures below resolve providers, the identity index, cross-server
/// discovery, ratings, Seerr availability, and the snapshot cache), then every
/// destination calls ``makeViewModel(for:libraryOrigin:)`` /
/// ``makeSeriesContextViewModel(seriesID:seed:sourceAccountID:originAccountID:)``.
@MainActor
public struct DetailOpenEnvironment {
    /// Resolves an active provider, using the primary only for an untagged item.
    /// Missing sources must throw rather than substituting another server.
    public let resolveProvider: (_ accountID: String?) throws -> any MediaProvider
    /// Resolves an account id to its provider, or nil when that account isn't
    /// active (used to fetch alternate-server copies).
    public let resolveOptionalProvider: @Sendable (_ accountID: String) -> (any MediaProvider)?
    /// Maps an item to the library `MediaSourceRef`s the identity index knows host
    /// it (keyed by the item's provider guids), so a Discover/watchlist item with
    /// empty `sources` still resolves to real library copies.
    public let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    /// The current profile's already-loaded Home resume state, read at open time.
    public let continueWatchingSnapshot: @MainActor () -> [MediaItem]
    /// Discovers *other servers* hosting the same title off the critical path, to
    /// fill the cross-server picker. `nil` disables cross-server discovery.
    public let crossServerSourceResolver: (@Sendable (MediaItem) async -> CrossServerSourceResolution)?
    /// External ratings (IMDb/RT/Metacritic) provider for live enrichment.
    public let ratingsProvider: any ExternalRatingsProviding
    public let detailMetadataResolver: @Sendable (MediaItem) async -> MetadataEnrichment
    public let metadataLanguage: String
    public let localizedDetailMetadataResolver: (@Sendable (MediaItem, String) async -> MetadataEnrichment)?
    public let seasonOverviewLoader: SeasonOverviewLoader?
    public let onlineTrailerResolver: OnlineTrailerResolving
    public let trailerSettings: HeroBackgroundSettingsModel?
    /// Refreshes a discovery (Seerr) title's request/availability. `nil` when Seerr
    /// isn't wired.
    public let discoveryStatusRefresh: (@Sendable (MediaItem) async -> MediaRequestAvailability?)?
    /// Loads a series season's complete canonical episode metadata roster.
    /// `nil` leaves roster-backed season coverage unavailable.
    public let loadSeasonEpisodeRoster:
        (@Sendable (MediaItem, Int) async -> SeasonEpisodeRosterResult)?
    /// Builds the Related row's loader. A closure rather than a value because the
    /// loader holds per-page state, so each detail page needs its own.
    /// `nil` leaves the row absent.
    public let makeRelatedTitlesLoader:
        (@MainActor (RelatedTitlesLoader.DisplayMode) -> RelatedTitlesLoader?)?
    /// Stale-while-revalidate detail snapshot cache (instant repaint on revisit).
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

    /// The `initialSources` to seed a detail view model from a tapped item: the
    /// item's own sources merged (deduped) with the identity index's resolved
    /// library copies. Discovery (not-in-library Seerr) items get no enrichment —
    /// they intentionally have no library source.
    ///
    /// Static so shells that build `ItemDetailViewModel` directly (iOS) share the
    /// exact merge rule rather than hand-rolling it, which would silently drift
    /// if the dedupe or ordering ever changed.
    public static func initialSources(
        for item: MediaItem,
        isDiscovery: Bool,
        identitySources: (MediaItem) -> [MediaSourceRef]
    ) -> [MediaSourceRef] {
        // Still gated on `isDiscovery`, deliberately: a page that really is
        // showing a title nobody owns must not be handed library sources, or the
        // request page would point at a copy that isn't there.
        //
        // The fix for owned titles being treated as discovery lives at the
        // DECISION instead — see `isDiscovery(_:)`, which resolves the index
        // before answering, so a title the viewer owns arrives here with
        // `isDiscovery == false` and does get its sources.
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

    /// Library grids preserve physical provider items; Home/Search aggregation
    /// stamps `isMergedTitle`. Only an independently listed, explicitly named
    /// edition expresses an item choice, never an arbitrary merged representative.
    public static func openingSource(for item: MediaItem) -> MediaItemSourceIdentity? {
        if let opening = item.editionOpeningSource { return opening }
        guard !item.isMergedTitle, item.locallyValidatedPlayableSource,
              item.kind == .movie,
              let edition = item.edition,
              !edition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let account = item.sourceAccountID else { return nil }
        return MediaItemSourceIdentity(accountID: account, itemID: item.id)
    }

    /// Direct episode pages and explicit season navigation keep provider-local
    /// child IDs on their owner. Ordinary episode taps reach us as a series seed.
    private static func contextSource(for item: MediaItem) -> MediaItemSourceIdentity? {
        guard item.kind == .episode || item.kind == .season
                || (item.kind == .series && item.seasonID != nil),
              let account = item.sourceAccountID else { return nil }
        return MediaItemSourceIdentity(accountID: account, itemID: item.id)
    }

    /// The Related-row policy shared by both platform shells. Discovery details keep
    /// navigable external results; owned details retain the library-only row.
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

    /// Membership-only index refs contain no progress. Selecting the same physical
    /// item must not erase the resume state that arrived on the tapped card.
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

    /// Resolves the complete source set and chooses the page's server before a
    /// detail model exists. Shared by tvOS and iOS so neither platform can fall
    /// back to post-arrival retargeting.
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

    /// Build the detail view model for a tapped movie or series — including a Plex
    /// **watchlist** / Discover title (empty `sources`, Discover id), which the
    /// identity-index enrichment above resolves to its real library copies so the
    /// server picker and episodes work.
    ///
    /// - Parameter libraryOrigin: owning account for an untagged native seed,
    ///   not a preference that changes ordinary detail source selection.
    /// Whether a title should get the request-focused discovery page rather than
    /// the ordinary library one.
    ///
    /// "Flagged not in the library" and "actually absent" are different questions,
    /// and only the second should strip a page of its library affordances. An
    /// external credit carries `availability == .unknown` because the provider
    /// that supplied it has no idea what the viewer owns — that is a statement
    /// about the provider, not a finding about the library.
    ///
    /// This is the initial, synchronous answer. The model probes for a library
    /// copy after an index miss; views observe its `isDiscoveryItem` so a late
    /// match restores the library layout as well as the data.
    public func isDiscovery(_ item: MediaItem) -> Bool {
        Self.isDiscovery(item, identitySources: identitySources)
    }

    /// Delegates to the one shared classifier in `CoreModels` — the detail page, the
    /// action coordinator, poster corner marks and both shells must give the same
    /// answer or a card and the page it opens disagree about ownership.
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
            // Match upstream: the season rail loads when it is actually shown.
            // Eagerly fetching the opening season's episodes here starts a third
            // server round-trip during the push, competing with the page's first
            // paint (the entering freeze) and duplicating the rail's own load.
            prefetchesOpeningSeason: false
        )
    }

    /// Hydrate before resolving membership: episode-derived parent seeds do not
    /// carry the series' catalog IDs. Every route then uses the same source policy.
    private func resolveOpening(
        for seed: MediaItem, expectedIdentity: MediaItem?
    ) async throws -> DetailOpeningResolution {
        var provider = try resolveProvider(seed.sourceAccountID)
        var seed = seed
        var item: MediaItem
        do {
            item = try await provider.item(id: seed.id)
        } catch AppError.notFound {
            // A rescan can replace a movie's ID before the identity index catches up.
            // Retry only the tapped native record, never a guessed alternate account.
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

    /// One line per detail open recording *why* the page chose the layout it did.
    ///
    /// A page with no Play button is indistinguishable, from a bug report, between
    /// "the viewer genuinely doesn't own this", "the identity index hadn't warmed
    /// yet", "the index has no key this item shares with the library copy" and "the
    /// item was minted unvalidated and never rebound" (issue #33). Those need
    /// different fixes, and the reporter can't tell them apart. These are the four
    /// facts that separate them.
    ///
    /// Deliberately no title: the item id and the *names* of the id namespaces are
    /// enough to triage, and a media title is the one thing that must never reach a
    /// log this app also mirrors to stdout under a diagnostic env var.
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

    /// Build the detail view model for a series opened via an episode/season
    /// context: the page and its first paint describe the series; the tapped
    /// child identifies the parent, not a stale override of its current resume target.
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

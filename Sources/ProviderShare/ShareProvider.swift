import Foundation
import CoreModels
import CoreNetworking
import MediaTransportCore
import os

/// Transport-neutral local media-share provider. Conforms to `MediaProvider`
/// so Home / browse / search / playback treat a share like any other backend —
/// but everything a real server would compute (libraries, detail, search) is
/// synthesised from a local scan (`ShareLibraryStore`) instead of network calls.
///
/// Connection metadata remains in the ordinary `UserSession`; credentials are
/// resolved only by the transport adapter. Playback returns a credential-free
/// `NetworkFileLocator` that EnginePlozzigen opens through the shared resolver.
///
/// This type is a thin facade: catalog reads go through the injected
/// `any ShareCatalogReading` capability (never the concrete `ShareCatalogStore`),
/// watch-state stamping/writes through `ShareWatchStateService`, and playback
/// file access (locator, sidecar subtitles, stream probe) through
/// `SharePlaybackSourceService`. It keeps only browse/playback orchestration.
public struct ShareProvider: MediaLibraryQueryProviding, LibraryStudioProviding, MediaFileBrowsing, ExternalPlaybackProviding, MediaLinkFileProviding, HomeLatestSnapshotProviding, HomeRowInventoryProviding {
    public let kind: ProviderKind = .mediaShare
    public let session: UserSession
    public let trackerWatchHistory: TrackerWatchHistory?
    public let localMediaContext: LocalMediaContext

    private let store: ShareLibraryStore
    private let catalogCoordinator: any ShareCatalogCoordinating
    /// Resolves the read-only catalog capability for this share on demand (the
    /// injected coordinator outlives transient provider values). A test override
    /// short-circuits to a supplied reader.
    private let catalogAccessor: @Sendable (_ scheduleScan: Bool) async -> any ShareCatalogReading
    let watchState: ShareWatchStateService
    private let playbackSource: SharePlaybackSourceService
    /// Injected engine-side network-file header prober. It uses the same typed
    /// locator and transport resolver as playback.
    private let streamProber: NetworkFileStreamProbing?
    private let streamProbeCache = ShareStreamProbeCache()

    var libraryConfiguration: MediaShareLibraryConfiguration? {
        session.server.mediaShareLibraryConfiguration
    }

    /// The main share browser stays media-aware. Only title-scoped file-browser
    /// routes bypass catalog projection.
    public var fileBrowserLibrary: MediaLibrary {
        ShareLibraryStore.rootLibrary(
            serverName: session.server.name,
            configuration: libraryConfiguration
        )
    }

    public var rawFileBrowserRootID: String {
        ShareCatalogID.fileBrowserID(for: fileBrowserLibrary.id)
    }

    public func supportedSortFields(
        in containerID: String,
        kind: MediaItemKind
    ) -> [SortField] {
        if libraryConfiguration?.contentType == .personalVideos { return [.name, .dateAdded, .random] }
        if let library = ShareCatalogID.catalogLibrary(forID: containerID) {
            return [.name, .year, .releaseDate, .communityRating,
                    .runtime, .progress, .lastPlayed, .dateAdded]
                + (library != .movies && kind == .series ? [.lastEpisodeDateAdded] : []) + [.random]
        }
        if ShareCatalogID.isSeries(containerID) || ShareCatalogID.isSeason(containerID) {
            return [.name, .releaseDate, .communityRating, .runtime, .random]
        }
        if libraryConfiguration?.contentType == .personalVideos
            || ShareCatalogID.containerID(forFileBrowserID: containerID) != nil {
            // Raw personal files have filesystem dates, but intentionally carry
            // no fabricated runtime, release, or ratings metadata.
            return [.name, .dateAdded, .random]
        }
        return SortField.legacyFields
    }

    public init(
        session: UserSession,
        localMediaContext: LocalMediaContext,
        trackerWatchHistory: TrackerWatchHistory? = nil,
        credentialRevision: CredentialRevision,
        sessionFactory: @escaping ShareTransportSessionFactory,
        catalogCoordinator: any ShareCatalogCoordinating,
        durableLocalStateStore: DurableLocalStateStore? = nil,
        streamProber: NetworkFileStreamProbing? = nil
    ) {
        self.init(
            session: session,
            localMediaContext: localMediaContext,
            trackerWatchHistory: trackerWatchHistory,
            durableLocalStateStore: durableLocalStateStore,
            credentialRevision: credentialRevision,
            sessionFactory: sessionFactory,
            catalogCoordinator: catalogCoordinator,
            streamProber: streamProber
        )
    }

    /// Test seam with an injectable durable store and catalog reader.
    init(
        session: UserSession,
        localMediaContext: LocalMediaContext? = nil,
        trackerWatchHistory: TrackerWatchHistory? = nil,
        durableLocalStateStore: DurableLocalStateStore? = nil,
        credentialRevision: CredentialRevision = CredentialRevision(
            rawValue: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        ),
        sessionFactory: @escaping ShareTransportSessionFactory = { _ in
            throw MediaTransportError.unsupportedCapability("test transport")
        },
        catalogCoordinator: any ShareCatalogCoordinating = ShareCatalogCoordinator(),
        streamProber: NetworkFileStreamProbing? = nil,
        catalogStore: (any ShareCatalogReading)? = nil
    ) {
        self.session = session
        self.trackerWatchHistory = trackerWatchHistory
        let resolvedContext = localMediaContext ?? LocalMediaContext(
            accountID: session.server.id,
            profileID: ProfileStore.defaultProfileID,
            profileNamespace: nil
        )
        self.localMediaContext = resolvedContext
        self.catalogCoordinator = catalogCoordinator
        let browser = ShareTransportBrowser(
            role: .metadata,
            sessionFactory: sessionFactory
        )
        let configuration = session.server.mediaShareLibraryConfiguration
        let libraryStore = ShareLibraryStore(
            browser: browser,
            serverName: session.server.name,
            configuration: configuration
        )
        self.store = libraryStore
        // Watch state is device-local (a file share has no server), scoped by the
        // share's stable account id so two shares keep separate progress.
        let watchStore = ShareWatchStore(
            localMediaContext: resolvedContext,
            durableStore: durableLocalStateStore
        )
        let accountID = resolvedContext.accountID
        let displayName = session.server.name
        // Capture the coordinator + fixed context (not `self`, which is still being
        // initialised) so the accessor can resolve the read capability lazily.
        let accessor: @Sendable (Bool) async -> any ShareCatalogReading = { scheduleScan in
            if let catalogStore { return catalogStore }
            return await catalogCoordinator.catalogReader(
                accountKey: accountID,
                displayName: displayName,
                credentialRevision: credentialRevision,
                libraryConfiguration: configuration,
                scheduleScan: scheduleScan,
                sessionFactory: sessionFactory
            )
        }
        self.catalogAccessor = accessor
        self.watchState = ShareWatchStateService(
            watchStore: watchStore,
            trackerWatchHistory: trackerWatchHistory,
            accountID: accountID,
            usesCatalogClassification: configuration?.contentType != .personalVideos,
            catalog: { await accessor(false) }
        )
        self.playbackSource = SharePlaybackSourceService(
            store: libraryStore,
            streamProber: streamProber,
            accountID: accountID,
            credentialRevision: credentialRevision
        )
        self.streamProber = streamProber
    }

    // MARK: Library browsing

    public static func hasEnabledCatalogLibrary(
        accountID: String,
        configuration: MediaShareLibraryConfiguration?,
        visibility: HomeLibraryVisibility
    ) -> Bool {
        let libraryIDs: [String]
        switch configuration?.contentType {
        case .movies:
            libraryIDs = [ShareCatalogID.moviesLibrary]
        case .tvShows:
            libraryIDs = [configuration?.usesAnimeMetadata == true ? ShareCatalogID.animeLibrary : ShareCatalogID.tvLibrary]
        case .anime:
            libraryIDs = [ShareCatalogID.moviesLibrary, ShareCatalogID.animeLibrary]
        case .automatic, nil:
            libraryIDs = [ShareCatalogID.moviesLibrary, ShareCatalogID.tvLibrary, ShareCatalogID.animeLibrary]
        case .personalVideos:
            return false
        }
        return libraryIDs.contains { visibility.isEnabled("\(accountID):\($0)") }
    }

    /// App-owned catalog for this share (SQLite index built by a background
    /// `ShareScanner`), resolved through the injected read capability so the
    /// concrete store never leaks into the facade.
    var catalog: any ShareCatalogReading {
        get async { await catalogAccessor(true) }
    }

    /// Force a fresh scan + enrichment of this share now (Settings "Scan now").
    /// Touches `catalog` first so the store/scanner/enricher are registered even if
    /// Home never queried this share yet, then forces a scan bypassing the throttle.
    public func rescan() async {
        _ = await catalog
        await catalogCoordinator.rescan(accountKey: localMediaContext.accountID)
    }

    private var catalogMovieLibrary: MediaLibrary {
        if libraryConfiguration?.contentType == .movies {
            return MediaLibrary(id: ShareCatalogID.moviesLibrary, title: libraryConfiguration?.name ?? session.server.name,
                                kind: .movie)
        }
        return MediaLibrary(id: ShareCatalogID.moviesLibrary, title: "Movies", kind: .movie, synthesizedName: .movies)
    }

    public func studioLibraries() async throws -> [MediaLibrary] {
        // The studio query itself establishes membership. Don't count unrelated series
        // or kick the background scanner merely to obtain the one possible movie scope.
        offersMovieStudios(in: ShareCatalogID.moviesLibrary) ? [catalogMovieLibrary] : []
    }

    public func libraries() async throws -> [MediaLibrary] {
        // Home aggregation calls this at launch, so it must be instant — SQLite
        // reads only (no network) plus a fire-and-forget scan kick. Indexed
        // Legacy automatic categories appear once scanning finds content. An
        // explicitly configured movie/TV root appears immediately under its
        // stable synthetic id, while the distinct raw file-tree entry is always
        // available for unmatched content and live navigation.
        let catalog = await self.catalog
        let counts = await catalog.libraryCounts()
        var result: [MediaLibrary] = []
        switch libraryConfiguration?.contentType {
        case .movies:
            result.append(catalogMovieLibrary)
        case .tvShows:
            result.append(MediaLibrary(
                id: libraryConfiguration?.usesAnimeMetadata == true
                    ? ShareCatalogID.animeLibrary
                    : ShareCatalogID.tvLibrary,
                title: libraryConfiguration?.name ?? session.server.name,
                kind: .series
            ))
        case .automatic, .anime, nil:
            if counts.movies > 0 {
                result.append(catalogMovieLibrary)
            }
            if counts.tvSeries > 0 {
                result.append(MediaLibrary(id: ShareCatalogID.tvLibrary, title: "TV Shows", kind: .series,
                                           synthesizedName: .tvShows))
            }
            if counts.animeSeries > 0 {
                result.append(MediaLibrary(id: ShareCatalogID.animeLibrary, title: "Anime", kind: .series,
                                           synthesizedName: .anime))
            }
            // Legacy/automatic shares historically exposed this stable root as a
            // library. Keep it in the inventory so saved visibility remains valid.
            result.append(contentsOf: await store.libraries())
        case .personalVideos:
            result.append(contentsOf: await store.libraries())
        }
        // Explicit movie/TV roots expose raw navigation through
        // `MediaFileBrowsing`, not as a second library tile.
        return result
    }

    public func continueWatching(limit: Int) async throws -> [MediaItem] {
        try await continueWatching(limit: limit, inLibraries: nil)
    }

    public func continueWatching(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem] {
        try await historyItems(limit: limit, libraryIDs: libraryIDs, separateNextUp: false, forHome: false)
    }

    public func homeNextUp(libraryID: String, limit: Int) async throws -> [MediaItem] {
        guard limit > 0, [ShareCatalogID.tvLibrary, ShareCatalogID.animeLibrary].contains(libraryID) else { return [] }
        return Array(try await nextUpInventory(in: libraryID).prefix(limit))
    }

    private func nextUpInventory(in libraryID: String) async throws -> [MediaItem] {
        let items = try await watchState.nextUp(from: watchState.allCanonicalRecords())
        return items.filter { $0.libraryID == libraryID }.sorted(by: Self.byWatchRecency)
    }

    private static func byWatchRecency(_ lhs: MediaItem, _ rhs: MediaItem) -> Bool {
        if lhs.lastPlayedAt == rhs.lastPlayedAt { return lhs.id < rhs.id }
        return (lhs.lastPlayedAt ?? .distantPast) > (rhs.lastPlayedAt ?? .distantPast)
    }

    public func homeContinueWatching(
        limit: Int, inLibraries libraryIDs: [String]?, separateNextUp: Bool
    ) async throws -> [MediaItem] {
        try await historyItems(limit: limit, libraryIDs: libraryIDs, separateNextUp: separateNextUp, forHome: true)
    }

    private func historyItems(
        limit: Int, libraryIDs: [String]?, separateNextUp: Bool, forHome: Bool, requireComplete: Bool = false
    ) async throws -> [MediaItem] {
        guard limit > 0 else { return [] }
        // Canonicalize ALL stored state before filtering/limiting so several legacy
        // file-version records collapse to one movie without pushing distinct
        // titles off the row.
        let isPersonalVideos = libraryConfiguration?.contentType == .personalVideos
        let byCanonical = try await requireComplete ? watchState.confirmedCanonicalRecords() : watchState.allCanonicalRecords()
        let resumable = byCanonical.filter {
            !$0.value.played
                && $0.value.position > 1
                && (isPersonalVideos
                    || !ShareExtraDiscoveryPolicy.isRecognizedExtraItemID($0.key))
                // Taken off the row deliberately. The position is deliberately still
                // here, so playing it again resumes rather than restarts.
                && !$0.value.isDismissedFromContinueWatching
        }
        let ranked = resumable
            .sorted { $0.value.updatedAt > $1.value.updatedAt }

        var items: [MediaItem] = []
        for (itemID, record) in ranked {
            try Task.checkCancellation()
            // Resolve through the CATALOG first (indexed → carries series/season
            // linkage, including the `seasonID` the player's neighbour resolver
            // needs to offer Up Next / auto-advance), falling back to the raw
            // file-tree build only for un-indexed items. Personal Videos never
            // consult stale catalog rows from an earlier library classification.
            let base: MediaItem
            if isPersonalVideos,
               let rawItem = await store.item(id: itemID) {
                base = rawItem
            } else if isPersonalVideos {
                if requireComplete { throw AppError.invalidResponse }
                continue
            } else if let indexed = await catalog.item(id: itemID) {
                base = indexed
            } else if let rawItem = await store.item(id: itemID) {
                base = rawItem
            } else {
                if requireComplete { throw AppError.invalidResponse }
                continue
            }
            if libraryIDs?.contains(base.libraryID ?? ShareLibraryStore.rootLibraryID) != false {
                let item = ShareWatchStateService.stamped(base, with: record)
                guard !forHome || ContinueWatchingPolicy.admits(item) else { continue }
                items.append(item)
                if items.count == limit { break }
            }
        }
        if !separateNextUp, !isPersonalVideos {
            let suggestions = try await watchState.nextUp(from: byCanonical, ignoringBriefResumes: forHome)
            items += suggestions.filter { libraryIDs?.contains($0.libraryID ?? ShareLibraryStore.rootLibraryID) != false }
        }
        // Device-observable (in-app log ring) so a missing Continue Watching row
        // can be traced to "no resumable state on disk" vs "rebuild dropped it".
        PlozzLog.playback.info("share.continueWatching account=\(localMediaContext.accountID) resumable=\(resumable.count) folded=\(byCanonical.count) rebuilt=\(items.count)")
        return Array(items.sorted(by: Self.byWatchRecency).prefix(limit))
    }

    public func latest(limit: Int) async throws -> [MediaItem] {
        guard libraryConfiguration?.contentType != .personalVideos else { return [] }
        // Recently Added, served from the catalog by first-discovery date — no
        // network, safe on the Home hot path. Empty until the first scan populates.
        let items = await catalog.latest(limit: limit)
        return await watchState.stamp(items)
    }

    public func recentlyAddedWatchState(_ items: [MediaItem]) async throws -> [MediaItem] {
        try await watchState.stampRecentlyAdded(items)
    }

    package func latestSnapshot(inLibraries libraryIDs: [String]?) async throws -> [MediaItem] {
        let libraries = Set(libraryIDs?.compactMap(ShareCatalogID.catalogLibrary(forID:)) ?? CatalogLibrary.allCases)
        guard libraryConfiguration?.contentType != .personalVideos, !libraries.isEmpty else { return [] }
        try Task.checkCancellation()
        let items = try await catalog.latestSnapshot(in: libraries)
        var stamped: [MediaItem] = []
        stamped.reserveCapacity(items.count)
        for start in stride(from: 0, to: items.count, by: PageRequest.defaultLimit) {
            try Task.checkCancellation()
            guard HomeRecommendationScope.current?.isActive != false else { throw CancellationError() }
            stamped += await watchState.stamp(Array(items[start...].prefix(PageRequest.defaultLimit)))
        }
        try Task.checkCancellation()
        return stamped
    }

    /// Titles on this share featuring a person, answered entirely from the local
    /// catalog.
    ///
    /// A share has no person records of its own — its cast is resolved at scan
    /// time and persisted with the item — so both lookups run against that stored
    /// cast. The id path serves a person opened from this share (whose id is a
    /// TMDb one); the name path serves a person opened from a Jellyfin or Plex
    /// item, whose id means nothing here.
    /// Like `PlexProvider`, this deliberately implements only the two credit
    /// lookups and not `person(id:)`/`person(named:)`, taking the protocol
    /// defaults that answer `nil` without any work.
    ///
    /// A share is a filesystem: the catalog knows which people appear in which
    /// title (from the `<actor>` elements in an NFO), but an NFO's actor block
    /// carries only name, role, order and thumb — no biography. Kodi and
    /// Jellyfin both define standalone `person` NFO files that DO carry an
    /// `<Overview>`, so this could one day answer; nothing writes them here yet.
    public func items(withPerson personID: String, limit: Int) async throws -> [MediaItem] {
        guard libraryConfiguration?.contentType != .personalVideos else { return [] }
        return await catalog.itemsWithPerson(id: personID, name: "", limit: limit).map(projectingWatchHistory)
    }

    public func items(withPersonNamed name: String, limit: Int) async throws -> [MediaItem] {
        guard libraryConfiguration?.contentType != .personalVideos else { return [] }
        return await catalog.itemsWithPerson(id: nil, name: name, limit: limit).map(projectingWatchHistory)
    }

    public func item(id: String) async throws -> MediaItem {
        try await item(id: id, inspectDiscMenu: true)
    }

    /// A raw Files row must not become a different cut when the catalog groups it.
    package func fileBrowserVideo(id: String) async throws -> MediaItem {
        guard let path = ShareCatalogID.relPath(forFileID: id), !path.isEmpty,
              let file = await store.item(id: id) else { throw AppError.notFound }
        let video = ShareCatalogID.fileBrowserEntry(file)
        return try await resolvingFileActions(in: await watchState.stamp(video), inspectDiscMenu: false)
    }

    public func linkedFile(components: [String], owner: String) async throws -> MediaItem {
        var directory = ""
        for (index, component) in components.enumerated() {
            try Task.checkCancellation()
            let entries = try await store.rawEntries(inDirectory: directory)
            let matches = entries.filter {
                $0.relativePath == (directory.isEmpty ? $0.name : directory + "/" + $0.name)
                    && MediaDeepLink.fileComponent($0.name, owner: owner) == component
            }
            guard matches.count == 1, let entry = matches.first else { throw AppError.notFound }
            if index != components.count - 1 {
                guard entry.kind == .directory else { throw AppError.notFound }
                directory = entry.relativePath
                continue
            }
            guard entry.kind == .file, ShareMediaParser.isLibraryMediaFile(entry.name)
                    || ShareBluRayFolder.isIndex(entry.relativePath) else { throw AppError.notFound }
            let id = ShareCatalogID.file(entry.relativePath)
            var file = try await item(id: id)
            if file.id != id {
                guard var raw = await store.item(id: id) else { throw AppError.notFound }
                raw.libraryID = file.libraryID
                file = raw
            }
            file.versions = [file.versions.first { $0.playbackMediaSourceID == entry.relativePath }
                ?? MediaVersion(id: entry.relativePath, fileName: entry.name, isDefault: true)]
            file.selectedVersionID = file.versions[0].id
            if file.libraryID == nil { file.libraryID = ShareLibraryStore.rootLibraryID }
            return projectingWatchHistory(file)
        }
        throw AppError.notFound
    }

    public func trackerHistoryItem(id: String) async throws -> MediaItem {
        guard libraryConfiguration?.contentType != .personalVideos, let indexed = await catalog.item(id: id)
        else {
            var raw = try await item(id: id, inspectDiscMenu: false)
            raw.runtime = nil
            return raw
        }
        return try await watchState.stampForTracker(indexed) { path in
            try await playbackSource.currentFileRevision(for: path)
        }
    }

    private func item(id: String, inspectDiscMenu: Bool) async throws -> MediaItem {
        if let containerID = ShareCatalogID.containerID(forFileBrowserID: id) {
            guard let folder = await store.item(id: containerID) else {
                throw AppError.unknown("Folder not found on share: \(containerID)")
            }
            return ShareCatalogID.fileBrowserEntry(folder)
        }
        if libraryConfiguration?.contentType == .personalVideos {
            guard let item = await store.item(id: id) else {
                throw AppError.unknown("Item not found on share: \(id)")
            }
            return try await resolvingFileActions(in: await watchState.stamp(item), inspectDiscMenu: inspectDiscMenu)
        }
        // Indexed items (movies/series/seasons/episodes) resolve from the catalog;
        // raw file-tree ids (`share:root`, `d:`) fall back to the live browser.
        if let extra = await catalog.extra(fileID: id) {
            var stamped = extra
            stamped.item = extra.supportsResume
                ? await watchState.stamp(extra.item)
                : extra.playbackItem
            return stamped.playbackItem
        }
        if let indexed = await catalog.item(id: id) {
            // A user just opened this — fast-track its enrichment ahead of the
            // background backlog so its hero/poster/overview persist promptly. Fire-
            // and-forget (no added latency); a no-op once the item is enriched.
            await catalogCoordinator.enrichItem(
                accountKey: localMediaContext.accountID,
                itemID: id
            )
            if !indexed.opensExternalSource {
                playbackSource.measureStreamProbeIfEnabled(itemID: id)
            }
            return try await resolvingFileActions(in: await watchState.stamp(indexed), inspectDiscMenu: inspectDiscMenu)
        }
        guard let item = await store.item(id: id) else {
            throw AppError.unknown("Item not found on share: \(id)")
        }
        return try await resolvingFileActions(in: await watchState.stamp(item), inspectDiscMenu: inspectDiscMenu)
    }

    private func resolvingFileActions(in item: MediaItem, inspectDiscMenu: Bool) async throws -> MediaItem {
        var result = item
        for index in result.versions.indices where inspectDiscMenu &&
            result.versions[index].container?.lowercased() == "bdmv" {
            try Task.checkCancellation()
            guard let path = result.versions[index].playbackMediaSourceID else { continue }
            do {
                let data = try await store.readFile(path, maximumBytes: 2 * 1_024 * 1_024)
                try Task.checkCancellation()
                result.versions[index].discMenuAvailability = DiscMenuInspection.availability(index: data)
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                PlozzLog.playback.error("share.disc-menu inspection unavailable; compatibility remains unknown")
                result.versions[index].discMenuAvailability = .unknown
            }
        }
        for index in result.versions.indices where result.versions[index].isExternalSource {
            try Task.checkCancellation()
            guard let path = result.versions[index].playbackMediaSourceID else { continue }
            do {
                result.versions[index].externalLink = try await readExternalLink(path)
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                PlozzLog.playback.error("share.external-link unavailable or invalid")
            }
        }
        return result
    }

    private func readExternalLink(_ path: String) async throws -> ExternalMediaLink {
        guard ShareMediaParser.isExternalLinkFile(path) else {
            throw AppError.unknown("This source is not an external title link.")
        }
        let data = try await store.readFile(path, maximumBytes: ExternalMediaLink.maximumFileBytes)
        try Task.checkCancellation()
        return try ExternalMediaLink(contents: data)
    }

    public func externalMediaLink(for itemID: String, mediaSourceID: String?) async throws -> ExternalMediaLink {
        let catalog = await self.catalog
        let item: MediaItem
        if let indexed = await catalog.item(id: itemID) {
            item = indexed
        } else if let browsed = await store.item(id: itemID) {
            item = browsed
        } else {
            throw AppError.notFound
        }
        let selected = item.selectingVersion(mediaSourceID).externalSourceVersion
        guard let path = selected?.playbackMediaSourceID else {
            throw AppError.unknown("The selected external source is no longer available.")
        }
        return try await readExternalLink(path)
    }

    public func trailers(for itemID: String) async throws -> [MediaItem] {
        guard libraryConfiguration?.contentType != .personalVideos else { return [] }
        return try await extras(for: itemID)
            .filter { $0.kind == .trailer }
            .map(\.playbackItem)
    }

    public func extras(for itemID: String) async throws -> [MediaExtra] {
        guard libraryConfiguration?.contentType != .personalVideos else { return [] }
        let catalog = await self.catalog
        let ownerID = await catalog.canonicalItemID(itemID)
        let stored = await catalog.extras(ownerID: ownerID)
        var result: [MediaExtra] = []
        result.reserveCapacity(stored.count)
        for extra in stored {
            var copy = extra
            copy.item = extra.supportsResume
                ? await watchState.stamp(extra.item)
                : extra.playbackItem
            result.append(copy)
        }
        return MediaExtra.ordered(result)
    }

    public func children(of itemID: String) async throws -> [MediaItem] {
        if libraryConfiguration?.contentType == .personalVideos,
           ShareCatalogID.isSeries(itemID) || ShareCatalogID.isSeason(itemID) {
            return []
        }
        // Series → seasons, season → episodes (from the catalog); a raw folder's
        // children are that directory's live listing.
        if ShareCatalogID.isSeries(itemID), let key = ShareCatalogID.seriesKey(forSeriesID: itemID) {
            return await watchState.stamp(await catalog.seasons(seriesKey: key))
        }
        if let (key, season) = ShareCatalogID.seasonComponents(forSeasonID: itemID) {
            return await watchState.stamp(await catalog.episodes(seriesKey: key, season: season))
        }
        let rawContainerID = ShareCatalogID.containerID(forFileBrowserID: itemID)
        let entries = try await store.entries(forContainerID: rawContainerID ?? itemID, rawFiles: rawContainerID != nil)
        if rawContainerID != nil {
            return await watchState.stamp(entries.map(ShareCatalogID.fileBrowserEntry))
        }
        let projected = libraryConfiguration?.contentType == .personalVideos
            ? entries
            : await catalog.browseItems(entries)
        return await presented(Self.sortedBrowseItems(projected, by: .default))
    }

    /// What a browse page still needs once its entries are known. Works on the
    /// page rather than the directory, so a large folder costs only what it shows.
    private func presented(_ items: [MediaItem]) async -> [MediaItem] {
        guard items.contains(where: { ShareCatalogBrowseProjection.folderPath($0) != nil }) else {
            return await watchState.stamp(items)
        }
        return await watchState.stamp(await catalogAccessor(false).foldersWithCovers(
            items, usingInventory: libraryConfiguration?.contentType != .personalVideos
        ))
    }

    public func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        if ShareCatalogID.catalogLibrary(forID: containerID) != nil,
           libraryConfiguration?.contentType != .personalVideos,
           let projected = try await projectedLibraryPage(in: containerID, kind: kind, page: page) { return projected }
        if let projected = try await projectedLibraryPage(in: containerID, kind: kind, page: page) { return projected }
        guard page.filters.isEmpty else { throw AppError.invalidResponse }
        if page.sort.field == .lastEpisodeDateAdded {
            guard supportedSortFields(in: containerID, kind: kind).contains(.lastEpisodeDateAdded) else {
                throw AppError.invalidResponse
            }
        } else if ShareCatalogID.catalogLibrary(forID: containerID) != nil && !SortField.legacyFields.contains(page.sort.field) {
            throw AppError.invalidResponse
        }
        if libraryConfiguration?.contentType == .personalVideos,
           ShareCatalogID.catalogLibrary(forID: containerID) != nil
               || ShareCatalogID.isSeries(containerID)
               || ShareCatalogID.isSeason(containerID) {
            // An already-open route can outlive a library configuration change.
            // Retained catalog rows exist only to recover file watch aliases.
            return MediaPage(items: [], startIndex: 0, totalCount: 0)
        }
        // Indexed library grids page from the catalog; series/season containers are
        // small (delegate to `children`); the raw file tree lists the directory.
        if let library = ShareCatalogID.catalogLibrary(forID: containerID) {
            let t0 = Date()
            let catalog = await self.catalog
            let items: [MediaItem]
            let total: Int
            switch library {
            case .movies:
                items = await catalog.movies(
                    offset: page.startIndex,
                    limit: page.limit,
                    sort: page.sort
                )
                total = await catalog.movieCount()
            case .tv, .anime:
                items = await catalog.series(
                    in: library,
                    offset: page.startIndex,
                    limit: page.limit,
                    sort: page.sort
                )
                total = await catalog.seriesCount(in: library)
            }
            let stamped = await watchState.stamp(items)
            if ProcessInfo.processInfo.environment["PLZXPAGE"] == "1" {
                HandoffDiagnostics.emit("SMBPAGE lib=\(library.rawValue) start=\(page.startIndex) limit=\(page.limit) count=\(stamped.count) total=\(total) took=\(Int(Date().timeIntervalSince(t0) * 1000))ms")
            }
            // Report the EXACT catalog count (not an open-ended estimate) so the grid
            // sizes its sparse store once and can jump/random-access any page — the
            // same experience as Plex (totalSize) / Jellyfin (TotalRecordCount).
            // Guard against a page landing beyond a stale/mid-scan count so the grid
            // still sees at least what we returned.
            let reportedTotal = max(total, page.startIndex + stamped.count)
            return MediaPage(items: stamped, startIndex: page.startIndex, totalCount: reportedTotal)
        }
        if ShareCatalogID.isSeries(containerID) || ShareCatalogID.isSeason(containerID) {
            let all = try await children(of: containerID)
            let ordered = Self.sortedBrowseItems(all, by: page.sort)
            let start = min(page.startIndex, ordered.count)
            let end = min(start + page.limit, ordered.count)
            return MediaPage(
                items: Array(ordered[start..<end]),
                startIndex: start,
                totalCount: ordered.count
            )
        }
        let ordered = try await directoryInventory(in: containerID, sort: page.sort)
        let start = min(page.startIndex, ordered.count)
        let end = min(start + page.limit, ordered.count)
        let slice = await presented(Array(ordered[start..<end]))
        return MediaPage(items: slice, startIndex: start, totalCount: ordered.count)
    }

    package func homeRowInventoryLoader(for source: HomeContentSource) -> (@Sendable () async throws -> HomeRowInventory)? {
        guard let library = source.libraryID else { return nil }
        let sort: CoreModels.SortDescriptor
        switch source.feed {
        case .library where library == ShareLibraryStore.rootLibraryID:
            sort = .default
        case let .recommendation(id, _) where library == ShareLibraryStore.rootLibraryID && id == LibraryHomeRowKind.recentlyAdded.rawValue:
            sort = .init(field: .dateAdded, direction: .descending)
        case let .recommendation(id, _) where id == LibraryHomeRowKind.nextUp.rawValue
            && [ShareCatalogID.tvLibrary, ShareCatalogID.animeLibrary].contains(library):
            return { HomeRowInventory(try await nextUpInventory(in: library)) }
        default: return nil
        }
        return {
            let items = try await directoryInventory(in: library, sort: sort)
            return HomeRowInventory(items) { await presented($0) }
        }
    }

    private func directoryInventory(in containerID: String, sort: CoreModels.SortDescriptor) async throws -> [MediaItem] {
        let rawContainerID = ShareCatalogID.containerID(forFileBrowserID: containerID)
        let entries = try await store.entries(
            forContainerID: rawContainerID ?? containerID,
            sort: sort,
            foldersFirst: rawContainerID != nil || libraryConfiguration?.contentType == .personalVideos,
            rawFiles: rawContainerID != nil
        )
        let all = rawContainerID != nil
            ? entries.map(ShareCatalogID.fileBrowserEntry)
            : libraryConfiguration?.contentType == .personalVideos
            ? entries
            : await catalog.browseItems(entries)
        try Task.checkCancellation()
        // The store already ordered by filesystem date, before catalog promotion.
        let containsCatalogTitles = all.contains {
            ShareCatalogID.isMovie($0.id)
                || ShareCatalogID.isSeries($0.id)
                || ShareCatalogID.isSeason($0.id)
        }
        return sort.field == .dateAdded
            ? all
            : Self.sortedBrowseItems(all, by: sort, foldersFirst: sort.field == .name || !containsCatalogTitles)
    }

    private static func sortedBrowseItems(
        _ items: [MediaItem],
        by sort: CoreModels.SortDescriptor,
        foldersFirst: Bool = true
    ) -> [MediaItem] {
        items.sorted { lhs, rhs in
            // Group only navigable folders. A directory promoted to a film sorts with films.
            if foldersFirst, (lhs.kind == .folder) != (rhs.kind == .folder) {
                return lhs.kind == .folder
            }

            let ordered: Bool?
            switch sort.field {
            case .name:
                let lhsBefore = MediaItemSortOrder.isOrderedBefore(lhs, rhs, sort: sort)
                let rhsBefore = MediaItemSortOrder.isOrderedBefore(rhs, lhs, sort: sort)
                ordered = lhsBefore == rhsBefore ? nil : lhsBefore
            case .releaseDate:
                ordered = compare(
                    releaseSortDate(lhs),
                    releaseSortDate(rhs),
                    direction: sort.direction
                )
            case .communityRating:
                ordered = compare(
                    communityScore(lhs),
                    communityScore(rhs),
                    direction: sort.direction
                )
            case .runtime:
                ordered = compare(lhs.runtime, rhs.runtime, direction: sort.direction)
            case .random:
                ordered = compare(
                    randomRank(lhs.id),
                    randomRank(rhs.id),
                    direction: sort.direction
                )
            case .dateAdded:
                // The store applies filesystem timestamps before projection.
                ordered = nil
            case .year, .criticRating, .userRating, .contentRating, .progress, .plays, .lastPlayed, .lastEpisodeDateAdded:
                ordered = MediaItemSortOrder.isOrderedBefore(lhs, rhs, sort: sort)
            }

            if let ordered { return ordered }

            let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    private static func communityScore(_ item: MediaItem) -> Double? {
        item.ratings.first {
            $0.cohort == .community || $0.cohort == .audience
        }?.normalized
    }

    private static func releaseSortDate(_ item: MediaItem) -> Date? {
        if let date = item.releaseDate { return date }
        guard let year = item.productionYear else { return nil }
        return DateComponents(
            calendar: Calendar(identifier: .gregorian),
            timeZone: TimeZone(secondsFromGMT: 0),
            year: year,
            month: 1,
            day: 1
        ).date
    }

    private static func compare<Value: Comparable>(
        _ lhs: Value?,
        _ rhs: Value?,
        direction: SortDirection
    ) -> Bool? {
        switch (lhs, rhs) {
        case let (left?, right?) where left != right:
            return direction == .ascending ? left < right : left > right
        case (nil, .some):
            return false
        case (.some, nil):
            return true
        default:
            return nil
        }
    }

    /// Stable pseudo-random ordering keeps independently fetched pages coherent.
    /// Swift's process-randomized `hashValue` cannot be persisted across reloads,
    /// so use a small deterministic FNV-1a rank over the unchanged provider id.
    private static func randomRank(_ id: String) -> UInt64 {
        id.utf8.reduce(14_695_981_039_346_656_037) { value, byte in
            (value ^ UInt64(byte)) &* 1_099_511_628_211
        }
    }

    // MARK: Search

    public var searchesOnDevice: Bool { true }

    private func offersMovieStudios(in libraryID: String) -> Bool {
        libraryID == ShareCatalogID.moviesLibrary
            && libraryConfiguration?.contentType != .personalVideos
            && libraryConfiguration?.contentType != .tvShows
    }

    public func movieStudios(matching query: String, in libraryID: String) async throws -> [LibraryStudio] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard offersMovieStudios(in: libraryID), !term.isEmpty else { return [] }
        return try await catalogAccessor(false).movieStudios(matching: term)
    }

    public func studioMovies(_ studio: LibraryStudio, in libraryID: String, page: PageRequest) async throws -> MediaPage {
        guard offersMovieStudios(in: libraryID) else {
            return MediaPage(items: [], startIndex: page.startIndex, totalCount: 0)
        }
        var result = try await catalogAccessor(false).studioMovies(studio, page: page)
        result.items = await watchState.stamp(result.items)
        try Task.checkCancellation()
        return result
    }

    public func search(query: String, limit: Int) async throws -> [MediaItem] {
        guard libraryConfiguration?.contentType != .personalVideos else { return [] }
        // Indexed search over the catalog; empty until the first scan populates.
        return await watchState.stamp(await catalogAccessor(false).search(query: query, limit: limit))
    }

    public func search(query: String, limit: Int, excludingLibraries disabled: [String]) async throws -> [MediaItem] {
        guard !disabled.isEmpty else { return try await search(query: query, limit: limit) }
        let enabled = CatalogLibrary.allCases.filter { !disabled.contains(ShareCatalogID.library($0)) }
        guard !enabled.isEmpty, libraryConfiguration?.contentType != .personalVideos else { return [] }
        return await watchState.stamp(await catalogAccessor(false).search(query: query, limit: limit, in: enabled))
    }

    public func searchIncludingCredits(query: String, limit: Int, excludingLibraries disabled: [String]) async throws -> MediaSearchPage {
        let titles = try await search(query: query, limit: limit, excludingLibraries: disabled)
        let term = LibrarySearchQuery(query)
        let enabled = CatalogLibrary.allCases.filter { !disabled.contains(ShareCatalogID.library($0)) }
        guard term.canSearchCredits, limit > 0, libraryConfiguration?.contentType != .personalVideos,
              !enabled.isEmpty else { return .init(items: titles) }
        try Task.checkCancellation()
        let credits = await catalogAccessor(false).searchCreditTitles(query: term.text, limit: limit, libraries: enabled)
        try Task.checkCancellation()
        let stamped = await watchState.stamp(credits)
        let enriched = Dictionary(stamped.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let candidates = (titles.map { enriched[$0.id] ?? $0 } + stamped).filter { seen.insert($0.id).inserted }
        return .init(candidates: candidates, query: term, limit: limit)
    }

    // MARK: Playback

    public func playbackInfo(for itemID: String) async throws -> PlaybackRequest {
        try await playbackInfo(for: itemID, mediaSourceID: nil, forceTranscode: false)
    }

    public func playbackInfo(for itemID: String, forceTranscode: Bool) async throws -> PlaybackRequest {
        try await playbackInfo(for: itemID, mediaSourceID: nil, forceTranscode: forceTranscode)
    }

    /// Resolve the file to stream. The version picker threads the chosen version's
    /// id (which, for a share, IS the file's rel-path) as `mediaSourceID`; a logical
    /// `movie:<key>` with no chosen version plays its best default file; a bare
    /// `f:<rel>` (raw browser / episode) plays directly.
    public func playbackInfo(for itemID: String, mediaSourceID: String?, forceTranscode: Bool) async throws -> PlaybackRequest {
        try await preparePlaybackInfo(for: itemID, mediaSourceID: mediaSourceID, externalPlayer: nil)
    }

    public func externalPlaybackInfo(
        for itemID: String, mediaSourceID: String?, player: ExternalPlayer,
        streaming: StreamingPlaybackOptions?
    ) async throws -> PlaybackRequest {
        try await externalPlaybackInfo(
            for: itemID, mediaSourceID: mediaSourceID, player: player, streaming: streaming, allowLocalRelay: false
        )
    }

    public func externalPlaybackInfo(
        for itemID: String, mediaSourceID: String?, player: ExternalPlayer,
        streaming: StreamingPlaybackOptions?, allowLocalRelay: Bool
    ) async throws -> PlaybackRequest {
        try streaming?.quality.validate()
        let canRelay = allowLocalRelay && player != .custom
        guard player.supportsDirectMediaScheme(session.server.baseURL.scheme) || canRelay,
              streaming?.requiresConversionPolicy != true else {
            throw ExternalPlayerError.unsupportedSource
        }
        if let mediaSourceID {
            guard !mediaSourceID.isEmpty else { throw ExternalPlayerError.unsupportedSource }
            _ = try await playbackPreparationLocator(for: itemID, mediaSourceID: mediaSourceID)
        }
        return try await preparePlaybackInfo(
            for: itemID, mediaSourceID: mediaSourceID, externalPlayer: player,
            allowLocalRelay: canRelay
        )
    }

    private func preparePlaybackInfo(
        for itemID: String, mediaSourceID: String?, externalPlayer: ExternalPlayer?, allowLocalRelay: Bool = false
    ) async throws -> PlaybackRequest {
        let started = Date()
        let requestID = UUID().uuidString
        let transport = MediaShareTransportKind(mediaShareScheme: session.server.baseURL.scheme)?.rawValue ?? "unknown"
        let context = "sharePlayback request=\(requestID) transport=\(transport)"
            + " item=\(HandoffDiagnostics.correlationID(itemID)) explicitVersion=\(mediaSourceID != nil)"
        var stage = "selection"
        HandoffDiagnostics.emit("\(context) stage=\(stage) event=start")
        do {
            let request = try await resolvePlaybackInfo(
                for: itemID, mediaSourceID: mediaSourceID, externalPlayer: externalPlayer,
                allowLocalRelay: allowLocalRelay,
                onStage: {
                    stage = $0
                    HandoffDiagnostics.emit("\(context) stage=\(stage) event=start")
                }
            )
            HandoffDiagnostics.emit("\(context) event=ready elapsed=\(HandoffDiagnostics.ms(started))")
            return request
        } catch {
            let code = SharePlaybackSourceService.diagnosticErrorCode(error)
            let event = error is CancellationError || (error as? MediaTransportError) == .cancelled
                || Task.isCancelled ? "cancelled" : "failed"
            let diagnostic = "\(context) stage=\(stage) event=\(event) error=\(code)"
                + " elapsed=\(HandoffDiagnostics.ms(started))"
            HandoffDiagnostics.emit(diagnostic)
            if event == "failed" { PlozzLog.playback.error("\(diagnostic)") }
            throw error
        }
    }

    private func resolvePlaybackInfo(
        for itemID: String, mediaSourceID: String?, externalPlayer: ExternalPlayer?,
        allowLocalRelay: Bool,
        onStage: (String) -> Void
    ) async throws -> PlaybackRequest {
        let isPersonalVideos = libraryConfiguration?.contentType == .personalVideos
        let catalog: (any ShareCatalogReading)?
        if isPersonalVideos {
            catalog = nil
        } else {
            catalog = await self.catalog
        }
        let storedExtra = await catalog?.extra(fileID: itemID)
        let isExtra = !isPersonalVideos && (
            storedExtra != nil || ShareExtraDiscoveryPolicy.isRecognizedExtraItemID(itemID)
        )
        let canonicalItemID: String
        if isExtra {
            canonicalItemID = itemID
        } else {
            canonicalItemID = await catalog?.canonicalItemID(itemID) ?? itemID
        }
        let isLiveRawFile: Bool
        if isPersonalVideos {
            isLiveRawFile = true
        } else {
            isLiveRawFile = await catalog?.containsFileAsset(id: itemID) == true
        }
        let relPath: String
        if let ms = mediaSourceID, !ms.isEmpty {
            relPath = ms
        } else if isExtra, let path = await store.path(forItemID: itemID) {
            // Extras deliberately retain their ordinary `f:` address even if an old
            // pre-migration movie alias exists for that path.
            relPath = path
        } else if ShareCatalogID.relPath(forFileID: itemID) != nil,
                  isLiveRawFile,
                  let path = await store.path(forItemID: itemID) {
            // A live raw-file id means the user selected that exact file in Files.
            relPath = path
        } else if let key = ShareCatalogID.movieKey(forMovieID: canonicalItemID),
                  let catalog {
            guard let def = await catalog.defaultMovieRelPath(forKey: key) else {
                throw AppError.unknown("No playable version for \(canonicalItemID)")
            }
            relPath = def
        } else if let p = await store.path(forItemID: itemID) {
            relPath = p
        } else {
            throw AppError.unknown("Item is not directly playable: \(itemID)")
        }
        guard !ShareMediaParser.isExternalLinkFile(relPath) else {
            throw AppError.unknown("Open this title in its external app instead of playing it in Plozz.")
        }
        if externalPlayer != nil, ShareBluRayFolder.isIndex(relPath) {
            throw ExternalPlayerError.unsupportedSource
        }
        onStage("locator")
        let disc = ShareBluRayFolder.isIndex(relPath)
            ? try await playbackSource.networkDiscLocator(for: relPath) : nil
        let opening: (locator: NetworkFileLocator, directoryEntries: [RemoteFileEntry]?, revision: String?)
        if let disc {
            opening = (disc.anchor, nil, nil)
        } else {
            opening = try await playbackSource.playbackOpening(
                for: relPath,
                reuseDirectoryMetadata: ["http", "https"].contains(session.server.baseURL.scheme?.lowercased() ?? "")
            )
        }
        let locator = opening.locator
        let externalURL: URL?
        if let externalPlayer {
            onStage("external")
            do {
                let url = try await store.externalPlaybackURL(for: locator, player: externalPlayer)
                guard ExternalPlayerURL.isSupportedMediaURL(url, player: externalPlayer, allowPassword: true) else {
                    throw ExternalPlayerError.unsupportedSource
                }
                externalURL = url
            } catch MediaTransportError.unsupportedCapability where allowLocalRelay {
                try Task.checkCancellation()
                PlozzLog.playback.info("share.external using an app-owned source for unsupported direct delivery")
                externalURL = nil
            }
        } else {
            externalURL = nil
        }
        onStage("item")
        let item = try await item(id: canonicalItemID, inspectDiscMenu: false)
        // Resume from the newest canonical/legacy member-file state so a movie
        // watched before version grouping still resumes after the upgrade.
        let record = trackerWatchHistory?.enabled == true
            ? nil : await watchState.records(for: [canonicalItemID])[canonicalItemID]
        let storedExtraResume = await catalog?.extraResumeBehavior(fileID: canonicalItemID)
        let extraResume = isPersonalVideos
            ? nil
            : storedExtraResume
                ?? ShareExtraDiscoveryPolicy.resumeBehavior(forItemID: canonicalItemID)
        let localStart = extraResume == false || record?.played == true
            ? 0
            : (record?.position ?? 0)
        var playItem = (mediaSourceID != nil) ? item.selectingVersion(mediaSourceID) : item
        let probedFacts = await streamProbeCache.completedFacts(for: locator)
        let selectedFileSize = item.versions.first(where: { $0.id == relPath })?.sizeBytes
        var sourceMetadata: MediaSourceMetadata? = {
            let metadata = MediaSourceMetadata(
                container: locator.formatHint.container,
                fileSizeBytes: selectedFileSize
            )
            return metadata.isEmpty ? nil : metadata
        }()
        var audioTracks: [MediaTrack] = []
        if let probedFacts {
            playItem = playItem.applyingSupplementalStreamFacts(probedFacts)
            var metadata = probedFacts.applying()
            metadata.container = locator.formatHint.container
            metadata.fileSizeBytes = selectedFileSize
            sourceMetadata = metadata
            if let trackID = probedFacts.audioTrackID {
                audioTracks = [
                    MediaTrack(
                        id: trackID,
                        kind: .audio,
                        displayTitle: "Track \(trackID)",
                        codec: probedFacts.audioCodec,
                        isDefault: true,
                        channels: probedFacts.audioChannels,
                        isAtmos: probedFacts.audioIsAtmos
                    )
                ]
            }
        }
        if let revision = opening.revision {
            sourceMetadata = sourceMetadata ?? MediaSourceMetadata()
            sourceMetadata?.sourceRevision = revision
        }
        // Surface any text sidecar subtitles sitting next to the video (and in a
        // sibling Subs/Subtitles folder) as selectable tracks. Best-effort: a
        // listing/read failure just yields no sidecars rather than blocking play.
        onStage("sidecars")
        let subtitleTracks: [MediaTrack]
        if externalPlayer != nil {
            subtitleTracks = []
        } else if disc != nil {
            subtitleTracks = try await playbackSource.discoverSidecarSubtitles(
                forVideoRelPath: ShareBluRayFolder.classificationPath(relPath)
            )
        } else {
            subtitleTracks = try await playbackSource.discoverSidecarSubtitles(
                forVideoRelPath: relPath,
                exactStemOnly: isExtra,
                directoryEntries: opening.directoryEntries
            )
        }
        try Task.checkCancellation()
        var request = PlaybackRequest(
            item: playItem,
            playbackSource: disc.map(PlaybackSource.networkDisc) ?? .networkFile(locator),
            audioTracks: audioTracks,
            subtitleTracks: subtitleTracks,
            startPosition: localStart,
            sourceMetadata: sourceMetadata,
            sourceProvider: .mediaShare,
            serverName: session.server.name,
            sourceFileName: (relPath as NSString).lastPathComponent
        )
        request.audioSourceID = relPath
        if let externalURL {
            request.playbackSource = nil
            request.streamURL = externalURL
            if let externalPlayer {
                request.externalSubtitleURLs = try await playbackSource.externalSubtitleURLs(
                    forVideoRelPath: relPath, exactStemOnly: isExtra,
                    directoryEntries: opening.directoryEntries, player: externalPlayer
                )
            }
        } else if let externalPlayer, allowLocalRelay {
            request.externalSubtitleLocators = try await playbackSource.externalSubtitleLocators(
                forVideoRelPath: relPath, exactStemOnly: isExtra,
                directoryEntries: opening.directoryEntries, player: externalPlayer
            )
        }
        if let trackerWatchHistory, trackerWatchHistory.enabled {
            request.item.runtime = probedFacts?.durationSeconds ?? item.versions.first(where: { $0.id == relPath })?.duration
                ?? (item.versions.count <= 1 ? item.runtime : nil)
            request.item = trackerWatchHistory.project(request.item)
            request.startPosition = extraResume == false ? 0 : request.item.resumePosition ?? 0
        }
        return request
    }

    public func subtitleTracks(context: RemoteSubtitleContext) async throws -> [MediaTrack] {
        guard let path = context.mediaSourceID, !path.isEmpty else { throw AppError.notFound }
        return try await playbackSource.discoverSidecarSubtitles(
            forVideoRelPath: path, exactStemOnly: true, requiresCompleteResult: true
        )
    }

    public static func exactFileRelativePath(for item: MediaItem) -> String? {
        ShareCatalogID.relPath(forFileID: item.id)
    }

    public func playbackPreparationLocator(
        for itemID: String, mediaSourceID: String
    ) async throws -> NetworkFileLocator? {
        guard !ShareMediaParser.isExternalLinkFile(mediaSourceID),
              !ShareBluRayFolder.isIndex(mediaSourceID) else { return nil }
        guard ["http", "https"].contains(session.server.baseURL.scheme?.lowercased() ?? "") else {
            return nil
        }
        try Task.checkCancellation()
        if let filePath = ShareCatalogID.relPath(forFileID: itemID) {
            guard filePath == mediaSourceID else {
                throw MediaTransportError.sourceChanged(reason: "prepared file selection changed")
            }
        } else {
            let catalog = await self.catalog
            let canonicalID = await catalog.canonicalItemID(itemID)
            guard let item = await catalog.item(id: canonicalID),
                  item.versions.contains(where: { $0.id == mediaSourceID }) else {
                throw MediaTransportError.sourceChanged(reason: "prepared version selection changed")
            }
        }
        try Task.checkCancellation()
        return try await playbackSource.networkFileLocator(for: mediaSourceID)
    }

    /// Thin forwarder retained for direct tests of the representation-identity
    /// policy; the logic lives in `SharePlaybackSourceService`.
    func networkFileLocator(for relativePath: String) async throws -> NetworkFileLocator {
        try await playbackSource.networkFileLocator(for: relativePath)
    }

    /// Forwarder retained for the sidecar-matching unit tests; the logic lives in
    /// `SharePlaybackSourceService`.
    static func sidecarMatchesVideo(sidecarStem: String, videoStem: String, dedicatedFolder: Bool) -> Bool {
        SharePlaybackSourceService.sidecarMatchesVideo(
            sidecarStem: sidecarStem,
            videoStem: videoStem,
            dedicatedFolder: dedicatedFolder
        )
    }

    public func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {
        // No server to report to, but persist live progress locally so a hard app
        // kill still leaves a usable resume point.
        await watchState.recordPlayback(progress, event: event)
    }

    // MARK: Images

    public func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? {
        // Artwork via MetadataKit (TMDb) lands in Phase 2c. No poster for now.
        nil
    }

    /// URLComponents produces `nil` for a bare IPv6 literal host (e.g. `fe80::1`)
    /// — it must be bracketed. IPv4 and hostnames never contain a colon, so this
    /// only wraps genuine IPv6 literals (and leaves already-bracketed ones alone).
    public static func bracketedHostIfIPv6(_ host: String) -> String {
        guard host.contains(":"), !host.hasPrefix("[") else { return host }
        return "[\(host)]"
    }

    /// The inverse: `URLComponents.host` returns an IPv6 literal *bracketed*
    /// (`"[fe80::1]"`) on Apple Foundation, but the SMB layer (`NWEndpoint.Host`)
    /// needs the bare literal — a bracketed string is treated as an unresolvable
    /// DNS name. Strip a matching surrounding `[...]` so the transport gets
    /// `fe80::1`.
    public static func unbracketedHost(_ host: String) -> String {
        guard host.hasPrefix("["), host.hasSuffix("]"), host.count >= 2 else { return host }
        return String(host.dropFirst().dropLast())
    }

    // MARK: - Parse baseURL

    private static func parse(
        _ baseURL: URL
    ) -> (host: String, port: Int?, share: String, rootPathComponents: [String]) {
        let comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        let host = unbracketedHost(comps?.host ?? "")
        let port = comps?.port
        let pathComponents = (comps?.path ?? "")
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        return (
            host,
            port,
            pathComponents.first ?? "",
            Array(pathComponents.dropFirst())
        )
    }
}

extension ShareProvider: ProviderTeardown {
    /// Release the SMB session when the account is removed / the token refreshes
    /// and the registry evicts this provider.
    public func teardown() async {
        await store.close()
    }
}

extension ShareProvider: CapabilityReporting {
    /// A media share is video-only: no music library, no server-backed remote
    /// subtitle search. Advertised explicitly so capability-gated UI is correct.
    public var capabilities: ProviderCapability { .video }
}

extension ShareProvider: InteractiveBrowseActivityReporting {
    public func noteInteractiveBrowseActivity() async {
        await catalogCoordinator.noteInteractiveActivity(
            accountKey: localMediaContext.accountID
        )
    }
}

extension ShareProvider: TrackerResumeDurationProviding {
    public func trackerResumeDuration(for item: MediaItem) async throws -> TimeInterval? {
        guard let path = ShareWatchStateService.trackerFilePath(item), let streamProber else { return nil }
        try Task.checkCancellation()
        let locator = try await networkFileLocator(for: path)
        let before = try await playbackSource.currentFileRevision(for: path)
        // Do not reuse path/mtime-keyed facts across file replacements.
        let facts = await streamProber.probe(locator: locator, requirements: .streamDetails)
        try Task.checkCancellation()
        guard let seconds = facts?.durationSeconds, seconds.isFinite, seconds > 0,
              try await networkFileLocator(for: path) == locator,
              try await playbackSource.currentFileRevision(for: path) == before else { return nil }
        return seconds
    }
}

extension ShareProvider: SupplementalStreamFactsProviding {
    public func supplementalStreamFacts(for item: MediaItem) async -> ProbedStreamFacts? {
        guard !Task.isCancelled,
              !item.opensExternalSource,
              item.kind == .movie || item.kind == .episode || item.kind == .video,
              let streamProber,
              let relativePath = await probeRelativePath(for: item),
              !ShareMediaParser.isExternalLinkFile(relativePath),
              !ShareBluRayFolder.isIndex(relativePath),
              let locator = try? await networkFileLocator(for: relativePath) else {
            return nil
        }
        let requirements = SupplementalStreamProbeRequirements.missingNetworkFileFacts(in: item.mediaInfo)
        return await streamProbeCache.facts(for: locator, requirements: requirements) { missing in
            await streamProber.probe(locator: locator, requirements: missing)
        }
    }

    private func probeRelativePath(for item: MediaItem) async -> String? {
        if let selectedVersionID = item.selectedVersionID, !selectedVersionID.isEmpty {
            return selectedVersionID
        }
        if libraryConfiguration?.contentType == .personalVideos {
            if let versionID = item.versions.first?.id,
               !versionID.hasPrefix("synth:") {
                return versionID
            }
            return await store.path(forItemID: item.id)
        }
        let catalog = await self.catalog
        let canonicalItemID = await catalog.canonicalItemID(item.id)
        if let key = ShareCatalogID.movieKey(forMovieID: canonicalItemID),
           let path = await catalog.defaultMovieRelPath(forKey: key) {
            return path
        }
        if let versionID = item.versions.first?.id,
           !versionID.hasPrefix("synth:") {
            return versionID
        }
        return await store.path(forItemID: item.id)
    }
}

extension ShareProvider: WatchStateProviding {
    /// Live UI toggle (mark watched / unwatched): the action happens *now*, so
    /// stamp with the current time. The outbox-drained path uses the timestamped
    /// ``PlayedStateWriting`` overload below with the play's real capture time.
    public func setPlayed(_ played: Bool, itemID: String) async throws {
        await watchState.setPlayed(played, itemID: itemID, capturedAt: Date())
    }
}

extension ShareProvider: PlayedStateWriting {
    public var usesLocalWatchStateOnly: Bool { true }

    /// Outbox-drained played write: use the play's real `capturedAt` (not the
    /// drain time) so a stale played write that drains after a newer re-watch
    /// can't overwrite the newer resume state — the local store orders writes by
    /// `capturedAt`.
    public func setPlayed(_ played: Bool, itemID: String, capturedAt: Date) async throws {
        await watchState.setPlayed(played, itemID: itemID, capturedAt: capturedAt)
    }
}

extension ShareProvider: ContinueWatchingRemovable {
    /// Hides the title from Continue Watching **without** discarding where the
    /// viewer got to. A share's watch state is ours alone, so unlike a managed
    /// server there is no need to trade one for the other.
    public func removeFromContinueWatching(itemID: String) async throws {
        await watchState.dismissFromContinueWatching(itemID: itemID)
    }
}

extension ShareProvider: CompleteWatchHistoryProviding {
    public func completeWatchHistory() async throws -> [MediaItem] {
        try await historyItems(limit: .max, libraryIDs: nil, separateNextUp: false, forHome: true, requireComplete: true)
    }
}

extension ShareProvider: ResumeStateWriting {
    /// Persist a resume position locally. `capturedAt` orders writes so a late
    /// draining queued resume can't overwrite a newer state.
    public func setResumePosition(_ seconds: TimeInterval, itemID: String, capturedAt: Date) async throws {
        await watchState.setResumePosition(seconds, itemID: itemID, capturedAt: capturedAt)
    }
}

actor ShareStreamProbeCache {
    private struct Waiter {
        let continuation: CheckedContinuation<Bool, Never>
        let cancelled: OSAllocatedUnfairLock<Bool>
    }

    private struct Flight {
        let id: UUID
        let requirements: SupplementalStreamProbeRequirements
        let task: Task<Void, Never>
        var waiters: [UUID: Waiter]
    }

    private var completed: [NetworkFileLocator: SupplementalStreamProbeRequirements] = [:]
    private var results: [NetworkFileLocator: ProbedStreamFacts] = [:]
    private var inFlight: [NetworkFileLocator: Flight] = [:]

    var pendingWaiterCount: Int { inFlight.values.reduce(0) { $0 + $1.waiters.count } }

    func pendingTask(for locator: NetworkFileLocator) -> Task<Void, Never>? {
        inFlight[locator]?.task
    }

    func facts(
        for locator: NetworkFileLocator,
        requirements: SupplementalStreamProbeRequirements,
        loader: @escaping @Sendable (SupplementalStreamProbeRequirements) async -> ProbedStreamFacts?
    ) async -> ProbedStreamFacts? {
        while !Task.isCancelled {
            let missing = requirements.subtracting(completed[locator, default: []])
            guard !missing.isEmpty else { return results[locator] }
            let waiterID = UUID()
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            let finished = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    guard !Task.isCancelled else {
                        continuation.resume(returning: false)
                        return
                    }
                    let waiter = Waiter(continuation: continuation, cancelled: cancelled)
                    if inFlight[locator] != nil {
                        inFlight[locator]?.waiters[waiterID] = waiter
                    } else {
                        let flightID = UUID()
                        let task = Task(priority: .utility) {
                            let facts = await loader(missing)
                            self.finish(
                                locator: locator, flightID: flightID,
                                facts: facts, cancelled: Task.isCancelled
                            )
                        }
                        inFlight[locator] = Flight(
                            id: flightID, requirements: missing, task: task,
                            waiters: [waiterID: waiter]
                        )
                    }
                }
            } onCancel: {
                // Record synchronously so a finishing loader cannot cache a
                // result while this cancellation is queued on the actor.
                cancelled.withLock { $0 = true }
                Task { await self.cancelWaiter(waiterID, for: locator) }
            }
            guard finished else { return nil }
            // A coalesced request may need coverage beyond the running scan.
        }
        return nil
    }

    private func cancelWaiter(_ id: UUID, for locator: NetworkFileLocator) {
        guard let waiter = inFlight[locator]?.waiters.removeValue(forKey: id) else { return }
        waiter.continuation.resume(returning: false)
        if inFlight[locator]?.waiters.isEmpty == true {
            let flight = inFlight.removeValue(forKey: locator)
            flight?.task.cancel()
        }
    }

    private func finish(
        locator: NetworkFileLocator, flightID: UUID,
        facts: ProbedStreamFacts?, cancelled: Bool
    ) {
        guard let flight = inFlight[locator], flight.id == flightID else { return }
        inFlight[locator] = nil
        let active = flight.waiters.values.filter { !$0.cancelled.withLock { $0 } }
        let accepted = !cancelled && !active.isEmpty
        if accepted {
            completed[locator, default: []].formUnion(flight.requirements.union(.streamDetails))
            if let facts {
                results[locator] = results[locator]?.merging(facts) ?? facts
            }
        }
        for waiter in flight.waiters.values {
            waiter.continuation.resume(returning: accepted && !waiter.cancelled.withLock { $0 })
        }
    }

    func completedFacts(for locator: NetworkFileLocator) -> ProbedStreamFacts? {
        return results[locator]
    }
}
